// SPDX-License-Identifier: Apache-2.0
import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register } from 'claude-code'
import { actionsOf, parseActions, parseFixes } from './actions'
import type { Act, Def, Fix, Row } from './actions'
import { C, cols, fitWidth, plain } from './elements'
import type { Snap } from './sources'

// The /units pane's five tabs, Board, Actions, On the belt, Needs you and Landed (hooks/units.tsx draws them under the
// count band and keeps the tab), the Actions tab's presses, and the named actions you bind your own keys to.
export type Tab = 'board' | 'actions' | 'belt' | 'needs' | 'landed'
// The tabs in their order: the keys 1 to 5 pick them.
export const TABS: Tab[] = ['board', 'actions', 'belt', 'needs', 'landed']
// The other tabs of a tab row too wide for the pane (tabsEl): shown by a press on `+<n> more`, hidden by a second
// press or by a tab picked.
const moreOpen = atom({ plugin: 'conveyor-belt', key: 'tabsMore' } as const, false)
// armed: the two-press button pressed once, and when; said: each line's answer by its row's address (Sending… while
// the action is out, then the done text, with the Undo it offers, or `Not done: <the host's answer>`); undoRow: the row
// whose Undo the key u presses, the newest done line with one. An answer keeps its row's lead and section: a row the
// next snapshot no longer lists (a Queue or a Hold done, a card closed) is still drawn there with its answer and Undo.
type Said = { text: string; sending?: boolean; undo?: Act | null; lead?: string; section?: string; alone?: boolean }
// The line an answer is for: its row's address, its lead, its section's title and whether its lead is alone (Row alone).
type Line = { addr: string; lead: string; section: string; alone?: boolean }
type Presses = { armed: { addr: string; at: number } | null; said: Record<string, Said>; undoRow: string | null }
export const presses = atom({ plugin: 'conveyor-belt', key: 'presses' } as const, { armed: null, said: {}, undoRow: null } as Presses)
// A first press of a two-press action is forgotten after ARM_MS, as the Board's ARM_MS.
export const ARM_MS = 5000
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
// FIXES of .claude/dashboard/panels/needs.js (the Board's Fix), read the same way.
let fixesRead: Promise<{ fixes: Fix[] } | { error: string }> | undefined
function fixesOf($: EngineInterface) {
  return (fixesRead ??= $.fs.read(`${$.plugin.root}/.claude/dashboard/panels/needs.js`).then(
    t => parseFixes(String(t)), () => ({ error: 'units: .claude/dashboard/panels/needs.js cannot be read; the Actions tab offers no Fix' }))
    .then(r => { if ('error' in r) fixesRead = undefined; return r }))
}

// The press's command: the fetch script's act mode, in the main checkout. An install whose fetch has no act mode (an
// engine older than it) would take `act` for a whole fetch: it is never run, and the line says why.
async function send($: EngineInterface, ctx: Ctx, a: Act, line: Line, undo: Act | null) {
  const row = line.addr, kept = { lead: line.lead, section: line.section, ...(line.alone ? { alone: true } : {}) }
  await update($, presses, p => ({ ...p, armed: null, said: { ...p.said, [row]: { text: 'Sending…', sending: true, ...kept } } }))
  const fetch = await ctx.fetch()
  const text = await $.fs.read(fetch).catch(() => undefined)
  let said: Said
  if (typeof text !== 'string' || !text.includes('"$mode" = act')) said = { text: `Not done: ${fetch} has no act mode (the project's engine is older); use the Board`, ...kept }
  else {
    const r = await $.process.run(['bash', fetch, 'act', a.repo, a.id, ...a.args], { cwd: ctx.main, timeoutMs: ACT_MS }).catch(() => undefined)
    const answer = (r ? (r.stderr || r.stdout).replace(/\s+/g, ' ').trim() : '') || (r ? `exit ${r.exitCode}` : 'the command did not run')
    said = r && r.exitCode === 0 ? { text: a.done, undo, ...kept } : { text: `Not done: ${answer}`, ...kept }
  }
  await update($, presses, p => ({ ...p, said: { ...p.said, [row]: said }, undoRow: said.undo ? row : p.undoRow === row ? null : p.undoRow }))
}

// One press of a button: a two-press action's first press arms it; a second within ARM_MS sends it. A one-press action
// is sent at once, and its done line offers its Undo (actions.json undo). A line whose action is out takes no press.
async function press($: EngineInterface, ctx: Ctx, a: Act, line: Line, def: Def) {
  const now = await $.clock.now()
  const p = await read($, presses)
  if (p.said[line.addr]?.sending) return
  if (def.presses === 2 && !(p.armed?.addr === a.addr && now - p.armed.at <= ARM_MS)) {
    await update($, presses, q => ({ ...q, armed: { addr: a.addr, at: now } }))
    $.clock.after(ARM_MS, () => void update($, presses, q => (q.armed?.addr === a.addr && q.armed.at === now ? { ...q, armed: null } : q)).catch(() => undefined))
    return
  }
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
export const tabsEl = (ui: { Box: El; Text: El; Button: El }, snap: Snap, cur: Tab, w: number, pick: (t: Tab) => void,
  more: { open: boolean; set: (open: boolean) => void }) => {
  const { Box, Text, Button } = ui
  const names: Record<Tab, string> = { board: 'Board', actions: 'Actions', belt: `On the belt · ${snap.belt.length}`,
    needs: `Needs you · ${snap.needs.length}`, landed: `Landed · ${snap.landedCount}` }
  const tabs = TABS.map((t, i): [Tab, string, string] => [t, names[t], String(i + 1)])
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
  const shown = tabs.filter(x => x[0] === cur), others = tabs.filter(x => x[0] !== cur)
  const label = `+${others.length} more`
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

// The pick of the last tab row drawn (tabsRow), for the keys 1 to 5 (tabKeys); null until a tab row is drawn in this
// load, and again once the pane is drawn with no tab row (noTabs).
let lastPick: ((t: Tab) => void) | null = null
// The pane drawn with no tab row (no snapshot): the keys 1 to 5 go on until a tab row is drawn again.
export function noTabs() {
  lastPick = null
}
// The pane's tab row (tabsEl) with its other tabs shown or hidden (moreOpen); a tab picked hides them.
export async function tabsRow($: EngineInterface, ui: { Box: El; Text: El; Button: El }, snap: Snap, cur: Tab, w: number, pick: (t: Tab) => void) {
  const set = (open: boolean) => void update($, moreOpen, () => open).catch(() => undefined)
  lastPick = t => { set(false); pick(t) }
  return tabsEl(ui, snap, cur, w, lastPick, { open: (await read($, moreOpen)) === true, set })
}

// The keys 1 to 5 in the terminal pane `pane` pick the tabs, those a narrow tab row folds under `+<n> more` too (a
// Button's hotkey works only while it is drawn): each key runs the pick of the last tab row drawn (lastPick), which
// hides the other tabs. With no tab row drawn (not yet, or not since the pane lost its snapshot), or with Ctrl or
// Meta, the key goes on.
export function tabKeys(on: Parameters<Register>[0], pane: string) {
  lastPick = null
  for (const [i, t] of TABS.entries()) {
    on('ui.key', { component: 'Pane', requestId: pane, key: String(i + 1) }, async ($, e, next) => {
      if (!lastPick || e.ctrl || e.meta) return next(e)
      lastPick(t)
      return {}
    }).catch(($, e, next) => next(e))
  }
}

// The named actions, with no default chord: you bind each in ~/.claude/keybindings.json, and Claude Code 2.1.337 raises
// the chord in `ui.key` with the bound action, at the prompt: the terminal only. Its keybindings.json keeps only its own
// actions and `command:<name>` ones (the others it drops), so a binding names `command:` and the action's name, in the
// "Chat" context, and the hook matches that whole string. open is `/units pane on`; the others press the session's own
// project's pane button of that actions.json id and label.
export const NAMED_OPEN = 'command:conveyor-belt:units.open'
export const NAMED: Record<string, { id: string; label: string }> = {
  'command:conveyor-belt:units.pushNow': { id: 'push-now', label: 'Push now' },
  'command:conveyor-belt:units.pauseAfterCurrent': { id: 'pause', label: 'Pause after current' },
}
export const NAMED_KEYS = [NAMED_OPEN, ...Object.keys(NAMED)]
// What a named action presses on: the board the pane draws, its time, and where its actions run.
export type Board = { snap: Snap; now: number; ctx: Ctx }
const lineOf = (section: string, r: Row): Line => ({ addr: r.addr, lead: r.lead, section, ...(r.alone ? { alone: true } : {}) })

// A press of a named action (NAMED): the same press as a click on the pane's button of the own project (press), so a
// two-press action's first press arms that button and a second within ARM_MS, from the chord or the button, sends it.
// Answers what the toast says: what to press next, the action's answer, or why nothing was sent.
export async function pressNamed($: EngineInterface, n: { id: string; label: string }, b: Board | null): Promise<string> {
  if (!b) return `units: ${n.label}: the board could not be read; nothing was sent`
  const got = await defsOf($)
  if ('error' in got) return got.error
  const def = got.defs.get(n.id)
  const own = b.snap.own ?? ''
  for (const s of actionsOf(b.snap, b.now)) {
    for (const r of s.rows) {
      const a = r.acts.find(x => x.id === n.id && x.repo === own)
      if (!a || !def) continue
      await press($, b.ctx, a, lineOf(s.title, r), def)
      const p = await read($, presses)
      if (p.armed?.addr === a.addr) return `${a.label}: press the same keys again within ${ARM_MS / 1000} s to ${a.again}`
      return p.said[r.addr]?.text ?? ''
    }
  }
  return `units: ${n.label} is not on the Actions tab for ${own || 'this session\'s project'} now; nothing was sent`
}

// What the toast says after open: why the pane is not drawn, '' when it is.
type Placed = { isPlaced?: boolean; reason?: string } | undefined
const openText = (p: Placed) => p?.isPlaced === false ? `units: the Conveyor pane is not drawn (${p.reason ?? 'not placed'})` : ''
const NO_PACK = 'units: this checkout has no Conveyor pack (.conveyor/project.json); nothing was done'

// What a named action needs of the /units load (hooks/units.tsx). begin: the load's start, false outside a checkout
// with a Conveyor pack; polled: whether a poll keeps the board fresh (the pane is on); fetch: a fetch of the board, as
// /units starts one; board: the board read, null before the first; open: `/units pane on`, answering its placement.
export type Load = { begin: () => Promise<boolean>; polled: () => boolean; fetch: () => Promise<void>; board: () => Promise<Board | null>; open: () => Promise<Placed> }

// The board a named press presses on. A session with the pane off has no poll: its board is missing (never fetched)
// or as old as its last fetch, so the press waits for a fetch of its own. Null when none could be read.
const freshBoard = async (l: Load) => {
  if (!l.polled() || !(await l.board())) await l.fetch().catch(() => undefined)
  return l.board()
}

// The ui.key hook of the named actions (NAMED_KEYS, hooks/units.tsx registers one each). The hook answers at once, as
// Claude Code passes a key on after 50 ms; the press goes on after it, and its answer is a toast.
export async function namedKey($: EngineInterface, e: { action?: string }, next: (e: any) => Promise<{}>, l: Load) {
  if (!e.action || !NAMED_KEYS.includes(e.action)) return next(e)
  const n = NAMED[e.action]
  const go = async () => (!(await l.begin()) ? NO_PACK : n ? pressNamed($, n, await freshBoard(l)) : openText(await l.open()))
  void go().then(t => (t ? $.ui.toast(t) : undefined)).catch(() => undefined)
  return {}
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
// below ONE_A_LINE, and rowLines lays the row out.
export const cutLabels = (lead: number, buttons: { label: string; extra: number }[], w: number): string[] | null => {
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
  return over > 0 ? null : out
}

// The Actions tab: CONTROLS, PUSH AND TESTS (the session's own project) and NEEDS YOU, a row each thing: its lead, its
// buttons, each with its key in dim text, and its tail, laid out by rowLines. The keys of actions.json press the own
// project's buttons only; another project's and a card's take a click. board: the Board's address (State boardUrl).
export async function actionsEl($: EngineInterface, ui: { Box: El; Text: El; Button: El }, snap: Snap, now: number, w: number, ctx: Ctx, board = '') {
  const { Box, Text, Button } = ui
  const got = await defsOf($)
  const defs = 'defs' in got ? got.defs : new Map<string, Def>()
  const fx = await fixesOf($)
  const p = await read($, presses)
  const own = snap.own ?? ''
  const rowEl = (section: string) => (r: Row) => {
    const said = p.said[r.addr]
    const line = lineOf(section, r)
    // A lone lead (Row alone) is cut to the width, and no part goes on its line.
    const lead = r.alone ? plain(fitWidth([{ t: r.lead }], w)) : r.lead
    // The parts after the lead: each button, `[ label ]`, with its key in dim text after it, then the tail.
    // stack: a button with a key, as its button and its key, a line each, for a line too narrow for the two side by side.
    const items: { k: string; w: number; els: El[]; stack?: El[] }[] = []
    // again: what a second press does, when the armed button is too narrow to say it.
    let again = ''
    if (!said?.sending) {
      const shown = r.acts.flatMap(a => {
        const def = defs.get(a.id)
        if (!def) return []
        const key = def.key && a.repo === own ? def.key : undefined
        // The label is cut so that its button, `[ label ]`, is no wider than the pane. An armed button too narrow
        // for its whole prompt reads only `Press <key> again`, and what the second press does goes under the row.
        const ask = key ? `Press ${key} again` : 'Click again'
        const armed = p.armed?.addr === a.addr
        if (armed && cols(`${ask}: ${a.again}`) + 4 > w) again = a.again
        const label = plain(fitWidth([{ t: armed ? (again ? ask : `${ask}: ${a.again}`) : a.label }], w - 4))
        return [{ a, def, key, armed, label, extra: 4 + (key ? 1 + cols(key) : 0) }]
      })
      // A project's CONTROLS row (cutLabels); a row with an armed button keeps its whole prompt and wraps.
      const cut = section === 'CONTROLS' && r.addr.startsWith('loop:') && !r.alone && !shown.some(s => s.armed)
        ? cutLabels(cols(lead), shown, w) : null
      for (const [i, { a, def, key, label: whole }] of shown.entries()) {
        const label = cut?.[i] ?? whole
        const b = <Button key={a.addr} label={label} {...(key ? { hotkey: key } : {})} onPress={() => void press($, ctx, a, line, def).catch(() => undefined)} />
        const k = key ? <Text key={`key:${a.addr}`} dimColor>{key}</Text> : null
        items.push({ k: a.addr, w: cols(label) + 4 + (key ? 1 + cols(key) : 0), els: k ? [b, <Text key={`gap:${a.addr}`}> </Text>, k] : [b], ...(k ? { stack: [b, k] } : {}) })
      }
    }
    const buttons = items.length
    if (r.tail) items.push({ k: 'tail', w: cols(r.tail), els: [<Text key="tail" dimColor>{r.tail}</Text>] })
    const lines = rowLines(r.alone ? Infinity : cols(lead), items, buttons, w)
    const u = said?.undo
    return (
      <Box key={r.addr} flexDirection="column">
        {lines.map((l, n) => {
          // A part too wide for its line after INDENT is alone on it (rowLines): it goes with no INDENT, and a button
          // still too wide with its key beside it has the key under it, as a tab's key goes (tabsEl).
          const lone = n && l[0] && INDENT.length + l[0].w > w ? l[0] : null
          if (lone) return <Box key={`line${n}`} flexDirection={lone.w > w && lone.stack ? 'column' : 'row'}>{lone.w > w && lone.stack ? lone.stack : lone.els}</Box>
          return (
            <Box key={`line${n}`} flexDirection="row">
              {n ? <Text key="indent">{INDENT}</Text> : <Text key="lead">{lead}</Text>}
              {l.flatMap((i, m) => [...(n && !m ? [] : [<Text key={`sp:${i.k}`}> </Text>]), ...i.els])}
            </Box>
          )
        })}
        {again ? <Text key="again" color={C.you}>{again}</Text> : null}
        {said ? (
          <Box flexDirection={u && cols(said.text) + 12 <= w ? 'row' : 'column'}>
            <Text color={said.text.startsWith('Not done') ? C.bad : said.sending ? C.work : C.ok}>{said.text}</Text>
            {u ? <Button key={`undo:${r.addr}`} label="Undo" {...(p.undoRow === r.addr && u.repo === own ? { hotkey: 'u' } : {})}
              onPress={() => void send($, ctx, u, line, null).catch(() => undefined)} /> : null}
          </Box>
        ) : null}
      </Box>
    )
  }
  // A section's rows, then each answer of it whose row the snapshot no longer lists, with its lead and no button.
  const withGone = (title: string, rows: Row[]): Row[] => [...rows, ...Object.entries(p.said)
    .filter(([addr, x]) => x.section === title && !rows.some(r => r.addr === addr))
    .map(([addr, x]) => ({ addr, lead: x.lead ?? '', acts: [], tail: '', ...(x.alone ? { alone: true } : {}) }))]
  return (
    <Box key="actions" flexDirection="column">
      {'error' in got ? <Text color={C.bad}>{got.error}</Text> : null}
      {'error' in fx ? <Text color={C.bad}>{fx.error}</Text> : null}
      {actionsOf(snap, now, 'fixes' in fx ? fx.fixes : [], board).map(s => {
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
