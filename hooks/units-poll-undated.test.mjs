// SPDX-License-Identifier: Apache-2.0
// /units's polls (hooks/units.tsx) on a build machine's feed whose snapshot the Board does not date on its own clock
// (an older Board, with no clocked).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { FEED, MAIN, PATHS, T, feedOf, load } from './units-poll.helpers.mjs'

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
