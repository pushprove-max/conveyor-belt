// SPDX-License-Identifier: Apache-2.0
// Customize's Open at start choice (issue 1787): whether a Claude Code session's start opens the Board. It is kept on
// the server (open.json, POST /open-at-start: dashboard-server-time.test.sh), so the page shows the server's value
// when it loads and posts a change there. Shared setup: dashboard-view.helpers.mjs.
import assert from 'node:assert/strict';
import { boot, settle, cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const radios = (w) => Array.from(w.document.querySelectorAll('#customize input[name="choice-open at start"]'), (r) => [r.value, r.checked]);

// Bugs it catches: a page that shows On whatever the server keeps (another browser's Off not shown), and a pick that
// stays in this browser, so board_open, which reads open.json, still opens the Board.
test('Open at start shows the value the server keeps and posts a pick to open-at-start', async () => {
  const w = boot({ serverOpen: { openAtStart: false } });
  await settle();
  w.document.getElementById('customize-open').click();
  assert.deepEqual(radios(w), [['on', false], ['off', true]], 'the kept Off is shown after the page reads open.json');
  const on = w.document.querySelector('#customize input[name="choice-open at start"][value="on"]');
  on.checked = true; on.dispatchEvent(new w.Event('change', { bubbles: true }));
  assert.deepEqual(w.posts, [{ url: 'open-at-start', body: { openAtStart: true } }], 'a pick of On is sent to the server');
  assert.deepEqual(w.openJson, { openAtStart: true });
});

// Bug it catches: a server with no open.json (none set yet) read as Off, so the default would stop the Board opening.
test('Open at start is On when the server keeps no choice', async () => {
  const w = boot();
  await settle();
  w.document.getElementById('customize-open').click();
  assert.deepEqual(radios(w), [['on', true], ['off', false]]);
  assert.deepEqual(w.posts, [], 'nothing is posted with no pick');
});
