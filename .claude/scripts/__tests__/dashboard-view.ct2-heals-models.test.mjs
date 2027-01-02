// SPDX-License-Identifier: Apache-2.0
// The five Self-heals rows under Rules → Models & AI (rulesHealsModels, parts/rules-moves.js; modelCtl,
// parts/rules-rows.js), their styled CLI/Model/Effort pickers, >50-model find field, Other…, Antigravity per-model
// efforts, Unsaved/Save/Cancel drafts, Undo with undoes conflict checking, and the Self-heals tab reading CLI-explicit
// control.heals entries (parts/board-seats.js healsOf/healsAtDefault, parts/heals-check.js, parts/heals-fix.js).
// Shared setup: dashboard-view.helpers.mjs (the snapshot, the posts) and dashboard-view.ct2-helpers.mjs (the page).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { T0, full, deliver, next, settle, act, rulesP, cases, TA, clone } from './dashboard-view.helpers.mjs';
import { v2, shown, resizeTo } from './dashboard-view.ct2-helpers.mjs';
import { runEngine } from './dashboard-view.chain-helpers.mjs';

const test = cases(import.meta.url);
// Runs `conveyor.sh control` against a temp repo and stubs only the opencode CLI so the Chain test reads what the real
// engine writes instead of a hand-written control.heals literal.
const HEALS_CHAIN = `set -e
setup_main
# stub: opencode is the model CLI listed by hostclis() when control heals saves an OpenCode step.
cat > "$STUB/opencode" <<'EOF'
#!/usr/bin/env bash
[ "\${1:-}" = models ] && printf '%s\n' openrouter/deepseek/deepseek-v4.1-flash-1017
EOF
chmod +x "$STUB/opencode"
loop control heals check.second opencode openrouter/deepseek/deepseek-v4.1-flash-1017 high > /dev/null
loop control`;
// The snapshot's selfheals.stepModels: the model of each step that the control record leaves at its default.
const DEFAULTS = { 'check.first': 'claude-haiku-5-5', 'check.second': 'claude-sonnet-5-5', 'fix.fixer': 'claude-haiku-5-5', 'fix.judge': 'claude-haiku-5-5', 'fix.second': 'claude-opus-5-5' };
// Legacy cli-less check.first and fix.fixer overrides.
const HEALS = { check: { first: { model: 'gpt-6-astra', effort: 'high' } }, fix: { fixer: { model: 'claude-fable-5-2', effort: null } } };
const ROW_KEYS = ['heals-check-first', 'heals-check-second', 'heals-fix-fixer', 'heals-fix-judge', 'heals-fix-second'];
const ROW_LABELS = ['Check: first reader', 'Check: second reader', 'Fix: fixer', 'Fix: judge', 'Fix: larger model'];
const MANY_OC = Array.from({ length: 55 }, (_, i) => (i === 10 ? 'openrouter/deepseek/deepseek-v4.1-flash-1017' : `openrouter/vendor/m-${i}`));

const rowOf = (w, k) => rulesP(w).querySelector(`.rules-row[data-rule="${k}"]`);
const groupOf = (w) => rulesP(w).querySelector('.rules-group[data-group="healsmodels"]');
const controlPosts = (w) => w.posts.filter((p) => p.url === 'control').map((p) => p.body);

// Bug it catches: Rules → Models & AI still renders one heals-models row with count 1 and unstyled seatMenus() selects,
// drops or misorders a step row, fails to infer CLI for legacy cli-less entries, or Search rules fails to match a step.
test('Rules, Models & AI: Self-heals card shows count 5 with five styled modelCtl rows and Search rules matches individual steps', async () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = clone(HEALS);
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  const grp = groupOf(w);
  assert.ok(grp, 'the Models & AI group has a Self-heals card');
  assert.equal(grp.querySelector('.rules-group-count').textContent, '5', 'Self-heals card count is 5');
  assert.equal(rowOf(w, 'heals-models'), null, 'old single heals-models row is removed');
  const rows = [...grp.querySelectorAll('.rules-row')];
  assert.deepEqual(rows.map((r) => r.dataset.rule), ROW_KEYS);
  assert.deepEqual(rows.map((r) => r.querySelector('.board-label').textContent), ROW_LABELS);
  for (const k of ROW_KEYS) {
    const r = rowOf(w, k);
    for (const part of ['cli', 'model', 'effort']) {
      const el = act(r, `${k}-${part}`);
      assert.ok(el && el.classList.contains('field') && el.classList.contains('board-select'), `${k}-${part} is a styled .field.board-select`);
    }
  }
  // Legacy cli-less check.first resolves to codex; fix.fixer resolves to claude; unset steps show Default (<model>).
  assert.equal(act(rowOf(w, 'heals-check-first'), 'heals-check-first-cli').value, 'codex');
  assert.equal(act(rowOf(w, 'heals-check-first'), 'heals-check-first-model').value, 'gpt-6-astra');
  assert.equal(act(rowOf(w, 'heals-check-first'), 'heals-check-first-effort').value, 'high');
  assert.equal(act(rowOf(w, 'heals-fix-fixer'), 'heals-fix-fixer-cli').value, 'claude');
  assert.equal(act(rowOf(w, 'heals-fix-fixer'), 'heals-fix-fixer-model').value, 'claude-fable-5-2');
  assert.match(act(rowOf(w, 'heals-check-second'), 'heals-check-second-cli').options[0].textContent, /^Default \(claude-sonnet-5-5\)$/);
  // Search rules matches individual steps.
  TA.type(act(rulesP(w), 'rules-find'), 'second reader');
  await settle();
  const visible = [...grp.querySelectorAll('.rules-row')].filter((r) => !r.hidden).map((r) => r.dataset.rule);
  assert.deepEqual(visible, ['heals-check-second']);
  assert.equal(grp.querySelector('.rules-group-count').textContent, '1');
});

// Bug it catches: Self-heals rows posted immediately without Unsaved/Save, omitted the CLI argument, failed to show the
// >50-model find field, lacked Other… custom model entry, ignored Antigravity per-model effort filtering, or failed to
// post `default` when reset to Default.
test('Rules Self-heals rows: Unsaved draft sends no POST until Save, supports >50 find field, Other…, Antigravity efforts, and Default reset', async () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = clone(HEALS);
  for (const seat of ['builder', 'reviewer']) {
    const s = d.panels.rules.data.modelSettings[seat];
    s.clis.opencode = { models: MANY_OC, efforts: ['low', 'medium', 'high'] };
    s.clis.antigravity = { models: ['gem-fast', 'gem-deep'], efforts: ['low', 'medium', 'high'] };
    s.modelEfforts = { 'gem-fast': ['low', 'medium'], 'gem-deep': ['high'] };
  }
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  w.posts.splice(0);

  // >50-model find field on opencode (check.second), and default effort shows no seeded effort on opencode.
  const r2 = () => rowOf(w, 'heals-check-second');
  TA.pick(act(r2(), 'heals-check-second-cli'), 'codex');
  await settle();
  assert.equal(act(r2(), 'heals-check-second-effort').options[0].textContent, 'Default effort (medium)', 'unset step on codex shows seeded medium effort');
  assert.match(r2().querySelector('.rules-in-force').textContent, /Effortmedium/, 'unset step In force shows medium effort');
  TA.pick(act(r2(), 'heals-check-second-cli'), 'opencode');
  await settle();
  assert.equal(act(r2(), 'heals-check-second-effort').options[0].textContent, 'Default effort', 'opencode shows no seeded effort');
  assert.equal(r2().querySelector('select[data-act="heals-check-second-model"]'), null, 'over 50 models renders find field instead of select');
  const find = act(r2(), 'heals-check-second-model-find');
  TA.type(find, 'deepseek-v4.1');
  r2().querySelector('.rules-price-linebtn[data-model="openrouter/deepseek/deepseek-v4.1-flash-1017"]').click();
  await settle();
  TA.pick(act(r2(), 'heals-check-second-effort'), 'high');
  await settle();
  assert.equal(act(r2(), 'heals-check-second-save').hidden, false, 'Save shows while Unsaved');
  assert.equal(controlPosts(w).length, 0, 'no POST is sent while Unsaved');
  act(r2(), 'heals-check-second-save').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{ action: 'heals', args: ['check.second', 'opencode', 'openrouter/deepseek/deepseek-v4.1-flash-1017', 'high'], repo: 'sample' }]);
  assert.equal(rulesP(w).querySelector('.rules-note').textContent, 'Saved: Check: second reader now openrouter/deepseek/deepseek-v4.1-flash-1017 · high', 'Save line uses step name, not row key');
  assert.equal(act(r2(), 'heals-check-second-save').hidden, true, 'Save hides after save');
  assert.equal(act(r2(), 'heals-check-second-cancel').hidden, true, 'Cancel hides after save');

  // Antigravity per-model effort filtering and reset on incompatible model switch (fix.judge).
  w.posts.splice(0);
  const rj = () => rowOf(w, 'heals-fix-judge');
  TA.pick(act(rj(), 'heals-fix-judge-cli'), 'antigravity');
  await settle();
  assert.equal(act(rj(), 'heals-fix-judge-effort').options[0].textContent, 'Default effort', 'Antigravity shows no seeded effort');
  TA.pick(act(rj(), 'heals-fix-judge-model'), 'gem-deep');
  await settle();
  assert.deepEqual([...act(rj(), 'heals-fix-judge-effort').options].map((o) => o.value), ['', 'high']);
  TA.pick(act(rj(), 'heals-fix-judge-effort'), 'high');
  await settle();
  TA.pick(act(rj(), 'heals-fix-judge-model'), 'gem-fast');
  await settle();
  assert.deepEqual([...act(rj(), 'heals-fix-judge-effort').options].map((o) => o.value), ['', 'low', 'medium']);
  assert.equal(act(rj(), 'heals-fix-judge-effort').value, '', 'incompatible Antigravity effort resets to Default effort');
  TA.pick(act(rj(), 'heals-fix-judge-effort'), 'medium');
  await settle();
  assert.equal(controlPosts(w).length, 0, 'no POST before Save');
  act(rj(), 'heals-fix-judge-save').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{ action: 'heals', args: ['fix.judge', 'antigravity', 'gem-fast', 'medium'], repo: 'sample' }]);

  // Other… custom model name on codex (fix.second) and Default reset (check.first).
  w.posts.splice(0);
  const rs = () => rowOf(w, 'heals-fix-second');
  TA.pick(act(rs(), 'heals-fix-second-cli'), 'codex');
  await settle();
  TA.pick(act(rs(), 'heals-fix-second-model'), '*other');
  await settle();
  TA.type(act(rs(), 'heals-fix-second-model-other'), 'gpt-custom-9');
  act(rs(), 'heals-fix-second-save').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{ action: 'heals', args: ['fix.second', 'codex', 'gpt-custom-9'], repo: 'sample' }]);

  w.posts.splice(0);
  const r1 = () => rowOf(w, 'heals-check-first');
  TA.pick(act(r1(), 'heals-check-first-cli'), '');
  await settle();
  assert.equal(controlPosts(w).length, 0, 'no POST before Save when clearing to Default');
  act(r1(), 'heals-check-first-save').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{ action: 'heals', args: ['check.first', 'default'], repo: 'sample' }]);
});

// Bug it catches: Cancel posted to the host or left the draft CLI selected instead of restoring the in-force selects.
test('Rules Self-heals row: Cancel discards the draft and restores in-force selects without posting', async () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = clone(HEALS);
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  w.posts.splice(0);
  const r1 = () => rowOf(w, 'heals-check-first');
  TA.pick(act(r1(), 'heals-check-first-cli'), 'claude');
  await settle();
  assert.equal(act(r1(), 'heals-check-first-cancel').hidden, false);
  act(r1(), 'heals-check-first-cancel').click();
  await settle();
  assert.equal(controlPosts(w).length, 0, 'Cancel sends no POST');
  assert.equal(act(r1(), 'heals-check-first-cli').value, 'codex');
  assert.equal(act(r1(), 'heals-check-first-model').value, 'gpt-6-astra');
  assert.equal(act(r1(), 'heals-check-first-effort').value, 'high');
  assert.equal(act(r1(), 'heals-check-first-save').hidden, true);
  assert.equal(act(r1(), 'heals-check-first-cancel').hidden, true);
});

// Bug it catches: Undo sent no `undoes` check or dropped the prior CLI/model/effort (or `default` when previously unset).
test('Rules Self-heals row: Undo sends the previous step setting with undoes and restores prior values', async () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = { check: { first: { cli: 'codex', model: 'gpt-6-astra', effort: 'high' } } };
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  w.posts.splice(0);

  // Changing an explicit-cli step and clicking Undo restores [step, cli, model, effort] with undoes.
  const r1 = () => rowOf(w, 'heals-check-first');
  TA.pick(act(r1(), 'heals-check-first-cli'), 'claude');
  await settle();
  TA.pick(act(r1(), 'heals-check-first-model'), 'claude-haiku-5-5');
  await settle();
  act(r1(), 'heals-check-first-save').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{ action: 'heals', args: ['check.first', 'claude', 'claude-haiku-5-5'], repo: 'sample' }]);
  w.posts.splice(0);
  act(rulesP(w).querySelector('.rules-last'), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{
    action: 'heals',
    args: ['check.first', 'codex', 'gpt-6-astra', 'high'],
    repo: 'sample',
    undoes: [['heals', ['check.first', 'claude', 'claude-haiku-5-5']]],
  }]);
  assert.equal(act(r1(), 'heals-check-first-cli').value, 'codex');
  assert.equal(act(r1(), 'heals-check-first-model').value, 'gpt-6-astra');
  assert.equal(act(r1(), 'heals-check-first-effort').value, 'high');

  // Changing a previously unset step and clicking Undo sends [step, 'default'] with undoes.
  w.posts.splice(0);
  const r2 = () => rowOf(w, 'heals-check-second');
  TA.pick(act(r2(), 'heals-check-second-cli'), 'codex');
  await settle();
  TA.pick(act(r2(), 'heals-check-second-model'), 'gpt-6.1-sol');
  await settle();
  act(r2(), 'heals-check-second-save').click();
  await settle(); await settle();
  w.posts.splice(0);
  act(rulesP(w).querySelector('.rules-last'), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{
    action: 'heals',
    args: ['check.second', 'default'],
    repo: 'sample',
    undoes: [['heals', ['check.second', 'codex', 'gpt-6.1-sol']]],
  }]);
  assert.equal(act(r2(), 'heals-check-second-cli').value, '');
});

// Bug it catches: a saved CLI no longer installed on the host lacked a cannot start chip, or absent modelSettings collapsed
// the five rows back into one message.
test('Rules Self-heals rows: uninstalled CLI shows cannot start chip, and absent modelSettings renders five fallback rows', () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = { check: { second: { cli: 'gonecli', model: 'm-1', effort: null } } };
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  assert.match(rowOf(w, 'heals-check-second').textContent, /cannot start: gonecli is not installed/);

  const d2 = full();
  delete d2.panels.rules.data.modelSettings;
  next(w, d2);
  for (const k of ROW_KEYS) {
    assert.match(rowOf(w, k).textContent, /The build machine names no models yet\./, `${k} shows fallback text`);
  }
});

// Bug it catches (#3098): the Rules parts keep the setup overlay's ctx (parts/app-feed.js drawOverlays) until the next
// snapshot, and that ctx had no modelName, so a Board opened on the Belt tab threw "modelName is not a function" in the
// Self-heals row when the reader went to Rules. The snapshot sets no Self-heals model.
test('Rules opened from the Belt tab, with no Self-heals model set, draws its rules and the five Self-heals rows', () => {
  const d = full();
  delete d.panels.rules.data.healsModels;
  delete d.panels.rules.data.control.heals;
  const w = v2();
  deliver(w, d);
  shown(w, 'rules');
  assert.equal(rulesP(w).querySelector('.state-error'), null, `Rules draws no error block: ${rulesP(w).textContent.slice(0, 200)}`);
  assert.equal(groupOf(w).querySelectorAll('.rules-row').length, 5, 'the card draws the five step rows');
  assert.ok(rulesP(w).querySelectorAll('.rules-tog').length > 0, 'Rules draws its rules\' toggles');
});

// Bug it catches: healsRole() passed an empty cli for unset steps, so a fix step whose pack default runs on Antigravity
// or OpenCode showed Default effort (medium) and Effort medium even though healsmodel() runs it with no effort.
test('Rules Self-heals row: unset step with an Antigravity or OpenCode default shows no seeded medium effort', () => {
  const d = full();
  Object.assign(d.panels.rules.data, { healsModels: { ...DEFAULTS, 'fix.fixer': 'gemini-2.5-pro', 'fix.second': 'opencode:openrouter/vendor/m-0' } });
  d.panels.rules.data.control.heals = {};
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  for (const k of ['heals-fix-fixer', 'heals-fix-second']) {
    assert.equal(act(rowOf(w, k), `${k}-effort`).options[0].textContent, 'Default effort', `${k} shows no seeded medium effort`);
    assert.match(rowOf(w, k).querySelector('.rules-in-force').textContent, /Effortnot set/, `${k} In force shows not set`);
  }
  assert.equal(act(rowOf(w, 'heals-check-first'), 'heals-check-first-effort').options[0].textContent, 'Default effort (medium)', 'claude default keeps seeded medium effort');
});

// Chain test: runs the real `conveyor.sh control heals` command instead of writing a literal control.heals record.
// Bug it catches: if `control heals` saved the step in a shape the Rules panel or healsOf() could not read, this fails.
test('Chain: conveyor.sh control heals check.second opencode openrouter/deepseek/deepseek-v4.1-flash-1017 high renders in Rules and healsOf()', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'heals-chain-'));
  try {
    const r = runEngine(HEALS_CHAIN, dir, [], { timeout: 60000 });
    assert.equal(r.status, 0, `control heals failed: ${r.stderr || r.stdout}`);
    const saved = JSON.parse(r.stdout);
    const d = full();
    Object.assign(d.panels.rules.data, { healsModels: DEFAULTS, control: saved });
    for (const seat of ['builder', 'reviewer']) {
      d.panels.rules.data.modelSettings[seat].clis.opencode = { models: MANY_OC, efforts: ['low', 'medium', 'high'] };
    }
    const w = v2({ query: '?tab=rules&group=models' });
    deliver(w, d);
    const r2 = rowOf(w, 'heals-check-second');
    assert.equal(act(r2, 'heals-check-second-cli').value, 'opencode');
    assert.equal(act(r2, 'heals-check-second-model-find').value, 'openrouter/deepseek/deepseek-v4.1-flash-1017');
    assert.equal(act(r2, 'heals-check-second-effort').value, 'high');
    const seats = w.DASH_APP.use('seat-menus');
    assert.deepEqual({ ...seats.healsOf(saved.heals, DEFAULTS, 'check.second') },
      { cli: 'opencode', model: 'opencode:openrouter/deepseek/deepseek-v4.1-flash-1017', effort: 'high', set: true });
    assert.equal(seats.healsAtDefault(saved.heals, DEFAULTS, 'check'), false);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  }
});

// Bug it catches: Fix comments still says Haiku with another fixer chosen, or a check or a fix run with a step off its
// default (including an unlisted OpenCode model with explicit cli) asks at the default price before any run on it is done.
test('Self-heals: Fix comments names the chosen fixer, and CLI-explicit unlisted OpenCode models read accurately in Rules and Self-heals', async () => {
  const ocHeals = {
    check: { second: { cli: 'opencode', model: 'openrouter/deepseek/deepseek-v4.1-flash-1017', effort: 'high' } },
    fix: { fixer: { cli: 'opencode', model: 'openrouter/vendor/custom-fixer', effort: null } },
  };
  const d = full(), at = new Date(T0 - 86400000).toISOString();
  Object.assign(d.panels.rules.data, { healsModels: DEFAULTS });
  d.panels.rules.data.control.heals = ocHeals;
  for (const seat of ['builder', 'reviewer']) {
    d.panels.rules.data.modelSettings[seat].clis.opencode = { models: MANY_OC, efforts: ['low', 'medium', 'high'] };
  }
  d.panels.declined.data.heals = [{ repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [], check: null, fix: null,
    fixable: { ids: ['h1'], estimate: 0.1 }, stepModels: DEFAULTS, settings: ocHeals, docs: { areas: [], entries: [] }, dropped: [],
    entries: [{ repo: 'sample', id: 'h1', area: 'area:board', effect: 'cleanup', why: 'w', time: at, finding: '[P3] src/a.js:4 the comment says x' }] }];
  const w = v2({ query: '?tab=rules&group=models' });
  deliver(w, d);
  // A saved opencode step with effort: null shows Default effort and In force Effort not set (matching healsmodel()).
  const rf = rowOf(w, 'heals-fix-fixer');
  assert.equal(act(rf, 'heals-fix-fixer-effort').options[0].textContent, 'Default effort');
  assert.match(rf.querySelector('.rules-in-force').textContent, /Effortnot set/);
  // healsOf() normalizes explicit opencode cli models with opencode:.
  const seats = w.DASH_APP.use('seat-menus');
  assert.deepEqual({ ...seats.healsOf(ocHeals, DEFAULTS, 'check.second') },
    { cli: 'opencode', model: 'opencode:openrouter/deepseek/deepseek-v4.1-flash-1017', effort: 'high', set: true });
  assert.equal(seats.healsAtDefault(ocHeals, DEFAULTS, 'check'), false);

  // Switch to Self-heals tab and verify Fix comments label and both run estimates.
  const w2 = v2({ query: '?tab=selfheals&view=tools' });
  deliver(w2, d);
  const fix = () => w2.document.querySelector('.sh-fixrun-btn'), chk = () => w2.document.querySelector('.sh-check-btn');
  assert.equal(fix().textContent, 'Run comment fix with opencode:openrouter/vendor/custom-fixer');
  chk().click();
  await settle();
  assert.equal(chk().textContent, 'Click again to check 1 entry (no estimate for this model)');
  fix().click();
  await settle();
  assert.equal(fix().textContent, 'Click again to fix 1 comment entry (no estimate for this model)');
});

// Bug it catches (#4680): Code Audits lacked the inline Models picker defaulting to Tests model, dropped colon-containing
// or OpenCode default effort specs, failed to save/reset via control-audits, omitted --model/--fallback args on run, or
// rendered a clean "No open findings" state while unjudged candidates remained.
test('Code Audits: Models drawer defaults to Tests model, supports OpenCode default + colon specs, saves/resets via control-audits, sends fallback args, and surfaces Unjudged honestly', async () => {
  const mkAuditSnap = (unjudged = [], auditsCfg = {}) => {
    const d = full();
    d.panels.declined.data.heals = [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      check: null, fix: null, fixable: null, stepModels: DEFAULTS, settings: null, docs: { areas: [], entries: [] }, dropped: [],
      clis: {
        claude: { models: ['claude-opus-5-6'], efforts: ['low', 'medium', 'high'] },
        codex: { models: ['gpt-6.1-sol'], efforts: ['low', 'medium', 'high'] },
        opencode: { models: ['ollama/qwen3-coder'], efforts: ['default', 'low', 'medium', 'high'] },
      },
      models: { claude: ['claude-opus-5-6'], codex: ['gpt-6.1-sol'], opencode: ['ollama/qwen3-coder'] },
      testsSeat: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' },
      audits: auditsCfg,
      ssot: {
        run: { id: '123456abcdef', state: 'done', start: new Date(T0 - 60000).toISOString(), end: new Date(T0 - 1000).toISOString(), commit: 'a'.repeat(40), watermarkHeld: unjudged.length > 0 },
        coverage: { scannedFiles: 15, skipped: {}, candidateGroupsTotal: 15, includedGroups: 15, expectedPairs: 15, reviewedPairs: 15 - unjudged.length, remainingPairs: unjudged.length, truncated: false, truncationReason: null },
        open: [], dismissed: [], filed: [],
        unjudged, watermarkHeld: unjudged.length > 0, expectedPairs: 15, decidedPairs: 15 - unjudged.length,
      },
      fallbacks: { run: null, coverage: null, open: [], dismissed: [], filed: [], unjudged: [], watermarkHeld: false, expectedPairs: null, decidedPairs: null },
      guards: { run: null, coverage: null, open: [], dismissed: [], filed: [], unjudged: [], watermarkHeld: false, expectedPairs: null, decidedPairs: null },
      entries: [],
    }];
    return d;
  };

  // Every Code Audit pill renders the compact Models toggle defaulting to "Tests model".
  const w = v2({ query: '?tab=selfheals&view=audits&audit=ssot' });
  deliver(w, mkAuditSnap());
  w.posts.splice(0);
  for (const [key, pfx] of [['ssot', 'ssot'], ['fallbacks', 'fallback'], ['guards', 'guard']]) {
    w.document.querySelector(`.sh-audits-hub [data-audit="${key}"]`).click();
    await settle();
    const tgl = w.document.querySelector(`[data-act="${pfx}-models-toggle"]`);
    assert.ok(tgl, `${key} renders Models toggle`);
    assert.match(tgl.textContent, /Tests model/, `${key} defaults to Tests model`);
    assert.equal(tgl.getAttribute('aria-expanded'), 'false');
  }

  // Open SSOT drawer without posting, add 2 fallbacks (including colon-containing OpenCode default effort), save default, run audit, then reset.
  w.document.querySelector('.sh-audits-hub [data-audit="ssot"]').click();
  await settle();
  w.document.querySelector('[data-act="ssot-models-toggle"]').click();
  await settle();
  assert.equal(controlPosts(w).length, 0, 'opening Models drawer sends no POST');
  w.document.querySelector('[data-act="ssot-models-add"]').click();
  await settle();
  w.document.querySelector('[data-act="ssot-models-add"]').click();
  await settle();
  const rows = [...w.document.querySelectorAll('.mp-drawer .mp-row')];
  assert.equal(rows.length, 3, 'Primary + 2 fallbacks rendered');
  assert.equal(w.document.querySelector('[data-act="ssot-models-add"]').disabled, true, 'add fallback disabled at 2 fallbacks');
  // Set Fallback 2 to OpenCode custom colon-containing model with `default` effort.
  TA.pick(rows[2].querySelector('[data-act="ssot-models-cli"]'), 'opencode');
  await settle();
  const r2 = w.document.querySelectorAll('.mp-drawer .mp-row')[2];
  TA.pick(r2.querySelector('[data-act="ssot-models-model"]'), '*other');
  await settle();
  const r2b = w.document.querySelectorAll('.mp-drawer .mp-row')[2];
  TA.type(r2b.querySelector('[data-act="ssot-models-model"]'), 'ollama/deepseek-r1:32b');
  TA.pick(r2b.querySelector('[data-act="ssot-models-effort"]'), 'default');
  assert.equal(r2b.querySelector('[data-act="ssot-models-effort"]').value, 'default');
  // Save as default -> POST control-audits with primary + 2 fallbacks.
  w.document.querySelector('[data-act="ssot-models-save"]').click();
  await settle(); await settle();
  const savePost = controlPosts(w).find((p) => p.action === 'control-audits');
  assert.deepEqual(savePost, {
    action: 'control-audits',
    repo: 'sample',
    args: [
      'ssot',
      '--model', 'claude:claude-opus-5-6:medium',
      '--fallback', 'codex:gpt-6.1-sol:medium',
      '--fallback', 'opencode:ollama/deepseek-r1:32b:default',
    ],
  });

  // Reset via Use Tests model -> POST control-audits ssot --reset.
  w.posts.splice(0);
  w.document.querySelector('[data-act="ssot-models-reset"]').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w), [{ action: 'control-audits', repo: 'sample', args: ['ssot', '--reset'] }]);

  // Re-add one OpenCode colon fallback (unsaved override) and confirm Run audit sends --model and --fallback.
  w.posts.splice(0);
  w.document.querySelector('[data-act="ssot-models-add"]').click();
  await settle();
  const fb = w.document.querySelectorAll('.mp-drawer .mp-row')[1];
  TA.pick(fb.querySelector('[data-act="ssot-models-cli"]'), 'opencode');
  await settle();
  const runBtn = w.document.querySelector('[data-act="ssot-run"]');
  runBtn.click();
  await settle();
  runBtn.click();
  await settle(); await settle();
  const runPost = controlPosts(w).find((p) => p.action === 'ssot-audit');
  assert.deepEqual(runPost, {
    action: 'ssot-audit',
    repo: 'sample',
    args: ['--model', 'claude:claude-opus-5-6:medium', '--fallback', 'opencode:ollama/qwen3-coder:default'],
  });

  // A mixed failure must never claim a clean scan or turn a retry into a broad start.
  const uItems = [{
    pairId: 'duplicate-helper:0123456789abcdef',
    detector: 'duplicate-helper',
    location: 'ops/remote_exec.py:74',
    cause: 'refused',
    refusedBy: 'claude:claude-opus-5-6:medium',
    tried: ['claude:claude-opus-5-6:medium'],
  }];
  const w2 = v2({ query: '?tab=selfheals&view=audits&audit=ssot' });
  const retryData = mkAuditSnap([...uItems, {
    pairId: 'wrapper-bypass:0123456789abcdef',
    endpoints: ['conveyor/guards/lib/board-open.sh:12 | open_board', 'conveyor/lib/setup.sh:44 | init_board'],
    reason: 'CANONICAL and COPY must match both mapped endpoints',
    cause: 'invalid_output',
  }]);
  const retryHost = retryData.panels.declined.data.heals[0];
  retryHost.ssot.open = [{
    pairId: 'diverged-contract:05af0876cecf046b', condition: 'Diverged', kind: 'Fact', summary: 'ARM_MS mismatch',
    scanId: '111111111111', cardN: 1,
    needsRereview: true, rereviewReason: 'Cited pair matches `diverged-contract:9018372a8b9ab007`, not `diverged-contract:05af0876cecf046b`; re-review required.',
  }];
  retryHost.models.codex.push('another-model');
  retryHost.clis.codex.models = retryHost.models.codex;
  w2.DASH_APP.update.setMe({ role: 'admin' });
  const audit = retryHost.ssot;
  Object.assign(audit.run, { state: 'failed', canContinue: true, model: 'original' });
  Object.assign(audit.coverage, { handledGroups: 0, reviewedGroups: 13, remainingGroups: 2 });
  for (const width of [1280, 660, 390]) {
    resizeTo(w2, width, 800);
    if (width === 1280) {
      deliver(w2, retryData);
      const folded = w2.document.querySelector('.sh-unjudged');
      assert.equal(folded.querySelector('[data-act="ssot-unjudged-toggle"]').getAttribute('aria-expanded'), 'false', 'starts collapsed beside verified findings');
      assert.equal(folded.querySelectorAll('.mp-row').length, 0, 'hides picker while collapsed');
      assert.equal(folded.querySelectorAll('.sh-unjudged-item').length, 0, 'hides candidate rows while collapsed');
      assert.match(folded.textContent, /Retry selected uses .* \(alternate\) for selected IDs\. Continue uses original for remaining work\./);
      folded.querySelector('[data-act="ssot-unjudged-toggle"]').click();
    } else next(w2, clone(retryData));
    const box = w2.document.querySelector('.sh-unjudged');
    assert.equal(box.querySelector('[data-act="ssot-unjudged-toggle"]').getAttribute('aria-expanded'), 'true', `stays expanded at ${width}`);
    assert.equal(box.querySelectorAll('.mp-row').length, 1, `one picker at ${width}`);
    assert.match(w2.document.querySelector('.audit-coverage').textContent, /Reviewed 13 of 15 pairs/);
    assert.doesNotMatch(box.textContent, /13 of 15 reviewed/, 'retry panel does not repeat summary progress');
    assert.match(box.textContent, /invalid output/);
    assert.match(box.textContent, /board-open\.sh:12 \| open_board ↔ conveyor\/lib\/setup\.sh:44 \| init_board/);
    assert.match(box.textContent, /CANONICAL and COPY must match both mapped endpoints/);
    assert.match(box.textContent, /refused/);
    assert.doesNotMatch(box.textContent, /model refused/i);
  }
  assert.match(w2.document.querySelector('.sh-ssot-row').textContent, /Needs re-review/);
  assert.match(w2.document.querySelector('.sh-ssot-row').textContent, /re-review required/);
  w2.document.querySelector('.sh-ssot-row [data-act="ssot-open"]').click();
  assert.equal(w2.document.querySelector('.sh-ssot-row [data-act="ssot-file-held"]').disabled, true);
  assert.equal(w2.document.querySelector('.sh-ssot-row [data-act="ssot-file-queue"]').disabled, true);
  assert.match(w2.document.querySelector('.sh-ssot-row .sh-ssot-editor').textContent, /Re-review required before filing/);
  // E19: displaced legacy dismissal keeps Restore visible and sends --legacy without hiding active row of the same pairId.
  const legPid = 'diverged-contract:05af0876cecf046b';
  retryHost.ssot.dismissed = [
    { pairId: legPid, condition: 'Diverged', summary: 'Legacy dismissed', legacy: true, needsRereview: true, canonical: { path: 'src/b.py', line: 1, symbol: 'RETRY_WINDOW' }, copy: { path: 'src/c.py', line: 1, symbol: 'RETRY_WINDOW' } },
    { pairId: legPid, condition: 'Diverged', summary: 'Active dismissed', canonical: { path: 'src/a.py', line: 1, symbol: 'RETRY_WINDOW' }, copy: { path: 'src/b.py', line: 1, symbol: 'RETRY_WINDOW' } },
  ];
  next(w2, clone(retryData));
  w2.document.querySelector('.sh-pane-ssot .vfy-tabs button:last-child').click();
  const legRow = w2.document.querySelector(`[data-fold="dismissed"] [data-key="dis:sample:legacy:${legPid}"]`);
  const actRow = w2.document.querySelector(`[data-fold="dismissed"] [data-key="dis:sample:${legPid}"]`);
  assert.ok(legRow && actRow, 'renders both legacy and active dismissed rows');
  w2.posts.splice(0);
  w2.reply = { ok: true, status: 200, text: async () => `Finding ${legPid}: restored` };
  legRow.querySelector('[data-act="ssot-restore"]').click();
  await settle(); await settle();
  assert.deepEqual(controlPosts(w2).map((p) => [p.action, p.args]), [['ssot-restore', [legPid, '--legacy']]]);
  assert.ok(w2.document.querySelector(`[data-fold="dismissed"] [data-key="dis:sample:${legPid}"]`), 'legacy restore keeps active dismissed row');
  w2.posts.splice(0);
  w2.document.querySelector('.sh-pane-ssot .vfy-kpi').click();
  audit.open = [];
  const barButton = label => [...w2.document.querySelectorAll('.sh-unjudged button')].find(b => b.textContent === label);
  assert.equal(barButton('Retry selected').disabled, true);
  barButton('Select all visible').click();
  assert.equal(w2.document.querySelectorAll('.sh-unjudged input:checked').length, 2);
  barButton('Retry selected').click();
  assert.match(w2.document.querySelector('.sh-unjudged .sh-audit-confirm').textContent, /Retry 2 at a{12}.*cost money/);
  barButton('Clear').click();
  assert.equal(barButton('Retry selected').disabled, true);
  barButton('Select all visible').click();
  w2.reply = { ok: true, status: 200, text: async () => 'abcdef123456' };
  barButton('Retry selected').click();
  barButton('Retry selected').click();
  await settle();
  assert.deepEqual(controlPosts(w2).map(post => post.args.slice(4)), [audit.unjudged.map(u => u.pairId)]);
  audit.run = { ...audit.run, id: 'abcdef123456' };
  next(w2, clone(retryData));
  assert.equal(w2.document.querySelector('.sh-unjudged [data-act="ssot-unjudged-toggle"]').getAttribute('aria-expanded'), 'false', 'new run resets fold beside dismissed results');
  w2.document.querySelector('.sh-unjudged [data-act="ssot-unjudged-toggle"]').click();
  assert.equal(w2.document.querySelectorAll('.sh-unjudged input:checked').length, 0, 'new run clears selection');
  w2.document.querySelectorAll('[data-act="ssot-unjudged-dismiss"]')[1].click();
  const banner = w2.document.querySelector('.sh-unjudged');
  assert.ok(banner, 'renders amber Unjudged banner');
  assert.match(banner.textContent, /Review incomplete · 1 unjudged/, 'Dismiss hides the dismissed unjudged item');
  assert.match(w2.document.querySelector('.audit-coverage').textContent, /Reviewed 13 of 15 pairs/, 'Dismiss does not count as a decision');
  assert.doesNotMatch(banner.textContent, /13 of 15 reviewed/);
  assert.match(banner.textContent, /Watermark held/);
  assert.match(banner.textContent, /ops\/remote_exec\.py:74/);
  assert.match(banner.textContent, /duplicate-helper/);
  const emptyMsg = w2.document.querySelector('.sh-ssot [data-key="empty"]');
  assert.ok(emptyMsg, 'empty state box rendered');
  assert.match(emptyMsg.textContent, /unjudged/i, 'never shows clean empty state without unjudged count');
  assert.doesNotMatch(emptyMsg.textContent, /^No open .* findings\./, 'must not claim clean no open findings');
  // The one-row path also binds the override to the current run and pair.
  w2.posts.splice(0);
  banner.querySelector('input[type=checkbox]').click();
  const retry = act(banner, 'ssot-unjudged-retry');
  // Changing an option and changing it back must not revive a paid confirmation.
  for (const field of ['model', 'effort']) {
    const select = act(banner, `ssot-retry-models-${field}`);
    const original = select.value;
    retry.click();
    assert.equal(retry.getAttribute('aria-pressed'), 'true');
    select.value = [...select.options].find(o => o.value !== original).value;
    select.dispatchEvent(new w2.Event('change', { bubbles: true }));
    assert.equal(banner.querySelector('.sh-audit-confirm').hidden, true, field);
    assert.equal(retry.getAttribute('aria-pressed'), 'false', field);
    select.value = original;
    select.dispatchEvent(new w2.Event('change', { bubbles: true }));
  }
  // Changing CLI replaces the retry draft. Both the kept effort field and button must use it.
  const retryCli = act(banner, 'ssot-retry-models-cli');
  retryCli.value = 'opencode';
  retryCli.dispatchEvent(new w2.Event('change', { bubbles: true }));
  const retryEffort = act(banner, 'ssot-retry-models-effort');
  retryEffort.value = 'high';
  retryEffort.dispatchEvent(new w2.Event('change', { bubbles: true }));
  retry.click();
  assert.match(banner.querySelector('.sh-audit-confirm').textContent, /opencode:ollama\/qwen3-coder:high/);
  assert.equal(controlPosts(w2).length, 0, 'Retry with model also needs confirmation before spending');
  w2.document.querySelector('[data-act="ssot-unjudged-retry"]').click();
  await settle(); await settle();
  const retryPost = controlPosts(w2).find((p) => p.action === 'ssot-audit');
  assert.deepEqual(retryPost.args, ['--retry', audit.run.id, '--model', 'opencode:ollama/qwen3-coder:high', uItems[0].pairId]);
  assert.equal(barButton('Retry selected').disabled, true);
  retry.click();
  assert.equal(controlPosts(w2).length, 1, 'busy retry cannot submit twice');

  // E4: control.audits.default is displayed when scanner key is absent, and newer snapshots clear savedOverrides.
  const dDef = mkAuditSnap();
  dDef.panels.declined.data.heals[0].audits = {
    default: { model: { cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium' }, fallbacks: [] },
  };
  const w3 = v2({ query: '?tab=selfheals&view=audits&audit=ssot' });
  deliver(w3, dDef);
  assert.match(w3.document.querySelector('[data-act="ssot-models-toggle"]').textContent, /gpt-6\.1-sol/,
    'E4: falls back to control.audits.default when scanner key is absent');
  w3.document.querySelector('[data-act="ssot-models-toggle"]').click();
  await settle();
  w3.document.querySelector('[data-act="ssot-models-save"]').click();
  await settle(); await settle();
  const dNew = mkAuditSnap();
  dNew.panels.declined.data.heals[0].audits = {
    ssot: { model: { cli: 'opencode', model: 'ollama/qwen3-coder', effort: 'default' }, fallbacks: [] },
  };
  next(w3, dNew);
  assert.match(w3.document.querySelector('[data-act="ssot-models-toggle"]').textContent, /qwen3-coder/,
    'E4: later snapshot with updated audits supersedes savedOverrides');

  // E5: All-projects view with open == 0 and unjudged > 0 never shows a clean "No open findings." message.
  const dAll = mkAuditSnap(uItems);
  const proj2 = structuredClone(dAll.panels.declined.data.heals[0]);
  proj2.repo = 'other';
  proj2.ssot.unjudged = [];
  dAll.panels.declined.data.heals.push(proj2);
  const w4 = v2({ query: '?tab=selfheals&view=audits&audit=ssot&project=all' });
  deliver(w4, dAll);
  const allText = w4.document.querySelector('.sh-ssot').textContent;
  assert.match(allText, /Review incomplete: 1 unjudged/, 'E5: All-projects warns about unjudged count when open == 0');
  assert.doesNotMatch(allText, /No open findings\./, 'E5: All-projects must not claim clean no open findings');
  assert.match(w4.document.querySelector('.sh-ssot-group[data-repo="sample"]').textContent, /1 unjudged/,
    'E5: project header shows unjudged chip');
  assert.match(w4.document.querySelector('.sh-ssot-group[data-repo="sample"]').textContent, /Watermark held/,
    'E5: project header shows Watermark held chip');

  // E6: Commit patterns keeps the model <select> dropdown when the Tests seat uses an unlisted model on a CLI with catalog models.
  const dPat = mkAuditSnap([]);
  dPat.panels.declined.data.heals[0].clis = { claude: { models: ['claude-opus-5-6'], efforts: ['low', 'medium', 'high'] } };
  dPat.panels.declined.data.heals[0].models = { claude: ['claude-opus-5-6'] };
  dPat.panels.declined.data.heals[0].testsSeat = { cli: 'claude', model: 'claude-custom', effort: 'medium' };
  dPat.panels.declined.data.heals[0].patternScan = { running: null, latest: null, patterns: [], tracked: [] };
  const w5 = v2({ query: '?tab=selfheals&view=audits&audit=patterns&project=sample' });
  deliver(w5, dPat);
  const patModel = w5.document.querySelector('[data-act="pattern-model"]');
  assert.ok(patModel && patModel.tagName === 'SELECT', 'E6: Commit patterns keeps model dropdown for unlisted seat model');
  assert.deepEqual([...patModel.options].map((o) => o.value), ['claude-custom', 'claude-opus-5-6']);

  // E7 (#4966): incompatible revision hides retry controls, shows actionable reason, and accounts for all 415 pairs.
  const d415 = mkAuditSnap([{
    pairId: 'swallowed-error:0000000000000001',
    location: 'src/a.py:10 | read_cfg',
    detector: 'swallowed-error',
    cause: 'invalid_output',
    reason: 'Missing SITE QUOTE',
  }]);
  const a415 = d415.panels.declined.data.heals[0].ssot;
  Object.assign(a415.run, {
    id: '19bf9ffee313', state: 'timed out', canContinue: false,
    checkpointReason: 'The current revision differs from the saved revision.',
    batch: 6, batches: 11, findingCount: 18, watermarkHeld: true,
  });
  Object.assign(a415.coverage, {
    candidateGroupsTotal: 415, handledGroups: 0, includedGroups: 415,
    reviewedGroups: 199, remainingGroups: 216,
    submittedPairs: 240, reviewedPairs: 199, remainingPairs: 216,
    truncated: false, truncationReason: null,
  });
  a415.expectedPairs = 415;
  a415.decidedPairs = 199;
  a415.watermarkHeld = true;
  const w6 = v2({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' });
  w6.DASH_APP.update.setMe({ role: 'admin' });
  deliver(w6, d415);
  const covBox = w6.document.querySelector('.audit-coverage');
  const unjBox = w6.document.querySelector('.sh-unjudged');
  assert.match(covBox.textContent, /Reviewed 199 of 415 pairs/);
  assert.match(covBox.textContent, /1 invalid output\./);
  assert.match(covBox.textContent, /40 interrupted\./);
  assert.match(covBox.textContent, /175 never submitted\./);
  assert.match(covBox.textContent, /Invalid outputs1.*Interrupted40.*Never submitted175/);
  assert.equal(w6.document.querySelector('[data-act="audit-continue"]'), null, 'hides Continue on changed revision');
  assert.equal(unjBox.querySelector('[data-act="ssot-unjudged-retry"]'), null, 'hides Retry selected on changed revision');
  assert.equal(unjBox.querySelector('.mp-row'), null, 'hides retry model picker on changed revision');
  assert.equal(unjBox.querySelector('input[type="checkbox"]'), null, 'hides retry checkboxes on changed revision');
  assert.match(unjBox.textContent, /1 invalid · 40 interrupted · 175 never submitted/);
  assert.match(unjBox.textContent, /revision differs from the saved revision/i);
  assert.match(unjBox.textContent, /cannot be credited to the new revision/i);
  assert.equal(w6.document.querySelector('.sh-ssot-meta .chip-ok'), null, 'keeps coverage incomplete');

  // E4 (#4966): dismissing the invalid row hides it from the retry list without altering the recorded breakdown.
  unjBox.querySelector('[data-act="ssot-unjudged-dismiss"]').click();
  await settle();
  const covAfter = w6.document.querySelector('.audit-coverage');
  assert.equal(w6.document.querySelector('.sh-unjudged'), null, 'hides dismissed invalid row');
  assert.match(covAfter.textContent, /1 invalid output\./);
  assert.match(covAfter.textContent, /40 interrupted\./);
  assert.match(covAfter.textContent, /175 never submitted\./);
  assert.match(covAfter.textContent, /Invalid outputs1.*Interrupted40.*Never submitted175/);
});

test('Code Audits #4970: compact unjudged fold keeps findings reachable, preserves state across refresh, and points to filed results', async () => {
  const mkSnap = (unjudged, open, filed = [], runPatch = {}) => {
    const d = full();
    d.panels.declined.data.heals = [{
      repo: 'sample', repoUrl: 'https://github.com/example/sample', sorted: null, days: 30, areas: [],
      check: null, fix: null, fixable: null, stepModels: DEFAULTS, settings: null, docs: { areas: [], entries: [] }, dropped: [],
      testsSeat: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' },
      entries: [],
      clis: {
        claude: { models: ['claude-opus-5-6'], efforts: ['medium', 'high'] },
        codex: { models: ['gpt-6.1-sol', 'gpt-6.1-alt'], efforts: ['low', 'medium', 'high'] },
      },
      models: { claude: ['claude-opus-5-6'], codex: ['gpt-6.1-sol', 'gpt-6.1-alt'] },
      audits: { ssot: { model: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' }, fallbacks: [] } },
      ssot: {
        run: {
          id: 'c48ff5106106', state: 'failed', canContinue: true, model: 'claude:claude-opus-5-6:medium',
          start: new Date(T0 - 60000).toISOString(), end: new Date(T0 - 1000).toISOString(),
          commit: 'c'.repeat(40), watermarkHeld: unjudged.length > 0, ...runPatch,
        },
        coverage: {
          scannedFiles: 30, skipped: {}, candidateGroupsTotal: 25, handledGroups: 0, includedGroups: 25,
          reviewedGroups: 25 - unjudged.length, remainingGroups: unjudged.length,
          reviewedPairs: 25 - unjudged.length, remainingPairs: unjudged.length,
          submittedPairs: 25, truncated: false, truncationReason: null,
        },
        open, dismissed: [], filed, unjudged, watermarkHeld: unjudged.length > 0,
        expectedPairs: 25, decidedPairs: 25 - unjudged.length,
      },
      fallbacks: {
        run: {
          id: 'fa11back0001', state: 'failed', canContinue: false,
          start: new Date(T0 - 60000).toISOString(), end: new Date(T0 - 1000).toISOString(),
          commit: 'd'.repeat(40), watermarkHeld: true,
        },
        coverage: {
          scannedFiles: 20, skipped: {}, candidateGroupsTotal: 19, handledGroups: 0, includedGroups: 19,
          reviewedGroups: 18, remainingGroups: 1, reviewedPairs: 18, remainingPairs: 1,
          submittedPairs: 19, truncated: false, truncationReason: null,
        },
        open: [], dismissed: [], filed: [], unjudged: [], watermarkHeld: false,
      },
    }];
    return d;
  };
  const twentyUnjudged = Array.from({ length: 20 }, (_, i) => ({
    pairId: `duplicate-helper:${String(i).padStart(16, '0')}`,
    endpoints: [`src/a${i}.js:${i + 1} | fnA${i}`, `src/b${i}.js:${i + 1} | fnB${i}`],
    detector: 'duplicate-helper',
    cause: 'refused',
    refusedBy: 'claude:claude-opus-5-6:medium',
    reason: 'declined pair',
  }));
  const fiveOpen = Array.from({ length: 5 }, (_, i) => ({
    pairId: `diverged-contract:${String(i + 100).padStart(16, '0')}`,
    condition: 'Diverged',
    summary: `Open finding ${i}`,
    scanId: 'c48ff5106106',
    cardN: i + 1,
  }));

  // D1 & D2: 20 outstanding + 5 open at 1280, 660, 390.
  const w = v2({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' });
  w.DASH_APP.update.setMe({ role: 'admin' });
  const snap20 = mkSnap(twentyUnjudged, fiveOpen);
  for (const width of [1280, 660, 390]) {
    resizeTo(w, width, 657);
    if (width === 1280) deliver(w, clone(snap20));
    else next(w, clone(snap20));
    const pane = w.document.querySelector('.sh-pane-ssot');
    const tabs = pane.querySelector('.vfy-tabs');
    const unj = pane.querySelector('.sh-unjudged');
    const work = pane.querySelector('.sh-ssot-work');
    assert.ok(tabs.compareDocumentPosition(unj) & 4, `tabs precede unjudged at ${width}`);
    assert.ok(unj.compareDocumentPosition(work) & 4, `unjudged precedes results at ${width}`);
    const toggle = unj.querySelector('[data-act="ssot-unjudged-toggle"]');
    assert.equal(toggle.getAttribute('aria-expanded'), 'false', `collapsed by default at ${width}`);
    assert.equal(unj.querySelector('.sh-unjudged-body').hidden, true, `body hidden at ${width}`);
    assert.equal(unj.querySelectorAll('input[type="checkbox"]').length, 0, `no expanded retry checkboxes at ${width}`);
    assert.equal(unj.querySelectorAll('.sh-unjudged-item').length, 0, `no expanded candidate rows at ${width}`);
    assert.match(unj.textContent, /Review incomplete · 20 unjudged/);
    assert.match(unj.textContent, /Retry selected uses codex:gpt-6\.1-sol:medium \(alternate\) for selected IDs\. Continue uses claude:claude-opus-5-6:medium for remaining work\./);
    assert.equal(work.querySelectorAll('.sh-ssot-row').length, 5, `five open findings reachable at ${width}`);
  }

  // View findings scrolls .sh-ssot-work to start (clear of sticky header via CSS scroll-margin-top: calc(var(--ct-top-h, 64px) + var(--sp-2))).
  let scrolledEl = null, scrolledOpt = null;
  const origScroll = w.Element.prototype.scrollIntoView;
  w.Element.prototype.scrollIntoView = function (opt) { scrolledEl = this; scrolledOpt = opt; };
  try {
    const viewBtn = [...w.document.querySelectorAll('.sh-pane-ssot .vfy-scanbar button')].find(b => b.textContent === 'View findings');
    assert.ok(viewBtn, 'renders View findings button');
    viewBtn.click();
    assert.equal(scrolledEl, w.document.querySelector('.sh-pane-ssot .sh-ssot-work'));
    assert.equal(scrolledOpt?.block, 'start');
  } finally {
    w.Element.prototype.scrollIntoView = origScroll;
  }

  // Explicit toggle exposes all 20 with both endpoints; retry and filing selections stay independent.
  const toggleBtn = w.document.querySelector('[data-act="ssot-unjudged-toggle"]');
  toggleBtn.focus();
  toggleBtn.click();
  assert.equal(toggleBtn.getAttribute('aria-expanded'), 'true');
  assert.equal(w.document.activeElement, toggleBtn, 'toggle keeps focus');
  const unjOpen = w.document.querySelector('.sh-unjudged');
  assert.equal(unjOpen.querySelectorAll('[data-pair]').length, 20, 'exposes all 20 unjudged candidates');
  assert.match(unjOpen.textContent, /src\/a0\.js:1 \| fnA0 ↔ src\/b0\.js:1 \| fnB0/);
  assert.match(unjOpen.textContent, /src\/a19\.js:20 \| fnA19 ↔ src\/b19\.js:20 \| fnB19/);
  w.document.querySelectorAll('.sh-ssot-work .sh-check')[1].click();
  w.document.querySelectorAll('.sh-unjudged [data-pair] input[type="checkbox"]')[0].click();
  w.document.querySelectorAll('.sh-unjudged [data-pair] input[type="checkbox"]')[1].click();
  assert.equal(w.document.querySelectorAll('.sh-ssot-work .sh-ssot-row input:checked').length, 1, 'filing selection stays 1');
  assert.equal(w.document.querySelectorAll('.sh-unjudged [data-pair] input:checked').length, 2, 'retry selection stays 2');
  const modelSel = unjOpen.querySelector('[data-act="ssot-retry-models-model"]');
  modelSel.value = 'gpt-6.1-alt';
  modelSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  w.document.querySelector('[data-act="ssot-unjudged-toggle"]').focus();

  // Refresh for same run preserves toggle, focus, counts, and chosen model.
  next(w, clone(snap20));
  const toggleAfter = w.document.querySelector('[data-act="ssot-unjudged-toggle"]');
  assert.equal(toggleAfter.getAttribute('aria-expanded'), 'true', 'open state survives refresh');
  assert.equal(w.document.activeElement, toggleAfter, 'focus survives refresh');
  assert.equal(w.document.querySelectorAll('.sh-unjudged [data-pair] input:checked').length, 2, 'retry count survives refresh');
  assert.equal(w.document.querySelectorAll('.sh-ssot-work .sh-ssot-row input:checked').length, 1, 'filing count survives refresh');
  assert.equal(w.document.querySelector('[data-act="ssot-retry-models-model"]').value, 'gpt-6.1-alt', 'chosen model survives refresh');
  assert.match(w.document.querySelector('.sh-unjudged-sub').textContent, /Retry selected uses codex:gpt-6\.1-alt:medium for selected IDs/);

  // Switching runs clears stale selection, chosen model, and expanded state.
  next(w, clone(mkSnap(twentyUnjudged, fiveOpen, [], { id: 'abcdef999999' })));
  const toggleNewRun = w.document.querySelector('[data-act="ssot-unjudged-toggle"]');
  assert.equal(toggleNewRun.getAttribute('aria-expanded'), 'false', 'new run resets fold');
  toggleNewRun.click();
  assert.equal(w.document.querySelectorAll('.sh-unjudged [data-pair] input:checked').length, 0, 'new run clears retry selection');
  assert.equal(w.document.querySelector('[data-act="ssot-retry-models-model"]').value, 'gpt-6.1-sol', 'new run resets alternate model');

  // E3: Custom model with an empty name must not read as usable or leave Retry selected enabled.
  const customSel = w.document.querySelector('[data-act="ssot-retry-models-model"]');
  customSel.value = '*other';
  customSel.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.doesNotMatch(w.document.querySelector('.sh-unjudged-sub').textContent, /codex::medium/);
  assert.match(w.document.querySelector('.sh-unjudged-sub').textContent, /Retry selected needs a valid CLI, model name, and effort before starting\./);
  w.document.querySelector('.sh-unjudged [data-pair] input[type="checkbox"]').click();
  assert.equal(w.document.querySelector('[data-act="ssot-unjudged-retry"]').disabled, true, 'empty custom model disables Retry selected');
  const customIn = w.document.querySelector('[data-act="ssot-retry-models-model"]');
  customIn.value = 'gpt-6.1-custom';
  customIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.match(w.document.querySelector('.sh-unjudged-sub').textContent, /Retry selected uses codex:gpt-6\.1-custom:medium for selected IDs\./);
  assert.equal(w.document.querySelector('[data-act="ssot-unjudged-retry"]').disabled, false, 'valid custom model re-enables Retry selected');

  // Non-admin typing a valid custom model must not overwrite adminOnly's disabled state.
  w.DASH_APP.update.setMe({ role: 'member' });
  const memberRetry = () => w.document.querySelector('[data-act="ssot-unjudged-retry"]');
  assert.equal(memberRetry().disabled, true, 'non-admin starts with Retry selected disabled');
  const memberIn = w.document.querySelector('[data-act="ssot-retry-models-model"]');
  memberIn.value = 'gpt-6.1-member';
  memberIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(memberRetry().disabled, true, 'typing a valid custom model keeps Retry selected disabled for a non-admin');
  assert.equal(memberRetry().title, 'Only an admin can do this');
  assert.equal(memberRetry().getAttribute('aria-description'), 'Only an admin can do this');

  // E2: Security audit banner does not promise Continue for remaining work.
  const secSnap = mkSnap([], []);
  secSnap.panels.declined.data.heals[0].security = {
    run: {
      id: '5ec0de000001', state: 'failed', canContinue: true, model: 'claude:claude-opus-5-6:medium',
      start: new Date(T0 - 60000).toISOString(), end: new Date(T0 - 1000).toISOString(),
      commit: 'e'.repeat(40), watermarkHeld: true,
    },
    coverage: {
      scannedFiles: 10, skipped: {}, candidateGroupsTotal: 1, handledGroups: 0, includedGroups: 1,
      reviewedGroups: 0, remainingGroups: 1, reviewedPairs: 0, remainingPairs: 1,
      submittedPairs: 1, truncated: false, truncationReason: null,
    },
    open: [], dismissed: [], filed: [],
    unjudged: [{ pairId: 'untrusted-path:0000000000000001', cause: 'refused', refusedBy: 'claude:claude-opus-5-6:medium', endpoints: ['src/sec.js:10'] }],
    watermarkHeld: true, expectedPairs: 1, decidedPairs: 0,
  };
  const wSec = v2({ query: '?tab=selfheals&view=audits&audit=security&project=sample' });
  wSec.DASH_APP.update.setMe({ role: 'admin' });
  deliver(wSec, secSnap);
  const secSub = wSec.document.querySelector('.sh-pane-security .sh-unjudged-sub').textContent;
  assert.doesNotMatch(secSub, /Continue uses/);
  assert.match(secSub, /Security supports retrying selected IDs only\./);

  // D3: 18 filed, 0 open, 1 invalid result in Silent Fallbacks.
  const fbSnap = mkSnap([], []);
  const fb18 = Array.from({ length: 18 }, (_, i) => ({
    pairId: `swallowed-error:${String(i).padStart(16, '0')}`,
    summary: `Filed fallback ${i}`,
    status: 'Filed',
    filedIssue: `#${100 + i}`,
  }));
  Object.assign(fbSnap.panels.declined.data.heals[0].fallbacks, {
    filed: fb18,
    unjudged: [{ pairId: 'swallowed-error:9999999999999999', cause: 'invalid_output', location: 'src/x.js:12' }],
    watermarkHeld: true,
  });
  const wFb = v2({ query: '?tab=selfheals&view=audits&audit=fallbacks&project=sample' });
  deliver(wFb, fbSnap);
  const empty = wFb.document.querySelector('.sh-pane-fallbacks [data-key="empty"]');
  assert.ok(empty, 'renders empty state for open tab');
  assert.match(empty.textContent, /18 findings are in Filed & Landed/);
  assert.match(empty.textContent, /Review incomplete: 1 unjudged\. 1 invalid output\./);
  assert.doesNotMatch(empty.textContent, /confirmed yet/i);
  const goFiled = empty.querySelector('[data-act="fallback-view-filed"]');
  assert.ok(goFiled, 'renders button to view Filed & Landed');
  goFiled.click();
  assert.equal(wFb.document.querySelector('.sh-pane-fallbacks .vfy-tabs button.active').textContent.trim(), 'Filed & Landed (18)');

  // E1: Paginated Open tab with 18 filed, 0 open, 1 invalid still renders the Filed & Landed empty notice.
  const fbPagedSnap = mkSnap([], []);
  Object.assign(fbPagedSnap.panels.declined.data.heals[0].fallbacks, {
    findingsRev: 'rev-18',
    open: [], openTotal: 0, filed: [], filedTotal: 18, dismissed: [], dismissedTotal: 0,
    unjudged: [{ pairId: 'swallowed-error:9999999999999999', cause: 'invalid_output', location: 'src/x.js:12' }],
    watermarkHeld: true,
  });
  const wFbPaged = v2({ query: '?tab=selfheals&view=audits&audit=fallbacks&project=sample' });
  const prevFetch = wFbPaged.fetch;
  wFbPaged.fetch = async (url, opts) => {
    if (String(url).includes('api/audit-findings?')) {
      const status = new URL(String(url), 'http://127.0.0.1').searchParams.get('status');
      const rows = status === 'filed' ? fb18 : [];
      return {
        ok: true, status: 200,
        json: async () => ({
          revision: 'rev-18', page: 1, total: rows.length, rows,
          totals: { open: 0, filed: 18, dismissed: 0 },
          conditions: {}, resourceCounts: {}, signalCounts: {},
          filedCounts: { Filed: 18, Landed: 0, Verified: 0, 'Still present': 0, 'Could not verify': 0 },
        }),
      };
    }
    return prevFetch(url, opts);
  };
  deliver(wFbPaged, fbPagedSnap);
  await settle(); await settle();
  const pagedEmpty = wFbPaged.document.querySelector('.sh-pane-fallbacks [data-key="empty"]');
  assert.ok(pagedEmpty, 'paginated empty open tab renders Filed & Landed notice');
  assert.match(pagedEmpty.textContent, /18 findings are in Filed & Landed/);
  assert.match(pagedEmpty.textContent, /Review incomplete: 1 unjudged\. 1 invalid output\./);
  assert.doesNotMatch(wFbPaged.document.querySelector('.sh-pane-fallbacks').textContent, /No open findings match these filters/);
  assert.doesNotMatch(pagedEmpty.textContent, /confirmed yet/i);
  pagedEmpty.querySelector('[data-act="fallback-view-filed"]').click();
  await settle(); await settle();
  assert.equal(wFbPaged.document.querySelector('.sh-pane-fallbacks .vfy-tabs button.active').textContent.trim(), 'Filed & Landed (18)');
});
