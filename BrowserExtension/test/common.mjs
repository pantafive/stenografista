import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { build, root } from '../build.mjs';

const APP_LOG = path.join(os.homedir(), 'Library/Logs/Stenografista/stenografista.log');
function recordingsDir() {
  try {
    const dir = execFileSync('defaults', ['read', 'com.pantafive.stenografista', 'outputDirectory'], { encoding: 'utf8' }).trim();
    if (dir) return dir.replace(/^~(?=\/|$)/, os.homedir());
  } catch {}
  return path.join(os.homedir(), 'Library/Application Support/Stenografista/Recordings');
}
const RECORDINGS = recordingsDir();
const recording = fs.existsSync(RECORDINGS) && fs.readdirSync(RECORDINGS)
  .some((f) => f.endsWith('_mic.wav') && Date.now() - fs.statSync(path.join(RECORDINGS, f)).mtimeMs < 15000);
if (recording) {
  console.error('FAIL Stenografista is recording; the test call would land in that recording. Run it after the recording stops.');
  process.exit(1);
}
export const tmp = fs.mkdtempSync(path.join(process.env.TMPDIR || os.tmpdir(), 'steno-ext-'));

export function copyExtension(browser, edit = () => {}) {
  const dir = path.join(tmp, 'extension');
  build(browser, dir, (manifest) => {
    for (const cs of manifest.content_scripts) {
      if (cs.matches.includes('https://meet.google.com/*')) cs.matches.push('http://127.0.0.1/*');
    }
    edit(manifest);
  });
  return dir;
}

export async function waitFor(check, ms, every = 500) {
  for (let t = 0; t < ms; t += every) {
    const v = await check();
    if (v) return v;
    await new Promise((r) => setTimeout(r, every));
  }
  return null;
}

const logStart = fs.existsSync(APP_LOG) ? fs.statSync(APP_LOG).size : 0;
export function appLog() {
  if (!fs.existsSync(APP_LOG)) return '';
  const fd = fs.openSync(APP_LOG, 'r');
  const size = fs.fstatSync(fd).size;
  const buf = Buffer.alloc(Math.max(0, size - logStart));
  fs.readSync(fd, buf, 0, buf.length, logStart);
  fs.closeSync(fd);
  return buf.toString('utf8');
}

export async function serve() {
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
  return { server, base: `http://127.0.0.1:${server.address().port}` };
}

export function rpc(ws, onEvent) {
  let seq = 0;
  const pending = new Map();
  ws.onmessage = (e) => {
    const msg = JSON.parse(e.data);
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.type === 'error' || msg.error) reject(new Error(JSON.stringify(msg.error || msg.message)));
      else resolve(msg.result);
    } else onEvent(msg);
  };
  return (method, params = {}, extra = {}) =>
    new Promise((resolve, reject) => {
      const id = ++seq;
      pending.set(id, { resolve, reject });
      ws.send(JSON.stringify({ id, method, params, ...extra }));
    });
}

export async function openSocket(url) {
  const ws = new WebSocket(url);
  await new Promise((r, j) => {
    ws.onopen = r;
    ws.onerror = j;
  });
  return ws;
}

export function endpoint(child, pattern, name) {
  return new Promise((resolve, reject) => {
    let buf = '';
    const timer = setTimeout(() => reject(new Error(`no ${name} endpoint:\n${buf}`)), 30000);
    child.stderr.on('data', (d) => {
      buf += d;
      const m = buf.match(pattern);
      if (m) {
        clearTimeout(timer);
        resolve(m[0]);
      }
    });
    child.on('exit', (code) => reject(new Error(`${name} exited ${code}:\n${buf}`)));
  });
}

export async function runChecks(browser, { navigate, evaluate }, base, extraQueries = []) {
  let ok = true;
  for (const query of ['auto', 'auto&analyser', 'auto&meet', ...extraQueries]) {
    console.log(`loopback ?${query}`);
    await navigate(`${base}/test/loopback.html?${query}`);
    const result = await waitFor(async () => JSON.parse((await evaluate('JSON.stringify(window.__stenoResult || null)')) || 'null'), 30000);
    if (!result) console.log('  page text:', String(await evaluate("document.getElementById('out').textContent")).slice(0, 1500));
    const pass = result && result.verdict === 'PASS' && result.hookSource === 'extension';
    ok &&= !!pass;
    console.log(pass ? 'PASS' : 'FAIL', JSON.stringify(result));
  }
  const connected = await waitFor(() => new RegExp(`Browser bridge connected \\(${browser}`).test(appLog()), 10000);
  console.log(connected ? 'PASS' : 'FAIL', 'the app saw the extension connect through native messaging');
  ok &&= !!connected;
  const contact = await waitFor(() => new RegExp(`Call timeline contact from ${browser}, service web`).test(appLog()), 10000);
  console.log(contact ? 'PASS' : 'FAIL', 'the app received the call timeline');
  ok &&= !!contact;
  if (process.env.STENO_IDLE_SECONDS) {
    await navigate('about:blank');
    const before = (appLog().match(/Browser bridge disconnected/g) || []).length;
    await new Promise((r) => setTimeout(r, Number(process.env.STENO_IDLE_SECONDS) * 1000));
    const drops = (appLog().match(/Browser bridge disconnected/g) || []).length - before;
    const linked = /Browser bridge connected/.test(appLog().split('Browser bridge disconnected').pop());
    console.log(linked ? 'PASS' : 'FAIL', `idle ${process.env.STENO_IDLE_SECONDS} s without a call: ${drops} disconnects, linked at the end: ${linked}`);
    ok &&= linked;
  }
  return ok;
}
