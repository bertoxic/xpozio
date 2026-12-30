'use strict';

const { setTimeout: delay } = require('node:timers/promises');
const timing = require('./timing.cjs');
const { handoffAddress, serviceAddress, uploadField, uploadHeader, secretField } = require('./site-scope.cjs');
const {
  BrowserFlowError, pageDescription, scopedUrl, readableUrl, networkAddress,
  routeHeaders, payloadReview, sensitive, signedHeaders, writeMethods,
} = require('./signed-browser.cjs');

const fileLimit = 4 * 1024 * 1024;
const totalFileLimit = 8 * 1024 * 1024;
const textLimit = 60000;
const maxSteps = 8;
const media = new Map([
  ['pdf', 'application/pdf'], ['png', 'image/png'], ['jpg', 'image/jpeg'], ['jpeg', 'image/jpeg'],
  ['gif', 'image/gif'], ['webp', 'image/webp'], ['txt', 'text/plain'], ['csv', 'text/csv'],
  ['docx', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'],
  ['xlsx', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'],
]);

function selectedFiles(choices, form) {
  if (!Array.isArray(choices) || choices.length > 3) {
    throw new BrowserFlowError('Choose at most three files for this form.');
  }
  const result = new Map();
  let total = 0;
  let count = 0;
  for (const row of choices) {
    const field = form.fields.find(field => field.id === row?.id && field.type === 'file');
    const entries = row?.files;
    if (!field || result.has(field.id) || !Array.isArray(entries) ||
        entries.length < 1 || entries.length > (field.multiple ? 3 : 1)) {
      throw new BrowserFlowError('Choose files for an attachment field shown on this step.');
    }
    const files = [];
    for (const entry of entries) {
      const { name, data } = entry ?? {};
      if (typeof name !== 'string' || name.length < 1 || name.length > 150 ||
          /[\\/:*?"<>|%\u0000-\u001f\u202a-\u202e\u2066-\u2069]/.test(name) ||
          /[. ]$/.test(name) || typeof data !== 'string' ||
          data.length > Math.ceil(fileLimit / 3) * 4) {
        throw new BrowserFlowError('Use a regular file with a supported name and up to 4 MB.');
      }
      const buffer = Buffer.from(data, 'base64');
      total += buffer.length;
      count++;
      if (!buffer.length || buffer.length > fileLimit || total > totalFileLimit ||
          count > 3 || buffer.toString('base64') !== data) {
        throw new BrowserFlowError('Choose at most three nonempty files, up to 4 MB each and 8 MB total.');
      }
      const mimeType = media.get(name.split('.').at(-1).toLowerCase()) ?? 'application/octet-stream';
      const tokens = field.accept.split(',').map(value => value.trim().toLowerCase()).filter(Boolean);
      if (tokens.length && !tokens.some(token => token.startsWith('.') ? name.toLowerCase().endsWith(token)
        : token.endsWith('/*') ? mimeType.startsWith(token.slice(0, -1)) : mimeType === token)) {
        throw new BrowserFlowError('The selected file type does not match ' + field.label + '.');
      }
      files.push({ name, mimeType, buffer });
    }
    result.set(field.id, files);
  }
  return result;
}

function formShape(form) {
  return JSON.stringify(form && {
    index: form.index, title: form.title, button: form.button, submitLabel: form.submitLabel,
    fields: form.fields.map(({ value: _, attached: ignored, ...field }) => field),
  });
}

async function reviewRequest(captured, origin, known, pendingFiles) {
  const service = serviceAddress(captured.url, origin);
  const action = service ?? scopedUrl(captured.url, origin);
  if (!action || (!service && action.search) || action.hash ||
      sensitive.test(decodeURIComponent(action.pathname)) ||
      /auto.?save|analytics|telemetry|heartbeat/i.test(action.pathname) ||
      !writeMethods.has(captured.method) || captured.headers.authorization) {
    throw new BrowserFlowError('The site generated an unsupported or out-of-scope request.');
  }
  const headers = Object.fromEntries(Object.entries(captured.headers)
    .filter(([key]) => service ? uploadHeader.test(key) : signedHeaders.has(key)));
  const contentType = headers['content-type']?.split(';')[0].trim().toLowerCase();
  const bodyBytes = captured.body ?? Buffer.alloc(0);
  let signed = Boolean(service && [...action.searchParams.keys()].some(key => secretField.test(key) || /^sig$/i.test(key)));
  let values = [];
  const files = [];
  const included = [];
  if (contentType === 'multipart/form-data' && bodyBytes.length) {
    if (bodyBytes.length > totalFileLimit + textLimit) throw new BrowserFlowError('The upload is too large.');
    let parts;
    try {
      parts = await new Response(bodyBytes, { headers: { 'content-type': headers['content-type'] } }).formData();
    } catch {
      throw new BrowserFlowError('The site generated an unreadable file upload.');
    }
    const fields = new URLSearchParams();
    for (const [key, part] of parts) {
      if (typeof part === 'string') {
        if (service && (!uploadField.test(key) || part.length > 18000)) {
          throw new BrowserFlowError('The external upload included fields beyond the file and its upload authorization.');
        }
        if (service && secretField.test(key)) signed = true;
        else fields.append(key, part);
        continue;
      }
      if (!part.name && part.size === 0) continue;
      if (!key || key.length > 120 || sensitive.test(key) || /[\u0000-\u001f\u202a-\u202e\u2066-\u2069]/.test(key) ||
          !part.name || part.size > fileLimit || files.length >= 3) {
        throw new BrowserFlowError('The site generated an unsupported file attachment.');
      }
      const buffer = Buffer.from(await part.arrayBuffer());
      const selected = known.find(file => file.name === part.name && file.buffer.equals(buffer));
      if (!selected) {
        throw new BrowserFlowError('An outgoing attachment did not match a file you selected.');
      }
      included.push(selected);
      files.push({ label: key, name: part.name, size: part.size });
    }
    values = payloadReview('application/x-www-form-urlencoded', fields.toString(), true);
  } else if (bodyBytes.length &&
      ['application/json', 'application/x-www-form-urlencoded'].includes(contentType)) {
    if (bodyBytes.length > textLimit) throw new BrowserFlowError('The form request is too large.');
    let body;
    try {
      body = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bodyBytes);
    } catch {
      throw new BrowserFlowError('The form generated a request with unsupported text encoding.');
    }
    values = payloadReview(contentType, body, true);
  } else if (bodyBytes.length) {
    const selected = known.filter(file =>
      (contentType === file.mimeType || contentType === 'application/octet-stream') && file.buffer.equals(bodyBytes));
    if (selected.length !== 1) throw new BrowserFlowError('The site generated an unsupported request or changed the selected file.');
    included.push(selected[0]);
    files.push({ label: 'File', name: selected[0].name, size: bodyBytes.length });
  }
  if (pendingFiles.size && !included.some(file => pendingFiles.has(file))) {
    throw new BrowserFlowError('The prepared request did not contain a verifiable attachment.');
  }
  if (service && !files.length) {
    throw new BrowserFlowError('A separate service can only receive verified files you chose.');
  }
  return {
    action: action.href, displayAction: service ? action.origin + action.pathname : action.href,
    method: captured.method, body: bodyBytes, headers, values, files, included,
    service: Boolean(service), signed,
  };
}

class FormWizard {
  constructor(actor, step = 1) {
    this.actor = actor;
    this.origin = actor.origin;
    this.cache = new Map(actor.cache);
    this.known = [];
    this.pendingFiles = new Set();
    this.approvedFiles = new Set();
    this.phase = 'load';
    this.requests = [];
    this.step = step;
    this.chainedRequests = 0;
  }

  async start(url) {
    this.context = await this.actor.blockedContext(await this.actor.storage(this.actor.context), route => this.route(route));
    this.page = await this.context.newPage();
    await this.page.bringToFront();
    await this.page.goto(url, { waitUntil: 'domcontentloaded', timeout: timing.preview });
    await this.page.waitForLoadState('networkidle', { timeout: 1200 }).catch(() => {});
    this.phase = 'idle';
  }

  async route(route) {
    const request = route.request();
    const method = request.method();
    const item = this.cache.get(request.url());
    if (['load', 'settle', 'afterUpload'].includes(this.phase) && method === 'GET' && item) {
      await route.fulfill(item).catch(() => {});
      return;
    }
    let mainFrame = false;
    try { mainFrame = request.frame() === this.page?.mainFrame(); } catch {}
    if (mainFrame && method === 'OPTIONS' && serviceAddress(request.url(), this.origin)) {
      const headers = request.headers();
      const fields = (headers['access-control-request-headers'] ?? '').split(',').map(key => key.trim()).filter(Boolean);
      const requested = headers['access-control-request-method'];
      if (headers.origin === this.origin && writeMethods.has(requested) && fields.every(key => uploadHeader.test(key))) {
        await route.fulfill({ status: 204, headers: {
          'access-control-allow-origin': this.origin, 'access-control-allow-methods': requested,
          'access-control-allow-headers': fields.join(', '),
        } }).catch(() => {});
        return;
      }
    }
    if (mainFrame && ['editing', 'attaching', 'advancing', 'afterUpload'].includes(this.phase) &&
        (method !== 'GET' && method !== 'HEAD' || request.isNavigationRequest())) {
      if (this.requests.length < 3) {
        this.requests.push({ route, url: request.url(), method,
          headers: request.headers(), body: request.postDataBuffer() });
        return;
      }
    }
    await route.abort().catch(() => {});
  }

  async describe() {
    const url = this.page.url();
    if (!scopedUrl(url, this.origin)) throw new BrowserFlowError('The form left the approved site.');
    const view = await this.page.evaluate(pageDescription, sensitive.source);
    if (this.page.url() !== url) throw new BrowserFlowError('The form changed while Xpozio was reading it.');
    return { ...view, url, step: this.step };
  }

  async cancelRequests(revoke = false) {
    const requests = this.requests;
    this.requests = [];
    this.phase = 'idle';
    await Promise.all(requests.map(request => request.route.abort().catch(() => {})));
    if (revoke && this.attachmentControls?.controls.length) {
      const { controls, files } = this.attachmentControls;
      this.attachmentControls = undefined;
      for (const control of controls) await control.setInputFiles([], { timeout: 700 }).catch(() => {});
      for (const file of files) {
        this.pendingFiles.delete(file);
        if (!this.approvedFiles.has(file)) this.known = this.known.filter(entry => entry !== file);
      }
    }
  }

  async close() {
    await this.cancelRequests();
    await this.context?.close();
  }

  async advance(form, normalized, attachments) {
    if (this.phase !== 'idle' || this.step > maxSteps ||
        (form.next && this.step === maxSteps) || this.page.isClosed()) {
      throw new BrowserFlowError('The form reached its step limit or needs to be reopened.');
    }
    const current = (await this.describe()).forms.find(candidate => candidate.index === form.index);
    if (formShape(current) !== formShape(form)) throw new BrowserFlowError('The form changed. Inspect this step again.');
    this.attachmentControls = { controls: [], files: [] };
    this.chainedRequests = 0;
    const chosen = selectedFiles(attachments, form);
    for (const [id, files] of chosen) {
      const stable = [];
      for (const file of files) {
        const existing = this.known.find(entry => file.name === entry.name && file.buffer.equals(entry.buffer));
        if (existing) {
          stable.push(existing);
          continue;
        }
        const bytes = this.known.reduce((sum, entry) => sum + entry.buffer.length, file.buffer.length);
        if (this.known.length >= 3 || bytes > totalFileLimit) {
          throw new BrowserFlowError('This form session is limited to three files and 8 MB total. Open it again to change files.');
        }
        this.known.push(file);
        stable.push(file);
      }
      chosen.set(id, stable);
    }
    const controls = this.page.locator('form, [role="form"]').nth(form.index).locator('input, textarea, select, button');
    this.phase = 'editing';
    let lastEdited;
    for (const [index, field] of form.fields.entries()) {
      if (field.type === 'file' || normalized[index].value === current.fields[index].value) continue;
      const control = controls.nth(field.control);
      if (field.options) await control.selectOption(normalized[index].value, { timeout: timing.field });
      else await control.fill(normalized[index].value, { timeout: timing.field });
      lastEdited = control;
    }
    await lastEdited?.blur({ timeout: timing.field });
    await delay(650);
    if (this.requests.length) throw new BrowserFlowError('The form tries to send data while fields are edited. Xpozio stopped the preview.');
    for (const field of form.fields.filter(field => field.type === 'file')) {
      const files = chosen.get(field.id);
      if (files) {
        this.phase = 'attaching';
        const control = controls.nth(field.control);
        this.attachmentControls.controls.push(control);
        this.attachmentControls.files.push(...files);
        for (const file of files) this.pendingFiles.add(file);
        try {
          await control.setInputFiles(files, { timeout: timing.file });
        } catch {
          throw new BrowserFlowError('The offline browser could not prepare the selected file. Try again or choose a smaller file.');
        }
        await delay(700);
        if (this.requests.length) return this.capture('upload', form);
      } else if (field.required && !current.fields[field.id - 1].attached.length) {
        throw new BrowserFlowError('Choose the required attachment for ' + field.label + '.');
      }
    }
    this.phase = 'advancing';
    await controls.nth(form.button).click({ timeout: timing.click, noWaitAfter: true }).catch(() => {});
    await delay(1300);
    if (this.requests.length) return this.capture(form.next ? 'continue' : 'submit', form);
    this.phase = 'idle';
    const view = await this.describe();
    if (!form.next || formShape(view.forms.find(candidate => candidate.index === form.index)) === formShape(form)) {
      throw new BrowserFlowError('The page did not advance or generate a reviewable request. Check the required fields.');
    }
    this.step++;
    return { view: { ...view, step: this.step } };
  }

  async capture(kind, form) {
    this.phase = 'review';
    if (this.requests.length !== 1) throw new BrowserFlowError('This step generated multiple requests. Xpozio could not review it.');
    const request = this.requests[0];
    const submission = await reviewRequest(request, this.origin, this.known, this.pendingFiles);
    if (kind === 'upload' && !submission.files.length) {
      throw new BrowserFlowError('Attaching the file triggered a request that could not be reviewed as an upload.');
    }
    return { submission, kind, request, form };
  }

  async apply(held, response, url) {
    if (this.requests[0] !== held.request || this.phase !== 'review') {
      throw new BrowserFlowError('The preview expired before it could continue.');
    }
    this.requests = [];
    const followsUpload = held.submission.files.length > 0 && this.chainedRequests < 3;
    this.phase = followsUpload ? 'afterUpload' : 'settle';
    const status = response.status();
    if (status >= 200 && status < 400) {
      for (const file of held.submission.included) {
        this.pendingFiles.delete(file);
        this.approvedFiles.add(file);
      }
    }
    const headers = response.headers();
    let location;
    let handoff;
    try {
      if (headers.location && !held.submission.service) {
        const next = new URL(headers.location, url);
        location = readableUrl(next, this.origin, true);
        handoff = handoffAddress(next, this.origin);
      }
    } catch {}
    if ([301, 302, 303].includes(status) && handoff && !this.pendingFiles.size && this.step < maxSteps) {
      await held.request.route.abort().catch(() => {});
      this.phase = 'idle';
      return { handoff: { address: handoff.href, label: held.form.submitLabel }, step: this.step + 1 };
    }
    if ([301, 302, 303].includes(status) && location && held.kind !== 'submit') {
      await held.request.route.abort().catch(() => {});
      let next;
      try {
        next = await this.context.request.get(networkAddress(location), { maxRedirects: 0, maxRetries: 0, timeout: timing.resource });
        if (next.ok() && Number(next.headers()['content-length'] ?? 0) <= 2 * 1024 * 1024) {
          const body = await next.body();
          if (body.length <= 2 * 1024 * 1024) {
            this.cache.set(networkAddress(location), { status: next.status(), headers: routeHeaders(next.headers()), body });
            await this.page.goto(location.href, { waitUntil: 'domcontentloaded', timeout: timing.preview });
          }
        }
      } catch {
        // The reviewed write already happened. The UI reports its HTTP status.
      } finally {
        await next?.dispose().catch(() => {});
      }
    } else if (status < 300 || status >= 400) {
      try {
        if (Number(headers['content-length'] ?? 0) > 2 * 1024 * 1024) throw new Error('Response too large');
        const body = await response.body();
        if (body.length > 2 * 1024 * 1024) throw new Error('Response too large');
        const result = routeHeaders(headers);
        if (held.submission.service) {
          result['access-control-allow-origin'] = this.origin;
          result['access-control-expose-headers'] = 'ETag, Location, Content-Type';
        }
        await held.request.route.fulfill({ status, headers: result, body });
      } catch {
        await held.request.route.abort().catch(() => {});
      }
    } else {
      await held.request.route.abort().catch(() => {});
    }
    await delay(followsUpload ? 1700 : 550);
    if (followsUpload && this.requests.length) {
      this.chainedRequests++;
      try {
        const next = await this.capture(held.kind === 'continue' ? 'continue' : 'submit', held.form);
        return { review: next };
      } catch (error) {
        await this.cancelRequests();
        return { notice: error instanceof BrowserFlowError ? error.message : 'The follow-up request could not be reviewed.' };
      }
    }
    this.phase = 'idle';
    const view = await this.describe().catch(() => null);
    if (!view) return null;
    const current = view.forms.find(form => form.index === held.form.index);
    const moved = view.url !== url || current?.title !== held.form.title ||
      (held.kind === 'continue' && formShape(current) !== formShape(held.form));
    if (held.kind !== 'submit' && status >= 200 && status < 400 && moved && view.forms.length) {
      this.step++;
    }
    return { ...view, step: this.step };
  }
}

module.exports = { FormWizard };
