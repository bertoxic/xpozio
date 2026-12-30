'use strict';

const dns = require('node:dns/promises');
const https = require('node:https');
const { isIPv4 } = require('node:net');

const hostName = /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$/;
const accountAction = /password|credential|logout|signout|delete|checkout|payment|revoke|unsubscribe/i;
const handoffQuery = /^(?:state|code|ticket|token|relaystate|session_state|nonce|flow|handoff|continuation|continue|step|id|client_id|redirect_uri|response_type|scope)$/i;
const signedQuery = /^(?:x-(?:amz|goog)-(?:algorithm|credential|date|expires|signedheaders|signature|security-token|content-sha256|user-project|checksum-[a-z0-9]+)|awsaccesskeyid|googleaccessid|signature|expires|sv|st|se|sr|sp|spr|sig|skt|ske|sks|skv|skoid|sktid|ses|comp|blockid|partnumber|uploadid)$/i;
const uploadField = /^(?:key|bucket|policy|acl|content-type|success_action_status|awsaccesskeyid|googleaccessid|signature|x-(?:amz|goog)-(?:algorithm|credential|date|signature|security-token|content-sha256|checksum-[a-z0-9]+))$/i;
const uploadHeader = /^(?:content-type|content-md5|x-(?:amz|goog)-(?:content-sha256|checksum-[a-z0-9]+)|x-ms-blob-type)$/i;
const secretField = /policy|credential|signature|security-token|accesskeyid/i;

class SiteScopeError extends Error {}

function publicHttps(input) {
  try {
    const url = new URL(input);
    if (url.protocol === 'https:' && !url.port && !url.username && !url.password &&
        hostName.test(url.hostname) && !/\.(?:local|localhost|internal|lan|test|invalid|example)$/.test(url.hostname) &&
        url.href.length <= 8192) return url;
  } catch {}
  return null;
}

function handoffAddress(input, currentOrigin) {
  const target = publicHttps(input);
  try {
    if (target && target.origin !== currentOrigin && target.href.length <= 4096 &&
        !accountAction.test(decodeURIComponent(target.pathname)) &&
        [...target.searchParams.keys()].every(key => handoffQuery.test(key))) return target;
  } catch {}
  return null;
}

function serviceAddress(input, sourceOrigin) {
  const target = publicHttps(input);
  if (!target || target.origin === sourceOrigin || target.hash ||
      [...target.searchParams.keys()].some(name => !signedQuery.test(name))) return null;
  try {
    if (accountAction.test(decodeURIComponent(target.pathname))) return null;
  } catch {
    return null;
  }
  return target;
}

function publicIpv4(address) {
  if (!isIPv4(address)) return false;
  const [a, b, c] = address.split('.').map(Number);
  return a > 0 && a < 224 && a !== 10 && a !== 127 &&
    !(a === 100 && b >= 64 && b <= 127) && !(a === 169 && b === 254) &&
    !(a === 172 && b >= 16 && b <= 31) &&
    !(a === 192 && (b === 0 || b === 168 || (b === 88 && c === 99))) &&
    !(a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) &&
    !(a === 203 && b === 0 && c === 113);
}

async function resolvePublicIpv4(target) {
  let timer;
  try {
    const records = await Promise.race([
      dns.lookup(target.hostname, { family: 4, all: true }),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error('DNS timeout')), 6500);
      }),
    ]);
    if (records.length && records.every(record => publicIpv4(record.address))) return records[0].address;
  } catch {}
  finally { clearTimeout(timer); }
  throw new SiteScopeError('The site did not resolve to a public IPv4 address.');
}

async function sendServiceUpload(submission, sourceOrigin, timeout) {
  const target = serviceAddress(submission.action, sourceOrigin);
  if (!target || !['POST', 'PUT', 'PATCH'].includes(submission.method) || !submission.files?.length) {
    throw new SiteScopeError('The upload destination or file review changed. No file was sent.');
  }
  let address;
  try {
    address = await resolvePublicIpv4(target);
  } catch {
    throw new SiteScopeError('The upload service did not resolve to a public address. No file was sent.');
  }
  const headers = Object.fromEntries(Object.entries(submission.headers).filter(([key]) => uploadHeader.test(key)));
  headers['content-length'] = submission.body.length;
  // A fresh transport sends the exact reviewed bytes without the signed-in cookie jar.
  return new Promise((resolve, reject) => {
    const request = https.request(target, {
      method: submission.method, headers, family: 4, agent: false, autoSelectFamily: false,
      lookup: (_host, _options, callback) => callback(null, address, 4),
    }, response => {
      const blocks = [];
      let size = 0;
      let exceeded = false;
      response.on('data', chunk => {
        size += chunk.length;
        if (size <= 2 * 1024 * 1024) blocks.push(chunk);
        else exceeded = true;
      });
      response.on('error', reject);
      response.on('end', () => {
        const resultHeaders = Object.fromEntries(Object.entries(response.headers)
          .filter(([, value]) => typeof value === 'string'));
        const body = exceeded ? Buffer.alloc(0) : Buffer.concat(blocks);
        resolve({
          status: () => response.statusCode, headers: () => resultHeaders,
          body: async () => body, dispose: async () => {},
        });
      });
    });
    const timer = setTimeout(() => request.destroy(new Error('Upload deadline exceeded')), timeout);
    request.on('close', () => clearTimeout(timer));
    request.on('error', reject);
    request.end(submission.body);
  });
}

module.exports = { publicHttps, resolvePublicIpv4, handoffAddress, serviceAddress, uploadField, uploadHeader, secretField,
  sendServiceUpload, SiteScopeError };
