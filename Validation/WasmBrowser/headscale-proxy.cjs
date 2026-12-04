// Test-only same-origin bridge to the existing disposable TLS Headscale fixture.
// TLS verification uses its generated CA; browser TLS/CORS rules stay enabled.
const fs = require('node:fs');
const https = require('node:https');

function makeHeadscaleProxy(fixture, port, clients, onMapReady) {
  const ca = fs.readFileSync(`${fixture}/ca.pem`);
  const authKey = fs.readFileSync(`${fixture}/auth.key`, 'utf8').trim();
  if (!authKey || !Number.isInteger(port) || port < 1 || port > 65535) throw Error('Invalid fixture configuration');
  let announced = false;
  const options = { hostname: '127.0.0.1', servername: 'localhost', port, ca, agent: false, timeout: 15000 };
  function fail(response) { if (!response.headersSent) response.writeHead(502); response.end(); }
  return {
    request(request, response) {
      const url = new URL(request.url, 'http://localhost');
      if (url.pathname === '/fixture/config') {
        if (request.method !== 'GET' || !['initial', 'peer', 'restored'].includes(url.searchParams.get('mode'))) {
          response.writeHead(400); response.end(); return true;
        }
        response.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
        response.end(JSON.stringify({ authority: `localhost:${port}`, authKey: url.searchParams.get('mode') === 'restored' ? '' : authKey }));
        return true;
      }
      if (url.pathname === '/fixture/map-ready') {
        if (request.method !== 'POST' || announced) { response.writeHead(409); response.end(); return true; }
        announced = true;
        Promise.resolve().then(onMapReady).then(() => { response.writeHead(204); response.end(); }, () => fail(response));
        return true;
      }
      if (url.pathname !== '/control/key') return false;
      if (request.method !== 'GET' || url.search !== '?v=130') { response.writeHead(400); response.end(); return true; }
      const upstream = https.request({ ...options, path: '/key?v=130' }, incoming => {
        let count = 0;
        response.writeHead(incoming.statusCode, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
        incoming.on('data', bytes => {
          count += bytes.length;
          if (count > 65536) { upstream.destroy(); response.destroy(); }
          else response.write(bytes);
        });
        incoming.on('end', () => response.end());
        incoming.on('error', () => response.destroy());
      });
      upstream.on('timeout', () => upstream.destroy());
      upstream.on('error', () => fail(response));
      response.on('close', () => upstream.destroy());
      upstream.end();
      return true;
    },
    upgrade(request, socket, head) {
      const url = new URL(request.url, 'http://localhost');
      if (url.pathname !== '/control/ts2021') return false;
      if (request.headers.origin !== `http://${request.headers.host}` || request.url.length > 8192 || request.headers['sec-websocket-protocol'] !== 'tailscale-control-protocol'
          || !url.searchParams.has('X-Tailscale-Handshake')) { socket.destroy(); return true; }
      clients.add(socket);
      socket.on('close', () => clients.delete(socket));
      socket.on('error', () => socket.destroy());
      const upstream = https.request({
        ...options, path: '/ts2021' + url.search,
        headers: { ...request.headers, host: `localhost:${port}` },
      });
      upstream.on('upgrade', (response, remote, remoteHead) => {
        clients.add(remote);
        remote.on('close', () => { clients.delete(remote); socket.destroy(); });
        remote.on('error', () => socket.destroy());
        socket.on('close', () => remote.destroy());
        // Keep the upstream-negotiated protocol and accept hash unchanged.
        socket.write(`HTTP/1.1 101 Switching Protocols\r\n${Object.entries(response.headers).map(([key, value]) => `${key}: ${value}\r\n`).join('')}\r\n`);
        if (remoteHead.length) socket.write(remoteHead);
        if (head.length) remote.write(head);
        socket.pipe(remote); remote.pipe(socket);
      });
      upstream.on('response', response => { response.resume(); socket.destroy(); });
      upstream.on('timeout', () => upstream.destroy());
      upstream.on('error', () => socket.destroy());
      socket.on('close', () => upstream.destroy());
      upstream.end();
      return true;
    },
  };
}
module.exports = { makeHeadscaleProxy };
