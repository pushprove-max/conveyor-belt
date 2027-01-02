// SPDX-License-Identifier: Apache-2.0
// The Board cards part's "Waiting on" chip (parts/board-cards.js waitingChip), run with plain-data stand-ins for the
// page's parts: each part it draws is an object that says which part made it, so no page is needed. Its pick state
// (pickState) and Start now line (nowSaid) on plain data. Its reason chips (chipsOf) and the Held groups of parts/board-filters.js (groupOf). And the Undo of a
// queue move (parts/board-rows.js pinsBack), with the send it makes caught.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (f) => readFileSync(new URL(`../../dashboard/${f}`, import.meta.url), 'utf8');
const parts = {};
const sandbox = vm.createContext({ DASH_APP: { part: (name, fn) => { parts[name] = fn; } } });
sandbox.window = sandbox;
vm.runInContext(read('parts/app-reasons.js'), sandbox);
vm.runInContext(read('parts/board-cards.js'), sandbox);
const el = () => ({ kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
// issueRef reads "#N" and "tools #7"; it cannot read "tools #0" (GitHub has no issue 0), as parts/app-facts.js.
const ctx = {
  h: el,
  chip: (text, tone) => ({ chip: text, tone }),
  issueLink: (x) => ({ link: x.name || `#${x.issue}` }),
  depRef: (n) => `#${n}`,
  text: {
    issueRef: (_url, r) => (typeof r === 'number' ? { issue: r } : r === 'tools #7' ? { issue: 7, name: r } : null),
    named: (kind, text) => ({ named: kind, text }),
    names: (list, _kind, part) => ({ list: list.map(part) }),
    ruleName: (r) => r,
  },
};
const issues = (xs) => (Array.isArray(xs) ? xs : []);
vm.runInContext(read('parts/board-filters.js'), sandbox);
vm.runInContext(read('parts/board-push.js'), sandbox);
const S = { ctx, d: { control: { handHeld: [8], planHeld: [9] } } };
const shared = { S, issues, ctl: () => S.d.control, num: (x) => Number.isFinite(x) ? x : null };
for (const name of ['board-filters', 'board-push', 'board-cards']) Object.assign(shared, parts[name](shared));
const { waitingChip, chipsOf, groupOf, groupTitle, tilesOf, counted } = shared;

test('a finished split reports the outcome without promising a loop turn', () => {
  const sliceCards = [{ card: 'ca', state: 'landed' }];
  assert.equal(shared.splitHold({ sliceCards }), 'Split into parts: each slice landed');
  sliceCards.push({ card: 'cb', state: 'ended' });
  assert.equal(shared.splitHold({ sliceCards }), 'Split into parts: each slice landed or was shut');
});

// Bug it catches: a same-owner reference that issueRef cannot read ("tools #0": GitHub rejects issue 0, and the wait
// stays) was drawn as a card chip, as if it named a card. A card id stays a card chip and a read issue a link.
test('waitingChip: an issue reference it cannot read is its text, a card id a card chip, a read issue a link', () => {
  const card = 'c20261101T000000-tools-1';
  const c = waitingChip([12], 'https://github.com/o/r/issues/1', [{ issue: 12, state: `waiting for tools #0, ${card}, tools #7` }]);
  const twelve = c.kids.find((x) => x && x.list).list[0];
  const names = twelve.kids.find((x) => x && x.list).list;
  // Made plain first: the part's arrays and objects are of the vm's realm, which deepEqual tells apart.
  assert.deepEqual(JSON.parse(JSON.stringify(names)), ['tools #0', { named: 'card', text: card }, { link: 'tools #7' }]);
});

// Bug it catches (review, hbe95290f4b8c): the snapshot's filing states "waiting for a fresh issue list" and "waiting
// for its follow-ups to land" (snapshot/cards.py FILEDREAD, FILEDWAIT) were drawn as a "waiting for" chip and a card,
// and then fell through to partChip() with no warning tone. They must draw as one yellow ('warn') chip, never a card.
test('waitingChip: a waiting state of words, not names, is its own yellow warning chip and no card', () => {
  for (const state of ['waiting for a fresh issue list', 'waiting for its follow-ups to land']) {
    const c = waitingChip([7], 'https://github.com/o/r/issues/1', [{ issue: 7, state }]);
    const seven = c.kids.find((x) => x && x.list).list[0];
    assert.deepEqual(JSON.parse(JSON.stringify(seven.kids.slice(1))), [' ', { chip: state, tone: 'warn' }], state);
  }
});

// Bug it catches: an issue whose landed card is all that holds it, open for unmet Done-when items (the snapshot's
// landedOpen), sat among the issues that wait for the owner, and its chip said only "Card landed". Run before the
// cases below, which give the part another S.
test('groupOf and chipsOf: a landed card open for unmet items is a Held group of its own, its chip says how many', () => {
  const landed = { issue: 5, landedOpen: 2, reasons: [{ kind: 'card', step: 'landed', open: 2 }] };
  assert.equal(groupOf(landed), 'landedOpen');
  assert.equal(groupTitle('landedOpen'), 'Landed, open for unmet items');
  assert.deepEqual(Array.from(chipsOf(landed)), ['Landed, open for 2 item(s)']);
  const noOpen = { issue: 4461, landedOpen: 1, reasons: [{ kind: 'card', step: 'landed' }] };
  assert.equal(groupOf(noOpen), 'landedOpen');
  assert.deepEqual(Array.from(chipsOf(noOpen)), ['Landed, open for 1 item(s)']);
  const done = { issue: 6, landedOpen: 0, reasons: [{ kind: 'card', step: 'landed', open: 0 }] };
  assert.equal(groupOf(done), 'card', 'a landed card with nothing open stays in Already has a card');
  assert.deepEqual(Array.from(chipsOf(done)), ['Card landed']);
});

// Bug it catches (#4000): other, unknown reason kinds, and unnamed rule/standing reasons showed "Skipped by a rule"
// (or undefined / raw key) instead of "Held: reason not known", while named rule/standing skips keep their rule name.
test('groupOf and chipsOf: unknown, other, and unnamed rule reasons show Held: reason not known; named rules keep their name', () => {
  for (const r of [{ kind: 'other' }, { kind: 'mystery' }, { kind: 'toString' }, { kind: 'rule' }, { kind: 'rule', rule: '  ' }, { kind: 'standing' }, null]) {
    const x = { issue: 99, reasons: [r] };
    assert.equal(groupOf(x), 'other', JSON.stringify(r));
    assert.equal(groupTitle(groupOf(x)), 'Held: reason not known', JSON.stringify(r));
    assert.deepEqual(Array.from(chipsOf(x)), ['Held: reason not known'], JSON.stringify(r));
  }
  const named = { issue: 100, reasons: [{ kind: 'rule', rule: 'area:infra' }] };
  assert.equal(groupOf(named), 'rule');
  assert.equal(groupTitle('rule'), 'Skipped by a rule');
  assert.deepEqual(Array.from(chipsOf(named)), ['Skipped by a rule: area:infra']);
  const standing = { issue: 101, reasons: [{ kind: 'standing', rule: 'no live benefit' }] };
  assert.equal(groupOf(standing), 'rule');
  assert.deepEqual(Array.from(chipsOf(standing)), ['Skipped by a rule: no live benefit']);
});

test('Queue groups, tags and Status filters must not count plan, parts --new, new or unknown holds as yours', () => {
  const held = [
    { issue: 7, reasons: [{ kind: 'you', new: true }] },
    { issue: 8, reasons: [{ kind: 'you' }] },
    { issue: 9, reasons: [{ kind: 'you' }], umbrella: [12] },
    { issue: 10, reasons: [{ kind: 'you', new: true }], umbrella: [13, 14] },
    { issue: 11, reasons: [{ kind: 'you' }] },
    // Outside issues and edits after release have known origins even without new or handHeld.
    { issue: 15, reasons: [{ kind: 'you', outside: true }] },
    { issue: 16, reasons: [{ kind: 'you', outside: true, changed: 'login' }] },
  ];
  S.d.open = { count: held.length, split: { you: held.length, queued: 0, labelOrRule: 0, belt: 0 },
    issues: held.map(({ issue }) => ({ issue, countIn: 'you' })) };
  const tiles = tilesOf({ held, queue: [] });
  const tags = { 15: 'Opened by someone outside the project: release it to build it', 16: 'Changed by @login after your yes: read it again to build it' };
  for (const [title, ids] of [['Parents of parts', [9, 10]], ['New, not released', [7, 15]], ['Held by you', [8]], ['Held again after an edit', [16]], ['Held', [11]]]) {
    const group = held.filter((x) => groupTitle(groupOf(x)) === title);
    assert.deepEqual(group.map((x) => x.issue), ids, title);
    for (const row of group) assert.deepEqual(Array.from(chipsOf(row)), [title === 'Parents of parts' ? 'Parent: closes when its parts land' : tags[row.issue] || title]);
    const tile = tiles.find((t) => t.label === title);
    assert.equal(tile.n, ids.length, title);
    S.count = tile.k;
    assert.deepEqual(held.filter((x) => counted('held', x)), group, title);
  }
});

// The part's Start now line and pick state on a project's data (d) and the control record the host just answered (ctl).
function picking(d, ctl) {
  const S = { d, ctl, ctx: { machineState: () => 'running', pausedSaid: (st) => (st === 'running' ? null : `${st}.`) } };
  const own = (x) => ({ building: issues(x.building), review: issues(x.review) });
  const num = (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null);
  return parts['board-cards']({ S, issues, num, ownCols: own, ctl: () => S.ctl || d.control });
}

// Bug it catches: a Run the host took before the snapshot showed it was judged by the Board's own copy of the
// picker's checks, with today's spend that counts steps priced as an estimate ($9.0932 of a $10 limit), so the Board
// said "paused by daily limit" while the picker, which leaves those steps out ($8.99), ran. The state is the engine's
// for a record of mode run (the snapshot's runState).
test("pickState: a Run the host took shows the engine's state for mode run, not the Board's own count", () => {
  const d = { repo: 'r', control: { mode: 'pause' }, state: 'paused', runState: 'running', todayUsd: 9.0932, guard: null };
  const ctl = { mode: 'run', guard: null, rules: { dayusd: 10 } };
  assert.equal(picking(d, ctl).pickState().st, 'running');
  assert.equal(picking({ ...d, runState: 'paused by guard' }, ctl).pickState().st, 'paused by guard', 'a hold the engine gives shows');
});

// Bug it catches: a Run with a daily limit or guard that Rules saved after the snapshot showed Running ($95 spent, the
// limit raised from $50 to $100: the picker still holds at $90), or the snapshot's old pause. The snapshot's runState
// is of its own record's limits, so with others the state is resuming until the next snapshot.
test('pickState: a Run with limits the snapshot did not judge is resuming, not running or paused', () => {
  const d = { repo: 'r', control: { mode: 'pause', guard: 50, rules: { dayusd: 50 } }, state: 'paused', runState: 'paused by daily limit', todayUsd: 95 };
  const day = picking(d, { mode: 'run', guard: 50, rules: { dayusd: 100 } }).pickState();
  assert.equal(day.st, 'resuming', 'a raised daily limit');
  assert.match(day.why, /checks the weekly-limit guard and the daily limit at the next pick/);
  assert.equal(picking({ ...d, runState: 'paused by guard' }, { mode: 'run', guard: 60, rules: { dayusd: 50 } }).pickState().st, 'resuming', 'a moved guard');
  assert.equal(picking({ ...d, runState: 'running' }, { mode: 'run', guard: 50, rules: { dayusd: 10 } }).pickState().st, 'resuming', 'a lowered limit');
  assert.equal(picking(d, { mode: 'run', guard: 50, rules: { dayusd: 50 } }).pickState().st, 'paused by daily limit', 'the same limits keep the engine state');
});

// Bug it catches (h8e5427ff03e0, h9e679f854002, hd569be2c2e12): with nowMax Start now cards beyond the cap, Start now
// promised that the next pick or the first regular card ending would start the issue, or said the issue "starts in queue
// order" (contradicting docs/board.md "before the queue order"), while nowroom() (lib/control.sh) counts every running
// card against Cards at once and pick.sh takes Start now issues ahead of the queue, in request order.
test('nowSaid: with nowMax Start now cards beyond the cap, the line states ahead-of-queue Start now order and the slot rule without promising a pick', () => {
  const now = { beyond: 'control now' }, d = { repo: 'r', loop: true, state: 'running', control: { mode: 'run' }, nowMax: 3, guard: null };
  const full = picking({ ...d, building: [{}, {}, now, now], review: [now] }, null).nowSaid('7');
  assert.match(full, /^#7 starts ahead of the queue, in the order you asked for Start now, when a pick has room for it\. 3 Start now cards already run beyond the cap, the most Conveyor runs there\./);
  assert.match(full, /Room is a free slot under Cards at once \(fewer running cards than Cards at once, as after you raise Cards at once or enough cards end\), or a slot beyond the cap after one of those Start now cards ends\./);
  assert.doesNotMatch(full, /starts in queue order|next pick|pick after it|card under the cap ends first|waits for/, `full: ${full}`);
});

// Bug it catches: Start now promised "the next pick" when nowroom() (lib/control.sh) could still hold the issue: a
// project only resuming (a Run whose raised daily limit no snapshot judged yet), or fewer than nowMax rows marked
// beyond the cap while a card that took such a slot still pushes (its row has no beyond). The line names the rule.
test('nowSaid: a resuming project or a belt below nowMax never promises the next pick', () => {
  const now = { beyond: 'control now' }, d = { repo: 'r', loop: true, state: 'running', control: { mode: 'run' }, nowMax: 3, guard: null };
  const rule = /#7 starts at the first pick with room for it: a free slot under the cap, else a slot beyond the cap while fewer than 3 Start now cards run there\./;
  const pushing = picking({ ...d, building: [now, now, {}] }, null).nowSaid('7');
  assert.match(pushing, rule);
  assert.doesNotMatch(pushing, /next pick/, `below nowMax: ${pushing}`);
  const back = { ...d, control: { mode: 'pause', guard: 50, rules: { dayusd: 50 } }, state: 'paused', runState: 'paused by daily limit', todayUsd: 95 };
  const resuming = picking({ ...back, building: [now, now], review: [now] }, { mode: 'run', guard: 50, rules: { dayusd: 100 } }).nowSaid('7');
  assert.match(resuming, /^Conveyor checks the weekly-limit guard and the daily limit at the next pick\./, `resuming: ${resuming}`);
  assert.match(resuming, rule);
  assert.doesNotMatch(resuming, /starts at the next pick|that is the next pick/, `resuming: ${resuming}`);
});

// Bug it would catch: the Undo of a queue move that pinned 51 issues, with no pins before, sends only the first unpin
// of 50 (the host takes at most 50 a request), so #51 stays pinned. Each unpin waits for the one before.
test('pinsBack: the Undo of a move that pinned 51 issues unpins all 51, 50 a request', async () => {
  const rows = {};
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/board-rows.js', import.meta.url), 'utf8'),
    { window: { DASH_APP: { part: (name, fn) => { rows[name] = fn; } } } });
  const sent = [], moved = Array.from({ length: 51 }, (_, i) => String(i + 1));
  const { pinsBack } = rows['board-rows']({ S: { d: { repo: 'r' } }, issues, ctl: () => ({ order: [] }), say: () => {},
    send: (action, ns) => { sent.push([action, [...ns]]); return Promise.resolve(true); } });
  await pinsBack([], moved, 'r');
  assert.deepEqual(sent, [['unpin', moved.slice(0, 50)], ['unpin', ['51']]]);
  sent.length = 0;
  await pinsBack([], moved, 'r', moved);
  assert.deepEqual(sent, [['unpin', ['--was', JSON.stringify(moved), ...moved.slice(0, 50)]], ['unpin', ['--was', '["51"]', '51']]]);
});

// Bug it catches: when a dragged or moved pin was already pinned, pinsBack used a newer ctl().order as --was (either
// ignoring expected or when expected was omitted), letting the host overwrite another tab's save.
test('pinsBack: order Undo sends expected as --was and refuses when expected is missing', async () => {
  const ctx = { window: { DASH_APP: { part: (name, fn) => { ctx[name] = fn; }, control: { answered: () => {} } }, DASH_FOLLOWUPS: { place: () => 0 } } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-pins.js', import.meta.url), 'utf8'), ctx);
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/board-rows.js', import.meta.url), 'utf8'), ctx);
  const sent = [], said = [];
  const { pinsBack } = ctx['board-rows']({ S: { d: { repo: 'r' } }, issues, ctl: () => ({ order: [4879, 19] }), say: (m) => said.push(m),
    send: (action, ns) => { sent.push([action, [...ns]]); return Promise.resolve(true); } });
  await pinsBack(['4879'], ['19', '4879'], 'r', ['19', '4879']);
  assert.deepEqual(sent, [['order', ['--was', '["19","4879"]', '4879']]]);
  sent.length = 0;
  const ok = await pinsBack(['4879'], ['19', '4879'], 'r');
  assert.equal(ok, false);
  assert.deepEqual(sent, []);
  assert.match(said[0], /no expected pin order/);
});

// Bug it catches: releaseLineAt picked the last non-JSON line, so `Waits for the release tests of <version>` printed
// after `control now` hid the saved line's --at timestamp and broke Start now Undo while release tests ran.
test('releaseLineAt: reads --at from the action saved line past trailing notices and leading warnings', () => {
  const ctx = { window: { DASH_APP: { control: { answered: () => {} } }, DASH_FOLLOWUPS: { place: () => 0 } } };
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/app-pins.js', import.meta.url), 'utf8'), ctx);
  const { releaseLineAt } = ctx.window.DASH_APP.control;
  const at = '2027-01-02T10:00:00Z';
  assert.equal(releaseLineAt('now', `conveyor: control now --at ${at} 4879: saved\nWaits for the release tests of 1.2.3\n{"mode":"run"}`, '4879'), at);
  assert.equal(releaseLineAt('now', `conveyor: #4879: warning\nconveyor: control now --at ${at} 4879: saved\nWaits for the release tests of 1.2.3`, '4879'), at);
  assert.equal(releaseLineAt('now', 'conveyor: control now 4879: saved\nWaits for the release tests of 1.2.3\n{"mode":"run","released":{"4879":"2027-01-02T10:00:00Z"}}', '4879'), null);
  assert.equal(releaseLineAt('now', `conveyor: control now --at ${at} 4879: saved\nconveyor: control now 4879: saved`, '4879'), null);
  assert.equal(releaseLineAt('release', `conveyor: control release --at ${at} 4879: saved\n{"mode":"run"}`, '4880'), null);
});

// Bug it catches: pickState took the guard and the daily limit from a control answer (a Rules save of the guard, or a
// Hold after `control rules dayusd=20`) while the state, today's spend and the guard's reading were still the older
// snapshot's, so the bar said "$9.20 reached 90% of $20.00", or "paused at 90%" at a reading of 62%. The state the
// snapshot gave is said with that snapshot's own guard and limit: a daily-limit pause through pausedSaid, a weekly
// guard pause through the snapshot's own guard line (guardSaid, which a guard of 90% against the snapshot's 50% skips).
test('pickState: a snapshot state is said with that snapshot\'s guard and limit, not a newer answer\'s', () => {
  let said = null;
  const pausedSaid = (st, repo, guard, reason, o) => { said = { st, guard, limit: o.limit, reading: o.reading }; return 'line'; };
  const num = (v) => (typeof v === 'number' && Number.isFinite(v) ? v : null);
  // The newer answer (a guard of 90%, a limit of $20) came after a snapshot read with a guard of 50% and a limit of $10.
  const stateOf = (state) => {
    said = null;
    const S = { ctx: { pausedSaid }, ctl: { mode: 'run', guard: 90, rules: { dayusd: 20 } },
      d: { repo: 'sample', state, reason: null, todayUsd: 9.2, guard: { at: 50, reading: 62, said: 'paused at the weekly guard of 50%: the reading is 62%' },
        control: { mode: 'run', guard: 50, rules: { dayusd: 10 } } } };
    return parts['board-cards']({ S, num, ctl: () => S.ctl || S.d.control }).pickState();
  };
  assert.equal(stateOf('paused by daily limit').st, 'paused by daily limit');
  assert.deepEqual(said, { st: 'paused by daily limit', guard: 50, limit: 10, reading: 62 });
  assert.deepEqual(JSON.parse(JSON.stringify(stateOf('paused by guard'))),
    { st: 'paused by guard', why: 'Paused at the weekly guard of 50%: the reading is 62%.' });
  assert.equal(said, null, 'the guard pause is not said again with the newer guard of 90%');
});

// Plain-DOM helper for testing issueCards() / moves() row buttons without a page.
function rowFixture(d, depSaid = new Map()) {
  const mkEl = (tag, cls, text) => {
    const node = {
      tag,
      cls: cls || '',
      text: text ?? '',
      kids: [],
      dataset: {},
      attrs: {},
      listeners: {},
      classList: {
        has(c) { return node.cls.split(/\s+/).filter(Boolean).includes(c); },
        add(...cs) { const s = new Set(node.cls.split(/\s+/).filter(Boolean)); cs.forEach((c) => s.add(c)); node.cls = [...s].join(' '); },
        remove(...cs) { const s = new Set(node.cls.split(/\s+/).filter(Boolean)); cs.forEach((c) => s.delete(c)); node.cls = [...s].join(' '); },
      },
      append(...xs) { this.kids.push(...xs); },
      get lastChild() { return this.kids[this.kids.length - 1] || this; },
      setAttribute(k, v) { this.attrs[k] = String(v); },
      addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); },
      closest() { return null; },
    };
    return node;
  };
  const sent = [];
  const S = {
    d,
    armed: false,
    dragging: null,
    selected: null,
    expanded: null,
    unlabeled: new Set(),
    released: new Set(),
    depSaid,
    ctx: {
      ...ctx,
      h: mkEl,
      chip: (word, tone) => Object.assign(mkEl('span', `chip chip-${tone}`, word), { chip: word, tone }),
      issueLink: (x) => mkEl('a', 'issue', `#${x.issue}`),
    },
  };
  const waitList = (x) => issues(x && x.waitsFor);
  const slices = (x) => issues(x && x.umbrella);
  const numFn = (x) => (typeof x === 'number' && Number.isFinite(x) ? x : null);
  const button = (text, cls, act, label, fn) => {
    const b = mkEl('button', `btn ${cls || ''}`.trim(), text);
    b.type = 'button';
    b.dataset.act = act;
    b.attrs['aria-label'] = label || text;
    b.click = () => fn();
    return b;
  };
  const sharedRow = {
    S,
    issues,
    num: numFn,
    ctl: () => d.control || {},
    waiting: (x) => waitList(x).length > 0 && x.forced !== true,
    forced: (x) => waitList(x).length > 0 && x.forced === true,
    waitsOf: waitList,
    kinds: (x) => issues(x && x.reasons).map((r) => r && r.kind).filter(Boolean),
    waitsOnly: (x) => { const ks = issues(x && x.reasons).map((r) => r && r.kind); return ks.length > 0 && ks.every((k) => k === 'waits'); },
    holdGroup: (x) => (issues(x && x.reasons).some((r) => r && r.kind === 'you') ? 'you' : 'other'),
    groupTitle: (g) => (g === 'you' ? 'Held by you' : 'Held'),
    slicesOf: slices,
    sorted: () => false,
    selKey: (x) => `i:${x.issue}`,
    selBox: () => [],
    facts: () => ({ pri: null, areas: [] }),
    areaName: (a) => a,
    openBy: () => new Map(),
    projectOf: () => ({ repo: d.repo }),
    seatSummary: () => 'Project models',
    button,
    hold: () => {},
    release: () => {},
    releaseLineAt: () => null,
    recordLine: (t) => t,
    shift: () => {},
    send: (action, args) => sent.push([action, [...args]]),
    arm: (k) => { S.armed = k; },
  };
  sharedRow.guarded = parts['board-push'](sharedRow).guarded;
  const cards = parts['board-cards'](sharedRow);
  const movesOfCard = (col, item) => {
    const [li] = cards.issueCards(col, [item]);
    const acts = li.kids.find((k) => k && k.cls === 'board-moves');
    return { li, acts, btns: acts ? acts.kids : [] };
  };
  return { S, sent, movesOfCard };
}

// Bug it catches (#4700): phone rows in Up Next and Held Back omitted Start now from .board-moves, leaving only
// Hold/Queue and Move up/Move down, and did not guard dragstart on card controls.
test('moves: startable queued and held cards end with Start now (btn-primary, two clicks); blocked cards omit it', () => {
  const depSaid = new Map([[24, { text: 'Now waits on #9.', adds: true, ops: [{ how: 'add', ns: [9] }] }]]);
  const { S, sent, movesOfCard } = rowFixture({ repo: 'sample', control: { handHeld: [77] } }, depSaid);

  const q = movesOfCard('queue', { issue: 20, title: 'Ready' });
  assert.deepEqual(q.btns.map((b) => b.text), ['Hold', 'Move up', 'Move down', 'Start now']);
  const qNow = q.btns[3];
  assert.equal(qNow.dataset.act, 'now');
  assert.equal(qNow.dataset.focus, 'bcard:sample:queue:20:now', 'row Start now has its own data-focus distinct from Inspector');
  assert.equal(qNow.classList.has('btn-primary'), true, 'row Start now keeps btn-primary');
  qNow.click();
  assert.deepEqual(sent, [], 'first click arms Start now without sending');
  assert.equal(S.armed, 'now:sample:20');
  const qArmed = movesOfCard('queue', { issue: 20, title: 'Ready' }).btns[3];
  assert.equal(qArmed.text, 'Click again to start #20 now');
  assert.equal(qArmed.attrs['aria-pressed'], 'true');
  assert.equal(qArmed.dataset.armed, '');
  qArmed.click();
  assert.deepEqual(sent, [['now', ['20']]], 'second click sends now with card number');

  const emit = (type, ev) => (q.li.listeners[type] || []).forEach((fn) => fn(ev));
  const btnTarget = { closest: (sel) => (sel.includes('button') ? qNow : null) };
  const cardTarget = { closest: () => null };
  // Browsers dispatch dragstart with e.target set to the draggable <li> even when the press started on a <button>.
  let prevented = false;
  emit('pointerdown', { target: btnTarget });
  emit('dragstart', { target: cardTarget, preventDefault: () => { prevented = true; } });
  assert.equal(prevented, true, 'dragstart after pointerdown on row button is prevented when dragstart target is the card');
  assert.equal(S.dragging, null, 'dragstart after pointerdown on row button does not start a drag');
  assert.equal(q.li.classList.has('dragging'), false, 'prevented dragstart does not add dragging class');
  // Releasing clears the press guard so a later drag from the card body starts.
  emit('pointerup', { target: btnTarget });
  prevented = false;
  emit('dragstart', { target: cardTarget, preventDefault: () => { prevented = true; } });
  assert.equal(prevented, false, 'dragstart after pointerup on card body is allowed');
  assert.equal(S.dragging.item.issue, 20, 'dragstart after pointerup sets S.dragging');
  S.dragging = null;
  q.li.classList.remove('dragging');
  // mousedown-only sequence (without pointerdown) also blocks dragstart on the card <li>.
  prevented = false;
  emit('mousedown', { target: btnTarget });
  emit('dragstart', { target: cardTarget, preventDefault: () => { prevented = true; } });
  assert.equal(prevented, true, 'dragstart after mousedown on row button is prevented when dragstart target is the card');
  assert.equal(S.dragging, null, 'dragstart after mousedown on row button does not start a drag');
  // A fresh press on the card body resets the guard even if the prior release fired outside the card.
  prevented = false;
  emit('mousedown', { target: cardTarget });
  emit('dragstart', { target: cardTarget, preventDefault: () => { prevented = true; } });
  assert.equal(prevented, false, 'dragstart after mousedown on card body is allowed');
  assert.equal(S.dragging.item.issue, 20, 'dragstart after mousedown on card body sets S.dragging');
  S.dragging = null;
  q.li.classList.remove('dragging');
  // Draggable controls (such as <a>) that dispatch dragstart directly with the control as target stay blocked.
  prevented = false;
  emit('dragstart', { target: btnTarget, preventDefault: () => { prevented = true; } });
  assert.equal(prevented, true, 'dragstart with control target is prevented');
  assert.equal(S.dragging, null, 'dragstart with control target does not start a drag');

  const h = movesOfCard('held', { issue: 77, title: 'Mine', reasons: [{ kind: 'you' }] });
  assert.deepEqual(h.btns.map((b) => b.text), ['Queue', 'Start now']);
  assert.equal(h.btns[1].classList.has('btn-primary'), true, 'held row Start now keeps btn-primary');

  const waits = movesOfCard('queue', { issue: 21, title: 'Blocked', waitsFor: [9] });
  assert.deepEqual(waits.btns.map((b) => b.text), ['Hold']);
  const umbrella = movesOfCard('held', { issue: 22, title: 'Split', umbrella: [23], reasons: [{ kind: 'you' }] });
  assert.deepEqual(umbrella.btns.map((b) => b.text), []);
  const sliceUmbrella = movesOfCard('held', { issue: 25, title: 'Split cards', sliceCards: [{ card: 'c1', state: 'open' }], reasons: [{ kind: 'you' }] });
  assert.deepEqual(sliceUmbrella.btns.map((b) => b.text), []);
  const pendingDep = movesOfCard('queue', { issue: 24, title: 'Pending dep' });
  assert.deepEqual(pendingDep.btns.map((b) => b.text), ['Hold', 'Move up', 'Move down']);

  // Bug it catches (#4976): a held card skipped only by no live benefit (or with your hold) must offer Queue;
  // benefit-only Start now must act on one click (no data-arm), while benefit+you keeps the two-click spend guard;
  // combining it with a label, a Rules-page rule, or an unnamed standing reason must not offer Queue.
  const bOnly = movesOfCard('held', { issue: 30, title: 'Benefit', reasons: [{ kind: 'standing', rule: 'no live benefit' }] });
  assert.deepEqual(bOnly.btns.map((b) => b.text), ['Queue', 'Start now']);
  assert.equal(bOnly.btns[1].dataset.arm, undefined, 'benefit-only Start now acts on one click');
  const bYou = movesOfCard('held', { issue: 31, title: 'Benefit+You', reasons: [{ kind: 'you' }, { kind: 'standing', rule: 'no live benefit' }] });
  assert.deepEqual(bYou.btns.map((b) => b.text), ['Queue', 'Start now']);
  assert.ok(bYou.btns[1].dataset.arm, 'benefit+you Start now keeps the two-click guard');
  const bLabel = movesOfCard('held', { issue: 32, title: 'Benefit+Label', reasons: [{ kind: 'label', label: 'awaiting-deploy' }, { kind: 'standing', rule: 'no live benefit' }] });
  assert.deepEqual(bLabel.btns.map((b) => b.text), ['Start now']);
  const bRule = movesOfCard('held', { issue: 33, title: 'Benefit+Rule', reasons: [{ kind: 'rule', rule: 'area:infra' }, { kind: 'standing', rule: 'no live benefit' }] });
  assert.deepEqual(bRule.btns.map((b) => b.text), ['Start now']);
  const bUnnamed = movesOfCard('held', { issue: 34, title: 'Unnamed', reasons: [{ kind: 'standing' }] });
  assert.deepEqual(bUnnamed.btns.map((b) => b.text), ['Start now']);
});
