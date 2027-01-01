// SPDX-License-Identifier: Apache-2.0
// Performance code audit pane in the Code Audits hub: resource and signal filters, the complexity chip, the measured
// cost with its profile state (the snapshot's profileState), and the Cost & Safety Invariant fold.
(() => {
  'use strict';
  const OUT_OF_DATE = 'Profile is out of date';
  const isHot = (f) => f.profileState === 'fresh' && f.measured?.state === 'hot';
  const isStale = (f) => f.profileState === 'stale';

  // The measured cost in words, and its tone.
  function costOf(f, notRead) {
    if (f.profileState === 'fresh' && f.measured?.text) return [f.measured.text, isHot(f) ? 'hot' : 'quiet'];
    if (isStale(f)) return [OUT_OF_DATE, 'warn'];
    return [f.profileState === 'none' ? 'Static only' : notRead, 'quiet'];
  }

  const sentence = (s) => `${s[0].toUpperCase()}${s.slice(1)}${/[.!?]$/.test(s) ? '' : '.'}`;

  // The chip of a used profile that ranks nothing first, by its age (the snapshot's run.profile.state).
  const WARNED = { stale: OUT_OF_DATE, fresh: 'Context only' };

  // What the profile did for the open findings and in the latest audit: [chip, tone, text] of each banner.
  function profileNotes(inst, data) {
    const hot = inst.countOf(data, 'hot', isHot), stale = inst.countOf(data, 'stale', isStale);
    const nHot = hot.n + hot.hidden, nStale = stale.n + stale.hidden, p = data.run?.profile, out = [];
    if (nHot) {
      const shas = new Set(data.open.filter(isHot).map((f) => f.scanSha));
      const [sha] = shas;
      const where = shas.size === 1 && !hot.hidden && sha ? `Profile matched commit ${sha.slice(0, 7)}` : 'Profiles matched the audited commits';
      out.push(['Measured hot', 'hot', `${where} · ${nHot} ${nHot === 1 ? 'finding' : 'findings'} promoted to P1`]);
    }
    if (p?.warning) out.push([!p.used ? 'Profile not used' : WARNED[p.state] || 'Profile age not read', 'warn', sentence(p.warning)]);
    else if (nStale) out.push([OUT_OF_DATE, 'warn', `${nStale} open ${nStale === 1 ? 'finding has' : 'findings have'} an old measured cost. It makes no finding P1.`]);
    else if (p?.state === 'stale') out.push([OUT_OF_DATE, 'warn', 'The profile of the latest audit is now more than 7 days old. It makes no finding P1.']);
    if (!out.length && data.run) {
      out.push(p?.used ? ['Profile read', 'quiet', 'No open finding is measured hot.']
        : ['Static only', 'quiet', 'The latest audit used no profile.']);
    }
    return out;
  }

  function toneChip(inst, word, tone) {
    const el = inst.deps.S.ctx.chip(word, tone === 'hot' ? 'warn' : tone);
    if (tone === 'hot') el.classList.add('sh-perf-hot');
    return el;
  }

  function bannerEl(inst, data, x) {
    const { h, said } = inst.deps, notes = profileNotes(inst, data);
    if (!notes.length) return null;
    const box = h('div', 'sh-perf-banners');
    box.dataset.key = 'profile';
    box.setAttribute('role', 'status');
    notes.forEach(([word, tone, text], i) => {
      const row = h('div', `sh-perf-banner is-${tone}`);
      row.append(toneChip(inst, word, tone), said(h('span', 'sh-perf-banner-text'), text, x));
      if (i === notes.length - 1) row.append(said(h('span', 'sh-hint'), 'Static by default. A profile applies only with `--profile`.', x));
      box.append(row);
    });
    return box;
  }

  function topChips(inst, f) {
    const { NOT_READ } = inst.deps, cond = rankOf(f);
    return [toneChip(inst, f.resource || NOT_READ, 'quiet'), toneChip(inst, cond || NOT_READ, inst.conditions.get(cond)?.tone)];
  }

  // The complexity chip at the end of the card's header. perfaudit.py checked that the text has two different costs.
  function headEnd(inst, f, x) {
    const { h, said, NOT_READ } = inst.deps;
    const cx = said(h('span', 'sh-perf-cx'), f.complexity ? f.complexity.replace('->', '→') : `Complexity: ${NOT_READ}`, x);
    cx.title = 'Cost before and after the fix';
    return cx;
  }

  function calloutsEl(inst, f, x) {
    const { S, h, said, NOT_READ } = inst.deps, [cost, tone] = costOf(f, NOT_READ);
    const wrap = document.createDocumentFragment(), meta = h('div', 'sh-perf-meta');
    meta.append(h('code', 'sh-at', inst.locText(inst, f.site)),
      h('span', 'mp-mono', [f.pairId.split(':', 1)[0], f.fix].filter(Boolean).join(' · ')),
      said(h('span', `sh-perf-cost is-${tone}`), cost, x));
    const fold = h('details', 'sh-perf-inv'), grid = h('div', 'sh-perf-inv-grid');
    fold.dataset.key = 'invariant';
    fold.open = true;
    const own = f.profileState === 'fresh' && f.measured?.state !== 'context' && f.scanSha;
    for (const [label, text] of [
      ['Amplifier', f.amplifier || NOT_READ],
      ['Measured', own ? `${cost}, at commit ${f.scanSha.slice(0, 7)}` : cost],
      ['Keep invariant', f.invariant || NOT_READ],
    ]) grid.append(h('div', 'sh-perf-inv-k', label), said(h('div', 'sh-perf-inv-v'), text, x));
    fold.append(h('summary', null, 'Cost & Safety Invariant'), grid);
    wrap.append(meta, fold);
    if (isStale(f)) {
      const old = h('div', 'sh-perf-banner is-warn');
      old.dataset.key = 'stale';
      old.append(S.ctx.chip(OUT_OF_DATE, 'warn'), h('span', 'sh-perf-banner-text',
        'The profile is more than 7 days old, or the file changed since. It makes no finding P1.'));
      wrap.append(old);
    }
    return wrap;
  }

  // The condition that ranks a finding, as ca_rank() (conveyor/lib/codeaudit-profile.sh) ranks its card.
  const rankOf = (f) => (isHot(f) ? 'Measured hot' : f.condition);

  const cfg = {
    key: 'perf', prefix: 'perf', title: 'Performance', name: 'performance', subject: 'performance',
    lede: 'Find repeated work in project code that wastes CPU, RAM, disk I/O or startup time.',
    first: 'Scan the full pinned commit. The audit reads the code and never runs or times it.',
    judge: 'A read-only model reviews possible repeated work and drafts fix cards.',
    finding: 'performance finding', left: 'Site', right: 'Context', leftKey: 'site', rightKey: 'context',
    pairId: /^(?:quadratic-lookup|growing-copy|db-n-plus-one|repeated-full-read|late-limit|process-fanout|eager-startup):[0-9a-f]{16}$/,
    editLabel: 'Edit proposed card', searchHint: 'Filter by file, symbol or detector (/)',
    cardActions: true, stripLast: true,
    rankOf, expires: isHot, topChips, headEnd, calloutsEl, bannerEl,
    conditions: [
      { label: 'Measured hot', chip: 'measured-hot', tone: 'hot', priority: 'P1' },
      { label: 'Repeated work', chip: 'repeated-work', tone: 'warn', priority: 'P2' },
      { label: 'Startup work', chip: 'startup-work', tone: 'warn', priority: 'P2' },
      { label: 'Large input', chip: 'large-input', tone: 'quiet', priority: 'P3' },
    ],
    resources: [
      { label: 'CPU' }, { label: 'RAM' }, { label: 'Disk I/O' }, { label: 'Responsiveness' },
    ],
    signals: [
      { key: 'hot', label: 'Measured hot', match: isHot },
      { key: 'disputed', label: 'Disputed', match: (f, inst) => inst.isDisputed(f) },
    ],
  };

  window.DASH_APP.part('heals-perf', (deps) => window.DASH_APP.use('heals-codeaudit', { cfg, deps }));
})();
