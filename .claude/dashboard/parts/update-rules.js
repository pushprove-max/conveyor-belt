// SPDX-License-Identifier: Apache-2.0
// Pure, DOM-free Conveyor update rules for Control Tower v2 (window.UPDATE_RULES).
// Computes admin gating, two-machine drift, update state, alert-strip banner descriptors,
// Machine Pulse pip state, and Machine Pulse version block descriptors from conveyorUpdate.
(() => {
  'use strict';

  const HEX_RE = /^[0-9a-f]{7,64}$/;
  const FULL_SHA_RE = /^[0-9a-f]{40}$/;
  const VER_NUM_RE = /^[0-9]+\.[0-9]+\.[0-9]+/;
  const APPLY_STATES = new Set(['staging', 'precheck', 'applying', 'verifying']);
  const BLOCKED_STATES = new Set(['blocked', 'failed']);
  const MUTATING_ACTS = new Set(['check', 'apply-idle', 'apply-now', 'cancel', 'retry', 'sync-board', 'unpin', 'hide']);

  const isObj = (v) => Boolean(v && typeof v === 'object' && !Array.isArray(v));
  const nonEmpty = (v) => (typeof v === 'string' && v.trim() ? v.trim() : '');
  const isHex = (v) => typeof v === 'string' && HEX_RE.test(v);

  // Strict fail-closed admin check from /me account object.
  const isAdmin = (me) => Boolean(isObj(me) && me.role === 'admin');

  function shortSha(sha) {
    const s = nonEmpty(sha).toLowerCase();
    return HEX_RE.test(s) ? s.slice(0, 7) : '';
  }

  function fmtVersion(v) {
    const s = nonEmpty(v);
    if (!s) return '';
    if (FULL_SHA_RE.test(s.toLowerCase())) return s.toLowerCase().slice(0, 7);
    return VER_NUM_RE.test(s) ? `v${s}` : s;
  }

  function sameCommit(a, b) {
    if (!isHex(a) || !isHex(b)) return false;
    return a.startsWith(b) || b.startsWith(a);
  }

  function channelLabel(ch) {
    return ch === 'main' ? 'Main' : 'Stable releases';
  }

  function opVerb(kind) {
    if (kind === 'rollback') return 'Rolling back';
    if (kind === 'pin') return 'Switching and pinning';
    return 'Updating';
  }

  function pinOf(cu) {
    if (!isObj(cu)) return null;
    const raw = isObj(cu.pin) ? cu.pin : (isObj(cu.policy) && isObj(cu.policy.pin) ? cu.policy.pin : null);
    if (!raw) return null;
    const version = fmtVersion(raw.version) || shortSha(raw.commit);
    const commit = nonEmpty(raw.commit);
    if (!version && !commit) return null;
    return {
      version,
      commit,
      at: nonEmpty(raw.at),
      by: nonEmpty(raw.by),
      reason: nonEmpty(raw.reason),
    };
  }

  function runningOf(cu) {
    const cur = isObj(cu && cu.current) ? cu.current : {};
    const host = isObj(cu && cu.host) ? cu.host : {};
    const version = fmtVersion(host.version) || fmtVersion(cur.version) || shortSha(host.commit) || shortSha(cur.machineCommit) || shortSha(cur.commit);
    const commit = nonEmpty(host.commit) || nonEmpty(cur.machineCommit) || nonEmpty(cur.commit);
    return { version, commit, name: nonEmpty(host.name) };
  }

  function latestOf(cu) {
    const lat = isObj(cu && cu.latest) ? cu.latest : null;
    if (!lat) return null;
    const commit = nonEmpty(lat.commit);
    const version = fmtVersion(lat.version) || shortSha(commit);
    if (!version && !commit) return null;
    return {
      version,
      rawVersion: nonEmpty(lat.version),
      commit,
      publishedAt: nonEmpty(lat.publishedAt),
      url: nonEmpty(lat.url),
      notes: typeof lat.notes === 'string' ? lat.notes : '',
    };
  }

  function hasUpdate(cu) {
    if (!isObj(cu)) return false;
    const lat = latestOf(cu);
    if (!lat) return false;
    const run = runningOf(cu);
    if (isHex(lat.commit) && isHex(run.commit)) return !sameCommit(lat.commit, run.commit);
    if (lat.version && run.version) return lat.version !== run.version;
    return Boolean(lat.commit || lat.version);
  }

  function refusedProjectOf(cu, targetCommit) {
    if (!isObj(cu) || !Array.isArray(cu.projects) || !isHex(targetCommit)) return null;
    for (const p of cu.projects) {
      if (!isObj(p) || !isObj(p.refused)) continue;
      if (sameCommit(p.refused.commit, targetCommit)) {
        return {
          repo: nonEmpty(p.repo),
          reason: nonEmpty(p.refused.reason),
          commit: nonEmpty(p.refused.commit),
        };
      }
    }
    return null;
  }

  function isSkippedTag(skipped, lat) {
    const sk = nonEmpty(skipped);
    if (!sk || !lat) return false;
    const normSk = fmtVersion(sk);
    return sk === lat.rawVersion || normSk === lat.version || (isHex(lat.commit) && sameCommit(sk.toLowerCase(), lat.commit));
  }

  function policyOf(cu) {
    const pol = isObj(cu && cu.policy) ? cu.policy : {};
    const mode = pol.mode === 'notify' || pol.mode === 'off' || pol.mode === 'auto' ? pol.mode : 'auto';
    const channel = pol.channel === 'main' || pol.channel === 'releases'
      ? pol.channel
      : (cu && cu.channel === 'main' ? 'main' : 'releases');
    const when = pol.when === 'window' ? 'window' : 'idle';
    const windowUtc = nonEmpty(pol.windowUtc);
    return { mode, channel, when, windowUtc };
  }

  function activeCardsOf(cu, opts) {
    if (opts && Number.isInteger(opts.activeCards) && opts.activeCards >= 0) return opts.activeCards;
    if (isObj(cu && cu.activity) && Number.isInteger(cu.activity.activeCards) && cu.activity.activeCards >= 0) return cu.activity.activeCards;
    if (isObj(cu && cu.worker) && Array.isArray(cu.worker.busyCards)) return cu.worker.busyCards.length;
    return 0;
  }

  function releaseRunningOf(cu, opts) {
    if (opts && typeof opts.releaseRun === 'boolean') return opts.releaseRun;
    return Boolean(isObj(cu && cu.activity) && cu.activity.releaseRunning === true);
  }

  // Two-machine drift between build host and this Board.
  function driftOf(cu) {
    if (!isObj(cu)) {
      return {
        drift: false,
        versionMismatch: false,
        commitMismatch: false,
        host: { name: '', version: '', commit: '' },
        board: { version: '', commit: '' },
        summary: '',
      };
    }
    const hRaw = isObj(cu.host) ? cu.host : {};
    const bRaw = isObj(cu.board) ? cu.board : {};
    const host = {
      name: nonEmpty(hRaw.name),
      version: fmtVersion(hRaw.version),
      commit: nonEmpty(hRaw.commit),
    };
    const board = {
      version: fmtVersion(bRaw.version),
      commit: nonEmpty(bRaw.commit),
    };
    const versionMismatch = Boolean(host.version && board.version && host.version !== board.version);
    const commitMismatch = Boolean(isHex(host.commit) && isHex(board.commit) && !sameCommit(host.commit, board.commit));
    const drift = versionMismatch || commitMismatch || cu.drift === true;
    let summary = '';
    if (drift) {
      const hName = host.name || 'build host';
      if (host.version && board.version && host.version !== board.version) {
        summary = `Board runs \`${board.version}\` while \`${hName}\` runs \`${host.version}\`.`;
      } else if (isHex(host.commit) && isHex(board.commit) && !sameCommit(host.commit, board.commit)) {
        summary = `Board runs \`${shortSha(board.commit)}\` while \`${hName}\` runs \`${shortSha(host.commit)}\`.`;
      } else {
        summary = `Board and \`${hName}\` run different Conveyor builds.`;
      }
    }
    return { drift, versionMismatch, commitMismatch, host, board, summary };
  }

  function workerOf(cu) {
    const w = isObj(cu && cu.worker) ? cu.worker : null;
    if (!w) return null;
    const state = nonEmpty(w.state).toLowerCase();
    const kind = nonEmpty(w.kind).toLowerCase() || 'update';
    const step = Number.isInteger(w.step) && w.step >= 1 && w.step <= 5 ? w.step : 0;
    const target = isObj(w.target) ? { version: fmtVersion(w.target.version) || shortSha(w.target.commit), commit: nonEmpty(w.target.commit) } : { version: '', commit: '' };
    const from = isObj(w.from) ? { version: fmtVersion(w.from.version) || shortSha(w.from.commit), commit: nonEmpty(w.from.commit) } : { version: '', commit: '' };
    const busyCards = Array.isArray(w.busyCards) ? w.busyCards.filter((c) => typeof c === 'string' && c.trim()).map((c) => c.trim()) : [];
    return {
      state,
      kind,
      step,
      target,
      from,
      busyCards,
      error: nonEmpty(w.error),
      completedAt: nonEmpty(w.completedAt),
      autoPin: w.autoPin === true,
    };
  }

  function targetMatches(a, b) {
    if (!a || !b) return false;
    if (isHex(a.commit) && isHex(b.commit)) return sameCommit(a.commit, b.commit);
    return Boolean(a.version && b.version && a.version === b.version);
  }

  // A completed blocked/failed worker stays in self-update.json until the next run, so ignore it
  // once superseded by a pin, already running, or replaced by a newer release target.
  function isBlockedLive(w, run, lat, pin) {
    if (!w || !BLOCKED_STATES.has(w.state)) return false;
    if (!w.completedAt) return true;
    if (pin) {
      if (targetMatches(w.target, pin)) return false;
      const pinTs = pin.at ? Date.parse(pin.at) : NaN;
      const doneTs = Date.parse(w.completedAt);
      if (!(Number.isFinite(pinTs) && Number.isFinite(doneTs) && pinTs < doneTs)) return false;
    }
    if (targetMatches(w.target, run)) return false;
    if (w.kind === 'update' && (w.target.commit || w.target.version) && lat && !targetMatches(w.target, lat)) return false;
    return true;
  }

  function stateOf(cu) {
    if (!isObj(cu)) return 'none';
    const w = workerOf(cu);
    if (w && !w.completedAt && APPLY_STATES.has(w.state)) return 'applying';
    if (w && !w.completedAt && w.state === 'draining') return 'draining';
    const run = runningOf(cu);
    const lat = latestOf(cu);
    const pin = pinOf(cu);
    if (isBlockedLive(w, run, lat, pin)) return 'blocked';
    const upd = hasUpdate(cu);
    if (upd && lat && (refusedProjectOf(cu, lat.commit) || cu.autoSkipReason === 'refused')) return 'blocked';
    if (pin) return 'pinned';
    const pol = policyOf(cu);
    if (pol.mode === 'off') return 'off';
    if (upd) return pol.mode === 'notify' ? 'available' : 'scheduled';
    return 'uptodate';
  }

  function stepText(step, targetVer, hostName) {
    const tv = targetVer ? `\`${targetVer}\`` : 'target version';
    const hn = hostName ? ` (\`${hostName}\`)` : '';
    const map = {
      1: `Staging and verifying ${tv} read-only tree.`,
      2: `Checking packs and hooks under ${tv}.`,
      3: 'Draining active cards.',
      4: `Restarting \`conveyor-machine\`${hn}, \`~/.local/bin/conveyor\`, and Board.`,
      5: 'Checking services and preparing reload.',
    };
    return map[step] || 'Finishing update.';
  }

  function resolveAdmin(opts) {
    if (opts && typeof opts.isAdmin === 'boolean') return opts.isAdmin;
    return isAdmin(opts ? opts.me : null);
  }

  function filterActions(actions, admin) {
    return actions.filter((a) => admin || !MUTATING_ACTS.has(a.id));
  }

  function cleanReason(reason) {
    const r = nonEmpty(reason).replace(/\.+$/, '');
    return r;
  }

  function pinnedBanner(s) {
    const pinKey = `pin:${s.pin.commit || s.pin.version}`;
    if (s.snoozed && (s.snoozed === pinKey || s.snoozed === s.pin.version)) return null;
    const avail = hasUpdate(s.cu) && s.lat && s.lat.version ? ` (\`${s.lat.version}\` is available)` : '';
    const shaPart = s.pin.commit ? ` (\`${shortSha(s.pin.commit)}\`)` : '';
    const reasonPart = s.pin.reason ? ` Reason: ${cleanReason(s.pin.reason)}.` : '';
    return {
      visible: true,
      tone: 'info',
      state: 'pinned',
      chipLabel: `Pinned at ${s.pin.version}`,
      chipTone: 'purple',
      spinner: false,
      text: `Machine-wide pin active${shaPart}. Auto-update is paused${avail}.${reasonPart}`,
      actions: filterActions([
        { id: 'versions', label: 'Versions & Rollback', primary: false },
        { id: 'unpin', label: 'Unpin & resume', primary: true },
        { id: 'hide', label: 'Hide', primary: false },
      ], s.admin),
      readonlyNote: s.admin ? null : 'Admin only',
      dismissKey: pinKey,
    };
  }

  function applyingBanner(s) {
    const tVer = s.w.target.version || (s.lat ? s.lat.version : '');
    const verb = opVerb(s.w.kind);
    return {
      visible: true,
      tone: 'info',
      state: 'applying',
      chipLabel: tVer ? `${verb} to ${tVer}` : verb,
      chipTone: 'info',
      spinner: true,
      text: `Step ${s.w.step || 1} of 5: ${stepText(s.w.step || 1, tVer, s.run.name)}`,
      actions: [{ id: 'progress', label: 'View progress', primary: false }],
      readonlyNote: null,
      dismissKey: null,
    };
  }

  function drainWaitText(s) {
    if (s.relRun) return 'Waiting for the active release run to finish.';
    if (s.w.busyCards.length > 0) {
      const list = s.w.busyCards.map((c) => `\`${c}\``).join(', ');
      return `Waiting for ${s.w.busyCards.length} running ${s.w.busyCards.length === 1 ? 'card' : 'cards'} (${list}) to finish.`;
    }
    if (s.activeN > 0) return `Waiting for ${s.activeN} running ${s.activeN === 1 ? 'card' : 'cards'} to finish.`;
    return 'Waiting for the belt to clear.';
  }

  function drainingBanner(s) {
    const tVer = s.w.target.version || (s.lat ? s.lat.version : '');
    const verb = opVerb(s.w.kind);
    const nowLabel = s.w.kind === 'rollback' ? 'Rollback now' : 'Update now';
    return {
      visible: true,
      tone: 'info',
      state: 'draining',
      chipLabel: tVer ? `${verb} to ${tVer}` : verb,
      chipTone: 'info',
      spinner: false,
      text: `${drainWaitText(s)} No new cards will start.`,
      actions: filterActions([
        { id: 'details', label: 'Details', primary: false },
        { id: 'apply-now', label: nowLabel, primary: false, disabled: s.relRun, title: s.relRun ? 'Cannot restart during a release run' : '' },
        { id: 'cancel', label: 'Cancel', primary: false },
      ], s.admin),
      readonlyNote: s.admin ? null : 'Admin only',
      dismissKey: null,
    };
  }

  function blockedMsg(tVer, ref, errText, runVer, drift) {
    let msg;
    if (ref && ref.repo) msg = `Conveyor \`${tVer}\` failed check on \`${ref.repo}\`.`;
    else if (errText) msg = `Conveyor \`${tVer}\` stopped: ${cleanReason(errText)}.`;
    else msg = `Conveyor \`${tVer}\` was blocked before restart.`;
    if (runVer) msg += ` Build host stayed on \`${runVer}\`.`;
    if (drift.drift && drift.board.version) msg += ` Board is on \`${drift.board.version}\` (mismatch).`;
    return msg;
  }

  function blockedBanner(s) {
    const workerBlocked = isBlockedLive(s.w, s.run, s.lat, s.pin);
    const tVer = (workerBlocked && s.w.target.version) || (s.lat ? s.lat.version : 'update');
    const ref = s.lat ? refusedProjectOf(s.cu, s.lat.commit) : null;
    const errText = workerBlocked ? s.w.error : '';
    const syncLabel = s.run.version ? `Sync Board to ${s.run.version}` : 'Sync Board';
    return {
      visible: true,
      tone: 'bad',
      state: 'blocked',
      chipLabel: 'Update blocked',
      chipTone: 'bad',
      spinner: false,
      text: blockedMsg(tVer, ref, errText, s.run.version, s.drift),
      actions: filterActions([
        { id: 'details', label: 'View details', primary: true },
        ...(s.drift.drift ? [{ id: 'sync-board', label: syncLabel, primary: false }] : []),
        { id: 'retry', label: 'Retry', primary: false },
      ], s.admin),
      readonlyNote: s.admin ? null : 'Admin only',
      dismissKey: null,
    };
  }

  function scheduledTiming(pol, activeN) {
    if (pol.when === 'window' && pol.windowUtc) {
      return ` Auto-update is scheduled for quiet window \`${pol.windowUtc} UTC\`.`;
    }
    if (activeN > 0) {
      return ` Auto-update will drain ${activeN} running ${activeN === 1 ? 'card' : 'cards'} and update when idle.`;
    }
    return ' Auto-update is ready. The belt is idle.';
  }

  function scheduledBanner(s, state) {
    if (!s.lat || isSkippedTag(s.cu.skipped, s.lat) || isSkippedTag(s.snoozed, s.lat)) return null;
    const isAuto = state === 'scheduled';
    const sched = isAuto ? scheduledTiming(s.pol, s.activeN) : ' Manual update required (mode: Notify only).';
    const runPart = s.run.version ? `running \`${s.run.version}\`, ` : '';
    return {
      visible: true,
      tone: 'info',
      state,
      chipLabel: isAuto ? 'Auto-update scheduled' : 'Update available',
      chipTone: 'info',
      spinner: false,
      text: `Conveyor \`${s.lat.version}\` is out (${runPart}${channelLabel(s.pol.channel)}).${sched}`,
      actions: filterActions([
        { id: 'whats-new', label: "What's new", primary: false },
        { id: 'apply-idle', label: s.activeN > 0 ? 'Drain & update' : 'Update now', primary: true },
        { id: 'hide', label: 'Hide', primary: false },
      ], s.admin),
      readonlyNote: s.admin ? null : 'Admin only',
      dismissKey: s.lat.rawVersion || s.lat.version || s.lat.commit,
    };
  }

  // Computes the #alert-strip Conveyor update row descriptor from conveyorUpdate.
  function bannerOf(cu, opts = {}) {
    const hidden = { visible: false, tone: 'info', state: 'none', chipLabel: '', chipTone: 'info', spinner: false, text: '', actions: [], readonlyNote: null, dismissKey: null };
    if (!isObj(cu)) return hidden;
    const state = stateOf(cu);
    if (state === 'none' || state === 'uptodate' || state === 'off') return { ...hidden, state };
    const s = {
      cu,
      admin: resolveAdmin(opts),
      run: runningOf(cu),
      lat: latestOf(cu),
      pin: pinOf(cu),
      pol: policyOf(cu),
      w: workerOf(cu),
      drift: driftOf(cu),
      activeN: activeCardsOf(cu, opts),
      relRun: releaseRunningOf(cu, opts),
      snoozed: nonEmpty(opts.snoozedVer),
    };
    const builders = {
      pinned: () => (s.pin ? pinnedBanner(s) : null),
      applying: () => (s.w ? applyingBanner(s) : null),
      draining: () => (s.w ? drainingBanner(s) : null),
      blocked: () => blockedBanner(s),
    };
    const built = builders[state] ? builders[state]() : scheduledBanner(s, state);
    return built || { ...hidden, state };
  }

  // Computes the #pill-pulse pip descriptor (null when no pip should show).
  function pulsePipOf(cu) {
    if (!isObj(cu)) return null;
    const state = stateOf(cu);
    const drift = driftOf(cu);
    const w = workerOf(cu);
    const pin = pinOf(cu);
    const lat = latestOf(cu);

    if (state === 'blocked') return { label: 'Update blocked', tone: 'bad', spinner: false, dotTone: 'warn' };
    if (state === 'applying' && w) return { label: `${w.step || 1}/5`, tone: 'info', spinner: true, dotTone: null };
    if (state === 'draining' && w) {
      const tVer = w.target.version || (lat ? lat.version : '');
      return { label: tVer ? `Draining → ${tVer}` : 'Draining', tone: 'info', spinner: false, dotTone: null };
    }
    if (state === 'pinned' && pin) return { label: `Pinned ${pin.version}`, tone: 'purple', spinner: false, dotTone: null };
    if (state === 'scheduled' || state === 'available') {
      return lat && lat.version ? { label: lat.version, tone: 'info', spinner: false, dotTone: null } : null;
    }
    if (drift.drift) return { label: 'Drift', tone: 'warn', spinner: false, dotTone: 'warn' };
    return null;
  }

  function pulseVerChip(state, pin, drift, w, lat, run, upd) {
    if (state === 'pinned' && pin) return { label: `Pinned (${pin.version})`, tone: 'purple', spinner: false };
    if (state === 'blocked') return { label: drift.drift ? 'Blocked · Drift' : 'Blocked', tone: 'bad', spinner: false };
    if (state === 'draining' && w) return { label: `Draining → ${w.target.version || (lat ? lat.version : '')}`.trim(), tone: 'info', spinner: false };
    if (state === 'applying' && w) return { label: `${opVerb(w.kind)}…`, tone: 'info', spinner: true };
    if (upd && lat && state !== 'off') return { label: `${lat.version} available`, tone: 'info', spinner: false };
    if (drift.drift) return { label: 'Host / Board drift', tone: 'warn', spinner: false };
    return { label: run.version ? `Up to date (${run.version})` : 'Up to date', tone: 'ok', spinner: false };
  }

  function pulseVersionLine(cu, drift, run) {
    const isTwoMachine = Boolean(drift.host.name && drift.board.version && (drift.drift || drift.host.version || (cu.current && cu.current.source === 'install')));
    if (drift.board.version && drift.host.version && isTwoMachine) {
      return `Host: \`${drift.host.version}\` · Board: \`${drift.board.version}\``;
    }
    if (run.version) {
      return `Installed: \`${run.version}\`${run.commit ? ` (\`${shortSha(run.commit)}\`)` : ''}`;
    }
    return 'Installed version not read.';
  }

  function pulsePolicyLabel(pin, pol) {
    if (pin) return `Pinned · ${pin.version}`;
    if (pol.mode === 'auto') return `Auto · ${pol.when === 'window' && pol.windowUtc ? `${pol.windowUtc} UTC` : 'when idle'}`;
    return pol.mode === 'notify' ? 'Notify only' : 'Off';
  }

  function pulseActions(pin, drift, run, upd, admin, checking) {
    const syncLabel = run.version ? `Sync Board to ${run.version}` : 'Sync Board';
    const detailLabel = upd && !pin ? (admin ? 'Update / Rollback' : 'Details') : 'Versions & Rollback';
    return filterActions([
      ...(pin ? [{ id: 'unpin', label: 'Unpin', primary: false }] : []),
      ...(!pin ? [{ id: 'check', label: checking ? 'Checking…' : 'Check now', primary: false, disabled: checking }] : []),
      ...(drift.drift ? [{ id: 'sync-board', label: syncLabel, primary: false }] : []),
      { id: 'versions', label: detailLabel, primary: Boolean(upd && admin && !pin) },
    ], admin);
  }

  // Computes the Conveyor version block descriptor for #pulse-pop.
  function pulseBlockOf(cu, opts = {}) {
    if (!isObj(cu)) return null;
    const state = stateOf(cu);
    const admin = resolveAdmin(opts);
    const run = runningOf(cu);
    const lat = latestOf(cu);
    const pin = pinOf(cu);
    const pol = policyOf(cu);
    const w = workerOf(cu);
    const drift = driftOf(cu);
    const checking = opts.checking === true;
    const upd = hasUpdate(cu);
    const checkedPart = typeof opts.checkedAgo === 'string' && opts.checkedAgo
      ? `Checked ${opts.checkedAgo}`
      : (nonEmpty(cu.checkedAt) ? 'Checked recently' : 'Not checked yet');
    return {
      state,
      verChip: pulseVerChip(state, pin, drift, w, lat, run, upd),
      versionLine: pulseVersionLine(cu, drift, run),
      policyLabel: pulsePolicyLabel(pin, pol),
      metaLine: checking ? 'Checking GitHub releases…' : `${checkedPart} · ${channelLabel(pol.channel)}`,
      drift,
      actions: pulseActions(pin, drift, run, upd, admin, checking),
      readonlyNote: admin ? null : 'Checking and updating Conveyor requires an Admin account.',
      error: nonEmpty(cu.error),
    };
  }

  window.UPDATE_RULES = Object.freeze({
    isAdmin,
    shortSha,
    fmtVersion,
    pinOf,
    hasUpdate,
    driftOf,
    stateOf,
    bannerOf,
    pulsePipOf,
    pulseBlockOf,
    MUTATING_ACTS: Array.from(MUTATING_ACTS),
  });
})();
