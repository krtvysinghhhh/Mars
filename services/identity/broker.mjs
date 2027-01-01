import { DatabaseSync } from 'node:sqlite';
import { check, random, digest, registrations, authorization, identify } from './providers.mjs';

const callback = 'dev.mars.workspace.auth://callback/complete';
const opaque = s => typeof s === 'string' && /^[A-Za-z0-9_-]{43}$/.test(s);
const defaults = {'cache-control':'no-store','referrer-policy':'no-referrer',
  'content-security-policy':"default-src 'none'; frame-ancestors 'none'; base-uri 'none'",
  'x-content-type-options':'nosniff'};
const reply = (status,body) => Response.json(body,{status,headers:defaults});
const redirect = (location, cookie) => new Response(null,{status:303,headers:{...defaults,location,'set-cookie':cookie}});
const cookie = (state,value,seconds) => '__Host-mars-'+state+'='+value+'; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age='+seconds;
function one(params,key) {
  const values = params.getAll(key);
  check(values.length === 1 && values[0].length > 0);
  return values[0];
}

export function broker(env, dbPath, fetcher = fetch, clock = () => Math.floor(Date.now()/1000)) {
  const origin = env.MARS_ACCOUNT_ORIGIN;
  check(/^https:\/\/[a-z0-9.-]+\.[a-z]+$/.test(origin) && new URL(origin).origin === origin);
  const clients = registrations(env);
  const db = new DatabaseSync(dbPath);
  db.exec(`
    PRAGMA busy_timeout=3000;
    PRAGMA secure_delete=ON;
    CREATE TABLE IF NOT EXISTS flows(state TEXT PRIMARY KEY, provider TEXT, browser TEXT, native TEXT,
      challenge TEXT, nonce TEXT, verifier TEXT, expires INTEGER);
    CREATE TABLE IF NOT EXISTS grants(code TEXT PRIMARY KEY, challenge TEXT, provider TEXT, account TEXT, expires INTEGER);
    CREATE TABLE IF NOT EXISTS sessions(hash TEXT PRIMARY KEY, provider TEXT, account TEXT, expires INTEGER);
    CREATE INDEX IF NOT EXISTS session_expiry ON sessions(expires);
    CREATE INDEX IF NOT EXISTS flow_expiry ON flows(expires);
    CREATE INDEX IF NOT EXISTS grant_expiry ON grants(expires);`);
  const callbackURL = name => origin+'/v1/auth/callback/'+name;
  let nextCleanup = 0;
  async function handle(req) {
    try {
      const url = new URL(req.url), params = url.searchParams, now = clock();
      check(url.origin === origin && req.url.length <= 8192);
      if (now >= nextCleanup) {
        for (const t of ['flows','grants','sessions']) db.prepare('DELETE FROM '+t+' WHERE expires<=?').run(now);
        nextCleanup = now+60;
      }
      const route = req.method+' '+url.pathname;
      if (route === 'GET /') return new Response('Mars account service. Start sign-in from Mars.',{headers:defaults});
      if (route === 'GET /v1/auth/providers') return reply(200,{providers:[...clients.keys()]});
      if (route === 'GET /v1/auth/start') {
        const name = one(params,'provider'), native = one(params,'state'), challenge = one(params,'code_challenge');
        check(clients.has(name) && opaque(native) && opaque(challenge) && params.size === 5 &&
          one(params,'code_challenge_method') === 'S256' && one(params,'redirect_uri') === callback);
        const state=random(), browser=random(), nonce=random(), verifier=random();
        db.prepare('INSERT INTO flows VALUES (?,?,?,?,?,?,?,?)')
          .run(digest(state),name,digest(browser),native,challenge,nonce,verifier,now+600);
        return redirect(authorization(name, clients.get(name), callbackURL(name), state, nonce, verifier), cookie(state,browser,600));
      }
      const match = /^GET \/v1\/auth\/callback\/(google|github)$/.exec(route);
      if (match) {
        const name = match[1], state = one(params,'state');
        check(opaque(state) && clients.has(name));
        const cookies = (req.headers.get('cookie') ?? '').split(/;\s*/).filter(v=>v.startsWith('__Host-mars-'+state+'='));
        check(cookies.length === 1);
        const browser = cookies[0].split('=')[1];
        check(opaque(browser));
        const flow = db.prepare('DELETE FROM flows WHERE state=? AND provider=? AND browser=? AND expires>? RETURNING *')
          .get(digest(state),name,digest(browser),now);
        check(flow);
        const clear = cookie(state,'',0);
        if (params.has('error')) return redirect(callback+'?error=denied&state='+flow.native,clear);
        const providerCode = one(params,'code');
        check(providerCode.length <= 4096);
        const sub = await identify({
          provider: name,
          client: clients.get(name),
          redirect: callbackURL(name),
          code: providerCode,
          flow,
          now,
          fetcher,
        });
        const code = random();
        db.prepare('INSERT INTO grants VALUES (?,?,?,?,?)').run(digest(code),flow.challenge,name,digest(name+':'+sub),clock()+60);
        return redirect(callback+'?code='+code+'&state='+flow.native,clear);
      }
      if (route === 'POST /v1/auth/exchange') {
        check(req.headers.get('content-type')?.split(';')[0] === 'application/json');
        const {code,code_verifier,redirect_uri} = await req.json();
        check(opaque(code) && opaque(code_verifier) && redirect_uri === callback);
        const grant = db.prepare('DELETE FROM grants WHERE code=? AND challenge=? AND expires>? RETURNING *')
          .get(digest(code),digest(code_verifier),now);
        check(grant);
        const token=random(), expires=now+30*86400;
        db.prepare('INSERT INTO sessions VALUES (?,?,?,?)').run(digest(token),grant.provider,grant.account,expires);
        return reply(200,{origin,provider:grant.provider,token,expires});
      }
      if (route === 'POST /v1/auth/revoke' || route === 'GET /v1/auth/session') {
        const bearer = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(req.headers.get('authorization') ?? '');
        if (!bearer) return reply(401,{error:'signed_out'});
        const hash = digest(bearer[1]);
        if (req.method === 'POST') {
          db.prepare('DELETE FROM sessions WHERE hash=?').run(hash);
          return reply(200,{revoked:true});
        }
        const session = db.prepare('SELECT provider,expires FROM sessions WHERE hash=? AND expires>?').get(hash,now);
        return session ? reply(200,session) : reply(401,{error:'signed_out'});
      }
      return reply(404,{error:'unavailable'});
    } catch { return reply(400,{error:'Sign-in failed. Return to Mars and try again.'}); }
  }
  return {handle,close:()=>db.close()};
}
