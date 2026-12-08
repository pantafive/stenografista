import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { BROWSERS, chromeID, manifest, root } from '../build.mjs';

test('each browser gets only its own background and settings', () => {
  const firefox = manifest('firefox');
  const chrome = manifest('chrome');
  assert.deepEqual(firefox.background, { scripts: ['background.js'] });
  assert.equal(firefox.browser_specific_settings.gecko.id, 'speakers@stenografista.com');
  assert.equal(firefox.key, undefined);
  assert.deepEqual(chrome.background, { service_worker: 'background.js' });
  assert.equal(chrome.browser_specific_settings, undefined);
});

test('the app allows the Chrome extension ID that the key gives', () => {
  const swift = fs.readFileSync(path.join(root, '../Sources/BrowserBridgeKit/BrowserBridge.swift'), 'utf8');
  const ids = JSON.parse(swift.match(/chromeExtensionIDs = (\[[^\]]*\])/)[1]);
  assert.ok(ids.includes(chromeID(manifest('chrome').key)), `${chromeID(manifest('chrome').key)} not in ${ids}`);
});

test('every file the manifests name is in src', () => {
  for (const browser of BROWSERS) {
    const m = manifest(browser);
    const files = [
      ...Object.values(m.icons),
      ...Object.values(m.action.default_icon),
      m.action.default_popup,
      ...(m.background.scripts || [m.background.service_worker]),
      ...m.content_scripts.flatMap((cs) => cs.js),
    ];
    for (const file of files) assert.ok(fs.existsSync(path.join(root, 'src', file)), `${browser}: ${file}`);
  }
});
