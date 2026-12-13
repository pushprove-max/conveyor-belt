// SPDX-License-Identifier: Apache-2.0
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { read } from './dashboard-view.helpers.mjs';

test('/units?project=sample shows the shared Foreman and its workers instead of a links page', () => {
  const { JSDOM } = createRequire(import.meta.url)('jsdom');
  const w = new JSDOM(read('units.html'), { url: 'https://example.com/units?project=sample', runScripts: 'outside-only' }).window;
  try {
    const foremen = [
      { projects: ['other'], held: false },
      { projects: ['group', 'sample'], held: true, waiter: { state: 'listening' },
        watchers: [{ name: 'conveyor', state: 'up' }, { name: 'limit', state: 'down' }] },
    ];
    for (const script of w.document.scripts) {
      const file = new URL(script.src).pathname.slice(1);
      if (file === 'data.js') w.DASH = { panels: { machine: { data: { foremen } } } };
      else w.eval(read(file));
    }
    const page = w.document.body.textContent;
    assert.match(page, /Foreman of group, sample/);
    assert.doesNotMatch(page, /other/);
    assert.match(page, /Waiter · listening/);
    assert.match(page, /conveyor watcher · up/);
    assert.match(page, /limit watcher · down/);
  } finally {
    w.close();
  }
});
