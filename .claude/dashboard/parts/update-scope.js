// SPDX-License-Identifier: Apache-2.0
// Pure, DOM-free scope table row builders for Conveyor updates (extends window.UPDATE_RULES with scopeRowsOf).
// Loaded immediately after parts/update-rules.js.
(() => {
  'use strict';

  const R = window.UPDATE_RULES;
  const { isObj, nonEmpty, isHex, sameCommit, fmtVersion, shortSha, runningOf, latestOf, workerOf, driftOf, stateOf } = R;

  function launcherScopeAction(l) {
    if (!l || !nonEmpty(l.state) || l.state === 'user-managed') return { label: 'Atomic refresh', tone: 'ok' };
    if (l.state === 'homebrew') return { label: 'Homebrew (left alone)', tone: 'quiet' };
    if (l.state === 'absent') return { label: 'Not found', tone: 'quiet' };
    return { label: 'Unmanaged (left alone)', tone: 'warn' };
  }

  function projectScopeRow(p, runVer, targetVer, targetCommit, blocked, passed) {
    const repo = nonEmpty(p.repo);
    if (p.pinned === true) {
      const ver = fmtVersion(p.release) || shortSha(p.pluginCommit) || 'pinned';
      return { kind: 'project', label: repo, current: ver, target: ver, action: 'Pinned (unchanged)', tone: 'quiet', pinned: true };
    }
    const curVer = fmtVersion(p.release) || shortSha(p.engineCommit) || runVer || '—';
    const refMatch = isObj(p.refused) && isHex(targetCommit) && sameCommit(p.refused.commit, targetCommit);
    if (refMatch) return { kind: 'project', label: repo, current: curVer, target: targetVer || '—', action: 'Pack check failed', tone: 'bad', pinned: false };
    if (blocked) return {
      kind: 'project', label: repo, current: curVer, target: targetVer || '—',
      action: passed ? 'Pre-check passed' : 'Not checked', tone: passed ? 'ok' : 'quiet', pinned: false,
    };
    return { kind: 'project', label: repo, current: curVer, target: targetVer || curVer, action: 'Machine-wide', tone: 'info', pinned: false };
  }

  function boardScopeAction(drift, runVer, blocked) {
    if (!blocked) return { label: 'Install & renew', tone: 'ok' };
    return drift.drift && runVer ? { label: `Behind host (${runVer})`, tone: 'warn' } : { label: 'Untouched', tone: 'quiet' };
  }

  function componentScopeRows(cu, run, targetVer, drift, blocked) {
    const l = isObj(cu.launcher) ? cu.launcher : null;
    const lp = (l && nonEmpty(l.path)) || '~/.local/bin/conveyor';
    const lAct = blocked ? { label: 'Untouched', tone: 'quiet' } : launcherScopeAction(l);
    const bAct = boardScopeAction(drift, run.version, blocked);
    return [
      { kind: 'component', label: run.name ? `conveyor-machine (${run.name})` : 'conveyor-machine', current: run.version || '—', target: targetVer || '—', action: blocked ? 'Staged, untouched' : 'Install & restart', tone: blocked ? 'quiet' : 'ok', pinned: false },
      { kind: 'component', label: 'Board & conveyor-term', current: drift.board.version || run.version || '—', target: targetVer || '—', action: bAct.label, tone: bAct.tone, pinned: false },
      { kind: 'component', label: `default-version & ${lp}`, current: run.version || '—', target: targetVer || '—', action: lAct.label, tone: lAct.tone, pinned: false },
    ];
  }

  function scopeRowsOf(cu) {
    if (!isObj(cu)) return [];
    const run = runningOf(cu), lat = latestOf(cu), w = workerOf(cu), drift = driftOf(cu);
    const blocked = stateOf(cu) === 'blocked';
    const activeW = w && !w.completedAt ? w : null;
    const targetVer = (activeW && activeW.target.version) || (lat ? lat.version : run.version);
    const targetCommit = (activeW && activeW.target.commit) || (lat ? lat.commit : '');
    const rows = componentScopeRows(cu, run, targetVer, drift, blocked);
    const projects = Array.isArray(cu.projects) ? cu.projects.filter((p) => isObj(p) && nonEmpty(p.repo)) : [];
    const passed = blocked && R.isBlockedLive(w, run, lat, R.pinOf(cu)) && w.step > 2;
    projects.forEach((p) => rows.push(projectScopeRow(p, run.version, targetVer, targetCommit, blocked, passed)));
    return rows;
  }

  window.UPDATE_RULES = Object.freeze({ ...R, scopeRowsOf });
})();
