// SPDX-License-Identifier: Apache-2.0
// node .claude/scripts/units-mockup.mjs <approved mockup.html>
// Compare fresh renders so a stale capture cannot hide changes to the tab controls.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { inert, load, snapshot } from './mockup-diff.mjs';
import { full, read } from './__tests__/dashboard-view.helpers.mjs';
import { fileURLToPath } from 'node:url';

const mock = inert(process.argv[2]);
const dir = mkdtempSync(join(tmpdir(), 'units-'));
const data = join(dir, 'snapshot.json');
const page = join(dir, 'page.html');
let dom;
try {
  const fixture = full();
  fixture.panels.machine.data.foremen[0].pluginBugs = 2;
  writeFileSync(data, JSON.stringify(fixture));
  dom = await load('.claude/dashboard/units.html', snapshot(data));
  let doc = dom.window.document;
  doc.querySelector('#dock-details').click();
  // Belt and Landed have no buttons. A blank view would otherwise match both.
  for (const [tab, content] of [['board', 'Build matrix'], ['belt', ' slots'], ['landed', 'Landed today'],
    ['actions', 'Controls'], ['needs', 'Needs you'], ['drawer', 'log: c4-3354.test']]) {
    if (tab === 'actions') {
      dom.window.close();
      const stored = fileURLToPath(new URL('./__tests__/units-actions.json', import.meta.url));
      dom = await load('.claude/dashboard/units.html', snapshot(stored), undefined, { 'actions.json': JSON.parse(read('actions.json')) });
      doc = dom.window.document;
    }
    const region = join(dir, tab + '.html');
    const section = mock.window.document.querySelector(`section[data-view="${tab}"]`);
    // The mockup's clickable pictures are divs with inline SVG. Compare their captions as zoom buttons.
    for (const shot of section.querySelectorAll('[data-shot]')) {
      shot.setAttribute('role', 'button');
      shot.querySelector('svg').remove();
    }
    writeFileSync(region, section.outerHTML);
    if (tab === 'drawer') [...doc.querySelectorAll('main a')].find(a => a.textContent === content).click();
    else doc.querySelector(`.tab[data-tab="${tab}"]`).click();
    const main = doc.querySelector(tab === 'drawer' ? 'dialog' : 'main');
    assert.ok(main.textContent.includes(content), `Missing ${tab} content`);
    writeFileSync(page, main.outerHTML);
    execFileSync(process.execPath, ['.claude/scripts/mockup-diff.mjs', '--inert', region, page], { stdio: 'inherit' });
  }
} finally {
  dom?.window.close();
  mock.window.close();
  rmSync(dir, { recursive: true, force: true });
}
