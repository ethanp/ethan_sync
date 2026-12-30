// Shared stdio MCP server over an app's loopback agent API (ethan_sync's
// AgentApiServer, so the macOS app must be open). An app's own script declares
// its tools and calls runAgentApiMcpServer; everything else is here: finding
// the live port, waiting out a hot restart, and the bearer token. The MCP
// protocol itself is stdio_mcp.mjs.
//
// Each tool is { name, description, inputSchema, toRequest(args) } where
// toRequest returns [method, pathAndQuery, body?]. The API's response text is
// returned as the tool result, with an HTTP status line when it failed.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { runStdioMcpServer } from './stdio_mcp.mjs';

const restartWaitSeconds = 30;
const requestTimeoutMs = 120_000;

const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

/**
 * @param {object} options
 * @param {string} options.serverName MCP server name, e.g. 'workouts'.
 * @param {string} options.version
 * @param {string} [options.instructions]
 * @param {string} options.appRoot The app folder holding its .env.
 * @param {string} options.portFilePath File the app writes its live port to.
 * @param {number} options.defaultPort Used when the port file is missing.
 * @param {Array} options.tools
 */
export function runAgentApiMcpServer({
  serverName, version, instructions, appRoot, portFilePath, defaultPort, tools,
}) {
  function readAppEnv() {
    const appEnv = {};
    for (const line of readFileSync(join(appRoot, '.env'), 'utf8').split('\n')) {
      const match = line.match(/^([A-Z0-9_]+)=(.*)$/);
      if (match) appEnv[match[1]] = match[2].trim();
    }
    return appEnv;
  }

  // Read on every attempt: after a hot restart the app may serve on a new
  // free port and rewrite the file, and the old socket can hang.
  function agentApiPort() {
    try {
      const portText = readFileSync(portFilePath, 'utf8').trim();
      if (portText) return Number(portText);
    } catch {}
    return Number(readAppEnv().AGENT_API_PORT ?? defaultPort);
  }

  async function liveBaseUrl() {
    let lastError;
    for (let attempt = 0; attempt < restartWaitSeconds; attempt++) {
      const baseUrl = `http://127.0.0.1:${agentApiPort()}`;
      try {
        const health = await fetch(`${baseUrl}/health`, { signal: AbortSignal.timeout(2000) });
        if (health.ok) return baseUrl;
        lastError = new Error(`/health returned ${health.status}`);
      } catch (error) {
        lastError = error;
      }
      await sleep(1000);
    }
    throw new Error(`${serverName} agent API not reachable after ${restartWaitSeconds}s ` +
      `(is the macOS app open?): ${lastError?.message ?? lastError}`);
  }

  async function callAgentApi(method, pathAndQuery, body) {
    const token = readAppEnv().AGENT_API_TOKEN;
    if (!token) throw new Error(`AGENT_API_TOKEN missing from ${appRoot}/.env`);
    const response = await fetch(`${await liveBaseUrl()}${pathAndQuery}`, {
      method,
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: body === undefined || body === null ? undefined : JSON.stringify(body),
      signal: AbortSignal.timeout(requestTimeoutMs),
    });
    return { ok: response.ok, status: response.status, responseText: await response.text() };
  }

  async function runTool(tool, toolArguments) {
    const [method, pathAndQuery, body] = tool.toRequest(toolArguments);
    const agentResponse = await callAgentApi(method, pathAndQuery, body);
    const statusLine = agentResponse.ok ? '' : `HTTP ${agentResponse.status}\n`;
    return {
      content: [{ type: 'text', text: statusLine + agentResponse.responseText }],
      isError: !agentResponse.ok,
    };
  }

  runStdioMcpServer({
    serverName,
    version,
    instructions,
    tools: tools.map((tool) => ({ ...tool, run: (toolArguments) => runTool(tool, toolArguments) })),
  });
}
