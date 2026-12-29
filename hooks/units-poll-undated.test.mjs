// SPDX-License-Identifier: Apache-2.0
// Pulse's polls (hooks/units.tsx) on a build machine's feed: undated snapshots (an older Board with no clocked) and
// clearing cached fetched maps when collect() or poll() publishes a newer feed map.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { FEED, MAIN, PATHS, SNAP, T, feedOf, load } from './units-poll.helpers.mjs'

const MAP1 = { state: 'running', done: 1, of: 4, started: null }
const MAP2 = { state: 'running', done: 3, of: 4, started: null }
const DONE = { state: 'made', sources: 4, tests: 4, age: null }

test('with an older Board and a fetch older than clocked, a stream that comes back shows the finished map', async () => {
  // Bug: the fetch read 3 of 4 while the stream was down; once the stream was live with the finished map, that fetch
  // printed maphost and skipped its read, the older Board sent no clocked, so boardOfFeed refused the feed's map and
  // the 3 of 4 the earlier poll read stayed on every poll. Map mode now reads the map for it.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  let skipped = false
  const { asked, state, fire } = await load({
    files,
    fetch: mode => mode.startsWith('map') ? `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(DONE)}\n`
      : mode.startsWith('feed') ? `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\n${skipped ? '' : `testmap\t${JSON.stringify(MAP2)}\n`}host\t\tfeed\t0\n` : null,
  })
  assert.deepEqual((await state()).testMap, MAP2)
  files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: DONE, readAt: T + 1 }), at: T + 1 }
  skipped = true
  // The next poll (POLL_MS), not the feed's draw: the poll's fetch is the one that skips its read.
  await fire(60_000)
  assert.ok(asked.some(m => m.startsWith('map')), `map mode was not asked: ${JSON.stringify(asked)}`)
  assert.deepEqual((await state()).testMap, DONE, "the earlier poll's 3 of 4 stayed over the finished map")
})

test('when collect reads a newer feed map during the fetch, a later feed refresh does not bring back the fetched map', async () => {
  // Bug (hfeed5eb9f577): when the feed recovered with the finished map while a down-stream fetch ran, collect() itself
  // published the finished map (drawFeed never ran); without clearing mapGot in collect(), the next feed
  // refresh with no testmap line brought back the older fetched 3-of-4 map.
  const files = { [`${FEED}/.named`]: { text: '' }, [`${FEED}/units-feed.json`]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }) } }
  let phase = 1
  const { state, fire } = await load({
    files,
    fetch: mode => {
      if (!mode.startsWith('feed')) return null
      if (phase === 1) {
        files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', map: DONE, readAt: T + 1, clocked: true }), at: T + 1 }
        return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP2)}\nhost\t\tfeed\t0\n`
      }
      return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, DONE)
  phase = 2
  files[`${FEED}/units-feed.json`] = { text: feedOf({ live: true, ssh: 'owner@lab', readAt: T + 1, clocked: true }), at: T + 2 }
  await fire(60_000)
  assert.equal((await state())?.testMap, null, `stale progress map came back after collect() showed finished feed: ${JSON.stringify((await state())?.testMap)}`)
})

test('when drawFeed shows a newer map while a slow fetch is in flight, poll clears the fetched map it overwrote', async () => {
  // Bug (hfeed5eb9f577): drawFeed ran while a down-stream fetch was in flight and showed the finished map; when that
  // older fetch then finished, collect re-stored MAP2 in mapGot while poll published fb (DONE).
  // Without clearing mapGot in poll(), the next feed refresh brought MAP2 back.
  const feedPath = `${FEED}/units-feed.json`
  const files = { [`${FEED}/.named`]: { text: '' }, [feedPath]: { text: feedOf({ live: false, ssh: 'owner@lab', map: MAP1 }), at: T } }
  let phase = 1, resolveFetch
  const { state, fire, flush } = await load({
    files,
    fetch: mode => {
      if (phase === 2 && mode === '') return new Promise(r => { resolveFetch = r })
      if (!mode.startsWith('feed')) return null
      if (phase === 1) return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP1)}\nhost\t\tfeed\t0\n`
      return `${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\nhost\t\tfeed\t0\n`
    },
  })
  assert.deepEqual((await state())?.testMap, MAP1)
  // Start poll 2 while stream is still down; its fetch stays pending.
  phase = 2
  await fire(60_000)
  assert.equal(typeof resolveFetch, 'function', 'poll 2 fetch did not start')
  // While poll 2's fetch is in flight, the stream recovers and drawFeed shows DONE.
  files[feedPath] = { text: feedOf({ live: true, ssh: 'owner@lab', map: DONE, readAt: T + 1, clocked: true }), at: T + 1 }
  await fire(1000)
  assert.deepEqual((await state())?.testMap, DONE)
  // The host answers after the stream recovered. Its older map must not replace DONE.
  resolveFetch(`${PATHS}maprec\t${MAIN}\nmaphost\towner@lab\ntestmap\t${JSON.stringify(MAP2)}\nhost\tbox\tssh\t0\nbakery\t${JSON.stringify(SNAP)}\n`)
  await flush()
  assert.deepEqual((await state())?.testMap, DONE)
  // Keep poll 3 in feed mode without a map. A host poll would clear mapGot itself.
  phase = 3
  files[feedPath] = { text: feedOf({ live: true, ssh: 'owner@lab', readAt: T + 1, clocked: true }), at: T + 2 }
  await fire(60_000)
  assert.equal((await state())?.testMap, null, `stale progress map came back after poll() kept newer feedBoard: ${JSON.stringify((await state())?.testMap)}`)
})
