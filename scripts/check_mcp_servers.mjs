#!/usr/bin/env node
// Starts every MCP server registered in Active/.mcp.json, the way Claude Code
// does, and checks that each follows agent-rules/rules/mcp-servers.md.
// Calls no real tool, so it needs no app, daemon or home server and changes
// nothing. Exits 1 when a server falls short.
//
//   node Flutter/ethan_sync/scripts/check_mcp_servers.mjs [server ...]
import { spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const activeRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const oldestProtocol = '2024-11-05';
const answerTimeoutMs = 30_000;

/** Sends each line to a fresh server process and returns one reply per line. */
function repliesFrom({ command, args = [], env = {} }, lines) {
  return new Promise((resolveReplies, reject) => {
    const server = spawn(command, args, {
      cwd: activeRoot, env: { ...process.env, ...env }, stdio: ['pipe', 'pipe', 'pipe'],
    });
    const replies = [];
    let errorOutput = '';
    const finish = (settle, outcome) => {
      clearTimeout(timer);
      server.kill();
      settle(outcome);
    };
    const stopShort = (reason) => finish(reject, new Error(
      `${reason} after ${replies.length} of ${lines.length} replies. ${errorOutput.trim().slice(-500)}`));
    const timer = setTimeout(() => stopShort('no answer'), answerTimeoutMs);
    server.on('error', (error) => stopShort(error.message));
    server.on('close', () => stopShort('it exited'));
    server.stdin.on('error', () => {});
    server.stderr.on('data', (chunk) => { errorOutput += chunk; });
    createInterface({ input: server.stdout }).on('line', (line) => {
      try {
        replies.push(JSON.parse(line));
      } catch {
        return stopShort(`it printed something other than JSON-RPC (${line.slice(0, 80)})`);
      }
      if (replies.length === lines.length) finish(resolveReplies, replies);
    });
    server.stdin.write(lines.map((line) => `${line}\n`).join(''));
  });
}

async function shortcomingsOf(serverName, registration) {
  const request = (id, method, params = {}) => JSON.stringify({ jsonrpc: '2.0', id, method, params });
  const replies = await repliesFrom(registration, [
    'not json',
    request('initialize', 'initialize', { protocolVersion: oldestProtocol, capabilities: {} }),
    request('unknown version', 'initialize', { protocolVersion: '1999-01-01', capabilities: {} }),
    request('ping', 'ping'),
    request('tools', 'tools/list'),
    request('unknown method', 'no/such/method'),
    request('unknown tool', 'tools/call', { name: 'no_such_tool', arguments: {} }),
  ]);
  const replyTo = (id) => replies.find((reply) => reply.id === id);
  const shortcomings = [];
  const expect = (holds, shortcoming) => { if (!holds) shortcomings.push(shortcoming); };

  const introduction = replyTo('initialize').result;
  expect(introduction?.serverInfo?.name === serverName, `calls itself ${introduction?.serverInfo?.name}`);
  expect(introduction?.instructions, 'gives no instructions');
  expect(introduction?.protocolVersion === oldestProtocol, 'ignores the protocol version the client asked for');
  expect(replyTo('unknown version').result?.protocolVersion !== '1999-01-01', 'agrees to a protocol version that does not exist');
  expect(replyTo('ping').result, 'does not answer ping');
  expect(replyTo(null)?.error?.code === -32700, 'does not report malformed JSON');
  expect(replyTo('unknown method').error?.code === -32601, 'does not refuse an unknown method');
  expect(replyTo('unknown tool').error, 'does not refuse an unknown tool');

  const tools = replyTo('tools').result?.tools ?? [];
  expect(tools.length > 0, 'offers no tools');
  expect(tools.some((tool) => tool.annotations?.readOnlyHint), 'marks no tool as read-only');
  for (const { name, description, inputSchema } of tools) {
    expect(/^[a-z]+(_[a-z]+)*$/.test(name), `${name}: name is not snake_case`);
    expect(description, `${name}: has no description`);
    expect(inputSchema?.type === 'object' && inputSchema.additionalProperties === false, `${name}: accepts arguments it does not know`);
    for (const required of inputSchema?.required ?? []) {
      expect(inputSchema.properties?.[required], `${name}: requires ${required}, which it does not describe`);
    }
  }
  return { tools: tools.length, shortcomings };
}

const { mcpServers } = JSON.parse(readFileSync(join(activeRoot, '.mcp.json'), 'utf8'));
const chosen = process.argv.slice(2);
for (const serverName of chosen) {
  if (!mcpServers[serverName]) throw new Error(`${serverName} is not in .mcp.json.`);
}
const outcomes = await Promise.all(Object.entries(mcpServers)
  .filter(([serverName]) => chosen.length === 0 || chosen.includes(serverName))
  .map(async ([serverName, registration]) => {
    try {
      return { serverName, ...await shortcomingsOf(serverName, registration) };
    } catch (error) {
      return { serverName, tools: 0, shortcomings: [`does not start: ${error.message}`] };
    }
  }));

for (const { serverName, tools, shortcomings } of outcomes) {
  console.log(shortcomings.length ? `FAIL ${serverName}` : `ok   ${serverName} (${tools} tools)`);
  for (const shortcoming of shortcomings) console.log(`       ${shortcoming}`);
}
process.exitCode = outcomes.some(({ shortcomings }) => shortcomings.length) ? 1 : 0;
