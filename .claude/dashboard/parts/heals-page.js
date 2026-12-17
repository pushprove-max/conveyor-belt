// SPDX-License-Identifier: Apache-2.0
// The Self-heals tab (issue 1562, issue 3667): the self-heals workspace drawn from the Declined part's heals
// (panels/declined.js registers it), split into six Board v2 subribbon panes (SUBS.selfheals, parts/ct-shell-rules.js):
//   shared header: title, lede, "What is a self-heal?" (aboutEl, issue 1622), expiry pill, Rules › Self-heals link,
//     when the list was read, and the shared page note (S.note);
//   areas (Overview & Areas): compact 6-tile KPI strip (clickable tiles jump to filtered entries, or dropped for Harm)
//     plus Ready to batch (READY entries or more) and Below threshold area cards whose kind pills jump to filtered entries;
//   entries (Entries): dedicated full-height search, area and kind filters, sort, selection bar, paginated rows, and
//     master-detail triage split (an overlay drawer on narrow viewports or columns, ct-floor.css);
//   docs (Docs): existing area-grouped docs sweep queue in its own section pane (parts/heals-docs.js);
//   ssot (SSOT Drift): placeholder container ready for the SSOT Drift audit view;
//   tools (Checks & Auto-Fix): Check which are fixed (parts/heals-check.js), Fix comments (parts/heals-fix.js),
//     Audit self-heal patterns (parts/heals-audit.js), their run boxes, and the queued follow-up sort log;
//   dropped (Dropped & Harm): promoted Moved up to harm (30d) with stuck harm cards (Queue again) first, above a
//     filterable, paginated dropped history list (parts/heals-dropped.js).
// Active-list empty states render inside areas and entries only so docs, ssot, tools and dropped stay usable at 0
// active entries. A refresh updates each active pane in place: each row, area card, tile and chip stays the node it was.
// What heals (kindOf): cleanup, already guarded and harm (a real bug) are the judge's kinds; a self-heals entry's way
// of healing is its heal (healof, conveyor/lib/heals.sh, gives it in the snapshot), "not read" when it is none of the
// five ways (WAYS). An entry with no date or a project with no days shows "not read" for its days left and its age.
(() => {
  const DAY = 86400000, READY = 10, SOON = 7, LATELY = 7, HARMED = 30;
  const ROWS = 100;  // the entry rows drawn at first, and added by each Show more (drawEntries)
  const VIEWS = new Set(['areas', 'entries', 'docs', 'ssot', 'tools', 'dropped']);
  // Each kind in the order of its chip and its pills: [kind, name, chip label when it differs from the name].
  const KINDS = [['harm', 'Real bug', 'Real bugs'], ['wait', 'Waits longer'], ['again', 'Runs again'], ['text', 'Text fixes itself'], ['extra', 'Extra work only'],
    ['docs', 'Docs or comment'], ['cleanup', 'Cleanup'], ['guarded', 'Already guarded']];
  const NAMES = Object.fromEntries(KINDS.map(([k, name]) => [k, name]));
  // The five ways a self-heals failure heals: the five kinds after harm.
  const WAYS = new Set(KINDS.slice(1, 6).map(([k]) => k));
  const SORTS = [['leaves', 'Leaves soonest'], ['newest', 'Newest'], ['seen', 'Seen most'], ['area', 'Area']];
  const NOT_READ = 'not read';
  const RULES_AT = { view: 'settings', group: 'automation' };  // where Rules › Self-heals opens (headEl, drawHead)
  const CARDS_DOC ='https://github.com/pushprove-max/conveyor-belt/blob/main/docs/cards.md#harm-or-self-heals';
  // What the owner did here, through every redraw: the search, sort, area and kind filters, the row shown in the detail
  // panel, the rows checked, the entries moved or dropped here (gone: hidden until a snapshot no longer lists them), the
  // last answer of the host (note), dropped history filters and revealed page limit (dropQ, dropWhy, dropLimit, reset
  // when Show picks another project, dropScope). tile: the tile pressed (seen, leaving or unchanged), else null.
  // pill: the area card's kind pill pressed ({ id, repo, area, kind }), else null; it sets kind and area too. sheet: the batch sheet open, else null.
  const S = { q: '', sort: 'leaves', kind: 'all', area: 'all', tile: null, pill: null, sel: null, detailOpen: false, checked: new Set(), gone: new Set(), note: '', dropQ: '', dropWhy: 'all', dropLimit: null, dropScope: null, aboutOpen: false, busy: false, ctx: null, m: null, at: null, el: null, sheet: null, drawnView: null };
  function viewNow(ctx) {
    const root = document.documentElement.dataset;
    if (root.ctDest === 'selfheals' && VIEWS.has(root.ctSub)) return root.ctSub;
    const v = ctx.param('view');
    if (VIEWS.has(v)) return v;
    return ctx.param('list') === 'docs' ? 'docs' : 'areas';
  }
  function openView(view) {
    S.ctx.params({ view, list: null });
    if (S.drawnView !== view) S.ctx.redraw();
  }
  const STACK_MAX = 900, SPLIT_MAX = 820;
  const OV = () => window.CT_OVERLAYS;
  const liveCtl = (el) => Boolean(el) && el.isConnected && !el.disabled && !el.closest('[hidden]');
  // The list's scroll as a drawer opens (the window's and each scrolled box the page is in), put back when it closes:
  // a wheel on the backdrop, or a focus that goes back to the opener, must not leave the list somewhere else.
  function holdScroll() {
    const els = [];
    for (let e = S.el; e; e = e.parentElement) if (e.scrollTop) els.push([e, e.scrollTop]);
    const x = window.scrollX, y = window.scrollY;
    return () => {
      if (window.scrollX !== x || window.scrollY !== y) window.scrollTo(x, y);
      els.forEach(([e, top]) => { if (e.isConnected) e.scrollTop = top; });
    };
  }
  const scopeOf = (ctx) => ctx.only() || '';
  const list = (v) => (Array.isArray(v) ? v : []);
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  const plural = (k, one, many) => `${k} ${k === 1 ? one : many}`;
  const keyOf = (e) => `${e.repo}:${e.id}`;
  const MARKS = /^(?:\[[^\]]*\]\s*)*/;
  const PLACE = /[A-Za-z0-9_./-]+:[0-9]+(?:[–-][0-9]+)?/;
  const text = (e) => String(e.finding || '');
  // A finding's or a reason's words s, of entry e, drawn into el as the Declined panel draws a finding (app.js
  // findingText): a sentence a line, text in backticks and bare file paths as code spans, no backtick shown. A file and
  // line is a link to GitHub, unless linkless (text inside a button, where a link would also open the row).
  const said = (el, s, e, linkless) => {
    const T = window.DASH_APP.text, t = String(s || '');
    return T.fill(el, t, linkless ? null : e.repoUrl, new Set(T.pathsIn(t)), 'declined');
  };
  // Its level, of the marks that lead it (after an audit's number, R1, which may come first).
  const levelOf = (e) => { const m = /\[P([0-3])\]/.exec(MARKS.exec(text(e).replace(/^R[0-9]+\s+/, ''))[0]); return m ? `P${m[1]}` : null; };
  const placeOf = (s) => { const m = PLACE.exec(String(s || '')); return m ? m[0] : null; };
  // Its proof: after "Proof:", or an audit's "- How:" section, up to the audit's next section (- Fix:, - Test:, - Raised on).
  const proofOf = (e) => { const m = /(?:\bproof:|\s- how:)\s*([\s\S]+?)(?=\s+- (?:fix:|test:|raised on\b)|$)/i.exec(text(e)); return m ? m[1].trim() : null; };
  // An audit's fix: its "- Fix:" section, up to its next.
  const fixOf = (e) => { const m = /\s- fix:\s*([\s\S]+?)(?=\s+- (?:test:|raised on\b)|$)/i.exec(text(e)); return m ? m[1].trim() : null; };
  const isAudit = (e) => /^R[0-9]+\s/.test(text(e).replace(MARKS, ''));
  // The finding without its marks, audit number, place (an audit quotes it in backticks) and Proof or audit sections:
  // what it says is wrong. A place in backticks goes with all it quotes (`file:12 (t_case)`). The row shows only the
  // first place as its place, so each other place the quote names (`a.sh:3, b.sh:9`) goes after what it says, at the
  // end of the title, which wraps on a narrow row: "... (also at `b.sh:9`)".
  const leadOf = (e) => {
    const s = text(e).replace(MARKS, '').replace(/^R[0-9]+\s+/, '').replace(MARKS, '');
    const m = /^(?:`([A-Za-z0-9_./-]+:[0-9]+(?:[–-][0-9]+)?[^`]*)`|[A-Za-z0-9_./-]+:[0-9]+(?:[–-][0-9]+)?):?\s+/.exec(s);
    return { s, m, more: m && m[1] ? (m[1].match(new RegExp(PLACE.source, 'g')) || []).slice(1) : [] };
  };
  // lead: leadOf(e), when the caller has it already.
  const titleOf = (e, lead = leadOf(e)) => {
    const { s, m, more } = lead;
    const what = (m ? s.slice(m[0].length) : s).replace(/(?:[.:;]?\s*\bproof:|\s+- (?:how|fix|test):)[\s\S]*$/i, '').trim();
    return what ? what + (more.length ? ` (also at ${more.map((p) => `\`${p}\``).join(', ')})` : '') : text(e);
  };
  // Where a finding came from: its issue, or its card when it has no GitHub issue (issue 0).
  const fromOf = (e) => (e.issue ? `#${e.issue}` : `card ${e.card || NOT_READ}`);
  const kindOf = (e) => {
    if (e.effect === 'cleanup' || e.effect === 'harm') return e.effect;
    if (e.effect === 'already guarded') return 'guarded';
    if (e.effect !== null && e.effect !== undefined && e.effect !== 'self-heals') return null;
    return WAYS.has(e.heal) ? e.heal : null;
  };
  // An area label as a card names it: its group (the part before a slash, else the whole name) and its name, the
  // label's prefix ("area:") cut off. areaHead draws them as a heading, the group only when it is not the name again.
  const areaOf = (a) => {
    if (typeof a !== 'string' || !a) return { group: 'No area', name: 'No area' };
    const n = a.replace(/^[^:/]*:/, ''), i = n.indexOf('/');
    return i > 0 ? { group: S.ctx.cap(n.slice(0, i)), name: n.slice(i + 1) } : { group: S.ctx.cap(n), name: n };
  };
  const areaHead = (place) => [...(place.group.toLowerCase() === place.name.toLowerCase() ? [] : [h('span', 'sh-group', place.group)]), h('strong', null, place.name)];
  const areaLabel = (a) => { const p = areaOf(a); return p.group.toLowerCase() === p.name.toLowerCase() ? p.name : `${p.group} › ${p.name}`; };
  // Each entry with what the page reads from it: its age and days left count from its last sighting, else its time. A
  // Real bug (kind harm) stays: it never expires (healsexpiry(), conveyor/lib/heals.sh), so it has no days left.
  function entryOf(e, x, now) {
    const days = num(x.days), at = Date.parse(e.seen || e.time), ok = Number.isFinite(at), kind = kindOf(e), stays = kind === 'harm', lead = leadOf(e);
    const age = ok ? Math.max(0, (now - at) / DAY) : null;
    return { e, x, key: keyOf(e), days, age, stays, left: ok && days !== null && !stays ? Math.max(0, Math.ceil(days - age)) : null, kind,
      level: levelOf(e), title: titleOf(e, lead), place: placeOf(text(e)), also: lead.more, seen: num(e.sightings) || 0, time: Date.parse(e.time) || 0 };
  }
  const listsOf = (d) => list(d && d.heals).filter((x) => x && typeof x === 'object');
  function model(d, now) {
    const lists = listsOf(d);
    return { lists, now, many: new Set(lists.map((x) => x.repo)).size > 1,
      es: lists.flatMap((x) => list(x.entries).filter((e) => e && !S.gone.has(keyOf(e))).map((e) => entryOf(e, x, now))),
      docs: lists.flatMap((x) => list(x.docs && x.docs.entries).filter(Boolean).map((e) => entryOf(e, { days: null }, now))),
      dropped: lists.flatMap((x) => list(x.dropped).filter((e) => e && e.dropped)) };
  }
  const daysSaid = (m) => {
    const ds = Array.from(new Set(m.lists.map((x) => num(x.days)).filter((v) => v !== null))).sort((a, b) => a - b);
    return ds.length ? ds.join(' or ') : null;
  };
  const matches = (r) => {
    const q = S.q.trim().toLowerCase().replace(/^#/, '');
    return !q || [text(r.e), r.e.card, r.e.issue ? String(r.e.issue) : ''].some((s) => String(s || '').toLowerCase().includes(q));
  };
  const byLeft = (a, b) => (a.left === null) - (b.left === null) || (a.left || 0) - (b.left || 0) || b.time - a.time;
  const SORT = {
    leaves: byLeft,
    newest: (a, b) => b.time - a.time,
    seen: (a, b) => b.seen - a.seen || byLeft(a, b),
    area: (a, b) => (!a.e.area) - (!b.e.area) || String(a.e.area || '').localeCompare(String(b.e.area || '')) || byLeft(a, b),
  };
  // What each tile counts, and so what a click on it shows (issue 1691): the one test for both, so they cannot differ.
  // An entry with no sighting date is not in Seen again; one with no days left is not in Leave in 7 days.
  const TILES = {
    seen: (r, m) => r.seen > 0 && Date.parse(r.e.seen) >= m.now - LATELY * DAY,
    leaving: (r) => r.left !== null && r.left <= SOON, unchanged: (r) => chk.marked(r.e),
  };
  // The moves up to harm of the last HARMED days: the dropped record's harm entries, and the entries (on the list, or
  // dropped again) whose expired mark is a move up to harm, as a review listed them again after it (each with that
  // mark as its dropped record, to draw it the same way). Only the moves whose card has not landed or closed (issue
  // 2619: the snapshot's ended on the mark): a finished one leaves the tile and stays where it is (in Dropped entries, or on the list if a later review put it back). again: false, an expired mark.
  const harmMark = (e) => [e.dropped, e.expired].find((x) => x && x.why === 'harm');
  const harmsOf = (m) => m.dropped.concat(m.lists.flatMap((x) => list(x.entries).filter(Boolean)))
    .map((e) => ({ e, mark: harmMark(e) }))
    .filter(({ mark }) => mark && mark.ended !== true && Date.parse(mark.time) >= m.now - HARMED * DAY)
    .map(({ e, mark }) => ({ ...e, dropped: mark, again: mark === e.dropped }));
  const TILE_SAID = { seen: `seen again, last ${LATELY} days`, leaving: `leave in ${SOON} days`, unchanged: 'fixed, file unchanged' };
  // An area card's kind pill counts the entries of one project, area and kind: no area and kind not read are '' here.
  const pillId = (repo, area, kind) => `${repo}|${area || ''}|${kind || ''}`;
  // The rows shown in the Entries pane: filtered by search, area, kind, tile or area+kind pill, and sorted.
  const shown = (m) => m.es.filter((r) => matches(r) && (S.kind === 'all' || r.kind === S.kind)
    && (S.area === 'all' || (r.e.area || '') === S.area)
    && (!TILES[S.tile] || TILES[S.tile](r, m)) && (!S.pill || pillId(r.e.repo, r.e.area, r.kind) === S.pill.id)).sort(SORT[S.sort]);

  // ---- small marks ----
  const h = (...a) => S.ctx.h(...a);
  const pTag = (level) => { const t = h('span', `sh-p${level === 'P0' || level === 'P1' ? ' is-high' : ''}`, level || 'P?'); if (!level) t.title = 'level not read'; return t; };
  const kindPill = (kind) => { const p = h('span', `sh-kind sh-k-${kind || 'none'}`, kind ? NAMES[kind] : `kind ${NOT_READ}`); p.dataset.kind = kind || ''; return p; };
  // The judge's reason and the proof of entry e, each a line under a row that has no detail panel (a Docs row, a batch
  // sheet row, a dropped entry); none for one it does not give.
  const notesOf = (e) => {
    const proof = proofOf(e), out = [];
    if (e.why) out.push(said(h('p', 'sh-fix sh-note-why'), `Why: ${e.why}`, e));
    if (proof) out.push(said(h('p', 'sh-fix sh-note-proof'), `Proof: ${proof}`, e));
    return out;
  };
  // The page's note (S.note), often a host's answer: drawn as a finding's text is (said, linkless: it may name more
  // than one project), its backticks as code spans; drawn anew only when it changed.
  const noteTo = (el) => { if (el.dataset.said !== S.note) { el.dataset.said = S.note; el.replaceChildren(); said(el, S.note, {}, true); } };
  // A Real bug does not expire, but Drop now (heals drop) can still take it off the list.
  const STAYS = 'does not expire';
  const daysLeft = (r) => (r.stays ? STAYS : r.left === null ? NOT_READ : `${r.left} d left`);
  // The detail's top pill and its last history step, in the same three cases as daysLeft.
  const leavesIn = (r) => (r.stays ? STAYS : r.left === null ? `leaves in: ${NOT_READ}` : `leaves in ${plural(r.left, 'day', 'days')}`);
  const leavesStep = (r) => (r.stays ? 'A Real bug does not expire: it stays on the list until it is fixed or dropped' : r.left === null ? `Leaves the list: ${NOT_READ}` : `Leaves the list in ${plural(r.left, 'day', 'days')} unless it is seen again`);
  // The days left of the days an entry may stay unseen, as a ring: amber at SOON days or less; none for one not read.
  function ring(r) {
    const box = h('span', `sh-left${r.left !== null && r.left <= SOON ? ' is-soon' : ''}`), NS = 'http://www.w3.org/2000/svg';
    if (r.left !== null && r.days) {
      const svg = document.createElementNS(NS, 'svg'), c = 2 * Math.PI * 8;
      svg.setAttribute('viewBox', '0 0 20 20'); svg.setAttribute('class', 'sh-ring'); svg.setAttribute('aria-hidden', 'true');
      [['sh-ring-track', c], ['sh-ring-left', c * Math.min(1, r.left / r.days)]].forEach(([cls, len]) => {
        const o = document.createElementNS(NS, 'circle');
        o.setAttribute('cx', '10'); o.setAttribute('cy', '10'); o.setAttribute('r', '8'); o.setAttribute('class', cls);
        o.setAttribute('stroke-dasharray', `${len.toFixed(2)} ${c.toFixed(2)}`);
        svg.append(o);
      });
      box.append(svg);
    }
    box.append(h('span', 'sh-left-n', daysLeft(r)));
    return box;
  }

  // ---- the title line and the tiles ----
  // "What is a self-heal?" (issue 1622): closed at first, so the list stays at the top; S.aboutOpen keeps it open
  // through each redraw. Its words follow docs/cards.md, "Harm or self-heals". days: the Rules setting, else null.
  const dropSaid = (days) => `An entry that nobody fixes, files in a batch card or sees again for ${days ? `${days} days` : 'the days of the setting'} leaves the list. The days are the Rules setting Self-heals expiry. A Real bug does not expire: it stays until it is fixed or dropped. The dropped entries keep each entry that leaves.`;
  function aboutEl() {
    const box = h('details', 'sh-about'), sum = h('summary', null, 'What is a self-heal?');
    sum.dataset.focus = 'about';
    box.open = S.aboutOpen;
    box.addEventListener('toggle', () => { S.aboutOpen = box.open; });
    const ul = h('ul', 'sh-about-list');
    [['what', 'A self-heal is a failure that fixes itself: a card waits longer, a step runs again, or wrong text is corrected at the next poll or turn. Nothing stays broken.'],
      ['harm', 'The judge sorts each review finding that it accepts by what its failure does. A harm finding gets a follow-up card at once. Harm is: data is lost or written wrong, wrong code lands or pushes, a check passes that should fail, the belt is stuck until a person frees it, a step stops and nobody is told, private text is published, or a security hole opens.'],
      ['kinds', 'Three kinds come to this list: Self-heals; Cleanup, when the fix changes nothing that the code does; and Already guarded, when another check already stops the bad result. The list also keeps Real bugs that wait for you: harm findings that got no follow-up card.'],
      ['round', 'A finding on this list does not stop a card and gets no fix round. Batch cards, filed from this page, fix the entries of an area, in as many cards as the build machine makes of them.'],
      ['drop', dropSaid(null)],
      ['logs', 'A finding seen in real logs or records is harm, also when it heals itself. A finding with no kind is harm.'],
    ].forEach(([k, text]) => { const li = h('li', null, text); li.dataset.about = k; ul.append(li); });
    const more = h('p', 'sh-about-more');  // Harm or self-heals: the help dialog on index.html (parts/heals-help.js)
    more.append('The full rules: ', help.control(ul), ' in docs/cards.md.');
    box.append(sum, ul, more);
    return box;
  }
  function headEl() {
    const ctx = S.ctx, box = h('div', 'sh-head'), side = h('div', 'sh-head-side');
    const title = h('div', 'sh-head-main');
    title.append(h('h3', 'sh-title', 'Self-heals list'), h('p', 'sh-lede', 'Real findings whose failure heals by itself: a card waits longer, a step runs again, or text is wrong until the next turn. Conveyor does not build them one by one. Fix them in batch cards for each area, or move one up to harm when it shows up in real logs. The Real bugs here wait for you until they are fixed or dropped.'));
    title.append(aboutEl());
    const pill = h('span', 'sh-pill');
    const link = h('a', 'btn btn-quiet sh-rules', 'Rules › Self-heals');
    link.addEventListener('click', (ev) => {
      if (ev.button || ev.ctrlKey || ev.metaKey || ev.shiftKey || ev.altKey) return; ev.preventDefault();  // a new tab or window opens it as a link
      // The Rules view (settings, its second name: parts/rules-studio.js) at the Automation group, which holds the
      // expiry setting (?group=, read by rules-rows.js at the Rules panel's draw, its search cleared). Both go in the
      // jump's new address alone (goTo's set): put in this one, Back brought them back here.
      ctx.goTo('rules', RULES_AT);
    });
    side.append(pill, link, h('p', 'sh-read'));
    box.append(title, side);
    return box;
  }
  // The shared header's values: the expiry days, the Rules › Self-heals link, and when the list was read.
  function drawHead(m) {
    const ctx = S.ctx, head = S.parts.head, days = daysSaid(m), side = head.querySelector('.sh-head-side');
    // Rules › Self-heals opened in a new tab: the Rules view (?view=settings, parts/rules-studio.js) at the group that holds
    // the expiry setting (?group=automation, rules-rows.js), for the project Show picked (?project= and ?repo=, as setProject writes
    // them), so it opens that project's rules, not the project choice. Written at each draw: Show may change.
    const only = ctx.param('project');
    ctx.setAttr(head.querySelector('.sh-rules'), 'href', ctx.panelHref('rules', { ...RULES_AT, project: only, repo: only }));
    ctx.setText(head.querySelector('.sh-pill'), days ? `An entry leaves after ${days} days unseen, a Real bug does not expire` :`Days an entry stays: ${NOT_READ}`);
    ctx.setText(head.querySelector('[data-about="drop"]'), dropSaid(days));
    const at = S.at === null ? null : new Date(S.at).toISOString().replace(/\.\d{3}Z$/, 'Z'), read = side.querySelector('.sh-read');
    read.hidden = at === null;
    if (at !== null && read.dataset.at !== at) { read.dataset.at = at; if (read.lastChild) read.lastChild.replaceWith(ctx.since(at, ' ago')); else read.append('List read ', ctx.since(at, ' ago')); }
  }
  // When the sort of the queued follow-ups last ran and how many it moved (each project's sorted), or that it has not:
  // drawn in the Checks & Auto-Fix pane (tools) so the daily header stays compact.
  function sortedOf(lists, ctx) {
    const many = new Set(lists.map((x) => x.repo)).size > 1;
    return lists.map((x) => {
      const s = x.sorted, line = h('p', 'sh-sorted');
      if (many) line.append(ctx.tag(x.repo), ' ');
      if (s && s.time) line.append('The sort of the queued follow-ups ran ', ctx.since(s.time, ' ago'), `, and moved ${s.moved} of ${s.items} to the lists${s.failed ? ` (its judge failed: ${s.failed})` : ''}.`);
      else line.append('The sort of the queued follow-ups has not run yet.');
      return line;
    });
  }
  // Clickable KPI tiles jump to filtered Entries (on: all entries; seen, leaving, unchanged: filtered) or Dropped & Harm (harm).
  const TILE_LIST = [['on', 'On the list', '', true], ['ready', 'Ready to batch', '', false], ['seen', `Seen again, last ${LATELY} days`, 'ok', true],
    ['leaving', `Leave in ${SOON} days`, 'warn', true], ['harm', `Moved up to harm, ${HARMED} days`, 'bad', true], ['unchanged', 'Fixed, file unchanged', 'warn', true]];
  function tilesEl() {
    const box = h('div', 'sh-tiles');
    TILE_LIST.forEach(([k, label, tone, clickable]) => {
      const t = h(clickable ? 'button' : 'div', `sh-tile${tone ? ` is-${tone}` : ''}`);
      t.dataset.tile = k;
      t.append(h('span', 'sh-tile-label', label), h('span', 'sh-tile-n'), h('span', 'sh-tile-sub'));
      if (clickable) {
        t.type = 'button'; t.dataset.focus = `tile:${k}`;
        t.addEventListener('click', () => jumpTile(k));
      }
      box.append(t);
    });
    return box;
  }
  // Each tile's count and line under it, written in its kept nodes.
  function drawTiles(m) {
    const areas = areasOf(m.es), days = daysSaid(m) || NOT_READ;
    // A card with no GitHub issue (issue 0) adds no issue.
    const issues = new Set(m.es.filter((r) => r.e.issue && !isAudit(r.e)).map((r) => r.e.issue)), audits = new Set(m.es.filter((r) => r.e.issue && isAudit(r.e)).map((r) => r.e.issue));
    const said = { on: [m.es.length, `from ${plural(issues.size, 'issue', 'issues')} and ${plural(audits.size, 'audit', 'audits')}`],
      ready: [areas.filter((a) => a.rs.length >= READY).length, `areas with ${READY} or more entries`],
      seen: [m.es.filter((r) => TILES.seen(r, m)).length, `a sighting resets its ${days} days`],
      leaving: [m.es.filter((r) => TILES.leaving(r, m)).length, 'kept in Dropped, never erased'],
      harm: [harmsOf(m).length, 'seen in real logs'], unchanged: [m.es.filter((r) => TILES.unchanged(r, m)).length, 'the check says fixed; read these'] };
    Array.from(S.parts.tiles.children).forEach((t) => {
      const [n, sub] = said[t.dataset.tile];
      S.ctx.setText(t.children[1], String(n));
      S.ctx.setText(t.children[2], sub);
      if (t.tagName === 'BUTTON') S.ctx.setAttr(t, 'aria-pressed', String(S.tile === t.dataset.tile));
    });
  }
  // Jump from a KPI tile on Overview & Areas into Dropped & Harm (harm) or Entries (all or filtered).
  function jumpTile(k) {
    if (k === 'harm') { S.tile = null; openView('dropped'); return; }
    S.tile = k === 'on' ? null : k;
    S.pill = null;
    S.area = 'all';
    if (k === 'on') S.kind = 'all';
    openView('entries');
  }
  // Clear or change the active tile filter while already in Entries.
  function pickTile(k) {
    S.tile = k;
    if (S.pill) { S.pill = null; S.kind = 'all'; S.area = 'all'; }
    drawEntries();
  }

  // ---- the area cards ----
  function areasOf(rs) {
    const by = new Map();
    rs.forEach((r) => { const k = `${r.e.repo}|${r.e.area || ''}`; if (!by.has(k)) by.set(k, { repo: r.e.repo, area: r.e.area || null, rs: [] }); by.get(k).rs.push(r); });
    return Array.from(by.values()).sort((a, b) => b.rs.length - a.rs.length || (!a.area) - (!b.area) || String(a.area).localeCompare(String(b.area)));
  }
  function ageBar(a) {
    // Each entry counts in the part whose legend names its age (ageParts(), parts/heals-cards.js). A Real bug does not
    // expire, so it is in no part: its share of the bar stays empty, and the label counts it apart.
    const { parts, unread, stay, unit, ends } = window.DASH_APP.use('heals-cards').ageParts(a.rs, num(a.rs[0] && a.rs[0].days));
    const names = !unit ? ['young', 'middle', 'leaving soon'] : [`0–${ends[0]} ${unit}s`, `${ends[0]}–${ends[1]} ${unit}s`, `${plural(ends[1], unit, `${unit}s`)} or more, leaving soon`];
    const wrap = h('div', 'sh-age-wrap'), bar = h('div', 'sh-age'), legend = h('ul', 'sh-legend');
    bar.setAttribute('role', 'img');
    bar.setAttribute('aria-label', `Age: ${parts.map((n, i) => `${n} of ${names[i]}`).join(', ')}${unread ? `, ${unread} ${NOT_READ}` : ''}${stay ? `, no expiry: ${plural(stay, 'Real bug', 'Real bugs')}` : ''}`);
    parts.forEach((n, i) => {
      const seg = h('span', `sh-age-${i}`);
      seg.style.width = `${a.rs.length ? (n * 100) / a.rs.length : 0}%`;
      bar.append(seg);
      const li = h('li', null);
      li.append(h('span', `sh-dot sh-age-${i}`), names[i]);
      legend.append(li);
    });
    wrap.append(bar, legend);
    return wrap;
  }
  // An area card, by its project and area (render's ctx.list): made once, its count, age bar, kind pills and foot
  // written in place by fillArea. Its buttons read the entries of now when pressed.
  const areaRows = (es, repo, area) => es.filter((r) => r.e.repo === repo && (r.e.area || null) === area);
  function areaCard(a, many) {
    const card = h('article', 'sh-area'), place = areaOf(a.area);
    card.dataset.area = a.area || '';
    const top = h('div', 'sh-area-top'), name = h('div', 'sh-area-name');
    name.append(...areaHead(place));
    if (many) name.append(S.ctx.tag(a.repo));
    top.append(name, h('span', 'sh-area-n'));
    const review = h('button', 'btn sh-area-batch', 'Review batch');
    review.type = 'button'; review.dataset.act = 'heals-batch';
    review.addEventListener('click', () => openSheet('batch', a.repo, a.area, areaRows(S.m.es, a.repo, a.area).sort(byLeft).map((r) => r.key)));
    card.append(top, h('div', 'sh-age-wrap'), h('div', 'sh-pills'), h('p', 'sh-area-foot'), review);
    return card;
  }
  function fillArea(card, a) {
    const ctx = S.ctx, n = a.rs.length, kinds = new Map(), [top, age, pills, foot, review] = card.children;
    a.rs.forEach((r) => kinds.set(r.kind, (kinds.get(r.kind) || 0) + 1));
    ctx.setText(top.lastChild, String(n));
    swap(age, ageBar(a));
    // A pill is a button: its kind and its count are two parts (ct-floor.css spaces them), and a click filters the entries
    // to what it counts (a second click ends the filter).
    ctx.list(pills, KINDS.concat([[null]]).map(([k]) => k).filter((k) => kinds.has(k)), (k) => k || '', (k) => {
      const id = pillId(a.repo, a.area, k), p = h('button', `sh-kind sh-k-${k || 'none'}`), label = k ? NAMES[k] : `kind ${NOT_READ}`;
      p.type = 'button'; p.dataset.kind = k || ''; p.dataset.pill = id; p.dataset.focus = `pill:${id}`;
      p.append(h('span', 'sh-kind-name', label), h('span', 'sh-kind-n'));
      p.addEventListener('click', () => pickPill({ id, repo: a.repo, area: a.area, kind: k }, true));
      return p;
    }, (p, k) => {
      // The parts' text holds no space, so a screen reader is given the name with one.
      ctx.setAttr(p, 'aria-label', `${k ? NAMES[k] : `kind ${NOT_READ}`}: ${kinds.get(k)}`);
      ctx.setAttr(p, 'aria-pressed', String(!!S.pill && S.pill.id === p.dataset.pill));
      ctx.setText(p.lastChild, String(kinds.get(k)));
    });
    ctx.toggle(foot, 'is-ready', n >= READY);
    ctx.setText(foot, n >= READY ? '✓ Ready to batch' : `${READY - n} more to batch`);
    ctx.toggle(review, 'btn-primary', n >= READY);
  }
  // Press a kind pill on an area card (jump: true opens Entries filtered to that area and kind), or clear it in Entries.
  function pickPill(p, jump = false) {
    S.pill = p;
    if (p) S.tile = null;
    S.kind = p ? p.kind : 'all';
    S.area = p ? (p.area || '') : 'all';
    if (jump && p) openView('entries');
    else drawEntries();
  }

  // ---- the entries: toolbar, rows, detail panel, selection bar ----
  function toolbar() {
    const bar = h('div', 'sh-tools'), q = h('input', 'sh-search'), areaSel = h('select', 'sh-sort sh-area-filter'), sort = h('select', 'sh-sort'), chips = h('div', 'sh-chips');
    q.type = 'search'; q.value = S.q; q.placeholder = 'Search finding, file or card'; q.dataset.focus = 'entries-search';
    q.setAttribute('aria-label', 'Search the entries by finding, file or card');
    q.addEventListener('input', () => { S.q = q.value; drawEntries(); });
    areaSel.setAttribute('aria-label', 'Filter the entries by area');
    areaSel.addEventListener('change', () => { S.area = areaSel.value; S.pill = null; drawEntries(); });
    sort.setAttribute('aria-label', 'Sort the entries');
    SORTS.forEach(([k, label]) => { const o = h('option', null, label); o.value = k; o.selected = S.sort === k; sort.append(o); });
    sort.addEventListener('change', () => { S.sort = sort.value; drawEntries(); });
    chips.setAttribute('role', 'group'); chips.setAttribute('aria-label', 'Show the entries of one kind');
    const al = h('label', 'sh-sort-label', 'Area '), sl = h('label', 'sh-sort-label', 'Sort ');
    al.append(areaSel); sl.append(sort);
    bar.append(q, al, sl, chips);
    return bar;
  }
  function drawAreaSelect(m) {
    const areas = Array.from(new Set(m.es.map((r) => r.e.area || ''))).sort((a, b) => (!a) - (!b) || a.localeCompare(b));
    const opts = [['all', 'All areas'], ...areas.map((a) => [a, areaLabel(a)])];
    S.ctx.list(S.parts.areaSelect, opts, ([k]) => k, ([k, label]) => {
      const o = h('option', null, label);
      o.value = k;
      return o;
    }, (o, [, label]) => S.ctx.setText(o, label));
    if (S.parts.areaSelect.value !== S.area) S.parts.areaSelect.value = S.area;
  }
  // The kind chips, each kept by its kind: its count and whether it is pressed are written in place.
  function drawChips(m) {
    const by = new Map();
    m.es.forEach((r) => { if (r.kind) by.set(r.kind, (by.get(r.kind) || 0) + 1); });
    S.ctx.list(S.parts.chips, [['all', 'All']].concat(KINDS.map(([k, name, chip]) => [k, chip || name])), ([k]) => k, ([k, label]) => {
      const b = h('button', `sh-chip sh-k-${k}`);
      b.type = 'button'; b.dataset.kind = k; b.dataset.focus = `chip:${k}`;
      b.append(h('span', 'sh-dot', ''), `${label} `, h('span', 'sh-chip-n'));
      b.addEventListener('click', () => { S.kind = k; S.pill = null; drawEntries(); });
      return b;
    }, (b, [k]) => {
      S.ctx.setAttr(b, 'aria-pressed', String(S.kind === k));
      S.ctx.setText(b.lastChild, String(k === 'all' ? m.es.length : by.get(k) || 0));
    });
  }
  // An entry's row, by its key (drawEntries' ctx.list): made once, and fillRow writes what it shows in place. Its
  // check box and its click read only its key and S.
  function rowEl(r) {
    const li = h('li', 'sh-row'), box = h('input', 'sh-check'), open = h('button', 'sh-open'), main = h('div', 'sh-row-main');
    box.type = 'checkbox'; box.dataset.focus = `check:${r.key}`; open.dataset.focus = `open:${r.key}`;
    box.addEventListener('change', () => { if (box.checked) S.checked.add(r.key); else S.checked.delete(r.key); drawEntries(); });
    open.type = 'button';
    open.append(h('span'), h('span'));
    main.append(open, h('p'));
    li.append(box, main, h('span'));
    li.addEventListener('click', (ev) => {
      if (ev.target === box || ev.target.closest('.sh-row-meta button')) return;
      S.sel = r.key;
      if (isStacked() && OV()) S.detailOpen = true;
      drawEntries();
    });
    return li;
  }
  // Content signature for an active row: every input that fillRow renders besides selection and checkbox state, so
  // clicking a row or toggling a checkbox skips rebuilding unchanged titles, metadata, chips and SVG rings.
  function rowSig(r, many) {
    const e = r.e, c = e.check && typeof e.check === 'object' ? [e.check.verdict ?? null, e.check.time ?? null, window.DASH_APP.form()] : null;
    const f = e.fix && typeof e.fix === 'object' && e.fix.result === 'open' ? fix.chipsOf(e.fix, fix.lineOf(e)) : null;
    return JSON.stringify([text(e), r.kind, e.area || '', fromOf(e), many ? e.repo ?? '' : false, r.seen, r.left, r.days, r.kind === 'harm' ? S.busy : false, c, f]);
  }
  function fillRow(li, r, many) {
    const ctx = S.ctx, [box, main, left] = li.children, open = main.firstChild, on = S.sel === r.key;
    ctx.toggle(li, 'is-selected', on);
    ctx.setAttr(open, 'aria-current', on ? 'true' : null);
    if (box.checked !== S.checked.has(r.key)) box.checked = S.checked.has(r.key);
    const sig = rowSig(r, many);
    if (li.dataset.rowSig === sig) return;
    ctx.setAttr(box, 'aria-label', `Select: ${r.title}`);
    ctx.setAttr(open, 'title', text(r.e).replace(/`/g, ''));
    swap(open.firstChild, pTag(r.level));
    swap(open.lastChild, said(h('span', 'sh-row-title'), r.title, r.e, true));
    const meta = h('p', 'sh-row-meta');
    meta.append(...chk.rowChips(r.e), ...fix.rowChips(r.e), kindPill(r.kind), h('code', 'sh-at', r.place || `file ${NOT_READ}`), h('span', 'sh-row-area', r.e.area || 'No area'), h('span', 'sh-from', `from ${fromOf(r.e)}`), ...(many ? [S.ctx.tag(r.e.repo)] : []));
    if (r.seen) { const seen = S.ctx.text.count(`${r.seen}×`, 'seen', 'ok'); seen.classList.add('sh-seen'); meta.append(seen); } // a count tile
    if (r.kind === 'harm') { const b = h('button', 'btn', 'Queue harm card'); b.type = 'button'; b.dataset.act = 'harm'; b.dataset.key = 'queue'; b.disabled = S.busy; meta.append(ctx.twice(b, 'spend', 'Click again to file its own follow-up card', () => { const c = S.m.es.find((x) => x.key === r.key); if (c) send([c], 'harm'); })); } // a Real bug row's Queue harm card (heals harm <id>, as the panel's): its meta is written in place (patch) and it is keyed, so an armed one stays when a chip comes before it
    if (r.kind === 'harm' && main.lastChild.className === 'sh-row-meta') patch(main.lastChild, Array.from(meta.childNodes)); else swap(main.lastChild, meta);
    swap(left, ring(r));
    li.dataset.rowSig = sig;
  }
  // The control that has the focus (its data-focus), and the focus given back to the control drawn in its place: a row,
  // a chip, a tool action, or the summary or guide link of "What is a self-heal?" that the owner works from the
  // keyboard keeps the focus when the list or the page is drawn again.
  const focusOf = () => { const a = document.activeElement; return a && a.dataset && a.closest('.sh-entries, .sh-about, .sh-tiles, .sh-areas, .sh-pane-tools, .sh-pane-dropped') ? a.dataset.focus || null : null; };
  const refocus = (k) => {
    const el = k && Array.from(S.el.querySelectorAll('[data-focus]')).find((x) => x.dataset.focus === k && liveCtl(x));
    if (el && document.activeElement !== el) S.ctx.focusQuiet(el);
  };
  function drawEntries() {
    const m = S.m, p = S.parts, k = focusOf(), ctx = S.ctx;
    noteTo(p.note);
    const empty = m.es.length === 0;
    p.entriesEmpty.hidden = !empty;
    p.entriesWork.hidden = empty;
    if (empty) {
      if (S.detailOpen || detailShown()) closeDetail(true);
      return;
    }
    const rs = shown(m);
    drawAreaSelect(m);
    drawChips(m);
    // Each clear control has its key: one kept through a refresh is the control of the same filter, and reads S.
    redo(p.filter, '', () => {
      if (S.tile) {
        const x = h('button', 'btn btn-quiet sh-filter-clear', '× clear');
        x.type = 'button'; x.dataset.focus = 'tile-clear'; x.dataset.key = 'tile-clear'; x.setAttribute('aria-label', 'Clear the tile filter');
        x.addEventListener('click', () => { pickTile(null); refocus('entries-search'); });
        return [`Showing: ${TILE_SAID[S.tile]} `, x];
      }
      if (!S.pill) return [];
      const x = h('button', 'btn btn-quiet sh-filter-clear', '× clear');
      x.type = 'button'; x.dataset.focus = 'pill-clear'; x.dataset.key = 'pill-clear'; x.setAttribute('aria-label', 'Clear the area and kind filter');
      x.addEventListener('click', () => { pickPill(null); refocus('entries-search'); });
      return [`Showing: ${areaOf(S.pill.area).name}${m.many ? ` (${S.pill.repo})` : ''}, ${S.pill.kind ? NAMES[S.pill.kind] : `kind ${NOT_READ}`} `, x];
    });
    p.filter.hidden = !S.tile && !S.pill;
    const lab = p.all.parentNode;
    if (!rs.length) lab.remove(); else if (!lab.isConnected) p.pick.append(lab);
    // The rows by their key; with none shown, one line says why (its key, none, is no entry's: each holds a colon).
    // Only the first ROWS rows are drawn, with "Showing N of M", Show more and Show all above them (ctx.more, at 'before').
    const more = ctx.more('entries', rs, (part) => {
      S.drawn = part;
      ctx.list(p.rows, part.length ? part : [null], (r) => (r ? r.key : 'none'), (r) => (r ? rowEl(r) : h('li', 'sh-none')), (li, r) => {
        if (r) fillRow(li, r, m.many);
        else ctx.setText(li, 'No entry matches this search, area, kind or tile.');
      });
      p.all.checked = part.every((r) => S.checked.has(r.key));
      ctx.setText(p.all.nextSibling, `Select all shown (${part.length})`);
    }, ROWS, p.more, 'before');
    if (more !== p.more) { if (p.more) p.more.replaceWith(more); else p.rows.before(more); p.more = more; }
    const r = m.es.find((x) => x.key === S.sel) || null;
    // Drawn anew only for an entry the owner just picked (or none); a refresh of the same entry writes it in place.
    drawDetail(r);
    drawBar();
    if (!detailShown() && !S.sheet) refocus(k);
  }
  // Stacked narrow-viewport detail drawer: opens only on explicit row click when .sh-split is single-column (viewport
  // <= 900px or narrowed .main-col <= 820px), updates in place on passive refreshes, and restores focus and list scroll.
  let detailDrawer = null, detailKey = null, restoreScroll = null, resizeWired = false, splitObs = null, resizeQueued = false;
  const detailShown = () => Boolean(detailDrawer && OV() && OV().shows(detailDrawer));
  function isStacked() {
    if (typeof window.matchMedia === 'function' && window.matchMedia(`(max-width: ${STACK_MAX}px)`).matches) return true;
    const w = S.parts ? S.parts.split.getBoundingClientRect().width : 0;
    return w > 0 && w <= SPLIT_MAX;
  }
  function putBackScroll() {
    const fn = restoreScroll;
    restoreScroll = null;
    if (fn) fn();
  }
  function closeDetail(back = true) {
    S.detailOpen = false;
    const fn = restoreScroll;
    restoreScroll = null;
    if (detailShown()) OV().close(back, true);
    if (fn) fn();
  }
  function detailOpener() {
    const opens = Array.from(S.parts.rows.querySelectorAll('button.sh-open'));
    const same = detailKey && opens.find((b) => b.dataset.focus === `open:${detailKey}`);
    if (liveCtl(same)) return same;
    const any = opens.find(liveCtl);
    if (any) return any;
    const live = Array.from(S.el.querySelectorAll('button, a[href]')).find(liveCtl);
    if (live) return live;
    const tab = document.querySelector('#subribbon [role="tab"][aria-selected="true"]');
    return liveCtl(tab) ? tab : null;
  }
  function unwatchSplit() {
    if (splitObs && typeof splitObs.disconnect === 'function') splitObs.disconnect();
    splitObs = null;
  }
  function watchSplit(split) {
    unwatchSplit();
    if (typeof window.ResizeObserver !== 'function') return;
    splitObs = new window.ResizeObserver(onSplitResize);
    splitObs.observe(split);
  }
  function onSplitResize() {
    if (resizeQueued) return;
    resizeQueued = true;
    const run = () => { resizeQueued = false; onResize(); };
    if (typeof window.requestAnimationFrame === 'function') window.requestAnimationFrame(run);
    else run();
  }
  function onResize() {
    if (!S.m || !S.parts || !S.el || !S.el.contains(S.parts.root)) return;
    if (S.parts.panes.entries.hidden || S.el.closest('[data-ct-off], [hidden]')) return;
    if (isStacked()) return;
    const was = S.detailOpen || detailShown();
    if (was || (S.sel && S.parts.detail.dataset.sig !== S.sel)) drawDetail(S.m.es.find((x) => x.key === S.sel) || null);
  }
  function detailDrawerEl() {
    if (detailDrawer) return detailDrawer;
    const d = h('div', 'drawer sh-detail-drawer'), head = h('header', 'sheet-head'), title = h('h2', null, 'Entry detail'), back = h('button', 'btn btn-quiet', 'Back to list');
    const body = h('div', 'sheet-body sh-detail');
    d.hidden = true;
    d.setAttribute('role', 'dialog'); d.setAttribute('aria-modal', 'true');
    title.id = 'sh-detail-drawer-title';
    d.setAttribute('aria-labelledby', title.id);
    back.type = 'button'; back.dataset.act = 'detail-close';
    back.addEventListener('click', () => closeDetail(true));
    head.append(title, back);
    body.setAttribute('aria-label', 'The entry picked');
    d.append(head, body);
    document.getElementById('overlay-bg').addEventListener('click', (e) => { if (e.target === e.currentTarget && !d.hidden) closeDetail(true); });
    new window.MutationObserver(() => {
      if (!d.hidden) return;
      S.detailOpen = false;
      putBackScroll();
    }).observe(d, { attributes: true, attributeFilter: ['hidden'] });
    detailDrawer = d;
    return d;
  }
  function drawDetail(r) {
    const p = S.parts, stacked = isStacked();
    if (S.detailOpen && OV() && r && stacked && !p.panes.entries.hidden && !S.sheet) {
      const d = detailDrawerEl(), body = d.querySelector('.sh-detail'), wasShown = detailShown();
      const hadFocus = wasShown && d.contains(document.activeElement);
      detailKey = r.key;
      redo(body, r.key, () => detailEl(r));
      if (!wasShown) body.scrollTop = 0;
      redo(p.detail, '', () => detailEl(null));
      if (!wasShown) {
        restoreScroll = holdScroll();
        OV().dialog(d, 'drawer', d.querySelector('[data-act="detail-close"]'), detailOpener, true);
      } else if (hadFocus && !d.contains(document.activeElement)) {
        S.ctx.focusQuiet(d.querySelector('[data-act="detail-close"]'));
      }
      return;
    }
    if (S.detailOpen || detailShown()) closeDetail(true);
    const inline = r && (!stacked || !OV()) ? r : null;
    redo(p.detail, inline ? inline.key : '', () => detailEl(inline));
  }
  // The entries checked that are still on the page, and the bar that acts on them: written in place (its buttons read
  // the entries checked when clicked).
  const checkedNow = () => S.m.es.filter((r) => S.checked.has(r.key));
  function drawBar() {
    const bar = S.parts.bar, rs = checkedNow();
    bar.hidden = !rs.length;
    redo(bar, '', () => (rs.length ? barEl(rs) : []));
  }
  function barEl(rs) {
    const bar = [], batch = h('button', 'btn btn-primary', 'File a batch card'), up = h('button', 'btn', window.DASH_APP.use('heals-cards').upLabel(rs.map((r) => r.kind), plural)), clear = h('button', 'btn btn-quiet', 'Clear');
    // The sheet files for one project and is labelled with one area: that of the most entries checked. The checked
    // entries of its other areas go in too. Rows checked in two projects file no card: the bar says so. up's label:
    // upLabel; the project, area and keys: sheetOf (both parts/heals-cards.js).
    const cards = window.DASH_APP.use('heals-cards'), many = cards.sheetOf(rs).repos > 1;
    batch.type = 'button'; batch.dataset.act = 'heals-batch'; batch.disabled = many;
    batch.addEventListener('click', () => {
      const s = cards.sheetOf(checkedNow());
      if (s) openSheet('batch', s.repo, s.area, s.keys);
    });
    // Its ask names the count: keyed by it, so a refresh that changes the count puts in a button that says it, and its
    // data-focus gives the focus to the button put in its place (refocus). File a batch card and Clear keep their nodes
    // (patch() matches them by their place), so they need none.
    up.type = 'button'; up.dataset.act = 'harm'; up.dataset.key = `harm:${rs.length}`; up.dataset.focus = 'bar-harm'; up.disabled = S.busy;
    S.ctx.twice(up, 'spend', `Click again to file ${plural(rs.length, 'follow-up card', 'follow-up cards')}`, () => { const now = checkedNow(); if (now.length) send(now, 'harm'); });
    clear.type = 'button'; clear.dataset.act = 'clear';
    clear.addEventListener('click', () => { S.checked.clear(); drawEntries(); });
    bar.push(h('strong', 'sh-bar-n', `${rs.length} selected`), batch, up, clear);
    if (many) bar.push(h('span', 'sh-hint','A batch card is for one project. Check the entries of one project only.'));
    return bar;
  }
  // The judge's reason: for a Real bug it says why it is harm, or why it got no follow-up card, not why it self-heals.
  function whyEl(e) {
    const why = h('div', 'sh-why');
    why.append(h('p', 'sh-label', 'The judge\'s reason'), said(h('p', null), e.why || 'The judge gave no reason.', e));
    return why;
  }
  function detailEl(r) {
    if (!r) return [h('p', 'sh-detail-none', 'Pick an entry to see the judge\'s reason, its proof and its history.')];
    const ctx = S.ctx, e = r.e, out = [], top = h('div', 'sh-detail-top');
    top.append(pTag(r.level), kindPill(r.kind), h('span', `sh-leaves${r.left !== null && r.left <= SOON ? ' is-soon' : ''}`, leavesIn(r)));
    out.push(top, said(h('h4', 'sh-detail-title'), r.title, e));
    const dl = h('dl', 'sh-facts'), fact = (k, ...v) => { dl.append(h('dt', null, k)); const dd = h('dd', null); dd.append(...v); dl.append(dd); };
    fact('Area', e.area || 'No area');
    // A card with no GitHub issue has no issue to link: its card is named.
    const found = e.issue ? ctx.issueLink(e) : h('span', null);
    found.textContent = `${fromOf(e)} review`;
    fact('Found in', found);
    fact('File', r.place ? window.DASH_APP.text.codeEl(e.repoUrl, r.place, new Set(), 'sh-file').el : `file ${NOT_READ}`);
    fact('Seen again', r.seen ? `${r.seen}×, last ` : 'not seen again yet', ...(r.seen && e.seen ? [ctx.since(e.seen, ' ago')] : []));
    out.push(dl);
    out.push(whyEl(e), ...chk.detailEls(r), ...fix.detailEls(r));  // Last check and Last fix run, keyed as the guard below
    if (r.kind === 'guarded') {
      // Keyed: a refresh that puts it in or takes it out does not move the parts after it (patch() matches the others by
      // their place), so the actions are kept, with the focus and an armed button.
      const g = placeOf(e.why), box = h('div', 'sh-guard');
      box.dataset.key = 'guard';
      box.append(h('p', 'sh-label', 'Guarded by'), g ? window.DASH_APP.text.codeEl(e.repoUrl, g, new Set(), 'sh-file').el : h('span', null, `the guard is ${NOT_READ}`));
      out.push(box);
    }
    const proof = proofOf(e);
    out.push(h('p', 'sh-label', 'Proof'), said(h('div', 'sh-proof'), proof || `Proof ${NOT_READ}`, e));
    const hist = h('ol', 'sh-history'), step = (s, t) => { const li = h('li', null, s); if (t) li.append(' ', ctx.since(t, ' ago')); hist.append(li); };
    step(`Found in the review of ${fromOf(e)}`, e.time);
    step(`Judged ${r.kind ? NAMES[r.kind].toLowerCase() : e.effect || 'self-heals'}`);
    step(r.seen ? `Seen again ${r.seen}×, last` : 'Not seen again yet', r.seen ? e.seen : null);
    step(leavesStep(r));
    out.push(h('p', 'sh-label', 'History'), hist);
    const acts = h('div', 'sh-acts'), add = h('button', 'btn btn-primary', `Add to the ${areaOf(e.area).name} batch`);
    const up = h('button', 'btn', r.kind === 'harm' ? 'Queue harm card' : 'Move up to harm'), drop = h('button', 'btn btn-quiet', 'Drop now');
    // A refresh keeps these buttons (the detail is written in place): each reads the entry of its key as it is now.
    const now = () => S.m.es.find((x) => x.key === r.key);
    add.type = 'button'; add.dataset.act = 'heals-batch';
    add.addEventListener('click', () => {
      const c = now();
      if (c) openSheet('batch', c.e.repo, c.e.area || null, S.m.es.filter((x) => x.e.repo === c.e.repo && (x.e.area || null) === (c.e.area || null)).sort(byLeft).map((x) => x.key));
    });
    up.type = 'button'; up.dataset.act = 'harm'; up.disabled = S.busy;
    drop.type = 'button'; drop.dataset.act = 'drop'; drop.disabled = S.busy;
    ctx.twice(up, 'spend', 'Click again to file its own follow-up card', () => { const c = now(); if (c) send([c], 'harm'); });
    ctx.twice(drop, 'final', 'Click again to drop it now', () => { const c = now(); if (c) send([c], 'drop'); });
    acts.append(add, up, drop);
    out.push(acts, h('p', 'sh-hint', `${r.kind === 'harm' ? 'Queue its harm card' : 'Move up to harm'} when it shows up in real logs or records. It then gets its own follow-up card at once.`));
    return out;
  }
  // POST /control heals <harm | drop | fixed> <ids> (fixed: the Last check's Drop as fixed, parts/heals-check.js), a project at a time, at most healsMax (parts/heals-audit.js) ids a
  // request, one after another; the first refusal stops the rest. An entry the host took is gone from the page at once.
  // again: heals harm --again, an id a request (a harm row's Queue again, goneEl), whose row stays.
  function send(rs, act) {
    const ctx = S.ctx, steps = [], by = new Map(), again = act === 'again', WORDS = { harm: ['Not moved up', 'Moved up to harm'], again: ['Not queued', 'Queued again'] }[act] || ['Not dropped', 'Dropped'];
    rs.forEach((r) => by.set(r.e.repo, (by.get(r.e.repo) || []).concat(r)));
    by.forEach((xs, repo) => { for (let i = 0, max = again ? 1 : window.DASH_APP.healsMax[act]; i < xs.length; i += max) steps.push([repo, xs.slice(i, i + max)]); });
    S.busy = true; S.note = 'Sending…';
    noteTo(S.parts.note);
    if (!S.parts.panes.entries.hidden) drawEntries();
    S.parts.panes.dropped.querySelectorAll('button[data-act="harm-again"]').forEach((b) => { b.disabled = true; });
    const said = [];
    const go = (i) => {
      if (i >= steps.length) return Promise.resolve(true);
      const [repo, xs] = steps[i];
      return ctx.post('control', { action: 'heals', args: (again ? ['harm', '--again'] : [act]).concat(xs.map((r) => r.e.id)), repo })
        .then((res) => res.text().then((t) => ({ ok: res.ok, said: String(t).trim() || `the build machine answered ${res.status}` })),
          () => ({ ok: false, said: 'the build machine did not answer. Make sure that it is on. Then try again' }))
        .then((a) => {
          said.push(a.said);
          if (!a.ok) { S.note = `${WORDS[0]}: ${a.said}`; return false; }
          if (!again) xs.forEach((r) => { S.gone.add(r.key); S.checked.delete(r.key); if (S.sel === r.key) S.sel = null; });
          return go(i + 1);
        });
    };
    go(0).then((ok) => {
      if (ok) S.note = `${WORDS[1]}: ${said.join('; ')}`;
      S.busy = false;
      ctx.redraw();
    });
  }

  // ---- the batch sheet (parts/heals-sheet.js, drawn from S): a drawer over the page on index.html, else in its place ----
  // <list>: batch (the self-heals list) or docs (the docs list); <keys>: the entries it starts with, each kept.
  const openSheet = (list, repo, area, keys) => { S.detailOpen = false; putBackScroll(); sheet.open(list, repo, area, keys); };
  let cards = null, sheet = null, audit = null, chk = null, fix = null, help = null, docs = null, dropped = null;
  function drawAreas(m) {
    const p = S.parts, ctx = S.ctx;
    drawTiles(m);
    const empty = m.es.length === 0;
    p.areasEmpty.hidden = !empty;
    p.areasGroups.hidden = empty;
    if (empty) return;
    const { ready, below } = cards.splitAreas(areasOf(m.es), READY);
    const keyFn = (a) => `${m.many}|${a.repo}|${a.area || ''}`;
    p.readySec.hidden = !ready.length;
    ctx.setText(p.readyCount, String(ready.length));
    ctx.list(p.readyGrid, ready, keyFn, (a) => areaCard(a, m.many), fillArea);
    p.belowSec.hidden = !below.length;
    ctx.setText(p.belowCount, String(below.length));
    ctx.list(p.belowGrid, below, keyFn, (a) => areaCard(a, m.many), fillArea);
  }
  function drawTools(m) {
    const p = S.parts, ctx = S.ctx;
    audit.draw(p.toolsBar.querySelector('.sh-audit'));
    chk.draw(p.toolsBar);
    fix.draw(p.toolsBar);
    chk.drawBox(m);
    fix.drawBox(m);
    const was = Array.from(p.sortLog.querySelectorAll(':scope > .sh-sorted')), lines = sortedOf(m.lists, ctx);
    if (was.map((n) => n.outerHTML).join('\n') !== lines.map((n) => n.outerHTML).join('\n')) { was.forEach((n) => n.remove()); p.sortLog.append(...lines); }
  }
  function pruneState(m) {
    if (S.checked.size || S.sel !== null) {
      const keys = new Set(m.es.map((r) => r.key));
      S.checked.forEach((k) => { if (!keys.has(k)) S.checked.delete(k); });
      if (S.sel !== null && !keys.has(S.sel)) S.sel = null;
    }
    // A pressed pill or chosen area with no entries left (another project picked in Show, or entries gone) ends cleanly.
    if (S.pill && !m.es.some((r) => pillId(r.e.repo, r.e.area, r.kind) === S.pill.id)) { S.pill = null; S.kind = 'all'; S.area = 'all'; }
    if (S.area !== 'all' && !m.es.some((r) => (r.e.area || '') === S.area)) S.area = 'all';
  }
  function render(el, d, ctx) {
    S.ctx = ctx; S.el = el; S.at = typeof ctx.updatedAt === 'function' ? ctx.updatedAt() : null;
    const view = viewNow(ctx), scope = scopeOf(ctx);
    S.drawnView = view;
    el.dataset.healsView = view;
    if (S.dropScope !== null && S.dropScope !== scope) S.dropLimit = null;
    S.dropScope = scope;
    // An entry moved or dropped here is hidden until a snapshot no longer lists it; then it may come back as listed again.
    const live = new Set(listsOf(d).flatMap((x) => list(x.entries).filter(Boolean).map(keyOf)));
    S.gone.forEach((k) => { if (!live.has(k)) S.gone.delete(k); });
    const now = ctx.now(), m = model(d, now);
    S.m = m;
    pruneState(m);
    sheet.sync();  // the sheet the address names (Back closes it)
    if (S.sheet && sheet.inPlace()) { sheet.drawSheet(); return; }
    // Drawn in place: the page's frame is built once; each later draw keeps its nodes, switches only pane .hidden,
    // and updates the active pane in place so a refresh does not flash the page or close what is open.
    const k = focusOf();
    if (!S.parts || !el.contains(S.parts.root)) frame(el);
    const p = S.parts;
    Object.entries(p.panes).forEach(([v, pane]) => { if (pane.hidden !== (v !== view)) pane.hidden = v !== view; });
    if (view !== 'entries' && (S.detailOpen || detailShown())) closeDetail(true);
    drawHead(m);
    noteTo(p.note);
    if (view === 'areas') drawAreas(m);
    if (view === 'entries') drawEntries();
    docs.draw(m, view === 'docs');
    if (view === 'tools') drawTools(m);
    dropped.draw(m, view === 'dropped');
    if (S.sheet) sheet.drawSheet();  // the drawer, over the page drawn under it
    if (!S.sheet && !detailShown()) refocus(k);
  }
  const emptyBox = (ctx) => ctx.state('empty', 'The Self-heals list is empty', 'This page lists the review findings whose failure heals by itself: a card waits longer, a step runs again, or text is wrong until the next turn. Conveyor does not build them one by one: batch cards fix an area\'s entries. When a review sorts a finding so, it shows here.');
  function areaGroup(key, title) {
    const sec = h('section', 'sh-area-group'), head = h('div', 'sh-section-head'), count = h('span', 'sh-section-count'), grid = h('div', 'sh-area-grid');
    sec.dataset.group = key;
    head.append(h('h3', 'sh-sub', title), count);
    sec.append(head, grid);
    return { sec, count, grid };
  }
  function entriesPane(ctx) {
    const pane = h('div', 'sh-pane sh-pane-entries'), entries = h('section', 'sh-entries'), entriesEmpty = emptyBox(ctx), entriesWork = h('div', 'sh-entries-work');
    pane.dataset.view = 'entries';
    const split = h('div', 'sh-split'), side = h('div', 'sh-list');
    const tools = toolbar(), filter = h('p', 'sh-filter'), bar = h('div', 'sh-bar'), rows = h('ul', 'sh-rows'), detail = h('aside', 'sh-detail');
    bar.setAttribute('role', 'region'); bar.setAttribute('aria-label', 'The entries checked');
    detail.setAttribute('aria-label', 'The entry picked');
    const pick = h('div'), all = h('input'), lab = h('label', 'rules-check sh-pick');
    all.type = 'checkbox'; all.dataset.act = 'pick-all'; all.dataset.focus = 'pick-all';
    all.addEventListener('change', () => { (S.drawn || []).forEach((r) => { if (all.checked) S.checked.add(r.key); else S.checked.delete(r.key); }); drawEntries(); });
    lab.append(all, h('span', null));
    pick.append(lab);
    side.append(bar, filter, pick, rows);
    split.append(side, detail);
    entriesWork.append(tools, split);
    entries.append(entriesEmpty, entriesWork);
    pane.append(entries);
    return { pane, parts: { entriesEmpty, entriesWork, areaSelect: tools.querySelector('.sh-area-filter'), chips: tools.querySelector('.sh-chips'), filter, pick, all, rows, split, detail, bar } };
  }
  function toolsPane() {
    const pane = h('div', 'sh-pane sh-pane-tools'), toolsSec = h('section', 'sh-tools-pane'), toolsBar = h('div', 'sh-tools-bar');
    pane.dataset.view = 'tools';
    const actGroup = (...kids) => { const g = h('div', 'sh-tool-item'); g.append(...kids); return g; };
    toolsBar.append(actGroup(chk.button(), chk.readEl()), actGroup(fix.button(), fix.readEl()), actGroup(audit.button()));
    const chkBox = chk.boxEl(), fixBox = fix.boxEl();
    const sortSec = h('section', 'sh-sort-log'), sortLog = h('div', 'sh-sort-log-lines');
    sortSec.append(h('h3', 'sh-sub', 'Queued follow-up sort log'), sortLog);
    toolsSec.append(h('h3', 'sh-sub', 'Checks & Auto-Fix'), h('p', 'sh-lede', 'Check open entries against main, fix comment entries, or scan self-heal patterns for one project.'), toolsBar, chkBox, fixBox, sortSec);
    pane.append(toolsSec);
    return { pane, parts: { toolsBar, chkBox, fixBox, sortLog } };
  }
  function frame(el) {
    const ctx = S.ctx, head = headEl(), note = h('p', 'sh-note');
    note.setAttribute('aria-live', 'polite');

    // 1. Overview & Areas pane: compact 6-tile KPI strip + Ready to batch / Below threshold area cards + empty state.
    const paneAreas = h('div', 'sh-pane sh-pane-areas'), tiles = tilesEl(), areasEmpty = emptyBox(ctx), areasGroups = h('section', 'sh-areas');
    paneAreas.dataset.view = 'areas';
    const ready = areaGroup('ready', 'Ready to batch'), below = areaGroup('below', 'Below threshold');
    areasGroups.append(ready.sec, below.sec);
    paneAreas.append(tiles, areasEmpty, areasGroups);

    // 2. Entries pane: full-height search, area/kind filter, sort, rows, master-detail split + empty state.
    const ep = entriesPane(ctx);

    // 3. Docs pane (parts/heals-docs.js).
    const paneDocs = h('div', 'sh-pane sh-pane-docs');
    paneDocs.dataset.view = 'docs';

    // 4. SSOT Drift placeholder pane.
    const paneSsot = h('div', 'sh-pane sh-pane-ssot'), ssotSec = h('section', 'sh-ssot');
    paneSsot.dataset.view = 'ssot';
    ssotSec.dataset.part = 'ssot';
    ssotSec.append(h('h3', 'sh-sub', 'SSOT Drift'), h('p', 'sh-lede', 'Compares repeated definitions, constants and rules against their single source of truth.'),
      ctx.state('empty', 'SSOT Drift audit is not loaded yet', 'When an SSOT Drift audit runs for this project, its findings will show here.'));
    paneSsot.append(ssotSec);

    // 5. Checks & Auto-Fix pane: Check which are fixed, Fix comments, Audit self-heal patterns, run boxes, sort log.
    const tp = toolsPane();

    // 6. Dropped & Harm pane (parts/heals-dropped.js).
    const paneDropped = h('div', 'sh-pane sh-pane-dropped');
    paneDropped.dataset.view = 'dropped';

    const panes = { areas: paneAreas, entries: ep.pane, docs: paneDocs, ssot: paneSsot, tools: tp.pane, dropped: paneDropped };
    S.parts = { root: head, head, note, panes, tiles, areasEmpty, areasGroups, readySec: ready.sec, readyCount: ready.count, readyGrid: ready.grid,
      belowSec: below.sec, belowCount: below.count, belowGrid: below.grid, ...ep.parts, ...tp.parts, droppedUi: null };
    if (!resizeWired) { resizeWired = true; window.addEventListener('resize', onResize); }
    watchSplit(ep.parts.split);
    el.replaceChildren(head, note, paneAreas, ep.pane, paneDocs, paneSsot, tp.pane, paneDropped);
  }
  // A part of a kept row or box shown as fresh shows it: put in its place only when it is drawn otherwise, so a part
  // that shows the same is the node it was. sig: what it is drawn from, when its markup holds a time that counts on.
  function swap(node, fresh, sig) {
    if (node.dataset.key !== undefined) fresh.dataset.key = node.dataset.key;  // a node of a ctx.list stays its row
    if (sig === undefined ? node.outerHTML === fresh.outerHTML : node.dataset.sig === sig) return node;
    if (sig !== undefined) fresh.dataset.sig = sig;
    node.replaceWith(fresh);
    return fresh;
  }
  // A box (the filter line, the bar, the detail panel) made like make() gives: drawn anew at its first draw and when
  // what it is of (sig: the entry picked) changed, at the top of its own scroll (the detail panel scrolls inside
  // itself), else written in place (patch), at the scroll it has.
  const redo = (box, sig, make) => { if (box.dataset.sig !== sig) { box.dataset.sig = sig; box.replaceChildren(...make()); box.scrollTop = 0; } else patch(box, make()); };
  // The children of box made like fresh (nodes or strings) in place. A child is kept when the child at its place (for
  // one with a data-key, the child of that key) has the same tag, first class and data-act: its attributes, text, value
  // and check are written where they differ, and its children made so too. Any other child is put in, and one left over
  // taken out. So the focus, the caret of a field and an open fold stay. A kept node keeps its listeners: each reads S,
  // or only what its key fixes. A button armed by a first click (twice(), app.js) is kept as it is; an unarmed one whose
  // label changed is put in anew, as its listener would show its old label.
  const idOf = (n) => (n.nodeType === 1 ? `${n.tagName}|${n.classList[0] || ''}|${n.dataset.act || ''}|${n.dataset.key ?? ''}` : String(n.nodeType));
  function patch(box, fresh) {
    const old = Array.from(box.childNodes), byKey = new Map(), loose = [];
    old.forEach((n) => { if (n.nodeType === 1 && n.dataset.key !== undefined) byKey.set(n.dataset.key, n); else loose.push(n); });
    const out = fresh.map((x) => (typeof x === 'string' ? document.createTextNode(x) : x)).map((f) => {
      const keyed = f.nodeType === 1 && f.dataset.key !== undefined, o = keyed ? byKey.get(f.dataset.key) : loose.shift();
      if (keyed) byKey.delete(f.dataset.key);
      return o && idOf(o) === idOf(f) && morph(o, f) ? o : f;
    });
    const kept = new Set(out);
    old.forEach((n) => { if (!kept.has(n)) n.remove(); });
    out.forEach((n, i) => { if (box.childNodes[i] !== n) box.insertBefore(n, box.childNodes[i] || null); });
  }
  // o made like f, or false (o is not kept) for a guarded button whose label changed.
  function morph(o, f) {
    if (o.nodeType !== 1) { if (o.nodeValue !== f.nodeValue) o.nodeValue = f.nodeValue; return true; }
    if (o.hasAttribute('data-armed')) { o.disabled = f.disabled; return true; }
    if (o.dataset.guard && (o.textContent !== f.textContent || o.getAttribute('aria-label') !== f.getAttribute('aria-label'))) return false;
    const fold = (a) => a.name === 'open' && o.tagName === 'DETAILS';  // the owner opens and shuts it
    Array.from(o.attributes).forEach((a) => { if (!fold(a) && !f.hasAttribute(a.name)) o.removeAttribute(a.name); });
    Array.from(f.attributes).forEach((a) => { if (!fold(a)) S.ctx.setAttr(o, a.name, a.value); });
    patch(o, Array.from(f.childNodes));
    if (/^(INPUT|SELECT|TEXTAREA)$/.test(o.tagName) && o.value !== f.value) o.value = f.value;
    if (o.tagName === 'INPUT' && o.checked !== f.checked) o.checked = f.checked;
    return true;
  }
  // The count and the attention of the tab, read at each feed event: counted again only for another part's data or
  // another set of entries moved or dropped here (S.gone, which is small). Kept for each data object: the panel's count
  // reads the copy cut to the project Show picks (shownData, parts/app-tabs.js) and the tab's mark the whole part, so
  // one must not put out the other's. Before heals is loaded on a cut snapshot, reads healsSummary (parts/heals-cards.js).
  const countFor = new WeakMap();
  function healsCount(d) {
    if (!d || typeof d !== 'object') return 0;
    const gone = Array.from(S.gone).join('\n'), was = countFor.get(d);
    if (was && was.gone === gone) return was.n;
    const n = cards.activeCount(d, S.gone, window.DASH_APP.healsSummaryCount);
    countFor.set(d, { gone, n });
    return n;
  }
  window.DASH_APP.part('heals-page', () => (cards = window.DASH_APP.use('heals-cards'), sheet = window.DASH_APP.use('heals-sheet', { S, h, patch, areaOf, plural, said, pTag, kindPill, notesOf, daysLeft, fixOf, NOT_READ, areaRows, byLeft, holdScroll, liveCtl }), audit = window.DASH_APP.use('heals-audit', { S, h }), chk = window.DASH_APP.use('heals-check', { S, h, said, plural, patch, send, audit, num, seats: window.DASH_APP.use('seat-menus') }), fix = window.DASH_APP.use('heals-fix', { S, h, said, plural, patch, audit, num, chk, goneEl: (e) => dropped.goneEl(e) }), help = window.DASH_APP.use('heals-help', { h, doc: CARDS_DOC }),
    docs = window.DASH_APP.use('heals-docs', { S, h, patch, swap, said, pTag, notesOf, fromOf, areasOf, areaOf, areaHead, areaRows, openSheet, NOT_READ, chk }),
    dropped = window.DASH_APP.use('heals-dropped', { S, h, patch, cards, harmsOf, keyOf, text, placeOf, fromOf, titleOf, said, notesOf, send, chk, fix, NOT_READ }), {
    id: 'selfheals',
    title: 'Self-heals',
    size: 'full',
    widths: ['full'],
    tab: 'selfheals',
    part: 'declined',
    projects: true,
    rows: 'all',
    rowSelector: '.sh-row',
    count: healsCount,
    attention: healsCount,
    // Per-view empty states live inside the areas and entries panes so docs, ssot, tools and dropped stay usable at 0 active entries.
    isEmpty: () => false,
    empty(el, ctx, d) { render(el, d, ctx); },
    error(el, message, ctx) { delete el.dataset.healsView; S.drawnView = null; unwatchSplit(); el.append(ctx.state('error', 'The Board could not read the self-heals list', message)); },
    render,
  }));
})();
