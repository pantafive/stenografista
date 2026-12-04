(function () {
  'use strict';
  const steno = window.__steno;
  if (!steno || steno._reporting) return;
  steno._reporting = true;

  const STATUS_MS = 2000;
  const post = (kind, payload) => window.postMessage({ __steno: kind, payload }, location.origin);
  const SERVICE = /(^|\.)meet\.google\.com$/.test(location.host) ? 'meet' : /jit\.si$|8x8\.vc$/.test(location.host) ? 'jitsi' : 'web';

  function participants(timeline) {
    const meet = steno.meet;
    if (!meet) return [];
    const keysByDevice = new Map();
    for (const s of timeline.speakers) {
      const m = /^csrc:(\d+)$/.exec(s.key);
      const who = m ? meet.lookup(Number(m[1])) : null;
      if (who) keysByDevice.set(who.deviceId, [...(keysByDevice.get(who.deviceId) || []), s.key]);
    }
    return meet.snapshot().users.map((u) => ({
      id: u.deviceId,
      name: u.name || u.displayName || null,
      displayName: u.displayName || null,
      self: !!u.self,
      accountKey: u.accountKey || null,
      firstSeenAt: u.firstSeenAt || null,
      keys: keysByDevice.get(u.deviceId) || [],
    }));
  }

  function status() {
    const live = steno.rows().filter((r) => r.live === 'live');
    const inCall = steno._peerConnections().length > 0;
    const timeline = steno.export();
    const speaking = new Set(timeline.open.map((o) => o.key));
    const speakers = timeline.speakers.map((s) => ({ key: s.key, label: s.label, named: !!s.name, speaking: speaking.has(s.key) }));
    const me = timeline.self;
    if (me && (me.segments.length || me.speaking)) speakers.unshift({ key: 'self', label: `${me.name || 'You'} (this browser)`, named: true, speaking: me.speaking });
    return {
      protocol: 1,
      service: SERVICE,
      host: location.host,
      path: location.pathname,
      late: !!steno._late,
      inCall,
      remoteTracks: live.length,
      speakers,
      participants: participants(timeline),
      timeline,
    };
  }

  setInterval(() => {
    try {
      post('status', status());
    } catch (e) {
      console.debug('[Steno report]', e);
    }
  }, STATUS_MS);
})();
