'use strict';

// Closed Shadow DOM inline autofill UI modeled after 1Password's field icon and account picker.
function createInlineAutofill({ onBadgeClick, onUnlock, onChoose, onDismiss }) {
  const host = document.createElement('szcast-browser-link');
  host.style.cssText = 'all:initial;position:fixed;inset:0;width:0;height:0;overflow:visible;z-index:2147483647;pointer-events:none;';
  const root = host.attachShadow({ mode: 'closed' });

  const style = document.createElement('style');
  style.textContent = [
    ':host { all: initial; }',
    '.badge {',
    '  position: fixed; top: 0; left: 0; width: 22px; height: 22px; padding: 0; border: 0; border-radius: 5px;',
    '  display: inline-flex; align-items: center; justify-content: center; cursor: pointer;',
    '  pointer-events: auto; background: rgba(27,28,32,.92); color: #f7c88b; will-change: transform;',
    '  box-shadow: 0 1px 2px rgba(0,0,0,.35), 0 0 0 1px rgba(247,200,139,.35);',
    '  transition: background .12s ease, opacity .12s ease;',
    '}',
    '.badge svg { transition: transform .12s ease; }',
    '.badge:hover { background: #292c34; }',
    '.badge:hover svg { transform: scale(1.08); }',
    '.badge:focus-visible { outline: 2px solid #70acfb; outline-offset: 1px; }',
    '.menu {',
    '  position: fixed; top: 0; left: 0; min-width: 248px; max-width: min(344px, calc(100vw - 16px));',
    '  box-sizing: border-box; pointer-events: auto; overflow: hidden; will-change: transform, opacity;',
    '  font: 13px/1.35 -apple-system, BlinkMacSystemFont, system-ui, sans-serif;',
    '  background: #1b1c20; color: #f6f5f2; border-radius: 10px;',
    '  box-shadow: 0 14px 34px rgba(0,0,0,.46), 0 2px 8px rgba(0,0,0,.28), 0 0 0 1px rgba(255,255,255,.14);',
    '  opacity: 0; transition: opacity .12s ease;',
    '}',
    '.menu[data-open="true"] { opacity: 1; }',
    '.head {',
    '  display: flex; align-items: center; justify-content: space-between; gap: 8px;',
    '  padding: 7px 11px; border-bottom: 1px solid rgba(255,255,255,.09);',
    '  font-size: 11px; color: #c7cad1;',
    '}',
    '.brand { font-weight: 650; color: #f7c88b; letter-spacing: .01em; flex-shrink: 0; }',
    '.host { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }',
    '.list { max-height: 264px; overflow-y: auto; padding: 4px; }',
    '.sep { height: 1px; margin: 4px 8px; background: rgba(255,255,255,.09); }',
    '.item {',
    '  display: flex; align-items: center; gap: 9px; width: 100%; box-sizing: border-box;',
    '  border: 0; border-radius: 7px; padding: 8px 9px; text-align: left;',
    '  background: transparent; color: inherit; font: inherit; cursor: pointer;',
    '}',
    '.item[aria-selected="true"], .item:hover { background: rgba(247,200,139,.14); }',
    '.item[data-source="bitwarden"][aria-selected="true"], .item[data-source="bitwarden"]:hover { background: rgba(112,172,251,.15); }',
    '.item:focus-visible { outline: 2px solid #70acfb; outline-offset: -2px; }',
    '.mark {',
    '  width: 24px; height: 24px; border-radius: 6px; flex-shrink: 0;',
    '  display: inline-flex; align-items: center; justify-content: center;',
    '  background: rgba(247,200,139,.16); color: #f7c88b; font-weight: 650; font-size: 11px;',
    '}',
    '.mark-bitwarden { background: rgba(112,172,251,.16); color: #70acfb; }',
    '.meta { flex: 1; min-width: 0; display: flex; flex-direction: column; }',
    '.title { font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }',
    '.sub { font-size: 12px; color: #aeb3bd; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }',
    '.tags { display: inline-flex; align-items: center; gap: 5px; flex-shrink: 0; }',
    '.reprompt { display: inline-flex; align-items: center; justify-content: center; color: #c7cad1; }',
    '.src {',
    '  font-size: 10px; font-weight: 650; line-height: 1.2; padding: 2px 6px;',
    '  border-radius: 999px; letter-spacing: .01em; white-space: nowrap;',
    '}',
    '.src-keesz { background: rgba(247,200,139,.14); color: #f7c88b; }',
    '.src-bitwarden { background: rgba(112,172,251,.16); color: #70acfb; }',
    '.note { padding: 10px 12px; color: #c7cad1; font-size: 12.5px; }',
    '.note strong { display: block; color: #f6f5f2; margin-bottom: 2px; font-weight: 600; }',
    '.foot {',
    '  padding: 6px 11px; border-top: 1px solid rgba(255,255,255,.08);',
    '  font-size: 11px; color: #969ba6; display: flex; justify-content: space-between;',
    '}',
    '[hidden] { display: none !important; }',
    '@media (prefers-reduced-motion: reduce) {',
    '  .badge, .badge svg, .menu { transition: none; }',
    '}',
    '@media (prefers-color-scheme: light) {',
    '  .badge { background: rgba(250,249,247,.96); color: #88420d; box-shadow: 0 1px 2px rgba(0,0,0,.14), 0 0 0 1px rgba(136,66,13,.28); }',
    '  .badge:hover { background: #ffffff; }',
    '  .menu { background: #faf9f7; color: #1c1d22; box-shadow: 0 14px 32px rgba(0,0,0,.16), 0 2px 8px rgba(0,0,0,.08), 0 0 0 1px rgba(28,29,34,.14); }',
    '  .head { border-bottom-color: rgba(28,29,34,.09); color: #51545b; }',
    '  .brand { color: #88420d; }',
    '  .sep { background: rgba(28,29,34,.09); }',
    '  .item[aria-selected="true"], .item:hover { background: rgba(136,66,13,.1); }',
    '  .item[data-source="bitwarden"][aria-selected="true"], .item[data-source="bitwarden"]:hover { background: rgba(23,93,220,.1); }',
    '  .mark { background: rgba(136,66,13,.12); color: #88420d; }',
    '  .mark-bitwarden { background: rgba(23,93,220,.12); color: #175ddc; }',
    '  .reprompt { color: #51545b; }',
    '  .src-keesz { background: rgba(136,66,13,.1); color: #88420d; }',
    '  .src-bitwarden { background: rgba(23,93,220,.1); color: #175ddc; }',
    '  .sub { color: #51545b; }',
    '  .note { color: #51545b; }',
    '  .note strong { color: #1c1d22; }',
    '  .foot { border-top-color: rgba(28,29,34,.08); color: #666a73; }',
    '}'
  ].join('\n');

  function makeLockSVG(size) {
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('width', String(size));
    svg.setAttribute('height', String(size));
    svg.setAttribute('viewBox', '0 0 16 16');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('aria-hidden', 'true');
    const path = document.createElementNS(ns, 'path');
    path.setAttribute('d', 'M5 7V5a3 3 0 0 1 6 0v2m-6.5 0h7A1.5 1.5 0 0 1 13 8.5v4A1.5 1.5 0 0 1 11.5 14h-7A1.5 1.5 0 0 1 3 12.5v-4A1.5 1.5 0 0 1 4.5 7Z');
    path.setAttribute('stroke', 'currentColor');
    path.setAttribute('stroke-width', '1.5');
    path.setAttribute('stroke-linecap', 'round');
    svg.appendChild(path);
    return svg;
  }

  function vaultName(vault) {
    return vault === 'bitwarden' ? 'Bitwarden' : 'KeeSZ';
  }

  function formatVaultList(vaults) {
    const names = (Array.isArray(vaults) && vaults.length ? vaults : ['keesz']).map(vaultName);
    return names.length > 1 ? names.join(' & ') : names[0];
  }

  const badge = document.createElement('button');
  badge.type = 'button';
  badge.className = 'badge';
  badge.tabIndex = -1;
  badge.hidden = true;
  badge.title = 'szcast Browser Link (⌘\\)';
  badge.setAttribute('aria-label', 'szcast Browser Link');
  badge.appendChild(makeLockSVG(13));
  badge.addEventListener('mousedown', event => {
    if (!event.isTrusted) return;
    event.preventDefault();
    event.stopPropagation();
    onBadgeClick();
  });

  const menu = document.createElement('div');
  menu.className = 'menu';
  menu.hidden = true;
  menu.setAttribute('role', 'listbox');
  menu.setAttribute('aria-label', 'szcast logins');

  const head = document.createElement('div');
  head.className = 'head';
  const brand = document.createElement('span');
  brand.className = 'brand';
  brand.textContent = 'szcast';
  const hostText = document.createElement('span');
  hostText.className = 'host';
  head.append(brand, hostText);

  const body = document.createElement('div');
  body.className = 'list';
  const foot = document.createElement('div');
  foot.className = 'foot';
  menu.append(head, body, foot);

  root.append(style, badge, menu);

  let mounted = false;
  let anchor = null;
  let activeIndex = 0;
  let state = { kind: 'hidden' };
  let optionNodes = [];
  let optionActions = [];
  let lastBadgePos = '';
  let lastMenuPos = '';
  let lastMenuWidth = 0;
  let resizeObserver = null;

  function ensureMounted() {
    if (!mounted && document.documentElement) {
      document.documentElement.appendChild(host);
      mounted = true;
    }
  }

  function clearChildren(node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  }

  function splitLabel(label) {
    const idx = label.indexOf(' · ');
    if (idx > 0) {
      return { title: label.slice(0, idx), sub: label.slice(idx + 3) };
    }
    return { title: label, sub: '' };
  }

  function updateHighlight(scrollIntoView) {
    optionNodes.forEach((node, index) => {
      node.setAttribute('aria-selected', index === activeIndex ? 'true' : 'false');
    });
    if (scrollIntoView) {
      const selected = optionNodes[activeIndex];
      if (selected?.scrollIntoView) selected.scrollIntoView({ block: 'nearest' });
    }
  }

  function addSeparator() {
    const sep = document.createElement('div');
    sep.className = 'sep';
    sep.setAttribute('role', 'separator');
    body.appendChild(sep);
  }

  function addItem({ title, sub, iconText, source, badgeText, reprompt, onPick }) {
    const item = document.createElement('button');
    item.type = 'button';
    item.className = 'item';
    item.setAttribute('role', 'option');
    item.setAttribute('aria-selected', 'false');
    if (source === 'bitwarden' || source === 'keesz') {
      item.setAttribute('data-source', source);
    }
    const mark = document.createElement('span');
    mark.className = source === 'bitwarden' ? 'mark mark-bitwarden' : 'mark';
    if (iconText) mark.textContent = iconText;
    else mark.appendChild(makeLockSVG(13));
    const meta = document.createElement('span');
    meta.className = 'meta';
    const titleEl = document.createElement('span');
    titleEl.className = 'title';
    titleEl.textContent = title;
    meta.appendChild(titleEl);
    if (sub) {
      const subEl = document.createElement('span');
      subEl.className = 'sub';
      subEl.textContent = sub;
      meta.appendChild(subEl);
    }
    item.append(mark, meta);
    if (reprompt || badgeText) {
      const tags = document.createElement('span');
      tags.className = 'tags';
      if (reprompt) {
        const rep = document.createElement('span');
        rep.className = 'reprompt';
        rep.title = 'Requires Touch ID confirmation';
        rep.setAttribute('aria-label', 'Requires Touch ID');
        rep.appendChild(makeLockSVG(11));
        tags.appendChild(rep);
      }
      if (badgeText) {
        const srcEl = document.createElement('span');
        srcEl.className = source === 'bitwarden' ? 'src src-bitwarden' : 'src src-keesz';
        srcEl.textContent = badgeText;
        tags.appendChild(srcEl);
      }
      item.appendChild(tags);
    }
    item.addEventListener('mousedown', event => {
      if (!event.isTrusted) return;
      event.preventDefault();
      event.stopPropagation();
      onPick();
    });
    body.appendChild(item);
    optionNodes.push(item);
    optionActions.push(onPick);
  }

  function addNote(title, sub) {
    const box = document.createElement('div');
    box.className = 'note';
    const strong = document.createElement('strong');
    strong.textContent = title;
    box.appendChild(strong);
    if (sub) box.appendChild(document.createTextNode(sub));
    body.appendChild(box);
  }

  function position() {
    if (!anchor || !anchor.isConnected) {
      badge.hidden = true;
      menu.hidden = true;
      menu.setAttribute('data-open', 'false');
      return;
    }
    const rect = anchor.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0 || rect.bottom < 0 || rect.top > innerHeight ||
        rect.right < 0 || rect.left > innerWidth) {
      // Keep `anchor` intact so scrolling back restores the badge without reloading.
      badge.style.visibility = 'hidden';
      menu.style.visibility = 'hidden';
      return;
    }
    ensureMounted();
    badge.hidden = false;
    badge.style.visibility = 'visible';
    const badgeX = Math.round(Math.max(4, rect.right - 28));
    const badgeY = Math.round(rect.top + (rect.height - 22) / 2);
    const nextBadgePos = badgeX + ',' + badgeY;
    if (nextBadgePos !== lastBadgePos) {
      badge.style.transform = 'translate3d(' + badgeX + 'px,' + badgeY + 'px,0)';
      lastBadgePos = nextBadgePos;
    }

    if (state.kind === 'hidden') {
      menu.hidden = true;
      menu.setAttribute('data-open', 'false');
      return;
    }
    menu.hidden = false;
    menu.style.visibility = 'visible';
    const width = Math.round(Math.min(344, Math.max(248, rect.width)));
    if (width !== lastMenuWidth) {
      menu.style.width = width + 'px';
      lastMenuWidth = width;
    }
    const maxLeft = Math.max(8, innerWidth - width - 8);
    const menuX = Math.round(Math.min(maxLeft, Math.max(8, rect.left)));
    const height = menu.getBoundingClientRect().height || 120;
    const belowTop = rect.bottom + 6;
    const fitsBelow = belowTop + height <= innerHeight - 8;
    const aboveTop = rect.top - height - 6;
    const menuY = Math.round(fitsBelow || aboveTop < 8 ? belowTop : aboveTop);
    const nextMenuPos = menuX + ',' + menuY;
    if (nextMenuPos !== lastMenuPos) {
      menu.style.transform = 'translate3d(' + menuX + 'px,' + menuY + 'px,0)';
      lastMenuPos = nextMenuPos;
    }
    menu.setAttribute('data-open', 'true');
  }

  function observeAnchor(field) {
    if (typeof ResizeObserver !== 'function') return;
    if (!resizeObserver) resizeObserver = new ResizeObserver(position);
    resizeObserver.disconnect();
    if (field) resizeObserver.observe(field);
  }

  function render() {
    clearChildren(body);
    optionNodes = [];
    optionActions = [];
    activeIndex = 0;
    hostText.textContent = state.hostname ?? '';
    if (state.kind === 'choices') {
      const sources = Array.isArray(state.sources) ? state.sources : [];
      const reprompt = Array.isArray(state.reprompt) ? state.reprompt : [];
      state.labels.forEach((label, index) => {
        const { title, sub } = splitLabel(label);
        const source = sources[index] === 'bitwarden' ? 'bitwarden' : 'keesz';
        const fallback = source === 'bitwarden' ? 'B' : 'K';
        const initial = (title.trim()[0] ?? fallback).toUpperCase();
        addItem({
          title,
          sub,
          iconText: initial,
          source,
          badgeText: vaultName(source),
          reprompt: Boolean(reprompt[index]),
          onPick: () => onChoose(index)
        });
      });
      const unlockable = Array.isArray(state.unlockableVaults) ? state.unlockableVaults : [];
      if (unlockable.length) {
        addSeparator();
        unlockable.forEach(vault => {
          addItem({
            title: 'Unlock ' + vaultName(vault) + ' with Touch ID',
            sub: 'Show logins from ' + vaultName(vault),
            source: vault,
            onPick: () => onUnlock(vault)
          });
        });
      }
      foot.textContent = '↑↓ select · Enter confirm · Esc close';
      updateHighlight(false);
    } else if (state.kind === 'locked') {
      const unlockable = Array.isArray(state.unlockableVaults) ? state.unlockableVaults : [];
      if (unlockable.length) {
        unlockable.forEach(vault => {
          addItem({
            title: 'Unlock ' + vaultName(vault) + ' with Touch ID',
            sub: 'Authenticate to choose a login',
            source: vault,
            onPick: () => onUnlock(vault)
          });
        });
        foot.textContent = 'Enter to unlock · Never asks for your password';
        updateHighlight(false);
      } else if (state.canUnlock) {
        const target = Array.isArray(state.lockedVaults) && state.lockedVaults.length === 1
          ? state.lockedVaults[0]
          : undefined;
        addItem({
          title: 'Unlock ' + formatVaultList(state.lockedVaults) + ' with Touch ID',
          sub: 'Authenticate to choose a login',
          source: target,
          onPick: () => onUnlock(target)
        });
        foot.textContent = 'Enter to unlock · Never asks for your password';
        updateHighlight(false);
      } else {
        const names = formatVaultList(state.lockedVaults);
        const verb = Array.isArray(state.lockedVaults) && state.lockedVaults.length > 1 ? ' are locked' : ' is locked';
        addNote(names + verb, 'Unlock in szcast or enable Touch ID unlock.');
        foot.textContent = 'Esc to close';
      }
    } else if (state.kind === 'unlocking') {
      const detail = state.vault
        ? 'Confirm on your Mac to unlock ' + vaultName(state.vault) + '.'
        : 'Confirm on your Mac to view matching logins.';
      addNote('Waiting for Touch ID…', detail);
      foot.textContent = 'Esc to cancel';
    } else if (state.kind === 'reprompting') {
      addNote('Waiting for Touch ID…', 'Confirm on your Mac to fill this protected login.');
      foot.textContent = 'Esc to cancel';
    } else if (state.kind === 'loading') {
      addNote('Checking szcast…', 'Looking up KeeSZ and Bitwarden logins.');
      foot.textContent = 'Esc to close';
    } else if (state.kind === 'no-matches') {
      addNote('No saved logins', 'No matching entry found for this exact domain.');
      foot.textContent = 'Esc to close';
    } else if (state.kind === 'unavailable') {
      addNote('szcast unavailable', 'Open szcast, register Browser Link, and configure KeeSZ or Bitwarden.');
      foot.textContent = 'Esc to close';
    } else if (state.kind === 'error') {
      addNote(state.title ?? 'Could not fill', state.message ?? 'The form changed. Try again.');
      foot.textContent = 'Esc to close';
    }
    position();
  }

  return {
    setAnchor(field) {
      if (anchor !== field) {
        anchor = field;
        lastBadgePos = '';
        lastMenuPos = '';
        observeAnchor(field);
      }
      if (!field) {
        badge.hidden = true;
        menu.hidden = true;
        menu.setAttribute('data-open', 'false');
        return;
      }
      position();
    },
    show(nextState) {
      state = nextState;
      render();
    },
    hide() {
      state = { kind: 'hidden' };
      optionNodes = [];
      optionActions = [];
      menu.hidden = true;
      menu.setAttribute('data-open', 'false');
    },
    hideAll() {
      anchor = null;
      lastBadgePos = '';
      lastMenuPos = '';
      observeAnchor(null);
      state = { kind: 'hidden' };
      optionNodes = [];
      optionActions = [];
      badge.hidden = true;
      menu.hidden = true;
      menu.setAttribute('data-open', 'false');
    },
    isOpen() {
      return state.kind !== 'hidden' && !menu.hidden;
    },
    moveSelection(delta) {
      if (!optionNodes.length) return false;
      activeIndex = (activeIndex + delta + optionNodes.length) % optionNodes.length;
      updateHighlight(true);
      return true;
    },
    confirmSelection() {
      const action = optionActions[activeIndex];
      if (!action) return false;
      action();
      return true;
    },
    reposition: position,
    containsTarget(target) {
      return target === host;
    },
    destroy() {
      observeAnchor(null);
      onDismiss?.();
      if (mounted && host.parentNode) host.parentNode.removeChild(host);
      mounted = false;
    }
  };
}
