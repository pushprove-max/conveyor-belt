// SPDX-License-Identifier: Apache-2.0
// Remote access tab for Account & Security (parts/ct-account.js): manages Tailscale Serve HTTPS lifecycle
// (GET/POST /api/remote), exposure alerts, and guided 3-step QR device pairing (POST/DELETE /api/remote/pair).
// Extracted from parts/ct-account.js so both files stay well under the 1000-line limit.
// index.html loads this file immediately before parts/ct-account.js; CT_ACCOUNT.start passes the shared dialog helpers.
(() => {
  'use strict';
  // Static segno (error='m', version 4, 33x33) QR bitstrings for Tailscale's fixed mobile store links:
  // ios: https://apps.apple.com/app/tailscale/id1475387142
  // android: https://play.google.com/store/apps/details?id=io.tailscale.ipn
  const STORE_URLS = {
    ios: 'https://apps.apple.com/app/tailscale/id1475387142',
    android: 'https://play.google.com/store/apps/details?id=io.tailscale.ipn',
    desktop: 'https://tailscale.com/download',
  };
  const STORE_QR = {
    size: 33,
    ios: '/md3P8E/l5BugS6Lt0/9FdumJ7rsFL2lB/qqqv4A58gAloal0HQ6ZzjdlY2OvYG17YG6KuJLoPljbd2mTezbJdtym5nOKRxpY+qL0RKo+BSDqj//lXABgkqxH58i4eqzTntZgkbM+IBfe0b/hLor0FovkSukw8/F193RYuiGozsEKK2I/vsFjQA=',
    android: '/kh9P8EEx1BuqG1Lt1z4NduvTfLsFT5RB/qqqv4B5g0Avk5TviAiXNvi79mCzgAD2cA+FT3EaAfJHHnUKdVBUQ7E6xjjWKA2WLvPgPsOxLSR28SyZCTHTVPNJgrHCBURFx8Nqo1C+YBtTEX/jsjq0Fax8eusNY/F1RXmfuqNjMkEMz7c/ozTkQA=',
  };

  function create(ctx) {
    const { st, app, OV, rules, byId, h, btn, twice, card, labelled, field, say, at, devName, devSaid, listOf, sentAs, act, draw, load, fbStart, fbApi } = ctx;
    const { nameOk, formatPairCode, formatCountdown, decodeQrBits, installAuthUrl, remoteStateOf, installFailedLabel, trustedRowsOf } = rules;

    function stopTimer() {
      if (st.pairTimer !== null) { window.clearInterval(st.pairTimer); st.pairTimer = null; }
      if (st.installTimer !== null) { window.clearTimeout(st.installTimer); st.installTimer = null; }
    }
    function stopInstallTimer() {
      if (st.installTimer !== null) { window.clearTimeout(st.installTimer); st.installTimer = null; }
    }
    function scheduleInstallPoll() {
      stopInstallTimer();
      st.installTimer = window.setTimeout(() => {
        st.installTimer = null;
        const dlg = byId('account');
        if (!dlg || dlg.hidden || st.tab !== 'remote') return;
        loadRemote(true);
      }, 2000);
    }
    function reset() {
      stopTimer();
      Object.assign(st, {
        remote: null, remoteErr: '', remoteActionErr: '', remoteLoaded: false, remoteBusy: false, remoteEnabling: false,
        operatorCmd: '', portConflict: null, pair: null, pairMode: '', pairErr: '', pairAs: '', pairNeedMfa: false,
        showAppQrs: false, showManualInstall: false,
      });
      st.remoteSeq += 1;
    }
    // Request helper for /api/remote and /api/remote/pair: omits sentFor().as (rejected with 400 by the backend)
    // and keeps JSON 401 replies inline (e.g. mfaRequired / wrong code) instead of redirecting to /login.
    function remoteReq(method, path, body) {
      const opts = { method };
      if (method !== 'GET' && method !== 'HEAD') opts.headers = { 'Content-Type': 'application/json' };
      if (body !== undefined) opts.body = JSON.stringify(body);
      return window.fetch(path, opts).then((r) => {
        const isJson = /json/.test((r.headers && r.headers.get('Content-Type')) || '');
        if (r.status === 401 && !isJson) { app.goLogin(r); return { ok: false, status: 401, data: null, text: 'log in to manage remote access' }; }
        if (isJson) return r.json().then((d) => ({ ok: r.ok, status: r.status, data: d, text: (d && d.error) || '' }));
        return r.text().then((t) => ({ ok: r.ok, status: r.status, data: null, text: t.trim() }));
      }).catch(() => ({ ok: false, status: 0, data: null, text: 'the server did not answer' }));
    }
    function loadRemote(silent = false) {
      const opened = st.opened, seq = ++st.remoteSeq, mine = sentAs();
      st.remoteLoaded = true;
      if (!silent) { st.remoteErr = ''; st.remoteBusy = true; draw(); }
      return remoteReq('GET', '/api/remote').then((r) => {
        if (opened !== st.opened || seq !== st.remoteSeq || !mine()) return;
        st.remoteBusy = false;
        if (!r.ok || !r.data || typeof r.data !== 'object') {
          st.remote = null; st.remoteErr = r.text || `the server answered ${r.status}`;
          stopInstallTimer();
        } else {
          st.remote = r.data;
          const inst = r.data.install;
          const conflictPort = String((inst && inst.portConflict) || 443);
          const liveConflict = Boolean(r.data.ports && r.data.ports[conflictPort] && r.data.ports[conflictPort].status === 'conflict');
          if (r.data.enabled) st.portConflict = null;
          else if (inst && inst.status === 'needs-action' && inst.reason === 'port-busy' && liveConflict) {
            st.portConflict = { port: Number(conflictPort) || 443, error: inst.error || '', funnel: false };
          } else if (st.portConflict) {
            const curPort = String(st.portConflict.port || 443);
            if (!(r.data.ports && r.data.ports[curPort] && r.data.ports[curPort].status === 'conflict')) st.portConflict = null;
          }
          if (r.data.funnelActive || r.data.tcpForwardAlert) { stopTimer(); st.pair = null; st.pairMode = ''; }
          const kind = remoteStateOf(r.data, st);
          if (kind === 'installing' || kind === 'waiting-signin') scheduleInstallPoll();
          else stopInstallTimer();
        }
        draw();
      });
    }
    function runRemote(method, path, body, onReply) {
      const opened = st.opened, mine = sentAs();
      st.remoteBusy = true;
      draw();
      return remoteReq(method, path, body).then((r) => {
        if (opened !== st.opened || !mine()) return;
        st.remoteBusy = false;
        onReply(r, r.data || {});
      });
    }
    function row(...kids) {
      const el = h('div', 'ct-row-wrap');
      el.append(...kids.filter(Boolean));
      return el;
    }
    function remoteCard(title, chipText, tone, ...kids) {
      const head = h('div', 'ct-between');
      head.append(h('h3', 'acc-card-title', title), app.chip(chipText, tone));
      return card(null, head, ...kids);
    }
    function extLink(href, label) {
      const a = h('a', 'app-link', `${label} ↗`);
      a.href = href; a.target = '_blank'; a.rel = 'noopener noreferrer';
      return a;
    }
    function copyBox(text) {
      const box = h('div', 'acc-url-box');
      box.append(h('span', 'acc-url-text', text), app.rawButton(text, 'Copy', 'btn-xs'));
      return box;
    }
    function checkAgainBtn() {
      const b = btn('Check again', 'btn-sm btn-primary', () => { st.operatorCmd = ''; st.remoteActionErr = ''; loadRemote(); });
      b.id = 'acc-remote-check'; b.disabled = st.remoteBusy;
      return b;
    }
    function stepItem(n, title, ...kids) {
      const item = h('div', 'acc-step-item'), body = h('div', 'acc-step-body');
      body.append(h('span', 'acc-step-title', title), ...kids.filter(Boolean));
      item.append(h('span', 'acc-step-num', String(n)), body);
      return item;
    }
    function drawQr(canvas, matrix, px = 108) {
      const size = Array.isArray(matrix) ? matrix.length : 0;
      const quiet = 2, total = size + quiet * 2;
      canvas.width = px; canvas.height = px;
      canvas.dataset.qrSize = String(size);
      const ctx2d = typeof canvas.getContext === 'function' ? canvas.getContext('2d') : null;
      if (!ctx2d || !size) return;
      ctx2d.fillStyle = '#ffffff';
      ctx2d.fillRect(0, 0, px, px);
      const cell = px / total;
      ctx2d.fillStyle = '#111827';
      for (let r = 0; r < size; r += 1) {
        const row = matrix[r];
        for (let c = 0; c < row.length; c += 1) {
          if (row[c]) ctx2d.fillRect(Math.floor((c + quiet) * cell), Math.floor((r + quiet) * cell), Math.ceil(cell), Math.ceil(cell));
        }
      }
    }
    function qrFrame(matrix, label, id, noteEl) {
      const wrap = h('div', 'acc-qr-frame'), cv = h('canvas', 'acc-qr-canvas');
      cv.id = id; cv.setAttribute('role', 'img'); cv.setAttribute('aria-label', label);
      drawQr(cv, matrix);
      wrap.append(cv);
      if (noteEl) wrap.append(noteEl);
      return wrap;
    }
    function startPairTimer(expiresAt) {
      stopTimer();
      const exp = Date.parse(expiresAt);
      if (!Number.isFinite(exp)) return;
      st.pairTimer = window.setInterval(() => {
        const el = byId('acc-pair-ttl'), dlg = byId('account');
        if (!el || !el.isConnected || !dlg || dlg.hidden) { stopTimer(); return; }
        const left = exp - Date.now();
        if (left <= 0) { el.textContent = 'Expired'; stopTimer(); return; }
        el.textContent = `Expires in ${formatCountdown(left)}`;
      }, 1000);
    }
    function startInstall(retry = false) {
      st.remoteActionErr = '';
      st.showManualInstall = false;
      return runRemote('POST', '/api/remote/install', { action: retry ? 'retry' : 'start' }, (r, d) => {
        if (!r.ok) {
          st.remoteActionErr = r.text || `Could not start Tailscale install (${r.status}).`;
          OV.toast(st.remoteActionErr, 'bad');
          draw();
          return;
        }
        if (st.remote && d.install) st.remote = { ...st.remote, install: d.install };
        scheduleInstallPoll();
        loadRemote(true);
      });
    }
    function cancelInstall() {
      stopInstallTimer();
      st.remoteActionErr = '';
      return runRemote('POST', '/api/remote/install/cancel', {}, (r, d) => {
        if (!r.ok) {
          if (st.remote && d && d.install) st.remote = { ...st.remote, install: d.install };
          st.remoteActionErr = r.text || `Could not cancel Tailscale install (${r.status}).`;
          OV.toast(st.remoteActionErr, 'bad');
          draw();
          return;
        }
        OV.toast('Tailscale setup cancelled.');
        loadRemote();
      });
    }
    function removeTailscale() {
      stopTimer();
      st.remoteActionErr = '';
      return runRemote('POST', '/api/remote/remove', {}, (r, d) => {
        if (!r.ok) {
          st.remoteActionErr = r.text || `Could not remove Tailscale (${r.status}).`;
          OV.toast(st.remoteActionErr, 'bad');
          draw();
          return;
        }
        Object.assign(st, { operatorCmd: '', portConflict: null, pair: null, pairMode: '', pairErr: '', pairNeedMfa: false });
        const warn = Array.isArray(d.warnings) && d.warnings.length ? ` (${d.warnings[0]})` : '';
        OV.toast(`Tailscale removed.${warn}`, warn ? 'warn' : 'ok');
        loadRemote();
      });
    }
    function enableRemote(allow8443) {
      st.remoteActionErr = '';
      st.remoteEnabling = true;
      const body = allow8443 ? { action: 'enable', allowPort8443: true } : { action: 'enable' };
      return runRemote('POST', '/api/remote', body, (r, d) => {
        st.remoteEnabling = false;
        if (r.ok && d.enabled) {
          st.operatorCmd = ''; st.portConflict = null;
          OV.toast('Remote access is on.', 'ok');
          return loadRemote();
        }
        if (r.status === 202 && d.pending) {
          st.remoteActionErr = d.error || 'Waiting for Tailscale HTTPS certificate or network.';
          OV.toast(st.remoteActionErr, 'warn');
        } else if (r.status === 403 && d.permissionRequired) {
          st.operatorCmd = d.command || 'sudo tailscale set --operator=$USER';
          st.remoteActionErr = d.error || '';
        } else if (r.status === 409 && d.portConflict) {
          st.portConflict = { port: d.portConflict, error: d.error || '', funnel: Boolean(d.funnel) };
        } else if (r.status === 409 && d.tcpForwardAlert) {
          st.remoteActionErr = d.error || '';
          return loadRemote();
        } else {
          st.remoteActionErr = r.text || `Could not enable remote access (${r.status}).`;
          OV.toast(st.remoteActionErr, 'bad');
        }
        draw();
      });
    }
    function disableRemote() {
      st.remoteActionErr = '';
      return runRemote('POST', '/api/remote', { action: 'disable' }, (r) => {
        if (!r.ok) {
          st.remoteActionErr = r.text || `Could not turn off remote access (${r.status}).`;
          OV.toast(st.remoteActionErr, 'bad');
          draw();
          return;
        }
        stopTimer();
        Object.assign(st, { operatorCmd: '', portConflict: null, pair: null, pairMode: '', pairErr: '', pairNeedMfa: false });
        OV.toast('Remote access is off.');
        loadRemote();
      });
    }
    function cancelPair(b, key = 'account:remote:pair-cancel') {
      st.pairErr = '';
      const ctrl = fbStart ? fbStart(key, b, { running: 'Cancelling', done: 'Cancelled', onRetry: () => cancelPair(b, key) }) : null;
      if (b && !ctrl) return Promise.resolve();
      const opened = st.opened, mine = sentAs();
      return remoteReq('DELETE', '/api/remote/pair').then((r) => {
        if (opened !== st.opened || !mine()) { fbApi?.()?.clear(key); return; }
        if (!r.ok) {
          const msg = r.text || `Could not cancel pairing code (${r.status}).`;
          if (ctrl) ctrl.fail({ reason: msg });
          else { st.pairErr = msg; OV.toast(msg, 'bad'); draw(); }
          return;
        }
        stopTimer();
        Object.assign(st, { pair: null, pairMode: '', pairNeedMfa: false });
        if (ctrl) ctrl.ok({ detail: 'Pairing code cancelled.' });
        else OV.toast('Pairing code cancelled.');
        loadRemote();
      });
    }
    function requestPair(body, fb) {
      st.pairErr = '';
      const ctrl = fb && fbStart ? fbStart(fb.key, fb.btn, fb) : null;
      if (fb && !ctrl) return Promise.resolve();
      const opened = st.opened, mine = sentAs();
      return remoteReq('POST', '/api/remote/pair', body).then((r) => {
        if (opened !== st.opened || !mine()) { if (fb) fbApi?.()?.clear(fb.key); return; }
        const d = r.data || {};
        if (r.ok && d.code && d.qr && Array.isArray(d.qr.matrix)) {
          if (fb) fbApi?.()?.clear(fb.key);
          st.pair = d; st.pairMode = 'qr'; st.pairNeedMfa = false; st.showAppQrs = false;
          startPairTimer(d.expiresAt);
          // Refresh /users after inline first-admin creation so New code and Trusted devices see the new account.
          if (body && body.createAdmin) load();
          else draw();
          return;
        }
        if (r.status === 401 && d.mfaRequired) {
          if (fb) fbApi?.()?.clear(fb.key);
          st.pairNeedMfa = true; st.pairMode = 'setup';
          draw();
          DASH_FOCUS.focusInto(byId('acc-pair-mfa'));
          return;
        }
        if (r.status === 409 && (d.funnelActive || d.tcpForwardAlert)) {
          if (fb) fbApi?.()?.clear(fb.key);
          stopTimer();
          st.pair = null; st.pairMode = ''; st.remoteActionErr = d.error || 'Public exposure detected.';
          loadRemote();
          return;
        }
        const msg = r.text || `Could not create pairing code (${r.status}).`;
        if (ctrl) ctrl.fail({ reason: msg });
        else {
          st.pairErr = msg;
          if (st.pairMode !== 'qr') st.pairMode = 'setup';
          draw();
        }
      });
    }
    function openPairFlow(b) {
      const users = listOf(st.list && st.list.users), isLocal = st.me && st.me.local === true;
      st.pairErr = ''; st.pairNeedMfa = false; st.showAppQrs = false;
      if (isLocal && !users.length) { st.pairMode = 'setup'; draw(); return; }
      if (isLocal && users.length > 1) {
        const def = users.find((u) => u && u.password) || users[0];
        st.pairAs = st.pairAs && users.some((u) => u && u.user === st.pairAs) ? st.pairAs : (def ? def.user : '');
        st.pairMode = 'setup'; draw(); return;
      }
      const target = isLocal ? users[0] : st.me;
      if (target && target.mfa) { st.pairNeedMfa = true; st.pairMode = 'setup'; draw(); DASH_FOCUS.focusInto(byId('acc-pair-mfa')); return; }
      requestPair({}, { key: 'account:remote:pair-open', btn: b, running: 'Creating', done: 'Created', keepDom: true, onRetry: () => openPairFlow(null) });
    }
    function removalCommands(r) {
      const cmds = [];
      if (r.funnelActive) {
        const fp = ['443', '8443'].filter((p) => r.ports && r.ports[p] && r.ports[p].funnel);
        (fp.length ? fp : ['443']).forEach((p) => cmds.push(`tailscale funnel --https=${p} off`));
      }
      if (r.tcpForwardAlert) {
        const ports = listOf(r.alerts).map((a) => (String(a).match(/port\s+(\d+)/i) || [])[1]).filter(Boolean);
        const uniq = Array.from(new Set(ports));
        if (uniq.length) uniq.forEach((p) => cmds.push(`tailscale serve --tcp=${p} off`));
        else cmds.push('tailscale serve reset');
      }
      return cmds;
    }
    function pane() {
      const box = h('div', 'acc-pane');
      if (st.remoteBusy && !st.remote) { box.append(h('p', 'ct-muted', 'Checking Tailscale status…')); return box; }
      if (st.remoteErr) {
        const errBox = h('div', 'acc-verdict bad');
        errBox.append(h('strong', null, 'Could not read remote access status: '), st.remoteErr);
        box.append(card('Remote access via Tailscale', errBox, row(checkAgainBtn())));
        return box;
      }
      const r = st.remote;
      if (!r) { box.append(h('p', 'ct-muted', 'Checking Tailscale status…')); return box; }
      if (r.statusError) box.append(say(h('div', 'acc-verdict bad'), `Tailscale status error: ${r.statusError}`));
      if (r.serveError) box.append(say(h('div', 'acc-verdict bad'), `Tailscale Serve error: ${r.serveError}`));
      if (st.remoteActionErr && !st.operatorCmd) box.append(say(h('div', 'acc-verdict bad'), st.remoteActionErr));
      const kind = remoteStateOf(r, st);
      if (kind === 'alert') {
        box.append(alertCard(r));
        if (r.enabled) box.append(connectedCard(r, true));
        return box;
      }
      if (kind === 'install') box.append(installCard(r));
      else if (kind === 'installing') box.append(installProgressCard(r, false));
      else if (kind === 'waiting-signin') box.append(installProgressCard(r, true));
      else if (kind === 'install-failed') box.append(installFailedCard(r));
      else if (kind === 'not-installed') box.append(notInstalledCard(r));
      else if (kind === 'not-signed-in') box.append(notSignedInCard(r));
      else if (kind === 'https-off') box.append(httpsOffCard(r));
      else if (kind === 'operator') box.append(operatorCard());
      else if (kind === 'port-busy') box.append(portBusyCard());
      else if (kind === 'ready') box.append(readyCard(r));
      else if (st.pairMode === 'qr' && st.pair) box.append(pairGuideCard(r, st.pair));
      else { box.append(connectedCard(r, false)); if (st.pairMode === 'setup') box.append(pairSetupCard()); }
      return box;
    }
    function installCard(r) {
      const go = btn('Install Tailscale', 'btn-sm btn-primary', () => startInstall(false));
      go.id = 'acc-remote-install'; go.disabled = st.remoteBusy;
      const more = h('details', 'tk-more');
      const how = r.platform === 'Darwin'
        ? 'Installs Tailscale with Homebrew, for your user only. It starts at login. Other devices in your own Tailscale network can then also reach other programs that listen on this computer. The Board always asks them for a login.'
        : 'Downloads Tailscale from pkgs.tailscale.com into Conveyor\'s data folder, for your user only. It starts at login. Other devices in your own Tailscale network can then also reach other programs that listen on this computer. The Board always asks them for a login.';
      more.append(h('summary', null, 'What this does on this computer'), h('p', 'ct-muted acc-when', how));
      return remoteCard('Install Tailscale on this computer', 'Not installed', 'quiet',
        h('p', 'ct-muted acc-when', 'Use the Board on your phone away from home. No administrator password is needed.'),
        row(go), more);
    }
    function installStepEnd(stepNum, curStep) {
      const end = h('span', 'tk-end');
      if (stepNum < curStep) end.append(app.chip('Done', 'ok'));
      else if (stepNum === curStep) end.append(h('i', 'af-ring'));
      else end.append(h('span', 'ct-muted acc-when', 'Waiting'));
      return end;
    }
    function installProgressCard(r, waitingSignIn) {
      const inst = r.install && typeof r.install === 'object' ? r.install : {};
      const cur = waitingSignIn ? 3 : Math.min(4, Math.max(1, Number(inst.step) || 1));
      const titles = [
        [1, 'Get Tailscale', cur === 1 ? (inst.detail || 'Downloading Tailscale') : ''],
        [2, 'Start it on this computer', ''],
        [3, 'Sign in', cur === 3 ? 'Open the page, sign in and approve this computer. The Board sees it by itself.' : ''],
        [4, 'Turn on remote access', cur === 4 ? (inst.detail || '') : ''],
      ];
      const safeUrl = waitingSignIn ? installAuthUrl(inst.authUrl) : null;
      const steps = h('div', 'acc-step-list');
      titles.forEach(([n, title, detail]) => {
        const item = h('div', 'acc-step-item tk-step-item'), body = h('div', 'acc-step-body');
        body.append(h('span', 'acc-step-title', title));
        if (detail) body.append(h('p', 'ct-muted acc-when', detail));
        if (n === 3 && safeUrl && inst.authUrlReplaced) {
          body.append(h('p', 'ct-muted acc-when', 'This is a new link. The one before it no longer works.'));
        }
        item.append(h('span', 'acc-step-num', String(n)), body, installStepEnd(n, cur));
        steps.append(item);
      });
      const cancel = btn('Cancel', 'btn-sm btn-quiet', cancelInstall);
      cancel.id = 'acc-remote-cancel'; cancel.disabled = st.remoteBusy;
      const acts = h('div', 'ct-row tk-row');
      if (waitingSignIn && safeUrl) {
        const link = h('a', 'btn btn-sm btn-primary', 'Sign in to Tailscale ↗');
        link.id = 'acc-remote-signin'; link.href = safeUrl; link.target = '_blank'; link.rel = 'noopener noreferrer';
        acts.append(link);
      }
      acts.append(cancel);
      if (waitingSignIn) return remoteCard('Sign in to Tailscale', 'Waiting for you', 'warn', steps, acts);
      return remoteCard('Setting up remote access', `Step ${cur} of 4`, 'info', steps, acts);
    }
    function installFailedCard(r) {
      const inst = r.install && typeof r.install === 'object' ? r.install : {};
      const stepLabels = { 1: 'Get Tailscale', 2: 'Start it on this computer', 3: 'Sign in', 4: 'Turn on remote access' };
      const stepName = stepLabels[inst.failedStep] ? `Step ${inst.failedStep} (${stepLabels[inst.failedStep]}): ` : '';
      const verdict = say(h('div', 'acc-verdict bad'), `${stepName}${inst.error || 'Setup failed.'}`);
      verdict.setAttribute('role', 'alert');
      const retry = btn('Try again', 'btn-sm btn-primary', () => startInstall(true));
      retry.id = 'acc-remote-retry'; retry.disabled = st.remoteBusy;
      const manual = btn('Install it myself', 'btn-sm btn-quiet', () => { st.showManualInstall = true; draw(); });
      manual.id = 'acc-remote-manual';
      return remoteCard('Setting up remote access', installFailedLabel(r), 'bad', verdict, row(retry, manual));
    }
    function alertCard(r) {
      const head = h('div', 'ct-between'), chip = h('span', 'chip chip-bad');
      chip.append(h('span', 'acc-dot'), 'Public exposure detected');
      head.append(chip, h('span', 'ct-muted acc-when', 'Pairing suspended'));
      const box = h('div', 'acc-verdict bad');
      box.setAttribute('role', 'alert');
      const title = r.funnelActive ? 'Tailscale Funnel is enabled.' : 'A raw TCP forward points to the Board.';
      const detail = listOf(r.alerts).join(' ');
      box.append(h('strong', null, title), detail ? ` ${detail}` : ' Conveyor refuses Funnel requests.');
      const cmds = removalCommands(r), acts = h('div', 'ct-row-wrap');
      acts.append(checkAgainBtn());
      if (r.enabled || r.ownedPort) {
        const off = btn('Turn off remote access', 'btn-sm btn-bad', disableRemote);
        off.disabled = st.remoteBusy; acts.append(off);
      }
      return card(null, head, box, ...cmds.map(copyBox), acts);
    }
    function notInstalledCard(r) {
      const links = h('div', 'acc-app-links');
      links.append(extLink('https://tailscale.com/download/mac', 'Download for macOS'),
        extLink('https://tailscale.com/download/linux', 'Download for Linux'),
        extLink('https://tailscale.com/download', 'All platforms'));
      const inst = r && r.install && typeof r.install === 'object' ? r.install : null;
      const back = st.showManualInstall && r && (r.installSupported || (inst && inst.status === 'failed'))
        ? btn('Back', 'btn-sm btn-quiet', () => { st.showManualInstall = false; draw(); }) : null;
      return remoteCard('Install Tailscale on this computer', 'Not installed', 'quiet',
        h('p', 'ct-muted acc-when', 'Install Tailscale on this computer, or run this script on Linux:'),
        links, copyBox('curl -fsSL https://tailscale.com/install.sh | sh'), row(checkAgainBtn(), back));
    }
    function notSignedInCard(r) {
      return remoteCard('Sign in to Tailscale', r.backendState ? `Not signed in (${r.backendState})` : 'Not signed in', 'warn',
        h('p', 'ct-muted acc-when', 'On macOS, open Tailscale from the menu bar and click Log in.'),
        h('p', 'ct-muted acc-when', 'On Linux, run:'), copyBox('sudo tailscale up'),
        row(checkAgainBtn()));
    }
    function httpsOffCard(r) {
      const steps = h('div', 'acc-step-list'), links = h('div', 'acc-app-links');
      steps.append(
        stepItem(1, 'Open Tailscale DNS settings', h('p', 'ct-muted acc-when', 'Go to the DNS page in your Tailscale admin console.')),
        stepItem(2, 'Turn on MagicDNS and HTTPS Certificates', h('p', 'ct-muted acc-when', r.magicDns ? 'MagicDNS is already on. Click Enable HTTPS under HTTPS Certificates.' : 'Enable MagicDNS, then click Enable HTTPS under HTTPS Certificates.')),
        stepItem(3, 'Check again', h('p', 'ct-muted acc-when', 'Return here and click Check again once both settings are on.')));
      links.append(extLink('https://login.tailscale.com/admin/dns', 'Open login.tailscale.com/admin/dns'),
        extLink('https://tailscale.com/kb/1153/enabling-https', 'HTTPS setup guide'));
      return remoteCard('Enable HTTPS certificates in Tailscale', '1-time setting', 'warn', steps, links,
        h('p', 'ct-muted acc-when', 'Enabling HTTPS publishes this device name in public Certificate Transparency logs.'),
        row(checkAgainBtn()));
    }
    function operatorCard() {
      return remoteCard('Permission needed on Linux', '1-time command', 'warn',
        st.remoteActionErr ? say(h('p', 'acc-err'), st.remoteActionErr) : null,
        h('p', 'ct-muted acc-when', 'Run this command once so your user can manage Tailscale Serve without sudo:'),
        copyBox(st.operatorCmd), row(checkAgainBtn()));
    }
    function portBusyCard() {
      const waitingCert = st.remoteEnabling && st.remote && st.remote.managed === true;
      const warn = h('div', 'acc-verdict warn'), use8443 = btn(waitingCert ? 'Getting the certificate from Tailscale' : 'Use port 8443', 'btn-sm btn-primary', () => enableRemote(true));
      warn.append(h('span', null, 'Another app uses port 443 on this hostname. Conveyor can use port '), h('strong', null, '8443'),
        ', but browsers share cookies across ports on the same hostname. Continue only if you trust that app.');
      if (st.portConflict && st.portConflict.error) warn.append(say(h('div', 'acc-when'), st.portConflict.error));
      use8443.id = 'acc-remote-8443'; use8443.disabled = st.remoteBusy;
      return remoteCard('Port 443 is already in use', 'Action needed', 'warn', warn,
        row(use8443, btn('Cancel', 'btn-sm btn-quiet', () => { st.portConflict = null; draw(); })));
    }
    function readyCard(r) {
      const waitingCert = st.remoteEnabling && r.managed === true;
      const summary = h('p', 'ct-muted acc-when'), go = btn(waitingCert ? 'Getting the certificate from Tailscale' : 'Turn on remote access', 'btn-sm btn-primary', () => enableRemote(false));
      const p443 = r.ports && r.ports['443'] && r.ports['443'].status === 'conflict' ? 'Port 443 busy' : 'Port 443 available';
      summary.append('Tailscale connected (', h('span', 'ct-mono', r.fqdn), `) · MagicDNS & HTTPS ready · ${p443} · Funnel off.`);
      go.id = 'acc-remote-on'; go.disabled = st.remoteBusy;
      return remoteCard('Remote access via Tailscale', 'Off', 'quiet', summary, row(go, checkAgainBtn()));
    }
    function connectedCard(r, suspended) {
      const head = h('div', 'ct-between'), left = h('div', 'ct-row-wrap'), badge = h('span', 'chip chip-ok');
      badge.append(h('span', 'acc-dot'), 'Connected');
      const managed = r.managed === true;
      if (managed) {
        head.append(h('h3', 'acc-card-title', 'Remote access'), badge);
      } else {
        left.append(badge, h('span', 'ct-muted acc-when', 'Private Tailscale · Verified HTTPS'));
        const off = btn('Turn off', 'btn-xs btn-quiet', disableRemote);
        off.id = 'acc-remote-off'; off.disabled = st.remoteBusy;
        head.append(left, off);
      }
      const managedNote = managed ? h('p', 'ct-muted acc-when', 'Only devices in your Tailscale network can open this address.') : null;
      const managedActs = managed ? h('div', 'ct-row tk-row') : null;
      if (managedActs) {
        if (!suspended) {
          const pairBtn = btn('Pair a phone', 'btn-sm btn-primary', () => openPairFlow(pairBtn));
          pairBtn.id = 'acc-pair-open'; pairBtn.dataset.focus = 'account:remote:pair-open'; pairBtn.disabled = st.remoteBusy;
          managedActs.append(pairBtn);
        }
        const off = btn('Turn off', 'btn-sm btn-quiet', disableRemote);
        off.id = 'acc-remote-off'; off.disabled = st.remoteBusy;
        const rm = twice('Remove Tailscale', 'Remove Tailscale from this computer', 'final',
          'Click again: sign out and remove Tailscale', removeTailscale);
        rm.id = 'acc-remote-remove'; rm.classList.remove('btn-xs'); rm.classList.add('btn-sm', 'btn-quiet');
        rm.disabled = st.remoteBusy;
        managedActs.append(off, rm);
      }
      const devHead = h('div', 'ct-between');
      devHead.append(h('h3', 'acc-card-title', 'Paired & trusted devices'));
      if (!suspended && !managed) {
        const pairBtn = btn('+ Pair a device', 'btn-sm btn-primary', () => openPairFlow(pairBtn));
        pairBtn.id = 'acc-pair-open'; pairBtn.dataset.focus = 'account:remote:pair-open'; pairBtn.disabled = st.remoteBusy;
        devHead.append(pairBtn);
      }
      const activeNote = !suspended && r.activePairing ? activePairNotice(r.activePairing) : null;
      const rows = trustedRowsOf(st.list), devBox = h('div', 'acc-pane');
      if (!rows.length) devBox.append(h('p', 'ct-muted acc-when', 'No trusted devices yet.'));
      rows.forEach(({ user, device: d }) => {
        const line = h('div', 'acc-dev-row ct-between'), info = h('div'), name = h('div', 'ct-row-wrap');
        name.append(say(h('strong', 'acc-dev-name'), devName(d)));
        if (d.current) name.append(app.chip('This device', 'info'));
        const meta = h('div', 'ct-muted acc-when');
        meta.append(`${user} · `, h('span', 'ct-mono', d.id), ` · Last used ${d.used ? at(d.used) : 'not recorded'}`);
        info.append(name, meta);
        const key = `account:users:${user}:revoke:${d.id}`;
        const run = () => act({ action: 'revoke', user, device: d.id }, () => `The device ${devSaid(d)} of ${user} is revoked.`, { key, btn: rev, running: 'Revoking', done: 'Revoked', keepDom: true, onRetry: run });
        const rev = twice('Revoke', `Revoke the device ${devSaid(d)} of ${user}`, 'final', say(h('span'), `Click again: revoke the device ${devSaid(d)} of ${user}`), run);
        rev.dataset.focus = key;
        line.append(info, rev); devBox.append(line);
      });
      return card(null, head, managedNote, r.origin ? copyBox(r.origin) : null, managedActs, activeNote, devHead, devBox);
    }
    function activePairNotice(ap) {
      const row = h('div', 'acc-verdict ct-between'), msg = h('span', 'acc-when');
      msg.append('Active pairing code for ', h('strong', null, ap.user), ` (expires ${at(ap.expiresAt)}).`);
      const cancel = btn('Cancel code', 'btn-xs btn-quiet', () => cancelPair(cancel, 'account:remote:pair-cancel-active'));
      cancel.dataset.focus = 'account:remote:pair-cancel-active';
      row.append(msg, cancel);
      return row;
    }
    function pairSetupCard() {
      const users = listOf(st.list && st.list.users), isLocal = st.me && st.me.local === true;
      const err = st.pairErr ? say(h('p', 'acc-err'), st.pairErr) : null;
      if (err) err.setAttribute('role', 'alert');
      const cancel = btn('Cancel', 'btn-sm btn-quiet', () => {
        const af = fbApi?.();
        if (af) { af.clear('account:remote:pair-create'); af.clear('account:remote:pair-show'); }
        st.pairMode = ''; st.pairErr = ''; st.pairNeedMfa = false; draw();
      });
      if (isLocal && !users.length) {
        const form = h('form', 'acc-pane');
        const u = field('acc-pair-new-user', 'text', 'off', 'admin');
        const p = field('acc-pair-new-pw', 'password', 'new-password', 'Min 8 characters');
        const p2 = field('acc-pair-new-pw2', 'password', 'new-password', 'Repeat password');
        u.classList.add('ct-mono'); u.maxLength = 40;
        const go = h('button', 'btn btn-sm btn-primary', 'Create account & show QR');
        const key = 'account:remote:pair-create';
        go.type = 'submit'; go.dataset.focus = key; go.disabled = st.remoteBusy;
        form.append(labelled('Username', u), labelled('Password (min 8 chars)', p), labelled('Confirm password', p2), err || '', row(go, cancel));
        form.addEventListener('submit', (e) => {
          e.preventDefault();
          const who = u.value.trim();
          const fail = (msg) => { fbStart?.(key, go, { running: 'Creating', done: 'Created', keepDom: true })?.fail({ reason: msg }); };
          if (!nameOk(who)) { fail('A user name has 1 to 40 characters: letters, digits, ., _ or -.'); return; }
          if (p.value.length < 8) { fail('The password needs at least 8 characters.'); return; }
          if (p.value !== p2.value) { fail('The password and its confirmation differ.'); return; }
          requestPair({ createAdmin: { user: who, password: p.value } }, { key, btn: go, running: 'Creating', done: 'Created', keepDom: true });
        });
        return card('Create your first admin account', h('p', 'ct-muted acc-when', 'No Board user exists yet. Create the first admin account to pair this device.'), form);
      }
      const form = h('form', 'acc-pane');
      const picked = isLocal && users.length > 1 ? users.find((x) => x && x.user === st.pairAs) : (isLocal ? users[0] : st.me);
      if (isLocal && users.length > 1) {
        const sel = h('select', 'field ct-mono');
        sel.id = 'acc-pair-as';
        users.forEach((x) => {
          const o = h('option', null, `${x.user} (${x.role})${x.password ? '' : ' (no password)'}`);
          o.value = x.user; o.selected = x.user === st.pairAs; o.disabled = !x.password;
          sel.append(o);
        });
        sel.addEventListener('change', () => { fbApi?.()?.clear('account:remote:pair-show'); st.pairAs = sel.value; st.pairErr = ''; st.pairNeedMfa = false; draw(); });
        form.append(labelled('Pair as', sel));
      }
      const needMfa = st.pairNeedMfa || Boolean(picked && picked.mfa);
      let mfaInput = null;
      if (needMfa) {
        mfaInput = field('acc-pair-mfa', 'text', 'one-time-code', '000000');
        mfaInput.classList.add('ct-mono', 'acc-code'); mfaInput.inputMode = 'text'; mfaInput.maxLength = 24;
        form.append(labelled('Authenticator or recovery code', mfaInput));
      }
      const go = h('button', 'btn btn-sm btn-primary', 'Show pairing QR');
      const key = 'account:remote:pair-show';
      go.type = 'submit'; go.id = 'acc-pair-show'; go.dataset.focus = key; go.disabled = st.remoteBusy;
      form.append(err || '', row(go, cancel));
      form.addEventListener('submit', (e) => {
        e.preventDefault();
        const body = {};
        if (isLocal && users.length > 1) body.asUser = st.pairAs;
        if (needMfa) {
          const c = mfaInput.value.replace(/\s+/g, '');
          if (!c) {
            fbStart?.(key, go, { running: 'Creating', done: 'Created', keepDom: true })?.fail({ reason: 'Enter your authenticator or recovery code.' });
            DASH_FOCUS.focusInto(mfaInput);
            return;
          }
          body.code = c;
        }
        requestPair(body, { key, btn: go, running: 'Creating', done: 'Created', keepDom: true });
      });
      return card('Pair a device', form);
    }
    function pairGuideCard(r, pair) {
      const head = h('div', 'ct-between'), left = h('div', 'ct-row-wrap'), badge = h('span', 'chip chip-ok');
      badge.append(h('span', 'acc-dot'), 'Connected');
      left.append(badge, r.fqdn ? h('span', 'ct-mono acc-when ct-muted', r.fqdn) : null);
      const done = btn('Done', 'btn-xs btn-quiet', () => {
        const af = fbApi?.();
        if (af) { af.clear('account:remote:pair-new'); af.clear('account:remote:pair-cancel'); }
        stopTimer(); st.pairMode = ''; st.pair = null; st.showAppQrs = false; loadRemote();
      });
      done.id = 'acc-pair-done'; head.append(left, done);
      const steps = h('div', 'acc-step-list');
      // Step 1: plain download/sign-in/Connect steps with zero URLs or tailnet jargon in prose.
      const s1Desc = h('p', 'ct-muted acc-when');
      s1Desc.append('Download Tailscale on the phone, tablet, or computer you want to connect. Open the app, sign in with the same Tailscale account you use on this computer, and tap ', h('strong', null, 'Connect'), ' (tap ', h('strong', null, 'Allow'), ' if asked to add a VPN. That adds the device automatically).');
      const appLinks = h('div', 'acc-app-links');
      const qrToggle = btn('Scan to download app', 'btn-xs btn-quiet', () => { st.showAppQrs = !st.showAppQrs; draw(); });
      qrToggle.id = 'acc-pair-store-qrs'; qrToggle.setAttribute('aria-expanded', String(st.showAppQrs));
      appLinks.append(extLink(STORE_URLS.ios, 'iPhone & iPad (App Store)'), extLink(STORE_URLS.android, 'Android (Google Play)'), extLink(STORE_URLS.desktop, 'Mac / Windows / Linux'), qrToggle);
      const storeRow = st.showAppQrs ? h('div', 'acc-store-qrs') : null;
      if (storeRow) {
        storeRow.append(qrFrame(decodeQrBits(STORE_QR.ios, STORE_QR.size), 'App Store QR code for Tailscale', 'acc-qr-ios', h('span', 'acc-qr-cap', 'iPhone & iPad')),
          qrFrame(decodeQrBits(STORE_QR.android, STORE_QR.size), 'Google Play QR code for Tailscale', 'acc-qr-android', h('span', 'acc-qr-cap', 'Android')));
      }
      // Step 2: pairing canvas QR, formatted 8-char code, copy link, countdown, New code, Cancel.
      const formatted = formatPairCode(pair.code), ttl = h('span', 'acc-qr-cap', `Expires in ${formatCountdown(Date.parse(pair.expiresAt) - Date.now())}`);
      ttl.id = 'acc-pair-ttl';
      const grid = h('div', 'acc-qr-grid'), col = h('div', 'acc-pane');
      const codeBox = h('div', 'acc-pair-code');
      codeBox.append(h('span', null, formatted), app.rawButton(formatted, 'Copy', 'btn-xs'));
      const whoLine = h('span', 'ct-muted acc-when');
      whoLine.append('Pairing as ', h('strong', null, pair.user), ' · 5 wrong tries void this code');
      const acts = h('div', 'ct-row-wrap');
      const newBtn = btn('New code', 'btn-xs', () => {
        const users = listOf(st.list && st.list.users);
        const u = users.find((x) => x && x.user === pair.user) || (st.me && st.me.user === pair.user ? st.me : null);
        if (u && u.mfa) { stopTimer(); st.pair = null; st.pairAs = pair.user; st.pairNeedMfa = true; st.pairMode = 'setup'; draw(); DASH_FOCUS.focusInto(byId('acc-pair-mfa')); }
        else requestPair(st.me && st.me.local === true && users.length > 1 ? { asUser: pair.user } : {}, { key: 'account:remote:pair-new', btn: newBtn, running: 'Creating', done: 'Created', keepDom: true });
      });
      newBtn.id = 'acc-pair-new'; newBtn.dataset.focus = 'account:remote:pair-new'; newBtn.disabled = st.remoteBusy;
      const cancel = btn('Cancel', 'btn-xs btn-quiet', () => cancelPair(cancel, 'account:remote:pair-cancel'));
      cancel.id = 'acc-pair-cancel'; cancel.dataset.focus = 'account:remote:pair-cancel'; cancel.disabled = st.remoteBusy;
      acts.append(app.rawButton(pair.url, 'Copy pairing link', 'btn-xs'), newBtn, cancel);
      col.append(h('span', 'ct-muted acc-when', 'One-time pairing code (single use):'), codeBox, whoLine, acts);
      if (st.pairErr) col.append(say(h('p', 'acc-err'), st.pairErr));
      grid.append(qrFrame(pair.qr.matrix, 'Pairing QR code', 'acc-qr-pair', ttl), col);
      // Step 3: iPhone/iPad Home Screen vs Android/desktop trust.
      const iosP = h('p', 'ct-muted acc-when');
      iosP.append(h('strong', null, 'iPhone & iPad (recommended for push alerts): '), 'Tap ', h('strong', null, 'Copy code'), ' in Safari, tap ', h('strong', null, 'Share → Add to Home Screen'), ', open ', h('strong', null, 'Conveyor'), ' from your Home Screen, and paste the code.');
      const otherP = h('p', 'ct-muted acc-when');
      otherP.append(h('strong', null, 'Android or desktop browser: '), 'Tap ', h('strong', null, 'Trust this device'), ' to sign in right away.');
      steps.append(
        stepItem(1, 'Get the Tailscale app & sign in on your other device', s1Desc, appLinks, storeRow),
        stepItem(2, "Scan this QR code with your phone's Camera", h('p', 'ct-muted acc-when', 'Point your Camera app at the QR code and tap the notification to open Conveyor. Pairing another computer? Copy the pairing link or enter the code below.'), grid),
        stepItem(3, 'Finish signing in on your device', iosP, otherP));
      // Separate Security note disclosing 1-year role and terminal access when applicable.
      const sec = h('div', 'acc-verdict warn'), secText = h('span');
      sec.id = 'acc-pair-security';
      const roleLabel = pair.role === 'admin' ? 'Administrator access' : 'Member access';
      secText.append('This device will sign in as ', h('strong', null, pair.user), ' for 1 year',
        pair.terminalsAllowed ? ' and can open terminals on this computer.' : ' with no terminal access.',
        ' You can revoke it any time under ', h('strong', null, 'Trusted devices'), '.');
      const secLine = h('div');
      secLine.append(secText);
      sec.append(h('strong', null, `Security note · ${roleLabel}`), secLine);
      return card(null, head, steps, sec);
    }

    return { pane, load: loadRemote, reset, stopTimer };
  }

  window.CT_ACCOUNT_REMOTE = { create };
})();
