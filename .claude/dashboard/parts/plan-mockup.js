// SPDX-License-Identifier: Apache-2.0
// Plan's stage 3, Mockup lab (parts/plan-page.js draws it): the plan's mockup (GET plan/mockup, which the server
// serves with its own CSP and a sandbox, dashboard_server_plans.py) in an <iframe sandbox=""> (no allow-scripts, no
// allow-same-origin) of a fixed height in a scroll box of the page's own, at 1280px or 390px, or 768px as a preview
// only (no pins), at its own size or scaled to fit. Pins and boxes are kept in the project's draft and on the host
// (PUT api/plans/<id>/pins 1 s after a change, read back from the plan list's pins when the lab is made), each on one
// (artifactDigest, viewport, theme): one shows only on the version (by its sha256, not its name), the width and the
// theme it was put on. A click (Pin), a drag (Box), or Enter on the mockup after the arrow keys moved its mark opens
// an inline composer (no prompt dialog) with Save and Cancel; each pin has Edit, Delete, Reply and Mark addressed, and
// the last change has Undo. Pick a control for a pin from the version's controls, read with DOMParser (no script runs).
// Compare opens a modal (CT_OVERLAYS.dialog) for two versions. Pair and Curtain show each in an <iframe sandbox="">.
// In every mode, Control diff lists the controls
// one version has more of than the other, worked out again for each pair picked. The versions are the plan record's
// mockups (GET api/plans, which `plan list` fills from planmockups() in lib/planrun.sh), each {name, sha256} read
// whole or left out (versionsOf). Every text is set by textContent, .value or the Board's text part. It loads before
// plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_MOCKUP at each draw.
(() => {
  'use strict';
  const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/, SHA = /^[0-9a-f]{64}$/;  // an artifact's name, as lib/planreview.sh takes it
  // The widths, each [key, label, px, whether pins are kept on it]: 768px is a preview only.
  const VIEWPORTS = [['desktop', '1280px', 1280, true], ['mobile', '390px', 390, true], ['tablet', '768px (preview)', 768, false]];
  const THEMES = [['dark', 'Dark'], ['light', 'Light']];
  const TOOLS = [['browse', 'Browse'], ['pin', 'Pin'], ['box', 'Box']];
  const MODES = [['side', 'Pair'], ['curtain', 'Curtain'], ['diff', 'Control diff']];
  const STEP = 2, BIG = 10;  // a move of the keyboard mark, in percent of the mockup (with Shift: BIG)
  const KEY_BOX = [20, 10];  // a box placed from the keyboard: its width and height, in percent
  const MIN_BOX = 1;  // a drag shorter than this (percent) both ways is no box
  const NOTE_MAX = 1000;
  // What a control of a mockup is, for a pin's control and Control diff.
  const CONTROL = 'button, a[href], input, select, textarea, label, [role="button"], [role="tab"], [role="link"], [role="checkbox"], [role="switch"]';
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const clamp = (n) => Math.min(100, Math.max(0, Math.round(n * 10) / 10));
  const byId = (id) => document.getElementById(id);
  const quiet = (id) => window.DASH_FOCUS.focusQuiet(byId(id));
  const vpOf = (k) => VIEWPORTS.find(([x]) => x === k) || VIEWPORTS[0];
  // The mockups of plan record p: list ({name, digest}, the record's order, the last the newest), those read whole (a
  // second one of a name is left out), and bad, the count left out.
  function versionsOf(p) {
    const raw = obj(p) && Array.isArray(p.mockups) ? p.mockups : [], seen = new Set(), list = [];
    raw.forEach((v) => {
      if (!obj(v) || typeof v.name !== 'string' || !NAME.test(v.name) || typeof v.sha256 !== 'string' || !SHA.test(v.sha256) || seen.has(v.name)) return;
      const from = Array.isArray(v.from) ? v.from.filter((s) => typeof s === 'string' && s.trim()) : [];
      seen.add(v.name); list.push({ name: v.name, digest: v.sha256, ...(from.length ? { from } : {}) });
    });
    return { list, bad: raw.length - list.length };
  }
  // The saved artifacts of plan record p (CT_SHELL.planSaved), and version: p lists a mockup version (versionsOf), which
  // opens stage 3 while a decision has no pick (CT_SHELL.planStages), and batch: p has a stored batch, of any shape
  // (`plan list`'s batch: null with none) of a plan record, which opens stage 5, where PLAN_FILE.batchOf reads it or
  // says why not.
  function savedOf(p) {
    const s = window.CT_SHELL.planSaved(p);
    return { ...s, version: versionsOf(p).list.length > 0, batch: s.plan && p.batch !== null && p.batch !== undefined };
  }
  // Whether p is a pin or box as the lab writes it (keep() in composer()): a pin of the plan list of any other shape is
  // left out, never drawn.
  const KINDS = ['pin', 'box'], STATUSES = ['open', 'addressed'];
  const inPct = (n) => typeof n === 'number' && n >= 0 && n <= 100;
  const pinOk = (p) => !!obj(p) && Number.isInteger(p.num) && p.num >= 1 && p.id === `pin-${p.num}` && typeof p.digest === 'string' && SHA.test(p.digest)
    && VIEWPORTS.some(([k, , , kept]) => kept && k === p.viewport) && THEMES.some(([k]) => k === p.theme) && KINDS.includes(p.kind)
    && [p.x, p.y, p.w, p.h].every(inPct) && typeof p.note === 'string' && p.note.trim() !== '' && typeof p.anchor === 'string'
    && typeof p.control === 'string' && STATUSES.includes(p.status) && Array.isArray(p.replies) && p.replies.every((r) => typeof r === 'string');
  // The pins of plan record p: its pins (`plan list` gives them, as PUT api/plans/<id>/pins kept them: keepPins()),
  // each of the lab's shape, a second one of a number left out.
  function pinsOf(p) {
    const seen = new Set();
    return (obj(p) && Array.isArray(p.pins) ? p.pins : []).filter((x) => pinOk(x) && !seen.has(x.num) && seen.add(x.num))
      .map((x) => Object.assign({}, x, { replies: x.replies.slice() }));
  }
  // A list of pins as text, its keys in one order: two lists of the same pins give the same text.
  const canon = (pins) => JSON.stringify(pins.map((p) => Object.keys(p).sort().map((k) => [k, p[k]])));
  const KNOWN = 20;  // the most lists of pins a plan list read late may still give (put.known, hostPins())
  // The order of the plan list reads begun (plan-page.js readNow()) and the PUTs of pins ended (keepPins()): each takes
  // the next number, so a read numbered above a PUT began after the host kept that PUT's pins.
  let clock = 0;
  const mark = () => ++clock;
  const BEGAN = new WeakMap();  // plan record -> the mark() of the plan list read that gave it (listRead())
  // List, the records a plan list read begun at mark() began gave, with that mark kept for each (BEGAN: hostPins()).
  function listRead(list, began) { list.forEach((p) => { if (obj(p)) BEGAN.set(p, began); }); return list; }
  // The draft's lab of plan record plan: the version, width, theme and tool in view, the pins (pinsOf(): the plan
  // list's when the lab is made, and again from each newer record: hostPins()), the open composer (draft) or reply, the
  // last change's Undo, the keyboard mark, Compare's pair and mode, the record the pins were last held to (seen), the
  // newest record given (held: hostPins()), and
  // the PUT of the pins (put: keepPins()), with put.took the mark() of the read of the last record taken (hostPins()),
  // and put.base the host's pins as last known: those of the last newer record read (also one with the list of a PUT,
  // taken or refused) or of the last PUT the host took, whichever came later (merge()); put.at, the same list as the
  // host gave or took it (rawPins()), is each PUT's base: the host keeps the PUT only while its pins are still that list.
  // put.made counts the changes and Undos sent on (keepPins()), and put.kept is put.made as it was when the last PUT the
  // host took was sent: a change numbered up to put.kept reached the host. put.lost holds put.made as it was when each PUT
  // whose answer was lost was sent while the browser was online: that PUT may have taken its last change, numbered so,
  // to the host (a change that an Undo undid before a PUT was sent is not in it). st.undid holds, by pin id, each pin an Undo put back:
  // {to, made}, the copy it put back (canon()) and the number of the change it undid (undo(), merge()).
  const rawPins = (p) => (obj(p) && Array.isArray(p.pins) ? p.pins : []);
  function stateOf(dr, plan) {
    if (!obj(dr.mock)) dr.mock = {};
    if (!dr.mock[plan.id]) {
      const pins = pinsOf(plan);
      dr.mock[plan.id] = { version: '', viewport: 'mobile', theme: 'dark', tool: 'browse', fit: true, pins, seq: Math.max(0, ...pins.map((p) => p.num)),
        draft: null, reply: null, undo: null, undid: new Map(), said: '', dropped: [], keep: null, unkept: false, active: '', mark: { x: 50, y: 50 }, drag: null, cmp: { a: '', b: '', mode: 'side', split: 50 },
        seen: plan, held: plan, put: { gen: 0, busy: false, again: false, waiting: false, fail: '', known: [canon(pins)], base: clone(pins), at: rawPins(plan), ended: 0, took: BEGAN.get(plan) || 0, stale: false, made: 0, kept: 0, lost: new Set() } };
    }
    hostPins(dr.mock[plan.id], plan);
    return dr.mock[plan.id];
  }
  // The pins of a newer plan record put in lab st (another page kept them on the host), with no Undo back past them.
  // A record a read gave is newer only when that read began after both the read of the record the lab last took
  // (put.took) and the end of its last PUT (put.ended): a read that began before gives a list from before, the host's
  // own or this lab's, and is passed over even when it ends after a newer read. A newer record that gives the list of
  // the lab's last PUT or last record taken (the last of put.known) leaves the pins and Undo as they are. A record no
  // read gave (no mark) is held to put.known: the host list this lab last took, then each list it sent since; it gives
  // a list of put.known when it is that list or an older one, and the ones before that list can no longer come. Not
  // while a PUT of this lab is in flight or waits, or a composer or reply is open: then the newest record given (held:
  // the one of the latest read) is kept for later, and taken at the next change (mine: change()), at Undo (undo()) and
  // before each PUT (keepPins()). After the host refused this lab's pins (put.fail: they are sent at the next change),
  // or with mine (this lab's pins may hold a change not yet sent, as after Undo of a change that waited: undo()), a
  // newer record is merged with them (merge()), so the next PUT keeps the pins another page saved; an edit or reply
  // open on a pin the merge drops is closed, its text said. Each newer record a read gave is the host's list then, so
  // it is the merge's base (put.base) even when it gives a list of put.known: else a pin another page deleted and put
  // back would be held as still in the base, and a merge would drop it as deleted here. A read passed over that began
  // after the one taken but not after the lab's last PUT ended may hold pins another page saved after that PUT: its list
  // cannot tell, so the lab's next PUT reads the plan list again first (put.stale: keepPins()). Bug: Undo or the next
  // PUT then sent the list from before, and erased a pin another page saved while the PUT was in flight. A read begun
  // while a PUT is in flight (put.ended is Infinity until it ends) is passed over the same way, also at a change or
  // Undo. Bug: such a read taken at a change or Undo became the base, the PUT's answer set the base back to the list it
  // sent, and the host refused the queued PUT.
  function hostPins(st, plan, mine = false) {
    if (!(BEGAN.get(st.held) > BEGAN.get(plan))) st.held = plan;
    plan = st.held;
    const put = st.put, began = BEGAN.get(plan), old = st.pins;
    if (plan === st.seen || (!mine && (put.busy || put.waiting || put.again || st.draft || st.reply))) return;
    st.seen = plan;
    if (began !== undefined) {
      if (began <= put.took) return;
      if (began <= put.ended) { put.stale = true; return; }
      put.took = began; put.known = put.known.slice(-1); put.stale = false;
    }
    const host = pinsOf(plan), text = canon(host), at = put.known.indexOf(text), base = put.base;
    if (began !== undefined || at < 0) { put.base = clone(host); put.at = rawPins(plan); }  // a newer read gives the host's list now, also one this lab sent
    if (at >= 0) { put.known = put.known.slice(at); return; }
    put.known = [text];
    const undone = (m) => { const u = st.undid.get(m.id); return !!u && u.to === canon([m]) && (u.made <= put.kept || put.lost.has(u.made)); };
    const pins = put.fail || mine ? merge(base, st, host, undone) : host;
    Object.assign(st, { pins, seq: Math.max(st.seq, ...pins.map((p) => p.num)), undo: null });
    if (!pins.some((p) => p.id === st.active)) st.active = '';
    sayDropped(st, old, base, host);
  }
  // What the new pins of lab st dropped of old said: an edit or reply closed on a deleted pin (closeGone()), else the
  // first Undo the merge gave way to (lostSaid(), droppedSaid()), in st.said; each such Undo is kept in st.dropped too, as
  // the next message (a Save's) replaces st.said, and the lab holds no other copy of its texts.
  function sayDropped(st, old, base, host) {
    const said = st.said, lost = lostSaid(st, old, base, host);
    closeGone(st, old);
    if (!lost.length) return;
    st.dropped.push(...lost);
    if (st.keep) st.keep(st.dropped);
    if (st.said === said) st.said = droppedSaid(lost[0]);
  }
  // st.dropped through a reload of the page (the Board reloads itself on a new version when idle: app-feed.js newView):
  // st.keep, set at the lab's first draw (el()), keeps it in what a reload keeps (ctx.keep: this tab only), and that
  // draw puts back the list it kept, of the shape lostSaid() gives, in a new lab. Bug: a reload made a new lab with an
  // empty list, and a reply only that list held was gone before the user copied it. When the browser does not store
  // the list (its storage is full or throws), st.unkept is set: the page holds the reload by the list's name
  // (ctx.holdReload) until a later write of it is stored, and says so under the boxes. Bug: a full storage dropped the
  // write with no sign, and the next reload lost the newest texts.
  const droppedOk = (d) => !!obj(d) && typeof d.head === 'string' && Array.isArray(d.texts) && d.texts.length > 0 && d.texts.every((t) => typeof t === 'string');
  function keepDropped(ctx, api, st) {
    if (st.keep) return;
    const name = `mockup-dropped:${api.repo}:${api.plan.id}`, was = ctx.kept('draft', name);
    if (Array.isArray(was) && was.every(droppedOk)) st.dropped.unshift(...was);
    st.keep = (list) => { st.unkept = !ctx.keep('draft', name, list); ctx.holdReload(name, st.unkept); };
  }
  // The message of a dropped Undo d of lostSaid(): its head, with its text when it has one alone. The page draws a
  // message that is one of these as the box of st.dropped that holds it (el(), droppedEl()), so it is not shown twice.
  const droppedSaid = (d) => (d.texts.length === 1 ? `${d.head} ${d.texts[0]}` : d.head);
  // What the merge of lab st dropped of old, its pins before, that only a lost PUT may have kept: each pin Undo put
  // back of a change sent only in a PUT whose answer was lost (put.lost, not put.kept), which the merge gave way to host
  // (another tab deleted or changed it), as { head, texts }: head says why, texts are the note and replies it holds that
  // base (put.base before) has not, each exactly as typed. The lab cannot tell if that PUT reached the host, so the pin
  // stays as host has it (merge()), and the page shows each text of st.dropped from then on in a box of its own with
  // its own Copy (droppedEl()): no text is joined to another or changed. Bug: when the PUT never got there (a dropped VPN route
  // while the browser said it was online), the reply was gone with no word; then two replies showed as one text, and a
  // reply's line breaks as `\n`.
  function lostSaid(st, old, base, host) {
    const put = st.put, now = new Set(st.pins.map((p) => canon([p])));
    return old.map((m) => {
      const u = st.undid.get(m.id), b = base.find((p) => p.id === m.id);
      if (!u || u.to !== canon([m]) || u.made <= put.kept || !put.lost.has(u.made) || !b || now.has(canon([m]))) return null;
      const texts = m.replies.filter((r, i) => b.replies[i] !== r);
      if (m.note !== b.note) texts.unshift(m.note);
      if (!texts.length) return null;
      return { head: `Pin #${m.num} was ${host.some((p) => p.id === m.id) ? 'changed' : 'deleted'} in another tab after a save whose answer was lost, so your Undo of it is not kept. If that save did not reach the host, ${texts.length > 1 ? `its ${texts.length} texts were:` : 'its text was:'}`, texts };
    }).filter(Boolean);
  }
  // The edit (draft) and reply of lab st open on a pin its new pins no longer have (deleted in another tab), closed,
  // the text typed in them said; old, the pins before, give the pin's number.
  function closeGone(st, old) {
    const gone = (id, what, text) => {
      if (st.pins.some((p) => p.id === id)) return false;
      const p = old.find((x) => x.id === id), t = String(text || '').trim();
      st.said = `Pin #${p ? p.num : id} was deleted in another tab, so your ${what} of it is closed${t ? `: ${t}` : '.'}`;
      return true;
    };
    if (st.draft && st.draft.editId && gone(st.draft.editId, 'edit', st.draft.text)) st.draft = null;
    if (st.reply && gone(st.reply.id, 'reply', st.reply.text)) st.reply = null;
  }
  // Host list theirs merged with lab pins mine, the host refused, made from host list base (put.base). The one rule: a
  // pin of theirs is changed or removed only when it is still as base had it, and two copies of a pin are never mixed.
  // So a pin theirs still has as in base is as mine has it (gone if mine deleted it); each other pin of theirs is as
  // theirs has it; and a pin mine added or changed since base is kept whole: under its own number when theirs has no
  // pin of that number, else (theirs changed that pin, or gave its number to a new pin) under the next number above
  // seq and both lists, unless theirs has the same pin. A pin of mine that Undo put back after the host took the change
  // it undid (undone(m): st.undid, put.kept, put.lost) is no new change of mine but the Undo of one base holds: it gives way where
  // theirs deleted or changed that pin. Bug: Undo (also a second one) before the PUT of its change answered put back a
  // pin another tab deleted or replied to since, or kept it again under a new number. A change that a PUT sent online
  // took, whose answer was lost, counts as taken here, as the host may have kept it (keepPins()): if it did not, the Undo
  // gives way there too, and hostPins() keeps the text it held in st.dropped (lostSaid()). A pin Undo put back of a change the host refused or was never sent (also one sent offline, or
  // only in a lost PUT sent after the Undo), and a pin changed again after Undo, are changes of mine as any other. Bug:
  // with each change up to a lost PUT's number counted as taken, the merge dropped a reply the host never got.
  function merge(base, st, theirs, undone) {
    const { pins: mine, seq } = st;
    const key = (p) => canon([p]), was = new Map(base.map((p) => [p.id, key(p)])), ours = new Map(mine.map((p) => [p.id, p]));
    const out = [], host = new Map(theirs.map((p) => [p.id, p]));
    theirs.forEach((t) => {
      if (key(t) !== was.get(t.id)) out.push(t);  // added or changed there
      else if (ours.has(t.id)) out.push(ours.get(t.id));  // as in base there: as here, gone if deleted here
    });
    let next = Math.max(seq, ...theirs.map((p) => p.num), ...mine.map((p) => p.num));
    mine.forEach((m) => {
      const b = was.get(m.id), t = host.get(m.id);
      if (key(m) === b || (b !== undefined && undone(m))) return;  // not changed here, or Undo of a change the host took
      if (!t) out.push(m);  // added here, or changed here and deleted there
      else if (key(t) !== b && key(t) !== key(m)) {
        next += 1;
        const id = `pin-${next}`;
        out.push({ ...m, num: next, id });
        if (st.active === m.id) st.active = id;
        if (st.draft && st.draft.editId === m.id) st.draft.editId = id;
        if (st.reply && st.reply.id === m.id) st.reply.id = id;
      }
    });
    return out;
  }
  // The pins of one (artifactDigest, viewport, theme): the only ones drawn on it.
  const pinsOn = (st, digest, viewport, theme) => st.pins.filter((p) => p.digest === digest && p.viewport === viewport && p.theme === theme);
  // What lab st shows of the versions list (versionsOf()): v, the version picked, else the newest (null with none);
  // vp, its width; here, the pins drawn on v at that width and theme (none at a width that takes no pins); open, those
  // still open. The lab draws them and the stepper's Mockup lab button counts them (plan-stepper.js countsOf()).
  function inView(list, st) {
    const v = list.find((x) => x.name === st.version) || list[list.length - 1] || null, vp = vpOf(st.viewport);
    const here = v && vp[3] ? pinsOn(st, v.digest, vp[0], st.theme) : [];
    return { v, vp, here, open: here.filter((p) => p.status === 'open') };
  }
  // Version v's page, asked for by its name and digest: the server gives it only while the file has that digest, so a
  // frame or a Control diff never shows other text under v's pins (a version saved again before the plan list is read).
  // A lab frame's URL has frame, a token of its own, which the server notes once it serves the frame its version.
  const mockUrl = (repo, id, v, frame) => `plan/mockup?repo=${encodeURIComponent(repo)}&id=${encodeURIComponent(id)}&name=${encodeURIComponent(v.name)}&sha256=${v.digest}${frame ? `&frame=${frame}` : ''}`;
  const frameToken = () => Array.from(window.crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('');
  // A version's frame: sandbox="" lets it run no script and gives it an origin of its own; the theme is its
  // color-scheme (ct-shell.css), which the mockup's prefers-color-scheme follows.
  function frame(h, src, title, theme) {
    const f = h('iframe', 'mock-frame');
    f.setAttribute('sandbox', '');
    f.src = src; f.title = title; f.dataset.theme = theme;
    return f;
  }
  // ---- a version's controls, read inert ----
  // The controls of document doc, each {tag, text} in its order: text, its accessible name as written.
  function controlsOf(doc) {
    return Array.from(doc.querySelectorAll(CONTROL), (c) => {
      const t = (c.getAttribute('aria-label') || c.textContent || c.getAttribute('placeholder') || c.getAttribute('value') || c.getAttribute('name') || '').replace(/\s+/g, ' ').trim();
      return t ? { tag: c.tagName.toLowerCase(), text: t } : null;
    }).filter(Boolean);
  }
  const said = (c) => `${c.tag} "${c.text}"`;
  // Control diff of versions a and b (their controls): what b has more of than a (Added) and a more than b
  // (Removed), each once a copy, in its version's order.
  function controlDiff(a, b) {
    const more = (x, y) => {
      const left = new Map();
      y.forEach((c) => left.set(said(c), (left.get(said(c)) || 0) + 1));
      return x.filter((c) => { const n = left.get(said(c)) || 0; left.set(said(c), n - 1); return n <= 0; });
    };
    return more(a, b).map((c) => ({ kind: 'Removed', tone: 'bad', text: said(c) })).concat(more(b, a).map((c) => ({ kind: 'Added', tone: 'ok', text: said(c) })));
  }
  // The control a pin is put on: {anchor (its words), control (its text), why (why there is none)}: the control of the
  // version with the selected text (any case), or none. If the controls have not loaded, keep the pin's original
  // control when still selected (bug: an edit of the note alone erased the pin's control).
  function anchorOf(controls, typed, was = null) {
    const t = String(typed || '').trim(), none = (why) => ({ anchor: '', control: '', why });
    if (!t) return none('');
    if (!controls && was && t === was.control) return { anchor: was.anchor, control: was.control, why: '' };
    if (!controls) return none(`Not put on "${t}": the Board has not read the controls of this version.`);
    const c = controls.find((x) => x.text.toLowerCase() === t.toLowerCase());
    return c ? { anchor: said(c), control: c.text, why: '' } : none(`Not put on "${t}": this version has no control of that name.`);
  }
  // Whether draft d (the lab's st.draft) holds a note not saved: text typed for a new pin or box, or an edit's note that
  // is not its pin's (pins: the lab's) any more.
  const unsaved = (d, pins) => Boolean(d) && String(d.text || '').trim() !== ''
    && (!d.editId || d.text !== ((pins || []).find((p) => p.id === d.editId) || {}).note);
  // True when the lab's draft holds a note not saved, which is then kept, and its composer asks for a Save or a Cancel
  // first (bug: a new mark, or Edit of a saved pin, put an empty composer or that pin's note in its place, with no Undo).
  function held(st, api) {
    if (!unsaved(st.draft, st.pins)) return false;
    st.draft.why = 'Save or cancel this note before you put another.'; api.paint(); quiet('plan-pin-text');
    return true;
  }
  // repo, plan, name and digest (and `source` for its source) -> {busy, controls, text, failed, plan}: a version's
  // controls, or its source text, as read, under plan record plan
  const docs = new Map();
  const docKey = (repo, id, v, source) => [repo, id, v.name, v.digest, ...(source ? ['source'] : [])].join('\n');
  // Version v of plan id read now, by its name and digest: a promise of its controls (those of the page the lab's frame
  // shows, which the server cleans), or with source of its text as stored (&source=1, text/plain only), or of the
  // server's refusal. Stage 5's Mockup control map counts the lines of the source, as the filing does (bug: it counted
  // the cleaned page's, which has no script, so a control a script draws was lost and later ones took another line).
  function fetchDoc(repo, id, v, source) {
    if (typeof window.fetch !== 'function') return Promise.reject(new Error('this browser cannot read it'));
    return window.fetch(`${mockUrl(repo, id, v)}${source ? '&source=1' : ''}`)
      .then((res) => {
        if (!res.ok) return Promise.reject(Object.assign(new Error(`the server answered ${res.status}`), { status: res.status }));
        const t = String((res.headers && res.headers.get('Content-Type')) || '');
        return !source || t.split(';')[0].trim() === 'text/plain' ? res.text()
          : Promise.reject(new Error(`the server gave ${t || 'no type'}, not the source as text/plain: restart the Board's server`));
      })
      .then((t) => (source ? String(t) : controlsOf(new window.DOMParser().parseFromString(String(t), 'text/html'))));
  }
  const failure = (e) => (e && e.message) || String(e);
  // The controls of version v of plan record plan, or with source its source text (stage 5's Mockup control map,
  // parts/plan-file.js), read once (done: called when the read ends); null until read. A
  // failed read is kept only while plan is the record in view: once the plan list is read again (each read gives new
  // records), the version is read again, as it may be back at its digest.
  function readDoc(repo, plan, v, done, source) {
    const k = docKey(repo, plan.id, v, source), was = docs.get(k);
    if (was && !(was.failed && was.plan !== plan)) return was;
    const r = { busy: true, controls: null, text: null, failed: '', plan };
    docs.set(k, r);
    fetchDoc(repo, plan.id, v, source)
      .then((c) => { if (source) r.text = c; else r.controls = c; }, (e) => { r.failed = failure(e); })
      .finally(() => { r.busy = false; done(); });
    return r;
  }
  // The check of a lab frame of version v of api.plan, just drawn: a frame asks the server for v once, when it is drawn
  // new (canvas() keeps a frame and its check across draws), and the Board cannot see what it got, so it reads v again
  // at once, kept as readDoc's. A promise of '' if the server still
  // serves v by its digest, or of why not (whole: of {why, status}, the server's answer, 409 for v saved again); on a
  // failure the lab is drawn again, and its layer then takes no pin or box.
  function frameCheck(api, v, whole) {
    const k = docKey(api.repo, api.plan.id, v), keep = (controls, failed) => docs.set(k, { busy: false, controls, text: null, failed, plan: api.plan });
    return fetchDoc(api.repo, api.plan.id, v).then((c) => { keep(c, ''); return ''; }, (e) => {
      keep(null, failure(e)); api.paint();
      return whole ? { why: failure(e), status: e && e.status } : failure(e);
    });
  }
  // Whether the server served the lab frame of token its version (GET plan/mockup-seen): a promise of '' if it did,
  // of why not (a string: the server said it did not), or of {now: why} if the Board could not ask (a network
  // failure, another answer), which says nothing of the frame. Only this tells what the frame got: a read of v apart
  // from it can find v back at its sha256 after the frame got the 409 of another version.
  function frameServed(token, v) {
    if (typeof window.fetch !== 'function') return Promise.resolve({ now: 'this browser cannot ask' });
    return window.fetch(`plan/mockup-seen?frame=${token}`)
      .then((res) => (res.ok ? '' : res.status === 404 ? `the frame was not served ${v.name}` : { now: `the server answered ${res.status}` }), (e) => ({ now: failure(e) }));
  }
  const notServed = (why) => typeof why === 'string' && why !== '';
  // ---- the lab ----
  function seg(h, label, opts, on, id, pick, off = () => false) {
    const g = h('div', 'rules-seg');
    g.setAttribute('role', 'group'); g.setAttribute('aria-label', label);
    opts.forEach(([k, text]) => {
      const b = h('button', 'btn rules-tog', text);
      b.type = 'button'; b.id = `${id}-${k}`; b.disabled = off(k);
      b.setAttribute('aria-pressed', String(k === on));
      b.addEventListener('click', () => pick(k));
      g.append(b);
    });
    return g;
  }
  const btn = (h, text, cls, id, fn, off = false) => {
    const b = h('button', cls, text);
    b.type = 'button'; b.id = id; b.disabled = off;
    b.addEventListener('click', fn);
    return b;
  };
  const clone = (pins) => pins.map((p) => Object.assign({}, p, { replies: p.replies.slice() }));
  // A change of the pins, with Undo back to them as they were, kept on the host (keepPins()). A newer plan record held
  // (st.held: also one given after api, as while Save checks a new pin's frame) is merged with the change before it is
  // sent, and ends its Undo (hostPins()). Bugs: the change and its Undo were put on the list from before it, also while
  // a PUT waited, and their PUT erased a pin another page saved. Its Undo keeps the marks of Undo (st.undid) as they
  // were; a pin the change changes is no longer one Undo put back.
  function change(st, api, words, fn) {
    const was = new Map(st.pins.map((p) => [p.id, canon([p])]));
    st.undo = { pins: clone(st.pins), words, undid: new Map(st.undid) }; fn();
    st.pins.forEach((p) => { if (was.get(p.id) !== canon([p])) st.undid.delete(p.id); });
    hostPins(st, st.held, true); keepPins(st, api);
  }
  // The pins of lab st's Undo put back, with the marks of Undo kept with them, and each pin they change marked as put
  // back by Undo of the last change (st.undid: merge()), whose number is put.made (keepPins() was last called for it),
  // unless a mark kept already names that copy (an earlier Undo). An Undo with no marks kept (not made by change())
  // leaves the marks as they are.
  function putBack(st) {
    const u = st.undo, now = new Map(st.pins.map((p) => [p.id, canon([p])]));
    if (u.undid) st.undid = u.undid;
    u.pins.forEach((p) => {
      const k = canon([p]), had = st.undid.get(p.id);
      if (now.get(p.id) !== k && !(had && had.to === k)) st.undid.set(p.id, { to: k, made: st.put.made });
    });
    st.pins = u.pins; st.undo = null;
  }
  // Undo of lab st's last change (its Undo button): the composer and reply are closed, then a newer plan record held
  // (while they were open or a PUT waited) is merged with the pins (hostPins()), which ends Undo; only an Undo still
  // there puts its pins back and sends them. Bug: Undo PUT the list from before a pin another page saved since.
  // A change that still waits for its PUT is never sent: its pins are put back first and its wait ends, so a newer
  // record held while it waited is taken too, merged with the pins put back (merge(): they may hold earlier changes
  // that waited for the same PUT), and the result is sent. Bugs: Undo before the wait ended passed over that record and
  // PUT the list from before the other page's pin; and, when it took that record, it lost those earlier changes.
  function undo(st, api) {
    const put = st.put;
    st.draft = null; st.reply = null;
    if (put.waiting && st.undo) {
      put.gen += 1; put.waiting = false; putBack(st);
      hostPins(st, st.held, true); keepPins(st, api);
      return;
    }
    hostPins(st, st.held, true);
    if (!st.undo) return;
    putBack(st); keepPins(st, api);
  }
  const KEEP_MS = 1000;  // the pins go to the host this long after their last change
  // The pins of lab st sent to the host (PUT api/plans/<id>/pins) KEEP_MS after the last change: a change made before
  // then puts the send off again (gen; waiting while a change's wait runs). One PUT at a time: a send due while one is in
  // flight is made once it ends, with the pins as they are then, so no change is lost to a PUT that ends after it; if a
  // newer change waits then, its own timer sends. A newer plan record held while the PUT waited is merged with the pins
  // first (hostPins()), so the PUT keeps a pin another page saved then. Each PUT has the base put.at, so the host
  // refuses it when another page saved pins this lab has not read yet (they are merged at the next read: put.fail).
  // Bug: a PUT sent before that read (also Undo's) replaced the host's list and erased those pins. A refusal is said in
  // the lab until a later PUT is taken. The mark() of each PUT's end is kept (put.ended: hostPins(); Infinity while it
  // is in flight). After a read passed
  // over as one that may be from before that end (put.stale), the plan list is read again (api.read()) and its record
  // taken first, so the PUT keeps a pin another page saved while the last PUT was in flight; a failed read is said as a
  // refusal. Each call takes the next number (put.made: a change, or an Undo), and a PUT the host took sets put.kept to
  // the number as it was when that PUT was sent. A PUT sent online whose answer was lost (the fetch failed) adds that
  // number to put.lost, as the host may have kept it (an Undo the merge drops for it has its text kept in st.dropped: lostSaid()); one sent while the browser said it was offline (navigator.onLine)
  // never left it. Bug: Undo after such a PUT put back a pin another tab deleted since, and the next PUT stored it again.
  function keepPins(st, api) {
    st.put.made += 1;
    if (typeof window.fetch !== 'function') return;
    const put = st.put, gen = ++put.gen, id = api.plan.id, repo = api.repo;
    const refused = (why) => { st.said = put.fail = `The pins are not kept on the host: ${why}. They are kept at the next change.`; api.paint(); };
    const send = () => {
      if (put.busy) { put.again = true; return; }
      const was = st.pins;
      hostPins(st, st.held, true);
      if (st.pins !== was) api.paint();
      if (put.stale) {
        put.busy = true; put.again = false;
        api.read().then((r) => {
          const plan = (Array.isArray(r.list) ? r.list : []).find((p) => obj(p) && p.id === id);
          if (r.failed || !plan) return r.failed || `the plan list has no plan ${id}`;
          const was = st.pins;
          hostPins(st, plan, true); put.stale = false;  // the read began after the last PUT ended: its record is taken
          if (st.pins !== was) api.paint();
          return '';
        }, failure).then((why) => {
          put.busy = false;
          if (why) refused(why);
          if (!put.waiting && (!why || put.again)) send();
        });
        return;
      }
      put.busy = true; put.again = false; put.ended = Infinity;  // not ended: a read begun now may be from before it
      const pins = clone(st.pins), base = put.at, made = put.made;
      const online = !(window.navigator && window.navigator.onLine === false);  // offline, the PUT never leaves the browser
      let lost = false;  // no answer came (the fetch failed): the host may have kept the PUT
      put.known = put.known.concat(canon(pins)).slice(-KNOWN);
      window.fetch(`api/plans/${encodeURIComponent(id)}/pins`, { method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ repo, pins, base }) })
        .then((res) => (res.ok ? '' : res.text().then((t) => String(t).trim() || `the server answered ${res.status}`)), (e) => { lost = true; return failure(e); })
        .catch(failure)
        .then((why) => {
          put.busy = false; put.ended = mark();
          if (!why) { put.base = pins; put.at = pins; put.kept = made; }
          if (lost && online) put.lost.add(made);  // for Undo alone (merge()): the base stays, as the host may not have the PUT
          if (why) refused(why);
          else if (put.fail) { if (st.said === put.fail) st.said = ''; put.fail = ''; api.paint(); }
          if (put.again && !put.waiting) send();
        });
    };
    put.waiting = true;
    window.setTimeout(() => { if (gen === put.gen) { put.waiting = false; send(); } }, KEEP_MS);
  }
  const where = (p) => p.anchor || `${p.kind} (${Math.round(p.x)}%, ${Math.round(p.y)}%)`;
  // The mean cost beside each mockup action, from the plan or its saved talk.
  function sendText(ctx, messages, p) {
    const u = window.PLAN_DEC.moreUsd(messages, p);
    return window.PLAN_REVIEW.estWords(ctx, u);
  }
  // A dropped Undo d of st.dropped (lostSaid()) drawn: its head, then each text in a box of its own with its own Copy.
  function droppedEl(h, ctx, d) {
    const box = h('div', 'board-from mock-said mock-dropped');
    box.append(ctx.text.fill(h('p'), d.head, '', new Set(), 'why'), ...d.texts.map((t) => ctx.textRows(t, 'seen', 'Copy the text')));
    return box;
  }
  // The lab's toolbar: tool, width, theme, fit, version and Compare, for version v of list at viewport vp.
  function toolbar(h, ctx, api, st, list, v, vp, tool, pinnable) {
    // A change of version, width or theme closes the composer: what it holds is of the one it was opened on.
    const scope = (fn) => () => { fn(); st.draft = null; st.reply = null; st.active = ''; api.paint(); };
    const bar = h('div', 'mock-toolbar'), pick = h('div', 'mock-pick');
    // A change of tool keeps a note not saved (bug: Pin to Box dropped it); a draft with none goes.
    bar.append(seg(h, 'Annotation tool', TOOLS, tool, 'plan-mock-tool', (k) => { st.tool = k; if (!unsaved(st.draft, st.pins)) st.draft = null; api.paint(); }, () => !pinnable),
      seg(h, 'Viewport', VIEWPORTS.map(([k, , px]) => [k, String(px)]), vp[0], 'plan-mock-vp', (k) => scope(() => { st.viewport = k; })()),
      seg(h, 'Mockup theme', THEMES, st.theme, 'plan-mock-theme', (k) => scope(() => { st.theme = k; })()),
      btn(h, st.fit ? 'Fit ✓' : 'Exact px', 'btn btn-quiet', 'plan-mock-fit', () => { st.fit = !st.fit; api.paint(); }));
    const ver = h('select', 'field board-select');
    ver.id = 'plan-mock-ver'; ver.setAttribute('aria-label', 'Mockup version');
    list.forEach((x) => { const o = h('option', null, x.name); o.value = x.name; o.selected = x === v; ver.append(o); });
    ver.addEventListener('change', scope(() => { st.version = ver.value; }));
    pick.append(ver, btn(h, 'Compare', 'btn', 'plan-compare', () => compare(h, ctx, api), list.length < 2));
    bar.append(pick);
    return bar;
  }
  function otherPins(h, side, st, here, list, api) {
    for (const pin of st.pins) {
      if (here.includes(pin)) continue;
      const version = list.find((x) => x.digest === pin.digest);
      if (!version) continue;
      const theme = THEMES.find(([k]) => k === pin.theme)[1];
      side.append(btn(h, `Show #${pin.num} · ${version.name} / ${vpOf(pin.viewport)[2]} ${theme}`, 'btn btn-quiet', `plan-show-${pin.id}`, () => api.pin(pin)));
    }
  }
  // Stage 3 drawn from api: {plan, repo, dr, busy, paint() (the page drawn again, the focus kept on the control of
  // its id), armNewest (a planner turn armed in the bar), pick(n) (stage n opened: Back to decisions),
  // read() (the plan list read again: a promise of the read, {list, failed}, once it ends)} (plan-page.js's).
  function choices(h, pick, create, busy) {
    const row = h('div', 'plan-dec-btns');
    row.append(btn(h, 'Create mockup', 'btn btn-primary', 'plan-mock-create', create, busy),
      btn(h, 'Choose options', 'btn', 'plan-mock-back', () => pick(2)));
    return row;
  }
  function heading(h, sec, list, bad, creating) {
    const top = h('div', 'mock-pins-head');
    top.append(h('h3', 'board-head', list.length ? 'Mockup' : 'Mockup · optional'));
    sec.append(top);
    if (bad) sec.append(h('p', 'board-from', `${bad} mockup${bad === 1 ? '' : 's'} of the plan could not be read, so ${bad === 1 ? 'it is' : 'they are'} not shown.`));
    if (creating) sec.append(h('p', 'board-from', 'The mockup is being created. It shows here when the run ends.'));
    return top;
  }
  function el(h, ctx, api) {
    const sec = h('section', 'plan-stage plan-mockup'), { list, bad } = versionsOf(api.plan), st = stateOf(api.dr, api.plan);
    sec.dataset.stage = '3';
    keepDropped(ctx, api, st);
    const top = heading(h, sec, list, bad, api.creating);
    if (api.creating && !list.length) return sec;
    const review = btn(h, 'Draft & review →', 'btn btn-primary', 'plan-mock-review', () => api.pick(4));
    const view = inView(list, st), { v, vp, here } = view;
    if (!v) {
      const row = choices(h, api.pick, api.create, api.busy);
      row.append(review);
      sec.append(row);
      return sec;
    }
    st.version = v.name;
    // A version the server refused (saved again since the plan list was read) takes no pin or box: its frame shows
    // the server's error page, not the text of v.digest.
    const doc = readDoc(api.repo, api.plan, v, api.paint), pinnable = vp[3] && !doc.failed, tool = pinnable ? st.tool : 'browse';
    sec.append(toolbar(h, ctx, api, st, list, v, vp, tool, pinnable));
    if (v.from) sec.append(ctx.text.fill(h('p', 'board-from'), `Started from: ${v.from.join(', ')}`, '', new Set(), 'why'));
    if (st.draft) sec.append(composer(h, ctx, st, api, v, doc));
    if (st.said && !st.dropped.some((d) => droppedSaid(d) === st.said)) sec.append(ctx.text.fill(h('p', 'board-from mock-said'), st.said, '', new Set(), 'why'));
    sec.append(...st.dropped.map((d) => droppedEl(h, ctx, d)));
    if (st.unkept && st.dropped.length) sec.append(h('p', 'board-from mock-said mock-unkept', 'This browser tab could not store these texts, so a reload of the page loses them. Copy each text now. The Board loads a new version only when you click Reload two times.'));
    if (vp[3] && doc.failed) sec.append(ctx.text.fill(h('p', 'board-from mock-said'), `The Board could not read ${v.name} (${doc.failed}): it may have been saved again. No pin or box can be put on it until the Board reads the plan again.`, '', new Set(), 'why'));
    const grid = h('div', 'mock-grid'), side = h('div', 'mock-pins');
    grid.append(canvas(h, ctx, st, api, v, vp, tool, here), side);
    const head = h('div', 'mock-pins-head');
    head.append(h('strong', null, `Pins on ${v.name} (${vp[1]}, ${st.theme})`), btn(h, 'Back to decisions', 'btn btn-sm btn-quiet', 'plan-mock-back', () => api.pick(2)));
    side.append(head);
    if (!vp[3]) side.append(h('p', 'board-from', '768px is a preview: pins are kept at 1280px and 390px.'));
    else if (!here.length) side.append(h('p', 'board-from', 'No pins on this version, width and theme. Use Pin or Box to mark a control, or Ask for a change.'));
    here.forEach((p) => side.append(pinCard(h, ctx, st, api, p)));
    otherPins(h, side, st, here, list, api);
    if (st.undo) {
      const row = h('div', 'plan-bar-row mock-undo');
      row.append(h('span', 'plan-bar-what', st.undo.words), btn(h, 'Undo', 'btn btn-quiet', 'plan-pin-undo', () => {
        undo(st, api); api.paint(); quiet('plan-mock-layer');
      }));
      side.append(row);
    }
    actions(h, ctx, api, st, view, top, review, sec);
    sec.append(grid);
    return sec;
  }
  function actions(h, ctx, api, st, { v, vp, open }, top, review, sec) {
    const n = open.length, msg = open.map((p) => `#${p.num} ${where(p)}${p.kind === 'box' ? ` ${Math.round(p.w)}% x ${Math.round(p.h)}%` : ''}: ${p.note}${p.replies.map((r) => `\n  Reply: ${r}`).join('')}`).join('\n');
    const target = `Update mockup ${v.name} (${vp[1]}, ${st.theme} theme)`;
    const pins = n ? ` from these open pins:\n${msg}` : '';
    const iterate = (message, request, change) => api.armNewest('mockup', { message },
      `Ask the planner of plan ${api.plan.id} to ${request}`, { change });
    const price = sendText(ctx, (api.dr.talk[api.plan.id] || {}).messages, api.plan);
    const cost = () => h('span', 'board-from mock-estimate', price);
    if (n) {
      const estimate = cost();
      estimate.id = 'plan-pins-estimate';
      top.append(btn(h, `Update from ${n} open pins`, 'btn btn-primary', 'plan-pins-send',
        () => iterate(target + pins, `update its mockup from ${n} open pin${n === 1 ? '' : 's'}`), api.busy), estimate);
    }
    top.append(btn(h, 'Make it again', 'btn', 'plan-mock-again',
      () => iterate(`Version ${v.name} was refused as a whole. Do not start from it.`, `make the mockup again without using ${v.name}`), api.busy), cost(),
      btn(h, 'Ask for a change', 'btn', 'plan-mock-change', () => {
        st.change ||= { text: '' };
        api.paint();
        quiet('plan-change-text');
      }, api.busy), cost(), review);
    if (st.change?.run <= api.plan.run && !api.creating) st.change = null;
    if (st.change) {
      const row = h('div', 'plan-dec-btns'), field = h('textarea', 'field mock-text');
      field.id = 'plan-change-text';
      field.placeholder = 'What should change in this mockup?';
      field.setAttribute('aria-label', field.placeholder);
      field.value = st.change.text;
      field.disabled = api.busy;
      const send = btn(h, 'Send', 'btn btn-primary', 'plan-change-send',
        () => iterate(`${target}${pins}\n${field.value}`, `change mockup ${v.name}`, st.change), api.busy || !field.value.trim());
      field.addEventListener('input', () => {
        st.change = { text: field.value };
        send.disabled = api.busy || !field.value.trim();
      });
      row.append(field, send);
      sec.append(row);
    }
  }
  // The frame canvas() draws, st.frame: {was, the frame kept from the draw before, or null; kept, that frame or a new
  // one}, by the rule above canvas().
  function keptFrame(h, st, api, v, vp) {
    const key = [docKey(api.repo, api.plan.id, v), vp[0], st.theme, st.fit].join('\n'), f = st.frame;
    const was = f && f.key === key && f.scroll.isConnected && !(f.bad && f.plan !== api.plan) ? f : null;
    const kept = was || { key, token: frameToken(), seen: null, bad: false, plan: null, scroll: h('div', `mock-scroll${st.fit ? ' fit' : ''}`) };
    st.frame = kept;
    if (!kept.bad && kept.plan !== api.plan) {
      // A kept frame under a new plan record: the server is asked what it served it, as a frame can get the error page
      // of v saved again while its own check reads v. It is asked once the frame has loaded, as the server notes a
      // frame only once it has written its page (it waits for a page it still writes: plan_frame_wait()). Bug: asked
      // while the frame loaded, it got 404 and was drawn new.
      if (kept.plan) kept.loaded.then(() => frameServed(kept.token, v)).then((why) => { if (notServed(why) && st.frame === kept && !kept.bad) { kept.bad = true; kept.plan = null; api.paint(); } });
      kept.plan = api.plan;
    }
    return { was, kept };
  }
  // The mockup in its scroll box, with the layer the pins are put on over it.
  // The scroll box, its stage and its frame (with the frame's token and check, st.frame) are kept from the draw before
  // while they show the same page: the version (docKey()), width, theme and fit. Then only the layer is drawn again, and
  // a mock-scroll-hold stands in the new draw where swap() keeps the box. A read of v that fails or ends well does not
  // draw a new frame: only a frame the Board found may not show v (bad: its own check failed, or the server said it
  // was not served v, at Save or, once the frame has loaded, at its first draw under a new plan record) is drawn new,
  // once the plan list is read again (a new plan record, kept.plan the last one it was drawn under before), as v is
  // read again then and may be served again. Bug: each draw, as a pin's open or save, made a new box and frame, so the mockup loaded again and
  // its box went back to the top.
  function canvas(h, ctx, st, api, v, vp, tool, here) {
    const { was, kept } = keptFrame(h, st, api, v, vp);
    const box = h('div', 'mock-canvas'), layer = h('div', 'mock-layer');
    layer.id = 'plan-mock-layer'; layer.dataset.tool = tool;
    if (tool !== 'browse') {
      layer.tabIndex = 0;
      layer.setAttribute('role', 'application');
      layer.setAttribute('aria-label', `The mockup, to put a ${tool} on: the arrow keys move the mark, Enter puts it there`);
    }
    here.forEach((p) => {
      const m = h('button', `mock-${p.kind}${st.active === p.id ? ' active' : ''}`, String(p.num));
      m.type = 'button'; m.dataset.pin = p.id; m.setAttribute('aria-label', `Pin ${p.num}: ${p.note}`);
      at(m, p);
      m.addEventListener('click', (e) => { e.stopPropagation(); st.active = p.id; api.paint(); });
      layer.append(m);
    });
    if (st.draft && !st.draft.editId) { const d = h('span', `mock-${st.draft.kind} draft`); at(d, st.draft); layer.append(d); }
    const mark = h('span', 'mock-mark');
    mark.style.left = `${st.mark.x}%`; mark.style.top = `${st.mark.y}%`;
    layer.append(mark);
    if (tool !== 'browse' && !kept.seen) kept.seen = frameCheck(api, v).then((why) => { if (why) kept.bad = true; return why; });
    placing(layer, mark, st, api, tool, v.digest, tool === 'browse' ? null : kept.seen, kept.token);
    let scroll = kept.scroll;
    if (was) {
      scroll.querySelector('.mock-layer').replaceWith(layer);
      scroll = h('div', 'mock-scroll-hold');
      scroll.keep = kept.scroll;
    } else {
      const stage = h('div', 'mock-stage');
      stage.dataset.vp = vp[0]; stage.dataset.px = String(vp[2]);
      const f = frame(h, mockUrl(api.repo, api.plan.id, v, kept.token), `Mockup ${v.name}, ${vp[1]}, sandboxed`, st.theme);
      kept.loaded = new Promise((done) => f.addEventListener('load', done, { once: true }));
      stage.append(f, layer);
      if (st.fit) { stage.classList.add('fit'); after(() => fit(stage)); }
      scroll.append(stage);
    }
    const foot = h('div', 'mock-foot');
    foot.append(ctx.text.fill(h('span', 'board-from'), `Isolated \`<iframe sandbox="">\` · ${v.name} · ${vp[1]} · ${st.theme} · ${here.length} pin${here.length === 1 ? '' : 's'} of this version, width and theme.`, '', new Set(), 'why'),
      h('span', 'board-from', !vp[3] ? 'Preview only: no pins at this width.' : tool === 'browse' ? 'Browse: neither Enter nor a click puts a pin or box.'
        : 'Keyboard: focus the mockup, move the mark with the arrow keys, Enter to put it there.'));
    box.append(scroll, foot);
    return box;
  }
  // Root shows studio, a new draw of the Plan page, in place of its old draw. Where studio keeps the lab's scroll box
  // (canvas(): its mock-scroll-hold), the box never leaves the page, as a frame taken out of the page (even moved by
  // insertBefore) loads again and its box goes back to the top: the old draw's elements that hold the box take the
  // new draw's attributes and children in place, and the new draw's elements on that line, which hold no listener,
  // are dropped. If the old draw does not hold the box on the same line of elements, the box moves to the hold. The
  // attributes are written with ctx.setAttr (only a value that differs).
  function swap(root, studio, ctx) {
    const hold = studio.querySelector('.mock-scroll-hold'), box = hold && hold.keep;
    if (!box) { root.replaceChildren(studio); return; }
    const line = (n, top) => { const a = [n]; while (a[0] !== top && a[0].parentNode) a.unshift(a[0].parentNode); return a[0] === top ? a : null; };
    const fresh = line(hold, studio), old = line(box, root);
    if (!old || old.length !== fresh.length + 1 || fresh.some((n, i) => n.tagName !== old[i + 1].tagName)) {
      root.replaceChildren(studio); hold.replaceWith(box); return;
    }
    Array.from(root.childNodes).forEach((n) => { if (n !== old[1]) n.remove(); });
    for (let i = 0; i < fresh.length - 1; i++) {
      const was = old[i + 1], now = fresh[i], keep = old[i + 2], skip = fresh[i + 1];
      Array.from(was.attributes).forEach((a) => { if (!now.hasAttribute(a.name)) ctx.setAttr(was, a.name, null); });
      Array.from(now.attributes).forEach((a) => ctx.setAttr(was, a.name, a.value));
      Array.from(was.childNodes).forEach((n) => { if (n !== keep) n.remove(); });
      let before = true;
      Array.from(now.childNodes).forEach((n) => {
        if (n === skip) before = false;
        else if (before) was.insertBefore(n, keep);
        else was.append(n);
      });
    }
  }
  // The layer's ways to open a composer with tool: a click (pin), a drag (box), or Enter at the mark the arrow keys move.
  // The draft keeps digest, the sha256 of the version the frame was asked for, seen, the frameCheck() of the frame it
  // was put on, and frame, that frame's token: its points are of v's text only if that check ends well and the server
  // served that frame v (frameServed(), at Save: saveNew()).
  // A draft that holds a note not saved keeps it: a new mark asks for a Save or a Cancel first (bug: a click on the
  // mockup put an empty composer in its place, with no Undo).
  function placing(layer, mark, st, api, tool, digest, seen, frame) {
    const open = (kind, x, y, w, hh) => {
      if (held(st, api)) return;
      st.draft = { kind, x, y, w, h: hh, editId: '', text: '', anchor: '', why: '', digest, seen, frame }; st.reply = null; api.paint(); quiet('plan-pin-text');
    };
    const pct = (e) => { const r = layer.getBoundingClientRect(); return r.width > 0 && r.height > 0 ? { x: clamp(((e.clientX - r.left) / r.width) * 100), y: clamp(((e.clientY - r.top) / r.height) * 100) } : null; };
    layer.addEventListener('click', (e) => { const p = tool === 'pin' && !e.target.closest('[data-pin]') ? pct(e) : null; if (p) open('pin', p.x, p.y, 0, 0); });
    // The next press anywhere, here or outside the layer, starts with no drag: a release outside the layer never comes
    // to its mouseup. Bug: a later release on the layer opened a box from that old start.
    layer.addEventListener('mousedown', (e) => {
      if (tool !== 'box' || e.target.closest('[data-pin]')) return;
      st.drag = pct(e);
      document.addEventListener('mousedown', () => { st.drag = null; }, { capture: true, once: true });
    });
    layer.addEventListener('mouseup', (e) => {
      const a = st.drag, b = tool === 'box' ? pct(e) : null;
      st.drag = null;
      if (!a || !b || (Math.abs(b.x - a.x) < MIN_BOX && Math.abs(b.y - a.y) < MIN_BOX)) return;
      open('box', Math.min(a.x, b.x), Math.min(a.y, b.y), Math.abs(b.x - a.x), Math.abs(b.y - a.y));
    });
    layer.addEventListener('keydown', (e) => {
      const mv = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key];
      if (tool === 'browse' || e.target !== layer || e.altKey || e.ctrlKey || e.metaKey) return;
      if (mv) {
        e.preventDefault();
        const s = e.shiftKey ? BIG : STEP;
        st.mark = { x: clamp(st.mark.x + mv[0] * s), y: clamp(st.mark.y + mv[1] * s) };
        mark.style.left = `${st.mark.x}%`; mark.style.top = `${st.mark.y}%`;
      } else if (e.key === 'Enter') {
        e.preventDefault();
        const { x, y } = st.mark;
        if (tool === 'pin') open('pin', x, y, 0, 0);
        else open('box', Math.min(x, 100 - KEY_BOX[0]), Math.min(y, 100 - KEY_BOX[1]), KEY_BOX[0], KEY_BOX[1]);
      }
    });
  }
  function at(m, p) {
    m.style.left = `${p.x}%`; m.style.top = `${p.y}%`;
    if (p.kind === 'box') { m.style.width = `${p.w}%`; m.style.height = `${p.h}%`; }
  }
  const after = (fn) => (typeof window.requestAnimationFrame === 'function' ? window.requestAnimationFrame(fn) : fn());
  // The style of a stage px wide and hgt high in a scroll box w wide: scaled to the box's width, never above its own
  // size, with the height the scale takes off given back under it, as a transform keeps the stage's height in the
  // layout (bug: Fit left a blank under the mockup, and the box scrolled for nothing).
  const fitStyle = (w, px, hgt) => (w > 0 && w < px ? { transform: `scale(${w / px})`, marginBottom: `${(w / px - 1) * hgt}px` } : { transform: '', marginBottom: '' });
  function fit(stage) {
    const s = fitStyle(stage.parentElement ? stage.parentElement.clientWidth : 0, Number(stage.dataset.px), stage.offsetHeight);
    stage.style.transform = s.transform; stage.style.marginBottom = s.marginBottom;
  }
  window.addEventListener('resize', () => document.querySelectorAll('.mock-stage.fit').forEach(fit));
  // Save of the new pin or box d of version v: kept (keep()) once the check of the frame it was put on ends, and then
  // served(): the server's word on what that frame got (frameServed()), then check(): a check of v now (frameCheck()),
  // with the note as it is then: a Save clicked again while they run keeps nothing more. Not kept (refuse(why)) if the
  // frame's check or served() fails (its points may be of the page the server gave in place of v), or served() could
  // not ask or check() fails ({now} or {why, status}: a 409 is v replaced since it was put, any other a read that did
  // not end, as a timeout),
  // or if it was put on another sha256 of v (the plan list read again since); empty() if the note is empty by then.
  // Bugs: the frame's check alone was read, which could read v before the frame got the 409 of v saved again; then a
  // second read of v alone, which v restored to its sha256 passed too; then a v replaced after a good frame was said
  // to be the page put in place of v; then a read that timed out was said to be v saved again.
  function saveNew(st, d, v, served, check, keep, refuse, empty) {
    const what = d.kind === 'box' ? 'box' : 'pin';
    const now = () => check().then((x) => (x ? { now: x.why, again: x.status === 409 } : ''));
    d.seen.then((why) => why || (d.digest === v.digest ? served().then((w) => w || now()) : '')).then((why) => {
      if (st.draft !== d) return;
      if (why && why.again) refuse(`The ${what} is not saved: ${v.name} was saved again since you put it (${why.now}). Cancel it and put it again.`);
      else if (why && why.now) refuse(`The ${what} is not saved: ${v.name} could not be read again to check it (${why.now}). Save it again when the server answers.`);
      else if (why) refuse(`The ${what} is not saved: it was put on the page the server gave in place of ${v.name} (${why}). Cancel it and put it again.`);
      else if (d.digest !== v.digest) refuse(`The ${what} is not saved: ${v.name} was saved again since you put it. Cancel it and put it again.`);
      else if (!d.text.trim()) empty();
      else keep();
    });
  }
  function anchorSelect(h, doc, d) {
    const a = h('select', 'field mock-anchor');
    a.id = 'plan-pin-anchor';
    a.append(new window.Option('No control', ''));
    const names = new Set((doc.controls || []).map((c) => c.text));
    if (d.anchor) names.add(d.anchor);
    names.forEach((name) => a.append(new window.Option(name, name)));
    a.value = d.anchor;
    a.addEventListener('change', () => { d.anchor = a.value; });
    return a;
  }
  // The composer of a new pin or box (draft d), or of an edit of one: Save, Cancel, and the control it is on.
  function composer(h, ctx, st, api, v, doc) {
    const d = st.draft, box = h('div', 'mock-composer'), was = d.editId ? st.pins.find((p) => p.id === d.editId) : null;
    box.id = 'plan-pin-composer';
    box.append(h('strong', null, was ? `Edit pin #${was.num}` : `New ${d.kind === 'box' ? 'region box' : 'pin'} at (${Math.round(d.x)}%, ${Math.round(d.y)}%)`));
    const t = h('textarea', 'field mock-text'), lab = h('label', 'plan-label', 'Control in this version'), a = anchorSelect(h, doc, d);
    t.id = 'plan-pin-text'; t.rows = 2; t.value = d.text; t.placeholder = 'The change to make here'; t.setAttribute('aria-label', 'The change to make here');
    t.maxLength = NOTE_MAX;
    lab.htmlFor = a.id;
    t.addEventListener('input', () => { d.text = t.value; });
    const cancel = () => { st.draft = null; api.paint(); quiet(was ? `plan-pin-edit-${was.id}` : 'plan-mock-layer'); };
    const keep = (note, controls) => {
      const got = anchorOf(controls, d.anchor, was);
      if (was) change(st, api, `Edited pin #${was.num}.`, () => Object.assign(was, { note, anchor: got.anchor, control: got.control }));
      else {
        const num = st.seq + 1;
        change(st, api, `Added pin #${num}.`, () => {
          st.seq = num;
          st.pins.push({ id: `pin-${num}`, num, digest: v.digest, viewport: st.viewport, theme: st.theme, kind: d.kind, x: d.x, y: d.y, w: d.w, h: d.h, note, anchor: got.anchor, control: got.control, status: 'open', replies: [] });
        });
      }
      st.said = got.why; st.draft = null;
      api.paint(); quiet('plan-mock-layer');
    };
    const refuse = (why) => { d.why = why; api.paint(); quiet('plan-pin-text'); };
    const empty = () => refuse('Write the change first: an empty pin is not saved.');
    // v's controls as last read when the pin is kept, not doc's of this draw: Save's own read of v (frameCheck()) may
    // have ended since, as after a read that timed out, whose doc had no controls.
    const controls = () => (docs.get(docKey(api.repo, api.plan.id, v)) || doc).controls;
    // A frame the server said it did not serve v is drawn new once the plan list is read again (canvas()); one the
    // Board could not ask about is kept, and Save is refused as a read that did not end. Bug: a network failure marked
    // a good frame bad.
    const served = () => frameServed(d.frame, v).then((why) => { if (notServed(why) && st.frame && st.frame.token === d.frame) st.frame.bad = true; return why; });
    const save = () => {
      if (!d.text.trim()) empty();
      else if (d.text.length > NOTE_MAX) refuse(`Use at most ${NOTE_MAX} characters for a note.`);
      else if (was) keep(d.text.trim(), controls());
      else saveNew(st, d, v, served, () => frameCheck(api, v, true), () => keep(d.text.trim(), controls()), refuse, empty);
    };
    const saveButton = btn(h, 'Save', 'btn btn-primary', 'plan-pin-save', save);
    [t, a].forEach((f) => f.addEventListener('keydown', (e) => {
      if (e.key === 'Escape' && !e.defaultPrevented) { e.preventDefault(); cancel(); } else if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); saveButton.click(); }
    }));
    box.append(t, lab, a);
    if (d.why) box.append(h('p', 'board-from mock-why', d.why));
    const row = h('div', 'plan-dec-btns');
    row.append(btn(h, 'Close', 'btn btn-quiet', 'plan-pin-close', cancel), btn(h, 'Cancel', 'btn btn-quiet', 'plan-pin-cancel', cancel), saveButton);
    box.append(row);
    return box;
  }
  // Pin p's card: where it is, its note and replies, Edit, Delete, Reply and Mark addressed (or Reopen).
  function pinCard(h, ctx, st, api, p) {
    const card = h('div', `mock-pin-card${st.active === p.id ? ' active' : ''}`), top = h('div', 'onboard-line');
    card.dataset.pin = p.id;
    top.append(h('span', 'chip chip-info', `#${p.num}`), h('strong', null, where(p)), ctx.chip(p.status, p.status === 'open' ? 'warn' : 'ok'));
    card.append(top, ctx.text.fill(h('div', 'mock-note'), p.note, '', new Set(), 'why'));
    p.replies.forEach((r) => card.append(ctx.text.fill(h('div', 'mock-reply'), r, '', new Set(), 'why')));
    const row = h('div', 'plan-dec-btns');
    row.append(btn(h, 'Edit', 'btn btn-quiet', `plan-pin-edit-${p.id}`, () => {
      if (held(st, api)) return;
      st.draft = { kind: p.kind, x: p.x, y: p.y, w: p.w, h: p.h, editId: p.id, text: p.note, anchor: p.control, why: '' };
      st.reply = null; api.paint(); quiet('plan-pin-text');
    }), btn(h, 'Delete', 'btn btn-quiet', `plan-pin-del-${p.id}`, () => {
      change(st, api, `Deleted pin #${p.num}.`, () => { st.pins = st.pins.filter((x) => x.id !== p.id); });
      if (st.draft && st.draft.editId === p.id) st.draft = null;
      api.paint(); quiet('plan-pin-undo');
    }), btn(h, 'Reply', 'btn btn-quiet', `plan-pin-reply-${p.id}`, () => { st.reply = { id: p.id, text: '' }; api.paint(); quiet('plan-reply-text'); }),
    btn(h, p.status === 'open' ? 'Mark addressed' : 'Reopen', 'btn btn-quiet', `plan-pin-stat-${p.id}`, () => {
      change(st, api, `${p.status === 'open' ? 'Marked addressed' : 'Reopened'} pin #${p.num}.`, () => { st.pins.find((x) => x.id === p.id).status = p.status === 'open' ? 'addressed' : 'open'; });
      api.paint();
    }));
    card.append(row);
    if (st.reply && st.reply.id === p.id) card.append(replyEl(h, st, api, p));
    return card;
  }
  function replyEl(h, st, api, p) {
    const box = h('div', 'mock-composer'), t = h('textarea', 'field mock-text'), r = st.reply;
    t.id = 'plan-reply-text'; t.rows = 2; t.value = r.text; t.setAttribute('aria-label', `Reply to pin #${p.num}`);
    t.maxLength = NOTE_MAX;
    t.addEventListener('input', () => { r.text = t.value; });
    const cancel = () => { st.reply = null; api.paint(); quiet(`plan-pin-reply-${p.id}`); };
    const save = () => {
      const text = r.text.trim();
      if (!text || r.text.length > NOTE_MAX) return;
      change(st, api, `Replied to pin #${p.num}.`, () => { st.pins.find((x) => x.id === p.id).replies.push(text); });
      st.reply = null; api.paint(); quiet(`plan-pin-reply-${p.id}`);
    };
    const saveButton = btn(h, 'Save', 'btn btn-primary', 'plan-reply-save', save);
    t.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); cancel(); } else if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); saveButton.click(); } });
    const row = h('div', 'plan-dec-btns');
    row.append(btn(h, 'Close', 'btn btn-quiet', 'plan-reply-close', cancel), btn(h, 'Cancel', 'btn btn-quiet', 'plan-reply-cancel', cancel), saveButton);
    box.append(t, row);
    return box;
  }
  // ---- Compare: a modal of CT_OVERLAYS, drawn anew for each pair and mode picked ----
  function compare(h, ctx, api) {
    const OV = window.CT_OVERLAYS, { list } = versionsOf(api.plan), st = stateOf(api.dr, api.plan), c = st.cmp;
    if (!OV || list.length < 2) return;
    const was = byId('plan-compare-modal');
    if (was) was.remove();
    const names = list.map((x) => x.name);
    if (!names.includes(c.b)) c.b = st.version;
    // Before: the version before After in the list, else the first other one.
    if (!names.includes(c.a) || c.a === c.b) c.a = names[names.indexOf(c.b) - 1] || names.find((x) => x !== c.b);
    const card = h('div', 'modal-card wide mock-compare');
    card.id = 'plan-compare-modal';
    card.setAttribute('role', 'dialog'); card.setAttribute('aria-modal', 'true'); card.setAttribute('aria-label', 'Compare mockup');
    const vp = vpOf(st.viewport);
    // The modal drawn again: the focus stays on the control of the same id, and the page does not scroll.
    const draw = () => {
      const had = card.contains(document.activeElement) ? document.activeElement.id : '';
      const A = list.find((x) => x.name === c.a), B = list.find((x) => x.name === c.b), head = h('header', 'sheet-head'), body = h('div', 'sheet-body'), foot = h('footer', 'sheet-foot');
      const sel = (id, label, value, set) => {
        const s = h('select', 'field board-select');
        s.id = id; s.setAttribute('aria-label', label);
        list.forEach((x) => { const o = h('option', null, x.name); o.value = x.name; o.selected = x.name === value; s.append(o); });
        s.addEventListener('change', () => { set(s.value); draw(); });
        return s;
      };
      head.append(h('h2', null, 'Compare mockup'), sel('plan-cmp-a', 'Before version', c.a, (x) => { c.a = x; }), h('span', null, '→'), sel('plan-cmp-b', 'After version', c.b, (x) => { c.b = x; }),
        seg(h, 'Compare mode', MODES, c.mode, 'plan-cmp-mode', (k) => { c.mode = k; draw(); }));
      const src = (x) => mockUrl(api.repo, api.plan.id, x);
      if (c.mode === 'side') {
        const two = h('div', 'mock-two');
        [['Before', A], ['After', B]].forEach(([w, x]) => {
          const pane = h('div', 'mock-pane'), s = h('div', 'mock-scroll'), stage = h('div', 'mock-stage');
          stage.dataset.vp = vp[0];
          stage.append(frame(h, src(x), `${w}: mockup ${x.name}, sandboxed`, st.theme));
          s.append(stage); pane.append(h('span', 'board-from', `${w} (${x.name})`), s); two.append(pane);
        });
        body.append(two);
      } else if (c.mode === 'curtain') body.append(...curtain(h, c, frame(h, src(A), `Before: mockup ${A.name}, sandboxed`, st.theme), frame(h, src(B), `After: mockup ${B.name}, sandboxed`, st.theme), vp));
      body.append(diffEl(h, ctx, api, A, B, () => { if (OV.shows(card)) draw(); }));
      foot.append(ctx.text.fill(h('span', 'board-from'), `Plan ${api.plan.id} · each pane is an \`<iframe sandbox="">\``, '', new Set(), 'why'), btn(h, 'End comparison', 'btn btn-primary', 'plan-cmp-done', () => OV.close(true)));
      card.replaceChildren(head, body, foot);
      if (had) quiet(had);
    };
    draw();
    // Esc and End comparison give the focus back to Compare (drawn again since, so found by its id), with the page left where it is.
    OV.dialog(card, 'modal', null, () => { quiet('plan-compare'); return null; }, true);
  }
  // The curtain of the pair (needs-shots.js's curtain): the After frame under the Before one, which shows left of the
  // place the Curtain slider names.
  function curtain(h, c, before, after, vp) {
    const s = h('div', 'mock-scroll'), stage = h('div', 'mock-stage mock-curtain'), clip = h('div', 'mock-clip'), line = h('span', 'shot-line'), range = h('input'), out = h('span', 'shot-pct');
    stage.dataset.vp = vp[0];
    clip.append(before); stage.append(after, clip, line); s.append(stage);
    Object.assign(range, { type: 'range', min: '0', max: '100', value: String(c.split) });
    range.id = 'plan-cmp-range'; range.setAttribute('aria-label', 'Curtain slider');
    const cut = () => {
      const p = Number(range.value);
      c.split = p;
      clip.style.clipPath = `inset(0 ${100 - p}% 0 0)`; line.style.left = `${p}%`;
      out.textContent = `Before (${p}%)`; range.setAttribute('aria-valuetext', `Before ${p}%`);
    };
    range.addEventListener('input', cut); cut();
    const bar = h('div', 'shot-range');
    bar.append(h('span', null, 'After'), range, out);
    return [s, bar];
  }
  // Control diff of versions A and B, from their controls read inert; again: the modal drawn again when a read ends.
  function diffEl(h, ctx, api, A, B, again) {
    const box = h('div', 'mock-diff');
    box.append(h('p', 'board-from', `Worked out for ${A.name} → ${B.name} from their controls, with no script run.`));
    if (A.digest === B.digest) { box.append(h('p', null, 'The two versions are the same mockup.')); return box; }
    const a = readDoc(api.repo, api.plan, A, again), b = readDoc(api.repo, api.plan, B, again);
    if (a.busy || b.busy) { box.append(h('p', 'board-from', 'Reading the two versions')); return box; }
    if (!a.controls || !b.controls) { box.append(h('p', 'board-from', `The Board could not read a version: ${a.failed || b.failed}`)); return box; }
    const diff = controlDiff(a.controls, b.controls);
    if (!diff.length) box.append(h('p', null, 'No control was added or removed.'));
    diff.forEach((d) => {
      const row = h('div', 'mock-diff-row');
      row.append(ctx.chip(d.kind, d.tone), ctx.text.fill(h('span', null), d.text, '', new Set(), 'why'));
      box.append(row);
    });
    return box;
  }
  window.PLAN_MOCKUP = { VIEWPORTS, versionsOf, savedOf, mark, listRead, stateOf, keepPins, change, undo, pinsOn, inView,controlsOf, controlDiff, anchorOf, unsaved, fitStyle, saveNew, readDoc, sendText, choices, el, swap };
})();
