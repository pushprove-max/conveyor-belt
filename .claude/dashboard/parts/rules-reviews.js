// SPDX-License-Identifier: Apache-2.0
// The Rules tab's Reviews and Card seats rows (Most and Least reviews per card, Minor findings end the reviews,
// Why the last 50 cards stopped reviewing, Fix session, and Build prompt). Split from parts/rules-suite.js;
// loaded by panels/rules.js via DASH_APP.use('rules-reviews', shared).
(() => {
  'use strict';
  let S, ROWCOPY, send, button, row, draw, choice, seg;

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
  window.DASH_APP.part('rules-reviews', function (shared) {
    ({ S, ROWCOPY, send, button, row, draw, choice, seg } = shared);
    return { rulesReviews, reviewsNow, reviewStopChips };
  });
})();
