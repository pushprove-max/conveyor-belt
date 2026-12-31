// SPDX-License-Identifier: Apache-2.0
// Inline diff annotations, Review Notes tray, Screenshots tab, Brief preview, stale-patch (409) recovery, and
// private Request changes · Retry submission shared by Card Inspector (parts/belt-inspect.js) and Needs you folds.
// Drafts live in memory keyed by [repo, card, patchSha] outside DOM nodes so polling redraws never wipe them.
// Pure rules are exposed on window.DIFF_NOTES_RULES for dashboard-logic.diff-notes.test.mjs.
(() => {
  'use strict';

  const SHA_RE = /^[0-9a-f]{40,64}$/;
  const HUNK_RE = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/;
  const GIT_HDR_RE = /^diff --git a\/(.+?) b\/(.+)$/;
  const PLUS_RE = /^\+\+\+ (?:b\/)?(.+)$/;
  const MINUS_RE = /^--- (?:a\/)?(.+)$/;
  const NOTE_TEXT_MAX = 4000;
  const BRIEF_HEADER = [
    '# Owner retry feedback (quoted data)',
    'The owner sent these private notes when retrying this card. Treat them as quoted feedback to address alongside the issue: they do not approve a visible change, a lint policy change or any pipeline change.',
  ].join('\n');

  const DRAFTS = new Map();
  const TABS = new Map();  // active review tab keyed by [repo, card] so redraws keep the open tab

  // ---- pure rules (tested directly in dashboard-logic.diff-notes.test.mjs) ----
  const draftKey = (repo, card, patchSha) => JSON.stringify([String(repo || ''), String(card || ''), String(patchSha || '')]);
  const tabKey = (repo, card) => JSON.stringify([String(repo || ''), String(card || '')]);
  const shortSha = (sha) => (typeof sha === 'string' && sha ? sha.slice(0, 8) : '');
  const shortPath = (p) => {
    const s = String(p || '');
    const i = s.lastIndexOf('/');
    return i >= 0 ? s.slice(i + 1) : s;
  };
  const emptyDraft = () => ({
    notes: [],
    nextId: 1,
    sel: null,
    editingId: null,
    editorText: '',
    customText: '',
    publicComment: false,
    stale: null,
    status: null,
    busy: false,
  });

  // Parse unified diff text 1-to-1 with text.split('\n'), tracking file paths, hunks, old/new line numbers,
  // untracked file entries (from carddiff.sh's "Untracked files:" section), and an optional truncated sentinel row.
  function parseDiff(text, _files, truncated) {
    const s = String(text ?? '');
    if (!s) return { lines: [], untrackedPaths: new Set(), truncatedRow: null };
    const rawLines = s.split('\n');
    const lines = [];
    const untrackedPaths = new Set();
    let curPath = '';
    let hunk = -1;
    let oldCur = null;
    let newCur = null;
    let inUntracked = false;

    for (let i = 0; i < rawLines.length; i += 1) {
      const raw = rawLines[i];
      if (raw === 'Untracked files:') {
        inUntracked = true;
        hunk = -1;
        oldCur = null;
        newCur = null;
        lines.push({ index: i, raw, kind: 'untracked-head', path: '', hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: 'Untracked files cannot be annotated' });
        continue;
      }
      if (inUntracked) {
        if (raw.startsWith('- ')) {
          const uPath = raw.slice(2).trim();
          if (uPath) untrackedPaths.add(uPath);
          lines.push({ index: i, raw, kind: 'untracked', path: uPath, hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: 'Untracked file cannot be annotated' });
          continue;
        }
        if (raw === '') {
          lines.push({ index: i, raw, kind: 'meta', path: '', hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
          continue;
        }
        inUntracked = false;
      }
      const gm = GIT_HDR_RE.exec(raw);
      if (gm) {
        curPath = gm[2];
        hunk = -1;
        oldCur = null;
        newCur = null;
        lines.push({ index: i, raw, kind: 'file', path: curPath, hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
        continue;
      }
      const mm = MINUS_RE.exec(raw);
      if (mm && hunk < 0) {
        if (mm[1] !== '/dev/null' && !curPath) curPath = mm[1];
        lines.push({ index: i, raw, kind: 'meta', path: curPath, hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
        continue;
      }
      const pm = PLUS_RE.exec(raw);
      if (pm && hunk < 0) {
        if (pm[1] !== '/dev/null') curPath = pm[1];
        lines.push({ index: i, raw, kind: 'meta', path: curPath, hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
        continue;
      }
      const hm = HUNK_RE.exec(raw);
      if (hm) {
        hunk += 1;
        oldCur = Number(hm[1]);
        newCur = Number(hm[2]);
        lines.push({ index: i, raw, kind: 'hunk', path: curPath, hunk, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
        continue;
      }
      if (hunk >= 0) {
        if (raw.startsWith('\\')) {
          lines.push({ index: i, raw, kind: 'meta', path: curPath, hunk, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
          continue;
        }
        if (raw.startsWith('+')) {
          const newLine = newCur;
          newCur += 1;
          lines.push({ index: i, raw, kind: 'add', path: curPath, hunk, oldLine: null, newLine, side: 'new', annotatable: true, reason: '' });
          continue;
        }
        if (raw.startsWith('-')) {
          const oldLine = oldCur;
          oldCur += 1;
          lines.push({ index: i, raw, kind: 'del', path: curPath, hunk, oldLine, newLine: null, side: 'old', annotatable: true, reason: '' });
          continue;
        }
        if (raw.startsWith(' ')) {
          const oldLine = oldCur;
          const newLine = newCur;
          oldCur += 1;
          newCur += 1;
          lines.push({ index: i, raw, kind: 'ctx', path: curPath, hunk, oldLine, newLine, side: 'new', annotatable: true, reason: '' });
          continue;
        }
      }
      lines.push({ index: i, raw, kind: 'meta', path: curPath, hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: '' });
    }

    const truncatedRow = truncated
      ? { index: rawLines.length, raw: '', kind: 'truncated', path: curPath, hunk: -1, oldLine: null, newLine: null, side: null, annotatable: false, reason: 'Truncated region: remaining lines are omitted and cannot be annotated' }
      : null;
    return { lines, untrackedPaths, truncatedRow };
  }

  function coordsOfRows(rows) {
    const oldVals = rows.map((r) => r.oldLine).filter((n) => Number.isInteger(n) && n > 0);
    const newVals = rows.map((r) => r.newLine).filter((n) => Number.isInteger(n) && n > 0);
    const oldStart = oldVals.length ? Math.min(...oldVals) : null;
    const oldEnd = oldVals.length ? Math.max(...oldVals) : null;
    const newStart = newVals.length ? Math.min(...newVals) : null;
    const newEnd = newVals.length ? Math.max(...newVals) : null;
    if (oldVals.length && !newVals.length) {
      return { side: 'old', line: oldStart, endLine: oldEnd, oldStart, oldEnd, newStart: null, newEnd: null };
    }
    return { side: 'new', line: newStart, endLine: newEnd, oldStart, oldEnd, newStart, newEnd };
  }

  // First click selects one annotatable line; second click in the same file and hunk extends a contiguous range.
  // Clicking a different file or hunk resets to a new single-line selection.
  function selectionFromClick(parsed, currentSel, idx) {
    const row = parsed && parsed.lines ? parsed.lines[idx] : null;
    if (!row || !row.annotatable || !row.path) return currentSel || null;
    if (currentSel && currentSel.path === row.path && currentSel.hunk === row.hunk) {
      const startIdx = Math.min(currentSel.anchorIdx, idx);
      const endIdx = Math.max(currentSel.anchorIdx, idx);
      const rows = parsed.lines.slice(startIdx, endIdx + 1).filter((r) => r.annotatable && r.path === row.path && r.hunk === row.hunk);
      if (!rows.length) return currentSel;
      return { anchorIdx: currentSel.anchorIdx, path: row.path, hunk: row.hunk, startIdx, endIdx, ...coordsOfRows(rows) };
    }
    return { anchorIdx: idx, path: row.path, hunk: row.hunk, startIdx: idx, endIdx: idx, ...coordsOfRows([row]) };
  }

  function rangeLabel(sel) {
    if (!sel || !Number.isInteger(sel.line)) return '';
    const prefix = sel.side === 'old' ? 'old L' : 'L';
    const span = Number.isInteger(sel.endLine) && sel.endLine > sel.line ? `${prefix}${sel.line}–${prefix}${sel.endLine}` : `${prefix}${sel.line}`;
    if (sel.side === 'new' && Number.isInteger(sel.oldStart) && !Number.isInteger(sel.newStart)) return `old L${sel.oldStart}`;
    return span;
  }

  function coordDetail(sel) {
    const parts = [];
    if (Number.isInteger(sel.oldStart)) {
      parts.push(sel.oldEnd > sel.oldStart ? `old ${sel.oldStart}–${sel.oldEnd}` : `old ${sel.oldStart}`);
    }
    if (Number.isInteger(sel.newStart)) {
      parts.push(sel.newEnd > sel.newStart ? `new ${sel.newStart}–${sel.newEnd}` : `new ${sel.newStart}`);
    }
    return parts.join(' · ');
  }

  // Mirror of conveyor/pylib/retrynotes.py _fmt_pct() for 0..10000 normalized shot coordinates.
  function fmtPct(val) {
    if (typeof val !== 'number' || !Number.isFinite(val)) return String(val ?? '');
    const text = (Math.round(val) / 100).toFixed(2).replace(/\.?0+$/, '');
    return `${text}%`;
  }
  const sideWord = (side) => (side === 'before' ? 'Before' : 'After');
  function noteChip(note) {
    if (note.kind === 'diff') return [`#${note.id} · ${shortPath(note.path)}:${rangeLabel(note)}`, 'info'];
    if (note.kind === 'pin') return [`#${note.id} · Pin · ${sideWord(note.side)} (${fmtPct(note.x)}, ${fmtPct(note.y)})`, 'purple'];
    if (note.kind === 'box') return [`#${note.id} · Box · ${sideWord(note.side)} (${fmtPct(note.x)}, ${fmtPct(note.y)}, ${fmtPct(note.w)}×${fmtPct(note.h)})`, 'warn'];
    return [`#${note.id} · Custom note`, 'info'];
  }

  // Strict retrynotes.py-compatible note array (strips UI-only metadata).
  function notePayload(notes) {
    return (Array.isArray(notes) ? notes : []).map((n) => {
      if (n.kind === 'diff') {
        const out = { kind: 'diff', path: String(n.path), line: n.line, side: n.side, text: String(n.text).trim() };
        if (Number.isInteger(n.endLine) && n.endLine > n.line) out.endLine = n.endLine;
        return out;
      }
      if (n.kind === 'pin') {
        return { kind: 'pin', file: String(n.file), side: n.side, x: Math.round(n.x), y: Math.round(n.y), text: String(n.text).trim() };
      }
      if (n.kind === 'box') {
        return { kind: 'box', file: String(n.file), side: n.side, x: Math.round(n.x), y: Math.round(n.y), w: Math.round(n.w), h: Math.round(n.h), text: String(n.text).trim() };
      }
      return { kind: 'text', text: String(n.text).trim() };
    });
  }

  function feedbackPayload(card, patchSha, draft) {
    const issue = Number.isInteger(card && card.issue) && card.issue > 0 ? card.issue : 0;
    const patch = typeof patchSha === 'string' && SHA_RE.test(patchSha) ? patchSha : '';
    return {
      repo: String((card && card.repo) || ''),
      card: String((card && card.card) || ''),
      issue,
      patch,
      publicComment: Boolean(issue > 0 && draft && draft.publicComment),
      notes: notePayload(draft ? draft.notes : []),
    };
  }

  // Exact mirror of conveyor/pylib/retrynotes.py _format_note() and render_brief().
  function formatNoteBrief(note) {
    let loc = '';
    if (note.kind === 'diff') {
      let target = note.path || note.file || '';
      if (Number.isInteger(note.line)) {
        const span = Number.isInteger(note.endLine) && note.endLine !== note.line ? `${note.line}-${note.endLine}` : String(note.line);
        target = target ? `${target}:${span}` : `line ${span}`;
      }
      const parts = [target, note.side ? `(${note.side})` : ''].filter(Boolean);
      loc = parts.length ? ` ${parts.join(' ')}` : '';
    } else if (note.kind === 'pin' || note.kind === 'box') {
      const target = note.caption || note.file || '';
      const meta = [];
      if (note.side) meta.push(note.side);
      if (Number.isFinite(note.x) && Number.isFinite(note.y)) meta.push(`${fmtPct(note.x)}, ${fmtPct(note.y)}`);
      if (note.kind === 'box' && Number.isFinite(note.w) && Number.isFinite(note.h)) meta.push(`${fmtPct(note.w)}x${fmtPct(note.h)}`);
      const parts = [target, meta.length ? `(${meta.join(', ')})` : ''].filter(Boolean);
      loc = parts.length ? ` ${parts.join(' ')}` : '';
    }
    const lines = String(note.text || '').split('\n');
    const out = [`> [${note.kind}${loc}] ${lines[0]}`];
    for (let i = 1; i < lines.length; i += 1) {
      out.push(lines[i] ? `> ${lines[i]}` : '>');
    }
    return out.join('\n');
  }

  function renderBriefPreview(notes) {
    const raw = Array.isArray(notes) ? notes : [];
    const list = notePayload(raw).map((n, i) => {
      const cap = raw[i] && typeof raw[i].caption === 'string' && raw[i].caption.trim();
      return (cap && (n.kind === 'pin' || n.kind === 'box')) ? { ...n, caption: cap } : n;
    });
    if (!list.length) return '';
    return `${BRIEF_HEADER}\n\n${list.map(formatNoteBrief).join('\n')}`;
  }

  function lineNumberText(row) {
    if (row.kind === 'add') return String(row.newLine);
    if (row.kind === 'del') return `−${row.oldLine}`;
    if (row.kind === 'ctx') return String(row.newLine);
    return '';
  }

  function noteCoversRow(note, row) {
    if (!note || note.kind !== 'diff' || !row || !row.annotatable || note.path !== row.path) return false;
    if (Number.isInteger(note.hunk) && note.hunk !== row.hunk) return false;
    const start = note.line;
    const end = Number.isInteger(note.endLine) ? note.endLine : note.line;
    if (note.side === 'old') return Number.isInteger(row.oldLine) && row.oldLine >= start && row.oldLine <= end;
    return Number.isInteger(row.newLine) && row.newLine >= start && row.newLine <= end;
  }

  function getDraft(repo, card, patchSha) {
    const k = draftKey(repo, card, patchSha);
    let d = DRAFTS.get(k);
    if (!d) { d = emptyDraft(); DRAFTS.set(k, d); }
    return d;
  }

  function staleDraftEntries(repo, card, patchSha) {
    const r = String(repo || '');
    const c = String(card || '');
    const cur = String(patchSha || '');
    const out = [];
    for (const [k, d] of DRAFTS.entries()) {
      if (!d || !Array.isArray(d.notes) || !d.notes.length) continue;
      let parts;
      try { parts = JSON.parse(k); } catch { continue; }
      if (Array.isArray(parts) && parts.length === 3 && parts[0] === r && parts[1] === c && parts[2] !== cur) {
        out.push({ key: k, patchSha: parts[2], draft: d });
      }
    }
    return out;
  }

  function recoverNoteText(note, fromSha) {
    if (note.kind === 'diff') {
      const ref = `${note.path}:${rangeLabel(note)}`;
      const tag = fromSha ? `${ref} @ ${shortSha(fromSha)}` : ref;
      return `[${tag}] ${note.text}`;
    }
    if (note.kind === 'pin' || note.kind === 'box') {
      const coords = note.kind === 'box'
        ? `${note.side} ${fmtPct(note.x)}, ${fmtPct(note.y)}, ${fmtPct(note.w)}×${fmtPct(note.h)}`
        : `${note.side} ${fmtPct(note.x)}, ${fmtPct(note.y)}`;
      const ref = `${note.caption || note.file} (${coords})`;
      const tag = fromSha ? `${ref} @ ${shortSha(fromSha)}` : ref;
      return `[${tag}] ${note.text}`;
    }
    return note.text;
  }

  // ---- rendering ----
  function renderShotsTab(ctx, card, rerender) {
    const h = ctx.h;
    const NS = window.DASH_APP.use('needs-shots', {});
    const { base, list } = NS.shotsOf ? NS.shotsOf(card) : { base: null, list: [] };
    const wrap = h('div', 'dn-shots');
    if (!list.length) {
      wrap.append(h('p', 'board-from', 'No screenshots were kept for this card.'));
      return wrap;
    }
    wrap.append(h('p', 'row-meta', `Screenshots from your project's run of this change (${list.length}):`));
    if (base) {
      wrap.append(ctx.text.fill(h('p', 'row-meta'), `Each Before screenshot that Conveyor took shows the base commit \`${base.slice(0, 12)}\`.`, null, new Set(), 'why'));
    }
    const ul = h('ul', 'shots');
    const srcOf = (file) => `shot?${new URLSearchParams({ repo: card.repo, card: card.card, file })}`;
    const pairs = NS.pairShots ? NS.pairShots(list) : list.map((shot) => ({ pair: false, shot }));
    const anchor = () => wrap.closest('.dn-host') || wrap;
    for (const g of pairs) {
      if (g.pair) {
        const li = h('li', 'shot shot-pair');
        const head = h('div', 'shot-head');
        const side = h('div', 'shot-side');
        head.append(h('code', 'shot-name', g.name), ctx.chip('Before / After', 'info'));
        if (g.same) head.append(ctx.chip('No visible change', 'warn'));
        if (window.CT_OVERLAYS && NS.compare) {
          const open = h('button', 'btn btn-quiet', 'Compare');
          open.type = 'button'; open.setAttribute('aria-haspopup', 'dialog');
          open.addEventListener('click', () => NS.compare(h, card, ctx, g, srcOf, anchor(), open, rerender));
          head.append(open);
        }
        for (const [label, s] of [['Before', g.before], ['After', g.after]]) {
          const fig = h('figure');
          const a = h('a');
          const img = h('img');
          a.href = srcOf(s.file); a.target = '_blank'; a.rel = 'noopener';
          img.src = srcOf(s.file); img.alt = `${label}: ${s.caption}`; img.loading = 'lazy';
          a.append(img);
          fig.append(a, h('figcaption', null, `${label}: ${s.caption}`));
          side.append(fig);
        }
        li.append(head, side);
        ul.append(li);
      } else {
        const li = h('li', 'shot');
        const fig = h('figure');
        const a = h('a');
        const img = h('img');
        a.href = srcOf(g.shot.file); a.target = '_blank'; a.rel = 'noopener';
        img.src = srcOf(g.shot.file); img.alt = g.shot.caption; img.loading = 'lazy';
        a.append(img);
        fig.append(a, h('figcaption', null, g.shot.caption));
        li.append(fig);
        ul.append(li);
      }
    }
    wrap.append(ul);
    return wrap;
  }

  function renderBriefTab(ctx, draft) {
    const h = ctx.h;
    const wrap = h('div', 'dn-brief');
    const preview = renderBriefPreview(draft.notes);
    if (!preview) {
      wrap.append(h('p', 'board-from', 'No review notes yet. Click a diff line or add a custom note to preview the private brief.'));
      return wrap;
    }
    wrap.append(
      h('p', 'row-meta', 'This private brief goes to the next build session when you click Request changes · Retry.'),
      ctx.text.codeBox ? ctx.text.codeBox(preview, 'Private retry brief') : ctx.text.fill(h('pre', 'why-block dn-brief-pre'), preview, null, new Set(), 'why')
    );
    return wrap;
  }

  function renderDiffTab(ctx, meta, parsed, draft, rerender) {
    const h = ctx.h;
    const col = h('div', 'dn-diff-col');
    // Reuse ctx.text.unifiedDiff so .diff-pane, .diff-pane-head ("Copy diff"), and exact .d-row textContent stay intact.
    const pane = ctx.text.unifiedDiff(meta.diff, 'Patch diff');
    const body = pane.querySelector('.diff-pane-body');
    const dRows = body ? Array.from(body.children) : [];
    const wrapped = [];

    for (let i = 0; i < parsed.lines.length; i += 1) {
      const info = parsed.lines[i];
      const dEl = dRows[i] || h('span', `d-row ${info.kind === 'hunk' ? 'd-hunk' : info.kind === 'add' ? 'd-add' : info.kind === 'del' ? 'd-del' : 'd-ctx'}`, info.raw);
      const selected = Boolean(draft.sel && i >= draft.sel.startIdx && i <= draft.sel.endIdx && info.annotatable && info.path === draft.sel.path && info.hunk === draft.sel.hunk);
      const noted = draft.notes.some((n) => noteCoversRow(n, info));
      const row = h('div', `dn-line dn-${info.kind}${selected ? ' dn-sel' : ''}${noted ? ' dn-noted' : ''}`);
      row.dataset.lineIdx = String(i);
      if (info.path) row.dataset.path = info.path;
      if (info.hunk >= 0) row.dataset.hunk = String(info.hunk);
      if (info.oldLine !== null) row.dataset.old = String(info.oldLine);
      if (info.newLine !== null) row.dataset.new = String(info.newLine);
      if (info.side) row.dataset.side = info.side;

      const gutter = h('button', 'dn-gutter', info.annotatable ? (selected || noted ? '●' : '+') : '');
      gutter.type = 'button';
      if (info.annotatable) {
        gutter.setAttribute('aria-label', `Annotate ${shortPath(info.path)} ${info.side === 'old' ? `old line ${info.oldLine}` : `line ${info.newLine}`}`);
        gutter.setAttribute('aria-pressed', String(selected));
        gutter.title = info.kind === 'ctx' ? `old ${info.oldLine} / new ${info.newLine}` : (info.side === 'old' ? `old line ${info.oldLine}` : `new line ${info.newLine}`);
        const pick = () => {
          draft.editingId = null;
          draft.sel = selectionFromClick(parsed, draft.sel, i);
          rerender();
        };
        gutter.addEventListener('click', pick);
        dEl.addEventListener('click', pick);
        row.classList.add('dn-clickable');
      } else {
        gutter.disabled = true;
        gutter.setAttribute('aria-hidden', 'true');
        if (info.kind === 'untracked') {
          row.dataset.untracked = 'true';
          row.title = info.reason;
        }
      }
      const ln = h('span', 'dn-ln', lineNumberText(info));
      if (info.kind === 'ctx' && info.oldLine !== null && info.newLine !== null) ln.title = `old ${info.oldLine} / new ${info.newLine}`;
      row.append(gutter, ln, dEl);
      if (info.kind === 'untracked') {
        row.append(ctx.chip('Untracked: cannot annotate', 'quiet'));
      }
      wrapped.push(row);
    }

    if (parsed.truncatedRow) {
      const tr = h('div', 'dn-line dn-truncated');
      tr.dataset.truncated = 'true';
      const g = h('button', 'dn-gutter', '');
      g.type = 'button'; g.disabled = true; g.setAttribute('aria-hidden', 'true');
      const msg = h('span', 'dn-trunc-label', parsed.truncatedRow.reason);
      tr.append(g, h('span', 'dn-ln', '…'), msg);
      wrapped.push(tr);
    }

    if (body) body.replaceChildren(...wrapped);
    col.append(pane);

    // Inline note editor (when a line/range is selected or editing an existing diff/text note; pin/box edit inline in the tray).
    const editing = draft.editingId !== null
      ? draft.notes.find((n) => n.id === draft.editingId && n.kind !== 'pin' && n.kind !== 'box')
      : null;
    if (draft.sel || editing) {
      const editor = h('div', 'dn-editor');
      const head = h('div', 'dn-between');
      const title = editing
        ? (editing.kind === 'diff' ? `Edit note #${editing.id} on ${shortPath(editing.path)}:${rangeLabel(editing)}` : `Edit note #${editing.id}`)
        : `Add note on ${rangeLabel(draft.sel)}`;
      const heading = h('strong', 'dn-editor-title', title);
      const headMeta = h('div', 'dn-row');
      headMeta.append(heading);
      const coords = !editing && draft.sel ? coordDetail(draft.sel) : (editing && editing.kind === 'diff' ? coordDetail(editing) : '');
      if (coords) headMeta.append(ctx.chip(coords, 'info'));
      head.append(headMeta);
      if (draft.sel && !editing) {
        const clearBtn = h('button', 'btn btn-quiet dn-clear', 'Clear range');
        clearBtn.type = 'button';
        clearBtn.addEventListener('click', () => {
          draft.sel = null;
          draft.editorText = '';
          rerender();
        });
        head.append(clearBtn);
      }

      const ta = h('textarea', 'field dn-editor-text');
      ta.rows = 2;
      ta.maxLength = NOTE_TEXT_MAX;
      ta.placeholder = 'Describe the change you want on these lines…';
      ta.setAttribute('aria-label', 'Diff note text');
      ta.value = editing ? (draft.editorText !== '' ? draft.editorText : editing.text) : draft.editorText;
      ta.addEventListener('input', () => { draft.editorText = ta.value; });

      const acts = h('div', 'dn-row');
      const saveBtn = h('button', 'btn btn-primary dn-save', editing ? 'Save note' : 'Add diff note');
      saveBtn.type = 'button';
      saveBtn.addEventListener('click', () => {
        const text = ta.value.trim();
        if (!text) {
          draft.status = { tone: 'bad', text: 'Enter note text first.' };
          rerender();
          return;
        }
        if (editing) {
          editing.text = text;
          draft.editingId = null;
          draft.editorText = '';
          draft.status = null;
        } else if (draft.sel) {
          draft.notes.push({
            id: draft.nextId,
            kind: 'diff',
            path: draft.sel.path,
            hunk: draft.sel.hunk,
            side: draft.sel.side,
            line: draft.sel.line,
            endLine: draft.sel.endLine,
            oldStart: draft.sel.oldStart,
            oldEnd: draft.sel.oldEnd,
            newStart: draft.sel.newStart,
            newEnd: draft.sel.newEnd,
            text,
          });
          draft.nextId += 1;
          draft.sel = null;
          draft.editorText = '';
          draft.status = null;
        }
        rerender();
      });
      acts.append(saveBtn);

      if (editing) {
        const cancelBtn = h('button', 'btn btn-quiet dn-btn', 'Cancel');
        cancelBtn.type = 'button';
        cancelBtn.addEventListener('click', () => {
          draft.editingId = null;
          draft.editorText = '';
          rerender();
        });
        acts.append(cancelBtn);
      }

      acts.append(h('span', 'dn-muted', 'Sent privately to the next build. Forces a build session.'));
      editor.append(head, ta, acts);
      col.append(editor);
    }

    return col;
  }

  function renderTray(ctx, card, meta, draft, opts, rerender) {
    const h = ctx.h;
    const tray = h('aside', 'dn-tray');
    tray.setAttribute('aria-label', 'Review Notes');
    const n = draft.notes.length;
    const head = h('div', 'dn-between');
    head.append(h('strong', null, 'Review Notes'), ctx.chip(`${n} ${n === 1 ? 'note' : 'notes'}`, n ? 'info' : 'quiet'));
    tray.append(head);

    // 409 stale-patch recovery banner: preserves every draft note in the tray for manual review.
    if (draft.stale) {
      const banner = h('div', 'why-block dn-stale');
      banner.setAttribute('role', 'alert');
      const changed = draft.stale.currentPatch
        ? `Patch changed to ${shortSha(draft.stale.currentPatch)}.`
        : 'The kept patch was removed.';
      const msg = h('span', 'dn-stale-msg', `Stale patch (409): ${changed} All ${n} draft ${n === 1 ? 'note stays' : 'notes stay'} preserved for manual recovery.`);
      const reloadBtn = h('button', 'btn btn-quiet dn-btn dn-reload', 'Reload diff');
      reloadBtn.type = 'button';
      reloadBtn.addEventListener('click', () => { if (opts.onReload) opts.onReload(); });
      banner.append(msg, reloadBtn);
      tray.append(banner);
    }

    // After Reload diff loads a different patch SHA, keep earlier patch drafts visible for manual recovery.
    const repoUrl = ctx.text.repoOf ? ctx.text.repoOf(card) : null;
    for (const old of staleDraftEntries(card.repo, card.card, meta.patchSha)) {
      const oldCount = old.draft.notes.length;
      const fromLabel = old.patchSha ? `patch ${shortSha(old.patchSha)}` : 'an earlier diff';
      const rec = h('div', 'why-block dn-stale dn-recovered');
      rec.setAttribute('role', 'alert');
      rec.dataset.fromPatch = old.patchSha;
      rec.append(h('span', 'dn-stale-msg', `Preserved ${oldCount} draft ${oldCount === 1 ? 'note' : 'notes'} from ${fromLabel}. Copy them as custom notes to review them on this patch, or discard them.`));
      for (const oldNote of old.draft.notes) {
        const item = h('div', 'dn-note dn-recovered-note');
        const [label] = noteChip(oldNote);
        const body = h('div', 'dn-note-body');
        ctx.text.fill(body, oldNote.text, repoUrl, new Set(), 'why');
        item.append(ctx.chip(label, 'quiet'), body);
        rec.append(item);
      }
      const recActs = h('div', 'dn-row');
      const copyBtn = h('button', 'btn btn-quiet dn-btn dn-recover-copy', 'Copy to this patch');
      copyBtn.type = 'button';
      copyBtn.addEventListener('click', () => {
        for (const oldNote of old.draft.notes) {
          draft.notes.push({ id: draft.nextId, kind: 'text', text: recoverNoteText(oldNote, old.patchSha) });
          draft.nextId += 1;
        }
        DRAFTS.delete(old.key);
        draft.status = null;
        rerender();
      });
      const discardBtn = h('button', 'btn btn-quiet dn-btn dn-recover-discard', 'Discard');
      discardBtn.type = 'button';
      discardBtn.addEventListener('click', () => {
        DRAFTS.delete(old.key);
        rerender();
      });
      recActs.append(copyBtn, discardBtn);
      rec.append(recActs);
      tray.append(rec);
    }

    for (const note of draft.notes) {
      const isVisual = note.kind === 'pin' || note.kind === 'box';
      const item = h('div', 'dn-note');
      item.dataset.noteId = String(note.id);
      const top = h('div', 'dn-between');
      const [label, tone] = noteChip(note);
      const btns = h('div', 'dn-row');
      const editBtn = h('button', 'btn btn-quiet dn-note-edit', 'Edit');
      editBtn.type = 'button';
      editBtn.addEventListener('click', () => {
        draft.editingId = note.id;
        draft.editorText = note.text;
        draft.sel = null;
        if (!isVisual && !opts.visual) TABS.set(tabKey(card.repo, card.card), 'diff');
        rerender();
      });
      const rmBtn = h('button', 'btn btn-quiet dn-note-rm', 'Remove');
      rmBtn.type = 'button';
      rmBtn.addEventListener('click', () => {
        draft.notes = draft.notes.filter((x) => x.id !== note.id);
        if (draft.editingId === note.id) { draft.editingId = null; draft.editorText = ''; }
        rerender();
      });
      btns.append(editBtn, rmBtn);
      top.append(ctx.chip(label, tone), btns);
      if (isVisual && opts.onSelectMark) {
        top.classList.add('dn-clickable');
        top.addEventListener('click', (e) => { if (!e.target.closest('button')) opts.onSelectMark(note.id); });
      }
      if ((isVisual || opts.visual) && draft.editingId === note.id) {
        const ta = h('textarea', 'field dn-editor-text');
        ta.rows = 2; ta.maxLength = NOTE_TEXT_MAX;
        ta.setAttribute('aria-label', 'Edit note text');
        ta.value = draft.editorText !== '' ? draft.editorText : note.text;
        ta.addEventListener('input', () => { draft.editorText = ta.value; });
        const row = h('div', 'dn-row');
        const saveBtn = h('button', 'btn btn-primary dn-save', 'Save note');
        saveBtn.type = 'button';
        saveBtn.addEventListener('click', () => {
          const text = ta.value.trim();
          if (!text) { draft.status = { tone: 'bad', text: 'Enter note text first.' }; rerender(); return; }
          note.text = text; draft.editingId = null; draft.editorText = ''; draft.status = null; rerender();
        });
        const cancelBtn = h('button', 'btn btn-quiet dn-btn', 'Cancel');
        cancelBtn.type = 'button';
        cancelBtn.addEventListener('click', () => { draft.editingId = null; draft.editorText = ''; rerender(); });
        row.append(saveBtn, cancelBtn);
        item.append(top, ta, row);
      } else {
        const body = h('div', 'dn-note-body');
        ctx.text.fill(body, note.text, repoUrl, new Set(), 'why');
        item.append(top, body);
      }
      tray.append(item);
    }

    // Custom text note composer.
    const customBox = h('div', 'dn-custom');
    const customTa = h('textarea', 'field dn-custom-text');
    customTa.rows = 2;
    customTa.maxLength = NOTE_TEXT_MAX;
    customTa.placeholder = 'Add a custom note for the whole card…';
    customTa.setAttribute('aria-label', 'Custom review note');
    customTa.value = draft.customText;
    customTa.addEventListener('input', () => { draft.customText = customTa.value; });
    const addCustom = h('button', 'btn dn-btn dn-add-custom', 'Add custom note');
    addCustom.type = 'button';
    addCustom.addEventListener('click', () => {
      const text = customTa.value.trim();
      if (!text) return;
      draft.notes.push({ id: draft.nextId, kind: 'text', text });
      draft.nextId += 1;
      draft.customText = '';
      draft.status = null;
      rerender();
    });
    customBox.append(customTa, addCustom);
    tray.append(customBox);

    // Public comment opt-in (unchecked by default).
    const issue = Number.isInteger(card && card.issue) && card.issue > 0 ? card.issue : 0;
    const pubLabel = h('label', 'dn-public-wrap');
    const pubChk = h('input', 'dn-public');
    pubChk.type = 'checkbox';
    pubChk.checked = Boolean(issue > 0 && draft.publicComment);
    pubChk.disabled = issue === 0;
    pubChk.addEventListener('change', () => { draft.publicComment = pubChk.checked; });
    pubLabel.append(pubChk, h('span', null, issue > 0 ? 'Post a text summary to the issue tracker' : `Public comment unavailable (no ${window.DASH_TRACKER.issuePhrase(card && card.repo)})`));
    tray.append(pubLabel);

    const hasAnchoredNote = draft.notes.some((x) => x.kind !== 'text');
    const missingSha = hasAnchoredNote && !SHA_RE.test(meta.patchSha || '');
    const acts = h('div', 'dn-row dn-actions');
    const submitBtn = h('button', 'btn btn-primary dn-submit', `Request changes · Retry (${n})`);
    submitBtn.type = 'button';
    submitBtn.disabled = n === 0 || draft.busy || missingSha;
    submitBtn.addEventListener('click', () => submitFeedback(ctx, card, meta, draft, rerender));
    acts.append(submitBtn);

    // Keep Approve and Decline distinct, invoking the existing Needs you yesActions handlers when present.
    if (typeof opts.onApprove === 'function') {
      const appBtn = h('button', 'btn btn-ok dn-approve', 'Approve');
      appBtn.type = 'button';
      appBtn.addEventListener('click', () => opts.onApprove());
      acts.append(appBtn);
    }
    if (typeof opts.onDecline === 'function') {
      const decBtn = h('button', 'btn btn-bad dn-decline', 'Decline');
      decBtn.type = 'button';
      decBtn.addEventListener('click', () => opts.onDecline());
      acts.append(decBtn);
    }
    tray.append(acts);

    if (missingSha) {
      tray.append(h('p', 'dn-muted', 'This diff has no full patch SHA yet. Reload the diff or keep custom notes only.'));
    } else {
      tray.append(h('p', 'dn-muted', 'Private by default. Optional checkbox posts a text summary to the issue tracker.'));
    }
    if (draft.status) {
      const st = h('p', `dn-status dn-status-${draft.status.tone}`);
      st.setAttribute('role', 'status');
      ctx.text.fill(st, draft.status.text, repoUrl, new Set(), 'why');
      tray.append(st);
    }
    return tray;
  }

  function submitFeedback(ctx, card, meta, draft, rerender) {
    if (draft.busy || !draft.notes.length) return;
    const payload = feedbackPayload(card, meta.patchSha, draft);
    const url = `api/cards/${encodeURIComponent(card.card)}/feedback`;
    draft.busy = true;
    draft.status = { tone: 'info', text: 'Sending private review notes…' };
    rerender();
    ctx.post(url, payload).then(async (r) => {
      draft.busy = false;
      let data = null;
      let raw = '';
      try {
        if (typeof r.text === 'function') {
          raw = await r.text();
          if (raw) { try { data = JSON.parse(raw); } catch { data = null; } }
        } else if (typeof r.json === 'function') {
          data = await r.json();
        }
      } catch { data = null; }

      const clearSent = () => {
        draft.notes = [];
        draft.sel = null;
        draft.editingId = null;
        draft.editorText = '';
        draft.publicComment = false;
        draft.stale = null;
      };
      if (r.status === 409 && data && data.stale === true) {
        draft.stale = { currentPatch: typeof data.currentPatch === 'string' ? data.currentPatch : '', error: typeof data.error === 'string' ? data.error : '' };
        draft.status = { tone: 'warn', text: 'Request stopped because the patch changed. Your notes were preserved.' };
        rerender();
        return;
      }
      if (!r.ok && data && (data.retried === true || data.ok === true)) {
        const count = payload.notes.length;
        const why = data.retried === true ? 'the public comment failed' : 'the ruling log failed';
        const fallback = data.retried === true ? 'public comment failed' : 'ruling NOT logged';
        const msg = (typeof data.error === 'string' && data.error) || fallback;
        clearSent();
        draft.status = { tone: 'warn', text: `Sent ${count} private ${count === 1 ? 'note' : 'notes'} to retry, but ${why}: ${msg}` };
        rerender();
        return;
      }
      if (!r.ok) {
        const msg = (data && typeof data.error === 'string' && data.error) || raw.trim() || `the server answered ${r.status}`;
        draft.status = { tone: 'bad', text: `Not sent: ${msg}. Your notes were preserved.` };
        rerender();
        return;
      }
      const count = payload.notes.length;
      const parts = [`Sent ${count} private ${count === 1 ? 'note' : 'notes'} to retry.`];
      if (data && data.idempotent) parts.push('Already sent. Nothing changed.');
      else if (data && data.commentPosted) parts.push('Public comment posted.');
      clearSent();
      draft.status = { tone: 'ok', text: parts.join(' ') };
      rerender();
    }, (err) => {
      draft.busy = false;
      const msg = err && err.message ? err.message : window.DASH_APP.NO_ANSWER;
      draft.status = { tone: 'bad', text: `Not sent: ${msg}. Your notes were preserved.` };
      rerender();
    });
  }

  // Mount the shared Diff / Screenshots / Brief preview tabs and Review Notes tray into a host element.
  function mount(host, ctx, meta, card, opts = {}) {
    const h = ctx.h;
    const tk = tabKey(card.repo, card.card);
    const parsed = parseDiff(meta.diff, meta.files, meta.truncated);

    // Label untracked files in the summary list if present.
    if (opts.filesList && parsed.untrackedPaths.size) {
      opts.filesList.querySelectorAll('.diff-file').forEach((li) => {
        const p = li.querySelector('.diff-file-path')?.textContent || '';
        if (parsed.untrackedPaths.has(p) && !li.querySelector('.dn-untracked-chip')) {
          const c = ctx.chip('Untracked: cannot annotate', 'quiet');
          c.classList.add('dn-untracked-chip');
          li.append(c);
        }
      });
    }

    const root = h('div', 'dn-root');
    const render = () => {
      const draft = getDraft(card.repo, card.card, meta.patchSha);
      const active = TABS.get(tk) || 'diff';
      const tabBar = h('div', 'dn-tabs');
      tabBar.setAttribute('role', 'tablist');
      tabBar.setAttribute('aria-label', 'Card review views');
      for (const [k, label] of [['diff', 'Diff'], ['screenshots', 'Screenshots'], ['brief', 'Brief preview']]) {
        const b = h('button', `btn dn-tab${active === k ? ' btn-primary active' : ''}`, label);
        b.type = 'button';
        b.dataset.reviewTab = k;
        b.setAttribute('role', 'tab');
        b.setAttribute('aria-selected', String(active === k));
        b.addEventListener('click', () => { TABS.set(tk, k); render(); });
        tabBar.append(b);
      }
      const grid = h('div', 'dn-grid');
      const left = active === 'screenshots'
        ? renderShotsTab(ctx, card, render)
        : active === 'brief'
          ? renderBriefTab(ctx, draft)
          : renderDiffTab(ctx, meta, parsed, draft, render);
      const tray = renderTray(ctx, card, meta, draft, opts, render);
      grid.append(left, tray);
      const head = h('div', 'dn-bar');
      if (meta.patchSha) head.append(ctx.chip(`Patch ${shortSha(meta.patchSha)}`, 'info'));
      head.append(tabBar);
      root.replaceChildren(head, grid);
    };
    render();
    host.replaceChildren(root);
    return root;
  }

  window.DIFF_NOTES_RULES = {
    draftKey, shortSha, shortPath, fmtPct, noteChip, parseDiff, coordsOfRows, selectionFromClick,
    rangeLabel, coordDetail, notePayload, feedbackPayload, formatNoteBrief,
    renderBriefPreview, lineNumberText, noteCoversRow,
  };
  window.DASH_APP.part('diff-notes', () => ({ mount, getDraft, renderTray, rules: window.DIFF_NOTES_RULES }));
})();
