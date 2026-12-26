// SPDX-License-Identifier: Apache-2.0
// The Rules panel's row rules that use no page (parts/rules-rows.js), run as plain data: the Default effort option's
// words of a role, the head count of a card of rules and the 5-hour guard.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

let factory = null;
const c = vm.createContext({ DASH_APP: { part: (n, f) => { if (n === 'rules-rows') factory = f; } } });
c.window = c;
vm.runInContext(readFileSync(new URL('../../dashboard/parts/rules-rows.js', import.meta.url), 'utf8'), c);
const api = factory({ plural: (k, one, many) => `${k} ${k === 1 ? one : many}` });

test('5-hour choices read and change guard5h without sending the weekly guard command', () => {
  const choices = api.guard5hChoices({ guard: 98, guard5h: 73 });
  assert.equal(choices.find((o) => o.selected).label, '73%');
  assert.equal(choices.length, 101);
  for (const value of ['1', '80', '100', 'off']) {
    const { command } = choices.find((o) => o.value === value);
    assert.deepEqual(structuredClone(command), ['guard-5h', [value]]);
  }
  assert.equal(api.guard5hChoices({ guard: 98, guard5h: null }).find((o) => o.selected).label, 'Off');
});

// Bug it catches: with a default Claude builder seeded at medium, picking OpenCode showed "Default effort (medium)",
// though the host runs an OpenCode builder at default with no effort (seatnow(), seats.py), as it does any Antigravity seat.
test('effortDefault: the seeded effort only for a CLI the host runs at it', () => {
  const seed = { effortFrom: 'seed', effort: 'medium' };
  assert.equal(api.effortDefault(seed, 'builder', 'opencode'), 'Default effort');
  assert.equal(api.effortDefault(seed, 'reviewer', 'antigravity'), 'Default effort');
  assert.equal(api.effortDefault(seed, 'relnotes', 'antigravity'), 'Default effort', 'Release notes must not promise low on Antigravity');
  assert.equal(api.effortDefault({ effortFrom: 'control', effort: 'high' }, 'relnotes', 'claude'), 'Default effort (low)', 'a saved override must not hide the default');
  assert.equal(api.effortDefault(seed, 'builder', 'codex'), 'Default effort (medium)');
  assert.equal(api.effortDefault(seed, 'reviewer', 'opencode'), 'Default effort (medium)', 'an OpenCode reviewer takes the seeded effort');
  assert.equal(api.effortDefault(seed, 'heals-check-first', 'opencode'), 'Default effort', 'a Self-heals step on opencode has no seeded effort');
  assert.equal(api.effortDefault(seed, 'heals-fix-fixer', 'antigravity'), 'Default effort', 'a Self-heals step on antigravity has no seeded effort');
  assert.equal(api.effortDefault(seed, 'heals-check-first', 'codex'), 'Default effort (medium)', 'a Self-heals step on codex keeps the seeded effort');
  assert.equal(api.effortDefault({ effortFrom: 'control', effort: 'high' }, 'builder', 'claude'), 'Default effort');
});

// Bug it catches: a card's head that does not sum the rules of its sections shown, says "1 rules", or ends in a bare
// " · " with no project.
test('setCount: the rules and sections shown, and the project', () => {
  assert.equal(api.setCount([3, 1], 'o/r'), '4 rules · 2 sections · o/r');
  assert.equal(api.setCount([1], null), '1 rule · 1 section');
  assert.equal(api.setCount([], 'o/r'), '0 rules · 0 sections · o/r');
});

// Bug it catches: each section heading's rule count lived in a DOM query inside index() instead of a data-only rule.
test('setCounts: each section count and the card head count from shown flags', () => {
  const one = api.setCounts([{ shown: true, rows: [true, false, true] }, { shown: false, rows: [false] }, { shown: true, rows: [true] }], 'o/r');
  assert.deepEqual(structuredClone(one), { sections: ['2', '0', '1'], head: '3 rules · 2 sections · o/r' });
  const none = api.setCounts([{ shown: false, rows: [false, false] }], null);
  assert.deepEqual(structuredClone(none), { sections: ['0'], head: '0 rules · 0 sections' });
  assert.deepEqual(structuredClone(api.setCounts([], 'o/r')), { sections: [], head: '0 rules · 0 sections · o/r' });
});
