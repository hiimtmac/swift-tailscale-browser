const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const { spawn, spawnSync } = require('node:child_process');
const http = require('node:http');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const fixture = process.env.SWIFT_TAILSCALE_BROWSER_HEADSCALE_FIXTURE;
let mapReady;
let proxy;
const live = process.argv.includes('--network');
const demo = process.argv.includes('--demo');
const engine = process.env.SWIFT_TAILSCALE_BROWSER_ENGINE || 'chromium';
if (!['chromium', 'firefox', 'webkit', 'safari'].includes(engine)) throw Error('Unknown browser engine');
if (engine !== 'chromium' && process.env.SWIFT_TAILSCALE_BROWSER_TRACE_DERP === '1') throw Error('DERP frame tracing requires Chromium');
const expectHTTP2 = process.env.SWIFT_TAILSCALE_EXPECT_HTTP2 === '1';
const tailnetAuthFile = process.env.SWIFT_TAILSCALE_BROWSER_TAILNET_AUTH_FILE;
const tailnetReconnect = process.env.SWIFT_TAILSCALE_BROWSER_TAILNET_RECONNECT === '1';
const tailnetRequested = Boolean(tailnetAuthFile || tailnetReconnect);
const tailnetDNS = process.env.SWIFT_TAILSCALE_BROWSER_TAILNET_DNS?.trim();
if (demo && !live) throw new Error('--demo requires --network');
if (expectHTTP2 && !live) throw new Error('SWIFT_TAILSCALE_EXPECT_HTTP2 requires --network');
if (process.argv.slice(2).some(arg => !['--network', '--demo'].includes(arg))) throw new Error('Usage: node Validation/WasmBrowser/run-browser.cjs [--network] [--demo]');
if (tailnetRequested && !tailnetDNS) throw new Error('Tailnet mode requires SWIFT_TAILSCALE_BROWSER_TAILNET_DNS with the exact target hostname');
const retainedProfile = process.env.SWIFT_TAILSCALE_BROWSER_PROFILE_DIRECTORY;
if (engine === 'safari' && retainedProfile) throw Error('Safari owns its automation profile; use an auth file for initial demo enrollment');
const port = Number(process.env.SWIFT_TAILSCALE_BROWSER_PORT || 0);
if (!Number.isInteger(port) || port < 0 || port > 65535) throw new Error('Invalid browser fixture port');
if (retainedProfile && (!tailnetRequested || !port)) throw new Error('Retained live profile requires tailnet mode and stable fixture port');
if (tailnetReconnect && !retainedProfile) throw new Error('Key-free reconnect requires a retained browser profile');
const profile = retainedProfile ? path.resolve(retainedProfile) : fs.mkdtempSync(path.join(os.tmpdir(), 'swift-tailscale-browser-profile-'));
if (retainedProfile) fs.mkdirSync(profile, { recursive: true, mode: 0o700 });
const stderr = fs.openSync(path.join(profile, 'chromium.log'), 'w');
const root = path.resolve(__dirname, '../..');
// Demo mode serves the sibling examples package's wasm app under /Examples/.
const examples = path.resolve(root, '../swift-tailscale-examples');
// Reject a stale demo that still imports the retired library host modules.
function checkDemoPackage() {
  assert.ok(fs.existsSync(path.join(examples, 'wasm/Package/node_modules/@bjorn3/browser_wasi_shim/dist/index.js')),
    'Demo runtime dependency missing; install the packaged npm dependencies after rebuilding');
  const module = new WebAssembly.Module(fs.readFileSync(path.join(examples, 'wasm/Package/BrowserDemo.wasm')));
  assert.ok(WebAssembly.Module.imports(module).every(item => item.module !== 'TailscaleBrowser'),
    'Demo still uses the retired library JS imports; rebuild the demo');
  const bridge = fs.readFileSync(path.join(examples, 'wasm/Package/bridge-js.js'), 'utf8');
  assert.ok(!bridge.includes('bridge-js-modules/TailscaleBrowser/'), 'Stale demo JS bridge; rebuild the demo');
}
const server = http.createServer((request, response) => {
  if (proxy?.request(request, response)) return;
  const route = new URL(request.url, 'http://localhost');
  if (route.pathname === '/fixture/tailnet' && tailnetRequested) {
    if (request.method !== 'GET') { response.writeHead(405); response.end(); return; }
    // Keys enter the page in memory only. Reload receives no key at all.
    const authKey = (route.searchParams.get('mode') === 'reload' || tailnetReconnect) ? '' : fs.readFileSync(tailnetAuthFile, 'utf8').trim();
    if (authKey.length > 4096) { response.writeHead(500); response.end(); return; }
    response.writeHead(200, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
    response.end(JSON.stringify({ authKey, hostname: tailnetDNS }));
    return;
  }
  const pathname = new URL(request.url, "http://localhost").pathname;
  const demoFile = demo && pathname.startsWith('/Examples/wasm/');
  const base = demoFile ? examples : root;
  const file = path.resolve(base, `.${decodeURIComponent(demoFile ? pathname.slice('/Examples'.length) : pathname)}`);
  const allowed = (demoFile ? ['wasm'] : ['Validation/WasmBrowser', '.build/wasm-browser/Package']).some(prefix => file.startsWith(path.join(base, prefix) + path.sep));
  if (!allowed || !file.startsWith(base + path.sep)) { response.writeHead(403); response.end(); return; }
  const mime = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm', '.json': 'application/json' };
  fs.readFile(file, (error, bytes) => {
    if (error) { response.writeHead(404); response.end(); return; }
    response.writeHead(200, { 'Content-Type': mime[path.extname(file)] || 'application/octet-stream' });
    response.end(bytes);
  });
});

// Minimal loopback fixture, not a reusable WebSocket server. No compression;
// bounded masked client frames, binary continuation, Ping and Close only.
const clients = new Set();
let echoBytes = 0;
function frame(opcode, bytes) {
  const header = Buffer.alloc(bytes.length < 126 ? 2 : 4);
  header[0] = 0x80 | opcode;
  if (header.length === 2) header[1] = bytes.length;
  else { header[1] = 126; header.writeUInt16BE(bytes.length, 2); }
  return Buffer.concat([header, bytes]);
}
server.on('upgrade', (request, socket, head) => {
  if (proxy?.upgrade(request, socket, head)) return;
  if (request.url !== '/echo' || request.headers['sec-websocket-protocol'] !== 'fixture' || !request.headers['sec-websocket-key']) {
    socket.destroy(); return;
  }
  const accept = crypto.createHash('sha1').update(request.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
  socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\nSec-WebSocket-Protocol: fixture\r\n\r\n`);
  clients.add(socket); socket.on('close', () => clients.delete(socket)); socket.on('error', () => socket.destroy());
  let input = Buffer.alloc(0), chunks = [], chunkBytes = 0;
  function receive(bytes) {
    input = Buffer.concat([input, bytes]);
    if (input.length > 256 * 1024) { socket.destroy(); return; }
    while (input.length >= 2) {
      const first = input[0], opcode = first & 15, final = (first & 0x80) !== 0;
      if ((first & 0x70) || !(input[1] & 0x80)) { socket.destroy(); return; }
      let size = input[1] & 127, offset = 2;
      if (size === 126) { if (input.length < 4) return; size = input.readUInt16BE(2); offset = 4; }
      else if (size === 127) {
        if (input.length < 10) return;
        const wide = input.readBigUInt64BE(2); if (wide > 128n * 1024n) { socket.destroy(); return; }
        size = Number(wide); offset = 10;
      }
      if (size > 128 * 1024) { socket.destroy(); return; }
      if (input.length < offset + 4 + size) return;
      const mask = input.subarray(offset, offset + 4);
      const payload = Buffer.from(input.subarray(offset + 4, offset + 4 + size));
      for (let i = 0; i < size; i++) payload[i] ^= mask[i % 4];
      input = input.subarray(offset + 4 + size);
      if (opcode === 8) { socket.end(frame(8, payload.subarray(0, 125))); return; }
      if (opcode === 9 && final && size <= 125) { socket.write(frame(10, payload)); continue; }
      if ((opcode !== 2 && opcode !== 0) || (opcode === 0 && !chunks.length) || (opcode === 2 && chunks.length)) { socket.destroy(); return; }
      chunks.push(payload); chunkBytes += size;
      if (chunkBytes > 128 * 1024) { socket.destroy(); return; }
      if (!final) continue;
      const message = Buffer.concat(chunks); chunks = []; chunkBytes = 0;
      echoBytes += message.length;
      const response = message.map(byte => byte ^ 0x5a);
      // Deliberately use independent WebSocket messages as stream fragments.
      for (let start = 0; start < response.length; start += 251) socket.write(frame(2, response.subarray(start, start + 251)));
    }
  }
  socket.on('data', receive); if (head.length) receive(head);
});
const derpTrace = process.env.SWIFT_TAILSCALE_BROWSER_TRACE_DERP === '1' ? new Map() : null;
function traceDERP(message) {
  if (!derpTrace) return;
  const event = message.params;
  if (message.method === 'Network.webSocketCreated') {
    const url = new URL(event.url);
    if (url.pathname === '/derp') derpTrace.set(event.requestId, { host: url.hostname, counts: {}, destinations: new Set(), goneReasons: [], tx: Buffer.alloc(0), rx: Buffer.alloc(0) });
    return;
  }
  const entry = derpTrace.get(event?.requestId);
  if (!entry || !['Network.webSocketFrameSent', 'Network.webSocketFrameReceived'].includes(message.method) || event.response.opcode !== 2) return;
  const direction = message.method === 'Network.webSocketFrameSent' ? 'tx' : 'rx';
  entry[direction] = Buffer.concat([entry[direction], Buffer.from(event.response.payloadData, 'base64')]);
  if (entry[direction].length > 1024 * 1024) throw Error('DERP diagnostic buffer limit');
  while (entry[direction].length >= 5) {
    const input = entry[direction], type = input[0], length = input.readUInt32BE(1);
    if (length > 1024 * 1024) throw Error('DERP diagnostic frame limit');
    if (input.length < 5 + length) return;
    const body = input.subarray(5, 5 + length);
    entry[direction] = input.subarray(5 + length);
    const name = direction + type;
    entry.counts[name] = (entry.counts[name] || 0) + 1;
    if (type === 4 && length >= 36) {
      if (entry.destinations.size < 32) entry.destinations.add(body.subarray(28, 32).toString('hex'));
      const wireType = 'wg' + body[32];
      entry.counts[wireType] = (entry.counts[wireType] || 0) + 1;
    }
    if (type === 8 && length >= 33 && entry.goneReasons.length < 16) entry.goneReasons.push(body[32]);
  }
}
const pending = new Map();
let serial = 0;
let chrome;
let alternateBrowser;

let browserFailure;
function browserRSS() {
  if (process.platform !== 'linux' || process.env.SWIFT_TAILSCALE_BROWSER_MEASURE !== '1') return null;
  const sample = spawnSync('ps', ['-eo', 'pid=,ppid=,rss=,comm='], { encoding: 'utf8' });
  if (sample.status !== 0) throw Error('Browser memory sample failed');
  const rows = sample.stdout.trim().split('\n').map(line => {
    const match = /^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.+)$/.exec(line);
    if (!match) throw Error('Invalid process memory sample');
    return { pid: Number(match[1]), parent: Number(match[2]), bytes: Number(match[3]) * 1024, name: match[4] };
  });
  function descendants(root) {
    const selected = new Set([root]);
    for (let changed = true; changed;) {
      changed = false;
      for (const row of rows) if (selected.has(row.parent) && !selected.has(row.pid)) { selected.add(row.pid); changed = true; }
    }
    return selected;
  }
  const owned = descendants(process.pid);
  const root = chrome?.pid || rows.find(row => owned.has(row.pid) && /^(firefox|MiniBrowser)/.test(row.name))?.pid;
  if (!root) throw Error('Owned browser process not found for memory sample');
  const selected = descendants(root);
  // RSS sums count shared pages more than once; this is not PSS or peak memory.
  return rows.filter(row => selected.has(row.pid)).reduce((sum, row) => sum + row.bytes, 0);
}
function failBrowser(error) {
  browserFailure ??= error;
  for (const waiter of pending.values()) waiter.reject(browserFailure);
  pending.clear();
}
const timeout = setTimeout(() => { console.error('Browser probe timeout'); chrome?.kill(); void alternateBrowser?.close(); }, tailnetRequested ? 180000 : 90000);
function call(method, params = {}, sessionId) {
  if (alternateBrowser) return alternateBrowser.call(method, params, sessionId);
  return new Promise((resolve, reject) => {
    if (browserFailure) { reject(browserFailure); return; }
    const id = ++serial;
    pending.set(id, { resolve, reject });
    chrome.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + '\0');
  });
}
(async () => {
  try {
    if (demo) checkDemoPackage();
    if (fixture) proxy = require('./headscale-proxy.cjs').makeHeadscaleProxy(fixture, Number(process.env.SWIFT_TAILSCALE_BROWSER_HEADSCALE_PORT), clients, () => mapReady());
    await new Promise(resolve => server.listen(port, '127.0.0.1', resolve));
    if (engine !== 'chromium') {
      alternateBrowser = engine === 'safari'
        ? await require('./safari-driver.cjs')()
        : await require('./playwright-driver.cjs')({ engine, profile });
    } else {
    chrome = spawn(process.env.CHROMIUM_PATH || 'chromium', [
      '--headless', '--disable-gpu', '--remote-debugging-pipe',
      ...(process.env.CHROMIUM_NO_SANDBOX === '1' ? ['--no-sandbox'] : []),
      `--user-data-dir=${profile}`, '--no-first-run', '--no-default-browser-check',
    ], {
      stdio: ['ignore', 'ignore', stderr, 'pipe', 'pipe'],
      env: process.env,
    });
    // Pipe errors otherwise become uncaught events and bypass the finally
    // block, leaving the profile and HTTP fixture behind on launch failure.
    chrome.stdio[3].on('error', failBrowser);
    chrome.stdio[4].on('error', failBrowser);
    chrome.on('error', failBrowser);
    chrome.on('exit', () => failBrowser(Error('Chromium exited; check executable and shared libraries')));
    let buffer = '';
    chrome.stdio[4].on('data', data => {
      buffer += data.toString();
      let end;
      while ((end = buffer.indexOf('\0')) >= 0) {
        const message = JSON.parse(buffer.slice(0, end)); buffer = buffer.slice(end + 1);
        traceDERP(message);
        if (message.method === 'Runtime.exceptionThrown') {
          const details = message.params.exceptionDetails;
          // Fixed runtime diagnostics only: never dump arbitrary exception
          // values, console arguments, credentials or peer state.
          const exception = details.exception;
          const trapped = exception?.className === 'RuntimeError';
          console.error(JSON.stringify({ browserException: exception?.className || details.text,
            ...(trapped ? { runtime: exception.description?.split('\n')[0] } : {}),
            frames: details.stackTrace?.callFrames?.slice(0, 8).map(frame => ({ function: frame.functionName, line: frame.lineNumber, column: frame.columnNumber })) }));
          if (trapped) {
            for (const waiter of pending.values()) waiter.reject(Error('Wasm runtime trapped; see bounded runtime trace'));
            pending.clear();
          }
        }
        const waiter = pending.get(message.id);
        if (waiter) { pending.delete(message.id); message.error ? waiter.reject(message.error) : waiter.resolve(message.result); }
      }
    });
    }
    const version = await call('Browser.getVersion');
    let peerSession;
    mapReady = async () => {
      const { browserContextId } = await call('Target.createBrowserContext');
      const { targetId } = await call('Target.createTarget', { browserContextId, url: `http://127.0.0.1:${server.address().port}/Validation/WasmBrowser/browser.html?identityOnly=1&headscale=peer` });
      const attached = await call('Target.attachToTarget', { targetId, flatten: true });
      peerSession = attached.sessionId;
    };
    const { targetId } = await call('Target.createTarget', { url: demo ? `http://127.0.0.1:${server.address().port}/Examples/wasm/index.html` : `http://127.0.0.1:${server.address().port}/Validation/WasmBrowser/browser.html?echo=1${live ? "&network=1" : ""}${fixture ? "&headscale=initial" : ""}${tailnetRequested ? "&tailnet=initial" : ""}${process.env.SWIFT_TAILSCALE_BROWSER_TRACE_TIMERS === "1" ? "&traceTimers=1" : ""}${process.env.SWIFT_TAILSCALE_BROWSER_MEASURE === "1" ? "&measure=1" : ""}` });
    const { sessionId } = await call('Target.attachToTarget', { targetId, flatten: true });
    await call('Runtime.enable', {}, sessionId);
    if (derpTrace) await call('Network.enable', {}, sessionId);
    for (let attempt = 0; attempt < 50; attempt += 1) {
      const ready = await call('Runtime.evaluate', {
        expression: 'document.readyState === "complete" && location.origin.startsWith("http://127.0.0.1:")',
        returnByValue: true,
      }, sessionId).catch(() => null);
      if (ready?.result?.value === true) break;
      if (attempt === 49) throw Error('Local page did not load');
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    if (demo) {
      if (!tailnetRequested) throw Error('--demo requires a tailnet auth file or key-free reconnect mode');
      await require('./demo-checks.cjs')({ call, sessionId, version });
      return;
    }
    const result = await call('Runtime.evaluate', {
      awaitPromise: true, returnByValue: true,
      expression: `(async () => {
        for (let i = 0; i < 800; i++) {
          if (globalThis.browserChecksResult) return globalThis.browserChecksResult;
          await globalThis.browserFixturePause(100);
        }
        throw new Error("Swift Wasm browser check timed out during " + (globalThis.browserPhase || "startup") + " " + JSON.stringify({tailnet: globalThis.browserTailnetFixtureStage, client: globalThis.browserTLSFixtureClient, server: globalThis.browserTLSFixtureServer, tcp: globalThis.browserTCPFixtureStage, clock: globalThis.browserClockFixtureStage, loop: globalThis.browserLoopFixtureStage, timers: globalThis.browserTimerTrace}));
      })()`
    }, sessionId);
    if (result.exceptionDetails) throw Error(JSON.stringify(result.exceptionDetails));
    if (result.result.value?.error) throw Error(result.result.value.error + ' ' + JSON.stringify({phase: result.result.value.phase, tailnet: result.result.value.tailnetStage, worker: result.result.value.tailnetFailure, traffic: result.result.value.tailnetTraffic}));
    const browserProcessTreeRSSAfterChecksBytes = browserRSS();
    assert.equal(result.result.value?.earlyPolicyChecks, 3);
    assert.equal(result.result.value?.channelChecks, 7);
    assert.equal(result.result.value?.identityChecks, 11);
    assert.equal(result.result.value?.controlModelChecks, 3);
    assert.equal(result.result.value?.lifecycleChecks, 8);
    assert.equal(result.result.value?.swiftHostChecks, 24);
    assert.equal(result.result.value?.identityStorageChecks, 9);
    assert.equal(result.result.value?.runtimeClaimChecks, 4);
    assert.equal(result.result.value?.swiftTransportChecks, 21);
    assert.ok(result.result.value?.clockMilliseconds >= 5, 'Swift browser clock did not advance');
    assert.ok(result.result.value?.clockHostMilliseconds >= 5, 'Browser clock sleep returned early');
    if (process.env.SWIFT_TAILSCALE_EXPECT_TLS === "1") {
      assert.equal(result.result.value?.tlsChecks, 4);
      assert.equal(result.result.value?.https?.status, 200);
      assert.equal(result.result.value?.https?.tls, true);
      assert.ok(result.result.value?.https?.firstPackets >= 2);
      assert.ok(result.result.value?.https?.secondPackets >= 2);
    }
    const firstIdentity = result.result.value?.identity;
    if (!retainedProfile) assert.equal(firstIdentity?.created, true);
    else assert.equal(typeof firstIdentity?.created, 'boolean');
    for (const key of ['machine', 'node', 'networkLock', 'discovery']) assert.equal(typeof firstIdentity[key], 'string');
    assert.equal(result.result.value?.cryptoChecks, 6);
    assert.equal(result.result.value?.wireGuardChecks, 6);
    assert.equal(result.result.value?.hybridWireGuardChecks, 6);
    const handshakes = result.result.value?.handshakeMicroseconds;
    assert.ok(handshakes?.classic > 0 && handshakes?.hybrid > 0, 'handshake measurement missing');
    console.log(`handshake exchange: classic ${handshakes.classic} µs, hybrid ${handshakes.hybrid} µs`);
    assert.equal(result.result.value?.tcpChecks, 1);
    assert.ok(result.result.value?.tcp?.firstPackets >= 2);
    assert.ok(result.result.value?.tcp?.secondPackets >= 2);
    assert.equal(result.result.value?.echoChecks, 4);
    if (live) {
      assert.equal(result.result.value?.networkChecks, 3);
      assert.equal(result.result.value?.noiseChecks, 2);
      assert.equal(result.result.value?.derpChecks, 6);
      assert.equal(result.result.value?.wireGuardRelayChecks, 6);
      assert.equal(result.result.value?.hybridWireGuardRelayChecks, 6);
      if (expectHTTP2) {
        assert.equal(result.result.value?.controlFlowChecks, 1);
        assert.equal(result.result.value?.http2Checks, 1);
        assert.equal(result.result.value?.http2Status, 302);
      }
    }
    assert.equal(result.result.value?.remainingHandles, 0);
    if (tailnetRequested) {
      assert.equal(result.result.value?.tailnetAuthKeyProvided, !tailnetReconnect);
      assert.ok(result.result.value?.tailnet?.nodeID > 0);
      assert.ok(result.result.value?.tailnet?.second > result.result.value?.tailnet?.first);
      if (process.env.SWIFT_TAILSCALE_BROWSER_HB_DIAGNOSTICS_LOG) {
        const peer = 'Browser peer: id=' + result.result.value.tailnet.nodeID + ' ';
        let observed = false;
        // The peer observer runs independently of the packet path. Its printed
        // update may follow a completed HTTPS response; bound the observation.
        for (let attempt = 0; attempt < 40; attempt++) {
          const native = fs.readFileSync(process.env.SWIFT_TAILSCALE_BROWSER_HB_DIAGNOSTICS_LOG, 'utf8');
          observed = native.split('\n').some(line => line.startsWith(peer) && line.includes(' region=1 ') && line.endsWith('status=online'));
          if (observed) break;
          await new Promise(resolve => setTimeout(resolve, 50));
        }
        assert.ok(observed, 'HB must observe the browser home region through control');
      }
    }
    assert.equal(echoBytes, 66394);
    if (fixture) {
      assert.equal(result.result.value?.authKeyProvided, true);
      assert.equal(result.result.value?.enrollment?.deniedKeyRejected, true);
      assert.equal(result.result.value?.enrollment?.peers, 1);
      assert.ok(result.result.value.enrollment.mapMessages >= 2);
      assert.ok(peerSession, 'Second browser context was not started');
      const peer = await call('Runtime.evaluate', {
        awaitPromise: true, returnByValue: true,
        expression: `(async () => {
          for (let i = 0; i < 200; i++) {
            if (globalThis.browserChecksResult) return globalThis.browserChecksResult;
            await globalThis.browserFixturePause(100);
          }
          throw new Error('Peer did not consume map');
        })()`,
      }, peerSession);
      assert.equal(peer.exceptionDetails, undefined);
      assert.equal(peer.result.value?.error, undefined);
      assert.equal(peer.result.value?.enrollment?.peers, 1);
      assert.equal(peer.result.value?.remainingHandles, 0);
      assert.notEqual(peer.result.value?.enrollment?.nodeID, result.result.value.enrollment.nodeID);
    }
    // A new document and Swift/Wasm instance must restore the same identity.
    // Only public keys cross the automation boundary; private storage is not logged.
    await call('Page.enable', {}, sessionId);
    await call('Page.navigate', {
      url: `http://127.0.0.1:${server.address().port}/Validation/WasmBrowser/browser.html?identityOnly=1${live ? "&network=1" : ""}${fixture ? "&headscale=restored" : ""}${tailnetRequested ? "&tailnet=reload" : ""}`,
    }, sessionId);
    let restored;
    for (let attempt = 0; attempt < (tailnetRequested ? 600 : 300); attempt++) {
      const next = await call('Runtime.evaluate', {
        expression: 'new URLSearchParams(location.search).has("identityOnly") && globalThis.browserChecksResult',
        returnByValue: true,
      }, sessionId).catch(() => null);
      if (next?.result?.value) { restored = next.result.value; break; }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    assert.ok(restored, 'Reloaded identity check did not complete');
    assert.equal(restored.error, undefined);
    assert.equal(restored.earlyPolicyChecks, 3);
    assert.equal(restored.channelChecks, 7);
    assert.equal(restored.identityChecks, 11);
    assert.equal(restored.controlModelChecks, 3);
    assert.equal(restored.lifecycleChecks, 8);
    assert.equal(restored.swiftHostChecks, 24);
    assert.equal(restored.identityStorageChecks, 9);
    assert.equal(restored.runtimeClaimChecks, 4);
    assert.equal(restored.swiftTransportChecks, 21);
    assert.equal(restored.identity.created, false);
    for (const key of ['machine', 'node', 'networkLock']) assert.equal(restored.identity[key], firstIdentity[key]);
    assert.notEqual(restored.identity.discovery, firstIdentity.discovery);
    assert.equal(restored.remainingHandles, 0);
    if (tailnetRequested) {
      assert.equal(restored.tailnetAuthKeyProvided, false);
      assert.equal(restored.tailnet?.nodeID, result.result.value.tailnet.nodeID);
      assert.ok(restored.tailnet?.first > result.result.value.tailnet.second);
      assert.ok(restored.tailnet?.second > restored.tailnet.first);
    }
    if (live) assert.equal(restored.noiseChecks, 2);
    if (expectHTTP2) {
      assert.equal(restored.http2Checks, 1);
      assert.equal(restored.http2Status, 302);
    }
    if (fixture) {
      assert.equal(restored.authKeyProvided, false);
      assert.equal(restored.enrollment?.nodeID, result.result.value.enrollment.nodeID);
      assert.equal(restored.enrollment?.peers, 1);
      assert.equal(restored.enrollment?.deniedKeyRejected, false);
      fs.writeFileSync(path.join(fixture, 'browser-result.json'), JSON.stringify({
        nodeID: restored.enrollment.nodeID, peers: 1, incrementalMap: true, identityReload: true, authKeyOnReload: false,
      }) + '\n', { mode: 0o600 });
    }
    // Corruption must surface as a redacted failure, leaving all stored bytes intact.
    const preserved = await call('Runtime.evaluate', {
      awaitPromise: true, returnByValue: true,
      expression: `(async () => {
        const { instantiate } = await import('../../.build/wasm-browser/Package/instantiate.js');
        const { defaultBrowserSetup } = await import('../../.build/wasm-browser/Package/platforms/browser.js');
        const app = await instantiate(await defaultBrowserSetup({
          module: fetch('../../.build/wasm-browser/Package/WasmBrowser.wasm'), getImports: () => ({}),
        }));
        const key = 'swift_tailscale.browser.identity.v1:controlplane.tailscale.com:default';
        const saved = localStorage.getItem(key);
        const fields = Object.keys(JSON.parse(saved)).sort();
        if (JSON.stringify(fields) !== JSON.stringify(['machineKey', 'networkLockKey', 'nodeKey', 'version']))
          throw new Error('Unexpected identity storage fields');
        localStorage.setItem('swift_tailscale.validation.unrelated', 'keep');
        localStorage.setItem(key, 'corrupt-private-fixture');
        let rejected = false;
        try { await app.exports.browserIdentitySummary(); }
        catch (error) { rejected = String(error).includes('Browser identity could not be loaded or saved') && !String(error).includes('corrupt-private-fixture'); }
        const preserved = localStorage.getItem(key) === 'corrupt-private-fixture';
        const unrelated = localStorage.getItem('swift_tailscale.validation.unrelated') === 'keep';
        localStorage.setItem(key, saved);
        localStorage.removeItem('swift_tailscale.validation.unrelated');
        return rejected && preserved && unrelated;
      })()`,
    }, sessionId);
    if (preserved.exceptionDetails) throw Error(JSON.stringify(preserved.exceptionDetails));
    assert.equal(preserved.result.value, true);
    const { identity, ...counts } = result.result.value;
    if (browserProcessTreeRSSAfterChecksBytes !== null) counts.browserProcessTreeRSSAfterChecksBytes = browserProcessTreeRSSAfterChecksBytes;
    console.log(JSON.stringify({ browser: version.product, ...counts, identityReload: true, ...(live ? { reloadedNoiseChecks: restored.noiseChecks } : {}), ...(expectHTTP2 ? { reloadedHTTP2Checks: restored.http2Checks, reloadedHTTP2Status: restored.http2Status } : {}), corruptIdentityPreserved: true, echoBytes }, null, 2));
  } finally {
    clearTimeout(timeout);
    if (derpTrace) console.error(JSON.stringify({derpTrace: [...derpTrace.values()].map(({host, counts, destinations, goneReasons}) => ({host, counts, destinations: [...destinations], goneReasons}))}));
    chrome?.kill();
    await alternateBrowser?.close();
    for (const socket of clients) socket.destroy();
    await new Promise(resolve => server.close(resolve));
    if (chrome?.pid && chrome.exitCode === null && chrome.signalCode === null) {
      await new Promise(resolve => {
        const timer = setTimeout(resolve, 5000);
        chrome.once('exit', () => { clearTimeout(timer); resolve(); });
      });
    }
    fs.closeSync(stderr);
    if (!retainedProfile) {
      try {
        await fs.promises.rm(profile, { recursive: true, force: true, maxRetries: 10, retryDelay: 100 });
      } catch (error) {
        // Cleanup must not replace the browser/assertion failure being unwound.
        console.error('Temporary browser profile cleanup failed:', error);
        process.exitCode = 1;
      }
    }
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
