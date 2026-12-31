// SPDX-License-Identifier: Apache-2.0
// Rules > Models & AI > Accounts (Option A): reorderable Claude & Codex account order lists with On/Off toggles,
// Claude review preference dropdown, Claude & Codex weekly/5h guard segmented controls, and atomic CAS Save / Cancel.
(() => {
  'use strict';

  const R = () => window.RULES_ACCOUNTS_RULES;
  let S, ctl, list, button, row, seg, choice, draw, say, postTo;

  const invState = { byHost: new Map(), fetched: new Set(), loading: new Set(), errors: new Map() };
  const policyState = new Map();

  function hostKeyOf() {
    return (S.d && typeof S.d.host === 'string' && S.d.host) ? S.d.host : 'local';
  }

  function isAdmin() {
    return Boolean(window.DASH_APP.update?.isAdmin?.());
  }

  function getInv(hostKey) {
    return invState.byHost.get(hostKey) || { claude: [], codex: [] };
  }

  async function ensureInventory(hostKey, force = false) {
    if (!isAdmin() || !hostKey) return;
    if (invState.loading.has(hostKey)) return;
    if (!force && (invState.byHost.has(hostKey) || invState.fetched.has(hostKey))) return;
    invState.loading.add(hostKey);
    invState.fetched.add(hostKey);
    invState.errors.delete(hostKey);
    try {
      const res = await window.fetch('/api/accounts/list', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({}),
      });
      const ct = res.headers?.get?.('content-type') || '';
      let data = null;
      if (/json/i.test(ct)) {
        try { data = await res.json(); } catch { data = null; }
      } else {
        const t = await res.text().catch(() => '');
        try { data = t ? JSON.parse(t) : null; } catch { data = null; }
      }
      if (res.ok && data?.ok && data.accounts) {
        const cl = Array.isArray(data.accounts.claude) ? data.accounts.claude.map((a) => a?.name).filter((n) => typeof n === 'string' && n) : [];
        const cx = Array.isArray(data.accounts.codex) ? data.accounts.codex.map((a) => a?.name).filter((n) => typeof n === 'string' && n) : [];
        invState.byHost.set(hostKey, { claude: cl, codex: cx });
        invState.errors.delete(hostKey);
      } else {
        invState.errors.set(hostKey, data?.message || data?.error || `HTTP ${res.status}`);
      }
    } catch {
      invState.errors.set(hostKey, 'Could not reach /api/accounts/list');
    } finally {
      invState.loading.delete(hostKey);
      if (S && S.d && !S.probe) draw();
    }
  }

  function stateOf(repo, c) {
    const hostKey = hostKeyOf();
    const inv = getInv(hostKey);
    const extraClaude = list(S.d.accounts).filter((x) => typeof x === 'string' && x);
    const rulesApi = R();
    const freshBase = rulesApi.snapshotPolicy(c, inv, extraClaude);
    const cur = policyState.get(repo);
    if (!cur) {
      const st = { baseline: freshBase, draft: rulesApi.clonePolicy(freshBase), hostKey, extraClaude, error: null, stale: null, saved: null, saving: false };
      policyState.set(repo, st);
      return st;
    }
    cur.hostKey = hostKey;
    cur.extraClaude = extraClaude;
    const dirty = rulesApi.isPolicyDirty(cur.baseline, cur.draft);
    if (!dirty && !cur.saving && !cur.stale) {
      if (rulesApi.isPolicyDirty(cur.baseline, freshBase)) cur.saved = null;
      cur.baseline = freshBase;
      cur.draft = rulesApi.clonePolicy(freshBase);
    } else {
      cur.draft = rulesApi.mergeInventoryIntoDraft(cur.draft, inv, extraClaude);
      cur.baseline = rulesApi.mergeInventoryIntoDraft(cur.baseline, inv, extraClaude);
    }
    return cur;
  }

  function usagePctMap(cli) {
    const out = {};
    const snap = window.DASH_APP.use('health-snap', {});
    const accts = list(S.d.guard?.accounts);
    for (const a of accts) {
      if (!a || typeof a !== 'object') continue;
      const aCli = a.cli === 'codex' ? 'codex' : 'claude';
      if (aCli !== cli) continue;
      const k = snap.normalizeAcctName(cli, a.account);
      if (typeof a.pct === 'number' && Number.isFinite(a.pct)) out[k] = Math.round(a.pct);
    }
    return out;
  }

  function emailMapOf() {
    const out = {};
    if (!isAdmin()) return out;
    const accts = list(S.d.guard?.accounts);
    for (const a of accts) {
      if (a && typeof a === 'object' && (a.cli === 'codex' ? 'codex' : 'claude') === 'claude' && typeof a.account === 'string' && a.account && typeof a.email === 'string' && a.email) {
        out[a.account] = a.email;
      }
    }
    return out;
  }

  function syncDraft(repo, mutate) {
    const st = policyState.get(repo);
    if (!st || st.saving) return;
    st.draft = mutate(st.draft);
    st.error = null;
    st.saved = null;
    draw();
  }

  async function savePolicy(repo) {
    const st = policyState.get(repo);
    if (!st || st.saving || !isAdmin()) return;
    const rulesApi = R();
    const check = rulesApi.validatePolicyDraft(st.draft);
    if (!check.ok) {
      st.error = check.errors.join(' ');
      st.saved = null;
      draw();
      return;
    }
    const payload = rulesApi.buildPolicyPayload(st.baseline, st.draft);
    if (!payload) return;

    st.saving = true;
    st.error = null;
    st.stale = null;
    st.saved = null;
    draw();
    let answeredRec = null;
    try {
      const res = await postTo('account-policy', [JSON.stringify(payload)], repo);
      const sameRepo = Boolean(S.d && repo === S.d.repo);
      const inv = getInv(sameRepo ? hostKeyOf() : st.hostKey);
      const extraClaude = sameRepo ? list(S.d.accounts).filter((x) => typeof x === 'string' && x) : (st.extraClaude || []);
      if (res.ok) {
        if (res.rec || sameRepo) {
          const nextBase = rulesApi.snapshotPolicy(res.rec || ctl(), inv, extraClaude);
          st.baseline = nextBase;
          st.draft = rulesApi.clonePolicy(nextBase);
        } else {
          policyState.delete(repo);
        }
        st.saved = 'Saved account policy atomically.';
        st.error = null;
        st.stale = null;
        if (res.rec) answeredRec = [res.rec, res.at];
        if (sameRepo) say?.('Saved account policy.');
        window.DASH_APP.refresh?.();
      } else if (res.moved) {
        let latest = null;
        try { latest = await postTo('record', [], repo); } catch { latest = null; }
        if (latest && latest.rec) {
          const newBase = rulesApi.snapshotPolicy(latest.rec, inv, extraClaude);
          const rebased = rulesApi.rebasePolicy(st.baseline, st.draft, newBase, inv, extraClaude);
          st.baseline = rebased.baseline;
          st.draft = rebased.draft;
          if (!rulesApi.isPolicyDirty(st.baseline, st.draft)) {
            st.stale = null;
            st.saved = 'Another save already matches your draft. The latest saved policy was loaded.';
          } else {
            const note = rebased.adopted.length
              ? ` Untouched fields were updated to the latest saved values (${rebased.adopted.join(', ')}).`
              : '';
            st.stale = `Another save changed the account policy since you loaded this view. Your edited fields were kept.${note} Click Reload saved to discard your draft or review before saving again.`;
          }
          answeredRec = [latest.rec, latest.at];
        } else {
          st.stale = 'Another save changed the account policy since you loaded this view. Your draft was kept; the latest saved baseline could not be read yet. Click Reload saved to discard your draft and refresh before saving again.';
        }
        st.error = null;
        window.DASH_APP.refresh?.();
      } else {
        st.error = S.ctx.refusal ? S.ctx.refusal(res.said) : (res.said || 'Could not save account policy.');
      }
    } catch {
      st.error = 'The host did not answer while saving account policy.';
    } finally {
      st.saving = false;
      if (answeredRec) window.DASH_APP.control.answered(null, repo, answeredRec[0], answeredRec[1]);
      if (S.d && repo === S.d.repo) draw();
    }
  }

  function cancelPolicy(repo, c) {
    const st = policyState.get(repo);
    if (!st || st.saving) return;
    const rulesApi = R();
    const inv = getInv(hostKeyOf());
    const extraClaude = list(S.d.accounts).filter((x) => typeof x === 'string' && x);
    const freshBase = rulesApi.snapshotPolicy(c, inv, extraClaude);
    st.baseline = freshBase;
    st.draft = rulesApi.clonePolicy(freshBase);
    st.error = null;
    st.stale = null;
    st.saved = null;
    draw();
  }

  function renderOrderList(repo, cli, st, disabled) {
    const h = S.ctx.h;
    const rulesApi = R();
    const pool = st.draft.accountOrder[cli];
    const excluded = st.draft.excluded[cli];
    const pcts = usagePctMap(cli);
    const box = h('div', 'rules-order-list');
    box.dataset.cli = cli;

    const addItem = (key, included, rankIdx, arrLen) => {
      const name = rulesApi.acctLabel(key);
      const disp = rulesApi.acctDisplay(key);
      const item = h('div', `rules-order-item${included ? '' : ' is-excluded'}`);
      item.dataset.account = disp;
      const left = h('span', 'rules-order-left');
      const rank = h('span', 'rules-order-rank', included ? String(rankIdx + 1) : '—');
      const title = h('span', 'rules-order-name', name);
      left.append(rank, title);
      if (Object.prototype.hasOwnProperty.call(pcts, disp)) {
        left.append(h('span', 'board-from', ` · ${pcts[disp]}% wk`));
      }

      const right = h('span', 'rules-order-acts');
      const up = button('↑', 'btn-quiet', `${cli}-acct-up-${disp}`, `Move ${name} up in ${cli} order`, () => syncDraft(repo, (d) => rulesApi.movePoolItem(d, cli, key, -1)));
      const dn = button('↓', 'btn-quiet', `${cli}-acct-down-${disp}`, `Move ${name} down in ${cli} order`, () => syncDraft(repo, (d) => rulesApi.movePoolItem(d, cli, key, 1)));
      up.disabled = disabled || rankIdx === 0;
      dn.disabled = disabled || rankIdx === arrLen - 1;
      const tog = button(included ? 'On' : 'Off', included ? 'btn-quiet on' : 'btn-quiet', `${cli}-acct-toggle-${disp}`, `${included ? 'Turn off' : 'Turn on'} ${name} for ${cli}`, () => syncDraft(repo, (d) => rulesApi.togglePoolItem(d, cli, key)));
      tog.setAttribute('aria-pressed', String(included));
      tog.disabled = disabled;
      right.append(up, dn, tog);
      item.append(left, right);
      box.append(item);
    };

    pool.forEach((k, i) => addItem(k, true, i, pool.length));
    excluded.forEach((k, i) => addItem(k, false, i, excluded.length));
    return box;
  }

  function renderGuardSeg(repo, kind, label, st, disabled) {
    const rulesApi = R();
    const choices = rulesApi.guardChoices(kind, st.draft[kind]);
    return seg(label, ...choices.map((o) => {
      const slug = o.value === null ? 'off' : String(o.value);
      const b = choice(o.label, `policy-${kind}-${slug}`, `${label}: ${o.label}`, o.active, () => {
        if (!o.active) syncDraft(repo, (d) => Object.assign(rulesApi.clonePolicy(d), { [kind]: o.value }));
      });
      b.disabled = disabled;
      return b;
    }));
  }

  function policyBar(c) {
    const h = S.ctx.h;
    const repo = S.d.repo;
    const rulesApi = R();
    const st = stateOf(repo, c);
    const admin = isAdmin();
    const dirty = rulesApi.isPolicyDirty(st.baseline, st.draft);
    const valid = rulesApi.validatePolicyDraft(st.draft);
    const wrap = h('div', 'rules-policy-head');
    const bar = h('div', 'rules-policy-bar');
    const copy = h('span', 'board-from', 'One authoritative shared order per CLI, saved atomically to control.json. Empty pools are refused.');
    const acts = h('span', 'rules-policy-acts');
    const cancel = button('Cancel', 'btn-quiet', 'account-policy-cancel', 'Discard unsaved account policy changes and restore saved snapshot', () => cancelPolicy(repo, c));
    const save = button(st.saving ? 'Saving…' : 'Save rules', 'btn-primary', 'account-policy-save', 'Save account order, review preference, and usage guards atomically', () => savePolicy(repo));
    cancel.disabled = !admin || !dirty || st.saving;
    save.disabled = !admin || !dirty || st.saving || !valid.ok;
    acts.append(cancel, save);
    bar.append(copy, acts);
    wrap.append(bar);

    if (!admin) {
      wrap.append(h('p', 'board-from', 'Only an admin can change account order, review preference, or usage guards.'));
    }
    const invErr = invState.errors.get(hostKeyOf());
    if (invErr) {
      const b = h('div', 'banner-warn', `Could not load full host account inventory: ${invErr}. Showing accounts from the project snapshot.`);
      b.setAttribute('role', 'status');
      wrap.append(b);
    }
    if (!valid.ok) {
      const b = h('div', 'banner-bad rules-policy-error', valid.errors.join(' '));
      b.setAttribute('role', 'alert');
      wrap.append(b);
    }
    if (st.error) {
      const b = h('div', 'banner-bad rules-policy-error', st.error);
      b.setAttribute('role', 'alert');
      wrap.append(b);
    }
    if (st.stale) {
      const b = h('div', 'banner-warn rules-policy-stale');
      b.setAttribute('role', 'alert');
      b.append(h('span', null, `${st.stale} `), button('Reload saved', 'btn-quiet', 'account-policy-reload', 'Discard draft and load the latest saved policy', () => {
        if (!S.d || S.d.repo !== repo) return;
        st.stale = null;
        window.DASH_APP.refresh?.();
        cancelPolicy(repo, ctl());
      }));
      wrap.append(b);
    }
    if (st.saved) {
      const b = h('div', 'banner-ok rules-policy-saved', st.saved);
      b.setAttribute('role', 'status');
      wrap.append(b);
    }
    return wrap;
  }

  function rulesAccountsSection(el, c) {
    const h = S.ctx.h;
    const repo = S.d.repo;
    const rulesApi = R();
    if (!S.probe) ensureInventory(hostKeyOf());
    const st = stateOf(repo, c);
    const disabled = !isAdmin() || st.saving;

    const clRow = row(
      'account',
      'Claude account order',
      `Ladder: ${rulesApi.ladderText(st.draft.accountOrder.claude)}`,
      renderOrderList(repo, 'claude', st, disabled),
    );
    el.append(clRow);

    const revSel = h('select', 'field board-select');
    revSel.dataset.act = 'review-account';
    revSel.setAttribute('aria-label', 'Claude review preferred first account');
    revSel.disabled = disabled || st.draft.accountOrder.claude.length === 0;
    const revOpts = rulesApi.reviewOptions(st.draft.accountOrder.claude, emailMapOf());
    const curRev = st.draft.reviewAccount || '';
    for (const o of revOpts) {
      const opt = h('option', null, o.label);
      opt.value = o.value;
      opt.selected = o.value === curRev;
      revSel.append(opt);
    }
    revSel.addEventListener('change', () => {
      syncDraft(repo, (d) => Object.assign(rulesApi.clonePolicy(d), {
        reviewAccount: revSel.value || null,
        reviewResetNote: null,
      }));
    });
    const revRow = row(
      'review-account',
      'Claude review preferred first account',
      'Optional first rung for Claude reviews (Follow order, Default, or an included named account).',
      revSel,
      st.draft.reviewResetNote ? h('p', 'rules-dep-note', st.draft.reviewResetNote) : null,
    );
    el.append(revRow);

    el.append(row(
      'codex-account',
      'Codex account order',
      `Ladder: ${rulesApi.ladderText(st.draft.accountOrder.codex)}`,
      renderOrderList(repo, 'codex', st, disabled),
    ));

    const cxWrap = h('div', 'rules-guard-stack');
    const cxW = h('div', 'rules-guard-item');
    cxW.append(h('span', 'board-label', 'Weekly'), renderGuardSeg(repo, 'codexGuard', 'Codex weekly guard', st, disabled));
    const cxF = h('div', 'rules-guard-item');
    cxF.append(h('span', 'board-label', '5-hour'), renderGuardSeg(repo, 'codexGuard5h', 'Codex 5-hour guard', st, disabled));
    cxWrap.append(cxW, cxF);
    el.append(row(
      'codex-guard',
      'Codex weekly & 5-hour guards',
      'Both default to Off until set; evaluated independently per home on the build host.',
      cxWrap,
    ));

    const clWrap = h('div', 'rules-guard-stack');
    const clW = h('div', 'rules-guard-item');
    clW.append(h('span', 'board-label', 'Weekly'), renderGuardSeg(repo, 'guard', 'Claude weekly guard', st, disabled));
    const clF = h('div', 'rules-guard-item');
    clF.append(h('span', 'board-label', '5-hour'), renderGuardSeg(repo, 'guard5h', 'Claude 5-hour guard', st, disabled));
    clWrap.append(clW, clF);
    el.append(row(
      'claude-guard-pool',
      'Claude weekly & 5-hour guards',
      'Saved atomically with account order and review preference.',
      clWrap,
    ));
  }

  function resetAccountPolicyCache() {
    invState.byHost.clear();
    invState.fetched.clear();
    invState.loading.clear();
    invState.errors.clear();
    policyState.clear();
  }

  window.DASH_APP.part('rules-accounts', (shared) => {
    ({ S, ctl, list, button, row, seg, choice, draw, say, post: postTo } = shared);
    return { rulesAccountsSection, policyBar, resetAccountPolicyCache };
  });
})();
