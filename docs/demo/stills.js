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
import { open, setClock, story } from './capture-board.js';
import { createTimeline, TEST_ANSWERS } from './timeline.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const OUT = path.resolve(process.argv[2] || path.join(HERE, '..', 'features'));
const sleep = (ms) => new Promise((r) => { setTimeout(r, ms); });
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
// (prep), wait, what must show before each measure (an answer the page reads), and dock, the Needs you dock open (else
// closed, so it covers nothing).
const STILLS = [
  { name: 'belt', view: 'live', t: 9, width: 816, crop: SEL.belt },
  { name: 'review', view: 'live', t: 11, width: 816, crop: inspector, prep: (page) => inspect(page) },
  { name: 'donewhen', view: 'live', t: 11, width: 816, crop: inspector, prep: (page) => inspect(page, 'Done when'), wait: '#card-inspect .dw-item' },
  { name: 'declined', view: 'declined', t: 12, width: 816, crop: '#panel-declined' },
  { name: 'metrics', view: 'metrics', t: 12, width: 816, crop: upTo('#panel-metrics', 'Quality and rework') },
  { name: 'selfheals', view: 'selfheals', t: 12, width: 1280, crop: upTo('#panel-selfheals', 'Entries') },
  { name: 'landed', view: 'landed', t: 18, width: 816, crop: '#panel-landed' },
  // The dock is at most its Expand width wide (parts/ct-shell.js): the still is the dock, from its head to the foot of
  // its Blocked cards.
  { name: 'needs-you', view: 'live', t: 9, width: 816, dock: true, prep: (page) => page.click('#dock-expand-btn'),
    crop: (page) => page.evaluate(() => {
      const d = document.querySelector('#action-dock').getBoundingClientRect();
      const g = document.querySelector('#action-dock section.group[data-group="blocked"]').getBoundingClientRect();
      return { x: d.x, y: d.y + window.scrollY, width: d.width, height: g.bottom - d.y + 16 };
    }) },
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
  story.tl = { act: tl.act, snapshot: (t) => { const wall = Date.now; Date.now = () => at; try { return tl.snapshot(t); } finally { Date.now = wall; } } };
  setClock(s.t, 0);
  const page = await browser.newPage();
  await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: 'dark' }]);
  const to = new URL(address(base, s.view));
  to.searchParams.set('dock', s.dock ? 'open' : 'closed');
  // The window's width is fitted until the part is the still's width: the page's layout is fluid, so a few steps do.
  const pad = s.pad || 0, inner = s.width - 2 * pad;
  let w = s.width + 36, box = null;
  for (let i = 0; i < 5; i += 1) {
    await page.setViewport({ width: Math.round(w), height: 900, deviceScaleFactor: 2 });
    if (i === 0) { await page.goto(to.toString(), { waitUntil: 'load' }); await page.waitForSelector(ready(s.view)); await sleep(800); if (s.prep) { await s.prep(page); await sleep(1200); } if (s.wait) await page.waitForSelector(s.wait, { visible: true }); }
    await sleep(400);
    box = await boxOf(page, s.crop);
    if (Math.abs(box.width - inner) < 0.5) break;
    w += inner - box.width;
  }
  if (Math.abs(box.width - inner) >= 0.5) console.error(`stills: ${s.name} is ${box.width + 2 * pad} CSS pixels wide, not ${s.width}`);
  // A window as tall as the part's foot, so the whole part is drawn at once.
  await page.setViewport({ width: Math.round(w), height: Math.max(900, Math.ceil(box.y + box.height + pad) + 24), deviceScaleFactor: 2 });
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
    for (const s of STILLS) await still(browser, base, s);
  } finally {
    await close();
  }
}
main().catch((e) => { console.error(e); process.exit(1); });
