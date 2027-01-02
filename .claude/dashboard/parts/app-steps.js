// SPDX-License-Identifier: Apache-2.0
// What a card's lint and test steps say under their bar (app-track.js stepSaid), a model step's model, effort and cost
// pills and a Test step's Hidden tests pill in its row (metaPills), and what a failed test run says in
// Needs you (failureShort): a row a lint command and a row a failing test file, a failed one a closed fold that opens
// to its labelled parts (labelledPart, app-text.js). Part of app.js, which hands it `app` (its names, and its state
// through getters and setters) as it loads (DASH_APP.core); boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, chip, codeEl, fill, h, labelledPart, money, num, tip, tokCount, tokenSum, took;
  const bindNames = () => ({ chip, codeEl, fill, h, labelledPart, money, num, tip, tokCount, tokenSum, took } = app);
  // The pills of step s (track.py records: model, effort, usd, tokens, cli; none on a step with no model or from an
  // older snapshot), as data, in order: [{ cls, said, code }] for the model (its id without a leading claude-, coloured
  // by its CLI), [{ cls, said, text }] for the effort (coloured by its level), [{ cls, said, usd, soFar }] for the cost,
  // [{ cls, said, tokens, soFar }] for the tokens (omitted when card.noTokens is true). [] for a step with no model. A
  // finished step's cost and tokens are its own. The running step's are the card's less the finished ones that total
  // counts, both the snapshot's (card: { usd, done, tokens, doneTokens, reading }, the belt card's usd, done.usd,
  // tokens, done.tokens and reading, snapbelt.py), never below 0; none when either is not a number, and no token pill
  // when reading is false or the card's tokens do not exceed the finished ones (no usage read for the step yet).
  const CLI_SAID = { claude: 'Claude Code', codex: 'Codex', gemini: 'Gemini', opencode: 'OpenCode', antigravity: 'Antigravity' };
  const EFF = { low: 'low', medium: 'medium', high: 'high', xhigh: 'max', max: 'max' };
  function stepPills(s, card) {
    if (!s || typeof s.model !== 'string' || !s.model) return [];
    const cli = Object.hasOwn(CLI_SAID, s.cli) ? s.cli : null, { usd, done, tokens, doneTokens, noTokens, reading } = card || {};
    const out = [{ cls: `tl-model ${cli ? `cli-${cli}` : 'chip-quiet'}`, said: `Model: ${s.model}${cli ? ` (${CLI_SAID[cli]})` : ''}`, code: s.model.replace(/^claude-/, '') }];
    if (typeof s.effort === 'string' && s.effort) out.push({ cls: `tl-effort ${Object.hasOwn(EFF, s.effort) ? `eff-${EFF[s.effort]}` : 'chip-quiet'}`, said: `Effort: ${s.effort}`, text: s.effort });
    const cost = s.state !== 'now' ? (num(s.usd) ? { usd: s.usd, soFar: false } : null) : num(usd) && num(done) ? { usd: Math.max(0, usd - done), soFar: true } : null;
    if (cost) out.push({ cls: 'tl-cost', said: 'Cost of this step', ...cost });
    if (!noTokens) {
      const tok = reading !== false ? tokenSum(tokens) : null, doneTok = tokenSum(doneTokens);
      const toks = s.state !== 'now' ? (num(s.tokens) ? { tokens: s.tokens, soFar: false } : null)
        : tok !== null && doneTok !== null && tok > doneTok ? { tokens: tok - doneTok, soFar: true } : null;
      if (toks) out.push({ cls: 'tl-tokens', said: 'Tokens of this step', ...toks });
    }
    const rv = window.RULES_ACCOUNTS_RULES?.rolloverView?.(s, money);
    if (rv && rv.single) {
      out.push({ cls: `tl-acct ${rv.chipCls}`, said: `Account: ${rv.text}`, text: rv.text });
    }
    return out;
  }
  // The Hidden tests pill of a Test step's row, as data: of the last of its parts ps with a hidden run (track.py lmore:
  // {commit, patchId, files: [{path, says, rc, seconds}], pass, seen}), { cls, said, text }: "Hidden tests <passed> of
  // <files>" (passed: exit 0), its tip (said, a list of lines: tip() draws each line's code spans as code, on its own)
  // each file's result and says (its path on a record from before says was kept), then the notes that apply up to the
  // card's next hidden run in all (the card's steps, in order): the run's seen or a later blocked line's hiddenSeen, and
  // a later landed line's landedDiffers. null for a step with no hidden run.
  const HIDDEN_SEEN = 'the builder read the hidden files', HIDDEN_DIFFERS = 'the landed change differs from the checked one';
  const hiddenOf = (s) => (s && s.hidden && typeof s.hidden === 'object' && Array.isArray(s.hidden.files) ? s.hidden : null);
  function hiddenPill(ps, all) {
    const p = [...(Array.isArray(ps) ? ps : [])].reverse().find(hiddenOf);
    if (!p) return null;
    const files = p.hidden.files.filter((f) => f && typeof f === 'object'), steps = Array.isArray(all) ? all : [];
    const i = steps.indexOf(p), end = steps.findIndex((s, j) => j > i && hiddenOf(s));
    const after = i < 0 ? [] : steps.slice(i + 1, end < 0 ? undefined : end);
    const lines = files.map((f) => `${f.rc === 0 ? 'Passed' : 'Failed'}: ${typeof f.says === 'string' && f.says ? f.says : String(f.path)}`);
    if (p.hidden.seen === true || after.some((s) => s && s.hiddenSeen === true)) lines.push(HIDDEN_SEEN);
    if (after.some((s) => s && s.landedDiffers === true)) lines.push(HIDDEN_DIFFERS);
    const passed = files.filter((f) => f.rc === 0).length;
    return { cls: `tl-hidden ${passed === files.length ? 'chip-ok' : 'chip-bad'}`, said: lines, text: `Hidden tests ${passed} of ${files.length}` };
  }
  // Bar b's pills (stepPills, of its step that ran a model, then hiddenPill) drawn in its row's tl-meta. card: as
  // stepPills reads it; all: the card's steps, as hiddenPill reads them.
  function metaPills(b, card, all) {
    const meta = h('span', 'tl-meta'), hp = hiddenPill(b.parts, all);
    for (const p of [...stepPills(b.parts.find((x) => typeof x.model === 'string' && x.model), card), ...(hp ? [hp] : [])]) {
      const el = h('span', `chip ${p.cls}`);
      el.append(p.code !== undefined ? h('code', null, p.code) : p.text !== undefined ? p.text
        : p.tokens !== undefined ? `${tokCount(p.tokens)} tokens${p.soFar ? ' so far' : ''}` : `${money(p.usd)}${p.soFar ? ' so far' : ''}`);
      meta.append(tip(el, p.said));
    }
    return meta;
  }
  // The line that sums up a failed test run: of the files run (an "of" of 0 is a run of no test files, as when the
  // project's checks failed before any ran: it is no total to say), n failed, and the timeout when there is one.
  function testSum(total, n, t) {
    const of = num(total) && total > 0 ? total : 0;
    const failed = `${n}${of ? ` of ${of}` : ''} test ${(of || n) === 1 ? 'file' : 'files'} failed`;
    if (!t) return failed;
    const after = num(t.sec) ? ` after ${t.sec < 60 ? took(t.sec) : `${Math.round(t.sec / 60)} min`}` : '';
    return `Timed out${after}${typeof t.file === 'string' && t.file ? ` in ${t.file}` : ''}${n ? ` · ${failed}` : ''}`;
  }
  // What a failed test run says went wrong (the record's failures: {of, files: [{file, cases: [{name, line, expected,
  // actual}], at, fail, sec}], timeout: null | {sec, file}, ownLimit: [file]}): one line that sums it up ("2 of 41
  // test files failed", or that it timed out and in which file), then a row a failing file with its failing cases, each on a line of its own with its first failure
  // line. Never a passing file or case. null when the record names no failing file and no timeout. brief: the line that
  // sums it up, then only the first failing file with its first failing case (Needs you, failureShort). fold: a step's
  // key and the card's drawn timeline ({step, mine}, stepSaid): each file is a row that opens to its parts (testFile).
  function testFails(f, brief, fold) {
    if (!f || typeof f !== 'object') return null;
    const failed = (Array.isArray(f.files) ? f.files : []).filter((x) => x && typeof x.file === 'string' && Array.isArray(x.cases));
    // A file its own time limit stopped (ownLimit: fileeach() logs it `-- timeout`, not `-- FAIL`, so it is in no
    // failed file) is a row too, after the failed files, each once.
    const limited = new Set((Array.isArray(f.ownLimit) ? f.ownLimit : []).filter((x) => typeof x === 'string' && x));
    const files = [...failed, ...[...limited].filter((x) => !failed.some((y) => y.file === x)).map((file) => ({ file, cases: [] }))];
    const t = f.timeout && typeof f.timeout === 'object' ? f.timeout : null;
    if ((!files.length && !t) || (f.of === 0 && !t)) return null;
    const box = h('div', 'test-fails'), rows = h('ul', 'test-files');
    box.append(h('p', 'test-sum', testSum(f.of, files.length, t)));
    (brief ? files.slice(0, 1) : files).forEach((x) => {
      const named = x.cases.filter((c) => c && typeof c.name === 'string');
      const late = (t && t.file === x.file) || limited.has(x.file);
      if (fold) { rows.append(testFile(x, named, late, fold)); return; }
      const row = h('li', 'test-file'), cases = h('ul', 'test-cases');
      named.slice(0, brief ? 1 : Infinity).forEach((c) => {
        const li = h('li', 'test-case');
        li.append(h('span', 'test-case-name', c.name), h('span', 'test-case-line', caseLine(c)));
        cases.append(li);
      });
      row.append(h('span', 'test-file-name', x.file || 'Test file not named'), ...(limited.has(x.file) ? [chip('Timed out', 'bad')] : []), cases);
      // A file that failed with no case named (a Python test file, a shell file's `FAIL: ` line): its first failure line
      // and the first place its failure names (testfails()).
      if (!cases.children.length) [x.fail, x.at].filter((s) => typeof s === 'string' && s).forEach((s) => row.append(h('span', 'test-case-line', s)));
      rows.append(row);
    });
    if (files.length) box.append(rows);
    const notRun = (Array.isArray(f.notRun) ? f.notRun : []).filter((x) => typeof x === 'string'); // a run that stopped at its first failure (testfails())
    if (notRun.length) box.append(h('p', 'test-notrun', `Not run, as the run stopped at its first failure: ${notRun.join(', ')}`));
    return box;
  }
  // An Expected or Got value: a code span, a code block when it has lines (node's TAP reporter prints an array or an
  // object a key a line: testfails()), and an "Empty" chip for an empty one (an empty array or object).
  const value = (v) => (v === '' ? chip('Empty', 'quiet') : h('code', v.includes('\n') ? 'finding-code' : 'why-code', v));
  // A case's first failure line without the runner's "FAIL [<case>]: " before it.
  const caseLine = (c) => { const line = typeof c.line === 'string' ? c.line : '', own = `FAIL [${c.name}]: `; return line.startsWith(own) ? line.slice(own.length) : line; };
  // failat.sh appends the source location and code to the end of the failure.
  function caseParts(c) {
    const whole = caseLine(c), at = /^([\s\S]*?) \(at ([^()\s]+:\d+(?::[\s\S]*)?)\)$/.exec(whole);
    return { said: at ? at[1] : whole, place: at?.[2] };
  }
  window.DASH_APP.caseParts = caseParts;
  // A failing test file's row in a step (testFails' fold): its name as a code span, a result chip ("Timed out" for the
  // file the run's timeout names and a file its own limit stopped: late, else "Failed") and its time when the record
  // gives one (sec). It is a closed fold:
  // opened, each named case has the labelled parts Case, Expected and Got (a TAP case's expected and actual, else when
  // its line says "expected <x>, got <y>") and Output, one list item a line (its failure line, then the place it failed
  // at, " (at <place>)" of atsource()); a file with no case named has Output with its first `FAIL: ` line (fail) and its
  // place (at). A file with nothing to open is the row alone.
  // The fold stays open through a redraw of the same step.
  function testFile(x, named, late, { step, mine }) {
    const key = `${step}:${x.file}`, row = h('li', 'test-file');
    const head = h('span', 'test-file-head'), name = h('code', 'why-code test-file-name', x.file || 'Test file not named');
    head.append(name, chip(late ? 'Timed out' : 'Failed', 'bad'), h('span', 'test-file-sec', num(x.sec) ? took(x.sec) : ''));
    const parts = named.map((c) => {
      const box = h('div', 'finding-parts test-case-parts'), { said, place } = caseParts(c);
      const eg = /\bexpected:?\s+([\s\S]+?),?\s+(?:but\s+)?got:?\s+([\s\S]+)$/i.exec(said);
      // A TAP case's own values (testfails(): its block's expected and actual) win over those its line says.
      const want = typeof c.expected === 'string' ? c.expected : eg ? eg[1] : null, got = typeof c.actual === 'string' ? c.actual : eg ? eg[2] : null;
      box.dataset.case = c.name;
      labelledPart(box, 'Case', h('code', 'why-code test-case-name', c.name));
      if (want !== null) labelledPart(box, 'Expected', value(want));
      if (got !== null) labelledPart(box, 'Got', value(got));
      labelledPart(box, 'Output', lines([...said.split('\n'), ...(place ? [`at ${place}`] : [])]));
      return box;
    });
    const own = named.length ? [] : [x.fail, x.at].filter((s) => typeof s === 'string' && s.trim());
    if (own.length) {
      const box = h('div', 'finding-parts test-case-parts');
      labelledPart(box, 'Output', lines(own));
      parts.push(box);
    }
    if (!parts.length) { row.append(head); return row; }
    const det = h('details', 'test-file-fold'), sum = h('summary', 'test-file-sum');
    const old = mine ? Array.from(mine.querySelectorAll('details.test-file-fold')).find((d) => d.dataset.file === key) : null;
    det.dataset.file = key;
    det.open = Boolean(old && old.open);
    sum.append(head);
    det.append(sum, ...parts);
    row.append(det);
    return row;
  }
  // Text lines as a list, one item a line; an empty line is no item. Backticked code shows as code (fill).
  function lines(all) {
    const ul = h('ul', 'step-output');
    all.filter((s) => s.trim()).forEach((s) => ul.append(fill(h('li', 'step-output-line'), s, '', new Set(), 'step-output')));
    return ul;
  }
  // A lint command's short name for its row: the script's file name (`bash .conveyor/lint-shell.sh {files}` is
  // lint-shell.sh), the size check as "Size, limit <n> lines" (n is the run's own limit), and for an inline command
  // its first program after a `command -v <tool> ... || { ...; }` or `[ -x <tool> ] || { ...; }` guard (ruff, eslint). The whole command is on the name's hover and focus.
  function lintName(run) {
    if (/^size, limit \d+ lines$/.test(run)) return `Size${run.slice(4)}`;
    const words = run.replace(/^(?:command -v \S+|\[ [^\]]*\])[^{]*\|\|\s*\{[^}]*\}\s*;\s*/, '').split(/\s+/).filter(Boolean);
    const lead = words[0] ? words[0].split('/').pop() : '';
    const arg = /^(bash|sh|python3?|node)$/.test(lead) ? words.slice(1).find((w) => !w.startsWith('-')) : null;
    return (arg ? arg.split('/').pop() : lead) || run;
  }
  const LINT_RESULT = { pass: ['Pass', 'ok'], 'no files': ['No files', 'quiet'], error: ['Error', 'bad'] };
  // A lint command's result chip: a count of 0 (findings on lines the change did not touch) passes the step, quiet;
  // a count above 0, or no count, is red.
  const lintChip = (c) => (c.result === 'findings' ? [`Findings: ${num(c.findings) ? c.findings : 0} of this change`, c.findings === 0 ? 'quiet' : 'bad']
    : LINT_RESULT[c.result] || (c.result.startsWith('skipped: ') ? [`Skipped: ${c.result.slice(9)}`, 'warn'] : [c.result, 'quiet']));
  function lintChips(c) {
    const chips = [lintChip(c)];
    if (num(c.corrected)) chips.push([`Corrected ${c.corrected}`, 'quiet']);
    return chips;
  }
  function lintOutput(c) {
    const found = (Array.isArray(c.reported) ? c.reported : []).filter((f) => f && typeof f.text === 'string');
    if (typeof c.why === 'string' && c.why) found.push({ text: c.why });
    return found;
  }
  // A lint step's commands (the record's lint: [{n, run, result, sec, findings, corrected, reported: [{file, line, text}], why}]):
  // one closed fold whose summary counts them ("5 lint commands · 3 pass · 2 with no file or no finding of this
  // change"). Opened, a row a command: its short name, result, correction count and time; a failed command (a red
  // chip: an error, or findings of this change) comes first. A failed command's row is a closed fold that opens to the
  // labelled parts Command (a code block), Output (each finding, then the reason a check or fix failed) and Files
  // (the files its findings name); any other row has "Show command", which opens the command as a code block. The
  // whole command is on the name's hover and focus too. step and mine: the step's key and the card's drawn timeline,
  // to keep each fold open through a redraw. null when the record has no command, and the step shows its reason.
  function lintRows(cmds, step, mine) {
    const ran = (Array.isArray(cmds) ? cmds : []).filter((c) => c && typeof c === 'object' && typeof c.run === 'string' && typeof c.result === 'string');
    if (!ran.length) return null;
    const failed = (c) => lintChip(c)[1] === 'bad';
    const pass = ran.filter((c) => c.result === 'pass').length;
    const quiet = ran.filter((c) => c.result === 'no files' || (c.result === 'findings' && c.findings === 0)).length;
    const was = (sel, k, key) => (mine ? Array.from(mine.querySelectorAll(sel)).find((x) => x.dataset[k] === key) : null);
    const fold = h('details', 'lint-fold'), list = h('ul', 'lint-cmds'), old = was('details.lint-fold', 'step', step);
    fold.dataset.step = step;
    fold.open = Boolean(old && old.open);
    fold.append(h('summary', 'lint-sum', `${ran.length} lint ${ran.length === 1 ? 'command' : 'commands'} · ${pass} pass · ${quiet} with no file or no finding of this change`), list);
    ran.filter(failed).concat(ran.filter((c) => !failed(c))).forEach((c) => {
      const key = `${step}:${c.n}`, row = h('li', 'lint-cmd'), head = h('span', 'lint-cmd-head'), word = h('span', 'lint-cmd-word', lintName(c.run));
      word.tabIndex = 0;
      tip(word, c.run);
      const result = h('span', 'lint-cmd-result');
      lintChips(c).forEach(([label, kind]) => result.append(chip(label, kind)));
      head.append(word, result, h('span', 'lint-cmd-sec', num(c.sec) ? took(c.sec) : ''));
      const det = h('details', failed(c) ? 'lint-cmd-fold' : 'lint-cmd-show'), prior = was(`details.${det.className}`, 'cmd', key);
      det.dataset.cmd = key;
      det.open = Boolean(prior && prior.open);
      if (failed(c)) {
        const sum = h('summary', 'lint-cmd-sum');
        sum.append(head);
        det.append(sum, lintParts(c));
        row.classList.add('is-failed');
        row.append(det);
      } else {
        det.append(h('summary', null, 'Show command'), h('code', 'finding-code', c.run));
        row.append(head, det);
      }
      list.append(row);
    });
    return fold;
  }
  // A failed lint command's labelled parts (lintRows): Command, Output (a line a finding, its place first, and an
  // explanation if the check or fix failed), and Files (each file its findings name, once, as a code span) when they name one.
  function lintParts(c) {
    const box = h('div', 'finding-parts lint-parts');
    labelledPart(box, 'Command', h('code', 'finding-code', c.run));
    const found = lintOutput(c);
    const items = h('ul', 'lint-found');
    found.forEach((f) => {
      const li = h('li', 'lint-finding');
      const at = `${typeof f.file === 'string' ? f.file : ''}${num(f.line) ? `:${f.line}` : ''}`;
      if (at) li.append(codeEl('', at, new Set(), 'lint-finding-at').el);
      li.append(fill(h('span', 'lint-finding-text'), f.text, '', new Set(), 'lint-finding'));
      items.append(li);
    });
    if (found.length) labelledPart(box, 'Output', items);
    const files = [...new Set(found.map((f) => f.file).filter((f) => typeof f === 'string' && f))];
    if (files.length) {
      const ul = h('ul', 'lint-files');
      files.forEach((f) => { const li = h('li'); li.append(h('code', 'why-code', f)); ul.append(li); });
      labelledPart(box, 'Files', ul);
    }
    return box;
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    return { testFails, lintRows, lintChips, lintOutput, metaPills, stepPills, hiddenPill };
  });
})();
