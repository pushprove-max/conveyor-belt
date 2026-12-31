// SPDX-License-Identifier: Apache-2.0
// Health's rows through a redraw, a tick and a project change (panels/health.js, parts/health-steps.js): what one
// draw or one answer gave stays true until the data it came from changes.
// Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { panel, full, cases, settle, tick, iso, next, T0 } from './dashboard-view.helpers.mjs';
import { healthPage as page, aliveBeat as beat, two, showAt, dd } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const health = (d) => d.panels.health.data;

test('Health shows a stale issue queue as a fault with the last read and GitHub error', () => {
  const d = full();
  health(d).records[0].queueError = 'Last queue read at 2026-11-10T11:50:00Z. HTTP 503';
  const row = dd(page(d), 'Issue queue');
  assert.ok(row.querySelector('.chip-bad'));
  assert.match(row.textContent, /2026-11-10T11:50:00Z.*HTTP 503/);
});

// A stopped check must stay visible even when the landing itself succeeded.
test('Health names the stopped checks after landing', () => {
  const d = full();
  health(d).records[0].postCheckError = 'The run on abc stopped (exit 137).';
  const w = page(d);
  assert.match(dd(w, 'Checks after landing').textContent, /abc stopped \(exit 137\)/);
});

// Bug it catches: after Record test times answered Done, the redraw built the button enabled again while the plan
// it applied was still the one drawn, so a second press sent it again and its refusal replaced Done.
test('Record test times stays greyed after Done while the same plan is drawn, and Done stays', async () => {
  const d = full();
  Object.assign(health(d).records[0], { untimed: 2, timesPlan: { kind: 'any' } });
  const w = page(d);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('the card is filed') };
  const button = () => panel(w, 'health').querySelector('[data-act="record-times"]');
  button().click();
  await settle(); await settle();
  assert.match(dd(w, 'Test times').textContent, /Done: the card is filed/);
  assert.equal(button().disabled, true, 'the button is greyed while the plan it applied is drawn');
  button().click();
  await settle(); await settle();
  assert.equal(w.posts.filter((p) => p.url === 'control').length, 1, 'a second press sent the plan again');
  assert.match(dd(w, 'Test times').textContent, /Done: the card is filed/);
  // A new Health read with another plan: the button works again.
  const d2 = full();
  Object.assign(health(d2).records[0], { untimed: 2, timesPlan: { kind: 'card', file: 'tools/times.sh' } });
  next(w, d2);
  assert.equal(button().disabled, false, 'a new plan enables the button');
});

// Bug it catches (#4644 slice 4): Record test times only disabled its button with no action word while pending,
// and Dismiss showed no Dismissing progress or Dismissed toast when the note row disappeared.
test('Health: Record test times and Plugin problems Dismiss show action-specific feedback and toast', async () => {
  const d = full();
  Object.assign(health(d).records[0], { untimed: 1, timesPlan: { kind: 'any' } });
  const line = '- 2026-11-09T12:00:00Z · card c1 · toast problem';
  health(d).pluginBugs = [{ repo: 'sample', projects: ['sample'], count: 1, file: '$HOME/.conveyor/sample/plugin-bugs.md', url: 'plugin-bugs/sample.md',
    notes: [{ line, text: 'toast problem', at: iso(T0), card: 'c1' }] }];
  const w = page(d);
  let resTimes, resDismiss;
  w.replies = {
    control: { ok: true, status: 200, text: () => new Promise((r) => { resTimes = r; }) },
    'plugin-dismiss': { ok: true, status: 200, text: () => new Promise((r) => { resDismiss = r; }) },
  };
  const timesBtn = () => panel(w, 'health').querySelector('[data-act="record-times"]');
  timesBtn().click();
  await settle();
  assert.match(timesBtn().textContent, /Recording/, 'Record test times shows Recording');
  assert.ok(timesBtn().classList.contains('is-run'), 'Record test times has is-run');
  resTimes('the card is filed');
  await settle(); await settle();
  assert.match(timesBtn().textContent, /✓ Recorded/, 'Record test times turns green with Recorded');
  assert.equal(timesBtn().disabled, true, 'Record test times stays disabled for the same plan');

  const dismissBtn = () => panel(w, 'health').querySelector('[data-act="plugin-dismiss"]');
  dismissBtn().click();
  await settle();
  assert.match(dismissBtn().textContent, /Dismissing/, 'Dismiss shows Dismissing');
  resDismiss('ok');
  await settle(); await settle();
  assert.match(w.document.getElementById('toast-stack').textContent, /Dismissed/, 'toast reports Dismissed after row leaves');
});

// Bug it catches (E1): clicking Try again on File the issue after a 422+accept and a 502 refusal fired both
// addEventListener and onRetry, sending two POSTs and keeping the stale pre-422 remaining closure.
test('Health: File the issue Try again sends one POST with fresh accepted hits after 422', async () => {
  const d = full();
  const line = '- 2026-11-09T12:00:00Z · card c1 · file retry problem';
  health(d).pluginBugs = [{ repo: 'sample', projects: ['sample'], count: 1, file: '$HOME/.conveyor/sample/plugin-bugs.md', url: 'plugin-bugs/sample.md',
    notes: [{ line, text: 'file retry problem', at: iso(T0), card: 'c1' }] }];
  const w = page(d);
  const hit = { field: 'title', line: 1, start: 0, end: 10, kind: 'private term', text: 'SecretWord' };
  const filePosts = () => w.posts.filter((p) => p.url === 'plugin-file');
  w.replies = {
    'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: 'SecretWord broke', body: 'Details', repo: 'example/conveyor-belt' })) },
    'plugin-file': { ok: false, status: 422, text: () => Promise.resolve(JSON.stringify({ error: 'privacy hit', hits: [hit] })) },
  };
  panel(w, 'health').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();
  const sendBtn = () => panel(w, 'health').querySelector('[data-act="plugin-file"]');
  sendBtn().click();
  await settle(); await settle();
  const acceptBtn = panel(w, 'health').querySelector('[data-act="plugin-hit-toggle"]');
  assert.ok(acceptBtn, '422 privacy hit offers Accept');
  acceptBtn.click();
  await settle();
  // First click after accepting hits sends the accepted list and gets 502.
  w.replies['plugin-file'] = { ok: false, status: 502, text: () => Promise.resolve('github down') };
  sendBtn().click();
  await settle(); await settle();
  assert.equal(sendBtn().textContent, 'Try again');
  assert.equal(filePosts().length, 2);
  // Try again must send exactly one POST with the fresh accepted hit (not stale empty remaining).
  sendBtn().click();
  await settle(); await settle();
  assert.equal(filePosts().length, 3, 'Try again sends exactly one plugin-file POST');
  assert.ok(Array.isArray(filePosts()[2].body.accepted) && filePosts()[2].body.accepted.length === 1, 'Try again sends fresh accepted hit');
});

// Bug it catches (E5): health-steps.startFb omitted multiRepo: true, so acting on a second project under All
// projects while currentRepo() returned another project skipped button sync and popped a toast on screen.
test('Health: startFb sets multiRepo so actions on another project keep Try again with no toast', async () => {
  const d = full();
  health(d).records.push({ ...health(d).records[0], repo: 'beta' });
  const line = '- 2026-11-09T12:00:00Z · card c1 · beta problem';
  health(d).pluginBugs = [{ repo: 'beta', projects: ['beta'], count: 1, file: '$HOME/.conveyor/beta/plugin-bugs.md', url: 'plugin-bugs/beta.md',
    notes: [{ line, text: 'beta problem', at: iso(T0), card: 'c1' }] }];
  const w = page(d, '?tab=telemetry&view=health&repo=sample');
  assert.equal(w.CT_OVERLAYS.currentRepo(), 'sample');
  w.replies = { 'plugin-dismiss': { ok: false, status: 502, text: () => Promise.resolve('refused') } };
  const btn = () => panel(w, 'health').querySelector('[data-act="plugin-dismiss"]');
  btn().click();
  await settle(); await settle();
  const st = w.ACT_FEEDBACK.stateOf(btn().dataset.focus);
  assert.equal(st.multiRepo, true, 'health-steps.startFb sets multiRepo: true');
  assert.equal(btn().textContent, 'Try again', 'Dismiss keeps Try again on redraw');
  assert.equal(w.document.getElementById('toast-stack')?.textContent || '', '', 'no spurious toast while button is visible');
});

// The Plugin problems notes of two projects, one each.
function plugins(d) {
  const note = (repo) => ({ line: `- 2026-11-09 ${repo} note`, text: `${repo} note`, at: iso(T0), card: '-' });
  health(d).pluginBugs =['sample', 'widgetshop'].map((repo) => ({ repo, projects: [repo], count: 1, file: `$HOME/.conveyor/${repo}/plugin-bugs.md`,
    url: `plugin-bugs/${repo}.md`, notes: [note(repo)] }));
  health(d).records.push({ ...health(d).records[0], repo: 'widgetshop' });
  return d;
}
const noteRow = (w, text) => Array.from(panel(w, 'health').querySelectorAll('dl.checks .plugin-problems li.row')).find((li) => li.textContent.includes(text));
const pluginCheckRow = (w, label = 'Plugin problems') => Array.from(panel(w, 'health').querySelectorAll('dl.checks')).find((dl) => dl.querySelector(`dt[data-check="${label}"]`));

// Bug it catches (#4615): the Plugin problems Health Checks row showed only a count and file path while the notes,
// help text, File on GitHub and Dismiss lived in a separate section at the bottom of the page.
test('Plugin problems notes, buttons, help line and results live inside their Health Checks row with no separate section', async () => {
  const d = full();
  const line = '- 2026-11-09T12:00:00Z · card c1 · single sample problem';
  health(d).pluginBugs = [{
    repo: 'sample',
    projects: ['sample'],
    count: 1,
    file: '$HOME/.conveyor/sample/plugin-bugs.md',
    url: 'plugin-bugs/sample.md',
    notes: [{ line, text: 'single sample problem', at: iso(T0), card: 'c1' }],
  }];
  const w = page(d);
  const root = panel(w, 'health');
  assert.equal(root.querySelector('section.plugin-problems'), null, 'no separate Plugin Problems section');
  assert.doesNotMatch(root.textContent, /Plugin Problems \(/, 'no separate Plugin Problems heading');
  const row = pluginCheckRow(w);
  assert.ok(row, 'Plugin problems row exists in Health Checks');
  assert.equal(row.closest('details.checks-fine'), null, 'warning row is outside the fine fold');
  assert.equal(row.querySelectorAll('.plugin-problems li.row').length, 1, 'row holds the note');
  assert.match(row.textContent, /single sample problem/);
  assert.match(row.textContent, /File on GitHub shows the issue first/);
  assert.ok(row.querySelector('[data-act="plugin-file-open"]'), 'File on GitHub button inside the row');
  assert.ok(row.querySelector('[data-act="plugin-dismiss"]'), 'Dismiss button inside the row');
  assert.equal(root.textContent.split('single sample problem').length - 1, 1, 'note text appears once on the page');
  const pathLink = row.querySelector('.plugin-problems > .plugin-file-path:last-child a');
  assert.ok(pathLink && pathLink.textContent === '$HOME/.conveyor/sample/plugin-bugs.md', 'file path link sits at the end of the row');
  assert.equal(pathLink.getAttribute('href'), 'plugin-bugs/sample.md');

  // Dismiss failure shows inside the row and sends the exact plugin-dismiss payload.
  w.replies = { 'plugin-dismiss': { ok: false, status: 500, text: () => Promise.resolve('disk full') } };
  row.querySelector('[data-act="plugin-dismiss"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.find((p) => p.url === 'plugin-dismiss').body, { file: '$HOME/.conveyor/sample/plugin-bugs.md', line });
  assert.match(pluginCheckRow(w).textContent, /Not dismissed: disk full\./);

  // Filing sends plugin-preview and plugin-file with the same payloads and keeps the result visible after the file leaves pluginBugs.
  w.replies = {
    'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: 'Fix problem', body: 'Body text', repo: 'example/conveyor-belt' })) },
    'plugin-file': { ok: true, status: 200, text: () => Promise.resolve('https://github.com/example/conveyor-belt/issues/42') },
  };
  pluginCheckRow(w).querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.find((p) => p.url === 'plugin-preview').body, { file: '$HOME/.conveyor/sample/plugin-bugs.md', line });
  pluginCheckRow(w).querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.posts.find((p) => p.url === 'plugin-file').body, { file: '$HOME/.conveyor/sample/plugin-bugs.md', line, title: 'Fix problem', body: 'Body text' });
  const afterFile = pluginCheckRow(w);
  assert.ok(afterFile, 'row stays visible with the filed result when no note is left');
  assert.equal(afterFile.closest('details.checks-fine'), null, 'filed result stays outside the fine fold');
  assert.match(afterFile.querySelector('.plugin-filed').textContent, /Filed "Fix problem" as https:\/\/github\.com\/example\/conveyor-belt\/issues\/42/);
  // A subsequent snapshot removing the file from pluginBugs still keeps the filed result until reload.
  const dAfter = full();
  health(dAfter).pluginBugs = [];
  next(w, dAfter);
  const afterSnap = pluginCheckRow(w);
  assert.ok(afterSnap, 'row stays visible after snapshot drops the empty file');
  assert.equal(afterSnap.closest('details.checks-fine'), null, 'filed result still stays outside the fine fold after snapshot');
  assert.equal(afterSnap.dataset.level, 'ok');
  assert.match(afterSnap.querySelector('.plugin-filed').textContent, /issues\/42/);
  assert.equal(afterSnap.querySelector('.plugin-file-path a').textContent, '$HOME/.conveyor/sample/plugin-bugs.md');

  // Multi-project rows keep each project's notes and results separate; partial dismiss stays visible with warn level, clean dismiss drops the row.
  const dTwo = plugins(two());
  const wTwo = page(dTwo);
  const sampleRow = pluginCheckRow(wTwo, 'Plugin problems (sample)');
  const widgetRow = pluginCheckRow(wTwo, 'Plugin problems (widgetshop)');
  assert.ok(sampleRow && widgetRow, 'each project has its own Health Checks row');
  assert.match(sampleRow.textContent, /sample note/);
  assert.doesNotMatch(sampleRow.textContent, /widgetshop note/);
  assert.match(widgetRow.textContent, /widgetshop note/);
  assert.doesNotMatch(widgetRow.textContent, /sample note/);
  wTwo.replies = { 'plugin-dismiss': { ok: false, status: 502, text: () => Promise.resolve('dismissed here, but ssh failed') } };
  sampleRow.querySelector('[data-act="plugin-dismiss"]').click();
  await settle(); await settle();
  const dTwoAfter = plugins(two());
  health(dTwoAfter).pluginBugs = [health(dTwoAfter).pluginBugs[1]];
  next(wTwo, dTwoAfter);
  showAt(wTwo, 'widgetshop');
  assert.equal(pluginCheckRow(wTwo, 'Plugin problems (sample)'), undefined, 'sample warning does not leak into widgetshop view');
  assert.match(pluginCheckRow(wTwo).textContent, /widgetshop note/);
  showAt(wTwo, 'sample');
  const sampleWarn = pluginCheckRow(wTwo);
  assert.ok(sampleWarn && sampleWarn.dataset.level === 'warn', 'partial dismiss keeps warn row visible on its own project');
  assert.match(sampleWarn.querySelector('.plugin-filed').textContent, /Dismissed here, but ssh failed\./);
  // Clean dismiss on widgetshop's only note drops its row when no filed result remains.
  showAt(wTwo, 'widgetshop');
  wTwo.replies = { 'plugin-dismiss': { ok: true, status: 200, text: () => Promise.resolve('ok') } };
  pluginCheckRow(wTwo).querySelector('[data-act="plugin-dismiss"]').click();
  await settle(); await settle();
  assert.equal(pluginCheckRow(wTwo), undefined, 'cleanly dismissed last note removes the row');
});

// Bug it catches: the filed list read the title field again after the answer, so an edit made while the request was
// out showed a title that was never filed.
test('the filed link shows the title that was sent, not one typed during the request', async () => {
  const w = page(plugins(two()));
  w.replies = { 'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: 'Sent title', body: 'b', repo: 'example/conveyor-belt' })) } };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();
  let answer;
  w.replies['plugin-file'] = new Promise((r) => { answer = r; });
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  const title = panel(w, 'health').querySelector('input.plugin-title');
  title.value = 'Typed after the send';
  answer({ ok: true, status: 200, text: () => Promise.resolve('https://github.com/example/conveyor-belt/issues/5') });
  await settle(); await settle(); await settle();
  assert.equal(w.posts.find((p) => p.url === 'plugin-file').body.title, 'Sent title');
  assert.match(panel(w, 'health').querySelector('.plugin-filed').textContent, /Filed "Sent title" as/);
});

// Bug it catches: the dismissed and previewed notes were pruned against the notes of the project shown, so showing
// another project and coming back brought a dismissed note back and lost the preview's edits.
test('a dismissed note and an edited preview of one project stay after another project is shown', async () => {
  const d = plugins(two());
  health(d).pluginBugs[0].notes.push({ line: '- 2026-11-09 sample second', text: 'sample second', at: iso(T0), card: '-' });
  health(d).pluginBugs[0].count = 2;
  const w = page(d);
  w.replies = { 'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: 'T', body: 'b', repo: 'example/conveyor-belt' })) } };
  showAt(w, 'sample');
  noteRow(w, 'sample note').querySelector('[data-act="plugin-dismiss"]').click();
  noteRow(w, 'sample second').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();
  panel(w, 'health').querySelector('input.plugin-title').value = 'Edited title';
  showAt(w, 'widgetshop');
  assert.ok(noteRow(w, 'widgetshop note'), 'the other project shows its own note');
  showAt(w, 'sample');
  assert.equal(noteRow(w, 'sample note'), undefined, 'the dismissed note came back');
  const title = panel(w, 'health').querySelector('input.plugin-title');
  assert.equal(title && title.value, 'Edited title', 'the preview and its edit were lost');
});

// Bug it catches (#4012): Health showed File on GitHub for a note already filed as `conveyor-belt #3988, held for your
// release. · evidence: ...`; it must hide the button for that note and `filed as #449` while keeping it for another
// repository's issue and a plain mention without `filed as`.
test('File on GitHub is hidden for filed conveyor-belt and plain issues, kept for other repos and mentions', () => {
  const d = full();
  const notes = [
    ['plugin-3988', 'bug, filed as conveyor-belt #3988, held for your release. · evidence: conveyor/lib/testrun.sh:767', false],
    ['plain-449', 'bug, filed as #449 · evidence: one.log', false],
    ['other-12', 'bug, filed as other-repo #12 · evidence: one.log', true],
    ['mention-3988', 'see conveyor-belt #3988 for context · evidence: one.log', true],
  ];
  health(d).pluginBugs = [{
    repo: 'sample',
    projects: ['sample'],
    count: notes.length,
    file: '$HOME/.conveyor/sample/plugin-bugs.md',
    url: 'plugin-bugs/sample.md',
    notes: notes.map(([tag, body]) => ({ line: `- 2026-12-23T15:00:00Z · card c1 · ${tag}: ${body}`, text: `${tag}: ${body}`, at: iso(T0), card: 'c1' })),
  }];
  const w = page(d);
  for (const [tag, , shown] of notes) {
    const row = noteRow(w, tag);
    assert.ok(row, `row for ${tag} is missing`);
    assert.equal(Boolean(row.querySelector('[data-act="plugin-file-open"]')), shown, `File on GitHub visibility for ${tag}`);
  }
});

// Bug it catches (#4010): the plugin problem preview showed no per-hit rows with marked text, no Change it jump that
// focuses and selects the match, and did not clear fixed rows and file on the next check after an edit.
test('plugin preview shows hit rows, Change it selects the match, and re-check clears rows then files', async () => {
  const AT = '@', H = '/home', tok = 'sk-' + 'd'.repeat(24);
  const email = `bob${AT}gmail.com`, home = `${H}/alice`;
  const titleInit = 'fix SecretWord bug';
  const bodyInit = `contact ${email}\npath ${home}\nkey ${tok}`;
  const w = page(plugins(two()));
  w.replies = {
    'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title: titleInit, body: bodyInit, repo: 'example/conveyor-belt' })) },
  };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();

  const hits1 = [
    { field: 'title', line: 1, start: 4, end: 14, text: 'SecretWord', kind: 'private term' },
    { field: 'body', line: 1, start: 8, end: 8 + email.length, text: email, kind: 'email' },
    { field: 'body', line: 2, start: 5, end: 5 + home.length, text: home, kind: 'home path' },
    { field: 'body', line: 3, start: 4, end: 4 + tok.length, text: tok, kind: 'token' },
  ];
  w.replies['plugin-file'] = { ok: false, status: 422, text: () => Promise.resolve(JSON.stringify({ error: 'nothing was filed: the privacy check found 4 hits', hits: hits1 })) };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();

  const rows1 = () => Array.from(panel(w, 'health').querySelectorAll('.plugin-hits .plugin-hit'));
  assert.equal(rows1().length, 4, 'four hit rows rendered');
  assert.equal(panel(w, 'health').querySelector('.plugin-filed'), null, 'nothing was filed');
  assert.equal(rows1()[0].querySelector('mark').textContent, 'SecretWord');
  assert.equal(rows1()[1].querySelector('mark').textContent, email);
  assert.equal(rows1()[2].querySelector('mark').textContent, home);
  assert.equal(rows1()[3].querySelector('mark').textContent, tok);
  assert.ok(rows1()[3].classList.contains('plugin-hit-token'), 'token hit styled as token');

  // Change it on title hit focuses input and selects SecretWord.
  rows1()[0].querySelector('[data-act="plugin-hit-change"]').click();
  const titleEl = panel(w, 'health').querySelector('input.plugin-title');
  assert.equal(w.document.activeElement, titleEl);
  assert.equal(titleEl.value.slice(titleEl.selectionStart, titleEl.selectionEnd), 'SecretWord');

  // Change it on body line 2 hit focuses textarea and selects the home path.
  rows1()[2].querySelector('[data-act="plugin-hit-change"]').click();
  const bodyEl = panel(w, 'health').querySelector('textarea.plugin-body');
  assert.equal(w.document.activeElement, bodyEl);
  assert.equal(bodyEl.value.slice(bodyEl.selectionStart, bodyEl.selectionEnd), home);

  // Edit line 1 shorter without redrawing (E1): Change it on line 2 still selects the home path.
  bodyEl.value = `contact x\npath ${home}\nkey ${tok}`;
  rows1()[2].querySelector('[data-act="plugin-hit-change"]').click();
  assert.equal(bodyEl.value.slice(bodyEl.selectionStart, bodyEl.selectionEnd), home);

  // A corrected field removes its row without submitting the other hits to the server.
  bodyEl.value = bodyInit;
  titleEl.value = 'fix generic bug';
  titleEl.dispatchEvent(new w.Event('input'));
  assert.equal(rows1().length, 3, 'fixed private term row cleared after editing');
  assert.ok(noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').disabled);
  assert.doesNotMatch(panel(w, 'health').querySelector('.plugin-hits').textContent, /SecretWord/);

  // Edit body and re-submit: clean check files the issue with the new text.
  bodyEl.value = 'clean body';
  bodyEl.dispatchEvent(new w.Event('input'));
  w.replies['plugin-file'] = { ok: true, status: 200, text: () => Promise.resolve('https://github.com/example/conveyor-belt/issues/9') };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();
  const lastPost = w.posts.filter((p) => p.url === 'plugin-file').at(-1).body;
  assert.deepEqual([lastPost.title, lastPost.body], ['fix generic bug', 'clean body']);
  assert.match(panel(w, 'health').querySelector('.plugin-filed').textContent, /Filed "fix generic bug" as/);
});

// Bug it catches (#4010 slice 2): non-token rows lacked Accept/Accepted/Undo, token rows showed Accept, File the issue
// did not submit accepted (field, kind, text) triples, or a 422 with a new hit lost earlier accept state.
test('plugin preview supports Accept/Undo on non-token rows, hides Accept on tokens, and submits accepted hits', async () => {
  const AT = '@', H = '/home', tok = 'sk-' + 'e'.repeat(24);
  const email = `alice${AT}gmail.com`, email2 = `bob${AT}gmail.com`, home = `${H}/alice`;
  const title = 'fix SecretWord';
  const body = `contact ${email}\npath ${home}\nkey ${tok}`;
  const w = page(plugins(two()));
  w.replies = {
    'plugin-preview': { ok: true, status: 200, text: () => Promise.resolve(JSON.stringify({ title, body, repo: 'example/conveyor-belt' })) },
  };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file-open"]').click();
  await settle(); await settle();

  const hits = [
    { field: 'title', line: 1, start: 4, end: 14, text: 'SecretWord', kind: 'private term' },
    { field: 'body', line: 1, start: 8, end: 8 + email.length, text: email, kind: 'email' },
    { field: 'body', line: 2, start: 5, end: 5 + home.length, text: home, kind: 'home path' },
    { field: 'body', line: 3, start: 4, end: 4 + tok.length, text: tok, kind: 'token' },
  ];
  w.replies['plugin-file'] = { ok: false, status: 422, text: () => Promise.resolve(JSON.stringify({ error: 'nothing was filed: the privacy check found 4 hits', hits })) };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();
  // Bug it catches (F2): suppressing .warn-note whenever ACT_FEEDBACK.isActive(fbKey) hid the 422 refusal completely while File the issue was disabled.
  assert.match(panel(w, 'health').querySelector('.warn-note')?.textContent || '', /privacy check found 4 hits/, '422 refusal reason visible while blocked');
  assert.equal(panel(w, 'health').querySelector('.af-why'), null, 'disabled button does not duplicate refusal in .af-why');

  const rows = () => Array.from(panel(w, 'health').querySelectorAll('.plugin-hits .plugin-hit'));
  const toggleOf = (row) => row.querySelector('[data-act="plugin-hit-toggle"]');
  assert.equal(toggleOf(rows()[0]).textContent, 'Accept');
  assert.equal(toggleOf(rows()[1]).textContent, 'Accept');
  assert.equal(toggleOf(rows()[2]).textContent, 'Accept');
  assert.equal(toggleOf(rows()[3]), null, 'token hit must have no Accept button');

  // Accept then Undo switches back cleanly and keeps keyboard focus on the row's toggle button (E4).
  toggleOf(rows()[0]).focus();
  toggleOf(rows()[0]).click();
  assert.match(rows()[0].textContent, /Accepted/);
  assert.equal(toggleOf(rows()[0]).textContent, 'Undo');
  assert.equal(toggleOf(rows()[0]).getAttribute('aria-pressed'), 'true');
  assert.equal(w.document.activeElement, toggleOf(rows()[0]), 'focus stays on toggle after Accept');
  toggleOf(rows()[0]).click();
  assert.equal(toggleOf(rows()[0]).textContent, 'Accept');
  assert.equal(toggleOf(rows()[0]).getAttribute('aria-pressed'), 'false');
  assert.equal(w.document.activeElement, toggleOf(rows()[0]), 'focus stays on toggle after Undo');

  // Accept all three non-token rows, remove the token, and add a new email -> 422 keeps accepted state and shows new row.
  toggleOf(rows()[0]).click();
  toggleOf(rows()[1]).click();
  toggleOf(rows()[2]).click();
  const bodyEl = panel(w, 'health').querySelector('textarea.plugin-body');
  const bodyWithNew = `contact ${email}\npath ${home}\n${email2}`;
  const fileButton = () => noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]');
  assert.ok(fileButton().disabled, 'accepting every warning must not unblock a token');
  bodyEl.value = bodyWithNew;
  bodyEl.dispatchEvent(new w.Event('input'));
  assert.equal(fileButton().disabled, false, 'the server can check the edited text once the token is gone');
  assert.equal(panel(w, 'health').querySelector('.warn-note'), null, 'clearing blocked hands refusal text to .af-why without duplication');
  assert.match(panel(w, 'health').querySelector('.af-why')?.textContent || '', /privacy check found 4 hits/);
  const newHit = { field: 'body', line: 3, start: 0, end: email2.length, text: email2, kind: 'email' };
  w.replies['plugin-file'] = {
    ok: false, status: 422,
    text: () => Promise.resolve(JSON.stringify({ error: 'nothing was filed: the privacy check found 1 unaccepted hit', hits: [...hits.slice(0, 3), newHit] })),
  };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();
  const sent1 = w.posts.filter((p) => p.url === 'plugin-file').at(-1).body;
  assert.deepEqual(sent1.accepted, [
    { field: 'title', kind: 'private term', text: 'SecretWord' },
    { field: 'body', kind: 'email', text: email },
    { field: 'body', kind: 'home path', text: home },
  ]);
  assert.equal(rows().length, 4);
  assert.equal(toggleOf(rows()[0]).textContent, 'Undo', 'earlier accept stayed Accepted');
  assert.equal(toggleOf(rows()[3]).textContent, 'Accept', 'new hit row starts unaccepted');

  // Accept the new row; a non-422 failure (502) keeps every accept so retry sends all four triples (E3).
  assert.ok(fileButton().disabled, 'a new warning blocks filing until reviewed');
  toggleOf(rows()[3]).click();
  assert.equal(fileButton().disabled, false);
  w.replies['plugin-file'] = { ok: false, status: 502, text: () => Promise.resolve('nothing was filed: gh failed') };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();
  assert.equal(rows().length, 4, 'non-422 failure keeps hit rows');
  assert.ok(rows().every((r) => toggleOf(r).textContent === 'Undo'), 'non-422 failure keeps all accepts');
  assert.match(panel(w, 'health').querySelector('.af-why').textContent, /gh failed/);

  // Retry after 502 -> files successfully with all four accepted triples intact.
  w.replies['plugin-file'] = { ok: true, status: 200, text: () => Promise.resolve('https://github.com/example/conveyor-belt/issues/11') };
  noteRow(w, 'sample note').querySelector('[data-act="plugin-file"]').click();
  await settle(); await settle(); await settle();
  const sent2 = w.posts.filter((p) => p.url === 'plugin-file').at(-1).body;
  assert.equal(sent2.accepted.length, 4);
  assert.match(panel(w, 'health').querySelector('.plugin-filed').textContent, /Filed "fix SecretWord" as/);
});

// Bug it catches (#2628's issue for the Flaky row, left in the Last push row): a failing push's whole log was drawn
// into its closed "Show output" on every draw.
test('a closed Last push Show output holds no output rows until it is opened', () => {
  const d = full();
  const log = Array.from({ length: 23 }, (_, i) => `src/a.ts(${i + 1},1): error TS2322: Type 'x' is not assignable.`).join('\n');
  Object.assign(health(d).records[0], { pushFailingSince: iso(T0 - 600000), pushError: { kind: 'check', check: 'tsc', reason: log } });
  const w = page(d);
  const box = () => dd(w, 'Last push').querySelector(':scope > details.output');
  assert.ok(box(), 'the row has its Show output');
  assert.equal(box().querySelectorAll('li.output-line').length, 0, 'the closed box holds the log');
  box().open = true;
  box().dispatchEvent(new w.Event('toggle'));
  assert.equal(box().querySelectorAll('li.output-line').length, 23, 'the opened box shows each line');
  assert.equal(box().open, true, 'the box stays open after its draw');
});

test('Last push shows the read error instead of crashing on a null landing list', () => {
  const d = full();
  Object.assign(health(d).records[0], { unpushed: null, pushing: { unknown: 'Cannot read push records' } });
  assert.match(dd(page(d), 'Last push').textContent, /Cannot read push records/);
});

// Bug it catches: Health's Last push pair skipped the rule of a push in progress (pushPair read it for the Board's
// own pair only, and Health's records had no pushing), so its Push landed and Push now stayed on during a live push.
// Its Dashboard code row then still said to click the greyed pair twice.
test('a Last push row greys Push landed and Push now while a push is under way', () => {
  const d = full();
  Object.assign(health(d).records[0], { steered: true, unpushed: [{ card: 'c5-7', issue: 7, name: '#7', since: iso(T0 - 600000) }],
    pushing: { pid: 42, since: iso(T0 - 60000), sha: 'abc1234def01', stage: 'hook', stale: false } });
  health(d).host.local = true;
  health(d).update = { error: 'main is ahead of origin/main', ahead: 2, head: 'abc1234' };
  // With the Board's panel file too: its part (parts/board-push.js) gives Health the pair (DASH_APP.pushPair).
  const w = page(d, { list: ['health', 'board'] });
  for (const name of ['Last push', 'Dashboard code']) {
    const row = dd(w, name);
    const btn = (t) => Array.from(row.querySelectorAll('button')).find((b) => b.textContent === t);
    assert.ok(btn('Push now') && btn('Push landed'), `${name} has its pair: ${row.textContent}`);
    assert.deepEqual([btn('Push landed').disabled, btn('Push now').disabled], [true, true], `${name}: both buttons are off`);
    assert.match(row.textContent, /a push is under way for this project/);
    assert.doesNotMatch(row.textContent, /click (Push landed|Push now)/, `${name} says to click a greyed button: ${row.textContent}`);
  }
});

// Bug it catches (#3227): a Board the plugin installed drew the project's unpushed commits as its own code "Not
// updated", with "Push main to origin/main by hand", though no push of the project updates it. A checkout's record
// (error and ahead, no install) still draws as before.
test('Dashboard code of an installed Board says Installed with no next step; a checkout record still says Not updated', () => {
  const d = full();
  health(d).update = { checkedAt: iso(T0), head: null, error: null, ahead: null, moved: null, install: '0123456789ab' };
  let row = dd(page(d), 'Dashboard code');
  assert.match(row.textContent, /Installed/);
  assert.match(row.textContent, /The Board runs from the plugin's install 0123456789ab\./);
  assert.doesNotMatch(row.textContent, /Not updated|origin\/main|Next|brought forward/, row.textContent);
  assert.equal(row.querySelectorAll('button').length, 0, 'no Push landed or Push now pair');
  health(d).update = { error: 'main has 2 commit(s) that origin/main does not; it is left as it is', ahead: 2, head: 'abc1234' };
  row = dd(page(d), 'Dashboard code');
  assert.match(row.textContent, /Not updated/);
  assert.match(row.textContent, /main has 2 commits that origin\/main does not\. The Board updates itself after they are pushed\./);
  assert.match(row.textContent, /Push main to origin\/main by hand/);
});

const dataRow = (w) => dd(w, 'Age of the data on this page');

test('the Data warning keeps its advice off the row when a heartbeat redraws it', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0), since: null, error: null };
  const w = page(d);
  assert.equal(dataRow(w).querySelector('.check-next'), null);
  beat(w, iso(w.clock));
  tick(w, 1000);
  assert.match(dataRow(w).querySelector('.chip').title, /open its live feed again/);
  assert.equal(dataRow(w).querySelector('.check-next'), null);
});

// Bug it catches: when alive.js dropped an expired heartbeat, the age jumped back to data.js's heardAt, the time of
// the last content line, which is older than the last beat.
test('the Data row counts from the last heartbeat after alive.js drops it', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0 - 600000), since: null, error: null };
  const w = page(d);
  beat(w, iso(w.clock));
  tick(w, 1000);
  w.clock += 200000;
  beat(w, null);
  tick(w, 1000);
  const age = dataRow(w).querySelector('.chip').textContent;
  assert.match(age, /^3 min/, `the age counts from the last beat 201 s before, not from the content line 10 minutes before it: ${age}`);
});

// Bug it catches: the rebuilding note's Behind was the lag counted when stream.json was written, so between two
// writes it kept the same minutes. It counts from keptAt.
test('the rebuilding note ages between stream writes', () => {
  const d = full();
  health(d).stream = { live: true, heardAt: iso(T0), since: null, error: null, rebuilding: [{ repo: 'sample', lag: 120, keptAt: iso(T0 - 120000) }] };
  const w = page(d);
  beat(w, iso(w.clock));
  tick(w, 1000);
  const behind = () => dataRow(w).querySelector('.fact-measure .fact-value').textContent.trim();
  assert.equal(behind(), '2m');
  w.clock += 180000;
  beat(w, iso(w.clock));
  tick(w, 1000);
  assert.equal(behind(), '5m', 'Behind kept the lag of the last write');
});

// Bug it catches (#3871): Health kept the opaque Dashboard code row when conveyorUpdate was present, broke checkout Dashboard code when absent, showed raw ISO pin timestamps, inflated Telemetry faults for Up to date/Pinned states, or exposed mutating buttons to non-admins.
test('Health renders Conveyor version checks when conveyorUpdate is present and preserves checkout Dashboard code when absent', () => {
  const SHA_OLD = 'a'.repeat(40);
  const SHA_NEW = 'b'.repeat(40);
  const SHA_PIN = 'c'.repeat(40);
  // Checkout-mode Board without conveyorUpdate preserves Dashboard code unchanged.
  const dCheckout = full();
  delete health(dCheckout).conveyorUpdate;
  health(dCheckout).update = { checkedAt: iso(T0), head: 'abc1234', error: null, ahead: null, moved: null, install: null };
  const wCheckout = page(dCheckout);
  assert.ok(panel(wCheckout, 'health').querySelector('dt[data-check="Dashboard code"]'), 'checkout Dashboard code preserved');
  assert.equal(panel(wCheckout, 'health').querySelector('dt[data-check="Conveyor version"]'), null, 'no Conveyor version row without conveyorUpdate');
  assert.match(dd(wCheckout, 'Dashboard code').textContent, /main at abc1234/);

  const cu = {
    checkedAt: iso(T0 - 120000),
    install: SHA_OLD.slice(0, 12),
    channel: 'releases',
    current: { version: '1.61.0', commit: SHA_OLD, source: 'install', machineCommit: SHA_OLD, defaultVersion: SHA_OLD },
    latest: { version: '1.62.0', commit: SHA_NEW },
    policy: { mode: 'auto', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', pin: null },
    pin: { version: '1.60.0', commit: SHA_PIN, at: iso(T0 - 300000), by: 'owner', reason: 'Hold' },
    launcher: { path: '$HOME/.local/bin/conveyor', state: 'user-managed', target: null },
    projects: [{ repo: 'payments-core', pinned: true, pluginCommit: SHA_PIN, release: '1.59.0' }],
    host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
    board: { version: '1.61.0', commit: SHA_OLD },
    drift: false,
  };
  const d = full();
  health(d).update = { checkedAt: iso(T0), head: null, error: null, ahead: null, moved: null, install: SHA_OLD.slice(0, 12) };
  health(d).conveyorUpdate = cu;
  const w = page(d);
  assert.equal(panel(w, 'health').querySelector('dt[data-check="Dashboard code"]'), null, 'Dashboard code replaced');
  const ver = dd(w, 'Conveyor version');
  assert.match(ver.textContent, /Pinned \(v1\.60\.0\)/);
  assert.match(ver.textContent, /Pinned by owner \(5 min ago\)/, 'relative pin age shown instead of raw ISO timestamp');
  assert.doesNotMatch(ver.textContent, /\d{4}-\d{2}-\d{2}T/, 'no raw ISO timestamp in Conveyor version row');
  assert.match(ver.textContent, /Admin only/);
  assert.equal(ver.querySelector('button[data-act="update-unpin"]'), null, 'non-admin sees no Unpin button');
  assert.equal(panel(w, 'health').querySelector('button[data-act="update-check"]'), null, 'non-admin sees no Check now button');
  assert.ok(ver.querySelector('code'), 'backtick identifiers rendered as code spans');
  assert.doesNotMatch(ver.textContent, /`/, 'no raw backticks left in Conveyor version row');
  assert.match(dd(w, 'CLI launcher').textContent, /Synced/);
  assert.match(dd(w, 'Pinned projects').textContent, /payments-core/);
  assert.equal(dd(w, 'Conveyor version').closest('details.checks-fine'), null, 'Conveyor version stays visible outside fold');
  const faultsWithoutDrift = Number(panel(w, 'health').querySelector('.panel-body').dataset.faults);

  w.DASH_APP.update.setMe({ user: 'owner', role: 'admin' });
  w.DASH_APP.update.act('hide', cu, null);
  const admVer = dd(w, 'Conveyor version');
  assert.ok(admVer.querySelector('button[data-act="update-unpin"]'), 'admin sees Unpin button');
  assert.ok(panel(w, 'health').querySelector('.health-actions button[data-act="update-check"]'), 'admin sees Check now button');

  const dDrift = full();
  health(dDrift).conveyorUpdate = { ...cu, board: { version: '1.59.0', commit: SHA_PIN }, drift: true };
  const wDrift = page(dDrift, { list: ['health', 'board'] });
  assert.equal(Number(panel(wDrift, 'health').querySelector('.panel-body').dataset.faults), faultsWithoutDrift + 1, 'drift adds 1 warning fault');
  assert.match(dd(wDrift, 'Host / Board drift').textContent, /Version mismatch/);
  assert.equal(dd(wDrift, 'Host / Board drift').querySelector('button[data-act="update-sync-board"]'), null, 'non-admin sees no Sync Board button');

  // Verify ⌘K Command Palette shows read-only status for non-admin and admin actions for admin.
  const searchCmdk = (win, q) => {
    win.CT_OVERLAYS.palette();
    const input = win.document.getElementById('cmdk-in');
    input.value = q;
    input.dispatchEvent(new win.Event('input', { bubbles: true }));
    return win.document.getElementById('cmdk-list').textContent;
  };
  const memCmdk = searchCmdk(wDrift, 'conveyor');
  assert.match(memCmdk, /Open Conveyor Update details.*Pinned at v1\.60\.0/);
  assert.doesNotMatch(memCmdk, /Rollback Conveyor|Pin Conveyor|Unpin Conveyor|Check for Conveyor updates|Sync Board/);
  assert.match(searchCmdk(wDrift, 'open telemetry'), /Open Telemetry › Health/);
  wDrift.CT_OVERLAYS.close(false);
  wDrift.DASH_APP.update.setMe({ user: 'owner', role: 'admin' });
  const admCmdk = searchCmdk(wDrift, 'conveyor');
  assert.match(admCmdk, /Rollback Conveyor/);
  assert.match(admCmdk, /Pin Conveyor/);
  assert.match(admCmdk, /Unpin Conveyor/);
  assert.match(admCmdk, /Check for Conveyor updates now/);
  assert.match(searchCmdk(wDrift, 'sync board'), /Sync Board to v1\.61\.0/);

  // Bug it catches (#4584): checkedAgoOf dropped "ago", missing latest showed Up to date, and auto mode printed "Auto-update is auto".
  const dUnchecked = full();
  health(dUnchecked).conveyorUpdate = {
    checkedAt: iso(T0 - 31 * 60000),
    channel: 'main',
    latest: null,
    defaultVersion: SHA_NEW,
    policy: { mode: 'auto', channel: 'main', when: 'idle' },
    host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
    board: { version: '1.61.0', commit: null },
    drift: false,
  };
  const wUnchecked = page(dUnchecked);
  const unVer = dd(wUnchecked, 'Conveyor version');
  assert.match(unVer.textContent, /Not checked/);
  assert.doesNotMatch(unVer.textContent, /Up to date/);
  assert.match(unVer.textContent, /Checked 31 min ago\. Auto-update is on\./);
  assert.doesNotMatch(unVer.textContent, /Auto-update is auto/);
});

// Bug it catches (E1): ⌘K Rollback/Pin and Health Versions / Rollback / View details only navigated back to Health without opening a dialog or posting to /api/update/rollback or /api/update/pin.
test('⌘K Rollback/Pin and Health update buttons open Versions modal and post rollback/pin for admins only', async () => {
  const SHA_OLD = 'a'.repeat(40);
  const SHA_NEW = 'b'.repeat(40);
  const SHA_PREV = 'c'.repeat(40);
  const versionsResp = {
    running: SHA_OLD,
    previous: SHA_PREV,
    limit: 20,
    versions: [
      { version: '1.62.0', commit: SHA_NEW, local: false, running: false, previous: false, pinned: false, notes: 'Latest' },
      { version: '1.61.0', commit: SHA_OLD, local: true, running: true, previous: false, pinned: false, notes: 'Running' },
      { version: '1.60.0', commit: SHA_PREV, local: true, running: false, previous: true, pinned: false, notes: 'Previous' },
    ],
  };
  const cu = {
    checkedAt: iso(T0 - 60000),
    install: SHA_OLD.slice(0, 12),
    channel: 'releases',
    current: { version: '1.61.0', commit: SHA_OLD, source: 'install', machineCommit: SHA_OLD, defaultVersion: SHA_OLD },
    latest: { version: '1.62.0', commit: SHA_NEW, notes: 'New release notes' },
    policy: { mode: 'auto', channel: 'releases', when: 'idle', windowUtc: '03:00-05:00', pin: null },
    pin: null,
    activity: { activeCards: 0, releaseRunning: false, releaseRepo: null },
    projects: [{ repo: 'acme-api', refused: { commit: SHA_NEW, reason: 'legacyRunner removed' } }],
    host: { name: 'build-linux', version: '1.61.0', commit: SHA_OLD },
    board: { version: '1.61.0', commit: SHA_OLD },
    drift: false,
  };
  const posts = [];
  const d = full();
  health(d).conveyorUpdate = cu;
  const w = page(d, {
    list: ['health', 'board'],
    before: 'window.meReply = { ok: true, status: 200, json: () => Promise.resolve({ user: "viewer", role: "member" }) };',
  });
  const origFetch = w.fetch;
  w.fetch = (url, init = {}) => {
    const u = String(url);
    const method = (init.method || 'GET').toUpperCase();
    if (u === 'api/update/versions') {
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(versionsResp) });
    }
    if (method === 'POST' && u.startsWith('api/update/')) {
      posts.push({ url: u, body: JSON.parse(init.body || '{}') });
      return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve('{"status":"started"}') });
    }
    return origFetch ? origFetch(url, init) : Promise.resolve({ ok: false, status: 404, json: () => Promise.resolve(null), text: () => Promise.resolve('') });
  };
  await settle();

  // Non-admin clicking View details sees blocked output with no mutating buttons and read-only Versions tab.
  dd(w, 'Conveyor version').querySelector('button[data-act="update-details"]').click();
  let modal = w.document.getElementById('update-modal');
  assert.ok(modal && !modal.hidden, 'Details modal opened');
  assert.match(modal.textContent, /legacyRunner removed/);
  assert.equal(modal.querySelector('button[data-act="update-retry"]'), null, 'non-admin sees no Retry button');
  Array.from(modal.querySelectorAll('[role="tab"]')).find((b) => /Versions/.test(b.textContent)).click();
  await settle();
  assert.match(modal.textContent, /v1\.60\.0/);
  assert.equal(modal.querySelector('button[data-act="update-ver-rollback"]'), null, 'non-admin sees no Rollback button');
  assert.equal(modal.querySelector('button[data-act="update-pin-sha"]'), null, 'non-admin sees no Pin SHA button');
  w.CT_OVERLAYS.close(false);

  // Bug it catches (E6): ⌘K "Open Conveyor Update details" navigated to Health instead of opening the Details modal.
  w.CT_OVERLAYS.palette();
  const cmdIn = w.document.getElementById('cmdk-in');
  cmdIn.value = 'Open Conveyor Update details';
  cmdIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  w.document.querySelector('#cmdk-list .cmdk-item').click();
  await settle();
  modal = w.document.getElementById('update-modal');
  assert.ok(modal && !modal.hidden, '⌘K Open Conveyor Update details opened modal');
  assert.equal(modal.querySelector('[role="tab"][aria-selected="true"]').textContent, 'Overview & Status');
  w.CT_OVERLAYS.close(false);

  // Admin selects Rollback from ⌘K -> opens Versions modal -> posts /api/update/rollback.
  w.DASH_APP.update.setMe({ user: 'owner', role: 'admin' });
  w.CT_OVERLAYS.palette();
  cmdIn.value = 'Rollback Conveyor';
  cmdIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  w.document.querySelector('#cmdk-list .cmdk-item').click();
  await settle();
  modal = w.document.getElementById('update-modal');
  assert.ok(modal && !modal.hidden, '⌘K Rollback opened Versions modal');
  modal.querySelector(`button[data-act="update-ver-rollback"][data-commit="${SHA_PREV}"]`).click();
  const reasonIn = modal.querySelector('#upd-reason');
  reasonIn.value = 'regression';
  reasonIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  modal.querySelector('button[data-act="update-confirm-idle"]').click();
  await settle();
  assert.deepEqual(posts[0], {
    url: 'api/update/rollback',
    body: { target: SHA_PREV, mode: 'idle', reason: 'regression' },
  });

  // Admin opens Versions via ⌘K Pin entry -> enters full 40-char SHA -> posts /api/update/pin.
  w.CT_OVERLAYS.palette();
  cmdIn.value = 'Pin Conveyor';
  cmdIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  w.document.querySelector('#cmdk-list .cmdk-item').click();
  await settle();
  const shaIn = modal.querySelector('#upd-custom-sha');
  shaIn.value = SHA_NEW;
  shaIn.dispatchEvent(new w.Event('input', { bubbles: true }));
  modal.querySelector('button[data-act="update-pin-sha"]').click();
  modal.querySelector('button[data-act="update-confirm-idle"]').click();
  await settle();
  assert.deepEqual(posts[1], {
    url: 'api/update/pin',
    body: { target: SHA_NEW, mode: 'idle', reason: '' },
  });
});
