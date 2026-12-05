// SPDX-License-Identifier: Apache-2.0
import { atom, read, update } from 'claude-code'
import type { EngineInterface } from 'claude-code'
import { actionsOf, parseActions, parseFixes } from './actions'
import type { Act, Def, Fix, Row } from './actions'
import { C, cols, fitWidth, plain } from './elements'
import type { Snap } from './sources'

// The /units pane's three tabs, Board, Actions and On the belt (hooks/units.tsx draws them under the count band and
// keeps the tab), and the Actions tab's presses.
export type Tab = 'board' | 'actions' | 'belt'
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

// The three tabs: the one shown is a filled label, the others their Buttons (a click, or 1, 2 or 3 while the pane has
// the focus); each is followed by its key in dim text, as an action's button. The Actions tab's name counts the cards
// that need you (`1 needs you`, `2 need you`; only the count where that is wider than the pane), the On the belt tab's
// the cards on the belt (`On the belt · 15`). On one line, a space between them, when all fit the width, else one a line;
// a tab whose key does not fit beside it has its key on the line under it.
export const tabsEl = (ui: { Box: El; Text: El; Button: El }, snap: Snap, cur: Tab, w: number, pick: (t: Tab) => void) => {
  const { Box, Text, Button } = ui
  const n = snap.needs.length
  // Each tab: the one shown ` label ` (2 columns more than its label), the other `[ label ]` (4 more), then a space and
  // its key; a space between two. An Actions tab wider than the pane shows only its count (`Actions · 1`).
  const tabCols = (t: Tab, l: string) => cols(l) + (t === cur ? 2 : 4)
  const full = n ? `Actions · ${n} ${n === 1 ? 'needs' : 'need'} you` : 'Actions'
  const tabs: [Tab, string, string][] = [['board', 'Board', '1'], ['actions', !n || tabCols('actions', full) <= w ? full : `Actions · ${n}`, '2'],
    ['belt', `On the belt · ${snap.belt.length}`, '3']]
  const wide = tabs.reduce((x, [t, l]) => x + 1 + tabCols(t, l) + 2, -1) <= w
  return (
    <Box key="tabs" flexDirection={wide ? 'row' : 'column'}>
      {tabs.map(([t, label, key], i) => {
        const beside = tabCols(t, label) + 2 <= w
        return (
          <Box key={`tabrow-${t}`} flexDirection={beside ? 'row' : 'column'}>
            {wide && i ? <Text key="gap"> </Text> : null}
            {t === cur
              ? <Text key="tab" bold inverse color={C.head}>{` ${label} `}</Text>
              : <Button key={`tab-${t}`} label={label} hotkey={key} onPress={() => pick(t)} />}
            {beside ? <Text key="sp"> </Text> : null}
            <Text key="key" dimColor>{key}</Text>
          </Box>
        )
      })}
    </Box>
  )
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
    const line = { addr: r.addr, lead: r.lead, section, ...(r.alone ? { alone: true } : {}) }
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
