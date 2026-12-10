// SPDX-License-Identifier: Apache-2.0
// The /units Actions tab's rows and the Desktop right-click menu (hooks/units-actions.tsx), drawn by direct calls of
// actionsEl and menuEl against a fake engine. Each case loads its own copy of the module (its own menu read and
// actions.json read) and restores the presses atom it changed.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { fileURLToPath } from 'node:url'
import './units-load.helpers.mjs'

const { read, update } = await import('claude-code')
const { boardOf, parseFetch } = await import('./sources.ts')
const { cols } = await import('./elements.ts')

const ROOT = fileURLToPath(new URL('..', import.meta.url))
const NOW = Date.UTC(2026, 11, 8, 12, 0, 0)
const SNAP = {
  time: new Date(NOW).toISOString(), day: '2026-12-08', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [],
  health: {}, cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
const snapOf = extra => boardOf(parseFetch(`paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify({ ...SNAP, ...extra })}\n`)).snap
const flush = () => new Promise(r => setImmediate(r))
// Every node of a drawn tree (globalThis.h's nodes), depth first.
const nodes = el => (el && typeof el === 'object' ? (Array.isArray(el) ? el.flatMap(nodes) : [el, ...(el.children ?? []).flatMap(nodes)]) : [])
const buttonsOf = el => nodes(el).filter(n => n.type === 'Button')
// The fetch script the press runs: it has an act mode; acts: each act's argument list, as the fake runs it.
const FETCH = '/w/units-fetch.sh'
const fakeEngine = (acts, onAct = () => undefined) => {
  let t = NOW
  const toasts = []
  const $ = {
    plugin: { root: ROOT },
    clock: { now: async () => (t += 10), after: () => undefined },
    fs: { read: async f => (f === FETCH ? 'if [ "$mode" = act ]' : (await import('node:fs/promises')).readFile(f, 'utf8')) },
    process: { run: async argv => { acts.push(argv.slice(2)); onAct(argv); return { exitCode: 0, stdout: 'done\n', stderr: '' } } },
    ui: { toast: async s => { toasts.push(s) } },
  }
  return { $, toasts }
}
const ctx = { main: '/w/bookstore', fetch: async () => FETCH }
const keep = async fn => {
  const { presses } = await import('./units-actions.tsx')
  const before = await read(null, presses)
  try { await fn() } finally { await update(null, presses, () => before) }
}

// A blocked card's row at W columns after one press of its Retry: the button line under the card holds Retry, Hold and
// Close (docs/units.md: a blocked card's buttons go together on the next line), and what the second press does is said
// under the row. ask: the text the armed Retry starts with at W.
const retryPressedFits = (W, tag, ask) => keep(async () => {
  const { actionsEl } = await import(`./units-actions.tsx?case=${tag}`)
  const snap = snapOf({ needsYou: { waiting: [], blocked: [{ card: 'c2-3850', issue: 3850, title: 'Logo upload', reason: 'review 3 was NO-GO.', since: SNAP.time }] } })
  const { $ } = fakeEngine([])
  const ui = { Box: 'Box', Text: 'Text', Button: 'Button' }
  const rowOf = async () => nodes(await actionsEl($, ui, snap, NOW, W, ctx)).find(n => n.type === 'Box' && n.props.key === 'need:bookstore/c2-3850')
  const retry = buttonsOf(await rowOf()).find(b => b.props.label === 'Retry')
  assert.ok(retry, 'the blocked card has no Retry button')
  retry.props.onPress()
  await flush()
  const row = await rowOf()
  const lines = row.children.filter(n => n?.type === 'Box' && /^line\d+$/.test(n.props.key))
  const labels = lines.map(l => buttonsOf(l).map(b => b.props.label))
  assert.equal(labels.length, 2, `at ${W} columns the row drew ${labels.length} lines: ${JSON.stringify(labels)}`)
  assert.deepEqual(labels[1].length, 3, `the buttons under the card are not together: ${JSON.stringify(labels)}`)
  assert.ok(labels[1][0].startsWith(ask), `Retry does not ask for its second press: ${labels[1][0]}`)
  // The indent, each `[ label ]` and a space between them.
  const width = 2 + labels[1].reduce((x, l) => x + cols(l) + 4, 0) + labels[1].length - 1
  assert.ok(width <= W, `the button line is ${width} columns at ${W}`)
  // What the second press does is still said, under the row.
  assert.ok(row.children.some(n => n?.type === 'Text' && n.props.key === 'again' && n.children.join('') === 'retry #3850'), 'the row does not say what the second press does')
})

// Bug: the armed Retry read `Click again: retry #3850`, which made the indented button line 49 columns at 48, so
// Close went to a third line.
test('a blocked card with its Retry pressed once keeps Retry, Hold and Close together on the line under it at 48 columns', () => retryPressedFits(48, 'row', 'Click again'))
// Bug: the armed Retry was cut only to `Click again`, and from 31 to 35 columns the indent, `[ Click again ]`,
// `[ Hold ]` and `[ Close ]` with their gaps are 36 columns, so Close still went to a third line.
test('a blocked card with its Retry pressed once keeps Retry, Hold and Close together on the line under it at 31 columns', () => retryPressedFits(31, 'row31', 'Click'))

test('with the pane off the Desktop menu reopened after Pause after current does not offer Pause after current again', () => keep(async () => {
  // Bug: the press's board, read before the pause was sent, was kept as the board the menu waits for; the click
  // closed the menu, so the next open drew that board and still offered Pause after current.
  const { menuEl, MENU_CAP } = await import('./units-actions.tsx?case=menu')
  let mode = 'run', board = null, readAt = null
  const acts = []
  const { $, toasts } = fakeEngine(acts, argv => { if (argv.includes('pause')) mode = 'pause' })
  // The pane is off: a fetch reads the host's mode now, and when.
  const l = {
    polled: () => false, begin: async () => true, open: async () => ({}),
    fetch: async () => { board = { snap: snapOf({ control: { mode } }), now: NOW, ctx }; readAt = await $.clock.now() },
    board: async () => board, readAt: async () => readAt,
  }
  const ui = { Box: 'Box', Button: 'Button', Link: 'Link' }
  const labels = async () => buttonsOf(await menuEl($, ui, l, 'https://board.example.com/', 'menu-1')).map(b => b.props.label)
  // The open asks a read and draws Open the Board alone; the read written draws it again with its rows.
  assert.deepEqual(await labels(), [])
  await flush()
  const pause = buttonsOf(await menuEl($, ui, l, 'https://board.example.com/', 'menu-1')).find(b => b.props.label === `${MENU_CAP}Pause after current`)
  assert.ok(pause, 'the open menu does not offer Pause after current in run mode')
  pause.props.onPress()
  for (let i = 0; i < 10 && !toasts.length; i++) await flush()
  assert.deepEqual(acts, [['act', 'bookstore', 'pause']], `the press did not send the pause once: ${JSON.stringify(acts)}`)
  // The click closed the menu: no draw came between. The next open, and the draw after its read, show the paused board.
  const reopened = await labels()
  await flush()
  const drawn = await labels()
  for (const shown of [reopened, drawn]) assert.ok(!shown.includes(`${MENU_CAP}Pause after current`), `the reopened menu still offers Pause after current: ${JSON.stringify(shown)}`)
  // The paused loop still has Stop now: the draw after the read has its rows.
  assert.ok(drawn.some(t => t.startsWith(`${MENU_CAP}Stop now`)), `the menu drew no row of the paused board: ${JSON.stringify(drawn)}`)
}))

// Bug: the suite parser dropped the snapshot's closing, so an ended release prep that still held the release lock
// (closing: true) was offered Release without tests, which the held lock then refused.
test('an ended release prep that still holds the release lock offers no Release without tests', async () => {
  const { actionsOf } = await import('./actions.ts')
  const run = closing => snapOf({ release: { tag: 'v1.1.0' }, suites: [{ kind: 'release', version: '1.2.0', step: 'release-prep', state: 'passed',
    since: new Date(NOW - 600_000).toISOString(), ended: new Date(NOW - 60_000).toISOString(), ...(closing ? { closing: true } : {}) }] })
  const releaseRows = snap => actionsOf(snap, NOW).flatMap(s => s.rows).filter(r => r.addr === 'release')
  assert.equal(releaseRows(run(false)).length, 1, 'an ended run that holds no lock is not offered Release without tests')
  assert.deepEqual(releaseRows(run(true)), [], 'Release without tests is offered while the ended run still holds the lock')
})
