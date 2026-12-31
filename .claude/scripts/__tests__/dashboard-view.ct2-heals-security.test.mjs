// SPDX-License-Identifier: Apache-2.0
// Security pane in the Code Audits hub (parts/heals-security.js, parts/heals-codeaudit.js,
// parts/heals-audit-tabs.js, parts/heals-quotes.js, parts/heals-audits-hub.js, panels/index.js):
// verifies shared registry loading, Open/Filed & Landed/Dismissed/Unjudged counts, exposure condition filters,
// CWE, Direct · 0 LLM, redacted quote highlights, Trust boundary/Dataflow/Checked callouts, public-repo badge,
// and Edit card, Dismiss, File held, and File & queue controls submitting to security-audit actions.
import assert from 'node:assert/strict';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab';
const authz = {
  pairId: 'authz-parity:' + '1'.repeat(16),
  detectorKind: 'authz-parity',
  condition: 'Anyone',
  cwe: 'CWE-862',
  kind: 'Access control',
  fix: 'ADD-CHECK',
  cardN: 1,
  scanId: id,
  trustBoundary: 'Unauthenticated HTTP POST reaches private tenant archive lookup.',
  dataflow: 'payload.export_id flows to load_export_blob() without tenant check.',
  checked: 'Checked exports_router middleware and 5 guarded sibling routes.',
  impact: 'Callers can fetch exports belonging to another tenant.',
  site: { path: 'app/routes/exports.py', startLine: 112, endLine: 114, quote: '@exports_router.post("/api/exports/download")\nasync def download_export(payload: ExportReq):\n    rec = db.get_export(payload.export_id)' },
  context: { path: 'app/routes/exports.py', startLine: 64, endLine: 66, quote: '@exports_router.get("/api/exports")\nasync def list_exports(user=Depends(require_tenant_session)):\n    return db.list_exports(tenant_id=user.tenant_id)' },
  card: { title: 'Add tenant auth check to export download', body: '## Cause\nMissing tenant check.\n\n## Design\nAdd Depends(require_tenant_session).\n\n## Done when\n- Route enforces tenant session.' },
};
const secret = {
  pairId: 'exposed-secret:' + '2'.repeat(16),
  detector: 'exposed-secret',
  condition: 'Exposed secret',
  cwe: 'CWE-798',
  kind: 'Secret',
  fix: 'SAFE-API',
  direct: true,
  forceHeld: false,
  cardN: 2,
  scanId: id,
  summary: 'Remove hardcoded token from scripts/sync_releases.py and rotate credential',
  trustBoundary: 'Repository source is readable by anyone with repo access.',
  dataflow: 'Hardcoded token literal committed directly in scripts/sync_releases.py:24.',
  checked: 'Verified token prefix matches high-confidence credential pattern.',
  impact: 'Credential exposure enables unauthorized access until rotated.',
  site: { path: 'scripts/sync_releases.py', startLine: 24, endLine: 24, quote: '"Authorization": "Bearer [REDACTED:github-pat:9f4a21c8]",' },
  card: { title: 'Remove hardcoded token from scripts/sync_releases.py', body: '## Cause\nHardcoded credential.\n\n## Design\nRead token from env and rotate it.\n\n## Done when\n- Token removed and rotated.' },
};
const signedIn = {
  pairId: 'untrusted-path:' + '3'.repeat(16),
  detectorKind: 'untrusted-path',
  condition: 'Signed-in user',
  cwe: 'CWE-22',
  kind: 'Path or URL',
  fix: 'CONTAIN-PATH',
  cardN: 3,
  scanId: id,
  trustBoundary: 'Signed-in user supplies archive path segment.',
  dataflow: 'req.query.file flows to open() without commonpath check.',
  checked: 'No commonpath or is_relative_to guard found in handler.',
  impact: 'Callers may read files outside the export folder.',
  site: { path: 'app/files.py', startLine: 18, endLine: 18, quote: 'return open(os.path.join(BASE, req.query["file"])).read()' },
  card: { title: 'Contain user file path in archive handler', body: '## Cause\nUnchecked path join.\n\n## Design\nCheck commonpath.\n\n## Done when\n- Reject paths outside BASE.' },
};
const localCi = {
  pairId: 'ci-privilege:' + '4'.repeat(16),
  detector: 'ci-privilege',
  condition: 'Local or CI input',
  cwe: 'CWE-94',
  kind: 'Injection',
  fix: 'PARAMETERIZE',
  direct: true,
  cardN: 4,
  scanId: id,
  summary: 'Pass github.event.pull_request.title via env variable in workflow',
  trustBoundary: 'Untrusted GitHub event field interpolated into privileged run script.',
  dataflow: 'PR title interpolated into shell command in .github/workflows/ci.yml:19.',
  checked: 'Confirmed pull_request_target trigger with event expression in run:.',
  impact: 'Crafted PR titles can inject shell commands in CI.',
  site: { path: '.github/workflows/ci.yml', startLine: 19, endLine: 19, quote: 'run: echo "${{ github.event.pull_request.title }}"' },
  card: { title: 'Pass PR title via env in ci.yml', body: '## Cause\nInline interpolation.\n\n## Design\nBind env var.\n\n## Done when\n- No inline event expression.' },
};
const unjudged = [{
  pairId: 'untrusted-query:' + '5'.repeat(16),
  detector: 'untrusted-query',
  location: 'app/db.py:42',
  tried: ['claude:claude-opus-5-6:medium'],
  cause: 'model_refused',
}];
const snapshot = (security) => {
  const data = full();
  data.panels.declined.data.heals = [{ repo: 'sample', entries: [], dropped: [], areas: [], security }];
  return data;
};

// Bug it catches: heals-security.js missing from DASH_CODE_AUDITS/DASH_PARTS, missing Unjudged count or
// exposure filters, missing CWE/Direct · 0 LLM/redacted highlight/Trust boundary/Dataflow/Checked/public-repo badge,
// or Edit card/Dismiss/File held/File & queue failing to submit to security-* actions without extra prompts.
test('Security pane renders counts, exposure filters, redaction, callouts, public badge, and controls', async () => {
  const w = live({ query: '?tab=selfheals&view=security&project=sample' }, snapshot({ open: [], repoVisibility: 'public' }));
  const get = (selector) => w.document.querySelector(selector);
  const all = (selector) => Array.from(w.document.querySelectorAll(selector));
  const act = (name) => get(`[data-act="security-${name}"]`);
  const badge = () => get('#subribbon [data-sub="audits"] .sub-count').textContent;
  const pillChip = () => get('.sh-audits-hub [data-audit="security"] .chip');
  const post = async (name, action, args, reply) => {
    const button = act(name);
    w.reply = { ok: true, status: 200, text: async () => reply };
    button.click();
    assert.equal(w.posts.length, 0, `${name} must arm before posting`);
    button.click();
    await settle();
    await settle();
    assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action, args, repo: 'sample' }]);
  };

  // Legacy ?view=security resolves into the Code Audits hub via DASH_CODE_AUDITS.
  const u = new URL(w.location.href);
  assert.equal(u.searchParams.get('view'), 'audits');
  assert.equal(u.searchParams.get('audit'), 'security');
  assert.equal(get('.sh-audits-hub [data-audit="security"]').getAttribute('aria-selected'), 'true');
  assert.equal(get('.sh-pane-security').hidden, false);

  await post('run', 'security-audit', [], id);
  w.ACT_FEEDBACK.clear('security-audit:sample:start');
  snap(w, snapshot({ run: { id, state: 'running' }, repoVisibility: 'public' }));
  assert.equal(badge(), 'LIVE');
  assert.equal(pillChip().textContent, 'LIVE');
  await post('stop', 'security-audit-stop', [id], id);

  snap(w, snapshot({
    run: { id, state: 'done' },
    repoVisibility: 'public',
    open: [authz, secret, signedIn, localCi],
    filed: [],
    dismissed: [],
    unjudged,
  }));
  assert.equal(badge(), '4');
  assert.equal(pillChip().textContent, '4');
  assert.ok(pillChip().classList.contains('chip-bad'), 'Security pill open badge uses bad tone');

  // Open, Filed & Landed, Dismissed, and Unjudged counts appear in tabs and KPI tiles.
  const tabTexts = all('.sh-pane-security .vfy-tabs button').map((b) => b.textContent.trim());
  assert.deepEqual(tabTexts, ['Open (4)', 'Filed & Landed (0)', 'Dismissed (0)', 'Unjudged (1)']);
  assert.match(get('.sh-pane-security .chip.chip-purple').textContent, /Public repo · files local cards \(no public GitHub issue\)/);

  // All 4 exposure condition filters narrow verified findings accurately.
  const pairs = () => all('.sh-pane-security .sh-ssot-row').map((el) => el.dataset.pair);
  for (const [cond, want] of [
    ['Anyone', [authz.pairId]],
    ['Exposed secret', [secret.pairId]],
    ['Signed-in user', [signedIn.pairId]],
    ['Local or CI input', [localCi.pairId]],
  ]) {
    get(`.sh-pane-security [data-cond="${cond}"]`).click();
    assert.deepEqual(pairs(), want, `condition filter ${cond}`);
  }

  // Judge-produced findings omit summary and detector; verify card.title fallback, search, and detectorKind label.
  get('.sh-pane-security [data-cond="all"]').click();
  const search = get('.sh-pane-security input[type="search"]');
  search.value = 'export download';
  search.dispatchEvent(new w.Event('input'));
  assert.deepEqual(pairs(), [authz.pairId], 'search matches judge finding card.title');
  search.value = '';
  search.dispatchEvent(new w.Event('input'));

  // Verify Anyone finding callouts, CWE, card.title fallback, and Protected sibling quote heading.
  get('.sh-pane-security [data-cond="Anyone"]').click();
  const authzCard = get('.sh-pane-security .sh-ssot-detail');
  assert.equal(authzCard.querySelector('.sh-detail-title').textContent, authz.card.title);
  assert.equal(authzCard.querySelector('.sh-check').getAttribute('aria-label'), `Select: ${authz.card.title}`);
  assert.match(authzCard.textContent, /CWE-862/);
  assert.match(authzCard.textContent, /TRUST BOUNDARY.*Unauthenticated HTTP POST/s);
  assert.match(authzCard.textContent, /DATAFLOW.*payload\.export_id flows/s);
  assert.match(authzCard.textContent, /CHECKED.*exports_router middleware/s);
  assert.match(authzCard.textContent, /Context \(Protected sibling\)/);
  assert.equal(act('open').textContent, 'Edit card');

  // Exercise Edit card -> File held without extra prompts.
  act('open').click();
  assert.equal(act('file-held').disabled, false);
  assert.equal(act('file-queue').disabled, false);
  await post('file-held', 'security-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: card s1 queued');

  // Verify Exposed secret card shows Direct · 0 LLM, CWE-798, Site (Redacted), and highlighted redacted token span.
  get('.sh-pane-security [data-cond="Exposed secret"]').click();
  const secretCard = get('.sh-pane-security .sh-ssot-detail');
  assert.match(secretCard.textContent, /CWE-798/);
  assert.match(secretCard.textContent, /Direct · 0 LLM/);
  assert.match(secretCard.textContent, /Site \(Redacted\)/);
  assert.equal(secretCard.querySelector('.sh-redacted')?.textContent, '[REDACTED:github-pat:9f4a21c8]');

  // Exercise Edit card -> File & queue without extra prompts (forceHeld stays off).
  act('open').click();
  assert.equal(act('file-queue').disabled, false);
  await post('file-queue', 'security-file', [id, '--cards', '2', '--prio', 'P1', '--queue'], 'Card 2, wave 1: card s2 queued');

  // Exercise Dismiss on Signed-in user finding.
  get('.sh-pane-security [data-cond="Signed-in user"]').click();
  const whyIn = act('dismiss-why');
  whyIn.value = 'Path is validated inside helper';
  whyIn.dispatchEvent(new w.Event('input'));
  w.reply = { ok: true, status: 200, text: async () => 'Dismissed.' };
  act('dismiss').click();
  await settle();
  await settle();
  assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{
    action: 'security-dismiss',
    args: [signedIn.pairId, '--why', 'Path is validated inside helper'],
    repo: 'sample',
  }]);

  // Judge-produced findings without summary show card.title in Filed & Landed and Dismissed tabs.
  snap(w, snapshot({
    run: { id, state: 'done' },
    repoVisibility: 'public',
    open: [],
    filed: [{ ...authz, status: 'Filed', filedIssue: 's1' }],
    dismissed: [{ ...signedIn, status: 'Dismissed', dismissReason: 'Path is validated inside helper' }],
  }));
  const tabs = all('.sh-pane-security .vfy-tabs button');
  tabs.find((b) => b.textContent.startsWith('Filed & Landed')).click();
  assert.equal(get('.sh-pane-security [data-fold="filed"] .sh-row-title').textContent, authz.card.title);
  tabs.find((b) => b.textContent.startsWith('Dismissed')).click();
  assert.equal(get('.sh-pane-security [data-fold="dismissed"] .sh-row-title').textContent, signedIn.card.title);

  // Private repo hides the public-repo local-card badge.
  snap(w, snapshot({ run: { id, state: 'done' }, repoVisibility: 'private', open: [localCi], filed: [], dismissed: [] }));
  assert.equal(get('.sh-pane-security .chip.chip-purple'), null);
});
