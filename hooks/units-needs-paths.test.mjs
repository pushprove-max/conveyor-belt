// SPDX-License-Identifier: Apache-2.0
// A card that needs you has no evidence file line under it (#3071): an older engine's snapshot still gives each
// needsYou card its paths (test, log, changed, finding), and the pane, the Needs you tab, /units and the Chat card draw
// none of them; the card's title, reason, pictures and Foreman's note stay. The Chat card also keeps the focus over
// its refresh.
// Bug: a Needs-you card drew `test tests/test_cart.py:212 · log c2-3850.test · ...` under its reason, as links in the
// pane and the Needs you tab, as text in /units, and as one path a line with a Copy button in the Chat card.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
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
const { boardOf, needLinesOf, paneParts, parseFetch, pickModel, tableText } = await import('./sources.ts')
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
// The waiting card's saved Before and After PNGs (two different 1x1 PNGs), as the snapshot names them for its patch.
const PNG_BEFORE = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII='
const PNG_AFTER = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC'
const BASE = 'abcdef0'.padEnd(40, '1'), BEFORE = `${'b'.repeat(40)}.png`, AFTER = `${'a'.repeat(40)}.png`
const WAITING = { card: 'c1-3861', issue: 3861, title: 'Fast lane lands through Conveyor', sentence: 'Staff land Fast lane changes as a card.', since: ago(12), paths: PATHS,
  patch: 'p1', shots: { patch: 'p1', baseCommit: BASE, shots: [{ file: AFTER, beforeFile: BEFORE }] } }
const BLOCKED = { card: 'c2-3850', issue: 3850, title: 'Logo upload', reason: 'review 3 was NO-GO: the sanitizer drops every path', since: ago(90), paths: PATHS }
const ASKED = { card: 'c3-3870', issue: 3870, title: 'Cart totals', reason: 'test failed at the cart total', since: ago(60), paths: PATHS,
  foreman: { note: 'Should the cart round down?', ask: true, since: ago(30) } }
const SNAP = {
  time: ago(0), day: '2026-12-07', needsYou: { waiting: [WAITING], blocked: [BLOCKED, ASKED] }, belt: [], queue: { next: [] }, landed: [], health: {},
  cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}
const fetchedOf = snap => `paths\t/r/ws\t/r/home\tbookstore\nfast\tnone\nhost\tbuildbox\tssh\t0\nbookstore\t${JSON.stringify(snap)}\n`
const state = (snap = SNAP) => ({ now: NOW, ...boardOf(parseFetch(fetchedOf(snap))), limit: null, fast: { state: 'unread' }, research: { state: 'none' } })
// The same snapshot on a project with no screenshots: the waiting card has no saved pictures.
const { patch: _patch, shots: _shots, ...BARE } = WAITING
const NO_PICS = { ...SNAP, needsYou: { ...SNAP.needsYou, waiting: [BARE] } }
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
  // The fetch has a file mode, finds each picture the card names at /pics/<name>, and each file is its own PNG.
  const FETCH = '/nonexistent/units-fetch.sh'
  const $ = {
    plugin: { root: '/nonexistent' }, clock: { now: async () => NOW },
    fs: { read: async (f, o) => (f === FETCH ? 'if [ "$mode" = file ]' : o?.as === 'bytes' && f === `/pics/${BEFORE}` ? { base64: PNG_BEFORE }
      : o?.as === 'bytes' && f === `/pics/${AFTER}` ? { base64: PNG_AFTER } : Promise.reject(new Error('no file'))) },
    process: { run: async argv => (argv[2] === 'file' ? { exitCode: 0, stdout: `/pics/${argv.at(-1)}\n`, stderr: '' } : Promise.reject(new Error('no run'))) },
  }
  const ctx = { main: '/r/main', fetch: async () => FETCH }
  // As units.tsx draws a Line: one Text a run.
  const lines = (ls, k) => ls.map((l, i) => h('Box', { key: `${k}${i}` }, ...l.map(x => h('Text', {}, x.t))))
  const imagesOf = el => {
    const images = []
    const walk = x => { if (x && typeof x === 'object') { if (Array.isArray(x)) x.forEach(walk); else { if (x.type === 'Image') images.push(x.props); (x.children ?? []).forEach(walk) } } }
    walk(el)
    return images
  }
  // Bug it catches: a waiting card with no saved pictures (no screenshots on its project) draws no fallback text in
  // the pictures' place: picEl must draw each alt as text, with no Image.
  {
    const b = state(NO_PICS)
    const { el, rows } = await needsEl($, ui, b, b.snap, 200, ctx, [], lines)
    assert.deepEqual(imagesOf(el), [], 'a card with no saved pictures draws an Image')
    kept('Needs you tab, no pictures', `${textOf(el)}\n${rows.lines.map(plain).join('\n')}`, ['Before: none taken', 'After: the card\'s change'])
  }
  // The first drawing starts reading the pictures; the next, once they are read, draws them.
  await needsEl($, ui, s, snap, 200, ctx, [], lines)
  await new Promise(r => setTimeout(r, 0))
  const { el, rows } = await needsEl($, ui, s, snap, 200, ctx, [], lines)
  assert.equal(rows.lines.some(l => l.some(x => 'md' in x)), false, 'a line has a Markdown link')
  const text = `${textOf(el)}\n${rows.lines.map(plain).join('\n')}`
  kept('Needs you tab', text, ['Before: abcdef0', 'After: the card\'s change'])
  // Bug it catches: the waiting card's saved Before and After PNGs drawn as their alts only, not at all, swapped, or
  // one picture in both slots (the two files' bytes differ).
  assert.deepEqual(imagesOf(el).map(p => [p.alt, p.source?.png]), [['Before: abcdef0', PNG_BEFORE], ['After: the card\'s change', PNG_AFTER]], 'the pictures are gone')
  // The tab's own card lines are needLinesOf's, with no links beside them.
  for (const n of snap.needs) for (const l of needLinesOf(s, n, 199, true)) assert.ok(text.includes(plain(l).trim()), `${n.card}: ${plain(l)} is not drawn`)
})

// The Chat card's Needs you list, drawn from the server's content with these shots, given to check.
const chatNeeds = (shots, check) => {
  const html = readFileSync(new URL('../desktop/units-mcp/view.html', import.meta.url), 'utf8')
  const dom = new JSDOM(html, { runScripts: 'dangerously', url: 'https://view.test/' })
  try {
    const { window } = dom
    // An older server's structured content still gives each card's paths (need_paths), and an older snapshot too.
    const content = {
      readAt: ago(0), own: 'bookstore', host: { name: 'buildbox' }, foreman: null,
      records: [{ repo: 'bookstore', snapshot: SNAP }], belt: [],
      paths: ['c1-3861', 'c2-3850', 'c3-3870'].map(card => ({ repo: 'bookstore', card, paths: PATHS })),
      shots,
    }
    window.dispatchEvent(new window.MessageEvent('message', { data: { jsonrpc: '2.0', method: 'ui/notifications/tool-result', params: { structuredContent: content } } }))
    check(window.document.getElementById('needs'))
  } finally {
    dom.window.close()
  }
}

test('the Chat card draws a waiting card with no saved pictures with each picture\'s fallback text', () => {
  // Bug it catches: on a project with no screenshots the server gives each picture its alt and no PNG, and shotsOf
  // draws no text in the pictures' place (or an empty img).
  chatNeeds([{ repo: 'bookstore', card: 'c1-3861', before: { alt: 'Before: none taken' }, after: { alt: 'After: the card\'s change' } }], needs => {
    assert.ok(needs, 'no Needs you list')
    assert.equal(needs.querySelectorAll('img').length, 0, 'a card with no saved pictures draws an img')
    const alts = [...needs.querySelectorAll('.u-shots figure .alt')].map(a => a.textContent)
    assert.deepEqual(alts, ['Before: none taken', 'After: the card\'s change'], 'the fallback text is gone')
    kept('Chat card, no pictures', needs.textContent ?? '')
  })
})

test('the Chat card draws a card with paths with no path line and no Copy button, and keeps the rest', () => {
  chatNeeds([{ repo: 'bookstore', card: 'c1-3861', before: { alt: 'Before: none taken', png: PNG_BEFORE }, after: { alt: 'After: the card\'s change', png: PNG_AFTER } }], needs => {
    assert.ok(needs, 'no Needs you list')
    assert.equal(needs.querySelectorAll('li').length, 3)
    assert.equal(needs.querySelectorAll('button').length, 0, 'a card has a button (Copy)')
    // The Chat card shows a card the Foreman asks about with its note in place of its reason.
    kept('Chat card', needs.textContent ?? '')
    // Bug it catches: the waiting card's saved Before and After PNGs drawn as their alts only, not at all, swapped, or
    // one picture in both slots (the two PNGs' bytes differ).
    const imgs = [...needs.querySelectorAll('.u-shots figure img')].map(i => [i.getAttribute('alt'), i.getAttribute('src')])
    assert.deepEqual(imgs, [['Before: none taken', `data:image/png;base64,${PNG_BEFORE}`], ['After: the card\'s change', `data:image/png;base64,${PNG_AFTER}`]], 'the pictures are gone')
  })
})

// Bug it catches: the Chat card's 30 s refresh (a new tool result, drawn by take()) replaced the list tabs, so the tab
// the user had picked lost the focus and the next ArrowRight picked nothing. A jsdom test: focus is the page's own.
test('the Chat card keeps the focus on the picked list tab over a refresh, so ArrowRight picks the next tab', () => {
  const dom = new JSDOM(readFileSync(new URL('../desktop/units-mcp/view.html', import.meta.url), 'utf8'), { runScripts: 'dangerously', url: 'https://view.test/' })
  try {
    const { window } = dom, doc = window.document
    const result = () => window.dispatchEvent(new window.MessageEvent('message', { data: { jsonrpc: '2.0', method: 'ui/notifications/tool-result',
      params: { structuredContent: { readAt: ago(0), own: 'bookstore', host: { name: 'buildbox' }, foreman: null, records: [{ repo: 'bookstore', snapshot: SNAP }], belt: [] } } } }))
    result()
    doc.querySelector('[data-tab="belt"]').click()
    assert.equal(doc.activeElement?.dataset.tab, 'belt', 'a click on On the belt did not focus it')
    result()
    assert.equal(doc.activeElement?.dataset.tab, 'belt', 'the refresh took the focus off On the belt')
    doc.activeElement.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
    assert.equal(doc.querySelector('[data-tab="landed"]').getAttribute('aria-selected'), 'true', 'ArrowRight after the refresh did not pick Landed')
  } finally {
    dom.window.close()
  }
})

// Bug it catches (#3111): PICK ORDER showed "3 of 9 done" for a parent of 9 parts, 3 closed, 5 landed and still open
// (Land as pr) and 1 in work. The entry is the one the snapshot's writer (snapopen.openpart()) makes for that parent:
// one python3 run of conveyor/pylib/tests/partsfx.py, as the writer is Python and /units reads its output, so with
// the writer's count taken out the line is "3 of 9 done" and this fails. /units draws the counts and does not count
// again. A snapshot from an older engine, with no notClosed, keeps the plain line.
test('/units PICK ORDER counts a landed part not closed yet as done, and says how many are not closed', () => {
  const um = JSON.parse(execFileSync('python3', ['-S', fileURLToPath(new URL('../conveyor/pylib/tests/partsfx.py', import.meta.url))], { encoding: 'utf8' }))
  const line = snap => pickModel(state(snap).snap, 100).map(plain).find(l => l.includes('#74')) ?? ''
  assert.match(line({ ...SNAP, open: { umbrellas: [um] } }), /#74 +8 of 9 done, 5 not closed yet · #83 in flight {2}the plan/)
  const { notClosed: _n, ...old } = um
  assert.match(line({ ...SNAP, open: { umbrellas: [{ ...old, done: 3 }] } }), /#74 +3 of 9 done · #83 in flight {2}the plan/)
})
// Bug it catches: in a 24-column dock (ID column 7, 15 columns for Parts) the parent's row was cut at the width to
// "8 of 9 done, 5…", losing "not closed yet" and "#83 in flight". The counts wrap under Parts, cut nowhere.
test('/units PICK ORDER wraps a parent\'s counts under Parts in a narrow dock, cutting none of them', () => {
  const um = JSON.parse(execFileSync('python3', ['-S', fileURLToPath(new URL('../conveyor/pylib/tests/partsfx.py', import.meta.url))], { encoding: 'utf8' }))
  const lines = pickModel(state({ ...SNAP, open: { umbrellas: [um] } }).snap, 24).map(plain)
  const at = lines.findIndex(l => l.startsWith('#74 '))
  const rows = lines.slice(at, at + 5)
  assert.ok(rows.every(l => l.length <= 24 && !l.includes('…')), rows.join('\n'))
  assert.equal(rows.join(' ').replace(/^#74 +/, '').replace(/ +/g, ' '), '8 of 9 done, 5 not closed yet · #83 in flight the plan')
})
