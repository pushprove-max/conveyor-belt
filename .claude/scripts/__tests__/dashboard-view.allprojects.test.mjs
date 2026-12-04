// SPDX-License-Identifier: Apache-2.0
// The all-projects daily dollar limit on the Board (the host file's dayUsd: the machine part's dayUsd and state): the
// All projects panel first on the Rules tab, with its three rows and Save; the machine head's line, its folded phone
// line and the Cost today tile with the limit on; and the chip, the link and the line once the limit paused the picks,
// with the same chip on the project's and its Foreman's rows of Projects and Foremen. Shared setup:
// dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, deliver, next, settle, panel, expand, order, full, tile, cases, STORE, css } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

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
    [['sample', '$351.80', '$900.00', 'Edit project limit →'], ['widgetshop', '$60.50', 'Off', 'Edit project limit →']]);
  assert.ok(flat(own).includes('Whichever limit is reached first pauses.'));
  assert.ok(flat(kept).includes('Another machine keeps its own limit.'));
  // Bug it catches: the $ above its field (.allp-money wrapped or set to flex-direction: column, .rules-field's flex
  // later in app.css widened the field) or after it (row-reverse). jsdom lays nothing out: the $ and the field are the
  // two items, in that order, of one flex row that does not wrap.
  const money = limit.querySelector('.allp-money'), ms = w.getComputedStyle(money);
  assert.deepEqual([/flex$/.test(ms.display), ms.flexDirection, ms.flexWrap, Array.from(money.children, (c) => c.tagName === 'INPUT' ? c.id : c.textContent), w.getComputedStyle(limit.querySelector('.allp-usd')).flexGrow],
    [true, 'row', 'nowrap', ['$', 'allp-usd'], '0'],'the $ on its field\'s line');
  // Bug it catches: Save on, and primary, with nothing changed (the limit as saved, or Off as it is): it is off then,
  // and on once a value differs; typed back to the limit saved, it is off again. Enter sends nothing unchanged either.
  const act = (a) => el.querySelector(`[data-act="${a}"]`);
  assert.equal(act('allp-save').disabled, true, 'Save with no change');
  act('allp-usd').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  await settle();
  assert.equal(w.posts.filter((p) => p.url === 'machine').length, 0, 'Enter with no change sent the limit');
  const field = act('allp-usd');
  field.value = '800 '; field.dispatchEvent(new w.Event('input'));
  assert.equal(act('allp-save').disabled, true, 'the limit saved, typed again');
  // Then a new value, then Off: each posts machine {action: daylimit, usd}.
  field.value = '950'; field.dispatchEvent(new w.Event('input'));
  assert.equal(act('allp-save').disabled, false, 'Save with a new value');
  act('allp-save').click();
  await settle();
  act('allp-off').click();
  assert.equal(act('allp-usd').disabled, true, 'Off: no value to type');
  act('allp-save').click();
  await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine'), [
    { url: 'machine', body: { action: 'daylimit', usd: 950 } }, { url: 'machine', body: { action: 'daylimit', usd: 'off' } }]);
  assert.equal(act('allp-save').disabled, true, 'Off as saved: nothing to save');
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
  // Bug it catches: typing while the Save is out put Save on again (the field compared with the limit before it), so
  // a second click or Enter sent the same limit again.
  act('allp-usd').value = '950 '; act('allp-usd').dispatchEvent(new w.Event('input'));
  assert.equal(act('allp-save').disabled, true, 'Save on while a Save is out');
  act('allp-usd').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter' }));
  act('allp-usd').value = '1000'; act('allp-usd').dispatchEvent(new w.Event('input'));
  answer({ ok: true, status: 200, text: () => Promise.resolve('sent to main') });
  await settle(); await settle();
  assert.deepEqual(w.posts.filter((p) => p.url === 'machine').map((p) => p.body.usd), [950]);
  assert.match(flat(panel(w, 'machine-all').querySelector('.board-note')), /^Saved: the all-projects daily limit is \$950\.00/);
  assert.equal(act('allp-usd').value, '1000', 'the value typed after Save');
  assert.equal(act('allp-save').disabled, false, 'once answered, Save is on for the value typed since');
});

// Bug it catches: a spend refresh put focus back on the first Edit project limit (both rows share one act), so Enter
// after it opened sample's limit when the owner was on widgetshop's.
test('All projects: a spend refresh keeps focus on the Edit project limit of the same project', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, snapshot('running'));
  const edit = (r) => panel(w, 'machine-all').querySelector(`[data-act="allp-edit"][data-project="${r}"]`);
  edit('widgetshop').focus();
  const d = snapshot('running');
  d.panels.machine.data.projects[1].todayUsd = 75;  // widgetshop's spend moves: the table is drawn again
  next(w, d);
  assert.equal(flat(panel(w, 'machine-all').querySelector('.allp-own tbody tr:nth-child(2) td:nth-child(2)')), '$75.00', 'drawn again');
  assert.equal(w.document.activeElement, edit('widgetshop'), `focus on: ${w.document.activeElement && w.document.activeElement.getAttribute('aria-label')}`);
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

// Bug it catches: on Board v2's Rules › All projects, each project's row ended at Its own limit, with no way to edit
// that limit: Edit project limit opens the project's Rules view at Spend & limits, where its own limit is, and Back
// gives All projects again.
test('v2 All projects: Edit project limit opens that project\'s Rules at Spend & limits, and Back gives All projects', async () => {
  const d = snapshot('running'), rp = d.panels.rules.data;
  rp.control.rules.dayusd = 0;  // an engine with the dollar limits: the row the edit goes to
  // Each project its own Rules part (app-tabs.js project()): widgetshop's limit at $200, sample's Off, so the row on
  // screen tells which project's Rules opened; with no part of widgetshop the view falls back to sample's.
  const ws = JSON.parse(JSON.stringify(rp));
  Object.assign(ws, { repo: 'widgetshop' }); ws.control.rules.dayusd = 200;
  Object.assign(rp, { repos: ['sample', 'widgetshop'], others: { widgetshop: ws } });
  const w = v2({ query: '?tab=rules&view=projects' });
  deliver(w, d);
  const q = (k) => new URL(w.location.href).searchParams.get(k);
  const edits = Array.from(panel(w, 'machine-all').querySelectorAll('.allp-own tbody tr [data-act="allp-edit"]'));
  assert.deepEqual(edits.map((b) => b.getAttribute('aria-label')), ['Edit the own limit of sample', 'Edit the own limit of widgetshop'], 'one a project');
  edits[1].click();
  const rules = panel(w, 'rules'), spend = rules.querySelector('.rules-set[data-set="spend"]');
  assert.deepEqual([q('tab'), q('view'), q('repo'), q('rule')], ['rules', 'rules', 'widgetshop', null], 'the Rules view of widgetshop, the rule read once');
  assert.deepEqual([w.document.documentElement.dataset.ctSub, rules.hasAttribute('data-ct-off'), spend.hidden, spend.querySelector('[data-rule="dayusd"]').hidden], ['rules', false, false, false], 'at Spend & limits');
  const on = Array.from(spend.querySelectorAll('[data-rule="dayusd"] [aria-pressed="true"]')).map(flat);
  assert.ok(on.length === 1 && /200/.test(on[0]), `widgetshop's own limit, $200, chosen in its row, not sample's Off: ${JSON.stringify(on)}`);
  // jsdom moves back and fires popstate in a later task: the event is the barrier.
  await new Promise((go) => { w.addEventListener('popstate', go, { once: true }); w.history.back(); });
  assert.deepEqual([q('view'), w.document.documentElement.dataset.ctSub], ['projects', 'projects'], 'Back: All projects');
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
  // Bug it catches: All projects shows in the Rules tab's Projects view only, so a link with no view opened a view without it.
  assert.match(raise.getAttribute('href'), /tab=rules&view=projects#panel-machine-all$/);
  assert.equal(flat(head(w).querySelector('.machine-paused')), 'Paused: today\'s spend of every project, $412.30, reached 90% of the $800.00 all-projects daily limit. The 3 cards running finish. No project starts a new card until midnight, or until you raise or turn off the limit on the Rules tab.');
  assert.equal(tile(w, 'today').dataset.tone, 'warn', 'the tile\'s "of $800.00" in the warning colour');
  raise.click();
  assert.equal(w.document.getElementById('tab-rules').getAttribute('aria-selected'), 'true', 'the link opens the Rules tab');
  assert.equal(w.document.activeElement, panel(w, 'machine-all'), 'and takes the focus to All projects');
  assert.deepEqual([new URL(w.location.href).searchParams.get('view'), panel(w, 'machine-all').hasAttribute('data-view-off')], ['projects', false], 'in the Projects view, where it shows');
  const rows = expand(w, 'machine');
  assert.equal(flat(rows.querySelector('.project[data-project="sample"] .project-head .chip')), chip);
  assert.equal(flat(rows.querySelector('.project[data-project="widgetshop"] .project-head .chip')), 'Running', 'a project the limit did not pause keeps its own state');
  assert.ok(Array.from(rows.querySelectorAll('.foreman .chip'), flat).includes(chip), 'its Foreman\'s row has the chip too');
});
