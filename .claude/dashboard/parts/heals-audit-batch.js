// SPDX-License-Identifier: Apache-2.0
// Pure batch progress and compact receipt state shared by all Code Audits (no DOM access).
// Loaded right before parts/heals-audit-actions.js (panels/index.js).
window.DASH_APP.auditBatch = (() => {
  'use strict';
  const RANK = { saved: 1, held: 2, queued: 2, 'queue-failed': 3 };

  function create({ repo, groups, allIds, entries, skippedUnfileable = 0, prev = null }) {
    const confirmed = new Map();
    if (prev?.confirmed) {
      for (const [id, c] of prev.confirmed.entries()) confirmed.set(id, { ...c });
    }
    const ids = prev && prev.allIds?.length ? Array.from(new Set([...prev.allIds, ...allIds])) : allIds.slice();
    const entryMap = new Map(prev?.entries ? prev.entries : []);
    for (const [id, e] of entries.entries()) entryMap.set(id, e);
    return {
      repo,
      allIds: ids,
      entries: entryMap,
      groups: groups.map((g, index) => ({ index, scanId: g.scanId, mode: g.mode, ids: g.entries.map((e) => e.item.pairId) })),
      activeGroup: groups.length ? 0 : -1,
      phase: 'run',
      skippedUnfileable: skippedUnfileable || prev?.skippedUnfileable || 0,
      confirmed,
      failed: new Map(),
      unsent: new Set(),
      extraQueueErrors: new Set(prev?.extraQueueErrors || []),
      extraFileErrors: new Set(prev?.extraFileErrors || []),
      readError: '',
      dismissed: false,
      active: true,
      readAttempts: 0,
      nextReadAt: 0,
      readBackoff: 2000,
    };
  }

  function recordConfirmed(batch, pairId, ref, status, extra = {}) {
    if (!batch || !pairId) return false;
    const cleanRef = typeof ref === 'string' ? ref.trim() : '';
    const nextStatus = Object.hasOwn(RANK, status) ? status : 'saved';
    const cur = batch.confirmed.get(pairId);
    const keepRef = cleanRef || cur?.ref || '';
    if (!keepRef && !cur) return false;
    const nextRank = RANK[nextStatus] || 1;
    const curRank = cur ? (RANK[cur.status] || 1) : 0;
    const mergedStatus = cur
      ? (nextRank > curRank ? nextStatus : cur.status)
      : nextStatus;
    const mergedReason = mergedStatus === 'queue-failed' ? (extra.reason || cur?.reason || '') : '';
    const mergedUrl = extra.url || cur?.url || '';
    const mergedMode = extra.mode || cur?.mode || batch.entries.get(pairId)?.mode || 'queue';
    const changed = !cur || cur.ref !== keepRef || cur.status !== mergedStatus || cur.reason !== mergedReason || cur.url !== mergedUrl;
    batch.confirmed.set(pairId, {
      ref: keepRef,
      status: mergedStatus,
      mode: mergedMode,
      ...(mergedUrl ? { url: mergedUrl } : {}),
      ...(mergedReason ? { reason: mergedReason } : {}),
    });
    batch.failed.delete(pairId);
    batch.unsent.delete(pairId);
    return changed;
  }

  function recordFailed(batch, pairId, reason) {
    if (!batch || !pairId || batch.confirmed.has(pairId)) return false;
    batch.unsent.delete(pairId);
    batch.failed.set(pairId, { reason: String(reason || 'Filing failed.') });
    return true;
  }

  function recordUnsent(batch, pairId) {
    if (!batch || !pairId || batch.confirmed.has(pairId) || batch.failed.has(pairId)) return false;
    batch.unsent.add(pairId);
    return true;
  }

  function recordExtraQueueError(batch, msg) {
    const clean = typeof msg === 'string' ? msg.trim() : '';
    if (!batch || !clean) return false;
    if (!batch.extraQueueErrors) batch.extraQueueErrors = new Set();
    batch.extraQueueErrors.add(clean);
    return true;
  }

  function recordExtraFileError(batch, msg) {
    const clean = typeof msg === 'string' ? msg.trim() : '';
    if (!batch || !clean) return false;
    if (!batch.extraFileErrors) batch.extraFileErrors = new Set();
    batch.extraFileErrors.add(clean);
    return true;
  }

  function queueErrors(batch) {
    if (!batch) return [];
    const seen = new Set();
    for (const pairId of batch.allIds) {
      const c = batch.confirmed.get(pairId);
      if (c?.status === 'queue-failed' && c.reason) seen.add(c.reason);
    }
    if (batch.extraQueueErrors) for (const msg of batch.extraQueueErrors) if (msg) seen.add(msg);
    return Array.from(seen);
  }

  function filingErrors(batch) {
    if (!batch) return [];
    const seen = new Set();
    for (const pairId of batch.allIds) {
      if (batch.confirmed.has(pairId)) continue;
      const f = batch.failed.get(pairId);
      if (f?.reason) seen.add(f.reason);
    }
    if (batch.extraFileErrors) for (const msg of batch.extraFileErrors) if (msg) seen.add(msg);
    return Array.from(seen);
  }

  function failReason(batch, sum, plural, skip = '') {
    const notes = [];
    if (sum.confirmed) notes.push(totalsText(sum, plural));
    notes.push(...queueErrors(batch), ...filingErrors(batch));
    return `${notes.join('. ') || headline(batch, sum, plural)}${skip}`;
  }

  function reconcileLive(batch, readRef) {
    if (!batch || typeof readRef !== 'function') return [];
    const added = [];
    for (const pairId of batch.allIds) {
      const live = readRef(pairId);
      if (live && live.state === 'filed' && live.ref) {
        const had = batch.confirmed.has(pairId);
        recordConfirmed(batch, pairId, live.ref, 'saved', { url: live.url });
        if (!had) added.push(pairId);
      }
    }
    return added;
  }

  function outstandingIds(batch, candidateIds) {
    const src = Array.isArray(candidateIds) ? candidateIds : (batch?.allIds || []);
    return src.filter((id) => !batch?.confirmed?.has(id));
  }

  function summarize(batch) {
    const byRef = new Map();
    const unlinked = [];
    let queued = 0, held = 0, savedOnly = 0, queueFailed = 0, failed = 0, unsent = 0, pending = 0;
    for (const pairId of batch.allIds) {
      const c = batch.confirmed.get(pairId);
      if (c) {
        if (c.status === 'queued') queued += 1;
        else if (c.status === 'held') held += 1;
        else if (c.status === 'queue-failed') queueFailed += 1;
        else savedOnly += 1;
        if (c.ref) {
          let row = byRef.get(c.ref);
          if (!row) { row = { ref: c.ref, count: 0, statuses: new Set(), url: c.url || '', reason: '' }; byRef.set(c.ref, row); }
          row.count += 1;
          row.statuses.add(c.status);
          if (!row.url && c.url) row.url = c.url;
          if (c.reason && !row.reason) row.reason = c.reason;
        } else {
          unlinked.push({ ref: '', count: 1, status: c.status, url: '', reason: c.reason || '' });
        }
      } else if (batch.failed.has(pairId)) failed += 1;
      else if (batch.unsent.has(pairId)) unsent += 1;
      else pending += 1;
    }
    const cards = Array.from(byRef.values(), (row) => {
      const st = row.statuses;
      const status = st.has('queue-failed') ? 'queue-failed'
        : st.size === 1 && st.has('queued') ? 'queued'
        : st.size === 1 && st.has('held') ? 'held'
        : 'saved';
      return { ref: row.ref, count: row.count, status, url: row.url, reason: row.reason };
    }).concat(unlinked);
    const issueCount = cards.filter((c) => c.ref.startsWith('#')).length;
    return {
      total: batch.allIds.length,
      confirmed: batch.confirmed.size,
      queued, held, savedOnly, queueFailed, failed, unsent, pending,
      cards, uniqueCards: cards.length, issueCount,
    };
  }

  function progressNote(batch) {
    if (!batch || batch.phase !== 'run' || batch.groups.length <= 1 || batch.activeGroup < 0) return '';
    return `group ${batch.activeGroup + 1} of ${batch.groups.length}`;
  }

  function totalsText(sum, plural) {
    const base = `${plural(sum.confirmed, 'finding', 'findings')} filed in ${plural(sum.uniqueCards, 'card', 'cards')}`;
    return sum.issueCount > 0 ? `${base} · ${plural(sum.issueCount, 'issue', 'issues')}` : base;
  }

  function headline(batch, sum, plural) {
    const skip = batch.skippedUnfileable ? ` (${plural(batch.skippedUnfileable, 'finding', 'findings')} skipped: no card number)` : '';
    if (batch.phase === 'run') {
      const note = progressNote(batch);
      if (note) return `Filing ${note} · ${sum.confirmed} of ${sum.total} saved`;
      return sum.confirmed > 0 ? `Filing · ${sum.confirmed} of ${sum.total} saved` : `Filing ${plural(sum.total, 'finding', 'findings')}…`;
    }
    if (batch.phase === 'ok') {
      const verb = sum.queued === sum.confirmed && sum.confirmed > 0 ? 'queued'
        : sum.held === sum.confirmed && sum.confirmed > 0 ? 'held' : 'filed';
      const base = `${plural(sum.confirmed, 'finding', 'findings')} ${verb} in ${plural(sum.uniqueCards, 'card', 'cards')}`;
      return `${base}${sum.issueCount > 0 ? ` · ${plural(sum.issueCount, 'issue', 'issues')}` : ''}${skip}`;
    }
    const parts = [];
    if (sum.queued) parts.push(`${sum.queued} queued`);
    if (sum.held) parts.push(`${sum.held} held`);
    if (sum.savedOnly) parts.push(`${sum.savedOnly} saved`);
    if (sum.queueFailed) parts.push(`${sum.queueFailed} not queued`);
    if (sum.failed) parts.push(`${sum.failed} not filed`);
    if (sum.unsent) parts.push(`${sum.unsent} not sent`);
    return `${parts.join(', ') || 'No findings filed'}${skip}`;
  }

  const STATUS_LABEL = { queued: 'queued', held: 'held', saved: 'saved', 'queue-failed': 'not queued' };
  function refsLine(sum, plural, showState = false) {
    if (!sum.cards.length) return '';
    return sum.cards.map((c) => {
      const label = showState ? `, ${STATUS_LABEL[c.status] || 'saved'}` : (c.status === 'queue-failed' ? ', not queued' : '');
      return `${c.ref} (${plural(c.count, 'finding', 'findings')}${label})`;
    }).join(', ');
  }

  function outcomesMap(batch) {
    const out = new Map();
    const activeIds = batch.phase === 'run' && batch.activeGroup >= 0
      ? new Set(batch.groups[batch.activeGroup]?.ids || []) : null;
    for (const pairId of batch.allIds) {
      const c = batch.confirmed.get(pairId);
      if (c) {
        if (c.status === 'queued') out.set(pairId, { state: 'filed', ref: c.ref, url: c.url, doneChip: 'Queued', tone: 'ok' });
        else if (c.status === 'held') out.set(pairId, { state: 'filed', ref: c.ref, url: c.url, doneChip: 'Held', tone: 'info' });
        else if (c.status === 'queue-failed') out.set(pairId, { state: 'filed', ref: c.ref, url: c.url, doneChip: 'Not queued', tone: 'warn', reason: c.reason });
        else out.set(pairId, { state: 'filed', ref: c.ref, url: c.url, doneChip: 'Saved', tone: 'quiet' });
      } else if (batch.failed.has(pairId)) {
        out.set(pairId, { state: 'not-filed', reason: batch.failed.get(pairId).reason });
      } else if (batch.unsent.has(pairId)) {
        out.set(pairId, { state: 'not-sent' });
      } else if (activeIds && activeIds.has(pairId)) {
        out.set(pairId, { state: 'filing' });
      } else {
        out.set(pairId, { state: 'waiting' });
      }
    }
    return out;
  }

  function refsObject(batch) {
    const out = {};
    for (const [id, c] of batch.confirmed.entries()) if (c.ref) out[id] = { ref: c.ref, ...(c.url ? { url: c.url } : {}) };
    return out;
  }

  return {
    create, recordConfirmed, recordFailed, recordUnsent, recordExtraQueueError, recordExtraFileError,
    reconcileLive, outstandingIds, queueErrors, filingErrors, failReason,
    summarize, progressNote, totalsText, headline, refsLine, outcomesMap, refsObject,
  };
})();
