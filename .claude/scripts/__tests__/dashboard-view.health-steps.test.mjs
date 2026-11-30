// SPDX-License-Identifier: Apache-2.0
// A Health row gets a /control button in its Next step only when its data fixes the whole effect of the action
// (parts/health-steps.js): Dependency cycles, Usage limit and Weekly spend keep their steps as text.
// Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, panel, deliver, full, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
// A page with only Health: the other panels' scripts are paid for on each boot and never read here.
const page = () => boot({ list: ['health'] });
const dd = (w, label) => panel(w, 'health').querySelector(`dt[data-check="${label}"]`).nextElementSibling;

// Bug this guards: a Dependency cycles button sent `depends 60 remove 100101` for the cycle [60, 100101], though #60's
// line names #50 and only #50's follow-up #100101 waits on #60: the host refused and the cycle stayed. A cycle is a set
// of issues that reach each other through follow-ups too, so no cycle names the line to change: none gets a button,
// a cycle of two, of one (an issue that waits on itself) or of three alike.
test('Health: a dependency cycle has no button that names a Depends on: line, and the row says to change it on GitHub', () => {
  const w = page(), d = full();
  d.panels.health.data.records[0].cycles = [[60, 100101], [6], [50, 51, 52]];
  deliver(w, d);
  const next = dd(w, 'Dependency cycles').querySelector('.check-next');
  assert.equal(next.querySelector('button'), null);
  assert.match(next.textContent, /take one issue off another's Depends on: line on GitHub\.$/);
});

// Bug this guards: Usage limit and Weekly spend had a button that sent `cap <the cap read, less one> keep`. `cap` takes
// a new cap, not "one lower", so with Health showing a cap of 4 and the Rules tab in another window setting it to 2, a
// click sent `cap 3 keep` and raised it. Both rows keep the step as text, a cap above 1 read or not.
test('Health: Usage limit nearly used up and Weekly spend over pace send the owner to the Rules tab, with no cap button', () => {
  const w = page(), d = full(), hd = d.panels.health.data;
  hd.limit = { usedPct: null, billing: 'api', reading: 'missing', api: { limitUsd: 1000, spentUsd: 600, goalUsd: 430, underUsd: -170, paceSec: 1, timeLeftSec: 259200, complete: true } };
  hd.limits[0].pct = 95;
  hd.records[0].builderCap = 4;
  hd.records[0].steered = true;
  deliver(w, d);
  for (const row of ['Usage limit', 'Weekly spend']) {
    const next = dd(w, row).querySelector('.check-next');
    assert.equal(next.querySelector('button'), null, `${row} has no button`);
    assert.match(next.textContent, /lower cards at once on the Rules tab to slow it\.$/, `${row} says where to lower the cap`);
  }
});
