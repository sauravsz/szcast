'use strict';

// 1Password-style inline autofill: shows a field icon and account picker after focus or ⌘\.
(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  if (window !== window.top || api.extension?.inIncognitoContext || !isSecureContext ||
      location.protocol !== 'https:' || location.port || location.username || location.password) return;

  let fields = null;
  let activeField = null;
  let connection = null;
  let menuState = 'closed';
  let explicitOpen = false;
  let dismissedUntilGesture = false;
  let suppressFocusUntil = 0;
  let lastMouseOpenField = null;
  let lastMouseOpenAt = 0;
  let currentReprompt = [];
  let scanTimer;
  let rafId;

  const ui = createInlineAutofill({
    onBadgeClick() {
      if (!fields) return;
      dismissedUntilGesture = false;
      if (ui.isOpen()) {
        closeMenu(true);
      } else {
        openMenu(activeField ?? fields.username ?? fields.password, true);
      }
    },
    onUnlock(vault) {
      if (!connection || (menuState !== 'locked' && menuState !== 'choices')) return;
      menuState = 'unlocking';
      ui.show({ kind: 'unlocking', hostname: location.hostname, vault });
      connection.postMessage(vault ? { type: 'unlock', vault } : { type: 'unlock' });
    },
    onChoose(index) {
      if (!connection || menuState !== 'choices') return;
      suppressFocusUntil = Date.now() + 1500;
      if (currentReprompt[index]) {
        menuState = 'reprompting';
        ui.show({ kind: 'reprompting', hostname: location.hostname });
      } else {
        menuState = 'filling';
        ui.hide();
      }
      connection.postMessage({ type: 'choose', index });
    },
    onDismiss() {
      disconnect();
    }
  });

  function disconnect() {
    const previous = connection;
    connection = null;
    menuState = 'closed';
    currentReprompt = [];
    previous?.disconnect();
  }

  function closeMenu(dismiss) {
    if (dismiss) dismissedUntilGesture = true;
    ui.hide();
    disconnect();
  }

  function isLoginField(node) {
    return Boolean(fields && ((fields.username && node === fields.username) || node === fields.password));
  }

  function fieldsStillUsable() {
    if (!fields) return false;
    const { username, password } = fields;
    if (!password?.isConnected || !password.matches(':enabled') || password.readOnly || password.type !== 'password') {
      return false;
    }
    if (username) {
      if (!username.isConnected || !username.matches(':enabled') || username.readOnly) return false;
      if (!['text', 'email', 'tel'].includes(username.type)) return false;
    }
    return true;
  }

  function scanFields(force, preferredField) {
    scanTimer = undefined;
    if (document.hidden) return;
    if (!force && fieldsStillUsable()) {
      schedulePosition();
      return;
    }
    const located = locateLoginForm(location.origin, {
      requireInViewport: false,
      preferredField: preferredField ?? (document.activeElement?.tagName === 'INPUT' ? document.activeElement : null)
    });
    if (located.status === 'eligible') {
      fields = { username: located.username, password: located.password };
      const fallbackAnchor = fields.username ?? fields.password;
      const nextAnchor = isLoginField(document.activeElement)
        ? document.activeElement
        : (isLoginField(activeField) ? activeField : fallbackAnchor);
      activeField = nextAnchor;
      ui.setAnchor(activeField);
    } else if (located.status !== 'changed') {
      fields = null;
      activeField = null;
      ui.hideAll();
      disconnect();
    }
  }

  function scheduleScan() {
    if (!scanTimer && !document.hidden) scanTimer = setTimeout(() => scanFields(false), 180);
  }

  function schedulePosition() {
    if (rafId) return;
    rafId = requestAnimationFrame(() => {
      rafId = undefined;
      if (fields && !fieldsStillUsable()) {
        scanFields(true);
        return;
      }
      ui.reposition();
    });
  }

  function openMenu(field, isExplicit) {
    if (!fields || !isLoginField(field)) return;
    activeField = field;
    ui.setAnchor(field);
    if (connection && ['choices', 'locked', 'unlocking', 'reprompting', 'loading'].includes(menuState)) {
      explicitOpen = isExplicit || explicitOpen;
      ui.reposition();
      return;
    }
    disconnect();
    explicitOpen = isExplicit;
    menuState = 'loading';
    if (isExplicit) {
      ui.show({ kind: 'loading', hostname: location.hostname });
    }
    let port;
    try {
      port = api.runtime.connect({ name: 'szcast-inline-menu' });
    } catch {
      menuState = 'closed';
      if (isExplicit) ui.show({ kind: 'unavailable', hostname: location.hostname });
      return;
    }
    connection = port;
    port.onDisconnect.addListener(() => {
      void api.runtime.lastError;
      if (connection === port) {
        connection = null;
        // Keep terminal feedback (unavailable, no-matches, error) visible after the host closes the port.
        if (menuState !== 'closed' && menuState !== 'filling' &&
            menuState !== 'no-matches' && menuState !== 'unavailable' && menuState !== 'error') {
          menuState = 'closed';
          currentReprompt = [];
          ui.hide();
        }
      }
    });
    port.onMessage.addListener(message => {
      if (connection !== port) return;
      const host = message?.hostname ?? location.hostname;
      if (message?.type === 'choices' && Array.isArray(message.labels) && message.labels.length) {
        currentReprompt = Array.isArray(message.reprompt) ? message.reprompt : [];
        menuState = 'choices';
        ui.show({
          kind: 'choices',
          hostname: host,
          labels: message.labels,
          sources: Array.isArray(message.sources) ? message.sources : [],
          reprompt: currentReprompt,
          lockedVaults: Array.isArray(message.lockedVaults) ? message.lockedVaults : [],
          unlockableVaults: Array.isArray(message.unlockableVaults) ? message.unlockableVaults : []
        });
      } else if (message?.type === 'locked') {
        currentReprompt = [];
        menuState = 'locked';
        ui.show({
          kind: 'locked',
          hostname: host,
          canUnlock: Boolean(message.canUnlock),
          lockedVaults: Array.isArray(message.lockedVaults) ? message.lockedVaults : [],
          unlockableVaults: Array.isArray(message.unlockableVaults) ? message.unlockableVaults : []
        });
      } else if (message?.type === 'no-matches') {
        currentReprompt = [];
        menuState = 'no-matches';
        if (explicitOpen) ui.show({ kind: 'no-matches', hostname: host });
        else closeMenu(false);
      } else if (message?.type === 'provider-unavailable') {
        currentReprompt = [];
        menuState = 'unavailable';
        if (explicitOpen) ui.show({ kind: 'unavailable', hostname: host });
        else closeMenu(false);
      } else if (message?.type === 'done') {
        currentReprompt = [];
        if (message.outcome === 'filled') {
          suppressFocusUntil = Date.now() + 1500;
          closeMenu(false);
        } else if (message.outcome === 'reprompt-cancelled') {
          menuState = 'error';
          ui.show({
            kind: 'error',
            hostname: host,
            title: 'Touch ID required',
            message: 'Autofill was cancelled. No fields were filled.'
          });
        } else {
          menuState = 'error';
          ui.show({ kind: 'error', hostname: host, message: 'The form changed. Autofill stopped.' });
        }
      } else {
        closeMenu(false);
      }
    });
    port.postMessage({ type: 'open' });
  }

  document.addEventListener('focusin', event => {
    if (!event.isTrusted || Date.now() < suppressFocusUntil) return;
    const maybeInput = event.target?.tagName === 'INPUT' ? event.target : null;
    scanFields(!fields && Boolean(maybeInput), maybeInput);
    if (!isLoginField(event.target)) {
      if (ui.isOpen()) closeMenu(false);
      return;
    }
    if (event.target === lastMouseOpenField && Date.now() - lastMouseOpenAt < 250) return;
    activeField = event.target;
    ui.setAnchor(activeField);
    if (!dismissedUntilGesture) openMenu(activeField, false);
  }, true);

  document.addEventListener('mousedown', event => {
    if (!event.isTrusted) return;
    if (ui.containsTarget(event.target)) return;
    const maybeInput = event.target?.tagName === 'INPUT' ? event.target : null;
    if (!fieldsStillUsable() || (!isLoginField(event.target) && maybeInput)) {
      scanFields(true, maybeInput);
    }
    if (isLoginField(event.target)) {
      dismissedUntilGesture = false;
      activeField = event.target;
      lastMouseOpenField = event.target;
      lastMouseOpenAt = Date.now();
      if (!ui.isOpen()) openMenu(activeField, false);
      return;
    }
    if (ui.isOpen()) closeMenu(false);
  }, true);

  document.addEventListener('keydown', event => {
    if (!event.isTrusted) return;
    if ((event.metaKey || event.ctrlKey) && !event.altKey && !event.shiftKey && event.key === '\\') {
      const preferred = event.target?.tagName === 'INPUT' ? event.target : activeField;
      scanFields(true, preferred);
      const target = isLoginField(event.target) ? event.target : (isLoginField(activeField) ? activeField : null);
      if (target) {
        event.preventDefault();
        event.stopPropagation();
        dismissedUntilGesture = false;
        openMenu(target, true);
      }
      return;
    }
    if (!ui.isOpen()) return;
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      closeMenu(true);
    } else if (event.key === 'ArrowDown') {
      if (ui.moveSelection(1)) event.preventDefault();
    } else if (event.key === 'ArrowUp') {
      if (ui.moveSelection(-1)) event.preventDefault();
    } else if (event.key === 'Enter') {
      if (ui.confirmSelection()) {
        event.preventDefault();
        event.stopPropagation();
      }
    } else if (event.key === 'Tab') {
      closeMenu(false);
    }
  }, true);

  window.addEventListener('scroll', () => {
    if (fields) schedulePosition();
    else scheduleScan();
  }, { capture: true, passive: true });
  window.addEventListener('transitionend', () => { if (!fields) scheduleScan(); }, { capture: true, passive: true });
  window.addEventListener('animationend', () => { if (!fields) scheduleScan(); }, { capture: true, passive: true });
  window.addEventListener('resize', schedulePosition, { passive: true });
  window.addEventListener('pagehide', () => ui.destroy(), { once: true });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) closeMenu(false);
    else {
      scheduleScan();
      schedulePosition();
    }
  });

  const observer = new MutationObserver(records => {
    if (records.every(record => ui.containsTarget(record.target))) return;
    scheduleScan();
  });
  observer.observe(document.documentElement, {
    childList: true, subtree: true, attributes: true,
    attributeFilter: ['hidden', 'aria-hidden', 'type', 'disabled', 'readonly', 'class', 'style']
  });
  scheduleScan();
})();
