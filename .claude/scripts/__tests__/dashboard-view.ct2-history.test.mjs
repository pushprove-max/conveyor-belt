// SPDX-License-Identifier: Apache-2.0
// The history (#524) on Control Tower v2's page (index.html): the Landed, Metrics, Cost and Declined panels read the
// older entries the live snapshot no longer carries from GET history. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { T0, iso, panel, expand, deliver, next, later, settle, full, clone, hidePanel, P, CARD_METRICS, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// The titles of a panel's card rows: a list's rows, or the table rows of Metrics' Recent cards and Cost's Per card.
const rows = (w, id) => Array.from(panel(w, id).querySelectorAll('.rows > .row .title, table.metrics-table > tbody > tr.row .title'), (t) => t.textContent);

// Bug: the snapshot holds only the newest of each list, so a panel drawn from the live part alone loses every older
// card of the day, every older card of the 7 days and every older declined line; and a page that asked for the
// history with every draw would read it every second, as the feed it was cut from.
test('Landed, Metrics, Cost and Declined lay in the older entries from the history, asked for once a minute at most', async () => {
  const w = v2({ query: '?declined=all' });
  // Collapsed, a panel is not drawn until it opens: each is opened before the first draw.
  ['landed', 'cost', 'declined'].forEach((id) => expand(w, id));
  const old = { repo: 'sample', card: 'c1-2', issue: 2, title: 'Older card', url: `${P}/2` };
  // The history: each part as the live one, with one older entry, and the live entries again (not drawn twice).
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...old, step: 'landed', time: iso(T0 - 9000000), start: iso(T0 - 9600000), tookSec: 600, usd: 1, reviews: 1, followups: [], sha: 'abd', pushed: true });
  h.metrics.data.cards.push({ ...old, state: 'landed', at: iso(T0 - 1000), metrics: CARD_METRICS });
  h.cost.data.cards.perCard.push({ ...old, todayUsd: 9, weekUsd: 9, state: 'landed' });
  h.declined.data.rest.push({ repo: 'sample', id: 'dold00000000a', time: iso(T0 - 9000000), card: 'c1-2', issue: 2, url: `${P}/2`, finding: '[P2] c.txt:1 an older line', by: 'code', why: 'old', built: null, dismissed: { time: iso(T0), by: 'owner' } });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  // The live part counts the day's 3 landings (landedCount) though it keeps only the newest 2 rows; the panel count is that.
  const live = () => { const d = full(); d.panels.landed.data.count = 3; return d; };
  deliver(w, live());
  await settle(); await settle();
  assert.equal(w.historyAsks, 1, 'four panels drawn, one ask');
  assert.deepEqual(rows(w, 'landed'), ['Landed one', 'Fixed before', 'Older card'], 'Landed: the older card of the day after the live ones, each once');
  assert.equal(panel(w, 'landed').querySelector('.panel-count').textContent, '3');
  assert.ok(rows(w, 'metrics').includes('Older card'), `Metrics: the older card among its cards: ${rows(w, 'metrics')}`);
  assert.equal(rows(w, 'metrics').length, 3);
  assert.equal(rows(w, 'cost')[0], 'Older card', 'Cost: the older card, the costliest, first');
  assert.equal(rows(w, 'cost').length, 5);
  assert.ok(rows(w, 'declined').includes('[P2] c.txt:1 an older line'), `Declined: the older line under every line: ${rows(w, 'declined')}`);
  // A new live part a moment later draws the panels again, with the history it has: no second ask.
  next(w, live());
  await settle();
  assert.equal(w.historyAsks, 1);
  assert.ok(rows(w, 'landed').includes('Older card'));
});

// Bug: after a failed history read (the server's 502), a part that did not change was never drawn again, so the
// history was never asked for again and the older entries stayed hidden.
test('a failed history read is tried again a minute later, with the live parts unchanged', async () => {
  const w = v2();
  expand(w, 'landed');  // collapsed, Landed is not drawn until it opens
  deliver(w, full());
  await settle(); await settle();
  assert.equal(w.historyAsks, 1);
  assert.deepEqual(w.timeouts.map((t) => t.ms), [60000], 'one try again, a minute later');
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  w.clock += 60000;
  later(w);
  await settle(); await settle();
  assert.equal(w.historyAsks, 2, 'asked again with no new part');
  assert.ok(rows(w, 'landed').includes('Older card'));
  assert.deepEqual(w.timeouts.map((t) => t.ms), [60000], 'a read that came sets the next one, a minute later, and only it');
});

// Bug: the try again of a failed read came while the owner was on another tab; it found no such panel to draw, and the
// Overview shown again with unchanged parts drew nothing, so the history was never asked for again.
test('a failed history read is tried again when the Overview is shown again after its timer found it hidden', async () => {
  const w = v2();
  expand(w, 'landed');  // collapsed, Landed is not drawn until it opens
  deliver(w, full());
  await settle(); await settle();
  assert.equal(w.historyAsks, 1);
  w.document.getElementById('nav-rules').click();
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  w.clock += 60000;
  later(w);
  await settle();
  assert.equal(w.historyAsks, 1, 'no ask for panels not shown');
  w.document.getElementById('nav-live').click();
  await settle(); await settle();
  assert.equal(w.historyAsks, 2, 'the Overview shown again asks again');
  assert.ok(rows(w, 'landed').includes('Older card'));
});

// Bug: an older declined line filed as an issue changes only the history (the live part, its newest lines, stays the
// same), so a page that read the history once never showed "Filed as #n" on it, which the Filed note promises.
test('the history is read again each minute with the live parts unchanged, and a changed older entry is drawn', async () => {
  const w = v2({ query: '?declined=all' });
  expand(w, 'declined');  // collapsed, Declined is not drawn until it opens
  const line = { repo: 'sample', id: 'dold00000000a', time: iso(T0 - 9000000), card: 'c1-2', issue: 2, url: `${P}/2`, finding: '[P2] c.txt:1 an older line', by: 'code', why: 'old', built: null, dismissed: null };
  const h = clone(full().panels);
  h.declined.data.rest.push(line);
  w.historyBody = { updatedAt: iso(T0), panels: h };
  deliver(w, full());
  await settle(); await settle();
  assert.equal(w.historyAsks, 1);
  assert.ok(!panel(w, 'declined').textContent.includes('Filed as #77'));
  const h2 = clone(h);
  h2.declined.data.rest.find((x) => x.id === line.id).built = 77;
  w.historyBody = { updatedAt: iso(T0 + 60000), panels: h2 };
  w.clock += 60000;
  later(w);
  await settle(); await settle();
  assert.equal(w.historyAsks, 2, 'read again a minute later with no new part');
  assert.ok(panel(w, 'declined').textContent.includes('Filed as #77'), 'the older line now says it was filed');
});

// Bug (#567): the history panels were drawn twice each minute, when the minute was up and when the history came,
// though the history had not changed.
test('a history read equal to the last one draws nothing', async () => {
  const w = v2();
  ['landed', 'cost', 'declined'].forEach((id) => expand(w, id));  // collapsed, each is not drawn until it opens
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  deliver(w, full());
  await settle(); await settle();
  const ids = ['landed', 'metrics', 'cost', 'declined'];
  const renders = () => ids.map((id) => panel(w, id).dataset.renders);
  const before = renders();
  w.historyBody = { updatedAt: iso(T0 + 60000), panels: clone(h) };
  w.clock += 60000;
  later(w);
  await settle(); await settle();
  assert.equal(w.historyAsks, 2, 'read again a minute later');
  assert.deepEqual(renders(), before, 'no history panel drawn again');
  assert.ok(rows(w, 'landed').includes('Older card'));
});

// Bug (#551): each minute the history panels were drawn again from an unchanged part, as the read was due, and the
// read sent no validator, so the server sent the whole history again; now it is asked for with the last ETag, and its
// 304 leaves the panels as they are.
test('a history read the server answers 304 to, its ETag unchanged, draws nothing', async () => {
  const w = v2();
  expand(w, 'landed');  // collapsed, Landed is not drawn until it opens
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  w.historyTag = '"k1"';
  deliver(w, full());
  await settle(); await settle();
  const before = panel(w, 'landed').dataset.renders;
  w.clock += 60000;
  next(w, full());  // the same live part, with the read due
  await settle(); await settle();
  assert.deepEqual(w.historyIfNoneMatch, [null, '"k1"'], 'the second read names the first one\'s ETag');
  assert.equal(panel(w, 'landed').dataset.renders, before, 'Landed is not drawn again for a 304');
  assert.ok(rows(w, 'landed').includes('Older card'), 'the history the page has stays');
});

// Bug (#551): the history was read each minute for a panel the owner had collapsed, as only the tab was looked at.
test('a collapsed Declined, alone of the four on the tab, asks for no history until it is expanded', async () => {
  const w = v2();
  for (const id of ['landed', 'metrics', 'cost']) hidePanel(w, id);
  assert.equal(panel(w, 'declined').dataset.collapsed, 'true', 'Declined starts closed on Overview');
  w.historyBody = { updatedAt: iso(T0), panels: clone(full().panels) };
  deliver(w, full());
  await settle(); await settle();
  assert.equal(w.historyAsks, 0, 'no ask for a collapsed panel');
  panel(w, 'declined').querySelector('.tool.collapse').click();
  await settle();
  assert.equal(w.historyAsks, 1, 'expanded, it asks');
});

// Bug: a history read before midnight laid yesterday's cards into today's Landed and Cost (each panel's older()
// took a history of another day).
test("Landed and Cost leave out a history of another day", async () => {
  const w = v2();
  // Collapsed, Landed and Cost draw no rows, and the checks below would hold with either day rule gone: each is
  // opened before the first draw, and each must draw today's live card.
  ['landed', 'cost'].forEach((id) => expand(w, id));
  const h = clone(full().panels);
  h.landed.data.day = '2026-11-08';
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Yesterday' });
  h.cost.data.cards.day = '2026-11-08';
  h.cost.data.cards.perCard.push({ ...h.cost.data.cards.perCard[0], card: 'c1-2', title: 'Yesterday' });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  deliver(w, full());
  await settle(); await settle();
  assert.equal(w.historyAsks, 1);
  ['landed', 'cost'].forEach((id) => {
    const t = rows(w, id);
    assert.ok(t.length > 0, `${id} draws today's rows`);
    assert.ok(!t.includes('Yesterday'), `${id} leaves out yesterday's card: ${JSON.stringify(t)}`);
  });
});

// Bug (#2626): each minute's read after a card landed fetched the whole history again (tens of MB), as its ETag had
// changed. Now the server answers a read that names a copy it sent with only the patch from it, and the page lays the
// patch into the copy it holds: the panels show the older entries the patch left as they were and the new one.
test('a history patch after a card lands is laid into the copy held, and the panels show the whole window', async () => {
  const w = v2();
  expand(w, 'landed');  // collapsed, Landed is not drawn until it opens
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  w.historyTag = '"k1"';
  deliver(w, full());
  await settle(); await settle();
  const n = h.landed.data.cards.length;
  const card = { ...h.landed.data.cards[0], card: 'c1-3', title: 'Landed since', time: iso(T0 - 8000000) };
  w.historyTag = '"k2"';
  w.historyBody = { base: '"k1"', updatedAt: iso(T0 + 60000), patch: { o: { landed: { o: { data: { o: { cards: { a: [n, 0, [card]] } }, x: [] } }, x: [] } }, x: [] } };
  w.clock += 60000;
  later(w);
  await settle(); await settle();
  assert.deepEqual(w.historyIfNoneMatch, [null, '"k1"'], 'the read names the copy the page holds');
  assert.deepEqual(rows(w, 'landed'), ['Landed one', 'Fixed before', 'Landed since', 'Older card'], 'the copy held, with the patch laid in (newest first)');
  w.clock += 60000;
  later(w);
  await settle(); await settle();
  assert.equal(w.historyIfNoneMatch[2], '"k2"', 'the next read names the patched copy');
});

// Bug (#2626): a patch the page cannot lay in (of a copy it does not hold, or of a form it does not know) must not
// change the panels, and the page must not keep naming its copy, or it would never get the history again.
test('a history patch of another copy, or of an unknown form, is dropped and the next read asks for the whole history', async () => {
  const w = v2();
  expand(w, 'landed');  // collapsed, Landed is not drawn until it opens
  const h = clone(full().panels);
  h.landed.data.cards.push({ ...h.landed.data.cards[0], card: 'c1-2', title: 'Older card', time: iso(T0 - 9000000) });
  w.historyBody = { updatedAt: iso(T0), panels: h };
  w.historyTag = '"k1"';
  deliver(w, full());
  await settle(); await settle();
  const before = panel(w, 'landed').dataset.renders;
  for (const [base, patch] of [['"k0"', { v: {} }], ['"k1"', { o: { landed: { q: 1 } }, x: [] }]]) {
    w.historyTag = '"k2"';
    w.historyBody = { base, updatedAt: iso(T0 + 60000), patch };
    w.clock += 60000;
    later(w);
    await settle(); await settle();
    assert.equal(panel(w, 'landed').dataset.renders, before, `the patch ${JSON.stringify(patch)} of ${base} draws nothing`);
    assert.ok(rows(w, 'landed').includes('Older card'), 'the copy held stays');
    w.historyTag = '"k1"';
    w.historyBody = { updatedAt: iso(T0), panels: h };
    w.clock += 60000;
    later(w);
    await settle(); await settle();  // the whole copy again, as the page asked with no If-None-Match: equal, it draws nothing
  }
  assert.deepEqual(w.historyIfNoneMatch, [null, '"k1"', null, '"k1"', null], 'after each dropped patch, a read with no If-None-Match');
});
