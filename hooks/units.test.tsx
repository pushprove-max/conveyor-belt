// SPDX-License-Identifier: Apache-2.0
import { expect, mock, test } from 'claude-code/testing'
import type { On } from 'claude-code'
import { draw as drawLine, register as loadAgain } from './units'
import { DEFAULT_CHORDS, chordBlocked, chordsOf, cutLabels, rowLines } from './units-actions'
import { OLD_MAP_FETCH, boardOf, boardOfFeed, paneParts, parseFetch, rebuildingNote, tableText } from './sources'
import { cols, onDesktop } from './elements'
import type { Feed, State } from './sources'
import { TWO_PROJECTS } from './fixtures/units-two-projects'
// The Board's actions.json and the FIXES of its panels/needs.js, as those files are (units-actions-fixture.test.sh).
import { ACTIONS, NEEDS_FIXES } from './fixtures/units-actions'

// The mod asks for one thing, its fetch (a bash run in the main checkout), then reads the Board's limit file for the
// usage limit and the Research lane's session logs. Each hook below stands for the engine over an in-memory disk; the
// fetch answers with `w.fetch`, the lines the real script prints.

const MAIN = '/r/main'
const WS = '/r/ws'
const HOME = '/r/home'
const NOW = Date.UTC(2026, 10, 10, 4, 40, 0)
// The Board's folder, as FEED_DIR names it: the folder the Board writes data.js, limit.json, stream.json and units-feed.json to.
const BOARD = '/r/state/bookstore/dashboard'
const DATA = `${BOARD}/data.js`
const LIMIT = `${BOARD}/limit.json`
// The limit file as the Board writes it: its health panel's limit alone.
const limitJson = (usedPct: number, resetsAt: string) => JSON.stringify({ limit: { usedPct, resetsAt } })
const SESSION = { surface: 'terminal', isInteractive: true } as const
const SEATS = { main: [`${MAIN}/.git`, MAIN], worker: [`${MAIN}/.git/worktrees/u`, '/r/cards/c1-3864'] }
const ago = (min: number) => new Date(NOW - min * 60_000).toISOString()

const snapshot = (over: object = {}) => JSON.stringify({
  time: ago(0), day: '2026-11-09', needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [], held: {} }, landed: [], health: {}, cost: { today: 0 }, ...over,
})
const answer = (snap: string | null, host = 'host\tbuildbox\tssh\t0') => `paths\t${WS}/Research\t${HOME}\tbookstore\nownat\towner@buildbox\t${MAIN}\nfast\tok\tfast-lane\t0\t0\t\n${host}\n${snap === null ? '' : `bookstore\t${snap}\n`}`
const BELT = { card: 'c3-3863', issue: 3863, title: 'Rebuild the dashboard', step: 'build', review: null, of: 3, stepAt: ago(10), model: 'claude-fable-5-2', tokens: {}, usd: null, reading: false }
const WAITING = { card: 'c1-3861', issue: 3861, title: 'Fast lane', sentence: 'Staff land a lane change as a card.', since: ago(12) }
const LANDED = { card: 'c5-3862', issue: 3862, title: 'One snapshot record', step: 'landed', time: ago(13), usd: 4.2, reviews: 2, followups: [], sha: 'f1d6', pushed: true }
const FULL = snapshot({ needsYou: { waiting: [WAITING], blocked: [] }, belt: [BELT], queue: { next: [{ issue: 3900, title: 'Next up', priority: 'P1', followup: false, retried: false }], held: {} }, landed: [LANDED], cost: { today: 7 } })

// The fetch script's text, as the mod reads it to know whether the fetch has the short check (`stamp`): the line of
// units-fetch.sh that runs it, or none (an install older than the check, which takes `stamp` for a whole fetch).
const KNOWS_STAMP = 'if [ "$mode" = stamp ]; then'
const NO_STAMP = '#!/usr/bin/env bash'
// The line of units-fetch.sh that runs one of the Board's actions (`act`): the Actions tab sends nothing through a
// fetch without it.
const KNOWS_ACT = 'if [ "$mode" = act ]; then'
// The line of units-fetch.sh that takes a live feed's card's machine and main (`act --from`): a feed card's press is
// sent through no fetch without it.
const KNOWS_FROM = 'if [ "${1:-}" = --from ]; then'
// The line of units-fetch.sh that finds or copies a card's path to open (`file`).
const KNOWS_FILE = 'if [ "$mode" = file ]; then'

// writes: the key of each of the mod's atoms written, in order.
type World = { files: Map<string, { text: string; at: number }>; reads: string[]; writes: string[]; fetch: string; fetchRc: number; fetchCut?: boolean; boardDir: string | null; boardUrl: string; runs: { argv: string[]; cwd?: string }[]; status: (string | undefined)[]; toasts: string[]; registered: string[]; opened: string[]; clock: ReturnType<typeof mock.clock>; placed?: boolean; hold?: Promise<void>; run: (argv: readonly string[], cwd?: string) => any; actions: string; needsJs: string; env: Record<string, string> }

// env: the session's environment variables the mod reads (none set unless given).
const world = (on: On, seat: keyof typeof SEATS, fetch: string, files: Record<string, string> = {}, installed = true, env: Record<string, string> = {}): World => {
  const clock = mock.clock(on, { now: NOW })
  mock.env(on, env)
  const w: World = { files: new Map(), reads: [], writes: [], fetch, fetchRc: 0, boardDir: BOARD, boardUrl: 'https://localhost:8790/', runs: [], status: [], toasts: [], registered: [], opened: [], clock, run: () => undefined, actions: ACTIONS, needsJs: NEEDS_FIXES, env }
  for (const [p, text] of Object.entries(files)) w.files.set(p, { text, at: NOW - 1000 })
  if (installed) w.files.set(`${MAIN}/.conveyor/project.json`, { text: '', at: 0 })
  const [gitDir, top] = SEATS[seat]
  on('session.root', () => ({ value: top }))
  on('session.cwd', () => ({ value: top }))
  const out = (stdout: string, exitCode = 0, cut = false) => ({ value: { exitCode, stdout, stderr: '', isStdoutTruncated: cut, isStderrTruncated: false } })
  w.run = (argv, cwd) => {
    w.runs.push({ argv: [...argv], cwd })
    if (argv[0] === 'git') return out(`${gitDir}\n${MAIN}/.git\n${top}\n`)
    // FEED_DIR: the Board's folder, or the exit of a state folder that cannot be named (w.boardDir null).
    if (argv[0] === 'bash' && argv[3] === 'units-feed') return w.boardDir ? out(`${w.boardDir}\n`) : out('', 4)
    // board_url of the plugin's .claude/hooks/lib/board-open.sh (units.tsx BOARD_URL): the Board's address, w.boardUrl.
    if (argv[0] === 'bash' && argv[3] === 'board-url') return argv[4]?.endsWith('/.claude/hooks/lib/board-open.sh') ? out(`${w.boardUrl}\n`) : out('', 1)
    // w.hold: a fetch that does not answer until it resolves (a slow host). w.fetchCut: its output cut at the engine's cap.
    if (argv[0] === 'bash') { const [text, rc, cut] = [w.fetch, w.fetchRc, !!w.fetchCut]; return w.hold ? w.hold.then(() => out(text, rc, cut)) : out(text, rc, cut) }
    return out('', 127)
  }
  on('process.run', (_, e) => w.run(e.argv, e.init?.cwd))
  // A folder's entries: its files, and each folder a file is in below it.
  on('fs.list', (_, e) => {
    const dir = e.path ?? ''
    const names = [...w.files].filter(([p]) => p.startsWith(`${dir}/`) && !p.slice(dir.length + 1).includes('/'))
    const dirs = [...new Set([...w.files.keys()].filter(p => p.startsWith(`${dir}/`) && p.slice(dir.length + 1).includes('/')).map(p => p.slice(dir.length + 1).split('/')[0]))]
    if (!names.length && !dirs.length) throw new Error(`ENOENT ${dir}`)
    return { value: [...names.map(([p, f]) => ({ name: p.slice(dir.length + 1), kind: 'file' as const, size: f.text.length, mtimeMs: f.at, isLink: false })),
      ...dirs.map(name => ({ name, kind: 'dir' as const, size: 0, mtimeMs: 0, isLink: false }))] }
  })
  on('fs.read', (_, e) => {
    w.reads.push(e.path)
    // The plugin's own fetch script, unless the test wrote one: a script that knows `stamp` and `act`. The plugin's
    // actions.json: w.actions, and its panels/needs.js: w.needsJs (a test has no disk to read the plugin's own from).
    const f = w.files.get(e.path) ?? (e.path.endsWith('/hooks/units-fetch.sh') ? { text: `${KNOWS_STAMP}\n${KNOWS_ACT}\n${KNOWS_FROM}\n${KNOWS_FILE}`, at: 0 }
      : e.path.endsWith('/.claude/dashboard/actions.json') ? { text: w.actions, at: 0 }
      : e.path.endsWith('/.claude/dashboard/panels/needs.js') ? { text: w.needsJs, at: 0 } : undefined)
    if (!f) throw new Error(`ENOENT ${e.path}`)
    // A file read as bytes (a card's picture) holds its base64 as its text.
    return { value: e.as === 'bytes' ? { base64: f.text } : f.text }
  })
  on('fs.stat', (_, e) => {
    const f = w.files.get(e.path)
    if (!f) throw new Error(`ENOENT ${e.path}`)
    return { value: { kind: 'file', size: f.text.length, mtimeMs: f.at, isLink: false } }
  })
  on('state.set', (_, e, next) => (e.plugin === 'conveyor-belt' && w.writes.push(e.key), next(e)))
  on('ui.status', (_, e) => (w.status.push(e.text), { value: undefined }))
  on('ui.toast', (_, e) => (w.toasts.push(e.text), { value: undefined }))
  on('ui.open', (_, e) => (w.opened.push(e.id), { value: { isPlaced: w.placed ?? true, ...(w.placed === false ? { reason: 'no room' } : {}) } }))
  on('ui.close', (_, e) => (w.opened.splice(w.opened.indexOf(e.id), 1), { value: undefined }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('command.register', (_, e) => (w.registered.push(e.name), { value: { command: e.name } }))
  // The place above the prompt is one row per plugin that hooks it, the test among them: this stands beneath the
  // plugin's rows and draws no row of the test's own, so 'engine' alone there means the plugin drew nothing above it.
  on('ui.render', { plugin: '*' }, ($, e, next) => (e.component === 'AbovePrompt' && e.plugin !== 'conveyor-belt' ? next(e) : { ...$.ui.resolve(e).Text({ children: 'engine' }) }))
  on('command.run', () => ({ text: 'engine' }))
  return w
}

const start = ($: any, seat: keyof typeof SEATS) => $.session.start({ cwd: SEATS[seat][1], ...SESSION })
const units = ($: any, args = '') => $.command.run({ command: 'units', args, origin: { kind: 'composer' }, presentation: { layout: 'main', columns: 100 } }).then((r: any) => r.text as string)
// props: the Pane's own, where a case sets its width (a `viewport` in them is the event's, not a prop).
const draw = async ($: any, component: 'AbovePrompt' | 'Pane', props?: Record<string, unknown>) => {
  const { viewport, ...given } = props ?? (component === 'Pane' ? { title: 'Conveyor', isFocused: false, bodyColumns: 72, placement: 'dock' } : { hasSurvey: false })
  const ui = await $.ui.mount({ plugin: 'conveyor-belt', surface: 'terminal', component, requestId: component === 'Pane' ? 'units' : 'band', props: given, ...(viewport ? { viewport } : {}) })
  const texts = ((await ui.findAll({ type: 'Text' })) as { text: string }[]).map(t => t.text)
  await ui.unmount()
  return texts.join('')
}
// A pane wide enough that a long note is one row: the pane wraps a note at its width, and draw joins the rows with
// no space, so a case about what a note says draws it here (the wrap is the 32-column cases').
const drawWide = ($: any) => draw($, 'Pane', { title: 'Conveyor', isFocused: false, placement: 'dock', bodyColumns: 400 })
// Presses the pane's Machine details Button, which opens the details, or closes them when open.
const pressDetails = async ($: any) => {
  const ui = await $.ui.mount({ plugin: 'conveyor-belt', surface: 'terminal', component: 'Pane', requestId: 'units', props: { title: 'Conveyor', isFocused: false, bodyColumns: 72, placement: 'dock' } })
  await ui.press({ key: 'details' })
  await ui.unmount()
}
// The short check (`stamp`) is no fetch: it reads one checksum a record, never a snapshot.
const fetches = (w: World) => w.runs.filter(r => r.argv[0] === 'bash' && r.argv[1]?.endsWith('/hooks/units-fetch.sh') && r.argv[2] !== 'stamp' && r.argv[2] !== 'foreman')
// The once-a-second look at the Foreman's role mark and waiter.pid reads the Foreman line alone (`foreman` mode), no fetch.
const foremanReads = (w: World) => w.runs.filter(r => r.argv[0] === 'bash' && r.argv[1]?.endsWith('/hooks/units-fetch.sh') && r.argv[2] === 'foreman')
const checks = (w: World) => w.runs.filter(r => r.argv[0] === 'bash' && r.argv[1]?.endsWith('/hooks/units-fetch.sh') && r.argv[2] === 'stamp')
const CANNOT = 'units: the Conveyor snapshot cannot be read (buildbox is unreachable)'

test('/units prints the header, the four sections and the two lanes from one fetch run in the main checkout', async ($, on) => {
  const w = world(on, 'main', answer(FULL), {
    [LIMIT]: limitJson(34, new Date(NOW + 5 * 3600_000).toISOString()),
    [`${WS}/Research/.git`]: 'gitdir: x', [`${HOME}/.claude/projects/-r-ws-Research/a.jsonl`]: '{}',
  })
  await start($, 'main')
  await w.clock.settle()
  const text = await units($)
  expect(text).toMatch(/^CONVEYOR +today \$7\.00  ● buildbox\nweekly limit 34% · resets 5h 0m +1 on belt · 1 queued\n/)
  expect(text).toMatch(/\nNEEDS YOU \(1\)\n◆ #3861 Fast lane +12m\n    your yes: Staff land a lane change as a card\.\n/)
  expect(text).toMatch(/\nON THE BELT +bookstore · 1 building\n #3863 Rebuild the dashboard +no reading yet\n Build · step 1 of 6  ▱{10}\n ◐ build\n/)
  expect(text).toMatch(/\nQUEUE  1\n 1 #3900 Next up +P1\n/)
  expect(text).toMatch(/\nLANDED TODAY  1 · \$7\.00\n \S+ [AP]M ✓ #3862 One snapshot record +2 reviews  \$4\.20\n/)
  expect(text).toMatch(/\nFAST LANE      nothing open\nRESEARCH LANE  working · last activity 1m ago$/)
  expect(text).not.toMatch(/unit|seat|pass|merge|PC /i)
  expect(fetches(w).length).toBeGreaterThan(0)
  expect(fetches(w).every(r => r.cwd === MAIN && r.argv.length === 2)).toBe(true)
  expect(w.registered).toEqual(['units'])
})

// Bug: the Research lane's session logs were looked for under ~/.claude whatever CLAUDE_CONFIG_DIR was, so the lane
// showed no run recorded (lastAt null) though its sessions wrote under that folder.
test('the Research lane reads its session logs under CLAUDE_CONFIG_DIR when it is set', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [`${WS}/Research/.git`]: 'gitdir: x', '/r/cfg/projects/-r-ws-Research/a.jsonl': '{}' }, true, { CLAUDE_CONFIG_DIR: '/r/cfg' })
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toMatch(/\nRESEARCH LANE  working · last activity 1m ago$/)
})

// Bug: Claude Code cuts a project folder's name past 200 characters to those, a dash and a hash; the lane looked for
// the whole name, so a worktree with a long path showed no run recorded.
test('the Research lane of a worktree whose path is over 200 characters finds its logs in the cut folder', async ($, on) => {
  const wt = `/r/${'x'.repeat(210)}/Research`
  const dir = `${HOME}/.claude/projects/${wt.replace(/[^A-Za-z0-9]/g, '-').slice(0, 200)}-1a2b3c`
  const w = world(on, 'main', answer(FULL).replace(`${WS}/Research`, wt), { [`${wt}/.git`]: 'gitdir: x', [`${dir}/a.jsonl`]: '{}' })
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toMatch(/\nRESEARCH LANE  working · last activity 1m ago$/)
})

// /units is every project's on the machine, not only the plugin's own: a host file with two projects (bakery and
// gadgetlab; units-fetch.test.sh checks the fetch prints TWO_PROJECTS for that host file) shows both. Bug it also
// catches (#2877): the text answer's ON THE BELT put both projects' counts in one head and their cards in one list;
// each project now has its own head, as in the pane's On the belt tab.
test('/units from a host file with two projects shows both: the first one\'s paused loop and card, the second\'s card under its own head', async ($, on) => {
  const w = world(on, 'main', TWO_PROJECTS)
  await start($, 'main')
  await w.clock.settle()
  const text = await units($)
  expect(text).toMatch(/^CONVEYOR · bakery paused +today \$3\.50  ● lab\n/)
  expect(text).toMatch(/\nON THE BELT +bakery · 1 building\n #12 Bread oven timer +[^\n]*\n[^]*\n\nON THE BELT +gadgetlab · 1 building\n gadgetlab#7 Gear ratio chart +/)
})

// Bug it catches (#1923): a project with the rule Skip the Test step on (its snapshot's testSkip true) drew a Test (T)
// column in its BUILD MATRIX whose cell only ever said skipped. With the rule off (false), or not given by an older
// engine (toolshed: no testSkip), the column shows as before. Each project has its own matrix, so the one view mixes
// all three: the column goes from bakery's alone.
test('the BUILD MATRIX of a project that skips the Test step has no T column; one with the rule off or not given keeps it', async ($, on) => {
  const three = TWO_PROJECTS.replace('"cost":{"today":1.5}}', '"cost":{"today":1.5},"testSkip":true}').replace('"cost":{"today":2}}', '"cost":{"today":2},"testSkip":false}')
    + 'toolshed\t{"needsYou":{"waiting":[],"blocked":[]},"belt":[{"card":"c3-4","issue":4,"title":"Saw guard","step":"landing","review":null,"of":3,"tokens":{},"usd":null,"reading":false}],"queue":{"next":[],"held":{}},"landed":[],"health":{"loop":true,"state":"running"},"cost":{"today":0}}\n'
  world(on, 'main', three)
  await start($, 'main')
  await units($)
  const [, bakery, gadgetlab, toolshed] = (await draw($, 'Pane')).split('BUILD MATRIX')
  // bakery (testSkip true): no T in the head, and five marks in its card's row, Build's ◐ and four pending.
  expect(bakery).toContain('bakery · 1 building')
  expect(bakery).toContain('ID   B R F L P  Age  Cost  Title')
  expect(bakery).toContain('#12  ◐ · · · ·    –     –  Bread oven timer')
  // gadgetlab (testSkip false) and toolshed (none): the six columns, toolshed's Test step done.
  expect(gadgetlab).toContain('ID  B R F T L P  Age  Cost  Title')
  expect(gadgetlab).toContain('#7  ✓ ◐ · · · ·    –     –  Gear ratio chart')
  expect(toolshed).toContain('ID  B R F T L P  Age  Cost  Title')
  expect(toolshed).toContain('#4  ✓ ✓ ✓ ✓ ◐ ·    –     –  Saw guard')
})

test('an empty board prints every section with its empty line, a missing data file says so, and a lane with no worktree is left out', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toBe([
    `CONVEYOR${' '.repeat(100 - 8 - 23)}today $0.00  ● buildbox`,
    `weekly limit not read${' '.repeat(100 - 21 - 20)}0 on belt · 0 queued`,
    'judge declined no findings today',
    '', 'NEEDS YOU  nothing',
    '', `ON THE BELT${' '.repeat(100 - 11 - 22)}bookstore · 0 building`, '  the belt is empty',
    '', 'QUEUE', '  the queue is empty',
    '', 'LANDED TODAY', '  nothing landed today',
    '', 'FAST LANE      nothing open',
  ].join('\n'))
})

test('a snapshot that cannot be read is one plain line in /units and the pane', async ($, on) => {
  const w = world(on, 'main', answer(null, 'host\tbuildbox\tssh\t255'), { [LIMIT]: limitJson(34, '2026-11-12T00:00:00Z') })
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toBe(CANNOT)
  expect(await draw($, 'Pane')).toBe(CANNOT)
})

test('a fetch that fails or prints nothing readable is the same one line, never an earlier board', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toMatch(/\nON THE BELT +bookstore · 1 building\n/)
  w.fetchRc = 3
  await units($)
  await w.clock.settle()
  expect(await units($)).toBe("units: the Conveyor snapshot cannot be read (the fetch did not run)")
  w.fetchRc = 0
  w.fetch = answer('null')
  await w.clock.settle()
  await units($)
  await w.clock.settle()
  expect(await units($)).toBe('units: the Conveyor snapshot cannot be read (buildbox gave no snapshot)')
  expect(await draw($, 'Pane')).not.toContain('ON THE BELT')
})

test('the pane shows the board in short form', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  await start($, 'main')
  await units($)
  const pane = await draw($, 'Pane')
  for (const part of ['1 ON BELT · 1 READY · 0 WAITING · 1 NEEDS YOU', 'NEEDS YOU (1)', '◆ #3861 Fast lane · your yes: Staff land a lane change as a card.', 'BUILD MATRIX', 'WORKER ACTIVITY',
    'PICK ORDER', '1 ready', 'LANDED TODAY · 1', '1 most recent of 1', 'FAST LANE      nothing open']) expect(pane).toContain(part)
  // The Research lane has no worktree here, so the pane leaves it out.
  expect(pane).not.toContain('RESEARCH LANE')
  expect(w.opened).toEqual(['units'])
})

// Bug it catches (#355): /units drew a band above the prompt and a status line; only the pane stays, with any setting.
test('no setting draws a /units band above the prompt or a status line', { options: { band: 'on', pane: 'on', status: 'on' } }, async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  // 'engine' is the test's own row beneath the plugin's: nothing of /units stands above it.
  expect(await draw($, 'AbovePrompt')).toBe('engine')
  expect(w.status).toEqual([])
})

// Bug it catches (#286): the pane drew at 72 columns at most, so a wide pane cut titles and narrowed the track, and a
// render with no bodyColumns (a surface that gives the pane's size as viewport) fell back to the 56-column layout.
test('the pane draws at the width it is given, over 72 too, from bodyColumns or else viewport, and at 56 with neither', async ($, on) => {
  const title = 'Benchmark: run SWE-bench Verified on the engine and chart each card next to the last run'
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: i < 2 ? 'done' : i === 2 ? 'now' : 'todo', sec: i < 2 ? 60 : null }))
  const card = { ...BELT, title, track: { steps, at: 2, label: 'fixing', since: ago(1), reason: null, files: null } }
  world(on, 'main', answer(snapshot({ belt: [card] })))
  await start($, 'main')
  await units($)
  const at = (size: object) => draw($, 'Pane', { title: 'Conveyor', isFocused: false, placement: 'dock', ...size })
  for (const wide of [await at({ bodyColumns: 120 }), await at({ viewport: { columns: 120, rows: 40 } })]) {
    expect(wide).toContain(title)
    expect(wide).toContain('✓ ✓ ◐ · · ·')
    // The head row is padded to the pane width and ends at the day's spend: its length is the width the pane drew at.
    expect(wide.match(/^.*?DAY SPEND \$\d+\.\d\d/)?.[0]).toHaveLength(120)
  }
  // At 56 columns the matrix row ends in the title, cut with … to the row's free width (#603).
  const narrow = await at({})
  expect(narrow).toMatch(/ +– +–  Benchmark: run[^…]*…/)
  expect(narrow).not.toContain(title)
  expect(narrow).toContain('✓ ✓ ◐ · · ·')
  expect(narrow.match(/^.*?DAY SPEND \$\d+\.\d\d/)?.[0]).toHaveLength(56)
})

// The pane's On the belt tab (tab 'belt') or Board tab ('rest') for a snapshot (with these notes added) at a width, in
// pane order: its lines (paneParts) through the pane's own draw, as each Progress's props and each Text's text and
// colour, row by row (rows) and all together; desktop: each line as the pane hands it to Desktop (onDesktop). The
// kit's mounted tree draws each Progress as Box and Text, and a spinner's colour is not in that tree, so the case
// reads the parts the mod hands the engine.
type Drawn = { progress?: Record<string, unknown>; text?: string; color?: string }
const paneDrawn = (snap: string, w: number, notes: string[] = [], desktop = false, tab: 'belt' | 'rest' = 'belt') => {
  const b = boardOf(parseFetch(answer(snap)))
  const s: State = { now: NOW, ...b, notes: [...b.notes, ...notes], limit: null, fast: { state: 'unread' }, research: { state: 'none' } }
  const Text = (p: object) => ({ type: 'Text', props: p })
  const Progress = (p: object) => ({ type: 'Progress', props: p })
  const rows: Drawn[][] = paneParts(s, w, 0)[tab].map((l, i) => (drawLine(Text, desktop ? onDesktop(l) : l, `p${i}`, undefined, undefined, Progress) as any[]).map(x => {
    const { key: _k, children, ...p } = x.props ?? {}
    return x.type === Progress || x.type === 'Progress' ? { progress: p } : { text: [children].flat().join(''), color: p.color }
  }))
  const parts = rows.flat()
  return { rows, progress: parts.flatMap(x => (x.progress ? [x.progress] : [])), texts: parts.flatMap(x => (x.text === undefined ? [] : [{ text: x.text, color: x.color }])) }
}
const progressOf = (snap: string, desktop = false) => paneDrawn(snap, 72, [], desktop).progress
// Bugs it catches (#2866, #2877): a belt card drew its step as still text, so a card that works and a stuck one looked
// alike; then it drew two Progress runs, each labelled with the step, so the terminal showed the name twice
// (`RevieReview`). On the terminal each card that runs draws one spinner (a Progress with no value) labelled with its
// step name once and its place in the steps; on Desktop one native bar of its steps done, labelled with the step name,
// and no spinner. Both in the warning colour once the step has run 10 minutes (the slow card: 11); a card whose step
// the snapshot does not name draws neither.
test('a belt card draws one step spinner on the terminal and one step bar on Desktop, in the warning colour after 10 minutes', () => {
  const review = { ...BELT, card: 'c4-3864', issue: 3864, step: 'review', review: 1, stepAt: ago(2) }
  const slow = { ...BELT, stepAt: ago(11) }
  const unknown = { ...BELT, card: 'c6-3866', issue: 3866, step: '', stepAt: null }
  const snap = snapshot({ belt: [review, slow, unknown] })
  expect(progressOf(snap), 'terminal').toEqual([{ label: 'Review · step 2 of 6 · round 1' }, { label: 'Build · step 1 of 6', color: 'warning' }])
  expect(progressOf(snap, true), 'desktop').toEqual([
    { label: 'Review', value: 1, max: 6, valueText: 'step 2 of 6 · round 1' },
    { label: 'Build', value: 0, max: 6, valueText: 'step 1 of 6', color: 'warning' },
  ])
  // The slow card's text bar is in the warning colour too; the other card's bar keeps WORKER ACTIVITY's colours.
  const bars = paneDrawn(snap, 72).texts.filter(t => /^[▰▱]+$/.test(t.text))
  expect(bars.map(t => [t.text, t.color])).toEqual([['▰▰', 'claude'], ['▱▱▱▱▱▱▱▱', 'inactive'], ['▱▱▱▱▱▱▱▱▱▱', 'warning']])
})

// A snapshot track of the six steps from their states, at the step given; since: when the step's live part (a proof) began.
const beltTrack = (states: string[], at: number, since: string) => ({ steps: ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: states[i], sec: null })), at, label: 'testing', since, reason: null, files: null })
// Bugs it catches: the bar counted every step before the current one as done, so a Test that runs before the first
// Review (Review and Fix still to come) read step 4 of 6, not step 2; and the colour went by the track's since (a proof
// that began 1 minute ago) in place of stepAt (11 minutes ago), so a slow step showed no warning.
test('a belt card\'s step bar counts only the steps its track marks done, and its colour goes by stepAt', () => {
  const snap = snapshot({ belt: [{ ...BELT, step: 'tests', stepAt: ago(11), track: beltTrack(['done', 'todo', 'todo', 'now', 'todo', 'todo'], 3, ago(1)) }] })
  expect(progressOf(snap)).toEqual([{ label: 'Test · step 2 of 6', color: 'warning' }])
  expect(progressOf(snap, true)).toEqual([{ label: 'Test', value: 1, max: 6, valueText: 'step 2 of 6', color: 'warning' }])
})

// Bug it catches: a card that waits for your decision (its step todo), for another card to land (waitsOn), or whose
// Push failed drew a running spinner, so it looked like a card that works. Each draws its step as plain text with its
// text bar on the terminal, and its native bar on Desktop, with no spinner.
test('a belt card that waits or whose Push failed draws its step line with no spinner', () => {
  const decision = { ...BELT, stepAt: ago(1), track: beltTrack(['todo', 'todo', 'todo', 'todo', 'todo', 'todo'], 0, ago(1)) }
  const waits = { ...BELT, card: 'c4-3864', issue: 3864, step: 'landing', stepAt: ago(1), waitsOn: { card: 'c5-3865', issue: 3865 } }
  const failed = { ...BELT, card: 'c6-3866', issue: 3866, step: 'push', stepAt: ago(1), track: beltTrack(['done', 'done', 'skipped', 'done', 'done', 'failed'], 5, ago(1)) }
  const snap = snapshot({ belt: [decision, waits, failed] })
  const term = paneDrawn(snap, 72)
  expect(term.progress, 'terminal').toEqual([])
  expect(term.rows.map(r => r.map(x => x.text).join('')).filter(l => / · step /.test(l)), 'terminal step lines')
    .toEqual([' Build · step 1 of 6  ▱▱▱▱▱▱▱▱▱▱', ' Land · step 5 of 6  ▰▰▰▰▰▰▰▱▱▱', ' Push · step 6 of 6  ▰▰▰▰▰▰▰▰▱▱'])
  expect(progressOf(snap, true), 'desktop').toEqual([
    { label: 'Build', value: 0, max: 6, valueText: 'step 1 of 6' },
    { label: 'Land', value: 4, max: 6, valueText: 'step 5 of 6' },
    { label: 'Push', value: 5, max: 6, valueText: 'step 6 of 6' },
  ])
})

// Bug it catches: a card of a project with the rule Skip the Test step on counted six steps, a Test step it never runs.
test('a belt card of a project that skips Test counts five steps in its step line', () => {
  const snap = snapshot({ testSkip: true, belt: [{ ...BELT, step: 'landing', stepAt: ago(1) }] })
  expect(progressOf(snap)).toEqual([{ label: 'Land · step 4 of 5' }])
  expect(progressOf(snap, true)).toEqual([{ label: 'Land', value: 3, max: 5, valueText: 'step 4 of 5' }])
})

// Bug it catches (#2877): the step line drew the step name twice and wrapped its last letter (`RevieReview`, then a
// lone `w`), and its bar dropped to a line of its own. A running card's step line is one row: one Progress with no
// value (the terminal draws a spinner and a space before its label: 3 columns more than the label, by the issue's
// count of the wrap) holding the step name once, then two spaces and a 10-cell bar, no wider than the pane. At 34
// columns the text is cut and the bar stays whole; at 18 a bar would leave no room for the step name, so it goes.
test('a running belt card\'s step line is one spinner with the step name once and a whole 10-cell bar, within the pane width', () => {
  const snap = snapshot({ belt: [{ ...BELT, step: 'review', review: 1, stepAt: ago(2) }] })
  for (const [w, label, bar] of [[100, 'Review · step 2 of 6 · round 1', '  ▰▰▱▱▱▱▱▱▱▱'], [60, 'Review · step 2 of 6 · round 1', '  ▰▰▱▱▱▱▱▱▱▱'],
    [34, 'Review · step 2 of…', '  ▰▰▱▱▱▱▱▱▱▱'], [18, 'Review · step …', '']] as const) {
    const rows = paneDrawn(snap, w).rows.filter(r => r.some(x => x.progress))
    expect(rows.length, `width ${w}: the rows with a Progress`).toBe(1)
    const [first, ...rest] = rows[0] ?? []
    expect(first?.progress, `width ${w}: the row's first part`).toEqual({ label })
    expect(label.split('Review').length - 1, `width ${w}: the step name in the label`).toBe(1)
    expect(rest.map(x => x.text ?? 'a second Progress').join(''), `width ${w}: the row after the spinner`).toBe(bar)
    expect(cols(label) + 3 + cols(bar), `width ${w}: the row's width on the terminal`).toBeLessThanOrEqual(w)
  }
})

// Bugs it catches (#2866): the rebuilding note looked the same while a build ran and while none ran (a stuck rebuild),
// so the reader could not tell the two apart; and a card that only waited (for its CLI seat or another card), which
// the loop counts in building and in waitingCount, made the note spin with no card at work. While the note's
// project's loop builds (health.building, or recordsNow's count while the snapshot is behind: the note says counts are
// live, less the waiting count) it is a Progress with no value labelled with its text; with no build, only waiting
// cards, a stopped loop, or a note of a project with no loop in the snapshot, it is the note's text in the warning
// colour and no Progress. The pane is 100 columns, so no note wraps.
test('the rebuilding note is a Progress while a build runs and plain warning text with no Progress while none runs', () => {
  const note = rebuildingNote('bookstore', 27 * 60), other = rebuildingNote('bakery', 5 * 60)
  const drawn = (over: object) => paneDrawn(snapshot(over), 100, [note, other], false, 'rest')
  const plainNote = (d: ReturnType<typeof paneDrawn>, n: string) => d.texts.some(t => t.text === n && t.color === 'warning')
  for (const [why, over] of [['health.building 1', { health: { loop: true, building: 1 } }], ['recordsNow 2 while behind', { health: { loop: true, building: 0 }, recordsNow: { building: 2 } }],
    ['building 2, 1 of them waiting', { health: { loop: true, building: 2, waitingCount: 1 } }]] as const) {
    const d = drawn(over)
    expect(d.progress, why).toEqual([{ label: note }])
    expect(plainNote(d, note), `${why}: the note drawn as text too`).toBe(false)
    expect(plainNote(d, other), `${why}: the note of a project with no loop`).toBe(true)
  }
  for (const [why, over] of [['health.building 0', { health: { loop: true, building: 0 } }], ['recordsNow 0 while behind, the kept snapshot 2', { health: { loop: true, building: 2 }, recordsNow: { building: 0 } }],
    ['the one card building waits for its CLI seat', { health: { loop: true, building: 1, waitingCount: 1 } }],
    ['recordsNow 1 while behind, that card waiting', { health: { loop: true, building: 0 }, recordsNow: { building: 1, waitingCount: 1 } }],
    ['a stopped loop', { health: { loop: false, building: 1 } }], ['no health', {}]] as const) {
    const d = drawn(over)
    expect(d.progress, why).toEqual([])
    expect(plainNote(d, note), why).toBe(true)
    expect(plainNote(d, other), why).toBe(true)
  }
})
// Bug it catches: the pane drew the rebuilding note at the end of the Board tab, under LANDED TODAY, where the live
// belt mockup puts it on the line right above BUILD MATRIX; a note of another kind stays at the end.
test('the rebuilding note is the line right above BUILD MATRIX and another note stays under LANDED TODAY', () => {
  const note = rebuildingNote('bookstore', 27 * 60), other = 'units: the bakery snapshot cannot be read'
  const { rows } = paneDrawn(snapshot({ health: { loop: true, building: 1 } }), 100, [other, note], false, 'rest')
  const at = (re: RegExp) => rows.findIndex(r => re.test(r.map(x => x.text ?? x.progress?.label ?? '').join('')))
  expect([at(/^BUILD MATRIX/) - at(/snapshot is rebuilding/), at(/cannot be read/) > at(/^LANDED TODAY/)], 'the rows from the note to BUILD MATRIX, and the other note under LANDED TODAY')
    .toEqual([1, true])
})

// Bugs it catches: the pane drew no ON THE BELT, so the step parts never reached a surface; and (#2877) Desktop drew
// the terminal's step line, a spinner and a text bar, in place of its one native bar. Mounted on each surface, the
// pane's rows are read from its Box tree (the kit keeps a terminal Progress as its own node, with its text only in its
// row's Box): on the terminal the step row is one Progress (`Running…`, the engine's text for a Progress with no
// value) holding the step text, then the text bar; on Desktop it is the bar's label and value text, with no spinner
// and no text bar. The step row comes under the card's title row, in the On the belt tab.
test('the pane\'s On the belt tab draws ON THE BELT with each card\'s step line, as a spinner and text bar on the terminal and one bar on Desktop', async ($, on) => {
  world(on, 'main', answer(snapshot({ belt: [{ ...BELT, step: 'review', review: 1 }] })))
  await start($, 'main')
  await units($)
  await key($, '3')
  const rows: Record<string, PaneBox[]> = {}
  for (const surface of ['terminal', 'desktop']) {
    const ui = await ($ as any).ui.mount({ plugin: 'conveyor-belt', surface, component: 'Pane', requestId: 'units', props: { title: 'Conveyor', isFocused: false, bodyColumns: 72, placement: 'dock' } })
    rows[surface] = ((await ui.findAll({ type: 'Box' })) as PaneBox[]).filter(b => /^p\d+$/.test(String(b.key)))
    await ui.unmount()
  }
  for (const [surface, step] of [['terminal', 'Review · step 2 of 6 · round 1 Running…  ▰▰▱▱▱▱▱▱▱▱'], ['desktop', 'Review step 2 of 6 · round 1']] as const) {
    const texts = (rows[surface] ?? []).map(b => b.text)
    const at = (re: RegExp) => texts.findIndex(t => re.test(t))
    expect(texts.filter(t => /step 2 of 6/.test(t)), `the ${surface} pane's step rows`).toEqual([step])
    expect([at(/^ON THE BELT/) >= 0 && at(/^ON THE BELT/) < at(/#3863 Rebuild the dashboard/), at(/#3863 Rebuild the dashboard/) + 1 === at(/step 2 of 6/)],
      `the ${surface} pane's order: head, title row, step row`).toEqual([true, true])
  }
  const termRow = (rows.terminal ?? []).find(b => /step 2 of 6/.test(b.text))
  expect(kids(termRow ?? {}).map(c => c.type), 'the terminal step row\'s parts').toEqual(['Progress', 'Text', 'Text', 'Text'])
})

// Bug it catches (#2877): a belt card's title line that cuts or pushes out its cost, `$3.48` drawn as `$3.4`. At the
// pane's full width of 60 the title row must end in the whole ` $3.48` and fit in the 60, as must every body row
// (p<n>). The live pane's cut has a cause outside this tree, found and fixed apart. A row's width is as the terminal draws it: a Progress is its label and 3 columns (as the
// step line test counts), a Button its `[ label ]`.
test('on the terminal a belt card\'s title line at the pane\'s width keeps its whole $3.48', async ($, on) => {
  world(on, 'main', answer(snapshot({ belt: [{ ...BELT, usd: 3.48, reading: true }] })))
  await start($, 'main')
  await units($)
  await key($, '3')
  const W = 60
  const ui = await ($ as any).ui.mount({ plugin: 'conveyor-belt', surface: 'terminal', component: 'Pane', requestId: 'units', props: { title: 'Conveyor', isFocused: false, bodyColumns: W, placement: 'dock' } })
  const boxes = (await ui.findAll({ type: 'Box' })) as PaneBox[]
  await ui.unmount()
  const textOf = (n: PaneNode): string => (n.children ?? []).map(c => (typeof c === 'string' ? c : textOf(c as PaneNode))).join('')
  const width = (row: PaneBox) => kids(row).reduce((n, k) => n + (k.type === 'Progress' ? cols(String(k.props?.label ?? '')) + 3
    : k.type === 'Button' ? cols(`[ ${String(k.props?.label ?? '')} ]`) : cols(textOf(k))), 0)
  const body = boxes.filter(b => /^p\d+$/.test(String(b.key)))
  const title = body.find(b => b.text.includes('#3863'))
  // The On the belt tab's rows: the head, the card's title row and its step row.
  expect(body.length, 'the terminal pane\'s body rows').toBe(3)
  expect(body.filter(b => width(b) > W).map(b => `${width(b)}: ${b.text}`), 'the terminal body rows wider than the pane').toEqual([])
  expect([title?.text.endsWith(' $3.48'), title ? width(title) <= W : false], `the terminal title row: ${title?.text}`).toEqual([true, true])
})

// Bug it catches (#2877): ON THE BELT was a section of the Board tab, its head put every project's counts in one
// bracket that wrapped mid-phrase, and the cards of all projects were one list, so nothing marked where one project's
// cards ended. Now it is a tab of its own (key 3, its label counts the cards), with a section head per project as
// BUILD MATRIX draws them: the own project (gadgetlab, second in the host file) first, its slots on the right, a
// blank line between two projects, and each card under its own project's head. A project with no card (toolshed) has
// no head: one dim line with its slots after the last head (a tab that dropped it hid that the project is idle).
test('on the terminal the On the belt tab (key 3) has a head per project, own project first, each card under its head; the Board tab has no ON THE BELT', async ($, on) => {
  const idle = 'toolshed\t{"needsYou":{"waiting":[],"blocked":[]},"belt":[],"queue":{"next":[],"held":{}},"landed":[],"health":{"loop":true,"state":"running","building":0,"builderCap":2},"cost":{"today":0}}\n'
  world(on, 'main', TWO_PROJECTS.replace('\t/r/HOME\tbakery\n', '\t/r/HOME\tgadgetlab\n') + idle)
  await start($, 'main')
  await units($)
  expect((await paneLines($, 120)).filter(l => l.includes('On the belt')), 'the tab line on the Board tab').toEqual([' Board  1 [ Actions ] 2 [ On the belt · 2 ] 3 [ Needs you · 0 ] 4 [ Landed · 0 ] 5'])
  const board = await paneLines($, 72)
  // A belt title line reads `#7 Gear…`; a BUILD MATRIX row has its steps between the ID and the title.
  expect(board.filter(l => /ON THE BELT|#12 Bread|#7 Gear/.test(l)), 'ON THE BELT and its cards\' title lines on the Board tab').toEqual([])
  expect(board.some(l => l.startsWith('BUILD MATRIX')), 'the Board tab keeps BUILD MATRIX').toBe(true)
  expect(await key($, '3'), 'a tab Button with the hotkey 3').toBe(true)
  expect((await paneLines($, 120)).filter(l => l.includes('On the belt')), 'the tab line on the On the belt tab').toEqual(['[ Board ] 1 [ Actions ] 2  On the belt · 2  3 [ Needs you · 0 ] 4 [ Landed · 0 ] 5'])
  const belt = await paneLines($, 72)
  const head = (right: string) => `ON THE BELT${' '.repeat(72 - 11 - right.length)}${right}`
  const at = (re: RegExp) => belt.findIndex(l => re.test(l))
  const [own, ownCard, other, otherCard] = [at(/^ON THE BELT .*gadgetlab/), at(/#7 Gear ratio chart/), at(/^ON THE BELT .*bakery/), at(/bakery#12 Bread oven timer/)]
  expect([belt[own], belt[other]], 'the two heads').toEqual([head('gadgetlab · 1 building'), head('bakery · 1 building')])
  expect([own < ownCard, ownCard < other, belt[other - 1], other < otherCard], 'own head, its card, a blank line, the other head, its card')
    .toEqual([true, true, ' ', true])
  const toolshed = at(/toolshed/)
  expect([belt[toolshed], toolshed > otherCard, belt.filter(l => /^ON THE BELT .*toolshed/.test(l))], 'the idle project\'s dim line after the last head, and no head of its own')
    .toEqual(['  toolshed 0/2 slots', true, []])
  // Bug it also catches: the idle line drawn twice, or bright like a card's row: the tab has one toolshed run, dim.
  const ui = await mountPane($, { ...PANE, bodyColumns: 72 })
  const idleRuns = ((await ui.findAll({ type: 'Text' })) as Found[]).filter(t => t.text.includes('toolshed'))
  await ui.unmount()
  expect(idleRuns.map(t => [t.text, t.props.dimColor]), 'each run of the On the belt tab that names toolshed, with its dimColor').toEqual([['  toolshed 0/2 slots', true]])
  expect(belt.filter(l => l.startsWith('BUILD MATRIX')), 'BUILD MATRIX on the On the belt tab').toEqual([])
})

// A node of the mounted pane's tree, as findAll gives it: `children` are its nested nodes, with their keys in props.
type PaneNode = { type?: string; props?: Record<string, unknown>; children?: unknown[] }
type PaneBox = PaneNode & { key: string | undefined; text: string }
const kids = (n: PaneNode) => (n.children ?? []).filter((c): c is PaneNode => typeof c === 'object' && c !== null)
// A tab picked by a click in a pane too narrow for the five tabs (72 columns): `+4 more`, then the tab under it.
const clickTab = async (ui: any, t: string) => {
  await ui.press({ key: 'tab-more' })
  await ui.press({ key: `tab-${t}` })
}
// A node's type, key and flexDirection, and all its children's down to each run, overflowY and text left out. Each run
// keeps its type, so a Text drawn as a Progress (or as Desktop's form of one, a bar Box) is a difference. The FULL
// Board tab draws no Progress on either surface: a belt card's step bar has its own case. Every Box is compared.
const shape = (n: PaneNode): unknown => [n.type, n.props?.key, n.props?.flexDirection, kids(n).map(shape)]
const loadFull = async ($: any, on: On) => {
  world(on, 'main', answer(FULL))
  await start($, 'main')
  await units($)
}
// A person's way back to Board after a scroll, on the terminal pane drawn with props, its world loaded: the window at
// the offset offsetOf gives for the Board rows (bodyRows 5), 2, PgUp to Actions' top (a redraw at offset 0), then 1.
// It gives the Board rows (each `p<n>` Box) before and after; log (logLines, on before the test's first $) holds the
// pane's log line of each refused move.
const logLines = (on: On) => {
  const logs: string[] = []
  // The pane asks after the tab's update, not within the press: each log line settles the barrier the test awaits.
  let heard = () => {}
  on('ui.log', (_, e) => (logs.push(e.text), heard(), { value: undefined }))
  return { logs, logged: () => new Promise<void>(r => (heard = r)) }
}
const boardAgain = async ($: any, { logs, logged }: ReturnType<typeof logLines>, props: Record<string, unknown>, offsetOf: (rows: PaneBox[]) => number) => {
  const ui = await mountPane($, props)
  const rows = async () => ((await ui.findAll({ type: 'Box' })) as PaneBox[]).filter(b => /^p\d+$/.test(String(b.key)))
  const board = await rows()
  await ui.redraw({ ...props, scroll: { offset: offsetOf(board), bodyRows: 5 } })
  // At 72 and 24 columns the tab Buttons sit under `+4 more`: a direct press on `tab-actions` finds no Button.
  let line = logged()
  await clickTab(ui, 'actions')
  await line
  await ui.redraw({ ...props, scroll: { offset: 0, bodyRows: 5 } })
  line = logged()
  await clickTab(ui, 'board')
  await line
  const back = await rows()
  await ui.unmount()
  return { board, back, logs }
}
// The pane on one surface: its outer column Box (root), the Box keyed body and each Box that carries overflowY.
const paneBoxes = async ($: any, surface: 'terminal' | 'desktop') => {
  const ui = await $.ui.mount({ plugin: 'conveyor-belt', surface, component: 'Pane', requestId: 'units', props: { title: 'Conveyor', isFocused: false, bodyColumns: 72, placement: 'dock' } })
  const boxes = (await ui.findAll({ type: 'Box' })) as PaneBox[]
  await ui.unmount()
  const [root] = boxes
  if (!root) throw new Error(`the ${surface} pane drew no Box`)
  return { root, body: boxes.find(b => b.key === 'body'), scrolls: boxes.filter(b => 'overflowY' in (b.props ?? {})), feet: boxes.filter(b => /^f\d+$/.test(String(b.key))).map(b => b.text) }
}

// Bug it catches: on the terminal the pane was one column with no part that scrolls, so the last rows of a Board tab
// longer than the window never showed. The head and the tab row stay put; all under them is one overflowY Box.
test('on the terminal the part under the tab row is one Box with overflowY="scroll"', async ($, on) => {
  await loadFull($, on)
  const { root, body, scrolls } = await paneBoxes($, 'terminal')
  expect(scrolls.map(b => [b.key, b.props?.overflowY]), 'the Boxes with overflowY on the terminal').toEqual([['body', 'scroll']])
  // The outer column's own children: the head rows, then the tab row, then the scroll Box, then only its footer line
  // (the test below), so the head and the tabs sit outside the part that scrolls.
  const top = kids(root)
  const scroll = top[top.length - 2]
  const tabs = top[top.length - 3]
  expect(top.slice(0, -3).map(c => String(c.props?.key)), 'the head rows above the tabs').toEqual(top.slice(0, -3).map((_, i) => `t${i}`))
  expect(top.length > 3 && JSON.stringify(tabs).includes('tab-more'), 'the tab row is the child before the scroll Box').toBe(true)
  expect([scroll?.props?.key, scroll?.props?.overflowY, top[top.length - 1]?.props?.key], 'the last two children of the pane').toEqual(['body', 'scroll', 'foot'])
  expect(body?.text, 'the scroll Box holds the Board tab').toMatch(/BUILD MATRIX[^]*LANDED TODAY/)
})

// Bug it catches: the Desktop Code tab got overflowY, which is terminal only (Desktop scrolls the whole pane), or a
// tree other than the terminal's (a Box more or less at any depth, such as an empty Box in a Board row, the body Box
// in another place, or a root that is a row and lays the head, the tabs and the body side by side).
test('on Desktop the pane draws the same tree with no overflowY', async ($, on) => {
  await loadFull($, on)
  const desk = await paneBoxes($, 'desktop')
  const term = await paneBoxes($, 'terminal')
  expect(desk.scrolls.map(b => b.key), 'the Boxes with overflowY on Desktop').toEqual([])
  expect([desk.root.type, desk.root.props?.flexDirection], 'the Desktop pane root').toEqual(['Box', 'column'])
  // The whole tree, from the outer column to each run of each row: a Box more or less at any depth is a difference.
  // The terminal's scroll footer (the test below) is the one part Desktop leaves out, and the tab row the one part
  // Desktop draws its own way (a segmented row: its own case, #2868).
  const but = (root: PaneNode, ...left: string[]) => ({ ...root, children: kids(root).filter(c => !left.includes(String(c.props?.key))) })
  expect(shape(but(desk.root, 'tabs')), 'the Desktop tree against the terminal tree').toEqual(shape(but(term.root, 'foot', 'tabs')))
  expect(desk.body?.text, 'the body Box holds the Board tab').toMatch(/BUILD MATRIX[^]*LANDED TODAY/)
  // Bug it also catches: shape() took a Text and a Progress for one run, so a row whose Text was drawn as a Progress
  // (a running mark where the terminal has plain text) still matched.
  const row = (type: string): PaneNode => ({ type: 'Box', props: { flexDirection: 'row' }, children: [{ type, props: { label: 'Board' }, children: ['Board'] }] })
  expect(shape(row('Progress')), 'a row whose Text is a Progress, against the same row with its Text').not.toEqual(shape(row('Text')))
})

// #2880 D2. Bug it catches: the terminal pane gave no hint that its body scrolls with PgUp and PgDn, or put that line
// in the part that scrolls (where it is lost at the top), or drew it on Desktop, where the whole pane scrolls and the
// keys do nothing.
test('on the terminal the line under the scroll body says PgUp PgDn scroll; Desktop has no such line', async ($, on) => {
  await loadFull($, on)
  const term = await paneBoxes($, 'terminal')
  const top = kids(term.root)
  expect(top.slice(-2).map(c => c.props?.key), 'the scroll Box, then the footer, last in the pane').toEqual(['body', 'foot'])
  // At 72 columns the line wraps at a space: its rows, joined again with that space, are the whole line.
  expect(term.feet.join(' '), 'the footer\'s rows').toBe('PgUp PgDn scroll · the tab keeps its place when you go to Actions and back')
  // Bug it also catches: the 74-column line drawn as one row wider than the 72-column pane joins to the same text.
  expect(term.feet.filter(f => cols(f) > 72), 'the footer rows wider than the 72-column pane').toEqual([])
  expect(term.body?.text ?? '', 'the scroll Box itself').not.toContain('PgUp')
  const desk = await paneBoxes($, 'desktop')
  expect([desk.root.text.includes('PgUp'), kids(desk.root).some(c => c.props?.key === 'foot')], 'a footer on Desktop').toEqual([false, false])
})

// #2880 D3. Bug it catches: after a scroll down in the Board tab, 2 (Actions) and then 1 (Board) showed the Board tab
// from the top: a pane that drew each tab's body as a Box of its own (another key) or at another place in the tree
// gives the terminal a new scroll Box, which starts at the top. One mount, so the three trees are one pane's redraws.
test('the Board tab\'s scroll Box keeps its key and place across a switch to Actions and back', async ($, on) => {
  await loadFull($, on)
  const ui = await mountPane($)
  // The root's children by key, and the scroll Box's place among them, its key and what it holds.
  const seen = async () => {
    const boxes = (await ui.findAll({ type: 'Box' })) as PaneBox[]
    const top = boxes[0] ? kids(boxes[0]) : []
    const at = top.findIndex(c => c.props?.overflowY === 'scroll')
    const key = top[at]?.props?.key
    return { keys: top.map(c => String(c.props?.key)), at, key, text: boxes.find(b => b.key === key)?.text ?? '' }
  }
  const board = await seen()
  await clickTab(ui, 'actions')
  const actions = await seen()
  await clickTab(ui, 'board')
  const back = await seen()
  await ui.unmount()
  expect([board.text, actions.text, back.text].map(t => /BUILD MATRIX/.test(t)), 'the tab each tree shows: Board, Actions, Board').toEqual([true, false, true])
  for (const [name, x] of [['Actions', actions], ['Board again', back]] as const) {
    expect([x.key, x.at, x.keys], `the scroll Box's key and place on ${name}, against the Board tab's`).toEqual([board.key, board.at, board.keys])
  }
  expect(board.key, 'the scroll Box\'s key').toBe('body')
})

// Follow-up of #2880's review. Bug it catches: Claude Code keeps one scroll offset for the pane's one scroll Box, so
// after a scroll down on Board, 2, PgUp until Actions reaches the top, and 1, Board showed from the top too: the switch
// changed only the tab. A move asked for as an offset is no fix either: Claude Code clamps it to the layout on screen
// at the request, and with Actions still laid out (it fits: its last offset is 0) Board opened at the top. The pane now
// asks for the key of its saved row, which Claude Code moves to after the tab's own layout. The test kit has no
// implementation of $.ui.scroll that a test hook can answer (every call is refused), so the test reads each request
// from the pane's log of the refused move (the request as asked, its key and block), and finds the asked key's row in
// the Board tree drawn after the switch. Follow-up F1: the log named the row alone, so a request with block 'end'
// (p12 at the window's bottom, not its top) passed; the request is now compared whole.
test('on the terminal Board keeps its scroll place after a scroll to the top in Actions and a switch back', async ($, on) => {
  const log = logLines(on)
  await loadFull($, on)
  const { board, back, logs } = await boardAgain($, log, PANE, () => 12)
  const key = /"key":"(p\d+)"/.exec(logs[1] ?? '')?.[1] ?? ''
  expect(board.length > 17, `the Board tab's rows, enough to scroll to row 12: ${board.length}`).toBe(true)
  expect(logs.map(l => l.replace(/\): .*/, ')')), 'the moves the pane asked for: Actions at its top, then Board with p12 at the window\'s top').toEqual([
    'units: the actions tab did not move to its place ({"to":"start"})',
    'units: the board tab did not move to its place ({"to":{"key":"p12"},"block":"start"})',
  ])
  expect(back.map(b => b.key).indexOf(key), `the row of ${key} in the Board tree drawn after the switch back`).toBe(12)
})

// Issue 1461 (O381). Bug it catches: Claude Code keeps a dock 33 columns wide (body 32), but the pane drew at 40
// columns at least, so every row ran past the dock and wrapped. It draws at the 32 columns it is given.
test('the pane draws at a dock body narrower than 40 columns, at the width it is given', async ($, on) => {
  world(on, 'main', answer(FULL))
  await start($, 'main')
  await units($)
  const pane = await draw($, 'Pane', { title: 'Conveyor', isFocused: false, placement: 'dock', bodyColumns: 32 })
  // The head row is padded to the pane width and ends at the day's spend: its length is the width the pane drew at.
  // At 32 columns the spend has no DAY SPEND label: the label would leave `/units` and the host no room to show whole.
  expect(pane.match(/^ \/units  buildbox +\$\d+\.\d\d/)?.[0], `the head at 32 columns: ${pane.slice(0, 40)}`).toHaveLength(32)
})

// Bug it catches: before the first fetch answers, the pane drew its 36-column waiting line whole in a 32-column dock
// body, so the terminal wrapped it. It is wrapped at its spaces to the body, one row a Text, no word cut.
test('the waiting line before the first fetch is wrapped to a 32-column dock body', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  const ui = await ($ as any).ui.mount({ plugin: 'conveyor-belt', surface: 'terminal', component: 'Pane', requestId: 'units', props: { title: 'Conveyor', isFocused: false, placement: 'dock', bodyColumns: 32 } })
  const rows = ((await ui.findAll({ type: 'Text' })) as { text: string }[]).map(t => t.text)
  // Each Text in a row Box of its own, under one column Box: two Texts in one row Box draw as one 35-column row.
  const boxes = ((await ui.findAll({ type: 'Box' })) as { props: { flexDirection?: string }; text: string }[]).map(b => [b.props.flexDirection, b.text])
  await ui.unmount()
  expect(rows).toEqual(['units: reading the Conveyor', 'snapshot'])
  expect(boxes).toEqual([['column', 'units: reading the Conveyorsnapshot'], ['row', 'units: reading the Conveyor'], ['row', 'snapshot']])
  release()
  await w.clock.settle()
})

test('main fetches at the start and once a minute', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  expect(fetches(w).length).toBe(2)
  await w.clock.advance(60_000)
  await units($)
  await w.clock.settle()
  expect(fetches(w).length).toBe(4)
})

// With no live feed, the fetch's short check runs every 5 s. Bug it catches: a card that went on the belt showed only
// at the next minute's fetch, and then from a kept snapshot older than the change; or each check ran a whole fetch.
test('with no feed, a record whose check moved is fetched at once with its snapshot fresh; a check with nothing moved fetches nothing', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  let stamp = 'stamps\tlocal\nbookstore\t4294967295 0\n'
  const base = w.run
  w.run = (argv, cwd) => {
    if (argv[2] !== 'stamp') return base(argv, cwd)
    w.runs.push({ argv: [...argv], cwd })
    return { value: { exitCode: 0, stdout: stamp, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  }
  await start($, 'main')
  await w.clock.settle()
  await w.clock.advance(10_000)
  await w.clock.settle()
  // The opening fetch's own check, then one every 5 s.
  expect(checks(w).length).toBe(3)
  expect(fetches(w).map(r => r.argv.slice(2))).toEqual([[]])
  // A start line in bookstore's cards.jsonl moves its checksum: the next check fetches it, asking for a fresh snapshot.
  stamp = 'stamps\tlocal\nbookstore\t3962379231 20\n'
  w.fetch = answer(snapshot({ belt: [BELT] }))
  await w.clock.advance(5000)
  await w.clock.settle()
  expect(fetches(w).map(r => r.argv.slice(2))).toEqual([[], ['fresh', 'bookstore']])
  expect(await draw($, 'Pane')).toContain('#3863')
})

// Bug it catches: the first check only took the checksums to compare with later, so a record that changed between the
// opening fetch and that check was not fetched until the minute's fetch.
test('with no feed, a record that changed after the opening fetch and before the first check is fetched fresh', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  let stamp = 'stamps\tlocal\nbookstore\t4294967295 0\n'
  const base = w.run
  w.run = (argv, cwd) => {
    if (argv[2] !== 'stamp') return base(argv, cwd)
    w.runs.push({ argv: [...argv], cwd })
    return { value: { exitCode: 0, stdout: stamp, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  }
  await start($, 'main')
  await w.clock.settle()
  expect(fetches(w).map(r => r.argv.slice(2))).toEqual([[]])
  stamp = 'stamps\tlocal\nbookstore\t3962379231 20\n'
  w.fetch = answer(snapshot({ belt: [BELT] }))
  await w.clock.advance(5000)
  await w.clock.settle()
  expect(fetches(w).map(r => r.argv.slice(2))).toEqual([[], ['fresh', 'bookstore']])
})

// Bug it catches: the age note was counted when the fetch ran, so a snapshot 59 s old then never said it was over a
// minute old until the next fetch.
test('a kept snapshot 59 s old at the fetch says its age once the clock passes a minute, with no new fetch', async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ snapshotAt: new Date(NOW - 59_000).toISOString() })))
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).not.toContain('snapshot is')
  await w.clock.advance(2000)
  expect(await units($)).toContain('units: the bookstore snapshot is 1m old')
})

// Issue 1461 (B-R442). Bug it catches: the 5 s check skipped only while a poll was queued, not while it ran, so it ran
// beside a slow opening fetch; on an engine pinned before the check, whose fetch script runs the whole snapshot for
// `stamp` too, the two built every record's snapshot at once. The fetch here holds (a slow host): the opening fetch
// and the checksums it takes as it starts run, and no check beside them. It also catches the checksums taken before
// the fetch, not beside it: a host that does not answer was then waited for twice before /units said so.
test('with no feed, the 5 s check does not run while a fetch is still out', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'main')
  await w.clock.advance(5000)
  await w.clock.advance(5000)
  expect(fetches(w).length).toBe(1)
  expect(checks(w).length).toBe(1)
  w.hold = undefined
  release()
  await w.clock.settle()
})

// Bug it catches: an install older than the check takes `stamp` for a whole fetch, so every 5 s ran one.
test('a fetch that prints no stamps (an older install) is checked once, then only the minute\'s fetch runs', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  await start($, 'main')
  await w.clock.settle()
  await w.clock.advance(20_000)
  await w.clock.settle()
  expect(checks(w).length).toBe(1)
})

// Bug it catches: with no feed, the opening fetch took the checksums (`stamp`) beside it from any fetch script; one
// older than the check (an engine pinned before it) runs the whole snapshot for `stamp`, so two built every record's
// snapshot at once. Its script has no `stamp`: the fetch runs alone, held here (a slow host), and no check ever runs.
// The old script is the pinned install's and the plugin copy knows `stamp`: it also catches the script read from the
// plugin copy while the fetch runs from the install.
test('with no feed, a fetch script with no stamp mode (an older pinned install) is never asked for stamps', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [INSTALL]: NO_STAMP }, true, { HOME })
  w.files.set(`${MAIN}/.conveyor/project.json`, { text: JSON.stringify({ plugin: { commit: COMMIT_A } }), at: 0 })
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'main')
  await w.clock.advance(1000)
  expect(fetches(w).map(r => r.argv[1])).toEqual([INSTALL])
  expect(checks(w).length).toBe(0)
  w.hold = undefined
  release()
  await w.clock.advance(20_000)
  await w.clock.settle()
  expect(checks(w).length).toBe(0)
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
})

// A reload in a running session: the kit loads the module once and has no reload, so the first load is the kit's
// and the reload is this file's own instance of the module, fresh. A reload drops the first load's timers (here every
// wait it has out never resolves) and runs register again with no session.start; the kit's engine gives no $ a module
// can run on, so the fresh instance runs on a $ over the same world: its runs, files and clock, a state of its own.
// options: the plugin's options the reload is given (`pane`: the /config pane option).
const reloaded = (w: World, options: Record<string, string> = {}) => {
  const hooks: { event: string; match?: any; hook: (...a: any[]) => any }[] = []
  loadAgain(((event: string, ...rest: any[]) => {
    hooks.push({ event, match: rest.length > 1 ? rest[0] : undefined, hook: rest.at(-1) })
    return { catch: () => undefined }
  }) as any, options)
  const values = new Map<string, { value: unknown; version: number }>()
  const name = (r: any) => `${r.plugin}/${r.key}/${r.id ?? ''}`
  const file = (path: string) => { const f = w.files.get(path); if (!f) throw new Error(`ENOENT ${path}`); return f }
  // Claude Code's timer: an object with cancel, not a function.
  const every = (ms: number, fn: () => void) => {
    let on = true
    void (async () => { while (on) { await w.clock.sleep(ms); if (on) fn() } })()
    return { cancel: () => { on = false } }
  }
  const $r: any = {
    plugin: { name: 'conveyor-belt', root: '/r/plugin' },
    session: { root: async () => MAIN, id: async () => 'me' },
    // The session's environment, as world() was given it.
    env: { get: async (k: string) => w.env[k] },
    process: { run: async (argv: string[], init?: { cwd?: string }) => (await w.run(argv, init?.cwd)).value },
    fs: {
      stat: async (p: string) => { const f = file(p); return { kind: 'file', size: f.text.length, mtimeMs: f.at, isLink: false } },
      read: async (p: string) => file(p).text,
      list: async (dir: string) => {
        const names = [...w.files].filter(([p]) => p.startsWith(`${dir}/`) && !p.slice(dir.length + 1).includes('/'))
        if (!names.length) throw new Error(`ENOENT ${dir}`)
        return names.map(([p, f]) => ({ name: p.slice(dir.length + 1), kind: 'file', size: f.text.length, mtimeMs: f.at, isLink: false }))
      },
    },
    clock: { now: async () => w.clock.now(), every, after: (ms: number, fn: () => void) => (void w.clock.sleep(ms).then(fn), { cancel: () => undefined }) },
    state: {
      get: async (r: any) => values.get(name(r)) ?? { value: undefined, version: 0 },
      set: async (r: any, value: unknown, o?: { ifVersion?: number }) => {
        const cur = values.get(name(r)) ?? { value: undefined, version: 0 }
        if (o?.ifVersion !== undefined && o.ifVersion !== cur.version) return { isSet: false, version: cur.version }
        values.set(name(r), { value, version: cur.version + 1 })
        return { isSet: true, version: cur.version + 1 }
      },
    },
    command: { register: async (c: { name: string }) => (w.registered.push(c.name), { command: c.name }) },
    ui: {
      open: async (o: { id: string }) => (w.opened.push(o.id), { isPlaced: true }),
      close: async () => undefined,
      toast: async (text: string) => void w.toasts.push(text),
      resolve: () => ({ Box: 'Box', Text: 'Text', Button: 'Button' }),
    },
  }
  const hook = (event: string, match: (m: any) => boolean) => hooks.find(h => h.event === event && match(h.match))!.hook
  return {
    // The board the reloaded load last published: its poll's own state.
    board: () => (values.get('conveyor-belt/state/')?.value as any)?.snap,
    // A state published, as a poll publishes it.
    publish: (s: State) => void values.set('conveyor-belt/state/', { value: s, version: (values.get('conveyor-belt/state/')?.version ?? 0) + 1 }),
    // The pane's tab and whether the tabs under `+<n> more` are shown, as the reloaded load keeps them: undefined when
    // nothing wrote tabsMore, so a test cannot pass on a value no pick wrote.
    tab: () => [values.get('conveyor-belt/tab/')?.value ?? 'board', values.get('conveyor-belt/tabsMore/')?.value],
    // The tabs under `+<n> more` shown or hidden, as a press on that Button stores it.
    setMore: (open: boolean) => void values.set('conveyor-belt/tabsMore/', { value: open, version: (values.get('conveyor-belt/tabsMore/')?.version ?? 0) + 1 }),
    // A key pressed while the pane has the focus: the pane's ui.key hook for it, given the key; `passed on` when it
    // hands the key on.
    key: (k: string, mods = {}) => hook('ui.key', m => m?.component === 'Pane' && m?.requestId === 'units' && m?.key === k)($r,
      { key: k, component: 'Pane', requestId: 'units', ...mods }, async () => 'passed on'),
    // A chord pressed at the prompt (no pane in focus), as Claude Code 2.1.337 raises one that nothing in
    // keybindings.json binds: one key spelled whole (`ctrl+x n`) and no action (a bound chord raises no ui.key). The
    // reload's hook for that key, given the chord; `no hook` when the reload has none for it, so the key goes on.
    chord: (k: string) => {
      const h = hooks.find(x => x.event === 'ui.key' && x.match?.key === k && !x.match?.component)?.hook
      return h ? h($r, { key: k, component: 'Prompt', requestId: 'site:prompt' }, async () => 'passed on') : 'no hook'
    },
    // The pane's focus ring moved to the element keyed `element`: the pane's ui.focus hook, given it.
    focus: (element: string) => hook('ui.focus', m => m?.component === 'Pane' && m?.requestId === 'units')($r,
      { component: 'Pane', requestId: 'units', element, origin: 'keyboard' }, async () => ({})),
    // An atom of the reloaded load, by its key.
    atom: (key: string) => values.get(`conveyor-belt/${key}/`)?.value,
    // The band's render, as each redraw runs it: where a load says what its settings got wrong.
    drawAbove: () => hook('ui.render', m => m?.component === 'AbovePrompt')($r, { component: 'AbovePrompt', surface: 'terminal', props: {} }, async () => ({})),
    drawPane: () => hook('ui.render', m => m?.component === 'Pane')($r, { component: 'Pane', surface: 'terminal', props: { title: 'Conveyor', isFocused: false, bodyColumns: 72, placement: 'dock' } }, async () => ({})),
    units: async (args = '') => (await hook('command.run', m => m?.command === 'units')($r, { command: 'units', args, origin: { kind: 'composer' }, presentation: { layout: 'main', columns: 100 } }, async () => ({ text: 'engine' }))).text as string,
    // The app's right-click menu on the Desktop Code tab: the ContextMenu render hook's Buttons (buttonsIn).
    menu: async () => buttonsIn(await hook('ui.render', m => m?.component === 'ContextMenu')({ ...$r, ui: { ...$r.ui, resolve: () => ({ Box: 'Box', Text: 'Text', Button: 'Button', Link: 'Link' }) } },
      { component: 'ContextMenu', surface: 'desktop', props: {} }, async () => 'passed on')),
  }
}

test('register, session start, a poll publishes; register again with no session start: the next poll still publishes and /units answers with the board', async ($, on) => {
  let reload = 0
  const gated = ((event: string, ...rest: any[]) => {
    if (event !== 'clock.every') return (on as any)(event, ...rest)
    const h = rest.at(-1)
    return (on as any)(event, ...rest.slice(0, -1), async (_$: any, e: any, next: any) => {
      const at = reload
      const r = await h(_$, e, next)
      return at === reload ? r : new Promise(() => {})
    })
  }) as On
  const w = world(gated, 'main', answer(FULL))
  await start($, 'main')
  await w.clock.settle()
  expect(fetches(w).length).toBe(1)
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  expect(await units($)).toMatch(/\nON THE BELT +bookstore · 1 building\n/)
  await w.clock.settle()
  expect(fetches(w).length).toBe(2)

  reload++
  const again = reloaded(w)
  w.fetch = answer(snapshot())
  await w.clock.advance(60_000)
  expect(fetches(w).length).toBe(2)
  await again.drawPane()
  await w.clock.settle()
  expect(fetches(w).length).toBe(3)
  expect(again.board()?.belt).toEqual([])
  w.fetch = answer(FULL)
  await w.clock.advance(60_000)
  expect(fetches(w).length).toBe(4)
  expect(again.board()?.belt).toHaveLength(1)
  const board = await again.units()
  expect(board).toMatch(/\nON THE BELT +bookstore · 1 building\n/)
  expect(board).not.toContain('reading the Conveyor snapshot')
})

// The kit's own load with no session start is what a reload leaves, its state not yet published.
test('a load with no session start finds its checkout itself: the waiting line until its first fetch answers, then the board, polls go on and /units answers with the board', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  expect(await draw($, 'Pane')).toBe('units: reading the Conveyor snapshot')
  expect(w.registered).toEqual(['units'])
  expect(fetches(w).length).toBe(1)
  w.hold = undefined
  release()
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  w.fetch = answer(snapshot())
  await w.clock.advance(60_000)
  expect(fetches(w).length).toBe(2)
  expect(await draw($, 'Pane')).toContain('nothing on the belt')
  expect(await units($)).toContain('the belt is empty')
  await w.clock.settle()
  expect(fetches(w).length).toBe(3)
})

test('a session start after a pane began the load starts nothing again: the board stays and no second fetch is made', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  await start($, 'main')
  expect(fetches(w).length).toBe(1)
  expect(w.registered).toEqual(['units'])
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  await w.clock.advance(60_000)
  expect(fetches(w).length).toBe(2)
})

// a failed begin was tried again on every redraw, each with a git call.
test('a load whose first begin fails begins again at the first render a minute later, not before: /units then registers, fetches and answers with the board', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  const run = w.run
  w.run = (argv, cwd) => {
    if (argv[0] !== 'git') return run(argv, cwd)
    w.run = run
    throw new Error('git failed once')
  }
  expect(await draw($, 'Pane')).toBe('units: reading the Conveyor snapshot')
  await w.clock.settle()
  expect(w.registered).toEqual([])
  expect(fetches(w)).toEqual([])
  const gits = w.runs.length
  await w.clock.advance(59_000)
  await draw($, 'Pane')
  await w.clock.settle()
  expect(w.runs.length).toBe(gits)
  expect(w.registered).toEqual([])
  await w.clock.advance(1000)
  await draw($, 'Pane')
  expect(await units($)).toMatch(/\nON THE BELT +bookstore · 1 building\n/)
  expect(w.registered).toEqual(['units'])
  expect(fetches(w).length).toBeGreaterThan(0)
})

test('a load whose first look at the checkout throws tries again at the pane a minute later: the board, not the waiting line for good', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  const run = w.run
  w.run = (argv, cwd) => {
    if (argv[0] !== 'git') return run(argv, cwd)
    w.run = run
    throw new Error('git did not start')
  }
  expect(await draw($, 'Pane')).toBe('units: reading the Conveyor snapshot')
  await w.clock.settle()
  expect(w.registered).toEqual([])
  await w.clock.advance(60_000)
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  expect(w.registered).toEqual(['units'])
  expect(fetches(w).length).toBe(1)
})

test('a load with no session start outside a checkout with a Conveyor pack still registers nothing and fetches nothing', async ($, on) => {
  const w = world(on, 'main', answer(FULL), {}, false)
  await draw($, 'Pane')
  expect(await units($)).toBe('engine')
  expect(w.registered).toEqual([])
  expect(fetches(w)).toEqual([])
})

test('a card\'s own worktree shows no view and never fetches until /units is typed there', async ($, on) => {
  const card = world(on, 'worker', answer(snapshot({ belt: [BELT] })))
  await start($, 'worker')
  await card.clock.advance(120_000)
  expect(fetches(card)).toEqual([])
  expect(card.opened).toEqual([])
  expect(await draw($, 'AbovePrompt')).toBe('engine')
  expect(await units($)).toBe('units: reading the Conveyor snapshot')
  await card.clock.settle()
  expect(fetches(card).length).toBe(1)
  expect(await units($)).toMatch(/\nON THE BELT +bookstore · 1 building\n/)
  expect(card.status.filter(Boolean)).toEqual([])
})

test('a card that newly needs you or lands is a toast; what was there at the first fetch is not', async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ landed: [LANDED] })))
  await start($, 'main')
  await w.clock.settle()
  expect(w.toasts).toEqual([])
  w.fetch = answer(snapshot({ needsYou: { waiting: [WAITING], blocked: [] }, landed: [LANDED, { ...LANDED, card: 'c6-3860', issue: 3860 }] }))
  await units($)
  await w.clock.settle()
  expect(w.toasts).toEqual(['#3861 needs your yes', '#3860 landed'])
  await units($)
  await w.clock.settle()
  expect(w.toasts).toHaveLength(2)
})

// Bug it catches (#355): the toasts went with the status line, which is gone; they now go with the pane, so with the
// pane off a card that newly needs you or lands shows no toast.
test('with the pane off, a card that newly needs you or lands is no toast', { options: { pane: 'off' } }, async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ landed: [LANDED] })))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  w.fetch = answer(snapshot({ needsYou: { waiting: [WAITING], blocked: [] }, landed: [LANDED, { ...LANDED, card: 'c6-3860', issue: 3860 }] }))
  await units($)
  await w.clock.settle()
  expect(fetches(w).length).toBe(2)
  expect(w.toasts).toEqual([])
})

// Bug it catches (#355): /units band and /units status turned on views that are gone; only the pane exists.
test('/units pane flips the pane for the session and a pane that is not placed says why; band and status are refused', async ($, on) => {
  const w = world(on, 'worker', answer(FULL))
  await start($, 'worker')
  for (const which of ['band', 'status']) expect(await units($, `${which} on`)).toBe(`units: no view "${which}"; only the pane exists: /units, or /units pane on|off`)
  w.placed = false
  expect(await units($, 'pane on')).toBe('units pane: on for this session (not drawn: no room)')
  expect(w.opened).toEqual(['units'])
  expect(await units($, 'pane off')).toBe('units pane: off for this session')
  expect(w.opened).toEqual([])
})

// The pane option set to on at setup opens the pane at session start, even in a worker checkout, where auto leaves it off.
test('with the pane option on, the session start opens the Conveyor pane with no /units pane on', { options: { pane: 'on' } }, async ($, on) => {
  const w = world(on, 'worker', answer(FULL))
  const logs: string[] = []
  on('ui.log', (_, e) => (logs.push(e.text), { value: undefined }))
  await start($, 'worker')
  expect(w.opened).toEqual(['units'])
  expect(logs).toEqual([])
})

// Bug: the pane option turned on in /config reloads the plugin with no session.start, and with the pane not open its
// render never runs: the redraw above the prompt, which /units draws nothing in, must begin the load and open it.
test('a load with no session start and the pane option on opens the pane at the first redraw above the prompt', { options: { pane: 'on' } }, async ($, on) => {
  const w = world(on, 'worker', answer(FULL))
  expect(await draw($, 'AbovePrompt')).toBe('engine')
  await w.clock.settle()
  expect(w.opened).toEqual(['units'])
})

// Bug (issue 107): the session start's open is unasked, so a terminal under the host's width floor leaves the pane
// undrawn; its reason was dropped, so the pane set to on never showed and nothing said why.
test('a pane the host does not place at session start gives the session one line with the reason and /units pane on', { options: { pane: 'on' } }, async ($, on) => {
  const w = world(on, 'worker', answer(FULL))
  const logs: string[] = []
  on('ui.log', (_, e) => (logs.push(e.text), { value: undefined }))
  w.placed = false
  await start($, 'worker')
  expect(w.opened).toEqual(['units'])
  expect(logs).toEqual(['units: the Conveyor pane is not drawn (no room); /units pane on tries again'])
})

// Bug (issue 616): the /conveyor-belt:auto band drew its view in place of the next one's, so it hid another plugin's
// view. The band and the view beneath it ('engine') are drawn, and /units draws nothing there.
test('with /conveyor-belt:auto on, the place above the prompt shows its band and the view beneath it', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  const fetch = w.run
  w.run = (argv, cwd) => argv.includes('auto') && argv.includes('band')
    ? { value: { exitCode: 0, stdout: JSON.stringify({ scope: 'full', since: '04:30', count: 2 }), stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    : fetch(argv, cwd)
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const band = await draw($, 'AbovePrompt')
  expect(band).toContain('AUTO ON since 04:30')
  expect(band).not.toContain('CONVEYOR')
  expect(band).toContain('engine')
})

// the engine ends a command.run hook at 10 s and the fetch can take 75 s, so /units never waits on it.
test('with a fetch that does not answer, /units and /units pane on answer at once; once it answers, the pane and /units show its board', async ($, on) => {
  const w = world(on, 'worker', answer(FULL))
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'worker')
  expect(await units($)).toBe('units: reading the Conveyor snapshot')
  expect(await units($, 'pane on')).toBe('units pane: on for this session')
  expect(await w.clock.now()).toBe(NOW)
  expect(await draw($, 'Pane')).toBe('units: reading the Conveyor snapshot')
  w.hold = undefined
  release()
  await w.clock.settle()
  expect(await draw($, 'Pane')).toContain('1 ON BELT')
  expect(await units($)).toMatch(/\nON THE BELT +bookstore · 1 building\n/)
})

test('with motion on, the mark of a card on the belt turns once a second, and stands still once the belt is empty', { options: { motion: 'on' } }, async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  await start($, 'main')
  await w.clock.settle()
  expect(await draw($, 'Pane')).toContain('◐ #3863')
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('◓ #3863')
  w.fetch = answer(snapshot())
  await units($)
  await w.clock.settle()
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('nothing on the belt')
  // Bug (#1438, O380): the empty text has no mark, so a frame timer left running passed; and its frame came back to 0 after
  // four ticks, so a later mark check could pass too. The count of frame writes shows a tick: none may come with the belt empty.
  const frames = () => w.writes.filter(k => k === 'frame').length
  const before = frames()
  await w.clock.advance(3000)
  expect(frames(), 'frame writes after the belt emptied: a timer kept turning the frame').toBe(before)
})

// Bug it catches (#2866): the BUILD MATRIX drew a still ▶ in the cell of the step that runs, so a card that works and a
// stuck one looked alike. The cell turns with the frame atom (◐ ◓ ◑ ◒, a step a second with motion on), and the done
// cells of both cards (#3863 at Review, #3864 at Push) stay ✓ at every frame.
test('with motion on, the BUILD MATRIX cell of the running step turns with each frame, and done cells stay ✓', { options: { motion: 'on' } }, async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ belt: [{ ...BELT, step: 'review' }, { ...BELT, card: 'c4-3864', issue: 3864, step: 'push' }] })))
  await start($, 'main')
  await w.clock.settle()
  for (const mark of ['◐', '◓', '◑', '◒', '◐']) {
    const pane = await draw($, 'Pane')
    expect(pane, `frame ${mark}`).toContain(`#3863  ✓ ${mark} · · · ·`)
    expect(pane, `frame ${mark}`).toContain(`#3864  ✓ ✓ ✓ ✓ ✓ ${mark}`)
    await w.clock.advance(1000)
  }
})

// Issue 497. Bug it catches: Worker activity and Landed today always wrote AM or PM, with the Time set to 24-hour.
test('with the time option 24-hour, Worker activity and Landed today write 24-hour times, with no AM or PM', { options: { time: '24-hour' } }, async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  await start($, 'main')
  await w.clock.settle()
  const hm = (min: number) => { const d = new Date(NOW - min * 60_000); return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}` }
  const pane = await draw($, 'Pane')
  expect(pane).toMatch(new RegExp(`WORKER ACTIVITY. #3863  build +${hm(10)} PICK ORDER`))
  expect(pane).toMatch(new RegExp(`most recent of 1 ${hm(13)} ✓ #3862 `))
  expect(pane).not.toMatch(/\d [AP]M\b/)
})

// Issue 506. Bug it catches: with the plugin left at its default, the Board's Time set to 24-hour in Customize (the
// time.json its server keeps) did not reach the pane, which still wrote AM or PM.
test('with the Board\'s Time 24-hour and the time option left at its default, the pane writes 24-hour times', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [`${BOARD}/time.json`]: '{"time":"24-hour"}' })
  await start($, 'main')
  await w.clock.settle()
  const pane = await draw($, 'Pane')
  expect(pane).toMatch(/WORKER ACTIVITY. #3863  build +\d\d:\d\d PICK ORDER/)
  expect(pane).toMatch(/most recent of 1 \d\d:\d\d ✓ #3862 /)
  expect(pane).not.toMatch(/\d [AP]M\b/)
})

test('outside a checkout with a Conveyor pack the mod registers nothing and fetches nothing', async ($, on) => {
  const w = world(on, 'main', answer(FULL), {}, false)
  await start($, 'main')
  expect(w.registered).toEqual([])
  expect(await units($)).toBe('engine')
  expect(fetches(w)).toEqual([])
})

// The Board's live feed: the units-feed.json (stream.json with each snapshot cut to what /units draws) it rewrites with each change Conveyor's host streams.
const FEED = `${BOARD}/units-feed.json`
// A feed outside the folder the Board's job names: the mod never reads it.
const OLD_FEED = `${HOME}/.conveyor/dashboard/units-feed.json`
// heardAt: the heartbeat, the field the Board moves on each rewrite.
const feed = (snap: string, live = true, heardAt = ago(0)) => JSON.stringify({
  host: 'buildbox', local: false, ssh: 'owner@buildbox', records: [{ repo: 'bookstore', main: MAIN, snap: JSON.parse(snap) }],
  stream: { live, heardAt, since: live ? null : ago(1), error: live ? null : 'buildbox: no line in 30 s' },
})
const feeds = (w: World) => fetches(w).filter(r => r.argv.includes('feed'))

test('with the live feed fresh the board is the feed\'s, no host is asked, and a change in it is drawn within a second', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  await w.clock.settle()
  expect(text).toContain('the belt is empty')
  expect(text).not.toContain('#3863')
  // The session knows where the feed is from its start: no fetch asks the host.
  expect(fetches(w).map(r => r.argv.includes('feed'))).toEqual([true, true, true])
  // The feed changes: a card is on the belt. No /units, no fetch: the next second draws it.
  const before = fetches(w).length
  w.files.set(FEED, { text: feed(snapshot({ belt: [BELT] })), at: NOW + 500 })
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
  expect(fetches(w).length).toBe(before)
  // While the feed runs, the short check asks nothing: the feed already gives each change.
  await w.clock.advance(5000)
  expect(checks(w)).toEqual([])
})

test('a live feed that is down still shows its last board, and says the stream is down', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()), { [FEED]: feed(snapshot({ belt: [BELT] }), false) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('#3863')
  expect(text).toMatch(/units: the live stream is down \(buildbox: no line in 30 s\); the board is as buildbox was at \d+:\d\d [AP]M/)
  expect(fetches(w).at(-1)?.argv).toContain('feed')
})

// Issue 1461 (B-R440). Bug it catches: the feed's board was built, with its down note's time, before the poll read the
// Board's Time, and while the stream stayed down its text (and so its built board) did not change: the note kept
// "3:04 PM" with the Board's Time 24-hour, while Worker activity wrote 24-hour.
test('a live feed that is down says when it was last heard in the Board\'s 24-hour Time', async ($, on) => {
  const heard = new Date(NOW - 86_400_000)
  heard.setHours(15, 4, 0, 0)
  const w = world(on, 'main', answer(snapshot()), { [FEED]: feed(snapshot({ belt: [BELT] }), false, heard.toISOString()), [`${BOARD}/time.json`]: '{"time":"24-hour"}' })
  await start($, 'main')
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('the board is as buildbox was at 15:04')
  expect(text).not.toContain('3:04 PM')
})

// Bug: the feed's board took its first record for the session's own, whatever record the fetch named: a session in
// gadgetlab showed bakery's card as #12.
test('the live feed\'s board takes the session\'s own project from the fetch: a session in the second project', async ($, on) => {
  const records = TWO_PROJECTS.split('\n').slice(3, 5).map(l => ({ repo: l.split('\t')[0], main: `/r/${l.split('\t')[0]}`, snap: JSON.parse(l.slice(l.indexOf('\t') + 1)) }))
  const w = world(on, 'main', 'paths\t\t/r/home\tgadgetlab\nownat\t\t/r/gadgetlab\nfast\tnone\nhost\t\tfeed\t0\n', { [FEED]: JSON.stringify({ host: 'lab', local: true, records, stream: { live: true, heardAt: ago(0) } }) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  // ON THE BELT puts the own project's head first (#2877).
  expect(await units($)).toMatch(/\n #7 Gear ratio chart [^]*\n bakery#12 Bread oven timer /)
  expect(fetches(w).at(-1)?.argv).toContain('feed')
})

// Issue 1651: with the feed fresh, the fetch reads no test map (units-fetch.sh feed), so the map is the testMap of the
// feed's snapshot of the record whose main its maprec line names. Bug it catches: /units showed no map with the feed,
// or another record's. The fetch here is a build machine's with no record whose main is this checkout or whose repo
// is its folder's name (main), so its own is empty and only maprec names the map's record (bug it catches: the map read by own, none shown on a build machine). The other
// record has this checkout's folder name with another main (#1651 review: a host file that names the name for another
// checkout): the record is found by its main, not its name.
// The two cases give one map, by the feed and by the fetch's testmap line: /units must draw the same line from each.
const OWN_MAP = { state: 'made', sources: 120, tests: 40, age: 0 }
const OWN_MAP_LINE = 'Test map: 120 source, 40 test files · up to date with main'
test('with the feed fresh, the test map is the feed record\'s the fetch names, and the fetch is asked for none', async ($, on) => {
  const mine = { repo: 'shop', main: '/build/bookstore', snap: JSON.parse(snapshot({ testMap: OWN_MAP })) }
  const records = [{ repo: 'bookstore', main: '/build/other', snap: JSON.parse(snapshot({ testMap: { state: 'made', sources: 7, tests: 2, age: 5 } })) }, mine]
  const w = world(on, 'main', `paths\t\t${HOME}\t\nfast\tnone\nmaprec\t/build/bookstore\nmaphost\towner@buildbox\nhost\t\tfeed\t0\n`, { [FEED]: JSON.stringify({ host: 'buildbox', local: false, ssh: 'owner@buildbox', records, stream: { live: true, heardAt: ago(0) } }) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  // The fetch is given the feed file, which it reads to know whether the feed carries the map.
  expect(fetches(w).at(-1)?.argv.slice(2)).toEqual(['feed', FEED])
  expect(text).toContain(OWN_MAP_LINE)
  expect(text).not.toContain('Test map: 7 source')
  // The feed's next board carries the map's next state, drawn within the second with no fetch. The fetch that /units
  // above queued settles first, so the count below sees only a fetch the feed's change would ask.
  await w.clock.settle()
  const before = fetches(w).length
  mine.snap.testMap = { state: 'running', done: 3, of: 8 }
  w.files.set(FEED, { text: JSON.stringify({ host: 'buildbox', local: false, ssh: 'owner@buildbox', records, stream: { live: true, heardAt: ago(0) } }), at: NOW + 500 })
  await w.clock.advance(1000)
  // The pane draws the map under Machine details, closed until its Button is pressed.
  await pressDetails($)
  expect(await draw($, 'Pane')).toContain('Test map: 3 of 8 test files')
  expect(fetches(w).length).toBe(before)
})

test('with no feed, the test map is the fetch\'s testmap line, drawn as the feed\'s is', async ($, on) => {
  const w = world(on, 'main', answer(FULL).replace('\nhost\t', `\ntestmap\t${JSON.stringify(OWN_MAP)}\nhost\t`))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  expect(await units($)).toContain(OWN_MAP_LINE)
  expect(feeds(w)).toEqual([])
})

// #1651 review: a fetch that names no map's record (no maprec line: the fetch of an engine pinned before it, or no
// record serves this checkout) gives the map in its testmap line, feed or not, and the feed's board has no map to lay
// over it. Bugs it catches: the feed that came back after a fetch with no feed drew no map in place of the fetch's
// (drawFeed), and with the feed fresh the poll dropped the fetch's map for the feed's none (collect).
test('a fetch that names no map record keeps its testmap line\'s map when the feed comes and while it is fresh', async ($, on) => {
  const w = world(on, 'main', answer(FULL).replace('\nhost\t', `\ntestmap\t${JSON.stringify(OWN_MAP)}\nhost\t`))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  // The pane draws the map under Machine details, closed until its Button is pressed.
  await pressDetails($)
  expect(await draw($, 'Pane')).toContain(OWN_MAP_LINE)
  // The feed comes back, its snapshot with no testMap: drawn within the second, the fetch's map kept.
  w.files.set(FEED, { text: feed(snapshot()), at: NOW + 500 })
  await w.clock.advance(1000)
  expect(w.reads).toContain(FEED)
  expect(feeds(w)).toEqual([])
  expect(await draw($, 'Pane')).toContain(OWN_MAP_LINE)
  // The next poll reads the feed's board (`feed`), and the map is still the fetch's.
  await units($)
  await w.clock.settle()
  expect(feeds(w).length).toBeGreaterThan(0)
  expect(await units($)).toContain(OWN_MAP_LINE)
})

// #1651 review: a fetch with no feed names the map's record too (maprec), and /units keeps it for the feed that comes
// back before the next fetch. Bug it catches: a fetch with no feed cleared the map's record, so the feed that came back
// drew the fetch's old map and never the feed's.
test('the map record a fetch with no feed names gives the map when the feed comes back', async ($, on) => {
  const w = world(on, 'main', answer(FULL).replace('\nhost\t', `\nmaprec\t${MAIN}\nmaphost\towner@buildbox\ntestmap\t${JSON.stringify(OWN_MAP)}\nhost\t`))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  // The pane draws the map under Machine details, closed until its Button is pressed.
  await pressDetails($)
  expect(await draw($, 'Pane')).toContain(OWN_MAP_LINE)
  // The feed comes back, its bookstore snapshot with the map's next state: drawn within the second, with no fetch.
  w.files.set(FEED, { text: feed(snapshot({ testMap: { state: 'running', done: 3, of: 8 } })), at: NOW + 500 })
  await w.clock.advance(1000)
  expect(feeds(w)).toEqual([])
  const pane = await draw($, 'Pane')
  expect(pane).toContain('Test map: 3 of 8 test files')
  expect(pane).not.toContain(OWN_MAP_LINE)
})

// Issue 1667: the feed that comes back is the Board's of another build machine (its ssh target owner@oven, the
// session's owner@buildbox), under the same host name and with bookstore at the same path. Bug it catches: /units drew
// that machine's map, the feed's record matched by its path and host name alone; the map stays the fetch's.
test('a feed of another ssh target does not give the map the fetch named', async ($, on) => {
  const w = world(on, 'main', answer(FULL).replace('\nhost\t', `\nmaprec\t${MAIN}\nmaphost\towner@buildbox\ntestmap\t${JSON.stringify(OWN_MAP)}\nhost\t`))
  await start($, 'main')
  await units($)
  await w.clock.settle()
  await pressDetails($)
  const other = JSON.parse(feed(snapshot({ testMap: { state: 'running', done: 3, of: 8 } })))
  w.files.set(FEED, { text: JSON.stringify({ ...other, ssh: 'owner@oven' }), at: NOW + 500 })
  await w.clock.advance(1000)
  const pane = await draw($, 'Pane')
  expect(pane, 'feed buildbox at owner@oven, maphost owner@buildbox').toContain(OWN_MAP_LINE)
  expect(pane, 'feed buildbox at owner@oven, maphost owner@buildbox').not.toContain('Test map: 3 of 8 test files')
})

// A project pinned to an older engine runs that engine's fetch, which with the feed prints maprec and no maphost, and
// no testmap line when the feed's record at that path carries a map, of whichever machine the feed is. /units then
// asks the plugin's own fetch in its map mode (mapOfOwn) for the map's lines. The project is pinned to COMMIT_A, whose
// install (INSTALL) answers every call with the older fetch's lines; ownMap: the plugin's own fetch's answer in map
// mode alone, so a map asked of the pinned fetch gets no map.
const OLD_FETCH = `paths\t\t${HOME}\t\nfast\tnone\nmaprec\t${MAIN}\nhost\t\tfeed\t0\n`
// The plugin's own fetch: units-fetch.sh at the plugin's root, not the pinned install's.
const isOwnFetch = (argv: readonly string[]) => argv[0] === 'bash' && !!argv[1]?.endsWith('/hooks/units-fetch.sh') && argv[1] !== INSTALL
const pinnedWorld = (on: On, feedSsh: string, ownMap: string) => {
  const w = world(on, 'main', OLD_FETCH, { [FEED]: JSON.stringify({ ...JSON.parse(feed(snapshot({ testMap: { state: 'running', done: 3, of: 8 } }))), ssh: feedSsh }), [INSTALL]: '#!/bin/bash' }, true, { HOME })
  w.files.set(`${MAIN}/.conveyor/project.json`, { text: JSON.stringify({ plugin: { commit: COMMIT_A } }), at: 0 })
  const run = w.run
  w.run = (argv, cwd) => {
    const r = run(argv, cwd)
    return isOwnFetch(argv) && argv[2] === 'map' ? { value: { exitCode: 0, stdout: ownMap, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } } : r
  }
  return w
}
// The Board and the session at the same build machine, owner@lab. Bug it catches: /units refused that feed's map
// (no maphost line) while the older fetch read none, so no map was shown.
test('an older fetch with no maphost line: the feed of the machine the own fetch names gives the map', async ($, on) => {
  const w = pinnedWorld(on, 'owner@lab', `paths\t\t${HOME}\t\nfast\tnone\nmaprec\t${MAIN}\nmaphost\towner@lab\n`)
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(fetches(w).some(r => r.argv[1] === INSTALL && r.argv[2] === 'feed'), 'pinned to COMMIT_A: the feed fetch is the install\'s').toBe(true)
  expect(fetches(w).some(r => isOwnFetch(r.argv) && r.argv[2] === 'map' && r.argv[3] === FEED), `older fetch with maprec, no maphost: own fetch in map mode; runs: ${JSON.stringify(fetches(w).map(r => r.argv))}`).toBe(true)
  expect(text, 'feed at owner@lab, own fetch maphost owner@lab').toContain('Test map: 3 of 8 test files')
  expect(text, 'feed at owner@lab, own fetch maphost owner@lab').not.toContain(OLD_MAP_FETCH)
})
// The Board at owner@oven, the session's map at owner@lab, the same path: the own fetch names no record and reads the
// map. Bug it catches: the older fetch skipped the map for the other machine's record, and /units showed none.
test('an older fetch with no maphost line: a feed of another machine leaves the map the own fetch reads', async ($, on) => {
  const w = pinnedWorld(on, 'owner@oven', `paths\t\t${HOME}\t\nfast\tnone\ntestmap\t${JSON.stringify(OWN_MAP)}\n`)
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(text, 'feed at owner@oven, own fetch reads the map at owner@lab').toContain(OWN_MAP_LINE)
  expect(text, 'feed at owner@oven, own fetch reads the map at owner@lab').not.toContain('Test map: 3 of 8 test files')
})

// #1651 review: the Board rewrites a feed whose stream is down every 10 s with its last snapshot, so the file stays
// fresh while its map stays as it was. The fetch then reads the map (units-fetch.sh feed), and /units draws that one.
// Bug it catches: /units drew the down feed's old running map and never the finished one.
test('with the feed\'s stream down, the test map is the fetch\'s, not the feed\'s old one', async ($, on) => {
  const w = world(on, 'main', `paths\t\t${HOME}\tbookstore\nfast\tnone\nmaprec\t${MAIN}\ntestmap\t${JSON.stringify(OWN_MAP)}\nhost\t\tfeed\t0\n`,
    { [FEED]: feed(snapshot({ testMap: { state: 'running', done: 3, of: 8 } }), false) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(fetches(w).at(-1)?.argv).toContain('feed')
  expect(text).toContain(OWN_MAP_LINE)
  expect(text).not.toContain('Test map: 3 of 8')
  // The down feed is rewritten (its heartbeat moves): its board, drawn with no fetch, keeps the fetch's map.
  w.files.set(FEED, { text: feed(snapshot({ testMap: { state: 'running', done: 3, of: 8 } }), false, ago(1)), at: NOW + 500 })
  await w.clock.advance(1000)
  await pressDetails($)
  const pane = await draw($, 'Pane')
  expect(pane).toContain(OWN_MAP_LINE)
  expect(pane).not.toContain('Test map: 3 of 8')
})

test('a feed file the collector no longer writes is no feed: the fetch asks the host', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()) })
  w.files.set(FEED, { text: feed(snapshot()), at: NOW - 60_000 })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  expect(await units($)).toContain('#3863')
  expect(feeds(w)).toEqual([])
})

// a feed or limit file over the cap was skipped with no word, and /units went blank once the snapshot passed 4 MB.
test('a feed and a limit file over the cap are not read: a line names each one\'s size and the cap, over the host\'s board or as its one line', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: ' '.repeat(4_500_000), [LIMIT]: ' '.repeat(20_000) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('#3863')
  expect(text).toContain("units: the Board's live feed (units-feed.json) is 4.5 MB, over the 4.2 MB cap; it is not read, reading the host")
  expect(text).toContain("units: the Board's limit file (limit.json) is 20000 bytes, over the 16384 byte cap; the usage limit is not read")
  expect(feeds(w)).toEqual([])
  expect(w.reads).not.toContain(LIMIT)
  w.fetchRc = 3
  await units($)
  await w.clock.settle()
  expect(await drawWide($)).toBe("units: the Board's live feed (units-feed.json) is 4.5 MB, over the 4.2 MB cap; it is not read, reading the host; units: the Board's limit file (limit.json) is 20000 bytes, over the 16384 byte cap; the usage limit is not read; units: the Conveyor snapshot cannot be read (the fetch did not run)")
})

// #1287: /units read stream.json, whose snapshots hold the Tests page's history (tests, testActions), and refused it
// over the cap: the pane showed no board and the host fallback timed out. It reads units-feed.json, the same cut to what
// it draws. The Board's own whole feed, here 4.5 MB, is never read or stat-checked against the cap.
test('with the Board\'s whole feed over the cap, the board is drawn from the units feed beside it: no over-cap line, no host read, the whole feed never read', async ($, on) => {
  const whole = `${BOARD}/stream.json`
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [BELT] })), [whole]: ' '.repeat(4_500_000) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('#3863')
  expect(text).not.toContain('over the 4.2 MB cap')
  expect(w.reads, 'the whole feed was read').not.toContain(whole)
  expect(feeds(w).length, 'the board was not the feed\'s').toBeGreaterThan(0)
})

// #858: /units read the whole data.js for the limit and refused it past 4 MiB, which data.js outgrew (the Tests
// panel grows with every project's tests): the pane lost the weekly limit and its pause warning.
test('the limit is read from limit.json, whatever data.js\'s size: no over-cap line, and data.js is never read', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [DATA]: ' '.repeat(4_600_000), [LIMIT]: limitJson(34, new Date(NOW + 5 * 3600_000).toISOString()) })
  await start($, 'main')
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('weekly limit 34% · resets 5h 0m')
  expect(text).not.toContain('over the')
  expect(w.reads).not.toContain(DATA)
})

// #858: a Board folder an older engine writes has no limit.json; the limit must read "not read" with a line naming
// the missing file, never a limit taken from data.js nor data.js's size.
test('a Board folder with data.js and no limit.json: the limit is not read, and the line names limit.json', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [DATA]: `window.DASH = ${JSON.stringify({ panels: { health: { data: { limit: { usedPct: 34, resetsAt: '2026-11-12T00:00:00Z' } } } } })};` })
  await start($, 'main')
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('weekly limit not read')
  expect(text).toContain("units: the Board's folder has data.js but no limit.json (the Board runs an older engine); the usage limit is not read")
  expect(w.reads).not.toContain(DATA)
})

// the engine refuses a read over 4 MiB, so under the old 32 MB cap a 4.5 MB feed failed its read without a word,
// left the feed's last board drawn and was tried again every second.
test('a drawn feed that grows to 4.5 MB is not read again: the host is read at once, under the over-cap line, and no later second reads it', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [{ ...BELT, issue: 6175 }] })) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  expect(await units($)).toContain('#6175')
  await w.clock.settle()
  w.files.set(FEED, { text: ' '.repeat(4_500_000), at: NOW + 500 })
  const [reads, polls] = [w.reads.filter(p => p === FEED).length, fetches(w).length]
  await w.clock.advance(1000)
  await w.clock.settle()
  expect(fetches(w).length).toBe(polls + 1)
  expect(await draw($, 'Pane')).toContain('#3863')
  await w.clock.advance(5000)
  await w.clock.settle()
  expect(w.reads.filter(p => p === FEED).length).toBe(reads)
  expect(fetches(w).length).toBe(polls + 1)
  expect(await units($)).toContain("units: the Board's live feed (units-feed.json) is 4.5 MB, over the 4.2 MB cap; it is not read, reading the host")
})

// the engine keeps a command's first 4 MiB of output; a cut snapshot was parsed as if whole.
test('a fetch whose output was cut short is its own cannot-be-read line', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  w.fetchCut = true
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toBe('units: the Conveyor snapshot cannot be read (the fetch printed over the 4.2 MB cap and was cut short)')
})

// the data file (1.1 MB on the Mac) was read and parsed on every poll; the limit file must not be.
test('the limit file is parsed again only when its write time changes', async ($, on) => {
  const resets = new Date(NOW + 5 * 3600_000).toISOString()
  const w = world(on, 'main', answer(FULL), { [LIMIT]: limitJson(34, resets) })
  await start($, 'main')
  await w.clock.settle()
  const dataReads = () => w.reads.filter(p => p === LIMIT).length
  expect(dataReads()).toBe(1)
  await w.clock.advance(60_000)
  await w.clock.settle()
  expect(fetches(w).length).toBe(2)
  expect(dataReads()).toBe(1)
  w.files.set(LIMIT, { text: limitJson(50, resets), at: NOW + 61_000 })
  await w.clock.advance(60_000)
  await w.clock.settle()
  expect(dataReads()).toBe(2)
  expect(await units($)).toContain('weekly limit 50%')
})

// a feed board laid over the state, by the second's read or by a poll whose fetch answered after it,
// replaced the notes and took the limit file's over-cap line with them.
test('the limit file\'s over-cap line stays under a board the feed changes, each second and after a slow poll', async ($, on) => {
  const line = "units: the Board's limit file (limit.json) is 20000 bytes, over the 16384 byte cap; the usage limit is not read"
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()), [LIMIT]: ' '.repeat(20_000) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  expect(await units($)).toContain(line)
  w.files.set(FEED, { text: feed(snapshot({ belt: [BELT] })), at: NOW + 500 })
  await w.clock.advance(1000)
  const pane = await drawWide($)
  expect(pane).toContain('#3863')
  expect(pane).toContain(line)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  // The poll reads the feed, then waits on its fetch; the feed changes and is drawn meanwhile.
  await units($)
  await w.clock.settle()
  w.files.set(FEED, { text: feed(snapshot({ belt: [{ ...BELT, issue: 6173 }] })), at: NOW + 1500 })
  await w.clock.advance(1000)
  w.hold = undefined
  release()
  await w.clock.settle()
  const after = await drawWide($)
  expect(after).toContain('#6173')
  expect(after).toContain(line)
  // A poll whose host read fails cleared the line, and the next feed board was drawn without it.
  w.fetchRc = 3
  await units($)
  await w.clock.settle()
  w.files.set(FEED, { text: feed(snapshot({ belt: [{ ...BELT, issue: 6174 }] })), at: NOW + 2500 })
  await w.clock.advance(1000)
  const failed = await drawWide($)
  expect(failed).toContain('#6174')
  expect(failed).toContain(line)
})

// a feed board with no snapshot is drawn as its note alone; the over-cap line went only into the notes, so no
// view showed it, whether the second's read or a slow poll laid that board over the state.
test('the limit file\'s over-cap line leads the one line drawn when the feed gives no snapshot, each second and after a slow poll', async ($, on) => {
  const line = "units: the Board's limit file (limit.json) is 20000 bytes, over the 16384 byte cap; the usage limit is not read"
  const none = `${line}; units: the Conveyor snapshot cannot be read (buildbox gave no snapshot)`
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()), [LIMIT]: ' '.repeat(20_000) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  w.files.set(FEED, { text: feed('null'), at: NOW + 500 })
  await w.clock.advance(1000)
  expect(await drawWide($)).toBe(none)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  // The poll reads the snapshot feed, then waits on its fetch; the feed loses its snapshot meanwhile.
  w.files.set(FEED, { text: feed(snapshot()), at: NOW + 1000 })
  await w.clock.advance(1000)
  await units($)
  await w.clock.settle()
  w.files.set(FEED, { text: feed('null'), at: NOW + 2500 })
  await w.clock.advance(1000)
  w.hold = undefined
  release()
  await w.clock.settle()
  expect(await drawWide($)).toBe(none)
})

// the Board writes its feed in its own folder; a mod reading a fixed folder finds no fresh file there and asks the
// host for a full snapshot on every poll.
test('a fresh feed in the folder the Board names, with none at the old path, is drawn and no host is asked', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [{ ...BELT, issue: 6134 }] })) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('#6134')
  expect(text).not.toContain('#3863')
  expect(text).not.toContain("feed's folder")
  expect(fetches(w).length).toBeGreaterThan(0)
  expect(feeds(w)).toEqual(fetches(w))
  expect(w.runs.filter(r => r.argv[3] === 'units-feed').every(r => r.cwd === MAIN)).toBe(true)
})

test('with no feed folder to name, the board is the host\'s, a feed at the old path is not read, the note says the folder was not found, and a later poll that names it reads the feed', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [OLD_FEED]: feed(snapshot()) })
  w.boardDir = null
  await start($, 'main')
  await units($)
  await w.clock.settle()
  const text = await units($)
  expect(text).toContain('#3863')
  expect(text).toContain("units: the live feed's folder was not found (no Board job here, or its state folder cannot be named); reading the host")
  expect(feeds(w)).toEqual([])
  // The Board's folder can be named again: the next poll asks for it, reads its feed and drops the note.
  w.boardDir = BOARD
  w.files.set(FEED, { text: feed(snapshot()), at: NOW })
  await units($)
  await w.clock.settle()
  const after = await units($)
  expect(after).toContain('the belt is empty')
  expect(after).not.toContain("feed's folder")
})

test('a feed that stops changing while its board is drawn is said to be old at once, and the host is read without waiting for the minute', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()) })
  await start($, 'main')
  await units($)
  expect(await draw($, 'Pane')).toContain('nothing on the belt')
  // The collector stops: the feed file stays as it was. Its fetch of the host is held, so the warning is seen first.
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await w.clock.advance(30_000)
  const pane = await draw($, 'Pane')
  expect(pane).toMatch(/units: the live feed has stopped \(its file is \d+ s old\)/)
  expect(pane).toContain('nothing on the belt')
  w.hold = undefined
  release()
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
  expect(fetches(w).at(-1)?.argv).not.toContain('feed')
})

test('a running step\'s live fields from the feed are drawn: what it is doing, its turns, the seconds since its last output', async ($, on) => {
  const live = { ...BELT, live: { action: 'Bash: npm test', turns: 3, lastOutputAt: new Date(NOW - 6000).toISOString() } }
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [live] })) })
  await start($, 'main')
  await w.clock.settle()
  expect(await units($)).toContain('    now Bash: npm test · 3 turns · last output 6s ago')
})

// the Test step runs no model; its live line shows how far the tests are in place of its turns.
test('a card in its Test step draws its tests, or else its test files, in place of turns; a Build step still draws its turns', async ($, on) => {
  const track = (at: number, over: object) => ({
    steps: ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: i < at ? 'done' : i === at ? 'now' : 'todo', sec: i < at ? 30 : null })),
    at, label: at === 3 ? 'tests' : 'building', since: ago(1), reason: null, files: null, ...over,
  })
  const live = { action: '', turns: 0, lastOutputAt: new Date(NOW - 23_000).toISOString() }
  const belt = [
    { ...BELT, live, track: track(3, { tests: { done: 3, of: 5, failed: 1 } }) },
    { ...BELT, card: 'c4', issue: 3864, live, track: track(3, { files: { run: 3, of: 6 } }) },
    { ...BELT, card: 'c5', issue: 3865, live: { ...live, turns: 4 }, track: track(0, {}) },
    // #360: a run of more files than it selected shows them apart, not as a count above its total.
    { ...BELT, card: 'c6', issue: 3866, live, track: track(3, { files: { run: 86, of: 86, over: 15 } }) },
  ]
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt })) })
  await start($, 'main')
  await w.clock.settle()
  const lines = (await units($)).split('\n').filter(l => l.includes('last output'))
  expect(lines.slice(0, 2).join('\n')).not.toMatch(/turn/)
  expect(lines).toEqual(['    3 of 5 tests · 1 failed · last output 23s ago', '    3 of 6 test files · last output 23s ago', '    4 turns · last output 23s ago',
    '    86 of 86 test files · 15 more files than selected · last output 23s ago'])
})

// Bug it catches (#433): a card running its test files one at a time read "25 of 25 tests" (the cases of the files that
// had ended, taken as the whole) and named no file, so a slow file and a hung run looked the same; and its Test step's
// time was all its runs' added up. Its third run, given 3 files, 2 minutes into the second: its line names the file,
// which of how many and its time on it, with the failed count and no case total; the step's time is this run's (1m),
// and all three runs' time (an hour before it, and this run's) is said apart.
test('a card running its test files one at a time draws the file that runs and its time; its third run apart from all its runs', async ($, on) => {
  const steps = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: i < 3 ? 'done' : i === 3 ? 'now' : 'todo', sec: i < 3 ? 30 : i === 3 ? 3600 : null, ...(i === 3 ? { n: 3 } : {}) }))
  const track = { steps, at: 3, label: 'tests', since: ago(1), reason: null, tests: { done: 25, of: 25, failed: 3 },
    files: { run: 1, of: 3, now: { file: 'conveyor/tests/b.test.sh', at: ago(2) } } }
  const live = { action: '', turns: 0, lastOutputAt: new Date(NOW - 23_000).toISOString() }
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [{ ...BELT, live, track }] })) })
  await start($, 'main')
  await w.clock.settle()
  const out = await units($)
  expect(out.split('\n').filter(l => l.includes('last output'))).toEqual(['    file 2 of 3: conveyor/tests/b.test.sh, 2m, 3 failed · last output 23s ago'])
  expect(out).toContain('testing 1m · 3rd run, 1h 1m in all')
  expect(out).not.toMatch(/25 of 25/)
})

// Bug it catches (#147): /units did not say whether a card's test step ran the tests its change touched or the whole
// suite. Its card's line names the list the run was given (the track's list) before how many files ran.
test('a card in its Test step names the changed tests it was given, or the whole suite, in its line', async ($, on) => {
  const track = (list: object) => ({
    steps: ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'].map((name, i) => ({ name, state: i < 3 ? 'done' : i === 3 ? 'now' : 'todo', sec: i < 3 ? 30 : null })),
    at: 3, label: 'tests', since: ago(1), reason: null, files: { run: 2, of: null }, list,
  })
  const live = { action: '', turns: 0, lastOutputAt: new Date(NOW - 23_000).toISOString() }
  const belt = [
    { ...BELT, live, track: track({ mode: 'changed', files: 7 }) },
    { ...BELT, card: 'c4', issue: 3864, live, track: track({ mode: 'whole', why: 'package.json: shared setup or config' }) },
  ]
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt })) })
  await start($, 'main')
  await w.clock.settle()
  const lines = (await units($)).split('\n').filter(l => l.includes('last output'))
  expect(lines).toEqual(['    changed: 7 files · 2 test files · last output 23s ago', '    whole suite · 2 test files · last output 23s ago'])
})

test('a quiet running step\'s seconds since its last output count on each second while the feed does not change', async ($, on) => {
  const live = { ...BELT, live: { action: 'Bash: npm test', turns: 3, lastOutputAt: new Date(NOW - 6000).toISOString() } }
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [live] })) })
  await start($, 'main')
  await units($)
  await w.clock.settle()
  // The pane's activity line gives no seconds since the last output; /units does.
  expect(await units($)).toContain('last output 6s ago')
  await w.clock.advance(3000)
  expect(await units($)).toContain('last output 9s ago')
})

test('a fresh session draws the live feed within a second while its first fetch is still waiting on a slow read', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [BELT] })) })
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'main')
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
  w.hold = undefined
  release()
})

// Issue 506. Bug it catches: the board the live feed draws before the first fetch answers kept the plugin's default
// 12-hour Time, with the Board's Time (time.json) set to 24-hour.
test('the live feed\'s board drawn before the first fetch answers writes the Board\'s 24-hour Time', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(FULL), [`${BOARD}/time.json`]: '{"time":"24-hour"}' })
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'main')
  await w.clock.advance(1000)
  const pane = await draw($, 'Pane')
  expect(pane).toMatch(/WORKER ACTIVITY. #3863  build +\d\d:\d\d PICK ORDER/)
  expect(pane).not.toMatch(/\d [AP]M\b/)
  w.hold = undefined
  release()
})

test('a feed change a poll read before its fetch stalled is drawn within a second, not when the fetch answers', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()) })
  await start($, 'main')
  await units($)
  expect(await draw($, 'Pane')).toContain('nothing on the belt')
  // A card goes on the belt; a poll reads the feed at once, then its fetch (the Fast lane read) stalls.
  w.files.set(FEED, { text: feed(snapshot({ belt: [BELT] })), at: NOW + 500 })
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  const out = units($)
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
  w.hold = undefined
  release()
  await out
  expect(await draw($, 'Pane')).toContain('#3863')
})

test('a control change in the feed (conveyor.sh control pause, then stop) is drawn within a second, and the running loop says nothing', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ health: { loop: true, state: 'running' } })) })
  await start($, 'main')
  await units($)
  expect(await draw($, 'Pane')).not.toMatch(/paused|stopped/)
  w.files.set(FEED, { text: feed(snapshot({ health: { loop: true, state: 'paused' } })), at: NOW + 500 })
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('bookstore paused')
  w.files.set(FEED, { text: feed(snapshot({ health: { loop: true, state: 'stopped' } })), at: NOW + 1500 })
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('bookstore stopped')
  expect(await units($)).toContain('bookstore stopped')
  // a loop that cannot read its control record says so, with the reason.
  w.files.set(FEED, { text: feed(snapshot({ health: { loop: true, state: 'control record unreadable', reason: 'cap 10' } })), at: NOW + 2500 })
  await w.clock.advance(1000)
  expect(await units($)).toContain('bookstore control record unreadable: cap 10')
})

test('a poll whose fetch answers after the feed changed twice keeps the newest board, and a later second does not undo it', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()) })
  await start($, 'main')
  await units($)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  const out = units($)
  w.files.set(FEED, { text: feed(snapshot({ health: { state: 'paused' } })), at: NOW + 500 })
  await w.clock.advance(1000)
  w.files.set(FEED, { text: feed(snapshot({ belt: [BELT], health: { state: 'paused' } })), at: NOW + 1500 })
  await w.clock.advance(1000)
  w.hold = undefined
  release()
  await out
  const pane = await draw($, 'Pane')
  expect(pane).toContain('#3863')
  expect(pane).toContain('bookstore paused')
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
})

test('a feed that comes back while a slow fetch runs is drawn within a second, and the fetch does not draw over it', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()))
  await start($, 'main')
  await units($)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await w.clock.advance(60_000)
  w.files.set(FEED, { text: feed(snapshot({ belt: [BELT] })), at: NOW + 60_500 })
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
  w.hold = undefined
  release()
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#3863')
})

// a running step wrote a new state each second, so the toast check (which runs on each state written) ran again
// with nothing changed. The views' clock is its own atom.
test('a second with a running step and no board change writes no state, so makes no toast check; only the views\' clock moves', async ($, on) => {
  const live = { ...BELT, live: { action: 'Bash: npm test', turns: 3, lastOutputAt: new Date(NOW - 6000).toISOString() } }
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [live] })) })
  await start($, 'main')
  await w.clock.advance(1000)
  const states = () => w.writes.filter(k => k === 'state').length
  const before = states()
  expect(before).toBeGreaterThan(0)
  await w.clock.advance(1000)
  expect(states()).toBe(before)
  expect(await units($)).toContain('last output 8s ago')
})

// the session start waited up to 5 s for the script that names the feed folder.
test('the session start returns before the feed-folder script answers; the feed is drawn within a second once it does, from one run of it', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot({ belt: [{ ...BELT, issue: 6176 }] })) })
  const run = w.run
  let named = () => {}
  const slow = new Promise<void>(r => { named = r })
  w.run = (argv, cwd) => (argv[3] === 'units-feed' ? slow.then(() => run(argv, cwd)) : run(argv, cwd))
  let started = false
  void start($, 'main').then(() => { started = true })
  await w.clock.settle()
  expect(started).toBe(true)
  // The first poll waits on the same run: a fetch now would ask the host for want of the folder.
  expect(fetches(w)).toEqual([])
  named()
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('#6176')
  expect(w.runs.filter(x => x.argv[3] === 'units-feed').length).toBe(1)
})

// units-feed.json is rewritten at least every 10 s, changed or not, and each rewrite was parsed into a new board.
test('a units-feed.json rewrite with only the heartbeat changed builds no new board; a change in the board is drawn', async ($, on) => {
  const w = world(on, 'main', answer(FULL), { [FEED]: feed(snapshot()) })
  await start($, 'main')
  await w.clock.advance(1000)
  const states = () => w.writes.filter(k => k === 'state').length
  const before = states()
  w.files.set(FEED, { text: feed(snapshot(), true, ago(-1)), at: NOW + 1500 })
  await w.clock.advance(1000)
  expect(states()).toBe(before)
  w.files.set(FEED, { text: feed(snapshot({ belt: [BELT] }), true, ago(-2)), at: NOW + 2500 })
  await w.clock.advance(1000)
  expect(states()).toBe(before + 1)
  expect(await draw($, 'Pane')).toContain('#3863')
})

// each /units queued another full fetch (bash, four git calls; ssh with no feed) behind the one out.
test('with a fetch out and one waiting, three more /units in a row start no new fetch', async ($, on) => {
  const w = world(on, 'main', answer(FULL))
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'main')
  await w.clock.settle()
  void units($)
  for (let i = 0; i < 3; i++) await units($)
  w.hold = undefined
  release()
  await w.clock.settle()
  expect(fetches(w).length).toBe(2)
})

// The Foreman indicator (issue 47). Bugs: the Foreman lost its role on a restart, or its waiter or a watcher was gone,
// or the waiter ran on a deleted install, and /units said nothing, so the owner learnt it only when cards landed or
// blocked with no word from the Foreman. The fetch's foreman line (units-fetch.test.sh reads it from a fixture
// Foreman folder with a live stand-in waiter) is given here; this session's id is `me`. One case a fixture.
const COMMIT_A = 'a'.repeat(40)
const COMMIT_B = 'b'.repeat(40)
const UP = 'conveyor:up limit:up alerts:up idle:up'
const withForeman = (fields: string[]) => answer(FULL).replace('\nhost\t', `\nforeman\t${fields.join('\t')}\nhost\t`)
const foremanWorld = async ($: any, on: On, fetch: string) => {
  const w = world(on, 'main', fetch)
  on('session.id', () => ({ value: 'me' }))
  await start($, 'main')
  await w.clock.settle()
  return { w, text: await units($) }
}

test('D1: this session holds the role and its live waiter runs the current install: Foreman listening, in /units and the pane', async ($, on) => {
  const { text } = await foremanWorld($, on, withForeman(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, UP]))
  expect(text).toContain('\nForeman listening\n  role: me (this one) · waiter 4242 on aaaaaaa · watchers: conveyor up, limit up, alerts up, idle up\n')
  const pane = await draw($, 'Pane')
  expect(pane).toContain('Foreman listening')
  // Issue 497: in the pane the details are under Machine details, closed until its Button is pressed. Bug it
  // catches: the waiter and watchers took four lines at the top of the pane, or the Button opened nothing.
  expect(pane).not.toContain('role: me')
  await pressDetails($)
  const open = await draw($, 'Pane')
  expect(open).toContain('role: me (this one) · waiter 4242 on aaaaaaa')
  // Bug: the details were cut at the pane's 72 columns and at a narrow /units, so the last watchers' states were lost.
  expect(open).toContain('alerts up, idle up')
  await pressDetails($)
  expect(await draw($, 'Pane')).not.toContain('role: me')
  const narrow = (await $.command.run({ command: 'units', args: '', origin: { kind: 'composer' }, presentation: { layout: 'main', columns: 40 } })).text as string
  expect(narrow).toContain('\nForeman listening\n  role: me (this one) ·\n    waiter 4242 on aaaaaaa ·\n    watchers: conveyor up, limit up,\n    alerts up, idle up\n')
})

const notListening: [string, string[], string][] = [
  ['D2: the role is held by another session', ['other', '4242', COMMIT_A, 'other', '1', COMMIT_A, UP], 'not the Foreman session'],
  ['D2: the role is held by no session', ['', '', '', '', '0', COMMIT_A, ''], 'not the Foreman session'],
  ['D3: no live waiter', ['me', '4242', COMMIT_A, 'me', '0', COMMIT_A, ''], 'no waiter running'],
  // Issue 215: the owner saw the watcher as down while it was only being started again, and never why one was down.
  ['a waiter that ended under a minute ago', ['me', '4242', COMMIT_A, 'me', '0', COMMIT_A, '', 'starting again'], 'waiter starting again'],
  ['a waiter down for over a minute, with why', ['me', '4242', COMMIT_A, 'me', '0', COMMIT_A, '', "down: the session's process 77 has ended"],
    "waiter down: the session's process 77 has ended"],
  ['D3: the waiter names a commit other than the project\'s current one', ['me', '4242', COMMIT_B, 'me', '1', COMMIT_A, UP], 'waiter on an old install'],
  ['a watcher has exited and not come back', ['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, 'conveyor:up limit:up alerts:up idle:down'], 'watcher down: idle'],
]
for (const [what, fields, why] of notListening) {
  test(`${what}: Foreman not listening: ${why}, in /units and the pane`, async ($, on) => {
    const { text } = await foremanWorld($, on, withForeman(fields))
    expect(text).toContain(`\nForeman not listening: ${why}\n`)
    expect(text).not.toContain('Foreman listening')
    expect(await draw($, 'Pane')).toContain(`Foreman not listening: ${why}`)
  })
}

// Issue 139: a plugin problem the Foreman noted needs the owner, who alone can fix or file it in the plugin's
// repository. Bug it catches: the note sat in its file and /units never said so. Bug (review): the file was a bare
// path, which a terminal does not open: it is a file:// link, its space encoded so the link is whole.
test('plugin problems the Foreman noted: "N plugin problems noted" with a link to the file, in /units and the pane', async ($, on) => {
  const fetch = withForeman(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, UP]).replace('\nhost\t', '\npluginbugs\t2\t/r/my main/conveyor/state/foreman/plugin-bugs.md\nhost\t')
  const { text } = await foremanWorld($, on, fetch)
  expect(text).toContain('\n2 plugin problems noted\n  file:///r/my%20main/conveyor/state/foreman/plugin-bugs.md\n')
  // The pane says it on its status line, in the warning colour's `!` form.
  expect(await draw($, 'Pane')).toContain('! 2 plugin problems')
})

// Bugs it catches (review follow-ups of #2877): in a 24-column dock the plugin problems' link was one row of 59
// columns (two spaces and the 57-column URL), in Machine details and in the pane with no snapshot (foremanModel); a link broken over rows, whose only
// URL was `file:///r/my%20main/co`, a wrong file; and a Link whose label was the URL cut to the pane, which Claude Code
// 2.1.337 draws with hyperlinks off (FORCE_HYPERLINK=0) as the label, a space and the whole URL, a row wider than 24 again.
// The terminal pane draws a Link with no label, so it shows the URL alone, and only where the whole URL fits; in a
// narrower pane, a line that points to /units. Desktop at 24 columns and /units at 40 keep the whole URL as text (the
// Desktop row lost it for the pointer line: review E2).
test('in a 24-column dock the plugin problems link row fits the pane with hyperlinks off, in Machine details and with no snapshot', async ($, on) => {
  const fetch = withForeman(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, UP]).replace('\nhost\t', '\npluginbugs\t2\t/r/my main/conveyor/state/foreman/plugin-bugs.md\nhost\t')
  const link = 'file:///r/my%20main/conveyor/state/foreman/plugin-bugs.md'
  await foremanWorld($, on, fetch)
  await pressDetails($)
  const drawn = async (surface: 'terminal' | 'desktop', bodyColumns: number) => {
    const ui = await ($ as any).ui.mount({ plugin: 'conveyor-belt', surface, component: 'Pane', requestId: 'units', props: { title: 'Conveyor', isFocused: false, bodyColumns, placement: 'dock' } })
    const links = ((await ui.findAll({ type: 'Link' })) as { props: Record<string, unknown> }[]).map(l => l.props as { href: string; label?: string })
    const texts = ((await ui.findAll({ type: 'Text' })) as { text: string }[]).map(t => t.text)
    await ui.unmount()
    return { links, texts }
  }
  // The kit gives the element tree, not the terminal's cells, and FORCE_HYPERLINK=0 changes only how Claude Code draws
  // a Link of that tree. So the case applies Claude Code 2.1.337's no-hyperlink form to each Link: the label, a space
  // and the whole URL; with no label, the URL alone.
  const shown = (l: { href: string; label?: string }) => (l.label === undefined ? l.href : `${l.label} ${l.href}`)
  const term = await drawn('terminal', 24)
  expect([term.links, term.texts.includes('its file: see /units')], 'terminal at 24: no Link, and the line that points to /units').toEqual([[], true])
  const wide = await drawn('terminal', 72)
  expect(wide.links.map(l => [l.href, shown(l) === link, cols(`  ${shown(l)}`) <= 72]), 'terminal at 72: the Link, its no-hyperlink text the URL alone, and whether it fits').toEqual([[link, true, true]])
  const desk = await drawn('desktop', 24)
  expect([desk.links, desk.texts.includes(link)], 'Desktop at 24: no Link, and the whole URL as text').toEqual([[], true])
  // With no snapshot the pane's lines come from foremanModel. Each row as the pane's own draw makes it, with each Link
  // in its no-hyperlink form, so a run that the draw makes a Link (u) counts its whole URL.
  const f = parseFetch(fetch)
  const s: State = { now: NOW, ...boardOf(f), snap: null, pluginBugs: f?.pluginBugs ?? null, limit: null, fast: { state: 'unread' }, research: { state: 'none' } }
  const Text = (p: object) => ({ type: 'Text', props: p })
  const Link = (p: object) => ({ type: 'Link', props: p })
  const rows = (w: number) => paneParts(s, w, 0).rest.map((l, i) => (drawLine(Text, l, `n${i}`, undefined, undefined, undefined, Link) as any[])
    .map(x => (x.type === Link || x.type === 'Link' ? shown(x.props): [x.props.children].flat().join(''))).join(''))
  const narrow = rows(24)
  expect([narrow.includes('  its file: see /units'), narrow.filter(t => cols(t) > 24)], 'the no-snapshot pane at 24, hyperlinks off: the pointer line, and the rows wider than 24').toEqual([true, []])
  expect(rows(72).filter(t => t.includes(link)), 'the no-snapshot pane at 72, hyperlinks off: the Link row shows the URL once').toEqual([`  ${link}`])
  for (const [what, st] of [['no snapshot', s], ['a snapshot', { ...s, snap: boardOf(f).snap }]] as const) {
    expect(tableText(st, 40).split('\n'), `/units at 40 columns with ${what}`).toContain(`  ${link}`)
  }
})

// Issue 383: /units ran the plugin copy's fetch, an older one than the engine that wrote waiter.pid with four fields;
// it read `<session's process> <session>` as the waiter's session, which never equals this one, so /units said the
// Foreman was not listening while it was. Here the plugin copy's fetch answers that misread, and the fetch of the
// install of the commit this machine took (a pack that follows main) answers as the engine that wrote the file.
const INSTALL = `${HOME}/.local/share/conveyor/versions/${COMMIT_A}/hooks/units-fetch.sh`
const installWorld = (on: On, pack: object, files: Record<string, string>) => {
  const w = world(on, 'main', '', files, true, { HOME })
  w.files.set(`${MAIN}/.conveyor/project.json`, { text: JSON.stringify(pack), at: 0 })
  on('session.id', () => ({ value: 'me' }))
  const run = w.run
  w.run = (argv, cwd) => {
    if (argv[0] === 'bash' && argv[1]?.endsWith('/hooks/units-fetch.sh'))
      w.fetch = withForeman(['me', '4242', COMMIT_A, argv[1] === INSTALL ? 'me' : '30156 me', '1', COMMIT_A, UP])
    return run(argv, cwd)
  }
  return w
}

test('issue 383: the fetch runs from the install of the engine the project took, so a four-field waiter.pid reads as listening', async ($, on) => {
  const w = installWorld(on, { plugin: { follow: 'main' } }, { [`${MAIN}/.git/conveyor-engine.json`]: JSON.stringify({ commit: COMMIT_A }), [INSTALL]: '#!/bin/bash' })
  await start($, 'main')
  await w.clock.settle()
  expect(fetches(w).length).toBeGreaterThan(0)
  expect(fetches(w).every(r => r.argv[1] === INSTALL)).toBe(true)
  expect(await units($)).toContain('\nForeman listening\n')
})

// The other side: a pack whose pinned commit has no install on this machine yet still gets a fetch (the plugin's own).
test('issue 383: a pinned commit with no install yet runs the plugin copy\'s fetch', async ($, on) => {
  const w = installWorld(on, { plugin: { commit: COMMIT_A } }, {})
  await start($, 'main')
  await w.clock.settle()
  expect(fetches(w).length).toBeGreaterThan(0)
  expect(fetches(w).every(r => r.argv[1] !== INSTALL)).toBe(true)
  expect(await units($)).toContain('\nForeman not listening')
})

test('D4: no Foreman is expected (the fetch prints no foreman line): no indicator anywhere', async ($, on) => {
  const { text } = await foremanWorld($, on, answer(FULL))
  expect(text).not.toContain('Foreman')
  expect(await draw($, 'Pane')).not.toContain('Foreman')
})

// Bug: a snapshot that could not be read hid the indicator in every view, though the Foreman's state is read from its
// own folder on this machine, not from the snapshot.
test('a snapshot that cannot be read still shows the Foreman indicator in /units and the pane', async ($, on) => {
  const fetch = answer(null, 'host\tbuildbox\tssh\t255').replace('\nhost\t', `\nforeman\t${['other', '4242', COMMIT_A, 'other', '1', COMMIT_A, UP].join('\t')}\nhost\t`)
  const { text } = await foremanWorld($, on, fetch)
  expect(text.startsWith(`${CANNOT}\nForeman not listening: not the Foreman session\n  role: other · waiter 4242 on aaaaaaa for other · watchers: conveyor up`)).toBe(true)
  expect(await draw($, 'Pane')).toContain('Foreman not listening: not the Foreman session')
  expect(await draw($, 'Pane')).toContain('role: other')
})

// Issue 2703: a new waiter writes waiter.pid before it starts its watchers, and the fetch then says each one is
// starting. Bug it catches: /units said "watcher down: conveyor" after each stop of the Foreman while every watcher ran.
const STARTING = 'conveyor:starting limit:starting alerts:starting idle:starting'
test('D2: a fetch line with every watcher starting draws the Foreman as listening, with no watcher down', async ($, on) => {
  const { text } = await foremanWorld($, on, withForeman(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, STARTING]))
  expect(text).toContain('\nForeman listening\n  role: me (this one) · waiter 4242 on aaaaaaa · watchers: conveyor starting, limit starting,\n    alerts starting, idle starting\n')
  expect(text).not.toContain('watcher down')
  expect(await draw($, 'Pane')).toContain('Foreman listening')
})

// A /clear gives the Foreman's folder a new role mark, and /units showed it only at the next fetch (a minute, or a slow
// one's 75 s later). The mod looks at the write times of `session` and waiter.pid each second and, on a change, reads
// the Foreman line alone. The folder is the one the fetch's foremandir line names.
const FD = '/r/state/bookstore/foreman'
const MARK = `${FD}/session`
const PID = `${FD}/waiter.pid`
const inFolder = (fields: string[]) => withForeman(fields).replace('\nhost\t', `\nforemandir\t${FD}\nhost\t`)
const OTHER = inFolder(['other', '4242', COMMIT_A, 'other', '1', COMMIT_A, UP])
const MINE = inFolder(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, UP])
const clearWorld = async ($: any, on: On) => {
  const w = world(on, 'main', OTHER, { [MARK]: 'other 2026-11-21T00:00:00Z', [PID]: '4242 a other' })
  on('session.id', () => ({ value: 'me' }))
  await start($, 'main')
  await w.clock.settle()
  // The first fetch names the folder with no earlier look at it, so the next second reads the line once; the cases
  // below start after that read.
  await w.clock.advance(1000)
  expect(foremanReads(w).length).toBe(1)
  return w
}

// Bug it catches: the row waited for the minute's fetch, so a /clear showed the new Foreman late.
test('a role mark that now names this session shows this session as the Foreman within a second, with no fetch', async ($, on) => {
  const w = await clearWorld($, on)
  expect(await draw($, 'Pane')).toContain('Foreman not listening: not the Foreman session')
  const polled = fetches(w).length
  w.fetch = MINE
  w.files.set(MARK, { text: 'me 2026-11-21T00:00:01Z', at: NOW + 500 })
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('Foreman listening')
  expect(foremanReads(w).length).toBe(2)
  expect(fetches(w).length).toBe(polled)
  // The change is read once: the seconds after it read nothing more.
  await w.clock.advance(3000)
  expect(foremanReads(w).length).toBe(2)
})

// Bug it catches: the first fetch (no Foreman folder known yet) read the old role, and the mark's new write time was
// then saved as already seen, so a /clear during that fetch showed only at the next poll.
test('a role mark changed while the first fetch runs is read within a second after it', async ($, on) => {
  const w = world(on, 'main', OTHER, { [MARK]: 'other 2026-11-21T00:00:00Z', [PID]: '4242 a other' })
  on('session.id', () => ({ value: 'me' }))
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await start($, 'main')
  w.files.set(MARK, { text: 'me 2026-11-21T00:00:01Z', at: NOW + 500 })
  w.hold = undefined
  w.fetch = OTHER
  release()
  await w.clock.settle()
  w.fetch = MINE
  await w.clock.advance(1000)
  expect(await draw($, 'Pane')).toContain('Foreman listening')
  expect(fetches(w).length).toBe(1)
})

// Bug it catches: a check that read the Foreman line each second (a process a second) instead of only on a change.
test('a second with no change to the role mark or waiter.pid reads nothing', async ($, on) => {
  const w = await clearWorld($, on)
  const [foreman, reads] = [foremanReads(w).length, w.reads.length]
  await w.clock.advance(4000)
  // No Foreman read, no fetch, and neither file read (the short `stamp` check is its own, not under test here).
  expect(foremanReads(w).length).toBe(foreman)
  expect(fetches(w).length).toBe(1)
  expect(w.reads.slice(reads).filter(p => p === MARK || p === PID)).toEqual([])
})

// Bug it catches: only the role mark was watched, so a waiter that started or ended showed at the next fetch.
test('a waiter.pid that changes is read within a second as well', async ($, on) => {
  const w = await clearWorld($, on)
  w.fetch = inFolder(['me', '4242', COMMIT_A, 'me', '0', COMMIT_A, '', 'down: ended'])
  w.files.set(PID, { text: '4243 a other', at: NOW + 500 })
  await w.clock.advance(1000)
  expect(foremanReads(w).length).toBe(2)
  expect(await draw($, 'Pane')).toContain('Foreman not listening: waiter down: ended')
})

// Issue 2703: the waiter writes watchers.pid once its watchers run, after waiter.pid. Bug it catches: only the role
// mark and waiter.pid were watched, so a read in the gap before the watchers started (each one starting) stayed until
// the minute's fetch.
test('D2: a watchers.pid that changes makes the tick read the Foreman line again within a second', async ($, on) => {
  const w = await clearWorld($, on)
  w.fetch = inFolder(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, 'conveyor:up limit:up alerts:up idle:down'])
  w.files.set(PID, { text: '4243 a me', at: NOW + 500 })
  await w.clock.advance(1000)
  expect(foremanReads(w).length).toBe(2)
  expect(await draw($, 'Pane')).toContain('Foreman not listening: watcher down: idle')
  // Only watchers.pid changes now: the row is drawn from a new read.
  w.fetch = MINE
  w.files.set(`${FD}/watchers.pid`, { text: '4300 1\n', at: NOW + 1500 })
  await w.clock.advance(1000)
  expect(foremanReads(w).length).toBe(3)
  expect(await draw($, 'Pane')).toContain('Foreman listening')
  // The waiter writes watchers.pid again each time it starts a watcher: a rewrite of the file that is already there is
  // read too. The rewrite keeps the file's size, so only its write time changes. Bug it catches: a key that changed
  // only when watchers.pid came or went, or that was built from its size rather than its write time (review F2).
  w.fetch = inFolder(['me', '4242', COMMIT_A, 'me', '1', COMMIT_A, 'conveyor:up limit:up alerts:down idle:up'])
  w.files.set(`${FD}/watchers.pid`, { text: '4301 1\n', at: NOW + 2500 })
  await w.clock.advance(1000)
  expect(foremanReads(w).length).toBe(4)
  expect(await draw($, 'Pane')).toContain('Foreman not listening: watcher down: alerts')
})

// Issue 1449 (R441). Bug it catches: the changed record was dropped from the ones to build fresh when its fetch failed,
// and the checksums already held its new value, so no later check saw it move and the old board stayed to the minute's poll.
// The fetch fails four ways: it does not run (exit 1), the host does not answer in time (its host line says 124, and the
// script still exits 0), the record's snapshot comes back null, or the host answers (exit 0) with no row for the record.
const FAILS: [string, (w: World) => void][] = [
  ['the fetch exits with an error', w => { w.fetchRc = 1 }],
  ['the host times out', w => { w.fetch = answer(snapshot(), 'host\tbuildbox\tssh\t124') }],
  ['the record\'s snapshot is null', w => { w.fetch = answer('null') }],
  ['the host answers with no row for the record', w => { w.fetch = answer(null) }],
]
for (const [what, fail] of FAILS) {
  test(`with no feed, a fresh fetch that fails (${what}) is asked for again at the next check, though the record's checksum already moved`, async ($, on) => {
    const w = world(on, 'main', answer(snapshot()))
    let stamp = 'stamps\tlocal\nbookstore\t4294967295 0\n'
    const base = w.run
    w.run = (argv, cwd) => {
      if (argv[2] !== 'stamp') return base(argv, cwd)
      w.runs.push({ argv: [...argv], cwd })
      return { value: { exitCode: 0, stdout: stamp, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
    }
    await start($, 'main')
    await w.clock.settle()
    stamp = 'stamps\tlocal\nbookstore\t3962379231 20\n'
    fail(w)
    await w.clock.advance(5000)
    await w.clock.settle()
    expect(fetches(w).map(r => r.argv.slice(2))).toEqual([[], ['fresh', 'bookstore']])
    // The host answers again, the checksum unchanged since: the record is still asked for fresh.
    w.fetchRc = 0
    w.fetch = answer(snapshot({ belt: [BELT] }))
    await w.clock.advance(5000)
    await w.clock.settle()
    expect(fetches(w).map(r => r.argv.slice(2))).toEqual([[], ['fresh', 'bookstore'], ['fresh', 'bookstore']])
    expect(await draw($, 'Pane')).toContain('#3863')
  })
}

// Issue 1449 (R443). Bug it catches: the check stood down for any fresh units-feed.json, but the Board writes
// records null before it has a snapshot, which the mod refuses: no board came from the feed and no check ran either.
test('with a fresh units-feed.json that holds no records, the 5 s check still runs', async ($, on) => {
  const w = world(on, 'main', answer(snapshot()), { [FEED]: JSON.stringify({ host: 'buildbox', records: null, stream: { live: true, heardAt: ago(0), since: null, error: null } }) })
  const base = w.run
  w.run = (argv, cwd) => {
    if (argv[2] !== 'stamp') return base(argv, cwd)
    w.runs.push({ argv: [...argv], cwd })
    return { value: { exitCode: 0, stdout: 'stamps\tlocal\nbookstore\t4294967295 0\n', stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  }
  await start($, 'main')
  await w.clock.settle()
  const before = checks(w).length
  await w.clock.advance(5000)
  await w.clock.settle()
  expect(checks(w).length, 'checks after the first 5 s with a feed file whose records are null').toBeGreaterThan(before)
})

// The Actions tab (issue 2011): a fixture snapshot of the session's own project, running with a card on the belt, one
// card that waits for your yes and one blocked, two landed commits not pushed, a full test run and an open pull request.
const BLOCKED = { card: 'c4-3850', issue: 3850, title: 'Logo upload', reason: 'review 3 was NO-GO', since: ago(90) }
const ACTING = snapshot({
  needsYou: { waiting: [WAITING], blocked: [BLOCKED] }, belt: [BELT],
  health: { state: 'running', loop: true, machine: null, unpushed: [{ card: 'c5-3862', issue: 3862 }, { card: 'c6-3870', issue: 3870 }], landingPr: { number: 2011, cards: 2 } },
  suites: [{ kind: 'full', sha: 'f1d6', since: ago(130), ended: ago(120), state: 'passed', suiteResult: 'passed' }],
  control: { mode: 'run' }, fullTest: { command: true, why: null, running: null, last: null },
})
const PANE = { title: 'Conveyor', isFocused: true, bodyColumns: 72, placement: 'dock' }
const mountPane = ($: any, props: Record<string, unknown> = PANE) => $.ui.mount({ plugin: 'conveyor-belt', surface: 'terminal', component: 'Pane', requestId: 'units', props })
type Found = { key: string | undefined; props: Record<string, unknown>; text: string }
const buttons = async ($: any) => {
  const ui = await mountPane($)
  const all = (await ui.findAll({ type: 'Button' })) as Found[]
  await ui.unmount()
  return all
}
// A key pressed while the pane has the focus: the Button that holds that hotkey, pressed. false when none holds it.
// At 120 columns, where the five tabs fit on one line, so each tab's Button holds its key: a narrower row folds them
// under `+<n> more`, and there the pane's ui.key hook takes 1 to 5 (tabKeys, tested by its own case).
const key = async ($: any, k: string) => {
  const ui = await mountPane($, { ...PANE, bodyColumns: 120 })
  const b = ((await ui.findAll({ type: 'Button' })) as Found[]).find(x => x.props.hotkey === k)
  if (b) await ui.press({ key: b.key })
  await ui.unmount()
  return !!b
}
const acts = (w: World) => w.runs.filter(r => r.argv[0] === 'bash' && r.argv[2] === 'act').map(r => r.argv.slice(3))
const openActions = async ($: any, on: On) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  return w
}

// Bug it catches: a pane that drew an action on its Board tab, or no Actions tab, or an Actions tab without one of
// its three parts for a snapshot that has each. Its fetch is a build machine's (snapshots over ssh) that names the own
// project, as units-fetch.sh does by the checkout's folder name (issue 2879): the keys p, s, a and PUSH AND TESTS.
test('the pane opens on the Board tab with no action button; 2 shows the Actions tab with CONTROLS, PUSH AND TESTS and NEEDS YOU', async ($, on) => {
  const w = await openActions($, on)
  const board = await buttons($)
  expect(board.map(b => [b.key, b.props.hotkey]), 'the Board tab\'s buttons').toEqual([['tab-more', undefined], ['details', 'm']])
  expect(board[0]?.props.label).toBe('+4 more')
  expect(await key($, '2')).toBe(true)
  const text = await draw($, 'Pane', PANE)
  for (const part of ['CONTROLS', 'bookstore  running', 'every project', 'PUSH AND TESTS · bookstore', '2 landed, not pushed', 'full test suite', 'passed 2h 0m ago', 'pull request #2011 · 2', 'NEEDS YOU', '#3861 waits for your yes', '#3850 blocked: review 3 was NO-GO']) {
    expect(text, `the Actions tab for the fixture snapshot shows ${part}`).toContain(part)
  }
  const shown = await buttons($)
  expect(shown.map(b => [b.props.label, b.props.hotkey ?? null]), 'the Actions tab\'s buttons and keys').toEqual([
    ['+4 more', null], ['Pause after current', 'p'], ['Stop now: requeue 1', 's'], ['Pause all projects', 'a'],
    ['Push landed', 'l'], ['Push now', 'n'], ['Run full test suite', 't'], ['Merge the pull request', 'g'],
    ['Approve', null], ['Decline', null], ['Retry', null], ['Hold', null], ['Close', null]])
  expect(acts(w)).toEqual([])
  // 1 goes back to the Board tab.
  expect(await key($, '1')).toBe(true)
  expect((await buttons($)).map(b => b.key)).toEqual(['tab-more', 'details'])
})

// #2879 review: the fetch ran with no feed and named bakery its own at owner@buildbox (ownat); a feed then comes, or
// changes, and the next second draws it with no fetch. Bug it catches: a feed of another machine (owner@oven), or of
// the same machine with bookstore on another main, was drawn with the own project's keys and PUSH AND TESTS while the
// actions still went to buildbox.
test('a feed that comes between fetches gets the own project\'s keys only on the ownat machine and main', async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  expect(await key($, '2')).toBe(true)
  const owned = async () => (await buttons($)).some(b => b.props.hotkey === 'l')
  expect(await owned(), 'no feed: the host board, own bookstore').toBe(true)
  const before = fetches(w).length
  const base = JSON.parse(feed(ACTING))
  const steps: [string, Record<string, unknown>, boolean][] = [
    ['feed at owner@oven, bookstore on the ownat main', { ...base, ssh: 'owner@oven' }, false],
    ['feed at owner@buildbox, bookstore on another main', { ...base, records: [{ ...base.records[0], main: '/r/other' }] }, false],
    ['feed at owner@buildbox, bookstore on the ownat main', base, true],
  ]
  for (const [i, [what, f, has]] of steps.entries()) {
    w.files.set(FEED, { text: JSON.stringify(f), at: NOW + 500 * (i + 1) })
    await w.clock.advance(1000)
    expect(await owned(), what).toBe(has)
    expect((await draw($, 'Pane', PANE)).includes('PUSH AND TESTS · bookstore'), what).toBe(has)
  }
  expect(fetches(w).length, 'each feed drawn with no fetch').toBe(before)
})

// Bug it catches: a two-press action sent on its first press, or a first press never forgotten (a press minutes later
// stopped the loop with no warning).
test('s once runs nothing and reads Press s again; s again within 5 s runs act stop; a first press and then 6 s runs nothing', async ($, on) => {
  const w = await openActions($, on)
  await key($, '2')
  expect(await key($, 's')).toBe(true)
  expect(acts(w), 'commands after one press of s').toEqual([])
  expect((await buttons($)).map(b => b.props.label)).toContain('Press s again: stop now and requeue 1 card')
  await w.clock.advance(4000)
  await key($, 's')
  await w.clock.settle()
  expect(acts(w), 'commands after s, then s 4 s later').toEqual([['bookstore', 'stop']])
  expect(w.runs.find(r => r.argv[2] === 'act')?.cwd).toBe(MAIN)
  expect(await draw($, 'Pane', PANE)).toContain('Stopped bookstore: 1 card went back to the queue.')
  // Armed again, then 6 s: the first press is forgotten, and the next press only arms it.
  await key($, 's')
  await w.clock.advance(6000)
  await w.clock.settle()
  expect((await buttons($)).map(b => b.props.label), 'the buttons 6 s after a first press of s').toContain('Stop now: requeue 1')
  await key($, 's')
  await w.clock.settle()
  expect(acts(w), 'commands after s, 6 s, then s').toEqual([['bookstore', 'stop']])
})

// Bug it catches (#2011, review): g g sent merge-pr with no number, so the host merged whatever pull request was open
// then, not the #2011 the pane asked you to confirm (conveyor.sh pr merge 2011 refuses when another one is open).
test('g twice runs act merge-pr with the number of the pull request the pane shows', async ($, on) => {
  const w = await openActions($, on)
  await key($, '2')
  await key($, 'g')
  await key($, 'g')
  await w.clock.settle()
  expect(acts(w), 'commands after g g on the Actions tab showing pull request #2011').toEqual([['bookstore', 'merge-pr', '2011']])
})

// Bug it catches: the pane offered no Release without tests, sent it on one press (a release cannot be undone), sent
// it with no version or another one than its words named, or still offered it once the release record was released.
test('Release without tests arms on its first press with its version in the words, sends act release-skip <version> on the second, and is gone once released', async ($, on) => {
  const rel = (state: string) => JSON.stringify({ ...JSON.parse(ACTING), suites: [{ kind: 'release', version: '1.3.0', step: 'release-prep', sha: 'b'.repeat(40), since: ago(12), ended: ago(10), state, reasons: [] }] })
  const w = world(on, 'main', answer(rel('refused')))
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const press = async () => {
    const ui = await mountPane($)
    await ui.press({ key: 'release-skip:1.3.0' })
    await ui.unmount()
    await w.clock.settle()
  }
  expect((await buttons($)).find(b => b.key === 'release-skip:1.3.0')?.props.label, 'the button for release 1.3.0, refused').toBe('Release without tests')
  await press()
  expect(acts(w), 'commands after one press of Release without tests').toEqual([])
  expect((await buttons($)).find(b => b.key === 'release-skip:1.3.0')?.props.label, 'the armed words').toBe('Click again: release 1.3.0 without tests')
  await press()
  expect(acts(w), 'commands after two presses of Release without tests').toEqual([['bookstore', 'release-skip', '1.3.0']])
  w.fetch = answer(rel('released'))
  await w.clock.advance(60_000)
  await w.clock.settle()
  expect((await buttons($)).map(b => b.key), 'the buttons once release 1.3.0 is released').not.toContain('release-skip:1.3.0')
})

// Bug it catches: the pane offered Release without tests where the Board hides it and the engine refuses or harms:
// for a refused record whose tag v1.3.0 exists already (relskip() refuses a tag that exists), and while the release
// step of 1.3.0 runs (a second skip stops that release). Each is one fetch the 5 s check reads.
test('Release without tests is not offered for a version tagged already, nor while the release step runs', async ($, on) => {
  const rel = (over: object, tag: string) => JSON.stringify({ ...JSON.parse(ACTING), release: { tag },
    suites: [{ kind: 'release', version: '1.3.0', step: 'release-prep', sha: 'b'.repeat(40), since: ago(12), ended: ago(10), state: 'refused', reasons: [], ...over }] })
  const w = world(on, 'main', answer(rel({}, 'v1.3.0')))
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const keys = async () => (await buttons($)).map(b => b.key)
  expect(await keys(), 'the buttons for release 1.3.0 refused, with the tag v1.3.0 on main').not.toContain('release-skip:1.3.0')
  w.fetch = answer(rel({ step: 'release', ended: null, state: 'running' }, 'v1.2.0'))
  await w.clock.advance(60_000)
  await w.clock.settle()
  expect(await keys(), 'the buttons while the release step of 1.3.0 runs').not.toContain('release-skip:1.3.0')
  w.fetch = answer(rel({}, 'v1.2.0'))
  await w.clock.advance(60_000)
  await w.clock.settle()
  expect(await keys(), 'the buttons for release 1.3.0 refused, with v1.2.0 the newest tag').toContain('release-skip:1.3.0')
})

// Bug it catches (#2148): the Actions tab gave no way to the release notes drafted in the state folder, which only the
// Board's Release panel shows and edits; or it linked to a Board address of its own, not the one board_url in
// .claude/hooks/lib/board-open.sh gives (the session's port), named a draft already released (release keeps the draft
// in the state folder) or an older draft (the first unreleased one listed, or the highest by text), or showed a line
// for each draft; or its link did not name the project and the version, so the Board opened the notes of its next
// version (or of another project). Three drafts, 1.3.0, 1.10.0 and 1.2.0 (released: v1.2.0 is the tag), give one line
// for 1.10.0; after the release of 1.10.0 none.
test('Release notes <version> links to the Board\'s #release-notes for the newest unreleased draft, one line, and is gone after its release', async ($, on) => {
  const rel = (tag: string) => answer(JSON.stringify({ ...JSON.parse(ACTING), release: { tag, drafts: ['1.3.0', '1.10.0', '1.2.0'] } }))
  const w = world(on, 'main', rel('v1.2.0'))
  w.boardUrl = 'https://localhost:09443/'
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const pane = await draw($, 'Pane', PANE)
  expect(pane.match(/Release notes/g), `the Release notes lines with drafts 1.3.0, 1.10.0 and 1.2.0 and the tag v1.2.0: ${pane}`).toEqual(['Release notes'])
  expect(pane, 'the line of draft 1.10.0 and its link, with the project and the version').toMatch(/Release notes 1\.10\.0 +https:\/\/localhost:09443\/\?notesOf=bookstore&notes=1\.10\.0#release-notes/)
  w.fetch = rel('v1.10.0')
  await w.clock.advance(60_000)
  await w.clock.settle()
  expect(await draw($, 'Pane', PANE), 'the Actions tab once v1.10.0 is the tag, all drafts still in the state folder').not.toContain('Release notes')
})

// Bug it catches (#2011, review E1): a first g for #2011 armed Merge for any pull request, so when the 5 s check
// fetched a snapshot with #2012 in its place, the next g sent merge-pr 2012 with no press that asked for #2012.
test('g for #2011, then a fetch that shows #2012, then g only arms Merge for #2012; g again sends merge-pr 2012', async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  let stamp = 'stamps\tlocal\nbookstore\t4294967295 0\n'
  const base = w.run
  w.run = (argv, cwd) => {
    if (argv[2] !== 'stamp') return base(argv, cwd)
    w.runs.push({ argv: [...argv], cwd })
    return { value: { exitCode: 0, stdout: stamp, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
  }
  await start($, 'main')
  await w.clock.settle()
  // Checks run at 0, 5 and 10 s: the first g at 2.5 s, the check that sees #2012 at 5 s, the next g at 5 s.
  await w.clock.advance(2500)
  await w.clock.settle()
  await key($, '2')
  await key($, 'g')
  stamp = 'stamps\tlocal\nbookstore\t3962379231 20\n'
  w.fetch = answer(ACTING.replace('"number":2011', '"number":2012'))
  await w.clock.advance(2500)
  await w.clock.settle()
  expect(await draw($, 'Pane', PANE), 'the pane after the fetch that shows #2012').toContain('pull request #2012')
  await key($, 'g')
  await w.clock.settle()
  expect(acts(w), 'commands after g for #2011, then g for #2012').toEqual([])
  expect((await buttons($)).map(b => b.props.label)).toContain('Press g again: merge pull request #2012')
  await key($, 'g')
  await w.clock.settle()
  expect(acts(w), 'commands after g for #2011, then g g for #2012').toEqual([['bookstore', 'merge-pr', '2012']])
})

// Bug it catches: an action key that pressed its button from the Board tab, where no action is drawn.
test('p on the Board tab runs nothing', async ($, on) => {
  const w = await openActions($, on)
  expect(await key($, 'p'), 'a Button with the key p on the Board tab').toBe(false)
  const ui = await mountPane($)
  await expect(ui.press({ key: 'pause:bookstore' })).rejects.toThrow()
  await ui.unmount()
  expect(acts(w)).toEqual([])
})

// Bug it catches: a one-press action whose done line has no Undo, or an Undo that sends anything but actions.json's
// undo for it.
test('Pause then u runs pause then resume; the line reads Sending… while it is out, and the host\'s answer when refused', async ($, on) => {
  const w = await openActions($, on)
  await key($, '2')
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  expect(await key($, 'p')).toBe(true)
  expect(await draw($, 'Pane', PANE), 'the line while pause is out').toContain('Sending…')
  release()
  w.hold = undefined
  await w.clock.settle()
  expect(await draw($, 'Pane', PANE)).toContain('Paused bookstore after current: the cards in progress finish.')
  expect(await key($, 'u')).toBe(true)
  await w.clock.settle()
  expect(acts(w), 'commands after p, then u').toEqual([['bookstore', 'pause'], ['bookstore', 'resume']])
  expect(await draw($, 'Pane', PANE)).toContain('Undone.')
  // A refused action: its line gives the host's answer.
  w.fetchRc = 2
  w.fetch = 'control_cli.py: conveyor/host.json has no record bookstore; nothing changed'
  await key($, 'p')
  await w.clock.settle()
  expect(await draw($, 'Pane', PANE)).toContain('Not done: control_cli.py: conveyor/host.json has no record bookstore; nothing changed')
})

// The pane's lines as the terminal draws them, from the tree it was given: a column Box puts each child on a line of
// its own, any other Box puts them side by side; a Button is `[ label ]`.
type Node = string | { type: string; props?: Record<string, unknown>; children?: Node[] }
// A card Button (one that holds a Box: the Needs you tab's) is its children.
const asText = (n: Node): string => typeof n === 'string' ? n
  : n.type === 'Button' && !(n.children ?? []).some(c => typeof c === 'object') ? `[ ${n.props?.label} ]`
  : (n.children ?? []).map(asText).join(n.type === 'Box' && n.props?.flexDirection === 'column' ? '\n' : '')
const paneLines = async ($: any, bodyColumns: number) => {
  const ui = await mountPane($, { ...PANE, bodyColumns })
  const lines = asText(await ui.drawn()).split('\n')
  await ui.unmount()
  return lines
}
// The lines of the Actions tab from its CONTROLS head to the head after `last`.
const between = (lines: string[], last: string) => lines.slice(lines.indexOf('CONTROLS'), lines.indexOf(last))

// Bug it catches (issue 2086): tabs that showed no key `1` to `5`, so the keys that switch them were hidden, and
// an Actions tab with no blank line before a section title, its sections run together.
test('each tab shows its key, 1 to 5, and a blank line comes before each Actions section title', async ($, on) => {
  await openActions($, on)
  const board = await paneLines($, 120)
  expect(board.filter(l => l.includes('Needs you ·')), 'the tab line on the Board tab with two cards that need you').toEqual([' Board  1 [ Actions ] 2 [ On the belt · 1 ] 3 [ Needs you · 2 ] 4 [ Landed · 0 ] 5'])
  await key($, '2')
  expect((await paneLines($, 120)).filter(l => l.includes('Needs you ·')), 'the tab line on the Actions tab').toEqual(['[ Board ] 1  Actions  2 [ On the belt · 1 ] 3 [ Needs you · 2 ] 4 [ Landed · 0 ] 5'])
  const lines = await paneLines($, 72)
  for (const title of ['CONTROLS', 'PUSH AND TESTS · bookstore', 'NEEDS YOU']) {
    const at = lines.indexOf(title)
    expect(at > 0 ? lines[at - 1] : `no line ${title}`, `the line before the section title ${title}`).toBe(' ')
  }
})

// The tab row's lines and its body's, as the terminal draws them, in one mounted pane.
const tabsAndBody = async (ui: any) => {
  const boxes = (await ui.findAll({ type: 'Box' })) as PaneBox[]
  const of = (key: string) => { const b = boxes.find(x => x.key === key); return b ? asText(b as Node).split('\n') : [] }
  return { tabs: of('tabs'), body: of('body') }
}

// #2868 D1. Bugs it catches: a tab row with no Needs you or Landed tab; a row too wide for the pane that ran off its
// right edge or stacked the five tabs a line each, in place of the tab in use and one `+4 more`; a `+4 more` whose
// press did not show the four other tabs, each with its key, under it; and a tab picked from them that left them shown.
test('the five tabs share a line where they fit; narrower, the tab in use and +4 more, whose press shows the other four', async ($, on) => {
  await openActions($, on)
  const all = ' Board  1 [ Actions ] 2 [ On the belt · 1 ] 3 [ Needs you · 2 ] 4 [ Landed · 0 ] 5'
  const at = async (w: number) => {
    const ui = await mountPane($, { ...PANE, bodyColumns: w })
    const { tabs } = await tabsAndBody(ui)
    await ui.unmount()
    return tabs
  }
  expect(await at(cols(all)), `the tab row at ${cols(all)} columns, the width of the five`).toEqual([all])
  expect(await at(cols(all) - 1), `the tab row at ${cols(all) - 1} columns`).toEqual([' Board  1 [ +4 more ]'])
  const ui = await mountPane($)
  expect((await tabsAndBody(ui)).tabs, 'the tab row at 72 columns').toEqual([' Board  1 [ +4 more ]'])
  await ui.press({ key: 'tab-more' })
  expect((await tabsAndBody(ui)).tabs, 'the tab row at 72 columns after a press on +4 more')
    .toEqual([' Board  1 [ +4 more ]', '[ Actions ] 2', '[ On the belt · 1 ] 3', '[ Needs you · 2 ] 4', '[ Landed · 0 ] 5'])
  const keys = ((await ui.findAll({ type: 'Button' })) as Found[]).filter(b => b.key?.startsWith('tab-')).map(b => [b.key, b.props.hotkey ?? null])
  expect(keys, 'the tab Buttons and their keys under +4 more').toEqual([['tab-more', null], ['tab-actions', '2'], ['tab-belt', '3'], ['tab-needs', '4'], ['tab-landed', '5']])
  await ui.press({ key: 'tab-needs' })
  expect((await tabsAndBody(ui)).tabs, 'the tab row at 72 columns once Needs you is picked from them').toEqual([' Needs you · 2  4 [ +4 more ]'])
  await ui.press({ key: 'tab-more' })
  expect((await tabsAndBody(ui)).tabs.slice(1), 'the other four under +4 more on the Needs you tab')
    .toEqual(['[ Board ] 1', '[ Actions ] 2', '[ On the belt · 1 ] 3', '[ Landed · 0 ] 5'])
  await ui.press({ key: 'tab-more' })
  expect((await tabsAndBody(ui)).tabs, 'a second press on +4 more hides them').toEqual([' Needs you · 2  4 [ +4 more ]'])
  // At the 24-column dock the tab in use and `+4 more` (29 columns) take a line each; no tab line is wider than the pane.
  await ui.redraw({ ...PANE, bodyColumns: 24 })
  expect((await tabsAndBody(ui)).tabs, 'the tab row at 24 columns on the Needs you tab').toEqual([' Needs you · 2  4', '[ +4 more ]'])
  await ui.unmount()
})

// #2868 D2. Bugs it catches: a Needs you tab that drew other lines than the Board tab's NEEDS YOU (another form, or
// not the cards that need you), a Landed tab that kept the Board tab's five most recent cards of six, and one that
// gave no sign of the day's landed cards the snapshot leaves out (it keeps the most recent rows: 6 of 8 here).
test('the Needs you tab is the Board tab\'s NEEDS YOU lines; the Landed tab lists every landed card of the snapshot and counts the rest', async ($, on) => {
  const landed = Array.from({ length: 6 }, (_, i) => ({ ...LANDED, card: `c${i}-${3880 + i}`, issue: 3880 + i, time: ago(13 + i) }))
  world(on, 'main', answer(snapshot({ needsYou: { waiting: [WAITING], blocked: [BLOCKED] }, belt: [BELT], landed, landedCount: 8 })))
  await start($, 'main')
  await units($)
  const ui = await mountPane($)
  const board = (await tabsAndBody(ui)).body
  const from = board.findIndex(l => l.startsWith('NEEDS YOU'))
  const needsYou = board.slice(from, board.indexOf(' ', from))
  expect([from > 0, needsYou.some(l => l.includes('#3861')), needsYou.some(l => l.includes('#3850'))], `the Board tab's NEEDS YOU: ${JSON.stringify(needsYou)}`).toEqual([true, true, true])
  expect(board.filter(l => /#38(8\d)/.test(l)).length, 'the landed cards on the Board tab (its five most recent)').toBe(5)
  await clickTab(ui, 'needs')
  // Each card of the tab is drawn a column narrower, a blank line before it (its age pads less): the same words. The
  // waiting card (#3861, a visible change whose snapshot kept no pictures) has the alts of its two pictures under it.
  const squeeze = (ls: string[]) => ls.filter(l => l.trim()).map(l => l.replace(/ {2,}/g, ' ').trimEnd())
  const lined = squeeze(needsYou), yes = lined.findIndex(l => l.includes('#3861'))
  expect(squeeze((await tabsAndBody(ui)).body), 'the Needs you tab\'s body').toEqual([...lined.slice(0, yes + 1), 'Before: none taken After: the card\'s change', ...lined.slice(yes + 1)])
  await clickTab(ui, 'landed')
  const tab = (await tabsAndBody(ui)).body
  expect([tab[0]?.startsWith('LANDED TODAY · 8'), [3880, 3881, 3882, 3883, 3884, 3885].filter(n => !tab.some(l => l.includes(`#${n}`))), tab.at(-1)],
    `the Landed tab's body: ${JSON.stringify(tab)}`).toEqual([true, [], '  +2 more'])
  await ui.unmount()
})

// The base64 of a PNG of a size: its signature, its IHDR chunk, which gives the size (units-actions.tsx pngOf), and
// IEND, each chunk with its CRC, as Claude Code checks an Image's png.
const pngB64 = (width: number, height: number) => {
  const be = (n: number) => String.fromCharCode(n >>> 24, (n >>> 16) & 255, (n >>> 8) & 255, n & 255)
  const crc = (s: string) => {
    let c = 0xffffffff
    for (const ch of s) { c ^= ch.charCodeAt(0); for (let k = 0; k < 8; k++) c = c & 1 ? (c >>> 1) ^ 0xedb88320 : c >>> 1 }
    return (c ^ 0xffffffff) >>> 0
  }
  const chunk = (type: string, data: string) => `${be(data.length)}${type}${data}${be(crc(type + data))}`
  return btoa(`\x89PNG\r\n\x1a\n${chunk('IHDR', `${be(width)}${be(height)}\x08\x06\x00\x00\x00`)}${chunk('IEND', '')}`)
}
// Two cards waiting for a yes to a visible change, with the Before and After screenshots the snapshot names (yesshots:
// a shots record kept for the card's patch as it is now, with its base commit), kept under KEPT; the second card's Before
// is 5000 px wide. A PNG name is its content's hash, so each card's file names differ.
const KEPT = '/r/state/kept'
const BASE = `4958fb6${'0'.repeat(33)}`
const seen = (card: string, issue: number, before: string, after: string) => ({ ...WAITING, card, issue, patch: 'p1',
  shots: { patch: 'p1', baseCommit: BASE, shots: [{ file: after, caption: 'queue.png', beforeFile: before }] } })
const shotName = (c: string) => `${c.repeat(40)}.png`
const SHOT_FILES = { [`${KEPT}/${shotName('a')}`]: pngB64(640, 400), [`${KEPT}/${shotName('b')}`]: pngB64(800, 500),
  [`${KEPT}/${shotName('c')}`]: pngB64(5000, 300), [`${KEPT}/${shotName('d')}`]: pngB64(640, 400) }
// An element a mount's findAll finds, with its tag and children.
type Shown = Found & { type: string; props: Record<string, any>; children: unknown[] }
// The fetch's file mode with label shot prints where the picture is: KEPT here. (argv: bash, the fetch, file, the repo,
// the card, the label, the file.)
const keptShots = (w: World) => {
  const base = w.run
  w.run = (argv, cwd) => argv[2] !== 'file' ? base(argv, cwd)
    : (w.runs.push({ argv: [...argv], cwd }), { value: { exitCode: 0, stdout: `${KEPT}/${argv[6]}\n`, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } })
}
const shotRuns = (w: World) => w.runs.filter(r => r.argv[2] === 'file').map(r => r.argv.slice(4).join(' ')).sort()
// Each element of a type under n, at any depth, in the order drawn (a child carries its key in props.key).
const within = (n: Shown, type: string): Shown[] => ((n.children ?? []) as Shown[])
  .flatMap(c => c && typeof c === 'object' ? [...(c.type === type ? [c] : []), ...within(c, type)] : [])

// #2868 D2 (the Needs you tab's cards and pictures). Bugs it catches: NEEDS YOU drawn as lines of text, not one Button
// a card holding a Box (key need:<card>); a card's actions drawn inside it, or not opened by a press, or sent at a first
// press (no two-press confirm), or not sent at the second; pictures not read from yesshots through the fetch's file mode
// (label shot), drawn outside the card Button, not given as png bytes, a picture over 4096 px a side given to an Image in
// place of its alt, or the wrong alt.
test('the Needs you tab: each card one Button holding a Box, its actions after it on a press, and its Before and After Images', async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [seen('c1-3861', 3861, shotName('a'), shotName('b')), seen('c2-3862', 3862, shotName('c'), shotName('d'))],
    blocked: [BLOCKED] }, belt: [BELT] })), SHOT_FILES)
  keptShots(w)
  await start($, 'main')
  await units($)
  const ui = await mountPane($)
  await clickTab(ui, 'needs')
  await w.clock.settle()
  await ui.redraw(PANE)
  expect(shotRuns(w), 'the fetch runs for the pictures').toEqual(
    [['c1-3861', 'a'], ['c1-3861', 'b'], ['c2-3862', 'c'], ['c2-3862', 'd']].map(([c, x]) => `${c} shot ${shotName(x ?? '')}`))
  const cards = ((await ui.findAll({ type: 'Button' })) as Shown[]).filter(b => b.key?.startsWith('need:'))
  expect(cards.map(b => [b.key, (b.children as Shown[]).map(c => c.type)]), 'the card Buttons and what each holds').toEqual([
    ['need:c1-3861', ['Box']], ['need:c2-3862', ['Box']], ['need:c4-3850', ['Box']]])
  // The Images are read from inside each card Button, card by card: an Image drawn beside the card, or in another
  // card's Box, is not found under its own card's key.
  expect(cards.map(b => [b.key, within(b, 'Image').map(i => [i.props.key, i.props.source, i.props.alt])]),
    'the Images in each card Button: both of the first card, the After of the second, none of the blocked card').toEqual([
    ['need:c1-3861', [['pic:c1-3861:Before', { png: pngB64(640, 400) }, 'Before: 4958fb6'], ['pic:c1-3861:After', { png: pngB64(800, 500) }, 'After: the card\'s change']]],
    ['need:c2-3862', [['pic:c2-3862:After', { png: pngB64(640, 400) }, 'After: the card\'s change']]],
    ['need:c4-3850', []]])
  expect(cards[1]?.text.includes('Before: 4958fb6'), `the second card draws the alt of its Before, 5000 px wide: ${cards[1]?.text}`).toBe(true)
  const keys = async () => ((await ui.findAll({ type: 'Button' })) as Shown[]).filter(b => !b.key?.startsWith('tab-')).map(b => b.key)
  expect(await keys(), 'no action Button before a press').toEqual(['need:c1-3861', 'need:c2-3862', 'need:c4-3850'])
  await ui.press({ key: 'need:c1-3861' })
  const open = await keys()
  expect([open[0], /^approve:.*\/c1-3861$/.test(open[1] ?? ''), /^decline:.*\/c1-3861$/.test(open[2] ?? ''), open[3]], `the first card's actions after it once pressed: ${open}`)
    .toEqual(['need:c1-3861', true, true, 'need:c2-3862'])
  // The actions are outside the card: its Button holds no Button, and they are children of the card's Box, after it.
  const opened = ((await ui.findAll({ type: 'Box' })) as Shown[]).find(b => b.key === 'card:c1-3861')
  const card = ((await ui.findAll({ type: 'Button' })) as Shown[]).find(b => b.key === 'need:c1-3861')
  expect([within(card as Shown, 'Button').length, within(opened as Shown, 'Button').map(b => b.props.key).slice(0, 3).map(k => String(k).replace(/:.*\//, ':'))],
    'the Buttons in the pressed card Button, and in its Box: the card, then its actions').toEqual([0, ['need:c1-3861', 'approve:c1-3861', 'decline:c1-3861']])
  await ui.press({ key: open[1] as string })
  const approve = ((await ui.findAll({ type: 'Button' })) as Shown[]).find(b => b.key === open[1])
  expect([approve?.props.label, w.runs.filter(r => r.argv[2] === 'act').length], 'Approve after one press: armed, nothing sent').toEqual(['Click again: approve #3861', 0])
  await ui.press({ key: open[1] as string })
  await w.clock.settle()
  expect(acts(w), 'commands after a second press of Approve').toEqual([['bookstore', 'approve', '3861']])
  await ui.unmount()
})

// Bugs it catches: a card's letter that acted with no card in focus, on another card than the one in focus, or on
// another tab; one taken with Ctrl; a letter of an action the card does not have taken; and a letter that pressed with
// no two-press confirm, or whose second press sent nothing. The keys go to the reloaded load's ui.key hooks, as for the tab keys above.
test('a card\'s letters press its actions on the Needs you card in focus only: the first press arms and opens it', async ($, on) => {
  // The reloaded load reads the fetch from the world's files: this one has the act mode, as the kit's own load's does.
  const w = world(on, 'main', answer(ACTING), { '/r/plugin/.claude/dashboard/actions.json': ACTIONS, '/r/plugin/.claude/dashboard/panels/needs.js': NEEDS_FIXES,
    '/r/plugin/hooks/units-fetch.sh': KNOWS_ACT })
  const again = reloaded(w)
  const f = parseFetch(answer(ACTING))
  again.publish({ now: NOW, ...boardOf(f), pluginBugs: f?.pluginBugs ?? null, limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
  await again.drawPane()
  expect(await again.key('4'), 'key 4: the Needs you tab').toEqual({})
  await w.clock.settle()
  await again.drawPane()
  expect(await again.key('a'), 'a with no card in focus').toBe('passed on')
  await again.focus('need:c1-3861')
  await again.drawPane()
  expect([await again.key('a', { ctrl: true }), await again.key('r')], 'Ctrl+a, and r on a card with no Retry').toEqual(['passed on', 'passed on'])
  expect(await again.key('a'), 'a with the waiting card in focus').toEqual({})
  await w.clock.settle()
  const armed = String((again.atom('presses') as any)?.armed?.addr)
  expect([/^approve:.*\/c1-3861$/.test(armed), again.atom('needOpen'), w.runs.filter(r => r.argv[2] === 'act').length],
    `Approve of that card armed (${armed}), the card open, nothing sent`).toEqual([true, 'c1-3861', 0])
  await again.drawPane()
  expect(await again.key('a'), 'a again on the card in focus').toEqual({})
  await w.clock.settle()
  expect(acts(w), `commands after a second a: ${JSON.stringify(again.atom('presses'))}`).toEqual([['bookstore', 'approve', '3861']])
  await again.focus('tab-board')
  await again.drawPane()
  expect(await again.key('c'), 'c once the focus left the cards').toBe('passed on')
  expect(await again.key('1'), 'key 1: the Board tab').toEqual({})
  await w.clock.settle()
  await again.focus('need:c4-3850')
  await again.drawPane()
  expect(await again.key('c'), 'c on the Board tab').toBe('passed on')
})

// #2868 F2. The live feed is owner@oven's, while the host file reads bookstore at owner@buildbox (ownat); #3861 waits
// for a yes on both. Bug it catches: two presses of `a` on the oven card sent `act bookstore approve 3861`, with no word
// of where the card was read, and the fetch ran it on buildbox. The press now names the card's machine and main
// (--from), which the fetch's act checks against the host file (units-fetch-act.test.sh); a fetch too old to take
// --from is sent nothing, as it would approve on buildbox.
test('a letter on a live feed card of another machine sends the card\'s machine and main, and through an older fetch nothing', async ($, on) => {
  const fetchSh = '/r/plugin/hooks/units-fetch.sh'
  const w = world(on, 'main', answer(ACTING), { '/r/plugin/.claude/dashboard/actions.json': ACTIONS, '/r/plugin/.claude/dashboard/panels/needs.js': NEEDS_FIXES,
    [fetchSh]: `${KNOWS_ACT}\n${KNOWS_FROM}` })
  const again = reloaded(w)
  const f = parseFetch(answer(ACTING))
  const oven: Feed = { host: 'buildbox', local: false, ssh: 'owner@oven', records: [{ repo: 'bookstore', main: MAIN, json: JSON.parse(ACTING) }], live: true, heardAt: NOW, error: '' }
  again.publish({ now: NOW, ...boardOfFeed(oven, f?.own ?? '', '', null, f?.ownAt ?? null), pluginBugs: null, limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
  await again.drawPane()
  expect(await again.key('4'), 'key 4: the Needs you tab').toEqual({})
  await w.clock.settle()
  await again.focus('need:c1-3861')
  for (const k of ['a', 'a']) {
    await again.drawPane()
    expect(await again.key(k), `${k} on the oven card in focus`).toEqual({})
    await w.clock.settle()
  }
  expect(acts(w), 'commands after a, a on the oven card').toEqual([['--from', 'owner@oven', MAIN, 'bookstore', 'approve', '3861']])
  w.files.set(fetchSh, { text: KNOWS_ACT, at: 0 })
  for (const k of ['d', 'd']) {
    await again.drawPane()
    expect(await again.key(k), `${k} on the oven card, through a fetch with no --from`).toEqual({})
    await w.clock.settle()
  }
  const said = Object.values((again.atom('presses') as any)?.said ?? {}).map((x: any) => x.text)
  expect([acts(w).length, said.some(t => /^Not done: .* cannot check where this card was read/.test(t))], `commands and lines after d, d: ${said}`).toEqual([1, true])
})

// #2868 D2, D3. Bugs it catches: a card whose Before capture failed (the snapshot keeps its After screenshot with no
// baseCommit: beforeshots()), or that names a base commit but no beforeFile, was dropped whole: its card drew no After
// Image and no Before alt; and a card whose snapshot kept no pictures at all (shots: null, a pack with no
// review.screenshots) drew neither alt.
test('a visible-change card with no Before picture still holds its After Image, and draws the Before alt in its place', async ($, on) => {
  const one = (card: string, issue: number, shots: Record<string, unknown>) => ({ ...WAITING, card, issue, patch: 'p1', shots: { patch: 'p1', ...shots } })
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [
    one('c1-3861', 3861, { beforeError: 'the base commit did not build', shots: [{ file: shotName('b'), caption: 'queue.png' }] }),
    one('c2-3862', 3862, { baseCommit: BASE, shots: [{ file: shotName('d'), caption: 'queue.png' }] }),
    { ...WAITING, card: 'c3-3863', issue: 3863, patch: null, shots: null },
  ], blocked: [] } })), SHOT_FILES)
  keptShots(w)
  await start($, 'main')
  await units($)
  const ui = await mountPane($)
  await clickTab(ui, 'needs')
  await w.clock.settle()
  await ui.redraw(PANE)
  expect(shotRuns(w), 'the fetch runs: the After pictures alone').toEqual([`c1-3861 shot ${shotName('b')}`, `c2-3862 shot ${shotName('d')}`])
  const cards = ((await ui.findAll({ type: 'Button' })) as Shown[]).filter(b => b.key?.startsWith('need:'))
  // An alt drawn as text is a Text of the card (an Image's alt is its prop, not a Text).
  const texts = (b: Shown) => within(b, 'Text').map(t => (t.children ?? []).filter(c => typeof c === 'string').join(''))
  expect(cards.map(b => [b.key, within(b, 'Image').map(i => [i.props.key, i.props.alt]), ['Before: none taken', 'Before: 4958fb6', 'After: the card\'s change'].filter(t => texts(b).includes(t))]),
    'each card: its Images, and the alts it draws as text').toEqual([
    ['need:c1-3861', [['pic:c1-3861:After', 'After: the card\'s change']], ['Before: none taken']],
    ['need:c2-3862', [['pic:c2-3862:After', 'After: the card\'s change']], ['Before: 4958fb6']],
    ['need:c3-3863', [], ['Before: none taken', 'After: the card\'s change']]])
  await ui.unmount()
})

// #2868 F1. The snapshot names a Before file that the fetch's file mode does not find at first (exit 3, as a build
// machine that has not copied it yet), then finds. Bugs it catches: a failed fetch that left the picture `reading`
// forever, or never asked again, so the Before stayed its alt until the pane reloaded; and one asked again on each
// draw before PIC_RETRY_MS (a minute), a fetch over ssh a second.
test('a Before picture the fetch does not find is drawn as its alt, asked again a minute later, and then drawn', async ($, on) => {
  const [before, after] = [shotName('e'), shotName('f')]
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [seen('c5-3865', 3865, before, after)], blocked: [] } })),
    { [`${KEPT}/${before}`]: pngB64(640, 400), [`${KEPT}/${after}`]: pngB64(800, 500) })
  keptShots(w)
  const found = w.run
  let misses = 1
  w.run = (argv, cwd) => argv[2] === 'file' && argv[6] === before && misses-- > 0
    ? (w.runs.push({ argv: [...argv], cwd }), { value: { exitCode: 3, stdout: '', stderr: 'no such file there\n', isStdoutTruncated: false, isStderrTruncated: false } })
    : found(argv, cwd)
  await start($, 'main')
  await units($)
  const ui = await mountPane($)
  await clickTab(ui, 'needs')
  const seenNow = async () => {
    await w.clock.settle()
    await ui.redraw(PANE)
    const card = ((await ui.findAll({ type: 'Button' })) as Shown[]).find(b => b.key === 'need:c5-3865') as Shown
    // The alt drawn as text is a Text of the card (an Image's alt is its prop, not a Text).
    const alt = within(card, 'Text').some(t => (t.children ?? []).filter(c => typeof c === 'string').join('') === 'Before: 4958fb6')
    return [shotRuns(w).filter(r => r.endsWith(before)).length, within(card, 'Image').map(i => i.props.key), alt]
  }
  expect(await seenNow(), 'first draw: one fetch of the Before, it failed: its alt, the After Image').toEqual([1, ['pic:c5-3865:After'], true])
  await w.clock.advance(30_000)
  expect(await seenNow(), '30 s later: not asked again yet').toEqual([1, ['pic:c5-3865:After'], true])
  await w.clock.advance(31_000)
  await seenNow()
  expect(await seenNow(), 'a minute after the miss: asked again, found, drawn').toEqual([2, ['pic:c5-3865:Before', 'pic:c5-3865:After'], false])
  await ui.unmount()
})

// Bug it catches: Hold pressed on the Needs you tab kept its answer under a section of its own with no lead, so once
// the next snapshot dropped the card (unblock takes it off Needs you), neither tab drew the done line and its Undo.
test('Hold on a Needs you card: its done line and Undo stay on both tabs after the next snapshot drops the card', async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [], blocked: [BLOCKED] }, control: { mode: 'run' } })))
  await start($, 'main')
  await w.clock.settle()
  let ui = await mountPane($)
  await clickTab(ui, 'needs')
  await ui.press({ key: 'need:c4-3850' })
  const hold = ((await ui.findAll({ type: 'Button' })) as Shown[]).find(b => /^hold:.*\/c4-3850$/.test(b.key ?? ''))
  await ui.press({ key: String(hold?.key) })
  await ui.unmount()
  await w.clock.settle()
  expect(acts(w).map(a => a[1]), 'the command of Hold').toEqual(['unblock'])
  w.fetch = answer(snapshot({ control: { mode: 'run' } }))
  await w.clock.advance(60_000)
  await w.clock.settle()
  const undo = async () => ((await ui.findAll({ type: 'Button' })) as Shown[]).filter(b => b.key?.startsWith('undo:')).map(b => b.key)
  ui = await mountPane($)
  const needsTab = { body: (await tabsAndBody(ui)).body.join('\n'), undo: await undo() }
  await clickTab(ui, 'actions')
  const actionsTab = { body: (await tabsAndBody(ui)).body.join('\n'), undo: await undo() }
  await ui.unmount()
  for (const [name, t] of Object.entries({ needsTab, actionsTab })) {
    expect([t.body.includes('#3850'), t.undo.length === 1 && /^undo:need:.*\/c4-3850$/.test(String(t.undo[0]))],`${name} after the snapshot without #3850: ${t.body} ${t.undo}`).toEqual([true, true])
  }
})

// Bug it catches: the Needs you tab drew no rows the pane could count, so a scroll down in it, a switch to Actions and
// back opened it at its top, though the pane's foot says each tab keeps its place. The pane asks for the Box of the card
// that was at the window's top; the test reads the request from the pane's log of the refused move, as the Board test.
test('on the terminal Needs you goes back to the card at the window\'s top after a switch to Actions and back', async ($, on) => {
  const log = logLines(on)
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [WAITING, { ...WAITING, card: 'c7-3863', issue: 3863 }], blocked: [BLOCKED] }, control: { mode: 'run' } })))
  await start($, 'main')
  await w.clock.settle()
  const ui = await mountPane($)
  let line = log.logged()
  await clickTab(ui, 'needs')
  await line
  const body = (await tabsAndBody(ui)).body
  const top = body.findIndex(l => l.includes('#3850'))
  await ui.redraw({ ...PANE, scroll: { offset: top, bodyRows: 5 } })
  line = log.logged()
  await clickTab(ui, 'actions')
  await line
  await ui.redraw({ ...PANE, scroll: { offset: 0, bodyRows: 5 } })
  line = log.logged()
  await clickTab(ui, 'needs')
  await line
  const back = ((await ui.findAll({ type: 'Box' })) as PaneBox[]).map(b => b.key)
  await ui.unmount()
  expect(top > 4, `the row of the third card in the tab: ${JSON.stringify(body)}`).toBe(true)
  expect(log.logs.at(-1)?.replace(/\): .*/, ')'), 'the move asked for on the switch back').toBe('units: the needs tab did not move to its place ({"to":{"key":"card:c4-3850"},"block":"start"})')
  expect(back, 'the Box of that card in the tab drawn after the switch back').toContain('card:c4-3850')
})

// Bug it catches: the tab's map of rows to cards counted an open card's actions as one row, but below 30 columns
// each button has a row of its own (rowLines), so with the last of them at the window's top the switch back went to
// the next card. The request is read from the pane's log of the refused move, as in the case above.
test('on a narrow terminal Needs you goes back to the open card whose actions were at the window\'s top', async ($, on) => {
  const log = logLines(on)
  world(on, 'main', answer(snapshot({ needsYou: { waiting: [], blocked: [BLOCKED, { ...BLOCKED, card: 'c5-3851', issue: 3851 }] }, control: { mode: 'run' } })))
  await start($, 'main')
  const narrow = { ...PANE, bodyColumns: 24 }
  const ui = await mountPane($, narrow)
  let line = log.logged()
  await clickTab(ui, 'needs')
  await line
  await ui.press({ key: 'need:c4-3850' })
  const body = (await tabsAndBody(ui)).body
  const top = body.findIndex(l => l.includes('[ Close ]'))
  await ui.redraw({ ...narrow, scroll: { offset: top, bodyRows: 5 } })
  line = log.logged()
  await clickTab(ui, 'actions')
  await line
  await ui.redraw({ ...narrow, scroll: { offset: 0, bodyRows: 5 } })
  line = log.logged()
  await clickTab(ui, 'needs')
  await line
  await ui.unmount()
  expect([top > 0, body.slice(0, top).some(l => l.includes('[ Hold ]')), body.slice(top + 1).some(l => l.includes('#3851'))],
    `Close on a row under Hold, and the next card after it: ${JSON.stringify(body)}`).toEqual([true, true, true])
  expect(log.logs.at(-1)?.replace(/\): .*/, ')'), 'the move asked for on the switch back').toBe('units: the needs tab did not move to its place ({"to":{"key":"card:c4-3850"},"block":"start"})')
})

// Bugs it catches: a pane whose register hooked no key 1 to 5; keys that worked only on a tab Button drawn, so in a
// pane too narrow for the five tabs (the usual dock) 2 no longer opened Actions; a key that left the tabs under
// `+4 more` shown; a key taken with Ctrl, or before any tab row is drawn; and a key that still picked a tab once the
// pane lost its snapshot and drew no tab row. The mount kit hands keys only to a Client, so the pane is the reloaded
// load's (this file's register), drawn at 72 columns, and each key goes to the ui.key hook that register made.
test('keys 1 to 5 in the pane pick each tab, those folded under +4 more too, and hide them; Ctrl+2 and a key with no tab row go on', async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  const again = reloaded(w)
  expect(await again.key('2'), 'key 2 before any tab row is drawn').toBe('passed on')
  // This file's instance began in the reload test above, and an instance begins once, so it polls no more here: its
  // state is set, the board of ACTING.
  const f = parseFetch(answer(ACTING))
  const s: State = { now: NOW, ...boardOf(f), pluginBugs: f?.pluginBugs ?? null, limit: null, fast: { state: 'unread' }, research: { state: 'none' } }
  again.publish(s)
  // Each key with the other tabs hidden under `+4 more` (a key that picked only a tab Button drawn picks no tab), then
  // with them shown (a key that left them open keeps tabsMore true).
  for (const open of [false, true]) {
    for (const k of ['2', '3', '4', '5', '1']) {
      again.setMore(open)
      await again.drawPane()
      expect(await again.key(k), `key ${k} on a 72-column tab row, other tabs shown: ${open}`).toEqual({})
      await w.clock.settle()
      expect(again.tab(), `the tab after key ${k}, other tabs shown before it: ${open}`).toEqual([['actions', 'belt', 'needs', 'landed', 'board'][Number(k) - 2] ?? 'board', false])
    }
  }
  expect(await again.key('2', { ctrl: true }), 'Ctrl+2').toBe('passed on')
  // A poll whose host does not answer publishes no snapshot: the pane draws no tab row, and 5 is not taken.
  again.publish({ ...s, ...boardOf(parseFetch(answer(null, 'host\tbuildbox\tssh\t255'))) })
  expect(again.board(), 'the board once the host does not answer').toBeFalsy()
  await again.drawPane()
  expect(await again.key('5'), 'key 5 with no tab row drawn').toBe('passed on')
  expect(again.tab()[0], 'the tab after key 5 with no tab row drawn').toBe('board')
})

// Each Button in a tree the reloaded load's render hook drew: its label and its press (the element's onPress).
const buttonsIn = (n: any): { label: string; onPress: () => void }[] => !n || typeof n !== 'object' ? []
  : Array.isArray(n) ? n.flatMap(buttonsIn)
  : [...(n.type === 'Button' && typeof n.onPress === 'function' ? [{ label: String(n.props?.label), onPress: n.onPress }] : []), ...buttonsIn(n.children)]

// The named actions' chords, as the user sets them in /config: unbound chords, which Claude Code 2.1.337 raises in
// ui.key as one key (a chord bound in keybindings.json, `command:` too, raises none).
const CHORDS = { unitsOpen: 'ctrl+x u', unitsPushNow: 'ctrl+x n', unitsPauseAfterCurrent: 'ctrl+x p' }

// The named actions (#2868, slice 3): the chord of each, set in /config and bound to nothing, pressed at the prompt
// with no pane in focus. The mount kit raises no ui.key, so each chord goes to the ui.key hook of the reloaded load
// (this file's register), as in the keys 1 to 5 case. Bugs it catches: a hook that waits for a bound action, which
// 2.1.337 never raises (review F1 of #2868: the chord did nothing); a named action that sends on its first chord (no
// confirm); one that arms a confirm of its own, so a chord and then the pane's button do not send; one that sends
// another act than the pane's button; a chord with no button to press that sends anything; and an open that does not
// open the pane.
test('named actions run the pane button\'s act with its confirm from the prompt, and open opens the pane', async ($, on) => {
  const w = await openActions($, on)
  // The pane's own buttons, n twice and p: the acts each chord must send.
  await key($, '2')
  for (const k of ['n', 'n', 'p']) await key($, k)
  await w.clock.settle()
  const [push, pause] = acts(w)
  expect([push, pause], 'the acts of the pane\'s buttons n, n and p').toEqual([['bookstore', 'push-now'], ['bookstore', 'pause']])
  w.runs.length = 0
  w.files.set('/r/plugin/.claude/dashboard/actions.json', { text: ACTIONS, at: 0 })
  w.files.set('/r/plugin/hooks/units-fetch.sh', { text: `${KNOWS_STAMP}\n${KNOWS_ACT}\n${KNOWS_FILE}`, at: 0 })
  const again = reloaded(w, CHORDS)
  // This file's instance began in the reload test above, and an instance begins once: its board is set, as there.
  const board = (snap: string): State => {
    const f = parseFetch(answer(snap))
    return { now: NOW, ...boardOf(f), pluginBugs: f?.pluginBugs ?? null, limit: null, fast: { state: 'unread' }, research: { state: 'none' } }
  }
  again.publish(board(ACTING))
  // Push now: the first chord only arms the pane's own Push now button, and says so; that button's press then sends.
  expect(await again.chord('ctrl+x n'), 'the Push now chord').toEqual({})
  await w.clock.settle()
  expect(acts(w), 'acts after one Push now chord').toEqual([])
  expect(w.toasts.at(-1)).toBe('Push now: press the same keys again within 5 s to push now, with no full suite run')
  await again.drawPane()
  await again.key('2')
  await w.clock.settle()
  const armed = buttonsIn(await again.drawPane()).find(b => b.label.startsWith('Press n again'))
  expect(armed?.label, 'the pane\'s Push now button after one chord').toBe('Press n again: push now, with no full suite run')
  armed?.onPress()
  await w.clock.settle()
  expect(acts(w), 'acts after a Push now chord, then the pane\'s button').toEqual([push])
  // Two chords send it as well, and the toast is the button's done line.
  w.runs.length = 0
  for (let i = 0; i < 2; i++) {
    await again.chord('ctrl+x n')
    await w.clock.settle()
  }
  expect(acts(w), 'acts after two Push now chords').toEqual([push])
  expect(w.toasts.at(-1)).toBe('Push now started.')
  // Pause after current takes one press, as its button does.
  w.runs.length = 0
  expect(await again.chord('ctrl+x p'), 'the Pause after current chord').toEqual({})
  await w.clock.settle()
  expect(acts(w), 'acts after one Pause after current chord').toEqual([pause])
  expect(w.toasts.at(-1)).toBe('Paused bookstore after current: the cards in progress finish.')
  // Nothing landed and not pushed: the pane has no Push now button, and two chords send nothing and say why.
  w.runs.length = 0
  again.publish(board(snapshot({ health: { state: 'running', loop: true, machine: null, unpushed: [] }, control: { mode: 'run' } })))
  for (let i = 0; i < 2; i++) await again.chord('ctrl+x n')
  await w.clock.settle()
  expect(acts(w), 'acts after two Push now chords with nothing to push').toEqual([])
  expect(w.toasts.at(-1)).toBe('units: Push now is not on the Actions tab for bookstore now; nothing was sent')
  // Open: the pane opens, as /units pane on opens it.
  const opened = w.opened.length
  expect(await again.chord('ctrl+x u'), 'the open chord').toEqual({})
  await w.clock.settle()
  expect(w.opened.slice(opened), 'panes opened by the open chord').toEqual(['units'])
})

// Bug it catches: a session that starts with the pane off (/config pane off, /units never typed) polls nothing, so its
// board is empty; a named Push now or Pause after current that read only that empty board sent nothing, ever. The
// reload with pane off holds no board: the chords must fetch one and then press as the pane's buttons do.
test('with the pane off and no board read, named Push now and Pause after current fetch the board and press', async ($, on) => {
  const w = await openActions($, on)
  w.runs.length = 0
  w.files.set('/r/plugin/.claude/dashboard/actions.json', { text: ACTIONS, at: 0 })
  w.files.set('/r/plugin/hooks/units-fetch.sh', { text: `${KNOWS_STAMP}\n${KNOWS_ACT}\n${KNOWS_FILE}`, at: 0 })
  const again = reloaded(w, { pane: 'off', ...CHORDS })
  expect(again.board(), 'the board before any chord').toBeUndefined()
  for (let i = 0; i < 2; i++) {
    await again.chord('ctrl+x n')
    await w.clock.settle()
  }
  expect(fetches(w).length, 'fetches the two Push now chords ran').toBeGreaterThan(0)
  expect(acts(w), 'acts after two Push now chords with the pane off').toEqual([['bookstore', 'push-now']])
  w.runs.length = 0
  await again.chord('ctrl+x p')
  await w.clock.settle()
  expect(acts(w), 'acts after one Pause after current chord with the pane off').toEqual([['bookstore', 'pause']])
})

// Review F2 of #2868. Bug it catches: with the pane off each named press fetches the board first, and Push now's second
// press measured its 5 s at the end of that fetch (and the first press was forgotten while it ran), so a second chord
// 1 s after the toast whose fetch took 6 s armed Push now again and sent nothing. The second fetch is held 6 s here.
test('with the pane off, a second Push now chord 1 s after the toast sends though its fetch takes 6 s', async ($, on) => {
  const w = await openActions($, on)
  w.runs.length = 0
  w.files.set('/r/plugin/.claude/dashboard/actions.json', { text: ACTIONS, at: 0 })
  w.files.set('/r/plugin/hooks/units-fetch.sh', { text: `${KNOWS_STAMP}\n${KNOWS_ACT}\n${KNOWS_FILE}`, at: 0 })
  const again = reloaded(w, { pane: 'off', ...CHORDS })
  // This file's instance began once, and the open chord of the case above turned the pane on for its session: off
  // again, as with the pane off no poll keeps the board fresh and each chord fetches it.
  await again.units('pane off')
  await w.clock.settle()
  await again.chord('ctrl+x n')
  await w.clock.settle()
  expect(w.toasts.at(-1), 'the toast of the first chord').toBe('Push now: press the same keys again within 5 s to push now, with no full suite run')
  await w.clock.advance(1000)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  const fetched = fetches(w).length
  await again.chord('ctrl+x n')
  await w.clock.advance(6000)
  expect(fetches(w).length, 'fetches the second chord started (its act not yet)').toBe(fetched + 1)
  expect(acts(w), 'acts while the second chord\'s fetch is out').toEqual([])
  w.hold = undefined
  release()
  await w.clock.settle()
  expect(acts(w), 'acts after a second chord 1 s after the toast, its fetch 6 s').toEqual([['bookstore', 'push-now']])
})

// Review E1 of #2868's follow-up. Bug it catches: with the pane off, two more Push now chords 1 s and 2 s after the toast
// both read the same arm before their fetches; the second chord's fetch ends first and sends, and the third chord's
// queued fetch ends after that send is done, while the board still offers Push now. The third chord sent a second
// request on the arm the second one used. Each fetch is held on its own gate; the act is not held.
test('with the pane off, a third Push now chord whose fetch ends after the second chord sent sends nothing more', async ($, on) => {
  const w = await openActions($, on)
  w.runs.length = 0
  w.files.set('/r/plugin/.claude/dashboard/actions.json', { text: ACTIONS, at: 0 })
  w.files.set('/r/plugin/hooks/units-fetch.sh', { text: `${KNOWS_STAMP}\n${KNOWS_ACT}\n${KNOWS_FILE}`, at: 0 })
  const again = reloaded(w, { pane: 'off', ...CHORDS })
  await again.units('pane off')
  await w.clock.settle()
  await again.chord('ctrl+x n')
  await w.clock.settle()
  expect(acts(w), 'acts after the first chord').toEqual([])
  const base = w.run
  let gate: Promise<void> | undefined
  w.run = (argv, cwd) => (argv[0] === 'bash' && argv[2] !== 'act' && gate ? gate.then(() => base(argv, cwd)) : base(argv, cwd))
  let openA = () => {}, openB = () => {}
  gate = new Promise<void>(r => { openA = r })
  await w.clock.advance(1000)
  await again.chord('ctrl+x n')
  await w.clock.advance(1000)
  await again.chord('ctrl+x n')
  // The third chord's fetch is queued behind the second's: it starts once that ends, and waits on gate B.
  gate = new Promise<void>(r => { openB = r })
  openA()
  await w.clock.settle()
  expect(acts(w), 'acts once the second chord\'s fetch ended').toEqual([['bookstore', 'push-now']])
  openB()
  await w.clock.settle()
  w.run = base
  expect(acts(w), 'acts once the third chord\'s fetch ended too').toEqual([['bookstore', 'push-now']])
  expect(w.toasts.at(-1), 'the third chord\'s toast').toBe('Push now: press the same keys again within 5 s to push now, with no full suite run')
})

// Review F1 of #2868. Bugs it catches: a named action with a chord the user did not set (it has none by default); a
// setting Claude Code never raises as one key (no modifier, a last key that is no letter, three keys) taken as a
// chord, so its key did nothing and nothing said why; two settings with one chord; and a bad setting told at each redraw.
test('a named action has a chord only when its setting is two keys ending in a letter, and a bad setting is told once', async ($, on) => {
  expect(chordsOf({}), 'no setting').toEqual({ chords: [], errors: [] })
  expect(chordsOf({ unitsOpen: '', unitsPushNow: '  ' }), 'empty settings').toEqual({ chords: [], errors: [] })
  const got = chordsOf({ unitsOpen: ' Ctrl+X  U ', unitsPushNow: 'x n', unitsPauseAfterCurrent: 'ctrl+x 1' })
  expect(got.chords.map(([c, n]) => [c, n.name]), 'chords of one good and two bad settings').toEqual([['ctrl+x u', 'conveyor-belt:units.open']])
  expect(got.errors, 'errors of the two bad settings').toEqual([
    'units: the setting unitsPushNow is "x n", not two keys that end in a letter, such as ctrl+x n: conveyor-belt:units.pushNow has no key',
    'units: the setting unitsPauseAfterCurrent is "ctrl+x 1", not two keys that end in a letter, such as ctrl+x n: conveyor-belt:units.pauseAfterCurrent has no key',
  ])
  const same = chordsOf({ unitsOpen: 'ctrl+x n m', unitsPushNow: 'ctrl+x n', unitsPauseAfterCurrent: 'CTRL+X N' })
  expect(same.chords.map(([c, n]) => [c, n.name]), 'chords of three keys and of one chord twice').toEqual([['ctrl+x n', 'conveyor-belt:units.pushNow']])
  expect(same.errors.slice(1), 'the error of a chord set twice').toEqual([
    'units: the setting unitsPauseAfterCurrent is "CTRL+X N", the chord of unitsPushNow already: conveyor-belt:units.pauseAfterCurrent has no key',
  ])
  // The load: no hook for a bad setting's key, and its error a toast at the first redraw only.
  const w = world(on, 'main', answer(snapshot()))
  const again = reloaded(w, { unitsPushNow: 'n' })
  expect(await again.chord('n'), 'the key of a bad setting').toBe('no hook')
  await again.drawAbove()
  await again.drawAbove()
  await w.clock.settle()
  expect(w.toasts.filter(t => t.includes('unitsPushNow')), 'toasts of the bad setting after two redraws').toEqual([
    'units: the setting unitsPushNow is "n", not two keys that end in a letter, such as ctrl+x n: conveyor-belt:units.pushNow has no key',
  ])
})

// Reviews E2 and E3 of #2868's follow-up. Bugs it catches: a chord whose first key starts no bound chord (ctrl+e with
// Claude Code's defaults), or a chord that keybindings.json names (command:, or null, which 2.1.337 resolves as unbound
// and keeps: E3), taken with no toast, though Claude Code raises no ui.key for any of them; and a chord a user binding
// makes good (its first key starts the user's chord) told as bad.
test('a chord setting that Claude Code never passes on, by its defaults or keybindings.json, is told at the first redraw', async ($, on) => {
  const user = { bindings: [
    { context: 'Chat', bindings: { 'ctrl+k ctrl+t': 'app:toggleTodos', 'ctrl+x p': 'command:conveyor-belt:units.pauseAfterCurrent', 'ctrl+x n': null } },
    { context: 'Global', bindings: { 'ctrl+x b': null } },
  ] }
  expect(chordBlocked('ctrl+x n', null), 'a free ctrl+x chord, no keybindings.json').toBe('')
  expect(chordBlocked('ctrl+x b', null), 'a default chord').toContain('a chord Claude Code binds')
  expect(chordBlocked('ctrl+x b', user), 'a default chord the user file sets to null').toContain('a chord Claude Code binds')
  expect(chordBlocked('ctrl+x p', user), 'a chord bound with command:').toContain('a chord Claude Code binds')
  expect(chordBlocked('ctrl+x b', { bindings: 'x' }), 'a default chord, a user file of another shape').toContain('a chord Claude Code binds')
  // Bug it catches (#2868's last review): a null-only continuation counted as a chord that starts ctrl+e, so no toast,
  // though Claude Code 2.1.337 starts no chord on ctrl+e then.
  const nullOnly = { bindings: [{ context: 'Chat', bindings: { 'ctrl+e p': null } }] }
  expect(chordBlocked('ctrl+e u', nullOnly), 'ctrl+e u, with only "ctrl+e p": null on ctrl+e').toContain('no bound chord starts with ctrl+e')
  expect(chordBlocked('ctrl+e u', { bindings: [{ context: 'Chat', bindings: { 'ctrl+e p': 'app:toggleTodos' } }] }), 'ctrl+e u, with ctrl+e p bound').toBe('')
  // Bug it catches (E1 of this card's review): an earlier ctrl+e p action, or a default one, still counted as starting
  // its first key after a later block sets that chord to null, so no toast.
  const nulledLater = { bindings: [{ context: 'Global', bindings: { 'ctrl+e p': 'app:toggleTodos' } }, { context: 'Chat', bindings: { 'ctrl+e p': null } }] }
  expect(chordBlocked('ctrl+e u', nulledLater), 'ctrl+e u, ctrl+e p bound in Global then null in Chat').toContain('no bound chord starts with ctrl+e')
  const allX = Object.fromEntries(DEFAULT_CHORDS.map(c => [c, null]))
  expect(chordBlocked('ctrl+x n', { bindings: [{ context: 'Global', bindings: allX }] }), 'ctrl+x n, every default ctrl+x chord set to null').toContain('no bound chord starts with ctrl+x')
  // Bug it catches: DEFAULT_CHORDS left out defaults of Claude Code 2.1.337 (ctrl+x = for chat:increaseEffort), so with
  // the others set to null the toast said no chord starts ctrl+x, though ctrl+x = still starts it at the prompt.
  const allButEffort = Object.fromEntries(DEFAULT_CHORDS.filter(c => c !== 'ctrl+x =').map(c => [c, null]))
  expect(chordBlocked('ctrl+x n', { bindings: [{ context: 'Global', bindings: allButEffort }] }), 'ctrl+x n, every default but ctrl+x = set to null').toBe('')
  // Bug it catches: a key spelled with an alias Claude Code 2.1.337 reads as the same key (control for ctrl, meta for
  // alt, modifiers in any order) counted as another chord: its null took away no action, and its binding bound nothing.
  const nulledAlias = { bindings: [{ context: 'Global', bindings: { 'ctrl+e p': 'app:toggleTodos' } }, { context: 'Chat', bindings: { 'control+e p': null } }] }
  expect(chordBlocked('ctrl+e u', nulledAlias), 'ctrl+e u, ctrl+e p bound in Global then "control+e p" null in Chat').toContain('no bound chord starts with ctrl+e')
  const boundAlias = { bindings: [{ context: 'Chat', bindings: { 'Shift+Control+E  P': 'app:toggleTodos' } }] }
  expect(chordBlocked('ctrl+shift+e p', boundAlias), 'ctrl+shift+e p, bound as "Shift+Control+E  P"').toContain('a chord Claude Code binds')
  expect(chordBlocked('meta+e p', { bindings: [{ context: 'Chat', bindings: { 'alt+e p': null } }] }), 'meta+e p, "alt+e p" set to null').toContain('a chord Claude Code binds')
  // Bug it catches (E2 of this card's review): a null in a context that is not active at the chat prompt took away the
  // Global action of ctrl+e p, so a false toast; and an action only there counted as starting ctrl+e, so no toast.
  const nulledElsewhere = { bindings: [{ context: 'Global', bindings: { 'ctrl+e p': 'app:toggleTodos' } }, { context: 'Settings', bindings: { 'ctrl+e p': null } }] }
  expect(chordBlocked('ctrl+e u', nulledElsewhere), 'ctrl+e u, ctrl+e p bound in Global then null in Settings').toBe('')
  const boundElsewhere = { bindings: [{ context: 'Settings', bindings: { 'ctrl+e p': 'app:toggleTodos' } }] }
  expect(chordBlocked('ctrl+e u', boundElsewhere), 'ctrl+e u, ctrl+e p bound only in Settings').toContain('no bound chord starts with ctrl+e')
  const w = world(on, 'main', answer(snapshot()), { [`${HOME}/.claude/keybindings.json`]: JSON.stringify(user) }, true, { HOME })
  const again = reloaded(w, { unitsOpen: 'ctrl+k u', unitsPushNow: 'ctrl+x n', unitsPauseAfterCurrent: 'ctrl+e p' })
  await again.drawAbove()
  await again.drawAbove()
  await w.clock.settle()
  expect(w.toasts.filter(t => t.startsWith('units: the setting')), 'toasts of the chord settings after two redraws').toEqual([
    'units: the setting unitsPushNow is "ctrl+x n", a chord Claude Code binds (by default or in keybindings.json), so Claude Code keeps it: conveyor-belt:units.pushNow has no key',
    'units: the setting unitsPauseAfterCurrent is "ctrl+e p", and no bound chord starts with ctrl+e, so Claude Code does not pass the chord on: conveyor-belt:units.pauseAfterCurrent has no key',
  ])
})

// The Desktop Code tab (#2868 slice 4). A mount on the desktop surface of the pane or of the app's right-click menu.
// menu: the menu's requestId, a new one for each menu opened.
const mountDesk = ($: any, component: 'Pane' | 'ContextMenu', bodyColumns = 72, menu = 'menu') => $.ui.mount({ plugin: 'conveyor-belt', surface: 'desktop', component,
  requestId: component === 'Pane' ? 'units' : menu, props: component === 'Pane' ? { ...PANE, bodyColumns } : {} })
// The tab row's Buttons on Desktop: each Box under the row Box keyed tabs, by key, with its Buttons' keys, labels and
// variants, and the Texts it holds.
const deskTabs = async (ui: any) => {
  const tabs = ((await ui.findAll({ type: 'Box' })) as Shown[]).find(b => b.key === 'tabs')
  if (!tabs) throw new Error('the Desktop pane drew no Box keyed tabs')
  return { dir: tabs.props.flexDirection, texts: within(tabs, 'Text').length,
    rows: [tabs, ...within(tabs, 'Box')].map(b => [b.props.key, b.props.flexDirection, ((b.children ?? []) as Shown[]).filter(c => c?.type === 'Button').map(c => [c.props.key, c.props.label, c.props.variant])]).filter(r => (r[2] as unknown[]).length) }
}

// #2868 D1 (Desktop tabs). Bugs it catches: Desktop drew the terminal's tab row (the tab in use as an inverse Text, a
// key in dim text after each tab), not a segmented row of Buttons with the tab in use marked primary; a row that ran
// past the pane's width with no `+<n> more`; or a `+<n> more` whose press did not show the other tabs, or whose
// tabs did not switch.
test('on Desktop the tabs are a segmented row of Buttons; a narrow pane shows the tab in use and +4 more, whose press shows the others', async ($, on) => {
  await loadFull($, on)
  const wide = await mountDesk($, 'Pane', 72)
  expect(await deskTabs(wide), 'the Desktop tab row at 72 columns').toEqual({ dir: 'row', texts: 0, rows: [['tabs', 'row', [
    ['tab-board', 'Board', 'primary'], ['tab-actions', 'Actions', 'secondary'], ['tab-belt', 'On the belt · 1', 'secondary'],
    ['tab-needs', 'Needs you · 1', 'secondary'], ['tab-landed', 'Landed · 1', 'secondary']]]] })
  await wide.unmount()
  const narrow = await mountDesk($, 'Pane', 24)
  expect(await deskTabs(narrow), 'the Desktop tab row at 24 columns').toEqual({ dir: 'column', texts: 0, rows: [['tabhead', 'row', [
    ['tab-board', 'Board', 'primary'], ['tab-more', '+4 more', 'secondary']]]] })
  await narrow.press({ key: 'tab-more' })
  expect((await deskTabs(narrow)).rows[1], 'the other tabs after a press on +4 more').toEqual(['tabmore', 'column', [
    ['tab-actions', 'Actions', 'secondary'], ['tab-belt', 'On the belt · 1', 'secondary'], ['tab-needs', 'Needs you · 1', 'secondary'], ['tab-landed', 'Landed · 1', 'secondary']]])
  // Landed · 1 (14 columns) and +4 more (11) are 25 columns: wider than the pane, so +4 more goes under it. Bug it
  // catches: a folded row that put the two side by side whatever their width ran past the pane's right edge.
  await narrow.press({ key: 'tab-landed' })
  expect((await deskTabs(narrow)).rows, 'the tab row after Landed is picked: the others hidden again').toEqual([['tabhead', 'column', [
    ['tab-landed', 'Landed · 1', 'primary'], ['tab-more', '+4 more', 'secondary']]]])
  await narrow.unmount()
})

// #2868 D1 (Desktop cards). Bugs it catches: the Desktop Code tab drew NEEDS YOU as lines of text, not one Button a card
// holding a Box (Desktop grows its native button around it), or its pictures as a file source (which Desktop draws as
// its alt) in place of png bytes.
test('on Desktop the Needs you tab draws each card as one Button holding a Box, with its Before and After Images as png bytes', async ($, on) => {
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [seen('c1-3861', 3861, shotName('a'), shotName('b'))], blocked: [BLOCKED] } })), SHOT_FILES)
  keptShots(w)
  await start($, 'main')
  await units($)
  const ui = await mountDesk($, 'Pane')
  await ui.press({ key: 'tab-needs' })
  await w.clock.settle()
  await ui.redraw({ ...PANE, bodyColumns: 72 })
  const cards = ((await ui.findAll({ type: 'Button' })) as Shown[]).filter(b => b.key?.startsWith('need:'))
  expect(cards.map(b => [b.key, (b.children as Shown[]).map(c => c.type), within(b, 'Image').map(i => [i.props.source, i.props.alt])]),
    'the Desktop card Buttons, what each holds and its Images').toEqual([
    ['need:c1-3861', ['Box'], [[{ png: pngB64(640, 400) }, 'Before: 4958fb6'], [{ png: pngB64(800, 500) }, 'After: the card\'s change']]],
    ['need:c4-3850', ['Box'], []]])
  await ui.unmount()
})

// The rows and the Links of a menu on the desktop surface: each Button's key and label, and each Link's label and href.
const menuShown = async (ui: any) => ({ rows: ((await ui.findAll({ type: 'Button' })) as Shown[]).map(b => [b.key, b.props.label]),
  links: ((await ui.findAll({ type: 'Link' })) as Shown[]).map(l => [l.props.label, l.props.href]) })

// #2868 D4 (the Desktop right-click menu). The surface makes a row of each Button and each Link and draws nothing else
// (Claude Code 2.1.337), so the group's name is in each row's label. Bugs it catches: no Conveyor group the menu
// shows (a heading Text the surface leaves out); a row other than Push now, Pause after current, Stop now: requeue <n>
// and Open the Board, or out of that order; a Push now or Stop now that sends at its first press (no confirm), whose
// next menu does not say to click again, or that sends nothing at the second; a row that sends another act than the
// pane's button; and Open the Board pointing elsewhere than the Board.
test('the Desktop right-click menu has the Conveyor rows; Push now and Stop now ask for a second press before they send', async ($, on) => {
  const w = await openActions($, on)
  // One menu, its row of that label pressed; what that menu showed.
  const pressRow = async (label: string) => {
    const ui = await mountDesk($, 'ContextMenu')
    const { rows, links } = await menuShown(ui)
    const shown = { texts: ((await ui.findAll({ type: 'Text' })) as Shown[]).map(t => t.text), rows: rows.map(r => r[1]), links }
    await ui.press({ key: rows.find(r => r[1] === label)?.[0] })
    await w.clock.settle()
    await ui.unmount()
    return shown
  }
  // The menu stacks the plugin's group, then the engine's own rows (the kit's `engine` Text): no Text of the group.
  expect(await pressRow('Conveyor · Push now'), 'the Conveyor group of the menu').toEqual({ texts: ['engine'],
    rows: ['Conveyor · Push now', 'Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1'], links: [['Conveyor · Open the Board', 'https://localhost:8790/']] })
  expect([acts(w), w.toasts.at(-1)], 'after one press of Push now: nothing sent, and the toast asks for a second').toEqual(
    [[], 'Push now: click it again within 5 s to push now, with no full suite run'])
  // A menu asked after the first press: its Push now row says what the second press does, as the pane's button does.
  expect((await pressRow('Conveyor · Click again: push now, with no full suite run')).rows, 'the rows of the menu after one Push now').toEqual(
    ['Conveyor · Click again: push now, with no full suite run', 'Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1'])
  expect(acts(w), 'acts after the second press of Push now').toEqual([['bookstore', 'push-now']])
  w.runs.length = 0
  await pressRow('Conveyor · Stop now: requeue 1')
  expect([acts(w), w.toasts.at(-1)], 'after one press of Stop now: nothing sent, and the toast asks for a second').toEqual(
    [[], 'Stop now: requeue 1: click it again within 5 s to stop now and requeue 1 card'])
  expect((await pressRow('Conveyor · Click again: stop now and requeue 1 card')).rows.at(-1), 'the Stop now row of the next menu').toBe(
    'Conveyor · Click again: stop now and requeue 1 card')
  expect(acts(w), 'acts after the second press of Stop now').toEqual([['bookstore', 'stop']])
  // Pause after current takes one press, as its button does.
  w.runs.length = 0
  await pressRow('Conveyor · Pause after current')
  expect(acts(w), 'acts after one press of Pause after current').toEqual([['bookstore', 'pause']])
})

const PUSHED = snapshot({ health: { state: 'running', loop: true, machine: null, unpushed: [] }, control: { mode: 'run' } })

// Bugs it catches (#2868 D4 review): a session started with the pane off polls nothing. The menu read only the board the
// pane holds: with no board it drew no Conveyor row, not even Open the Board. With a board read for an earlier menu,
// a menu opened after the project changed drew that old board, here with no Push now though a card landed; and a press
// on an old row sent on that old board. Claude Code keeps one menu id a window: a menu that asked a read once per id
// drew the old board when reopened in the same window. A menu that asked a read again at each redraw would run more
// than one fetch an open.
test('with the pane off, each right-click menu reads the board for its rows, and a press reads the board again', { options: { pane: 'off' } }, async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  expect(fetches(w), 'fetches before the menu').toEqual([])
  const first = await mountDesk($, 'ContextMenu', 72, 'window-1')
  await w.clock.settle()
  const shown = await menuShown(first)
  expect([fetches(w).length, shown.rows.map(r => r[1]), shown.links], 'the fetches the first menu asked, its rows and its Link').toEqual(
    [1, ['Conveyor · Push now', 'Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1'], [['Conveyor · Open the Board', 'https://localhost:8790/']]])
  // The project pushed from the Board: a press on the first menu's Push now reads the board again, and sends nothing.
  w.fetch = answer(PUSHED)
  w.runs.length = 0
  await first.press({ key: shown.rows[0]?.[0] })
  await w.clock.settle()
  expect([fetches(w).length, acts(w), w.toasts.at(-1)], 'fetches, acts and the toast after a press of an old Push now row').toEqual(
    [1, [], 'units: Push now is not on the Actions tab for bookstore now; nothing was sent'])
  // The menu closes. A card landed 1 s later, which the board held (the press's read) does not have: the menu opened
  // again in the same window reads the board again, once, and has Push now.
  await first.unmount()
  w.fetch = answer(ACTING)
  await w.clock.advance(1_000)
  w.runs.length = 0
  const again = await mountDesk($, 'ContextMenu', 72, 'window-1')
  await w.clock.settle()
  expect([fetches(w).length, (await menuShown(again)).rows.map(r => r[1])], 'the fetches the menu reopened in that window asked, and its rows').toEqual(
    [1, ['Conveyor · Push now', 'Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1']])
  await again.unmount()
})

// Bug it catches: a menu that drew the board held from before while its own read was out offered rows the project may
// no longer have; one that was not drawn again once the read ended showed no action row at all. The read is held (a
// slow host).
test('with the pane off, a menu draws only Open the Board while its board read is out, and its rows once the read ends', { options: { pane: 'off' } }, async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  const old = await mountDesk($, 'ContextMenu', 72, 'menu-old')
  await w.clock.settle()
  await old.unmount()
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await w.clock.advance(1_000)
  const ui = await mountDesk($, 'ContextMenu', 72, 'menu-slow')
  expect(await menuShown(ui), 'the menu while the board read is out').toEqual({ rows: [], links: [['Conveyor · Open the Board', 'https://localhost:8790/']] })
  w.hold = undefined
  release()
  await w.clock.settle()
  expect((await menuShown(ui)).rows.map(r => r[1]), 'the rows of that menu once the read ended').toEqual(
    ['Conveyor · Push now', 'Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1'])
  await ui.unmount()
})

// Bug it catches (#2868 D4 review): a press judged its second press at the time its board read ended, not at the
// click. With the pane off each click reads the board first; a second click 1 s after the first, whose read took 6 s,
// found the first press forgotten (5 s) and asked for a second press again. The read is held (a slow host) across the
// first press's 5 s.
test('with the pane off, a second click of Stop now within 5 s sends it though its board read ends later', { options: { pane: 'off' } }, async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  const ui = await mountDesk($, 'ContextMenu', 72, 'menu-stop')
  await w.clock.settle()
  const stop = (await menuShown(ui)).rows.find(r => r[1] === 'Conveyor · Stop now: requeue 1')?.[0]
  await ui.press({ key: stop })
  await w.clock.settle()
  expect([acts(w), w.toasts.at(-1)], 'after the first click').toEqual([[], 'Stop now: requeue 1: click it again within 5 s to stop now and requeue 1 card'])
  await w.clock.advance(1_000)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  await ui.press({ key: stop })
  await w.clock.advance(6_000)
  w.hold = undefined
  release()
  await w.clock.settle()
  await ui.unmount()
  expect([acts(w), w.toasts.at(-1)], 'after a second click 1 s later whose read took 6 s').toEqual(
    [[['bookstore', 'stop']], 'Stopped bookstore: 1 card went back to the queue.'])
})

// Bug it catches (#2868 review F2, F3): the confirm was keyed on the address `stop:<repo>` only, so a second click
// after another card started sent Stop now for 2 cards, though the click confirmed `requeue 1 card`.
test('with the pane off, a second click of Stop now after another card started asks again for the new count and sends nothing', { options: { pane: 'off' } }, async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  const ui = await mountDesk($, 'ContextMenu', 72, 'menu-count')
  await w.clock.settle()
  const stop = (await menuShown(ui)).rows.find(r => r[1] === 'Conveyor · Stop now: requeue 1')?.[0]
  await ui.press({ key: stop })
  await w.clock.settle()
  expect((await menuShown(ui)).rows.find(r => r[0] === stop)?.[1], 'the Stop now row after the first click').toBe('Conveyor · Click again: stop now and requeue 1 card')
  w.fetch = answer(snapshot({ ...JSON.parse(ACTING), belt: [BELT, { ...BELT, card: 'c8-3880', issue: 3880, title: 'Another card' }] }))
  await ui.press({ key: stop })
  await w.clock.settle()
  expect([acts(w), w.toasts.at(-1)], 'after the confirm of 1 card was clicked with 2 cards on the belt').toEqual(
    [[], 'Stop now: requeue 2: click it again within 5 s to stop now and requeue 2 cards'])
  await ui.unmount()
})

// Bug it catches (#2868 review F1): two menus mounted at once (two windows) draw each other again as each read writes
// the state; a menu that took such a redraw for an open asked a new read each time, and the two fetched in a loop.
test('with the pane off, a second window\'s menu opened while the first is still open reads the board once', { options: { pane: 'off' } }, async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  await start($, 'main')
  await w.clock.settle()
  const first = await mountDesk($, 'ContextMenu', 72, 'window-1')
  await w.clock.settle()
  await w.clock.advance(1_000)
  const second = await mountDesk($, 'ContextMenu', 72, 'window-2')
  await w.clock.settle()
  await w.clock.advance(1_000)
  await w.clock.settle()
  const rows = ['Conveyor · Push now', 'Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1']
  expect([fetches(w).length, (await menuShown(first)).rows.map(r => r[1]), (await menuShown(second)).rows.map(r => r[1])],
    'fetches of the two opens, with both menus mounted, and the rows of each').toEqual([2, rows, rows])
  await second.unmount()
  await first.unmount()
})

// Bug it catches (#2868 D4 review): the menu and the named keys offered a button the Actions tab hides while that row's
// action is out; a press then sent nothing and the toast read that other action's `Sending…`. The act is held (a slow
// host) while the menu is asked and the chord pressed.
test('while an action is out, the menu leaves out its row\'s buttons and the chord says it is not on the Actions tab', async ($, on) => {
  const w = await openActions($, on)
  w.files.set('/r/plugin/.claude/dashboard/actions.json', { text: ACTIONS, at: 0 })
  w.files.set('/r/plugin/hooks/units-fetch.sh', { text: `${KNOWS_STAMP}\n${KNOWS_ACT}\n${KNOWS_FILE}`, at: 0 })
  const again = reloaded(w, CHORDS)
  // The pane on in this load, so the menu draws from the board it polls (the reloaded load keeps no pane state of its own).
  await again.units('pane on')
  const f = parseFetch(answer(ACTING))
  again.publish({ now: NOW, ...boardOf(f), pluginBugs: f?.pluginBugs ?? null, limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
  const before = (await again.menu()).map(r => r.label)
  let release = () => {}
  w.hold = new Promise<void>(r => { release = r })
  w.runs.length = 0
  ;(await again.menu()).find(r => r.label === 'Conveyor · Pause after current')?.onPress?.()
  await w.clock.advance(0)
  expect(acts(w), 'the act out').toEqual([['bookstore', 'pause']])
  expect((await again.menu()).map(r => r.label), 'the menu while Pause after current is out').toEqual(
    before.filter(l => !['Conveyor · Pause after current', 'Conveyor · Stop now: requeue 1'].includes(l)))
  await again.chord('ctrl+x p')
  await w.clock.advance(0)
  expect([acts(w), w.toasts.at(-1)], 'acts and the toast after the chord while Pause after current is out').toEqual(
    [[['bookstore', 'pause']], 'units: Pause after current is not on the Actions tab for bookstore now; nothing was sent'])
  w.hold = undefined
  release()
  await w.clock.settle()
  expect((await again.menu()).map(r => r.label), 'the menu once the act answered').toEqual(before)
})

// Bug it catches: a narrow pane that ran the tabs and a line's buttons off its right edge, or buttons that fit
// together at 29 columns drawn on one line there.
test('at 30 columns no tab line is wider than the pane, and below 30 each button is on a line of its own', async ($, on) => {
  await openActions($, on)
  const ui = await mountPane($, { ...PANE, bodyColumns: 30 })
  await ui.press({ key: 'tab-more' })
  const tabs = (await tabsAndBody(ui)).tabs
  expect(tabs.filter(l => cols(l) > 30), `the tab lines wider than 30 columns: ${JSON.stringify(tabs)}`).toEqual([])
  await ui.press({ key: 'tab-actions' })
  await ui.unmount()
  const lines = await paneLines($, 29)
  // The blocked card's line is cut to the width (issue 2086).
  const at = lines.indexOf('#3850 blocked: review 3 was …')
  expect(lines.slice(at, at + 4), 'the NEEDS YOU line of #3850 at 29 columns').toEqual(['#3850 blocked: review 3 was …', '  [ Retry ]', '  [ Hold ]', '  [ Close ]'])
})

// Bugs it catches: the width check counted the tab shown as a button, so the tabs folded at the width where their
// line fits (#2877); and at a dock too narrow for a tab and its key side by side, the key ran past the edge.
test('the five tabs share a line on the Actions tab at their own width, and at 16 columns a tab\'s key goes under it', async ($, on) => {
  await openActions($, on)
  await key($, '2')
  const all = '[ Board ] 1  Actions  2 [ On the belt · 1 ] 3 [ Needs you · 2 ] 4 [ Landed · 0 ] 5'
  const at = async (w: number) => {
    const ui = await mountPane($, { ...PANE, bodyColumns: w })
    await ui.press({ key: 'tab-more' }).catch(() => undefined)
    const { tabs } = await tabsAndBody(ui)
    await ui.unmount()
    return tabs
  }
  expect(await at(cols(all)), `the tab row on the Actions tab at ${cols(all)} columns`).toEqual([all])
  expect(await at(16), 'the tab row on the Actions tab at 16 columns, its other tabs shown')
    .toEqual([' Actions  2', '[ +4 more ]', '[ Board ] 1', '[ On the belt · 1 ]', '3', '[ Needs you · 2 ]', '4', '[ Landed · 0 ] 5'])
})

// Bug it catches (review follow-up of #2877): at the 24-column dock a button and its key that did not fit after the
// two-space indent still shared it, `  [ Pause after current ] p` (27 columns). The indent goes, and the key goes under
// its button when the two do not fit side by side, as a tab's key does; a button wider than the pane alone,
// `[ Merge the pull request ]` (26 columns), has its label cut.
test('at the 24-column dock no Actions line is wider than the pane; a key that does not fit goes under its button', async ($, on) => {
  await openActions($, on)
  await key($, '2')
  const all = await paneLines($, 24)
  const lines = all.slice(all.indexOf('CONTROLS'))
  // Only the lines that hold a button: a lead or a tail is a Text, which the terminal wraps at the pane's width.
  expect(lines.filter(l => l.includes('[ ') && cols(l) > 24), 'the Actions button lines wider than 24 columns').toEqual([])
  const at = lines.indexOf('[ Pause after current ]')
  expect(lines.slice(at, at + 2), 'the Pause button and its key at 24 columns').toEqual(['[ Pause after current ]', 'p'])
  expect(lines.filter(l => l.startsWith('[ Merge')), 'the Merge button at 24 columns').toEqual(['[ Merge the pull requ… ]'])
  // Bug it catches (review): the armed prompt cut to `Press s again: stop…`, which hid what the second press does.
  // The button reads `Press s again` and the whole of what it does goes on the line under the row.
  expect(await key($, 's')).toBe(true)
  const armed = await paneLines($, 24)
  const at2 = armed.indexOf('  [ Press s again ] s')
  expect(armed.slice(at2, at2 + 2), 'the armed Stop button with its key, then what a second press does, at 24 columns').toEqual(['  [ Press s again ] s', 'stop now and requeue 1 card'])
})

// Bug it catches: a button that shares the lead's line below 30 columns (`bakery  paused [ Resume ] p`, 28 columns, at
// 29), a tail that pulls the buttons off the lead's line, and a row with no parts, or a lead or part wider than the pane.
// rowLines is called directly: the fixtures have no row short enough to fit at 29 columns.
test('rowLines: below 30 columns no part shares a line; the tail alone wraps; odd rows', () => {
  const b = (k: string, w: number) => ({ k, w })
  const ks = (lines: { k: string }[][]) => lines.map(l => l.map(i => i.k))
  expect(ks(rowLines(14, [b('resume', 12)], 1, 29)), 'lead 14, one 12-column button, at 29 columns').toEqual([[], ['resume']])
  expect(ks(rowLines(14, [b('resume', 12)], 1, 30)), 'lead 14, one 12-column button, at 30 columns').toEqual([['resume']])
  expect(ks(rowLines(15, [b('run', 25), b('tail', 16)], 1, 45)), 'lead 15, a 25-column button, a 16-column tail, at 45').toEqual([['run'], ['tail']])
  expect(ks(rowLines(15, [b('a', 10), b('b', 10)], 2, 30)), 'lead 15, two 10-column buttons, at 30').toEqual([[], ['a', 'b']])
  expect(ks(rowLines(5, [], 0, 29)), 'no parts, at 29').toEqual([[]])
  expect(ks(rowLines(5, [], 0, 100)), 'no parts, at 100').toEqual([[]])
  expect(ks(rowLines(10, [b('tail', 5)], 0, 40)), 'a tail alone after a short lead').toEqual([['tail']])
  expect(ks(rowLines(50, [b('tail', 5)], 0, 40)), 'a tail after a lead wider than the pane').toEqual([[], ['tail']])
  expect(ks(rowLines(5, [b('wide', 50), b('c', 3)], 2, 40)), 'a button wider than the pane, then one more').toEqual([[], ['wide'], ['c']])
})

// Bug it catches: a row drawn with no space between its parts (`running[ Pause after current ][ Stop now ]`), with no
// key beside a button, or broken into a line a part as soon as it did not fit (issue 2086).
test('an Actions row is its lead, then each button with its key, spaced; the buttons go together on the next line when they do not fit', async ($, on) => {
  await openActions($, on)
  await key($, '2')
  expect(between(await paneLines($, 100), 'NEEDS YOU'), 'CONTROLS and PUSH AND TESTS at 100 columns').toEqual([
    'CONTROLS',
    'bookstore  running [ Pause after current ] p [ Stop now: requeue 1 ] s',
    'every project [ Pause all projects ] a',
    ' ',
    'PUSH AND TESTS · bookstore',
    '2 landed, not pushed [ Push landed ] l [ Push now ] n',
    'full test suite [ Run full test suite ] t passed 2h 0m ago',
    'pull request #2011 · 2 [ Merge the pull request ] g',
    ' ',
  ])
  // A project's CONTROLS row keeps its buttons on its name's line, its last label cut (issue 2880, the mockup's row).
  expect(between(await paneLines($, 60), 'NEEDS YOU'), 'CONTROLS and PUSH AND TESTS at 60 columns').toEqual([
    'CONTROLS',
    'bookstore  running [ Pause after current ] p [ Stop now… ] s',
    'every project [ Pause all projects ] a',
    ' ',
    'PUSH AND TESTS · bookstore',
    '2 landed, not pushed [ Push landed ] l [ Push now ] n',
    'full test suite [ Run full test suite ] t passed 2h 0m ago',
    'pull request #2011 · 2 [ Merge the pull request ] g',
    ' ',
  ])
  // At 45 columns the button and its key fit after the lead, the suite's result does not: only the result moves.
  const mid = await paneLines($, 45)
  const full = mid.indexOf('full test suite [ Run full test suite ] t')
  expect(mid.slice(full, full + 2), 'the full test suite row at 45 columns').toEqual(['full test suite [ Run full test suite ] t', '  passed 2h 0m ago'])
  const narrow = await paneLines($, 30)
  expect(between(narrow, 'NEEDS YOU'), 'CONTROLS and PUSH AND TESTS at 30 columns').toEqual([
    'CONTROLS',
    'bookstore  running',
    '  [ Pause after current ] p',
    '  [ Stop now: requeue 1 ] s',
    'every project',
    '  [ Pause all projects ] a',
    ' ',
    'PUSH AND TESTS · bookstore',
    '2 landed, not pushed',
    '  [ Push landed ] l',
    '  [ Push now ] n',
    'full test suite',
    '  [ Run full test suite ] t',
    '  passed 2h 0m ago',
    'pull request #2011 · 2',
    '  [ Merge the pull request ] g',
    ' ',
  ])
  // At 30 columns, buttons that fit together share their line; the blocked card's line is cut to the width.
  const at = narrow.indexOf('#3850 blocked: review 3 was N…')
  expect(narrow[at + 1], 'the buttons of #3850 at 30 columns').toBe('  [ Retry ] [ Hold ] [ Close ]')
  // The key is dim text: the mockup's `[ Pause after current ] p`.
  const ui = await mountPane($)
  const after: Node[] = []
  const walk = (n: Node) => {
    if (typeof n === 'string') return
    const c = n.children ?? []
    const b = c.findIndex(x => typeof x !== 'string' && x.type === 'Button' && x.props?.label === 'Pause after current')
    if (b >= 0) after.push(...c.slice(b + 1, b + 3))
    c.forEach(walk)
  }
  walk(await ui.drawn())
  await ui.unmount()
  expect(after.map(n => typeof n === 'string' ? n : [asText(n), n.props?.dimColor]), 'what follows the button Pause after current').toEqual([[' ', undefined], ['p', true]])
})

// A block reason of 17 lines with raw markdown, as the one the owner saw in the pane (issue 2086), and a card blocked
// at its Test step after 12 minutes, whose track the snapshot gives.
const LONG_REASON = [
  '**the session made no change**, so there is `nothing` to review. The builder read the issue and stopped.',
  '', '## What the builder said', '', '- `hooks/units.tsx` already draws the tabs', '- the tests pass as they are',
  '', '## What to do', '', '1. Read the issue again.', '2. Retry the card, or close it.', '',
  '> the session ended with no diff', '', '**Run:** 1 of 2', '[the log](https://example.com/log)', 'end of the reason',
].join('\n')
const STEP_NAMES = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push']
const AT_TEST = { steps: STEP_NAMES.map((name, i) => ({ name, state: i < 3 ? 'done' : i === 3 ? 'failed' : 'todo', sec: i < 3 ? 60 : i === 3 ? 720 : null })), at: 3, label: '', since: ago(12) }
const BLOCKS = snapshot({
  needsYou: { waiting: [], blocked: [
    { card: 'c9-3890', issue: 3890, title: 'Long reason', reason: LONG_REASON, since: ago(20) },
    { card: 'c9-3891', issue: 3891, title: 'Test failed', reason: 'tests failed: 2 of 40', since: ago(12), track: AT_TEST },
    { card: 'c9-3892', issue: 3892, title: 'No reason', reason: '', since: ago(5) }] },
  health: { state: 'running', loop: true, machine: null }, control: { mode: 'run' },
})
// Bug it catches: a blocked card under NEEDS YOU drawn with its whole block reason (17 lines, raw `**` and backticks)
// and its buttons beside or under it one a line; the mockup has one short line, then the buttons together (issue 2086).
test('a blocked Needs you card is one short line, the step it failed at or its first sentence, with its buttons together on the next', async ($, on) => {
  world(on, 'main', answer(BLOCKS))
  await start($, 'main')
  await key($, '2')
  const at = (lines: string[], lead: string) => lines.slice(lines.findIndex(l => l.startsWith(lead)), lines.findIndex(l => l.startsWith(lead)) + 2)
  const wide = await paneLines($, 100)
  // NEEDS YOU is the Actions tab's last part: the scroll footer comes next, one line at 100 columns.
  expect(wide.slice(wide.indexOf('NEEDS YOU'), wide.indexOf('PgUp PgDn scroll · the tab keeps its place when you go to Actions and back')), `the NEEDS YOU lines at 100 columns for the snapshot\n${BLOCKS}`).toEqual([
    'NEEDS YOU',
    '#3890 blocked: the session made no change, so there is nothing to review.',
    '  [ Retry ] [ Hold ] [ Close ]',
    '#3891 blocked failed at Test (step 4 of 6) after 12m',
    '  [ Retry ] [ Hold ] [ Close ]',
    '#3892 blocked: no reason recorded',
    '  [ Retry ] [ Hold ] [ Close ]',
  ])
  // At 48 columns the sentence is cut to the width; the buttons stay on the next line.
  expect(at(await paneLines($, 48), '#3890'), `the long reason's card at 48 columns, reason:\n${LONG_REASON}`).toEqual([
    '#3890 blocked: the session made no change, so t…', '  [ Retry ] [ Hold ] [ Close ]'])
})

// Bug it catches: a key that pressed another project's button, or a CONTROLS line for one project only. bakery, the
// session's own, is paused and gadgetlab runs (TWO_PROJECTS); neither snapshot gives the machine's pause.
test('with two projects, the keys press the own project\'s buttons only; another project\'s take a click and send its name', async ($, on) => {
  // Each record's control mode (bakery paused, gadgetlab running), and bakery's full test suite.
  const w = world(on, 'main', TWO_PROJECTS.replace('"cost":{"today":1.5}}', '"cost":{"today":1.5},"control":{"mode":"pause"},"fullTest":{"command":true,"running":null}}')
    .replace('"cost":{"today":2}}', '"cost":{"today":2},"control":{"mode":"run"}}'))
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const shown = await buttons($)
  expect(shown.filter(b => b.key !== 'tab-more').map(b => [b.key, b.props.label, b.props.hotkey ?? null]), 'the CONTROLS buttons of bakery (own, paused) and gadgetlab (running)').toEqual([
    ['resume:bakery', 'Resume', 'p'], ['stop:bakery', 'Stop now: requeue 1', 's'],
    ['pause:gadgetlab', 'Pause after current', null], ['stop:gadgetlab', 'Stop now: requeue 1', null], ['full-test', 'Run full test suite', 't']])
  expect(await drawWide($)).toContain('every project its state is not read')
  const ui = await mountPane($)
  await ui.press({ key: 'pause:gadgetlab' })
  await ui.unmount()
  await w.clock.settle()
  expect(acts(w)).toEqual([['gadgetlab', 'pause']])
  // Its Undo takes a click: u is the own project's.
  const undo = (await buttons($)).find(b => b.key === 'undo:loop:gadgetlab')
  expect(undo?.props.label, 'gadgetlab\'s Undo after its Pause').toBe('Undo')
  expect(undo?.props.hotkey, 'the hotkey of gadgetlab\'s Undo').toBeUndefined()
  expect(await key($, 'u')).toBe(false)
})

// Bug it catches (issue 2880): in a pane 57 columns wide a project's CONTROLS buttons went on the line under its name,
// where the Actions tab mockup has them on one line with it, cut at the width. bakery's row fits whole; gadgetlab's
// (66 columns) has its last label cut so that the line ends at 57. Below 30 columns rowLines still lays it out.
test('at 57 columns each project\'s CONTROLS buttons share its name\'s line, the last label cut at the width', async ($, on) => {
  world(on, 'main', TWO_PROJECTS.replace('"cost":{"today":1.5}}', '"cost":{"today":1.5},"control":{"mode":"pause"}}')
    .replace('"cost":{"today":2}}', '"cost":{"today":2},"control":{"mode":"run"}}'))
  await start($, 'main')
  await key($, '2')
  const lines = await paneLines($, 57)
  const at = lines.indexOf('CONTROLS')
  expect(lines.slice(at, at + 3), 'the CONTROLS lines of bakery (paused) and gadgetlab (running) at 57 columns').toEqual([
    'CONTROLS',
    'bakery  paused [ Resume ] p [ Stop now: requeue 1 ] s',
    'gadgetlab  running [ Pause after current ] [ Stop now:… ]',
  ])
  expect(lines.every(l => cols(l) <= 57), `a line wider than 57 columns:\n${lines.join('\n')}`).toBe(true)
})

// Bugs it catches: a cut that left a line wider than the pane, cut a label to nothing, or put the buttons on the
// name's line where they cannot fit even cut (null: rowLines wraps them). cutLabels is called directly for the edges.
test('cutLabels: the last label is cut first, to no less than one character and …; null when nothing fits', () => {
  const b = (label: string, extra = 4) => ({ label, extra })
  expect(cutLabels(10, [b('Pause'), b('Stop now')], 40), 'a row that fits').toEqual(['Pause', 'Stop now'])
  expect(cutLabels(10, [b('Pause'), b('Stop now')], 30), 'two labels, 3 columns over: only the last is cut').toEqual(['Pause', 'Stop…'])
  expect(cutLabels(12, [b('Pause after'), b('Stop')], 30), 'the last cut to two, then the first').toEqual(['Pause…', 'S…'])
  expect(cutLabels(16, [b('Pause'), b('Stop')], 30), 'each cut to two, the line just fits').toEqual(['P…', 'S…'])
  expect(cutLabels(17, [b('Pause'), b('Stop')], 30), 'each cut to two, one column over').toBeNull()
  expect(cutLabels(10, [], 40), 'no buttons').toBeNull()
  expect(cutLabels(5, [b('Pause')], 29), 'below 30 columns').toBeNull()
})

// Bug it catches: an actions.json line of a shape the pane does not know (here stop with 3 presses, or a second entry
// on one line) read anyway, so a press did what the file never said. Each is refused with its line, and no action is offered.
test('an actions.json line of another shape is refused with its line number, and the Actions tab offers no action', async ($, on) => {
  const w = world(on, 'main', answer(ACTING))
  for (const [bad, n] of [[ACTIONS.replace('"presses": 2, "undo": null, "key": "s"', '"presses": 3, "undo": null, "key": "s"'), 4],
    [ACTIONS.replace('"key": "p"},\n  {"id": "resume"', '"key": "p"}, {"id": "resume"'), 2], ['', 1]] as const) {
    w.actions = bad
    await start($, 'main')
    await w.clock.settle()
    await key($, '2')
    const text = await drawWide($)
    expect(text, `the Actions tab for actions.json:\n${bad}`).toContain(`units: .claude/dashboard/actions.json line ${n} `)
    expect((await buttons($)).map(b => b.key), `the buttons for actions.json:\n${bad}`).toEqual(['tab-more'])
    await key($, '1')
  }
})

// A project in run mode whose picks low disk space holds (its state), with a card that has filed the slices of its
// split (Stop now leaves it running), a full test run under way, and a landed card whose push failed twice.
const SPARED = snapshot({
  needsYou: { waiting: [], blocked: [{ card: 'c7-3871', issue: 3871, title: 'Price list', reason: 'push: the pre-push hook failed', since: ago(30), push: true }] },
  belt: [BELT, { ...BELT, card: 'c8-3880', issue: 3880, title: 'Split parent', split: { result: 'split', slices: 2, filed: [3881, 3882] } }],
  health: { state: 'paused: free disk 3.1 GB under the 5 GB floor', loop: true, machine: null, unpushed: [{ card: 'c7-3871', issue: 3871 }] },
  control: { mode: 'run' }, fullTest: { command: true, why: null, running: { since: ago(2), sha: 'a1b2c3d4e5f6', how: 'run' }, last: null },
})
// Bugs it catches, each as the Board has it: Pause and Stop now hidden when low disk space pauses the picks (the
// state, not the control mode, read); Stop now counting a card the engine leaves running; Push landed and Run full
// test suite offered while a full run holds the lock (the host refuses them); Retry, Hold and Close offered on a landed
// card whose push failed (Close would close its issue before the push).
test('the Actions tab offers what the Board does: the control mode, Stop now\'s count, a full run under way, a failed push', async ($, on) => {
  world(on, 'main', answer(SPARED))
  await start($, 'main')
  await key($, '2')
  expect((await buttons($)).map(b => b.props.label), 'the Actions tab\'s buttons for the snapshot\n' + SPARED).toEqual([
    '+4 more', 'Pause after current', 'Stop now: requeue 1', 'Pause all projects', 'Push now'])
  const text = await drawWide($)
  expect(text, 'the failed push\'s line').toContain('#3871 push failed: push: the pre-push hook failed')
  expect(text).toContain('Conveyor pushes again by itself')
  expect(text, 'the full test suite\'s line while a run is under way').toContain('full test suite')
})

// Bug it catches: a push that failed its check (the snapshot's needsYou.blocked check) is not pushed again until a fix
// lands on main (checkheld(), conveyor/lib/push.sh), yet its line told the owner Conveyor pushes again by itself.
test('a push that failed its check tells the owner to land a fix on main, not to wait', async ($, on) => {
  const snap = JSON.parse(SPARED)
  snap.needsYou.blocked[0] = { ...snap.needsYou.blocked[0], reason: 'push blocked: fast-checks failed after #3871', check: 'fast-checks' }
  world(on, 'main', answer(JSON.stringify(snap)))
  await start($, 'main')
  await key($, '2')
  expect(await drawWide($), 'the failed check\'s line for the blocked row\n' + JSON.stringify(snap.needsYou.blocked[0]))
    .toContain('Land a fix for fast-checks on main. Then Conveyor pushes again by itself if Push on landing is on. If it is off, use Push now.')
})

// Bug it catches: once the push's fix card has landed (needsYou.blocked fix.state landed: listed while Push on landing
// is off or Conveyor is stopped), its line still told the owner to land a fix that is on main.
test('a push that failed its check, with its fix card landed, sends the owner to Push now, not to land a fix', async ($, on) => {
  const snap = JSON.parse(SPARED)
  snap.needsYou.blocked[0] = { ...snap.needsYou.blocked[0], reason: 'push blocked: fast-checks failed after #3871. Its fix card c9-0 landed', check: 'fast-checks', fix: { card: 'c9-0', state: 'landed', needsYou: true } }
  world(on, 'main', answer(JSON.stringify(snap)))
  await start($, 'main')
  await key($, '2')
  const text = await drawWide($), said = 'the landed fix\'s line for the blocked row\n' + JSON.stringify(snap.needsYou.blocked[0])
  expect(text, said).toContain('The fix for fast-checks is on main: fix card c9-0 landed. Conveyor does not push it by itself while Push on landing is off or Conveyor is stopped. Use Push now.')
  expect(text, said).not.toContain('Land a fix for fast-checks')
})

// Bug it catches: an action that removes its row (Queue here; Hold and Close do the same) lost its done line and its
// Undo as soon as the next snapshot no longer listed the row.
test('Queue\'s done line and its Undo stay after the next snapshot drops the held change; u sends hold', async ($, on) => {
  const held = snapshot({ needsYou: { waiting: [], blocked: [], pipeline: [{ issue: 3890, title: 'Deploy step change' }] }, control: { mode: 'run' } })
  const w = world(on, 'main', answer(held))
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const ui = await mountPane($)
  await ui.press({ key: 'release:bookstore/#3890' })
  await ui.unmount()
  await w.clock.settle()
  expect(acts(w), 'commands after Queue on #3890').toEqual([['bookstore', 'release', '3890']])
  w.fetch = answer(snapshot({ control: { mode: 'run' } }))
  await w.clock.advance(60_000)
  await w.clock.settle()
  const text = await drawWide($)
  expect(text, 'the NEEDS YOU section after the snapshot without #3890').toContain('#3890 held pipeline change: Deploy step change')
  expect(text).toContain('Queued: #3890 leaves Needs you in about a minute.')
  expect((await buttons($)).map(b => b.key), 'the buttons after the snapshot without #3890').toContain('undo:pipeline:bookstore/#3890')
  expect(await key($, 'u'), 'a Button with the key u after Queue').toBe(true)
  await w.clock.settle()
  expect(acts(w), 'commands after Queue, a new snapshot, then u').toEqual([['bookstore', 'release', '3890'], ['bookstore', 'hold', '3890']])
})

// Bug it catches: with the live feed read at owner@oven and the host file pointing at buildbox, Queue, its Undo and
// Close on a held pipeline change sent `act bookstore release 3890` (hold, close) with no --from, so the fetch ran them
// on buildbox. Each now names where the feed read the change, as a card's buttons do. The feed holds two projects, each
// at its own main, so a change given another record's main (the first one's) fails too.
test('Queue, its Undo and Close on a live feed\'s held pipeline change send the feed\'s machine and that project\'s main', async ($, on) => {
  const held = (issue: number) => snapshot({ needsYou: { waiting: [], blocked: [], pipeline: [{ issue, title: 'Deploy step change' }] }, control: { mode: 'run' } })
  const base = JSON.parse(feed(held(3890)))
  const records = [{ ...base.records[0], main: '/r/other' }, { repo: 'gadgetlab', main: '/r/gadget', snap: JSON.parse(held(91)) }]
  const w = world(on, 'main', answer(snapshot()), { [FEED]: JSON.stringify({ ...base, host: 'oven', ssh: 'owner@oven', records }) })
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const ui = await mountPane($)
  await ui.press({ key: 'release:bookstore/#3890' })
  await w.clock.settle()
  await ui.press({ key: 'undo:pipeline:bookstore/#3890' })
  await w.clock.settle()
  for (let i = 0; i < 2; i++) await ui.press({ key: 'close:bookstore/#3890' })
  await w.clock.settle()
  await ui.press({ key: 'release:gadgetlab/#91' })
  await ui.unmount()
  await w.clock.settle()
  const at = ['--from', 'owner@oven', '/r/other', 'bookstore']
  expect(acts(w), 'commands after Queue, Undo, then Close twice on the oven feed\'s bookstore #3890, then Queue on its gadgetlab #91')
    .toEqual([[...at, 'release', '3890'], [...at, 'hold', '3890'], [...at, 'close', '3890'], ['--from', 'owner@oven', '/r/gadget', 'gadgetlab', 'release', '91']])
})

// Bug it catches: Fix offered from a copy of the Board's FIXES (a fix the Board adds or drops never reached the pane),
// or a FIXES block of another shape read anyway. Fix comes from panels/needs.js; a broken block names its line and
// offers no Fix, while Retry still shows.
test('Fix is offered for a reason in panels/needs.js FIXES and sends fix with its arguments; a FIXES line of another shape is refused with its line', async ($, on) => {
  const kept = { card: 'c4-3850', issue: 3850, title: 'Logo upload', reason: 'worktree: the kept patch of card c4-3850 could not be taken out of the worktree', since: ago(90) }
  const w = world(on, 'main', answer(snapshot({ needsYou: { waiting: [], blocked: [kept] }, control: { mode: 'run' } })))
  // The refused shapes first: a FIXES block that reads is kept for the load.
  for (const [bad, n] of [[NEEDS_FIXES.replace("    ['--fresh'], (n)", "    ['--fresh'] (n)"), 3], [NEEDS_FIXES.replace('const FIXES = [', 'const FIXES = [\n  // a comment'), 2]] as const) {
    w.needsJs = bad
    await start($, 'main')
    await w.clock.settle()
    await key($, '2')
    expect(await drawWide($), `the Actions tab for needs.js:\n${bad}`).toContain(`units: .claude/dashboard/panels/needs.js line ${n} `)
    const keys = (await buttons($)).map(b => b.key)
    expect(keys, `the buttons for needs.js:\n${bad}`).not.toContain('fix:bookstore/c4-3850')
    expect(keys).toContain('retry:bookstore/c4-3850')
    await key($, '1')
  }
  w.needsJs = NEEDS_FIXES
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  for (let i = 0; i < 2; i++) {
    const ui = await mountPane($)
    await ui.press({ key: 'fix:bookstore/c4-3850' })
    await ui.unmount()
    await w.clock.settle()
  }
  expect(acts(w), 'commands after two clicks of Fix on #3850').toEqual([['bookstore', 'fix', '3850', '--fresh']])
})

// The snapshot of the Board's case of the same actions (.claude/scripts/__tests__/dashboard-view.ct2-same-actions.test.mjs),
// as the fetch gives it: the own project running, one landed card not pushed, a full test suite and no run of it under
// way, an open pull request, #12 waiting for your yes, #13 blocked for a reason that has a Fix, the split part c9-0
// blocked on no sibling, the held pipeline change #90 and release 1.3.0 refused (its record not released). paused: the same, with the project and the machine paused, so
// Resume and Resume all projects show.
const same = (paused: boolean) => snapshot({
  needsYou: { waiting: [{ card: 'c1-12', issue: 12, title: 'Button copy', sentence: 'Staff see a new button.', since: ago(10) }],
    blocked: [{ card: 'c2-13', issue: 13, title: 'Logo upload', reason: 'worktree: the kept patch of card c2-13 could not be taken out of the worktree', since: ago(15) },
      { card: 'c9-0', issue: 0, name: 'Split part of #40', waitsOn: null, title: 'Second slice', reason: 'review 3 was NO-GO', since: ago(13) }],
    pipeline: [{ issue: 90, title: 'Deploy step change' }] },
  health: { state: paused ? 'paused' : 'running', loop: true, machine: paused ? { paused: true } : null, unpushed: [{ card: 'c1-7', issue: 7 }], landingPr: { number: 2011, cards: 2 } },
  control: { mode: paused ? 'pause' : 'run' }, fullTest: { command: true, why: null, running: null, last: null },
  suites: [{ kind: 'release', version: '1.3.0', step: 'release-prep', sha: 'b'.repeat(40), since: ago(12), ended: ago(10), state: 'refused', reasons: [] }],
})
// Bug it catches (issue 2011): the pane and the Board out of step, an action of actions.json that the pane never
// sends, a button that sends nothing, or one the pane sends that the file does not name. The Board's case asserts the
// same set for this snapshot, with BOARD_ONLY too. Each button of the Actions tab, running then paused, is pressed (twice for a two-press
// one) while the host refuses, so every button of a line stays, and each must send one command.
// BOARD_ONLY: the ids of actions.json the pane does not offer, by the owner's choice: the buttons of a card on the belt
// (docs/board.md, Tabs and panels: Card buttons; docs/units.md says the pane has none).
const BOARD_ONLY = ['skip-tests-land', 'skip-tests-fix', 'stop-card', 'start-over']
test('the Actions tab sends every action of actions.json for the snapshot of the Board\'s case, running then paused', async ($, on) => {
  const w = world(on, 'main', answer(same(false)))
  await start($, 'main')
  await w.clock.settle()
  await key($, '2')
  const press = async (k: string) => {
    const ui = await mountPane($)
    await ui.press({ key: k })
    await ui.unmount()
    await w.clock.settle()
  }
  for (const paused of [false, true]) {
    if (paused) {
      w.fetchRc = 0
      w.fetch = answer(same(true))
      await w.clock.advance(60_000)
      await w.clock.settle()
    }
    const keys = (await buttons($)).map(b => b.key ?? '').filter(k => !k.startsWith('tab-'))
    w.fetchRc = 2
    w.fetch = 'refused by the test'
    for (const k of keys) {
      const sent = acts(w).length
      await press(k)
      if (acts(w).length === sent) await press(k)
      expect(acts(w).length, `commands after pressing ${k} for the snapshot\n${same(paused)}`).toBe(sent + 1)
    }
  }
  const ids = (JSON.parse(ACTIONS) as { id: string }[]).map(d => d.id)
  expect(BOARD_ONLY.filter(id => !ids.includes(id)), 'BOARD_ONLY names only ids of actions.json').toEqual([])
  const want = [...new Set(ids.filter(id => !BOARD_ONLY.includes(id)))].sort()
  expect([...new Set(acts(w).map(a => a[1]))].sort(), `the actions the Actions tab sent for the snapshot, running then paused\n${same(false)}`).toEqual(want)
})

// The paths of a card blocked at Test (the snapshot's needsYou paths): its failed test file at its failing line, and
// its log, named alone in the cards folder. The host is buildbox, over ssh (answer()), so a press copies the file.
const LINK_PATHS = [{ label: 'test', path: 'conveyor/tests/deps.test.sh', line: 212 }, { label: 'log', path: 'c4-3850.test', line: null }]
const LINK_COPY = `${HOME}/.cache/conveyor/units/c4-3850/c4-3850.test`
// The world of a blocked card with those paths. copy: what the fetch's file mode answers (stubbed: the copy over ssh is
// units-fetch-file.test.sh's), the copy's path, or its exit and reason; the opener (xdg-open on Linux) always opens.
// env: the session's environment variables (world's env).
const LINK_SNAP = snapshot({ needsYou: { waiting: [], blocked: [{ ...BLOCKED, paths: LINK_PATHS }] } })
const linkWorld = (on: On, copy: { out: string } | { rc: number; err: string }, files: Record<string, string> = {}, env: Record<string, string> = {}) => {
  const w = world(on, 'main', answer(LINK_SNAP), files, true, env)
  on('session.info', () => ({ value: { transcriptPath: `${HOME}/t.jsonl`, platform: 'linux' } }))
  const base = w.run
  const out = (exitCode: number, stdout: string, stderr = '') => ({ value: { exitCode, stdout, stderr, isStdoutTruncated: false, isStderrTruncated: false } })
  w.run = (argv, cwd) => {
    if (argv[0] === 'bash' && argv[2] === 'file') return (w.runs.push({ argv: [...argv], cwd }), 'out' in copy ? out(0, `${copy.out}\n`) : out(copy.rc, '', `${copy.err}\n`))
    if (argv[0] === 'xdg-open' || argv[0] === 'open') return (w.runs.push({ argv: [...argv], cwd }), out(0, ''))
    return base(argv, cwd)
  }
  return w
}
const linkRuns = (w: World) => w.runs.filter(r => (r.argv[0] === 'bash' && r.argv[2] === 'file') || r.argv[0] === 'xdg-open' || r.argv[0] === 'open').map(r => r.argv.slice(r.argv[0] === 'bash' ? 2 : 0))
const pressLink = async ($: any, w: World, href: string) => {
  const ui = await mountPane($)
  await ui.press({ key: 'paths:c4-3850', link: { href } })
  await ui.unmount()
  await w.clock.settle()
}
// Where the pane draws text about the card's links: whether the row of its Markdown (paths:c4-3850) is there, the text
// of the rows down to that one, and the rows' text right under it, the wrapped line's parts joined at their spaces.
const aroundLinks = async ($: any) => {
  const ui = await mountPane($)
  const rows = ((await ui.findAll({ type: 'Box' })) as PaneBox[]).filter(b => /^p\d+$/.test(String(b.key)))
  await ui.unmount()
  const at = rows.findIndex(b => kids(b).some(c => c.type === 'Markdown' && c.props?.key === 'paths:c4-3850'))
  return { found: at >= 0, above: rows.slice(0, at + 1).map(b => b.text).join('\n'), under: rows.slice(at + 1).map(b => b.text.trim()).join(' ') }
}

// Bugs it catches: a blocked card's evidence shows as no link (or under no key the press reaches); a press on a link
// of a card whose host is another machine opens the build machine's path, or opens before the copy is made, or opens
// something other than the copy in the cache folder.
test('a blocked card draws its paths as Markdown links; a press copies the file from the build machine and opens the copy', async ($, on) => {
  const w = linkWorld(on, { out: LINK_COPY })
  await start($, 'main')
  await w.clock.settle()
  const ui = await mountPane($)
  const md = (await ui.findAll({ type: 'Markdown' })) as Found[]
  const rows = ((await ui.findAll({ type: 'Box' })) as PaneBox[]).filter(b => /^p\d+$/.test(String(b.key)))
  await ui.unmount()
  expect(md.map(m => [m.key, m.props.text]), 'the Markdown under the blocked card').toEqual([['paths:c4-3850',
    'test [conveyor/tests/deps.test.sh:212](file:conveyor/tests/deps.test.sh) · log [c4-3850.test](file:c4-3850.test)']])
  // The row right after the blocked card's reason line is the one that holds that Markdown, and it is its only part.
  const reason = rows.findIndex(b => /#3850/.test(b.text) && /review 3 was NO-GO/.test(b.text))
  expect([reason >= 0, kids(rows[reason + 1] ?? {}).map(c => [c.type, c.props?.key])], 'the row under the blocked card\'s reason line')
    .toEqual([true, [['Markdown', 'paths:c4-3850']]])
  await pressLink($, w, 'file:c4-3850.test')
  expect(linkRuns(w), 'the copy asked of the fetch, then the opener').toEqual([['file', 'bookstore', 'c4-3850', 'log', 'c4-3850.test'], ['xdg-open', LINK_COPY]])
  expect(await drawWide($)).not.toContain('units: could not')
})

// Bug it catches: a copy that failed still opened a file (a stale copy, or the build machine's path), or failed with
// no word of why, so a press seemed to do nothing, or drew its reason away from the links pressed (above them, or
// under another card).
test('a copy that fails draws the could-not-copy line under the links and opens nothing', async ($, on) => {
  const w = linkWorld(on, { rc: 255, err: 'buildbox did not answer' })
  await start($, 'main')
  await w.clock.settle()
  await pressLink($, w, 'file:conveyor/tests/deps.test.sh')
  expect(linkRuns(w), 'the copy asked, and no opener').toEqual([['file', 'bookstore', 'c4-3850', 'test', 'conveyor/tests/deps.test.sh']])
  const want = 'units: could not copy conveyor/tests/deps.test.sh from buildbox: buildbox did not answer'
  const got = await aroundLinks($)
  expect([got.found, got.above.includes('units: could not'), got.under.slice(0, want.length)], 'the links row, the line above or on it, and the rows right under it')
    .toEqual([true, false, want])
})

// Bug it catches: a card of a live feed read at another machine and main (owner@oven, /r/other) had its file asked of
// the host file's machine and main (buildbox, another card's file); the fetch is told where the card was read, and
// refuses when the host file reads that record elsewhere (units-fetch-file.test.sh).
test('a press on a link of a live feed card asks the fetch for the file where the feed read that card', async ($, on) => {
  const base = JSON.parse(feed(LINK_SNAP))
  const oven = { ...base, host: 'oven', ssh: 'owner@oven', records: [{ ...base.records[0], main: '/r/other' }] }
  const w = linkWorld(on, { rc: 1, err: 'the card was read at owner@oven in /r/other' }, { [FEED]: JSON.stringify(oven) })
  await start($, 'main')
  await w.clock.settle()
  await pressLink($, w, 'file:c4-3850.test')
  expect(linkRuns(w), 'the copy asked with the feed card\'s machine and main, and no opener')
    .toEqual([['file', 'bookstore', 'c4-3850', 'log', 'c4-3850.test', 'owner@oven', '/r/other']])
  const want = 'units: could not copy c4-3850.test from oven: the card was read at owner@oven in /r/other'
  const got = await aroundLinks($)
  expect([got.found, got.above.includes('units: could not'), got.under.slice(0, want.length)], 'the links row, the line above or on it, and the rows right under it')
    .toEqual([true, false, want])
})

// Follow-up of #2880's review (F2). Bug it catches: the pane saved the window's offset, which counts screen rows, and
// asked for the Box of that index. At 24 columns the blocked card's paths, one Markdown run, wrap over 3 screen rows
// (`test conveyor/tests/deps`, `.test.sh:212 · log`, `c4-3850.test`), so with the window's top on the second Box
// under them (screen row at + 4, at being the paths' Box) Board reopened at p<at + 4>, 2 Boxes too far down.
// The 24-column way back to Board (boardAgain) in the blocked card's world with env, the window's top `below` screen
// rows under the top of the paths' Box (at): the paths' Box, the Board rows, its Markdown text and the move asked for
// on the switch back to Board.
const reopenUnderPaths = async ($: any, on: On, env: Record<string, string>, below: number) => {
  const log = logLines(on)
  const w = linkWorld(on, { out: LINK_COPY }, {}, env)
  await start($, 'main')
  await w.clock.settle()
  let at = -1
  let md = ''
  const { board, logs } = await boardAgain($, log, { ...PANE, bodyColumns: 24 }, rows => {
    at = rows.findIndex(b => kids(b).some(c => c.type === 'Markdown' && c.props?.key === 'paths:c4-3850'))
    md = String(kids(rows[at]!).find(c => c.type === 'Markdown')?.props?.text ?? '')
    return at + below
  })
  expect([at >= 0, board.length > at + below], `the paths' Box, and Board rows under it to scroll to: ${at} of ${board.length}`).toEqual([true, true])
  return { at, md, move: logs[1]?.replace(/\): .*/, ')') }
}
test('at 24 columns Board reopens at the Box at the window\'s top under a blocked card\'s wrapped paths', async ($, on) => {
  const { at, move } = await reopenUnderPaths($, on, {}, 4)
  expect(move, 'the move asked for on the switch back to Board').toBe(`units: the board tab did not move to its place ({"to":{"key":"p${at + 2}"},"block":"start"})`)
})
// Bug it catches: with the window's top on the paths' second screen row, inside their one Box, Board reopened at the
// paths' Box (p<at>, block start), its first row at the top. Claude Code moves only to a key's first or last row, so
// the pane asks for the Box whose last row is the window's last: the 5 rows from at + 1 end on row at + 5, the one
// row of p<at + 3> (the paths take rows at to at + 2, and each Box under them one row).
test('at 24 columns Board reopens with the same row at the top when that row is inside a blocked card\'s wrapped paths', async ($, on) => {
  const { at, move } = await reopenUnderPaths($, on, {}, 1)
  expect(move, 'the move asked for on the switch back to Board').toBe(`units: the board tab did not move to its place ({"to":{"key":"p${at + 3}"},"block":"end"})`)
})
// The same with hyperlinks off (the owner's choice for F2: FORCE_HYPERLINK=0 counts each link's URL). Bug it catches:
// the rows were counted from the labels alone (3), but Claude Code draws each link as its label, a space and its URL,
// and the paths take 5 screen rows: `test conveyor/tests/deps`, `.test.sh:212 file:convey`,
// `or/tests/deps.test.sh ·`, `log c4-3850.test`, `file:c4-3850.test`. With the window's top on the second Box under
// them (screen row at + 6) Board reopened at p<at + 4>, 2 Boxes too far down.
test('at 24 columns with hyperlinks off Board reopens at the Box at the window\'s top under the paths and their URLs', async ($, on) => {
  const { at, md, move } = await reopenUnderPaths($, on, { FORCE_HYPERLINK: '0' }, 6)
  expect(md, 'the paths\' Markdown, whose URLs the rows count').toBe('test [conveyor/tests/deps.test.sh:212](file:conveyor/tests/deps.test.sh) · log [c4-3850.test](file:c4-3850.test)')
  expect(move, 'the move asked for on the switch back to Board').toBe(`units: the board tab did not move to its place ({"to":{"key":"p${at + 2}"},"block":"start"})`)
})
