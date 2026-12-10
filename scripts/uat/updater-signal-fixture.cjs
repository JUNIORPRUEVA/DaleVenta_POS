// Synthetic localhost-only fixture. No production data or installer execution.
if (process.env.FULLPOS_UPDATER_SIGNAL_FIXTURE !== '1') {
  throw new Error('Explicit local updater fixture opt-in required');
}
const http = require('node:http');
const { randomBytes, randomUUID } = require('node:crypto');
const jwt = require('jsonwebtoken');
const { CatalogRealtimeRelayService } = require('../../apps/api/dist/products/catalog-realtime-relay.service');
const secret = randomBytes(32).toString('hex');
const companyId = randomUUID(), userId = randomUUID();
const relay = new CatalogRealtimeRelayService({ get: key => key === 'JWT_SECRET' ? secret : undefined });
let checks = 0;
const server = http.createServer((req, res) => {
  res.setHeader('Content-Type', 'application/json');
  if (req.url === '/fixture-session') {
    res.end(JSON.stringify({ companyId, userId,
      token: jwt.sign({ sub: userId, companyId, role: 'ADMIN' }, secret, { expiresIn: '10m' }) }));
  } else if (req.url === '/fixture-stats') {
    res.end(JSON.stringify({ checks, connections: relay.io?.sockets.sockets.size || 0 }));
  } else if (req.url === '/fixture-publish' && req.method === 'POST') {
    relay.emitOps('app-release.published', { eventId: 'native-fixture-release',
      platform: 'windows', channel: 'stable', buildNumber: 154 });
    res.end('{}');
  } else if (req.url.startsWith('/api/app-updates/check?')) {
    checks++;
    res.end('{"updateAvailable":false}');
  } else if (req.url === '/health') {
    res.end('{"fixture":true}');
  } else {
    res.statusCode = 404;
    res.end('{}');
  }
});
relay.attach(server);
server.listen(4004, '127.0.0.1');
