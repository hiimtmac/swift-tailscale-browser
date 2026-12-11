// Browser-only doubles for the Swift host implementation. No production logic.
export function swiftHostFixtures() {
    const values = new Map([['unrelated', 'keep']]);
    const events = new EventTarget();
    let releaseBarrier, finishRelease, releaseStarted, notifyRelease;
    let restoreTimers, timerStarted, notifyTimer;
    const timers = new Set();
    const locks = {
        held: false,
        async request(name, options, body) {
            if (name !== 'swift_tailscale.browser.identity.owner.v1:validation' || options.mode !== 'exclusive' || options.ifAvailable !== true)
                throw Error('Incorrect Web Locks request');
            if (this.held) return body(null);
            this.held = true;
            try { return await body({ name }); }
            finally {
                notifyRelease?.();
                await releaseBarrier;
                this.held = false;
            }
        },
    };
    const fixture = {
        startClockTracking() {
            const schedule = globalThis.setTimeout, cancel = globalThis.clearTimeout;
            timerStarted = new Promise(resolve => { notifyTimer = resolve; });
            globalThis.setTimeout = (body, delay, ...args) => {
                const id = schedule(() => { timers.delete(id); body(...args); }, delay);
                timers.add(id); notifyTimer(); return id;
            };
            globalThis.clearTimeout = id => { timers.delete(id); cancel(id); };
            restoreTimers = () => { globalThis.setTimeout = schedule; globalThis.clearTimeout = cancel; };
        },
        timerStarted() { return timerStarted; },
        get pendingTimers() { return timers.size; },
        stopClockTracking() { restoreTimers(); },
        locks, events,
        emit(name, persisted) { events.dispatchEvent(Object.assign(new Event(name), { persisted })); },
        delayRelease() {
            releaseBarrier = new Promise(resolve => { finishRelease = resolve; });
            releaseStarted = new Promise(resolve => { notifyRelease = resolve; });
        },
        waitForRelease() { return releaseStarted; },
        finishRelease() { finishRelease(); },
        mode: 'open', socket: null, response: 'ok',
        method() { throw new Error('method fixture'); },
        getter() { return Reflect.get({ get denied() { throw new Error('getter fixture'); } }, 'denied'); },
        constructor: class { constructor() { throw new Error('constructor fixture'); } },
        storage: {
            getItem: key => values.get(key) ?? null,
            setItem: (key, value) => values.set(key, value),
            removeItem: key => { values.delete(key); },
        },
        get deniedStorage() { throw new Error('Storage denied'); },
        quotaStorage: {
            getItem: () => null,
            setItem() { throw new Error('Quota exceeded'); },
        },
        WebSocket: class extends EventTarget {
            bufferedAmount = 0;
            sent = [];
            readyState = 0;
            constructor(url, protocols) {
                super();
                this.protocol = protocols[0];
                fixture.socket = this;
                queueMicrotask(() => {
                    if (fixture.mode === 'timeout') return;
                    if (fixture.mode === 'reject') { this.close(1008, 'rejected'); return; }
                    if (fixture.mode === 'wrong') this.protocol = 'wrong';
                    this.readyState = 1;
                    this.dispatchEvent(new Event('open'));
                });
            }
            message(bytes) {
                const data = typeof bytes === 'string' ? bytes : new Uint8Array(bytes).buffer;
                this.dispatchEvent(new MessageEvent('message', { data }));
            }
            close(code = 1000, reason = '') {
                this.readyState = 3;
                this.dispatchEvent(new CloseEvent('close', { code, reason, wasClean: code === 1000 }));
            }
            send(bytes) { this.sent.push(bytes); }
        },
        async fetch(url, { credentials, signal }) {
            if (credentials !== 'omit' || !signal) throw Error('Incorrect Fetch options');
            switch (fixture.response) {
            case 'ok': return new Response('{"publicKey":"mkey:test"}');
            case 'status': return new Response('bad', { status: 503 });
            case 'limit': return new Response(new Uint8Array(65537));
            case 'encoding': return new Response(Uint8Array.of(255));
            case 'pending':
                return new Promise((resolve, reject) => {
                    if (signal.aborted) reject(signal.reason);
                    else signal.addEventListener('abort', () => reject(signal.reason), { once: true });
                });
            default: throw Error('Unknown Fetch fixture');
            }
        },
    };
    return fixture;
}
