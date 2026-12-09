// SPDX-License-Identifier: Apache-2.0
// The Chat card (desktop/units-mcp/view.html) gives the focus back over its 30 s refresh with no scroll.
// Bug it catches: the refresh focused the replacement tab with default scrolling, so the large view scrolled back to
// the tab the user had focused and then scrolled away from. A jsdom test: focus is the page's own; jsdom has no
// layout, so the check reads the options focus() is given.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { JSDOM } from 'jsdom'

const NOW = new Date(Date.UTC(2026, 11, 7, 18, 0, 0)).toISOString()
const SNAP = {
  time: NOW, day: NOW.slice(0, 10), needsYou: { waiting: [], blocked: [] }, belt: [], queue: { next: [] }, landed: [], health: {},
  cost: { today: 0, week: 0, perLanded: null, landedAfter: {}, unpricedSteps: 0 },
}

test('the Chat card refresh gives the focus back to the picked tab with no scroll', () => {
  const dom = new JSDOM(readFileSync(new URL('../desktop/units-mcp/view.html', import.meta.url), 'utf8'), { runScripts: 'dangerously', url: 'https://view.test/' })
  try {
    const { window } = dom, doc = window.document
    const result = () => window.dispatchEvent(new window.MessageEvent('message', { data: { jsonrpc: '2.0', method: 'ui/notifications/tool-result',
      params: { structuredContent: { readAt: NOW, own: 'bookstore', host: { name: 'buildbox' }, foreman: null, records: [{ repo: 'bookstore', snapshot: SNAP }], belt: [] } } } }))
    result()
    doc.querySelector('[data-tab="belt"]').click()
    const calls = []
    const focus = window.HTMLElement.prototype.focus
    window.HTMLElement.prototype.focus = function (opts) { calls.push([this.dataset.tab, { ...opts }]); return focus.call(this, opts) }
    try { result() } finally { window.HTMLElement.prototype.focus = focus }
    assert.deepEqual(calls, [['belt', { preventScroll: true }]], 'the refresh focused the tab with scrolling, or focused another control')
  } finally {
    dom.window.close()
  }
})

// Bug it catches: an arrow key on a tab redrew the card, which gave the focus back to the old tab, and only then
// focused the new one: two focus events for one key press, so a screen reader could read out the old tab first.
test('an arrow key on a Chat card tab focuses only the tab it picks', () => {
  const dom = new JSDOM(readFileSync(new URL('../desktop/units-mcp/view.html', import.meta.url), 'utf8'), { runScripts: 'dangerously', url: 'https://view.test/' })
  try {
    const { window } = dom, doc = window.document
    window.dispatchEvent(new window.MessageEvent('message', { data: { jsonrpc: '2.0', method: 'ui/notifications/tool-result',
      params: { structuredContent: { readAt: NOW, own: 'bookstore', host: { name: 'buildbox' }, foreman: null, records: [{ repo: 'bookstore', snapshot: SNAP }], belt: [] } } } }))
    doc.querySelector('[data-tab="belt"]').focus()
    const calls = []
    const focus = window.HTMLElement.prototype.focus
    window.HTMLElement.prototype.focus = function (opts) { calls.push(this.dataset.tab); return focus.call(this, opts) }
    try {
      doc.activeElement.dispatchEvent(new window.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
    } finally { window.HTMLElement.prototype.focus = focus }
    assert.deepEqual(calls, ['landed'], 'one ArrowRight focused another tab before, or instead of, the tab it picked')
    assert.equal(doc.activeElement.dataset.tab, 'landed')
  } finally {
    dom.window.close()
  }
})
