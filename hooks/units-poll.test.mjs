// SPDX-License-Identifier: Apache-2.0
// /pulse and its polls (hooks/units.tsx) against a fake engine: each fetch, stamp and feed file is the test's, and a case
// waits only on the event loop (flush: every promise the mod chains on the fake's answers has run). Each case loads
// its own copy of the mod, as its module state (stamps, the feed, mapRec) is the case's.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { nodes } from './units-load.helpers.mjs'
import { FEED, FETCH, MAIN, PATHS, ROOT, SNAP, T, feedOf, flush, load } from './units-poll.helpers.mjs'
import { fetchedOf } from './units-fetch-lines.mjs'

const { OLD_MAP_FETCH, boardOf, paneParts, parseFetch, tableText } = await import('./sources.ts')
const { cols, plain } = await import('./elements.ts')

const MAP1 = { state: 'running', done: 1, of: 4, started: null }
const MAP2 = { state: 'running', done: 3, of: 4, started: null }

test('the pane stops the spinner for Test preparation but Land keeps its spinner and /pulse time', () => {
  const steps = at => ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) =>
    ({ name, state: i < at ? 'done' : i === at ? 'now' : 'todo', ready: i === at }))
  const belt = [
    { card: 'c1', issue: 9, step: 'tests', track: { steps: steps(3), at: 3, label: 'lint' } },
    { card: 'c2', issue: 10, step: 'land', track: { steps: steps(4), at: 4, label: 'waiting for the landing turn', since: new Date(T - 300_000).toISOString() } },
  ]
  const s = { now: T, ...boardOf(parseFetch(fetchedOf({ ...SNAP, belt }))), limit: null, fast: { state: 'unread' }, research: { state: 'none' } }
  const rows = paneParts(s, 80, 0).belt
  const line = rows.find(row => plain(row).includes('Test: getting ready'))
  assert.ok(line)
  assert.ok(!line.some(seg => seg.p))
  assert.ok(rows.find(row => plain(row).includes('Land: getting ready'))?.some(seg => seg.p))
  assert.match(tableText(s, 160), /landing 5m/)
})

test('/pulse refreshes all four card counts when the snapshot changes', async () => {
  let snap = SNAP
  const { state, fire } = await load({
    fetch: mode => mode === 'stamp' ? `stamps\tlocal\nbakery\t${snap === SNAP ? 1 : 2}\n` : `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify(snap)}\n`,
  })
  const counts = async (needs, building, queued, landed) => {
    const s = await state()
    const pane = paneParts(s, 56, 0)
    assert.ok(pane.top.map(plain).join('\n').includes(`${needs} NEEDS YOU`))
    assert.ok(tableText(s, 56).includes(`${building} on belt · ${queued} queued`))
    assert.ok(plain(pane.landed[0]).includes(`LANDED TODAY · ${landed}`))
  }
  await counts(0, 0, 0, 0)
  snap = {
    ...SNAP,
    needsYou: { waiting: [{ card: 'c1', issue: 1 }], blocked: [] },
    belt: [2, 3].map(issue => ({ card: `c${issue}`, issue, step: 'build' })),
    queue: { next: [4, 5, 6].map(issue => ({ issue })) },
    landed: [7, 8, 9, 10].map(issue => ({ card: `c${issue}`, issue })),
  }
  await fire(5000)
  await counts(1, 2, 3, 4)
})

test('a project beat rebuilt the Pulse board instead of updating only the age at draw time', async () => {
  const path = `${FEED}/units-feed.json`
  const feed = JSON.parse(feedOf({ live: true, readAt: T - 300000 }))
  const files = { [`${FEED}/.named`]: { text: '' }, [path]: { text: JSON.stringify(feed) } }
  const { $, state, fire, hook } = await load({ files, fetch: () => `${PATHS}host\t\tfeed\t0\n` })
  const before = await state()
  assert.match(tableText(before, 80), /Stale.*bakery.*5m/)
  // Only the feed clock can show whether the rewrite publishes a second board between minute polls.
  feed.stream.heardAt = new Date(T).toISOString()
  feed.stream.beats = { bakery: { readAt: feed.records[0].readAt, at: feed.stream.heardAt } }
  files[path] = { text: JSON.stringify(feed), at: T + 1 }
  await fire(1000)
  assert.equal(await state(), before)
  const run = hook('command.run', { command: 'pulse' })
  const { text } = await run($, { args: '' }, assert.fail)
  assert.match(text, /NEEDS YOU/)
  assert.doesNotMatch(text, /bakery snapshot is/)
  await flush()
})

test('/pulse replaces /units, prints the board and opens only the existing pane for pane on', async () => {
  const { $, commands, hook } = await load({
    fetch: mode => mode === 'stamp' ? 'stamps\tlocal\nbakery\t1\n' : `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify(SNAP)}\n`,
  })
  assert.deepEqual(commands, ['pulse'])
  const run = hook('command.run', { command: commands[0] })
  const pulse = async args => (await run($, { args }, assert.fail)).text
  const calls = []
  $.ui.open = async ({ id }) => { calls.push(['open', id]); return { isPlaced: false, reason: 'too narrow' } }
  $.ui.close = async ({ id }) => { calls.push(['close', id]) }
  assert.match(await pulse(''), /NEEDS YOU  nothing/)
  assert.match(await pulse('pane off'), /pulse pane: off for this session/)
  assert.match(await pulse('status'), /no view "status".*\/pulse or \/pulse pane on\|off/)
  assert.deepEqual(calls, [['close', 'units']])
  assert.match(await pulse('pane on'), /pulse pane: on for this session \(not drawn: too narrow\)/)
  assert.deepEqual(calls, [['close', 'units'], ['open', 'units']])
})

// The pane as drawn at 160 columns: every node, and the text of each.
const paneOf = async ({ $, hook }) => {
  $.ui.resolve = () => Object.fromEntries(['Box', 'Text', 'Button', 'Progress', 'Link', 'Image'].map(n => [n, n]))
  return nodes(await hook('ui.render', { component: 'Pane' })($, { surface: 'terminal', props: { bodyColumns: 160 } }, assert.fail))
}

// Bug it catches: when no project's snapshot read, or the host did not answer, the pane had no Actions tab, so the
// session's project lost its push block.
for (const [why, answer, note] of [
  ['every snapshot fails', 'foreman\tsession-1\t1\t\tsession-1\t1\t\tconveyor:up\nhost\tbox\tssh\t0\nbakery\tnull\noven\tnull\n', 'box gave no snapshot'],
  ['the host is unreachable', 'host\tbox\tssh\t255\n', 'box is unreachable'],
]) test(`the Actions tab keeps the push block of the session's project, not read, when ${why}`, async () => {
  const t = await load({ fetch: mode => (mode === 'stamp' ? 'stamps\tssh\n' : `${PATHS}${answer}`) })
  const press = async key => { await t.hook('ui.key', { component: 'Pane', key })(t.$, {}, () => undefined); await flush() }
  try {
    assert.deepEqual((await paneOf(t)).filter(n => n.type === 'Button').map(n => n.props.label), ['Actions'])
    await press('2')
    await press('4') // The key of a tab that is not drawn: the Actions tab stays.
    const pane = await paneOf(t), block = pane.find(n => n.props.key === 'PUSH AND TESTS · bakery')
    assert.ok(block, 'the session\'s project has no push block')
    assert.match(JSON.stringify(block), /landed, not pushed: not read.*full test suite.*not read/)
    assert.deepEqual(pane.filter(n => n.type === 'Button').map(n => n.props.label), ['Board'], 'a button to act with no snapshot')
    assert.ok(JSON.stringify(pane[0]).includes(note), 'the tab does not say why')
    if (answer.startsWith('foreman\t')) assert.match(JSON.stringify(pane[0]), /gave no snapshot.*Foreman listening.*PUSH AND TESTS/, 'Actions lost the Foreman line below the failure note')
  } finally { await press('1') }
})

test('a record the host file no longer names is not fetched fresh again at each check', async () => {
  // Bug: a record whose fresh snapshot did not come stayed in the fresh set after the host file dropped it, so every
  // short check fetched it again and read all the remaining snapshots.
  let stamps = 'stamps\tlocal\nbakery\t1\noven\t1\n'
  const { asked, fire } = await load({
    fetch: mode => (mode === 'stamp' ? stamps : `${PATHS}host\tbox\tlocal\t${mode.startsWith('fresh') ? 124 : 0}\n`),
  })
  assert.deepEqual([...asked].sort(), ['', 'stamp'], 'the opening fetch takes the stamps beside it')
  stamps = 'stamps\tlocal\nbakery\t1\noven\t2\n'
  await fire(5000)
  assert.equal(asked.at(-1), 'fresh oven', `a record that moved is fetched fresh: ${JSON.stringify(asked)}`)
  stamps = 'stamps\tlocal\nbakery\t1\n'
  const before = asked.length
  await fire(5000)
  assert.deepEqual(asked.slice(before), ['stamp'], 'the check fetched the removed record again')
})

test('a feed whose stream comes back during the fetch gives the board its test map', async () => {
  // Bug: the poll built the board from the down feed read before the fetch, while the fetch read the newer live feed
  // that carries the map and so printed no testmap line: the board showed no map until the feed was drawn again.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, map: MAP2 }) }
      return `${PATHS}maprec\t${MAIN}\nmaphost\t\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2)
})

test('a feed whose stream goes down during the fetch keeps the map of the live feed the fetch read', async () => {
  // Bug: the fetch read the live feed, which carries the map, and printed no testmap line; the board was then built
  // from the second read, a down feed, which gives no map, so the opening poll showed none.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: true, map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      files[`${FEED}/units-feed.json`] = { text: feedOf({ live: false, map: MAP1 }) }
      return `${PATHS}maprec\t${MAIN}\nmaphost\t\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP1)
})

test("the plugin's map fetch that reaches no machine keeps the older fetch's note on the hidden map", async () => {
  // Bug: map mode exits 0 with its paths line alone when ssh fails; its empty maprec cleared the older fetch's, so
  // the board had no map and no OLD_MAP_FETCH note to say why.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: true, ssh: 'owner@oven', map: MAP1 }) } }
  const { asked, state } = await load({
    files,
    fetch: mode => (mode.startsWith('map') ? PATHS : mode.startsWith('feed') ? `${PATHS}maprec\t${MAIN}\nhost\t\tfeed\t0\n` : null),
  })
  assert.ok(asked.some(m => m.startsWith('map')), `map mode was not asked: ${JSON.stringify(asked)}`)
  const st = await state()
  assert.ok(st.notes.includes(OLD_MAP_FETCH), `no note on the hidden map: ${JSON.stringify(st.notes)}`)
})

test("a stream that comes back while the plugin's map fetch reaches no machine shows no map under the note that hides it", async () => {
  // Bug: the older fetch read the down stream and printed its map; the map fetch lost ssh, and the stream came back
  // before the second feed read. The board said OLD_MAP_FETCH with a null map, but the poll put the fetch's map under it.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@oven', map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (mode.startsWith('map')) {
        files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@oven', map: MAP2 }) }
        return PATHS
      }
      return mode.startsWith('feed') ? `${PATHS}testmap\t${JSON.stringify(MAP1)}\nmaprec\t${MAIN}\nhost\t\tfeed\t0\n` : null
    },
  })
  const st = await state()
  assert.ok(st.notes.includes(OLD_MAP_FETCH), `no note on the hidden map: ${JSON.stringify(st.notes)}`)
  assert.equal(st.testMap, null, `a map is shown under the note that hides it: ${JSON.stringify(st.testMap)}`)
})

test('after an older fetch printed its own map, a stream that comes back shows its newer map', async () => {
  // Bug: an older fetch's testmap line kept the plugin's map fetch from running, so no machine was known for the map
  // (mapHost null) and the feed's newer map was refused, with OLD_MAP_FETCH, until the next poll.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  const { state, fire } = await load({
    files,
    fetch: mode => mode.startsWith('map') ? `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP1)}\n`
      : mode.startsWith('feed') ? `${PATHS}testmap\t${JSON.stringify(MAP1)}\nmaprec\t${MAIN}\nhost\t\tfeed\t0\n` : null,
  })
  assert.deepEqual((await state()).testMap, MAP1)
  files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: MAP2, readAt: T + 1, clocked: true }), at: T + 1 }
  await fire(1000)
  const st = await state()
  assert.deepEqual(st.testMap, MAP2, `the stream's map was refused: ${JSON.stringify(st.notes)}`)
  assert.ok(!st.notes.includes(OLD_MAP_FETCH))
})

test("a stream that comes back before the plugin's map fetch shows the map that fetch read, not the older fetch's", async () => {
  // Bug: the older fetch read the down stream and printed its old map, which was kept over the newer map the plugin's
  // map fetch gives for the machine it names.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (mode.startsWith('map')) return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP2)}\n`
      if (!mode.startsWith('feed')) return null
      files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: MAP2 }) }
      return `${PATHS}testmap\t${JSON.stringify(MAP1)}\nmaprec\t${MAIN}\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2)
})

test("an older Board's ssh feed whose kept snapshot it dates after the fetch leaves the fetch's newer map", async () => {
  // Bug (E1): an older Board dates readAt by the host's clock with no correction; with that host's clock ahead, a kept
  // 1-of-4 snapshot the stream printed on reconnect was dated after the fetch that read 3 of 4, and Pulse put the
  // older map over the fetch's. Only a Board that says its readAt is on its own clock (clocked) is believed.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: MAP1, readAt: T + 10_000 }) }
      return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP2)}\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2)
})

test("a stream that comes back after the plugin's map fetch shows its newer map, not the fetches' older one", async () => {
  // Bug: both fetches read the down stream and printed its old map; the collector then published a newer map of the
  // same machine before the poll read the feed again, and the poll put the fetch's older map over the feed's.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (mode.startsWith('map')) {
        files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: MAP2, readAt: T + 1, clocked: true }) }
        return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP1)}\n`
      }
      return mode.startsWith('feed') ? `${PATHS}testmap\t${JSON.stringify(MAP1)}\nmaprec\t${MAIN}\nhost\t\tfeed\t0\n` : null
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2)
})

test("a stream that comes back on its kept snapshot during the fetch leaves the fetch's newer map", async () => {
  // Bug (E1): the fetch read 3 of 4 from `conveyor.sh testmap` while the stream was down; on reconnect the stream
  // published the kept snapshot (1 of 4, built a minute before the fetch) as live and not rebuilding, and the poll put
  // its older map over the fetch's.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, map: MAP1 }) } }
  const { state } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, map: MAP1, at: new Date(T - 60_000).toISOString().replace(/\.\d+Z$/, 'Z') }) }
      return `${PATHS}maprec\t${MAIN}\nmaphost\t\ntestmap\t${JSON.stringify(MAP2)}\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2)
})

test('a terminal holder shows its own listeners even in another Claude session', async () => {
  const mark = 'fm-codex-' + 'a'.repeat(32)
  const line = `foreman\t${mark}\t1\t-\t${mark}\t1\t\tconveyor:up limit:up alerts:up\tlistening\t\tClaude limit unavailable\n`
  const files = { [`${FEED}/.named`]: { text: '' } }
  const { fire, state } = await load({ files, fetch: mode => mode === 'foreman' ? line : `${PATHS}foremandir\t/fd\nhost\tbox\tlocal\t0\n` })
  await fire(1000)
  const row = (await state()).foreman
  assert.equal(row?.ok, true)
  assert.match(row.detail, /codex.*conveyor up, limit up, alerts up.*Claude limit unavailable/)
  assert.doesNotMatch(row.detail, /idle/)
})

test('a watcher the waiter gives up on redraws the Foreman row within the second', async () => {
  // Bug: the second's Foreman check watched session, waiter.pid and watchers.pid only; a give-up writes watchers.down
  // alone, so the row said the watcher listened until the minute's fetch.
  const files = { [`${FEED}/.named`]: { text: '' } }
  // The waiter of this session, live, with its watcher up until watchers.down is written.
  const line = () => `foreman\tsession-1\t1\t\tsession-1\t1\t\tconveyor:${Object.hasOwn(files, '/fd/watchers.down') ? 'down' : 'up'}\n`
  const { fire, state } = await load({ files, fetch: mode => (mode === 'foreman' ? line() : `${PATHS}foremandir\t/fd\nhost\tbox\tlocal\t0\n`) })
  await fire(1000)
  assert.equal((await state()).foreman?.ok, true, 'the row before the give-up does not say the Foreman listens')
  files['/fd/watchers.down'] = { text: 'conveyor\n' }
  await fire(1000)
  assert.equal((await state()).foreman?.why, 'watcher down: conveyor', 'the write of watchers.down did not redraw the Foreman row')
})

test('with the pane off a named key fetches its own project fresh, not the kept snapshot', async () => {
  // Bug: with the pane off no short check runs, so the key's fetch asked a plain snapshot, which can print the kept one
  // from before a resume and refuse an action that is now on the Actions tab. The Board's feed is fresh but its stream
  // down: that feed's board is the kept snapshot too, so the key must not take it (a fetch in feed mode). The kept
  // snapshot (feed, plain fetch) still reads the loop paused, before the resume; only a fresh fetch reads it running, so
  // Pause after current is sent only when the key's board is the fresh one.
  const kept = { ...SNAP, control: { mode: 'pause' } }, resumed = { ...SNAP, control: { mode: 'run' } }
  // As units-fetch.sh does, `fresh <repo>...` builds only the records it names fresh: a fresh fetch of another
  // project (`fresh oven`) still prints bakery's kept snapshot, so the key must name its own project.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false }).replace('"snap":{', '"snap":{"control":{"mode":"pause"},') },
    [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') } }
  const snapOf = mode => { const [m, ...repos] = mode.split(' '); return m === 'fresh' && repos.includes('bakery') ? resumed : kept }
  const { asked, toasts, hook, $ } = await load({ files, options: { pane: 'off', unitsPauseAfterCurrent: 'ctrl+x p' },
    fetch: mode => mode === 'stamp' ? 'stamps\tlocal\nbakery\t1\n' : mode.startsWith('act') ? 'paused after current\n'
      : `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify(snapOf(mode))}\n` })
  assert.deepEqual(asked, [], 'a session with the pane off fetched before a key')
  await hook('ui.key', { key: 'ctrl+x p' })($, {}, () => undefined)
  for (let i = 0; i < 5 && !toasts.length; i++) await flush()
  assert.ok(asked.includes('act bakery pause'), `Pause after current was not sent: fetches ${JSON.stringify(asked)}, toasts ${JSON.stringify(toasts)}`)
  assert.deepEqual(toasts.filter(t => t.includes('not on the Actions tab')), [], 'the key refused Pause after current')
})

test('with the pane off a named key fetches its own project fresh even while the live feed is up', async () => {
  // Bug: the key's fresh ask kept a live feed's board, which can still hold the snapshot from before the last action
  // (the feed had not published it yet): the key read the loop paused and refused Pause after current. With the pane
  // off no feed draw follows, so the fresh fetch's board is the one the key reads.
  const kept = { ...SNAP, control: { mode: 'pause' } }, resumed = { ...SNAP, control: { mode: 'run' } }
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: true }).replace('"snap":{', '"snap":{"control":{"mode":"pause"},') },
    [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') } }
  const snapOf = mode => { const [m, ...repos] = mode.split(' '); return m === 'fresh' && repos.includes('bakery') ? resumed : kept }
  const { asked, toasts, hook, $ } = await load({ files, options: { pane: 'off', unitsPauseAfterCurrent: 'ctrl+x p' },
    fetch: mode => mode === 'stamp' ? 'stamps\tlocal\nbakery\t1\n' : mode.startsWith('act') ? 'paused after current\n'
      : `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify(snapOf(mode))}\n` })
  await hook('ui.key', { key: 'ctrl+x p' })($, {}, () => undefined)
  for (let i = 0; i < 5 && !toasts.length; i++) await flush()
  assert.ok(asked.includes('fresh bakery'), `the key did not fetch its project fresh: ${JSON.stringify(asked)}`)
  assert.ok(asked.includes('act bakery pause'), `Pause after current was not sent: fetches ${JSON.stringify(asked)}, toasts ${JSON.stringify(toasts)}`)
})

test('with the pane off a named key after the host file renames the record fetches the new name fresh', async () => {
  // Bug: the key asked fresh for the name the last fetch gave (bakery); the host file had renamed the record to oven,
  // so the fetch built no fresh snapshot, printed oven's kept one (paused), and the key refused Pause after current.
  const kept = { ...SNAP, control: { mode: 'pause' } }, resumed = { ...SNAP, control: { mode: 'run' } }
  const files = { [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') } }
  let name = 'bakery'
  // As units-fetch.sh does: the paths line names the record by the host file's name now, and only a record `fresh`
  // names is built fresh.
  const snapOf = mode => { const [m, ...repos] = mode.split(' '); return m === 'fresh' && repos.includes(name) ? resumed : kept }
  const { asked, toasts, hook, $ } = await load({ files, options: { pane: 'off', unitsPauseAfterCurrent: 'ctrl+x p' },
    fetch: mode => mode === 'stamp' ? `stamps\tlocal\n${name}\t1\n` : mode.startsWith('act') ? 'paused after current\n'
      : `paths\t\t/home/u\t${name}\nhost\tbox\tlocal\t0\n${name}\t${JSON.stringify(snapOf(mode))}\n` })
  const press = async () => { toasts.length = 0; await hook('ui.key', { key: 'ctrl+x p' })($, {}, () => undefined); for (let i = 0; i < 5 && !toasts.length; i++) await flush() }
  await press()
  assert.ok(asked.includes('act bakery pause'), `the first press sent no Pause after current: ${JSON.stringify(asked)}`)
  name = 'oven'
  await press()
  assert.ok(asked.includes('act oven pause'), `Pause after current was not sent: fetches ${JSON.stringify(asked)}, toasts ${JSON.stringify(toasts)}`)
  assert.deepEqual(toasts.filter(t => t.includes('not on the Actions tab')), [], 'the key refused Pause after current')
})

test('after a newer feed shows the finished map, a later feed refresh with no testmap does not bring back the old progress map', async () => {
  // Bug (hfeed5eb9f577): a fetch while the SSH stream was down cached 3 of 4 in mapGot; after a newer feed showed the
  // finished map, SSH dropped again and a refresh printed maprec/maphost with no testmap, bringing back the stale 3 of 4.
  const DONE = { state: 'made', sources: 4, tests: 4, age: null }
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  let phase = 1
  const { state, fire } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      if (phase === 1) return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP2)}\nhost\t\tfeed\t0\n`
      return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2)
  // A newer live feed shows the finished map (drawn via feedTick, before the next poll).
  files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: DONE, readAt: T + 1, clocked: true }), at: T + 1 }
  await fire(1000)
  assert.deepEqual((await state())?.testMap, DONE)
  // Keep the refresh in feed mode with no map. A down stream now reads the host, which clears mapGot itself.
  phase = 2
  files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', readAt: T + 1, clocked: true }), at: T + 2 }
  await fire(60_000)
  assert.equal((await state())?.testMap, null, `stale progress map came back after finished feed: ${JSON.stringify((await state())?.testMap)}`)
})

test("when the plugin's map fetch reaches no machine under a down feed, the older fetch's unattributed map is not shown", async () => {
  // Bug (hf37a2b21c992): an older pinned fetch printed machine A's testmap and maprec with no maphost while machine B's
  // stream was down; when map mode failed to reach B, mapOfOwn kept A's testmap and showed it under B's down feed.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@box-b', map: MAP1 }) } }
  const { asked, state } = await load({
    files,
    fetch: mode => (mode.startsWith('map') ? PATHS
      : mode.startsWith('feed') ? `${PATHS}testmap\t${JSON.stringify(MAP2)}\nmaprec\t${MAIN}\nhost\t\tfeed\t0\n` : null),
  })
  assert.ok(asked.some(m => m.startsWith('map')), `map mode was not asked: ${JSON.stringify(asked)}`)
  assert.equal((await state())?.testMap, null, `older fetch's unattributed map stayed under down feed: ${JSON.stringify((await state())?.testMap)}`)
})

test("a clocked ssh feed's older kept snapshot with a skewed host clock leaves the fetch's map across a second refresh", async () => {
  // Bug (h2c1393c05429): no checked-in regression covered a clocked SSH feed with host clock skew (snapshotAt ahead,
  // Board-clocked readAt before the fetch) and a second refresh whose fetch skips testmap (keeping mapGot).
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  let polls = 0
  const { state, fire } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      polls++
      if (polls === 1) {
        files[`${FEED}/units-feed.json`] = {
          text: feedOf({ live: true, ssh: 'owner@lab', map: MAP1, at: new Date(T + 10_000).toISOString().replace(/\.\d+Z$/, 'Z'), readAt: T - 60_000, clocked: true }),
          at: T + 1,
        }
        return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP2)}\nhost\t\tfeed\t0\n`
      }
      // Second refresh sees the live feed with testMap and prints no testmap line.
      return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP2, 'first refresh did not keep fetched map over skewed kept snapshot')
  await fire(60_000)
  assert.equal(polls, 2, 'second refresh did not run')
  assert.deepEqual((await state())?.testMap, MAP2, 'second refresh with no testmap line did not keep fetched map')
})

test('an older fetch lacking capabilities fails closed for stamp checks and named actions', async () => {
  // Bug: without a capabilities subcommand, an older fetch falls through to a full fetch; /pulse must fail closed
  // instead of probing `stamp` in collect/checkTick or running `act` for a named key.
  const files = { [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') } }
  const { asked, toasts, fire, hook, $ } = await load({
    files,
    options: { pane: 'on', unitsPauseAfterCurrent: 'ctrl+x p' },
    caps: `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify({ ...SNAP, control: { mode: 'run' } })}\n`,
    fetch: mode => `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify({ ...SNAP, control: { mode: 'run' } })}\n`,
  })
  assert.ok(!asked.includes('stamp'), `opening fetch ran stamp without capability: ${JSON.stringify(asked)}`)
  await fire(5000)
  assert.ok(!asked.includes('stamp'), `checkTick ran stamp without capability: ${JSON.stringify(asked)}`)
  await hook('ui.key', { key: 'ctrl+x p' })($, {}, () => undefined)
  for (let i = 0; i < 5 && !toasts.length; i++) await flush()
  assert.ok(!asked.some(m => m.startsWith('act')), `named key ran act without capability: ${JSON.stringify(asked)}`)
  assert.ok(toasts.some(t => t.includes('has no act mode')), `missing refusal toast: ${JSON.stringify(toasts)}`)
})

test('an unreadable fetch fails closed for stamp checks without calling stamp', async () => {
  // Bug: if stat fails on the fetch script, capabilities cannot be keyed by (path, mtimeMs) and must not assume stamp.
  const { asked, fire } = await load({
    files: { [`${MAIN}/.conveyor/project.json`]: { text: '{}' }, [FETCH]: null },
    caps: () => { throw new Error('capabilities must not run when stat fails') },
    fetch: () => `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify(SNAP)}\n`,
  })
  assert.ok(!asked.includes('stamp'), `opening fetch ran stamp when stat failed: ${JSON.stringify(asked)}`)
  await fire(5000)
  assert.ok(!asked.includes('stamp'), `checkTick ran stamp when stat failed: ${JSON.stringify(asked)}`)
})

test('capabilities are cached per (fetch path, mtimeMs) and re-queried when mtimeMs changes', async () => {
  // Bug: polling without caching would spawn a subprocess on every check; ignoring mtimeMs would keep stale caps after an upgrade.
  const files = { [FETCH]: { text: '', at: T + 10_000 } }
  let calls = 0, capsLine = 'capabilities\t\n'
  const { asked, fire } = await load({
    files,
    caps: () => { calls++; return { exitCode: 0, stdout: capsLine } },
    fetch: mode => (mode === 'stamp' ? 'stamps\tlocal\nbakery\t1\n' : `${PATHS}host\tbox\tlocal\t0\nbakery\t${JSON.stringify(SNAP)}\n`),
  })
  assert.equal(calls, 1)
  assert.ok(!asked.includes('stamp'))
  await fire(5000)
  assert.equal(calls, 1, 'same (fetch path, mtimeMs) re-queried capabilities')
  files[FETCH].at = T + 11_000
  capsLine = 'capabilities\tact\t--from\tfile\tstamp\n'
  await fire(5000)
  assert.equal(calls, 2, 'changed mtimeMs did not re-query capabilities')
  assert.ok(asked.includes('stamp'), 'updated capabilities did not enable stamp')
})

const headState = raw => ({ now: T, ...boardOf(parseFetch(raw)), limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
const bandLines = (s, w) => {
  const rows = paneParts(s, w, 0).top
  const a = rows.findIndex(l => /^─+$/.test(plain(l)))
  const b = rows.findIndex((l, i) => i > a && /^─+$/.test(plain(l)))
  return rows.slice(a + 1, b)
}

test('the count band shows TO MERGE bold between WAITING and NEEDS YOU and wraps whole counts at 90, 46 and 24 columns', () => {
  // Bug: paneBoard() passed only 4 counts, dropping prWait when BUILD MATRIX hid it under 51 columns; countBand()
  // also sliced into 2+2 lines, which would cut off the fifth count or misplace it.
  const belt = [1, 2, 3].map(issue => ({ card: `c${issue}`, issue, step: 'build' }))
  const s = headState(fetchedOf({ ...SNAP, belt, health: { loop: true, building: 3, builderCap: 4, landingPr: { number: 4541, merged: null, cards: 35, carried: [] } } }))
  const wide = bandLines(s, 90)
  assert.deepEqual(wide.map(plain), ['3 ON BELT · 0 READY · 0 WAITING · 35 TO MERGE · 0 NEEDS YOU'])
  assert.equal(wide[0].find(seg => seg.t === '35 TO MERGE')?.b, true)
  for (const w of [46, 24]) {
    const lines = bandLines(s, w).map(plain)
    assert.ok(lines.every(l => cols(l) <= w), `width ${w} overflowed: ${JSON.stringify(lines)}`)
    assert.deepEqual(lines.flatMap(l => l.split(' · ')), ['3 ON BELT', '0 READY', '0 WAITING', '35 TO MERGE', '0 NEEDS YOU'])
  }
  assert.deepEqual(bandLines(s, 46).map(plain), ['3 ON BELT · 0 READY · 0 WAITING · 35 TO MERGE', '0 NEEDS YOU'])
  assert.deepEqual(bandLines(s, 24).map(plain), ['3 ON BELT · 0 READY', '0 WAITING · 35 TO MERGE', '0 NEEDS YOU'])
})

test('the count band shows TO MERGE when the belt is empty or the loop is paused or stopped', () => {
  // Bug: gating TO MERGE on belt cards or a running loop would hide cards waiting in an open landing PR.
  const pr = { number: 4541, merged: null, cards: 35, carried: [] }
  const empty = headState(fetchedOf({ ...SNAP, health: { loop: true, landingPr: pr } }))
  const paused = headState(fetchedOf({ ...SNAP, control: { mode: 'pause' }, health: { loop: false, landingPr: pr } }))
  const stopped = headState(fetchedOf({ ...SNAP, control: { mode: 'stop' }, health: { loop: false, landingPr: pr } }))
  for (const [label, s] of [['empty', empty], ['paused', paused], ['stopped', stopped]]) {
    assert.ok(bandLines(s, 90).map(plain).join('\n').includes('35 TO MERGE'), `${label} hid TO MERGE`)
  }
})

test('the count band sums TO MERGE across projects', () => {
  // Bug: reading only the first loop's prWait would undercount cards waiting across multiple projects.
  const a = { ...SNAP, health: { loop: true, landingPr: { number: 10, merged: null, cards: 3, carried: [] } } }
  const b = { ...SNAP, health: { loop: true, landingPr: { number: 20, merged: null, cards: 4, carried: [] } } }
  const s = headState(`paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify(a)}\noven\t${JSON.stringify(b)}\n`)
  assert.deepEqual(bandLines(s, 90).map(plain), ['0 ON BELT · 0 READY · 0 WAITING · 7 TO MERGE · 0 NEEDS YOU'])
})

test('the count band omits TO MERGE when no landing PR is open or its count is 0 and keeps the 2+2 wrap', () => {
  // Bug: showing `0 TO MERGE` or changing the 4-count wrap would alter the band when nothing waits for merge.
  const none = headState(fetchedOf({ ...SNAP, health: { loop: true, landingPr: null } }))
  const zero = headState(fetchedOf({ ...SNAP, health: { loop: true, landingPr: { number: 10, merged: null, cards: 0, carried: [] } } }))
  const merged = headState(fetchedOf({ ...SNAP, health: { loop: true, landingPr: { number: 10, merged: new Date(T).toISOString(), cards: 5, carried: [] } } }))
  for (const s of [none, zero, merged]) {
    const line = bandLines(s, 90).map(plain).join('\n')
    assert.equal(line, '0 ON BELT · 0 READY · 0 WAITING · 0 NEEDS YOU')
    assert.deepEqual(bandLines(s, 31).map(plain), ['0 ON BELT · 0 READY', '0 WAITING · 0 NEEDS YOU'])
  }
})

test('the 1s tick expires a finished GitHub Actions run when reading directly from the host (no feedDir)', async () => {
  // Bug caught (E23): feedTick returned early on !feedDir (no local Board service / units-feed-dir.sh exits 4),
  // leaving an expired GitHub Actions suite visible on an empty belt until another redraw.
  const { read } = await import('claude-code')
  const sha = 'a3f9c21000000000000000000000000000000001'
  const snap = {
    ...SNAP,
    belt: [],
    suites: [{
      kind: 'release', step: 'release-prep', version: '2.2.0', sha,
      since: new Date(T - 700_000).toISOString(), ended: new Date(T - 599_000).toISOString(),
      suiteResult: 'passed', state: 'passed',
      machine: { kind: 'actions', run: 5554, url: 'https://github.com/example/app/actions/runs/5554', machines: 2, done: 2, running: 0, failed: 0 },
    }],
  }
  const { $, fire } = await load({ files: {}, fetch: () => fetchedOf(snap) })
  let clock = T
  $.clock.now = async () => clock
  const nowAtom = { key: 'now', init: 0 }
  clock = T + 999
  await fire(1000)
  assert.equal(await read($, nowAtom), 0, 'clockNow must stay quiet at 599.999s')
  clock = T + 1000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 1000, 'clockNow must advance at 600s without feedDir')
  clock = T + 2000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 1000, 'clockNow must stay quiet after expiry')
})

test('the 1s tick advances clockNow for an active GitHub Actions run on an empty belt with no feedDir', async () => {
  // Bug caught: advanceClock only ticked for belt cards with live.lastOutputAt or expired runs, so an active
  // GitHub Actions suite/deploy/job clock froze when the belt was empty or when reading directly from the host.
  const { read } = await import('claude-code')
  const sha = 'a3f9c21000000000000000000000000000000001'
  const snap = {
    ...SNAP,
    belt: [],
    suites: [{
      kind: 'release', version: '2.3.0', sha,
      since: new Date(T - 60_000).toISOString(), ended: null, state: 'running',
      machine: { kind: 'actions', run: 5555, url: 'https://github.com/example/app/actions/runs/5555', machines: 4, done: 1, running: 3, failed: 0 },
    }],
  }
  const { $, fire } = await load({ files: {}, fetch: () => fetchedOf(snap) })
  let clock = T
  $.clock.now = async () => clock
  const nowAtom = { key: 'now', init: 0 }
  clock = T + 1000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 1000, 'clockNow must advance for an active suite on an empty belt')
  clock = T + 2000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 2000, 'clockNow must continue ticking while the run stays active')
})

test('the 1s tick advances clockNow for a recently completed card check ago clock on an empty belt until 600s expiry', async () => {
  // Bug caught (E6): a completed card-check from githubjobs.py has endedAt and no startedAt, so its `ago` clock
  // froze between refreshes on an empty belt when hasActiveGithubRun only checked active runs with startedAt.
  const { read } = await import('claude-code')
  const sha = 'a3f9c21000000000000000000000000000000001'
  const snap = {
    ...SNAP,
    belt: [],
    health: {
      ...SNAP.health,
      githubJobs: {
        jobs: [],
        probe: null,
        cardChecks: [{ card: 'c-done', issue: 99, result: 'pass', time: new Date(T - 598_000).toISOString(), unresolved: false, workflow: 'ci.yml', sha }],
      },
    },
  }
  const { $, fire } = await load({ files: {}, fetch: () => fetchedOf(snap) })
  let clock = T
  $.clock.now = async () => clock
  const nowAtom = { key: 'now', init: 0 }
  clock = T + 1000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 1000, 'clockNow must tick at 599s for completed card check ago clock')
  clock = T + 2000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 2000, 'clockNow must advance at 600s expiry')
  clock = T + 3000
  await fire(1000)
  assert.equal(await read($, nowAtom), T + 2000, 'clockNow must stay quiet after card check expires')
})
