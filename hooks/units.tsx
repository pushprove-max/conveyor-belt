// SPDX-License-Identifier: Apache-2.0
import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'
import { refresh as refreshAutoBand } from './auto'
import { hasActiveGithubRun, hasExpiredGithubRun } from './sources'
import { UNREAD_TABS, actionsEl, fetchCaps, menuEl, namedChords, namedErrors, namedKey, needsEl, noTabs, tabKeys, tabsRow } from './units-actions'
import type { Load, Tab } from './units-actions'
import { boardOf, boardOfFeed, confirmedAt, foremanOf, noteLines, OLD_MAP_FETCH, paneParts, parseFetch, parseLimit, parseStream, rowAt, seatFromGit, seenOf, tableText, toasts, undatedMap } from './sources'
import { clockOf, onDesktop, setClock } from './elements'
import type { Line } from './elements'
import type { Beats, Feed, Fetched, OwnAt, Research, Seen, State } from './sources'

// Conveyor's board: what needs you, the cards on the belt, the queue, what landed today and the two lanes, as
// `/pulse` and a side pane; with the pane on, a toast for a card that newly needs you or lands. One fetch a minute
// reads it all, and the dashboard collector's live feed, when it is fresh, gives the board as it changes; with no
// feed, a short check every few seconds starts the fetch as soon as a record changes. The pane's Actions tab sends the
// actions pressed there (units-actions.tsx); the mod writes no file: its only state is atoms (what the views draw).
const state = atom({ plugin: 'conveyor-belt', key: 'state' } as const, null)
// The belt mark's turn: only the motion clock writes it, never the poll, so a poll keeps the turn.
const frame = atom({ plugin: 'conveyor-belt', key: 'frame' } as const, 0)
// The pane's Machine details: opened and closed by its Button (a click, or `m` while the pane has the focus).
const details = atom({ plugin: 'conveyor-belt', key: 'details' } as const, false)
// The pane's tab (Tab, hooks/units-actions.tsx): picked by a click or 1 to 5; 'board' at each session start, never saved.
const tab = atom({ plugin: 'conveyor-belt', key: 'tab' } as const, 'board' as Tab)
// The time the views count from while the board stands still: the second's clock writes it alone, so a running
// step's seconds count on with no new state or toast check. A newer state's own `now` wins.
const clockNow = atom({ plugin: 'conveyor-belt', key: 'now' } as const, 0)
const drawnAt = async ($: EngineInterface, s: State): Promise<State> => {
  // The engine's clock at the draw: a snapshot's age note counts to it, not to the time of the last fetch.
  const n = Math.max(await read($, clockNow), await $.clock.now().catch(() => 0))
  const beats = lastFeed?.host === s.host ? lastFeed.beats : undefined
  if (beats && s.snap?.kept) {
    const kept = s.snap.kept.map(k => ({ ...k, at: confirmedAt(k.at, k.why, beats[k.repo]) }))
    return { ...s, now: Math.max(n, s.now), snap: { ...s.snap, kept } }
  }
  return n > s.now ? { ...s, now: n } : s
}

type Views = 'pane'

const POLL_MS = 60_000
// The Board's live feed: its units-feed.json (its stream.json with each snapshot cut to what this pane draws) is
// looked at once a second and read when it changed. It is rewritten at least every 10 s while the Board runs; one
// older than STREAM_FRESH is no feed.
const STREAM_MS = 1000
const STREAM_FRESH = 30_000
// With no live feed running, the fetch's short check (`stamp`) runs this often, and a record it sees change is fetched
// at once, its snapshot built fresh; the minute's fetch runs either way.
const CHECK_MS = 5000
// A Board file over MAX_DATA is not read, and a line names its size and the cap: never a blank board. 4 MiB is
// the engine's own cap on a file read and on a command's output: a larger file is refused, larger output cut.
const MAX_DATA = 4 * 1024 * 1024
const mb = (n: number) => `${(n / 1e6).toFixed(1)} MB`
const overCap = (what: string, size: number, then: string) => `units: ${what} is ${mb(size)}, over the ${mb(MAX_DATA)} cap; ${then}`
const CUT = `the fetch printed over the ${mb(MAX_DATA)} cap and was cut short`
const PANE = 'units'
const WAITING = 'pulse: reading the Conveyor snapshot'
// The terminal pane's line under its scroll body.
const SCROLL_FOOT = 'PgUp PgDn scroll · the tab keeps its place when you go to Actions and back'

// The one fetch, hooks/units-fetch.sh, run in the main checkout: the lines sources.ts parseFetch reads (the lanes of
// this checkout's record of the host file, and the snapshot of every record the host file names). Its argument
// `feed` (the Board's live feed is fresh) leaves the snapshot out: the board is the feed's, and the fetch reads only
// what the feed lacks.
const FETCH = 'hooks/units-fetch.sh'

// The fetch from the install of the project's engine, found as shim.sh finds it: the commit the pack pins, else, for
// a pack that follows the plugin's main, the commit this machine took (the main checkout's .git/conveyor-engine.json),
// in <XDG_DATA_HOME, else ~/.local/share>/conveyor/versions/<commit>. That engine wrote the records the fetch reads,
// so an older plugin copy's fetch never misreads them (issue 383: its waiter.pid). Until the project has an install
// (no commit, or no fetch in its folder), the plugin's own fetch.
const fetchPath = async ($: EngineInterface, main: string): Promise<string> => {
  const own = `${$.plugin.root}/${FETCH}`
  const json = async (file: string) => { try { return JSON.parse((await $.fs.read(file)) as string) } catch { return null } }
  const plugin = (await json(`${main}/.conveyor/project.json`))?.plugin
  const commit = plugin?.commit || (plugin?.follow ? (await json(`${main}/.git/conveyor-engine.json`))?.commit : '')
  // Only a full commit id names a version folder: anything else could name a path outside versions/.
  if (typeof commit !== 'string' || !/^[0-9a-f]{40}$/.test(commit)) return own
  const home = (await $.env.get('HOME').catch(() => undefined)) || ''
  const data = (await $.env.get('XDG_DATA_HOME').catch(() => undefined)) || (home && `${home}/.local/share`)
  if (!data) return own
  const path = `${data}/conveyor/versions/${commit}/${FETCH}`
  return (await $.fs.stat(path).catch(() => undefined)) ? path : own
}
// A fetch of an older engine, with the feed, names the feed's record of this checkout by its path alone and no machine
// (a maprec line and no maphost line), and reads no map when that record's snapshot has one, of whichever machine the
// feed is. The plugin's own fetch, in its map mode, gives the map's lines in place of the older fetch's, whether or
// not the older fetch printed a testmap line: the record and the machine the map is read at (so a stream that comes
// back between polls has its map taken), and the map itself, which it reads even when the feed carries it, as the
// older fetch names no machine its own map was read on (the host file can change between the two fetches). When it
// does not answer, or answers with no map (map mode prints its paths line alone when the build machine cannot be
// reached), the older fetch's maprec and maphost (null) stay (sources.ts boardOfFeed then shows no feed map, with
// OLD_MAP_FETCH), while its unattributed testMap is dropped so a down feed never shows another machine's map.
// A fetch that names the machine but is older than the clocked test also skips its read for a build machine's feed
// whose map boardOfFeed does not date after an earlier read (sources.ts undatedMap): map mode reads that map too, else
// the earlier read's map would stay on every poll.
const mapOfOwn = async ($: EngineInterface, cwd: string, f: Fetched) => {
  const r = await $.process.run(['bash', `${$.plugin.root}/${FETCH}`, 'map', `${feedDir}/units-feed.json`], { cwd, timeoutMs: 45_000 }).catch(() => undefined)
  const m = r && r.exitCode === 0 ? parseFetch(r.stdout) : null
  if (m && (m.mapRec || m.testMap)) Object.assign(f, { mapRec: m.mapRec, mapHost: m.mapHost, testMap: m.testMap })
  else if (f.mapHost === null) f.testMap = null
}

// The Board's folder, named by the shared hooks/units-feed-dir.sh helper (also invoked by desktop/units-mcp/server.py
// and conveyor/guards/lib/board-open.sh). Prints the folder; exits 4 when it cannot be named.
const FEED_DIR_SCRIPT = 'hooks/units-feed-dir.sh'
// The Board's address that this machine's browser opens, from board_url in conveyor/guards/lib/board-open.sh, the one
// place that builds it (the session's port, else the Board's default port). Named once a begin, as the session's
// environment does not change; a run that fails, or prints anything but one such address, leaves it '' and the next
// poll asks again.
const BOARD_URL = String.raw`. "$1" && board_url`
let boardUrl = ''
const nameBoardUrl = async ($: EngineInterface, cwd: string) => {
  if (boardUrl) return boardUrl
  const r = await $.process.run(['bash', '-c', BOARD_URL, 'board-url', `${$.plugin.root}/conveyor/guards/lib/board-open.sh`], { cwd, timeoutMs: 5000 }).catch(() => undefined)
  const u = r && r.exitCode === 0 ? r.stdout.trim() : ''
  boardUrl = /^https:\/\/localhost:[0-9]+\/$/.test(u) ? u : ''
  return boardUrl
}
const NO_FEED_DIR = "units: the live feed's folder was not found (no Board job here, or its state folder cannot be named); reading the host"

let main: string | undefined
const ctxOf = ($: EngineInterface) => ({ main: main ?? '', fetch: () => fetchPath($, main ?? '') }) // units-actions.tsx Ctx
let stopPoll: { cancel: () => void } | undefined
let feedClock: { cancel: () => void } | undefined
let checkClock: { cancel: () => void } | undefined
let spin: { cancel: () => void } | undefined
let motion = false
let seatName: 'main' | 'worker' = 'worker'
let overrides: Partial<Record<Views, boolean>> = {}
let paneUp = false
let prevSeen: Seen | null = null
// Each tab's own scroll place in the terminal pane: the line (keyed Box) at the window's top. Claude Code keeps one offset for the
// pane's one scroll Box, so a tab switch saves the row of the tab it leaves and asks for the place of the tab it opens
// (pick, in the Pane's ui.render).
let tabAt: Partial<Record<Tab, number>> = {}
// The Needs you tab's place: the card at the window's top (its Box, card:<card>, needsEl), null for the tab's top.
let needAt: string | null = null
let option: Record<Views, string> = { pane: 'auto' }

const wanted = (v: Views) => overrides[v] ?? (option[v] === 'on' ? true : option[v] === 'off' ? false : seatName !== 'worker')
const anyWanted = () => wanted('pane')

// The Research lane's run: the newest write to a Claude session log of its worktree (Claude Code keeps a worktree's
// sessions in <CLAUDE_CONFIG_DIR, else ~/.claude>/projects/<its path, every other character a dash, cut past 200
// characters to those and a dash and a hash>, as conveyor/foreman/foreman.sh launch reads it).
const readResearch = async ($: EngineInterface, wt: string, home: string): Promise<Research> => {
  if (!wt || !(await $.fs.stat(`${wt}/.git`).catch(() => undefined))) return { state: 'none' }
  const projects = `${(await $.env.get('CLAUDE_CONFIG_DIR').catch(() => undefined)) || `${home}/.claude`}/projects`
  const enc = wt.replace(/[^A-Za-z0-9]/g, '-')
  const dirs = enc.length <= 200 ? [enc]
    : (await $.fs.list(projects).catch(() => [])).filter(e => e.kind === 'dir' && e.name.startsWith(`${enc.slice(0, 200)}-`)).map(e => e.name)
  const logs = (await Promise.all(dirs.map(d => $.fs.list(`${projects}/${d}`).catch(() => [])))).flat()
  const times = logs.filter(e => e.name.endsWith('.jsonl')).map(e => e.mtimeMs)
  return { state: 'ok', lastAt: times.length ? Math.max(...times) : null }
}

const NO_LIMIT = { limit: null, over: null }
// The limit file's write time and the limit read from it: the file is read again only once that time changes.
let limitRead: { file: string; at: number; limit: State['limit'] } | null = null
// The Board's limit file holds the usage limit and its projection at the reset (parseLimit reads both: the projection
// goes on the METRICS projection line), a few hundred bytes; a larger one is not the Board's and is not read.
const MAX_LIMIT = 16 * 1024
const NO_LIMIT_FILE = "units: the Board's folder has data.js but no limit.json (the Board runs an older engine); the usage limit is not read"
// The usage limit is the account's, kept by the Board in limit.json beside its data file; none there reads "not read".
// data.js is never read: it grows with the projects and their tests, past any cap. over: the line that says why the
// limit file was not read: too big, or missing from a folder an older Board writes (data.js there, only looked at).
const readLimit = async ($: EngineInterface): Promise<{ limit: State['limit']; over: string | null }> => {
  if (!feedDir) return NO_LIMIT
  const file = `${feedDir}/limit.json`
  const st = await $.fs.stat(file).catch(() => undefined)
  if (!st) return (await $.fs.stat(`${feedDir}/data.js`).catch(() => undefined)) ? { limit: null, over: NO_LIMIT_FILE } : NO_LIMIT
  if (st.size > MAX_LIMIT) return { limit: null, over: `units: the Board's limit file (limit.json) is ${st.size} bytes, over the ${MAX_LIMIT} byte cap; the usage limit is not read` }
  if (limitRead?.file !== file || limitRead.at !== st.mtimeMs) limitRead = { file, at: st.mtimeMs, limit: parseLimit((await $.fs.read(file)) as string) }
  return { limit: limitRead.limit, over: null }
}
// The Board's Time setting, as its page last sent it: on a change, or on opening only once per browser, only when not
// the default and only when the Board keeps none yet (app.js TIME_SENT_KEY) (dashboard_server.py's POST /time writes
// time.json in the Board's folder). It wins over the plugin's `time` option, which stands where the Board here has
// sent none: else 24-hour on the Board left the pane writing AM and PM.
let optionTime: unknown
const readTime = async ($: EngineInterface) => {
  const file = feedDir && `${feedDir}/time.json`
  const st = file ? await $.fs.stat(file).catch(() => undefined) : undefined
  let t: unknown
  if (file && st && st.size <= 1024) t = await $.fs.read(file).then(s => JSON.parse(s as string)?.time, () => undefined).catch(() => undefined)
  setClock(t === '12-hour' || t === '24-hour' ? t : optionTime)
}
// The limit file's not-read line (dataOver) as the limit was last read: a feed board laid over the state keeps it, as it keeps
// the limit. A board with no snapshot is drawn as its note alone, so the
// line leads the note too.
let dataOver: string | null = null
// testMap: the feed's board carries the test map when the fetch named its record (mapRec, boardOfFeed) and the feed is
// of the machine the fetch's maphost line names; a host's board, and a feed's with no mapRec, of another machine or
// with its stream down, the record rebuilding or its snapshot older than the fetch's map (mapAt), has none: the fetch's testmap line gives it then, and a feed's
// board laid over the state keeps it. A feed's board with OLD_MAP_FETCH has a null one: laid over the state, it clears
// the map, as the note says it is not shown.
type Board = Pick<State, 'snap' | 'note' | 'notes' | 'host'> & Partial<Pick<State, 'testMap'>>
const withDataOver = (b: Board): Board => {
  const over = dataOver
  if (!over) return b
  return {
    ...b,
    notes: b.notes.includes(over) ? b.notes : [over, ...b.notes],
    note: b.snap || b.note.includes(over) ? b.note : [over, b.note].join('; '),
  }
}

// The Board's live feed, when its file was written in the last STREAM_FRESH: the board from it, and the file's write
// time. null otherwise, and while no feed folder is named; { over }, the line that says so, when a fresh one is too big
// to read.
let feedDir: string | undefined
// The write time of the feed file whose board the views were last given: set only once that board is published, so a
// feed read by a poll still waiting on its fetch is not taken for one already drawn.
let feedAt = -1
// The feed text that board came from, its heartbeat left out (feedText): set with feedAt, so a rewrite that only beat
// is not drawn again.
let feedKey: string | null = null
// Project beats date the rows at draw time. Only a down stream needs heardAt in its key for its note.
const feedText = (text: string) => {
  try {
    const j = JSON.parse(text)
    const beats: Beats | undefined = j?.stream?.beats
    if (beats) delete j.stream.beats
    if (j?.stream?.live === true) j.stream.heardAt = null
    return { key: JSON.stringify(j), beats }
  } catch {
    return { key: text, beats: undefined }
  }
}
// The session's own project, as the last fetch named it (the host file's record whose main is this checkout, else, with
// a build machine, the record named as its folder; units-fetch.sh): its cards
// carry no project name, in the feed's board as in the host's. Empty until a fetch names one. ownAt: the machine and
// main the fetch's ownat line names, where a feed's board takes own (boardOfFeed); null with no such line.
let own = ''
let ownAt: OwnAt | null = null
// The main checkout of the feed record whose snapshot carries this checkout's test map, as the last fetch named it (its
// maprec line): this checkout, or on a build machine the main of the record named as this checkout's folder. Empty
// until a fetch names one. mapHost: the machine the fetch's maphost line names (the ssh target it reads the map at,
// empty for this machine), whose feed alone carries the map; null with no such line.
let mapRec = ''
let mapHost: string | null = null
// When the last fetch that printed its own testmap line began, and that map (null: none did): a feed record's snapshot
// that began before it has an older map (sources.ts boardOfFeed). A later fetch on the feed that prints none (it read
// the map in that same older snapshot, its skip test) keeps both, for the same record (mapRec, mapHost): the map
// shown stays the fetched one until a newer feed provides a map, which clears both so a later failed fetch cannot bring
// back the older fetched map.
let mapAt: number | null = null
let mapGot: Fetched['testMap'] = null
// The last board built from the feed, with its text, the own, ownAt, mapRec, mapHost and mapAt it was built for and the Time it wrote its notes' times
// in (clockOf(0), "12:00 AM" or "00:00"): the same text is not parsed into cards again under the same Time. null: the
// text is not a feed.
let feedBuilt: { key: string; feed: Feed; own: string; ownAt: OwnAt | null; mapRec: string; mapHost: string | null; mapAt: number | null; clock: string; board: Board } | null = null
const feedBoardOf = (key: string): Board | null => {
  const clock = clockOf(0)
  if (feedBuilt?.key !== key || feedBuilt.own !== own || feedBuilt.ownAt !== ownAt || feedBuilt.mapRec !== mapRec || feedBuilt.mapHost !== mapHost || feedBuilt.mapAt !== mapAt || feedBuilt.clock !== clock) {
    const f = parseStream(key)
    if (!f) return null
    feedBuilt = { key, feed: f, own, ownAt, mapRec, mapHost, mapAt, clock, board: boardOfFeed(f, own, mapRec, mapHost, ownAt, mapAt) }
  }
  return feedBuilt.board
}
// Checks can reuse the last read even if the stream was down and we kept the host's rows.
let lastFeed: { at: number; key: string; live: boolean; host: string; beats?: Beats } | null = null
let readingHost = false
const readFeed = async ($: EngineInterface, check = false) => {
  if (!feedDir) return null
  const file = `${feedDir}/units-feed.json`
  const st = await $.fs.stat(file).catch(() => undefined)
  if (!st || (await $.clock.now()) - st.mtimeMs > STREAM_FRESH) return null
  if (st.size > MAX_DATA) return { over: overCap("the Board's live feed (units-feed.json)", st.size, 'it is not read, reading the host') }
  const { key, beats } = check && lastFeed?.at === st.mtimeMs ? lastFeed : feedText((await $.fs.read(file)) as string)
  const board = feedBoardOf(key)
  if (!board || !feedBuilt) return null
  lastFeed = { at: st.mtimeMs, key, live: feedBuilt.feed.live, host: feedBuilt.feed.host, beats }
  return { ...lastFeed, board, feed: feedBuilt.feed }
}

// feedDir from FEED_DIR_SCRIPT: a run that fails, or prints anything but one absolute path, leaves it unnamed. One run
// at a time: begin starts it without waiting, and the first poll waits on that same run.
let naming: Promise<void> | undefined
const nameFeedDir = ($: EngineInterface, cwd: string) => (naming ??= (async () => {
  const r = await $.process.run(['bash', `${$.plugin.root}/${FEED_DIR_SCRIPT}`], { cwd, timeoutMs: 5000 }).catch(() => undefined)
  const d = r && r.exitCode === 0 ? r.stdout.trim() : ''
  feedDir = d.startsWith('/') && !d.includes('\n') ? d : undefined
})().finally(() => { naming = undefined }))

// One poll. Whatever fails, the views get a state: a fetch that cannot run is the one "cannot be read" line. With the
// live feed fresh, the board is the feed's and the fetch asks the host for no snapshot. The test map is the feed's
// too, and not asked, when the fetch, which reads the same feed file, finds the feed is of the machine it reads the map
// at (the same ssh target, or one machine with none) and its record of this checkout is there with the stream live; else (the feed is of another
// machine, its stream is down, or no feed record is this checkout) it reads the map as with no feed. fedAt: the feed file's write time when the board is the feed's. A feed folder not yet named is asked for
// again; while it is unnamed the board is the host's, with a note that says so.
// The Foreman's folder as the last fetch named it, and the write times of its role mark (session), waiter.pid,
// watchers.pid (written once the waiter started its watchers) and watchers.down (written when the waiter gives up on a
// watcher or leaves one out) as the last fetch or Foreman read left them: foremanTick reads the Foreman line again
// when any of these times changes.
let foremanDir = ''
let foremanSeen: string | null = null
const foremanKey = async ($: EngineInterface, dir: string) =>
  (await Promise.all(['session', 'waiter.pid', 'watchers.pid', 'watchers.down'].map(n => $.fs.stat(`${dir}/${n}`).then(st => String(st.mtimeMs), () => '')))).join(' ')
const collect = async ($: EngineInterface, cwd: string): Promise<{ st: State; fedAt: number | null; fedKey: string | null }> => {
  if (!feedDir) await nameFeedDir($, cwd)
  // Before the feed's board is built and the state is published: the notes and views write their times in the Board's
  // Time (the feed's down note and its snapshot's age too).
  await readTime($).catch(() => undefined)
  const got = await readFeed($).catch(() => null)
  // The records the short check saw change since the last fetch began, or a named key asked for (askedTick): their
  // snapshots are built fresh.
  const fresh = [...freshFor]
  freshFor.clear()
  // A down stream can supply the opening board. From the next poll on, read the host until the stream returns.
  // Ask the host even with a live feed when no view is wanted (the pane off) and fresh records are requested:
  // the ones a named key or the menu asked for (askedTick), and its snapshot can still be from before the last action
  // (a pause the feed has not published yet). No feed draw (feedTick) runs then to lay that older board over them.
  const opening = feedAt < 0 && !readingHost && !fresh.length
  const fed0 = got && 'board' in got && (opening || (got.live && (!fresh.length || anyWanted()))) ? got : null
  readingHost = !fed0
  const mode = fed0 ? ['feed', `${feedDir}/units-feed.json`] : fresh.length ? ['fresh', ...fresh] : []
  // The Foreman's files as they were before the fetch reads them: a change while it runs is read again next second.
  const dir0 = foremanDir
  const key0 = dir0 ? await foremanKey($, dir0) : null
  // With no feed, the checksums are taken as the opening fetch starts: a record that changes after it and before the
  // first check is then seen to have moved (the first check had nothing to compare with). Only from a fetch that reports
  // `stamp` in `capabilities`: an older one runs the whole snapshot for it, and the two would build every record's snapshot at once.
  const fetch = await fetchPath($, cwd)
  let taking: Promise<Map<string, string> | undefined> | null = null
  if (!fed0 && !stamps && !noStamp) {
    if (await knowsStamp($, fetch)) taking = readStamps($, cwd, fetch)
  }
  // When the fetch begins: a testmap line it prints is read after this (mapAt).
  const fetchAt = await $.clock.now()
  // The script gives the host 50 s; the engine's own 30 s default would cut a slow answer short.
  const [r, taken] = await Promise.all([
    $.process.run(['bash', fetch, ...mode], { cwd, timeoutMs: 75_000 }).catch(() => undefined),
    taking,
  ])
  if (taken) stamps ??= taken
  const f = r && r.exitCode === 0 ? parseFetch(r.stdout) : null
  if (f && fed0 && f.mapRec && (f.mapHost === null || (!f.testMap && mapAt !== null && undatedMap(fed0.feed, f.mapRec, f.mapHost)))) await mapOfOwn($, cwd, f)
  // The fetch read the feed file again for its testmap line (none when the feed it read carries the map): a feed
  // rewritten while it ran (a stream that came back with its map) is the one the board is built from, never the older
  // one read before it.
  const again = fed0 && f ? await readFeed($).catch(() => null) : null
  const fed = again && 'board' in again ? again : fed0
  // The stamps already hold the changed records' new checksums, so the next check would not see them move: a record
  // whose fresh snapshot did not come (the fetch failed, the host timed out, or the answer has no row for it or a null
  // one) is given back, to be built fresh by the next fetch.
  for (const k of fresh) if (!f?.host || f.host.rc !== 0 || !f.records.some(x => x.repo === k && !['', 'null'].includes(String(x.json).trim()))) freshFor.add(k)
  const now = await $.clock.now()
  if (f) {
    own = f.own
    // A new object only when the line changed: feedBoardOf compares it by reference.
    if (f.ownAt?.ssh !== ownAt?.ssh || f.ownAt?.main !== ownAt?.main) ownAt = f.ownAt
    if (f.testMap) [mapAt, mapGot] = [fetchAt, f.testMap]
    else if (!fed0 || f.mapRec !== mapRec || f.mapHost !== mapHost) [mapAt, mapGot] = [null, null]
    mapRec = f.mapRec
    mapHost = f.mapHost
    foremanDir = f.foremanDir
    // A folder not known before the fetch has no earlier look: the fetch may have read its role before a change, so the
    // next second reads the Foreman line once (null is never a write time).
    foremanSeen = foremanDir === dir0 ? key0 : null
  }
  // The fetch printed no testmap line for a feed it read that carried the map. A stream that went down before the
  // second read gives no map, so the first read's map, for the record this fetch named, is the one shown.
  const firstMap = fed0 && fed !== fed0 && f && !f.testMap ? (feedBoardOf(fed0.key)?.testMap ?? null) : null
  // The feed's board again for the own and mapRec this fetch named, which the feed was read before.
  // A failed host read must not erase the down stream's labelled rows. A pane-off key still needs a fresh answer.
  const kept = got && 'board' in got && !got.live && got.board.snap && anyWanted() ? got : null
  let board: Board = fed && f ? (feedBoardOf(fed.key) ?? fed.board) : boardOf(f, r?.isStdoutTruncated ? CUT : null, kept?.feed)
  if (!board.snap && kept) {
    const old = feedBoardOf(kept.key) ?? kept.board
    board = { ...old, notes: [...old.notes, board.note] }
  }
  // Once a newer feed supplies a map, clear the older cached fetch map so a later down-stream refresh with no testmap
  // line does not bring it back.
  if (f && !board.notes.includes(OLD_MAP_FETCH) && (board.testMap || firstMap)) [mapAt, mapGot] = [null, null]
  // Read whether or not the host answered: a failed fetch must not drop the limit file's not-read line.
  const lim = await readLimit($).catch(() => NO_LIMIT)
  dataOver = lim.over
  // Under the board; with no board, the one line every view draws says them first.
  const over = [got && 'over' in got ? got.over : null, lim.over].filter((x): x is string => !!x)
  const st: State = {
    now, ...board, session: own, notes: [...over, ...(feedDir ? [] : [NO_FEED_DIR]), ...board.notes],
    ...(board.snap || !over.length ? {} : { note: [...over, board.note].join('; ') }),
    limit: f ? lim.limit : null,
    fast: f ? f.fast : { state: 'unread' },
    research: f ? await readResearch($, f.research, f.home).catch((): Research => ({ state: 'none' })) : { state: 'none' },
    // The fetch reads the Foreman's folder; whether this session is the one it names is the session's own id.
    foreman: f ? foremanOf(f.foreman, await $.session.id().catch(() => '')) : null,
    pluginBugs: f ? f.pluginBugs : null,
    // The feed's board's map, when it gives one: the feed live, of the machine the fetch reads the map at, and its
    // record of this checkout carrying the map and not rebuilding. That feed was read after the fetch, so its map is
    // newer than a testmap line the fetch read while the stream was down. A board with no map (the host's, or a feed's
    // of another machine, whose stream is down, whose record is rebuilding on a kept snapshot or has a snapshot that
    // began before a fetch read its map (mapAt), or with no record of this checkout) leaves the fetch's: this one's, else
    // the one an earlier fetch read (mapGot). A board with OLD_MAP_FETCH shows no map, as its note says, not the fetch's.
    testMap: f && !board.notes.includes(OLD_MAP_FETCH) ? (board.testMap ?? f.testMap ?? firstMap ?? mapGot ?? null) : null,
    engine: f ? f.engine : null,
    boardUrl: await nameBoardUrl($, cwd),
  }
  return { st, fedAt: fed && f ? fed.at : null, fedKey: fed && f ? fed.key : null }
}

// Polls and /pulse calls run one after another: a slow fetch must not publish after a newer one. One that has not
// started yet stands for every call made meanwhile: it reads the board as it is when it starts.
let queue: Promise<unknown> = Promise.resolve()
let waiting: Promise<void> | undefined
// A poll is running (its fetch out): the short check waits for it (checkTick).
let polling = false
const tick = ($: EngineInterface): Promise<void> => {
  if (waiting) return waiting
  const run = queue.catch(() => undefined).then(async () => {
    waiting = undefined
    polling = true
    try {
      return await poll($)
    } finally {
      polling = false
    }
  })
  waiting = run
  queue = run
  return run
}

// Once a second: a live feed file that changed since it was last read gives the views its board at once, the lanes and
// the limit staying as the last poll read them. A second that finds no change reads nothing, and a rewrite whose text
// changed only in its heartbeat writes no state. It does not wait for a
// poll: a fetch can take 75 s, and a stream that comes back during one is drawn within the second.
let feedBusy = false
let feedSeq = 0
// The newest board the feed gave, with its file's write time: set before that board is published, so a poll that
// publishes in between takes this board, never the older one the views still hold.
let feedBoard: { board: Board; at: number } | null = null
// A board with no testMap stays without one: laid over the state, it keeps the map the fetch gave.
const boardPart = (b: Board): Board => ({ snap: b.snap, note: b.note, notes: b.notes, host: b.host, ...('testMap' in b ? { testMap: b.testMap } : {}) })
const feedTick = ($: EngineInterface) => {
  if (feedBusy || !main || !anyWanted()) return
  feedBusy = true
  void (async () => {
    const drawn = (await read($, state)) as State | null
    const now0 = await $.clock.now()
    const advanceClock = async (onlyExpiry: boolean) => {
      if (!drawn?.snap) return
      const shownAt = Math.max(drawn.now, await read($, clockNow))
      if ((!onlyExpiry && drawn.snap.belt.some(b => b.live?.lastOutputAt != null))
        || hasActiveGithubRun(drawn.snap, now0)
        || hasExpiredGithubRun(drawn.snap, shownAt, now0)) {
        await update($, clockNow, () => now0)
      }
    }
    if (!feedDir) {
      await advanceClock(true)
      return
    }
    const st = await $.fs.stat(`${feedDir}/units-feed.json`).catch(() => undefined)
    // feedAt is the feed last published: one a poll read and has not drawn yet (its fetch still out) is drawn now.
    if (!st || now0 - st.mtimeMs > STREAM_FRESH) {
      // The feed has stopped (the collector ended, or lost its stream and its file went stale). A board the feed gave
      // is said to be old at once, and a poll reads the host itself, not waiting out the minute (an
      // unchanged feed file kept showing a board with no warning).
      if (feedAt >= 0 && drawn) {
        const age = st ? `${Math.round((now0 - st.mtimeMs) / 1000)} s old` : 'gone'
        feedAt = -1
        feedKey = null
        await publish($, cur => {
          const c = cur ?? drawn
          return { ...c, notes: [`units: the live feed has stopped (its file is ${age}); the board is as it last gave it, reading the host`, ...c.notes], now: now0 }
        })
        void tick($).catch(() => undefined)
        return
      }
      await advanceClock(true)
      return
    }
    const kept = readingHost && lastFeed?.at === st.mtimeMs && !lastFeed.live
    if (!kept && (st.mtimeMs !== feedAt || !drawn)) {
      // The Board's Time first: the feed's board writes its notes' times as it is built.
      await readTime($).catch(() => undefined)
      const got = await readFeed($, true)
      // A feed too big to read is never read: a poll reads the host and says why, at once when the views hold a
      // board this feed gave (feedAt then -1, so the next second starts no second poll).
      if (!got || !('board' in got)) {
        if (got && feedAt >= 0) {
          feedAt = -1
          feedKey = null
          void tick($).catch(() => undefined)
        }
        return
      }
      // A rewrite of a down stream carries old rows, even when it arrives during a host fetch.
      if (got.live || !readingHost) {
        readingHost = false
        if (!drawn || got.key !== feedKey) return await drawFeed($, got, drawn)
        feedAt = got.at
      }
    }
    // Nothing new in the feed, but a running step's "last output N s ago" counts on and finished GitHub runs expire.
    await advanceClock(false)
  })().catch(() => undefined).finally(() => { feedBusy = false })
}

// Also once a second: the Foreman's role mark, waiter.pid, watchers.pid and watchers.down are in the minute's fetch
// only, so a /clear (a new session in the mark) showed up to a minute late, a waiter's watchers, read before they
// started, showed as starting until the next fetch, and a watcher the waiter gave up on still listened. When the write time of any of them changed, the fetch's `foreman` mode
// reads the Foreman line alone and the Foreman row is drawn at once, the rest of the state as it is. A second with
// no change reads nothing. A read that fails leaves the row as it is for the minute's fetch.
let foremanBusy = false
const foremanTick = ($: EngineInterface) => {
  if (foremanBusy || !foremanDir || !main || !anyWanted()) return
  foremanBusy = true
  const cwd = main
  void (async () => {
    const key = await foremanKey($, foremanDir)
    if (key === foremanSeen) return
    foremanSeen = key
    const r = await $.process.run(['bash', await fetchPath($, cwd), 'foreman'], { cwd, timeoutMs: 15_000 }).catch(() => undefined)
    if (!r || r.exitCode !== 0) return
    const line = r.stdout.split('\n').find(l => l.startsWith('foreman\t'))
    const foreman = foremanOf(line ? line.split('\t').slice(1) : null, await $.session.id().catch(() => ''))
    await publish($, cur => (cur ? { ...cur, foreman } : (cur as unknown as State)))
  })().catch(() => undefined).finally(() => { foremanBusy = false })
}

// The feed's board, newer than the one the views hold, laid over the state.
const drawFeed = async ($: EngineInterface, got: { board: Board; at: number; key: string }, drawn: State | null) => {
  const fed = got.board
  if (fed.testMap) [mapAt, mapGot] = [null, null]
  // Before the session's first poll has answered there are no lanes yet: the board is drawn without waiting for them
  // (the poll's fetch can take 75 s), and the limit is this machine's file.
  const lim = drawn ? null : await readLimit($).catch(() => NO_LIMIT)
  if (lim) dataOver = lim.over
  const rest = lim && { limit: lim.limit, fast: { state: 'unread' }, research: { state: 'none' } }
  feedSeq++
  feedBoard = { board: boardPart(fed), at: got.at }
  const now = await $.clock.now()
  // Laid over the state as it is when written: the lanes and the limit a poll published meanwhile are kept.
  await publish($, cur => ({ ...(cur ?? drawn ?? rest), ...withDataOver(fed), now }) as State)
  feedAt = got.at
  feedKey = got.key
}

// Every CHECK_MS while no live feed runs (the feed is drawn within the second already): the fetch's `stamp`, one
// checksum a record (one command, over ssh with a build machine). A record whose checksum moved since the last check is
// fetched at once, fresh; a check that finds none moved fetches nothing. A fetch that prints no stamps (an install
// older than the check, which takes it for a whole fetch) stops the checks for this load: the minute's fetch stays. A
// fetch that reports no `stamp` capability (or cannot be probed) is never asked for `stamp`.
// No check runs while a poll is queued or running: there it would run beside that poll's fetch, and on such an older
// install both would build every record's snapshot at once.
let checkBusy = false
let noStamp = false
let stamps: Map<string, string> | null = null
const freshFor = new Set<string>()
// Whether the fetch reports the `stamp` capability (cached per (fetch path, mtimeMs) in fetchCaps).
// Fails closed to false when `capabilities` is missing, unreadable, or omits `stamp`.
const knowsStamp = async ($: EngineInterface, fetch: string): Promise<boolean> =>
  (await fetchCaps($, fetch)).has('stamp')
// The short check's checksums, a record each; undefined when it failed or printed no stamps (that stops the checks).
const readStamps = async ($: EngineInterface, cwd: string, fetch: string): Promise<Map<string, string> | undefined> => {
  const r = await $.process.run(['bash', fetch, 'stamp'], { cwd, timeoutMs: 15_000 }).catch(() => undefined)
  if (!r || r.exitCode !== 0) return undefined
  const lines = r.stdout.split('\n').filter(Boolean)
  if (!lines[0]?.startsWith('stamps\t')) { noStamp = true; return undefined }
  return new Map(lines.slice(1).map(l => [l.slice(0, l.indexOf('\t')), l.slice(l.indexOf('\t') + 1)] as const))
}
const checkTick = ($: EngineInterface) => {
  if (checkBusy || noStamp || waiting || polling || !main || !anyWanted()) return
  const cwd = main
  checkBusy = true
  void (async () => {
    // Only a live feed with a fresh board stands in for the check: the Board writes records null before it has a
    // snapshot (parseStream refuses it), and the host's records then move with no feed to show it.
    const fed = await readFeed($, true).catch(() => null)
    if (fed && 'board' in fed && fed.live && fed.board.snap) return
    const fetch = await fetchPath($, cwd)
    if (!stamps && !(await knowsStamp($, fetch))) return
    const now = await readStamps($, cwd, fetch)
    if (!now) return
    const was = stamps
    stamps = now
    const moved = was ? [...now].filter(([k, v]) => was.get(k) !== v).map(([k]) => k) : []
    for (const k of moved) freshFor.add(k)
    // A record given back by a fetch (collect) that the host file no longer names gets no row from any fetch: it is
    // dropped, not fetched again at each check.
    for (const k of freshFor) if (!now.has(k)) freshFor.delete(k)
    if (!moved.length) return
    void tick($).catch(() => undefined)
  })().catch(() => undefined).finally(() => { checkBusy = false })
}

// A board the feed gave while the fetch ran is newer than the fetch's: the poll then brings only the lanes and the
// limit, and the board is the feed's newest (feedBoard), whether or not the views hold it yet.
const poll = async ($: EngineInterface) => {
  if (!main) return
  const seq = feedSeq
  const { st, fedAt, fedKey } = await collect($, main)
  const fb = feedSeq === seq || !feedBoard || (fedAt !== null && fedAt >= feedBoard.at) ? null : feedBoard
  if (fb?.board.testMap) [mapAt, mapGot] = [null, null]
  await publish($, () => (fb ? { ...st, ...withDataOver(fb.board) } : st))
  if (!fb && fedAt !== null) {
    feedAt = fedAt
    feedKey = fedKey
    if (!feedBoard || fedAt >= feedBoard.at) feedBoard = { board: boardPart(st), at: fedAt }
  } else if (!fb) {
    // the board drawn is the host's own: no feed of it can go stale
    feedAt = -1
    feedKey = null
  }
}

// make: the state to publish, from the one the views hold as it is written.
const publish = async ($: EngineInterface, make: (cur: State | null) => State) => {
  let st = null as unknown as State
  await update($, state, cur => (st = make(cur as State | null)))
  if (st.snap) {
    const cur = seenOf(st.snap)
    if (wanted('pane')) for (const text of toasts(prevSeen, cur)) $.ui.toast(text)
    prevSeen = cur
  }
  // The motion clock runs only while `motion` is on and a card is on the belt; stopped, the mark stands still at once.
  const turning = motion && !!st.snap?.belt.length && wanted('pane')
  if (turning && !spin) spin = $.clock.every(1000, () => void turn($).catch(() => undefined))
  if (!turning && spin) {
    spin.cancel()
    spin = undefined
    await update($, frame, () => 0)
  }
}

const turn = async ($: EngineInterface) => update($, frame, f => (f + 1) % 4)

// `ask` is `/pulse pane on`: it opens again even when the pane is already up, since the session's own open may have been left unplaced.
// Returns the open's placement when it opened. paneOn: `/pulse pane on|off` and conveyor-belt:units.open (namedKey).
const setViews = async ($: EngineInterface, ask = false) => {
  const pane = wanted('pane')
  let placed: { isPlaced?: boolean; reason?: string } | undefined
  if (pane !== paneUp || (ask && pane)) {
    paneUp = pane
    if (pane) placed = await $.ui.open({ id: PANE, title: 'Conveyor' })
    else await $.ui.close({ id: PANE })
  }
  return placed
}
const paneOn = async ($: EngineInterface, on: boolean) => { overrides.pane = on; const placed = await setViews($, true); void tick($).catch(() => undefined); return placed }

// The session's start: find the checkout, register /pulse, open the pane and start the polls. Registers nothing outside
// a checkout with a Conveyor pack (.conveyor/project.json): the plugin applies to every project on the profile. A pull that changes the mod's
// files reloads it in a running session: register runs again with these variables fresh and no session.start may
// follow, so the first of session.start, a redraw or /pulse in a load begins it, once.
let begun: Promise<void> | undefined
const begin = async ($: EngineInterface) => {
  const root = await $.session.root()
  const git = await $.process.run(['git', '-C', root, 'rev-parse', '--path-format=absolute', '--git-dir', '--git-common-dir', '--show-toplevel'])
  const seat = git.exitCode === 0 ? seatFromGit(git.stdout) : null
  if (!seat || !(await $.fs.stat(`${seat.main}/.conveyor/project.json`).catch(() => undefined))) return
  seatName = seat.seat
  main = seat.main
  overrides = {}
  prevSeen = null
  paneUp = false
  await update($, state, () => null)
  await $.command.register({ name: 'pulse', description: "Show the Conveyor board with /pulse or set the side pane with /pulse pane on|off" })
  // The open here is unasked, so the host places it only on a wide terminal (a narrower one leaves it undrawn, with
  // the reason): the session is told why and that /pulse pane on, an asked open, places it at any width.
  const placed = await setViews($)
  if (placed && placed.isPlaced === false) $.ui.log(`pulse: the Conveyor pane is not drawn (${placed.reason ?? 'not placed'}); /pulse pane on tries again`)
  // Claude Code's timer is an object with cancel, not a function: calling it made every later begin throw.
  stopPoll?.cancel()
  spin?.cancel()
  spin = undefined
  // A session with the pane off (a card's own worktree) never fetches until /pulse, a named key or a row of the
  // right-click menu asks for the board there (loadOf). The first fetch
  // is not waited for: it asks another machine, and the session must not start late for it.
  stopPoll = $.clock.every(POLL_MS, () => { if (anyWanted()) void tick($).catch(() => undefined) })
  checkClock?.cancel()
  noStamp = false
  stamps = null
  freshFor.clear()
  checkClock = $.clock.every(CHECK_MS, () => checkTick($))
  feedClock?.cancel()
  feedClock = undefined
  feedAt = -1
  feedKey = null
  feedBoard = null
  lastFeed = null
  readingHost = false
  foremanDir = ''
  foremanSeen = null
  dataOver = null
  limitRead = null
  boardUrl = ''
  // Where the feed is, learnt here on this machine: waiting for the first fetch to say would leave the feed unread
  // for as long as the host takes to answer it. Not waited for either (the session would start up to 5 s late); the
  // first poll waits on the same run, and the second's check starts once it answers.
  const at = ++begins
  void nameFeedDir($, main)
    .then(() => { if (at === begins) feedClock = $.clock.every(STREAM_MS, () => { feedTick($); foremanTick($) }) })
    .catch(() => (at === begins ? failed($) : undefined))
  if (anyWanted()) void tick($).catch(() => undefined)
}
// Which begin is the load's latest: an older one's feed folder answering late starts no second clock.
let begins = 0
// A begin that fails is not kept: the first session.start, render or /pulse a minute or more later tries it again
// (not every redraw, each with a git call).
let retryAt = 0
const failed = async ($: EngineInterface) => {
  retryAt = (await $.clock.now().catch(() => 0)) + POLL_MS
  begun = undefined
}
const ensureBegun = ($: EngineInterface) => (begun ??= (async () => {
  if ((await $.clock.now()) < retryAt) begun = undefined
  else await begin($)
})().catch(() => failed($)))
// The fetch a named action or the right-click menu asks for. With the pane off no short check runs (checkTick), so no
// record is marked fresh and a plain fetch can print the kept snapshot, older than the record (a resume not yet built
// into it), and refuse an action now on the Actions tab: the own project's snapshot is then built fresh, after one
// plain fetch that names own when no fetch has yet. own is the name the last fetch gave: when this fetch names it anew
// (the host file renamed the record), the snapshot it built fresh was the old name's, so the new name is asked fresh.
const askedTick = async ($: EngineInterface) => {
  if (anyWanted()) return tick($)
  if (!own) await tick($)
  const asked = own
  if (asked) freshFor.add(asked)
  await tick($)
  if (asked && own && own !== asked) {
    freshFor.add(own)
    await tick($)
  }
}
// What the named actions and the right-click menu need of this load (units-actions.tsx Load); board: the one the pane draws, null before the first.
const loadOf = ($: EngineInterface): Load => ({ begin: async () => (await ensureBegun($), !!main), polled: anyWanted, fetch: () => askedTick($), open: () => paneOn($, true), board: () => read($, state).then(s => s && drawnAt($, s as State).then(d => (d.snap ? { snap: d.snap, now: d.now, ctx: ctxOf($) } : null))), readAt: async () => ((await read($, state)) as State | null)?.now ?? null })

export const register: Register = (on, options) => {
  option = { pane: String(options.pane ?? 'auto') }
  // A changed option reloads the plugin and runs register again, so `motion` is read once here.
  motion = options.motion === 'on'
  tabAt = {}
  needAt = null
  // Until a poll reads the Board's Time (readTime).
  optionTime = options.time
  setClock(options.time)

  // The plugin's one session.start hook (Claude Code refuses a second with no matcher, and session.start takes none):
  // the /pulse begin, which never rejects, then the /conveyor-belt:auto band's (auto.tsx).
  on('session.start', async ($, e, next) => {
    await ensureBegun($)
    await refreshAutoBand($)
    return next(e)
  }).catch(($, e, next) => next(e))

  // The engine ends a command.run hook at 10 s and the fetch can take 75 s: /pulse starts one and answers at
  // once from the state the views hold; the views fill when the fetch lands.
  on('command.run', { command: 'pulse' }, async ($, e, next) => {
    await ensureBegun($)
    if (!main) return next(e)
    const [which, flip] = e.args.trim().toLowerCase().split(/\s+/)
    if (which === 'pane') {
      const placed = await paneOn($, flip !== 'off')
      const notDrawn = placed && placed.isPlaced === false ? ` (not drawn: ${placed.reason ?? 'not placed'})` : ''
      return { text: `pulse pane: ${overrides.pane ? 'on' : 'off'} for this session${notDrawn}` }
    }
    // The pane is the one view: any other word (the old `band` and `status` too) is refused, not taken for /pulse.
    if (which) return { text: `pulse: no view "${which}". Use /pulse or /pulse pane on|off` }
    void tick($).catch(() => undefined)
    const s = (await read($, state)) as State | null
    return { text: s ? tableText(await drawnAt($, s), Math.max(40, Number(e.presentation?.columns) || 56)) : WAITING }
  }).catch(($, e, next) => next(e))
  tabKeys(on, PANE)
  for (const [key, n] of namedChords(options)) on('ui.key', { key }, async $ => namedKey($, n, loadOf($))).catch(($, e, next) => next(e))
  // The Desktop Code tab's right-click menu: its Conveyor group (menuEl), the pane on or off; e.requestId names the menu.
  on('ui.render', { component: 'ContextMenu' }, async ($, e, next) => (await ensureBegun($), main && (await menuEl($, $.ui.resolve(e), loadOf($), await nameBoardUrl($, main), e.requestId))) || next(e)).catch(($, e, next) => next(e))
  // /pulse draws nothing above the prompt. This render, run at each redraw, begins the load and tells a bad chord
  // setting once (namedErrors), so a reload with no session.start (an option changed in /config) does both too.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    void Promise.all([ensureBegun($), namedErrors($).catch(() => undefined)])
    return next(e)
  }).catch(($, e, next) => next(e))

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e, next) => {
    void ensureBegun($)
    const s = (await read($, state)) as State | null
    const { Box, Text, Button, Progress, Link, Image } = $.ui.resolve(e)
    // The pane's own width, with no upper or lower limit: the terminal gives it as `bodyColumns` (a dock can be as
    // narrow as 24 columns); a surface that leaves that out gives the pane's size as `viewport`. 56 only when neither
    // is given: a width wider than the dock's wraps every row.
    const w = Math.floor(Number(e.props.bodyColumns) || Number(e.viewport?.columns)) || 56
    if (!s?.snap && !s?.session) noTabs() // No tab row is drawn: the keys 1 to 5 go on.
    if (!s) return <Box flexDirection="column">{noteLines(WAITING, w, { d: true }).map((l, i) => <Box key={`w${i}`} flexDirection="row">{draw(Text, l, `w${i}`)}</Box>)}</Box>
    const f = await read($, frame)
    const open = (await read($, details)) === true
    const flip = () => { void update($, details, v => !v).catch(() => undefined) }
    const now = await drawnAt($, s)
    const { top, rest, belt, needs, landed } = paneParts(now, w, f, open)
    // On Desktop a run with a Desktop form takes it (onDesktop): a belt card's step line is one native bar.
    const desktop = e.surface === 'desktop'
    const lines = (ls: Line[], k: string) => ls.map((l, i) => <Box key={`${k}${i}`} flexDirection="row">{l.length ? draw(Text, desktop ? onDesktop(l) : l, `${k}${i}`, Button, flip, Progress, Link) : <Text> </Text>}</Box>)
    // With no snapshot, Board and Actions share the failure note and status lines. Actions adds the unread push block.
    // Until the session's project is known there are no tabs.
    const snap = now.snap, session = now.session ?? ''
    const picked = await read($, tab), terminal = e.surface === 'terminal'
    const cur = snap || (session && picked === 'actions') ? picked : 'board'
    // On the terminal a switch saves the row of the tab it leaves (tabAt) and asks for the place of the tab it opens.
    // Each tab but Actions and Needs you draws a keyed Box a line (`p<row>`, lines below): Claude Code moves to a key not drawn yet
    // after the tab's own layout, but clamps an offset to the layout on screen at the request (Actions, often 0).
    // The offset counts screen rows, one a line: rowAt finds the top line.
    // Needs you (needsEl) goes back to the card whose row was at the window's top (needAt), while the snapshot lists it.
    // Actions, and a tab with no saved row, open at the top; a saved row past the last goes to it.
    const at = Number(e.props.scroll?.offset) || 0
    const needsTab = snap && cur === 'needs' ? await needsEl($, { Box, Text, Button, Image }, now, snap, w, ctxOf($), needs.slice(0, 1), lines, now.boardUrl ?? '') : null
    const body: Record<Tab, Line[]> = { board: rest, actions: [], belt, needs: needsTab?.rows.lines ?? [], landed }
    const pick = (t: Tab) => {
      // With no snapshot, the keys of the tabs not drawn pick nothing, and the rows saved for the board's tabs stay.
      if (!snap && !UNREAD_TABS.includes(t)) return
      if (!terminal || !snap || t === cur) return void update($, tab, () => t).catch(() => undefined)
      tabAt[cur] = rowAt(body[cur], at)
      if (cur === 'needs') needAt = needsTab?.rows.cards[tabAt[cur] ?? 0] ?? null
      const row = Math.min(tabAt[t] ?? 0, body[t].length - 1)
      const card = t === 'needs' && needAt && snap?.needs.some(n => n.card === needAt) ? needAt : null
      const to = card ? { to: { key: `card:${card}` }, block: 'start' as const } : row > 0 ? { to: { key: `p${row}` }, block: 'start' as const } : { to: 'start' as const }
      // A move Claude Code refuses leaves the window where it was: the log names the move asked for, as asked.
      void update($, tab, () => t).then(() => $.ui.scroll({ in: PANE, ...to }))
        .catch(err => $.ui.log(`units: the ${t} tab did not move to its place (${JSON.stringify(to)}): ${err instanceof Error ? err.message : String(err)}`))
        .catch(() => undefined)
    }
    // The head and the tab row stay put; everything under them is one Box. On the terminal it scrolls (PgUp, PgDn), and
    // the line under it says so (with a snapshot: with none there is no such line); Desktop scrolls the whole pane, and
    // its Box takes no overflowY and has no such line.
    // Each tab draws into the same Box (one key, one place): the terminal allows one scroll Box in a pane.
    const scroll = terminal ? { overflowY: 'scroll' as const } : {}
    return (
      <Box flexDirection="column">
        {lines(top, 't')}
        {snap || session ? await tabsRow($, { Box, Text, Button }, snap, cur, w, pick, desktop) : null}
        <Box key="body" flexDirection="column" {...scroll}>
          {!snap && cur === 'actions' ? lines(rest, 'n') : null}
          {cur === 'actions' ? await actionsEl($, { Box, Text, Button }, snap, now.now, w, ctxOf($), now.boardUrl ?? '', session) : needsTab ? needsTab.el : lines(body[cur], 'p')}
        </Box>
        {terminal && snap ? <Box key="foot" flexDirection="column">{lines(noteLines(SCROLL_FOOT, w, { d: true }), 'f')}</Box> : null}
      </Box>
    )
  }).catch(($, e, next) => next(e))
}

// Each styled run is its own Text, so one line carries several colours. A run with an address (k) is a Button: the
// terminal draws its label as `[ label ]`, the run's own text. A run with Progress props (p) is a Progress: the
// terminal draws a spinner or a bar, Desktop its running mark or a native bar; a surface with no Progress gets its text.
export const draw = (Text: any, line: Line, key: string, Button?: any, press?: () => void, Progress?: any, Link?: any) => line.map((x, i) => (x.k && Button
  ? <Button key={x.k} label={x.t.replace(/^\[ | \]$/g, '')} hotkey="m" onPress={press} />
  : x.u && Link ? <Link key={`${key}-${i}`} href={x.u} />
  : x.p && Progress ? <Progress key={`${key}-${i}`} {...x.p} {...(x.c ? { color: x.c } : {})} />
  : <Text key={`${key}-${i}`} color={x.c} bold={x.b} dimColor={x.d} inverse={x.i}>{x.t}</Text>))
