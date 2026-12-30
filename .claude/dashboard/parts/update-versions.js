// SPDX-License-Identifier: Apache-2.0
// Pure, DOM-free version catalog and pin SHA rules for Conveyor updates (extends window.UPDATE_RULES).
// Loaded immediately after parts/update-rules.js.
(() => {
  'use strict';

  const R = window.UPDATE_RULES;
  const { FULL_SHA_RE, isObj, nonEmpty, resolveAdmin, shortSha, fmtVersion, sameCommit, runningOf, pinOf } = R;

  function validatePinSha(raw) {
    const s = nonEmpty(raw).toLowerCase();
    if (!FULL_SHA_RE.test(s)) return { ok: false, error: 'Enter a 40-character hexadecimal commit SHA.' };
    return { ok: true, sha: s };
  }

  function versionActionFor(admin, isRunning, isPinned, isPrevious, fullSha, runningIdx, idx) {
    if (!admin) return null;
    if (isRunning && isPinned) return { kind: 'unpin', label: 'Unpin', primary: false };
    if (isRunning) return fullSha ? { kind: 'pin-current', label: 'Pin here', primary: false } : null;
    if (!fullSha) return null;
    if (isPrevious || (runningIdx >= 0 && idx > runningIdx)) return { kind: 'rollback', label: 'Rollback & pin', primary: false };
    return { kind: 'pin', label: 'Switch & pin', primary: true };
  }

  function versionMatchesQuery(version, commit, notes, q) {
    if (!q) return true;
    return version.toLowerCase().includes(q) || commit.includes(q) || notes.toLowerCase().includes(q);
  }

  // Maps a GET /api/update/versions response to filtered table rows with admin-gated actions.
  function versionsRowsOf(resp, cu, opts = {}) {
    if (!isObj(resp) || !Array.isArray(resp.versions)) return [];
    const admin = resolveAdmin(opts);
    const q = nonEmpty(opts.query).toLowerCase();
    const run = runningOf(cu);
    const pin = pinOf(cu);
    const runningCommit = nonEmpty(resp.running).toLowerCase() || run.commit.toLowerCase();
    const prevCommit = nonEmpty(resp.previous).toLowerCase();
    const rawList = resp.versions.filter((v) => isObj(v) && (nonEmpty(v.commit) || nonEmpty(v.version)));
    const runningIdx = rawList.findIndex((v) => v.running === true || (runningCommit && sameCommit(nonEmpty(v.commit).toLowerCase(), runningCommit)));
    const out = [];
    rawList.forEach((v, idx) => {
      const commit = nonEmpty(v.commit).toLowerCase();
      const version = fmtVersion(v.version) || shortSha(commit);
      const notes = typeof v.notes === 'string' ? v.notes.trim() : '';
      if (!versionMatchesQuery(version, commit, notes, q)) return;
      const isRunning = idx === runningIdx;
      const isPinned = Boolean(v.pinned === true || (pin && pin.commit && sameCommit(commit, pin.commit.toLowerCase())));
      const isPrevious = Boolean(v.previous === true || (prevCommit && sameCommit(commit, prevCommit)));
      const action = versionActionFor(admin, isRunning, isPinned, isPrevious, FULL_SHA_RE.test(commit), runningIdx, idx);
      out.push({ version, rawVersion: nonEmpty(v.version), commit, shortCommit: shortSha(commit), local: v.local === true, isRunning, isPinned, isPrevious, notes, action });
    });
    return out;
  }

  function previousVersionOf(cu, versionsData) {
    if (isObj(versionsData) && Array.isArray(versionsData.versions)) {
      const prevCommit = nonEmpty(versionsData.previous).toLowerCase();
      const row = versionsData.versions.find((v) => isObj(v) && (v.previous === true || (prevCommit && sameCommit(nonEmpty(v.commit).toLowerCase(), prevCommit))));
      if (row) {
        const commit = nonEmpty(row.commit).toLowerCase();
        return { version: fmtVersion(row.version) || shortSha(commit), rawVersion: nonEmpty(row.version), commit, shortCommit: shortSha(commit) };
      }
    }
    return null;
  }

  window.UPDATE_RULES = Object.freeze({ ...R, validatePinSha, versionsRowsOf, previousVersionOf });
})();
