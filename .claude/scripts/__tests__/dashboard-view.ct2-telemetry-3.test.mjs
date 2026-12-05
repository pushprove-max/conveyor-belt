// SPDX-License-Identifier: Apache-2.0
// Telemetry's Machine Tuning view on Control Tower v2 (index.html) in jsdom (#2122, parts/health-tuning.js): the settings
// of a machine that slow down tools, hooks and tests, read from the page server (GET tuning) when the owner opens the
// view, each with Found, Benefit and Risk, and a prompt for a coding agent of the items checked. The view ribbon is the
// tab bar (dashboard-view.ct2-telemetry.test.mjs). Shared setup: dashboard-view.helpers.mjs and
// dashboard-view.ct2-helpers.mjs (index.html's page).
import assert from 'node:assert/strict';
import { panel, deliver, next, full, settle, cases, T0 } from './dashboard-view.helpers.mjs';
import { v2, $ } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const item = (id, title, on, more = {}) => ({ id, group: 'linux', category: 'cpu', title, severity: 'medium', metric: `${id} metric`,
  found: `${title} found.`, benefit: `${title} benefit.`, risk: `${title} risk.`, riskHigh: false, badges: [], defaultChecked: on,
  promptStep: `Run \`fix ${id}\`.`, ...more });
const TUNING = { target: 'host', localAvailable: false, host: 'devbox', os: 'linux', summary: '3 changes can make this machine faster. 1 checks found nothing to change.',
  scannedMs: 900, command: "CONVEYOR_MAIN='/srv/main' bash '/srv/main/conveyor/conveyor.sh' tuning --json", items: [item('governor', 'CPU governor not set to performance', true, { badges: ['needs sudo'] }),
    item('bashrc', 'Interactive bash starts slowly', true),
    item('mitigations', 'CPU mitigations are on', false, { badges: ['needs sudo', 'reboot', 'security'], riskHigh: true })],
  fine: [{ id: 'swap', group: 'linux', title: 'Swappiness', metric: '10' }] };
const reply = (body) => ({ ok: true, status: 200, json: () => Promise.resolve(body) });
// The page at Telemetry's Health Status view; replies are the server's answers to GET tuning by address.
function page(replies) {
  const w = v2({ query: '?tab=overview&view=health' });
  w.tuningReplies = replies;
  deliver(w, full());
  return w;
}
const el = (w) => panel(w, 'health');
// The view ribbon's buttons stand for the Health panel's tab bar: status is Health Status, tuning is Machine Tuning.
const tab = (w, id) => $(w, `#sub-${id === 'status' ? 'health' : id}`);
const tuningAsks = (w) => w.tuningAsks || [];
const rowOf = (w, id) => el(w).querySelector(`.tuning-item input[data-id="${id}"]`).closest('.tuning-item');
const said = (li) => Object.fromEntries(Array.from(li.querySelectorAll('.tuning-said > dt')).map((dt) => [dt.textContent, dt.nextElementSibling.textContent]));
const settled = async () => { await settle(); await settle(); await settle(); };
const opened = async (w) => { tab(w, 'tuning').click(); await settled(); };
const copyButton = (w) => el(w).querySelector('.tuning .output-copy');
const preview = (w) => Array.from(el(w).querySelectorAll('.tuning-preview .text-row')).map((x) => x.textContent).join('\n');
const SKIP = 'Do not apply (the user did not pick these):'; // the prompt's heading of the items left unchecked
const check = (w, id, on) => { const b = rowOf(w, id).querySelector('input'); b.checked = on; b.dispatchEvent(new w.Event('change')); };
const again = async (w) => { Array.from(el(w).querySelectorAll('.tuning-head button.btn')).find((b) => b.textContent === 'Check again').click(); await settled(); };

// Bugs: the panel had no Machine tuning view; a view that read the machine with each 60-second feed draw would run the
// scan again and again; a feed draw that put the panel back on Status, or dropped what the owner checked, lost their work.
test('v2 Machine Tuning: the view reads GET tuning only when opened or on Check again, and keeps the view and checks through feed redraws', async () => {
  const w = page({ tuning: reply(TUNING) });
  assert.equal(tab(w, 'status').getAttribute('aria-selected'), 'true', 'Health Status is the view open at first');
  assert.ok(el(w).querySelector('dl.checks, details.checks-fine') && el(w).querySelector('details.work-now'), 'Health Status keeps the checks and Work now');
  assert.deepEqual(tuningAsks(w), [], 'nothing is read before the owner opens the view');
  await opened(w);
  assert.deepEqual(tuningAsks(w), ['tuning'], 'opening the view reads GET tuning once');
  assert.equal(tab(w, 'tuning').getAttribute('aria-selected'), 'true');
  assert.equal(el(w).querySelector('details.work-now'), null, 'the Health Status parts are not under Machine Tuning');
  check(w, 'mitigations', true);
  check(w, 'bashrc', false);
  const moved = full();
  moved.panels.health.data.host.error = 'ssh: connection timed out';
  next(w, moved); // the live feed draws the panel again
  await settled();
  assert.equal(tab(w, 'tuning').getAttribute('aria-selected'), 'true', 'a feed redraw keeps Machine Tuning open');
  assert.deepEqual(tuningAsks(w), ['tuning'], 'a feed redraw does not read the machine again');
  assert.equal(rowOf(w, 'mitigations').querySelector('input').checked, true, 'a feed redraw keeps an opt-in item the owner checked');
  assert.equal(rowOf(w, 'bashrc').querySelector('input').checked, false, 'a feed redraw keeps a ready item the owner cleared');
  await again(w);
  assert.deepEqual(tuningAsks(w), ['tuning', 'tuning'], 'Check again reads the machine again');
  assert.equal(rowOf(w, 'mitigations').querySelector('input').checked, true, 'Check again keeps what the owner checked');
  tab(w, 'status').click();
  await settled();
  assert.ok(el(w).querySelector('details.work-now'), 'Health Status shows its parts again');
});

// Bug: the owner's check was kept by id alone, so a new reading of an opt-in item with the same id and other steps (a
// services item that now names CUPS too) went to the agent under Apply with no new check. Bug: the dropped check stayed
// in the selection map, so a third reading with the old steps again (CUPS stopped) put it back under Apply unchecked by
// the owner.
test('v2 Machine Tuning: Check again clears the owner check of an item whose steps changed, and a later reading with the old steps does not bring it back', async () => {
  const w = page({ tuning: reply(TUNING) });
  await opened(w);
  check(w, 'mitigations', true);
  const reread = async (body) => { w.tuningReplies = { tuning: reply(body) }; await again(w); };
  const items = TUNING.items.map((it) => (it.id === 'mitigations' ? { ...it, promptStep: 'Run `fix mitigations` and `fix cups`.' } : it));
  await reread({ ...TUNING, items });
  assert.equal(rowOf(w, 'mitigations').querySelector('input').checked, false, 'a changed opt-in item is unchecked again');
  assert.ok(preview(w).split(SKIP)[1].includes('CPU mitigations are on (mitigations)'), `the changed item is do-not-apply: ${preview(w)}`);
  await reread(TUNING);
  assert.equal(rowOf(w, 'mitigations').querySelector('input').checked, false, 'the old steps again do not restore the dropped check');
  assert.ok(preview(w).split(SKIP)[1].includes('CPU mitigations are on (mitigations)'), `the item stays do-not-apply: ${preview(w)}`);
});

// Bugs: an item with no Benefit or Risk let the owner pick a change blind; an opt-in trade-off (one that turns off a
// security feature) checked by default would go to the agent with no choice made; with a build machine, the Board's own
// machine could not be read.
test('v2 Machine Tuning: each row shows Found, Benefit, Risk and badges, opt-in rows start unchecked, and This machine reads ?target=local', async () => {
  const local = { ...TUNING, target: 'local', localAvailable: true, host: 'this machine', items: [item('nodecache', 'Node compile cache off', true)] };
  const w = page({ tuning: reply({ ...TUNING, localAvailable: true }), 'tuning?target=local': reply(local) });
  await opened(w);
  const gov = rowOf(w, 'governor');
  assert.deepEqual(said(gov), { Found: 'CPU governor not set to performance found.', Benefit: 'CPU governor not set to performance benefit.', Risk: 'CPU governor not set to performance risk.' });
  assert.deepEqual(Array.from(rowOf(w, 'mitigations').querySelectorAll('.chip')).map((c) => c.textContent), ['needs sudo', 'reboot', 'security']);
  assert.equal(gov.querySelector('input').checked, true, 'a Ready to fix item starts checked');
  assert.equal(rowOf(w, 'mitigations').querySelector('input').checked, false, 'an Opt-in item starts unchecked');
  const titles = Array.from(el(w).querySelectorAll('.tuning .group-title')).map((x) => x.textContent);
  assert.deepEqual(titles, ['Ready to fix', 'Opt-in']);
  assert.ok(rowOf(w, 'mitigations').closest('ul').previousElementSibling.textContent.includes('trade-off'), 'Opt-in sits under its own title and note');
  assert.equal(el(w).querySelector('.tuning details.checks-fine > summary').textContent, '1 check fine');
  assert.ok(Array.from(el(w).querySelectorAll('.tuning .chip')).some((c) => c.textContent === 'Mechanical · $0'));
  const target = (id) => el(w).querySelector(`.metrics-tabs[aria-label="Machine"] .metrics-tab[data-tab="${id}"]`);
  assert.ok(target('host') && target('local'), 'with localAvailable, the Build machine and This machine tabs show');
  target('local').click();
  await settled();
  assert.deepEqual(tuningAsks(w), ['tuning', 'tuning?target=local'], 'This machine reads GET tuning?target=local');
  assert.ok(rowOf(w, 'nodecache') && !el(w).querySelector('.tuning-item input[data-id="governor"]'), 'This machine shows its own reading');
  target('host').click();
  await settled();
  assert.deepEqual(tuningAsks(w), ['tuning', 'tuning?target=local'], 'going back to Build machine shows its reading, not read again');
});

// Bug: with no build machine named (localAvailable false), a This machine tab would read the same machine twice.
test('v2 Machine Tuning: with localAvailable false there is no target switcher', async () => {
  const w = page({ tuning: reply(TUNING) });
  await opened(w);
  assert.equal(el(w).querySelector('.metrics-tabs[aria-label="Machine"]'), null);
});

// Bug: a build machine that gave no reading hid This machine, which the server reads apart from it.
test('v2 Machine Tuning: a failed build machine read still offers This machine', async () => {
  const local = { ...TUNING, target: 'local', localAvailable: true, host: 'this machine' };
  const w = page({ tuning: { ok: false, status: 502, text: () => Promise.resolve('dashboard: devbox gave no tuning reading') }, 'tuning?target=local': reply(local) });
  await opened(w);
  const target = el(w).querySelector('.metrics-tabs[aria-label="Machine"] .metrics-tab[data-tab="local"]');
  assert.ok(target, 'This machine shows when the build machine gave no reading');
  target.click();
  await settled();
  assert.deepEqual(tuningAsks(w), ['tuning', 'tuning?target=local']);
  assert.ok(rowOf(w, 'governor'), 'This machine shows its reading');
});

// Bug it catches: the prompt asked only for a report after the changes: no Improved, Unchanged or Reverted verdict for
// each change, no undo of a change that made a reading worse, and no rule to leave the active card worktrees and the
// running test slots alone; a reading only before and after the whole batch, not after each item.
test('v2 Machine Tuning: the agent prompt asks for a verdict of each change, undoes one that made a reading worse, and keeps card worktrees and test slots', async () => {
  const w = page({ tuning: reply(TUNING) });
  await opened(w);
  const text = preview(w);
  assert.match(text, /Never stop, restart or remove an active Conveyor card worktree or a running test slot\./, text);
  assert.match(text, /- If a change makes a measured value worse, undo it at once\./, text);
  assert.match(text, /give the user its verdict: Improved, Unchanged or Reverted/, text);
  // Bug: the prompt read once before the batch and once after it, so a worse value from one item that a later item
  // put back was never seen and never undone. It must read after each item and undo that item before the next one.
  assert.match(text, /Apply the items one at a time, in order\. After each item: run .+? again and compare it with the last reading\. If a measured value got worse, undo that item at once, before the next item\b/, text);
  // Bug: after an undo the prompt kept the rejected reading as the last reading (an item that took 40 ms to 70 ms and
  // was undone left 70 ms to compare with), so a next item that took the restored 40 ms to 55 ms looked better and
  // was kept. The reading from before the undone item stays the one the next item is compared with.
  assert.match(text, /undo that item at once, before the next item, and keep the last reading from before that item as the last reading for the next item\. Otherwise the new reading is the last reading for the next item\./, text);
  assert.doesNotMatch(text, /The new reading is then the last reading/, text);
  assert.doesNotMatch(text, /After the changes:/, text);
});

// Bug it catches: a scan with no item to fix returned before Copy agent prompt and Preview prompt, so neither showed.
test('v2 Machine Tuning: a scan with no item to fix shows Copy agent prompt turned off and Preview prompt folded', async () => {
  const w = page({ tuning: reply({ ...TUNING, items: [] }) });
  await opened(w);
  assert.ok(copyButton(w), 'Copy agent prompt shows at zero items');
  assert.equal(copyButton(w).textContent, 'Copy agent prompt (0 selected)');
  assert.equal(copyButton(w).disabled, true, 'nothing to copy');
  const pre = el(w).querySelector('.tuning-preview');
  assert.equal(pre.querySelector('summary').textContent, 'Preview prompt');
  assert.equal(pre.open, false, 'the prompt is folded');
  assert.match(preview(w), /Apply:\n- None\.\n/, 'the prompt applies nothing');
});

// Bugs: a prompt that held every item, checked or not, would make the agent apply a trade-off the owner refused; one
// with no backup or service rule could leave a broken file or restart Conveyor under a running card; an opt-in item
// that the prompt left out could be applied by an agent that read the machine on its own.
test('v2 Machine Tuning: Copy agent prompt and Preview prompt hold only the checked items, the safety rules, and the unchecked items as do-not-apply', async () => {
  const w = page({ tuning: reply(TUNING) });
  const copied = [];
  Object.defineProperty(w.navigator, 'clipboard', { value: { writeText: (t) => { copied.push(t); return Promise.resolve(); } } });
  await opened(w);
  assert.equal(copyButton(w).textContent, 'Copy agent prompt (2 selected)');
  copyButton(w).click();
  await settled();
  const text = copied.at(-1), [apply, skip] = text.split(SKIP);
  assert.match(apply, /CPU governor not set to performance \(governor\)/);
  assert.match(apply, /Steps: Run `fix governor`\./);
  assert.ok(!apply.includes('CPU mitigations are on'), `an unchecked opt-in item is not under Apply: ${apply}`);
  assert.match(skip, /- CPU mitigations are on \(mitigations\)/, 'the unchecked opt-in item is listed as do-not-apply');
  assert.match(text, /backup copy/, 'the prompt says to back up each file');
  assert.match(text, /atomically/);
  assert.match(text, /Never restart or stop conveyor-machine\.service while Conveyor runs cards/);
  // Bug: the scan with no CONVEYOR_MAIN read the engine checkout, not the one the reading named.
  const run = "`CONVEYOR_MAIN='/srv/main' bash '/srv/main/conveyor/conveyor.sh' tuning --json`";
  assert.ok(text.includes(`run ${run} on the build machine (devbox) and keep its output as the reading before`), text);
  assert.ok(text.includes(`After each item: run ${run} again`), text);
  check(w, 'mitigations', true);
  check(w, 'governor', false);
  assert.equal(copyButton(w).textContent, 'Copy agent prompt (2 selected)');
  // Bug: Copy kept the first draw's prompt, or Preview kept a cleared item under Apply as well.
  copyButton(w).click();
  await settled();
  for (const [what, got] of [['Copy', copied.at(-1)], ['Preview', preview(w)]]) {
    const [on, off] = got.split(SKIP);
    assert.ok(on.includes('CPU mitigations are on (mitigations)') && !off.includes('(mitigations)'), `${what} follows a new check: ${got}`);
    assert.ok(off.includes('CPU governor not set to performance (governor)') && !on.includes('(governor)'), `${what} lists an item cleared only as do-not-apply: ${got}`);
  }
  // Bug: after a feed redraw kept the shown button, its note was a detached one and never said Copied. The Health data
  // must differ from what page() delivered (full(), dated T0): the feed skips the redraw of a panel whose part has not
  // changed (drawnFrom in parts/app-feed.js), and the Copied check then holds with no feed redraw.
  const button = copyButton(w), renders = Number(el(w).dataset.renders);
  next(w, full(T0 + 60000));
  await settled();
  assert.ok(Number(el(w).dataset.renders) > renders, `the feed drew the Health panel again (renders ${renders} -> ${el(w).dataset.renders})`);
  assert.equal(copyButton(w), button, 'the feed redraw kept the shown Copy button');
  el(w).querySelector('.tuning .output-note').textContent = '';
  copyButton(w).click();
  await settled();
  assert.equal(el(w).querySelector('.tuning .output-note').textContent, 'Copied.', 'Copy says Copied after a feed redraw');
  const shown = preview(w);
  assert.ok(!shown.includes('`'), 'Preview shows code as code spans, not backticks');
  const act = (label) => Array.from(el(w).querySelectorAll('.tuning-acts button')).find((b) => b.textContent === label).click();
  act('Clear');
  assert.equal(copyButton(w).textContent, 'Copy agent prompt (0 selected)');
  assert.equal(copyButton(w).disabled, true, 'nothing to copy with nothing checked');
  act('Select all');
  assert.equal(copyButton(w).textContent, 'Copy agent prompt (3 selected)');
  act('Safe defaults');
  assert.deepEqual(['governor', 'bashrc', 'mitigations'].map((id) => rowOf(w, id).querySelector('input').checked), [true, true, false], 'Safe defaults checks each item by its defaultChecked');
});

// Bugs: a failed read showed an empty view, as a machine with nothing to tune; a reply of another shape threw and left
// the view reading for ever.
test('v2 Machine Tuning: a failed or malformed tuning read says so', async () => {
  const w = page({ tuning: { ok: false, status: 502, text: () => Promise.resolve('dashboard: devbox gave no tuning reading') } });
  await opened(w);
  assert.equal(el(w).querySelector('.tuning .work-state').textContent, 'The Board could not read the machine tuning: dashboard: devbox gave no tuning reading');
  w.tuningReplies = { tuning: reply({ items: 'none' }) };
  await again(w);
  assert.equal(el(w).querySelector('.tuning .work-state').textContent, 'The Board could not read the machine tuning: the reply is not a machine tuning reading');
  assert.equal(el(w).querySelectorAll('.tuning-item').length, 0);
});
