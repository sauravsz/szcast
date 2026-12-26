'use strict';

if (typeof importScripts === 'function' && typeof fillLoginForm !== 'function') {
  importScripts('fill.js');
}

const api = globalThis.browser ?? globalThis.chrome;
const nativeHost = 'com.sauravsz.szcast.browser';
const origins = ['https://*/*'];
const scriptId = 'szcast-site-check';
const scriptFilter = { ids: [scriptId] };
const validVaults = new Set(['keesz', 'bitwarden']);
const checks = new Set();
let syncQueue = Promise.resolve();

function filterVaults(list) {
  if (!Array.isArray(list)) return [];
  const seen = new Set();
  const result = [];
  for (const item of list) {
    if (typeof item === 'string' && validVaults.has(item) && !seen.has(item)) {
      seen.add(item);
      result.push(item);
    }
  }
  return result;
}

function syncSiteCheck() {
  const run = async () => {
    const allowed = await api.permissions.contains({ origins });
    const existing = await api.scripting.getRegisteredContentScripts(scriptFilter);
    if (allowed) {
      if (existing.length !== 1) {
        if (existing.length) await api.scripting.unregisterContentScripts(scriptFilter);
        await api.scripting.registerContentScripts([{
          id: scriptId, matches: origins, js: ['form.js', 'inline.js', 'watch.js'], allFrames: false,
          persistAcrossSessions: true, runAt: 'document_idle'
        }]);
      }
      return { enabled: true };
    }
    endMatching(() => true);
    if (existing.length) await api.scripting.unregisterContentScripts(scriptFilter);
    return { enabled: false };
  };
  const next = syncQueue.then(run, run);
  syncQueue = next.catch(() => {});
  return next;
}

function disableSiteCheck() {
  endMatching(() => true);
  const run = async () => {
    const existing = await api.scripting.getRegisteredContentScripts(scriptFilter);
    if (existing.length) await api.scripting.unregisterContentScripts(scriptFilter);
    await api.permissions.remove({ origins });
    return { enabled: false };
  };
  const next = syncQueue.then(run, run);
  syncQueue = next.catch(() => {});
  return next;
}

// Trust only the browser-supplied top frame and tab, never a hostname in a page message.
function target(sender) {
  const tab = sender?.tab;
  if (sender?.id !== api.runtime.id || sender.frameId !== 0 || !tab?.active || tab.incognito ||
      !Number.isInteger(tab.id) || !Number.isInteger(tab.windowId) || tab.pendingUrl ||
      !sender.url || sender.url !== tab.url) return null;
  let url;
  try { url = new URL(sender.url); } catch { return null; }
  if (url.protocol !== 'https:' || url.username || url.password || url.port ||
      (sender.origin && sender.origin !== url.origin) || url.hostname.length > 253) return null;
  const labels = url.hostname.split('.');
  if (labels.length < 2 || !/[a-z]/.test(labels.at(-1)) ||
      !labels.every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) return null;
  return { id: tab.id, windowId: tab.windowId, url: sender.url, hostname: url.hostname };
}

async function stillCurrent(site, { requireFocus = true } = {}) {
  const [tab, win, allowed, scripts] = await Promise.all([
    api.tabs.get(site.id), api.windows.get(site.windowId),
    api.permissions.contains({ origins }),
    api.scripting.getRegisteredContentScripts(scriptFilter)
  ]);
  return allowed && scripts.length === 1 && (!requireFocus || win.focused) && tab.active && !tab.incognito &&
    tab.windowId === site.windowId && tab.url === site.url && !tab.pendingUrl;
}

function endMatching(predicate) {
  for (const check of checks) if (predicate(check.site)) check.close();
}
api.tabs.onUpdated.addListener((id, change) => {
  if (change.status === 'loading' || change.url) endMatching(site => site.id === id);
});
api.tabs.onActivated.addListener(({ tabId, windowId }) => {
  endMatching(site => site.windowId === windowId && site.id !== tabId);
});
api.tabs.onRemoved.addListener(id => endMatching(site => site.id === id));
api.permissions.onAdded?.addListener(() => { syncSiteCheck().catch(() => {}); });
api.permissions.onRemoved.addListener(() => {
  endMatching(() => true);
  syncSiteCheck().catch(() => {});
});
api.runtime.onInstalled?.addListener(() => { syncSiteCheck().catch(() => {}); });
api.runtime.onStartup?.addListener(() => { syncSiteCheck().catch(() => {}); });
api.runtime.onMessage?.addListener((message, sender, sendResponse) => {
  if (sender?.id !== api.runtime.id || sender.tab) return;
  if (message?.type === 'szcast-sync-site-check') {
    syncSiteCheck().then(sendResponse, () => sendResponse({ error: true }));
    return true;
  }
  if (message?.type === 'szcast-disable-site-check') {
    disableSiteCheck().then(sendResponse, () => sendResponse({ error: true }));
    return true;
  }
});
syncSiteCheck().catch(() => {});

api.runtime.onConnect.addListener(port => {
  const site = target(port.sender);
  if (port.name !== 'szcast-inline-menu' || !site) return port.disconnect();
  // Replace any older menu session so switching fields or tabs immediately responds.
  endMatching(() => true);
  let phase = 'idle';
  let choiceCount = 0;
  let repromptFlags = [];
  let unlockableVaults = [];
  let canUnlock = false;
  let remainingUnlocks = validVaults.size;
  let selectedRequiresReprompt = false;
  let timeout;
  let nativePort;
  let requestID;
  const check = { site, close };
  checks.add(check);

  function close() {
    if (!checks.delete(check)) return;
    phase = 'closed';
    clearTimeout(timeout);
    const pendingNative = nativePort;
    nativePort = undefined;
    pendingNative?.disconnect();
    port.disconnect();
  }

  function resetTimeout(ms) {
    clearTimeout(timeout);
    timeout = setTimeout(close, ms);
  }

  function postSafe(payload) {
    if (phase === 'closed') return;
    try { port.postMessage(payload); } catch { close(); }
  }

  async function waitForCurrentAfterRedeem(allowFocusRetry) {
    if (phase !== 'filling') return false;
    if (await stillCurrent(site)) return phase === 'filling';
    if (!allowFocusRetry) return false;
    // After a macOS Touch ID reprompt sheet closes, window focus can lag briefly.
    for (let attempt = 0; attempt < 10; attempt++) {
      if (phase !== 'filling' || !await stillCurrent(site, { requireFocus: false })) return false;
      await new Promise(resolve => setTimeout(resolve, 100));
      if (phase !== 'filling') return false;
      if (await stillCurrent(site)) return phase === 'filling';
    }
    return false;
  }

  port.onDisconnect.addListener(close);
  resetTimeout(65000);

  async function openNative() {
    phase = 'opening';
    if (!await stillCurrent(site) || phase !== 'opening') return close();
    requestID = crypto.randomUUID();
    const connection = api.runtime.connectNative(nativeHost);
    nativePort = connection;
    connection.onDisconnect.addListener(() => {
      void api.runtime.lastError;
      if (nativePort === connection && phase !== 'filling') {
        postSafe({ type: 'provider-unavailable', hostname: site.hostname });
        close();
      }
    });
    connection.onMessage.addListener(response => {
      if (nativePort !== connection || response?.version !== '2' || response.requestID !== requestID) {
        return close();
      }
      const status = response.status;
      if ((phase === 'opening' || phase === 'unlocking') && status === 'choices') {
        const count = Number(response.count);
        if (!Number.isInteger(count) || count < 1 || count > 20 || String(count) !== response.count) {
          return close();
        }
        const labels = Array.isArray(response.labels) && response.labels.length === count &&
          response.labels.every(item => typeof item === 'string')
          ? response.labels.map(item => item.slice(0, 120))
          : Array.from({ length: count }, (_, i) => 'Login ' + (i + 1));
        const sources = Array.isArray(response.sources) && response.sources.length === count &&
          response.sources.every(item => validVaults.has(item))
          ? response.sources
          : Array.from({ length: count }, () => 'keesz');
        const reprompt = Array.isArray(response.reprompt) && response.reprompt.length === count &&
          response.reprompt.every(item => typeof item === 'boolean')
          ? response.reprompt
          : Array.from({ length: count }, () => false);
        const lockedVaults = filterVaults(response.lockedVaults);
        unlockableVaults = remainingUnlocks > 0 ? filterVaults(response.unlockableVaults) : [];
        choiceCount = count;
        repromptFlags = reprompt;
        canUnlock = unlockableVaults.length > 0;
        phase = 'choices';
        resetTimeout(55000);
        postSafe({
          type: 'choices', hostname: site.hostname, labels, sources, reprompt, lockedVaults, unlockableVaults
        });
        return;
      }
      if ((phase === 'opening' || phase === 'unlocking') && status === 'locked') {
        const lockedVaults = filterVaults(response.lockedVaults);
        unlockableVaults = remainingUnlocks > 0 ? filterVaults(response.unlockableVaults) : [];
        repromptFlags = [];
        canUnlock = remainingUnlocks > 0 && (unlockableVaults.length > 0 || Boolean(response.canUnlock));
        phase = 'locked';
        resetTimeout(55000);
        postSafe({ type: 'locked', hostname: site.hostname, canUnlock, lockedVaults, unlockableVaults });
        return;
      }
      if ((phase === 'opening' || phase === 'unlocking') && (status === 'no-matches' || status === 'provider-unavailable')) {
        postSafe({ type: status, hostname: site.hostname });
        return close();
      }
      if (phase === 'redeeming' && status === 'reprompt-cancelled') {
        postSafe({ type: 'done', outcome: 'reprompt-cancelled' });
        return close();
      }
      if (phase === 'redeeming' && status === 'credentials') {
        let user = typeof response.username === 'string' ? response.username : null;
        let pass = typeof response.password === 'string' ? response.password : null;
        if (user === null || pass === null) {
          postSafe({ type: 'done', outcome: 'rejected' });
          return close();
        }
        phase = 'filling';
        const pendingNative = nativePort;
        nativePort = undefined;
        pendingNative?.disconnect();
        (async () => {
          try {
            if (!await waitForCurrentAfterRedeem(selectedRequiresReprompt) || phase !== 'filling') return close();
            const results = await api.scripting.executeScript({
              target: { tabId: site.id, frameIds: [0] },
              world: 'ISOLATED',
              func: fillLoginForm,
              args: ['https://' + site.hostname, user, pass]
            });
            const outcome = results?.length === 1 && results[0]?.frameId === 0 ? results[0].result : 'changed';
            postSafe({ type: 'done', outcome });
          } catch {
            postSafe({ type: 'done', outcome: 'rejected' });
          } finally {
            user = '';
            pass = '';
            close();
          }
        })();
        return;
      }
      postSafe({ type: 'done', outcome: 'rejected' });
      close();
    });
    connection.postMessage({ version: '2', action: 'inline', requestID, hostname: site.hostname });
  }

  async function handle(message) {
    if (message?.type === 'open' && phase === 'idle') {
      await openNative();
    } else if (message?.type === 'unlock' && (phase === 'locked' || phase === 'choices') &&
               canUnlock && remainingUnlocks > 0 && nativePort) {
      let vault;
      if (message.vault !== undefined) {
        if (typeof message.vault !== 'string' || !validVaults.has(message.vault)) return close();
        if (unlockableVaults.length && !unlockableVaults.includes(message.vault)) return close();
        vault = message.vault;
      }
      phase = 'unlocking';
      canUnlock = false;
      remainingUnlocks -= 1;
      if (!await stillCurrent(site, { requireFocus: false }) || phase !== 'unlocking' || !nativePort) return close();
      resetTimeout(50000);
      const payload = { version: '2', action: 'unlock', requestID, hostname: site.hostname };
      if (vault) payload.vault = vault;
      nativePort.postMessage(payload);
    } else if (message?.type === 'choose' && phase === 'choices' && nativePort) {
      const index = message.index;
      if (!Number.isInteger(index) || index < 0 || index >= choiceCount) return close();
      selectedRequiresReprompt = Boolean(repromptFlags[index]);
      phase = 'redeeming';
      if (!await stillCurrent(site) || phase !== 'redeeming' || !nativePort) return close();
      resetTimeout(50000);
      nativePort.postMessage({
        version: '2', action: 'select', requestID, hostname: site.hostname, index: String(index)
      });
    } else {
      close();
    }
  }

  port.onMessage.addListener(message => { handle(message).catch(close); });
});
