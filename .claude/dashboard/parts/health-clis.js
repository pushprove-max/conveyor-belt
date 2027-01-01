// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  const rules = window.HEALTH_CLIS;
  let current, pendingCheck, checkedBadge;
  const acctState = { inv: null, error: null, conflict: null, busyKey: null, loading: false, fetchedFor: null, pendingHost: null };
  // Same visibility predicate as parts/health-perf.js (shown).
  const panelShown = (el) => Boolean(el && el.isConnected && !el.closest('[hidden], [data-collapsed="true"], [data-ct-off]'));
  function clearAcctCache() {
    acctState.fetchedFor = null;
    acctState.loading = false;
  }
  function existingNamesFrom(inv, d, snap = window.DASH_APP.use('health-snap', {})) {
    const out = { claude: [], codex: [] };
    for (const cli of ['claude', 'codex']) {
      const set = new Set();
      for (const e of Array.isArray(inv?.[cli]) ? inv[cli] : []) if (e?.name) set.add(e.name);
      for (const r of Array.isArray(d?.records) ? d.records : []) {
        for (const a of Array.isArray(r?.guard?.accounts) ? r.guard.accounts : []) {
          if ((a?.cli === 'codex' ? 'codex' : 'claude') === cli && a?.account) set.add(snap.normalizeAcctName(cli, a.account));
        }
      }
      if (cli === 'claude') {
        for (const a of Array.isArray(d?.accounts?.list) ? d.accounts.list : []) if (a?.name) set.add(a.name);
      }
      out[cli] = [...set];
    }
    return out;
  }
  const existingNames = (d) => existingNamesFrom(acctState.inv, d, window.DASH_APP.use('health-snap', {}));
  async function postAcctJson(url, body) {
    const res = await window.fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    let data;
    const ct = res.headers?.get?.('content-type') || '';
    if (/json/i.test(ct)) {
      try { data = await res.json(); } catch { data = null; }
    } else {
      const t = await res.text().catch(() => '');
      try { data = t ? JSON.parse(t) : null; } catch { data = t ? { message: t.trim() } : null; }
    }
    return { ok: res.ok, status: res.status, data };
  }
  async function loadAcctInventory(ctx, hostKey, force = false) {
    if (!window.DASH_APP.update?.isAdmin?.()) return;
    if (acctState.loading) return;
    if (!force && acctState.fetchedFor === hostKey) return;
    acctState.loading = true;
    acctState.error = null;
    try {
      const res = await postAcctJson('/api/accounts/list', {});
      acctState.fetchedFor = hostKey;
      if (res.ok && res.data?.ok && res.data.accounts) {
        acctState.inv = res.data.accounts;
        acctState.error = null;
      } else {
        acctState.error = res.data?.message || res.data?.error || `HTTP ${res.status}`;
      }
    } catch {
      acctState.fetchedFor = hostKey;
      acctState.error = 'Could not reach /api/accounts/list';
    } finally {
      acctState.loading = false;
      ctx.redraw?.();
    }
  }
  async function removeAcct(ctx, snap, cli, account, hostKey) {
    const key = `${cli}:${account}`;
    if (acctState.busyKey) return;
    acctState.busyKey = key;
    acctState.conflict = null;
    acctState.error = null;
    ctx.redraw?.();
    try {
      const res = await postAcctJson('/api/accounts/remove', { cli, account });
      if (res.ok && res.data?.ok) {
        acctState.conflict = null;
        await loadAcctInventory(ctx, hostKey, true);
        window.DASH_APP.refresh?.();
      } else if (res.status === 409 || res.data?.error === 'account_in_use' || res.data?.error === 'inspection_failed' || res.data?.error === 'account_busy') {
        acctState.conflict = snap.removeConflictView(res.data, cli, account);
      } else {
        acctState.error = res.data?.message || res.data?.error || `HTTP ${res.status}`;
      }
    } catch {
      acctState.error = `Could not remove ${account} from ${cli}.`;
    } finally {
      acctState.busyKey = null;
      ctx.redraw?.();
    }
  }
  function acctMeter(h, label, pct, guard, rightText) {
    const wrap = h('div', 'acct-meter');
    const head = h('div', 'acct-meter-head');
    head.append(h('span', null, label), h('span', null, rightText));
    const track = h('div', 'acct-meter-track');
    const fill = h('div', `acct-meter-fill ${guard !== null && pct >= guard ? 'bad' : pct >= 85 ? 'warn' : 'ok'}`);
    fill.style.width = `${Math.max(0, Math.min(100, pct))}%`;
    track.append(fill);
    if (guard !== null && Number.isFinite(guard)) {
      const tick = h('span', 'acct-meter-tick');
      tick.style.left = `${Math.max(0, Math.min(100, guard))}%`;
      track.append(tick);
    }
    wrap.append(head, track);
    return wrap;
  }
  function conflictBanner(h, conflict, onDismiss) {
    const box = h('div', 'banner-bad acct-conflict');
    box.setAttribute('role', 'alert');
    const line = h('div', 'acct-conflict-head');
    line.append(h('strong', null, `Cannot remove ${conflict.account} (${conflict.cli}): `), h('span', null, conflict.message));
    const close = h('button', 'btn btn-quiet', 'Dismiss');
    close.type = 'button';
    close.addEventListener('click', onDismiss);
    line.append(close);
    box.append(line);
    if (conflict.affectedProjects.length) {
      const p = h('div', 'acct-conflict-list');
      p.append('Referenced by: ', ...conflict.affectedProjects.flatMap((repo, i) => [i ? ', ' : '', h('code', null, repo)]));
      box.append(p);
    }
    if (conflict.uninspectableProjects.length) {
      const p = h('div', 'acct-conflict-list');
      p.append('Could not inspect: ', ...conflict.uninspectableProjects.flatMap((repo, i) => [i ? ', ' : '', h('code', null, repo)]));
      box.append(p);
    }
    box.append(h('div', 'acct-conflict-note', 'No project rules were changed. Remove the account from those projects in Rules first.'));
    return box;
  }
  function accountsSection(ctx, d, snap, opts = {}) {
    const h = ctx.h;
    const isAdmin = opts.isAdmin === true;
    const hostKey = `${d?.host?.local ? 'local' : 'ssh'}:${d?.host?.name || ''}`;
    if (isAdmin && acctState.fetchedFor !== hostKey && !acctState.loading) {
      if (opts.skipAutoFetch) acctState.pendingHost = hostKey;
      else { acctState.pendingHost = null; loadAcctInventory(ctx, hostKey, false); }
    } else if (!isAdmin || acctState.fetchedFor === hostKey) {
      acctState.pendingHost = null;
    }
    const model = snap.cliAccountsView(d, window.DASH_APP.partData('machine')?.projects, isAdmin ? acctState.inv : null, { isAdmin });
    const sec = h('section', 'health-section cli-accts');
    sec.dataset.key = 'cli-accounts';

    const head = h('div', 'acct-head');
    const titleWrap = h('div', 'acct-title-wrap');
    titleWrap.append(h('h3', 'group-title', 'CLI Accounts & Subscriptions'));
    const hostText = `${model.hostLabel} · ${model.hostKind}${isAdmin ? ' · Admin only' : ''}`;
    head.append(titleWrap, h('div', 'acct-head-acts'));
    head.lastChild.append(
      ctx.chip(hostText, 'quiet'),
      (() => {
        const b = h('button', 'btn btn-quiet', 'Refresh usage');
        b.type = 'button';
        b.dataset.act = 'refresh-usage';
        b.addEventListener('click', () => {
          if (isAdmin) loadAcctInventory(ctx, hostKey, true);
          window.DASH_APP.refresh?.();
        });
        return b;
      })(),
    );
    sec.append(
      head,
      h('p', 'acct-section-sub', 'Credentials stay on the build host. New accounts start in standby until enabled in Rules. Removal is refused while any project references the account.'),
    );

    // KPI strip
    const kpis = h('div', 'acct-kpi-strip');
    for (const k of model.kpis) {
      const tile = h('div', 'acct-kpi-tile');
      tile.append(
        h('span', 'acct-kpi-label', k.label),
        h('span', 'acct-kpi-val', ''),
        h('span', 'acct-kpi-sub', k.sub),
      );
      tile.children[1].append(ctx.chip(k.chip.label, k.chip.tone));
      kpis.append(tile);
    }
    sec.append(kpis);

    if (acctState.error && isAdmin) {
      const err = h('div', 'banner-warn acct-err');
      err.append('Account list notice: ', acctState.error);
      sec.append(err);
    }
    if (acctState.conflict && isAdmin) {
      sec.append(conflictBanner(h, acctState.conflict, () => { acctState.conflict = null; ctx.redraw?.(); }));
    }

    const openModal = (cli, intent, account, from) => {
      if (!isAdmin || !window.CT_CLI_SIGNIN?.open) return;
      window.CT_CLI_SIGNIN.open({
        cli,
        intent,
        account,
        hostName: model.hostLabel,
        existingNames: existingNamesFrom(acctState.inv, d, snap),
        from,
        onSuccess: () => {
          loadAcctInventory(ctx, hostKey, true);
          window.DASH_APP.refresh?.();
        },
      });
    };

    const chipClsFor = (cli) => (cli === 'antigravity' ? 'chip-agy' : `chip-${cli}`);
    for (const grp of model.groups) {
      const box = h('div', 'acct-group');
      box.dataset.cliGroup = grp.cli;
      const gHead = h('div', 'acct-group-head');
      const left = h('span', 'acct-group-label');
      left.append(h('span', `chip ${chipClsFor(grp.cli)}`, grp.label), ' ', h('span', 'acct-section-sub', grp.sub));
      gHead.append(left);
      if (isAdmin) {
        if (grp.multi) {
          const addBtn = h('button', 'btn btn-primary', grp.addLabel);
          addBtn.type = 'button';
          addBtn.dataset.act = `acct-add-${grp.cli}`;
          addBtn.addEventListener('click', () => openModal(grp.cli, 'add', null, addBtn));
          gHead.append(addBtn);
        } else {
          const signBtn = h('button', 'btn', grp.signInLabel);
          signBtn.type = 'button';
          signBtn.dataset.act = `acct-signin-${grp.cli}`;
          signBtn.addEventListener('click', () => openModal(grp.cli, 'reauth', 'default', signBtn));
          gHead.append(signBtn);
        }
      } else if (!grp.multi) {
        gHead.append(ctx.chip(grp.rows[0].chip.label, grp.rows[0].chip.tone));
      }
      box.append(gHead);
      if (!grp.multi) {
        sec.append(box);
        continue;
      }
      for (const row of grp.rows) {
        const elRow = h('div', 'acct-row');
        elRow.dataset.acct = `${grp.cli}:${row.name}`;
        const info = h('div', 'acct-info');
        const nameEl = h('div', 'acct-name', row.label);
        nameEl.append(' ', ctx.chip(row.chip.label, row.chip.tone));
        info.append(nameEl);
        const subParts = [];
        if (isAdmin && row.email) subParts.push(row.email);
        const subEl = h('div', 'acct-sub');
        if (subParts.length) subEl.append(subParts.join(' · '));
        if (row.dir) {
          if (subEl.childNodes.length) subEl.append(' · ');
          subEl.append(h('code', null, row.dir));
        }
        if (subEl.childNodes.length) info.append(subEl);
        if (row.uses.length) info.append(h('div', 'acct-sub', row.uses.join(' · ')));

        const meters = h('div', 'acct-meters');
        if (row.weeklyPct !== null) {
          const wRight = [
            `${row.weeklyPct}%`,
            row.guard !== null ? `guard ${row.guard}%` : null,
            row.resetsAt ? `resets ${ctx.when(row.resetsAt)}` : null,
          ].filter(Boolean).join(' · ');
          meters.append(acctMeter(h, 'Weekly', row.weeklyPct, row.guard, wRight));
        }
        if (row.fiveHourPct !== null) {
          const fRight = [
            `${row.fiveHourPct}%`,
            row.guard5h !== null ? `guard ${row.guard5h}%` : 'guard off',
          ].filter(Boolean).join(' · ');
          meters.append(acctMeter(h, '5-hour', row.fiveHourPct, row.guard5h, fRight));
        }
        elRow.append(info, meters);

        if (isAdmin && !row.unmapped) {
          const acts = h('div', 'acct-actions');
          const reBtn = h('button', 'btn', row.chip.kind === 'login' ? 'Sign in now' : 'Re-sign in');
          reBtn.type = 'button';
          reBtn.dataset.act = `acct-reauth-${grp.cli}-${row.name}`;
          reBtn.addEventListener('click', () => openModal(grp.cli, 'reauth', row.name, reBtn));
          acts.append(reBtn);
          if (row.canRemove) {
            const rmBtn = h('button', 'btn btn-quiet', 'Remove');
            rmBtn.type = 'button';
            rmBtn.dataset.act = `acct-remove-${grp.cli}-${row.name}`;
            rmBtn.disabled = acctState.busyKey === `${grp.cli}:${row.name}`;
            ctx.twice(rmBtn, 'final', `Click again to remove ${row.name}`, () => removeAcct(ctx, snap, grp.cli, row.name, hostKey));
            acts.append(rmBtn);
          }
          elRow.append(acts);
        }
        box.append(elRow);
      }
      sec.append(box);
    }
    return sec;
  }
  // GET can publish its own reading without admin output before or after the response arrives.
  function readingKey(data) {
    return JSON.stringify(data, (key, value) => {
      if (['outputTail', 'compact', 'compactError'].includes(key)) return undefined;
      if (!value || typeof value !== 'object' || Array.isArray(value)) return value;
      return Object.fromEntries(Object.keys(value).sort().map((k) => [k, value[k]]));
    });
  }
  async function update(ctx, request, target) {
    const res = await ctx.post('api/clis/update', target);
    if (!res.ok) {
      const reason = res.headers.get('content-type')?.includes('application/json')
        ? (await res.json()).error : (await res.text()).trim();
      if (res.status !== 409) throw new Error(reason || `HTTP ${res.status}`);
      request.actionError = [`Could not update ${target.cli} on ${target.machine}`, reason || 'HTTP 409'];
      return;
    }
    const data = await res.json();
    if (res.status !== 202 || data?.status !== 'started' || data.machine !== target.machine
      || data.cli !== target.cli || data.worker?.cli !== target.cli || data.worker.state !== 'starting') {
      throw new Error('Invalid CLI update response');
    }
    request.data = { ...request.shown, [target.machine]: { ...request.shown[target.machine], worker: data.worker } };
    request.key = request.cacheKey;
  }
  async function fetchStatus(ctx, check) {
    const res = await (check ? ctx.post('api/clis/check', {}) : window.fetch('api/clis'));
    if (!res.ok) throw new Error((await res.text()).trim() || `HTTP ${res.status}`);
    const data = await res.json();
    if (!rules.valid(data)) throw new Error('Invalid CLI status');
    return data;
  }
  async function read(ctx, action = 'read', target, btn = null) {
    if (!current || current.pending) return;
    // A click replaces a background poll. Its late reply belongs to the old view state.
    const request = { ...current, pending: action !== 'poll', action, readError: null };
    if (request.pending) request.actionError = null;
    current = request;
    window.clearTimeout(request.timer);
    const check = action === 'check';
    if (check) pendingCheck = request;
    const steps = window.DASH_APP.use('health-steps', {});
    const fbKey = target ? `health:cli-update:${target.machine}:${target.cli}` : check ? 'health:cli-check' : '';
    const fb = target
      ? steps.startFb(ctx, { key: fbKey, btn, sub: 'clis', action: 'cli-update', showToast: true, onRetry: () => read(ctx, 'update', target, null) })
      : check ? steps.startFb(ctx, { key: fbKey, btn, sub: 'clis', action: 'cli-check', onRetry: () => read(ctx, 'check', undefined, null) }) : null;
    let refresh = ['check', 'poll'].includes(action);
    let badgeChanged = false;
    try {
      if (target) {
        await update(ctx, request, target);
        if (!request.actionError) {
          fb?.ok({ doneText: 'Started', detail: `Updating ${target.cli} on ${target.machine}.`, showToast: true });
          return;
        }
        // A 409 busy refusal refreshes the row into a two-click "Update anyway" confirmation, not a direct retry.
        window.ACT_FEEDBACK?.clear?.(fbKey);
        if (current !== request) return;
        refresh = true;
      }
      const beforeRead = request.compact;
      const data = await fetchStatus(ctx, check);
      request.data = data;
      // A save replaces the settings while a worker poll or Check now is in flight.
      if (request.compact === beforeRead) {
        request.compact = data.compact;
        request.compactError = data.compactError;
      }
      if (refresh && (current === request || pendingCheck === request)) {
        request.key = request.cacheKey;
        // A failed Local probe prevents publication. Keep the count across visits until the feed changes.
        checkedBadge = { key: request.key, count: rules.count(data) };
        pendingCheck = null;
        badgeChanged = true;
      }
      request.liveKey = readingKey(data);
      if (check) fb?.ok({ doneText: 'Checked' });
    } catch (e) {
      fb?.fail({ reason: e.message });
      if (target && !refresh) request.actionError = [`Could not update ${target.cli} on ${target.machine}`, e.message];
      else if (check) request.actionError = ['Could not check AI CLIs', e.message];
      else request.readError = ['Could not read api/clis', e.message];
    } finally {
      request.timer = null;
      request.pending = false;
      if (pendingCheck === request) pendingCheck = null;
      if (current === request) ctx.redraw();
      if (badgeChanged) window.DASH_APP.redrawSub();
    }
  }
  function poll(ctx, request) {
    if (request.pending || request.timer) return;
    request.timer = window.setTimeout(() => {
      if (current === request) read(ctx, 'poll');
    }, 3000);
  }
  function cell(ctx, item, machine) {
    const h = ctx.h, td = h('td');
    const line = h('div', 'ct-between');
    line.append(h('strong', null, machine));
    td.append(line);
    const note = (s) => ctx.text.fill(h('div', 'detail'), s, null, new Set(), 'text-sentence');
    if (item.error) { td.append(note(item.error)); return td; }
    line.append(ctx.chip(...item.status));
    if (item.versions) td.append(h('strong', 'ct-mono', item.versions));
    if (item.path) {
      const path = h('code', 'cli-path'), [start, end] = rules.pathParts(item.path);
      path.title = item.path;
      path.append(h('span', null, start), h('span', null, end));
      td.append(path);
    }
    if (item.stage) td.append(ctx.chip(item.stage, 'info'));
    for (const busy of item.busy) td.append(ctx.chip(`Busy: ${busy}`, 'warn'));
    for (const s of item.notes) td.append(note(s));
    if (item.copy) td.append(ctx.rawButton(item.manualCommand, 'Copy command', 'cli-copy'));
    if (item.update) {
      const force = item.update.force;
      const b = h('button', 'btn cli-update', force ? 'Update anyway' : 'Update');
      b.type = 'button';
      b.dataset.focus = `health:cli-update:${item.update.machine}:${item.update.cli}`;
      b.disabled = current.pending;
      const send = () => { read(ctx, 'update', item.update, b); ctx.redraw(); };
      if (force) {
        b.dataset.arm = JSON.stringify([item.update, item.busy]);
        ctx.twice(b, 'spend', 'Click again to update anyway', send);
      } else b.addEventListener('click', send);
      td.append(b);
    }
    return td;
  }
  function count(cache) {
    if (checkedBadge && checkedBadge.key !== readingKey(cache)) checkedBadge = null;
    return checkedBadge ? checkedBadge.count : rules.count(cache);
  }
  function header(ctx, button) {
    const head = ctx.h('div', 'ct-row-wrap cli-actions');
    if (window.DASH_APP.update?.isAdmin()) {
      const checkBtn = button(ctx, 'Check now', () => { read(ctx, 'check', undefined, checkBtn); ctx.redraw(); }, current.pending);
      checkBtn.dataset.focus = 'health:cli-check';
      head.append(checkBtn);
    }
    return head;
  }
  function open(ctx, key) {
    // Rejoin the check on return so a cached GET cannot race its newer versions.
    if (pendingCheck && pendingCheck.cacheKey === key) current = pendingCheck;
    else {
      current = { key, edits: new Map() };
      read(ctx);
    }
  }
  function compactCell(ctx, cli, setting, admin) {
    const h = ctx.h, td = h('td', 'cli-compact'), label = h('label', null, 'Compact at');
    const edits = current.edits;
    const edit = edits.get(cli) || {};
    const field = rules.compactField(setting, admin ? edit.draft : undefined);
    td.append(label);
    const tokens = h('span', 'ct-dim', 'tokens'), note = h('span', 'ct-dim note', field.note);
    if (!admin) {
      td.append(h('span', 'num', field.text || "CLI's own limit"));
      if (field.text) td.append(tokens);
      td.append(note);
      return td;
    }
    const input = h('input', 'input'), save = h('button', 'btn btn-primary', 'Save');
    const reset = h('button', 'btn btn-quiet', 'Use default');
    const msg = h('span', 'ct-dim msg');
    msg.setAttribute('role', 'status');
    input.id = label.htmlFor = 'cmp-' + cli;
    input.inputMode = 'numeric';
    input.placeholder = "CLI's own";
    input.value = field.text;
    input.disabled = reset.disabled = !!edit.pending;
    input.setAttribute('aria-invalid', String(field.invalid));
    save.hidden = !field.changed;
    save.disabled = field.invalid || !!edit.pending;
    reset.hidden = !field.reset;
    const error = field.invalid ? 'Type 100,000 to 1,000,000, or leave it empty' : edit.error;
    if (error) msg.classList.add('bad');
    ctx.text.fill(msg, error || (edit.saved ? 'Saved. New sessions use it.' : ''), null, new Set(), 'text-sentence');
    async function submit(value) {
      if (edits.get(cli)?.pending) return;
      input.blur();
      edits.set(cli, { pending: true, draft: edit.draft });
      ctx.redraw();
      try {
        const res = await ctx.post('api/clis/compact', { cli, value });
        if (!res.ok) throw new Error((await res.text()).trim() || `HTTP ${res.status}`);
        if ((await res.json()).ok !== true) throw new Error('Invalid compact response');
        if (current?.edits !== edits) return;
        const saved = value === 'default' ? setting.default : String(value);
        current.compact = { ...current.compact, [cli]: { ...setting, value: saved } };
        edits.set(cli, { saved: true });
      } catch (e) {
        edits.set(cli, { draft: edit.draft, error: e.message });
      }
      if (current?.edits === edits) ctx.redraw();
    }
    input.addEventListener('input', (e) => {
      const draft = e.currentTarget.value;
      e.currentTarget.setAttribute('aria-invalid', String(rules.compactField(setting, draft).invalid));
      edits.set(cli, { draft });
      ctx.redraw();
    });
    input.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') {
        e.preventDefault();
        e.currentTarget.closest('td').querySelector('.btn-primary:not([hidden])')?.click();
      }
    });
    save.addEventListener('click', () => submit(field.value));
    reset.addEventListener('click', () => submit('default'));
    td.append(input, tokens, save, reset, note, msg);
    return td;
  }
  function view(ctx, cache, button) {
    const key = readingKey(cache), h = ctx.h, box = h('div', 'health-clis');
    if (!current) open(ctx, key);
    current.cacheKey = key;
    if (current.key !== key) current.key = null;
    const live = current.data && (current.key === key || current.liveKey === key);
    const data = live ? current.data : cache;
    current.shown = data;
    if (current.pending && current.action === 'read') box.append(h('div', 'ct-dim', 'Reading AI CLIs…'));
    if (current.actionError) box.append(ctx.state('error', ...current.actionError));
    if (current.readError) box.append(ctx.state('error', ...current.readError));
    const actions = header(ctx, button);
    if (!rules.valid(data)) {
      box.append(actions);
      if (data) box.append(ctx.state('error', 'Invalid CLI cache', 'Health returned an invalid CLI reading.'));
      else if (!current.pending && !current.readError) box.append(h('div', null, 'No cached CLI reading.'));
      return box;
    }
    // Regular checks refresh busy processes and cooldowns but omit admin output.
    const history = current.data?.history;
    const reading = !live && history && readingKey(history) === readingKey(data.history) ? { ...data, history } : data;
    const model = rules.table(reading, window.DASH_APP.update?.me());
    if (model.polling) poll(ctx, current);
    const stats = h('div', 'figures cli-stats');
    const probe = ctx.chip(live ? 'Live' : 'Cached', live ? 'ok' : 'quiet');
    if (data.checkedAt) probe.append(' · ', ctx.since(data.checkedAt, ' ago'));
    const drift = !reading.twoMachine ? ctx.chip('One machine', 'quiet') : reading.drift.error
      ? ctx.chip('Unknown', 'warn') : ctx.chip(`${model.drift} drifted`, model.drift ? 'warn' : 'ok');
    for (const [label, value, sub] of [
      ['CLIs tracked', String(model.tracked), model.rows.map((r) => r.cli).join(' · ')],
      ['Host / local drift', drift, reading.drift.error || model.rows.filter((r) => r.drift).map((r) => r.cli).join(' · ')
        || (reading.twoMachine ? 'Version comparison' : 'No local comparison')],
      ['Active workers', model.busy == null ? 'Unknown' : `${model.busy} busy`, 'Busy CLIs need two clicks to update'],
      ['AI CLIs probe', probe, 'One update worker per machine at a time'],
    ]) {
      const tile = h('div', 'figure');
      tile.append(h('span', 'figure-label', label), typeof value === 'string' ? h('strong', 'num', value) : value,
        ctx.text.fill(h('span', 'tile-sub'), sub, null, new Set(), 'text-sentence'));
      stats.append(tile);
    }
    box.append(stats, actions);
    if (current.compactError) box.append(ctx.state('error', 'Could not read compact limits', current.compactError));
    const table = h('table', 'metrics-table cli-versions'), tr = table.createTHead().insertRow();
    tr.append(h('th', null, 'CLI'), ...model.columns.map((name) => h('th', null, name)));
    const body = table.createTBody();
    for (const row of model.rows) {
      const line = body.insertRow(), name = h('th'), title = h('div', 'ct-between');
      const names = window.BELT_RULES.cliNames;
      title.append(h('span', `chip cli-${row.cli}`, Object.hasOwn(names, row.cli) ? names[row.cli] : row.cli));
      if (row.drift) { line.className = 'cli-drift'; title.append(ctx.chip('Drift across hosts', 'warn')); }
      else if (row.comparable) title.append(ctx.chip('In sync', 'ok'));
      name.append(title);
      line.append(name, ...row.cells.map((item, i) => cell(ctx, item, model.columns[i])));
      const setting = current.compact?.[row.cli];
      if (setting) line.append(compactCell(ctx, row.cli, setting, model.admin));
    }
    const log = h('details', 'cli-history');
    log.dataset.key = 'cli-history';
    log.append(h('summary', null, `Update history (${model.history.length})`));
    actions.append(log);
    box.append(table);
    if (!model.history.length) log.append(h('div', 'ct-dim', 'No updates recorded.'));
    for (const item of model.history) {
      const entry = h('div', 'cli-entry', item.title);
      entry.append(h('div', 'ct-dim', `${ctx.when(item.ts)} · ${item.verdict}`));
      if (item.output) {
        const details = h('details');
        details.append(h('summary', null, 'Show output'), h('pre', null, item.output));
        entry.append(details);
      }
      log.append(entry);
    }
    return box;
  }
  function leave() {
    window.clearTimeout(current?.timer);
    current = null;
  }
  function wakeAccts(el, ctx) {
    if (!acctState.pendingHost) return;
    if (!window.DASH_APP.update?.isAdmin?.()) { acctState.pendingHost = null; return; }
    if (!panelShown(el) || !el.querySelector('.cli-accts')) return;
    const hostKey = acctState.pendingHost;
    acctState.pendingHost = null;
    if (acctState.fetchedFor !== hostKey && !acctState.loading) loadAcctInventory(ctx, hostKey, false);
  }
  window.DASH_APP.part('health-clis', () => ({ view, count, leave, accountsSection, clearAcctCache, existingNames, panelShown, wakeAccts }));
})();
