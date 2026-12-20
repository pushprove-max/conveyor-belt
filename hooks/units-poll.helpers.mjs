// SPDX-License-Identifier: Apache-2.0
// /pulse's polls (hooks/units.tsx) against a fake engine, for a poll test: each fetch, stamp and feed file is the
// test's, and a case waits only on the event loop (flush: every promise the mod chains on the fake's answers has run).
// Each load is its own copy of the mod, as its module state (stamps, the feed, mapRec) is the case's.
import assert from 'node:assert/strict'
import './test-units-load.mjs'

const { read } = await import('claude-code')

export const ROOT = '/plugin', MAIN = '/w/bakery', FEED = '/board', FETCH = `${ROOT}/hooks/units-fetch.sh`
export const T = Date.UTC(2026, 11, 8, 12, 0, 0)
export const SNAP = {
  time: new Date(T).toISOString(), day: new Date(T).toISOString().slice(0, 10), needsYou: { waiting: [], blocked: [] }, belt: [],
  queue: { next: [] }, landed: [], health: {}, cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
export const PATHS = 'paths\t\t/home/u\tbakery\n'
// The feed file of one record of MAIN. at: its snapshotAt; readAt: when the Board dates its begin (ms); clocked: the
// Board says that date is on its own clock (a current Board's ssh feed).
export const feedOf = ({ live, ssh = '', map, at, readAt, clocked }) => JSON.stringify({ host: 'box', local: !ssh, ssh, stream: { live, heardAt: null },
  records: [{ repo: 'bakery', main: MAIN, snap: { ...SNAP, ...(map ? { testMap: map } : {}), ...(at ? { snapshotAt: at } : {}) },
    ...(readAt ? { readAt: new Date(readAt).toISOString() } : {}), ...(clocked ? { clocked: true } : {}) }] })
export const flush = () => new Promise(r => setImmediate(r))

// A loaded mod and its fake engine. fetch(mode): the fetch's answer to one mode (the argument list after the script), a
// string, or null for a failed run; each call is kept in `asked`. files: path -> { text, at }.
let loads = 0
export const load = async ({ options = { pane: 'on' }, fetch, files = {}, caps = 'capabilities\tact\t--from\tfile\tstamp\n' }) => {
  const { register } = await import(`./units.tsx?helpers=${++loads}`)
  const asked = [], clocks = [], toasts = [], commands = []
  const has = p => Object.hasOwn(files, p) && files[p] != null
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
        if (argv[1] === '-c') {
          if (argv[3] === 'units-caps') {
            assert.equal(argv[4], FETCH, `the mod ran ${JSON.stringify(argv)}`)
            if (caps === null) return { exitCode: 1, stdout: '' }
            if (typeof caps === 'function') return caps(argv)
            return { exitCode: 0, stdout: caps }
          }
          return argv[3] === 'units-feed' && has(`${FEED}/.named`) ? { exitCode: 0, stdout: `${FEED}\n` } : { exitCode: 4, stdout: '' }
        }
        assert.equal(argv[1], FETCH, `the mod ran ${JSON.stringify(argv)}`)
        const mode = argv.slice(2).join(' ')
        asked.push(mode)
        const out = await fetch(mode)
        return out === null ? { exitCode: 1, stdout: '' } : { exitCode: 0, stdout: out }
      },
    },
    command: { register: async command => { commands.push(command.name) } },
    ui: { open: async () => ({}), close: async () => undefined, log: () => undefined, toast: t => { toasts.push(t) }, scroll: async () => undefined },
  }
  files[`${MAIN}/.conveyor/project.json`] ??= { text: '{}' }
  if (!Object.hasOwn(files, FETCH)) files[FETCH] = { text: '', at: T + loads }
  const hooks = []
  const on = (event, a, b) => { hooks.push({ event, filter: b ? a : {}, fn: b ?? a }); return { catch: () => undefined } }
  register(on, options)
  const hook = (event, filter = {}) => hooks.find(h => h.event === event && Object.entries(filter).every(([k, v]) => h.filter[k] === v)).fn
  // The AbovePrompt render begins the load, as a redraw does.
  await hook('ui.render', { component: 'AbovePrompt' })($, {}, () => undefined)
  await flush()
  const every = ms => clocks.filter(c => c.ms === ms && !c.off).at(-1).fn
  const state = () => read($, { key: 'state', init: null })
  return { $, asked, toasts, files, every, state, hook, commands, flush, fire: async ms => { every(ms)(); await flush() } }
}
