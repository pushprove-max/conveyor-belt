// SPDX-License-Identifier: Apache-2.0
// The Board's words for a card: its times, model names, review findings and their lines, a card's output, the
// lengths and Needs-you drafts a reload keeps, and the words for dependencies and refusals. Part of app.js, which
// hands it `app` (its names, and its state through getters and setters) as it loads (DASH_APP.core); boot.js loads
// it before the panels.
(() => {
  'use strict';
  // What this part uses of app.js and of its other parts, each bound as it loads (app.bind, at the end).
  let app, ago, chip, form, goTo, h, helpLine, levelChip, markChips, modules, now, num, param, params, parse, projectOnly, redrawAll, setData, stamp, tagged;
  const bindNames = () => ({ ago, chip, form, goTo, h, helpLine, levelChip, markChips, modules, now, num, param, params, parse, projectOnly, redrawAll,
    setData, stamp, tagged } = app);
  const dur = (sec) => (typeof sec === 'number' && sec >= 0 ? ago(sec * 1000) : null), cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);  // cap: first letter in capitals
  // A step's time as measured: a step is often under a minute, so its seconds are given then.
  const took = (sec) => (sec < 60 ? `${Math.max(0, Math.round(sec))} s` : sec < 3600 ? `${Math.floor(sec / 60)} min` : `${Math.floor(sec / 3600)} h ${String(Math.floor((sec % 3600) / 60)).padStart(2, '0')} min`);
  // A count of tokens in short form: 950, 412k, 1.3M.
  const tokCount = (n) => (n < 1000 ? `${n}` : n < 999500 ? `${Math.round(n / 1000)}k` : `${(n / 1e6).toFixed(1)}M`);
  // The sum of a card's claude and codex token counts, or null when either is not a number.
  const tokenSum = (t) => (t && num(t.claude) && num(t.codex) ? t.claude + t.codex : null);
  const clock = (iso) => { const t = parse(iso); return t === null ? 'not read' : stamp(t); };
  // A time of day, with the date when it is not today (when a card was picked up).
  function when(iso, { showZone = false } = {}) {
    const t = parse(iso);
    if (t === null) return 'not read';
    const day = (ms) => stamp(ms, { date: true, time: false });
    return stamp(t, { date: showZone || day(t) !== day(now()), showZone });
  }
  // A model ID as the Board shows it: an alias in a project's prices in force (Rules, Model prices) is the display name of the
  // model it means, and a model those prices give a display name, or names aliases of, has that name; ":fast" stays on. Any other ID is shown
  // as it is. Read from the Rules part's prices, the project steered first, then each other project's the page holds
  // (the live feed's snapshot holds the steered one's alone; GET part adds another's as it is shown).
  function allPrices() {
    const r = app.last && app.last.panels && app.last.panels.rules && app.last.panels.rules.data;
    return r && typeof r === 'object' ? [r.prices].concat(Object.values(r.others && typeof r.others === 'object' ? r.others : {}).map((o) => o && o.prices)) : [];
  }
  // Worked out again only for new data (a snapshot or a data.js read: app.last) or another Rules part (a Rules event
  // puts a new part in; no one changes a part in place): each panel's draw reads it, and it was turned into text once a draw.
  // Normalizes held prices (prices, others) and unheld modelNames into one sorted per-project list so moving a project
  // between feed modelNames and held others does not change the key without a rename.
  let namesFor = null;
  function namesKey() {
    const last = app.last, r = last && last.panels ? last.panels.rules : undefined, hp = last && last.panels ? last.panels.health : undefined;
    if (!namesFor || namesFor.last !== last || namesFor.r !== r || namesFor.hp !== hp) {
      const ok = (o) => o && typeof o === 'object', of = (p) => (ok(p) ? [p.overrides, p.names] : null), d = r && r.data;
      const by = new Map(), held = new Set();
      const add = (k, p) => { const v = of(p); if (v) by.set(k, v); };
      if (ok(d)) {
        const self = typeof d.repo === 'string' ? d.repo : '';
        if (self) held.add(self);
        add(self, d.prices);
        if (ok(d.others)) Object.entries(d.others).forEach(([k, o]) => { if (o) { held.add(k); add(k, ok(o) ? o.prices : null); } });
        if (ok(d.modelNames)) Object.entries(d.modelNames).forEach(([k, p]) => { if (!held.has(k)) add(k, p); });
      }
      const entries = Array.from(by.entries()).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0));
      const tr = ok(hp && hp.data) && Array.isArray(hp.data.records)
        ? hp.data.records.map((x) => (ok(x) && typeof x.repo === 'string' ? [x.repo, typeof x.trackerType === 'string' ? x.trackerType : (ok(x.trackerHealth) && typeof x.trackerHealth.type === 'string' ? x.trackerHealth.type : '')] : null))
          .filter(Boolean).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
        : [];
      namesFor = { last, r, hp, key: JSON.stringify([entries, tr]) };
    }
    return namesFor.key;
  }
  // The display name that one price list p (its overrides and names) gives the model ID <base>; null when it gives none.
  function nameIn(p, base) {
    if (!p || typeof p !== 'object' || !p.overrides || typeof p.overrides !== 'object') return null;
    const over = p.overrides, names = p.names && typeof p.names === 'object' ? p.names : {};
    const named = (m) => (over[m] && typeof over[m].name === 'string' && over[m].name ? over[m].name : null);
    const to = Object.keys(over).find((m) => over[m] && Array.isArray(over[m].aliases) && over[m].aliases.includes(base));
    if (to) return named(to) || (typeof names[to] === 'string' ? names[to] : to);
    // A model other IDs are aliases of: a finished step on an alias is recorded as this ID (pricedAs), so it has the
    // display name a running step on the alias shows.
    const target = over[base] && Array.isArray(over[base].aliases) && over[base].aliases.length > 0 && typeof names[base] === 'string' ? names[base] : null;
    return named(base) || target || null;
  }
  // repo: the project of the card or row the ID is shown for; its own pack's name comes first, as two packs can name one ID differently.
  // A project whose part the page does not hold (the live snapshot holds the shown one's alone) has its names in the
  // feed's modelNames (dashboard_server_feed.py model_names).
  function modelName(id, repo) {
    if (typeof id !== 'string') return id;
    const r = app.last && app.last.panels && app.last.panels.rules && app.last.panels.rules.data;
    const ok = (o) => o && typeof o === 'object';
    const others = ok(r) && ok(r.others) ? r.others : {}, names = ok(r) && ok(r.modelNames) ? r.modelNames : {};
    const own = typeof repo !== 'string' || !ok(r) ? null
      : r.repo === repo ? r.prices : Object.hasOwn(others, repo) && others[repo] ? others[repo].prices
        : Object.hasOwn(names, repo) ? names[repo] : null;
    const all = own ? [own, ...allPrices()] : allPrices();
    const fast = id.endsWith(':fast'), base = fast ? id.slice(0, -5) : id, tail = fast ? ':fast' : '';
    for (const p of all) {
      const name = nameIn(p, base);
      if (name !== null) return `${name}${tail}`;
    }
    return id;
  }
  // A review's findings by level, each [count, level] above 0, most severe first; [] with no counts (a count tile a level).
  const findingCounts = (r) => { const c = r && r.counts; return c && typeof c === 'object' ? ['P0', 'P1', 'P2', 'P3'].filter((k) => typeof c[k] === 'number' && c[k] > 0).map((k) => [c[k], k]) : []; };
  // A review's findings by level, "1 P1, 2 P2"; one recorded with no counts shows its verdict alone: ''.
  const findings = (r) => findingCounts(r).map(([n, k]) => `${n} ${k}`).join(', ');
  // The findings of a review that came back after the fix rounds told to fix them (its survived, each {id, rounds}):
  // "E2 came back after 2 fix rounds"; '' when none did.
  function survived(r) {
    const s = r && Array.isArray(r.survived) ? r.survived.filter((x) => x && typeof x.id === 'string' && num(x.rounds)) : [];
    return s.map((x) => `${x.id} came back after ${x.rounds} ${x.rounds === 1 ? 'fix round' : 'fix rounds'}`).join(', ');
  }
  // Why the fix loop ended on this review (its loopEnd, {stop, own, rounds}): "Fix loop ended: review limit reached
  // (3 reviews, 1 from earlier cards)"; '' on a review after which a fix round came. A loopEnd written before own has
  // pass in its place.
  const loopWhy = {
    go: 'the review passed', 'max-reviews': 'review limit reached', rebased: 'one review after a landing conflict',
    'test-fix': 'one review after the test fix', 'lint-fix': 'one review after the lint fix',
    land: 'landed on the kept review', repeat: 'a fixed finding came back, all findings P2 or P3',
    'new-p2': 'only new P2 or P3 findings, sent to follow-ups or lists when the card lands',
  };
  function loopEnd(r) {
    const e = r && r.loopEnd;
    if (!e || !Object.prototype.hasOwnProperty.call(loopWhy, e.stop)) return '';
    const p = num(e.own) ? e.own : num(e.pass) ? e.pass : 0, k = num(e.rounds) ? e.rounds : 0, all = p + k;
    return `Fix loop ended: ${loopWhy[e.stop]} (${all} ${all === 1 ? 'review' : 'reviews'}${k ? `, ${k} from earlier cards` : ''})`;
  }
  // A review's verdict in words: GO is "passed", NO-GO "changes asked" (the records' codes are never shown on a card).
  const verdictSaid = (v) => (v === 'GO' ? 'passed' : v === 'NO-GO' ? 'changes asked' : 'no verdict');
  // A finished review on a card: "Review 2: changes asked", its chip toned by the verdict.
  const reviewChip = (r) => chip(`Review ${r && num(r.round) ? r.round : '?'}: ${verdictSaid(r && r.verdict)}`, r && r.verdict === 'GO' ? 'ok' : 'warn');
  // What the judge made of a review (its judge, as the snapshot gives it): "judge: N accepted, M declined", and ", K
  // outside the change" when it found K outside the card's change (each filed as a follow-up when the card lands: its
  // row says when it is), and ", S to the self-heals or docs list" when it wrote S there; "passed (the judge declined all M)" for a GO that came from
  // the judge declining every finding. The declined count is a button:
  // it opens that card's lines in the panel that lists the declined findings, the module with declinedOf (the address
  // parameter that cuts it to one card's lines). null, so no judge line, for a review the judge did not read (ran not
  // true) or with no judge recorded.
  function judged(r, card) {
    const j = r && r.judge;
    if (!j || typeof j !== 'object' || j.ran !== true) return null;
    const el = h('span', 'judged');
    const a = num(j.accepted) ? j.accepted : 0, m = num(j.declined) ? j.declined : 0, o = num(j.outside) ? j.outside : 0, s = num(j.selfheals) ? j.selfheals : 0;
    const lines = Array.from(modules.values()).find((x) => typeof x.declinedOf === 'string' && x.declinedOf);
    const open = (text) => {
      if (!m || !lines || typeof card !== 'string' || !card) return text;
      const b = h('button', 'btn btn-quiet judged-open', text);
      b.type = 'button';
      b.dataset.act = 'declined-of';
      b.title = `Show this card's lines in the ${lines.title} panel`;
      b.addEventListener('click', () => { params({ [lines.declinedOf]: card }); redrawAll(); goTo(lines.id); });
      return b;
    };
    if (j.go === true && !o && !s) el.append('passed (the judge ', open(`declined all ${m}`), ')');
    else el.append(`judge: ${a} accepted, `, open(`${m} declined`), o ? `, ${o} outside the change` : '', s ? `, ${s} to the self-heals or docs list` : '');
    return el;
  }
  // The end of the output a blocked card failed on (its line's tail), shown under its sentence: closed under "Show
  // output", one row a line (outputLine; no raw text block); the card's worktree prefix is ./, identical lines in a row are one line
  // with ×N, and its FAIL and error lines are counted and listed first (an output of one line has no such list: it would
  // only say that line again, above it). A review's output (a line of it starts [P0] to
  // [P3]) is its findings instead: one row each (findingRows), with no failures list. Its last part is the button "Copy
  // the raw text" (rawButton), which puts the output's lines on the clipboard, as plain text, with the backticks the
  // rows do not show. null when there is no output. label: the words of its toggle, when not "Show output".
  // was: the toggle this one replaces in a redraw, if any: open, for the same card, it stays open with the new output.
  // The reader's place in it stays too: with the same output the toggle is that one, and its scroll and a text
  // selection in it are put back once the redraw has put it in the page again; with more, the new one is scrolled where
  // the old one was. A box built new each
  // second sent a reader who scrolled up in a running card's output back to the top, and stalled a scroll over it.
  const FAILLINE = /\bFAIL(?:ED)?\b|\b(?:error|Error|ERROR)\b|: (?:cannot|can't) |No such file or directory|Permission denied|command not found/;
  // ---- a finding's or a reason's text, drawn as the Declined panel first drew it (#403) ----
  // Declined, a card's review output, a blocked card's reason and Health's lists all draw their text with these
  // (window.DASH_APP.text, findingText here): each `code` span set apart (ct-panels.css .why-code), each file and line a link to that line.
  // A text with no code span and no path draws as plain text.
  // A code span: a run of backticks, then text, then a run of the same length (as in Markdown), so a span in double
  // backticks can hold a single backtick: ``a `b` c`` is the code "a `b` c". One space just inside each end of a span
  // that has both is not code (Markdown's padding round code that starts or ends with a backtick).
  // Single backticks paired alone split such a span: stray backticks showed and its words were drawn as text.
  // Given as text.CODE and text.unpad for Plan's Markdown (parts/plan-md.js), which reads code spans the same way.
  const CODE = /(?<!`)(`+)(?!`)([\s\S]*?[^`])\1(?!`)/g;
  const unpad = (c) => (/^ [\s\S]* $/.test(c) && /\S/.test(c) ? c.slice(1, -1) : c);
  // A text split into sentences, each a list of parts: {code} (a code span, drawn without its backticks; pad: with its padding) or {text}.
  // A sentence ends at a . ! or ? (and any closing quotes after it) before a space, outside code spans; the space stays at its end. A backtick that opens
  // no span is left as text. ends: when given, the place in text where each sentence but the last ends is added to it (firstRaw).
  function sentences(text, pad, ends) {
    const out = [[]];
    let at = 0;
    const plain = (s, off) => {
      let from = 0;
      for (const m of s.matchAll(/[.!?][”’"']*\s+/g)) {
        out[out.length - 1].push({ text: s.slice(from, m.index + m[0].length) });
        out.push([]);
        from = m.index + m[0].length;
        if (ends) ends.push(off + from);
      }
      if (from < s.length) out[out.length - 1].push({ text: s.slice(from) });
    };
    for (const m of text.matchAll(CODE)) {
      plain(text.slice(at, m.index), at);
      out[out.length - 1].push({ code: pad ? m[2] : unpad(m[2]) });
      at = m.index + m[0].length;
    }
    plain(text.slice(at), at);
    return out.filter((s) => s.length);
  }
  // A text's first sentence as written (its backticks kept), its space kept: it ends where sentences() ends it, so a
  // stop mark inside a code span ("`printf "%s." x`") does not end it (a finding card's claim, app-format.js).
  const firstRaw = (text) => { const ends = []; sentences(text, false, ends); return ends.length ? text.slice(0, ends[0]) : text; };
  // The paths with a directory that a text names before a :line ("conveyor/lib/claim.sh:99").
  const PATH_AT = /(?:^|[^A-Za-z0-9_./-])((?:[A-Za-z0-9_.-]+\/)+[A-Za-z0-9_.-]+):[0-9]/g;
  const pathsIn = (s) => (typeof s === 'string' ? Array.from(s.matchAll(PATH_AT), (m) => m[1]) : []);
  // A GitHub/GHES DNS hostname (ghhostok(), lib/ghremote.sh) and its repository/issue URL patterns.
  const GH_HOST = '[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*';
  const REPO_URL = new RegExp(`^https://(${GH_HOST})/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$`);
  const ISSUE_URL = new RegExp(`^https://(${GH_HOST})/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/issues/\\d+$`);
  const ghMatch = (re, u) => { const m = typeof u === 'string' ? re.exec(u) : null; return m && m[1].length <= 253 ? m : null; };
  // A repository's GitHub/GHES address as owner/repo, or null when it is not one.
  const ownerRepo = (u) => ghMatch(REPO_URL, u)?.[2] || null;
  // An item's repository on GitHub/GHES: its repoUrl, else the repository of its issue's url; null when it has neither.
  function repoOf(x) {
    if (!x || typeof x !== 'object') return null;
    if (ownerRepo(x.repoUrl)) return x.repoUrl;
    const m = ghMatch(ISSUE_URL, x.url);
    return m ? `https://${m[1]}/${m[2]}` : null;
  }
  // A file of the repository at commit ref (a 40-hex id: a line moved since still links to the line meant; none: HEAD) on
  // GitHub/GHES; null when the repository is not a valid address, the path climbs out of it or ref is given but no such id.
  function fileUrl(repoUrl, path, ref) {
    const repo = ownerRepo(repoUrl), badRef = ref !== undefined && !(typeof ref === 'string' && /^[0-9a-f]{40}$/.test(ref));
    if (!repo || badRef || typeof path !== 'string' || !/^(?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_.-]+$/.test(path) || path.split('/').some((s) => s === '.' || s === '..')) return null;
    return `${repoUrl}/blob/${ref === undefined ? 'HEAD' : ref}/${path}`;
  }
  // A `file:line` (or `file:a–b`), as a link to those lines on GitHub/GHES in the repository repoUrl; null when the span is no
  // file and line, or the repository is not a valid address. A short path ("issues.sh:636") is the one path of known (the
  // paths the text and its kin name) that ends with it; none or more than one, and it has no directory, it is no link,
  // as the repository root is only a guess. ref: as fileUrl's.
  function lineUrl(repoUrl, code, known, ref) {
    const m = /^((?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_.-]+):([0-9]+)(?:[–-]([0-9]+))?$/.exec(code);
    if (!m) return null;
    let path = m[1];
    if (!known.has(path)) {
      const ends = [...known].filter((k) => k.endsWith(`/${path}`));
      if (ends.length === 1) path = ends[0];
      else if (!path.includes('/')) return null;
    }
    const url = fileUrl(repoUrl, path, ref);
    return url ? { url: `${url}#L${m[2]}${m[3] ? `-L${m[3]}` : ''}`, at: `${path}:${m[2]}` } : null;
  }
  // A file path with a directory and a line ("shared/taxonomy/fields.ts:239") written without backticks.
  const BARE = /(?<![A-Za-z0-9_./-])(?:[A-Za-z0-9_.-]+\/)+[A-Za-z0-9_-][A-Za-z0-9_.-]*\.[A-Za-z0-9]+:[0-9]+(?:[–-][0-9]+)?/g;
  // Plain text, each bare path in it given to at (drawn as code), the rest to plain; the text is kept as written.
  function barePaths(s, at, plain) {
    let from = 0;
    for (const m of s.matchAll(BARE)) {
      if (m.index > from) plain(s.slice(from, m.index));
      at(m[0]);
      from = m.index + m[0].length;
    }
    if (from < s.length) plain(s.slice(from));
  }
  // A link of class cls round el, opening url in a new tab.
  function linkTo(el, url, cls) {
    const a = h('a', cls);
    a.href = url; a.target = '_blank'; a.rel = 'noopener noreferrer';
    a.append(el);
    return a;
  }
  // A span of code: monospace, italic and in the accent colour (ct-panels.css .why-code); a file and line in it is a link of
  // class cls to that line on GitHub (lineUrl, at commit ref), with the link returned so a caller can say more of it on hover.
  function codeEl(repoUrl, s, known, cls, ref) {
    const c = h('code', 'why-code', s), to = lineUrl(repoUrl, s, known, ref);
    return to ? { el: linkTo(c, to.url, cls), to } : { el: c, to: null };
  }
  // A code span that lists files and lines ("a.sh:3, lib/b.sh:9-12"): each given to code, so each that codeEl can link
  // is a link of its own (a short path with no one known match stays plain code), and each comma between them, as
  // written, to plain. Any other span goes to code whole.
  const PLACES = /^(?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_.-]+:[0-9]+(?:[–-][0-9]+)?(?:,\s*(?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_.-]+:[0-9]+(?:[–-][0-9]+)?)+$/;
  function eachPlace(q, code, plain) {
    if (!PLACES.test(q)) { code(q); return; }
    q.split(/(,\s*)/).forEach((p, i) => (i % 2 ? plain(p) : code(p)));
  }
  // Text s drawn into el: a span of class `${cls}-line` a sentence, its code spans (eachPlace) and bare file paths as
  // codeEl draws them (links of class `${cls}-at`), its tags as chips (tagged, in app-parts.js), the rest as text. pad: as sentences'. ref: fileUrl's.
  // output: s is what a command said, so a "[likely]" in it can be part of a name and stays text, not a chip.
  function fill(el, s, repoUrl, known, cls, pad, ref, output) {
    const paths = known ?? new Set();
    for (const parts of sentences(s, pad)) el.append(sentenceEl(parts, repoUrl, paths, cls, ref, output));
    return el;
  }
  // One sentence of sentences() as fill draws it: a span of class `${cls}-line`.
  function sentenceEl(parts, repoUrl, known, cls, ref, output) {
    const paths = known ?? new Set();
    const line = h('span', `${cls}-line`);
    const code = (q) => line.append(codeEl(repoUrl, q, paths, `${cls}-at`, ref).el);
    for (const [i, p] of parts.entries()) {
      if ('code' in p) eachPlace(p.code, code, (q) => line.append(q));
      else if (output) barePaths(p.text, code, (q) => line.append(q));
      else tagged(p.text, i === 0, (t) => barePaths(t, code, (q) => line.append(q)), (c) => line.append(c));
    }
    return line;
  }
  // Where a finding's proof starts: its "Proof:" outside code spans, else -1; label: the "Proof:" and the space after it.
  const PROOF = new RegExp(`${CODE.source}|\\bProof:\\s*`, 'g');
  function proofAt(s) {
    for (const p of s.matchAll(PROOF)) if (p[0][0] !== '`') return { at: p.index, label: p[0] };
    return { at: -1, label: '' };
  }
  // How a case judged flaky in a full test or release suite passed (its record's case: fulljudge(), lib/fulltest.sh):
  // its one rerun. A record saved by an older engine is still read and said as it ran: together: true, it passed when
  // the failed cases ran again together; with more than one run (runs), it passed alone each time.
  const rerunSaid = (c) => (c && c.together === true ? 'passed when the failed cases ran again together'
    : c && Array.isArray(c.runs) && c.runs.length > 1 ? `passed alone ${c.runs.length} of ${c.runs.length} times` : 'passed its one rerun');
  // A finding's place, as a RegExp source: "path:line", "path:line-line", or a file alone, a path whose last part has an
  // extension ("lib/a.sh"). findingOf and app-format.js's HEAD_RE both read it.
  const PLACE = String.raw`\S+?:[0-9]+(?:[–-][0-9]+)?|(?:[A-Za-z0-9_.-]+\/)*[A-Za-z0-9_-][A-Za-z0-9_.-]*\.[A-Za-z0-9]+`;
  const PLACE_AT = new RegExp(String.raw`^(${PLACE})[:,]?\s+(?=\S)`);
  // A place with a line: the review keeps its lines under "file:line" keys only, so a file alone has no "Reviewed lines".
  const LINE_RANGE = /:([0-9]+)(?:[–-]([0-9]+))?$/;
  const lined = (place) => typeof place === 'string' && LINE_RANGE.test(place);
  // Shortens the legacy `no live benefit: ...` paragraph from older snapshots or records to the rule name alone.
  const NO_BENEFIT = 'no live benefit';
  const ruleName = (rule) => (typeof rule === 'string' && rule.startsWith(`${NO_BENEFIT}:`) ? NO_BENEFIT : rule);
  // dwRow: a row of a Done-when item's block, its label bold then its body (dwItems() in board-cards.js; belt-reviews.js).
  // Elapsed wall time, including seconds for long runs and dispatch waits.
  const clockTook = (s) => {
    if (!Number.isFinite(s)) return '—';
    const r = Math.round(s);
    return r < 60 ? `${r} s` : `${Math.floor(r / 60)} min ${r % 60} s`;
  };
  const findingText = { clockTook, FAILLINE, clock, rerunSaid, dwRow: (label, body) => { const r = h('div', 'dw-row'); r.append(h('strong', 'dw-label', label), body); return r; }, findingCounts, sentences, CODE, unpad, firstRaw, pathsIn, ownerRepo, repoOf, fileUrl, lineUrl, BARE, barePaths, linkTo, codeEl, rawButton, eachPlace, fill, proofAt, tagged: (...a) => tagged(...a), PLACE, lined, findingOf, findingChips, findingParts, firstSentence, judgeSorted, judgeWhy, kindWhy, reviewedLines, excerptsAt, splitPart, ruleName, issueLabel, issueHref: (item, repo) => issueHref(item, repo), issueUrl: (u) => issueUrl(u), get KINDS() { return KINDS; } };
  // A review finding: "[P1] path:line The sentence. Proof: why", its place and proof each optional. The marks after the
  // level (m[2]: a "[cleanup]" mark, prompts.sh REVIEWT, and a fix review's ids "[E1]", "[F2]") are read apart so the
  // place after them is still found (as reviewWhy and the Declined panel do); each [E<n>] is a chip (markChips).
  const FINDING = /^\[(P[0-3])\]\s*((?:\[(?:E\d+|F\d+|cleanup|visible-unapproved)\]\s*)*)(.*)$/;
  // A finding the judge declined, as the engine writes it into the review (review.sh): "DECLINED: <finding> (judge: <reason>)".
  const DECLINED = /^DECLINED:\s*(\[P[0-3]\].*?) \(judge: ([\s\S]*)\)\s*$/;
  // A finding the judge found real but not caused by the card's change (review.sh judged()): "OUTSIDE: <finding> (judge:
  // <reason>)". It is filed as a follow-up of the card when the card lands, never declined.
  const OUTSIDE = /^OUTSIDE:\s*(\[P[0-3]\].*?) \(judge: ([\s\S]*)\)\s*$/;
  // A finding the judge sorted as a kind kept off the belt and wrote to its list (review.sh judged()): "SELFHEALS:
  // <finding> (judge: <kind>: <reason>)", the kind self-heals, cleanup or already guarded (the self-heals list) or docs
  // drift (the docs list). No fix round and no follow-up: a batch card, or a docs sweep card, of its area fixes it.
  const SELFHEALS = /^SELFHEALS:\s*(\[P[0-3]\].*?) \(judge: ([\s\S]*)\)\s*$/;
  // The judge's kinds (review.sh HARMRULE), each with its chip's text.
  const KINDS = { harm: 'Harm', 'self-heals': 'Self-heals', cleanup: 'Cleanup', 'already guarded': 'Already guarded', 'docs drift': 'Docs drift' };
  // A SELFHEALS line's kind: its reason's first word or words, self-heals when it names none (a line written before the other kinds).
  const healKind = (heal) => (/^(self-heals|cleanup|already guarded|docs drift):/.exec(heal[2]) || [null, 'self-heals'])[1];
  // A review line's judge mark (findingRows): its SELFHEALS, OUTSIDE or DECLINED match (heal, out, no: the one it has,
  // the others null), that match (judged, null for a line with no mark) and the title of the judge's reason (why).
  function judgedLine(text) {
    const heal = SELFHEALS.exec(text), out = heal ? null : OUTSIDE.exec(text), no = heal || out ? null : DECLINED.exec(text);
    const why = heal ? `Why the judge sorted it as ${healKind(heal)}` : out ? 'Why the judge found it outside the change' : 'Why the judge declined it';
    return { heal, out, no, judged: heal || out || no, why };
  }
  // A review's findings as rows, in their order, each a closed fold (finding-fold). Its summary is one line: the
  // priority chip (P0 and P1 warn, P2 and P3 quiet), a chip of each [E<n>] id after it, the chip of the kind the judge gave it, "Declined", "Outside the
  // change" or the list the judge sent it to (findingChips), the first sentence (cut with an ellipsis when there is
  // more) and the place (path:line) as a link to that line. Opened, it has the labelled parts of findingParts. Code
  // spans and file paths are drawn as fill draws them, linked in the repository repoUrl (none: no links). A line that
  // is not a finding is a row of its whole text.
  // With the card, its repository (repo, the record's name) and the review the findings are from (review, the time of
  // its record), a place with a line (lined()) has a closed "Reviewed lines" toggle under it: opened, it shows the lines the place cites as
  // that review read them (reviewedLines). filed: the follow-up of each finding the judge found outside the change, a
  // Map from the finding (as the card's filed line has it) to its issue number or follow-up card id; a finding it does
  // not hold is still to be filed. judge: the review's judge as the snapshot gives it (rows.jq): each finding of its
  // kinds (one it accepted or found outside the change, with its kind: KINDS) has a chip of that kind, and
  // an accepted one the judge's reason as well (an outside one has its reason in its line).
  function findingRows(folded, repoUrl, card, repo, review, filed, judge) {
    const list = h('ol', 'output-findings');
    const known = new Set(folded.flatMap((x) => pathsIn(x.text)));
    const lines = [card, repo, review].every((s) => typeof s === 'string' && s) ? reviewedLines(repo, card, review) : null;
    // The filed findings folded as the review's lines are, so a worktree path in one reads as in the row.
    const ups = new Map(filed instanceof Map ? Array.from(filed, ([f, n]) => [foldLines(f, card)[0].text, n]) : []);
    const kinds = (o) => new Map((judge && Array.isArray(judge.kinds) ? judge.kinds : [])
      .filter((x) => x && typeof x.finding === 'string' && x.finding.trim() && Object.hasOwn(KINDS, x.effect) && (x.outside === true) === o)
      .map((x) => [foldLines(x.finding.trim(), card)[0].text, x]));
    const accepted = kinds(false), outside = kinds(true);
    folded.forEach((x) => {
      if (!x.text.trim()) return;
      const { mark, m, at, sentence, proof } = findingOf(x.text), { out, no, judged } = mark, row = h('li', 'output-finding'), times = x.n > 1 ? ` ×${x.n}` : '';
      if (!m) { row.append(h('p', 'finding-text', x.text + times)); list.append(row); return; }
      const kind = judged ? (out ? outside.get(out[1].trim()) : null) : accepted.get(x.text.trim());
      const fold = h('details', 'finding-fold'), head = h('summary', 'finding-head');
      head.append(...findingChips(m[1], m[2], mark, kind), firstSentence(sentence, times, repoUrl, known));
      if (at) { const place = h('span', 'finding-at'); place.append(codeEl(repoUrl, at[1], known, 'finding-at-link').el); head.append(place); }
      fold.append(head, findingParts({ sentence, times, at: at && at[1], lines, proof, mark, kind, ups }, repoUrl, known));
      row.append(fold);
      if (no) row.classList.add('is-declined');
      list.append(row);
    });
    return list;
  }
  // A review line as findingRows reads it: its judge mark (judgedLine), FINDING match m (null: not a finding), place at, sentence and proof.
  function findingOf(text) {
    const mark = judgedLine(text), m = FINDING.exec(mark.judged ? mark.judged[1] : text), at = m && PLACE_AT.exec(m[3]);
    const rest = m ? m[3].slice(at ? at[0].length : 0) : '', { at: cut, label } = proofAt(rest);
    return { mark, m, at, sentence: (cut < 0 ? rest : rest.slice(0, cut)).trim(), proof: cut < 0 ? '' : rest.slice(cut + label.length).trim() };
  }
  // A finding's first sentence for its summary (findingRows), with "…" when the sentence has more after it, and its
  // count (times, " ×N" for a line said N times in a row).
  function firstSentence(sentence, times, repoUrl, known) {
    const all = sentences(sentence).filter((p) => p.length), one = all.length ? all[0].slice() : [];
    const last = one[one.length - 1];
    if (all.length > 1 && last && 'text' in last) one[one.length - 1] = { text: last.text.trimEnd() };
    const el = sentenceEl(one, repoUrl, known, 'finding');
    el.className = 'finding-text';
    if (all.length > 1) el.append('…');
    if (times) el.append(times);
    return el;
  }
  // A proof's "At <path>:<line>: `<code>`" parts (prompts.sh REVIEWT), each {at, code}, and the proof without them (said).
  const ATCODE = /\bAt ((?:[A-Za-z0-9_.~-]+\/)*[A-Za-z0-9_.~-]+:\d+(?:[-–]\d+)?): (`+)(?!`)([\s\S]*?[^`])\2(?!`)\s*/g;
  function proofParts(proof) {
    const code = Array.from(proof.matchAll(ATCODE), (c) => ({ at: c[1], code: unpad(c[3]) }));
    return { said: proof.replace(ATCODE, '').trim(), code };
  }
  // An opened finding's labelled parts (findingRows), in this order: Finding (the whole sentence), Where (the place, and
  // its "Reviewed lines" toggle when the place has a line), Proof (one list item a sentence), Code (each At part's place, and its code as a block
  // of its own) and Judge's reason (how the judge sorted it, then its words: judgeWhy). A part with nothing to say is
  // not drawn: no place, no Where; no proof, no Proof and no Code.
  function findingParts(f, repoUrl, known) {
    const box = h('div', 'finding-parts');
    const part = (name, ...value) => labelledPart(box, name, ...value);
    part('Finding', fill(h('strong', 'finding-claim'), f.sentence, repoUrl, known, 'finding'), ...(f.times ? [f.times] : []));
    if (f.at) part('Where', codeEl(repoUrl, f.at, known, 'finding-at-link').el, ...(f.lines && lined(f.at) ? [f.lines(f.at)] : []));
    const { said, code } = proofParts(f.proof);
    if (said) {
      const ul = h('ul', 'finding-proof-text');
      ul.append(...Array.from(fill(h('div'), said, repoUrl, known, 'finding').children).map((s) => { const li = h('li'); li.append(s); return li; }));
      part('Proof', ul);
    }
    if (code.length) part('Code', ...code.map((c) => {
      const block = h('div', 'finding-code-block');
      block.append(codeEl(repoUrl, c.at, known, 'finding-at-link').el, h('code', 'finding-code', c.code));
      return block;
    }));
    const sorted = judgeSorted(f.mark, f.kind, f.ups, repoUrl);
    const why = f.mark.judged ? judgeWhy(f.mark.why, f.mark.judged[2], repoUrl, known) : kindWhy(f.kind, repoUrl, known);
    if (sorted || why) part("Judge's reason", ...(sorted ? [sorted] : []), ...(why ? [why] : []));
    return box;
  }
  // A labelled part, added to box (a div.finding-parts): its label name, then its value, two columns off a phone and
  // the label over the value on one (ct-panels.css). Used by findingParts and by the lint and test rows (app-steps.js).
  function labelledPart(box, name, ...value) {
    const p = h('div', 'finding-part'), v = h('div', 'finding-part-value');
    p.dataset.part = name;
    v.append(...value);
    p.append(h('span', 'finding-part-label', name), v);
    box.append(p);
    return p;
  }
  // A finding's chips before its sentence (findingRows): its priority (P0 and P1 warn, P2 and P3 quiet), each [E<n>] of
  // its marks (markChips), the kind the judge gave it, if any (KINDS), and how the judge sorted it (mark, judgedLine's):
  // "Declined", "Outside the change", or "Self-heals list" or "Docs list" for one it wrote to that list.
  function findingChips(p, marks, { heal, no, out }, kind) {
    const sort = heal ? (healKind(heal) === 'docs drift' ? 'Docs list' : 'Self-heals list') : no ? 'Declined' : out ? 'Outside the change' : '';
    return [levelChip(p), ...markChips(marks), ...(kind ? [chip(KINDS[kind.effect], 'quiet')] : []), ...(sort ? [chip(sort, 'quiet')] : [])];
  }
  // The judge's reason for the kind it gave a finding with no judge mark in its line (findingRows), or null when the
  // judge gave it no kind or no reason.
  function kindWhy(kind, repoUrl, known) {
    if (!kind || typeof kind.reason !== 'string' || !kind.reason.trim()) return null;
    return judgeWhy(`Why the judge sorted it as ${kind.effect}`, kind.reason, repoUrl, known);
  }
  // How the judge sorted a finding, one line (findingParts), or null when it did not: declined (no); sent to the
  // self-heals or docs list (heal); found outside the change (out), "filed as a follow-up" and its follow-up (from ups:
  // an issue number, linked, or a card id, a card's chip as the Board names a card: named(), parts/app-facts.js), or "to be filed as a follow-up" while ups holds none for it; accepted with
  // a kind (kind).
  function judgeSorted({ heal, no, out }, kind, ups, repoUrl) {
    const p = h('p', 'finding-sorted');
    if (no) p.append('The judge declined it.');
    else if (heal) p.append(`The judge sent it to the ${healKind(heal) === 'docs drift' ? 'docs' : 'self-heals'} list.`);
    else if (out) {
      const up = ups.get(out[1]);
      if (up === undefined) p.append('The judge found it outside the change. To be filed as a follow-up.');
      else p.append('The judge found it outside the change. Filed as a follow-up: ', typeof up === 'number' ? issueLink({ issue: up, url: repoUrl ? `${repoUrl}/issues/${up}` : null }) : findingText.named('card', String(up)));
    } else if (kind) p.append(`The judge accepted it as ${kind.effect}.`);
    else return null;
    return p;
  }
  // The judge's reason under a finding (findingRows), in its own block as the Declined panel draws it (panels/declined.js).
  function judgeWhy(label, reason, repoUrl, known) {
    const box = h('div', 'reason why-block');
    box.dataset.by = 'judge';
    box.append(h('strong', 'why-label', label), fill(h('div', 'why-text'), reason.trim(), repoUrl, known, 'why'));
    return box;
  }
  function excerptsAt(all, place, review) {
    const norm = (s) => s.replace(/^\.\//, '').replace('–', '-');
    const at = norm(place);
    const matches = all.filter(e => typeof e?.at === 'string' && Array.isArray(e.lines) &&
      (norm(e.at) === at || (!lined(at) && norm(e.at).startsWith(at + ':'))));
    // A file or test tag without a review time uses the last review that cited it.
    const time = review ?? matches.at(-1)?.review;
    return matches.filter(e => e.review === time);
  }
  // The "Reviewed lines" toggles of one card's findings (findingRows): a function that makes the toggle of a place
  // (`path:line` or `path:a-b`, as the finding writes it). The lines are not in the snapshot: each review kept them from
  // the tree it read (its excerpts), so they stay after the card's worktree is gone, where main may hold other code.
  // They are read from the page server (GET excerpts: `conveyor.sh history excerpts <card>` on the build machine) when
  // the first toggle is opened, once for all the toggles of the box; one that did not come is read again at the next
  // open. A place shows the lines that its own review (review: the time of the review's record, which each excerpt
  // carries) kept for it, never a later or earlier review's of the same place, each excerpt with its side (the change's,
  // main's for lines the change deleted, or the one before a fix round for lines that fix deleted) and each line with
  // its number.
  function reviewedLines(repo, card, review) {
    let ask = null;
    const read = () => {
      if (!ask) {
        ask = window.fetch(`excerpts?repo=${encodeURIComponent(repo)}&card=${encodeURIComponent(card)}`)
          .then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
          .then((x) => (x && typeof x === 'object' && Array.isArray(x.excerpts) ? x.excerpts : Promise.reject(new Error('the answer did not read'))));
        ask.catch(() => { ask = null; });
      }
      return ask;
    };
    return (place) => {
      const det = h('details', 'finding-lines'), body = h('div', 'finding-lines-body');
      det.append(h('summary', 'finding-lines-label', 'Reviewed lines'), body);
      det.addEventListener('toggle', () => {
        if (!det.open || body.dataset.state === 'busy' || body.dataset.state === 'read') return;
        body.dataset.state = 'busy';
        body.replaceChildren(h('p', 'finding-lines-note', 'Reading the reviewed lines…'));
        read().then((all) => {
          const xs = excerptsAt(all, place, review);
          body.dataset.state = 'read';
          if (!xs.length) { body.replaceChildren(h('p', 'finding-lines-note', 'The review kept no lines for this place.')); return; }
          body.replaceChildren(...xs.flatMap((x) => {
            const from = num(x.from) ? x.from : 1, pre = h('code', 'finding-lines-text');
            const range = LINE_RANGE.exec(x.at);
            x.lines.forEach((l, i) => {
              if (i) pre.append('\n');
              const n = from + i;
              const cited = range && n >= Number(range[1]) && n <= Number(range[2] || range[1]);
              const row = h('span', cited ? 'finding-source is-cited' : 'finding-source');
              row.append(h('span', 'finding-lines-n', String(n)), ` ${typeof l === 'string' ? l : ''}`);
              pre.append(row);
            });
            const side = x.side === 'old' ? "Main's side: lines the change deleted" : x.side === 'fix' ? 'Before the fix: lines the fix deleted' : "The change's side";
            return [h('p', 'finding-lines-note', side), pre];
          }));
        }, (e) => {
          body.dataset.state = 'failed';
          body.replaceChildren(h('p', 'finding-lines-note', `The reviewed lines did not come: ${e && e.message ? e.message : 'no answer'}`));
        });
      });
      return det;
    };
  }
  // The box det that output() gives back, with the scroll of the box it is drawn over (was) and a text selection in it.
  function keptOutput(det, was) {
    const from = was && was.querySelector('ol.output-rows'), pre = det.querySelector('ol.output-rows');
    if (!from || !pre) return det;
    const top = from.scrollTop, left = from.scrollLeft;
    // Each caller takes the box out of the page and puts it back, and that ends a text selection in it. A selection
    // in the box that is kept is read now, while it is there, and made again after the redraw with its same nodes.
    const sel = window.getSelection ? window.getSelection() : null;
    const mark = det === was && sel && sel.rangeCount && det.contains(sel.anchorNode) && det.contains(sel.focusNode)
      ? [sel.anchorNode, sel.anchorOffset, sel.focusNode, sel.focusOffset] : null;
    // A node taken out of the page and put back loses its scroll in a browser: it is put back after the redraw.
    window.queueMicrotask(() => {
      if (!pre.isConnected) return;
      pre.scrollTop = top;
      pre.scrollLeft = left;
      if (mark) sel.setBaseAndExtent(...mark);
    });
    return det;
  }
  // The lines of an output tail, each {text, n}: a path to the card's own folder is cut to ".", and equal lines one
  // after another are one line with their count n.
  function foldLines(tail, card) {
    const lines = tail.replace(/\s+$/, '').split('\n');
    const id = typeof card === 'string' && card ? card.replace(/[.*+?^${}()|[\]\\]/g, '\\$&') : null;
    // A quoted path runs back to its quote, spaces and all; an unquoted one back to the / or ~ it starts with, so what
    // stands before it ("ERROR:", "PATH=/bin:") stays. An unquoted path does not start inside a word or a path. A URL
    // (a protocol-relative //host one too, quoted or not) is matched first and kept whole to the next space, quotes and
    // all, so https://example.com/?path='/one/<card>/log' stays as it is.
    const prefix = id ? new RegExp(`((?:[A-Za-z][\\w+.-]*:|(?<![\\w/.~-]))//\\S*)|(['"\`])(?:~|/(?!/))[^'"\`\\n]*?/${id}(?=/|['"\`])|(?<![\\w/.~-])(?:~|/(?!/))[^\\s'"\`:]*?/${id}(?=/|$|[\\s'"\`:,;)])`, 'g') : null;
    const folded = [];
    for (const raw of lines) {
      const text = prefix ? raw.replace(prefix, (m, url, q) => (url ? m : `${q || ''}.`)) : raw, last = folded[folded.length - 1];
      if (last && last.text === text) last.n += 1;
      else folded.push({ text, n: 1 });
    }
    return folded;
  }
  const shownLine = (x) => (x.n > 1 ? `${x.text} ×${x.n}` : x.text);
  // The output box's list of its failure lines, above the output; none for no failure line.
  function outputFails(det, fails) {
    if (!fails.length) return;
    const top = h('div', 'output-fails'), list = h('ul', null);
    list.append(...fails.map((x) => h('li', null, shownLine(x))));
    top.append(h('p', 'output-count', `${fails.length} ${fails.length === 1 ? 'failure' : 'failures'}`), list);
    det.append(top);
  }
  // The Copy of a text drawn as rows (its raw text's only way out): puts text (a string, or a function that gives it at the press) on the clipboard, says
  // if it did in the note beside the button clicked: patch or put() can keep an older button and note and carry the new
  // button's handlers to it (carry(), app-parts.js), so the note is found from the button clicked. label: its words.
  function copyActs(text, label) {
    const acts = h('div', 'output-acts'), copy = h('button', 'btn btn-quiet output-copy', label), note = h('span', 'output-note');
    copy.type = 'button';
    note.setAttribute('aria-live', 'polite');
    copy.onclick = (e) => {
      const shown = e.currentTarget.parentNode, said = (shown && shown.querySelector('.output-note')) || note, s = typeof text === 'function' ? text() : text, clip = window.navigator.clipboard;
      (clip && clip.writeText ? clip.writeText(s) : Promise.reject(new Error('no clipboard')))
        .then(() => { said.textContent = 'Copied.'; }, () => { said.textContent = 'Not copied: the browser gave no clipboard.'; });
    };
    acts.append(copy, note);
    return acts;
  }
  function pendingWakes(lines) {
    return lines.filter((line) => !line.startsWith('Keepalive:'));
  }
  function deliveryStatus(d, waiting) {
    if (!d || d.monitoring === 'off') return null;
    const n = waiting?.length ?? (d.pendingSummary ? pendingWakes(d.pendingSummary).length : d.pendingCount);
    const stopped = d.monitoring === 'expired';
    const missing = d.delivery === 'missing';
    const count = n + (n === 1 ? ' wake' : ' wakes');
    const label = stopped ? 'Monitoring stopped' + (n ? ' · ' + count + ' saved' : '')
      : !missing ? 'Watching' : n ? count + ' waiting' : 'Watching · Chat disconnected';
    return { label, warn: stopped || missing };
  }
  function wakeList(waiting) {
    const ul = h('ul', 'foreman-waiting'), seen = new Map();
    waiting.forEach((t) => {
      const li = fill(h('li'), String(t), null, new Set(), 'waiting'), n = seen.get(t) || 0;
      seen.set(t, n + 1);
      li.dataset.key = n ? `wait:${t}#${n}` : `wait:${t}`;
      ul.append(li);
    });
    return ul;
  }
  function readingCutoff(iso) {
    const t = parse(iso);
    return t === null ? null : t + 15 * 60 * 1000;
  }
  function oldReading(iso) {
    const cutoff = readingCutoff(iso);
    return cutoff !== null && now() > cutoff;
  }
  function limitAge(limit) {
    const { readAt, state, error } = limit;
    const cutoff = readingCutoff(readAt);
    const keepVisible = state === 'stale-held' || state === 'stale' || Boolean(error);
    if (cutoff === null && !keepVisible && !error) return null;
    const age = h('span', 'board-from', 'Old reading');
    if (cutoff !== null) {
      const elapsed = since(readAt, ' ago');
      if (!keepVisible) {
        // The same snapshot can stay on screen past the cutoff. Let the clock reveal the label in place.
        elapsed.dataset.showParentAfter = cutoff;
        age.hidden = now() <= cutoff;
      }
      age.append(' · ', elapsed);
    }
    if (state === 'backoff') age.append(' · waiting to read again');
    if (state === 'stale-held') age.append(' · paused at the limit');
    if (error) age.append(' · ', error);
    return age;
  }
  Object.assign(findingText, { cap, pendingWakes, deliveryStatus, wakeList, oldReading, limitAge });
  // A raw text (an issue's section, the line a dependency was read from) in a box of cls: one row a line that has
  // text, its code spans and file paths with a line (path:line) drawn as a finding's (fill), then Copy (copyActs, with
  // label) for the text as is.
  function textRows(text, cls, label) {
    const box = h('div', cls), list = h('ul', 'text-rows'), lines = String(text).split('\n').filter((x) => x.trim());
    (lines.length ? lines : ['No text.']).forEach((x) => list.append(fill(h('li', 'text-row'), x, null, new Set(), 'text-row')));
    box.append(list, copyActs(String(text), label));
    return box;
  }
  // repoUrl: the card's repository on GitHub (repoOf), in which a review finding's file paths link to their lines; none,
  // and they are code with no link. repo: the card's record (its repo), whose findings' places open the lines the review
  // read (findingRows) in the review whose record has the time reviewAt; none, and they do not.
  function output(tail, card, label, was, repoUrl, repo, reviewAt) {
    if (typeof tail !== 'string' || !tail.trim()) return null;
    const same = JSON.stringify([tail, typeof card === 'string' ? card : '', label || '']);
    if (was && was.outputText === same) return keptOutput(was, was);
    const folded = foldLines(tail, card);
    const review = folded.some((x) => FINDING.test(x.text));
    const det = h('details', 'output'), fails = review || folded.length < 2 ? [] : folded.filter((x) => FAILLINE.test(x.text));
    det.append(h('summary', null, label || 'Show output'));
    det.dataset.card = typeof card === 'string' ? card : '';
    det.open = Boolean(was && was.open && was.dataset.card === det.dataset.card);
    outputFails(det, fails);
    // No raw text block: a review is its findings' rows, another output one row a line (outputLine); Copy the raw
    // text gives the text.
    const rows = review ? findingRows(folded, repoUrl, card, repo, reviewAt) : h('ol', 'output-rows');
    if (!review) folded.forEach((x) => rows.append(outputLine(x)));
    det.append(rows, rawButton(folded.map(shownLine).join('\n'), OUT_COPY, 'output-copy'));
    det.outputText = same;
    return keptOutput(det, was);
  }
  // A quoted command in an output line, as Python's subprocess error writes it: "Command 'git push' returned non-zero
  // exit status 1." (its text runs to the last quote before a space, a stop or the end, so a quoted list stays whole).
  const COMMAND = /\bCommand '(.+)'(?=[\s.,:;]|$)/;
  // A label and its value: "<label>: <text>", the label under 40 characters with no colon in it, so a path:line or a URL is no label.
  const LABEL = /^([^\s:][^:]{0,38}):\s+(\S.*)$/;
  // One output line as a row (output): a line with a quoted command is its other words, then the labelled part
  // Command with the command as a code block; a "<label>: <text>" line is that label and its value (labelledPart); any
  // other line is a list item of its text. Code spans and file paths with a line (path:line; a path with no line stays
  // text) are drawn as a finding's (fill, with no links: a log names no lines of the repository). data-line is the
  // line as Copy the raw text gives it.
  function outputLine(x) {
    const li = h('li', FAILLINE.test(x.text) ? 'output-line is-fail' : 'output-line');
    const text = (el, s) => fill(el, s, null, new Set(), 'output-rows');
    const cmd = COMMAND.exec(x.text), lab = cmd ? null : LABEL.exec(x.text);
    li.dataset.line = shownLine(x);
    if (cmd) {
      const rest = `${x.text.slice(0, cmd.index)} ${x.text.slice(cmd.index + cmd[0].length)}`.replace(/\s+/g, ' ').trim();
      if (rest) li.append(text(h('span', 'output-said'), rest));
      const box = h('div', 'finding-parts output-parts');
      labelledPart(box, 'Command', h('code', 'finding-code', cmd[1]));
      li.append(box);
    } else if (lab) {
      const box = h('div', 'finding-parts output-parts');
      labelledPart(box, lab[1], text(h('span', 'output-value'), lab[2]));
      li.append(box);
    } else text(li, x.text);
    if (x.n > 1) li.append(h('span', 'output-times', ` ×${x.n}`));
    return li;
  }
  // A review's findings as one list of rows, accepted and declined alike (findingRows), for a review step of "Every
  // step" (its raw text then has only a copy button: rawCopy); null when the output holds no finding. was: the list this one replaces in a
  // redraw: the same output, with the same follow-ups filed (filed, as findingRows takes it) and the same judge's record
  // (judge, as findingRows takes it), keeps it, so its open toggles stay open. The same output with another filing or
  // judge's record draws the list again (its chips and judge's reasons change), and each finding fold and Reviewed
  // lines fold the owner opened in was is open in the new one: the same text gives the same rows in the same order.
  function reviewList(tail, card, was, repoUrl, repo, reviewAt, filed, judge) {
    if (typeof tail !== 'string' || !tail.trim()) return null;
    const ups = JSON.stringify(filed instanceof Map ? Array.from(filed) : []), judged = JSON.stringify(judge ?? null);
    if (was && was.dataset.text === tail && was.dataset.card === String(card) && was.dataset.filed === ups && was.dataset.judge === judged) return was;
    const folded = foldLines(tail, card);
    if (!folded.some((x) => FINDING.test(x.text) || DECLINED.test(x.text) || OUTSIDE.test(x.text) || SELFHEALS.test(x.text))) return null;
    const list = findingRows(folded, repoUrl, card, repo, reviewAt, filed, judge);
    list.classList.add('review-findings');
    if (was && was.dataset.text === tail && was.dataset.card === String(card)) {
      ['details.finding-fold', 'details.finding-lines'].forEach((sel) => {
        const old = was.querySelectorAll(sel), now = list.querySelectorAll(sel);
        if (old.length === now.length) now.forEach((x, i) => { if (old[i].open) x.open = true; });
      });
    }
    list.dataset.text = tail;
    list.dataset.filed = ups;
    list.dataset.judge = judged;
    list.dataset.card = String(card);
    return list;
  }
  // A review step's one closed fold under its row ("Every step"): its summary is the review's line (line, the p.tl-review
  // of its verdict, counts and judge, its nodes moved in), and opened it holds parts (the step's reviewList and its
  // rawCopy). mine: the timeline this one is drawn over: the fold of the same step (step) there that the owner opened
  // stays open.
  function reviewFold(line, parts, mine, step) {
    const det = h('details', 'tl-review-fold'), sum = h('summary', 'tl-review');
    sum.append(...Array.from(line.childNodes));
    if (!sum.childNodes.length) sum.append('Findings');
    det.dataset.step = step;
    const old = mine ? Array.from(mine.querySelectorAll('details.tl-review-fold')).find((x) => x.dataset.step === step) : null;
    det.open = Boolean(old && old.open);
    det.append(sum, ...parts);
    return det;
  }
  // In place of a review's "Show output", whose findings are the rows above it: a line that says so, and the button
  // "Copy the raw review text", which copies the text output() holds for it (tail as foldLines folds it for the card,
  // each line as Copy the raw text gives it). null when there is no output.
  const RAW_COPY = 'Copy the raw review text', OUT_COPY = 'Copy the raw text';
  function rawCopy(tail, card) {
    if (typeof tail !== 'string' || !tail.trim()) return null;
    const box = h('div', 'review-raw');
    box.append(h('p', 'review-raw-note', 'Each finding of this review is a row above.'), rawButton(foldLines(tail, card).map(shownLine).join('\n'), RAW_COPY, 'review-copy'));
    return box;
  }
  // A button of class cls with the words label that puts text on the clipboard as plain text (rawCopy, output). It
  // reads "Copied" for 2 seconds, then label again, and says so when the browser gives no clipboard or refuses the copy.
  function rawButton(text, label, cls) {
    const copy = h('button', `btn btn-quiet ${cls}`, label);
    let timer = null;
    copy.type = 'button';
    copy.setAttribute('aria-live', 'polite');
    const none = () => { window.clearTimeout(timer); copy.textContent = 'Copy is not available in this browser'; };
    copy.addEventListener('click', () => {
      const clip = window.navigator.clipboard;
      if (!clip || typeof clip.writeText !== 'function') { none(); return; }
      Promise.resolve().then(() => clip.writeText(typeof text === 'function' ? text() : text)).then(() => {
        copy.textContent = 'Copied';
        window.clearTimeout(timer);
        timer = window.setTimeout(() => { copy.textContent = label; }, 2000);
      }, none);
    });
    return copy;
  }
  const sinceCache = new WeakMap();
  // Parsed ms for a time[data-since] element, cached against its current data-since string so 1 Hz ticks skip Date.parse.
  function sinceMs(el) {
    const raw = el.dataset.since;
    const hit = sinceCache.get(el);
    if (hit && hit.raw === raw) return hit.ms;
    const ms = Date.parse(raw);
    sinceCache.set(el, { raw, ms });
    return ms;
  }
  // A time that keeps counting between refreshes: the ticker rewrites its text, so no panel is redrawn for it.
  // offset (seconds) is added: a card's overall time is the earlier cards' seconds and the time since its pick-up.
  function since(iso, suffix, offset) {
    const el = h('time', 'since');
    const t = parse(iso);
    if (t === null) { el.textContent = 'time not read'; return el; }
    const off = num(offset) ? offset : 0;
    el.dateTime = iso; el.dataset.since = iso; el.dataset.suffix = suffix || '';
    if (off) el.dataset.offset = String(off);
    sinceCache.set(el, { raw: iso, ms: t });
    el.textContent = ago(now() - t + off * 1000) + (suffix || '');
    el.title = stamp(t, { date: true, seconds: true }); el.dataset.form = form();
    return el;
  }
  // A row kept through a redraw (list()) keeps the tooltip each of its times was given when it was made: one given in
  // another Time or Date is written again in place, so the row keeps its typed text and its open details.
  function retitle(root) {
    const f = form();
    root.querySelectorAll('time[data-since]').forEach((el) => {
      if (el.dataset.form !== f) { el.title = stamp(sinceMs(el), { date: true, seconds: true }); el.dataset.form = f; }
    });
    // A kept "Every step" (Needs you's) has clock times in its steps' tips, its line and its earlier attempts' lines:
    // one drawn in another Time or Date is drawn again from its own data, and keeps what was open in it.
    root.querySelectorAll('details.track-detail:not(.tl-earlier)').forEach((det) => {
      if (det.dataset.form !== f && det.redraw) det.replaceWith(det.redraw());
    });
  }
  // An issue a Depends on: line names: #N in this project, or "owner/repo#N" (a string) in another repository.
  function depRef(n) { return typeof n === 'string' ? n : `#${n}`; }
  // splitPart(): a split part's name, the engine's label "Split part of #<n>" (Needs you's and issueLink()'s one test). issueLabel(): a card's label, by its issue; one of issue 0 by its snapshot name ("Main is red (<commit>)"), a split part's with " (<n> of <of>)" when its row has part: {n, of}, 1 <= n <= of. issueLink(): that label, a drawer button for a local project's #N issue, else a link to the issue when it has one.
  function splitPart(name) { return typeof name === 'string' && /^Split part of #[1-9][0-9]*$/.test(name); }
  function issueLabel(item) {
    const n = item && item.issue, k = item && typeof item.issueKey === 'string' && item.issueKey ? item.issueKey : '';
    const p = item && item.part, at = p && Number.isInteger(p.n) && Number.isInteger(p.of) && p.n >= 1 && p.n <= p.of && splitPart(item.name) ? ` (${p.n} of ${p.of})` : '';
    return item && typeof item.name === 'string' && item.name ? item.name + at : k ? k : typeof n === 'number' && n > 0 ? `#${n}` : 'branch';
  }
  // An https:// issue URL on a valid DNS host from any tracker (GitHub, GHES, GitLab /-/issues/, Linear, Azure DevOps); never http://, userinfo, ports, invalid hosts, empty path segments, or non-https schemes.
  const trackerUrl = (port) => new RegExp(`^https://(${GH_HOST})${port}/[^/\\s?#]+(?:/[^/\\s?#]+)*(?:[?#][^\\s]*)?$`);
  // TRACKER_LINK also takes a port: only for issueUrl, the link that the project's own tracker gave (a Jira Server can have one).
  const TRACKER_URL = trackerUrl(''), TRACKER_LINK = trackerUrl('(?::[1-9][0-9]{0,4})?');
  const issueUrl = (u) => Boolean(ghMatch(TRACKER_URL, u)); // also app-facts.js issueRef
  function issueHref(item, repo) {
    if (!item) return undefined;
    if (Object.prototype.hasOwnProperty.call(item, 'issueUrl')) return ghMatch(TRACKER_LINK, item.issueUrl) ? item.issueUrl : undefined;
    if (issueUrl(item.url)) return item.url;
    return repo && Number.isInteger(item.issue) && item.issue > 0 ? `${repo}/issues/${item.issue}` : undefined;
  }
  function issueLink(item, repo) {
    const itemRepo = (item && typeof item.repo === 'string' && item.repo) || (typeof repo === 'string' && repo) || '';
    const num = item && Number.isInteger(item.issue) && item.issue > 0 ? item.issue : null;
    if (num !== null && itemRepo && window.DASH_LOCAL_ISSUES && window.DASH_LOCAL_ISSUES.isLocal(itemRepo)) {
      const b = h('button', 'issue local-issue-link', issueLabel(item));
      b.type = 'button';
      b.dataset.act = 'local-issue-open';
      b.dataset.repo = itemRepo;
      b.dataset.issue = String(num);
      b.addEventListener('click', (e) => window.DASH_LOCAL_ISSUES.openIssue(itemRepo, num, e.currentTarget));
      return b;
    }
    const href = issueHref(item, repo);
    if (!item || !href) return h('span', 'issue', issueLabel(item));
    const a = h('a', 'issue', issueLabel(item)); a.href = href; a.target = '_blank'; a.rel = 'noopener noreferrer'; return a;
  }
  // Reuses the node of every item that is still there (by key), so a row keeps its focus, its typed text and the
  // position its marker moves from; new rows come in with the `enter` motion once the list has been filled once.
  // The rows that left go first, and the row that holds the focus never moves (a node moved is blurred): the others
  // are placed before and after it. A help line among the rows stays (helpLine).
  function list(parent, items, keyOf, make, update) {
    const kids = Array.from(parent.children).filter((n) => !helpLine(n));
    const a = document.activeElement;
    const old = new Map(); for (const n of kids) if (!old.has(n.dataset.key) || (a && n.contains(a))) old.set(n.dataset.key, n);
    const added = [], seen = new Set(), nodes = [];
    for (const item of items) {
      const key = String(keyOf(item));
      if (seen.has(key)) continue;
      seen.add(key);
      let node = old.get(key);
      if (!node) {
        node = make(item); node.dataset.key = key; added.push(node);
        if (parent.dataset.filled) node.classList.add('enter');
      }
      if (update) update(node, item);
      nodes.push(node);
    }
    const used = new Set(nodes); kids.forEach((n) => { if (!used.has(n)) n.remove(); });
    const f = a ? nodes.findIndex((n) => n.parentNode === parent && n.contains(a)) : -1;
    let at = parent.firstChild; const next = (n) => { let x = n; while (x && helpLine(x)) x = x.nextSibling; return x; };  // own node from n
    if (f < 0) nodes.forEach((node) => { at = next(at); if (at === node) at = node.nextSibling; else parent.insertBefore(node, at); });
    else {
      for (let i = f + 1; i < nodes.length; i += 1) { const at = next(nodes[i - 1].nextSibling); if (at !== nodes[i]) parent.insertBefore(nodes[i], at); }
      for (let i = f - 1; i >= 0; i -= 1) if (next(nodes[i].nextSibling) !== nodes[i + 1]) parent.insertBefore(nodes[i], nodes[i + 1]);
    }
    nodes.forEach((n) => { if (!added.includes(n)) toggle(n, 'enter', false); });  // a moved row would run it from blank (#2012)
    setData(parent, 'filled', '1');
    return added;
  }
  // A class a panel's refresh changes on a node it keeps with (ctx.toggle), written only when it differs: on when on is
  // true, else off. The other setters of a refresh (ctx.setText, ctx.setAttr and the rest) are in parts/app-parts.js.
  function toggle(node, cls, on) { if (node.classList.contains(cls) !== Boolean(on)) node.classList.toggle(cls, Boolean(on)); }
  // ---- what the owner set that a reload keeps: list lengths, Needs-you drafts, the Board filter ----
  // Kept in sessionStorage (this tab only, until it closes), read once at start: a page that reloads itself on a new
  // view (newView) shows them again. One entry, {"<kind>\n<scope>\n<name>": value}: the kind and scope before the name
  // keep a name such as __proto__ an own key. A browser whose storage throws keeps them for the page's life only.
  // The entry is {login, items}: login is the login mark (localStorage, shared by every tab) when it was written. Each
  // sign-in (login.js) sets a new mark, so an entry another user's login made old, in this tab or another, is not
  // read; nor is any entry when the mark cannot be read, as then a new login cannot be seen.
  const KEPT_KEY = 'conveyor-board-kept', LOGIN_KEY = 'conveyor-board-login';
  const keptLogin = (() => { try { return window.localStorage.getItem(LOGIN_KEY) || ''; } catch { return null; } })();
  const kept = (() => {
    try {
      const s = JSON.parse(window.sessionStorage.getItem(KEPT_KEY)), x = s && s.items;
      return keptLogin !== null && s.login === keptLogin && x && typeof x === 'object' && !Array.isArray(x) ? x : {};
    } catch { return {}; }
  })();
  // A list's length and the Board filter are kept by the project the panel shows (scope): a panel of every project's
  // rows (projects: true) by the machine head's filter, else '' for every project; the Board and the Rules, which show
  // one project at a time, by that project. keptScope(mod) is it; a draft names its record, so has no scope.
  const keptScope = (mod) => projectOnly() || (mod.projects === true ? '' : param('repo') || '');
  const keptName = (kind, scope, name) => `${kind}\n${scope}\n${name}`;
  const keptGet = (kind, scope, name) => { const k = keptName(kind, scope, name); return Object.hasOwn(kept, k) ? kept[k] : undefined; };
  // What the browser stored last (the entry's items): each write is it with one item changed, so an item the browser
  // did not store is never written again with a later one. Bug: a too-large item stayed in each later write, and
  // every later item (a Needs you draft) failed to store with it.
  let stored = { ...kept };
  // keep(kind, scope, name, value): value '' or undefined forgets it. False when the browser did not store it (its
  // storage throws, or is full): the page keeps it for its own life only, and a reload loses it.
  function keep(kind, scope, name, value) {
    const k = keptName(kind, scope, name), items = { ...stored };
    if (value === undefined || value === '') { delete kept[k]; delete items[k]; } else { kept[k] = value; items[k] = value; }
    try {
      window.sessionStorage.setItem(KEPT_KEY, JSON.stringify({ login: keptLogin, items }));
    } catch { return false; }
    stored = items;
    return true;
  }
  // A long list shows its first `size` items (ctx.more: the panel's length unless said; 5 for a panel of length 'all'),
  // then "Show <size> more" and "Show all (N)". The box says how many items the list holds (data-items)
  // and its step (data-step): the panel's foot counts them (clipPlan). show(items)
  // draws the items given; the control returned goes under them (or above them, with a count, for at 'before'). The owner's choice is kept per list (key) through
  // every redraw and a reload (keep, in scope); a list of `size` or fewer has no control. done(kind) runs after a click
  // ('more' or 'all'). After "Show <size> more" the focus goes to the first new row: the item at the old length in the list just above the control (at 'before': it stays on Show more, or goes to the count, with no scroll, when that press drew the last items).
  // A row in a closed group (a <details> the owner left closed) cannot take the focus: that group's heading takes it.
  // A heading among the rows (an li with data-heading) is not an item, so it is not counted as a row. A table just above (or alone in the box above: the Tests table) is the list: its body rows, less one that opens under a row (data-detail).
  // A box at 'before' (data-at) reads its list just below it the same way, so the panel's foot counts its rows once.
  const PAGE = 5;
  const pageOf = (scope, key) => { const v = keptGet('pages', scope, key); return v === 'all' || (Number.isInteger(v) && v > 0) ? v : undefined; };
  const rowsAbove = (box) => {
    const sib = box.dataset.at === 'before' ? 'nextElementSibling' : 'previousElementSibling'; let c = box[sib]; const t = c && (c.matches('table') ? c : c.querySelector(':scope > table'));
    const tables = t ? [t] : [];
    // One pager follows all the project groups, including groups with no filed rows.
    for (let group = c; group?.matches('.sh-ssot-group'); group = group.previousElementSibling) {
      const table = group.querySelector(':scope > .vfy-table > table');
      if (table) tables.unshift(table);
    }
    if (tables.length) return tables.flatMap(table => Array.from(table.tBodies))
      .flatMap(b => Array.from(b.rows)).filter(tr => !tr.hasAttribute('data-detail'));
    while (c && !c.matches('ul, ol') && !c.querySelector('ul, ol')) c = c[sib];
    return c ? Array.from(c.querySelectorAll('li')).filter((li) => !li.hasAttribute('data-heading') && (!li.parentElement.closest('li') || !c.contains(li.parentElement.closest('li')))) : [];
  };
  // The host's refusal of a dependency that would make a cycle (control depends: "#12 depending on #15 would make a
  // dependency cycle (#12, #15): ..."), said as what already waits on what. Any other text is the host's own.
  function refusal(text) {
    const m = /#(\d+) depending on ((?:#\d+(?:, )?)+) would make a dependency cycle \(([^)]*)\)/.exec(String(text));
    if (!m) return text;
    const n = m[1], cycle = m[3].match(/\d+/g) || [], d = (m[2].match(/\d+/g) || []).find((x) => cycle.includes(x));
    if (!d || !cycle.includes(n)) return text;
    const via = cycle.filter((x) => x !== n && x !== d).map((x) => `#${x}`);
    return `#${n} cannot wait on #${d}: #${d} already waits on #${n}${via.length ? ` through ${via.join(', ')}` : ''}.`;
  }
  // Under a "Depends on…" field: each number typed, with its title beside it as it is picked (open: the project's open
  // issues), or why it cannot be one (self: the issue being edited). It follows each keystroke on its own: the field's
  // input paints the list beside it now (its paint), as a refresh that keeps the field and its form (renew in
  // parts/app-parts.js) can put a list drawn anew, with the titles as they are now, beside the field kept.
  function depPicked(field, open, self) {
    const ul = h('ul', 'dep-picked'), by = new Map((Array.isArray(open) ? open : []).filter((x) => x && num(x.issue)).map((x) => [x.issue, x.title]));
    ul.setAttribute('aria-live', 'polite');
    ul.setAttribute('aria-label', 'The issues picked');
    // list.paint(f): the numbers typed in the field f, in the list it is called on, with the titles of this draw. A
    // list kept through a refresh takes the paint of the list drawn anew (renew), so it paints the titles as they are now.
    ul.paint = function paint(f) {
      const ns = Array.from(new Set((f.value.match(/\d+/g) || []).map(Number))).filter((n) => n > 0);
      this.replaceChildren(...ns.map((n) => {
        const li = h('li', null, `#${n} `);
        li.append(n === self ? h('span', 'unknown', 'is this issue itself') : by.has(n) ? h('span', 'dep-picked-title', by.get(n) || 'untitled') : h('span', 'unknown', 'is not an open issue of this project'));
        return li;
      }));
      this.hidden = !ns.length;
    };
    field.addEventListener('input', () => {
      const now = field.parentElement && Array.from(field.parentElement.children).find((x) => x.classList.contains('dep-picked') && x.paint);
      (now || ul).paint(field);
    });
    ul.paint(field);
    return ul;
  }
  // Last, so that every name above is set before app.js reads what this part gives back.
  window.DASH_APP.core((given) => {
    app = given;
    app.bind(bindNames);
    // toggle is given as toggleClass: app.toggle is the layout's (parts/app-layout.js).
    return { keep, PAGE, pageOf, rowsAbove, took, tokCount, tokenSum, cap, since, sinceMs, list, toggleClass: toggle, clock, when, findings, verdictSaid, judged, output, reviewList, copyActs, textRows, reviewFold, rawCopy, rawButton, foldLines, shownLine, FAILLINE,
      codeEl, fill, labelledPart, proofAt, pathsIn, repoOf, dur, modelName, survived, loopEnd, reviewChip, findingText, depRef,
      issueLabel, issueHref, issueLink, keptScope, keptGet, refusal, depPicked, namesKey, retitle };
  });
})();
