// SPDX-License-Identifier: Apache-2.0
// The Board's line of how the judge sorted a finding (parts/app-text.js judgeSorted), run with app-facts.js (named)
// and a plain-data h: each part it draws is an object with its tag, class and text, so no page is needed.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (name) => readFileSync(new URL(`../../dashboard/parts/${name}`, import.meta.url), 'utf8');
const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
const app = { h: el, bind: (f) => f(), findingText: {} };
const ctx = { window: { DASH_APP: { core: (fn) => Object.assign(app, fn(app)) }, sessionStorage: { getItem: () => null, setItem() {} } } };
vm.runInNewContext(read('app-text.js'), ctx);
vm.runInNewContext(read('app-facts.js'), ctx);
const sorted = (up) => app.findingText.judgeSorted({ out: [null, 'F1'] }, null, new Map([['F1', up]]), 'https://github.com/o/r').kids[1];

// Bug it catches: a follow-up filed as a card (followupissues off: lib/fufile.sh records its card id) was drawn as a
// bare "issue" span, not as the Board names a card (named(), the card chip); an issue follow-up stays a link.
test('judgeSorted: a follow-up card is a card chip, a follow-up issue a link to it', () => {
  const card = sorted('c20261101T000000-x-1');
  assert.deepEqual([card.tag, card.cls, card.text], ['span', 'fact-id fact-card', 'c20261101T000000-x-1']);
  const issue = sorted(7);
  assert.deepEqual([issue.tag, issue.text, issue.href], ['a', '#7', 'https://github.com/o/r/issues/7']);
});
