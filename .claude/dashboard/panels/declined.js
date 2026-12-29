// SPDX-License-Identifier: Apache-2.0
// Declined: the review findings that were not built, newest first, each with who declined it (code, the judge or
// the owner) and why. Its part: {lines, rest}; lines are the ones the panel shows (not dismissed, not built, at most 7
// days old), rest every other (the newest the snapshot keeps, and the older ones from the history); a line is {repo, repoUrl, id, time, card, issue, name (a main-red fix card's, which has issue 0, or null), url, finding, by, why, built, dismissed}, as
// the project's declined list holds it (conveyor.sh declined()), with round, review (that review's time: its
// "Reviewed lines" fold) and findings (the review the judge
// declined it in and that review's findings as the judge numbered them), which turn each F<n> of the judge's reason
// into the finding it means (why, below). "File as issue" (confirmed by a second click within 5 s: it costs a build) files the
// finding as an ordinary issue, through POST /control build with the line's repository and id; the line is greyed in
// place at once, and built is that issue once it is filed, the line then saying so in place of the button. "Dismiss"
// (one line, on a second click that says it is for good), "Dismiss all shown (n)" and "Dismiss all (n)" (in the panel's
// toolbar, confirmed by a second click: the n open lines drawn; every line the panel counts, drawn or not) mark lines dismissed, through POST /control dismiss, one a
// project (400 lines at most a request): they leave the panel and its count at once, and stay in the list. The
// reviewer is told the reasons of the lines not built, dismissed or not,
// so it does not raise them again. An open line shows the days left. In the last 2 days it
// shows the countdown: "Expires in 1 d 4 h", brought in and counted down by the clock. "Show every line (n)" (?declined=all) shows the rest too, each marked: dismissed (by
// whom, when), filed, or more than 7 days old; "Open ≤7d (n)" goes back to the panel's lines. A review's declined count (ctx.judged, on a card's review steps) opens
// the panel on that card's lines alone, every one of them (?declined=<card>), with a note that says so, a button to
// every line and one back to the list ("Show all cards"). A dismissed, built or old line is greyed and tagged Dismissed, Built or Expired.
// The part also holds each project's self-heals, docs and dropped lists (heals); the panel does not draw them: the
// Self-heals tab does (parts/heals-page.js, registered at the end of this file).
(() => {
  const WHO = { code: 'the code', judge: 'the judge', owner: 'the owner' };
  const DISMISS_MAX = 400; // the most ids POST /control dismiss takes in one request (dashboard_server.py control_ok)
  const DAY = 86400000, KEEP = 7 * DAY, WARN = 2 * DAY; // a line leaves the panel KEEP after its time; WARN before, it says so
  // What the owner did with a line since the page loaded, through every redraw: said (the host's answer), busy (sent,
  // no answer yet) and gone (dismissed here: {time, by}, until a snapshot has the line in its rest).
  // filed: the lines the host filed here, greyed until a list shows them built.
  const said = new Map(), busy = new Set(), gone = new Map(), filed = new Set();
  let allSaid = ''; // the host's answer to a bulk dismissal, when it refused
  // By button: the keys of the lines the first click named. A second click sends
  // them only while they are still its targets, so a click never dismisses lines its count did not name.
  const allArmed = {};
  const key = (x) => `${x.repo}:${x.id}`;
  // More than 7 days old at now, the page's clock: a line of the snapshot's lines turns so before the next snapshot moves
  // it to the rest. A line with no readable time is not. Date.now is the clock ctx.now reads (app.js); count() has no ctx.
  const expired = (x, now) => Date.parse(x.time) + KEEP <= now;
  const soon = (left) => left > 0 && left <= WARN;
  const expiryText = (left, ctx) => soon(left) ? `Expires in ${ctx.dur(left / 1000)}` : left > WARN ? `${ctx.dur(left / 1000)} left` : '';
  // When the first of lines still in the panel at now leaves it (KEEP after its time), or null when none will: the clock
  // (tick) draws the panel again then, so its counts (its heading, Open ≤7d, Dismiss all) drop a line not drawn too.
  const nextLeave = (lines, now) => lines.reduce((m, x) => { const t = Date.parse(x.time) + KEEP; return t > now && (m === null || t < m) ? t : m; }, null);
  // A reason alone cannot hide a line that carries a priority or a source location.
  const noFinding = /\b(?:not (?:an? )?|no |does not (?:report|describe|raise|identify|contain|state) (?:an? )?)(?:(?:real|actual|actionable|concrete|review) )?(?:finding|defect|bug)s?\b/i;
  const intro = /^(?:(?:claim wrong|cannot happen|fixed|rare case|not this change|other):\s*)?(?:(?:this|it|the)(?: line)? is )?(?:just |only )?(?:an? )?(?:preamble|introductory prose|heading)\b/i;
  const preamble = (x) => {
    if (x.priority || x.file || x.line || !(noFinding.test(x.why) || intro.test(x.why))) return false;
    const text = x.finding || '';
    return !/\bP\d\b|:\d+|\bline\s+\d+\b/i.test(text) && !place.test(text);
  };
  const shown = (d, now) => d.lines.filter((x) => !gone.has(key(x)) && !expired(x, now) && !preamble(x));
  window.DASH_APP.part('declined-rules', () => ({ expired, nextLeave, indexOf, near, refSig, leadPlace, shown }));
  // Every line, newest first (kept together by project when the lists are sorted so); one of the rest, or one expired
  // since the snapshot, that is neither dismissed nor built is old (more than 7 days); one dismissed here carries that
  // dismissal.
  const every = (d, ctx) => {
    const all = d.lines.map((x) => ({ x, old: expired(x, ctx.now()) })).concat((d.rest || []).map((x) => ({ x, old: true })))
      .map(({ x, old }) => {
        const dismissed = x.dismissed || gone.get(key(x)) || null;
        return { ...x, dismissed, old: old && !dismissed && typeof x.built !== 'number' };
      })
      .sort((a, b) => (a.time < b.time ? 1 : a.time > b.time ? -1 : 0));
    return ctx.sorted() ? all.sort((a, b) => (a.repo < b.repo ? -1 : a.repo > b.repo ? 1 : 0)) : all;
  };
  // A line still open at now: not dismissed, not built, and not more than 7 days old (every() marks those old; a click
  // gives the clock at the click, for a row drawn before its line turned 7 days old).
  const open = (x, now) => !x.dismissed && typeof x.built !== 'number' && !x.old && !expired(x, now);
  // Each pattern is made once, not once a row or a reference.
  const FIRST_RE = /^.*?[.!?](?=\s|$)/;
  const FREF_RE = /\bF([0-9]+)\b/g; // matchAll works on a copy, so its lastIndex is never shared
  // Leading severity, optional tags ([E1], [cleanup]: HEAD_RE, parts/app-format.js), then a single `file:line` (not a range).
  const LEAD_PLACE_RE = /^\[P[0-9]\](?:\s*\[(?:[A-Za-z]+[0-9]+|cleanup|visible-unapproved)\])*\s+((?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_.-]+:[0-9]+)\b(?![-–])/;
  const EMPTY = [], NONE = {}, noop = () => {};
  // A finding's first sentence: its level, file and line lead it.
  const first = (s) => { const m = FIRST_RE.exec(s); return m ? m[0] : s; };
  const leadPlace = (s) => { const m = typeof s === 'string' ? LEAD_PLACE_RE.exec(s) : null; return m ? m[1] : null; };
  const labelOf = (o) => (typeof o.name === 'string' && o.name ? o.name : `#${o.issue}`);
  const isJudged = (x) => x.by === 'judge' && Number.isInteger(x.round) && Array.isArray(x.findings);
  const whyText = (x) => (typeof x.why === 'string' && x.why ? x.why : 'no reason given');
  // The text formatting every panel shares (app.js, findingText): the sentences, the code spans and the links to a
  // file's line, in the line's repository (repoUrl: a main-red fix card has no issue url).
  const T = window.DASH_APP.text;
  const place = new RegExp(String.raw`(?:^|[\s\x60(])(?:${T.PLACE})(?=$|[\s\x60),.:])`);
  const summary = (x) => {
    const text = x.finding || 'no finding';
    const { m, at, sentence } = T.findingOf(text);
    return { level: m?.[1], location: at?.[1], title: T.firstRaw(sentence || text) };
  };
  const { sentences, barePaths } = T;
  const codeEl = (x, s, known, cls) => T.codeEl(x.repoUrl, s, known, `${cls}-at`);
  // A finding, as "[P<n>] <file>:<line> <claim>. <more> Proof: <proof>": a head line (the level as a coloured badge,
  // the file and line as code linked to that line), the claim in bold on its own line, then the proof under a "Proof"
  // label, a sentence a line. Text in backticks and bare file paths are code. A finding of another shape is drawn as
  // its sentences. The text drawn is the finding as written, without its backticks.
  // It is the Board's finding card (findingCard, parts/app-format.js), its parts' classes led by "declined". A judge's
  // line names the review it was declined in (review: its time); a place with a line (lined()) then has a "Reviewed lines" fold of the
  // lines that review kept (reviewedLines). A finding with a file alone, or with no review (the owner's, code's), has none.
  const findingEl = (x, known) => {
    const has = (s) => typeof s === 'string' && s;
    const lines = has(x.review) && has(x.repo) && has(x.card) ? T.reviewedLines(x.repo, x.card, x.review) : null;
    const box = T.findingCard(has(x.finding) ? x.finding : 'no finding', x.repoUrl, known, 'declined', lines);
    box.classList.add('title', 'declined-finding');
    return box;
  };
  // The Card Inspector's judge lists (parts/belt-reviews.js sorted()) draw each finding with it too.
  window.DASH_APP.part('declined-finding', () => findingEl);
  // The reason appears below the proof. Each sentence is a line of its
  // own; text in backticks and a bare path with a line are code, and a file and line a link to them on GitHub. In the judge's, each F<n> (the
  // n-th finding of the card's review it was declined in, as the judge numbered them: the snapshot's round and
  // findings) is a button: on hover and on click (a line under the reason, a second click hides it) it says which
  // finding it means, its first sentence and its review round; a `file:line` that a finding of that review starts with
  // ("repeats the declined finding at `<file>:<line>`") says the same of that finding, and one that a declined finding
  // of another review or card of the project starts with (pool: every line of the list) says that finding and its
  // card; when several findings start there, it says each of them. An F<n> whose finding is not found is left as written, with "finding not found" on hover. The text is never
  // changed.
  // Newest-first array: first index whose time is at or before `when`.
  const atOrBefore = (es, when) => {
    let lo = 0, hi = es.length;
    while (lo < hi) { const mid = (lo + hi) >> 1; if (es[mid].t > when) lo = mid + 1; else hi = mid; }
    return lo;
  };
  // One repo's sorted index: entries newest-first (pool order kept between equal times), a Map<place, Entry[]> in that
  // same order, and sorted unique paths with each path's oldest index (i1, key k1) and oldest other-key index (i2).
  const buildRepoIndex = (es) => {
    es.sort((a, b) => b.t - a.t);
    const byPlace = new Map(), pathMap = new Map();
    for (let i = 0; i < es.length; i += 1) {
      const e = es[i];
      if (!e.place) continue;
      let list = byPlace.get(e.place);
      if (!list) { list = []; byPlace.set(e.place, list); }
      list.push(e);
    }
    for (let i = es.length - 1; i >= 0; i -= 1) {
      const e = es[i];
      for (let j = 0; j < e.paths.length; j += 1) {
        const p = e.paths[j], cur = pathMap.get(p);
        if (!cur) pathMap.set(p, { p, i1: i, k1: e.k, i2: -1 });
        else if (cur.i2 === -1 && e.k !== cur.k1) cur.i2 = i;
      }
    }
    const paths = Array.from(pathMap.values()).sort((a, b) => (a.p < b.p ? -1 : a.p > b.p ? 1 : 0));
    return { es, byPlace, paths };
  };
  let ixLines = NONE, ixRest = NONE, ixCache = null;
  // Memoized index of (d.lines, d.rest): each project's lines with a finding and a readable time, newest first,
  // indexed by leading `file:line` and unique paths so redraws of the same part reuse it without rebuilding.
  const indexOf = (lines, rest) => {
    const ls = Array.isArray(lines) ? lines : EMPTY;
    const rs = Array.isArray(rest) ? rest : EMPTY;
    if (ixCache && ixLines === ls && ixRest === rs) return ixCache;
    const by = new Map();
    const add = (y) => {
      if (!y || typeof y.finding !== 'string') return;
      const t = Date.parse(y.time);
      if (Number.isNaN(t)) return;
      const place = leadPlace(y.finding);
      let es = by.get(y.repo);
      if (!es) { es = []; by.set(y.repo, es); }
      es.push({ y, t, k: key(y), paths: T.pathsIn(y.finding), place, first: place ? first(y.finding) : '' });
    };
    for (let i = 0; i < ls.length; i += 1) add(ls[i]);
    for (let i = 0; i < rs.length; i += 1) add(rs[i]);
    const repos = new Map();
    by.forEach((es, repo) => repos.set(repo, buildRepoIndex(es)));
    ixLines = ls; ixRest = rs;
    ixCache = { by: repos };
    return ixCache;
  };
  const mixPath = (h, p) => {
    let h1 = h[0], h2 = h[1];
    for (let j = 0; j < p.length; j += 1) {
      const c = p.charCodeAt(j);
      h1 = Math.imul(h1 ^ c, 0x01000193);
      h2 = Math.imul(h2 ^ c, 0x85ebca6b);
    }
    h[0] = Math.imul(h1 ^ 1, 0x01000193);
    h[1] = Math.imul(h2 ^ 1, 0x85ebca6b);
  };
  // The paths known for line x (own + same-repo earlier/equal-time other findings), their compact digest, and a direct
  // `file:line` lookup into the memoized repo index.
  const near = (x, ix) => {
    // Only a finding declined by the time the reason was written can be the one it names; a line with no readable
    // time is not known to be earlier.
    const when = Date.parse(x.time), repo = ix.by.get(x.repo), k = key(x);
    const known = new Set();
    const addOwn = (s) => { for (const p of T.pathsIn(s)) known.add(p); };
    addOwn(x.finding);
    addOwn(x.why);
    if (Array.isArray(x.findings)) for (const y of x.findings) if (y) addOwn(y.finding);
    const h = [0x811c9dc5, 0x9e3779b9];
    let n = 0;
    if (!Number.isNaN(when) && repo) {
      const lo = atOrBefore(repo.es, when);
      for (let i = 0; i < repo.paths.length; i += 1) {
        const pe = repo.paths[i];
        if ((k !== pe.k1 ? pe.i1 >= lo : pe.i2 >= lo) && !known.has(pe.p)) {
          known.add(pe.p);
          n += 1;
          mixPath(h, pe.p);
        }
      }
    }
    const knownDigest = n ? `${n}:${(h[0] >>> 0).toString(36)}:${(h[1] >>> 0).toString(36)}` : '0';
    const atPlace = (place) => {
      if (Number.isNaN(when) || !repo) return EMPTY;
      const list = repo.byPlace.get(place);
      if (!list) return EMPTY;
      const out = [];
      for (let i = atOrBefore(list, when); i < list.length; i += 1) {
        if (list[i].k !== k) out.push(list[i]);
      }
      return out;
    };
    return { known, knownDigest, atPlace };
  };
  // Every finding that starts at `place`, not only the first found: two findings can start at the same line, and the
  // text alone does not say which one the reason means. Judged findings of x's own review take precedence over kin.
  const matchesAt = (x, judged, ns, place) => {
    const fs = judged ? x.findings.filter((y) => y && Number.isInteger(y.n) && typeof y.finding === 'string' && y.finding !== x.finding && leadPlace(y.finding) === place) : EMPTY;
    const os = ns.atPlace(place).filter((e) => !fs.some((f) => f.finding === e.y.finding));
    return { fs, os };
  };
  const citedPlaces = (x, known) => {
    const text = whyText(x);
    if (!text.includes(':')) return EMPTY;
    const seen = new Set(), out = [];
    const check = (s) => {
      const to = T.lineUrl(x.repoUrl, s, known);
      if (to && !seen.has(to.at)) { seen.add(to.at); out.push(to.at); }
    };
    for (const parts of sentences(text)) {
      for (const part of parts) {
        if ('code' in part) T.eachPlace(part.code, check, noop);
        else barePaths(part.text, check, noop);
      }
    }
    return out;
  };
  // Compact invalidation key for x's historical references: known-path digest plus only the matched referenced findings.
  const refSig = (x, ns) => {
    const judged = isJudged(x), refs = [];
    for (const place of citedPlaces(x, ns.known)) {
      const { os } = matchesAt(x, judged, ns, place);
      if (os.length) refs.push([place, os.map((e) => [e.k, labelOf(e.y), e.first])]);
    }
    return [ns.knownDigest, refs];
  };
  // A button or link that opens what it names under the reason, on click; on hover its title says it.
  // The explanation and the openers it acts on are those on the page: the row is drawn in place (ctx.patchRow), so it
  // keeps its explanation node while a button drawn otherwise comes anew, and a kept link is an earlier draw's. A button
  // drawn the same is kept with this draw's handler (ctx.patch): el is then its copy off the page, and the node clicked
  // is e.currentTarget.
  const addOpener = (refs, said, el, tell) => {
    el.title = tell;
    el.setAttribute('aria-expanded', 'false');
    el.dataset.opens = '';
    el.addEventListener('click', (e) => {
      const at = el.closest('.why-block'), next = at && at.nextElementSibling, t = el.title || tell;
      const s = next && next.matches('.finding-said') ? next : said;
      const shut = !s.hidden && s.textContent === t;
      s.textContent = t; s.hidden = shut;
      (at ? Array.from(at.querySelectorAll('[data-opens]')) : refs).forEach((r) => r.setAttribute('aria-expanded', String((r === el || r === e.currentTarget) && !shut)));
    });
    refs.push(el);
  };
  const appendRefs = (x, judged, h, opener, line, s) => {
    if (x.by !== 'judge') { line.append(s); return; }
    let at = 0;
    for (const m of s.matchAll(FREF_RE)) {
      line.append(s.slice(at, m.index));
      at = m.index + m[0].length;
      const f = judged ? x.findings.find((y) => y && y.n === Number(m[1]) && typeof y.finding === 'string') : null;
      if (!f) { const t = h('span', 'finding-ref is-missing', m[0]); t.title = 'finding not found'; line.append(t); continue; }
      const b = h('button', 'btn btn-quiet judged-open finding-ref', m[0]);
      b.type = 'button'; b.dataset.act = 'finding';
      opener(b, `${m[0]}, review round ${x.round}: ${first(f.finding)}`);
      line.append(b);
    }
    line.append(s.slice(at));
  };
  const why = (x, h, ns) => {
    const text = whyText(x), judged = isJudged(x), { known } = ns;
    const box = h('div', 'reason why-block');
    box.dataset.by = WHO[x.by] ? x.by : 'none';
    const body = h('div', 'why-text');
    box.append(h('strong', 'why-label', 'Why it was declined'), body);
    const said = h('p', 'row-meta finding-said');
    said.hidden = true;
    const refs = [], opener = (el, tell) => addOpener(refs, said, el, tell);
    for (const parts of sentences(text)) {
      const line = h('span', 'why-line');
      const code = (s) => {
        const { el: a, to } = codeEl(x, s, known, 'why');
        if (!to) { line.append(a); return; }
        const { fs, os } = matchesAt(x, judged, ns, to.at);
        const tells = fs.map((f) => `F${f.n}, review round ${x.round}: ${first(f.finding)}`)
          .concat(os.map((e) => `Declined on ${labelOf(e.y)}: ${e.first}`));
        if (tells.length === 1) opener(a, tells[0]);
        else if (tells.length) opener(a, `${tells.length} findings start at ${to.at}: ${tells.join(' ')}`);
        line.append(a);
      };
      for (const part of parts) {
        if ('code' in part) T.eachPlace(part.code, code, (q) => line.append(q));
        else barePaths(part.text, code, (q) => appendRefs(x, judged, h, opener, line, q));
      }
      body.append(line);
    }
    return refs.length ? [box, said] : [box];
  };
  let olderLive = NONE, olderHist = NONE, olderRest;
  const joinRest = (live, hist) => {
    if (olderLive === live && olderHist === hist) return olderRest;
    olderLive = live; olderHist = hist;
    return (olderRest = window.DASH_APP.joined(live, hist, key));
  };
  const answer = (r) => window.DASH_APP.textOrStatus(r).then((t) => ({ ok: r.ok, said: String(t).trim() || `the build machine answered ${r.status}` }));
  const noAnswer = (e) => ({ ok: false, localError: e?.localError, said: window.DASH_APP.NO_ANSWER });
  window.DASH_APP.panel({
    id: 'declined',
    title: 'Declined Findings',
    size: 'wide',
    tab: 'overview',
    order: 13,
    closed: true,
    projects: true,
    declinedOf: 'declined',
    rows: 5, // the step of its list (ctx.more)
    rowSelector: '.declined-picks > li, .declined-dismissed .rows > li',
    // The live part's rest holds the newest lines the snapshot keeps; the others come from the history.
    older: (d, o) => Object.assign({}, d, { rest: joinRest(d.rest, o.rest) }),
    count: (d) => shown(d, Date.now()).length,
    isEmpty: (d) => d.lines.length === 0 && (d.rest || []).length === 0,
    empty(el, ctx) { el.append(ctx.state('empty', 'No declined finding', 'A review finding that Conveyor did not build shows here with who declined it and why.')); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the declined findings', message)); },
    // The lines that leave the panel on the clock (tick), and when the first of them does: set by each draw, and by
    // each part a collapsed panel is given and does not draw (app-feed.js defer), so the clock reads the part counted.
    folded(d, ctx, el) {
      el.leaving = shown(d, ctx.now());
      el.nextLeave = nextLeave(el.leaving, ctx.now());
    },
    render(el, d, ctx) {
      const h = ctx.h;
      const priority = (level) => level === 'P2' ? ctx.chip(level, 'warn') : ctx.levelChip(level);
      // The list and its Show more box stay in the panel; what is around them, and each row kept, is drawn in place
      // (#1940, ctx.patch): a row keeps its node and an open F-number explanation, and shows its new text.
      const picks = el.querySelector('.declined-picks') || h('ul', 'declined-picks');
      // Keep the action buttons in their keyed rows. Picking a detail never changes the bulk targets.
      const status = (x) => x.dismissed ? 'Dismissed' : typeof x.built === 'number' ? 'Built' : x.old ? 'Expired' : '';
      const expiry = (el, x) => {
        const leaves = Date.parse(x.time) + KEEP;
        if (!Number.isFinite(leaves)) return;
        el.dataset.leaves = String(leaves);
        const left = leaves - ctx.now(), text = expiryText(left, ctx);
        if (text) el.append(h('span', soon(left) ? 'chip chip-warn expires soon' : 'chip chip-warn expires', text));
      };
      const pick = (id) => {
        picks.current = id;
        for (const item of picks.children) {
          const active = item.targetKey === id;
          item.querySelector('.declined-pick').setAttribute('aria-pressed', String(active));
          const detail = item.lastChild.firstChild;
          detail.hidden = !active;
          const code = active && detail.querySelector('.finding-lines');
          if (code && !code.dataset.initialized) {
            code.dataset.initialized = 'yes';
            code.open = true;
          }
        }
      };
      const makePick = () => {
        const item = h('li'), button = h('button', 'declined-pick');
        button.type = 'button';
        button.addEventListener('click', () => pick(item.targetKey));
        const check = h('input');
        check.type = 'checkbox';
        check.addEventListener('change', () => {
          if (check.checked) selected.add(item.targetKey);
          else selected.delete(item.targetKey);
          picks.refreshSelection();
        });
        const card = h('div', 'declined-summary'), body = h('div', 'declined-body');
        body.append(h('div', 'row-meta'), button, h('div', 'declined-location'));
        card.append(check, body);
        item.append(card, h('ul', 'rows'));
        return item;
      };
      const updatePick = (item, x) => {
        item.targetKey = key(x);
        const card = item.firstChild, body = card.lastChild, check = card.firstChild;
        const { level, location, title } = summary(x);
        const done = status(x);
        check.hidden = !!done;
        check.disabled = !!done;
        check.setAttribute('aria-label', `Select ${x.repo} ${labelOf(x)}: ${title}`);
        card.classList.toggle('is-done', !!done);
        const meta = h('div', 'row-meta');
        if (level) meta.append(priority(level));
        const issue = h('span', 'sha-chip');
        issue.append(x.repo, ' ', ctx.issueLink(x));
        meta.append(issue, ctx.chip(`by ${x.by || 'no one named'}`, 'quiet'));
        if (done) meta.append(ctx.chip(done, done === 'Built' ? 'ok' : 'quiet'));
        else expiry(meta, x);
        ctx.patchRow(body.firstChild, meta);
        ctx.patch(body.querySelector('button.declined-pick'), [T.fill(h('strong'), title, null, new Set(), 'declined')]);
        const at = h('div', 'declined-location');
        if (location) at.append(h('code', null, location), ' · ');
        at.append(ctx.since(x.time, ' ago'));
        ctx.patchRow(body.lastChild, at);
        rows(item.lastChild, [x]);
      };
      // Every line, for a reason that names a finding of another card: memoized by (d.lines, d.rest), read by each row (near).
      const ix = indexOf(d.lines, d.rest);
      // Marks lines dismissed on the host, one request a project of at most DISMISS_MAX lines (more lines, more
      // requests); then the panel is drawn again without them.
      const dismiss = (xs, done) => {
        const by = new Map();
        xs.forEach((x) => by.set(x.repo, (by.get(x.repo) || []).concat(x)));
        xs.forEach((x) => busy.add(key(x)));
        const parts = [];
        by.forEach((ys, repo) => { for (let i = 0; i < ys.length; i += DISMISS_MAX) parts.push([repo, ys.slice(i, i + DISMISS_MAX)]); });
        return Promise.all(parts.map(([repo, ys]) => ctx.post('control', { action: 'dismiss', args: ys.map((y) => y.id), repo })
          .then(answer, noAnswer).then((r) => {
            ys.forEach((y) => busy.delete(key(y)));
            if (r.ok) ys.forEach((y) => gone.set(key(y), { time: new Date().toISOString(), by: 'you' }));
            return r;
          }))).then((rs) => { done(rs.filter((r) => !r.ok)); ctx.redraw(); });
      };
      const rowActions = (x, k, li) => {
        const box = h('div', 'answer'), note = h('p', 'answer-note');
        note.setAttribute('aria-live', 'polite');
        // "Build this finding (costs a build)" files it as an issue, so it costs a build: it asks for a second click (ctx.twice: the first click arms it for 5 s). Dismiss
        // cannot be undone: a second click too.
        const b = h('button', 'btn btn-primary', 'Build this finding (costs a build)'), off = h('button', 'btn btn-quiet', 'Dismiss (do not build)');
        b.type = 'button'; off.type = 'button';
        b.dataset.act = 'build'; off.dataset.act = 'dismiss';
        // The row and its note on the page: the row drawn in place keeps its own, and these buttons may be a later draw's.
        const draw = () => {
          const at = b.closest('li') || li, n = at.querySelector(':scope > .answer-note') || note;
          b.disabled = busy.has(k); off.disabled = busy.has(k);
          // Filed, the line is greyed in place and its buttons go, until the list no longer shows it.
          at.classList.toggle('is-pending', filed.has(k));
          b.hidden = filed.has(k); off.hidden = filed.has(k);
          n.textContent = said.get(k) || '';
        };
        ctx.twice(b, 'spend', 'Click again to file it as an issue', () => {
          if (busy.has(k)) return;
          busy.add(k); said.set(k, 'Sending…'); draw();
          ctx.post('control', { action: 'build', args: [x.id], repo: x.repo })
            .then(answer, noAnswer)
            .then((r) => {
              if (!r.ok) busy.delete(k); else filed.add(k);
              said.set(k, r.ok ? 'Filed as an issue: Conveyor builds it in its turn. The line shows this in about a minute.' : r.localError || `Not filed: ${r.said}`);
              draw();
            });
        });
        ctx.twice(off, 'final', 'Click again: dismiss it for good', () => {
          if (busy.has(k)) return;
          said.set(k, 'Sending…'); draw();
          dismiss([x], (bad) => said.set(k, bad.length ? bad[0].localError || `Not dismissed: ${bad[0].said}` : ''));
          draw();
        });
        draw();
        box.append(b, off);
        li.append(box, note);
      };
      const row = (x, ns) => {
        const k = key(x);
        // A line done with (dismissed, built or more than 7 days old) is greyed, and tagged so beside its issue.
        const done = status(x);
        const li = h('li', done ? 'row is-done' : 'row');
        const head = h('div', 'row-main');
        const finding = findingEl(x, ns.known);
        const proof = finding.querySelector('.declined-proof');
        const reviewed = finding.querySelector('.finding-lines');
        const title = finding.querySelector('.declined-head');
        const placeChip = h('span', 'sha-chip');
        placeChip.append(x.repo);
        if (title) {
          const badge = title.querySelector('.declined-level');
          head.append(badge.dataset.level === 'none' ? badge : priority(badge.dataset.level));
          placeChip.append(' · ', title.lastElementChild);
          const ids = title.querySelector('.declined-ids');
          if (ids) head.append(ids);
          title.remove();
        }
        head.append(placeChip);
        if (done) head.append(h('span', 'chip chip-quiet done-tag', done));
        else expiry(head, x);
        const meta = h('span', 'row-meta');
        meta.append(h('span', null, `declined by ${WHO[x.by] || 'no one named'}`), ctx.since(x.time, ' ago'));
        head.append(ctx.issueLink(x), meta, finding);
        const explanation = h('div', 'declined-explanation');
        if (proof) {
          const label = proof.querySelector('.declined-proof-label');
          label.textContent = 'Reviewer proof';
          explanation.append(label, proof);
        }
        explanation.append(...why(x, h, ns));
        li.append(head, explanation);
        if (reviewed) {
          reviewed.dataset.key = JSON.stringify([x.repo, x.card, x.review, x.finding]);
          li.append(reviewed);
        }
        if (x.dismissed) {
          const m = h('p', 'row-meta mark');
          m.append(h('span', null, `Dismissed by ${x.dismissed.by || 'no one named'}`), ctx.since(x.dismissed.time, ' ago'));
          li.append(m);
        }
        if (x.old) li.append(h('p', 'row-meta mark', 'More than 7 days old'));
        if (typeof x.built === 'number') { li.append(h('p', 'row-meta mark', `Filed as #${x.built}`)); return li; }
        if (x.dismissed) return li;
        rowActions(x, k, li);
        return li;
      };
      const view = ctx.param('declined');
      const all = every(d, ctx);
      const lines = view === 'all' ? all : view ? all.filter((x) => x.card === view) : shown(d, ctx.now());
      this.folded(d, ctx, el);
      // The rows drawn now ("Dismiss all shown" takes their open lines, no more; "Dismiss all" takes every line counted).
      let drawn = [];
      const bar = el.querySelector('.declined-toolbar') || h('div', 'declined-toolbar');
      const actions = bar.querySelector('.declined-actions') || h('div', 'declined-actions');
      const context = [];
      const tools = el.querySelector('.declined-selection') || h('div', 'declined-selection');
      const dock = el.querySelector('.declined-dock') || h('div', 'vfy-dock declined-dock');
      dock.setAttribute('role', 'region');
      dock.setAttribute('aria-label', 'Bulk selection actions');
      const count = dock.querySelector('.sel-count') || h('span', 'sel-count');
      const clear = h('button', 'btn btn-quiet sel-clear', 'Clear');
      clear.type = 'button';
      clear.addEventListener('click', () => {
        selected.clear();
        picks.refreshSelection();
      });
      const selected = picks.selected ||= new Set();
      const available = new Set(all.filter((x) => open(x, ctx.now())).map(key));
      for (const id of selected) if (!available.has(id)) selected.delete(id);
      const ui = window.DASH_APP.use('verify-ui', ctx);
      picks.refreshSelection = () => {
        for (const item of picks.children) item.firstChild.firstChild.checked = selected.has(item.targetKey);
        const visible = drawn.filter((x) => open(x, ctx.now())).map(key);
        ctx.patch(tools, [ui.selToolbarEl(visible, selected, (next) => {
          selected.clear();
          for (const id of next) selected.add(id);
          picks.refreshSelection();
        })]);
        drawAll();
      };
      const btn = (text, act, quiet) => { const b = h('button', quiet ? 'btn btn-quiet' : 'btn', text); b.type = 'button'; b.dataset.act = act; return b; };
      const go = (v) => { ctx.params({ declined: v }); this.render(el, d, ctx); ctx.relength(); };
      const said0 = bar.querySelector('.answer-note') || h('span', 'answer-note');
      const note0 = (s) => { said0.textContent = s; };
      said0.setAttribute('aria-live', 'polite');
      if (view && view !== 'all') context.push(h('span', null, lines.length ? `Showing the ${lines.length === 1 ? 'line' : `${lines.length} lines`} of ${typeof lines[0].name === 'string' && lines[0].name ? lines[0].name : `#${lines[0].issue}`} only. ` : 'No line of that card is in the list. '));
      else if (!lines.length) context.push(h('span', null, 'No open findings. '));
      // For each bulk dismissal the first click asks, the second sends the n lines its count named, and only while
      // those same lines are its targets. "Dismiss all shown" takes the open lines drawn; "Dismiss all", on the panel's
      // own list (not a card's lines or every line), takes every line the panel counts, drawn or not. They cannot be
      // undone, and the second-click text says so.
      const ids = (xs) => xs.map(key).join(' ');
      const selection = { act: 'dismiss-selected', where: 'selected', targets: () => all.filter((x) => selected.has(key(x)) && open(x, ctx.now()) && !busy.has(key(x))) };
      const bulks = [
        selection,
        { act: 'dismiss-all', label: 'Dismiss all shown', where: 'shown', targets: () => drawn.filter((x) => open(x, ctx.now()) && !busy.has(key(x))) },
        { act: 'dismiss-every', label: 'Dismiss all', where: 'in the panel, drawn or not', targets: () => (view ? [] : shown(d, ctx.now()).filter((x) => open(x, ctx.now()) && !busy.has(key(x)))) },
      ];
      const drawAll = () => {
        let ask = '';
        bulks.forEach((u) => {
          u.xs = u.targets();
          if (allArmed[u.act] && allArmed[u.act] !== ids(u.xs)) allArmed[u.act] = null;
          const on = Boolean(allArmed[u.act]);
          const n = u.xs.length === 1 ? 'the line' : `the ${u.xs.length} lines`;
          u.b.textContent = on ? `Click again to dismiss ${n} for good` : u === selection ? `Dismiss ${u.xs.length}` : `${u.label} (${u.xs.length})`;
          u.b.setAttribute('aria-pressed', String(on));
          u.b.toggleAttribute('data-armed', on);
          if (on) ask = `Click again to dismiss ${n} ${u.where}: they leave the panel, and the reviewer still does not raise them again.`;
        });
        note0(ask || allSaid);
        ctx.patch(actions, bulks.filter((u) => u !== selection && u.xs.length).map((u) => u.b));
        dock.hidden = !selection.xs.length;
        count.textContent = `${selection.xs.length} declined findings selected`;
      };
      bulks.forEach((u) => {
        u.b = btn('', u.act, u !== selection);
        u.b.addEventListener('click', () => {
          const xs = u.targets();
          if (!xs.length) return;
          // One button armed at a time, so the note says what the next click sends.
          if (allArmed[u.act] !== ids(xs)) { bulks.forEach((o) => { allArmed[o.act] = null; }); allArmed[u.act] = ids(xs); drawAll(); return; }
          bulks.forEach((o) => { allArmed[o.act] = null; o.b.disabled = true; });
          allSaid = 'Sending…'; note0(allSaid);
          dismiss(xs, (bad) => { allSaid = bad.map((r) => r.localError || `Not dismissed: ${r.said}`).join('; '); });
        });
      });
      selection.b.classList.add('btn-armed');
      ctx.patch(dock, [count, clear, selection.b]);
      // Each view's way to the others, with the count of lines it shows: the panel's open lines (Open ≤7d), every line.
      const filters = h('div', 'seg');
      const filter = (label, act, value) => {
        const b = btn(label, act);
        b.className = '';
        b.setAttribute('aria-pressed', String((view || null) === value));
        b.addEventListener('click', () => go(value));
        filters.append(b);
      };
      filter(`Open ≤7d (${shown(d, ctx.now()).length})`, 'declined-panel', null);
      filter(`Show every line (${all.length})`, 'declined-all', 'all');
      if (view && view !== 'all') { const b = btn('Show all cards', 'declined-list', true); b.addEventListener('click', () => go(null)); context.push(b); }
      ctx.patch(bar, [filters, ...context, actions, said0]);
      // The collector gives them newest first. A row is kept by its line (repo:id): "Show 5 more" adds the new rows
      // under the ones shown, which stay the same nodes and keep an open F-number explanation; the focus moves to the
      // first new row. A row kept whose line, the lines its reason may name, its answer or its "Expires in" note (tick)
      // changed shows it as drawn now. An unchanged one is left as it is, so the F-number explanation the
      // owner opened stays open.
      const sig = (x, ns) => { const k = key(x); return JSON.stringify([x, refSig(x, ns), busy.has(k), filed.has(k), said.get(k) || '', soon(Date.parse(x.time) + KEEP - ctx.now())]); };
      const rows = (list, ls) => ctx.list(list, ls, key, (x) => {
        const ns = near(x, ix);
        return Object.assign(row(x, ns), { sig: sig(x, ns), fresh: true });
      }, (li, x) => {
        if (li.fresh) { li.fresh = false; return; }
        const ns = near(x, ix), s = sig(x, ns);
        if (li.sig === s) return;
        li.sig = s;
        const fresh = row(x, ns);
        const kept = li.querySelector(':scope > .finding-lines');
        // The toggle handler owns the fold's body, including a read still in flight.
        li.className = fresh.className;
        ctx.patch(li, Array.from(fresh.children, (child) =>
          kept && child.dataset.key === kept.dataset.key ? kept : child));
      });
      const listKey = view ? `declined:${view}` : 'declined';
      const kept = el.querySelector(`:scope > .show-more[data-list="declined:${listKey}"]`);
      const more = ctx.more(listKey, lines, (ls) => {
        drawn = ls;
        ctx.list(picks, ls, (x) => `pick:${key(x)}`, makePick, updatePick);
        pick(ls.some((x) => key(x) === picks.current) ? picks.current : picks.firstChild?.targetKey);
        picks.refreshSelection();
      }, undefined, kept);
      const dismissed = view ? [] : all.filter((x) => x.dismissed && !preamble(x));
      const parts = [bar, tools, picks, more];
      if (dismissed.length) {
        const fold = el.querySelector('.declined-dismissed') || h('details', 'declined-dismissed');
        const history = fold.querySelector('ul') || h('ul', 'rows');
        const page = ctx.more('dismissed', dismissed, (ls) => rows(history, ls), undefined, fold.querySelector('.show-more'));
        ctx.patch(fold, [h('summary', null, `Dismissed (${dismissed.length})`), history, page]);
        parts.push(fold);
      }
      parts.push(dock);
      ctx.patch(el, parts);
    },
    // Each second: an unchanged snapshot does not draw the panel again, so the clock moves "Expires in" on. A line drawn
    // that comes within 2 days of leaving, or past it, has the panel drawn again (its note comes or goes); else the text
    // counts. A line that leaves, drawn or not (nextLeave), has it drawn again too, for its counts, once: a collapsed
    // panel is not drawn (its count is), so the clock moves on to the next line to leave here, not at the draw, and its
    // rows, hidden and kept as drawn, ask nothing (its expand, or the first tick after it, draws them again).
    tick(el, ctx) {
      let moved = typeof el.nextLeave === 'number' && el.nextLeave <= ctx.now();
      if (moved) el.nextLeave = nextLeave(el.leaving || [], ctx.now());
      if (el.hidden || el.closest('[data-ct-off]')) { if (moved) ctx.redraw(); return; }
      el.querySelectorAll('[data-leaves]').forEach((li) => {
        const left = Number(li.dataset.leaves) - ctx.now();
        const note = li.querySelector(':scope > .expires');
        const text = expiryText(left, ctx);
        if (Boolean(text) !== Boolean(note) || (note && note.classList.contains('soon') !== soon(left))) { moved = true; return; }
        if (note && note.textContent !== text) note.textContent = text;
      });
      if (moved) ctx.redraw();
    },
  });
  // The Self-heals tab's page, drawn from this panel's part (parts/heals-page.js).
  window.DASH_APP.panel(window.DASH_APP.use('heals-page', {}));
})();
