// SPDX-License-Identifier: Apache-2.0
// Select on the Queue page: an always-on checkbox on each actionable row of Held and Queue, and a sticky bar that does
// one action for each selected issue. Part of panels/board.js, which asks for it by name (DASH_APP.use) and gives it
// what it uses; boot.js loads it before the panels. Each issue's row, and each row of a card with no GitHub issue, has a
// checkbox (role="checkbox") beside its own lines (card() of parts/board-cards.js, the rows of parts/board-filters.js
// and parts/board-followups.js, the pinned card ids of panels/board.js). Pressing the checkbox checks or clears the row;
// pressing a GitHub issue row body opens the Issue Inspector (cards with no GitHub issue and pinned card rows do not). Each group heading (and Up Next) has "Select all <n>": the group's
// rows in view. While one row or more is checked, a sticky bar above the list shows the count, Start now, Queue,
// Hold, Depends on…, Close issue and Clear. Start now and Close issue need two presses. Start now sends one selection.
// Other actions send one row at a time (send(), the one POST control). Close issue, which no row
// has, sends the server's close-issue for each selected issue: an action that does not apply to a row skips it. The
// panel's line then says what was done, what was skipped and why, and what failed with the build machine's reason. The
// rows done leave the selection; the others stay. The selection is kept by project and issue (or card id) through each
// draw, and a row that left the lists leaves it. At most MAX rows.
(() => {
  'use strict';
  // What this part uses of panels/board.js, set when board.js asks for the part (DASH_APP.part, at the end). later:
  // the Board's shared names, read when called: rows (parts/board-rows.js), unshaped and heldCardsOf
  // (parts/board-filters.js), startable, movesOf, depend and depNumbers (parts/board-cards.js), followups and
  // pinIds (parts/board-followups.js) and guarded (parts/board-push.js) are of other parts.
  let S, num, issues, kinds, waitsOf, waitsOnly, button, say, draw, send, DEPENDS_MAX, later;
  const MAX = 50;
  // keys: the selected rows (keyOf); running: projects with a bar action out; dep: the bar's Depends on… field is open,
  // with its text; heard: the page's press listener is set (selDrawn). Start now and Close issue use the Board's own state
  // (S.armed, set by guarded(): bar()).
  const B = { keys: new Set(), running: new Set(), dep: false, depText: '', heard: false, lastKey: new Map(), targets: new Map() };
  const running = () => (S.d ? B.running.has(S.d.repo) : B.running.size > 0);
  const SEL_ACTS = ['now', 'release', 'hold', 'depends', 'close-issue'];
  const fbKeyOf = (repo, what, isPart) => `${isPart ? 'board-part' : 'board-sel'}:${repo}:${what}`;
  const focusOf = (what, isPart) => (isPart ? `part-${what}` : `sel-${what}`);
  const wordsOf = (done, notDone, activeChip, doneChip, badChip) => ({
    done, notDone, notSent: 'not sent', skipped: 'skipped', activeChip, doneChip, badChip,
    waitChip: 'Waiting', notSentChip: 'Not sent', skipChip: 'Skipped', noRefLink: true,
  });
  const SEL_META = {
    now: { running: 'Requesting', done: (n) => `${n} accepted`, words: wordsOf('accepted', 'failed', 'Requesting', 'Accepted', 'Failed') },
    release: { running: 'Queuing', done: (n) => `${n} queued`, words: wordsOf('queued', 'not queued', 'Queuing', 'Queued', 'Not queued') },
    hold: { running: 'Holding', done: (n) => `${n} held`, words: wordsOf('held', 'not held', 'Holding', 'Held', 'Not held') },
    depends: { running: 'Updating', done: (n) => `${n} updated`, words: wordsOf('updated', 'not updated', 'Updating', 'Updated', 'Not updated') },
    'close-issue': { running: 'Closing', done: (n) => `${n} closed`, words: wordsOf('closed', 'not closed', 'Closing', 'Closed', 'Not closed') },
    retry: { running: 'Retrying', done: (n) => `${n} retried`, words: wordsOf('retried', 'not retried', 'Retrying', 'Retried', 'Not retried') },
  };
  const clearDoneFeedback = (repo, isPart = false) => {
    const af = window.ACT_FEEDBACK;
    if (!af || !repo) return;
    const acts = isPart ? ['release', 'retry'] : SEL_ACTS;
    for (const what of acts) {
      const k = fbKeyOf(repo, what, isPart);
      const ph = af.stateOf(k)?.phase;
      if (ph === 'ok' || ph === 'bad') { af.clear(k); B.targets.delete(k); }
    }
    if (!isPart && B.lastKey.has(repo) && !af.isActive(B.lastKey.get(repo))) B.lastKey.delete(repo);
  };
  const clearRepoFeedback = (repo, keepKey) => {
    const af = window.ACT_FEEDBACK;
    if (!af) return;
    for (const what of SEL_ACTS) {
      const k = fbKeyOf(repo, what, false);
      if (k !== keepKey && af.isActive(k) && !af.isRunning(k)) { af.clear(k); B.targets.delete(k); }
    }
    if (!keepKey && B.lastKey.has(repo)) B.lastKey.delete(repo);
  };
  const activeSelKey = (repo) => {
    const af = window.ACT_FEEDBACK;
    if (!af) return null;
    const last = B.lastKey.get(repo);
    if (last && af.isActive(last)) return last;
    for (const what of SEL_ACTS) {
      const k = fbKeyOf(repo, what, false);
      if (af.isActive(k)) return k;
    }
    return null;
  };
  // How long Start now and Close issue wait for the second press.
  const ARM_MS = 6000;
  // A row's key: the project and its issue number, or its card id for a card with no GitHub issue.
  const keyOf = (x) => `${S.d.repo}:${typeof x.card === 'string' && x.card && num(x.issue) === null ? x.card : x.issue}`;
  // The key a row is drawn with (always on when a project and row exist).
  const selKey = (x) => (S.d && x ? keyOf(x) : null);
  // The checkbox of row el (key: selKey), named for a reader.
  function selBox(el, key, name) {
    if (!key) return [];
    const on = B.keys.has(key), box = S.ctx.h('span', 'sel-box');
    el.dataset.sel = key;
    el.classList.toggle('sel-on', on);
    box.setAttribute('role', 'checkbox'); box.setAttribute('aria-checked', String(on)); box.setAttribute('aria-label', `Select ${name}`);
    box.tabIndex = 0; box.dataset.act = 'select-row';
    return [box];
  }
  // "Select all <n>" in a group's heading (sum), before its count: n is the group's rows drawn (in view). It reads
  // "Clear these <n>" when each of them is checked. Updated in place or removed when the group has no row with a box.
  function selAll(sum, rows) {
    const ks = Array.from(rows).map((r) => r.dataset && r.dataset.sel).filter(Boolean);
    const old = sum.querySelector ? sum.querySelector(':scope > .sel-all') : null;
    if (!ks.length) { if (old) old.remove(); return; }
    const all = ks.every((k) => B.keys.has(k)), label = `${all ? 'Clear these' : 'Select all'} ${ks.length}`;
    if (old) { S.ctx.setText(old, label); return; }
    const b = S.ctx.h('button', 'btn btn-quiet sel-all', label);
    b.type = 'button'; b.dataset.act = 'select-all';
    sum.insertBefore(b, sum.querySelector(':scope > .panel-count'));
  }
  // The rows of the lists, by key (m): the issues of Held and Queue (unshaped: every issue, the filter's hidden ones
  // too), the held cards with no GitHub issue, the queued and held follow-up cards and cards to build next, and the
  // pinned card ids of queued cards (pinIds(true): the filter's hidden ones too). whole: false while GitHub did not
  // list the issues: no issue is known then, so none left the lists; the cards with no GitHub issue are known all the same.
  function listed() {
    const raw = later.unshaped(), m = new Map(), card = (x, col) => m.set(keyOf(x), { x, col, card: true });
    ['held', 'queue'].forEach((col) => issues(raw[col]).forEach((x) => { if (x && num(x.issue) !== null) m.set(keyOf(x), { x, col, card: false }); }));
    const f = later.followups();
    later.heldCardsOf().all.concat(issues(f.soon), issues(f.held)).forEach((x) => {
      if (x && typeof x.card === 'string' && x.card) card(x, x.held === true ? 'held' : 'queue');
    });
    later.pinIds(true).filter((id) => !m.has(keyOf({ card: id }))).forEach((id) => {
      const x = issues(S.d.cards).find((c) => c && c.card === id);
      card(x || { card: id }, x && x.held === true ? 'held' : 'queue');
    });
    return { m, whole: raw.held !== null && raw.queue !== null };
  }
  const idOf = (r) => String(r.card ? r.x.card : r.x.issue);
  const nameOf = (r) => (r.card ? r.x.card : `#${r.x.issue}`);
  // The name of a selected row by its key alone (no list has it now): its issue as #N, else its card id.
  const nameOfKey = (k) => { const id = k.slice(k.indexOf(':') + 1); return /^[0-9]+$/.test(id) ? `#${id}` : id; };
  function flip(key) {
    if (B.keys.has(key)) B.keys.delete(key);
    else if (B.keys.size < MAX) B.keys.add(key);
    clearDoneFeedback(S.d?.repo);
    draw();
  }
  // Select all of the group box (<details> or section.board-col): its rows drawn; cleared when each is checked.
  // For section.board-col (Up Next), scope to its direct .board-cards list so follow-up groups are not swept in.
  function flipAll(box) {
    if (!box) return;
    const sel = box.matches && box.matches('.board-col') ? ':scope > .board-cards > [data-sel]' : '[data-sel]';
    const ks = Array.from(box.querySelectorAll(sel)).map((r) => r.dataset.sel);
    if (!ks.length) return;
    if (ks.every((k) => B.keys.has(k))) ks.forEach((k) => B.keys.delete(k));
    else ks.forEach((k) => { if (B.keys.size < MAX) B.keys.add(k); });
    clearDoneFeedback(S.d?.repo);
    draw();
  }
  // Why action what does not apply to row r, or null: as the row's own buttons show (startable, movesOf).
  function skipOf(what, r, ns) {
    const x = r.x;
    if (what === 'now') return later.startable(x) ? null : waitsOf(x).length && x.forced !== true ? 'waits on another issue' : 'not built itself';
    if (what === 'release') {
      if (r.card ? x.held === true : later.movesOf(x, r.col).mine) return null;
      if (r.card || r.col !== 'held') return 'not held';
      if (kinds(x).includes('split')) return 'Split into parts';
      return kinds(x).includes('you') ? 'not built itself' : 'not held by you';
    }
    if (what === 'hold') return (r.card ? x.held !== true : r.col === 'queue' || waitsOnly(x)) ? null : 'already held';
    if (what === 'retry') return null;
    // Depends on… and Close issue (ns is empty): a card with no GitHub issue has no issue to write to or to close.
    if (r.card) return `no ${window.DASH_TRACKER.issuePhrase(S.d?.repo)}`;
    return ns.includes(x.issue) ? 'cannot depend on itself' : null;
  }
  // The row's own action for row r (close-issue, which no row has: the server's Close issue), by send(), to project repo (the one the bar was pressed in, whatever project is
  // picked while the batch is out): its answer, true when done.
  function go(what, r, ns, repo, opts) {
    const id = idOf(r);
    if (what === 'depends') return later.depend(r.x, 'add', ns, repo, opts);
    if (what === 'release') {
      const args = !r.card && later.benefitOnly(r.x) ? ['--benefit', id] : [id];
      return send('release', args, () => { if (!r.card && waitsOf(r.x).length) S.released.add(r.x.issue); }, repo, undefined, undefined, undefined, opts);
    }
    return send(what, [id], null, repo, undefined, undefined, undefined, opts);
  }
  const VERB = { release: 'Released', hold: 'Held', retry: 'Retried', depends: 'Set Depends on for', 'close-issue': 'Closed' };
  const plural = (n) => `${n} ${n === 1 ? 'issue' : 'issues'}`;
  const skipText = (skipped) => {
    if (!skipped.length) return '';
    const by = new Map();
    skipped.forEach(([n, why]) => by.set(why, (by.get(why) || []).concat([n])));
    return `Skipped ${skipped.length}: ${Array.from(by, ([why, ns]) => `${why} (${ns.join(', ')})`).join('; ')}.`;
  };
  // The line that says what the action did in project repo (repoUrl: its address): the rows done, the rows skipped by
  // reason, and each failure with its reason, drawn by the Board's text part (a code span in it as code, a file
  // linked in repo). The project's tag leads it when another project is on screen now.
  function result(what, done, skipped, failed, repo, repoUrl, status) {
    const h = S.ctx.h, line = h('span', 'board-selresult'), T = window.DASH_APP.text;
    if (repo !== S.d.repo) line.append(S.ctx.tag(repo));
    if (done.length) {
      const label = what === 'now' ? `Accepted ${done.length} for the next pick with room` : `${VERB[what]} ${plural(done.length)}`;
      line.append(S.ctx.chip(`✓ ${label}`, 'ok'), `: ${done.join(', ')}.`);
    }
    else if (!status) line.append(S.ctx.chip('Nothing done', 'quiet'));
    if (status) line.append(` ${status}`);
    if (skipped.length) line.append(` ${skipText(skipped)}`);
    failed.forEach(([n, why]) => line.append(` Not done for ${n}: `, T.fill(h('span', 'board-selwhy'), why, repoUrl, new Set(T.pathsIn(why)), 'why')));
    return line;
  }
  // Match the complete receipt to the confirmed list before using any row for Retry.
  function startReceipt(text, ids) {
    let reply;
    const invalid = (message) => Object.assign(new Error(message), { localError: message });
    try { reply = JSON.parse(text); } catch { throw invalid('Start now returned invalid JSON.'); }
    const states = ['accepted', 'pending', 'picked', 'skipped', 'failed'];
    if (typeof reply?.record?.mode !== 'string' || !Array.isArray(reply.record.now)
        || !Array.isArray(reply.results) || reply.results.length !== ids.length
        || reply.results.some((r, i) => r?.id !== ids[i] || !states.includes(r.state) || typeof r.reason !== 'string')) {
      throw invalid('Start now returned an incomplete or mismatched receipt.');
    }
    return reply;
  }
  // The action what for each selected row, to the project on screen at the press. Only one change
  // is out at a time for a project (send()): the bar waits while another is out for the project on screen.
  function run(what, ns = [], targets, opts = {}) {
    if (S.busy || running()) { say(window.DASH_APP.waitLine.text); return Promise.resolve(false); }
    const isPart = Boolean(opts.isPart || targets && !opts.retryKeys);
    const all = targets && what !== 'now' ? targets : listed().m, selection = isPart ? parts.picked : B.keys;
    const repo = S.d.repo, repoUrl = S.d.repoUrl, done = [], skipped = [], failed = [], failedKeys = [];
    const keys = Array.isArray(opts.retryKeys) ? opts.retryKeys.map(String) : Array.from(targets ? targets.keys() : selection);
    const saved = new Map(keys.filter((k) => all.has(k)).map((k) => [k, all.get(k)]));
    const af = window.ACT_FEEDBACK, meta = SEL_META[what] || SEL_META.hold;
    const fbKey = fbKeyOf(repo, what, isPart), focus = focusOf(what, isPart);
    if (!isPart) {
      clearRepoFeedback(repo, fbKey);
      B.lastKey.set(repo, fbKey);
    }
    B.targets.set(fbKey, saved);
    const ctrl = af?.start({
      key: fbKey, focus, repo, page: 'Queue', dest: 'queue', sub: isPart ? 'umbrellas' : 'board',
      running: meta.running, done: meta.done, itemNoun: what === 'now' ? ['card', 'cards'] : ['issue', 'issues'],
      realCountOnly: what === 'now',
      itemWords: meta.words, items: keys, hasRows: true, customOutcomes: true,
      retry: Boolean(opts.retry), onDraw: () => draw(),
      onRetry: (retryKeys) => {
        const nextTargets = B.targets.get(fbKey) || saved;
        if (what === 'now') {
          if (repo !== S.d?.repo) return Promise.resolve(false);
          retryKeys = retryKeys.filter((k) => selection.has(k) && nextTargets.has(k));
        }
        if (retryKeys.length) return run(what, ns, nextTargets, { retry: true, retryKeys, isPart });
        return Promise.resolve(false);
      },
    }) || null;
    const outcomes = new Map(keys.map((k) => [k, { state: 'waiting' }]));
    let answered = 0, status = '', unknown = false, undo = null;
    const starts = [], startBenefit = new Set(), releasedBenefit = [];
    const undoByAt = (action, items) => (r) => {
      const byAt = new Map();
      for (const { id, at } of items) {
        if (!byAt.has(at)) byAt.set(at, []);
        byAt.get(at).push(id);
      }
      return Array.from(byAt.entries()).reduce(
        (p, [at, list]) => p.then((good) => (good ? send(action, ['--undo', at, ...list], null, r) : false)),
        Promise.resolve(true),
      );
    };
    ctrl?.progress({ completed: 0, outcomes });
    B.running.add(repo);
    const one = (k) => {
      const r = all.get(k);
      // An issue while GitHub did not list the issues: nothing says what it is now.
      const why = r ? skipOf(what, r, ns) : `${window.DASH_TRACKER.trackerSubject(repo)} did not list it`;
      if (why) {
        skipped.push([r ? nameOf(r) : nameOfKey(k), why]);
        outcomes.set(k, { state: 'skipped', reason: why });
        answered += 1;
        if (what === 'now') return;
        ctrl?.progress({ completed: answered, outcomes });
        draw();
        return;
      }
      outcomes.set(k, { state: 'filing' });
      if (what === 'now') { starts.push(k); if (later.benefitOnly(r.x)) startBenefit.add(k); return; }
      ctrl?.progress({ completed: answered, outcomes });
      draw();
      let lastRefusal = null, relAt = null;
      const rowOpts = { quiet: true, onRefuse: (msg) => { lastRefusal = msg; } };
      if (what === 'release') {
        rowOpts.batchRecord = (text) => {
          if (!r.card && later.benefitOnly(r.x)) relAt = later.releaseLineAt('release', text, idOf(r));
          return later.recordLine(text);
        };
      }
      return Promise.resolve(go(what, r, ns, repo, rowOpts)).then((ok) => {
        if (ok) {
          done.push(nameOf(r));
          if (what === 'release' && !r.card && later.benefitOnly(r.x)) releasedBenefit.push({ id: idOf(r), at: relAt });
          selection.delete(k);
          outcomes.set(k, { state: 'filed' });
        } else {
          // A line about another project kept on screen (say) is not this one's reason.
          const said = lastRefusal !== null
            ? lastRefusal
            : (S.said && S.said.repo === repo && typeof S.said.text === 'string' ? S.said.text.replace(/^Not done: /, '') : 'not done');
          failed.push([nameOf(r), said]);
          failedKeys.push(k);
          outcomes.set(k, { state: 'not-filed', reason: said });
        }
        answered += 1;
        ctrl?.progress({ completed: answered, outcomes });
        draw();
      });
    };
    const start = async () => {
      keys.forEach(one);
      ctrl?.progress({ completed: answered, outcomes });
      if (!starts.length) return;
      draw();
      const ids = starts.map((k) => idOf(all.get(k)));
      let rows, reason;
      const ok = await send('now', ['--batch', ...ids], null, repo, undefined, undefined, undefined, {
        quiet: true, onRefuse: (msg, code) => {
          reason = msg;
          // Validation and grant refusals precede dispatch. A timeout or lost
          // response can follow writes, so it must never populate Retry.
          if (code === 400 || code === 403) rows = ids.map(() => ({ state: 'failed', reason }));
        },
        batchRecord: (text) => {
          const reply = startReceipt(text, ids);
          rows = reply.results;
          return JSON.stringify(reply.record);
        },
      });
      if (!ok && !rows) {
        unknown = true;
        starts.forEach((k) => outcomes.set(k, { state: 'waiting' }));
        status = `Unconfirmed for ${starts.map(nameOfKey).join(', ')}. ${reason || window.DASH_APP.NO_ANSWER} Check Queue before asking again.`;
        return;
      }
      const pending = [], picked = [], acceptedBenefit = [];
      rows.forEach(({ state, reason }, i) => {
        const k = starts[i], name = nameOfKey(k);
        if (state === 'failed') {
          failed.push([name, reason]);
          failedKeys.push(k);
          outcomes.set(k, { state: 'not-filed', reason });
        } else if (state === 'skipped') {
          skipped.push([name, reason]);
          outcomes.set(k, { state: 'skipped', reason });
        } else {
          if (state === 'accepted' && startBenefit.has(k)) acceptedBenefit.push({ id: ids[i], at: later.releaseLineAt('now', reason, ids[i]) });
          (state === 'pending' ? pending : state === 'picked' ? picked : done).push(name);
          selection.delete(k);
          outcomes.set(k, { state: 'filed', doneChip: state === 'picked' ? 'Already picked' : 'Accepted' });
        }
      });
      const nowUndo = acceptedBenefit.filter((x) => x.at);
      if (nowUndo.length > 0) undo = undoByAt('now', nowUndo);
      status = [pending.length && `Already waiting for a pick: ${pending.join(', ')}.`,
        picked.length && `Already picked: ${picked.join(', ')}.`,
        nowUndo.length > 0 && nowUndo.length < done.length && `Undo covers ${nowUndo.map((x) => `#${x.id}`).join(', ')}.`].filter(Boolean).join(' ');
      ctrl?.progress({ completed: keys.length, outcomes });
    };
    const work = what === 'now' ? start() : keys.reduce((p, k) => p.then(() => one(k)), Promise.resolve());
    return work.then(() => {
      B.running.delete(repo);
      if (what === 'release') {
        const relUndo = releasedBenefit.filter((x) => x.at);
        if (relUndo.length > 0) {
          undo = undoByAt('release', relUndo);
          if (relUndo.length < done.length) status = [status, `Undo covers ${relUndo.map((x) => `#${x.id}`).join(', ')}.`].filter(Boolean).join(' ');
        }
      }
      if (what === 'depends' && done.length && S.d && repo === S.d.repo) { B.dep = false; B.depText = ''; }
      const skipNote = skipText(skipped);
      if (unknown) {
        ctrl?.fail({ outcomes, retryKeys: [], summary: status, reason: status });
      } else if (failedKeys.length) {
        const sum = [af?.rules?.summaryText(done.length, failedKeys.length, 0, skipped.length, meta.words) || '', skipNote, status].filter(Boolean).join('. ');
        const firstReason = outcomes.get(failedKeys[0])?.reason || '';
        const reason = failedKeys.length === 1 && firstReason ? firstReason : (firstReason ? `${sum}: ${firstReason}` : sum);
        ctrl?.fail({ outcomes, retryKeys: failedKeys, summary: sum, reason });
      } else {
        ctrl?.ok({
          count: done.length,
          doneText: !done.length && status ? status : !done.length && skipped.length ? 'Nothing done' : undefined,
          note: [done.length && status, skipNote].filter(Boolean).join(' '),
        });
      }
      say(result(what, done, skipped, failed, repo, repoUrl, status), S.d && repo === S.d.repo && undo ? () => undo(repo) : null, undefined, repo);
      draw();
      return true;
    }, (e) => {
      B.running.delete(repo);
      ctrl?.fail({ reason: e?.message || 'Action failed.' });
      draw();
      throw e;
    });
  }
  // Depends on…: the issue numbers typed, for each selected issue.
  function addDeps() {
    const ns = later.depNumbers(B.depText);
    if (!ns.length) { say('Type the number of an open issue they depend on.'); return; }
    if (ns.length > DEPENDS_MAX) { say(`At most ${DEPENDS_MAX} issues at once.`); return; }
    run('depends', ns);
  }
  const NOW = 'sel-now', CLOSE = 'sel-close';
  // The armed state holds only while no other input comes: each key pressed (a shortcut, Tab, Escape: any keydown),
  // each press of a pointer (pointerdown, of any button: a right press before its menu opens, a middle press), a click
  // and a menu key (contextmenu) end it, except a new main-button press, Enter or Space on the same button.
  // Capture sees presses that a part stops. Holding Enter must not count as a second press.
  function otherPress(e) {
    if (S.armed !== NOW && S.armed !== CLOSE) return;
    const key = e.type === 'keydown', onIt = e.target.closest?.(`[data-act="${S.armed}"]`);
    const press = onIt && (key ? e.key === 'Enter' || e.key === ' ' : e.type !== 'contextmenu' && !e.button);
    if (press && key && e.repeat) { e.preventDefault(); e.stopPropagation(); return; }
    if (press) return;
    S.armed = false; draw();
  }
  // The selected rows that are GitHub issues: the ones Close issue can close.
  const issueKeys = () => Array.from(B.keys).filter((k) => /^#/.test(nameOfKey(k))).length;
  // The bar above the list shows the count, actions, Clear, the open Depends on… field and the limit at MAX.
  function bar(m) {
    const h = S.ctx.h, n = B.keys.size, bar = h('div', 'board-selbar'), off = S.busy || running();
    const repo = S.d ? S.d.repo : '', af = window.ACT_FEEDBACK;
    bar.setAttribute('role', 'toolbar'); bar.setAttribute('aria-label', 'Act on the selected issues');
    const plainBtn = (text, cls, key) => {
      const b = h('button', `btn ${cls || ''} ${key}`.trim(), text);
      b.type = 'button'; b.dataset.act = key; b.dataset.focus = key;
      return b;
    };
    const bindFb = (b, what, disabled) => {
      const fk = fbKeyOf(repo, what, false), st = af?.stateOf(fk);
      b.dataset.focus = focusOf(what, false);
      b.disabled = st?.phase === 'bad' ? false : disabled;
      return b;
    };
    // Each button has a class of its own (its key): a part drawn again is found by its tag and class (ctx.renew).
    const act = (text, cls, key, fn, what = null) => {
      const fk = what ? fbKeyOf(repo, what, false) : null;
      const isBad = Boolean(fk && af?.stateOf(fk)?.phase === 'bad');
      const b = isBad ? plainBtn(text, cls, key) : button(text, `${cls} ${key}`, key, `${text} for the ${plural(n)} selected`, fn);
      if (!what) { b.disabled = off; return b; }
      bindFb(b, what, off);
      return b;
    };
    const dep = act('Depends on…', 'btn-quiet', 'sel-depends', () => { B.dep = !B.dep; draw(); }, 'depends');
    dep.setAttribute('aria-expanded', String(B.dep));
    const startItems = Array.from(B.keys).filter((k) => m.has(k) && later.startable(m.get(k).x)).map((k) => m.get(k).x);
    const benefitStart = startItems.length > 0 && startItems.every((x) => later.benefitOnly(x));
    const nowFk = fbKeyOf(repo, 'now', false), nowBad = af?.stateOf(nowFk)?.phase === 'bad';
    const now = nowBad ? plainBtn('Start now', 'btn-primary', NOW)
      : benefitStart ? button('Start now', `btn-primary ${NOW}`, NOW, `Start now for the ${plural(n)} selected`, () => run('now'))
        : later.guarded(NOW, 'spend', 'Start now', `Click again to start ${plural(startItems.length)}`,
          NOW, `Start now for the ${plural(n)} selected`, () => run('now'), ARM_MS);
    now.classList.add(NOW, 'btn-primary');
    bindFb(now, 'now', off);
    // Close issue, a button that cannot be undone ('final'). Armed, guarded() gives it the ask as its words and label,
    // aria-pressed and data-armed (the page then does not reload for a new version: app-view.js busy()).
    const issuesIn = issueKeys(), closeFk = fbKeyOf(repo, 'close-issue', false), closeBad = af?.stateOf(closeFk)?.phase === 'bad';
    const close = closeBad ? plainBtn('Close issue', 'btn-final', CLOSE) : later.guarded(CLOSE, 'final', 'Close issue', `Click again to close ${plural(issuesIn)}`,
      CLOSE, `Close issue for the ${plural(n)} selected`, () => run('close-issue'), ARM_MS);
    close.classList.add(CLOSE);
    bindFb(close, 'close-issue', off || !issuesIn);
    bar.append(h('span', 'sel-count', `${n} selected`), now,
      act('Queue', 'btn-quiet', 'sel-release', () => run('release'), 'release'),
      act('Hold', 'btn-quiet', 'sel-hold', () => run('hold'), 'hold'),
      dep, close,
      act('Clear', 'btn-quiet', 'sel-clear', () => { B.keys.clear(); B.dep = false; clearRepoFeedback(repo); draw(); }));
    if (n >= MAX) bar.append(h('p', 'sel-max', `${MAX} is the most in one selection`));
    if (B.dep) {
      const f = h('input', 'field'), box = h('div', 'sel-deps');
      f.type = 'text'; f.dataset.act = 'sel-dep-input'; f.placeholder = 'Issue numbers: 7, 9'; f.value = B.depText;
      f.setAttribute('aria-label', 'Open issues the selected issues depend on');
      f.addEventListener('input', () => { B.depText = f.value; });
      f.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); addDeps(); } });
      box.append(f, act('Add', 'btn-quiet', 'sel-dep-add', addDeps));
      bar.append(box);
    }
    return bar;
  }
  // A press on a row's checkbox checks or clears it (leaving GitHub issue row body clicks for the Issue Inspector), and Select all
  // checks its group: delegated on .board so rows kept by rows() keep working across refreshes.
  function listen(board) {
    board.addEventListener('click', (e) => {
      if (!e.target || !e.target.closest) return;
      if (e.target.closest('[data-act="list-more"], [data-act="list-all"]')) selectionTools(board);
      const all = e.target.closest('[data-act="select-all"]');
      if (all) { e.preventDefault(); e.stopPropagation(); flipAll(all.closest('details, .board-col')); return; }
      const box = e.target.closest('.sel-box');
      if (!box) return;
      const row = box.closest('[data-sel]');
      if (!row) return;
      e.preventDefault(); e.stopPropagation(); flip(row.dataset.sel);
    });
    board.addEventListener('keydown', (e) => {
      const box = e.target && e.target.closest ? e.target.closest('.sel-box') : null;
      if (!box || (e.key !== ' ' && e.key !== 'Enter')) return;
      e.preventDefault(); e.stopPropagation(); flip(box.closest('[data-sel]').dataset.sel);
    });
  }
  const parts = { picked: new Set(), search: '', state: '' };
  function partPick(ref) {
    const k = `${S.d.repo}:${ref}`, pick = S.ctx.h('input');
    pick.type = 'checkbox';
    pick.dataset.act = 'pick-part';
    pick.dataset.repo = S.d.repo;
    pick.setAttribute('aria-label', `Select ${ref}`);
    // renew compares markup, so include the check in the markup as well.
    pick.defaultChecked = parts.picked.has(k);
    pick.addEventListener('change', () => {
      if (pick.checked) parts.picked.add(k); else parts.picked.delete(k);
      clearDoneFeedback(S.d?.repo, true);
      draw();
    });
    return pick;
  }
  function partTools(box, groups) {
    const h = S.ctx.h, tools = h('div', 'umbrella-tools'), filters = h('div', 'rules-held-tools');
    const search = h('input', 'field rules-search');
    search.type = 'search';
    search.placeholder = 'Search umbrellas';
    search.dataset.act = 'umbrella-search';
    search.setAttribute('aria-label', search.placeholder);
    search.value = parts.search;
    search.addEventListener('input', () => { parts.search = search.value; draw(); });
    const state = window.DASH_APP.use('verify-ui', S.ctx).filterButtons('Filter umbrellas by state',
      [['', `All (${groups.length})`], ['blocked', 'Has Blocked'], ['open', 'Not Closed']], parts.state,
      (value) => { parts.state = value; draw(); });
    state.dataset.act = 'umbrella-state';
    filters.append(search, state);
    const visible = new Set(), all = new Map(), q = parts.search.trim().toLowerCase();
    for (const { det, u, children } of groups) {
      det.hidden = !`#${u.issue} ${u.title || ''}`.toLowerCase().includes(q)
        || (parts.state === 'blocked' && !children.some((p) => p.state === 'blocked'))
        || (parts.state === 'open' && !u.notClosed);
      children.forEach((p) => {
        const k = `${S.d.repo}:${p.ref}`;
        all.set(k, p);
        if (!det.hidden) visible.add(k);
      });
    }
    for (const k of parts.picked) if (!all.has(k)) parts.picked.delete(k);
    const bar = window.DASH_APP.use('verify-ui', S.ctx).selToolbarEl([...visible], parts.picked, (next) => {
      parts.picked.clear();
      next.forEach((k) => parts.picked.add(k));
      clearDoneFeedback(S.d?.repo, true);
      draw();
    });
    bar.dataset.targets = JSON.stringify([...visible]);
    tools.append(filters, bar);
    if (!visible.size) tools.append(h('p', 'board-empty', groups.length ? 'No matching parts.' : 'No open umbrellas.'));
    box.prepend(tools);
    if (!parts.picked.size) return;
    const dock = h('div', 'board-selbar umbrella-dock');
    dock.append(h('span', 'sel-count', `${parts.picked.size} selected`));
    for (const what of ['release', 'retry']) {
      const targets = new Map();
      for (const k of parts.picked) {
        const p = all.get(k);
        const isCard = Boolean(p.isCard || (p.card && !(num(p.card.issue) > 0) && typeof p.card.card === 'string' && p.card.card));
        if (!p.card || (!isCard && !(num(p.card.issue) > 0))) continue;
        if (what === 'retry' ? p.state === 'blocked' : isCard ? p.card.held === true : later.movesOf(p.card, p.col).mine) {
          targets.set(k, { x: p.card, col: p.col, card: isCard });
        }
      }
      const n = targets.size, ids = [...targets.keys()].join(',');
      const fk = fbKeyOf(S.d.repo, what, true), af = window.ACT_FEEDBACK, st = af?.stateOf(fk);
      const act = () => run(what, [], targets, { isPart: true });
      const b = st?.phase === 'bad'
        ? Object.assign(h('button', `btn ${what === 'retry' ? 'btn-cost' : 'btn-primary'}`, what === 'retry' ? `Retry blocked (${n})` : `Queue held parts (${n})`), { type: 'button' })
        : what === 'retry'
          ? later.guarded(`part-retry:${ids}`, 'spend', `Retry blocked (${n})`, `Click again to retry ${n}`, 'part-retry', null, act)
          : button(`Queue held parts (${n})`, 'btn-primary', 'part-release', null, act);
      b.dataset.act = focusOf(what, true);
      b.dataset.focus = focusOf(what, true);
      b.disabled = st?.phase === 'bad' ? false : (!n || running() || S.busy);
      b.dataset.targets = ids;
      dock.append(b);
    }
    dock.append(button('Clear', 'btn-quiet sel-clear', 'part-clear', null, () => { parts.picked.clear(); clearDoneFeedback(S.d?.repo, true); draw(); }));
    box.append(dock);
  }
  function selectionTools(board) {
    const ids = [...new Set(Array.from(board.querySelectorAll('.board-col:not([hidden]) [data-sel]'), (r) => r.dataset.sel))];
    let box = board.parentElement.querySelector('.queue-tools');
    if (!box) {
      box = S.ctx.h('div', 'queue-tools');
      board.before(box);
    }
    const ui = window.DASH_APP.use('verify-ui', S.ctx);
    const tools = ui.selToolbarEl(ids, B.keys, (next) => {
      B.keys.clear();
      for (const k of next) {
        if (B.keys.size === MAX) break;
        B.keys.add(k);
      }
      if (!B.keys.size) B.dep = false;
      clearDoneFeedback(S.d?.repo);
      draw();
    });
    // Equal counts after a filter change can still mean different click targets.
    tools.dataset.targets = JSON.stringify(ids);
    const fresh = S.ctx.h('div');
    fresh.append(tools);
    S.ctx.renew(box, fresh);
  }
  function decorateRows(board) {
    const af = window.ACT_FEEDBACK, repo = S.d ? S.d.repo : '';
    const key = af ? activeSelKey(repo) : null;
    for (const row of board.querySelectorAll('[data-sel]')) {
      const prev = row.querySelector(':scope > .af-state');
      if (prev) prev.remove();
      const k = row.dataset.sel;
      const st = key ? af.stateOf(key) : null;
      const start = key === fbKeyOf(repo, 'now', false);
      const waiting = start && issues(later.ctl()?.now).some((id) => k === `${repo}:${id}`);
      if (st && st.itemStates?.has(k) && !waiting) {
        const slot = af.rowState(row, key, k, null, S.d.repoUrl, false);
        if (slot) row.append(slot);
      } else {
        row.classList.remove('is-now', 'is-bad', 'is-done', 'is-wait');
      }
    }
  }
  // Each draw of the Board panel el (cards()): drop rows that left the lists, and show the sticky bulk bar while 1+
  // rows are checked.
  function selDrawn(el) {
    const board = el.querySelector('.board'), { m, whole } = listed(), mine = `${S.d.repo}:`;
    if (!board.selHeard) { board.selHeard = true; listen(board); }  // not a data-sel attribute: that marks a row
    // Listen on the page because the bar is outside .board.
    if (!B.heard) { B.heard = true; ['pointerdown', 'click', 'contextmenu', 'keydown'].forEach((t) => document.addEventListener(t, otherPress, true)); }
    // Another project's rows, and each row no list has now: an issue only while GitHub listed the issues.
    const before = B.keys.size;
    Array.from(B.keys).forEach((k) => { if (!k.startsWith(mine) || (!m.has(k) && (whole || !/^#/.test(nameOfKey(k))))) B.keys.delete(k); });
    if (S.armed === NOW && B.keys.size !== before) S.armed = false;
    selectionTools(board);
    decorateRows(board);
    let box = el.querySelector(':scope > .board-selbox');
    if (!box) {
      box = S.ctx.h('div', 'board-selbox');
      board.before(box);
    }
    const af = window.ACT_FEEDBACK, fk = activeSelKey(S.d.repo);
    const keepBar = Boolean(fk && (af.isRunning(fk) || af.stateOf(fk)?.phase === 'bad'));
    const showBar = B.keys.size || keepBar;
    later.rows(box, showBar ? [bar(m)] : []);
    af?.sync(el);
  }
  window.DASH_APP.part('board-select', function (shared) {
    ({ S, num, issues, kinds, waitsOf, waitsOnly, button, say, draw, send, DEPENDS_MAX } = shared);
    later = shared;
    return { selKey, selBox, selAll, selDrawn, partPick, partTools };
  });
})();
