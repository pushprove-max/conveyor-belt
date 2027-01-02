// SPDX-License-Identifier: Apache-2.0
// Queue Studio layout, compact rows, Issue Inspector controls, control reply reflection, narrow slide-over drawer,
// and CT_OVERLAYS.focusQueuedCard() (slice 2 of #3908). Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { cases, cssAt, cssBlock, cssVars, full, next, settle, advance, tick, bcard, column, inCol, dragTo, clone, record, OPEN, P, T0, CONTROL } from './dashboard-view.helpers.mjs';
import { v2, shown, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const QUIET_ICON_PATH = 'M8 12h8';

function studioData() {
  const d = full();
  const b = d.panels.board.data;
  b.modelSettings = {
    builder: { model: 'claude-sonnet-4-5', effort: 'medium', choices: ['claude-sonnet-4-5', 'gpt-6.1-sol'], models: { claude: ['claude-sonnet-4-5'], codex: ['gpt-6.1-sol'] }, clis: { claude: { efforts: ['low', 'medium', 'high'] }, codex: { efforts: ['medium', 'high'] } } },
    reviewer: { model: 'claude-opus-4-6', effort: 'high', choices: ['claude-opus-4-6', 'claude-sonnet-4-5'], models: { claude: ['claude-opus-4-6', 'claude-sonnet-4-5'] }, clis: { claude: { efforts: ['low', 'medium', 'high'] } } },
    judge: { model: 'claude-sonnet-4-5', effort: 'medium', choices: ['claude-sonnet-4-5', 'claude-opus-4-6'], models: { claude: ['claude-sonnet-4-5', 'claude-opus-4-6'] }, clis: { claude: { efforts: ['low', 'medium', 'high'] } } },
  };
  const open = clone(OPEN);
  open.issues = [
    { issue: 20, title: 'Next up', url: `${P}/20`, priority: 'P2', labels: ['bug'], dependsOn: [] },
    { issue: 21, title: 'Later issue', url: `${P}/21`, priority: 'P3', labels: ['docs'], dependsOn: [] },
    { issue: 22, title: 'Last issue', url: `${P}/22`, priority: 'P1', labels: ['feat'], dependsOn: [] },
    { issue: 76, title: 'Split umbrella', url: `${P}/76`, priority: 'P3', labels: [], dependsOn: [] },
    { issue: 77, title: 'Owner held', url: `${P}/77`, priority: 'P2', labels: [], dependsOn: [] },
  ];
  b.queue[0].priority = 'P2';
  b.queue[1].priority = 'P3';
  b.queue[2].priority = 'P1';
  b.held = [
    { repo: 'sample', card: null, issue: 76, title: 'Split umbrella', url: `${P}/76`, priority: 'P3',
      reasons: [{ kind: 'split', cards: ['c20261221T131315-conveyor-belt-0', 'c20261221T131315-conveyor-belt-1'], waiting: 2 }],
      sliceCards: [{ card: 'c20261221T131315-conveyor-belt-0', state: 'waiting' }, { card: 'c20261221T131315-conveyor-belt-1', state: 'waiting' }] },
    { repo: 'sample', card: null, issue: 77, title: 'Owner held', url: `${P}/77`, priority: 'P2', reasons: [{ kind: 'you' }] },
    { repo: 'sample', card: null, issue: 78, title: 'Label held', url: `${P}/78`, priority: 'P3', reasons: [{ kind: 'label', label: 'hold' }] },
  ];
  b.control.held = [77];
  b.control.handHeld = [77];
  open.held = b.held;
  b.open = open;
  return d;
}

const insp = (w) => shown(w, 'board').querySelector('.board-inspector');
const quietIconsIn = (el) => Array.from(el.querySelectorAll('svg.ico path')).filter((p) => p.getAttribute('d') === QUIET_ICON_PATH);

// D2: Queue Studio renders stacked Up Next and Held Back sections, clean icon-less neutral badges,
// readable Split · N parts on rows without raw card IDs, and full card IDs + hold guidance in the Inspector.
test('Queue Studio: details open below the clicked row instead of in a permanent side pane, icon-less neutral badges, compact split count, and full Inspector guidance', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  const studio = shown(w, 'board').querySelector('.board-studio');
  assert.ok(studio, '.board-studio renders');
  const cols = Array.from(studio.querySelectorAll('.board-studio-list > .board-col'), (c) => c.dataset.col);
  assert.deepEqual(cols, ['queue', 'held'], 'Up Next stacks above Held Back');

  const row76 = bcard(w, 76);
  const row20 = bcard(w, 20);
  assert.equal(quietIconsIn(row20).length, 0, 'queued row P2 badge has no ICONS.quiet minus-bar SVG');
  assert.equal(quietIconsIn(row76).length, 0, 'held row P3 badge has no ICONS.quiet minus-bar SVG');
  assert.match(row76.textContent, /Split · 2 parts/, 'list row shows readable split part count');
  assert.doesNotMatch(row76.textContent, /c20261221T131315/, 'list row hides raw slice card IDs');

  assert.equal(studio.querySelector('.board-inspector-pane:not([hidden])'), null);
  row76.click();
  const box = insp(w);
  assert.equal(box.dataset.issue, '76');
  assert.equal(row76.nextElementSibling, box.parentElement);
  assert.equal(box.parentElement.hidden, false);
  row76.click();
  assert.equal(box.parentElement.hidden, true, 'click the selected row again to close details');
  row76.click();
  assert.match(box.textContent, /c20261221T131315-conveyor-belt-0/, 'Inspector shows full slice card ID 0');
  assert.match(box.textContent, /c20261221T131315-conveyor-belt-1/, 'Inspector shows full slice card ID 1');
  assert.match(box.textContent, /Never built itself; closes when all parts land/, 'Inspector shows plain-English hold guidance');
});

// D11, D12, D22 (seats): Edit shows Builder/Reviewer/Judge selectors, Save changes sends POST control card,
// and the control reply immediately updates the model seat override in the Issue Inspector.
test('Issue Inspector: Edit, Save changes sends POST control card and reflects override immediately', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  const box = () => insp(w);
  assert.equal(box().dataset.issue, '20');

  const editBtn = box().querySelector('[data-act="seats"]');
  assert.equal(editBtn.textContent, 'Edit');
  editBtn.click();
  for (const seat of ['builder', 'reviewer', 'judge']) {
    assert.ok(box().querySelector(`[data-act="seat-model-${seat}"]`), `${seat} model selector shown`);
    assert.ok(box().querySelector(`[data-act="seat-effort-${seat}"]`), `${seat} effort selector shown`);
  }

  const bc = box().querySelector('[data-act="seat-cli-builder"]');
  bc.value = 'codex';
  bc.dispatchEvent(new w.Event('change', { bubbles: true }));
  const bm = box().querySelector('[data-act="seat-model-builder"]');
  bm.value = 'gpt-6.1-sol';
  bm.dispatchEvent(new w.Event('change', { bubbles: true }));
  const be = box().querySelector('[data-act="seat-effort-builder"]');
  be.value = 'high';
  be.dispatchEvent(new w.Event('change', { bubbles: true }));

  w.reply = record({ cards: { 20: { builder: { cli: 'codex', model: 'gpt-6.1-sol', effort: 'high' } } } }, T0 + 2000);
  const saveBtn = box().querySelector('[data-act="seats-save"]');
  assert.equal(saveBtn.textContent, 'Save changes');
  saveBtn.click();
  await settle(); await settle();

  const post = w.posts.find((p) => p.url === 'control' && p.body.action === 'card');
  assert.ok(post, 'POST control card sent');
  assert.deepEqual(post.body.args, ['20', 'builder', 'codex', 'gpt-6.1-sol', 'high']);
  assert.match(box().textContent, /gpt-6\.1-sol.*high/, 'updated model seat reflected immediately from control reply');
  assert.match(box().textContent, /Custom models/, 'model heading reflects custom override');
});

// Bug it catches (#3917): a model menu mixed models across CLIs (showing gpt- under Claude or claude- under Codex)
// or omitted built-in/reported models for the picked CLI or Other….
test('Per-CLI model isolation across Rules seats, Self-heals steps, Tests page, and card Settings', async () => {
  const claudeModels = ['claude-opus-5-6', 'claude-opus-5-5', 'claude-haiku-5-5'];
  const codexModels = ['gpt-6.2-sol', 'gpt-6.1-sol'];
  const cat = { claude: claudeModels, codex: codexModels, opencode: ['prov/m-1'] };
  const clis = {
    claude: { models: null, efforts: ['low', 'medium', 'high'] },
    codex: { models: codexModels, efforts: ['low', 'medium', 'high'] },
    opencode: { models: ['prov/m-1'], efforts: ['low', 'medium'] },
  };
  const ms = {
    builder: { model: 'claude-opus-5-6', effort: 'medium', agent: 'claude', modelFrom: 'control', effortFrom: 'control', choices: [...claudeModels, ...codexModels], models: cat, clis, missing: null },
    reviewer: { model: 'gpt-6.1-sol', effort: 'medium', agent: 'codex', modelFrom: 'control', effortFrom: 'control', choices: [...codexModels, ...claudeModels], models: cat, clis, missing: null },
    judge: { model: 'claude-opus-5-5', effort: 'medium', agent: 'claude', modelFrom: 'seed', effortFrom: 'seed', choices: [...codexModels, ...claudeModels], models: cat, clis, missing: null },
  };
  const checkMenu = (getCli, getModel, win) => {
    const cli1 = getCli();
    cli1.value = 'claude';
    cli1.dispatchEvent(new win.Event('change', { bubbles: true }));
    const m1 = getModel();
    let vals = Array.from(m1.options, (o) => o.value).filter((v) => v && v !== '\u0000other' && v !== '*other');
    for (const m of claudeModels) assert.ok(vals.includes(m), `claude menu includes ${m}: ${vals}`);
    assert.ok(!vals.some((v) => v.startsWith('gpt-')), `claude menu has no gpt- model: ${vals}`);
    assert.ok(Array.from(m1.options, (o) => o.textContent).includes('Other…'), 'claude menu includes Other…');

    const cli2 = getCli();
    cli2.value = 'codex';
    cli2.dispatchEvent(new win.Event('change', { bubbles: true }));
    const m2 = getModel();
    vals = Array.from(m2.options, (o) => o.value).filter((v) => v && v !== '\u0000other' && v !== '*other');
    for (const m of codexModels) assert.ok(vals.includes(m), `codex menu includes ${m}: ${vals}`);
    assert.ok(!vals.some((v) => v.startsWith('claude-')), `codex menu has no claude- model: ${vals}`);
    assert.ok(Array.from(m2.options, (o) => o.textContent).includes('Other…'), 'codex menu includes Other…');
  };

  // Rules tab: builder, reviewer, judge, and all five Self-heals steps.
  const rw = v2({ list: ['rules'], query: '?tab=rules' });
  const rd = full();
  rd.panels.rules.data.modelSettings = clone(ms);
  next(rw, rd);
  await settle();
  const rdoc = rw.document;
  for (const k of ['builder', 'reviewer', 'judge']) {
    checkMenu(() => rdoc.querySelector(`[data-act="${k}-cli"]`), () => rdoc.querySelector(`[data-act="${k}-model"]`), rw);
  }
  for (const step of ['heals-check-first', 'heals-check-second', 'heals-fix-fixer', 'heals-fix-judge', 'heals-fix-second']) {
    checkMenu(() => rdoc.querySelector(`[data-act="${step}-cli"]`), () => rdoc.querySelector(`[data-act="${step}-model"]`), rw);
  }

  // Tests page: Tests model menu (in Test settings).
  const tw = v2({ list: ['tests', 'tests-settings'], query: '?tab=tests&view=settings' });
  const td = full();
  td.panels.tests.data.clis = clone(clis);
  td.panels.tests.data.control = { tests: null };
  td.panels.tests.data.testActions = { limit: 900, actions: [], models: clone(cat), debug: { max: 3, limit: 2700, places: 3 } };
  next(tw, td);
  await settle();
  const tdoc = tw.document;
  checkMenu(() => tdoc.querySelector('[data-act="tmodel-cli"]'), () => tdoc.querySelector('[data-act="tmodel-model"]'), tw);

  // Card Settings: builder, reviewer, judge.
  const bw = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const bd = studioData();
  bd.panels.board.data.modelSettings = clone(ms);
  next(bw, bd);
  await settle();
  const box = () => insp(bw);
  box().querySelector('[data-act="seats"]').click();
  await settle();
  for (const k of ['builder', 'reviewer', 'judge']) {
    checkMenu(() => box().querySelector(`[data-act="seat-cli-${k}"]`), () => box().querySelector(`[data-act="seat-model-${k}"]`), bw);
  }
});

// Bug it catches (#3917 E6): saving card Settings with a CLI picked and no model cleared the card's saved seat.
test('Issue Inspector: Save with CLI picked and no model refuses instead of clearing', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const d = studioData();
  d.panels.board.data.control.cards = { 20: { builder: { cli: 'claude', model: 'claude-opus-5-5', effort: 'medium' } } };
  next(w, d);
  const box = () => insp(w);
  box().querySelector('[data-act="seats"]').click();
  await settle();
  const bc = box().querySelector('[data-act="seat-cli-builder"]');
  bc.value = 'codex';
  bc.dispatchEvent(new w.Event('change', { bubbles: true }));
  box().querySelector('[data-act="seats-save"]').click();
  await settle();
  assert.equal(w.posts.filter((p) => p.url === 'control' && p.body.action === 'card').length, 0, 'no clear POST sent');
  assert.match(w.document.body.textContent, /Pick the model first/, 'refusal message shown');
});

// Bug it catches (#3917 E7): typing a model under Other… in card Settings left the effort menu hidden.
test('Issue Inspector: typing a model under Other shows and fills the effort menu', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  const box = () => insp(w);
  box().querySelector('[data-act="seats"]').click();
  await settle();
  const bc = box().querySelector('[data-act="seat-cli-builder"]');
  bc.value = 'claude';
  bc.dispatchEvent(new w.Event('change', { bubbles: true }));
  const bm = box().querySelector('[data-act="seat-model-builder"]');
  bm.value = '\u0000other';
  bm.dispatchEvent(new w.Event('change', { bubbles: true }));
  const other = box().querySelector('[data-act="seat-model-other-builder"]');
  const effLabel = box().querySelector('[data-seat="builder"] .board-seat-effort');
  assert.equal(effLabel.hidden, true, 'effort hidden while Other input is empty');
  other.value = 'claude-new-99';
  other.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(effLabel.hidden, false, 'effort shown once a model is typed under Other');
  assert.ok(box().querySelector('[data-act="seat-effort-builder"]').options.length > 1, 'effort menu populated');
});

// Bug it catches (#3917 E8): a Self-heals row on the Rules tab lost a picked CLI (no model yet) and Other… text on redraw.
test('Rules Self-heals row preserves incomplete CLI pick and Other text across snapshots', async () => {
  const claudeModels = ['claude-opus-5-6', 'claude-haiku-5-5'];
  const codexModels = ['gpt-6.1-sol'];
  const cat = { claude: claudeModels, codex: codexModels };
  const clis = {
    claude: { models: null, efforts: ['low', 'medium', 'high'] },
    codex: { models: codexModels, efforts: ['low', 'medium', 'high'] },
  };
  const ms = {
    builder: { model: 'claude-opus-5-6', effort: 'medium', agent: 'claude', modelFrom: 'control', effortFrom: 'control', choices: [...claudeModels, ...codexModels], models: cat, clis, missing: null },
    reviewer: { model: 'gpt-6.1-sol', effort: 'medium', agent: 'codex', modelFrom: 'control', effortFrom: 'control', choices: [...codexModels, ...claudeModels], models: cat, clis, missing: null },
    judge: { model: 'claude-opus-5-6', effort: 'medium', agent: 'claude', modelFrom: 'seed', effortFrom: 'seed', choices: [...codexModels, ...claudeModels], models: cat, clis, missing: null },
  };
  const w = v2({ list: ['rules'], query: '?tab=rules' });
  const rd = full();
  rd.panels.rules.data.modelSettings = clone(ms);
  next(w, rd);
  await settle();
  const doc = w.document;
  const c1 = doc.querySelector('[data-act="heals-fix-fixer-cli"]');
  c1.value = 'codex';
  c1.dispatchEvent(new w.Event('change', { bubbles: true }));
  next(w, clone(rd));
  await settle();
  assert.equal(doc.querySelector('[data-act="heals-fix-fixer-cli"]').value, 'codex', 'CLI pick survives snapshot');
  assert.equal(doc.querySelector('[data-act="heals-fix-fixer-model"]').disabled, false, 'model menu stays enabled');
  const m1 = doc.querySelector('[data-act="heals-fix-fixer-model"]');
  m1.value = '*other';
  m1.dispatchEvent(new w.Event('change', { bubbles: true }));
  const o1 = doc.querySelector('[data-act="heals-fix-fixer-model-other"]');
  o1.value = 'gpt-custom';
  o1.dispatchEvent(new w.Event('input', { bubbles: true }));
  next(w, clone(rd));
  await settle();
  assert.equal(doc.querySelector('[data-act="heals-fix-fixer-model-other"]').value, 'gpt-custom', 'Other text survives snapshot');
});

// Bug it catches: a refused Self-heals Save reverted neither the optimistic state nor kept the draft with the refusal in the row.
test('Rules Self-heals row reverts optimistic state and shows refusal when Save is refused', async () => {
  const claudeModels = ['claude-opus-5-6', 'claude-haiku-5-5'];
  const codexModels = ['gpt-6.1-sol'];
  const cat = { claude: claudeModels, codex: codexModels };
  const clis = {
    claude: { models: null, efforts: ['low', 'medium', 'high'] },
    codex: { models: codexModels, efforts: ['low', 'medium', 'high'] },
  };
  const ms = {
    builder: { model: 'claude-opus-5-6', effort: 'medium', agent: 'claude', modelFrom: 'control', effortFrom: 'control', choices: [...claudeModels, ...codexModels], models: cat, clis, missing: null },
    reviewer: { model: 'gpt-6.1-sol', effort: 'medium', agent: 'codex', modelFrom: 'control', effortFrom: 'control', choices: [...codexModels, ...claudeModels], models: cat, clis, missing: null },
    judge: { model: 'claude-opus-5-6', effort: 'medium', agent: 'claude', modelFrom: 'seed', effortFrom: 'seed', choices: [...codexModels, ...claudeModels], models: cat, clis, missing: null },
  };
  const w = v2({ list: ['rules'], query: '?tab=rules' });
  const rd = full();
  rd.panels.rules.data.modelSettings = clone(ms);
  next(w, rd);
  await settle();
  const doc = w.document;
  w.reply = { ok: false, status: 400, text: () => Promise.resolve('bad control action') };
  const c1 = doc.querySelector('[data-act="heals-fix-fixer-cli"]');
  c1.value = 'codex';
  c1.dispatchEvent(new w.Event('change', { bubbles: true }));
  const m1 = doc.querySelector('[data-act="heals-fix-fixer-model"]');
  m1.value = 'gpt-6.1-sol';
  m1.dispatchEvent(new w.Event('change', { bubbles: true }));
  doc.querySelector('[data-act="heals-fix-fixer-save"]').click();
  await settle(); await settle();
  const row = doc.querySelector('.rules-row[data-rule="heals-fix-fixer"]');
  assert.match(row.querySelector('.af-why[role="alert"]').textContent, /bad control action/, 'refusal shown beside Save');
  assert.equal(row.querySelector('.rules-refused'), null, 'no duplicate legacy refusal line');
  assert.equal(row.querySelector('[data-act="heals-fix-fixer-save"]').textContent, 'Try again', 'button becomes Try again on refusal');
  assert.equal(row.querySelector('[data-act="heals-fix-fixer-save"]').hidden, false, 'draft stays Unsaved after refusal');
  doc.querySelector('[data-act="heals-fix-fixer-cancel"]').click();
  await settle();
  assert.equal(doc.querySelector('[data-act="heals-fix-fixer-cli"]').value, '', 'Cancel restores Default after refusal');
  assert.equal(doc.querySelector('[data-act="heals-fix-fixer-model"]').disabled, true, 'model menu disabled again at Default');
});

// D13: Pick for me calls POST control card pick and displays recommendations with Apply and Discard.
test('Issue Inspector: Pick for me displays judge recommendations with Apply and Discard', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  const seat = (model, effort, why) => ({ model, effort, why });
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({
    builder: seat('gpt-6.1-sol', 'high', 'needs deep edit'),
    reviewer: seat('claude-opus-4-6', 'high', 'careful check'),
    judge: seat('claude-sonnet-4-5', 'medium', 'fast triage'),
  })) };
  insp(w).querySelector('[data-act="seats-pick"]').click();
  await settle(); await settle();

  assert.deepEqual(w.posts[0].body, { action: 'card', args: ['20', 'pick'], repo: 'sample' });
  assert.match(insp(w).textContent, /needs deep edit/);
  assert.ok(insp(w).querySelector('[data-act="seats-apply"]'), 'Apply button shown');
  assert.ok(insp(w).querySelector('[data-act="seats-discard"]'), 'Discard button shown');

  insp(w).querySelector('[data-act="seats-discard"]').click();
  assert.equal(insp(w).querySelector('.board-seats-picked'), null, 'Discard clears recommendations');
});

// D14 & D22 (depends): Depends on… submits POST control depends and immediately reflects added/removed dependency.
test('Issue Inspector: Depends on… submits POST control depends and reflects immediately', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  insp(w).querySelector('[data-act="depends"]').click();
  const f = insp(w).querySelector('[data-act="dep-input"]');
  f.value = '21';
  f.dispatchEvent(new w.Event('input', { bubbles: true }));

  w.reply = { ok: true, status: 200, headers: new w.Headers({ 'X-Answered-At': String((T0 + 2000) / 1000) }), text: () => Promise.resolve('ok') };
  insp(w).querySelector('[data-act="dep-add"]').click();
  await settle(); await settle();

  assert.deepEqual(w.posts[0].body, { action: 'depends', args: ['20', 'add', '21'], repo: 'sample' });
  assert.ok(insp(w).querySelector('.board-dep[data-dep="21"]'), 'added dependency #21 reflected immediately in Inspector');
  assert.match(insp(w).textContent, /Now waits on #21\./);

  w.reply = { ok: true, status: 200, headers: new w.Headers({ 'X-Answered-At': String((T0 + 3000) / 1000) }), text: () => Promise.resolve('ok') };
  insp(w).querySelector('.board-dep[data-dep="21"] [data-act="dep-remove"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts[1].body, { action: 'depends', args: ['20', 'remove', '21'], repo: 'sample' });
  assert.equal(insp(w).querySelector('.board-dep[data-dep="21"]'), null, 'removed dependency #21 cleared immediately in Inspector');
});

// D15 & D16: Hold moves queued issue to Held Back; Release hold moves owner-held issue to Up Next.
test('Issue Inspector: Hold and Release hold send control actions and move issues between sections', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  w.reply = record({ held: [77, 20] }, T0 + 1000);
  insp(w).querySelector('[data-act="hold"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts[0].body, { action: 'hold', args: ['20'], repo: 'sample' });
  assert.ok(inCol(w, 'held').includes(20), '#20 moved into Held Back');

  bcard(w, 77).click();
  w.reply = record({ held: [20] }, T0 + 2000);
  assert.match(insp(w).textContent, /Release hold to move it to Up Next\./);
  assert.equal(insp(w).querySelector('[data-act="release"]').getAttribute('aria-label'), 'Release hold on #77 and move it to Up Next');
  insp(w).querySelector('[data-act="release"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts[1].body, { action: 'release', args: ['77'], repo: 'sample' });
  assert.ok(inCol(w, 'queue').includes(77), '#77 moved into Up Next');
});

test('Issue Inspector: Release hold names the remaining label instead of promising Up Next', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const d = studioData();
  d.panels.board.data.control.held.push(78);
  next(w, d);
  bcard(w, 78).click();
  const release = insp(w).querySelector('[data-act="release"]');
  const warning = 'Release hold. It stays held: Held by a label: hold';
  assert.ok(insp(w).textContent.includes(warning));
  assert.equal(release.getAttribute('aria-label'), warning);
  assert.doesNotMatch(insp(w).textContent, /Up Next/);
  w.reply = record({ held: [77] }, T0 + 1000);
  release.click();
  await settle(); await settle();
  assert.deepEqual(w.posts[0].body, { action: 'release', args: ['78'], repo: 'sample' });
  assert.equal(insp(w).dataset.col, 'held');
  assert.match(insp(w).textContent, /Held by a label: hold/);
  assert.doesNotMatch(insp(w).textContent, /Up Next|Held by you/);
});

// D17: Start now arms on first click and sends POST control now on second click.
test('Issue Inspector: Start now arms on first click and sends POST control now on second click', async () => {
  const w = v2({ list: ['board', 'belt'], query: '?tab=overview&view=board' });
  next(w, studioData());
  const btn = () => insp(w).querySelector('[data-act="now"]');
  btn().click();
  assert.equal(w.posts.length, 0, 'first click only arms guard');
  assert.equal(btn().dataset.armed, '', 'Start now button armed');
  w.reply = record({ ...CONTROL, held: [77], now: [20], nowSince: { 20: new Date(T0 - 3000).toISOString() } }, T0 + 1000);
  btn().click();
  await settle(); await settle();
  assert.deepEqual(w.posts[0].body, { action: 'now', args: ['20'], repo: 'sample' });
  for (const box of [insp(w), bcard(w, 20)]) {
    assert.equal(box.querySelector('[data-act="now"]'), null, 'an accepted request still offered Start now');
    assert.match(box.textContent, /Waiting for a pick, asked 3 s ago/);
  }
  w.CT_OVERLAYS.go('live', 'active');
  const loop = w.document.querySelector('#panel-board-loop');
  assert.equal(loop.closest('[data-ct-off]'), null);
  tick(w, 1000);
  assert.match(loop.textContent, /#20\s*Waiting for a pick, asked 4 s ago/, 'Live Floor must count on with Queue hidden');
  const d = studioData(), board = d.panels.board.data;
  board.control.now = [20];
  board.control.nowSince = { 20: new Date(T0 - 3000).toISOString() };
  board.releaseRun = { kind: 'release', version: '2.4.1', state: 'running', ended: null, suiteStarted: new Date(T0).toISOString() };
  next(w, d);
  tick(w, 1000);
  assert.match(loop.textContent, /#20\s*Waits for the release tests of 2\.4\.1/, 'the timer hid the release hold');
  w.CT_OVERLAYS.go('queue', 'board');
  assert.match(bcard(w, 20).textContent, /Waits for the release tests of 2\.4\.1/, 'Queue hid the release hold');
});

// Bug it catches (issue 3940): .btn-cost follows .btn-primary with the same specificity, so the unarmed Inspector
// Start now button showed amber (--warn) text on --accent instead of --on-accent.
test('Issue Inspector: Start now uses --on-accent on --accent while unarmed and --warn on --warn-bg when armed', () => {
  const hexRgb = (hex) => {
    const n = parseInt(hex.slice(1), 16);
    return `rgb(${(n >> 16) & 255}, ${(n >> 8) & 255}, ${n & 255})`;
  };
  const themes = [
    ['light', cssVars(cssBlock(':root {'))],
    ['dark', cssVars(cssBlock(':root[data-theme="dark"] {'))],
  ];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const st = w.document.createElement('style');
  st.textContent = cssAt(1280);
  w.document.head.append(st);
  next(w, studioData());
  const btn = insp(w).querySelector('[data-act="now"]');
  const plain = w.document.createElement('button');
  plain.className = 'btn btn-cost';
  w.document.body.append(plain);
  for (const [theme, vars] of themes) {
    w.document.documentElement.dataset.theme = theme;
    const cs = w.getComputedStyle(btn);
    assert.equal(cs.color, hexRgb(vars['on-accent']), `${theme} unarmed color`);
    assert.equal(cs.backgroundColor, hexRgb(vars.accent), `${theme} unarmed background`);
    assert.equal(cs.borderTopStyle, 'dashed', `${theme} unarmed border style`);
    assert.equal(cs.borderTopColor, hexRgb(vars.warn), `${theme} unarmed border color`);
    assert.equal(w.getComputedStyle(plain).color, hexRgb(vars.warn), `${theme} plain .btn-cost keeps --warn`);
  }
  btn.click();
  assert.equal(btn.getAttribute('aria-pressed'), 'true');
  for (const [theme, vars] of themes) {
    w.document.documentElement.dataset.theme = theme;
    const cs = w.getComputedStyle(btn);
    assert.equal(cs.color, hexRgb(vars.warn), `${theme} armed color`);
    assert.equal(cs.backgroundColor, hexRgb(vars['warn-bg']), `${theme} armed background`);
    assert.equal(cs.borderTopStyle, 'solid', `${theme} armed border style`);
  }
});

// D23: Narrow viewport opens Issue Inspector in CT_OVERLAYS.dialog slide-over drawer,
// CT_OVERLAYS.focusQueuedCard() selects and opens the issue, and DnD, arrows, unlabel, Show the change, Umbrellas still work.
test('Queue Studio: narrow drawer, focusQueuedCard, DnD, arrow moves, unlabel, Show the change, and Umbrellas', async () => {
  const d = studioData();
  d.panels.board.data.held[0].changed = { by: 'octocat', before: 'old text', now: 'new text' };
  d.panels.board.data.open.umbrellas = [{ issue: 40, title: 'Parent', url: `${P}/40`, parts: ['#21', '#22'], closed: [], all: 2, done: 0 }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board', width: 800 });
  next(w, d);
  assert.equal(w.document.querySelector('#overlay-bg > .board-inspector-drawer'), null, 'drawer does not auto-open on initial narrow load');

  w.CT_OVERLAYS.focusQueuedCard({ issue: 78, col: 'held' });
  const drawer = w.document.querySelector('#overlay-bg > .board-inspector-drawer');
  assert.ok(drawer && !drawer.hidden && !w.document.getElementById('overlay-bg').hidden, 'narrow focusQueuedCard opens CT_OVERLAYS.dialog slide-over drawer');
  assert.equal(drawer.dataset.issue, '78');
  assert.ok(drawer.querySelector('[data-act="unlabel"]'), 'Remove the label and queue it shown inside drawer');
  w.CT_OVERLAYS.close(false);

  // Drag-and-drop and arrow-key move still work on list rows.
  w.reply = record({ held: [77, 78], order: [20, 22] }, T0 + 1000);
  dragTo(w, bcard(w, 22), bcard(w, 21));
  await settle(); await settle();
  assert.deepEqual(w.posts[0].body, { action: 'order', args: ['--was', '[]', '20', '22'], repo: 'sample' });
  w.posts.length = 0;
  w.reply = record({ held: [77, 78], order: [21, 20, 22] }, T0 + 2000);
  bcard(w, 21).dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }));
  await settle(); await settle();
  assert.equal(w.posts[0].body.action, 'order', 'ArrowUp triggers queue move');

  // Show the change in Inspector (drawer on narrow) and Umbrellas view still work.
  bcard(w, 76).click();
  const d2 = w.document.querySelector('#overlay-bg > .board-inspector-drawer');
  d2.querySelector('[data-act="show-change"]').click();
  assert.ok(d2.querySelector('.rules-change'), 'Show the change diff renders inside Inspector drawer');
  w.CT_OVERLAYS.close(false);

  $(w, '#subribbon [data-sub="umbrellas"]').click();
  await settle();
  assert.equal(shown(w, 'board').querySelector('.board-parents').hidden, false, 'Queue > Umbrellas stays visible');
});

// E3: Clicking a Built or issue-less Held card row (no data-issue) must not reset the Inspector to raw.queue[0]
// or open the slide-over drawer on a narrow screen.
test('Queue Studio: clicking Built or issue-less card row does not open Inspector for another issue', () => {
  const d = studioData();
  d.panels.board.data.awaitingDeploy = [{ issue: 90, title: 'Deployed fix', url: `${P}/90` }];
  d.panels.board.data.cards = [{ card: 'c20261221T131315-conveyor-belt-9', kind: 'follow-up', title: 'Orphan card', held: true }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board', width: 800 });
  next(w, d);
  const built = shown(w, 'board').querySelector('.bcard[data-built="90"]');
  assert.ok(built, 'Built row rendered');
  built.querySelector('.board-title').click();
  assert.equal(w.document.querySelector('#overlay-bg > .board-inspector-drawer'), null, 'Built row click does not open drawer');

  const orphan = shown(w, 'board').querySelector('.bcard[data-card="c20261221T131315-conveyor-belt-9"]');
  assert.ok(orphan, 'Held issue-less card row rendered');
  orphan.querySelector('.board-title').click();
  assert.equal(w.document.querySelector('#overlay-bg > .board-inspector-drawer'), null, 'issue-less card click does not open drawer');
});

// E4: Pressing Enter or Space on a focused row opens it in the Issue Inspector for keyboard users.
test('Queue Studio: Enter and Space on a focused row open that issue in the Issue Inspector', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  assert.equal(insp(w).dataset.issue, '20');

  const row21 = bcard(w, 21);
  row21.focus();
  row21.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
  assert.equal(insp(w).dataset.issue, '21', 'Enter opens #21 in the Issue Inspector');

  const row77 = bcard(w, 77);
  row77.focus();
  row77.dispatchEvent(new w.KeyboardEvent('keydown', { key: ' ', bubbles: true, cancelable: true }));
  assert.equal(insp(w).dataset.issue, '77', 'Space opens #77 in the Issue Inspector');
});

// E5: isNarrow checks .main-col (the panel-col container) instead of .board-studio so a container > 960px with
// padded studio < 960px does not open the drawer while the side pane is still visible.
test('Queue Studio: container > 960px with padded studio < 960px keeps side pane without opening drawer', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board', width: 1400 });
  next(w, studioData());
  const mainCol = w.document.querySelector('.main-col');
  const studio = shown(w, 'board').querySelector('.board-studio');
  assert.ok(mainCol && studio, '.main-col and .board-studio exist');
  mainCol.getBoundingClientRect = () => ({ width: 965, height: 800, top: 0, left: 0, right: 965, bottom: 800 });
  studio.getBoundingClientRect = () => ({ width: 930, height: 600, top: 0, left: 0, right: 930, bottom: 600 });

  bcard(w, 21).click();
  assert.equal(insp(w).dataset.issue, '21', 'side pane updates to #21');
  assert.equal(w.document.querySelector('#overlay-bg > .board-inspector-drawer'), null, 'drawer stays closed when .main-col > 960px');

  // Border-box 980px with 18px horizontal padding gives 944px content-box inline-size (<= 960px), matching @container panel-col.
  mainCol.style.paddingLeft = '18px';
  mainCol.style.paddingRight = '18px';
  mainCol.getBoundingClientRect = () => ({ width: 980, height: 800, top: 0, left: 0, right: 980, bottom: 800 });
  bcard(w, 22).click();
  const drawer = w.document.querySelector('#overlay-bg > .board-inspector-drawer');
  assert.ok(drawer && !drawer.hidden, 'drawer opens when .main-col content-box width (944px) is <= 960px');
  assert.equal(drawer.dataset.issue, '22', 'drawer opens for #22');
});

// E6: Adding a dependency hides Start now, and removing that same dependency before the next snapshot restores Start now.
test('Issue Inspector: removing a pending added dependency restores Start now before the next snapshot', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  assert.ok(insp(w).querySelector('[data-act="now"]'), 'Start now initially visible');

  insp(w).querySelector('[data-act="depends"]').click();
  const f = insp(w).querySelector('[data-act="dep-input"]');
  f.value = '21';
  f.dispatchEvent(new w.Event('input', { bubbles: true }));
  w.reply = { ok: true, status: 200, headers: new w.Headers({ 'X-Answered-At': String((T0 + 2000) / 1000) }), text: () => Promise.resolve('ok') };
  insp(w).querySelector('[data-act="dep-add"]').click();
  await settle(); await settle();
  assert.equal(insp(w).querySelector('[data-act="now"]'), null, 'Start now hidden while added dependency #21 is pending');

  w.reply = { ok: true, status: 200, headers: new w.Headers({ 'X-Answered-At': String((T0 + 3000) / 1000) }), text: () => Promise.resolve('ok') };
  insp(w).querySelector('.board-dep[data-dep="21"] [data-act="dep-remove"]').click();
  await settle(); await settle();
  assert.ok(insp(w).querySelector('[data-act="now"]'), 'Start now restored after removing pending #21');
});

// E1 (path 1): When the inspected issue leaves Up Next and Held Back (e.g. picked onto the belt), ensureSelected()
// must close the narrow drawer and clear the selection instead of switching to the next queued issue (#21).
test('Issue Inspector: closes narrow drawer and clears selection when inspected issue leaves queue', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board', width: 800 });
  next(w, studioData());

  bcard(w, 20).click();
  const drawer = w.document.querySelector('#overlay-bg > .board-inspector-drawer');
  assert.ok(drawer && !drawer.hidden, 'drawer opens for #20');
  assert.equal(drawer.dataset.issue, '20');
  drawer.querySelector('[data-act="depends"]').click();
  assert.ok(drawer.querySelector('[data-act="dep-input"]'), 'dependency composer open on #20');

  const d2 = studioData();
  d2.panels.board.data.queue = d2.panels.board.data.queue.filter((x) => x.issue !== 20);
  d2.panels.board.data.open.issues = d2.panels.board.data.open.issues.filter((x) => x.issue !== 20);
  next(w, d2);

  assert.equal(drawer.hidden, true, 'drawer closes when #20 leaves queue');
  assert.equal(w.document.getElementById('overlay-bg').hidden, true, 'overlay backdrop hides when drawer closes');
  assert.equal(insp(w), null, 'inline inspector does not switch to #21');

  // A follow-up poll with #21 still queued must not reopen or silently pick #21.
  const d3 = clone(d2);
  d3.panels.board.data.readAt = '2026-12-21T12:05:00Z';
  next(w, d3);
  assert.equal(drawer.hidden, true, 'drawer stays closed on subsequent poll');
  assert.equal(insp(w), null, 'selection stays cleared on subsequent poll');

  // Re-opening #21 explicitly shows #21 with the old #20 dependency composer closed.
  bcard(w, 21).click();
  assert.equal(drawer.hidden, false, 'drawer opens when #21 is clicked explicitly');
  assert.equal(drawer.dataset.issue, '21');
  assert.equal(drawer.querySelector('[data-act="dep-input"]'), null, 'old #20 dependency composer was cleared');
});

// E1 (wide): On wide layouts, removing the inspected issue clears the pane instead of silently switching to #21.
test('Issue Inspector: inline inspector clears instead of switching to next issue when inspected issue leaves queue', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board', width: 1400 });
  next(w, studioData());
  assert.equal(insp(w).dataset.issue, '20');

  const d2 = studioData();
  d2.panels.board.data.queue = d2.panels.board.data.queue.filter((x) => x.issue !== 20);
  d2.panels.board.data.open.issues = d2.panels.board.data.open.issues.filter((x) => x.issue !== 20);
  next(w, d2);
  assert.equal(insp(w), null, 'inline inspector clears instead of showing #21');
});

// E1 (path 2): Command Palette jumps to another project's issue or a missing issue must not open the drawer
// on the shown project's first queued issue (or on a same-numbered issue in the shown project).
test('Issue Inspector: palette jump to another project or missing issue never opens another issue in drawer', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board', width: 800 });
  next(w, studioData());
  const search = () => shown(w, 'board').querySelector('input[data-filter="text"]');
  const drawer = () => w.document.querySelector('#overlay-bg > .board-inspector-drawer');

  w.CT_OVERLAYS.focusQueuedCard({ repo: 'other-repo', col: 'queue', issue: 99 });
  assert.equal(drawer(), null, 'other-repo #99 does not open drawer on sample #20');
  assert.equal(search().value, '', 'other-repo #99 does not overwrite shown project search box');

  w.CT_OVERLAYS.focusQueuedCard({ repo: 'other-repo', col: 'queue', issue: 20 });
  assert.equal(drawer(), null, 'other-repo #20 does not open drawer on sample #20');
  assert.equal(search().value, '', 'other-repo #20 does not overwrite shown project search box');

  bcard(w, 20).click();
  assert.ok(drawer() && !drawer().hidden && drawer().dataset.issue === '20', 'sample #20 opens drawer');
  w.CT_OVERLAYS.focusQueuedCard({ repo: 'other-repo', col: 'queue', issue: 99 });
  assert.equal(drawer().hidden, true, 'other-repo jump closes drawer instead of showing sample #20');

  w.CT_OVERLAYS.focusQueuedCard({ repo: 'sample', col: 'queue', issue: 999 });
  assert.equal(drawer().hidden, true, 'missing sample #999 does not open drawer on first queued issue');
  assert.equal(insp(w), null, 'missing sample #999 clears selection instead of showing #20');
});

function filterData() {
  const d = studioData();
  const b = d.panels.board.data;
  b.areaPrefix = 'area:';
  const open = b.open;
  open.count = 6;
  open.split = { queued: 2, you: 1, labelOrRule: 2, landed: 0, belt: 1 };
  open.issues = [
    { issue: 3887, title: 'Linear GraphQL driver', url: `${P}/3887`, priority: 'P1', labels: ['area:tracker', 'enhancement'], countIn: 'queued', dependsOn: [] },
    { issue: 3889, title: 'Multi-tracker config docs', url: `${P}/3889`, priority: 'P3', labels: ['area:docs', 'bug'], countIn: 'queued', dependsOn: [] },
    { issue: 76, title: 'Split umbrella', url: `${P}/76`, priority: 'P3', labels: ['area:tracker'], countIn: 'labelOrRule', dependsOn: [] },
    { issue: 77, title: 'Owner held', url: `${P}/77`, priority: 'P2', labels: ['area:ui'], countIn: 'you', dependsOn: [] },
    { issue: 78, title: 'Label held', url: `${P}/78`, priority: 'P3', labels: ['area:docs', 'hold'], countIn: 'labelOrRule', dependsOn: [] },
    { issue: 63, title: 'Building on belt', url: `${P}/63`, priority: 'P1', labels: ['area:tracker'], countIn: 'belt', dependsOn: [] },
  ];
  b.queue = [
    { repo: 'sample', card: null, issue: 3889, title: 'Multi-tracker config docs', url: `${P}/3889`, priority: 'P3', labels: ['area:docs', 'bug'] },
    { repo: 'sample', card: null, issue: 3887, title: 'Linear GraphQL driver', url: `${P}/3887`, priority: 'P1', labels: ['area:tracker', 'enhancement'] },
  ];
  b.held[0].labels = ['area:tracker'];
  b.held[1].labels = ['area:ui'];
  b.held[2].labels = ['area:docs', 'hold'];
  b.waits = [];
  b.skipped = [];
  return d;
}

const visibleIssues = (w) => Array.from(shown(w, 'board').querySelectorAll('.bcard[data-issue]'), (el) => Number(el.dataset.issue));
const setSelect = (w, act, value) => {
  const s = shown(w, 'board').querySelector(`select[data-act="${act}"]`);
  s.value = value;
  s.dispatchEvent(new w.Event('change', { bubbles: true }));
};

// Bug it catches (D3): Search # or title… failed to match a leading # issue query across Up Next and Held Back.
test('Queue Studio filters: typing #3889 into Search # or title… shows only matching rows', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  const box = shown(w, 'board').querySelector('input[data-filter="text"]');
  assert.equal(box.placeholder, 'Search # or title…');
  box.value = '#3889';
  box.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(visibleIssues(w), [3889]);
});

// Bug it catches (D4): selecting Priority in Sort failed to reorder Up Next or write the bsort/bdir URL params.
test('Queue Studio filters: selecting Priority in Sort reorders rows and updates bsort', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  assert.deepEqual(inCol(w, 'queue'), [3889, 3887]);
  setSelect(w, 'bsort', 'priority');
  assert.deepEqual(inCol(w, 'queue'), [3887, 3889]);
  assert.equal(new URL(w.location.href).searchParams.get('bsort'), 'priority');
  shown(w, 'board').querySelector('button[data-act="bdir"]').click();
  assert.deepEqual(inCol(w, 'queue'), [3889, 3887]);
  assert.equal(new URL(w.location.href).searchParams.get('bdir'), 'desc');
});

// Bug it catches (D5): selecting P3 in Priority failed to filter both columns or update the bprio URL param.
test('Queue Studio filters: selecting P3 in Priority keeps only P3 issues and updates bprio', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  setSelect(w, 'bprio', 'P3');
  assert.deepEqual(inCol(w, 'queue'), [3889]);
  assert.deepEqual(inCol(w, 'held'), [76, 78]);
  assert.equal(new URL(w.location.href).searchParams.get('bprio'), 'P3');
  assert.match(shown(w, 'board').querySelector('[data-filter="chip-bprio"] .board-chip-text').textContent, /Priority: P3/);
});

// Bug it catches (D6): selecting an area in Area failed to filter rows by areaPrefix label or update barea.
test('Queue Studio filters: selecting an area in Area keeps only matching issues', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  setSelect(w, 'barea', 'area:tracker');
  assert.deepEqual(inCol(w, 'queue'), [3887]);
  assert.deepEqual(inCol(w, 'held'), [76]);
  assert.equal(new URL(w.location.href).searchParams.get('barea'), 'area:tracker');
  assert.match(shown(w, 'board').querySelector('[data-filter="chip-barea"] .board-chip-text').textContent, /Area: tracker/);
});

// Bug it catches (D7): selecting enhancement in Label failed to filter rows to #3887 or update blabel.
test('Queue Studio filters: selecting a label in Label keeps only matching issues', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  setSelect(w, 'blabel', 'enhancement');
  assert.deepEqual(visibleIssues(w), [3887]);
  assert.equal(new URL(w.location.href).searchParams.get('blabel'), 'enhancement');
  assert.match(shown(w, 'board').querySelector('[data-filter="chip-blabel"] .board-chip-text').textContent, /Label: enhancement/);
});

// Bug it catches (D8): choosing On the belt from the Status chip popover failed to draw the inline belt list.
test('Queue Studio filters: Status > On the belt shows active belt issues inline', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  const board = shown(w, 'board');
  board.querySelector('[data-filter="status-chip"]').click();
  board.querySelector('[data-filter="count:belt"]').click();
  assert.match(board.querySelector('[data-filter="status-chip"]').textContent, /Status: On the belt \(1\)/);
  assert.match(board.querySelector('.board-count-belt').textContent, /#63.*Building on belt/);
});

// Bug it catches (E2): choosing a held bucket in the Status popover called fold.click() before CT_OVERLAYS.close(true),
// which triggered onOutside() -> close(false) and dropped focus to body instead of returning it to the Status chip.
test('Queue Studio filters: choosing Held by you in Status returns focus to the Status chip', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  const board = shown(w, 'board');
  const statusBtn = board.querySelector('[data-filter="status-chip"]');
  statusBtn.click();
  board.querySelector('[data-filter="count:you"]').click();
  assert.equal(board.querySelector('#board-status-pop').hidden, true, 'Status popover closes after selection');
  assert.equal(w.document.activeElement, statusBtn, 'focus returns to the Status chip');
  assert.equal(column(w, 'held').classList.contains('open'), true, 'Held Back opens for the held bucket');
});

// Bug it catches (D9): ? Why held failed to open the popover with plain-English hold explanations and a Rules link.
test('Queue Studio filters: ? Why held opens the hold guide popover with explanations and a Rules link', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, filterData());
  const board = shown(w, 'board');
  const btn = board.querySelector('[data-act="why-held"]');
  btn.click();
  const pop = board.querySelector('#board-why-pop');
  assert.equal(pop.hidden, false);
  assert.equal(btn.getAttribute('aria-expanded'), 'true');
  assert.match(pop.textContent, /Held by you/);
  assert.match(pop.textContent, /Held by a label/);
  assert.match(pop.textContent, /Skipped by a rule/);
  assert.match(pop.textContent, /Waiting on #N/);
  assert.ok(pop.querySelector('a[href*="tab=rules"]'), 'Rules link is present inside the popover');
  assert.equal(column(w, 'held').querySelector('.board-meanings'), null, 'old inline hold guide is gone from Held Back');
});

// Bug it catches (D21): delivering a new snapshot left stale split counts in the Status chip, open Status popover,
// and Held & Queued sub-tab badge.
test('Queue Studio filters: new snapshot refreshes counts in Status chip, open popover, and sub-tab badge', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const d1 = filterData();
  next(w, d1);
  const board = shown(w, 'board');
  const statusBtn = board.querySelector('[data-filter="status-chip"]');
  assert.match(statusBtn.textContent, /Status: All \(6\)/);
  assert.equal($(w, '#sub-board .sub-count')?.textContent, '5');

  statusBtn.click();
  const pop = board.querySelector('#board-status-pop');
  assert.equal(pop.hidden, false);

  const d2 = clone(d1);
  const b2 = d2.panels.board.data;
  b2.readAt = '2026-12-21T12:10:00Z';
  b2.queue.push({ repo: 'sample', card: null, issue: 3890, title: 'New queued', url: `${P}/3890`, priority: 'P2', labels: ['area:new'] });
  b2.open.issues.push({ issue: 3890, title: 'New queued', url: `${P}/3890`, priority: 'P2', labels: ['area:new'], countIn: 'queued', dependsOn: [] });
  b2.open.count = 7;
  b2.open.split = { queued: 3, you: 1, labelOrRule: 2, landed: 0, belt: 1 };
  next(w, d2);

  assert.match(statusBtn.textContent, /Status: All \(7\)/);
  assert.equal(pop.hidden, false, 'open Status popover stays open across live snapshot refresh');
  assert.equal(pop.querySelector('[data-filter="count:queued"] .panel-count')?.textContent, '3');
  assert.equal($(w, '#sub-board .sub-count')?.textContent, '6');
  assert.ok(board.querySelector('select[data-act="barea"] option[value="area:new"]'), 'new snapshot area metadata refreshes');
});

// Bug it catches (D10): actionable rows hid checkboxes behind a Select mode toggle, row clicks fought with checkbox
// clicks, or group Select all swept in nested follow-up rows or failed to show/hide the sticky .board-selbar.
test('Queue Studio bulk select: always-on checkboxes without Select toggle and group Select all toggles .board-selbar', () => {
  const d = studioData();
  d.panels.board.data.control.held.push(78);
  d.panels.board.data.control.handHeld.push(78);
  d.panels.board.data.cards = [
    { card: 'c-pin-1', kind: 'followup', cardKind: 'followup', title: 'Pinned followup card', held: false },
    { card: 'c-fu-2', kind: 'followup', cardKind: 'followup', title: 'Queued followup card', held: false },
  ];
  d.panels.board.data.control.order = ['c-pin-1'];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const board = shown(w, 'board');
  assert.equal(board.querySelector('.board-sel, [data-act="select-queue"], [data-act="select-held"]'), null, 'no Select mode toggle rendered');
  for (const id of [20, 21, 22, 76, 77, 78]) {
    assert.ok(bcard(w, id).querySelector('.sel-box[role="checkbox"][aria-checked="false"]'), `row #${id} has always-on checkbox`);
  }
  assert.ok(board.querySelector('.board-pin[data-card="c-pin-1"] .sel-box[role="checkbox"]'), 'pinned card row has always-on checkbox');
  assert.ok(board.querySelector('.queue-group [data-card="c-fu-2"] .sel-box[role="checkbox"]'), 'follow-up card row has always-on checkbox');
  assert.equal(board.querySelector('.board-selbar'), null, 'bulk bar hidden when nothing checked');

  // Row body click inspects #21 without checking it; checkbox click checks #77 without changing inspected issue.
  bcard(w, 21).click();
  assert.equal(insp(w).dataset.issue, '21');
  assert.equal(bcard(w, 21).querySelector('.sel-box').getAttribute('aria-checked'), 'false');
  bcard(w, 77).querySelector('.sel-box').click();
  assert.equal(insp(w).dataset.issue, '21', 'checkbox click leaves inspected issue unchanged');
  assert.equal(bcard(w, 77).querySelector('.sel-box').getAttribute('aria-checked'), 'true');
  assert.match(board.querySelector('.board-selbar .sel-count').textContent, /1 selected/);

  // Clear #77, then click Select all on Up Next, Build Order; verify queued issue rows toggle and bar appears.
  board.querySelector('.board-selbar .sel-clear').click();
  const queueAll = column(w, 'queue').querySelector(':scope > .board-head [data-act="select-all"]');
  assert.equal(queueAll.textContent, 'Select all 4', 'Up Next Select all counts the 3 queued issues + 1 pinned card');
  queueAll.click();
  for (const id of [20, 21, 22]) {
    assert.equal(bcard(w, id).querySelector('.sel-box').getAttribute('aria-checked'), 'true', `#${id} checked by Select all`);
  }
  assert.equal(board.querySelector('.board-pin[data-card="c-pin-1"] .sel-box').getAttribute('aria-checked'), 'true', 'pinned card checked by Select all');
  assert.equal(board.querySelector('.queue-group [data-card="c-fu-2"] .sel-box').getAttribute('aria-checked'), 'false', 'Up Next Select all does not sweep in follow-up group');
  assert.ok(board.querySelector('.board-selbox .board-selbar'), 'sticky bulk bar shown inside .board-selbox');
  assert.equal(board.querySelector('.board-selbar .sel-count').textContent, '4 selected');
  assert.equal(queueAll.textContent, 'Clear these 4');

  // Clicking Clear these unchecks every row in the group and hides the bulk bar.
  queueAll.click();
  for (const id of [20, 21, 22]) {
    assert.equal(bcard(w, id).querySelector('.sel-box').getAttribute('aria-checked'), 'false', `#${id} unchecked by Clear these`);
  }
  assert.equal(board.querySelector('.board-selbar'), null, 'bulk bar hides after Clear these');

  // Held group Select all toggles only that group's rows without toggling the group fold.
  // The owner held both #77 and #78. The split stays with the parents.
  const grp = column(w, 'held').querySelector('details[data-group="you"]');
  const grpAll = grp.querySelector('[data-act="select-all"]');
  assert.equal(grp.open, true);
  grpAll.click();
  assert.equal(grp.open, true, 'Select all inside summary does not collapse the group');
  assert.equal(bcard(w, 77).querySelector('.sel-box').getAttribute('aria-checked'), 'true');
  assert.equal(bcard(w, 78).querySelector('.sel-box').getAttribute('aria-checked'), 'true');
  assert.equal(bcard(w, 76).querySelector('.sel-box').getAttribute('aria-checked'), 'false');
  assert.equal(board.querySelector('.board-selbar .sel-count').textContent, '2 selected');
});

test('Queue Studio bulk select: Start now cannot start on one click or reuse confirmation after selection changes', async () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const d = studioData();
  const data = d.panels.board.data, ids = [20, 21, 23, 24, 25, 26, 27];
  for (const issue of ids.slice(2)) {
    data.queue.push({ ...data.queue[0], issue, url: `${P}/${issue}`, next: data.queue.length + 1 });
    data.open.issues.push({ ...data.open.issues[0], issue, url: `${P}/${issue}` });
  }
  next(w, d);
  const start = () => shown(w, 'board').querySelector('.board-selbar [data-act="sel-now"]');
  const check = (id) => bcard(w, id).querySelector('.sel-box').click();
  // An all-skipped selection must still explain why nothing started.
  check(76);
  start().click();
  start().click();
  await settle();
  assert.match(shown(w, 'board').querySelector('.board-note').textContent, /Skipped 1: not built itself \(#76\)/);
  assert.equal(w.posts.length, 0);
  check(76);

  ids.forEach(check);
  assert.ok(start().classList.contains('btn-primary'), 'the guard must keep Start now as the primary action');
  start().click();
  await settle();
  assert.equal(w.posts.length, 0);
  assert.equal(start().textContent, 'Click again to start 7 issues');

  let answer;
  w.reply = new Promise((resolve) => { answer = resolve; });
  start().click();
  await settle();
  assert.deepEqual(w.posts.map((p) => p.body), [
    { action: 'now', args: ['--batch', ...ids.map(String)], repo: 'sample' },
  ]);
  // The control reply must settle the whole selection before a snapshot arrives.
  const control = { ...data.control, now: ids };
  answer(record({ record: control, results: ids.map((id) => ({ id: String(id), state: 'accepted', reason: 'saved' })) }, T0 + 1000));
  await settle();
  assert.match(shown(w, 'board').querySelector('.board-note').textContent, /Accepted 7 for the next pick with room/);
  for (const id of ids) {
    const row = bcard(w, id);
    assert.match(row.textContent, /Waiting for a pick/);
    assert.doesNotMatch(row.textContent, /Started|Starting|Requesting/);
    assert.equal(row.querySelector('.af-state'), null, 'the pending chip replaces request feedback');
  }
  advance(w, 5000);
  next(w, clone(d));
  assert.match(bcard(w, 20).textContent, /Waiting for a pick/, 'a stale snapshot must not undo acceptance');

  check(22);
  start().click();
  check(76); // A split umbrella changes the selection but cannot start.
  assert.equal(start().textContent, 'Start now');
  start().click();
  await settle();
  assert.equal(w.posts.length, 1);
  assert.equal(start().textContent, 'Click again to start 1 issue');

  const refresh = clone(d);
  const b = refresh.panels.board.data;
  b.held = b.open.held = b.held.filter((x) => x.issue !== 76);
  b.open.issues = b.open.issues.filter((x) => x.issue !== 76);
  next(w, refresh);
  assert.equal(start().textContent, 'Start now', 'a refresh removed a checked row');
  w.reply = { ok: true, status: 200, text: () => Promise.reject(new Error('reply lost')) };
  start().click();
  start().click();
  await settle();
  assert.match(shown(w, 'board').querySelector('.board-note').textContent, /Unconfirmed for #22/);
  assert.equal(start().disabled, true, 'a lost reply must not offer a blind replay');
  assert.deepEqual(w.posts[1].body.args, ['--batch', '22'], 'completed and removed cards stay out of the next selection');
});

// Bug it catches (D18): Close issue in the bulk bar skipped the two-click arming guard or failed to POST
// control close-issue for each checked GitHub issue (or tried to close a non-issue card).
test('Queue Studio bulk select: two-click Close issue sends POST control close-issue for each checked issue', async () => {
  const d = studioData();
  d.panels.board.data.cards = [{ card: 'c-orphan-1', kind: 'followup', title: 'Orphan held card', held: true }];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const board = shown(w, 'board');
  bcard(w, 20).querySelector('.sel-box').click();
  bcard(w, 77).querySelector('.sel-box').click();
  board.querySelector('.bcard[data-card="c-orphan-1"] .sel-box').click();

  const closeBtn = () => board.querySelector('.board-selbar [data-act="sel-close"]');
  closeBtn().click();
  assert.equal(w.posts.length, 0, 'first click only arms Close issue');
  assert.equal(closeBtn().dataset.armed, '', 'Close issue armed after first click');
  assert.match(closeBtn().textContent, /Click again to close 2 issues/);

  w.reply = { ok: true, status: 200, text: () => Promise.resolve('ok') };
  closeBtn().click();
  for (let i = 0; i < 6; i++) await settle();

  assert.deepEqual(
    w.posts.map((p) => p.body),
    [
      { action: 'close-issue', args: ['20'], repo: 'sample' },
      { action: 'close-issue', args: ['77'], repo: 'sample' },
    ],
    'Close issue sends POST control close-issue once per checked GitHub issue and skips non-issue card',
  );
  assert.match(board.querySelector('.board-note').textContent, /Closed 2 issues: #20, #77.*Skipped 1: no issue \(c-orphan-1\)/);
});

// Bug it catches (D19): clicking Clear in the bulk bar left row checkboxes checked or kept .board-selbar visible.
test('Queue Studio bulk select: Clear unchecks all checked rows and hides .board-selbar', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, studioData());
  const board = shown(w, 'board');
  bcard(w, 20).querySelector('.sel-box').click();
  bcard(w, 76).querySelector('.sel-box').click();
  assert.equal(board.querySelector('.board-selbar .sel-count').textContent, '2 selected');

  board.querySelector('.board-selbar .sel-clear').click();
  for (const id of [20, 76]) {
    assert.equal(bcard(w, id).classList.contains('sel-on'), false, `#${id} sel-on cleared`);
    assert.equal(bcard(w, id).querySelector('.sel-box').getAttribute('aria-checked'), 'false', `#${id} checkbox unchecked`);
  }
  assert.equal(board.querySelector('.board-selbar'), null, 'bulk bar hidden after Clear');
});

// Bug it catches (D20): delivering a fresh board snapshot replaced row DOM nodes or dropped the selected inspector
// issue or checked checkboxes across in-place refresh.
test('Queue Studio bulk select: snapshot refresh updates rows in place and keeps inspector selection and checks', () => {
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  const d1 = studioData();
  next(w, d1);
  const board = shown(w, 'board');
  bcard(w, 77).click();
  bcard(w, 20).querySelector('.sel-box').click();
  bcard(w, 78).querySelector('.sel-box').click();
  const row20 = bcard(w, 20), row77 = bcard(w, 77), row78 = bcard(w, 78);
  assert.equal(insp(w).dataset.issue, '77');
  assert.equal(board.querySelector('.board-selbar .sel-count').textContent, '2 selected');

  const d2 = clone(d1);
  const b2 = d2.panels.board.data;
  b2.readAt = '2026-12-21T12:15:00Z';
  b2.queue[0].title = 'Next up updated';
  b2.held[1].title = 'Owner held updated';
  b2.queue.push({ repo: 'sample', card: null, issue: 23, title: 'Fresh queued issue', url: `${P}/23`, priority: 'P2' });
  b2.open.issues.push({ issue: 23, title: 'Fresh queued issue', url: `${P}/23`, priority: 'P2', labels: [], dependsOn: [] });
  next(w, d2);

  assert.equal(bcard(w, 20), row20, 'queued row #20 updated in place');
  assert.equal(bcard(w, 77), row77, 'inspected held row #77 updated in place');
  assert.equal(bcard(w, 78), row78, 'checked held row #78 updated in place');
  assert.match(row20.textContent, /Next up updated/);
  assert.match(row77.textContent, /Owner held updated/);
  assert.ok(bcard(w, 23), 'newly arrived queued issue #23 rendered');
  assert.equal(insp(w).dataset.issue, '77', 'selected inspector item preserved across snapshot update');
  assert.match(insp(w).querySelector('.board-insp-title').textContent, /Owner held updated/);
  assert.equal(bcard(w, 77).classList.contains('is-selected'), true);
  assert.equal(bcard(w, 20).querySelector('.sel-box').getAttribute('aria-checked'), 'true', '#20 stayed checked');
  assert.equal(bcard(w, 78).querySelector('.sel-box').getAttribute('aria-checked'), 'true', '#78 stayed checked');
  assert.equal(bcard(w, 23).querySelector('.sel-box').getAttribute('aria-checked'), 'false', 'new row #23 starts unchecked');
  assert.equal(board.querySelector('.board-selbar .sel-count').textContent, '2 selected');
});

// Bug it catches (E2, E3, E4): on phones .sel-box stayed 18px instead of 44px; non-issue rows placed .sel-box directly
// before block <p> titles inside grid/block cards so the box sat alone on its own line; and non-issue card clicks do
// not open the Issue Inspector.
test('Queue Studio bulk select: non-issue row layout, no-op inspector click, and phone 44px checkbox target', () => {
  const d = studioData();
  d.panels.board.data.cards = [
    { card: 'c-pin-1', kind: 'followup', cardKind: 'followup', title: 'Pinned followup card', held: false },
    { card: 'c-fu-2', kind: 'followup', cardKind: 'followup', title: 'Queued followup card', held: false },
    { card: 'c-orphan-1', kind: 'followup', title: 'Orphan held card', held: true },
  ];
  d.panels.board.data.control.order = ['c-pin-1'];
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });
  next(w, d);
  const board = shown(w, 'board');

  // E3: each non-issue row wraps .sel-box and its title inside .bcard-top so the box sits beside the text.
  for (const sel of ['.bcard[data-card="c-orphan-1"]', '.queue-group .row[data-card="c-fu-2"]', '.board-pin[data-card="c-pin-1"]']) {
    const row = board.querySelector(sel);
    const head = row && row.querySelector(':scope > .bcard-top');
    assert.ok(head, `${sel} wraps checkbox and title in .bcard-top`);
    assert.ok(head.querySelector('.sel-box[role="checkbox"]'), `${sel} places .sel-box inside .bcard-top`);
    assert.ok(head.querySelector('.board-title'), `${sel} places .board-title inside .bcard-top`);
  }
  // Bug it catches (E3, h38fd206f28c0): .row-main sets flex-wrap: wrap and .bcard-top-wrap did not reset it to
  // nowrap, so long follow-up and orphan titles wrapped below the checkbox (stylesheet check: jsdom has no layout).
  const cssDom = w.document.createElement('style');
  cssDom.textContent = cssAt(1280);
  w.document.head.appendChild(cssDom);
  let flexWrap = '';
  for (const rule of cssDom.sheet.cssRules) {
    if (rule.type !== 1) continue;
    const sels = rule.selectorText?.split(',').map((s) => s.trim()) || [];
    if ((sels.includes('.row-main') || sels.includes('.bcard-top') || sels.includes('.bcard-top-wrap')) && rule.style.flexWrap) {
      flexWrap = rule.style.flexWrap;
    }
  }
  assert.equal(flexWrap, 'nowrap', '.row-main.bcard-top.bcard-top-wrap keeps checkbox beside a wrapping long title');

  // E4: clicking a card with no GitHub issue leaves the inspected issue unchanged.
  bcard(w, 21).click();
  assert.equal(insp(w).dataset.issue, '21');
  board.querySelector('.bcard[data-card="c-orphan-1"]').click();
  assert.equal(insp(w).dataset.issue, '21', 'clicking an orphan card row body does not open it in the Issue Inspector');

  // E2: stylesheet rule check because jsdom does not lay out @media (max-width: 700px) hit targets.
  const floorCss = readFileSync(new URL('../../dashboard/ct-floor.css', import.meta.url), 'utf8');
  const phoneStart = floorCss.indexOf('@media (max-width: 700px)');
  assert.notEqual(phoneStart, -1, 'ct-floor.css has a phone media query');
  const phoneBlock = floorCss.slice(phoneStart);
  assert.match(phoneBlock, /:root\s+\.sel-box\s*\{[^}]*width:\s*44px;[^}]*height:\s*44px;[^}]*min-width:\s*44px;[^}]*min-height:\s*44px;/);
  assert.match(phoneBlock, /:root\s+\.sel-box::before\s*\{[^}]*width:\s*18px;[^}]*height:\s*18px;/);
  assert.match(phoneBlock, /:root\s+\.sel-box\[aria-checked="true"\]::before\s*\{[^}]*background:\s*var\(--accent\);/);
});

// D3 (#3928): a snapshot lacking the issue draws it in Held Back from issuesNow with title, priority, and "just added",
// moves it to Up Next at the end of its priority on the next line, and a later snapshot begun after the line's at
// replaces both.
test('Queue Studio issuesNow: draws in Held Back, moves to Up Next at end of priority, and later snapshot replaces both', () => {
  const tSnap0 = '2026-12-21T12:00:00Z';
  const tLine1 = '2026-12-21T12:01:00Z';
  const tLine2 = '2026-12-21T12:02:00Z';
  const tSnapAfter = '2026-12-21T12:03:00Z';
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });

  const d1 = studioData();
  d1.panels.board.data.readAt = tSnap0;
  d1.panels.board.data.streamLive = true;
  d1.panels.board.data.issuesNow = {
    at: tLine1,
    issues: [{ issue: 99, title: 'Fresh filed task', priority: 'P1', areas: ['area:ui'], held: true, now: false }],
  };
  next(w, d1);

  const row99Held = bcard(w, 99);
  assert.ok(row99Held, '#99 drawn from issuesNow');
  assert.equal(row99Held.dataset.col, 'held', '#99 starts in Held Back when held is true');
  assert.match(row99Held.textContent, /Fresh filed task/);
  assert.match(row99Held.textContent, /P1/);
  assert.match(row99Held.textContent, /just added/);
  assert.match(row99Held.textContent, /New, not released/);

  // Second line releases #99: moves to Up Next at the end of P1 (after snapshot's P1 #22, before P2 #20 and P3 #21).
  const d2 = studioData();
  d2.panels.board.data.readAt = tSnap0;
  d2.panels.board.data.streamLive = true;
  d2.panels.board.data.queue = [
    { ...d2.panels.board.data.queue[2], priority: 'P1', followup: false }, // #22
    { ...d2.panels.board.data.queue[0], priority: 'P2', followup: false }, // #20
    { ...d2.panels.board.data.queue[1], priority: 'P3', followup: false }, // #21
  ];
  d2.panels.board.data.issuesNow = {
    at: tLine2,
    issues: [{ issue: 99, title: 'Fresh filed task', priority: 'P1', areas: ['area:ui'], held: false, now: false }],
  };
  next(w, d2);

  const row99Q = bcard(w, 99);
  assert.ok(row99Q, '#99 still drawn after move');
  assert.equal(row99Q.dataset.col, 'queue', '#99 moved to Up Next when held became false');
  assert.match(row99Q.textContent, /just added/);
  assert.deepEqual(inCol(w, 'queue'), [22, 99, 20, 21], '#99 stands at the end of P1 behind snapshot P1 #22');

  row99Q.click();
  assert.match(insp(w).textContent, /just added/, 'Issue Inspector shows just added for issuesNow row');

  // Later snapshot begun strictly after tLine2 replaces both lines (with or without #99 in the snapshot).
  const d3 = studioData();
  d3.panels.board.data.readAt = tSnapAfter;
  d3.panels.board.data.streamLive = true;
  d3.panels.board.data.issuesNow = null;
  d3.panels.board.data.queue = [
    { ...d3.panels.board.data.queue[2], priority: 'P1' },
    { repo: 'sample', card: null, issue: 99, title: 'Fresh filed task', url: `${P}/99`, priority: 'P1', next: 2 },
    { ...d3.panels.board.data.queue[0], priority: 'P2' },
    { ...d3.panels.board.data.queue[1], priority: 'P3' },
  ];
  next(w, d3);

  const row99Snap = bcard(w, 99);
  assert.equal(row99Snap.dataset.col, 'queue');
  assert.doesNotMatch(row99Snap.textContent, /just added/, 'snapshot begun after line replaces just added chip');
});

// D4 (#3928): a snapshot that began before the issuesNow line does not remove the row (whether it repeats or omits the
// line); a down/stale feed shows the snapshot alone; and an existing snapshot issue moves without "just added".
test('Queue Studio issuesNow: older snapshot keeps row, stale feed hides row, existing issue hold toggles cleanly', () => {
  const tSnap0 = '2026-12-21T12:00:00Z';
  const tSnapBefore = '2026-12-21T12:00:30Z';
  const tLine = '2026-12-21T12:01:00Z';
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });

  const d1 = studioData();
  d1.panels.board.data.readAt = tSnap0;
  d1.panels.board.data.streamLive = true;
  d1.panels.board.data.issuesNow = {
    at: tLine,
    issues: [
      { issue: 105, title: 'Kept across older snap', priority: 'P2', areas: [], held: true, now: false },
      { issue: 77, title: 'Owner held', priority: 'P2', areas: [], held: false, now: false },
    ],
  };
  next(w, d1);

  assert.equal(bcard(w, 105).dataset.col, 'held', '#105 drawn in Held Back');
  assert.equal(bcard(w, 77).dataset.col, 'queue', 'existing #77 moved to Up Next by issuesNow held: false');
  assert.doesNotMatch(bcard(w, 77).textContent, /just added/, 'existing snapshot issue does not say just added');

  // Snapshot begun before tLine and omitting issuesNow must not remove #105 or revert #77.
  const dOlder = studioData();
  dOlder.panels.board.data.readAt = tSnapBefore;
  dOlder.panels.board.data.streamLive = true;
  dOlder.panels.board.data.issuesNow = null;
  next(w, dOlder);

  assert.ok(bcard(w, 105), 'older snapshot begun before line did not remove #105');
  assert.equal(bcard(w, 105).dataset.col, 'held');
  assert.equal(bcard(w, 77).dataset.col, 'queue', 'older snapshot did not revert #77 hold change');

  // Down/stale feed shows the snapshot alone without issuesNow rows.
  const dStale = studioData();
  dStale.panels.board.data.readAt = tSnapBefore;
  dStale.panels.board.data.streamLive = false;
  dStale.panels.board.data.issuesNow = d1.panels.board.data.issuesNow;
  next(w, dStale);

  assert.equal(bcard(w, 105), null, 'stale feed hides issuesNow row #105');
  assert.equal(bcard(w, 77).dataset.col, 'held', 'stale feed falls back to snapshot hold state for #77');
});

// E1 (#3928): a pinned lower-priority issue in d.control.order (with no control answer yet) and a lower-priority
// follow-up still precede both a justAdded P1 row and an existing P1 row released by issuesNow.
test('Queue Studio issuesNow: new and released rows respect snapshot pins and follow-ups ahead of priority', () => {
  const tSnap = '2026-12-21T12:00:00Z';
  const tLine = '2026-12-21T12:01:00Z';
  const w = v2({ list: ['board'], query: '?tab=overview&view=board' });

  const d = studioData();
  const b = d.panels.board.data;
  b.readAt = tSnap;
  b.streamLive = true;
  b.control.order = [21];
  b.control.held = [77];
  b.held = [
    { repo: 'sample', card: null, issue: 77, title: 'Owner held P1', url: `${P}/77`, priority: 'P1', created: '2026-12-21T11:59:00Z', reasons: [{ kind: 'you' }] },
  ];
  b.open.held = b.held;
  b.queue = [
    { repo: 'sample', card: null, issue: 21, title: 'Pinned P3', url: `${P}/21`, priority: 'P3', created: '2026-12-20T10:00:00Z', next: 1 },
    { repo: 'sample', card: null, issue: 50, title: 'Follow-up P3', url: `${P}/50`, priority: 'P3', followup: true, created: '2026-12-20T11:00:00Z', next: 2 },
    { repo: 'sample', card: null, issue: 22, title: 'Snap P1', url: `${P}/22`, priority: 'P1', created: '2026-12-20T12:00:00Z', next: 3 },
    { repo: 'sample', card: null, issue: 20, title: 'Snap P2', url: `${P}/20`, priority: 'P2', created: '2026-12-20T13:00:00Z', next: 4 },
  ];
  b.issuesNow = {
    at: tLine,
    issues: [
      { issue: 77, title: 'Owner held P1', priority: 'P1', areas: [], held: false, now: false },
      { issue: 99, title: 'New P1', priority: 'P1', areas: [], held: false, now: false },
    ],
  };
  next(w, d);

  assert.deepEqual(
    inCol(w, 'queue'),
    [21, 50, 22, 77, 99, 20],
    'pinned #21 and follow-up #50 lead #22, released #77, justAdded #99, and P2 #20'
  );
});

// E3 (#3928): a newer raw control answer (e.g. Pause) lacks unsaved start-rule holds from watchissues.py
// (adopted()/heldnew()/filedheld()); a held issuesNow row stays in Held Back until startSeen lists the issue.
test('Queue Studio issuesNow: newer Pause answer keeps unsaved held row in Held Back until startSeen releases it', async () => {
  const tSnap = '2026-12-21T12:00:00Z';
  const tLine = '2026-12-21T12:01:00Z';
  const tPause = Date.parse('2026-12-21T12:01:30Z');
  const tRelease = Date.parse('2026-12-21T12:01:40Z');
  const w = v2({ list: ['board', 'board-loop'], query: '?tab=overview&view=board' });

  const d = studioData();
  d.panels.board.data.readAt = tSnap;
  d.panels.board.data.streamLive = true;
  d.panels.board.data.issuesNow = {
    at: tLine,
    issues: [{ issue: 99, title: 'Collaborator issue', priority: 'P1', areas: [], held: true, now: false }],
  };
  next(w, d);
  assert.equal(bcard(w, 99).dataset.col, 'held', '#99 starts in Held Back from issuesNow');

  // Pause answer is newer than tLine and its raw control.json lacks #99 in held and startSeen.
  w.reply = record({ mode: 'pause', held: [], startSeen: [] }, tPause);
  shown(w, 'board-loop').querySelector('[data-act="pause"]').click();
  await settle(); await settle();
  // Return from board-loop's view to board so the Queue panel redraws.
  shown(w, 'board');
  assert.equal(bcard(w, 99).dataset.col, 'held', 'newer Pause reply without startSeen keeps #99 in Held Back');

  // Once the owner releases #99, startSeen includes 99 and it moves to Up Next.
  w.DASH_APP.control.answered(null, 'sample', { ...CONTROL, mode: 'pause', held: [], startSeen: [99] }, tRelease, false);
  assert.equal(bcard(w, 99).dataset.col, 'queue', 'newer control reply with #99 in startSeen moves #99 to Up Next');
});

// Bug it catches (#4700): clicking Start now in a phone row could open the Inspector drawer or leave the open
// Inspector's Start now button out of sync with the row's button across redraws.
test('Queue Studio: row Start now does not open Inspector drawer and stays in sync with open Inspector', async () => {
  const narrow = v2({ list: ['board'], query: '?tab=overview&view=board', width: 390 });
  next(narrow, studioData());
  const rowBtn = () => bcard(narrow, 20).querySelector('.board-moves [data-act="now"]');
  assert.ok(rowBtn(), 'row Start now exists at 390px');
  rowBtn().click();
  assert.equal(narrow.posts.length, 0, 'first click sends nothing');
  assert.equal(rowBtn().dataset.armed, '', 'row Start now armed');
  assert.equal(narrow.document.querySelector('#overlay-bg > .board-inspector-drawer'), null, 'first click does not open drawer');
  narrow.reply = record({ ...CONTROL, held: [77] }, T0 + 1000);
  rowBtn().click();
  await settle(); await settle();
  assert.equal(narrow.document.querySelector('#overlay-bg > .board-inspector-drawer'), null, 'second click does not open drawer');
  assert.deepEqual(narrow.posts[0].body, { action: 'now', args: ['20'], repo: 'sample' });

  const wide = v2({ list: ['board'], query: '?tab=overview&view=board', width: 1280 });
  next(wide, studioData());
  const wideRowBtn = () => bcard(wide, 20).querySelector('.board-moves [data-act="now"]');
  const inspBtn = () => insp(wide).querySelector('[data-act="now"]');
  assert.ok(wideRowBtn() && inspBtn(), 'both row and Inspector Start now exist for #20');
  wideRowBtn().click();
  assert.equal(wide.posts.length, 0, 'arming row Start now sends nothing');
  assert.equal(wideRowBtn().dataset.armed, '', 'row Start now armed');
  assert.equal(inspBtn().dataset.armed, '', 'Inspector Start now armed in sync');
  assert.equal(inspBtn().getAttribute('aria-pressed'), 'true');
  wide.reply = record({ ...CONTROL, held: [77] }, T0 + 2000);
  inspBtn().click();
  await settle(); await settle();
  assert.deepEqual(wide.posts[0].body, { action: 'now', args: ['20'], repo: 'sample' });
});

// Bug it catches (F3): row .board-moves Start now and Issue Inspector Start now shared data-focus from guarded(),
// so ACT_FEEDBACK Show and 2.5 s clearState() targeted the hidden desktop row button and left minWidth/onclick on the Inspector button.
test('Queue Studio: desktop Inspector Start now keeps its own data-focus for ACT_FEEDBACK Show and success cleanup', async () => {
  const wide = v2({ list: ['board'], query: '?tab=overview&view=board', width: 1280 });
  next(wide, studioData());
  const rowBtn = () => bcard(wide, 20).querySelector('.board-moves [data-act="now"]');
  const inspBtn = () => insp(wide).querySelector('[data-act="now"]');
  assert.notEqual(rowBtn().dataset.focus, inspBtn().dataset.focus, 'row and Inspector Start now must have distinct data-focus');

  const toasts = [];
  wide.ACT_FEEDBACK.setToastHandler((opts) => { toasts.push(opts); return { isConnected: true, remove: () => {} }; });
  inspBtn().getBoundingClientRect = () => ({ width: 112 });
  inspBtn().click();
  let resolveNow;
  wide.reply = new Promise((r) => { resolveNow = r; });
  inspBtn().click();
  await settle();

  assert.equal(inspBtn().dataset.afPhase, 'run', 'Inspector Start now shows run phase');
  assert.equal(inspBtn().style.minWidth, '112px', 'Inspector Start now locks minWidth');
  assert.equal(rowBtn().dataset.afPhase, undefined, 'hidden row Start now is untouched');
  const focusKey = inspBtn().dataset.focus;
  assert.equal(wide.ACT_FEEDBACK.stateOf(focusKey)?.phase, 'run');

  // Switch away, trigger Show on the toast, and confirm showTarget() targets the visible Inspector button.
  wide.CT_OVERLAYS.go('live', 'active');
  const toast = toasts.findLast((t) => typeof t?.show === 'function');
  assert.equal(typeof toast?.show, 'function', 'switching tabs shows a toast with Show');
  let inspScrolled = 0, rowScrolled = 0;
  inspBtn().scrollIntoView = () => { inspScrolled += 1; };
  rowBtn().scrollIntoView = () => { rowScrolled += 1; };
  toast.show();
  assert.equal(inspScrolled, 1, 'Show scrolls the Inspector Start now button into view');
  assert.equal(rowScrolled, 0, 'Show must not target the hidden row Start now button');

  resolveNow(record({ ...CONTROL, held: [77] }, T0 + 2000));
  await settle(); await settle();
  assert.equal(inspBtn().dataset.afPhase, 'ok', 'Inspector Start now shows ok phase');
  assert.equal(rowBtn().dataset.afPhase, undefined, 'hidden row Start now stays untouched on ok');

  // Advance past OK_MS (2500 ms) so clearState() resets the Inspector button itself.
  advance(wide, 2600);
  assert.equal(wide.ACT_FEEDBACK.stateOf(focusKey), null, 'success state cleared after 2.5 s');
  assert.equal(inspBtn().dataset.afPhase, undefined, 'Inspector ok phase cleared');
  assert.equal(inspBtn().style.minWidth, '', 'Inspector minWidth cleared');
  assert.equal(inspBtn().onclick, null, 'Inspector noopClick cleared');
  assert.equal(inspBtn().classList.contains('is-ok'), false, 'Inspector is-ok cleared');
});
