// SPDX-License-Identifier: Apache-2.0
// /pulse and its polls (hooks/units.tsx) against a fake engine: each fetch, stamp and feed file is the test's, and a case
// waits only on the event loop (flush: every promise the mod chains on the fake's answers has run). Each case loads
// its own copy of the mod, as its module state (stamps, the feed, mapRec) is the case's.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import './test-units-load.mjs'

const { read } = await import('claude-code')
const { OLD_MAP_FETCH, paneParts, tableText } = await import('./sources.ts')
const { plain } = await import('./elements.ts')

const ROOT = '/plugin', MAIN = '/w/bakery', FEED = '/board', FETCH = `${ROOT}/hooks/units-fetch.sh`
const T = Date.UTC(2026, 11, 8, 12, 0, 0)
const SNAP = {
  time: new Date(T).toISOString(), day: new Date(T).toISOString().slice(0, 10), needsYou: { waiting: [], blocked: [] }, belt: [],
  queue: { next: [] }, landed: [], health: {}, cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
const MAP1 = { state: 'running', done: 1, of: 4, started: null }
const MAP2 = { state: 'running', done: 3, of: 4, started: null }
// at: the record's snapshotAt, when its build began (none: a snapshot that does not say). readAt: when the Board dates
// its begin (ms), clocked: the Board says that date is on its own clock (a current Board's ssh feed).
const feedOf = ({ live, ssh = '', map, at, readAt, clocked }) => JSON.stringify({ host: 'box', local: !ssh, ssh, stream: { live, heardAt: null },
  records: [{ repo: 'bakery', main: MAIN, snap: { ...SNAP, ...(map ? { testMap: map } : {}), ...(at ? { snapshotAt: at } : {}) },
    ...(readAt ? { readAt: new Date(readAt).toISOString() } : {}), ...(clocked ? { clocked: true } : {}) }] })
const flush = () => new Promise(r => setImmediate(r))
const PATHS = 'paths\t\t/home/u\tbakery\n'

// A loaded mod and its fake engine. fetch(mode): the fetch's answer to one mode (the argument list after the script), a
// string, or null for a failed run; each call is kept in `asked`. files: path -> { text, at }.
let loads = 0
const load = async ({ options = { pane: 'on' }, fetch, files = {} }) => {
  const { register } = await import(`./units.tsx?case=${++loads}`)
  const asked = [], clocks = [], toasts = [], commands = []
  const has = p => Object.hasOwn(files, p)
  const $ = {
    plugin: { root: ROOT },
    session: { root: async () => MAIN, id: async () => 'session-1' },
    env: { get: async () => undefined },
    clock: { now: async () => T, every: (ms, fn) => { const c = { ms, fn, cancel: () => { c.off = true } }; clocks.push(c); return c } },
    fs: {
      stat: async p => { if (!has(p)) throw new Error(`no ${p}`); return { mtimeMs: files[p].at ?? T, size: files[p].text.length } },
      read: async p => { if (!has(p)) throw new Error(`no ${p}`); return files[p].text },
      list: async () => [],
    },
    process: {
      run: async argv => {
        if (argv[0] === 'git') return { exitCode: 0, stdout: `${MAIN}/.git\n${MAIN}/.git\n${MAIN}\n` }
        if (argv[1] === '-c') return argv[3] === 'units-feed' && has(`${FEED}/.named`) ? { exitCode: 0, stdout: `${FEED}\n` } : { exitCode: 4, stdout: '' }
        assert.equal(argv[1], FETCH, `the mod ran ${JSON.stringify(argv)}`)
        const mode = argv.slice(2).join(' ')
        asked.push(mode)
        const out = fetch(mode)
        return out === null ? { exitCode: 1, stdout: '' } : { exitCode: 0, stdout: out }
      },
    },
    command: { register: async command => { commands.push(command.name) } },
    ui: { open: async () => ({}), close: async () => undefined, log: () => undefined, toast: t => { toasts.push(t) }, scroll: async () => undefined },
  }
  files[`${MAIN}/.conveyor/project.json`] ??= { text: '{}' }
  files[FETCH] ??= { text: 'if [ "$mode" = stamp ]; then' }
  const hooks = []
  const on = (event, a, b) => { hooks.push({ event, filter: b ? a : {}, fn: b ?? a }); return { catch: () => undefined } }
  register(on, options)
  const hook = (event, filter = {}) => hooks.find(h => h.event === event && Object.entries(filter).every(([k, v]) => h.filter[k] === v)).fn
  // The AbovePrompt render begins the load, as a redraw does.
  await hook('ui.render', { component: 'AbovePrompt' })($, {}, () => undefined)
  await flush()
  const every = ms => clocks.filter(c => c.ms === ms && !c.off).at(-1).fn
  const state = () => read($, { key: 'state', init: null })
  return { $, asked, toasts, files, every, state, hook, commands, fire: async ms => { every(ms)(); await flush() } }
}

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
  // 1-of-4 snapshot the stream printed on reconnect was dated after the fetch that read 3 of 4, and /units put the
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
    [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') },
    [FETCH]: { text: 'if [ "$mode" = stamp ]; then\nif [ "$mode" = act ]; then' } }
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
    [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') },
    [FETCH]: { text: 'if [ "$mode" = stamp ]; then\nif [ "$mode" = act ]; then' } }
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
  const files = { [`${ROOT}/.claude/dashboard/actions.json`]: { text: readFileSync(new URL('../.claude/dashboard/actions.json', import.meta.url), 'utf8') },
    [FETCH]: { text: 'if [ "$mode" = stamp ]; then\nif [ "$mode" = act ]; then' } }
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
