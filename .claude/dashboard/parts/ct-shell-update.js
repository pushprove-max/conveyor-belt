// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Conveyor update shell wiring (loaded before parts/ct-shell.js):
// fetches GET me to determine isAdmin (fail-closed), renders the immediate #alert-strip update row,
// #pill-pulse update/pin pip, and #pulse-pop Conveyor version block using window.UPDATE_RULES and
// DASH_APP.text.fill, dispatches admin-only /api/update/* actions, and shows a one-time post-reload toast.
(() => {
  'use strict';

  const PREV_VER_KEY = 'conveyor-update-prev-ver';
  const SNOOZE_KEY = 'conveyor-update-snooze';
  const DA = window.DASH_APP;

  function readStore(key) {
    try { return window.sessionStorage.getItem(key) || ''; } catch { return ''; }
  }

  function writeStore(key, val) {
    try {
      if (val) window.sessionStorage.setItem(key, val);
      else window.sessionStorage.removeItem(key);
    } catch { /* session storage unavailable */ }
  }

  function fillText(el, text) {
    return DA.text.fill(el, String(text || ''), null, new Set(), 'declined');
  }

  function chipEl(app, label, tone, spinner) {
    const el = tone === 'purple'
      ? app.h('span', 'chip chip-purple')
      : app.chip(label, tone);
    if (tone === 'purple') {
      if (spinner) el.append(app.h('span', 'spinner'));
      el.append(document.createTextNode(label));
    } else if (spinner) {
      el.replaceChildren(app.h('span', 'spinner'), document.createTextNode(label));
    }
    return el;
  }

  function getCu(app) {
    const m = app.machinePart && app.machinePart();
    if (m && m.conveyorUpdate && typeof m.conveyorUpdate === 'object') return m.conveyorUpdate;
    const h = app.partData && app.partData('health');
    if (h && h.conveyorUpdate && typeof h.conveyorUpdate === 'object') return h.conveyorUpdate;
    return null;
  }

  function activeVerOf(R, cu) {
    if (!cu || typeof cu !== 'object') return '';
    return R.fmtVersion(cu.board && cu.board.version)
      || R.fmtVersion(cu.host && cu.host.version)
      || R.fmtVersion(cu.current && cu.current.version);
  }

  function checkReloadToast(ctx, cu) {
    const ver = activeVerOf(ctx.R, cu);
    if (!ver) return;
    const prev = readStore(PREV_VER_KEY);
    if (!prev) {
      writeStore(PREV_VER_KEY, ver);
      return;
    }
    if (prev !== ver) {
      writeStore(PREV_VER_KEY, ver);
      if (ctx.OV && typeof ctx.OV.toast === 'function') {
        ctx.OV.toast(`Updated Conveyor to ${ver}`, 'ok');
      }
    }
  }

  function postUpdate(ctx, path, body, okMsg) {
    const app = ctx.app();
    return app.post(path, body).then((r) => r.text().then((t) => {
      let msg = String(t || '').trim();
      try {
        const j = JSON.parse(msg);
        if (j && typeof j.error === 'string') msg = j.error;
        else if (j && typeof j.message === 'string') msg = j.message;
      } catch { /* plain text response */ }
      if (r && r.ok) {
        if (ctx.OV && typeof ctx.OV.toast === 'function' && okMsg) ctx.OV.toast(okMsg, 'ok');
        if (typeof app.refresh === 'function') app.refresh();
        ctx.redraw();
        return true;
      }
      if (ctx.OV && typeof ctx.OV.toast === 'function') {
        ctx.OV.toast(`Not done: ${msg || `server answered ${r ? r.status : 'error'}`}`, 'bad');
      }
      return false;
    }), () => {
      if (ctx.OV && typeof ctx.OV.toast === 'function') {
        ctx.OV.toast('Not done: the Board server did not answer.', 'bad');
      }
      return false;
    });
  }

  const FULL_SHA_RE = /^[0-9a-f]{40}$/;
  const NAV_ACTS = new Set(['whats-new', 'details', 'progress', 'versions']);

  function applyBody(cu, mode) {
    const sha = cu && cu.latest && typeof cu.latest.commit === 'string' ? cu.latest.commit : '';
    return FULL_SHA_RE.test(sha) ? { target: sha, mode } : { mode };
  }

  function runHide(ctx, _cu, dismissKey) {
    if (dismissKey) {
      ctx.snoozedVer = dismissKey;
      writeStore(SNOOZE_KEY, dismissKey);
    }
    if (ctx.OV && typeof ctx.OV.toast === 'function') {
      ctx.OV.toast('Banner hidden for this visit. Reopen from Machine Pulse.', 'ok');
    }
    ctx.redraw();
  }

  function runSyncBoard(ctx, cu) {
    const hostSha = (cu && cu.host && typeof cu.host.commit === 'string' && cu.host.commit)
      || (cu && cu.current && typeof cu.current.machineCommit === 'string' && cu.current.machineCommit) || '';
    if (!FULL_SHA_RE.test(hostSha)) {
      if (ctx.OV && typeof ctx.OV.toast === 'function') ctx.OV.toast('Not done: build host commit is missing.', 'bad');
      return;
    }
    postUpdate(ctx, 'api/update/apply', { scope: 'board-only', target: hostSha, mode: 'now' }, 'Syncing Board to match build host.');
  }

  function runCheck(ctx) {
    if (ctx.checking) return;
    ctx.checking = true;
    ctx.redraw();
    postUpdate(ctx, 'api/update/check', { force: true }, 'Checked for Conveyor updates.')
      .finally(() => { ctx.checking = false; ctx.redraw(); });
  }

  const ADMIN_HANDLERS = {
    hide: runHide,
    check: (ctx) => runCheck(ctx),
    'apply-idle': (ctx, cu) => postUpdate(ctx, 'api/update/apply', applyBody(cu, 'idle'), 'Update queued for when the belt is idle.'),
    retry: (ctx, cu) => postUpdate(ctx, 'api/update/apply', applyBody(cu, 'idle'), 'Update queued for when the belt is idle.'),
    'apply-now': (ctx, cu) => postUpdate(ctx, 'api/update/apply', applyBody(cu, 'now'), 'Restarting to apply update.'),
    'sync-board': runSyncBoard,
    cancel: (ctx) => postUpdate(ctx, 'api/update/cancel', {}, 'Cancelled pending update.'),
    unpin: (ctx) => postUpdate(ctx, 'api/update/unpin', {}, 'Removed machine-wide pin.'),
  };

  function handleAction(ctx, id, cu, dismissKey) {
    if (NAV_ACTS.has(id)) {
      if (ctx.OV && typeof ctx.OV.close === 'function') ctx.OV.close(false);
      ctx.go('telemetry', 'health');
      return;
    }
    if (!ctx.R.isAdmin(ctx.me)) return;
    const fn = ADMIN_HANDLERS[id];
    if (fn) { fn(ctx, cu, dismissKey); return; }
    const app = ctx.app();
    if (typeof app.say === 'function') app.say(`Unknown update action: ${id}`);
  }

  function alertNode(ctx) {
    const app = ctx.app();
    const cu = getCu(app);
    checkReloadToast(ctx, cu);
    const b = ctx.R.bannerOf(cu, { me: ctx.me, snoozedVer: ctx.snoozedVer });
    if (!b.visible) return null;
    const h = (...a) => app.h(...a);
    const row = h('div', 'ct-alert-update');
    row.dataset.updateState = b.state;
    const textEl = h('span', 'ct-alert-text');
    fillText(textEl, b.text);
    const acts = h('div', 'alert-actions');
    b.actions.forEach((a) => {
      const btn = h('button', `btn btn-sm ${a.primary ? 'btn-primary' : 'btn-quiet'}`, a.label);
      btn.type = 'button';
      btn.dataset.act = `update-${a.id}`;
      if (a.disabled) btn.disabled = true;
      if (a.title) btn.title = a.title;
      btn.addEventListener('click', () => handleAction(ctx, a.id, cu, b.dismissKey));
      acts.append(btn);
    });
    if (b.readonlyNote) acts.append(app.chip(b.readonlyNote, 'quiet'));
    row.append(chipEl(app, b.chipLabel, b.chipTone, b.spinner), textEl, acts);
    return { node: row, tone: b.tone, key: [b.state, b.tone, b.chipLabel, b.chipTone, b.spinner, b.text, b.actions, b.readonlyNote] };
  }

  function pipInfo(ctx) {
    const cu = getCu(ctx.app());
    return ctx.R.pulsePipOf(cu);
  }

  function makePipEl(app, pip) {
    if (!pip) return null;
    const toneCls = pip.tone && pip.tone !== 'info' ? ` ${pip.tone}` : '';
    const el = app.h('span', `update-pip${toneCls}`);
    if (pip.spinner) el.append(app.h('span', 'spinner'));
    el.append(document.createTextNode(pip.label));
    return el;
  }

  function checkedAgoOf(app, cu) {
    if (!cu || typeof cu.checkedAt !== 'string' || !cu.checkedAt) return '';
    if (typeof app.parse !== 'function' || typeof app.ago !== 'function' || typeof app.now !== 'function') return '';
    const ts = app.parse(cu.checkedAt);
    return ts === null ? '' : app.ago(Math.max(0, app.now() - ts));
  }

  function pulseBlock(ctx) {
    const app = ctx.app();
    const cu = getCu(app);
    const blk = ctx.R.pulseBlockOf(cu, {
      me: ctx.me,
      checking: ctx.checking,
      checkedAgo: checkedAgoOf(app, cu),
    });
    if (!blk) return null;
    const h = (...a) => app.h(...a);
    const el = h('div', 'pulse-block pulse-update');
    const head = h('div', 'ct-between');
    head.append(h('span', 'ct-fw6', 'Conveyor version'), chipEl(app, blk.verChip.label, blk.verChip.tone, blk.verChip.spinner));
    const verRow = h('div', 'ct-between pulse-update-meta');
    const verLine = h('span', 'ct-mono');
    fillText(verLine, blk.versionLine);
    verRow.append(verLine, app.chip(blk.policyLabel, 'quiet'));
    const foot = h('div', 'ct-between pulse-update-meta');
    const meta = h('span', 'ct-muted', blk.metaLine);
    const acts = h('div', 'ct-row');
    blk.actions.forEach((a) => {
      const btn = h('button', `btn btn-sm ${a.primary ? 'btn-primary' : 'btn-quiet'}`, a.label);
      btn.type = 'button';
      btn.dataset.act = `update-${a.id}`;
      if (a.disabled) btn.disabled = true;
      btn.addEventListener('click', () => handleAction(ctx, a.id, cu, null));
      acts.append(btn);
    });
    foot.append(meta, acts);
    el.append(head, verRow, foot);
    if (blk.readonlyNote) el.append(h('span', 'ct-muted pulse-update-note', blk.readonlyNote));
    return el;
  }

  function loadMe(ctx) {
    if (typeof window.fetch !== 'function' || ctx.loadingMe) return;
    ctx.loadingMe = true;
    window.fetch('me')
      .then((res) => (res && res.ok ? res.json() : null))
      .then((data) => {
        const next = data && typeof data === 'object' ? data : null;
        const wasAdmin = ctx.R.isAdmin(ctx.me);
        ctx.me = next;
        if (wasAdmin !== ctx.R.isAdmin(ctx.me)) ctx.redraw();
      })
      .catch(() => { /* keep fail-closed non-admin state */ })
      .finally(() => { ctx.loadingMe = false; });
  }

  function create(deps) {
    const ctx = {
      ...deps,
      me: null,
      loadingMe: false,
      checking: false,
      snoozedVer: readStore(SNOOZE_KEY),
    };
    return {
      loadMe: () => loadMe(ctx),
      alertNode: () => alertNode(ctx),
      pipInfo: () => pipInfo(ctx),
      makePipEl: (pip) => makePipEl(ctx.app(), pip),
      pulseBlock: () => pulseBlock(ctx),
      isAdmin: () => ctx.R.isAdmin(ctx.me),
      setMe: (me) => { ctx.me = me && typeof me === 'object' ? me : null; },
    };
  }

  window.CT_SHELL_UPDATE = Object.freeze({ create });
})();
