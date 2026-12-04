const api = globalThis.browser || globalThis.chrome;
const HOST = 'com.stenografista.speakers';
const STALE_MS = 7000;
const ICONS = {
  idle: { 16: 'icons/idle-16.png', 32: 'icons/idle-32.png' },
  live: { 16: 'icons/live-16.png', 32: 'icons/live-32.png' },
};

const tabs = new Map();
const framesByTab = new Map();
let app = { ok: null, at: 0, error: null, recording: false };
let port = null;

function setApp(next) {
  app = { ...app, ...next, at: Date.now() };
  for (const tabId of tabs.keys()) render(tabId);
}

function connect() {
  if (port) return port;
  try {
    port = api.runtime.connectNative(HOST);
  } catch (e) {
    setApp({ ok: false, error: String(e && e.message ? e.message : e) });
    return null;
  }
  port.onMessage.addListener((m) => {
    if (m && m.type === 'app') setApp({ ok: !!m.connected, error: m.connected ? null : `Stenografista ${m.reason || 'not reachable'}`, recording: !!m.recording });
  });
  port.onDisconnect.addListener((p) => {
    const err = (p && p.error) || api.runtime.lastError;
    port = null;
    setApp({ ok: false, error: err ? err.message : 'Stenografista bridge closed' });
  });
  port.postMessage({ type: 'hello', protocol: 1, browser: /Firefox\//.test(navigator.userAgent) ? 'firefox' : 'chrome', extensionVersion: api.runtime.getManifest().version });
  return port;
}

function deliver(tabId, frameId, payload) {
  const p = connect();
  if (p) p.postMessage({ type: 'status', protocol: 1, tabId, frameId, sentAt: Date.now(), payload });
}

function render(tabId) {
  const t = tabs.get(tabId);
  const live = t && Date.now() - t.at < STALE_MS && t.status.inCall && t.status.remoteTracks > 0;
  api.action.setIcon({ tabId, path: live ? ICONS.live : ICONS.idle }).catch(() => {});
  let text = '';
  let color = '#FF4F8B';
  if (live) {
    const unnamed = t.status.speakers.filter((s) => !s.named).length;
    if (app.ok === false) [text, color] = ['!', '#D93025'];
    else if (unnamed) [text, color] = ['?', '#E8A33D'];
    else text = String(t.status.speakers.length || '');
  }
  api.action.setBadgeText({ tabId, text }).catch(() => {});
  if (text) api.action.setBadgeBackgroundColor({ tabId, color }).catch(() => {});
  api.action.setTitle({ tabId, title: title(t, live) }).catch(() => {});
}

function title(t, live) {
  if (t && t.status.late) return 'Stenografista Speakers: this tab opened before the extension loaded — reload it before the next call';
  if (!live) return 'Stenografista Speakers: no call with remote audio in this tab';
  const names = t.status.speakers.map((s) => s.label).join(', ');
  const saving = app.ok ? (app.recording ? 'Stenografista is recording' : 'connected to Stenografista') : 'Stenografista not reachable';
  return `Stenografista Speakers: ${names || 'nobody has spoken yet'} — ${saving}`;
}

api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (msg && msg.kind === 'popup') {
    const t = tabs.get(msg.tabId);
    sendResponse({ tab: t ? { ...t, stale: Date.now() - t.at >= STALE_MS } : null, app });
    return false;
  }
  const tabId = sender.tab && sender.tab.id;
  if (tabId == null || !msg || msg.kind !== 'status') return;
  const frames = (framesByTab.get(tabId) || new Map()).set(sender.frameId || 0, { status: msg.payload, at: Date.now() });
  framesByTab.set(tabId, frames);
  const fresh = [...frames.values()].filter((f) => Date.now() - f.at < STALE_MS);
  const rank = (f) => f.status.remoteTracks * 2 + (f.status.inCall ? 1 : 0);
  tabs.set(tabId, fresh.reduce((a, b) => (rank(b) > rank(a) ? b : a)));
  const t = msg.payload.timeline;
  if (msg.payload.remoteTracks > 0 || t.segments.length || t.self.segments.length) deliver(tabId, sender.frameId || 0, msg.payload);
  render(tabId);
  setTimeout(() => render(tabId), STALE_MS + 100);
});

api.tabs.onRemoved.addListener((tabId) => {
  tabs.delete(tabId);
  framesByTab.delete(tabId);
});

api.alarms.create('steno-link', { periodInMinutes: 0.5 });
api.alarms.onAlarm.addListener((a) => {
  if (a.name !== 'steno-link') return;
  const p = connect();
  if (p) p.postMessage({ type: 'ping' });
});
connect();
