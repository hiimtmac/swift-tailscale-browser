// Development probe only: one pending read per handle and bounded UDP queues.
// Node owns sockets and payloads across asynchronous operations.
import net from "node:net";
import dgram from "node:dgram";

const sockets = new Map();
let nextHandle = 1;

function entry(handle, kind) {
    const state = sockets.get(handle);
    if (!state || (kind && state.kind !== kind)) throw new Error("Invalid socket handle");
    return state;
}

function register(socket, kind) {
    const handle = nextHandle++;
    const state = { socket, kind, pending: null, error: null, ended: false, queue: [] };
    sockets.set(handle, state);
    socket.on("error", error => {
        state.error = error;
        state.pending?.();
    });
    if (kind === "tcp") {
        socket.on("readable", () => state.pending?.());
        socket.on("end", () => { state.ended = true; state.pending?.(); });
    } else {
        socket.on("message", (bytes, peer) => {
            if (peer.address !== "127.0.0.1") return;
            if (state.queue.length === 16) {
                state.error = new Error("UDP queue overflow");
            } else {
                state.queue.push({ bytes, peer });
            }
            state.pending?.();
        });
    }
    return handle;
}

export function connectTCP(port) {
    return new Promise((resolve, reject) => {
        const socket = net.createConnection({ host: "127.0.0.1", port, allowHalfOpen: true });
        const fail = error => { socket.destroy(); reject(error); };
        socket.once("error", fail);
        socket.once("connect", () => {
            socket.removeListener("error", fail);
            resolve(register(socket, "tcp"));
        });
    });
}

export function writeTCP(handle, bytes) {
    const { socket } = entry(handle, "tcp");
    // Copy before handing data to Node's asynchronous write queue.
    const owned = Buffer.from(bytes);
    return new Promise((resolve, reject) => {
        socket.write(owned, error => error ? reject(error) : resolve());
    });
}

function receive(state, take) {
    if (state.pending) throw new Error("Overlapping reads");
    return new Promise((resolve, reject) => {
        const poll = () => {
            if (state.error) { state.pending = null; reject(state.error); return; }
            const result = take();
            if (result !== null) { state.pending = null; resolve(result); }
        };
        state.pending = poll;
        poll();
    });
}

export function readTCP(handle, maximum) {
    if (!Number.isInteger(maximum) || maximum < 1 || maximum > 65536) {
        throw new Error("Invalid read bound");
    }
    const state = entry(handle, "tcp");
    return receive(state, () => {
        if (state.socket.readableLength) {
            return state.socket.read(Math.min(maximum, state.socket.readableLength));
        }
        return state.ended ? new Uint8Array() : null;
    });
}

export function endTCP(handle) {
    const { socket } = entry(handle, "tcp");
    return new Promise((resolve, reject) => {
        socket.end(error => error ? reject(error) : resolve());
    });
}

export function openUDP() {
    return new Promise((resolve, reject) => {
        const socket = dgram.createSocket("udp4");
        const fail = error => { socket.close(); reject(error); };
        socket.once("error", fail);
        socket.bind(0, "127.0.0.1", () => {
            socket.removeListener("error", fail);
            resolve(register(socket, "udp"));
        });
    });
}

export function sendUDP(handle, port, bytes) {
    const { socket } = entry(handle, "udp");
    const owned = Buffer.from(bytes);
    return new Promise((resolve, reject) => {
        socket.send(owned, port, "127.0.0.1", error => error ? reject(error) : resolve());
    });
}

export function receiveUDP(handle) {
    const state = entry(handle, "udp");
    return receive(state, () => state.queue.length ? state.queue.shift().bytes : null);
}

export function closeSocket(handle) {
    const state = sockets.get(handle);
    if (!state) return;
    sockets.delete(handle);
    state.error = new Error("Socket aborted");
    state.pending?.();
    if (state.kind === "tcp") state.socket.destroy();
    else state.socket.close();
}

export function failSynchronously() { throw new Error("SyncFailure"); }
export function failAsynchronously() { return Promise.reject(new Error("AsyncFailure")); }
export async function asyncIdentity(value) { return value; }
export function rejectSynchronously() { throw new Error("SyncFailure"); }
export function rejectAsynchronously() { return Promise.reject(new Error("AsyncFailure")); }

export function resourceCount() { return sockets.size; }
export function closeAll() { for (const handle of sockets.keys()) closeSocket(handle); }
