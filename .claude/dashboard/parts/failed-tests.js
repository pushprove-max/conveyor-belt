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

  function fullRunNext(behind, data) {
    const failedTests = data.failed.flatMap((r) => r.tests.filter((t) => !t.flaky));
    const uncovered = failedTests.filter((t) => !(t.issue > 0) || t.issueClosed);
    const fixReasons = [...new Set(uncovered.map((t) => t.noFixWhy).filter(Boolean)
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

  function reason(line, name, key) {
    const first = typeof line === 'string' ? line.split(/[\r\n]/, 1)[0].trim() : '';
    const { said } = window.DASH_APP.caseParts({ name, line: first });
    let s = said.replace(/^(?:not ok \d+ (?:- )?|✖ |FAIL \[[^\]]*\]:\s*)/, '');
    for (const label of [key, name]) {
      if (s.startsWith(label) && /^(?:$|[:\s(])/.test(s.slice(label.length))) {
        s = s.slice(label.length).replace(/^[:\s-]+/, '');
        break;
      }
    }
    s = s.replace(/^\(\d+(?:\.\d+)?\s*(?:ms|s)\)\s*:?\s*/, '')
      .replace(/\s+\(\d+(?:\.\d+)?\s*(?:ms|s)\)$/, '').trim();
    return Array.from(s).slice(0, 160).join('') || 'Failed with no message. Its output has the details.';
  }

  function groups(run) {
    const files = new Map(), judged = new Set(), late = new Set(list(run.timedout));
    const paths = new Set(list(run.files?.failed)), alone = list(run.alone);
    function add(c) {
      const key = typeof c === 'string' ? c : c?.case;
      if (typeof key !== 'string' || !key) return;
      const file = c.file || key.split(': ', 1)[0];
      const name = key.startsWith(file + ': ') ? key.slice(file.length + 2) : key;
      const id = file + ': ' + name;
      if (judged.has(id)) return;
      judged.add(id);
      if (!files.has(file)) files.set(file, { file, area: c.area, tests: [] });
      const flaky = c.verdict === 'flaky';
      const line = typeof c === 'object' ? c.line : '';
      const timed = late.has(key) || late.has(name);
      const issue = typeof c === 'object' && Number.isInteger(c.issue) && c.issue > 0 ? c.issue : null;
      const issueClosed = Boolean(issue && typeof c === 'object' && c.closed === true);
      const noFixWhy = typeof c === 'object' && c.verdict === 'fix' && !issue && typeof c.why === 'string' && c.why.trim() ? c.why.trim() : null;
      files.get(file).tests.push({ name, flaky, reran: c.verdict === 'failed' || c.verdict === 'fix',
        issue, issueClosed, noFixWhy,
        reused: typeof c === 'object' && c.reused === true,
        output: c.output, why: flaky && !line && !timed ? '' : reason(line || (timed ? 'Timed out' : ''), name, key) });
    }
    // suiteprog's progress marks can be bare case names, hashes or paths with colons.
    // Once the reruns have judgments, only those judgments pair a failure with its file.
    if (alone.length) alone.forEach(add);
    else for (const c of list(run.cases)) {
      if (typeof c !== 'string' || !paths.size || paths.has(c.split(': ', 1)[0])) add(c);
    }
    for (const file of paths) if (!files.has(file)) add(file);
    const failed = [], flaky = [], names = new Map();
    for (const row of files.values()) {
      const base = row.file.split('/').pop();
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
    const byIssue = new Map();
    for (const row of rows) {
      for (const t of row.tests) {
        if (t.flaky || !(t.issue > 0) || t.issueClosed) continue;
        if (!byIssue.has(t.issue)) byIssue.set(t.issue, { issue: t.issue, state: 'open', files: [], fromCases: true });
        const f = byIssue.get(t.issue);
        if (!f.files.includes(row.file)) f.files.push(row.file);
      }
    }
    return [...byIssue.values()];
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
      }
      actions.append(button(h, 'Open in Tests', () => {
        ctx.goTo('tests', { testFile: file, view: 'explorer', repo, project: repo, filter: null, fixfails: null });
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
    const uncovered = fromCases ? tests.filter((t) => !(t.issue > 0) || t.issueClosed).length : 0;
    box.append(h('strong', null, !fixes.length
      ? `${count(n, 'test')} failed in the last full run, and no card fixes ${n === 1 ? 'it' : 'them'}.`
      : blocked ? 'Needs attention. Conveyor will not restart the suite by itself.'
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
