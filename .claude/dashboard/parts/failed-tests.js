// SPDX-License-Identifier: Apache-2.0
// Release keeps the first run's case names in cases and the judgments in alone.
// A full test keeps the judgments in cases. Neither needs the run's log.
(() => {
  'use strict';
  const list = (a) => Array.isArray(a) ? a : [];
  const count = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;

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
      files.get(file).tests.push({ name, flaky: c.verdict === 'flaky', reran: c.verdict === 'failed' || c.verdict === 'fix',
        output: c.output, why: reason(c.line || (late.has(key) || late.has(name) ? 'Timed out' : ''), name, key) });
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
    const fixes = list(run.fixes).filter((f) => f?.state === 'open' && (f.issue > 0 || f.card));
    const blocked = Boolean(run.waitStopped) || list(run.fixes).some((f) => f?.state === 'closed' && (f.issue > 0 || f.card));
    return { failed, flaky, fixes, blocked };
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

  function group(ctx, repo, rows, flaky, run) {
    const { h, chip, text } = ctx, box = h('section', 'failed-box'), head = h('div', 'failed-heading');
    head.append(h('h3', null, flaky ? 'Flaky tests' : 'Failed tests'), chip(count(rows.length, 'file'), flaky ? 'warn' : 'bad'));
    if (flaky || rows.every((r) => r.tests.every((t) => t.flaky || t.reran))) {
      head.append(h('span', 'failed-meta', flaky ? 'Failed once, then passed alone. It does not stop the release.' : 'Each failed, then failed again alone.'));
    }
    const files = h('div', 'failed-list');
    box.append(head, files);
    function foldOf({ file, label, area, tests }, i) {
      const fold = h('details', 'failed-file'), summary = h('summary'), body = h('div', 'failed-body');
      fold.dataset.file = file;
      fold.open = !flaky && i === 0;
      summary.append(h('code', null, label));
      summary.title = file;
      if (area) summary.append(chip(area, 'quiet'));
      const n = tests.filter((t) => t.flaky === flaky).length;
      summary.append(chip(`${count(n, 'test')} ${flaky ? 'flaky' : n === 1 ? 'fails' : 'fail'}`, flaky ? 'warn' : 'bad'));
      const actions = h('div', 'failed-actions');
      for (const t of tests) {
        const item = h('div', 'failed-case');
        item.append(text.fill(h('b'), t.name), text.fill(h('div', 'failed-meta'), t.why));
        if (t.flaky && !flaky) item.append(chip('Flaky', 'warn'));
        body.append(item);
      }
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
      body.append(actions);
      fold.append(summary, body);
      return fold;
    }
    let more = null;
    const into = () => (more && more.isConnected && more.previousElementSibling?.classList.contains('failed-list')
      ? more.previousElementSibling : files);
    const id = runKey(run);
    more = ctx.more(`failed:${repo}:${id ? `${id}:` : ''}${flaky ? 'flaky' : 'failed'}`, rows,
      (shown) => ctx.list(into(), shown.map((row, i) => ({ row, i })), (x) => x.row.file, (x) => foldOf(x.row, x.i)),
      20);
    box.append(more);
    return box;
  }

  function action(ctx, rec, data, next, runButton) {
    const { h, text } = ctx, { fixes, failed, blocked } = data;
    const box = h('section', 'failed-box failed-next');
    const n = failed.reduce((sum, row) => sum + row.tests.filter((t) => !t.flaky).length, 0);
    box.append(h('strong', null, !fixes.length
      ? `${count(n, 'test')} failed in the last full run, and no card fixes ${n === 1 ? 'it' : 'them'}.`
      : blocked ? 'Needs attention. Conveyor will not restart the suite by itself.'
        : 'Conveyor is fixing this. You do not have to do anything.'),
    text.fill(h('p', 'failed-meta'), next));
    if (!fixes.length || blocked) box.classList.add('failed-manual');
    if (!fixes.length) {
      box.append(runButton);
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
        const link = ctx.issueLink({ issue: f.issue, url: rec.url && `${rec.url}/issues/${f.issue}` }, rec.repo);
        if (link.matches('a,button')) { link.classList.add('btn'); link.textContent = 'Open card'; }
        row.append(link);
      }
      rows.append(row);
    }
    box.append(rows);
    return box;
  }

  window.DASH_APP.part('failed-tests', () => ({ groups, group, action }));
})();
