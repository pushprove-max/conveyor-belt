// SPDX-License-Identifier: Apache-2.0
// Shared Conveyor whole-suite and awaiting-deploy view model for Web Pulse and Terminal Pulse.
// Pure data-to-data module setting globalThis.DASH_PULSE_SUITES with zero DOM calls.
(() => {
  'use strict';
  const SUITE_SHOWN_MS = 10 * 60 * 1000;
  const DAY_MS = 86_400_000;
  const BOX_STEP = {
    start: 'starting the box',
    setup: 'setting up',
    checkout: 'checking out',
    results: 'bringing back results',
  };

  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const str = (v) => (typeof v === 'string' ? v : '');
  const one = (v) => (typeof v === 'string' ? v.replace(/\s+/g, ' ').trim() : '');
  const list = (v) => (Array.isArray(v) ? v : []);
  function githubRunsApi() {
    const api = globalThis.DASH_GITHUB_RUNS;
    if (!api || typeof api.parseIso !== 'function') {
      throw new Error('DASH_GITHUB_RUNS is not loaded');
    }
    return api;
  }
  const time = (v) => githubRunsApi().parseIso(v);
  const count = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
  const fmtSec = (s) => (s >= 3600 ? `${Math.floor(s / 3600)}h ${Math.floor((s % 3600) / 60)}m` : `${Math.max(1, Math.floor(s / 60))}m`);
  const mSec = (s) => {
    const n = Math.max(0, Math.floor(s));
    return `${Math.floor(n / 60)}m ${n % 60}s`;
  };
  const cap = (s) => (s ? s.charAt(0).toUpperCase() + s.slice(1) : '');

  function toMs(v) {
    return num(v) ?? time(v);
  }

  function mappingOf(x) {
    const said = x && (x.suiteResult === 'passed' || x.suiteResult === 'failed') ? x.suiteResult : str(x && x.state);
    return x && x.coverage === 'running' && (said === 'passed' || said === 'failed') ? said : '';
  }

  function isActionsSuite(raw) {
    if (!raw || typeof raw !== 'object') return false;
    if (raw.machineKind === 'actions') return true;
    return !!(raw.machine && typeof raw.machine === 'object' && raw.machine.kind === 'actions');
  }

  // Single parser for raw release-snapshot rerun objects (conveyor/pylib/snapshot/release.py),
  // which carry case counts in done/failed and file counts in files.done/files.failed.
  function parseRerun(rr) {
    if (!rr || typeof rr !== 'object') return null;
    const pass = num(rr.round);
    if (pass === null) return null;
    const of = num(rr.of);
    const files = rr.files && typeof rr.files === 'object' ? rr.files : null;
    const done = files ? num(files.done) : null;
    const failed = files && Array.isArray(files.failed) ? files.failed.length : 0;
    const at = toMs(rr.at);
    return { pass, of, done, failed, at };
  }

  function parseMachine(m) {
    if (!m || typeof m !== 'object') return null;
    if (m.kind !== 'ssh' && m.kind !== 'devbox') return null;
    const name = one(m.name);
    if (!name) return null;
    const step = one(m.step);
    const given = m.kind === 'devbox' && step === 'done' && one(m.lease) !== '';
    return { kind: m.kind, name, step, given };
  }

  function normalize(raw, repoOverride) {
    if (!raw || typeof raw !== 'object') return null;
    const repo = repoOverride !== undefined ? str(repoOverride) : str(raw.repo);
    const rawM = raw.machine && typeof raw.machine === 'object' ? raw.machine : null;
    const machineKind = rawM && typeof rawM.kind === 'string' ? rawM.kind : str(raw.machineKind);
    return {
      repo,
      kind: one(raw.kind),
      version: one(raw.version),
      step: one(raw.step),
      sha: one(raw.sha),
      since: toMs(raw.since),
      ended: toMs(raw.ended),
      state: one(raw.state),
      done: num(raw.done),
      of: num(raw.of),
      failed: num(raw.failed),
      coverage: one(raw.coverage),
      suiteResult: one(raw.suiteResult),
      machineKind,
      machine: parseMachine(rawM),
      rerun: parseRerun(raw.rerun),
    };
  }

  function isVisible(x, nowMs) {
    if (!x) return false;
    return x.ended === null || Boolean(mappingOf(x)) || (nowMs - x.ended) < SUITE_SHOWN_MS;
  }

  function countsOf(x) {
    const out = [];
    if (x.done !== null) out.push({ text: `${count(x.done, 'case')} done`, tone: 'muted' });
    out.push({ text: count(x.failed ?? 0, 'failure'), tone: 'bad' });
    return out;
  }

  function whatOf(x) {
    const m = x.machine;
    return `${x.repo ? `${x.repo} ` : ''}${x.kind === 'release' ? `release ${x.version}` : x.kind}${x.sha ? ` · ${x.sha.slice(0, 7)}` : ''}${m ? ` · on ${m.name}` : ''}`;
  }

  function elapsedText(startedAtMs, nowMs, isBox) {
    if (startedAtMs === null) return '';
    return (isBox ? mSec : fmtSec)((nowMs - startedAtMs) / 1000);
  }

  function agoText(endedAtMs, nowMs, isBox) {
    if (endedAtMs === null) return '';
    return isBox ? `${Math.max(1, Math.floor((nowMs - endedAtMs) / 60000))} min` : fmtSec((nowMs - endedAtMs) / 1000);
  }

  function describe(x, nowMs) {
    if (!x) return null;
    const m = x.machine;
    const isBox = Boolean(m);
    const what = whatOf(x);
    const mapping = mappingOf(x);
    const ran = x.suiteResult === 'passed' || x.suiteResult === 'failed';
    const key = [x.repo, x.kind, x.version, x.sha.slice(0, 7), m ? m.name : 'local', x.since ?? ''].join(':');
    const base = {
      key,
      repo: x.repo,
      kind: x.kind,
      version: x.version,
      sha: x.sha ? x.sha.slice(0, 7) : '',
      what,
      machine: m,
      machineKind: x.machineKind,
      startedAtMs: x.since,
      endedAtMs: x.ended,
      doneCount: x.done,
      ofCount: x.of,
      failedCount: x.failed ?? 0,
      mapping,
      ran,
      isBox,
      expiresAtMs: x.ended !== null && !mapping ? x.ended + SUITE_SHOWN_MS : null,
      bar: null,
      rerun: null,
      good: false,
      counting: false,
      givenBack: false,
      keptCounts: false,
      failedInline: false,
      elapsed: '',
      took: '',
      ago: '',
    };
    if (mapping) {
      return {
        ...base,
        phase: 'mapping',
        good: mapping === 'passed',
        stepLabel: 'making the coverage map',
        statusTag: cap(mapping),
        statusTone: mapping === 'passed' ? 'ok' : 'bad',
        accent: 'accent-info',
        counts: countsOf(x),
      };
    }
    const counting = !m || x.ended !== null || m.step === 'run' || ran;
    const showFailed = counting && Boolean(x.failed || (m && x.ended === null && x.done !== null));
    const r = x.rerun;
    if (x.ended === null && r) {
      const progress = [];
      if (r.done !== null) progress.push({ text: `${count(r.done, 'file')} done`, tone: 'muted' });
      if (r.failed) progress.push({ text: `${r.failed} failed`, tone: 'bad' });
      if (r.at !== null) progress.push({ text: `moved ${fmtSec((nowMs - r.at) / 1000)} ago`, tone: 'muted', atMs: r.at });
      const passText = `pass ${r.pass}${r.of === null ? '' : ` of ${r.of}`}`;
      const label = `failed cases again: ${passText}`;
      return {
        ...base,
        phase: 'rerun',
        counting,
        stepLabel: label,
        statusTag: 'Rerun',
        statusTone: 'info',
        accent: 'accent-info',
        elapsed: elapsedText(x.since, nowMs, isBox),
        counts: [],
        rerun: { pass: r.pass, of: r.of, done: r.done, failed: r.failed, atMs: r.at, passText, label, progress },
      };
    }
    if (x.ended === null) {
      const stepLabel = m && Object.hasOwn(BOX_STEP, m.step) ? BOX_STEP[m.step] : 'running';
      const elapsed = elapsedText(x.since, nowMs, isBox);
      const counts = [];
      if (x.done !== null && counting) counts.push({ text: `${count(x.done, 'case')} done`, tone: 'muted' });
      if (showFailed) counts.push({ text: count(x.failed ?? 0, 'failure'), tone: 'bad' });
      const bar = counting && x.done !== null && num(x.of) !== null && x.of > 0
        ? {
          done: Math.min(Math.max(0, x.done), x.of),
          of: x.of,
          label: `${x.done} of ${x.of} cases · ${x.failed ?? 0} failed`,
        }
        : null;
      return {
        ...base,
        phase: 'running',
        counting,
        stepLabel,
        statusTag: 'Running',
        statusTone: 'info',
        accent: 'accent-info',
        elapsed,
        counts,
        bar,
      };
    }
    const good = x.state === 'passed' || x.state === 'released';
    const stepLabel = x.state || 'ended';
    const took = m && x.since !== null ? mSec((x.ended - x.since) / 1000) : '';
    const ago = agoText(x.ended, nowMs, isBox);
    const keptCounts = Boolean(m && ran && x.done !== null);
    const counts = keptCounts ? countsOf(x) : (showFailed ? [{ text: count(x.failed ?? 0, 'failure'), tone: 'bad' }] : []);
    return {
      ...base,
      phase: 'ended',
      good,
      counting,
      stepLabel,
      statusTag: cap(stepLabel),
      statusTone: good ? 'ok' : 'bad',
      accent: good ? 'accent-ok' : 'accent-bad',
      took,
      ago,
      keptCounts,
      givenBack: Boolean(m && m.given),
      failedInline: !keptCounts && showFailed,
      counts,
    };
  }

  function collect(projects, nowMs = Date.now(), { excludeActions = false } = {}) {
    const out = [];
    for (const p of list(projects)) {
      if (!p || typeof p !== 'object') continue;
      const repo = str(p.repo);
      for (const raw of list(p.suites)) {
        if (!raw || typeof raw !== 'object') continue;
        if (excludeActions && isActionsSuite(raw)) continue;
        const norm = normalize(raw, repo);
        if (!isVisible(norm, nowMs)) continue;
        const item = describe(norm, nowMs);
        if (item) out.push(item);
      }
    }
    return out;
  }

  function bandSummary(items) {
    const arr = list(items);
    let active = 0;
    let recent = 0;
    for (const s of arr) {
      if (s && s.phase === 'ended') recent += 1;
      else active += 1;
    }
    const parts = [];
    if (active) parts.push(`${active} running`);
    if (recent) parts.push(`${recent} recent`);
    return parts.join(' · ') || '0 running';
  }

  function deployAge(sinceMs, nowMs = Date.now()) {
    const t = toMs(sinceMs);
    if (t === null) return '';
    const days = Math.floor((nowMs - t) / DAY_MS);
    return days >= 1 ? `${days}d` : fmtSec(Math.max(0, Math.round((nowMs - t) / 1000)));
  }

  function awaitingDeploy(groups, nowMs = Date.now()) {
    const out = [];
    for (const g of list(groups)) {
      if (!g || typeof g !== 'object') continue;
      const repo = str(g.repo);
      for (const d of list(g.awaitingDeploy)) {
        if (!d || typeof d !== 'object') continue;
        const issue = num(d.issue) ?? 0;
        const sinceMs = toMs(d.since);
        const age = deployAge(sinceMs, nowMs);
        out.push({
          repo: repo || str(d.repo),
          issue,
          title: str(d.title),
          url: str(d.url),
          sinceMs,
          age,
          ageText: age ? `waiting ${age}` : '',
        });
      }
    }
    return out;
  }

  globalThis.DASH_PULSE_SUITES = {
    SUITE_SHOWN_MS,
    BOX_STEP,
    one,
    num,
    time,
    list,
    fmtSec,
    mSec,
    count,
    mappingOf,
    isActionsSuite,
    isVisible,
    normalize,
    describe,
    collect,
    bandSummary,
    elapsedText,
    agoText,
    deployAge,
    awaitingDeploy,
  };
})();
