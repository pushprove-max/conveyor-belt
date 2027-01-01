// SPDX-License-Identifier: Apache-2.0
// Release keeps the first run's case names in cases and the judgments in alone.
// A full test keeps the judgments in cases. Neither needs the run's log.
(() => {
  'use strict';
  const list = (a) => Array.isArray(a) ? a : [];
  const count = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
  const splitVerdict = (rows, flaky) => rows
    .map((r) => ({ ...r, tests: r.tests.filter((t) => t.flaky === flaky) }))
    .filter((r) => r.tests.length);

  const isCovered = (t) => Boolean(!t.issueClosed && !t.noFixWhy && (t.issue > 0 || t.card));
  const fixReasonOf = (t) => (t.issue > 0 && t.noFixWhy ? `Issue #${t.issue}: ${t.noFixWhy}` : t.noFixWhy);

  function fullRunNext(behind, data) {
    const failedTests = data.failed.flatMap((r) => r.tests.filter((t) => !t.flaky));
    const uncovered = failedTests.filter((t) => !isCovered(t));
    const fixReasons = [...new Set(uncovered.map(fixReasonOf).filter(Boolean)
      .map((s) => s.replace(/\s*No issue filed\.?$/i, '').trim()).filter(Boolean))];
    const parts = [];
    if (uncovered.length === 0 && data.fixes.length > 0) {
      if (behind > 0) parts.push(`Main is ${behind} ${behind === 1 ? 'commit' : 'commits'} ahead of this run.`);
      else parts.push('Open fix cards cover these failures.');
      return parts.join(' ');
    }
    if (fixReasons.length > 0) {
      parts.push(...fixReasons);
    } else if (data.fixes.length > 0 && uncovered.length > 0) {
      const covered = failedTests.length - uncovered.length;
      parts.push(`${covered} ${covered === 1 ? 'test has' : 'tests have'} an open fix card; ${uncovered.length} ${uncovered.length === 1 ? 'has' : 'have'} none.`);
    } else {
      parts.push(failedTests.length === 1 ? 'No open fix card covers it.' : 'No open fix card covers them.');
    }
    if (behind > 0) parts.push(`Main is ${behind} ${behind === 1 ? 'commit' : 'commits'} ahead of this run.`);
    if (!fixReasons.length && !data.fixes.length) parts.push('Run the suite again to see if they still fail.');
    return parts.join(' ');
  }

  // parts/push-anyway.js has the check, as the Pulse pane loads that file and not this one.
  const isFilePath = (s) => globalThis.DASH_PUSH_ANYWAY.isFilePath(s);
  const isJobName = (s) => typeof s === 'string' && /^[a-z0-9][a-z0-9_-]*$/i.test(s) && !isFilePath(s);

  function splitCase(c, key) {
    const ownFile = typeof c === 'object' && typeof c.file === 'string' ? c.file : '';
    if (isFilePath(ownFile)) {
      const name = key.startsWith(ownFile + ': ') ? key.slice(ownFile.length + 2) : key;
      return { file: ownFile, name, job: '' };
    }
    const parts = key.split(': ');
    if (parts.length >= 2 && isJobName(parts[0])) {
      if (isFilePath(parts[1])) {
        return { file: parts[1], name: parts.slice(2).join(': ') || 'Whole file', job: parts[0] };
      }
      const line = typeof c === 'object' && typeof c.line === 'string' ? c.line.trim() : '';
      if ((parts[0].includes('-') && (!ownFile || ownFile === parts[0])) || line === parts[0]) {
        return { file: parts.slice(1).join(': '), name: 'Whole check', job: parts[0] };
      }
    }
    const file = ownFile || parts[0];
    const name = key.startsWith(file + ': ') ? key.slice(file.length + 2) : key;
    return { file, name, job: '' };
  }

  function stripJob(text, job) {
    if (typeof text !== 'string') return '';
    let s = text.trim();
    if (!job) return s.replace(/^FAIL \[[^\]]*\]:\s*/, '');
    if (s === job) return '';
    if (s.startsWith(job + ': ')) s = s.slice(job.length + 2).trim();
    return s.replace(/^FAIL \[[^\]]*\]:\s*/, '');
  }

  function reason(line, name, key, file, job, hasOutput = true) {
    const first = typeof line === 'string' ? line.split(/[\r\n]/, 1)[0].trim() : '';
    const { said, place } = window.DASH_APP.caseParts({ name, line: first });
    let s = said.replace(/^(?:not ok \d+ (?:- )?|✖ |FAIL \[[^\]]*\]:\s*)/, '');
    for (const label of [key, ...(job ? [`${job}: ${file}`, job] : []), name].filter(Boolean)) {
      if (s.startsWith(label) && /^(?:$|[:\s(])/.test(s.slice(label.length))) {
        s = s.slice(label.length).replace(/^[:\s-]+/, '');
        if (!s) break;
      }
    }
    const lead = /^(.+?)\s*\(\d+(?:\.\d+)?\s*(?:ms|s)\)\s*:\s+([\s\S]+)$/.exec(s);
    if (lead && name && (name === lead[1] || name.startsWith(lead[1] + ':'))) s = lead[2];
    s = s.replace(/^\(\d+(?:\.\d+)?\s*(?:ms|s)\)\s*:?\s*/, '')
      .replace(/\s+\(\d+(?:\.\d+)?\s*(?:ms|s)\)$/, '')
      .replace(/^[A-Za-z]*Error(?:\s*\[[^\]]+\])?:\s+/, '').trim();
    if (!s && place) {
      const m = /^[^()\s]+:(\d+)(?::\s*([\s\S]*))?$/.exec(place);
      if (m) s = m[2]?.trim() ? `Line ${m[1]}: ${m[2].trim()}` : `Line ${m[1]}`;
    }
    return Array.from(s).slice(0, 160).join('') || (hasOutput
      ? 'Failed with no message. Its output has the details.'
      : 'Failed with no message. No output was kept.');
  }

  // Match the "failed: ..." lines relsuite release saves in run.reasons when it runs no alone judgments.
  function caseMatchesLine(cand, name) {
    if (!name) return false;
    if (cand.startsWith(`FAIL [${name}]: `)) return true;
    if (cand === `✖ ${name}` || cand.startsWith(`✖ ${name} (`) || cand.startsWith(`✖ ${name}:`)) return true;
    const tap = /^not ok \d+ (?:- )?/.exec(cand);
    if (!tap) return false;
    const rest = cand.slice(tap[0].length);
    return rest === name || rest.startsWith(`${name}:`) || rest.startsWith(`${name} (`);
  }

  function reasonLines(reasons, file, name) {
    const out = [];
    for (const r of reasons) {
      if (typeof r !== 'string' || !r.startsWith('failed: ')) continue;
      const rest = r.slice(8);
      if (file && rest.startsWith(`${file}: `)) {
        const cand = rest.slice(file.length + 2);
        if (name === file || caseMatchesLine(cand, name)) out.push(cand);
      } else if (file && name === file && (rest === file || rest.startsWith(`${file} (at `))) {
        out.push(rest);
      } else if ((!file || name === file) && caseMatchesLine(rest, name)) {
        out.push(rest);
      }
    }
    return out;
  }

  function caseFromLine(line, file) {
    const first = typeof line === 'string' ? line.split(/[\r\n]/, 1)[0].trim() : '';
    const { said } = window.DASH_APP.caseParts({ name: '', line: first });
    const fail = /^FAIL \[([^\]]+)\]: /.exec(said);
    if (fail) return fail[1];
    const tap = /^not ok \d+ (?:- )?(.+?)(?:\s*#.*)?$/.exec(said);
    if (tap) return tap[1].trim();
    const node = /^✖ (.+?) \(\d+(?:\.\d+)?\s*(?:ms|s)\)(?:: |$)/.exec(said);
    if (node) return node[1].trim();
    if (said.startsWith('✖ ')) return said.slice(2).trim();
    return file;
  }

  function groups(run) {
    const files = new Map(), judged = new Set(), late = new Set(list(run.timedout));
    const paths = new Set(list(run.files?.failed)), alone = list(run.alone);
    const reasons = list(run.reasons);
    const fileAreas = run.fileAreas && typeof run.fileAreas === 'object' ? run.fileAreas : null;
    function add(c) {
      const key = typeof c === 'string' ? c : c?.case;
      if (typeof key !== 'string' || !key) return;
      const { file, name, job } = splitCase(c, key);
      const id = file + ': ' + name;
      if (judged.has(id)) return;
      judged.add(id);
      const area = (typeof c === 'object' ? c.area : undefined) || fileAreas?.[file];
      if (!files.has(file)) files.set(file, { file, area, job, tests: [] });
      else {
        const row = files.get(file);
        if (area && !row.area) row.area = area;
        if (job && !row.job) row.job = job;
      }
      const flaky = c.verdict === 'flaky';
      const ownLine = typeof c === 'object' ? c.line : '';
      const lines = ownLine ? [ownLine] : reasonLines(reasons, file, name);
      const timed = late.has(key) || late.has(name);
      const reran = c.verdict === 'failed' || c.verdict === 'fix' || (Array.isArray(c.runs) && c.runs.includes('failed'));
      const issue = typeof c === 'object' && Number.isInteger(c.issue) && c.issue > 0 ? c.issue : null;
      const card = typeof c === 'object' && typeof c.card === 'string' && c.card.trim() ? c.card.trim() : null;
      const ids = typeof c === 'object' && Array.isArray(c.ids) ? c.ids.filter((x) => typeof x === 'string' && x.trim()) : [];
      const issueClosed = Boolean((issue || card) && typeof c === 'object' && c.closed === true);
      const noFixWhy = typeof c === 'object' && c.verdict === 'fix' && typeof c.why === 'string' && c.why.trim() ? c.why.trim() : null;
      const reused = typeof c === 'object' && c.reused === true;
      if (!ownLine && !alone.length && name === file && lines.length > 0) {
        const seen = new Set();
        for (const l of lines) {
          const caseName = caseFromLine(l, file);
          const caseId = file + ': ' + caseName;
          if (seen.has(l) || (caseId !== id && judged.has(caseId))) continue;
          seen.add(l);
          judged.add(caseId);
          const output = stripJob(l, job);
          const caseTimed = timed || late.has(caseName) || late.has(caseId);
          files.get(file).tests.push({ name: caseName, flaky, reran, timedOut: caseTimed, issue, card, ids, issueClosed, noFixWhy, reused,
            output, why: flaky && !l && !caseTimed ? '' : reason(l || (caseTimed ? 'Timed out' : ''), caseName, caseId, file, job, Boolean(output)) });
        }
        return;
      }
      const line = lines[0] || '';
      const output = typeof c === 'object' && typeof c.output === 'string' && c.output.trim()
        ? c.output : stripJob(line, job);
      files.get(file).tests.push({ name, flaky, reran, timedOut: timed, issue, card, ids, issueClosed, noFixWhy, reused,
        output, why: flaky && !line && !timed ? '' : reason(line || (timed ? 'Timed out' : ''), name, key, file, job, Boolean(output)) });
    }
    // suiteprog's progress marks can be bare case names, hashes or paths with colons.
    // Once the reruns have judgments, only those judgments pair a failure with its file.
    if (alone.length) alone.forEach(add);
    else for (const c of list(run.cases)) {
      if (typeof c !== 'string' || !paths.size || paths.has(splitCase(c, c).file)) add(c);
    }
    for (const file of paths) if (!files.has(file)) add(file);
    const failed = [], flaky = [], names = new Map();
    for (const row of files.values()) {
      const base = row.file.includes('/')
        ? row.file.split('/').pop()
        : (row.job && /\s/.test(row.file) ? row.file.trim().split(/\s+/).pop() : row.file);
      row.label = base;
      if (names.has(base)) {
        const other = names.get(base);
        other.label = other.file;
        row.label = row.file;
      } else names.set(base, row);
      (row.tests.every((t) => t.flaky) ? flaky : failed).push(row);
    }
    const fixes = Array.isArray(run.fixes)
      ? run.fixes.filter((f) => f?.state === 'open' && (f.issue > 0 || f.card))
      : caseFixes(failed);
    const blocked = Boolean(run.waitStopped) || list(run.fixes).some((f) => f?.state === 'closed' && (f.issue > 0 || f.card));
    return { failed, flaky, fixes, blocked };
  }

  // fullrun() stores filed issue numbers on individual cases instead of a top-level fixes list.
  function caseFixes(rows) {
    const byKey = new Map();
    for (const row of rows) {
      for (const t of row.tests) {
        if (t.flaky || t.issueClosed || (!(t.issue > 0) && !t.card)) continue;
        const key = t.issue > 0 ? `issue:${t.issue}` : `card:${t.card}`;
        if (!byKey.has(key)) byKey.set(key, {
          ...(t.issue > 0 ? { issue: t.issue } : { card: t.card }),
          ...(t.ids?.length && !(t.issue > 0) ? { ids: [...t.ids] } : {}),
          state: 'open', files: [], fromCases: true,
        });
        const f = byKey.get(key);
        if (t.ids?.length && !(t.issue > 0)) f.ids = [...new Set([...(f.ids || []), ...t.ids])];
        if (!f.files.includes(row.file)) f.files.push(row.file);
      }
    }
    return [...byKey.values()];
  }

  function button(h, label, click) {
    const b = h('button', 'btn', label);
    b.type = 'button';
    b.addEventListener('click', click);
    return b;
  }

  function runKey(run) {
    return run ? [run.kind, run.version, run.since || run.ended, run.sha].filter(Boolean).join(':') : '';
  }

  function group(ctx, repo, rows, flaky, run, opts = {}) {
    const { h, chip, text } = ctx, box = h('section', 'failed-box'), head = h('div', 'failed-heading');
    const byTest = opts.unit === 'test';
    const total = byTest ? rows.reduce((sum, r) => sum + r.tests.filter((t) => t.flaky === flaky).length, 0) : rows.length;
    head.append(h('h3', null, flaky ? 'Flaky tests' : 'Failed tests'), chip(count(total, byTest ? 'test' : 'file'), flaky ? 'warn' : 'bad'));
    if (flaky || rows.every((r) => r.tests.every((t) => t.flaky || t.reran))) {
      head.append(h('span', 'failed-meta', flaky
        ? (opts.flakyNote || 'Failed once, then passed alone. It does not stop the release.')
        : 'Each failed, then failed again alone.'));
    }
    const files = h('div', 'failed-list');
    box.append(head, files);
    function fillFold(fold, { file, label, area, tests }) {
      const summary = fold.querySelector(':scope > summary') || h('summary');
      const body = fold.querySelector(':scope > .failed-body') || h('div', 'failed-body');
      fold.dataset.file = file;
      fold.dataset.verdict = flaky ? 'flaky' : 'failed';
      const sumParts = [h('code', null, label)];
      summary.title = file;
      if (area) sumParts.push(chip(area, 'quiet'));
      const n = tests.filter((t) => t.flaky === flaky).length;
      sumParts.push(chip(`${count(n, 'test')} ${flaky ? 'flaky' : n === 1 ? 'fails' : 'fail'}`, flaky ? 'warn' : 'bad'));
      ctx.patch(summary, sumParts);
      const bodyParts = [];
      for (const t of tests) {
        const item = h('div', 'failed-case');
        const head = h('div', 'failed-case-head');
        head.append(text.fill(h('b'), t.name));
        if (t.flaky && !flaky) head.append(chip('Flaky', 'warn'));
        if (t.issue > 0) {
          const link = ctx.issueLink({ issue: t.issue, url: opts.repoUrl ? `${opts.repoUrl}/issues/${t.issue}` : undefined }, repo);
          const tags = [t.reused ? 'reused' : '', t.issueClosed ? 'closed' : ''].filter(Boolean);
          const label = `Fix card #${t.issue}${tags.length ? ` (${tags.join(', ')})` : ''}`;
          link.classList.add('failed-fix-link');
          if (link.matches?.('a,button')) link.classList.add('push-sha');
          link.textContent = label;
          head.append(link);
        } else if (t.card) {
          const tags = [t.reused ? 'reused' : '', t.issueClosed ? 'closed' : ''].filter(Boolean);
          const label = `Fix card ${t.card}${tags.length ? ` (${tags.join(', ')})` : ''}`;
          head.append(h('span', 'failed-meta failed-fix-link', label));
        }
        item.append(head);
        if (t.why) item.append(text.fill(h('div', 'failed-meta'), t.why));
        bodyParts.push(item);
      }
      const actions = h('div', 'failed-actions');
      const kept = tests.filter((t) => typeof t.output === 'string' && t.output.trim());
      const output = kept.length
        ? ctx.output(kept.length === 1 ? kept[0].output : kept.map((t) => `${t.name}\n${t.output}`).join('\n\n'), null, 'Show output')
        : null;
      if (output) {
        output.querySelector('summary').classList.add('btn');
        actions.append(output);
      } else {
        const empty = h('details', 'output');
        empty.append(h('summary', 'btn', 'Show output'), text.fill(h('div', 'failed-meta'), 'No output was kept for this run.'));
        actions.append(empty);
      }
      actions.append(button(h, 'Open in Tests', () => {
        ctx.goTo('tests', { testFile: isFilePath(file) ? file : null, view: 'explorer', repo, project: repo, filter: null, fixfails: null });
        ctx.pickRepo(repo);
      }));
      bodyParts.push(actions);
      ctx.patch(body, bodyParts);
      if (!fold.contains(summary)) fold.append(summary);
      if (!fold.contains(body)) fold.append(body);
    }
    function foldOf(row, i) {
      const fold = h('details', 'failed-file');
      const def = !flaky && i === 0;
      fold.open = typeof opts.foldOpen === 'function' ? opts.foldOpen(row.file, def) : def;
      fillFold(fold, row);
      return fold;
    }
    let more = null;
    const into = () => (more && more.isConnected && more.previousElementSibling?.classList.contains('failed-list')
      ? more.previousElementSibling : files);
    const id = runKey(run);
    more = ctx.more(`failed:${repo}:${id ? `${id}:` : ''}${flaky ? 'flaky' : 'failed'}`, rows,
      (shown) => ctx.list(into(), shown.map((row, i) => ({ row, i })), (x) => x.row.file, (x) => foldOf(x.row, x.i), (fold, x) => fillFold(fold, x.row)),
      20);
    box.append(more);
    return box;
  }

  function action(ctx, rec, data, next, runButton) {
    const { h, text } = ctx, { fixes, failed, blocked } = data;
    const box = h('section', 'failed-box failed-next');
    const tests = failed.flatMap((row) => row.tests.filter((t) => !t.flaky));
    const n = tests.length;
    const fromCases = fixes.length > 0 && fixes.every((f) => f.fromCases);
    const uncoveredList = fromCases ? tests.filter((t) => !isCovered(t)) : [];
    const uncovered = uncoveredList.length;
    const hasUpdateFail = uncoveredList.some((t) => t.issue > 0 && t.noFixWhy);
    box.append(h('strong', null, !fixes.length
      ? `${count(n, 'test')} failed in the last full run, and no card fixes ${n === 1 ? 'it' : 'them'}.`
      : blocked ? 'Needs attention. Conveyor will not restart the suite by itself.'
        : hasUpdateFail ? 'Needs attention. Conveyor could not update all fix issues.'
          : uncovered > 0 ? `${count(n - uncovered, 'test')} covered by open fix cards; ${count(uncovered, 'test')} failed without one.`
            : 'Conveyor is fixing this. You do not have to do anything.'),
    text.fill(h('p', 'failed-meta'), next));
    if (!fixes.length || blocked || uncovered > 0) box.classList.add('failed-manual');
    if (!fixes.length) {
      if (runButton) box.append(runButton);
      return box;
    }
    const app = window.DASH_APP, cards = list(app.partData('belt')?.cards);
    const rows = h('div', 'failed-list');
    for (const f of fixes) {
      const c = cards.find((x) => x.repo === rec.repo && !x.landed &&
        (f.issue > 0 ? x.issue === f.issue : x.card === f.card || list(f.ids).includes(x.card)));
      const row = h('div', 'failed-fix'), step = c ? app.beltCard.doing(c, ctx) : 'Open';
      row.append(ctx.chip(Array.isArray(step) ? step[0] : step, 'info'),
        text.fill(h('strong'), c?.title || f.title || (f.issue ? `#${f.issue}` : f.card)));
      const meta = h('span', 'failed-meta');
      if (f.files?.length) meta.append(count(f.files.length, 'file'), ', ');
      if (c?.pickedAt) meta.append(ctx.since(c.pickedAt, ' so far', c.priorSec));
      else meta.append(c?.stepAt ? ctx.since(c.stepAt, ' in this step') : 'Start time not recorded');
      row.append(meta);
      if (c) row.append(button(h, 'Open card', (e) => app.beltCard.inspect(ctx, c, e.currentTarget)));
      else if (f.issue) {
        const baseUrl = rec.repoUrl || rec.url;
        const link = ctx.issueLink({ issue: f.issue, url: baseUrl ? `${baseUrl}/issues/${f.issue}` : undefined }, rec.repo);
        if (link.matches('a,button')) { link.classList.add('btn'); link.textContent = 'Open card'; }
        row.append(link);
      }
      rows.append(row);
    }
    box.append(rows);
    if (uncovered > 0 && runButton) box.append(runButton);
    return box;
  }

  window.DASH_APP.part('failed-tests', () => ({ groups, group, action, splitVerdict, fullRunNext }));
})();
