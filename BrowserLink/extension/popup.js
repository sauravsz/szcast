'use strict';

const api = globalThis.browser ?? globalThis.chrome;
const host = 'com.sauravsz.szcast.browser';
const site = document.getElementById('site');
const statusLine = document.getElementById('status');
const search = document.getElementById('open');
const closeButton = document.getElementById('close');
const check = document.getElementById('check');
const choices = document.getElementById('choices');
const login = document.getElementById('login');
const select = document.getElementById('select');
const changed = 'The active page changed. Reopen Browser Link to try again.';
const unavailable = 'Browser Link is unavailable. Check the native host registration for this browser.';
let phase = 'checking';
let port;
let timer;

function hostnameOf(tab) {
  if (!tab?.active || tab.incognito || tab.status !== 'complete' || tab.pendingUrl ||
      !Number.isInteger(tab.id) || !Number.isInteger(tab.windowId)) return null;
  let url;
  try { url = new URL(tab.url); } catch { return null; }
  if (url.protocol !== 'https:' || url.port || url.username || url.password) return null;
  const host = url.hostname;
  const labels = host.split('.');
  if (host.length > 253 || labels.length < 2 || !/[a-z]/.test(labels.at(-1)) ||
      !labels.every(label => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label))) return null;
  return host;
}

const messages = {
  missing: 'No visible sign-in form found. You can still search this site.',
  ambiguous: 'Could not identify one username and password pair. Search manually instead.',
  unsupported: 'Only a same-site, top-level sign-in form is supported. Search manually instead.',
  'provider-unavailable': 'Sign-in form detected. No login provider is connected. You can still search in KeeSZ.',
  locked: 'The provider is locked. Unlock it in szcast and try again.',
  'no-matches': 'The provider found no matches for this site.',
  'reprompt-cancelled': 'Touch ID confirmation was cancelled. No fields were filled.',
  'unsupported-version': 'Update Browser Link and szcast together.',
  rejected: 'szcast declined this request. No fields were changed.'
};

function disconnect() {
  clearTimeout(timer);
  const previous = port;
  port = undefined;
  previous?.disconnect();
}

function finish(text) {
  if (phase === 'closed') return;
  phase = 'closed';
  disconnect();
  choices.hidden = check.hidden = search.hidden = true;
  closeButton.disabled = false;
  closeButton.textContent = 'Close';
  statusLine.textContent = text;
}

function searchOnly(text) {
  if (phase === 'closed') return;
  phase = 'search-only';
  disconnect();
  choices.hidden = check.hidden = true;
  search.disabled = false;
  statusLine.textContent = text;
}

function cancel() { finish(changed); }
async function activeTab() {
  const tabs = await api.tabs.query({ active: true, currentWindow: true });
  return tabs.length === 1 ? tabs[0] : null;
}

async function start() {
  const tab = await activeTab();
  if (phase !== 'checking') return;
  const hostname = hostnameOf(tab);
  if (!hostname) return finish('Open a regular HTTPS page in a non-private window to search.');
  api.tabs.onActivated.addListener(event => {
    if (event.windowId === tab.windowId && event.tabId !== tab.id) cancel();
  });
  api.tabs.onUpdated.addListener((id, info) => {
    if (id === tab.id && (info.status === 'loading' || info.url)) cancel();
  });
  api.tabs.onRemoved.addListener(id => { if (id === tab.id) cancel(); });
  api.windows?.onFocusChanged.addListener(id => { if (id !== tab.windowId) cancel(); });
  site.textContent = hostname;
  statusLine.textContent = 'Check the form and ask szcast for matches, or search directly. Only this hostname is shared.';
  search.hidden = check.hidden = false;
  phase = 'ready';

  async function current(expected) {
    const now = await activeTab();
    if (phase !== expected) return false;
    if (hostnameOf(now) !== hostname || now.id !== tab.id || now.windowId !== tab.windowId || now.url !== tab.url) {
      cancel();
      return false;
    }
    return true;
  }

  search.onclick = async () => {
    if (!['ready', 'search-only', 'choosing'].includes(phase)) return;
    phase = 'search';
    disconnect();
    choices.hidden = check.hidden = true;
    search.disabled = true;
    try {
      if (!await current('search') || phase !== 'search') return;
      closeButton.disabled = true;
      statusLine.textContent = 'Opening szcast…';
      const reply = await api.runtime.sendNativeMessage(host, { action: 'search-site', hostname });
      finish(reply?.status === 'handed-off' ? 'Continue in szcast. Approve the search if prompted.' :
        'szcast could not open the search. Check your app installation.');
    } catch { finish(unavailable); }
  };

  let documentID;
  async function eligible(expected) {
    if (!await current(expected) || phase !== expected) return false;
    const results = await api.scripting.executeScript({
      target: { tabId: tab.id, frameIds: [0] }, func: inspectForm, args: ['https://' + hostname]
    });
    if (!await current(expected) || phase !== expected) return false;
    const frame = results[0];
    if (results.length !== 1 || frame?.frameId !== 0 || frame.error || frame.result === 'changed' ||
        (documentID && documentID !== frame.documentId)) {
      cancel();
      return false;
    }
    if (frame.result !== 'eligible') {
      searchOnly(messages[frame.result] ?? messages.unsupported);
      return false;
    }
    documentID = frame.documentId;
    return true;
  }

  function exchange() {
    const requestID = crypto.randomUUID();
    const context = { version: '2', requestID, hostname };
    const connection = api.runtime.connectNative(host);
    port = connection;
    const expire = () => searchOnly('The request expired. Reopen Browser Link for a new check.');
    timer = setTimeout(expire, 50000);
    connection.onDisconnect.addListener(() => {
      void api.runtime.lastError;
      if (port === connection) searchOnly(unavailable);
    });
    connection.onMessage.addListener(response => {
      if (port !== connection) return;
      if (response?.version !== '2' || response.requestID !== requestID) return searchOnly(messages.rejected);
      const status = response.status;
      if (phase === 'selecting' && status === 'selected') return finish('Selection confirmed. No fields were filled.');
      if (phase === 'selecting' && status === 'reprompt-cancelled') {
        return searchOnly(messages['reprompt-cancelled']);
      }
      if (phase === 'selecting' && status === 'credentials') {
        let user = typeof response.username === 'string' ? response.username : null;
        let pass = typeof response.password === 'string' ? response.password : null;
        if (user === null || pass === null) return searchOnly(messages.rejected);
        phase = 'filling';
        disconnect();
        (async () => {
          try {
            if (!await eligible('filling') || phase !== 'filling') return;
            const results = await api.scripting.executeScript({
              target: { tabId: tab.id, frameIds: [0] },
              world: 'ISOLATED',
              func: fillLoginForm,
              args: ['https://' + hostname, user, pass]
            });
            if (phase !== 'filling') return;
            const outcome = results?.length === 1 && results[0]?.frameId === 0 ? results[0].result : 'changed';
            if (outcome === 'filled') {
              finish('Filled username and password. Nothing was submitted.');
            } else {
              searchOnly(messages[outcome] ?? messages.rejected);
            }
          } catch {
            if (phase === 'filling') searchOnly(messages.rejected);
          } finally {
            user = '';
            pass = '';
          }
        })();
        return;
      }
      if (phase !== 'lookup' || status !== 'choices') {
        return searchOnly(Object.hasOwn(messages, status) ? messages[status] : messages.rejected);
      }
      const count = Number(response.count);
      if (!Number.isInteger(count) || count < 1 || count > 20 || String(count) !== response.count) {
        return searchOnly(messages.rejected);
      }
      const labels = Array.isArray(response.labels) && response.labels.length === count &&
        response.labels.every(item => typeof item === 'string')
        ? response.labels.map(item => item.slice(0, 120))
        : Array.from({ length: count }, (_, i) => 'Login ' + (i + 1));
      const sources = Array.isArray(response.sources) && response.sources.length === count &&
        response.sources.every(item => item === 'keesz' || item === 'bitwarden')
        ? response.sources
        : null;
      const reprompt = Array.isArray(response.reprompt) && response.reprompt.length === count &&
        response.reprompt.every(item => typeof item === 'boolean')
        ? response.reprompt
        : null;
      clearTimeout(timer);
      timer = setTimeout(expire, 50000);
      for (let i = 0; i < count; i++) {
        const meta = [];
        if (sources) meta.push(sources[i] === 'bitwarden' ? 'Bitwarden' : 'KeeSZ');
        if (reprompt?.[i]) meta.push('Touch ID');
        const optionLabel = meta.length ? `${labels[i]} (${meta.join(' · ')})` : labels[i];
        login.add(new Option(optionLabel, String(i)));
      }
      statusLine.textContent = 'Choose a login for this site. Filling never submits or uses the clipboard.';
      choices.hidden = false;
      search.disabled = false;
      phase = 'choosing';
      login.focus();
      login.onchange = () => { select.disabled = phase !== 'choosing' || login.value === ''; };
      select.onclick = async () => {
        const index = Number(login.value);
        if (phase !== 'choosing' || !Number.isInteger(index) || index < 0 || index >= count ||
            String(index) !== login.value) return;
        phase = 'verifying';
        select.disabled = login.disabled = search.disabled = true;
        try {
          if (!await eligible('verifying') || phase !== 'verifying' || port !== connection) return;
          phase = 'selecting';
          connection.postMessage({ ...context, action: 'select', index: String(index) });
        } catch { if (phase === 'verifying' || phase === 'selecting') searchOnly(messages.rejected); }
      };
    });
    connection.postMessage({ ...context, action: 'lookup' });
  }

  check.onclick = async () => {
    if (phase !== 'ready') return;
    phase = 'inspecting';
    check.hidden = true;
    search.disabled = true;
    statusLine.textContent = 'Checking the sign-in form…';
    try {
      if (!await eligible('inspecting') || phase !== 'inspecting') return;
      phase = 'lookup';
      statusLine.textContent = 'Asking szcast for matches…';
      exchange();
    } catch { searchOnly(phase === 'inspecting' ? 'This page cannot be checked. Try a site search.' : unavailable); }
  };
}

closeButton.onclick = () => { cancel(); window.close(); };
window.addEventListener('pagehide', cancel);
start().catch(() => finish('The browser did not provide access to this tab.'));
