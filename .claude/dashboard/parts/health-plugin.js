// SPDX-License-Identifier: Apache-2.0
// Pure rules of the Health panel's Plugin problems preview privacy hits (panels/health.js, which asks for it by name:
// DASH_APP.use('health-plugin', {})). Loaded via DASH_PARTS in panels/index.js.
(() => {
  'use strict';
  const PRIVACY_KINDS = new Set(['email', 'home path', 'token', 'private term']);
  const isAcceptablePrivacyHit = (hit) => Boolean(hit && PRIVACY_KINDS.has(hit.kind) && hit.kind !== 'token');
  const privacyAcceptKey = (hit) => JSON.stringify([hit.field, hit.kind, hit.text]);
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
  function commonAffixes(a, b) {
    const minLen = Math.min(a.length, b.length);
    let pre = 0;
    while (pre < minLen && a.charCodeAt(pre) === b.charCodeAt(pre)) pre += 1;
    let suf = 0;
    while (suf < minLen - pre && a.charCodeAt(a.length - 1 - suf) === b.charCodeAt(b.length - 1 - suf)) suf += 1;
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
  function relocatePrivacyHit(text, hit, baseText) {
    const origStart = lineColToOffset(baseText, hit.line, hit.start);
    const origEnd = origStart >= 0 ? origStart + (hit.end - hit.start) : -1;
    if (origStart < 0 || origEnd > baseText.length || baseText.slice(origStart, origEnd) !== hit.text) return null;
    const [pre, suf] = commonAffixes(baseText, text);
    if (origEnd <= pre) return offsetToLineSlice(text, origStart, origEnd);
    if (origStart >= baseText.length - suf) {
      const delta = text.length - baseText.length;
      return offsetToLineSlice(text, origStart + delta, origEnd + delta);
    }
    const best = closestInSpan(text.slice(pre, text.length - suf), hit.text, origStart - pre);
    return best === -1 ? null : offsetToLineSlice(text, pre + best, pre + best + hit.text.length);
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
    isPrivacyHit, isAcceptablePrivacyHit, privacyAcceptKey, buildAcceptedPayload, pruneAcceptedKeys, parsePluginFileReply, privacyHitSlice,
  }));
})();
