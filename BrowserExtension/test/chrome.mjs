import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { chromeID } from '../build.mjs';
import { copyExtension, endpoint, openSocket, rpc, runChecks, serve, tmp } from './common.mjs';

const HOST = '/Applications/Stenografista.app/Contents/MacOS/stenografista-browser-host';
const chrome = process.env.CHROME;
if (!chrome || !fs.existsSync(HOST)) {
  console.error('FAIL set CHROME to a Chrome for Testing binary; install and start the app first');
  process.exit(1);
}
const extDir = copyExtension('chrome');
const id = chromeID(JSON.parse(fs.readFileSync(path.join(extDir, 'manifest.json'), 'utf8')).key);
const { server, base } = await serve();
const profile = fs.mkdtempSync(path.join(process.env.TMPDIR || os.tmpdir(), 'steno-chrome-'));
const hosts = path.join(profile, 'NativeMessagingHosts');
fs.mkdirSync(hosts);
fs.writeFileSync(path.join(hosts, 'com.stenografista.speakers.json'), JSON.stringify({
  name: 'com.stenografista.speakers', description: 'Stenografista', path: HOST, type: 'stdio',
  allowed_origins: [`chrome-extension://${id}/`],
}));

const browser = spawn(chrome, [
  '--headless=new', `--user-data-dir=${profile}`, '--remote-debugging-port=0', `--load-extension=${extDir}`,
  `--disable-extensions-except=${extDir}`, '--no-first-run', '--no-default-browser-check',
  '--autoplay-policy=no-user-gesture-required', '--use-fake-ui-for-media-stream', '--use-mock-keychain',
  '--password-store=basic', 'about:blank',
]);
const exited = new Promise((r) => browser.once('exit', r));
let ws;
let ok = false;
try {
  ws = await openSocket(await endpoint(browser, /ws:\/\/\S+/, 'DevTools'));
  const send = rpc(ws, (msg) => {
    if (msg.method === 'Runtime.consoleAPICalled') {
      const text = msg.params.args.map((a) => a.value ?? a.description ?? '').join(' ');
      if (/\[Steno/.test(text)) console.log('  page:', text);
    }
  });
  const { targetInfos } = await send('Target.getTargets');
  const page = targetInfos.find((t) => t.type === 'page');
  const { sessionId } = await send('Target.attachToTarget', { targetId: page.targetId, flatten: true });
  const inPage = (method, params) => send(method, params, { sessionId });
  await inPage('Runtime.enable');
  await inPage('Page.enable');
  ok = await runChecks('chrome', {
    navigate: async (url) => {
      await inPage('Page.navigate', { url });
      await new Promise((r) => setTimeout(r, 1000));
    },
    evaluate: async (expression) => (await inPage('Runtime.evaluate', { expression, returnByValue: true })).result.value,
  }, base, ['auto&meet&encoded']);
} catch (e) {
  console.error('ERROR', e.message);
} finally {
  ws?.close();
  browser.kill();
  const stuck = setTimeout(() => browser.kill('SIGKILL'), 10000);
  await exited;
  clearTimeout(stuck);
  server.close();
  fs.rmSync(profile, { recursive: true, force: true });
  fs.rmSync(tmp, { recursive: true, force: true });
}
process.exit(ok ? 0 : 1);
