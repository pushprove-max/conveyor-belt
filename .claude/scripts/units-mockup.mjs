// SPDX-License-Identifier: Apache-2.0
// node .claude/scripts/units-mockup.mjs <approved mockup.html>
// Compare fresh renders so a stale capture cannot hide changes to the tab controls.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { inert, load, snapshot } from './mockup-diff.mjs';
import { full } from './__tests__/dashboard-view.helpers.mjs';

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
  const doc = dom.window.document;
  doc.querySelector('#dock-details').click();
  // Belt and Landed have no buttons. A blank view would otherwise match both.
  for (const [tab, content] of [['board', 'Build matrix'], ['belt', ' slots'], ['landed', 'Landed today']]) {
    const region = join(dir, tab + '.html');
    writeFileSync(region, mock.window.document.querySelector(`section[data-view="${tab}"]`).outerHTML);
    doc.querySelector(`.tab[data-tab="${tab}"]`).click();
    const main = doc.querySelector('main');
    assert.ok(main.textContent.includes(content), `Missing ${tab} content`);
    writeFileSync(page, main.outerHTML);
    execFileSync(process.execPath, ['.claude/scripts/mockup-diff.mjs', '--inert', region, page], { stdio: 'inherit' });
  }
} finally {
  dom?.window.close();
  mock.window.close();
  rmSync(dir, { recursive: true, force: true });
}
