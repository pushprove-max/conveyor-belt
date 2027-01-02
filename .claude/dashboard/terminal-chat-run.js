// SPDX-License-Identifier: Apache-2.0
// Pure-DOM diff, tool-run, step, thinking, and meta renderer for the /terminal Chat view.
// Loaded before terminal-chat-md.js (which re-exports its public API on DASH_TERM_CHAT_MD).
(() => {
  'use strict';

  const VALID_STEP_KINDS = new Set(['run', 'read', 'edit', 'search', 'agent', 'other']);
  const TIME = window.DASH_TERM_CHAT_TIME;
  const { LOCAL_T_FMT } = TIME;
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const STEP_ICONS = {
    run: 'M3 4l4 4-4 4M9 12h4',
    edit: 'M3 13l1-3 7-7 2 2-7 7z',
    read: 'M4 2h6l3 3v9H4zM10 2v3h3',
    search: 'M7 3a4 4 0 1 0 2.5 7.1L13 13.5',
    agent: 'M8 2.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5zM3 13.5c0-2.5 2.2-4 5-4s5 1.5 5 4',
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

  function stepKindOf(ev) {
    return ev && VALID_STEP_KINDS.has(ev.stepKind) ? ev.stepKind : 'other';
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
    if (typeof obj.oldString === 'string' && typeof obj.newString === 'string') {
      return diffFromPair(obj.oldString, obj.newString);
    }
    if (typeof obj.Target === 'string' && typeof obj.Replacement === 'string') {
      return diffFromPair(obj.Target, obj.Replacement);
    }
    if (typeof obj.TargetContent === 'string' && typeof obj.ReplacementContent === 'string') {
      return diffFromPair(obj.TargetContent, obj.ReplacementContent);
    }
    return null;
  }

  function extractTextDiff(ev) {
    const inp = ev && ev.input;
    const isEditTool = stepKindOf(ev) === 'edit';
    if (typeof inp === 'string' && (hasPatchMarker(inp) || (isEditTool && isPatchLike(inp)))) {
      const parsed = parseDiffLines(inp);
      if (parsed.added || parsed.removed) return parsed;
    }
    if (inp && typeof inp === 'object') {
      const single = diffFromEditObj(inp);
      if (single) return single;
      const editList = Array.isArray(inp.edits) && inp.edits.length ? inp.edits
        : (Array.isArray(inp.Edits) && inp.Edits.length ? inp.Edits
          : (Array.isArray(inp.ReplacementChunks) && inp.ReplacementChunks.length ? inp.ReplacementChunks : null));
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
        : (typeof inp.patchText === 'string' ? inp.patchText
          : (typeof inp.command === 'string' ? inp.command : ''));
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

  function oneLine(text, max = 120) {
    return String(text || '').replace(/\s+/g, ' ').trim().slice(0, max);
  }

  function stepLabel(ev) {
    if (ev && ev.kind === 'thinking') {
      const first = String(ev.text || '').split('\n').find((l) => l.trim()) || '';
      return `Thought — ${oneLine(first, 72)}`;
    }
    if (ev && typeof ev.label === 'string' && ev.label.trim()) return ev.label.trim();
    return String((ev && ev.tool) || 'Step');
  }

  function isScriptStep(ev) {
    const lbl = ev && typeof ev.label === 'string' ? ev.label : '';
    return (lbl === 'Script' || lbl.startsWith('Script:'))
      && typeof (ev && ev.input) === 'string' && Boolean(ev.input.trim());
  }

  function plural(n, word) {
    return `${n} ${word}${n === 1 ? '' : 's'}`;
  }

  const BG_RUNNING_STUB_LINE_RE = /^(?:started in background\.?|(?:command (?:is )?(?:still )?)?running in (?:the )?background[^\r\n]*|(?:task|command|shell)[_\s]+id\s*[:=]?\s*(?:"[^"]+"|'[^']+'|\S+)\.?)$/i;

  function isBgRunningStub(text) {
    const lines = String(text || '').split(/\r?\n/).map((ln) => ln.trim()).filter(Boolean);
    return lines.length > 0 && lines.every((ln) => BG_RUNNING_STUB_LINE_RE.test(ln));
  }

  function bgCommandLine(status, exitCode) {
    const word = status === 'stopped' ? 'stopped' : 'failed';
    if (Number.isInteger(exitCode)) return `Background command ${word} (exit code ${exitCode})`;
    return `Background command ${word}`;
  }

  function formatConveyorWake(text, sessionRepo) {
    const firstLine = String(text || '').replace(/\r\n?/g, '\n').split('\n').map((l) => l.trim()).find(Boolean) || '';
    if (!firstLine) return 'Conveyor';
    const body = firstLine.replace(/^Conveyor:\s*/i, '').trim();
    if (!body) return 'Conveyor';
    const repo = typeof sessionRepo === 'string' ? sessionRepo.trim() : '';
    const repoLow = repo.toLowerCase();
    const parts = [];
    for (const seg of body.split(' | ')) {
      let s = seg.trim();
      if (repoLow && s.toLowerCase().startsWith(`${repoLow}: `)) {
        s = s.slice(repo.length + 2).trim();
      }
      if (s) parts.push(s);
    }
    return parts.length ? `Conveyor: ${parts.join(' | ')}` : 'Conveyor';
  }

  function formatHookDisplay(ev, sessionRepo) {
    const rawText = String((ev && ev.text) || '').trim();
    const rawDetail = typeof (ev && ev.detail) === 'string' ? ev.detail.trim() : '';
    const isConveyor = (ev && ev.hookKind === 'conveyor') || /^Conveyor:\s*/i.test(rawText) || /^Conveyor:\s*/i.test(rawDetail);
    const headline = isConveyor
      ? formatConveyorWake(/^Conveyor:\s*/i.test(rawText) ? rawText : rawDetail, sessionRepo)
      : rawText;
    const detail = rawDetail ? TIME.formatLocalTimestamps(rawDetail, ev && ev.ts) : '';
    return { headline, detail };
  }

  function computeToolSummary(events) {
    const counts = { read: 0, edit: 0, run: 0, search: 0, agent: 0, other: 0, think: 0 };
    let failed = 0;
    let stopped = 0;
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
        counts[stepKindOf(ev)] += 1;
        if (ev.status === 'error' || ev.isError) failed += 1;
        else if (ev.status === 'stopped') stopped += 1;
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
    if (counts.search) parts.push(counts.search === 1 ? 'searched once' : `searched ${counts.search} times`);
    if (counts.agent) parts.push(`started ${plural(counts.agent, 'agent')}`);
    if (counts.other) parts.push(`${plural(counts.other, 'tool call')}`);
    if (counts.think) parts.push(counts.think === 1 ? 'thought once' : counts.think === 2 ? 'thought twice' : `thought ${counts.think} times`);
    const joined = parts.join(', ');
    const label = joined ? joined[0].toUpperCase() + joined.slice(1) : 'Tools';
    return { label, added, removed, failed, stopped, durationSec, thoughts: counts.think, startTsMs: Number.isFinite(minTs) ? minTs : NaN };
  }

  function isActiveStep(ev, opts) {
    return ev.kind === 'tool' && (ev.status === 'running' ? !opts.sessionDead : ev.status === 'pending' && !opts.turnEnded);
  }

  function renderStepEl(doc, ev, opts = {}) {
    const isThinking = ev.kind === 'thinking';
    const active = isActiveStep(ev, opts);
    const isError = !isThinking && (ev.status === 'error' || ev.isError);
    const isStopped = !isThinking && ev.status === 'stopped';
    const details = h(doc, 'details', active ? 'chat-step is-now' : 'chat-step');
    if (ev.id) details.dataset.stepId = ev.id;
    if (opts.openKeys && ev.id && opts.openKeys.has(ev.id)) details.open = true;

    const summary = h(doc, 'summary', 'chat-step-sum');
    const iconKind = active ? 'now' : (isThinking ? 'think' : stepKindOf(ev));
    summary.append(svgIcon(doc, iconKind, 'chat-step-icon'));
    summary.append(h(doc, 'span', 'chat-step-label', stepLabel(ev)));
    if (active && ev.status === 'running') {
      details.classList.add('is-background');
      if (ev.stepKind === 'agent') details.dataset.agent = '1';
      summary.append(h(doc, 'span', 'chat-step-badge', 'Running in background'));
    }

    const meta = h(doc, 'span', 'chat-step-meta');
    const stepImgs = !isThinking && Array.isArray(ev.images) && ev.images.length ? ev.images : null;
    if (stepImgs) {
      const picSign = svgIcon(doc, 'image', 'chat-step-img-sign');
      picSign.setAttribute('title', stepImgs.length === 1 ? 'Includes picture' : `Includes ${stepImgs.length} pictures`);
      meta.append(picSign);
    }
    const diff = isThinking ? null : extractTextDiff(ev);
    if (active) {
      TIME.appendStepTime(doc, meta, ev, { isPending: true, isStatus: false, opts });
    } else if (isError) {
      const errLabel = Number.isInteger(ev.exitCode) ? `failed (exit code ${ev.exitCode})` : 'failed';
      meta.append(h(doc, 'span', 'chat-err', errLabel));
      TIME.appendStepTime(doc, meta, ev, { isPending: false, isStatus: true, opts });
    } else if (isStopped) {
      const stopLabel = Number.isInteger(ev.exitCode) ? `stopped (exit code ${ev.exitCode})` : 'stopped';
      meta.append(h(doc, 'span', 'chat-stopped', stopLabel));
      TIME.appendStepTime(doc, meta, ev, { isPending: false, isStatus: true, opts });
    } else if (diff && (diff.added || diff.removed)) {
      if (diff.added) meta.append(h(doc, 'span', 'chat-diff-add', `+${diff.added}`));
      if (diff.added && diff.removed) meta.append(' ');
      if (diff.removed) meta.append(h(doc, 'span', 'chat-diff-del', `-${diff.removed}`));
      TIME.appendStepTime(doc, meta, ev, { isPending: false, isStatus: true, opts });
    } else {
      TIME.appendStepTime(doc, meta, ev, { isPending: false, isStatus: false, opts });
    }
    summary.append(meta);
    details.append(summary);

    if (isThinking) {
      details.append(h(doc, 'pre', 'chat-thinking-text', String(ev.text || '')));
    } else if (diff) {
      details.append(buildDiffEl(doc, diff));
    } else {
      if (isScriptStep(ev)) {
        details.append(h(doc, 'pre', 'chat-tool-out', ev.input.slice(0, 4000)));
      }
      if (typeof ev.output === 'string' && ev.output.trim()) {
        details.append(h(doc, 'pre', 'chat-tool-out', ev.output.slice(0, 4000)));
      }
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
    const isChecklist = (ev) => ev.kind === 'tool' && ev.steps?.length;
    const latest = visible.findLast((ev) => isChecklist(ev) && !ev.isError && ev.status !== 'error');
    const plans = window.DASH_TERM_CHAT_PLAN;
    if (latest) wrap.append(plans.renderChecklist(doc, latest.steps));
    const printed = plans.printedPlans(visible);
    // A command that printed a plan is outside the folds, with the plan's card, so both show with the steps closed. The
    // steps before it and after it are in folds of their own: the order stays the order in which they ran.
    let steps = [];
    for (const ev of visible) {
      if (isChecklist(ev)) {
        if (ev.isError || ev.status === 'error') wrap.append(renderStepEl(doc, ev, opts));
        continue;
      }
      const links = printed.get(ev);
      if (!links) {
        steps.push(ev);
        continue;
      }
      appendSteps(doc, wrap, steps, opts);
      steps = [];
      const step = renderStepEl(doc, ev, Object.assign({}, opts, { stepShowDate: true }));
      step.classList.add('is-plan');
      // The server gives command when the label is a description, a cut line or the name of a Codex script.
      const command = ev.command || stepLabel(ev);
      step.querySelector('.chat-step-label').textContent = command;
      plans.noteMockups(doc, opts.sessionId, ev.id, plans.commandMockups(command));
      wrap.append(step, ...links.map((link) => plans.buildPlanCard(doc, link)));
    }
    appendSteps(doc, wrap, steps, opts);
    return wrap;
  }

  // Adds steps to wrap: a fold with the completed ones, then the active ones.
  function appendSteps(doc, wrap, steps, opts) {
    const completed = [];
    const active = [];
    for (const ev of steps) {
      if (isActiveStep(ev, opts)) active.push(ev);
      else completed.push(ev);
    }
    if (completed.length) {
      const summaryInfo = computeToolSummary(completed);
      const details = h(doc, 'details', 'chat-run-fold chat-tools');
      const runKey = steps[0].id ? `run:${steps[0].id}` : '';
      if (runKey) details.dataset.runKey = runKey;
      if (opts.defaultOpen || (runKey && opts.openKeys && opts.openKeys.has(runKey))) details.open = true;

      const summary = h(doc, 'summary', 'chat-run-sum');
      summary.append(svgIcon(doc, 'more', 'chat-run-arrow'));
      summary.append(h(doc, 'span', 'chat-run-label', summaryInfo.label));
      const meta = h(doc, 'span', 'chat-run-meta');
      if (summaryInfo.failed) {
        meta.append(h(doc, 'span', 'chat-err', `${summaryInfo.failed} failed`));
      }
      if (summaryInfo.stopped) {
        meta.append(h(doc, 'span', 'chat-stopped', `${summaryInfo.stopped} stopped`));
      }
      TIME.appendRunTime(doc, meta, summaryInfo, active, opts);
      summary.append(meta);

      const body = h(doc, 'div', 'chat-run-body');
      const stepOpts = Object.assign({}, opts, { stepShowDate: false });
      for (const ev of completed) body.append(renderStepEl(doc, ev, stepOpts));
      details.append(summary, body);
      wrap.append(details);
    }
    const activeOpts = Object.assign({}, opts, { stepShowDate: completed.length === 0 });
    for (const ev of active) wrap.append(renderStepEl(doc, ev, activeOpts));
  }

  function renderThinking(doc, ev, opts = {}) {
    if (!ev || !String(ev.text || '').trim()) return null;
    return renderStepEl(doc, ev, opts);
  }

  function renderQuietMetaFold(doc, ev, headline, detail, opts = {}) {
    const fold = h(doc, 'details', 'chat-meta-fold chat-meta-quiet');
    if (ev.id) {
      fold.dataset.foldKey = ev.id;
      fold.dataset.evId = ev.id;
    }
    if (opts.openKeys && ev.id && opts.openKeys.has(ev.id)) fold.open = true;
    const summary = h(doc, 'summary', 'chat-meta-quiet-sum');
    summary.append(svgIcon(doc, 'more', 'chat-run-arrow'));
    summary.append(h(doc, 'span', 'chat-meta-quiet-label', headline));
    TIME.appendMetaTime(doc, summary, ev, opts);
    fold.append(summary);
    const body = h(doc, 'div', 'chat-run-body');
    body.append(h(doc, 'pre', 'chat-tool-out', detail));
    fold.append(body);
    return fold;
  }

  function renderMeta(doc, ev, opts = {}) {
    if (!ev || ev.metaType === 'image-ref') return null;
    if (ev.metaType === 'task-notification' && ev.status === 'ok') return null;
    if (ev.metaType === 'hook') {
      const { headline, detail } = formatHookDisplay(ev, opts.sessionRepo);
      if (!headline) return null;
      if (detail) return renderQuietMetaFold(doc, ev, headline, detail, opts);
      return TIME.renderMetaLine(doc, 'chat-meta chat-meta-quiet-line', headline, ev, opts);
    }
    const text = String(ev.text || '').trim();
    if (!text) return null;
    const isErr = ev.metaType === 'error';
    const detail = typeof ev.detail === 'string' ? ev.detail.trim() : '';
    if (ev.metaType === 'task-notification') {
      if (detail) return renderQuietMetaFold(doc, ev, text, detail, opts);
      return TIME.renderMetaLine(doc, 'chat-meta chat-meta-quiet-line', text, ev, opts);
    }
    if (detail) {
      const fold = h(doc, 'details', isErr ? 'chat-fold chat-meta-fold is-error' : 'chat-fold chat-meta-fold');
      if (ev.id) {
        fold.dataset.foldKey = ev.id;
        fold.dataset.evId = ev.id;
      }
      if (opts.openKeys && ev.id && opts.openKeys.has(ev.id)) fold.open = true;
      fold.append(TIME.renderFoldSummary(doc, text, ev, opts));
      const body = h(doc, 'div', 'chat-fold-body');
      body.append(h(doc, 'pre', 'chat-tool-out', detail));
      fold.append(body);
      return fold;
    }
    return TIME.renderMetaLine(doc, isErr ? 'chat-meta is-error' : 'chat-meta', text, ev, opts);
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

  function foldKeyOf(el) {
    return (el && el.dataset && (el.dataset.runKey || el.dataset.stepId || el.dataset.foldKey)) || '';
  }

  function findChildByFoldKey(box, key) {
    if (!box || !key || typeof box.querySelectorAll !== 'function') return null;
    for (const el of box.querySelectorAll('details')) {
      if (foldKeyOf(el) === key) return el;
    }
    return null;
  }

  function findChildByEvId(stream, evId) {
    for (const el of stream.children) {
      if (el && el.dataset && el.dataset.evId === evId) return el;
    }
    return null;
  }

  function captureScrollAnchor(stream, list, focusEl) {
    if (!stream) return null;
    const box = list || stream;
    const sRect = typeof stream.getBoundingClientRect === 'function'
      ? stream.getBoundingClientRect()
      : { top: 0, bottom: 0, height: 0 };
    if (focusEl && typeof focusEl.getBoundingClientRect === 'function') {
      const fRect = focusEl.getBoundingClientRect();
      if (fRect && (fRect.top !== 0 || fRect.bottom !== 0 || fRect.height !== 0)) {
        return {
          el: focusEl,
          foldKey: foldKeyOf(focusEl),
          evId: (focusEl.dataset && focusEl.dataset.evId) || null,
          offset: fRect.top - sRect.top,
          hasRects: true,
          prevScrollTop: stream.scrollTop,
          prevScrollHeight: stream.scrollHeight,
        };
      }
    }
    let hasRects = false;
    let evId = null;
    let offset = 0;
    for (const el of box.children) {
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

  function restoreScrollAnchor(stream, anchor, list, opts) {
    if (!stream || !anchor) return;
    const box = list || stream;
    let target = null;
    if (anchor.el && anchor.el.isConnected) target = anchor.el;
    else if (anchor.foldKey) target = findChildByFoldKey(box, anchor.foldKey);
    else if (anchor.hasRects && anchor.evId) target = findChildByEvId(box, anchor.evId);
    if (target && typeof target.getBoundingClientRect === 'function' && typeof stream.getBoundingClientRect === 'function') {
      const newTop = target.getBoundingClientRect().top - stream.getBoundingClientRect().top;
      const delta = newTop - anchor.offset;
      if (delta) stream.scrollTop = stream.scrollTop + delta;
      return;
    }
    if (!anchor.hasRects && opts && opts.shiftWithoutRects) {
      stream.scrollTop = anchor.prevScrollTop + (stream.scrollHeight - anchor.prevScrollHeight);
    } else if (!anchor.hasRects) {
      stream.scrollTop = anchor.prevScrollTop;
    }
  }

  function buildEmptyEl(doc, chat, onOpenTerminal) {
    if (!chat.loadedOnce) return h(doc, 'div', 'chat-empty', 'Loading transcript…');
    if (chat.newSessionAt && chat.emptyReason !== 'chat-unsupported') {
      const ms = Date.parse(String(chat.newSessionAt));
      const label = Number.isFinite(ms) ? `New session · ${LOCAL_T_FMT.format(new Date(ms))}` : 'New session';
      return h(doc, 'div', 'chat-meta chat-new-session', label);
    }
    const empty = h(doc, 'div', 'chat-empty');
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

  function isSessionDead(session, entry) {
    return Boolean((session && session.dead) || (entry && (entry.status === 'ended' || entry.status === 'exited')));
  }

  function isTurnEnded(session, entry, agent) {
    if (isSessionDead(session, entry)) return true;
    return Boolean(agent && (agent.state === 'idle' || agent.state === 'done'));
  }

  const IMAGE_EXT_RE = /\.(?:png|jpe?g|gif|webp|svg)$/i;
  const VIDEO_EXT_RE = /\.(?:mp4|webm|mov)$/i;
  const AUDIO_EXT_RE = /\.(?:mp3|m4a|wav|ogg)$/i;
  const PDF_EXT_RE = /\.pdf$/i;
  const DOC_EXT_RE = /\.(?:pdf|zip|tar|gz|tgz|7z|rar|dmg|pkg|bin|docx?|xlsx?|pptx?|csv)$/i;
  const MEDIA_ICONS = {
    pdf: 'M4 2h6l3 3v9H4zM10 2v3h3M6 9h4M6 11.5h3',
    video: 'M2.5 4h8v8h-8zM10.5 6.5l3-1.5v6l-3-1.5',
    audio: 'M3 6.5h2.5L9 3.5v9L5.5 9.5H3zM11 6a2.5 2.5 0 0 1 0 4',
    file: 'M4 2h6l3 3v9H4zM10 2v3h3',
    attach: 'M14.3 7.4l-6.1 6.1a4 4 0 0 1-5.7-5.7l6.1-6.1a2.7 2.7 0 0 1 3.8 3.8l-6.1 6.1a1.3 1.3 0 0 1-1.9-1.9l5.7-5.6',
  };
  const IMAGE_REF_RE = /\[Image:\s*source:\s*([^\]]+?)\]/gi;
  const QUOTED_ABS_PATH_RE = /'((?:\/(?:[^']|'\\'')+))'/g;
  const BARE_ABS_IMG_RE = /(?:^|[\s(])(\/[^\s"'<>()]+?\.(?:png|jpe?g|gif|webp|svg))(?=$|[\s),.;:!?])/gi;

  function hasNoScheme(cleaned) {
    return !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(cleaned);
  }

  function matchesLocalExt(raw, re) {
    if (typeof raw !== 'string') return false;
    const trimmed = raw.trim();
    return Boolean(trimmed && !window.CT_TERM.hasControlChar(trimmed) && hasNoScheme(trimmed) && re.test(trimmed));
  }

  function isImagePath(raw) {
    return matchesLocalExt(raw, IMAGE_EXT_RE);
  }

  function isVideoPath(raw) {
    return matchesLocalExt(raw, VIDEO_EXT_RE);
  }

  function isAudioPath(raw) {
    return matchesLocalExt(raw, AUDIO_EXT_RE);
  }

  function isPdfPath(raw) {
    return matchesLocalExt(raw, PDF_EXT_RE);
  }

  function mediaKindForPath(raw, line) {
    if (line && matchesLocalExt(raw, /\.svg$/i)) return null;
    if (isImagePath(raw)) return 'image';
    if (isVideoPath(raw)) return 'video';
    if (isAudioPath(raw)) return 'audio';
    if (isPdfPath(raw)) return 'pdf';
    if (matchesLocalExt(raw, DOC_EXT_RE)) return 'file';
    return null;
  }

  function formatBytes(bytes) {
    const n = Number(bytes);
    if (!Number.isFinite(n) || n < 0) return '';
    if (n < 1024) return `${Math.round(n)} B`;
    if (n < 1024 * 1024) return `${(n / 1024).toFixed(n < 10 * 1024 ? 1 : 0)} KiB`;
    return `${(n / (1024 * 1024)).toFixed(1)} MiB`;
  }

  function kindSvg(doc, kind, cls) {
    const svg = doc.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('viewBox', '0 0 16 16');
    svg.setAttribute('aria-hidden', 'true');
    if (cls) svg.setAttribute('class', cls);
    const p = doc.createElementNS(SVG_NS, 'path');
    p.setAttribute('d', MEDIA_ICONS[kind] || MEDIA_ICONS.file);
    svg.append(p);
    return svg;
  }

  function baseName(p) {
    const parts = String(p || '').split('/');
    return parts[parts.length - 1] || String(p || '');
  }

  function unescapeSingleQuoted(inner) {
    return inner.replaceAll("'\\''", "'");
  }

  function extractUploadedImages(ev) {
    const refItems = [];
    const pathItems = [];
    const seenRef = new Set();
    const seenPath = new Set();
    const pushRef = (item) => {
      if (!item || typeof item.ref !== 'string' || !item.ref.trim() || seenRef.has(item.ref)) return;
      seenRef.add(item.ref);
      refItems.push({
        ref: item.ref,
        mime: typeof item.mime === 'string' ? item.mime : '',
        size: Number.isFinite(item.size) ? item.size : null,
        name: typeof item.name === 'string' ? item.name : '',
        alt: (typeof item.name === 'string' && item.name) ? item.name : 'Image',
        tooLarge: Boolean(item.tooLarge),
      });
    };
    const pushPath = (rawPath, alt, size) => {
      if (!isImagePath(rawPath) || seenPath.has(rawPath)) return;
      seenPath.add(rawPath);
      pathItems.push({
        path: rawPath,
        alt: alt || baseName(rawPath),
        size: Number.isFinite(size) ? size : null,
      });
    };
    const arrays = [ev && ev.attachments, ev && ev.images];
    for (const arr of arrays) {
      if (!Array.isArray(arr)) continue;
      for (const item of arr) {
        if (typeof item === 'string') pushPath(item, '', null);
        else if (item && typeof item === 'object') {
          if (typeof item.ref === 'string' && item.ref) pushRef(item);
          else if (typeof item.path === 'string') {
            pushPath(item.path, typeof item.name === 'string' ? item.name : '', item.size);
          }
        }
      }
    }
    const text = typeof (ev && ev.text) === 'string' ? ev.text : '';
    for (const m of text.matchAll(IMAGE_REF_RE)) {
      pushPath(m[1].trim(), '', null);
    }
    for (const m of text.matchAll(QUOTED_ABS_PATH_RE)) {
      const p = unescapeSingleQuoted(m[1]);
      if (isImagePath(p)) pushPath(p, '', null);
    }
    for (const m of text.matchAll(BARE_ABS_IMG_RE)) {
      pushPath(m[1], '', null);
    }
    if (!refItems.length) return pathItems;
    // Deduplicate path copies of a pasted picture already present as a transcript ref.
    const usedPathIdx = new Set();
    for (const r of refItems) {
      if (r.name) {
        const matchIdx = pathItems.findIndex((p, idx) => !usedPathIdx.has(idx) && p.alt === r.name);
        if (matchIdx >= 0) usedPathIdx.add(matchIdx);
      }
    }
    for (const r of refItems) {
      if (r.name) continue;
      const matchIdx = pathItems.findIndex((p, idx) => !usedPathIdx.has(idx));
      if (matchIdx >= 0) {
        usedPathIdx.add(matchIdx);
        r.alt = pathItems[matchIdx].alt;
      }
    }
    const out = refItems.slice();
    for (let i = 0; i < pathItems.length; i += 1) {
      if (!usedPathIdx.has(i)) out.push(pathItems[i]);
    }
    return out;
  }

  function dedupedImageSets(imgs) {
    const paths = new Set();
    const names = new Set();
    for (const im of imgs) {
      if (!im) continue;
      if (im.path) paths.add(im.path);
      if (im.ref && im.alt && im.alt !== 'Image') names.add(im.alt);
    }
    return { paths, names };
  }

  function shouldSkipImage(filePath, opts) {
    if (!filePath) return false;
    if (opts.skipImagePaths && opts.skipImagePaths.has(filePath)) return true;
    if (opts.skipImageNames && opts.skipImageNames.has(baseName(filePath))) return true;
    return false;
  }

  function extractAttachedFiles(ev) {
    const out = [];
    const seen = new Set();
    for (const arr of [ev && ev.attachments, ev && ev.files]) {
      if (!Array.isArray(arr)) continue;
      for (const item of arr) {
        const rawPath = typeof item === 'string' ? item : (item && typeof item === 'object' ? item.path : null);
        if (!rawPath || typeof rawPath !== 'string' || !hasNoScheme(rawPath.trim()) || isImagePath(rawPath) || seen.has(rawPath)) continue;
        seen.add(rawPath);
        const name = (item && typeof item === 'object' && typeof item.name === 'string' && item.name) || baseName(rawPath);
        const size = (item && typeof item === 'object' && Number.isFinite(item.size)) ? item.size : null;
        out.push({ path: rawPath, name, size, kind: mediaKindForPath(rawPath) || 'file' });
      }
    }
    return out;
  }

  function toolValEqual(a, b) {
    if (Object.is(a, b)) return true;
    if (a && b && typeof a === 'object' && typeof b === 'object') {
      return JSON.stringify(a) === JSON.stringify(b);
    }
    return false;
  }

  function sameToolEvent(a, b) {
    const keys = new Set([...Object.keys(a), ...Object.keys(b)]);
    keys.delete('rev');
    for (const k of keys) {
      if (!toolValEqual(a[k], b[k])) return false;
    }
    return true;
  }

  function mergeChatEvents(existing, incoming, reset) {
    if (reset) return Array.isArray(incoming) ? incoming.slice() : [];
    const list = Array.isArray(existing) ? existing.slice() : [];
    if (!Array.isArray(incoming) || !incoming.length) return list;
    const byId = new Map();
    const byCallId = new Map();
    for (let i = 0; i < list.length; i += 1) {
      if (list[i] && list[i].id) byId.set(list[i].id, i);
      if (list[i] && list[i].kind === 'tool' && list[i].callId) byCallId.set(list[i].callId, i);
    }
    for (const ev of incoming) {
      if (!ev || typeof ev !== 'object') continue;
      let idx = (ev.id && byId.has(ev.id)) ? byId.get(ev.id) : -1;
      let matchedByCall = false;
      if (idx === -1 && ev.bgUpdate && ev.callId && byCallId.has(ev.callId)) {
        idx = byCallId.get(ev.callId);
        matchedByCall = true;
      }
      if (idx !== -1) {
        const prev = list[idx];
        const prevRev = Number.isFinite(prev.rev) ? prev.rev : 0;
        const nextRev = Number.isFinite(ev.rev) ? ev.rev : 0;
        if (nextRev >= prevRev || (ev.bgUpdate && ev.kind === 'tool' && prev.kind === 'tool')) {
          if (ev.kind === 'tool' && prev.kind === 'tool') {
            const startTs = prev.ts || ev.ts;
            const prevDone = prev.status === 'ok' || prev.status === 'error' || prev.status === 'stopped';
            const nextDone = ev.status === 'ok' || ev.status === 'error' || ev.status === 'stopped';
            let durationSec = Number.isFinite(ev.durationSec) && ev.durationSec >= 0 ? ev.durationSec : undefined;
            const finishedNow = (prev.status === 'pending' || prev.status === 'running') && nextDone;
            if (durationSec === undefined && (finishedNow || (ev.bgUpdate && nextDone)) && prev.ts && ev.ts) {
              const t0 = Date.parse(prev.ts);
              const t1 = Date.parse(ev.ts);
              if (Number.isFinite(t0) && Number.isFinite(t1) && t1 >= t0) {
                durationSec = Math.round(t1 - t0) / 1000;
              }
            }
            if (durationSec === undefined && Number.isFinite(prev.durationSec) && prev.durationSec >= 0) {
              durationSec = prev.durationSec;
            }
            const nextOut = ev.output !== null && ev.output !== undefined ? ev.output : '';
            const prevOut = typeof prev.output === 'string' ? prev.output.trim() : '';
            const useNextOut = ev.bgUpdate
              ? Boolean(String(nextOut).trim() || !prevOut || isBgRunningStub(prevOut))
              : (ev.output !== null && ev.output !== undefined);
            const finalOut = useNextOut ? ev.output : prev.output;
            const merged = Object.assign({}, prev, ev, {
              id: matchedByCall ? prev.id : (ev.id || prev.id),
              rev: ev.bgUpdate ? Math.max(prevRev + 1, nextRev) : nextRev,
              tool: ev.tool || prev.tool || '',
              stepKind: ev.tool ? (ev.stepKind || prev.stepKind || 'other') : (prev.stepKind || ev.stepKind || 'other'),
              label: ev.tool ? (ev.label || prev.label || '') : (prev.label || ev.label || ''),
              input: ev.input !== null && ev.input !== undefined ? ev.input : prev.input,
              callId: ev.callId || prev.callId,
              ts: startTs,
              output: finalOut,
              text: typeof finalOut === 'string' ? finalOut : (ev.text || prev.text || ''),
            });
            if (ev.bgUpdate && prevDone && prev.tool) delete merged.bgUpdate;
            if (Number.isInteger(ev.exitCode)) merged.exitCode = ev.exitCode;
            else if (Number.isInteger(prev.exitCode)) merged.exitCode = prev.exitCode;
            const prevImgs = Array.isArray(prev.images) ? prev.images : [];
            const nextImgs = Array.isArray(ev.images) ? ev.images : [];
            if (prevImgs.length || nextImgs.length) {
              const seen = new Set();
              const combined = [];
              for (const im of [...prevImgs, ...nextImgs]) {
                if (!im || typeof im !== 'object') continue;
                const key = im.ref ? `r:${im.ref}` : `p:${im.path || ''}`;
                if (seen.has(key)) continue;
                seen.add(key);
                combined.push(im);
              }
              merged.images = combined;
            }
            if (durationSec !== undefined) merged.durationSec = durationSec;
            else delete merged.durationSec;
            if (ev.bgUpdate && sameToolEvent(prev, merged)) {
              list[idx] = prev;
            } else {
              list[idx] = merged;
              if (merged.id) byId.set(merged.id, idx);
              if (merged.callId) byCallId.set(merged.callId, idx);
            }
          } else {
            list[idx] = ev;
          }
        }
      } else {
        if (ev.id) byId.set(ev.id, list.length);
        if (ev.kind === 'tool' && ev.callId) byCallId.set(ev.callId, list.length);
        list.push(ev);
      }
    }
    return list;
  }

  window.DASH_TERM_CHAT_RUN = Object.freeze({
    isSessionDead,
    isTurnEnded,
    bgCommandLine,
    formatLocalTimestamps: TIME.formatLocalTimestamps,
    parseChatTsMs: TIME.parseChatTsMs,
    createChatTimeEl: TIME.createChatTimeEl,
    renderFoldSummary: TIME.renderFoldSummary,
    updateActiveTimes: TIME.updateActiveTimes,
    formatHookDisplay,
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
    foldKeyOf,
    captureScrollAnchor,
    restoreScrollAnchor,
    buildEmptyEl,
    IMAGE_EXT_RE,
    isImagePath,
    isVideoPath,
    isAudioPath,
    isPdfPath,
    mediaKindForPath,
    formatBytes,
    kindSvg,
    baseName,
    extractUploadedImages,
    dedupedImageSets,
    shouldSkipImage,
    extractAttachedFiles,
    mergeChatEvents,
  });
})();
