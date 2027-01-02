// SPDX-License-Identifier: Apache-2.0
// The Pulse Actions tab's rows and the Desktop right-click menu (hooks/units-actions.tsx), drawn by direct calls of
// actionsEl and menuEl against a fake engine. Each case loads its own copy of the module (its own menu read and
// actions.json read) and restores the presses atom it changed.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { nodes } from './units-load.helpers.mjs'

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

test('merging a blocked fix into Push keeps Retry and Close off landed cards and on the fix', async () => {
  const { actionsOf } = await import('./actions.ts')
  const card = 'c2-0', push = { card, issue: 0, name: 'Push', push: true, reason: 'build: no change', fix: { card, state: 'blocked' } }
  const snap = snapOf({ needsYou: { waiting: [], blocked: [push, { ...push, card: 'c1-1', issue: 1 }] } })
  const rows = actionsOf(snap, NOW).find(s => s.title === 'NEEDS YOU').rows
  assert.deepEqual(rows.flatMap(r => r.acts.map(a => [a.id, a.args])), [['retry', [card]], ['close', [card]]])
  // A plain work note on a merged fix must leave the owner's list.
  push.foreman = { note: 'Checking', ask: false, since: SNAP.time }
  const owned = snapOf({ needsYou: { waiting: [], blocked: [push] } })
  assert.equal(owned.needs.length, 0)
  assert.equal(owned.foremanHas[0].card, card)
})
const buttonsOf = el => nodes(el).filter(n => n.type === 'Button')
// The fetch script the press runs: it reports all capabilities; acts: each non-capabilities argument list, as the fake runs it.
const FETCH = '/w/units-fetch.sh'
const ALL_CAPS = 'capabilities\tact\t--from\tfile\tstamp\n'
const fakeEngine = (acts, onAct = () => undefined, { caps = ALL_CAPS, mtimeMs = 1 } = {}) => {
  let t = NOW
  const toasts = []
  const $ = {
    plugin: { root: ROOT },
    clock: { now: async () => (t += 10), after: () => undefined },
    fs: {
      stat: async f => { if (f === FETCH) return { mtimeMs }; throw new Error(`no ${f}`) },
      read: async f => (f === FETCH ? '' : (await import('node:fs/promises')).readFile(f, 'utf8')),
    },
    process: {
      run: async (argv, opts) => {
        if (argv[1] === '-c' && argv[3] === 'units-caps') return typeof caps === 'function' ? caps(argv, opts) : caps === null ? { exitCode: 1, stdout: '', stderr: '' } : { exitCode: 0, stdout: caps, stderr: '' }
        acts.push(argv.slice(2))
        onAct(argv)
        return { exitCode: 0, stdout: 'done\n', stderr: '' }
      },
    },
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

// Bug it catches: a push that failed on a test, or whose tests do not end, had no Push anyway beside Push now; the
// first press pushed, or did not say what the second one does; Push landed's suite had none; or the press did not send
// the newest commit it showed.
test('Push anyway stands beside Push now for a push that runs or failed, and two presses send one push', () => keep(async () => {
  const { actionsEl, presses } = await import('./units-actions.tsx?case=anyway')
  const ui = { Box: 'Box', Text: 'Text', Button: 'Button' }, landed = [{ card: 'c1-1', issue: 1, sha: 'aaa' }, { card: 'c1-2', issue: 2, sha: 'bbb' }]
  const failed = { sha: 'abc', ok: false, started: true, check: 'a.test.sh', time: SNAP.time }
  // The full suite of Push landed is its push too: while it runs, and after it failed.
  const red = { kind: 'run', push: true, state: 'failed', sha: 'bbb', cases: [{ case: 'c.test.sh' }] }
  for (const [health, said, fullTest = null] of [[{ pushing: { stage: 'tests', sha: 'abc' } }, 'The tests did not end.'], [{ pushLast: failed }, 'Failed tests: a.test.sh.'],
    [{}, 'The tests did not end.', { command: true, running: { how: 'push', sha: 'bbb' }, last: null }], [{}, 'Failed tests: c.test.sh.', { command: true, running: null, last: red }]]) {
    const acts = [], { $ } = fakeEngine(acts), snap = snapOf({ control: { mode: 'run' }, health: { ...health, unpushed: landed }, fullTest })
    const row = async () => nodes(await actionsEl($, ui, snap, NOW, 200, ctx)).find(n => n.type === 'Box' && n.props.key === 'push')
    const button = async text => buttonsOf(await row()).find(b => b.props.label.includes(text))
    const first = await button('Push anyway')
    assert.ok(first && await button('Push now'), `no Push anyway beside Push now: ${said}`)
    first.props.onPress()
    await flush()
    assert.deepEqual(acts, [], 'the first press pushed')
    const again = await button(`again: push 2 landed commits with no tests. ${said}`)
    assert.ok(again, `the second press does not say what it does: ${JSON.stringify(buttonsOf(await row()).map(b => b.props.label))}`)
    again.props.onPress()
    for (let i = 0; i < 10 && !acts.length; i++) await flush()
    assert.deepEqual(acts, [['act', 'bookstore', 'push-anyway', 'bbb']])
    await update(null, presses, p => ({ ...p, armed: null }))
  }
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

// The full test suite line reads the newest whole-suite run of the project, a release's suite included: it showed a
// full test run that failed days before while later release suites ran and passed.
// An ended full test as the snapshot gives it (suites() in conveyor/pylib/snapshot/release.py): no since, no suiteResult.
const at = days => new Date(NOW - days * 86_400_000).toISOString()
const fullAgo = days => ({ kind: 'full test', version: null, step: 'run', state: 'failed', since: null, ended: at(days) })
const FULL_7D = fullAgo(7)
// A release record (relrec(), commands/release-prep.sh), ended `days` ago and started a little before.
const relRec = (version, days, more = {}) => ({ kind: 'release', version, step: 'release', state: 'released', since: at(days + 0.01), ended: at(days), ...more })
// runs null: a snapshot of an older engine, with no fullTest.runs and no suiteStarted.
const fullTail = async (suites, runs = []) => {
  const { actionsOf } = await import('./actions.ts')
  return actionsOf(snapOf({ control: { mode: 'run' }, suites, fullTest: { command: true, running: null, ...(runs ? { runs } : {}) } }), NOW).flatMap(s => s.rows).find(r => r.addr === 'full-test')?.tail
}
// Catches the bug of the issue: a newer passed release suite hidden by an older failed full test. Its record has no
// suiteStarted and fullTest.runs is empty, as after an upgrade past an engine that wrote neither.
test('the full test suite line shows a release suite that ended after the last full test run, not the older failure', async () => {
  const rel = relRec('1.2.0', 1, { step: 'release-prep', state: 'passed', suiteResult: 'passed' })
  assert.equal(await fullTail([FULL_7D, rel]), 'passed 24h 0m ago · release 1.2.0')
})
// Catches a release part, or a changed text, added to a line whose newest run is a full test run.
test('the full test suite line with only a full test run keeps its text, with no release part', async () => {
  assert.equal(await fullTail([FULL_7D]), 'failed 168h 0m ago')
})
// Catches a release suite under way shown as the older full test result, or as running with no version.
test('the full test suite line shows a release suite under way as running with its version', async () => {
  const rel = { kind: 'release', version: '1.3.0', step: 'release-prep', state: 'running', since: at(0.01), suiteStarted: at(0.005), ended: null }
  assert.equal(await fullTail([FULL_7D, rel]), 'running · release 1.3.0')
})
// Catches a release under way whose tests have not started (Release without tests) shown as running, and a release
// suite under way on an older engine, which writes no suiteStarted, shown as the older failure.
test('the full test suite line counts a release under way by its suiteStarted, or on an older engine by its record', async () => {
  const rel = relRec('1.3.0', 0, { step: 'release-prep', state: 'running', ended: null })
  assert.equal(await fullTail([FULL_7D, rel]), 'failed 168h 0m ago')
  assert.equal(await fullTail([FULL_7D, rel], null), 'running · release 1.3.0')
})
// Catches runs ranked by their latest event: a release that started first and was stopped during its tests after a
// newer full test started hid that full test under way. Alone, the stopped release (no suiteResult) still counts.
test('the full test suite line ranks runs by their start: a full test under way beats an older stopped release', async () => {
  const rel = relRec('1.3.0', 0.01, { step: 'release-prep', state: 'stopped', since: at(0.1), suiteStarted: at(0.09) })
  const full = { kind: 'full test', version: null, step: 'run', state: 'running', since: at(0.05), ended: null }
  assert.equal(await fullTail([rel, full]), 'running')
  assert.equal(await fullTail([FULL_7D, rel]), 'stopped 14m ago · release 1.3.0')
})
// Catches a release that publishes a kept pass shown as a newer suite run: it keeps the pass's since, so a full test
// that ended after that pass started wins; while it publishes, the pass shows with no age, never as running.
test('the full test suite line ranks a published kept pass by the start of its suite', async () => {
  const rel = relRec('1.2.0', 0.01, { since: at(2), suiteResult: 'passed' })
  assert.equal(await fullTail([fullAgo(1), rel], null), 'failed 24h 0m ago')
  assert.equal(await fullTail([FULL_7D, { ...rel, ended: null }], null), 'passed · release 1.2.0')
})
// Catches a published kept pass aged from the publish time: a release-prep pass of 1.2.0, published a day later with
// no suite run, showed `passed 1m ago`. With or without suiteStarted copied from release-prep, relstart keeps no
// timedout list (ownPass false); a release's own passing suite writes timedout: [] (ownPass true) and ages from ended.
test('the full test suite line ages a published kept pass from its suite, not from the publish time', async () => {
  const rel = relRec('1.2.0', 60 / 86_400, { since: at(1), suiteResult: 'passed' })
  assert.equal(await fullTail([FULL_7D, rel]), 'passed 24h 0m ago · release 1.2.0')
  assert.equal(await fullTail([FULL_7D, { ...rel, suiteStarted: at(1) }]), 'passed 24h 0m ago · release 1.2.0')
  assert.equal(await fullTail([FULL_7D, { ...rel, suiteStarted: at(1), timedout: [] }]), 'passed 1m ago · release 1.2.0')
})
// Catches a release suite stopped on an older engine dropped for the older failure: the stop leaves state stopped and
// an end, but no suiteResult, and that engine writes no suiteStarted.
test('the full test suite line shows a release suite stopped on an older engine', async () => {
  const rel = relRec('1.3.0', 0.01, { step: 'release-prep', state: 'stopped', sha: 'a1b2c3', since: at(0.1) })
  assert.equal(await fullTail([FULL_7D, rel], null), 'stopped 14m ago · release 1.3.0')
})
// Catches a newer release that ran no suite shown as the last suite run: Release without tests drops suiteResult and
// has no suiteStarted; a pass reused whole (reused.ran empty) keeps suiteResult passed but ran no test.
test('the full test suite line skips a newer release that ran no suite', async () => {
  assert.equal(await fullTail([FULL_7D, relRec('1.4.0', 1)]), 'failed 168h 0m ago')
  assert.equal(await fullTail([FULL_7D, relRec('1.4.0', 1, { suiteResult: 'passed', reused: { ran: [], kept: 9 } })]), 'failed 168h 0m ago')
})

// Bug it catches: source-text checks broke on innocuous shell refactors, and older engines lacking `capabilities` or
// reporting malformed output must fail closed without invoking `act` or `file`.
test('fetchCaps caches by (path, mtimeMs) and fails closed on missing, non-zero, or malformed responses', async () => {
  const { fetchCaps } = await import('./units-actions.tsx?case=caps')
  let calls = 0, mtime = 10, reply = { exitCode: 0, stdout: ALL_CAPS, stderr: '' }
  const make$ = (statFn = async () => ({ mtimeMs: mtime })) => ({
    fs: { stat: statFn },
    process: { run: async () => { calls++; return reply } },
  })
  const $ = make$()
  assert.deepEqual([...await fetchCaps($, FETCH)].sort(), ['--from', 'act', 'file', 'stamp'])
  assert.deepEqual([...await fetchCaps($, FETCH)].sort(), ['--from', 'act', 'file', 'stamp'])
  assert.equal(calls, 1, 'same (path, mtimeMs) was not cached')

  mtime = 11
  reply = { exitCode: 0, stdout: 'paths\t\t/home/u\tbakery\nhost\tbox\tlocal\t0\n', stderr: '' }
  assert.deepEqual([...await fetchCaps($, FETCH)], [], 'old-engine full fetch output was accepted')
  assert.equal(calls, 2, 'changed mtimeMs did not re-query capabilities')

  mtime = 12
  reply = { exitCode: 0, stdout: 'capabilities\tact file\n', stderr: '' }
  assert.deepEqual([...await fetchCaps($, FETCH)], [], 'space-separated tokens were accepted')

  mtime = 13
  reply = { exitCode: 0, stdout: 'capabilities\tact\nextra\n', stderr: '' }
  assert.deepEqual([...await fetchCaps($, FETCH)], [], 'multi-line output was accepted')

  mtime = 14
  reply = { exitCode: 1, stdout: ALL_CAPS, stderr: '' }
  assert.deepEqual([...await fetchCaps($, FETCH)], [], 'non-zero exit was accepted')

  const noStat = make$(async () => { throw new Error('ENOENT') })
  assert.deepEqual([...await fetchCaps(noStat, FETCH)], [], 'unreadable fetch was accepted')
  assert.equal(calls, 5, 'capabilities ran even though stat failed')

  // A different path misses cache even at the same mtimeMs.
  reply = { exitCode: 0, stdout: 'capabilities\tfile\n', stderr: '' }
  assert.deepEqual([...await fetchCaps($, '/other/units-fetch.sh')], ['file'])
  assert.equal(calls, 6, 'different fetch path did not re-query capabilities')
})

// Bug it catches: probing an older engine's units-fetch.sh in the project checkout with the user's host file and
// Foreman folder runs a full snapshot fetch (and waits up to CAPS_MS) instead of exiting `nofile` right away.
test('fetchCaps isolates capabilities probe from host file, project file and Foreman folder', async () => {
  const { fetchCaps } = await import('./units-actions.tsx?case=caps-probe')
  const dir = mkdtempSync(join(tmpdir(), 'units-caps-probe-'))
  try {
    const script = join(dir, 'old-fetch.sh')
    writeFileSync(script, '#!/usr/bin/env bash\nprintf "pwd=%s home=%s xdg=%s fd=%s arg=%s\\n" "$PWD" "$HOME" "$XDG_CONFIG_HOME" "$CONVEYOR_FOREMAN_DIR" "$1"\n')
    let got = null
    const $ = {
      fs: { stat: async () => ({ mtimeMs: 1 }) },
      process: {
        run: async (argv, opts) => {
          assert.equal(opts?.cwd, '/', 'capabilities probe must run from /')
          got = execFileSync(argv[0], argv.slice(1), { cwd: opts.cwd, encoding: 'utf8' })
          return { exitCode: 0, stdout: got, stderr: '' }
        },
      },
    }
    assert.deepEqual([...await fetchCaps($, script)], [], 'old-engine probe output must fail closed')
    assert.equal(got, 'pwd=/ home=/dev/null xdg=/dev/null fd=/dev/null arg=capabilities\n')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

// Bug it catches: actionsEl or fileOf calling `act` or `file` on an older engine that lacks the required capability.
test('actionsEl and fileOf fail closed when capabilities omit act, --from, or file', () => keep(async () => {
  const { actionsEl, fileOf, presses } = await import('./units-actions.tsx?case=caps-refuse')
  const snap = snapOf({ control: { mode: 'run' } })
  const ui = { Box: 'Box', Text: 'Text', Button: 'Button' }
  const acts = []
  const { $ } = fakeEngine(acts, undefined, { caps: 'capabilities\tfile\tstamp\n', mtimeMs: 100 })
  const pause = buttonsOf(await actionsEl($, ui, snap, NOW, 80, ctx)).find(b => b.props.label === 'Pause after current')
  assert.ok(pause, 'expected Pause after current button')
  pause.props.onPress()
  for (let i = 0; i < 5; i++) await flush()
  assert.deepEqual(acts, [], `act ran without act capability: ${JSON.stringify(acts)}`)
  assert.match((await read($, presses)).said['loop:bookstore']?.text ?? '', /has no act mode/)

  const noFile = []
  const { $: $noFile } = fakeEngine(noFile, undefined, { caps: 'capabilities\tact\n', mtimeMs: 101 })
  const miss = await fileOf($noFile, FETCH, '/w', { card: 'c1', from: null }, 'bookstore', 'shot', `${'a'.repeat(40)}.png`)
  assert.ok('why' in miss && miss.why.includes('has no file mode'))
  assert.deepEqual(noFile, [], `file ran without file capability: ${JSON.stringify(noFile)}`)

  const withFile = []
  const { $: $file } = fakeEngine(withFile, undefined, { caps: 'capabilities\tfile\n', mtimeMs: 102 })
  const hit = await fileOf($file, FETCH, '/w', { card: 'c1', from: null }, 'bookstore', 'shot', `${'a'.repeat(40)}.png`)
  assert.deepEqual(hit, { path: 'done' })
  assert.deepEqual(withFile.map(a => a[0]), ['file'])

  // --from check: live-feed card action (Approve is a two-press action) must refuse when capabilities has act but not --from.
  const noFromActs = []
  const { $: $noFrom } = fakeEngine(noFromActs, undefined, { caps: 'capabilities\tact\n', mtimeMs: 103 })
  const feedSnap = snapOf({ needsYou: { waiting: [{ card: 'c1', issue: 1, title: 'T', text: 'change' }], blocked: [] } })
  feedSnap.needs[0].from = { ssh: 'lab', main: '/w/bookstore' }
  const approve = buttonsOf(await actionsEl($noFrom, ui, feedSnap, NOW, 80, ctx)).find(b => b.props.label === 'Approve')
  assert.ok(approve, 'expected Approve button for waiting card')
  approve.props.onPress()
  await flush()
  const confirm = buttonsOf(await actionsEl($noFrom, ui, feedSnap, NOW, 80, ctx)).find(b => b.props.label.startsWith('Click again'))
  assert.ok(confirm, 'expected armed Approve button after first press')
  confirm.props.onPress()
  for (let i = 0; i < 5; i++) await flush()
  assert.deepEqual(noFromActs, [], `act ran with --from missing: ${JSON.stringify(noFromActs)}`)
  assert.match((await read($noFrom, presses)).said['need:bookstore/c1']?.text ?? '', /cannot check where this row was read/)
}))

// Bug it catches: Terminal Pulse omitted remote check warnings beside Merge PR, accepted malformed remoteCi as green,
// or blocked merge-pr when remote checks failed.
test('Terminal Pulse validates remoteCi strictly, shows failed run warning beside Merge PR, and sends merge-pr', () => keep(async () => {
  const { actionsOf } = await import('./actions.ts')
  const { actionsEl } = await import('./units-actions.tsx?case=remote-ci')
  const sha = 'a3f9c21000000000000000000000000000000001'
  const runUrl = 'https://github.com/example/app/actions/runs/1002'
  const base = { landingPr: { number: 418, url: 'https://github.com/example/app/pull/418', cards: 2 } }
  const red = snapOf({ health: { ...base, remoteCi: { mode: 'on', sha, names: ['ci-gate'], state: 'red', reason: 'failed', url: runUrl, unpushed: 0 } } })
  const redRow = actionsOf(red, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'merge')
  assert.match(redRow.tail, /Remote checks failed/)
  assert.match(redRow.tail, /ci-gate failed on a3f9c21\./)
  assert.match(redRow.tail, /GitHub blocks this only if the check is required there\./)
  assert.match(redRow.tail, /View failed run: https:\/\/github\.com\/example\/app\/actions\/runs\/1002/)

  const bad = snapOf({ health: { ...base, remoteCi: { mode: 'on', sha: '', names: ['ci-gate'], state: 'green', reason: '', url: '' } } })
  const badRow = actionsOf(bad, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'merge')
  assert.match(badRow.tail, /Remote checks unavailable/)
  assert.equal(bad.loops[0].remoteCi.state, 'unavailable')

  const green = snapOf({ health: { ...base, remoteCi: { mode: 'on', sha, names: ['ci-gate'], state: 'green', reason: '', url: runUrl, unpushed: 0 } } })
  const greenRow = actionsOf(green, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'merge')
  assert.equal(greenRow.tail, '')

  // Bug it catches: direct pushes with no landing PR hid remote check warnings in Terminal Pulse.
  const direct = snapOf({ health: { remoteCi: { mode: 'on', sha, names: ['ci-gate'], state: 'red', reason: 'failed', url: runUrl, unpushed: 0 } } })
  const directRow = actionsOf(direct, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'remote-ci')
  assert.ok(directRow, 'direct push without landing PR must still surface remote-ci warning')
  assert.match(directRow.tail, /ci-gate failed on a3f9c21\./)

  // Bug it catches: Terminal Pulse dropped omitted remoteCi instead of showing unknown for older remote SSH engines.
  const omitted = snapOf({ health: { ...base } })
  const omittedRow = actionsOf(omitted, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'merge')
  assert.equal(omitted.loops[0].remoteCi.state, 'unknown')
  assert.match(omittedRow.tail, /Remote checks unknown/)
  assert.match(omittedRow.tail, /remote CI status is unavailable\./)
  assert.match(omittedRow.tail, /GitHub blocks this only if the check is required there\./)

  // Bug it catches: Terminal Pulse dropped repoUrl from units-feed.json wrappers and ignored health.landingPr.url,
  // so Open commit checks links disappeared for missing/unavailable checks with no direct run URL.
  const { boardOfFeed, parseStream } = await import('./sources.ts')
  const feed = parseStream(JSON.stringify({
    host: 'buildbox', local: false, ssh: 'buildbox', stream: { live: true, heardAt: SNAP.time },
    records: [{
      repo: 'bookstore', main: '/w/bookstore', repoUrl: 'https://github.com/example/feed-app',
      snap: { ...SNAP, health: { ...base, remoteCi: { mode: 'on', sha, names: ['ci-gate'], state: 'missing', reason: 'not reported', url: '', unpushed: 0 } } },
    }],
  }))
  const feedSnap = boardOfFeed(feed, 'bookstore', '/w/bookstore', 'buildbox', { ssh: 'buildbox', main: '/w/bookstore' }).snap
  const feedRow = actionsOf(feedSnap, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'merge')
  assert.match(feedRow.tail, new RegExp(`Open commit checks: https://github\\.com/example/feed-app/commit/${sha}`))

  const fetchNoRepo = snapOf({ health: { ...base, remoteCi: { mode: 'on', sha, names: ['ci-gate'], state: 'unavailable', reason: 'rate limit', url: '', unpushed: 0 } } })
  const fetchRow = actionsOf(fetchNoRepo, NOW).find(s => s.title.startsWith('PUSH AND TESTS')).rows.find(r => r.addr === 'merge')
  assert.match(fetchRow.tail, new RegExp(`Open commit checks: https://github\\.com/example/app/commit/${sha}`))

  const acts = []
  const { $ } = fakeEngine(acts)
  const ui = { Box: 'Box', Text: 'Text', Button: 'Button' }
  const merge = buttonsOf(await actionsEl($, ui, red, NOW, 120, ctx)).find(b => b.props.label === 'Merge the pull request')
  assert.ok(merge, 'Merge the pull request button must remain available when checks failed')
  merge.props.onPress()
  await flush()
  const confirm = buttonsOf(await actionsEl($, ui, red, NOW, 120, ctx)).find(b => b.props.label.startsWith('Press g again'))
  assert.ok(confirm, 'first press must arm merge-pr')
  confirm.props.onPress()
  for (let i = 0; i < 5; i++) await flush()
  assert.deepEqual(acts, [['act', 'bookstore', 'merge-pr', '418']])
}))

// PUSH AND TESTS of more than one project. recs: each record's part of its snapshot, in the host file's order; the
// session's own project is bookstore. root: the folder of each record's main, as the fetch's recordat lines name it (null:
// an older engine's fetch, with no such line).
const multi = (recs, root = '/w') => boardOf(parseFetch(`paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\n${
  root ? Object.keys(recs).map(repo => `recordat\t${repo}\toven\t${root}/${repo}\n`).join('') : ''}host\tbuildbox\tssh\t0\n${
  Object.entries(recs).map(([repo, x]) => `${repo}\t${JSON.stringify({ ...SNAP, ...x })}\n`).join('')}`)).snap
const LANDED = { control: { mode: 'run' }, fullTest: { command: true, running: null },
  health: { unpushed: [{ card: 'c1-1', issue: 1, sha: 'aaa' }], landingPr: { number: 418, url: 'https://github.com/example/app/pull/418', cards: 1 } } }
const pushBlocks = async snap => (await import('./actions.ts')).actionsOf(snap, NOW).filter(s => s.title.startsWith('PUSH AND TESTS'))
// The drawn Actions tab of two projects that both have landed cards and the pull request of the same number: button
// finds a project's button by a part of its label, press presses it and waits for the act to end.
// draw takes a later snapshot.
const twoBlocks = async (load, snap = multi({ gadgetlab: LANDED, bookstore: LANDED })) => {
  const { actionsEl } = load, acts = [], { $ } = fakeEngine(acts)
  const draw = (s = snap) => actionsEl($, { Box: 'Box', Text: 'Text', Button: 'Button' }, s, NOW, 160, ctx)
  const button = async (repo, text) => buttonsOf(nodes(await draw()).find(n => n.props.key === `PUSH AND TESTS · ${repo}`)).find(b => b.props.label.includes(text))
  const press = async (repo, text) => {
    const b = await button(repo, text)
    assert.ok(b, `${repo} has no button "${text}"`)
    b.props.onPress()
    for (let i = 0; i < 5; i++) await flush()
  }
  return { $, acts, snap, draw, button, press }
}

// Bug it catches: only the session's project had a block, so another project's landed work had no Push now or Merge.
test('each project with landed work has its own push block, and a press there acts on that project', () => keep(async () => {
  const t = await twoBlocks(await import('./units-actions.tsx?case=two-push'))
  assert.deepEqual((await pushBlocks(t.snap)).map(s => s.title), ['PUSH AND TESTS · bookstore', 'PUSH AND TESTS · gadgetlab'])
  for (const repo of ['bookstore', 'gadgetlab']) for (const b of ['Push now', 'Merge the pull request']) assert.ok(await t.button(repo, b), `${repo} has no ${b}`)
  await t.press('gadgetlab', 'Push now')
  await t.press('gadgetlab', 'Click again: push now gadgetlab, with no full suite run')
  assert.deepEqual(t.acts, [['act', '--from', 'oven', '/w/gadgetlab', 'gadgetlab', 'push-now']])
  // The answer stands in the block of the press only: the other block's button still takes one.
  assert.ok(nodes(await t.draw()).filter(n => n.props.key === 'push').every(n => !JSON.stringify(n).includes('Push now started')), 'the answer shows in the other block')
}))

// Different confirmation text can hide a shared Merge address when both projects have the same pull request number.
test('a first press on Merge arms it in its own block only, with the same pull request number in both', () => keep(async () => {
  const t = await twoBlocks(await import('./units-actions.tsx?case=two-merge'))
  const addresses = (await pushBlocks(t.snap)).map(s => s.rows.flatMap(r => r.acts).find(a => a.id === 'merge-pr').addr)
  assert.equal(new Set(addresses).size, 2, 'both Merge buttons share an address')
  await t.press('bookstore', 'Merge the pull request')
  assert.ok(await t.button('bookstore', 'again: merge pull request #418'), 'the first press did not arm Merge')
  assert.equal((await t.button('gadgetlab', 'erge')).props.label, 'Merge the pull request', 'it armed Merge of the other project')
  await t.press('gadgetlab', 'Merge the pull request')
  assert.deepEqual(t.acts, [], 'a first press merged')
  await t.press('gadgetlab', 'Click again: merge pull request #418 of gadgetlab')
  assert.deepEqual(t.acts, [['act', '--from', 'oven', '/w/gadgetlab', 'gadgetlab', 'merge-pr', '418']])
}))

// Bugs it catches: a quiet project that makes the tab long, a reason to act that gives no block, or a quiet session's
// project with no block.
test('another project has a push block only while it has something to act on; the session\'s has one always', async () => {
  const blocks = async x => (await pushBlocks(multi({ gadgetlab: x, bookstore: {} }))).map(s => s.title.split(' · ')[1])
  const quiet = { control: { mode: 'run' }, fullTest: { command: true, running: null }, health: { unpushed: [] }, release: { tag: 'v1.1.0', drafts: ['1.1.0'] } }
  assert.deepEqual(await blocks(quiet), ['bookstore'])
  const prep = { kind: 'release', version: '1.2.0', step: 'release-prep', state: 'passed', since: at(0.02), ended: at(0.01) }
  for (const [why, x] of Object.entries({
    'landed, not pushed': { health: { unpushed: LANDED.health.unpushed } },
    'push count not read': { health: { unpushed: null, pushing: { unknown: 'Cannot read push records' } } },
    'open pull request': { health: { unpushed: [], landingPr: LANDED.health.landingPr } },
    'release without tests': { suites: [prep] },
    'release notes': { release: { tag: 'v1.1.0', drafts: ['1.2.0'] } },
  })) assert.deepEqual(await blocks({ ...quiet, ...x }), ['bookstore', 'gadgetlab'], why)
})

// Bug it catches: a push block of the live feed sent with no machine and checkout, so it acted on the session host
// file's project of the same name, which can be another checkout.
test('a push block of the live feed sends its acts only to the checkout the feed read', () => keep(async () => {
  const { boardOfFeed, parseStream } = await import('./sources.ts')
  const release = { tag: 'v1.1.0' }, suites = [{ kind: 'release', version: '1.2.0', step: 'release-prep', state: 'passed', since: at(0.02), ended: at(0.01) }]
  const pushLast = { time: at(0.01), ok: false, started: true, sha: 'a'.repeat(40), check: 'unit' }
  const snap = { ...SNAP, ...LANDED, release, suites, health: { ...LANDED.health, pushLast } }
  const feed = parseStream(JSON.stringify({ host: 'buildbox', local: false, ssh: 'oven', stream: { live: true, heardAt: SNAP.time },
    records: [{ repo: 'gadgetlab', main: '/feed/gadgetlab', snap }, { repo: 'bookstore', main: '/w/bookstore', snap }] }))
  const board = boardOfFeed(feed, 'bookstore', '', null, { ssh: 'oven', main: '/w/bookstore' }).snap
  const [mine, other] = (await pushBlocks(board)).map(s => s.rows.flatMap(r => r.acts))
  assert.deepEqual(other.map(a => a.id).filter(id => id !== 'push-anyway'), ['full-test-push', 'push-now', 'full-test', 'merge-pr', 'release-skip'])
  for (const a of other) assert.deepEqual(a.from, { ssh: 'oven', main: '/feed/gadgetlab' }, `${a.id} names no checkout`)
  assert.ok(mine.length && mine.every(a => !a.from), 'the session\'s own buttons changed')
  const t = await twoBlocks(await import('./units-actions.tsx?case=two-feed'), board)
  await t.press('gadgetlab', 'Push now')
  await t.press('gadgetlab', 'Click again: push now')
  assert.deepEqual(t.acts, [['act', '--from', 'oven', '/feed/gadgetlab', 'gadgetlab', 'push-now']])
  // A host read whose gadgetlab failed takes that project from the down feed: its buttons go there too.
  const host = parseFetch(`paths\t/r/ws\t/r/home\tbookstore\nownat\toven\t/w/bookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify(snap)}\ngadgetlab\tnull\n`)
  const kept = (await pushBlocks(boardOf(host, null, { ...feed, live: false }).snap))[1].rows.flatMap(r => r.acts)
  assert.ok(kept.length && kept.every(a => a.from?.main === '/feed/gadgetlab'), 'a button of the kept feed names no checkout')
}))

// Bug it catches: the host file named another checkout of the project between two presses (or the board went from the
// feed's checkout to the host file's), and the second press pushed that one, which the first press was not for.
test('a first press for one checkout does not arm the button of another checkout of the same project', () => keep(async () => {
  const load = await import('./units-actions.tsx?case=two-checkouts')
  const recs = { bookstore: LANDED, gadgetlab: LANDED }
  await (await twoBlocks(load, multi(recs, '/old'))).press('gadgetlab', 'Push now')
  const t = await twoBlocks(load, multi(recs, '/new'))
  assert.equal((await t.button('gadgetlab', 'ush now')).props.label, 'Push now', 'the button of the other checkout is armed')
  await t.press('gadgetlab', 'Push now')
  assert.deepEqual(t.acts, [], 'the first press for this checkout pushed')
  await t.press('gadgetlab', 'Click again: push now')
  assert.deepEqual(t.acts, [['act', '--from', 'oven', '/new/gadgetlab', 'gadgetlab', 'push-now']])
}))

// Bug it catches: with a fetch that names no checkout, the press went to whichever one the host file named by then.
test('a push block whose fetch names no checkout sends nothing and says so', () => keep(async () => {
  const t = await twoBlocks(await import('./units-actions.tsx?case=two-unnamed'), multi({ bookstore: LANDED, gadgetlab: LANDED }, null))
  await t.press('gadgetlab', 'Push now')
  await t.press('gadgetlab', 'Click again: push now')
  assert.deepEqual(t.acts, [])
  assert.match(JSON.stringify(await t.draw()), /Not done: the live feed or the project's engine \(an older one\) does not name the machine or checkout/)
}))

// Bug it catches: with the session's snapshot not read, its block was gone and the other project's stood alone.
test('the session\'s project keeps its push block, with no button, when its snapshot cannot be read', async () => {
  const snap = boardOf(parseFetch(`paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\ngadgetlab\t${JSON.stringify({ ...SNAP, ...LANDED })}\nbookstore\tnull\n`)).snap
  const [mine, other] = await pushBlocks(snap)
  assert.deepEqual([mine.title, other?.title], ['PUSH AND TESTS · bookstore', 'PUSH AND TESTS · gadgetlab'])
  assert.deepEqual(mine.rows.map(r => [`${r.lead} ${r.tail}`.trim(), r.acts.length]), [['landed, not pushed: not read', 0], ['full test suite not read', 0]])
})

// Bugs it catches: a live feed without the session's checkout left its project with no block, or filled the block with
// the landed work and buttons of another checkout of the same name.
for (const [why, records] of [
  ['does not have its project', []],
  ['has its project at another checkout', [{ repo: 'bookstore', main: '/feed/bookstore', snap: { ...SNAP, ...LANDED, suites: [] } }]],
]) test(`the session's project keeps its push block, not read, when the live feed ${why}`, async () => {
  const { boardOfFeed, parseStream } = await import('./sources.ts')
  const feed = parseStream(JSON.stringify({ host: 'buildbox', local: false, ssh: 'oven', stream: { live: true, heardAt: SNAP.time },
    records: [...records, { repo: 'gadgetlab', main: '/feed/gadgetlab', snap: { ...SNAP, ...LANDED } }] }))
  const blocks = await pushBlocks(boardOfFeed(feed, 'bookstore', '', null, { ssh: 'oven', main: '/w/bookstore' }).snap)
  assert.deepEqual(blocks.map(s => s.title), ['PUSH AND TESTS · bookstore', 'PUSH AND TESTS · gadgetlab'])
  assert.deepEqual(blocks[0].rows.map(r => [`${r.lead} ${r.tail}`.trim(), r.acts.length]), [['landed, not pushed: not read', 0], ['full test suite not read', 0]])
})

// Bugs it catches: a list an older engine does not give read as an empty one (`no run yet`, `0 landed, not pushed`), and
// a button on a row whose value did not read.
test('another project\'s rows say not read, with no button, for a value its snapshot does not give', async () => {
  const other = async x => (await pushBlocks(multi({ gadgetlab: x, bookstore: {} })))[1].rows
  const rows = async x => (await other(x)).map(r => `${r.lead} ${r.tail}`.trim())
  const ids = async (x, lead) => (await other(x)).find(r => r.lead.startsWith(lead)).acts.map(a => a.id)
  assert.deepEqual(await ids(LANDED, 'full test suite'), [])
  assert.deepEqual(await ids({ ...LANDED, suites: [] }, 'full test suite'), ['full-test'])
  assert.deepEqual(await ids({ ...LANDED, health: { ...LANDED.health, pushing: { unknown: 'Cannot read push records' } } }, 'Cannot read'), [])
  const prep = { kind: 'release', version: '1.2.0', step: 'release-prep', since: at(0.02), ended: at(0.01) }
  assert.deepEqual(await ids({ suites: [prep] }, 'release 1.2.0 · state not read'), [])
  assert.equal((await rows(LANDED))[1], 'full test suite not read')
  assert.equal((await rows({ ...LANDED, suites: [] }))[1], 'full test suite no run yet')
  assert.equal((await rows({ health: { landingPr: LANDED.health.landingPr } }))[0], 'landed, not pushed: not read')
})

// Bugs it catches: the answer to the press that cleared the project's last reason to act went with the block, or kept
// the block of a project with nothing to act on.
test('when a press clears the last reason of a block, the block goes and its answer shows under CONTROLS', () => keep(async () => {
  const t = await twoBlocks(await import('./units-actions.tsx?case=two-gone'))
  await t.press('gadgetlab', 'Merge the pull request')
  await t.press('gadgetlab', 'Click again: merge pull request')
  const titles = []
  const after = nodes(await t.draw(multi({ gadgetlab: { health: { unpushed: [] } }, bookstore: LANDED })))
  for (const n of after) if (/^(CONTROLS|PUSH|NEEDS)/.test(n.props?.key ?? '')) titles.push(n.props.key)
  assert.deepEqual(titles, ['CONTROLS', 'PUSH AND TESTS · bookstore', 'NEEDS YOU'])
  const row = nodes(after.find(n => n.props?.key === 'CONTROLS')).find(n => n.props?.key === 'merge:gadgetlab')
  assert.match(JSON.stringify(row), /gadgetlab: pull request #418.*Merge sent for pull request #418/)
  assert.deepEqual(buttonsOf(row), [], 'a button stays for a pull request that is gone')
}))

// Bug it catches: a key of the tab, or the named action, that pushes another project.
test('the key n and the named Push now push the session\'s project only', () => keep(async () => {
  const load = await import('./units-actions.tsx?case=two-key'), t = await twoBlocks(load)
  const keyed = async () => buttonsOf(await t.draw()).filter(b => b.props.hotkey === 'n')
  for (let i = 0; i < 2; i++) {
    const hit = await keyed(), other = await t.button('gadgetlab', 'Push now')
    assert.equal(hit.length, 1, 'n is not the key of one button')
    assert.ok(other, 'gadgetlab has no Push now to click')
    assert.equal(other.props.hotkey, undefined, 'the Push now of gadgetlab has a key')
    hit[0].props.onPress()
    for (let j = 0; j < 5; j++) await flush()
  }
  assert.deepEqual(t.acts, [['act', 'bookstore', 'push-now']])
  // With nothing of its own to push, the named action does not take the other project's button.
  const key = { at: NOW, armed: null }
  const said = await load.pressNamed(t.$, { id: 'push-now', label: 'Push now' }, { snap: multi({ gadgetlab: LANDED, bookstore: {} }), now: NOW, ctx }, key)
  assert.match(said, /not on the Actions tab for bookstore now; nothing was sent/)
  assert.equal(t.acts.length, 1)
}))

// Bug it catches: Pulse defined its own ARM_MS = 5000 instead of reading DASH_SHARED.ARM_MS from app-shared.js.
test('Pulse confirmation uses DASH_SHARED.ARM_MS for countdown text, expiry timer, and late-press rejection', () => keep(async () => {
  const { ARM_MS, pressNamed, presses } = await import('./units-actions.tsx?case=arm-ms')
  assert.equal(ARM_MS, globalThis.DASH_SHARED?.ARM_MS, 'Pulse ARM_MS must come from DASH_SHARED.ARM_MS')
  const acts = []
  let t = NOW
  const scheduled = []
  const { $ } = fakeEngine(acts)
  $.clock.now = async () => t
  $.clock.after = (ms, fn) => { scheduled.push({ ms, fn }) }
  const b = { snap: snapOf(LANDED), now: NOW, ctx }

  const first = await pressNamed($, { id: 'push-now', label: 'Push now' }, b, { at: t, armed: null })
  assert.match(first, new RegExp(`within ${ARM_MS / 1000} s to push`))
  assert.equal(scheduled.length, 1)
  assert.equal(scheduled[0].ms, ARM_MS, 'clock.after uses ARM_MS')

  // Late press past ARM_MS does not send and re-arms instead.
  const armed = (await read(null, presses)).armed
  assert.ok(armed, 'first press armed push-now')
  t = armed.at + ARM_MS + 1
  const late = await pressNamed($, { id: 'push-now', label: 'Push now' }, b, { at: t, armed })
  assert.equal(acts.length, 0, 'press after ARM_MS must not send')
  assert.match(late, new RegExp(`within ${ARM_MS / 1000} s to push`))

  // Scheduled expiry clears the armed state.
  const armed2 = (await read(null, presses)).armed
  assert.ok(armed2, 'late press re-armed push-now')
  scheduled[0].fn()
  await flush()
  assert.ok((await read(null, presses)).armed, 'stale timer from first arm must not clear the second arm')
  scheduled[1].fn()
  await flush()
  assert.equal((await read(null, presses)).armed, null, 'expiry timer clears armed state')

  // Second press within ARM_MS sends once.
  await pressNamed($, { id: 'push-now', label: 'Push now' }, b, { at: t, armed: null })
  const armed3 = (await read(null, presses)).armed
  const within = await pressNamed($, { id: 'push-now', label: 'Push now' }, b, { at: armed3.at + ARM_MS, armed: armed3 })
  assert.equal(within, 'Push now started.')
  assert.equal(acts.length, 1, 'second press at ARM_MS boundary sends once')
}))

// Bugs it catches:
// - E8: sources.ts dropped live.github and githubFix on belt rows.
// - E12: actions.ts filtered remote-ci warnings out of the GITHUB ACTIONS section.
// - E13: remoteCiOf discarded checks, repair, cards, and landingParent.
test('Terminal Pulse preserves live.github, githubFix, remoteCi details, and surfaces remote-ci in GITHUB ACTIONS', () => keep(async () => {
  const { actionsOf, hasExpiredGithubRun } = await import('./actions.ts')
  const sha = 'a3f9c21000000000000000000000000000000001'
  const parentSha = 'b4e8d12000000000000000000000000000000002'
  const runUrl = 'https://github.com/example/app/actions/runs/5551'
  const fixUrl = 'https://github.com/example/app/actions/runs/5552'
  const repair = { enabled: true, maxFixes: 2, checks: { 'ci-gate': { status: 'open', card: 'c-fix', landedInRow: 0, needsYou: false, url: runUrl, reason: '' } } }
  const lp = { sha: parentSha, state: 'green', url: runUrl, identicalTree: true }
  const snap = snapOf({
    belt: [
      {
        card: 'c-gh', issue: 11, title: 'check card', step: 'github',
        live: { step: 'github', action: 'waiting', github: { workflow: 'card-ci.yml', commit: sha, runId: '5551', url: runUrl, jobs: { done: 1, of: 2 } } },
      },
      {
        card: 'c-fix', issue: 12, title: 'fix card', step: 'fix',
        githubFix: { workflow: 'card-ci.yml', job: 'test', jobStep: 'run', fixRound: 1, fixRounds: 3, url: fixUrl },
      },
    ],
    suites: [{
      kind: 'release', version: '2.1.0', sha, since: new Date(NOW - 300000).toISOString(), ended: null, state: 'running',
      files: { done: 3, of: 5, failed: [] }, rerun: { round: 2, done: 1, total: 2 }, coverage: 'running', prep: { active: true },
      machine: { kind: 'actions', run: 5553, url: runUrl, machines: 4, done: 2, running: 2, failed: 0 },
    }],
    health: {
      githubJobs: {
        jobs: [],
        probe: { kind: 'probe', state: 'failed', checkedAt: '2027-01-01T11:55:00Z', url: runUrl },
        cardChecks: [],
      },
      remoteCi: {
        mode: 'on', state: 'red', sha, names: ['ci-gate'], reason: 'failed', url: runUrl, unpushed: 0,
        checks: [{ name: 'ci-gate', state: 'red' }], repair, cards: 2, landingParent: lp,
      },
    },
  })
  assert.equal(snap.belt[0].live?.github?.workflow, 'card-ci.yml')
  assert.equal(snap.belt[1].githubFix?.workflow, 'card-ci.yml')
  assert.deepEqual(snap.loops[0].remoteCi?.checks, [{ name: 'ci-gate', state: 'red' }])
  assert.deepEqual(snap.loops[0].remoteCi?.repair, repair)
  assert.equal(snap.loops[0].remoteCi?.cards, 2)
  assert.deepEqual(snap.loops[0].remoteCi?.landingParent, lp)

  const ghSection = actionsOf(snap, NOW).find(s => s.title === 'GITHUB ACTIONS')
  assert.ok(ghSection, 'GITHUB ACTIONS section must appear')
  const checkRow = ghSection.rows.find(r => r.addr === 'gh:bookstore:5551')
  assert.ok(checkRow, 'active live.github card check must appear')
  assert.match(checkRow.lead, /1 of 2 jobs done/, 'active card check row must show job counts')
  assert.ok(ghSection.rows.some(r => r.addr === 'gh:bookstore:5552'), 'live githubFix card check must appear')
  const suiteRow = ghSection.rows.find(r => r.addr === 'gh:bookstore:5553')
  assert.ok(suiteRow, 'active GHA suite must appear')
  assert.match(suiteRow.lead, /3 of 5 files.*rerun 2: 1 of 2.*coverage running.*prep concurrent/, 'suite row must include progress, rerun, coverage, and prep marker (E24)')
  const probeRow = ghSection.rows.find(r => r.addr === 'gh:bookstore:job:probe:5551')
  assert.ok(probeRow, 'probe row must appear')
  assert.match(probeRow.lead, /Suite probe · failed \(as of 2027-01-01T11:55:00Z\)/, 'probe row must show its state (E26)')
  assert.ok(ghSection.rows.some(r => r.addr.startsWith('gh:bookstore:remote-ci:')), 'remote-ci warning must appear in GITHUB ACTIONS')

  // E23: empty belt with a passed suite triggers a clock advance at 600s and stays quiet before/after.
  const emptyBeltPass = snapOf({
    belt: [],
    suites: [{
      kind: 'release', step: 'release-prep', version: '2.2.0', sha,
      since: new Date(NOW - 700000).toISOString(), ended: new Date(NOW - 599000).toISOString(),
      suiteResult: 'passed', state: 'passed',
      machine: { kind: 'actions', run: 5554, url: runUrl, machines: 2, done: 2, running: 0, failed: 0 },
    }],
  })
  assert.equal(hasExpiredGithubRun(emptyBeltPass, NOW, NOW), false)
  assert.equal(hasExpiredGithubRun(emptyBeltPass, NOW, NOW + 999), false)
  assert.equal(hasExpiredGithubRun(emptyBeltPass, NOW, NOW + 1000), true)
  assert.equal(hasExpiredGithubRun(emptyBeltPass, NOW + 1000, NOW + 2000), false)
}))
