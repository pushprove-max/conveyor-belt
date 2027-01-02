// SPDX-License-Identifier: Apache-2.0
// Performance pane in the Code Audits hub (parts/heals-perf.js, parts/heals-codeaudit.js, parts/heals-audit-tabs.js).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { main as compareWithMockup } from '../mockup-diff.mjs';
import { cases, full, settle } from './dashboard-view.helpers.mjs';
import { choose, live, snap } from './dashboard-view.ct2-helpers.mjs';

const test = cases(import.meta.url);
const id = '0123456789ab', sha = '4dfbfc6'.padEnd(40, '0');
const COST = '480 ms CPU in this function · 24% of profile', OLD = 'Profile is out of date';
const fresh = (state, text = COST) => ({ profileState: 'fresh', measured: { state, text, freshUntil: '2099-01-01T00:00:00Z' } });
const stale = { profileState: 'stale', measured: { state: 'stale', freshUntil: '2026-01-01T00:00:00Z' } };
const finding = (n, det, resource, condition, more = {}) => ({
  pairId: `${det}:${String(n).repeat(16)}`, condition, resource, cardN: n, scanId: id, scanSha: sha, kind: 'Lookup', fix: 'INDEX',
  summary: `Finding ${n}`, complexity: 'O(n*m) -> O(n+m)', amplifier: `Amplifier ${n}`, invariant: `Keep order ${n}`, profileState: 'none',
  site: { path: `app/m${n}.py`, symbol: `load${n}`, startLine: 10, endLine: 12, quote: `slow_${n}()` },
  card: { title: `Fix ${n}`, body: '## Cause\nLoop.\n\n## Done when\n- Fast.' }, ...more,
});
const hot = finding(1, 'quadratic-lookup', 'CPU', 'Repeated work', { ...fresh('hot'),
  corroboration: { mode: 'skeptic', verdict: 'confirmed', by: 'codex', note: 'Real.' },
  context: { path: 'app/c.py', symbol: 'rows', startLine: 3, endLine: 4, quote: 'for_row()' } });
const old = finding(2, 'late-limit', 'RAM', 'Large input', { ...stale, corroboration: { mode: 'skeptic', verdict: 'disputed', by: 'codex', note: 'Needed rows.' } });
const plain = finding(3, 'db-n-plus-one', 'Disk I/O', 'Repeated work');
const slow = finding(4, 'process-fanout', 'Responsiveness', 'Repeated work', fresh('measured', '9 ms CPU in this function · 1% of profile'));
const all4 = [hot, old, plain, slow];
const done = (profile) => ({ id, state: 'done', commit: sha, ...(profile ? { profile } : {}) });
const PERF_PRIOS = { 'Measured hot': 1, 'Repeated work': 2, 'Startup work': 2, 'Large input': 3 };
const counted = (open) => ({
  open, dismissed: [], filed: [], priorities: PERF_PRIOS,
  resourceCounts: Object.fromEntries(['CPU', 'RAM', 'Disk I/O', 'Responsiveness'].map((r) => [r, open.filter((f) => f.resource === r).length])),
  signalCounts: { hot: open.filter((f) => f.measured?.state === 'hot').length, stale: open.filter((f) => f.profileState === 'stale').length,
    disputed: open.filter((f) => f.corroboration?.verdict === 'disputed').length },
});
const snapshot = (...perfs) => {
  const data = full();
  data.panels.declined.data.heals = perfs.map((perf, i) => ({ repo: i ? `sample${i}` : 'sample', entries: [], dropped: [], areas: [], perf }));
  return data;
};
function board(...perfs) {
  const w = live({ query: '?tab=selfheals&view=audits&audit=perf&project=sample' }, snapshot(...perfs));
  const get = (sel) => w.document.querySelector(`.sh-pane-perf ${sel}`);
  const every = (sel) => Array.from(w.document.querySelectorAll(`.sh-pane-perf ${sel}`));
  return {
    w, get, every, act: (name) => get(`[data-act="perf-${name}"]`),
    rows: () => every('.sh-ssot-row').map((el) => Number(el.dataset.pair.slice(-1))),
    row: (f) => get(`[data-pair="${f.pairId}"]`),
    chips: () => every('.sh-ssot-filters .sh-chip').map((el) => el.textContent),
    async post(button, action, args, reply, arm = true) {
      w.reply = { ok: true, status: 200, text: async () => reply };
      button.click();
      if (arm) { await settle(); assert.equal(w.posts.length, 0, `${action} must arm before posting`); button.click(); }
      await settle();
      await settle();
      assert.deepEqual(w.posts.splice(0).map((p) => p.body), [{ action, args, repo: 'sample' }]);
    },
  };
}

// Bug it catches: the scanner is missing, is in the hub twice or adds a Self-heals tab, or its pill ignores the full
// count and the live run.
test('Performance is one pill of the Code Audits hub, with its full count, LIVE and its own address', () => {
  const { w, get } = board({ ...counted(all4), openTotal: 250, run: done() });
  const pill = () => w.document.querySelectorAll('.sh-audits-hub [data-audit="perf"]');
  assert.equal(pill().length, 1);
  assert.match(pill()[0].textContent, /^Performance 250$/);
  assert.equal(pill()[0].getAttribute('aria-selected'), 'true');
  assert.equal(w.document.querySelectorAll('#subribbon [data-sub]').length, 6);
  assert.equal(w.document.querySelector('#subribbon [data-sub="perf"]'), null);
  snap(w, snapshot({ ...counted(all4), run: { ...done(), id: 'fedcba987654', state: 'running' } }));
  assert.match(pill()[0].textContent, /LIVE/);
  w.document.querySelector('.sh-audits-hub [data-audit="leaks"]').click();
  pill()[0].click();
  assert.equal(new URL(w.location.href).searchParams.get('audit'), 'perf');
  assert.equal(get('.sh-ssot').closest('.sh-pane-perf').hidden, false);
});

// Bug it catches: a chip filters by condition, hides disputed findings, or counts only the findings the cut list holds.
test('resource, signal and search filters narrow the list, and the chips count past the cut', () => {
  const part = counted(all4);
  const { w, get, rows, chips } = board({ ...part, openTotal: 9, resourceCounts: { ...part.resourceCounts, CPU: 6 }, signalCounts: { hot: 3, stale: 1, disputed: 1 }, run: done() });
  const click = (sel) => get(sel).click();
  assert.deepEqual(rows(), [1, 3, 4, 2], 'measured hot first, then by condition');
  assert.deepEqual(chips(), ['All 4 of 9', 'CPU 1 of 6', 'RAM 1', 'Disk I/O 1', 'Responsiveness 1', 'Measured hot 1 of 3', 'Disputed 1']);
  for (const [label, n] of [['CPU', 1], ['RAM', 2], ['Disk I/O', 3], ['Responsiveness', 4]]) {
    click(`[data-cond="${label}"]`);
    assert.deepEqual(rows(), [n], label);
    assert.equal(get(`[data-cond="${label}"]`).getAttribute('aria-pressed'), 'true');
  }
  click('[data-signal="disputed"]');
  assert.deepEqual(rows(), [], 'a signal and a resource go together');
  click('[data-cond="all"]');
  assert.equal(rows().length, 4, 'All clears the signals too');
  click('[data-signal="disputed"]');
  assert.deepEqual(rows(), [2]);
  click('[data-signal="disputed"]');
  click('[data-signal="hot"]');
  assert.deepEqual(rows(), [1]);
  click('[data-cond="all"]');
  const search = get('.sh-ssot-filters input[type="search"]');
  for (const [q, n] of [['m3.py', 3], ['load4', 4], ['late-limit', 2], ['amplifier 1', 1]]) {
    search.value = q;
    search.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.deepEqual(rows(), [n], q);
  }
});

// Bug it catches: an old profile or a static finding shows as P1 or with a cost, the complexity chip is before the title
// or shows backticks, the pair ID is a line below the cost, or a cost that does not read shows as Static only.
test('cards show fresh, out of date and static costs, the complexity and the invariant', () => {
  const bad = finding(5, 'growing-copy', 'RAM', 'Large input', { complexity: '`O(n)` -> `O(1)`', profileState: null });
  const { row, every } = board({ ...counted([...all4, bad]), run: done({ used: true, warning: null }) });
  const cost = (f) => row(f).querySelector('.sh-perf-cost').textContent;
  const prio = (f) => row(f).querySelector('.sh-detail-top .chip').textContent;
  assert.deepEqual([hot, old, plain, slow].map(prio), ['P1', 'P3', 'P2', 'P2']);
  assert.deepEqual([hot, old, plain, slow, bad].map(cost), [COST, OLD, 'Static only', '9 ms CPU in this function · 1% of profile', 'not read']);
  assert.match(row(hot).querySelector('.sh-detail-top').textContent, /CPU.*Measured hot.*2\/2 Confirmed.*Finding 1.*O\(n\*m\) → O\(n\+m\)$/);
  assert.equal(row(hot).querySelector('.sh-perf-meta').lastChild.textContent, COST, 'nothing is after the cost');
  const cx = row(bad).querySelector('.sh-perf-cx');
  assert.equal(cx.textContent, 'O(n) → O(1)');
  assert.deepEqual(Array.from(cx.querySelectorAll('code')).map((el) => el.textContent), ['O(n)', 'O(1)']);
  assert.match(row(old).textContent, /more than 7 days old/);
  assert.match(row(old).textContent, /Skeptic disputed/);
  assert.doesNotMatch(row(plain).textContent, /out of date|7 days/);
  const inv = Array.from(row(hot).querySelector('details.sh-perf-inv').querySelectorAll('.sh-perf-inv-grid > div')).map((el) => el.textContent);
  assert.deepEqual(inv, ['Amplifier', 'Amplifier 1', 'Measured', `${COST}, at commit 4dfbfc6`, 'Keep invariant', 'Keep order 1']);
  assert.deepEqual(every('[data-side]').slice(0, 2).map((el) => el.dataset.side), ['site', 'context']);
});

// Bug it catches: the line of the latest audit's profile calls a refused or old profile a match, or a static run measured.
test('the banner says what the profile did', () => {
  const { w, every } = board({ ...counted([hot, plain]), run: done({ used: true, warning: null }) });
  const said = (open, profile) => {
    snap(w, snapshot({ ...counted(open), run: done(profile) }));
    return every('.sh-perf-banners .sh-perf-banner').map((el) => [el.querySelector('.chip').textContent, el.querySelector('.sh-perf-banner-text').textContent]);
  };
  assert.deepEqual(said([hot, plain], { used: true, warning: null }), [['Measured hot', 'Profile matched commit 4dfbfc6 · 1 finding promoted to P1']]);
  assert.deepEqual(said([plain]), [['Static only', 'The latest audit used no profile.']]);
  assert.deepEqual(said([plain], { used: false, warning: 'the profile is not used: it could not be read' }),
    [['Profile not used', 'The profile is not used: it could not be read.']]);
  const chips = (open, warning, state) => said(open, { used: true, warning, state }).map((b) => b[0]);
  assert.deepEqual(chips([plain], 'it is more than 7 days old', 'stale'), [OLD], 'an old profile that measured no finding');
  assert.deepEqual(chips([plain], null, 'stale'), [OLD], 'the same, expired after its audit');
  assert.deepEqual(chips([plain], 'it is from another commit', 'fresh'), ['Context only']);
  assert.deepEqual(chips([plain], 'it is from another commit', null), ['Profile age not read']);
  assert.deepEqual(said([old], { used: true, warning: null }).map((b) => b[0]), [OLD], 'a profile that expired after its audit');
});

// Bug it catches: a redraw opens the fold that the user shut, or an expired profile still files its card as P1, or
// replaces a priority that the user picked.
test('a redraw keeps the fold, and an expired profile lowers a priority that nobody picked', async () => {
  const other = finding(6, 'quadratic-lookup', 'CPU', 'Repeated work', fresh('hot'));
  const { w, row, post } = board({ ...counted([hot, other]), run: done() });
  const fold = () => row(hot).querySelector('details.sh-perf-inv');
  assert.equal(fold().open, true);
  fold().open = false;
  for (const f of [hot, other]) row(f).querySelector('[data-act="perf-open"]').click();
  choose(w, `[data-pair="${other.pairId}"] [data-act="perf-edit-prio"]`, 'P0');
  snap(w, snapshot({ ...counted([{ ...hot, ...stale }, { ...other, ...stale }]), run: done() }));
  assert.equal(fold().open, false);
  await post(row(hot).querySelector('[data-act="perf-file-held"]'), 'perf-file', [id, '--cards', '1', '--prio', 'P2', '--held'], 'Card 1, wave 1: #61');
  await post(row(other).querySelector('[data-act="perf-file-held"]'), 'perf-file', [id, '--cards', '6', '--prio', 'P0', '--held'], 'Card 6, wave 1: #62');
});

// Bug it catches: a hot finding is filed with a P1 that nobody picked, so the engine cannot drop it when the profile
// expired since the snapshot, or a picked P1 and an automatic one go in two requests, which files two cards for one area.
test('a batch is one request for one shown priority, and names the cards whose priority nobody picked', async () => {
  const hots = [hot, ...[6, 7, 8].map((n) => finding(n, 'quadratic-lookup', 'CPU', 'Repeated work', fresh('hot')))];
  const { w, act, row, post } = board({ ...counted(hots), run: done() });
  const check = (f) => row(f).querySelector('[data-act="perf-check"]').click();
  for (const f of hots.slice(0, 2)) check(f);
  await post(act('file-batch'), 'perf-file', [id, '--cards', '1,6', '--batch', '--queue'], 'Batch 1 (cards 1,6): #63');
  for (const f of hots.slice(2)) check(f);
  row(hots[3]).querySelector('[data-act="perf-open"]').click();
  choose(w, `[data-pair="${hots[3].pairId}"] [data-act="perf-edit-prio"]`, 'P1');
  await post(act('file-batch'), 'perf-file', [id, '--cards', '7,8', '--batch', '--prio', 'P1', '--auto', '7', '--queue'], 'Batch 1 (cards 7,8): #64');
});

// Bug it catches: the picker starts on the P1 it would keep, so to choose P1 changes nothing and an expired profile drops it.
test('the picker starts at Automatic, so the user can pick the P1 it shows, and go back', async () => {
  const other = finding(6, 'quadratic-lookup', 'CPU', 'Repeated work', fresh('hot'));
  const { w, row, post } = board({ ...counted([hot, other, plain]), run: done() });
  const sel = (f) => row(f).querySelector('[data-act="perf-edit-prio"]');
  const labels = (f) => Array.from(sel(f).options).map((o) => o.textContent);
  const pick = (f, p) => choose(w, `[data-pair="${f.pairId}"] [data-act="perf-edit-prio"]`, p);
  for (const f of [hot, other, plain]) row(f).querySelector('[data-act="perf-open"]').click();
  assert.deepEqual([labels(hot), sel(hot).value], [['Automatic (P1)', 'P0', 'P1', 'P2', 'P3'], '']);
  assert.deepEqual([labels(plain), sel(plain).value], [['P0', 'P1', 'P2', 'P3'], 'P2'], 'a priority that cannot expire');
  pick(hot, 'P1');
  pick(other, 'P1');
  pick(other, '');
  snap(w, snapshot({ ...counted([{ ...hot, ...stale }, { ...other, ...stale }]), run: done() }));
  assert.deepEqual([labels(other), sel(other).value, sel(hot).value], [['P0', 'P1', 'P2', 'P3'], 'P2', 'P1']);
  await post(row(hot).querySelector('[data-act="perf-file-held"]'), 'perf-file', [id, '--cards', '1', '--prio', 'P1', '--held'], 'Card 1, wave 1: #61');
  await post(row(other).querySelector('[data-act="perf-file-held"]'), 'perf-file', [id, '--cards', '6', '--prio', 'P2', '--held'], 'Card 6, wave 1: #62');
});

// Bug it catches: a control posts another scanner's action, needs the editor open, or sends a hot card's P1, which can
// have expired since the snapshot.
test('run, stop, file, batch, dismiss and restore post the perf actions', async () => {
  const { w, act, row, get, every, post } = board({ ...counted([]) });
  assert.equal(act('run').textContent, 'Run Performance audit');
  await post(act('run'), 'perf-audit', [], id);
  w.ACT_FEEDBACK.clear('perf-audit:sample:start');
  snap(w, snapshot({ ...counted([]), run: { id, state: 'running' } }));
  await post(act('stop'), 'perf-audit-stop', [id], id);
  snap(w, snapshot({ ...counted(all4), dismissed: [finding(7, 'eager-startup', 'Responsiveness', 'Startup work', { status: 'Dismissed' })], run: done() }));
  assert.equal(row(hot).querySelector('[data-act="perf-open"]').textContent, 'Edit proposed card');
  await post(row(hot).querySelector('[data-act="perf-file-queue"]'), 'perf-file', [id, '--cards', '1', '--queue'], 'Card 1, wave 1: #61');
  for (const f of [plain, slow]) row(f).querySelector('[data-act="perf-check"]').click();
  await post(act('file-batch'), 'perf-file', [id, '--cards', '3,4', '--batch', '--prio', 'P2', '--queue'], 'Batch 1 (cards 3,4): #63');
  const why = row(old).querySelector('[data-act="perf-dismiss-why"]');
  why.value = 'The rows are needed';
  why.dispatchEvent(new w.Event('input'));
  await post(row(old).querySelector('[data-act="perf-dismiss"]'), 'perf-dismiss', [old.pairId, '--why', 'The rows are needed'], 'Dismissed.', false);
  every('.vfy-tabs button').find((b) => b.textContent.startsWith('Dismissed')).click();
  const shut = `eager-startup:${'7'.repeat(16)}`;
  await post(get(`[data-pair="${shut}"] [data-act="perf-restore"]`), 'perf-restore', [shut], 'Restored.', false);
});

// Bug it catches: mockup-diff.mjs took the Board's page with no view in its address and compared the Performance mockup
// with Live Floor, or the page at the address of Performance lacks a filter or a button of the mockup.
test('the mockup compares with Performance, and the bare Board page is refused', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'perf-mock-'));
  const mock = path.join(dir, 'mock.html'), data = path.join(dir, 'snap.json');
  const index = fileURLToPath(new URL('../../dashboard/index.html', import.meta.url));
  const controls = ['Run Performance audit', 'All 4', 'CPU 1', 'RAM 1', 'Disk I/O 1', 'Responsiveness 1', 'Measured hot 1', 'Disputed 1',
    'Edit proposed card', 'File held', 'File & queue'];
  try {
    fs.writeFileSync(mock, controls.map((c) => `<button>${c.replace('&', '&amp;')}</button>`).join(''));
    fs.writeFileSync(data, JSON.stringify(snapshot({ ...counted(all4), run: done() })));
    const bare = await compareWithMockup([mock, index, '--data', data]);
    assert.equal(bare.code, 2, bare.out);
    assert.match(bare.out, /no view in its address, so it opens on Live Floor or Terminal: add the address of the view/);
    // The address the refusal gives must itself open Performance: with no audit=, it opened Commit Patterns.
    const named = /such as '([^']+)' for Performance/.exec(bare.out)[1];
    const { out } = await compareWithMockup([mock, named, '--data', data]);
    assert.match(out, /^ {2}tab Performance 4$/m);
    assert.doesNotMatch(out, /heading On the Belt|^only in mockup:|^order:/m);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches: mockup-diff.mjs kept its own list of the addresses that name a view, and refused a Board link that the
// list left out (a saved plan, the release notes, the old ?tab=control).
test('the mockup compares with the view of each Board link that names one', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'link-mock-'));
  const mock = path.join(dir, 'mock.html'), data = path.join(dir, 'snap.json');
  const index = fileURLToPath(new URL('../../dashboard/index.html', import.meta.url));
  try {
    fs.writeFileSync(mock, '<button>Only here</button>');
    fs.writeFileSync(data, JSON.stringify(snapshot({ ...counted(all4), run: done() })));
    for (const at of ['?repo=web-app&plan=0123456789ab#plan/decisions', '?notesOf=web-app&notes=1.2.3#release-notes', '?view=active', '?tab=control']) {
      const { code, out } = await compareWithMockup([mock, index + at, '--data', data]);
      assert.equal(code, 1, `${at}: ${out}`);
      assert.match(out, /^only in mockup: button Only here$/m, at);
    }
    // A plan with no step, and the dock's start alone, name no view: the comparison would be with Live Floor.
    for (const at of ['?repo=web-app&plan=0123456789ab', '?dock=closed']) {
      const { code, out } = await compareWithMockup([mock, index + at, '--data', data]);
      assert.equal(code, 2, `${at}: ${out}`);
    }
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

// Bug it catches: the all-projects view counts one project only, or the new chips replace those of another scanner.
test('all projects add up their counts, and a sibling scanner keeps its own filters', () => {
  const second = counted([plain]);
  const data = snapshot({ ...counted(all4), run: done() }, { ...second, openTotal: 3, resourceCounts: { ...second.resourceCounts, 'Disk I/O': 3 }, run: done() });
  const leak = { ...plain, pairId: `unbounded-growth:${'8'.repeat(16)}`, condition: 'Grows forever', resource: undefined, acquire: plain.site,
    corroboration: old.corroboration };
  for (const r of data.panels.declined.data.heals) r.leaks = { open: [leak], dismissed: [], filed: [] };
  const w = live({ query: '?tab=selfheals&view=audits&audit=perf' }, data);
  const chips = (pane) => Array.from(w.document.querySelectorAll(`.sh-pane-${pane} .sh-ssot-filters .sh-chip`)).map((el) => el.textContent);
  assert.deepEqual(chips('perf').slice(0, 4), ['All 5 of 7', 'CPU 1', 'RAM 1', 'Disk I/O 2 of 4']);
  w.document.querySelector('.sh-audits-hub [data-audit="leaks"]').click();
  assert.deepEqual(chips('leaks'), ['All 2', 'Never released 0', 'Error path leaks 0', 'Grows forever 2']);
  assert.equal(w.document.querySelectorAll('.sh-pane-leaks .sh-ssot-row').length, 0, 'disputed leaks stay hidden');
  assert.equal(w.document.querySelector('.sh-pane-leaks [data-act="leak-show-disputed"]').textContent, 'Show Disputed (2)');
  assert.equal(w.document.querySelector('.sh-pane-leaks .sh-perf-banners'), null);
});
