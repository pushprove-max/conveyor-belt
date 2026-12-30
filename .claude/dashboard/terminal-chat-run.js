// SPDX-License-Identifier: Apache-2.0
// Pure-DOM diff, tool-run, step, thinking, and meta renderer for the /terminal Chat view.
// Loaded before terminal-chat-md.js (which re-exports its public API on DASH_TERM_CHAT_MD).
(() => {
  'use strict';

  const READ_TOOLS = new Set(['read', 'read_file', 'view_file', 'glob', 'grep', 'ls', 'list_dir', 'find_by_name', 'grep_search']);
  const EDIT_TOOLS = new Set(['edit', 'write', 'multiedit', 'edit_file', 'write_file', 'replace_in_file', 'multi_replace_file_content', 'write_to_file', 'apply_patch']);
  const RUN_TOOLS = new Set(['bash', 'shell', 'run_command', 'exec_command', 'act', 'request']);
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const STEP_ICONS = {
    run: 'M3 4l4 4-4 4M9 12h4',
    edit: 'M3 13l1-3 7-7 2 2-7 7z',
    read: 'M4 2h6l3 3v9H4zM10 2v3h3',
    think: 'M8 2a4 4 0 0 0-2 7v2h4V9a4 4 0 0 0-2-7zM6.5 14h3',
    image: 'M2.5 3.5h11v9h-11zM5.5 6.5a1 1 0 1 0 0-0.01M3 11l3-3 2.5 2.5L11 8l2 3',
    more: 'M6 4l4 4-4 4',
    now: 'M8 2a6 6 0 1 1-6 6',
    other: 'M8 3v10M3 8h10',
  };

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function baseName(p) {
    const parts = String(p || '').split('/');
    return parts[parts.length - 1] || String(p || '');
  }

  function svgIcon(doc, kind, cls) {
    const svg = doc.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('viewBox', '0 0 16 16');
    svg.setAttribute('aria-hidden', 'true');
    if (cls) svg.setAttribute('class', cls);
    const path = doc.createElementNS(SVG_NS, 'path');
    path.setAttribute('d', STEP_ICONS[kind] || STEP_ICONS.other);
    svg.append(path);
    return svg;
  }

  function parseDiffLines(text) {
    const lines = String(text || '').split('\n');
    let added = 0;
    let removed = 0;
    const out = [];
    for (const line of lines) {
      let kind = 'ctx';
      if (line.startsWith('@@')) kind = 'hunk';
      else if (line.startsWith('+') && !line.startsWith('+++')) { kind = 'add'; added += 1; }
      else if (line.startsWith('-') && !line.startsWith('---')) { kind = 'del'; removed += 1; }
      out.push({ kind, text: line });
    }
    return { lines: out, added, removed };
  }

  function buildDiffEl(doc, diffData) {
    const box = h(doc, 'pre', 'chat-diff');
    for (const item of diffData.lines) {
      const cls = item.kind === 'add' ? 'chat-diff-add'
        : item.kind === 'del' ? 'chat-diff-del'
        : item.kind === 'hunk' ? 'chat-diff-hunk'
        : 'chat-diff-ctx';
      box.append(h(doc, 'div', cls, item.text));
    }
    return box;
  }

  function diffFromPair(oldText, newText) {
    const oldLines = String(oldText || '').split('\n');
    const newLines = String(newText || '').split('\n');
    const out = [];
    for (const l of oldLines) out.push({ kind: 'del', text: `- ${l}` });
    for (const l of newLines) out.push({ kind: 'add', text: `+ ${l}` });
    return { lines: out, added: newLines.length, removed: oldLines.length };
  }

  function hasPatchMarker(text) {
    return /^\*\*\* (?:Begin Patch|(?:Update|Add|Delete) File:)/m.test(text);
  }

  function isPatchLike(text) {
    return hasPatchMarker(text)
      || /^@@ /m.test(text)
      || (/^\+/m.test(text) && /^-/m.test(text));
  }

  function diffFromEditObj(obj) {
    if (!obj || typeof obj !== 'object') return null;
    if (typeof obj.old_string === 'string' && typeof obj.new_string === 'string') {
      return diffFromPair(obj.old_string, obj.new_string);
    }
    if (typeof obj.old_str === 'string' && typeof obj.new_str === 'string') {
      return diffFromPair(obj.old_str, obj.new_str);
    }
    if (typeof obj.Target === 'string' && typeof obj.Replacement === 'string') {
      return diffFromPair(obj.Target, obj.Replacement);
    }
    return null;
  }

  function classifyTool(toolName) {
    const low = String(toolName || '').trim().toLowerCase();
    if (READ_TOOLS.has(low)) return 'read';
    if (EDIT_TOOLS.has(low)) return 'edit';
    if (RUN_TOOLS.has(low)) return 'run';
    return 'other';
  }

  function extractTextDiff(ev) {
    const inp = ev && ev.input;
    const isEditTool = classifyTool(ev && ev.tool) === 'edit';
    if (typeof inp === 'string' && (hasPatchMarker(inp) || (isEditTool && isPatchLike(inp)))) {
      const parsed = parseDiffLines(inp);
      if (parsed.added || parsed.removed) return parsed;
    }
    if (inp && typeof inp === 'object') {
      const single = diffFromEditObj(inp);
      if (single) return single;
      const editList = Array.isArray(inp.edits) && inp.edits.length ? inp.edits
        : (Array.isArray(inp.Edits) && inp.Edits.length ? inp.Edits : null);
      if (editList) {
        const lines = [];
        let added = 0;
        let removed = 0;
        for (const edit of editList) {
          const d = diffFromEditObj(edit);
          if (!d) continue;
          lines.push(...d.lines);
          added += d.added;
          removed += d.removed;
        }
        if (lines.length) return { lines, added, removed };
      }
      if (typeof inp.patch === 'string' && inp.patch.trim()) return parseDiffLines(inp.patch);
      if (typeof inp.diff === 'string' && inp.diff.trim()) return parseDiffLines(inp.diff);
      const patchText = typeof inp.input === 'string' ? inp.input
        : (typeof inp.command === 'string' ? inp.command : '');
      if (patchText && (hasPatchMarker(patchText) || (isEditTool && isPatchLike(patchText)))) {
        const parsed = parseDiffLines(patchText);
        if (parsed.added || parsed.removed) return parsed;
      }
    }
    const out = typeof (ev && ev.output) === 'string' ? ev.output : '';
    if (out && (/^@@ /m.test(out) || (/^\+/m.test(out) && /^-/m.test(out)))) {
      const parsed = parseDiffLines(out);
      if (parsed.added || parsed.removed) return parsed;
    }
    return null;
  }

  function parseToolInput(inp) {
    if (inp && typeof inp === 'object') return inp;
    if (typeof inp === 'string' && inp.trim().startsWith('{')) {
      try {
        const parsed = JSON.parse(inp);
        if (parsed && typeof parsed === 'object') return parsed;
      } catch { /* raw string input */ }
    }
    return null;
  }

  function oneLine(text, max = 120) {
    return String(text || '').replace(/\s+/g, ' ').trim().slice(0, max);
  }

  function toolTarget(ev) {
    const inp = ev && ev.input;
    const obj = parseToolInput(inp);
    if (!obj) return typeof inp === 'string' ? oneLine(inp) : '';
    return oneLine(obj.file_path || obj.Path || obj.path || obj.TargetFile || obj.CommandLine || obj.command || obj.cmd || obj.query || obj.pattern || '');
  }

  function patchFileName(inp) {
    const text = typeof inp === 'string' ? inp : (inp && typeof inp.input === 'string' ? inp.input : (inp && typeof inp.patch === 'string' ? inp.patch : ''));
    const m = /^\*\*\* (?:Update|Add|Delete) File:\s*(.+)$/m.exec(text);
    return m ? baseName(m[1].trim()) : '';
  }

  function stepLabel(ev) {
    if (ev && ev.kind === 'thinking') {
      const first = String(ev.text || '').split('\n').find((l) => l.trim()) || '';
      return `Thought — ${oneLine(first, 72)}`;
    }
    const kind = classifyTool(ev && ev.tool);
    const obj = parseToolInput(ev && ev.input);
    if (kind === 'run') {
      const desc = obj && (obj.description || obj.Description || obj.summary);
      if (typeof desc === 'string' && desc.trim()) return oneLine(desc);
      const cmd = obj ? (obj.command || obj.CommandLine || obj.cmd) : (typeof (ev && ev.input) === 'string' ? ev.input : '');
      return oneLine(cmd) || String((ev && ev.tool) || 'command');
    }
    if (kind === 'read') {
      const fp = obj && (obj.file_path || obj.Path || obj.path || obj.target_file || obj.SearchPath || obj.DirectoryPath);
      const low = String((ev && ev.tool) || '').toLowerCase();
      if (low === 'read' || low === 'read_file' || low === 'view_file') {
        return `Read ${fp ? baseName(fp) : 'file'}`;
      }
      const extra = fp ? baseName(fp) : oneLine(obj && (obj.pattern || obj.query));
      return extra ? `${ev.tool} ${extra}` : String((ev && ev.tool) || 'read');
    }
    if (kind === 'edit') {
      const verb = /^(?:write|write_file|write_to_file)$/i.test(String((ev && ev.tool) || '')) ? 'Wrote' : 'Edited';
      const fp = (obj && (obj.file_path || obj.Path || obj.path || obj.TargetFile)) || '';
      const name = fp ? baseName(fp) : patchFileName(ev && ev.input);
      return `${verb} ${name || 'file'}`;
    }
    const tgt = toolTarget(ev);
    return tgt ? `${(ev && ev.tool) || 'tool'} ${tgt}` : String((ev && ev.tool) || 'tool');
  }

  function formatDuration(sec) {
    if (!Number.isFinite(sec) || sec <= 0) return '';
    if (sec < 1) return '<1s';
    const total = Math.round(sec);
    if (total < 60) return `${total}s`;
    const mins = Math.floor(total / 60);
    const rem = total % 60;
    return rem ? `${mins}m ${rem}s` : `${mins}m`;
  }

  function plural(n, word) {
    return `${n} ${word}${n === 1 ? '' : 's'}`;
  }

  function computeToolSummary(events) {
    const counts = { read: 0, edit: 0, run: 0, other: 0, think: 0 };
    let failed = 0;
    let added = 0;
    let removed = 0;
    let durationSec = 0;
    let minTs = Infinity;
    let maxTs = -Infinity;
    for (const ev of events) {
      if (!ev) continue;
      if (ev.kind === 'thinking') {
        if (String(ev.text || '').trim()) counts.think += 1;
      } else {
        counts[classifyTool(ev.tool)] += 1;
        if (ev.status === 'error' || ev.isError) failed += 1;
        const d = extractTextDiff(ev);
        if (d) { added += d.added; removed += d.removed; }
      }
      if (Number.isFinite(ev.durationSec) && ev.durationSec > 0) durationSec += ev.durationSec;
      const t = ev.ts ? Date.parse(ev.ts) : NaN;
      if (Number.isFinite(t)) {
        if (t < minTs) minTs = t;
        if (t > maxTs) maxTs = t;
      }
    }
    if (!durationSec && Number.isFinite(minTs) && Number.isFinite(maxTs) && maxTs > minTs) {
      durationSec = (maxTs - minTs) / 1000;
    }
    const parts = [];
    if (counts.read) parts.push(`read ${plural(counts.read, 'file')}`);
    if (counts.edit) parts.push(`edited ${plural(counts.edit, 'file')}`);
    if (counts.run) parts.push(`ran ${plural(counts.run, 'command')}`);
    if (counts.other) parts.push(`${plural(counts.other, 'tool call')}`);
    if (counts.think) parts.push(counts.think === 1 ? 'thought once' : counts.think === 2 ? 'thought twice' : `thought ${counts.think} times`);
    const joined = parts.join(', ');
    const label = joined ? joined[0].toUpperCase() + joined.slice(1) : 'Tools';
    return { label, added, removed, failed, durationSec, thoughts: counts.think };
  }

  function renderStepEl(doc, ev, opts = {}) {
    const isThinking = ev.kind === 'thinking';
    const isPending = !isThinking && ev.status === 'pending';
    const isError = !isThinking && (ev.status === 'error' || ev.isError);
    const details = h(doc, 'details', isPending ? 'chat-step is-now' : 'chat-step');
    if (ev.id) details.dataset.stepId = ev.id;
    if (opts.openKeys && ev.id && opts.openKeys.has(ev.id)) details.open = true;

    const summary = h(doc, 'summary', 'chat-step-sum');
    const iconKind = isPending ? 'now' : (isThinking ? 'think' : classifyTool(ev.tool));
    summary.append(svgIcon(doc, iconKind, 'chat-step-icon'));
    summary.append(h(doc, 'span', 'chat-step-label', stepLabel(ev)));

    const meta = h(doc, 'span', 'chat-step-meta');
    const stepImgs = !isThinking && Array.isArray(ev.images) && ev.images.length ? ev.images : null;
    if (stepImgs) {
      const picSign = svgIcon(doc, 'image', 'chat-step-img-sign');
      picSign.setAttribute('title', stepImgs.length === 1 ? 'Includes picture' : `Includes ${stepImgs.length} pictures`);
      meta.append(picSign);
    }
    const diff = isThinking ? null : extractTextDiff(ev);
    if (isPending) {
      const start = ev.ts ? Date.parse(ev.ts) : NaN;
      const nowMs = Number.isFinite(opts.nowMs) ? opts.nowMs : Date.now();
      const elapsed = Number.isFinite(start) && nowMs >= start ? formatDuration((nowMs - start) / 1000) : '';
      if (elapsed) meta.append(elapsed);
    } else if (isError) {
      meta.append(h(doc, 'span', 'chat-err', 'failed'));
    } else if (diff && (diff.added || diff.removed)) {
      if (diff.added) meta.append(h(doc, 'span', 'chat-diff-add', `+${diff.added}`));
      if (diff.added && diff.removed) meta.append(' ');
      if (diff.removed) meta.append(h(doc, 'span', 'chat-diff-del', `-${diff.removed}`));
    } else {
      const dur = formatDuration(ev.durationSec);
      if (dur) meta.append(dur);
    }
    summary.append(meta);
    details.append(summary);

    if (isThinking) {
      details.append(h(doc, 'pre', 'chat-thinking-text', String(ev.text || '')));
    } else if (diff) {
      details.append(buildDiffEl(doc, diff));
    } else if (typeof ev.output === 'string' && ev.output.trim()) {
      details.append(h(doc, 'pre', 'chat-tool-out', ev.output.slice(0, 4000)));
    } else if (!stepImgs) {
      const tgt = toolTarget(ev);
      if (tgt) details.append(h(doc, 'pre', 'chat-tool-out', tgt));
    }
    if (stepImgs) {
      const renderPics = opts.renderImages || (window.DASH_TERM_CHAT_MD && window.DASH_TERM_CHAT_MD.renderMediaPics);
      if (typeof renderPics === 'function') {
        details.append(renderPics(doc, stepImgs, {
          sessionId: opts.sessionId,
          onOpenLightbox: opts.onOpenLightbox,
          className: 'chat-thumb',
        }));
      }
    }
    return details;
  }

  function renderToolGroup(doc, events, opts = {}) {
    const visible = (Array.isArray(events) ? events : []).filter(
      (ev) => ev && (ev.kind === 'tool' || (ev.kind === 'thinking' && String(ev.text || '').trim())),
    );
    if (!visible.length) return doc.createDocumentFragment();
    const wrap = h(doc, 'div', 'chat-run');
    if (visible[0] && visible[0].id) wrap.dataset.evId = visible[0].id;
    const completed = [];
    const active = [];
    for (const ev of visible) {
      if (ev.kind === 'tool' && ev.status === 'pending') active.push(ev);
      else completed.push(ev);
    }
    if (completed.length) {
      const summaryInfo = computeToolSummary(completed);
      const details = h(doc, 'details', 'chat-run-fold chat-tools');
      const runKey = visible[0] && visible[0].id ? `run:${visible[0].id}` : '';
      if (runKey) details.dataset.runKey = runKey;
      if (opts.defaultOpen || (runKey && opts.openKeys && opts.openKeys.has(runKey))) details.open = true;

      const summary = h(doc, 'summary', 'chat-run-sum');
      summary.append(svgIcon(doc, 'more', 'chat-run-arrow'));
      summary.append(h(doc, 'span', 'chat-run-label', summaryInfo.label));
      const meta = h(doc, 'span', 'chat-run-meta');
      if (summaryInfo.failed) {
        meta.append(h(doc, 'span', 'chat-err', `${summaryInfo.failed} failed`));
      }
      const dur = formatDuration(summaryInfo.durationSec);
      if (dur) meta.append(h(doc, 'span', 'chat-run-time', dur));
      summary.append(meta);

      const body = h(doc, 'div', 'chat-run-body');
      for (const ev of completed) body.append(renderStepEl(doc, ev, opts));
      details.append(summary, body);
      wrap.append(details);
    }
    for (const ev of active) wrap.append(renderStepEl(doc, ev, opts));
    return wrap;
  }

  function renderThinking(doc, ev, opts = {}) {
    if (!ev || !String(ev.text || '').trim()) return null;
    return renderStepEl(doc, ev, opts);
  }

  function renderMeta(doc, ev, opts = {}) {
    if (!ev || ev.metaType === 'image-ref') return null;
    const text = String(ev.text || '').trim();
    if (!text) return null;
    const detail = typeof ev.detail === 'string' ? ev.detail.trim() : '';
    if (detail) {
      const fold = h(doc, 'details', 'chat-fold chat-meta-fold');
      if (ev.id) {
        fold.dataset.foldKey = ev.id;
        fold.dataset.evId = ev.id;
      }
      if (opts.openKeys && ev.id && opts.openKeys.has(ev.id)) fold.open = true;
      fold.append(h(doc, 'summary', 'chat-fold-sum', text));
      const body = h(doc, 'div', 'chat-fold-body');
      body.append(h(doc, 'pre', 'chat-tool-out', detail));
      fold.append(body);
      return fold;
    }
    const el = h(doc, 'div', 'chat-meta', text);
    if (ev.id) el.dataset.evId = ev.id;
    return el;
  }

  function attachImageRefs(list) {
    const out = [];
    const pendingRefs = [];
    const mergeImgs = (ev, imgs) => Object.assign({}, ev, {
      images: [...(Array.isArray(ev.images) ? ev.images : []), ...imgs],
    });
    let lastUserIdx = -1;
    for (const ev of list) {
      if (!ev || typeof ev !== 'object') continue;
      if (ev.kind === 'meta' && ev.metaType === 'image-ref') {
        const imgs = Array.isArray(ev.images) ? ev.images : [];
        if (!imgs.length) continue;
        if (lastUserIdx >= 0) out[lastUserIdx] = mergeImgs(out[lastUserIdx], imgs);
        else pendingRefs.push(...imgs);
        continue;
      }
      if (ev.kind === 'user') {
        const nextEv = pendingRefs.length ? mergeImgs(ev, pendingRefs.splice(0)) : ev;
        lastUserIdx = out.length;
        out.push(nextEv);
        continue;
      }
      if (
        ev.kind === 'assistant'
        || ev.kind === 'tool'
        || ev.kind === 'thinking'
        || ev.kind === 'prompt'
        || (ev.kind === 'meta' && String(ev.text || '').trim())
      ) {
        lastUserIdx = -1;
      }
      out.push(ev);
    }
    return out;
  }

  function classifyChatError(err) {
    const reason = err && typeof err.reason === 'string' ? err.reason : '';
    if (reason === 'no-transcript' || reason === 'chat-unsupported') return reason;
    const status = err && Number.isInteger(err.status) ? err.status : 0;
    const msg = err && typeof err.message === 'string' ? err.message.trim() : '';
    if (status === 404 && /(?:transcript not found|missing (?:claude|opencode) session id|foreman directory not bound)/i.test(msg)) {
      return 'no-transcript';
    }
    if (status === 400 && /^chat transcript is not supported for this session$/i.test(msg)) {
      return 'chat-unsupported';
    }
    return null;
  }

  function buildPageStatusEl(doc, chat, onRetry) {
    if (!chat || !chat.loadedOnce || !chat.events.length) return null;
    if (chat.olderLoading) {
      return h(doc, 'div', 'chat-meta chat-page-status is-loading', 'Loading older messages');
    }
    if (chat.olderError) {
      const el = h(doc, 'div', 'chat-meta chat-page-status is-error');
      const btn = h(doc, 'button', 'tbtn chat-page-retry', 'Try again');
      btn.type = 'button';
      btn.addEventListener('click', onRetry);
      el.append(h(doc, 'span', '', 'Could not load older messages'), btn);
      return el;
    }
    if (chat.hasMore === false) {
      return h(doc, 'div', 'chat-meta chat-page-status is-start', 'Start of the session');
    }
    return null;
  }

  function findChildByEvId(stream, evId) {
    for (const el of stream.children) {
      if (el && el.dataset && el.dataset.evId === evId) return el;
    }
    return null;
  }

  function captureScrollAnchor(stream) {
    if (!stream) return null;
    const sRect = typeof stream.getBoundingClientRect === 'function'
      ? stream.getBoundingClientRect()
      : { top: 0, bottom: 0, height: 0 };
    let hasRects = false;
    let evId = null;
    let offset = 0;
    for (const el of stream.children) {
      if (!el || !el.dataset || !el.dataset.evId) continue;
      const r = typeof el.getBoundingClientRect === 'function' ? el.getBoundingClientRect() : null;
      if (r && (r.top !== 0 || r.bottom !== 0 || r.height !== 0)) {
        hasRects = true;
        if (r.bottom > sRect.top) {
          evId = el.dataset.evId;
          offset = r.top - sRect.top;
          break;
        }
      }
    }
    return {
      evId,
      offset,
      hasRects: Boolean(hasRects && evId),
      prevScrollTop: stream.scrollTop,
      prevScrollHeight: stream.scrollHeight,
    };
  }

  function restoreScrollAnchor(stream, anchor) {
    const target = anchor.hasRects && anchor.evId ? findChildByEvId(stream, anchor.evId) : null;
    if (target && typeof target.getBoundingClientRect === 'function' && typeof stream.getBoundingClientRect === 'function') {
      const newTop = target.getBoundingClientRect().top - stream.getBoundingClientRect().top;
      stream.scrollTop = stream.scrollTop + (newTop - anchor.offset);
    } else {
      stream.scrollTop = anchor.prevScrollTop + (stream.scrollHeight - anchor.prevScrollHeight);
    }
  }

  function buildEmptyEl(doc, chat, onOpenTerminal) {
    const empty = h(doc, 'div', 'chat-empty');
    if (!chat.loadedOnce) {
      empty.textContent = 'Loading transcript…';
      return empty;
    }
    if (chat.emptyReason === 'chat-unsupported') {
      const btn = h(doc, 'button', 'tbtn chat-empty-btn', 'Open Terminal');
      btn.type = 'button';
      btn.addEventListener('click', onOpenTerminal);
      empty.append(h(doc, 'div', 'chat-empty-title', 'This session has no agent. Use the terminal view.'), btn);
      return empty;
    }
    empty.append(
      h(doc, 'div', 'chat-empty-title', 'No conversation yet'),
      h(doc, 'div', 'chat-empty-sub', 'Messages show here when the agent starts.'),
    );
    return empty;
  }

  window.DASH_TERM_CHAT_RUN = Object.freeze({
    parseDiffLines,
    buildDiffEl,
    extractTextDiff,
    computeToolSummary,
    renderToolGroup,
    renderThinking,
    renderMeta,
    attachImageRefs,
    classifyChatError,
    buildPageStatusEl,
    captureScrollAnchor,
    restoreScrollAnchor,
    buildEmptyEl,
  });
})();
