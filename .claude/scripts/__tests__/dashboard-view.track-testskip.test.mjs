// SPDX-License-Identifier: Apache-2.0
// A card's track leaves out the Test step for a project with the rule Skip the Test step on (the snapshot's testSkip,
// issue 1924): On the belt and Needs you draw five steps, Build, Review, Fix, Land, Push. With the rule off, or a
// snapshot that does not say (an older engine), the track keeps all six. Bug it catches: the Test step of every card
// of such a project took its place on the Board and only ever said "skipped".
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { T0, iso, VIEW, boot, panel, deliver, next, full, trackOf, timesOf, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// Four projects: sample skips the Test step, bakery does not, bookshop's snapshot has no testSkip (an older engine),
// diner's has a testSkip that is not a boolean. Each pair is the snapshot's value and the value its cards carry.
const RULES = [['sample', true, true], ['bakery', false, false], ['bookshop', undefined, null], ['diner', 'yes', null]];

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
      const snap = { time: now, day: now.slice(0, 10), needsYou: { waiting: [waiting], blocked: [blocked], before: [] }, belt: [belt], queue: { next: [] }, landed: [], landedCount: 0,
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
function page(cards) {
  const w = boot({ list: ['belt', 'needs'] });
  deliver(w, dataOf(cards));
  return w;
}
const names = (ol) => Array.from(ol.children, (li) => li.querySelector('.step-name').textContent);
const FIVE = ['Build', 'Review', 'Fix', 'Land', 'Push'], SIX = ['Build', 'Review', 'Fix', 'Test', 'Land', 'Push'];
const rowOf = (w, group, card) => Array.from(panel(w, 'needs').querySelectorAll(`[data-group="${group}"] .rows > li`)).find((r) => (r.dataset.key || '').split(/[:\n]/)[1] === card);

test('Collector: each belt, waiting and blocked card carries its own project\'s testSkip, null when the snapshot does not say or says no boolean', () => {
  const p = collected(), want = RULES.map(([repo, , carried]) => [repo, carried]);
  for (const [what, cards] of [['belt', p.belt.data.cards], ['waiting', p.needs.data.cards.waiting], ['blocked', p.needs.data.cards.blocked]]) {
    const got = cards.map((c) => [c.repo, c.testSkip]);
    assert.deepEqual(got, want, `the ${what} cards of snapshots with testSkip ${JSON.stringify(RULES.map((r) => r[1]))}: ${JSON.stringify(got)}`);
  }
});

test('On the belt: a card of a project that skips the Test step draws five steps; rule off or unknown draws six', () => {
  const w = page({ belt: RULES.map(([, , skip], k) => beltCard(k, skip)) });
  for (const [repo, skip, k] of RULES.map(([r, , s], i) => [r, s, i])) {
    const ol = panel(w, 'belt').querySelector(`li[data-key="${repo}:c1-${21 + k}"] ol.track6`);
    assert.ok(ol, `the belt row of ${repo} has a track`);
    assert.deepEqual(names(ol), skip === true ? FIVE : SIX, `the track of ${repo} (testSkip ${skip})`);
    assert.equal(ol.getAttribute('aria-label'), skip === true ? 'Steps: Land, step 4 of 5' : 'Steps: Land, step 5 of 6', `the place of Land among the steps drawn, ${repo}`);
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
