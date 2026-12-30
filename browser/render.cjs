'use strict';

const { chromium } = require('playwright-core');
const { createInterface } = require('node:readline');
const { browserPath } = require('./browser-path.cjs');
const timing = require('./timing.cjs');
const { approvedResource, fetchPublicResource } = require('./public-research.cjs');

const policy = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-src 'none'";
const javascriptPolicy = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-src 'none'; worker-src 'none'; object-src 'none'";
const readOnlyPath = /(?:^|[/_-])(?:logout|signout|delete|remove|unsubscribe|checkout|purchase|submit|download)(?:[/_.-]|$)/i;
const controlSelector = 'button, [role="button"], [role="tab"]';

function documentUrl(value) {
  const url = new URL(value);
  url.hash = '';
  return url.href;
}

function documentInput(input) {
  const address = new URL(input.url);
  if (address.protocol !== 'https:' || address.port || address.username || address.password ||
      address.hash || typeof input.html !== 'string' || input.html.length > 1_200_000) {
    throw new Error('Browser sessions require bounded public HTTPS documents.');
  }
  return { url: address.href, html: input.html };
}

function snapshot({ pathPattern, javascript, controlSelector }) {
  const root = document.querySelector('main, article, [role="main"]') ?? document.body;
  const onscreen = node => {
    const rect = node.getBoundingClientRect();
    return rect.height > 0 && rect.width > 0 && rect.bottom > 0 && rect.top < innerHeight &&
      rect.right > 0 && rect.left < innerWidth && getComputedStyle(node).visibility === 'visible' &&
      !node.closest('[hidden], [aria-hidden="true"], [inert]');
  };
  const clean = text => (text ?? '').replace(/\s+/g, ' ').trim();
  const restricted = new RegExp(pathPattern, 'i');
  const links = [];
  const seen = new Set();
  for (const anchor of document.querySelectorAll('a[href]')) {
    if (!onscreen(anchor) || anchor.hasAttribute('download') || !URL.canParse(anchor.href)) continue;
    const label = clean(anchor.innerText || anchor.getAttribute('aria-label'));
    const target = new URL(anchor.href);
    target.hash = '';
    if (!label || target.origin !== location.origin || target.username || target.password ||
        target.href === location.href || seen.has(target.href) || target.href.length > 2048 ||
        restricted.test(target.pathname)) continue;
    links.push({ label: label.slice(0, 150), url: target.href });
    seen.add(target.href);
    if (links.length === 30) break;
  }
  const details = Array.from(document.querySelectorAll('details > summary')).flatMap((node, index) => {
    const label = clean(node.innerText);
    return onscreen(node) && label && !node.parentElement.open ? [{ id: index + 1, label: label.slice(0, 150) }] : [];
  }).slice(0, 12);
  const controls = [];
  if (javascript) {
    const changesAccount = /\b(?:buy|checkout|delete|download|invite|join|log\s*(?:in|out)|pay|publish|purchase|register|remove|send|sign\s*(?:in|out|up)|submit|subscribe|unsubscribe|upload)\b/i;
    const presentsContent = /\b(?:show|hide|expand|collapse|view|load|more|next|previous|filter|sort|toggle|search|results)\b/i;
    for (const [index, node] of [...document.querySelectorAll(controlSelector)].entries()) {
      if (!onscreen(node) || node.matches(':disabled, [aria-disabled="true"]') ||
          node.closest('form') && node.getAttribute('type') !== 'button') continue;
      const label = clean(node.getAttribute('aria-label') || node.innerText || node.getAttribute('title'));
      const role = node.getAttribute('role') === 'tab' ? 'tab' : 'button';
      if (!label || changesAccount.test(label) ||
          !(role === 'tab' || node.hasAttribute('aria-expanded') || presentsContent.test(label))) continue;
      controls.push({ id: index + 1, role, label: label.slice(0, 150),
        state: node.getAttribute('aria-selected') ?? node.getAttribute('aria-expanded') ?? node.getAttribute('aria-pressed') ?? '' });
      if (controls.length === 20) break;
    }
  }
  const text = [];
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  const range = document.createRange();
  let count = 0;
  while (walker.nextNode() && count < 3200) {
    const node = walker.currentNode;
    const value = clean(node.nodeValue);
    if (!value || !node.parentElement || !onscreen(node.parentElement)) continue;
    range.selectNodeContents(node);
    if (![...range.getClientRects()].some(rect => rect.bottom > 0 && rect.top < innerHeight && rect.width > 0)) continue;
    text.push(value.slice(0, 3200 - count));
    count += value.length + 1;
  }
  return {
    url: location.href,
    title: document.title.slice(0, 180),
    text: (root?.innerText ?? '').trim().slice(0, 48_000),
    links,
    details,
    javascript,
    controls,
    viewport: { y: Math.round(scrollY), max_y: Math.max(0, document.scrollingElement.scrollHeight - innerHeight), text: text.join('\n') },
  };
}

async function createSession(browser, { visible = false, javascript = false, fetchResource = fetchPublicResource } = {}) {
  const context = await browser.newContext({
    javaScriptEnabled: javascript,
    offline: true,
    serviceWorkers: 'block',
    acceptDownloads: false,
  });
  let page;
  let pending;
  let origin;
  let remainingReads = 0;
  let remainingBytes = 0;
  let generation = 0;
  let activeReads = 0;
  let lastActivity = 0;
  const readOptions = { pathPattern: readOnlyPath.source, javascript, controlSelector };
  const readView = () => page.evaluate(snapshot, readOptions);
  const settle = async () => {
    if (!javascript) return;
    lastActivity = Date.now();
    const deadline = lastActivity + 3000;
    while (Date.now() < deadline && (activeReads || Date.now() - lastActivity < 300)) {
      await new Promise(resolve => setTimeout(resolve, 50));
    }
  };
  if (javascript) await context.routeWebSocket('**/*', socket => socket.close());
  await context.route('**/*', async route => {
    const request = route.request();
    let mainFrame = false;
    try { mainFrame = request.frame() === page?.mainFrame(); } catch {}
    if (pending && request.url() === pending.url && request.isNavigationRequest() &&
        mainFrame && request.method() === 'GET') {
      const document = pending;
      pending = undefined;
      origin = new URL(document.url).origin;
      generation++;
      remainingReads = 80;
      remainingBytes = 24 * 1024 * 1024;
      await route.fulfill({ contentType: 'text/html; charset=utf-8', headers: {
        'content-security-policy': javascript ? javascriptPolicy : policy,
        'referrer-policy': 'no-referrer',
        'permissions-policy': 'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
      }, body: document.html });
      return;
    }
    const resource = javascript && mainFrame && !request.isNavigationRequest() &&
      remainingReads > 0 && remainingBytes > 0 && approvedResource(request, origin);
    if (!resource) return route.abort().catch(() => {});
    const pageGeneration = generation;
    remainingReads--;
    activeReads++;
    lastActivity = Date.now();
    try {
      const response = await fetchResource(resource);
      if (pageGeneration !== generation || response.body.length > remainingBytes) return route.abort().catch(() => {});
      remainingBytes -= response.body.length;
      await route.fulfill(response);
    } catch {
      await route.abort().catch(() => {});
    } finally {
      activeReads--;
      lastActivity = Date.now();
    }
  });

  return async input => {
    const { action } = input;
    if (action === 'show' || action === 'follow') {
      pending = documentInput(input);
      const destination = pending.url;
      try {
        if (action === 'show') {
          if (!page || page.isClosed()) page = await context.newPage();
          if (visible) await page.bringToFront();
          await page.goto(destination, { waitUntil: 'domcontentloaded', timeout: timing.preview });
          if (Number.isSafeInteger(input.y) && input.y > 0) {
            await page.evaluate(y => scrollTo({ top: y, behavior: 'instant' }), input.y);
          }
        } else {
          const from = new URL(input.from);
          if (!page || page.isClosed() || documentUrl(page.url()) !== documentUrl(from) || from.origin !== new URL(destination).origin) {
            throw new Error('The browser link is no longer on the current approved page.');
          }
          const target = await page.evaluateHandle(url => [...document.querySelectorAll('a[href]')].find(node => {
            const link = new URL(node.href, location.href);
            link.hash = '';
            return link.href === url && node.getClientRects().length > 0 && getComputedStyle(node).visibility === 'visible' &&
              !node.hasAttribute('download') && !node.closest('[hidden], [aria-hidden="true"], [inert]');
          }) ?? null, destination);
          try {
            const link = target.asElement();
            if (!link || readOnlyPath.test(new URL(destination).pathname)) throw new Error('The public link is no longer available.');
            await link.evaluate((node, url) => {
              node.href = url;
              node.target = '_self';
              node.removeAttribute('ping');
            }, destination);
            await link.click({ timeout: timing.click });
            await page.waitForURL(destination, { waitUntil: 'domcontentloaded', timeout: timing.preview });
          } finally {
            await target.dispose();
          }
        }
      } finally {
        pending = undefined;
      }
    } else {
      if (!page || page.isClosed() || documentUrl(page.url()) !== documentUrl(input.from)) throw new Error('Reopen the approved browser page to continue.');
      if (action === 'scroll_down' || action === 'scroll_up') {
        await page.evaluate(direction => scrollBy({ top: direction * Math.max(200, innerHeight * .82), behavior: 'instant' }), action === 'scroll_down' ? 1 : -1);
      } else if (action === 'find') {
        const query = typeof input.text === 'string' ? input.text.trim().toLowerCase() : '';
        if (!query || query.length > 120) throw new Error('Enter 1–120 characters to find on the page.');
        const found = await page.evaluate(query => {
          const root = document.querySelector('main, article, [role="main"]') ?? document.body;
          const nodes = [...root.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,td,dt,dd,a,summary,div')];
          const target = nodes.find(node => node.getClientRects().length && !node.closest('[hidden], [aria-hidden="true"], [inert]') &&
            getComputedStyle(node).visibility === 'visible' &&
            (node.innerText ?? '').toLowerCase().includes(query) &&
            ![...node.children].some(child => (child.innerText ?? '').toLowerCase().includes(query)));
          if (!target) return false;
          target.scrollIntoView({ block: 'center', behavior: 'instant' });
          return true;
        }, query);
        if (!found) throw new Error('That text was not found on the rendered page.');
      } else if (action === 'expand') {
        const view = await readView();
        if (!view.details.some(item => item.id === input.element)) throw new Error('Choose an expandable section from the current viewport.');
        await page.locator('details > summary').nth(input.element - 1).click({ timeout: timing.click });
      } else if (action === 'click' && javascript) {
        const view = await readView();
        const control = view.controls.find(item => item.id === input.element && item.label === input.label);
        if (!control) throw new Error('That browser control changed. Inspect the page again.');
        const handle = await page.evaluateHandle(({ selector, id, label }) => {
          const node = document.querySelectorAll(selector)[id - 1];
          const current = (node?.getAttribute('aria-label') || node?.innerText || node?.getAttribute('title') || '')
            .replace(/\s+/g, ' ').trim().slice(0, 150);
          return current === label ? node : null;
        }, { selector: controlSelector, id: control.id, label: control.label });
        try {
          const node = handle.asElement();
          if (!node) throw new Error('That browser control changed. Inspect the page again.');
          await node.click({ timeout: timing.click });
        } finally {
          await handle.dispose();
        }
      } else if (action !== 'inspect' || !javascript) {
        throw new Error('Unknown browser action.');
      }
    }
    await settle();
    return readView();
  };
}

async function run() {
  const browser = await chromium.launch({
    headless: false, executablePath: browserPath(process.argv[2]), chromiumSandbox: true,
    timeout: timing.launch, args: ['--disable-background-networking', '--disable-quic', '--force-webrtc-ip-handling-policy=disable_non_proxied_udp'],
  });
  try {
    const command = await createSession(browser, { visible: true, javascript: process.argv[3] === 'javascript' });
    const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
    for await (const line of input) {
      try {
        if (line.length > 4_500_000) throw new Error('The browser input exceeded its limit.');
        process.stdout.write(JSON.stringify(await command(JSON.parse(line))) + '\n');
      } catch (error) {
        process.stdout.write(JSON.stringify({ error: String(error.message).split('\n')[0].slice(0, 250) }) + '\n');
      }
    }
  } finally {
    await browser.close();
  }
}

if (require.main === module) {
  run().catch(error => {
    process.stderr.write(String(error.message).slice(0, 250));
    process.exitCode = 1;
  });
}

module.exports = { createSession };
