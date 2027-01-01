import { createHash, createPublicKey, randomBytes, verify } from 'node:crypto';

export const random = () => randomBytes(32).toString('base64url');
export const digest = s => createHash('sha256').update(s).digest('base64url');
export function check(ok) { if (!ok) throw new Error('Invalid sign-in'); }
const google = 'https://accounts.google.com';
const endpoints = {
  google: { auth: google + '/o/oauth2/v2/auth', token: 'https://oauth2.googleapis.com/token',
    keys: 'https://www.googleapis.com/oauth2/v3/certs', issuers: [google, 'accounts.google.com'] },
  github: { auth: 'https://github.com/login/oauth/authorize', token: 'https://github.com/login/oauth/access_token' },

};

export function registrations(env) {
  const enabled = new Map();
  for (const name of ['google', 'github']) {
    const id = env[name.toUpperCase() + '_CLIENT_ID'];
    const secret = env[name.toUpperCase() + '_CLIENT_SECRET'];
    if (id && secret) enabled.set(name, { id, secret });
  }
  return enabled;
}

export function authorization(provider, client, redirect, state, nonce, verifier) {
  const url = new URL(endpoints[provider].auth);
  const params = { client_id: client.id, redirect_uri: redirect, state, response_type: 'code' };
  if (provider === 'google') Object.assign(params, {nonce, scope:'openid'});
  Object.assign(params, { code_challenge: digest(verifier), code_challenge_method: 'S256' });
  url.search = new URLSearchParams(params).toString();
  return url.href;
}

async function json(fetcher, url, init = {}) {
  const response = await fetcher(url, { ...init, redirect:'error', signal:AbortSignal.timeout(10000),
    headers:{accept:'application/json','user-agent':'Mars-Identity/1', ...init.headers} });
  check(response.ok && response.body);
  const chunks = [];
  let size = 0;
  for await (const chunk of response.body) {
    size += chunk.length;
    check(size <= 131072);
    chunks.push(chunk);
  }
  const body = JSON.parse(Buffer.concat(chunks).toString());
  check(body && !body.error);
  return body;
}

async function subject(jwt, provider, client, nonce, now, fetcher) {
  check(typeof jwt === 'string' && jwt.length < 16384);
  const pieces = jwt.split('.');
  check(pieces.length === 3 && pieces.every(p => /^[A-Za-z0-9_-]+$/.test(p)));
  const decode = part => JSON.parse(Buffer.from(part,'base64url').toString());
  const header = decode(pieces[0]);
  check(header.alg === 'RS256' && typeof header.kid === 'string' && !header.crit);
  const server = endpoints[provider];
  const {keys} = await json(fetcher, server.keys);
  const matches = keys.filter(k => k.kid === header.kid && k.kty === 'RSA' &&
    (!k.use || k.use === 'sig') && (!k.alg || k.alg === 'RS256'));
  check(matches.length === 1);
  const key = createPublicKey({key:matches[0],format:'jwk'});
  check(verify('RSA-SHA256',Buffer.from(pieces[0]+'.'+pieces[1]),key,Buffer.from(pieces[2],'base64url')));
  const claims = decode(pieces[1]);
  const audience = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
  check(server.issuers.includes(claims.iss) && audience.includes(client.id) &&
    ((audience.length === 1 && claims.azp === undefined) || claims.azp === client.id) &&
    claims.nonce === nonce && Number.isSafeInteger(claims.exp) && claims.exp > now &&
    Number.isSafeInteger(claims.iat) && claims.iat <= now+60 && claims.iat >= now-660 &&
    (claims.nbf === undefined || (Number.isSafeInteger(claims.nbf) && claims.nbf <= now+60)) &&
    typeof claims.sub === 'string' && claims.sub.length > 0 && claims.sub.length <= 255);
  return claims.sub;
}

export async function identify({ provider, client, redirect, code, flow, now, fetcher }) {
  const params = { client_id:client.id, client_secret:client.secret,
    code, redirect_uri:redirect, grant_type:'authorization_code' };
  params.code_verifier = flow.verifier;
  const result = await json(fetcher,endpoints[provider].token,{method:'POST',body:new URLSearchParams(params)});
  if (provider !== 'github') return subject(result.id_token,provider,client,flow.nonce,now,fetcher);
  check(typeof result.access_token === 'string' && /^[A-Za-z0-9_-]{10,512}$/.test(result.access_token));
  const user = await json(fetcher,'https://api.github.com/user',{headers:{authorization:'Bearer '+result.access_token}});
  check(Number.isSafeInteger(user.id) && user.id > 0);
  return String(user.id);
}
