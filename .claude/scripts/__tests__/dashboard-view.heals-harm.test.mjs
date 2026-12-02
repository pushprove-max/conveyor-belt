// SPDX-License-Identifier: Apache-2.0
// The Self-heals page's harm entries (issue 1925): an entry the judge marked harm is a real bug. The chip row shows
// "Real bugs N" right after All, in the page's red tone, and the chip filters the list to them; each one's kind pill
// reads "Real bug". Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, boot, panel, deliver, full, css, P, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const REPO = 'https://github.com/example/sample-project';
const DAY = 86400000;
const entry = (id, ago, extra) => ({ repo: 'sample', repoUrl: REPO, id: `h0000000000${id}`, card: `c3-${id}`, issue: 63, url: `${P}/63`, from: 'review',
  seen: null, sightings: null, area: 'area:board', time: iso(T0 - ago * DAY), why: 'a slower redraw', finding: `[P2] ${id}.js:1 a finding`, ...extra });
// Two harm entries (h1 with a heal, which harm does not show), a self-heals one that runs again (a1), a self-heals one
// with no way of healing (x1), and one with no effect field (read as a self-heals one: its kind from its heal, which
// the snapshot gives each entry). Each reason says "slower", a wait, so a kind read from the reason shows Waits longer.
const ENTRIES = [
  entry('0h1', 5, { effect: 'harm', heal: 'wait' }),
  entry('0h2', 6, { effect: 'harm' }),
  entry('0a1', 7, { effect: 'self-heals', heal: 'again' }),
  entry('0x1', 9, { effect: 'self-heals', heal: null }),
  entry('0n1', 8, { heal: 'wait' }),
];
const data = () => { const d = full(); d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], entries: ENTRIES, dropped: [] }]; return d; };
const page = (w) => panel(w, 'selfheals');
const qa = (w, sel) => Array.from(page(w).querySelectorAll(sel));
const rowIds = (w) => qa(w, '.sh-entries .sh-row').map((r) => r.dataset.key.split(':')[1].slice(-2)).sort();
const rule = (sel) => (css.match(new RegExp(`(?:^|\\n)${sel.replace(/[.[\]"=]/g, (m) => `\\${m}`)} \\{([^}]*)\\}`)) || [])[1] || '';

// Bugs: kindOf() read an entry with effect harm as no kind, so it had no chip, no filter and a "kind not read" pill;
// and (issue 2583) it read a self-heals entry's kind from its reason with a copy of the words of its own, so the way the
// snapshot names (heal, healof in conveyor/lib/heals.sh) was not shown: a1 read as Waits longer, x1 not as not read.
test('Self-heals harm entries: a Real bugs chip after All counts and filters them, their pill reads Real bug, and a self-heals pill reads its heal', () => {
  const w = boot({ tab: 'selfheals' });
  deliver(w, data());
  const chips = qa(w, '.sh-chip');
  assert.deepEqual(chips.slice(0, 2).map((c) => [c.dataset.kind, c.textContent]), [['all', 'All 5'], ['harm', 'Real bugs 2']], 'Real bugs N comes right after All');
  // jsdom draws no layout, so the dot's tone can only be read from the rule of app.css that colours it.
  assert.match(rule('.sh-k-harm .sh-dot'), /background: var\(--bad\)/, 'the chip\'s dot is in the page\'s red tone');
  // Bug it catches too: the rule was read alone, so a Real bugs chip drawn without sh-k-harm or its dot still passed.
  assert.ok(chips[1].querySelector('.sh-dot')?.matches('.sh-k-harm .sh-dot'), `the Real bugs chip's dot is one the red rule colours: ${chips[1].outerHTML}`);
  assert.deepEqual(rowIds(w).map((id) => [id, qa(w, `.sh-row[data-key$="${id}"] .sh-row-meta .sh-kind`)[0].textContent]),
    [['a1', 'Runs again'], ['h1', 'Real bug'], ['h2', 'Real bug'], ['n1', 'Waits longer'], ['x1', 'kind not read']],
    'each harm pill reads Real bug whatever its heal; a self-heals pill and the entry with no effect field read their heal, else not read');
  chips[1].click();
  assert.deepEqual(rowIds(w), ['h1', 'h2'], 'the Real bugs chip shows the harm entries alone');
  assert.equal(qa(w, '.sh-chip[aria-pressed="true"]').map((c) => c.dataset.kind).join(), 'harm');
  const areaPill = qa(w, '.sh-area .sh-kind[data-kind="harm"]')[0];
  assert.equal(areaPill && areaPill.textContent, 'Real bug2', 'the area card counts its harm entries under their own pill');
});

// Bug it catches: the Board gave a Real bug days left as if it expired, so one unseen for 31 days of 30 read "0 d left",
// counted in Leave in 7 days, sorted first in Leaves soonest and filled the area bar's "leaving soon" part, though the
// engine keeps an entry of effect harm on the list (healsexpiry(), conveyor/lib/heals.sh).
test('Self-heals harm entries: a Real bug unseen past the days has no days left, in no tile, row, detail, bar or sheet', () => {
  const w = boot({ tab: 'selfheals' }), d = full();
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: REPO, sorted: null, days: 30, areas: [], dropped: [],
    entries: [entry('0h9', 31, { effect: 'harm' }), entry('0s9', 25, { effect: 'self-heals', heal: 'wait' })] }];
  deliver(w, d);
  const order = () => qa(w, '.sh-entries .sh-row').map((r) => r.dataset.key.slice(-2));
  assert.deepEqual(order(), ['s9', 'h9'], 'Leaves soonest: the Real bug, which never leaves, comes last');
  const harm = '.sh-entries .sh-row[data-key$="h9"]';
  assert.equal(qa(w, `${harm} .sh-left-n`)[0].textContent, 'stays until fixed', 'the row of the Real bug shows no days left');
  assert.equal(qa(w, `${harm} svg.sh-ring`).length, 0, 'the row of the Real bug has no days-left ring');
  assert.equal(qa(w, '.sh-tile[data-tile="leaving"] .sh-tile-n')[0].textContent, '1', 'Leave in 7 days counts the self-heals entry alone');
  assert.match(qa(w, '.sh-area[data-area="area:board"] .sh-age')[0].getAttribute('aria-label'), /, 1 of 20 days or more, leaving soon, never leaving: 1 Real bug$/,
    'the age bar counts the Real bug apart, not as leaving soon');
  qa(w, `${harm} .sh-row-title`)[0].click();
  assert.equal(qa(w, '.sh-detail .sh-leaves')[0].textContent, 'stays until fixed', 'the detail of the Real bug gives no leave date');
  assert.ok(qa(w, '.sh-detail .sh-history li').some((li) => li.textContent === 'A Real bug: it stays on the list until it is fixed'), 'its history says it stays');
  qa(w, '.sh-tile[data-tile="leaving"]')[0].click();
  assert.deepEqual(order(), ['s9'], 'the Leave in 7 days tile shows the self-heals entry alone');
  qa(w, '.sh-tile[data-tile="leaving"]')[0].click();
  qa(w, '.sh-area[data-area="area:board"] [data-act="heals-batch"]')[0].click();
  assert.deepEqual(qa(w, '.sh-sheet-row .sh-left-n').map((n) => [n.closest('li').dataset.key.slice(-2), n.textContent]), [['s9', '5 d left'], ['h9', 'stays until fixed']],
    'the batch sheet gives the Real bug no days left');
});
