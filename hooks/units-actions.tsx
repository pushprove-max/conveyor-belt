// SPDX-License-Identifier: Apache-2.0
import { atom, read, update } from 'claude-code'
import type { EngineInterface } from 'claude-code'
import { actionsOf, parseActions, parseFixes } from './actions'
import type { Act, Def, Fix, Row } from './actions'
import { C, cols } from './elements'
import type { Snap } from './sources'

// The /units pane's two tabs, Board and Actions (hooks/units.tsx draws them under the count band and keeps the tab),
// and the Actions tab's presses.
export type Tab = 'board' | 'actions'
// armed: the two-press button pressed once, and when; said: each line's answer by its row's address (Sending… while
// the action is out, then the done text, with the Undo it offers, or `Not done: <the host's answer>`); undoRow: the row
// whose Undo the key u presses, the newest done line with one. An answer keeps its row's lead and section: a row the
// next snapshot no longer lists (a Queue or a Hold done, a card closed) is still drawn there with its answer and Undo.
type Said = { text: string; sending?: boolean; undo?: Act | null; lead?: string; section?: string }
// The line an answer is for: its row's address, its lead and its section's title.
type Line = { addr: string; lead: string; section: string }
type Presses = { armed: { addr: string; at: number } | null; said: Record<string, Said>; undoRow: string | null }
export const presses = atom({ plugin: 'conveyor-belt', key: 'presses' } as const, { armed: null, said: {}, undoRow: null } as Presses)
// A first press of a two-press action is forgotten after ARM_MS, as the Board's ARM_MS.
export const ARM_MS = 5000
// An action waits up to 200 s on the host (units-fetch.sh act); this leaves it room to answer.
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
  const row = line.addr, kept = { lead: line.lead, section: line.section }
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

// The two tabs: the one shown is a filled label, the other its Button (a click, or 1 or 2 while the pane has the
// focus). The Actions tab's name counts the cards that need you. On one line when both fit the width, else one a line.
export const tabsEl = (ui: { Box: El; Text: El; Button: El }, snap: Snap, cur: Tab, w: number, pick: (t: Tab) => void) => {
  const { Box, Text, Button } = ui
  const n = snap.needs.length
  const tabs: [Tab, string, string][] = [['board', 'Board', '1'], ['actions', n ? `Actions · ${n} need you` : 'Actions', '2']]
  const wide = tabs.reduce((x, [, l]) => x + cols(l) + 5, 0) <= w
  return (
    <Box key="tabs" flexDirection={wide ? 'row' : 'column'}>
      {tabs.map(([t, label, key]) => (t === cur
        ? <Text key={`tab-${t}`} bold inverse color={C.head}>{` ${label} `}</Text>
        : <Button key={`tab-${t}`} label={label} hotkey={key} onPress={() => pick(t)} />))}
    </Box>
  )
}

// The Actions tab: CONTROLS, PUSH AND TESTS (the session's own project) and NEEDS YOU, a line each thing, with its
// buttons; on one line when it fits the width, else each part on a line of its own. The keys of actions.json press the
// own project's buttons only; another project's and a card's take a click.
export async function actionsEl($: EngineInterface, ui: { Box: El; Text: El; Button: El }, snap: Snap, now: number, w: number, ctx: Ctx) {
  const { Box, Text, Button } = ui
  const got = await defsOf($)
  const defs = 'defs' in got ? got.defs : new Map<string, Def>()
  const fx = await fixesOf($)
  const p = await read($, presses)
  const own = snap.own ?? ''
  const rowEl = (section: string) => (r: Row) => {
    const said = p.said[r.addr]
    const line = { addr: r.addr, lead: r.lead, section }
    const items: { w: number; el: El }[] = [{ w: cols(r.lead), el: <Text key="lead">{r.lead}</Text> }]
    if (!said?.sending) {
      for (const a of r.acts) {
        const def = defs.get(a.id)
        if (!def) continue
        const key = def.key && a.repo === own ? def.key : undefined
        const label = p.armed?.addr === a.addr ? (key ? `Press ${key} again: ${a.again}` : `Click again: ${a.again}`) : a.label
        items.push({ w: cols(label) + 5, el: <Button key={a.addr} label={label} {...(key ? { hotkey: key } : {})} onPress={() => void press($, ctx, a, line, def).catch(() => undefined)} /> })
      }
    }
    if (r.tail) items.push({ w: cols(r.tail) + 1, el: <Text key="tail" dimColor>{r.tail}</Text> })
    const wide = items.reduce((x, i) => x + i.w, 0) + items.length <= w
    const u = said?.undo
    return (
      <Box key={r.addr} flexDirection="column">
        <Box flexDirection={wide ? 'row' : 'column'}>{items.map(i => i.el)}</Box>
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
    .map(([addr, x]) => ({ addr, lead: x.lead ?? '', acts: [], tail: '' }))]
  return (
    <Box key="actions" flexDirection="column">
      {'error' in got ? <Text color={C.bad}>{got.error}</Text> : null}
      {'error' in fx ? <Text color={C.bad}>{fx.error}</Text> : null}
      {actionsOf(snap, now, 'fixes' in fx ? fx.fixes : []).map(s => {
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
