// SPDX-License-Identifier: Apache-2.0
// The list of picked issues under a Board card's open Depends on… field through a refresh that keeps the field
// (parts/board-cards.js depForm, depPicked in parts/app-text.js, ctx.renew in parts/app-parts.js).
import assert from 'node:assert/strict';
import { v2 } from './dashboard-view.ct2-helpers.mjs';
import { panel, expand, deliver, next, full, clone, cases, P } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: a renamed open issue draws the picked list anew beside the field kept, and the new list listened to
// the field drawn with it, which the refresh threw away: what was typed after the refresh left the list as it was.
test('the picked list under an open Depends on… follows the field kept through a refresh', () => {
  const w = v2({ query: '?tab=overview&view=board' }), data = full(), iss = (issue, title) => ({ issue, title, url: `${P}/${issue}`, dependsOn: [] });
  data.panels.board.data.open = { count: 3, split: { queued: 3, you: 0, labelOrRule: 0, landed: 0, belt: 0 }, held: [],
    issues: [iss(20, 'Next up'), iss(21, 'Later'), iss(22, 'Last')] };
  expand(w, 'board');
  deliver(w, data);
  const card = () => panel(w, 'board').querySelector('.board-inspector[data-issue="20"]');
  const picked = () => Array.from(card().querySelectorAll('.dep-picked li'), (li) => li.textContent);
  card().querySelector('[data-act="depends"]').click();
  const f = card().querySelector('[data-act="dep-input"]');
  f.value = '21'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  const renamed = clone(data);
  renamed.panels.board.data.open.issues[1].title = 'Later, renamed';
  next(w, renamed);
  assert.ok(card().querySelector('[data-act="dep-input"]') === f, 'the refresh keeps the field');
  assert.deepEqual(picked(), ['#21 Later, renamed'], 'the list drawn anew shows the new title');
  f.value = '22'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(picked(), ['#22 Last'], 'the list follows what is typed after the refresh');
});

// Bug it catches: with the field empty, the list kept and the list drawn anew are both empty and drawn the same, so
// the refresh kept the old list, whose paint still held the old titles: #21 typed after the rename showed its old title.
test('the empty picked list under an open Depends on… paints the titles of the refresh', () => {
  const w = v2({ query: '?tab=overview&view=board' }), data = full(), iss = (issue, title) => ({ issue, title, url: `${P}/${issue}`, dependsOn: [] });
  data.panels.board.data.open = { count: 2, split: { queued: 2, you: 0, labelOrRule: 0, landed: 0, belt: 0 }, held: [],
    issues: [iss(20, 'Next up'), iss(21, 'Later')] };
  expand(w, 'board');
  deliver(w, data);
  const card = () => panel(w, 'board').querySelector('.board-inspector[data-issue="20"]');
  card().querySelector('[data-act="depends"]').click();
  const renamed = clone(data);
  renamed.panels.board.data.open.issues[1].title = 'Later, renamed';
  next(w, renamed);
  const f = card().querySelector('[data-act="dep-input"]');
  f.value = '21'; f.dispatchEvent(new w.Event('input', { bubbles: true }));
  assert.deepEqual(Array.from(card().querySelectorAll('.dep-picked li'), (li) => li.textContent), ['#21 Later, renamed'],
    'field empty at the refresh, #21 renamed, then 21 typed: the picked list');
});
