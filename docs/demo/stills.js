// SPDX-License-Identifier: Apache-2.0
// Takes the README's pictures of the Board (docs/features/*.png) from the real Board page (.claude/dashboard), served
// on 127.0.0.1 from the demo's made-up timeline (timeline.js) by capture-board.js's open(), in headless Chrome.
// Usage, in docs/demo after `npm ci`: node stills.js [out dir]   writes each still below as <name>.png to out dir
// (docs/features by default), dark theme, at 2 device pixels a CSS pixel. Each is the box of one part of a view, at
// the CSS width of the picture it replaced (its width in pixels is twice that) and the part's own height.
// Nothing here reads a real Conveyor (capture-board.js serves timeline.js alone): read each picture before you keep it.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { address, ready, SEL, testRow } from './board-views.js';
import { open, setClock, sleep, story } from './capture-board.js';
import { browserPage, chatStory, ORDERS_HTML,withAudit, withSecondProject } from './terminal.js';
import { createTimeline, TEST_ANSWERS } from './timeline.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const OUT = path.resolve(process.argv[2] || path.join(HERE, '..', 'features'));
const rules = (group) => `.rules-set[data-set="${group}"]`;
const PAD = 16; // a Rules group's box has no margin of its own: its still has PAD CSS pixels of the panel round it
const slower = TEST_ANSWERS.explain.file;

// #41's Inspect on On the Belt opens its Card Inspector, then the tab named tab (its first tab, Steps & Timeline, with
// none).
async function inspect(page, tab) {
  await page.$$eval(SEL.beltRows, (rows) => rows.find((li) => li.textContent.includes('#41')).querySelector('[data-act="inspect"]').click());
  if (!tab) return;
  await page.waitForSelector('#card-inspect', { visible: true });
  await page.$$eval('#card-inspect [role="tab"], #card-inspect button', (bs, name) => bs.find((b) => b.textContent.trim().startsWith(name)).click(), tab);
}
// The Card Inspector is a drawer as tall as the window: its still ends under the last line of the tab shown.
const inspector = (page) => page.evaluate(() => {
  const d = document.querySelector('#card-inspect').getBoundingClientRect();
  const lines = Array.from(document.querySelectorAll('#card-inspect .sheet-body *')).filter((e) => e.offsetParent);
  return { x: d.x, y: d.y + window.scrollY, width: d.width, height: Math.max(...lines.map((e) => e.getBoundingClientRect().bottom)) - d.y + 24 };
});

// The top of the panel sel down to its heading named head: the panel's whole width, cut where that heading starts.
const upTo = (sel, head) => (page) => page.evaluate((s, name) => {
  const p = document.querySelector(s), r = p.getBoundingClientRect();
  const w = document.createTreeWalker(p, NodeFilter.SHOW_TEXT);
  let at = null;
  while (!at && w.nextNode()) if (w.currentNode.textContent.trim().toLowerCase() === name.toLowerCase()) at = w.currentNode.parentElement;
  if (!at) throw new Error(`stills: no heading ${name} in ${s}`);
  return { x: r.x, y: r.y + window.scrollY, width: r.width, height: at.getBoundingClientRect().top - r.y - 4 };
}, sel, head);

// Each still: its view (board-views.js VIEWS), the story second it shows (timeline.js), its CSS width, the part it
// crops (a selector, or a function of the page that gives the box), pad, the margin round that box, what to do first
// (prep), wait, what must show before each measure (an answer the page reads), dock, the Needs you dock open (else
// closed, so it covers nothing), fixedWidth (keep the viewport at width instead of fitting box.width), and heightOf
// (optional function returning the needed viewport height before capture, e.g. for scrollable containers or fixed bars).
async function openPlan(page, tab) {
  await page.waitForSelector('#plan-resume-a1b2c3d4e5f6', { visible: true });
  await page.click('#plan-resume-a1b2c3d4e5f6');
  await page.waitForSelector('.plan-decisions', { visible: true });
  if (tab === 'document') {
    await page.click('#plan-document');
    await page.waitForSelector('#plan-revise-input', { visible: true });
    await sleep(400);
    await page.click('#btn-open-drawer');
    await page.waitForSelector('#drawer-findings .finding', { visible: true });
  }
}

// Plan's address names no view, and its page then picks one: its ready state leaves the view out.
const PLAN_READY = 'html[data-ct-dest="plan"] #grid[aria-busy="false"]';
const STILLS = [
  { name: 'belt', view: 'live', t: 9, width: 816, crop: SEL.belt },
  { name: 'review', view: 'live', t: 11, width: 816, crop: inspector, prep: (page) => inspect(page) },
  { name: 'donewhen', view: 'live', t: 11, width: 816, crop: inspector, prep: (page) => inspect(page, 'Done when'), wait: '#card-inspect .dw-item' },
  { name: 'declined', view: 'declined', t: 12, width: 816, crop: '#panel-declined' },
  { name: 'metrics', pad: PAD, view: 'metrics', t: 12, width: 1322,
    // It ends under the row of Reviews to land: 28 px above the next row's heading.
    crop: async (page) => { const box = await upTo('#panel-metrics', 'Quality and rework')(page); return { ...box, height: box.height - 28 }; } },
  { name: 'selfheals', view: 'selfheals', t: 12, width: 1280, crop: '#panel-selfheals' },
  { name: 'landed', view: 'landed', t: 18, width: 816, crop: '#panel-landed' },
  // Full Needs You Command Deck: expanded dock with filter pills, Autopilot pill, batch safe bar, and all triage sections.
  { name: 'needs-you', view: 'live', t: 9, width: 960, startWidth: 1412, dock: true, prep: (page) => page.click('#dock-expand-btn'),
    heightOf: (page) => page.evaluate(() => {
      const d = document.querySelector('#action-dock').getBoundingClientRect();
      const c = document.querySelector('#action-dock .needs-deck-canvas');
      return Math.ceil(d.y + (c ? c.scrollHeight : d.height) + 48);
    }),
    crop: (page) => page.evaluate(() => {
      const d = document.querySelector('#action-dock').getBoundingClientRect();
      const gs = Array.from(document.querySelectorAll('#action-dock section.group[data-group]:not([hidden])'));
      const bottom = gs.length ? Math.max(...gs.map((g) => g.getBoundingClientRect().bottom)) : d.bottom;
      return { x: d.x, y: d.y + window.scrollY, width: d.width, height: Math.min(d.bottom, bottom + 20) - d.y };
    }) },
  // Autopilot Log & Rulings slide-over drawer over the expanded Needs You Command Deck.
  { name: 'needs-autopilot', view: 'live', t: 9, width: 960, fixedWidth: true, dock: true,
    prep: async (page) => {
      await page.click('#dock-expand-btn');
      await sleep(300);
      await page.click('#btn-autopilot-drawer');
      await page.waitForSelector('#needs-autopilot .drow', { visible: true });
    },
    heightOf: (page) => page.evaluate(() => {
      const head = document.querySelector('#needs-autopilot .sheet-head');
      const body = document.querySelector('#needs-autopilot .sheet-body');
      return Math.ceil((head ? head.offsetHeight : 64) + (body ? body.scrollHeight : 640) + 28);
    }),
    crop: (page) => page.evaluate(() => {
      const head = document.querySelector('#needs-autopilot .sheet-head');
      const body = document.querySelector('#needs-autopilot .sheet-body');
      const h = Math.min(window.innerHeight, Math.ceil((head ? head.offsetHeight : 64) + (body ? body.scrollHeight : 640) + 16));
      return { x: 0, y: 0, width: window.innerWidth, height: h };
    }) },
  // Plan: Saved Plans list + Start New Plan composer.
  { name: 'plan-list', ready: PLAN_READY, view: 'plan',t: 9, width: 1180, wait: '.saved-card', crop: '#panel-plan .plan-studio' },
  // Plan: Visual Decisions with 2x2 visualHtml option cards, comparison table, and floating quick-pick dock.
  { name: 'plan-decisions', ready: PLAN_READY, view: 'plan',t: 9, width: 1180, prep: (page) => openPlan(page, 'decisions'), wait: '.opt-card iframe',
    heightOf: (page) => page.evaluate(() => {
      const s = document.querySelector('#panel-plan .plan-studio').getBoundingClientRect();
      return Math.ceil(s.bottom + window.scrollY + 24);
    }),
    crop: (page) => page.evaluate(() => {
      const s = document.querySelector('#panel-plan .plan-studio').getBoundingClientRect();
      const dock = document.querySelector('.float-dock')?.getBoundingClientRect();
      const bottom = Math.max(s.bottom, dock ? dock.bottom + 14 : s.bottom);
      return { x: s.x, y: s.y + window.scrollY, width: s.width, height: bottom - s.y };
    }) },
  // Plan: Plan Document with settled decisions, screenshot preview, drafted issues, Modify Plan box, and open Review Drawer.
  { name: 'plan-doc', ready: PLAN_READY, view: 'plan',t: 9, width: 1360, fixedWidth: true, prep: (page) => openPlan(page, 'document'), wait: '#drawer-findings .finding',
    heightOf: (page) => page.evaluate(() => {
      const rev = document.querySelector('#plan-revise-input')?.closest('article');
      const r = rev ? rev.getBoundingClientRect().bottom + window.scrollY + 28 : 1480;
      return Math.max(960, Math.ceil(r));
    }),
    crop: (page) => page.evaluate(() => ({ x: 0, y: 0, width: window.innerWidth, height: window.innerHeight })) },
  // Pulse: compact Build Matrix, 6-bar micro-steppers, Worker Activity, Pick order, Landed today, and Push / Merge PR dock.
  { name: 'pulse', view: 'pulse', t: 9, width: 640, fixedWidth: true, wait: 'main.body .mx-row',
    heightOf: (page) => page.evaluate(() => {
      const top = document.querySelector('header.top')?.offsetHeight || 0;
      const body = document.querySelector('main.body')?.scrollHeight || 600;
      const dock = document.querySelector('footer.dock')?.offsetHeight || 0;
      return Math.ceil(top + body + dock + 8);
    }),
    crop: (page) => page.evaluate(() => ({ x: 0, y: 0, width: window.innerWidth, height: window.innerHeight })) },
  { name: 'forecast', view: 'forecast', t: 9, width: 400, crop: '#panel-rules-produce' },
  { name: 'tests', view: 'tests', t: 9, width: 1232, crop: '#panel-tests' },
  { name: 'tests-file', view: 'tests', t: 9, width: 1232, prep: (page) => page.click(testRow(slower)),
    crop: (page) => page.evaluate((file) => {
      const a = document.querySelector(`tr.tests-row[data-file="${file}"]`).getBoundingClientRect();
      const b = document.querySelector(`tr.tests-open[data-file="${file}"]`).getBoundingClientRect();
      const p = document.querySelector('#panel-tests').getBoundingClientRect();
      return { x: p.x, y: a.y + window.scrollY, width: p.width, height: b.bottom - a.y };
    }, slower) },
  { name: 'lanes', pad: PAD, view: 'rulesLanes', t: 9, width: 990, crop: rules('belt') },
  { name: 'cost-limits', pad: PAD, view: 'rulesSpend', t: 9, width: 990, crop: rules('spend') },
  { name: 'rules-limits', pad: PAD, view: 'rulesTesting', t: 9, width: 1232, crop: rules('testing') },
  { name: 'rules-models', pad: PAD, view: 'rulesModels', t: 9, width: 1232, crop: rules('models') },
  { name: 'rules-picking', pad: PAD, view: 'rulesQueue', t: 9, width: 1232, crop: rules('queue') },
  { name: 'rules-landing', pad: PAD, view: 'rulesLanding', t: 9, width: 1232, crop: rules('landing') },
  { name: 'rules-standing', pad: PAD, view: 'rulesAutomation', t: 9, width: 1232, crop: rules('automation') },
];

// The stills that are a whole window, or a page the Board's views do not name: path, the address; wrap, what the
// snapshot gets for this still; init, what the page's storage holds first.
const whole = (page) => page.evaluate(() => ({ x: 0, y: 0, width: window.innerWidth, height: window.innerHeight }));
const win = (width, height) => ({ width, fixedWidth: true, heightOf: () => height, crop: whole });
const chatPrefs = () => {
  localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
  localStorage.setItem('conveyor-terminal-pulse-1', JSON.stringify({ open: false, width: 520 }));
};
const TERMINAL = { path: '/index.html?tab=terminal&dock=closed', view: 'live', t: 9, init: chatPrefs, wait: '#term-frame' };

// The Foreman's session open in Chat, then the dock of button (#btn-pulse or #btn-browser) beside it.
async function openChat(page, button) {
  const frame = await (await page.$('#term-frame')).contentFrame();
  const row = 'xpath/.//*[normalize-space(text())="acme-api foreman"]';
  await frame.waitForSelector(row);
  await (await frame.$(row)).click();
  await sleep(2000);
  if (button) await frame.click(button);
  await sleep(3500);
  await page.mouse.move(700, 300); // off the tabs, so none shows as hovered
}

// The Virtual Browser shows a picture of an invented page, drawn here first and sent over its socket (terminal.js).
async function openBrowser(page) {
  const mock = await page.browser().newPage();
  await mock.setViewport({ width: 760, height: 760, deviceScaleFactor: 2 });
  await mock.setContent(ORDERS_HTML);
  Object.assign(browserPage, { image: await mock.screenshot({ type: 'jpeg', quality: 92 }), width: 760, height: 760 });
  await mock.close();
  await openChat(page, '#btn-browser');
}

STILLS.push(
  { ...TERMINAL, ...win(1920, 1080), name: 'terminal-chat', wrap: withSecondProject, prep: (page) => openChat(page, '#btn-pulse') },
  { ...TERMINAL, ...win(1440, 900), name: 'virtual-browser', wrap: withSecondProject, prep: openBrowser },
  { ...TERMINAL, ...win(1100, 760), name: 'foreman', blocked: true, prep: openChat,
    wrap: (snap) => withSecondProject(snap, (c) => c.issue === 44) },
  { name: 'clis-compact', pad: PAD, view: 'metrics', path: '/index.html?tab=overview&view=clis&dock=closed', t: 9, width: 1232, wait: '.cli-compact', crop: '#panel-health' },
  { name: 'add-project', view: 'rulesLanes', path: '/index.html?tab=rules&view=add-project&dock=closed', t: 9, ...win(1100, 900), ready: '#grid[aria-busy="false"]' },
  { name: 'code-audits', view: 'selfheals', path: '/index.html?tab=selfheals&view=audits&audit=deadcode&dock=closed', t: 9, width: 1232, wrap: withAudit,
    // The first findings only: the panel down to 1500 CSS pixels.
    wait: '.sh-pane-deadcode .sh-ssot-row', pad: PAD, crop: (page) => page.$eval('#panel-selfheals', (e) => { const r = e.getBoundingClientRect(); return { x: r.x, y: r.y + window.scrollY, width: r.width, height: Math.min(r.height, 1500) }; }) },
);

// The box of the still's part, in the page's CSS pixels from the top of the document.
async function boxOf(page, crop) {
  if (typeof crop === 'function') return crop(page);
  await page.waitForSelector(crop, { visible: true });
  return page.$eval(crop, (e) => { const r = e.getBoundingClientRect(); return { x: r.x, y: r.y + window.scrollY, width: r.width, height: r.height }; });
}

async function still(browser, base, s) {
  // Each snapshot of the still is read at one wall time, as capture-board.js's Belt 3D clip reads each frame's: the
  // demo's times then stay the same, and the page has no new step time to read an answer again for (Done when).
  const tl = createTimeline(), at = Date.now();
  chatStory.blocked = !!s.blocked;
  const wrap = s.wrap || ((snap) => snap);
  story.tl = { act: tl.act, snapshot: (t) => { const wall = Date.now; Date.now = () => at; try { return wrap(tl.snapshot(t)); } finally { Date.now = wall; } } };
  setClock(s.t, 0);
  const page = await browser.newPage();
  await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
  if (s.init) await page.evaluateOnNewDocument(s.init);
  const to = new URL(s.path ? `${base}${s.path}` : address(base, s.view));
  if (s.view !== 'pulse' && !s.path) to.searchParams.set('dock', s.dock ? 'open' : 'closed');
  // The window's width is fitted until the part is the still's width: the page's layout is fluid, so a few steps do.
  // A panel cropped whole has no margin of its own, so its still gets PAD.
  const pad = s.pad ?? (typeof s.crop === 'string' ? PAD : 0), inner = s.width - 2 * pad;
  let w = s.fixedWidth ? s.width : s.startWidth || s.width + 36, box = null;
  for (let i = 0; i < (s.fixedWidth ? 1 : 5); i += 1) {
    await page.setViewport({ width: Math.round(w), height: 900, deviceScaleFactor: 2 });
    if (i === 0) { await page.goto(to.toString(), { waitUntil: 'load' }); await page.waitForSelector(s.ready || (s.path ? s.wait : ready(s.view)));await sleep(s.path ? 3000 : 800); if (s.prep) { await s.prep(page); await sleep(1200); } if (s.wait) await page.waitForSelector(s.wait, { visible: true }); }
    await sleep(400);
    box = await boxOf(page, s.crop);
    if (s.fixedWidth || Math.abs(box.width - inner) < 0.5) break;
    w += inner - box.width;
  }
  if (!s.fixedWidth && Math.abs(box.width - inner) >= 0.5) console.error(`stills: ${s.name} is ${box.width + 2 * pad} CSS pixels wide, not ${s.width}`);
  // A window as tall as the part's foot, so the whole part is drawn at once.
  const h = s.heightOf ? await s.heightOf(page) : Math.max(900, Math.ceil(box.y + box.height + pad) + 24);
  await page.setViewport({ width: Math.round(w), height: Math.max(600, h), deviceScaleFactor: 2 });
  await sleep(600);
  const file = path.join(OUT, `${s.name}.png`);
  if (s.wait) await page.waitForSelector(s.wait, { visible: true });
  box = await boxOf(page, s.crop);
  box = { x: box.x - pad, y: box.y - pad, width: box.width + 2 * pad, height: box.height + 2 * pad };
  await page.screenshot({ path: file, clip: { x: box.x, y: box.y, width: Math.round(box.width), height: Math.round(box.height) } });
  console.log(`${file} ${Math.round(box.width) * 2}x${Math.round(box.height) * 2}`);
  await page.close();
}

async function main() {
  fs.mkdirSync(OUT, { recursive: true });
  const { base, browser, close } = await open();
  try {
    // ONLY=name,name takes those stills alone.
    const only = (process.env.ONLY || '').split(',').filter(Boolean);
    for (const s of STILLS) if (!only.length || only.includes(s.name)) await still(browser, base, s);
  } finally {
    await close();
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
