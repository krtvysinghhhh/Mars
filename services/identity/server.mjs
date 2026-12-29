import { createServer } from 'node:http';
import { broker } from './broker.mjs';

process.umask(0o077);
const env = { ...process.env, MARS_ACCOUNT_ORIGIN: process.env.MARS_ACCOUNT_ORIGIN || process.env.RENDER_EXTERNAL_URL };
const service = broker(env,env.MARS_IDENTITY_DB || 'identity.sqlite');
const rates = new Map();
let total = 0;
setInterval(()=>{ rates.clear(); total=0; },60000).unref();
const server = createServer({requestTimeout:15000,headersTimeout:10000,maxHeaderSize:16384},async (req,res)=>{
  try {
    // Behind a single trusted HTTPS proxy. Never trust client-supplied Host or redirects.
    const ip = req.socket.remoteAddress;
    rates.set(ip,(rates.get(ip) || 0)+1);
    if (++total > 1200 || rates.get(ip) > 240) { res.writeHead(429); return res.end(); }
    if (!['GET','POST'].includes(req.method) || !req.url.startsWith('/') || req.url.startsWith('//')) throw Error();
    let length = 0;
    const chunks = [];
    for await (const chunk of req) {
      length += chunk.length;
      if (length > 8192) throw Error();
      chunks.push(chunk);
    }
    const request = new Request(env.MARS_ACCOUNT_ORIGIN+req.url,{method:req.method,headers:req.headers,
      body:req.method === 'POST' ? Buffer.concat(chunks) : undefined});
    const result = await service.handle(request);
    res.writeHead(result.status,Object.fromEntries(result.headers));
    res.end(Buffer.from(await result.arrayBuffer()));
  } catch { res.writeHead(400); res.end(); }
});
server.listen(Number(env.PORT || 3000),env.BIND_ADDRESS || '127.0.0.1');
