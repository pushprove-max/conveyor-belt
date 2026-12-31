// SPDX-License-Identifier: Apache-2.0
// /pulse and the pane as hooks/sources.ts draws them from a snapshot: each case names the bug it catches.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import './units-load.helpers.mjs'
import { fetchedOf } from './units-fetch-lines.mjs'

const { activityModel, ageNotes, boardOf, boardOfFeed, headerModel, landedModel, matrixModel, OLD_MAP_FETCH, paneParts, parseFetch, parseLimit, parseStream, pickModel, queueModel, tableText } = await import('./sources.ts')
const { C, cols, plain, spread } = await import('./elements.ts')

const NOW = Date.UTC(2026, 11, 8, 18, 0, 0)
const ago = min => new Date(NOW - min * 60_000).toISOString()
const SNAP = {
  time: ago(0), day: '2026-12-08', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [], health: {},
  cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
const state = snap => ({ now: NOW, ...boardOf(parseFetch(fetchedOf({ ...SNAP, ...snap }))), limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
const text = lines => lines.map(plain).join('\n')
test('Worker activity replaces the raw search and step clock with the action and silence ages', () => {
  const live = { step: 'fix', action: 'Grep: [Dd]epends on', actionAt: ago(2), lastOutputAt: ago(1) }
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) =>
    ({ name, state: i < 2 ? 'done' : i === 2 ? 'now' : 'todo' }))
  const s = state({ belt: [{ card: 'c1', issue: 9, step: 'fix', stepAt: ago(9), live, track: { steps, at: 2, label: 'fix after review 1' } }] })
  const activity = () => activityModel(s, s.snap, 120, 0)
  assert.match(text(activity()), /Fix 1 · Searching the code for "Depends on" +2 min/)
  s.now += 300000
  assert.ok(activity().flat().some(seg => seg.c === C.you && seg.t.includes('no output for 6 min')))
})

test('Worker activity keeps the first command when a live action spans lines', () => {
  const live = { step: 'build', action: 'Bash: cat lib/push.sh\ncat b.txt' }
  const s = state({ belt: [{ card: 'c1', issue: 9, step: 'build', live }] })
  assert.match(text(activityModel(s, s.snap, 120, 0)), /Build · Reading push\.sh/)
})

test('the belt must not say testing while Test is getting ready', () => {
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) =>
    ({ name, state: i < 3 ? 'done' : i === 3 ? 'now' : 'todo', ready: i === 3 }))
  const track = { steps, at: 3, label: 'lint', since: ago(2) }
  const s = state({ belt: [{ card: 'c1', issue: 9, title: 'Change', step: 'tests', track }] })
  const out = tableText(s, 160)
  assert.match(out, /Test: getting ready/)
  assert.doesNotMatch(out, /\btesting\b/i)
})
test('landing lint shows its wait without saying the card is landing', () => {
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) =>
    ({ name, state: i < 4 ? 'done' : i === 4 ? 'now' : 'todo', ready: i === 4 }))
  const track = { steps, at: 4, label: 'lint', since: ago(2) }
  const live = { action: 'waiting for a test slot (1 of 1 in use)' }
  const s = state({ belt: [{ card: 'c1', issue: 9, title: 'Change', step: 'lint', track, live }] })
  const out = tableText(s, 160)
  assert.match(out, /Lint · step/)
  assert.match(out, /waiting for a test slot/)
  assert.doesNotMatch(out, /landing 2m/)
})
test('new cards without tracks must not lose their lint and fit step bars', () => {
  const belt = ['lint', 'fit'].map((step, i) => ({ card: 'c' + i, issue: i + 1, title: 'Change', step }))
  const out = tableText(state({ belt }), 160)
  assert.match(out, /Lint · step 1 of 6/)
  // Fit before a review proves only Build ran, so stepBars reports step 2 of 6 (not step 4 of 6).
  assert.match(out, /Fit · step 2 of 6/)
})
test('a fit check must not appear as landing when Test is skipped', () => {
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) =>
    ({ name, state: i < 4 ? 'done' : i === 4 ? 'now' : 'todo', ready: i === 4 }))
  const track = { steps, at: 4, label: 'checking that the change still fits main', since: ago(2) }
  const s = state({ belt: [{ card: 'c1', issue: 9, title: 'Change', step: 'fit', track }] })
  assert.match(tableText(s, 160), /Fit · step/)
})
test('the command, pane and narrow file hint never send readers to the removed /units command', () => {
  const s = { ...state({}), pluginBugs: { n: 1, path: '/r/bookstore/plugin-problems.md' } }
  const command = tableText(s, 40)
  const { top, rest } = paneParts(s, 24, 0, true)
  assert.match(command, /^\/pulse\b/)
  assert.match(text(top), /^ \/pulse  buildbox/)
  assert.match(text(rest), /its file: see \/pulse/)
  assert.doesNotMatch(command + text([...top, ...rest]), /\/units\b/)
})

test('a split hold shows the parts it waits for without blaming the owner', () => {
  const held = [{ issue: 7, reasons: [{ kind: 'split', cards: ['ca', 'cb'], waiting: 2 }] }]
  const { snap } = state({ open: { held }, queue: { next: [], holding: [{ issue: 7 }] } })
  const line = text(queueModel(snap, 100)).split('\n').find(x => x.includes('held back:'))
  assert.match(line, /split: waits for 2 parts/)
  assert.doesNotMatch(line, /you|1 held/)
})


test('a split waits for a shut part and never reports waiting for zero', () => {
  const held = ['landed', 'shut'].map((state, issue) => ({
    issue: issue + 1, reasons: [{ kind: 'split', cards: ['ca', 'cb'], waiting: state === 'shut' ? 1 : 0 }],
    sliceCards: [{ card: 'ca', state: 'landed' }, { card: 'cb', state }],
  }))
  const { snap } = state({ open: { held } })
  const line = text(queueModel(snap, 100)).split('\n').find(x => x.includes('held back:'))
  assert.match(line, /split: ready to close/)
  assert.match(line, /split: waits for 1 part\b/)
  assert.doesNotMatch(line, /waits for 0/)
})

test('a BUILD MATRIX row of a four-digit part of a four-digit parent keeps its ID within 12 columns', () => {
  // Bug: the row's ID was `#1373 of #1372` (14 columns) and widened the ID column of every row past its limit.
  const belt = [{ card: 'c20261122T164516-bookstore-1373', issue: 1373, umbrella: 1372, title: 'Part', step: 'build', stepAt: ago(3) },
    { card: 'c20261122T164517-bookstore-636', issue: 636, umbrella: 647, title: 'Small part', step: 'build', stepAt: ago(2) }]
  const s = state({ belt })
  const rows = matrixModel(s, s.snap, 100, 0).map(plain)
  const big = rows.find(l => l.startsWith('#1373')), small = rows.find(l => l.startsWith('#636'))
  assert.ok(big && small, `no row of both parts in:\n${rows.join('\n')}`)
  assert.ok(!big.includes('of #1372'), `the 14-column ID is drawn: ${big}`)
  // The ID column's width: the head's `ID` padded to the widest ID, then two spaces.
  const head = rows.find(l => l.startsWith('ID ')) ?? ''
  assert.ok(cols(head.slice(0, head.indexOf('  B'))) <= 12, `the ID column is over 12 columns: ${head}`)
  assert.ok(small.startsWith('#636 of #647'), `an ID that fits lost its parent: ${small}`)
})

test('a card that waits for the landing turn names the new holder by its ID while waitsOn still names the old one', () => {
  // Bug: the stream moved the live text to card #8 while the snapshot's waitsOn still named #7, and WORKER ACTIVITY and
  // the belt's live line showed the engine text with #8's full card id until the next snapshot.
  const held = 'c20261124T022943-bookstore-8'
  const belt = [{ card: 'c20261124T022950-bookstore-9', issue: 9, title: 'Waits', step: 'land', stepAt: ago(1),
    live: { action: `waiting for card ${held} to land first: it has the landing turn, as it lands first` },
    waitsOn: { card: 'c20261124T022900-bookstore-7', issue: 7, title: 'Landed before' } },
  { card: held, issue: 8, title: 'Lands now', step: 'land', stepAt: ago(2) }]
  const s = state({ belt })
  const act = text(activityModel(s, s.snap, 120, 0))
  assert.match(act, /#9 {2}#8 lands first \(landing turn\)/, `WORKER ACTIVITY:\n${act}`)
  const all = tableText(s, 160)
  assert.ok(!all.includes(held), `a view shows the full card id:\n${all}`)
  assert.ok(all.includes('now #8 lands first (landing turn)'), `the live line does not name #8:\n${all}`)
})

test('a live feed board that says the test map is not shown clears the map a poll read, and names the engine to pin', () => {
  // Bug: the board carried no testMap, so laid over the state (units.tsx boardPart) it kept the map the pinned fetch
  // read while the stream was down, under a note that says the map is not shown. The note named no engine version,
  // and a newer commit that still printed no maphost line left the map hidden.
  const feed = { host: 'buildbox', local: true, ssh: '', live: true, heardAt: NOW, error: '',
    records: [{ repo: 'bookstore', main: '/r/bookstore', json: { ...SNAP, testMap: { state: 'ready' } } }] }
  const b = boardOfFeed(feed, 'bookstore', '/r/bookstore', null, { ssh: '', main: '/r/bookstore' })
  assert.ok(b.notes.includes(OLD_MAP_FETCH), `no note: ${b.notes.join(' | ')}`)
  assert.equal('testMap' in b && b.testMap, null, 'the board leaves an earlier map in place under the note')
  assert.match(OLD_MAP_FETCH, /v1\.12\.0 or later/, 'the note names no engine that prints the maphost line')
})

test("an older engine's fetch that names own with no ownat line tells a project that follows releases how it gets a newer engine", () => {
  // Bug: the note said only to move plugin.commit to a newer engine; a project that follows releases or main has no
  // plugin.commit, and adding one would pin it to that commit.
  const feed = { host: 'buildbox', local: true, ssh: '', live: true, heardAt: NOW, error: '',
    records: [{ repo: 'bookstore', main: '/r/bookstore', json: SNAP }] }
  const note = boardOfFeed(feed, 'bookstore', '', null, null).notes.find(n => n.startsWith('units: no project gets the keys'))
  assert.match(note ?? '', /follows releases or main gets a newer engine when its loop, a hook or conveyor\.sh take takes one/, `the note: ${note}`)
  assert.match(note, /with plugin\.commit in \.conveyor\/project\.json, move it to/, `the note: ${note}`)
})

test('Pulse called quiet cards old and failed to mark a failed project Stale at five minutes', () => {
  const feed = parseStream(JSON.stringify({
    host: 'box', stream: { live: false, heardAt: ago(0), beats: { quiet: { readAt: ago(5), at: ago(0) } } },
    records: ['quiet', 'behind'].map(repo => ({ repo, snap: SNAP, live: repo === 'quiet', readAt: ago(5) })),
  }))
  const notes = ageNotes({ ...boardOfFeed(feed, '', '', ''), now: NOW })
  assert.equal(notes.length, 1)
  assert.match(notes[0], /Stale.*behind.*5m.*old.*feed is down/)
})

test('units called an idle snapshot late before its next refresh', () => {
  const records = [{ repo: 'bookstore', readAt: NOW, json: { ...SNAP, snapshotEvery: 300 } }]
  const b = boardOfFeed({ host: 'buildbox', local: true, live: true, records }, '', '', '')
  assert.match(ageNotes({ ...b, now: NOW + 120000 })[0], /2m.*old.*not due yet/)
  assert.match(ageNotes({ ...b, now: NOW + 301000 })[0], /has not arrived/)
})

test('a live stream hid the age of a snapshot while card summaries rebuilt', () => {
  const records = [{ repo: 'bookstore', readAt: NOW, json: { ...SNAP, snapshotAt: ago(10), summaryBuilding: true } }]
  const b = boardOfFeed({ host: 'buildbox', local: true, live: true, records }, '', '', '')
  assert.deepEqual(ageNotes({ ...b, now: NOW + 60000 }), [])
  assert.match(ageNotes({ ...b, now: NOW + 120000 })[0], /2m.*old.*building the card summaries/)
})

test("a live feed whose record rebuilds on its kept snapshot gives no test map, so the fetch's newer map stays", () => {
  // Bug: a stream that came back with its rebuild timed out is live on its old snapshot (1 of 4); its board's map
  // went over the map the fetch read while the stream was down (3 of 4), and Pulse showed the older one.
  const feed = { host: 'buildbox', local: true, ssh: '', live: true, heardAt: NOW, error: '', rebuilding: [{ repo: 'bookstore', lag: 90 }],
    records: [{ repo: 'bookstore', main: '/r/bookstore', json: { ...SNAP, testMap: { state: 'running', done: 1, of: 4 } } }] }
  const b = boardOfFeed(feed, 'bookstore', '/r/bookstore', '', { ssh: '', main: '/r/bookstore' })
  assert.ok(!('testMap' in b), `the kept snapshot's map is laid over the fetch's: ${JSON.stringify(b.testMap)}`)
})

test('a queue whose issues all wait says no issue can be picked, not nothing', () => {
  // Bug: with no card counted ready it said `nothing can be picked`, but the count missed a card with no GitHub
  // issue blocked for the first time, which the next pick retries (testpick(), lib/testaction.sh).
  const s = state({ queue: { next: [], waiting: [{ issue: 5, title: 'Waits', waitsFor: [4] }], cards: [] } })
  const q = text(queueModel(s.snap, 100))
  assert.ok(q.includes('no issue can be picked: waiting for'), q)
  assert.ok(!q.includes('nothing can be picked'), q)
})

test('an issue that waits for a release is not counted ready in PICK ORDER or the READY count', () => {
  // Bug: during a live release suite the pick takes no issue, yet PICK ORDER said `1 ready` above its
  // `waits for release` line (`next 5 of 6` with six such issues), and the head said `1 READY`.
  const next = [70, 71, 72, 73, 74, 75].map(issue => ({ issue, title: 'Held for the release', priority: 'P2', release: 'v1.41.0' }))
  const s = state({ queue: { next } })
  const pick = text(pickModel(s.snap, 100))
  assert.match(pick, /0 ready/, pick)
  assert.ok(!pick.includes('next 5 of'), pick)
  const top = text(paneParts(s, 100, 0, true).top)
  assert.match(top, /0 READY/, top)
})

test('PICK ORDER under `next 5 of 6` shows the ready issues, not the release-held ones before them', () => {
  // Bug: five P1 issues held for a release came first in the order, so the rows under `next 5 of 6` were those five,
  // none of which pick can take, and no ready P2 issue was shown.
  const held = [70, 71, 72, 73, 74].map(issue => ({ issue, repo: 'oven', title: 'Held for the release', priority: 'P1', release: 'v1.41.0' }))
  const ready = [80, 81, 82, 83, 84, 85].map(issue => ({ issue, repo: 'bakery', title: 'Ready to pick', priority: 'P2' }))
  const pick = text(pickModel(state({ queue: { next: [...held, ...ready] } }).snap, 100))
  assert.match(pick, /next 5 of 6/, pick)
  assert.equal((pick.match(/Ready to pick/g) ?? []).length, 5, pick)
  assert.ok(!pick.includes('waits for release'), pick)
})

test('an issue held for a bad Depends on line with no issue number has no Waiting row', () => {
  // Bug this pins (sources.ts badDeps): a skipped entry with no number would draw a row with no issue to name.
  const rule = 'the line "Depends on: soon", not a list of issues in the form #N'
  const s = state({ queue: { next: [], skipped: [{ rule }, { issue: 9, rule }] } })
  const rows = text(pickModel(s.snap, 100)).split('\n').filter(l => l.includes('a Depends on line not in the form'))
  assert.equal(rows.length, 1, rows.join('\n'))
  assert.match(rows[0], /#9\b/)
})

test('a landed card names the follow-up card id its FILE answer filed (asked), whole at 40 columns', () => {
  // Bugs: LANDED TODAY read only followups, so a card whose filed line held only asked named no follow-up; and at the
  // 40-column width the 32-column id was broken across two lines, so no line held an id to copy.
  const id = 'c20261211T013310-conveyor-belt-0'
  const landed = [{ card: 'c20261208T170000-bakery-5', issue: 5, title: 'Landed', step: 'landed', time: ago(5), asked: [id] }]
  const s = state({ landed })
  const lines = landedModel(s, s.snap, 40, false).map(plain)
  assert.match(lines.join('\n'), /↳ 1 follow-up:/)
  assert.ok(lines.some(l => l.includes(id)), lines.join('\n'))
  assert.ok(lines.every(l => cols(l) <= 40), lines.join('\n'))
})

test('LANDED TODAY keeps a local review follow-up and fits an exact-width FILE id', () => {
  const id = 'c20261211T013310-conveyor-belt-example-0'
  const local = 'c20261211T013310-bakery-0'
  const landed = [{ card: 'c20261208T170000-bakery-5', issue: 5, title: 'Landed', step: 'landed', time: ago(5), followups: [local], asked: [id] }]
  const s = state({ landed })
  const lines = landedModel(s, s.snap, 40, false).map(plain)
  assert.ok(lines.includes(id), lines.join('\n'))
  assert.ok(lines.some(l => l.includes(local)), lines.join('\n'))
  assert.ok(lines.every(l => cols(l) <= 40), lines.join('\n'))
})

test('a landed card whose last review has no verdict says `no verdict`', () => {
  // Bug this pins (sources.ts landedVerdict): an empty verdict would draw an empty run beside the round.
  const landed = [{ card: 'c20261208T170000-bakery-5', issue: 5, title: 'Landed', step: 'landed', time: ago(5), rounds: [{ round: 1, verdict: '' }] }]
  const s = state({ landed })
  assert.match(text(landedModel(s, s.snap, 100, false)), /no verdict r1/)
})

// Eleven issues, each held for the release: the ten listed and one past them.
const HELD = Array.from({ length: 11 }, (_, i) => ({ issue: 70 + i, title: 'Held for the release', priority: 'P2', release: 'v1.41.0' }))
test('a release that holds every issue past the listed ten adds no `+` to the ready counts', () => {
  // Bug: with eleven issues queued, all held for the release, PICK ORDER said `0+ ready` and the band `0+ READY`:
  // the `+` (a full ten listed) said more may be ready, though the whole order holds none pick may take.
  const s = state({ queue: { next: HELD.slice(0, 10), order: HELD } })
  const pick = text(pickModel(s.snap, 100))
  assert.match(pick, /\b0 ready/, pick)
  assert.match(text(paneParts(s, 100, 0, true).top), /\b0 READY/)
})

test('an issue past the listed ten that the release lets through keeps the `+` on the ready counts', () => {
  // Bug: a `+` read from the held issues alone would drop here, though one issue past the ten is ready.
  const s = state({ queue: { next: HELD.slice(0, 10), order: [...HELD.slice(0, 10), { ...HELD[10], release: '' }] } })
  assert.match(text(pickModel(s.snap, 100)), /0\+ ready/)
  assert.match(text(paneParts(s, 100, 0, true).top), /0\+ READY/)
})

test('a further part of a listed parent past the ten adds `+` to PICK ORDER but none to the READY band', () => {
  // Bug: the `+` compared how many entries the order and the ten have, so a second part of parent #90 (#80, past the
  // ten) turned `9 READY` into `9+ READY`, though the band counts that parent once and no other issue is ready.
  // Bug: PICK ORDER counts issues, not parents, yet took the band's `+`: it said `next 5 of 9` with #80, a tenth ready
  // issue, not listed.
  const ready = Array.from({ length: 10 }, (_, i) => ({ issue: 71 + i, title: 'Ready', priority: 'P2', ...(i === 0 || i === 9 ? { umbrella: 90 } : {}) }))
  const s = state({ queue: { next: ready.slice(0, 9), order: ready } })
  const pick = text(pickModel(s.snap, 100))
  assert.match(pick, /next 5 of 9\+/, pick)
  const top = text(paneParts(s, 100, 0, true).top)
  assert.match(top, /\b9 READY/, top)
})

test('a parent whose other queued part waits for a release still counts as WAITING when one part waits on an issue', () => {
  // Bug: the release-held part #61 put parent #60 in the pick order, which took it out of WAITING: the band said
  // `0 READY · 0 WAITING` while pick takes neither part.
  const held = { issue: 61, title: 'Part held', priority: 'P2', umbrella: 60, release: 'v1.41.0' }
  const s = state({ queue: { next: [held], order: [held], waiting: [{ issue: 62, title: 'Part waits', umbrella: 60, waitsFor: [4] }] } })
  const top = text(paneParts(s, 100, 0, true).top)
  assert.match(top, /0 READY · 1 WAITING/, top)
})

test("a restarted loop that has not counted a turn shows its slots as unknown, not the kept belt's finished card", () => {
  // Bug: while the snapshot rebuilt, the restarted loop's loop.json had no counts, and the head counted the kept
  // snapshot's building of 1 (a card that has finished since) as one occupied slot: `1/4 slots`.
  const belt = [{ card: 'c20261122T164516-bookstore-7', issue: 7, title: 'Done since', step: 'build', stepAt: ago(9) }]
  const s = state({ belt, recordsNow: { building: null }, health: { loop: true, building: 1, builderCap: 4 } })
  const all = tableText(s, 160)
  assert.ok(all.includes('bookstore · ?/4 slots'), `no unknown slot count in:\n${all}`)
  assert.ok(!all.includes('1/4 slots'), `the kept count is drawn:\n${all}`)
})

// The Actions tab's full test suite line of a snapshot of an older engine, as it writes it: no fullTest.runs, no
// suiteStarted, a failed full test run 7 days ago, and <rel>, a release record.
const oldFullTail = async rel => {
  const { actionsOf } = await import('./actions.ts')
  return actionsOf(state({ control: { mode: 'run' }, fullTest: { command: true, running: null },
    suites: [{ kind: 'full test', version: null, step: 'run', state: 'failed', since: null, ended: ago(7 * 1440) }, { kind: 'release', ...rel }] }).snap, NOW)
    .flatMap(s => s.rows).find(r => r.addr === 'full-test')?.tail
}
test("an older release's own pass ages from its end when it saved the suite timeout list", async () => {
  const rel = { version: '1.2.0', step: 'release', state: 'released', sha: 'a1b2c3', since: ago(31), ended: ago(1), suiteResult: 'passed', timedout: [] }
  assert.equal(await oldFullTail(rel), 'passed 1m ago · release 1.2.0')
})
test('stopping an older release-prep while drafting notes preserves the earlier failure', async () => {
  const rel = { version: '1.3.0', step: 'release-prep', state: 'stopped', sha: null, since: ago(60), ended: ago(1) }
  assert.equal(await oldFullTail(rel), 'failed 168h 0m ago')
})
test("the Actions full test suite line ages an older engine's published kept pass from its suite, not the publish time", async () => {
  // Bug: a release-prep pass of 1.2.0, published by `release 1.2.0` a day later with no suite run, showed `passed 1m
  // ago`: relstart() copies the pass's since, sha and suiteResult, and the record's end is the publish time.
  const rel = { version: '1.2.0', step: 'release', state: 'released', sha: 'a1b2c3', since: ago(1440), ended: ago(1), suiteResult: 'passed' }
  assert.equal(await oldFullTail(rel), 'passed 24h 0m ago · release 1.2.0')
})
test("the Actions full test suite line ages a suite an older engine's release ran and failed from its end", async () => {
  // Bug: a kept result aged from its since also took the 30-minute suite `release` ran itself and failed as `failed 31m
  // ago`; state failed is written only by the record's own suite (relsuite()), never by a kept one.
  const rel = { version: '1.2.0', step: 'release', state: 'failed', sha: 'a1b2c3', since: ago(31), ended: ago(1), suiteResult: 'failed' }
  assert.equal(await oldFullTail(rel), 'failed 1m ago · release 1.2.0')
})
test("the Actions full test suite line keeps the older failure when an older engine's release-prep is stopped as it waits on its notes card", async () => {
  // Bug: `release-run stop` of a release-prep 1.3.0 that waited on its notes card (no test run) showed `stopped 1m ago
  // · release 1.3.0` over the failed full test: the stop leaves state stopped, an end, and the record's notes.card.
  const rel = { version: '1.3.0', step: 'release-prep', state: 'stopped', sha: null, since: ago(60), ended: ago(1), reasons: ['stopped by the owner'],
    notes: { card: 'c20261211T120000-bookstore-9', then: 'prep', mode: null, machine: null } }
  assert.equal(await oldFullTail(rel), 'failed 168h 0m ago')
})

test('a landed card push or wait status does not hide its estimate or price gap in either /pulse view', () => {
  // Bug (h3b2c764847cc): in landedModel() and landedTable(), a push or wait status took the cost's place and suppressed
  // the cost line under the row, hiding the card's estimate (~) and price gap (+ 1 step not priced).
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: i < 4 ? 'done' : 'todo' }))
  const landed = [
    { card: 'c20261208T170000-bakery-5', issue: 5, title: 'Waiting with gap', step: 'landed', time: ago(5),
      usd: null, usdKnown: 4.1, notPriced: 1, estimate: false, rounds: [{ round: 1, verdict: 'GO' }],
      track: { steps, at: null, label: 'Landed, waiting for Push landed' } },
    { card: 'c20261208T170001-bakery-6', issue: 6, title: 'Unpushed estimate', step: 'landed', time: ago(4),
      usd: 2.5, usdKnown: 2.5, notPriced: 0, estimate: true, pushed: false, rounds: [{ round: 1, verdict: 'GO' }] },
  ]
  const s = state({ landed })
  for (const [label, out] of [
    ['landedModel wide', text(landedModel(s, s.snap, 100, false))],
    ['landedTable wide', text(paneParts(s, 100, 0, true).landed)],
    ['landedTable narrow', text(paneParts(s, 28, 0, true).landed)],
  ]) {
    assert.match(out, /\$4\.10 \+ 1 (?:step )?not priced/, `${label} hid price gap:\n${out}`)
    assert.match(out, /~\$2\.50/, `${label} hid estimate:\n${out}`)
    assert.match(out, /Landed, waiting for Push landed|waiting/, `${label} dropped wait status:\n${out}`)
    assert.match(out, /not pushed/, `${label} dropped not pushed status:\n${out}`)
  }
})

test('boardOfFeed reads the test map of a healthy record even when another project fails in the feed', () => {
  // Bug (h9208cf3a21e2): when a second project's snapshot failed, stream.live became false and boardOfFeed() ignored
  // the healthy project's live testMap even though its own stream kept updating.
  const map = { state: 'made', sources: 12, tests: 4, age: 30 }
  const snap = { time: ago(0), day: '2026-12-08', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
    health: {}, cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 }, testMap: map }
  const feed = parseStream(JSON.stringify({
    host: 'box', local: false, ssh: 'lab', stream: { live: false, heardAt: ago(0), error: 'box: oven failed', rebuilding: [] },
    records: [
      { repo: 'bakery', main: '/w/bakery', snap, readAt: ago(0), clocked: true, live: true },
      { repo: 'oven', main: '/w/oven', snap: { ...snap, testMap: { state: 'off' } }, readAt: ago(1), clocked: true, live: false },
    ],
  }))
  assert.ok(feed)
  assert.deepEqual(boardOfFeed(feed, 'bakery', '/w/bakery', 'lab').testMap, map)
  assert.equal(boardOfFeed(feed, 'oven', '/w/oven', 'lab').testMap, undefined, 'a failed record keeps no feed testMap')
})

const twoState = (ownHealth, otherHealth) => ({
  now: NOW, limit: null, fast: { state: 'unread' }, research: { state: 'none' },
  ...boardOf(parseFetch(`${fetchedOf({ ...SNAP, health: ownHealth })}oven\t${JSON.stringify({ ...SNAP, health: otherHealth })}\n`)),
})
const viewsOf = s => [['tableText', tableText(s, 160)], ['paneParts', text(paneParts(s, 160, 0, true).rest)]]
test('push preparation does not appear as a running hook in either view', () => {
  for (const [stage, label] of [['worktree', 'Getting the worktree ready'], ['choosing', 'Choosing the test files'],
    ['checking', 'Checking which test files can be skipped'], ['retry', 'Checking failures'], ['search', 'Finding the cause']]) {
    const s = state({ health: { pushing: { stage, since: ago(1) } } })
    for (const [view, out] of viewsOf(s)) assert.ok(out.includes(label), view + ' missed ' + label)
  }
})

// Bug it catches: /pulse dropped the push record's files, so a search showed no run, commit, bar or time of its run.
test('a push search shows its run, commit, bar and the time of the run beside that of the search', () => {
  const pushing = { stage: 'search', since: ago(17), sha: '42501dea4', files: { chosen: ['a.test.sh'], done: [], failed: ['a.test.sh'],
    now: 'a.test.sh', started: ago(1), run: 4, of: 6, commit: 'fb77d53dc0123456' } }
  for (const [view, out] of viewsOf(state({ health: { pushing } }))) {
    assert.match(out, /Finding the cause since .* · 17m\b.*\n *Looking for the landing that broke 1 file: run 4 of at most 6, at fb77d53dc\n *▰▰▰▰▰▱▱▱▱▱\n *Now: a\.test\.sh · 1m\b/, view)
  }
})

test('two-project push lines name the session project and the other project for passed, failed and running pushes', () => {
  // Bug (#3955): boardFrom() parses the session project with an empty repo so its cards show no project name, and
  // pushLines() used `${p.repo}: ` without falling back to snap.own, drawing `: Push of ...` for the own project.
  const passed = { pushLast: { time: ago(11), by: 'auto', started: true, sha: '234971ccfd11', ok: true, ahead: 0 } }
  const failed = { pushLast: { time: ago(5), by: 'auto', started: true, sha: 'd2a0c5bd0c04', ok: false, check: 'lint', ahead: 1 } }
  const running = { pushing: { since: ago(2), sha: 'abcdef012345', stage: 'hook', pid: 42, sec: 120, stale: false } }
  for (const [kind, health, line] of [
    ['passed', passed, /Push of 234971ccfd11 passed/],
    ['failed', failed, /Push of d2a0c5bd0c04 failed/],
    ['running', running, /push on abcdef012345:/],
  ]) {
    const s = twoState(health, health)
    for (const [view, out] of viewsOf(s)) {
      for (const repo of ['bookstore', 'oven']) {
        assert.match(out, new RegExp(`${repo}: ${line.source}`), `${kind} ${view} missed ${repo}:\n${out}`)
      }
      assert.doesNotMatch(out, /(?:^|[✗✓\s]): [Pp]ush/m, `${kind} ${view} drew empty project prefix:\n${out}`)
    }
  }
})
test('a push that push-stop ended shows who stopped it and why, not a failure', () => {
  // Bug: Pulse dropped the result's stopped field, so a manual stop showed as "✗ Push of ... failed".
  const s = state({ health: { pushLast: { time: ago(5), by: 'loop', started: true, sha: 'd2a0c5bd0c04', ok: false, check: null, ahead: 1, stopped: { by: 'sam', why: 'a fix is on main' } } } })
  for (const [view, out] of viewsOf(s)) {
    assert.match(out, /Push of d2a0c5bd0c04 stopped by sam: a fix is on main/, `${view}:\n${out}`)
    assert.doesNotMatch(out, /d2a0c5bd0c04 failed/, `${view}:\n${out}`)
  }
})
test('an unreadable push reports the error instead of a running hook or zero landings', async () => {
  const { actionsOf } = await import('./actions.ts')
  const s = state({ control: { mode: 'run' }, health: { pushing: { unknown: 'Cannot read push records' }, unpushed: null } })
  for (const [view, out] of viewsOf(s)) assert.match(out, /Cannot read push records/, view)
  const row = actionsOf(s.snap, NOW).flatMap(section => section.rows).find(r => r.addr === 'push')
  assert.equal(row.lead, 'Cannot read push records')
  assert.deepEqual(row.acts, [])
})
test('a successful push ahead of the remote warns only outside a batch', () => {
  const health = { pushLast: { time: ago(1), ok: true, ahead: 2 } }
  for (const pushbatch of [true, false]) {
    const s = state({ health, control: { rules: { pushbatch } } })
    const line = paneParts(s, 160, 0, true).rest.find(l => plain(l).includes('2 commits ahead of the remote'))
    assert.equal(line?.find(seg => seg.t.includes('passed'))?.c, pushbatch ? C.ok : C.you)
  }
})
test('a one-project push line shows no project name and no colon before Push', () => {
  const s = state({ health: { pushLast: { time: ago(11), by: 'auto', started: true, sha: '234971ccfd11', ok: true, ahead: 0 } } })
  for (const [view, out] of viewsOf(s)) {
    assert.match(out, /✓ Push of 234971ccfd11 passed 11m ago/, `${view}:\n${out}`)
    assert.doesNotMatch(out, /bookstore:|:\s*Push/, `${view}:\n${out}`)
  }
})

test('a no live benefit hold prints 1 no live benefit at 40 and 100 columns, also for the old long string', () => {
  // Bug (#3954): NOBENEFIT held a paragraph, and old snapshots still can; held back printed that paragraph instead of the rule name.
  const old = 'no live benefit: a "Benefit:" or "Guards:" line says "Not measured" or "No live case"; the owner releases it with a comment'
  for (const rule of ['no live benefit', old]) {
    const { snap } = state({ queue: { next: [], skipped: [{ issue: 1, rule }] } })
    for (const width of [40, 100]) {
      const out = text(queueModel(snap, width))
      assert.match(out, /held back:.*1 no live benefit/, `width ${width}, rule ${rule}:\n${out}`)
      assert.ok(!out.includes('a "Benefit:"'), `width ${width} printed the long paragraph:\n${out}`)
    }
  }
})

test('parseLimit and headerModel show Claude, Codex and Antigravity and wrap quota names on narrow terminals', () => {
  // Bug it catches (#4510): /pulse showed only Claude and dropped Codex and Antigravity.
  const limit = parseLimit(JSON.stringify({
    limit: { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    codex: { usedPct: 34, resetsAt: ago(-1440), readAt: ago(1) },
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: 4.55, resetsAt: ago(-1440), fiveHour: { usedPct: 6.08, end: ago(-60) } },
    ] },
  }))
  const s = { ...state({}), limit }
  const wide = text(headerModel(s, s.snap, 80))
  assert.match(wide, /weekly: Claude 68%, Codex 34%, Antigravity 5%/)
  // Bug it catches (#4510 E13): narrow headers dropped smaller readings instead of wrapping names across lines.
  const narrow24 = headerModel(s, s.snap, 24).map(plain)
  assert.ok(narrow24.every(l => cols(l) <= 24), narrow24.join('\n'))
  assert.match(narrow24.join('\n'), /Claude 68%/)
  assert.match(narrow24.join('\n'), /Codex 34%/)
  assert.match(narrow24.join('\n'), /Antigravity 5%/)
  const narrow32 = headerModel(s, s.snap, 32).map(plain)
  assert.ok(narrow32.every(l => cols(l) <= 32), narrow32.join('\n'))
  assert.match(narrow32.join('\n'), /Claude 68%/)
  assert.match(narrow32.join('\n'), /Codex 34%/)
  assert.match(narrow32.join('\n'), /Antigravity 5%/)
  const failedAg = parseLimit(JSON.stringify({
    limit: { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    antigravity: { readAt: null, error: 'exit 1', groups: null },
  }))
  assert.match(text(headerModel({ ...s, limit: failedAg }, s.snap, 80)), /weekly: Claude 68%, Antigravity not read/)
  const noAg = parseLimit(JSON.stringify({ limit: { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' } }))
  assert.doesNotMatch(text(headerModel({ ...s, limit: noAg }, s.snap, 80)), /Antigravity/)
  // Bug it catches (#4510 E10, E13): parseLimit ignored j.claude and dropped the second active Antigravity group.
  const both = parseLimit(JSON.stringify({
    limit: { usedPct: 12, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    claude: [{ usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh', account: 'work' }],
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: 5, resetsAt: ago(-1440), fiveHour: null },
      { name: 'Claude and GPT models', usedPct: 80, resetsAt: ago(-1440), fiveHour: null },
    ] },
  }))
  assert.match(text(headerModel({ ...s, limit: both }, s.snap, 120)), /Claude 68%, Antigravity \(Gemini Models\) 5%, Antigravity \(Claude and GPT models\) 80%/)
  const wrapped48 = headerModel({ ...s, limit: both }, s.snap, 48).map(plain)
  assert.ok(wrapped48.every(l => cols(l) <= 48), wrapped48.join('\n'))
  assert.match(wrapped48.join('\n'), /Claude 68%/)
  assert.match(wrapped48.join('\n'), /Antigravity \(Gemini Models\) 5%/)
  assert.match(wrapped48.join('\n'), /Antigravity \(Claude and GPT models\) 80%/)
  // Bug it catches (#4510 E5): wrapping Antigravity (Claude and GPT models) at 40 cols must never exceed width.
  const wrapped40 = headerModel({ ...s, limit: both }, s.snap, 40).map(plain)
  assert.ok(wrapped40.every(l => cols(l) <= 40), wrapped40.join('\n'))
  assert.match(wrapped40.join('\n'), /Claude 68%/)
  assert.match(wrapped40.join('\n'), /Antigravity \(Gemini Models\) 5%/)
  assert.match(wrapped40.join('\n'), /Antigravity \(Claude and GPT models\) 80%/)
  // Bug it catches (#4510 E6): a fresh single-CLI reading dropped its reset countdown.
  const single = parseLimit(JSON.stringify({ limit: { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' } }))
  assert.match(text(headerModel({ ...s, limit: single }, s.snap, 80)), /weekly: Claude 68% · resets 1d 0h/)
  // Bug it catches (#4510 E13): parseLimit dropped a 0% Claude and GPT models group even when limit_summary() kept it
  // for a non-Gemini Antigravity seat, and omitted the second Claude account when limit_summary() emitted both.
  const zeroNonGemini = parseLimit(JSON.stringify({
    limit: { usedPct: 12, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    claude: [
      { usedPct: 12, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh', account: 'default' },
      { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh', account: 'work' },
    ],
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: 5, resetsAt: ago(-1440), fiveHour: null },
      { name: 'Claude and GPT models', usedPct: 0, resetsAt: ago(-1440), fiveHour: { usedPct: 0, end: ago(-60) } },
    ] },
  }))
  assert.match(text(headerModel({ ...s, limit: zeroNonGemini }, s.snap, 140)), /Claude \(default\) 12%, Claude \(work\) 68%, Antigravity \(Gemini Models\) 5%, Antigravity \(Claude and GPT models\) 0%/)
})

test('Machine details draws one Weekly meter per CLI without clipping at 40 columns and shows old reading age/error', () => {
  // Bug it catches (#4510 E18): Machine details drew one clipped text line at 40 columns instead of per-CLI Weekly meters.
  const limit = parseLimit(JSON.stringify({
    limit: { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    codex: { usedPct: 34, resetsAt: ago(-1440), readAt: ago(1) },
    antigravity: { readAt: ago(20), error: 'timeout', groups: [
      { name: 'Gemini Models', usedPct: 4.55, resetsAt: ago(-1440), fiveHour: null },
    ] },
  }))
  const s = { ...state({}), limit }
  const lines = paneParts(s, 40, 0, true).rest.map(plain)
  assert.ok(lines.every(l => cols(l) <= 40), lines.join('\n'))
  const joined = lines.join('\n')
  assert.match(joined, /Weekly\n\s+Claude\s+[▰▱]{10} 68%\n\s+resets 1d 0h\n\s+Codex\s+[▰▱]{10} 34%\n\s+resets 1d 0h\n\s+Antigravity\s+[▰▱]{10} 5%\n\s+old reading 20m ago · timeout\n\s+resets 1d 0h/)

  // Bug it catches (#4510): a 24-column dock cut both Antigravity group names to the same text.
  const groups = parseLimit(JSON.stringify({
    limit: { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    claude: [
      { usedPct: 68, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh', account: 'very-long-configured-login-name-123456' },
      { usedPct: 12, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh', account: 'default' },
    ],
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: 5, resetsAt: ago(-1440), fiveHour: null },
      { name: 'Claude and GPT models', usedPct: 80, resetsAt: ago(-1440), fiveHour: null },
    ] },
  }))
  const narrow = paneParts({ ...s, limit: groups }, 24, 0, true).rest.map(plain)
  assert.ok(narrow.every(l => cols(l) <= 24), narrow.join('\n'))
  const flat = narrow.join('\n').replace(/ *\n */g, ' ')
  assert.match(flat, /Antigravity \(Gemini Models\) [▰▱]{10} 5%/)
  assert.match(flat, /Antigravity \(Claude and GPT models\) [▰▱]{10} 80%/)
  assert.match(narrow.join('').replace(/\s+/g, ''), /very-long-configured-login-name-123456/)

  // Bug it catches (#4510 E4, E6): /pulse showed Not read when only five-hour usage was live, and a 24-column dock
  // cut unread Antigravity group names before their distinguishing words.
  const fiveOnly = parseLimit(JSON.stringify({
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: null, resetsAt: null, fiveHour: { usedPct: 80, end: ago(-60) } },
    ] },
  }))
  assert.match(text(headerModel({ ...s, limit: fiveOnly }, s.snap, 80)), /weekly: Antigravity 80% \(5h\)/)
  assert.match(paneParts({ ...s, limit: fiveOnly }, 40, 0, true).rest.map(plain).join('\n'), /Antigravity\s+[▰▱]{10} 80% \(5h\)/)
  const expiredFive = parseLimit(JSON.stringify({
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: null, resetsAt: null, fiveHour: { usedPct: 80, end: ago(5) } },
    ] },
  }))
  assert.match(text(headerModel({ ...s, limit: expiredFive }, s.snap, 80)), /weekly: Antigravity 80% \(5h\) \(old\)/)
  const unreadGroups = parseLimit(JSON.stringify({
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: null, resetsAt: null, fiveHour: null },
      { name: 'Claude and GPT models', usedPct: null, resetsAt: null, fiveHour: null },
    ] },
  }))
  const unread24 = paneParts({ ...s, limit: unreadGroups }, 24, 0, true).rest.map(plain)
  assert.ok(unread24.every(l => cols(l) <= 24), unread24.join('\n'))
  const unreadFlat = unread24.join('\n').replace(/ *\n */g, ' ')
  assert.match(unreadFlat, /Antigravity \(Gemini Models\) not read/)
  assert.match(unreadFlat, /Antigravity \(Claude and GPT models\) not read/)

  // Bug it catches (F5, E5): at 22 columns spread() dropped a 20-column five-hour gauge + "100% (5h)" value
  // because it required spare columns even with an empty left side.
  const fiveFull = parseLimit(JSON.stringify({
    antigravity: { readAt: ago(1), error: null, groups: [
      { name: 'Gemini Models', usedPct: null, resetsAt: null, fiveHour: { usedPct: 100, end: ago(-60) } },
    ] },
  }))
  const dock22 = paneParts({ ...s, limit: fiveFull }, 22, 0, true).rest.map(plain)
  assert.ok(dock22.every(l => cols(l) <= 22), dock22.join('\n'))
  assert.match(dock22.join('\n'), /Antigravity\n  ▰{10} 100% \(5h\)/)
  const dock20 = paneParts({ ...s, limit: fiveFull }, 20, 0, true).rest.map(plain)
  assert.ok(dock20.slice(1, 5).every(l => cols(l) <= 20), dock20.slice(1, 5).join('\n'))
  assert.match(dock20.join('\n'), /Antigravity\n▰{10} 100% \(5h\)/)
  const dock18 = paneParts({ ...s, limit: fiveFull }, 18, 0, true).rest.map(plain)
  assert.ok(dock18.slice(1, 5).every(l => cols(l) <= 18), dock18.slice(1, 5).join('\n'))
  assert.match(dock18.join('\n'), /Antigravity\n▰{10} 100% \(…/)
  // Bug it catches (F2, E5): spread() had a second `' '.repeat(...)` padding expression in its empty-left branch.
  // Source check because both paths return identical output for every (left, right, w), so no I/O call can distinguish them.
  assert.equal(spread.toString().match(/\.repeat\(/g)?.length, 1)
  const val20 = [{ t: '▰'.repeat(10) + ' 100% (5h)' }]
  assert.deepEqual(spread([], val20, 22), [{ t: '  ' }, ...val20])
  assert.deepEqual(spread([], val20, 20), val20)
  assert.equal(plain(spread([], val20, 18)), '▰'.repeat(10) + ' 100% (…')
  assert.deepEqual(spread([], null, 22), [])
})

test('parseLimit and headerModel keep multiple Codex accounts and probe errors', () => {
  // Bug it catches (F5): parseLimit ignored j.codexAccounts and dropped Codex probe errors from Pulse.
  const limit = parseLimit(JSON.stringify({
    limit: { usedPct: 20, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    codex: { usedPct: 35, resetsAt: ago(-1440), readAt: ago(2), fiveHour: null, account: 'a@example.com', error: 'timeout' },
    codexAccounts: [
      { usedPct: 35, resetsAt: ago(-1440), readAt: ago(2), fiveHour: null, account: 'a@example.com', error: 'timeout' },
      { usedPct: 42, resetsAt: ago(-1440), readAt: ago(1), fiveHour: null, account: 'b@example.com' },
    ],
  }))
  const s = { ...state({}), limit }
  const wide = text(headerModel(s, s.snap, 120))
  assert.match(wide, /Codex \(a@example\.com\) 35% \(old\)/)
  assert.match(wide, /Codex \(b@example\.com\) 42%/)
  const detail = paneParts(s, 60, 0, true).rest.map(plain).join('\n')
  assert.match(detail, /timeout/)
  const errOnly = parseLimit(JSON.stringify({
    codex: { usedPct: null, resetsAt: null, readAt: null, fiveHour: null, error: 'timeout' },
  }))
  assert.equal(errOnly.clis[0].error, 'timeout')
  assert.equal(errOnly.clis[0].stale, true)
})

test('terminal /pulse leaves Review and Fix to come during a first test without a track and marks Review done once reviewed', () => {
  // Bug it catches (#4617): statesOf() marked every step before STEP_AT[b.step] done when b.track was null,
  // showing Review and Fix as ✓ in BUILD MATRIX and counting them as done in stepBars during a card's first test.
  const belt = [
    { card: 'c1', issue: 11, title: 'First test', step: 'tests', track: null, reviews: [] },
    { card: 'c2', issue: 12, title: 'Reviewed count', step: 'tests', track: null, review: 1 },
    { card: 'c3', issue: 13, title: 'Reviewed list', step: 'tests', track: null, reviews: [{ round: 1, verdict: 'GO' }] },
  ]
  const s = state({ belt })
  const matrix = text(matrixModel(s, s.snap, 120, 0)).split('\n')
  const rowOf = (id) => matrix.find(l => l.startsWith(`#${id} `))
  assert.match(rowOf(11), /^#11  ✓ · · ◐ · ·/)
  assert.match(rowOf(12), /^#12  ✓ ✓ · ◐ · ·/)
  assert.match(rowOf(13), /^#13  ✓ ✓ · ◐ · ·/)
  const out = tableText(s, 160)
  assert.match(out, /#11 First test[\s\S]*?Test · step 2 of 6/)
  assert.match(out, /#12 Reviewed count[\s\S]*?Test · step 3 of 6/)
  assert.match(out, /#13 Reviewed list[\s\S]*?Test · step 3 of 6/)
})

test('parseLimit parses todayCost and terminal /pulse shows full Conveyor day spend', () => {
  // Bug it catches (#4638 D1): terminal /pulse showed card-only spend instead of limit.json todayCost.
  const limit = parseLimit(JSON.stringify({
    limit: { usedPct: 25, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    todayCost: {
      usd: 18.5, leftOut: 1, estimate: 0, partial: false,
      parts: [{ name: 'Cards', usd: 10, leftOut: 0 }, { name: 'Lanes', usd: 8.5, leftOut: 1 }],
    },
  }))
  assert.equal(limit.todayCost.usd, 18.5)
  assert.equal(limit.todayCost.leftOut, 1)
  const s = { ...state({}), limit }
  assert.match(text(headerModel(s, s.snap, 120)), /today \$18\.50 \+ 1 step not priced/)
  const bad = parseLimit(JSON.stringify({
    limit: { usedPct: 25, resetsAt: ago(-1440), readAt: ago(1), reading: 'fresh' },
    todayCost: { usd: 'bad', leftOut: -1 },
  }))
  assert.equal(bad.todayCost, undefined)
  // Bug it catches (E4): limit: null with todayCost set invented a Claude entry instead of "weekly limit not read".
  const costOnly = parseLimit(JSON.stringify({
    limit: null,
    todayCost: { usd: 4.25, leftOut: 0, estimate: 0, partial: false, parts: [] },
  }))
  assert.deepEqual(costOnly.clis, [])
  assert.equal(costOnly.todayCost.usd, 4.25)
  const cs = { ...state({}), limit: costOnly }
  assert.match(text(headerModel(cs, cs.snap, 120)), /weekly limit not read/)
  assert.doesNotMatch(text(headerModel(cs, cs.snap, 120)), /Claude not read/)
})
