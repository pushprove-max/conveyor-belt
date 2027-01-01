// SPDX-License-Identifier: Apache-2.0
// The Board's tracker words (parts/rules-tracker-pack.js, window.DASH_TRACKER) for the logic tests of the parts that
// call them, with the issue label of parts/app-text.js that they use. records: the health data's, {repo, trackerType} each.
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

export function trackerWords(records = []) {
  const text = { bind: (f) => f() };
  const window = { sessionStorage: { getItem: () => null, setItem() {} },
    DASH_APP: { text, part: () => {}, core: (fn) => Object.assign(text, fn(text)), partData: () => ({ records }) } };
  for (const f of ['app-text.js', 'local-issues.js', 'rules-tracker-pack.js']) {
    vm.runInNewContext(readFileSync(new URL(`../../dashboard/parts/${f}`, import.meta.url), 'utf8'), { window });
  }
  return window.DASH_TRACKER;
}
