// Local Docker acceptance: no production, credentials, sessions or business data.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';

const root = resolve(import.meta.dirname, '../..');
const evidence = resolve(root, '.uat/desktop-updater-proxy');
mkdirSync(evidence, { recursive: true });
const network = `fullpos-updater-test-${process.pid}`;
const backend = `${network}-api`;
const containers = [];
function docker(...args) {
  const result = spawnSync('docker', args, { encoding: 'utf8', timeout: 60000 });
  assert.equal(result.status, 0, `docker ${args[0]} failed: ${result.stderr}`);
  return result.stdout.trim();
}
const requests = `
const http=require('http');
http.createServer((req,res)=>{
 res.setHeader('Content-Type','application/json');
 if(req.url.startsWith('/api/app-updates/check')) res.end(JSON.stringify({updateAvailable:false,
   qa:{path:req.url,method:req.method,authorization:!!req.headers.authorization,cookie:!!req.headers.cookie}}));
 else {res.statusCode=404;res.end('{}');}
}).listen(4000,'0.0.0.0');`;

async function ready(base) {
  for (let attempt = 0; attempt < 30; attempt++) {
    try {
      const response = await fetch(`${base}/desktop-updates/check?platform=windows&channel=stable&build=150&version=1.0.6`,
        { signal: AbortSignal.timeout(1000) });
      // NGINX can listen before the disposable upstream has started. Other
      // responses still reach the assertions, and persistent 502/503 fail.
      if (![502, 503].includes(response.status)) return response;
      await response.arrayBuffer();
    } catch { /* Container starting. */ }
    await new Promise(resolve => setTimeout(resolve, 200));
  }
  throw Error('local proxy did not become ready');
}
// Stock NGINX has no Brotli module. Only this optional compression directive is
// stripped in the lab; routing is loaded from each actual application config.
function withoutBrotli(text) {
  return text.replace(/^\s*brotli_static[^;]*;\s*$/gm, '')
    .replace(/^\s*brotli_types\s[\s\S]*?;/gm, '');
}

try {
  docker('network', 'create', network);
  docker('run', '-d', '--name', backend, '--network', network, '--network-alias', 'daleventapos_backend',
    '--cpus', '1', '--memory', '128m', 'node:24-alpine', 'node', '-e', requests);
  for (const mode of ['static', 'runtime']) {
    const conf = resolve(evidence, `nginx-${mode}.conf`);
    const source = readFileSync(resolve(root, 'apps/fulltech_app/nginx.conf'), 'utf8');
    writeFileSync(conf, withoutBrotli(source));
    const entrypoint = resolve(evidence, 'entrypoint.sh');
    writeFileSync(entrypoint, withoutBrotli(readFileSync(resolve(root, 'apps/fulltech_app/docker-entrypoint.sh'), 'utf8')).replaceAll('\r\n', '\n'));
    const name = `${network}-${mode}`;
    containers.push(name);
    const args = ['run', '-d', '--name', name, '--network', network,
      '--cpus', '1', '--memory', '64m', '-p', '127.0.0.1::80',
      '--mount', `type=bind,source=${resolve(root, 'apps/fulltech_app/nginx-maps.conf')},target=/etc/nginx/conf.d/00-maps.conf,readonly`];
    if (mode === 'static') {
      args.push('--mount', `type=bind,source=${conf},target=/etc/nginx/conf.d/default.conf,readonly`);
    } else {
      args.push('--mount', `type=bind,source=${entrypoint},target=/lab-entrypoint.sh,readonly`,
        '-e', 'API_UPSTREAM_URL=http://daleventapos_backend:4000', '--entrypoint', '/bin/sh');
    }
    args.push('nginx:1.31.6-alpine');
    if (mode === 'runtime') args.push('/lab-entrypoint.sh');
    docker(...args);
    const port = docker('port', name, '80/tcp').split(':').at(-1);
    const base = `http://127.0.0.1:${port}`;
    const first = await ready(base);
    assert.equal(first.status, 200);
    assert.equal((await first.json()).updateAvailable, false);
    docker('exec', name, 'nginx', '-t');
    const response = await fetch(`${base}/desktop-updates/check?platform=windows&build=153`, {
      headers: { Authorization: 'fixture-not-a-credential', Cookie: 'fixture=ignored' } });
    assert.equal(response.status, 200);
    assert.match(response.headers.get('cache-control'), /no-store/);
    const data = await response.json();
    assert.equal(data.qa.path, '/api/app-updates/check?platform=windows&build=153');
    assert.equal(data.qa.method, 'GET');
    assert.equal(data.qa.authorization, false);
    assert.equal(data.qa.cookie, false);
    assert.equal((await fetch(`${base}/desktop-updates/check`, { method: 'POST', body: '{}' })).status, 403);
    assert.equal((await fetch(`${base}/desktop-updates/check/sales`)).status, 404);
    if (mode === 'runtime') {
      assert.equal((await fetch(`${base}/api/api/app-updates/check?platform=windows&build=150`)).status, 200);
    }
    console.log(`${mode}: PASS configuration, Docker routing, query, GET-only, no credentials, no-store, no arbitrary path`);
  }
  console.log('Local Docker acceptance PASS. No TLS edge, installer or production change simulated as verified.');
} finally {
  for (const name of [...containers, backend]) spawnSync('docker', ['rm', '-f', name], { stdio: 'ignore' });
  spawnSync('docker', ['network', 'rm', network], { stdio: 'ignore' });
}
