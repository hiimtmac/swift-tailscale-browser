import assert from "node:assert/strict";
import net from "node:net";
import dgram from "node:dgram";
import { once } from "node:events";
import { pathToFileURL } from "node:url";
import path from "node:path";

const packagePath = path.resolve(process.argv[2] ?? ".build/wasm-networking/ordinary/Package");
const clients = new Set();
let tcpBytes = 0;
let udpMessages = 0;
const tcp = net.createServer({ allowHalfOpen: true }, socket => {
    clients.add(socket);
    socket.on("close", () => clients.delete(socket));
    socket.on("error", error => { throw error; });
    socket.on("data", bytes => {
        tcpBytes += bytes.length;
        const response = bytes.map(byte => byte ^ 0xa5);
        // Split writes; Swift must handle arbitrary stream boundaries.
        for (let start = 0; start < response.length; start += 251) {
            socket.write(response.subarray(start, start + 251));
        }
    });
    socket.on("end", () => socket.end(Buffer.from([0, 255, 72, 65, 76, 70])));
});
const udp = dgram.createSocket("udp4");
udp.on("message", (bytes, peer) => {
    udpMessages += 1;
    udp.send(bytes.map(byte => byte ^ 0x5a), peer.port, peer.address);
});
const refusal = net.createServer();
const timeout = setTimeout(() => { throw new Error("Networking probe timed out"); }, 30000);
let host;
try {
    tcp.listen(0, "127.0.0.1");
    udp.bind(0, "127.0.0.1");
    refusal.listen(0, "127.0.0.1");
    await Promise.all([once(tcp, "listening"), once(udp, "listening"), once(refusal, "listening")]);
    const refusedPort = refusal.address().port;
    await new Promise(resolve => refusal.close(resolve));
    const { init } = await import(pathToFileURL(path.join(packagePath, "index.js")));
    host = await import(pathToFileURL(path.join(
        packagePath, "bridge-js-modules/WasmNetworking/JavaScript/transport.mjs")));
    const app = await init();
    if (process.argv.includes("--exception-regression")) {
        assert.equal(await app.exports.runSynchronousExceptionRegression(), 2);
        console.log("PASS: synchronous exception regression");
    }
    const checks = await app.exports.runProbe(tcp.address().port, udp.address().port, refusedPort);
    assert.equal(checks, 16);
    assert.equal(tcpBytes, 69888);
    assert.equal(udpMessages, 5);
    assert.equal(host.resourceCount(), 0, "Host resource leaked");
    console.log(`PASS: ${checks} Swift scenarios; ${tcpBytes} TCP bytes; ${udpMessages} UDP datagrams`);
} finally {
    clearTimeout(timeout);
    host?.closeAll();
    for (const client of clients) client.destroy();
    if (tcp.listening) await new Promise(resolve => tcp.close(resolve));
    try { udp.close(); } catch {}
    if (refusal.listening) await new Promise(resolve => refusal.close(resolve));
}
