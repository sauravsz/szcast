import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { access, cp, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import vm from 'node:vm';
import { extensionFiles, packageExtension, validateManifest } from './package-extension.mjs';
import { install, registration } from './register.mjs';

const run = promisify(execFile);

const read = file => readFile(new URL(file, import.meta.url), 'utf8');
const manifest = JSON.parse(await read('extension/manifest.json'));
const fill = await read('extension/fill.js');
const script = await read('extension/form.js') + '\n' + fill + '\n' + await read('extension/popup.js');
const html = await read('extension/popup.html');
const id = 'abcdefghijklmnop'.repeat(2);
const hostName = 'com.sauravsz.szcast.browser';
const basic = { id: 3, windowId: 7, url: 'https://news.example.org/path?test=ignore#part',
  active: true, incognito: false, status: 'complete' };

function event() {
  const callbacks = [];
  return { addListener: fn => callbacks.push(fn), emit: (...args) => callbacks.forEach(fn => fn(...args)) };
}
async function popup(namespace, change = {}, reply = async () => ({ status: 'handed-off' })) {
  const tab = { ...basic, ...change };
  const sent = [];
  const ui = { status: {}, site: {}, open: { hidden: true }, close: {}, check: { hidden: true },
    choices: { hidden: true }, login: { value: '', options: [], add(item) { this.options.push(item); }, focus() {} },
    select: { disabled: true } };
  const checks = [];
  const frames = [{ frameId: 0, documentId: 'a', result: 'eligible' }];
  const scripting = { executeScript: async options => { checks.push(options); return frames; } };
  const port = { onDisconnect: event(), onMessage: event(), requests: [],
    postMessage(body) { this.requests.push(JSON.parse(JSON.stringify(body))); },
    disconnect() { this.closed = true; this.onDisconnect.emit(); },
    respond(message) {
      this.onMessage.emit({ version: '2', requestID: this.requests[0]?.requestID, ...message });
    } };
  const tabs = { query: async () => [{ ...tab }], onActivated: event(), onUpdated: event(), onRemoved: event() };
  const runtime = { sendNativeMessage: async (host, body) => {
    sent.push([host, JSON.parse(JSON.stringify(body))]);
    return reply();
  } };
  runtime.connectNative = name => { assert.equal(name, hostName); return port; };
  const windows = { onFocusChanged: event() };
  const window = { close() {}, addEventListener() {} };
  class Option { constructor(label, value) { this.label = label; this.value = value; } }
  vm.runInNewContext(script, { URL, window, Option, crypto, setTimeout, clearTimeout,
    [namespace]: { tabs, runtime, windows, scripting },
    document: { getElementById: key => ui[key] } });
  await new Promise(resolve => setImmediate(resolve));
  return { tabs, tab, sent, ui, windows, checks, frames, port };
}

test('no required host access or static page scripts; optional HTTPS checker', () => {
  assert.equal(manifest.manifest_version, 3);
  assert.deepEqual(manifest.permissions.sort(), ['activeTab', 'nativeMessaging', 'scripting']);
  assert.deepEqual(manifest.optional_host_permissions, ['https://*/*']);
  assert.deepEqual(manifest.background, { scripts: ['fill.js', 'automatic.js'], service_worker: 'automatic.js' });
  for (const key of ['host_permissions', 'content_scripts', 'externally_connectable']) {
    assert.equal(manifest[key], undefined);
  }
  for (const [, key] of script.matchAll(/getElementById\('([^']+)'\)/g)) assert.ok(html.includes('id="' + key + '"'));
});

for (const namespace of ['browser', 'chrome']) {
  test(namespace + ': sends only the hostname once, after confirmation', async () => {
    const { ui, sent } = await popup(namespace);
    assert.equal(ui.site.textContent, 'news.example.org');
    assert.equal(ui.open.hidden, false);
    assert.deepEqual(sent, []);
    await Promise.all([ui.open.onclick(), ui.open.onclick()]);
    assert.deepEqual(sent, [[hostName, { action: 'search-site', hostname: 'news.example.org' }]]);
    assert.match(ui.status.textContent, /Continue/);
  });
  test(namespace + ': cancel while rechecking', async () => {
    const { ui, sent } = await popup(namespace);
    const pending = ui.open.onclick();
    ui.close.onclick();
    await pending;
    assert.deepEqual(sent, []);
  });
  test(namespace + ': missing native host is not success', async () => {
    const { ui } = await popup(namespace, {}, async () => { throw new Error('Missing host'); });
    await ui.open.onclick();
    assert.match(ui.status.textContent, /registration/);
  });
  test(namespace + ': native rejection is not success', async () => {
    const { ui } = await popup(namespace, {}, async () => ({ status: 'rejected' }));
    await ui.open.onclick();
    assert.match(ui.status.textContent, /could not open/);
  });
}

for (const [reason, patch] of Object.entries({
  private: { incognito: true }, loading: { status: 'loading' }, inactive: { active: false },
  pending: { pendingUrl: 'https://other.example' }, http: { url: 'http://example.org' },
  internal: { url: 'about:config' }, restricted: { url: undefined }, ipv4: { url: 'https://127.0.0.1' },
  userinfo: { url: 'https://demo@example.org/' }, port: { url: 'https://example.org:8443/' },
  malformed: { url: 'https://bad-.example.org/' }, local: { url: 'https://localhost' }
})) {
  test('unsupported tab: ' + reason, async () => {
    const { ui, sent } = await popup('chrome', patch);
    assert.equal(ui.open.hidden, true);
    assert.deepEqual(sent, []);
  });
}
for (const [reason, change] of Object.entries({
  navigation: p => { p.tab.url = 'https://news.example.org/other'; },
  differentTab: p => { p.tab.id++; }, differentWindow: p => { p.tab.windowId++; },
  switchBack: p => p.tabs.onActivated.emit({ tabId: 5, windowId: 7 }),
  reload: p => p.tabs.onUpdated.emit(3, { status: 'loading' }),
  removal: p => p.tabs.onRemoved.emit(3)
})) {
  test('reject stale confirmation: ' + reason, async () => {
    const p = await popup('browser');
    change(p);
    await p.ui.open.onclick();
    assert.deepEqual(p.sent, []);
  });
}

for (const namespace of ['chrome', 'browser']) {
  test(namespace + ': metadata only after a click; provider unavailable keeps search usable', async () => {
    const p = await popup(namespace);
    assert.deepEqual(p.checks, []);
    assert.deepEqual(p.port.requests, []);
    await p.ui.check.onclick();
    assert.deepEqual(JSON.parse(JSON.stringify(p.checks[0].target)), { tabId: 3, frameIds: [0] });
    const [first] = p.port.requests;
    assert.match(first.requestID, /^[0-9a-f-]{36}$/);
    assert.deepEqual(first, { version: '2', hostname: 'news.example.org', action: 'lookup', requestID: first.requestID });
    p.port.respond({ status: 'provider-unavailable' });
    assert.match(p.ui.status.textContent, /No login provider/);
    assert.equal(p.ui.choices.hidden, true);
    assert.equal(p.port.closed, true);
    await p.ui.open.onclick();
    assert.equal(p.sent.length, 1);
  });
  test(namespace + ': choice requires explicit confirmation and a second form check', async () => {
    const p = await popup(namespace);
    await p.ui.check.onclick();
    p.port.respond({ status: 'choices', count: '2' });
    assert.equal(p.ui.select.disabled, true);
    assert.equal(p.ui.login.options.length, 2);
    p.ui.login.value = '1';
    p.ui.login.onchange();
    assert.equal(p.port.requests.length, 1);
    await Promise.all([p.ui.select.onclick(), p.ui.select.onclick()]);
    assert.equal(p.checks.length, 2);
    assert.equal(p.port.requests.length, 2);
    assert.deepEqual(p.port.requests[1], { ...p.port.requests[0], action: 'select', index: '1' });
    p.port.respond({ status: 'selected' });
    assert.match(p.ui.status.textContent, /No fields were filled/);
    assert.equal(p.port.closed, true);
  });
}

for (const [reason, act] of Object.entries({
  switched: p => p.tabs.onActivated.emit({ windowId: 7, tabId: 8 }),
  lostFocus: p => p.windows.onFocusChanged.emit(-1),
  newDocument: p => { p.frames[0].documentId = 'b'; },
  changedForm: p => { p.frames[0].result = 'ambiguous'; },
  cancel: p => p.ui.close.onclick()
})) {
  test('no selection after ' + reason, async () => {
    const p = await popup('browser');
    await p.ui.check.onclick();
    p.port.respond({ status: 'choices', count: '2' });
    p.ui.login.value = '0';
    act(p);
    await p.ui.select.onclick();
    p.port.respond({ status: 'choices', count: '1' });
    assert.equal(p.port.closed, true);
    assert.equal(p.ui.choices.hidden, true);
    assert.equal(p.port.requests.length, 1);
  });
}

for (const patch of [{ version: '1' }, { requestID: 'wrong' }, { count: '21' }, { count: '-1' }]) {
  test('invalid selection metadata: ' + JSON.stringify(patch), async () => {
    const p = await popup('chrome');
    await p.ui.check.onclick();
    p.port.respond({ status: 'choices', count: '1', ...patch });
    assert.equal(p.ui.choices.hidden, true);
    assert.equal(p.port.closed, true);
  });
}

test('form classifier never reads input values and rejects ambiguous or cross-origin forms', async () => {
  const p = await popup('chrome');
  p.frames[0].result = 'missing';
  await p.ui.check.onclick();
  assert.equal(p.port.requests.length, 0);
  const form = { method: 'post', action: 'https://news.example.org/signin', querySelector() { return null; } };
  const field = type => ({ type, form, autocomplete: '', matches: () => true, closest: () => null,
    checkVisibility: () => true,
    getBoundingClientRect: () => ({ left: 10, top: type === 'email' ? 20 : 80, width: 180, height: 30 }),
    get value() { throw Error('Must not inspect field values'); } });
  const inputs = [field('email'), field('password')];
  const window = { isSecureContext: true };
  window.top = window;
  const run = () => vm.runInNewContext('(' + p.checks[0].func + ')(location.origin)', {
    window, URL, location: new URL(basic.url), innerWidth: 400, innerHeight: 500,
    document: { visibilityState: 'visible', querySelector: () => inputs[1], querySelectorAll: () => inputs,
      elementFromPoint: (_, y) => y < 70 ? inputs[0] : inputs[1] }
  });
  assert.equal(run(), 'eligible');
  inputs[1].checkVisibility = () => false;
  assert.equal(run(), 'missing');
  inputs[1] = field('password');
  inputs[1].getBoundingClientRect = () => ({ left: -500, top: 30, width: 120, height: 35 });
  assert.equal(run(), 'missing');
  inputs[1] = field('password');
  inputs.push(inputs[1]);
  assert.equal(run(), 'ambiguous');
  inputs.pop();
  form.action = 'https://other.example.org';
  assert.equal(run(), 'unsupported');
  window.top = {};
  assert.equal(run(), 'changed');
});

test('form detection and fill handle SPA, formless, password-only, extra-input, shadow DOM, and label-overlay forms', async () => {
  const formSource = await read('extension/form.js');
  const makeField = (opts = {}) => ({
    type: opts.type ?? 'text',
    form: opts.form ?? null,
    parentElement: opts.parentElement ?? null,
    autocomplete: opts.autocomplete ?? '',
    name: opts.name ?? '',
    id: opts.id ?? '',
    readOnly: false,
    labels: opts.labels ?? [],
    matches: () => true,
    closest: () => null,
    checkVisibility: () => true,
    getAttribute: key => opts.attrs?.[key] ?? null,
    getBoundingClientRect: () => opts.rect ?? { left: 10, top: opts.top ?? 20, width: 180, height: 30 },
    get value() { throw Error('Must not inspect field values'); }
  });
  const makeCtx = (inputs, { activeElement = null, hit = field => field, shadowRoots = [] } = {}) => {
    const window = { isSecureContext: true };
    window.top = window;
    const allElements = shadowRoots.map(shadowRoot => ({ shadowRoot }));
    return {
      window, URL, location: new URL(basic.url), innerWidth: 800, innerHeight: 600,
      document: {
        visibilityState: 'visible',
        activeElement,
        querySelectorAll: selector => selector === '*' ? allElements : inputs,
        elementFromPoint: (_, y) => {
          const match = inputs.find(f => {
            const b = f.getBoundingClientRect();
            return y >= b.top && y <= b.top + b.height;
          });
          return match ? hit(match) : null;
        }
      }
    };
  };

  // 1. SPA form with method=get, omitted action, clobbered form.action, plus search & OTP inputs.
  const spaForm = {
    method: 'get',
    action: { tagName: 'INPUT' }, // simulates <input name="action"> clobbering form.action
    getAttribute: key => key === 'action' ? null : null,
    querySelectorAll: () => []
  };
  const search = makeField({ type: 'text', form: spaForm, name: 'search', top: 10 });
  const otp = makeField({ type: 'text', form: spaForm, autocomplete: 'one-time-code', top: 50 });
  const org = makeField({ type: 'text', form: spaForm, name: 'org', top: 90 });
  const email = makeField({ type: 'email', form: spaForm, autocomplete: 'username', name: 'email', top: 130 });
  const pw = makeField({ type: 'password', form: spaForm, top: 170 });
  const spaCtx = makeCtx([search, otp, org, email, pw]);
  const spaResult = vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin)', spaCtx);
  assert.equal(spaResult.status, 'eligible');
  assert.equal(spaResult.username, email);
  assert.equal(spaResult.password, pw);
  assert.equal(vm.runInNewContext(formSource + '\ninspectForm(location.origin)', spaCtx), 'eligible');

  // 2. Formless login card (password.form === null) with type="tel" username.
  const card = {
    parentElement: null,
    contains(el) { return el === phone || el === cardPw; }
  };
  const phone = makeField({ type: 'tel', parentElement: card, top: 20 });
  const cardPw = makeField({ type: 'password', parentElement: card, top: 70 });
  const cardCtx = makeCtx([phone, cardPw]);
  const cardResult = vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin)', cardCtx);
  assert.equal(cardResult.status, 'eligible');
  assert.equal(cardResult.username, phone);
  assert.equal(vm.runInNewContext(formSource + '\ninspectForm(location.origin)', cardCtx), 'eligible');

  // 3. Password-only step-2 login form fills only password.
  class FakeInput {
    constructor(opts) {
      Object.assign(this, {
        type: opts.type, autocomplete: '', readOnly: false, form: opts.form ?? null,
        name: '', id: '', labels: [], events: [], _val: ''
      });
    }
    matches() { return true; }
    closest() { return null; }
    checkVisibility() { return true; }
    getAttribute() { return null; }
    getBoundingClientRect() { return { left: 10, top: 20, width: 180, height: 30 }; }
    focus() {}
    dispatchEvent(e) { this.events.push(e.type); }
  }
  Object.defineProperty(FakeInput.prototype, 'value', {
    configurable: true,
    get() { return this._val; },
    set(v) { this._val = v; }
  });
  const stepForm = { getAttribute: () => null, querySelectorAll: () => [] };
  const stepPw = new FakeInput({ type: 'password', form: stepForm });
  const stepCtx = {
    ...makeCtx([stepPw]),
    HTMLInputElement: FakeInput,
    Event: class { constructor(type) { this.type = type; } }
  };
  assert.equal(vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin)', stepCtx).username, null);
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm(location.origin, 'alice', 'pw-only')", stepCtx), 'filled');
  assert.equal(stepPw.value, 'pw-only');

  // 4. Floating label overlapping input center still passes; cross-origin formaction stays rejected.
  const lbl = {};
  const lblEmail = makeField({ type: 'email', form: spaForm, labels: [lbl], top: 20 });
  const lblPw = makeField({ type: 'password', form: spaForm, top: 70 });
  assert.equal(
    vm.runInNewContext(formSource + '\ninspectForm(location.origin)', makeCtx([lblEmail, lblPw], { hit: f => f === lblEmail ? lbl : f })),
    'eligible'
  );
  const badBtnForm = {
    getAttribute: () => null,
    querySelectorAll: () => [{ getAttribute: key => key === 'formaction' ? 'https://evil.example.org/steal' : null }]
  };
  assert.equal(
    vm.runInNewContext(formSource + '\ninspectForm(location.origin)', makeCtx([
      makeField({ type: 'email', form: badBtnForm, top: 20 }),
      makeField({ type: 'password', form: badBtnForm, top: 70 })
    ])),
    'unsupported'
  );

  // 5. Open Shadow DOM inputs detected even when document.elementFromPoint retargets to the shadow host.
  const shUser = makeField({ type: 'email', top: 20 });
  const shPw = makeField({ type: 'password', top: 70 });
  const shContainer = { contains: el => el === shUser || el === shPw, parentElement: null };
  shUser.parentElement = shContainer;
  shPw.parentElement = shContainer;
  const shadowRoot = {
    querySelectorAll: selector => selector === 'input' ? [shUser, shPw] : [],
    elementFromPoint: (_, y) => y < 60 ? shUser : shPw
  };
  const shadowHost = { shadowRoot };
  const shCtx = makeCtx([], { shadowRoots: [shadowRoot] });
  shCtx.document.elementFromPoint = () => shadowHost;
  assert.equal(vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin)', shCtx).status, 'eligible');
  // Light-DOM overlay blocking the shadow host still fails occlusion check.
  shCtx.document.elementFromPoint = () => ({});
  assert.equal(vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin)', shCtx).status, 'missing');

  // 6. Multiple password forms disambiguated by preferredField / activeElement.
  const formA = { getAttribute: () => null, querySelectorAll: () => [] };
  const formB = { getAttribute: () => null, querySelectorAll: () => [] };
  const uA = makeField({ type: 'email', form: formA, top: 10 });
  const pA = makeField({ type: 'password', form: formA, top: 50 });
  const uB = makeField({ type: 'email', form: formB, top: 120 });
  const pB = makeField({ type: 'password', form: formB, top: 160 });
  const multiResult = vm.runInNewContext(
    formSource + '\nlocateLoginForm(location.origin, { preferredField })',
    { ...makeCtx([uA, pA, uB, pB]), preferredField: uB }
  );
  assert.equal(multiResult.status, 'eligible');
  assert.equal(multiResult.username, uB);
  assert.equal(multiResult.password, pB);

  // 7. Two identical ambiguous email inputs in one form stay ambiguous.
  assert.equal(
    vm.runInNewContext(formSource + '\ninspectForm(location.origin)', makeCtx([
      makeField({ type: 'email', form: spaForm, top: 10 }),
      makeField({ type: 'email', form: spaForm, top: 50 }),
      makeField({ type: 'password', form: spaForm, top: 90 })
    ])),
    'ambiguous'
  );
});

const automatic = await read('extension/automatic.js');
const inlineSource = await read('extension/inline.js');
const settle = () => new Promise(resolve => setImmediate(resolve));
function inlineSession({ namespace = 'browser', initialStatus = 'choices', allowed = true, registered = true,
                         patch = {}, frameId = 0, senderURL = basic.url, canUnlock = true,
                         labels = ['Work · alice@example.org', 'Personal · bob@example.org'],
                         sources, reprompt, lockedVaults, unlockableVaults,
                         unlockedLabels = ['Work · alice@example.org'],
                         onUnlockResponse,
                         redeemStatus = 'credentials',
                         onRedeem,
                         creds = { username: 'bob@example.org', password: 'synthetic-test-value' } } = {}) {
  const tab = { ...basic, ...patch };
  const sentToPage = [];
  const nativeSent = [];
  const executed = [];
  const win = { focused: true };
  const nativePort = {
    onMessage: event(),
    onDisconnect: event(),
    closed: false,
    disconnect() { this.closed = true; },
    postMessage(body) {
      const copy = JSON.parse(JSON.stringify(body));
      nativeSent.push(copy);
      queueMicrotask(() => {
        if (this.closed) return;
        if (copy.action === 'inline') {
          if (initialStatus === 'choices') {
            this.onMessage.emit({
              version: '2', requestID: copy.requestID, status: 'choices',
              count: String(labels.length), labels,
              ...(sources ? { sources } : {}),
              ...(reprompt ? { reprompt } : {}),
              ...(lockedVaults ? { lockedVaults } : {}),
              ...(unlockableVaults ? { unlockableVaults } : {})
            });
          } else if (initialStatus === 'locked') {
            this.onMessage.emit({
              version: '2', requestID: copy.requestID, status: 'locked', canUnlock,
              ...(lockedVaults ? { lockedVaults } : {}),
              ...(unlockableVaults ? { unlockableVaults } : {})
            });
          } else {
            this.onMessage.emit({ version: '2', requestID: copy.requestID, status: initialStatus });
          }
        } else if (copy.action === 'unlock') {
          const custom = onUnlockResponse?.(copy);
          this.onMessage.emit(custom ?? {
            version: '2', requestID: copy.requestID, status: 'choices',
            count: String(unlockedLabels.length), labels: unlockedLabels
          });
        } else if (copy.action === 'select') {
          onRedeem?.(copy);
          if (redeemStatus === 'credentials') {
            this.onMessage.emit({ version: '2', requestID: copy.requestID, status: 'credentials', ...creds });
          } else {
            this.onMessage.emit({ version: '2', requestID: copy.requestID, status: redeemStatus });
          }
        }
      });
    }
  };
  const api = {
    tabs: { get: async () => tab, onActivated: event(), onUpdated: event(), onRemoved: event() },
    windows: { get: async () => win },
    scripting: {
      getRegisteredContentScripts: async () => registered ? [{}] : [],
      executeScript: async options => { executed.push(options); return [{ frameId: 0, result: 'filled' }]; }
    },
    permissions: { contains: async () => allowed, onRemoved: event() },
    runtime: {
      id: 'unit',
      onConnect: event(),
      connectNative: host => { assert.equal(host, hostName); return nativePort; }
    }
  };
  const port = {
    name: 'szcast-inline-menu',
    onMessage: event(),
    onDisconnect: event(),
    sender: { id: 'unit', tab, frameId, url: senderURL },
    postMessage(message) { sentToPage.push(JSON.parse(JSON.stringify(message))); },
    disconnect() { this.closed = true; }
  };
  vm.runInNewContext(fill + '\n' + automatic, { [namespace]: api, URL, crypto, setTimeout, clearTimeout });
  api.runtime.onConnect.emit(port);
  const send = async (msg, waits = 3) => {
    port.onMessage.emit(msg);
    for (let i = 0; i < waits; i++) await settle();
  };
  return { api, tab, port, nativePort, sentToPage, nativeSent, executed, win, send };
}

for (const namespace of ['chrome', 'browser']) {
  test(namespace + ': inline unlocked menu lists choices and fills chosen login without leaking credentials', async () => {
    const p = inlineSession({ namespace });
    await p.send({ type: 'open' });
    assert.equal(p.nativeSent.length, 1);
    assert.equal(p.nativeSent[0].action, 'inline');
    assert.equal(p.nativeSent[0].hostname, 'news.example.org');
    assert.deepEqual(p.sentToPage, [{
      type: 'choices', hostname: 'news.example.org',
      labels: ['Work · alice@example.org', 'Personal · bob@example.org'],
      sources: ['keesz', 'keesz'],
      reprompt: [false, false],
      lockedVaults: [],
      unlockableVaults: []
    }]);
    assert.equal(p.executed.length, 0);

    await p.send({ type: 'choose', index: 1 });
    assert.equal(p.nativeSent[1].action, 'select');
    assert.equal(p.nativeSent[1].index, '1');
    assert.equal(p.executed.length, 1);
    assert.equal(p.executed[0].world, 'ISOLATED');
    assert.deepEqual(JSON.parse(JSON.stringify(p.executed[0].target)), { tabId: 3, frameIds: [0] });
    assert.deepEqual([...p.executed[0].args], ['https://news.example.org', 'bob@example.org', 'synthetic-test-value']);
    assert.deepEqual(p.sentToPage.at(-1), { type: 'done', outcome: 'filled' });
    assert.equal(JSON.stringify(p.sentToPage).includes('synthetic-test-value'), false);
    assert.equal(p.port.closed, true);
  });
}

test('inline locked menu shows Touch ID unlock, survives focus flicker during biometric prompt, then fills selection', async () => {
  const p = inlineSession({ initialStatus: 'locked', canUnlock: true });
  await p.send({ type: 'open' });
  assert.deepEqual(p.sentToPage, [{
    type: 'locked', hostname: 'news.example.org', canUnlock: true, lockedVaults: [], unlockableVaults: []
  }]);
  assert.equal(p.nativeSent.length, 1);

  // macOS Touch ID sheet temporarily unfocuses the browser window while unlocking.
  p.win.focused = false;
  await p.send({ type: 'unlock' });
  assert.equal(p.nativeSent[1].action, 'unlock');
  assert.deepEqual(p.sentToPage.at(-1), {
    type: 'choices', hostname: 'news.example.org', labels: ['Work · alice@example.org'],
    sources: ['keesz'], reprompt: [false], lockedVaults: [], unlockableVaults: []
  });
  assert.equal(p.executed.length, 0);

  // Selection still refuses to fill while unfocused.
  await p.send({ type: 'choose', index: 0 });
  assert.equal(p.executed.length, 0);
  assert.equal(p.port.closed, true);

  // With focus restored, choosing index 0 fills cleanly.
  const p2 = inlineSession({ initialStatus: 'locked', canUnlock: true });
  await p2.send({ type: 'open' });
  await p2.send({ type: 'unlock' });
  await p2.send({ type: 'choose', index: 0 });
  assert.equal(p2.executed.length, 1);
  assert.deepEqual(p2.sentToPage.at(-1), { type: 'done', outcome: 'filled' });
});

test('inline mixed-state unlocks Bitwarden from choices, handles reprompt focus recovery, and rejects invalid vaults', async () => {
  const p = inlineSession({
    labels: ['KeeSZ · k@example.org'],
    sources: ['keesz'],
    reprompt: [false],
    lockedVaults: ['bitwarden'],
    unlockableVaults: ['bitwarden'],
    onUnlockResponse: copy => ({
      version: '2', requestID: copy.requestID, status: 'choices', count: '2',
      labels: ['KeeSZ · k@example.org', 'Bank · bw@example.org'],
      sources: ['keesz', 'bitwarden'],
      reprompt: [false, true]
    }),
    onRedeem: () => {
      // Simulate brief Touch ID sheet focus lag; restore focus shortly after.
      p.win.focused = false;
      setTimeout(() => { p.win.focused = true; }, 120);
    },
    creds: { username: 'bw@example.org', password: 'synthetic-bw-value' }
  });
  await p.send({ type: 'open' });
  assert.deepEqual(p.sentToPage[0].unlockableVaults, ['bitwarden']);

  await p.send({ type: 'unlock', vault: 'bitwarden' });
  assert.equal(p.nativeSent[1].action, 'unlock');
  assert.equal(p.nativeSent[1].vault, 'bitwarden');
  assert.deepEqual(p.sentToPage.at(-1).sources, ['keesz', 'bitwarden']);
  assert.deepEqual(p.sentToPage.at(-1).reprompt, [false, true]);

  await p.send({ type: 'choose', index: 1 });
  await new Promise(resolve => setTimeout(resolve, 260));
  await settle();
  assert.equal(p.executed.length, 1);
  assert.deepEqual([...p.executed[0].args], ['https://news.example.org', 'bw@example.org', 'synthetic-bw-value']);
  assert.deepEqual(p.sentToPage.at(-1), { type: 'done', outcome: 'filled' });
  assert.equal(JSON.stringify(p.sentToPage).includes('synthetic-bw-value'), false);

  // Invalid vault name closes without forwarding to native host.
  const bad = inlineSession({ initialStatus: 'locked', lockedVaults: ['bitwarden'], unlockableVaults: ['bitwarden'] });
  await bad.send({ type: 'open' });
  await bad.send({ type: 'unlock', vault: 'safari' });
  assert.equal(bad.port.closed, true);
  assert.equal(bad.nativeSent.length, 1);

  // Two locked vaults can both be unlocked sequentially in one session.
  let unlockCount = 0;
  const both = inlineSession({
    initialStatus: 'locked',
    lockedVaults: ['keesz', 'bitwarden'],
    unlockableVaults: ['keesz', 'bitwarden'],
    onUnlockResponse: copy => {
      unlockCount += 1;
      if (unlockCount === 1) {
        return {
          version: '2', requestID: copy.requestID, status: 'locked', canUnlock: true,
          lockedVaults: ['bitwarden'], unlockableVaults: ['bitwarden']
        };
      }
      return {
        version: '2', requestID: copy.requestID, status: 'choices', count: '1',
        labels: ['Vault · bw@example.org'], sources: ['bitwarden'], reprompt: [false]
      };
    }
  });
  await both.send({ type: 'open' });
  await both.send({ type: 'unlock', vault: 'keesz' });
  assert.deepEqual(both.sentToPage.at(-1).unlockableVaults, ['bitwarden']);
  await both.send({ type: 'unlock', vault: 'bitwarden' });
  assert.deepEqual(both.sentToPage.at(-1).sources, ['bitwarden']);
});

test('inline menu forwards reprompt-cancelled without filling', async () => {
  const p = inlineSession({
    labels: ['Bank · bw@example.org'],
    sources: ['bitwarden'],
    reprompt: [true],
    redeemStatus: 'reprompt-cancelled'
  });
  await p.send({ type: 'open' });
  await p.send({ type: 'choose', index: 0 });
  assert.equal(p.executed.length, 0);
  assert.deepEqual(p.sentToPage.at(-1), { type: 'done', outcome: 'reprompt-cancelled' });
  assert.equal(p.port.closed, true);
});

for (const [reason, params] of Object.entries({
  subframe: { frameId: 1 }, private: { patch: { incognito: true } },
  disabled: { registered: false }, denied: { allowed: false }, stale: { senderURL: 'https://other.example' },
  inactive: { patch: { active: false } }, otherPort: { patch: { url: 'https://news.example.org:8443' },
    senderURL: 'https://news.example.org:8443' }
})) {
  test('inline menu skips ' + reason, async () => {
    const p = inlineSession(params);
    await p.send({ type: 'open' });
    assert.equal(p.port.closed, true);
    assert.deepEqual(p.nativeSent, []);
    assert.deepEqual(p.executed, []);
  });
}

for (const [reason, act] of Object.entries({
  revoked: p => p.api.permissions.onRemoved.emit(),
  navigation: p => p.api.tabs.onUpdated.emit(3, { status: 'loading' }),
  background: p => { p.win.focused = false; },
  switched: p => p.api.tabs.onActivated.emit({ tabId: 6, windowId: 7 }),
  disconnected: p => p.port.onDisconnect.emit(),
  newURL: p => { p.tab.url += '#new'; }
})) {
  test('inline autofill cancelled on ' + reason, async () => {
    const p = inlineSession();
    await p.send({ type: 'open' });
    act(p);
    await p.send({ type: 'choose', index: 0 });
    assert.equal(p.port.closed, true);
    assert.equal(p.executed.length, 0);
    assert.equal(p.nativeSent.length, 1);
  });
}

test('inline menu forwards no-matches and provider-unavailable cleanly without filling', async () => {
  for (const status of ['no-matches', 'provider-unavailable']) {
    const p = inlineSession({ initialStatus: status });
    await p.send({ type: 'open' });
    assert.equal(p.port.closed, true);
    assert.deepEqual(p.sentToPage, [{ type: status, hostname: 'news.example.org' }]);
    assert.equal(p.executed.length, 0);
  }
});

test('inline UI uses closed Shadow DOM, ignores untrusted events, and handles keyboard selection', () => {
  const picked = [];
  const unlocks = [];
  let shadowMode;
  function makeNode(tag) {
    const listeners = new Map();
    const node = {
      tagName: tag,
      style: { cssText: '' },
      children: [],
      attributes: new Map(),
      hidden: false,
      textContent: '',
      get firstChild() { return this.children[0] ?? null; },
      appendChild(child) { child.parentNode = this; this.children.push(child); return child; },
      append(...nodes) { nodes.forEach(n => this.appendChild(n)); },
      removeChild(child) { this.children = this.children.filter(c => c !== child); child.parentNode = null; },
      setAttribute(k, v) { this.attributes.set(k, String(v)); },
      getAttribute(k) { return this.attributes.get(k); },
      addEventListener(type, fn) { listeners.set(type, fn); },
      fire(type, event) { listeners.get(type)?.(event); },
      getBoundingClientRect() { return { left: 20, top: 40, right: 260, bottom: 72, width: 240, height: 32 }; },
      attachShadow(opts) { shadowMode = opts.mode; return makeNode('#shadow-root'); }
    };
    return node;
  }
  const docEl = makeNode('html');
  const document = {
    documentElement: docEl,
    createElement: makeNode,
    createElementNS: (_, tag) => makeNode(tag),
    createTextNode: text => ({ textContent: text })
  };
  const ui = vm.runInNewContext(
    inlineSource + '\ncreateInlineAutofill(hooks)',
    {
      document, innerWidth: 1000, innerHeight: 800,
      hooks: { onBadgeClick() {}, onUnlock: v => unlocks.push(v), onChoose: i => picked.push(i), onDismiss() {} }
    }
  );
  assert.equal(shadowMode, 'closed');
  const anchor = { isConnected: true, getBoundingClientRect: () => ({ left: 20, top: 40, right: 260, bottom: 72, width: 240, height: 32 }) };
  ui.setAnchor(anchor);
  ui.show({
    kind: 'locked', hostname: 'news.example.org', canUnlock: true,
    lockedVaults: ['keesz', 'bitwarden'], unlockableVaults: ['keesz', 'bitwarden']
  });
  assert.equal(ui.isOpen(), true);
  assert.equal(ui.moveSelection(1), true);
  assert.equal(ui.confirmSelection(), true);
  assert.deepEqual(unlocks, ['bitwarden']);

  ui.show({
    kind: 'choices', hostname: 'news.example.org',
    labels: ['Work · alice@example.org', 'Bank · bob@example.org'],
    sources: ['keesz', 'bitwarden'],
    reprompt: [false, true],
    unlockableVaults: ['bitwarden']
  });
  const shadow = docEl.children[0];
  assert.ok(shadow);
  assert.equal(ui.moveSelection(1), true);
  assert.equal(ui.confirmSelection(), true);
  assert.deepEqual(picked, [1]);
  assert.equal(ui.moveSelection(1), true);
  assert.equal(ui.confirmSelection(), true);
  assert.deepEqual(unlocks, ['bitwarden', 'bitwarden']);
  assert.equal(inlineSource.includes('innerHTML'), false);
  assert.equal(inlineSource.includes('isTrusted'), true);
});

test('locateLoginForm with requireInViewport: false survives overlays and scroll; strict mode stays strict', async () => {
  const formSource = await read('extension/form.js');
  const form = { method: 'post', action: 'https://news.example.org/signin', querySelector() { return null; } };
  const makeField = (type, top) => ({
    type, form, autocomplete: '', readOnly: false,
    matches: () => true, closest: () => null, checkVisibility: () => true,
    getBoundingClientRect: () => ({ left: 10, top, width: 180, height: 30 }),
    get value() { throw Error('Must not inspect field values'); }
  });
  const inputs = [makeField('email', -120), makeField('password', -60)];
  const window = { isSecureContext: true };
  window.top = window;
  const ctx = {
    window, URL, location: new URL(basic.url), innerWidth: 400, innerHeight: 500,
    document: {
      visibilityState: 'visible',
      querySelector: () => inputs[1],
      querySelectorAll: () => inputs,
      elementFromPoint: () => ({})
    }
  };
  assert.equal(vm.runInNewContext(formSource + '\ninspectForm(location.origin)', ctx), 'missing');
  assert.equal(vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin).status', ctx), 'missing');
  const relaxed = vm.runInNewContext(formSource + '\nlocateLoginForm(location.origin, { requireInViewport: false })', ctx);
  assert.equal(relaxed.status, 'eligible');
  assert.equal(relaxed.username, inputs[0]);
  assert.equal(relaxed.password, inputs[1]);
});

test('inline UI uses translate3d and restores badge visibility after scrolling back on screen', () => {
  let rect = { left: 20, top: 40, right: 260, bottom: 72, width: 240, height: 32 };
  const nodes = [];
  function makeNode(tag) {
    const node = {
      tagName: tag,
      style: { cssText: '', visibility: '', transform: '', width: '' },
      children: [],
      attributes: new Map(),
      hidden: false,
      textContent: '',
      get firstChild() { return this.children[0] ?? null; },
      appendChild(child) { child.parentNode = this; this.children.push(child); return child; },
      append(...items) { items.forEach(n => this.appendChild(n)); },
      removeChild(child) { this.children = this.children.filter(c => c !== child); child.parentNode = null; },
      setAttribute(k, v) { this.attributes.set(k, String(v)); },
      getAttribute(k) { return this.attributes.get(k); },
      addEventListener() {},
      getBoundingClientRect() { return { left: 0, top: 0, width: 248, height: 110 }; },
      attachShadow() { return makeNode('#shadow-root'); }
    };
    nodes.push(node);
    return node;
  }
  const docEl = makeNode('html');
  const document = {
    documentElement: docEl, createElement: makeNode,
    createElementNS: (_, tag) => makeNode(tag), createTextNode: text => ({ textContent: text })
  };
  const ui = vm.runInNewContext(
    inlineSource + '\ncreateInlineAutofill({ onBadgeClick() {}, onUnlock() {}, onChoose() {}, onDismiss() {} })',
    { document, innerWidth: 1000, innerHeight: 800 }
  );
  const anchor = { isConnected: true, getBoundingClientRect: () => rect };
  ui.setAnchor(anchor);
  const badge = nodes.find(n => n.tagName === 'button');
  assert.match(badge.style.transform, /^translate3d\(/);
  assert.equal(badge.style.visibility, 'visible');

  // Scroll field out of viewport: hidden visually, anchor preserved.
  rect = { left: 20, top: -80, right: 260, bottom: -48, width: 240, height: 32 };
  ui.reposition();
  assert.equal(badge.style.visibility, 'hidden');

  // Scroll back into viewport: badge returns immediately with updated translate3d.
  rect = { left: 20, top: 120, right: 260, bottom: 152, width: 240, height: 32 };
  ui.reposition();
  assert.equal(badge.style.visibility, 'visible');
  assert.equal(badge.style.transform, 'translate3d(232px,125px,0)');
});

test('popup shows source and Touch ID tags and autofills in isolated world on credentials reply', async () => {
  const { ui, port, checks, frames } = await popup('browser');
  await ui.check.onclick();
  port.respond({
    status: 'choices', count: '2',
    labels: ['Work · alice@example.org', 'Bank · bob@example.org'],
    sources: ['keesz', 'bitwarden'],
    reprompt: [false, true]
  });
  assert.deepEqual(
    ui.login.options.map(item => item.label),
    ['Work · alice@example.org (KeeSZ)', 'Bank · bob@example.org (Bitwarden · Touch ID)']);
  ui.login.value = '1';
  ui.login.onchange();
  await ui.select.onclick();
  const original = checks.length;
  const fillFrames = [{ frameId: 0, documentId: 'a', result: 'filled' }];
  const prevResult = frames[0].result;
  frames[0].result = 'eligible';
  // Swap executeScript result only after eligible('filling') checks inspectForm.
  let seenEligible = false;
  const origPush = checks.push.bind(checks);
  checks.push = item => {
    origPush(item);
    if (seenEligible) frames[0] = fillFrames[0];
    else seenEligible = true;
  };
  void original;
  void prevResult;
  port.respond({ status: 'credentials', username: 'bob@example.org', password: 'synthetic-password' });
  await settle();
  await settle();
  const fillCall = checks.at(-1);
  assert.equal(fillCall.world, 'ISOLATED');
  assert.deepEqual([...fillCall.args], ['https://news.example.org', 'bob@example.org', 'synthetic-password']);
  assert.match(ui.status.textContent, /Nothing was submitted/);

  const cancelled = await popup('browser');
  await cancelled.ui.check.onclick();
  cancelled.port.respond({
    status: 'choices', count: '1', labels: ['Bank · bob@example.org'],
    sources: ['bitwarden'], reprompt: [true]
  });
  cancelled.ui.login.value = '0';
  cancelled.ui.login.onchange();
  await cancelled.ui.select.onclick();
  cancelled.port.respond({ status: 'reprompt-cancelled' });
  assert.match(cancelled.ui.status.textContent, /Touch ID confirmation was cancelled/);
});

test('fillLoginForm uses native setter, dispatches input/change, skips empties and never submits', () => {
  let submitted = false;
  const userEvents = [];
  const passEvents = [];
  const setterCalls = [];
  class FakeInput {
    constructor(type, events, value = '') {
      this.type = type;
      this.autocomplete = '';
      this.readOnly = false;
      this.form = form;
      this.events = events;
      this.focused = false;
      this.value = value;
    }
    matches() { return true; }
    closest() { return null; }
    checkVisibility() { return true; }
    getBoundingClientRect() { return { left: 10, top: 10, width: 100, height: 24 }; }
    focus() { this.focused = true; }
    dispatchEvent(event) { this.events.push(event.type + ':' + event.bubbles); }
  }
  Object.defineProperty(FakeInput.prototype, 'value', {
    configurable: true,
    get() { return this._val ?? ''; },
    set(v) { setterCalls.push([this.type, v]); this._val = v; }
  });
  const form = { method: 'post', action: 'https://news.example.org/login',
    querySelector: () => null, submit() { submitted = true; } };
  const user = new FakeInput('email', userEvents, 'keep@example.org');
  const pass = new FakeInput('password', passEvents);
  const window = { isSecureContext: true, innerWidth: 800, innerHeight: 600 };
  window.top = window;
  const document = {
    visibilityState: 'visible',
    querySelectorAll: () => [user, pass],
    elementFromPoint: (x, y) => (x === 60 && y === 22 ? user : pass)
  };
  user.getBoundingClientRect = () => ({ left: 10, top: 10, width: 100, height: 24 });
  pass.getBoundingClientRect = () => ({ left: 10, top: 50, width: 100, height: 24 });
  document.elementFromPoint = (x, y) => (y < 40 ? user : pass);
  const ctx = {
    window, document, HTMLInputElement: FakeInput, URL, Event: class {
      constructor(type, opts) { this.type = type; this.bubbles = Boolean(opts?.bubbles); }
    },
    location: { origin: 'https://news.example.org', href: 'https://news.example.org/login' },
    innerWidth: 800, innerHeight: 600
  };
  const outcome = vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', '', 'synthetic-pw')", ctx);
  assert.equal(outcome, 'filled');
  assert.equal(submitted, false);
  assert.equal(user.value, 'keep@example.org');
  assert.equal(pass.value, 'synthetic-pw');
  assert.deepEqual(passEvents, ['input:true', 'change:true']);
  assert.equal(userEvents.length, 0);
  const badOrigin = vm.runInNewContext(fill + "\nfillLoginForm('https://other.example.org', 'u', 'p')", ctx);
  assert.equal(badOrigin, 'changed');
});

test('Firefox registration pins the manifest ID; Chromium requires an explicit ID', () => {
  const firefox = registration(['--browser', 'firefox']);
  assert.equal(firefox.manifest.name, hostName);
  assert.deepEqual(firefox.manifest.allowed_extensions, [manifest.browser_specific_settings.gecko.id]);
  assert.equal(firefox.manifest.allowed_origins, undefined);
  for (const browser of ['chrome', 'chromium', 'brave', 'edge', 'opera', 'vivaldi']) {
    const entry = registration(['--browser', browser, '--id', id]);
    assert.deepEqual(entry.manifest.allowed_origins, ['chrome-extension://' + id + '/']);
    assert.equal(entry.manifest.allowed_extensions, undefined);
  }
  for (const args of [['--browser', 'chrome'], ['--browser', 'chrome', '--id', '*'], ['--browser', 'safari']]) {
    assert.throws(() => registration(args));
  }
});

test('preview never installs; explicit install is idempotent and refuses conflicts', async t => {
  const root = await mkdtemp(join(dirname(fileURLToPath(import.meta.url)), '.test-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const directory = join(root, 'NativeMessagingHosts');
  const config = registration(['--browser', 'chrome', '--directory', directory, '--id', id]);
  await install(config);
  await assert.rejects(access(directory), { code: 'ENOENT' });
  config.apply = true;
  config.manifest.path = join(root, 'fixture');
  await assert.rejects(install(config), { code: 'ENOENT' });
  await writeFile(config.manifest.path, '', { mode: 0o700 });
  await install(config);
  await install(config);
  assert.deepEqual(JSON.parse(await readFile(config.file, 'utf8')), config.manifest);
  await writeFile(config.file, 'keep');
  await assert.rejects(install(config), /different registration/);
  assert.equal(await readFile(config.file, 'utf8'), 'keep');
});

test('packageExtension builds a clean root-level zip and validates manifest', async t => {
  const root = await mkdtemp(join(dirname(fileURLToPath(import.meta.url)), '.test-pack-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const sourceDir = join(root, 'extension');
  const outDir = join(root, 'out');
  await cp(join(dirname(fileURLToPath(import.meta.url)), 'extension'), sourceDir, { recursive: true });
  await writeFile(join(sourceDir, '.DS_Store'), 'junk');

  const result = await packageExtension({ sourceDir, outDir });
  assert.equal(result.id, manifest.browser_specific_settings.gecko.id);
  assert.equal(result.version, manifest.version);
  assert.equal(result.outputPath, join(outDir, `szcast-browser-link-${manifest.version}.zip`));
  const { stdout } = await run('/usr/bin/unzip', ['-Z1', result.outputPath]);
  assert.deepEqual(stdout.trim().split('\n').sort(), [...extensionFiles].sort());
  const { stdout: packagedManifestText } = await run('/usr/bin/unzip', ['-p', result.outputPath, 'manifest.json']);
  const packagedManifest = JSON.parse(packagedManifestText);
  assert.equal(packagedManifest.background.service_worker, undefined);
  assert.deepEqual(packagedManifest.background.scripts, ['fill.js', 'automatic.js']);
  assert.equal(packagedManifest.browser_specific_settings.gecko.strict_min_version, '142.0');
  const expectedHash = createHash('sha256').update(await readFile(result.outputPath)).digest('hex');
  assert.equal(result.sha256, expectedHash);

  assert.throws(() => validateManifest({ ...manifest, version: '1.2.0-beta' }));
  assert.throws(() => validateManifest({
    ...manifest,
    browser_specific_settings: { gecko: { ...manifest.browser_specific_settings.gecko, id: 'other@example.org' } }
  }));
  assert.throws(() => validateManifest({
    ...manifest,
    browser_specific_settings: { gecko: { id: manifest.browser_specific_settings.gecko.id, strict_min_version: '142.0' } }
  }));
  assert.throws(() => validateManifest({
    ...manifest,
    browser_specific_settings: { ...manifest.browser_specific_settings, gecko: { ...manifest.browser_specific_settings.gecko, strict_min_version: '140.0' } }
  }));

  await writeFile(join(sourceDir, 'extra.js'), '// stray');
  await assert.rejects(packageExtension({ sourceDir, outDir }), /must contain exactly/);
  await rm(join(sourceDir, 'extra.js'));
  await rm(join(sourceDir, 'watch.js'));
  await symlink(join(sourceDir, 'form.js'), join(sourceDir, 'watch.js'));
  await assert.rejects(packageExtension({ sourceDir, outDir }), /regular file/);
});

const optIn = await read('extension/opt-in.js');
function backgroundLifecycle({ allowed = false, scripts = [] } = {}) {
  const state = { allowed, scripts: [...scripts], calls: [] };
  const api = {
    tabs: { get: async () => basic, onActivated: event(), onUpdated: event(), onRemoved: event() },
    windows: { get: async () => ({ focused: true }) },
    scripting: {
      getRegisteredContentScripts: async () => [...state.scripts],
      registerContentScripts: async list => {
        state.calls.push(['register', list]);
        state.scripts.push(...list);
      },
      unregisterContentScripts: async filter => {
        state.calls.push(['unregister', filter]);
        state.scripts = state.scripts.filter(item => !filter.ids.includes(item.id));
      }
    },
    permissions: {
      contains: async () => state.allowed,
      remove: async () => { state.calls.push(['remove']); state.allowed = false; },
      onAdded: event(),
      onRemoved: event()
    },
    runtime: {
      id: 'unit',
      onConnect: event(),
      onInstalled: event(),
      onStartup: event(),
      onMessage: event(),
      sendNativeMessage: async () => ({ status: 'skipped' })
    }
  };
  vm.runInNewContext(automatic, { browser: api, URL, setTimeout, clearTimeout });
  return { api, state };
}

test('background registers szcast-site-check on permissions.onAdded and self-heals on load', async () => {
  const grantedLater = backgroundLifecycle({ allowed: false, scripts: [] });
  await settle();
  assert.equal(grantedLater.state.scripts.length, 0);
  grantedLater.state.allowed = true;
  grantedLater.api.permissions.onAdded.emit({ origins: ['https://*/*'] });
  await settle();
  await settle();
  assert.equal(grantedLater.state.scripts.length, 1);
  assert.equal(grantedLater.state.scripts[0].id, 'szcast-site-check');
  assert.deepEqual([...grantedLater.state.scripts[0].js], ['form.js', 'inline.js', 'watch.js']);

  // Serialized duplicate events only register once.
  grantedLater.api.runtime.onInstalled.emit();
  grantedLater.api.runtime.onStartup.emit();
  await settle();
  await settle();
  assert.equal(grantedLater.state.calls.filter(([kind]) => kind === 'register').length, 1);

  const heal = backgroundLifecycle({ allowed: true, scripts: [] });
  await settle();
  await settle();
  assert.equal(heal.state.scripts.length, 1);

  heal.state.allowed = false;
  heal.api.permissions.onRemoved.emit({ origins: ['https://*/*'] });
  await settle();
  await settle();
  assert.equal(heal.state.scripts.length, 0);
});

test('background message handler accepts extension callers only and rejects content scripts', async () => {
  const bg = backgroundLifecycle({ allowed: true, scripts: [] });
  await settle();
  await settle();
  bg.state.calls.length = 0;

  let response;
  const fromTab = bg.api.runtime.onMessage.emit;
  const listeners = [];
  const api = bg.api;
  api.runtime.onMessage = { addListener: fn => listeners.push(fn) };
  vm.runInNewContext(automatic, { browser: api, URL, setTimeout, clearTimeout });
  const listener = listeners[0];
  assert.equal(listener({ type: 'szcast-disable-site-check' }, { id: 'unit', tab: { id: 3 } }, r => { response = r; }), undefined);
  assert.equal(listener({ type: 'szcast-disable-site-check' }, { id: 'other' }, r => { response = r; }), undefined);
  assert.equal(bg.state.allowed, true);
  assert.equal(typeof fromTab, 'function');

  await new Promise(resolve => {
    assert.equal(listener({ type: 'szcast-disable-site-check' }, { id: 'unit' }, r => { response = r; resolve(); }), true);
  });
  assert.deepEqual(JSON.parse(JSON.stringify(response)), { enabled: false });
  assert.equal(bg.state.allowed, false);
  assert.equal(bg.state.scripts.length, 0);
});

test('opt-in delegates script registration and removal to background script', async () => {
  const toggle = { checked: false, disabled: true };
  const result = { textContent: '' };
  const sent = [];
  const state = { allowed: false, scripts: [] };
  const api = {
    scripting: {
      getRegisteredContentScripts: async () => [...state.scripts],
      registerContentScripts: async () => { throw new Error('popup must not register directly'); },
      unregisterContentScripts: async () => { throw new Error('popup must not unregister directly'); }
    },
    permissions: {
      contains: async () => state.allowed,
      request: async () => { state.allowed = true; return true; },
      remove: async () => { throw new Error('popup must not remove directly'); }
    },
    runtime: {
      sendMessage: async message => {
        sent.push(message.type);
        if (message.type === 'szcast-sync-site-check') {
          state.scripts = [{ id: 'szcast-site-check' }];
          return { enabled: true };
        }
        state.allowed = false;
        state.scripts = [];
        return { enabled: false };
      }
    }
  };
  vm.runInNewContext(optIn, {
    browser: api,
    document: { getElementById: key => key === 'automatic' ? toggle : result }
  });
  await settle();
  assert.equal(toggle.disabled, false);
  assert.equal(toggle.checked, false);

  toggle.checked = true;
  await toggle.onchange();
  assert.deepEqual(sent, ['szcast-sync-site-check']);
  assert.equal(toggle.checked, true);
  assert.equal(result.textContent, 'Enabled. Reload already open pages.');

  toggle.checked = false;
  await toggle.onchange();
  assert.deepEqual(sent, ['szcast-sync-site-check', 'szcast-disable-site-check']);
  assert.equal(toggle.checked, false);
});

test('fillLoginForm stops mid-fill on DOM/action/type/origin mutation and rejects baseURI or external formaction', async () => {
  const formSource = await read('extension/form.js');
  function scenario({ action = 'https://news.example.org/login', formId = null, baseURI, externalButtons = [],
                      onUserFocus, onUserInput, onUserChange, onPassFocus } = {}) {
    let formAction = action;
    let extraButtons = [];
    const form = {
      id: formId,
      getAttribute(name) {
        if (name === 'action') return formAction;
        if (name === 'id') return formId;
        return null;
      },
      querySelectorAll: selector => selector === '[formaction]' ? extraButtons : []
    };
    class FakeInput {
      constructor(type, top, hooks) {
        this.type = type;
        this.autocomplete = '';
        this.readOnly = false;
        this.isConnected = true;
        this.form = form;
        this.top = top;
        this.hooks = hooks;
        this.events = [];
        this._val = '';
      }
      matches() { return true; }
      closest() { return null; }
      checkVisibility() { return true; }
      getAttribute() { return null; }
      getBoundingClientRect() { return { left: 10, top: this.top, width: 120, height: 28 }; }
      focus() { this.hooks.onFocus?.(); }
      dispatchEvent(ev) {
        this.events.push(ev.type);
        if (ev.type === 'input') this.hooks.onInput?.();
        if (ev.type === 'change') this.hooks.onChange?.();
      }
    }
    Object.defineProperty(FakeInput.prototype, 'value', {
      configurable: true,
      get() { return this._val; },
      set(v) { this._val = v; }
    });
    const user = new FakeInput('email', 10, {
      onFocus: () => onUserFocus?.(ctx),
      onInput: () => onUserInput?.(ctx),
      onChange: () => onUserChange?.(ctx)
    });
    const pass = new FakeInput('password', 60, {
      onFocus: () => onPassFocus?.(ctx)
    });
    const window = { isSecureContext: true };
    window.top = window;
    const document = {
      visibilityState: 'visible',
      baseURI,
      querySelectorAll: selector => {
        if (selector === 'input') return [user, pass];
        if (selector.includes('formaction')) return externalButtons;
        return [];
      },
      elementFromPoint: (_, y) => y < 50 ? user : pass
    };
    const location = { origin: 'https://news.example.org', href: 'https://news.example.org/login' };
    const ctx = {
      window, document, location, HTMLInputElement: FakeInput, URL,
      Event: class { constructor(type, opts) { this.type = type; this.bubbles = Boolean(opts?.bubbles); } },
      innerWidth: 800, innerHeight: 600,
      user, pass, form,
      setFormAction(next) { formAction = next; },
      addFormActionButton(url) { extraButtons.push({ getAttribute: k => k === 'formaction' ? url : null }); }
    };
    return ctx;
  }

  // 1. Cross-origin action set during username focus aborts before writing either field.
  const s1 = scenario({ onUserFocus: c => c.setFormAction('https://evil.example.org/steal') });
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s1), 'changed');
  assert.equal(s1.user.value, '');
  assert.equal(s1.pass.value, '');

  // 2. Password type flipped to text during username input aborts before writing password.
  const s2 = scenario({ onUserInput: c => { c.pass.type = 'text'; } });
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s2), 'changed');
  assert.equal(s2.pass.value, '');

  // 3. Password disconnected during username change aborts before writing password.
  const s3 = scenario({ onUserChange: c => { c.pass.isConnected = false; } });
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s3), 'changed');
  assert.equal(s3.pass.value, '');

  // 4. Cross-origin formaction button injected during password focus aborts before writing password.
  const s4 = scenario({ onPassFocus: c => c.addFormActionButton('https://evil.example.org/grab') });
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s4), 'changed');
  assert.equal(s4.pass.value, '');

  // 5. Origin or visibility change during username focus aborts completely.
  const s5 = scenario({ onUserFocus: c => { c.document.visibilityState = 'hidden'; } });
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s5), 'changed');
  assert.equal(s5.user.value, '');
  assert.equal(s5.pass.value, '');

  // 6. <base href="https://evil.example.org/"> hijacking relative action="/login".
  const s6 = scenario({ action: '/login', baseURI: 'https://evil.example.org/' });
  assert.equal(vm.runInNewContext(formSource + "\ninspectForm('https://news.example.org')", s6), 'unsupported');
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s6), 'unsupported');

  // 7. External <button form="signin" formaction="https://evil.example.org/">.
  const s7 = scenario({
    formId: 'signin',
    externalButtons: [{ getAttribute: k => k === 'formaction' ? 'https://evil.example.org/ext' : null }]
  });
  assert.equal(vm.runInNewContext(formSource + "\ninspectForm('https://news.example.org')", s7), 'unsupported');
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s7), 'unsupported');

  // 8. Normal SPA handler that leaves fields intact still fills cleanly.
  const s8 = scenario({ onUserInput: c => { c.pass.autocomplete = 'current-password'; } });
  assert.equal(vm.runInNewContext(fill + "\nfillLoginForm('https://news.example.org', 'u', 'p')", s8), 'filled');
  assert.equal(s8.user.value, 'u');
  assert.equal(s8.pass.value, 'p');
});

test('watch.js preserves terminal inline messages when background disconnects immediately', async () => {
  const watchSource = await readFile(new URL('./extension/watch.js', import.meta.url), 'utf8');
  for (const terminal of [
    { message: { type: 'provider-unavailable', hostname: 'login.example.org' }, expectedKind: 'unavailable' },
    { message: { type: 'no-matches', hostname: 'login.example.org' }, expectedKind: 'no-matches' },
    { message: { type: 'done', outcome: 'reprompt-cancelled', hostname: 'login.example.org' }, expectedKind: 'error' }
  ]) {
    const shown = [];
    let hiddenCount = 0;
    let badgeClick = null;
    let portListeners = { message: [], disconnect: [] };
    const docListeners = new Map();
    const user = { tagName: 'INPUT', type: 'text', isConnected: true, readOnly: false, matches: () => true };
    const pass = { tagName: 'INPUT', type: 'password', isConnected: true, readOnly: false, matches: () => true };
    const ctx = {
      Date,
      isSecureContext: true,
      location: { protocol: 'https:', port: '', username: '', password: '', hostname: 'login.example.org', origin: 'https://login.example.org' },
      document: {
        hidden: false,
        activeElement: user,
        documentElement: {},
        addEventListener: (t, fn) => { docListeners.set(t, fn); }
      },
      MutationObserver: class { observe() {} disconnect() {} },
      setTimeout: fn => { fn(); return 1; },
      clearTimeout: () => {},
      requestAnimationFrame: fn => { fn(); return 1; },
      locateLoginForm: () => ({ status: 'eligible', username: user, password: pass }),
      createInlineAutofill: handlers => {
        badgeClick = handlers.onBadgeClick;
        return {
          setAnchor() {},
          reposition() {},
          containsTarget: () => false,
          isOpen: () => shown.length > 0 && hiddenCount === 0,
          show: state => { shown.push(state); },
          hide: () => { hiddenCount += 1; },
          hideAll: () => { hiddenCount += 1; }
        };
      },
      chrome: {
        extension: { inIncognitoContext: false },
        runtime: {
          connect: () => {
            portListeners = { message: [], disconnect: [] };
            return {
              onMessage: { addListener: fn => portListeners.message.push(fn) },
              onDisconnect: { addListener: fn => portListeners.disconnect.push(fn) },
              postMessage: msg => {
                if (msg.type === 'open') {
                  for (const fn of portListeners.message) fn(terminal.message);
                  for (const fn of portListeners.disconnect) fn();
                }
              },
              disconnect: () => {
                for (const fn of portListeners.disconnect) fn();
              }
            };
          }
        }
      }
    };
    ctx.window = ctx;
    ctx.window.top = ctx;
    ctx.window.addEventListener = () => {};
    vm.runInNewContext(watchSource, ctx);
    badgeClick();
    assert.equal(shown.at(-1)?.kind, terminal.expectedKind);
    assert.equal(hiddenCount, 0, terminal.expectedKind + ' must stay visible after port disconnect');
  }
});
