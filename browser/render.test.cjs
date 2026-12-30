'use strict';

const assert = require('node:assert/strict');
const { test } = require('node:test');
const { chromium } = require('playwright-core');
const { browserPath } = require('./browser-path.cjs');
const { createSession } = require('./render.cjs');
const { approvedResource } = require('./public-research.cjs');

test('scrolls to new evidence, expands sections, and clicks a scoped link', async () => {
  const browser = await chromium.launch({ executablePath: browserPath(), headless: true, chromiumSandbox: true });
  try {
    const command = await createSession(browser);
    const from = 'https://example.org';
    const target = 'https://example.org/details';
    const html = `<title>Research fixture</title><main>
      <h1>Public research</h1><div style="height:1050px"></div>
      <h2>Evidence index</h2>
      <details><summary>Recorded figures</summary><p>The source reports 137 observations.</p></details>
      <a href="/details#more" target="_blank">View methodology</a>
      <a href="https://example.net/other">Different website</a>
      <a href="/download/file" download>Download</a>
      <div style="height:950px"></div></main>`;

    const initial = await command({ action: 'show', url: from, html });
    assert.equal(initial.viewport.y, 0);
    assert.match(initial.viewport.text, /Public research/);
    assert.deepEqual(initial.links, []);

    const scrolled = await command({ action: 'scroll_down', from });
    assert.ok(scrolled.viewport.y > 0);
    assert.match(scrolled.viewport.text, /Evidence index/);
    assert.deepEqual(scrolled.links, [{ label: 'View methodology', url: target }]);

    const expanded = await command({ action: 'expand', from, element: scrolled.details[0].id });
    assert.match(expanded.viewport.text, /137 observations/);
    assert.deepEqual(expanded.details, []);

    const top = await command({ action: 'scroll_up', from });
    assert.equal(top.viewport.y, 0);
    const found = await command({ action: 'find', from, text: 'Evidence index' });
    assert.ok(found.viewport.y > 0);

    await assert.rejects(command({ action: 'follow', from, url: 'https://example.net/other', html: '<h1>Outside</h1>' }), /approved page/);
    await assert.rejects(command({ action: 'follow', from, url: 'https://example.org/missing', html: '<h1>Invented</h1>' }), /no longer available/);
    const opened = await command({ action: 'follow', from, url: target, html: '<title>Methodology</title><h1>Study protocol</h1>' });
    assert.equal(opened.url, target);
    assert.match(opened.viewport.text, /Study protocol/);
  } finally {
    await browser.close();
  }
});

test('JavaScript mode runs a site script, clicks controls, and reads async results', async () => {
  const browser = await chromium.launch({ executablePath: browserPath(), headless: true, chromiumSandbox: true });
  const requests = [];
  const from = 'https://example.org/catalog';
  const widget = `
    const root = document.querySelector('main');
    const metrics = document.createElement('button');
    metrics.textContent = 'Metrics';
    metrics.setAttribute('role', 'tab');
    metrics.setAttribute('aria-selected', 'false');
    root.append(metrics);
    metrics.addEventListener('click', () => {
      metrics.setAttribute('aria-selected', 'true');
      history.replaceState(null, '', '#metrics');
      const more = document.createElement('button');
      more.textContent = 'Load more';
      root.append(more);
      more.addEventListener('click', async () => {
        const response = await fetch('/api/results?page=2');
        const details = await response.json();
        root.append(document.createTextNode(details.text));
        fetch('/api/results', {method: 'POST', body: 'write me'}).catch(() => {});
        fetch('/api/delete?item=1').catch(() => {});
        fetch('https://example.net/collect').catch(() => {});
      });
    });`;

  try {
    const command = await createSession(browser, { javascript: true, fetchResource: async url => {
      requests.push(url.toString());
      const script = url.pathname === '/widget.js';
      return { status: 200, contentType: script ? 'text/javascript' : 'application/json',
        body: Buffer.from(script ? widget : JSON.stringify({ text: '42 verified results loaded' })) };
    } });
    const html = `<title>Dynamic research catalog</title><main><h1>Catalog</h1>
      <button type="button" aria-expanded="false">Delete account</button>
      <form><button>Search</button></form></main><script src="/widget.js"></script>`;
    const initial = await command({ action: 'show', url: from, html });
    assert.equal(initial.javascript, true);
    assert.deepEqual(initial.controls.map(control => control.label), ['Metrics']);
    const metrics = initial.controls[0];
    await assert.rejects(command({ action: 'click', from, element: metrics.id, label: 'Old label' }), /changed/);
    const tab = await command({ action: 'click', from, element: metrics.id, label: metrics.label });
    assert.equal(tab.controls[0].state, 'true');
    const more = tab.controls.find(control => control.label === 'Load more');
    const loaded = await command({ action: 'click', from, element: more.id, label: more.label });
    assert.match(loaded.viewport.text, /42 verified results loaded/);
    assert.deepEqual(requests, ['https://example.org/widget.js', 'https://example.org/api/results?page=2']);

    const scriptFree = await createSession(browser);
    const snapshot = await scriptFree({ action: 'show', url: from, html });
    assert.equal(snapshot.javascript, false);
    assert.deepEqual(snapshot.controls, []);
  } finally {
    await browser.close();
  }
});

test('the public resource broker admits only bounded same-origin reads', () => {
  const request = (url, method = 'GET', resourceType = 'fetch') => ({ url: () => url, method: () => method, resourceType: () => resourceType });
  const origin = 'https://example.org';
  assert.equal(approvedResource(request(`${origin}/api/catalog?page=3`), origin)?.origin, origin);
  assert.equal(approvedResource(request(`${origin}/api/catalog`, 'POST'), origin), null);
  assert.equal(approvedResource(request(`${origin}/api/%64elete`), origin), null);
  assert.equal(approvedResource(request(`${origin}/api/catalog?access_token=example`), origin), null);
  assert.equal(approvedResource(request('https://example.net/script.js', 'GET', 'script'), origin), null);
});
