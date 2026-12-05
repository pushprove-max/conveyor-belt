// SPDX-License-Identifier: Apache-2.0
// Control Tower v2 (index.html): runs of text a panel draws as one string, drawn again as parts (textParts,
// parts/app-parts.js): a long text of two sentences or more as one list item a sentence, a card title that is a finding
// as its level, sentence and place, a long Metrics step line as one small item a part, and a long code span as its own
// code block. The earlier attempt's parts are in dashboard-view.ct2-belt-5. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { panel, deliver, full, cases, iso, T0, act, ruled, settle, refresh, factText } from './dashboard-view.helpers.mjs';
import { v2 } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const dd = (w, label) => panel(w, 'health').querySelector(`dt[data-check="${label}"]`).nextElementSibling;
const items = (el) => Array.from(el.querySelectorAll(':scope > ul.text-sentences > li'), (li) => li.textContent);

// Bug it catches: a Health next step of several sentences ran on as one paragraph, so the owner read a block of text
// to find each thing to do. Each sentence is now its own list item after a Next: label; the text itself is kept.
test("Health: a long 'Next:' text draws one list item a sentence, with its Next: label; a short or one-sentence one stays a line", () => {
  const data = full(), r = data.panels.health.data.records[0];
  // The push check's next step while Conveyor's own fix card builds: four sentences, over 150 characters.
  Object.assign(r, { pushFailingSince: iso(T0 - 480000), pushError: { reason: 'push-checks: FAILED typecheck-web', kind: 'check', check: 'typecheck-web',
    fix: { card: 'c20261115T115900-sample-0', issue: 0, state: 'build', needsYou: false } } });
  // One sentence over 150 characters: no list.
  r.quarantined = [{ line: 3, field: 'step', time: '2026-11-09T01:00:00Z' }];
  // The feed down: its row's next step is two sentences under 150 characters.
  data.panels.health.data.stream = { live: false, heardAt: null, since: null, error: null, writtenAt: null };
  const w = v2({ list: ['health'] });
  deliver(w, data);
  const next = dd(w, 'Last push').querySelector('.check-next');
  const said = "Next: Conveyor's fix card c20261115T115900-sample-0 is at build. The push waits until a fix lands on main. When that card lands, Conveyor pushes if Auto-push landed cards is on. If it is off, use Push now.";
  assert.equal(next.querySelector(':scope > .board-label').textContent, 'Next:', `the label of ${said}`);
  assert.deepEqual(items(next), ["Conveyor's fix card c20261115T115900-sample-0 is at build. ", 'The push waits until a fix lands on main. ',
    'When that card lands, Conveyor pushes if Auto-push landed cards is on. ', 'If it is off, use Push now.'], `one item a sentence of ${said}`);
  assert.equal(next.textContent, said, 'the words are kept as written');
  const one = dd(w, 'Records set aside').querySelector('.check-next');
  assert.ok(one.textContent.length >= 150 && !one.querySelector('ul'), `one sentence stays a line: ${one.textContent}`);
  const feed = dd(w, 'Age of the data on this page').querySelector('.check-next');
  assert.ok(feed.textContent.length < 150 && !feed.querySelector('ul'), `a short text stays a line: ${feed.textContent}`);
  // Issue 2641: a line kept its "Next:" as plain text while a list showed the label (NEXT:): each now shows the same
  // label, the words kept as written.
  for (const el of [one, feed]) {
    assert.deepEqual(Array.from(el.children, (c) => [c.className, c.textContent]), [['board-label text-next', 'Next:']], `the label of ${el.textContent}`);
    assert.match(el.textContent, /^Next: \S/, 'the words are kept as written');
  }
});

// Bug it catches: a panel draw that ran textParts() twice over the same rows (a refresh with the same part, same()) made
// a list of a list, or a second Next: label. The Stuck cards row with one card stopped by a signal and one stuck for
// another reason says four sentences.
test("Health: a 'Next:' text drawn again keeps its one list of items, with one Next: label", () => {
  const data = full(), r = data.panels.health.data.records[0];
  r.stuck = [{ card: 'c1-12', issue: 12, step: 'build', since: '2026-11-09T16:50:00Z', stopped: { pid: 4321, of: 'card', since: '2026-11-09T16:55:00Z' } },
    { card: 'c2-13', issue: 13, step: 'review', since: '2026-11-09T16:40:00Z' }];
  const w = v2({ list: ['health'] });
  deliver(w, data);
  const next = () => dd(w, 'Stuck cards').querySelector('.check-next');
  const want = ["#12: the card's process is stopped by a signal, and nothing retries it. ", 'Send it SIGCONT: kill -CONT 4321. ',
    'Conveyor stops a stuck session and tries it again by itself. ', "If the session stays stuck, read the card's last step in On the belt."];
  assert.deepEqual(items(next()), want, `one item a sentence of ${next().textContent}`);
  r.stuck[0].since = '2026-11-09T16:51:00Z';
  refresh(w);
  deliver(w, data);
  assert.deepEqual(items(next()), want, 'drawn again, the same items, none twice');
  assert.equal(next().querySelectorAll('.board-label').length, 1, 'one Next: label');
  // The redraw above replaced the rows (the snapshot changed), so textParts() also runs again on the same rows as drawn.
  const before = next();
  passOf(w)(panel(w, 'health'));
  assert.equal(next(), before, 'textParts() again on the same rows replaces no row');
  assert.deepEqual(items(next()), want, `textParts() again on the same rows, the same items, none twice: ${next().innerHTML}`);
  assert.equal(next().querySelectorAll('.board-label').length, 1, `textParts() again on the same rows, one Next: label: ${next().innerHTML}`);
  assert.equal(next().querySelectorAll('ul').length, 1, `textParts() again on the same rows, one list: ${next().innerHTML}`);
});

// textParts() (app-parts.js), as app.js hands it to its parts: called on rows drawn here, as a panel's draw
// calls it on the rows it drew.
const passOf = (w) => { let app = null; w.DASH_APP.core((a) => { app = a; return {}; }); return app.textParts; };
const three = 'Free space on the disk that holds the cards folder. Picks start again on their own once free space is over the floor. '
  + 'The Board reads it again in about a minute.';

// Bug it catches (D7 of the parent issue): a Health "Next:" text of three sentences was one paragraph, not three items;
// and a state's detail, a foot line and a hint of several sentences ran on the same way. Each draws one item a
// sentence; a text with elements in it (a link) is left as drawn.
test("a 'Next:' text of three sentences, a state detail, a foot line and a hint of 150 characters or more draw one list item a sentence", () => {
  const w = v2({ list: ['health'] }), d = w.document, root = d.createElement('div');
  panel(w, 'health').append(root);
  const p = (cls, s) => { const el = d.createElement('p'); el.className = cls; el.textContent = s; root.append(el); return el; };
  const next = p('check-next', `Next: ${three}`), detail = p('state-detail', three), foot = p('foot', three), hint = p('hint', three);
  const two = p('foot', 'Conveyor stops a stuck session and tries it again by itself. If the session stays stuck, read the card\'s last step in On the belt and its log in the cards folder.');
  const linked = p('hint', three);
  linked.append(' ', d.createElement('a'));
  passOf(w)(root);
  const want = ['Free space on the disk that holds the cards folder. ', 'Picks start again on their own once free space is over the floor. ', 'The Board reads it again in about a minute.'];
  assert.ok(three.length >= 150, `the text is ${three.length} characters`);
  assert.deepEqual(items(next), want, `a Health Next: of three sentences: ${next.textContent}`);
  assert.equal(next.querySelector(':scope > .board-label').textContent, 'Next:', 'its Next: label');
  for (const [name, el] of [['state-detail', detail], ['foot', foot], ['hint', hint]]) assert.deepEqual(items(el), want, `the ${name} ${three}`);
  assert.ok(two.textContent.length >= 150 && items(two).length === 2, `two sentences, two items: ${two.textContent}`);
  assert.equal(linked.querySelector('ul'), null, 'a text with a link in it stays as drawn');
});

// Bug it catches: Show 5 more in Metrics' Recent cards drew the next rows by itself, not by the panel's draw, so their
// step lines stayed one run of text while the first rows were drawn as parts (#2957: the step as its label, then
// labelled measures).
test("Metrics: Show more draws the next cards' step lines as parts too", () => {
  const data = full(), m = data.panels.metrics.data, first = m.cards[0];
  m.cards = Array.from({ length: 8 }, (_, i) => ({ ...first, card: `c5-${i}`, issue: 100 + i, title: `Card ${i}`, at: iso(T0 - (i + 1) * 60000) }));
  const w = v2({ list: ['metrics'] });
  deliver(w, data);
  const cards = () => Array.from(panel(w, 'metrics').querySelectorAll('details.card-detail'));
  assert.equal(cards().length, 5, 'one page of cards');
  act(panel(w, 'metrics'), 'list-more').click();
  assert.equal(cards().length, 8, 'Show more shows the rest');
  for (const c of cards()) {
    const lines = Array.from(c.querySelectorAll('ol.timeline > li'));
    assert.ok(lines.length && lines.every((li) => li.firstChild.classList.contains('stat-label') && li.querySelector(':scope > .fact-measure')),
      `the step lines of ${c.querySelector('.title').textContent} are parts`);
  }
});

// Bug it catches: a held card with no GitHub issue drew its title through fill (a code span or link for its file)
// before textParts() read it, so textParts() left the finding raw; and a filter typed in Held and queued issues drew the
// rows again outside the panel's draw, raw too. Its level is a chip, its file still links to the repository.
test('Held and queued issues: a held card with no GitHub issue whose title is a finding is its level chip, through a filter too', () => {
  const d = full();
  d.panels.board.data.repoUrl = 'https://github.com/example/sample-project';
  d.panels.board.data.cards = [{ card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title: '[P2] conveyor/lib/pick.sh:20 Takes a held card.', priority: 'P2', held: true, waitsFor: [], rule: null }];
  const w = v2({ list: ['board'] });
  deliver(w, d);
  const title = () => panel(w, 'board').querySelector('.board-group[data-group="cards"] .board-title');
  const parts = () => [title().querySelector(':scope > .chip').textContent, title().querySelector(':scope > .title-said').textContent,
    title().querySelector(':scope > a code.title-at').textContent, title().querySelector(':scope > a').href.startsWith('https://github.com/example/sample-project/')];
  const want = ['P2', 'Takes a held card.', 'conveyor/lib/pick.sh:20', true];
  assert.deepEqual(parts(), want, `the title ${title().innerHTML}`);
  const box = panel(w, 'board').querySelector('[data-filter="text"]');
  box.value = 'held card';
  box.dispatchEvent(new w.Event('input'));
  assert.deepEqual(parts(), want, `filtered by "held card": ${title().innerHTML}`);
});

// Bug it catches: fill had already drawn the held card's title, so its backticks were gone from its text, and the
// finding's sentence was filled again from that text with no repository: `pick()` became plain text and the second
// file lost its link. The sentence keeps the code span and the link fill drew.
test("Held and queued issues: a finding title's sentence keeps its code spans and file links", () => {
  const d = full(), title = '[P2] conveyor/lib/pick.sh:20 `pick()` ignores `conveyor/lib/control.sh:88`.';
  d.panels.board.data.repoUrl = 'https://github.com/example/sample-project';
  d.panels.board.data.cards = [{ card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title, priority: 'P2', held: true, waitsFor: [], rule: null }];
  const w = v2({ list: ['board'] });
  deliver(w, d);
  const t = panel(w, 'board').querySelector('.board-group[data-group="cards"] .board-title'), said = t.querySelector(':scope > .title-said');
  const at = `the title ${title}: ${t.innerHTML}`;
  assert.equal(t.querySelector(':scope > .chip').textContent, 'P2', at);
  assert.equal(said.textContent, 'pick() ignores conveyor/lib/control.sh:88.', at);
  assert.deepEqual(Array.from(said.querySelectorAll('code'), (c) => c.textContent), ['pick()', 'conveyor/lib/control.sh:88'], at);
  assert.equal(said.querySelector('a').href, 'https://github.com/example/sample-project/blob/HEAD/conveyor/lib/control.sh#L88', at);
  assert.ok(Array.from(said.children).every((s) => s.className === 'title-line'), at);
  assert.equal(t.querySelector(':scope > a code.title-at').textContent, 'conveyor/lib/pick.sh:20', at);
});

// Bug it catches: with its place as plain text, the title took the link of the same place from inside its sentence as
// the place, so the sentence lost it: "The link points to instead of conveyor/README.md:20."
test("Held and queued issues: a finding title's sentence keeps a link that names the title's place", () => {
  const d = full(), title = '[P2] README.md:20 The link points to `README.md:20` instead of `conveyor/README.md:20`.';
  d.panels.board.data.repoUrl = 'https://github.com/example/sample-project';
  d.panels.board.data.cards = [{ card: 'c20261101T000000-sample-0', kind: 'Review follow-up of #12', title, priority: 'P2', held: true, waitsFor: [], rule: null }];
  const w = v2({ list: ['board'] });
  deliver(w, d);
  const t = panel(w, 'board').querySelector('.board-group[data-group="cards"] .board-title'), said = t.querySelector(':scope > .title-said');
  const at = `the title ${title}: ${t.innerHTML}`;
  assert.equal(said.textContent, 'The link points to README.md:20 instead of conveyor/README.md:20.', at);
  assert.deepEqual(Array.from(said.querySelectorAll('a'), (a) => a.textContent), ['README.md:20', 'conveyor/README.md:20'], at);
  assert.equal(t.querySelector(':scope > .title-at').textContent, 'README.md:20', at);
});

// Bug it catches: a card whose title is a review finding showed "[P1] path:line sentence" as raw text, its level and
// place read only by eye. Its level is a chip, its sentence text and its place a code span, in On the belt and in the
// Board; a title that is no finding stays its words. On v2 On the belt links the place to the repository, so its code
// span is in that link.
test('a card title that is a finding is its level chip, its sentence and its place as a code span; another title stays text', () => {
  const data = full(), cards = data.panels.belt.data.cards, queue = data.panels.board.data.queue;
  const title = '[P1] conveyor/lib/claim.sh:99 A claim is lost when two cards start at once.';
  cards[0].title = title;
  queue[0].title = '[P2] [E1] lib/a.sh:3-9 The retry reads a stale lock.';
  // Bug it catches: a title parser that reads one mark at most after the level drops the [E3] after "[cleanup]".
  const both = '[P3][cleanup] [E3] a.txt:1 The second check is redundant.';
  queue[2].title = both;
  const w = v2({ list: ['belt', 'board'] });
  deliver(w, data);
  const parts = (t, place = ':scope > code.why-code.title-at') => [t.querySelector(':scope > .chip').className, t.querySelector(':scope > .chip').textContent,
    t.querySelector(':scope > .title-said').textContent, t.querySelector(place).textContent];
  const belt = panel(w, 'belt').querySelector(`li[data-key="sample:${cards[0].card}"] .row-main > .title`);
  assert.deepEqual(parts(belt, ':scope > a.title-at > code.why-code.title-at'), ['chip chip-warn', 'P1', 'A claim is lost when two cards start at once.', 'conveyor/lib/claim.sh:99'], `the title ${title}`);
  const board = Array.from(panel(w, 'board').querySelectorAll('.board-title')).find((t) => t.querySelector('.chip'));
  assert.deepEqual(parts(board), ['chip chip-quiet', 'P2', 'The retry reads a stale lock.', 'lib/a.sh:3-9'], 'the title [P2] [E1] lib/a.sh:3-9 The retry reads a stale lock.');
  // Bug it catches: the title's [E1] id was read past and dropped, never drawn as the chip fill draws it elsewhere.
  assert.deepEqual(Array.from(board.querySelectorAll(':scope > .chip'), (c) => c.textContent), ['P2', 'E1'], 'the title [P2] [E1] lib/a.sh:3-9 The retry reads a stale lock.: its level and its E1 id are chips');
  const marks = Array.from(panel(w, 'board').querySelectorAll('.board-title')).find((t) => t.querySelector('code.title-at')?.textContent === 'a.txt:1');
  assert.deepEqual(marks && [...Array.from(marks.querySelectorAll(':scope > .chip'), (c) => c.textContent), marks.querySelector(':scope > .title-said').textContent],
    ['P3', 'E3', 'The second check is redundant.'], `the title ${both}: its level and its E3 id are chips, the cleanup mark not drawn`);
  const plain = Array.from(panel(w, 'board').querySelectorAll('.board-title')).find((t) => !t.querySelector('.chip'));
  assert.ok(plain && plain.children.length === 0, `a title that is no finding stays text: ${plain && plain.textContent}`);
});

// Bug it catches: a card title with the tenth finding's ID ([E10], donewhen.sh numbered()) lost that ID, as MARK read
// E1 to E9 only, and an ID chip's tooltip called the ID an evidence level.
test('a card title with a finding ID of two digits keeps that ID as a chip that names it as an ID', () => {
  const data = full(), cards = data.panels.belt.data.cards, title = '[P2] [E10] conveyor/lib/snapshot.sh:716 Claim. Proof: x';
  cards[0].title = title;
  const w = v2({ list: ['belt'] });
  deliver(w, data);
  const t = panel(w, 'belt').querySelector(`li[data-key="sample:${cards[0].card}"] .row-main > .title`);
  assert.deepEqual(Array.from(t.querySelectorAll('.chip'), (c) => [c.textContent, c.title]),
    [['P2', ''], ['E10', 'ID of the finding E10, kept from one review to the next']], `the chips of the title ${title}`);
});

// Bug it catches: a code span of more than 56 characters ran on inside its line and pushed the row wide; it is its
// own code block (.finding-code), and one of 56 characters or fewer stays in the line. On v2 On the belt links the
// place to the repository, so its code span is in that link.
test('a code span of more than 56 characters in these parts is its own code block', () => {
  const data = full(), cards = data.panels.belt.data.cards, place = 'conveyor/lib/a/very/long/folder/name/that/goes/on/claim.sh:99';
  cards[0].title = `[P1] ${place} A claim is lost.`;
  const w = v2({ list: ['belt'] });
  deliver(w, data);
  const t = panel(w, 'belt').querySelector(`li[data-key="sample:${cards[0].card}"] .row-main > .title`);
  assert.ok(place.length > 56);
  assert.equal(t.querySelector(':scope > a.title-at > code').className, 'finding-code title-at', `the place of ${t.textContent}`);
  assert.equal(t.querySelector(':scope > a.title-at > code').textContent, place);
});

// Bug it catches: a session's [likely] or [uncertain] tag and a finding's leading [P1] and [E3] marks showed as
// bracketed plain text beside the Board's chips. fill draws each as its chip, the brackets dropped and the words round
// it kept, also for marks that lead a line after a label or have a kind mark between them; other bracketed text, a
// [P1] a sentence quotes and a tag in a code span stay as written.
test('fill draws [likely], [uncertain] and a leading [P<n>] and [E<n>] as chips, and other bracketed text as text', () => {
  const w = v2({ list: ['health'] }), T = w.DASH_APP.text;
  const part = (n) => (n.nodeType === 3 ? n.data : [n.tagName === 'SPAN' ? n.className : n.tagName, n.textContent, ...(n.title ? [n.title] : [])]);
  const drawn = (s) => Array.from(T.fill(w.document.createElement('div'), s, null, new Set(), 'x').querySelectorAll('.x-line'), (l) => Array.from(l.childNodes, part));
  const cases = [
    ['[uncertain] I did not run it.', [[['chip chip-warn', 'Uncertain', 'Not verified by the session: uncertain'], ' I did not run it.']]],
    ['[likely] I did not run it.', [[['chip chip-info', 'Likely', 'Not verified by the session: likely'], ' I did not run it.']]],
    ['It reads [Likely] the file, see lib/a.sh:3 [UNCERTAIN]', [['It reads ', ['chip chip-info', 'Likely', 'Not verified by the session: likely'], ' the file, see ', ['CODE', 'lib/a.sh:3'], ' ', ['chip chip-warn', 'Uncertain', 'Not verified by the session: uncertain']]]],
    ['[P1] [E3] text', [[['chip chip-warn', 'P1'], ' ', ['chip chip-quiet', 'E3', 'ID of the finding E3, kept from one review to the next'], ' text']]],
    ['[P2][E1] a. [P0] b', [[['chip chip-quiet', 'P2'], ['chip chip-quiet', 'E1', 'ID of the finding E1, kept from one review to the next'], ' a. '], [['chip chip-warn', 'P0'], ' b']]],
    // Bug it catches: MARK read E1 to E9 only, so the tenth finding's [E10] (donewhen.sh numbered()) stayed bracketed text.
    ['[P2] [E10] conveyor/lib/snapshot.sh:716 Claim. Proof: x', [[['chip chip-quiet', 'P2'], ' ', ['chip chip-quiet', 'E10', 'ID of the finding E10, kept from one review to the next'], ' ', ['CODE', 'conveyor/lib/snapshot.sh:716'], ' Claim. '], ['Proof: x']]],
    // A judge's OUTSIDE line, then a finding on its next line (the reviewer text conveyor/tests/donewhen.test.sh reads).
    ['OUTSIDE: [P3] lib/r.sh:4 the words\n[P1] no case', [['OUTSIDE: ', ['chip chip-quiet', 'P3'], ' ', ['CODE', 'lib/r.sh:4'], ' the words\n', ['chip chip-warn', 'P1'], ' no case']]],
    // A re-review's form: a kind mark between the level and the id (prompts.sh REREVIEW).
    ['[P3][cleanup] [E3] text', [[['chip chip-quiet', 'P3'], '[cleanup] ', ['chip chip-quiet', 'E3', 'ID of the finding E3, kept from one review to the next'], ' text']]],
    ['[note] text', [['[note] text']]],
    ['[P4] [E0] [p1] text', [['[P4] [E0] [p1] text']]],
    ['it prints "a; [P1] b"', [['it prints "a; [P1] b"']]],
    ['Run `[likely]` now.', [['Run ', ['CODE', '[likely]'], ' now.']]]];
  for (const [s, want] of cases) assert.deepEqual(drawn(s), want, `fill of ${JSON.stringify(s)}`);
});

// Bug it catches: a finding title whose place fill linked to GitHub (the Lanes preview, a held follow-up) kept a place
// of more than 56 characters in the line, as textParts() left each code span in a link inline.
test('a linked place of more than 56 characters in a finding title is its own code block, its link kept', () => {
  const w = v2({ list: ['health'] }), d = w.document, root = d.createElement('div');
  const place = '.claude/scripts/__tests__/dashboard-view.ct2-text-parts.test.mjs:71';
  root.innerHTML = '<div class="row-main"><span class="title">[P2] <a href="https://github.com/example/sample-project/blob/HEAD/x"><code class="why-code"></code></a> The case misses a check.</span></div>';
  root.querySelector('code').textContent = place;
  panel(w, 'health').append(root);
  passOf(w)(root);
  const t = root.querySelector('.title'), code = t.querySelector(':scope > a > code');
  assert.ok(place.length > 56);
  assert.equal(code && code.className, 'finding-code title-at', `the linked place of ${t.textContent}`);
  assert.equal(code.textContent, place);
});

// Bug it catches (#2957): a Metrics step line joined its readings with " · ", and Per landed card, by model joined its
// models with "; ", so a reader had to know the order of the facts. A step line is the step as its label, then each
// reading as a measure under its label; by model is a row a model, its name the row's label, its cost and tokens measures.
test('Metrics: a step line and Per landed card, by model are labelled measures, a row a model', () => {
  const data = full(), rec = data.panels.metrics.data.records[0];
  // The week's cost per landed card by model, two models; today's, one model.
  rec.week = { ...rec.week, perLanded: { ...rec.week.perLanded, byModel: { 'claude-sonnet-5-5': { usd: 3, tokens: 1500000, leftOut: 2 }, 'gpt-6.1-sol': { usd: 1.5, tokens: 750000, tokensLeftOut: 1 } } } };
  const w = v2({ list: ['metrics'] });
  deliver(w, data);
  const byModel = Array.from(panel(w, 'metrics').querySelectorAll('.metrics-table tr')).find((tr) => tr.firstChild.textContent === 'Per landed card, by model');
  const rows = (td) => Array.from(td.querySelectorAll('.metric-models > .fact-row'), (r) => Array.from(r.children, (c) => factText(c).trim()));
  // The steps a figure leaves out are a warning count tile after its measure.
  assert.deepEqual(rows(byModel.children[2]), [['claude-sonnet-5-5', 'Cost $3.00', '2 steps not priced, left out', 'Tokens 1.5M'],
    ['gpt-6.1-sol', 'Cost $1.50', 'Tokens 750k', '1 step with usage not read, left out']], `a row a model: ${byModel.children[2].innerHTML}`);
  assert.ok(byModel.children[2].querySelector('.fact-count.fact-warn'), 'a left-out count is a warning tile');
  assert.equal(rows(byModel.children[1]).length, 1, 'one model, one row');
  const line = panel(w, 'metrics').querySelector('ol.timeline > li');
  const parts = Array.from(line.children, (c) => factText(c).trim());
  assert.ok(line.firstChild.classList.contains('stat-label') && parts[0] === 'build', `the step first, as the line's label: ${parts}`);
  assert.deepEqual(Array.from(line.querySelectorAll(':scope > .fact-measure > .fact-label'), (l) => l.textContent).slice(0, 3), ['Time', 'Tokens', 'Cost'], `each reading under its label: ${parts}`);
  assert.ok(!line.textContent.includes(' · '), `no reading joined with " · ": ${line.textContent}`);
  // Bugs these catch (#2957 review): facts still joined inside one measure ("claude-sonnet-5-5 at medium", "Bash 5,
  // Edit 2", "2 files, +30 −4"), a share with no bar (cache hits, tests passed of all), and a review's verdict left
  // in the step's label ("review: changes asked") and not a chip.
  const fill = (el) => el.querySelector('.fact-fill').style.width;
  const tiles = (el) => Array.from(el.querySelectorAll('.fact-count'), (c) => factText(c).trim());
  const label = (el, l) => Array.from(el.querySelectorAll('.fact-measure')).find((m) => m.querySelector('.fact-label').textContent === l);
  assert.deepEqual([factText(label(line, 'Model')).trim(), factText(label(line, 'Effort')).trim()], ['Model claude-sonnet-5-5', 'Effort medium'], line.innerHTML);
  const tools = Array.from(line.querySelectorAll(':scope > .fact-row')).find((r) => r.firstChild.textContent === 'Tool calls');
  assert.deepEqual(tiles(tools), ['5 Bash', '2 Edit'], `a tile a tool: ${line.innerHTML}`);
  assert.deepEqual([factText(label(line, 'Cache hits')).trim(), fill(label(line, 'Cache hits'))], ['Cache hits 97%', '97%'], 'cache hits is a share with its bar');
  const [, review, tests] = panel(w, 'metrics').querySelectorAll('ol.timeline > li');
  const verdict = review.querySelector(':scope > .chip');
  assert.deepEqual([review.firstChild.textContent, verdict && verdict.className, verdict && verdict.textContent], ['review', 'chip chip-warn', 'changes asked'], review.innerHTML);
  const passed = label(tests, 'Tests passed');
  assert.deepEqual([factText(passed).trim(), fill(passed), tiles(tests)], ['Tests passed 9 of 12', '75%', ['1 failed', '2 skipped']], tests.innerHTML);
  const diff = Array.from(panel(w, 'metrics').querySelectorAll('.row-meta > .fact-row')).find((r) => r.firstChild.textContent === 'Diff');
  assert.deepEqual(Array.from(diff.children, (c) => factText(c).trim()), ['Diff', '2 files', 'Added +30', 'Removed −4'], diff.innerHTML);
});

// Bug it catches: the Lanes rule's words ran on as one paragraph of three sentences, on the Rules tab and in the setup
// (which draws its rows itself, outside a panel's draw: rules.js lock runs textParts() there).
test("Rules and Setup: a rule's words of three sentences are one list item a sentence in both", async () => {
  const d = full(), r = d.panels.rules.data;
  r.control = { ...r.control, cap: 2, lanes: [[], ['test']], onboarded: null };
  r.repoUrl = 'https://github.com/example/sample-project';
  const w = v2({ tab: 'rules' }), rec = JSON.stringify(r.control);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve(rec) };
  deliver(w, d);
  const want = ['in pick order. ', 'A lane with kinds starts the first of its kinds, in its order, that has a card in the queue. ',
    'A card starts on such a lane before an open lane, and on an open lane before a lane that lends itself.'];
  const what = (root) => root.querySelector('[data-rule="lanes"] .lanes-queue .rules-what');
  assert.deepEqual(items(what(ruled(w))), want, 'the Rules tab');
  // The setup's Belt & lanes step holds Lanes.
  const box = w.document.getElementById('onboard'), at = () => box.querySelector('[aria-current="step"]').textContent;
  for (let i = 0; i < 6 && !at().includes('Belt & lanes'); i += 1) { act(box, 'onboard-next').click(); await settle(); await settle(); }
  assert.deepEqual(items(what(box.querySelector('.onboard-body'))), want, 'the setup');
});
