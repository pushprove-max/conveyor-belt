// SPDX-License-Identifier: Apache-2.0
// Decision cards, saved choices and planner runs.
import assert from 'node:assert/strict';
import { deliver, settle, later, advance, full, cases, $, cssRule } from './dashboard-view.helpers.mjs';
import { v2, key, choose } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
// Two decisions as a plan record holds them (parts/plan-decisions.js decisionsOf): D-01, of 4 options, with A chosen
// and B advised.
const DECISIONS = [
  { id: 'D-01', title: 'Store', summary: 'Where the queue is kept.', recommended: 'B', chosen: 'A',
    options: [{ id: 'A', name: 'Files', summary: 'One file a card.', pros: 'simple', cons: 'no locks', visual: 'table' }, { id: 'B', name: 'SQLite', pros: 'WAL', visual: 'split' },
      { id: 'C', name: 'Postgres' }, { id: 'D', name: 'Cloud', visual: 'sqlite' }],
    comparison: [['Setup', 'none', 'one file', 'a server', 'an account']] },
  { id: 'D-02', title: 'Layout', options: [{ id: 'A', name: 'Tabs' }, { id: 'B', name: 'Stack' }] },
];
const NONE = { decision: false, filed: false, mockup: false, review: false };
// A plan record as `conveyor.sh plan list` gives it (lib/planrun.sh plan.json, with spent, saved and decisions: each
// decision the plan saved, read as JSON, and null for one saved as text, plandecisions(); seatsMax, the most reviewers
// of a review).
const PLAN = { id: '0123456789ab', planRev: 1, cli: 'claude', model: 'claude-opus-5-5', effort: 'high', planusd: 5, state: 'done', run: 1,
  created: '2026-12-08T05:00:00Z', updated: '2026-12-08T05:01:00Z', reason: '', spent: 0.12, saved: NONE, decisions: [...DECISIONS, null],
  decisionNames: ['d1', 'd2', 'd3'], seatsMax: 6 };
// The page on Plan with the plan list plans. A POST to api/plans… is kept in w.planPosts and answered 202 with run 2
// unless w.nextRun is set (PLAN for a start), a pick with w.pickAnswer ([status, text], the host's line by default), a
// step with w.stepAnswer ([status, text]) when set; a
// read of a run's log is the shared fake server's (w.logReply, w.logAsks); talk, when given, is the saved talk
// (w.talkReply's messages) of the first read.
async function page(plans = [PLAN], talk = undefined, d = full()) {
  const { builder } = d.panels.rules.data.modelSettings;
  builder.clis.codex.models = ['gpt-6.2-sol'];
  const w = v2({ query: '?tab=plan' }), fetch = w.fetch;
  if (talk) w.talkReply = () => ({ messages: talk });
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(plans) });
  w.planPosts = [];
  w.fetch = (url, opt) => {
    if (opt?.method !== 'POST' || !/^api\/plans(\/|$)/.test(url)) return fetch(url, opt);
    w.planPosts.push({ url, body: JSON.parse(opt.body) });
    const id = (/^api\/plans\/([0-9a-f]{12})\//.exec(url) || [null, PLAN.id])[1];
    if (/\/pick$/.test(url)) {
      const [status, t] = w.pickAnswer || [200, `conveyor: plan ${id}: the decision stored`];
      return Promise.resolve({ ok: status === 200, status, text: () => Promise.resolve(t) });
    }
    if (/\/step$/.test(url) && w.stepAnswer) return Promise.resolve({ ok: false, status: w.stepAnswer[0], text: () => Promise.resolve(w.stepAnswer[1]) });
    const run = w.nextRun ?? 2;
    return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(JSON.stringify({ plan: id, run, runId: `${id}.${run}` })) });
  };
  deliver(w, d);
  await settle(); await settle();
  if (plans.length) {
    if ($(w, '#plan-start-project')) choose(w, '#plan-start-project', 'sample');
    $(w, '.saved-card .btn-primary').click();
    await settle(); await settle();
  }
  return w;
}
const barText = (w) => $(w, '#plan-bar').textContent;

test('a failed talk refresh labels the previous conversation and retries on an unchanged idle poll', async () => {
  const w = await page([PLAN], [{ role: 'user', text: 'First question' }, { role: 'assistant', text: 'First answer' }]);
  assert.match($(w, '.plan-talk').textContent, /First answer/);
  w.talkReply = () => Promise.reject(new Error('Host offline'));
  w.plansReply = chosen('B');
  advance(w, 30000);
  await settle(); await settle();
  assert.match($(w, '.plan-talk').textContent, /could not read the saved talk.*Host offline/);
  assert.match($(w, '.plan-talk').textContent, /Showing the last conversation.*First answer/s);
  assert.match($(w, '.plan-talk details').textContent, /First question/);
  w.talkReply = () => ({ messages: [{ role: 'assistant', text: 'New answer' }] });
  advance(w, 30000);
  await settle(); await settle();
  assert.match($(w, '.plan-talk').textContent, /New answer/);
  assert.doesNotMatch($(w, '.plan-talk').textContent, /Host offline|First answer/);
});

test('zero decisions still show a safe planner question and keep the exact reply until a confirmed step succeeds', async () => {
  const w = await page([{ ...PLAN, decisions: [], decisionNames: [] }], [
    { role: 'user', text: 'Plan the store.' },
    { role: 'assistant', text: 'Earlier answer.\n```decision\n{"id":"private"}\n```' },
    { role: 'user', mode: 'draft', text: 'Revise the drafted plan and its issues with these changes from the owner:\n\n' +
      'Split issue 2.\n\nWrite the plan and its issues from the decisions as chosen and the newest mockup.\n\n' +
      '# The form of a plan and its issues\nInternal rules' },
    { role: 'assistant', text: '````plan\nInternal plan\n````\n```issues\n[{"title":"internal"}]\n```' },
    { role: 'user', mode: 'mockup', text: 'Move the search box.' },
    { role: 'assistant', text: '<!DOCTYPE html>\n<html>Internal mockup</html>' },
    { role: 'assistant', text: 'Which **store**? <img src=x>' },
  ]);
  const card = $(w, '.plan-reply');
  assert.equal(card.querySelector('h2').textContent, "Planner's reply");
  assert.equal(card.querySelector('.plan-md strong').textContent, 'store');
  assert.equal(card.querySelector('img'), null);
  // Draft and mockup runs must keep the owner's requests without the engine wrappers.
  assert.match(card.querySelector('details').textContent, /Plan the store.*Earlier answer.*Split issue 2.*Move the search box/s);
  assert.doesNotMatch(card.textContent, /private|internal|form of a plan|Revise the drafted|Write the plan|html|```/i);
  const field = () => $(w, '#plan-reply'), text = '  Files\nfor now.  ';
  assert.equal(field().labels[0].textContent, 'Reply to the planner');
  assert.ok($(w, '#plan-send-reply .chip.chip-warn.cost-hint'));
  field().value = text;
  field().dispatchEvent(new w.Event('input', { bubbles: true }));
  key(w, 'Enter', field(), { ctrlKey: true });
  assert.equal(w.planPosts.length, 0);
  w.stepAnswer = [409, 'Plan changed'];
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.equal(field().value, text);
  assert.match(barText(w), /Plan changed/);
  delete w.stepAnswer;
  key(w, 'Enter', field(), { metaKey: true });
  assert.equal(w.planPosts.length, 1);
  $(w, '#plan-confirm').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.map(({ url, body }) => [url, body.message, body.rev]),
    Array(2).fill([`api/plans/${PLAN.id}/step`, text, PLAN.planRev]));
  assert.equal(field().value, '');
});
const pressed = (w) => Array.from(w.document.querySelectorAll('.opt-card button[aria-pressed="true"]'), (b) => b.dataset.opt);
const chosenCol = (w) => Array.from(w.document.querySelectorAll('.cmp-table .chosen-cell'), (c) => c.textContent);
const alt = (w, n, target = w.document.body) => key(w, '¡', target, { altKey: true, code: `Digit${n}` });  // key: what a layout types; code: the place
const stale = (w) => /Review stale/.test($(w, '.plan-decisions').textContent);

// The pick POSTs sent, as [decision, option, rev].
const picks = (w) => w.planPosts.filter((p) => /\/pick$/.test(p.url)).map((p) => [p.body.decision, p.body.option, p.body.rev]);
// The plan list the host gives once it stored option o of D-01 (one more planRev).
const chosen = (o) => () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, planRev: 2, decisions: [{ ...DECISIONS[0], chosen: o }, DECISIONS[1], null] }]) });
const chip = (w, o) => /Chosen/.test($(w, `#plan-opt-${o}`).closest('.opt-card').textContent);

// Saved marks could get ahead of the reread, or a note could follow the screen position to another question.
test('Decisions rereads each pick and clear, focuses questions and keeps unsent notes out of paid turns', async () => {
  const decisions = [
    { id: 'D1', title: 'How long should a filter last?', recommended: 'A', options: [
      { id: 'A', name: 'Only this tab', summary: 'Clears when the tab closes.', cons: 'No shared settings.' },
      { id: 'B', name: 'This device', summary: 'Keeps the filter after a restart.', cons: 'Other users here see it.' }] },
    { id: 'D2', title: 'Where should Clear filter go?', recommended: 'A', options: [
      { id: 'A', name: 'Above the list', summary: 'The active filter stays visible.', cons: 'Uses one row.' },
      { id: 'B', name: 'In a menu', summary: 'Leaves room for more cards.', cons: 'A filter can be easy to miss.' }] },
  ];
  const plan = { ...PLAN, decisions, decisionNames: ['one', 'two'] }, w = await page([structuredClone(plan)], [{ run: 1, role: 'user', text: 'A saved note.' }]);
  $(w, '#plan-stage-2').click();
  const click = (label) => {
    const b = Array.from(w.document.querySelectorAll('.plan-decisions button, .plan-decisions summary'))
      .find((el) => (el.closest('.opt-card') || el).textContent.trim() === label);
    assert.ok(b && !b.disabled, label);
    b.click();
  };
  const focus = (label, i) => {
    click(label);
    assert.equal(w.document.activeElement.textContent, decisions[i].title, label);
  };
  let reads = 0;
  w.plansReply = () => ({ ok: true, json: async () => {
    reads++;
    return [{ ...plan, planRev: 1 + picks(w).length, decisions: decisions.map((d) => ({ ...d })) }];
  } });
  const save = async (label, i, option) => {
    const n = picks(w).length, before = reads, same = option === decisions[i].chosen;
    click(label);
    decisions[i].chosen = option;
    await settle(); await settle();
    assert.ok(reads > before, label);
    assert.equal(picks(w).length, n + Number(!same));
    if (!same) assert.deepEqual(picks(w).at(-1), [plan.decisionNames[i], option || 'none', n + 1]);
    assert.deepEqual(pressed(w), option ? [option] : []);
  };
  focus('#2 Where should Clear filter go?', 1);
  assert.match($(w, '#plan-opt-B').closest('.opt-card').textContent, /Leaves room for more cards.*Watch out for A filter can be easy to miss/);
  focus('#1 How long should a filter last?', 0);
  await save('Option A Only this tab Recommended Clears when the tab closes. Watch out for No shared settings.', 0, 'A');
  assert.ok($(w, '#plan-send-choices').disabled);
  focus('Next decision →', 1);
  const menu = 'Option B In a menu Leaves room for more cards. Watch out for A filter can be easy to miss.';
  await save(menu, 1, 'B');
  const f = $(w, '#plan-dec-custom');
  assert.equal(f.maxLength, 800);
  f.value = 'Keep it visible.'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  focus('#1 ✓ How long should a filter last?', 0);
  assert.equal($(w, '#plan-dec-custom').value, '');
  await save('Option B This device Keeps the filter after a restart. Watch out for Other users here see it.', 0, 'B');
  focus('#2 ✓ Where should Clear filter go?', 1);
  assert.equal($(w, '#plan-dec-custom').value, 'Keep it visible.');
  await save(menu.replace('menu', 'menu Chosen'), 1, 'B');
  click('Get 4 more options Paid run');
  assert.match(barText(w), /Ask the planner for 4 more visual options of D2/);
  assert.match(barText(w), /Final cost unknown/);
  $(w, '#plan-cancel').click();
  click('Send choices Paid run');
  assert.match(barText(w), /Keep it visible/);
  assert.match(barText(w), /Final cost unknown/);
  $(w, '#plan-cancel').click();
  assert.equal(w.planPosts.length, picks(w).length, 'no paid request');
  await save('Clear pick', 1, undefined);
  await save('Option A Above the list Recommended The active filter stays visible. Watch out for Uses one row.', 1, 'A');
});

test('Quick picks target the visible decision and planner steps replace stale previews and comparison rows', async () => {
  const titles = ['Live Update Transport', 'Alert Card Style', 'Triage & Acknowledge Flow', 'Navigation Placement', 'History Retention'];
  const decisions = titles.map((title, i) => ({ ...DECISIONS[0], title, id: 'D' + (i + 1), chosen: i === 2 ? '' : 'A' }));
  const plan = { ...PLAN, issueNum: 42, decisions, decisionNames: decisions.map((d) => d.id) };
  const w = await page([structuredClone(plan)]);
  const click = (label) => {
    const b = Array.from(w.document.querySelectorAll('.plan-decisions button')).find((x) => x.textContent === label);
    assert.ok(b && !b.disabled, label);
    b.click();
  };
  assert.equal($(w, '.plan-head .issue-pill').textContent, 'Refining #42');
  titles.forEach((title, i) => {
    click(`#${i + 1} ` + (i === 2 ? '' : '✓ ') + title);
    assert.equal($(w, '#plan-question').textContent, title);
    assert.equal($(w, '.eyebrow').textContent, `DECISION ${i + 1} OF 5`);
  });
  click('View plan →');
  assert.ok($(w, '#plan-document-view'));
  $(w, '#plan-stage-2').click();
  click('#3 ' + titles[2]);
  const d = decisions[2];
  w.plansReply = () => ({ ok: true, json: async () => [structuredClone(plan)] });
  for (const id of 'ABCD') {
    click(id);
    d.chosen = id;
    plan.planRev++;
    await settle(); await settle();
    assert.deepEqual(picks(w).at(-1), ['D3', id, plan.planRev - 1]);
    assert.equal($(w, '.qp-btn[aria-pressed=true]').textContent, id);
  }
  click('Customize ▾');
  const input = $(w, '#plan-dec-custom');
  input.value = 'Snooze one hour';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  for (const [label, message, ids] of [['Send note', /D3.*Option D.*Snooze one hour/, 'ABCD'], ['Get 4 more options', /4 more visual options.*D3/, 'ABCDEFGH']]) {
    click(`${label} Paid run`);
    w.nextRun = plan.run + 1;
    w.logReply = { events: [], cursor: plan.planRev, more: false };
    $(w, '#plan-confirm').click();
    await settle(); await settle();
    const post = w.planPosts.at(-1);
    assert.equal(post.url, `api/plans/${plan.id}/step`);
    assert.equal(post.body.rev, plan.planRev);
    assert.match(post.body.message, message);
    d.options = Array.from(ids, (id) => ({ id, name: id, visualHtml: `<b onclick="bad()">${label}</b><script>bad()</script>` }));
    d.comparison = [['Flow', ...Array.from(ids, (id) => label + id)]];
    plan.planRev++;
    plan.run = w.nextRun;
    w.logReply = { events: [{ run: plan.run, kind: 'end', state: 'done' }], cursor: plan.planRev, more: false };
    advance(w, 2000);
    await settle(); await settle();
    const buttons = $(w, '.quick-picks').querySelectorAll('.qp-btn');
    assert.deepEqual(Array.from(buttons, (b) => b.textContent), [...ids]);
    assert.ok($(w, '.opt-preview iframe').srcdoc.endsWith(d.options[0].visualHtml));
    assert.equal($(w, '.cmp-table td:last-child').textContent, label + ids.at(-1));
  }
  assert.ok($(w, '#plan-more').disabled);
  click('Next decision →');
  assert.equal($(w, '#plan-question').textContent, titles[3]);
});

test('Send choices refuses a combined turn over the message limit before confirmation', async () => {
  const one = { ...DECISIONS[0], title: 'x'.repeat(20000) };
  const w = await page([{ ...PLAN, decisions: [one], decisionNames: ['d1'] }]);
  $(w, '#plan-stage-2').click();
  $(w, '#plan-send-choices').click();
  assert.match(barText(w), /Shorten the choices/);
  assert.ok(!$(w, '#plan-confirm'));
});

test('More options must show the isolated preview and tradeoffs and let Alt+8 pick the last card', async () => {
  const options = Array.from('ABCDEFGH', (id) => ({ id, name: id }));
  // Rewriting the mockup used to strip its styles and controls.
  const visualHtml = '<style>button{color:red}</style><button style="padding:2px">Stack</button><svg viewBox="0 0 20 20"><circle r="5"/></svg>';
  Object.assign(options[7], { visualHtml, worksWellWhen: ['Small', 'Narrow'], watchOutFor: ['Scrolling'] });
  const w = await page([{ ...PLAN, decisions: [{ ...DECISIONS[1], options }], decisionNames: ['d2'] }]);
  w.document.documentElement.dataset.theme = 'dark';
  $(w, '#plan-stage-2').click();
  const frame = $(w, '#plan-opt-H').closest('.opt-card').querySelector('iframe');
  // jsdom enforces neither the inherited CSP that blocked styles nor the layout that clipped tall cards.
  const policy = $(w, 'meta[http-equiv="Content-Security-Policy"]').content.split(';').map(s => s.trim());
  assert.ok(policy.includes("style-src 'self' 'unsafe-inline'"));
  assert.ok(policy.includes("script-src 'self'"));
  assert.equal(cssRule('.opt-preview iframe').height, '232px');
  assert.equal(frame.getAttribute('sandbox'), '');
  assert.equal(frame.getAttribute('inert'), '');
  assert.ok(frame.srcdoc.endsWith(visualHtml));
  const base = frame.srcdoc.slice(0, -visualHtml.length);
  // A light canvas behind a dark preview hid the Board's light text.
  const preview = new w.DOMParser().parseFromString(base, 'text/html');
  assert.equal(preview.querySelector('meta[name="color-scheme"]')?.content, 'dark');
  assert.ok(base.startsWith(`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'">`));
  assert.match(base, /<style>[^<]*background:transparent/);
  assert.doesNotMatch(base, /ct-shell\.css/);
  assert.match($(w, '#plan-opt-H').closest('.opt-card').querySelector('.opt-pro').textContent, /Small.*Narrow/);
  assert.match($(w, '#plan-opt-H').closest('.opt-card').querySelector('.opt-con').textContent, /Scrolling/);
  alt(w, 8);
  assert.deepEqual(picks(w), [['d2', 'H', 1]]);
  await settle();
});

// Bug it catches: a pick kept only in the page's memory, so the engine never had it (a reload, or the CLI's next
// `plan pick`, lost it); a card that fails to highlight optimistically while POST /pick runs or fails to reflect the
// list read after it; Alt+n read by e.key
// (a layout's own character, here ¡), a key of the 4 that sends no pick or another card's option, or one let through
// from a field or an overlay; the comparison table's column left on the old option, or a review not marked stale by a
// new pick (or a click on the option already chosen sent as a pick); a card with no picture of its option's layout
// (the mockup's, between its head and its summary), or one whose picture is an empty frame, with none of its layout's
// blocks; and a decision saved as text (null in the plan list) shown, or dropped with no word.
test('stage 2 sends a click or Alt+1 to Alt+4 as `plan pick` and shows Chosen from the list read after it', async () => {
  const w = await page();
  $(w, '#plan-stage-2').click();
  assert.match($(w, '.plan-decisions').textContent, /1 decision of the plan could not be read, so it is not shown\./);
  assert.deepEqual([pressed(w), chosenCol(w)], [['A'], ['Option A: Files', 'none']], 'the record\'s choice');
  // [visual, the picture's class, its blocks]: table 4 bars; split 2 panes of 3 and 2 blocks; grid 4 panes.
  assert.deepEqual(Array.from(w.document.querySelectorAll('.opt-card'), (c) => {
    const pic = c.children[1], mini = pic.firstElementChild;
    return [pic.dataset.visual, mini && mini.className, mini ? mini.querySelectorAll('span').length : 0];
  }), [['table', 'mini mini-table', 4], ['split', 'mini mini-split', 7], ['grid', 'mini mini-grid', 4], ['grid', 'mini mini-grid', 4]]);
  assert.ok($(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview + .opt-what'), 'the picture sits before the summary');
  $(w, '#plan-opt-A').click();
  await settle();
  assert.deepEqual([picks(w), stale(w)], [[], false], 'the option already chosen sends nothing');
  w.plansReply = chosen('B');
  $(w, '#plan-opt-B').click();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/pick`, body: { repo: 'sample', decision: 'd1', option: 'B', rev: 1 } }],
    'the pick goes to the engine under the decision\'s saved name, on the planRev shown');
  assert.deepEqual([pressed(w), chip(w, 'B')], [['B'], true], 'optimistic highlight appears before /pick returns');
  await settle(); await settle();
  assert.deepEqual([pressed(w), chosenCol(w), chip(w, 'B'), chip(w, 'A')], [['B'], ['Option B: SQLite', 'one file'], true, false], 'the list read after the pick gives B');
  assert.equal(stale(w), false, 'a new pick on a brand-new plan without draft or review shows no stale review chip');
  w.plansReply = () => chosen(picks(w).pop()[1])();  // the list gives the option the last pick stored, so each Alt+n is a new pick
  for (const n of [1, 4, 3, 2]) { alt(w, n); await settle(); await settle(); }
  assert.deepEqual(picks(w).slice(1), [['d1', 'A', 2], ['d1', 'D', 2], ['d1', 'C', 2], ['d1', 'B', 2]], 'Alt+n sends option n');
  alt(w, 1, $(w, '#plan-dec-custom'));
  $(w, '#overlay-bg').hidden = false;
  alt(w, 1);
  await settle();
  assert.equal(picks(w).length, 5, 'not from a field, and not with an overlay open');
});

// Bug it catches: a pick the host refused (here its rev check: the plan changed since the list read) shown as Saved,
test('a refused pick keeps the saved choice and shows the reason in the bar', async () => {
  const w = await page();
  $(w, '#plan-stage-2').click();
  w.pickAnswer = [409, 'conveyor: plan 0123456789ab is at planRev 2, not 1: read it again'];
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.deepEqual([picks(w), pressed(w), chip(w, 'B'), stale(w)], [[['d1', 'B', 1]], ['A'], false, false], 'the clicked card does not change');
  assert.match(barText(w), /D-01: Option B was not stored: conveyor: plan 0123456789ab is at planRev 2, not 1/);
});

test('steering during the list read cannot drop a pick or send it to the new project', async () => {
  const d = full(), r = d.panels.rules.data;
  d.panels.machine.data.repos = ['sample', 'b'];
  r.repos = ['sample', 'b']; r.others = { b: { ...JSON.parse(JSON.stringify(r)), repo: 'b', repos: undefined, others: undefined } };
  const one = { ...PLAN, decisions: [{ ...DECISIONS[1], chosen: 'A' }], decisionNames: ['d1'] };
  const w = await page([one], undefined, d);
  $(w, '#plan-stage-2').click();
  let give;
  w.plansReply = () => ({ ok: true, status: 200, json: () => new Promise((resolve) => { give = resolve; }) });
  $(w, '#plan-opt-A').click();
  await settle();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([]) });
  $(w, '#page-scope').click();
  $(w, '[data-act="steer-project"][data-project="b"]').click();
  await settle(); await settle();
  assert.equal($(w, '.plan-studio').dataset.repo, 'b');
  give([{ ...one, planRev: 2, decisions: [{ ...DECISIONS[1], chosen: 'B' }] }]);
  await settle(); await settle();
  assert.deepEqual(w.planPosts, [{ url: `api/plans/${PLAN.id}/pick`, body: { repo: 'sample', decision: 'd1', option: 'A', rev: 2 } }]);
});

// Bugs it catches: (1) a click on the option the page shows as chosen dropped, when the engine already holds another
// (a `conveyor.sh plan pick` since the last read): the Board shows A and the engine keeps B. (2) Send choices let
// through after the pick's answer but before the list read after it ends, so the turn names the option from before.
test('a click on the option shown as chosen is sent when the list read again holds another, and Send choices waits for that read', async () => {
  const one = { ...PLAN, decisions: [{ ...DECISIONS[1], chosen: 'A' }], decisionNames: ['d1'] }, w = await page([one]);
  const listOf = (o) => [{ ...one, planRev: 2, decisions: [{ ...DECISIONS[1], chosen: o }] }];
  $(w, '#plan-stage-2').click();
  // The CLI stored B; after the Board's pick, the list gives the option that pick stored.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(listOf(picks(w).length ? picks(w).pop()[1] : 'B')) });
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.deepEqual(picks(w), [['d1', 'A', 2]], 'A goes to the engine on the planRev read again');
  let give;
  w.plansReply = () => ({ ok: true, status: 200, json: () => new Promise((r) => { give = () => r(listOf('B')); }) });
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.equal(picks(w).length, 2, 'B is sent, and its answer is in');
  assert.ok(give, 'the list read after the pick is in flight');
  $(w, '#plan-send-choices').click();
  await settle();
  assert.deepEqual(w.planPosts.filter((p) => /\/step$/.test(p.url)), [], 'no turn while that read is in flight');
  give(); await settle(); await settle();
  w.plansReply = () => ({ ok: true, json: async () => listOf('B') });
  $(w, '#plan-send-choices').click();
  $(w, '#plan-confirm').click();
  await settle();
  assert.match(w.planPosts.filter((p) => /\/step$/.test(p.url)).map((p) => p.body.message).join('\n'), /D-02 \(Layout\): Option B/);
});

test('Stop remains usable after one stale poll and after the next poll locks writes', async () => {
  const w = await page([{ ...PLAN, state: 'running' }]);
  w.plansReply = () => ({ ok: false, status: 503, text: async () => 'Host busy' });
  const stop = () => $(w, `#plan-stop-${PLAN.id}`);
  for (const heading of [/Plan list is stale/, /Could not read plans/]) {
    advance(w, 2000); await settle();
    assert.match($(w, '.plan-studio').textContent, heading);
    assert.equal(stop().disabled, false);
  }
  stop().click();
  assert.equal(w.planPosts[0].url, `api/plans/${PLAN.id}/stop`);
  await settle();
});

// A failed refresh must block stale choices until Retry list reads the stored pick.
test('a failed list read disables picks and Send choices until Retry list succeeds', async () => {
  const one = { ...PLAN, decisions: [{ ...DECISIONS[1], chosen: 'A' }], decisionNames: ['d1'] }, w = await page([one]);
  const steps = () => w.planPosts.filter((p) => /\/step$/.test(p.url));
  $(w, '#plan-stage-2').click();
  w.plansReply = () => ({ ok: false, status: 504, text: () => Promise.resolve('') });
  $(w, '#plan-opt-B').click();
  await settle(); await settle();
  assert.deepEqual([picks(w), pressed(w)], [[['d1', 'B', 1]], ['A']], 'B is stored, and the list kept from before shows A');
  $(w, '#plan-send-choices').click();
  await settle();
  assert.deepEqual(steps(), [], 'no turn naming the old option');
  assert.ok($(w, '#plan-send-choices').disabled);
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.equal(picks(w).length, 1, 'no pick on the old list');
  assert.ok($(w, '#plan-opt-A').disabled);
  assert.match($(w, '.plan-studio').textContent, /Could not read plans/);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...one, planRev: 2, decisions: [{ ...DECISIONS[1], chosen: 'B' }] }]) });
  $(w, '#plan-retry').click();
  await settle(); await settle();
  $(w, '#plan-opt-A').click();  // a read that succeeds: the engine holds B, so A is sent
  await settle(); await settle();
  assert.deepEqual(picks(w).slice(1), [['d1', 'A', 2]]);
});

// A refresh during a pick must not send the choice to a newer plan started in another tab.
test('a click on the chosen card never sends a pick to a newer plan the read puts in view', async () => {
  const w = await page();
  const newer = { ...PLAN, id: 'fedcba987654', created: '2026-12-08T06:00:00Z', decisions: [{ ...DECISIONS[0], chosen: null }, DECISIONS[1], null] };
  $(w, '#plan-stage-2').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([newer, PLAN]) });
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.deepEqual(w.planPosts.filter((p) => /\/pick$/.test(p.url)).map((p) => p.url), [], 'the plan clicked holds A already; the newer plan is not changed');
});

// Bug it catches: a change typed to the option picked that leaves an existing review shown as current.
test('a change typed to a decision marks an existing review stale', async () => {
  const w = await page([{ ...PLAN, round: { round: 1, state: 'done', key: { planRev: 1 }, seats: [], findings: [] } }]);
  $(w, '#plan-stage-2').click();
  assert.ok(!stale(w));
  const f = $(w, '#plan-dec-custom');
  f.value = 'keep the old name'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.ok(stale(w));
});

async function secondTurn(w) {
  $(w, '#plan-more').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle();
}
test('a plan whose start event has sharedAccount says under the planner that it spends the cards\' usage limit, another does not', async () => {
  const shared = { ...PLAN, id: 'ba9876543210', created: '2026-12-07T05:00:00Z', sharedAccount: true };
  const other = { ...PLAN, id: 'cafe00000000', created: '2026-12-06T05:00:00Z', sharedAccount: false };
  const w = await page([{ ...PLAN, sharedAccount: false }, shared, other]);  // a new page: the Board as it is after a reload
  const line = () => $(w, '.plan-shared');
  const open = async (id) => {
    if ($(w, '#plan-back')) $(w, '#plan-back').click();
    $(w, `#plan-resume-${id}`).click(); await settle(); await settle();
  };
  await open(shared.id);
  assert.equal(line() && line().textContent, 'This plan spends the same Claude usage limit as the cards.', 'the listed sharedAccount shows after a reload');
  // The planner is in the subbar above the canvas, with the usage line first in the work area.
  assert.ok($(w, '.plan-studio > .subbar .inline-seat-bar'), 'the header shows the planner');
  assert.equal($(w, '.plan-studio > .subbar + .plan-canvas > .onboard-work > :first-child'), line(), 'the line is under the planner');
  await open(PLAN.id);
  assert.ok(!line(), 'a plan the list gives no sharedAccount shows no line');
  w.logReply = { events: [{ run: 2, kind: 'start', cli: 'claude', sharedAccount: true }], cursor: 3, more: false };
  await secondTurn(w);
  assert.ok(line(), 'a live start event with sharedAccount shows the line before the list is read again');
  await open(other.id);
  assert.ok(!line(), 'the live start event of one plan shows no line on another');
});

// Review E4 of issue 3194. Bug it catches: the start event of run 2, kept from the live read, overrode the plan list's
// sharedAccount of run 3 of the same plan (started since with `conveyor.sh plan step`, on an account of its own), so
// the line said run 3 spends the cards' usage limit.
test('a kept start event of an older run says nothing of a newer run of the same plan in the plan list', async () => {
  const w = await page();
  // The host as the Board reads it after the turn: run 2 (the turn sent here) started on the cards' account, and run
  // 3 started since, with no sharedAccount.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(w.planPosts.length ? [{ ...PLAN, planRev: 3, run: 3, sharedAccount: false }] : [PLAN]) });
  w.logReply = { events: [{ run: 2, kind: 'start', cli: 'claude', sharedAccount: true }, { run: 2, kind: 'text', text: 'Run two answer.' }], cursor: 2, more: false };
  await secondTurn(w);
  await settle(); await settle();
  assert.ok(w.logAsks.length);
  assert.ok(!$(w, '.plan-shared'), 'run 3 in the plan list, with no sharedAccount, shows no line');
});

// Bug it catches: Send choices that sends a pick again (each pick went to the engine when it was clicked, so a second
// `plan pick` adds a planRev for no change), or a turn that leaves out the choice the plan saved or the change typed
// to it. With one decision saved as d1 and B chosen, Send choices sends one turn and no pick.
test('Send choices sends the choices the plan saved as one planner turn, and no pick', async () => {
  const one = { ...PLAN, saved: { ...NONE, decision: true }, decisions: [{ ...DECISIONS[1], chosen: 'B' }], decisionNames: ['d1'] }, w = await page([one]);
  $(w, '#plan-stage-2').click();
  const f = $(w, '#plan-dec-custom');
  f.value = 'keep two tabs'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-send-choices').click();
  $(w, '#plan-confirm').click();
  await settle(); await settle(); await settle();
  assert.deepEqual(w.planPosts.map((p) => p.url), [`api/plans/${PLAN.id}/step`]);
  assert.equal(w.planPosts[0].body.rev, one.planRev);
  assert.match(w.planPosts[0].body.message, /D-02 \(Layout\): Option B, changed: keep two tabs/);
});

test('opening an idle plan aborts the old log, permits Apply and resumes without consuming a late reply', async () => {
  const running = { ...PLAN, state: 'running', run: 2 };
  const idle = { ...PLAN, id: 'fedcba987654', created: '2026-12-08T04:00:00Z', decisions: [DECISIONS[0]], decisionNames: ['d1'] };
  const w = await page([running, idle]), fetch = w.fetch;
  let signal, finish;
  w.fetch = (url, opt) => {
    if (!url.includes('/log?')) return fetch(url, opt);
    signal = opt.signal;
    return new Promise((resolve) => { finish = resolve; });
  };
  advance(w, 2000); await settle();
  w.fetch = fetch;
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${idle.id}`).click();
  assert.equal(signal.aborted, true);
  finish({ ok: true, json: async () => ({ events: [{ run: 2, kind: 'end', state: 'done' }], cursor: 9 }) });
  await settle();
  advance(w, 4000); await settle();
  assert.equal(w.logAsks.length, 1, 'no background log requests');
  const input = $(w, '#plan-dec-custom');
  input.value = 'Keep the compact layout';
  input.dispatchEvent(new w.Event('input', { bubbles: true }));
  $(w, '#plan-apply').click();
  assert.ok($(w, '#plan-confirm'), 'the idle plan can send a turn');
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${running.id}`).click();
  await settle();
  assert.deepEqual(w.logAsks, [w.logAsks[0], w.logAsks[0]], 'the aborted reply neither ended the run nor moved its cursor');
});

// Bug it catches: a running plan opened while the page followed another plan's run was never followed,
// as the page followed a live run only when it followed no log at all.
test('a running plan opened while another plan\'s run is followed has its own log read', async () => {
  const newer = { ...PLAN, state: 'running', run: 2 }, older = { ...PLAN, id: 'fedcba987654', state: 'running', run: 3, created: '2026-12-08T04:00:00Z' };
  const w = await page([newer, older]);
  assert.deepEqual(w.logAsks, [`api/plans/${PLAN.id}/log?repo=sample&cursor=0`], 'the newer plan is in view and followed');
  if ($(w, '#plan-back')) $(w, '#plan-back').click();
  $(w, `#plan-resume-${older.id}`).click(); await settle(); await settle();
  advance(w, 5000); await settle(); await settle();  // the page's own 2 s list read, while a plan runs
  assert.ok(w.logAsks.includes(`api/plans/${older.id}/log?repo=sample&cursor=0`), w.logAsks.join('\n'));
});

// Bug it catches: starting plan B while following running plan A left A in dr.ran without clearing it, so reopening
// plan A while both ran skipped reading A's log again.
test('reopening a running plan after Start plan replaced its log follows it again', async () => {
  const planA = { ...PLAN, id: '0123456789ab', state: 'running', run: 2 };
  const planB = { ...PLAN, id: 'fedcba987654', state: 'running', run: 1, created: '2026-12-08T06:00:00Z' };
  let plans = [planA];
  const w = await page([planA]);
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(plans) });
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (opt && url === 'api/plans') {
      w.planPosts.push({ url, body: JSON.parse(opt.body) });
      plans = [planB, planA];
      return Promise.resolve({ ok: true, status: 202, text: () => Promise.resolve(`{"plan":"${planB.id}","run":1,"runId":"${planB.id}.1"}`) });
    }
    return baseFetch(url, opt);
  };
  assert.deepEqual(w.logAsks, [`api/plans/${planA.id}/log?repo=sample&cursor=0`], 'plan A is followed first');
  $(w, '#plan-back').click();
  const brief = $(w, '#plan-brief');
  brief.value = 'Start plan B'; brief.dispatchEvent(new w.Event('input', { bubbles: true }));
  // Start plan B even though planA is running in the list (simulating start -> follow(B)).
  plans = [planA];
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve(plans.map((p) => (p.id === planA.id ? { ...p, live: undefined } : p))) });
  $(w, '#plan-start').click();
  await settle(); await settle(); await settle();
  assert.ok(w.logAsks.includes(`api/plans/${planB.id}/log?repo=sample&cursor=0`), `plan B log followed: ${w.logAsks.join(', ')}`);
  const before = w.logAsks.filter((u) => u.includes(planA.id)).length;
  // Reopen running plan A while both A and B are running.
  $(w, '#plan-back').click();
  $(w, `#plan-resume-${planA.id}`).click();
  await settle(); await settle();
  const after = w.logAsks.filter((u) => u.includes(planA.id)).length;
  assert.ok(after > before, `plan A log was not followed again after Start plan replaced it: ${w.logAsks.join(', ')}`);
});

// Bug it catches: one failed /log request called stop() and kept dr.ran[id] set, permanently stopping the stream for
// that run instead of retrying on LOG_MS and recovering on the next read.
test('one failed log read retries and recovers instead of stopping the stream', async () => {
  const running = { ...PLAN, state: 'running', run: 2 };
  const w = await page([]);
  let logCalls = 0;
  const baseFetch = w.fetch;
  w.fetch = (url, opt) => {
    if (!opt?.method && /^api\/plans\/[0-9a-f]{12}\/log\?/.test(url)) {
      logCalls += 1;
      if (logCalls === 1) return Promise.resolve({ ok: false, status: 502, json: () => Promise.reject(new Error('bad gateway')) });
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve({ cursor: 2, more: false, events: [{ run: 2, kind: 'start', sharedAccount: true }, { run: 2, kind: 'end', state: 'done' }] }) });
    }
    return baseFetch(url, opt);
  };
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([running]) });
  advance(w, 30000); await settle(); await settle();
  $(w, '.saved-card .btn-primary').click();
  await settle(); await settle();
  assert.equal(logCalls, 1, 'first log fetch failed');
  assert.match(barText(w), /could not read the planner's answer/);
  advance(w, 2000); await settle(); await settle();
  assert.equal(logCalls, 2, 'readLog retried after LOG_MS');
  assert.ok($(w, '.plan-shared'), 'recovered log read applied sharedAccount start event');
  assert.doesNotMatch(barText(w), /could not read the planner's answer/, 'transient error cleared after recovery');
});

test('a timed list read keeps the caret where it was in the brief', async () => {
  const w = await page([{ ...PLAN, state: 'running', run: 2 }]);
  $(w, '#plan-back').click();
  const id = '#plan-brief';
  const f = $(w, id);
  assert.ok(f, `${id} is on the page`);
  f.value = 'keep the queue'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  f.focus(); f.setSelectionRange(5, 8);
  advance(w, 5000); await settle(); await settle();  // unchanged 2 s list read keeps the field mounted
  const same = $(w, id);
  assert.equal(same, f, `${id}: unchanged timed read leaves the field mounted`);
  assert.equal(w.document.activeElement, same, id);
  assert.deepEqual([same.value, same.selectionStart, same.selectionEnd], ['keep the queue', 5, 8], id);
  // When a timed list read brings a real structural change, the redrawn field still keeps focus and caret.
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{ ...PLAN, state: 'running', run: 2, planRev: 2 }]) });
  advance(w, 2000); await settle(); await settle();
  const g = $(w, id);
  assert.notEqual(g, f, `${id}: structural list change drew the field again`);
  assert.equal(w.document.activeElement, g, id);
  assert.deepEqual([g.value, g.selectionStart, g.selectionEnd], ['keep the queue', 5, 8], id);
});

// Bug it catches: when a plan has an unreadable decision and every shown decision has a saved pick, the Send choices
// note still told the owner to "Pick every decision first" because el() passed only ready to sendChoicesHelp().
test('unreadable decision shows unreadable Send choices note after every shown decision is picked', async () => {
  const w = await page();
  $(w, '#plan-stage-2').click();
  $(w, '#plan-dec-next').click();
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([{
    ...PLAN, planRev: 2, decisions: [DECISIONS[0], { ...DECISIONS[1], chosen: 'A' }, null],
  }]) });
  $(w, '#plan-opt-A').click();
  await settle(); await settle();
  assert.match($(w, '.plan-decisions').textContent, /1 decision of the plan could not be read, so it is not shown\./);
  assert.equal($(w, '#plan-send-choices').disabled, true, 'Send choices stays disabled while a decision is unreadable');
  const note = $(w, '.plan-dec-send-note').textContent;
  assert.match(note, /Cannot send choices while 1 decision of the plan could not be read\./);
  assert.doesNotMatch(note, /Pick every decision first/i);
});

// Bug it catches (#3735): adding the Terminal tab accidentally weakened index.html's CSP with wasm-unsafe-eval
// or dropped Terminal from the start of #top-nav on the Plan view.
test('Plan view keeps index.html CSP without wasm-unsafe-eval and places Terminal before Live Floor', async () => {
  const w = await page([]);
  const csp = w.document.querySelector('meta[http-equiv="Content-Security-Policy"]')?.getAttribute('content') || '';
  assert.match(csp, /script-src 'self'(?:;|$)/);
  assert.match(csp, /frame-src 'self'/);
  assert.doesNotMatch(csp, /wasm-unsafe-eval/);
  const navIds = Array.from(w.document.querySelectorAll('#top-nav > .nav-btn'), (b) => b.id);
  assert.deepEqual(navIds.slice(0, 2), ['nav-terminal', 'nav-live']);
});

// Bug it catches (#3900): Full size button missing on visualHtml previews or leaking onto .mini fallbacks;
// clicking Full size firing a card pick; missing sandbox/CSP/theme/full CSS in modal srcdoc; Decision shortcuts
// firing while the modal is open; Close/Esc/backdrop failing to close or return focus to #plan-opt-zoom-A;
// or in-place patching dropping the updated button handler or disconnecting the iframe.
test('Full size preview button opens a sandboxed modal without picking, blocks shortcuts, returns focus, and survives polls', async () => {
  const htmlA = '<style>.box{color:red}</style><svg viewBox="0 0 20 20"><circle r="5"/></svg><button type="button">Fake</button>';
  const make = (overrides = {}, nameA = 'Files `v1`') => ({
    ...PLAN,
    decisions: [
      { id: 'D-01', title: 'Store', options: [{ id: 'A', name: nameA, visualHtml: htmlA }, { id: 'B', name: 'SQLite', visual: 'split' }] },
      DECISIONS[1],
    ],
    decisionNames: ['d1', 'd2'],
    ...overrides,
  });
  const w = await page([make()]);
  w.document.documentElement.dataset.theme = 'dark';
  $(w, '#plan-stage-2').click();

  const preA = $(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview');
  const preB = $(w, '#plan-opt-B').closest('.opt-card').querySelector('.opt-preview');
  const frameA = preA.querySelector('iframe');
  const zoomA = $(w, '#plan-opt-zoom-A');
  assert.ok(zoomA && !zoomA.disabled, 'visualHtml option renders enabled #plan-opt-zoom-A');
  assert.equal(zoomA.textContent, 'Full size');
  assert.equal(zoomA.getAttribute('aria-label'), 'View option A preview full size');
  assert.equal(zoomA.getAttribute('aria-haspopup'), 'dialog');
  assert.equal(preA.getAttribute('aria-hidden'), null, 'wrapper with interactive button is not aria-hidden');
  assert.equal(frameA.getAttribute('aria-hidden'), 'true', 'card iframe itself is aria-hidden');
  assert.equal(preB.getAttribute('aria-hidden'), 'true', '.mini fallback wrapper stays aria-hidden');
  assert.equal($(w, '#plan-opt-zoom-B'), null, '.mini fallback option has no Full size button');

  // Clicking Full size opens the modal without firing a pick POST.
  zoomA.click();
  const modal = $(w, '#plan-opt-preview-modal');
  assert.ok(modal, 'modal opens in overlay slot');
  assert.equal(modal.closest('#overlay-bg')?.hidden, false, 'modal lives in visible #overlay-bg');
  assert.equal(modal.getAttribute('role'), 'dialog');
  assert.equal(modal.getAttribute('aria-modal'), 'true');
  const heading = $(w, '#' + modal.getAttribute('aria-labelledby'));
  assert.equal(heading?.textContent, 'Option A: Files v1');
  assert.equal(heading?.querySelector('code')?.textContent, 'v1', 'modal heading renders backticks via text.fill');
  const mFrame = modal.querySelector('.sheet-body iframe');
  assert.equal(mFrame.getAttribute('sandbox'), '');
  assert.equal(mFrame.getAttribute('inert'), null, 'modal iframe allows scrolling');
  assert.ok(mFrame.srcdoc.endsWith(htmlA), 'modal preserves visualHtml verbatim');
  assert.ok(mFrame.srcdoc.startsWith(`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'">`));
  const parsed = new w.DOMParser().parseFromString(mFrame.srcdoc.slice(0, -htmlA.length), 'text/html');
  assert.equal(parsed.querySelector('meta[name="color-scheme"]')?.content, 'dark');
  assert.match(mFrame.srcdoc, /padding:16px/);
  assert.match(mFrame.srcdoc, /overflow:auto/);
  assert.match(mFrame.srcdoc, /body > svg \{ width:100%; height:auto \}/);
  assert.match(mFrame.srcdoc, /pointer-events:none/);
  assert.deepEqual([picks(w), pressed(w)], [[], []], 'opening modal does not pick Option A');

  // Decision shortcuts stay blocked while the modal is open.
  alt(w, 2);
  key(w, 'ArrowRight', w.document.body);
  await settle();
  assert.deepEqual(picks(w), [], 'Alt+2 blocked while preview modal is open');
  assert.equal($(w, '#plan-question').textContent, 'Store', 'ArrowRight blocked while preview modal is open');

  // Idle poll switches the plan into a running state, then a 2 s live poll updates option A's name while keeping
  // the card iframe and open modal mounted.
  const livePlan = make({ planRev: 2, state: 'running', run: 2, live: { kind: 'plan', run: 2, startedAt: '2026-12-08T05:01:00Z' } }, 'Files `v2`');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([livePlan]) });
  advance(w, 30000);
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe'), frameA, 'card iframe survives patch');
  assert.equal($(w, '#plan-opt-preview-modal'), modal, 'open modal survives poll');
  assert.equal($(w, '#plan-opt-zoom-A').disabled, false, 'Full size stays enabled while a run is in flight');
  assert.ok($(w, '#plan-preview-choose').disabled, 'a live run locks Choose in an already open preview');

  const livePlan2 = make({ planRev: 3, state: 'running', run: 2, live: { kind: 'plan', run: 2, startedAt: '2026-12-08T05:01:00Z', usd: 0.2 } }, 'Files `v3`');
  w.plansReply = () => ({ ok: true, status: 200, json: () => Promise.resolve([livePlan2]) });
  advance(w, 2000);
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-A').closest('.opt-card').querySelector('.opt-preview iframe'), frameA, 'card iframe survives 2 s live poll');
  assert.equal($(w, '#plan-opt-preview-modal'), modal, 'open modal survives 2 s live poll');
  assert.equal($(w, '#plan-opt-zoom-A').disabled, false, 'Full size stays enabled on 2 s live poll');

  // Close button closes modal and returns focus to live #plan-opt-zoom-A.
  modal.querySelector('.sheet-head button').click();
  await settle();
  assert.equal($(w, '#plan-opt-preview-modal'), null, 'Close removes modal');
  assert.equal(w.document.activeElement, $(w, '#plan-opt-zoom-A'), 'Close restores focus to Full size button');

  // Reopening uses the patched button handler with the updated option name; Esc closes and restores focus.
  $(w, '#plan-opt-zoom-A').click();
  assert.equal($(w, '#plan-opt-preview-heading').textContent, 'Option A: Files v3');
  key(w, 'Escape', w.document.body);
  await settle();
  assert.equal($(w, '#plan-opt-preview-modal'), null, 'Esc removes modal');
  assert.equal(w.document.activeElement, $(w, '#plan-opt-zoom-A'), 'Esc restores focus to Full size button');

  // Backdrop click on #overlay-bg closes modal and restores focus.
  $(w, '#plan-opt-zoom-A').click();
  assert.ok($(w, '#plan-opt-preview-modal'));
  $(w, '#overlay-bg').click();
  await settle();
  assert.equal($(w, '#plan-opt-preview-modal'), null, 'backdrop click removes modal');
  assert.equal(w.document.activeElement, $(w, '#plan-opt-zoom-A'), 'backdrop click restores focus to Full size button');
});

// Bug it catches (#3900): read-only lock() disabling .opt-zoom, or leaving #plan-opt-preview-modal open after workspace disconnect.
test('Full size preview works in read-only mode and closes when the workspace disconnects', async () => {
  const htmlA = '<div>Read-only mockup</div>';
  const plan = {
    ...PLAN,
    decisions: [{ id: 'D-01', title: 'Store', options: [{ id: 'A', name: 'Files', visualHtml: htmlA }, { id: 'B', name: 'SQLite' }] }],
    decisionNames: ['d1'],
  };
  const w = await page([plan]);
  w.plansReply = () => ({ ok: true, status: 200, headers: new w.Headers({ 'X-Plan-Access': 'read' }), json: () => Promise.resolve([plan]) });
  advance(w, 30000);
  await settle(); await settle();
  assert.equal($(w, '#plan-opt-A').disabled, true, 'read-only lock disables pick button');
  const zoomA = $(w, '#plan-opt-zoom-A');
  assert.equal(zoomA.disabled, false, 'read-only lock leaves Full size enabled');
  zoomA.click();
  assert.ok($(w, '#plan-opt-preview-modal'), 'Full size opens modal in read-only mode');
  assert.ok($(w, '#plan-preview-choose').disabled, 'read-only preview cannot save a pick');

  // Navigating away disconnects the Plan workspace, closing and removing the modal.
  $(w, '#nav-live').click();
  await settle();
  assert.equal($(w, '#plan-opt-preview-modal'), null, 'modal closes and clears when workspace disconnects');
  assert.equal($(w, '#overlay-bg').hidden, true, 'overlay backdrop hides after disconnect');
});
