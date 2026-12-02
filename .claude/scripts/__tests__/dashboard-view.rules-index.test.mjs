// SPDX-License-Identifier: Apache-2.0
// The Rules panel as indexed settings (#861): a search box and seven groups on the left, the group's rules on the right,
// each rule's choices one segmented control. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { boot, deliver, next, settle, full, act, rulesP, record, css, cssRule, cases, STORE, expand, iso, T0 } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const sent = async (w, fn) => { fn(); await settle(); return w.posts.splice(0).map((p) => p.body); };
const shown = (el) => !el.closest('[hidden]');
const shownRules = (w) => Array.from(rulesP(w).querySelectorAll('.rules-row'), (r) => r).filter(shown).map((r) => r.dataset.rule);
const shownSets = (w) => Array.from(rulesP(w).querySelectorAll('.rules-set')).filter(shown).map((s) => s.dataset.set);
const typeFind = (w, v) => { const f = act(rulesP(w), 'rules-find'); f.value = v; f.dispatchEvent(new w.Event('input')); };
// Bug (#1038): the Rules panel took two of three columns, beside a small panel, and a layout kept with it at that
// width kept it there; its group list and label columns then left a rule's help a word a line.
const spansAll = (w, cols, layout) => {
  assert.equal(w.document.getElementById('grid').dataset.cols, String(cols), layout);
  assert.equal(rulesP(w).style.gridColumn, `1 / span ${cols}`, layout);
  assert.deepEqual(Array.from(w.document.getElementById('size-rules').options, (o) => o.value), ['full'], `${layout}: no narrower width is offered`);
};

// Bugs: the index did not list the seven groups, or a group showed another group's rules, or the search missed a rule
// by its name or showed the groups with no match, so a rule could not be found or the pane stayed a long flat list.
// Bug (#2535): one group held 19 unrelated rows with no heading between them; each group's rows now sit under the
// headings of its parts, so a group that loses a heading or puts a row under another part fails here.
// Redesign B: the group Issue order is gone (the order is set in Held and queued issues, on Overview); this fails while
// the index still lists it.
// Bug: docs/board.md put "Last change here" at the top of the Rules panel and the save line under it, while the panel
// draws the save line first, so a user read the two lines in the wrong order. The page's Rules section must name its
// two top lines in the order they are drawn.
// The 1440 px default layout of #1038 (below) and the docs check read this same first draw, so they share its page.
test('Rules: at 3 grid columns the default layout spans every column; docs/board.md names the two top lines in drawn order; the index lists seven groups and no Issue order; Queue & intake shows only its rules, under its three part headings; "push" shows only the matching rules', () => {
  const w = boot({ tab: 'rules' });
  deliver(w, full());
  spansAll(w, 3, 'the default layout at 1440 px');
  const drawn = Array.from(rulesP(w).querySelector('.rules-top').children, (c) => c.textContent);
  const saves = drawn.findIndex((t) => t.startsWith('The Board saves a rule')), last = drawn.findIndex((t) => t.startsWith('Last change here'));
  assert.ok(saves >= 0 && last >= 0, drawn.join(' | '));
  const doc = readFileSync(new URL('../../../docs/board.md', import.meta.url), 'utf8');
  // The paragraph on the Rules panel, by its words: a paragraph on the setup comes above it.
  const top = doc.split(/^## Rules$/m)[1].split(/^## /m)[0].split(/\n\n/).find((p) => p.startsWith('The **Rules** panel')) || '';
  const dSaves = top.indexOf('when each change is saved'), dLast = top.indexOf('last change you made here');
  assert.ok(dSaves >= 0 && dLast >= 0, top);
  assert.equal(dSaves < dLast, saves < last, `the page: ${top}`);
  assert.deepEqual(Array.from(rulesP(w).querySelectorAll('.rules-index button'), (b) => [b.textContent, b.getAttribute('aria-pressed')]),
    [['Queue & intake', 'false'], ['Models & AI', 'true'], ['Belt & lanes', 'false'], ['Testing & checks', 'false'], ['Landing & push', 'false'],
      ['Spend & limits', 'false'], ['Automation & Foreman', 'false']]);
  assert.equal(rulesP(w).querySelector('[data-rule="held"], [data-rule="order"]'), null, 'no row Held issues or Pinned issues');
  assert.deepEqual(shownSets(w), ['models'], 'no search text: the group picked alone');
  // #2537: with no preset in force no rule differs from one, so Modified from preset has nothing to show.
  assert.deepEqual([act(rulesP(w), 'rules-modified').textContent, act(rulesP(w), 'rules-modified').disabled], ['Modified from preset (0)', true]);
  act(rulesP(w), 'rules-set-queue').click();
  assert.equal(act(rulesP(w), 'rules-set-queue').getAttribute('aria-pressed'), 'true');
  // Each part of the group: its heading and its rows, in the order drawn.
  assert.deepEqual(Array.from(rulesP(w).querySelectorAll('[data-set="queue"] .rules-group'), (g) => [g.querySelector('.rules-group-name').textContent,
    Array.from(g.querySelectorAll('.rules-row'), (r) => r.dataset.rule)]), [['Issue filtering', ['build', 'never', 'dep-guard', 'followupdepth']],
    ['Where new issues start', ['start', 'start-collaborator', 'start-outside', 'flakyheld']], ['Large issue splitting', ['split']]]);
  assert.deepEqual(shownRules(w), ['build', 'never', 'dep-guard', 'followupdepth', 'start', 'start-collaborator', 'start-outside', 'flakyheld', 'split']);
  typeFind(w, 'push');
  // #2537: the search reads a rule's help too, and the help of Cards at once (Belt & lanes) says "pushes".
  assert.deepEqual(shownSets(w), ['belt', 'landing'], 'a group with no match hides');
  assert.deepEqual(shownRules(w).filter((k) => !['push', 'push-check', 'pushbatch', 'land-as', 'pr-merge', 'visible'].includes(k)), ['cap'], shownRules(w).join());
  assert.ok(['push', 'push-check'].every((k) => shownRules(w).includes(k)), shownRules(w).join());
  assert.deepEqual(Array.from(rulesP(w).querySelectorAll('[data-rule="push"] .board-label, [data-rule="push-check"] .board-label'), (x) => x.textContent),
    ['Auto-push landed cards', 'Test before a push']);
  assert.equal(rulesP(w).querySelector('.rules-none').hidden, true);
  typeFind(w, 'Weekly');
  assert.deepEqual(shownRules(w), ['guard'], 'by its label, in any case');
  typeFind(w, 'nothing-like-this');
  assert.deepEqual(shownSets(w), []);
  assert.equal(rulesP(w).querySelector('.rules-none').textContent, 'No rule matches "nothing-like-this".');
  assert.equal(shown(rulesP(w).querySelector('.rules-none')), true);
});

// Bug (#2537): the search read only a rule's group, part heading, name and key, so a rule could not be found by the
// words under its name, by a choice it offers, or by a word such as budget or PR; and no filter showed only the rules
// that differ from the preset in force. Fails while the search misses any of these, or the filter shows another row.
test('Rules: a search finds a rule by its help, a choice or a keyword, across groups; Modified from preset shows only the rules changed since the preset', () => {
  const w = boot({ tab: 'rules' });
  const d = full(), r = d.panels.rules.data, SOLO = { id: 'solo', name: 'Solo', from: null, version: 1, what: 'One card at a time.', builtin: true, set: { cap: 1, rules: { teststep: 'solo' } } };
  r.control = { ...r.control, cap: 3, landAs: 'pr', rules: { ...r.control.rules, teststep: 'on', cardusd: 20, issueusd: 50, dayusd: 100 },
    preset: { id: 'solo', version: 1, at: iso(T0), set: SOLO.set, was: null } };
  r.presets = { file: 'presets.json', unread: null, presets: [SOLO], skipped: [], here: null };
  deliver(w, d);
  typeFind(w, "a release's full suite");
  assert.deepEqual(shownRules(w), ['suite'], 'by the words under its name');
  typeFind(w, 'in parallel');
  assert.deepEqual(shownRules(w), ['suite-mode'], 'by the name of a choice');
  typeFind(w, 'budget');
  assert.deepEqual(shownRules(w), ['guard', 'cardusd', 'issueusd', 'dayusd'], 'by its search words: guard says no budget in its name or help');
  // `PR` is in these rows' keys and in Approvals & publishing too, so it cannot show their search words work; `github`
  // is in their search words alone (data-find), and in the issue rows of Automation & Foreman by their own words.
  typeFind(w, 'github');
  assert.ok(['push', 'land-as', 'pr-merge', 'pushbatch'].every((k) => shownRules(w).includes(k)) && shownSets(w).length > 1, `github, across groups: ${shownRules(w)} in ${shownSets(w)}`);
  // Bug (review): a suggestion list's choice is its value, with no text, so the search missed it: with no kind picked,
  // Findings the Judge always accepts offers security only in its suggestion list.
  typeFind(w, 'security');
  assert.ok(shownRules(w).includes('judge-always'), `security: ${shownRules(w)}`);
  typeFind(w, '');
  const mod = act(rulesP(w), 'rules-modified');
  assert.deepEqual([mod.textContent, mod.disabled, mod.getAttribute('aria-pressed')], ['Modified from preset (2)', false, 'false']);
  mod.click();
  assert.deepEqual(shownRules(w), ['cap', 'teststep'], 'only the rows changed since Solo, in every group');
  assert.deepEqual([act(rulesP(w), 'rules-modified').getAttribute('aria-pressed'), rulesP(w).querySelectorAll('.rules-index [aria-pressed="true"]').length], ['true', 0]);
  typeFind(w, 'lands or pushes');
  assert.deepEqual(shownRules(w), ['cap'], 'with a search: the changed rows that match it');
  typeFind(w, 'lint');
  assert.equal(rulesP(w).querySelector('.rules-none').textContent, 'No rule that differs from the preset in force matches "lint".');
  act(rulesP(w), 'rules-set-landing').click();
  assert.deepEqual(shownSets(w), ['landing'], 'a group picked turns the filter off');
  assert.equal(act(rulesP(w), 'rules-modified').getAttribute('aria-pressed'), 'false');
  // Bug (review): with the filter on and no rule left that differs (as after Put back), turning it off left the button
  // on at zero, so it could open an empty filter again.
  act(rulesP(w), 'rules-modified').click();
  const same = full();
  same.panels.rules.data.control = { ...r.control, cap: 1, rules: { ...r.control.rules, teststep: 'solo' } };
  same.panels.rules.data.presets = r.presets;
  next(w, same);
  const zero = act(rulesP(w), 'rules-modified');
  assert.deepEqual([zero.textContent, zero.disabled, zero.getAttribute('aria-pressed')], ['Modified from preset (0)', false, 'true'], 'on, so it can be turned off');
  zero.click();
  assert.deepEqual([act(rulesP(w), 'rules-modified').disabled, act(rulesP(w), 'rules-modified').getAttribute('aria-pressed')], [true, 'false'], 'off at zero');
});

// Bug: the redraw dropped a rule, moved one out of every group, showed another value than the record's, or changed
// the call a rule sends. Each rule the old flat pane had: its group, the value it shows and the call it sends.
test('Rules: every rule of the old pane is in a group, with the same value and the same save call', async () => {
  const w = boot({ tab: 'rules' });
  const d = full(), c = d.panels.rules.data.control;
  Object.assign(c, { order: [21], landAs: null, prMerge: null, account: null, reviewAccount: null });
  Object.assign(c.rules, { push: false, visible: false, split: 'shadow', pick: 'off' });
  Object.assign(d.panels.rules.data, { accounts: ['first'], pushCheck: true, standing: [], cores: { reserved: [], slots: 16, unavailable: null } });
  w.reply = record({ order: [21], landAs: null, prMerge: null, rules: c.rules });
  deliver(w, d);
  const row = (k) => rulesP(w).querySelector(`.rules-set [data-rule="${k}"]`);
  const setOf = (k) => row(k) && row(k).closest('.rules-set').dataset.set;
  const pressed = (k) => Array.from(row(k).querySelectorAll('[aria-pressed="true"]'), (b) => b.dataset.act);
  const pick = (a, v) => () => { const s = act(rulesP(w), a); s.value = v; s.dispatchEvent(new w.Event(s.tagName === 'INPUT' ? 'input' : 'change')); };
  const click = (a) => () => act(rulesP(w), a).click();
  const check = async (k, set, value, shows, go, body) => assert.deepEqual([setOf(k), value, await sent(w, go)], [set, shows, body.map((b) => ({ ...b, repo: 'sample' }))], k);
  await check('builder', 'models', act(rulesP(w), 'builder-model').value, 'claude-opus-5-5',
    () => { pick('builder-effort', 'low')(); click('builder-save')(); }, [{ action: 'model', args: ['claude', 'claude-opus-5-5', 'low'] }]);
  await check('reviewer', 'models', act(rulesP(w), 'reviewer-cli').value, '',
    () => { pick('reviewer-cli', 'codex')(); pick('reviewer-model', 'gpt-6-astra')(); click('reviewer-save')(); }, [{ action: 'reviewer', args: ['codex', 'gpt-6-astra'] }]);
  await check('judge', 'models', pressed('judge'), ['judge-off'], click('judge-on'), [{ action: 'judge', args: ['on'] }]);
  await check('judge-always', 'models', row('judge-always').querySelector('[data-list="judge-kinds"]').textContent, 'always accepts no kind',
    () => { pick('judge-kind', 'security')(); click('judge-kind-add')(); }, [{ action: 'judge', args: ['always', 'security'] }]);
  await check('account', 'models', act(rulesP(w), 'account').value, '', pick('account', 'first'), [{ action: 'account', args: ['first'] }]);
  await check('review-account', 'models', act(rulesP(w), 'review-account').value, '', pick('review-account', 'first'), [{ action: 'review-account', args: ['first'] }]);
  await check('cap', 'belt', row('cap').querySelector('.board-value').textContent, '3', click('cards at once-up'), [{ action: 'cap', args: ['4'] }]);
  await check('guard', 'spend', pressed('guard'), ['guard-90'], click('guard-95'), [{ action: 'guard', args: ['95'] }]);
  await check('cores', 'belt', row('cores').querySelector('.rules-cores').textContent, 'None · 16 test slots', () => {}, []);
  await check('build', 'queue', pressed('build'), ['rule-P0', 'rule-P1', 'rule-P2', 'rule-P3', 'rule-followups'], click('rule-P0'), [{ action: 'rules', args: ['P0=off'] }]);
  await check('never', 'queue', row('never').querySelector('.chip').textContent, 'area:infra', click('area-on'), [{ action: 'rules', args: ['area:infra=on'] }]);
  await check('start', 'queue', pressed('start'), ['start-queue'], click('start-held'), [{ action: 'start', args: ['held'] }]);
  await check('dep-guard', 'queue', pressed('dep-guard'), ['dep-guard-on'], click('dep-guard-off'), [{ action: 'dep-guard', args: ['off'] }]);
  await check('split', 'queue', pressed('split'), ['split-shadow'], click('split-on'), [{ action: 'rules', args: ['split=on'] }]);
  await check('pick', 'models', pressed('pick'), ['pick-off'], click('pick-shadow'), [{ action: 'rules', args: ['pick=shadow'] }]);
  await check('push', 'landing', pressed('push'), ['push-off'], click('push-on'), [{ action: 'rules', args: ['push=on'] }]);
  await check('land-as', 'landing', pressed('land-as'), ['land-as-main'], click('land-as-pr'), [{ action: 'land-as', args: ['pr'] }]);
  await check('pr-merge', 'landing', pressed('pr-merge'), ['pr-merge-button'], click('pr-merge-idle'), [{ action: 'pr-merge', args: ['idle'] }]);
  await check('push-check', 'landing', pressed('push-check'), ['push-check-on'], click('push-check-off'), [{ action: 'push-check', args: ['off'] }]);
  await check('visible', 'landing', pressed('visible'), ['visible-off'], click('visible-on'), [{ action: 'rules', args: ['visible=on'] }]);
  // Bug (#2535): a row that no part of the seven groups names stays outside every group, under no heading.
  assert.deepEqual(Array.from(rulesP(w).querySelectorAll('.rules-row'), (r) => r.dataset.rule).filter((k) => !row(k) || !row(k).closest('.rules-group')), [],
    'each row drawn is in a part of a group');
  for (const k of ['asked-fix', 'review-followup', 'release-check', 'fixed-block', 'review-retry']) {
    await check(`standing-${k}`, 'automation', pressed(`standing-${k}`), [`standing-${k}-off`], click(`standing-${k}-on`), [{ action: 'standing', args: [k, 'on'] }]);
  }
});

// Bug it catches: Next up drew the ready cards with no GitHub issue in the snapshot's record order, so with B pinned by
// its id it showed A first, though testpick() takes B first.
test('Queue forecast: Next up shows a ready card pinned by its id before an older one not pinned', () => {
  const w = boot();
  const d = full(), a = 'c20261101T000000-sample-0', b = 'c20261101T000001-sample-0';
  d.panels.rules.data.cards = [a, b].map((card, i) => ({ card, title: `Card ${i}`, kind: 'Card', priority: null, created: '2026-11-01T00:00:00Z', held: false, waitsFor: [], rule: null }));
  d.panels.rules.data.control.order = [b];
  deliver(w, d);
  // Queue forecast starts closed and a closed panel is not drawn, so the case opens it, as the owner does.
  const rows = Array.from(expand(w, 'rules-produce').querySelectorAll('.rules-produce .rules-next[data-card]'), (x) => x.dataset.card);
  assert.deepEqual(rows, [b, a], `cards [${a}, ${b}] with order [${b}]: Next up's cards`);
});

// Bug it catches: Builds next listed a card the snapshot marks to wait for a release (release, conveyor/lib/snapshot.sh),
// which pick passes over and Queue leaves out: the forecast's ready rule did not check release.
test('Queue forecast: Builds next leaves out a card that waits for a release, as Queue does', () => {
  const w = boot();
  const d = full(), a = 'c20261101T000000-sample-0', b = 'c20261101T000001-sample-0';
  d.panels.rules.data.cards = [a, b].map((card, i) => ({ card, title: `Card ${i}`, kind: 'Card', priority: null, created: '2026-11-01T00:00:00Z', held: false, waitsFor: [], rule: null, ...(card === b ? { release: '1.2.0' } : {}) }));
  deliver(w, d);
  const rows = Array.from(expand(w, 'rules-produce').querySelectorAll('.rules-produce .rules-next[data-card]'), (x) => x.dataset.card);
  assert.deepEqual(rows, [a], `cards [${a}, ${b}] with ${b} waiting for release 1.2.0: Builds next's cards`);
});

// Bugs: an On/Off rule's state was not the pressed part of one control, or it waited for a Save; a seat's pick was sent
// before its Save, or the seat said its model again beside the selects that show it.
test('Rules: an On/Off rule is one control with its state pressed and saves at once; a seat saves only on its Save', async () => {
  const w = boot({ tab: 'rules' });
  const d = full();
  d.panels.rules.data.control.rules.push = false;
  w.reply = record({ rules: { ...d.panels.rules.data.control.rules, push: true } });
  deliver(w, d);
  const push = rulesP(w).querySelector('[data-rule="push"] .rules-seg');
  assert.equal(push.getAttribute('role'), 'group');
  assert.deepEqual(Array.from(push.querySelectorAll('button'), (b) => [b.textContent, b.getAttribute('aria-pressed')]), [['On', 'false'], ['Off', 'true']]);
  assert.deepEqual(await sent(w, () => act(push, 'push-on').click()), [{ action: 'rules', args: ['push=on'], repo: 'sample' }], 'sent at once');
  assert.equal(act(rulesP(w), 'push-on').getAttribute('aria-pressed'), 'true');
  const seat = rulesP(w).querySelector('[data-rule="builder"]'), inForce = () => rulesP(w).querySelector('[data-rule="builder"] .rules-in-force');
  assert.equal(shown(inForce()), false, 'saved: the selects alone show the model');
  const eff = act(seat, 'builder-effort');
  eff.value = 'low'; eff.dispatchEvent(new w.Event('change'));
  await settle();
  assert.deepEqual(w.posts, [], 'a pick sends nothing');
  assert.equal(shown(inForce()), true, 'unsaved: what is in force is said');
  assert.equal(inForce().textContent, 'In force: claude claude-opus-5-5 · high');
  w.reply = record({ model: { cli: 'claude', model: 'claude-opus-5-5', effort: 'low' } });
  assert.deepEqual(await sent(w, () => act(rulesP(w), 'builder-save').click()), [{ action: 'model', args: ['claude', 'claude-opus-5-5', 'low'], repo: 'sample' }]);
});

// Bug: the segmented control hides what overflows it, so the focus outline, drawn 2px outside each part, was cut
// at its top and bottom. A stylesheet test: jsdom draws no layout, so the rule values are what can be checked.
// An outline is drawn from outline-offset outward by its width, so it stays inside the part when offset + width <= 0.
test('Rules: a part of a segmented control draws its focus outline inside the control', () => {
  const rule = cssRule;
  assert.equal(rule('.rules-seg').overflow, 'hidden', '.rules-seg clips what overflows it');
  const width = parseFloat(rule(':focus-visible').outline), offset = parseFloat(rule('.rules-seg > .rules-tog:focus-visible')['outline-offset']);
  assert.ok(Number.isFinite(width) && Number.isFinite(offset), `focus outline width ${width}, part offset ${offset}`);
  assert.ok(offset + width <= 0, `a ${width}px outline at offset ${offset}px reaches ${offset + width}px outside the part, where .rules-seg cuts it`);
});

// Bug: the inset outline of the pressed part was in --focus, the same color as its --accent fill in each theme, so
// the focus on it could not be seen. A stylesheet test (jsdom draws no layout): the pressed part's outline is
// --on-accent, and no theme makes --on-accent the --accent color.
test('Rules: the pressed part of a segmented control draws its focus outline in a color apart from its fill', () => {
  assert.match(css, /\.rules-seg > \.rules-tog\[aria-pressed="true"\]:focus-visible \{ outline-color: var\(--on-accent\); \}/);
  const themes = Array.from(css.matchAll(/--accent: (#[0-9a-f]+); --on-accent: (#[0-9a-f]+);/gi));
  assert.ok(themes.length >= 2, 'the themes are read');
  for (const [, accent, on] of themes) assert.notEqual(on.toLowerCase(), accent.toLowerCase());
});

// Bug: a Build issues part armed for its second click is pressed and has board-danger, so its fill is --bad-bg, but
// its outline stayed --on-accent: #ffffff on #fde6e4 in the light theme, near unseen. A stylesheet test (jsdom draws no
// layout): the armed part's outline is --bad, set after the pressed rule of the same weight so it wins, and --bad
// stands 3:1 apart from --bad-bg in each theme.
test('Rules: an armed part of a segmented control draws its focus outline in a color apart from its fill', () => {
  const armed = css.indexOf('.rules-seg > .rules-tog.board-danger:focus-visible { outline-color: var(--bad); }');
  assert.ok(armed > css.indexOf('.rules-seg > .rules-tog[aria-pressed="true"]:focus-visible {'), 'the armed rule comes after the pressed one');
  const lum = (hex) => { const c = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255).map((v) => (v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4));
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]; };
  const themes = Array.from(css.matchAll(/--bad: (#[0-9a-f]{6}); --bad-bg: (#[0-9a-f]{6});/gi));
  assert.ok(themes.length >= 2, 'the themes are read');
  for (const [, bad, bg] of themes) {
    const [hi, lo] = [lum(bad), lum(bg)].sort((x, y) => y - x);
    assert.ok((hi + 0.05) / (lo + 0.05) >= 3, `--bad ${bad} on --bad-bg ${bg}`);
  }
});

// Bug (#1038), the other widths and layouts (the 1440 px default layout is checked in the first case): one case a
// width and layout, so each Board fixture runs in its own case.
const keptWide = JSON.stringify({ tabs: { rules: { order: ['rules', 'rules-presets'], sizes: { rules: 'wide', 'rules-presets': 'small' }, lengths: {}, collapsed: [], hidden: [] } } });
for (const [width, cols, layout, store] of [[1440, 3, 'a kept narrower width', { [STORE]: keptWide }], [900, 2, 'the default layout', {}],
  [900, 2, 'a kept narrower width', { [STORE]: keptWide }]]) {
  test(`Rules: at ${cols} grid columns the Rules panel spans every column, with ${layout}`, () => {
    const w = boot({ tab: 'rules', width, store });
    deliver(w, full());
    spansAll(w, cols, `${layout} at ${width} px`);
  });
}
