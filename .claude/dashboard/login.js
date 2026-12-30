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
  const pw = byId('login-password'), code = byId('login-code'), err = byId('login-error');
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
  const back = () => backTo(window.location.search, window.location.hash);
  // Signed in: on to the Board. What the Board keeps through a reload (app.js, KEPT_KEY: unsent answers, list lengths,
  // the filter) is in each tab's own sessionStorage, and is the last user's. A new login mark in localStorage, which
  // every tab of this browser reads, tells the Board in each tab, at its next start, to show none of it.
  function signedIn() {
    try { window.localStorage.setItem('conveyor-board-login', `${Date.now()}-${Math.random()}`); } catch (e) { /* the Board then shows nothing kept */ }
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
  const target = (() => { try { return new URL(back(), window.location.origin); } catch { return null; } })();
  const targetPath = target ? target.pathname : '/';
  const forTerminal = targetPath === '/terminal' || targetPath === '/terminal/' || targetPath === '/terminal.html'
    || ((targetPath === '/' || targetPath === '/index.html') && target.searchParams.get('tab') === 'terminal');
  if (!forTerminal) {
    window.fetch('/me').then((r) => (r.ok ? r.json() : null)).then((me) => { if (me && me.user) window.location.replace(back()); }, () => {});
  }
}());
