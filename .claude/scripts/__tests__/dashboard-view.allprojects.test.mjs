// SPDX-License-Identifier: Apache-2.0
// The all-projects daily dollar limit on the Board (the host file's dayUsd: the machine part's dayUsd and state): the
// All projects panel first on the Rules tab, with its three rows and Save; the machine head's line, its folded phone
// line and the Cost today tile with the limit on; and the chip, the link and the line once the limit paused the picks,
// with the same chip on the project's and its Foreman's rows of Projects and Foremen. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, panel, expand, order, full, tile, cases, STORE, css } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const LIMIT = 'paused by all-projects daily limit';
const head = (w) => w.document.getElementById('machine-head');
const flat = (el) => el.textContent.replace(/\s+/g, ' ').trim();

// The machine part with the limit at $800 and $412.30 spent today by two projects: sample with its own limit of $900,
// widgetshop with none (its rules name no dayusd). state: the machine's; sample's own state follows it.
function snapshot(state) {
  const d = full(), m = d.panels.machine.data, p = m.projects[0];
  Object.assign(p, { state, todayUsd: 351.8, todayEstimate: 0, rules: { ...p.rules, dayusd: 900 } });
  Object.assign(m, { state, dayUsd: 800, used: 3, todayUsd: 412.3, todayEstimate: 0, repos: ['sample', 'widgetshop'],
    projects: [p, { ...p, repo: 'widgetshop', state: 'running', todayUsd: 60.5, rules: { P0: true } }] });
  return d;
}

// Bug it catches: the panel missing, not first on the Rules tab, or drawing another figure than the machine part's
// (the spend of every project against the limit, the 90% mark, each project's own limit or Off); and Save sending
// another shape than the server takes, or a value the command refuses.
test('All projects is first on the Rules tab with its three rows, and Save posts the limit chosen', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snapshot('running'));
  assert.equal(order(w)[0], 'machine-all', `the Rules tab's order: ${order(w)}`);
  const el = panel(w, 'machine-all');
  assert.equal(el.querySelector('.panel-title').textContent, 'All projects');
  assert.equal(flat(el.querySelector('.allp-top .chip')), 'This machine');
  const rows = Array.from(el.querySelectorAll('.allp > .rules-row'));
  assert.deepEqual(rows.map((r) => r.querySelector('.board-label').textContent),
    ['All-projects daily dollar limit', 'Each project\'s own limit', 'Where it is kept']);
  const [limit, own, kept] = rows;
  assert.deepEqual(Array.from(limit.querySelectorAll('.rules-tog'), (b) => [b.textContent, b.getAttribute('aria-pressed')]), [['Off', 'false'], ['On', 'true']]);
  assert.equal(limit.querySelector('input').value, '800');
  // Bug it catches: the Rules rows' flex line (.rules-ctl, later in app.css) put the controls, bar and spend line side
  // by side. jsdom lays nothing out, so the computed display under app.css is what can be read.
  const style = w.document.createElement('style'); style.textContent = css; w.document.head.append(style);
  assert.equal(w.getComputedStyle(limit.querySelector('.allp-ctl')).display, 'grid', 'the limit row\'s parts one under another');
  assert.equal(limit.querySelector('.allp-meter').classList.contains('over'), false, 'running: not the paused colour');
  assert.equal(limit.querySelector('label').htmlFor, limit.querySelector('input').id, 'the label names its field');
  assert.equal(limit.querySelector('.board-guard').style.left, '90%', 'the mark where no project starts a new card');
  assert.match(limit.querySelector('.meter-fill').style.transform, /^scaleX\(0\.515/);
  assert.ok(flat(limit).includes('Today $412.30 of $800.00 (52%). The pause comes at $720.00.'), flat(limit));
  assert.deepEqual(Array.from(own.querySelectorAll('tbody tr'), (r) => Array.from(r.children, flat)),
    [['sample', '$351.80', '$900.00'], ['widgetshop', '$60.50', 'Off']]);
  assert.ok(flat(own).includes('Whichever limit is reached first pauses.'));
  assert.ok(flat(kept).includes('Another machine keeps its own limit.'));
  // Save as shown, then a new value, then Off: each posts machine {action: daylimit, usd}.
  const act = (a) => el.querySelector(`[data-act="${a}"]`);
  act('allp-save').click();
  await settle();
  const field = act('allp-usd');
  field.value = '950'; field.dispatchEvent(new w.Event('input'));
  act('allp-save').click();
  await settle();
  act('allp-off').click();
  assert.equal(act('allp-usd').disabled, true, 'Off: no value to type');
  act('allp-save').click();
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine'), [
    { url: 'machine', body: { action: 'daylimit', usd: 800 } }, { url: 'machine', body: { action: 'daylimit', usd: 950 } },
    { url: 'machine', body: { action: 'daylimit', usd: 'off' } }]);
  // Bug it catches: a value the command refuses (a fraction, 0, over 100000, words) sent to the host.
  const sent = w.posts.length;
  for (const v of ['12.5', '0', '100001', 'ten', '']) {
    act('allp-on').click();
    act('allp-usd').value = v; act('allp-usd').dispatchEvent(new w.Event('input'));
    act('allp-save').click();
    await settle();
    assert.equal(w.posts.length, sent, `the value "${v}" was sent`);
    assert.equal(flat(el.querySelector('.allp .board-note')), 'Not saved: the limit is a whole number of dollars from 1 to 100000.');
  }
});

// Bug it catches: a Save the build machine answers after the owner typed another value threw that value away, and
// showed the one saved in its field.
test('All projects: a value typed while a Save is out stays in the field after the answer', async () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snapshot('running'));
  const act = (a) => panel(w, 'machine-all').querySelector(`[data-act="${a}"]`);
  let answer;
  w.replies = { machine: new Promise((r) => { answer = r; }) };
  act('allp-usd').value = '950'; act('allp-usd').dispatchEvent(new w.Event('input'));
  act('allp-save').click();
  act('allp-usd').value = '1000'; act('allp-usd').dispatchEvent(new w.Event('input'));
  answer({ ok: true, status: 200, text: () => Promise.resolve('sent to main') });
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine').map((p) => p.body.usd), [950]);
  assert.match(flat(panel(w, 'machine-all').querySelector('.board-note')), /^Saved: the all-projects daily limit is \$950\.00/);
  assert.equal(act('allp-usd').value, '1000', 'the value typed after Save');
});

// Bug it catches: an owner with a Rules layout kept from before the panel found All projects last, under Model prices.
test('All projects is first on the Rules tab of a layout kept before it was added', () => {
  const store = { [STORE]: JSON.stringify({ tabs: { rules: { order: ['rules-presets', 'rules', 'machine', 'rules-prices'] } } }) };
  const w = boot({ tab: 'rules', store });
  deliver(w, snapshot('running'));
  assert.deepEqual(order(w).slice(0, 4), ['machine-all', 'rules-presets', 'rules', 'machine'], `the Rules tab's order: ${order(w)}`);
});

// Bug it catches: the bar in the paused colour while the engine still picks: the pause counts only the steps priced
// exactly, so a day over 90% with steps priced as an estimate need not have paused.
test('All projects: the bar takes the paused colour from the machine\'s state, not from a figure with estimates in it', () => {
  const w = boot({ tab: 'rules' });
  const d = snapshot('running');
  Object.assign(d.panels.machine.data, { todayUsd: 780, todayEstimate: 2 });
  deliver(w, d);
  assert.equal(panel(w, 'machine-all').querySelector('.allp-meter').classList.contains('over'), false, 'running at 97% with estimates');
  const p = snapshot(LIMIT);
  Object.assign(p.panels.machine.data, { todayUsd: 780, todayEstimate: 2 });
  p.updatedAt = new Date(Date.parse(d.updatedAt) + 10000).toISOString();
  next(w, p);
  assert.equal(panel(w, 'machine-all').querySelector('.allp-meter').classList.contains('over'), true, 'the same figures, paused by the limit');
});

// Bug it catches: the head with no word of the limit while it is on, or "of $<limit>" while it is off.
test('the machine head, its folded phone line and the Cost today tile name the limit while it is on', () => {
  const w = boot();
  deliver(w, snapshot('running'));
  assert.equal(flat(head(w).querySelector('.machine-cost')), '$412.30 today, every project, of $800.00 all-projects limit');
  assert.match(flat(head(w).querySelector('.machine-fold')), /· \$412\.30 of \$800\.00 today/);
  assert.equal(flat(tile(w, 'today').querySelector('.stat-sub')), 'of $800.00');
  assert.notEqual(tile(w, 'today').dataset.tone, 'warn', 'running: not the warning colour');
  assert.equal(head(w).querySelector('.machine-raise'), null, 'running: no link to raise the limit');
  const off = snapshot('running');
  off.panels.machine.data.dayUsd = 0;
  const o = boot();
  deliver(o, off);
  assert.equal(flat(head(o).querySelector('.machine-cost')), '$412.30 today, every project');
  assert.match(flat(head(o).querySelector('.machine-fold')), /· \$412\.30 today/);
  assert.equal(tile(o, 'today').querySelector('.stat-sub').hidden, true, 'off: no "of" on the tile');
});

// Bug it catches: a machine the limit paused shown as Running, with no way to the limit and no word of what waits,
// or its projects' rows with no word of why they pick nothing.
test('paused by the all-projects daily limit: the chip, the link to the panel, the line, the tile and the projects\' chip', () => {
  const w = boot();
  deliver(w, snapshot(LIMIT));
  const chip = 'Paused by the all-projects daily limit';
  assert.equal(flat(head(w).querySelector('.chip')), chip);
  const raise = head(w).querySelector('.machine-raise');
  assert.equal(raise.textContent, 'Raise or turn off the limit');
  assert.match(raise.getAttribute('href'), /tab=rules#panel-machine-all$/);
  assert.equal(flat(head(w).querySelector('.machine-paused')), 'Paused: today\'s spend of every project, $412.30, reached 90% of the $800.00 all-projects daily limit. The 3 cards running finish. No project starts a new card until midnight, or until you raise or turn off the limit on the Rules tab.');
  assert.equal(tile(w, 'today').dataset.tone, 'warn', 'the tile\'s "of $800.00" in the warning colour');
  raise.click();
  assert.equal(w.document.getElementById('tab-rules').getAttribute('aria-selected'), 'true', 'the link opens the Rules tab');
  assert.equal(w.document.activeElement, panel(w, 'machine-all'), 'and takes the focus to All projects');
  const rows = expand(w, 'machine');
  assert.equal(flat(rows.querySelector('.project[data-project="sample"] .project-head .chip')), chip);
  assert.equal(flat(rows.querySelector('.project[data-project="widgetshop"] .project-head .chip')), 'Running', 'a project the limit did not pause keeps its own state');
  assert.ok(Array.from(rows.querySelectorAll('.foreman .chip'), flat).includes(chip), 'its Foreman\'s row has the chip too');
});
