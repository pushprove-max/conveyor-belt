// SPDX-License-Identifier: Apache-2.0
// Release: one card for each project that releases with Conveyor (main holds docs/releases/: the snapshot's
// release.releases); the others are left out. Its part: {records: [{repo, url, release, suites}]}, the snapshot's
// release and suites of each record, url its repository's address. The version box and Diff Scan warnings precede
// three steps: notes and changes, suite, and release, with the deployment test before release when one is set. Each run button acts on a
// second click. Draft notes, Run the full test suite, Run suite again and Run again on the new main send `conveyor.sh release-run prep
// <version>`: release-prep alone, which, when the version has no notes, writes a notes draft to the state folder, then
// runs the whole suite, and releases nothing. Release <version> sends `release-run <version>`: release alone when the suite
// of that version passed on main's head (step 2 and the confirm say "Uses the suite that passed"), else release-prep first
// ("Runs the suite first"); then release makes the tag and the GitHub release. Beside release-prep's red result on main's
// head, Release anyway sends `release-run anyway <version>`: release over that failed suite. Release without tests sends
// `release-run skip <version>` (the release record's version while it is not released, else the one typed; skipOf()
// says when it shows): release with
// no suite run; the head then says "released without the test suite". Each button that starts the
// suite (Draft notes, Run the full test suite, Run suite again, Run again on the new main, and Release when it runs the suite first) asks, after
// its second click and before it sends, whether the suite runs its test files one by one or in parallel, and sends the
// choice, `--serial` or `--parallel`, then, last, `--machine local` when the control record's suiteMachine (the record's
// part of that name) names a devbox or an ssh box and the owner chose This machine in the question "On which machine?"
// (the rule's machine is preset); the question of the mode presets the control record's suiteMode the same way (Draft
// notes asks it too, as its run goes on to the suite); step 2 shows only the
// mode the run's record holds, so none until a suite starts. While a run goes on such a box, step 2 says the machine, the box, the commit and the
// run's start, shows the machine's steps as chips and says what Stop does there; a run that did not start (state "not
// started") on a box shows its failed step with the reason, one fix line, Run on this machine instead and Run suite again
// (one that did not start on this machine lists the reason, with the fix line and Run suite again); a run
// here shows no machine line or steps; step 2 shows the mode of the run under way and of the last run. Stop (`release-run stop <version>`, the version of the run it stops, a second click too) shows while a run is
// under way and while a run waits on its notes card or on open cards (`release-run stop <since>` of the waiting run: it ends
// that wait, and nothing once that run has started again), else not. A deployment test that did not pass has File a fix
// card (`release-run fixcards <version> deploy <release run>`) and Run it again (`release-run deploy again <version>`). Test failures and fix cards
// follow the steps. Other reasons stay under the step that stopped.
(() => {
  // The version's form and when Release without tests is offered: parts/release-skip.js, which the Pulse pane uses too.
  const { VERSION, skipOf } = window.DASH_RELEASE_SKIP;
  const ACTIONS = window.DASH_APP.use('release-actions');
  const PAGE = 10;         // the changes shown at a time
  const typed = new Map();  // repo -> the version typed, kept through a redraw
  const said = new Map();   // repo -> {since, ended, text} for the last press
  // repo -> how many presses' requests are under way (send()): not said, which the answer to another press writes over.
  const out = new Map();
  const opened = new Set(); // repos whose changes list is open, kept through a redraw
  // repo -> {v, args, what, local}: a press that waits for the suite's mode, kept through a redraw; local: This machine
  // chosen in that question over the rule's, so a new question (a new entry) starts on the rule's machine.
  const asking = new Map();
  const drawnFrom = new Map(); // repo -> [record, suites, run] drawn last, for the version field and button presses
  const short = (sha) => (typeof sha === 'string' ? sha.slice(0, 12) : '');
  const list = (x) => (Array.isArray(x) ? x : []);
  const num = (v) => typeof v === 'number' && Number.isFinite(v);
  const STATUS = {
    done: ['Done', 'ok'], failed: ['Failed', 'bad'], now: ['In progress', 'info'], todo: ['To do', 'quiet'],
    waiting: ['Waiting', 'warn'], ready: ['Ready', 'ok'],
  };
  // The suite's two modes: the flag release-run takes, the words step 2 says, the choice's name and its one line, by
  // the machine the suite runs on (box: the rule's devbox or ssh box by its name, else null for the build machine).
  const MODES = [
    { mode: 'serial', said: 'one by one', label: 'One by one', line: (box) => `Slower, the least load on ${box || 'the build machine'}.` },
    { mode: 'parallel', said: 'in parallel', label: 'In parallel', line: (box) => (box ? `Faster, more load on ${box}.` : 'Faster, more load on the build machine. The belt is slower meanwhile.') },
  ];

  // The mode of a run's suite (its record's mode) as a line on step 2, or null when the record has none or no file ran
  // in that mode: a run that reused a green run and ran no file (its reused.ran empty). A release that runs no suite
  // itself keeps the mode of the suite whose result it keeps (release-prep.sh relstart()); one that runs the suite has
  // its own.
  // The control record's suiteMode, the rule's mode; null when it names none.
  const ruleMode = (rec) => (rec && (rec.suiteMode === 'serial' || rec.suiteMode === 'parallel') ? rec.suiteMode : null);
  function modeLine(h, x, going, compact = false) {
    const m = MODES.find((o) => o.mode === x.mode);
    if (!m) return null;
    if (x.reused && typeof x.reused === 'object' && Array.isArray(x.reused.ran) && !x.reused.ran.length) return null;
    const p = h('span', compact ? null : 'row-meta', compact ? `Mode: ${m.label}` : `${going ? 'Runs' : 'Ran'} its test files ${m.said}`);
    p.dataset.figure = 'suite-mode';
    return p;
  }

  // The machine the control record's suiteMachine rule names, as the panel says it: a devbox by its name, a box over
  // ssh by its host; null for this machine (the default) or a rule that is unreadable.
  function ruleOf(sm) {
    if (!sm || typeof sm !== 'object') return null;
    if (sm.kind === 'actions') return { kind: 'actions', name: `GitHub Actions (${Number.isInteger(sm.machines) ? sm.machines : 12} machines)` };
    if (sm.kind === 'devbox') return { kind: 'devbox', name: `Namespace Devbox${sm.size ? ` ${sm.size}` : ''}` };
    if (sm.kind === 'ssh' && typeof sm.target === 'string' && sm.target) return { kind: 'ssh', name: sm.target.replace(/^.*@/, '') };
    return null;
  }

  // The machine question: This machine, or the rule's machine (preset), each with its line. A press sets the choice in
  // the question a (its local) and draws the question again; `last` is when the last run on the rule's machine ended, else null.
  function machineAsk(h, ctx, a, rule, last) {
    const box = h('div', 'release-machine');
    box.dataset.figure = 'machine-ask';
    box.setAttribute('role', 'group');
    const q = h('p', 'row-meta', 'On which machine?');
    box.setAttribute('aria-label', q.textContent);
    box.append(q);
    const here = a.local === true;
    [['local', 'This machine', ['The belt is slower meanwhile.']],
      ['rule', rule.name, ['the rule\'s choice', ...(last ? [' · last run ', ctx.since(last, ' ago')] : [])]]].forEach(([key, name, line]) => {
      const b = h('button', 'btn release-mode-pick');
      b.type = 'button'; b.dataset.act = `machine-${key}`;
      b.setAttribute('aria-pressed', String((key === 'local') === here));
      const l = h('span', 'board-from'); l.append(...line);
      b.append(h('span', 'release-mode-name', name), l);
      b.addEventListener('click', () => { a.local = key === 'local'; ctx.redraw(); });
      box.append(b);
    });
    return box;
  }

  // The question a press that starts the suite waits on: the machine (when the rule names another than this one), then
  // one by one or in parallel, each with what it means, and Cancel. A choice sends the press's args with the mode, then
  // `--machine local` when This machine was chosen over the rule's.
  // The control record's suiteMode is preset, as the machine's rule is: its choice is pressed and says "the rule's choice".
  function modeAsk(h, ctx, repo, a, rule, last, preset) {
    const box = h('div', 'release-mode');
    box.dataset.figure = 'mode-ask';
    box.setAttribute('role', 'group');
    const q = h('p', 'row-meta', 'Run the test files one by one or in parallel?');
    box.setAttribute('aria-label', q.textContent);
    if (rule) box.append(machineAsk(h, ctx, a, rule, last));
    box.append(q);
    // The machine chosen: the rule's box unless This machine was chosen over it.
    const on = rule && a.local !== true ? rule.name : null;
    MODES.forEach((o) => {
      const b = h('button', 'btn release-mode-pick');
      b.type = 'button'; b.dataset.act = `mode-${o.mode}`;
      b.setAttribute('aria-pressed', String(o.mode === preset));
      b.append(h('span', 'release-mode-name', o.label), h('span', 'board-from', o.mode === preset ? `${o.line(on)} The rule's choice.` : o.line(on)));
      b.addEventListener('click', () => {
        const local = rule && a.local === true;
        asking.delete(repo);
        send(ctx, repo, [...a.args, `--${o.mode}`, ...(local ? ['--machine', 'local'] : [])], a.what, a.fb);
      });
      box.append(b);
    });
    const no = h('button', 'btn btn-quiet', 'Cancel');
    no.type = 'button'; no.dataset.act = 'mode-cancel';
    no.addEventListener('click', () => { asking.delete(repo); ctx.redraw(); });
    box.append(no);
    return box;
  }

  // The steps of a run on a box over ssh or a devbox, in the order lib/suitehost.sh goes through them: each as a chip
  // with its time. The record's machine.step is the one under way (or, for a run not started, the one that failed);
  // results is two chips, the results came back with the last poll and the box is given back. Done steps are ok, the
  // one under way info, the failed one bad, the rest quiet.
  // map: the coverage map's command there after the suite (hostmap(), lib/suitehost.sh), shown only once it begins.
  const MSTEPS = [['start', 'Start'], ['setup', 'Set up'], ['checkout', 'Check out'], ['run', 'Run suite'], ['map', 'Coverage map'], ['results', 'Bring back'], ['done', 'Give back box']];
  const MAT = { start: 0, setup: 1, checkout: 2, run: 3, map: 4, results: 6, done: 7 };
  // What a machine step's chip says after its name (m: the record's machine; t: its seconds; dur: ctx.text.clockTook): the failed
  // step's reason, a done step's time, else nothing. The time is in whole seconds (lib/suitehost.sh hoststep()), so 0 s
  // says nothing of a box reused or a setup not needed: it shows as a time too.
  function stepMore(m, state, t, dur) {
    if (state === 'failed') return typeof m.reason === 'string' ? m.reason.replace(/^[A-Z](?=[a-z])/, (c) => c.toLowerCase()) : '';
    return state === 'done' && num(t) ? dur(t) : '';
  }
  function machineSteps(h, ctx, m, failed, suiteFailed = false) {
    const at = Object.hasOwn(MAT, m.step) ? MAT[m.step] : 0, secs = m.secs && typeof m.secs === 'object' ? m.secs : {};
    const ul = h('ul', 'release-machine-steps');
    ul.dataset.list = 'machine-steps';
    MSTEPS.forEach(([key, label], i) => {
      if (key === 'map' && m.step !== 'map' && !num(secs.map)) return;
      const state = failed && i === at ? 'failed' : i < at ? 'done' : i === at ? 'now' : 'todo';
      const more = stepMore(m, state, secs[i === 6 ? 'results' : key], ctx.text.clockTook);
      const li = h('li', null);
      const tone = suiteFailed && key === 'run' ? 'failed' : state;
      li.dataset.step = key; li.dataset.state = tone;
      li.append(ctx.chip(more ? `${label} · ${more}` : label, STATUS[tone][1]));
      ul.append(li);
    });
    return ul;
  }

  // The machine line of a run on a box (not this machine): "On <machine> (<box>) · commit <sha7>", and at: the word and
  // time after it, the run's start (its record's since; the record keeps no lease time), none for a run that failed;
  // null for a run here or a record with no machine.
  function machineSaid(run, failed) {
    const m = run.machine && typeof run.machine === 'object' && run.machine.kind !== 'local' ? run.machine : null;
    if (!m) return null;
    const box = m.kind === 'devbox' ? m.lease : m.target;
    // The commit is recorded once the machine has started (release-prep), so a run still starting, or one whose start failed, has none.
    const sha = short(run.sha).slice(0, 7);
    return { m, line: `On ${m.name || m.kind}${box ? ` (${box})` : ''}${sha ? ` · commit ${sha}` : ''}`,
      at: typeof run.since === 'string' && !failed ? { word: 'started', time: run.since } : null };
  }
  // The machine line (machineSaid()) and the machine's steps; none for a run here or a record with no machine.
  function machineLines(h, ctx, run, failed) {
    const ms = machineSaid(run, failed);
    if (!ms) return [];
    const p = h('p', 'row-meta', ms.line);
    p.dataset.figure = 'machine';
    if (ms.at) p.append(` · ${ms.at.word} `, ctx.since(ms.at.time, ' ago'));
    return [p, machineSteps(h, ctx, ms.m, failed)];
  }

  // The status tells us whether the request succeeded even if the body was lost. Always clear the pending count
  // or Release without tests would stay off until the page reloads.
  function send(ctx, repo, args, what, opts = {}) {
    const [, , run] = drawnFrom.get(repo) || [];
    const answer = { since: run?.since, ended: run?.ended, text: '' };
    const fb = ACTIONS.startFb(ctx, repo, args, opts, () => send(ctx, repo, args, what, { ...opts, btn: null }));
    said.delete(repo); out.set(repo, (out.get(repo) || 0) + 1); ctx.redraw();
    ctx.post('control', { action: 'release-run', args, repo })
      .then((r) => window.DASH_APP.textOrStatus(r).then((t) => {
        const text = String(t).trim();
        answer.text = r.ok ? `${what} The Board shows it in about a minute.` : `Not done: ${text ? ctx.refusal(text) : `the build machine answered ${r.status}`}`;
        said.set(repo, answer);
        if (r.ok) fb?.handle.ok({ doneText: fb.done, detail: answer.text, showToast: true });
        else fb?.handle.fail({ reason: answer.text });
      }))
      .catch((e) => {
        answer.text = e?.localError || `Not done: ${window.DASH_APP.NO_ANSWER}.`;
        said.set(repo, answer);
        if (e?.localError) fb?.handle.fail({ reason: answer.text });
        else fb?.handle.lost({ msg: answer.text });
      })
      .then(() => { if (out.get(repo) > 1) out.set(repo, out.get(repo) - 1); else out.delete(repo); ctx.redraw(); });
  }

  // A commit subject as its issue's title on one line: no "type(scope): ", no "[P1] file:line" of a finding, no
  // "Proof: …", and the "(#N)" Conveyor puts at its end taken off as the issue number.
  function change(subject) {
    let s = String(subject || ''), issue = null;
    const n = /\s*\(#(\d+)\)\s*$/.exec(s);
    if (n) { issue = Number(n[1]); s = s.slice(0, n.index); }
    s = s.replace(/^[a-z]+(\([^)]*\))?!?:\s*/i, '').replace(/^\[P\d\]\s+\S+:\d+\S*\s+/, '').replace(/\s*Proof:.*$/, '').trim();
    return { issue, title: s || String(subject || '') };
  }

  // Which step a reason a run printed belongs to: the notes (0), the suite (1), the deployment test (3), else the release (2).
  function stepOf(reason, run, files) {
    if (/^the whole suite (?:failed|did not pass) on\b/i.test(reason)) return null;
    // reljudge and release print each test again. The file rows already hold these cases.
    if (files.some(({ file, tests }) => reason.startsWith(file + ':') || reason === file
      || tests.some(({ name, output }) => reason.startsWith(name + ':') || (output && reason === 'failed: ' + output)))) return null;
    if (/^(?:failed files:|FAIL \[)|: rerun |so it blocks the release/i.test(reason)
      || files.some(({ file }) => reason.startsWith('failed: ' + file))) return files.length ? null : 1;
    if (/^the deployment test\b/i.test(reason)) return 3;
    if (/^refused before the suite; remote CI\b/i.test(reason)) return 1;
    if (/^remote CI\b/i.test(reason)) return run.step === 'release-prep' ? 1 : 2;
    if (/docs\/releases\/|notes/i.test(reason)) return 0;
    if (run.step === 'release-prep' || /suite|moved/i.test(reason)) return 1;
    return 2;
  }

  // A release refused over release-prep's failed suite keeps that suite (its failed count, cases and mode:
  // release-prep.sh relstart()): the suite failed, as before the refusal.
  const keptRed = (c) => c.state === 'refused' && c.step === 'release' && num(c.failed) && c.failed > 0 && typeof c.sha === 'string' && c.sha !== '';
  // A failed suite release --anyway can go over: release-prep's own, or the one a refused release kept (its red).
  const overRed = (c) => c.step === 'release-prep' || (!!c.red && typeof c.red === 'object');
  // A full test run that ended passed on main's head: release-prep reuses it and runs no test (suitereuse()); else null.
  const greenOf = (suites, head) => suites.find((x) => x && x.kind === 'full test' && x.ended !== null && x.state === 'passed' && typeof x.sha === 'string' && x.sha === head) || null;
  // Whether the run cur of the version ended with its suite failed (its own or the one a refused release kept). A failed
  // suite on an older commit than main's head no longer counts once a full test run passed on the head (green):
  // release-prep reuses that run.
  const failedOf = (cur, green, head) => !!(cur && cur.ended !== null && (cur.state === 'failed' || keptRed(cur)) && !(green && cur.sha !== head));
  // A version released already (the newest tag, or the run of it released it): release-prep refuses a tag that exists.
  const releasedAlready = (m, s, v) => m.tag === `v${v}` || !!(s.cur && s.cur.state === 'released');
  // Step 2 drawn from a full test run that passed on main's head (greenOf), when no release run of the version says more.
  // The reasons (why) are those of the release run cur, whose suite can be on an older commit: named with its commit.
  function greenStep(h, ctx, green, cur, why, repoUrl) {
    const line = h('span', null, `The full test suite passed on ${short(green.sha)}`);
    if (typeof green.ended === 'string') line.append(' · ', ctx.since(green.ended, ' ago'));
    let from = null;
    if (why.length) {
      from = h('p', 'row-meta', `From the release run${cur && typeof cur.sha === 'string' && cur.sha ? ` on ${short(cur.sha)}` : ''}:`);
      from.dataset.figure = 'reasons-from';
    }
    return step(ctx, 'Full suite', { state: 'done' }, line, from, reasonsList(h, why, repoUrl));
  }
  // Whether version ver has the notes the release writes: its draft in the state folder (m.drafts), else
  // docs/releases/<ver>.md on main (m.written; with no such list, m.notes says it of the next version only).
  const hasNotes = (m, ver) => (Array.isArray(m.drafts) && m.drafts.includes(ver))
    || (Array.isArray(m.written) ? m.written.includes(ver) : ver === m.next && m.notes === true);
  // What an open run does while its tests do not run and it makes no map (stateOf()'s doing): its line's words and its
  // chip. release-prep checks main (the diff scan, the notes kept: releaseprep() in release-prep.sh) and drafts the
  // notes of a version with none, or while its record says drafting (an empty notes file on main, which the snapshot
  // lists as notes, is drafted over too); then, once the record names the commit, it sets up the suite's machine and
  // checkout (relsuite()), which a pass reused whole ends with no test run; once its suite ended (the record's
  // suiteResult), it posts the result and ends. release fetches and checks main, and makes the release with the suite it
  // kept or once its own suite ends.
  const inDeploy = (run) => !!run.deploy && run.deploy.status === 'running'; // of an open run: it is past its suite
  function openSaid(run, m, named) {
    if (inDeploy(run)) return { said: 'waits for the deployment test', chip: 'Deployment test' };
    if (run.step !== 'release-prep') return { said: 'checks main and makes the release', chip: 'Release under way' };
    if (run.suiteResult === 'passed' || run.suiteResult === 'failed') return { said: `ends its run: the suite ${run.suiteResult}`, chip: run.suiteResult === 'failed' ? 'Suite failed' : 'Suite passed' };
    if (named) return { said: 'sets up the suite', chip: 'Setting up the suite' };
    return run.drafting === true || !hasNotes(m, String(run.version)) ? { said: 'drafts the notes', chip: 'Drafting notes' }
      : { said: 'checks main before the suite', chip: 'Checking main' };
  }
  // The chip of a release's state (st: the flags stateOf() reads, passed before main moved): its text and its tone.
  // READY is of the suite alone: record() puts a deployment test that did not pass in its place.
  const READY = ['Ready to release', 'ok'];
  function chipOf(st, cur, notes, green) {
    const { going, mapping, mapFailed, suite, doing, passed, failed, notStarted, moved, released, waiting } = st;
    if (mapping) return mapFailed ?['Suite failed', 'bad'] : ['Suite passed', 'info'];
    if (suite) return ['Suite running', 'info'];
    if (going) return [doing.chip, 'info'];
    if (failed) return ['Suite failed', 'bad'];
    if (notStarted) return ['Suite not started', 'bad'];
    if (moved) return ['Main moved since the suite', 'warn'];
    // The record says only that the run waits on the card: a blocked card is still open there (relfixes()).
    if (waiting) return ['Waits on its notes card', 'info'];
    // A release just made: its own commits (the version in plugin.json) are on main past the tag, and the next
    // version's notes are not written yet.
    if (released && !notes) return ['Released', 'ok'];
    if (!notes) return ['Notes missing', 'warn'];
    // Before the suite's own word: a release made without tests (`release-run skip`) ran no suite, and is released.
    if (cur && cur.state === 'released') return ['Released', 'ok'];
    if (!passed && !green) return ['Suite not run', 'quiet'];
    return READY;
  }

  // The wait on a notes card of the last run (run) and of the run of the typed version (cur), for stateOf().
  function notesWaitOf(notes, run, cur) {
    // A run an older engine left waiting on a card that adds its notes draft to main (state waiting, notes.card):
    // release-prep starts no such card now, and nothing starts that run again; Stop ends its wait. Its card id, else ''.
    // A card closed before it landed (its fixes entry closed) is notesClosed, its id, else ''.
    const held = cur && cur.ended !== null && cur.state === 'waiting' && cur.notes && typeof cur.notes.card === 'string' ? cur.notes.card : '';
    const closed = !!held && list(cur.fixes).some((x) => x && x.card === held && x.state === 'closed');
    const card = notes ? '' : held;
    const notesClosed = closed ? card : '';
    const waiting = notesClosed ? '' : card;
    // The last run still waits (Stop ends the wait): it was not started again. That holds after the notes
    // reach main too, and with its card closed. Read
    // from the last run, whatever version is typed: while it waits, Conveyor refuses a run of any other version
    // (relother(), lib/fulltest.sh), so Stop shows for that version too. stopOf: the waiting run's version, else ''.
    const stopOf = run && run.ended !== null && run.state === 'waiting' && run.notes && typeof run.notes.card === 'string'
      && run.restarted == null ? String(run.version) : '';
    return { waiting, notesClosed, stopOf };
  }

  // The state of one project's release of version v (cur: its last release run, when of v; green: a full test run that
  // passed on main's head, which release-prep reuses with no test, else null).
  function stateOf(notes, run, v, m, green) {
    const cur = run && run.version === v ? run : null;
    // going: a run is open (Stop shows, no other run starts). A run whose end is written while it still makes the
    // coverage map (coverage: "running", relcov() in lib/relcov.sh) is open too.
    const going = !!(run && (run.ended === null || run.coverage === 'running'));
    // closing: the run's end is written and its map made, but its process still holds the release lock as it gives back
    // the box and removes its worktree (hostfinish(), relsuite() in release-prep.sh; the snapshot's closing): release-run
    // refuses a new run until it lets the lock go, and `release-run stop` stops nothing.
    const closing = !going && !!(run && run.ended !== null && run.closing === true);
    // mapping: the open run's suite ended (its state passed or failed) and its coverage map is under way: the panel
    // shows the suite's result, not a suite that runs. The result is the record's suiteResult (relsuite() in
    // release-prep.sh), as the run's state is refused once its map ends when its status could not be posted; a record
    // without it, its state.
    const said = run && (run.suiteResult === 'passed' || run.suiteResult === 'failed') ? run.suiteResult : run && run.state;
    const mapping = going && run.coverage === 'running' && (said === 'passed' || said === 'failed');
    const mapFailed = mapping && said === 'failed';
    // suite: the open run's tests run from its record's suiteStarted to its suiteResult (relsuite() in release-prep.sh
    // writes the one as they start and the other as they end, and clears both kept from before; release() clears both
    // when reusing another commit's GitHub pass or skipping the suite; relstart() copies both when release takes over
    // a passed or failed prep or a refused release of its version). A record that names its commit or machine
    // with none sets up the suite, reuses a pass with no test run (a full test run's, suitereuse() 3; release-prep's
    // status, release()), or keeps an earlier run's suite (relstart()); before that, it checks main or drafts the notes
    // (doing: openSaid()).
    const named = !!(run && ((typeof run.sha === 'string' && run.sha) || (run.machine && typeof run.machine === 'object')));
    const ran = run && (run.suiteResult === 'passed' || run.suiteResult === 'failed');
    const suite = going && !mapping && !ran && typeof run.suiteStarted === 'string' && run.suiteStarted !== '';
    const doing = going && !mapping && !suite ? openSaid(run, m, named) : null;
    // The Full suite step's mark while a run is open (record()): failed when the suite failed (during the coverage map
    // or status post), in progress while the suite or coverage map runs, done when the suite passed with no map running,
    // else to do (drafting notes, checking main, setting up the suite).
    const openSuiteState = !going ? null : (mapFailed || (!mapping && run.suiteResult === 'failed')) ? 'failed'
      : mapping || suite ? 'now' : run.suiteResult === 'passed' || inDeploy(run) ? 'done' : 'todo';
    // A release made with no suite run (`release-run skip`, its record's skipped) ran no suite, and a full test run that
    // is green later is not its suite: step 2 says Not run.
    const skipped = !!(cur && cur.ended !== null && cur.skipped && typeof cur.skipped === 'object');
    const passed = !!(cur && cur.ended !== null && typeof cur.sha === 'string' && cur.sha && !skipped
      && (cur.state === 'passed' || cur.state === 'released' || (cur.state === 'refused' && cur.step === 'release' && !cur.failed)));
    const failed = failedOf(cur, green, m.head);
    // The suite's machine failed its start, setup or checkout: no test ran (lib/suitehost.sh).
    const notStarted = !!(cur && cur.ended !== null && cur.state === 'not started');
    const moved = passed && cur.state !== 'released' && (cur.moved === true || cur.sha !== m.head);
    const released = !!(run && run.ended !== null && run.state === 'released' && m.tag === `v${run.version}`);
    const { waiting, notesClosed, stopOf } = notesWaitOf(notes, run, cur);
    const stoppable = !!stopOf;
    const chip = chipOf({ going, mapping, mapFailed, suite, doing, passed, failed, notStarted, moved, released, waiting }, cur, notes, green);
    // Release reuses a passed release-prep of v on main's head, main not moved since (release-run); else it runs the
    // suite first. It reads the state the run's end holds (endState while the map runs, relend() in release-prep.sh), as
    // release-run does (relstart()): a passed suite whose status post failed ends refused, and Release runs it again.
    const reuse = passed && !moved && cur.step === 'release-prep' && (cur.endState ?? cur.state) === 'passed';
    return { cur, going, closing, mapping, mapFailed, suite, doing, openSuiteState, passed: passed && !moved, failed, notStarted, moved, released, reuse, skipped, waiting, stoppable, stopOf, notesClosed, chip };
  }

  // Whether Release anyway shows (s: stateOf()'s state; head: main's head; notes: whether v has notes): release-prep's
  // red result on main's head with notes and a valid version. None while the run still makes the coverage map or still
  // gives back its box (closing): it holds the release lock, which refuses the release.
  function anywayOf(s, head, notes, v) {
    return !!(s.failed && !s.going && !s.closing && overRed(s.cur) && s.cur.sha === head && notes && VERSION.test(v));
  }

  // What Release <v> waits for (s: stateOf()'s state; run: the last release run; notes: whether v has notes; green: a
  // full test run that passed on main's head), the first that applies; '' when it can run.
  function waitsOf(v, m, s, run, notes, green) {
    return !VERSION.test(v) ? 'needs a version such as 1.2.0'
      : releasedAlready(m, s, v) ? `v${v} is already released`
        : !notes ? `needs the release notes draft ${v}.md in the state folder`
          : s.mapping ? `the run of ${run.version} makes the coverage map`
          : s.going && !s.suite ? `${run.step} of ${run.version} ${s.doing.said}`
          : s.going ? `the suite is running${filesDone(run)}`
          : s.closing ? `the run of ${run.version} still ends`
            : s.failed ? `the suite failed: ${failures(s.cur)}`
              : !s.passed && !green ? `needs the whole suite to succeed on main's head (${short(m.head)})` : '';
  }
  // The files done of all of a run under way, as " (N of M files)", else ''.
  function filesDone(run) {
    const prog = run.files && typeof run.files === 'object' ? run.files : {};
    return num(prog.done) && num(prog.of) && prog.of > 0 ? ` (${prog.done} of ${prog.of} files)` : '';
  }
  // A failed run's failures, "N failure(s)": its failed count, else its failed cases.
  function failures(c) {
    const bad = num(c.failed) ? c.failed : list(c.cases).length;
    return `${bad} ${bad === 1 ? 'failure' : 'failures'}`;
  }

  // done: the chip's word of a step that is done, when it is not Done.
  function step(ctx, name, { state, label, done, n = 3 }, line, ...more) {
    const h = ctx.h, li = h('li', 'row section-box'), head = h('div', 'section-head');
    li.dataset.step = name.toLowerCase().replace(/\s+/g, '-');
    li.dataset.state = state;
    const title = { 'Release notes': '1. Release notes', 'Full suite': '2. Full test suite', 'Deployment test': '3. Deployment test', Release: `${n}. Release` };
    const [status, tone] = STATUS[state];
    head.append(h('span', 'step-name', title[name]), ctx.chip(label || (state === 'done' && done) || status, tone));
    const text = typeof line === 'string' ? h('span', null, line) : line;
    text.classList.add('release-line');
    li.append(head, text, ...more.filter(Boolean));
    return li;
  }

  function fileResult(x, failed, flaky = 0) {
    const f = x.files && typeof x.files === 'object' ? x.files : {};
    const of = num(f.of) && f.of > 0 ? f.of : null;
    const names = Array.isArray(failed) ? failed
      : Array.isArray(f.failed) ? f.failed : [...new Set(list(x.cases).map((c) => String(c).split(': ')[0]))];
    const flakyN = num(f.done) && num(flaky) && f.done >= names.length + flaky ? flaky : 0;
    const passed = num(f.done) ? Math.max(0, f.done - names.length - flakyN) : 0;
    const label = of && num(f.done) ? `${f.done}/${of}${names.length ? ` · ${names.length} failed` : ''}` : '';
    return { done: f.done, of, names, flaky: flakyN, passed, label };
  }

  // A finished suite with file totals shows the counts in its heading and the breakdown in a bar.
  function counts(ctx, x, going, result) {
    const { text: T, h } = ctx, out = [], f = result || fileResult(x);
    const { of, names } = f;
    const bad = names.length ? [T.count(names.length, 'failed', 'bad')] : [];
    if (going && of !== null && num(f.done)) {
      const p = h('p', 'row-meta fact-row');
      p.dataset.figure = 'progress';
      p.append(T.measure('Test files', f.done, `${of} done`), ...bad);
      out.push(p);
    } else if (result?.label) {
      out.push(window.DASH_APP.use('metrics-spark').segbar(ctx, [
        ['bench-fill-ok', f.passed, 'Passed'],
        ['bench-fill-warn', f.flaky, 'Flaky'],
        ['bench-fill-bad', names.length, 'Failed'],
        ['release-left', of - f.done, 'Not run'],
      ], `${f.done} of ${of} files done, ${f.passed} passed, ${names.length} failed${f.flaky ? `, ${f.flaky} flaky` : ''}`));
    } else if (num(f.done)) {
      const p = h('p', 'row-meta fact-row');
      p.append(T.count(f.done, f.done === 1 ? 'file done' : 'files done'), ...bad);
      out.push(p);
    }
    if (result) return out;
    if (names.length) {
      const ul = h('ul', 'release-cases');
      ul.dataset.list = 'failed';
      names.forEach((c) => ul.append(h('li', null, String(c))));
      out.push(ul);
    }
    // The cases stopped at their file's time limit (the run's timedout), each said as timed out, not as a plain failure.
    const late = list(x.timedout);
    if (late.length) {
      const ul = h('ul', 'release-cases');
      ul.dataset.list = 'timedout';
      late.forEach((c) => ul.append(h('li', null, `${c}: timed out`)));
      out.push(ul);
    }
    return out;
  }

  // A run under way: its progress (counts()). While its failed cases run again (the record's rerun), the failed cases
  // whose rerun has ended of them all (#1875), what runs now, its own progress and when it last moved, then the first
  // run's result, not as the progress.
  function rerunLines(h, ctx, run) {
    const r = run.rerun && typeof run.rerun === 'object' && num(run.rerun.round) ? run.rerun : null;
    const T = ctx.text;
    if (!r) return counts(ctx, run, true);
    const p = h('p', 'row-meta fact-row');
    p.dataset.figure = 'rerun';
    p.append(T.measure('Running the failed cases again', num(r.judged) ? r.judged : 0, `${num(r.total) ? r.total : '?'} cases done`));
    if (r.case) p.append(h('span', null, 'now'), T.named('test', String(r.case)));
    if (typeof r.at === 'string') { const t = h('span', null, 'last moved '); t.append(ctx.since(r.at, ' ago')); p.append(t); }
    const first = h('p', 'row-meta', 'First run:');
    first.dataset.figure = 'first-run';
    return [p, ...counts(ctx, r, true), first, ...counts(ctx, run, false)];
  }

  // Keep the wait state even when the last fix has landed or the operator stopped the wait.
  function fixNext(run, { fixes, failed }) {
    if (run.waitStopped) return 'The wait was stopped. The suite does not run again by itself.';
    const closed = list(run.fixes).filter((f) => f?.state === 'closed').map((f) => f.issue ? '#' + f.issue : f.card);
    if (closed.length) return `${closed.join(', ')} closed without landing. The release waits for the Foreman.`;
    if (fixes.length) {
      const covered = new Set(fixes.flatMap((f) => list(f.files)));
      if (fixes.length === 2 && failed.every((r) => covered.has(r.file))) {
        return `Two fix cards cover all ${failed.length} failed files. When both have landed, the suite starts again by itself.`;
      }
      return 'The suite runs again when every fix has landed.';
    }
    if (run.restarted) return 'The suite runs again now.';
    if (list(run.fixes).length) return 'Every fix has landed. The suite runs again when their commits are on the branch it tests and no other card is open.';
    return 'The release waits for the suite to pass on the latest commit.';
  }

  function reasonsList(h, why, repoUrl = null) {
    if (!why.length) return null;
    const ul = h('ul', 'release-reasons');
    ul.dataset.list = 'reasons';
    why.forEach((r) => ul.append(window.DASH_APP.text.fill(h('li', 'reason'), String(r), repoUrl, new Set(), 'why')));
    return ul;
  }

  // The changes since the tag: closed, "Show N changes"; open, one line each, newest first, PAGE at a time.
  function changes(h, ctx, rec, m) {
    const all = list(m.commits).map((c) => change(c.subject));
    const n = num(m.count) ? m.count : all.length;
    if (!n) return null;
    const box = h('details', 'release-changes');
    box.dataset.list = 'changes';
    box.open = opened.has(rec.repo);
    box.append(h('summary', 'btn btn-sm btn-quiet', `Show ${n} ${n === 1 ? 'change' : 'changes'}`));
    box.addEventListener('toggle', () => { if (box.open) opened.add(rec.repo); else opened.delete(rec.repo); });
    const ul = h('ul', 'rows compact');
    const url = typeof rec.url === 'string' ? rec.url : '';
    const line = (c) => {
      const li = h('li', 'row release-change');
      if (c.issue) li.append(ctx.issueLink({ issue: c.issue, url: url ? `${url}/issues/${c.issue}` : null }), ' ');
      const t = h('span', 'release-change-title', c.title);
      t.title = c.title;
      li.append(t);
      return li;
    };
    // A change is keyed by its issue and title (a second one the same by its place after it). The fold is drawn in
    // place (ctx.patch), but its Show more box is put in anew at each draw: its buttons page this draw's changes, into
    // the list on the page (the box's list) once the box is there.
    const seen = new Map(), keyed = all.map((c) => { const k = `${c.issue || ''}|${c.title}`, n = seen.get(k) || 0; seen.set(k, n + 1); return { c, k: n ? `${k}#${n}` : k }; });
    let more = null;
    const into = () => (more && more.isConnected && more.previousElementSibling && more.previousElementSibling.matches('ul') ? more.previousElementSibling : ul);
    more = ctx.more(`changes:${rec.repo}`, keyed, (cs) => ctx.list(into(), cs, (x) => x.k, (x) => line(x.c)), PAGE);
    box.append(ul, more);
    if (n > all.length) box.append(h('p', 'board-from', `${n - all.length} older ${n - all.length === 1 ? 'change is' : 'changes are'} not listed here.`));
    return box;
  }

  // The Pulse pane's link, ?notesOf=<project>&notes=<version>#release-notes. At a project's first draw, while that version's
  // draft is in the state folder (its drafts), the version goes in the field of the project notesOf names (of each
  // project when notesOf is unset); the other projects keep their next version, and a later draw changes no field.
  const drawnOnce = new Set(); // repos drawn at least once
  function linked(ctx, rec) {
    if (drawnOnce.has(rec.repo)) return;
    drawnOnce.add(rec.repo);
    const v = ctx.param('notes'), of = ctx.param('notesOf');
    if (typed.has(rec.repo) || !v || !VERSION.test(v) || (of && of !== rec.repo)) return;
    if (Array.isArray(rec.release.drafts) && rec.release.drafts.includes(v)) typed.set(rec.repo, v);
  }
  // The id release-notes (the anchor of the Pulse pane's link) is on the notes of the project ?notesOf= names; with none, of
  // the first project whose field holds the version ?notes= names, else of the first project of the list that shows
  // notes. Set on each draw of the list and on each row a typed version draws again.
  function markNotes(ul, ctx) {
    ul.querySelectorAll('#release-notes').forEach((n) => n.removeAttribute('id'));
    const of = ctx.param('notesOf'), v = ctx.param('notes'), cards = Array.from(ul.children);
    const card = of ? cards.find((li) => li.dataset.project === of)
      : (v && cards.find((li) => typed.get(li.dataset.project) === v && li.querySelector('.release-notes'))) || ul;
    const notes = card ? card.querySelector('.release-notes') : null;
    if (notes) notes.id = 'release-notes';
  }
  // The page scrolls to those notes the first time they are drawn while the address ends #release-notes: the browser
  // finds no such id as the page loads, before the panel is drawn. It scrolls after the next arrange() (ctx.arranged),
  // once the panel is cut to its length, also when a page scroll holds that arrange() until the scroll ends. Scrolled
  // before the cut, notes in a row past the panel's length were left below it, in the panel's own scroll area.
  let scrolled = false;
  function scrollToNotes(el, ctx) {
    if (scrolled || window.location.hash !== '#release-notes' || !el.querySelector('#release-notes')) return;
    el.querySelector('#release-notes').closest('details').open = true;
    scrolled = true;
    ctx.arranged(() => { const at = el.querySelector('#release-notes'); if (at && typeof at.scrollIntoView === 'function') at.scrollIntoView({ block: 'start' }); });
  }

  function record(rec, ctx, suitesAll, multiple) {
    const h = ctx.h, m = rec.release, card = h('li', 'row release-record');
    const repoUrl = ctx.text.repoOf({ repoUrl: rec.url });
    card.dataset.project = String(rec.repo || '');
    card.dataset.key = `release:${card.dataset.project}`;
    linked(ctx, rec);
    const suites = list(suitesAll), run = suites.find((x) => x && x.kind === 'release') || null;
    drawnFrom.set(rec.repo, [rec, suitesAll, run]);
    const full = suites.find((x) => x && x.kind === 'full test' && x.ended === null) || null;
    const green = greenOf(suites, m.head);
    const v = (typed.has(rec.repo) ? typed.get(rec.repo) : String(m.next || '')).trim();
    // The notes release writes into its release commit, of the version in the field, the one typed too: the draft saved
    // in the state folder (drafts: each version with one), else a docs/releases/<version>.md already on main (written:
    // each version with one), which release keeps as it is (hasNotes()).
    const drafted = Array.isArray(m.drafts) && m.drafts.includes(v);
    const notes = hasNotes(m, v);
    const s = stateOf(notes, run, v, m, green);
    const tests = window.DASH_APP.use('failed-tests');
    const data = tests.groups(s.cur && s.cur.ended !== null ? s.cur : {});
    const bad = data.failed.length, flaky = s.passed || s.failed ? data.flaky.length : 0, open = data.fixes.length;
    const summary = s.failed && bad > 0;
    if (summary) card.classList.add('release-red');
    const head = h('div', 'release-head section-box'), info = h('div', 'release-info');
    const tag = ctx.chip(m.tag ? `Current tag: ${m.tag}` : 'No release yet', 'quiet');
    tag.dataset.figure = 'tag';
    const since = m.tag && !summary ? ` since ${m.tag}` : '';
    const count = ctx.chip(num(m.count) ? `${m.count} ${m.count === 1 ? 'commit' : 'commits'}${since}` : 'Commits not counted', 'info');
    count.dataset.figure = 'count';
    if (summary && m.tag) {
      if (multiple) info.append(ctx.chip(rec.repo, 'quiet'));
      info.append(h('strong', null, m.tag.replace(/^v/, '') + ' to'));
    }
    else info.append(h('strong', null, String(rec.repo || '')), tag, h('span', 'muted-xs', '→ Next version:'));
    // A release made with no suite run (`release-run skip`: the record's skipped) says so.
    if (run && run.skipped && typeof run.skipped === 'object') {
      const sk = h('span', 'board-from', 'released without the test suite');
      sk.dataset.figure = 'skipped';
      info.append(sk);
    }
    // Each reason of the last run that ended, under its step, only when that run was of the version in the field.
    const why = [[], [], [], []];
    const files = [...data.failed, ...data.flaky];
    if (run && run.ended !== null && run.version === v) list(run.reasons).forEach((r) => {
      const index = stepOf(String(r), run, files);
      if (index !== null) why[index].push(r);
    });
    // 1. The notes.
    const notesFailed = why[0].length > 0 && run.state === 'refused';  // why holds reasons only of an ended run of v
    // Stop: the run waits on the card and has no process; the stop ends the wait, so nothing starts when the card lands.
    const waitStop = () => {
      if (!s.stoppable) return null;
      const stop = h('button', 'btn', 'Stop');
      stop.type = 'button'; stop.dataset.act = 'release-stop'; stop.dataset.focus = `release:${rec.repo}:stop`;
      stop.title = 'End the wait: nothing starts when the card lands, or when the other open cards end. The card itself is not closed.';
      const box = h('div', 'release-stop');
      if (s.stopOf !== v) {
        const other = h('p', 'row-meta', `Release ${s.stopOf} waits on its notes card. Conveyor runs no other version until that wait ends. Stop ends it.`);
        other.dataset.figure = 'stop-other';
        box.append(other);
      }
      box.append(ctx.twice(stop, 'final', 'Click again to stop the wait', () => send(ctx, rec.repo, ['stop', String(run.since)], 'The run no longer waits for the card.', { btn: stop, focus: stop.dataset.focus })));
      return box;
    };
    let s1;
    if (s.waiting) {
      // A wait an older engine left: the card that adds the draft to main. Nothing starts the run again when it lands.
      const p = h('p', 'row-meta', 'An older version of Conveyor started this card. The suite does not run by itself when it lands: Stop ends the wait.');
      p.dataset.figure = 'notes-card';
      s1 = step(ctx, 'Release notes', { state: 'now' }, `docs/releases/${v}.md on main: card ${s.waiting} adds the notes draft`, p, waitStop());
    } else if (s.notesClosed) {
      s1 = step(ctx, 'Release notes', { state: 'failed' }, `docs/releases/${v}.md on main: missing: card ${s.notesClosed} was closed before it landed. Draft notes writes them again`, waitStop());
    } else {
      s1 = step(ctx, 'Release notes', { state: notes ? 'done' : notesFailed ? 'failed' : 'todo' },
        summary && notes ? 'Drafted and checked.' : drafted ? `${v}.md in the state folder: drafted`
          : notes ? `docs/releases/${v}.md on main: written` : `${v}.md in the state folder: missing: Draft notes writes it`,
        reasonsList(h, why[0], repoUrl), waitStop());
    }
    // The notes of a version that has them, to read, edit and save (#release-notes: parts/release-notes.js).
    const tools = h('div', 'release-tools');
    if (notes && VERSION.test(v)) {
      const preview = h('details', 'release-preview');
      preview.append(h('summary', summary ? 'btn' : 'btn btn-sm btn-primary', summary ? 'Preview & edit notes' : 'Preview & Edit Notes'),
        window.DASH_APP.use('release-notes', {}).notesPart(ctx, rec.repo, v, drafted, m, run));
      tools.append(preview);
    }
    const ch = changes(h, ctx, rec, m);
    if (ch) tools.append(ch);
    if (tools.childElementCount) s1.append(tools);
    // 2. The whole suite on main's head.
    const ci = rec.remoteCi && typeof rec.remoteCi === 'object' ? rec.remoteCi : null;
    const ciView = window.DASH_APP.use('board-push-view', { S: { ctx }, num: (x) => (num(x) ? x : null), short });
    const ciPrep = !s.going && run && run.ended !== null && run.version === v && run.step === 'release-prep' && run.state === 'refused'
      ? why[1].find((r) => /^refused before the suite; remote CI\b/i.test(String(r))) || '' : '';
    const ciPrepKind = /remote CI .*is red:/i.test(ciPrep) ? 'red' : /remote CI .*is pending:/i.test(ciPrep) ? 'pending' : '';
    const go = h('div', 'release-go');
    // four: the step Deployment test shows, of a project with a workflow chosen for it. With none, also once it is cleared
    // while a test runs, Release shows that test, for which it waits, and Stop stands where a release's other steps have it.
    const dep = ACTIONS.deployOf(s.cur), four = !!rec.deployWorkflow, depStep = !!(four && dep && dep.running);
    const done = four ? 'Passed' : ''; // beside a deployment test, which passes or fails too
    let s2, depStop = null; // depStop: Stop, in the step Deployment test while that test runs
    if (s.going && s.suite && ACTIONS.isActions(run)) {
      const ar = ACTIONS.runParts(h, ctx, run, { repo: rec.repo, version: v }, send);
      s2 = step(ctx, 'Full suite', { state: s.openSuiteState, done }, ar.line, ...ar.extra);
    } else if (s.going) {
      const line = h('span', null, s.mapping ? `${s.mapFailed ? 'Failed' : 'Passed'} on ${short(run.sha)} · makes the coverage map · `
        : s.suite ? `Running on ${short(run.sha) || 'main\'s head'} · `
        : dep && dep.running ? `${s.openSuiteState === 'failed' ? 'Failed' : 'Passed'} on ${short(run.sha)} · ` : `${run.step} of ${run.version} ${s.doing.said} · `);
      if (typeof run.since === 'string') line.append(ctx.since(run.since, ' so far'));
      const stop = h('button', depStep ? 'btn btn-final' : 'btn', 'Stop');
      stop.type = 'button'; stop.dataset.act = 'release-stop'; stop.dataset.focus = `release:${rec.repo}:stop`;
      stop.title = inDeploy(run) ? 'Cancel the deployment test on GitHub and end this release run.' : 'End this run\'s processes. Nothing else of Conveyor stops.';
      const moved = s.suite && run.moved === true ? h('p', 'warn-note', 'Main moved while the suite runs: a card landed, so the suite does not test the new main.') : null;
      const lines = machineLines(h, ctx, run, false);
      const stopBox = h('div', 'release-stop');
      if (run.version !== v) {
        const other = h('p', 'row-meta', s.mapping ? `The run of release ${run.version} makes the coverage map. Stop stops it.`
          : s.suite ? `The suite of release ${run.version} runs. Stop stops it.`
          : `${run.step} of ${run.version} ${s.doing.said}. Stop stops it.`);
        other.dataset.figure = 'stop-other';
        stopBox.append(other);
      }
      const stopTwice = ctx.twice(stop, 'final', 'Click again to stop the run', () => send(ctx, rec.repo, ['stop', String(run.version)], 'The run is stopped.', { btn: stop, focus: stop.dataset.focus }));
      if (depStep) depStop = stopTwice;
      else go.append(stopTwice);
      if (lines.length) {
        const sl = h('span', 'board-from', run.machine.kind === 'devbox' ? 'Stops the run on the devbox and gives the box back.' : 'Stops the run on the box.');
        sl.dataset.figure = 'stop-line';
        stopBox.append(sl);
      }
      // While the map is made, the suite's counts are its result.
      s2 = step(ctx, 'Full suite', { state: s.openSuiteState, done }, line, ...lines, modeLine(h, run, !s.mapping),
        ...(s.mapping ? counts(ctx, run, false) : rerunLines(h, ctx, run)), moved, stopBox.childElementCount ? stopBox : null);
    } else if (s.notStarted) {
      // A run that did not start: its failed step's chip says why, with one fix line, and the two ways on.
      // On this machine (its worktree could not be made) the machine's chips are not shown, so the reason is listed, and
      // running on this machine instead is no way on.
      const mc = s.cur.machine, reason = String(mc && mc.reason || ''), remote = !!(mc && typeof mc === 'object' && mc.kind !== 'local');
      const fix = h('p', 'row-meta', /not logged in to namespace/i.test(reason)
        ? 'Run devbox login once in a terminal on the build machine, then press Run suite again.'
        : `Fix the cause named in the ${remote ? 'failed step' : 'reason'}, then press Run suite again.`);
      fix.dataset.figure = 'machine-fix';
      let here = null;
      if (remote) {
        here = h('button', 'btn', 'Run on this machine instead');
        here.type = 'button'; here.dataset.act = 'run-here'; here.dataset.focus = `release:${rec.repo}:run-here`;
        here.title = 'Run the whole suite on this machine, whatever the rule says. It releases nothing.';
        here.disabled = !VERSION.test(v);
        ctx.twice(here, 'spend', 'Click again to run the suite on this machine', () => {
          if (VERSION.test(v)) send(ctx, rec.repo, ['prep', v, '--machine', 'local'], 'The suite runs on this machine.', { btn: here, focus: here.dataset.focus });
        });
      }
      s2 = step(ctx, 'Full suite', { state: 'failed' }, `Not started on ${(mc && mc.name) || 'its machine'}`, ...machineLines(h, ctx, s.cur, true), fix,
        remote && reason ? null : reasonsList(h, reason ? [reason] : why[1], repoUrl), here);
    } else if (s.cur && s.failed && ACTIONS.isActions(s.cur)) {
      const af = ACTIONS.failedParts(h, ctx, s.cur, data, { repo: rec.repo, version: v }, send);
      s2 = step(ctx, 'Full suite', { state: 'failed' }, af.line, ...af.extra, reasonsList(h, why[1], repoUrl));
    } else if (s.cur && (s.passed || s.failed || s.moved)) {
      const c = s.cur, line = h('span', null, `${s.failed ? 'Failed' : 'Passed'} on ${short(c.sha)}`);
      if (typeof c.ended === 'string') line.append(' · ', ctx.since(c.ended, ' ago'));
      if (s.moved) line.append(' · main has moved since');
      // Whether the run reused a green run and ran no test (#44), reran some files and kept the files that passed in an
      // earlier run (#43), or ran the whole suite.
      const u = c.reused && typeof c.reused === 'object' && Array.isArray(c.reused.ran) && num(c.reused.kept) ? c.reused : null;
      const files = (n) => `${n} ${n === 1 ? 'file' : 'files'}`;
      const scope = h('span', null, !u ? 'Ran the whole suite'
        : !u.ran.length ? `Reused the green run of ${typeof u.time === 'string' ? ctx.clock(u.time) : 'an earlier time'} on ${short(u.sha)}`
          : `Reran ${files(u.ran.length)}, reused ${u.kept} from ${short(u.sha)}`);
      scope.dataset.figure = 'suite-scope';
      line.append(' · ', scope);
      const mode = modeLine(h, c, false, true), ms = machineSaid(c, false);
      if (mode) line.append(' · ', mode);
      if (ms) line.append(` · Machine: ${ms.m.name || ms.m.kind}`);
      const result = fileResult(c, summary || flaky ? data.failed.map((row) => row.file) : null, summary || flaky ? flaky : 0);
      if ((summary || flaky) && result.label && result.done >= bad + flaky) {
        line.title = line.textContent;
        line.replaceChildren(`${result.passed} of ${result.of} files passed${result.flaky ? ` and ${result.flaky} ${result.flaky === 1 ? 'is' : 'are'} flaky` : ''}.`);
        if (c.ended) line.append(' Ended ', ctx.since(c.ended, ' ago'), '.');
      }
      const status = { state: s.failed ? 'failed' : s.moved ? 'todo' : 'done', done,
        label: summary ? `${bad} ${bad === 1 ? 'file fails' : 'files fail'}` : result.label };
      s2 = step(ctx, 'Full suite', status, line, ...counts(ctx, c, false, result),
        ms && machineSteps(h, ctx, ms.m, false, s.failed), reasonsList(h, why[1], repoUrl));
    } else if (ciPrep && ciPrepKind && ci && ci.mode === 'on' && ci.state === ciPrepKind) {
      const rest = why[1].filter((r) => r !== ciPrep);
      s2 = step(ctx, 'Full suite', { state: 'failed', label: 'Stopped' },
        ciView.releaseCiNote(ci, ciPrepKind === 'red' ? 'prep-red' : 'prep-pending'),
        ciView.remoteCiStrip(rec, { context: 'release-prep' }), reasonsList(h, rest, repoUrl));
    } else if (green && !s.skipped) {
      s2 = greenStep(h, ctx, green, s.cur, why[1], repoUrl);
    } else {
      s2 = step(ctx, 'Full suite', { state: why[1].length ? 'failed' : 'todo' }, `Not run on main's head (${short(m.head)})`, reasonsList(h, why[1], repoUrl));
    }
    if (full) {
      const p = h('p', 'row-meta', `A full test run is under way${full.sha ? ` on ${short(full.sha)}` : ''}`);
      p.dataset.kind = 'full test';
      s2.append(p, ...counts(ctx, full, true));
    }
    // 3. The deployment test (four); Release is then step 4.
    const relDone = releasedAlready(m, s, v);
    const depSt = ACTIONS.deployState(dep, { why: why[3], moved: s.moved, skipped: s.skipped, workflow: rec.deployWorkflow, released: relDone });
    const chip = summary && open && !run.waitStopped ? ctx.chip(`Waits for ${open} ${open === 1 ? 'fix' : 'fixes'}`, 'bad')
      : s.chip === READY && depSt.chip && depSt.block && !relDone ? ctx.chip(depSt.chip, 'bad') : ctx.chip(...s.chip);
    chip.dataset.figure = 'status';
    let sd = null, depLive = []; // depLive: the running test, in the step Release of a project with no step for it
    if (!four && dep && dep.running) {
      const dp = ACTIONS.deployParts(h, ctx, dep, '', depSt, null, null, []), p = h('p', 'row-meta');
      p.append(dp.line);
      depLive = [p, ...dp.extra];
    }
    if (four) {
      const acts = ACTIONS.deployActs(h, ctx, depSt, { repo: rec.repo, version: v, release: dep && dep.release, closing: s.closing }, send);
      const dp = ACTIONS.deployParts(h, ctx, dep, rec.deployWorkflow, depSt, reasonsList(h, why[3], repoUrl), depStop, acts);
      sd = step(ctx, 'Deployment test', depSt, dp.line, ...dp.extra);
    }
    // The tag and the GitHub release. Release waits for Run it again of a test that did not pass, where that is offered.
    const relFailed = !relDone && why[2].length > 0 && run.step === 'release';  // why holds reasons only of an ended run of v
    const waits = waitsOf(v, m, s, run, notes, green) || (depSt.retry ? depSt.block : '');
    const ciPending = !relDone && !!(ci && ci.mode === 'on' && ci.state === 'pending');
    const ciStrip3 = !relDone && ci && ci.mode !== 'unconfigured' ? ciView.remoteCiStrip(rec, { context: 'release' }) : null;
    const state = relDone ? 'done' : relFailed ? 'failed' : depSt.block ? 'waiting' : ciPending ? 'now' : waits ? 'waiting' : 'ready';
    const actFail = !!(s.failed && ACTIONS.isActions(s.cur) && !relDone && VERSION.test(v) && notes && !s.going && !s.closing);
    const s3Label = state === 'waiting' && s.failed && notes && !actFail ? 'Waits for step 2' : state === 'now' ? 'Waiting on checks' : '';
    const s3 = step(ctx, 'Release', { state, label: s3Label, n: sd ? 4 : 3 },
      relDone ? `v${v} is tagged and on GitHub`
        : summary ? ctx.text.fill(h('span'), `Creates the tag v${v} and publishes the notes.`)
        : ctx.text.fill(h('span'), `Conveyor creates the tag \`v${v}\` and publishes the GitHub release with the notes from step 1.`, null, new Set(), 'why'),
      ciPending ? ciView.releaseCiNote(ci, 'candidate-pending') : null, ciStrip3,
      depSt.block && !relDone ? h('p', 'row-meta', `Blocked: ${depSt.block}`) : waits && !relDone && (!summary || !notes || actFail || s.going || s.closing) ? h('p', 'row-meta', `Blocked: ${actFail && ACTIONS.sha7(s.cur.sha) ? `the suite failed on ${ACTIONS.sha7(s.cur.sha)}` : waits}`) : null,
      ...depLive, reasonsList(h, sd ? why[2] : why[2].concat(why[3]), repoUrl)); // with no step for it, why the last run's test refused it
    // What Release does with the suite: uses the green suite run, or runs it first (about as long as the last run took).
    let suiteSaid = '';
    if (notes && s.passed) {
      const c = s.cur, took = Date.parse(c.ended) - Date.parse(c.since);
      suiteSaid = s.reuse ? `Uses the suite that passed at ${ctx.clock(c.ended)} on ${short(c.sha)}`
        : `Runs the suite first${took >= 60000 ? ` (about ${ctx.dur(took / 1000)})` : ''}`;
      const p = h('p', 'row-meta', suiteSaid);
      p.dataset.figure = 'suite-use';
      s2.append(p);
    } else if (notes && green && !s.failed && !s.skipped) {
      suiteSaid = `Uses the full test suite that passed on ${short(green.sha)}`;
      const p = h('p', 'row-meta', suiteSaid);
      p.dataset.figure = 'suite-use';
      s2.append(p);
    }
    const actions = h('div', 'release-tools');
    if (!summary || actFail) s3.append(actions);
    const steps = h('ol', sd ? 'rows release-steps release-four' : 'rows release-steps');
    steps.append(...[s1, s2, sd, s3].filter(Boolean));
    // The run button (its label follows the state) sends release-run prep
    // <version>, which releases nothing; Release <version> sends release-run <version> (the green suite run, or the
    // suite first, then the tag and the GitHub release). A failed suite shows the overrides alone.
    // Otherwise Release is disabled until the version has notes (its draft in
    // the state folder, or notes on main) and the suite passed on main's head, and its text says what it waits for.
    const input = h('input', 'release-version');
    input.type = 'text'; input.setAttribute('aria-label', 'Version to release'); input.dataset.field = 'version';
    input.value = typed.has(rec.repo) ? typed.get(rec.repo) : String(m.next || '');
    if (summary) input.size = Math.max(1, input.value.length);
    const [label, ask, title, what] = s.moved ? ['Run again on the new main', 'Click again to run the suite on the new main',
      'Run the whole suite on main\'s head. It releases nothing.', 'The suite runs again on the new main.']
      : !notes ? ['Draft notes', 'Click again to draft the notes', `release-prep writes a draft of the release notes to ${v}.md in the state folder, then runs the whole suite on main's head. It releases nothing. The release writes the draft as docs/releases/${v}.md.`, 'The notes draft is being written, then the suite runs.']
      : [s.passed || s.failed || s.notStarted ? 'Run suite again' : 'Run the full test suite', 'Click again to run the suite', 'Run the whole suite on main\'s head. It releases nothing.', 'The suite is running.'];
    const btn = h('button', summary ? 'btn' : 'btn btn-primary', label);
    btn.type = 'button'; btn.dataset.act = 'release-prep'; btn.dataset.focus = `release:${rec.repo}:prep`; btn.title = title;
    btn.disabled = s.going || s.closing || !VERSION.test(v);
    input.addEventListener('input', () => {
      const at = input.selectionStart, [r, su] = drawnFrom.get(rec.repo) || [rec, suitesAll], row = input.closest('.release-record');
      typed.set(rec.repo, input.value);
      const fresh = record(r, ctx, su, multiple), field = fresh.querySelector('[data-field="version"]');
      if (!row) return;
      const list = row.parentNode;
      row.replaceWith(fresh);
      markNotes(list, ctx);
      ctx.focusQuiet(field);
      if (at !== null) field.setSelectionRange(at, at);
    });
    const start = (args, what, suite, fb) => {
      if (!suite) { send(ctx, rec.repo, args, what, fb); return; }
      asking.set(rec.repo, { v, args, what, fb }); ctx.redraw();
    };
    ctx.twice(btn, 'spend', ask, () => {
      if (VERSION.test(v)) start(['prep', v], what, true, { btn, focus: btn.dataset.focus, running: !notes ? 'Drafting' : 'Starting', done: 'Started' });
    });
    for (const parent of summary && !actFail ? [] : actFail ? [actions] : [go, actions]) {
      const top = parent === go;
      const rel = h('button', top ? 'btn' : 'btn btn-primary', waits && top ? `Release ${v}: ${waits}` : `Release ${v}`);
      rel.type = 'button'; rel.dataset.act = 'release'; rel.dataset.focus = `release:${rec.repo}:release${top ? '' : '-step'}`; rel.disabled = !!waits;
      rel.title = waits ? `Release ${v} waits: ${waits}.` : `${suiteSaid}, then make the tag v${v} and the GitHub release.`;
      parent.append(ctx.twice(rel, 'spend', `Click again to release ${v}. ${suiteSaid}.`, () => {
        if (!waits) start([v], `Release ${v} started.`, !s.reuse && !(green && !s.passed), { btn: rel, focus: rel.dataset.focus, running: 'Starting', done: 'Started' });
      }));
    }
    if (anywayOf(s, m.head, notes, v)) {
      const c = s.cur, files = c.files && typeof c.files === 'object' ? list(c.files.failed).map(String) : [], named = list(c.cases).map(String);
      const ask = `Click again: release ${v} over this failed suite, with no new suite run. ${rec.deployWorkflow ? 'The deployment test must still pass: it runs on GitHub first, unless it passed on this commit. ' : ''}${files.length ? `Failed files: ${files.join(', ')}. ` : ''}`
        + `${named.length ? `Failed cases: ${named.join(', ')}.` : 'The run named no failed case.'}`;
      for (const parent of summary ? [go] : [go, actions]) {
        const any = h('button', 'btn', 'Release anyway');
        any.type = 'button'; any.dataset.act = 'release-anyway'; any.dataset.focus = `release:${rec.repo}:anyway${parent === go ? '' : '-step'}`;
        any.title = `Make the tag v${v} and the GitHub release over this failed suite. Its status stays failed, and the release says who released it over which failures.`;
        parent.append(ctx.twice(any, 'final', ask, () => send(ctx, rec.repo, ['anyway', v], `Release ${v} started over the failed suite.`, { btn: any, focus: any.dataset.focus })));
      }
    }
    info.append(input, count, chip);
    go.prepend(btn);
    head.append(info, go);
    const sk = skipOf(run, v, m.tag);
    if (sk) {
      const sv = sk.version, skip = h('button', 'btn', 'Release without tests');
      skip.type = 'button'; skip.dataset.act = 'release-skip'; skip.dataset.focus = `release:${rec.repo}:skip`; skip.dataset.arm = `release-skip:${rec.repo}:${sv}`;
      skip.disabled = !!sk.why || out.has(rec.repo);
      skip.title = sk.why ? `Release without tests ${sk.why}.`
        : `Make the tag v${sv} and the GitHub release with no test suite run, no remote checks and no deployment test. The release says who released it without them.`;
      ctx.twice(skip, 'final', `Release ${sv} without tests: click again`, () => {
        if (!sk.why && !out.has(rec.repo)) send(ctx, rec.repo, ['skip', sv], `Release ${sv} started without the test suite.`, { btn: skip, focus: skip.dataset.focus });
      });
      const box = h('div', 'release-skip');
      box.append(skip);
      const skipNote = h('span', 'section-sub release-skip-note', 'Release without tests skips the local full suite, remote checks and the deployment test.');
      if (summary) go.append(box, skipNote);
      else { actions.append(box); s3.append(skipNote); }
    }
    const answer = said.get(rec.repo);
    if (answer && (answer.since !== run?.since || answer.ended !== run?.ended)) said.delete(rec.repo);
    else if (answer && answer.text) {
      const t = h('span', 'undo-line', answer.text);
      t.setAttribute('role', 'status');
      go.append(t);
    }
    // The diff scan's warnings follow the controls and never disable Release (parts/release-scan.js).
    const scan = window.DASH_APP.use('release-scan', { list }).scanPart(ctx, m.patternWarnings, rec);
    card.append(head);
    if (m.versionCommandMissing === true) {
      card.append(ctx.text.fill(h('p', 'warn-note'),
        'The release will tag the commit and write release notes. Your version files will stay unchanged. To update them, set `release.versionCommand` in `.conveyor/project.json`.',
        null, new Set(), 'why'));
    }
    card.append(...(scan ? [scan] : []), steps);
    if (summary) {
      const next = fixNext(run, data);
      if (!open && list(run.fixes).length && !data.blocked) card.append(ctx.text.fill(h('p', 'failed-box'), next));
      else {
        const again = h('button', 'btn btn-primary', 'Run full test suite');
        again.type = 'button'; again.dataset.focus = `release:${rec.repo}:prep-summary`;
        again.disabled = btn.disabled;
        ctx.twice(again, 'spend', ask, () => start(['prep', v], what, true, { btn: again, focus: again.dataset.focus, running: 'Starting', done: 'Started' }));
        card.append(tests.action(ctx, rec, data, next, again));
      }
      card.append(tests.group(ctx, rec.repo, data.failed, false, s.cur));
    }
    if (flaky) card.append(tests.group(ctx, rec.repo, data.flaky, true, s.cur));
    // The question shows while it is of the version in the field and the button pressed can still run: no run under
    // way, and Release waiting for nothing.
    const a = asking.get(rec.repo);
    if (a && a.v === v && !(a.args[0] === 'prep' ? btn.disabled : waits)) {
      // The rule's machine, and when its last run ended: the record keeps only the newest run, so that is the run of this
      // very machine (same kind and name; a run on another box or here says nothing of it).
      const rule = ruleOf(rec.suiteMachine), lm = run && run.machine && typeof run.machine === 'object' ? run.machine : null;
      card.append(modeAsk(h, ctx, rec.repo, a, rule, rule && lm && lm.kind === rule.kind && String(lm.name).trim() === rule.name && typeof run.ended === 'string' ? run.ended : null, ruleMode(rec)));
    }
    // A version with no notes says so under the box.
    if (VERSION.test(v) && !notes) {
      const p = h('p', 'row-meta', `${v} has no release notes: ${v}.md is not in the state folder. Draft notes writes it.`);
      p.dataset.figure = 'version-notes';
      card.append(p);
    }
    return card;
  }

  const releasing = (d) => list(d && d.records).filter((r) => r && r.release && typeof r.release === 'object' && r.release.releases === true);

  const mod = {
    id: 'release',
    reads: ['belt'],
    title: 'Release',
    // The panel's rules that use no page, for dashboard-logic.release.test.mjs.
    rules: { stateOf, waitsOf, anywayOf, stepMore, machineSaid, fileResult, stepOf },
    size: 'small',
    tab: 'overview',
    order: 12,
    closed: true,
    anchor: 'release-notes',  // the Pulse pane's link's #release-notes opens the panel at start (app-tabs.js, anchored())
    projects: true,  // filtered by Show (shownData, app-tabs.js); all releasing projects when Show is at all projects
    rows: 'all',
    isEmpty: (d) => !releasing(d).length,
    empty(el, ctx) {
      const one = ctx.only();
      el.append(ctx.state('empty', one ? `${one} does not release with Conveyor.` : 'No project releases with Conveyor.'));
    },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the release state', message)); },
    render(el, d, ctx) {
      const ul = ctx.h('ul', 'rows');
      ul.append(...releasing(d).map((r, _, all) => record(r, ctx, r.suites, all.length > 1)));
      markNotes(ul, ctx);
      // Drawn in place (#1940, ctx.patch): each project's row stays the node it is, with its new text; a button drawn
      // otherwise comes anew (its press acts on this draw), with the focus it had.
      // A button that stands in another step now (Stop and Open on GitHub, as the step Deployment test comes or goes) has
      // the focus there: data-focus names it, or data-url, the run it opens.
      const name = (b) => b.dataset.focus || b.dataset.url, was = document.activeElement, held = el.contains(was) ? name(was) : '';
      ctx.patch(el, [ul]);
      if (held && name(document.activeElement) !== held) {
        const to = [...el.querySelectorAll('button')].find((b) => name(b) === held);
        if (to) ctx.focusQuiet(to);
      }
      window.ACT_FEEDBACK?.sync?.(el);
      scrollToNotes(el, ctx);
    },
  };
  window.DASH_APP.panel(mod);
  window.DASH_APP.panel(window.DASH_APP.use('release-scan', { list }).diffPanel(mod.id, releasing));  // the Tests tab's Diff Scan, of this part and its rows, with this file's list
})();
