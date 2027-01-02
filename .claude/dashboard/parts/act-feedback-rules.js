// SPDX-License-Identifier: Apache-2.0
// Pure rules for shared inline action feedback (parts/act-feedback.js): counts, active filing row,
// partial-failure classification, retry keys, lost-answer/reload helpers and labels. No DOM access.
// index.html loads this file immediately before parts/act-feedback.js.
(() => {
  'use strict';

  function parseFailedKey(items, text) {
    if (!items.length || typeof text !== 'string' || !text) return null;
    const set = new Set(items.map(String));
    for (const m of text.matchAll(/\bcard\s+([A-Za-z0-9_.-]+)\b/gi)) {
      if (set.has(m[1])) return m[1];
    }
    return null;
  }

  const DEFAULT_ITEM_WORDS = ['filed', 'not filed', 'not sent'];

  function itemWordsOf(words) {
    const [done, notDone, notSent] = DEFAULT_ITEM_WORDS;
    if (Array.isArray(words)) return [words[0] || done, words[1] || notDone, words[2] || notSent, 'skipped'];
    return [words?.done || done, words?.notDone || notDone, words?.notSent || notSent, words?.skipped || 'skipped'];
  }

  function summaryText(filed, notFiled, notSent, skipped = 0, words = DEFAULT_ITEM_WORDS) {
    if (typeof skipped !== 'number') { words = skipped; skipped = 0; }
    const [doneW, failW, unsentW, skipW] = itemWordsOf(words);
    const parts = [];
    if (filed > 0) parts.push(`${filed} ${doneW}`);
    if (skipped > 0) parts.push(`${skipped} ${skipW}`);
    if (notFiled > 0) parts.push(`${notFiled} ${failW}`);
    if (notSent > 0) parts.push(`${notSent} ${unsentW}`);
    return parts.join(', ');
  }

  function countsOf(items, itemStates, completed = 0) {
    const total = items.length;
    let filed = 0, notFiled = 0, notSent = 0, skipped = 0, currentKey = null;
    const retryKeys = [];
    for (const k of items) {
      const s = itemStates.get(k);
      if (s && s.state === 'filed') filed += 1;
      else if (s && s.state === 'skipped') skipped += 1;
      else {
        if (currentKey === null) currentKey = k;
        if (s && s.state === 'not-filed') { notFiled += 1; retryKeys.push(k); }
        else if (s && s.state === 'not-sent') { notSent += 1; retryKeys.push(k); }
      }
    }
    const done = Math.max(filed + skipped, Math.min(total, completed || 0));
    const showNum = total > 0 ? Math.min(done + 1, total) : 0;
    const fillPct = total > 0 ? Math.max(0, Math.min(100, (100 * done) / total)) : 0;
    return { total, filed, skipped, done, notFiled, notSent, retryKeys, currentKey, showNum, fillPct };
  }

  function classifyPartial(items, readRef, reason, explicitKey, explicitKeys, words = DEFAULT_ITEM_WORDS) {
    const itemStates = new Map();
    const unfiled = [];
    let filedCount = 0;
    for (const raw of items) {
      const k = String(raw);
      const ref = readRef ? readRef(k) : null;
      if (ref && ref.state === 'filed') {
        itemStates.set(k, { state: 'filed', ref: ref.ref || '', url: ref.url || '' });
        filedCount += 1;
      } else {
        unfiled.push(k);
      }
    }
    const failSet = Array.isArray(explicitKeys) && explicitKeys.length
      ? new Set(explicitKeys.map(String).filter((k) => unfiled.includes(k)))
      : null;
    let failedKey = null;
    if (!failSet || !failSet.size) {
      failedKey = explicitKey != null ? String(explicitKey) : parseFailedKey(unfiled, reason);
      if (!failedKey || !unfiled.includes(failedKey)) failedKey = unfiled[0] || null;
    }
    let sawFail = false;
    const retryKeys = [];
    let notFiledCount = 0, notSentCount = 0;
    const fallbackReason = reason || `Could not be ${itemWordsOf(words)[0]}.`;
    for (const k of unfiled) {
      if (failSet && failSet.size ? failSet.has(k) : (k === failedKey && !sawFail)) {
        sawFail = true;
        itemStates.set(k, { state: 'not-filed', reason: fallbackReason });
        notFiledCount += 1;
      } else {
        itemStates.set(k, { state: 'not-sent' });
        notSentCount += 1;
      }
      retryKeys.push(k);
    }
    return {
      itemStates,
      filedCount,
      notFiledCount,
      notSentCount,
      retryKeys,
      summary: summaryText(filedCount, notFiledCount, notSentCount, 0, words),
    };
  }

  function hasReloadFiling(items, readFiled) {
    if (!Array.isArray(items) || !items.length || typeof readFiled !== 'function') return false;
    let filed = 0;
    for (const k of items) if (readFiled(String(k))) filed += 1;
    return filed > 0 && filed < items.length;
  }

  function runningLabel(st, c) {
    const verb = st.running || 'Working';
    if (c.total <= 0) return verb;
    if (st.realCountOnly) {
      const base = c.done > 0 ? `${verb} ${c.done} of ${c.total}` : verb;
      return st.progressNote ? `${base} · ${st.progressNote}` : base;
    }
    return `${verb} ${c.showNum} of ${c.total}`;
  }

  function toastTitle(st, c) {
    if (st.phase === 'run') {
      const verb = st.running || 'Working';
      const noun = st.itemNoun ? st.itemNoun[1] : 'items';
      if (c.total <= 0) return verb;
      if (st.realCountOnly) {
        const base = c.done > 0 ? `${verb} ${noun}: ${c.done} of ${c.total}` : `${verb} ${noun}`;
        return st.progressNote ? `${base} · ${st.progressNote}` : base;
      }
      return `${verb} ${noun}: ${c.showNum} of ${c.total}`;
    }
    if (st.phase === 'ok') return st.doneText || doneLabel(st, c.total);
    if (st.phase === 'lost') return 'No answer from the build machine';
    if (st.phase === 'bad' && st.taken) return st.takenTitle || 'Recorded with warning';
    if (st.hasRows && c.total > 0 && (c.notFiled > 0 || c.notSent > 0)) {
      const [doneW, failW] = itemWordsOf(st.itemWords);
      return `${c.filed} ${doneW}, ${c.notFiled + c.notSent} ${failW}`;
    }
    return `${st.running || 'Action'} failed`;
  }

  const VERBS = {
    retry: ['Retrying', 'Retried'],
    'retry-fresh': ['Starting over', 'Started'],
    'retry-land': ['Landing', 'Queued to land'],
    'comment-retry': ['Retrying', 'Retried'],
    fix: ['Fixing', 'Fixed'],
    unblock: ['Holding', 'Held'],
    release: ['Releasing', 'Released'],
    queue: ['Queuing', 'Queued'],
    hold: ['Holding', 'Held'],
    close: ['Closing', 'Closed'],
    approve: ['Approving', 'Approved'],
    decline: ['Declining', 'Declined'],
    decide: ['Answering', 'Answered'],
    answer: ['Answering', 'Answered'],
    send: ['Sending', 'Sent'],
    shut: ['Shutting', 'Shut'],
    'stop-card': ['Stopping', 'Stopped'],
    'skip-tests-land': ['Stopping tests', 'Started'],
    'skip-tests-fix': ['Stopping tests', 'Started'],
    'skip-github': ['Landing', 'Lands without it'],
    'start-over': ['Starting over', 'Started'],
    pause: ['Pausing', 'Started'],
    resume: ['Resuming', 'Started'],
    stop: ['Stopping', 'Stopped'],
    'machine-pause': ['Pausing', 'Started'],
    'machine-resume': ['Resuming', 'Started'],
    'full-test': ['Starting', 'Started'],
    'full-test-push': ['Starting', 'Started'],
    'release-skip': ['Starting', 'Started'],
    rules: ['Enabling', 'Enabled'],
    depends: ['Removing', 'Removed'],
    'whole-dismiss': ['Dismissing', 'Dismissed'],
    'ask-push': ['Asking', 'Asked'],
    'push-now': ['Pushing', 'Started'],
    'push-stop': ['Stopping', 'Stopped'],
    'push-anyway': ['Pushing', 'Started'],
    'merge-pr': ['Merging', 'Started'],
    standing: ['Saving', 'Saved'],
    part: ['Saving', 'Saved'],
    'undo-auto': ['Undoing', 'Undone'],
    add: ['Adding', 'Added'],
    remove: ['Removing', 'Removed'],
    'card-issue': ['Filing', 'Filed'],
    order: ['Moving', 'Moved'],
    unpin: ['Unpinning', 'Unpinned'],
    unlabel: ['Removing label', 'Removed'],
    now: ['Requesting', 'Accepted'],
    card: ['Saving', 'Saved'],
    'flaky-off': ['Keeping off', 'Kept off'],
    'plugin-dismiss': ['Dismissing', 'Dismissed'],
    'plugin-preview': ['Opening', 'Opened'],
    'plugin-file': ['Filing', 'Filed'],
    'cli-check': ['Checking', 'Checked'],
    'cli-update': ['Updating', 'Started'],
    'notes-save': ['Saving', 'Saved'],
  };
  function verbs(action, args) {
    const a = Array.isArray(args) ? args : [];
    if (action === 'retry') {
      if (a.includes('--fresh')) return VERBS['retry-fresh'];
      if (a.includes('--land')) return VERBS['retry-land'];
    }
    if (action === 'depends') return a.includes('add') ? ['Adding', 'Added'] : ['Removing', 'Removed'];
    if (action === 'test-settings' && a.includes('record-times')) return ['Recording', 'Recorded'];
    if (action === 'release-run') {
      if (a[0] === 'stop') return ['Stopping', 'Stopped'];
      if (a[0] === 'fixcards') return ['Filing', 'Filed'];
      return ['Starting', 'Started'];
    }
    if (action === 'replay') return a.includes('--estimate') ? ['Estimating', 'Estimated'] : ['Starting', 'Started'];
    return VERBS[action] || ['Working', 'Done'];
  }

  function doneLabel(st, count) {
    if (typeof st.done === 'function') return st.done(count);
    if (typeof st.done === 'string' && st.done) return st.done;
    return 'Done';
  }

  function buttonRetryLabel(st, c) {
    const n = Array.isArray(st.retryKeys) && st.customOutcomes ? st.retryKeys.length : c.retryKeys.length;
    if (st.hasRows && c.total > 0 && n > 0 && n < c.total) {
      return `Try the ${n} again`;
    }
    return 'Try again';
  }

  function lostText(st, c) {
    if (st.lostMsg) return st.lostMsg;
    const [doneW] = itemWordsOf(st.itemWords);
    if (c && c.total > 0 && st.hasRows) {
      return `No answer came back. ${c.filed} of ${c.total} are ${doneW}. The Board checks the next snapshot.`;
    }
    if (c && c.total > 0 && c.filed > 0) {
      return `No answer came back. ${c.filed} of ${c.total} done so far. The Board checks the next snapshot.`;
    }
    return 'No answer came back. The Board checks the next snapshot.';
  }

  window.ACT_FEEDBACK_RULES = {
    parseFailedKey,
    itemWordsOf,
    summaryText,
    countsOf,
    classifyPartial,
    hasReloadFiling,
    runningLabel,
    toastTitle,
    verbs,
    doneLabel,
    buttonRetryLabel,
    lostText,
  };
})();
