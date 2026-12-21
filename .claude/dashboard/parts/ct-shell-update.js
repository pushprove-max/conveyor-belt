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

  function toast(ctx, msg, tone) {
    if (ctx.OV && typeof ctx.OV.toast === 'function') ctx.OV.toast(msg, tone);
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

  function closeUpdateModal(ctx) {
    if (!ctx.modal || !ctx.modal.el) return;
    ctx.modal.pending = null;
    ctx.modal.armedNow = false;
    if (ctx.OV && typeof ctx.OV.shows === 'function' && ctx.OV.shows(ctx.modal.el)) ctx.OV.close(false);
  }

  function postUpdate(ctx, path, body, okMsg, opts = {}) {
    const app = ctx.app();
    return app.post(path, body).then((r) => r.text().then((t) => {
      const msg = parsePostMsg(t);
      if (r && r.ok) {
        if (okMsg) toast(ctx, okMsg, 'ok');
        if (opts.closeModal) closeUpdateModal(ctx);
        if (typeof app.refresh === 'function') app.refresh();
        ctx.redraw();
        return true;
      }
      toast(ctx, `Not done: ${msg || `server answered ${r ? r.status : 'error'}`}`, 'bad');
      return false;
    }), () => {
      toast(ctx, 'Not done: the Board server did not answer.', 'bad');
      return false;
    });
  }

  const FULL_SHA_RE = /^[0-9a-f]{40}$/;
  const VIEW_ACTS = new Set(['whats-new', 'details', 'progress', 'versions']);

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
    postUpdate(ctx, 'api/update/apply', { scope: 'board-only', target: hostSha, mode: 'now' }, 'Syncing Board to match build host.', { closeModal: true });
  }

  function runCheck(ctx) {
    if (ctx.checking) return;
    ctx.checking = true;
    ctx.redraw();
    renderModalIfOpen(ctx);
    postUpdate(ctx, 'api/update/check', { force: true }, 'Checked for Conveyor updates.')
      .finally(() => { ctx.checking = false; ctx.redraw(); renderModalIfOpen(ctx); });
  }

  const ADMIN_HANDLERS = {
    hide: runHide,
    check: (ctx) => runCheck(ctx),
    'apply-idle': (ctx, cu) => postUpdate(ctx, 'api/update/apply', applyBody(cu, 'idle'), 'Update queued for when the belt is idle.', { closeModal: true }),
    retry: (ctx, cu) => postUpdate(ctx, 'api/update/apply', applyBody(cu, 'idle'), 'Update queued for when the belt is idle.', { closeModal: true }),
    'apply-now': (ctx, cu) => postUpdate(ctx, 'api/update/apply', applyBody(cu, 'now'), 'Restarting to apply update.', { closeModal: true }),
    'sync-board': runSyncBoard,
    cancel: (ctx) => postUpdate(ctx, 'api/update/cancel', {}, 'Cancelled pending update.', { closeModal: true }),
    unpin: (ctx) => postUpdate(ctx, 'api/update/unpin', {}, 'Removed machine-wide pin.', { closeModal: true }),
  };

  function handleAction(ctx, id, cu, dismissKey) {
    if (VIEW_ACTS.has(id)) {
      openModal(ctx, id === 'versions' ? 'versions' : 'overview');
      return;
    }
    if (!ctx.R.isAdmin(ctx.me)) return;
    const fn = ADMIN_HANDLERS[id];
    if (fn) { fn(ctx, cu, dismissKey); return; }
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
    return agoOf(app, cu && cu.checkedAt);
  }

  function pinAgoOf(app, R, cu) {
    const pin = R.pinOf(cu);
    const ago = pin && pin.at ? agoOf(app, pin.at) : '';
    return ago ? `${ago} ago` : '';
  }

  function activeCardsCount(cu) {
    if (cu && cu.activity && Number.isInteger(cu.activity.activeCards) && cu.activity.activeCards >= 0) return cu.activity.activeCards;
    if (cu && cu.worker && Array.isArray(cu.worker.busyCards)) return cu.worker.busyCards.length;
    return 0;
  }

  function releaseRunning(cu) {
    return Boolean(cu && cu.activity && cu.activity.releaseRunning === true);
  }

  function runningCommitOf(cu, versionsData) {
    const candidates = [
      versionsData && versionsData.running,
      cu && cu.host && cu.host.commit,
      cu && cu.current && cu.current.machineCommit,
      cu && cu.current && cu.current.commit,
    ];
    for (const c of candidates) {
      if (typeof c === 'string' && FULL_SHA_RE.test(c.trim().toLowerCase())) return c.trim().toLowerCase();
    }
    return '';
  }

  function submitPending(ctx, cu, mode) {
    const p = ctx.modal.pending;
    if (!p || !ctx.R.isAdmin(ctx.me)) return;
    const activeN = activeCardsCount(cu);
    if (mode === 'now' && p.kind !== 'pin-current' && activeN > 0 && !ctx.modal.armedNow) {
      ctx.modal.armedNow = true;
      renderModal(ctx);
      return;
    }
    const reason = String(p.reason || '').trim().slice(0, 240);
    if (p.kind === 'rollback') {
      const body = { target: p.commit, mode, reason };
      const msg = mode === 'now' ? `Rolling back to ${p.version || p.shortCommit}.` : `Rollback to ${p.version || p.shortCommit} queued for when idle.`;
      postUpdate(ctx, 'api/update/rollback', body, msg, { closeModal: true });
      return;
    }
    const body = { target: p.commit, mode: p.kind === 'pin-current' ? 'idle' : mode, reason };
    if (p.rawVersion) body.version = p.rawVersion.slice(0, 128);
    const msg = p.kind === 'pin-current'
      ? `Pinned Conveyor at ${p.version || p.shortCommit}.`
      : (mode === 'now' ? `Switching and pinning to ${p.version || p.shortCommit}.` : `Switch & pin to ${p.version || p.shortCommit} queued for when idle.`);
    postUpdate(ctx, 'api/update/pin', body, msg, { closeModal: true });
  }

  function ensureModal(ctx) {
    const m = ctx.modal;
    if (m.el) return m.el;
    const h = (...a) => ctx.app().h(...a);
    const el = h('div', 'modal-card wide upd-modal');
    el.id = 'update-modal';
    el.setAttribute('role', 'dialog');
    el.setAttribute('aria-modal', 'true');
    el.setAttribute('aria-labelledby', 'update-modal-title');
    el.hidden = true;
    m.el = el;
    return el;
  }

  function loadVersions(ctx) {
    const m = ctx.modal;
    if (typeof window.fetch !== 'function' || m.loading) return;
    m.loading = true;
    m.error = '';
    renderModalIfOpen(ctx);
    window.fetch('api/update/versions')
      .then((res) => {
        if (!res || !res.ok) throw new Error(`server answered ${res ? res.status : 'error'}`);
        return res.json();
      })
      .then((data) => {
        if (!data || typeof data !== 'object' || !Array.isArray(data.versions)) {
          throw new Error('unexpected versions response');
        }
        m.data = data;
        m.error = '';
      })
      .catch((err) => {
        m.error = `Could not load versions: ${err && err.message ? err.message : 'request failed'}.`;
      })
      .finally(() => {
        m.loading = false;
        renderModalIfOpen(ctx);
      });
  }

  function buildPinBanner(ctx, h, cu, pin, admin) {
    const app = ctx.app();
    const banner = h('div', 'upd-pin-banner');
    const info = h('div', 'ct-col');
    const line = h('div', 'ct-fw7');
    const sha = pin.commit ? ` (\`${ctx.R.shortSha(pin.commit)}\`)` : '';
    fillText(line, `Pinned machine-wide at \`${pin.version}\`${sha}`);
    const pAgo = pinAgoOf(app, ctx.R, cu);
    const parts = ['Auto-update is paused while pinned'];
    if (pin.by) parts.push(`by ${pin.by}`);
    if (pAgo) parts.push(pAgo);
    if (pin.reason) parts.push(`"${pin.reason}"`);
    info.append(line, h('span', 'ct-muted upd-sub', parts.join(' · ')));
    banner.append(info);
    if (admin) {
      const btn = h('button', 'btn btn-primary btn-sm', 'Unpin & resume');
      btn.type = 'button';
      btn.dataset.act = 'update-unpin';
      btn.addEventListener('click', () => handleAction(ctx, 'unpin', cu, null));
      banner.append(btn);
    } else {
      banner.append(app.chip('Admin only', 'quiet'));
    }
    return banner;
  }

  function buildConfirmButtons(ctx, h, cu, isCurrent, isRb) {
    const m = ctx.modal;
    const activeN = activeCardsCount(cu);
    const foot = h('div', 'ct-between');
    const cancel = h('button', 'btn btn-quiet btn-sm', 'Cancel');
    cancel.type = 'button';
    cancel.dataset.act = 'update-pick-cancel';
    cancel.addEventListener('click', () => { m.pending = null; m.armedNow = false; renderModal(ctx); });
    const right = h('div', 'ct-row');
    if (isCurrent) {
      const go = h('button', 'btn btn-primary btn-sm', 'Pin at current');
      go.type = 'button';
      go.dataset.act = 'update-confirm-pin';
      go.addEventListener('click', () => submitPending(ctx, cu, 'idle'));
      right.append(go);
    } else {
      const nowLabel = m.armedNow ? `Click again to restart now (${activeN} active)` : (isRb ? 'Rollback now' : 'Switch now');
      const nowBtn = h('button', `btn btn-sm ${m.armedNow ? 'btn-armed' : 'btn-quiet'}`, nowLabel);
      nowBtn.type = 'button';
      nowBtn.dataset.act = 'update-confirm-now';
      if (releaseRunning(cu)) {
        nowBtn.disabled = true;
        nowBtn.title = 'Blocked while a release run is active.';
      }
      nowBtn.addEventListener('click', () => submitPending(ctx, cu, 'now'));
      const idleLabel = activeN > 0 ? (isRb ? 'Rollback when idle' : 'Switch & pin when idle') : (isRb ? 'Rollback & pin' : 'Switch & pin');
      const idleBtn = h('button', 'btn btn-primary btn-sm', idleLabel);
      idleBtn.type = 'button';
      idleBtn.dataset.act = 'update-confirm-idle';
      idleBtn.addEventListener('click', () => submitPending(ctx, cu, 'idle'));
      right.append(nowBtn, idleBtn);
    }
    foot.append(cancel, right);
    return foot;
  }

  function buildConfirmBox(ctx, h, cu) {
    const p = ctx.modal.pending;
    const isCurrent = p.kind === 'pin-current';
    const isRb = p.kind === 'rollback';
    const box = h('div', 'upd-confirm');
    const top = h('div', 'ct-between');
    const title = h('strong');
    const headTxt = isCurrent
      ? `Pin machine-wide at current \`${p.version}\` (\`${p.shortCommit}\`)`
      : (isRb ? `Confirm rollback to \`${p.version}\` (\`${p.shortCommit}\`)` : `Confirm switch & pin to \`${p.version}\` (\`${p.shortCommit}\`)`);
    fillText(title, headTxt);
    top.append(title, chipEl(ctx.app(), 'Auto-pins & pauses auto-update', 'purple', false));
    const desc = h('p', 'ct-muted upd-sub');
    fillText(desc, isCurrent
      ? 'Pins the running version without restarting services.'
      : 'Applies to `conveyor-machine`, Board, `conveyor-term`, `~/.local/bin/conveyor`, and non-pinned projects.');
    const reasonIn = h('input', 'field');
    reasonIn.type = 'text';
    reasonIn.id = 'upd-reason';
    reasonIn.maxLength = 240;
    reasonIn.value = p.reason || '';
    reasonIn.placeholder = 'Optional reason (logged to rulings)…';
    reasonIn.setAttribute('aria-label', 'Reason for update action');
    reasonIn.addEventListener('input', () => { p.reason = reasonIn.value; });
    box.append(top, desc, reasonIn, buildConfirmButtons(ctx, h, cu, isCurrent, isRb));
    return box;
  }

  function buildVersionRow(ctx, cu, admin, r) {
    const app = ctx.app(), h = (...a) => app.h(...a), m = ctx.modal;
    const tr = h('tr');
    const verTd = h('td');
    verTd.append(h('strong', null, r.version));
    if (r.isRunning) verTd.append(' ', app.chip('Running', 'ok'));
    if (r.isPinned) verTd.append(' ', chipEl(app, 'Pinned', 'purple', false));
    const shaTd = h('td');
    shaTd.append(h('code', 'why-code', r.shortCommit || '—'));
    const cacheTd = h('td');
    cacheTd.append(r.local ? app.chip('Local', 'quiet') : h('span', 'ct-muted upd-sub', 'GitHub fetch'));
    const notesTd = h('td', 'ct-muted upd-sub', r.notes || '—');
    const actTd = h('td');
    if (!admin) {
      actTd.append(h('span', 'ct-muted upd-sub', 'Admin only'));
    } else if (r.action) {
      const b = h('button', `btn btn-sm ${r.action.primary ? 'btn-primary' : 'btn-quiet'}`, r.action.label);
      b.type = 'button';
      b.dataset.act = `update-ver-${r.action.kind}`;
      b.dataset.commit = r.commit;
      b.addEventListener('click', () => {
        if (r.action.kind === 'unpin') { handleAction(ctx, 'unpin', cu, null); return; }
        m.pending = { kind: r.action.kind, version: r.version, rawVersion: r.rawVersion, commit: r.commit, shortCommit: r.shortCommit, reason: '' };
        m.armedNow = false;
        renderModal(ctx);
      });
      actTd.append(b);
    } else {
      actTd.append(h('span', 'ct-muted upd-sub', '—'));
    }
    tr.append(verTd, shaTd, cacheTd, notesTd, actTd);
    return tr;
  }

  function renderVersionsRows(ctx, tbody, cu, admin) {
    const h = (...a) => ctx.app().h(...a);
    const m = ctx.modal;
    const emptyRow = (msg) => {
      const tr = h('tr'), td = h('td', 'ct-muted', msg);
      td.colSpan = 5;
      tr.append(td);
      return tr;
    };
    if (m.loading && !m.data) { tbody.replaceChildren(emptyRow('Loading versions…')); return; }
    const rows = ctx.R.versionsRowsOf(m.data, cu, { me: ctx.me, query: m.query });
    if (!rows.length) { tbody.replaceChildren(emptyRow(m.error ? 'No versions loaded.' : 'No matching versions.')); return; }
    tbody.replaceChildren(...rows.map((r) => buildVersionRow(ctx, cu, admin, r)));
  }

  function buildVersionsHero(ctx, h, cu, admin, pin, runCommit, runVer) {
    if (pin) return buildPinBanner(ctx, h, cu, pin, admin);
    const hero = h('div', 'upd-hero');
    const left = h('div', 'ct-col');
    const headline = h('div', 'ct-fw7');
    fillText(headline, runVer ? `Running \`${runVer}\`${runCommit ? ` (\`${ctx.R.shortSha(runCommit)}\`)` : ''}` : 'Running version not read');
    left.append(headline, h('span', 'ct-muted upd-sub', 'Rolling back automatically pins this machine so auto-update does not re-upgrade.'));
    hero.append(left);
    if (admin && runCommit) {
      const label = runVer || ctx.R.shortSha(runCommit);
      const pinCur = h('button', 'btn btn-quiet btn-sm', `Pin at current (${label})`);
      pinCur.type = 'button';
      pinCur.dataset.act = 'update-pin-current';
      pinCur.addEventListener('click', () => {
        ctx.modal.pending = { kind: 'pin-current', version: label, rawVersion: '', commit: runCommit, shortCommit: ctx.R.shortSha(runCommit), reason: '' };
        ctx.modal.armedNow = false;
        renderModal(ctx);
      });
      hero.append(pinCur);
    }
    return hero;
  }

  function buildVersionsControls(ctx, h, cu, admin, tbody, runCommit) {
    const m = ctx.modal;
    const controls = h('div', 'ct-row-wrap upd-controls');
    const filterIn = h('input', 'field');
    filterIn.type = 'search';
    filterIn.id = 'upd-filter';
    filterIn.value = m.query;
    filterIn.placeholder = 'Filter versions (version, commit, notes)…';
    filterIn.setAttribute('aria-label', 'Filter Conveyor versions');
    filterIn.addEventListener('input', () => { m.query = filterIn.value; renderVersionsRows(ctx, tbody, cu, admin); });
    controls.append(filterIn);
    if (!admin) return controls;
    const shaIn = h('input', 'field upd-sha-in');
    shaIn.type = 'text';
    shaIn.id = 'upd-custom-sha';
    shaIn.value = m.customSha;
    shaIn.placeholder = 'Or paste 40-char commit SHA…';
    shaIn.setAttribute('aria-label', 'Commit SHA to pin');
    shaIn.addEventListener('input', () => { m.customSha = shaIn.value; m.shaErr = ''; });
    const pinShaBtn = h('button', 'btn btn-quiet btn-sm', 'Pin SHA');
    pinShaBtn.type = 'button';
    pinShaBtn.dataset.act = 'update-pin-sha';
    pinShaBtn.addEventListener('click', () => {
      const chk = ctx.R.validatePinSha(shaIn.value);
      if (!chk.ok) { m.shaErr = chk.error; renderModal(ctx); return; }
      m.shaErr = '';
      m.customSha = chk.sha;
      m.pending = { kind: runCommit && chk.sha === runCommit ? 'pin-current' : 'pin', version: ctx.R.shortSha(chk.sha), rawVersion: '', commit: chk.sha, shortCommit: ctx.R.shortSha(chk.sha), reason: '' };
      m.armedNow = false;
      renderModal(ctx);
    });
    controls.append(shaIn, pinShaBtn);
    return controls;
  }

  function renderVersionsTab(ctx, body, foot, cu, admin) {
    const app = ctx.app(), h = (...a) => app.h(...a), m = ctx.modal;
    const pin = ctx.R.pinOf(cu);
    const runCommit = runningCommitOf(cu, m.data);
    const runVer = (cu && cu.host && ctx.R.fmtVersion(cu.host.version))
      || (cu && cu.current && ctx.R.fmtVersion(cu.current.version))
      || ctx.R.shortSha(runCommit);
    body.append(buildVersionsHero(ctx, h, cu, admin, pin, runCommit, runVer));
    if (admin && m.pending) body.append(buildConfirmBox(ctx, h, cu));
    if (m.error) {
      const errBox = h('div', 'upd-err-box');
      const row = h('div', 'ct-between');
      const reloadBtn = h('button', 'btn btn-quiet btn-sm', 'Reload list');
      reloadBtn.type = 'button';
      reloadBtn.addEventListener('click', () => loadVersions(ctx));
      row.append(h('span', null, m.error), reloadBtn);
      errBox.append(row);
      body.append(errBox);
    }
    const tbody = h('tbody');
    body.append(buildVersionsControls(ctx, h, cu, admin, tbody, runCommit));
    if (m.shaErr) body.append(h('p', 'upd-err-text', m.shaErr));
    const wrap = h('div', 'upd-table-wrap');
    const table = h('table', 'upd-table');
    const thead = h('thead'), hr = h('tr');
    ['Version', 'Commit', 'Cache', 'Notes', 'Action'].forEach((col) => hr.append(h('th', null, col)));
    thead.append(hr);
    renderVersionsRows(ctx, tbody, cu, admin);
    table.append(thead, tbody);
    wrap.append(table);
    body.append(wrap);
    const leftFoot = h('div', 'ct-row');
    if (!admin) leftFoot.append(app.chip('Admin only', 'quiet'));
    const rightFoot = h('div', 'ct-row');
    const closeBtn = h('button', 'btn btn-quiet', 'Close');
    closeBtn.type = 'button';
    closeBtn.dataset.closeOverlay = '';
    rightFoot.append(closeBtn);
    foot.append(leftFoot, rightFoot);
  }

  function buildOverviewAdminBtns(ctx, h, cu, state, pin) {
    const btns = [];
    const mk = (label, act, primary, disabled = false) => {
      const b = h('button', `btn btn-sm ${primary ? 'btn-primary' : 'btn-quiet'}`, label);
      b.type = 'button';
      b.disabled = disabled;
      b.dataset.act = `update-${act}`;
      b.addEventListener('click', () => handleAction(ctx, act, cu, null));
      return b;
    };
    btns.push(mk(ctx.checking ? 'Checking…' : 'Check now', 'check', false, ctx.checking));
    if (state === 'blocked') btns.push(mk('Retry update', 'retry', true));
    else if (state === 'draining') btns.push(mk('Cancel drain', 'cancel', false), mk('Update now', 'apply-now', true, releaseRunning(cu)));
    else if (ctx.R.hasUpdate(cu) && !pin && state !== 'applying' && state !== 'off') {
      btns.push(mk(activeCardsCount(cu) > 0 ? 'Drain & update' : 'Update now', 'apply-idle', true));
    }
    return btns;
  }

  function buildOverviewHero(ctx, app, h, cu, state) {
    const checks = ctx.R.healthChecksOf(cu, { me: ctx.me, checking: ctx.checking, checkedAgo: checkedAgoOf(app, cu), pinAgo: pinAgoOf(app, ctx.R, cu) });
    const verRow = checks && checks[0] ? checks[0] : null;
    if (!verRow) return [];
    const nodes = [];
    const hero = h('div', 'upd-hero');
    const left = h('div', 'ct-col');
    const textEl = h('span');
    fillText(textEl, verRow.text);
    left.append(textEl);
    if (verRow.next) {
      const nextEl = h('span', 'ct-muted upd-sub');
      fillText(nextEl, `Next: ${verRow.next}`);
      left.append(nextEl);
    }
    hero.append(left, chipEl(app, verRow.chip.label, verRow.chip.tone, verRow.chip.spinner));
    nodes.push(hero);
    if (verRow.output && verRow.output.tail) {
      const box = h('div', state === 'blocked' ? 'upd-err-box' : 'upd-note-box');
      box.append(h('pre', 'upd-pre', verRow.output.tail));
      nodes.push(box);
    }
    return nodes;
  }

  function renderOverviewTab(ctx, body, foot, cu, admin) {
    const app = ctx.app(), h = (...a) => app.h(...a);
    const state = ctx.R.stateOf(cu);
    const pin = ctx.R.pinOf(cu);
    body.append(...buildOverviewHero(ctx, app, h, cu, state));
    if (pin) body.append(buildPinBanner(ctx, h, cu, pin, admin));
    const drift = ctx.R.driftOf(cu);
    if (drift.drift) {
      const dBox = h('div', 'upd-warn-box ct-between');
      const dTxt = h('span');
      fillText(dTxt, drift.summary);
      dBox.append(dTxt);
      if (admin) {
        const sync = h('button', 'btn btn-quiet btn-sm', 'Sync Board');
        sync.type = 'button';
        sync.dataset.act = 'update-sync-board';
        sync.addEventListener('click', () => handleAction(ctx, 'sync-board', cu, null));
        dBox.append(sync);
      }
      body.append(dBox);
    }
    const lat = cu && cu.latest && typeof cu.latest === 'object' ? cu.latest : null;
    if (lat && typeof lat.notes === 'string' && lat.notes.trim() && ctx.R.hasUpdate(cu)) {
      const noteBox = h('div', 'upd-note-box');
      noteBox.append(h('div', 'ct-fw6 upd-sub', `Release notes — ${ctx.R.fmtVersion(lat.version) || ctx.R.shortSha(lat.commit)}`));
      noteBox.append(h('pre', 'upd-pre', lat.notes.trim()));
      body.append(noteBox);
    }
    const leftFoot = h('div', 'ct-row');
    const verBtn = h('button', 'btn btn-quiet btn-sm', 'Versions, Pin & Rollback');
    verBtn.type = 'button';
    verBtn.addEventListener('click', () => { ctx.modal.tab = 'versions'; renderModal(ctx); loadVersions(ctx); });
    leftFoot.append(verBtn);
    if (!admin) leftFoot.append(app.chip('Admin only', 'quiet'));
    const rightFoot = h('div', 'ct-row');
    if (admin) rightFoot.append(...buildOverviewAdminBtns(ctx, h, cu, state, pin));
    const closeBtn = h('button', 'btn btn-quiet', 'Close');
    closeBtn.type = 'button';
    closeBtn.dataset.closeOverlay = '';
    rightFoot.append(closeBtn);
    foot.append(leftFoot, rightFoot);
  }

  function renderModal(ctx) {
    const app = ctx.app(), h = (...a) => app.h(...a), m = ctx.modal;
    const el = ensureModal(ctx);
    const cu = getCu(app);
    const admin = ctx.R.isAdmin(ctx.me);
    const head = h('header', 'sheet-head');
    const title = h('h2', null, m.tab === 'versions' ? 'Conveyor Versions — Pin & Rollback' : 'Conveyor Update');
    title.id = 'update-modal-title';
    const closeX = h('button', 'btn btn-quiet btn-sm', 'Close');
    closeX.type = 'button';
    closeX.dataset.closeOverlay = '';
    head.append(title, closeX);

    const tabs = h('div', 'upd-tabs');
    tabs.setAttribute('role', 'tablist');
    [['overview', 'Details'], ['versions', 'Versions, Pin & Rollback']].forEach(([key, label]) => {
      const tb = h('button', `upd-tab${m.tab === key ? ' active' : ''}`, label);
      tb.type = 'button';
      tb.setAttribute('role', 'tab');
      tb.setAttribute('aria-selected', m.tab === key ? 'true' : 'false');
      tb.addEventListener('click', () => {
        if (m.tab === key) return;
        m.tab = key;
        renderModal(ctx);
        if (key === 'versions') loadVersions(ctx);
      });
      tabs.append(tb);
    });

    const body = h('div', 'sheet-body');
    const foot = h('footer', 'sheet-foot');
    if (m.tab === 'versions') renderVersionsTab(ctx, body, foot, cu, admin);
    else renderOverviewTab(ctx, body, foot, cu, admin);
    el.replaceChildren(head, tabs, body, foot);
  }

  function renderModalIfOpen(ctx) {
    const m = ctx.modal;
    if (!m || !m.el || !ctx.OV || typeof ctx.OV.shows !== 'function' || !ctx.OV.shows(m.el)) return;
    const active = document.activeElement;
    if (active && m.el.contains(active) && (active.id === 'upd-filter' || active.id === 'upd-custom-sha' || active.id === 'upd-reason')) return;
    renderModal(ctx);
  }

  function openModal(ctx, tab) {
    if (!ctx.OV || typeof ctx.OV.dialog !== 'function') return;
    const m = ctx.modal;
    m.tab = tab === 'versions' ? 'versions' : 'overview';
    m.pending = null;
    m.armedNow = false;
    m.shaErr = '';
    const el = ensureModal(ctx);
    renderModal(ctx);
    ctx.OV.dialog(el, 'modal', null, null);
    if (m.tab === 'versions') loadVersions(ctx);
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
        if (wasAdmin !== ctx.R.isAdmin(ctx.me)) { ctx.redraw(); renderModalIfOpen(ctx); }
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
      modal: { el: null, tab: 'overview', loading: false, error: '', data: null, query: '', customSha: '', shaErr: '', pending: null, armedNow: false },
    };
    return {
      loadMe: () => loadMe(ctx),
      cu: () => getCu(ctx.app()),
      me: () => ctx.me,
      checking: () => ctx.checking,
      checkedAgo: () => checkedAgoOf(ctx.app(), getCu(ctx.app())),
      pinAgo: () => pinAgoOf(ctx.app(), ctx.R, getCu(ctx.app())),
      act: (id, cu, dismissKey) => handleAction(ctx, id, cu, dismissKey),
      chipEl: (label, tone, spinner) => chipEl(ctx.app(), label, tone, spinner),
      alertNode: () => alertNode(ctx),
      pipInfo: () => pipInfo(ctx),
      makePipEl: (pip) => makePipEl(ctx.app(), pip),
      pulseBlock: () => pulseBlock(ctx),
      isAdmin: () => ctx.R.isAdmin(ctx.me),
      setMe: (me) => { ctx.me = me && typeof me === 'object' ? me : null; renderModalIfOpen(ctx); },
    };
  }

  window.CT_SHELL_UPDATE = Object.freeze({ create });
})();
