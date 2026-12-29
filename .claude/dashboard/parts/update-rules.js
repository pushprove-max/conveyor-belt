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
  const AUTO_SKIP_TEXT = Object.freeze({
    'failed-before': 'Auto-update skipped (`failed-before`): last automatic attempt failed. Apply manually or wait for a new target.',
    'cancelled-before': 'Auto-update skipped (`cancelled-before`): last automatic attempt was cancelled. Apply manually or wait for a new target.',
    'history-invalid': 'Auto-update skipped (`history-invalid`): `self-update-history.jsonl` could not be read.',
  });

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

  const UNKNOWN_POLICY = 'Update policy not known';

  function channelLabel(ch) {
    return ch === 'main' ? 'Main' : ch === 'releases' ? 'Stable releases' : UNKNOWN_POLICY;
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
    if (cur.machineState === 'checkout') return { version: '', commit: '', name: nonEmpty(host.name) };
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
    const channel = pol.channel === 'main' || pol.channel === 'releases' ? pol.channel : null;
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
    const warnings = Array.isArray(w.warnings)
      ? w.warnings.filter((x) => isObj(x) && nonEmpty(x.step) && nonEmpty(x.message)).map((x) => {
        const commit = nonEmpty(x.commit);
        return commit ? { step: nonEmpty(x.step), message: nonEmpty(x.message), commit } : { step: nonEmpty(x.step), message: nonEmpty(x.message) };
      })
      : [];
    return {
      state,
      kind,
      step,
      target,
      from,
      busyCards,
      warnings,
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

  function blockedMsg(tVer, ref, errText, runVer, drift, skipReason) {
    let msg;
    if (ref && ref.repo) msg = `Conveyor \`${tVer}\` failed check on \`${ref.repo}\`.`;
    else if (errText) msg = `Conveyor \`${tVer}\` stopped: ${cleanReason(errText)}.`;
    else msg = `Conveyor \`${tVer}\` was blocked before restart.`;
    if (runVer) msg += ` Build host stayed on \`${runVer}\`.`;
    if (drift.drift && drift.board.version) msg += ` Board is on \`${drift.board.version}\` (mismatch).`;
    if (skipReason && Object.prototype.hasOwnProperty.call(AUTO_SKIP_TEXT, skipReason)) {
      msg += ` Auto-update skipped (\`${skipReason}\`).`;
    }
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
      text: blockedMsg(tVer, ref, errText, s.run.version, s.drift, s.cu.autoSkipReason),
      actions: filterActions([
        { id: 'details', label: 'View details', primary: true },
        ...(s.drift.drift ? [{ id: 'sync-board', label: syncLabel, primary: false }] : []),
        { id: 'retry', label: 'Retry', primary: false },
      ], s.admin),
      readonlyNote: s.admin ? null : 'Admin only',
      dismissKey: null,
    };
  }

  function windowText(pol) {
    const z = window.DASH_APP.schedule();
    return `${z.local(pol.windowUtc)} ${z.abbr}`;
  }
  function scheduledTiming(pol, activeN) {
    if (pol.when === 'window' && pol.windowUtc) {
      return ` Auto-update is scheduled for quiet window \`${windowText(pol)}\`.`;
    }
    if (activeN > 0) {
      return ` Auto-update will drain ${activeN} running ${activeN === 1 ? 'card' : 'cards'} and update when idle.`;
    }
    return ' Auto-update is ready. The belt is idle.';
  }

  function scheduledBanner(s, state) {
    if (!s.lat || isSkippedTag(s.cu.skipped, s.lat) || isSkippedTag(s.snoozed, s.lat)) return null;
    const isAuto = state === 'scheduled';
    const skipText = isAuto ? (AUTO_SKIP_TEXT[s.cu.autoSkipReason] || '') : '';
    const sched = skipText ? ` ${skipText}` : (isAuto ? scheduledTiming(s.pol, s.activeN) : ' Manual update required (mode: Notify only).');
    const runPart = s.run.version ? `running \`${s.run.version}\`, ` : '';
    return {
      visible: true,
      tone: skipText ? 'warn' : 'info',
      state,
      chipLabel: skipText ? 'Auto-update skipped' : (isAuto ? 'Auto-update scheduled' : 'Update available'),
      chipTone: skipText ? 'warn' : 'info',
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

  function failedCheckChip(cu, state, upd) {
    const error = nonEmpty(cu.error);
    if (!error || upd || (state !== 'uptodate' && state !== 'off')) return null;
    return { label: 'Check failed', tone: 'warn', spinner: false, error };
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
    if (pol.mode === 'auto') return `Auto · ${pol.when === 'window' && pol.windowUtc ? windowText(pol) : 'when idle'}`;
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
    const failure = failedCheckChip(cu, state, upd);
    const checkedPart = typeof opts.checkedAgo === 'string' && opts.checkedAgo
      ? `Checked ${opts.checkedAgo}`
      : (nonEmpty(cu.checkedAt) ? 'Checked recently' : 'Not checked yet');
    return {
      state,
      verChip: failure || pulseVerChip(state, pin, drift, w, lat, run, upd),
      versionLine: pulseVersionLine(cu, drift, run),
      policyLabel: pol.channel ? pulsePolicyLabel(pin, pol) : UNKNOWN_POLICY,
      metaLine: checking ? 'Checking GitHub releases…' : failure ? failure.error : pol.channel ? `${checkedPart} · ${channelLabel(pol.channel)}` : '',
      drift,
      actions: pulseActions(pin, drift, run, upd, admin, checking),
      readonlyNote: admin ? null : 'Checking and updating Conveyor requires an Admin account.',
      error: nonEmpty(cu.error),
    };
  }

  function healthVerChip(state, pin, w) {
    if (state === 'blocked') return { label: 'Update blocked', tone: 'bad', spinner: false };
    if (state === 'pinned' && pin) return { label: `Pinned (${pin.version})`, tone: 'purple', spinner: false };
    if (state === 'draining' && w) return { label: w.kind === 'rollback' ? 'Draining for rollback' : 'Draining for update', tone: 'info', spinner: false };
    if (state === 'applying' && w) return { label: `${opVerb(w.kind)}…`, tone: 'info', spinner: true };
    if (state === 'off') return { label: 'Auto-update off', tone: 'quiet', spinner: false };
    if (state === 'uptodate') return { label: 'Up to date', tone: 'ok', spinner: false };
    return { label: 'Update available', tone: 'info', spinner: false };
  }

  function healthHostLabel(drift, run) {
    if (drift.host.name && drift.board.version && (drift.drift || drift.host.version)) {
      const hSha = shortSha(drift.host.commit);
      const hVer = drift.host.version || hSha || 'unknown';
      const shaPart = drift.host.version && hSha ? ` (\`${hSha}\`)` : '';
      return `Build host \`${hVer}\`${shaPart} · Board \`${drift.board.version}\``;
    }
    if (run.version) {
      return `Installed \`${run.version}\`${run.commit ? ` (\`${shortSha(run.commit)}\`)` : ''}`;
    }
    return 'Installed version not read';
  }

  function healthVerText(cu, state, pin, drift, run, lat, w, upd) {
    const base = healthHostLabel(drift, run);
    const channel = policyOf(cu).channel;
    const tVer = (w && w.target.version) || (lat ? lat.version : '');
    if (state === 'pinned' && pin) {
      return `${base} · Auto-update paused while pinned${upd && lat && lat.version ? ` · \`${lat.version}\` is out` : ''}`;
    }
    if (state === 'uptodate' || state === 'off') return channel ? `${base} · Machine-wide channel: ${channelLabel(channel)}` : base;
    if (state === 'blocked') return tVer ? `${base} · \`${tVer}\` stopped` : base;
    if (state === 'draining' || state === 'applying') return tVer ? `${base} · Target \`${tVer}\`` : base;
    return lat && lat.version ? `${base} · \`${lat.version}\` is out` : base;
  }

  function healthBlockedNext(pin, ref, w, run, lat) {
    const tVer = (isBlockedLive(w, run, lat, pin) && w.target.version) || (lat ? lat.version : 'the update');
    const stayed = run.version ? ` Running services stayed on \`${run.version}\`.` : '';
    return ref && ref.repo
      ? `Fix the pack issue in \`${ref.repo}/.conveyor/project.json\`, then retry \`${tVer}\`.${stayed}`
      : `Resolve the update error, then retry \`${tVer}\`.${stayed}`;
  }

  function healthAutoNext(pol, checkedPart, skipReason) {
    if (pol.mode === 'auto' && AUTO_SKIP_TEXT[skipReason]) return `${AUTO_SKIP_TEXT[skipReason]} ${checkedPart}.`;
    if (pol.mode !== 'auto') return `Auto-update is ${pol.mode}. ${checkedPart}.`;
    const whenText = pol.when === 'window' && pol.windowUtc ? windowText(pol) : 'when idle';
    return `Auto-update is auto (${whenText}). ${checkedPart}.`;
  }

  function healthVerNext(state, pin, pol, ref, w, run, lat, checkedPart, pinAgo, skipReason) {
    if (state === 'blocked') {
      const base = healthBlockedNext(pin, ref, w, run, lat);
      return skipReason && Object.prototype.hasOwnProperty.call(AUTO_SKIP_TEXT, skipReason)
        ? `${base} Auto-update skipped (\`${skipReason}\`).`
        : base;
    }
    if (state === 'draining') return `Draining active work before switching to \`${(w && w.target.version) || (lat ? lat.version : 'the update')}\`.`;
    if (state === 'applying' && w) return `Step ${w.step || 1} of 5 is running.`;
    if (!pol.channel) return UNKNOWN_POLICY;
    if (state === 'pinned' && pin) {
      const when = typeof pinAgo === 'string' && pinAgo ? ` (${pinAgo})` : '';
      return `Pinned${pin.by ? ` by ${pin.by}` : ''}${when}. Unpin to resume ${pol.mode}.`;
    }
    if (state === 'off') return `${checkedPart}. Auto-update is off.`;
    if (state === 'uptodate') return `${checkedPart}. Auto-update is ${pol.mode}.`;
    return healthAutoNext(pol, checkedPart, skipReason);
  }

  const healthRow = (key, label, chip, text, opts = {}) => ({
    key,
    label,
    chip,
    text,
    actions: opts.actions || [],
    next: opts.next || null,
    output: opts.output || null,
    readonlyNote: opts.readonlyNote || null,
    alwaysShow: opts.alwaysShow !== false,
  });

  function healthLauncherRow(cu, run) {
    const l = isObj(cu.launcher) ? cu.launcher : null;
    const lp = (l && nonEmpty(l.path)) || '~/.local/bin/conveyor';
    if (!l || !nonEmpty(l.state)) {
      return healthRow('cli-launcher', 'CLI launcher', { label: 'Not read', tone: 'quiet', spinner: false }, 'CLI launcher state was not read.');
    }
    if (l.state === 'user-managed') {
      const dv = isObj(cu.current) ? nonEmpty(cu.current.defaultVersion) : '';
      const dvVer = dv && run.commit && sameCommit(dv, run.commit) && run.version ? run.version : (fmtVersion(dv) || run.version || shortSha(dv) || 'current install');
      return healthRow('cli-launcher', 'CLI launcher', { label: 'Synced', tone: 'ok', spinner: false }, `\`${lp}\` and \`default-version\` point to \`${dvVer}\` (refreshed on each Conveyor update).`);
    }
    if (l.state === 'homebrew') {
      const target = nonEmpty(l.target);
      return healthRow('cli-launcher', 'CLI launcher', { label: 'Homebrew', tone: 'quiet', spinner: false }, `\`${lp}\` is a symlink${target ? ` to \`${target}\`` : ''}. Conveyor leaves it unchanged.`);
    }
    if (l.state === 'absent') {
      return healthRow('cli-launcher', 'CLI launcher', { label: 'Not found', tone: 'quiet', spinner: false }, `\`${lp}\` does not exist on this machine.`);
    }
    return healthRow('cli-launcher', 'CLI launcher', { label: 'Unmanaged', tone: 'warn', spinner: false }, `\`${lp}\` is not a regular file or symlink. Conveyor leaves it unchanged.`, {
      next: `Check \`${lp}\` on the host if you expect Conveyor to refresh it on updates.`,
    });
  }

  function healthServiceRow(cu, run) {
    const bRaw = isObj(cu.board) ? cu.board : {};
    const inst = nonEmpty(cu.install);
    const bCommit = nonEmpty(bRaw.commit);
    const bVer = fmtVersion(bRaw.version) || run.version;
    if (!inst && !bCommit && !fmtVersion(bRaw.version)) return null;
    const instRef = shortSha(bCommit) || shortSha(inst) || inst || bVer;
    const verPart = bVer && instRef !== bVer ? ` (\`${bVer}\`)` : '';
    return healthRow('board-terminal-service', 'Board & Terminal service', { label: 'Installed', tone: 'ok', spinner: false },
      `Board and \`conveyor-term\` run from read-only install \`${instRef}\`${verPart}. Active tmux sessions survive updates.`);
  }

  function healthPinnedRow(cu) {
    const pinned = Array.isArray(cu.projects) ? cu.projects.filter((p) => isObj(p) && p.pinned === true && nonEmpty(p.repo)) : [];
    if (!pinned.length) {
      return healthRow('pinned-projects', 'Pinned projects', { label: 'None', tone: 'ok', spinner: false },
        'No project pins a Conveyor commit in `.conveyor/project.json`.');
    }
    const items = pinned.map((p) => {
      const rel = fmtVersion(p.release);
      const sha = shortSha(p.pluginCommit);
      const ref = rel ? `\`${rel}\`${sha ? ` (\`${sha}\`)` : ''}` : (sha ? `\`${sha}\`` : 'a pinned commit');
      return `\`${nonEmpty(p.repo)}\` pins ${ref}`;
    });
    const tail = pinned.length === 1 ? 'Machine-wide updates leave it unchanged.' : 'Machine-wide updates leave pinned projects unchanged.';
    return healthRow('pinned-projects', 'Pinned projects', { label: `${pinned.length} pinned`, tone: 'quiet', spinner: false },
      `${items.join('; ')} in \`.conveyor/project.json\`. ${tail}`);
  }

  function healthVerRow(cu, state, ctx) {
    const { admin, run, lat, pin, pol, w, drift, checking, upd, ref, checkedPart, pinAgo } = ctx;
    const outputText = state === 'blocked' ? ((ref && ref.reason) || (isBlockedLive(w, run, lat, pin) && w.error) || nonEmpty(cu.error)) : '';
    const actions = filterActions([
      { id: state === 'blocked' ? 'details' : 'versions', label: state === 'blocked' ? 'View details' : 'Versions / Rollback', primary: state === 'blocked' || (upd && !pin && state !== 'off') },
      ...(pin ? [{ id: 'unpin', label: 'Unpin', primary: true }] : []),
      { id: 'check', label: checking ? 'Checking…' : 'Check now', primary: false, disabled: checking },
    ], admin);
    const failure = failedCheckChip(cu, state, upd);
    const text = healthVerText(cu, state, pin, drift, run, lat, w, upd);
    return healthRow('conveyor-version', 'Conveyor version', failure || healthVerChip(state, pin, w),
      failure ? `${text} · ${failure.error}` : text, {
        actions,
        next: failure ? '' : healthVerNext(state, pin, pol, ref, w, run, lat, checkedPart, pinAgo, cu.autoSkipReason),
        output: outputText ? { tail: outputText, label: 'Show output' } : null,
        readonlyNote: admin ? null : 'Admin only',
      });
  }

  function healthMachineRestartRow(cu, w) {
    if (!w) return null;
    const cur = isObj(cu.current) ? cu.current : {};
    const ms = nonEmpty(cur.machineState);
    const mc = nonEmpty(cur.machineCommit);
    const commitKnown = Boolean((ms === 'commit' || !ms) && isHex(mc));
    const commitRunning = Boolean(ms === 'commit' && isHex(mc));
    const targetResolved = Boolean(commitKnown && isHex(w.target.commit) && sameCommit(mc, w.target.commit));
    const mrWarns = targetResolved ? [] : w.warnings.filter((x) => {
      if (x.step !== 'machine-restart') return false;
      if (commitRunning && /^machine process runs with no commit\b/i.test(x.message)) return false;
      if (commitKnown && isHex(x.commit) && sameCommit(mc, x.commit)) return false;
      return true;
    });
    if (!mrWarns.length) return null;
    return healthRow('machine-restart', 'Machine restart', { label: 'Warning', tone: 'warn', spinner: false },
      mrWarns.map((x) => x.message).join('; '), {
        next: 'Run `conveyor.sh install-service` in a project checkout that pins or follows a commit to restart the machine service.',
        alwaysShow: false,
      });
  }

  // Computes ordered Health Status check descriptors from conveyorUpdate (null when absent).
  function healthChecksOf(cu, opts = {}) {
    if (!isObj(cu)) return null;
    const state = stateOf(cu);
    const admin = resolveAdmin(opts);
    const run = runningOf(cu);
    const lat = latestOf(cu);
    const drift = driftOf(cu);
    const checkedPart = typeof opts.checkedAgo === 'string' && opts.checkedAgo
      ? `Checked ${opts.checkedAgo}`
      : (nonEmpty(cu.checkedAt) ? 'Checked recently' : 'Not checked yet');
    const pinAgo = typeof opts.pinAgo === 'string' ? opts.pinAgo.trim() : '';
    const w = workerOf(cu);
    const rows = [healthVerRow(cu, state, {
      admin, run, lat, pin: pinOf(cu), pol: policyOf(cu), w, drift,
      checking: opts.checking === true, upd: hasUpdate(cu),
      ref: lat ? refusedProjectOf(cu, lat.commit) : null, checkedPart, pinAgo,
    })];
    const mr = healthMachineRestartRow(cu, w);
    if (mr) rows.push(mr);
    if (drift.drift) {
      rows.push(healthRow('host-board-drift', 'Host / Board drift', { label: 'Version mismatch', tone: 'warn', spinner: false }, drift.summary, {
        actions: filterActions([{ id: 'sync-board', label: run.version ? `Sync Board to ${run.version}` : 'Sync Board', primary: false }], admin),
        next: 'Sync this device\'s Board, `conveyor-term`, and `~/.local/bin/conveyor` to match the build host.',
        readonlyNote: admin ? null : 'Admin only',
        alwaysShow: false,
      }));
    }
    rows.push(healthLauncherRow(cu, run));
    const svc = healthServiceRow(cu, run);
    if (svc) rows.push(svc);
    rows.push(healthPinnedRow(cu));
    return rows;
  }

  function paletteStatusHint(state, pin, drift, w, lat, run, upd) {
    let hint;
    if (state === 'blocked') hint = 'Update blocked';
    else if (pin) hint = `Pinned at ${pin.version}`;
    else if (state === 'draining') hint = 'Draining';
    else if (state === 'applying' && w) hint = `${opVerb(w.kind)}…`;
    else if (upd && lat) hint = `${lat.version} available`;
    else if (drift.drift) hint = 'Host / Board drift';
    else hint = run.version ? `Up to date (${run.version})` : 'Up to date';
    if (drift.drift && state !== 'uptodate' && hint !== 'Host / Board drift') hint += ' · Drift';
    return hint;
  }

  // Computes Command Palette (⌘K) entries backed by conveyorUpdate. Non-admins get read-only entries only.
  function paletteEntriesOf(cu, opts = {}) {
    if (!isObj(cu)) return [];
    const state = stateOf(cu);
    const admin = resolveAdmin(opts);
    const run = runningOf(cu);
    const lat = latestOf(cu);
    const pin = pinOf(cu);
    const pol = policyOf(cu);
    const w = workerOf(cu);
    const drift = driftOf(cu);
    const upd = hasUpdate(cu);
    const activeN = activeCardsOf(cu, opts);
    const out = [
      { label: 'Open Conveyor Update details', hint: failedCheckChip(cu, state, upd)?.label || paletteStatusHint(state, pin, drift, w, lat, run, upd), group: 'Update', act: 'update-details' },
      { label: 'Auto-update settings (Rules › All projects)', hint: pol.channel ? `Mode: ${pol.mode} · ${pol.channel}` : UNKNOWN_POLICY, group: 'Update', dest: 'rules', sub: 'projects' },
      { label: 'Open Telemetry › Health', hint: 'Version, launcher & service checks', group: 'Update', dest: 'telemetry', sub: 'health' },
    ];
    if (!admin) return out;
    out.push(
      { label: 'Rollback Conveyor to a previous version…', hint: 'Admin only · machine-wide + auto-pin', group: 'Update', act: 'update-versions' },
      { label: 'Pin Conveyor to a specific version…', hint: 'Admin only · release tag or 40-char SHA', group: 'Update', act: 'update-versions' },
    );
    if (pin) out.push({ label: 'Unpin Conveyor (resume auto-update)', hint: `Currently pinned at ${pin.version}`, group: 'Update', act: 'update-unpin' });
    if (drift.drift) out.push({ label: `Sync Board to ${run.version || 'build host'}`, hint: 'Admin only · match build host', group: 'Update', act: 'update-sync-board' });
    out.push({ label: 'Check for Conveyor updates now', hint: 'Admin only · GitHub releases', group: 'Update', act: 'update-check' });
    if (upd && !pin && state !== 'applying' && state !== 'draining') {
      out.push({
        label: activeN > 0 ? 'Drain & update Conveyor' : 'Update Conveyor now',
        hint: activeN > 0 ? 'Admin only · drains active cards' : `Admin only · ${lat ? lat.version : 'latest'}`,
        group: 'Update',
        act: 'update-apply-idle',
      });
    }
    if (state === 'draining') out.push({ label: 'Cancel pending Conveyor update', hint: 'Admin only', group: 'Update', act: 'update-cancel' });
    if (state === 'blocked') out.push({ label: 'Retry Conveyor update', hint: 'Admin only', group: 'Update', act: 'update-retry' });
    return out;
  }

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

  const HHMM_RE = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;
  const SKIP_TAG_RE = /^v?[0-9]+\.[0-9]+\.[0-9]+$/;
  const UPDATE_INTERVALS = [[15, '15 min'], [30, '30 min'], [60, '1 hour'], [360, '6 hours']];
  const STEP_DEFS = [
    [1, 'Stage & verify', 'Verify target read-only tree and sync `board-venv`'],
    [2, 'Pre-check packs & hooks', 'Run `pack.sh check` and `hooksmissing` for non-pinned projects'],
    [3, 'Drain active cards & freeze release locks', 'Wait for running cards and hold `relfreeze()`'],
    [4, 'Restart services & update CLI launcher', 'Restart `conveyor-machine`, refresh `default-version` and `~/.local/bin/conveyor`, renew Board & `conveyor-term`'],
    [5, 'Verify & reload browser', 'Verify `servicecheck()` and publish new view checksum'],
  ];

  function policyDetailsOf(cu) {
    const base = policyOf(cu);
    const pol = isObj(cu && cu.policy) ? cu.policy : {};
    const parts = base.windowUtc.split('-');
    const winStart = parts.length === 2 && HHMM_RE.test(parts[0]) ? parts[0] : '03:00';
    const winEnd = parts.length === 2 && HHMM_RE.test(parts[1]) ? parts[1] : '05:00';
    const checkMinutes = Number.isInteger(pol.checkMinutes) && pol.checkMinutes >= 15 && pol.checkMinutes <= 1440 ? pol.checkMinutes : 30;
    const keepVersions = Number.isInteger(pol.keepVersions) && pol.keepVersions >= 2 && pol.keepVersions <= 10 ? pol.keepVersions : 3;
    return { ...base, winStart, winEnd, windowUtc: `${winStart}-${winEnd}`, checkMinutes, keepVersions };
  }

  // Daily windows recur at fixed UTC times. Use the browser's current offset for both ends,
  // including overnight windows. Keep the offset used to display a draft until it is saved.
  function windowClock(now) {
    const offset = new Date(now).getTimezoneOffset();
    const zone = new Intl.DateTimeFormat().resolvedOptions().timeZone;
    const shift = (times, delta) => times.split('-').map((time) => {
      const [hour, minute] = time.split(':').map(Number);
      return new Date((hour * 60 + minute + delta) * 60000).toISOString().slice(11, 16);
    }).join('-');
    return { zone, local: (times) => shift(times, -offset), utc: (times) => shift(times, offset) };
  }

  function validateWindow(start, end, clock) {
    const s = nonEmpty(start);
    const e = nonEmpty(end);
    if (!HHMM_RE.test(s) || !HHMM_RE.test(e)) {
      return { ok: false, windowUtc: '', error: 'Enter a time such as 15:30 or 3:30 PM.' };
    }
    const local = `${s}-${e}`;
    return { ok: true, windowUtc: clock.utc(local), local, error: '' };
  }

  function skipTagOf(cu) {
    const lat = latestOf(cu);
    if (!lat || !lat.rawVersion || !SKIP_TAG_RE.test(lat.rawVersion)) return '';
    return lat.rawVersion.startsWith('v') ? lat.rawVersion : `v${lat.rawVersion}`;
  }

  function stepStatusFor(n, state, w) {
    if (state === 'blocked') {
      if (w && w.step > 0) return n < w.step ? 'done' : (n === w.step ? 'bad' : 'wait');
      return n === 1 ? 'done' : (n === 2 ? 'bad' : 'wait');
    }
    if (state === 'draining') return n < 3 ? 'done' : (n === 3 ? 'active' : 'wait');
    if (state === 'applying') {
      const cur = (w && w.step) || 1;
      return n < cur ? 'done' : (n === cur ? 'active' : 'wait');
    }
    return 'wait';
  }

  function stepperOf(cu) {
    const state = stateOf(cu);
    const w = workerOf(cu);
    return STEP_DEFS.map(([num, title, desc]) => ({ num, title, desc, status: stepStatusFor(num, state, w) }));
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

  function rulesStatusChipOf(cu) {
    if (!isObj(cu)) return { label: 'Not read', tone: 'quiet' };
    const state = stateOf(cu);
    const pin = pinOf(cu);
    const run = runningOf(cu);
    const lat = latestOf(cu);
    if (pin) return { label: `Pinned at ${pin.version}`, tone: 'purple' };
    if (state === 'blocked') return { label: 'Update blocked', tone: 'bad' };
    if (state === 'draining' || state === 'applying') return { label: opVerb(workerOf(cu)?.kind), tone: 'info' };
    const upd = hasUpdate(cu);
    if (upd && lat) return { label: `${run.version ? `${run.version} → ` : ''}${lat.version} available`, tone: 'info' };
    const failure = failedCheckChip(cu, state, upd);
    if (failure) return failure;
    return { label: run.version ? `Up to date (${run.version})` : 'Up to date', tone: 'ok' };
  }

  window.UPDATE_RULES = Object.freeze({
    isObj,
    nonEmpty,
    isHex,
    sameCommit,
    isAdmin,
    shortSha,
    fmtVersion,
    pinOf,
    hasUpdate,
    driftOf,
    stateOf,
    runningOf,
    latestOf,
    workerOf,
    isBlockedLive,
    channelLabel,
    policyDetailsOf,
    validateWindow, windowClock,
    skipTagOf,
    stepperOf,
    previousVersionOf,
    rulesStatusChipOf,
    bannerOf,
    pulsePipOf,
    pulseBlockOf,
    healthChecksOf,
    paletteEntriesOf,
    validatePinSha,
    versionsRowsOf,
    UPDATE_INTERVALS,
    MUTATING_ACTS: Array.from(MUTATING_ACTS),
  });
})();
