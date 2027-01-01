// SPDX-License-Identifier: Apache-2.0
// The Rules tab's Model prices. Part of panels/rules.js, which asks for it by name (DASH_APP.use) and gives it
// what it uses; boot.js loads it before the panels.
(() => {
  'use strict';
  // What this part uses of panels/rules.js, set when rules.js asks for the part (DASH_APP.part, at the end).
  let MODEL, ROLES, PART, S, num, list, ctl, plural, say, run, button, draw, fbClearMatch;

  // Model prices (pricesSection, redesign B, #1886): every model the built-in table or the machine's list prices, one
  // list for every project, from the part's
  // prices: builtIn (the built-in rows), aliases (the built-in aliases: {alias: model}), overrides (the entries in force
  // in this project: prices, name, provider, aliases), machine (the machine's list, when it is not overrides), packs
  // ({project: the entries its own pack has}), packsUnread (why a pack did not read), names (each model's own display name), seen (each model ID this project's steps
  // ran in 30 days, with the model it is priced as) and missing (the models any project ran with no price). Prices are $ per million tokens. Top to bottom: the
  // head line and its chip (each model in use has a price, or how many have none); one tile a seat (Builder, Reviewer,
  // Judge: the model in force, modelSettings), with where its price is from (Built-in, Set here, No price), its input
  // and output price large and its cache prices; Also ran in the last 30 days (a model the steps ran that no seat has,
  // and an ID the steps ran that no model and no alias prices; one only
  // the research lane's sessions ran (lane) is not listed, as the belt never runs it), one line a model; then the other
  // models folded (offered with no price, Claude, OpenAI and Other by family, newest first, then OpenCode), with Find a
  // model and + Add model: the first 8 show, and up to 40 that match what is typed. A line opens on a press. A tile and
  // an open line have the fast mode's line (Edit :fast, Reset :fast), Edit (the display name, other IDs
  // and the four prices, opened in place: Save sends what changed, `prices set`, `name`, `alias`; Cancel drops it;
  // Reset to built-in, `prices clear`, on a price set here) and Remove for an added model; an ID no model prices has
  // This is… (adds it as an alias of the model picked, the likely one picked first) and Add as new model. A model that a
  // project's pack sets, whose price wins there, says "Set in <project>", with the pack's prices and Use the machine's
  // price (packNotes). All the rest reads and changes the machine's list. Every change
  // has Undo, which puts back what it replaced, and shows at once, in each tile of its model, until the next snapshot
  // (priceSaved).
  const PRICE_KEYS = [['input', 'Input'], ['output', 'Output'], ['cacheRead', 'Cache read'], ['cacheWrite', 'Cache write']];
  const RATES = ['input', 'output', 'cacheRead'];
  const FAMILIES = ['fable', 'mythos', 'opus', 'sonnet', 'haiku'];
  const PROVIDERS = [['claude', 'Claude'], ['openai', 'OpenAI'], ['antigravity', 'Antigravity'], ['other', 'Other'], ['opencode', 'OpenCode']];
  const priced = (e) => !!e && RATES.every((k) => num(e[k]) !== null);
  // The price row known() in dashboard_limit_pricing.py finds for model m, from the owner's prices over and the built-in
  // rows built (a Map), or null: the owner's rates, else the built-in row, but not a built-in fast mode of a model the
  // owner prices (use_prices drops it, as that fast mode costs twice the owner's price).
  const priceRowOf = (over, built, m) => (priced(over[m]) ? over[m]
    : m.endsWith(':fast') && priced(over[m.slice(0, -5)]) ? null : built.get(m) || null);
  // A gemini- ID is a model antigravity (agy) runs.
  const providerOf = (m, e) => (e && PROVIDERS.some(([k]) => k === e.provider) ? e.provider : m.startsWith('opencode:') ? 'opencode'
    : /^claude-/.test(m) ? 'claude' : /^gpt-/.test(m) ? 'openai' : /^gemini-/.test(m) ? 'antigravity' : 'other');
  // The machine snapshot has model IDs and efforts, without the CLI.
  window.DASH_APP.modelClass = (id, entry) => {
    const provider = providerOf(id, entry);
    return `cli-${provider === 'openai' ? 'codex' : provider}`;
  };
  // The line a model is a version of (opus, sonnet; sol, astra), and its version as numbers, for newest first.
  const lineOf = (m) => { const x = /^claude-([a-z]+)-/.exec(m) || /^gpt-[\d.]+-([a-z]+)/.exec(m); return x ? x[1] : m; };
  const versionOf = (m) => (/^(?:claude-[a-z]+-|gpt-)([\d.-]+)/.exec(m) || [null, ''])[1].split(/[.-]/).filter(Boolean).map(Number);
  function newer(a, b) { // below 0 when a is newer than b
    const x = versionOf(a), y = versionOf(b);
    for (let i = 0; i < Math.max(x.length, y.length); i += 1) {
      const d = (y[i] === undefined ? -1 : y[i]) - (x[i] === undefined ? -1 : x[i]);
      if (d) return d;
    }
    return a < b ? -1 : a > b ? 1 : 0;
  }
  const familyRank = (m) => { const i = FAMILIES.indexOf(lineOf(m)); return i < 0 ? FAMILIES.length : i; };
  const byFamily = (a, b) => familyRank(a) - familyRank(b) || newer(a, b);
  // A price as shown: up to 4 decimal places, no trailing zeros; — for none.
  const usd = (v) => (num(v) !== null ? `$${+v.toFixed(4)}` : '—');
  const writeOf = (r) => (num(r.cacheWrite) !== null ? r.cacheWrite : num(r.input) !== null ? r.input * 1.25 : null);
  // Whether a value saved here ({for, at}) is still fresh against a view read at read: until a snapshot begun at or
  // after the host's answer (at); with no answer time or no snapshot time, until the next snapshot (now is not for).
  const savedFresh = (s, now, read = S.read) => !!s && (s.at !== null && read !== null ? read < s.at : s.for === now);
  // Whether a value saved here ({repo, for, at, over}) still shows: for its project, while savedFresh holds.
  // The project's is the one of view d read at read: the one on screen, or one a change was sent from (run()), whose
  // answer can come after another project is picked.
  const savedShown = (s, now, d = S.d, read = S.read) => savedFresh(s, now, read) && s.repo === d.repo;
  // The saved entry s for field k of view d read at read while it shows; none for a field d holds as copied (shownCopy):
  // the copy is what d shows. anyRepo: true for machine-wide state (presets), which shows in every project.
  const savedEntry = (s, d, read, k, anyRepo = false) => (s && d && !list(d.copied).includes(k) && (anyRepo ? savedFresh(s, d[k], read) : savedShown(s, d[k], d, read)) ? s : null);
  // The value saved here for field k of view d (S.standingSaved, S.pickSaved, S.splitSaved keep one a
  // project, by repo), while it shows.
  const savedFor = (m, d, read, k) => savedEntry(m.get(d.repo), d, read, k);
  // The view d with the fields of patch as the Setup box copies them (rules-setup.js), each built from the value shown
  // (these *Shown) with the copy over it: d.copied names them, so a value saved here does not show over the copy.
  const shownCopy = (d, patch) => Object.assign({}, d, patch, { copied: list(d.copied).concat(Object.keys(patch)) });
  // The pack's standing kinds as shown: as a change saved here left them, until a snapshot read after it comes; null
  // from a snapshot without them. Each of these four is for the project on screen, or the one of view d read at read.
  const standingShown = (d = S.d, read = S.read) => { const s = savedFor(S.standingSaved, d, read, 'standing'); return s ? s.over
    : Array.isArray(d.standing) ? d.standing : null; };
  // The pack's pick lists of Pick settings (pick: {<seat>: {<model>: {min, max}}}) as shown: as a change saved here
  // left them, until a snapshot read after it comes; null from a snapshot without them.
  const pickShown = (d = S.d, read = S.read) => { const s = savedFor(S.pickSaved, d, read, 'packPick'); return s ? s.over
    : d.packPick && typeof d.packPick === 'object' && d.packPick.lists && typeof d.packPick.lists === 'object' ? d.packPick.lists : null; };
  // The five limits of Split large issues ({<limit>: {n, from, default}}, the snapshot's packSplit) as shown: as a change saved
  // here left them, until a snapshot read after it comes; null from a snapshot without them.
  const splitShown = (d = S.d, read = S.read) => { const s = savedFor(S.splitSaved, d, read, 'packSplit'); return s ? s.over
    : d.packSplit && typeof d.packSplit === 'object' ? d.packSplit : null; };
  // The machine's list of prices as shown, and each project's own ({project: its pack's entries}): as the changes saved
  // here left them, until a snapshot read after them comes. S.priceSaved keeps one save, which shows in every project.
  const pricesSavedFor = (d = S.d, read = S.read) => savedEntry([...S.priceSaved.values()].pop(), d, read, 'prices', true);
  const objectIn = (...xs) => xs.find((x) => x && typeof x === 'object' && !Array.isArray(x)) || {};
  const pricesShown = (d = S.d, read = S.read) => { const s = pricesSavedFor(d, read); return s ? s.over : objectIn(d.prices && d.prices.machine, d.prices && d.prices.overrides); };
  const packsShown = (d = S.d, read = S.read) => { const s = pricesSavedFor(d, read); return s ? s.packs : objectIn(d.prices && d.prices.packs); };
  // Keeps what `prices <a>`, sent for project repo and answered at at, left of the prices of view d read at read.
  function savePrices(repo, d, read, a, at) {
    const m = a[1], packs = Object.assign({}, packsShown(d, read));
    let over = pricesShown(d, read);
    if (a[0] === 'machine') packs[repo] = applied(objectIn(packs[repo]), ['remove', m]);
    else if (a[0] === 'pack') packs[repo] = Object.assign({}, packs[repo], { [m]: JSON.parse(a[2]) });
    else over = applied(over, a);
    S.priceSaved.clear();
    S.priceSaved.set(repo, { repo, for: d.prices, at, over, packs });
  }
  // The machine's Rules presets ({presets: [...], here, ...}, the snapshot's presets) as shown: as a save or a delete
  // here left them (S.presetsSaved), until a snapshot read after it comes; null from a snapshot without them. The
  // Presets panel's list, its count and the views bar's count (parts/rules-studio.js) read this.
  // presetsSavedFor: the save S.presetsSaved keeps while it shows in view d read at read. It keeps one for the
  // machine, under the repo it was made in: every project's snapshot reads the same presets file, so a save shows in
  // each project until a snapshot of it read after the answer (with no answer or no snapshot time, while d's presets
  // are the ones it was saved over).
  const presetsSavedFor = (d = S.d, read = S.read) => savedEntry([...S.presetsSaved.values()].pop(), d, read, 'presets', true);
  const presetsShown = (d = S.d, read = S.read) => { if (!d) return null; const s = presetsSavedFor(d, read); return s ? s.over
    : d.presets && typeof d.presets === 'object' ? d.presets : null; };
  // The presets book after `preset <w>` that the host took, with its answer said: a save puts the preset it answers
  // with (lib/preset.sh presetsave prints it) in place of the one of its id, else at the end; a delete takes its id
  // out. null when the change is neither, or the answer is not a preset: the list shown then waits for the snapshot.
  function presetsAfter(book, w, said) {
    if (!book || !Array.isArray(book.presets)) return null;
    const as = (presets) => Object.assign({}, book, { presets });
    if (w[0] === 'delete') return typeof w[1] === 'string' && w[1] ? as(book.presets.filter((p) => !(p && p.id === w[1]))) : null;
    if (w[0] !== 'save') return null;
    let p = null;
    try { p = JSON.parse(said); } catch { return null; }
    if (!p || typeof p !== 'object' || Array.isArray(p) || typeof p.id !== 'string' || !p.id) return null;
    const at = book.presets.findIndex((x) => x && x.id === p.id);
    return as(at < 0 ? book.presets.concat([p]) : book.presets.map((x, i) => (i === at ? p : x)));
  }
  // A change's words without an Undo's `from <entry>` at their end (priceRun), which only guards the change.
  const unguarded = (w) => (w.length >= 4 && w[w.length - 2] === 'from' ? w.slice(0, -2) : w);
  // The machine's list after `prices <a>`, as the engine writes it (conveyor/commands/prices.sh).
  function applied(o, w) {
    const a = unguarded(w), r = JSON.parse(JSON.stringify(o)), m = a[1], e = r[m] || {};
    if (a[0] === 'set') { delete e.cacheWrite; RATES.forEach((k, i) => { e[k] = Number(a[2 + i]); }); if (a[5] !== undefined) e.cacheWrite = Number(a[5]); }
    if (a[0] === 'clear') PRICE_KEYS.forEach(([k]) => { delete e[k]; });
    if (a[0] === 'name') { if (a[2]) e.name = a[2]; else delete e.name; }
    if (a[0] === 'alias') {
      const l = list(e.aliases).filter((x) => x !== a[3]).concat(a[2] === 'add' ? [a[3]] : []);
      if (l.length) e.aliases = l; else delete e.aliases;
    }
    r[m] = a[0] !== 'add' ? e : Object.assign({ name: a[3], provider: a[2] }, ...RATES.map((k, i) => ({ [k]: Number(a[4 + i]) })), a[7] !== undefined ? { cacheWrite: Number(a[7]) } : {});
    if (a[0] === 'remove' || !Object.keys(r[m]).length) delete r[m];
    return r;
  }
  // The steps that put back what `prices <a>` replaces, from the machine's list o before it.
  function inverse(o, a) {
    const m = a[1], e = o[m] || {}, rates = (x) => RATES.map((k) => String(x[k])).concat(num(x.cacheWrite) !== null ? [String(x.cacheWrite)] : []);
    if (a[0] === 'set' || a[0] === 'clear') return [['prices', priced(e) ? ['set', m, ...rates(e)] : ['clear', m]]];
    if (a[0] === 'add') return [['prices', ['remove', m]]];
    if (a[0] === 'name') return [['prices', e.name ? ['name', m, e.name] : ['name', m]]];
    if (a[0] === 'alias') return [['prices', ['alias', m, a[2] === 'add' ? 'remove' : 'add', a[3]]]];
    // A removed entry `prices set` made (no provider, such as a fast mode's own rate) comes back by set, and name if it
    // had one: `prices add` would write a name and a provider it never had, and keep it a model after a clear. An add
    // and a remove go first all the same: the host refuses the add, and so the Undo, when the pack has m again or
    // another model has it as an alias since, and set would write over that.
    const check = [['prices', ['add', m, 'other', m.slice(0, 60), '0', '0', '0']], ['prices', ['remove', m]]];
    const back = e.provider ? [['prices', ['add', m, providerOf(m, e), e.name || m, ...rates(e)]]]
      : [...check, ...(priced(e) ? [['prices', ['set', m, ...rates(e)]]] : []), ...(e.name ? [['prices', ['name', m, e.name]]] : [])];
    return [...back, ...list(e.aliases).map((x) => ['prices', ['alias', m, 'add', x]])];
  }
  function priceWords(w) {
    const a = unguarded(w), m = a[1], cw = (x) => (x !== undefined ? `, $${x} cache write` : '');
    if (a[0] === 'set') return `price of ${m}: $${a[2]} input, $${a[3]} output, $${a[4]} cache read${cw(a[5])}`;
    if (a[0] === 'clear') return `${m} back to its built-in price`;
    if (a[0] === 'add') return `added ${a[3]} (${m}): $${a[4]} input, $${a[5]} output, $${a[6]} cache read${cw(a[7])}`;
    if (a[0] === 'remove') return `removed ${m}`;
    if (a[0] === 'name') return a[2] ? `${m} shown as ${a[2]}` : `${m} shown by its own name`;
    if (a[0] === 'machine') return `${m} at the machine's price`;
    if (a[0] === 'pack') return `${m} at the price of the project's pack again`;
    return a[2] === 'add' ? `${a[3]} is ${m}` : `${a[3]} is no longer ${m}`;
  }
  // Changes of the machine's list sent as one, with the Undo that puts back what they replace; done when all are saved.
  // setSaved(), when given, is called once the host saved a `set` change (run()).
  function priceRun(changes, done, setSaved) {
    return run(changes.map((a) => ['prices', a, ...(setSaved && a[0] === 'set' ? [setSaved] : [])]), changes.map(priceWords).join('; '), done, priceUndo(pricesShown(), changes));
  }
  // Use the machine's price: project repo's pack entry e of model m taken out of that pack, whichever project the header
  // shows, while the pack still holds it. Its Undo puts the entry back, which the host refuses once the pack has one.
  const useMachine = (repo, m, e) => run([['prices', ['machine', m, 'from', JSON.stringify(e)]]], `${m} at the machine's price in ${repo}`, null,
    [['prices', ['pack', m, JSON.stringify(e)]]], repo);
  // The Undo of changes made to the machine's list o, last change first. The first step that puts back each change ends
  // `from <the model's entry as the Undo's steps before it leave it>`, so the host makes it only while the list still
  // holds that entry: a save made since, in another tab, is kept, and the Undo is refused with why. The entry is not the
  // one the change left: an alias an earlier step puts back goes to the end of the list. A remove's needs none: its Undo
  // starts with an add, which the host refuses once the list has the model again (inverse).
  function priceUndo(o, changes) {
    const backs = [];
    changes.forEach((a) => { backs.unshift([a, inverse(o, a)]); o = applied(o, a); });
    return backs.flatMap(([a, back]) => back.map((s, i) => {
      const w = a[0] !== 'remove' && i === 0 ? [...s[1], 'from', JSON.stringify(o[s[1][1]] === undefined ? null : o[s[1][1]])] : s[1];
      o = applied(o, w);
      return ['prices', w];
    }));
  }

  function pricesSection() {
    const h = S.ctx.h, p = S.d.prices && typeof S.d.prices === 'object' ? S.d.prices : null, el = h('section', 'rules-prices');
    if (!p) { el.append(h('p', 'unknown', 'The model prices were not read.')); return el; }
    const P = priceFacts(p), also = alsoRan(P), seats = h('div', 'rules-price-seats');
    list(p.packsUnread).forEach((t) => el.append(h('p', 'warn-note', `The model prices in a project's pack were not read: ${t}`)));
    SEATS.forEach(([k, t]) => seats.append(tile(P, k, t)));
    const active = [...new Set(ROLES.map((key) => P.seats[key]).filter(Boolean))];
    const use = h('section', 'rules-box');
    use.append(priceHead(P, also), lines(P, active.map((id) => [id, fastBase(P, id) ? 'model' : kindOf(P, id)])));
    el.append(seats, use);
    const recent = h('section', 'rules-box rules-recent');
    recent.append(h('h4', 'group-title', `Also ran in the last 30 days (${also.length})`), lines(P, also));
    el.append(recent);
    el.append(restBox(P, others(P, also)),
      h('p', 'board-from', 'With no cache write price, a 5-minute cache write costs 1.25 times the input price. A 1-hour cache write costs twice the input price.'));
    return el;
  }
  // The IDs that id is tried as, in the order of known() in dashboard_limit_pricing.py (priceFacts canon).
  function formsOf(id) {
    const m = String(id), to = [];
    new Set([m, m.startsWith('claude-') ? m.replace(/(?<=\d)\.(?=\d)/g, '-') : m]).forEach((s) => {
      const b = s.replace(/\[[^\]]*\]$/, '');
      to.push(s, b, b.replace(/-\d{8}$/, ''), s.replace(/^((?:gemini|claude)-.+)-(?:low|medium|high|xhigh|max)$/, '$1'));
    });
    return to;
  }
  // What Model prices reads, from the part's prices p, as one object P that the section's parts are given: the machine's
  // list as shown (over), each project's pack entries (packs), the built-in table (built), the display names, the aliases (aliasTo), the models, the
  // models in use and those seen or offered with no price (priceUse, priceOffered).
  // The list (over), the model settings (ms), the control record (c) and the packs are those on screen unless given.
  function priceFacts(p, over = pricesShown(), ms = S.d.modelSettings, c = ctl(), packs = packsShown(S.d || { prices: p })) {
    const names = p.names && typeof p.names === 'object' ? p.names : {};
    const built = new Map(list(p.builtIn).filter((x) => x && typeof x.model === 'string').map((x) => [x.model, x]));
    const nameOf = (m) => (over[m] && typeof over[m].name === 'string' && over[m].name) || (typeof names[m] === 'string' && names[m]) || m;
    // The model each other ID means (the built-in aliases, then the pack's over them, as dashboard_limit.py use_prices
    // takes them: the first pack model by ID wins an alias two name; one the pack names as a model of its own is no
    // alias); the model an ID is priced as (with no date or [1m] on it; an agy Gemini or Claude slug with no effort at
    // its end when the ID itself is no model and that one is, as known() in dashboard_limit_pricing.py takes it; an
    // unpriced slug stays itself, so it is one Offered row with no price).
    const aliasTo = new Map();
    Object.entries(p.aliases && typeof p.aliases === 'object' ? p.aliases : {}).forEach(([x, m]) => { if (typeof m === 'string') aliasTo.set(x, m); });
    // Walked last ID first: the last write wins, so the first pack model by ID has the alias.
    Object.keys(over).sort().reverse().forEach((m) => list(over[m] && over[m].aliases).forEach((x) => { if (typeof x === 'string') aliasTo.set(x, m); }));
    // An alias that is a model itself (in the built-in table or named in the pack) is left out, as use_prices leaves it.
    [...aliasTo.keys()].filter((x) => built.has(x) || Object.hasOwn(over, x)).forEach((x) => aliasTo.delete(x));
    // Each form is tried in known()'s order, through the aliases: the ID as it is (an alias opus[1m] is its own model,
    // not the one opus names), with no [1m], with no [1m] and no date, the agy slug; then, for a claude- ID, the same
    // forms with each dot between two digits as a dash (claude-opus-5.5 is claude-opus-5-5). The first with a rate wins,
    // as in known() (a model with its rates cleared is passed over); with none, the first that is a model.
    const canon = (id) => {
      const to = formsOf(id).map((x) => aliasTo.get(x) || x);
      return to.find(rateOf) || to.find(isModel) || to[2];
    };
    // The prices that project p.repo's own pack gives id, which win there over the machine's, or null: of the model id
    // is, or that the pack names it an alias of (at the machine's price when the pack gives that model none); its fast
    // mode with no price of its own costs twice the pack's price of the model.
    const own = objectIn(packs[p.repo]);
    // The model that pack says the ID x is: one it names itself, or one it names x an alias of, but for a built-in
    // model, which no alias re-prices (use_prices); undefined when it says nothing of x.
    const ownModel = (x) => (Object.hasOwn(own, x) ? x : built.has(x) ? undefined : Object.keys(own).sort().find((k) => list(own[k] && own[k].aliases).includes(x)));
    const packRow = (id) => {
      for (const x of formsOf(id)) {
        const m = ownModel(x) || x, r = priced(own[m]) ? own[m] : m === x ? null : rateOf(canon(m));
        if (r) return r;
      }
      const b = String(id).replace(/:fast$/, '');
      return b !== id && priced(own[b]) ? twiceOf(own[b]) : null;
    };
    // The models: each built-in one (its fast mode is its second line) and each the pack prices or adds; a fast mode
    // whose model has no price of its own is a row of its own, as no row has it as its second line.
    const isModel = (m) => built.has(m) || priced(over[m]) || !!(over[m] && over[m].provider);
    const models = [...new Set([...built.keys(), ...Object.keys(over)])].filter((m) => isModel(m) && !(m.endsWith(':fast') && isModel(m.slice(0, -5))));
    const rateIn = (rows) => (m) => (priced(rows[m]) ? rows[m] : built.get(m) || null), rateOf = rateIn(over);
    // The machine's rows that count in project p.repo: merge() drops one whose ID that pack gives another model as an
    // alias, for a built-in model too, which then costs its built-in price there.
    const hereRows = Object.fromEntries(Object.entries(over).filter(([m]) => Object.hasOwn(own, m) || !Object.values(own).some((e) => list(e && e.aliases).includes(m))));
    // An alias whose model has no rate (none, or a pack model with only its provider left): known() gives it no price.
    // A fast mode with no rate of its own is priced at twice its model's rate (seatPrice), so it is rated when its model is.
    const unrated = (m) => { const c = aliasTo.has(m) ? canon(m) : null; return !!c && !rateOf(c) && !(c.endsWith(':fast') && rateOf(c.slice(0, -5))); };
    // An alias known() gives no price row, which Needs you counts (noprice()): unrated, or an alias of a fast mode with
    // no row of its own (priceRowOf), as known() reads price rows only and has no twice-its-model estimate.
    const noRow = (m) => { const c = aliasTo.has(m) ? canon(m) : null; return !!c && !priceRowOf(over, built, c); };
    // The model the pack of project p.repo says id is (ownModel), which wins there over the machine's alias, as merge()
    // in conveyor/pylib/hostprices.py takes them; null when it says nothing of the first form of id that is a model or
    // an alias.
    const ownAs = (id) => {
      for (const x of formsOf(id)) {
        const m = ownModel(x);
        if (m) return m;
        if (isModel(aliasTo.get(x) || x)) return null;
      }
      return null;
    };
    // The ID a seat, a step's sessions and a line count id as: the model the project's pack says it is; an alias with no
    // rate is itself (its No price line or tile has its one action, Not <model>), else canon.
    const priceAs = (id) => ownAs(id) || (unrated(id) ? id : canon(id));
    // The model of the list whose alias id is, or null (a built-in alias, or no alias): the model id means lists id as an alias.
    const packOf = (id) => { const m = aliasTo.get(id); return m && list(over[m] && over[m].aliases).includes(id) ? m : null; };
    const P = { p, over, packs, packRow, names, built, nameOf, aliasTo, canon, isModel, models, rateOf, unrated, noRow, ownAs, priceAs, packOf };
    // P with those rows alone, for what an ID costs in this project. P itself is the machine's list, which Edit changes.
    P.here = { ...P, over: hereRows, rateOf: rateIn(hereRows) };
    priceUse(P, ms && typeof ms === 'object' ? ms : {}, c || {});
    priceOffered(P);
    return P;
  }
  // In use: a model a role runs (its marks) or this project's steps ran in 30 days (how many), and the model ID each
  // seat's tile shows (seats: {builder, reviewer, judge}, null for a seat with no model: the model the seat's ID is
  // priced as, a fast mode too) and whether an ID is on a seat's tile (seated); added to P, from the model settings
  // ms and the control record c.
  function priceUse(P, ms, c) {
    const { p, aliasTo, canon, isModel, unrated, ownAs, priceAs } = P;
    const roles = new Map(), sessions = new Map(), raw = new Set();
    // A fast mode (an ID priced as a model whose ID ends in :fast, through the alias it is given too: the alias itself
    // need not end in :fast) is marked and counted on its model's row, which shows it, or on its own row when its model
    // has none (priceFacts).
    const rowId = (c) => { const b = c.replace(/:fast$/, ''); return b !== c && isModel(b) ? b : c; };
    const role = (id, t) => { raw.add(id); const c = priceAs(id), m = rowId(c), l = roles.get(m) || []; if (!l.includes(t)) l.push(t); roles.set(m, l); return c; };
    const seats = Object.fromEntries(ROLES.map((k) => { const s = ms[k]; return [k, s && typeof s.model === 'string' && s.model ? role(s.model, k) : null]; }));
    const ts = c.tests && typeof c.tests === 'object' && typeof c.tests.model === 'string' ? c.tests : null;
    if (ts) role(ts.cli === 'opencode' && !ts.model.startsWith('opencode:') ? `opencode:${ts.model}` : ts.model, 'Tests');
    if (typeof p.research === 'string' && p.research) role(p.research, 'research lane');
    const seen = list(p.seen).filter((x) => x && typeof x.model === 'string' && num(x.sessions) !== null);
    // The model a seen ID is priced as now: as the prices shown price it (a price set or removed here since the
    // snapshot changes it), else the snapshot's as while that is still a model, else null (no price).
    // The ID as it is is tried first, then with no date or [1m], as known() in dashboard_limit_pricing.py does.
    const atOf = (x) => [x.model, canon(x.model)].find(isModel) || (typeof x.as === 'string' && isModel(x.as) ? x.as : null);
    // ranAt: the ID each step ran is priced as, its fast mode kept (Also ran tells a fast seat's own use from its
    // model's standard use).
    const ranAt = new Set();
    seen.forEach((x) => {
      raw.add(x.model);
      const at = ownAs(x.model) || (unrated(x.model) ? x.model : atOf(x) || canon(x.model)), m = rowId(at);
      sessions.set(m, (sessions.get(m) || 0) + x.sessions);
      if (x.lane !== true) ranAt.add(at);
    });
    const inUse = (m) => roles.has(m) || sessions.has(m);
    // Seen but not priced: an ID of the steps that no model and no alias prices, or an alias whose model has no rate now
    // (unrated: No price leaves out an ID a step ran) (an OpenCode one keeps OpenCode's cost).
    // One only the research lane's sessions ran (lane) is not: no card ran it. One this project's pack prices is not.
    const unpriced = seen.filter((x) => x.lane !== true && !x.model.startsWith('opencode:') && !P.packRow(x.model) && (unrated(x.model) || (atOf(x) === null && !aliasTo.has(x.model))));
    // An ID a seat's tile shows: the seat's own ID, or a fast mode of a seat's model (its tile has the fast line). A
    // seat on a fast mode does not show its model's standard price.
    const seatIds = new Set(Object.values(seats).filter(Boolean));
    const seated = (id) => seatIds.has(id) || seatIds.has(rowId(id));
    Object.assign(P, { ms, roles, sessions, ranAt, rowId, raw, seen, inUse, unpriced, seats, seated });
  }
  // The models offered with no price (noPrice), the models that are not OpenCode's by name (known), and the known
  // model an ID likely is (likely); added to P.
  function priceOffered(P) {
    const { ms, roles, seen, over, canon, isModel, models, nameOf, noRow } = P;
    // Offered or run with no price: a model a role runs, or one the model catalogue in force offers a role
    // (modelcatalog() in conveyor/lib/control.sh), that no model and no alias prices and no step has run yet (those are
    // Seen but not priced). OpenCode's keep the cost OpenCode reports. A one-word name (sol, opus) is a family or an
    // alias, no model ID: the CLI runs a model of its own choice, so the name has no price to add. Needs you counts
    // none of these that no step ran (noprice()).
    const offered = new Set(roles.keys());
    ROLES.forEach((k) => {
      const s = ms[k];
      if (!s) return;
      Object.entries(s.models && typeof s.models === 'object' ? s.models : {}).forEach(([c, o]) => {
        if (c !== 'opencode') list(o).forEach((m) => { if (typeof m === 'string' && m) offered.add(m); });
      });
    });
    const ran = new Set(seen.filter((x) => x.lane !== true).map((x) => x.model));
    // An alias is priced only when the model it means has a rate of its own (noRow), as known() reads it: one meaning
    // an unpriced ID is No price.
    const none = (m) => !m.startsWith('opencode:') && (noRow(m) || !isModel(canon(m))) && !ran.has(m);
    const noPrice = [...offered].filter((m) => !/^[a-z]{2,}$/.test(m) && none(m));
    // The models Needs you counts (the part's prices.missing, noprice()): one another project ran, or the Foreman or a
    // lane, is in no list above, so each one no row shows is added.
    list(P.p.missing).forEach((m) => { if (typeof m === 'string' && m && !noPrice.includes(m) && none(m)) noPrice.push(m); });
    noPrice.sort();
    const known = models.filter((m) => providerOf(m, over[m]) !== 'opencode').sort((a, b) => nameOf(a).localeCompare(nameOf(b)));
    const norm = (s) => s.toLowerCase().replace(/\./g, '-');
    const likely = (id) => {
      const t = norm(id.replace(/^.*\//, '').replace(/^(?:[a-z0-9-]+\.)*anthropic\./i, ''));
      return known.filter((m) => t.includes(norm(m))).sort((a, b) => b.length - a.length)[0] || '';
    };
    Object.assign(P, { noPrice, known, likely });
  }

  // ---- a tile, a line and their parts ----
  const priceField = (act, label, value, set, hint) => {
    const x = S.ctx.h('input', 'field rules-field');
    x.type = 'text'; x.dataset.act = act; x.value = value; x.setAttribute('aria-label', label);
    if (hint) x.placeholder = hint;
    x.addEventListener('input', () => set(x.value));
    return x;
  };
  // A price field: $, the box, "per 1M".
  const priceMoney = (act, t, value, set, hint) => {
    const h = S.ctx.h, w = h('label', 'rules-price-field');
    w.append(h('span', null, t), h('span', 'rules-price-affix', '$'), priceField(act, `${t} price, dollars per million tokens`, value, set, hint), h('span', 'rules-price-affix', 'per 1M'));
    return w;
  };
  // This is…: the model an ID means, the likely one picked first, then a button that adds the ID as its alias.
  function thisIs(P, id) {
    const h = S.ctx.h, { known, nameOf, likely } = P;
    const sel = h('select', 'field board-select');
    sel.dataset.act = 'price-this-model'; sel.setAttribute('aria-label', `The model ${id} is`);
    const pick = S.priceThis.has(id) ? S.priceThis.get(id) : likely(id);
    [['', 'Pick a model'], ...known.map((m) => [m, nameOf(m)])].forEach(([v, t]) => { const o = h('option', null, t); o.value = v; o.selected = v === pick; sel.append(o); });
    const go = button(pick ? `This is ${nameOf(pick)}` : 'This is…', 'btn-quiet', 'price-this', `Price ${id} as the model picked`, () => {
      const m = sel.value;
      if (!m) { say(`Pick the model ${id} is.`); return; }
      priceRun([['alias', m, 'add', id]], () => { S.priceThis.delete(id); });
    });
    sel.addEventListener('change', () => { S.priceThis.set(id, sel.value); go.textContent = sel.value ? `This is ${nameOf(sel.value)}` : 'This is…'; });
    return [sel, go];
  }
  const findOf = (P, m, more) => [m, P.nameOf(m), ...list(P.over[m] && P.over[m].aliases), ...(more || [])].join('\n').toLowerCase();
  const marks = (P, m) => [...(P.roles.get(m) || []).map((t) => S.ctx.chip(t, 'info')),
    ...(P.sessions.has(m) ? [S.ctx.chip(`${plural(P.sessions.get(m), 'session', 'sessions')} in 30 days`, 'quiet')] : [])];
  // Edit, open in place in its tile or line: display name and other IDs (not for a fast mode or an
  // OpenCode model's own price), the four prices, and Save, Cancel and Reset to built-in on a price set here.
  function editRow(P, m) {
    const h = S.ctx.h, { over, built } = P;
    const ed = S.priceEdit, e = over[m] || {}, b = built.get(m), box = h('div', 'rules-price-editform');
    if (m.endsWith(':fast')) box.append(h('span', 'board-label', 'Fast mode price'));
    if (!ed.ratesOnly) box.append(...editNames(P, m, ed));
    PRICE_KEYS.forEach(([k, t]) => box.append(priceMoney(`price-${k}`, t, ed[k], (v) => { ed[k] = v; }, k === 'cacheWrite' ? '1.25 × input' : '0')));
    // The name a voice control hears starts with the words on the button.
    box.append(button(m.endsWith(':fast') ? 'Save :fast' : 'Save', 'btn-primary', 'price-save', m.endsWith(':fast') ? `Save :fast price of ${m.slice(0, -5)}` : `Save ${m}`, () => editSave(P, m, e, ed)),
      button('Cancel', 'btn-quiet', 'price-cancel', `Close ${m} with nothing saved`, () => { fbClearMatch?.(S.d.repo, (k) => k.includes(':btn:price-save')); S.priceEdit = null; draw(); }));
    if (priced(e) && b) box.append(resetButton(P, m, b));
    return box;
  }
  // The display name and other IDs of model m in Edit (editRow), as typed (ed).
  function editNames(P, m, ed) {
    const h = S.ctx.h, { names, aliasTo, isModel, nameOf } = P;
    const ids = h('div', 'rules-item rules-price-ids');
    ids.append(h('span', null, 'Other IDs:'));
    ed.aliases.forEach((x) => ids.append(h('span', 'rules-price-alias', x), button('×', 'btn-quiet', 'price-alias-drop', `${x} is not ${m}`, () => { ed.aliases = ed.aliases.filter((y) => y !== x); draw(); })));
    ids.append(priceField('price-alias-new', `Another model ID that is ${m}`, ed.alias, (v) => { ed.alias = v; }, 'proxy/model-id'), button('+ add', 'btn-quiet', 'price-alias-add', `Add the ID typed as ${m}`, () => {
      const x = ed.alias.trim(), to = aliasTo.get(x);
      const why = !MODEL.test(x) ? `"${x}" is not a model ID.` : x === m ? 'A model is not an alias of itself.' : isModel(x) ? `${x} is a model of its own.`
        : to && to !== m ? `${x} is already ${nameOf(to)}.` : null;
      if (why) { say(why); return; }
      if (!ed.aliases.includes(x)) ed.aliases.push(x);
      ed.alias = ''; draw();
    }));
    return [h('label', 'rules-price-field', 'Display name'), priceField('price-name', `Display name of ${m}`, ed.name, (v) => { ed.name = v; }, names[m] || m), ids];
  }
  // Save in Edit (editRow): sends what differs of model m (e: its pack entry) as typed (ed). The prices are sent only
  // when they differ from both the pack's now and the ones this edit last knew the pack to hold (ed.base): as opened
  // (ed.start), or as an earlier Save of this edit saved them. So prices left as they were never overwrite a price
  // changed elsewhere while Edit was open, also after a snapshot replaces the price shown as saved, and what an earlier
  // Save saved before the host refused a later change is not sent again. A price is the same as another written as the
  // same number (3.00 is the 3 the pack stores). A display name that is the model's own name counts as none, so Save
  // clears a pack name that equals it.
  function editSave(P, m, e, ed) {
    const { names } = P;
    const v = PRICE_KEYS.map(([k]) => String(ed[k]).trim()), changes = [];
    const asPack = (o) => (priced(o) ? Object.fromEntries(PRICE_KEYS.map(([k]) => [k, num(o[k]) !== null ? String(o[k]) : ''])) : null);
    // A price typed in the host's form (prices.sh) with the value held counts as the same: 3.0 is the 3 saved.
    const form = /^(0|[1-9][0-9]{0,5})(\.[0-9]{1,6})?$/, eq = (x, y) => x === y || (form.test(x) && form.test(y) && +x === +y);
    const same = (a, b) => !!a && !!b && PRICE_KEYS.every(([k]) => eq(a[k], b[k]));
    const typed = Object.fromEntries(PRICE_KEYS.map(([k], i) => [k, v[i]]));
    if (!same(typed, asPack(e)) && !same(typed, ed.base || ed.start)) {
      if (v.slice(0, 3).some((x) => !x)) { say('Give the input, output and cache read prices.'); return; }
      changes.push(['set', m, ...v.slice(0, 3), ...(v[3] ? [v[3]] : [])]);
    }
    if (!ed.ratesOnly) {
      const n = ed.name.trim(), had = typeof e.name === 'string' ? e.name : '', want = n && n !== (names[m] || m) ? n : '';
      if (want !== had) changes.push(want ? ['name', m, want] : ['name', m]);
      const was = list(e.aliases);
      ed.aliases.filter((x) => !was.includes(x)).forEach((x) => changes.push(['alias', m, 'add', x]));
      was.filter((x) => !ed.aliases.includes(x)).forEach((x) => changes.push(['alias', m, 'remove', x]));
    }
    if (!changes.length) { S.priceEdit = null; draw(); return; }
    // The pack holds the prices sent once the host answered that their own set is saved, though it refused a later
    // change. Not the prices saved or shown after the run: a snapshot that came between the set's answer and a later
    // change's holds a price set elsewhere, and another project can be picked meanwhile.
    priceRun(changes, () => { S.priceEdit = null; }, () => { ed.base = typed; });
  }
  // Reset names the price that clearing m gives: the fast mode of a model with your price then costs twice that
  // price, not its built-in price (use_prices in dashboard_limit.py).
  const resetButton = (P, m, b) => {
    const fast = m.endsWith(':fast'), base = fast && P.over[m.slice(0, -5)], mine = fast && priced(base), to = mine ? twiceOf(base) : b;
    return button(`${fast ? 'Reset :fast' : 'Reset'} to ${mine ? 'twice your price' : 'built-in'} (${['input', 'output', 'cacheRead'].map((k) => usd(to[k])).join(' / ')} / ${usd(writeOf(to))})`, 'btn-quiet', fast ? 'price-fast-reset' : 'price-reset',
      `Put ${m} back to ${mine ? `twice your price of ${m.slice(0, -5)}` : 'its built-in price'}`, () => priceRun([['clear', m]], () => { if (S.priceEdit && S.priceEdit.model === m) S.priceEdit = null; }));
  };
  // The cache write Edit starts at, '' for the 1.25 × input default: the pack's own, else (a fast mode the pack does not
  // price, ratesOnly) the one of the prices its fields start at (from) when the pack's price of the model sets a cache
  // write or from differs from the default, so a Save of another price keeps it.
  const startWrite = (P, m, ratesOnly, from) => {
    const e = P.over[m] || {};
    if (priced(e)) return num(e.cacheWrite) !== null ? String(e.cacheWrite) : '';
    if (!ratesOnly || !from || num(from.cacheWrite) === null) return '';
    const base = P.over[m.replace(/:fast$/, '')], set = priced(base) && num(base.cacheWrite) !== null;
    return set || from.cacheWrite !== from.input * 1.25 ? String(from.cacheWrite) : '';
  };
  // from: the prices the fields start at, for a fast mode the pack does not price (its row's second line). start: the
  // prices as opened, which Save compares with until a Save of this edit saves others (editSave). at: the place it is
  // open in, a seat's tile (builder, reviewer, judge) or a model row (line:<id>).
  const openEdit = (P, m, ratesOnly, from, at) => {
    const e = P.over[m] || {}, r = (ratesOnly ? (priced(e) ? e : from) : P.rateOf(m)) || {};
    const f = { ...Object.fromEntries(RATES.map((k) => [k, num(r[k]) !== null ? String(r[k]) : ''])), cacheWrite: startWrite(P, m, ratesOnly, from) };
    S.priceEdit = { model: m, at, ratesOnly, name: typeof e.name === 'string' ? e.name : '', aliases: list(e.aliases).slice(), alias: '', ...f, start: f };
    draw();
  };
  // The model ID open in Edit in the place at for id (id or its fast mode), or null.
  const editIn = (at, id) => (S.priceEdit && S.priceEdit.at === at && (S.priceEdit.model === id || S.priceEdit.model === `${id}:fast`) ? S.priceEdit.model : null);
  // What id is: 'model' (a model of the built-in table or the pack; an OpenCode one only when the pack adds it), 'oc'
  // (an OpenCode ID: priced as OpenCode reports, at your price, or as the model it is marked as) or 'none' (no model
  // and no alias prices it).
  const kindOf = (P, id) => (P.isModel(id) && (!id.startsWith('opencode:') || !!(P.over[id] && P.over[id].provider)) ? 'model'
    : id.startsWith('opencode:') ? 'oc' : 'none');
  // The prices the machine charges id at (r, null for none) and where they are from (from): mine (set in the list), built,
  // opencode (as OpenCode reports) or none.
  function priceOf(P, id, kind) {
    const { over, aliasTo, rateOf } = P, of = (m) => { const r = rateOf(m); return { r, from: priced(over[m]) ? 'mine' : r ? 'built' : 'none' }; };
    if (kind === 'model') return of(id);
    if (kind === 'oc') return aliasTo.has(id) ? of(aliasTo.get(id)) : priced(over[id]) ? { r: over[id], from: 'mine' } : { r: null, from: 'opencode' };
    return { r: null, from: 'none' };
  }
  // The model whose fast mode id is, when id is a fast mode of a model (a seat's tile shows it; no row does), else null.
  const fastBase = (P, id) => { const b = id.replace(/:fast$/, ''); return b !== id && P.isModel(b) ? b : null; };
  // The prices id is charged at in this project: its own pack's (from: pack), else the machine's.
  const seatPrice = (P, id) => { const r = P.packRow(id); return r ? { r, from: 'pack' } : machinePrice(P.here, id); };
  // The prices the machine charges a seat on id at, and where they are from (priceOf): a fast mode of a model at its model's
  // fast line's price (fastOf), else twice its model's price, as the engine prices a fast mode it has no price of.
  function machinePrice(P, id) {
    const b = fastBase(P, id);
    if (!b) return priceOf(P, id, kindOf(P, id));
    const e = P.over[b], r = P.rateOf(b), f = fastOf(P, b, e || {}, priced(e)) || (r ? [twiceOf(r), priced(e) ? 'twice your price' : 'built-in'] : null);
    return f ? { r: f[0], from: f[1] === 'built-in' ? 'built' : 'mine' } : { r: null, from: 'none' };
  }
  const SOURCE = { mine: ['Set here', 'info'], built: ['Built-in', 'quiet'], opencode: ['As OpenCode reports', 'quiet'], none: ['No price', 'bad'] };
  const source = (P, from) => (from === 'pack' ? S.ctx.chip(`Set in ${P.p.repo}`, 'info') : S.ctx.chip(...SOURCE[from]));
  // The pack entries that set something of id, [[project, model, entry]]: id's own, its fast mode's, and one that names
  // id as an alias (one of a built-in model, or of a model that pack names itself, is ignored: use_prices).
  const packsOf = (P, id) => Object.keys(P.packs).sort().flatMap((repo) => {
    const pack = objectIn(P.packs[repo]), aliased = !P.built.has(id) && !Object.hasOwn(pack, id);
    return Object.entries(pack).filter(([m, e]) => m === id || m === `${id}:fast` || (aliased && list(e && e.aliases).includes(id))).map(([m, e]) => [repo, m, e]);
  });
  // Under a tile or a line of id: one line for each of them, what the pack sets, with Use the machine's price.
  const packNotes = (P, id) => packsOf(P, id).map(([repo, m, e]) => {
    const h = S.ctx.h, l = h('div', 'rules-price-fastline rules-price-pack'), ids = list(e.aliases);
    const says = [...(priced(e) ? [`${usd(e.input)} in · ${usd(e.output)} out · cache read ${usd(e.cacheRead)} · cache write ${usd(writeOf(e))}`] : []),
      ...(typeof e.name === 'string' ? [`shown as ${e.name}`] : []), ...(ids.length ? [`also: ${ids.join(', ')}`] : [])];
    l.append(h('span', null, `Set in ${repo}${m === id ? '' : ` for ${m}`}${says.length ? `: ${says.join(' · ')}` : ''}`),
      button("Use the machine's price", 'btn-quiet', 'price-machine', `Use the machine's price of ${m} in ${repo}`, () => useMachine(repo, m, e)));
    return l;
  });
  const nameIn = (P, id, kind) => (kind === 'model' ? P.nameOf(id) : id.replace(/^opencode:/, ''));
  const SEATS = [['builder', 'Builder'], ['reviewer', 'Reviewer'], ['judge', 'Judge']];
  // A seat's tile: the seat, where its model's price is from, the model's name and ID, its input and output price in
  // large figures, its cache prices, then what it has under them (more). Two seats on one model show it in both.
  function tile(P, seat, label) {
    const h = S.ctx.h, id = P.seats[seat], c = h('section', 'figure rules-price-seat');
    c.dataset.seat = seat; c.dataset.group = `price:${seat}`;
    if (!id) { c.append(h('span', 'board-label', label), h('span', 'board-from', 'no model set')); return c; }
    const fb = fastBase(P, id), kind = fb ? 'model' : kindOf(P, id), { r, from } = seatPrice(P, id), top = h('div', 'rules-price-seathead'), pair = h('div', 'rules-price-pair');
    c.classList.add('rules-price'); c.dataset.model = id;
    top.append(h('span', 'board-label', label), source(P, from));
    pair.append(h('span', 'rules-price-big', `${usd(r && r.input)}`), h('span', 'board-from', 'in'), h('span', 'rules-price-big', `${usd(r && r.output)}`), h('span', 'board-from', 'out'));
    const name = fb && P.nameOf(id) === id ? `${P.nameOf(fb)} (fast mode)` : nameIn(P, id, kind);
    c.append(top, h('strong', 'rules-price-seatname', name), h('code', 'rules-price-id', id), pair,
      h('span', 'board-from rules-price-cache', `cache read ${usd(r && r.cacheRead)} · cache write ${usd(r ? writeOf(r) : null)}`), ...more(P, id, kind, seat), ...packNotes(P, id));
    return c;
  }
  // Keep the rate row and its full-width editor together when the table changes order.
  function lines(P, items) {
    const h = S.ctx.h, table = h('table', 'metrics-table rules-price-lines'), head = table.createTHead().insertRow();
    for (const label of ['Model & aliases', 'In / 1M', 'Out / 1M', 'Cache R / W', ':fast in / out', 'Est. card', 'Actions']) head.append(h('th', null, label));
    items.forEach((x) => table.append(line(P, ...x)));
    return table;
  }
  // A fixed example makes the prices comparable even before a project has run a card.
  const exampleCost = (r) => num(r?.input) === null || num(r.output) === null ? null : (100000 * r.input + 10000 * r.output) / 1e6;
  // One line a model: its name, input / output price and where it is from; a press opens it (S.priceOpen holds
  // line:<id>), with its ID, marks, other IDs and note, then what it has under them (more).
  function line(P, id, kind, cls, note) {
    const h = S.ctx.h, li = h('tbody', `rules-price rules-price-line${cls ? ` ${cls}` : ''}`), b = h('button', 'rules-price-linebtn');
    const key = `line:${id}`, ed = editIn(key, id), open = !!ed || S.priceOpen.has(key), { r, from } = seatPrice(P, id);
    li.dataset.model = id; li.dataset.group = `price:${id}`;
    b.type = 'button'; b.dataset.act = 'price-line'; b.setAttribute('aria-expanded', String(open));
    const away = [...new Set(packsOf(P, id).map(([repo]) => repo))].filter((repo) => from !== 'pack' || repo !== P.p.repo);
    b.append(h('span', `rules-price-linename chip ${window.DASH_APP.modelClass(id, P.over[id])}`, nameIn(P, id, kind)), source(P, from), ...away.map((repo) => S.ctx.chip(`Set in ${repo}`, 'quiet')));
    // Read at the press: its edit may have opened since the line was drawn.
    b.addEventListener('click', () => {
      const now = editIn(key, id);
      if (!now && !S.priceOpen.has(key)) S.priceOpen.add(key);
      else { S.priceOpen.delete(key); if (now) S.priceEdit = null; }
      draw();
    });
    const row = li.insertRow(), model = row.insertCell(), cost = exampleCost(r);
    model.append(b);
    row.insertCell().textContent = usd(r?.input);
    const output = row.insertCell();
    output.append(usd(r?.output));
    if (num(r?.output) !== null) {
      const bar = h('progress');
      bar.max = 80;
      bar.value = r.output;
      bar.setAttribute('aria-label', 'Output price per million tokens');
      output.append(bar);
    }
    row.insertCell().textContent = r ? `${usd(r.cacheRead)} / ${usd(writeOf(r))}` : '—';
    const packFast = from === 'pack' && P.packRow(`${id}:fast`), fast = packFast ? [packFast] : kind === 'model' && fastOf(P.here, id, P.here.over[id], priced(P.here.over[id]));
    row.insertCell().textContent = fast ? `${usd(fast[0].input)} / ${usd(fast[0].output)}` : '—';
    row.insertCell().textContent = cost === null ? '—' : `~${usd(cost)}`;
    const actions = row.insertCell(), extra = [];
    for (const part of more(P, id, kind, key)) {
      if (part.matches('.rules-price-acts')) actions.append(part);
      else {
        const edit = part.querySelector('[data-act="price-fast-edit"]');
        if (edit) actions.append(edit);
        if (open) extra.push(part);
      }
    }
    if (!open) return li;
    const meta = h('div', 'rules-price-linemore'), als = kind === 'model' ? list(P.over[id] && P.over[id].aliases) : [];
    // An ID no model prices has its marks and sessions on the ID it is counted as (without a date or [1m]).
    meta.append(h('code', 'rules-price-id', id), ...(kind === 'model' && !P.built.has(id) ? [S.ctx.chip('added', 'quiet')] : []), ...marks(P, kind === 'none' ? P.priceAs(id) : id),
      ...(als.length ? [h('span', 'board-from', `also: ${als.join(', ')}`)] : []), ...(note ? [h('span', 'board-from', note)] : []));
    const detail = li.insertRow().insertCell();
    detail.colSpan = row.cells.length;
    detail.append(meta, ...extra, ...packNotes(P, id));
    return li;
  }
  // What a tile or an open line has under its prices, for id (kind: kindOf) in its place at (a seat or row key): a
  // model's fast mode line, with Edit :fast and its Reset or Remove; Edit, or the price open in it there;
  // Remove for an added model. An OpenCode ID: Not <model>, Back to OpenCode's, or Set my price and This is…. An ID no
  // model prices: This is… and Add as new model, or Not <model> for a pack alias.
  // Remove :fast price of the fast mode m (<model>:fast), the pack's own price of it: `prices clear`, and an open
  // editor of m closes. The model's fast line and a seat on m, open or closed, have it.
  const fastRemove = (m) => button('Remove :fast price', 'btn-quiet', 'price-fast-remove', `Remove :fast price of ${m.slice(0, -5)}`,
    () => priceRun([['clear', m]], () => { if (S.priceEdit && S.priceEdit.model === m) S.priceEdit = null; }));
  function more(P, id, kind, at) {
    const h = S.ctx.h, { over, built, nameOf } = P, acts = h('div', 'rules-price-acts'), out = [acts], ed = editIn(at, id);
    if (kind === 'none') {
      // A pack alias: `conveyor.sh prices` refuses This is… and Add model on an ID another pack model has as an alias,
      // so its one step takes it off that model. Each action here is one step: a refusal leaves the pack as it was.
      const to = P.packOf(id);
      if (to) { acts.append(button(`Not ${nameOf(to)}`, 'btn-quiet', 'price-unalias', `Take ${id} off ${to}`, () => priceRun([['alias', to, 'remove', id]]))); return out; }
      acts.append(...thisIs(P, id), button('Add as new model', 'btn-quiet', 'price-new', `Add ${id} as a model of its own`, () => { S.priceAdd = addDraft(id); S.priceOpen.add('rest'); draw(); }));
      return out;
    }
    if (kind === 'oc') {
      const to = P.aliasTo.get(id);
      if (ed) return [editRow(P, ed)];
      if (to) acts.append(button(`Not ${nameOf(to)}`, 'btn-quiet', 'price-oc-unalias', `Price ${id} as OpenCode reports again`, () => priceRun([['alias', to, 'remove', id]])));
      else if (priced(over[id])) acts.append(button('Back to OpenCode\'s', 'btn-quiet', 'price-oc-back', `Price ${id} as OpenCode reports again`, () => priceRun([['clear', id]])));
      else acts.append(button('Set my price', 'btn-quiet', 'price-oc-set', `Set your price of ${id}`, () => openEdit(P, id, true, undefined, at)), ...thisIs(P, id));
      return out;
    }
    // A seat on a fast mode of a model: Edit opens the fast mode's own price, at the price shown; one the
    // pack prices that is not built in has Remove :fast price (a built-in one has Reset :fast in the open price). Open,
    // a price the pack sets has Remove :fast price beside the editor's Reset, as the model's own fast line has.
    if (fastBase(P, id)) {
      if (ed) {
        if (priced(over[id])) acts.append(fastRemove(id));
        return [editRow(P, ed), ...(acts.firstChild ? [acts] : [])];
      }
      acts.append(button('Edit', 'btn-quiet', 'price-edit', `Change the price of ${id}`, () => openEdit(P, id, true, machinePrice(P, id).r || undefined, at)));
      if (priced(over[id]) && !built.has(id)) acts.append(fastRemove(id));
      return out;
    }
    const e = over[id] || {}, fast = fastOf(P, id, e, priced(e)), fo = over[`${id}:fast`], fb = built.get(`${id}:fast`);
    if (fast) {
      // The fast mode's own price: Edit :fast saves it under <model>:fast; one from the pack has Remove :fast price, and
      // a built-in one Reset :fast beside it.
      const fl = h('div', 'rules-price-fastline');
      fl.append(h('span', null, `:fast ${usd(fast[0].input)} in · ${usd(fast[0].output)} out · cache read ${usd(fast[0].cacheRead)} · cache write ${usd(writeOf(fast[0]))} · ${fast[1]}`),
        button('Edit :fast', 'btn-quiet', 'price-fast-edit', `Edit the fast mode price of ${id}`, () => openEdit(P, `${id}:fast`, true, fast[0], at)));
      if (priced(fo)) {
        fl.append(...(fb ? [resetButton(P, `${id}:fast`, fb)] : []), fastRemove(`${id}:fast`));
      }
      out.unshift(fl);
    }
    if (!ed) acts.append(button('Edit', 'btn-quiet', 'price-edit', `Change the price of ${id}`, () => openEdit(P, id, false, undefined, at)));
    if (!built.has(id)) acts.append(button('Remove', 'btn-quiet', 'price-remove', `Remove ${id}`, () => priceRun([['remove', id]])));
    if (ed) out.push(editRow(P, ed));
    return out;
  }
  // A fast mode the pack does not price, of a model it does, costs twice that price (use_prices in dashboard_limit.py):
  // the fast mode of model m (e: its pack entry; mine: the pack prices it) as [its prices, where they are from], or null.
  function fastOf(P, m, e, mine) {
    const fo = P.over[`${m}:fast`], fb = P.built.get(`${m}:fast`);
    return priced(fo) ? [fo, 'set here'] : mine && fb ? [twiceOf(e), 'twice your price'] : fb ? [fb, 'built-in'] : null;
  }
  const writeOrRate = (r, k) => (k === 'cacheWrite' ? writeOf(r) : r[k]);
  const twiceOf = (r) => Object.fromEntries(PRICE_KEYS.map(([k]) => [k, 2 * writeOrRate(r, k)]));
  // ---- the section ----
  // The head line, and its chip: each model in use (a seat's, or one under Also ran: also) has a price, or how many
  // have none.
  function priceHead(P, also) {
    const h = S.ctx.h, top = h('div', 'rules-price-head');
    const none = new Set([...ROLES.map((k) => P.seats[k]).filter((id) => id && seatPrice(P, id).from === 'none'),
      ...also.filter(([id, kind]) => !P.packRow(id) && priceOf(P.here, id, kind).from === 'none').map(([id]) => id)]);
    top.append(h('h3', 'group-title', 'Models in use'), h('span', 'board-from', 'Dollars per million tokens. The example card uses 100,000 input and 10,000 output tokens without cache.'),
      none.size ? S.ctx.chip(`${plural(none.size, 'model', 'models')} in use with no price`, 'bad') : S.ctx.chip('Each model in use has a price', 'ok'));
    return top;
  }
  // Also ran in the last 30 days, as lines ([id, kind, class, note]): each model a card's steps ran (P.ranAt: not the
  // research lane's sessions alone) that no seat has (P.seated), by provider and family; then each ID seen but not priced
  // (P.unpriced), and each model the steps ran that has no price now (one removed here since the snapshot named it).
  // A model the Tests step or the research lane is set to and no card's step ran is in the fold, with its mark.
  function alsoRan(P) {
    const { ranAt, rowId, unpriced, seated, over, priceAs } = P;
    const ids = [...new Set([...ranAt].filter((id) => !seated(id)).map(rowId))];
    const rank = (m) => PROVIDERS.findIndex(([k]) => k === providerOf(m, over[m]));
    const known = ids.filter((id) => kindOf(P, id) !== 'none').sort((a, b) => rank(a) - rank(b) || byFamily(a, b)).map((id) => [id, kindOf(P, id)]);
    const none = [], had = new Set();
    unpriced.forEach((x) => {
      if (seated(priceAs(x.model)) || had.has(x.model)) return;
      had.add(x.model); had.add(priceAs(x.model));
      none.push([x.model, 'none', 'rules-unpriced', list(x.routes).includes('proxy') ? 'through the API proxy' : '']);
    });
    ids.filter((id) => kindOf(P, id) === 'none' && !had.has(id)).forEach((id) => none.push([id, 'none', 'rules-unpriced', '']));
    return [...known, ...none];
  }
  // The other models, not in use (no seat's, none under Also ran: also), as lines: those offered with no price
  // (P.noPrice), then the others not OpenCode's by family, newest first, then OpenCode's (the models OpenCode can run on
  // the build machine, and every OpenCode ID the pack or the steps name).
  function others(P, also) {
    const { models, over, ms, aliasTo, raw, noPrice, seats } = P, shown = new Set([...ROLES.map((k) => seats[k]), ...also.map(([id]) => id)]);
    const out = noPrice.filter((m) => !shown.has(m)).map((m) => [m, 'none', 'rules-noprice']);
    models.filter((m) => providerOf(m, over[m]) !== 'opencode' && !shown.has(m)).sort(byFamily).forEach((m) => out.push([m, 'model']));
    const oc = new Set(models.filter((m) => providerOf(m, over[m]) === 'opencode'));
    ROLES.forEach((k) => { const s = ms[k], o = s && s.clis && s.clis.opencode; list(o && o.models).forEach((x) => { if (typeof x === 'string' && x) oc.add(`opencode:${x}`); }); });
    // A model only a pack sets has a line, for its note: under its model's when it is that one's fast mode.
    const packed = [...new Set(Object.values(P.packs).flatMap((e) => Object.keys(objectIn(e))))].map((m) => (m.endsWith(':fast') ? m.slice(0, -5) : m));
    [...Object.keys(over), ...aliasTo.keys(), ...raw, ...packed].forEach((x) => { if (typeof x === 'string' && x.startsWith('opencode:')) oc.add(x); });
    const had = new Set([...shown, ...out.map(([m]) => m)]);
    [...new Set(packed)].sort().filter((m) => !m.startsWith('opencode:') && !had.has(m)).forEach((m) => out.push([m, kindOf(P, m)]));
    [...oc].sort().filter((x) => !shown.has(x)).forEach((x) => out.push([x, kindOf(P, x)]));
    return out;
  }
  const FIRST = 8, FOUND = 40;
  // The other models (rest), folded: Find a model and + Add model (its form under them while open), then the first 8
  // lines, or up to 40 that match what is typed (an ID, name or other ID).
  function restBox(P, rest) {
    const h = S.ctx.h, d = h('details', 'rules-price-rest rules-box'), find = h('input', 'field rules-field rules-price-search'), hint = h('p', 'board-from');
    const top = h('div', 'rules-add rules-price-findrow');
    d.dataset.group = 'price:rest';
    d.open = S.priceOpen.has('rest') || !!S.priceAdd;
    d.addEventListener('toggle', () => { if (d.open) S.priceOpen.add('rest'); else S.priceOpen.delete('rest'); });
    find.type = 'search'; find.dataset.act = 'price-search'; find.placeholder = 'Find a model'; find.value = S.priceFind;
    find.setAttribute('aria-label', 'Find a model by ID, name or other ID');
    const fill = () => {
      const q = S.priceFind.trim().toLowerCase(), hit = q ? rest.filter(([id]) => findOf(P, id).includes(q)) : rest, n = q ? FOUND : FIRST;
      d.append(lines(P, hit.slice(0, n)), hint);
      hint.textContent = q && !hit.length ? 'No model matches.' : hit.length > n ? (q ? `The first ${n} of ${hit.length} that match show.` : `The first ${n} show. Type to find one of the others.`) : '';
      hint.hidden = !hint.textContent;
    };
    // The panel is drawn again in place (parts/rules-place.js), from the prices now: not this draw's list, which a
    // later draw leaves off the page, and whose rows the next draw could not match. Only Model prices redraws, with no
    // views-bar pass (views false), as typing a filter changes no other panel or view count.
    find.addEventListener('input', () => { S.priceFind = find.value; draw(`${PART}-prices`, false); });
    top.append(find, button('+ Add model', 'btn-quiet', 'price-add', 'Add a model the table has not got', () => { S.priceAdd = S.priceAdd || addDraft(''); S.priceOpen.add('rest'); draw(); }));
    d.append(h('summary', null, `${plural(rest.length, 'other model', 'other models')}, not in use`), top, ...(S.priceAdd ? [addForm(P)] : []));
    fill();
    return d;
  }
  function addDraft(id) {
    return { model: id, name: id, provider: providerOf(id, null), input: '', output: '', cacheRead: '', cacheWrite: '' };
  }
  // Add model, as typed (S.priceAdd).
  function addForm(P) {
    const h = S.ctx.h, { models, rateOf, nameOf } = P;
    const f = S.priceAdd, form = h('div', 'rules-price-editform rules-price-addform');
    form.dataset.group = 'price:add';
    const prov = h('select', 'field board-select');
    prov.dataset.act = 'price-add-provider'; prov.setAttribute('aria-label', 'Provider of the model');
    PROVIDERS.forEach(([k, t]) => { const o = h('option', null, t); o.value = k; o.selected = k === f.provider; prov.append(o); });
    prov.addEventListener('change', () => { f.provider = prov.value; });
    const same = h('select', 'field board-select');
    same.dataset.act = 'price-add-same'; same.setAttribute('aria-label', 'Same price as a model the table has');
    [['', 'Same price as…'], ...models.filter((m) => rateOf(m)).sort((a, b) => nameOf(a).localeCompare(nameOf(b))).map((m) => [m, nameOf(m)])]
      .forEach(([v, t]) => { const o = h('option', null, t); o.value = v; same.append(o); });
    same.addEventListener('change', () => {
      const r = same.value ? rateOf(same.value) : null;
      if (!r) return;
      RATES.forEach((k) => { f[k] = String(r[k]); });
      f.cacheWrite = num(r.cacheWrite) !== null && r.cacheWrite !== r.input * 1.25 ? String(r.cacheWrite) : '';
      draw();
    });
    form.append(h('strong', null, 'Add model'), priceField('price-add-model', 'Model ID, as sessions report it', f.model, (v) => { f.model = v; }, 'Model ID, as sessions report it'),
      priceField('price-add-name', 'Display name', f.name, (v) => { f.name = v; }, 'Display name'), prov,
      ...PRICE_KEYS.map(([k, t]) => priceMoney(`price-add-${k}`, t, f[k], (v) => { f[k] = v; }, k === 'cacheWrite' ? '1.25 × input' : '0')), same,
      button('Save model', 'btn-quiet', 'price-add-save', 'Save model for every project', () => addSave(P, f)),
      button('Cancel', 'btn-quiet', 'price-add-cancel', 'Close Add model with nothing saved', () => { fbClearMatch?.(S.d.repo, (k) => k.includes(':btn:price-add-save')); S.priceAdd = null; draw(); }));
    return form;
  }
  // Why Add model cannot save the model typed (f), or null. An ID another pack model has as an alias is refused first,
  // priced or not, as `conveyor.sh prices add` refuses it: the × by it in Other IDs, in Edit on that model,
  // takes it off (each model in P.models has Edit; only an alias seen or offered has a No price line). An
  // owner not in P.models (a fast mode, rates alone in Edit :fast, or an alias owner with no rates) has no Other IDs:
  // the refusal names the command.
  function addRefusal(P, f) {
    const m = f.model.trim(), n = f.name.trim(), v = PRICE_KEYS.map(([k]) => f[k].trim()), to = MODEL.test(m) ? P.packOf(m) : null;
    return !MODEL.test(m) ? 'Give the model ID, as sessions report it.'
      : to && !P.models.includes(to) ? `${m} is another ID of ${P.nameOf(to)}: first take it off with conveyor.sh prices alias ${to} remove ${m}.`
      : to ? `${m} is another ID of ${P.nameOf(to)}: first take it off Other IDs in Edit on ${P.nameOf(to)}.`
        : P.isModel(m) || (P.aliasTo.has(m) && !P.unrated(m)) ? `${m} is priced already: use Edit on it.`
          : !n || n.length > 60 ? 'Give a display name of up to 60 characters.' : v.slice(0, 3).some((x) => !x) ? 'Give the input, output and cache read prices.' : null;
  }
  // Save in Add model (addForm): sends the model typed (f), or says what is missing.
  function addSave(P, f) {
    const why = addRefusal(P, f), m = f.model.trim(), v = PRICE_KEYS.map(([k]) => f[k].trim());
    if (why) { say(why); return; }
    priceRun([['add', m, f.provider, f.name.trim(), ...v.slice(0, 3), ...(v[3] ? [v[3]] : [])]], () => { S.priceAdd = null; });
  }
  // The Plan view's Planner seat shows its model's price with these (parts/plan-page.js). They read num, list and S,
  // which panels/rules.js gives this part as it loads.
  window.RULES_PRICES = { priceFacts, pricesShown, packsShown, seatPrice, usd };
  window.DASH_APP.part('rules-prices', function (shared) {
    ({ MODEL, ROLES, PART, S, num, list, ctl, plural, say, run, button, draw, fbClearMatch } = shared);
    return { savedShown, shownCopy, standingShown, pickShown, splitShown, pricesShown, packsShown, pricesSavedFor, savePrices, seatPrice, packsOf, useMachine, presetsSavedFor, presetsShown, presetsAfter, priceWords, priceUndo, pricesSection, priceFacts, priceRowOf, addSave, exampleCost };
  });
})();
