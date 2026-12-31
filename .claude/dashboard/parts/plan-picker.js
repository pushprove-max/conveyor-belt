// SPDX-License-Identifier: Apache-2.0
// Design Mode click-to-pick element picker on saved Plan mockups.
// Loads before plan-file.js (panels/index.js DASH_PARTS), which calls window.PLAN_PICKER.cardEl() and hold().
(() => {
  'use strict';
  const TOKEN_RE = /^[0-9a-f]{32}$/;
  const SHA_RE = /^[0-9a-f]{64}$/;
  const TAG_RE = /^[a-z][a-z0-9-]{0,31}$/;
  const LINE_MAX = 1000000;
  const LABEL_MAX = 200;
  const LINES_MAX = 2000;
  const sessions = new Map();  // planId -> { frame, url, token, digest, port, listener }

  const makeToken = () => {
    const bytes = new Uint8Array(16);
    window.crypto.getRandomValues(bytes);
    return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
  };

  function parseHash(hash) {
    const q = new URLSearchParams(String(hash || '').replace(/^#/, ''));
    const token = q.get('cb') || '', digest = q.get('d') || '';
    if (!TOKEN_RE.test(token) || !SHA_RE.test(digest)) return null;
    return { token, digest };
  }

  function frameUrl(repo, planId, v, token) {
    return `plan/mockup?repo=${encodeURIComponent(repo)}&id=${encodeURIComponent(planId)}&name=${encodeURIComponent(v.name)}&sha256=${v.digest}&pick=1#cb=${token}&d=${v.digest}`;
  }

  const cleanLabel = (raw) => Array.from(String(raw), (c) => {
    const code = c.charCodeAt(0);
    return (code <= 31 || code === 127) ? ' ' : c;
  }).join('').replace(/\s+/g, ' ').trim();

  function validateMessage(event, session) {
    if (!event || !session || !session.frame || !session.frame.contentWindow) return null;
    if (event.source !== session.frame.contentWindow) return null;
    if (event.origin !== 'null') return null;
    const d = event.data;
    if (!d || typeof d !== 'object' || Array.isArray(d)) return null;
    if (d.token !== session.token || d.digest !== session.digest) return null;
    if (d.type === 'cb-pick-ready') {
      if (!Array.isArray(d.lines) || d.lines.length > LINES_MAX) return null;
      if (!d.lines.every((n) => Number.isInteger(n) && n >= 1 && n <= LINE_MAX)) return null;
      return { type: 'cb-pick-ready', lines: d.lines.slice() };
    }
    if (d.type === 'cb-pick-select') {
      if (!Number.isInteger(d.line) || d.line < 1 || d.line > LINE_MAX) return null;
      if (!Number.isInteger(d.n) || d.n < 1 || d.n > LINE_MAX) return null;
      if (typeof d.tag !== 'string' || !TAG_RE.test(d.tag)) return null;
      if (typeof d.label !== 'string' || d.label.length > LABEL_MAX) return null;
      return { type: 'cb-pick-select', line: d.line, n: d.n, tag: d.tag, label: cleanLabel(d.label) };
    }
    return null;
  }

  function startTagLine(src, lines, row) {
    const line = row.line, text = lines[line - 1] || '';
    const openRe = new RegExp(`<${row.tag}(?![a-z0-9_-])`, 'i');
    if (row.tag === 'tab' || openRe.test(text)) return line;
    const pos = text.toLowerCase().indexOf('role="tab"');
    if (pos < 0) return line;
    let off = 0;
    for (let i = 0; i < line - 1; i += 1) off += lines[i].length + 1;
    const start = src.lastIndexOf('<', off + pos);
    if (start < 0) return line;
    return src.slice(0, start).split('\n').length;
  }

  function pickerRows(src, list, multi) {
    const PF = window.PLAN_FILE;
    const rs = PF.controlRows(src, list, multi);
    const text = String(src), lines = text.split('\n');
    const rows = rs.rows.map((r) => ({ ...r, from: startTagLine(text, lines, r) }));
    return { rows, bad: rs.bad };
  }

  function matchRow(rows, pick) {
    if (!pick || !Array.isArray(rows)) return null;
    const hits = rows.filter((r) => r.line === pick.line || r.from === pick.line);
    if (!hits.length) return null;
    return hits.find((r) => r.tag === pick.tag) || hits[0];
  }

  function markPresent(rows, presentLines) {
    if (!Array.isArray(presentLines)) return rows.map((r) => ({ ...r, inPreview: null }));
    const set = new Set(presentLines);
    return rows.map((r) => ({ ...r, inPreview: set.has(r.line) || set.has(r.from) }));
  }

  function syncStaleNotes(notes, activeDigest) {
    if (!Array.isArray(notes)) return [];
    return notes.map((n) => ({ ...n, stale: Boolean(activeDigest && n.digest !== activeDigest) }));
  }

  function formatReviseNote(note) {
    const where = note.stale ? `${note.mockupName}, stale ${String(note.digest || '').slice(0, 8)}` : note.mockupName;
    return `- M${note.line} ${note.tag} "${note.label}" (${where}): ${note.text}`;
  }

  const formatReviseNotes = (notes) => (Array.isArray(notes) ? notes.map(formatReviseNote).join('\n') : '');

  function appendToRevise(current, notes) {
    const added = formatReviseNotes(notes);
    if (!added) return String(current || '');
    const base = String(current || '').replace(/\s+$/, '');
    return base ? `${base}\n${added}` : added;
  }

  function stateOf(dr, id) {
    if (!dr.picker || typeof dr.picker !== 'object') dr.picker = {};
    if (!dr.picker[id]) {
      dr.picker[id] = { mode: 'pick', mobileTab: 'preview', selected: null, draftText: '', notes: [], nextNum: 1, presentLines: null, presentDigest: '' };
    }
    return dr.picker[id];
  }

  const fill = (ctx, el, s) => ctx.text.fill(el, s, '', new Set(), 'why');

  function sendPort(session, msg) {
    if (!session?.port) return;
    try {
      session.port.postMessage({ ...msg, token: session.token, digest: session.digest });
    } catch { /* port closed during frame teardown */ }
  }

  function syncBadges(session, notes) {
    if (!session) return;
    const badges = notes.filter((n) => !n.stale).map((n) => ({ line: n.from || n.line, n: n.n || 0, num: n.num, stale: false }));
    sendPort(session, { type: 'set-badges', badges });
  }

  function disposeSession(planId) {
    const old = sessions.get(planId);
    if (!old) return;
    if (old.listener) window.removeEventListener('message', old.listener);
    if (old.port?.close) old.port.close();
    sessions.delete(planId);
  }

  function initFrame(session, mode, notes) {
    if (!session.frame?.contentWindow || typeof window.MessageChannel !== 'function') return;
    if (session.port?.close) session.port.close();
    const ch = new window.MessageChannel();
    session.port = ch.port1;
    session.frame.contentWindow.postMessage({ type: 'cb-pick-init', token: session.token, digest: session.digest, mode }, '*', [ch.port2]);
    syncBadges(session, notes);
  }

  function ensureSession(planId, repo, v, st, onEvent) {
    const cur = sessions.get(planId);
    if (cur && cur.digest === v.digest && cur.name === v.name && cur.repo === repo) {
      cur.onEvent = onEvent;
      return cur;
    }
    disposeSession(planId);
    const token = makeToken();
    const url = frameUrl(repo, planId, v, token);
    const frame = document.createElement('iframe');
    frame.className = 'plan-picker-frame';
    frame.setAttribute('sandbox', 'allow-scripts');
    frame.setAttribute('referrerpolicy', 'no-referrer');
    frame.setAttribute('title', `Saved mockup preview: ${v.name}`);
    frame.dataset.plan = planId;
    frame.dataset.frameUrl = url;
    frame.src = url;
    const session = { planId, repo, name: v.name, digest: v.digest, token, url, frame, port: null, onEvent, listener: null };
    frame.addEventListener('load', () => {
      if (sessions.get(planId) === session) initFrame(session, st.mode, syncStaleNotes(st.notes, v.digest));
    });
    session.listener = (event) => {
      if (sessions.get(planId) !== session || !session.frame.isConnected) return;
      const msg = validateMessage(event, session);
      if (msg) session.onEvent?.(msg);
    };
    window.addEventListener('message', session.listener);
    sessions.set(planId, session);
    return session;
  }

  function hold(root) {
    const card = root.querySelector('.plan-picker-card');
    if (!card) return () => {};
    const planId = card.dataset.plan;
    const frame = card.querySelector('iframe.plan-picker-frame');
    const rail = card.querySelector('.plan-picker-rail');
    const railTop = rail ? rail.scrollTop : 0;
    const frameUrlNow = frame ? frame.dataset.frameUrl : '';
    return () => {
      const next = root.querySelector('.plan-picker-card');
      if (!next || next.dataset.plan !== planId) return;
      const nextFrame = next.querySelector('iframe.plan-picker-frame, .plan-picker-frame-slot');
      if (frame && nextFrame && nextFrame !== frame && nextFrame.dataset.frameUrl === frameUrlNow) {
        nextFrame.replaceWith(frame);
      }
      const nextRail = next.querySelector('.plan-picker-rail');
      if (nextRail) nextRail.scrollTop = railTop;
    };
  }

  function targetMockup(p, b) {
    const PF = window.PLAN_FILE;
    const vs = PF.versionsOf(p).list;
    if (!vs.length) return {};
    return PF.mapOf(vs, b);
  }

  function cardEl(h, ctx, api, b, multi) {
    const PF = window.PLAN_FILE;
    const p = api.plan, dr = api.dr, m = targetMockup(p, b);
    if (!m.v && !m.why) return null;
    const st = stateOf(dr, p.id);
    const v = m.v || null;
    const activeDigest = v ? v.digest : '';
    st.notes = syncStaleNotes(st.notes, activeDigest);
    if (st.presentDigest !== activeDigest) {
      st.presentLines = null;
      st.presentDigest = activeDigest;
      st.selected = null;
    }

    const card = h('article', 'plan-stage plan-picker-card');
    card.dataset.plan = p.id;
    card.dataset.mobileTab = st.mobileTab;
    card.dataset.mode = st.mode;

    const head = h('div', 'plan-picker-head');
    const headLeft = h('div', 'plan-bar-row');
    headLeft.append(
      h('strong', null, v ? `Saved Mockup: ${v.name}` : 'Saved Mockup'),
      ctx.chip('sandbox="allow-scripts" · closed Shadow DOM', 'ok'),
    );
    const modeGroup = h('div', 'plan-bar-row plan-picker-modes');
    modeGroup.setAttribute('role', 'group');
    modeGroup.setAttribute('aria-label', 'Mockup preview mode');
    const interactBtn = h('button', st.mode === 'interact' ? 'btn btn-primary' : 'btn', 'Interact');
    const pickBtn = h('button', st.mode === 'pick' ? 'btn btn-primary' : 'btn', 'Design Mode (Pick)');
    interactBtn.type = pickBtn.type = 'button';
    interactBtn.id = 'plan-picker-interact';
    pickBtn.id = 'plan-picker-pick';
    interactBtn.setAttribute('aria-pressed', String(st.mode === 'interact'));
    pickBtn.setAttribute('aria-pressed', String(st.mode === 'pick'));
    modeGroup.append(interactBtn, pickBtn);
    head.append(headLeft, modeGroup);
    card.append(head);

    if (m.why) {
      const warn = ctx.chip('', 'bad');
      fill(ctx, warn.lastChild, m.why);
      card.append(warn);
      return card;
    }

    const mobileTabs = h('div', 'plan-picker-mtabs');
    mobileTabs.setAttribute('role', 'tablist');
    mobileTabs.setAttribute('aria-label', 'Design Mode view');
    const tabPreview = h('button', st.mobileTab === 'preview' ? 'btn btn-primary' : 'btn', 'Preview');
    const tabNotes = h('button', st.mobileTab === 'notes' ? 'btn btn-primary' : 'btn', `Notes (${st.notes.length})`);
    tabPreview.type = tabNotes.type = 'button';
    tabPreview.id = 'plan-picker-tab-preview';
    tabNotes.id = 'plan-picker-tab-notes';
    tabPreview.setAttribute('role', 'tab');
    tabNotes.setAttribute('role', 'tab');
    tabPreview.setAttribute('aria-selected', String(st.mobileTab === 'preview'));
    tabNotes.setAttribute('aria-selected', String(st.mobileTab === 'notes'));
    mobileTabs.append(tabPreview, tabNotes);
    card.append(mobileTabs);

    const grid = h('div', 'plan-picker-grid');
    const frameWrap = h('div', 'plan-picker-frame-wrap');
    const frameHead = h('div', 'plan-picker-frame-head');
    const selChip = ctx.chip('', 'info');
    selChip.id = 'plan-picker-selected';
    frameHead.append(h('span', 'board-from', 'Embedded saved preview · hover highlights, tap locks badge'), selChip);

    const composer = h('div', 'plan-picker-composer');
    const compTitle = h('strong', null, 'Select an element or control row to pin a note');
    compTitle.id = 'plan-picker-comp-title';
    const compSub = h('span', 'board-from', '');
    compSub.id = 'plan-picker-comp-sub';
    const compInput = h('textarea', 'field');
    compInput.id = 'plan-picker-note-input';
    compInput.rows = 2;
    compInput.placeholder = 'Write a note for this element…';
    compInput.value = st.draftText || '';
    const compActs = h('div', 'plan-bar-row');
    const pinBtn = h('button', 'btn btn-primary', 'Pin note');
    pinBtn.type = 'button';
    pinBtn.id = 'plan-picker-pin';
    compActs.append(pinBtn);
    composer.append(compTitle, compSub, compInput, compActs);

    const rail = h('div', 'plan-picker-rail');
    const railHead = h('div', 'plan-picker-rail-head');
    const countChip = ctx.chip('', 'info');
    countChip.id = 'plan-picker-count';
    railHead.append(h('strong', null, 'Control Map & Notes'), countChip);
    const ctlBox = h('div', 'plan-picker-ctls');
    const noteBox = h('div', 'plan-picker-notes');
    const addReviseBtn = h('button', 'btn btn-primary', 'Add notes to Revise');
    addReviseBtn.type = 'button';
    addReviseBtn.id = 'plan-picker-add-revise';
    rail.append(railHead, ctlBox, noteBox, addReviseBtn);

    const canRevise = b.list.length > 0 && !p.frozen && p.filing == null;
    const doc = PF.readDoc(api.repo, p, v, api.paint);
    let rows = [];
    let rowBad = [];
    if (typeof doc.text === 'string') {
      const parsed = pickerRows(doc.text, b.list, multi);
      rows = parsed.rows;
      rowBad = parsed.bad;
    }

    const session = ensureSession(p.id, api.repo, v, st, (msg) => {
      if (msg.type === 'cb-pick-ready') {
        st.presentLines = msg.lines;
        st.presentDigest = v.digest;
        syncBadges(session, st.notes);
        drawDynamic();
        return;
      }
      if (msg.type === 'cb-pick-select') {
        const hit = matchRow(rows, msg);
        st.selected = {
          line: hit ? hit.line : msg.line,
          from: hit ? hit.from : msg.line,
          n: msg.n,
          tag: hit ? hit.tag : msg.tag,
          label: hit ? hit.label : msg.label,
          inPreview: true,
        };
        drawDynamic();
        ctx.focusQuiet?.(compInput);
      }
    });

    const liveCard = () => interactBtn.closest('.plan-picker-card') || card;

    function setMode(next) {
      st.mode = next === 'interact' ? 'interact' : 'pick';
      liveCard().dataset.mode = st.mode;
      interactBtn.className = st.mode === 'interact' ? 'btn btn-primary' : 'btn';
      pickBtn.className = st.mode === 'pick' ? 'btn btn-primary' : 'btn';
      interactBtn.setAttribute('aria-pressed', String(st.mode === 'interact'));
      pickBtn.setAttribute('aria-pressed', String(st.mode === 'pick'));
      sendPort(session, { type: 'set-mode', mode: st.mode });
    }

    function setMobileTab(next) {
      st.mobileTab = next === 'notes' ? 'notes' : 'preview';
      liveCard().dataset.mobileTab = st.mobileTab;
      tabPreview.className = st.mobileTab === 'preview' ? 'btn btn-primary' : 'btn';
      tabNotes.className = st.mobileTab === 'notes' ? 'btn btn-primary' : 'btn';
      tabPreview.setAttribute('aria-selected', String(st.mobileTab === 'preview'));
      tabNotes.setAttribute('aria-selected', String(st.mobileTab === 'notes'));
    }

    function drawDynamic() {
      st.notes = syncStaleNotes(st.notes, activeDigest);
      const nNotes = st.notes.length;
      const staleCount = st.notes.filter((n) => n.stale).length;
      countChip.lastChild.textContent = nNotes === 1 ? '1 note' : `${nNotes} notes`;
      tabNotes.textContent = `Notes (${nNotes})`;

      const sel = st.selected;
      if (sel) {
        selChip.hidden = false;
        selChip.lastChild.textContent = `Selected: M${sel.line} <${sel.tag}>`;
        compTitle.textContent = `Pin note to M${sel.line} ${sel.tag} "${sel.label}"`;
        compSub.textContent = sel.inPreview === false ? 'Not in preview — note attaches to the source control row.' : '';
        composer.classList.add('has-selection');
      } else {
        selChip.hidden = true;
        compTitle.textContent = 'Select an element or control row to pin a note';
        compSub.textContent = '';
        composer.classList.remove('has-selection');
      }
      pinBtn.disabled = !sel || !st.draftText.trim();

      addReviseBtn.textContent = nNotes === 1 ? 'Add 1 note to Revise' : `Add ${nNotes} notes to Revise`;
      addReviseBtn.disabled = !nNotes || !canRevise;
      addReviseBtn.title = !canRevise
        ? 'Draft the plan first to add notes to Revise.'
        : staleCount ? 'Includes stale notes marked with their earlier mockup digest.' : 'Append pinned notes to Revise without submitting.';

      const marked = markPresent(rows, st.presentLines);
      const ctlChildren = [];
      rowBad.forEach((s) => {
        const c = ctx.chip('', 'bad');
        fill(ctx, c.lastChild, s);
        ctlChildren.push(c);
      });
      if (doc.failed) {
        const c = ctx.chip('', 'bad');
        fill(ctx, c.lastChild, `The mockup could not be read: ${doc.failed}`);
        ctlChildren.push(c);
      } else if (typeof doc.text !== 'string') {
        ctlChildren.push(h('span', 'board-from', 'Reading the mockup'));
      } else if (!marked.length && !rowBad.length) {
        ctlChildren.push(h('span', 'board-from', 'No interactive controls detected in this mockup.'));
      }
      const matchedSel = sel ? matchRow(marked, sel) : null;
      marked.forEach((r) => {
        const isHl = Boolean(matchedSel && matchedSel.line === r.line);
        const btn = h('button', isHl ? 'plan-picker-ctl hl' : 'plan-picker-ctl');
        btn.type = 'button';
        btn.dataset.line = String(r.line);
        btn.dataset.from = String(r.from);
        const rowNotes = st.notes.filter((n) => !n.stale && (n.line === r.line || n.line === r.from)).length;
        const leftTxt = h('span');
        fill(ctx, leftTxt, `M${r.line} ${r.tag} "${r.label}"`);
        const badges = h('span', 'plan-bar-row');
        if (r.inPreview === false) badges.append(ctx.chip('Not in preview', 'warn'));
        if (rowNotes > 0) badges.append(ctx.chip(rowNotes === 1 ? '1 note' : `${rowNotes} notes`, 'ok'));
        else if (r.ats.length) r.ats.forEach((at) => badges.append(ctx.chip(at, 'info')));
        else badges.append(ctx.chip('No issue', 'warn'));
        btn.append(leftTxt, badges);
        btn.addEventListener('click', () => {
          st.selected = { line: r.line, from: r.from, n: 0, tag: r.tag, label: r.label, inPreview: r.inPreview };
          if (r.inPreview !== false) sendPort(session, { type: 'highlight', line: r.from, n: 0 });
          else sendPort(session, { type: 'clear-highlight' });
          drawDynamic();
          ctx.focusQuiet?.(compInput);
        });
        ctlChildren.push(btn);
      });
      ctlBox.replaceChildren(...ctlChildren);

      const noteChildren = st.notes.map((n) => {
        const box = h('div', n.stale ? 'plan-picker-note is-stale' : 'plan-picker-note');
        box.dataset.noteId = n.id;
        const top = h('div', 'plan-picker-note-head');
        const chip = ctx.chip(`#${n.num} · M${n.line} ${n.tag} "${n.label}"`, n.stale ? 'warn' : 'ok');
        const rm = h('button', 'btn btn-sm', 'Remove');
        rm.type = 'button';
        rm.addEventListener('click', () => {
          st.notes = st.notes.filter((x) => x.id !== n.id);
          syncBadges(session, st.notes);
          drawDynamic();
        });
        top.append(chip, rm);
        if (n.stale) top.append(ctx.chip(`Stale (${String(n.digest).slice(0, 8)})`, 'warn'));
        const body = h('div');
        fill(ctx, body, n.text);
        box.append(top, body);
        return box;
      });
      noteBox.replaceChildren(...noteChildren);
    }

    interactBtn.addEventListener('click', () => setMode('interact'));
    pickBtn.addEventListener('click', () => setMode('pick'));
    tabPreview.addEventListener('click', () => setMobileTab('preview'));
    tabNotes.addEventListener('click', () => setMobileTab('notes'));
    compInput.addEventListener('input', () => {
      st.draftText = compInput.value;
      pinBtn.disabled = !st.selected || !st.draftText.trim();
    });
    pinBtn.addEventListener('click', () => {
      const sel = st.selected, text = st.draftText.trim();
      if (!sel || !text) return;
      const num = st.nextNum++;
      st.notes.push({
        id: `${v.digest.slice(0, 8)}-${num}`,
        num,
        digest: v.digest,
        mockupName: v.name,
        line: sel.line,
        from: sel.from || sel.line,
        n: sel.n || 0,
        tag: sel.tag,
        label: sel.label,
        text,
        stale: false,
      });
      st.draftText = '';
      compInput.value = '';
      syncBadges(session, st.notes);
      drawDynamic();
    });
    addReviseBtn.addEventListener('click', () => {
      if (!st.notes.length || !canRevise) return;
      dr.reviseText ||= {};
      const next = appendToRevise(dr.reviseText[p.id] || '', st.notes);
      dr.reviseText[p.id] = next;
      const input = document.getElementById('plan-revise-input');
      if (input) {
        input.value = next;
        input.dispatchEvent(new window.Event('input', { bubbles: true }));
        ctx.focusQuiet?.(input);
      }
      ctx.say?.(st.notes.length === 1 ? 'Added 1 note to Revise.' : `Added ${st.notes.length} notes to Revise.`);
    });

    const keepLive = Boolean(session.frame.isConnected);
    const frameNode = keepLive ? h('div', 'plan-picker-frame-slot') : session.frame;
    if (keepLive) {
      frameNode.dataset.plan = p.id;
      frameNode.dataset.frameUrl = session.url;
    }
    frameWrap.append(frameHead, frameNode);
    grid.append(frameWrap, composer, rail);
    card.append(grid);
    drawDynamic();
    return card;
  }

  function mount(section, h, ctx, api, b, multi) {
    const card = cardEl(h, ctx, api, b, multi);
    if (card) section.append(card);
  }

  window.PLAN_PICKER = {
    makeToken,
    parseHash,
    frameUrl,
    validateMessage,
    pickerRows,
    matchRow,
    markPresent,
    syncStaleNotes,
    formatReviseNote,
    formatReviseNotes,
    appendToRevise,
    stateOf,
    disposeSession,
    hold,
    cardEl,
    mount,
  };
})();
