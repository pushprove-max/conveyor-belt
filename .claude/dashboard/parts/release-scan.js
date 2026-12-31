// SPDX-License-Identifier: Apache-2.0
// The Release panel's diff scan warnings (below the version and Release <version> in panels/release.js, which asks
// for it by name: DASH_APP.use): the snapshot's release.patternWarnings, release-prep's diff scan from the newest tag
// to the commit it tested (lib/relscan.sh): {sha, baseTag, count, items: [{kind, id, severity, file, line, summary}],
// error}. A callout shows while count is 1 or more, with each warning kept (at most 20) and its file:line; none for
// count 0, a scan that failed (its error) or no scan. A warning stops nothing: the callout changes no button. Its
// shortcut, Open the Diff Scan, opens the Tests tab with the Diff Scan view in focus (ctx.goTo, parts/app-feed.js).
// The Diff Scan view (#2677, diffPanel()): a panel of the Tests tab drawn from the Release panel's part, which
// panels/release.js gives it. Its heading counts the warnings of all the projects (scanTotal). A row for each
// project that releases with Conveyor: the scan's commit range and when release-prep began (the time of its run record
// in suites, the one the snapshot takes patternWarnings from), then a table of each warning kept (kind, id, severity, file:line and summary), or why it has none: no scan yet, no tag to
// scan from, the scan's error, or no scan warnings. The Id is a no-wrap quiet chip (release-scan-id); at 700 px and
// under, ct-board.css draws each row as a stacked row (release-scan-row): check box, kind, Id and severity, then file:line, then
// the summary, then Dismiss, each control 44 px high or more.
// Dismiss and Keep (#3054): a warning with a pattern id and a line has a quiet Dismiss, whose first click opens a
// reason field in the row (one line, 200 characters at most, not empty); its Dismiss sends release-scan-dismiss
// [<pattern id>, <file>, <line>, --why, <reason>, --sha, <the scan's commit>, --base, <its tag>] (`conveyor.sh
// release-scan dismiss`, which refuses it once a scan of another commit or tag ran) and the row leaves the table at
// once. Under the table, Dismissed Warnings lists the scan's dismissedItems (each with why, its reason) and the warnings
// dismissed here, with a Keep each (release-scan-keep [<pattern id>, <file>, <line>, --sha, <the scan's commit>,
// --base, <its tag>]), which puts the warning back in the table. Each moves the warning in the last scan's record too,
// so the page keeps what was sent (S) until it draws a record written since the write (split()).
// What the warnings mean (#3054): with one warning or more, the line "These warnings do not stop a release..." under the
// range, then a legend of each kind the table holds (a coloured chip, then the words of lib/relscan.sh's comment: LEGEND).
// The Severity column is drawn only when a warning in the table has one; a row with none in it shows a dash.
// File a fix card (#3054): a warning with a pattern id and a line has a check box (sh-pick, as a Self-heals row), and the
// table head one that checks or clears visible boxes. One checked or more shows the bar (sh-bar): "N selected", File a fix
// card, which acts on the second click (ctx.twice) and sends release-scan-file [<pattern id>:<file>:<line>...]
// (`conveyor.sh release-scan file`), and Clear. A warning with filed (the card that holds it) shows the chip
// "in card <card>" in place of its check box.
(() => {
  'use strict';
  const kindChip = (ctx, kind) => ctx.chip(kind, { Trap: 'bad', Pattern: 'info', Cascade: 'warn' }[kind]);
  const KINDS = { trap: 'Trap', pattern: 'Pattern', cascade: 'Cascade' };
  // Each kind in the words of the comment at the top of lib/relscan.sh.
  const LEGEND = { Trap: 'a pattern built into commitaudit.py.', Pattern: 'one of the patterns file.',
    Cascade: 'a file whose review findings came in a burst.' };
  // Text s in el as the Board draws text; a file:line in it links to that line in the repository repoUrl (none: no link)
  // at the commit the scan read (pw.sha), not the default branch's head, where the line may have moved since; a scan
  // with no full commit id gives no link.
  const fill = (ctx, el, s, repoUrl = null, pw = null) => ctx.text.fill(el, s, repoUrl, new Set(), 'why', undefined,
    pw && typeof pw.sha === 'string' ? pw.sha : '');
  // A project's repository on GitHub, from its release record's url (panels/release.js), or null.
  const repoOf = (ctx, rec) => ctx.text.repoOf({ repoUrl: rec && rec.url });
  const one = (s) => String(s).replace(/[\s`]+/g, ' ').trim();  // a value as a code span holds it
  const line = (s) => String(s).replace(/\s+/g, ' ').trim();     // a summary on one line, its code spans kept
  const obj = (x) => Boolean(x) && typeof x === 'object' && !Array.isArray(x);
  const VIEW = 'diffscan';  // the view's id after its part's: release-diffscan
  // One warning's parts, or null for an item of another shape: {kind, id, sev, at (file:line), sum}, '' for one not
  // given, and x, the item itself.
  function itemParts(x) {
    if (!obj(x) || !KINDS[x.kind] || typeof x.file !== 'string' || !one(x.file)) return null;
    return { kind: KINDS[x.kind], id: typeof x.id === 'string' ? one(x.id) : '',
      sev: typeof x.severity === 'string' && /^P[0-3]$/.test(x.severity) ? x.severity : '',
      at: Number.isInteger(x.line) && x.line > 0 ? `${one(x.file)}:${x.line}` : one(x.file),
      sum: typeof x.summary === 'string' && one(x.summary) ? line(x.summary) : '', x };
  }
  // One warning as a line, or '' for an item of another shape: `<Kind> <id> (<severity>) at <file:line>: <summary>`.
  function itemLine(x, compact = false) {
    const p = itemParts(x);
    if (!p) return '';
    const where = `${p.kind}${p.id ? ` \`${p.id}\`` : ''}${p.sev ? ` (${p.sev})` : ''} at \`${p.at}\``;
    return compact ? where : `${where}${p.sum ? `: ${p.sum}` : ''}.`;
  }
  const rangeOf = (pw) => `${typeof pw.baseTag === 'string' ? one(pw.baseTag) : 'the newest tag'}..${typeof pw.sha === 'string' ? pw.sha.slice(0, 12) : 'HEAD'}`;
  const warnings = (n) => `${n} ${n === 1 ? 'warning' : 'warnings'}`;
  const plain = (e) => e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey;  // a new tab or window opens it as a link
  // The callout of pw (the snapshot's release.patternWarnings), or null when it has no warning to show; rec: the
  // project's release record, whose url its file:line links are in.
  function scanPart(ctx, pw, rec) {
    if (!pw || typeof pw !== 'object' || !Number.isInteger(pw.count) || pw.count < 1) return null;
    const h = ctx.h, box = h('div', 'reason why-block release-scan');
    box.dataset.figure = 'scan';
    const lines = (Array.isArray(pw.items) ? pw.items : []).map((x) => itemLine(x, true)).filter(Boolean);
    const summary = h('div', 'release-scan-summary');
    summary.append(h('strong', null, `Diff Scan Warnings (${pw.count} advisory): `));
    if (pw.count > lines.length) lines.push(`${pw.count - lines.length} more`);
    summary.append(fill(ctx, h('span'), lines.join(' · '), repoOf(ctx, rec), pw));
    box.append(summary);
    const id = `release-${VIEW}`, go = h('a', 'btn btn-sm btn-quiet release-scan-open', 'Open the Diff Scan →');
    go.href = ctx.panelHref(id); go.dataset.act = 'release-scan-open';
    go.addEventListener('click', (e) => { if (plain(e)) return; e.preventDefault(); ctx.goTo(id); });
    box.append(go);
    return box;
  }

  // ---- the Diff Scan view ----
  let list = null;  // the Release panel's array helper (panels/release.js), which its use() of this part gives
  // The release-prep run whose scan the snapshot gives (lib/snapshot.sh: its first release run with patternWarnings).
  const scanRun = (rec) => list(rec.suites).find((s) => obj(s) && s.kind === 'release' && obj(s.patternWarnings)) || null;
  // The warnings a project's row says its scan found: 0 for no scan, no tag to scan from or a scan that failed.
  const found = (pw) => (obj(pw) && typeof pw.baseTag === 'string' && !(typeof pw.error === 'string' && line(pw.error))
    && Number.isInteger(pw.count) && pw.count > 0 ? pw.count : 0);
  // The Diff Scan's total: the warnings of each project that releases (rows: the Release panel's releasing() of the
  // part), as its rows say them (found).
  const scanTotal = (rows) => rows.reduce((a, r) => a + found(r.release.patternWarnings), 0);
  // ---- Dismiss and Keep ----
  // What was sent from this page, kept from draw to draw: mark, each warning dismissed or kept here, the last one sent
  // ({gone: true, why: the reason} or {gone: false}, with rev, wait and after, split()); open, the warnings whose reason field is open (each key: the
  // words typed); said, a project's last answer; fold, the projects whose dismissed list is open. A key: the project,
  // the scan's commit and tag (a "del" pattern's line is read at the tag), the pattern id, the file and the line, so a
  // scan of another commit or tag closes a form drawn on the last. W: each
  // key's warning as last drawn ({ctx, repo, pw, p}), which File a fix card sends.
  // pick: the keys of the warnings checked; P: each project's warnings that have a check box, as last drawn ([key]).
  const S = { mark: new Map(), open: new Map(), said: new Map(), fold: new Set(), pick: new Set() }, W = new Map(), P = new Map();
  const filters = new Map();
  // Where the warnings of pw (a scan's patternWarnings) go: shown, the table's ({kind, id, sev, at, sum, x}, itemParts());
  // gone, the dismissed list's ({p, why}). Each warning once by key(x), first in the scan's items, then in its
  // dismissedItems; its mark (marks.get(key), what was last sent from this page) wins over where the scan put it until
  // a record that holds its write is drawn, and is then dropped: release-scan dismiss and keep move the warning in the
  // last scan's record as they write the store (commands/release-scan.sh). Each such write, and each scan, gives the
  // record a rev higher than the one before (RELREV, lib/relrun.sh), and the command's answer names the rev it wrote
  // (sentRev()). The one rule: a mark holds while its answer has not come (wait: any record drawn may have been read
  // before the write), and then until a record of the rev the answer names (after) or a later one, which is the store's
  // even where it disagrees (another tab took the write back since). Each request ends the wait (send()). An answer
  // that names no rev (the record could not show the write, or the answer was lost) inherits the rev of any non-undone
  // predecessor mark plus the writes since it, waiting while one is still out; with no predecessor rev either, a record
  // of a newer rev than when the mark was sent drops it (or one that agrees, on records without rev).
  function afterOf(m) {
    if (Number.isFinite(m.after)) return m.after;
    let p = m.prev, bump = 0;
    while (p) {
      if (!p.undone) {
        bump += 1;
        if (Number.isFinite(p.after)) return p.after + bump;
      }
      p = p.prev;
    }
    return null;
  }
  function pending(m) {
    if (m.wait) return true;
    if (Number.isFinite(m.after)) return false;
    for (let p = m.prev; p; p = p.prev) if (!p.undone && p.wait) return true;
    return false;
  }
  function settled(was, pw, e) {
    const after = afterOf(was);
    if (Number.isFinite(after)) return Number.isFinite(pw.rev) && pw.rev >= after;
    if (Number.isFinite(was.rev) && Number.isFinite(pw.rev)) return pw.rev > was.rev;
    return was.rev !== pw.rev || was.gone === e.gone;
  }
  function split(pw, marks, key) {
    const all = new Map(), why = (x) => (typeof x.why === 'string' ? line(x.why) : '');
    list(pw.items).forEach((x) => { const p = itemParts(x), k = p && key(x); if (p && !all.has(k)) all.set(k, { p, gone: false, why: '' }); });
    list(pw.dismissedItems).forEach((x) => { const p = itemParts(x), k = p && key(x); if (p && !all.has(k)) all.set(k, { p, gone: true, why: why(x) }); });
    const out = { shown: [], gone: [] };
    all.forEach((e, k) => {
      const was = marks.get(k);
      if (was && !pending(was) && settled(was, pw, e)) marks.delete(k);
      const m = marks.get(k), gone = m ? m.gone : e.gone;
      if (gone) out.gone.push({ p: e.p, why: m ? m.why : e.why }); else out.shown.push(e.p);
    });
    return out;
  }
  const WHY_MAX = 200;  // a reason's most characters, as the Board server takes it
  const keyOf = (repo, pw, x) => JSON.stringify([repo, pw.sha, pw.baseTag, x.id, x.file, x.line]);
  // A warning release-scan dismiss takes: a pattern id and a line (a cascade has neither).
  const dismissable = (x) => x.kind !== 'cascade' && typeof x.id === 'string' && /^[a-z0-9][a-z0-9-]{0,63}$/.test(x.id) && Number.isInteger(x.line) && x.line > 0;
  const idChip = (ctx, id) => ctx.h('span', 'chip chip-quiet release-scan-id', id);
  // A control of the warning of key k, w as this draw has it: fn(k, w) on a click. A node ctx.patch keeps takes this
  // draw's listeners (carry(), parts/app-parts.js), so the click reads the draw now.
  function button(ctx, label, act, aria, k, w, fn) {
    const b = ctx.h('button', 'btn btn-quiet release-scan-btn', label);
    b.type = 'button'; b.dataset.act = act; b.dataset.warn = k; b.setAttribute('aria-label', aria);
    b.onclick = () => fn(k, w);
    return b;
  }
  const rsFocus = (kind, key) => `rs-${kind}:${key}`;
  const rsKey = (repo, kind, key) => `release-scan:${repo}:${kind}:${key}`;
  const clearDoneFile = (repo) => {
    const af = window.ACT_FEEDBACK, fbKey = rsKey(repo, 'file', 'all');
    const ph = af?.stateOf(fbKey)?.phase;
    if (ph === 'ok' || ph === 'bad') af.clear(fbKey);
  };
  // One action sent (POST control); undo() on a refusal, and the answer reported through ACT_FEEDBACK (and S.said for
  // file receipts kept on the panel). Each request ends in one of the two, even when its answer's words are lost (the
  // status alone then), so a mark never waits past it (split()).
  function send(ctx, repo, action, args, undo, done, fb = null) {
    const status = (r) => `the build machine answered ${r.status}`;
    ctx.post('control', { action, args, repo })
      .then((r) => r.text().then((t) => [r.ok, String(t).trim() || status(r)], () => [r.ok, status(r)]), (e) => [false, 'the build machine did not answer', e?.localError])
      .then(([ok, text, error]) => {
        if (!ok) undo();
        const msg = ok ? (typeof done === 'function' ? done(text) : done) : (error || `Not done: ${ctx.refusal(text)}`);
        if (ok) {
          if (fb?.showInSaid) S.said.set(repo, msg);
          else S.said.delete(repo);
          fb?.ctrl?.ok({ note: msg });
        } else if (fb?.ctrl) {
          S.said.delete(repo);
          fb.ctrl.fail({ reason: msg });
        } else {
          S.said.set(repo, msg);
        }
        if (ok || !fb?.ctrl) ctx.redraw();
      });
  }
  // A row's Dismiss; after its first click, the reason field and the Dismiss that sends it.
  const what = (p) => `${p.id} at ${p.at}`;
  function dismissEls(ctx, repo, pw, p) {
    const k = keyOf(repo, pw, p.x), w = { ctx, repo, pw, p };
    if (!S.open.has(k)) return [button(ctx, 'Dismiss', 'release-scan-dismiss-open', `Dismiss ${what(p)}`, k, w, (key, w) => {
      const af = window.ACT_FEEDBACK, fbKey = rsKey(w.repo, 'dismiss', key);
      if (af?.stateOf(fbKey)?.phase === 'ok') af.clear(fbKey);
      S.open.set(key, '');
      w.ctx.redraw();
    })];
    const drawer = window.DASH_APP.use('verify-ui', ctx).inlineDismissEl(() => dismiss(k, w), () => {
      S.open.delete(k);
      window.ACT_FEEDBACK?.clear(rsKey(repo, 'dismiss', k));
      ctx.redraw();
    });
    drawer.classList.add('vfy-drawer');
    const f = drawer.querySelector('input'), submit = drawer.querySelector('button');
    const focus = rsFocus('dismiss', k);
    f.classList.add('release-scan-why');
    submit.dataset.act = 'release-scan-dismiss';
    submit.dataset.warn = k;
    submit.dataset.focus = focus;
    submit.classList.add('release-scan-btn');
    submit.setAttribute('aria-label', `Dismiss ${what(p)} with this reason`);
    f.type = 'text'; f.maxLength = WHY_MAX; f.placeholder = 'Why it is a false hit, one line'; f.value = S.open.get(k); f.dataset.warn = k;
    f.setAttribute('aria-label', `Why ${what(p)} is a false hit`);
    f.addEventListener('input', () => { S.open.set(f.dataset.warn, f.value); });
    return [drawer];
  }
  // Dismiss with the reason typed: none sends nothing; else the warning leaves the table at once, and comes back on a refusal.
  function dismiss(k, w, retry = false) {
    const af = window.ACT_FEEDBACK, fbKey = rsKey(w.repo, 'dismiss', k), focus = rsFocus('dismiss', k);
    const why = line(S.open.get(k) || '').slice(0, WHY_MAX).trim(), x = w.p.x;
    if (!why) {
      af?.clear(fbKey);
      S.said.set(w.repo, `Not dismissed: give the reason ${what(w.p)} is a false hit.`);
      w.ctx.redraw();
      return;
    }
    if (af?.isRunning(fbKey)) return;
    S.said.delete(w.repo);
    const ctrl = af?.start({
      key: fbKey, focus, repo: w.repo, multiRepo: true, page: 'Diff Scan', dest: 'tests', sub: 'diffscan',
      running: 'Dismissing', done: 'Dismissed', retry,
      onDraw: () => w.ctx.redraw(),
      onRetry: () => dismiss(k, w, true),
    }) || null;
    S.open.delete(k);
    const m = { gone: true, why, rev: w.pw.rev, wait: true }, undo = mark(k, m);
    send(w.ctx, w.repo, 'release-scan-dismiss', [x.id, x.file, String(x.line), '--why', why, ...drawn(w.pw)],
      () => { if (undo()) S.open.set(k, why); },
      answered(m, `Dismissed ${what(w.p)}: the next diff scan leaves it out while that line stays as it is.`),
      { ctrl });
    w.ctx.redraw();
    if (typeof document !== 'undefined') af?.sync(document);
  }
  // The scan the page drew, as Dismiss and Keep send it: its commit and its tag (a warning's line is read at one of them).
  const drawn = (pw) => ['--sha', String(pw.sha), '--base', String(pw.baseTag)];
  // Warning k marked m; gives the undo, which restores the latest non-undone predecessor only while m is still active.
  function mark(k, m) {
    m.prev = S.mark.get(k) || null;
    S.mark.set(k, m);
    return () => {
      m.undone = true;
      if (S.mark.get(k) !== m) return false;
      let p = m.prev;
      while (p && p.undone) p = p.prev;
      if (p) S.mark.set(k, p); else S.mark.delete(k);
      return true;
    };
  }
  // The rev of the run's record that release-scan dismiss or keep wrote, from its answer (commands/release-scan.sh), or
  // null when it names none (it could not write the record).
  const sentRev = (t) => { const r = /\(the run's record: rev (\d+)\)/.exec(String(t)); return r ? Number(r[1]) : null; };
  // An accepted answer's said: mark m (its own object, so an undo that puts it back has it too) stops waiting and takes
  // the rev the write gave the record.
  const answered = (m, said) => (t) => { m.wait = false; m.after = sentRev(t); return said; };
  // A dismissed warning's Keep: it goes back in the table at once, and back in the dismissed list on a refusal.
  function runKeep(key, w, retry = false) {
    const af = window.ACT_FEEDBACK, fbKey = rsKey(w.repo, 'keep', key), focus = rsFocus('keep', key);
    if (af?.isRunning(fbKey)) return;
    const ctrl = af?.start({
      key: fbKey, focus, repo: w.repo, multiRepo: true, page: 'Diff Scan', dest: 'tests', sub: 'diffscan',
      running: 'Keeping', done: 'Kept', retry,
      onDraw: () => w.ctx.redraw(),
      onRetry: () => runKeep(key, w, true),
    }) || null;
    const x = w.p.x, m = { gone: false, rev: w.pw.rev, wait: true }, undo = mark(key, m);
    send(w.ctx, w.repo, 'release-scan-keep', [x.id, x.file, String(x.line), ...drawn(w.pw)], undo,
      answered(m, `Kept ${what(w.p)}: the next diff scan gives it again.`),
      { ctrl });
    w.ctx.redraw();
    if (typeof document !== 'undefined') af?.sync(document);
  }
  function keepEl(ctx, repo, pw, p) {
    const k = keyOf(repo, pw, p.x), w = { ctx, repo, pw, p };
    const b = button(ctx, 'Keep', 'release-scan-keep', `Keep ${what(p)}: the diff scan gives it again`, k, w, (key, w) => runKeep(key, w));
    b.dataset.focus = rsFocus('keep', k);
    return b;
  }
  // Each dismissed warning ({p, why}) with its reason and Keep.
  // After ctx.patch the list on screen can be the previous draw's node.
  function scanPage(ctx, key, items, render) {
    let drawn = false;
    return ctx.more(key, items, (page) => {
      if (drawn) return ctx.redraw();
      drawn = true;
      render(page);
    }, 50);
  }
  function goneFold(ctx, repo, pw, rows, repoUrl) {
    const h = ctx.h, det = h('details', 'release-scan-dismissed'), ul = h('ul', 'release-scan-gone-list');
    det.open = S.fold.has(repo);
    det.addEventListener('toggle', () => { if (det.open) S.fold.add(repo); else S.fold.delete(repo); });
    const more = scanPage(ctx, `dismissed-${repo}`, rows, (page) => {
      page.forEach(({ p, why }) => {
        const li = h('li', 'release-scan-gone');
        const keep = keepEl(ctx, repo, pw, p);
        li.append(kindChip(ctx, p.kind), ' ', idChip(ctx, p.id), ' ', fill(ctx, h('span', 'release-scan-at'), `\`${p.at}\``, repoUrl, pw),
          fill(ctx, h('span', 'release-scan-reason'), why ? `Reason: ${why}` : 'No reason kept.', repoUrl, pw), keep);
        ul.append(li);
      });
    });
    det.append(h('summary', 'release-scan-dismissed-head', `Dismissed Warnings (${rows.length})`), ul, more);
    return det;
  }
  // ---- File a fix card ----
  // The card that holds warning x (filed: an issue number or a card id), or ''.
  const filedOf = (x) => (typeof x.filed === 'string' ? one(x.filed) : Number.isInteger(x.filed) && x.filed > 0 ? String(x.filed) : '');
  const picked = (repo) => (P.get(repo) || []).filter((k) => S.pick.has(k));
  function scanChoices(shown, kind, query) {
    const q = query.trim().toLowerCase();
    const visible = shown.filter((p) => (kind === 'All' || p.kind === kind) && (!q || itemLine(p.x).toLowerCase().includes(q)));
    const eligible = new Set(shown.filter((p) => !filedOf(p.x) && dismissable(p.x)));
    return { visible, eligible, selectable: visible.filter((p) => eligible.has(p)) };
  }
  // A check box (sh-pick, as a Self-heals row's) on, whose change gives fn its data-warn (a key or a project) and whether it is checked.
  function pickBox(ctx, act, aria, on, data, fn) {
    const lab = ctx.h('label', 'rules-check sh-pick'), b = ctx.h('input');
    b.type = 'checkbox'; b.checked = on; b.dataset.act = act; b.dataset.warn = data; b.setAttribute('aria-label', aria);
    b.addEventListener('change', () => { fn(b.dataset.warn, b.checked); ctx.redraw(); });
    lab.append(b);
    return lab;
  }
  // A row's pick cell: "in card <card>" when a card holds the warning, its check box when release-scan file takes it.
  function pickEls(ctx, repo, pw, p) {
    const card = filedOf(p.x), k = keyOf(repo, pw, p.x);
    if (card) return [ctx.h('span', 'chip chip-quiet release-scan-filed', `in card ${card}`)];
    if (!dismissable(p.x)) return [];
    return [pickBox(ctx, 'release-scan-pick', `Check ${what(p)} for a fix card`, S.pick.has(k), k, (key, on) => {
      if (on) S.pick.add(key); else S.pick.delete(key);
      clearDoneFile(repo);
    })];
  }
  // The selection bar of a project's checked warnings, or null with none: "N selected", File a fix card and Clear.
  function barEl(ctx, repo) {
    const ks = picked(repo);
    if (!ks.length) return null;
    const af = window.ACT_FEEDBACK, fbKey = rsKey(repo, 'file', 'all'), focus = rsFocus('file', repo);
    const h = ctx.h, bar = h('div', 'sh-bar release-scan-bar'), file = h('button', 'btn btn-primary', 'File a fix card'), clear = h('button', 'btn btn-quiet', 'Clear');
    // data-arm: an armed File a fix card stays armed through a redraw only while the same warnings are checked.
    file.type = 'button'; file.dataset.act = 'release-scan-file'; file.dataset.repo = repo; file.dataset.arm = JSON.stringify(ks);
    file.dataset.focus = focus;
    if (af?.stateOf(fbKey)?.phase !== 'bad') {
      ctx.twice(file, 'spend', 'Click again to file 1 fix card', () => fileCard(ctx, file.dataset.repo));
    }
    clear.type = 'button'; clear.dataset.act = 'release-scan-clear'; clear.dataset.repo = repo;
    clear.addEventListener('click', () => {
      if (af && !af.isRunning(fbKey)) af.clear(fbKey);
      picked(clear.dataset.repo).forEach((k) => S.pick.delete(k));
      ctx.redraw();
    });
    bar.append(h('span', 'board-label', repo), h('strong', 'sh-bar-n', `${ks.length} selected`), file, clear);
    return bar;
  }
  // File a fix card's second click: release-scan-file with the project's checked warnings; they are cleared at once,
  // and checked again on a refusal. The receipt is the command's own ("filed <card> with N warnings", and those it left
  // out as already in a card), as a warning filed from another tab meanwhile goes in no second card.
  function fileCard(ctx, repo, retry = false) {
    const af = window.ACT_FEEDBACK, fbKey = rsKey(repo, 'file', 'all'), focus = rsFocus('file', repo);
    if (af?.isRunning(fbKey)) return;
    const ks = picked(repo).filter((k) => W.has(k)), ps = ks.map((k) => W.get(k).p);
    if (!ps.length) return;
    const ctrl = af?.start({
      key: fbKey, focus, repo, multiRepo: true, page: 'Diff Scan', dest: 'tests', sub: 'diffscan',
      running: 'Filing', done: 'Filed', itemNoun: ['warning', 'warnings'], retry,
      onDraw: () => ctx.redraw(),
      onRetry: () => fileCard(ctx, repo, true),
    }) || null;
    ks.forEach((k) => S.pick.delete(k));
    send(ctx, repo, 'release-scan-file', ps.map((p) => `${p.x.id}:${p.x.file}:${p.x.line}`), () => ks.forEach((k) => S.pick.add(k)),
      (t) => `${line(t.replace(/^conveyor: release-scan: f/, 'F'))}: the next diff scan shows each warning filed "in card <card>".`,
      { ctrl, showInSaid: true });
    ctx.redraw();
    if (typeof document !== 'undefined') af?.sync(document);
  }
  function warnTable(ctx, items, repoUrl, pw, repo, keys) {
    const h = ctx.h, t = h('table', 'tests-table release-scan-table'), head = h('tr'), body = h('tbody'), thead = h('thead');
    const sev = items.some((p) => p.sev);
    const all = h('th', 'release-scan-pick'); all.scope = 'col';
    all.append(keys.length ? pickBox(ctx, 'release-scan-pick-all', 'Check or clear visible warnings', keys.every((k) => S.pick.has(k)), repo,
      (r, on) => {
        keys.forEach((k) => { if (on) S.pick.add(k); else S.pick.delete(k); });
        clearDoneFile(r);
      }) : h('span', 'sr-only', 'Pick'));
    head.append(all);
    ['Kind', 'Id', ...(sev ? ['Severity'] : []), 'File:line', 'Summary'].forEach((x) => { const th = h('th', null, x); th.scope = 'col'; head.append(th); });
    const acts = h('th'); acts.scope = 'col'; acts.append(h('span', 'sr-only', 'Actions')); head.append(acts);
    const cell = (cls, ...xs) => { const td = h('td', cls); td.append(...xs); return td; };
    items.forEach((p) => {
      const tr = h('tr', 'release-scan-row vfy-card');
      if (p.sev) tr.classList.add(`sev-${p.sev}`);
      tr.append(cell('release-scan-pick', ...pickEls(ctx, repo, pw, p)), cell('release-scan-kind', kindChip(ctx, p.kind)),
        cell('release-scan-idcell', ...(p.id ? [idChip(ctx, p.id)] : [])), ...(sev ? [cell('release-scan-sev', p.sev || '—')] : []),
        fill(ctx, h('td', 'release-scan-at'), `\`${p.at}\``, repoUrl, pw), fill(ctx, h('td', 'release-scan-sum'), p.sum, repoUrl, pw),
        cell('release-scan-acts', ctx.copyActs(p.at, 'Copy ref'), ...(dismissable(p.x) ? dismissEls(ctx, repo, pw, p) : [])));
      body.append(tr);
    });
    thead.append(head); t.append(thead, body);
    return t;
  }
  // What the warnings mean, then the legend of each kind the table holds (items: itemParts()).
  function legend(ctx, items) {
    const h = ctx.h, box = h('div', 'release-scan-means'), ul = h('ul', 'release-scan-legend');
    box.append(h('p', 'row-meta', 'These warnings do not stop a release. File a fix card for the real ones and dismiss the false ones.'));
    Object.keys(LEGEND).filter((k) => items.some((p) => p.kind === k)).forEach((k) => {
      const li = h('li');
      const chip = kindChip(ctx, k);
      chip.classList.add('release-scan-kindchip');
      li.append(chip, ' ', LEGEND[k]);
      ul.append(li);
    });
    if (ul.children.length) box.append(ul);
    return box;
  }
  // The line of a project whose record keeps no scan. Each run's record (release-prep.sh relstart) replaces the one
  // before it, its scan too: a release run's keeps none, and a release-prep run's none until it has read the commits.
  // The line names that run, not "no scan yet".
  function noScanText(rec) {
    const last = list(rec.suites).find((s) => obj(s) && s.kind === 'release');
    const ver = last && typeof last.version === 'string' ? ` ${one(last.version)}` : '';
    const how = 'release-prep scans the commits since the newest tag when it runs.';
    if (last && last.step === 'release') return `The last run was \`release${ver}\`, which runs no diff scan: ${how}`;
    if (last && last.step === 'release-prep') return `The last run, \`release-prep${ver}\`, has written no diff scan yet: ${how}`;
    return `No diff scan yet: ${how}`;
  }
  // A project's row: its name, the scan's range and time, then its warnings or why it has none.
  function scanRow(ctx, rec) {
    const h = ctx.h, pw = rec.release.patternWarnings, li = h('li', 'row release-scan-view');
    li.dataset.project = String(rec.repo || ''); li.dataset.key = `${VIEW}:${li.dataset.project}`;
    li.appendChild(h('div', 'row-main')).append(h('span', 'title', String(rec.repo || '')));
    const say = (s) => li.appendChild(fill(ctx, h('p', 'row-meta'), s));
    if (!obj(pw)) { say(noScanText(rec)); return li; }
    const run = scanRun(rec), at = run && typeof run.since === 'string' ? ` by release-prep at ${ctx.when(run.since, { showZone: true })}` : '';
    const n = found(pw);
    if (typeof pw.baseTag !== 'string') { say(`No release is tagged yet, so the diff scan${at} read no commits.`); return li; }
    const err = typeof pw.error === 'string' ? line(pw.error) : '';
    if (err) { say(`The diff scan of \`${rangeOf(pw)}\`${at} failed, so it gave no warnings: ${err}`); return li; }
    say(`The diff scan of \`${rangeOf(pw)}\`${at}: ${n ? warnings(n) : 'no scan warnings'}.`);
    // The table and the dismissed list: the scan's, as this page last sent them (split()).
    const repo = li.dataset.project, repoUrl = repoOf(ctx, rec), kept = list(pw.items).filter(itemParts).length;
    const { shown, gone } = split(pw, S.mark, (x) => keyOf(repo, pw, x));
    // On the table's rows and the warnings the record does not keep, not the scan's count: a warning kept here after a
    // scan that counted it dismissed is a row, and one not kept is still a warning when each kept row is dismissed.
    const ui = window.DASH_APP.use('verify-ui', ctx), tiles = h('div', 'vfy-kpis');
    const state = filters.get(repo) || { kind: 'All', query: '' };
    const active = shown.length + Math.max(0, n - kept);
    const filter = (kind) => { state.kind = kind; ctx.redraw(); };
    tiles.append(ui.kpiTileEl({ label: 'Release Diff Range', value: rangeOf(pw), status: 'Non-blocking', tone: 'info' }),
      ui.kpiTileEl({ label: 'Active Warnings', value: active, status: `${active} open`, tone: active ? 'warn' : 'ok',
        active: state.kind === 'All', onClick: () => filter('All'), sub: 'Select warnings to file one fix card' }),
      ui.kpiTileEl({ label: 'Dismissed', value: gone.length, status: 'Restorable', sub: 'Can be restored with Keep below' }));
    li.append(tiles);
    if (shown.length || n > kept) li.append(legend(ctx, shown));
    if (shown.length) {
      filters.set(repo, state);
      const { visible, eligible, selectable } = scanChoices(shown, state.kind, state.query);
      const key = (p) => keyOf(repo, pw, p.x), keys = selectable.map(key);
      P.set(repo, Array.from(eligible, key));
      eligible.forEach((p) => W.set(key(p), { ctx, repo, pw, p }));
      const bar = ui.pillsEl(['All', ...Object.values(KINDS)], state.kind, filter,
        (kind) => `${kind} ${kind === 'All' ? shown.length : shown.filter((p) => p.kind === kind).length}`);
      bar.querySelectorAll('button').forEach((b) => b.classList.add('vfy-tab-pill'));
      bar.append(ui.searchEl('Filter warnings (/)', state.query, (query) => { state.query = query; ctx.redraw(); }));
      if (state.kind !== 'All' || state.query) bar.append(button(ctx, 'Reset', 'release-scan-reset', 'Reset warning filters', repo, null, () => { filters.delete(repo); ctx.redraw(); }));
      li.append(bar, ui.selToolbarEl(keys, new Set(picked(repo)), (next) => {
        picked(repo).forEach((k) => S.pick.delete(k));
        next.forEach((k) => S.pick.add(k));
        clearDoneFile(repo);
        ctx.redraw();
      }, `${visible.length} of ${shown.length} match · ${keys.length} selectable across all pages`));
      if (visible.length) {
        const stack = h('div', 'release-scan-stack');
        const more = scanPage(ctx, `warnings-${repo}`, visible, (page) => stack.append(warnTable(ctx, page, repoUrl, pw, repo, keys)));
        li.append(stack, more);
      } else say('No warnings match.');
    }
    if (n > kept) say(`${n - kept} more not shown here.`);
    if (gone.length) li.append(goneFold(ctx, repo, pw, gone, repoUrl));
    if (S.said.has(repo)) say(S.said.get(repo));
    return li;
  }
  // The view's panel module, drawn from part (the Release panel's id), with the rows releasing(d) gives (the Release
  // panel's, panels/release.js): each project that releases with Conveyor.
  const diffPanel = (part, releasing) => ({
    id: `${part}-${VIEW}`,
    title: 'Diff Scan',
    size: 'full',
    tab: 'tests',
    part,
    projects: true,  // filtered by Show (shownData, app-tabs.js); all releasing projects when Show is at all projects
    rows: 'all',
    // Never empty to the Board: render() draws the empty state under the nightly chip, as it draws the rows.
    isEmpty: () => false,
    empty() {},  // the Board asks for one, and calls it only when isEmpty() is true: never
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the diff scan', message)); },
    // The heading's count: the warnings of the shown projects' scans together, none when no scan found one. No count is
    // not a pass: a scan that failed or did not run adds 0, and its row says why.
    count: (d) => { const n = scanTotal(releasing(d)); return n ? warnings(n) : null; },
    // The Tests part's head notices (the nightly run's chip, the Release Tier's line) head the view, as they head each
    // Tests view (heads(), below), those of the project in view alone (inView()).
    render(el, d, ctx) {
      const ul = ctx.h('ul', 'rows'), top = inView(ctx, head.chips()), rows = releasing(d);
      P.clear();
      W.clear();
      ul.append(...rows.map((r) => scanRow(ctx, r)));
      const bars = [...P.keys()].map((repo) => barEl(ctx, repo)).filter(Boolean);
      Object.assign(head, { said: saidOf(top), ctx });
      const body = rows.length ? ul : noScan(ctx);
      const dock = ctx.h('div', 'vfy-dock');
      dock.append(...bars);
      el.classList.add('vfy-panel');
      const ui = window.DASH_APP.use('verify-ui', ctx);
      ctx.patch(el, [...(top.length ? [ui.panelHeadEl(top)] : []), body, ...(bars.length ? [dock] : [])]);
      window.ACT_FEEDBACK?.sync(el);
    },
    // Each second on the Tests tab: the Release Tier's chip turns to a warning as its last whole run passes the limit
    // with no new part (releaseChip() reads the clock), so the notices are built again and drawn when they differ. Bug:
    // with both Tests panels collapsed before their first part, no Tests draw or tick did it, and the normal colour stayed.
    tick() { heads(head.chips); },
  });
  const noScan = (ctx) => {
    const one = ctx.only();
    return ctx.state('empty', one ? `${one} does not release with Conveyor.` : 'No project releases with Conveyor, so no diff scan runs.');
  };
  // The Diff Scan's head notices: chips() builds them from the Tests part (headChips(), parts/tests-suite.js), said is
  // their words and links as drawn (a link names the project whose rule it opens, so a change of project with the same
  // words draws again), ctx the panel's.
  const head = { chips: () => [], said: '', ctx: null };
  // The notices of the project Show picks (?project=; each its data-repo, headChips()), all with every project shown.
  // Bug: after Show picked a project whose Tests part had not come, Diff Scan drew the notices of the one before.
  // A ?project= that names no project of the host is no pick (ctx.only(), parts/app-tabs.js projectOnly). Bug: a
  // bookmark of a removed project hid the notices of the project left.
  const inView = (ctx, chips) => { const only = ctx.only(); return only ? chips.filter((c) => c.dataset && c.dataset.repo === only) : chips; };
  const hrefs = (x) => [...(x.matches && x.matches('a[href]') ? [x] : []), ...(x.querySelectorAll ? x.querySelectorAll('a[href]') : [])];
  // Its class too: the Release Tier's chip turns to a warning with the same words (releaseChip(), parts/tests-suite.js).
  const saidOf = (els) => els.map((x) => [x.className, x.textContent, ...hrefs(x).map((a) => a.getAttribute('href'))].join(' ')).join('\n');
  // Called by each draw of the Tests part (panels/tests.js draw()), and with both Tests panels collapsed by each Tests
  // part they did not draw (parts/tests-suite.js folded), with its notices: the live feed draws only the panels of the
  // part that changed, so the Tests part itself draws Diff Scan again when their words or links changed. Diff Scan's
  // tick calls it too, with the notices it has, for a change that comes with the clock alone. Collapsed, Diff Scan is
  // only marked to be drawn on its expand (ctx.later()): a redraw is deferred there and leaves head.said as it was, so
  // each second's tick asked a layout round again.
  function heads(chips) {
    head.chips = chips;
    if (head.ctx && saidOf(inView(head.ctx, chips())) !== head.said && !head.ctx.later()) head.ctx.redraw();
  }
  window.DASH_APP.part('release-scan', (shared) => { if (shared && typeof shared.list === 'function') list = shared.list; return { scanPart, diffPanel, scanTotal, heads, split, scanChoices, saidOf, sentRev, noScanText, inView }; });
})();
