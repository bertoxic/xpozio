'use strict';

const timing = require('./timing.cjs');
const { handoffAddress } = require('./site-scope.cjs');
const sensitive = /password|passcode|passphrase|credential|secret|credit.?card|card.?number|(?:^|\W)cc-|cvv|cvc|routing.?number|social.?security|(?:^|\W)(?:otp|mfa)(?:\W|$)|captcha|payment|checkout|purchase|sign.?in|sign.?up|sign.?out|log.?in|log.?out|register|reset|recovery|delete|security.?key/i;
const riskyRead = /(?:^|[/_\-.])(?:approve|cancel|confirm|disable|enable|execute|export|import|invite|publish|remove|revoke|save|send|submit|transfer|update|upload)(?:[/_\-.]|$)/i;
const passiveApi = /(?:^|[/_\-.])(?:account|choices|config|current|dashboard|data|detail|details|form|forms|list|lookup|me|options|profile|read|schema|search|settings|status|values)(?:[/_\-.]|$)|\.json$/i;
const staticAsset = /\.(?:avif|bmp|css|gif|ico|jpeg|jpg|js|mjs|png|svg|webp|woff2?|ttf|otf|mp3|mp4|ogg|webm)$/i;
const readParameter = /^(?:q|query|search|page|size|limit|offset|sort|order|locale|lang|id|version|v|format)$/i;
const maximumReads = 60;
const maximumCache = 18 * 1024 * 1024;
const signedHeaders = new Set(['content-type', 'x-csrf-token', 'x-csrftoken', 'x-xsrf-token', 'x-requested-with']);
const privateField = /(?:^|\.)(?:csrf|csrfmiddlewaretoken|csrf_token|xsrf|xsrf_token|_token|authenticity_token|__RequestVerificationToken)$/i;
const writeMethods = new Set(['POST', 'PUT', 'PATCH']);

class BrowserFlowError extends Error {}

function scopedUrl(address, origin) {
  try {
    const url = new URL(address);
    if (url.protocol === 'https:' && url.origin === origin && !url.username &&
        !url.password && url.href.length <= 4096) return url;
  } catch {}
  return null;
}

function readableUrl(address, origin, allowQuery, operatorLanding = false) {
  const url = scopedUrl(address, origin);
  if (!url || (!allowQuery && url.search)) return null;
  try {
    const path = decodeURIComponent(url.pathname + url.hash);
    if (sensitive.test(path) || riskyRead.test(path) ||
        (!operatorLanding && (sensitive.test(decodeURIComponent(url.search)) ||
          [...url.searchParams.keys()].some(key => !readParameter.test(key))))) return null;
    return url;
  } catch {
    return null;
  }
}

function networkAddress(url) {
  const copy = new URL(url);
  copy.hash = '';
  return copy.href;
}

function pageDescription(sensitiveSource) {
  const restricted = new RegExp(sensitiveSource, 'i');
  const clean = (text, length = 100) => String(text ?? '')
    .replace(/[\u0000-\u001f\u202a-\u202e\u2066-\u2069]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, length);
  const visible = element => element.getClientRects().length > 0 &&
    getComputedStyle(element).visibility === 'visible' && !element.closest('[hidden], [inert], [aria-hidden="true"]');
  const labelFor = element => clean(Array.from(element.labels ?? [], label => label.innerText).join(' ') ||
    element.getAttribute('aria-label') || element.getAttribute('placeholder') || element.name || element.id);
  const links = [];
  for (const link of Array.from(document.querySelectorAll('a[href]')).slice(0, 250)) {
    const label = clean(link.innerText || link.getAttribute('aria-label'));
    if (label && visible(link) && !restricted.test(label) && !link.hasAttribute('download') &&
        ['', '_self', '_blank'].includes(link.target)) links.push({ label, url: link.href });
  }
  const forms = [];
  const controls = 'input, textarea, select, button';
  for (const [index, form] of Array.from(document.querySelectorAll('form, [role="form"]')).slice(0, 30).entries()) {
    if (!visible(form) || form.querySelector('form, [role="form"]')) continue;
    const elements = Array.from(form.querySelectorAll(controls));
    if (elements.length > 45 || elements.some(element => element.type === 'password')) continue;
    const candidates = elements.filter(element => ['BUTTON', 'INPUT'].includes(element.tagName) &&
      visible(element) &&
      (element.type === 'submit' || element.type === 'button'));
    const explicit = candidates.filter(element => element.type === 'submit');
    const forward = candidates.filter(element =>
      /^(?:next|continue|review|proceed|save and continue|finish)(?:\b|$)/i.test(
        clean(element.innerText || element.getAttribute('aria-label') || element.value)));
    const buttons = forward.length === 1 ? forward : explicit.length ? explicit : candidates;
    if (buttons.length !== 1) continue;
    const button = buttons[0];
    const submitLabel = clean(button.innerText || button.getAttribute('aria-label') || button.value) || 'Submit';
    const title = clean(form.getAttribute('aria-label') || form.querySelector('legend, h1, h2, h3')?.innerText ||
      form.id || submitLabel);
    if (restricted.test(title + ' ' + submitLabel)) continue;
    const fields = [];
    let unsupported = false;
    for (const [control, element] of elements.entries()) {
      if (element === button || element.tagName === 'BUTTON' || ['hidden', 'button', 'submit', 'reset'].includes(element.type) ||
          element.matches(':disabled') || element.readOnly || !visible(element)) continue;
      const label = labelFor(element);
      if (element.type === 'file') {
        if (!label || restricted.test(label + ' ' + element.name) || element.hasAttribute('webkitdirectory')) {
          unsupported = true;
          break;
        }
        fields.push({ id: fields.length + 1, control, name: element.name, label, type: 'file',
          required: element.required === true, multiple: element.multiple === true,
          accept: clean(element.accept, 180),
          attached: Array.from(element.files ?? [], file => ({ name: clean(file.name, 150), size: file.size })),
          value: '', options: null, min: 0, max: 0 });
        continue;
      }
      if (!label || restricted.test([label, element.autocomplete, element.name, element.id].join(' ')) ||
          !['text', 'textarea', 'email', 'tel', 'url', 'search', 'select-one', 'number'].includes(element.type) ||
          element.multiple || typeof element.value !== 'string' || element.value.length > 4000) {
        unsupported = true;
        break;
      }
      const options = element.type === 'select-one' ? Array.from(element.options).filter(option => !option.matches(':disabled'))
        .map(option => ({ label: clean(option.label), value: option.value })) : null;
      if (options && (options.length > 35 || new Set(options.map(o => o.value)).size !== options.length ||
          options.some(o => o.value.length > 120 || restricted.test(o.label + ' ' + o.value)) ||
          !options.some(o => o.value === element.value))) {
        unsupported = true;
        break;
      }
      fields.push({ id: fields.length + 1, control, name: element.name, label, type: element.type,
        value: element.value, options, required: element.required === true,
        min: Math.max(0, element.minLength || 0),
        max: element.maxLength >= 0 ? Math.min(element.maxLength, 4000) : 4000 });
    }
    const next = forward.includes(button) && !/^finish\b/i.test(submitLabel);
    const confirmation = /^(?:confirm|finish|send|submit)\b/i.test(submitLabel);
    if (!unsupported && fields.length <= 12 && (fields.length > 0 || next || confirmation)) {
      forms.push({ index, title, fields, submitLabel, button: elements.indexOf(button), next });
    }
  }
  return { title: clean(document.querySelector('h1')?.innerText || document.title), links, forms };
}

function routeHeaders(headers) {
  const ignored = new Set(['set-cookie', 'content-length', 'content-encoding', 'transfer-encoding', 'connection', 'location', 'refresh']);
  return Object.fromEntries(Object.entries(headers).filter(([key]) => !ignored.has(key)));
}

function payloadReview(contentType, body, allowEmpty = false) {
  const fields = [];
  const add = (key, value) => {
    if (privateField.test(key)) return;
    if (!key || key.length > 160 || sensitive.test(key) || fields.length >= 30 ||
        String(value).length > 4000 || /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u202a-\u202e\u2066-\u2069]/.test(key + String(value))) {
      throw new BrowserFlowError('The site generated a sensitive or unsupported form payload.');
    }
    fields.push({ label: key, value: String(value) });
  };
  if (contentType === 'application/x-www-form-urlencoded') {
    for (const [key, value] of new URLSearchParams(body)) add(key, value);
  } else if (contentType === 'application/json') {
    const visit = (node, key, depth) => {
      if (depth > 4 || (key && sensitive.test(key))) {
        throw new BrowserFlowError('The site generated a sensitive or unsupported form payload.');
      }
      if (node !== null && typeof node === 'object') {
        if (Object.keys(node).length === 0) {
          if (key || !allowEmpty) add(key, Array.isArray(node) ? '[]' : '{}');
        }
        else for (const [part, child] of Object.entries(node)) visit(child, key ? key + '.' + part : part, depth + 1);
      } else {
        add(key, node);
      }
    };
    try {
      const parsed = JSON.parse(body);
      if (JSON.stringify(parsed) !== body.trim()) {
        throw new BrowserFlowError('The site generated a JSON submission that cannot be reviewed exactly.');
      }
      visit(parsed, '', 0);
    } catch (error) {
      if (error instanceof BrowserFlowError) throw error;
      throw new BrowserFlowError('The site generated an unreadable JSON submission.');
    }
  }
  if (!fields.length && !allowEmpty) throw new BrowserFlowError('The site did not generate a supported text or JSON submission.');
  return fields;
}

class SignedBrowser {
  constructor(browser, origin) {
    this.browser = browser;
    this.origin = origin;
    this.cache = new Map();
    this.cacheBytes = 0;
    this.hops = 0;
  }

  async storage(context) {
    const state = await context.storageState();
    const host = new URL(this.origin).hostname;
    return {
      cookies: state.cookies.filter(cookie => host === cookie.domain ||
        (cookie.domain.startsWith('.') && (host === cookie.domain.slice(1) || host.endsWith(cookie.domain)))),
      origins: state.origins.filter(record => record.origin === this.origin),
    };
  }

  async blockedContext(storageState, handle) {
    const context = await this.browser.newContext({
      storageState, offline: true, serviceWorkers: 'block', acceptDownloads: false,
    });
    try {
      await context.routeWebSocket('**/*', socket => socket.close());
      await context.route('**/*', handle);
      return context;
    } catch (error) {
      await context.close();
      throw error;
    }
  }

  async start(context, address, operatorLanding = true) {
    this.context = await this.blockedContext(await this.storage(context), route => this.read(route));
    this.page = await this.context.newPage();
    await this.page.bringToFront();
    await this.go(address, operatorLanding);
  }

  async close() {
    await this.context?.close();
  }

  async go(address, operatorLanding = false) {
    const target = readableUrl(address, this.origin, true, operatorLanding);
    if (!target) throw new BrowserFlowError('Open an ordinary page on the approved site to start browsing.');
    this.allowedDocument = networkAddress(target);
    this.operatorLanding = operatorLanding;
    this.documentPending = true;
    this.remainingReads = maximumReads;
    this.generation = (this.generation ?? 0) + 1;
    this.cache.clear();
    this.cacheBytes = 0;
    let response;
    try {
      response = await this.page.goto(target.href, { waitUntil: 'domcontentloaded', timeout: timing.document });
    } catch {
      throw new BrowserFlowError('The signed-in page could not finish loading. The sign-in window is still open.');
    }
    if (response && !response.ok()) throw new BrowserFlowError('The signed-in page did not load in the browsing session.');
    await this.page.waitForLoadState('networkidle', { timeout: 2600 }).catch(() => {});
  }

  async read(route) {
    const request = route.request();
    const type = request.resourceType();
    const navigation = request.isNavigationRequest();
    const landing = navigation && request.url() === this.allowedDocument && this.operatorLanding;
    const url = readableUrl(request.url(), this.origin, true, landing);
    const asset = url && staticAsset.test(url.pathname) &&
      ['stylesheet', 'script', 'image', 'font', 'media'].includes(type);
    // Browser network stays offline. The broker fetches only these scoped reads.
    const destination = url && networkAddress(url);
    let mainFrame = false;
    if (navigation) {
      try { mainFrame = request.frame() === this.page?.mainFrame(); } catch {}
    }
    if (!url || request.method() !== 'GET' || !this.remainingReads ||
        (navigation ? !this.documentPending || destination !== this.allowedDocument || !mainFrame :
          !asset && !(['xhr', 'fetch'].includes(type) && passiveApi.test(url.pathname)))) {
      await route.abort().catch(() => {});
      return;
    }
    if (navigation) this.documentPending = false;
    this.remainingReads--;
    const generation = this.generation;
    let response;
    try {
      const requested = request.headers();
      response = await this.context.request.get(destination, {
        headers: { accept: requested.accept || '*/*', 'user-agent': requested['user-agent'] || 'Mozilla/5.0' },
        maxRedirects: 0, maxRetries: 0, timeout: navigation ? timing.document - 2500 : timing.resource,
      });
      const headers = response.headers();
      if ((response.status() >= 300 && response.status() < 400) || headers['content-disposition'] ||
          Number(headers['content-length']) > 5 * 1024 * 1024) {
        await route.fulfill({ status: 409, contentType: 'text/plain', body: 'This resource requires opening manually.' });
        return;
      }
      const body = await response.body();
      if (body.length > 5 * 1024 * 1024) throw new Error('Resource too large');
      const item = { status: response.status(), headers: routeHeaders(headers), body };
      if (generation === this.generation && !this.cache.has(destination) &&
          item.status === 200 && this.cacheBytes + body.length <= maximumCache) {
        this.cache.set(destination, item);
        this.cacheBytes += body.length;
      }
      await route.fulfill(item);
    } catch {
      await route.abort().catch(() => {});
    } finally {
      await response?.dispose().catch(() => {});
    }
  }

  async describe() {
    const url = this.page.url();
    if (!scopedUrl(url, this.origin)) throw new BrowserFlowError('The browsing view left the approved site.');
    const view = await this.page.evaluate(pageDescription, sensitive.source);
    if (this.page.url() !== url) throw new BrowserFlowError('The page changed. Try inspecting it again.');
    const seen = new Set([url]);
    this.links = [];
    for (const item of view.links) {
      const candidate = readableUrl(item.url, this.origin, false) ??
        (item.url.includes('?') ? null : handoffAddress(item.url, this.origin));
      if (!candidate || seen.has(candidate.href) || this.links.length >= 25) continue;
      seen.add(candidate.href);
      this.links.push({ id: this.links.length + 1, label: item.label, url: candidate.href,
        ...(candidate.origin === this.origin ? {} : { site: candidate.origin }) });
    }
    return { ...view, url, links: this.links };
  }

  async observedLink(id) {
    const link = Number.isInteger(id) && this.links?.[id - 1];
    if (!link || this.hops >= 6) throw new BrowserFlowError('Choose a visible link within the six-link browsing limit.');
    const target = (await this.describe()).links.find(current => current.url === link.url && current.label === link.label);
    if (!target) throw new BrowserFlowError('The link changed. Inspect the page again.');
    this.hops++;
    return target;
  }

  async follow(id) {
    const target = await this.observedLink(id);
    if (target.site) return { address: target.url, label: target.label };
    if (networkAddress(target.url) === this.allowedDocument) {
      await this.page.goto(target.url, { waitUntil: 'commit', timeout: 5000 });
      await this.page.waitForLoadState('networkidle', { timeout: 800 }).catch(() => {});
    } else {
      await this.go(target.url);
    }
  }

  async openTab(id) {
    const target = await this.observedLink(id);
    if (target.site) throw new BrowserFlowError('Confirm the next site in Xpozio before opening it.');
    const tab = new SignedBrowser(this.browser, this.origin);
    try {
      await tab.start(this.context, target.url, false);
      return tab;
    } catch (error) {
      await tab.close();
      throw error;
    }
  }

}

module.exports = {
  SignedBrowser, BrowserFlowError, pageDescription, scopedUrl, readableUrl, networkAddress,
  routeHeaders, payloadReview, sensitive, privateField, signedHeaders, writeMethods,
};
