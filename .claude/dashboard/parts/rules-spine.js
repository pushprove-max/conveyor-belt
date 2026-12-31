// SPDX-License-Identifier: Apache-2.0
// The Rules tab's row Card Spine (Testing & checks, Card checks): the pack's test.cardSpine, the test files that each
// card's Test step runs (docs/configuration.md, The Card Spine). Its facts are the Tests part's, read with
// DASH_APP.partData for the project the Rules show (the Rules panel reads the Tests part: its tab asks for that
// project's Tests part too, and a new Tests part draws it again: reads, panel() in app.js): tests.spine (files, each with sec, its median run time in the suite runs; total, their sum;
// runs) and tests.files, the project's test files. A Tests part with no spine (an older engine), or none of that
// project yet, draws no row, so the page is as before.
// Choose files (Change, once set) opens the picker: a box a test file with its run time, a search, PAGE files at a
// time with Show more, and the total of the files picked, in the warning colour over SLOW (spineDraft()). The draft is
// the boxes changed, each against the Spine of the last snapshot, until Save or Cancel: a box not changed follows the
// Spine, as another tab changes it. Save sends the difference alone, `spine add <file>... remove <file>...`
// (dashboard_server_spine.py, which runs it as one `conveyor.sh tests spine` call), so a save never cuts the list; a
// refusal shows the host's reason, and the Spine shown and the draft stay. While a save is out, the boxes and Cancel
// wait for its answer. A list saved shows at once, until a snapshot read after the answer (savedShown).
// Part of panels/rules.js, which asks for it by name (DASH_APP.use); boot.js loads it before the panels.
(() => {
  'use strict';
  let S, button, post, row, draw, list, num, plural, savedShown, fbDirect;
  const PAGE = 200;  // the files the picker shows at a time, and the more that Show more adds
  const SLOW = 120;  // s: a total over it is drawn in the warning colour, as `conveyor.sh tests spine` warns (spineshow())
  const NAME = 'Card Spine';
  const WHAT = 'A short list of core test files that the Test step of each card runs, while that step is on. Every other test file runs at a release.';
  // By repo: DRAFT, the boxes changed and not saved (a Map, file -> checked); OPEN, the picker is open; FIND, the search
  // typed; SHOWN, the files the picker shows; REFUSED, the host's reply to the last save it refused; SAVED, a save's
  // list ({repo, for, at, over}) until a snapshot read after it. OUT: the repo whose save is out.
  const DRAFT = new Map(), OPEN = new Set(), FIND = new Map(), SHOWN = new Map(), REFUSED = new Map(), SAVED = new Map();
  let OUT = null;

  const secs = (x) => `${Math.round(x)} s`;
  // The picker's state, data alone, for the Spine now (its files) and the boxes changed (file -> checked): picked, the
  // files checked (now's, less those unchecked, then those checked that now lacks); args, what a Save sends (`add` and
  // its files, then `remove` and its files, each only with files; [] when they are the same as now); total, the sum of
  // the picked files' times (secOf: file -> seconds or null, a key for each file the picker offers); over, whether the
  // total is over SLOW. A box checked for a file the picker no longer offers (deleted from main since) adds nothing.
  function spineDraft(now, changed, secOf) {
    const add = [], out = [];
    changed.forEach((on, f) => { if (on && !now.includes(f)) { if (secOf.has(f)) add.push(f); } else if (!on && now.includes(f)) out.push(f); });
    const picked = now.filter((f) => !out.includes(f)).concat(add), total = picked.reduce((a, f) => a + (secOf.get(f) || 0), 0);
    return { picked, total, over: total > SLOW, args: (add.length ? ['add', ...add] : []).concat(out.length ? ['remove', ...out] : []) };
  }
  // The Tests part's tests of project repo: the part's own, or that of its others; null without one.
  function testsOf(repo) {
    const t = window.DASH_APP.partData('tests'), o = t && t.others && typeof t.others === 'object' ? t.others : {};
    const v = t && t.repo === repo ? t : Object.prototype.hasOwnProperty.call(o, repo) ? o[repo] : null;
    return v && v.tests && typeof v.tests === 'object' ? v.tests : null;
  }
  // The Spine of tests t: {files, the list in its order, once each; sec, each file's median or null; total, the
  // engine's sum; runs}; null when t has no spine (an older engine).
  function spineOf(t) {
    const s = t && t.spine;
    if (!s || typeof s !== 'object' || !Array.isArray(s.files)) return null;
    const sec = new Map();
    s.files.forEach((x) => { if (x && typeof x.file === 'string' && !sec.has(x.file)) sec.set(x.file, num(x.sec)); });
    return { files: Array.from(sec.keys()), sec, total: num(s.total), runs: s.runs !== false };
  }
  // The files the picker offers, [{file, sec}]: the Spine's first, then the project's other test files (those of
  // tests t not removed, and on main: a file deleted with no Optimize card keeps its row for its runs, tracked false,
  // and `tests spine add` refuses it), each in its order. sec: a Spine file's median, as the total sums it; another
  // file's, the median of its timed runs on record (DASH_APP.median); null with none.
  function filesOf(t, sp) {
    const out = new Map(sp.files.map((f) => [f, sp.sec.get(f)]));
    list(t.files).forEach((f) => {
      if (f && typeof f.file === 'string' && f.removed !== true && f.tracked !== false && !out.has(f.file)) {
        out.set(f.file, window.DASH_APP.median(list(f.runs).map((r) => num(r && r.sec)).filter((x) => x !== null)));
      }
    });
    return Array.from(out, ([file, sec]) => ({ file, sec }));
  }
  const spineFbKey = (repo) => `rules:${repo}:spine-save`;
  // Sends the draft v (spineDraft()) of repo; the host's answer closes the picker (saved) or shows its reason (refused).
  function save(repo, spine, v, btn, retryFn) {
    if (!v.args.length || OUT) return;
    OUT = repo; REFUSED.delete(repo);
    const fb = fbDirect ? fbDirect(btn, spineFbKey(repo), repo, 'rules', 'Saving', 'Saved', retryFn || null) : null;
    draw();
    const done = (res) => {
      OUT = null;
      if (res.ok) {
        SAVED.set(repo, { repo, for: spine, at: res.at, over: v.picked });
        [DRAFT, FIND, SHOWN].forEach((m) => m.delete(repo)); OPEN.delete(repo);
        fb?.ok();
      } else if (res.localError) {
        if (fb) fb.lost({ msg: res.localError });
        else REFUSED.set(repo, res.localError);
      } else {
        const msg = `Not saved: ${res.said}`;
        if (fb) fb.fail({ reason: msg });
        else REFUSED.set(repo, msg);
      }
      draw();
    };
    post('spine', v.args, repo).then(done, (e) => done({ ok: false, localError: e?.localError, said: 'the host did not answer' }));
  }
  function close(repo) {
    window.ACT_FEEDBACK?.clear?.(spineFbKey(repo));
    [DRAFT, FIND, SHOWN, REFUSED].forEach((m) => m.delete(repo)); OPEN.delete(repo); draw();
  }
  // One file of the picker ({file, sec}, filesOf()): its box (checked, off while a save is out), its path and its time.
  // A change of the box calls flip(checked).
  function fileItem({ file, sec }, checked, out, flip) {
    const h = S.ctx.h, li = h('li'), lab = h('label', 'rules-check'), b = h('input');
    b.type = 'checkbox'; b.value = file; b.checked = checked; b.disabled = out; b.dataset.act = `spine-file:${file}`; b.setAttribute('aria-label', file);
    b.addEventListener('change', () => flip(b.checked));
    lab.append(b, h('code', 'rules-spine-name', file), h('span', 'rules-spine-time board-from', sec === null ? 'no run on record' : secs(sec)));
    li.append(lab);
    return li;
  }
  // The picker of repo: the search, the files that match it (the first SHOWN), the total of the files picked, Cancel
  // and Save. A box, the search and Show more change the picker in place, so the focus stays where it is. A box's
  // action names its file, so a Rules redraw gives the focus back to that box (refocus, panels/rules.js).
  function picker(repo, spine, files, now, secOf) {
    const h = S.ctx.h, box = h('div', 'rules-spine'), out = OUT === repo;
    if (!DRAFT.has(repo)) DRAFT.set(repo, new Map());
    const changed = DRAFT.get(repo), view = () => spineDraft(now, changed, secOf);
    const find = h('input', 'field rules-spine-find'), ul = h('ul', 'rules-spine-files'), more = h('p', 'rules-spine-more board-from');
    find.type = 'search'; find.value = FIND.get(repo) || ''; find.placeholder = 'Find a test file';
    find.dataset.act = 'spine-find'; find.setAttribute('aria-label', 'Find a test file');
    const tot = h('p', 'rules-spine-total');
    const shownBox = () => find.closest('.rules-spine') || box, shownList = () => shownBox().querySelector(':scope > .rules-spine-files') || ul;
    const runSave = () => save(repo, spine, view(), ok, runSave);
    const ok = button('Save', 'btn-primary', 'spine-save', `Save the ${NAME}`, runSave);
    ok.dataset.focus = spineFbKey(repo);
    const cancel = button('Cancel', 'btn-quiet', 'spine-cancel', `Cancel the change of the ${NAME}`, () => close(repo)); cancel.disabled = out;
    const totals = () => {
      const v = view();
      tot.dataset.over = String(v.over);
      tot.replaceChildren(`Picked: ${plural(v.picked.length, 'file', 'files')}, total `, h('strong', 'rules-spine-sum', secs(v.total)));
      shownBox().dataset.draft = String(v.args.length > 0);
      ok.disabled = OUT !== null || !v.args.length;
    };
    const fill = () => {
      const q = find.value.trim().toLowerCase(), hit = q ? files.filter((x) => x.file.toLowerCase().includes(q)) : files;
      const n = Math.min(hit.length, SHOWN.get(repo) || PAGE), picked = new Set(view().picked);
      shownList().replaceChildren(...hit.slice(0, n).map((x) => fileItem(x, picked.has(x.file), out, (on) => {
        if (on === now.includes(x.file)) changed.delete(x.file); else changed.set(x.file, on);
        totals();
      })));
      more.replaceChildren(hit.length ? `Showing ${n} of ${plural(hit.length, 'test file', 'test files')}` : 'No test file matches the search');
      if (n < hit.length) {
        more.append(' ', button('Show more', 'btn-quiet', 'spine-more', `Show ${Math.min(PAGE, hit.length - n)} more test files`, () => {
          SHOWN.set(repo, n + PAGE); fill();
          const b = shownList().querySelectorAll('input')[n];
          if (b) S.ctx.focusInto(b);
        }));
      }
    };
    find.addEventListener('input', () => { FIND.set(repo, find.value); SHOWN.delete(repo); fill(); });
    fill(); totals();
    const acts = h('div', 'rules-spine-acts');
    acts.append(tot, cancel, ok);
    box.append(h('p', 'board-from', 'Check the test files that the Test step of each card runs. Keep the total short: while that step is on, each card waits for it.'), find, ul, more, acts);
    if (REFUSED.has(repo)) {
      const no = h('p', 'rules-refused');
      no.setAttribute('role', 'alert');
      window.DASH_APP.text.fill(no, REFUSED.get(repo), null, new Set(), 'notes');
      box.append(no);
    }
    return box;
  }
  // The row: the Spine's chip ("<n> files, <s> s", or Not set); while the Spine is set and the rule Skip the Test step is
  // on (runs false), the warning chip in a link to that rule (spineOff(), parts/tests-runs.js); and Choose files or
  // Change, which opens the picker. A project with no test file has the chip "No test file found" alone.
  function rulesSpine(el) {
    const repo = S.d.repo, t = testsOf(repo), sp = spineOf(t);
    if (!sp) return;
    const files = filesOf(t, sp), s = SAVED.get(repo), now = s && savedShown(s, t.spine) ? s.over : sp.files;
    if (!files.length) { el.append(row('spine', NAME, WHAT, S.ctx.chip('No test file found', 'quiet'))); return; }
    const secOf = new Map(files.map((x) => [x.file, x.sec])), total = now === sp.files && sp.total !== null ? sp.total : spineDraft(now, new Map(), secOf).total;
    const chip = now.length ? S.ctx.chip(`${plural(now.length, 'file', 'files')}, ${secs(total)}`, 'info') : S.ctx.chip('Not set', 'quiet');
    const open = OPEN.has(repo) && !S.probe, words = now.length ? 'Change' : 'Choose files';
    const go = open ? null : button(words, 'btn-quiet', 'spine-open', `${NAME}: ${words.toLowerCase()}`, () => { OPEN.add(repo); draw(); });
    const off = window.DASH_TESTS_RULES.spineOff({ files: now, runs: sp.runs });
    const warn = off ? window.DASH_APP.ruleChip(S.ctx, off, 'testskip', 'rules-spine-off', 'spine-rule', repo) : null;
    el.append(row('spine', NAME, WHAT, chip, warn, go, open ? picker(repo, t.spine, files, now, secOf) : null));
  }
  // The Spine and the picker's files with their times, as the Rules panel's bare key holds them (bareOf,
  // panels/rules.js): a new Spine, or a new time of a test file, in the Tests part draws the row again with the next
  // Rules part, though the Rules part did not change.
  const spineKey = () => {
    const t = S.d ? testsOf(S.d.repo) : null, sp = spineOf(t);
    return JSON.stringify(sp ? [t.spine, filesOf(t, sp)] : null);
  };
  window.DASH_APP.part('rules-spine', function (shared) {
    ({ S, button, post, row, draw, list, num, plural, savedShown, fbDirect } = shared);
    return { rulesSpine, spineKey, spineDraft, filesOf };
  });
})();
