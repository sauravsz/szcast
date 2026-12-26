'use strict';

(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  const toggle = document.getElementById('automatic');
  const result = document.getElementById('result');
  const origins = ['https://*/*'];
  const id = 'szcast-site-check';
  const filter = { ids: [id] };

  async function refresh() {
    const [allowed, scripts] = await Promise.all([
      api.permissions.contains({ origins }),
      api.scripting.getRegisteredContentScripts(filter)
    ]);
    if (allowed && scripts.length !== 1) {
      await api.runtime.sendMessage({ type: 'szcast-sync-site-check' });
    }
    const updated = allowed && scripts.length !== 1
      ? await api.scripting.getRegisteredContentScripts(filter)
      : scripts;
    toggle.checked = allowed && updated.length === 1;
    toggle.disabled = false;
  }

  toggle.onchange = async () => {
    toggle.disabled = true;
    try {
      if (toggle.checked) {
        // Firefox/Zen closes the popup when showing this prompt; automatic.js registers on permissions.onAdded.
        if (!await api.permissions.request({ origins })) {
          result.textContent = 'Access declined. Manual search still works.';
          return;
        }
        const reply = await api.runtime.sendMessage({ type: 'szcast-sync-site-check' });
        if (!reply?.enabled) {
          result.textContent = 'Check site permissions in the extension manager.';
          return;
        }
        result.textContent = 'Enabled. Reload already open pages.';
      } else {
        const reply = await api.runtime.sendMessage({ type: 'szcast-disable-site-check' });
        if (reply?.error) {
          result.textContent = 'Check site permissions in the extension manager.';
          return;
        }
        result.textContent = 'Automatic checks are off. Reload existing tabs to unload the checker.';
      }
    } catch {
      result.textContent = 'Check site permissions in the extension manager.';
    } finally {
      await refresh().catch(() => { toggle.disabled = true; });
    }
  };
  refresh().catch(() => { result.textContent = 'Automatic checks are unavailable in this browser.'; });
})();
