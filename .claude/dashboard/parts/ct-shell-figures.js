// SPDX-License-Identifier: Apache-2.0
// View-tab ribbon figures (subFigures) for ct-shell-rules.js.
window.CT_SHELL_FIGURES = (deps) => {
  'use strict';
  const { obj, num, activeTestFile, heals } = deps;
  // The figure on each view's tab of dest, {key: text} (no key: none). x: {count(id): the count panel id's head shows,
  // or null; read(id): part id's data for the project in view, or null; rules(k): the count Rules' own bar gives view k,
  // or null; faults: Health's faults; money(usd): a dollar figure; one: the project the page is filtered to, or null}.
  // Benchmarks' Live Run says LIVE or Idle; Rules' Lanes, the cards at once in force. Push & Checks counts the commits landed and not pushed of the project in
  // view; Lanes, the lanes set up (Fast and Research) of each project, or of the one the page is filtered to.
  const lanesOf = (r) => (obj(r.fast) ? 1 : 0) + (obj(r.research) ? 1 : 0);
  const FIGURES = {
    live: {
      active: (x) => x.count('belt'), landed: (x) => x.count('landed'), declined: (x) => x.count('declined'),
      push: (x) => { const b = obj(x.read('board')); return b && Array.isArray(b.unpushed) ? b.unpushed.length : null; },
      lanes: (x) => {
        const l = obj(x.read('lanes'));
        if (!l || !Array.isArray(l.records)) return null;
        return l.records.filter((r) => obj(r) && (!x.one || r.repo === x.one)).reduce((n, r) => n + lanesOf(r), 0);
      },
    },
    queue: {
      board: (x) => {
        const b = obj(x.read('board'));
        if (!b || !Array.isArray(b.queue) || !Array.isArray(b.held)) return null;
        return new Set([obj(b.open) && b.open.held, b.held, b.queue, b.waits, b.skipped].flatMap((l) => (Array.isArray(l) ? l : [])).filter((r) => obj(r) && (num(r.issue) || (typeof r.issue === 'string' && r.issue !== ''))).map((r) => r.issue)).size + (Array.isArray(b.cards) ? b.cards.filter((c) => obj(c) && c.held).length : 0) + (obj(b.control) && Array.isArray(b.control.order) && Array.isArray(b.cards) ? new Set(b.control.order.filter((id) => typeof id === 'string' && b.cards.some((c) => obj(c) && !c.held && (c.card === id || (Array.isArray(c.pins) && c.pins.includes(id)))))).size : 0);
      },
      issues: (x) => { const o = obj(obj(x.read('rules')) && x.read('rules').open); return o && num(o.count) ? o.count : null; },
      umbrellas: (x) => {
        const o = obj(obj(x.read('board')) && x.read('board').open);
        if (!o || (!Array.isArray(o.umbrellas) && !Array.isArray(o.held))) return null;
        const ids = new Set();
        (Array.isArray(o.umbrellas) ? o.umbrellas : []).forEach((u) => { if (obj(u) && num(u.issue) && u.issue > 0) ids.add(u.issue); });
        (Array.isArray(o.held) ? o.held : []).forEach((h) => {
          if (obj(h) && num(h.issue) && h.issue > 0 && Array.isArray(h.sliceCards) && h.sliceCards.some((c) => obj(c) && typeof c.card === 'string' && c.card)) ids.add(h.issue);
        });
        return ids.size;
      },
    },
    tests: {
      explorer: (x) => { const t = x.read('tests'); return Array.isArray(t?.tests?.files) ? t.tests.files.filter(activeTestFile).length : t?.testSummary?.active ?? null; },
      history: (x) => { const t = obj(obj(x.read('tests')) && x.read('tests').tests); return t && Array.isArray(t.edits) ? t.edits.length : null; },
    },
    get selfheals() { return heals.figures; },
    benchmarks: { run: (x) => { const b = obj(x.read('bench')); if (!b) return null; const l = obj(obj(b.bench) && b.bench.live); return l && l.state === 'running' ? 'LIVE' : 'Idle'; } },
    telemetry: { health: (x) => (num(x.faults) && x.faults > 0 ? x.faults : null), clis: (x) => x.cliUpdates || null, projects: (x) => x.count('machine') },
    rules: {
      projects: (x) => { const m = obj(x.read('machine')); return !m ? null : num(m.dayUsd) && m.dayUsd > 0 ? x.money(m.dayUsd) : 'Off'; },
      rules: (x) => x.rules('rules'), presets: (x) => x.rules('presets'), setup: (x) => x.rules('setup'), prices: (x) => x.rules('prices'),
      // Lanes: Cards at once in force (each card at once is a lane), as the mockup says it: "3 cards".
      lanes: (x) => { const n = x.rules('lanes'); return n === null ? null : `${n} ${n === '1' ? 'card' : 'cards'}`; },
    },
  };
  return function subFigures(dest, x) {
    if (!obj(x) || Array.isArray(x)) throw new TypeError('subFigures expects a figure context');
    const out = {};
    Object.entries(FIGURES[dest] || {}).forEach(([k, fn]) => {
      const v = fn(x);
      if (v !== null && v !== undefined && v !== '') out[k] = String(v);
    });
    return out;
  };
};
