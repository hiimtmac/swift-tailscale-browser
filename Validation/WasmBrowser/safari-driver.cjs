// Real Safari through the macOS-provided WebDriver. The caller owns safaridriver;
// this adapter creates and deletes only its own automation session.
module.exports = async function createSafariDriver() {
  if (process.platform !== 'darwin') throw Error('Safari acceptance requires macOS');
  const endpoint = new URL(process.env.SWIFT_TAILSCALE_SAFARI_WEBDRIVER || 'http://127.0.0.1:4444');
  if (endpoint.protocol !== 'http:' || !['127.0.0.1', 'localhost', '[::1]'].includes(endpoint.hostname)) {
    throw Error('Use a local safaridriver endpoint');
  }
  async function request(method, route, body) {
    const response = await fetch(new URL(route, endpoint), {
      method, headers: { 'Content-Type': 'application/json' },
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
      signal: AbortSignal.timeout(200000),
    });
    const reply = await response.json();
    if (!response.ok || reply.value?.error) throw Error(`Safari WebDriver failed: ${method} ${route.split('/').at(-1)}`);
    return reply.value;
  }
  const created = await request('POST', '/session', { capabilities: { alwaysMatch: { browserName: 'safari' } } });
  const route = `/session/${encodeURIComponent(created.sessionId)}`;
  let closed = false;
  async function close() {
    if (closed) return;
    closed = true;
    await request('DELETE', route);
  }
  try {
    await request('POST', `${route}/timeouts`, { script: 180000, pageLoad: 60000, implicit: 0 });
    const version = created.capabilities.browserVersion;
    if (!version || created.capabilities.browserName.toLowerCase() !== 'safari') throw Error('Real Safari version unavailable');
    return {
      async call(method, params, session) {
        if (session) await request('POST', `${route}/window`, { handle: session });
        switch (method) {
          case 'Browser.getVersion': return { product: `Safari/${version}` };
          case 'Target.createBrowserContext': throw Error('Safari handoff does not support the separate-profile Headscale fixture');
          case 'Target.createTarget': {
            const window = await request('POST', `${route}/window/new`, { type: 'tab' });
            await request('POST', `${route}/window`, { handle: window.handle });
            await request('POST', `${route}/url`, { url: params.url });
            return { targetId: window.handle };
          }
          case 'Target.attachToTarget': return { sessionId: params.targetId };
          case 'Target.closeTarget':
            await request('POST', `${route}/window`, { handle: params.targetId });
            await request('DELETE', `${route}/window`);
            return { success: true };
          case 'Runtime.enable':
          case 'Page.enable': return {};
          case 'Page.navigate': await request('POST', `${route}/url`, { url: params.url }); return {};
          case 'Page.reload': await request('POST', `${route}/refresh`, {}); return {};
          case 'Runtime.evaluate':
            return request('POST', `${route}/execute/async`, {
              script: `const done = arguments[arguments.length - 1];
                Promise.resolve().then(() => (0, eval)(arguments[0])).then(
                  value => done({ result: { value: value ?? null } }),
                  () => done({ exceptionDetails: { text: 'Safari evaluation failed' } }));`,
              args: [params.expression],
            });
          default: throw Error(`Unsupported Safari validation operation: ${method}`);
        }
      },
      close,
    };
  } catch (error) { await close(); throw error; }
};
