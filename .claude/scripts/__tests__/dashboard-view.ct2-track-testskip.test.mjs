// SPDX-License-Identifier: Apache-2.0
// Control Tower v2 (index.html): a card's track leaves out the Test step for a project with the rule Skip the Test step
// on (the snapshot's testSkip, issue 1924): On the Belt and Needs you draw five steps, Build, Review, Fix, Land, Push.
// With the rule off, or a snapshot that does not say (an older engine), the track keeps all six. "Show the time of
// every step" (On the Belt, Needs you, Landed Today) leaves out the skipped test run, and the 3D View's card details
// leave out the Test step, likewise. Bug it catches: the Test step of every card of such a project took its place on
// the Board and only ever said "skipped". Shared setup: dashboard-view.helpers.mjs and dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { T0, iso, VIEW, panel, deliver, next, full, settle, trackOf, timesOf, cases, openEvery } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// Four projects: sample skips the Test step, bakery does not, bookshop's snapshot has no testSkip (an older engine),
// diner's has a testSkip that is not a boolean. Each pair is the snapshot's value and the value its cards carry.
const RULES = [['sample', true, true], ['bakery', false, false], ['bookshop', undefined, null], ['diner', 'yes', null]];
// The recorded steps of a card that landed with the Test step skipped (track.jq records: its test line is
// `tests skipped`), each with its time.
const RECORDS = [['queued', 20], ['picked', null], ['building', 300], ['review 1 (GO)', 120], ['tests skipped', 1], ['landing', 60], ['pushed', 10]]
  .map(([name, sec], i) => ({ name, state: 'done', sec, at: iso(T0 - 1800000 + i * 60000) }));

// The Board's data for one belt card, one waiting card and one blocked card of each project, as the collector cuts
// them: one `dashboard.sh --publish` (PANELS_JQ in dashboard_panels.sh) on a live feed of those snapshots, with no
// host to read. Run rather than written by hand: only the collector's own run shows that each card carries its own
// project's rule. Called by one case only, so the publisher runs once in the file's run (not when a worker loads it).
function collected() {
  const t = fs.mkdtempSync(path.join(os.tmpdir(), 'track-testskip-'));
  try {
    const out = path.join(t, 'out'), cache = path.join(out, 'cache'), main = path.join(t, 'main');
    for (const d of [cache, path.join(main, 'conveyor'), path.join(t, 'home'), path.join(t, 'ws'), path.join(t, 'scratch')]) fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(main, 'conveyor', 'host.json'), JSON.stringify({ host: 'devbox', ssh: 'devbox', main: '/srv/main', records: RULES.map(([repo]) => ({ repo, main: `/srv/${repo}` })) }));
    const now = iso(T0 - 30000);
    const records = RULES.map(([repo, skip], k) => {
      const belt = { card: `c1-${21 + k}`, issue: 21 + k, title: `Belt card of ${repo}`, step: 'land', review: null, of: 3, stepAt: iso(T0 - 60000), model: 'claude-x', tokens: { claude: 0, codex: 0 },
        usd: null, reading: false, reviews: [], ...timesOf(T0), track: trackOf('+++->.', 'landing') };
      const blocked = { card: `c2-${31 + k}`, issue: 31 + k, title: `Blocked card of ${repo}`, reason: 'the rebase failed', since: iso(T0 - 900000),
        track: trackOf('+++-!.', 'landing failed') };
      const waiting = { card: `c3-${41 + k}`, issue: 41 + k, title: `Waiting card of ${repo}`, sentence: 'Staff see a new button.', since: iso(T0 - 600000),
        track: trackOf('+++->.', 'waiting for approval') };
      const landed = { card: `c4-${51 + k}`, issue: 51 + k, title: `Landed card of ${repo}`, step: 'landed', time: iso(T0 - 1200000), usd: null, reviews: 1, totalSec: 900,
        track: { ...trackOf('+++-++', 'landed'), records: RECORDS } };
      const snap = { time: now, day: now.slice(0, 10), needsYou: { waiting: [waiting], blocked: [blocked], before: [] }, belt: [belt], queue: { next: [] }, landed: [landed], landedCount: 1,
        health: { time: now, loop: true, newest: now, blocked: [], waiting: [], stuck: [], unpushed: [], pushError: null, pushFailingSince: null, gh: true, ghReached: false, diskFreeKb: 500000000, builderCap: 3, models: { claude: 'claude-x', codex: 'gpt-x' } },
        cost: { today: 0, week: 0, perLanded: null, landedAfter: { 1: 0, 2: 0, 3: 0, more: 0 }, unpricedSteps: 0, cards: [] }, ...(skip === undefined ? {} : { testSkip: skip }) };
      return { repo, snap };
    });
    fs.writeFileSync(path.join(out, 'stream.json'), JSON.stringify({ host: 'devbox', reachable: true, error: null, records, stream: { live: true, heardAt: now, since: null, error: null } }));
    const parts = { foremen: { foremen: [], error: null }, limit: { limit: { limit: null }, error: null }, decisions: { decisions: [], unsent: [], error: null }, lanes: { records: [], error: null } };
    for (const [k, v] of Object.entries(parts)) fs.writeFileSync(path.join(cache, `part-${k}.json`), JSON.stringify(v));
    const env = { ...process.env, HOME: path.join(t, 'home'), CONVEYOR_HOST_OS: 'Linux', CONVEYOR_MAIN: main, CONVEYOR_WORKSPACES: path.join(t, 'ws'), CONVEYOR_SCRATCH: path.join(t, 'scratch'), CONVEYOR_DASHBOARD_DIR: out };
    delete env.XDG_CONFIG_HOME; delete env.CONVEYOR_HOOK_FIRE_LOG;
    execFileSync('bash', [path.join(VIEW, '..', 'scripts', 'dashboard.sh'), '--publish'], { env, timeout: 30000, stdio: ['ignore', 'ignore', 'pipe'] });
    return JSON.parse(fs.readFileSync(path.join(out, 'data.js'), 'utf8').replace(/^window\.DASH = /, '').replace(/;\s*$/, '')).panels;
  } finally {
    fs.rmSync(t, { recursive: true, force: true });
  }
}

// The page's cards, written as the collector gives them (the case above checks that it does): for each project k of
// RULES a belt card in Land, a waiting card and a blocked card that failed in Land, each with the testSkip given.
const repoOf = (k) => RULES[k][0];
const beltCard = (k, testSkip) => ({ repo: repoOf(k), card: `c1-${21 + k}`, issue: 21 + k, title: `Belt card of ${repoOf(k)}`, step: 'land', review: null, of: 3, stepAt: iso(T0 - 60000),
  model: 'claude-x', tokens: { claude: 0, codex: 0 }, usd: null, reading: false, reviews: [], ...timesOf(T0), track: trackOf('+++->.', 'landing'), testSkip });
const waitingCard = (k, testSkip) => ({ repo: repoOf(k), card: `c3-${41 + k}`, issue: 41 + k, title: `Waiting card of ${repoOf(k)}`, sentence: 'Staff see a new button.',
  since: iso(T0 - 600000), track: trackOf('+++->.', 'waiting for approval'), testSkip });
const blockedCard = (k, testSkip, marks = '+++-!.') => ({ repo: repoOf(k), card: `c2-${31 + k}`, issue: 31 + k, title: `Blocked card of ${repoOf(k)}`, reason: 'the rebase failed',
  since: iso(T0 - 900000), track: trackOf(marks, 'landing failed'), testSkip });
const dataOf = ({ belt = [], waiting = [], blocked = [] }) => {
  const data = full();
  data.panels.belt.data.cards = belt;
  data.panels.needs.data.cards = { ...data.panels.needs.data.cards, waiting, blocked };
  return data;
};
// Live Floor › On the Belt, with Needs you in the Action Dock.
function page(cards) {
  const w = v2({ list: ['belt', 'needs'], query: '?tab=overview&view=active' });
  deliver(w, dataOf(cards));
  return w;
}
const names = (ol) => Array.from(ol.children, (li) => li.querySelector('.step-name').textContent);
const FIVE = ['Build', 'Review', 'Fix', 'Land', 'Push'], SIX = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
const rowOf = (w, group, card) => Array.from(panel(w, 'needs').querySelectorAll(`[data-group="${group}"] .rows > li`)).find((r) => (r.dataset.key || '').split(/[:\n]/)[1] === card);

// Bug it also catches (issue 1924's follow-up): landed cards and the Belt 3D panel's cards carried no testSkip, so
// Landed today and the 3D card details drew the skipped Test step.
test('Collector: each belt, waiting, blocked and landed card, and each Belt 3D card, carries its own project\'s testSkip, null when the snapshot does not say or says no boolean', () => {
  const p = collected(), want = RULES.map(([repo, , carried]) => [repo, carried]), d3 = p.belt3d.data;
  for (const [what, cards] of [['belt', p.belt.data.cards], ['waiting', p.needs.data.cards.waiting], ['blocked', p.needs.data.cards.blocked], ['landed', p.landed.data.cards],
    ['Belt 3D belt', d3.belt], ['Belt 3D waiting', d3.needs.filter((c) => c.kind === 'waiting')], ['Belt 3D blocked', d3.needs.filter((c) => c.kind === 'blocked')], ['Belt 3D landed', d3.landed]]) {
    // In the order of RULES: landed cards come newest first, and these all landed at one time.
    const got = cards.map((c) => [c.repo, c.testSkip]).sort((a, b) => RULES.findIndex((r) => r[0] === a[0]) - RULES.findIndex((r) => r[0] === b[0]));
    assert.deepEqual(got, want, `the ${what} cards of snapshots with testSkip ${JSON.stringify(RULES.map((r) => r[1]))}: ${JSON.stringify(got)}`);
  }
});

test('On the Belt: a card of a project that skips the Test step draws five steps; rule off or unknown draws six', () => {
  const w = page({ belt: RULES.map(([, , skip], k) => beltCard(k, skip)) });
  for (const [repo, skip, k] of RULES.map(([r, , s], i) => [r, s, i])) {
    const ol = panel(w, 'belt').querySelector(`li[data-key="${repo}:c1-${21 + k}"] ol.track6`);
    assert.ok(ol, `the belt row of ${repo} has a track`);
    assert.deepEqual(names(ol), skip === true ? FIVE : SIX, `the track of ${repo} (testSkip ${skip})`);
    assert.equal(ol.getAttribute('aria-label'), skip === true ? 'Steps: Land, step 4 of 5' : 'Steps: Land, step 5 of 6', `the place of Land among the steps drawn, ${repo}`);
  }
});

// Bug it catches (issue 1947): a card whose test line was skipped (the snapshot's testSkipped) waits to land, and its
// row said "running tests", or, with the rule on, its track hid the Test step, though no test ran. The cards are as the
// engine sends them: after the skipped test line track.jq draws Test skipped and Land now, the belt step tests (the live
// record still names the test step) or landing (waiting for the landing turn).
// Bug it also catches: a Test run in work after that skip (Test now: main moved, the rule changed) was drawn skipped
// and said "waiting to land". A card with no skipped test line says "running tests" as before.
test('On the Belt: a card whose test line was skipped shows the Test step skipped and "waiting to land"; a Test run in work says "running tests"', () => {
  const card = (k, issue, testSkip, step, marks, testSkipped) => ({ ...beltCard(k, testSkip), card: `c5-${issue}`, issue, step, model: null, track: trackOf(marks, step), testSkipped });
  // [project, issue, testSkip, belt step, track, testSkipped, Test step drawn, waits to land]
  const CASES = [['sample', 61, true, 'tests', '++-->.', true, 'skipped', true], ['sample', 65, true, 'landing', '++-->.', true, 'skipped', true],
    ['bakery', 66, false, 'landing', '++-->.', true, 'skipped', true], ['bakery', 62, false, 'tests', '++->..', true, 'now', false],
    ['bakery', 63, false, 'tests', '++->..', false, 'now', false], ['bakery', 64, false, 'tests', '++->..', undefined, 'now', false]];
  const w = page({ belt: CASES.map(([repo, issue, skip, step, marks, ts]) => card(RULES.findIndex((r) => r[0] === repo), issue, skip, step, marks, ts)) });
  for (const [repo, issue, skip, step, marks, ts, state, waits] of CASES) {
    const what = `${repo}'s card ${issue} (testSkip ${skip}, step ${step}, track ${marks}, testSkipped ${ts})`;
    const row = panel(w, 'belt').querySelector(`li[data-key="${repo}:c5-${issue}"]`), ol = row && row.querySelector('ol.track6');
    assert.ok(ol, `the belt row of ${what} has a track`);
    assert.deepEqual(names(ol), SIX, `the track of ${what} keeps its Test step`);
    assert.equal(ol.children[3].dataset.state, state, `the Test step of ${what}`);
    assert.equal(row.textContent.includes('running tests'), step === 'tests' && !waits, `"running tests" in the row of ${what}: ${row.textContent}`);
    assert.equal(row.textContent.includes('waiting to land'), waits, `"waiting to land" in the row of ${what}: ${row.textContent}`);
  }
});

test('Needs you: blocked and waiting cards of a project that skips the Test step draw five steps, the failed step counted among them', () => {
  const w = page({ waiting: RULES.map(([, , skip], k) => waitingCard(k, skip)), blocked: RULES.map(([, , skip], k) => blockedCard(k, skip)) });
  for (const [repo, skip, k] of RULES.map(([r, , s], i) => [r, s, i])) {
    const blocked = rowOf(w, 'blocked', `c2-${31 + k}`), waiting = rowOf(w, 'waiting', `c3-${41 + k}`);
    assert.ok(blocked && waiting, `the Needs you rows of ${repo}'s blocked and waiting cards`);
    assert.deepEqual(names(blocked.querySelector('ol.track6')), skip === true ? FIVE : SIX, `the blocked track of ${repo} (testSkip ${skip})`);
    assert.deepEqual(names(waiting.querySelector('ol.track6')), skip === true ? FIVE : SIX, `the waiting track of ${repo} (testSkip ${skip})`);
    assert.equal(blocked.querySelector('.stopped').textContent, skip === true ? 'Failed at Land (step 4 of 5)' : 'Failed at Land (step 5 of 6)', `the failed step of ${repo}, counted among the steps drawn`);
  }
});

// Bug it catches: a card that failed in Test while the rule was off, read once the rule is on, lost its Test chip and
// with it the summary of the step it stopped in.
test('Needs you: a card that failed in the Test step keeps that step and its summary with the rule on', () => {
  const w = page({ blocked: [blockedCard(0, true, '+++!..')] });
  const li = rowOf(w, 'blocked', 'c2-31');
  assert.deepEqual(names(li.querySelector('ol.track6')), SIX, 'the track of a card failed in Test, testSkip true');
  assert.equal(li.querySelector('.stopped').textContent, 'Failed at Test (step 4 of 6)', 'the summary of the failed Test step, testSkip true');
});

// Bug it catches: a Needs you row kept its key, so turning the rule on kept six chips, and turning it off kept five.
test('Needs you: blocked and waiting rows draw their track again when the rule changes', () => {
  const at = (skip) => ({ waiting: [waitingCard(0, skip)], blocked: [blockedCard(0, skip)] });
  const w = page(at(false));
  const tracks = () => ['blocked', 'waiting'].map((g) => names(rowOf(w, g, g === 'blocked' ? 'c2-31' : 'c3-41').querySelector('ol.track6')));
  assert.deepEqual(tracks(), [SIX, SIX], 'blocked and waiting tracks with testSkip false');
  next(w, dataOf(at(true)));
  assert.deepEqual(tracks(), [FIVE, FIVE], 'blocked and waiting tracks after testSkip turned from false to true');
  assert.equal(rowOf(w, 'blocked', 'c2-31').querySelector('.stopped').textContent, 'Failed at Land (step 4 of 5)', 'the blocked summary after testSkip turned true');
  next(w, dataOf(at(false)));
  assert.deepEqual(tracks(), [SIX, SIX], 'blocked and waiting tracks after testSkip turned from true to false');
});

// "Show the time of every step": the labels of its bars, the card's own (:scope, never an earlier attempt's inside it).
const bars = (det) => Array.from(det.querySelector(':scope > ol.timeline').children, (li) => li.querySelector('.tl-label').firstChild.textContent);
const BARS = (skip) => ['Setup', 'Build', 'Review 1', ...(skip === true ? [] : ['Tests skipped']), 'Land', 'Push'];
const withRecords = (card) => ({ ...card, track: { ...card.track, records: RECORDS } });
const landedCard = (k, testSkip) => ({ repo: repoOf(k), card: `c4-${51 + k}`, issue: 51 + k, title: `Landed card of ${repoOf(k)}`, url: null, step: 'landed', time: iso(T0 - 1200000),
  usd: null, reviews: 1, track: { ...trackOf('+++-++', 'landed'), records: RECORDS }, testSkip,
  earlier: [{ card: `c0-${51 + k}`, start: iso(T0 - 7200000), end: iso(T0 - 5400000), sec: 1800, reason: 'the rebase failed', track: { records: RECORDS } }] });

// F1/F2 of issue 1924's follow-up, its proof input: a card landed with the Test step skipped, its "Show the time of
// every step" in Landed Today. Bug it catches: the timeline, and its earlier attempt's, drew the `tests skipped` row.
test('Landed Today: the timeline of a card, and of its earlier attempt, has no skipped test row with the rule on; rule off or unknown keeps it', () => {
  const w = v2({ list: ['landed'], query: '?tab=overview&view=landed' }), data = full();
  data.panels.landed.data.cards = RULES.map(([, , skip], k) => landedCard(k, skip));
  deliver(w, data);
  for (const [repo, skip, k] of RULES.map(([r, , s], i) => [r, s, i])) {
    const det = panel(w, 'landed').querySelector(`details.track-detail[data-card="c4-${51 + k}"]`);
    assert.ok(det, `the landed card of ${repo} has its timeline`);
    openEvery(w, det);
    assert.deepEqual(bars(det), BARS(skip), `the landed timeline of ${repo} (testSkip ${skip})`);
    assert.deepEqual(bars(det.querySelector(`:scope > details.tl-earlier[data-card="c0-${51 + k}"]`)), BARS(skip), `the earlier attempt's timeline of ${repo} (testSkip ${skip})`);
  }
});

// The same timeline in On the Belt (drawn as its fold opens) and Needs you, and a snapshot with no records (its 17
// summed slots, the tests slot skipped). Bug it catches: these drew the skipped test run with the rule on.
test('On the Belt and Needs you: the timeline has no skipped test run with the rule on, from records or summed slots', () => {
  const slots = (card) => ({ ...card, track: { ...card.track, detail: card.track.detail.map((s) => (s.name === 'tests' ? { ...s, state: 'skipped' } : s)) } });
  const w = page({ belt: RULES.map(([, , skip], k) => withRecords(beltCard(k, skip))), blocked: RULES.map(([, , skip], k) => withRecords(blockedCard(k, skip))),
    waiting: RULES.map(([, , skip], k) => slots(waitingCard(k, skip))) });
  for (const [repo, skip, k] of RULES.map(([r, , s], i) => [r, s, i])) {
    const fold = panel(w, 'belt').querySelector(`li[data-key="${repo}:c1-${21 + k}"] .more > details.track-detail`);
    fold.open = true;
    fold.dispatchEvent(new w.Event('toggle'));
    const open = panel(w, 'belt').querySelector(`li[data-key="${repo}:c1-${21 + k}"] .more > details.track-detail`);
    assert.deepEqual(bars(open), BARS(skip), `the belt timeline of ${repo} (testSkip ${skip})`);
    assert.deepEqual(bars(openEvery(w, rowOf(w, 'blocked', `c2-${31 + k}`).querySelector('details.track-detail'))), BARS(skip), `the blocked timeline of ${repo} (testSkip ${skip})`);
    const tests = bars(openEvery(w, rowOf(w, 'waiting', `c3-${41 + k}`).querySelector('details.track-detail'))).filter((n) => n === 'Tests');
    assert.deepEqual(tests, skip === true ? [] : ['Tests'], `the skipped tests slot in the waiting timeline of ${repo} (testSkip ${skip})`);
  }
});

// Belt 3D's floor is three.js's, which jsdom cannot run: this stand-in keeps the scene's pick() so a case can click a
// card. It runs after v2's page files (o.extra), so its getContext replaces the page's.
const SCENE3D = `HTMLCanvasElement.prototype.getContext = function (k) { return /webgl/.test(k) ? {} : null; };
  window.DASH_BELT3D_SCENE = { createScene(o) { window.scene3d = { o }; return { frame: () => true, resize() {} }; } };`;
// F1/F2: the 3D View's card detail. Bug it catches: it listed all six steps, Test among them, for a project that
// skips the Test step; a Test step the card failed in stays, as it is the step the card stopped in.
test('3D View: a card\'s details list no Test step with the rule on, but keep a Test step that failed', async () => {
  const data = full(), d3 = data.panels.belt3d.data;
  d3.landed = RULES.map(([, , skip], k) => { const c = landedCard(k, skip); return { ...c, track: { ...c.track, records: undefined }, earlier: undefined }; });
  d3.needs = [{ ...blockedCard(0, true, '+++!..'), card: 'c2-99', issue: 99, kind: 'blocked', reviews: [], usd: null }];
  const w = v2({ tab: 'belt3d', extra: SCENE3D });
  deliver(w, data);
  await settle();
  const six = () => Array.from(panel(w, 'belt3d').querySelectorAll('.b3-detail .b3-six li'), (li) => li.childNodes[1].textContent);
  for (const [repo, skip, k] of RULES.map(([r, , s], i) => [r, s, i])) {
    w.scene3d.o.pick(`${repo}:c4-${51 + k}`);
    assert.deepEqual(six(), skip === true ? FIVE : SIX, `the 3D details of ${repo}'s landed card (testSkip ${skip})`);
  }
  w.scene3d.o.pick('sample:c2-99');
  assert.deepEqual(six(), SIX, 'the 3D details of a card failed in Test, testSkip true');
});
