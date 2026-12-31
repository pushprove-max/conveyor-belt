// SPDX-License-Identifier: Apache-2.0
// Two-Way Connectors tab for Account & Security (parts/ct-account.js): manages outbound-only Telegram, Slack,
// Discord, and macOS iMessage connectors via GET /api/connectors and POST /api/connectors/{configure,pair,test,toggles,revoke}.
// index.html loads this file before parts/ct-account.js; CT_ACCOUNT.start passes the shared dialog helpers.
(() => {
  'use strict';

  const PROVIDERS = [
    {
      id: 'telegram',
      label: 'Telegram',
      transport: 'HTTPS long-poll',
      creds: [
        { key: 'botToken', label: 'Bot token', type: 'password', placeholder: 'Paste Telegram bot token' },
      ],
      pairHint: 'Send /pair <code> to your Telegram bot to finish pairing.',
    },
    {
      id: 'slack',
      label: 'Slack',
      transport: 'Socket Mode WSS',
      creds: [
        { key: 'botToken', label: 'Bot token', type: 'password', placeholder: 'xoxb-…' },
        { key: 'appToken', label: 'App-level token', type: 'password', placeholder: 'xapp-…' },
      ],
      pairHint: 'Send /pair <code> in a direct message with your Slack app.',
    },
    {
      id: 'discord',
      label: 'Discord',
      transport: 'Gateway WSS',
      creds: [
        { key: 'botToken', label: 'Bot token', type: 'password', placeholder: 'Paste Discord bot token' },
      ],
      pairHint: 'Send /pair <code> in a direct message with your Discord bot.',
    },
    {
      id: 'imessage',
      label: 'iMessage',
      transport: 'macOS chat.db + Messages',
      creds: [
        { key: 'dbPath', label: 'chat.db path (optional)', type: 'text', placeholder: '~/Library/Messages/chat.db' },
      ],
      pairHint: 'Send /pair <code> via iMessage to the Mac running the Board.',
    },
  ];

  const TIERS = [
    {
      key: 'richContent',
      title: '1 · Rich notifications & screenshots',
      desc: 'Include question text and Before/After images (off = minimized link only).',
    },
    {
      key: 'decisionReplies',
      title: '2 · Answer Needs You decisions',
      desc: 'Single-use expiring tokens bound to askedAt and paired owner ID.',
    },
    {
      key: 'commands',
      title: '3 · Belt & Foreman commands',
      desc: 'status, pause, resume, push, file held issue, tell foreman.',
    },
    {
      key: 'directApprovals',
      title: '4 · Direct 2-tap approvals',
      desc: 'Patch-hash bound visible-change & pipeline approval with 2-tap Confirm.',
    },
  ];

  const WS_REMEDIATION = 'wsproto is not installed in the Board Python environment; run /conveyor-belt:setup to enable Slack and Discord outbound WebSockets.';
  const FDA_REMEDIATION = 'Open System Settings › Privacy & Security › Full Disk Access, add the Terminal or Python binary that runs the Board so it can read ~/Library/Messages/chat.db, restart the Board, and click Test.';
  const AUTO_REMEDIATION = 'Open System Settings › Privacy & Security › Automation, allow the Board host app to control Messages, and click Test.';
  const LINUX_NOTICE = 'iMessage requires a macOS host and is unavailable on Linux.';

  const metaOf = (id) => PROVIDERS.find((p) => p.id === id) || null;
  const pairRemainingMs = (pair, nowMs) => {
    if (!pair || !pair.expiresAt) return 0;
    const exp = Date.parse(pair.expiresAt);
    return Number.isFinite(exp) ? Math.max(0, exp - nowMs) : 0;
  };
  const isCredConfigured = (item, key) => Boolean(item && item.credentials && item.credentials[key] && item.credentials[key].configured);
  const credHint = (item, key) => {
    const c = item && item.credentials && item.credentials[key];
    return c && c.configured && typeof c.hint === 'string' && c.hint ? c.hint : '';
  };

  function statusOf(item, pair = null, nowMs = Date.now()) {
    const it = item && typeof item === 'object' ? item : {};
    const ls = it.lastStatus && typeof it.lastStatus === 'object' ? it.lastStatus : null;
    const p = it.provider;
    if (p === 'imessage' && ((ls && ls.status === 'unsupported-os') || (it.platform && it.platform !== 'darwin'))) {
      return { key: 'unavailable', label: 'Unavailable', longLabel: 'Unavailable on Linux', tone: 'quiet' };
    }
    if ((p === 'slack' || p === 'discord') && (it.wsprotoAvailable === false || (ls && ls.status === 'wsproto-missing'))) {
      return { key: 'wsproto-missing', label: 'Needs wsproto', longLabel: 'Needs wsproto', tone: 'warn' };
    }
    if (p === 'imessage' && ls && ls.status === 'fda-missing') {
      return { key: 'fda-missing', label: 'Needs FDA', longLabel: 'Needs Full Disk Access', tone: 'warn' };
    }
    if (p === 'imessage' && ls && ls.status === 'automation-missing') {
      return { key: 'automation-missing', label: 'Needs Automation', longLabel: 'Needs Messages Automation', tone: 'warn' };
    }
    if (ls && ls.status === 'conflict') {
      return { key: 'conflict', label: 'Needs attention', longLabel: 'Poller conflict', tone: 'bad' };
    }
    if (ls && ls.ok === false) {
      return { key: 'error', label: 'Needs attention', longLabel: 'Needs attention', tone: 'bad' };
    }
    if (pair && pair.code && pairRemainingMs(pair, nowMs) > 0) {
      return { key: 'pairing', label: 'Pairing', longLabel: 'Pairing', tone: 'info' };
    }
    if (!it.enabled) return { key: 'off', label: 'Off', longLabel: 'Off', tone: 'quiet' };
    if (it.paired) return { key: 'connected', label: 'Connected', longLabel: 'Connected', tone: 'ok' };
    if (ls && (ls.status === 'pairing' || ls.status === 'ok')) {
      return { key: 'pairing', label: 'Pairing', longLabel: 'Pairing', tone: 'info' };
    }
    return { key: 'connecting', label: 'Connecting', longLabel: 'Connecting', tone: 'info' };
  }

  function remediationOf(item) {
    const it = item && typeof item === 'object' ? item : {};
    const ls = it.lastStatus && typeof it.lastStatus === 'object' ? it.lastStatus : null;
    const p = it.provider;
    if (p === 'imessage' && ((ls && ls.status === 'unsupported-os') || (it.platform && it.platform !== 'darwin'))) {
      return { tone: 'info', title: 'Unavailable on Linux', text: (ls && ls.reason) || LINUX_NOTICE };
    }
    if ((p === 'slack' || p === 'discord') && (it.wsprotoAvailable === false || (ls && ls.status === 'wsproto-missing'))) {
      return { tone: 'warn', title: 'Missing wsproto dependency', text: it.wsprotoNote || (ls && ls.reason) || WS_REMEDIATION };
    }
    if (p === 'imessage' && ls && ls.status === 'fda-missing') {
      return { tone: 'warn', title: 'Needs Full Disk Access', text: ls.reason ? `${FDA_REMEDIATION} Details: ${ls.reason}` : FDA_REMEDIATION };
    }
    if (p === 'imessage' && ls && ls.status === 'automation-missing') {
      return { tone: 'warn', title: 'Needs Messages Automation', text: ls.reason ? `${AUTO_REMEDIATION} Details: ${ls.reason}` : AUTO_REMEDIATION };
    }
    if (ls && ls.status === 'conflict') {
      return { tone: 'bad', title: 'Poller or webhook conflict', text: ls.reason || 'Another poller or webhook is active for this bot token. Clear it and click Test.' };
    }
    if (ls && ls.ok === false) {
      return { tone: 'bad', title: 'Connection needs attention', text: ls.reason || 'Connector check failed. Verify credentials and click Test.' };
    }
    return null;
  }

  // Build POST /api/connectors/configure payload without `as`, omitting untouched secret fields.
  function configurePayload(provider, draft, cleared) {
    const meta = metaOf(provider);
    const body = { provider };
    const d = draft && typeof draft === 'object' ? draft : {};
    if (typeof d.origin === 'string') body.origin = d.origin.trim();
    if (typeof d.defaultRepo === 'string') body.defaultRepo = d.defaultRepo.trim();
    const creds = {};
    const clr = cleared instanceof Set ? cleared : new Set();
    if (meta) {
      meta.creds.forEach(({ key }) => {
        if (clr.has(key)) {
          creds[key] = '';
        } else if (d.creds && typeof d.creds[key] === 'string' && d.creds[key].trim()) {
          creds[key] = d.creds[key].trim();
        }
      });
    }
    if (Object.keys(creds).length) body.credentials = creds;
    return body;
  }

  const rules = {
    PROVIDERS,
    TIERS,
    WS_REMEDIATION,
    FDA_REMEDIATION,
    AUTO_REMEDIATION,
    LINUX_NOTICE,
    metaOf,
    pairRemainingMs,
    isCredConfigured,
    credHint,
    statusOf,
    remediationOf,
    configurePayload,
  };

  function create(ctx) {
    const { st, app, OV, rules: accRules, h, btn, twice, labelled, field, say, at, sentAs, draw, fbStart, fbApi } = ctx;
    const nowMs = () => (typeof app.now === 'function' ? app.now() : Date.now());

    const cs = {
      loaded: false,
      busy: false,
      err: '',
      actionErr: '',
      savedNote: '',
      items: [],
      selected: 'telegram',
      drafts: Object.create(null),
      pairs: Object.create(null),
      testNotes: Object.create(null),
      pairTimer: null,
      seq: 0,
    };

    function stopTimer() {
      if (cs.pairTimer !== null) {
        window.clearInterval(cs.pairTimer);
        cs.pairTimer = null;
      }
    }

    function chipInfoOf(item, stInfo) {
      if (item.paired && stInfo.key === 'connected') return { word: `Paired · ${item.paired.peerId}`, tone: 'ok' };
      return { word: stInfo.longLabel, tone: stInfo.tone };
    }

    function updateStatusFor(provider, now) {
      const item = itemOf(provider);
      const meta = metaOf(provider);
      const stInfo = statusOf(item, cs.pairs[provider], now);
      const selBtn = document.getElementById(`conn-select-${provider}`);
      if (selBtn) {
        const wantText = `${meta ? meta.label : provider} · ${stInfo.label}`;
        if (selBtn.dataset.connStatus !== stInfo.key) selBtn.dataset.connStatus = stInfo.key;
        if (selBtn.textContent !== wantText) selBtn.textContent = wantText;
      }
      if (provider === cs.selected) {
        const chipEl = document.getElementById(`conn-status-chip-${provider}`);
        if (chipEl) {
          const ci = chipInfoOf(item, stInfo);
          const tag = `${ci.tone}:${ci.word}`;
          if (chipEl.dataset.connChip !== tag) {
            const next = app.chip(ci.word, ci.tone);
            next.id = chipEl.id;
            next.dataset.connChip = tag;
            chipEl.replaceWith(next);
          }
        }
      }
    }

    function tickPairTimer() {
      const dlg = document.getElementById('account');
      if (st.tab !== 'connectors' || !dlg || dlg.hidden) { stopTimer(); return; }
      const now = nowMs();
      const curPair = cs.pairs[cs.selected];
      const timerEl = document.getElementById(`conn-pair-timer-${cs.selected}`);
      if (timerEl && timerEl.isConnected && curPair && curPair.code) {
        const rem = pairRemainingMs(curPair, now);
        timerEl.textContent = rem > 0 ? `Expires in ${accRules.formatCountdown(rem)}` : 'Expired';
      }
      let stillLive = false;
      PROVIDERS.forEach(({ id }) => {
        const p = cs.pairs[id];
        if (!p || !p.code) return;
        if (pairRemainingMs(p, now) > 0) stillLive = true;
        else updateStatusFor(id, now);
      });
      if (!stillLive) stopTimer();
    }

    function ensureTimer() {
      const hasLive = Object.values(cs.pairs).some((p) => pairRemainingMs(p, nowMs()) > 0);
      if (!hasLive) {
        stopTimer();
        return;
      }
      const dlg = document.getElementById('account');
      if (st.tab !== 'connectors' || !dlg || dlg.hidden) return;
      if (cs.pairTimer !== null) return;
      cs.pairTimer = window.setInterval(tickPairTimer, 1000);
    }

    function reset() {
      stopTimer();
      cs.loaded = false;
      cs.busy = false;
      cs.err = '';
      cs.actionErr = '';
      cs.savedNote = '';
      cs.items = [];
      cs.selected = 'telegram';
      cs.drafts = Object.create(null);
      cs.pairs = Object.create(null);
      cs.testNotes = Object.create(null);
      cs.seq += 1;
    }

    function destroy() {
      stopTimer();
    }

    // Request helper for /api/connectors*: never sends sentFor().as (rejected with 400 by the strict allowlist)
    // and parses JSON replies on non-2xx statuses (e.g. 502 from /api/connectors/test).
    function connReq(method, path, body) {
      const opts = { method };
      if (method !== 'GET' && method !== 'HEAD') opts.headers = { 'Content-Type': 'application/json' };
      if (body !== undefined) opts.body = JSON.stringify(body);
      return window.fetch(path, opts).then((r) => {
        const isJson = /json/.test((r.headers && r.headers.get('Content-Type')) || '');
        if (r.status === 401 && !isJson) {
          app.goLogin(r);
          return { ok: false, status: 401, data: null, text: 'log in to manage connectors' };
        }
        if (isJson) {
          return r.json().then((d) => ({
            ok: r.ok,
            status: r.status,
            data: d,
            text: (d && (d.error || d.reason)) || '',
          }));
        }
        return r.text().then((t) => ({ ok: r.ok, status: r.status, data: null, text: t.trim() }));
      }).catch(() => ({ ok: false, status: 0, data: null, text: 'the server did not answer' }));
    }

    function itemOf(provider) {
      return cs.items.find((x) => x && x.provider === provider) || {
        provider,
        label: metaOf(provider)?.label || provider,
        enabled: false,
        origin: '',
        defaultRepo: '',
        credentials: {},
        toggles: { notifications: true, richContent: false, decisionReplies: false, commands: false, directApprovals: false },
        paired: null,
        lastStatus: null,
        wsprotoAvailable: true,
        wsprotoNote: '',
      };
    }

    function draftOf(provider, item) {
      if (!cs.drafts[provider]) {
        cs.drafts[provider] = {
          origin: item.origin || '',
          defaultRepo: item.defaultRepo || '',
          creds: Object.create(null),
          cleared: new Set(),
        };
      }
      return cs.drafts[provider];
    }

    function replaceItem(updated) {
      if (!updated || !updated.provider) return;
      const idx = cs.items.findIndex((x) => x && x.provider === updated.provider);
      if (idx >= 0) cs.items[idx] = updated;
      else cs.items.push(updated);
    }

    function load(silent = false) {
      const opened = st.opened;
      const seq = ++cs.seq;
      const mine = sentAs();
      cs.loaded = true;
      if (!silent) {
        cs.busy = true;
        cs.err = '';
        cs.actionErr = '';
        draw();
      }
      return connReq('GET', '/api/connectors').then((r) => {
        if (opened !== st.opened || seq !== cs.seq || !mine()) return;
        cs.busy = false;
        if (!r.ok || !r.data || !Array.isArray(r.data.connectors)) {
          cs.items = [];
          cs.err = r.text || `the server answered ${r.status}`;
        } else {
          cs.items = r.data.connectors;
          cs.err = '';
          if (!PROVIDERS.some((p) => p.id === cs.selected) && cs.items[0]) {
            cs.selected = cs.items[0].provider;
          }
          // Sync origin/defaultRepo defaults only when a draft hasn't been created yet.
          cs.items.forEach((it) => {
            if (!cs.drafts[it.provider]) draftOf(it.provider, it);
          });
        }
        draw();
      });
    }

    function saveConfig(provider, body, fbCfg, onDone) {
      const opened = st.opened;
      const mine = sentAs();
      const ctrl = fbCfg ? fbStart(fbCfg.key, fbCfg.btn, fbCfg) : null;
      cs.actionErr = '';
      cs.savedNote = '';
      return connReq('POST', '/api/connectors/configure', body).then((r) => {
        if (opened !== st.opened || !mine()) {
          if (fbCfg) fbApi()?.clear(fbCfg.key);
          return;
        }
        if (!r.ok || !r.data) {
          const msg = r.text || `Could not save ${metaOf(provider)?.label || provider} settings (${r.status}).`;
          cs.actionErr = msg;
          if (ctrl) ctrl.fail({ reason: msg });
          else OV.toast(msg, 'bad');
          draw();
          return;
        }
        replaceItem(r.data);
        if (onDone) onDone(r.data);
        if (ctrl) ctrl.ok({ detail: cs.savedNote || 'Saved.' });
        else if (cs.savedNote) OV.toast(cs.savedNote);
        draw();
      });
    }

    function toggleEnabled(provider, nextVal, sw) {
      const label = metaOf(provider)?.label || provider;
      saveConfig(
        provider,
        { provider, enabled: nextVal },
        { key: `account:connectors:${provider}:enabled`, btn: sw, inline: true, running: 'Saving', done: 'Saved' },
        () => { cs.savedNote = `${label} ${nextVal ? 'enabled' : 'disabled'}.`; },
      );
    }

    function saveForm(provider, saveBtn) {
      const item = itemOf(provider);
      const draft = draftOf(provider, item);
      const body = configurePayload(provider, draft, draft.cleared);
      const label = metaOf(provider)?.label || provider;
      saveConfig(
        provider,
        body,
        { key: `account:connectors:${provider}:save`, btn: saveBtn, running: 'Saving', done: 'Saved', keepDom: true, onRetry: () => saveForm(provider, null) },
        (updated) => {
          cs.drafts[provider] = {
            origin: updated.origin || '',
            defaultRepo: updated.defaultRepo || '',
            creds: Object.create(null),
            cleared: new Set(),
          };
          cs.savedNote = `${label} settings saved.`;
        },
      );
    }

    function toggleTier(provider, tierKey, nextVal, sw) {
      const opened = st.opened;
      const mine = sentAs();
      const key = `account:connectors:${provider}:tier:${tierKey}`;
      const ctrl = fbStart(key, sw, { inline: true, running: 'Saving', done: 'Saved' });
      cs.actionErr = '';
      cs.savedNote = '';
      return connReq('POST', '/api/connectors/toggles', { provider, toggles: { [tierKey]: nextVal } }).then((r) => {
        if (opened !== st.opened || !mine()) {
          fbApi()?.clear(key);
          return;
        }
        if (!r.ok || !r.data || !r.data.toggles) {
          const msg = r.text || `Could not update permission (${r.status}).`;
          cs.actionErr = msg;
          if (ctrl) ctrl.fail({ reason: msg });
          else OV.toast(msg, 'bad');
          draw();
          return;
        }
        const cur = itemOf(provider);
        replaceItem({ ...cur, toggles: { ...cur.toggles, ...r.data.toggles } });
        if (ctrl) ctrl.ok({ note: 'Permission updated.' });
        draw();
      });
    }

    function issuePair(provider, pairBtn) {
      const opened = st.opened;
      const mine = sentAs();
      const key = `account:connectors:${provider}:pair`;
      const ctrl = fbStart(key, pairBtn, { running: 'Generating', done: 'Ready', keepDom: true });
      cs.actionErr = '';
      cs.savedNote = '';
      return connReq('POST', '/api/connectors/pair', { provider }).then((r) => {
        if (opened !== st.opened || !mine()) {
          fbApi()?.clear(key);
          return;
        }
        if (!r.ok || !r.data || !r.data.code) {
          const msg = r.text || `Could not generate pairing code (${r.status}).`;
          cs.actionErr = msg;
          if (ctrl) ctrl.fail({ reason: msg });
          else OV.toast(msg, 'bad');
          draw();
          return;
        }
        cs.pairs[provider] = { code: r.data.code, expiresAt: r.data.expiresAt };
        if (ctrl) ctrl.ok({ note: 'Pairing code ready.' });
        ensureTimer();
        draw();
      });
    }

    function runTest(provider, testBtn) {
      const opened = st.opened;
      const mine = sentAs();
      const key = `account:connectors:${provider}:test`;
      const ctrl = fbStart(key, testBtn, { running: 'Testing', done: 'Checked', keepDom: true });
      cs.actionErr = '';
      cs.savedNote = '';
      return connReq('POST', '/api/connectors/test', { provider }).then((r) => {
        if (opened !== st.opened || !mine()) {
          fbApi()?.clear(key);
          return;
        }
        const d = r.data && typeof r.data === 'object' ? r.data : {};
        const ok = Boolean(r.ok && d.ok);
        const status = d.status || (ok ? 'ok' : 'error');
        const reason = d.reason || r.text || (ok ? 'Connection OK.' : `Check failed (${r.status}).`);
        const cur = itemOf(provider);
        replaceItem({
          ...cur,
          lastStatus: { ok, status, reason, at: new Date(nowMs()).toISOString() },
        });
        cs.testNotes[provider] = {
          ok,
          text: ok && d.sent ? `${reason} Test message sent.` : reason,
        };
        if (ctrl) {
          if (ok) ctrl.ok({ note: cs.testNotes[provider].text });
          else ctrl.fail({ reason });
        } else {
          OV.toast(cs.testNotes[provider].text, ok ? undefined : 'bad');
        }
        draw();
      });
    }

    function revokePair(provider, revBtn) {
      const opened = st.opened;
      const mine = sentAs();
      const key = `account:connectors:${provider}:revoke`;
      const ctrl = fbStart(key, revBtn, { running: 'Revoking', done: 'Revoked', keepDom: true });
      cs.actionErr = '';
      cs.savedNote = '';
      return connReq('POST', '/api/connectors/revoke', { provider }).then((r) => {
        if (opened !== st.opened || !mine()) {
          fbApi()?.clear(key);
          return;
        }
        if (!r.ok) {
          const msg = r.text || `Could not revoke pairing (${r.status}).`;
          cs.actionErr = msg;
          if (ctrl) ctrl.fail({ reason: msg });
          else OV.toast(msg, 'bad');
          draw();
          return;
        }
        const cur = itemOf(provider);
        replaceItem({ ...cur, paired: null });
        delete cs.pairs[provider];
        ensureTimer();
        cs.savedNote = `${metaOf(provider)?.label || provider} pairing revoked.`;
        if (ctrl) ctrl.ok({ note: cs.savedNote });
        else OV.toast(cs.savedNote);
        draw();
      });
    }

    function headerBar() {
      const hd = h('div', 'conn-hd');
      const left = h('div', 'ct-row-wrap');
      left.append(h('strong', null, 'Two-Way Connectors'), app.chip('Zero inbound ports', 'ok'));
      const nav = h('div', 'ct-row-wrap');
      nav.setAttribute('role', 'group');
      nav.setAttribute('aria-label', 'Connector providers');
      PROVIDERS.forEach((p) => {
        const item = itemOf(p.id);
        const stInfo = statusOf(item, cs.pairs[p.id], nowMs());
        const active = cs.selected === p.id;
        const b = btn(`${p.label} · ${stInfo.label}`, active ? 'btn-primary' : '', () => {
          cs.selected = p.id;
          cs.actionErr = '';
          cs.savedNote = '';
          draw();
        });
        b.id = `conn-select-${p.id}`;
        b.dataset.connProvider = p.id;
        b.dataset.connStatus = stInfo.key;
        b.setAttribute('aria-pressed', String(active));
        nav.append(b);
      });
      hd.append(left, nav);
      return hd;
    }

    function summaryCard(meta, item, stInfo) {
      const box = h('div', 'conn-item');
      const top = h('div', 'ct-between');
      const ci = chipInfoOf(item, stInfo);
      const statusChip = app.chip(ci.word, ci.tone);
      statusChip.id = `conn-status-chip-${meta.id}`;
      statusChip.dataset.connChip = `${ci.tone}:${ci.word}`;
      top.append(
        h('strong', null, `${meta.label} (${meta.transport})`),
        statusChip,
      );
      box.append(top);

      if (item.paired) {
        const pLine = h('div', 'ct-muted');
        pLine.textContent = `Paired as ${item.paired.user} (${item.paired.peerId}) · ${at(item.paired.pairedAt)}`;
        box.append(pLine);
      }

      const actions = h('div', 'ct-row-wrap');
      const enWrap = h('label', 'ct-row conn-en-wrap');
      const enSw = h('input', 'ct-switch');
      enSw.type = 'checkbox';
      enSw.id = `conn-enabled-${meta.id}`;
      enSw.checked = Boolean(item.enabled);
      enSw.dataset.focus = `account:connectors:${meta.id}:enabled`;
      enSw.setAttribute('role', 'switch');
      enSw.setAttribute('aria-checked', String(Boolean(item.enabled)));
      enSw.setAttribute('aria-label', `Enable ${meta.label} connector`);
      enSw.addEventListener('change', () => toggleEnabled(meta.id, enSw.checked, enSw));
      enWrap.append(enSw, h('span', 'ct-muted', item.enabled ? 'On' : 'Off'));
      actions.append(enWrap);

      const pairBtn = btn('Generate pairing code', 'btn-sm', () => issuePair(meta.id, pairBtn));
      pairBtn.id = `conn-pair-${meta.id}`;
      pairBtn.dataset.focus = `account:connectors:${meta.id}:pair`;
      actions.append(pairBtn);

      const testBtn = btn('Test', 'btn-sm', () => runTest(meta.id, testBtn));
      testBtn.id = `conn-test-${meta.id}`;
      testBtn.dataset.focus = `account:connectors:${meta.id}:test`;
      actions.append(testBtn);

      if (item.paired) {
        const revBtn = twice(
          'Revoke',
          `Revoke ${meta.label} pairing for ${item.paired.peerId}`,
          'final',
          `Click again: revoke ${meta.label} pairing`,
          () => revokePair(meta.id, revBtn),
        );
        revBtn.id = `conn-revoke-${meta.id}`;
        revBtn.className = 'btn btn-sm btn-bad';
        revBtn.dataset.focus = `account:connectors:${meta.id}:revoke`;
        actions.append(revBtn);
      } else {
        const revOff = btn('Revoke', 'btn-sm', null);
        revOff.id = `conn-revoke-${meta.id}`;
        revOff.disabled = true;
        actions.append(revOff);
      }
      box.append(actions);

      const pair = cs.pairs[meta.id];
      const rem = pairRemainingMs(pair, nowMs());
      if (pair && pair.code) {
        const pBox = h('div', 'acc-url-box conn-pair-box');
        const info = h('div', 'acc-pane');
        const codeRow = h('div', 'ct-row-wrap');
        const codeEl = h('code', 'acc-pair-code', pair.code);
        codeEl.id = `conn-pair-code-${meta.id}`;
        const copy = app.rawButton(`/pair ${pair.code}`, 'Copy /pair command', 'btn-xs');
        const leftTxt = accRules.formatCountdown(rem);
        const timer = h('span', 'ct-muted ct-mono', rem > 0 ? `Expires in ${leftTxt}` : 'Expired');
        timer.id = `conn-pair-timer-${meta.id}`;
        codeRow.append(codeEl, copy, timer);
        info.append(codeRow, h('div', 'ct-muted', meta.pairHint));
        pBox.append(info);
        box.append(pBox);
      }

      const tn = cs.testNotes[meta.id];
      if (tn) {
        const note = h('div', `acc-verdict ${tn.ok ? 'ok' : 'bad'}`);
        note.setAttribute('role', 'status');
        say(note, tn.text);
        box.append(note);
      }

      const remNotice = remediationOf(item);
      if (remNotice) {
        const v = h('div', `acc-verdict ${remNotice.tone === 'info' ? '' : remNotice.tone}`);
        v.id = `conn-remediation-${meta.id}`;
        v.setAttribute('role', remNotice.tone === 'bad' ? 'alert' : 'note');
        const msg = h('span');
        say(msg, remNotice.text);
        v.append(h('strong', null, `${remNotice.title}: `), msg);
        box.append(v);
      }

      return box;
    }

    function credsCard(meta, item) {
      const draft = draftOf(meta.id, item);
      const form = h('form', 'conn-item');
      form.id = `conn-form-${meta.id}`;
      form.addEventListener('submit', (e) => {
        e.preventDefault();
        saveForm(meta.id, saveBtn);
      });

      const title = h('div', 'ct-between');
      title.append(h('strong', null, 'Credentials & defaults'), h('span', 'ct-muted', 'Saved secrets stay masked and encrypted'));
      form.append(title);

      meta.creds.forEach((c) => {
        const saved = isCredConfigured(item, c.key);
        const hint = credHint(item, c.key);
        const clearing = draft.cleared.has(c.key);
        const inp = field(
          `conn-cred-${meta.id}-${c.key}`,
          c.type,
          'new-password',
          clearing ? 'Will be cleared on Save' : (saved ? `Saved (${hint || '••••'}) — leave blank to keep` : c.placeholder),
        );
        inp.classList.add('ct-mono');
        // Never populate a saved secret into input.value.
        inp.value = draft.creds[c.key] || '';
        inp.addEventListener('input', () => {
          draft.creds[c.key] = inp.value;
          if (inp.value) draft.cleared.delete(c.key);
          fbApi()?.clear(`account:connectors:${meta.id}:save`);
        });
        const row = h('div', 'ct-between');
        const lbl = h('label', 'ct-row-wrap');
        lbl.htmlFor = inp.id;
        lbl.append(h('span', null, c.label));
        if (saved && !clearing) lbl.append(app.chip(`Saved · ${hint || '••••'}`, 'quiet'));
        if (clearing) lbl.append(app.chip('Clearing on Save', 'warn'));
        row.append(lbl);
        if (saved) {
          const clrBtn = btn(clearing ? 'Keep saved' : 'Clear', 'btn-xs btn-quiet', () => {
            if (draft.cleared.has(c.key)) draft.cleared.delete(c.key);
            else {
              draft.cleared.add(c.key);
              delete draft.creds[c.key];
            }
            draw();
          });
          clrBtn.id = `conn-clear-${meta.id}-${c.key}`;
          row.append(clrBtn);
        }
        const wrap = h('div', 'field-label');
        wrap.append(row, inp);
        form.append(wrap);
      });

      const metaGrid = h('div', 'acc-grid2');
      const originIn = field(`conn-origin-${meta.id}`, 'url', 'off', 'https://board.example.ts.net');
      originIn.classList.add('ct-mono');
      originIn.value = draft.origin;
      originIn.addEventListener('input', () => { draft.origin = originIn.value; });
      metaGrid.append(labelled('Board origin URL (optional)', originIn));

      const repoIn = field(`conn-repo-${meta.id}`, 'text', 'off', 'my-project');
      repoIn.classList.add('ct-mono');
      repoIn.value = draft.defaultRepo;
      repoIn.addEventListener('input', () => { draft.defaultRepo = repoIn.value; });
      metaGrid.append(labelled('Default repo (optional)', repoIn));
      form.append(metaGrid);

      const foot = h('div', 'ct-row-wrap');
      const saveBtn = btn('Save settings', 'btn-sm btn-primary', null);
      saveBtn.type = 'submit';
      saveBtn.id = `conn-save-${meta.id}`;
      saveBtn.dataset.focus = `account:connectors:${meta.id}:save`;
      foot.append(saveBtn);
      form.append(foot);

      return form;
    }

    function tiersList(meta, item) {
      const toggles = item.toggles && typeof item.toggles === 'object' ? item.toggles : {};
      return TIERS.map((tier) => {
        const on = Boolean(toggles[tier.key]);
        const row = h('div', 'conn-item');
        const head = h('div', 'ct-between');
        const lbl = h('label', null, tier.title);
        lbl.htmlFor = `conn-tier-${meta.id}-${tier.key}`;
        lbl.className = 'conn-tier-title';
        const right = h('div', 'ct-row');
        const chipEl = app.chip(on ? 'On' : 'Off', on ? 'ok' : 'quiet');
        const sw = h('input', 'ct-switch');
        sw.type = 'checkbox';
        sw.id = `conn-tier-${meta.id}-${tier.key}`;
        sw.checked = on;
        sw.dataset.connTier = tier.key;
        sw.dataset.focus = `account:connectors:${meta.id}:tier:${tier.key}`;
        sw.setAttribute('role', 'switch');
        sw.setAttribute('aria-checked', String(on));
        sw.setAttribute('aria-label', `${meta.label}: ${tier.title}`);
        sw.addEventListener('change', () => toggleTier(meta.id, tier.key, sw.checked, sw));
        right.append(chipEl, sw);
        head.append(lbl, right);
        row.append(head, h('div', 'ct-muted', tier.desc));
        return row;
      });
    }

    function previewCol(meta) {
      const col = h('div', 'acc-pane');
      const head = h('div', 'ct-between');
      head.append(h('strong', null, 'Live Chat & Autopilot Provenance'), app.chip('Preview', 'quiet'));
      col.append(head);

      const b1 = h('div', 'conn-bubble');
      b1.append(h('div', null, 'Decision prompt: Rebuild from main or keep patch?'));
      const b1Row = h('div', 'ct-row-wrap conn-bubble-row');
      b1Row.append(app.chip('Option A · Rebuild', 'info'), app.chip('Option B · Keep patch', 'quiet'));
      b1.append(b1Row);
      col.append(b1);

      const b2 = h('div', 'conn-bubble');
      const b2Txt = h('div');
      b2Txt.append('Visible change ready (patch ', h('span', 'ct-mono', '8f3a1c2d'), ').');
      const b2Row = h('div', 'ct-row-wrap conn-bubble-row');
      b2Row.append(app.chip('Confirm Approve (8f3a1c2d)', 'ok'), app.chip('Inspect on Board', 'quiet'));
      b2.append(b2Txt, b2Row);
      col.append(b2);

      const logItem = h('div', 'conn-item');
      logItem.append(app.chip('Autopilot log', 'info'), h('div', 'ct-muted', `Answered by owner via ${meta.label} · single-use token consumed.`));
      col.append(logItem);
      return col;
    }

    function pane() {
      if (cs.err) {
        const box = h('div', 'acc-pane');
        box.append(say(h('p', 'warn-note'), `Connectors could not be read: ${cs.err}`));
        box.append(btn('Retry', 'btn-sm', () => load()));
        return box;
      }
      if (cs.busy && !cs.items.length) return h('p', 'ct-muted', 'Reading connectors…');

      const meta = metaOf(cs.selected) || PROVIDERS[0];
      const item = itemOf(meta.id);
      const stInfo = statusOf(item, cs.pairs[meta.id], nowMs());

      const wrap = h('section', 'finding-card acc-card conn-card');
      wrap.append(headerBar());

      const bd = h('div', 'conn-bd');
      if (cs.actionErr) {
        const errEl = h('p', 'acc-err');
        errEl.setAttribute('role', 'alert');
        say(errEl, cs.actionErr);
        bd.append(errEl);
      } else if (cs.savedNote) {
        const okEl = h('p', 'ct-muted');
        okEl.setAttribute('role', 'status');
        say(okEl, cs.savedNote);
        bd.append(okEl);
      }

      const grid = h('div', 'conn-grid');
      const left = h('div', 'acc-pane');
      left.append(summaryCard(meta, item, stInfo), ...tiersList(meta, item), credsCard(meta, item));
      grid.append(left, previewCol(meta));
      bd.append(grid);
      wrap.append(bd);
      ensureTimer();
      return wrap;
    }

    return { load, reset, destroy, pane };
  }

  window.CT_CONNECTORS = { rules, create };
})();
