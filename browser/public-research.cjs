'use strict';

const https = require('node:https');
const { publicHttps, resolvePublicIpv4 } = require('./site-scope.cjs');
const timing = require('./timing.cjs');

const writes = /(?:^|[^a-z0-9])(?:add|approve|auth|cancel|checkout|confirm|create|delete|download|invite|join|login|logout|password|pay|publish|purchase|remove|reset|revoke|save|send|signin|signout|signup|submit|subscribe|transfer|unsubscribe|update|upload)(?:[^a-z0-9]|$)/i;
const transportTypes = new Set(['script', 'stylesheet', 'image', 'font', 'xhr', 'fetch']);
const maxResourceBytes = 5 * 1024 * 1024;

function approvedResource(request, origin) {
  const url = publicHttps(request.url());
  if (!url || url.origin !== origin || request.method() !== 'GET' ||
      !transportTypes.has(request.resourceType()) || url.href.length > 2048) return null;
  try {
    const path = decodeURIComponent(url.pathname).replace(/([a-z])([A-Z])/g, '$1-$2');
    if (writes.test(path) ||
        [...url.searchParams.keys()].some(key => writes.test(key) || /token|key|signature|password|secret/i.test(key))) return null;
  } catch {
    return null;
  }
  return url;
}

async function fetchPublicResource(url) {
  const address = await resolvePublicIpv4(url);
  return new Promise((resolve, reject) => {
    const request = https.get(url, {
      family: 4, agent: false, autoSelectFamily: false,
      lookup: (_host, _options, callback) => callback(null, address, 4),
      headers: { accept: '*/*', 'accept-encoding': 'identity', 'user-agent': 'Xpozio/1.0' },
    }, response => {
      const encoding = response.headers['content-encoding'];
      if (response.statusCode < 200 || response.statusCode >= 300 ||
          response.headers['content-disposition'] || (encoding && encoding !== 'identity') ||
          Number(response.headers['content-length']) > maxResourceBytes) {
        request.destroy(new Error('Unsupported public browser resource.'));
        return;
      }
      const chunks = [];
      let bytes = 0;
      response.on('data', chunk => {
        bytes += chunk.length;
        if (bytes > maxResourceBytes) request.destroy(new Error('The browser resource exceeded its size limit.'));
        else chunks.push(chunk);
      });
      response.on('error', reject);
      response.on('end', () => resolve({
        status: response.statusCode,
        contentType: response.headers['content-type'] || 'application/octet-stream',
        body: Buffer.concat(chunks),
      }));
    });
    const timeout = setTimeout(() => request.destroy(new Error('The browser resource timed out.')), timing.resource);
    request.on('error', reject);
    request.on('close', () => clearTimeout(timeout));
  });
}

module.exports = { approvedResource, fetchPublicResource };
