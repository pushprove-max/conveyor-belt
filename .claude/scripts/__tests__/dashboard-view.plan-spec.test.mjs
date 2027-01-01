// SPDX-License-Identifier: Apache-2.0
// Plan links: /?repo=<repo>&plan=<id>#plan/<step> opens a saved plan, or says why it does not. Then the spec of a
// plan: the Source spec card, Sync from file, Update spec (.md) and the next steps of a seeded plan.
import assert from 'node:assert/strict';
import { deliver, settle, full, cases, advance, cssAt, $ } from './dashboard-view.helpers.mjs';
import { v2, showAt, resizeTo } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

const PLAN = { id: '0123456789ab', title: 'Newest plan', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12 };
const LINKED = { ...PLAN, id: 'fedcba987654', title: 'Linked plan', batchFresh: true,
  batch: [{ at: 1, title: 'Add links', body: '## Done when\n- Shown.', ui: false, mockupLines: null, mockupRanges: null,
    batchMockup: null, seen: 'none', section: null, approved: false, benefit: 'ok' }] };
const TRASHED = { ...PLAN, id: 'aaaaaaaaaaaa', title: 'Trashed plan', deletedAt: PLAN.updated };
const GONE = 'bbbbbbbbbbbb';
const ok = (list) => ({ ok: true, status: 200, json: () => Promise.resolve(list) });

// Two projects: sample, which the server steers for none, holds PLAN alone; b holds all three plans.
function twoProjects() {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b'];
  r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  return d;
}
const plans = (url) => ok(url.includes('repo=b&') ? [PLAN, LINKED, TRASHED] : [PLAN]);
async function open(query, reply = plans) {
  const w = v2({ query });
  w.plansReply = reply;
  deliver(w, twoProjects());
  await settle(); await settle();
  return w;
}
const step = (w) => $(w, '#subribbon [aria-selected=true]').dataset.sub;
const param = (w, name) => new URL(w.location.href).searchParams.get(name);
async function travel(w, way) {
  const moved = new Promise((r) => w.addEventListener('popstate', r, { once: true }));  // jsdom moves in a later task
  w.history[way]();
  await moved;
  await settle();
}
function assertNotice(w, text) {
  const bar = $(w, '#plan-bar');
  assert.equal(bar.hidden, false);
  assert.equal(bar.dataset.tone, 'warn');
  assert.equal(bar.querySelector('.plan-bar-what').textContent, text);
  assert.equal(step(w), 'brief');
  assert.equal(w.document.documentElement.dataset.ctSub, 'brief');
  assert.equal(param(w, 'view'), 'brief');
  assert.equal(param(w, 'plan'), null);
  assert.equal($(w, '.plan-head .plan-id-chip'), null, 'no other plan opens in place of the linked one');
}

// Bug each catches: the link opens the first active plan (PLAN) or the default project (sample), or ignores its step.
for (const name of ['decisions', 'draft', 'file']) {
  test(`a plan link selects its project and opens its plan at ${name}`, async () => {
    const w = await open(`?repo=b&plan=${LINKED.id}#plan/${name}`);
    assert.equal($(w, '#page-scope').textContent, 'b');
    assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
    assert.equal(step(w), name);
    assert.equal(param(w, 'plan'), null, 'a reload does not open the plan again');
  });
}

// Bug it catches: a File link to a plan with no draft and no filing record opens Draft & Review.
test('a plan link at file opens the File step of a plan with no draft', async () => {
  const w = await open(`?repo=b&plan=${PLAN.id}#plan/file`);
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, PLAN.id);
  assert.equal(step(w), 'file');
  assert.equal(param(w, 'view'), 'file');
  assert.equal($(w, '#plan-file-preview').dataset.plan, PLAN.id);
  assert.match($(w, '#plan-file-reason').textContent, /Draft the issues before you file them\./);
  assert.ok(Array.from($(w, '#plan-file-bar').querySelectorAll('button')).every((b) => b.disabled), 'nothing to check or file yet');
  $(w, '#plan-document').click();
  assert.equal(step(w), 'draft');
  assert.equal($(w, '#plan-file-step').disabled, true, 'the tab is off again once the reader leaves the step');
});

// Bug it catches: Back to the File step a link opened finds its tab off, stays on Draft & Review and rewrites the entry.
test('Back returns to the File step a plan link opened for a plan with no draft', async () => {
  const w = await open(`?repo=b&plan=${PLAN.id}#plan/file`), linkedAt = w.location.href;
  $(w, '#plan-document').click();
  assert.equal(step(w), 'draft');
  await travel(w, 'back');
  assert.equal(step(w), 'file');
  assert.equal(w.location.href, linkedAt, 'the entry keeps its address');
  assert.equal($(w, '#plan-file-preview').dataset.plan, PLAN.id);
  await travel(w, 'forward');
  assert.equal(step(w), 'draft', 'Back leaves the later entry in place');
});

// Bug it catches: Back to another plan's File entry opens the File step of the linked plan, which has no draft.
test('Back to the File entry of another plan does not open File for the linked plan', async () => {
  const w = await open(`?repo=b&plan=${PLAN.id}#plan/file`);
  const switchTo = (id) => { $(w, '#plan-switch').click(); $(w, `#plan-switch-${id}`).click(); };
  const chip = () => $(w, '.plan-head .plan-id-chip').textContent;
  switchTo(LINKED.id);
  $(w, '#plan-file-step').click();
  assert.deepEqual([chip(), step(w)], [LINKED.id, 'file']);
  switchTo(PLAN.id);
  assert.deepEqual([chip(), step(w)], [PLAN.id, 'decisions']);
  await travel(w, 'back');
  assert.deepEqual([chip(), step(w)], [PLAN.id, 'decisions']);
  assert.equal($(w, '#plan-file-preview'), null);
});

// Bug it catches: a Brief link selects the first active plan, so the later steps open that one.
test('a plan link at brief selects its plan on the list', async () => {
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/brief`);
  assert.equal(step(w), 'brief');
  assert.equal($(w, '#plan-subbar-target').textContent, LINKED.title);
  $(w, '#plan-stage-2').click();
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
});

// Bug it catches: a Show filter in the address keeps the link on the filtered project.
test('a plan link opens its project over a Show filter that names another', async () => {
  const w = await open(`?project=sample&repo=b&plan=${LINKED.id}#plan/decisions`);
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
  assert.equal(param(w, 'project'), null);
});

// Bug each catches: a link that cannot open says nothing, or another saved plan opens at the step it asked for.
for (const [why, repo, id, text] of [
  ['a trashed plan', 'b', TRASHED.id, `Plan ${TRASHED.id} is in Trash — restore it to open.`],
  ['a missing plan', 'b', GONE, `Plan ${GONE} was not found in b.`],
  ['a malformed plan ID', 'b', 'FEDCBA987654', 'The plan ID in this link is not valid.'],
  ['an unknown project', 'nope', LINKED.id, 'The project nope in this link is not on this Board.'],
]) {
  test(`a plan link to ${why} shows an amber notice on Brief & Plans`, async () => {
    const w = await open(`?repo=${repo}&plan=${id}#plan/decisions`);
    assertNotice(w, text);
  });
}

// Bug it catches: a first list read that fails uses up the link, or reports the plan as missing.
test('a plan link waits through a failed list read and opens after Retry list', async () => {
  let down = true;
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/decisions`, (url) => (down
    ? { ok: false, status: 500, text: () => Promise.resolve('no list') } : plans(url)));
  assert.equal($(w, '.plan-head .plan-id-chip'), null);
  assert.equal($(w, '#plan-bar').hidden, true);
  assert.equal(param(w, 'plan'), LINKED.id);
  down = false;
  $(w, '#plan-retry').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, LINKED.id);
  assert.equal(step(w), 'decisions');
});

// Bug it catches: the plan ID goes with the reader to another project, which reports it as missing there.
test('picking another project in Show before the list loads drops the link', async () => {
  let send;
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/decisions`, (url) => (url.includes('repo=b&')
    ? new Promise((done) => { send = () => done(plans(url)); }) : plans(url)));
  assert.equal(param(w, 'plan'), LINKED.id);
  showAt(w, 'sample');
  await settle(); await settle();
  assert.equal(param(w, 'repo'), 'sample');
  assert.equal(param(w, 'plan'), null);
  send();
  await settle(); await settle();
  assert.equal($(w, '#plan-bar').hidden, true, 'no notice for a plan of the project left');
  assert.equal($(w, '#page-project').textContent, 'sample');
});

// Bug it catches: the link stays in the address after the reader leaves Plan, and opens the plan when they return.
test('leaving Plan before the list loads drops the link', async () => {
  const w = await open(`?repo=b&plan=${LINKED.id}#plan/decisions`, () => new Promise(() => {}));
  assert.equal(param(w, 'plan'), LINKED.id);
  $(w, '#nav-queue').click();
  assert.equal(param(w, 'plan'), null);
});

const sha = (c) => c.repeat(64);
// A spec sent from a terminal session: spec-sync refuses one with no session (term_plan_sync()).
const SPEC = { name: 'auth-redesign-spec.md', sha256: sha('a'), bytes: 18842, updatedAt: PLAN.updated, sourcePath: '/work/auth-redesign-spec.md', sourceSessionId: 'ct-1' };
const BARE = { ...SPEC, sourcePath: null, sourceSessionId: null };
const MOST = 1000;  // the spec limit this host gives, not the engine's, so a limit copied into the page fails
// Review round 1, done on the draft as `plan list` gives it (planround()).
const ROUND = { round: 1, state: 'done', key: { planRev: 1 }, stale: false, manifest: [], decisionIds: {}, findings: [],
  seats: [{ seat: 1, role: 'reviewer', cli: 'codex', model: 'gpt-6.2-sol', effort: 'high', lens: 'general', status: 'ok' }] };
const saved = (o) => ({ decision: true, mockup: false, review: false, filed: false, ...o });
const DRAFTED = { ...LINKED, spec: SPEC, round: ROUND, saved: saved({ review: true }) };
// A seeded plan as planseed() makes it: no seat, no run and no decision.
const SEEDED = { id: LINKED.id, title: 'Auth redesign', planRev: 1, planusd: 5, state: 'seeded', run: 0, created: PLAN.created, updated: PLAN.updated,
  reason: null, spent: 0, spec: BARE, decisions: [], batch: null, saved: saved() };
// The Board open on plan, a host that keeps it (w.host.plan) and the text of its spec (w.host.text). w.host.spec, when
// set, answers a read of the spec; w.host.post answers a POST, which w.sent keeps.
const openSpec = (plan, access) => openHost(`?repo=b&plan=${plan.id}#plan/decisions`, plan, access);
async function openHost(query, plan, access = 'write') {
  const w = v2({ query }), { fetch } = w;
  w.TextDecoder = TextDecoder;  // jsdom has none
  w.host = { plan, text: '## Settled choices\n\nUse **passkeys**.\n', reads: 0 };
  w.sent = [];
  w.plansReply = () => ({ ...ok([structuredClone(w.host.plan)]), headers: new w.Headers({ 'X-Plan-Access': access, 'X-Plan-Spec-Bytes': String(MOST) }) });
  w.fetch = (url, opt) => {
    if (/^api\/plans\/[0-9a-f]{12}\/spec\?repo=b$/.test(url)) {
      w.host.reads++;
      return Promise.resolve(w.host.spec?.() ?? ok({ ...w.host.plan.spec, markdown: w.host.text }));
    }
    if (opt?.method !== 'POST' || !url.startsWith('api/plans/')) return fetch(url, opt);
    w.sent.push({ url, body: JSON.parse(opt.body) });
    const [status, body] = w.host.post(url);
    return Promise.resolve({ ok: status < 300, status, text: async () => (typeof body === 'string' ? body : JSON.stringify(body)) });
  };
  deliver(w, twoProjects());
  await settle(); await settle();
  return w;
}
const click = async (w, id) => { $(w, id).click(); await settle(); await settle(); };
const NEXT = { ...SPEC, sha256: sha('b'), bytes: 512 };
// The host's side of a spec change: planspecstore() raises planRev, and makes the draft and the review stale.
const respec = (w, spec = NEXT) => () => {
  w.host.plan = { ...w.host.plan, planRev: 2, spec, batchFresh: false, batchStale: true, saved: saved(),
    round: { ...ROUND, stale: true, staleBy: null, staleWhy: 'the spec spec.md changed: planRev 2' } };
  w.host.text = '# New text\n';
  return [200, { plan: LINKED.id, rev: 2, changed: true, message: 'Spec updated · rev 2' }];
};
const file = (w, name, parts) => new w.File(parts, name);
// Whether the page took the drop of files on the element at sel.
async function dropOn(w, sel, ...files) {
  const e = new w.Event('drop', { bubbles: true, cancelable: true });
  e.dataTransfer = { files };
  $(w, sel).dispatchEvent(e);
  await settle(); await settle();
  return e.defaultPrevented;
}
const drop = (w, ...files) => dropOn(w, $(w, '#plan-spec-dialog') ? '#plan-spec-dialog' : '.saved-card', ...files);
const chips = (w) => Array.from(w.document.querySelectorAll('.plan-spec-head .chip')).map((x) => x.textContent);

// Bug it catches: a failed read looks like an empty spec, or Retry shows the old failure again.
test('Source spec reads its Markdown on Show preview, and Retry reads it again after a failure', async () => {
  const w = await openSpec({ ...DRAFTED, mockups: [{ name: 'v1', sha256: sha('c') }] });
  assert.match($(w, '.plan-spec-head').textContent, /auth-redesign-spec\.md.*18\.4 KiB · sha aaaaaaaa.*Mockup v1 attached/);
  assert.equal(w.host.reads, 0, 'a folded preview reads nothing');
  w.host.spec = () => ({ ok: false, status: 409, text: async () => 'spec.md was changed by hand' });
  await click(w, '#plan-spec-preview');
  assert.match($(w, '#plan-spec-body [role=alert]').textContent, /Could not read the spec\. spec\.md was changed by hand/);
  delete w.host.spec;
  await click(w, '#plan-spec-retry');
  assert.equal($(w, '#plan-spec-body strong').textContent, 'passkeys');
  assert.equal($(w, '#plan-spec-preview').textContent, 'Hide preview');
  await click(w, '#plan-spec-preview');
  assert.equal($(w, '#plan-spec-body'), null);
});

// Bug it catches: Download saves a rendered or renamed copy, or needs an open preview.
test('Download .md saves the text of the spec under its own name with the preview folded', async () => {
  const w = await openSpec(DRAFTED), got = {};
  w.URL.createObjectURL = (blob) => { got.blob = blob; return 'blob:spec'; };
  w.URL.revokeObjectURL = () => {};
  w.HTMLAnchorElement.prototype.click = function save() { got.name = this.download; };
  await click(w, '#plan-spec-download');
  assert.equal(got.name, SPEC.name);
  assert.equal(await got.blob.text(), w.host.text);
  assert.equal($(w, '#plan-spec-body'), null);
  w.host.plan = { ...w.host.plan, spec: { ...NEXT, name: 'newer.md' } };
  w.host.text = '# From another tab\n';
  await click(w, '#plan-spec-download');
  assert.deepEqual([got.name, await got.blob.text()], ['newer.md', w.host.text], 'a second download reads the spec again');
});

// Bug it catches: a preview shown again keeps the text read before another tab replaced the spec, until the next list.
test('Show preview reads the spec again each time', async () => {
  const w = await openSpec(DRAFTED);
  await click(w, '#plan-spec-preview');
  await click(w, '#plan-spec-preview');
  w.host.plan = { ...w.host.plan, planRev: 2, spec: NEXT };
  w.host.text = '# From another tab\n';
  await click(w, '#plan-spec-preview');
  assert.equal(w.host.reads, 2);
  assert.match($(w, '#plan-spec-body').textContent, /From another tab/);
});

// Bug it catches: a sync that finds the same text leaves an open preview on its old error.
test('a sync with no change reads an open preview again after a failed read', async () => {
  const w = await openSpec(DRAFTED);
  w.host.spec = () => ({ ok: false, status: 502, text: async () => 'the host did not answer' });
  await click(w, '#plan-spec-preview');
  assert.ok($(w, '#plan-spec-body [role=alert]'));
  delete w.host.spec;
  w.host.post = () => [200, { plan: LINKED.id, rev: 1, changed: false, message: 'Spec unchanged' }];
  await click(w, '#plan-spec-sync');
  assert.equal($(w, '#plan-spec-body [role=alert]'), null);
  assert.equal($(w, '#plan-spec-body strong').textContent, 'passkeys');
});

// Bug it catches: a spec the host accepts, over the 200,000 characters of an answer (parts/plan-md.js MAX), shows raw Markdown.
test('the preview draws a spec of 210,000 characters as Markdown', async () => {
  const w = await openSpec(DRAFTED);
  w.host.text = `# Scope\n\n${'x'.repeat(209991)}`;
  await click(w, '#plan-spec-preview');
  assert.equal(w.host.text.length, 210000);
  assert.equal($(w, '#plan-spec-body .plan-md-h').textContent, 'Scope');
});

// Bug it catches: after a sync the page keeps the old list, the old preview text or a draft shown as current.
test('Sync from file sends the shown revision and refreshes the plan, the open preview and the stale marks', async () => {
  const w = await openSpec(DRAFTED);
  await click(w, '#plan-spec-preview');
  assert.deepEqual(chips(w), [SPEC.name], 'nothing is stale yet');
  w.host.post = respec(w);
  await click(w, '#plan-spec-sync');
  assert.deepEqual(w.sent, [{ url: `api/plans/${LINKED.id}/spec-sync`, body: { repo: 'b', rev: 1 } }]);
  assert.equal($(w, '#plan-spec-body h1, #plan-spec-body .plan-md-h').textContent, 'New text');
  assert.deepEqual(chips(w), [SPEC.name, 'Draft outdated', 'Review stale']);
  assert.match($(w, '.plan-spec-banner').textContent, /Spec updated · Draft outdated · Review stale\./);
  assert.match($(w, '#plan-bar').textContent, /Spec updated · rev 2/);
  $(w, '#plan-spec-redraft').click();
  assert.match($(w, '.plan-confirm').textContent, /This replaces the existing draft/);
});

// Bug it catches: a refused sync is silent, or a spec with no source path offers a sync that has nothing to read.
test('a refused sync says why, and a spec with no source path has no Sync', async () => {
  const w = await openSpec(DRAFTED);
  w.host.post = () => [409, 'The file is no longer there.'];
  await click(w, '#plan-spec-sync');
  assert.match($(w, '#plan-bar').textContent, /refused.*The file is no longer there\./);
  assert.equal($(w, '#plan-spec-sync').disabled, false);
  const bare = await openSpec({ ...DRAFTED, spec: BARE });
  assert.equal($(bare, '#plan-spec-sync'), null);
  assert.ok($(bare, '#plan-spec-update'));
});

// Bug it catches: the reader replaces a spec with no word of the draft and review it makes stale.
test('Update spec warns, sends the dropped file at the shown revision and refreshes the plan', async () => {
  const w = await openSpec(DRAFTED);
  await click(w, '#plan-spec-update');
  assert.equal($(w, '.plan-spec-warn').textContent, 'A new spec makes the saved draft outdated and the review stale. Re-draft before you file.');
  assert.equal($(w, '#plan-spec-replace').disabled, true, 'no file yet');
  await drop(w, file(w, 'new-spec.md', ['# New text\n']));
  assert.match($(w, '.plan-spec-picked').textContent, /new-spec\.md.*11 B/);
  w.host.post = respec(w, { ...NEXT, name: 'new-spec.md', sourcePath: null, sourceSessionId: null });
  await click(w, '#plan-spec-replace');
  assert.deepEqual(w.sent, [{ url: `api/plans/${LINKED.id}/spec`,
    body: { repo: 'b', rev: 1, spec: { name: 'new-spec.md', markdown: '# New text\n' } } }]);
  assert.equal($(w, '#plan-spec-dialog'), null);
  assert.deepEqual(chips(w), ['new-spec.md', 'Draft outdated', 'Review stale']);
});

// Bug it catches: a plan with nothing to make stale still warns, so the warning means nothing.
test('Update spec gives no warning on a plan with no draft or review', async () => {
  const w = await openSpec(SEEDED);
  await click(w, '#plan-spec-update');
  assert.ok($(w, '#plan-spec-dialog'));
  assert.equal($(w, '.plan-spec-warn'), null);
});

// Bug it catches: while a second file reads, Replace sends the first one, or a redraw in that time keeps the wrong name.
test('Replace spec waits for the last picked file and sends the one the dialog shows', async () => {
  const w = await openSpec(DRAFTED);
  await click(w, '#plan-spec-update');
  await drop(w, file(w, 'first.md', ['# First\n']));
  assert.match($(w, '.plan-spec-picked').textContent, /first\.md/);
  let give;
  const text = new TextEncoder().encode('# Second\n');
  await drop(w, { name: 'second.md', size: text.length, arrayBuffer: () => new Promise((done) => { give = () => done(text); }) });
  assert.equal($(w, '.plan-spec-picked'), null, 'the first file is gone while the second reads');
  assert.equal($(w, '#plan-spec-replace').disabled, true);
  assert.match($(w, '#plan-spec-dialog').textContent, /Reading second\.md…/);
  w.host.plan = { ...w.host.plan, spent: 0.5 };
  advance(w, 31000);
  await settle(); await settle();
  give();
  await settle(); await settle();
  assert.match($(w, '.plan-spec-picked').textContent, /second\.md/);
  w.host.post = respec(w);
  await click(w, '#plan-spec-replace');
  assert.deepEqual(w.sent.map((x) => x.body.spec), [{ name: 'second.md', markdown: '# Second\n' }]);
});

// Bug it catches: the page lets the reader send a spec that the server refuses, as it cannot read its own limit.
test('Sync, Update and an open dialog go off with the reason while the server cannot read its spec limit', async () => {
  const w = await openSpec(DRAFTED), why = 'Cannot read the spec limit: /é/planspec.sh';
  await click(w, '#plan-spec-update');
  await drop(w, file(w, 'a.md', ['# A\n']));
  assert.equal($(w, '#plan-spec-replace').disabled, false);
  const { plansReply } = w;
  w.plansReply = () => ({ ...plansReply(), headers: new w.Headers({ 'X-Plan-Access': 'write', 'X-Plan-Spec-Error': encodeURIComponent(why) }) });
  advance(w, 31000);
  await settle(); await settle();
  for (const id of ['sync', 'update', 'choose', 'replace']) assert.equal($(w, `#plan-spec-${id}`).disabled, true, id);
  assert.ok($(w, '.plan-spec-drop').textContent.includes(why));
  assert.ok($(w, '.plan-spec-head [role=alert]').textContent.includes(why));
  w.plansReply = plansReply;
  advance(w, 31000);
  await settle(); await settle();
  assert.equal($(w, '#plan-spec-replace').disabled, false, 'the next list with a limit turns them on');
  assert.equal($(w, '.plan-spec-head [role=alert]'), null);
});

// Bug it catches: the text gives way to a short "Reading" line during a second read, so a browser scrolls the preview to its top.
for (const id of ['download', 'sync']) {
  test(`an open preview keeps its text and its place while ${id} reads the same spec again`, async () => {
    const w = await openSpec(DRAFTED);
    w.URL.createObjectURL = () => 'blob:spec';
    w.URL.revokeObjectURL = () => {};
    w.HTMLAnchorElement.prototype.click = () => {};
    await click(w, '#plan-spec-preview');
    $(w, '#plan-spec-body').scrollTop = 40;
    let give;
    w.host.spec = () => new Promise((done) => { give = () => done(ok({ ...SPEC, markdown: w.host.text })); });
    w.host.post = () => [200, { plan: LINKED.id, rev: 1, changed: false, message: 'Spec unchanged' }];
    await click(w, `#plan-spec-${id}`);
    assert.equal(w.host.reads, 2);
    assert.equal($(w, '#plan-spec-body strong')?.textContent, 'passkeys', 'the text stays during the read');
    assert.equal($(w, '#plan-spec-body').scrollTop, 40);
    give();
    await settle(); await settle();
    assert.equal($(w, '#plan-spec-body').getAttribute('aria-busy'), 'false');
    assert.equal($(w, '#plan-spec-body').scrollTop, 40);
  });
}

// Bug it catches: a file the host refuses is sent, or its refusal gives no reason.
test('Update spec refuses a file that is no Markdown text the host takes', async () => {
  const w = await openSpec(DRAFTED);
  await click(w, '#plan-spec-update');
  for (const [name, part, why] of [
    ['a.pdf', 'x', /a\.pdf is not a \.md/],
    ['a.md', 'x'.repeat(MOST + 1), /a\.md has 1,001 bytes\. A spec can have up to 1,000\./],
    ['a.md', new Uint8Array([0xff, 0xfe]), /a\.md is not UTF-8 text/],
    ['a.md', ' \n', /a\.md is empty/],
  ]) {
    await drop(w, file(w, name, [part]));
    assert.match($(w, '#plan-spec-dialog [role=alert]').textContent, why);
    assert.equal($(w, '#plan-spec-replace').disabled, true);
  }
  await drop(w, file(w, 'a.md', ['x'.repeat(MOST)]));
  assert.equal($(w, '#plan-spec-replace').disabled, false);
});

// Bug it catches: a poll closes the dialog, loses the picked file, or moves its revision so it writes over another save.
test('a refresh keeps the dialog and its file, and refuses Replace once the plan changed', async () => {
  const w = await openSpec(DRAFTED);
  await click(w, '#plan-spec-update');
  await drop(w, file(w, 'new-spec.md', ['# New text\n']));
  w.host.plan = { ...w.host.plan, planRev: 2 };
  advance(w, 31000);
  await settle(); await settle();
  assert.match($(w, '.plan-spec-picked').textContent, /new-spec\.md/);
  assert.match($(w, '#plan-spec-dialog [role=alert]').textContent, /This plan changed/);
  assert.equal($(w, '#plan-spec-replace').disabled, true);
  await click(w, '#plan-cancel');
  assert.equal($(w, '#plan-spec-dialog'), null);
});

// Bug each catches: a spec control that the host refuses stays on, or a reader who can only read loses the preview.
for (const [why, plan, access] of [
  ['the Board is read-only', DRAFTED, 'read'],
  ['filing has started', { ...DRAFTED, frozen: true }],
  ['a run is live', { ...DRAFTED, state: 'running', run: 2, live: { kind: 'chat', run: 2, alive: true, startedAt: PLAN.updated } }],
]) {
  test(`Sync and Update are off and the preview works while ${why}`, async () => {
    const w = await openSpec(plan, access);
    assert.equal($(w, '#plan-spec-sync').disabled, true);
    assert.equal($(w, '#plan-spec-update').disabled, true);
    assert.equal($(w, '#plan-spec-download').disabled, false);
    await click(w, '#plan-spec-preview');
    assert.equal($(w, '#plan-spec-body strong').textContent, 'passkeys');
  });
}

// Bug it catches: the title row of a plan made from a spec does not say so, or a plan with a draft still says it.
test('the title row shows the revision and Spec imported on a seeded plan alone', async () => {
  const w = await openSpec(SEEDED);
  assert.match($(w, '.plan-head').textContent, /fedcba987654rev 1.*Spec imported/);
  assert.doesNotMatch($(await openSpec(DRAFTED), '.plan-head').textContent, /Spec imported/);
});

const STARTED = () => [202, { plan: LINKED.id, run: 1, runId: `${LINKED.id}.1` }];
function steer(w, text) {
  $(w, '#plan-spec-steer').value = text;
  $(w, '#plan-spec-steer').dispatchEvent(new w.Event('input', { bubbles: true }));
}

// Bug it catches: a plan seeded with no seat sends none, which `plan step` refuses, or the notes are lost.
test('Surface open decisions confirms, then sends turn 1 with the notes and the Planner seat', async () => {
  const w = await openSpec(SEEDED);
  assert.equal($(w, '#plan-spec-body strong').textContent, 'passkeys', 'the preview starts open');
  assert.equal($(w, '#plan-reply'), null, 'there is no planner to reply to yet');
  steer(w, 'Focus on section 4.');
  w.host.post = STARTED;
  $(w, '#plan-spec-surface').click();
  assert.equal(w.sent.length, 0);
  assert.equal($(w, '#plan-confirm-title').textContent, 'Surface open decisions');
  await click(w, '#plan-confirm');
  assert.equal(w.sent.length, 1);
  const { url, body } = w.sent[0];
  assert.equal(url, `api/plans/${LINKED.id}/step`);
  assert.equal(body.rev, 1);
  assert.match(body.message, /^Plan from the attached spec\..*\n\nFocus on section 4\.$/);
  assert.ok(body.seat.cli && body.seat.model && body.seat.effort);
});

// Bug it catches: a first draft with notes throws on the missing Revise text, so its start is never reported.
test('Draft plan & issues confirms, then sends a direct draft run with the notes', async () => {
  const w = await openSpec(SEEDED);
  assert.match($(w, '.plan-spec-next').textContent, /draft the plan and its issues now/, 'project b has no known tracker, so none is named');
  steer(w, 'Two issues at most.');
  w.host.post = STARTED;
  $(w, '#plan-spec-draft').click();
  assert.equal(step(w), 'draft');
  assert.equal($(w, '#plan-confirm-title').textContent, 'Draft issues');
  assert.match($(w, '.plan-confirm').textContent, /from the attached spec/);
  await click(w, '#plan-confirm');
  assert.equal(w.sent[0].url, `api/plans/${LINKED.id}/draft`);
  assert.equal(w.sent[0].body.message, 'Two issues at most.');
  assert.ok(w.sent[0].body.seat.cli);
  assert.match($(w, '#plan-bar').textContent, /Started the draft of the issues of plan/);
});

// Bug it catches: the draft runs on a plan whose choices the host does not call settled (saved.decision).
test('Draft plan & issues is off until the host says the choices are settled', async () => {
  const w = await openSpec({ ...SEEDED, saved: saved({ decision: false }) });
  assert.equal($(w, '#plan-spec-draft').disabled, true);
  assert.equal($(w, '#plan-spec-surface').disabled, false);
});

// ---- Import spec on 1. Brief & Plans ----
const openBrief = (plan = SEEDED) => openHost('?repo=b#plan/brief', plan);
const SPEC_TEXT = '\uFEFF```\n# Not this\n```\n\n# Auth *redesign* #\n\nUse **passkeys**.\n';
const specFile = (w) => file(w, 'auth.md', [SPEC_TEXT]);
const png = (w) => new w.File(['p'], 'shot.png', { type: 'image/png' });
const source = (w) => $(w, '[aria-label="New plan source"] [aria-pressed=true]').textContent;
const off = (w) => ['seed', 'start'].map((id) => $(w, `#plan-${id}`).disabled);
function type(w, id, text) {
  $(w, id).value = text;
  $(w, id).dispatchEvent(new w.Event('input', { bubbles: true }));
}
async function choose(w, id, ...files) {
  Object.defineProperty($(w, id), 'files', { value: files });
  $(w, id).dispatchEvent(new w.Event('change'));
  await settle(); await settle();
}
// The host's side of a seed: planseed() saves a plan at revision 1, and a launch gives it run 1.
const seeds = (w, run) => () => {
  w.host.plan = { ...SEEDED, id: 'cccccccccccc', ...(run ? { state: 'running', run: 1, live: { kind: 'chat', run: 1, alive: true, startedAt: PLAN.updated } } : {}) };
  return run ? [202, { plan: 'cccccccccccc', run: 1, repo: 'b', url: '/' }] : [201, { plan: 'cccccccccccc', rev: 1, repo: 'b', url: '/' }];
};

// Bug it catches: a chosen spec shows no preview or facts, its title is a heading of a code block, or the tab loses the New idea brief.
test('Import spec previews a chosen file and prefills its title from the H1', async () => {
  const w = await openBrief();
  assert.deepEqual(Array.from(w.document.querySelectorAll('[aria-label="New plan source"] button'), (b) => b.textContent),
    ['New idea', 'Import spec', 'Load issue'], 'project b has no known tracker, so none is named');
  type(w, '#plan-brief', 'My idea');
  await click(w, '#plan-src-spec');
  assert.equal($(w, '#plan-import-spec-file').accept, '.md,.markdown,.txt');
  assert.match($(w, '.plan-spec-drop').textContent, /up to 1,000 bytes/);
  assert.deepEqual(off(w), [true, true]);
  await choose(w, '#plan-import-spec-file', specFile(w));
  assert.match($(w, '.plan-spec-head').textContent, /auth\.md.*62 B · 7 lines/);
  assert.equal($(w, '.plan-spec-body strong').textContent, 'passkeys');
  assert.equal($(w, '#plan-import-title').value, 'Auth *redesign*');
  assert.deepEqual(off(w), [false, false]);
  await click(w, '#plan-src-prompt');
  assert.equal($(w, '#plan-brief').value, 'My idea');
  await click(w, '#plan-src-spec');
  assert.equal($(w, '#plan-import-title').value, 'Auth *redesign*', 'the import stays too');
});

// Bug it catches: a Markdown file dropped outside the composer opens in the browser, or the drop loses its mockup or image.
test('a drop of a spec on the saved plans opens Import spec with its mockup and screenshot', async () => {
  const w = await openBrief();
  await drop(w, png(w));
  assert.equal(source(w), 'New idea', 'an image alone is a screenshot');
  assert.equal(w.document.querySelectorAll('.plan-thumb').length, 1);
  await drop(w, file(w, 'plan.markdown', ['No heading\n']), file(w, 'look.html', ['<p>Look</p>']), png(w));
  assert.equal(source(w), 'Import spec');
  assert.match($(w, '.plan-spec-head').textContent, /plan\.markdown.*Mockup: look\.html/);
  assert.equal($(w, '#plan-import-title').value, 'plan', 'with no H1 the title is the file name');
  assert.equal(w.document.querySelectorAll('.plan-thumb').length, 2);
});

// Bugs it catches: a drop on the step tabs, outside the Plan panel, opens the file in the browser, or Brief still takes
// drops after the user left it.
test('a drop of a spec on the Brief & Plans tab opens Import spec, and one on another step does not', async () => {
  const w = await openBrief();
  await dropOn(w, '#subribbon [data-sub=brief]', specFile(w));
  assert.equal(source(w), 'Import spec');
  assert.equal($(w, '#plan-import-title').value, 'Auth *redesign*');
  await click(w, '#plan-import-clear');
  await click(w, '#subribbon [data-sub=decisions]');
  assert.equal(await dropOn(w, '#subribbon [data-sub=brief]', specFile(w)), false);
  await click(w, '#subribbon [data-sub=brief]');
  assert.equal($(w, '#plan-import-title'), null);
});

// Bug it catches: the title comes from a line that the preview draws as text, not as a heading, or keeps closing hashes.
test('the title prefill takes the same H1 as the preview', async () => {
  const w = await openBrief();
  await drop(w, file(w, 'a.md', ['    # Indented code\n\n# Roadmap ##   \n']));
  assert.equal($(w, '#plan-import-title').value, 'Roadmap');
  assert.equal($(w, '.plan-spec-body .plan-md-h').textContent, 'Roadmap');
});

// Bug it catches: a "# " line in the code of a list item, which the preview draws as code, becomes the title.
test('the title prefill skips a heading in a code block that a bullet opens', async () => {
  const w = await openBrief();
  await drop(w, file(w, 'a.md', ['- ~~~sh\n  # Install\n  ~~~\n\n# Roadmap\n']));
  assert.match($(w, '.plan-spec-body li pre').textContent, /# Install/);
  assert.equal($(w, '#plan-import-title').value, 'Roadmap');
});

// Bug it catches: the title lookup draws the whole spec, and the preview then draws it a second time.
test('an import draws its spec once for the title and the preview', async () => {
  const w = await openBrief(), create = w.document.createElement.bind(w.document);
  let tables = 0;
  w.document.createElement = (tag, ...rest) => {
    if (tag === 'table') tables++;
    return create(tag, ...rest);
  };
  await drop(w, file(w, 'a.md', ['# Roadmap\n\n| A | B |\n| - | - |\n| 1 | 2 |\n']));
  assert.equal($(w, '#plan-import-title').value, 'Roadmap');
  assert.equal(w.document.querySelectorAll('.plan-spec-body table').length, 1);
  assert.equal(tables, 1);
});

// Bugs it catches: a file dropped, or an image pasted, on the open command palette changes the draft behind it, or the
// browser opens the dropped file in place of the Board.
test('a drop or a paste on the open command palette leaves the imported spec as it is', async () => {
  const w = await openBrief();
  await drop(w, specFile(w));
  $(w, '#btn-cmdk').click();
  assert.equal($(w, '#cmdk').hidden, false);
  assert.equal(await dropOn(w, '#cmdk-in', file(w, 'other.md', ['# Other\n']), png(w)), true);
  const paste = new w.Event('paste', { bubbles: true, cancelable: true });
  paste.clipboardData = { files: [png(w)] };
  $(w, '#cmdk-in').dispatchEvent(paste);
  await settle(); await settle();
  assert.equal($(w, '#plan-import-title').value, 'Auth *redesign*');
  assert.match($(w, '.plan-spec-head').textContent, /auth\.md/);
  assert.equal(w.document.querySelectorAll('.plan-thumb').length, 0);
  w.CT_OVERLAYS.close(true);
  await drop(w, file(w, 'other.md', ['# Other\n']));
  assert.equal($(w, '#plan-import-title').value, 'Other', 'the page takes drops again once the palette closes');
});

// Bugs it catches: Tab reaches Discard draft before Save to plans on a narrow page, where the row shows it last, or
// Discard draft goes first at 700.5px, where the row does not have its wide layout yet.
test('Tab goes through the actions of Import spec in the order they show at each width', async () => {
  const w = await openBrief();
  await drop(w, specFile(w));
  const order = () => Array.from($(w, '#plan-seed').parentElement.querySelectorAll('button'), (b) => b.id);
  for (const width of [700.5, 660, 390]) {
    resizeTo(w, width, 900);
    assert.deepEqual(order(), ['plan-seed', 'plan-start', 'plan-discard']);
    assert.doesNotMatch(cssAt(width), /#plan-discard\s*\{[^}]*\border:/, 'the style does not move it again');
  }
  await drop(w, file(w, 'other.md', ['# Other\n']));
  assert.deepEqual(order(), ['plan-seed', 'plan-start', 'plan-discard'], 'a form drawn on a narrow page');
  $(w, '#plan-discard').focus();
  resizeTo(w, 1280, 900);
  assert.deepEqual(order(), ['plan-discard', 'plan-seed', 'plan-start']);
  assert.equal(w.document.activeElement.id, 'plan-discard', 'the move keeps the focus');
});

// Bugs it catches: the title field cuts a long title off on a phone, or Enter breaks the title into two lines.
test('the title field wraps a long title and takes no line break from Enter', async () => {
  const w = await openBrief(), title = 'Passkey & Rotating Refresh Token Auth Redesign';
  await drop(w, file(w, 'a.md', [`# ${title}\n`]));
  const field = $(w, '#plan-import-title');
  assert.equal(field.value, title);
  assert.equal(field.tagName, 'TEXTAREA', 'an input never wraps');
  // jsdom lays nothing out, so the rule that grows the field with its text is read from the style.
  assert.match(cssAt(390), /\.plan-import-title > \.field \{[^}]*field-sizing: content/);
  const enter = new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true });
  field.dispatchEvent(enter);
  assert.equal(enter.defaultPrevented, true);
  assert.equal($(w, '.plan-confirm'), null, 'Enter alone starts nothing');
});

// Bugs it catches: a title of 80 characters pasted over two lines turns both actions off, as the line break stays or
// counts as a character, or the caret jumps from where the paste left it.
test('a line break pasted into the title is removed and keeps the actions on', async () => {
  const w = await openBrief(), title = 'a'.repeat(40) + 'b'.repeat(40);
  await drop(w, specFile(w));
  const field = $(w, '#plan-import-title');
  field.value = `${'a'.repeat(40)}\n${'b'.repeat(40)}`;
  field.setSelectionRange(51, 51);
  field.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.equal(field.value, title);
  assert.deepEqual([field.selectionStart, field.selectionEnd], [50, 50]);
  assert.deepEqual(off(w), [false, false]);
  w.host.post = seeds(w);
  await click(w, '#plan-seed');
  assert.equal(w.sent[0].body.title, title);
});

// Bug it catches: the title field cancels the key before the shortcut to start planning reads it.
for (const key of ['ctrlKey', 'metaKey']) {
  test(`Enter with ${key} in the title asks to start planning`, async () => {
    const w = await openBrief();
    await drop(w, specFile(w));
    $(w, '#plan-import-title').dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', [key]: true, bubbles: true, cancelable: true }));
    await settle();
    assert.match($(w, '.plan-confirm').textContent, /Import auth\.md and start planning/);
  });
}

// Bug it catches: a plan saved from another tab redraws the form and drops the keyboard focus from the preview.
test('the spec preview keeps the focus when the plan list changes', async () => {
  const w = await openBrief();
  await drop(w, specFile(w));
  const before = $(w, '.plan-spec-body');
  before.focus();
  w.host.plan = { ...SEEDED, title: 'Renamed in another tab', planRev: 2 };
  advance(w, 30000); await settle(); await settle();
  assert.equal(before.isConnected, false, 'the form was drawn again');
  assert.equal(w.document.activeElement, $(w, '.plan-spec-body'));
});

// Bug it catches: a file the host refuses can be sent, or its refusal gives no reason.
test('Import spec refuses a file that is no Markdown text the host takes', async () => {
  const w = await openBrief();
  await click(w, '#plan-src-spec');
  for (const [name, part, why] of [
    ['a.pdf', 'x', /a\.pdf is not a \.md/],
    ['a.md', 'x'.repeat(MOST + 1), /a\.md has 1,001 bytes\. A spec can have up to 1,000\./],
    ['a.txt', new Uint8Array([0xff, 0xfe]), /a\.txt is not UTF-8 text/],
  ]) {
    await drop(w, file(w, name, [part]));
    assert.match($(w, '.plan-spec-drop [role=alert]').textContent, why);
    assert.deepEqual(off(w), [true, true]);
  }
  await drop(w, file(w, 'a.txt', ['x'.repeat(MOST)]));
  assert.deepEqual(off(w), [false, false]);
});

// Bug it catches: Save asks to confirm, starts a paid run, sends the first title, or loses the notes that no run read.
test('Save to plans sends the spec with no confirmation and opens the plan with the notes', async () => {
  const w = await openBrief();
  await drop(w, specFile(w), file(w, 'look.html', ['<p>Look</p>']));
  for (const bad of [' ', 'x'.repeat(81)]) {
    type(w, '#plan-import-title', bad);
    assert.deepEqual(off(w), [true, true]);
    assert.match($(w, '#plan-start-error').textContent, /1 to 80 characters/);
  }
  type(w, '#plan-import-title', ' Passkeys ');
  type(w, '#plan-import-notes', 'Focus on section 4.');
  w.host.post = seeds(w);
  await click(w, '#plan-seed');
  assert.deepEqual(w.sent, [{ url: 'api/plans/seed', body: { repo: 'b', title: 'Passkeys',
    spec: { name: 'auth.md', markdown: SPEC_TEXT }, mockup: { name: 'look.html', html: '<p>Look</p>' } } }]);
  assert.equal(step(w), 'decisions');
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, 'cccccccccccc');
  assert.match($(w, '#plan-bar').textContent, /Saved auth\.md as plan cccccccccccc\. No run started\./);
  assert.equal($(w, '#plan-spec-steer').value, 'Focus on section 4.');
  await click(w, '#plan-back');
  assert.equal($(w, '.plan-import-title'), null, 'the saved import leaves the composer');
});

// Bug it catches: the paid run starts with no confirmation, or its seed has no launch, seat or notes.
test('Start planning confirms, then seeds the plan with its first run', async () => {
  const w = await openBrief();
  await drop(w, specFile(w));
  type(w, '#plan-import-notes', 'Focus on section 4.');
  assert.match($(w, '#plan-start').textContent, /Start planning → Paid run/);
  w.host.post = seeds(w, true);
  await click(w, '#plan-start');
  assert.equal(w.sent.length, 0);
  assert.match($(w, '.plan-confirm').textContent, /Import auth\.md and start planning on claude/);
  await click(w, '#plan-cancel');
  assert.equal($(w, '#plan-import-notes').value, 'Focus on section 4.', 'Cancel keeps the import');
  await click(w, '#plan-start');
  await click(w, '#plan-confirm');
  assert.equal(w.sent.length, 1);
  const { url, body } = w.sent[0];
  assert.equal(url, 'api/plans/seed');
  assert.equal(body.launch, 'step');
  assert.ok(body.seat.cli && body.seat.model && body.seat.effort);
  assert.match(body.message, /^Plan from the attached spec\..*\n\nFocus on section 4\.$/);
  assert.equal($(w, '.plan-head .plan-id-chip').textContent, 'cccccccccccc');
  assert.match($(w, '#plan-bar').textContent, /Started plan cccccccccccc, run 1\./);
});

// Bug it catches: a file still being read comes back after Clear, or Remove mockup drops the spec too.
test('Remove mockup keeps the spec, and Clear drops a file that is still being read', async () => {
  const w = await openBrief();
  await drop(w, specFile(w));
  await choose(w, '#plan-import-mockup-file', file(w, 'look.html', ['<p>Look</p>']));
  await click(w, '#plan-import-unmock');
  assert.doesNotMatch($(w, '.plan-spec-head').textContent, /look\.html/);
  assert.deepEqual(off(w), [false, false]);
  let give;
  const text = new TextEncoder().encode('<p>Late</p>');
  await drop(w, { name: 'late.html', type: 'text/html', size: text.length, arrayBuffer: () => new Promise((done) => { give = () => done(text); }) });
  assert.deepEqual(off(w), [true, true], 'nothing is sent without the mockup that is on its way');
  await click(w, '#plan-import-clear');
  give();
  await settle(); await settle();
  assert.equal($(w, '.plan-spec'), null);
  assert.deepEqual(off(w), [true, true]);
});

// Bug it catches: a reply that never came drops the import, or says that the host refused it.
test('Save keeps the import after a lost reply and says to check Saved plans', async () => {
  const w = await openBrief();
  await drop(w, specFile(w));
  w.host.post = () => [502, 'the host did not answer'];
  await click(w, '#plan-seed');
  assert.match($(w, '#plan-bar').textContent, /unknown.*Check Saved plans before you retry\./);
  assert.equal($(w, '#plan-import-title').value, 'Auth *redesign*');
  assert.deepEqual(off(w), [false, false]);
});

// Bug it catches: a seeded plan reads as Decisions 0/0 on its card, or a plan with decisions still reads as imported.
test('a saved plan made from a spec shows Spec imported with its file and size', async () => {
  const w = await openBrief();
  assert.match($(w, '.saved-card-meta').textContent, /Spec imported.*spec: auth-redesign-spec\.md \(18\.4 KiB\)/);
  const later = await openBrief({ ...SEEDED, decisions: [{ id: 'D-01', title: 'Store', chosen: 'A', options: [{ id: 'A', name: 'Files' }, { id: 'B', name: 'SQLite' }] }] });
  assert.match($(later, '.saved-card-meta').textContent, /Decisions 1\/1/);
  assert.doesNotMatch($(later, '.saved-card-meta').textContent, /Spec imported/);
});
