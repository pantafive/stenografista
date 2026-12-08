import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { copyExtension, endpoint, openSocket, rpc, runChecks, serve, tmp } from './common.mjs';

const HOST_MANIFEST = path.join(os.homedir(), 'Library/Application Support/Mozilla/NativeMessagingHosts/com.stenografista.speakers.json');
if (!fs.existsSync(HOST_MANIFEST)) {
  console.error('FAIL Stenografista has not registered its browser bridge; install and start the app first');
  process.exit(1);
}
const extDir = copyExtension('firefox');
const { server, base } = await serve();
const firefox = process.env.FIREFOX || '/Applications/Firefox.app/Contents/MacOS/firefox';
const profile = fs.mkdtempSync(path.join(process.env.TMPDIR || os.tmpdir(), 'steno-ff-'));
fs.writeFileSync(path.join(profile, 'user.js'), [
  'user_pref("media.autoplay.default", 0);',
  'user_pref("media.autoplay.block-webaudio", false);',
  'user_pref("media.peerconnection.ice.obfuscate_host_addresses", false);',
  'user_pref("media.peerconnection.ice.loopback", true);',
  'user_pref("datareporting.policy.dataSubmissionEnabled", false);',
  'user_pref("toolkit.telemetry.reportingpolicy.firstRun", false);',
].join('\n'));

const ff = spawn(firefox, ['--headless', '--no-remote', '--profile', profile, '--remote-debugging-port=0', 'about:blank']);
const exited = new Promise((r) => ff.once('exit', r));
let ws;
let ok = false;
try {
  ws = await openSocket(`${await endpoint(ff, /ws:\/\/[\d.:]+/, 'BiDi')}/session`);
  const send = rpc(ws, (msg) => {
    if (msg.method === 'log.entryAdded' && /\[Steno/.test(msg.params.text || '')) console.log('  page:', msg.params.text);
  });
  await send('session.new', { capabilities: {} });
  await send('session.subscribe', { events: ['log.entryAdded'] });
  await send('webExtension.install', { extensionData: { type: 'path', path: extDir } });
  const { contexts } = await send('browsingContext.getTree');
  const context = contexts[0].context;
  ok = await runChecks('firefox', {
    navigate: (url) => send('browsingContext.navigate', { context, url, wait: 'complete' }),
    evaluate: async (expression) => (await send('script.evaluate', { expression, target: { context }, awaitPromise: false })).result.value,
  }, base);
} catch (e) {
  console.error('ERROR', e.message);
} finally {
  ws?.close();
  ff.kill();
  await exited;
  server.close();
  fs.rmSync(profile, { recursive: true, force: true });
  fs.rmSync(tmp, { recursive: true, force: true });
}
process.exit(ok ? 0 : 1);
