// SPDX-License-Identifier: Apache-2.0
// Control Tower v2's page (index.html) with the machine's one Conveyor over two projects: the machine head (head.js, in
// Machine Pulse) on every destination, a section a project at Telemetry's Projects & Foremen, each Foreman, and the
// Scope pill's filter and sort by project on every list. Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs.
import assert from 'node:assert/strict';
import { T0, iso, clone, deliver, refresh, settle, full, act, expand, METRIC_TOTALS, cases, css, read, countTiles } from './dashboard-view.helpers.mjs';
import { v2, $, shown, showAt, CT, pulse, pulseHead as head, dayLimited } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// A panel as a user reads it: its view shown, and opened when it starts collapsed (a collapsed panel is not drawn).
const panel = (w, id) => { shown(w, id); return expand(w, id); };

// Bug: with two projects on one machine the page showed no machine at all: not whether the machine was paused, not
// its cap nor the slots both projects hold of it, and its pause could only be set by hand in the host file; a mixed
// list could not be cut to one project, and a group's Foreman was nowhere on the page.
const W = 'https://github.com/example/WidgetShop/issues';
const wi = (issue, title, over = {}) => ({ repo: 'widgetshop', card: null, issue, title, url: `${W}/${issue}`, ...over });
// sample (2 of its 3 slots) and widgetshop (5 of its 5) on one machine capped at 10, under one Foreman group.
function two() {
  const d = full(), m = d.panels.machine.data;
  Object.assign(m, { cap: 10, used: 7, todayUsd: 6.5, repos: ['sample', 'widgetshop'] });
  m.projects.push({ repo: 'widgetshop', state: 'running', reason: null, loop: true, mode: 'run', cap: 5, used: 5,
    needs: [wi(41, 'Widget blocked', { card: 'c7-41' })], belt: [wi(5, 'Widget build', { card: 'c4-5', step: 'build' })], queue: [wi(46, 'Widget next')], held: null,
    order: [], rules: { P0: true, P1: true, P2: false, P3: true, followups: false, never: [] }, models: null, landedToday: 1, todayUsd: 2.25 });
  m.foremen = [{ projects: ['sample', 'widgetshop'], group: true, held: true, since: iso(T0 - 3600000), lastWakeAt: null, waiting: [] }];
  // The second project's rows in the lists of every project.
  d.panels.needs.data.cards.blocked.push(wi(41, 'Widget blocked', { card: 'c7-41', reason: 'tests failed', since: iso(T0 - 600000) }));
  // The belt holds one card of each project already (full()); a second of widgetshop's makes it 3 cards of 8 slots. It
  // comes first, so a sort by project moves it.
  d.panels.belt.data.cards.unshift({ ...clone(d.panels.belt.data.cards[0]), ...wi(6, 'Widget build', { card: 'c4-6' }) });
  Object.assign(d.panels.belt.data, { cap: 8, byRepo: { sample: { cap: 3 }, widgetshop: { cap: 5 } } });
  const rec = d.panels.metrics.data.records[0];
  d.panels.metrics.data.records.push({ ...clone(rec), repo: 'widgetshop', week: { ...METRIC_TOTALS, cards: 3, landed: 3, blocked: 0 } });
  // widgetshop comes first in the host's order here, so a sort by project moves its row.
  d.panels.metrics.data.compare = { projects: [{ repo: 'widgetshop', landed: 3, leadSec: 3600, usd: null }, { repo: 'sample', landed: 7, leadSec: 7110, usd: 14 }],
    machine: { landed: 10, leadSec: 5760, usd: null } };
  const wboard = { ...clone(d.panels.board.data), repo: 'widgetshop' };
  Object.assign(d.panels.board.data, { repos: ['sample', 'widgetshop'], others: { widgetshop: wboard } });
  return d;
}
// v2's page given the snapshot d; q: the address (Live Floor's On the Belt when none).
const page = (d, q = '?tab=overview&view=active') => { const w = v2({ query: q }); deliver(w, d); return w; };
// head(): the machine head in an open Machine Pulse (pulseHead()); it throws when the popover stays closed or the head
// hidden, so no check here reads or clicks the controls of a closed popover. pulse(): the head, shown or not.
const said = (el) => el.textContent.replace(/\s+/g, ' ');
const sections = (w) => Array.from(panel(w, 'machine').querySelectorAll('.project'));
const section = (w, repo) => sections(w).find((s) => s.dataset.project === repo);
const tagsOf = (w, id) => Array.from(panel(w, id).querySelectorAll('.rows .project-tag, table.per-card .project-tag'), (t) => t.textContent);
// The Scope pill's "Sort every multi-project list by project", ticked or unticked; its popover closes after.
const sortByProject = (w) => {
  $(w, '#pill-scope').click();
  const box = $(w, '#scope-pop [data-act="psort"]');
  box.checked = !box.checked; box.dispatchEvent(new w.Event('change'));
  $(w, '#pill-scope').click();
};
// The project Scope shows, as the pill names it ('' for All projects).
const scoped = (w) => { const t = $(w, '#pill-scope').children[1].textContent; return /^All projects/.test(t) ? '' : t; };
// The project the Board shows, as its pause names it ("Pause widgetshop after current").
const boardOf = (w) => act(panel(w, 'board-loop'), 'pause').textContent.replace(/^Pause (\S+) after current$/, '$1');

// A measure as it reads: [its label, its value, its bar's share or null with no bar].
const fact = (m) => [m.querySelector('.fact-label').textContent, m.querySelector('.fact-value').firstChild.textContent,
  m.querySelector('.fact-fill') ? m.querySelector('.fact-fill').style.width : null];
test('the machine: one machine head on every destination, with its state, the slots both projects hold of the machine cap, and today\'s cost', () => {
  const w = v2();
  assert.equal(pulse(w).hidden, true, 'nothing to show before the machine is read');
  deliver(w, two());
  // Every destination the nav lists (parts/ct-shell-rules.js, DESTS).
  for (const [t] of CT.DESTS) {
    $(w, `#nav-${t}`).click();
    assert.equal(w.document.querySelectorAll('.machine').length, 1, `one machine head on ${t}`);
    assert.doesNotThrow(() => head(w), `shown in an open Machine Pulse on ${t}`);
    assert.match(said(head(w)), /Build machinebuildhost.*Running.*Slots7 of 10.*Cost today\$6\.50/, `the machine's figures on ${t}`);
  }
  assert.equal(head(w).dataset.state, 'running');
  // A machine with no cap and no all-projects limit says so, its measures with no bar, never "of null"; a machine
  // that could not be read at all shows no head.
  const none = two(); none.panels.machine.data.cap = null;
  const free = head(page(none));
  assert.deepEqual(fact(free.querySelector('.machine-slots')), ['Slots', '7', null]);
  assert.equal(free.querySelector('.machine-slots').title, '7 machine slots in use, no limit for the machine', 'no limit said on hover');
  assert.deepEqual(fact(free.querySelector('.machine-cost')), ['Cost today', '$6.50', null]);
  const bad = two(); bad.panels.machine = { error: 'buildhost did not answer', data: null };
  assert.equal(pulse(page(bad)).hidden, true);
});

// Board facts as parts: the head's machine line was one sentence ("buildhost · Running · 7 of 10 slots · $6.50 of
// $800.00 today"), its state a plain word and its figures with no bar. Bug it catches: the state drawn as a word, the
// slots or the cost drawn as text with no measure or bar, or a number of today changed on the way.
test('the machine: the head\'s machine line is a state chip and measures for the slots and the cost, with today\'s numbers', () => {
  const d = two();
  Object.assign(d.panels.machine.data, { dayUsd: 800, todayLeftOut: 2 });
  const el = head(page(d));
  assert.equal(el.querySelector(':scope > .chip').textContent, 'Running', 'the state a chip');
  assert.ok(el.querySelector(':scope > .chip').classList.contains('chip-ok'), 'in the running colour');
  assert.deepEqual(fact(el.querySelector('.machine-name')), ['Build machine', 'buildhost', null], 'the machine named as a measure');
  assert.deepEqual(fact(el.querySelector('.machine-slots')), ['Slots', '7 of 10', '70%']);
  assert.deepEqual(fact(el.querySelector('.machine-cost')), ['Cost today', '$6.50 of $800.00', '1%']);
  // The full words of each short label stay on hover.
  assert.equal(el.querySelector('.machine-slots').title, '7 of 10 machine slots in use');
  assert.equal(el.querySelector('.machine-cost').title, 'Today\'s cost of every project: $6.50 of the $800.00 all-projects limit');
  assert.ok(Array.from(el.querySelectorAll(':scope > .chip-warn'), (c) => c.textContent).includes('2 steps have no price'), 'the steps with no price a chip');
  // The phone's one line: the same state chip and figures, as measures in a row that wraps (.fact-row).
  const line = el.querySelector('.machine-fold > .fact-row');
  assert.equal(line.querySelector('.chip').textContent, 'Running');
  assert.deepEqual(Array.from(line.querySelectorAll('.fact-measure'), fact), [['Slots', '7 of 10', '70%'], ['Cost today', '$6.50 of $800.00', '1%']]);
});

// Bug it catches: the head's row wrapping at a desktop width in Machine Pulse, as two 90 px bars beside their values in
// a 410 px popover did. Stylesheet rules with no layout to measure in jsdom: the popover is wider, each value stays on
// one line and its bar goes under it at the measure's width.
test('the machine: the head\'s measures put their bars under their values in a wider Machine Pulse', () => {
  assert.match(read('ct-shell.css'), /\n#pulse-pop \{ width: min\(520px, calc\(100vw - 24px\)\); \}/);
  assert.match(css, /\n\.machine > \.fact-measure \.fact-value \{ font-variant-numeric: tabular-nums; white-space: nowrap; \}/);
  assert.match(css, /\n\.machine > \.fact-share \.fact-value \{ display: flex; flex-direction: column; gap: 2px; \}/);
  assert.match(css, /\n\.machine > \.fact-share \.fact-bar \{ width: 100%; \}/);
});

// Bug it catches: paused by the all-projects daily limit, the head's row wrapped in Machine Pulse at a desktop width:
// the chip "Paused by the all-projects daily limit" and the label "Slots, no machine limit", with "$412.30 of $800.00"
// and three gaps, need far more than the popover's 466 px. Bug caught too: a sum that left out the chip's icon and its
// gap, so a row 14 px too wide passed. jsdom lays nothing out (and no browser test is allowed), so this sums a high
// bound of each part's width: its text at 0.6em a character (a mono font's advance, wider than the sans's mean), and a
// chip's padding, each icon (.ico) and the gap after it, at the sizes and gaps app.css sets, against the room
// ct-shell.css leaves in the popover.
test('the machine: paused by the all-projects daily limit, the head\'s name, chip, slots and cost fit one line of Machine Pulse', () => {
  const el = head(page(dayLimited('paused by all-projects daily limit')));
  const shell = read('ct-shell.css'), num = (re, s = css) => Number(s.match(re)[1]);
  const fs = (k) => 16 * num(new RegExp(`--fs-${k}: ([\\d.]+)rem`)), sp = (k) => num(new RegExp(`--sp-${k}: (\\d+)px`));
  const room = num(/\n#pulse-pop \{ width: min\((\d+)px/, shell) - 2 * num(/\n\.ct-pop \{[^}]*border: (\d+)px/, shell)
    - 2 * num(/\n#pulse-pop \.machine \{ padding: \d+px (\d+)px/, shell);
  // The chip's gap and side padding, and the row's gap between parts, as app.css sets them.
  const [, chipGap, chipPad] = css.match(/\n\.chip \{[^}]*gap: var\(--sp-(\d)\); padding: 2px var\(--sp-(\d)\);[^}]*font-size: var\(--fs-xs\)/);
  const rowGap = sp(num(/\n\.machine \{[^}]*gap: var\(--sp-\d\) var\(--sp-(\d)\)/));
  const ico = num(/\n\.ico \{ width: ([\d.]+)em;/) * fs('xs');
  const em = (text, size) => 0.6 * size * text.length;
  const chipWide = (p) => em(p.textContent, fs('xs')) + 2 * sp(chipPad) + p.querySelectorAll('.ico').length * (ico + sp(chipGap));
  const wide = (p) => (p.classList.contains('chip') ? chipWide(p)
    : Math.max(em(p.querySelector('.fact-label').textContent, fs('xs')), em(p.querySelector('.fact-value').firstChild.textContent, fs('md'))));
  const parts = ['.machine-name', ':scope > .chip', '.machine-slots', '.machine-cost'].map((s) => el.querySelector(s));
  assert.equal(parts[1].querySelectorAll('.ico').length, 1, 'the state chip draws its icon, counted in its width');
  const need = parts.reduce((a, p) => a + wide(p), 0) + rowGap * (parts.length - 1);
  assert.ok(need <= room, `the row needs about ${Math.round(need)} px of ${room}: ${parts.map((p) => JSON.stringify(said(p))).join(', ')}`);
  // The chip's full words stay on hover.
  assert.equal(el.querySelector(':scope > .chip').title, 'Paused by the all-projects daily limit');
});

test('the machine: its one control pauses or resumes the whole machine and names no project', async () => {
  const w = page(two());
  assert.equal(act(head(w), 'machine-resume'), null);
  w.reply = { ok: true, status: 200, text: () => Promise.resolve('conveyor: the machine\'s Conveyor is paused') };
  act(head(w), 'machine-pause').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'machine', body: { action: 'pause' } }], 'a machine action is its own control: no project, no arguments');
  // Issue 407: one word for the wait ("in about a minute"), and Undo on the line, as a pause is easily undone.
  assert.equal(head(w).querySelector('.machine-note').textContent, 'Paused every project. The head shows it in about a minute. Undo', 'the build machine\'s reply only when it failed (issue 415)');
  assert.equal(act(head(w), 'machine-pause'), null, 'the button gives way to the line while the change waits for the loop');
  act(head(w), 'undo').click();
  await settle(); await settle();
  assert.deepEqual(w.posts.splice(0), [{ url: 'machine', body: { action: 'resume' } }], 'Undo sends the opposite');
  // Issue 438: an Undo before the next reading put the machine back as read, yet its line kept an Undo and every later
  // running reading kept Pause hidden for good. The Undo that went through ends the wait: Pause is back, and stays.
  assert.ok(act(head(w), 'machine-pause'), 'Pause is back once the Undo went through');
  assert.equal(act(head(w), 'undo'), null, 'nothing is left to undo');
  refresh(w); deliver(w, two());
  assert.ok(act(head(w), 'machine-pause'), 'a later running reading still shows Pause');
  const paused = two(); paused.panels.machine.data.state = 'paused';
  const p = page(paused);
  assert.match(said(head(p)), /Paused/);
  assert.equal(act(head(p), 'machine-pause'), null, 'a paused machine offers its resume alone');
  act(head(p), 'machine-resume').click();
  await settle(); await settle();
  assert.deepEqual(p.posts.splice(0), [{ url: 'machine', body: { action: 'resume' } }]);
  // A refusal is said, and nothing reads as changed.
  const r = page(two());
  r.reply = { ok: false, status: 409, text: () => Promise.resolve('conveyor: the host file does not read') };
  act(head(r), 'machine-pause').click();
  await settle(); await settle();
  assert.match(head(r).querySelector('.machine-note').textContent, /^Not changed: conveyor: the host file does not read/);
});

// Bug it catches: a Resume check that clicks through a closed Machine Pulse. With the paused snapshot and a pill that
// no longer opens the popover, head() returned the hidden head and the check posted Resume all the same.
test('the machine: a check never clicks Resume when Machine Pulse stays closed', async () => {
  const paused = two(); paused.panels.machine.data.state = 'paused';
  const p = page(paused);
  // The pill's click stops before the page reads it, as a pill that fails to open the popover.
  p.addEventListener('click', (e) => { if (e.target.id === 'pill-pulse') e.stopImmediatePropagation(); }, true);
  assert.equal($(p, '#pulse-pop').hidden, true, 'Machine Pulse starts closed');
  assert.throws(() => act(head(p), 'machine-resume').click(), /Machine Pulse does not open on its pill/);
  await settle(); await settle();
  assert.deepEqual(p.posts, [], 'no Resume is posted through a closed Machine Pulse');
});

// Redesign B: a project's cards are on Live Floor and its one pause is Pause and stop's, so its section is its state
// line, who paused it, its rules and models, and Open its Board and Open its rules. Bugs it catches: a list of cards
// (Needs you, On the belt, Queue, Held, Pinned order) or a Pause or Resume of its own drawn again, running or paused;
// and the rules and models lines gone with the lists, so two projects no longer compare side by side.
test('the machine: two projects are two sections, each its own state line, rules and models, with no list of cards and no pause of its own', () => {
  const d = two();
  Object.assign(d.panels.machine.data.projects[1], { state: 'paused', mode: 'pause' });
  const w = page(d);
  assert.deepEqual(sections(w).map((s) => s.dataset.project), ['sample', 'widgetshop']);
  assert.equal(panel(w, 'machine').querySelector('.panel-count').textContent, '2');
  const p = said(section(w, 'sample')), s = said(section(w, 'widgetshop'));
  assert.match(p, /Running.*Cards at once2 of 3.*Neverarea:infra.*Builderclaude-opus-5-5 · high/);
  assert.match(s, /Paused.*Cards at once5 of 5.*Landed today1.*Cost today\$2\.25.*Rules: buildsP0, P1, P3No follow-ups.*Modelsnot read/);
  // The parts, not only the words: the cards at once a measure with its bar, follow-ups on or off a chip in its colour.
  // Bug it catches: the same words drawn as plain text, with no bar or no chip.
  assert.deepEqual(fact(section(w, 'sample').querySelector('.project-slots')), ['Cards at once', '2 of 3', '67%']);
  assert.deepEqual(fact(section(w, 'widgetshop').querySelector('.project-slots')), ['Cards at once', '5 of 5', '100%']);
  const chip = (r) => { const c = section(w, r).querySelector('.project-rules .chip'); return c && [c.textContent, c.className]; };
  assert.deepEqual(chip('sample'), ['Follow-ups', 'chip chip-ok']);
  assert.deepEqual(chip('widgetshop'), ['No follow-ups', 'chip chip-quiet']);
  for (const r of ['sample', 'widgetshop']) {
    const sec = section(w, r);
    assert.equal(sec.querySelector('.project-list, .project-held'), null, `${r}: no list of cards`);
    assert.doesNotMatch(said(sec), /Needs you|On the belt|Queue|Held|Pinned order/, `${r}: no list named`);
    assert.equal(sec.querySelector('[data-act="pause"], [data-act="resume"]'), null, `${r} (${sec.dataset.state}): no Pause or Resume of its own`);
    assert.deepEqual(Array.from(sec.querySelectorAll('button'), (b) => b.dataset.act), ['open-board', 'open-rules'], `${r}: Open its Board and Open its rules only`);
  }
  // Its Board and its rules open for that project.
  act(section(w, 'widgetshop'), 'open-rules').click();
  // view: the Rules view (parts/rules-studio.js), not Projects, which hides the rules it opened.
  assert.deepEqual(['tab', 'repo', 'view'].map((k) => new URL(w.location.href).searchParams.get(k)), ['rules', 'widgetshop', 'rules']);
  assert.deepEqual(w.posts, [], 'nothing is sent');
});

// The judge decides which review findings count: the project list named each project's builder and reviewer but not
// whether a judge reads its reviews, nor on which model.
test('the machine: each project names its judge beside its builder and reviewer: its model when on, "judge off" when off', () => {
  const d = two(), [sample, shop] = d.panels.machine.data.projects;
  sample.models.judge = { on: true, model: 'claude-sonnet-5-5', effort: 'high' };
  shop.models = { builder: { model: 'claude-opus-5-5', effort: null }, reviewer: { model: 'gpt-6.1-sol', effort: null }, judge: { on: false } };
  const w = page(d);
  // Board facts as parts: the three seats were one sentence ("Builder X; reviewer Y; judge Z"). Bug it catches: a seat
  // drawn as text with no measure, under another label, or with another seat's model.
  const models = (r) => Array.from(section(w, r).querySelectorAll('.project-models > .fact-measure'), (m) => [m.querySelector('.fact-label').textContent, m.querySelector('.fact-value').textContent]);
  assert.deepEqual(models('sample'), [['Builder', 'claude-opus-5-5 · high'], ['Reviewer', 'gpt-6.1-sol · medium'], ['Judge', 'claude-sonnet-5-5 · high']]);
  assert.deepEqual(models('widgetshop'), [['Builder', 'claude-opus-5-5'], ['Reviewer', 'gpt-6.1-sol'], ['Judge', 'off']]);
});

test('the machine: Scope shows one project only on every list, each row tagged with its project; the sort keeps a project\'s rows together', () => {
  const w = page(two());
  $(w, '#pill-scope').click();
  // Each option's project and the name it shows: a swap of two names under the right data-project fails here.
  assert.deepEqual(Array.from(w.document.querySelectorAll('#scope-pop [data-act="scope"]'), (b) => [b.dataset.project, b.children[0].textContent]),
    [['', 'All projects'], ['sample', 'sample'], ['widgetshop', 'widgetshop']]);
  $(w, '#pill-scope').click();
  const mixed = tagsOf(w, 'belt');
  assert.deepEqual(mixed, ['widgetshop', 'sample', 'widgetshop'], 'a mixed list, in the host\'s order');
  assert.ok(tagsOf(w, 'needs').includes('widgetshop') && tagsOf(w, 'needs').includes('sample'));
  const hue = (id, repo) => Array.from(panel(w, id).querySelectorAll('.project-tag')).find((t) => t.textContent === repo).dataset.hue;
  assert.deepEqual([hue('belt', 'sample'), hue('belt', 'widgetshop'), hue('needs', 'widgetshop')], ['0', '1', '1'], 'a project keeps one colour on every list, beside its name');
  assert.equal(panel(w, 'belt').querySelector('.panel-count').textContent, '3 of 8');
  // Sorted by project: each project's rows together, their own order kept.
  sortByProject(w);
  assert.deepEqual(tagsOf(w, 'belt'), ['sample', 'widgetshop', 'widgetshop']);
  assert.equal(new URL(w.location.href).searchParams.get('psort'), '1');
  sortByProject(w);
  assert.deepEqual(tagsOf(w, 'belt'), mixed);
  // One project only.
  showAt(w, 'widgetshop');
  for (const id of ['needs', 'belt']) assert.deepEqual([...new Set(tagsOf(w, id))], ['widgetshop'], `${id} shows widgetshop only`);
  assert.equal(panel(w, 'belt').querySelector('.panel-count').textContent, '2 of 5', 'the belt counts that project\'s cards of its own cap');
  assert.deepEqual(Array.from(panel(w, 'metrics').querySelectorAll('.metrics-tab')), [], 'metrics shows that project\'s measurements alone');
  const u = new URL(w.location.href).searchParams;
  assert.deepEqual([u.get('project'), u.get('repo')], ['widgetshop', 'widgetshop'], 'kept in the address, and the Board and Rules show that project');
  assert.match(said(head(w)), /Slots7 of 10/, 'the machine head stays the whole machine\'s');
  assert.deepEqual(sections(w).map((s) => s.dataset.project), ['widgetshop'], 'one project section');
  assert.equal(scoped(w), 'widgetshop', 'Scope names the project the Board shows');
  // A reload, or a link, keeps the filter; every project again brings both back.
  const again = page(two(), '?tab=overview&view=active&project=widgetshop');
  assert.equal(scoped(again), 'widgetshop');
  assert.deepEqual([...new Set(tagsOf(again, 'needs'))], ['widgetshop']);
  showAt(again, '');
  assert.ok(tagsOf(again, 'needs').includes('sample') && tagsOf(again, 'needs').includes('widgetshop'));
  assert.equal(new URL(again.location.href).searchParams.get('project'), null);
  // A project the host does not name filters nothing; one project alone has no filter to offer.
  const odd = page(two(), '?tab=overview&view=active&project=__proto__');
  assert.ok(tagsOf(odd, 'needs').includes('sample'));
  assert.equal(page(full()).document.getElementById('pill-scope').hidden, true);
});

test('the machine: a group\'s Foreman is shown once with both its projects; a project with no Foreman says so', () => {
  const w = page(two());
  const lines = () => Array.from(panel(w, 'machine').querySelectorAll('.foreman'));
  assert.equal(lines().length, 1, 'one Foreman for the group, not one a project');
  assert.equal(lines()[0].dataset.projects, 'sample widgetshop');
  assert.match(said(lines()[0]), /Foreman of the group sample, widgetshop.*A session holds the role.*claimed 1 h 00 min ago.*never woken yet.*nothing waiting on it/);
  // Scoped to one of its projects, the group's Foreman is still that project's.
  showAt(w, 'widgetshop');
  assert.equal(lines().length, 1);
  showAt(w, '');
  // Each project its own: one holds the role and has wakes waiting, the other has no Foreman.
  const own = two();
  own.panels.machine.data.foremen = [
    { projects: ['sample'], group: false, held: true, since: iso(T0 - 7200000), lastWakeAt: iso(T0 - 300000), waiting: ['Conveyor: sample: blocked: #13', 'Limit: 91% of the week used'] },
    { projects: ['widgetshop'], group: false, held: false, since: null, lastWakeAt: null, waiting: [] }];
  const o = page(own);
  const [a, b] = Array.from(panel(o, 'machine').querySelectorAll('.foreman'));
  assert.match(said(a), /Foreman of sample.*A session holds the role.*claimed 2 h 00 min ago.*last woken 5 min ago.*2 waiting on it.*blocked: #13.*Limit: 91%/);
  assert.equal(b.dataset.held, 'false');
  assert.match(said(b), /Foreman of widgetshop.*No Foreman.*No Claude session is its Foreman now: open one in widgetshop to take the role\..*never woken yet/);
  // Bug (#2636): a Foreman that has only noted a blocked card (the note Needs you shows, lastNoteAt) said "never woken
  // yet", as if it had never acted; the card it has (Foreman has it, in its waiting) is counted and listed.
  const noted = two();
  noted.panels.machine.data.foremen = [{ projects: ['widgetshop'], group: false, held: true, since: null, lastWakeAt: null, lastNoteAt: iso(T0 - 540000), waiting: ['Foreman has it: widgetshop: #21 Stuck'] }];
  const nl = said(panel(page(noted), 'machine').querySelector('.foreman'));
  assert.match(nl, /Foreman of widgetshop.*A session holds the role.*last note 9 min ago.*1 waiting on it.*Foreman has it: widgetshop: #21 Stuck/);
  assert.doesNotMatch(nl, /never woken yet/);
  // Bug: a waiting line was set as plain text, so a blocked issue titled "Fix `retry`" showed its backticks; it goes
  // through the shared text parts, which draw the span as code.
  const ticked = two();
  ticked.panels.machine.data.foremen = [{ projects: ['sample'], group: false, held: true, since: null, lastWakeAt: null, waiting: ['Conveyor: sample: blocked: #13 Fix `retry`'] }];
  const wl = panel(page(ticked), 'machine').querySelector('.foreman-waiting > li');
  assert.doesNotMatch(wl.textContent, /`/, `the waiting line ${wl.textContent} shows its backticks`);
  assert.equal(wl.querySelector('code').textContent, 'retry');
  // Foremen that could not be read are said, with why; the projects still show.
  const bad = two(); Object.assign(bad.panels.machine.data, { foremen: null, foremenError: 'conveyor/host.json records are not understood' });
  const x = page(bad);
  assert.match(panel(x, 'machine').textContent, /The Board could not read the Foremen, so it shows none\. It reads them again in about a minute\./);
  // Issue 415 (UX5): the reason names a file, so it is on tap only.
  assert.equal(panel(x, 'machine').querySelector('.warn-note[data-tip]').dataset.tip, 'Details: conveyor/host.json records are not understood');
  assert.doesNotMatch(panel(x, 'machine').textContent, /host\.json/);
  assert.equal(panel(x, 'machine').querySelectorAll('.project').length, 2);
});

test('the machine: metrics show each project and the machine side by side: cards landed, time to land and cost', () => {
  const w = page(two());
  // Each row's project, cards landed, time to land and cost (its other columns: dashboard-view.ct2-telemetry.test.mjs).
  const pick = (tr) => [0, 1, 9, 4].map((i) => tr.children[i].textContent);
  const rows = () => Array.from(panel(w, 'metrics').querySelectorAll('.metrics-compare tbody tr'), pick);
  assert.deepEqual(Array.from(panel(w, 'metrics').querySelectorAll('.metrics-compare thead th'), (c) => c.textContent),
    ['Project', 'Landed', 'Blocked', '1st-GO %', 'Cost', 'Per landed', 'Run h', 'Cards / run h', 'Cost / run h', 'Issue opened to landed (median)']);
  assert.deepEqual(rows(), [['widgetshop', '3', '1 h 00 min', '—'], ['sample', '7', '1 h 58 min', '$14.00'], ['Build machine', '10', '1 h 36 min', '—']],
    'a cost that was not priced is a dash for the project and for the machine, never a sum of the priced part');
  // Bug: the comparison ignored the machine head's filter and sort. Sorted by project, its projects are in that
  // order; filtered to one project, that project's row beside the machine's, which stays every project's.
  // Bug: a card's row of measurements named no project: each is tagged with its own, as on every other list.
  const cardTags = Array.from(panel(w, 'metrics').querySelectorAll('.card-detail > summary .project-tag'), (t) => t.textContent);
  assert.ok(cardTags.length > 0 && cardTags.every((t) => t === 'sample'), 'each card row of the open project carries its project tag');
  sortByProject(w);
  assert.deepEqual(rows().map((r) => r[0]), ['sample', 'widgetshop', 'Build machine']);
  sortByProject(w);
  showAt(w, 'widgetshop');
  assert.deepEqual(rows(), [['widgetshop', '3', '1 h 00 min', '—'], ['Build machine', '10', '1 h 36 min', '—']]);
  // Bug: a machine with one project showed no comparison at all: its one project is set beside the machine too.
  // Bug: a cost that leaves out steps with no price showed as the whole cost, for a project and for the machine.
  const part = two();
  part.panels.metrics.data.compare = { projects: [{ repo: 'widgetshop', landed: 3, leadSec: 3600, usd: 5, usdLeftOut: 1 }, { repo: 'sample', landed: 7, leadSec: 7110, usd: 14, usdLeftOut: 0 }],
    machine: { landed: 10, leadSec: 5760, usd: 19, usdLeftOut: 1 } };
  assert.deepEqual(Array.from(panel(page(part), 'metrics').querySelectorAll('.metrics-compare tbody tr'), (tr) => tr.children[4].textContent),
    ['$5.00 (1 step not priced, left out)', '$14.00', '$19.00 (1 step not priced, left out)']);
  const alone = full();
  alone.panels.metrics.data.compare = { projects: [{ repo: 'sample', landed: 7, leadSec: 7110, usd: 14 }], machine: { landed: 7, leadSec: 7110, usd: 14 } };
  assert.deepEqual(Array.from(panel(page(alone), 'metrics').querySelectorAll('.metrics-compare tbody tr'), pick),
    [['sample', '7', '1 h 58 min', '$14.00'], ['Build machine', '7', '1 h 58 min', '$14.00']]);
});

// Bug: a step not priced showed its issue number and no project: with two projects on the machine, #1 of one and #1
// of the other read as the same card.
test('the machine: Cost tags each step not priced with its project, so the same issue number in two projects is told apart', () => {
  const d = two();
  Object.assign(d.panels.cost.data.cards, { unpricedSteps: 2, todayLeftOut: 2, weekLeftOut: 2, perLandedLeftOut: 0, unpriced: [
    { repo: 'sample', card: 'c1-1', issue: 1, url: 'https://example.com/sample/issues/1', step: 'build', time: iso(T0 - 600000), why: 'no model recorded' },
    { repo: 'widgetshop', card: 'c4-1', issue: 1, url: 'https://example.com/widgetshop/issues/1', step: 'build', time: iso(T0 - 600000), why: 'no model recorded' }] });
  const w = page(d);
  const rows = Array.from(panel(w, 'cost').querySelector('.rows').children, (li) => [li.querySelector('.project-tag').textContent, li.querySelector('.issue').textContent]);
  assert.deepEqual(rows, [['sample', '#1'], ['widgetshop', '#1']]);
});

// Bug: Cost and Health ignored the machine head's filter and sort: ?project=sample still showed widgetshop's cost
// rows under the sums of both projects, and widgetshop's loop and push checks.
test('the machine: Cost and Health are cut to the project Scope shows, and Cost keeps each project\'s rows together when sorted', () => {
  const d = two();
  const c = d.panels.cost.data.cards;
  c.perCard.push(wi(5, 'Widget build', { card: 'c4-5', todayUsd: 2.25, weekUsd: 9, state: 'on the belt' }));
  Object.assign(c, { todayUsd: 6.5, weekUsd: 23, unpricedSteps: 1, todayLeftOut: 1, weekLeftOut: 1, perLandedLeftOut: 0,
    unpriced: [wi(5, 'Widget build', { card: 'c4-5', step: 'build', time: iso(T0 - 600000), why: 'no model recorded' })],
    byRepo: { sample: { todayUsd: 4.25, weekUsd: 14, perLandedUsd: 1, landedAfter: { 1: 3, 2: 1, 3: 0, more: 0 }, unpricedSteps: 0, todayLeftOut: 0, weekLeftOut: 0, perLandedLeftOut: 0 },
      widgetshop: { todayUsd: 2.25, weekUsd: 9, perLandedUsd: null, landedAfter: { 1: 0, 2: 0, 3: 0, more: 0 }, unpricedSteps: 1, todayLeftOut: 1, weekLeftOut: 1, perLandedLeftOut: 0 } } });
  d.panels.health.data.records.push({ ...clone(d.panels.health.data.records[0]), repo: 'widgetshop' });
  // A blocked card of widgetshop, newer than sample's: newest first puts it on top, a sort by project does not.
  d.panels.needs.data.cards.blocked.find((x) => x.repo === 'widgetshop').since = iso(T0 - 1000);
  const w = v2({ query: '?tab=overview&view=active', reducedMotion: true });  // a figure that changes shows its new value at once
  deliver(w, d);
  const figure = (k) => panel(w, 'cost').querySelector(`[data-figure="${k}"]`).textContent;
  const checks = () => Array.from(panel(w, 'health').querySelectorAll('.checks > dt'), (t) => t.textContent).filter((t) => /^Conveyor/.test(t));
  const blocked = () => Array.from(panel(w, 'needs').querySelectorAll('[data-group="blocked"] .rows .project-tag'), (t) => t.textContent);
  // The steps not priced are a list of their own, above the cards': each of its rows names its project too.
  const lists = () => Array.from(panel(w, 'cost').querySelectorAll('.rows, table.per-card'), (l) => Array.from(l.querySelectorAll('.project-tag'), (t) => t.textContent));
  assert.deepEqual(lists()[0], ['widgetshop'], 'the step not priced says whose it is');
  assert.deepEqual(lists()[1][0], 'widgetshop', 'every project, the costliest card first, each row tagged with its project');
  assert.match(figure('week'), /\$23\.00/);
  assert.deepEqual(checks(), ['Conveyor (sample)', 'Conveyor (widgetshop)']);
  assert.equal(blocked()[0], 'widgetshop');
  // Sorted by project: each project's rows together, the panel's own order kept inside a project.
  sortByProject(w);
  assert.deepEqual([...new Set(lists()[1])], ['sample', 'widgetshop'], 'the widgetshop rows come after every sample row');
  assert.equal(panel(w, 'cost').querySelector('table.per-card tbody tr td:last-child').textContent, '$6.25', 'sample\'s costliest card is still its first (its 7 days)');
  assert.equal(blocked()[0], 'sample', 'a panel that orders its list itself keeps each project\'s rows together too');
  sortByProject(w);
  // One project only: its rows, its own figures and its own checks.
  showAt(w, 'sample');
  assert.deepEqual([...new Set(tagsOf(w, 'cost'))], ['sample']);
  assert.match(figure('week'), /\$14\.00/, 'the figures are that project\'s own, not the sum of every project');
  assert.doesNotMatch(panel(w, 'cost').textContent, /no price/, 'widgetshop\'s unpriced step is not sample\'s');
  assert.deepEqual(checks(), ['Conveyor'], 'Health checks that project\'s record alone');
  showAt(w, 'widgetshop');
  assert.match(figure('today'), /\$2\.25/);
  assert.match(panel(w, 'cost').textContent, /1 step has no price, and the figures above do not include it:/);
  // Bug it catches (#2957): the steps left out of each figure as words in the sentence, not as warning tiles.
  const left = panel(w, 'cost').querySelector('.unpriced-left');
  assert.deepEqual([countTiles(left), Array.from(left.querySelectorAll('.fact-count'), (t) => t.classList.contains('fact-warn'))], [['1 today', '1 in 7 days'], [true, true]], left.outerHTML);
  assert.match(panel(w, 'cost').textContent, /Every session on this machine: \$12\.50 today/, 'the sessions stay the machine\'s');
});

// Bug: a project's cost today hid the steps it leaves out for having no price: $5.00 read as the whole cost.
test('the machine: a project\'s cost today says how many steps have no price', () => {
  const d = two();
  Object.assign(d.panels.machine.data.projects[1], { todayUsd: 5, todayLeftOut: 1 });
  d.panels.machine.data.projects[0].todayLeftOut = 0;
  const w = page(d);
  assert.match(said(section(w, 'widgetshop').querySelector('.project-head')), /Cost today\$5\.00/);
  assert.equal(section(w, 'widgetshop').querySelector('.project-head > .chip-warn')?.textContent, '1 step has no price', 'the steps with no price a chip beside the cost');
  assert.doesNotMatch(said(section(w, 'sample').querySelector('.project-head')), /no price/);
});

// Bug: a link that carried the filter and no ?repo= (?project=widgetshop) cut every list to widgetshop while the
// Board, and its controls, stayed on the host's first project: a hold or a pause went to the wrong project.
test('the machine: a link scoped to one project shows that project\'s Board, and Scope picks the Board\'s project with the filter', () => {
  const w = page(two(), '?tab=overview&view=active&project=widgetshop');
  assert.deepEqual(sections(w).map((s) => s.dataset.project), ['widgetshop']);
  assert.equal(boardOf(w), 'widgetshop', 'the Board is the filtered project\'s, with no ?repo= in the address');
  // The filter wins over a ?repo= that names another project.
  assert.equal(boardOf(page(two(), '?tab=overview&view=active&project=sample&repo=widgetshop')), 'sample');
  // Another project picked in Scope moves the Board with it: the Board never shows a project the filter hides.
  showAt(w, 'sample');
  const u = new URL(w.location.href).searchParams;
  assert.deepEqual([u.get('project'), u.get('repo')], ['sample', 'sample']);
  assert.deepEqual(sections(w).map((s) => s.dataset.project), ['sample']);
  assert.equal(boardOf(w), 'sample');
});

// Issue 1538: the cap counts every card on the belt but a landing one, a card that waits on another card too, so the
// Belt panel counts as the On the belt tile does, and scoped to one project it counts that project's cards against
// its own cap. Bug it catches: the panel took the part's waiting count off its figure, so the owner saw fewer cards
// against the cap than the belt held; or, scoped, it counted every project's cards. The part still carries waiting
// here, as an older Board's does.
test('the belt: its count holds every card on the belt, a waiting one too, each project its own', () => {
  const d = two();
  // widgetshop's second card waits on its first, so a count that drops the cards with step 'waiting' fails here.
  Object.assign(d.panels.belt.data.cards.find((c) => c.card === 'c4-6'), { step: 'waiting', waitsOn: { card: 'c4-5', issue: 5, state: 'building' } });
  Object.assign(d.panels.belt.data, { waiting: 1, byRepo: { sample: { cap: 3, waiting: 0 }, widgetshop: { cap: 5, waiting: 1 } } });
  const w = page(d);
  const count = () => panel(w, 'belt').querySelector('.panel-count').textContent;
  assert.equal(count(), '3 of 8', 'three cards, one waiting: all three count');
  showAt(w, 'widgetshop');
  assert.equal(count(), '2 of 5', 'widgetshop: its two cards, the waiting one too, of its own cap');
  showAt(w, 'sample');
  assert.equal(count(), '1 of 3', 'sample: its one card of its own cap, no other project\'s card counted');
});
