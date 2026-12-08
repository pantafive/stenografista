const api = globalThis.browser || globalThis.chrome;
const HOST = 'com.stenografista.speakers';
const STALE_MS = 7000;
const LINK_ALARM = 'steno-link';
const ICONS = {
  idle: { 16: 'icons/idle-16.png', 32: 'icons/idle-32.png' },
  live: { 16: 'icons/live-16.png', 32: 'icons/live-32.png' },
};

const statusByTab = new Map();
const framesByTab = new Map();
const renderTimers = new Map();
let app = { ok: null, at: 0, error: null, recording: false };
let port = null;

function setApp(next) {
  app = { ...app, ...next, at: Date.now() };
  for (const tabId of statusByTab.keys()) render(tabId);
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
    if (m && m.type === 'app') setApp({ ok: !!m.connected, error: m.connected ? null : m.reason || null, recording: !!m.recording });
  });
  port.onDisconnect.addListener((p) => {
    const err = (p && p.error) || api.runtime.lastError;
    port = null;
    setApp({ ok: false, error: err ? err.message : 'bridge closed' });
  });
  send({ type: 'hello', protocol: 1, browser: /Firefox\//.test(navigator.userAgent) ? 'firefox' : 'chrome', extensionVersion: api.runtime.getManifest().version });
  return port;
}

function send(message) {
  if (!connect()) return;
  try {
    port.postMessage(message);
  } catch (e) {
    port = null;
    setApp({ ok: false, error: e.message });
  }
}

function render(tabId) {
  const t = statusByTab.get(tabId);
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
  if (t && t.status.late) return 'Stenografista: this tab opened before the extension loaded — reload it before the next call';
  if (!live) return 'Stenografista: no call with remote audio in this tab';
  const names = t.status.speakers.map((s) => s.label).join(', ');
  const saving = app.ok ? (app.recording ? 'Stenografista is recording' : 'connected to Stenografista') : 'Stenografista not reachable';
  return `Stenografista: ${names || 'nobody has spoken yet'} — ${saving}`;
}

api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg) return;
  if (msg.kind === 'popup' && !sender.tab) {
    const t = statusByTab.get(msg.tabId);
    sendResponse({ tab: t ? { ...t, stale: Date.now() - t.at >= STALE_MS } : null, app });
    return;
  }
  const tabId = sender.tab && sender.tab.id;
  if (tabId == null || msg.kind !== 'status') return;
  const now = Date.now();
  const frames = framesByTab.get(tabId) || new Map();
  frames.set(sender.frameId || 0, { status: msg.payload, at: now });
  for (const [frameId, f] of frames) if (now - f.at >= STALE_MS) frames.delete(frameId);
  framesByTab.set(tabId, frames);
  const rank = (f) => f.status.remoteTracks * 2 + (f.status.inCall ? 1 : 0);
  statusByTab.set(tabId, [...frames.values()].reduce((a, b) => (rank(b) > rank(a) ? b : a)));
  const timeline = msg.payload.timeline;
  if (msg.payload.remoteTracks > 0 || timeline.segments.length || timeline.self.segments.length) {
    send({ type: 'status', protocol: 1, tabId, frameId: sender.frameId || 0, sentAt: now, payload: msg.payload });
  }
  render(tabId);
  clearTimeout(renderTimers.get(tabId));
  renderTimers.set(tabId, setTimeout(() => render(tabId), STALE_MS + 100));
});

api.tabs.onRemoved.addListener((tabId) => {
  statusByTab.delete(tabId);
  framesByTab.delete(tabId);
  clearTimeout(renderTimers.get(tabId));
  renderTimers.delete(tabId);
});

api.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === LINK_ALARM) send({ type: 'ping' });
});
api.alarms.get(LINK_ALARM).then((alarm) => alarm || api.alarms.create(LINK_ALARM, { periodInMinutes: 0.5 }));
connect();
