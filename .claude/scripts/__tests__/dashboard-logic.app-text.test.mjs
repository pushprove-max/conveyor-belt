// SPDX-License-Identifier: Apache-2.0
// The Board's text rules of parts/app-text.js (judgeSorted with app-facts.js's named, sentences, loopEnd, modelName,
// namesKey, firstRaw, findingParts) and app-format.js's findingCard, run with a plain-data h: each part it draws is an
// object with its tag, class and text, so no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (name) => readFileSync(new URL(`../../dashboard/parts/${name}`, import.meta.url), 'utf8');
const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
const num = (v) => typeof v === 'number' && Number.isFinite(v);
const app = { h: el, bind: (f) => f(), findingText: {}, num, tagged: (s, lead, text) => text(s) };
const ctx = { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, sessionStorage: { getItem: () => null, setItem() {} } } };
vm.runInNewContext(read('app-text.js'), ctx);
vm.runInNewContext(read('app-facts.js'), ctx);
vm.runInNewContext(read('app-format.js'), ctx);

test('ten cache keepalives do not inflate the Foreman queue or the status strip', () => {
  const pings = Array.from({ length: 10 }, (_, i) => `Keepalive: idle 50 min, refreshing the 1-hour cache (ping ${i + 1} of 10)`);
  const pendingSummary = [...pings, 'Build blocked'];
  const { pendingWakes, deliveryStatus } = app.findingText;
  assert.deepEqual(pendingWakes(pendingSummary), ['Build blocked']);
  assert.deepEqual(pendingWakes(pings), []);
  const d = { monitoring: 'running', delivery: 'missing', pendingSummary, pendingCount: 11 };
  assert.equal(deliveryStatus(d).label, '1 wake waiting');
  assert.equal(deliveryStatus(d, pendingWakes(pendingSummary)).label, '1 wake waiting');
});

// Bug it catches: deliveryStatus returned a recover flag that rendered manual Copy wake and Copy terminal command
// recovery buttons, or mislabelled an expired/disconnected chat with or without pending wakes.
test('deliveryStatus: reports compact status labels and warn flags without a recover flag', () => {
  const status = (d) => { const s = app.findingText.deliveryStatus(d); return s && { ...s }; };
  assert.equal(status(null), null);
  assert.equal(status({ monitoring: 'off', delivery: 'none', pendingCount: 2 }), null);
  assert.deepEqual(status({ monitoring: 'running', delivery: 'armed', pendingCount: 0 }),
    { label: 'Watching', warn: false });
  assert.deepEqual(status({ monitoring: 'running', delivery: 'missing', pendingCount: 0 }),
    { label: 'Watching · Chat disconnected', warn: true });
  assert.deepEqual(status({ monitoring: 'running', delivery: 'missing', pendingCount: 1 }),
    { label: '1 wake waiting', warn: true });
  assert.deepEqual(status({ monitoring: 'running', delivery: 'missing', pendingCount: 2 }),
    { label: '2 wakes waiting', warn: true });
  assert.deepEqual(status({ monitoring: 'expired', delivery: 'missing', pendingCount: 0 }),
    { label: 'Monitoring stopped', warn: true });
  assert.deepEqual(status({ monitoring: 'expired', delivery: 'missing', pendingCount: 2 }),
    { label: 'Monitoring stopped · 2 wakes saved', warn: true });
});

// Bug it catches: wakeList appended Copy wake and Copy terminal command buttons when given a truthy recover flag,
// instead of rendering a plain read-only list of waiting wake summaries.
test('wakeList: renders plain read-only wake items with no Copy wake or Copy terminal command buttons', () => {
  const ul = app.findingText.wakeList(['first', 'blocked `card`', 'first'], true);
  assert.equal(ul.tag, 'ul');
  assert.equal(ul.cls, 'foreman-waiting');
  assert.deepEqual(ul.kids.map((li) => li.dataset.key), ['wait:first', 'wait:blocked `card`', 'wait:first#1']);
  const nodes = (n) => (typeof n === 'string' ? [] : [n, ...(n.kids || []).flatMap(nodes)]);
  assert.equal(nodes(ul).some((n) => n.tag === 'button' || n.cls === 'output-acts'), false);
  const text = (n) => (typeof n === 'string' ? n : `${n.text ?? ''}${(n.kids || []).map(text).join('')}`);
  assert.deepEqual(ul.kids.map(text), ['first', 'blocked card', 'first']);
});
const sorted = (up) => app.findingText.judgeSorted({ out: [null, 'F1'] }, null, new Map([['F1', up]]), 'https://github.com/o/r').kids[1];

// Bug it catches: a follow-up filed as a card (followupissues off: lib/fufile.sh records its card id) was drawn as a
// bare "issue" span, not as the Board names a card (named(), the card chip); an issue follow-up stays a link.
test('judgeSorted: a follow-up card is a card chip, a follow-up issue a link to it', () => {
  const card = sorted('c20261101T000000-x-1');
  assert.deepEqual([card.tag, card.cls, card.text], ['span', 'fact-id fact-card', 'c20261101T000000-x-1']);
  const issue = sorted(7);
  assert.deepEqual([issue.tag, issue.text, issue.href], ['a', '#7', 'https://github.com/o/r/issues/7']);
});

// Bug it catches: a stop mark inside a closing quote (."), then a space, did not end the sentence, as the split looked
// for the space right after the mark.
test('sentences: a sentence that ends inside a closing quote is a sentence of its own', () => {
  const out = app.findingText.sentences('It said “stop.” Then it went on.');
  assert.deepEqual(Array.from(out, (s) => s.map((p) => p.text).join('')),['It said “stop.” ', 'Then it went on.']);
});

// Bug it catches: a loopEnd written before the own field (pass, from an older engine) showed 0 reviews.
test('loopEnd: a record with pass and no own counts its pass reviews', () => {
  assert.equal(app.loopEnd({ loopEnd: { stop: 'max-reviews', pass: 3, rounds: 0 } }), 'Fix loop ended: review limit reached (3 reviews)');
});

// Bug it catches: a model ID two packs name differently took the steered project's name on another project's card.
test("modelName: a card's own project names its model before the steered project", () => {
  const was = app.last;
  app.last = { panels: { rules: { data: { repo: 'a', prices: { overrides: { m1: { name: 'Alpha' } } }, others: { b: { prices: { overrides: { m1: { name: 'Beta' } } } } } } } } };
  try {
    assert.deepEqual([app.modelName('m1', 'b'), app.modelName('m1:fast', 'b'), app.modelName('m1')], ['Beta', 'Beta:fast', 'Alpha']);
  } finally { app.last = was; }
});

// Bug it catches: a finding that names a file with no line ("[P2] lib/a.sh ...") did not match the head and drew as
// plain sentences, with no level badge and no Proof section.
test('findingCard: a finding with a file and no line draws its badge, its place and its proof', () => {
  const box = app.findingText.findingCard('[P2] lib/a.sh The claim. Proof: the line.', 'https://github.com/o/r', new Set(), 'declined');
  const head = box.kids[0];
  assert.deepEqual([head.cls, head.kids[0].text, head.kids[2].text], ['declined-head', '[P2]', 'lib/a.sh']);
  assert.ok(box.kids.some((k) => k.cls === 'declined-proof finding-sub proof'));
});

// Bug it catches: findingOf (the review output's and the inspector's reader) took a place only as file:line, so a
// finding that names a file alone kept the file in its claim and had no Where section.
test('findingOf: a finding with a file and no line has the file as its place, not in its claim', () => {
  const f = app.findingText.findingOf('[P2] conveyor/lib/card.sh The claim. Proof: the line.');
  assert.deepEqual([f.at && f.at[1], f.sentence, f.proof], ['conveyor/lib/card.sh', 'The claim.', 'the line.']);
  assert.equal(app.findingText.findingOf('[P2] lib/a.sh:12, The claim.').at[1], 'lib/a.sh:12', 'a file and line is still the place');
  assert.equal(app.findingText.findingOf('[P2] The claim has no place.').at, null, 'a claim with no path has no place');
});

// Bug it catches: the claim of a finding card ended only at a stop mark right before a space, so a first sentence that
// ends inside a closing quote ("stop.” Then") ran on, and both sentences were drawn bold as the claim.
test('findingCard: a claim that ends inside a closing quote is the first sentence alone', () => {
  const box = app.findingText.findingCard('[P2] lib/a.sh It said “stop.” Then it went on.', null, new Set(), 'declined');
  const text = (k) => (typeof k === 'string' ? k : `${k.text ?? ''}${(k.kids || []).map(text).join('')}`);
  assert.equal(text(box.kids.find((k) => k.cls === 'declined-claim finding-claim')), 'It said “stop.” ');
});

// Bug it catches: "tools #7" (a repository of the same owner) was not read as an issue, or its link kept the card's
// own repository or took another owner; "#N" and "owner/repo#N" keep their links, and "tools #0" is no issue.
test('issueRef: "repo #N" links to that repository under the card\'s own owner', () => {
  const ref = (r) => JSON.parse(JSON.stringify(app.findingText.issueRef('https://github.com/example/belt/issues/1', r)));
  assert.deepEqual(ref('tools #7'), { issue: 7, name: 'tools #7', url: 'https://github.com/example/tools/issues/7' });
  assert.deepEqual(ref('#3'), { issue: 3, url: 'https://github.com/example/belt/issues/3' });
  assert.deepEqual(ref('other/x#4'), { issue: 4, name: 'other/x#4', url: 'https://github.com/other/x/issues/4' });
  assert.equal(ref('tools #0'), null);
  assert.equal(app.findingText.issueRef('not a url', 'tools #7').url, null, 'no link from a card with no GitHub issue address');
});

// Bug it catches: a Rules event's part (the full part, no modelNames) after a one-project snapshot changed namesKey
// though every name stayed, so the Belt redrew whole and cleared an armed button before its second click.
test('namesKey: a Rules event that drops modelNames of the shown project keeps the key', () => {
  const was = app.last, a = { overrides: { m1: { name: 'Alpha' } }, names: null };
  try {
    app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: {}, modelNames: { a } } } } };
    const before = app.namesKey();
    app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: {}, readAt: 'later' } } } };
    assert.equal(app.namesKey(), before);
  } finally { app.last = was; }
});

// Bug it catches: on a two-project Board, the live snapshot holds project B in modelNames (others empty) while a
// Rules panel event moves B into others with no modelNames, changing namesKey() and disarming armed Belt buttons.
test('namesKey: a Rules event moving a second project from modelNames to others keeps the key', () => {
  const was = app.last, a = { overrides: { m1: { name: 'Alpha' } }, names: null }, b = { overrides: { m2: { name: 'Beta' } }, names: null };
  try {
    app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: {}, modelNames: { a, b } } } } };
    const before = app.namesKey();
    app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: { b: { prices: b }, c: { prices: null } }, readAt: 'later' } } } };
    assert.equal(app.namesKey(), before, 'moving B from modelNames to others must not change namesKey');
    app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: { b: { prices: { overrides: { m2: { name: 'Gamma' } }, names: null } } }, readAt: 'later' } } } };
    assert.notEqual(app.namesKey(), before, 'renaming B\'s model must still change namesKey');
  } finally { app.last = was; }
});

// Bug it catches: the live snapshot holds the shown project's prices alone (others empty), so a Belt card of another
// project took the shown project's name; the snapshot's modelNames gives the card's own.
test('modelName: a card of a project the snapshot left out takes its name from modelNames', () => {
  const was = app.last, a = { overrides: { m1: { name: 'Alpha' } } };
  try {
    app.last = { panels: { rules: { data: { repo: 'a', prices: a, others: {}, modelNames: { a, b: { overrides: { m1: { name: 'Beta' } }, names: null } } } } } };
    assert.deepEqual([app.modelName('m1', 'b'), app.modelName('m1', 'a'), app.modelName('m1', 'c')], ['Beta', 'Alpha', 'Alpha']);
  } finally { app.last = was; }
});

// Bug it catches: namesKey (the feed's redraw key for a renamed model, parts/app-feed.js) keyed only on the prices and
// others, so a snapshot that renamed project b's model in modelNames alone kept the key, and an unchanged Belt card of
// b kept the old name.
test('namesKey: a model renamed in modelNames alone changes the key', () => {
  const was = app.last;
  const snap = (name) => ({ panels: { rules: { data: { repo: 'a', prices: null, others: {}, modelNames: { b: { overrides: { m1: { name } }, names: null } } } } } });
  try {
    app.last = snap('Beta');
    const before = app.namesKey();
    app.last = snap('Beta');
    assert.equal(app.namesKey(), before, 'a snapshot with the same names changed the key');
    app.last = snap('Gamma');
    assert.notEqual(app.namesKey(), before);
  } finally { app.last = was; }
});

// Bug it catches: a finding card's claim ended at a stop mark (and its closing quotes) before a space even inside a
// code span, so `echo done. ok` or `printf "%s." x` split the claim in the span, and each half drew a stray backtick.
test('firstRaw: a stop mark inside a code span does not end the first sentence', () => {
  const first = app.findingText.firstRaw;
  assert.deepEqual([first('It runs `echo done. ok` twice. Then more.'), first('It runs `printf "%s." x` twice. Then more.')],
    ['It runs `echo done. ok` twice. ', 'It runs `printf "%s." x` twice. ']);
});

// Bug it catches: a finding that names a file alone got a "Reviewed lines" toggle under Where, which always said the
// review kept no lines: the review keeps its lines under file:line places only.
test('findingParts: only a place with a line gets the Reviewed lines toggle', () => {
  const asked = [], lines = (place) => { asked.push(place); return el('details', 'finding-lines'); };
  for (const at of ['conveyor/lib/card.sh', 'lib/a.sh:12']) app.findingText.findingParts({ at, sentence: 'The claim.', proof: '', mark: {}, lines }, '', new Set());
  assert.deepEqual(asked, ['lib/a.sh:12'], `places asked for their lines: ${JSON.stringify(asked)}`);
});

// Bug it catches: ownerRepo(), repoOf(), fileUrl(), lineUrl(), and issueUrl() accepted only https://github.com/
// (and fileUrl() hardcoded github.com as the host), returning null/false or the wrong host for a GHES repoUrl.
test('repoOf/fileUrl/lineUrl/issueUrl: accept a GHES repoUrl and preserve its host, rejecting invalid addresses', () => {
  const ghes = 'https://ghe.example.com/o/r';
  const issue = `${ghes}/issues/7`;
  const ref = 'a'.repeat(40);
  const { fileUrl, lineUrl, issueUrl, issueRef } = app.findingText;
  assert.equal(app.repoOf({ repoUrl: ghes }), ghes);
  assert.equal(app.repoOf({ url: issue }), ghes);
  assert.equal(fileUrl(ghes, 'lib/a.sh'), `${ghes}/blob/HEAD/lib/a.sh`);
  assert.equal(fileUrl(ghes, 'lib/a.sh', ref), `${ghes}/blob/${ref}/lib/a.sh`);
  assert.deepEqual({ ...lineUrl(ghes, 'lib/a.sh:12-15', new Set()) }, { url: `${ghes}/blob/HEAD/lib/a.sh#L12-L15`, at: 'lib/a.sh:12' });
  assert.equal(issueUrl(issue), true);
  assert.equal(issueRef(issue, 'tools #7').url, 'https://ghe.example.com/o/tools/issues/7');
  // github.com still works unchanged.
  assert.equal(fileUrl('https://github.com/o/r', 'lib/a.sh'), 'https://github.com/o/r/blob/HEAD/lib/a.sh');
  const overlong = `https://${`${'a'.repeat(63)}.`.repeat(4)}com/o/r`;
  for (const bad of ['http://ghe.example.com/o/r', 'https://user@ghe.example.com/o/r', 'https://ghe.example.com:8443/o/r',
    'https://ghe.example.com/o/r/', 'https://-bad.example.com/o/r', overlong]) {
    assert.equal(app.repoOf({ repoUrl: bad }), null, `repoOf should reject ${bad}`);
    assert.equal(fileUrl(bad, 'lib/a.sh'), null, `fileUrl should reject ${bad}`);
    assert.equal(lineUrl(bad, 'lib/a.sh:1', new Set()), null, `lineUrl should reject ${bad}`);
    assert.equal(issueUrl(`${bad}/issues/7`), false, `issueUrl should reject ${bad}/issues/7`);
  }
});

// Bug it catches: issueLabel, issueLink, and issueRef hardcoded GitHub `/issues/` URLs and `#N` labels, dropping
// tracker `issueKey: "ENG-42"`, GitLab `/-/issues/42` URLs, or rendering broken links when `issueUrl` is null.
test('issueLabel, issueLink, and issueRef: support issueKey, custom issueUrl, and null issueUrl', () => {
  const { issueLabel, issueUrl, issueRef } = app.findingText;
  const { issueLink } = app;
  assert.equal(issueLabel({ issue: 42, issueKey: 'ENG-42' }), 'ENG-42');
  assert.equal(issueLabel({ issue: 42 }), '#42');
  assert.equal(issueUrl('https://gitlab.example.com/grp/proj/-/issues/42'), true);
  assert.equal(issueUrl('javascript:alert(1)'), false);
  assert.equal(issueUrl(null), false);

  const gl = issueLink({ issue: 42, issueKey: 'ENG-42', issueUrl: 'https://gitlab.example.com/grp/proj/-/issues/42' });
  assert.deepEqual([gl.tag, gl.text, gl.href], ['a', 'ENG-42', 'https://gitlab.example.com/grp/proj/-/issues/42']);

  // Bug it catches (#4725): an issue of a Jira Server on a port of its own had no link. No other address gets a link for it.
  const jira = (at) => issueLink({ issue: 12, issueKey: 'ABC-12', issueUrl: `${at}/browse/ABC-12` });
  assert.deepEqual([jira('https://jira.example.com:8443').tag, jira('https://jira.example.com:8443').href], ['a', 'https://jira.example.com:8443/browse/ABC-12']);
  for (const bad of ['http://jira.example.com:8443', 'https://user:pw@jira.example.com', 'https://user@jira.example.com:8443', 'https://jira.example.com:', 'https://jira.example.com:x']) {
    assert.equal(jira(bad).tag, 'span', bad);
  }

  // Explicit issueUrl: null (local offline tracker) renders a span with no broken external link even when url is set.
  const local = issueLink({ issue: 42, issueKey: 'ENG-42', issueUrl: null, url: 'https://github.com/o/r/issues/42' });
  assert.deepEqual([local.tag, local.text, local.href], ['span', 'ENG-42', undefined]);

  assert.deepEqual(
    JSON.parse(JSON.stringify(issueRef('https://gitlab.example.com/grp/proj/-/issues/42', 'other/x#9'))),
    { issue: 9, name: 'other/x#9', url: 'https://gitlab.example.com/other/x/-/issues/9' },
  );
  assert.deepEqual(
    JSON.parse(JSON.stringify(issueRef('https://linear.app/acme/issue/ENG-42', 'ENG-7'))),
    { issue: 7, name: 'ENG-7', url: 'https://linear.app/acme/issue/ENG-7' },
  );
  // Non-matching address shapes must yield url: null rather than linking to the card's own issue.
  assert.equal(issueRef('https://linear.app/acme/issue/ENG-42', '#7').url, null);
  assert.equal(issueRef('https://gitlab.example.com/g/p/-/issues/42', 'ENG-7').url, null);
  assert.equal(issueRef('https://linear.app/acme/issue/ENG-42', 'other/x#9').url, null);
  assert.equal(issueRef('https://linear.app/acme/issue/ENG-42', 'tools #7').url, null);
});

// Bug it catches: fill() and sentenceEl() passed an absent known argument straight to lineUrl(), which called
// known.has(path) and threw TypeError whenever text held a file and line.
test('fill: absent known paths default to an empty Set for text with a file and line', () => {
  const { fill } = app.findingText;
  const repo = 'https://github.com/o/r';
  const und = fill(el('li', 'reason'), 'vendor/a.js:3: email', repo, undefined, 'why');
  const nil = fill(el('li', 'reason'), 'vendor/a.js:3: email', repo, null, 'why');
  const bare = fill(el('li', 'reason'), 'vendor/a.js:3: email');
  for (const [label, box] of [['undefined', und], ['null', nil]]) {
    const line = box.kids[0];
    assert.equal(line.cls, 'why-line', label);
    assert.equal(line.kids[0].tag, 'a', label);
    assert.equal(line.kids[0].cls, 'why-at', label);
    assert.equal(line.kids[0].href, `${repo}/blob/HEAD/vendor/a.js#L3`, label);
    assert.equal(line.kids[0].kids[0].text, 'vendor/a.js:3', label);
    assert.equal(line.kids[1], ': email', label);
  }
  const text = (n) => (typeof n === 'string' ? n : `${n.text ?? ''}${(n.kids || []).map(text).join('')}`);
  assert.equal(text(bare), 'vendor/a.js:3: email');
  assert.equal(bare.kids[0].kids[0].tag, 'code');
});

// Bug it catches (#4724): namesKey ignored health.records[].trackerType, so a live SSE/poll update switching a
// project's tracker left Rules, Tests, Landed, and Self-heals showing stale tracker names.
test('namesKey: changes when a project trackerType changes and stays stable on unrelated health fields', () => {
  const was = app.last;
  const snap = (trackerType, diskFreeKb) => ({
    panels: {
      rules: { data: { repo: 'a', prices: null, others: {}, modelNames: {} } },
      health: { data: { records: [{ repo: 'a', trackerType, diskFreeKb }] } },
    },
  });
  try {
    app.last = snap('github', 100);
    const before = app.namesKey();
    app.last = snap('github', 200);
    assert.equal(app.namesKey(), before, 'diskFreeKb change must not invalidate namesKey');
    app.last = snap('jira', 200);
    assert.notEqual(app.namesKey(), before, 'trackerType change must invalidate namesKey');
  } finally { app.last = was; }
});

// Bug it catches (#4724): tracker-name helper defaulted missing/unknown trackerType to GitHub, used wrong articles
// ("a Azure DevOps issue"), capitalized local as "Local Markdown issue", or named one tracker for mixed projects.
test('DASH_TRACKER: formats single, local, azure-devops, unknown, and mixed-tracker phrases from PROVIDERS', () => {
  const tWin = { DASH_APP: { part: () => {}, core: () => {}, partData: () => ({ records }) } };
  const records = [
    { repo: 'gh', trackerType: 'github' },
    { repo: 'gl', trackerType: 'gitlab' },
    { repo: 'az', trackerType: 'azure-devops' },
    { repo: 'ln', trackerType: 'linear' },
    { repo: 'jr', trackerType: 'jira' },
    { repo: 'lc', trackerType: 'local' },
    { repo: 'uk' },
    { repo: 'bad', trackerType: 'bogus-tracker' },
  ];
  for (const f of ['local-issues.js', 'rules-tracker-pack.js']) vm.runInNewContext(read(f), { window: tWin });
  const T = tWin.DASH_TRACKER;
  // Bug they catch: a failed close blamed the project's tracker of today, which can be another than the one that tried.
  // Only a reason that names GitHub keeps GitHub, for the label (no reason of its own) too.
  const closeFail = 'GitHub did not close the issue', byGh = `${closeFail}: GitHub still shows the issue open 90 s after the push of abc`;
  const byOther = `${closeFail}: tracker could not close issue #7 after the push of abc: 401`;
  assert.equal(T.engineSaid(byGh, 'jr'), byGh);
  assert.equal(T.engineSaid(closeFail, 'jr', byGh), closeFail);
  assert.equal(T.engineSaid(byOther, 'gh'), 'The issue tracker did not close the issue: tracker could not close issue #7 after the push of abc: 401');
  assert.equal(T.engineSaid(closeFail, 'jr', byOther), 'The issue tracker did not close the issue');
  // Bug they catch: a Jira project's unread issue list still blamed GitHub, the snapshot's word, and a push's failure,
  // which is GitHub's, must keep it.
  assert.equal(T.engineSaid('GitHub did not list the open issues on host-1.', 'jr'), 'Jira did not list the open issues on host-1.');
  assert.equal(T.engineSaid('GitHub did not list the open issues on host-1.', 'gh'), 'GitHub did not list the open issues on host-1.');
  assert.equal(T.engineSaid('waiting for GitHub to close the issue', 'uk'), 'waiting for the issue tracker to close the issue');
  assert.equal(T.engineSaid('GitHub did not take the push', 'jr'), 'GitHub did not take the push');
  assert.equal(T.engineSaid(null, 'jr'), null);
  assert.equal(T.issuePhrase('gh'), 'GitHub issue');
  assert.equal(T.issuePhrase('gl'), 'GitLab issue');
  assert.equal(T.issuePhrase('az'), 'Azure DevOps issue');
  assert.equal(T.aIssue('az'), 'an Azure DevOps issue');
  assert.equal(T.issuePhrase('ln'), 'Linear issue');
  assert.equal(T.issuePhrase('jr'), 'Jira issue');
  assert.equal(T.issuePhrase('lc'), 'local issue');
  assert.equal(T.issuePhrase('lc', null, true), 'local issues');
  assert.equal(T.aIssue('lc'), 'a local issue');
  assert.equal(T.onTracker('lc'), 'locally');
  assert.equal(T.trackerLabel('lc'), 'Local issue');
  assert.equal(T.issuePhrase('uk'), 'issue');
  assert.equal(T.aIssue('uk'), 'an issue');
  assert.equal(T.onTracker('uk'), '');
  assert.equal(T.trackerSubject('uk'), 'The issue tracker');
  assert.equal(T.trackerLabel('uk'), 'Issue');
  assert.equal(T.issuePhrase('bad'), 'issue');
  assert.equal(T.nameOf('bad'), null);
  assert.equal(T.issuePhrase(['gh', 'gh']), 'GitHub issue');
  assert.equal(T.issuePhrase(['gh', 'jr']), 'issue');
  assert.equal(T.trackerSubject(['gh', 'jr']), 'The issue tracker');
  assert.equal(T.issuePhrase(['jr', 'uk']), 'issue');
  assert.equal(T.onTracker(['gh', 'jr']), '');
});
