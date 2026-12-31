// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Account & Security dialog (index.html, #account): the strip's Account button, Menu's Account and
// security and the palette's entry open it, in the one overlay slot (parts/ct-overlays.js). It reads GET /me and, for
// an admin, GET /users, and writes with POST /me, POST /users and POST /logout, as the old account page did. Its tabs follow
// who is logged in (rules.tabsOf): a member has Your account and Voice, and /users is never asked; an admin has Your
// account, Users (Admin), No login on this device, Remote access, Voice and Connectors; "this device" (no login, on
// the machine the Board runs on) has Users first. Make member and Remove are not offered on the last admin and are off on your own row (rules.guardOf).
// Each change to another user or to one of their devices acts on a second click (app.twice), never a browser dialog.
// The first click that turns No login on this device off snaps the switch back on, with a warning. An authenticator
// setup under way (its QR and code, then its recovery codes) stays as it is while the dialog reads the account again.
// index.html loads parts/ct-account-remote.js and parts/ct-connectors.js before this file, and parts/ct-shell.js calls CT_ACCOUNT.start.
(() => {
  'use strict';
  // ---- the rules, with no page ----
  // A user name the server takes (dashboard_server_base.py USER).
  const USER = /^[A-Za-z0-9._-]{1,40}$/;
  const nameOk = (s) => typeof s === 'string' && USER.test(s);
  // The tabs, [id, title], of the account GET /me gave: an admin's own account first, "this device" (local) with Users
  // first, Remote access and Connectors for admins and local, Voice for signed-in users, and any other its own account alone.
  function tabsOf(me) {
    const m = me && typeof me === 'object' ? me : {};
    if (m.role !== 'admin') return m.role === 'member' ? [['me', 'Your account'], ['voice', 'Voice']] : [['me', 'Your account']];
    if (m.local === true) return [['users', 'Users'], ['nologin', 'No login on this device'], ['me', 'Your account'], ['remote', 'Remote access'], ['voice', 'Voice'], ['connectors', 'Connectors']];
    return [['me', 'Your account'], ['users', 'Users (Admin)'], ['nologin', 'No login on this device'], ['remote', 'Remote access'], ['voice', 'Voice'], ['connectors', 'Connectors']];
  }
  // The tab shown: want when the account has it, else its first.
  function tabOf(me, want) {
    const tabs = tabsOf(me);
    return tabs.some(([id]) => id === want) ? want : tabs[0][0];
  }
  // What guards user u's row of users (GET /users): last, u is the one admin (Make member and Remove are not offered:
  // either leaves no admin); self, u is the user logged in, me (both are off: either shuts them out).
  function guardOf(u, users, me) {
    const admins = Array.isArray(users) ? users.filter((x) => x && x.role === 'admin').length : 0;
    return { last: Boolean(u && u.role === 'admin' && admins === 1), self: Boolean(u && typeof me === 'string' && u.user === me) };
  }
  // A device given no label (the server then labels it "device").
  const unnamed = (d) => !d.label || String(d.label).toLowerCase() === 'device';
  // A write's body (POST /me, POST /users) with as: the user the page shows, GET /me's user and created. The server
  // refuses it when another user is logged in now (a log out and a new login in another tab sends that login's
  // cookie), so no answer for that user (a setup's secret, recovery codes, a setup link) is shown under this one.
  // With no account read, the body as it is.
  const sentFor = (me, body) => (me && typeof me === 'object' && typeof me.user === 'string'
    ? { ...body, as: { user: me.user, created: typeof me.created === 'string' ? me.created : null } } : body);
  // The address of the setup's QR (GET /me/qr), naming the user shown as sentFor does (no created when it is null), so
  // the server refuses the QR of another login's setup; t is a new image each time.
  const qrSrc = (me, t) => {
    const as = sentFor(me, {}).as, q = new URLSearchParams(as ? { user: as.user, ...(as.created === null ? {} : { created: as.created }) } : {});
    q.set('t', String(t));
    return `me/qr?${q}`;
  };
  const listOf = (a) => (Array.isArray(a) ? a : []);
  // The setup link of user who given this visit (links: by user, each {url, exp}) while it is still good: the server
  // lists it as that user's live link (users: GET /users's, setupExpires, the expires its add or reset gave). One used,
  // or replaced by another admin's reset, has another or none: null.
  function linkOf(users, links, who) {
    const u = listOf(users).find((x) => x && x.user === who), l = links && Object.hasOwn(links, who) ? links[who] : null;
    return u && l && typeof l.exp === 'number' && u.setupExpires === l.exp ? l.url : null;
  }
  // Format an 8-character Crockford Base32 pairing code as XXXX-XXXX for display.
  function formatPairCode(code) {
    const c = typeof code === 'string' ? code.replace(/[\s-]+/g, '').toUpperCase() : '';
    return c.length === 8 ? `${c.slice(0, 4)}-${c.slice(4)}` : (typeof code === 'string' ? code : '');
  }
  // Format remaining milliseconds as M:SS (clamped at 0:00).
  function formatCountdown(ms) {
    const s = Math.max(0, Math.ceil((Number.isFinite(ms) ? ms : 0) / 1000));
    return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;
  }
  // Decode a packed base64 QR matrix (rows stored MSB-first) into size x size 0/1 arrays.
  function decodeQrBits(b64, size) {
    if (typeof b64 !== 'string' || !Number.isInteger(size) || size <= 0) return [];
    const bin = window.atob(b64);
    const out = [];
    for (let r = 0; r < size; r += 1) {
      const row = [];
      for (let c = 0; c < size; c += 1) {
        const i = r * size + c;
        row.push((bin.charCodeAt(i >> 3) >> (7 - (i & 7))) & 1);
      }
      out.push(row);
    }
    return out;
  }
  // Accept only HTTPS Tailscale sign-in links on login.tailscale.com.
  function installAuthUrl(raw) {
    if (typeof raw !== 'string' || !raw.startsWith('https://login.tailscale.com/')) return null;
    for (let i = 0; i < raw.length; i += 1) {
      const code = raw.charCodeAt(i);
      if (code <= 32 || code === 127 || code === 92) return null;
    }
    try {
      const u = new URL(raw);
      if (u.protocol !== 'https:' || u.hostname !== 'login.tailscale.com' || (u.port && u.port !== '443') || u.username || u.password) return null;
      return raw;
    } catch {
      return null;
    }
  }
  // Primary view state of the Remote access tab from GET /api/remote and local action state.
  function remoteStateOf(r, ui) {
    if (!r || typeof r !== 'object') return 'error';
    const u = ui && typeof ui === 'object' ? ui : {};
    const inst = r.install && typeof r.install === 'object' ? r.install : null;
    if (r.funnelActive || r.tcpForwardAlert) return 'alert';
    if (inst && inst.status === 'waiting-signin') return 'waiting-signin';
    if (inst && inst.status === 'running') return 'installing';
    if (inst && inst.status === 'failed') return u.showManualInstall ? 'not-installed' : 'install-failed';
    if (!r.installed) return r.installSupported && !u.showManualInstall ? 'install' : 'not-installed';
    if (!r.running) return 'not-signed-in';
    if (!r.magicDns || !r.certReady || !r.fqdn) return 'https-off';
    if (u.operatorCmd) return 'operator';
    if (u.portConflict && !r.enabled) return 'port-busy';
    return r.enabled ? 'connected' : 'ready';
  }
  // Chip label for a failed managed Tailscale install: "Not installed" only when Tailscale is absent.
  function installFailedLabel(r) {
    const o = r && typeof r === 'object' ? r : {};
    const inst = o.install && typeof o.install === 'object' ? o.install : {};
    return o.installed || inst.failedStep === 3 || inst.failedStep === 4 ? 'Not connected' : 'Not installed';
  }
  // Flatten trusted devices across GET /users into [{ user, role, device }] rows.
  function trustedRowsOf(list) {
    const out = [];
    listOf(list && list.users).forEach((u) => {
      if (!u || typeof u.user !== 'string') return;
      listOf(u.devices).forEach((d) => { if (d && d.id) out.push({ user: u.user, role: u.role, device: d }); });
    });
    return out;
  }
  const rules = { nameOk, tabsOf, tabOf, guardOf, unnamed, sentFor, qrSrc, linkOf, formatPairCode, formatCountdown, decodeQrBits, installAuthUrl, remoteStateOf, installFailedLabel, trustedRowsOf };
  window.CT_ACCOUNT = { rules };
  const DA = window.DASH_APP;
  if (!DA || typeof document === 'undefined') return;

  // ---- the page ----
  const byId = (id) => document.getElementById(id);
  let app = null, OV = null, remote = null, voice = null, connectors = null;
  // What the dialog shows: me (GET /me), list (GET /users, an admin's), tab, err (why the account could not be read),
  // wiz (an authenticator setup under way: {el}, kept over each read), armed (the first click that turned No login on
  // this device off) and links (the setup links given this visit, by user, each {url, exp}: the only copy, and when it
  // ends, as the server gave it. No prototype: a user may be named __proto__), fresh (the user whose link was given
  // last: it shows under Add user too), opened (a count of the dialog's openings: a read started before the last one is
  // dropped) and read (/me has answered since the dialog opened).
  const st = { me: null, list: null, tab: null, err: '', wiz: null, armed: false, links: Object.create(null), fresh: null, opened: 0, read: false, offs: 0, mfaOff: 0,
    remote: null, remoteErr: '', remoteActionErr: '', remoteLoaded: false, remoteBusy: false, remoteSeq: 0, operatorCmd: '', portConflict: null,
    pair: null, pairMode: '', pairErr: '', pairAs: '', pairNeedMfa: false, showAppQrs: false, pairTimer: null, installTimer: null, showManualInstall: false };
  const h = (tag, cls, text) => app.h(tag, cls, text);
  const say = (el, text) => { DA.text.fill(el, String(text), null, new Set(), 'notes'); return el; };
  const fbKeys = new Set();
  const fbApi = () => (typeof window !== 'undefined' ? window.ACT_FEEDBACK : null);
  function fbClearAll() {
    const af = fbApi();
    if (af) for (const k of fbKeys) af.clear(k);
    fbKeys.clear();
  }
  function fbStart(key, el, { running = 'Saving', done = 'Saved', inline = false, onRetry = null, keepDom = false } = {}) {
    const af = fbApi();
    if (!af || !key) return null;
    const live = (el && el.isConnected ? el : null) || byId('account-body')?.querySelector(`[data-focus="${key}"]`) || null;
    const prev = af.stateOf?.(key);
    const origLabel = (prev && prev.focus === key && prev.origLabel) || (live ? live.textContent : '');
    const tab = st.tab;
    if (live) live.dataset.focus = key;
    const onShow = () => {
      const dlg = byId('account');
      if (dlg && dlg.hidden) {
        open(null, tab).then(() => {
          const b = byId('account-body')?.querySelector(`[data-focus="${key}"]`);
          if (!b) return;
          const motion = document.documentElement.dataset.motion !== 'off';
          if (typeof b.scrollIntoView === 'function') b.scrollIntoView({ block: 'center', behavior: motion ? 'smooth' : 'auto' });
          DASH_FOCUS.focusQuiet(b);
        });
      } else if (st.tab !== tab) {
        if (voice && st.tab === 'voice' && tab !== 'voice') voice.destroy();
        if (connectors && st.tab === 'connectors' && tab !== 'connectors') connectors.destroy();
        st.tab = tab; st.armed = false;
        if (remote && tab === 'remote' && !st.remoteLoaded) remote.load();
        else if (voice && tab === 'voice' && !st.voiceLoaded) { st.voiceLoaded = true; voice.load(); }
        else if (connectors && tab === 'connectors' && !st.connectorsLoaded) { st.connectorsLoaded = true; connectors.load(); }
        else draw();
      }
    };
    const onDraw = keepDom ? () => {
      const cur = byId('account-body')?.querySelector(`[data-focus="${key}"]`) || live;
      if (!cur || !cur.isConnected) return;
      if (!af.apply(cur, key) && !inline) { cur.textContent = origLabel; cur.disabled = false; }
    } : draw;
    const ctrl = af.start({ key, focus: key, btn: live, inline, repo: '', page: 'Account & Security', dest: '', sub: '', running, done, onRetry, onShow, onDraw });
    if (ctrl) fbKeys.add(key);
    return ctrl;
  }
  const at = (t) => (t ? app.when(t) : 'never');
  const roleChip = (role) => (role === 'admin' ? app.chip('Admin', 'info') : app.chip('Member', 'quiet'));
  function btn(text, cls, fn) {
    const b = h('button', `btn ${cls}`, text);
    b.type = 'button';
    if (fn) b.addEventListener('click', fn);
    return b;
  }
  // A button that acts on a second click (app.twice, tier 'final' or 'spend'); ask: the words of its first click.
  function twice(text, label, tier, ask, go) {
    const b = btn(text, 'btn-xs', null);
    b.setAttribute('aria-label', label);
    return app.twice(b, tier, ask, go);
  }
  function card(title, ...kids) {
    const c = h('section', 'finding-card acc-card');
    if (title) c.append(h('h3', 'acc-card-title', title));
    c.append(...kids.filter(Boolean));
    return c;
  }
  function labelled(text, input) {
    const l = h('label', 'field-label');
    l.append(h('span', null, text), input);
    return l;
  }
  function field(id, type, auto, hint) {
    const f = h('input', 'field');
    f.id = id; f.type = type; f.autocomplete = auto; f.placeholder = hint;
    return f;
  }
  // A device's name: its label, or "device" when it was given none (rules.unnamed); in a sentence its hex id follows,
  // which no other device of the user has.
  const devName = (d) => (unnamed(d) ? 'device' : String(d.label));
  // A device as a Revoke says it: its id alone when unnamed (never "the device device"), else "<label> (<id>)".
  const devSaid = (d) => (unnamed(d) ? String(d.id) : `${d.label} (${d.id})`);

  // ---- the server ----
  function read(path) {
    return window.fetch(path).then(app.goLogin)
      .then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(t.trim() || `the server answered ${r.status}`)))));
  }
  // A write: {ok, data, text}, the server's answer. A write to the account names the user shown (rules.sentFor).
  function send(path, body) {
    return app.post(path, path === 'logout' ? body : sentFor(st.me, body))
      .then((r) => (/json/.test(r.headers.get('Content-Type') || '') ? r.json().then((d) => ({ ok: r.ok, data: d, text: '' })) : r.text().then((t) => ({ ok: r.ok, data: null, text: t.trim() }))))
      .catch(() => ({ ok: false, data: null, text: 'the server did not answer' }));
  }
  // Who an answer of GET /me is: its name and when its account was made. A user removed and made again under the same
  // name is another user (another created).
  const whoOf = (me) => (me && typeof me === 'object' ? JSON.stringify([me.user, me.created]) : '');
  // Reads the account (and an admin's users) again and draws the dialog. A member's /users is never asked. A read that
  // gives another user (a log out and a new login in another tab, or a new account with the last one's name) drops the
  // last user's setup under way (its secret, its recovery codes) and the setup links they were given. A read started
  // before the dialog last opened changes nothing: it can answer for the user logged in before, after another user has
  // opened the dialog.
  function load() {
    const opened = st.opened, now = () => opened === st.opened;
    return read('me').then((me) => (me && me.role === 'admin' ? read('users').then((list) => [me, list]) : [me, null]))
      .then(([me, list]) => {
        if (!now()) return;
        if (st.me && whoOf(me) !== whoOf(st.me)) {
          if (remote) remote.reset();
          if (voice) voice.reset();
          if (connectors) connectors.reset();
          st.voiceLoaded = false;
          st.connectorsLoaded = false;
          fbClearAll();
          Object.assign(st, { wiz: null, links: Object.create(null), fresh: null });
        }
        st.me = me; st.list = list; st.err = ''; st.read = true;
      }, (e) => { if (now()) st.err = e.message; })
      .then(() => {
        if (!now()) return;
        const active = st.me && !st.err ? tabOf(st.me, st.tab) : '';
        if (remote && active === 'remote' && !st.remoteLoaded) remote.load();
        else if (voice && active === 'voice' && !st.voiceLoaded) { st.voiceLoaded = true; voice.load(); }
        else if (connectors && active === 'connectors' && !st.connectorsLoaded) { st.connectorsLoaded = true; connectors.load(); }
        else draw();
      });
  }
  // A write's answer for the user it was sent for: false once a read gives another user (a log out and another login
  // while it was on its way), so a late answer puts no secret, recovery code or setup link before the next user. A write
  // sent from a tab that still shows the last user, with the new login's cookie, the server refuses (rules.sentFor).
  function sentAs() {
    const who = whoOf(st.me);
    return () => who === whoOf(st.me);
  }
  // A change to a user (POST /users); done(data): what it did. Whether it was done.
  function act(body, done, fb) {
    const mine = sentAs();
    const ctrl = fb ? fbStart(fb.key, fb.btn, fb) : null;
    if (fb && !ctrl) return Promise.resolve(false);
    return send('users', body).then((r) => {
      if (!mine()) { if (fb) { fbApi()?.clear(fb.key); fbKeys.delete(fb.key); } return false; }
      if (!r.ok) {
        const msg = `Not done: ${r.text || 'refused'}`;
        if (ctrl) ctrl.fail({ reason: msg });
        else OV.toast(msg, 'bad');
        return false;
      }
      const res = done(r.data);
      if (ctrl) ctrl.ok({ note: typeof res === 'string' ? res : (res?.textContent || '') });
      else OV.toast(res);
      // Your own reset ended your sessions: a read goes to /login and loses the only copy of your setup link. Your row is
      // marked as the server now has it, with no password and this link live, so the link shows.
      if (body.action === 'reset' && st.list && body.user === st.list.me) {
        listOf(st.list.users).forEach((u) => { if (u && u.user === body.user) Object.assign(u, { password: false, setupExpires: r.data && r.data.expires }); });
        draw();
      } else load();
      return true;
    });
  }

  // ---- the dialog ----
  // The dialog drawn again from st; the control with the focus (by its id) keeps it.
  function draw() {
    const body = byId('account-body');
    if (!body) return;
    const had = body.contains(document.activeElement) ? document.activeElement.id : '';
    body.replaceChildren(...content());
    fbApi()?.sync?.(body);
    const back = had ? byId(had) : null;
    DASH_FOCUS.focusQuiet(back);
  }
  function content() {
    if (st.err) return [say(h('p', 'warn-note'), `The account could not be read: ${st.err}`)];
    if (!st.me || !st.read) return [h('p', 'ct-muted', 'Reading the account…')];
    st.tab = tabOf(st.me, st.tab);
    return [tabBar(), { me: paneMe, users: paneUsers, nologin: paneNoLogin,
      remote: () => (remote ? remote.pane() : h('p', 'ct-muted', 'Remote access is unavailable.')),
      voice: () => (voice ? voice.pane() : h('p', 'ct-muted', 'Voice settings are unavailable.')),
      connectors: () => (connectors ? connectors.pane() : h('p', 'ct-muted', 'Connectors are unavailable.')),
    }[st.tab]()];
  }
  function tabBar() {
    const bar = h('div', 'seg acc-tabs');
    bar.setAttribute('role', 'tablist'); bar.setAttribute('aria-label', 'Account sections');
    tabsOf(st.me).forEach(([id, title]) => {
      const b = h('button', id === st.tab ? 'active' : null, title);
      b.type = 'button'; b.id = `acc-tab-${id}`; b.dataset.accTab = id;
      b.setAttribute('role', 'tab'); b.setAttribute('aria-selected', String(id === st.tab));
      b.addEventListener('click', () => {
        if (voice && st.tab === 'voice' && id !== 'voice') voice.destroy();
        if (connectors && st.tab === 'connectors' && id !== 'connectors') connectors.destroy();
        st.tab = id; st.armed = false;
        if (remote && id === 'remote' && !st.remoteLoaded) remote.load();
        else if (voice && id === 'voice' && !st.voiceLoaded) { st.voiceLoaded = true; voice.load(); }
        else if (connectors && id === 'connectors' && !st.connectorsLoaded) { st.connectorsLoaded = true; connectors.load(); }
        else draw();
      });
      bar.append(b);
    });
    return bar;
  }

  // ---- Your account ----
  function paneMe() {
    const me = st.me;
    if (me.local === true) {
      const head = h('div', 'ct-row-wrap');
      head.append(h('strong', 'ct-mono', me.user), app.chip('Admin', 'info'));
      const pane = h('div', 'acc-pane');
      pane.append(card(null, head, h('p', 'ct-muted', 'Opened on the machine the Board runs on: no login is needed here.')), timezoneCard());
      return pane;
    }
    const pane = h('div', 'acc-pane'), two = h('div', 'acc-grid2'), devs = listOf(me.devices);
    two.append(details(me), card(`Trusted devices (${devs.length})`, ownDevices(devs)));
    pane.append(two, timezoneCard(), mfaCard(me), passwordCard());
    return pane;
  }
  function timezoneCard() {
    const z = DA.timezone(), auto = !app.prefs.timezone;
    const title = h('div', 'ct-between'), read = h('div', 'ct-between'), controls = h('div', 'ct-between');
    title.append(h('h3', 'acc-card-title', 'Timezone'), app.chip(`${auto ? 'Auto-detected' : 'Custom'} · ${z.abbr}`, auto ? 'ok' : 'info'));
    const info = h('div'), line = h('div', 'ct-muted'), time = h('strong', 'ct-mono', `${app.stamp(app.now(), { seconds: true })} ${z.abbr}`);
    time.id = 'acct-local';
    line.append('Browser reported ', h('code', 'rt-code', z.detected), ' · current time ', time, ` (${z.offset})`);
    info.append(h('strong', null, 'Detect timezone automatically'), line);
    const seg = h('div', 'seg');
    seg.dataset.focus = 'account:timezone';
    const choose = (id) => {
      app.change(() => { app.prefs.timezone = id; });
      if (app.stored().timezone !== id) {
        fbStart('account:timezone', seg, { inline: true, running: 'Saving', done: 'Saved' })
          ?.fail({ reason: 'Browser storage did not save the timezone. It applies to this visit only.' });
      } else {
        fbApi()?.clear('account:timezone');
        fbKeys.delete('account:timezone');
      }
      draw();
    };
    for (const label of ['Auto', 'Manual']) {
      const b = btn(label, '', () => choose(label === 'Auto' ? '' : z.id));
      b.id = 'acct-tz-' + label;
      b.setAttribute('aria-pressed', String(auto === (label === 'Auto')));
      seg.append(b);
    }
    read.append(info, seg);
    const select = h('select', 'field ct-mono');
    select.id = 'acct-tz-select';
    for (const id of new Set([z.detected, 'UTC', z.id, ...Intl.supportedValuesOf('timeZone')])) {
      const o = h('option', null, id);
      o.selected = id === z.id;
      select.append(o);
    }
    select.addEventListener('change', () => choose(select.value));
    controls.append(labelled('Your timezone', select));
    if (!auto) controls.append(btn(`Use detected (${z.detected})`, 'btn-sm btn-quiet', () => choose('')));
    return card(null, title, h('p', 'ct-muted', 'Detected automatically from your browser. Used for quiet hours, update windows, batch push times, and surveys.'), read, controls);
  }
  function details(me) {
    const dl = h('dl', 'acc-facts');
    const row = (k, v) => { const dd = h('dd'); dd.append(v); dl.append(h('dt', null, k), dd); };
    row('User', h('strong', 'ct-mono', me.user));
    row('Role', roleChip(me.role));
    row('Created', at(me.created));
    row('Last login', at(me.lastLogin));
    const z = DA.timezone(), zone = h('span', 'ct-mono', z.id + ' ');
    zone.append(app.chip(`${z.abbr} · ${z.offset}`, 'quiet'));
    row('Timezone', zone);
    row('MFA', me.mfa ? app.chip('Authenticator on', 'ok') : app.chip('Off', 'warn'));
    const foot = h('div', 'acc-foot');
    const out = btn('Log out', 'btn-sm btn-final', () => logout(out));
    out.dataset.focus = 'account:me:logout';
    foot.append(out);
    return card('Account details', dl, foot);
  }
  // POST /logout ends this browser's login; the login page follows.
  function logout(b) {
    const ctrl = fbStart('account:me:logout', b, { running: 'Logging out', done: 'Logged out', keepDom: true, onRetry: () => logout(b) });
    if (!ctrl) return;
    send('logout', {}).then((r) => {
      if (r.ok) { ctrl.ok(); window.location.assign('/login'); }
      else ctrl.fail({ reason: `Not logged out: ${r.text || 'refused'}` });
    });
  }
  // Your trusted devices, one a line, each with its own Revoke (one click: it is your own).
  function ownDevices(devs) {
    if (!devs.length) return h('p', 'ct-muted', 'No trusted devices.');
    const box = h('div', 'acc-pane');
    devs.forEach((d) => {
      const line = h('div', 'ct-between acc-dev-row'), left = h('div'), name = h('div', 'ct-row-wrap');
      name.append(say(h('span', 'acc-dev-name'), devName(d)));
      if (d.current) name.append(app.chip('This device', 'info'));
      name.append(h('code', 'ct-mono ct-muted', d.id));
      left.append(name, h('div', 'ct-muted acc-when', `trusted ${at(d.created)}, last used ${d.used ? at(d.used) : 'not recorded'}`));
      const key = `account:me:revoke:${d.id}`;
      const run = () => {
        const ctrl = fbStart(key, b, { running: 'Revoking', done: 'Revoked', keepDom: true, onRetry: run });
        if (!ctrl) return;
        send('me', { action: 'revoke', device: d.id }).then((r) => {
          if (r.ok) { ctrl.ok({ detail: `The device ${devSaid(d)} is revoked.` }); load(); }
          else ctrl.fail({ reason: `Not revoked: ${r.text || 'refused'}` });
        });
      };
      const b = btn('Revoke', 'btn-xs btn-quiet', run);
      b.dataset.focus = key;
      b.setAttribute('aria-label', `Revoke the device ${devSaid(d)}`);
      line.append(left, b);
      box.append(line);
    });
    return box;
  }
  function mfaCard(me) {
    const head = h('div', 'ct-between'), words = h('div'), acts = h('div', 'ct-row-wrap');
    words.append(h('h3', 'acc-card-title', 'Authenticator codes (MFA)'), h('p', 'ct-muted', 'TOTP 6-digit codes plus 10 one-time recovery codes.'));
    if (me.mfa) {
      const re = twice('Re-enroll authenticator', 'Re-enroll your authenticator', 'final', 'Click again: start a new setup; your codes work until it is verified', () => mfaStart(re));
      const off = twice('Turn off authenticator codes', 'Turn off your authenticator codes', 'final', 'Click again: turn off your authenticator codes', () => mfaOff(off));
      re.dataset.focus = 'account:me:mfa-start';
      off.dataset.focus = 'account:me:mfa-off';
      re.disabled = off.disabled = st.mfaOff > 0;
      acts.append(re, off);
    } else if (!st.wiz) {
      const b = btn('Set up authenticator', 'btn-xs', () => mfaStart(b));
      b.dataset.focus = 'account:me:mfa-start';
      b.disabled = st.mfaOff > 0;
      acts.append(b);
    }
    head.append(words, acts);
    // The setup under way is the same node at each draw: a read of the account keeps its code and its recovery codes.
    return card(null, head, st.wiz && st.wiz.el);
  }
  // The server drops a setup under way with the codes (its pending secret), so the dialog drops it too: its QR and
  // Verify & enable would be refused. st.offs counts the Turn offs sent and st.mfaOff tracks one in flight, so
  // Re-enroll cannot overlap an in-flight Turn off and a setup started before one is dropped.
  function mfaOff(b) {
    if (st.mfaOff) return;
    const ctrl = fbStart('account:me:mfa-off', b, { running: 'Turning off', done: 'Turned off', onRetry: () => mfaOff(null) });
    if (!ctrl) return;
    st.offs += 1;
    st.mfaOff += 1;
    draw();
    send('me', { action: 'mfa-off' }).then((r) => {
      st.mfaOff -= 1;
      if (r.ok) { st.wiz = null; ctrl.ok({ detail: 'Authenticator codes are off.' }); }
      else ctrl.fail({ reason: `Authenticator codes not changed: ${r.text || 'refused'}` });
      load();
    });
  }
  // Set up authenticator, and Re-enroll authenticator with the codes on: the server keeps the codes in use until mfa-on
  // verifies the new secret, so Cancel leaves them as they were. Blocked while a Turn off is in flight; a Turn off
  // sent after it may have dropped its secret on the server, so its answer is not shown.
  function mfaStart(b) {
    if (st.mfaOff) return Promise.resolve();
    const mine = sentAs(), offs = st.offs;
    const ctrl = fbStart('account:me:mfa-start', b, { running: 'Starting', done: 'Started', keepDom: true, onRetry: () => mfaStart(b) });
    if (!ctrl) return Promise.resolve();
    return send('me', { action: 'mfa-setup' }).then((r) => {
      if (!mine() || offs !== st.offs) { fbApi()?.clear('account:me:mfa-start'); fbKeys.delete('account:me:mfa-start'); return; }
      if (!r.ok || !r.data || typeof r.data.secret !== 'string') { ctrl.fail({ reason: `Authenticator codes not set up: ${r.text || 'no key came back'}` }); return; }
      fbApi()?.clear('account:me:mfa-start'); fbKeys.delete('account:me:mfa-start');
      st.wiz = { el: qrStep(r.data.secret) };
      draw();
      // Not drawn while the dialog, opened again, waits for /me.
      const f = byId('acc-mfa-code');
      DASH_FOCUS.focusInto(f);
    });
  }
  // Step 1: the QR of the new secret (GET /me/qr, an image of this host) and the secret as text; one code from the app
  // turns the codes on.
  function qrStep(secret) {
    const box = h('div', 'acc-wiz'), qr = h('img', 'mfa-qr'), col = h('div', 'acc-wiz-col'), key = h('div', 'ct-row-wrap');
    qr.src = qrSrc(st.me, Date.now()); qr.alt = 'QR code for your authenticator app'; qr.width = 126; qr.height = 126;
    key.append(h('code', 'mfa-key', secret.replace(/(.{4})/g, '$1 ').trim()), app.rawButton(secret, 'Copy key', 'btn-xs'));
    const form = h('form', 'ct-row-wrap'), code = field('acc-mfa-code', 'text', 'one-time-code', '000000');
    code.classList.add('ct-mono', 'acc-code'); code.inputMode = 'numeric'; code.maxLength = 6;
    code.setAttribute('aria-label', 'Code from the app');
    const ok = h('button', 'btn btn-xs btn-primary', 'Verify & enable');
    ok.type = 'submit'; ok.dataset.focus = 'account:me:mfa-on';
    form.append(code, ok, btn('Cancel', 'btn-xs btn-quiet', () => { fbApi()?.clear('account:me:mfa-on'); fbKeys.delete('account:me:mfa-on'); st.wiz = null; draw(); }));
    form.addEventListener('submit', (e) => { e.preventDefault(); mfaOn(code, ok); });
    col.append(h('p', 'acc-step', '1. Scan the QR code or enter this secret key:'), key, h('p', 'acc-step', '2. Enter the 6-digit code from your app:'), form);
    box.append(qr, col);
    return box;
  }
  function mfaOn(code, okBtn) {
    const key = 'account:me:mfa-on';
    const v = code.value.replace(/\s+/g, '');
    if (!/^\d{6}$/.test(v)) {
      fbStart(key, okBtn, { running: 'Verifying', done: 'Enabled', keepDom: true })?.fail({ reason: 'Enter the 6-digit code from your app.' });
      DASH_FOCUS.focusInto(code);
      return;
    }
    const mine = sentAs();
    const ctrl = fbStart(key, okBtn, { running: 'Verifying', done: 'Enabled', keepDom: true });
    if (!ctrl) return;
    send('me', { action: 'mfa-on', code: v }).then((r) => {
      if (!mine()) { fbApi()?.clear(key); fbKeys.delete(key); return; }
      if (!r.ok || !r.data || !Array.isArray(r.data.recovery)) {
        ctrl.fail({ reason: `Authenticator codes not turned on: ${r.text || 'no recovery codes came back'}` });
        DASH_FOCUS.focusInto(code);
        return;
      }
      fbApi()?.clear(key); fbKeys.delete(key);
      st.wiz = { el: codesStep(r.data.recovery.map(String)) };
      load();
    });
  }
  // Step 2: the recovery codes, shown this once; Done ends the setup.
  function codesStep(codes) {
    const box = h('div', 'acc-wiz acc-wiz-codes'), list = h('ul', 'mfa-codes acc-codes'), foot = h('div', 'ct-between'), note = h('p', 'acc-verdict ok');
    codes.forEach((c) => list.append(h('li', null, c)));
    note.append(h('strong', null, `Save these ${codes.length} one-time recovery codes now.`), ' Each code works once if you lose your authenticator app. They are not shown again.');
    const done = btn('Done', 'btn-sm btn-primary', () => { st.wiz = null; draw(); });
    done.id = 'acc-mfa-done';
    foot.append(app.rawButton(codes.join('\n'), `Copy all ${codes.length} codes`, 'btn-xs'), done);
    box.append(note, list, foot);
    return box;
  }
  function passwordCard() {
    const form = h('form', 'acc-pw'), save = h('button', 'btn btn-sm btn-primary', 'Update password');
    const cur = field('acc-pw-cur', 'password', 'current-password', '••••••••');
    const nw = field('acc-pw-new', 'password', 'new-password', 'Min 8 characters');
    const again = field('acc-pw-cfm', 'password', 'new-password', 'Repeat new password');
    save.type = 'submit'; save.dataset.focus = 'account:me:password';
    form.append(labelled('Current password', cur), labelled('New password (min 8 chars)', nw), labelled('Confirm new password', again), save);
    form.addEventListener('submit', (e) => { e.preventDefault(); changePassword(cur, nw, again, save); });
    const notes = h('div', 'acc-notes');
    notes.append(h('strong', null, 'Password notes'), h('span', null, '• Minimum 8 characters; passphrases work well.'),
      h('span', null, '• Kept as a salted hash on the machine the Board runs on.'),
      h('span', null, '• A new password ends your sessions. A trusted device stays logged in: revoke it to make it ask for the new password.'));
    const row = h('div', 'acc-pw-row');
    row.append(form, notes);
    return card('Change password', row);
  }
  function changePassword(cur, nw, again, save) {
    const key = 'account:me:password';
    const fail = (t) => { fbStart(key, save, { running: 'Updating', done: 'Updated', keepDom: true })?.fail({ reason: t }); };
    if (!cur.value) fail('Enter your current password.');
    else if (nw.value.length < 8) fail('The new password needs at least 8 characters.');
    else if (nw.value !== again.value) fail('The new password and its confirmation differ.');
    else {
      const ctrl = fbStart(key, save, { running: 'Updating', done: 'Updated', keepDom: true });
      if (!ctrl) return;
      // A new password ends this user's sessions, this one too: /login asks for it, or, on a trusted device, opens the Board.
      send('me', { action: 'password', old: cur.value, new: nw.value }).then((r) => {
        if (r.ok) { ctrl.ok(); window.location.assign('/login'); }
        else ctrl.fail({ reason: `Password not changed: ${r.text || 'refused'}` });
      });
    }
  }

  // ---- Users (an admin's) ----
  function paneUsers() {
    const pane = h('div', 'acc-pane'), list = h('div', 'acc-pane'), users = listOf(st.list && st.list.users);
    users.forEach((u) => list.append(userCard(u, users)));
    pane.append(addCard(), list);
    return pane;
  }
  function addCard() {
    const form = h('form', 'acc-add'), name = field('acc-new-user', 'text', 'off', 'A-Z, a-z, 0-9, ., _, -'), role = h('select', 'field');
    name.classList.add('ct-mono'); name.maxLength = 40; name.pattern = '[A-Za-z0-9._\\-]{1,40}';
    [['member', 'Member'], ['admin', 'Admin']].forEach(([v, t]) => { const o = h('option', null, t); o.value = v; role.append(o); });
    const go = h('button', 'btn btn-sm btn-primary', 'Create user & 24h setup link');
    go.type = 'submit'; go.dataset.focus = 'account:users:add';
    form.append(labelled('Username', name), labelled('Role', role), go);
    form.addEventListener('submit', (e) => { e.preventDefault(); addUser(name, role, go); });
    return card('Add user', form, st.fresh && linkFor(st.fresh) ? freshBox(st.fresh) : null,
      h('p', 'ct-muted', 'They get a one-time setup link, for 24 hours, to set their own password.'));
  }
  // The link given last (Add user or Reset password), under the form, with Copy and Dismiss (it stays under its user).
  function freshBox(who) {
    const box = h('div', 'acc-verdict ok acc-fresh'), words = h('div', 'acc-grow'), title = h('strong', null, '24-hour one-time setup link for ');
    title.append(h('code', null, who));
    words.append(title, h('div', 'ct-mono setup-link-url', st.links[who].url));
    const copy = app.rawButton(st.links[who].url, 'Copy', 'btn-xs');
    copy.setAttribute('aria-label', `Copy the setup link for ${who}`);
    const dismiss = btn('Dismiss', 'btn-xs btn-quiet', () => { st.fresh = null; draw(); });
    dismiss.setAttribute('aria-label', `Dismiss the new setup link for ${who}: it stays under their name`);
    const row = h('div', 'ct-between');
    row.append(words, copy, dismiss);
    box.append(row);
    return box;
  }
  // A setup link given this visit that is still good (rules.linkOf).
  const linkFor = (who) => linkOf(st.list && st.list.users, st.links, who);
  function addUser(name, role, go) {
    const who = name.value.trim(), key = 'account:users:add';
    if (!nameOk(who)) {
      fbStart(key, go, { running: 'Creating', done: 'Created', keepDom: true })?.fail({ reason: 'A user name has 1 to 40 characters: letters, digits, ., _ or -.' });
      DASH_FOCUS.focusInto(name);
      return;
    }
    act({ action: 'add', user: who, role: role.value }, linkMade(who), { key, btn: go, running: 'Creating', done: 'Created', keepDom: true });
  }
  const linkMade = (who) => (d) => {
    if (d && typeof d.link === 'string') { st.links[who] = { url: `${window.location.origin}${d.link}`, exp: d.expires }; st.fresh = who; }
    return `The setup link for ${who} is under Add user and under their name.`;
  };
  function userCard(u, users) {
    const g = guardOf(u, users, st.list.me), devs = listOf(u.devices);
    const head = h('div', 'ct-between'), who = h('div', 'ct-row-wrap'), tools = h('div', 'ct-row-wrap');
    who.append(h('strong', 'ct-mono', u.user));
    if (g.self) who.append(app.chip('you', 'info'));
    who.append(roleChip(u.role));
    if (!u.password) who.append(app.chip('Waiting for its setup link', 'warn'));
    who.append(u.mfa ? app.chip('MFA on', 'ok') : app.chip('No MFA', 'quiet'), h('span', 'ct-muted acc-when', `Created ${at(u.created)} · Last login ${at(u.lastLogin)}`));
    tools.append(...userTools(u, g, devs));
    head.append(who, tools);
    const c = card(null, head);
    c.dataset.user = u.user;
    if (g.last) c.append(h('p', 'ct-muted acc-when', 'Last admin account: Make member and Remove are not offered, so the Board keeps an admin.'));
    if (devs.length) c.append(userDevices(u, devs));
    if (linkFor(u.user)) c.append(linkBox(u.user));
    return c;
  }
  // A user's tools. Your own row has Make and Remove off; the last admin's has neither.
  function userTools(u, g, devs) {
    const out = [], who = u.user, other = u.role === 'admin' ? 'member' : 'admin';
    const own = (b) => { if (g.self) { b.disabled = true; b.title = 'Not on your own account: it can shut you out.'; } return b; };
    const mk = (text, label, tier, ask, key, running, done, body, msg) => {
      const run = () => act(body, msg, { key, btn: b, running, done, keepDom: true, onRetry: run });
      const b = twice(text, label, tier, ask, run);
      b.dataset.focus = key;
      return b;
    };
    if (!g.last) out.push(own(mk(`Make ${other}`, `Make ${who} ${other}`, 'spend', `Click again: make ${who} ${other}; their sessions end`, `account:users:${who}:role:${other}`, 'Updating', 'Updated', { action: 'role', user: who, role: other }, () => `${who} is now ${other}.`)));
    out.push(mk('Reset password', `Reset the password of ${who}`, 'final', `Click again: reset the password of ${who}; their sessions end`, `account:users:${who}:reset`, 'Resetting', 'Reset', { action: 'reset', user: who }, linkMade(who)));
    if (u.mfa) out.push(mk('Turn off authenticator codes', `Turn off the authenticator codes of ${who}`, 'final', `Click again: turn off the authenticator codes of ${who}`, `account:users:${who}:mfa-off`, 'Turning off', 'Turned off', { action: 'mfa-off', user: who }, () => `Authenticator codes are off for ${who}.`));
    if (devs.length) out.push(mk(`Revoke devices (${devs.length})`, `Revoke every device of ${who}`, 'final', `Click again: revoke every trusted device of ${who}`, `account:users:${who}:revoke:all`, 'Revoking', 'Revoked', { action: 'revoke', user: who, device: 'all' }, () => `Every device of ${who} is revoked.`));
    if (!g.last) out.push(own(mk('Remove', `Remove ${who}`, 'final', `Click again: remove ${who}; their sessions and devices end at once`, `account:users:${who}:remove`, 'Removing', 'Removed', { action: 'remove', user: who }, () => `${who} is removed.`)));
    return out;
  }
  // A user's trusted devices: each its name, hex id, "This device" and its own Revoke, on a second click.
  function userDevices(u, devs) {
    const box = h('div', 'acc-pane acc-devs'), row = h('div', 'ct-row-wrap');
    devs.forEach((d) => {
      const one = h('span', 'acc-dev'), said = devSaid(d), key = `account:users:${u.user}:revoke:${d.id}`;
      one.append(say(h('span'), devName(d)), h('code', 'ct-mono ct-muted', d.id));
      if (d.current) one.append(app.chip('This device', 'info'));
      const run = () => act({ action: 'revoke', user: u.user, device: d.id }, () => `The device ${said} of ${u.user} is revoked.`, { key, btn: rev, running: 'Revoking', done: 'Revoked', keepDom: true, onRetry: run });
      const rev = twice('Revoke', `Revoke the device ${said} of ${u.user}`, 'final', say(h('span'), `Click again: revoke the device ${said} of ${u.user}`), run);
      rev.dataset.focus = key;
      one.append(rev);
      row.append(one);
    });
    box.append(h('span', 'ct-muted acc-when', 'Trusted devices:'), row);
    return box;
  }
  // A setup link given this visit, under its user, with Copy, until it is dismissed (it is not shown again) or used.
  function linkBox(who) {
    const box = h('div', 'finding-sub proof acc-link'), words = h('span', 'acc-grow');
    words.append(h('strong', null, '24h setup link: '), h('code', 'setup-link-url', st.links[who].url));
    const copy = app.rawButton(st.links[who].url, 'Copy', 'btn-xs');
    copy.setAttribute('aria-label', `Copy the setup link for ${who}`);
    const dismiss = btn('Dismiss', 'btn-xs btn-quiet', () => { delete st.links[who]; draw(); });
    dismiss.setAttribute('aria-label', `Dismiss the setup link for ${who}: it is not shown again`);
    box.append(words, copy, dismiss);
    return box;
  }

  // ---- No login on this device ----
  // On unless the server says false. Turning it off takes a second click: the first snaps it back on with a warning.
  function paneNoLogin() {
    const on = !(st.list && st.list.noLoginHere === false), sw = h('input', 'ct-switch'), label = h('label', 'acc-switch-name', 'No login on this device');
    sw.type = 'checkbox'; sw.id = 'acc-nologin'; sw.checked = on; sw.dataset.guard = 'final'; sw.dataset.focus = 'account:nologin';
    sw.setAttribute('role', 'switch'); sw.setAttribute('aria-checked', String(on));
    if (st.armed) sw.dataset.armed = '';
    label.htmlFor = 'acc-nologin';
    sw.addEventListener('change', () => flip(sw, on));
    const head = h('div', 'ct-between'), left = h('div', 'acc-grow'), right = h('div', 'ct-row');
    left.append(label, say(h('p', 'ct-muted'), 'A connection from `127.0.0.1` or `::1` (the machine the Board runs on) opens the Board with no login. It is on by default.'));
    right.append(app.chip(on ? 'ON' : 'OFF', on ? 'ok' : 'warn'), sw);
    head.append(left, right);
    return card(null, head, lockout(on), h('p', 'ct-muted acc-when acc-rule', 'Proxied HTTP requests with forwarding or Tailscale headers never count as this device. Turn it off when a raw TCP forward on the same machine serves the Board: it adds no headers, so its requests still come from a loopback address.'));
  }
  function lockout(on) {
    const tone = on ? (st.armed ? 'bad' : 'warn') : 'ok', v = h('div', `acc-verdict ${tone}`);
    if (on && st.armed) {
      v.setAttribute('role', 'alert');
      v.append(h('strong', null, 'Lockout warning: the switch snapped back ON.'), ' With it off, the machine the Board runs on asks for a user name and a password too, and an authenticator code from a user with codes on. Click the switch again to turn it off.');
    } else if (on) v.append(h('strong', null, 'Turning this OFF can lock you out'), ' if you do not have your password ready, and your authenticator codes when they are on.');
    else v.append('A login is needed on the machine the Board runs on too. Turn the switch ON again at any time for no login there.');
    return v;
  }
  function flip(sw, on) {
    if (on && !sw.checked && !st.armed) { st.armed = true; draw(); return; }
    st.armed = false;
    const to = sw.checked;
    // Turned off from this device, the read that follows is a 401, and the page goes to /login.
    act({ action: 'no-login-here', on: to }, () => (to ? 'This device opens the Board with no login.' : 'This device now logs in like any other.'),
      { key: 'account:nologin', btn: sw, inline: true, running: 'Saving', done: 'Saved' })
      .then((done) => { if (!done) draw(); });
  }

  // ---- open ----
  // The dialog, read again each time it opens; from: the control pressed (where Esc gives the focus back). Nothing of the
  // last read shows until /me says who is logged in now: it can be another user, not to be shown the last one's codes.
  function open(from = null, tab = null) {
    if (remote) remote.reset();
    if (voice) voice.reset();
    if (connectors) connectors.reset();
    st.voiceLoaded = false;
    st.connectorsLoaded = false;
    st.tab = tab; st.armed = false; st.read = false; st.opened += 1;
    draw();
    OV.dialog(byId('account'), 'modal', null, from);
    return load();
  }
  // a: app.js's names (parts/ct-shell.js start); overlays: window.CT_OVERLAYS.
  function start(a, overlays) {
    app = a; OV = overlays;
    remote = window.CT_ACCOUNT_REMOTE ? window.CT_ACCOUNT_REMOTE.create({
      st, app, OV, rules, byId, h, btn, twice, card, labelled, field, say, at,
      devName, devSaid, listOf, sentAs, act, draw, load, fbStart, fbApi,
    }) : null;
    voice = window.CT_ACCOUNT_VOICE ? window.CT_ACCOUNT_VOICE.create({
      st, app, OV, h, btn, card, labelled, field, draw, fbStart, fbApi,
    }) : null;
    connectors = window.CT_CONNECTORS ? window.CT_CONNECTORS.create({
      st, app, OV, rules, h, btn, twice, labelled, field, say, at, sentAs, draw, fbStart, fbApi,
    }) : null;
    if (app.zoneError) OV.toast(app.zoneError, 'bad');
    const dlg = byId('account');
    if (dlg && (voice || connectors) && typeof window.MutationObserver === 'function') {
      const obs = new window.MutationObserver(() => {
        if (dlg.hidden) {
          if (voice) voice.destroy();
          if (connectors) connectors.destroy();
        }
      });
      obs.observe(dlg, { attributes: true, attributeFilter: ['hidden'] });
    }
    const b = byId('btn-account');
    if (b) b.addEventListener('click', (e) => { e.preventDefault(); open(b); });
  }
  window.CT_ACCOUNT = { rules, start, open };
})();
