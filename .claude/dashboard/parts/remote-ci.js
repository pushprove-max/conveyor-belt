// SPDX-License-Identifier: Apache-2.0
// Remote check link, SHA, and compact warning rules shared by Push & Checks (parts/board-push-view.js),
// Needs You (parts/needs-ask.js), Web Pulse (parts/units-actions.js), and Terminal Pulse (hooks/actions.ts).
// Sets DASH_REMOTE_CI on the global object, as it uses nothing of the page.
(() => {
  'use strict';
  const REQUIRED_NOTE = 'GitHub blocks this only if the check is required there.';
  const HEX_SHA = /^[0-9a-f]{7,64}$/i;
  const WARN_META = {
    red: { tone: 'bad', chip: 'Remote checks failed', verbOne: ' failed', verbMany: ' failed', fallback: 'Checks failed' },
    pending: { tone: 'info', chip: 'Remote checks running', verbOne: ' is running', verbMany: ' are running', fallback: 'Checks are running' },
    missing: { tone: 'warn', chip: 'Remote checks missing', verbOne: ' has not reported', verbMany: ' have not reported', fallback: 'Checks have not reported' },
    unavailable: { tone: 'warn', chip: 'Remote checks unavailable', verbOne: ' could not be read', verbMany: ' could not be read', fallback: 'Could not read checks' },
    unknown: { tone: 'warn', chip: 'Remote checks unknown', verbOne: ' status is unavailable', verbMany: ' status is unavailable', fallback: 'Remote check status is unavailable' },
  };
  const httpsUrl = (u) => (typeof u === 'string' && /^https:\/\//.test(u) ? u : '');
  const sha7 = (s) => (typeof s === 'string' && HEX_SHA.test(s) ? s.slice(0, 7) : '');
  const ciNames = (ci) => (ci && Array.isArray(ci.names) ? ci.names.filter((x) => typeof x === 'string' && x.trim()) : []);
  function commitChecksUrl(repoUrl, ci) {
    if (!ci || typeof ci !== 'object') return '';
    const direct = httpsUrl(ci.url);
    if (direct) return direct;
    const base = httpsUrl(repoUrl).replace(/\/+$/, '');
    const sha = typeof ci.sha === 'string' && HEX_SHA.test(ci.sha) ? ci.sha : '';
    return base && sha ? `${base}/commit/${sha}` : '';
  }
  function ciLinkInfo(state, repoUrl, ci) {
    const direct = httpsUrl(ci.url);
    if (state === 'red') {
      if (direct) return { label: 'View failed run', url: direct };
      const fallback = commitChecksUrl(repoUrl, ci);
      return fallback ? { label: 'Open commit checks', url: fallback } : { label: '', url: '' };
    }
    if (state === 'pending') {
      if (direct) return { label: 'View run', url: direct };
      const fallback = commitChecksUrl(repoUrl, ci);
      return fallback ? { label: 'Open commit checks', url: fallback } : { label: '', url: '' };
    }
    const url = commitChecksUrl(repoUrl, ci);
    return url ? { label: 'Open commit checks', url } : { label: '', url: '' };
  }
  // Compact warning metadata for non-green remote checks beside manual Merge PR controls.
  // Returns null for absent, unconfigured, off, green, or none states.
  function ciWarning(ci, repoUrl) {
    if (!ci || typeof ci !== 'object') return null;
    if (ci.mode === 'unconfigured' || ci.mode === 'off') return null;
    if (ci.mode === 'on' && (ci.state === 'green' || ci.state === 'none')) return null;
    const state = ci.mode === 'on' && Object.hasOwn(WARN_META, ci.state) ? ci.state : 'unknown';
    const meta = WARN_META[state];
    const names = ciNames(ci);
    const sha = sha7(ci.sha);
    const verb = names.length ? (names.length === 1 ? meta.verbOne : meta.verbMany) : '';
    const leadText = names.length ? `${names.join(', ')}${verb}` : meta.fallback;
    const reason = typeof ci.reason === 'string' ? ci.reason.trim() : '';
    const { label: linkLabel, url } = ciLinkInfo(state, repoUrl, ci);
    const summary = sha ? `${leadText} on ${sha}.` : `${leadText}.`;
    const extra = state === 'unavailable' && reason && !summary.includes(reason) ? ` (${reason})` : '';
    const text = state === 'unknown' && reason && !names.length ? `${reason.replace(/\.+$/, '')}.` : `${summary.slice(0, -1)}${extra}.`;
    return {
      state,
      tone: meta.tone,
      chip: meta.chip,
      names,
      verb,
      fallback: meta.fallback,
      sha,
      reason,
      text,
      note: REQUIRED_NOTE,
      linkLabel,
      url,
    };
  }
  function ciWarningText(w) {
    if (!w) return '';
    const link = w.url && w.linkLabel ? ` ${w.linkLabel}: ${w.url}` : '';
    return `${w.chip} · ${w.text} ${w.note}${link}`;
  }
  // Build the shared DOM detail span using <code> elements for check names and short SHA.
  // When fillText is provided (Board/Web Pulse text.fill), untrusted reason text renders backticks as code spans.
  function fillCiWarningDetail(el, h, w, fillText) {
    const appendReason = (target, s) => {
      if (typeof fillText === 'function') fillText(target, s);
      else target.append(s);
    };
    const appendUnavailReason = (lead) => {
      if (w.state === 'unavailable' && w.reason && !`${lead}.`.includes(w.reason)) {
        el.append(' (');
        appendReason(el, w.reason);
        el.append(')');
      }
    };
    if (w.names.length) {
      w.names.forEach((name, i) => {
        if (i) el.append(', ');
        el.append(h('code', null, name));
      });
      el.append(w.verb);
      if (w.sha) el.append(' on ', h('code', null, w.sha));
      appendUnavailReason(`${w.names.join(', ')}${w.verb}${w.sha ? ` on ${w.sha}` : ''}`);
      el.append('.');
    } else if (w.state === 'unknown' && w.reason) {
      appendReason(el, `${w.reason.replace(/\.+$/, '')}.`);
    } else {
      el.append(w.fallback);
      if (w.sha) el.append(' on ', h('code', null, w.sha));
      appendUnavailReason(`${w.fallback}${w.sha ? ` on ${w.sha}` : ''}`);
      el.append('.');
    }
    el.append(` ${w.note}`);
    return el;
  }
  globalThis.DASH_REMOTE_CI = {
    REQUIRED_NOTE,
    httpsUrl,
    sha7,
    ciNames,
    commitChecksUrl,
    ciWarning,
    ciWarningText,
    fillCiWarningDetail,
  };
})();
