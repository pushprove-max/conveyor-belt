// SPDX-License-Identifier: Apache-2.0
// A Board refresh never moves the reader's place (#557): a draw that puts the focus back on the new copy of a control
// sets preventScroll, or a reader who clicked a control and then scrolled away was pulled back to it at each refresh.
// Read from the code of every file in .claude/dashboard, index.html's own parts (parts/ct-*.js) with them: jsdom lays
// nothing out, so no draw in it scrolls.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const VIEW = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', '..', 'dashboard');
// The focus calls a reader's own action makes (a click, a key, a form sent), by file and what is focused: these move
// the focus to where the reader acts, and may scroll it into view. Every other .focus( is a draw's and keeps the page.
const ACTION = {
  'account.js': ['code', 'code'],
  'app.js': ['p.grip', 'drag', '(tools.up.disabled ? tools.down : tools.up)', '(tools.down.disabled ? tools.up : tools.down)',
    'next', 'showAll', 'showAll', 'open', 'open', 'btn', 'row', 'close', 'back', 'f'],
  'login.js': ["byId(on ? 'login-code-input' : 'login-secret')", '(user.value ? secret : user)', 'secret', 'input', 'input', "byId('login-code-input')"],
  'panels/metrics.js': ['again'],
  // Health's tab bar: a click, an arrow key, Home or End on a tab (or Open Machine tuning) focuses the tab it picks;
  // on index.html, Open Machine tuning focuses the Machine Tuning view's button.
  'parts/health-tuning.js': ['again', 'b'],
  // A fact line's "N more" press: the focus on the first name it shows, scrolled into view if it wraps off the screen.
  'parts/app-facts.js': ['(to || list)'],
  // The card inspector's tab a click picks.
  'parts/belt-inspect.js': ['b'],
  // Your account: the code field as its dialog opens, a code or a user name refused when sent.
  'parts/ct-account.js': ['f', 'code', 'code', 'name'],
  // An overlay: the focus back on its opener as it closes, on its first control as it opens, and Tab held inside it.
  'parts/ct-overlays.js': ['s.opener', 'f', 'el', '(e.shiftKey ? last : first)', 'last', 'first'],
  // The dock's Close (back to the Needs you pill), and the view a click, Enter or an arrow picks on the ribbon.
  'parts/ct-shell.js': ["byId('pill-needs')", 'again'],
  // Open the Lanes view: Cards, the view's first control.
  'parts/rules-lanes.js': ['to'],
  // The many-issues preview drawn again by Remove or by File: the focus on its title or Cancel.
  'parts/tests-actions.js': ['now.querySelector(\'[data-act="many-title"], [data-act="bulk-cancel"]\')', 'again.querySelector(\'[data-act="many-title"], [data-act="bulk-cancel"]\')'],
  'panels/needs.js': ['acts[k].field'],
  // The setup box's Tab wrap (all[0], all[all.length - 1]) went with the box: #1887 draws the setup in the page.
  'panels/rules.js': ['again'],
  'panels/tests.js': ['items[(at + step + items.length) % items.length]'],
};

function files(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const p = path.join(dir, e.name);
    return e.isDirectory() ? files(p) : e.name.endsWith('.js') ? [p] : [];
  });
}

test('every .focus( a draw or refresh makes in .claude/dashboard sets preventScroll: true', () => {
  const left = Object.fromEntries(Object.entries(ACTION).map(([f, l]) => [f, [...l]]));
  const bad = [];
  let drawn = 0;
  for (const file of files(VIEW)) {
    const rel = path.relative(VIEW, file).split(path.sep).join('/'), src = fs.readFileSync(file, 'utf8');
    for (const m of src.matchAll(/\.focus\(/g)) {
      const line = src.slice(0, m.index).split('\n').length;
      if (/^\s*\{\s*preventScroll:\s*true\s*\}\s*\)/.test(src.slice(m.index + m[0].length))) { drawn += 1; continue; }
      const before = src.slice(0, m.index), mine = left[rel] || [], at = mine.findIndex((r) => before.endsWith(r));
      if (at >= 0) mine.splice(at, 1);
      else bad.push(`${rel}:${line}`);
    }
  }
  assert.deepEqual(bad, [], 'a focus a draw makes without { preventScroll: true }');
  assert.deepEqual(Object.entries(left).filter(([, l]) => l.length), [], 'each action focus listed is still in the code');
  assert.ok(drawn >= 11, `the draws' focus calls are found (${drawn})`);
});
