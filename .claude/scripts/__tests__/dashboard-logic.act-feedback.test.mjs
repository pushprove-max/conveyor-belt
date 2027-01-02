// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for ACT_FEEDBACK.rules (parts/act-feedback.js): counts, active filing row, partial-failure
// classification, retry keys, lost-answer/reload helpers and labels.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const win = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-rules.js', import.meta.url), 'utf8'), { window: win });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-dom.js', import.meta.url), 'utf8'), { window: win });
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback.js', import.meta.url), 'utf8'), { window: win });
const R = win.ACT_FEEDBACK.rules;

// Bug it catches: countsOf counted ahead of filed items or marked multiple rows as current.
test('countsOf tracks filed items, first unfiled row, fill percent and display count', () => {
  const items = ['6', '9', '10', '11', '12', '13'];
  const map = new Map([
    ['6', { state: 'filed', ref: '#106' }],
    ['9', { state: 'filed', ref: '#109' }],
  ]);
  const c = R.countsOf(items, map, 0);
  assert.equal(c.total, 6);
  assert.equal(c.filed, 2);
  assert.equal(c.showNum, 3);
  assert.equal(c.currentKey, '10');
  assert.equal(Math.round(c.fillPct), 33);
  assert.equal(R.runningLabel({ running: 'Filing' }, c), 'Filing 3 of 6');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', itemNoun: ['card', 'cards'] }, c), 'Filing cards: 3 of 6');
});

// Bug it catches: a partial refusal failed to separate filed, failing and unsent rows, or retried filed cards.
test('classifyPartial splits card 3 refusal into 2 filed, 1 not filed with reason, 1 not sent and retries last 2', () => {
  const items = ['1', '2', '3', '4'];
  const filed = new Map([['1', '#11'], ['2', '#12']]);
  const res = R.classifyPartial(items, (k) => (filed.has(k) ? { state: 'filed', ref: filed.get(k) } : null),
    'card 3 of the suite plan could not be filed: GitHub did not answer.', null);
  assert.equal(res.filedCount, 2);
  assert.equal(res.notFiledCount, 1);
  assert.equal(res.notSentCount, 1);
  assert.deepEqual(Array.from(res.retryKeys), ['3', '4']);
  assert.equal(res.itemStates.get('1').state, 'filed');
  assert.equal(res.itemStates.get('2').state, 'filed');
  assert.equal(res.itemStates.get('3').state, 'not-filed');
  assert.match(res.itemStates.get('3').reason, /GitHub did not answer/);
  assert.equal(res.itemStates.get('4').state, 'not-sent');
  assert.equal(res.summary, '2 filed, 1 not filed, 1 not sent');
  assert.equal(R.buttonRetryLabel({ hasRows: true }, { total: 4, retryKeys: res.retryKeys }), 'Try the 2 again');
  assert.equal(R.buttonRetryLabel({ hasRows: true }, { total: 4, retryKeys: ['1', '2', '3', '4'] }), 'Try again');
  assert.equal(R.buttonRetryLabel({ hasRows: false }, { total: 4, retryKeys: res.retryKeys }), 'Try again');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: false, running: 'Applying' }, { total: 4, filed: 0, notFiled: 1, notSent: 3 }), 'Applying failed');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: true }, { total: 4, filed: 2, notFiled: 1, notSent: 1 }), '2 filed, 2 not filed');
});

// Bug it catches: a reload with all cards filed or none filed falsely showed reload recovery Waiting chips.
test('hasReloadFiling is true only when some items are filed and some remain unfiled', () => {
  assert.equal(R.hasReloadFiling(['1', '2', '3'], () => null), false);
  assert.equal(R.hasReloadFiling(['1', '2', '3'], (k) => (k === '1' ? '#1' : null)), true);
  assert.equal(R.hasReloadFiling(['1', '2', '3'], (k) => `#${k}`), false);
});

// Bug it catches: parseFailedKey matched a card number not in the unfiled list.
test('parseFailedKey ignores card numbers already filed and picks the unfiled failing card', () => {
  assert.equal(R.parseFailedKey(['3', '4'], 'card 1 was ok; card 4 failed'), '4');
  assert.equal(R.parseFailedKey(['3', '4'], 'card 1 failed'), null);
});

// Bug it catches: single actions fell back to generic Working/Done instead of action-specific labels.
test('verbs maps actions and retry flags to action-specific running and done labels', () => {
  const V = win.ACT_FEEDBACK.verbs;
  assert.deepEqual(Array.from(V('retry', ['12'])), ['Retrying', 'Retried']);
  assert.deepEqual(Array.from(V('retry', ['12', '--fresh'])), ['Starting over', 'Started']);
  assert.deepEqual(Array.from(V('retry', ['12', '--land'])), ['Landing', 'Queued to land']);
  assert.deepEqual(Array.from(V('whole-dismiss', ['12'])), ['Dismissing', 'Dismissed']);
  assert.deepEqual(Array.from(V('card-issue', ['c1'])), ['Filing', 'Filed']);
  assert.deepEqual(Array.from(V('stop-card', ['c1'])), ['Stopping', 'Stopped']);
  assert.deepEqual(Array.from(V('undo-auto', ['r1'])), ['Undoing', 'Undone']);
  assert.deepEqual(Array.from(V('pause')), ['Pausing', 'Started']);
  assert.deepEqual(Array.from(V('stop')), ['Stopping', 'Stopped']);
  assert.deepEqual(Array.from(V('machine-pause')), ['Pausing', 'Started']);
  assert.deepEqual(Array.from(V('machine-resume')), ['Resuming', 'Started']);
  assert.deepEqual(Array.from(V('full-test')), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('full-test-push')), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('release-skip')), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('merge-pr')), ['Merging', 'Started']);
  assert.deepEqual(Array.from(V('skip-tests-land')), ['Stopping tests', 'Started']);
  assert.deepEqual(Array.from(V('skip-tests-fix')), ['Stopping tests', 'Started']);
  assert.deepEqual(Array.from(V('order', ['1'])), ['Moving', 'Moved']);
  assert.deepEqual(Array.from(V('unpin', ['c1'])), ['Unpinning', 'Unpinned']);
  assert.deepEqual(Array.from(V('unlabel', ['1'])), ['Removing label', 'Removed']);
  assert.deepEqual(Array.from(V('now', ['1'])), ['Requesting', 'Accepted']);
  assert.deepEqual(Array.from(V('card', ['1', 'builder', 'm'])), ['Saving', 'Saved']);
  assert.deepEqual(Array.from(V('depends', ['1', 'add', '2'])), ['Adding', 'Added']);
  assert.deepEqual(Array.from(V('depends', ['1', 'remove', '2'])), ['Removing', 'Removed']);
  assert.deepEqual(Array.from(V('push-anyway', [])), ['Pushing', 'Started']);
  assert.deepEqual(Array.from(V('flaky-off', ['c'])), ['Keeping off', 'Kept off']);
  assert.deepEqual(Array.from(V('test-settings', ['record-times'])), ['Recording', 'Recorded']);
  assert.deepEqual(Array.from(V('release-run', ['stop', '1.0.0'])), ['Stopping', 'Stopped']);
  assert.deepEqual(Array.from(V('release-run', ['fixcards', '1.0.0'])), ['Filing', 'Filed']);
  assert.deepEqual(Array.from(V('release-run', ['prep', '1.0.0'])), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('replay', ['m', '--estimate'])), ['Estimating', 'Estimated']);
  assert.deepEqual(Array.from(V('replay', ['m'])), ['Starting', 'Started']);
  assert.deepEqual(Array.from(V('plugin-dismiss')), ['Dismissing', 'Dismissed']);
  assert.deepEqual(Array.from(V('plugin-preview')), ['Opening', 'Opened']);
  assert.deepEqual(Array.from(V('plugin-file')), ['Filing', 'Filed']);
  assert.deepEqual(Array.from(V('cli-check')), ['Checking', 'Checked']);
  assert.deepEqual(Array.from(V('cli-update')), ['Updating', 'Started']);
  assert.deepEqual(Array.from(V('notes-save')), ['Saving', 'Saved']);
  assert.deepEqual(Array.from(V('unknown-act')), ['Working', 'Done']);
});

// Bug it catches: custom action labels and skipped items were reported as "filed"/"not filed" or included in retry keys.
test('summaryText, countsOf and toastTitle honor itemWords and keep skipped items out of retryKeys', () => {
  const words = { done: 'held', notDone: 'not held', notSent: 'not sent', skipped: 'skipped' };
  const items = ['1', '2', '3', '4'];
  const map = new Map([
    ['1', { state: 'filed' }],
    ['2', { state: 'skipped', reason: 'already held' }],
    ['3', { state: 'not-filed', reason: 'refused' }],
    ['4', { state: 'waiting' }],
  ]);
  const c = R.countsOf(items, map, 0);
  assert.equal(c.filed, 1);
  assert.equal(c.skipped, 1);
  assert.equal(c.notFiled, 1);
  assert.equal(c.done, 2);
  assert.equal(c.showNum, 3);
  assert.deepEqual(Array.from(c.retryKeys), ['3']);
  assert.equal(R.summaryText(c.filed, c.notFiled, c.notSent, c.skipped, words), '1 held, 1 skipped, 1 not held');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: true, itemWords: words }, c), '1 held, 1 not held');
});

// Bug it catches: single multi-item requests with no confirmed snapshot marks falsely showed "1 of N" instead of an unnumbered ring.
test('realCountOnly shows unnumbered verb until confirmed items arrive, then counts confirmed items', () => {
  const zero = R.countsOf(['a', 'b', 'c'], new Map(), 0);
  assert.equal(R.runningLabel({ running: 'Filing', realCountOnly: true }, zero), 'Filing');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', realCountOnly: true, itemNoun: ['entry', 'entries'] }, zero), 'Filing entries');
  const two = R.countsOf(['a', 'b', 'c'], new Map([['a', { state: 'filed' }], ['b', { state: 'filed' }]]), 0);
  assert.equal(R.runningLabel({ running: 'Filing', realCountOnly: true }, two), 'Filing 2 of 3');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', realCountOnly: true, itemNoun: ['entry', 'entries'] }, two), 'Filing entries: 2 of 3');
  assert.equal(R.runningLabel({ running: 'Filing', realCountOnly: true, progressNote: 'group 1 of 2' }, zero), 'Filing · group 1 of 2');
  assert.equal(R.runningLabel({ running: 'Filing', realCountOnly: true, progressNote: 'group 2 of 2' }, two), 'Filing 2 of 3 · group 2 of 2');
  assert.equal(R.toastTitle({ phase: 'run', running: 'Filing', realCountOnly: true, progressNote: 'group 2 of 2', itemNoun: ['finding', 'findings'] }, two), 'Filing findings: 2 of 3 · group 2 of 2');
});

// Bug it catches: a failed wave marked only its first item as failed and mislabelled non-filing actions as "filed".
test('classifyPartial marks every failedKeys entry with the failure reason and uses custom itemWords', () => {
  const items = ['e1', 'e2', 'e3', 'e4', 'e5'];
  const done = new Map([['e1', { state: 'filed', ref: '#301' }]]);
  const res = R.classifyPartial(items, (k) => done.get(k) || null, 'gh rate limit', null, ['e2', 'e3'], ['moved up', 'not moved up', 'not sent']);
  assert.equal(res.filedCount, 1);
  assert.equal(res.notFiledCount, 2);
  assert.equal(res.notSentCount, 2);
  assert.deepEqual(Array.from(res.retryKeys), ['e2', 'e3', 'e4', 'e5']);
  assert.equal(res.itemStates.get('e2').state, 'not-filed');
  assert.equal(res.itemStates.get('e3').state, 'not-filed');
  assert.equal(res.itemStates.get('e3').reason, 'gh rate limit');
  assert.equal(res.itemStates.get('e4').state, 'not-sent');
  assert.equal(res.summary, '1 moved up, 2 not moved up, 2 not sent');
  assert.equal(R.toastTitle({ phase: 'bad', hasRows: true, itemWords: ['moved up', 'not moved up', 'not sent'] },
    { total: 5, filed: 1, notFiled: 2, notSent: 2 }), '1 moved up, 4 not moved up');
});

function makeFeedbackEnv(btnText = 'Empty Trash') {
  const makeEl = (tag, cls = '', text = '') => {
    const classes = new Set(cls ? cls.split(/\s+/).filter(Boolean) : []);
    const attrs = new Map();
    const children = [];
    const el = {
      tagName: tag.toUpperCase(),
      className: cls,
      dataset: {},
      style: {},
      textContent: String(text),
      isConnected: true,
      disabled: false,
      onclick: null,
      parentElement: null,
      children,
      classList: {
        add: (...xs) => xs.forEach((x) => classes.add(x)),
        remove: (...xs) => xs.forEach((x) => classes.delete(x)),
        contains: (x) => classes.has(x),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => (attrs.has(k) ? attrs.get(k) : null),
      removeAttribute: (k) => attrs.delete(k),
      replaceChildren: (...ns) => { children.length = 0; children.push(...ns); el.textContent = ns.map((n) => n?.textContent || '').join(''); },
      append: (...ns) => { children.push(...ns); },
      after: (n) => {
        if (!el.parentElement) return;
        n.parentElement = el.parentElement;
        const i = el.parentElement.children.indexOf(el);
        el.parentElement.children.splice(i + 1, 0, n);
      },
      remove: () => {
        if (!el.parentElement) return;
        const i = el.parentElement.children.indexOf(el);
        if (i >= 0) el.parentElement.children.splice(i, 1);
      },
      closest: () => null,
      querySelectorAll: (sel) => (sel.startsWith('.') ? children.filter((c) => c.classList.contains(sel.slice(1))) : []),
      getBoundingClientRect: () => ({ width: 80 }),
    };
    return el;
  };
  const parent = makeEl('div');
  const btn = makeEl('button', 'btn', btnText);
  parent.children.push(btn);
  btn.parentElement = parent;
  const toasts = [];
  const doc = {
    documentElement: { dataset: { ctDest: 'plan' } },
    createElement: (tag) => makeEl(tag),
    querySelectorAll: (sel) => {
      if (sel === '[data-focus]') return btn.isConnected ? [btn] : [];
      if (sel.startsWith('.')) return parent.children.filter((c) => c.classList.contains(sel.slice(1)));
      return [];
    },
  };
  const w = {
    document: doc,
    setTimeout: () => 1,
    clearTimeout: () => {},
    DASH_APP: { text: { fill: (el, t) => { el.textContent = t; return el; } } },
    CT_OVERLAYS: {
      actionToast: (opts) => { toasts.push(opts); return { isConnected: true, remove: () => {} }; },
    },
  };
  w.window = w;
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-rules.js', import.meta.url), 'utf8'), { window: w });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-dom.js', import.meta.url), 'utf8'), { window: w, document: doc });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback.js', import.meta.url), 'utf8'), { window: w, document: doc });
  return { w, parent, btn, toasts };
}

// Bug it catches (#4645 slice 1): ACT_FEEDBACK dropped doneDetail/doneAction/doneDuration when a control disappeared,
// skipped repainting the button on fail/lost without onDraw, or omitted summary when hasRows is false (Empty Trash).
test('ACT_FEEDBACK preserves doneDetail/doneAction/doneDuration on ok and repaints summary+reason on fail without onDraw', () => {
  const { w, parent, btn, toasts } = makeFeedbackEnv('Empty Trash');

  // fail({ summary, reason }) repaints immediately with no onDraw callback.
  const fb1 = w.ACT_FEEDBACK.start({ key: 'k1', focus: 'k1', btn, items: ['a', 'b'], hasRows: false, running: 'Deleting', done: 'Deleted' });
  assert.equal(btn.textContent, 'Deleting 1 of 2');
  fb1.fail({ summary: 'Deleted 1 of 2. 1 failed.', reason: 'Plan B: conflict' });
  assert.equal(btn.textContent, 'Try again');
  assert.equal(parent.children.find((c) => c.getAttribute('role') === 'status').textContent, 'Deleted 1 of 2. 1 failed.');
  assert.equal(parent.children.find((c) => c.getAttribute('role') === 'alert').textContent, 'Plan B: conflict');

  // When control leaves DOM before ok(), toast carries doneDetail, doneAction, and doneDuration.
  const undoFn = () => {};
  const fb2 = w.ACT_FEEDBACK.start({ key: 'k2', focus: 'k2', btn, running: 'Archiving', done: 'Archived' });
  btn.isConnected = false;
  fb2.ok({ doneText: 'Archived', detail: 'Archived "Digest"', doneAction: { label: 'Undo', run: undoFn }, doneDuration: 5000 });
  const t = toasts.at(-1);
  assert.equal(t.tone, 'ok');
  assert.equal(t.title, 'Archived');
  assert.equal(t.detail, 'Archived "Digest"');
  assert.equal(t.action.label, 'Undo');
  assert.equal(t.action.run, undoFn);
  assert.equal(t.duration, 5000);
});

// Bug it catches (#4645 F1): showTarget() called st.onShow() twice (at lines 267 and 286), running showDock(true, 'all')
// twice when clicking Show on a Needs you action toast.
test('showTarget calls onShow exactly once when Show is clicked on a toast', () => {
  const { w, btn, toasts } = makeFeedbackEnv('Retry');
  let showCalls = 0;
  w.ACT_FEEDBACK.start({
    key: 'needs:retry:c1',
    focus: 'needs:retry:c1',
    btn,
    page: 'Needs you',
    running: 'Retrying',
    done: 'Retried',
    onShow: () => {
      showCalls += 1;
      btn.isConnected = true;
    },
  });
  btn.isConnected = false;
  w.ACT_FEEDBACK.refreshToasts();
  const toast = toasts.at(-1);
  assert.equal(typeof toast?.show, 'function', 'hidden action shows a toast with Show');
  toast.show();
  assert.equal(showCalls, 1, 'Show calls onShow only once');
});

// Bug it catches (F7): start() captured origNodes on inline containers and clear()/resetButtonEl() replaced their
// child buttons, detaching a focused child control (e.g. a segmented switch option) when okTimer fired.
test('inline container controls never replace child nodes or apply keepDisabled on clear', () => {
  const makeEl = (tag, cls = '', text = '') => {
    const classes = new Set(cls ? cls.split(/\s+/) : []);
    const attrs = new Map();
    const children = [];
    const el = {
      tagName: tag.toUpperCase(),
      textContent: text,
      isConnected: true,
      dataset: {},
      style: {},
      disabled: false,
      onclick: null,
      parentElement: null,
      children,
      get childNodes() { return children; },
      cloneNode() { return makeEl(tag, [...classes].join(' '), el.textContent); },
      classList: {
        add: (...xs) => xs.forEach((x) => classes.add(x)),
        remove: (...xs) => xs.forEach((x) => classes.delete(x)),
        contains: (x) => classes.has(x),
      },
      setAttribute: (k, v) => attrs.set(k, String(v)),
      getAttribute: (k) => (attrs.has(k) ? attrs.get(k) : null),
      removeAttribute: (k) => attrs.delete(k),
      replaceChildren: (...ns) => { children.length = 0; children.push(...ns); el.textContent = ns.map((n) => n?.textContent || '').join(''); },
      append: (...ns) => { children.push(...ns); },
      after: (n) => {
        if (!el.parentElement) return;
        n.parentElement = el.parentElement;
        const i = el.parentElement.children.indexOf(el);
        el.parentElement.children.splice(i + 1, 0, n);
      },
      remove: () => {
        if (!el.parentElement) return;
        const i = el.parentElement.children.indexOf(el);
        if (i >= 0) el.parentElement.children.splice(i, 1);
      },
      closest: () => null,
      querySelectorAll: (sel) => (sel.startsWith('.') ? children.filter((c) => c.classList.contains(sel.slice(1))) : []),
      getBoundingClientRect: () => ({ width: 120 }),
    };
    return el;
  };
  const host = makeEl('div');
  const seg = makeEl('div', 'rules-seg');
  const child = makeEl('button', 'btn', 'Notify only');
  seg.append(child);
  host.append(seg);
  seg.parentElement = host;
  child.parentElement = seg;
  const doc = {
    documentElement: { dataset: { ctDest: 'rules' } },
    createElement: (tag) => makeEl(tag),
    querySelectorAll: (sel) => (sel === '[data-focus]' ? [seg] : []),
  };
  const w = {
    document: doc,
    setTimeout: () => 1,
    clearTimeout: () => {},
    DASH_APP: { text: { fill: (el, t) => { el.textContent = t; return el; } } },
  };
  w.window = w;
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-rules.js', import.meta.url), 'utf8'), { window: w });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback-dom.js', import.meta.url), 'utf8'), { window: w, document: doc });
  vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/act-feedback.js', import.meta.url), 'utf8'), { window: w, document: doc });

  const ctrl = w.ACT_FEEDBACK.start({ key: 'seg-k', focus: 'seg-k', btn: seg, inline: true, running: 'Saving', done: 'Saved', keepDisabled: true });
  seg.dataset.focus = 'seg-k';
  seg.dataset.afPhase = 'ok'; // Simulate phase attribute being present on container.
  ctrl.ok();
  assert.equal(w.ACT_FEEDBACK.stateOf('seg-k').origNodes, null, 'inline container must not capture origNodes');
  w.ACT_FEEDBACK.clear('seg-k');
  assert.equal(seg.children[0], child, 'inline child button identity is preserved on clear');
  assert.equal(seg.disabled, false, 'inline container must not get keepDisabled');
});
