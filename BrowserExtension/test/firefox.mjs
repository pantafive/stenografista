import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const APP_LOG = path.join(os.homedir(), 'Library/Logs/Stenografista/stenografista.log');
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const tmp = fs.mkdtempSync(path.join(process.env.TMPDIR || os.tmpdir(), 'steno-ext-'));
const extDir = path.join(tmp, 'extension');
fs.cpSync(path.join(root, 'src'), extDir, { recursive: true });
const manifestPath = path.join(extDir, 'manifest.json');
const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
for (const cs of manifest.content_scripts) cs.matches.push('http://127.0.0.1/*');
fs.writeFileSync(manifestPath, JSON.stringify(manifest));

async function waitFor(check, ms, every = 500) {
  for (let t = 0; t < ms; t += every) {
    const v = await check();
    if (v) return v;
    await new Promise((r) => setTimeout(r, every));
  }
  return null;
}

const HOST_MANIFEST = path.join(os.homedir(), 'Library/Application Support/Mozilla/NativeMessagingHosts/com.stenografista.speakers.json');
if (!fs.existsSync(HOST_MANIFEST)) {
  console.error('FAIL Stenografista has not registered its browser bridge; install and start the app first');
  process.exit(1);
}
const logStart = fs.existsSync(APP_LOG) ? fs.statSync(APP_LOG).size : 0;
function appLog() {
  if (!fs.existsSync(APP_LOG)) return '';
  const fd = fs.openSync(APP_LOG, 'r');
  const size = fs.fstatSync(fd).size;
  const buf = Buffer.alloc(Math.max(0, size - logStart));
  fs.readSync(fd, buf, 0, buf.length, logStart);
  fs.closeSync(fd);
  return buf.toString('utf8');
}

const firefox = process.env.FIREFOX || '/Applications/Firefox.app/Contents/MacOS/firefox';
const types = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json' };
const server = http.createServer((req, res) => {
  const file = path.join(root, path.normalize(new URL(req.url, 'http://x').pathname));
  if (!file.startsWith(root + path.sep)) return res.writeHead(403).end();
  fs.readFile(file, (err, data) => {
    if (err) return res.writeHead(404).end();
    res.writeHead(200, { 'content-type': types[path.extname(file)] || 'application/octet-stream' }).end(data);
  });
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${server.address().port}`;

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
const wsUrl = await new Promise((resolve, reject) => {
  let buf = '';
  const timer = setTimeout(() => reject(new Error(`no BiDi endpoint:\n${buf}`)), 30000);
  ff.stderr.on('data', (d) => {
    buf += d;
    const m = buf.match(/ws:\/\/[\d.:]+/);
    if (m) {
      clearTimeout(timer);
      resolve(m[0]);
    }
  });
  ff.on('exit', (code) => reject(new Error(`firefox exited ${code}:\n${buf}`)));
});

const ws = new WebSocket(`${wsUrl}/session`);
await new Promise((r, j) => {
  ws.onopen = r;
  ws.onerror = j;
});
let seq = 0;
const pending = new Map();
ws.onmessage = (e) => {
  const msg = JSON.parse(e.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    msg.type === 'error' ? reject(new Error(`${msg.error}: ${msg.message}`)) : resolve(msg.result);
  } else if (msg.method === 'log.entryAdded' && /\[Steno/.test(msg.params.text || '')) {
    console.log('  page:', msg.params.text);
  }
};
const send = (method, params = {}) =>
  new Promise((resolve, reject) => {
    const id = ++seq;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
const evaluate = async (expression, context) =>
  (await send('script.evaluate', { expression, target: { context }, awaitPromise: false })).result.value;

let ok = true;
try {
  await send('session.new', { capabilities: {} });
  await send('session.subscribe', { events: ['log.entryAdded'] });
  await send('webExtension.install', { extensionData: { type: 'path', path: extDir } });
  const { contexts } = await send('browsingContext.getTree');
  const context = contexts[0].context;
  for (const query of ['auto', 'auto&analyser', 'auto&meet']) {
    console.log(`loopback ?${query}`);
    await send('browsingContext.navigate', { context, url: `${base}/test/loopback.html?${query}`, wait: 'complete' });
    const result = await waitFor(async () => JSON.parse(await evaluate('JSON.stringify(window.__stenoResult || null)', context)), 30000);
    if (!result) console.log('  page text:', (await evaluate("document.getElementById('out').textContent", context)).slice(0, 1500));
    const pass = result && result.verdict === 'PASS' && result.hookSource === 'extension';
    ok &&= !!pass;
    console.log(pass ? 'PASS' : 'FAIL', JSON.stringify(result));
  }

  const connected = await waitFor(() => /Browser bridge connected \(firefox/.test(appLog()), 10000);
  console.log(connected ? 'PASS' : 'FAIL', 'the app saw the extension connect through native messaging');
  ok &&= !!connected;
  const contact = await waitFor(() => /Call timeline contact from firefox, service web/.test(appLog()), 10000);
  console.log(contact ? 'PASS' : 'FAIL', 'the app received the call timeline');
  ok &&= !!contact;
  if (process.env.STENO_IDLE_SECONDS) {
    await send('browsingContext.navigate', { context, url: 'about:blank', wait: 'complete' });
    const before = (appLog().match(/Browser bridge disconnected/g) || []).length;
    await new Promise((r) => setTimeout(r, Number(process.env.STENO_IDLE_SECONDS) * 1000));
    const drops = (appLog().match(/Browser bridge disconnected/g) || []).length - before;
    const linked = /Browser bridge connected/.test(appLog().split('Browser bridge disconnected').pop());
    console.log(linked ? 'PASS' : 'FAIL', `idle ${process.env.STENO_IDLE_SECONDS} s without a call: ${drops} disconnects, linked at the end: ${linked}`);
    ok &&= linked;
  }
} catch (e) {
  ok = false;
  console.error('ERROR', e.message);
} finally {
  ws.close();
  ff.kill();
  server.close();
  fs.rmSync(profile, { recursive: true, force: true });
  fs.rmSync(tmp, { recursive: true, force: true });
}
process.exit(ok ? 0 : 1);
