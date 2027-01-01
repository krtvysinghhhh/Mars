import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { broker } from './broker.mjs';
import { digest, random } from './providers.mjs';

const origin = 'https://identity.example.com';
const redirect_uri = 'dev.mars.workspace.auth://callback/complete';
const env = {
  MARS_ACCOUNT_ORIGIN: origin,
  GOOGLE_CLIENT_ID: 'web-id',
  GOOGLE_CLIENT_SECRET: ['fixture', 'google'].join('-'),
  GITHUB_CLIENT_ID: 'app-id',
  GITHUB_CLIENT_SECRET: ['fixture', 'github'].join('-'),
};
const {publicKey,privateKey} = generateKeyPairSync('rsa',{modulusLength:2048});
const encode = obj => Buffer.from(JSON.stringify(obj)).toString('base64url');
function fixture(t, overrides={}, path=':memory:') {
  let now=1800000000, params;
  const fetcher = async (url,init)=>{
    assert.equal(init.redirect,'error');
    if (url === 'https://www.googleapis.com/oauth2/v3/certs') return Response.json({keys:[
      {...publicKey.export({format:'jwk'}),alg:'RS256',kid:'fixture',use:'sig'}]});
    if (url === 'https://api.github.com/user') {
      assert.equal(init.headers.authorization,'Bearer fixture_token_123');
      return Response.json({id:1234});
    }
    assert.equal(digest(init.body.get('code_verifier')),params.get('code_challenge'));
    assert.equal(init.body.get('redirect_uri'),params.get('redirect_uri'));
    if (url === 'https://github.com/login/oauth/access_token') {
      assert.equal(init.body.get('client_secret'),env.GITHUB_CLIENT_SECRET);
      return Response.json({access_token:'fixture_token_123'});
    }
    assert.equal(url,'https://oauth2.googleapis.com/token');
    assert.equal(init.body.get('client_secret'),env.GOOGLE_CLIENT_SECRET);
    const claims = {iss:'https://accounts.google.com',sub:'test-user',aud:'web-id',iat:now,exp:now+300,
      nonce:params.get('nonce'),...overrides};
    const body = encode({kid:'fixture',alg:'RS256'})+'.'+encode(claims);
    const signature = sign('RSA-SHA256',Buffer.from(body),privateKey);
    if (overrides.invalidSignature) signature[0] ^= 1;
    return Response.json({id_token:body+'.'+signature.toString('base64url')});
  };
  const app = broker(env,path,fetcher,()=>now);
  let closed=false;
  function close() { if (!closed) { app.close(); closed=true; } }
  t.after(close);
  const call=(path,init)=>app.handle(new Request(origin+'/v1/auth/'+path,init));
  const verifier=random(), state=random();
  const start=async (provider,extra={})=>{
    const q=new URLSearchParams({provider,state,redirect_uri,code_challenge:digest(verifier),code_challenge_method:'S256',...extra});
    const r=await call('start?'+q);
    if (r.status!==303) return r;
    const url=new URL(r.headers.get('location'));
    assert.equal(url.origin,provider==='google'?'https://accounts.google.com':'https://github.com');
    params=url.searchParams;
    assert.equal(params.get('redirect_uri'),origin+'/v1/auth/callback/'+provider);
    assert.notEqual(params.get('state'),state);
    assert.equal(params.get('code_challenge_method'),'S256');
    const cookie=r.headers.get('set-cookie').split(';')[0];
    const callback=(value=params.get('state'),browser=cookie,code='code=temporary')=>
      call('callback/'+provider+'?state='+value+'&'+code,{headers:{cookie:browser}});
    return {callback};
  };
  const exchange=(code,code_verifier=verifier)=>call('exchange',{method:'POST',headers:{'content-type':'application/json'},
    body:JSON.stringify({code,code_verifier,redirect_uri})});
  return {start,exchange,call,state,close,advance:n=>now+=n};
}
for (const provider of ['google','github']) {
  test(provider+' complete mocked browser flow, key binding, replay and revocation',async t=>{
    const f=fixture(t);
    const {callback}=await f.start(provider);
    assert.equal((await callback(random())).status,400);
    assert.equal((await callback(undefined,'')).status,400);
    const result=await callback();
    assert.equal(result.status,303);
    const url=new URL(result.headers.get('location'));
    assert.equal(url.href.split('?')[0],redirect_uri);
    assert.equal(url.searchParams.get('state'),f.state);
    assert.equal((await callback()).status,400);
    const code=url.searchParams.get('code');
    assert.equal((await f.exchange(code,random())).status,400);
    const session=await (await f.exchange(code)).json();
    assert.equal(session.provider,provider);
    assert.equal(session.origin,origin);
    assert.equal((await f.exchange(code)).status,400);
    const headers={authorization:'Bearer '+session.token};
    assert.equal((await f.call('session',{headers})).status,200);
    assert.equal((await f.call('revoke',{method:'POST',headers})).status,200);
    assert.equal((await f.call('session',{headers})).status,401);
  });
}
for (const bad of [{invalidSignature:true},{nonce:'wrong'},{aud:'wrong'},{iss:'wrong'},{exp:1},{azp:'wrong'}]) {
  test('Google rejects '+Object.keys(bad)[0],async t=>{
    const {callback}=await fixture(t,bad).start('google');
    assert.equal((await callback()).status,400);
  });
}
test('provider list, unregistered routes, callback allowlist, expired state and code',async t=>{
  const f=fixture(t);
  assert.deepEqual(await (await f.call('providers')).json(),{providers:['google','github']});
  assert.equal((await f.start('other')).status,400);
  assert.equal((await f.start('google',{redirect_uri:'https://example.org'})).status,400);
  const old=await f.start('github');
  f.advance(601);
  assert.equal((await old.callback()).status,400);
  const {callback}=await f.start('github');
  const result=await callback();
  f.advance(61);
  assert.equal((await f.exchange(new URL(result.headers.get('location')).searchParams.get('code'))).status,400);
});
test('no registered clients exposes no sign-in routes',async t=>{
  const app=broker({MARS_ACCOUNT_ORIGIN:origin},':memory:');
  t.after(app.close);
  assert.deepEqual(await (await app.handle(new Request(origin+'/v1/auth/providers'))).json(),{providers:[]});
});
test('session survives broker restart on a retained database and expires',async t=>{
  const {mkdtempSync,rmSync} = await import('node:fs');
  const {tmpdir} = await import('node:os');
  const {join} = await import('node:path');
  const folder=mkdtempSync(join(tmpdir(),'mars-identity-'));
  const path=join(folder,'identity.sqlite');
  t.after(()=>rmSync(folder,{recursive:true,force:true}));
  const f=fixture(t,{},path);
  const {callback}=await f.start('github');
  const result=await callback();
  const value=await (await f.exchange(new URL(result.headers.get('location')).searchParams.get('code'))).json();
  f.close();
  let now=value.expires-1;
  const app=broker(env,path,()=>{throw Error('unexpected network');},()=>now);
  t.after(app.close);
  const session=()=>app.handle(new Request(origin+'/v1/auth/session',{headers:{authorization:'Bearer '+value.token}}));
  assert.equal((await session()).status,200);
  now++;
  assert.equal((await session()).status,401);
});
test('provider denial returns the original state without issuing a grant',async t=>{
  const f=fixture(t);
  const {callback}=await f.start('google');
  const result=await callback(undefined,undefined,'error=access_denied');
  assert.equal(result.headers.get('location'),redirect_uri+'?error=denied&state='+f.state);
  assert.equal((await callback()).status,400);
});
