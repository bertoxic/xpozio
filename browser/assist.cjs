'use strict';

const { randomUUID } = require('node:crypto');
const { createInterface } = require('node:readline');
const { chromium } = require('playwright-core');
const { browserPath } = require('./browser-path.cjs');
const { SignedBrowser, BrowserFlowError } = require('./signed-browser.cjs');
const { FormWizard } = require('./form-wizard.cjs');
const timing = require('./timing.cjs');
const { publicHttps, handoffAddress, serviceAddress, sendServiceUpload, SiteScopeError } = require('./site-scope.cjs');

class FormError extends Error {}

// This function runs in Chromium. It never receives task text or proposed values.
function readForms() {
  const sensitive = /pass(?:word|code|phrase)|one.?time|credit.?card|card.?number|(?:^|\s)cc-|cvv|cvc|bank|routing.?number|social.?security|otp|mfa|captcha|secret|payment|checkout|purchase|sign.?in|sign.?up|log.?in|register|reset|recovery|delete|security.?key/i;
  const token = /csrf|xsrf|authenticity.?token|request.?verification.?token|^_token$/i;
  const types = new Set(['text', 'textarea', 'email', 'tel', 'url', 'search', 'select-one']);
  const visible = (element) => element.getClientRects().length > 0 &&
    getComputedStyle(element).visibility === 'visible' &&
    !element.closest('[hidden], [inert], [aria-hidden="true"]');
  const clean = (value) => value.trim().replace(/[\u202a-\u202e\u2066-\u2069]/g, '').replace(/\s+/g, ' ').slice(0, 100);
  const labelOf = (element) => clean(
    Array.from(element.labels ?? [], label => label.innerText).join(' ').trim() ||
    element.getAttribute('aria-label') || element.getAttribute('placeholder') || element.name || ''
  );
  const forms = [];
  for (const form of Array.from(document.forms).slice(0, 20)) {
    let action;
    let paths;
    try {
      action = new URL(form.getAttribute('action') || location.href, document.baseURI);
      paths = decodeURIComponent(action.pathname + location.pathname + action.search);
    } catch {
      continue;
    }
    const submitters = Array.from(form.elements).filter(element =>
      ['submit', 'image'].includes(element.type) && !element.matches(':disabled'));
    if (!visible(form) || form.method !== 'post' || action.origin !== location.origin ||
        action.protocol !== 'https:' || action.username || action.password ||
        action.hash || action.href.length > 2048 ||
        form.enctype !== 'application/x-www-form-urlencoded' ||
        !['', '_self'].includes(form.target) ||
        document.querySelector('base[target]') || form.hasAttribute('onsubmit') ||
        sensitive.test(paths) ||
        submitters.length !== 1) continue;
    const submitter = submitters[0];
    if (!visible(submitter) || submitter.type === 'image' ||
        ['formaction', 'formmethod', 'formenctype', 'formtarget', 'onclick'].some(
          attribute => submitter.hasAttribute(attribute))) continue;
    const submitLabel = clean(submitter.innerText || submitter.value || labelOf(submitter)) || 'Submit';
    const title = clean(form.getAttribute('aria-label') || form.querySelector('legend, h1, h2, h3')?.innerText ||
      form.id || submitLabel || 'Form');
    if (sensitive.test(title + ' ' + submitLabel)) continue;
    const fields = [];
    const hidden = [];
    const names = new Set();
    let supported = true;
    const controls = Array.from(form.elements);
    for (const [order, element] of controls.entries()) {
      if (element.matches(':disabled') || element === submitter ||
          ['fieldset', 'output', 'button', 'reset'].includes(element.type)) continue;
      const { name, type, value } = element;
      if (!name || name.length > 150 || names.has(name) ||
          typeof value !== 'string' || value.length > 4000 ||
          element.hasAttribute('dirname') || element.form !== form) {
        supported = false;
        break;
      }
      names.add(name);
      if (type === 'hidden' && token.test(name)) {
        hidden.push({ name, value, order });
        continue;
      }
      const label = labelOf(element);
      if (!types.has(type) || !visible(element) || element.readOnly ||
          element.hasAttribute('pattern') || element.multiple ||
          sensitive.test([name, type, label, element.autocomplete].join(' '))) {
        supported = false;
        break;
      }
      const options = type === 'select-one' ? Array.from(element.options)
        .filter(option => !option.matches(':disabled'))
        .map(option => ({ label: option.label.slice(0, 100), value: option.value })) : null;
      if (options && (options.length > 40 || options.some(option =>
        option.value.length > 120 || sensitive.test(option.label) || sensitive.test(option.value)) ||
        new Set(options.map(option => option.value)).size !== options.length ||
        !options.some(option => option.value === value))) {
        supported = false;
        break;
      }
      fields.push({
        id: fields.length + 1, name, label: label || name, type, value, options, order,
        required: element.required === true,
        max: element.maxLength > 0 ? Math.min(element.maxLength, 4000) : 4000,
        min: Math.max(element.minLength || 0, 0),
      });
    }
    if (!supported || fields.length < 1 || fields.length > 12 || hidden.length > 5 ||
        (submitter.name && (names.has(submitter.name) || submitter.name.length > 150 ||
          submitter.value.length > 400 || sensitive.test(submitter.name + ' ' + submitter.value)))) continue;
    forms.push({
      title, action: action.href, fields, hidden, submitLabel,
      button: submitter.name ? { name: submitter.name, value: submitter.value, order: controls.indexOf(submitter) } : null,
    });
  }
  return forms;
}

function checkedValues(form, values) {
  if (!Array.isArray(values) || values.length !== form.fields.length) {
    throw new FormError('Review all the visible fields before continuing.');
  }
  return form.fields.map((field, index) => {
    const proposed = values[index];
    if (proposed?.id !== field.id || typeof proposed.value !== 'string') {
      throw new FormError('The field list changed. Inspect the form again.');
    }
    if (field.type === 'file') return { label: field.label, value: '' };
    const value = proposed.value.replace(/\r\n?|\n/g, '\n');
    if ((field.required && !value.trim()) || value.length > field.max ||
        (value && value.length < field.min) ||
        (field.options && !field.options.some(option => option.value === value)) ||
        /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u202a-\u202e\u2066-\u2069]/.test(value) ||
        (field.type !== 'textarea' && /[\n\r]/.test(value)) ||
        (value && field.type === 'email' && !/^[^@\s]+@[^@\s]+$/.test(value)) ||
        (value && field.type === 'url' && !URL.canParse(value))) {
      throw new FormError('Check the required value or format for ' + field.label + '.');
    }
    return { name: field.name, label: field.label, value, order: field.order };
  });
}

function visibleForm(form, index) {
  return {
    id: index + 1, title: form.title, action: form.action, submitLabel: form.submitLabel,
    fields: form.fields.map(({ name, order, ...field }) => field),
  };
}

class Session {
  constructor() {
    this.pages = new Map();
    this.tabs = new Map();
    this.nextTab = 0;
    this.siteStep = 1;
  }

  async open(address, preference) {
    const url = new URL(address);
    if (url.protocol !== 'https:' || url.username || url.password || this.browser) {
      throw new FormError('Open a new session using the site’s HTTPS address.');
    }
    try {
      this.browser = await chromium.launch({
        headless: false, executablePath: browserPath(preference), chromiumSandbox: true, timeout: timing.launch,
        args: ['--disable-background-networking', '--disable-sync', '--no-first-run',
          '--disable-quic', '--force-webrtc-ip-handling-policy=disable_non_proxied_udp'],
      });
    } catch {
      throw new FormError('Xpozio could not open Edge or Chrome. Check that a standard installation is available.');
    }
    this.context = await this.browser.newContext({
      serviceWorkers: 'block', acceptDownloads: false,
    });
    return this.openSite(url);
  }

  async openSite(url, step = 1) {
    await this.discard();
    this.invalidate();
    await this.closeWizard();
    await this.closeTabs();
    this.pendingSite = undefined;
    this.origin = url.origin;
    this.siteStep = step;
    let page = this.pages.get(this.origin);
    if (!page || page.isClosed()) {
      page = await this.context.newPage();
      this.pages.set(this.origin, page);
    }
    this.operatorPage = page;
    await page.bringToFront();
    // Interactive navigation may use a separate identity provider.
    let notice;
    try {
      await page.goto(url.href, { waitUntil: 'commit', timeout: timing.document });
    } catch {
      notice = 'The browser is open. Finish loading the page or sign in there, then return to Xpozio.';
    }
    return { origin: this.origin, step: this.siteStep, notice };
  }

  async addSite(address) {
    const target = publicHttps(address);
    if (!this.context || !target) throw new FormError('Enter the public HTTPS address of the next site.');
    return this.openSite(target, this.wizard?.step ?? this.siteStep);
  }

  queueSite(candidate, step) {
    const target = handoffAddress(candidate.address, this.origin);
    if (!target || step > 8) throw new FormError('The next site is outside the supported form workflow.');
    const token = randomUUID();
    this.pendingSite = { token, target, step };
    return { token, origin: target.origin, label: candidate.label, step };
  }

  async continueSite(token) {
    const request = this.pendingSite;
    if (!request || request.token !== token) throw new FormError('Choose a fresh site continuation.');
    return this.openSite(request.target, request.step);
  }

  async showBrowser(signIn) {
    const page = (signIn ? this.operatorPage : this.wizard?.page ?? this.actor?.page) ??
      this.operatorPage ?? this.manualPage();
    if (page.isClosed()) throw new FormError('The browser tab was closed. Open a new session.');
    await page.bringToFront();
    return {};
  }

  async preview() {
    const page = this.operatorPage;
    if (!page || page.isClosed()) throw new FormError('The application browser was closed.');
    try {
      await page.waitForLoadState('domcontentloaded', { timeout: 7000 });
    } catch {
      return { state: 'loading' };
    }
    const origin = new URL(page.url()).origin;
    if (origin === 'null') return { state: 'loading' };
    if (origin !== this.origin) return { state: 'otherSite', origin };
    const view = await page.evaluate(() => {
      const title = (document.querySelector('h1')?.innerText || document.title || '').trim().slice(0, 160);
      const signIn = /^(?:please\s+)?(?:sign[ -]?in|log[ -]?in|sign[ -]?on)\b/i;
      const asksForCredentials = Array.from(document.querySelectorAll('input[type="password"], input[autocomplete="one-time-code"]'))
        .some(field => field.getClientRects().length > 0);
      const labelFor = field => (Array.from(field.labels ?? [], label => label.innerText).join(' ').trim() ||
        field.getAttribute('aria-label') || field.getAttribute('placeholder') || field.name || '')
        .replace(/[\u0000-\u001f\u202a-\u202e\u2066-\u2069]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 100);
      let applicationLabels = [];
      for (const form of Array.from(document.querySelectorAll('form, [role="form"]')).slice(0, 20)) {
        if (!form.getClientRects().length || form.querySelector('input[type="password"]')) continue;
        const labels = Array.from(form.querySelectorAll('input:not([type="hidden"]), textarea, select')).slice(0, 70)
          .filter(field => field.getClientRects().length > 0 || field.type === 'file').map(labelFor).filter(Boolean);
        const joined = labels.join(' ');
        const applyAction = Array.from(form.querySelectorAll('button, input[type="submit"]')).slice(0, 20)
          .some(button => /\b(?:submit|send|complete) (?:your |the )?application\b|^apply(?: now)?$/i.test((button.innerText || button.value || '').trim()));
        if (/\b(?:name|e-?mail|phone)\b/i.test(joined) &&
            (applyAction || /\b(?:resume|cv|cover letter|work authorization)\b/i.test(joined))) {
          applicationLabels = [...new Set(labels)].slice(0, 20);
          break;
        }
      }
      return { title, applicationLabels, signIn: signIn.test(title) || signIn.test(document.title) || asksForCredentials };
    });
    return { state: view.signIn ? 'signIn' : 'ready', title: view.title, origin, applicationLabels: view.applicationLabels };
  }

  manualPage() {
    if (this.operatorPage && !this.operatorPage.isClosed()) {
      if (new URL(this.operatorPage.url()).origin === this.origin) return this.operatorPage;
    }
    const pages = this.context?.pages().filter(page => {
      try { return new URL(page.url()).origin === this.origin; } catch { return false; }
    }) ?? [];
    if (pages.length !== 1) {
      throw new FormError('Keep one tab for the approved site open after you sign in.');
    }
    return pages[0];
  }

  async startBrowsing() {
    await this.discard();
    this.invalidate();
    this.pendingSite = undefined;
    await this.closeWizard();
    const page = this.manualPage();
    const landing = page.url();
    const operatorCookies = await this.cookieState([this.origin, landing]);
    await this.closeTabs();
    const actor = new SignedBrowser(this.browser, this.origin);
    try {
      await actor.start(this.context, landing);
      this.activeTab = ++this.nextTab;
      this.tabs.set(this.activeTab, { actor, title: 'Signed-in page' });
      this.actor = actor;
      this.actorOperator = { landing, cookies: operatorCookies };
      return await this.browserView();
    } catch (error) {
      await this.closeTabs();
      await actor.close();
      throw error;
    }
  }

  invalidate() {
    this.approved = undefined;
    this.snapshot = undefined;
  }

  async closeWizard() {
    const wizard = this.wizard;
    this.wizard = undefined;
    await wizard?.close();
  }

  async browserView() {
    const view = await this.actor.describe();
    this.tabs.get(this.activeTab).title = view.title || 'Signed-in page';
    return this.scriptView(view, this.actor, view.links);
  }

  scriptView(view, source, links = []) {
    const forms = view.forms.map(form => ({ ...form, mode: 'script' }));
    this.snapshot = { page: source.page, context: source.context, url: view.url, forms };
    return {
      title: view.title,
      activeTab: this.activeTab,
      tabs: [...this.tabs].map(([id, { title }]) => ({ id, title })),
      step: view.step ?? this.siteStep,
      links: links.map(({ id, label, site }) => ({ id, label, site })),
      forms: forms.map((form, index) => ({
        id: index + 1, title: form.title, mode: form.mode, submitLabel: form.submitLabel, next: form.next,
        fields: form.fields.map(({ name, control, ...field }) => field),
      })),
    };
  }

  async follow(id) {
    this.invalidate();
    await this.closeWizard();
    if (!this.actor) throw new FormError('Start a signed-in browsing session first.');
    const handoff = await this.actor.follow(id);
    if (handoff) return { handoff: this.queueSite(handoff, this.siteStep) };
    return this.browserView();
  }

  async closeTabs() {
    const previous = [...this.tabs.values()];
    this.tabs.clear();
    this.activeTab = undefined;
    this.actor = undefined;
    await Promise.allSettled(previous.map(({ actor }) => actor.close()));
  }

  async changeTab(command, id) {
    if (!this.actor) throw new FormError('Start a signed-in browsing session first.');
    if (command === 'open_tab' && this.tabs.size >= 4) {
      throw new FormError('Close a signed-in tab before opening another.');
    }
    if (command !== 'open_tab' && (!Number.isInteger(id) || !this.tabs.has(id))) {
      throw new FormError('That signed-in tab is no longer open.');
    }
    if (command === 'close_tab' && this.tabs.size === 1) {
      throw new FormError('Close the browser session to leave the last tab.');
    }
    await this.discard();
    this.invalidate();
    this.pendingSite = undefined;
    await this.closeWizard();
    if (command === 'open_tab') {
      const actor = await this.actor.openTab(id);
      id = ++this.nextTab;
      this.tabs.set(id, { actor, title: 'Signed-in page' });
    } else if (command === 'close_tab') {
      const { actor } = this.tabs.get(id);
      this.tabs.delete(id);
      await actor.close();
      id = this.tabs.has(this.activeTab) ? this.activeTab : this.tabs.keys().next().value;
    }
    this.activeTab = id;
    this.actor = this.tabs.get(id).actor;
    await this.actor.page.bringToFront();
    return this.browserView();
  }

  async inspect() {
    await this.discard();
    this.snapshot = undefined;
    if (this.wizard) return this.scriptView(await this.wizard.describe(), this.wizard);
    if (this.actor) {
      const result = await this.browserView();
      if (result.forms.length) return result;
    }
    const page = this.manualPage();
    const url = page.url();
    const forms = await page.evaluate(readForms);
    if (page.url() !== url) throw new FormError('The page moved. Inspect the form again.');
    this.snapshot = { page, context: this.context, url, forms };
    return { title: '', links: [], forms: forms.map(visibleForm) };
  }

  async stage(id, values, attachments = []) {
    await this.discard();
    let snapshot = this.snapshot;
    const form = Number.isInteger(id) && snapshot?.forms[id - 1];
    if (!form) throw new FormError('Inspect and choose a form first.');
    const fields = checkedValues(form, values);
    const script = form.mode === 'script';
    let held;
    if (script) {
      const active = this.wizard ?? this.actor;
      if (!active || snapshot.page !== active.page || snapshot.page.url() !== snapshot.url) {
        throw new FormError('The form page changed. Find the form again.');
      }
      const operatorScope = [this.origin, this.actorOperator.landing];
      if (await this.cookieState(operatorScope) !== this.actorOperator.cookies) {
        throw new FormError('The sign-in session changed. Start a new browse to review a submission.');
      }
      if (!this.wizard) {
        const wizard = new FormWizard(this.actor, this.siteStep);
        try {
          await wizard.start(snapshot.url);
          this.wizard = wizard;
          snapshot = this.snapshot = { ...snapshot, page: wizard.page, context: wizard.context };
        } catch (error) {
          await wizard.close();
          throw error;
        }
      }
      try {
        held = await this.wizard.advance(form, fields, attachments);
        if (held.view) return { kind: 'step', view: this.scriptView(held.view, this.wizard) };
      } catch (error) {
        await this.wizard.cancelRequests(true);
        throw error;
      }
    } else if (attachments.length) {
      throw new FormError('Open this form in the guided browser to attach files.');
    }
    return this.prepareReview(snapshot, form, id, fields, held);
  }

  async prepareReview(snapshot, form, id, fields, held) {
    const token = randomUUID();
    const script = form.mode === 'script';
    const submission = held?.submission;
    const action = submission?.action ?? form.action;
    const cookies = await this.cookieState(submission?.service ? snapshot.url : action, snapshot.context);
    const operatorScope = script ? [this.origin, this.actorOperator.landing] : [this.origin, action];
    const operatorCookies = await this.cookieState(operatorScope);
    if (script && operatorCookies !== this.actorOperator.cookies) {
      await this.wizard.cancelRequests(true);
      throw new FormError('The sign-in session changed. Start a new browse to review a submission.');
    }
    this.approved = { snapshot, form, id, fields, token, cookies, operatorCookies, operatorScope, held, expires: Date.now() + 300000 };
    return {
      token, action: submission?.displayAction ?? action, method: submission?.method ?? 'POST',
      external: submission?.service ?? false, signed: submission?.signed ?? false,
      submitLabel: held?.kind === 'upload' || submission?.service ? 'Attach selected files' : form.submitLabel,
      kind: held?.kind ?? 'submit', files: submission?.files ?? [],
      fields: submission?.values ?? fields.map(({ label, value }) => ({ label, value })),
      button: !script && form.button ? { label: form.submitLabel, value: form.button.value } : null,
    };
  }

  async discard() {
    const held = this.approved?.held;
    this.approved = undefined;
    if (held) await this.wizard?.cancelRequests(true);
    return {};
  }

  async cookieState(url, context = this.context) {
    const cookies = (await context.cookies(url)).map(cookie => JSON.stringify(cookie));
    return cookies.sort().join('\n');
  }

  async submit(token) {
    const review = this.approved;
    this.approved = undefined;
    if (!review || review.token !== token || review.expires < Date.now()) {
      if (review?.held) await this.wizard?.cancelRequests(true);
      throw new FormError('Confirm a fresh submission review first.');
    }
    const { snapshot: { page, url, context }, form, fields, id, held } = review;
    const submission = held?.submission;
    const changed = 'The form or sign-in page changed. Inspect it again before submitting.';
    const action = submission?.action ?? form.action;
    const external = submission?.service === true;
    if (page.isClosed() || page.url() !== url ||
        (external ? !serviceAddress(action, this.origin) : new URL(action).origin !== this.origin)) {
      await this.wizard?.cancelRequests(true);
      throw new FormError(changed);
    }
    const sameForm = held ? this.wizard?.page === page && this.wizard.requests[0] === held.request
      : JSON.stringify((await page.evaluate(readForms))[id - 1]) === JSON.stringify(form);
    const cookies = await this.cookieState(external ? url : action, context);
    if (page.url() !== url || !sameForm ||
        cookies !== review.cookies || await this.cookieState(review.operatorScope) !== review.operatorCookies) {
      await this.wizard?.cancelRequests(true);
      throw new FormError(changed);
    }
    this.snapshot = undefined;
    const data = new URLSearchParams();
    const controls = submission ? [] : [...form.hidden, ...fields, ...(form.button ? [form.button] : [])];
    for (const { name, value } of controls.sort((a, b) => a.order - b.order)) {
      data.append(name, value.replace(/\r\n?|\n/g, '\r\n'));
    }
    let response;
    try {
      response = external ? await sendServiceUpload(submission, this.origin, timing.write)
        : await context.request.fetch(action, {
        method: submission?.method ?? 'POST',
        data: submission?.body ?? data.toString(),
        headers: {
          ...(submission?.headers ?? { 'content-type': 'application/x-www-form-urlencoded' }),
          origin: this.origin, referer: url.split('#')[0],
        },
        maxRedirects: 0,
        maxRetries: 0,
        timeout: timing.write,
      });
    } catch (error) {
      await this.wizard?.cancelRequests();
      if (error instanceof SiteScopeError) throw error;
      throw new FormError('The request outcome is unknown. Check the site before trying again.');
    }
    try {
      const status = response.status();
      if (held) {
        const view = await this.wizard.apply(held, response, url).catch(() => null);
        if (view?.handoff) return { status, handoff: this.queueSite(view.handoff, view.step) };
        if (view?.review) {
          try {
            const next = { ...review.snapshot, url: page.url() };
            return { status, nextReview: await this.prepareReview(next, form, id, fields, view.review) };
          } catch (error) {
            await this.wizard.cancelRequests();
            return { status, notice: error.message };
          }
        }
        if (view?.notice) return { status, notice: view.notice };
        if (view?.forms.length && held.kind !== 'submit') {
          return { status, view: this.scriptView(view, this.wizard) };
        }
      }
      return { status };
    } finally {
      await response.dispose().catch(() => {});
    }
  }

  async close() {
    this.snapshot = undefined;
    this.approved = undefined;
    await this.browser?.close();
  }
}

async function main() {
  const session = new Session();
  const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
  try {
    for await (const line of input) {
      let id;
      try {
        if (line.length > 12 * 1024 * 1024) throw new FormError('The form request is too large.');
        const request = JSON.parse(line);
        id = request.id;
        let result;
        switch (request.command) {
          case 'open': result = await session.open(request.url, request.browser); break;
          case 'add_site': result = await session.addSite(request.url); break;
          case 'continue_site': result = await session.continueSite(request.token); break;
          case 'show_browser': result = await session.showBrowser(request.signIn === true); break;
          case 'preview': result = await session.preview(); break;
          case 'browse': result = await session.startBrowsing(); break;
          case 'follow': result = await session.follow(request.link); break;
          case 'open_tab': result = await session.changeTab(request.command, request.link); break;
          case 'switch_tab':
          case 'close_tab': result = await session.changeTab(request.command, request.tab); break;
          case 'inspect': result = await session.inspect(); break;
          case 'stage': result = await session.stage(request.form, request.values, request.attachments); break;
          case 'discard': result = await session.discard(); break;
          case 'submit': result = await session.submit(request.token); break;
          default: throw new FormError('Unknown form command.');
        }
        process.stdout.write(JSON.stringify({ id, result }) + '\n');
      } catch (error) {
        const failure = error instanceof FormError || error instanceof BrowserFlowError || error instanceof SiteScopeError
          ? error.message : error.name === 'TimeoutError'
            ? 'The browser could not finish this action in time. Use Show browser to check the current page.'
            : 'The browser could not complete the form action. Check that the browser and site are open.';
        process.stdout.write(JSON.stringify({ id, error: failure }) + '\n');
      }
    }
  } finally {
    await session.close();
  }
}

if (require.main === module) main().catch(() => { process.exitCode = 1; });
module.exports = { Session };
