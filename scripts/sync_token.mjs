// The tokens PostgREST takes, for Node scripts. The apps sign theirs in
// lib/src/connection/sync_token_signer.dart; keep the claims of both the same.
import { createHmac } from 'node:crypto';

const validForSeconds = 24 * 60 * 60;

const unpaddedBase64Url = (part) => Buffer.from(JSON.stringify(part)).toString('base64url');

function signedToken({ secret, appName, claims }) {
  const header = { alg: 'HS256', typ: 'JWT', kid: `${appName.replaceAll('_', '-')}-dev-key` };
  const headerAndClaims = `${unpaddedBase64Url(header)}.${unpaddedBase64Url(claims)}`;
  return `${headerAndClaims}.${createHmac('sha256', secret).update(headerAndClaims).digest('base64url')}`;
}

/**
 * Reads and writes every table of `appName`. Valid for 24 hours: sign one for
 * each request rather than keeping it.
 * @param {{ secret: string, appName: string }} app Its POWERSYNC_JWT_SECRET, and
 *   its database name on the server.
 */
export function signAppToken({ secret, appName }) {
  const now = Math.floor(Date.now() / 1000);
  return signedToken({
    secret,
    appName,
    claims: { sub: 'default', aud: 'powersync', role: `${appName}_with_token`, iat: now, exp: now + validForSeconds },
  });
}

/**
 * Reads every table of `appName` and writes none, for another app to keep in
 * its .env instead of this app's secret. Lasts as `signLastingToken` says.
 */
export const signReadOnlyToken = ({ secret, appName, heldBy }) =>
  signLastingToken({ secret, appName, role: `${appName}_read_only`, heldBy });

/**
 * May do what `role` may in Postgres, for a client that must not hold this app's
 * secret. It does not expire: it ends when the secret is changed, or the role is
 * dropped. Without an audience, PowerSync does not take it.
 */
export function signLastingToken({ secret, appName, role, heldBy }) {
  return signedToken({
    secret,
    appName,
    claims: { sub: heldBy, role, iat: Math.floor(Date.now() / 1000) },
  });
}
