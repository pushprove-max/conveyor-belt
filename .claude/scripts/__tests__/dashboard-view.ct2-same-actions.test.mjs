// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page (index.html) offers the actions of .claude/dashboard/actions.json, the list the /units pane's
// Actions tab offers too (issue 2011): the loop bar (panels/board.js, Live Floor › On the Belt), Push and tests
// (parts/board-push.js, Live Floor › Push & Checks), Pause all projects (head.js, in Machine Pulse), the card actions
// of Needs you (panels/needs.js, in the Action Dock), the Release panel's Release without tests (panels/release.js,
// Live Floor › Release), and a card's buttons on the belt (panels/belt.js, in the card's Inspector:
// parts/belt-inspect.js). hooks/units.test.tsx asserts the same set for the pane with the same snapshot, but for its
// BOARD_ONLY ids: the belt's card buttons, which the pane does not offer. Shared setup: dashboard-view.helpers.mjs
// and dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import { T0, iso, P, VIEW, deliver, next, settle, full, later, read, trackOf, cases } from './dashboard-view.helpers.mjs';
import { v2, shown, pulseHead } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);

// The snapshot: the project running, one landed card not pushed, a full test suite and no run of it under way, an open
// pull request, #12 waiting for your yes, #13 blocked for a reason that has a Fix (panels/needs.js FIXES), the split
// part c9-0 blocked on no sibling, the held pipeline change #90, c4-5 on the belt in its Test step with a test failed, and release 1.3.0 refused (its record not released). No question waits, so Needs you has no answer box.
// paused: the same, with the project and the machine paused, so Resume and Resume all projects show.
function snapshot(paused) {
  const d = full();
  Object.assign(d.panels.board.data, { landingPr: { number: 2011, cards: 2, url: 'https://github.com/example/sample-project/pull/2011' },
    unpushed: [{ card: 'c1-7', issue: 7 }], fullTest: { command: true, why: null, running: null, last: null } });
  Object.assign(d.panels.needs.data, { decisions: [], cards: {
    waiting: [{ repo: 'sample', card: 'c1-12', issue: 12, title: 'Button copy', sentence: 'Staff see a new button.', since: iso(T0 - 600000), url: `${P}/12` }],
    blocked: [{ repo: 'sample', card: 'c2-13', issue: 13, title: 'Logo upload', reason: 'worktree: the kept patch of card c2-13 could not be taken out of the worktree', since: iso(T0 - 900000), url: `${P}/13` },
      { repo: 'sample', card: 'c9-0', issue: 0, name: 'Split part of #40', waitsOn: null, title: 'Second slice', reason: 'review 3 was NO-GO', since: iso(T0 - 800000), url: null }],
    pipeline: [{ repo: 'sample', issue: 90, title: 'Deploy step change', url: `${P}/90`, parent: 40 }],
  } });
  d.panels.release.data.records[0].suites = [{ kind: 'release', version: '1.3.0', step: 'release-prep', sha: 'b'.repeat(40), since: iso(T0 - 700000), ended: iso(T0 - 600000), state: 'refused', reasons: [] }];
  Object.assign(d.panels.belt.data.cards[1], { step: 'tests', acts: ['land', 'fix', 'shut'], track: trackOf('+++>..', 'tests', { tests: { done: 4, of: 10, failed: 1 } }) });
  if (paused) { d.panels.board.data.control.mode = 'pause'; d.panels.machine.data.state = 'paused'; }
  return d;
}

// A card's Inspector (#card-inspect) at its Seats & Actions, where v2 draws the card's buttons, opened from its row in
// On the belt.
function inspector(w, key) {
  shown(w, 'belt').querySelector(`li[data-key="${key}"] [data-act="inspect"]`).click();
  const insp = w.document.getElementById('card-inspect');
  insp.querySelector('.insp-tabs [data-tab="seats"]').click();
  if (insp.hidden) throw new Error(`the Inspector of ${key} stays hidden`);
  return insp;
}
// The places the six files draw their buttons in, each shown as a user shows it (of On the belt, one card's buttons:
// each card has the same ones) (of the Release panel, only Release without tests: its other buttons send
// release-run, which the pane does not offer). Left out: each panel's frame (.tool, .show-all: app.js's), and in
// Needs you a card's Settings and Pick for me (.board-seats: parts/board-cards.js) and a split part's Change Done-when
// (.part-amend: parts/needs-amend.js), which the pane does not offer; and the buttons that only show more of a list
// (list-more, list-all) or unfold the head (machine-fold), which post nothing.
const SCOPES = {
  'board-loop': (w) => shown(w, 'board-loop'),
  'board-push': (w) => shown(w, 'board-push'),
  needs: (w) => shown(w, 'needs'),
  'machine head': (w) => pulseHead(w),
  'release skip': (w) => shown(w, 'release').querySelector('.release-skip'),
  'widgetshop:c4-5': (w) => inspector(w, 'widgetshop:c4-5').querySelector('.card-acts'),
};
const OTHER = '.tool, .show-all, .board-seats, .part-amend, [data-act="list-more"], [data-act="list-all"], [data-act="machine-fold"]';
// The ids the Board posts as another action (POSTS, LEADS) or to /machine (MACHINE), read from control_cli.py, which maps them.
const CLI = JSON.parse(execFileSync('python3', ['-I', '-c', `import sys, json; sys.path.insert(0, ${JSON.stringify(path.join(VIEW, '..', 'scripts'))}); import control_cli as c; print(json.dumps({"posts": c.POSTS, "leads": c.LEADS, "machine": c.MACHINE}))`], { encoding: 'utf8' }));
// The actions.json id of one post: an id whose LEADS form fits the body (its action, its added arguments first), else
// one whose POSTS form fits it (its action, its added arguments last), else the body's action. control_cli.py refuses fix with under two arguments. Fix and Retry fresh send one shape (retry
// <target> --fresh): Fix's target is an issue number, Retry fresh's a card id (needs.js target()), which POSTS cannot say.
const idOf = ({ url, body }) => {
  if (url === 'machine') return Object.keys(CLI.machine).find((k) => CLI.machine[k] === body.action) || `machine ${body.action}`;
  const { action, args } = body;
  const led = Object.keys(CLI.leads).find((k) => CLI.leads[k][0] === action && CLI.leads[k][1].every((m, i) => args[i] === m));
  if (led) return led;
  const fits = Object.keys(CLI.posts).filter((k) => {
    const [to, more] = CLI.posts[k];
    return to === action && args.length >= more.length && more.every((m, i) => args[args.length - more.length + i] === m) && (k !== 'fix' || args.length > 1);
  });
  // A pane id the Board posts as its own action (full-test-push, not full-test with push) is no Board post: the server
  // has no such action (dashboard_server_control.py args_ok()), so it counts as no actions.json id.
  const paneOnly = action in CLI.posts || action in CLI.leads || action in CLI.machine;
  if (fits.length < 2) return fits[0] || (paneOnly ? `unrouted ${action}` : action);
  return fits.includes('fix') && /^[1-9][0-9]*$/.test(String(args[0])) ? 'fix' : fits.find((k) => k !== 'fix');
};

// Bug it catches: a Board post of a pane id as its own action (Push landed sending full-test-push, not full-test with
// push, which the server refuses) counted as that id, so the test below passed on a button the server refuses.
test('a pane id posted as its own action is no actions.json id', () => {
  for (const id of [...Object.keys(CLI.posts), ...Object.keys(CLI.leads)]) {
    const post = { url: 'control', body: { action: id, args: ['1'] } };
    assert.notEqual(idOf(post), id, `idOf(${JSON.stringify(post)})`);
  }
  assert.equal(idOf({ url: 'control', body: { action: 'full-test', args: ['push'] } }), 'full-test-push', 'the real route still counts');
});

// Bug it catches: the Board and the /units pane out of step, an action of actions.json with no button on the Board, a
// Board button in these places that posts nothing, or one that sends an action the file does not name. Each button of
// the snapshot, running then paused, is pressed (again when its first press only arms it) while the host refuses, so
// every button of an entry stays, and each press must post once.
test('the Board\'s buttons send every action of actions.json for the snapshot of the pane\'s case, running then paused', async () => {
  const w = v2({ open: ['release'] });
  const flush = async () => { for (let i = 0; i < 5; i += 1) await settle(); };
  const buttons = (s) => Array.from(SCOPES[s](w).querySelectorAll('button')).filter((b) => !b.closest(OTHER));
  const find = ([s, act, i]) => buttons(s).filter((b) => b.dataset.act === act)[i] || null;
  const name = ([s, act, i]) => `${s} ${act} #${i}`;
  w.reply = { ok: false, status: 409, text: () => Promise.resolve('refused by the test') };
  for (const [paused, give] of [[false, deliver], [true, next]]) {
    give(w, snapshot(paused));
    await flush();
    // A button by its place, its data-act and its rank among those: a draw after a press makes each button anew.
    const seen = new Map();
    const places = Object.keys(SCOPES).flatMap((s) => buttons(s).map((b) => {
      const k = `${s} ${b.dataset.act}`, i = seen.get(k) || 0;
      seen.set(k, i + 1);
      return [s, b.dataset.act, i];
    }));
    // The fields a press reads (Approve with this condition, Decline's why) are filled, so their buttons send.
    for (const f of shown(w, 'needs').querySelectorAll('.answer textarea, .answer input')) { f.value = 'a reason'; f.dispatchEvent(new w.Event('input')); }
    for (const at of places) {
      later(w);
      const sent = w.posts.length, b = find(at);
      assert.ok(b && !b.disabled, `${name(at)} can be pressed (paused: ${paused})`);
      b.click();
      await flush();
      if (w.posts.length === sent) {
        const again = find(at);
        assert.ok(again && again.hasAttribute('data-armed'), `${name(at)} posts or arms on its first press (paused: ${paused})`);
        again.click();
        await flush();
      }
      assert.equal(w.posts.length, sent + 1, `${name(at)} posts once (paused: ${paused}): ${JSON.stringify(w.posts.slice(sent))}`);
    }
  }
  const want = [...new Set(JSON.parse(read('actions.json')).map((x) => x.id))].sort();
  const got = [...new Set(w.posts.filter((p) => p.url === 'control' || p.url === 'machine').map(idOf))].sort();
  assert.deepEqual(got, want, `the actions the Board's buttons sent:\n${JSON.stringify(w.posts)}`);
  assert.deepEqual(w.posts.filter((p) => p.url !== 'control' && p.url !== 'machine'), [], 'no post to another address');
});
