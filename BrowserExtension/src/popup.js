const api = globalThis.browser || globalThis.chrome;

async function refresh() {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const { tab: t, app } = await api.runtime.sendMessage({ kind: 'popup', tabId: tab && tab.id });
  const live = t && !t.stale && t.status.inCall && t.status.remoteTracks > 0;
  document.getElementById('icon').src = live ? 'icons/live-32.png' : 'icons/idle-32.png';
  const state = document.getElementById('state');
  if (!t || t.stale) state.textContent = 'No call in this tab.';
  else if (!t.status.inCall) state.textContent = 'Call ended.';
  else if (!t.status.remoteTracks) state.textContent = 'In the call, nobody else is heard yet.';
  else state.textContent = 'In the call.';
  if (t && !t.stale && t.status.late) state.textContent += ' · this tab opened before the extension loaded, reload it before the next call';

  const list = document.getElementById('speakers');
  list.replaceChildren(
    ...(t && !t.stale ? t.status.speakers : []).map((s) => {
      const li = document.createElement('li');
      if (s.speaking) li.className = 'speaking';
      const dot = document.createElement('span');
      dot.className = 'dot';
      const name = document.createElement('span');
      name.textContent = s.named ? s.label : `${s.label} (no name from the call)`;
      if (!s.named) name.className = 'unnamed';
      li.append(dot, name);
      return li;
    }),
  );

  const link = document.getElementById('app');
  link.className = 'app' + (app.ok === false ? ' bad' : '');
  link.textContent = appText(app);
}

function appText(app) {
  if (app.ok === null) return 'Nothing sent to Stenografista yet.';
  if (!app.ok) return app.error ? `Stenografista not reachable: ${app.error}.` : 'Stenografista not reachable.';
  return app.recording ? 'Connected to Stenografista · recording.' : 'Connected to Stenografista.';
}

refresh();
setInterval(refresh, 1000);
