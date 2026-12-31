// SPDX-License-Identifier: Apache-2.0
// jsdom tests for #4682: Skeptic toggle inside Models drawer, collapsed pill summary, corroboration badges
// (2/2 Confirmed, Disputed by Skeptic, Not cross-checked), verified counter-evidence quote pane, and Show Disputed (N).
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const RUN_ID = '0123456789ab';
const SHA = 'a'.repeat(40);

const makeSnap = (open = [], audits = {}) => {
  const data = full();
  data.panels.declined.data.heals = [{
    repo: 'sample',
    repoUrl: 'https://github.com/example/sample',
    entries: [],
    dropped: [],
    areas: [],
    clis: {
      claude: { models: ['claude-opus-5-6'], efforts: ['low', 'medium', 'high'] },
      codex: { models: ['gpt-6.1-sol'], efforts: ['low', 'medium', 'high'] },
    },
    models: { claude: ['claude-opus-5-6'], codex: ['gpt-6.1-sol'] },
    testsSeat: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' },
    audits,
    ssot: {
      run: { id: RUN_ID, state: 'done', start: '2026-12-30T10:00:00Z', end: '2026-12-30T10:01:00Z', commit: SHA },
      coverage: { scannedFiles: 12, skipped: {}, candidateGroupsTotal: 3, includedGroups: 3, truncated: false, truncationReason: null },
      open,
      dismissed: [],
      filed: [],
    },
  }];
  return data;
};

const sampleFindings = () => [
  {
    pairId: 'diverged-contract:1111111111111111',
    condition: 'Diverged',
    kind: 'Fact',
    fix: 'CONSOLIDATE',
    cardN: 1,
    scanId: RUN_ID,
    scanSha: SHA,
    summary: 'Parameterize invoice search SQL',
    canonical: { path: 'api/invoices.py', startLine: 12, endLine: 12, quote: 'cur.execute(sql)' },
    copy: { path: 'api/reports.py', startLine: 20, endLine: 20, quote: 'cur.execute(sql2)' },
    card: { title: 'Parameterize SQL', body: '## Cause\nRaw SQL.\n\n## Done when\n- Bound params.' },
    corroboration: {
      mode: 'skeptic',
      verdict: 'confirmed',
      by: 'codex:gpt-6.1-sol:medium',
      note: 'No upstream allowlist wraps query param before execute.',
    },
  },
  {
    pairId: 'diverged-contract:2222222222222222',
    condition: 'Diverged',
    kind: 'Fact',
    fix: 'CONSOLIDATE',
    cardN: 2,
    scanId: RUN_ID,
    scanSha: SHA,
    summary: 'Verify containment on report template path join',
    canonical: { path: 'api/reports.py', startLine: 51, endLine: 51, quote: 'path = os.path.join(TEMPLATE_DIR, f"{name}.j2")' },
    copy: { path: 'api/views.py', startLine: 30, endLine: 30, quote: 'path = os.path.join(TEMPLATE_DIR, f"{name}.j2")' },
    card: { title: 'Verify path join', body: '## Cause\nJoin.\n\n## Done when\n- Contained.' },
    corroboration: {
      mode: 'skeptic',
      verdict: 'disputed',
      by: 'codex:gpt-6.1-sol:medium',
      note: 'Caller validates template_name with re.fullmatch() before calling render_report().',
      counterLoc: 'api/reports.py:19-21',
      counterQuote: 'if not re.fullmatch(r"[a-z0-9_-]{1,32}", name):\n    raise HTTPException(400, "invalid template")',
    },
  },
  {
    pairId: 'diverged-contract:3333333333333333',
    condition: 'Exact copy',
    kind: 'Helper',
    fix: 'EXTRACT',
    cardN: 3,
    scanId: RUN_ID,
    scanSha: SHA,
    summary: 'Share timeout formatter',
    canonical: { path: 'api/a.py', startLine: 5, endLine: 5, quote: 'return f"{s}s"' },
    copy: { path: 'api/b.py', startLine: 9, endLine: 9, quote: 'return f"{s}s"' },
    card: { title: 'Share formatter', body: '## Cause\nDup.\n\n## Done when\n- One helper.' },
    corroboration: {
      mode: 'skeptic',
      verdict: 'unavailable',
      by: 'codex:gpt-6.1-sol:medium',
      note: 'Skeptic refused cross-check',
    },
  },
];

// Bug it catches (#4682): Skeptic toggle missing from Models drawer, collapsed pill omitting Skeptic model summary,
// or Save as default failing to emit --skeptic <spec> / --skeptic off.
test('Models drawer toggles Skeptic, summarizes it on the collapsed pill, and saves --skeptic specs', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap(sampleFindings()));
  const q = (sel) => w.document.querySelector(sel);

  assert.match(q('[data-act="ssot-models-toggle"]').textContent, /Tests model/);
  q('[data-act="ssot-models-toggle"]').click();
  await settle();

  // Primary row stays .mp-row; Skeptic uses its own .mp-sk-row so existing row-count assertions stay valid.
  assert.equal(w.document.querySelectorAll('.mp-drawer .mp-row').length, 1);
  const skRow = q('.mp-drawer .mp-sk-row');
  assert.ok(skRow, 'Skeptic row rendered');
  assert.match(skRow.textContent, /~1\.2x/);
  const chk = q('[data-act="ssot-models-skeptic-on"]');
  assert.equal(chk.checked, false);
  assert.equal(q('[data-act="ssot-models-skeptic-cli"]').disabled, true);

  // Enable Skeptic and save as default.
  chk.click();
  await settle();
  assert.equal(q('[data-act="ssot-models-skeptic-cli"]').disabled, false);
  assert.match(q('[data-act="ssot-models-toggle"]').textContent, /Skeptic:\s*gpt-6\.1-sol/);

  w.reply = { ok: true, status: 200, text: async () => 'Saved' };
  q('[data-act="ssot-models-save"]').click();
  await settle();
  await settle();
  const posts = w.posts.splice(0).map((p) => p.body);
  assert.deepEqual(posts, [{
    action: 'control-audits',
    repo: 'sample',
    args: ['ssot', '--model', 'claude:claude-opus-5-6:medium', '--skeptic', 'codex:gpt-6.1-sol:medium'],
  }]);

  // Snapshot with saved skeptic: unchecking and saving sends --skeptic off.
  snap(w, makeSnap(sampleFindings(), {
    ssot: {
      model: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' },
      fallbacks: [],
      skeptic: { cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium' },
    },
  }));
  await settle();
  q('[data-act="ssot-models-skeptic-on"]').click();
  await settle();
  q('[data-act="ssot-models-save"]').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'control-audits',
    repo: 'sample',
    args: ['ssot', '--model', 'claude:claude-opus-5-6:medium', '--skeptic', 'off'],
  }]);
});

// Bug it catches (#4682): saving primary/fallback edits without touching Skeptic dropped a saved Skeptic default
// (per-scanner or shared default), and clicking Use Tests model with no saved override left an unsaved Skeptic draft.
test('Models drawer preserves untouched saved Skeptic on save and clears unsaved Skeptic draft on reset', async () => {
  const savedSk = { cli: 'codex', model: 'gpt-6.1-sol', effort: 'medium' };
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap(sampleFindings(), {
    ssot: { model: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' }, fallbacks: [], skeptic: savedSk },
  }));
  const q = (sel) => w.document.querySelector(sel);
  w.reply = { ok: true, status: 200, text: async () => 'Saved' };

  q('[data-act="ssot-models-toggle"]').click();
  await settle();
  // Change primary effort only; do not touch Skeptic checkbox or inputs.
  const eff = q('[data-act="ssot-models-effort"]');
  eff.value = 'high';
  eff.dispatchEvent(new w.Event('change', { bubbles: true }));
  await settle();
  q('[data-act="ssot-models-save"]').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'control-audits',
    repo: 'sample',
    args: ['ssot', '--model', 'claude:claude-opus-5-6:high', '--skeptic', 'codex:gpt-6.1-sol:medium'],
  }]);

  // Same when Skeptic is inherited from audits.default (no audits.ssot entry).
  snap(w, makeSnap(sampleFindings(), {
    default: { model: { cli: 'claude', model: 'claude-opus-5-6', effort: 'medium' }, fallbacks: [], skeptic: savedSk },
  }));
  await settle();
  q('[data-act="ssot-models-add"]').click();
  await settle();
  q('[data-act="ssot-models-save"]').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'control-audits',
    repo: 'sample',
    args: ['ssot', '--model', 'claude:claude-opus-5-6:medium', '--fallback', 'codex:gpt-6.1-sol:medium', '--skeptic', 'codex:gpt-6.1-sol:medium'],
  }]);

  // No saved override: enable Skeptic draft, then click Use Tests model -> draft cleared.
  snap(w, makeSnap(sampleFindings(), {}));
  await settle();
  q('[data-act="ssot-models-skeptic-on"]').click();
  await settle();
  assert.equal(q('[data-act="ssot-models-skeptic-on"]').checked, true);
  assert.match(q('[data-act="ssot-models-toggle"]').textContent, /Skeptic:\s*gpt-6\.1-sol/);
  q('[data-act="ssot-models-reset"]').click();
  await settle();
  assert.equal(q('[data-act="ssot-models-skeptic-on"]').checked, false);
  assert.doesNotMatch(q('[data-act="ssot-models-toggle"]').textContent, /Skeptic:/);
});

// Bug it catches (#4682): missing corroboration badges/strips, missing verified counter-evidence quote pane,
// Show Disputed (N) failing to toggle visibility, or disputed cards losing File held / File & queue actions.
test('Corroboration badges, counter-evidence quote pane, and Show Disputed (N) toggle work without hiding actions', async () => {
  const w = live({ query: '?tab=selfheals&view=audits&audit=ssot&project=sample' }, makeSnap(sampleFindings()));
  const q = (sel) => w.document.querySelector(sel);

  // Open count includes all 3 findings, including the disputed one.
  assert.match(q('.vfy-tabs button').textContent, /Open\s*\(3\)/);
  const disBtn = q('[data-act="ssot-show-disputed"]');
  assert.ok(disBtn, 'Show Disputed pill rendered');
  assert.equal(disBtn.textContent, 'Show Disputed (1)');
  assert.equal(disBtn.getAttribute('aria-pressed'), 'false');

  // Initially confirmed and unavailable findings are shown; disputed is hidden until toggled.
  assert.equal(w.document.querySelectorAll('.sh-ssot-row').length, 2);
  const confirmed = q('[data-pair="diverged-contract:1111111111111111"]');
  assert.ok(confirmed.classList.contains('sh-corr-confirmed'));
  assert.match(confirmed.textContent, /2\/2 Confirmed/);
  assert.match(confirmed.querySelector('.sh-corr-strip.is-ok').textContent, /No upstream allowlist/);
  const unavail = q('[data-pair="diverged-contract:3333333333333333"]');
  assert.match(unavail.textContent, /Not cross-checked/);
  assert.match(unavail.querySelector('.sh-corr-strip.is-quiet').textContent, /Skeptic refused cross-check/);
  assert.equal(q('[data-pair="diverged-contract:2222222222222222"]'), null);

  // Toggle Show Disputed (1) ON -> disputed card appears with counter-evidence quote and standard actions.
  disBtn.click();
  await settle();
  assert.equal(q('[data-act="ssot-show-disputed"]').getAttribute('aria-pressed'), 'true');
  assert.equal(w.document.querySelectorAll('.sh-ssot-row').length, 3);
  const disputed = q('[data-pair="diverged-contract:2222222222222222"]');
  assert.ok(disputed.classList.contains('sh-corr-disputed'));
  assert.match(disputed.textContent, /Disputed by Skeptic/);
  assert.match(disputed.querySelector('.sh-corr-strip.is-warn').textContent, /api\/reports\.py:19-21/);
  const cq = disputed.querySelector('[data-side="counter-evidence"]');
  assert.ok(cq, 'counter-evidence quote pane rendered');
  assert.match(cq.textContent, /SKEPTIC COUNTER-EVIDENCE \(Verified\)/);
  assert.match(cq.textContent, /raise HTTPException\(400, "invalid template"\)/);

  // Standard File held and File & queue controls remain available on disputed findings.
  disputed.querySelector('[data-act="ssot-open"]').click();
  await settle();
  assert.ok(disputed.querySelector('[data-act="ssot-file-held"]'), 'File held stays available');
  assert.ok(disputed.querySelector('[data-act="ssot-file-queue"]'), 'File & queue stays available');

  // Toggle OFF hides disputed card again.
  q('[data-act="ssot-show-disputed"]').click();
  await settle();
  assert.equal(q('[data-pair="diverged-contract:2222222222222222"]'), null);
});
