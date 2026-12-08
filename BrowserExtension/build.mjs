import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const root = path.dirname(fileURLToPath(import.meta.url));
export const BROWSERS = ['firefox', 'chrome'];

const read = (name) => JSON.parse(fs.readFileSync(path.join(root, 'manifests', `${name}.json`), 'utf8'));

export function manifest(browser) {
  return { ...read('base'), ...read(browser) };
}

export function chromeID(key) {
  const der = Buffer.from(key, 'base64');
  const hex = crypto.createHash('sha256').update(der).digest('hex').slice(0, 32);
  return [...hex].map((c) => String.fromCharCode(97 + parseInt(c, 16))).join('');
}

export function build(browser, dir, edit = () => {}) {
  fs.rmSync(dir, { recursive: true, force: true });
  fs.cpSync(path.join(root, 'src'), dir, { recursive: true, filter: (file) => !path.basename(file).startsWith('.') });
  const m = manifest(browser);
  edit(m);
  fs.writeFileSync(path.join(dir, 'manifest.json'), `${JSON.stringify(m, null, 2)}\n`);
  return m;
}

function pack(dir, zip) {
  fs.rmSync(zip, { force: true });
  execFileSync('zip', ['-q', '-r', '-X', zip, '.'], { cwd: dir });
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const dist = path.join(root, 'dist');
  const { version } = read('base');
  for (const browser of BROWSERS) {
    const dir = path.join(dist, browser);
    build(browser, dir);
    const store = path.join(dist, `store-${browser}`);
    build(browser, store, (m) => delete m.key);
    pack(store, path.join(dist, `stenografista-${version}-${browser}.zip`));
    fs.rmSync(store, { recursive: true, force: true });
    console.log(`${browser}: ${path.relative(process.cwd(), dir)} (load unpacked), stenografista-${version}-${browser}.zip (store)`);
  }
}
