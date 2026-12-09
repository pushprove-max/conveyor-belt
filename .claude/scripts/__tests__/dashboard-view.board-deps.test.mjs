// SPDX-License-Identifier: Apache-2.0
// A Board card's open Depends on… form through a refresh (parts/board-cards.js depForm, drawn in place by
// parts/board-rows.js and ctx.renew in parts/app-parts.js).
import assert from 'node:assert/strict';
import { v2 } from './dashboard-view.ct2-helpers.mjs';
import { panel, expand, deliver, next, full, clone, cases, P } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);

// Bug it catches: the form's list of the other open issues carries their titles, so a renamed issue changed the form
// and renew put the whole form in anew: a new field, with the caret moved to the end of the text being typed.
test('an open Depends on… keeps its field, text and caret when another open issue is renamed', () => {
  const w = v2({}), data = full(), iss = (issue, title) => ({ issue, title, url: `${P}/${issue}`, dependsOn: [] });
  data.panels.board.data.open = { count: 3, split: { queued: 3, you: 0, labelOrRule: 0, landed: 0, belt: 0 }, held: [],
    issues: [iss(20, 'Next up'), iss(21, 'Later'), iss(22, 'Last')] };
  expand(w, 'board');
  deliver(w, data);
  const card = () => panel(w, 'board').querySelector('.bcard[data-issue="20"]');
  card().querySelector('[data-act="depends"]').click();
  const f = card().querySelector('[data-act="dep-input"]');
  f.focus(); f.value = '21, 22'; f.dispatchEvent(new w.Event('input', { bubbles: true })); f.setSelectionRange(3, 3);
  const renamed = clone(data);
  renamed.panels.board.data.open.issues[1].title = 'Later, renamed';
  next(w, renamed);
  const g = card().querySelector('[data-act="dep-input"]');
  assert.ok(g === f, 'the field is the node it was');
  assert.equal(w.document.activeElement, g);
  assert.deepEqual([g.value, g.selectionStart], ['21, 22', 3], 'the text and the caret stay');
  assert.deepEqual(Array.from(card().querySelectorAll('datalist option'), (o) => o.label), ['#21 Later, renamed', '#22 Last'], 'the list shows the new title');
});
