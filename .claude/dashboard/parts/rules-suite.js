// SPDX-License-Identifier: Apache-2.0
// The Rules tab's rule "Release suite runs on" (Capacity): the control record's suiteMachine, the machine a release's
// whole suite runs on: this machine, a Namespace Devbox or a Linux box over ssh. A choice is sent as
// `control suite-machine <local | devbox [--size <s>] [--box <name>] | ssh <target> [--dir <d>]>`; Check the box sends
// `suite-machine check --json` and shows each line with its chip. A devbox's check also lists the account's devboxes
// (boxes), which the "Use" choice offers beside "A new box for Conveyor". The Namespace login and the box's test slots are
// the last check's: a devbox is checked once when it is shown, and again with each refresh, at most every 15 s, while
// the login is missing, so a login made in a terminal turns Check on by itself.
// Part of panels/rules.js, which asks for it by name (DASH_APP.use); boot.js loads it before the panels.
(() => {
  'use strict';
  let S, ROWCOPY, num, send, button, post, row, draw, choice, seg, serenaArg, text, suiteDefault;
  const SIZES = ['2x4', '4x8', '8x16', '16x32'];  // the sizes offered; the record's own size is added when it is another
  // A devbox's default size from control-defaults.json via the snapshot (shared suiteDefault() in parts/rules-moves.js).
  const size0 = () => suiteDefault('size');
  const TARGET = /^[A-Za-z0-9._][A-Za-z0-9._@-]*$/;  // control suite-machine's ssh target
  const FOLDER = /^(~|~?\/[A-Za-z0-9._/@+-]*)$/;     // its --dir: ~, a folder under ~/ or a full path
  const AGAIN = 15000;  // ms: how soon a devbox's missing login is read again
  const KINDS = [
    ['local', 'This machine', (n) => `The build machine, ${n === null ? 'its' : n} test slots. The default.`],
    ['devbox', 'Namespace Devbox', () => 'A devbox leased for the run, given back after it.'],
    ['ssh', 'Linux box over ssh', () => 'Any Linux machine the build machine reaches with ssh.'],
  ];
  // The last check: {repo, key (the rule it was for), at, rec (the lines) or error}; OUT: one is under way. An ssh box
  // picked and not yet saved: draft {repo, target, dir}.
  let LAST = null, OUT = false, DRAFT = null, BUSY = false;

  const rec = (c) => (c && c.suiteMachine && typeof c.suiteMachine === 'object' ? c.suiteMachine : { kind: 'local' });
  const kindOf = (c) => (['devbox', 'ssh'].includes(rec(c).kind) ? rec(c).kind : 'local');
  // The size's CPUs: its name is <cpus>x<GB>.
  const cpusOf = (size) => { const m = /^([0-9]+)x[0-9]+$/.exec(size); return m ? Number(m[1]) : null; };
  // The arguments of control suite-machine that make a record's rule.
  function argsOf(m) {
    if (m.kind === 'devbox') {
      // The set-up time goes back with the box (an Undo of a change to this machine), or the Box row loses it.
      return ['devbox'].concat(text(m.size) ? ['--size', m.size] : [], text(m.box) ? ['--box', m.box] : [], Number.isNaN(Date.parse(text(m.setupAt))) ? [] : ['--setup-at', m.setupAt]);
    }
    if (m.kind === 'ssh' && TARGET.test(text(m.target))) return ['ssh', m.target].concat(text(m.dir) ? ['--dir', m.dir] : []);
    return ['local'];
  }
  // The change that puts the record's rule back (the undo of a change of it).
  const undoArgs = (c) => argsOf(rec(c));
  const drafting = () => !!DRAFT && DRAFT.repo === S.d.repo;
  // The last check, when it is for the rule now.
  const last = (c) => (LAST && LAST.repo === S.d.repo && LAST.key === JSON.stringify(rec(c)) ? LAST : null);
  const checked = (c) => (last(c) ? last(c).rec : null);
  // Whether the Namespace login is there: true, false, or null (not read).
  function loggedIn(c) {
    const l = checked(c) && checked(c).needs.find((x) => x.need === 'Namespace login');
    return l ? l.ok === true : null;
  }
  // The test slots of the suite machine for the "Test files at once" note: a devbox's, an ssh box's (as the last check
  // read them, else a devbox's CPUs), else null (this machine: the note says nothing).
  function suiteSlots(c) {
    const k = kindOf(c), got = checked(c) ? num(checked(c).slots) : null;
    if (k === 'local') return null;
    return { kind: k, n: got !== null ? got : k === 'devbox' ? cpusOf(text(rec(c).size)) : null };
  }

  // quiet: the retry of a refresh that drew nothing. It draws neither when it starts nor when its answer is what the
  // last check said, so an open select (Group by) stays open; a changed answer (the login made) is drawn, and so is
  // the end of a retry that a draw happened in (BUSY: that draw showed Check the box off while the retry was out).
  function check(c, quiet) {
    if (OUT) return;
    const repo = S.d.repo, key = JSON.stringify(rec(c)), was = last(c), before = was ? JSON.stringify([was.rec, was.error]) : null;
    OUT = true; BUSY = false;
    if (!quiet) draw();
    post('suite-machine-check', [], repo).then((r) => {
      const out = (() => { try { return JSON.parse(r.said); } catch { return null; } })();
      const good = r.ok && out && Array.isArray(out.needs);
      LAST = { repo, key, at: Date.now(), rec: good ? out : null, error: good ? '' : r.said };
    }, () => { LAST = { repo, key, at: Date.now(), rec: null, error: 'the host did not answer' }; }).then(() => {
      OUT = false;
      if (!quiet || BUSY || before !== JSON.stringify([LAST.rec, LAST.error])) draw();
    });
  }
  // The check's lines, each with "ok" or "missing". A tool the box lacks (not the login, the devbox, ssh, bash or the slots)
  // offers "Set up now", which cannot be sent yet: no action runs test-machine.sh there, so it stays off.
  function lines(c) {
    const h = S.ctx.h, l = last(c);
    if (!l) return null;
    // The host's reply as rows, its raw text only through Copy (textRows).
    if (!l.rec) {
      const no = h('div', 'rules-refused');
      no.setAttribute('role', 'alert');
      no.append(h('span', null, 'The check did not run: '), S.ctx.textRows(l.error, 'rules-suite-said', 'Copy the reply'));
      return no;
    }
    const ul = h('ul', 'rules-suite-checks');
    l.rec.needs.forEach((n) => {
      const li = h('li', 'rules-suite-check');
      li.append(S.ctx.chip(n.ok ? 'ok' : 'missing', n.ok ? 'ok' : 'bad'), ' ', h('span', null, `${text(n.need)}: ${text(n.detail)}`));
      if (!n.ok && !['ssh', 'bash 5.1+', 'Namespace login', 'Devbox', 'test slots'].includes(n.need)) {
        const b = button('Set up now', 'btn-quiet', `suite-setup-${n.need}`, `Set up ${n.need} now`, () => {});
        b.disabled = true;
        li.append(' ', b, ' ', h('span', 'board-from', 'Runs test-machine.sh there. Asks the owner first.'));
      }
      ul.append(li);
    });
    return ul;
  }
  // A field of an ssh box (its target or folder), on(the text typed, trimmed) at each key.
  const field = (label, act, value, on) => {
    const h = S.ctx.h, f = h('label', 'rules-suite-field'), i = h('input');
    i.type = 'text'; i.value = value; i.dataset.act = act; i.setAttribute('aria-label', label); i.spellcheck = false;
    i.addEventListener('input', () => on(i.value.trim()));
    f.append(h('span', 'board-from', label), ' ', i);
    return f;
  };
  // The Size and Use menus of the devbox m: the sizes (m's own added when it is another), and the account's devboxes as
  // the last check of the record c read them (`devbox list`), or a new one for Conveyor. pick(size, box: '' for a new
  // one) at a change. names: the boxes read, null with no check. The Presets editor's Release suite runs on uses them too.
  function devboxPicks(m, c, pick) {
    const h = S.ctx.h, size = text(m.size) || size0(), named = text(m.box), sizes = SIZES.includes(size) ? SIZES : SIZES.concat([size]);
    const sel = h('select');
    sel.dataset.act = 'suite-size'; sel.setAttribute('aria-label', 'Devbox size');
    sizes.forEach((s) => { const o = h('option', null, s); o.value = s; o.selected = s === size; sel.append(o); });
    sel.addEventListener('change', () => { if (sel.value !== size) pick(sel.value, named); });
    const names = checked(c) && Array.isArray(checked(c).boxes) ? checked(c).boxes.filter((b) => typeof b === 'string') : null;
    const box = h('select');
    box.dataset.act = 'suite-box'; box.setAttribute('aria-label', 'Devbox to use');
    [['', 'A new box for Conveyor']].concat((names || []).concat(named && !(names || []).includes(named) ? [named] : []).map((b) => [b, b])).forEach(([v, label]) => {
      const o = h('option', null, label); o.value = v; o.selected = v === named; box.append(o);
    });
    box.addEventListener('change', () => { if (box.value !== named) pick(size, box.value); });
    return { sel, box, names, size, named };
  }
  // The Presets editor's Release suite runs on (parts/rules-presets.js), with this row's controls: the kinds, a devbox's
  // Size and Use menus (devboxPicks), an ssh box's target and folder fields, typed(the machine as typed) at each key with
  // no redraw. cur: the preset's machine, on: whether the preset holds it, c: the project's record, put(the machine).
  // A kind picked is the preset's machine of that kind, else the project's (with no setupAt, as a save drops it). A
  // devbox from neither is a new box of size0() alone: `preset save` gives it the tag and idle stop that `control
  // suite-machine` gives one. An ssh box from neither starts with empty fields.
  function presetMachine(name, cur, on, c, put, typed) {
    const h = S.ctx.h, m = cur && typeof cur === 'object' ? cur : { kind: 'local' }, mine = rec(c);
    const from = (id) => (m.kind === id ? m : mine.kind === id ? Object.fromEntries(Object.entries(mine).filter(([x]) => x !== 'setupAt'))
      : id === 'ssh' ? { kind: 'ssh', target: '', dir: '' } : id === 'devbox' ? { kind: 'devbox', size: size0() } : { kind: 'local' });
    const out = [seg(name, ...KINDS.map(([id, words]) => choice(words, `preset-set-suiteMachine-${id}`, `${name}: ${words}`, on && m.kind === id, () => put(from(id)))))];
    if (on && m.kind === 'devbox') {
      const { sel, box } = devboxPicks(m, c, (size, b) => { const next = { ...m, size }; delete next.box; put(b ? { ...next, box: b } : next); });
      const fact = (t, x) => { const l = h('label', 'rules-suite-field'); l.append(h('span', 'board-from', t), ' ', x); return l; };
      return out.concat([fact('Use', box), fact('Size', sel)]);
    }
    if (!on || m.kind !== 'ssh') return out;
    let now = m;
    const edit = (k) => (t) => { now = { ...now, [k]: t }; typed(now); };
    return out.concat([field('ssh target', 'preset-set-suiteMachine-target', text(m.target), edit('target')),
      field('Folder there', 'preset-set-suiteMachine-dir', text(m.dir), edit('dir'))]);
  }
  // Why a save waits for the preset's suite machine m: an ssh box with no target or no folder the host takes (a
  // preset's box names its folder: `preset save` gives none); null when it does not wait.
  function presetMachineBad(m) {
    if (!m || typeof m !== 'object' || m.kind !== 'ssh') return null;
    if (!TARGET.test(text(m.target))) return 'Give the ssh target of Release suite runs on, as user@host.';
    return FOLDER.test(text(m.dir)) ? null : 'The folder of Release suite runs on is ~, a folder under ~/ or a full path.';
  }
  function devbox(box, c) {
    const h = S.ctx.h, m = rec(c), login = loggedIn(c);
    const { sel, box: pick, names, size, named } = devboxPicks(m, c, (s, b) => send('suite-machine', ['devbox', '--size', s].concat(b ? ['--box', b] : [])));
    const cpus = cpusOf(size);
    // When the box was set up: the record's setupAt, else said as not kept.
    const setup = Number.isNaN(Date.parse(text(m.setupAt))) ? 'set-up time not kept' : `set up ${S.ctx.when(m.setupAt)}`;
    const after = h('span', null, m.idleStop ? `Keep it, stop it after ${text(m.idleStop).replace(/m$/, ' min')} idle` : 'Delete it');
    const fact = (name, ...kids) => { const p = h('p', 'rules-suite-fact'); p.append(h('span', 'board-from', `${name} `), ...kids); return p; };
    box.append(
      fact('Namespace login', login === null ? S.ctx.chip('not checked', 'quiet') : S.ctx.chip(login ? 'logged in' : 'not logged in', login ? 'ok' : 'bad')),
      fact('Use', pick, ' ', h('span', 'board-from', names === null ? 'The account\'s devboxes are listed after a check.' : '')),
      fact('Size', sel, ' ', h('span', 'board-from', named ? 'Used for a new box only.' : cpus === null ? '' : `${cpus} CPUs`)),
      fact('After a run', after),
      fact('Box', h('span', null, named ? `Your devbox ${named}, ${setup}` : `Namespace Devbox ${size}${text(m.tag) ? `, reused by its tag ${m.tag}` : ''}, ${setup}`)),
      fact('Tools', h('span', null, 'From .conveyor/test-machine.sh. It runs again only when the script changes.')));
    if (login === false) {
      const cmd = h('code', 'rules-suite-cmd', 'devbox login');
      box.append(h('p', 'rules-suite-fact', 'Log in to Namespace in a terminal on the build machine: '), cmd);
    }
    return login === false;
  }
  function ssh(box, c) {
    const m = kindOf(c) === 'ssh' ? rec(c) : {}, d = drafting() ? DRAFT : null;
    const v = d || { target: text(m.target), dir: text(m.dir) };
    const good = (x) => TARGET.test(x.target) && (!x.dir || FOLDER.test(x.dir));
    // What is typed now: the draft, else the record's.
    const typed = () => (drafting() ? DRAFT : v);
    const save = button('Use this box', 'btn-quiet', 'suite-ssh-use', 'Use this Linux box for the release suite', () => {
      const t = typed();
      if (good(t)) { DRAFT = null; send('suite-machine', argsOf({ kind: 'ssh', target: t.target, dir: t.dir })); }
    });
    // A target or folder being typed is not the saved box: Check stays off until Use this box saves it, and the row is
    // marked a draft at once (the setup's Keep as shown and Next wait on it, onbDrafted), with no redraw. Typed back to
    // the saved box's own, it is the saved box again: no draft, Use this box off and Check as for the saved box. A
    // probe draw (S.probe, the setup's preview of a machine not saved) is over by the time a key is typed, so the row
    // keeps what its draw was: Check stays off in the preview.
    const probe = !!S.probe;
    let cur = { target: v.target, dir: v.dir };
    const edit = (k) => (t) => {
      cur = { ...cur, [k]: t };
      const saved = kindOf(c) === 'ssh' && cur.target === text(m.target) && cur.dir === text(m.dir), go = box.querySelector('[data-act="suite-check"]');
      DRAFT = saved ? null : { repo: S.d.repo, ...cur };
      save.disabled = saved || !good(cur);
      box.dataset.draft = String(!saved);
      if (saved) (box.closest('.rules-row') || box).querySelectorAll('[data-draft]').forEach((x) => { x.dataset.draft = 'false'; });
      if (go) go.disabled = !saved || OUT || probe;
    };
    save.disabled = !good(v) || (!d && kindOf(c) === 'ssh');
    box.append(field('ssh target', 'suite-ssh-target', v.target, edit('target')), field('Folder there', 'suite-ssh-dir', v.dir, edit('dir')), save);
  }
  // Release suite mode: the record's suiteMode, how a release's suite runs its test files when the press names no mode
  // (`control suite-mode <serial | parallel>`). A record without it is drawn disabled, as the other newer rules are.
  function rulesMode(el, c) {
    const known = !!c && (c.suiteMode === 'serial' || c.suiteMode === 'parallel'), par = known && c.suiteMode === 'parallel';
    const to = (m) => () => { if (par !== (m === 'parallel')) send('suite-mode', [m]); };
    const one = choice('One by one', 'suite-mode-serial', 'Release suite: test files one by one', known && !par, to('serial'));
    const all = choice('In parallel', 'suite-mode-parallel', 'Release suite: test files in parallel', par, to('parallel'));
    one.disabled = all.disabled = !known;
    el.append(row('suite-mode', ...ROWCOPY['suite-mode'],
      seg(ROWCOPY['suite-mode'][0], one, all), known ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor')));
  }
  // Nightly whole-suite test: the record's rules.nightly (`control rules nightly=on|off`), whether the loop runs the
  // pack's whole test on main (maintest(), lib/followups.sh). Off (the default, and a record with rules but not this
  // one) runs none; the release check and Run full test suite still run the suite. A record without it is drawn disabled.
  // nightlyNow: the rule as the row reads it, true or false, or null when the record has no boolean rules.nightly (an
  // older engine, or an odd value): only a boolean is the rule.
  const nightlyNow = (r) => (r && typeof r.nightly === 'boolean' ? r.nightly : null);
  function rulesNightly(el, r) {
    const h = S.ctx.h, v = nightlyNow(r), on = v === true, known = v !== null, name = 'Nightly whole-suite test';
    const nOn = choice('On', 'nightly-on', `${name}: on`, on, () => { if (known && !on) send('rules', ['nightly=on'], null, ['rules', ['nightly=off']]); });
    const nOff = choice('Off', 'nightly-off', `${name}: off`, known && !on, () => { if (on) send('rules', ['nightly=off'], null, ['rules', ['nightly=on']]); });
    nOn.disabled = nOff.disabled = !known;
    const line = !known ? h('span', 'board-from', 'needs a newer Conveyor')
      : on ? null : h('span', 'board-from rules-off', 'off: the loop runs no whole test on main. The release check and Run full test suite still run the suite');
    el.append(row('nightly', name, "the loop runs the pack's whole test on main beside the cards, once a day at the pack's time or at most once an hour. It is off by default",
      seg(name, nOn, nOff), line));
  }
  // Stop a card's tests at the first failure: the record's rules.failfast (`control rules failfast=on|off`). On (the
  // default), a card's test step ends at its first failed case and names the test files it did not run; Off runs every
  // case it selects. A release runs every case either way. A record without it is drawn disabled.
  function rulesTestChecks(el, r) {
    const proof = r.bugproof === true, title = ROWCOPY.bugproof[0];
    el.append(row('bugproof', ...ROWCOPY.bugproof, seg(title,
      choice('On', 'bugproof-on', `${title}: on`, proof, () => { if (!proof) send('rules', ['bugproof=on'], null, ['rules', ['bugproof=off']]); }),
      choice('Off', 'bugproof-off', `${title}: off`, !proof, () => { if (proof) send('rules', ['bugproof=off'], null, ['rules', ['bugproof=on']]); }))));
    const h = S.ctx.h, on = r.failfast !== false, known = typeof r.failfast === 'boolean', name = "Stop a card's tests at the first failure";
    const fOn = choice('On', 'failfast-on', `${name}: on`, on, () => { if (!on) send('rules', ['failfast=on'], null, ['rules', ['failfast=off']]); });
    const fOff = choice('Off', 'failfast-off', `${name}: off`, !on, () => { if (on) send('rules', ['failfast=off'], null, ['rules', ['failfast=on']]); });
    fOn.disabled = fOff.disabled = !known;
    const note = !known ? h('span', 'board-from', 'needs a newer Conveyor') : on ? null : h('span', 'board-from rules-off', "off: a card's test step runs every case it selects");
    el.append(row('failfast', name, "a card's test step ends at its first failed case and names the test files it did not run; a release runs every case",
      seg(name, fOn, fOff), note));
  }
  // The host's reasons for refusing testskip=on with teststeponly=on (TESTSKIPBAD) and teststep=solo with
  // teststeponly=on (SOLOBAD), conveyor/lib/control.sh.
  const TESTSKIPBAD = 'testskip=on with teststeponly=on is refused: with no Test step, the sessions must run the tests. Turn one of the two off first';
  const SOLOBAD = 'teststep=solo with teststeponly=on is refused: with no Test step, the sessions must run the tests. Turn one of the two back';
  // A choice (word) that another rule (other, at state) makes the host refuse: off, with the host's reason (why) as its
  // title, and a line in the row that says which rule stops it (the title shows only on hover).
  function refusedBy(b, word, other, state, why) {
    b.disabled = true; b.title = why;
    return S.ctx.h('p', 'rules-would rules-conflict', `${word} is not available while ${other} is ${state}: with no Test step, the sessions must run the tests.`);
  }
  // Run tests in the Test step only: the record's rules.teststeponly (`control rules teststeponly=on|off`). Off (the
  // default), a session's card rules say how it runs its own tests; On, they say the Test step runs them and the session
  // reads the last Test step's result. While Run the Test step is Off (testskip on), or Skip Test step at 1 card at once
  // is On (teststep solo), the host refuses On (TESTSKIPBAD, SOLOBAD), so On is disabled with that reason (refusedBy). A
  // record without it is drawn disabled.
  function rulesTestStepOnly(el, r) {
    const h = S.ctx.h, on = r.teststeponly === true, known = typeof r.teststeponly === 'boolean', name = ROWCOPY.teststeponly[0];
    const tOn = choice('On', 'teststeponly-on', `${name}: on`, on, () => { if (!on) send('rules', ['teststeponly=on'], null, ['rules', ['teststeponly=off']]); });
    const tOff = choice('Off', 'teststeponly-off', `${name}: off`, !on, () => { if (on) send('rules', ['teststeponly=off'], null, ['rules', ['teststeponly=on']]); });
    tOn.disabled = tOff.disabled = !known;
    const skipBy = known && r.testskip === true ? refusedBy(tOn, 'On', 'Run the Test step', 'Off', TESTSKIPBAD) : null;
    const soloBy = known && r.teststep === 'solo' ? refusedBy(tOn, 'On', ROWCOPY.teststep[0], 'On', SOLOBAD) : null;
    if (skipBy && soloBy) tOn.title = `${TESTSKIPBAD}. ${SOLOBAD}`;
    const note = !known ? h('span', 'board-from', 'needs a newer Conveyor') : on ? h('span', 'board-from', "on: a session reads the last Test step's result") : null;
    el.append(row('teststeponly', name, ROWCOPY.teststeponly[1],
      seg(name, tOn, tOff), note, skipBy, soloBy));
  }
  // Run the Test step: the record's rules.testskip (`control rules testskip=on|off`), shown the other way round. Its
  // name is not that of the row of rules.teststep below, so the two rows' buttons have
  // different accessible names. On (testskip off, the default), a card's Test step runs the tests of its change; Off (testskip on),
  // the step runs no test and the card lands after its review. A card's sessions keep their own test runs with either
  // setting. While Run tests in the Test step only is on, the host refuses Off (TESTSKIPBAD), so Off is disabled with that
  // reason (refusedBy). A record without it is drawn disabled.
  function rulesTestSkip(el, r) {
    const h = S.ctx.h, skip = r.testskip === true, known = typeof r.testskip === 'boolean', name = 'Run the Test step';
    const tOn = choice('On', 'testskip-step-on', `${name}: on`, known && !skip, () => { if (skip) send('rules', ['testskip=off'], null, ['rules', ['testskip=on']]); });
    const tOff = choice('Off', 'testskip-step-off', `${name}: off`, skip, () => { if (!skip) send('rules', ['testskip=on'], null, ['rules', ['testskip=off']]); });
    tOn.disabled = tOff.disabled = !known;
    const onlyBy = known && r.teststeponly === true ? refusedBy(tOff, 'Off', ROWCOPY.teststeponly[0], 'On', TESTSKIPBAD) : null;
    el.append(row('testskip', name, "Off: a card lands after its review; only its sessions' own tests run",
      seg(name, tOn, tOff), known ? null : h('span', 'board-from', 'needs a newer Conveyor'), onlyBy));
  }
  // Skip Test step at 1 card at once: the record's rules.teststep (`control rules teststep=on|solo`), shown the other
  // way round. Off (teststep on, the default), as before; On (solo), a card has no Test step while Cards at once (the
  // record's cap) is 1. Above 1 the step runs again, and the row says why. With Run tests in the Test step only on, the
  // host refuses solo (SOLOBAD), so On is disabled with that reason (refusedBy). A record without it is drawn disabled.
  const OVERLAP = 'Cards at once is above 1, so two cards can overlap. The Test step runs for each card until Cards at once is 1 again.';
  function rulesTestStep(el, c, r) {
    const h = S.ctx.h, solo = r.teststep === 'solo', known = r.teststep === 'on' || solo, name = ROWCOPY.teststep[0];
    const tOn = choice('Off', 'teststep-on', `${name}: off`, known && !solo, () => { if (solo) send('rules', ['teststep=on'], null, ['rules', ['teststep=solo']]); });
    const tSolo = choice('On', 'teststep-solo', `${name}: on`, solo, () => { if (!solo) send('rules', ['teststep=solo'], null, ['rules', ['teststep=on']]); });
    tOn.disabled = tSolo.disabled = !known;
    const onlyBy = known && r.teststeponly === true ? refusedBy(tSolo, 'On', ROWCOPY.teststeponly[0], 'On', SOLOBAD) : null;
    const note = !known ? h('span', 'board-from', 'needs a newer Conveyor') : solo && c.cap !== 1 ? h('p', 'rules-would', OVERLAP) : null;
    el.append(row('teststep', name, ROWCOPY.teststep[1],
      seg(name, tSolo, tOn), note, onlyBy));
  }
  // Mutation checks: the record's rules.mutwhen (`control rules mutwhen=<off|test|build|both>`), the steps that add a
  // mutation check of a card's changed test files: the Test step, the builder's and fixer's sessions, or both. Not Off,
  // the row also shows the minimum score, rules.mutmin (`control rules mutmin=<1-100>`), as presets, with the record's
  // own value added when it is another. A record without both fields, or with a value the host would refuse, gets no row.
  const MUT_WHEN = [['off', 'Off'], ['test', 'Test step'], ['build', 'Builder and fixer'], ['both', 'Both']];
  const MUT_MIN = [50, 60, 70, 80, 90];
  function rulesMutation(el, r) {
    const when = r.mutwhen, min = r.mutmin, name = 'Mutation checks';
    if (!MUT_WHEN.some(([k]) => k === when) || !Number.isInteger(min) || min < 1 || min > 100) return;
    const whens = MUT_WHEN.map(([k, label]) => choice(label, `mutwhen-${k}`, `${name}: ${label}`, when === k,
      () => { if (when !== k) send('rules', [`mutwhen=${k}`], null, ['rules', [`mutwhen=${when}`]]); }));
    const ns = MUT_MIN.concat(MUT_MIN.includes(min) ? [] : [min]).sort((a, b) => a - b);
    const mins = when === 'off' ? null : seg(`${name}: minimum score`, ...ns.map((n) => choice(`${n}%`, `mutmin-${n}`,
      `${name}: minimum score ${n}%`, min === n, () => { if (min !== n) send('rules', [`mutmin=${n}`], null, ['rules', [`mutmin=${min}`]]); })));
    el.append(row('mutation', name, "each choice adds mutation runs of a card's changed test files to those steps; each file must score at least the minimum",
      seg(name, ...whens), mins));
    if (typeof r.mutidle !== 'boolean') return;
    const idle = 'Automatic idle mutation checks';
    const choices = ['On', 'Off'].map((label) => {
      const value = label.toLowerCase(), selected = r.mutidle === (value === 'on');
      return choice(label, `mutidle-${value}`, `${idle}: ${label}`, selected, () => {
        if (!selected) send('rules', [`mutidle=${value}`], null, ['rules', [`mutidle=${r.mutidle ? 'on' : 'off'}`]]);
      });
    });
    el.append(row('mutidle', idle, 'check test files on main when the machine is idle. Checks you ask for still run when this is off', seg(idle, ...choices)));
  }
  // Serena (Models): the record's rules.serena (`control rules serena=<role,...|off>`), the card sessions that start
  // with Serena, one checkbox a role; under them the snapshot's serena, what the build machine found. With serena not
  // installed there, a box that is off is disabled (a box that is on can still turn its role off), and a rule that names
  // a role says those sessions start without it. A record without the rule is drawn disabled.
  const SERENA_ROLES = [['build', 'Build'], ['fix', 'Fix'], ['testfix', 'Test fix'], ['review', 'Review'], ['judge', 'Judge']];
  function rulesSerena(el, r) {
    const h = S.ctx.h, s = S.d && S.d.serena && typeof S.d.serena === 'object' ? S.d.serena : null, known = Array.isArray(r.serena);
    const has = s !== null && s.installed === true, on = known ? SERENA_ROLES.map(([k]) => k).filter((k) => r.serena.includes(k)) : [];
    const arg = (roles) => `serena=${serenaArg(roles)}`, box = h('span', 'rules-list');
    SERENA_ROLES.forEach(([k, name]) => {
      const lab = h('label', 'rules-check'), b = h('input');
      b.type = 'checkbox'; b.dataset.act = `serena-${k}`; b.checked = on.includes(k);
      b.disabled = !known || (!has && !b.checked);
      b.setAttribute('aria-label', `Serena in ${name} sessions`);
      b.addEventListener('change', () => {
        const to = SERENA_ROLES.map(([x]) => x).filter((x) => (x === k) !== on.includes(x));
        send('rules', [arg(to)], null, ['rules', [arg(on)]]);
      });
      lab.append(b, h('span', null, name));
      box.append(lab);
    });
    let found = null;
    if (!known) found = h('span', 'board-from', 'needs a newer Conveyor');
    else if (has) { found = h('span', 'board-from', `Installed: ${s.version || 'version not read'} at `); found.append(h('code', null, s.path)); }
    else if (s) found = h('span', 'board-from', 'Not installed on the build machine: setup can install it');
    const warn = known && !has && s && on.length ? h('span', 'warn-note', 'Serena rule on, but serena is not installed') : null;
    el.append(row('serena', 'Serena (code search in card sessions)', 'the card sessions that start with Serena, its web dashboard off', box, found, warn));
  }
  // Batch pushes after combined tests (Landing & push): the record's rules.pushbatch (`control rules pushbatch=on|off`).
  // Off (the default), each card is pushed when it lands; On, the cards that land wait until the run is due, then the
  // tests run on main and they are pushed together once those pass. When it starts is rules.pushbatchwhen: a number
  // of landings (After N landings) or a UTC time of day (At, HH:MM); which tests is rules.pushbatchtests: the files
  // linked to the landings (Linked files) or every test file (All files). A record without them is drawn disabled.
  const BATCH_N = [2, 3, 5, 10];
  const BATCH_AT = /^([01]\d|2[0-3]):[0-5]\d$/;
  function rulesPushBatch(el, r) {
    const h = S.ctx.h, on = r.pushbatch === true, known = typeof r.pushbatch === 'boolean', name = 'Batch pushes after combined tests';
    const when = r.pushbatchwhen, tests = r.pushbatchtests;
    const whenKnown = Number.isInteger(when) || (typeof when === 'string' && BATCH_AT.test(when)), testsKnown = tests === 'linked' || tests === 'all';
    const bOn = choice('On', 'pushbatch-on', `${name}: on`, on, () => { if (!on) send('rules', ['pushbatch=on'], null, ['rules', ['pushbatch=off']]); });
    const bOff = choice('Off', 'pushbatch-off', `${name}: off`, !on, () => { if (on) send('rules', ['pushbatch=off'], null, ['rules', ['pushbatch=on']]); });
    bOn.disabled = bOff.disabled = !known;
    const setWhen = (v) => { if (whenKnown && String(v) !== String(when)) send('rules', [`pushbatchwhen=${v}`], null, ['rules', [`pushbatchwhen=${when}`]]); };
    const ns = BATCH_N.concat(Number.isInteger(when) && !BATCH_N.includes(when) ? [when] : []).sort((a, b) => a - b);
    const counts = ns.map((n) => {
      const b = choice(`After ${n} landings`, `pushbatchwhen-${n}`, `${name}: after ${n} landings`, when === n, () => setWhen(n));
      b.disabled = !whenKnown;
      return b;
    });
    const at = h('input');
    at.type = 'time'; at.dataset.act = 'pushbatchwhen-at'; at.setAttribute('aria-label', `${name}: at a UTC time of day`); at.disabled = !whenKnown;
    at.value = typeof when === 'string' ? when : '';
    at.addEventListener('change', () => { if (BATCH_AT.test(at.value)) setWhen(at.value); });
    const atBox = h('label', 'rules-suite-field');
    atBox.append(h('span', 'board-from', 'At (UTC)'), ' ', at);
    const testsBtn = (v, t) => {
      const b = choice(t, `pushbatchtests-${v}`, `${name} runs: ${t}`, tests === v, () => {
        if (testsKnown && tests !== v) send('rules', [`pushbatchtests=${v}`], null, ['rules', [`pushbatchtests=${tests}`]]);
      });
      b.disabled = !testsKnown;
      return b;
    };
    const note = !known || !whenKnown || !testsKnown ? h('span', 'board-from', 'needs a newer Conveyor')
      : on ? h('span', 'board-from', 'on: the tests run even when Test before a push is Off, and a file that fails holds every card') : null;
    // When the run starts and which tests it runs sit under the switch, dimmed while it is Off, and still on.
    const sub = h('div', 'rules-sub');
    sub.append(seg(`${name}: starts`, ...counts), atBox, seg(`${name}: tests`, testsBtn('linked', 'Linked files'), testsBtn('all', 'All files')));
    if (known && !on) { sub.dataset.dim = 'true'; sub.prepend(h('p', 'rules-dep-note', `${name} is Off: these choices apply once it is On.`)); }
    el.append(row('pushbatch', name, 'cards that land are not pushed one by one: when the run is due, the tests run on main, and the cards are pushed together when they pass',
      seg(name, bOn, bOff), sub, note));
  }
  // A radio of the choice, labelled with its name and what it means. group: the name of its radio group, one a draw of
  // the row (GROUPS), so the setup's row and the Rules panel's row, both in the page, are two groups.
  let GROUPS = 0;
  function kindRadio(k, name, what, shown, pick, group) {
    const h = S.ctx.h, lab = h('label', 'rules-suite-kind'), i = h('input');
    i.type = 'radio'; i.name = group; i.value = k; i.dataset.act = `suite-${k}`; i.checked = k === shown;
    i.addEventListener('change', () => { if (i.checked) pick(k); });
    lab.append(i, h('strong', null, name), h('span', 'board-from', what));
    return lab;
  }
  function rulesSuite(el, c) {
    const h = S.ctx.h, now = kindOf(c), shown = drafting() ? 'ssh' : now;
    BUSY = OUT;
    const slots = S.cores && typeof S.cores.slots === 'number' ? S.cores.slots : null;
    const group = h('div', 'rules-suite-kinds');
    group.setAttribute('role', 'radiogroup'); group.setAttribute('aria-label', 'Release suite runs on');
    const pick = (k) => {
      if (k === shown) return;
      if (k === 'ssh') { DRAFT = { repo: S.d.repo, target: '', dir: '' }; draw(); return; }
      DRAFT = null;
      if (k === now) { draw(); return; }  // back to the saved choice from an ssh box picked and not saved
      send('suite-machine', [k]);
    };
    GROUPS += 1;
    const gname = `suite-kind-${GROUPS}`;
    KINDS.forEach(([k, name, what]) => group.append(kindRadio(k, name, what(slots), shown, pick, gname)));
    // An ssh box picked and not saved is a draft: the setup does not keep the row as shown while it is (onbConfirm).
    group.dataset.draft = String(drafting());
    el.append(row('suite', 'Release suite runs on', 'the machine a release\'s full suite runs on', group, fields(c, shown, now, slots)));
    again(c);
  }
  // A devbox saved is checked when it is shown (its login is what the row needs), and again while the login is missing.
  // Also asked by the Rules panel for a refresh that draws nothing, so the login retry does not wait on a redraw. Not for
  // the setup's probe draw (S.probe, rules-setup.js): that draw shows nothing, and a check can lease a devbox.
  function again(c, quiet) {
    const l = last(c);
    if (kindOf(c) === 'devbox' && !S.probe && !drafting() && !OUT && (!l || (loggedIn(c) === false && Date.now() - l.at > AGAIN))) Promise.resolve().then(() => check(c, quiet));
  }
  // What the chosen machine shows under the choices: its texts or fields, the buttons and the last check's lines.
  function fields(c, shown, now, slots) {
    const h = S.ctx.h, box = h('div', 'rules-suite');
    let off = false;
    if (shown === 'local') box.append(h('p', 'board-from', `The suite runs here, as now. Its test files share the ${slots === null ? '' : `${slots} `}test slots with the cards.`));
    if (shown === 'devbox') off = devbox(box, c);
    if (shown === 'ssh') ssh(box, c);
    const go = button('Check the box', 'btn-quiet', 'suite-check', 'Check the release suite machine', () => check(c));
    // Off in the setup's preview of a machine not saved (S.probe, rules-setup.js): the check reads the saved machine.
    go.disabled = OUT || off || shown !== now || shown === 'local' || drafting() || !!S.probe;
    const back = shown === 'devbox' ? button('Use this machine', 'btn-quiet', 'suite-use-local', 'Run the release suite on this machine', () => send('suite-machine', ['local'])) : null;
    if (shown !== 'local') box.append(go);
    if (back) box.append(back);
    const out = lines(c);
    if (out && shown === now) box.append(out);
    return box;
  }
  // Reviews (Models & AI, its first part, as the mockup the owner approved draws it): the record's rules.reviewsmax,
  // rules.reviewsmin and rules.minorstop (`control rules`) of the record's rules r, each at the pack's value while the
  // record names none (pack: the snapshot's packReviews, review.maxReviews, review.minReviews and review.minorStop),
  // else 3, 1 and On. A least over the most counts as the most, as the engine reads them (reviewrules(),
  // lib/control.sh). {max, min, minorStop, from: each one's source: set (the record), pack or default}.
  const REVIEWS0 = { max: 3, min: 1, minorStop: true };
  const REVIEW_KEY = { max: 'reviewsmax', min: 'reviewsmin', minorStop: 'minorstop' };
  const reviewWhole = (v) => Number.isInteger(v) && v >= 1 && v <= 50;
  function reviewsNow(r0, p0) {
    const r = r0 && typeof r0 === 'object' ? r0 : {}, p = p0 && typeof p0 === 'object' ? p0 : {}, from = {};
    const of = (k, ok) => { const v = r[REVIEW_KEY[k]]; from[k] = ok(v) ? 'set' : ok(p[k]) ? 'pack' : 'default'; return ok(v) ? v : ok(p[k]) ? p[k] : REVIEWS0[k]; };
    const max = of('max', reviewWhole), min = of('min', reviewWhole), minorStop = of('minorStop', (v) => typeof v === 'boolean');
    return { max, min: Math.min(min, max), minorStop, from };
  }
  // Most and Least reviews per card: 1, 2, 3, 4, 5, 6, 8 and 10, and the value in force when it is another, that one
  // pressed (clicking it sends nothing); and a Custom field with Set, which sends a whole number from 1 to 50 and, for
  // any other text, sends nothing and says the range. The field's text stays across snapshots (REVIEW_CUSTOM, by
  // project and row) until it is sent, and marks the row a draft (data-draft), so the setup waits for it (onbDrafted).
  // The engine refuses a Least over Most, and a Most under Least (reviewsbad(), pylib/control/rules.py): row() shows
  // its reason under the row. Minor findings end the reviews: On or Off. A snapshot with no packReviews (an older
  // engine) draws the three disabled, so the setup does not ask them (onbAsked, rules-setup.js). Why the last 50 cards stopped reviewing: a
  // chip a reason with its count, from the snapshot's reviewStops; none with a snapshot that has none (an older engine).
  const REVIEW_N = [1, 2, 3, 4, 5, 6, 8, 10];
  const REVIEW_RANGE = 'a whole number from 1 to 50';
  const REVIEW_CUSTOM = new Map();
  const REVIEW_FROM = { pack: "the pack's setting", default: 'the default' };
  const REVIEW_STOPS = [['go', 'Clean review', 'ok'], ['newP2', 'Minor findings', 'info'], ['maxReviews', (max) => `Limit of ${max} reached`, 'warn'],
    ['repeat', 'Repeat finding', 'quiet'], ['other', 'Conflict or test fix', 'quiet']];
  // The chips of the snapshot's reviewStops (stops) at Most reviews per card max, each [words, tone]: one a reason, in
  // REVIEW_STOPS' order, with its count (a count that is not a whole number of 0 or more reads 0); null for no stops.
  const reviewStopChips = (stops, max) => (stops && typeof stops === 'object' && !Array.isArray(stops)
    ? REVIEW_STOPS.map(([k, words, tone]) => [`${typeof words === 'function' ? words(max) : words} ${Number.isInteger(stops[k]) && stops[k] >= 0 ? stops[k] : 0}`, tone]) : null);
  function reviewsCount(key, now, from, known, ...more) {
    const h = S.ctx.h, [name, what] = ROWCOPY[key], id = `${S.d.repo}|${key}`;
    const put = (n) => (n === now || !known ? Promise.resolve(n === now) : send('rules', [`${key}=${n}`]));
    const ns = REVIEW_N.concat(REVIEW_N.includes(now) ? [] : [now]).sort((a, b) => a - b);
    const choices = seg(name, ...ns.map((n) => {
      const b = choice(String(n), `${key}-${n}`, `${name}: ${n}`, n === now, () => { if (REVIEW_CUSTOM.delete(id)) draw(); put(n); });
      b.disabled = !known;
      return b;
    }));
    const form = h('span', 'rules-add'), field = h('input', 'field rules-field'), note = h('p', 'rules-would', '');
    field.type = 'number'; field.min = '1'; field.max = '50'; field.step = '1'; field.value = REVIEW_CUSTOM.get(id) || ''; field.disabled = !known;
    field.dataset.act = `${key}-custom`; field.setAttribute('aria-label', `${name}: custom, ${REVIEW_RANGE}`);
    note.dataset.would = key; note.setAttribute('aria-live', 'polite');
    const drafted = () => { form.dataset.draft = String(field.value.trim() !== ''); };
    drafted();
    field.addEventListener('input', () => { REVIEW_CUSTOM.set(id, field.value); note.textContent = ''; drafted(); });
    const set = () => {
      const v = field.value.trim(), n = /^[1-9][0-9]?$/.test(v) ? Number(v) : null;
      if (!reviewWhole(n)) { note.textContent = REVIEW_RANGE; return; }
      Promise.resolve(put(n)).then((ok) => { if (ok && String(REVIEW_CUSTOM.get(id)).trim() === v) { REVIEW_CUSTOM.delete(id); draw(); } });
    };
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); set(); } });
    const setB = button('Set', 'btn-quiet', `${key}-set`, `Set the ${name.toLowerCase()}`, set);
    setB.disabled = !known;
    form.append(h('span', 'board-from', 'Custom'), ' ', field, setB);
    return row(key, name, what, choices, form, note, fromLine(known, `${now}`, from), ...more);
  }
  // The line under a review rule's controls: an older engine's (one whose snapshot has no packReviews, so its control
  // rules takes none of the three: drawn disabled, sent none), else where the value shown comes from when the record
  // sets none.
  const fromLine = (known, shown, from) => (!known ? S.ctx.h('span', 'board-from', 'needs a newer Conveyor')
    : REVIEW_FROM[from] ? S.ctx.h('span', 'board-from', `${shown}: ${REVIEW_FROM[from]}`) : null);
  // Fix session: the record's fixSession (`control fix-session resume|fresh`, session1() in lib/session.sh). Resume, the
  // default, has a review fix or a test fix resume the card's warm session; Fresh starts each one in a new session. A
  // record without it (an older engine) is drawn disabled, so the setup does not ask it. Undo sends the value it had.
  function rulesFixSession(el, c) {
    const known = !!c && (c.fixSession === 'resume' || c.fixSession === 'fresh'), now = known ? c.fixSession : 'resume', [name, what] = ROWCOPY['fix-session'];
    const to = (v) => () => { if (known && now !== v) send('fix-session', [v], null, ['fix-session', [now]]); };
    const res = choice('Resume', 'fix-session-resume', `${name}: resume`, now === 'resume', to('resume'));
    const fresh = choice('Fresh', 'fix-session-fresh', `${name}: fresh`, now === 'fresh', to('fresh'));
    res.disabled = fresh.disabled = !known;
    el.append(row('fix-session', name, what, seg(name, res, fresh), known ? null : S.ctx.h('span', 'board-from', 'needs a newer Conveyor')));
  }
  // Build prompt: the record's buildPrompt (`control build-prompt full|lean`, buildlean() in lib/buildprompt.sh). A
  // record without it reads as Full, the default. With no record, or a value the engine does not take, the switch is
  // drawn disabled. A click sends the other value; Undo sends the value it had.
  function rulesBuildPrompt(el, c) {
    const v = c ? c.buildPrompt : undefined, known = !!c && (v == null || v === 'full' || v === 'lean'), now = v === 'lean' ? 'lean' : 'full', name = 'Build prompt';
    const to = (x) => () => { if (known && now !== x) send('build-prompt', [x], null, ['build-prompt', [now]]); };
    const full = choice('Full', 'build-prompt-full', `${name}: full`, known && now === 'full', to('full'));
    const lean = choice('Lean', 'build-prompt-lean', `${name}: lean`, known && now === 'lean', to('lean'));
    full.disabled = lean.disabled = !known;
    el.append(row('build-prompt', name, 'Full gives each builder all card rules. Lean gives each builder the short rules. Only Claude Code also gets a short system prompt and just the tools Bash, Read, Edit and Write.',
      seg(name, full, lean)));
  }
  function rulesReviews(el, r, c) {
    const h = S.ctx.h, v = reviewsNow(r, S.d.packReviews), stopName = ROWCOPY.minorstop[0], known = Object.prototype.hasOwnProperty.call(S.d, 'packReviews');
    el.append(reviewsCount('reviewsmax', v.max, v.from.max, known));
    el.append(reviewsCount('reviewsmin', v.min, v.from.min, known, h('span', 'board-from', `It can be no more than Most reviews per card, ${v.max}.`)));
    const on = choice('On', 'minorstop-on', `${stopName}: on`, v.minorStop, () => { if (known && !v.minorStop) send('rules', ['minorstop=on']); });
    const off = choice('Off', 'minorstop-off', `${stopName}: off`, !v.minorStop, () => { if (known && v.minorStop) send('rules', ['minorstop=off']); });
    on.disabled = off.disabled = !known;
    el.append(row('minorstop', ...ROWCOPY.minorstop, seg(stopName, on, off), fromLine(known, v.minorStop ? 'On' : 'Off', v.from.minorStop)));
    const all = reviewStopChips(S.d.reviewStops, v.max), chips = h('span', 'rules-list');
    if (all) chips.append(...all.map(([words, tone]) => S.ctx.chip(words, tone)));
    el.append(row('reviewstops', ...ROWCOPY.reviewstops, all ? chips : h('span', 'board-from', 'needs a newer Conveyor')));
    rulesFixSession(el, c);
    rulesBuildPrompt(el, c);
  }
  window.DASH_APP.part('rules-suite', function (shared) {
    ({ S, ROWCOPY, num, send, button, post, row, draw, choice, seg, serenaArg, text, suiteDefault } = shared);
    // MUT_WHEN, MUT_MIN, SERENA_ROLES, the suite machine's kinds and its control: the Presets editor's rows and preview.
    return { rulesSuite, rulesMode, rulesNightly, nightlyNow, rulesTestChecks, rulesTestStepOnly, rulesTestSkip, rulesTestStep, rulesMutation, OVERLAP, rulesSerena, rulesPushBatch, rulesReviews, reviewsNow, reviewStopChips, suiteSlots, suiteAgain: (c) => again(c, true), undoArgs,
      MUT_WHEN, MUT_MIN, SERENA_ROLES, SUITE_KINDS: KINDS.map(([k, name]) => [k, name]), presetMachine, presetMachineBad };
  });
})();
