'use strict';

// Isolated worlds only. Never read or write input values here.
function locateLoginForm(origin, options) {
  const requireInViewport = options?.requireInViewport !== false;
  const preferredField = options?.preferredField ?? null;
  if (window !== window.top || location.origin !== origin || !window.isSecureContext ||
      document.visibilityState !== 'visible') return { status: 'changed' };

  function attr(node, name) {
    if (typeof node?.getAttribute === 'function') return node.getAttribute(name);
    const val = node?.[name];
    return typeof val === 'string' ? val : null;
  }

  function collectInputs() {
    const found = [...document.querySelectorAll('input')];
    const seen = new Set(found);
    function visit(root) {
      for (const el of root.querySelectorAll('*')) {
        if (!el.shadowRoot || typeof el.shadowRoot.querySelectorAll !== 'function') continue;
        for (const input of el.shadowRoot.querySelectorAll('input')) {
          if (!seen.has(input)) {
            seen.add(input);
            found.push(input);
          }
        }
        visit(el.shadowRoot);
      }
    }
    visit(document);
    return found;
  }

  function elementFromPointDeep(x, y) {
    let hit = document.elementFromPoint(x, y);
    const seen = new Set();
    while (hit?.shadowRoot && typeof hit.shadowRoot.elementFromPoint === 'function' && !seen.has(hit)) {
      seen.add(hit);
      const inner = hit.shadowRoot.elementFromPoint(x, y);
      if (!inner || inner === hit) break;
      hit = inner;
    }
    return hit;
  }

  function visible(field) {
    if (!field || !field.matches(':enabled') || field.readOnly ||
        field.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
    if (typeof field.checkVisibility === 'function' &&
        !field.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
    const box = field.getBoundingClientRect();
    if (box.width <= 0 || box.height <= 0) return false;
    if (!requireInViewport) return true;
    const x = box.left + box.width / 2;
    const y = box.top + box.height / 2;
    if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return false;
    const hit = elementFromPointDeep(x, y);
    if (hit === field) return true;
    return Boolean(hit && field.labels && [...field.labels].includes(hit));
  }

  function sameOriginAction(form) {
    const base = typeof document.baseURI === 'string' && document.baseURI ? document.baseURI : location.href;
    function allows(raw) {
      if (!raw || !raw.trim()) return true;
      try {
        return new URL(raw, base).origin === origin;
      } catch {
        return false;
      }
    }
    if (!allows(attr(form, 'action'))) return false;
    if (typeof form.querySelectorAll === 'function') {
      for (const btn of form.querySelectorAll('[formaction]')) {
        if (!allows(attr(btn, 'formaction'))) return false;
      }
    } else if (form.querySelector?.('[formaction]')) {
      return false;
    }
    const formId = attr(form, 'id');
    if (formId && formId.trim() && typeof document.querySelectorAll === 'function') {
      const escaped = typeof globalThis.CSS?.escape === 'function'
        ? globalThis.CSS.escape(formId)
        : formId.replace(/["\\]/g, '\\$&');
      for (const btn of document.querySelectorAll('[form="' + escaped + '"][formaction]')) {
        if (!allows(attr(btn, 'formaction'))) return false;
      }
    }
    return true;
  }

  function isUsernameType(field) {
    return ['text', 'email', 'tel'].includes(field.type);
  }

  function isExcludedUsername(field) {
    const ac = (field.autocomplete ?? '').toLowerCase();
    if (ac.includes('one-time-code') || ac.includes('cc-')) return true;
    const hints = [field.name, field.id, attr(field, 'placeholder'), attr(field, 'aria-label')]
      .filter(Boolean).join(' ');
    return /\b(?:otp|totp|2fa|mfa|captcha|csrf|search)\b/i.test(hints);
  }

  function findPasswordFor(hint, visiblePasswords) {
    if (!hint) return null;
    if (hint.type === 'password' && visiblePasswords.includes(hint)) return hint;
    if (hint.form) {
      const inForm = visiblePasswords.filter(field => field.form === hint.form);
      return inForm.length === 1 ? inForm[0] : null;
    }
    let scope = hint.parentElement;
    for (let depth = 0; depth < 6 && scope && scope !== document.body && scope !== document.documentElement; depth++) {
      const matches = visiblePasswords.filter(field => scope.contains(field));
      if (matches.length === 1) return matches[0];
      if (matches.length > 1) return null;
      scope = scope.parentElement;
    }
    return null;
  }

  function findScope(password, allInputs) {
    if (password.form) {
      return { form: password.form, inputs: allInputs.filter(field => field.form === password.form) };
    }
    // Formless SPA login cards: walk up a few ancestors while keeping exactly one visible password.
    let scope = password.parentElement;
    let best = scope;
    for (let depth = 0; depth < 6 && scope && scope !== document.body && scope !== document.documentElement; depth++) {
      const pwInScope = allInputs.filter(field => field.type === 'password' && visible(field) && scope.contains(field));
      if (pwInScope.length !== 1) break;
      best = scope;
      const usersInScope = allInputs.filter(field =>
        isUsernameType(field) && !isExcludedUsername(field) && visible(field) && scope.contains(field));
      if (usersInScope.length >= 1) break;
      scope = scope.parentElement;
    }
    return {
      form: null,
      inputs: best ? allInputs.filter(field => best.contains(field)) : []
    };
  }

  function pickUsername(candidates, password, allInputs) {
    if (candidates.length === 0) return { status: 'ok', username: null };
    if (candidates.length === 1) return { status: 'ok', username: candidates[0] };

    const acMatches = candidates.filter(field => {
      const ac = (field.autocomplete ?? '').toLowerCase();
      return ac.includes('username') || ac.includes('email');
    });
    if (acMatches.length === 1) return { status: 'ok', username: acMatches[0] };

    const pwIdx = allInputs.indexOf(password);
    const before = candidates.filter(field => allInputs.indexOf(field) < pwIdx);
    const emailBefore = before.filter(field => field.type === 'email');
    if (emailBefore.length === 1) return { status: 'ok', username: emailBefore[0] };

    const hintMatches = before.filter(field => {
      const hints = [field.name, field.id, attr(field, 'placeholder'), attr(field, 'aria-label')]
        .filter(Boolean).join(' ');
      return /user|email|login|account|phone|identifier/i.test(hints);
    });
    if (hintMatches.length === 1) return { status: 'ok', username: hintMatches[0] };

    return { status: 'ambiguous' };
  }

  const inputs = collectInputs();
  const visiblePasswords = inputs.filter(field => field.type === 'password' && visible(field));
  if (!visiblePasswords.length) return { status: 'missing' };

  const password = visiblePasswords.length === 1
    ? visiblePasswords[0]
    : findPasswordFor(preferredField ?? document.activeElement, visiblePasswords);
  if (!password) return { status: 'ambiguous' };

  if ((password.autocomplete ?? '').toLowerCase().includes('new-password')) return { status: 'unsupported' };
  const scope = findScope(password, inputs);
  if (scope.form && !sameOriginAction(scope.form)) return { status: 'unsupported' };

  const candidates = scope.inputs.filter(field =>
    isUsernameType(field) && !isExcludedUsername(field) && visible(field));
  const picked = pickUsername(candidates, password, inputs);
  if (picked.status === 'ambiguous') return { status: 'ambiguous' };
  return { status: 'eligible', username: picked.username, password };
}

function inspectForm(origin) {
  if (window !== window.top || location.origin !== origin || !window.isSecureContext ||
      document.visibilityState !== 'visible') return 'changed';

  function attr(node, name) {
    if (typeof node?.getAttribute === 'function') return node.getAttribute(name);
    const val = node?.[name];
    return typeof val === 'string' ? val : null;
  }

  function collectInputs() {
    const found = [...document.querySelectorAll('input')];
    const seen = new Set(found);
    function visit(root) {
      for (const el of root.querySelectorAll('*')) {
        if (!el.shadowRoot || typeof el.shadowRoot.querySelectorAll !== 'function') continue;
        for (const input of el.shadowRoot.querySelectorAll('input')) {
          if (!seen.has(input)) {
            seen.add(input);
            found.push(input);
          }
        }
        visit(el.shadowRoot);
      }
    }
    visit(document);
    return found;
  }

  function elementFromPointDeep(x, y) {
    let hit = document.elementFromPoint(x, y);
    const seen = new Set();
    while (hit?.shadowRoot && typeof hit.shadowRoot.elementFromPoint === 'function' && !seen.has(hit)) {
      seen.add(hit);
      const inner = hit.shadowRoot.elementFromPoint(x, y);
      if (!inner || inner === hit) break;
      hit = inner;
    }
    return hit;
  }

  function visible(field) {
    if (!field || !field.matches(':enabled') || field.readOnly ||
        field.closest('[hidden],[inert],[aria-hidden="true"]')) return false;
    if (typeof field.checkVisibility === 'function' &&
        !field.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
    const box = field.getBoundingClientRect();
    const x = box.left + box.width / 2;
    const y = box.top + box.height / 2;
    if (box.width <= 0 || box.height <= 0 || x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return false;
    const hit = elementFromPointDeep(x, y);
    if (hit === field) return true;
    return Boolean(hit && field.labels && [...field.labels].includes(hit));
  }

  function sameOriginAction(form) {
    const base = typeof document.baseURI === 'string' && document.baseURI ? document.baseURI : location.href;
    function allows(raw) {
      if (!raw || !raw.trim()) return true;
      try {
        return new URL(raw, base).origin === origin;
      } catch {
        return false;
      }
    }
    if (!allows(attr(form, 'action'))) return false;
    if (typeof form.querySelectorAll === 'function') {
      for (const btn of form.querySelectorAll('[formaction]')) {
        if (!allows(attr(btn, 'formaction'))) return false;
      }
    } else if (form.querySelector?.('[formaction]')) {
      return false;
    }
    const formId = attr(form, 'id');
    if (formId && formId.trim() && typeof document.querySelectorAll === 'function') {
      const escaped = typeof globalThis.CSS?.escape === 'function'
        ? globalThis.CSS.escape(formId)
        : formId.replace(/["\\]/g, '\\$&');
      for (const btn of document.querySelectorAll('[form="' + escaped + '"][formaction]')) {
        if (!allows(attr(btn, 'formaction'))) return false;
      }
    }
    return true;
  }

  function isUsernameType(field) {
    return ['text', 'email', 'tel'].includes(field.type);
  }

  function isExcludedUsername(field) {
    const ac = (field.autocomplete ?? '').toLowerCase();
    if (ac.includes('one-time-code') || ac.includes('cc-')) return true;
    const hints = [field.name, field.id, attr(field, 'placeholder'), attr(field, 'aria-label')]
      .filter(Boolean).join(' ');
    return /\b(?:otp|totp|2fa|mfa|captcha|csrf|search)\b/i.test(hints);
  }

  function findPasswordFor(hint, visiblePasswords) {
    if (!hint) return null;
    if (hint.type === 'password' && visiblePasswords.includes(hint)) return hint;
    if (hint.form) {
      const inForm = visiblePasswords.filter(field => field.form === hint.form);
      return inForm.length === 1 ? inForm[0] : null;
    }
    let scope = hint.parentElement;
    for (let depth = 0; depth < 6 && scope && scope !== document.body && scope !== document.documentElement; depth++) {
      const matches = visiblePasswords.filter(field => scope.contains(field));
      if (matches.length === 1) return matches[0];
      if (matches.length > 1) return null;
      scope = scope.parentElement;
    }
    return null;
  }

  function findScope(password, allInputs) {
    if (password.form) {
      return { form: password.form, inputs: allInputs.filter(field => field.form === password.form) };
    }
    let scope = password.parentElement;
    let best = scope;
    for (let depth = 0; depth < 6 && scope && scope !== document.body && scope !== document.documentElement; depth++) {
      const pwInScope = allInputs.filter(field => field.type === 'password' && visible(field) && scope.contains(field));
      if (pwInScope.length !== 1) break;
      best = scope;
      const usersInScope = allInputs.filter(field =>
        isUsernameType(field) && !isExcludedUsername(field) && visible(field) && scope.contains(field));
      if (usersInScope.length >= 1) break;
      scope = scope.parentElement;
    }
    return {
      form: null,
      inputs: best ? allInputs.filter(field => best.contains(field)) : []
    };
  }

  function pickUsername(candidates, password, allInputs) {
    if (candidates.length <= 1) return true;
    const acMatches = candidates.filter(field => {
      const ac = (field.autocomplete ?? '').toLowerCase();
      return ac.includes('username') || ac.includes('email');
    });
    if (acMatches.length === 1) return true;
    const pwIdx = allInputs.indexOf(password);
    const before = candidates.filter(field => allInputs.indexOf(field) < pwIdx);
    if (before.filter(field => field.type === 'email').length === 1) return true;
    const hintMatches = before.filter(field => {
      const hints = [field.name, field.id, attr(field, 'placeholder'), attr(field, 'aria-label')]
        .filter(Boolean).join(' ');
      return /user|email|login|account|phone|identifier/i.test(hints);
    });
    return hintMatches.length === 1;
  }

  const inputs = collectInputs();
  const visiblePasswords = inputs.filter(field => field.type === 'password' && visible(field));
  if (!visiblePasswords.length) return 'missing';
  const password = visiblePasswords.length === 1
    ? visiblePasswords[0]
    : findPasswordFor(document.activeElement, visiblePasswords);
  if (!password) return 'ambiguous';
  if ((password.autocomplete ?? '').toLowerCase().includes('new-password')) return 'unsupported';
  const scope = findScope(password, inputs);
  if (scope.form && !sameOriginAction(scope.form)) return 'unsupported';
  const candidates = scope.inputs.filter(field =>
    isUsernameType(field) && !isExcludedUsername(field) && visible(field));
  return pickUsername(candidates, password, inputs) ? 'eligible' : 'ambiguous';
}
