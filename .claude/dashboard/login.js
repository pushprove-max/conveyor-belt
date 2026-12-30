// SPDX-License-Identifier: Apache-2.0
// The login page (login.html, served at /login): the password, then, for a user with MFA on (the server answers
// 202), the code from their authenticator app or a recovery code, on the same page. A refused step shows the
// server's answer as text in the alert line and puts the focus back on the field to correct. Light or dark follows
// the system, as the Board does by default. On the Board's own machine with no login needed, it goes to the Board,
// except when ?next= opens a terminal page (/terminal, or / and /index.html with tab=terminal), where it stays on the form to start a named session.
// The password can be shown; the device name is asked for only once Trust this device is ticked, and a trusted device
// left unnamed is named from its browser and system ("Safari on iPhone"), so a user's devices can be told apart. The
// code step takes the app's code on the number keypad, or, through "Use a recovery code", a recovery code on the
// full keyboard.
(function () {
  'use strict';
  const byId = (id) => document.getElementById(id);
  const pw = byId('login-password'), code = byId('login-code'), err = byId('login-error'), pairView = byId('pair-view');
  const titleEl = byId('login-title'), machineEl = byId('login-machine');
  // Read #pair= into memory and immediately strip it via history.replaceState before backTo() or /me can reuse it.
  function readAndStripPairHash() {
    const rawHash = window.location.hash || '';
    if (!rawHash || rawHash === '#') return { code: '', cleanHash: '' };
    const params = new URLSearchParams(rawHash.slice(1));
    if (!params.has('pair')) return { code: '', cleanHash: rawHash };
    const rawCode = params.get('pair') || '';
    params.delete('pair');
    const rest = params.toString();
    const cleanHash = rest ? `#${rest}` : '';
    try {
      const cleanUrl = `${window.location.pathname || '/login'}${window.location.search || ''}${cleanHash}`;
      if (window.history && typeof window.history.replaceState === 'function') {
        window.history.replaceState(null, '', cleanUrl);
      }
    } catch { /* keep stripped hash in memory even when replaceState is unavailable */ }
    return { code: rawCode.replace(/[\s-]+/g, '').toUpperCase(), cleanHash };
  }
  const initialPair = readAndStripPairHash();
  const cleanHash = initialPair.cleanHash;
  let pairCode = initialPair.code;
  const pairQuery = new URLSearchParams(window.location.search).get('pair') === '1';
  // Where signing in goes: the Board address the server sent here from (?next=, its path and query, with the anchor the
  // browser kept), else the Board's start. Only a path of this server is taken: next is read as the browser reads it
  // (the URL parser drops a tab or a new line, and takes "\" as "/"), and kept only when it starts with "/" and stays
  // on this origin; the path and query the parser gives are what the browser goes to, and only when that path starts
  // with one "/" ("/..//host" parses to the path "//host", which the browser reads as another host).
  function backTo(search, hash, origin = window.location.origin) {
    const next = new URLSearchParams(search).get('next');
    let to;
    try { to = next && next[0] === '/' ? new URL(next, origin) : null; } catch { to = null; }
    const keep = to && to.origin === origin && !to.pathname.startsWith('//');
    return `${keep ? to.pathname + to.search : '/'}${hash || ''}`;
  }
  window.DASH_LOGIN = Object.freeze({ backTo });
  const back = () => backTo(window.location.search, cleanHash);
  // Signed in: on to the Board. What the Board keeps through a reload (app.js, KEPT_KEY: unsent answers, list lengths,
  // the filter) is in each tab's own sessionStorage, and is the last user's. A new login mark in localStorage, which
  // every tab of this browser reads, tells the Board in each tab, at its next start, to show none of it.
  function markSignedIn() {
    try { window.localStorage.setItem('conveyor-board-login', `${Date.now()}-${Math.random()}`); } catch (e) { /* the Board then shows nothing kept */ }
  }
  function signedIn() {
    markSignedIn();
    window.location.assign(back());
  }
  function say(text) { err.textContent = text; err.hidden = !text; }
  // The name a trusted device gets when none is typed, from the browser's user agent: "<browser> on <system>".
  function deviceName(ua) {
    const browser = /Edg(A|iOS)?\//.test(ua) ? 'Edge' : /Firefox\/|FxiOS\//.test(ua) ? 'Firefox' : /OPR\//.test(ua) ? 'Opera'
      : /Chrome\/|CriOS\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : 'Browser';
    const system = /iPhone/.test(ua) ? 'iPhone' : /iPad/.test(ua) ? 'iPad' : /Android/.test(ua) ? 'Android' : /CrOS/.test(ua) ? 'ChromeOS'
      : /Macintosh|Mac OS X/.test(ua) ? 'Mac' : /Windows/.test(ua) ? 'Windows' : /Linux/.test(ua) ? 'Linux' : '';
    return system ? `${browser} on ${system}` : browser;
  }
  const autoName = deviceName(navigator.userAgent || '');
  byId('login-label').placeholder = autoName;
  const trust = byId('login-trust'), labelRow = byId('login-label-row');
  trust.addEventListener('change', () => { labelRow.hidden = !trust.checked; });
  const show = byId('login-show'), secret = byId('login-secret');
  // The password in clear text (on) or masked (off). Each return to the password step masks it again.
  function clearText(on) {
    secret.type = on ? 'text' : 'password';
    show.textContent = on ? 'Hide' : 'Show';
    show.setAttribute('aria-label', `${on ? 'Hide' : 'Show'} password`);
  }
  show.addEventListener('click', () => clearText(secret.type === 'password'));
  let codeGen = 0; // incremented on every code-mode or step switch so an in-flight refusal cannot land on the other field
  // The code field: the app's 6-digit code on the number keypad, or a recovery code on the full keyboard.
  function recoveryMode(on) {
    codeGen += 1;
    const input = byId('login-code-input');
    input.inputMode = on ? 'text' : 'numeric';
    input.autocomplete = on ? 'off' : 'one-time-code';
    input.value = '';
    input.placeholder = on ? '0000-0000-0000-0000' : '000 000';
    byId('login-code-label').textContent = on ? 'Recovery code' : 'Authenticator code';
    byId('login-code-hint').textContent = on ? 'Enter one of your one-time recovery codes.'
      : 'Open your authenticator app and enter the 6-digit code for Conveyor Board.';
    byId('login-recovery').textContent = on ? 'Use a code from the app' : 'Use a recovery code';
    code.dataset.recovery = on ? 'on' : 'off';
  }
  // Which machine's Board this is, under its name: the machine's name from the address the page was opened at
  // (studio.local, or studio.example.com: "studio"), an address as it is, and "this machine" for the machine itself.
  // The page is shown before any login, so it says nothing the address bar does not.
  const host = window.location.hostname.replace(/^\[|\]$/g, '');
  const ip = /^[\d.]+$/.test(host) || host.includes(':');
  const machine = host === 'localhost' || host === '127.0.0.1' || host === '::1' ? 'this machine' : ip ? host : host.split('.')[0];
  byId('login-machine').textContent = machine ? `on ${machine}` : '';
  function post(body, form) {
    const go = form.querySelector('.login-go');
    go.disabled = true;
    return window.fetch('/login', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) })
      .then((r) => r.text().then((t) => ({ status: r.status, text: t.trim() })))
      .catch(() => ({ status: 0, text: 'The server did not answer. Try again.' }))
      .finally(() => { go.disabled = false; });
  }
  // The code step (on) names the user it signs in; the password step (off) has the password masked. The alert line
  // moves into the step on screen, above its Log in.
  function codeStep(on) {
    codeGen += 1;
    if (on) { recoveryMode(false); byId('login-as').textContent = byId('login-user').value; } else clearText(false);
    pw.hidden = on; code.hidden = !on;
    const step = on ? code : pw;
    step.insertBefore(err, step.querySelector(':scope > .login-go, :scope > .login-foot'));
    DASH_FOCUS.focusInto(byId(on ? 'login-code-input' : 'login-secret'));
  }
  pw.addEventListener('submit', (e) => {
    e.preventDefault();
    const user = byId('login-user');
    if (!user.value || !secret.value) { say('Enter your user name and password.'); DASH_FOCUS.focusInto(user.value ? secret : user); return; }
    const label = byId('login-label').value.trim();
    post({ user: user.value, password: secret.value, trust: trust.checked, label: trust.checked ? label || autoName : '' }, pw).then((r) => {
      if (r.status === 200) { signedIn(); return; }
      secret.value = '';
      if (r.status === 202) { say(''); codeStep(true); return; }
      say(r.text || `The server answered ${r.status}.`); DASH_FOCUS.focusInto(secret);
    });
  });
  code.addEventListener('submit', (e) => {
    e.preventDefault();
    const input = byId('login-code-input');
    // The field shows the app's code as two groups ("000 000"), so a code typed that way is sent without its spaces.
    const typed = input.value.replace(/\s+/g, '');
    if (!typed) { say('Enter the code.'); DASH_FOCUS.focusInto(input); return; }
    const gen = codeGen;
    post({ code: typed }, code).then((r) => {
      if (r.status === 200) { signedIn(); return; }
      // The code step is gone (expired, or the password changed): back to the password.
      if (r.status === 401 && /log in again/.test(r.text)) {
        if (!code.hidden) { input.value = ''; say(r.text); codeStep(false); }
        return;
      }
      if (gen !== codeGen) return;
      input.value = '';
      say(r.text || `The server answered ${r.status}.`);
      DASH_FOCUS.focusInto(input);
    });
  });
  byId('login-back').addEventListener('click', () => { say(''); codeStep(false); });
  // The press takes the focus to the button; it goes back to the field, so a phone opens the keyboard it now asks for.
  // The refusal of the other kind of code goes: it is not about the empty field now shown.
  byId('login-recovery').addEventListener('click', () => {
    say('');
    recoveryMode(code.dataset.recovery !== 'on');
    DASH_FOCUS.focusInto(byId('login-code-input'));
  });
  // A browser the server already lets in (GET /me names a user: a trusted device, a live session, or "this device"
  // on the machine the Board runs on) goes straight to the Board. For /terminal (or / and /index.html with
  // tab=terminal), stay on the form so a pp_device-only or loopback browser can start a fresh pp_session without
  // revoking pp_device.
  const ua = navigator.userAgent || '';
  const isIPad = /iPad/.test(ua) || (/Macintosh/.test(ua) && (navigator.maxTouchPoints || 0) > 1);
  const isIOS = /iPhone|iPod/.test(ua) || isIPad;
  const isStandalone = Boolean(navigator.standalone === true
    || (typeof window.matchMedia === 'function' && window.matchMedia('(display-mode: standalone)').matches));
  const pairHost = host === 'localhost' || host === '127.0.0.1' || host === '::1' ? 'this machine' : host;
  const LAYOUT_STORE_KEY = 'conveyor-board-layout-2';
  const push = () => window.CT_PUSH;
  const cleanPairCode = (s) => String(s || '').replace(/[\s-]+/g, '').toUpperCase();
  // Format an 8-character pairing code as XXXX-XXXX (matches ct-account.js formatPairCode).
  const formatPairCode = (s) => { const c = cleanPairCode(s); return c.length === 8 ? `${c.slice(0, 4)}-${c.slice(4)}` : c; };
  function el(tag, cls, text) {
    const node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text !== undefined) node.textContent = text;
    return node;
  }
  function setHead(title, subtitle) {
    titleEl.textContent = title;
    machineEl.textContent = subtitle;
  }
  function showPair(state, ...nodes) {
    pw.hidden = true;
    code.hidden = true;
    pairView.hidden = false;
    pairView.dataset.state = state;
    pairView.replaceChildren(...nodes);
  }
  function showPassword() {
    pairCode = '';
    pairView.hidden = true;
    pairView.replaceChildren();
    delete pairView.dataset.state;
    setHead('Conveyor Board', machine ? `on ${machine}` : '');
    say('');
    codeStep(false);
  }
  function pairStepItem(num, title, ...descParts) {
    const item = el('div', 'pair-step-item');
    const body = el('div', 'pair-step-body');
    const desc = el('p', 'pair-step-desc');
    desc.append(...descParts);
    body.append(el('span', 'pair-step-title', title), desc);
    item.append(el('span', 'pair-step-num', String(num)), body);
    return item;
  }
  async function enablePush(btn, statusEl) {
    const fail = (msg) => {
      statusEl.textContent = msg;
      statusEl.hidden = false;
      btn.disabled = false;
    };
    btn.disabled = true;
    statusEl.hidden = true;
    if (window.Notification && typeof window.Notification.requestPermission === 'function') {
      let perm;
      try { perm = await window.Notification.requestPermission(); } catch (e) { fail(`Notification permission failed: ${e?.message || 'request failed'}`); return; }
      if (perm !== 'granted') {
        fail(perm === 'denied' ? 'Notifications are blocked in your browser settings.' : 'Notification permission was not granted.');
        return;
      }
    } else if (window.Notification && window.Notification.permission === 'denied') {
      fail('Notifications are blocked in your browser settings.');
      return;
    }
    const key = push().keyBytes() || await push().loadPushKey();
    if (!key) {
      fail(`Could not read push key from the Board: ${push().keyError() || 'unavailable'}`);
      return;
    }
    let sub;
    try {
      sub = await window.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
    } catch (e) { fail(`Could not subscribe to push notifications: ${e?.message || 'subscribe failed'}`); return; }
    const json = typeof sub?.toJSON === 'function' ? sub.toJSON() : null;
    if (!json?.endpoint || !json?.keys) {
      fail('Could not subscribe to push notifications: browser returned an invalid subscription.');
      return;
    }
    const prefs = { enabled: true, sound: false, events: { needs: true, suite: true, idle: false, terminal: false } };
    try {
      const reply = await push().post('/api/push/subscribe', { endpoint: json.endpoint, keys: json.keys, prefs });
      if (!reply.ok) {
        fail(`Could not save push subscription on the Board: ${push().replyReason(reply)}`);
        return;
      }
    } catch (e) { fail(`Could not save push subscription on the Board: ${e?.message || 'request failed'}`); return; }
    try {
      const raw = window.localStorage.getItem(LAYOUT_STORE_KEY);
      const layout = raw ? JSON.parse(raw) : {};
      if (!layout || typeof layout !== 'object' || Array.isArray(layout)) throw new Error('Invalid Board layout.');
      layout.notify = prefs;
      window.localStorage.setItem(LAYOUT_STORE_KEY, JSON.stringify(layout));
    } catch (e) {
      statusEl.textContent = `Push notifications enabled on the Board, but could not save browser preferences: ${e?.message || 'storage failed'}`;
      statusEl.hidden = false;
      btn.textContent = 'Push notifications enabled';
      return;
    }
    statusEl.textContent = 'Push notifications enabled.';
    statusEl.hidden = false;
    btn.textContent = 'Push notifications enabled';
  }
  function renderConnected() {
    setHead('Conveyor Board', pairHost ? `on ${pairHost}` : '');
    const card = el('div', 'pair-card pair-card-center');
    const chip = el('span', 'pair-chip-ok', '● Connected');
    chip.id = 'pair-connected-chip';
    const desc = el('p', 'pair-step-desc');
    const deviceText = isIOS ? (isIPad ? 'This iPad' : 'This iPhone') : 'This device';
    desc.append(`${deviceText} is now a trusted device on `, el('span', 'pair-mono', pairHost || 'this machine'), '. You can revoke it any time in Account & Security.');
    const status = el('p', 'pair-status');
    status.id = 'pair-push-status';
    status.setAttribute('role', 'status');
    status.hidden = true;
    const actions = el('div', 'pair-actions pair-wide');
    const canPush = push().hasPushManager();
    if (canPush) {
      const pushBtn = el('button', 'btn btn-primary pair-wide', 'Enable push notifications');
      pushBtn.type = 'button';
      pushBtn.id = 'pair-enable-push';
      pushBtn.addEventListener('click', () => { enablePush(pushBtn, status); });
      actions.append(pushBtn);
    }
    const openBtn = el('button', `btn ${canPush ? '' : 'btn-primary '}pair-wide`, 'Open Conveyor');
    openBtn.type = 'button';
    openBtn.id = 'pair-open-board';
    openBtn.addEventListener('click', () => window.location.assign(back()));
    actions.append(openBtn);
    card.append(chip, desc, status, actions);
    showPair('connected', card);
    window.fetch('/me').then((r) => (r.ok ? r.json() : null)).then((me) => {
      if (me && me.user && pairView.dataset.state === 'connected') chip.textContent = `● Connected as ${me.user}`;
    }, () => {});
  }
  function renderExpired(serverText) {
    setHead('Conveyor Board', pairHost ? `on ${pairHost}` : '');
    const card = el('div', 'pair-card');
    const warn = el('div', 'pair-warn');
    warn.id = 'pair-expired-msg';
    warn.setAttribute('role', 'alert');
    if (/too many wrong pairing codes/i.test(serverText || '')) {
      warn.append(el('strong', '', 'Too many wrong pairing codes. '), serverText);
    } else if (/login changed/i.test(serverText || '')) {
      warn.append(el('strong', '', 'Your login changed. '), 'Open Account & Security → Remote access on your computer to make a new code.');
    } else {
      warn.append(el('strong', '', 'This pairing code has expired or was already used. '), 'Open Account & Security → Remote access on your computer to make a new code.');
    }
    const retryBtn = el('button', 'btn pair-wide', 'Enter a new code');
    retryBtn.type = 'button';
    retryBtn.id = 'pair-new-code';
    retryBtn.addEventListener('click', () => renderCodeForm(''));
    const pwBtn = el('button', 'btn btn-quiet pair-wide', 'Sign in with password');
    pwBtn.type = 'button';
    pwBtn.id = 'pair-use-password';
    pwBtn.addEventListener('click', showPassword);
    card.append(warn, retryBtn, pwBtn);
    showPair('expired', card);
  }
  function submitPair(rawCode, rawLabel, form, errEl, focusTarget) {
    const cleaned = cleanPairCode(rawCode);
    if (cleaned.length !== 8) {
      errEl.textContent = 'Enter your 8-character pairing code.';
      errEl.hidden = false;
      DASH_FOCUS.focusInto(focusTarget);
      return;
    }
    errEl.textContent = '';
    errEl.hidden = true;
    const label = String(rawLabel || '').trim() || autoName;
    post({ pair: cleaned, label }, form).then((r) => {
      if (r.status === 200) {
        pairCode = '';
        markSignedIn();
        renderConnected();
        return;
      }
      if (r.status === 401) {
        pairCode = '';
        renderExpired(r.text);
        return;
      }
      errEl.textContent = r.text || `The server answered ${r.status}.`;
      errEl.hidden = false;
    });
  }
  function renderSafariGuide() {
    setHead(isIPad ? 'Install Conveyor on iPad' : 'Install Conveyor on iPhone', pairHost ? `on ${pairHost}` : '');
    const formatted = formatPairCode(pairCode);
    const card = el('div', 'pair-card pair-card-center');
    const step1 = el('span', 'pair-small', 'Step 1 · Copy your one-time pairing code');
    const codeBox = el('div', 'pair-code', formatted);
    codeBox.id = 'pair-code-display';
    const copyStatus = el('p', 'pair-status');
    copyStatus.id = 'pair-copy-status';
    copyStatus.setAttribute('role', 'status');
    copyStatus.hidden = true;
    const copyBtn = el('button', 'btn btn-primary pair-wide', 'Copy code');
    copyBtn.type = 'button';
    copyBtn.id = 'pair-copy-btn';
    copyBtn.addEventListener('click', () => {
      const clip = window.navigator && window.navigator.clipboard;
      if (!clip || typeof clip.writeText !== 'function') {
        copyStatus.textContent = 'Select the code above to copy it.';
        copyStatus.hidden = false;
        return;
      }
      Promise.resolve(clip.writeText(formatted)).then(() => {
        copyBtn.textContent = 'Copied';
        copyStatus.hidden = true;
        window.setTimeout(() => { if (copyBtn.textContent === 'Copied') copyBtn.textContent = 'Copy code'; }, 2000);
      }, () => {
        copyStatus.textContent = 'Select the code above to copy it.';
        copyStatus.hidden = false;
      });
    });
    card.append(step1, codeBox, copyBtn, copyStatus);
    const steps = el('div', 'pair-step-list');
    steps.append(
      pairStepItem(2, 'Add to Home Screen in Safari', 'Tap ', el('strong', '', 'Share'), ' (square with ↑) at the bottom of Safari, tap ', el('strong', '', 'Add to Home Screen'), ', then tap ', el('strong', '', 'Add'), '.'),
      pairStepItem(3, 'Open Conveyor & paste the code', 'Open the new ', el('strong', '', 'Conveyor'), ' icon on your Home Screen, paste your code, and enable push notifications.'),
    );
    const safariBtn = el('button', 'btn btn-quiet pair-wide', 'Just use Safari (skip push notifications)');
    safariBtn.type = 'button';
    safariBtn.id = 'pair-just-safari';
    safariBtn.addEventListener('click', () => renderTrustConfirm(pairCode));
    showPair('safari', card, steps, safariBtn);
  }
  function renderCodeForm(prefill) {
    setHead('Conveyor Board', pairHost ? `on ${pairHost}` : '');
    const form = el('form', 'pair-card');
    form.id = 'pair-code-form';
    form.noValidate = true;
    const title = el('h2', 'pair-title', 'Paste your pairing code');
    const desc = el('p', 'pair-step-desc', 'Enter the 8-character code copied from Safari or shown on your computer.');
    const codeField = el('div', 'login-field');
    const codeLabel = el('label', 'login-label', 'Pairing code');
    codeLabel.htmlFor = 'pair-code-input';
    const codeInput = el('input', 'field pair-code-input');
    codeInput.id = 'pair-code-input';
    codeInput.name = 'pair';
    codeInput.type = 'text';
    codeInput.maxLength = 12;
    codeInput.autocomplete = 'one-time-code';
    codeInput.setAttribute('autocapitalize', 'characters');
    codeInput.spellcheck = false;
    codeInput.placeholder = 'XXXX-XXXX';
    codeInput.value = formatPairCode(prefill || '');
    codeField.append(codeLabel, codeInput);
    const labelField = el('div', 'login-field');
    const nameLabel = el('label', 'login-label', 'Device name');
    nameLabel.htmlFor = 'pair-label-input';
    const nameInput = el('input', 'field pair-field-full');
    nameInput.id = 'pair-label-input';
    nameInput.name = 'label';
    nameInput.maxLength = 40;
    nameInput.value = autoName;
    labelField.append(nameLabel, nameInput);
    const errEl = el('p', 'login-error');
    errEl.id = 'pair-error';
    errEl.setAttribute('role', 'alert');
    errEl.hidden = true;
    const submitText = isIOS ? (isIPad ? 'Trust this iPad' : 'Trust this iPhone') : 'Trust this device';
    const goBtn = el('button', 'btn btn-primary pair-wide login-go', submitText);
    goBtn.type = 'submit';
    goBtn.id = 'pair-submit-btn';
    form.append(title, desc, codeField, labelField, errEl, goBtn);
    form.addEventListener('submit', (e) => {
      e.preventDefault();
      submitPair(codeInput.value, nameInput.value, form, errEl, codeInput);
    });
    const pwBtn = el('button', 'btn btn-quiet pair-wide', 'Sign in with password instead');
    pwBtn.type = 'button';
    pwBtn.id = 'pair-use-password';
    pwBtn.addEventListener('click', showPassword);
    showPair('code', form, pwBtn);
    DASH_FOCUS.focusInto(codeInput);
  }
  function renderTrustConfirm(activeCode) {
    pairCode = cleanPairCode(activeCode);
    setHead('Trust this device?', pairHost ? `on ${pairHost}` : '');
    const form = el('form', 'pair-card');
    form.id = 'pair-confirm-form';
    form.noValidate = true;
    const kv = el('dl', 'pair-kv');
    for (const [k, v, cls] of [
      ['Computer', pairHost || 'this machine', 'pair-mono'],
      ['Account', 'From pairing code', ''],
      ['Access', 'Set by pairing code', ''],
      ['Duration', 'Trusted for 1 year (revocable)', ''],
    ]) {
      kv.append(el('dt', '', k), el('dd', cls, v));
    }
    const labelField = el('div', 'login-field');
    const nameLabel = el('label', 'login-label', 'Device name');
    nameLabel.htmlFor = 'pair-label-input';
    const nameInput = el('input', 'field pair-field-full');
    nameInput.id = 'pair-label-input';
    nameInput.name = 'label';
    nameInput.maxLength = 40;
    nameInput.value = autoName;
    labelField.append(nameLabel, nameInput);
    const errEl = el('p', 'login-error');
    errEl.id = 'pair-error';
    errEl.setAttribute('role', 'alert');
    errEl.hidden = true;
    const trustBtn = el('button', 'btn btn-primary pair-wide login-go', 'Trust this device');
    trustBtn.type = 'submit';
    trustBtn.id = 'pair-trust-btn';
    const cancelBtn = el('button', 'btn btn-quiet pair-wide', 'Cancel');
    cancelBtn.type = 'button';
    cancelBtn.id = 'pair-cancel-btn';
    cancelBtn.addEventListener('click', showPassword);
    form.append(kv, labelField, errEl, trustBtn, cancelBtn);
    form.addEventListener('submit', (e) => {
      e.preventDefault();
      submitPair(pairCode, nameInput.value, form, errEl, trustBtn);
    });
    showPair('confirm', form);
  }
  const pairActive = Boolean(pairCode || pairQuery || (isIOS && isStandalone));
  if (pairCode) {
    if (isIOS && !isStandalone) renderSafariGuide();
    else if (isIOS && isStandalone) renderCodeForm(pairCode);
    else renderTrustConfirm(pairCode);
  } else if (pairQuery || (isIOS && isStandalone)) {
    renderCodeForm('');
  }
  const target = (() => { try { return new URL(back(), window.location.origin); } catch { return null; } })();
  const targetPath = target ? target.pathname : '/';
  const forTerminal = targetPath === '/terminal' || targetPath === '/terminal/' || targetPath === '/terminal.html'
    || ((targetPath === '/' || targetPath === '/index.html') && target.searchParams.get('tab') === 'terminal');
  if (!forTerminal && !pairActive) {
    window.fetch('/me').then((r) => (r.ok ? r.json() : null)).then((me) => { if (me && me.user) window.location.replace(back()); }, () => {});
  }
}());
