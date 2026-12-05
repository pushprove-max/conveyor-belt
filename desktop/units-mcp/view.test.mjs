// SPDX-License-Identifier: Apache-2.0
// view.html, the /units view in Claude Desktop, drawn in jsdom with a stand-in host (MCP Apps: JSON-RPC over
// postMessage) from the units tool's structured content for fixtures/units-answer.txt, as server.py gives it.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { JSDOM } from 'jsdom'
import { RATES } from '../../hooks/fixtures/metrics-rates.mjs'

process.env.TZ = 'UTC'
const HERE = dirname(fileURLToPath(import.meta.url))
// server.py's units() for the fixture answer read at 19:12 UTC with a weekly limit of 42.6% that resets 3d 5h 30m on,
// for a fetch that did not run, and for the answer with gadgetlab's snapshot not read (the fetch's null): the function,
// not the server, as the stdio session is server.test.py's.
const RESULTS = JSON.parse(execFileSync('python3', ['-c', `
import datetime, importlib.util, json, re, sys
spec = importlib.util.spec_from_file_location('s', sys.argv[1]); s = importlib.util.module_from_spec(spec); spec.loader.exec_module(s)
now = datetime.datetime(2026, 11, 26, 19, 12, tzinfo=datetime.timezone.utc)
text = open(sys.argv[2]).read()
limit = {'pct': 42.6, 'resetsAt': now + datetime.timedelta(days=3, hours=5, minutes=30)}
partial = re.sub(r'^gadgetlab\\t.*$', 'gadgetlab\\tnull', text, flags=re.M)
def with_paths(line, want):
    repo, _, snap = line.partition('\\t')
    if repo not in want or not snap.startswith('{'):
        return line
    j = json.loads(snap)
    for x in j['needsYou']['waiting'] + j['needsYou']['blocked']:
        x['paths'] = want[repo].get(x['card'], [])
    return repo + '\\t' + json.dumps(j)
paths = json.loads(sys.argv[3])
pathed = '\\n'.join(with_paths(l, paths) for l in text.split('\\n'))
def with_ask(line):
    repo, _, snap = line.partition('\\t')
    if repo != 'bakery':
        return line
    j = json.loads(snap)
    j['needsYou']['asks'] = [json.loads(sys.argv[4])]
    return repo + '\\t' + json.dumps(j)
asked = '\\n'.join(with_ask(l) for l in text.split('\\n'))
png = lambda n: s.PNG_HEAD + bytes(n - len(s.PNG_HEAD))
files = {'a' * 40 + '.png': png(100), 'b' * 40 + '.png': png(120), 'c' * 40 + '.png': png(90), 'd' * 40 + '.png': png(400 * 1024 + 1)}
kept = {'c20261126T120000-bakery-415': ('a', 'b'), 'c20261126T131502-bakery-412': ('c', 'd')}
def with_shots(line):
    repo, _, snap = line.partition('\\t')
    if repo != 'bakery':
        return line
    j = json.loads(snap)
    for x in j['needsYou']['waiting']:
        b, a = kept[x['card']]
        x['patch'] = 'p1'
        x['shots'] = {'patch': 'p1', 'baseCommit': '4958fb6' + '0' * 33, 'shots': [{'file': a * 40 + '.png', 'beforeFile': b * 40 + '.png'}]}
    return repo + '\\t' + json.dumps(j)
shot = '\\n'.join(with_shots(l) for l in text.split('\\n'))
print(json.dumps([s.units(text, now, limit), s.units(None, now), s.units(partial, now, limit), s.view_html(), s.units(pathed, now, limit), s.units(asked, now, limit),
                  s.units(shot, now, limit, lambda repo, card, f: files.get(f) if repo == 'bakery' else None)]))`,
join(HERE, 'server.py'), join(HERE, 'fixtures', 'units-answer.txt'), JSON.stringify({
  bakery: { 'c20261126T120000-bakery-415': [{ label: 'changed', path: '.claude/dashboard/queue.js', line: null }], 'c20261126T100000-bakery-399': [{ label: 'test', path: 'conveyor/tests/deps.test.sh', line: 212 }, { label: 'log', path: 'c20261126T100000-bakery-399.test', line: null }] },
  gadgetlab: { 'c20261126T090000-gadgetlab-80': [{ label: 'finding', path: 'lib/machine.sh', line: 607 }] },
}), JSON.stringify({
  card: 'c20261126T080000-bakery-420', issue: 420, name: null, title: 'Pick a cache', question: 'Which cache should `cart` use?',
  options: ['memory', 'disk'], since: '2026-11-26T18:12:00Z', paths: [{ label: 'log', path: 'c20261126T080000-bakery-420.out', line: null }],
})], { encoding: 'utf8' }))
// HTML: the view as server.py gives it, with the Board's metrics read in it (view_html). PATHED: the answer with
// paths on bakery's #415 (waiting for a yes: a changed file), #399 (a failed test at a line and its log) and
// gadgetlab's #80 (a finding). ASKED: the answer with bakery's #420 waiting for your decision, with its .out log.
// SHOT: the answer with screenshots kept for bakery's two cards waiting for a yes, read through units()' picture
// reader: #415's Before (100 bytes) and After (120 bytes), #412's Before (90 bytes) and an After of 400 KB + 1 byte.
const [GOOD, FAILED, PARTIAL, HTML, PATHED, ASKED, SHOT] = RESULTS

// The view with a host that answers each request with answer(method, params); sent: every message the view posted;
// tick: the view's 30 s refresh, run now. stored: the view's own storage before it loads (the Colours choice).
function open(answer, stored = {}) {
  const sent = [], timers = []
  const dom = new JSDOM(HTML, {
    runScripts: 'dangerously',
    url: 'https://view.example.com/',
    beforeParse(win) {
      Object.entries(stored).forEach(([k, v]) => win.localStorage.setItem(k, v))
      win.setInterval = (fn, ms) => timers.push({ fn, ms })
      const reply = (m) => setTimeout(() => win.dispatchEvent(new win.MessageEvent('message', { data: { jsonrpc: '2.0', id: m.id, result: answer(m.method, m.params) } })))
      Object.defineProperty(win, 'parent', { value: { postMessage: (m) => { sent.push(m); if (m.id !== undefined) reply(m) } } })
    },
  })
  const win = dom.window, doc = win.document
  const push = (result) => win.dispatchEvent(new win.MessageEvent('message', { data: { jsonrpc: '2.0', method: 'ui/notifications/tool-result', params: result } }))
  const tick = () => timers.filter(t => t.ms === 30000).forEach(t => t.fn())
  return { win, doc, sent, push, tick }
}
const settle = () => new Promise(r => setTimeout(r, 5))
// The host starts the view in mode and gives each display mode the view asks for.
const host = (tool, mode = 'inline') => (method, params) => (method === 'ui/initialize' ? { hostContext: { displayMode: mode } }
  : method === 'tools/call' ? tool : method === 'ui/request-display-mode' ? { mode: params.mode } : {})
const figures = (doc) => [...doc.querySelectorAll('.stats .stat')].map(s => `${s.querySelector('.stat-label').textContent} ${s.querySelector('.stat-fig').textContent}`)
const rows = (doc) => [...doc.querySelectorAll('#needs > li .issue')].map(x => x.textContent)

test('the inline card shows 5 figures, the first 5 needs-you rows, and N more, and the two buttons', async () => {
  // Bug it catches: the inline card grows with every card that needs you (an inner scroll, or a card taller than the
  // chat), or loses a figure or a button the approved mockup has.
  const v = open(host(GOOD))
  await settle()
  v.push(GOOD)
  await settle()
  assert.deepEqual(figures(v.doc), ['On belt 3 of 7', 'Ready 5', 'Waiting 2', 'Needs you 7', 'Day spend $63.10+'], 'figures for units-answer.txt')
  assert.deepEqual(rows(v.doc), ['#415', '#412', 'gadgetlab#80', 'gadgetlab#81', '#399'], 'the needs-you rows for units-answer.txt: your yes first, then the longest blocked')
  assert.equal(v.doc.getElementById('more')?.textContent, 'and 2 more', 'the rows left out of units-answer.txt')
  assert.deepEqual([...v.doc.querySelectorAll('.ucard-actions button')].map(b => b.textContent), ['Open the board', 'Read again'])
  // The weekly limit, as /units prints it: the view once said "weekly limit not read" whatever the Board kept.
  assert.equal(v.doc.getElementById('foot').textContent, 'Foreman has 1 · 1 landing, not counted · 19 landed today · weekly limit 43% · resets 3d 5h · read 7:12 PM', 'the foot line for units-answer.txt')
})

test('a project whose snapshot was not read leaves the day partial and says so', async () => {
  // Bug it catches: with gadgetlab's read failed and bakery's good, the card showed bakery's $61.34+ as the whole
  // day's spend, with a fresh read time and no word of the missing project.
  const v = open(host(PARTIAL))
  await settle()
  v.push(PARTIAL)
  await settle()
  assert.equal(figures(v.doc).at(-1), 'Day spend partial', 'Day spend for units-answer.txt with gadgetlab null')
  assert.match(v.doc.getElementById('foot').textContent, / · units: the gadgetlab snapshot cannot be read · read 7:12 PM$/, 'the foot line for units-answer.txt with gadgetlab null')
})

test('a blocked reason sets its code spans apart, without their backticks', async () => {
  // Bug it catches: the row escaped the whole reason as plain text, so `make pay` showed with its backticks.
  const data = structuredClone(GOOD)
  const blocked = data.structuredContent.records[0].snapshot.needsYou.blocked[0]
  blocked.reason = 'build: `make pay` failed at `web/pay.ts:12`. Nothing landed.'
  const v = open(host(data))
  await settle()
  v.doc.getElementById('board').click()
  await settle()
  v.push(data)
  await settle()
  const row = [...v.doc.querySelectorAll('#needs > li')].find(li => li.querySelector('.finding-at').textContent.endsWith(blocked.card))
  assert.deepEqual([...row.querySelectorAll('code.why-code')].map(c => c.textContent), ['make pay', 'web/pay.ts:12'], `the code spans of reason ${JSON.stringify(blocked.reason)}`)
  assert.equal(row.querySelector('.finding-claim').textContent, 'build: make pay failed at web/pay.ts:12. Nothing landed.', `reason ${JSON.stringify(blocked.reason)} as written, without its backticks`)
})

test('each path of a card that needs you shows as monospace text with a Copy button, and the view opens no file', async () => {
  // Bug it catches: the Chat view drops the card's paths (a blocked card's or a waiting card's changed file), puts one card's paths under a card of the same place in
  // another project, loses the line, or asks the host to open the file (it is on the build machine).
  const v = open(host(PATHED))
  await settle()
  v.push(PATHED)
  await settle()
  const copied = []
  let refuse = false
  Object.defineProperty(v.win.navigator, 'clipboard', { configurable: true, value: { writeText: (t) => (refuse ? Promise.reject(new Error('no')) : (copied.push(t), Promise.resolve())) } })
  const card = (issue) => [...v.doc.querySelectorAll('#needs > li')].find(li => li.querySelector('.issue').textContent === issue)
  const links = (issue) => [...card(issue).querySelectorAll('.u-links')].map(d => [d.querySelector('.lab').textContent, d.querySelector('.meta').textContent, d.querySelector('button.copy').textContent])
  assert.deepEqual(links('#399'), [['test', 'conveyor/tests/deps.test.sh:212', 'Copy'], ['log', 'c20261126T100000-bakery-399.test', 'Copy']], 'the paths of #399 in the answer with paths')
  assert.deepEqual(links('gadgetlab#80'), [['finding', 'lib/machine.sh:607', 'Copy']], 'the paths of gadgetlab#80 in the answer with paths')
  assert.deepEqual(links('#415'), [['changed', '.claude/dashboard/queue.js', 'Copy']], 'the changed file of #415, a card waiting for your yes')
  assert.deepEqual(links('#412'), [], 'a card with no paths in the answer with paths')
  // A style rule: jsdom has no layout and does not resolve var(--mono), so the rule the path's class takes is read.
  const rule = [...v.doc.styleSheets[0].cssRules].find(r => r.selectorText === '.u-links .meta')
  assert.equal(rule?.style.fontFamily, 'var(--mono)', 'a path is drawn in the monospace font')
  const before = v.sent.length
  const buttons = card('#399').querySelectorAll('button.copy')
  buttons[0].click()
  await settle()
  assert.deepEqual(copied, ['conveyor/tests/deps.test.sh:212'], 'Copy on the test path of #399 puts its text on the clipboard')
  assert.equal(buttons[0].textContent, 'Copied')
  // Bug it catches: every Copy button sent one path (the first one's), so each kind of path is copied once, by its own
  // button: the log of #399, the changed file of #415 and the finding of gadgetlab#80.
  buttons[1].click()
  card('#415').querySelector('button.copy').click()
  card('gadgetlab#80').querySelector('button.copy').click()
  await settle()
  assert.deepEqual(copied, ['conveyor/tests/deps.test.sh:212', 'c20261126T100000-bakery-399.test', '.claude/dashboard/queue.js', 'lib/machine.sh:607'],
    'Copy on the log of #399, the changed file of #415 and the finding of gadgetlab#80 each put its own path on the clipboard')
  refuse = true
  buttons[1].click()
  await settle()
  assert.equal(buttons[1].textContent, 'Not copied', 'Copy with a clipboard the host refuses')
  assert.deepEqual(v.sent.slice(before), [], 'a Copy sends the host nothing: no open-link and no tool call')
})

test('a card waiting for your decision shows in Needs you with its question, its .out log path and a Copy button', async () => {
  // Bug it catches: the Chat view lists only waiting and blocked cards, so a card whose build asks for the owner's
  // decision (needsYou.asks) is left out of Needs you, and its .out log path and Copy button never show.
  const v = open(host(ASKED))
  await settle()
  v.push(ASKED)
  await settle()
  assert.equal(figures(v.doc)[3], 'Needs you 8', 'the Needs you figure for units-answer.txt with one ask')
  // Bug it catches: the asks went after the cards waiting for your yes, or every approval went before every ask; the
  // cards that wait on you are one group, oldest first, so #420, asked before #415 and #412 waited, comes first.
  assert.deepEqual(rows(v.doc), ['#420', '#415', '#412', 'gadgetlab#80', 'gadgetlab#81'], 'the needs-you rows for units-answer.txt with one ask')
  const card = [...v.doc.querySelectorAll('#needs > li')].find(li => li.querySelector('.issue').textContent === '#420')
  assert.ok(card, `no row for the ask #420 in the inline rows ${JSON.stringify(rows(v.doc))}`)
  assert.equal(card.querySelector('.chip').textContent, 'waits for your decision', 'the chip of ask #420')
  assert.equal(card.querySelector('.finding-claim').textContent, 'Which cache should cart use?', 'the question of ask #420, without its backticks')
  assert.equal(card.querySelector('.finding-at').textContent, 'waiting 1h 0m · c20261126T080000-bakery-420', 'the time and card of ask #420, asked an hour before the 19:12 read')
  assert.deepEqual([...card.querySelectorAll('.u-links')].map(d => [d.querySelector('.lab').textContent, d.querySelector('.meta').textContent, d.querySelector('button.copy').textContent]),
    [['log', 'c20261126T080000-bakery-420.out', 'Copy']], 'the .out log path of ask #420')
})

// The pictures of a card's row: [its name or alt, the img's src and alt, or null where its alt shows in its place].
const pics = (li) => [...li.querySelectorAll('.u-shot')].map(f => {
  const img = f.querySelector('img')
  return img ? [f.textContent, img.getAttribute('src'), img.getAttribute('alt')] : [f.querySelector('.alt').textContent, null, null]
})

test('a visible-change card shows its Before and After pictures, and the alt of one the server left out', async () => {
  // Bug it catches (#2868 D5): the Chat card shows a visible change with no picture, so the owner approves it unseen;
  // or a picture the server left out (over 400 KB) shows as a broken image, with no alt; or a picture shows on the
  // wrong card, or swapped; or units() does not hand its reader to pictures() (the tool fails, or gives no picture).
  // SHOT goes through server.py units() with a picture reader: #415 has both, #412's After is over 400 KB.
  const data = structuredClone(SHOT)
  const v = open(host(data))
  await settle()
  v.push(data)
  await settle()
  const src = (n) => `data:image/png;base64,${Buffer.concat([Buffer.from('89504e470d0a1a0a0000000d49484452', 'hex'), Buffer.alloc(n - 16)]).toString('base64')}`
  const li = (id) => [...v.doc.querySelectorAll('#needs > li')].find(x => x.querySelector('.issue').textContent === id)
  assert.deepEqual(pics(li('#415')), [['Before', src(100), 'Before: 4958fb6'], ['After', src(120), "After: the card's change"]], 'the pictures of #415')
  assert.deepEqual(pics(li('#412')), [['Before', src(90), 'Before: 4958fb6'], ["After: the card's change", null, null]], 'the pictures of #412, whose After is over 400 KB')
  assert.deepEqual(pics(li('#399')), [], 'a blocked card has no pictures')
  // Bug it catches: the pictures sit under the evidence links, not in their own column beside the card's text as in
  // the approved Chat mockup. jsdom has no layout, so the check is the row's two columns: the text, then the pictures,
  // and the style the page's sheet gives the row: a grid of two columns (without the .row.has-shots rule the row
  // computes as a list item and the pictures stack under the text), while a row with no pictures is no grid.
  assert.deepEqual([...li('#415').children].map(c => c.className), ['u-text', 'u-shots'], 'the columns of #415')
  assert.ok(li('#415').querySelector('.u-text .finding-claim'), 'the card text is in the left column')
  const grid = (id) => { const s = v.win.getComputedStyle(li(id)); return [s.display, s.gridTemplateColumns] }
  assert.deepEqual(grid('#415'), ['grid', 'minmax(0px, 1fr) auto'], 'the row of #415 lays its text and pictures side by side')
  assert.notEqual(grid('#399')[0], 'grid', 'a row with no pictures keeps the plain row layout')
})

test('the tabs Needs you, On the belt and Landed switch the list, and the card has no action button', async () => {
  // Bug it catches: the Chat view has no tabs of the approved mockup, so the cards on the belt and those landed
  // today are only in full screen or not there at all; or the view grows a button that acts on a card (it only reads),
  // checked on each tab, Needs you with its visible-change cards' pictures (SHOT) first.
  const data = structuredClone(SHOT)
  const landed = (n, step, at) => ({ card: `c1-${n}`, issue: n, title: `Card ${n}`, step, time: `2026-11-26T${at}:00Z` })
  data.structuredContent.records[0].snapshot.landed = [landed(401, 'landed', '18:30'), landed(402, 'closed', '18:00'),
    landed(403, 'landed', '10:00'), landed(404, 'landed', '09:30'), landed(405, 'landed', '09:00')]
  data.structuredContent.records[1].snapshot.landed = [landed(90, 'landed', '12:00')]
  const v = open(host(data))
  await settle()
  v.push(data)
  await settle()
  const acts = () => [...v.doc.querySelectorAll('#units button')].filter(b => !b.closest('.u-tabs, .tools, .ucard-actions') && !b.classList.contains('copy')).map(b => b.textContent)
  const tabs = () => [...v.doc.querySelectorAll('.u-tabs [role=tab]')].map(t => `${t.textContent}${t.getAttribute('aria-selected') === 'true' ? ' *' : ''}`)
  assert.deepEqual(tabs(), ['Needs you7 *', 'On the belt 4', 'Landed 19'], 'the tabs for units-answer.txt, Needs you first')
  assert.ok(v.doc.querySelector('#needs .u-shot img'), 'Needs you shows a visible-change card with its pictures')
  assert.deepEqual(acts(), [], 'buttons under Needs you other than the tabs, the head tools, Copy, Open the board and Read again')
  v.doc.querySelector('.u-tabs [data-tab=belt]').click()
  await settle()
  assert.deepEqual(tabs()[1], 'On the belt 4 *')
  assert.deepEqual(acts(), [], 'buttons under On the belt')
  assert.deepEqual([...v.doc.querySelectorAll('#belt-rows > li .issue')].map(x => x.textContent), ['#431', '#436', '#429', 'gadgetlab#88'], 'the belt rows, in the snapshot\'s order')
  assert.equal(v.doc.getElementById('needs'), null, 'Needs you is not drawn under On the belt')
  v.doc.activeElement.dispatchEvent(new v.win.KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
  await settle()
  assert.equal(v.doc.activeElement.dataset.tab, 'landed', 'ArrowRight moves the focus to Landed')
  assert.deepEqual([...v.doc.querySelectorAll('#landed-rows > li')].map(x => `${x.querySelector('.issue').textContent} ${x.querySelector('.chip').textContent}`),
    ['#401 landed 6:30 PM', '#402 closed 6:00 PM', 'gadgetlab#90 landed 12:00 PM', '#403 landed 10:00 AM', '#404 landed 9:30 AM'],
    // Bug it catches: the inline card takes the first five of the projects' lists joined, so gadgetlab's noon landing
    // is cut for bakery's morning ones.
    'the inline Landed rows: the newest five of both projects')
  assert.deepEqual(acts(), [], 'buttons under Landed')
})

test('the view answers the host teardown and reads no more after it', async () => {
  // Bug it catches: the host closes the view and waits on ui/resource-teardown for an answer that never comes, and
  // the 30 s refresh keeps calling the units tool from a closed view.
  const v = open(host(GOOD))
  await settle()
  v.win.dispatchEvent(new v.win.MessageEvent('message', { data: { jsonrpc: '2.0', id: 'td-1', method: 'ui/resource-teardown', params: {} } }))
  await settle()
  // Through JSON: the message is an object of the page's realm, which deepEqual never finds equal to one of this one.
  assert.deepEqual(JSON.parse(JSON.stringify(v.sent.find(m => m.id === 'td-1') ?? null)), { jsonrpc: '2.0', id: 'td-1', result: {} }, 'the answer to ui/resource-teardown id td-1')
  v.tick()
  await settle()
  assert.equal(v.sent.filter(m => m.method === 'tools/call').length, 0, 'a refresh called the units tool after ui/resource-teardown')
})

test('a failed refresh keeps the last data and gives the time of the last good read', async () => {
  // Bug it catches: a read that fails (the host down, ssh unreachable) blanks the card, or shows the old data as if it
  // were just read.
  const v = open(host(FAILED))
  await settle()
  v.push(GOOD)
  await settle()
  v.tick()
  await settle()
  assert.ok(v.sent.some(m => m.method === 'tools/call' && m.params.name === 'units'), 'the 30 s refresh did not call the units tool')
  assert.deepEqual(figures(v.doc), ['On belt 3 of 7', 'Ready 5', 'Waiting 2', 'Needs you 7', 'Day spend $63.10+'], 'figures after a failed read of units-answer.txt')
  assert.equal(rows(v.doc).length, 5, 'needs-you rows after a failed read')
  assert.match(v.doc.getElementById('foot').textContent, /last good read 7:12 PM · this read failed: units: the Conveyor snapshot cannot be read \(the fetch did not run\)$/)
})

test('Read again calls the units tool, and Open the board asks for full screen and lists every row', async () => {
  // Bug it catches: a button that does nothing, or a full-screen board cut to the inline card's five rows.
  const v = open(host(GOOD))
  await settle()
  v.push(GOOD)
  await settle()
  const calls = () => v.sent.filter(m => m.method === 'tools/call').length
  v.doc.getElementById('again').click()
  await settle()
  assert.equal(calls(), 1, 'Read again did not call the units tool')
  v.doc.getElementById('board').click()
  await settle()
  assert.ok(v.sent.some(m => m.method === 'ui/request-display-mode' && m.params.mode === 'fullscreen'), 'Open the board did not ask for full screen')
  assert.equal(rows(v.doc).length, 7, 'needs-you rows in full screen for units-answer.txt')
  assert.equal(v.doc.getElementById('more'), null)
})

test('each belt card has a 6 px step bar with its text, in the warning colour after 10 minutes in the step', async () => {
  // Bug it catches: the Chat view shows a belt card's step only as a chip, with no bar or step count; or a card stuck
  // in its step for 11 minutes looks like one that works; or a card with no step known draws a bar for a step.
  const data = structuredClone(GOOD)
  // #436's entry has no step (its snapshot step "test" is no step key of the engine's): no bar.
  data.structuredContent.belt[2].stepAt = '2026-11-26T19:01:00Z' // #429: 11 minutes before the 19:12 read
  const v = open(host(data))
  await settle()
  v.doc.getElementById('board').click()
  await settle()
  v.push(data)
  await settle()
  const bars = [...v.doc.querySelectorAll('.step')].map(s => {
    const bar = s.querySelector('[role=progressbar]')
    return [s.closest('li').querySelector('.issue').textContent, s.querySelector('.step-text').textContent, bar.getAttribute('aria-label'),
      bar.getAttribute('aria-valuenow'), bar.getAttribute('aria-valuemax'), bar.querySelector('i').style.width, s.classList.contains('is-slow')]
  })
  assert.deepEqual(bars, [
    ['#431', 'Fix · step 3 of 6 · round 2', 'Fix', '2', '6', '33%', false],
    ['#429', 'Push · step 6 of 6 · round 2', 'Push', '5', '6', '83%', true],
    ['gadgetlab#88', 'Build · step 1 of 6', 'Build', '0', '6', '0%', false],
  ], 'the belt rows of units-answer.txt, #429 begun 11 minutes before the read, #436 with no step')
  // The bar's height, from the page's own style (jsdom draws no layout, so the rule is read, not measured).
  assert.match(v.doc.querySelector('style').textContent, /\.step-bar \{[^}]*height: 6px;/, 'the 6 px step bar rule')
})

// units-answer.txt with bakery's snapshot holding the shared metrics fixture (hooks/fixtures/metrics-rates.mjs), the
// one the Board's and /units' tests draw; gadgetlab's has no rates.
function withRates(edit = (r) => r) {
  const data = structuredClone(GOOD)
  data.structuredContent.records[0].snapshot.metrics = { rates: edit(structuredClone(RATES)) }
  return data
}
const tableOf = (doc, key) => [...doc.querySelectorAll(`#metrics [data-table="${key}"] tbody tr`)].map(tr => [...tr.children].map(c => c.textContent))
const tabs = (doc) => [...doc.querySelectorAll('#metrics .tab')].map(t => `${t.textContent}${t.getAttribute('aria-selected') === 'true' ? ' (open)' : ''}`)

test('out of inline the view has the Metrics section with the 24 hours / 7 days switch and the Board\'s numbers', async () => {
  // Bug it catches (#2045): the Desktop view had no Metrics; or its switch drew the other period's window; or its
  // figures differ from the Board's for the same snapshot (dashboard-view.metrics-rates.test.mjs, the shared fixture).
  const data = withRates()
  const v = open(host(data, 'fullscreen'))
  await settle()
  v.push(data)
  await settle()
  assert.deepEqual(tabs(v.doc), ['24 hours', '7 days (open)'], '7 days is open at first, as on the Board')
  assert.deepEqual(tableOf(v.doc, 'steps'), [['Build', '$72.00', '60%', '$2.40'], ['Review', '$24.00', '20%', '$0.80'], ['Judge', '$12.00', '10%', '$0.40'], ['Fix', '$12.00', '10%', '$0.40']], 'Cost by step, 7 days')
  assert.deepEqual(tableOf(v.doc, 'projects'), [['bakery', '0.75', '$3.00', '$4.00'], ['gadgetlab', '—', '—', '—']], 'By project, 7 days: gadgetlab has no rates')
  v.doc.querySelector('#metrics .tab[data-period="h24"]').click()
  assert.deepEqual(tabs(v.doc), ['24 hours (open)', '7 days'])
  assert.deepEqual(tableOf(v.doc, 'steps'), [['Build', '$12.00', '60%', '$3.00'], ['Review', '$4.00', '20%', '$1.00'], ['Judge', '$2.00', '10%', '$0.50'], ['Fix', '$2.00', '10%', '$0.50']], 'Cost by step, 24 hours')
  assert.deepEqual(tableOf(v.doc, 'times').slice(0, 2), [['Slot wait', '2 min', '10 min'], ['Build', '15 min', '30 min']], 'Time in each step, Median and 90th percentile, 24 hours')
  // Each model with its steps, as the Board's By model gives them (the shared read, parts/metrics-read.js).
  assert.deepEqual(tableOf(v.doc, 'models'), [['Opus 4.1 (build, fix)', '$4.00', '1.5M', '80%'], ['gpt-5-codex (review)', '$1.00', '400k', '20%']], 'By model, 24 hours')
  assert.deepEqual(tableOf(v.doc, 'projects'), [['bakery', '0.50', '$2.50', '$5.00'], ['gadgetlab', '—', '—', '—']], 'By project, 24 hours')
  // A period with no landed card: none for both, as on the Board and in /units.
  v.push(withRates((r) => ({ ...r, h24: { ...r.h24, landed: 0 } })))
  await settle()
  assert.equal(v.doc.querySelector('#metrics [data-none="times"]')?.textContent, 'Median: none · 90th percentile: none', 'h24 with landed: 0')
})

test('By project keeps a project whose snapshot was not read, with no figures', async () => {
  // Bug it catches: Metrics took only the snapshots read, so a project whose read failed left By project with no row
  // and no sign it was missing.
  const data = structuredClone(PARTIAL)
  data.structuredContent.records[0].snapshot.metrics = { rates: structuredClone(RATES) }
  const v = open(host(data, 'fullscreen'))
  await settle()
  v.push(data)
  await settle()
  assert.equal(data.structuredContent.records[1].snapshot, null, 'the fixture has gadgetlab not read')
  assert.deepEqual(tableOf(v.doc, 'projects'), [['bakery', '0.75', '$3.00', '$4.00'], ['gadgetlab', '—', '—', '—']], 'By project, 7 days, gadgetlab not read')
})

test('⤢ Expand moves the view to full screen and back, and the inline card has no Metrics', async () => {
  // Bug it catches (#2045): the view had no way to full screen but Open the board, or none back from it; and the
  // inline card grew by the Metrics section.
  const data = withRates()
  const v = open(host(data))
  await settle()
  v.push(data)
  await settle()
  const expand = () => v.doc.getElementById('expand')
  assert.equal(v.doc.getElementById('metrics'), null, 'no Metrics in the inline card')
  assert.equal(expand().textContent, '⤢ Expand')
  expand().click()
  await settle()
  assert.equal(v.sent.filter(m => m.method === 'ui/request-display-mode').at(-1)?.params.mode, 'fullscreen', 'Expand asked for full screen')
  assert.ok(v.doc.body.classList.contains('is-full') && expand().getAttribute('aria-pressed') === 'true', 'the full-screen state after Expand')
  assert.ok(v.doc.getElementById('metrics'), 'Metrics in full screen')
  expand().click()
  await settle()
  assert.equal(v.sent.filter(m => m.method === 'ui/request-display-mode').at(-1)?.params.mode, 'inline', 'Expand in full screen asked for the mode before it')
  assert.ok(!v.doc.body.classList.contains('is-full') && expand().getAttribute('aria-pressed') === 'false', 'out of the full-screen state after Expand again')
})

test('the Colours switch changes the theme and keeps it in the view\'s storage, read at load', async () => {
  // Bug it catches (#2045): the view had one theme, the system's, with no switch; or the choice was lost at the next load.
  const v = open(host(GOOD), { 'conveyor-units-theme': 'dark' })
  await settle()
  const root = v.doc.documentElement, sw = () => v.doc.getElementById('colours')
  assert.equal(root.dataset.theme, 'dark', 'the stored choice dark, read at load')
  assert.equal(sw().getAttribute('aria-checked'), 'true')
  sw().click()
  assert.deepEqual([root.dataset.theme, sw().textContent, v.win.localStorage.getItem('conveyor-units-theme')], ['light', 'Colours: light', 'light'], 'Colours from dark')
  sw().click()
  assert.deepEqual([root.dataset.theme, sw().textContent, v.win.localStorage.getItem('conveyor-units-theme')], ['dark', 'Colours: dark', 'dark'], 'Colours from light')
  // With no choice stored (or one not of the two), the system's theme: jsdom has no dark system theme, so light.
  for (const stored of [{}, { 'conveyor-units-theme': 'purple' }]) {
    const u = open(host(GOOD), stored)
    await settle()
    assert.equal(u.doc.documentElement.dataset.theme, 'light', `the system theme with storage ${JSON.stringify(stored)}`)
  }
})
