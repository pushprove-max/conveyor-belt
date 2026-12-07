// SPDX-License-Identifier: Apache-2.0
// A card that needs you has no evidence file line under it (#3071): an older engine's snapshot still gives each
// needsYou card its paths (test, log, changed, finding), and the pane, the Needs you tab, /units and the Chat card draw
// none of them; the card's title, reason, pictures and Foreman's note stay.
// Bug: a Needs-you card drew `test tests/test_cart.py:212 · log c2-3850.test · ...` under its reason, as links in the
// pane and the Needs you tab, as text in /units, and as one path a line with a Copy button in the Chat card.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { registerHooks } from 'node:module'
import ts from 'typescript'
import { JSDOM } from 'jsdom'

// The mod's sources import each other with no extension ('./elements'), as its bundler reads them: node finds the .ts.
// 'claude-code' is the host's module: here atoms in a Map. A .tsx is transpiled with its JSX as calls of globalThis.h.
const ENGINE = `const store = new Map()
export const atom = (d, init) => ({ key: d.key, init })
export const read = async (_, a) => (store.has(a.key) ? store.get(a.key) : a.init)
export const update = async (_, a, f) => { store.set(a.key, f(store.has(a.key) ? store.get(a.key) : a.init)) }`
registerHooks({
  resolve(spec, ctx, next) {
    if (spec === 'claude-code') return { url: 'node:claude-code-test', shortCircuit: true }
    if (/^\.\.?\//.test(spec) && !/\.[cm]?[jt]sx?$/.test(spec)) {
      try { return next(`${spec}.ts`, ctx) } catch { /* not a .ts file: resolve it as written */ }
    }
    return next(spec, ctx)
  },
  load(url, ctx, next) {
    if (url === 'node:claude-code-test') return { format: 'module', source: ENGINE, shortCircuit: true }
    if (!url.endsWith('.tsx')) return next(url, ctx)
    const src = readFileSync(new URL(url), 'utf8')
    const out = ts.transpileModule(src, { compilerOptions: { jsx: ts.JsxEmit.React, jsxFactory: 'h', module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 } })
    return { format: 'module', source: out.outputText, shortCircuit: true }
  },
})
globalThis.h = (type, props, ...children) => ({ type, props: props ?? {}, children: children.flat(Infinity) })
const { boardOf, needLinesOf, paneParts, parseFetch, tableText } = await import('./sources.ts')
const { plain } = await import('./elements.ts')
const { needsEl } = await import('./units-actions.tsx')

const NOW = Date.UTC(2026, 11, 7, 18, 0, 0)
const ago = min => new Date(NOW - min * 60_000).toISOString()
const PATHS = [
  { label: 'test', path: 'tests/test_cart.py', line: 212 },
  { label: 'log', path: 'c2-3850.test', line: null },
  { label: 'changed', path: 'web/upload.css', line: null },
  { label: 'finding', path: 'src/upload.ts', line: 40 },
]
const WAITING = { card: 'c1-3861', issue: 3861, title: 'Fast lane lands through Conveyor', sentence: 'Staff land Fast lane changes as a card.', since: ago(12), paths: PATHS }
const BLOCKED = { card: 'c2-3850', issue: 3850, title: 'Logo upload', reason: 'review 3 was NO-GO: the sanitizer drops every path', since: ago(90), paths: PATHS }
const ASKED = { card: 'c3-3870', issue: 3870, title: 'Cart totals', reason: 'test failed at the cart total', since: ago(60), paths: PATHS,
  foreman: { note: 'Should the cart round down?', ask: true, since: ago(30) } }
const SNAP = {
  time: ago(0), day: '2026-12-07', needsYou: { waiting: [WAITING], blocked: [BLOCKED, ASKED] }, belt: [], queue: { next: [] }, landed: [], health: {},
  cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
const fetched = `paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify(SNAP)}\n`
const state = () => ({ now: NOW, ...boardOf(parseFetch(fetched)), limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
// Any trace of a path line: a path, a `<label> <path>` run, or a Markdown run (the links were one).
const NAMES = ['tests/test_cart.py', 'c2-3850.test', 'web/upload.css', 'src/upload.ts']
const KEPT = ['Fast lane lands through Conveyor', 'Staff land Fast lane changes as a card.', 'Logo upload', 'the sanitizer drops every path',
  'Cart totals', 'Should the cart round down?']
const kept = (where, text, also = []) => {
  for (const t of [...KEPT, ...also]) assert.ok(text.includes(t), `${where}: ${t} is gone`)
  for (const p of NAMES) assert.ok(!text.includes(p), `${where}: ${p} is drawn`)
}

test('a Needs-you card whose snapshot still has paths draws no path line in the pane or /units', () => {
  const s = state()
  assert.deepEqual(s.snap?.needs.map(n => n.card), ['c1-3861', 'c2-3850', 'c3-3870'])
  for (const n of s.snap?.needs ?? []) assert.equal('paths' in n, false, `${n.card} keeps its paths`)
  // Wide enough that a short line keeps the whole reason, which the pane cuts at its width.
  const { top, rest, needs } = paneParts(s, 200, 0, true)
  const lines = [...top, ...rest, ...needs]
  assert.equal(lines.some(l => l.some(x => 'md' in x)), false, 'a line has a Markdown link')
  kept('pane', lines.map(plain).join('\n'))
  kept('/units', tableText(s, 100))
})

// The text of a drawn tree (globalThis.h's nodes): each string, an Image's alt, and a Button's label.
const textOf = el => (el == null || el === false ? '' : typeof el === 'string' || typeof el === 'number' ? String(el)
  : Array.isArray(el) ? el.map(textOf).join('\n')
  : [el.props?.alt, el.props?.label, ...(el.children ?? []).map(textOf)].filter(Boolean).join('\n'))

test('the Needs you tab draws a card with paths with no path line, and keeps its title, reason, pictures and note', async () => {
  const s = state(), snap = s.snap
  const ui = { Box: 'Box', Text: 'Text', Button: 'Button', Image: 'Image' }
  const $ = { plugin: { root: '/nonexistent' }, fs: { read: () => Promise.reject(new Error('no file')) }, process: { run: () => Promise.reject(new Error('no run')) } }
  const ctx = { main: '/r/main', fetch: async () => '/nonexistent/units-fetch.sh' }
  // As units.tsx draws a Line: one Text a run.
  const lines = (ls, k) => ls.map((l, i) => h('Box', { key: `${k}${i}` }, ...l.map(x => h('Text', {}, x.t))))
  const { el, rows } = await needsEl($, ui, s, snap, 200, ctx, [], lines)
  assert.equal(rows.lines.some(l => l.some(x => 'md' in x)), false, 'a line has a Markdown link')
  const text = `${textOf(el)}\n${rows.lines.map(plain).join('\n')}`
  // The card waiting for a yes keeps its Before and After pictures (here their alts: no picture file is read).
  kept('Needs you tab', text, ['Before: none taken', 'After: the card\'s change'])
  // The tab's own card lines are needLinesOf's, with no links beside them.
  for (const n of snap.needs) for (const l of needLinesOf(s, n, 199, true)) assert.ok(text.includes(plain(l).trim()), `${n.card}: ${plain(l)} is not drawn`)
})

test('the Chat card draws a card with paths with no path line and no Copy button, and keeps the rest', () => {
  const html = readFileSync(new URL('../desktop/units-mcp/view.html', import.meta.url), 'utf8')
  const dom = new JSDOM(html, { runScripts: 'dangerously', url: 'https://view.test/' })
  try {
    const { window } = dom
    // An older server's structured content still gives each card's paths (need_paths), and an older snapshot too.
    const content = {
      readAt: ago(0), own: 'bookstore', host: { name: 'buildbox' }, foreman: null,
      records: [{ repo: 'bookstore', snapshot: SNAP }], belt: [],
      paths: ['c1-3861', 'c2-3850', 'c3-3870'].map(card => ({ repo: 'bookstore', card, paths: PATHS })),
      shots: [{ repo: 'bookstore', card: 'c1-3861', before: { alt: 'Before: none taken' }, after: { alt: 'After: the card\'s change' } }],
    }
    window.dispatchEvent(new window.MessageEvent('message', { data: { jsonrpc: '2.0', method: 'ui/notifications/tool-result', params: { structuredContent: content } } }))
    const needs = window.document.getElementById('needs')
    assert.ok(needs, 'no Needs you list')
    assert.equal(needs.querySelectorAll('li').length, 3)
    assert.equal(needs.querySelectorAll('button').length, 0, 'a card has a button (Copy)')
    // The Chat card shows a card the Foreman asks about with its note in place of its reason.
    kept('Chat card', needs.textContent ?? '', ['Before: none taken', 'After: the card\'s change'])
    assert.equal(needs.querySelectorAll('.u-shots figure').length, 2, 'the pictures are gone')
  } finally {
    dom.window.close()
  }
})
