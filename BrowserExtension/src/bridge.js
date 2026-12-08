(function () {
  'use strict';
  const api = globalThis.browser || globalThis.chrome;
  window.addEventListener('message', (e) => {
    if (e.source !== window || !e.data || e.data.__steno !== 'status') return;
    try {
      api.runtime.sendMessage({ kind: 'status', payload: e.data.payload }).catch(() => {});
    } catch {
      return;
    }
  });
})();
