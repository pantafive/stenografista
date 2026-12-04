(function () {
  'use strict';
  const api = globalThis.browser || globalThis.chrome;
  window.addEventListener('message', (e) => {
    if (e.source !== window || !e.data || typeof e.data.__steno !== 'string') return;
    try {
      api.runtime.sendMessage({ kind: e.data.__steno, payload: e.data.payload }).catch(() => {});
    } catch {
      return;
    }
  });
})();
