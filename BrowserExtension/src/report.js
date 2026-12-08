(function () {
  'use strict';
  const steno = window.__steno;
  if (!steno || steno.reporting) return;
  steno.reporting = true;

  const STATUS_MS = 2000;
  const post = (kind, payload) => window.postMessage({ __steno: kind, payload }, location.origin);
  const SERVICE = /(^|\.)meet\.google\.com$/.test(location.host) ? 'meet' : /jit\.si$|8x8\.vc$/.test(location.host) ? 'jitsi' : 'web';

  function status() {
    const timeline = steno.export();
    const speaking = new Set(timeline.open.map((o) => o.key));
    const speakers = timeline.speakers.map((s) => ({ key: s.key, label: s.label, named: !!s.name, speaking: speaking.has(s.key) }));
    const me = timeline.self;
    if (me && (me.segments.length || me.speaking)) speakers.unshift({ key: 'self', label: `${me.name || 'You'} (this browser)`, named: true, speaking: me.speaking });
    return {
      protocol: 1,
      service: SERVICE,
      host: location.host,
      late: steno.late,
      inCall: steno.inCall(),
      remoteTracks: steno.remoteTracks(),
      speakers,
      timeline,
    };
  }

  setInterval(() => {
    try {
      post('status', status());
    } catch {
      return;
    }
  }, STATUS_MS);
})();
