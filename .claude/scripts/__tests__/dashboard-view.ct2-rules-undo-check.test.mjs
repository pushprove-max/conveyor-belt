// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's Rules destination (index.html): the check an Undo of a setting asks of the host (panels/rules.js
// undoRun, undoesOf): each step goes with the change it undoes (undoes), which the engine makes again under the lock of
// its write (undokept(), lib/control.sh), and a refusal (412) keeps the other save and drops only that change's Undo.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { deliver, full, settle, act, rulesP, cases } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const LAST = 'conveyor-board-rules-last';  // LAST_KEY, panels/rules.js
const note = (w) => w.document.querySelector('#panel-rules-body > .rules-note');
const lastUndo = (w) => rulesP(w).querySelector('.rules-last [data-act="undo"]');
const lastOf = (w) => JSON.parse(w.localStorage.getItem(LAST)).sample;
const days = (as) => Number(as[0].split('=')[1]);
// A host as the engine answers: a read (record) gives the record as it is, then calls s.read (another tab's save that
// lands after it); a step with undoes whose change, made again now, would leave another healsdays is refused with 412
// (undokept()); any other save is kept and answered with the record.
function host(w, c, stored) {
  const s = { days: stored, read: () => {} };
  const rec = () => { const t = JSON.stringify({ ...c, rules: { ...c.rules, healsdays: s.days } }); return { ok: true, status: 200, text: () => Promise.resolve(t) }; };
  Object.defineProperty(w, 'reply', { configurable: true, get: () => {
    const b = w.posts.at(-1).body;
    if (b.action === 'record') { const r = rec(); s.read(); return r; }
    if (b.undoes && b.undoes.some(([a, as]) => a === 'rules' && days(as) !== s.days)) {
      return { ok: false, status: 412, text: () => Promise.resolve(`conveyor: another save changed this setting since the change this undoes (rules.healsdays is ${s.days} now); nothing changed`) };
    }
    s.days = days(b.args);
    return rec();
  } });
  return s;
}
function shown(store) {
  const d = full(), c = d.panels.rules.data.control;
  c.rules = { ...(c.rules || {}), healsdays: 45 };
  const w = v2({ query: '?tab=rules&group=queue', store }); deliver(w, d);
  return [w, c];
}
const saves = (w) => w.posts.filter((p) => p.body.action === 'rules').map((p) => [p.body.args, p.body.undoes]);

// Bug it catches: a save from another tab that lands after the Undo's read of the record was overwritten (Self-heals
// expiry 45 to 14 days, Undo: the read says 14, then 60 is saved, then the Undo's write). The write goes with the change
// it undoes, from no record read (one read after the change could hold the other tab's save), and the host refuses it.
test('Rules: an Undo refused by the host as a save landed after its read keeps that save', async () => {
  const [w, c] = shown(), s = host(w, c, 45);
  act(rulesP(w), 'healsdays-14').click(); await settle(); await settle();
  s.read = () => { s.days = 60; };  // saved in another tab, after the read
  act(note(w), 'undo').click(); await settle(); await settle(); await settle();
  assert.deepEqual(saves(w), [[['healsdays=14'], undefined], [['healsdays=45'], [['rules', ['healsdays=14']]]]]);
  assert.equal(s.days, 60, 'the Undo wrote over the 60 days saved in another tab');
  assert.equal(note(w).textContent, 'Not undone: another save changed this rule since. Undo would overwrite that save.');
  assert.equal(lastUndo(w), null, 'Last change here still offers the Undo the host refused');
});

// Bug it catches: a refused Undo cleared the Undo of Last change here when its command matched, so an old Undo beside
// Done (healsdays=45) refused after a later change here with the same Undo command took that later change's Undo away.
test('Rules: a refused old Undo keeps the Undo of a later change here', async () => {
  const [w, c] = shown(), s = host(w, c, 45);
  act(rulesP(w), 'healsdays-14').click(); await settle(); await settle();
  const later = { ...lastOf(w), what: 'Self-heals expiry days 60', at: '2026-12-31T00:00:00.000Z', of: [['rules', ['healsdays=60']]] };
  w.localStorage.setItem(LAST, JSON.stringify({ sample: later }));
  s.days = 60;
  act(note(w), 'undo').click(); await settle(); await settle(); await settle();
  assert.equal(s.days, 60);
  assert.match(note(w).textContent, /^Not undone: another save changed this rule since/);
  assert.deepEqual(lastOf(w).undo, later.undo, 'the refusal of the old Undo took the later change\'s Undo away');
});

// Bug it catches: a Last change here kept by an older page, with no steps of its change (of), still offered its Undo,
// which then wrote with no check over any save made since.
test('Rules: Last change here kept with no change steps offers no Undo', () => {
  const store = { [LAST]: JSON.stringify({ sample: { what: 'healsdays 14', at: '2026-12-01T00:00:00.000Z', repo: 'sample', undo: [['rules', ['healsdays=45']]] } }) };
  const [w] = shown(store);
  assert.match(rulesP(w).querySelector('.rules-last').textContent, /healsdays 14/);
  assert.equal(lastUndo(w), null, 'an Undo with nothing to check it by is offered');
});

// The page at Rules › group with the part d. The host returns the record with each Judge change applied.
function answering(group, d) {
  const w = v2({ query: `?tab=rules&group=${group}` }), rec = JSON.parse(JSON.stringify(d.panels.rules.data.control));
  Object.defineProperty(w, 'reply', { configurable: true, get: () => {
    const b = w.posts.at(-1).body;
    if (b.action === 'judge' && b.args[0] === 'rare') rec.judgeRare = b.args[1] === 'none' ? [] : b.args.slice(1);
    if (b.action === 'judge' && b.args[0] === 'always') rec.judgeAlways = b.args.slice(1);
    if (b.action === 'judge' && b.args[0] === 'skip-p01') rec.judgeSkipP01 = b.args[1] === 'on';
    const t = JSON.stringify(rec);
    return { ok: true, status: 200, text: () => Promise.resolve(t) };
  } });
  deliver(w, d);
  return w;
}

test('Rules: changing the 5-hour guard offers Undo checked against the saved threshold', async () => {
  const d = full();
  d.panels.rules.data.control.guard5h = null;
  const w = answering('spend', d);
  const pick = act(rulesP(w), 'guard-5h');
  pick.value = '80';
  pick.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle(); await settle();
  act(note(w), 'undo').click(); await settle(); await settle();
  assert.deepEqual(w.posts.map(({ body: b }) => [b.action, b.args, b.undoes]),
    [['guard-5h', ['80'], undefined], ['guard-5h', ['off'], [['guard-5h', ['80']]]]]);
});

// Bug it catches: the Undo of an Auto-pick models by card group save went with no change it undoes (pick-models was not
// among the checked actions), so it wrote the old Reviewer list over a newer one saved in another tab
// (t_undokeptpack runs the engine's refusal).
test('Rules: the Undo of a Pick settings save goes with the change it undoes', async () => {
  const d = full(), r = d.panels.rules.data;
  r.control.rules = { ...(r.control.rules || {}), pick: 'on' };
  r.packPick = { lists: { reviewer: { 'gpt-6.1-sol': {}, 'gpt-6-astra': {} } }, efforts: {} };
  const w = answering('models', d), row = () => rulesP(w).querySelector('[data-rule="pick"]');
  act(row(), 'pick-remove-reviewer-gpt-6-astra').click();
  act(row(), 'pick-save').click(); await settle(); await settle();
  act(note(w), 'undo').click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.undoes]),
    [['pick-models', undefined], ['pick-models', [['pick-models', ['reviewer', 'gpt-6.1-sol']]]]]);
});

test('Rules: the Judge suggested and saved the British spelling of behavior', async () => {
  const d = full();
  d.panels.rules.data.control.judgeOn = true;
  const w = answering('models', d);
  const field = act(rulesP(w), 'judge-kind');
  const options = Array.from(field.list.options, (o) => o.value);
  assert.deepEqual(options.filter((k) => /^behaviou?r$/.test(k)), ['behavior']);
  field.value = 'behavior';
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  act(rulesP(w), 'judge-kind-add').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.at(-1).body.args, ['always', 'behavior']);
  assert.match(rulesP(w).querySelector('[data-list="judge-kinds"]').textContent, /behavior/);
});

test('Rules: skip P0/P1 and Undo change the skip flag without replacing the judge model', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.judgeOn = true; c.judgeSkipP01 = true;
  const w = answering('models', d);
  act(rulesP(w), 'judge-skip-p01-off').click(); await settle(); await settle();
  assert.equal(act(rulesP(w), 'judge-skip-p01-off').getAttribute('aria-pressed'), 'true');
  act(note(w), 'undo').click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.action, p.body.args]),
    [['judge', ['skip-p01', 'off']], ['judge', ['skip-p01', 'on']]]);
});

// Bug it catches: undoOf read `judge rare` as the Judge's model, so the Undo of an Undo of P2 under May decline as a
// rare case sent the model, not the levels (t_undokeptlanesrare runs the engine's refusal of `judge rare none` over P3).
test('Rules: the Undo of a rare level Undo puts the level back', async () => {
  const d = full(), c = d.panels.rules.data.control;
  c.judgeOn = true; c.judgeRare = [];
  const w = answering('models', d);
  act(rulesP(w), 'judge-rare-P2').click(); await settle(); await settle();
  act(note(w), 'undo').click(); await settle(); await settle();
  act(note(w), 'undo').click(); await settle(); await settle();
  assert.deepEqual(w.posts.map((p) => [p.body.args, p.body.undoes]),
    [[['rare', 'P2'], undefined], [['rare', 'none'], [['judge', ['rare', 'P2']]]], [['rare', 'P2'], [['judge', ['rare', 'none']]]]]);
});
