const assert = require('node:assert/strict');

// Exercise the actual Elementary DOM and the root library product. Credentials
// enter the page through the loopback no-store fixture and never leave it.
module.exports = async function checkDemo({ call, sessionId, version }) {
  async function evaluate(expression) {
    const result = await call('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
    if (result.exceptionDetails) throw Error('Demo page operation failed');
    return result.result?.value;
  }
  async function wait(expression, message, milliseconds = 60000) {
    const result = await evaluate(`(async () => {
      const deadline = performance.now() + ${milliseconds};
      while (performance.now() < deadline) {
        if (${expression}) return true;
        await new Promise(resolve => setTimeout(resolve, 100));
      }
      return false;
    })()`);
    assert.equal(result, true, message);
  }
  async function connect(mode) {
    await wait(`document.querySelector('#connect') && !document.querySelector('#connect').disabled`, 'Connect button ready');
    const safe = await evaluate(`(async () => {
      globalThis.browserTailnetDiagnosticsEnabled = true;
      const { authKey, hostname } = await (await fetch('/fixture/tailnet?mode=${mode}', { cache: 'no-store' })).json();
      for (const [id, value] of [['hostname', hostname], ['auth-key', authKey]]) {
        const input = document.getElementById(id);
        input.value = value; input.dispatchEvent(new Event('input', { bubbles: true }));
      }
      document.querySelector('#connect').click();
      return true;
    })()`);
    assert.equal(safe, true);
    await wait(`document.querySelector('#disconnect') && !document.querySelector('#increment').disabled`, 'Browser joined tailnet');
    assert.equal(await evaluate(`!document.querySelector('#auth-key') || document.querySelector('#auth-key').value === ''`), true, 'Auth field cleared');
    return evaluate(`document.querySelector('#node-id').textContent`);
  }
  async function increment(previous = 0) {
    await evaluate(`document.querySelector('#increment').click()`);
    await wait(`document.querySelector('#status').textContent === 'HTTPS counter updated.' && !document.querySelector('#increment').disabled`, 'HTTPS counter completed');
    const count = await evaluate(`Number(document.querySelector('#count').textContent)`);
    assert.ok(Number.isSafeInteger(count) && count > previous, 'Server count advances');
    if (previous) assert.equal(count, previous + 1, 'A POST is applied exactly once');
    return count;
  }
  async function disconnect() {
    await evaluate(`document.querySelector('#disconnect').click()`);
    await wait(`document.querySelector('#connect') && !document.querySelector('#connect').disabled`, 'Disconnect joined');
    const handles = await evaluate('globalThis.browserTailnetSocketCount');
    assert.equal(handles, 0, 'Disconnected sockets released');
  }
  const nodeID = await connect('initial');
  const url = await evaluate('location.href');
  const { targetId: otherTab } = await call('Target.createTarget', { url });
  const { sessionId: otherSession } = await call('Target.attachToTarget', { targetId: otherTab, flatten: true });
  for (let attempt = 0; attempt < 100; attempt++) {
    const ready = await call('Runtime.evaluate', {
      expression: 'location.pathname.endsWith("/Examples/wasm/index.html") && document.readyState === "complete"',
      returnByValue: true,
    }, otherSession).catch(() => null);
    if (ready?.result?.value) break;
    if (attempt === 99) throw Error('Second demo tab did not load');
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  const attemptLease = `navigator.locks.request('swift_tailscale.browser.identity.owner.v1:controlplane.tailscale.com:default',
    { mode: 'exclusive', ifAvailable: true }, lock => Boolean(lock))`;
  const excluded = await call('Runtime.evaluate', { expression: attemptLease, awaitPromise: true, returnByValue: true }, otherSession);
  assert.equal(excluded.result?.value, false, 'A second real tab cannot own the active identity');
  const first = await increment();
  // Established readers must survive longer than the old fixture deadline.
  await evaluate(`new Promise(resolve => setTimeout(resolve, 20000))`);
  const second = await increment(first);
  await evaluate(`dispatchEvent(new Event('online'))`);
  const recovered = await increment(second);
  await evaluate(`dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }))`);
  const resumed = await increment(recovered);
  await disconnect();
  const released = await call('Runtime.evaluate', { expression: attemptLease, awaitPromise: true, returnByValue: true }, otherSession);
  assert.equal(released.result?.value, true, 'Joined disconnect releases identity ownership to another tab');
  await call('Target.closeTarget', { targetId: otherTab });
  assert.equal(await connect('reload'), nodeID, 'Same node reconnects without key');
  const third = await increment(resumed);
  await disconnect();
  await call('Page.reload', {}, sessionId);
  await wait(`document.readyState === 'complete' && document.querySelector('#connect')`, 'Reloaded Elementary app');
  assert.equal(await connect('reload'), nodeID, 'Same node after document reload');
  const fourth = await increment(third);
  await disconnect();
  console.log(JSON.stringify({ browser: version.product, demo: 'ElementaryUI', rootProduct: 'TailscaleBrowser', first, second, recovered, resumed, third, fourth, idleReconnect: true, transportRecovery: true, simulatedPageResume: true, exclusiveTabs: true, keyFreeReload: true, remainingHandles: 0 }, null, 2));
};
