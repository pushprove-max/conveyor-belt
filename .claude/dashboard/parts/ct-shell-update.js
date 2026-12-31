// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Conveyor update shell wiring (loaded before parts/ct-shell.js):
// fetches GET me to determine isAdmin (fail-closed), renders the immediate #alert-strip update row,
// #pill-pulse update/pin pip, and #pulse-pop Conveyor version block using window.UPDATE_RULES and
// DASH_APP.text.fill, delegates the 2-tab modal to window.UPDATE_MODAL, dispatches admin-only
// /api/update/* actions, and shows a one-time post-reload toast.
(() => {
  'use strict';

  const PREV_VER_KEY = 'conveyor-update-prev-ver';
  const SNOOZE_KEY = 'conveyor-update-snooze';
  const FULL_SHA_RE = /^[0-9a-f]{40}$/;
  const VIEW_ACTS = new Set(['whats-new', 'details', 'progress', 'versions']);
  const UPDATE_VERBS = {
    'apply-idle': ['Applying', 'Update queued'],
    retry: ['Retrying', 'Update queued'],
    'apply-now': ['Applying', 'Restarting'],
    'sync-board': ['Syncing', 'Synced'],
    cancel: ['Canceling', 'Canceled'],
    unpin: ['Unpinning', 'Unpinned'],
    'pin-current': ['Pinning', 'Pinned'],
    pin: ['Pinning', 'Pinned'],
    rollback: ['Rolling back', 'Rolled back'],
    skip: ['Skipping', 'Skipped'],
    check: ['Checking', 'Checked'],
  };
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

  function toast(ctx, msg, tone) {
    if (ctx.OV && typeof ctx.OV.toast === 'function') ctx.OV.toast(msg, tone);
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
      toast(ctx, `Updated Conveyor to ${ver}`, 'ok');
    }
  }

  function parsePostMsg(t) {
    const msg = String(t || '').trim();
    try {
      const j = JSON.parse(msg);
      if (j && typeof j.error === 'string') return j.error;
      if (j && typeof j.message === 'string') return j.message;
    } catch { /* plain text response */ }
    return msg;
  }

  function postUpdate(ctx, path, body, okMsg, opts = {}) {
    const app = ctx.app();
    return app.post(path, body).then((r) => r.text().then((t) => {
      const msg = parsePostMsg(t);
      if (r && r.ok) {
        if (!opts.quietToast && okMsg) toast(ctx, okMsg, 'ok');
        if (typeof opts.onResult === 'function') opts.onResult({ ok: true, msg });
        if (opts.closeModal && ctx.modal) ctx.modal.close(false);
        if (typeof app.refresh === 'function') app.refresh();
        ctx.redraw();
        return true;
      }
      const err = `Not done: ${msg || `server answered ${r ? r.status : 'error'}`}`;
      if (!opts.quietToast) toast(ctx, err, 'bad');
      if (typeof opts.onResult === 'function') opts.onResult({ ok: false, lost: false, error: err });
      return false;
    }), () => {
      const err = 'Not done: the Board server did not answer.';
      if (!opts.quietToast) toast(ctx, err, 'bad');
      if (typeof opts.onResult === 'function') opts.onResult({ ok: false, lost: true, error: err });
      return false;
    });
  }

  function replyDetail(okMsg, msg) {
    const clean = String(msg || '').trim();
    const useful = clean && !clean.startsWith('{') && !clean.startsWith('[');
    if (!useful) return okMsg || '';
    if (!okMsg || clean === okMsg || clean.includes(okMsg)) return clean;
    if (okMsg.includes(clean)) return okMsg;
    return `${okMsg} ${clean}`;
  }

  function updateKeyOf(spec) {
    const btn = spec.btn && spec.btn.isConnected ? spec.btn : null;
    return spec.key || (btn && btn.dataset && btn.dataset.focus) || `update:${spec.act || 'action'}`;
  }

  function startUpdateFb(ctx, spec) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) return null;
    const btn = spec.btn && spec.btn.isConnected ? spec.btn : null;
    const key = updateKeyOf(spec);
    const [defRun, defDone] = UPDATE_VERBS[spec.act] || ['Updating', 'Updated'];
    if (btn) btn.dataset.focus = key;
    const fb = af.start({
      key,
      focus: key,
      btn,
      inline: false,
      repo: '',
      page: 'Conveyor update',
      dest: (typeof document !== 'undefined' && document.documentElement?.dataset?.ctDest) || 'overview',
      sub: '',
      running: spec.running || defRun,
      done: spec.done || defDone,
      onRetry: typeof spec.onRetry === 'function' ? spec.onRetry : null,
      onDraw: () => { ctx.redraw(); if (ctx.modal) ctx.modal.renderIfOpen(); },
    });
    if (fb && btn && ctx.modal && typeof ctx.modal.syncBusy === 'function') ctx.modal.syncBusy();
    return fb;
  }

  function runWithFeedback(ctx, spec, path, body, okMsg, opts = {}) {
    const key = updateKeyOf(spec);
    const retrySpec = { ...spec, key };
    const onRetry = typeof spec.onRetry === 'function'
      ? spec.onRetry
      : () => runWithFeedback(ctx, retrySpec, path, body, okMsg, opts);
    const fb = startUpdateFb(ctx, { ...retrySpec, onRetry });
    if (typeof window !== 'undefined' && window.ACT_FEEDBACK?.isRunning?.(key) && !fb) {
      return Promise.resolve(false);
    }
    return postUpdate(ctx, path, body, okMsg, {
      ...opts,
      closeModal: false,
      quietToast: Boolean(fb) || Boolean(opts.quietToast),
      onResult: (res) => {
        if (res.ok) {
          if (opts.closeModal && ctx.modal) ctx.modal.close(false);
          fb?.ok({ doneText: spec.done || UPDATE_VERBS[spec.act]?.[1], detail: replyDetail(okMsg, res.msg) });
        } else if (res.lost) {
          fb?.lost({ msg: res.error });
        } else {
          fb?.fail({ reason: res.error });
        }
        if (typeof opts.onResult === 'function') opts.onResult(res);
      },
    });
  }

  function runHide(ctx, _cu, dismissKey) {
    if (dismissKey) {
      ctx.snoozedVer = dismissKey;
      writeStore(SNOOZE_KEY, dismissKey);
    }
    toast(ctx, 'Banner hidden for this visit. Reopen from Machine Pulse.', 'ok');
    ctx.redraw();
  }

  function runSyncBoard(ctx, cu, from) {
    const hostSha = (cu && cu.host && typeof cu.host.commit === 'string' && cu.host.commit)
      || (cu && cu.current && typeof cu.current.machineCommit === 'string' && cu.current.machineCommit) || '';
    if (!FULL_SHA_RE.test(hostSha)) {
      const fb = startUpdateFb(ctx, { act: 'sync-board', btn: from });
      if (fb) fb.fail({ reason: 'Not done: build host commit is missing.' });
      else toast(ctx, 'Not done: build host commit is missing.', 'bad');
      return;
    }
    runWithFeedback(ctx, { act: 'sync-board', btn: from }, 'api/update/apply', { scope: 'board-only', target: hostSha, mode: 'now' }, 'Syncing Board to match build host.', { closeModal: true });
  }

  function runCheck(ctx, from, key) {
    if (ctx.checking) return;
    ctx.checking = true;
    const fbKey = key || updateKeyOf({ act: 'check', btn: from });
    const req = runWithFeedback(ctx, { act: 'check', btn: from, key: fbKey, onRetry: () => runCheck(ctx, from, fbKey) }, 'api/update/check', { force: true }, 'Checked for Conveyor updates.');
    ctx.redraw();
    if (ctx.modal) ctx.modal.renderIfOpen();
    req.finally(() => {
      ctx.checking = false;
      ctx.redraw();
      if (ctx.modal) ctx.modal.renderIfOpen();
    });
  }

  const ADMIN_HANDLERS = {
    hide: runHide,
    check: (ctx, _cu, _dk, from) => runCheck(ctx, from),
    'apply-idle': (ctx, _cu, _dk, from) => runWithFeedback(ctx, { act: 'apply-idle', btn: from }, 'api/update/apply', { mode: 'idle' }, 'Update queued for when the belt is idle.', { closeModal: true }),
    retry: (ctx, _cu, _dk, from) => runWithFeedback(ctx, { act: 'retry', btn: from }, 'api/update/apply', { mode: 'idle' }, 'Update queued for when the belt is idle.', { closeModal: true }),
    'apply-now': (ctx, _cu, _dk, from) => runWithFeedback(ctx, { act: 'apply-now', btn: from }, 'api/update/apply', { mode: 'now' }, 'Restarting to apply update.', { closeModal: true }),
    'sync-board': (ctx, cu, _dk, from) => runSyncBoard(ctx, cu, from),
    cancel: (ctx, _cu, _dk, from) => runWithFeedback(ctx, { act: 'cancel', btn: from }, 'api/update/cancel', {}, 'Canceled pending update.', { closeModal: true }),
    unpin: (ctx, _cu, _dk, from) => runWithFeedback(ctx, { act: 'unpin', btn: from }, 'api/update/unpin', {}, 'Removed machine-wide pin.', { closeModal: true }),
  };

  function handleAction(ctx, id, cu, dismissKey, from) {
    if (VIEW_ACTS.has(id)) {
      if (ctx.modal) ctx.modal.open(id === 'versions' ? 'versions' : 'overview', from);
      return;
    }
    if (!ctx.R.isAdmin(ctx.me)) return;
    const fn = ADMIN_HANDLERS[id];
    if (fn) { fn(ctx, cu, dismissKey, from); return; }
    const app = ctx.app();
    if (typeof app.say === 'function') app.say(`Unknown update action: ${id}`);
  }

  function agoOf(app, iso) {
    if (typeof iso !== 'string' || !iso) return '';
    if (typeof app.parse !== 'function' || typeof app.ago !== 'function' || typeof app.now !== 'function') return '';
    const ts = app.parse(iso);
    return ts === null ? '' : app.ago(Math.max(0, app.now() - ts));
  }

  function checkedAgoOf(app, cu) {
    const ago = agoOf(app, cu && cu.checkedAt);
    return ago ? `${ago} ago` : '';
  }

  function pinAgoOf(app, R, cu) {
    const pin = R.pinOf(cu);
    const ago = pin && pin.at ? agoOf(app, pin.at) : '';
    return ago ? `${ago} ago` : '';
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
      btn.dataset.focus = `update:alert:${a.id}`;
      if (a.disabled) btn.disabled = true;
      if (a.title) btn.title = a.title;
      btn.addEventListener('click', () => handleAction(ctx, a.id, cu, b.dismissKey, btn));
      acts.append(btn);
    });
    if (b.readonlyNote) acts.append(app.chip(b.readonlyNote, 'quiet'));
    row.append(chipEl(app, b.chipLabel, b.chipTone, b.spinner), textEl, acts);
    return { node: row, tone: b.tone, key: [b.state, b.tone, b.chipLabel, b.chipTone, b.spinner, b.text, b.actions, b.readonlyNote] };
  }

  function makePipEl(app, pip) {
    if (!pip) return null;
    const toneCls = pip.tone && pip.tone !== 'info' ? ` ${pip.tone}` : '';
    const el = app.h('span', `update-pip${toneCls}`);
    if (pip.spinner) el.append(app.h('span', 'spinner'));
    el.append(document.createTextNode(pip.label));
    return el;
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
    const meta = fillText(h('span', 'ct-muted'), blk.metaLine);
    const acts = h('div', 'ct-row');
    blk.actions.forEach((a) => {
      const btn = h('button', `btn btn-sm ${a.primary ? 'btn-primary' : 'btn-quiet'}`, a.label);
      btn.type = 'button';
      btn.dataset.act = `update-${a.id}`;
      btn.dataset.focus = `update:pulse:${a.id}`;
      if (a.disabled) btn.disabled = true;
      btn.addEventListener('click', () => handleAction(ctx, a.id, cu, null, btn));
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
        if (wasAdmin !== ctx.R.isAdmin(ctx.me)) {
          ctx.redraw();
          if (ctx.modal) ctx.modal.renderIfOpen();
        }
      })
      .catch(() => { /* keep fail-closed non-admin state */ })
      .finally(() => { ctx.loadingMe = false; });
  }

  function createModal(ctx) {
    if (!window.UPDATE_MODAL || typeof window.UPDATE_MODAL.create !== 'function') return null;
    return window.UPDATE_MODAL.create({
      app: ctx.app,
      R: ctx.R,
      OV: ctx.OV,
      go: ctx.go,
      getCu: () => getCu(ctx.app()),
      getMe: () => ctx.me,
      isChecking: () => ctx.checking,
      agoOf: (iso) => agoOf(ctx.app(), iso),
      checkedAgo: () => checkedAgoOf(ctx.app(), getCu(ctx.app())),
      pinAgo: () => pinAgoOf(ctx.app(), ctx.R, getCu(ctx.app())),
      act: (id, cu, dismissKey, from) => handleAction(ctx, id, cu, dismissKey, from),
      postUpdate: (path, body, okMsg, opts) => postUpdate(ctx, path, body, okMsg, opts),
      runUpdate: (spec, path, body, okMsg, opts) => runWithFeedback(ctx, spec, path, body, okMsg, opts),
      chipEl: (label, tone, spinner) => chipEl(ctx.app(), label, tone, spinner),
      fillText,
    });
  }

  function create(deps) {
    const ctx = {
      ...deps,
      me: null,
      loadingMe: false,
      checking: false,
      snoozedVer: readStore(SNOOZE_KEY),
      modal: null,
    };
    ctx.modal = createModal(ctx);
    return {
      loadMe: () => loadMe(ctx),
      cu: () => getCu(ctx.app()),
      me: () => ctx.me,
      checking: () => ctx.checking,
      checkedAgo: () => checkedAgoOf(ctx.app(), getCu(ctx.app())),
      pinAgo: () => pinAgoOf(ctx.app(), ctx.R, getCu(ctx.app())),
      act: (id, cu, dismissKey, from) => handleAction(ctx, id, cu, dismissKey, from),
      openModal: (tab, from) => { if (ctx.modal) ctx.modal.open(tab, from); },
      renderIfOpen: () => { if (ctx.modal) ctx.modal.renderIfOpen(); },
      postUpdate: (path, body, okMsg, opts) => postUpdate(ctx, path, body, okMsg, opts),
      chipEl: (label, tone, spinner) => chipEl(ctx.app(), label, tone, spinner),
      alertNode: () => alertNode(ctx),
      pipInfo: () => ctx.R.pulsePipOf(getCu(ctx.app())),
      makePipEl: (pip) => makePipEl(ctx.app(), pip),
      pulseBlock: () => pulseBlock(ctx),
      isAdmin: () => ctx.R.isAdmin(ctx.me),
      adminOnly(button) {
        if (!ctx.R.isAdmin(ctx.me)) {
          button.disabled = true;
          button.title = 'Only an admin can do this';
          button.setAttribute('aria-description', button.title);
        }
        return button;
      },
      setMe: (me) => {
        ctx.me = me && typeof me === 'object' ? me : null;
        ctx.redraw();
        if (ctx.modal) ctx.modal.renderIfOpen();
      },
    };
  }

  window.CT_SHELL_UPDATE = Object.freeze({ create });
})();
