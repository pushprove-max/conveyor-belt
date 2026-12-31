// SPDX-License-Identifier: Apache-2.0
// The Tests page's Suite reset view (#3006): the move of a project's test suite to the Card Spine and the Release Tier,
// as `conveyor.sh tests reset` does it. Part of panels/tests.js, which asks for it by name (DASH_APP.use) and gives it
// what it uses; boot.js loads it before the panels. parts/tests-rows.js draws it on the view Suite reset alone
// (parts/ct-shell-rules.js TESTS_PARTS).
// It reads the snapshot's tests.reset (pylib/snapshot/testsreset.py: the report `tests reset report --board` writes,
// commands/tests-reset.sh resetboard()): each tracked test file with its class, runs, failures, cards and the test files
// that load it (loadedBy), the plan file, and the runs the report needs. Each open of the view asks the host for a new
// report (POST control {action: tests-reset, args: [report]}). Four tiles count the
// classes; a press on one filters the list, 50 at a time (ctx.more). Each file has a three-way switch, Spine, Keep and
// Remove; Remove is off, with its reason, for a file that a kept test file loads. Under the tiles, the replay of
// `tests reset replay` (the report's replay) gives the past bugs this plan would miss and lists them with their test
// files, each with the same switch; with no replay, the command. Save plan posts the four lists
// (tests-reset [plan, <plan json>]: `tests reset save`, which writes the plan file `tests reset plan` writes). Review
// and apply is off, with its reason, until the switches are the plan file's and that plan is committed on main
// (reviewWhy()), as the apply reads the plan as committed on main. It
// says what the apply does; its second press posts tests-reset [apply, --plan, <the report's committedId>]
// (`tests reset apply --plan <id>`, which refuses a plan committed on main after the report), then the view
// shows the branch, the files removed and each line that still names a removed file, or the engine's refusal. With
// fewer whole-suite runs on record than the report needs, the view shows the reason and no plan.
// The rules (the tiles, a file's state in the plan, Remove's guard, the totals, the apply's answer) are data functions
// with no page: dashboard-logic.tests-reset.test.mjs tests them.
(function () {
  'use strict';
  const LISTS = ['spine', 'keep', 'remove', 'undecided'];
  // The tiles: key, label, the classes of `tests reset report` each counts. A file of too few runs goes to undecided,
  // as `tests reset plan` puts it, so it counts with no run on record.
  const TILES = [['spine', 'Spine candidates', ['spine candidate']], ['release', 'Release Tier', ['release tier']],
    ['never', 'Never failed', ['never failed']], ['none', 'No run on record', ['no run on record', 'too few runs']]];
  // The switch's state of a file with no plan file, by its class: what `tests reset plan` gives it, but the plan's
  // cap on the Spine's files, which the owner sets here.
  const BY_CLASS = { 'spine candidate': 'spine', 'release tier': 'keep', 'never failed': 'remove' };
  const str = (v) => typeof v === 'string';
  const numOr = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const strs = (v) => (Array.isArray(v) ? v.filter(str) : []);
  const isObj = (v) => !!v && typeof v === 'object' && !Array.isArray(v);
  const plural = (n, w) => `${n} ${w}${n === 1 ? '' : 's'}`;

  // The report of tests t (t.reset), checked: {at, whole, need, few, days, tag, branch, file, rows, plan, committed,
  // committedId}, each row {file, class, med, runs, fails, cards, last, loadedBy}; plan null unless it is the four lists
  // of paths; committed (the plan as committed on main) the same, and null too with no blob id (committedId), which
  // the apply sends so that it refuses a plan that main changed after this report. null when t has no report, or one
  // of another shape.
  function resetOf(t) {
    const r = isObj(t) && isObj(t.reset) ? t.reset : null;
    if (!r || !Array.isArray(r.rows) || numOr(r.whole) === null || numOr(r.need) === null) return null;
    const rows = r.rows.filter((x) => isObj(x) && str(x.file) && str(x.class)).map((x) => ({ file: x.file, class: x.class,
      med: numOr(x.med), runs: numOr(x.runs) || 0, fails: numOr(x.fails) || 0, cards: numOr(x.cards) || 0, last: str(x.last) ? x.last : null,
      loadedBy: strs(x.loadedBy) }));
    const lists = (x) => (isObj(x) && LISTS.every((k) => Array.isArray(x[k])) ? Object.fromEntries(LISTS.map((k) => [k, strs(x[k])])) : null);
    const id = str(r.committedId) && /^[0-9a-f]{40}([0-9a-f]{24})?$/.test(r.committedId) ? r.committedId : null;
    return { at: str(r.at) ? r.at : null, whole: r.whole, need: r.need, few: str(r.few) ? r.few : 'not enough runs on record to judge the test files', days: numOr(r.days),
      tag: str(r.tag) ? r.tag : null, branch: str(r.branch) ? r.branch : null, file: str(r.file) ? r.file : null, rows, plan: lists(r.plan),
      committed: id ? lists(r.committed) : null, committedId: id, replay: replayOf(r.replay) };
  }
  // The replay of the report (`tests reset replay`'s file, as resetboard() passes it on): {head, plan (main's commit
  // and the plan's blob id it ran on, null when not text: they tell one replay from the next), commits: [{sha, subject,
  // class, failing: [{file, list}]}]}; null with no replay or one of another shape.
  function replayOf(v) {
    if (!isObj(v) || !Array.isArray(v.commits)) return null;
    const commits = v.commits.filter((c) => isObj(c) && str(c.sha) && str(c.subject) && str(c.class) && Array.isArray(c.failing))
      .map((c) => ({ sha: c.sha, subject: c.subject, class: c.class,
        failing: c.failing.filter((x) => isObj(x) && str(x.file)).map((x) => ({ file: x.file, list: str(x.list) ? x.list : null })) }));
    return { head: str(v.head) ? v.head : null, plan: str(v.plan) ? v.plan : null, commits };
  }
  // The past bugs of replay rp against draft d (draftOf()) of the report's rows: {n (the bugs this plan would miss: each
  // failing file of the bug on Remove, or in no row, as main no longer has it, though the plan may keep it), m (the
  // commits replayed), bugs: [{sha, subject, files, missed}] (the bugs the replay found missed, that the draft now
  // misses, or whose sha is in shown (the bugs listed before: a row does not go from under the switch pressed in it), in
  // the replay's order)}.
  function missedOf(rp, d, rows, shown = new Set()) {
    const have = new Set(rows.map((r) => r.file));
    const now = (c) => c.failing.length > 0 && c.failing.every((x) => !have.has(x.file) || d.state.get(x.file) === 'remove');
    const bugs = rp.commits.filter((c) => c.class === 'missed' || now(c) || shown.has(c.sha))
      .map((c) => ({ sha: c.sha, subject: c.subject, files: c.failing.map((x) => x.file), missed: now(c) }));
    return { n: bugs.filter((b) => b.missed).length, m: rp.commits.length, bugs };
  }
  // The bugs listed before that count for replay rp: {key (rp's head, plan and commits), shas (was.shas when was, the
  // last {key, shas}, is of the same replay; none for a new replay, which lists its own bugs alone)}.
  function shownOf(was, rp) {
    const key = JSON.stringify(rp);
    return { key, shas: isObj(was) && was.key === key && was.shas instanceof Set ? was.shas : new Set() };
  }
  // The tiles of rows: [{key, label, rows, sec (the sum of their medians, null with none)}], in TILES' order.
  function tilesOf(rows) {
    return TILES.map(([key, label, cs]) => {
      const of = rows.filter((r) => cs.includes(r.class)), secs = of.map((r) => r.med).filter((x) => x !== null);
      return { key, label, rows: of, sec: secs.length ? secs.reduce((a, b) => a + b, 0) : null };
    });
  }
  // The plan the view shows: the plan file's lists (or each file's class with none), with picks (Map file -> spine |
  // keep | remove) over them. A file in no list of the plan takes its class's. A file to remove that a kept test file
  // loads (a loader not in remove, its loadedBy) is kept, as `tests reset save` refuses it: {lists (the four lists, the
  // plan's other paths, such as a helper in keep, as they were), state (Map file -> its list), blocked (Map file -> the
  // kept test files that load it, for each file that one loads)}.
  function draftOf(rows, plan, picks) {
    const state = new Map(), byFile = new Map(rows.map((r) => [r.file, r]));
    if (plan) LISTS.forEach((k) => plan[k].forEach((f) => { if (!state.has(f)) state.set(f, k); }));
    rows.forEach((r) => {
      if (picks && picks.has(r.file)) state.set(r.file, picks.get(r.file));
      else if (!state.has(r.file)) state.set(r.file, BY_CLASS[r.class] || 'undecided');
    });
    // A file kept for a loader can make another loader kept: again until nothing moves.
    let blocked = new Map();
    for (let moved = true; moved;) {
      moved = false;
      blocked = new Map();
      rows.forEach((r) => {
        const by = r.loadedBy.filter((l) => byFile.has(l) && state.get(l) !== 'remove');
        if (!by.length) return;
        blocked.set(r.file, by);
        if (state.get(r.file) === 'remove') { state.set(r.file, 'keep'); moved = true; }
      });
    }
    const lists = Object.fromEntries(LISTS.map((k) => [k, []]));
    state.forEach((k, f) => lists[k].push(f));
    return { lists, state, blocked };
  }
  // Freeze the locks at the time of the click, even when the same click removes a loader.
  function bulkTargets(rows, draft, key) {
    return key === 'remove' ? rows.filter((r) => !draft.blocked.has(r.file)) : rows;
  }
  // The totals of draft d over rows: spine (files), sec (their medians' sum), keep (keep and undecided), remove, and
  // share (remove of all the test files, a whole percent).
  function totalsOf(d, rows) {
    const n = (k) => rows.filter((r) => d.state.get(r.file) === k).length;
    const sec = rows.filter((r) => d.state.get(r.file) === 'spine' && r.med !== null).reduce((a, r) => a + r.med, 0);
    const remove = n('remove');
    return { spine: n('spine'), sec, keep: n('keep') + n('undecided'), remove, share: rows.length ? Math.round((remove / rows.length) * 100) : 0 };
  }
  // The answer of `tests reset apply` (commands/tests-reset.sh resetapply()): {branch, removed, lines (each line of the
  // branch that still names a removed file)}; null for an answer with no line "made the branch <branch>: <n> test
  // file(s) removed".
  function applyOf(text) {
    const ls = String(text).split('\n'), made = ls.map((l) => /^conveyor: tests reset apply: made the branch (\S+): (\d+) test file\(s\) removed/.exec(l)).find(Boolean);
    if (!made) return null;
    const at = ls.findIndex((l) => /^Lines of the branch that still name a removed file \(\d+\)/.test(l));
    const lines = at < 0 ? [] : ls.slice(at + 1).filter((l) => l !== '' && !l.startsWith('conveyor: ') && !l.startsWith('The two tiers expect'));
    return { branch: made[1], removed: Number(made[2]), lines };
  }
  // Whether draft d is not the plan file: no plan file, or a list of d's that is not the file's list of that name (a
  // switch moved and not saved, or a file the plan file lacks). Apply reads the plan as committed on main, which a
  // draft not saved to the plan file cannot be, so the review of such a draft would describe another plan.
  function unsaved(d, plan) {
    const same = (a, b) => { const y = [...b].sort(); return a.length === y.length && [...a].sort().every((x, i) => x === y[i]); };
    return !plan || LISTS.some((k) => !same(d.lists[k], plan[k]));
  }
  // Why Review and apply is off for draft d of report rep, null when it is on. Apply reads the plan file as committed
  // on main (rep.committed), not the file in main's folder (rep.plan): a draft saved and not committed would be
  // reviewed with counts that the apply does not use. The path is in backticks: the view draws it as code.
  function reviewWhy(d, rep) {
    if (unsaved(d, rep.plan)) return 'Save the plan first: the apply reads the plan file as committed on main.';
    if (unsaved(d, rep.committed)) return `Commit the plan file${rep.file ? ` \`${rep.file}\`` : ''} on main first: the apply reads the plan as committed on main.`;
    return null;
  }
  // Whether a first press of Review and apply, made on the committed plan of blob id `at` (undefined with no press),
  // still holds for report rep: only while rep has that same plan. A new report with another committed plan (main
  // changed or reverted it) shows a plan the press did not review, so the second press must not apply it.
  function armedFor(at, rep) {
    return typeof at === 'string' && at === rep.committedId;
  }

  // ---- the view ----
  let ROWS, S, h, button, send, dk, near, draw, whyN = 0;
  const secs = (x) => `${Math.round(x)} s`;
  // The view's open asks the host for a new report; its answer comes with a snapshot. An open is a draw with no Suite
  // reset of this project on the page (the panel's last draw showed another view, or another project), or the first
  // draw since the Tests tab was shown again (the Board keeps the panel with its section while another tab shows:
  // S.rsReport.visit, the tab visit of the last ask, DASH_APP.visits); a redraw of the view asks nothing. The draw runs
  // before placed() puts its parts on the page, so S.el still holds the last one.
  async function ask(repo) {
    const was = S.el && S.el.querySelector('section.tests-reset'), visit = window.DASH_APP.visits;
    if (was && was.dataset.repo === repo && S.rsReport?.visit === visit) return;
    const request = { visit, error: null };
    S.rsReport = request;
    try {
      const r = await S.ctx.post('control', { action: 'tests-reset', args: ['report'], repo });
      if (r.ok) return;
      const reason = await window.DASH_APP.textOrStatus(r);
      request.error = S.ctx.refusal(reason.trim() || `The Board answered ${r.status}.`);
    } catch (e) {
      request.error = e?.localError || e?.message || window.DASH_APP.NO_ANSWER;
    }
    if (S.rsReport === request && S.d.repo === repo) draw('tests');
  }
  function steps(at) {
    const el = h('div', 'tests-reset-steps');
    el.append(...['1. Report', '2. Your plan', '3. Apply'].map((w, i) => S.ctx.chip(w, i + 1 === at ? 'info' : 'quiet')));
    return el;
  }
  function tile(t, on) {
    const ui = window.DASH_APP.use('verify-ui', S.ctx);
    const status = { spine: 'Every card', release: 'Pre-release', never: 'Candidates', none: 'Undecided' }[t.key];
    const b = ui.kpiTileEl({ label: t.label, status, value: t.rows.length, active: on,
      sub: t.sec === null ? 'No time on record' : `${secs(t.sec)} median total`,
      onClick: () => { S.rsTile.set(dk('tile'), on ? null : t.key); draw(); } });
    b.classList.add('tests-tile', 'tests-reset-tile');
    b.querySelector('.vfy-kpi-val').classList.add('tests-tile-big');
    b.dataset.act = 'reset-tile';
    b.dataset.tile = t.key;
    b.setAttribute('aria-label', `${t.label}: ${plural(t.rows.length, 'file')}`);
    return b;
  }
  function fileRow(r, rep, d) {
    const el = h('li', 'rules-row tests-reset-file'), key = h('div', 'rules-key'), ctl = h('div', 'rules-ctl');
    el.dataset.file = r.file;
    const days = rep.days === null ? '' : ` in ${rep.days} days`;
    const med = r.med === null ? 'No time' : `${Math.round(r.med * 10) / 10} s`;
    const changes = r.cards ? `${plural(r.cards, 'card')} changed it${days}` : `No card changed it${days}`;
    // Git supplies a calendar date. Keep that day even west of UTC.
    const at = S.ctx.parse(r.last);
    const last = at === null ? 'date not read' : S.ctx.stamp(at, { date: true, time: false, zone: 'UTC' });
    key.append(h('code', 'tests-reset-path', r.file), h('span', 'rules-what', `${changes} · ${r.last ? `last change ${last}` : 'no change in git'}`));
    const by = d.blocked.get(r.file), now = d.state.get(r.file), seg = h('span', 'rules-seg');
    seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', `The plan for ${r.file}`);
    let reason = null;
    if (by) {
      reason = h('span', 'rules-what tests-reset-why', `Loaded by ${plural(by.length, 'kept test file')}: ${by.join(', ')}. It cannot be removed.`);
      reason.id = `reset-why-${++whyN}`;  // one for each row drawn: a file's row can show in the tile's list and in each bug
      key.append(reason);
    }
    [['spine', 'Spine'], ['keep', 'Keep'], ['remove', 'Remove']].forEach(([k, w]) => {
      // A file can show in the tile's list and in the list of missed bugs, once for each bug: the redraw focuses the
      // switch in the same place (near(): the list's or the bug's data-item), not the first row of the file. That place
      // is still drawn: the tile's list stays open, and a bug once listed stays listed for that replay (missedPart(), S.rsBugs).
      const b = button(w, `rules-tog${k === 'remove' && now === 'remove' ? ' board-danger' : ''}`, `reset-${k}`, `${w}: ${r.file}`, () => {
        S.rsPicks.set(dk(r.file), k); S.keep = { act: `reset-${k}`, file: r.file, near: near(b) }; draw();
      });
      b.setAttribute('aria-pressed', String(now === k || (k === 'keep' && now === 'undecided')));
      if (k === 'remove' && by) { b.disabled = true; b.title = reason.textContent; b.setAttribute('aria-describedby', reason.id); }
      seg.append(b);
    });
    ctl.append(seg);
    el.append(key, S.ctx.chip(r.class, 'quiet'), h('span', 'tests-num', med),
      h('span', 'tests-num', `${plural(r.runs, 'run')} / ${plural(r.fails, 'failure')}`), ctl);
    return el;
  }
  function picksOf(rows) {
    const m = new Map();
    rows.forEach((r) => { if (S.rsPicks.has(dk(r.file))) m.set(r.file, S.rsPicks.get(dk(r.file))); });
    return m;
  }
  function result(res) {
    const el = h('div', 'tests-reset-result');
    if (res.refused) {
      const p = h('p', 'rules-refused', `Not done: ${res.refused}`);
      p.setAttribute('role', 'alert');
      el.append(p);
      return el;
    }
    if (!res.made) { el.append(h('p', 'tests-fact', res.text)); return el; }
    const head = h('p', 'tests-fact');
    head.append(S.ctx.chip('✓ Branch made', 'ok'), ' ', h('code', null, res.made.branch), ` · ${plural(res.made.removed, 'test file')} removed. Land it with its review: `,
      h('code', null, `conveyor.sh land-branch ${res.made.branch}`));
    el.append(head);
    if (!res.made.lines.length) { el.append(h('p', 'tests-fact', 'No line of the branch names a removed file.')); return el; }
    el.append(h('p', 'warn-note', `⚠ ${plural(res.made.lines.length, 'line')} of the branch still name a removed file. Correct each one on the branch:`));
    const ul = h('ul', 'tests-reset-lines');
    ul.append(...res.made.lines.map((l) => { const li = h('li'); li.append(h('code', null, l)); return li; }));
    el.append(ul);
    return el;
  }
  function review(rep, tot) {
    const el = h('div', 'tests-reset-review');
    el.append(h('p', 'warn-note', `Apply reads the plan file ${rep.file || ''} as committed on main: save the plan and commit that file first. It makes the tag ${rep.tag || ''} `
      + `on main's head, so each removed file stays in the history. Then, on the new branch ${rep.branch || ''}: ${plural(tot.remove, 'test file')} removed and the Spine set to `
      + `${plural(tot.spine, 'file')}, unless the project has a Spine already. The branch lands through the project's own landing, with its review. Main is not changed.`));
    const row = h('div', 'tests-act-row');
    const applyBtn = button('Click again to make the branch', 'btn-primary', 'reset-apply', 'Click again to make the branch: tests reset apply', () => {
      const repo = S.d.repo;
      S.rsArm.delete(dk('arm'));
      // The id of the plan this review shows: the apply refuses when main has another plan by now.
      send('tests-reset', ['apply', '--plan', rep.committedId], (t) => { const m = applyOf(t); return m ? `Branch made: ${m.branch}` : 'Applied.'; },
        (t) => { S.rsResult.set(`${repo}|result`, { made: applyOf(t), text: t }); },
        (why) => { S.rsResult.set(`${repo}|result`, { refused: why }); return `Not done: ${why}`; });
    });
    applyBtn.dataset.focus = `reset-apply:${S.d.repo}:${rep.committedId}`;
    row.append(button('Back', 'btn-quiet', 'reset-back', 'Back to the plan', () => { S.rsArm.delete(dk('arm')); draw(); }), applyBtn);
    el.append(row);
    return el;
  }
  // The past bugs of the replay (missedOf()) under the tiles: the count this plan would miss, then each bug with its
  // test files, each file with the switch of its row; with no replay, the command that makes one.
  function missedPart(rep, d) {
    const el = h('div', 'tests-reset-replay');
    if (!rep.replay) {
      const p = h('p', 'tests-fact');
      p.append('No replay yet: run ', h('code', null, 'conveyor.sh tests reset replay'), ' to see the past bugs this plan would miss.');
      el.append(p);
      return el;
    }
    const shown = shownOf(S.rsBugs.get(dk('bugs')), rep.replay), mo = missedOf(rep.replay, d, rep.rows, shown.shas), byFile = new Map(rep.rows.map((r) => [r.file, r]));
    S.rsBugs.set(dk('bugs'), { key: shown.key, shas: new Set([...shown.shas, ...mo.bugs.map((b) => b.sha)]) });
    el.append(h('p', mo.n ? 'warn-note' : 'tests-fact', `${mo.n} of ${mo.m} past bugs would be missed by this plan`));
    if (!mo.bugs.length) return el;
    const ul = h('ul', 'tests-reset-bugs');
    ul.append(...mo.bugs.map((b) => {
      const li = h('li', 'tests-reset-bug'), head = h('p', 'tests-fact'), fs = h('ul', 'tests-reset-files');
      li.dataset.sha = b.sha; li.dataset.item = `reset-bug:${b.sha}`;
      head.append(b.missed ? S.ctx.chip('Missed', 'bad') : S.ctx.chip('Kept now', 'ok'), ' ', h('code', null, b.sha.slice(0, 12)), ' ',
        S.ctx.text.fill(h('span', 'tests-reset-subject'), b.subject, null, new Set(), 'reset'));
      fs.append(...b.files.map((f) => {
        if (byFile.has(f)) return fileRow(byFile.get(f), rep, d);
        const x = h('li', 'rules-row tests-reset-file');
        x.append(h('code', 'tests-reset-path', f));
        return x;
      }));
      li.append(head, fs);
      return li;
    }));
    el.append(ul);
    return el;
  }
  function resetPart() {
    const el = h('section', 'tests-reset');
    if (S.d.repo === null) return el;
    ask(S.d.repo);
    el.dataset.repo = S.d.repo;
    const error = S.rsReport.error;
    if (error) el.append(S.ctx.text.fill(h('p', 'warn-note'), `Could not get a new report. ${error}`, null, new Set(), 'reset'));
    const rep = resetOf(S.d.tests);
    if (!rep) {
      el.dataset.missing = 'panels.tests.data.tests.reset';
      if (!error) el.append(h('p', 'tests-fact', 'Reading the report of the test files. It shows here with the next update.'));
      return el;
    }
    const at = S.ctx.parse(rep.at);
    const date = at === null ? 'Report date not read' : `Report from ${S.ctx.stamp(at, { date: true })}`;
    el.append(h('p', 'tests-fact', `${date} · ${plural(rep.rows.length, 'test file')} · ${plural(rep.whole, 'whole run')} on record`));
    if (rep.whole < rep.need) {
      const few = rep.few.charAt(0).toUpperCase() + rep.few.slice(1);
      el.append(h('p', 'warn-note', `${few}: the report needs ${plural(rep.need, 'whole run')}, and ${rep.whole} ${rep.whole === 1 ? 'is' : 'are'} on record. Run the whole suite, or wait for the next release.`));
      return el;
    }
    const d = draftOf(rep.rows, rep.plan, picksOf(rep.rows)), tot = totalsOf(d, rep.rows);
    // A first press on another committed plan than this report's ends: the plan shown now needs its own review.
    if (S.rsArm.has(dk('arm')) && !armedFor(S.rsArm.get(dk('arm')), rep)) S.rsArm.delete(dk('arm'));
    const res = S.rsResult.get(dk('result')), armed = S.rsArm.has(dk('arm'));
    el.append(steps(armed || res ? 3 : rep.plan || picksOf(rep.rows).size ? 2 : 1));
    const tiles = h('div', 'vfy-kpis tests-reset-tiles'), on = S.rsTile.get(dk('tile')) || null;
    const ts = tilesOf(rep.rows);
    tiles.append(...ts.map((t) => tile(t, t.key === on)));
    el.append(tiles, missedPart(rep, d));
    const tileRows = ts.find((x) => x.key === on);
    const query = S.rsQuery.trim().toLowerCase();
    const rows = (tileRows ? tileRows.rows : rep.rows).filter((r) => r.file.toLowerCase().includes(query));
    const bar = h('div', 'vfy-selbar');
    const ui = window.DASH_APP.use('verify-ui', S.ctx);
    const filters = ui.pillsEl(['all', ...ts.map((t) => t.key)], on || 'all', (key) => {
      S.rsTile.set(dk('tile'), key === 'all' ? null : key);
      draw();
    }, (key) => key === 'all' ? 'All shown' : ts.find((t) => t.key === key).label);
    filters.querySelectorAll('button').forEach((b) => b.classList.add('vfy-tab-pill'));
    filters.append(ui.searchEl('Filter test file path (/)', S.rsQuery, (q) => { S.rsQuery = q; draw(); }));
    el.append(filters);
    bar.append(h('strong', '', `Bulk assign ${rows.length} visible across all pages`));
    for (const [k, label] of [['spine', 'All → Spine'], ['keep', 'All → Keep'], ['remove', 'All unlocked → Remove']]) {
      const targets = bulkTargets(rows, d, k);
      const b = button(label, 'btn-quiet', `reset-all-${k}`, label, () => {
        if (k === 'remove') d.blocked.forEach((by, file) => S.rsPicks.set(dk(file), d.state.get(file)));
        targets.forEach((r) => S.rsPicks.set(dk(r.file), k));
        S.rsArm.delete(dk('arm'));
        draw();
      });
      b.disabled = !targets.length;
      bar.append(b);
    }
    bar.append(button('Reset draft to defaults', 'btn-quiet', 'reset-defaults', null, () => {
      rep.rows.forEach((r) => S.rsPicks.delete(dk(r.file)));
      S.rsArm.delete(dk('arm'));
      draw();
    }));
    el.append(bar);
    if (rows.length) {
      // As the Explorer's table does (parts/tests-rows.js): placed() keeps the Show more box on the page, so its buttons
      // act through the kept box, which this draw's more() sets to its items; a press draws the view again, from the
      // page's state, as this draw's list is off the page by then. The box is placed by its tile (data-item): placed()
      // keeps a box of the same place, and another tile's box would keep the go of that tile's list (ctx.more's kept).
      const ul = h('ul', 'tests-reset-files'), kept = S.el && S.el.querySelector('section.tests-reset > .show-more');
      ul.dataset.item = 'reset-tile-files';
      const head = h('li', 'tests-reset-head');
      head.dataset.heading = '';
      for (const label of ['Test File', 'Class', 'Median', 'Runs / Fails', 'Assignment']) head.append(h('span', 'vfy-label', label));
      let drawn = false;
      const more = S.ctx.more(`reset-${on}`, rows, (items) => {
        if (drawn) return draw();
        drawn = true;
        ul.replaceChildren(head, ...items.map((r) => fileRow(r, rep, d)));
      }, ROWS, kept);
      more.dataset.item = `reset-more:${on}`;
      el.append(ul, more === kept ? more.cloneNode(true) : more);
    } else el.append(h('p', 'tests-fact', query ? 'No test file matches.' : 'No test file is in this class.'));
    const off = reviewWhy(d, rep);
    const dock = totalsRow(d, tot, off, rep.committedId);
    if (armed && !off) dock.append(review(rep, tot));
    if (res) dock.append(result(res));
    el.append(dock);
    return el;
  }
  // The plan's totals, Save plan and Review and apply: off, with its reason (off, from reviewWhy()), while draft d is not the
  // plan file saved and committed on main.
  // The first press of Review and apply keeps id, the blob id of the committed plan it reviews (armedFor()).
  function totalsRow(d, tot, off, id) {
    const sum = h('div', 'vfy-dock tests-act-row tests-reset-totals'), line = h('span', 'tests-fact');
    line.append('Draft Plan · ', S.ctx.chip(`Spine: ${tot.spine} (${secs(tot.sec)})`, 'info'),
      S.ctx.chip(`Keep: ${tot.keep}`, 'ok'), S.ctx.chip(`Remove: ${tot.remove} (${tot.share}%)`, 'warn'));
    const go = button('Review and apply', 'btn-primary', 'reset-review', 'Review and apply: see what the apply does', () => {
      window.ACT_FEEDBACK?.clear(`tests:${S.d.repo}:reset-apply:${S.d.repo}:${id}`);
      S.rsArm.set(dk('arm'), id); S.rsResult.delete(dk('result')); S.keep = { act: 'reset-apply' }; draw();
    });
    const saveBtn = button('Save plan', 'btn-quiet', 'reset-save', 'Save plan: write the plan file', () => {
      send('tests-reset', ['plan', JSON.stringify(d.lists)], (a) => `Saved: ${a.split('\n')[0]}`);
    });
    saveBtn.dataset.focus = `reset-save:${S.d.repo}`;
    sum.append(line, saveBtn, go);
    if (off) {
      // A review of a draft that is not the committed plan would describe a plan the apply does not apply.
      const why = S.ctx.text.fill(h('span', 'rules-what tests-reset-why'), off, null, new Set(), 'reset');
      why.id = 'reset-review-why';
      go.disabled = true; go.title ||= why.textContent; go.setAttribute('aria-describedby', why.id);
      sum.append(why);
    }
    return sum;
  }
  window.DASH_APP.part('tests-reset', function (shared) {
    ({ ROWS, S, button, send, dk, near, draw } = shared);
    if (S) {
      h = (...a) => S.ctx.h(...a);
      Object.assign(S, { rsQuery: '', rsTile: new Map(), rsPicks: new Map(), rsArm: new Map(), rsResult: new Map(), rsBugs: new Map() });
    }
    return { resetPart, resetOf, tilesOf, draftOf, bulkTargets, totalsOf, applyOf, unsaved, reviewWhy, armedFor, missedOf, shownOf };
  });
})();
