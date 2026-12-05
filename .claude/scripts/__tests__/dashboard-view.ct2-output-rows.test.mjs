// SPDX-License-Identifier: Apache-2.0
// Health's lists, Health's one-line errors and a blocked Fast lane landing read as plain rows and lines, not one block
// of text, on Control Tower v2's page (index.html): Health at Telemetry's Health Status, Lanes at Live Floor's Lanes. Bug
// it catches: the Flaky tests list ran its cases together in one paragraph, a git error showed as git printed it, and a
// blocked landing's reason ran on beside its chip, so the owner had to read raw text to find what failed. A test
// step's log keeping its mono block is in dashboard-view.ct2-dock-2. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { deliver, full, withOpen, cases, outText, settle, openEvery } from './dashboard-view.helpers.mjs';
import { v2, shown, telemetryPage as page, dd } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const P = 'https://github.com/example/sample/issues';
// A row's name, its count chip and its issue link (null when none).
const row = (li) => [li.querySelector('.finding-text').textContent, li.querySelector('.chip').textContent, li.querySelector('a.issue')?.getAttribute('href') ?? null];

test('v2 Health: each flaky case is one row with its name, count chip and issue link, with no mono block', () => {
  const data = full(), r = data.panels.health.data.records[0];
  r.repoUrl = 'https://github.com/example/sample';
  r.flaky = [{ case: 'b.test: flaky', count: 3, issue: 16, url: `${P}/16` }, { case: 'c.test: other', count: 1, issue: null, url: null },
    { case: 'd.test', count: 1, issue: null, url: null }];
  const w = page('health');
  deliver(w, data);
  openEvery(w, dd(w, 'Flaky tests').querySelector(':scope > details.output'));  // its lines are built once it opens (#2628)
  // One line a test file, each with its cases under it (the file lines: dashboard-view.ct2-telemetry).
  const files = Array.from(dd(w, 'Flaky tests').querySelectorAll(':scope > details.output > ul > li.output-finding'));
  const flaky = files.flatMap((li) => Array.from(li.querySelectorAll(':scope > ul > li.output-finding')));
  assert.deepEqual(flaky.map(row), [['flaky', '3 times', `${P}/16`], ['other', '1 time', null], ['No case named: the run named the file only', '1 time', null]]);
  for (const li of flaky) assert.equal(li.querySelector('.output-rows'), null, 'no output box in a row');
  // Bug #437: a flaky case's file was plain text, unlike a declined finding's paths: each is code
  // linked to the file in the record's repository, a case with no issue filed too, and a whole file the run named no
  // case of (d.test: conveyor/lib/testrun.sh notpassed gives the file alone, with no ": ").
  const file = (li) => [li.querySelector('.finding-text code.why-code').textContent, li.querySelector('.finding-text a.finding-file')?.getAttribute('href') ?? null];
  const blob = 'https://github.com/example/sample/blob/HEAD';
  assert.deepEqual(files.map(file), [['b.test', `${blob}/b.test`], ['c.test', `${blob}/c.test`], ['d.test', `${blob}/d.test`]]);
});

test('v2 Health: a one-line git error is a plain sentence, the raw line under a closed "Raw error"; a one-line raw error has no failures list', () => {
  const data = full(), hd = data.panels.health.data;
  const git = 'origin/main could not be fetched: fatal: Could not read from remote repository.';
  hd.update = { checkedAt: null, head: 'abc1234', error: git, moved: null };
  hd.accounts = { list: [], error: 'could not read the host file: Permission denied' };
  hd.stream = { live: false, heardAt: null, since: null, error: 'the snapshot of buildhost failed: jq: parse error', writtenAt: null };
  const w = page('health');
  deliver(w, data);
  const code = dd(w, 'Dashboard code'), raw = code.querySelector(':scope > details.output');
  assert.equal(code.querySelector(':scope > .detail').textContent, 'The Board could not get main from GitHub.');
  assert.ok(raw && !raw.open, 'the raw error is folded, closed');
  assert.equal(raw.querySelector('summary').textContent, 'Raw error');
  assert.equal(outText(raw), git, 'the raw line, as git gave it, a row');
  const host = dd(w, 'Host accounts');
  assert.equal(host.querySelector(':scope > .detail').textContent, 'Could not read the host file.');
  assert.equal(host.querySelector(':scope > details.output .output-fails'), null, 'the only line is not said twice as a failure');
  const feed = dd(w, 'Age of the data on this page');
  assert.equal(feed.querySelector(':scope > .detail').textContent, 'The snapshot of buildhost failed.');
  assert.equal(feed.querySelector(':scope > details.output > summary').textContent, 'Raw error');
  assert.equal(outText(feed.querySelector(':scope > details.output')), 'the snapshot of buildhost failed: jq: parse error');
});

// Bug it catches: an error with no ": " (its sentence is the whole line) and an expired login (HTTP 401, said in the
// Board's own sentence) showed no "Raw error" and no Copy output, so the owner could not copy the host's error.
test('v2 Health: a one-line error its sentence says whole, and an expired login, still keep the raw error with Copy output', () => {
  const data = full(), hd = data.panels.health.data;
  const merge = 'a merge is in progress in the checkout; it is left as it is', expired = 'HTTP 401 Unauthorized';
  hd.update = { checkedAt: null, head: 'abc1234', error: merge, moved: null };
  hd.accounts = { error: null, list: [{ machine: null, name: 'default', email: 'noreply@example.com', usedPct: null, fiveHourPct: null,
    resetsAt: null, readAt: null, error: expired, usedFor: ['build'] }] };
  const w = page('health');
  deliver(w, data);
  for (const [label, sentence, raw] of [['Dashboard code', 'a merge is in progress in the checkout; it is left as it is', merge],
    ['Account default on this machine', 'this login has expired: sign in again on this machine', expired]]) {
    const r = dd(w, label), out = r.querySelector(':scope > details.output');
    assert.ok(Array.from(r.querySelectorAll(':scope > .detail'), (s) => s.textContent).includes(sentence), label);
    assert.equal(out && out.querySelector('summary').textContent, 'Raw error', `${label}: the raw error is folded under it`);
    assert.equal(outText(out), raw, `${label}: as the host gave it`);
    assert.equal(out.querySelector('button.output-copy').textContent, 'Copy the raw text', `${label}: Copy the raw text`);
  }
});

test('v2 Lanes: a blocked Fast lane landing shows its reason as one plain line, then its log under "Show output" in mono', () => {
  const data = full();
  const reason = 'the changed tests failed again after their one fix round (exit 1); nothing landed.\nsecond line of the reason';
  data.panels.lanes.data.records[0].fast.landing = { state: 'blocked', card: 'c9-123', reason, tail: 'not ok 1 - pays once\nnot ok 2 - refunds' };
  const w = v2({ query: '?tab=overview&view=lanes', list: ['lanes'] });
  deliver(w, data);
  const li = shown(w, 'lanes').querySelector('li[data-lane="Fast lane"]');
  const why = li.querySelector('.landing-reason'), out = li.querySelector(':scope > details.output');
  assert.equal(why.textContent, 'the changed tests failed again after their one fix round (exit 1); nothing landed.');
  assert.equal(why.title, reason, 'the whole reason on hover');
  assert.ok(why.compareDocumentPosition(out) & 4, 'the reason line comes before the log');
  assert.equal(out.querySelector('summary').textContent, 'Show output');
  assert.equal(outText(out), 'not ok 1 - pays once\nnot ok 2 - refunds');
  assert.equal(why.previousElementSibling.textContent, 'Landing: blocked', 'the chip line above it carries no reason');
});

// A raw error that quotes a command, with a labelled line, a line said twice and a plain line, as Health's Dashboard code row gets it.
const CMD_ERROR = ["the Board could not get main from GitHub: Command 'git fetch origin main' returned non-zero exit status 128.",
  "fatal: unable to access 'https://example.com/sample.git/'", 'retrying', 'retrying', 'https://example.com/help:1 gave no answer',
  'the step that ran it on the build box xx: a label of 40 characters'].join('\n');
// changed: the Board's held issues too, #76 held again after an edit (Show the change), each text of two lines. o:
// v2()'s options.
const withCmdError = (o = {}, changed = false) => {
  const data = changed ? withOpen() : full();
  if (changed) Object.assign(data.panels.board.data.open.held[0], { reasons: [{ kind: 'you', changed: 'someone' }],
    changed: { by: 'someone', before: 'Split it in two.\nLand each part.', now: 'Split it in three.\nLand each part.' } });
  data.panels.health.data.update = { checkedAt: null, head: 'abc1234', error: CMD_ERROR, moved: null };
  data.panels.lanes.data.records[0].fast.landing = { state: 'blocked', card: 'c9-123', reason: 'tests failed', tail: 'not ok 1 - pays once\nERROR: refunds' };
  const w = v2(o);
  deliver(w, data);
  return w;
};

// Bug it catches (#1884 D6): a raw error showed the command it ran inside one line of text, and a "fatal: ..." line
// as one string, so the owner had to pick the command out by eye. Each line now has its own part.
test('v2 Health: a Raw error that quotes a command draws a Command part with a code block; a label line its label and value; another line a list item', () => {
  const w = withCmdError({ list: ['health'], query: '?tab=overview&view=health' }), out = dd(w, 'Dashboard code').querySelector(':scope > details.output');
  const rows = Array.from(out.querySelectorAll('ol.output-rows > li.output-line'));
  const part = (li) => Array.from(li.querySelectorAll('.finding-part'), (p) => [p.dataset.part, p.querySelector('.finding-part-value').textContent]);
  assert.equal(rows.length, 5, `five rows for ${JSON.stringify(CMD_ERROR)}: the two equal lines are one`);
  assert.deepEqual(part(rows[0]), [['Command', 'git fetch origin main']], `the quoted command of ${JSON.stringify(rows[0].dataset.line)}`);
  assert.ok(rows[0].querySelector('.finding-part[data-part="Command"] code.finding-code'), 'the command is a code block');
  assert.equal(rows[0].querySelector('.output-said').textContent, 'the Board could not get main from GitHub: returned non-zero exit status 128.', 'its other words');
  assert.deepEqual(part(rows[1]), [['fatal', "unable to access 'https://example.com/sample.git/'"]], `label and value of ${JSON.stringify(rows[1].dataset.line)}`);
  assert.equal(rows[2].querySelector('.finding-part'), null, 'a plain line has no part');
  assert.equal(rows[2].textContent, 'retrying ×2');
  assert.equal(rows[3].querySelector('.finding-part'), null, `a URL's colon is no label: ${JSON.stringify(rows[3].dataset.line)}`);
  assert.equal(rows[4].querySelector('.finding-part'), null, `a label of 40 characters is no label: ${JSON.stringify(rows[4].dataset.line)}`);
  assert.equal(outText(out), CMD_ERROR.replace('retrying\nretrying', 'retrying ×2'));
});

// Bug it catches: CMD_ERROR has several lines, so Health draws it as Show output (plain()), and the case above never
// ran the one-line path (healthError) whose fold is "Raw error". A one-line error that quotes a command draws its
// Command part with a code block there too.
test('v2 Health: a one-line error that quotes a command draws a Command part with a code block under Raw error', () => {
  const data = full(), one = CMD_ERROR.split('\n')[0];
  data.panels.health.data.update = { checkedAt: null, head: 'abc1234', error: one, moved: null };
  const w = page('health');
  deliver(w, data);
  const out = dd(w, 'Dashboard code').querySelector(':scope > details.output');
  assert.equal(out.querySelector('summary').textContent, 'Raw error', `the fold of the one-line error ${JSON.stringify(one)}`);
  const rows = Array.from(out.querySelectorAll('ol.output-rows > li.output-line'));
  assert.equal(rows.length, 1, `one row for ${JSON.stringify(one)}`);
  assert.ok(rows[0].querySelector('.finding-part[data-part="Command"] code.finding-code'), `the command of ${JSON.stringify(one)} is a code block`);
  assert.equal(rows[0].querySelector('.finding-part[data-part="Command"] .finding-part-value').textContent, 'git fetch origin main');
});

// Bug it catches (#1884): the output's raw text was reached only by a Copy output button that behaved unlike the
// review's Copy. It is now the last part of each output, named Copy the raw text, and acts as the review's button.
test('v2 Health: an output ends with "Copy the raw text", which copies its raw text and says Copied for 2 seconds', async () => {
  const w = withCmdError({ list: ['health'], query: '?tab=overview&view=health' }), out = dd(w, 'Dashboard code').querySelector(':scope > details.output');
  const button = out.lastElementChild;
  assert.ok(button.matches('button.output-copy'), 'the last part of the output');
  assert.equal(button.textContent, 'Copy the raw text');
  const copied = [], timers = [];
  Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  w.setTimeout = (fn, ms) => { timers.push([fn, ms]); return timers.length; };
  button.click();
  await settle();
  assert.deepEqual(copied, [outText(out)], 'the raw text, each line as its row holds it');
  assert.equal(button.textContent, 'Copied');
  assert.deepEqual(timers.map((t) => t[1]), [2000], 'for 2 seconds');
  timers[0][0]();
  assert.equal(button.textContent, 'Copy the raw text', 'then its label again');
});

// Each fold of the page opened, as the owner would: a fold opened can draw more folds, so it goes on until none is closed.
// Show the change (a held card's text at your yes beside the text now) is a button, not a fold: it is clicked too.
const SHOW_CHANGE = '[data-act="show-change"][aria-expanded="false"]';
const openAll = (w) => {
  for (let i = 0; i < 20; i += 1) {
    const shut = Array.from(w.document.querySelectorAll('details:not([open])')), change = Array.from(w.document.querySelectorAll(SHOW_CHANGE));
    if (!shut.length && !change.length) return;
    shut.forEach((d) => { d.open = true; d.dispatchEvent(new w.Event('toggle')); });
    change.forEach((b) => b.click());
  }
  assert.fail(`folds still closed after 20 rounds: ${w.document.querySelectorAll(`details:not([open]), ${SHOW_CHANGE}`).length}`);
};
// Bug it catches (#1884 D4): outputs on the Overview tab (Live Floor, Queue and Telemetry) and Rules showed as a raw
// text block (pre, .output-text) the owner had to read whole. Bug it catches too: the page had no issue held again
// after an edit and Show the change was never clicked, so a raw block in either side of the change went unseen. Held
// #76 here was changed after the yes, its texts of two lines. Every panel of the tab is drawn, the ones of another
// view of it too (marked data-ct-off), so each is checked; but the Board, drawn only while its view is shown
// (parts/board-push.js), so the Overview tab opens at Queue's Held & Queued.
for (const [tab, view] of [['overview', 'board'], ['rules', null]]) {
  test(`v2 ${tab}: with each panel drawn and each fold opened, no visible pre and no visible .output-text`, () => {
    const w = withCmdError(view ? { query: `?tab=${tab}&view=${view}` } : { tab }, true);
    openAll(w);
    const seen = Array.from(w.document.querySelectorAll('pre, .output-text')).filter((x) => !x.closest('[hidden]'));
    assert.deepEqual(seen.map((x) => `${x.tagName.toLowerCase()}.${x.className}`), [], `raw text blocks on ${tab}`);
    if (tab === 'overview') {
      assert.ok(w.document.querySelector('ol.output-rows'), 'its outputs are drawn, as rows');
      // v2 draws the change as a side-by-side diff (parts/board-cards.js changeView): a row a line on each side.
      const diff = w.document.querySelector('.bcard[data-issue="76"] .rules-change .diff-split');
      assert.deepEqual(['left', 'right'].map((s) => diff && diff.querySelectorAll(`.d-row[data-side="${s}"]`).length), [2, 2],
        'Show the change of held #76 is open, each side drawn as rows');
    }
  });
}
