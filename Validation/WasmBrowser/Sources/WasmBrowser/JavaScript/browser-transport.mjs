// Validation-only loopback signal; never shipped by TailscaleBrowser.
export async function browserFixtureMapReady(url) {
    const target = new URL(url);
    if (target.origin !== globalThis.location.origin || target.hostname !== '127.0.0.1' || target.pathname !== '/fixture/map-ready')
        throw new Error('Expected loopback fixture event');
    const response = await fetch(target, { method: 'POST', credentials: 'omit', signal: AbortSignal.timeout(15000) });
    if (!response.ok) throw new Error('Fixture event failed');
}

// Compile-only import used by known-failures/AsyncTypedArrayWrite.swift.
export async function browserWriteSocket(handle, bytes) {
    throw new Error("Compile-only async typed-array probe");
}
