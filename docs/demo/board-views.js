// SPDX-License-Identifier: Apache-2.0
// The Board's views the demo films (capture-board.js), on Control Tower v2 (.claude/dashboard/index.html): each view's
// address, the page's ready state at that view, and the elements the beats act on. It imports no browser, so
// dashboard-view.ct2-demo.test.mjs checks each of them on v2's page in jsdom.
import fs from 'node:fs';

// The Board's own address rules (window.CT_SHELL of parts/ct-shell-rules.js), loaded as the page loads them: after
// panels/index.js, whose list gives the Benchmarks views.
const CT = (() => {
  const win = {};
  for (const f of ['panels/index.js', 'parts/ct-shell-rules.js']) {
    new Function('window', fs.readFileSync(new URL(`../../.claude/dashboard/${f}`, import.meta.url), 'utf8'))(win);
  }
  return win.CT_SHELL;
})();

// Each view: dest and view, the destination and its view (parts/ct-shell-rules.js DESTS and SUBS; view null for a
// destination with none); group, the Rules group the address picks (?group=, a SETS key of panels/rules.js), as the
// Rules view shows one group's rows at a time.
export const VIEWS = {
  live: { dest: 'live', view: 'active' },
  queue: { dest: 'queue', view: 'board' },
  rulesBelt: { dest: 'rules', view: 'rules', group: 'belt' },
  rulesQueue: { dest: 'rules', view: 'rules', group: 'queue' },
  tests: { dest: 'tests', view: 'explorer' },
  belt3d: { dest: 'belt3d', view: null },
};

function viewOf(key) {
  if (!Object.hasOwn(VIEWS, key)) throw new Error(`board-views: no view ${key} (one of ${Object.keys(VIEWS).join(', ')})`);
  return VIEWS[key];
}

// The address of view key on the Board served at base: the Board's own (CT_SHELL.addressOf), with the Rules group.
export function address(base, key) {
  const v = viewOf(key);
  const u = new URL(CT.addressOf(`${base}/index.html`, v.dest, v.view));
  if (v.group) u.searchParams.set('group', v.group);
  return u.toString();
}

// The page is ready at view key once v2's shell shows that destination and view (parts/ct-shell.js apply() marks the
// root) and the first data is drawn (#grid's aria-busy, parts/app-feed.js).
export function ready(key) {
  const v = viewOf(key);
  return `html[data-ct-dest="${v.dest}"][data-ct-sub="${v.view || ''}"] #grid[aria-busy="false"]`;
}

// The elements the beats act on, by name.
export const SEL = {
  belt: '#panel-belt',
  beltTitle: '#panel-belt .panel-title',
  beltRows: '#panel-belt .rows > li',
  retry: '#panel-needs [data-act="retry"]',
  capUp: '.rules-set[data-set="belt"] [data-act="cards at once-up"]',
  modelsGroup: '[data-act="rules-set-models"]',
  builderModel: '.rules-set[data-set="models"] [data-act="builder-model"]',
  builderSave: '.rules-set[data-set="models"] [data-act="builder-save"]',
  queueNav: '#nav-queue',
  heldCard: '.bcard[data-issue="45"]',
  ruleP2: '.rules-set[data-set="queue"] [data-act="rule-P2"]',
  ruleFollowups: '.rules-set[data-set="queue"] [data-act="rule-followups"]',
  belt3d: '#panel-belt3d',
};
// A test file's row on Tests › File Explorer (its name opens it), and sel in the row opened under it.
export const testRow = (file) => `tr.tests-row[data-file="${file}"] [data-act="open"]`;
export const testOpened = (file, sel) => `tr.tests-open[data-file="${file}"] ${sel}`;
