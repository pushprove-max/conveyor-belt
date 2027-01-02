// SPDX-License-Identifier: Apache-2.0
// The Tests panel's mutation checks, the actions asked of a file (sent, then shown in the row's box with their text),
// and the drafts of its fix issues (Optimize, Fix failures, Fix hollow cases, Fix the waiting, Make it run, Rewrite
// as a direct check, Split it, Delete it). Part of panels/tests.js, which asks for it by name (DASH_APP.use) and gives
// it what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/tests.js, set when tests.js asks for the part (DASH_APP.part, at the end).
  let S, num, list, obj, one, pct, dk, say, button, ACTS, FILES_MAX, RUNNER_WHY, ENDED, ID, BODY_MAX, NO_SEAT,
    WAIT, SENDING, actions, mmss, limitOf, used, tmodel, hollowOf, hollowSaid, verdictOf, causeSaid, failsOf,
    fixable, partsOf, kindSaid, casesSaid, runBy, draw, inForce, tests;

  // ---- mutation checks (#79): the snapshot's mutation (a file's newest check) and mutationPlace (its place in the asked list) ----
  const MUT_WHY = 'Checks wait until no card is building or testing and no test run needs a slot.';
  const mutOf = (f) => obj(f.mutation);
  // Its newest check, when it ended done with a mutant or more.
  const mutDone = (f) => { const m = mutOf(f); return m && m.state === 'done' && num(m.killed) !== null && num(m.of) ? m : null; };
  // The mutants of its newest check that its tests did not catch.
  const survivors = (f) => list((mutOf(f) || {}).survived).filter((x) => obj(x) && typeof x.source === 'string' && num(x.line) !== null);
  const trimmed = (s) => String(typeof s === 'string' ? s : '').replace(/\p{C}/gu, ' ').trim();
  // Its place in the asked list (1 first); 0 when it was asked here and the snapshot does not name it yet; null when
  // not queued. A file asked here leaves that state when the snapshot names its place, or its check is no longer the
  // one it was at the ask (mutSeen): one began, went on or ended since. A check the ask resumed keeps the older at of
  // the stopped check it goes on from. No time is compared: the ask's is the browser's clock, at and end the build machine's.
  // The whole record: a check that went on and paused again before the next snapshot has the same at, state and end,
  // and another tried.
  const mutSeen = (f) => { const m = mutOf(f); return m ? JSON.stringify(m) : ''; };
  function mutQueued(f) {
    const k = dk(f.file), was = S.mutAsked.get(k);
    if (num(f.mutationPlace) !== null) { S.mutAsked.delete(k); return f.mutationPlace; }
    if (was === undefined) return null;
    if (mutSeen(f) !== was) { S.mutAsked.delete(k); return null; }
    return 0;
  }
  // The state of its check, in words: running (mutant n of m), queued (its place), paused, failed, done, or none.
  function mutState(f) {
    const m = mutOf(f), q = mutQueued(f), of = m ? num(m.of) || 0 : 0, tried = m ? num(m.tried) || 0 : 0;
    const why = m && typeof m.reason === 'string' ? m.reason : '';
    if (m && m.state === 'running') return of ? `Running: mutant ${Math.min(tried + 1, of)} of ${of}.` : 'Running: it makes its mutants.';
    if (q !== null) return `Queued${q ? `: place ${q} in the queue, ${q - 1} ahead` : ''}. ${MUT_WHY}`;
    if (!m) return 'No check yet. Choose Mutation check in More to queue this file.';
    if (m.state === 'stopped') return `Paused${/\bcard\b|test slot/.test(why) ? ' for a card' : ''}: ${why || 'no reason recorded'}. Choose Mutation check again to resume at mutant ${Math.min(tried + 1, of)} of ${of}.`;
    if (m.state === 'failed') return `Failed: ${why || 'no reason recorded'}.`;
    return `Done ${S.ctx.when(m.end || m.at)}: ${num(m.killed) || 0} of ${of} mutants caught.`;
  }
  // The column's text: its newest done check's "caught / made", and what its check does now; "—" with neither, as the
  // other number columns.
  function mutCell(f) {
    const d = mutDone(f), m = mutOf(f), q = mutQueued(f);
    const now = m && m.state === 'running' ? 'running' : q !== null ? 'queued' : m && m.state === 'stopped' ? 'paused' : '';
    return [d ? `${d.killed} / ${d.of}` : '', now].filter(Boolean).join(' · ') || '—';
  }
  // A survivor in a line of text: its source and line, its kind and its change.
  const survivorSaid = (x) => `${x.source}:${x.line}${typeof x.kind === 'string' ? ` (${x.kind})` : ''}: \`${trimmed(x.before)}\` → \`${trimmed(x.after)}\``;
  // The bar's one line when a list action's request got no answer: the build machine may have done some of its files.
  const LOST = "No answer came back. The build machine may have done some of them: check each file's row before you press it again.";
  // One answer a file: the server answers {results: [{file, id} or {file, refused}]} for a list of files, and the text
  // of the one action (its id or address on the last line) for a single file.
  function answersOf(files, text) {
    let r;
    try { r = JSON.parse(text); } catch { r = null; }
    if (obj(r) && Array.isArray(r.results)) {
      return r.results.filter(obj).map((x) => (typeof x.id === 'string' ? { file: String(x.file), ok: true, text: x.id } : { file: String(x.file), ok: false, text: String(x.refused || 'refused') }));
    }
    const last = String(text).split('\n').pop().trim();
    return files.map((file) => ({ file, ok: true, text: last }));
  }
  // Keep one answer bar across requests. A successful POST can still refuse individual files.
  function bulk(what, action, items, left, args, done, said) {
    const mutate = action === 'mutate', kind = mutate ? 'mutate' : 'act';
    if (S.busy) { S.answers = { what, kind, lines: [], left, note: WAIT }; draw(); return; }
    const waves = items.length > FILES_MAX ? window.DASH_APP.use('heals-cards').wavesOf(items, FILES_MAX) : [items];
    if (mutate) waves.reverse();  // Each mutate ask prepends its files to the queue.
    const repo = S.d.repo, focus = mutate ? `bulk-mutate:${repo}` : `bulk-${args(waves[0])[0]}:${repo}`;
    const fbKey = `tests:${repo}:${focus}`;
    const af = window.ACT_FEEDBACK;
    const ctrl = af ? af.start({
      key: fbKey, focus, repo, page: 'Tests', dest: 'tests', sub: document.documentElement?.dataset?.ctSub || 'explorer',
      running: mutate ? 'Queuing' : 'Starting',
      done: (n) => `${n} ${n === 1 ? 'file' : 'files'} ${mutate ? 'queued' : 'started'}`,
      items: waves.length > 1 ? items.map((f) => f.file) : [], itemNoun: ['file', 'files'], hasRows: false,
      onDraw: () => draw(),
    }) : null;
    const a = S.answers = { what, kind, pending: true, lines: [], left, note: null };
    let taken = 0;
    const go = (i) => {
      const wave = waves[i], files = wave.map((f) => f.file);
      if (waves.length > 1) a.wave = `Wave ${i + 1} of ${waves.length}…`;
      const stop = (why) => {
        a.pending = false;
        a.wave = null;
        if (waves.length > 1) {
          a.note = `${what}: ${taken} of ${items.length} taken. Wave ${i + 1} stopped: ${why}`;
        }
        if (S.answers === a && taken) {
          const filed = new Set(a.lines.filter((l) => l.ok).map((l) => l.file));
          for (const file of filed) S.sel.delete(file);
        }
        return a.note;
      };
      const accepted = (text) => {
        const lines = mutate ? files.map((file) => ({ file, ok: true, text: 'queued' })) : answersOf(files, text);
        const refs = Object.fromEntries(lines.filter((l) => l.ok).map((l) => [l.file, { ref: l.text }]));
        a.lines.push(...lines);
        taken += lines.filter((l) => l.ok).length;
        if (done && repo === S.d.repo) done(lines);
        if (mutate && waves.length === 1) a.said = text.replace(/^conveyor: /, '');
        const refused = lines.find((l) => !l.ok);
        if (refused) { ctrl?.fail({ reason: refused.text, failedKey: refused.file, refs }); stop(refused.text); return; }
        ctrl?.progress({ completed: taken, refs });
        if (i + 1 < waves.length) { go(i + 1); return; }
        a.pending = false;
        if (mutate && waves.length > 1) a.said = said();
        ctrl?.ok({ count: taken, refs });
      };
      const summary = said || (() => a.note || `${what}: ${taken} of ${items.length} taken.`);
      send(action, args(wave), summary, accepted, (why, lost, came) => {
        // A 200 with lost text still queued the whole mutation request.
        if (mutate && came) { accepted(''); return summary(); }
        if (lost && !mutate) { a.said = LOST; ctrl?.lost(); return stop(LOST) || LOST; }
        a.lines.push(...files.map((file) => ({ file, ok: false, text: why })));
        ctrl?.fail({ reason: why, failedKey: files[0] });
        return stop(why);
      }, true, repo, { ctrl, keepOpen: true });
    };
    go(0);
  }
  // Keep each row queued until its check changes (mutQueued).
  function mutAsk(rows, inBar) {
    const what = 'Mutation check', files = rows.map((f) => f.file), seen = new Map(rows.map((f) => [f.file, mutSeen(f)]));
    const said = () => `Mutation check queued for ${files.length} ${files.length === 1 ? 'file' : 'files'}. ${MUT_WHY}`;
    const queued = (file) => S.mutAsked.set(dk(file), seen.get(file));
    if (inBar) {
      bulk(what, 'mutate', rows, [], (wave) => wave.map((f) => f.file), (lines) => lines.forEach((l) => queued(l.file)), said);
      return;
    }
    const note = (state, text = '') => S.notes.set(dk(files[0]), { what, state, text });
    if (S.busy) { note('refused', WAIT); draw(); return; }
    note('sending');
    const asked = () => { queued(files[0]); note('asked'); };
    send('mutate', files, said, asked, (why, lost, came) => {
      if (came) { asked(); return said(); }
      note('refused', why);
      return null;
    });
  }
  // A bar of progress: value of max, or with no max one that shows only that it goes on.
  function progress(label, value, max) { return progressEl(S.ctx.h, label, value, max); }
  // A file's mutation check now, as a bar and words: running, its mutants tried of all and the time since it began;
  // queued, a bar that goes on; else its state alone.
  function mutNow(f) {
    const h = S.ctx.h, m = mutOf(f), q = mutQueued(f), out = [];
    let text = mutState(f);
    if (m && m.state === 'running') {
      out.push(progress(`Mutation check: ${f.file}`, num(m.tried) || 0, num(m.of) || 0));
      const t0 = Date.parse(m.at || '');
      if (!Number.isNaN(t0)) text += ` ${mmss((S.ctx.now() - t0) / 1000)} so far.`;
    } else if (q !== null) out.push(progress(`Mutation check: ${f.file}`));
    out.push(h('span', null, text));
    return out;
  }

  const actBtn = (text, act, label, fn) => button(text, 'btn-quiet tests-act', act, label, fn);
  // One action sent: POST control {action, args, repo}; then(text, at) on a yes, no(refusal, lost) on a no, and the
  // answer or the refusal said. Return {prefix} from no to put earlier results before any failure, even a deadline.
  // lost: no answer came back (the fetch failed, or the connection dropped while the answer
  // was read), so the action may have been done; a string no gives back is said in place of the refusal. came: lost,
  // and a 200 came before the text broke off, so the build machine did the action; only its text (each file's answer
  // of a list) is not known. then and no run only while the project sent for is shown, unless any: callbacks that keep
  // their own project's state (Run scan's S.psSent) run for an answer that comes while another project shows.
  const CAME = 'Done: the build machine took it, but its answer was lost on the way. The next snapshot shows it.';
  const DEFAULT_STILL_SEL = '[data-local], .vfy-search, .vfy-kpi, .output-copy, [data-act="reset-filters"]';
  const fbVerb = (action) => (action === 'test-settings' || action === 'testrules' || action === 'tests' ? 'Saving'
    : action === 'suite-plan-apply' ? 'Applying' : action.endsWith('-file') || action === 'test-issue' ? 'Filing'
      : action.endsWith('-stop') ? 'Stopping' : 'Sending');
  function progressEl(h, label, value, max) {
    const b = h('progress', 'tests-progress');
    if (max) { b.max = max; b.value = Math.min(value, max); }
    b.setAttribute('aria-label', label);
    return b;
  }
  function copyText(text, sayFn) {
    const clip = window.navigator.clipboard;
    (clip && clip.writeText ? clip.writeText(text) : Promise.reject(new Error('no clipboard')))
      .then(() => sayFn('Copied.'), () => sayFn('Not copied: the browser gave no clipboard.'));
  }
  function makeButton(ctx, text, cls, act, label, fn, adminActs) {
    const b = ctx.h('button', `btn ${cls || ''}`.trim(), text);
    b.type = 'button'; b.dataset.act = act; b.setAttribute('aria-label', label || text);
    if (adminActs && adminActs.has(act)) window.DASH_APP.update.adminOnly(b);
    b.onclick = fn;  // a property, not a listener: a button the draw keeps (parts/tests-rows.js PLACE) takes its new copy's
    return b;
  }
  function makeField(ctx, act, label, value, set, o = {}, defaultMax = 300) {
    const x = ctx.h(o.area ? 'textarea' : 'input', `field rules-field tests-field${o.area ? ' tests-body' : ''}`);
    if (!o.area) x.type = 'text';
    if (o.area) x.rows = 12;
    x.maxLength = o.max || defaultMax; x.value = value; x.placeholder = o.placeholder || '';
    x.dataset.act = act; x.setAttribute('aria-label', label);
    x.addEventListener('input', () => set(x.value));
    return x;
  }
  function stillControls(root, busy, opts = {}) {
    if (!busy) return;
    const sel = opts.selector || DEFAULT_STILL_SEL;
    const acts = opts.acts || null;
    const prefix = opts.prefix || null;
    root.querySelectorAll('button, input, select, textarea').forEach((b) => {
      if (b.matches(sel)) return;
      const act = b.dataset.act || '';
      if (acts && acts.has(act)) return;
      if (prefix && prefix.test(act)) return;
      b.disabled = true;
    });
  }
  function readOutput(host, reading, id) {
    if (reading.has(id)) return reading.get(id);
    const repo = host.S.d.repo;
    const request = (async () => {
      const r = await window.fetch(`part?repo=${encodeURIComponent(repo)}&tab=tests&output=${encodeURIComponent(id)}`);
      if (!r.ok) throw new Error(await r.text() || `the Board answered ${r.status}`);
      const data = await r.json();
      if (typeof data.text !== 'string') throw new Error('the Board sent no output');
      if (reading.get(id) === request) host.S.texts.set(id, data.text);
    })().finally(() => { if (reading.get(id) === request) reading.delete(id); });
    reading.set(id, request);
    return request;
  }
  async function outputText(host, reading, id, el, format = (text) => text) {
    const repo = host.S.d?.repo;
    if (el) el.textContent = 'Loading output…';
    try {
      if (!el || !host.S.texts.has(id)) await readOutput(host, reading, id);
      if (repo !== host.S.d?.repo || !host.S.texts.has(id)) return;
      if (el && el.tagName !== 'BUTTON') el.textContent = format(host.S.texts.get(id));
      else host.draw();
    } catch (e) {
      const why = `Could not read output. ${e.message}`;
      if (el) el.textContent = why;
      else if (repo === host.S.d?.repo) host.say(why);
    }
  }
  function showOutputBtn(host, reading, a, buttonFn, onOpen) {
    const b = buttonFn('Show output', 'btn-quiet', 'show-output', 'Show action output', () => {
      onOpen?.(a);
      outputText(host, reading, a.id, b);
    });
    return b;
  }
  function sendAction(host, action, args, said, then, no, any = false, repo = host.S.d.repo, fb = null) {
    const st = host.S;
    if (st.busy) { host.say(host.WAIT); return; }
    const where = st.from;  // the panel it was sent from says its answer (say())
    const doc = typeof document !== 'undefined' ? document : null;
    const af = typeof window !== 'undefined' ? window.ACT_FEEDBACK : null;
    const clicked = st.lastBtn?.isConnected ? st.lastBtn : null;
    st.lastBtn = null;
    const btn = fb?.btn || clicked || (doc?.activeElement?.closest ? doc.activeElement.closest('button') : null);
    const actPrefix = host.focusPrefix || 'tests';
    const focus = fb?.focus || btn?.dataset?.focus || (btn?.dataset?.act ? `${actPrefix}-act:${repo}:${btn.dataset.act}` : `${actPrefix}-send:${repo}:${action}`);
    if (btn && btn.dataset && !btn.dataset.focus) btn.dataset.focus = focus;
    const ctrl = fb?.ctrl || (af ? af.start({
      key: fb?.key || `tests:${repo}:${focus}`, focus, btn, repo, page: host.fbPage || 'Tests',
      dest: host.fbDest || 'tests', sub: host.fbSub !== undefined ? host.fbSub : (doc?.documentElement?.dataset?.ctSub || ''),
      onShow: fb?.onShow || host.onShow?.(repo) || undefined,
      running: fb?.running || fbVerb(action), done: fb?.done || 'Done',
      items: fb?.items, readItem: fb?.readItem, itemNoun: fb?.itemNoun, hasRows: Boolean(fb?.hasRows || fb?.readItem),
      poll: fb?.poll || (fb?.readItem && fb?.items?.length ? () => (host.poll ? host.poll(repo) : window.CT_OVERLAYS?.refreshTests?.(repo)) : null),
      onRetry: fb?.onRetry, onDraw: () => host.draw(),
    }) : null);
    st.busy = true; host.draw();
    st.ctx.post('control', { action, args, repo }).then((r) => r.text().then((t) => {
      const at = Number(r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Answered-At') : NaN);
      return [r.ok, String(t).trim() || `the build machine answered ${r.status}`, Number.isFinite(at) && at > 0 ? at * 1000 : null, false, false, null, r.status];
    }, () => [false, 'the build machine did not answer', null, true, r.ok === true])).catch((e) => {
      const local = e?.localError;
      return [false, 'the build machine did not answer', null, !local || /^No answer\b/.test(local), false, local];
    }).then(([ok, text, at, lost, came, error, status]) => {
      st.busy = false;
      const mine = any || repo === st.d?.repo;
      if (ok && then && mine) then(text, at);
      const told = !ok && no && mine ? no(st.ctx.refusal(text), lost, came, status) : null;
      let lostResult = null;
      if (!fb?.keepOpen && ctrl && !st.busy) {
        if (ok || came) ctrl.ok({ count: fb?.items?.length });
        else if (lost) lostResult = ctrl.lost(error ? { msg: error } : undefined);
        else ctrl.fail({ reason: error || (typeof told === 'string' && told ? told : st.ctx.refusal(text)) });
      }
      if (st.busy) return;  // The next wave already drew its progress.
      host.draw();
      const message = ok ? said(text)
        : typeof told === 'string' ? told
          : came ? CAME
            : lost ? (lostResult?.msg || error || 'No answer came back. The Board checks the next snapshot.')
              : (error || `Not done: ${st.ctx.refusal(text)}`);
      host.say(told?.prefix ? told.prefix + message : message, where);
    });
  }
  function send(action, args, said, then, no, any = false, repo = S.d.repo, fb = null) {
    return sendAction({ S, say, draw, WAIT }, action, args, said, then, no, any, repo, fb);
  }
  // The Rules tab's Skip GitHub issues for: Tests page actions (#1330, the control record's rules.testissues): with
  // it On (rules.testissues off), an action that makes a card
  // (Optimize with this verdict, Fix failures, Split it and the other fix actions) starts that card at once, with no GitHub issue: its
  // draft d is sent as it is (test-issue: `conveyor.sh testissue`, which starts the card when the rule is off), in place
  // of the issue preview. With it Off, the preview opens (keep: the field to focus), to be edited and filed.
  // The draft is make(f); the preview keeps make and the test history's start it was made under (history), so a
  // snapshot with another start makes it again (redraft()).
  const noIssue = () => { const c = obj(S.d && S.d.control); return !!(c && obj(c.rules) && c.rules.testissues === false); };
  function askIssue(make, f, keep, given) {
    const judge = given || verdictOf(f.file);
    const ids = make === draftFix ? fixable(f).map((x) => x.tailId)
      : make === draftIssue || (make === draftSplit && judge?.verdict === 'split') ? [judge?.hasText && judge.id] : [];
    S.withEvidence(ids, () => previewIssue(given ? (x) => make(x, given) : make, f, keep));
  }
  function previewIssue(make, f, keep) {
    const d = make(f), k = dk(d.file), note = (state, text = '') => S.notes.set(k, { what: d.what || 'Optimize', state, text });
    S.notes.delete(k);
    // A draft that cannot be made (refused: why, as draftDirect() gives it) opens no preview and sends nothing.
    if (d.refused) { S.ask = null; note('refused', d.refused); draw(); say(d.refused); return; }
    if (!noIssue()) { S.ask = Object.assign(d, { make, history: inForce('historyStart') }); S.keep = keep || { act: 'issue-title', file: d.file }; draw(); return; }
    S.ask = null;
    if (S.busy) { note('refused', WAIT); draw(); say(WAIT); return; }
    note('sending');
    send('test-issue', [d.file, d.title, d.body], (t) => t, (t) => note('done', t), (no, lost, came) => note(came ? 'done' : 'refused', came ? CAME : no));
  }
  // An open issue preview made under another "Test history starts at" (#1384, R8) is made again from this snapshot,
  // whose failures, runs and waits count only from the new start; one its file no longer has a draft for (gone,
  // refused, or Fix failures with no failure left) closes. Either way the line says so (a refused one, why): the edits
  // typed are dropped.
  function redraft() {
    const a = S.ask;
    if (!a || a.kind !== 'issue' || !a.make || a.history === inForce('historyStart')) return;
    const f = list(tests() && tests().files).find((x) => obj(x) && x.file === a.file && window.CT_SHELL.activeTestFile(x));
    const d = f && !(a.what === 'Fix failures' && !fixable(f).length) ? a.make(f) : null;
    S.ask = d && !d.refused ? Object.assign(d, { make: a.make, history: inForce('historyStart') }) : null;
    const was = `Test history starts at changed: the ${a.what || 'Optimize'} preview of ${a.file}`;
    say(S.ask ? `${was} is made again from the runs that count now.` : d && d.refused ? `${was} is closed. ${d.refused}`
      : `${was} is closed, as nothing it named counts now.`);
  }
  // The text of an action as seen here, with the snapshot's text added: a whole text replaces it; the end of a long
  // one (textCut) is joined to it where the two meet, so the text seen before stays.
  function merge(was, t) {
    if (!t || !was) return t || was;
    const head = t.slice(0, 64);
    for (let p = was.indexOf(head, Math.max(0, was.length - t.length)); p >= 0; p = was.indexOf(head, p + 1)) if (t.startsWith(was.slice(p))) return was.slice(0, p) + t;
    for (let k = Math.min(head.length - 1, was.length); k > 0; k -= 1) if (was.endsWith(t.slice(0, k))) return was + t.slice(k);
    return `${was}\n[…]\n${t}`;
  }
  function copy(text) { return copyText(text, say); }
  // The arguments of a test action before its files: an explain's facts give their times as this page shows them, in
  // the Board's time zone and the Time set in Customize (#770), so it sends both.
  const actArgs = (how) => (how === 'explain' ? [how, '--time', window.DASH_APP.timezone().id, S.ctx.hours()] : [how]);
  // An action of a row: its box shows at once, beside its buttons: sending until the build machine answers, then
  // asked (or why it was refused) until the next snapshot says whether it runs or waits for a free place: the build
  // machine answers with its id either way; one that cannot be sent says why there.
  function start(how, file) {
    const k = dk(file), now = () => new Date(S.ctx.now()).toISOString();
    const why = how !== 'run' && !tmodel() ? NO_SEAT : S.busy ? WAIT : null;
    S.open.add(file);
    if (why) { S.started.set(k, { id: '', action: how, file, state: 'refused', reason: why }); draw(); say(`Not started: ${why}`); return; }
    S.started.set(k, { id: '', action: how, file, start: now(), state: 'sending' });
    const said = () => `Asked: ${ACTS[how]}, ${file}. ${ASKED}`;
    const begun = (text) => {
      const id = text.split('\n').pop().trim();
      if (how === 'optimize') S.keptPlans.delete(dk(id));
      S.started.set(k, { id: ID.test(id) ? id : '', action: how, file, start: now(), state: 'asked' });
    };
    // A 200 whose text was lost (came) asked for it: its id comes with the next snapshot.
    send('testaction', [...actArgs(how), file], said, begun, (reason, lost, came) => {
      if (came) { begun(''); return said(); }
      S.started.set(k, { id: '', action: how, file, state: 'refused', reason });
      return null;
    });
  }
  // Action a's name, then its file when it has one: a suite plan or pattern scan has none (file null).
  const actSaid = (a) => `${ACTS[a.action] || a.action}${typeof a.file === 'string' && a.file ? `, ${a.file}` : ''}`;
  // Code audits have a dedicated stop action. Plans and scans take stop as their first argument.
  function stopButton(a, label) {
    const audit = typeof a.action === 'string' && a.action.endsWith('-audit');
    const action = ['suite-plan', 'pattern-scan'].includes(a.action) ? a.action : 'testaction';
    const b = button(S.stopping.has(a.id) ? 'Stopping…' : 'Stop', 'btn-quiet', 'stop', label, () =>
      send(audit ? `${a.action}-stop` : action, audit ? [a.id] : ['stop', a.id],
        (t) => `Stop sent: ${actSaid(a)}. ${t}`, () => S.stopping.add(a.id)));
    if (b.dataset) b.dataset.focus = `stop:${S.d.repo}:${a.id}`;
    return audit || action !== 'testaction' ? window.DASH_APP.update.adminOnly(b) : b;
  }
  const verdictChip = (v) => S.ctx.chip(v === 'stabilise' ? 'stabilize' : v, v === 'keep' ? 'ok' : v === 'no verdict' ? 'quiet' : 'warn');
  // How an action ended: its state and time, when, its CLI, model and effort (a run has none), and its verdict (unless
  // its box shows it on the verdict line: chip false) or result.
  function result(a, chip = true, cells) {
    const h = S.ctx.h, t0 = Date.parse(a.start || ''), t1 = Date.parse(a.end || '');
    const took = Number.isNaN(t0) || Number.isNaN(t1) ? '' : mmss((t1 - t0) / 1000);
    const model = a.action === 'run' ? 'engine command, no session' : `${a.cli} · ${a.model} · ${a.effort}`;
    if (cells) {
      cells.model.append(model);
      cells.took.append(took || '—');
    }
    const state = ENDED[a.state] || String(a.state);
    const out = [h('span', 'tests-result', `${state}${!cells && took ? ` in ${took}` : ''} · ${S.ctx.when(a.end || a.start)}${cells ? '' : ` · ${model}`}`)];
    if (chip && a.action === 'judge' && typeof a.verdict === 'string') out.push(verdictChip(a.verdict));
    if (a.action === 'run' && typeof a.result === 'string') {  // the run's result: fail, or its other value
      const bad = a.result === 'fail';
      out.push(S.ctx.chip(`${bad ? 'Failed' : 'Passed'}${num(a.cpu) !== null ? `, ${one(a.cpu)} CPU s` : ''}`, bad ? 'bad' : 'ok'));
    }
    if (typeof a.reason === 'string' && a.reason) out.push(h('span', 'board-from', a.reason));
    return out;
  }
  const running = (a) => a.state === 'running';
  const queued = (a) => a.state === 'queued';
  const live = (a) => running(a) || queued(a);
  // An action asked for here that no snapshot has listed yet (state asked): the build machine took it, and it runs or
  // waits for a free place.
  const asked = (a) => a.state === 'asked';
  const ASKED = 'It runs now, or waits for a free place: the next update says which.';
  // A queued action waits for a free place; the engine starts them in the order asked.
  const ahead = (a) => actions().filter((x) => queued(x) && x.id !== a.id && String(x.asked || '') < String(a.asked || '')).length;
  const queuedSaid = (a) => `Queued, ${ahead(a)} ahead`;
  // An action now, as a bar and words: asked here, that it runs or waits; queued, how many wait before it; running,
  // the time used (against its limit); ended, its result.
  function actNow(a, chip = true) {
    const h = S.ctx.h, name = ACTS[a.action] || String(a.action);
    if (asked(a)) return [h('span', 'board-from', `Asked: ${ASKED}`)];
    if (queued(a)) return [progress(`Waiting: ${name}`), h('span', 'board-from', queuedSaid(a))];
    if (!running(a)) return result(a, chip);
    const lim = limitOf(a), u = used(a);
    return [progress(`Time used: ${name}`, u, lim), h('span', 'board-from', lim ? `Running: ${mmss(u)} of the ${mmss(lim)} time limit` : `Running: ${mmss(u)} used`)];
  }
  // The verdicts that Optimize acts on: each is one of the fixes an Optimize card picks; stabilize (#188) is Fix
  // failures' (draftFix()).
  const ACTIONABLE = ['speed up', 'split', 'merge', 'delete', 'stabilise'];
  // A judge's text without its last line when that is its VERDICT line (as lib/testaction.sh reads it): the verdict
  // line above the text says it once (#130). Copy still copies the text as written.
  const unverdict = (text) => {
    const lines = String(text).replace(/\s+$/, '').split('\n');
    return /^[\s*`_>-]*VERDICT:/i.test(lines[lines.length - 1]) ? lines.slice(0, -1).join('\n') : text;
  };
  // The judge's reason in one line (#130): the first sentence of its text that is not a heading, a list's title, a
  // HOLLOW or the VERDICT line, without its markup; cut to 160 characters.
  function reasonOf(text) {
    const l = String(text || '').split('\n').filter((x) => !/^\s*#/.test(x)).map((x) => x.replace(/\*\*|`/g, '').replace(/^\s*(?:[-*]|\d{1,4}[.)])\s*/, '').trim())
      .find((x) => x.split(/\s+/).length > 3 && !/:$/.test(x) && !/^(VERDICT|HOLLOW):/i.test(x));
    if (!l) return '';
    const s = (/^(.+?[.!?])(\s|$)/.exec(l) || [null, l])[1];
    return s.length > 160 ? `${s.slice(0, 159)}…` : s;
  }
  // The box of one action: running, a bar and the time used against its limit, its text so far, Stop and Copy;
  // queued, how many wait before it, and Stop; ended, its result (a judge's verdict line first, with Optimize with this
  // verdict when Optimize acts on it), its text (formatted, but a run's output) and Copy.
  function box(a, f, readOnly = false) {
    const h = S.ctx.h, el = h('div', 'tests-box'), head = h('div', 'tests-box-head'), name = ACTS[a.action] || String(a.action);
    el.dataset.id = a.id;
    head.append(h('span', 'board-label', name));
    if (a.state === 'sending') head.append(progress(`Sending: ${name}`), h('span', 'board-from', `Starting: ${SENDING}`));
    if (a.state === 'refused') head.append(h('span', 'tests-refused', `Not started: ${a.reason}`));
    if (a.state === 'sending' || a.state === 'refused') { el.append(head); return el; }
    const text = S.texts.get(a.id) || '', btns = h('div', 'tests-box-btns'), parts = [head];
    if (!readOnly && (live(a) || asked(a)) && ID.test(a.id)) btns.append(stopButton(a, `Stop: ${name}, ${a.file}`));
    head.append(...actNow(a, false));
    if (queued(a) || asked(a)) {
      el.append(head, btns);
      return el;
    }
    if (!running(a) && a.action === 'judge' && typeof a.verdict === 'string') parts.push(verdictLine(a, f, readOnly));
    if (a.hasText && !S.texts.has(a.id)) {
      el.append(...parts, S.showOutput(a), btns);
      return el;
    }
    const out = boxText(a, text);
    btns.append(button('Copy', 'btn-quiet', 'copy', `Copy the text: ${name}, ${a.file}`, () => copy(text)));
    el.append(...parts, out, btns);
    if (a.textCut === true && !text) el.append(h('p', 'board-from', 'The text is long: the build machine sends its end only.'));
    return el;
  }
  // A judge's verdict in its box (box), with Optimize with this verdict when it asks for a change of active file f.
  function verdictLine(a, f, readOnly = false) {
    const line = S.ctx.h('p', 'tests-verdict', 'Verdict: ');
    line.append(verdictChip(a.verdict));
    if (!readOnly && ACTIONABLE.includes(a.verdict)) {
      // The preview is on the Overview tab: it opens there, scrolled to, with the cursor in its body (#130).
      const fix = a.verdict === 'stabilise';
      const b = button('Optimize with this verdict', 'btn-quiet tests-act', 'optimize-verdict', `${fix ? 'Fix failures' : 'Optimize'} ${a.file}: preview an issue with this verdict`, () => {
        S.tabs.set(dk(f.file), 'overview');
        askIssue(fix ? draftFix : draftIssue, f, { act: 'issue-body', file: f.file, scroll: true }, a);
      });
      // A runner's time is its files' time, so no Optimize; its failures are its own, so Fix failures holds.
      if (window.DASH_TESTS_RULES.runner(f) && !fix) { b.disabled = true; b.title = RUNNER_WHY; }
      line.append(' ', b);
    }
    return line;
  }
  // The open log uses plain text while the action runs, then Markdown for reports.
  function boxText(a, text) {
    const h = S.ctx.h;
    if (running(a) || a.action === 'run') {
      const out = h('pre', 'tests-out', text || (running(a) ? 'Started. No output yet.' : 'No text.'));
      out.setAttribute('aria-live', 'polite');
      return out;
    }
    return text ? S.ctx.md(a.action === 'judge' ? unverdict(text) : text) : h('p', 'board-from', 'No text.');
  }
  // The action a row's box shows: the one started here until the snapshot lists it, else the file's newest.
  // A debugger shows in the file's Debug run box (parts/tests-debug.js), not here.
  const rowAction = (file) => S.started.get(dk(file)) || actions().find((a) => a.file === file && a.action !== 'debug') || null;
  // A text as quoted lines ('> '), so that no fence or heading in it, or in a part of it cut from its end (a closing
  // fence with its opener cut off), opens a block or ends a section: the Done-when section after it is read (issueform.sh).
  const quoted = (text) => text.split('\n').map((l) => (l ? `> ${l}` : '>')).join('\n');
  // Printable single line: replace every Unicode control or separator character with an ASCII space so Python's
  // str.isprintable() accepts every line of the body (dashboard_server_control.py test-issue).
  const printableLine = (s) => String(s == null ? '' : s).replace(/[\p{C}\p{Z}]/gu, ' ').trimEnd();
  // Neutralize runs of 3+ backticks or tildes so no quoted line matches fences.py's QFENCE or opens/closes a fence.
  const noFence = (s) => s.replace(/`{3,}|~{3,}/g, (m) => Array.from(m).join(' '));
  // Quote judge text safely for Optimize drafts, keeping as much of its end as fits maxLen (in both JS UTF-16 code
  // units and Python Unicode characters). Every output line starts with '>' and has no 3+ backticks or tildes, so no
  // fence or heading in the judge output (even after tail-truncation) can break fences.py or terminate ## Done when.
  function quoteTail(raw, maxLen) {
    if (maxLen <= 0) return '';
    const cleaned = String(raw || '').split('\n').map((l) => noFence(printableLine(l))).join('\n').trim();
    if (!cleaned) return '';
    const full = quoted(cleaned);
    if (full.length <= maxLen) return full;
    const cps = Array.from(cleaned);
    const formatFrom = (start) => quoted(`…${cps.slice(start).join('')}`);
    let lo = 1, hi = cps.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (formatFrom(mid).length <= maxLen) hi = mid;
      else lo = mid + 1;
    }
    if (lo >= cps.length) return '';
    const out = formatFrom(lo);
    return out.length <= maxLen ? out : '';
  }
  const OPTIMIZE_INTRO = [
    'Optimize this test file: find the real CPU or wall-time bottleneck first, then speed it up, split it, merge it into another test file, or delete it while keeping what it tests.',
    '',
    'How to work:',
    '- Diagnose the real bottleneck before editing (repeated setup, spawns, heavy fixtures, waits, or serialization).',
    '- Map every case to its protected behavior, failure mode, and real caller before changing code so no invariant is dropped.',
    '- Delete or merge a case only when another test already proves that behavior. Otherwise rebuild around the bottleneck with shared fixtures, less setup, deterministic sync, and the narrowest real caller within the repository\'s isolation, runner, and size limits.',
    '- Do not weaken assertions, skip required process, concurrency, or error paths, bypass the real caller, or copy production logic into test helpers.',
  ];
  // The '## Done when' section the engine's GitHub write asks of every issue it files (issueform.sh), last, with room
  // reserved for it: at most three bullets, with no fixed run count and no fixed time target.
  const OPTIMIZE_DONE = [
    '',
    '## Done when',
    '- The real bottleneck is addressed: the test file is sped up, split, merged into another file, or deleted.',
    '- Every protected behavior, real caller, and required error or concurrency path stays covered, with no weakened assertions or copied production logic.',
    '- Any deleted or merged case names the kept test that proves it, and the result follows the repository\'s isolation, runner, and size limits.',
  ];
  // Fit as many newest-first run summaries as stay within maxLen, falling back to 'none'.
  function fitRecentRuns(runs, maxLen) {
    const runParts = runs.map((r) => printableLine(`${one(r.cpu)} CPU s (${runBy(r)})`));
    if (!runParts.length) return 'none';
    const kept = [];
    for (let i = 0; i < runParts.length; i += 1) {
      const next = kept.length ? `${kept.join(', ')}, ${runParts[i]}` : runParts[i];
      if (next.length > maxLen) break;
      kept.push(runParts[i]);
    }
    return kept.length ? kept.join(', ') : 'none';
  }
  // Optional evidence list: reserve its heading and overflow line before appending items so BODY_MAX is never exceeded.
  function appendEvidenceList(target, head, items, said, remaining) {
    if (!items.length) return;
    const headCost = 2 + head.length;
    const moreLine = (n) => `- and ${n} more`;
    const chosen = [];
    let cost = headCost;
    for (let i = 0; i < items.length; i += 1) {
      const line = noFence(printableLine(`- ${said(items[i])}`));
      const leftAfter = items.length - i - 1;
      const footerCost = leftAfter > 0 ? 1 + moreLine(leftAfter).length : 0;
      if (cost + 1 + line.length + footerCost > remaining()) break;
      chosen.push(line);
      cost += 1 + line.length;
    }
    const omitted = items.length - chosen.length;
    if (omitted > 0) {
      const foot = moreLine(omitted);
      if (cost + 1 + foot.length > remaining()) return;
      chosen.push(foot);
    }
    if (chosen.length) target.push('', head, ...chosen);
  }
  // An Optimize issue's draft: the title the engine knows it by (OPTIMIZE, lib/speedproof.sh), bottleneck-first and
  // invariant-preserving instructions, measured numbers, optional hollow/mutant evidence, and a judge's verdict (the
  // one given, else the file's newest kept) with as much of the end of its text as the body holds, safely quoted.
  // Required sections, headings, verdict framing, and Done-when are reserved inside BODY_MAX before optional evidence.
  // Keep each line printable.
  function draftIssue(f, given) {
    const file = f.file, v = given || verdictOf(file), runs = list(f.runs).filter(obj), last = obj(f.lastRun) || {};
    const measured = [
      '',
      'What the Board measured:',
      `- CPU s in its last run: ${one(f.cpu)}`,
      `- Median of its runs: ${one(f.median)} CPU s (${pct(f.change)} against its median)`,
      `- Clock / CPU in its last run: ${num(last.clockPerCpu) === null ? '—' : `${one(last.clockPerCpu)}×`}`,
      `- Runs on record: ${num(f.timedRuns) || 0}. Test steps that failed in it: ${num(f.failedSteps) || 0}. Flaky entries: ${num(f.flaky) || 0}.`,
    ];
    const verdictLines = v
      ? ['', printableLine(`The judge's verdict (${v.end || v.start || 'unknown'}, ${v.cli} · ${v.model} · ${v.effort}): ${v.verdict}.`)]
      : [];
    const joinedLen = (arr) => arr.join('\n').length;
    const runsPrefix = '- Last runs, newest first: ';
    const baseLen = joinedLen([...OPTIMIZE_INTRO, ...measured, runsPrefix, ...verdictLines, ...OPTIMIZE_DONE]);
    const runsText = fitRecentRuns(runs, Math.max(0, BODY_MAX - baseLen));
    const beforeVerdict = [...OPTIMIZE_INTRO, ...measured, `${runsPrefix}${runsText}`];
    const remaining = () => BODY_MAX - joinedLen([...beforeVerdict, ...verdictLines, ...OPTIMIZE_DONE]);
    // Its hollow cases, and the mutants its tests did not catch (#79), so the card fixes them too.
    appendEvidenceList(beforeVerdict, 'Hollow cases (they prove nothing): fix each one or delete it.', hollowOf(f), hollowSaid, remaining);
    appendEvidenceList(beforeVerdict, 'Surviving mutants (the code it tests was changed, and its tests still passed): add the assertions that catch each one.', survivors(f), survivorSaid, remaining);
    const judgeLines = [...verdictLines];
    if (v) {
      const quoteHead = 'The end of its text:';
      const room = remaining() - (2 + quoteHead.length + 1);
      const quotedText = quoteTail(S.texts.get(v.id) || '', room);
      if (quotedText) judgeLines.push('', quoteHead, quotedText);
    }
    const body = [...beforeVerdict, ...judgeLines, ...OPTIMIZE_DONE].join('\n');
    return { kind: 'issue', repo: S.d.repo, file, title: `Optimize the test file ${file}`, body, verdict: v ? v.verdict : null };
  }
  // A Fix failures issue's draft (#188): the title the engine knows it by (FIXFAILS, lib/speedproof.sh), what to do, its
  // failures that no card's change caused (flaky, slow or main) with their failing cases, the cause lines of a judge (the one
  // given, else the file's newest with a verdict), the end of each failure's output as far as the body holds (quoted), and the
  // Done-when that the card's check (speedproof.sh steadyproof()) holds it to. Each line is printable, as in draftIssue().
  function draftFix(f, given) {
    const file = f.file, v = given || verdictOf(file), xs = fixable(f), line = (l) => l.replace(/\p{C}/gu, ' ').trimEnd();
    const names = [...new Set(xs.flatMap((x) => list(x.cases).filter((c) => typeof c === 'string')))];
    // Only the causes of a case among the failures the draft names: a judge's cause of a case whose failures are all
    // before the history start is no failure this issue asks to fix.
    const causes = list(v && v.causes).filter((x) => obj(x) && typeof x.case === 'string' && typeof x.kind === 'string' && names.includes(x.case));
    // A '## Done when' heading, the section the engine's Done-when check reads (donewhen.sh); plain "Done when:" is none.
    const done = ['', '## Done when', names.length
      ? line(`- The cases that failed (${names.slice(0, 10).join(', ')}${names.length > 10 ? ` and ${names.length - 10} more` : ''}) succeed in 10 runs in a row of this file alone on a test slot.`)
      : '- The file succeeds in 10 runs in a row alone on a test slot.',
    `- ${names.length ? 'They succeed' : 'It succeeds'} in a run beside the other files of the suite.`];
    const head = ['Make this test file succeed reliably, and keep what it tests. Fix the cause of its failures, in the test or in the code it tests; do not delete, skip or weaken a case so that it succeeds.',
      '', 'Its failures that no card\'s change caused, newest first (flaky: it failed, then passed when run again; slow: it ran out of time; failed on main too: it failed on main as well):'];
    // A list of items: as many as the body holds with the Done-when, with room for a line that counts the rest.
    const add = (items, said) => {
      const at = items.findIndex((x) => { const l = line(said(x)); if (head.concat(l, done).join('\n').length + 40 > BODY_MAX) return true; head.push(l); return false; });
      if (at >= 0) head.push(`- and ${items.length - at} more`);
    };
    // A line for each verdict of a step's cases: a step with a flaky case and a main case names each with its own.
    add(xs.flatMap(partsOf), (x) => `- ${x.time}, card ${num(x.issue) ? `#${x.issue}` : x.card}: ${kindSaid(x.verdict)}. Failing cases: ${casesSaid(x)}.`);
    if (causes.length) { head.push('', 'The causes the judge named:'); add(causes, (x) => `- CAUSE: ${causeSaid(x)}`); }
    // The end of each failure's output, newest first, while the body holds it; the last one cut to its end.
    const tails = [];
    let room = BODY_MAX - head.concat(done).join('\n').length - 40;
    for (const x of xs) {
      const tail = x.tail ?? S.texts.get(x.tailId);
      if (typeof tail !== 'string' || !tail.trim()) continue;
      const top = `The end of the output of card ${num(x.issue) ? `#${x.issue}` : x.card} (${x.time}):`, text = quoted(tail.split('\n').map(line).join('\n').trim());
      const need = top.length + text.length + 2;
      if (room < top.length + 40) break;
      if (need <= room) { tails.push('', top, text); room -= need; continue; }
      tails.push('', top, `…${Array.from(text).slice(-(room - top.length - 3)).join('')}`);
      break;
    }
    return { kind: 'issue', what: 'Fix failures', repo: S.d.repo, file, title: `Fix the failures of the test file ${file}`, body: head.concat(tails, done).join('\n'), verdict: v && v.verdict === 'stabilise' ? v.verdict : null };
  }
  // ---- the other fix issues (#189): Fix hollow cases, Fix the waiting, Make it run and Delete it ----
  // Each draft's title is the one the engine knows its card by (HOLLOWFIX, WAITFIX, MAKERUN and DELFILE,
  // lib/speedproof.sh), and its Done-when is how the card's check proves it fixed. A list is cut, as in draftFix(), so the
  // body with its Done-when fits BODY_MAX, with a line that counts the rest; each line is printable. A list marked
  // whole (its fourth field true) is never cut: with it the body over BODY_MAX, there is no draft (null).
  const printable = (l) => l.replace(/\p{C}/gu, ' ').trimEnd();
  function drafted(what, title, file, head, lists, done) {
    const lines = head.map(printable);
    lists.forEach(([top, items, said, whole]) => {
      if (!items.length) { if (top) lines.push('', top); return; }
      lines.push('', top);
      if (whole) { lines.push(...items.map((x) => printable(said(x)))); return; }
      const at = items.findIndex((x) => { const l = printable(said(x)); if (lines.concat(l, '', done).join('\n').length + 40 > BODY_MAX) return true; lines.push(l); return false; });
      if (at >= 0) lines.push(`- and ${items.length - at} more`);
    });
    const body = lines.concat('', '## Done when', done).join('\n');
    return body.length > BODY_MAX && lists.some((l) => l[3]) ? null : { kind: 'issue', what, repo: S.d.repo, file, title, body, verdict: null };
  }
  // Its waits (#189): the WAIT lines its newest judge named (the snapshot's waits), [{case, kind, at, reason}].
  const waitsOf = (f) => list(f.waits).filter((x) => obj(x) && typeof x.case === 'string' && typeof x.kind === 'string');
  // The search (#272): the names of the cases the snapshot knows for a file (the cases it defines, its failures', its
  // hollow cases, its waits and its flaky entries), and whether a row shows for the search text q (lower case): its
  // path holds q, or one of its case names does. caseHit: the case that matched, for a row its path did not match.
  const casesOf = (f) => [...new Set([...list(f.cases).filter((c) => typeof c === 'string'),
    ...failsOf(f).flatMap((x) => list(x.cases).filter((c) => typeof c === 'string')), ...hollowOf(f).map((x) => x.case), ...waitsOf(f).map((x) => x.case),
    ...list(S.d && S.d.flaky).filter((c) => obj(c) && typeof c.case === 'string' && c.case.includes(': ') && list(c.files).includes(f.file)).map((c) => c.case.slice(c.case.indexOf(': ') + 2))])];
  const caseHit = (f, q) => (!q || f.file.toLowerCase().includes(q) ? null : casesOf(f).find((c) => c.toLowerCase().includes(q)) || null);
  const shows = (f, q) => !q || f.file.toLowerCase().includes(q) || caseHit(f, q) !== null;
  const waitSaid = (x) => `${x.case} | ${x.kind} | ${typeof x.at === 'string' ? x.at : ''} | ${typeof x.reason === 'string' ? x.reason : ''}`;
  // Why it never ran, when the engine can tell (the snapshot's neverRun: {kind, reason}), else null.
  const neverWhy = (f) => (obj(f.neverRun) && typeof f.neverRun.reason === 'string' && f.neverRun.reason ? f.neverRun.reason : null);
  // Fix hollow cases: each hollow case (hollowOf()) as a HOLLOW line the card's check reads (speedproof.sh hollowproof()).
  const draftHollow = (f) => drafted('Fix hollow cases', `Fix the hollow cases of the test file ${f.file}`, f.file,
    ['Make each hollow case of this test file prove something: a hollow case succeeds without proving anything. Make each case below assert the behavior it names.',
      'Or delete a case when another test already proves that behavior, and name that test in your reply, on a line of its own: COVERED-BY: <test file>: <its case> | <the deleted case>.'],
    [['Its hollow cases (case | kind | reason):', hollowOf(f), (x) => `- HOLLOW: ${x.case} | ${x.kind} | ${typeof x.reason === 'string' && x.reason.trim() ? x.reason : 'no reason given'}`]],
    ['- The judge\'s hollow check of the changed file, run by the card\'s check on a model of another family than the builder\'s where one is set up, names no hollow case among the cases above and the cases the change adds or changes.',
      '- Each deleted case has its COVERED-BY line, naming a test file that is kept.']);
  // Fix the waiting: the clock and CPU seconds of its recent runs, and the waits its judge named.
  function draftWaits(f) {
    const last = obj(f.lastRun) || {}, runs = list(f.runs).filter((r) => obj(r) && num(r.sec) !== null && num(r.cpu));
    const w = waitsOf(f);
    return drafted('Fix the waiting', `Fix the waiting of the test file ${f.file}`, f.file,
      [`This test file waits more than it works: its last run took ${num(last.clockPerCpu) === null ? 'more than 2' : one(last.clockPerCpu)} times its CPU seconds on the clock. Remove or shorten its waits, and keep what its cases test: do not cut a wait so that a case no longer checks what it waited for.`],
      [['Its recent runs, newest first (clock, CPU):', runs, (r) => `- ${one(r.sec)} s on the clock for ${one(r.cpu)} CPU s (${one(r.sec / r.cpu)}×), ${runBy(r)}`],
        [w.length ? 'The waits the judge named (case | kind | file:line | reason):' : 'The judge has named no wait of it yet: find the waits in the file (sleep, polling, timeout, lock, network).', w, (x) => `- WAIT: ${waitSaid(x)}`]],
      ['- The file succeeds in 3 runs in a row alone on a test slot, and each run takes at most 2 times its CPU seconds on the clock.']);
  }
  // Make it run and Delete it, on a file that never ran: why, when the engine can tell.
  const neverSaid = (f) => `This test file has never run: no card's test step and no whole-suite run has a run of it on record. ${neverWhy(f) ? `Why, as the engine can tell: ${neverWhy(f)}.` : 'The engine cannot tell why.'}`;
  const draftRun = (f) => drafted('Make it run', `Make the test file ${f.file} run`, f.file,
    [neverSaid(f), 'Make the test command run it (or the pack\'s tests.patterns match it), or fix what stops it loading or skips it. Keep what it tests.'], [],
    ['- The card\'s test step runs this file, and it succeeds.']);
  // Rewrite as a direct check (#778): the proxy parts its newest judge with the verdict indirect named on DIRECT lines
  // (the record's direct: [{protects, check, cases}]), each as a DIRECT line the card's check reads (speedproof.sh optproof()); the
  // recent runs, as draftIssue() lists them, are the figure the check holds the file to.
  const directOf = (file) => {
    const v = verdictOf(file);
    return v && v.verdict === 'indirect' ? list(v.direct).filter((x) => obj(x) && typeof x.protects === 'string' && typeof x.check === 'string' && Array.isArray(x.cases)) : [];
  };
  // A | inside a field is written as / (#827): the card's check splits the line at |, so it keeps three fields.
  const directField = (s) => s.replace(/\|/g, '/');
  const directSaid = (x) => [x.protects, x.check, x.cases.filter((c) => typeof c === 'string').join(', ')].map(directField).join(' | ');
  // Every DIRECT line is in the body (#1384): the card's check asks and checks only the parts the issue names. When
  // they do not fit, the verdict line goes first; the runs line stays, as the card's check takes its CPU limit from it
  // (recentcpu() and slowestrun(), lib/speedproof.sh). When they still do not fit, there is no draft, and the reason
  // (refused) says so.
  function draftDirect(f) {
    const v = verdictOf(f.file), runs = list(f.runs).filter(obj), parts = directOf(f.file), what = 'Rewrite as a direct check';
    const last = ['', `- Last runs, newest first: ${runs.map((r) => `${one(r.cpu)} CPU s (${runBy(r)})`).join(', ') || 'none'}`];
    const facts = [...last, ...(v ? ['', `The judge's verdict (${v.end || v.start}, ${v.cli} · ${v.model} · ${v.effort}): ${v.verdict}.`] : [])];
    const draft = (more) => drafted(what, `Rewrite the test file ${f.file} as direct checks`, f.file,
      ['This test file checks what it protects through a proxy: it runs other test files or the suite runner, runs the real loop, or waits on a real process with a poll. Rewrite each proxy part below as the direct check named for it, and keep each case named there passing.',
        ...more],
      [['Its proxy parts (what it protects | the direct check | the cases that must keep passing):', parts, (x) => `- DIRECT: ${directSaid(x)}`, true]],
      ['- The file keeps each case that a DIRECT line above names, and adds or removes no other test file.',
        '- Run alone with the change on a test slot, the file succeeds and costs less CPU time than its recent runs.']);
    return draft(facts) || draft(last) || { what, file: f.file,
      refused: `Not drafted: the judge's ${parts.length} proxy parts (DIRECT lines), with the line of the last runs, do not fit in one issue of ${BODY_MAX} characters. Ask the judge again, or file the rewrite by hand with every DIRECT line.` };
  }
  // Split it (#768): the cases of the file in two or more test files, and the judge's reason when its newest verdict
  // is split.
  function draftSplit(f) {
    const v = verdictOf(f.file), split = !!v && v.verdict === 'split', why = split ? reasonOf(S.texts.get(v.id) || '') : '';
    const d = drafted('Split it', `Split the test file ${f.file}`, f.file,
      ['Split this test file into two or more test files of the same area. Keep each of its cases once, and unchanged.',
        ...(split ? ['', `The judge's newest verdict is split${why ? `: ${why}` : '.'}`] : [])], [],
      ['- Each case of the file is in exactly one of the new test files, unchanged.',
        '- Each new test file is under 600 lines.',
        '- The test map names the new test files.']);
    return { ...d, verdict: split ? 'split' : null };
  }
  const SPLIT_RUNNER_WHY = 'It runs other test files: split one of those, not the runner.';
  const draftDelete = (f) => drafted('Delete it', `Delete the test file ${f.file}`, f.file,
    [neverSaid(f), 'Delete it. For each of its cases that matters, name the test that already proves its behavior, on a line of its own: COVERED-BY: <test file>: <its case>. When no other test proves a case that matters, make the file run instead.'], [],
    ['- The file is deleted, and each of its cases that matters has a COVERED-BY line naming a test that proves it.']);
  window.DASH_APP.testsUI = {
    CAME, DEFAULT_STILL_SEL, progress: progressEl, copy: copyText, merge, sendAction,
    readOutput, outputText, showOutputBtn, button: makeButton, field: makeField, still: stillControls,
  };
  window.DASH_APP.part('tests-mutation', function (shared) {
    ({ S, num, list, obj, one, pct, dk, say, button, ACTS, FILES_MAX, RUNNER_WHY, ENDED, ID, BODY_MAX, NO_SEAT,
      WAIT, SENDING, actions, mmss, limitOf, used, tmodel, hollowOf, hollowSaid, verdictOf, causeSaid, failsOf,
      fixable, partsOf, kindSaid, casesSaid, runBy, draw, inForce, tests } = shared);
    return { MUT_WHY, mutDone, mutQueued, survivors, trimmed, mutState, mutCell, mutAsk, bulk, progress, mutNow, actBtn, send, CAME, LOST, printableLine, merge,
      copy, actArgs, start, actSaid, stopButton, verdictChip, result, running, queued, live, queuedSaid, actNow, reasonOf, box,
      rowAction, draftIssue, draftFix, drafted, caseHit, shows, neverWhy, draftHollow, draftWaits, draftRun,
      draftDirect, draftSplit, SPLIT_RUNNER_WHY, draftDelete, noIssue, askIssue, redraft };
  });
})();
