// SPDX-License-Identifier: Apache-2.0
// Pure rules of the Health panel's Plugin problems preview privacy hits (panels/health.js, which asks for it by name:
// DASH_APP.use('health-plugin', {})). Loaded via DASH_PARTS in panels/index.js.
(() => {
  'use strict';
  const PRIVACY_KINDS = new Set(['email', 'home path', 'token', 'private term']);
  const isAcceptablePrivacyHit = (hit) => Boolean(hit && PRIVACY_KINDS.has(hit.kind) && hit.kind !== 'token');
  const privacyAcceptKey = (hit) => JSON.stringify([hit.field, hit.kind, hit.text]);
  // Only the server scans for new hits. Keep a known hit blocked if the editor moved it within the same field.
  function privacyReview(hits, accepted, fields) {
    const remaining = hits.filter((hit) => fields[hit.field].includes(hit.text));
    const blocked = remaining.some((hit) => !isAcceptablePrivacyHit(hit) || !accepted.has(privacyAcceptKey(hit)));
    return { remaining, blocked };
  }
  function buildAcceptedPayload(hits, acceptedKeys) {
    if (!Array.isArray(hits) || !acceptedKeys || !acceptedKeys.size) return [];
    const seen = new Set(), out = [];
    hits.forEach((hit) => {
      if (!isAcceptablePrivacyHit(hit)) return;
      const key = privacyAcceptKey(hit);
      if (acceptedKeys.has(key) && !seen.has(key)) {
        seen.add(key);
        out.push({ field: hit.field, kind: hit.kind, text: hit.text });
      }
    });
    return out;
  }
  function pruneAcceptedKeys(hits, acceptedKeys) {
    const next = new Set();
    if (!Array.isArray(hits) || !acceptedKeys || !acceptedKeys.size) return next;
    hits.forEach((hit) => {
      if (!isAcceptablePrivacyHit(hit)) return;
      const key = privacyAcceptKey(hit);
      if (acceptedKeys.has(key)) next.add(key);
    });
    return next;
  }
  function isPrivacyHit(x) {
    return Boolean(x && typeof x === 'object' && (x.field === 'title' || x.field === 'body')
      && Number.isInteger(x.line) && x.line >= 1 && Number.isInteger(x.start) && x.start >= 0
      && Number.isInteger(x.end) && x.end > x.start && typeof x.text === 'string' && x.text && PRIVACY_KINDS.has(x.kind));
  }
  function parsePluginFileReply(ok, status, text) {
    const raw = String(text || '').trim() || `the Board answered ${status}`;
    if (ok) return { ok: true, hits: [], said: raw, error: null };
    if (status === 422) {
      try {
        const data = JSON.parse(raw);
        if (data && Array.isArray(data.hits) && data.hits.length && data.hits.every(isPrivacyHit)) {
          const msg = typeof data.error === 'string' && data.error.trim() ? data.error.trim().replace(/\.$/, '') : 'privacy check found hits';
          return { ok: false, hits: data.hits, said: raw, error: `Not filed: ${msg}.` };
        }
      } catch { /* fall through to plain error */ }
    }
    const s = raw.replace(/\.$/, '');
    return { ok: false, hits: [], said: raw, error: /^filed as /.test(s) ? `F${s.slice(1)}.` : `Not filed: ${s}.` };
  }
  function sliceAround(line, start, end, lineOffset) {
    const ctxStart = Math.max(0, start - 24), ctxEnd = Math.min(line.length, end + 24);
    return {
      before: `${ctxStart > 0 ? '…' : ''}${line.slice(ctxStart, start)}`,
      match: line.slice(start, end),
      after: `${line.slice(end, ctxEnd)}${ctxEnd < line.length ? '…' : ''}`,
      selStart: lineOffset + start,
      selEnd: lineOffset + end,
    };
  }
  function offsetToLineSlice(text, absStart, absEnd) {
    const lineOffset = absStart > 0 ? text.lastIndexOf('\n', absStart - 1) + 1 : 0;
    const nlAfter = text.indexOf('\n', absEnd);
    const lineEnd = nlAfter === -1 ? text.length : nlAfter;
    return sliceAround(text.slice(lineOffset, lineEnd), absStart - lineOffset, absEnd - lineOffset, lineOffset);
  }
  function lineColToOffset(text, lineNum, col) {
    const lines = text.split('\n');
    const idx = lineNum - 1;
    if (idx < 0 || idx >= lines.length) return -1;
    return lines.slice(0, idx).reduce((sum, s) => sum + s.length + 1, 0) + col;
  }
  function commonAffixes(a, b, suffixFirst) {
    const minLen = Math.min(a.length, b.length);
    let pre = 0, suf = 0;
    const matchPre = () => pre < minLen - suf && a.charCodeAt(pre) === b.charCodeAt(pre);
    const matchSuf = () => suf < minLen - pre && a.charCodeAt(a.length - 1 - suf) === b.charCodeAt(b.length - 1 - suf);
    if (suffixFirst) {
      while (matchSuf()) suf += 1;
      while (matchPre()) pre += 1;
    } else {
      while (matchPre()) pre += 1;
      while (matchSuf()) suf += 1;
    }
    return [pre, suf];
  }
  function closestInSpan(span, needle, target) {
    let best = -1, pos = span.indexOf(needle);
    while (pos !== -1) {
      if (best === -1 || Math.abs(pos - target) < Math.abs(best - target)) best = pos;
      pos = span.indexOf(needle, pos + 1);
    }
    return best;
  }
  function relocateWithAffixes(text, hit, baseText, origStart, origEnd, [pre, suf]) {
    if (origEnd <= pre) return offsetToLineSlice(text, origStart, origEnd);
    if (origStart >= baseText.length - suf) {
      const delta = text.length - baseText.length;
      return offsetToLineSlice(text, origStart + delta, origEnd + delta);
    }
    // Widen by length - 1 so a hit straddling an affix boundary is found without matching wholly unchanged affix duplicates.
    const pad = hit.text.length - 1;
    const from = Math.max(0, pre - pad);
    const to = Math.min(text.length, text.length - suf + pad);
    const best = closestInSpan(text.slice(from, to), hit.text, origStart - from);
    return best === -1 ? null : offsetToLineSlice(text, from + best, from + best + hit.text.length);
  }
  function relocatePrivacyHit(text, hit, baseText) {
    const origStart = lineColToOffset(baseText, hit.line, hit.start);
    const origEnd = origStart >= 0 ? origStart + (hit.end - hit.start) : -1;
    if (origStart < 0 || origEnd > baseText.length || baseText.slice(origStart, origEnd) !== hit.text) return null;
    // Try suffix-first affixes when prefix-first absorbs a surviving hit that shares leading text with a deleted earlier hit.
    const preFirst = commonAffixes(baseText, text, false);
    const first = relocateWithAffixes(text, hit, baseText, origStart, origEnd, preFirst);
    if (first) return first;
    const sufFirst = commonAffixes(baseText, text, true);
    if (sufFirst[0] === preFirst[0] && sufFirst[1] === preFirst[1]) return null;
    return relocateWithAffixes(text, hit, baseText, origStart, origEnd, sufFirst);
  }
  function privacyHitSlice(fieldText, hit, baseText) {
    const text = String(fieldText || '');
    const lines = text.split('\n');
    const idx = hit.line - 1;
    const line = idx >= 0 && idx < lines.length ? lines[idx] : '';
    if (hit.start >= 0 && hit.end <= line.length && line.slice(hit.start, hit.end) === hit.text) {
      const lineOffset = lines.slice(0, idx).reduce((sum, s) => sum + s.length + 1, 0);
      return sliceAround(line, hit.start, hit.end, lineOffset);
    }
    const moved = typeof baseText === 'string' ? relocatePrivacyHit(text, hit, baseText) : null;
    return moved || { before: '', match: hit.text, after: '', selStart: null, selEnd: null };
  }
  window.DASH_APP.part('health-plugin', () => ({
    isPrivacyHit, isAcceptablePrivacyHit, privacyAcceptKey, privacyReview, buildAcceptedPayload, pruneAcceptedKeys, parsePluginFileReply, privacyHitSlice,
  }));
})();
