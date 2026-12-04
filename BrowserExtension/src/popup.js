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

  const c = document.getElementById('app');
  c.className = 'app' + (app.ok === false ? ' bad' : '');
  c.textContent =
    app.ok === null ? 'Nothing sent to Stenografista yet.' : app.ok ? (app.recording ? 'Connected to Stenografista · recording.' : 'Connected to Stenografista.') : `Stenografista not reachable: ${app.error}`;
}

refresh();
setInterval(refresh, 1000);
