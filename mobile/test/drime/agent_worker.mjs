// The real server for assistants (assets/agent-server.js) in workerd, the way Cloudflare runs it, for agent_center_test.dart.
// node agent_worker.mjs <folder with node_modules of fotos/worker> <address of the fake Drime> <address of its storage>
import { createServer } from 'node:http';
import { createRequire } from 'node:module';

const [modules, drime, storage] = process.argv.slice(2);
const { Miniflare, Response } = await import(createRequire(`${modules}/`).resolve('miniflare'));
const BUCKET = 'https://bucket.r2.cloudflarestorage.com';
let running;

/** What the server asks of Drime */
async function outbound(request) {
  const url = new URL(request.url);
  const to = url.origin === BUCKET ? storage : url.host === 'app.drime.cloud' ? drime : undefined;
  if (!to) return new Response('unexpected host', { status: 500 });
  const headers = Object.fromEntries([...request.headers].filter(([k]) => ['authorization', 'content-type', 'range', 'accept'].includes(k)));
  let body = ['GET', 'HEAD'].includes(request.method) ? undefined : await request.arrayBuffer();
  if (url.pathname === '/api/v1/uploads') {
    const form = await new Response(body, { headers }).formData();
    const file = form.get('file');
    body = JSON.stringify({ name: file.name, parentId: Number(form.get('parentId')), data: Buffer.from(await file.arrayBuffer()).toString('base64') });
    headers['content-type'] = 'application/json';
  }
  const answer = await fetch(to + url.pathname + url.search, { method: request.method, headers, body, redirect: 'manual' });
  const back = new Headers(answer.headers);
  for (const name of ['content-length', 'transfer-encoding', 'connection']) back.delete(name);
  if (back.has('location')) back.set('location', back.get('location').replace(storage, BUCKET));
  return new Response(await answer.arrayBuffer(), { status: answer.status, headers: Object.fromEntries(back) });
}

createServer(async (request, response) => {
  const chunks = [];
  for await (const chunk of request) chunks.push(chunk);
  const body = Buffer.concat(chunks);
  try {
    if (request.url === '/deploy') {
      const { script, bindings } = JSON.parse(body);
      await running?.dispose();
      running = new Miniflare({ workers: [{
        config: {
          name: 'agents', compatibilityDate: '2026-12-01',
          manifest: { mainModule: 'index.js', modules: { 'index.js': { type: 'esm', contents: script } } },
          env: {
            CONNECTION: { type: 'durable-object', worker: 'agents', exportName: 'Connection' },
            ...Object.fromEntries(Object.entries(bindings).map(([k, value]) => [k, { type: 'text', value }])),
          },
          exports: { Connection: { type: 'durable-object', storage: 'sqlite' } },
        },
        dev: { stripCfConnectingIp: false, outboundService: { type: 'fetcher', handler: outbound } },
      }] });
      await running.ready;
      return response.end('{}');
    }
    const { 'x-url': url, host, connection, 'content-length': _, 'transfer-encoding': __, ...headers } = request.headers;
    const answer = await running.dispatchFetch(url, { method: request.method, headers, body: body.length ? body : undefined, redirect: 'manual' });
    response.writeHead(answer.status, { 'content-type': answer.headers.get('content-type') ?? 'text/plain' });
    response.end(Buffer.from(await answer.arrayBuffer()));
  } catch (error) {
    response.writeHead(599).end(String(error?.stack ?? error));
  }
}).listen(0, '127.0.0.1', function () { console.log(this.address().port); });
