// SPDX-License-Identifier: Apache-2.0
// Pure, DOM-free rules for Option A project account policy (Rules > Models & AI > Accounts) and persisted
// multi-attempt rollover timelines (Card Inspector > Steps & Timeline).
(() => {
  'use strict';

  const GUARD_PRESETS = {
    guard: [90, 95, 98],
    guard5h: [75, 80, 90],
    codexGuard: [80, 90, 95, 98],
    codexGuard5h: [75, 80, 90],
  };

  const GUARD_LABELS = {
    guard: 'Claude weekly guard',
    guard5h: 'Claude 5-hour guard',
    codexGuard: 'Codex weekly guard',
    codexGuard5h: 'Codex 5-hour guard',
  };

  const CLI_META = {
    claude: { label: 'Claude', chipCls: 'chip-claude' },
    codex: { label: 'Codex', chipCls: 'chip-codex' },
    antigravity: { label: 'Antigravity', chipCls: 'chip-agy' },
    opencode: { label: 'OpenCode', chipCls: 'chip-opencode' },
    gemini: { label: 'Gemini', chipCls: 'chip-agy' },
  };

  const acctKey = (v) => (v === null || v === undefined || v === '' ? null : String(v));
  const acctLabel = (v) => (acctKey(v) === null ? 'Default' : String(v));
  const acctDisplay = (v) => (acctKey(v) === null ? 'default' : String(v));
  const sameJson = (a, b) => JSON.stringify(a === undefined ? null : a) === JSON.stringify(b === undefined ? null : b);
  const validGuardVal = (v) => v === null || (Number.isInteger(v) && v >= 1 && v <= 100);
  const normGuard = (v) => (Number.isInteger(v) && v >= 1 && v <= 100 ? v : null);

  function uniqueNames(list) {
    const out = [];
    const seen = new Set();
    for (const raw of Array.isArray(list) ? list : []) {
      if (typeof raw !== 'string') continue;
      const name = raw.trim();
      if (!name || name === 'default' || seen.has(name.toLowerCase())) continue;
      seen.add(name.toLowerCase());
      out.push(name);
    }
    return out;
  }

  // Build authoritative pool order and standby (Off / excluded) entries for a CLI.
  // Newly added accounts in host.json / invNames are always placed in excluded (Off) until enabled and saved.
  function buildPoolState(cli, control, invNames = [], extraNames = []) {
    const c = control && typeof control === 'object' ? control : {};
    const orderObj = c.accountOrder && typeof c.accountOrder === 'object' ? c.accountOrder : null;
    const rawPool = orderObj && Array.isArray(orderObj[cli]) ? orderObj[cli] : null;

    let included;
    if (rawPool && rawPool.length > 0) {
      const seen = new Set();
      included = [];
      for (const item of rawPool) {
        const k = acctKey(item);
        const dedup = k === null ? '__default__' : k.toLowerCase();
        if (seen.has(dedup)) continue;
        seen.add(dedup);
        included.push(k);
      }
    } else if (cli === 'claude') {
      const lead = typeof c.account === 'string' && c.account.trim() ? c.account.trim() : null;
      included = [lead];
      if (typeof c.reviewAccount === 'string' && c.reviewAccount.trim()) {
        const ra = c.reviewAccount.trim();
        const revKey = ra === 'default' ? null : ra;
        const leadDedup = lead === null ? '__default__' : lead.toLowerCase();
        const revDedup = revKey === null ? '__default__' : revKey.toLowerCase();
        if (revDedup !== leadDedup) included.push(revKey);
      }
    } else {
      included = [null];
    }

    const incSet = new Set(included.map((x) => (x === null ? '__default__' : x.toLowerCase())));
    const candidates = [null, ...uniqueNames([...(Array.isArray(invNames) ? invNames : []), ...(Array.isArray(extraNames) ? extraNames : [])])];
    const excluded = [];
    const seenEx = new Set();
    for (const name of candidates) {
      const k = acctKey(name);
      const dedup = k === null ? '__default__' : k.toLowerCase();
      if (incSet.has(dedup) || seenEx.has(dedup)) continue;
      seenEx.add(dedup);
      excluded.push(k);
    }
    return {
      pool: included,
      excluded,
      all: [...included, ...excluded],
      hasExplicitOrder: Boolean(rawPool && rawPool.length > 0),
    };
  }

  function snapshotPolicy(control, invByCli = {}, extraClaude = []) {
    const c = control && typeof control === 'object' ? control : {};
    const claudeState = buildPoolState('claude', c, invByCli.claude, extraClaude);
    const codexState = buildPoolState('codex', c, invByCli.codex, []);
    return {
      account: typeof c.account === 'string' && c.account ? c.account : null,
      reviewAccount: typeof c.reviewAccount === 'string' && c.reviewAccount ? c.reviewAccount : null,
      accountOrder: {
        claude: [...claudeState.pool],
        codex: [...codexState.pool],
      },
      excluded: {
        claude: [...claudeState.excluded],
        codex: [...codexState.excluded],
      },
      rawOrder: {
        claude: c.accountOrder && Array.isArray(c.accountOrder.claude) ? [...c.accountOrder.claude] : null,
        codex: c.accountOrder && Array.isArray(c.accountOrder.codex) ? [...c.accountOrder.codex] : null,
      },
      guard: normGuard(c.guard),
      guard5h: normGuard(c.guard5h),
      codexGuard: normGuard(c.codexGuard),
      codexGuard5h: normGuard(c.codexGuard5h),
      reviewResetNote: null,
    };
  }

  function clonePolicy(p) {
    return {
      account: p.account,
      reviewAccount: p.reviewAccount,
      accountOrder: {
        claude: [...p.accountOrder.claude],
        codex: [...p.accountOrder.codex],
      },
      excluded: {
        claude: [...p.excluded.claude],
        codex: [...p.excluded.codex],
      },
      rawOrder: {
        claude: p.rawOrder.claude ? [...p.rawOrder.claude] : null,
        codex: p.rawOrder.codex ? [...p.rawOrder.codex] : null,
      },
      guard: p.guard,
      guard5h: p.guard5h,
      codexGuard: p.codexGuard,
      codexGuard5h: p.codexGuard5h,
      reviewResetNote: p.reviewResetNote || null,
    };
  }

  function movePoolItem(draft, cli, key, delta) {
    const next = clonePolicy(draft);
    const k = acctKey(key);
    const pool = next.accountOrder[cli];
    const ex = next.excluded[cli];
    const idx = pool.indexOf(k);
    if (idx >= 0) {
      const to = idx + delta;
      if (to >= 0 && to < pool.length) {
        [pool[idx], pool[to]] = [pool[to], pool[idx]];
      }
      if (cli === 'claude' && pool.length > 0) next.account = pool[0];
      return next;
    }
    const exIdx = ex.indexOf(k);
    if (exIdx >= 0) {
      const to = exIdx + delta;
      if (to >= 0 && to < ex.length) {
        [ex[exIdx], ex[to]] = [ex[to], ex[exIdx]];
      }
    }
    return next;
  }

  function togglePoolItem(draft, cli, key) {
    const next = clonePolicy(draft);
    const k = acctKey(key);
    const pool = next.accountOrder[cli];
    const ex = next.excluded[cli];
    const idx = pool.indexOf(k);
    if (idx >= 0) {
      pool.splice(idx, 1);
      if (!ex.includes(k)) ex.unshift(k);
      if (cli === 'claude') {
        next.account = pool.length > 0 ? pool[0] : null;
        if ((next.reviewAccount === 'default' && k === null) || (next.reviewAccount && next.reviewAccount === k)) {
          const prev = next.reviewAccount;
          next.reviewAccount = null;
          next.reviewResetNote = `Review preference reset to Follow Claude order because ${acctDisplay(prev)} was turned off.`;
        }
      }
      return next;
    }
    const exIdx = ex.indexOf(k);
    if (exIdx >= 0) ex.splice(exIdx, 1);
    pool.push(k);
    if (cli === 'claude') {
      next.account = pool[0];
      next.reviewResetNote = null;
    }
    return next;
  }

  // Review preference options: distinguishes Follow Claude order (""), Default (native ~/.claude) ("default"),
  // and each currently included named Claude account.
  function reviewOptions(claudePool, emailByName = {}) {
    const pool = Array.isArray(claudePool) ? claudePool : [];
    const firstLabel = pool.length > 0 ? `${acctDisplay(pool[0])} first` : 'none included';
    const opts = [{ value: '', label: `Follow Claude order (${firstLabel})` }];
    if (pool.includes(null)) {
      opts.push({ value: 'default', label: 'Default (native ~/.claude)' });
    }
    for (const item of pool) {
      if (item === null || typeof item !== 'string') continue;
      const email = emailByName && typeof emailByName[item] === 'string' && emailByName[item] ? emailByName[item] : null;
      opts.push({ value: item, label: email ? `${item} (${email})` : item });
    }
    return opts;
  }

  function guardChoices(kind, currentVal) {
    const presets = GUARD_PRESETS[kind] || [];
    const cur = normGuard(currentVal);
    const nums = cur !== null && !presets.includes(cur) ? [...presets, cur].sort((a, b) => a - b) : presets;
    return [
      { value: null, label: 'Off', active: cur === null },
      ...nums.map((n) => ({ value: n, label: `${n}%`, active: cur === n })),
    ];
  }

  function ladderText(pool) {
    const items = Array.isArray(pool) ? pool : [];
    if (!items.length) return 'None selected (empty pool cannot be saved)';
    return `${items.map(acctDisplay).join(' → ')} → wait for reset.`;
  }

  function validatePolicyDraft(draft) {
    const errors = [];
    if (!draft || typeof draft !== 'object') {
      return { ok: false, errors: ['Account policy draft is missing.'] };
    }
    const cl = draft.accountOrder?.claude;
    const cx = draft.accountOrder?.codex;
    if (!Array.isArray(cl) || cl.length === 0) {
      errors.push('Claude account pool cannot be empty. Turn at least one account On.');
    }
    if (!Array.isArray(cx) || cx.length === 0) {
      errors.push('Codex account pool cannot be empty. Turn at least one account On.');
    }
    if (Array.isArray(cl) && cl.length > 0 && draft.reviewAccount !== null) {
      const okDefault = draft.reviewAccount === 'default' && cl.includes(null);
      const okNamed = typeof draft.reviewAccount === 'string' && cl.includes(draft.reviewAccount);
      if (!okDefault && !okNamed) {
        errors.push(`Review account "${draft.reviewAccount}" must be included in the Claude account order.`);
      }
    }
    for (const k of ['guard', 'guard5h', 'codexGuard', 'codexGuard5h']) {
      if (!validGuardVal(draft[k])) {
        errors.push(`${GUARD_LABELS[k]} must be Off or a whole number from 1 to 100.`);
      }
    }
    return errors.length ? { ok: false, errors } : { ok: true, errors: [] };
  }

  // Produce a minimal atomic CAS payload { expected, set } for `control account-policy <json>`.
  // Returns null when no field changed compared to baseline.
  function buildPolicyPayload(baseline, draft) {
    const exp = {};
    const set = {};

    const rawBaseOrder = baseline.rawOrder.claude !== null || baseline.rawOrder.codex !== null
      ? {
          ...(baseline.rawOrder.claude !== null ? { claude: baseline.rawOrder.claude } : {}),
          ...(baseline.rawOrder.codex !== null ? { codex: baseline.rawOrder.codex } : {}),
        }
      : null;

    const clChanged = !sameJson(baseline.accountOrder.claude, draft.accountOrder.claude);
    const cxChanged = !sameJson(baseline.accountOrder.codex, draft.accountOrder.codex);
    if (clChanged || cxChanged) {
      exp.accountOrder = rawBaseOrder;
      set.accountOrder = {
        claude: [...draft.accountOrder.claude],
        codex: [...draft.accountOrder.codex],
      };
      exp.account = baseline.account;
      set.account = draft.accountOrder.claude.length > 0 ? draft.accountOrder.claude[0] : null;
    }

    if (baseline.reviewAccount !== draft.reviewAccount || (clChanged && draft.reviewAccount !== null)) {
      exp.reviewAccount = baseline.reviewAccount;
      set.reviewAccount = draft.reviewAccount;
    }

    for (const k of ['guard', 'guard5h', 'codexGuard', 'codexGuard5h']) {
      if (baseline[k] !== draft[k]) {
        exp[k] = baseline[k];
        set[k] = draft[k];
      }
    }

    if (!Object.keys(set).length) return null;
    return { expected: exp, set };
  }

  function isPolicyDirty(baseline, draft) {
    if (!baseline || !draft) return false;
    return (
      !sameJson(baseline.accountOrder, draft.accountOrder) ||
      baseline.reviewAccount !== draft.reviewAccount ||
      baseline.guard !== draft.guard ||
      baseline.guard5h !== draft.guard5h ||
      baseline.codexGuard !== draft.codexGuard ||
      baseline.codexGuard5h !== draft.codexGuard5h
    );
  }

  // Merge newly added host accounts into an active dirty draft as Off (excluded) without overwriting user changes.
  function mergeInventoryIntoDraft(draft, invByCli = {}, extraClaude = []) {
    const next = clonePolicy(draft);
    for (const cli of ['claude', 'codex']) {
      const incSet = new Set(next.accountOrder[cli].map((x) => (x === null ? '__default__' : x.toLowerCase())));
      const exSet = new Set(next.excluded[cli].map((x) => (x === null ? '__default__' : x.toLowerCase())));
      const names = [null, ...uniqueNames([...(invByCli[cli] || []), ...(cli === 'claude' ? extraClaude : [])])];
      for (const n of names) {
        const k = acctKey(n);
        const dedup = k === null ? '__default__' : k.toLowerCase();
        if (!incSet.has(dedup) && !exSet.has(dedup)) {
          next.excluded[cli].push(k);
          exSet.add(dedup);
        }
      }
    }
    return next;
  }

  // Three-way rebase after a stale save (HTTP 412): keeps only fields the user changed relative to oldBase,
  // adopts newBase for every untouched field so another tab's save is never silently undone on retry.
  function rebasePolicy(oldBase, draft, newBase, invByCli = {}, extraClaude = []) {
    const nextBase = clonePolicy(newBase);
    const nextDraft = clonePolicy(draft);
    const adopted = [];
    nextDraft.rawOrder = {
      claude: newBase.rawOrder.claude ? [...newBase.rawOrder.claude] : null,
      codex: newBase.rawOrder.codex ? [...newBase.rawOrder.codex] : null,
    };

    for (const cli of ['claude', 'codex']) {
      if (sameJson(oldBase.accountOrder[cli], draft.accountOrder[cli])) {
        if (!sameJson(draft.accountOrder[cli], newBase.accountOrder[cli])) {
          adopted.push(cli === 'claude' ? 'Claude account order' : 'Codex account order');
        }
        nextDraft.accountOrder[cli] = [...newBase.accountOrder[cli]];
        if (cli === 'claude') nextDraft.account = newBase.account;
      } else if (cli === 'claude') {
        nextDraft.account = nextDraft.accountOrder.claude.length > 0 ? nextDraft.accountOrder.claude[0] : null;
      }
    }

    if (oldBase.reviewAccount === draft.reviewAccount) {
      if (draft.reviewAccount !== newBase.reviewAccount) adopted.push('Claude review preference');
      nextDraft.reviewAccount = newBase.reviewAccount;
    }
    if (nextDraft.reviewAccount !== null) {
      const okDefault = nextDraft.reviewAccount === 'default' && nextDraft.accountOrder.claude.includes(null);
      const okNamed = nextDraft.accountOrder.claude.includes(nextDraft.reviewAccount);
      if (!okDefault && !okNamed) {
        const prev = nextDraft.reviewAccount;
        nextDraft.reviewAccount = null;
        nextDraft.reviewResetNote = `Review preference reset to Follow Claude order because ${acctDisplay(prev)} is not in the Claude account order.`;
      }
    }

    for (const k of ['guard', 'guard5h', 'codexGuard', 'codexGuard5h']) {
      if (oldBase[k] === draft[k]) {
        if (draft[k] !== newBase[k]) adopted.push(GUARD_LABELS[k]);
        nextDraft[k] = newBase[k];
      }
    }

    for (const cli of ['claude', 'codex']) {
      const incSet = new Set(nextDraft.accountOrder[cli].map((x) => (x === null ? '__default__' : x.toLowerCase())));
      nextDraft.excluded[cli] = nextDraft.excluded[cli].filter((x) => !incSet.has(x === null ? '__default__' : x.toLowerCase()));
    }
    const merged = mergeInventoryIntoDraft(
      nextDraft,
      {
        claude: [...(invByCli.claude || []), ...newBase.accountOrder.claude, ...newBase.excluded.claude],
        codex: [...(invByCli.codex || []), ...newBase.accountOrder.codex, ...newBase.excluded.codex],
      },
      extraClaude,
    );
    return { baseline: nextBase, draft: merged, adopted };
  }

  function cliMetaOf(cli) {
    const k = typeof cli === 'string' ? cli.toLowerCase() : '';
    return CLI_META[k] || { label: cli || 'CLI', chipCls: 'chip-quiet' };
  }

  // Pure view model for Card Inspector multi-attempt account rollover timelines from persisted step records.
  function rolloverView(step, formatMoney) {
    if (!step || typeof step !== 'object') return null;
    const rawAttempts = Array.isArray(step.attemptAccounts) && step.attemptAccounts.length > 1
      ? step.attemptAccounts
      : null;
    const hasAcct = typeof step.account === 'string' && step.account.trim() !== '';
    const meta = cliMetaOf(step.cli);
    const fmt = typeof formatMoney === 'function'
      ? formatMoney
      : (v) => `$${Number(v).toFixed(2)}`;

    if (!rawAttempts) {
      if (!hasAcct) return null;
      const acct = step.account.trim();
      return {
        single: true,
        cliLabel: meta.label,
        chipCls: meta.chipCls,
        accountLabel: acct,
        text: `${meta.label} · ${acct}`,
      };
    }

    const baseName = typeof step.name === 'string' && step.name ? step.name : 'Step';
    const stepLabel = baseName.charAt(0).toUpperCase() + baseName.slice(1);
    const isProxy = step.route === 'proxy';
    const zeroPaidApi = !isProxy;
    const usdNum = typeof step.usd === 'number' && Number.isFinite(step.usd) ? step.usd : null;
    const paidFallbackText = zeroPaidApi ? '$0.00 paid API fallback' : 'Paid API fallback route used';
    const spendText = usdNum !== null
      ? `Combined step spend ${fmt(usdNum)} eq. counted against card cap · ${paidFallbackText}`
      : paidFallbackText;
    const stateChip = step.state === 'failed'
      ? { label: 'Failed', tone: 'bad' }
      : step.state === 'now'
        ? { label: 'Running', tone: 'info' }
        : { label: 'Done', tone: 'ok' };
    const reasons = Array.isArray(step.attemptReasons) ? step.attemptReasons : [];
    const cliPrefix = typeof step.cli === 'string' && step.cli.trim() ? step.cli.trim().toLowerCase() : 'claude';

    const attempts = rawAttempts.map((raw, i) => {
      const name = acctDisplay(raw);
      const isLast = i === rawAttempts.length - 1;
      const nextName = !isLast ? acctDisplay(rawAttempts[i + 1]) : null;
      const rawReason = reasons[i];
      const reasonText = typeof rawReason === 'string' && rawReason.trim()
        ? rawReason.trim()
        : 'Rolled over';
      let note;
      let noteParts;
      if (!isLast) {
        const stateKey = `${cliPrefix}:${raw === null || raw === undefined || raw === '' ? '' : String(raw)}`;
        const stateWord = /limit/i.test(reasonText) ? 'limited' : /sign[- ]in/i.test(reasonText) ? 'sign-in needed' : null;
        if (stateWord) {
          note = `Marked ${stateKey} ${stateWord} in machine/account-state.json. Kept worktree edits and started attempt ${i + 2} on ${nextName} (fresh session, no cross-account resume).`;
          noteParts = [
            { text: 'Marked ' },
            { code: stateKey },
            { text: ` ${stateWord} in ` },
            { code: 'machine/account-state.json' },
            { text: `. Kept worktree edits and started attempt ${i + 2} on ` },
            { code: nextName },
            { text: ' (fresh session, no cross-account resume).' },
          ];
        } else {
          note = `Kept worktree edits and started attempt ${i + 2} on ${nextName} (fresh session, no cross-account resume).`;
          noteParts = [
            { text: `Kept worktree edits and started attempt ${i + 2} on ` },
            { code: nextName },
            { text: ' (fresh session, no cross-account resume).' },
          ];
        }
      } else {
        note = spendText;
        noteParts = [{ text: spendText }];
      }
      return {
        index: i + 1,
        label: `${stepLabel} (attempt ${i + 1})`,
        cliLabel: meta.label,
        chipCls: meta.chipCls,
        accountLabel: name,
        chipText: `${meta.label} · ${name}`,
        isLast,
        status: isLast ? stateChip : { label: reasonText, tone: 'warn' },
        note,
        noteParts,
      };
    });

    return {
      single: false,
      headerChip: zeroPaidApi ? 'Zero paid API spend on quota limits' : 'Paid API fallback used',
      zeroPaidApi,
      attempts,
      spendText,
      paidFallbackText,
    };
  }

  window.RULES_ACCOUNTS_RULES = {
    GUARD_PRESETS,
    GUARD_LABELS,
    acctKey,
    acctLabel,
    acctDisplay,
    buildPoolState,
    snapshotPolicy,
    clonePolicy,
    movePoolItem,
    togglePoolItem,
    reviewOptions,
    guardChoices,
    ladderText,
    validatePolicyDraft,
    buildPolicyPayload,
    isPolicyDirty,
    mergeInventoryIntoDraft,
    rebasePolicy,
    cliMetaOf,
    rolloverView,
  };
})();
