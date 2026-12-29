// SPDX-License-Identifier: Apache-2.0
// A card's finished review line, in the Card Inspector (parts/belt-inspect.js: the review's parts()) and Landed
// (panels/landed.js, row()), as a fold (fold()): its summary is the line as the panel draws it, and opened it lists that review's findings, each a block in the layout of
// a Done-when item (dwItems(), parts/board-cards.js). The findings are not in the snapshot: they are read from the page
// server (GET reviews: `conveyor.sh history reviews <card>` on the build machine) when the owner opens a line, and kept
// by card and its count of reviews, so a card with a new review is read again. The Card Inspector's judge chips list
// the same findings by the judge's sort (sorted()). An open line stays open by card and
// round across draws. A fold keeps what it is of on its own node (data-*) and is painted again where it is when its
// read ends: a row drawn in place (ctx.patch) keeps its nodes, not the draw that made them.
(() => {
  'use strict';
  const READS = new Map(), OPEN = new Set();
  const keyOf = (d) => JSON.stringify([d.repo, d.card, d.count]), openOf = (d) => JSON.stringify([d.repo, d.card, d.round]);
  const int = (n) => Number.isInteger(n) && n > 0;
  // line: the parts of the review's line; count: the card's finished reviews; running: the card can still get a review.
  function fold(ctx, c, r, count, running, line) {
    const h = ctx.h, mine = c && typeof c.repo === 'string' && c.repo && typeof c.card === 'string' && c.card && r && int(r.round);
    const sum = h(mine ? 'summary' : 'span', 'review-sum');
    sum.append(...line);
    if (!mine) return sum;  // a line no read can find: the line alone
    const det = h('details', 'review-fold');
    sum.dataset.act = 'review-fold';
    det.append(sum);
    det.ctx = ctx;
    Object.assign(det.dataset, { repo: c.repo, card: c.card, round: String(r.round), url: ctx.text.repoOf(c) || '' });
    det.open = OPEN.has(openOf(det.dataset));
    det.addEventListener('toggle', () => {
      const k = openOf(det.dataset);
      if (det.open === OPEN.has(k)) return;  // the draw's own open, not the owner's
      if (det.open) { OPEN.add(k); read(det); } else OPEN.delete(k);
    });
    sync(det, count, running, c);
    return det;
  }
  // A kept fold (det) of card c that now has count reviews: it is painted again when the count or the card's filings
  // changed, and one open with no read for that count reads after this draw.
  function sync(det, count, running, c) {
    if (!det || !det.dataset || !det.dataset.card || !c) return;
    const was = det.dataset.count, wasFiled = det.filedKey;
    det.filed = det.ctx.filedOf(c.track, c.earlier);  // the follow-ups filed for card c, as trackDetail reads them
    det.filedKey = JSON.stringify([...det.filed]);
    Object.assign(det.dataset, { count: String(count), running: running ? '1' : '' });
    if (was !== det.dataset.count || wasFiled !== det.filedKey || !det.painted) paint(det);
    if (det.open && !READS.has(keyOf(det.dataset))) Promise.resolve().then(() => read(det));
  }
  // A read that failed is read again at the next open; one read or being read is not. When it ends it paints again
  // each fold it was painted "Reading" in (paint() adds them to o.shown), the ones out of the page too: a fold whose
  // panel the owner took off the page with another tab comes back with no draw when the card did not change.
  // then: called when this read, or the one under way, ends (the Card Inspector's judge list, sorted()).
  function read(det, then) {
    const d = det.dataset, k = keyOf(d), was = READS.get(k);
    if (was && was.busy && then) was.then.push(then);
    if (was && (was.busy || was.data)) return;
    const o = { busy: true, data: null, error: null, shown: new Set(), then: then ? [then] : [] };
    READS.set(k, o);
    new Set([det, ...document.querySelectorAll('details.review-fold')]).forEach((f) => { if (f.ctx && keyOf(f.dataset) === k) paint(f); });
    window.fetch(`reviews?repo=${encodeURIComponent(d.repo)}&card=${encodeURIComponent(d.card)}`)
      .then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
      .then((x) => { if (x && typeof x === 'object' && Array.isArray(x.reviews)) o.data = x; else o.error = 'the answer did not read'; },
        (e) => { o.error = e && e.message ? e.message : 'no answer'; })
      .then(() => {
        // The callbacks are let go here, as the folds are: a kept read must not hold a block the page took away.
        const shown = o.shown, then = o.then;
        o.busy = false;
        o.shown = null;
        o.then = [];
        if (READS.get(k) !== o) return;
        shown.forEach((f) => { if (keyOf(f.dataset) === k) paint(f); });
        then.forEach((f) => f());
      });
  }
  // The fold's body as its read stands, and the summary's "N of M fixes hold" once the next review answered any, both
  // drawn in place (ctx.patch): a kept row's parts stay the nodes they are. A new count of reviews reads the findings
  // again, and the body is drawn anew: each Reviewed lines fold the reader had open (det.linesOpen, by its place among
  // the findings' folds) opens again on the findings drawn next.
  function paint(det) {
    const ctx = det.ctx, h = ctx.h, got = READS.get(keyOf(det.dataset)), sum = det.firstElementChild;
    det.painted = true;
    if (got && got.busy) got.shown.add(det);
    const was = det.querySelector(':scope > .review-findings');
    if (was) det.linesOpen = linesOpen(was);
    const shown = got && got.data ? findings(det, got.data) : null, chip = sum.querySelector('.review-holds');
    if (shown) restoreLines(shown.el, det.linesOpen);
    if (chip) chip.remove();
    // On a card row (row()) it is one of the row's parts, before the judge chips.
    const host = sum.querySelector(':scope > .review-parts') || sum;
    if (shown && shown.of) { const c = ctx.chip(`${shown.hold} of ${shown.of} fixes hold`, 'ok'); c.classList.add('review-holds'); host.insertBefore(c, host.querySelector(':scope > .review-judge')); }
    const body = shown ? shown.el : got && got.error ? h('p', 'board-from', `The findings did not come: ${got.error}`)
      : got && got.busy ? h('p', 'board-from', 'Reading the findings…') : null;
    ctx.patch(det, [sum, body]);
  }
  // The review's findings (its round in data.reviews) as blocks, with how many the next review answered (of) and said
  // hold (hold). A finding's id is the one this review's own answers give it when it restated an earlier finding (the
  // answer is its line, as answers() in lib/donewhen.sh records it), else the one a later review's answers give the
  // finding first recorded in this review (their first round and line). The next review's answer on that id is its fix's.
  function findings(det, data, filter) {
    const ctx = det.ctx, h = ctx.h, T = ctx.text, d = det.dataset, round = Number(d.round), url = d.url || null;
    const all = data.reviews.filter((x) => x && typeof x === 'object' && int(x.round)), rv = all.find((x) => x.round === round);
    const list = keptOf(rv).filter((f) => !filter || filter === 'all' || f.sort === filter || T.findingOf(lineOf(f)).m?.[1] === filter);
    if (!list.length) return { el: h('p', 'board-from', 'No finding of this review is on record.'), hold: 0, of: 0 };
    // Why no fix round came (the Fix row's Not fixed): "the fix loop ended at the review limit", else loopEnd's why
    // with its counts ("the review passed (2 reviews)"); '' on a review after which a fix round came.
    const ended = ctx.loopEnd(rv), end = !ended ? '' : rv.loopEnd.stop === 'max-reviews' ? 'the fix loop ended at the review limit' : ended.replace(/^Fix loop ended: /, '');
    const next = all.find((x) => x.round === round + 1) || null, known = new Set(list.flatMap((f) => T.pathsIn(f.text)));
    const said = (x) => (x && Array.isArray(x.answers) ? x.answers : []).filter((a) => a && typeof a.id === 'string' && typeof a.answer === 'string' && a.first && typeof a.first.line === 'string');
    const cut = (t) => t.slice(0, 500).trim(), own = said(rv), later = all.filter((x) => x.round > round).flatMap(said), now = said(next);
    const idOf = (t) => (own.find((a) => a.answer !== 'holds' && a.answer.trim() === cut(t))
      || later.find((a) => a.first.round === round && a.first.line.trim() === cut(t)) || {}).id || null;
    const lines = typeof rv.time === 'string' && rv.time ? T.reviewedLines(d.repo, d.card, rv.time) : null;
    const ul = h('ul', 'board-donewhen-items review-findings');
    let hold = 0, of = 0;
    list.forEach((f) => {
      const id = idOf(f.text), a = id ? now.find((x) => x.id === id) || null : null;
      if (a) { of += 1; if (a.answer === 'holds') hold += 1; }
      ul.append(block(det, f, { a, id, next, end, lines, url, known }));
    });
    return { el: ul, hold, of };
  }
  // The findings a review (rv, one of GET reviews' reviews, or none) kept, each with its text.
  const keptOf = (rv) => (rv && Array.isArray(rv.findings) ? rv.findings.filter((f) => f && typeof f.text === 'string' && f.text.trim()) : []);
  // An accepted finding's kind as the judge gave it ({effect, reason}), or null.
  const kindOf = (T, f) => (f.sort === 'accepted' && typeof f.effect === 'string' && Object.hasOwn(T.KINDS, f.effect) ? { effect: f.effect, reason: f.reason } : null);
  // The Card Inspector's list of the findings of review r of card c (count: the card's finished reviews) that the judge
  // sorted as sort (accepted, declined, outside or selfheals), under its heading head: each finding as the Declined
  // panel draws it (findingEl), then the judge's reason (whyOf); an outside one with its follow-up (judgeSorted), a
  // self-heals one with a link to the Self-heals list. The findings are the ones the fold reads (GET reviews, READS).
  // again: a read that failed is read again (a press); then: called when a read this list waits for ends.
  function sorted(ctx, c, r, count, { sort, head }, again, then, structured = false) {
    const h = ctx.h, T = ctx.text, box = h('div', `insp-judge-list judge-${sort}`);
    box.dataset.sort = sort;
    box.append(h('h4', 'insp-judge-head', head));
    const say = (s) => { box.append(h('p', 'board-from', s)); return box; };
    const mine = c && typeof c.repo === 'string' && c.repo && typeof c.card === 'string' && c.card && r && int(r.round);
    if (!mine) return say('The findings of this review are not kept.');
    const d = { repo: c.repo, card: c.card, count: String(count) }, was = READS.get(keyOf(d));
    if (!was || was.busy || (again && was.error)) read({ dataset: d }, then);
    const got = READS.get(keyOf(d));
    if (got.busy) { box.dataset.busy = 'true'; return say('Reading the findings…'); }
    if (got.error) { box.dataset.error = 'true'; return say(`The findings did not come: ${got.error}`); }
    if (structured) {
      const dataset = { ...d, round: r.round, running: !c.landed, url: T.repoOf(c) };
      box.append(findings({ ctx, dataset, filed: ctx.filedOf(c.track, c.earlier) }, got.data, sort).el);
      return box;
    }
    const rv = got.data.reviews.find((x) => x && typeof x === 'object' && x.round === r.round), list = keptOf(rv);
    const these = list.filter((f) => f.sort === sort);
    if (!these.length) return say('The findings of this review are not kept.');
    const findingEl = window.DASH_APP.use('declined-finding', {}), url = T.repoOf(c) || null, filed = ctx.filedOf(c.track, c.earlier);
    const known = new Set(list.flatMap((f) => T.pathsIn(f.text))), ul = h('ul', 'insp-judge-items');
    these.forEach((f) => {
      const p = T.findingOf(lineOf(f)), li = h('li', 'insp-judge-item');
      li.append(findingEl({ finding: f.text.trim(), repoUrl: url, review: rv.time, repo: c.repo, card: c.card }, known));
      const why = whyOf(ctx, f, { p, kind: kindOf(T, f), url, known });
      if (why) li.append(why);
      if (sort === 'outside') { const s = T.judgeSorted(p.mark, null, filed, url); if (s) li.append(s); }
      if (sort === 'selfheals') {
        const a = h('a', 'insp-judge-go', 'Open in Self-heals');
        a.href = ctx.panelHref('selfheals');
        a.dataset.act = 'open-selfheals';
        li.append(a);
      }
      ul.append(li);
    });
    box.append(ul);
    return box;
  }
  // The engine's line of a finding the judge sorted (review.sh judged(): DECLINED, OUTSIDE or SELFHEALS), so the
  // Board's one reader of it (findingOf) gives its mark, its chips and its words; an accepted one is its text.
  function lineOf(f) {
    const t = f.text.trim(), why = typeof f.reason === 'string' ? f.reason : '';
    if (f.sort === 'declined') return `DECLINED: ${t} (judge: ${why})`;
    if (f.sort === 'outside') return `OUTSIDE: ${t} (judge: ${why})`;
    if (f.sort === 'selfheals') return `SELFHEALS: ${t} (judge: ${typeof f.effect === 'string' && f.effect ? `${f.effect}: ` : ''}${why})`;
    return t;
  }
  // One finding: its head (an E<n> chip once a later review named it, its chips, its claim and its place), then the
  // Reviewer row (its proof and code), the Judge row (how the judge sorted it and why) and the Fix row (what came of it).
  // The rule is dw-ok for a fix that holds, dw-none for one the judge kept off the card's fixes, else dw-warn.
  function block(det, f, { a, id, next, end, lines, url, known }) {
    const ctx = det.ctx, h = ctx.h, T = ctx.text, round = Number(det.dataset.round);
    const p = T.findingOf(lineOf(f)), m = p.m, sentence = m ? p.sentence : f.text.trim();
    const kind = kindOf(T, f);
    const text = (s) => T.fill(h('div', 'dw-text'), s, url, known, 'dw');
    const row = (label, body) => { const r = T.dwRow(label, body); r.dataset.row = label; return r; };
    const off = f.sort === 'declined' || f.sort === 'outside' || f.sort === 'selfheals';
    const li = h('li', `why-block dw-item ${off ? 'dw-none' : a && a.answer === 'holds' ? 'dw-ok' : 'dw-warn'}`);
    li.append(headOf(ctx, { id, p, kind, sentence, url, known }));
    // The Reviewer row: findingParts' Proof and Code, and its "Reviewed lines" toggle when the place has a line; the whole text with none.
    const parts = T.findingParts({ sentence, times: '', at: p.at && p.at[1], lines, proof: m ? p.proof : '', mark: {}, kind: null, ups: new Map() }, url, known);
    const toggle = parts.querySelector('.finding-lines'), said = h('div', 'dw-text');
    parts.querySelectorAll(':scope > [data-part="Finding"], :scope > [data-part="Where"]').forEach((n) => n.remove());
    said.append(...(parts.childElementCount ? [parts] : [text(sentence)]), ...(toggle ? [toggle] : []));
    li.append(row('Reviewer', said));
    li.append(row('Judge', typeof f.sort === 'string' ? judgeOf(ctx, f, { p, kind, url, known }) : text('No call: the judge did not sort the findings of this review.')));
    // The Fix row names what came of the fix (data-outcome: one of BELT_RULES.FIXES, parts/belt-rules.js).
    const outcome = window.BELT_RULES.fixOutcome({ sort: f.sort, answer: a ? a.answer : null, next: Boolean(next), end, running: Boolean(det.dataset.running) });
    const fix = row('Fix', fixed(det, f, { outcome, round, text, p, url, end }));
    fix.dataset.outcome = outcome;
    li.append(fix);
    return li;
  }
  // A finding's head: an E<n> chip once a later review named it (and its text does not), findingChips' chips, its claim
  // (its first sentence, bold) and its place as a link to that line.
  function headOf(ctx, { id, p, kind, sentence, url, known }) {
    const h = ctx.h, T = ctx.text, m = p.m, head = h('div', 'dw-head');
    if (id && !(m && m[2].includes(`[${id}]`))) head.append(ctx.chip(id, 'quiet'));
    if (m) head.append(...T.findingChips(m[1], m[2], p.mark, kind));
    const claim = T.firstSentence(sentence, '', url, known);
    claim.classList.add('finding-claim');
    head.append(claim);
    if (p.at) { const at = h('span', 'finding-at'); at.append(T.codeEl(url, p.at[1], known, 'finding-at-link').el); head.append(at); }
    return head;
  }
  // The Judge row's text: "Accepted as <kind>", or how findingChips names the judge's sort ("Declined" and the rest),
  // then the judge's reason in its block (judgeWhy).
  function judgeOf(ctx, f, { p, kind, url, known }) {
    const T = ctx.text, m = p.m, judge = ctx.h('div', 'dw-text'), chips = m ? T.findingChips(m[1], m[2], p.mark, kind) : [];
    judge.append(f.sort === 'accepted' ? ctx.chip(kind ? `Accepted as ${kind.effect}` : 'Accepted', 'quiet') : chips[chips.length - 1] || ctx.chip(f.sort, 'quiet'));
    const why = whyOf(ctx, f, { p, kind, url, known });
    if (why) judge.append(why);
    return judge;
  }
  // The judge's reason for a finding in its block (judgeWhy, kindWhy), or null when the judge gave none.
  function whyOf(ctx, f, { p, kind, url, known }) {
    const T = ctx.text, reason = typeof f.reason === 'string' && f.reason.trim() ? f.reason : '';
    return p.mark.judged ? (p.mark.judged[2].trim() ? T.judgeWhy(p.mark.why, p.mark.judged[2], url, known) : null)
      : kind ? T.kindWhy(kind, url, known) : reason ? T.judgeWhy('Why the judge accepted it', reason, url, known) : null;
  }
  // What came of a finding: none for one the judge declined, the list or follow-up it went to, or whether its fix held
  // (the next review's answer), came back, waits for a review or got no fix round (why the loop ended on this review).
  function fixed(det, f, { outcome, round, text, p, url, end }) {
    const ctx = det.ctx, T = ctx.text;
    const pill = (label, tone, s) => { const el = text(s); el.prepend(ctx.chip(label, tone)); return el; };
    if (outcome === 'declined') return text('None: the judge declined it.');
    if (outcome === 'outside' || outcome === 'selfheals') return T.judgeSorted(p.mark, null, det.filed || new Map(), url) || text('');
    if (outcome === 'holds') return pill('✓ Fix holds', 'ok', `Fix round ${round} fixed it. Review ${round + 1} says the fix holds.`);
    if (outcome === 'came-back') return pill('⚠ Came back', 'warn', `Review ${round + 1} found it again.`);
    if (outcome === 'unsaid') return text(`Review ${round + 1} did not say whether the fix holds.`);
    if (outcome === 'waiting') return text('Waiting for the next review.');
    return pill('⚠ Not fixed', 'warn', end ? `No fix round came after this review: ${end}.` : 'No fix round came after this review.');
  }
  // A review's parts, wherever the Board draws a review (the Card Inspector, the card rows of Landed). head: its state
  // chip (ctx.reviewChip), a mark a severity count ("1 P1", in the level's colour) and one red chip for the findings
  // that came back after their fix rounds (ctx.survived, all of them). judge: the judge's chips (BELT_RULES.breakdown;
  // JUDGE gives each its tone and list), none for a review the judge did not read. A chip with a count above 0 is a
  // button that calls press(label, event); one with 0 is dim and no button when zero is true (the Inspector), else it is
  // left out.
  function parts(ctx, r, { zero, press }) {
    const h = ctx.h, R = window.BELT_RULES, head = [ctx.reviewChip(r)], f = ctx.findings(r), s = ctx.survived(r);
    if (f) f.split(', ').forEach((n) => { const m = h('span', 'declined-level insp-sev', n); m.dataset.level = n.split(' ').pop(); head.push(m); });
    if (s) { const chip = ctx.chip(s, 'bad'); chip.classList.add('survived'); head.push(chip); }
    const judge = (R.breakdown(r && r.judge) || []).filter(([, n]) => n || zero).map(([label, n]) => {
      const J = R.JUDGE[label], chip = ctx.chip(`${label} ${n}`, n ? J.tone : 'quiet');
      if (!n) { chip.classList.add('insp-judge-none'); chip.setAttribute('aria-disabled', 'true'); return chip; }
      const btn = h('button', `${chip.className} insp-judge-chip`);
      if (J.kind) btn.classList.add('lane-chip', `lk-${J.kind}`);
      btn.type = 'button';
      btn.dataset.act = 'judge-list';
      btn.dataset.sort = J.sort;
      btn.setAttribute('aria-expanded', 'false');
      btn.append(...chip.childNodes);
      btn.addEventListener('click', (e) => press(label, e));
      return btn;
    });
    return { head, judge };
  }
  // A finished review on a card's row (Landed): one row, its fold, whose line is the review's parts (parts(): a
  // judge chip with 0 left out) with the judge chips at its end, then the list of the chip open (sorted()), then why the
  // fix loop ended on it (ctx.loopEnd, a line of its own). A press on a chip opens its list under the row and closes it
  // on a second press; a press on another chip of the review opens that one in its place. Which chip is open is kept by
  // card and round (JUDGE_OPEN), so a row drawn again keeps it. count: the card's finished reviews; running: the card can
  // still get a review.
  const JUDGE_OPEN = new Map();
  function row(ctx, c, r, count, running) {
    const h = ctx.h, li = h('li', 'review'), e = ctx.loopEnd(r);
    Object.assign(li, { ctx, c, r, count });
    const key = c && r ? openOf({ repo: c.repo, card: c.card, round: r.round }) : '';
    const { head, judge } = parts(ctx, r, { zero: false, press: (label, ev) => {
      // A chip sits on the fold's line: its press opens its list, never the fold. It toggles from what this row shows
      // (the chip's aria-expanded), not from JUDGE_OPEN, so any other row sharing the same review key cannot invert
      // this row's click after changing the map.
      ev.preventDefault();
      if (ev.currentTarget.getAttribute('aria-expanded') === 'true') JUDGE_OPEN.delete(key); else JUDGE_OPEN.set(key, label);
      showRow(li, true);
    } });
    const line = h('span', 'review-parts');
    line.append(...head);
    if (judge.length) { const j = h('span', 'review-judge'); j.append(...judge); line.append(j); }
    li.append(fold(ctx, c, r, count, running, [line]));
    // The place of the open chip's list, on a review with judge chips only.
    if (judge.length) li.append(h('div', 'review-judge-at'));
    if (e) li.append(h('p', 'loop-end review-loop-end', e));
    li.facts = factsOf(li);
    showRow(li, true);
    return li;
  }
  const factsOf = (li) => JSON.stringify([li.count, [...li.ctx.filedOf(li.c.track, li.c.earlier)]]);
  // A kept row (row()) of card c that now has count reviews: its fold learns it (sync), and its open list is drawn
  // again when that count or the card's follow-ups changed.
  function rowSync(li, count, running, c) {
    sync(li.firstChild, count, running, c);
    Object.assign(li, { c, count });
    const was = li.facts;
    li.facts = factsOf(li);
    if (was !== li.facts) showRow(li, false);
  }
  // A row's chips and list as JUDGE_OPEN holds them. again: a read of the findings that failed is asked again (a press,
  // a new row), not when the read it waits for ends.
  function showRow(li, again) {
    const at = li.querySelector(':scope > .review-judge-at'), r = li.r;
    if (!at) return;
    const key = li.c && r ? openOf({ repo: li.c.repo, card: li.c.card, round: r.round }) : '';
    const open = JUDGE_OPEN.get(key) || null, J = open ? window.BELT_RULES.JUDGE[open] : null;
    li.querySelectorAll('.review-judge > button[data-sort]').forEach((b) => b.setAttribute('aria-expanded', String(Boolean(J) && b.dataset.sort === J.sort)));
    if (!J) { if (at.firstChild) at.replaceChildren(); return; }  // a closed list is not drawn again: the row stays as it is
    put(at, sorted(li.ctx, li.c, r, li.count, J, again, () => showRow(li, false)));
  }
  function linesOpen(box) {
    return Array.from(box.querySelectorAll('details.finding-lines'), (d) => d.open);
  }
  function restoreLines(box, open) {
    if (open) box.querySelectorAll('details.finding-lines').forEach((d, i) => { if (open[i]) d.open = true; });
  }
  // The focused control of panel, found again after a draw by its kind and place among its kind.
  function place(panel) {
    const at = document.activeElement, sel = 'a[href], button, summary, select, input';
    if (!at || !panel.contains(at)) return () => {};
    const sig = (x) => `${x.tagName}|${x.dataset.act || ''}|${x.className}`, i = Array.from(panel.querySelectorAll(sel)).filter((x) => sig(x) === sig(at)).indexOf(at);
    return () => { const back = Array.from(panel.querySelectorAll(sel)).filter((x) => sig(x) === sig(at))[i]; DASH_FOCUS.focusQuiet(back); };
  }
  // An open judge list (sorted()) drawn into at (a card row's or the Inspector's). A list of the same kind that is drawn
  // stays while the new one reads (a new review asks for the findings again), but not a read's error (data-error): the
  // new read shows Reading. The focus in it is found again after the draw (place): a refresh never takes the keyboard
  // off a link in an open list.
  function put(at, box) {
    const was = at.firstChild;
    if (box.dataset.busy && was && !was.dataset.busy && !was.dataset.error && was.dataset.sort === box.dataset.sort) return;
    const keep = place(at);
    at.replaceChildren(box);
    keep();
  }
  window.DASH_APP.part('belt-reviews', () => ({ fold, sync, parts, row, rowSync, sorted, put, place, linesOpen, restoreLines }));
})();
