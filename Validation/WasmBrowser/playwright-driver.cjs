// Optional validation driver; no automation dependency enters the Swift product.
// Linux WebKit results are explicitly named WebKit, never Safari acceptance.
const path = require('node:path');

module.exports = async function createDriver({ engine, profile }) {
  const location = process.env.SWIFT_TAILSCALE_PLAYWRIGHT_MODULE;
  if (!location) throw Error('Set SWIFT_TAILSCALE_PLAYWRIGHT_MODULE to an isolated playwright@1.48.2 installation');
  if (require(path.join(location, 'package.json')).version !== '1.48.2') throw Error('Review a changed Playwright pin before running');
  const playwright = require(location);
  const context = await playwright[engine].launchPersistentContext(profile, { headless: true });
  const versionPage = context.pages()[0] || await context.newPage();
  const userAgent = await versionPage.evaluate('navigator.userAgent');
  const version = engine === 'firefox' ? /Firefox\/([\d.]+)/.exec(userAgent)?.[1] : /AppleWebKit\/([\d.]+)/.exec(userAgent)?.[1];
  if (!version) { await context.close(); throw Error('Browser version unavailable'); }
  const contexts = new Map([['default', context]]);
  const pages = new Map();
  let serial = 0;
  return {
    async call(method, params, session) {
      const page = pages.get(session);
      switch (method) {
        case 'Browser.getVersion': return { product: `${engine}/${version}` };
        case 'Target.createBrowserContext': {
          const id = `context-${++serial}`;
          contexts.set(id, await playwright[engine].launchPersistentContext(path.join(profile, id), { headless: true }));
          return { browserContextId: id };
        }
        case 'Target.createTarget': {
          const id = `page-${++serial}`;
          const created = await contexts.get(params.browserContextId || 'default').newPage();
          created.on('pageerror', error => console.error(JSON.stringify({ browserException: error.name })));
          pages.set(id, created);
          await created.goto(params.url, { waitUntil: 'domcontentloaded' });
          return { targetId: id };
        }
        case 'Target.attachToTarget': return { sessionId: params.targetId };
        case 'Target.closeTarget': await pages.get(params.targetId).close(); return { success: true };
        case 'Runtime.enable':
        case 'Page.enable': return {};
        case 'Runtime.evaluate': {
          try { return { result: { value: await page.evaluate(params.expression) } }; }
          catch { return { exceptionDetails: { text: 'Browser evaluation failed' } }; }
        }
        case 'Page.navigate': await page.goto(params.url, { waitUntil: 'domcontentloaded' }); return {};
        case 'Page.reload': await page.reload({ waitUntil: 'domcontentloaded' }); return {};
        default: throw Error(`Unsupported validation driver operation: ${method}`);
      }
    },
    async close() { for (const owned of contexts.values()) await owned.close(); },
  };
};
