// SPDX-License-Identifier: Apache-2.0
// Two-tab Conveyor Update modal (window.UPDATE_MODAL): "Overview & Status" and "Versions, Pin & Rollback",
// rendered inside CT_OVERLAYS. Uses app.twice() for 2-click Update now / Rollback now / Switch now guards
// (disabled while a release run is active) and DASH_APP.text.fill for machine/reason strings with backticks.
(() => {
  'use strict';

  const FULL_SHA_RE = /^[0-9a-f]{40}$/;

  function activeCardsCount(cu) {
    if (cu && cu.activity && Number.isInteger(cu.activity.activeCards) && cu.activity.activeCards >= 0) return cu.activity.activeCards;
    if (cu && cu.worker && Array.isArray(cu.worker.busyCards)) return cu.worker.busyCards.length;
    return 0;
  }

  function releaseRunning(cu) {
    return Boolean(cu && cu.activity && cu.activity.releaseRunning === true);
  }

  function runningCommitOf(cu, versionsData) {
    const list = [
      versionsData && versionsData.running,
      cu && cu.host && cu.host.commit,
      cu && cu.current && cu.current.machineCommit,
      cu && cu.current && cu.current.commit,
    ];
    for (const c of list) {
      if (typeof c === 'string' && FULL_SHA_RE.test(c.trim().toLowerCase())) return c.trim().toLowerCase();
    }
    return '';
  }

  function safeHttpsUrl(raw) {
    if (typeof raw !== 'string' || !raw.trim()) return '';
    try {
      const u = new URL(raw.trim());
      return u.protocol === 'https:' ? u.toString() : '';
    } catch { return ''; }
  }

  function armTwice(ctx, btn, tier, ask, onGo, disabled, disabledTitle) {
    if (disabled) {
      btn.disabled = true;
      if (disabledTitle) btn.title = disabledTitle;
      return btn;
    }
    const app = ctx.app();
    if (typeof app.twice === 'function') return app.twice(btn, tier, ask, onGo);
    btn.addEventListener('click', onGo);
    return btn;
  }

  function settingsBtn(ctx, h) {
    const b = h('button', 'btn btn-quiet btn-sm', 'Auto-update settings →');
    b.type = 'button';
    b.dataset.act = 'update-go-settings';
    b.addEventListener('click', () => {
      close(ctx, false);
      if (typeof ctx.go === 'function') ctx.go('rules', 'projects');
    });
    return b;
  }

  function runModalUpdate(ctx, spec, path, body, okMsg, opts) {
    const key = spec.key || (spec.btn && spec.btn.dataset && spec.btn.dataset.focus) || `update:${spec.act || 'action'}`;
    ctx.fbKeys.add(key);
    return ctx.runUpdate({ ...spec, key }, path, body, okMsg, opts);
  }

  function runModalAct(ctx, id, cu, dismissKey, from) {
    const key = (from && from.dataset && from.dataset.focus) || `update:${id}`;
    ctx.fbKeys.add(key);
    return ctx.act(id, cu, dismissKey, from);
  }

  function submitPending(ctx, cu, mode, btn) {
    const p = ctx.pending;
    if (!p || !ctx.R.isAdmin(ctx.getMe())) return;
    const reason = String(p.reason || '').trim().slice(0, 240);
    if (p.kind === 'rollback') {
      const msg = mode === 'now'
        ? `Rolling back to ${p.version || p.shortCommit}.`
        : `Rollback to ${p.version || p.shortCommit} queued for when idle.`;
      const done = mode === 'now' ? 'Rolled back' : 'Rollback queued';
      const key = (btn && btn.dataset && btn.dataset.focus) || 'update:rollback';
      runModalUpdate(ctx, { act: 'rollback', btn, key, done, onRetry: () => submitPending(ctx, cu, mode, btn) }, 'api/update/rollback', { target: p.commit, mode, reason }, msg, { closeModal: true });
      return;
    }
    const body = { target: p.commit, mode: p.kind === 'pin-current' ? 'idle' : mode, reason };
    if (p.rawVersion) body.version = p.rawVersion.slice(0, 128);
    const msg = p.kind === 'pin-current'
      ? `Pinned Conveyor at ${p.version || p.shortCommit}.`
      : (mode === 'now'
        ? `Switching and pinning to ${p.version || p.shortCommit}.`
        : `Switch & pin to ${p.version || p.shortCommit} queued for when idle.`);
    const act = p.kind === 'pin-current' ? 'pin-current' : 'pin';
    const done = p.kind === 'pin-current' ? 'Pinned' : (mode === 'now' ? 'Switching & pinning' : 'Pin queued');
    const key = (btn && btn.dataset && btn.dataset.focus) || `update:${act}`;
    runModalUpdate(ctx, { act, btn, key, done, onRetry: () => submitPending(ctx, cu, mode, btn) }, 'api/update/pin', body, msg, { closeModal: true });
  }

  function clearModalFeedback(ctx, root = ctx.el) {
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    if (!af) return;
    const keys = new Set();
    if (root && typeof root.querySelectorAll === 'function') {
      for (const node of root.querySelectorAll('[data-focus]')) {
        if (node.dataset?.focus) keys.add(node.dataset.focus);
      }
    }
    if (root === ctx.el) {
      for (const key of ctx.fbKeys) keys.add(key);
    }
    for (const key of keys) {
      const phase = af.stateOf?.(key)?.phase;
      if (phase === 'bad' || phase === 'lost') {
        af.clear?.(key);
        ctx.fbKeys.delete(key);
      } else if (!phase && root === ctx.el) {
        ctx.fbKeys.delete(key);
      }
    }
  }

  function syncBusy(ctx) {
    const el = ctx.el;
    if (!el) return;
    const busy = Boolean(el.querySelector('button.is-run'));
    if (busy) el.setAttribute('aria-busy', 'true');
    else el.removeAttribute('aria-busy');
    el.querySelectorAll([
      '[data-close-overlay]',
      '[data-act="update-pick-cancel"]',
      '[data-act="update-go-settings"]',
      '[data-act="update-pin-current"]',
      '[data-act="update-pin-sha"]',
      '[data-act="update-quick-rollback"]',
      '[data-act^="update-ver-"]',
      '[role="tab"]',
      '#upd-reason',
      '#upd-filter',
    ].join(', ')).forEach((node) => {
      if (busy) {
        if (!node.disabled) node.dataset.updBusyDisabled = '1';
        node.disabled = true;
      } else if (node.dataset.updBusyDisabled === '1') {
        delete node.dataset.updBusyDisabled;
        if (node.dataset.afDisabled !== '1' && node.dataset.afPhase !== 'ok' && node.dataset.afPhase !== 'run') {
          node.disabled = false;
        }
      }
    });
  }

  function ensureEl(ctx) {
    if (ctx.el) return ctx.el;
    const el = ctx.app().h('div', 'modal-card wide upd-modal');
    el.id = 'update-modal';
    el.setAttribute('role', 'dialog');
    el.setAttribute('aria-modal', 'true');
    el.setAttribute('aria-labelledby', 'update-modal-title');
    el.hidden = true;
    const bg = document.getElementById('overlay-bg');
    if (bg) {
      // Close on direct backdrop click, matching parts/heals-detail.js without changing other overlays.
      bg.addEventListener('click', (e) => {
        if (e.target === e.currentTarget && !el.hidden && ctx.OV && ctx.OV.shows(el) && el.getAttribute('aria-busy') !== 'true' && !el.querySelector('button.is-run')) {
          clearModalFeedback(ctx);
          ctx.OV.close(true);
        }
      });
    }
    if (typeof window !== 'undefined' && typeof window.MutationObserver === 'function') {
      new window.MutationObserver(() => {
        if (el.hidden) {
          el.removeAttribute('aria-busy');
          clearModalFeedback(ctx);
        }
      }).observe(el, { attributes: true, attributeFilter: ['hidden'] });
    }
    ctx.el = el;
    return el;
  }

  function close(ctx, back) {
    clearModalFeedback(ctx);
    ctx.el?.removeAttribute('aria-busy');
    ctx.pending = null;
    if (ctx.el && ctx.OV && typeof ctx.OV.shows === 'function' && ctx.OV.shows(ctx.el)) {
      ctx.OV.close(Boolean(back));
    }
  }

  function loadVersions(ctx) {
    if (typeof window.fetch !== 'function' || ctx.loading) return;
    ctx.loading = true;
    ctx.error = '';
    renderIfOpen(ctx);
    window.fetch('api/update/versions')
      .then((res) => {
        if (!res || !res.ok) throw new Error(`server answered ${res ? res.status : 'error'}`);
        return res.json();
      })
      .then((data) => {
        if (!data || typeof data !== 'object' || !Array.isArray(data.versions)) {
          throw new Error('unexpected versions response');
        }
        ctx.data = data;
        ctx.error = '';
      })
      .catch((err) => {
        ctx.error = `Could not load versions: ${err && err.message ? err.message : 'request failed'}.`;
      })
      .finally(() => {
        ctx.loading = false;
        renderIfOpen(ctx);
      });
  }

  function buildPinBanner(ctx, h, cu, pin, admin) {
    const app = ctx.app();
    const banner = h('div', 'upd-pin-banner');
    const info = h('div', 'ct-col');
    const line = h('div', 'ct-fw7');
    const sha = pin.commit ? ` (\`${ctx.R.shortSha(pin.commit)}\`)` : '';
    ctx.fillText(line, `Pinned machine-wide at \`${pin.version}\`${sha}`);
    const pAgo = ctx.pinAgo();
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
      btn.dataset.focus = 'update:modal:unpin';
      btn.addEventListener('click', () => runModalAct(ctx, 'unpin', cu, null, btn));
      banner.append(btn);
    } else {
      banner.append(app.chip('Admin only', 'quiet'));
    }
    return banner;
  }

  function buildConfirmButtons(ctx, h, cu, isCurrent, isRb) {
    const activeN = activeCardsCount(cu);
    const foot = h('div', 'ct-between');
    const cancel = h('button', 'btn btn-quiet btn-sm', 'Cancel');
    cancel.type = 'button';
    cancel.dataset.act = 'update-pick-cancel';
    cancel.addEventListener('click', () => {
      clearModalFeedback(ctx, cancel.closest('.upd-confirm'));
      ctx.pending = null;
      render(ctx);
    });
    const right = h('div', 'ct-row');
    if (isCurrent) {
      const go = h('button', 'btn btn-primary btn-sm', 'Pin at current');
      go.type = 'button';
      go.dataset.act = 'update-confirm-pin';
      go.dataset.focus = `update:modal:pin-current:${ctx.pending?.commit || ''}`;
      go.addEventListener('click', () => submitPending(ctx, cu, 'idle', go));
      right.append(go);
    } else {
      const nowBtn = h('button', 'btn btn-quiet btn-sm', isRb ? 'Rollback now' : 'Switch now');
      nowBtn.type = 'button';
      nowBtn.dataset.act = 'update-confirm-now';
      nowBtn.dataset.focus = `update:modal:${isRb ? 'rollback' : 'pin'}:now:${ctx.pending?.commit || ''}`;
      const ask = activeN > 0 ? `Click again to restart now (${activeN} active)` : 'Click again to restart now';
      armTwice(ctx, nowBtn, 'spend', ask, () => submitPending(ctx, cu, 'now', nowBtn), releaseRunning(cu), 'Blocked while a release run is active.');
      const idleLabel = activeN > 0 ? (isRb ? 'Rollback when idle' : 'Switch & pin when idle') : (isRb ? 'Rollback & pin' : 'Switch & pin');
      const idleBtn = h('button', 'btn btn-primary btn-sm', idleLabel);
      idleBtn.type = 'button';
      idleBtn.dataset.act = 'update-confirm-idle';
      idleBtn.dataset.focus = `update:modal:${isRb ? 'rollback' : 'pin'}:idle:${ctx.pending?.commit || ''}`;
      idleBtn.addEventListener('click', () => submitPending(ctx, cu, 'idle', idleBtn));
      right.append(nowBtn, idleBtn);
    }
    foot.append(cancel, right);
    return foot;
  }

  function buildConfirmBox(ctx, h, cu) {
    const p = ctx.pending;
    const isCurrent = p.kind === 'pin-current';
    const isRb = p.kind === 'rollback';
    const box = h('div', 'upd-confirm');
    const top = h('div', 'ct-between');
    const title = h('strong');
    const headTxt = isCurrent
      ? `Pin machine-wide at current \`${p.version}\` (\`${p.shortCommit}\`)`
      : (isRb ? `Confirm rollback to \`${p.version}\` (\`${p.shortCommit}\`)` : `Confirm switch & pin to \`${p.version}\` (\`${p.shortCommit}\`)`);
    ctx.fillText(title, headTxt);
    top.append(title, ctx.chipEl('Auto-pins & pauses auto-update', 'purple', false));
    const desc = h('p', 'ct-muted upd-sub');
    ctx.fillText(desc, isCurrent
      ? 'Pins the running version without restarting services. Auto-update pauses until unpinned.'
      : 'Switching or rolling back pins this machine and pauses auto-update until unpinned. Applies to `conveyor-machine`, Board, `conveyor-term`, `~/.local/bin/conveyor`, and non-pinned projects.');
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
    const app = ctx.app(), h = (...a) => app.h(...a);
    const tr = h('tr');
    const verTd = h('td');
    verTd.append(h('strong', null, r.version));
    if (r.isRunning) verTd.append(' ', app.chip('Running', 'ok'));
    if (r.isPinned) verTd.append(' ', ctx.chipEl('Pinned', 'purple', false));
    const shaTd = h('td');
    shaTd.append(h('code', 'why-code', r.shortCommit || '—'));
    const cacheTd = h('td');
    cacheTd.append(r.local ? app.chip('Local (instant)', 'quiet') : h('span', 'ct-muted upd-sub', 'GitHub fetch'));
    const notesTd = h('td', 'ct-muted upd-sub', r.notes || '—');
    const actTd = h('td');
    if (!admin) {
      actTd.append(h('span', 'ct-muted upd-sub', 'Admin only'));
    } else if (r.action) {
      const b = h('button', `btn btn-sm ${r.action.primary ? 'btn-primary' : 'btn-quiet'}`, r.action.label);
      b.type = 'button';
      b.dataset.act = `update-ver-${r.action.kind}`;
      b.dataset.commit = r.commit;
      if (r.action.kind === 'unpin') b.dataset.focus = `update:modal:ver-unpin:${r.commit || r.version}`;
      b.addEventListener('click', () => {
        if (r.action.kind === 'unpin') { runModalAct(ctx, 'unpin', cu, null, b); return; }
        clearModalFeedback(ctx);
        ctx.pending = { kind: r.action.kind, version: r.version, rawVersion: r.rawVersion, commit: r.commit, shortCommit: r.shortCommit, reason: '' };
        render(ctx);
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
    const emptyRow = (msg) => {
      const tr = h('tr'), td = h('td', 'ct-muted', msg);
      td.colSpan = 5;
      tr.append(td);
      return tr;
    };
    if (ctx.loading && !ctx.data) { tbody.replaceChildren(emptyRow('Loading versions…')); return; }
    const rows = ctx.R.versionsRowsOf(ctx.data, cu, { me: ctx.getMe(), query: ctx.query });
    if (!rows.length) { tbody.replaceChildren(emptyRow(ctx.error ? 'No versions loaded.' : 'No matching versions.')); return; }
    tbody.replaceChildren(...rows.map((r) => buildVersionRow(ctx, cu, admin, r)));
  }

  function buildVersionsHero(ctx, h, cu, admin, pin, runCommit, runVer) {
    if (pin) return buildPinBanner(ctx, h, cu, pin, admin);
    const hero = h('div', 'upd-hero');
    const left = h('div', 'ct-col');
    const headline = h('div', 'ct-fw7');
    ctx.fillText(headline, runVer ? `Running \`${runVer}\`${runCommit ? ` (\`${ctx.R.shortSha(runCommit)}\`)` : ''}` : 'Running version not read');
    left.append(headline, h('span', 'ct-muted upd-sub', 'Rolling back automatically pins this machine so auto-update does not re-upgrade.'));
    hero.append(left);
    if (admin && runCommit) {
      const label = runVer || ctx.R.shortSha(runCommit);
      const pinCur = h('button', 'btn btn-quiet btn-sm', `Pin at current (${label})`);
      pinCur.type = 'button';
      pinCur.dataset.act = 'update-pin-current';
      pinCur.addEventListener('click', () => {
        clearModalFeedback(ctx);
        ctx.pending = { kind: 'pin-current', version: label, rawVersion: '', commit: runCommit, shortCommit: ctx.R.shortSha(runCommit), reason: '' };
        render(ctx);
      });
      hero.append(pinCur);
    }
    return hero;
  }

  function buildVersionsControls(ctx, h, cu, admin, tbody, runCommit) {
    const controls = h('div', 'ct-row-wrap upd-controls');
    const filterIn = h('input', 'field');
    filterIn.type = 'search';
    filterIn.id = 'upd-filter';
    filterIn.value = ctx.query;
    filterIn.placeholder = 'Filter versions (tag, SHA, notes)…';
    filterIn.setAttribute('aria-label', 'Filter Conveyor versions');
    filterIn.addEventListener('input', () => {
      if (filterIn.disabled) return;
      ctx.query = filterIn.value;
      renderVersionsRows(ctx, tbody, cu, admin);
      if (ctx.el && ctx.el.isConnected && !ctx.el.hidden) window.ACT_FEEDBACK?.sync?.(tbody);
      syncBusy(ctx);
    });
    controls.append(filterIn);
    if (!admin) return controls;
    const shaIn = h('input', 'field upd-sha-in');
    shaIn.type = 'text';
    shaIn.id = 'upd-custom-sha';
    shaIn.value = ctx.customSha;
    shaIn.placeholder = 'Or paste 40-char commit SHA…';
    shaIn.setAttribute('aria-label', 'Commit SHA to pin');
    shaIn.addEventListener('input', () => { ctx.customSha = shaIn.value; ctx.shaErr = ''; });
    const pinShaBtn = h('button', 'btn btn-quiet btn-sm', 'Pin SHA');
    pinShaBtn.type = 'button';
    pinShaBtn.dataset.act = 'update-pin-sha';
    pinShaBtn.addEventListener('click', () => {
      const chk = ctx.R.validatePinSha(shaIn.value);
      if (!chk.ok) { ctx.shaErr = chk.error; render(ctx); return; }
      clearModalFeedback(ctx);
      ctx.shaErr = '';
      ctx.customSha = chk.sha;
      ctx.pending = { kind: runCommit && chk.sha === runCommit ? 'pin-current' : 'pin', version: ctx.R.shortSha(chk.sha), rawVersion: '', commit: chk.sha, shortCommit: ctx.R.shortSha(chk.sha), reason: '' };
      render(ctx);
    });
    controls.append(shaIn, pinShaBtn);
    return controls;
  }

  function renderVersionsTab(ctx, body, foot, cu, admin) {
    const app = ctx.app(), h = (...a) => app.h(...a);
    const pin = ctx.R.pinOf(cu);
    const runCommit = runningCommitOf(cu, ctx.data);
    const runVer = (cu && cu.host && ctx.R.fmtVersion(cu.host.version))
      || (cu && cu.current && ctx.R.fmtVersion(cu.current.version))
      || ctx.R.shortSha(runCommit);
    body.append(buildVersionsHero(ctx, h, cu, admin, pin, runCommit, runVer));
    if (admin && ctx.pending) body.append(buildConfirmBox(ctx, h, cu));
    if (ctx.error) {
      const errBox = h('div', 'upd-err-box ct-between');
      const reloadBtn = h('button', 'btn btn-quiet btn-sm', 'Reload list');
      reloadBtn.type = 'button';
      reloadBtn.addEventListener('click', () => loadVersions(ctx));
      errBox.append(h('span', null, ctx.error), reloadBtn);
      body.append(errBox);
    }
    const tbody = h('tbody');
    body.append(buildVersionsControls(ctx, h, cu, admin, tbody, runCommit));
    if (ctx.shaErr) body.append(h('p', 'upd-err-text', ctx.shaErr));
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
    leftFoot.append(settingsBtn(ctx, h));
    if (!admin) leftFoot.append(app.chip('Admin only', 'quiet'));
    const closeBtn = h('button', 'btn btn-quiet', 'Close');
    closeBtn.type = 'button';
    closeBtn.dataset.closeOverlay = '';
    foot.append(leftFoot, closeBtn);
  }

  function buildOverviewHero(ctx, app, h, cu, state, pin) {
    const run = ctx.R.runningOf(cu);
    const lat = ctx.R.latestOf(cu);
    const pol = ctx.R.policyDetailsOf(cu);
    const upd = ctx.R.hasUpdate(cu);
    const hero = h('div', 'upd-hero');
    const left = h('div', 'ct-col');
    const arrow = h('div', 'upd-ver-arrow');
    if (upd && lat && state !== 'uptodate') {
      arrow.append(h('span', null, run.version || '—'), h('span', 'ct-muted', '→'), h('span', 'upd-ver-target', lat.version));
      if (lat.commit) arrow.append(' ', h('span', 'upd-ver-sha', `(${ctx.R.shortSha(lat.commit)})`));
    } else {
      arrow.append(h('span', null, run.version || '—'));
      if (run.commit) arrow.append(' ', h('span', 'upd-ver-sha', `(${ctx.R.shortSha(run.commit)})`));
    }
    const metaParts = [];
    if (upd && lat && lat.publishedAt) {
      const pAgo = ctx.agoOf(lat.publishedAt);
      metaParts.push(pAgo ? `Published ${pAgo} ago` : `Published ${lat.publishedAt}`);
    }
    metaParts.push(`Channel: ${ctx.R.channelLabel(pol.channel)}`);
    const meta = h('span', 'ct-muted upd-sub', metaParts.join(' · '));
    const safeUrl = upd && lat ? safeHttpsUrl(lat.url) : '';
    if (safeUrl) {
      const a = h('a', 'upd-rel-link', 'GitHub release ↗');
      a.href = safeUrl;
      a.target = '_blank';
      a.rel = 'noopener';
      meta.append(' · ', a);
    }
    left.append(arrow, meta);
    const statusChip = ctx.R.rulesStatusChipOf(cu);
    if (statusChip.error) left.append(ctx.fillText(h('div', 'ct-muted'), statusChip.error));
    const chipLabel = state === 'blocked' ? 'Stopped before restart' : (pin ? 'Pinned · auto-update paused' : statusChip.label);
    hero.append(left, ctx.chipEl(chipLabel, statusChip.tone, state === 'applying'));
    return hero;
  }

  function buildStepper(ctx, h, cu) {
    const steps = ctx.R.stepperOf(cu);
    const box = h('div', 'upd-steps');
    steps.forEach((s) => {
      const item = h('div', 'upd-step');
      const dot = h('span', `upd-step-dot ${s.status}`, s.status === 'done' ? '✓' : (s.status === 'bad' ? '!' : String(s.num)));
      const text = h('div', 'ct-col');
      const desc = h('span', 'ct-muted upd-sub');
      ctx.fillText(desc, s.desc);
      text.append(h('strong', null, s.title), desc);
      item.append(dot, text);
      box.append(item);
    });
    return box;
  }

  function buildScopeTable(ctx, app, h, cu) {
    const rows = ctx.R.scopeRowsOf(cu);
    if (!rows.length) return null;
    const sec = h('div', 'ct-col');
    sec.append(h('p', 'upd-sec-title', 'Machine-wide update scope'));
    const wrap = h('div', 'upd-table-wrap');
    const table = h('table', 'upd-table');
    const thead = h('thead'), hr = h('tr');
    ['Component / Project', 'Current', 'Target', 'Status'].forEach((col) => hr.append(h('th', null, col)));
    thead.append(hr);
    const tbody = h('tbody');
    rows.forEach((r) => {
      const tr = h('tr');
      const nameTd = h('td');
      if (r.kind === 'project') nameTd.append(app.tag(r.label));
      else nameTd.append(h('code', null, r.label));
      const curTd = h('td');
      curTd.append(h('code', null, r.current));
      const tgtTd = h('td');
      tgtTd.append(h('code', null, r.target));
      const actTd = h('td');
      actTd.append(ctx.chipEl(r.action, r.tone, false));
      tr.append(nameTd, curTd, tgtTd, actTd);
      tbody.append(tr);
    });
    table.append(thead, tbody);
    wrap.append(table);
    sec.append(wrap);
    return sec;
  }

  function buildBlockedBox(ctx, h, cu, admin) {
    const checks = ctx.R.healthChecksOf(cu, { me: ctx.getMe(), checking: ctx.isChecking(), checkedAgo: ctx.checkedAgo(), pinAgo: ctx.pinAgo() });
    const verRow = checks && checks[0] ? checks[0] : null;
    const drift = ctx.R.driftOf(cu);
    const box = h('div', 'upd-err-box');
    const head = h('div', 'ct-between');
    const msg = h('span');
    ctx.fillText(msg, (verRow && verRow.next) || 'Pre-check failed before restart. No running service was restarted.');
    head.append(msg);
    if (drift.drift && admin) {
      const run = ctx.R.runningOf(cu);
      const sync = h('button', 'btn btn-quiet btn-sm', run.version ? `Sync Board to ${run.version}` : 'Sync Board');
      sync.type = 'button';
      sync.dataset.act = 'update-sync-board';
      sync.dataset.focus = 'update:modal:sync-board';
      sync.addEventListener('click', () => runModalAct(ctx, 'sync-board', cu, null, sync));
      head.append(sync);
    }
    box.append(head);
    if (verRow && verRow.output && verRow.output.tail) {
      box.append(h('pre', 'upd-pre', verRow.output.tail));
    }
    return box;
  }

  function buildOverviewLeftFoot(ctx, h, cu, state, admin) {
    const left = h('div', 'ct-row');
    left.append(settingsBtn(ctx, h));
    const skipTag = ctx.R.skipTagOf(cu);
    if (admin && skipTag && (state === 'scheduled' || state === 'available')) {
      const skipBtn = h('button', 'btn btn-quiet btn-sm', `Skip ${skipTag}`);
      skipBtn.type = 'button';
      skipBtn.dataset.act = 'update-skip';
      skipBtn.dataset.focus = `update:modal:skip:${skipTag}`;
      skipBtn.addEventListener('click', () => {
        runModalUpdate(ctx, { act: 'skip', btn: skipBtn }, 'api/update/skip', { version: skipTag }, `Skipped ${skipTag}.`, { closeModal: true });
      });
      left.append(skipBtn);
    }
    const prev = ctx.R.previousVersionOf(cu, ctx.data);
    if (admin && prev && (state === 'uptodate' || state === 'pinned')) {
      const rbBtn = h('button', 'btn btn-quiet btn-sm', `Rollback to ${prev.version}…`);
      rbBtn.type = 'button';
      rbBtn.dataset.act = 'update-quick-rollback';
      rbBtn.addEventListener('click', () => {
        clearModalFeedback(ctx);
        ctx.tab = 'versions';
        ctx.pending = { kind: 'rollback', version: prev.version, rawVersion: prev.rawVersion, commit: prev.commit, shortCommit: prev.shortCommit, reason: '' };
        render(ctx);
        loadVersions(ctx);
      });
      left.append(rbBtn);
    }
    if (!admin) left.append(ctx.app().chip('Admin only', 'quiet'));
    return left;
  }

  function buildOverviewRightFoot(ctx, h, cu, state, pin, admin) {
    const right = h('div', 'ct-row');
    if (admin) {
      const relBusy = releaseRunning(cu);
      const activeN = activeCardsCount(cu);
      const mk = (label, actId, primary, disabled = false) => {
        const b = h('button', `btn btn-sm ${primary ? 'btn-primary' : 'btn-quiet'}`, label);
        b.type = 'button';
        b.disabled = disabled;
        b.dataset.act = `update-${actId}`;
        b.dataset.focus = `update:modal:${actId}`;
        b.addEventListener('click', () => runModalAct(ctx, actId, cu, null, b));
        return b;
      };
      if (state === 'blocked') right.append(mk('Retry update', 'retry', true));
      else if (state === 'draining') {
        right.append(mk('Cancel drain', 'cancel', false));
        const nowB = h('button', 'btn btn-quiet btn-sm', 'Update now');
        nowB.type = 'button';
        nowB.dataset.act = 'update-apply-now';
        nowB.dataset.focus = 'update:modal:apply-now';
        const ask = activeN > 0 ? `Click again to restart now (${activeN} active)` : 'Click again to restart now';
        right.append(armTwice(ctx, nowB, 'spend', ask, () => runModalUpdate(ctx, { act: 'apply-now', btn: nowB }, 'api/update/apply', { mode: 'now' }, 'Restarting to apply update.', { closeModal: true }), relBusy, 'Blocked while a release run is active.'));
      } else if (ctx.R.hasUpdate(cu) && !pin && state !== 'applying' && state !== 'off') {
        const nowB = h('button', 'btn btn-quiet btn-sm', 'Update now');
        nowB.type = 'button';
        nowB.dataset.act = 'update-apply-now';
        nowB.dataset.focus = 'update:modal:apply-now';
        const ask = activeN > 0 ? `Click again to restart now (${activeN} active)` : 'Click again to restart now';
        right.append(armTwice(ctx, nowB, 'spend', ask, () => runModalUpdate(ctx, { act: 'apply-now', btn: nowB }, 'api/update/apply', { mode: 'now' }, 'Restarting to apply update.', { closeModal: true }), relBusy, 'Blocked while a release run is active.'));
        right.append(mk('Update when idle', 'apply-idle', true));
      } else if (state !== 'applying') {
        right.append(mk('Check now', 'check', false, false));
      }
    }
    const closeBtn = h('button', 'btn btn-quiet', 'Close');
    closeBtn.type = 'button';
    closeBtn.dataset.closeOverlay = '';
    right.append(closeBtn);
    return right;
  }

  function renderOverviewTab(ctx, body, foot, cu, admin, notesOpen) {
    const app = ctx.app(), h = (...a) => app.h(...a);
    const state = ctx.R.stateOf(cu);
    const pin = ctx.R.pinOf(cu);
    body.append(buildOverviewHero(ctx, app, h, cu, state, pin));
    if (pin) body.append(buildPinBanner(ctx, h, cu, pin, admin));
    if (state === 'blocked') body.append(buildBlockedBox(ctx, h, cu, admin));
    if (state === 'draining' || state === 'applying') body.append(buildStepper(ctx, h, cu));
    const scope = buildScopeTable(ctx, app, h, cu);
    if (scope) body.append(scope);
    const drift = ctx.R.driftOf(cu);
    if (drift.drift && state !== 'blocked') {
      const dBox = h('div', 'upd-warn-box ct-between');
      const dTxt = h('span');
      ctx.fillText(dTxt, drift.summary);
      dBox.append(dTxt);
      if (admin) {
        const sync = h('button', 'btn btn-quiet btn-sm', 'Sync Board');
        sync.type = 'button';
        sync.dataset.act = 'update-sync-board';
        sync.dataset.focus = 'update:modal:sync-board';
        sync.addEventListener('click', () => runModalAct(ctx, 'sync-board', cu, null, sync));
        dBox.append(sync);
      }
      body.append(dBox);
    }
    const lat = ctx.R.latestOf(cu);
    if (lat && lat.notes.trim() && ctx.R.hasUpdate(cu)) {
      const det = h('details', 'upd-notes-details');
      if (notesOpen) det.open = true;
      det.append(h('summary', null, `Release notes — ${lat.version}`), h('pre', 'upd-pre', lat.notes.trim()));
      body.append(det);
    }
    foot.append(buildOverviewLeftFoot(ctx, h, cu, state, admin), buildOverviewRightFoot(ctx, h, cu, state, pin, admin));
  }

  function modalKey(ctx) {
    const cu = ctx.getCu();
    const admin = ctx.R.isAdmin(ctx.getMe());
    const parts = [ctx.tab, admin, ctx.isChecking(), ctx.query, ctx.customSha, ctx.shaErr, ctx.pending, cu];
    if (ctx.R.pinOf(cu)) parts.push(ctx.pinAgo());
    if (ctx.tab === 'versions') {
      parts.push(ctx.loading, ctx.error, ctx.data);
    } else {
      const lat = ctx.R.latestOf(cu);
      parts.push(ctx.R.previousVersionOf(cu, ctx.data),
        ctx.R.hasUpdate(cu) && lat && lat.publishedAt ? ctx.agoOf(lat.publishedAt) : '',
        ctx.R.stateOf(cu) === 'blocked' ? ctx.checkedAgo() : '');
    }
    return JSON.stringify(parts);
  }

  function captureFocus(el) {
    const at = document.activeElement;
    if (!at || !el.contains(at)) return null;
    if (at.id) return { by: 'id', val: at.id };
    if (at.dataset && at.dataset.act) return { by: 'act', val: at.dataset.act, commit: at.dataset.commit || '' };
    if (at.hasAttribute('data-close-overlay')) return { by: 'close', inHead: Boolean(at.closest('.sheet-head')) };
    if (at.getAttribute('role') === 'tab') return { by: 'tab', val: at.textContent };
    if (at.tagName === 'SUMMARY' && at.closest('.upd-notes-details')) return { by: 'notes-summary' };
    return null;
  }

  function restoreFocus(el, held) {
    if (!held) return;
    let target = null;
    const esc = (s) => String(s).replace(/["\\]/g, '\\$&');
    if (held.by === 'id') target = el.querySelector(`#${esc(held.val)}`);
    else if (held.by === 'act') target = el.querySelector(`[data-act="${esc(held.val)}"]${held.commit ? `[data-commit="${esc(held.commit)}"]` : ''}`);
    else if (held.by === 'close') target = el.querySelector(`${held.inHead ? '.sheet-head' : '.sheet-foot'} [data-close-overlay]`);
    else if (held.by === 'tab') target = Array.from(el.querySelectorAll('[role="tab"]')).find((t) => t.textContent === held.val) || null;
    else if (held.by === 'notes-summary') target = el.querySelector('.upd-notes-details > summary');
    if (target && window.DASH_FOCUS && typeof window.DASH_FOCUS.focusQuiet === 'function') window.DASH_FOCUS.focusQuiet(target);
  }

  function ensureVersionsForOverview(ctx) {
    if (ctx.tab !== 'overview' || ctx.data || ctx.loading || ctx.error) return;
    if (!ctx.R.isAdmin(ctx.getMe())) return;
    const state = ctx.R.stateOf(ctx.getCu());
    if (state === 'uptodate' || state === 'pinned') loadVersions(ctx);
  }

  function render(ctx, preserve = false) {
    const app = ctx.app(), h = (...a) => app.h(...a);
    const el = ensureEl(ctx);
    const oldBody = preserve ? el.querySelector('.sheet-body') : null;
    const oldDet = preserve ? el.querySelector('details.upd-notes-details') : null;
    const scrollTop = oldBody ? oldBody.scrollTop : 0;
    const notesOpen = Boolean(oldDet && oldDet.open);
    const held = preserve ? captureFocus(el) : null;
    const cu = ctx.getCu();
    const admin = ctx.R.isAdmin(ctx.getMe());
    const head = h('header', 'sheet-head');
    const title = h('h2', null, ctx.tab === 'versions' ? 'Conveyor Versions — Pin & Rollback' : 'Conveyor Update');
    title.id = 'update-modal-title';
    const closeX = h('button', 'btn btn-quiet btn-sm', 'Close');
    closeX.type = 'button';
    closeX.dataset.closeOverlay = '';
    head.append(title, closeX);

    const tabs = h('div', 'upd-tabs');
    tabs.setAttribute('role', 'tablist');
    [['overview', 'Overview & Status'], ['versions', 'Versions, Pin & Rollback']].forEach(([key, label]) => {
      const tb = h('button', `upd-tab${ctx.tab === key ? ' active' : ''}`, label);
      tb.type = 'button';
      tb.setAttribute('role', 'tab');
      tb.setAttribute('aria-selected', ctx.tab === key ? 'true' : 'false');
      tb.addEventListener('click', () => {
        if (ctx.tab === key) return;
        clearModalFeedback(ctx);
        ctx.tab = key;
        ctx.pending = null;
        render(ctx);
        if (key === 'versions') loadVersions(ctx);
        else ensureVersionsForOverview(ctx);
      });
      tabs.append(tb);
    });

    const body = h('div', 'sheet-body');
    const foot = h('footer', 'sheet-foot');
    if (ctx.tab === 'versions') renderVersionsTab(ctx, body, foot, cu, admin);
    else renderOverviewTab(ctx, body, foot, cu, admin, notesOpen);
    el.replaceChildren(head, tabs, body, foot);
    if (el.isConnected && !el.hidden) window.ACT_FEEDBACK?.sync?.(el);
    syncBusy(ctx);
    if (preserve) {
      body.scrollTop = scrollTop;
      restoreFocus(el, held);
    }
    ctx.lastKey = modalKey(ctx);
  }

  function renderIfOpen(ctx) {
    if (!ctx.el || !ctx.OV || typeof ctx.OV.shows !== 'function' || !ctx.OV.shows(ctx.el)) return;
    syncBusy(ctx);
    ensureVersionsForOverview(ctx);
    if (ctx.el.querySelector('[data-armed], button.is-run')) return;
    const active = document.activeElement;
    if (active && ctx.el.contains(active) && (active.id === 'upd-filter' || active.id === 'upd-custom-sha' || active.id === 'upd-reason')) return;
    if (modalKey(ctx) === ctx.lastKey) return;
    render(ctx, true);
  }

  function open(ctx, tab, from) {
    if (!ctx.OV || typeof ctx.OV.dialog !== 'function') return;
    clearModalFeedback(ctx);
    ctx.tab = tab === 'versions' ? 'versions' : 'overview';
    ctx.pending = null;
    ctx.shaErr = '';
    const el = ensureEl(ctx);
    render(ctx);
    ctx.OV.dialog(el, 'modal', null, from || null);
    window.ACT_FEEDBACK?.sync?.(el);
    syncBusy(ctx);
    if (ctx.tab === 'versions') loadVersions(ctx);
    else ensureVersionsForOverview(ctx);
  }

  function create(deps) {
    const ctx = {
      ...deps,
      el: null,
      tab: 'overview',
      loading: false,
      error: '',
      data: null,
      query: '',
      customSha: '',
      shaErr: '',
      pending: null,
      fbKeys: new Set(),
      lastKey: '',
    };
    return {
      open: (tab, from) => open(ctx, tab, from),
      renderIfOpen: () => renderIfOpen(ctx),
      syncBusy: () => syncBusy(ctx),
      close: (back) => close(ctx, back),
      element: () => ctx.el,
    };
  }

  window.UPDATE_MODAL = Object.freeze({ create });
})();
