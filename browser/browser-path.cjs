'use strict';

const { existsSync } = require('node:fs');
const path = require('node:path');

function browserPath(preference) {
  const chrome = 'Google/Chrome/Application/chrome.exe';
  const edge = 'Microsoft/Edge/Application/msedge.exe';
  for (const executable of preference === 'chrome' ? [chrome, edge] : [edge, chrome]) {
    for (const root of [process.env.ProgramFiles, process.env['ProgramFiles(x86)'], process.env.LOCALAPPDATA]) {
      if (!root) continue;
      const candidate = path.join(root, executable);
      if (existsSync(candidate)) return candidate;
    }
  }
  throw new Error('Install Microsoft Edge or Google Chrome to use browser sessions.');
}

module.exports = { browserPath };
