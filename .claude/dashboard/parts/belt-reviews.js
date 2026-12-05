// SPDX-License-Identifier: Apache-2.0
// A card's finished review line, On the belt (panels/belt.js) and Landed (panels/landed.js), as a fold (fold()): its
// summary is the line as the panel draws it, and opened it lists that review's findings, each a block in the layout of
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
  // drawn in place (ctx.patch): a kept row's parts stay the nodes they are.
  function paint(det) {
    const ctx = det.ctx, h = ctx.h, got = READS.get(keyOf(det.dataset)), sum = det.firstElementChild;
    det.painted = true;
    if (got && got.busy) got.shown.add(det);
    const shown = got && got.data ? findings(det, got.data) : null, chip = sum.querySelector(':scope > .review-holds');
    if (chip) chip.remove();
    if (shown && shown.of) { const c = ctx.chip(`${shown.hold} of ${shown.of} fixes hold`, 'ok'); c.classList.add('review-holds'); sum.append(c); }
    const body = shown ? shown.el : got && got.error ? h('p', 'board-from', `The findings did not come: ${got.error}`)
      : got && got.busy ? h('p', 'board-from', 'Reading the findings…') : null;
    ctx.patch(det, [sum, body]);
  }
  // The review's findings (its round in data.reviews) as blocks, with how many the next review answered (of) and said
  // hold (hold). A finding's id is the one this review's own answers give it when it restated an earlier finding (the
  // answer is its line, as answers() in lib/donewhen.sh records it), else the one a later review's answers give the
  // finding first recorded in this review (their first round and line). The next review's answer on that id is its fix's.
  function findings(det, data) {
    const ctx = det.ctx, h = ctx.h, T = ctx.text, d = det.dataset, round = Number(d.round), url = d.url || null;
    const all = data.reviews.filter((x) => x && typeof x === 'object' && int(x.round)), rv = all.find((x) => x.round === round);
    const list = keptOf(rv);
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
  function sorted(ctx, c, r, count, { sort, head }, again, then) {
    const h = ctx.h, T = ctx.text, box = h('div', `insp-judge-list judge-${sort}`);
    box.dataset.sort = sort;
    box.append(h('h4', 'insp-judge-head', head));
    const say = (s) => { box.append(h('p', 'board-from', s)); return box; };
    const mine = c && typeof c.repo === 'string' && c.repo && typeof c.card === 'string' && c.card && r && int(r.round);
    if (!mine) return say('The findings of this review are not kept.');
    const d = { repo: c.repo, card: c.card, count: String(count) }, was = READS.get(keyOf(d));
    if (!was || was.busy || (again && was.error)) read({ dataset: d }, then);
    const got = READS.get(keyOf(d));
    if (got.busy) return say('Reading the findings…');
    if (got.error) return say(`The findings did not come: ${got.error}`);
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
    // The Reviewer row: findingParts' Proof and Code, and its "Reviewed lines" toggle; the whole text with none.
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
  // A finished review's line, as On the belt draws it: its round and verdict, its findings by
  // level, the findings that came back after their fix rounds (ctx.survived), why the fix loop ended on it
  // (ctx.loopEnd) and what the judge made of it (ctx.judged).
  function line(ctx, c, r) {
    const h = ctx.h, out = [ctx.reviewChip(r)], f = ctx.findings(r), s = ctx.survived(r), e = ctx.loopEnd(r), j = ctx.judged(r, c.card);
    if (f) out.push(h('span', null, f));
    if (s) out.push(h('span', 'survived', s));
    if (e) out.push(h('span', 'loop-end', e));
    if (j) out.push(j);
    return out;
  }
  window.DASH_APP.part('belt-reviews', () => ({ fold, sync, line, sorted }));
})();
