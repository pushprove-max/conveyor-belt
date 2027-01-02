// SPDX-License-Identifier: Apache-2.0
// What every /pulse view is drawn with: styled text runs, theme colours, widths in terminal cells and the few formats
// (dollars, ages, clock times, model names) the sections share. Nothing here knows the snapshot.
// The width rule in terminal cells (cols(), below): it sets CONVEYOR_CELLS.
import './cells.js'
// Shared duration and singular/plural formatters (fmtSec, count): sets DASH_PULSE_SUITES.
import '../.claude/dashboard/parts/pulse-suites.js'
// i: drawn inverse (a filled label). k: the run is a Button with that address (the pane's Machine details toggle).
// p: the pane draws the run as a Progress with these props and the colour c (with no value, a spinner; with a value
// and max, a bar); t is its text where no Progress is drawn (the /pulse text and a surface with no Progress).
// desk: the run's form on the Desktop surface (onDesktop): a Progress with these props, or with null no run at all.
// u: the terminal pane draws the run as a Link to this URL, with no label (t is the URL itself); the Desktop surface, which takes no
// link that is not https, shows the URL as text (onDesktop). dt: the run's text on the Desktop surface, in place of t.
export type Bar = { label: string; value?: number; max?: number; valueText?: string }
export type Seg = { t: string; c?: string; b?: boolean; d?: boolean; i?: boolean; k?: string; p?: Bar; desk?: Bar | null; u?: string; dt?: string }
export type Line = Seg[]
// A line as the Desktop surface draws it: each run with a Desktop form (desk) takes it, or is left out when it is null;
// a link run (u) is its URL as text, and a run with a Desktop text (dt) is that text.
export const onDesktop = (line: Line): Line => line.flatMap(({ u, dt, ...x }) => (u !== undefined ? [{ ...x, t: u }]
  : dt !== undefined ? [{ ...x, t: dt }]
  : x.desk === undefined ? [x] : x.desk ? [{ ...x, p: x.desk }] : []))

// Claude Code theme keys, never raw colours, so a light or colour-blind theme recolours every view. `you`: what needs
// you.
export const C = { you: 'warning', ok: 'success', bad: 'error', work: 'suggestion', cost: 'claude', head: 'permission', dim: 'inactive', name: 'text' } as const

export const plain = (l: Line) => l.map(x => x.t).join('')
export const usd = (n: number) => `$${n.toFixed(2)}`
// A count of tokens: 950, 412k, 1.3M.
export const tokens = (n: number) => (n < 1000 ? `${n}` : n < 999_500 ? `${Math.round(n / 1000)}k` : `${(n / 1e6).toFixed(1)}M`)

// Width in terminal cells (cols) and of one whole character (cell): the one rule, shared with the mockup frames of
// .claude/scripts/mockup-diff.mjs, is in ./cells.js, which sets CONVEYOR_CELLS.
const CELLS = (globalThis as unknown as { CONVEYOR_CELLS: { GRAPHEMES: Intl.Segmenter; cell: (g: string) => number; cols: (t: string) => number } }).CONVEYOR_CELLS
const { GRAPHEMES, cell } = CELLS
export const cols = CELLS.cols

// A line cut to `w` columns between whole characters, ending in `…`; a line that fits is returned as it is.
// Named fitWidth, not fit: a test-skip check reads any call of `fit(` as a focused test.
export const fitWidth = (line: Line, w: number): Line => {
  if (cols(plain(line)) <= w) return line
  const out: Line = []
  let room = Math.max(0, w - 1)
  for (const s of line) {
    let t = ''
    for (const { segment } of GRAPHEMES.segment(s.t)) {
      const c = cell(segment)
      if (c > room) return [...out, { ...s, t }, { ...s, t: '…' }]
      room -= c
      t += segment
    }
    out.push({ ...s, t })
  }
  return out
}

// Text on the left, a value pushed to the right edge of `w` columns; the left is cut first, the right kept whole.
// When the left is empty, the right needs no spare columns and is cut only if wider than `w`.
export const spread = (left: Line, right: Seg | Line | null, w: number): Line => {
  const r = right ? (Array.isArray(right) ? right : [right]) : []
  const rw = cols(plain(r))
  if (!left.length) {
    if (!r.length || rw >= w) return fitWidth(r, w)
  } else if (!r.length || rw + 3 > w) return fitWidth(left, w)
  const l = left.length ? fitWidth(left, w - rw - 2) : []
  return [...l, { t: ' '.repeat(w - cols(plain(l)) - rw) }, ...r]
}

// The mark of a card on the belt. It turns only while the `motion` option is on; frame 0 is the still mark.
export const workMark = (frame: number) => '◐◓◑◒'[((frame % 4) + 4) % 4]

const PULSE_SUITES = (globalThis as unknown as { DASH_PULSE_SUITES: {
  fmtSec: (s: number) => string
  count: (n: number, word: string) => string
} }).DASH_PULSE_SUITES
// Minutes and hours only: seconds churn every poll and say nothing a person acts on.
export const fmtSec = PULSE_SUITES.fmtSec
export const count = PULSE_SUITES.count
// A step of a card's track is often seconds long, so under a minute its seconds are given.
export const fmtStep = (s: number) => (s < 60 ? `${Math.max(0, Math.round(s))}s` : fmtSec(s))
export const since = (t: number | null, now: number) => (t ? fmtSec(Math.max(0, Math.round((now - t) / 1000))) : '')
// A time of day as the Board's Time setting writes it: 12-hour ("3:04 PM", the default) or 24-hour ("15:04"). The
// mod takes the Board's own setting where the Board on this machine has one, else its own `time` option (units.tsx readTime).
let hour24 = false
export const setClock = (time: unknown) => { hour24 = time === '24-hour' }
export const clockOf = (t: number) => {
  const d = new Date(t), mm = String(d.getMinutes()).padStart(2, '0')
  return hour24 ? `${String(d.getHours()).padStart(2, '0')}:${mm}` : `${d.getHours() % 12 || 12}:${mm} ${d.getHours() < 12 ? 'AM' : 'PM'}`
}
export const modelName = (id: string) => id.replace(/^claude-([a-z]+)-(\d+)-(\d+)$/, (_, f: string, a, b) => `${f[0].toUpperCase()}${f.slice(1)} ${a}.${b}`)

export const gauge = (pct: number): Seg[] => {
  const k = Math.max(0, Math.min(10, Math.round(pct / 10)))
  return [{ t: '▰'.repeat(k), c: C.cost }, { t: '▱'.repeat(10 - k), c: C.dim }]
}
// The time left to a reset: days and hours, or under a day hours and minutes.
export const resetIn = (t: number, now: number) => {
  const s = Math.round((t - now) / 1000)
  if (s <= 0) return ''
  const d = Math.floor(s / 86400)
  return d ? `${d}d ${Math.floor((s % 86400) / 3600)}h` : fmtSec(s)
}
