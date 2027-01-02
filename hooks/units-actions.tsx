// SPDX-License-Identifier: Apache-2.0
import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'
import { CARD_KEYS, PUSH_TITLE, actionsOf, parseActions, parseFixes, unreadSections } from './actions'
import type { Act, Def, Fix, Row } from './actions'
import { C, cols, fitWidth, plain } from './elements'
import type { Line as Drawn } from './elements'
import { needLinesOf, noteLines } from './sources'
import type { Need, Snap, State } from './sources'
import type { PaneSaid } from '../types'
// The shared default two-click confirmation duration (ARM_MS): it sets DASH_SHARED on globalThis.
import '../.claude/dashboard/app-shared.js'

// The /pulse pane's five tabs, Board, Actions, On the belt, Needs you and Landed (hooks/units.tsx draws them under the
// count band and keeps the tab), the Actions tab's presses, the Needs you tab's cards (needsEl), and the named actions you
// bind your own keys to.
export type Tab = 'board' | 'actions' | 'belt' | 'needs' | 'landed'
// The tabs in their order: the keys 1 to 5 pick them.
export const TABS: Tab[] = ['board', 'actions', 'belt', 'needs', 'landed']
// The tabs drawn with no snapshot: the others are lists of cards, which did not read.
export const UNREAD_TABS: readonly Tab[] = ['board', 'actions']
// The other tabs of a tab row too wide for the pane (tabsEl): shown by a press on `+<n> more`, hidden by a second
// press or by a tab picked.
const moreOpen = atom({ plugin: 'conveyor-belt', key: 'tabsMore' } as const, false)
// armed: the two-press button pressed once, and when; said: each line's answer by its row's address (Sending… while
// the action is out, then the done text, with the Undo it offers, or `Not done: <the host's answer>`); undoRow: the row
// whose Undo the key u presses, the newest done line with one. An answer keeps its row's lead and section: a row the
// next snapshot no longer lists (a Queue or a Hold done, a card closed) is still drawn there with its answer and Undo.
// The shape is the state contract's (types/index.d.ts PaneSaid); its Undo is an Act, which keeps where it is sent (from).
type Said = Omit<PaneSaid, 'undo'> & { undo?: Act | null }
// The line an answer is for: its row's address, its lead, its section's title and whether its lead is alone (Row alone).
type Line = { addr: string; lead: string; section: string; alone?: boolean }
// n: each arm's number (arms: the last given), and spent: the number of the arm a second press last sent, so another
// named key's press that read that arm before it was sent (KeyAt) arms again and does not send it twice.
// armed.again: what the first press asked to confirm (Act again, which names Stop now's count). armed.from: the machine
// and checkout it was asked for (Act from).
type Presses = { armed: { addr: string; at: number; n?: number; again?: string; from?: Act['from'] } | null; said: Record<string, Said>; undoRow: string | null; arms?: number; spent?: number }
export const presses = atom({ plugin: 'conveyor-belt', key: 'presses' } as const, { armed: null, said: {}, undoRow: null } as Presses)
// Whether the arm is for this button as it is now: its address, the words it asked to confirm and where it is sent. A
// Stop now armed for 1 card is not armed once 2 are on the belt, and another project's push button is not once the board
// reads that project in another checkout: its next press asks again and sends nothing.
const armedOn = (armed: Presses['armed'], a: Act) => armed?.addr === a.addr && armed.again === a.again
  && armed.from?.ssh === a.from?.ssh && armed.from?.main === a.from?.main
// A first press of a two-press action is forgotten after ARM_MS, shared with the Board (.claude/dashboard/app-shared.js).
export const ARM_MS: number = (globalThis as unknown as { DASH_SHARED: { ARM_MS: number } }).DASH_SHARED.ARM_MS
// An action waits on the host as long as the Board's server gives it (units-fetch.sh act, control_timeout): 190 s at
// most for the actions of actions.json (approve and decline); this leaves it room to answer.
const ACT_MS = 210_000

// .claude/dashboard/actions.json, read once a load; a file that does not read or parse is read again at the next draw.
let defsRead: Promise<{ defs: Map<string, Def> } | { error: string }> | undefined
// (Each function here that takes $ is a declaration: the engine follows $ past an import into a declaration only.)
function defsOf($: EngineInterface) {
  return (defsRead ??= $.fs.read(`${$.plugin.root}/.claude/dashboard/actions.json`).then(
    t => parseActions(String(t)), () => ({ error: 'units: .claude/dashboard/actions.json cannot be read; the Actions tab offers no action' }))
    .then(r => { if ('error' in r) defsRead = undefined; return r }))
}
// FIXES of .claude/dashboard/parts/needs-actions.js (the Board's Fix), read the same way.
let fixesRead: Promise<{ fixes: Fix[] } | { error: string }> | undefined
function fixesOf($: EngineInterface) {
  return (fixesRead ??= $.fs.read(`${$.plugin.root}/.claude/dashboard/parts/needs-actions.js`).then(
    t => parseFixes(String(t)), () => ({ error: 'units: .claude/dashboard/parts/needs-actions.js cannot be read; the Actions tab offers no Fix' }))
    .then(r => { if ('error' in r) fixesRead = undefined; return r }))
}

// Capabilities printed by `units-fetch.sh capabilities`: one TSV line `capabilities\t<token>...`.
// Any other shape (older fetch output, multi-line output, malformed tokens) returns null so callers fail closed.
const CAPS_HEAD = 'capabilities\t'
const CAPS_TOKEN = /^[A-Za-z0-9._-]+$/
// Run `capabilities` with no host file, project file or Foreman folder so an older fetch (which treats an unknown mode
// as a full fetch) exits `nofile` right away instead of building snapshots or touching waiter.log.
const CAPS_PROBE = 'HOME=/dev/null XDG_CONFIG_HOME=/dev/null CONVEYOR_FOREMAN_DIR=/dev/null exec bash "$1" capabilities'
const CAPS_MS = 10_000
type Caps = ReadonlySet<string> & { why?: string }
const capsCache = new Map<string, Promise<Caps>>()

function parseCaps(stdout: string): ReadonlySet<string> | null {
  const lines = stdout.split(/\r?\n/).filter(Boolean)
  const line = lines[0]
  if (lines.length !== 1 || !line?.startsWith(CAPS_HEAD)) return null
  const rest = line.slice(CAPS_HEAD.length)
  if (!rest) return new Set()
  const tokens = rest.split('\t')
  if (tokens.some(t => !CAPS_TOKEN.test(t))) return null
  return new Set(tokens)
}

// Queries `bash <fetch> capabilities` and caches the result per (fetch path, mtimeMs) so polling stays cheap.
// An unreadable script, non-zero exit, timeout, or unrecognized output fails closed to an empty set.
export async function fetchCaps($: EngineInterface, fetch: string): Promise<Caps> {
  const failed = (why: string) => Object.assign(new Set<string>(), { why: `Cannot check ${fetch} capabilities (${why})` })
  const st = await $.fs.stat(fetch).catch(e => ({ why: String(e) }))
  if (st && 'why' in st) return failed(st.why)
  if (!st || !Number.isFinite(st.mtimeMs)) return failed('no file time')
  const key = `${fetch}\0${st.mtimeMs}`
  const hit = capsCache.get(key)
  if (hit) return hit
  const run = $.process.run(['bash', '-c', CAPS_PROBE, 'units-caps', fetch], { cwd: '/', timeoutMs: CAPS_MS }).then(
    r => {
      if (!r || r.exitCode !== 0) return failed(r ? r.stderr?.trim() || `exit ${r.exitCode}` : 'no answer')
      return typeof r.stdout === 'string' ? parseCaps(r.stdout) ?? new Set<string>() : failed('no output')
    },
    e => failed(String(e)),
  )
  capsCache.set(key, run)
  const caps: Caps = await run
  if (caps.why) capsCache.delete(key)
  return caps
}

// The press's command: the fetch script's act mode, in the main checkout. An install whose fetch reports no act
// capability (an engine older than it) is never run, and the line says why. The action of a live feed's card or of
// another project's push block (a.from) goes with --from, where its snapshot was read: the fetch sends it only when the
// host file reads that record there. One whose feed or fetch does not name that, or a fetch that reports no --from
// capability (it would send it where the host file points, another machine's card), is never sent.
const keptOf = (line: Line) => ({ lead: line.lead, section: line.section, ...(line.alone ? { alone: true } : {}) })
async function send($: EngineInterface, ctx: Ctx, a: Act, line: Line, undo: Act | null) {
  const row = line.addr, kept = keptOf(line)
  await update($, presses, p => ({ ...p, armed: null, said: { ...p.said, [row]: { text: 'Sending…', sending: true, ...kept } } }))
  const fetch = await ctx.fetch()
  const caps = await fetchCaps($, fetch)
  let said: Said
  if (caps.why) said = { text: `Not done: ${caps.why}. Try again.`, ...kept }
  else if (!caps.has('act')) said = { text: `Not done: ${fetch} has no act mode (the project's engine is older); use the Board`, ...kept }
  else if (a.from && (a.from.ssh === null || !a.from.main)) said = { text: 'Not done: the live feed or the project\'s engine (an older one) does not name the machine or checkout of this row; use the Board', ...kept }
  else if (a.from && !caps.has('--from')) said = { text: `Not done: ${fetch} cannot check where this row was read (the project's engine is older); use the Board`, ...kept }
  else {
    const at = a.from ? ['--from', a.from.ssh ?? '', a.from.main] : []
    const r = await $.process.run(['bash', fetch, 'act', ...at, a.repo, a.id, ...a.args], { cwd: ctx.main, timeoutMs: ACT_MS }).catch(() => undefined)
    const answer = (r ? (r.stderr || r.stdout).replace(/\s+/g, ' ').trim() : '') || (r ? `exit ${r.exitCode}` : 'the command did not run')
    said = r && r.exitCode === 0 ? { text: a.done, undo, ...kept } : { text: `Not done: ${answer}`, ...kept }
  }
  await update($, presses, p => ({ ...p, said: { ...p.said, [row]: said }, undoRow: said.undo ? row : p.undoRow === row ? null : p.undoRow }))
}

// The time of a named key's press and the armed button then, read before its press fetches the board (pressNamed).
type KeyAt = { at: number; armed: Presses['armed'] }
// One press of a button: a two-press action's first press arms it; a second within ARM_MS sends it. A one-press action
// is sent at once, and its done line offers its Undo (actions.json undo). A line whose action is out takes no press.
// key: a named key's press, whose ARM_MS counts from the key, not from the end of the fetch before this call; the
// first press's arm is stamped now, when its toast tells you to press again. A press sends only an arm whose words are
// the button's now (armedOn), so Stop now never requeues more cards than were confirmed. The arm is read and taken in one update,
// and an arm once sent (spent) sends no more: two presses that read the same arm send it once.
async function press($: EngineInterface, ctx: Ctx, a: Act, line: Line, def: Def, key?: KeyAt) {
  const now = await $.clock.now()
  // What the update's last run decided (update runs it again on a miss): nothing, arm number n, or send.
  const out: { go: 'none' | 'arm' | 'send'; n: number } = { go: 'none', n: 0 }
  await update($, presses, p => {
    out.go = 'none'
    if (p.said[line.addr]?.sending) return p
    const armed = key ? key.armed : p.armed, at = key ? key.at : now
    if (def.presses === 2 && !(armed && armedOn(armed, a) && at - armed.at <= ARM_MS && (armed.n === undefined || armed.n !== p.spent))) {
      out.go = 'arm'
      out.n = (p.arms ?? 0) + 1
      return { ...p, arms: out.n, armed: { addr: a.addr, at: now, n: out.n, again: a.again, from: a.from } }
    }
    out.go = 'send'
    return { ...p, armed: null, ...(def.presses === 2 && armed?.n !== undefined ? { spent: armed.n } : {}),
      said: { ...p.said, [line.addr]: { text: 'Sending…', sending: true, ...keptOf(line) } } }
  })
  const n = out.n
  if (out.go === 'arm') $.clock.after(ARM_MS, () => void update($, presses, q => (q.armed?.addr === a.addr && q.armed.n === n ? { ...q, armed: null } : q)).catch(() => undefined))
  if (out.go !== 'send') return
  const undo = def.presses === 1 && def.undo ? { ...a, addr: `undo:${a.addr}`, id: def.undo, label: 'Undo', again: '', done: 'Undone.' } : null
  await send($, ctx, a, line, undo)
}

// main: the session's main checkout; fetch: the fetch script's path (units.tsx fetchPath).
export type Ctx = { main: string; fetch: () => Promise<string> }
type El = any

// The five tabs: the one shown is a filled label, the others their Buttons (a click, or 1 to 5 while the pane has the
// focus); each is followed by its key in dim text, as an action's button. The On the belt tab's name counts the cards on
// the belt (`On the belt · 15`), the Needs you tab's the cards that need you, the Landed tab's the cards landed today.
// On one line, a space between them, when all fit the width. Else the line holds the tab shown and one Button
// `+<n> more` (on the line under it when the two do not fit), and a press on it shows the other tabs under it, a line
// each. A tab whose key does not fit beside it has its key on the line under it.
// more: whether the other tabs are shown (moreOpen), and how to show or hide them.
// desktop: the Desktop Code tab draws the tabs as a segmented row (segmentsEl). snap null: UNREAD_TABS only.
export const tabsEl = (ui: { Box: El; Text: El; Button: El }, snap: Snap | null, cur: Tab, w: number, pick: (t: Tab) => void,
  more: { open: boolean; set: (open: boolean) => void }, desktop = false) => {
  const { Box, Text, Button } = ui
  const names: Partial<Record<Tab, string>> = { board: 'Board', actions: 'Actions', ...(snap ? { belt: `On the belt · ${snap.belt.length}`,
    needs: `Needs you · ${snap.needs.length}`, landed: `Landed · ${snap.landedCount}` } : {}) }
  const tabs = (snap ? TABS : UNREAD_TABS).map((t): [Tab, string, string] => [t, names[t] ?? '', String(TABS.indexOf(t) + 1)])
  if (desktop) return segmentsEl(ui, tabs, cur, w, pick, more)
  // Each tab: the one shown ` label ` (2 columns more than its label), the other `[ label ]` (4 more), then a space and
  // its key; a space between two.
  const tabCols = (t: Tab, l: string) => cols(l) + (t === cur ? 2 : 4)
  const tabEl = ([t, label, key]: [Tab, string, string], gap: boolean, onPress: () => void) => {
    const beside = tabCols(t, label) + 2 <= w
    return (
      <Box key={`tabrow-${t}`} flexDirection={beside ? 'row' : 'column'}>
        {gap ? <Text key="gap"> </Text> : null}
        {t === cur
          ? <Text key="tab" bold inverse color={C.head}>{` ${label} `}</Text>
          : <Button key={`tab-${t}`} label={label} hotkey={key} onPress={onPress} />}
        {beside ? <Text key="sp"> </Text> : null}
        <Text key="key" dimColor>{key}</Text>
      </Box>
    )
  }
  if (tabs.reduce((x, [t, l]) => x + 1 + tabCols(t, l) + 2, -1) <= w) {
    return <Box key="tabs" flexDirection="row">{tabs.map((x, i) => tabEl(x, i > 0, () => pick(x[0])))}</Box>
  }
  const { shown, others, label } = folded(tabs, cur)
  const oneLine = shown.reduce((x, [t, l]) => x + tabCols(t, l) + 2 + 1, cols(label) + 4) <= w
  return (
    <Box key="tabs" flexDirection="column">
      <Box key="tabhead" flexDirection={oneLine ? 'row' : 'column'}>
        {shown.map(x => tabEl(x, false, () => undefined))}
        {oneLine ? <Text key="gap"> </Text> : null}
        <Button key="tab-more" label={label} onPress={() => more.set(!more.open)} />
      </Box>
      {more.open ? others.map(x => tabEl(x, false, () => pick(x[0]))) : null}
    </Box>
  )
}

// The tab row folded, on both surfaces: the tab shown, the other tabs, and the label of the Button that shows them.
const folded = (tabs: [Tab, string, string][], cur: Tab) => {
  const others = tabs.filter(x => x[0] !== cur)
  return { shown: tabs.filter(x => x[0] === cur), others, label: `+${others.length} more` }
}

// The tabs on the Desktop Code tab: a segmented row, every tab a Button side by side with no gap and no key text, the
// one shown `primary` and the others `secondary` (Desktop draws a Button natively, and no Text beside it). When they do
// not fit the width (each Button its label and 4 columns), the row holds the tab shown and `+<n> more` (the one under
// the other when the two do not fit), and a press on that shows the other tabs under it as a column, as on the terminal.
const segmentsEl = (ui: { Box: El; Button: El }, tabs: [Tab, string, string][], cur: Tab, w: number, pick: (t: Tab) => void,
  more: { open: boolean; set: (open: boolean) => void }) => {
  const { Box, Button } = ui
  const seg = ([t, label, key]: [Tab, string, string]) =>
    <Button key={`tab-${t}`} label={label} hotkey={key} variant={t === cur ? 'primary' : 'secondary'} onPress={() => pick(t)} />
  const width = (xs: [Tab, string, string][]) => xs.reduce((x, [, l]) => x + cols(l) + 4, 0)
  if (width(tabs) <= w) return <Box key="tabs" flexDirection="row">{tabs.map(seg)}</Box>
  const { shown, others, label } = folded(tabs, cur)
  const oneLine = width([...shown, [cur, label, '']]) <= w
  return (
    <Box key="tabs" flexDirection="column">
      <Box key="tabhead" flexDirection={oneLine ? 'row' : 'column'}>
        {shown.map(seg)}
        <Button key="tab-more" label={label} variant="secondary" onPress={() => more.set(!more.open)} />
      </Box>
      {more.open ? <Box key="tabmore" flexDirection="column">{others.map(seg)}</Box> : null}
    </Box>
  )
}

// The pick of the last tab row drawn (tabsRow), for the keys 1 to 5 (tabKeys); null until a tab row is drawn in this
// load, and again once the pane is drawn with no tab row (noTabs).
let lastPick: ((t: Tab) => void) | null = null
// The pane drawn with no tab row (no snapshot, and the session's project not known): the keys 1 to 5 go on until a tab
// row is drawn again.
export function noTabs() {
  lastPick = null
  noNeeds()
}
// The pane's tab row (tabsEl) with its other tabs shown or hidden (moreOpen); a tab picked hides them. On another tab
// than Needs you, the letters of its card in focus go on (needKeys). desktop: the Desktop Code tab's segmented row.
export async function tabsRow($: EngineInterface, ui: { Box: El; Text: El; Button: El }, snap: Snap | null, cur: Tab, w: number, pick: (t: Tab) => void, desktop = false) {
  if (cur !== 'needs') noNeeds()
  const set = (open: boolean) => void update($, moreOpen, () => open).catch(() => undefined)
  lastPick = t => { set(false); pick(t) }
  return tabsEl(ui, snap, cur, w, lastPick, { open: (await read($, moreOpen)) === true, set }, desktop)
}

// The keys 1 to 5 in the terminal pane `pane` pick the tabs, those a narrow tab row folds under `+<n> more` too (a
// Button's hotkey works only while it is drawn): each key runs the pick of the last tab row drawn (lastPick), which
// hides the other tabs. With no tab row drawn (not yet, or noTabs), or with Ctrl or
// Meta, the key goes on. Then the Needs you tab's letters and focus (needKeys).
export function tabKeys(on: Parameters<Register>[0], pane: string) {
  needKeys(on, pane)
  lastPick = null
  // A load starts with no menu read (menuBoard): one asked under an earlier load's clock is none of its.
  menuRead = null
  for (const [i, t] of TABS.entries()) {
    on('ui.key', { component: 'Pane', requestId: pane, key: String(i + 1) }, async ($, e, next) => {
      if (!lastPick || e.ctrl || e.meta) return next(e)
      lastPick(t)
      return {}
    }).catch(($, e, next) => next(e))
  }
}

// The named actions, with no default chord: each takes the chord its plugin setting (/config) names. Claude Code 2.1.337
// raises `ui.key` for no chord bound in keybindings.json (a `command:` or null binding too); a chord that nothing binds and that
// ends in a letter it raises as one key, spelled whole (`ctrl+x n`), in the terminal only, when its first key starts
// some bound chord (ctrl+x does). open is `/pulse pane on`; the others press the session's own project's pane button
// of that actions.json id and label.
export const NAMED = [
  { name: 'conveyor-belt:units.open', setting: 'unitsOpen' },
  { name: 'conveyor-belt:units.pushNow', setting: 'unitsPushNow', id: 'push-now', label: 'Push now' },
  { name: 'conveyor-belt:units.pauseAfterCurrent', setting: 'unitsPauseAfterCurrent', id: 'pause', label: 'Pause after current' },
] as const
export type Named = (typeof NAMED)[number]
// A chord as ui.key spells it: a key with one or more modifiers, a space and a letter.
const CHORD = /^(?:(?:ctrl|alt|meta|shift)\+)+[^\s+]+ [a-z]$/
// The chords of the named actions' settings: an empty or missing setting has none; a setting that is not one chord
// (CHORD) or names the chord of an earlier one has none, and an error says so.
export function chordsOf(options: Record<string, unknown>): { chords: [string, Named][]; errors: string[] } {
  const chords: [string, Named][] = [], errors: string[] = []
  for (const n of NAMED) {
    const raw = String(options[n.setting] ?? '').trim()
    const chord = raw.toLowerCase().replace(/\s+/g, ' ')
    const had = chords.find(([c]) => c === chord)
    if (!raw) continue
    if (!CHORD.test(chord)) errors.push(`units: the setting ${n.setting} is "${raw}", not two keys that end in a letter, such as ctrl+x n: ${n.name} has no key`)
    else if (had) errors.push(`units: the setting ${n.setting} is "${raw}", the chord of ${had[1].setting} already: ${n.name} has no key`)
    else chords.push([chord, n])
  }
  return { chords, errors }
}
// The chords Claude Code 2.1.337 binds with no keybindings.json, in all its contexts. Claude Code has no call that lists its bindings, so this list is kept in step with its defaults.
export const DEFAULT_CHORDS = ['ctrl+x -', 'ctrl+x 1', 'ctrl+x 2', 'ctrl+x 3', 'ctrl+x =', 'ctrl+x a', 'ctrl+x b', 'ctrl+x ctrl+-', 'ctrl+x ctrl+=', 'ctrl+x ctrl+_', 'ctrl+x ctrl+a',
  'ctrl+x ctrl+b', 'ctrl+x ctrl+e', 'ctrl+x ctrl+k', 'ctrl+x ctrl+r', 'ctrl+x ctrl+s', 'ctrl+x down', 'ctrl+x enter', 'ctrl+x left', 'ctrl+x r', 'ctrl+x right', 'ctrl+x tab', 'ctrl+x up', 'ctrl+x x']
// A chord as Claude Code 2.1.337 reads a keybindings.json key: control is ctrl; opt, option and meta are alt; command, super and win are cmd; each key's modifiers in order before it.
const ALIAS = new Map([['control', 'ctrl'], ['opt', 'alt'], ['option', 'alt'], ['meta', 'alt'], ['command', 'cmd'], ['super', 'cmd'], ['win', 'cmd']]), MOD = /^(ctrl|alt|cmd|shift)$/
const keyOf = (k: string) => { const p = k.split('+').map(x => ALIAS.get(x.trim()) ?? x.trim()); return [...p.filter(x => MOD.test(x)).sort(), ...p.filter(x => !MOD.test(x))].join('+') }
const chordOf = (k: string) => k.trim().toLowerCase().split(/\s+/).map(keyOf).join(' ')
// The keybindings.json contexts Claude Code 2.1.337 reads at the chat prompt, where a /pulse chord is pressed.
const PROMPT_CONTEXTS: readonly string[] = ['Global', 'Chat']
// Why Claude Code raises no ui.key for a chord (CHORD), '' when it raises one: the chord is bound, or no bound chord
// starts with its first key. Bound: named by the defaults or by keybindings.json `user` in any context, with any value:
// Claude Code resolves a chord named with null as unbound and keeps it too. A first key starts a chord at the chat
// prompt only when a chord that starts with it has an action there: Claude Code 2.1.337 reads only the contexts
// active at the prompt (PROMPT_CONTEXTS) and takes the last entry for a chord, the defaults first, so a later null
// entry there takes away a default's or an earlier entry's action, and a block of another context neither adds nor
// takes away one. A user file of another shape adds nothing. Each chord, the setting's too, is compared as Claude Code
// reads it (chordOf): `control+e p` is the chord `ctrl+e p`.
export function chordBlocked(chord: string, user: unknown): string {
  const bound = new Set(DEFAULT_CHORDS), starts = new Set(DEFAULT_CHORDS)
  const blocks = (user as { bindings?: unknown } | null)?.bindings
  for (const b of Array.isArray(blocks) ? blocks : []) {
    const map = (b as { bindings?: unknown } | null)?.bindings
    if (!map || typeof map !== 'object' || Array.isArray(map)) continue
    const atPrompt = PROMPT_CONTEXTS.includes((b as { context?: unknown }).context as string)
    for (const [k, v] of Object.entries(map)) {
      const c = chordOf(k)
      bound.add(c)
      if (!atPrompt) continue
      if (v !== null) starts.add(c)
      else starts.delete(c)
    }
  }
  const read = chordOf(chord) // the chord as Claude Code reads it, compared; the setting's own spelling, told
  if (bound.has(read)) return 'a chord Claude Code binds (by default or in keybindings.json), so Claude Code keeps it'
  const first = chord.split(' ')[0]
  if (![...starts].some(c => c.startsWith(`${read.split(' ')[0]} `))) return `and no bound chord starts with ${first}, so Claude Code does not pass the chord on`
  return ''
}
// The settings' errors (chordsOf), shown as toasts once a load (namedErrors), and the chords to hold to the bindings
// then (chordBlocked): Claude Code's keybindings.json, in CLAUDE_CONFIG_DIR, else ~/.claude.
let chordErrors: string[] = []
let chordsSet: [string, Named][] = []
export async function namedErrors($: EngineInterface) {
  const errs = chordErrors, set = chordsSet
  chordErrors = []
  chordsSet = []
  if (set.length) {
    const home = (await $.env.get('HOME').catch(() => undefined)) || ''
    const dir = (await $.env.get('CLAUDE_CONFIG_DIR').catch(() => undefined)) || (home && `${home}/.claude`)
    const text = dir ? await $.fs.read(`${dir}/keybindings.json`).catch(() => '') : ''
    let user: unknown = null
    try { user = text ? JSON.parse(String(text)) : null } catch { user = null }
    for (const [c, n] of set) {
      const why = chordBlocked(c, user)
      if (why) errs.push(`units: the setting ${n.setting} is "${c}", ${why}: ${n.name} has no key`)
    }
  }
  for (const t of errs) await $.ui.toast(t)
}
// What a named action presses on: the board the pane draws, its time, and where its actions run.
export type Board = { snap: Snap; now: number; ctx: Ctx }
const lineOf = (section: string, r: Row): Line => ({ addr: r.addr, lead: r.lead, section, ...(r.alone ? { alone: true } : {}) })

// The own project's button of an actions.json id as the board's Actions tab shows it now, with its def and its row's
// line; null when the tab shows none: no such button, an id with no def, or a row whose action is out (rowOf draws no
// button on it).
const ownAct = (b: Board, id: string, defs: Map<string, Def>, p: Presses): { a: Act; def: Def; line: Line } | null => {
  const own = b.snap.own ?? '', def = defs.get(id)
  if (!def) return null
  for (const s of actionsOf(b.snap, b.now)) {
    for (const r of s.rows) {
      const a = r.acts.find(x => x.id === id && x.repo === own)
      if (a) return p.said[r.addr]?.sending ? null : { a, def, line: lineOf(s.title, r) }
    }
  }
  return null
}

// A press of a named action (NAMED, and a row of the right-click menu: menuEl): the same press as a click on the pane's
// button of the own project (press), so a two-press action's first press arms that button and a second within ARM_MS,
// from the chord, the menu or the button, sends it. Answers what the toast says: what to press next (again: how a
// second press is made), the action's answer, or why nothing was sent.
export async function pressNamed($: EngineInterface, n: { id: string; label: string }, b: Board | null, key: KeyAt, again = 'press the same keys again'): Promise<string> {
  if (!b) return `units: ${n.label}: the board could not be read; nothing was sent`
  const got = await defsOf($)
  if ('error' in got) return got.error
  const found = ownAct(b, n.id, got.defs, await read($, presses))
  if (!found) return `units: ${n.label} is not on the Actions tab for ${b.snap.own || 'this session\'s project'} now; nothing was sent`
  const { a, def, line } = found
  await press($, b.ctx, a, line, def, key)
  const p = await read($, presses)
  if (armedOn(p.armed, a)) return `${a.label}: ${again} within ${ARM_MS / 1000} s to ${a.again}`
  return p.said[line.addr]?.text ?? ''
}

// The Conveyor group of the app's right-click menu on the Desktop Code tab (the ContextMenu hook in units.tsx), in
// place of the terminal's named actions: Push now, Pause after current and Stop now, each the own project's button of
// that actions.json id as the Actions tab shows it now (ownAct: one the tab does not show is left out), then Open the
// Board, a Link to the Board's address (board; '' leaves it out). The surface makes a row of each Button and each Link
// and draws nothing else, so a heading would not show: each row's label starts with the group's name (MENU_CAP). A
// press is the pane button's press (pressNamed), with its two-press confirm: a menu asked after a first press labels
// that row `Click again: <what it does>`, as the pane's button reads. Its rows come from menuBoard. null when there is
// no row. menu: the menu's id (the event's requestId).
const MENU = ['push-now', 'pause', 'stop']
export const MENU_CAP = 'Conveyor · '
export async function menuEl($: EngineInterface, ui: { Box: El; Button: El; Link: El }, l: Load, board: string, menu: unknown) {
  const { Box, Button, Link } = ui
  const [b, got, p] = [await menuBoard($, l, menu), await defsOf($), await read($, presses)]
  const rows = b && !('error' in got) ? MENU.flatMap(id => ownAct(b, id, got.defs, p) ?? []) : []
  if (!rows.length && !board) return null
  // As a chord's press (namedKey): its time and the armed button are read before it waits for the board. Its board
  // read is then the one the menu waits for when the press armed its button (menuPressed).
  const go = (n: { id: string; label: string }) => void (async () => {
    const key = { at: await $.clock.now(), armed: (await read($, presses)).armed }
    const said = await pressNamed($, n, await freshBoard(l), key, 'click it again')
    const armed = (await read($, presses)).armed
    if (typeof menu === 'string' && menu) await menuPressed(l, menu, key.at, !!armed && armed.at >= key.at)
    return said
  })().then(t => (t ? $.ui.toast(t) : undefined)).catch(() => undefined)
  return (
    <Box key="conveyor" flexDirection="column">
      {rows.map(({ a }) => <Button key={`menu:${a.addr}`} label={MENU_CAP + (armedOn(p.armed, a) ? `Click again: ${a.again}` : a.label)} onPress={() => go(a)} />)}
      {board ? <Link key="board" href={board} label={`${MENU_CAP}Open the Board`} /> : null}
    </Box>
  )
}

// What the toast says after open: why the pane is not drawn, '' when it is.
type Placed = { isPlaced?: boolean; reason?: string } | undefined
const openText = (p: Placed) => p?.isPlaced === false ? `units: the Conveyor pane is not drawn (${p.reason ?? 'not placed'})` : ''
const NO_PACK = 'units: this checkout has no Conveyor pack (.conveyor/project.json); nothing was done'

// What a named action needs of the /pulse load (hooks/units.tsx). begin: the load's start, false outside a checkout
// with a Conveyor pack; polled: whether a poll keeps the board fresh (the pane is on); fetch: a fetch of the board, as
// /pulse starts one; board: the board read, null before the first; readAt: when the state was last read, null before
// the first; open: `/pulse pane on`, answering its placement.
export type Load = { begin: () => Promise<boolean>; polled: () => boolean; fetch: () => Promise<void>; board: () => Promise<Board | null>
  readAt: () => Promise<number | null>; open: () => Promise<Placed> }

// The board a named press presses on. A session with the pane off has no poll: its board is missing (never fetched)
// or as old as its last fetch, so the press waits for a fetch of its own. Null when none could be read.
const freshBoard = async (l: Load) => {
  if (!l.polled() || !(await l.board())) await l.fetch().catch(() => undefined)
  return l.board()
}

// The board a right-click menu draws its rows from (menuEl). With a poll (the pane on), the board it keeps fresh. With
// none (the pane off), a board held from before would offer rows the project no longer has. What must stay true: a
// menu draws rows only from a board read after it opened or after its last press. Claude Code keeps one menu id a
// window (menu) and asks it again at each open, after each press of its rows, and when a state value it read changes.
// menuRead is the last read a menu asked (at: its time) and the menus waiting for it. A menu waiting draws the read
// once it is written, and waits no more. A render of any other menu is an open: it asks a new read and draws Open the
// Board alone until that read writes the state, which draws it again with the rows. The menus that drew the read
// before wait for the new one too, so menus drawn again by each other's reads draw them and stop. A press that armed its
// button: its own board read is the read its menu waits for; any other press drops the read (menuPressed). A read
// that fails, or writes no state, leaves no read, so the next render asks one. A read that gives no board, or a menu with no id, gives no row.
type MenuRead = { at: number; waiting: Set<string>; drew: Set<string> }
let menuRead: MenuRead | null = null
const menuAsk = (at: number, menu: string): MenuRead => (menuRead = { at, waiting: new Set([menu, ...(menuRead?.drew ?? [])]), drew: new Set() })
async function menuBoard($: EngineInterface, l: Load, menu: unknown) {
  const b = await l.board()
  if (l.polled()) return b
  if (typeof menu !== 'string' || !menu) return null
  const r = menuRead, at = await l.readAt()
  if (r && (at === null || at < r.at)) return (r.waiting.add(menu), null)
  if (r?.waiting.delete(menu)) return (r.drew.add(menu), b)
  const next = menuAsk(await $.clock.now(), menu)
  const drop = () => void (menuRead === next && (menuRead = null))
  void l.fetch().then(async () => ((await l.readAt()) ?? -Infinity) < next.at && drop(), drop).catch(drop)
  return null
}
// After a press of a menu's row with the pane off (its freshBoard read the board at or after at). A press that armed its
// button sent nothing: that read is the one the menu waits for, so the menu drawn after the press shows the board the
// press saw, with `Click again`. Any other press may have sent its action, and that read is from before it: the menu
// read is dropped, so the next draw, of this menu or of one the click closed and opened again, asks a new read.
const menuPressed = async (l: Load, menu: string, at: number, armed: boolean) => {
  if (l.polled()) return
  if (!armed) menuRead = null
  else if (((await l.readAt()) ?? -Infinity) >= at) menuAsk(at, menu)
}

// The ui.key hook of a named action's chord (hooks/units.tsx registers one for each of namedChords). The hook answers at
// once, as Claude Code passes a key on after 50 ms; the press goes on after it, and its answer is a toast. The press's
// time and the armed button are read first, before the press waits for the load and the board.
export async function namedKey($: EngineInterface, n: Named, l: Load) {
  const go = async () => {
    const key = { at: await $.clock.now(), armed: (await read($, presses)).armed }
    if (!(await l.begin())) return NO_PACK
    return 'id' in n ? pressNamed($, n, await freshBoard(l), key) : openText(await l.open())
  }
  void go().then(t => (t ? $.ui.toast(t) : undefined)).catch(() => undefined)
  return {}
}
// The chords the settings name (chordsOf), each to get a ui.key hook; the settings' errors wait for namedErrors. A
// changed setting reloads the plugin, which runs register, and this, again.
export function namedChords(options: Record<string, unknown>) {
  const got = chordsOf(options)
  chordErrors = got.errors
  chordsSet = got.chords
  return got.chords
}

// A row's lines, each a list of the parts after its lead (w: a part's columns; the first `buttons` parts are its
// buttons, the rest its tail). The buttons go on the lead's line, a space before each, when they all fit there; else
// the lead stands alone. Each part after them goes on the line before it when it fits, else on a new line after
// INDENT (actionsEl draws a part too wide for that with no INDENT). Below ONE_A_LINE columns, the lead and each part
// have a line of their own.
const INDENT = '  '
const ONE_A_LINE = 30
export const rowLines = <T extends { w: number }>(lead: number, items: T[], buttons: number, w: number): T[][] => {
  let cur: T[] = []
  const lines = [cur]
  let used = w >= ONE_A_LINE && items.slice(0, buttons).reduce((x, i) => x + 1 + i.w, lead) <= w ? lead : Infinity
  for (const i of items) {
    if (used + 1 + i.w <= w) { cur.push(i); used += 1 + i.w; continue }
    lines.push(cur = [i])
    used = w >= ONE_A_LINE ? INDENT.length + i.w : Infinity
  }
  return lines
}

// A project's CONTROLS row keeps its buttons on its name's line, as the Actions tab mockup draws it: when the lead and
// the buttons (each `extra` columns beside its label: brackets and key) are wider than w, the labels are cut, the last
// first, each to no less than one character and `…`, so that the line ends at w. null: they do not fit even so, or w is
// below ONE_A_LINE, and rowLines lays the row out. floor: when they do not fit even so, the labels cut to that least
// width, not null.
export const cutLabels = (lead: number, buttons: { label: string; extra: number }[], w: number, floor = false): string[] | null => {
  if (w < ONE_A_LINE || !buttons.length) return null
  let over = buttons.reduce((x, b) => x + 1 + b.extra + cols(b.label), lead) - w
  const out = buttons.map(b => b.label)
  for (let i = out.length - 1; i >= 0 && over > 0; i--) {
    const t = out[i] ?? ''
    const have = cols(t)
    const cut = Math.min(over, have - 2)
    if (cut <= 0) continue
    const short = plain(fitWidth([{ t }], have - cut))
    out[i] = short
    over -= have - cols(short)
  }
  return over > 0 && !floor ? null : out
}

// What a row is drawn with: actions.json (defs), the presses, the own project, the width. keyOf: the key of each
// button, in place of actions.json's (the Needs you tab's card in focus, CARD_KEYS). bare: the row is drawn with no lead
// (the Needs you tab's card shows it), but its answer keeps the lead, so a row the next snapshot no longer lists is
// still drawn with its answer and Undo.
type RowEnv = { ui: { Box: El; Text: El; Button: El }; defs: Map<string, Def>; p: Presses; own: string; w: number; ctx: Ctx; keyOf?: (a: Act) => string | undefined; bare?: boolean }
// One row of the Actions tab, of a section: its lead, its buttons, each with its key in dim text, and its tail, laid
// out by rowLines; then its answer and Undo. The keys of actions.json press the own project's buttons only; another
// project's and a card's take a click (a card on the Needs you tab: keyOf).
function rowElOf($: EngineInterface, e: RowEnv) {
  const row = rowOf($, e)
  return (section: string) => (r: Row) => row(section)(r).el
}
// rowElOf's row and the screen rows it takes, counted from the same layout it is drawn with: the Needs you tab keeps
// its place by them (needsEl rows).
function rowOf($: EngineInterface, e: RowEnv) {
  const { defs, p, own, w, ctx, keyOf, bare } = e, { Box, Text, Button } = e.ui
  return (section: string) => (r: Row): { el: El; rows: number } => {
    const said = p.said[r.addr]
    const line = lineOf(section, r)
    // A lone lead (Row alone) is cut to the width, and no part goes on its line.
    const alone = r.alone && !bare
    const lead = bare ? '' : alone ? plain(fitWidth([{ t: r.lead }], w)) : r.lead
    // The parts after the lead: each button, `[ label ]`, with its key in dim text after it, then the tail.
    // stack: a button with a key, as its button and its key, a line each, for a line too narrow for the two side by side.
    const items: { k: string; w: number; els: El[]; stack?: El[] }[] = []
    // again: what a second press does, when the armed button is too narrow to say it.
    let again = ''
    if (!said?.sending) {
      const shown = r.acts.flatMap(a => {
        const def = defs.get(a.id)
        if (!def) return []
        const key = keyOf ? keyOf(a) : def.key && a.repo === own ? def.key : undefined
        // The label is cut so that its button, `[ label ]`, is no wider than the pane. An armed button too narrow
        // for its whole prompt reads only `Press <key> again`, and what the second press does goes under the row.
        const ask = key ? `Press ${key} again` : 'Click again'
        const armed = armedOn(p.armed, a)
        if (armed && cols(`${ask}: ${a.again}`) + 4 > w) again = a.again
        const label = plain(fitWidth([{ t: armed ? (again ? ask : `${ask}: ${a.again}`) : a.label }], w - 4))
        return [{ a, def, key, armed, ask, label, extra: 4 + (key ? 1 + cols(key) : 0) }]
      })
      // A blocked card's (Row alone) buttons go together on the line under it: when the armed button's whole prompt
      // would push a button to one more line, it reads only its ask, and what the second press does goes under the row.
      // When even the ask does (`[ Click again ]` beside Hold and Close from 31 to 35 columns), the ask is cut to the
      // room left, to no less than one character and `…`, as cutLabels cuts.
      const arm = shown.find(s => s.armed)
      const over = () => shown.reduce((x, s) => x + 1 + s.extra + cols(s.label), INDENT.length - 1) - w
      if (alone && arm && w >= ONE_A_LINE && over() > 0) {
        if (!again) {
          again = arm.a.again
          arm.label = plain(fitWidth([{ t: arm.ask }], w - 4))
        }
        // cutLabels with the indent and the other buttons as the lead; when even its floor does not fit, the label is
        // still cut to that floor (floor), and rowLines lays the row out.
        const others = shown.reduce((x, s) => (s === arm ? x : x + 1 + s.extra + cols(s.label)), INDENT.length - 1)
        if (over() > 0) arm.label = cutLabels(others, [arm], w, true)?.[0] ?? arm.label
      }
      // A project's CONTROLS row (cutLabels); a row with an armed button keeps its whole prompt and wraps.
      const cut = section === 'CONTROLS' && r.addr.startsWith('loop:') && !alone && !shown.some(s => s.armed)
        ? cutLabels(cols(lead), shown, w) : null
      for (const [i, { a, def, key, label: whole, extra }] of shown.entries()) {
        const label = cut?.[i] ?? whole
        const b = <Button key={a.addr} label={label} {...(key ? { hotkey: key } : {})} onPress={() => void press($, ctx, a, line, def).catch(() => undefined)} />
        const k = key ? <Text key={`key:${a.addr}`} dimColor>{key}</Text> : null
        items.push({ k: a.addr, w: cols(label) + extra, els: k ? [b, <Text key={`gap:${a.addr}`}> </Text>, k] : [b], ...(k ? { stack: [b, k] } : {}) })
      }
    }
    const buttons = items.length
    if (r.tail) items.push({ k: 'tail', w: cols(r.tail), els: [<Text key="tail" dimColor>{r.tail}</Text>] })
    const lines = rowLines(alone ? Infinity : cols(lead), items, buttons, w)
    const u = said?.undo
    // A part too wide for its line after INDENT is alone on it (rowLines): it goes with no INDENT, and a button
    // still too wide with its key beside it has the key under it, as a tab's key goes (tabsEl).
    const loneOf = (l: typeof items, n: number) => (n && l[0] && INDENT.length + l[0].w > w ? l[0] : null)
    const stacked = (l: typeof items, n: number) => { const lone = loneOf(l, n); return !!lone && lone.w > w && !!lone.stack }
    // The rows: a line each (a stacked button two), the second-press text and the answer wrapped as the terminal
    // wraps them (noteLines), and Undo under an answer too wide to have it beside.
    const saidRow = !!u && !!said && cols(said.text) + 12 <= w
    const rows = lines.reduce((x, l, n) => x + (stacked(l, n) ? 2 : 1), 0) + (again ? noteLines(again, w).length : 0)
      + (said ? saidRow ? 1 : noteLines(said.text, w).length + (u ? 1 : 0) : 0)
    return { rows, el: (
      <Box key={r.addr} flexDirection="column">
        {lines.map((l, n) => {
          const lone = loneOf(l, n)
          if (lone) return <Box key={`line${n}`} flexDirection={stacked(l, n) ? 'column' : 'row'}>{stacked(l, n) ? lone.stack : lone.els}</Box>
          return (
            <Box key={`line${n}`} flexDirection="row">
              {n ? <Text key="indent">{INDENT}</Text> : <Text key="lead">{lead}</Text>}
              {l.flatMap((i, m) => [...(n && !m ? [] : [<Text key={`sp:${i.k}`}> </Text>]), ...i.els])}
            </Box>
          )
        })}
        {again ? <Text key="again" color={C.you}>{again}</Text> : null}
        {said ? (
          <Box flexDirection={saidRow ? 'row' : 'column'}>
            <Text color={said.text.startsWith('Not done') ? C.bad : said.sending ? C.work : C.ok}>{said.text}</Text>
            {u ? <Button key={`undo:${r.addr}`} label="Undo" {...(p.undoRow === r.addr && u.repo === own ? { hotkey: 'u' } : {})}
              onPress={() => void send($, ctx, u, line, null).catch(() => undefined)} /> : null}
          </Box>
        ) : null}
      </Box>
    ) }
  }
}

// Each answer of a section whose row the snapshot no longer lists (rows: the section's rows), with its lead and no button.
const goneRows = (p: Presses, title: string, rows: Row[]): Row[] => Object.entries(p.said)
  .filter(([addr, x]) => x.section === title && !rows.some(r => r.addr === addr))
  .map(([addr, x]) => ({ addr, lead: x.lead ?? '', acts: [], tail: '', ...(x.alone ? { alone: true } : {}) }))

// The Actions tab: CONTROLS, PUSH AND TESTS (the session's own project, then each other one with something to act on)
// and NEEDS YOU, a row each thing (rowElOf), then each answer of a section whose row is gone (goneRows). The answers
// of a project with no push block now (the press cleared its last reason to act) are under CONTROLS, and name it.
// board: the Board's address (State boardUrl). session: the session's own project (State session), whose block stays,
// not read, when no snapshot read (snap null).
export async function actionsEl($: EngineInterface, ui: { Box: El; Text: El; Button: El }, snap: Snap | null, now: number, w: number, ctx: Ctx, board = '', session = '') {
  const { Box, Text } = ui
  const got = await defsOf($)
  const defs = 'defs' in got ? got.defs : new Map<string, Def>()
  const fx = await fixesOf($)
  const p = await read($, presses)
  const rowEl = rowElOf($, { ui, defs, p, own: snap?.own ?? '', w, ctx })
  const sections = snap ? actionsOf(snap, now, 'fixes' in fx ? fx.fixes : [], board) : unreadSections(session)
  const noBlock = [...new Set(Object.values(p.said).map(x => x.section ?? ''))].filter(t => t.startsWith(PUSH_TITLE) && !sections.some(s => s.title === t))
  const withGone = (title: string, rows: Row[]): Row[] => [...rows, ...goneRows(p, title, rows),
    ...(title === 'CONTROLS' ? noBlock.flatMap(t => goneRows(p, t, []).map(r => ({ ...r, lead: `${t.slice(PUSH_TITLE.length)}: ${r.lead}` }))) : [])]
  return (
    <Box key="actions" flexDirection="column">
      {'error' in got ? <Text color={C.bad}>{got.error}</Text> : null}
      {'error' in fx ? <Text color={C.bad}>{fx.error}</Text> : null}
      {sections.map(s => {
        const rows = withGone(s.title, s.rows)
        return (
          <Box key={s.title} flexDirection="column">
            <Text> </Text>
            <Text bold color={C.head}>{s.title}</Text>
            {rows.length ? rows.map(rowEl(s.title)) : <Text dimColor>nothing</Text>}
          </Box>
        )
      })}
    </Box>
  )
}

// The Needs you tab's open card, whose actions are drawn under it (a press on a card opens it, a second closes it), and
// the card in focus (the pane's ui.focus on the card or on one of its buttons: needKeys), which takes the letters of
// CARD_KEYS; null for none.
const needOpen = atom({ plugin: 'conveyor-belt', key: 'needOpen' } as const, null)
const needFocus = atom({ plugin: 'conveyor-belt', key: 'needFocus' } as const, null)
// The Actions tab's section of a card's row: an answer given on the Needs you tab keeps it, with the row's lead, so both
// tabs still draw the answer and its Undo once the next snapshot no longer lists the card (a Hold done, a card closed).
const NEEDS = 'NEEDS YOU'
// The card of each element the Needs you tab drew (the card's Button and its buttons), and what a letter of CARD_KEYS
// does on the card in focus: null while the tab is not drawn or no card of it has the focus.
const focusCard = new Map<string, string>()
let lastNeed: ((key: string) => boolean) | null = null
// The pane drawn with no Needs you tab (tabsRow, noTabs): the letters go on.
function noNeeds() {
  lastNeed = null
}

// A card's picture, by `<repo>/<card>/<file>`: its PNG (base64), its bytes and pixels a side; 'reading' while it is
// asked; or the time it was found missing (no picture to draw, a file of another kind, or over the limits below), as a
// picture that did not come is asked again PIC_RETRY_MS later. Kept for the load: each file is named by its content.
type Png = { png: string; bytes: number; width: number; height: number }
const pics = new Map<string, Png | { missing: number; why: string } | 'reading'>()
// Counts the pictures read: the Needs you tab reads it, so it is drawn again when one comes.
const picsRead = atom({ plugin: 'conveyor-belt', key: 'pics' } as const, 0)
// An Image draws a PNG of up to 4096 px a side, and the Images of one tree hold 2 MiB of bytes in all.
const PIC_SIDE = 4096
const PIC_BYTES = 2 * 1024 * 1024
const PIC_RETRY_MS = 60_000
// base64 bytes as a PNG: its signature, then its whole IHDR chunk (length 13, its width and height, its CRC: the first
// 33 bytes), as Claude Code checks an Image's png before it draws the tree; null for any other file, one cut short,
// over 2 MiB, or over PIC_SIDE px a side: an Image Claude Code refuses fails the whole pane.
export const pngOf = (b64: string): Png | null => {
  let head = ''
  try { head = atob(b64.slice(0, 44)) } catch { return null }
  if (head.length < 33 || head.slice(0, 12) !== '\x89PNG\r\n\x1a\n\x00\x00\x00\x0d' || head.slice(12, 16) !== 'IHDR') return null
  const at = (i: number) => head.charCodeAt(i) * 2 ** 24 + head.charCodeAt(i + 1) * 2 ** 16 + head.charCodeAt(i + 2) * 2 ** 8 + head.charCodeAt(i + 3)
  const bytes = Math.floor(b64.replace(/=+$/, '').length * 3 / 4), width = at(16), height = at(20)
  return bytes <= PIC_BYTES && width > 0 && height > 0 && width <= PIC_SIDE && height <= PIC_SIDE ? { png: b64, bytes, width, height } : null
}
// A picture card n names (label shot), found by the fetch's file mode: here as it is,
// or copied from a build machine to ~/.cache/conveyor/units/<card>/ (units-fetch.sh file), with the path it printed;
// else why there is none. A fetch with no file mode is not run (it would take `file` for a whole fetch), nor is one for
// a live feed's card that does not name where it was read: the fetch finds the file only when the host file reads that
// record there (n.from). The session's own project's cards carry no project name: repo is the own one, as the fetch
// names it. Used by the Needs you tab's pictures (readPic).
export async function fileOf($: EngineInterface, fetch: string, cwd: string, n: Need, repo: string, label: string, path: string): Promise<{ path: string } | { why: string }> {
  const caps = await fetchCaps($, fetch)
  if (caps.why) return { why: caps.why }
  if (!caps.has('file')) return { why: `${fetch} has no file mode (the project's engine is older)` }
  if (n.from && (n.from.ssh === null || !n.from.main)) return { why: 'the live feed does not name the machine or checkout of this card' }
  const src = n.from ? [n.from.ssh ?? '', n.from.main] : []
  const r = await $.process.run(['bash', fetch, 'file', repo, n.card, label, path, ...src], { cwd, timeoutMs: 75_000 }).catch(() => undefined)
  const got = r && r.exitCode === 0 ? r.stdout.trim() : ''
  if (got && !got.includes('\n')) return { path: got }
  return { why: (r ? (r.stderr || r.stdout).replace(/\s+/g, ' ').trim() : '') || (r ? `exit ${r.exitCode}` : 'the command did not run') }
}
// Reads a picture of card n (fileOf, label shot); its bytes are read from where the fetch found or copied it.
async function readPic($: EngineInterface, ctx: Ctx, n: Need, repo: string, file: string, k: string) {
  pics.set(k, 'reading')
  let got: Png | null = null
  let why: string
  try {
    const f = await fileOf($, await ctx.fetch(), ctx.main, n, repo, 'shot', file)
    if ('why' in f) why = f.why
    else {
      const b = await $.fs.read(f.path, { as: 'bytes', length: PIC_BYTES + 1 })
      got = typeof b?.base64 === 'string' ? pngOf(b.base64) : null
      why = 'The file is not a valid PNG or is too large.'
    }
  } catch (e) {
    why = `Cannot read the picture (${String(e)})`
  }
  pics.set(k, got ?? { missing: await $.clock.now().catch(() => 0), why })
  await update($, picsRead, v => v + 1)
}

// The Needs you tab: under its head (the NEEDS YOU line, or `NEEDS YOU  nothing`), each card that needs you is one
// Button keyed need:<card>, a card: a Box of its NEEDS YOU lines and, for a card waiting for a yes to a visible change
// (Need yes; its pictures: Need shots), its Before and After Images, side by side where each is 16 columns or more, as png bytes. alt: `Before:
// <base commit>` (`Before: none taken` when the snapshot names no base commit) and `After: the card's change`, drawn in
// place of a picture that is missing, over 4096 px a side, or over what the tree's Images may still hold. A press opens its actions under it: its NEEDS YOU row of the Actions tab
// (actionsOf), drawn by rowElOf with no lead, so the same buttons and two-press confirms; the card in focus has the
// letters of CARD_KEYS on them. After the cards, each answer of a card the snapshot no longer lists, with its Undo
// (goneRows). lines: units.tsx's drawing of Lines; board: the Board's address (State boardUrl).
// rows: what the tab draws, a Line a screen row (a picture's rows and the open card's actions as blank ones, as many as
// their drawing takes: rowOf), and the card each row is of (null for the head and errors): units.tsx keeps the tab's
// place by its card.
export async function needsEl($: EngineInterface, ui: { Box: El; Text: El; Button: El; Image?: El }, s: State, snap: Snap, w: number, ctx: Ctx,
  head: Drawn[], lines: (ls: Drawn[], k: string) => El[], board = ''): Promise<{ el: El; rows: { lines: Drawn[]; cards: (string | null)[] } }> {
  const { Box, Text, Button, Image } = ui
  const got = await defsOf($)
  const defs = 'defs' in got ? got.defs : new Map<string, Def>()
  const fx = await fixesOf($)
  const p = await read($, presses)
  const [open, focus] = [await read($, needOpen), await read($, needFocus)]
  await read($, picsRead)
  const own = snap.own ?? ''
  const rows = actionsOf(snap, s.now, 'fixes' in fx ? fx.fixes : [], board).find(x => x.title === 'NEEDS YOU')?.rows ?? []
  focusCard.clear()
  lastNeed = null
  // The card's content is a column narrower than the pane: the terminal keeps one at its left for the focus bar.
  const cw = Math.max(1, w - 1), side = cw >= 2 * 16 + 1, pw = Math.min(255, side ? Math.floor((cw - 1) / 2) : cw)
  let room = PIC_BYTES
  // A picture and the screen rows it takes (its Image and its name, or its alt). file: null for a Before not taken.
  const picEl = (repo: string, n: Need, name: 'Before' | 'After', file: string | null, alt: string): [El, number] => {
    const k = `${repo}/${n.card}/${file}`, pic = file === null ? undefined : pics.get(k)
    if (file !== null && (pic === undefined || (typeof pic === 'object' && 'missing' in pic && s.now - pic.missing >= PIC_RETRY_MS))) void readPic($, ctx, n, repo, file, k).catch(() => undefined)
    const ok = Image && typeof pic === 'object' && 'png' in pic && pic.bytes <= room ? pic : null
    // An alt wraps at its picture's width, as the terminal wraps it (noteLines).
    if (!ok) {
      const why = typeof pic === 'object' && 'missing' in pic ? pic.why : ''
      const height = noteLines(alt, pw).length + (why ? noteLines(why, pw).length : 0)
      return [<Text key={name} dimColor>{why ? `${alt}\n${why}` : alt}</Text>, height]
    }
    room -= ok.bytes
    const tall = Math.max(1, Math.min(24, Math.round(pw * ok.height / ok.width / 2)))
    return [(
      <Box key={name} flexDirection="column">
        <Image key={`pic:${n.card}:${name}`} source={{ png: ok.png }} columns={pw} rows={tall} alt={alt} />
        <Text key="name" dimColor>{name}</Text>
      </Box>
    ), tall + 1]
  }
  // The map of screen rows to cards: each part adds the rows its drawing takes, as it is drawn, a blank Line a row.
  const errors = [got, fx].flatMap(x => ('error' in x ? [x.error] : []))
  const drawn: Drawn[] = [], of: (string | null)[] = []
  const add = (ls: Drawn[], card: string | null) => { drawn.push(...ls); of.push(...ls.map(() => card)) }
  const blank = (n: number) => Array.from({ length: n }, (): Drawn => [])
  add([...head, ...blank(errors.reduce((x, t) => x + noteLines(t, w).length, 0))], null)
  const cards = snap.needs.map((n, i) => {
    const repo = n.repo || own, key = `need:${n.card}`
    const r = rows.find(x => x.addr === `need:${repo}/${n.card}`) ?? null
    focusCard.set(key, n.card)
    for (const x of [...(r?.acts ?? []).map(a => a.addr), ...(r ? [`undo:${r.addr}`] : [])]) focusCard.set(x, n.card)
    const mine = focus === n.card
    if (mine && r) {
      lastNeed = (letter: string) => {
        const a = r.acts.find(x => CARD_KEYS[x.id] === letter), def = a && defs.get(a.id)
        if (!a || !def) return false
        void update($, needOpen, () => n.card).then(() => press($, ctx, a, { addr: r.addr, lead: r.lead, section: NEEDS, ...(r.alone ? { alone: true } : {}) }, def)).catch(() => undefined)
        return true
      }
    }
    // Every card waiting for a yes is one for a visible change: one whose snapshot kept no picture (shots: null, as
    // in a pack with no review.screenshots, or none of a kept PNG) draws both alts.
    const shots = n.shots
    const pair = n.yes ? [picEl(repo, n, 'Before', shots?.before ?? null, shots?.base ? `Before: ${shots.base.slice(0, 7)}` : 'Before: none taken'),
      picEl(repo, n, 'After', shots?.after ?? null, 'After: the card\'s change')] : []
    const act = open === n.card && r ? rowOf($, { ui, defs, p, own, w, ctx, keyOf: a => (mine ? CARD_KEYS[a.id] : undefined), bare: true })(NEEDS)(r) : null
    const body = needLinesOf(s, n, cw, true)
    const tall = pair.length ? side ? Math.max(...pair.map(x => x[1])) : pair.reduce((x, y) => x + y[1], 0) : 0
    add([[], ...body, ...blank(tall), ...blank(act?.rows ?? 0)], n.card)
    return (
      <Box key={`card:${n.card}`} flexDirection="column">
        <Text key="gap"> </Text>
        <Button key={key} onPress={() => void update($, needOpen, v => (v === n.card ? null : n.card)).catch(() => undefined)}>
          <Box flexDirection="column">
            {lines(body, `n${i}-`)}
            {pair.length ? <Box key="pics" flexDirection={side ? 'row' : 'column'}>{side ? [pair[0]?.[0], <Text key="sp"> </Text>, pair[1]?.[0]] : pair.map(x => x[0])}</Box> : null}
          </Box>
        </Button>
        {act?.el ?? null}
      </Box>
    )
  })
  // A card's answer once the snapshot no longer lists the card (a held pipeline change is not a card of this tab).
  const gone = goneRows(p, NEEDS, rows).filter(r => r.addr.startsWith('need:'))
  const el = (
    <Box key="needs" flexDirection="column">
      {lines(head, 'p')}
      {errors.map((t, i) => <Text key={`error${i}`} color={C.bad}>{t}</Text>)}
      {cards}
      {gone.length ? <Box key="gone" flexDirection="column">{gone.map(rowElOf($, { ui, defs, p, own, w, ctx })(NEEDS))}</Box> : null}
    </Box>
  )
  return { el, rows: { lines: drawn, cards: of } }
}

// The letters of CARD_KEYS in the terminal pane `pane` press that action on the Needs you tab's card in focus, and
// open the card so a first press of a two-press action shows its prompt. With no such card or action drawn, or with
// Ctrl or Meta, the key goes on. The pane's focus says which card is in focus (focusCard). Registered by tabKeys.
function needKeys(on: Parameters<Register>[0], pane: string) {
  lastNeed = null
  on('ui.focus', { component: 'Pane', requestId: pane }, async ($, e, next) => {
    const card = (e.element && focusCard.get(e.element)) || null
    if ((await read($, needFocus)) !== card) await update($, needFocus, () => card)
    return next(e)
  }).catch(($, e, next) => next(e))
  for (const k of new Set(Object.values(CARD_KEYS))) {
    on('ui.key', { component: 'Pane', requestId: pane, key: k }, async ($, e, next) => {
      if (!lastNeed || e.ctrl || e.meta || !lastNeed(k)) return next(e)
      return {}
    }).catch(($, e, next) => next(e))
  }
}
