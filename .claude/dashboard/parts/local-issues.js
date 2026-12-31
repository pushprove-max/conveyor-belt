// SPDX-License-Identifier: Apache-2.0
// Inline Local Markdown Issue Composer & Viewer Drawer for projects with tracker.type === "local".
// Exposes window.DASH_LOCAL_ISSUES (healthRecords, isLocal, setTrackerType, openComposer, openIssue, parseLabelsInput, refreshTimes).
// Talks to:
//   GET   /api/tracker/local/issues/<n>?repo=<repo>
//   POST  /api/tracker/local/issues/check
//   POST  /api/tracker/local/issues
//   PATCH /api/tracker/local/issues/<n>
//   POST  /api/tracker/local/issues/<n>/comments
// All user text goes through textContent or DASH_APP.text.fill (CSP safe, no innerHTML).
(() => {
  'use strict';

  const ISSUE_TEMPLATE = '## Context\nDescribe the change.\n\n## Done when\n- Verify the expected behavior.\n';
  const TYPE_CACHE = new Map();

  function h(tag, cls, text) {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function fillText(el, txt) {
    if (window.DASH_APP && window.DASH_APP.text) {
      return window.DASH_APP.text.fill(el, String(txt ?? ''), null, new Set(), 'notes');
    }
    el.textContent = String(txt ?? '');
    return el;
  }

  function chip(text, tone) {
    const s = h('span', tone ? `chip chip-${tone}` : 'chip');
    s.append(h('span', null, text));
    return s;
  }

  function parseLabelsInput(text) {
    const out = [], seen = new Set();
    String(text || '').split(',').forEach((raw) => {
      const name = raw.trim();
      if (name && !seen.has(name)) { seen.add(name); out.push(name); }
    });
    return out;
  }

  function labelNames(issue) {
    const list = Array.isArray(issue && issue.labels) ? issue.labels : [];
    return list.map((item) => (typeof item === 'string' ? item : item && item.name ? String(item.name) : '')).filter(Boolean);
  }

  function healthRecords() {
    const hd = window.DASH_APP && typeof window.DASH_APP.partData === 'function' ? window.DASH_APP.partData('health') : null;
    return hd && Array.isArray(hd.records) ? hd.records : [];
  }

  function isLocal(repo) {
    if (!repo || typeof repo !== 'string') return false;
    const rec = healthRecords().find((r) => r && r.repo === repo);
    if (rec && typeof rec.trackerType === 'string') return rec.trackerType === 'local';
    return TYPE_CACHE.get(repo) === 'local';
  }

  function setTrackerType(repo, type) {
    if (repo && typeof type === 'string') TYPE_CACHE.set(repo, type);
  }

  async function apiJson(url, opts) {
    const res = await window.fetch(url, {
      credentials: 'same-origin',
      headers: opts && opts.body ? { 'Content-Type': 'application/json' } : undefined,
      ...opts,
    });
    let data;
    try { data = await res.json(); } catch { data = {}; }
    if (!res.ok) throw new Error(data.error || `Request failed (${res.status})`);
    return data;
  }

  let app;
  window.DASH_APP.core(given => { app = given; return {}; });

  function writeTime(el) {
    const ms = app.parse(el.dateTime);
    el.textContent = ms === null ? 'time not read' : app.stamp(ms, { date: true });
  }

  function issueTime(iso, prefix = '') {
    const hint = h('span', 'tracker-hint', prefix), time = h('time');
    if (typeof iso === 'string') time.dateTime = iso;
    writeTime(time);
    hint.append(time);
    return hint;
  }

  function refreshTimes() {
    document.querySelectorAll('.local-issue-drawer time').forEach(writeTime);
  }

  function banner(text, tone) {
    const b = h('div', `tracker-banner tracker-banner-${tone || 'warn'} local-issue-banner`);
    b.setAttribute('role', tone === 'bad' ? 'alert' : 'status');
    return fillText(b, text);
  }

  function field(labelText, control, hintText) {
    const wrap = h('div', 'tracker-field');
    wrap.append(h('label', 'tracker-label', labelText), control);
    if (hintText) wrap.append(h('span', 'tracker-hint', hintText));
    return wrap;
  }

  function resetDrawerHost(el) {
    document.querySelectorAll('#overlay-bg > .local-issue-drawer').forEach((x) => {
      if (x !== el && x.hidden) x.remove();
    });
  }

  function drawerShell(titleText, repo, actKind) {
    const el = h('aside', 'drawer board-drawer local-issue-drawer');
    el.setAttribute('role', 'dialog');
    el.setAttribute('aria-modal', 'true');
    el.setAttribute('aria-label', titleText);
    el.dataset.repo = repo;
    el.dataset.mode = actKind;
    const head = h('header', 'sheet-head');
    const left = h('div', 'local-issue-head-left');
    left.append(h('div', 'local-issue-kicker', `LOCAL MARKDOWN · ${repo}`), h('h2', null, titleText));
    const close = h('button', 'btn btn-quiet', 'Close');
    close.type = 'button';
    close.dataset.closeOverlay = '';
    head.append(left, close);
    const body = h('div', 'sheet-body local-issue-body');
    const foot = h('footer', 'sheet-foot local-issue-foot');
    el.append(head, body, foot);
    el.addEventListener('ct-overlay-close', () => clearDrawerFeedback(el));
    return { el, body, foot };
  }

  function showDrawer(el, first, opener) {
    if (window.CT_OVERLAYS && typeof window.CT_OVERLAYS.dialog === 'function') {
      window.CT_OVERLAYS.dialog(el, 'drawer', first, opener);
      resetDrawerHost(el);
      return;
    }
    const bg = document.getElementById('overlay-bg') || document.body;
    bg.hidden = false;
    el.hidden = false;
    bg.append(el);
    resetDrawerHost(el);
    if (first && window.DASH_FOCUS) window.DASH_FOCUS.focusInto(first);
  }

  function setComposerState(st, checkState) {
    st.check = checkState;
    const titleOk = Boolean(st.titleIn.value.trim());
    if (checkState.pending) {
      st.statusEl.className = 'local-issue-check';
      st.statusEl.textContent = 'Checking Done when…';
    } else {
      st.statusEl.className = `local-issue-check ${checkState.ok ? 'is-ok' : 'is-bad'}`;
      st.statusEl.textContent = checkState.ok
        ? `Done when valid (${checkState.items} ${checkState.items === 1 ? 'item' : 'items'}).`
        : (checkState.error || 'Could not validate Done when.');
    }
    const disabled = st.busy || !titleOk || checkState.pending || !checkState.ok;
    st.heldBtn.disabled = disabled;
    st.queueBtn.disabled = disabled;
  }

  function updateComposerValidation(st) {
    if (st.check) setComposerState(st, st.check);
  }

  async function runComposerCheck(st) {
    const seq = ++st.checkSeq;
    setComposerState(st, { pending: true, ok: false, items: 0, error: '' });
    try {
      const data = await apiJson('/api/tracker/local/issues/check', {
        method: 'POST',
        body: JSON.stringify({ body: st.bodyIn.value }),
      });
      if (seq !== st.checkSeq) return;
      setComposerState(st, {
        pending: false,
        ok: Boolean(data.ok),
        items: Number(data.items) || 0,
        error: data.error || '',
      });
    } catch (err) {
      if (seq !== st.checkSeq) return;
      setComposerState(st, {
        pending: false,
        ok: false,
        items: 0,
        error: err.message || 'Could not validate Done when.',
      });
    }
  }

  function startFeedback(btn, key, repo, page, running, done, el) {
    if (!window.ACT_FEEDBACK || !btn) return null;
    const orig = btn.dataset.afOrig || (btn.dataset.afOrig = btn.textContent);
    btn.dataset.focus = key;
    return window.ACT_FEEDBACK.start({
      key, focus: key, btn, repo, page, running, done,
      onDraw: () => {
        const live = el?.querySelector?.(`[data-focus="${key}"]`);
        if (live && !window.ACT_FEEDBACK.isActive(key)) { live.disabled = false; live.textContent = orig; }
        syncFeedback(el);
      },
    });
  }

  function syncFeedback(el) {
    if (el) window.ACT_FEEDBACK?.sync?.(el);
  }

  function clearFeedback(key) {
    window.ACT_FEEDBACK?.clear?.(key);
  }

  function clearFailedFeedback(key) {
    const af = window.ACT_FEEDBACK;
    const phase = key && af?.stateOf?.(key)?.phase;
    if (phase === 'bad' || phase === 'lost') af.clear?.(key);
  }

  function clearDrawerFeedback(el) {
    if (!el || typeof el.querySelectorAll !== 'function') return;
    for (const node of el.querySelectorAll('[data-focus]')) {
      clearFailedFeedback(node.dataset?.focus);
    }
  }

  function setViewerBusy(st, busy, activeBtn) {
    st.busy = busy;
    st.el.querySelectorAll('[data-act="local-edit"], [data-act="local-cancel-edit"], [data-act="local-close"], [data-act="local-reopen"], [data-act="local-save"], [data-act="local-comment-submit"]').forEach((b) => {
      if (b === activeBtn) return;
      if (busy) b.disabled = true;
      else b.disabled = b.dataset.act === 'local-edit' && st.editing;
    });
  }

  async function submitComposer(st, destination, btn) {
    if (st.busy) return;
    if (!st.titleIn.value.trim() || !st.check || st.check.pending || !st.check.ok) {
      updateComposerValidation(st);
      return;
    }
    st.busy = true;
    st.msgEl.replaceChildren();
    const otherBtn = destination === 'queue' ? st.heldBtn : st.queueBtn;
    otherBtn.disabled = true;
    const fb = startFeedback(btn, `local-issue:${st.repo}:create:${destination}`, st.repo, 'Local issues', 'Creating', 'Created', st.el);
    try {
      const payload = {
        repo: st.repo,
        title: st.titleIn.value.trim(),
        body: st.bodyIn.value,
        labels: parseLabelsInput(st.labelsIn.value),
        milestone: st.milestoneIn.value.trim() || null,
        destination,
      };
      const data = await apiJson('/api/tracker/local/issues', { method: 'POST', body: JSON.stringify(payload) });
      setTrackerType(st.repo, 'local');
      const num = data.issue && data.issue.number;
      const fact = `Created #${num} in ${destination === 'queue' ? 'Queue' : 'Held'}.`;
      clearFeedback(`local-issue:${st.repo}:create:${destination === 'queue' ? 'held' : 'queue'}`);
      fb?.ok({ doneText: 'Created', doneDetail: fact });
      openIssue(st.repo, num, st.opener, fb ? null : fact);
    } catch (err) {
      st.busy = false;
      const reason = err.message || 'Could not create issue.';
      if (fb) fb.fail({ reason });
      else st.msgEl.replaceChildren(banner(reason, 'bad'));
      updateComposerValidation(st);
    }
  }

  function buildComposerInputs() {
    const titleIn = h('input', 'field tracker-input');
    titleIn.type = 'text';
    titleIn.placeholder = 'Short summary of the task or bug';
    titleIn.dataset.act = 'local-title';
    const bodyIn = h('textarea', 'field tracker-input local-issue-textarea');
    bodyIn.rows = 10;
    bodyIn.value = ISSUE_TEMPLATE;
    bodyIn.dataset.act = 'local-body';
    const labelsIn = h('input', 'field tracker-input');
    labelsIn.type = 'text';
    labelsIn.placeholder = 'bug, P1, area:ui';
    labelsIn.dataset.act = 'local-labels';
    const milestoneIn = h('input', 'field tracker-input');
    milestoneIn.type = 'text';
    milestoneIn.placeholder = 'Optional milestone';
    milestoneIn.dataset.act = 'local-milestone';
    return { titleIn, bodyIn, labelsIn, milestoneIn };
  }

  function openComposer(repo, opener) {
    ['held', 'queue'].forEach((d) => clearFailedFeedback(`local-issue:${repo}:create:${d}`));
    const { el, body, foot } = drawerShell('New local issue', repo, 'composer');
    const msgEl = h('div', 'local-issue-msg');
    const inputs = buildComposerInputs();
    const statusEl = h('p', 'local-issue-check');
    statusEl.setAttribute('aria-live', 'polite');
    const heldBtn = h('button', 'btn', 'Create in Held');
    heldBtn.type = 'button';
    heldBtn.dataset.act = 'local-create-held';
    heldBtn.dataset.focus = `local-issue:${repo}:create:held`;
    const queueBtn = h('button', 'btn btn-primary', 'Create & Queue');
    queueBtn.type = 'button';
    queueBtn.dataset.act = 'local-create-queue';
    queueBtn.dataset.focus = `local-issue:${repo}:create:queue`;
    const st = { repo, opener, el, msgEl, statusEl, heldBtn, queueBtn, busy: false, checkSeq: 0, check: null, ...inputs };
    inputs.titleIn.addEventListener('input', () => updateComposerValidation(st));
    inputs.bodyIn.addEventListener('input', () => runComposerCheck(st));
    heldBtn.addEventListener('click', () => submitComposer(st, 'held', heldBtn));
    queueBtn.addEventListener('click', () => submitComposer(st, 'queue', queueBtn));
    body.append(
      msgEl,
      field('Title', inputs.titleIn),
      field('Body (Markdown)', inputs.bodyIn, 'Needs one "## Done when" section with "- <item>" bullets.'),
      statusEl,
      field('Labels', inputs.labelsIn, 'Comma-separated label names.'),
      field('Milestone', inputs.milestoneIn),
    );
    foot.append(heldBtn, queueBtn);
    showDrawer(el, inputs.titleIn, opener);
    runComposerCheck(st);
  }

  function renderMeta(issue) {
    const row = h('div', 'local-issue-meta');
    const isOpen = String(issue.state || '').toUpperCase() === 'OPEN';
    row.append(chip(isOpen ? 'Open' : 'Closed', isOpen ? 'ok' : 'quiet'));
    if (issue.stateReason) row.append(chip(String(issue.stateReason), 'info'));
    const author = issue.author && issue.author.login ? issue.author.login : 'owner';
    row.append(h('span', 'tracker-hint', `by ${author}`));
    if (issue.createdAt) row.append(issueTime(issue.createdAt, 'created '));
    if (issue.closedAt) row.append(issueTime(issue.closedAt, 'closed '));
    return row;
  }

  function renderLabelsRow(issue) {
    const names = labelNames(issue);
    if (!names.length && !issue.milestone) return null;
    const row = h('div', 'local-issue-labels');
    names.forEach((n) => row.append(chip(n, 'quiet')));
    if (issue.milestone && issue.milestone.title) row.append(chip(`Milestone: ${issue.milestone.title}`, 'info'));
    return row;
  }

  function renderComments(issue) {
    const wrap = h('section', 'local-issue-comments');
    const list = Array.isArray(issue.comments) ? issue.comments : [];
    wrap.append(h('h3', 'local-issue-subhead', `Comments (${list.length})`));
    if (!list.length) {
      wrap.append(h('p', 'tracker-hint', 'No comments yet.'));
      return wrap;
    }
    const ul = h('ul', 'local-issue-comment-list');
    list.forEach((c) => {
      const li = h('li', 'local-issue-comment');
      const head = h('div', 'local-issue-comment-head');
      const author = c.author && c.author.login ? c.author.login : 'owner';
      head.append(h('strong', null, author), issueTime(c.createdAt));
      li.append(head, fillText(h('div', 'local-issue-comment-body'), c.body || ''));
      ul.append(li);
    });
    wrap.append(ul);
    return wrap;
  }

  function renderEditorForm(st) {
    const form = h('div', 'local-issue-editor');
    const titleIn = h('input', 'field tracker-input');
    titleIn.type = 'text'; titleIn.value = st.issue.title || ''; titleIn.dataset.act = 'local-edit-title';
    const bodyIn = h('textarea', 'field tracker-input local-issue-textarea');
    bodyIn.rows = 8; bodyIn.value = st.issue.body || ''; bodyIn.dataset.act = 'local-edit-body';
    const labelsIn = h('input', 'field tracker-input');
    labelsIn.type = 'text'; labelsIn.value = labelNames(st.issue).join(', '); labelsIn.dataset.act = 'local-edit-labels';
    const msIn = h('input', 'field tracker-input');
    msIn.type = 'text'; msIn.value = st.issue.milestone && st.issue.milestone.title ? st.issue.milestone.title : '';
    msIn.dataset.act = 'local-edit-milestone';
    const saveBtn = h('button', 'btn btn-primary', 'Save changes');
    saveBtn.type = 'button'; saveBtn.dataset.act = 'local-save';
    saveBtn.dataset.focus = `local-issue:${st.repo}:${st.num}:save`;
    saveBtn.disabled = st.busy;
    const cancelBtn = h('button', 'btn btn-quiet', 'Cancel');
    cancelBtn.type = 'button'; cancelBtn.dataset.act = 'local-cancel-edit';
    cancelBtn.disabled = st.busy;
    saveBtn.addEventListener('click', () => patchIssue(st, {
      title: titleIn.value.trim(),
      body: bodyIn.value,
      labels: parseLabelsInput(labelsIn.value),
      milestone: msIn.value.trim() || null,
    }, { btn: saveBtn, key: saveBtn.dataset.focus, running: 'Saving', done: 'Saved', detail: 'Changes saved.' }, true));
    cancelBtn.addEventListener('click', () => {
      if (st.busy) return;
      clearFeedback(saveBtn.dataset.focus);
      st.editing = false;
      drawIssueView(st);
    });
    const acts = h('div', 'local-issue-actions');
    acts.append(saveBtn, cancelBtn);
    form.append(field('Title', titleIn), field('Body', bodyIn), field('Labels', labelsIn), field('Milestone', msIn), acts);
    return form;
  }

  function renderCommentForm(st) {
    const box = h('div', 'local-issue-add-comment');
    const ta = h('textarea', 'field tracker-input');
    ta.rows = 3; ta.placeholder = 'Write a comment…'; ta.dataset.act = 'local-comment-body';
    const sendBtn = h('button', 'btn', 'Post comment');
    sendBtn.type = 'button'; sendBtn.dataset.act = 'local-comment-submit';
    sendBtn.dataset.focus = `local-issue:${st.repo}:${st.num}:comment`;
    sendBtn.disabled = st.busy;
    sendBtn.addEventListener('click', () => postComment(st, ta, sendBtn));
    const acts = h('div', 'local-issue-actions');
    acts.append(sendBtn);
    box.append(field('Add comment', ta), acts);
    return box;
  }

  function renderViewerBody(st) {
    st.msgEl = h('div', 'local-issue-msg');
    const parts = [st.msgEl];
    if (st.notice) st.msgEl.append(banner(st.notice, 'ok'));
    parts.push(renderMeta(st.issue));
    const labelsRow = renderLabelsRow(st.issue);
    if (labelsRow) parts.push(labelsRow);
    if (st.editing) {
      parts.push(renderEditorForm(st));
    } else {
      const md = h('div', 'local-issue-md');
      fillText(md, st.issue.body || '');
      parts.push(md);
    }
    parts.push(renderComments(st.issue));
    parts.push(renderCommentForm(st));
    return parts;
  }

  function renderViewerFoot(st) {
    const parts = [];
    const isOpen = String(st.issue.state || '').toUpperCase() === 'OPEN';
    const editBtn = h('button', 'btn', st.editing ? 'Viewing' : 'Edit');
    editBtn.type = 'button'; editBtn.dataset.act = 'local-edit';
    editBtn.disabled = st.busy || st.editing;
    editBtn.addEventListener('click', () => {
      if (st.busy) return;
      clearFeedback(`local-issue:${st.repo}:${st.num}:save`);
      st.editing = true; st.notice = null;
      drawIssueView(st);
    });
    const stateBtn = h('button', 'btn', isOpen ? 'Close issue' : 'Reopen issue');
    stateBtn.type = 'button'; stateBtn.dataset.act = isOpen ? 'local-close' : 'local-reopen';
    stateBtn.dataset.focus = `local-issue:${st.repo}:${st.num}:${isOpen ? 'close' : 'reopen'}`;
    stateBtn.disabled = st.busy;
    const spec = isOpen
      ? { btn: stateBtn, key: stateBtn.dataset.focus, running: 'Closing', done: 'Closed', detail: 'Issue closed.' }
      : { btn: stateBtn, key: stateBtn.dataset.focus, running: 'Reopening', done: 'Reopened', detail: 'Issue reopened.' };
    stateBtn.addEventListener('click', () => patchIssue(
      st,
      isOpen ? { state: 'closed', stateReason: 'completed' } : { state: 'open' },
      spec,
      false,
    ));
    parts.push(editBtn, stateBtn);
    return parts;
  }

  function drawIssueView(st) {
    const titleEl = st.el.querySelector('header h2');
    if (titleEl && st.issue) titleEl.textContent = `#${st.issue.number} ${st.issue.title || ''}`.trim();
    st.body.replaceChildren(...renderViewerBody(st));
    st.foot.replaceChildren(...renderViewerFoot(st));
    syncFeedback(st.el);
  }

  async function patchIssue(st, changes, fbSpec, exitEdit) {
    if (st.busy) return;
    setViewerBusy(st, true, fbSpec.btn); st.notice = null;
    st.msgEl.replaceChildren();
    const fb = startFeedback(fbSpec.btn, fbSpec.key, st.repo, `Issue #${st.num}`, fbSpec.running, fbSpec.done, st.el);
    try {
      const data = await apiJson(`/api/tracker/local/issues/${st.num}`, {
        method: 'PATCH',
        body: JSON.stringify({ repo: st.repo, ...changes }),
      });
      st.issue = data.issue;
      if (exitEdit) st.editing = false;
      st.busy = false;
      const opp = fbSpec.key.endsWith(':close') ? fbSpec.key.replace(/:close$/, ':reopen')
        : fbSpec.key.endsWith(':reopen') ? fbSpec.key.replace(/:reopen$/, ':close') : null;
      if (opp) clearFeedback(opp);
      if (fb) fb.ok({ doneText: fbSpec.done, doneDetail: fbSpec.detail });
      else st.notice = fbSpec.detail;
      drawIssueView(st);
    } catch (err) {
      setViewerBusy(st, false, fb ? fbSpec.btn : null);
      const reason = err.message || 'Could not update issue.';
      if (fb) fb.fail({ reason });
      else st.msgEl.replaceChildren(banner(reason, 'bad'));
    }
  }

  async function postComment(st, ta, btn) {
    if (st.busy) return;
    const text = ta.value.trim();
    st.notice = null;
    if (!text) { st.msgEl.replaceChildren(banner('Comment cannot be empty.', 'bad')); return; }
    setViewerBusy(st, true, btn);
    st.msgEl.replaceChildren();
    const key = btn?.dataset?.focus || `local-issue:${st.repo}:${st.num}:comment`;
    const fb = startFeedback(btn, key, st.repo, `Issue #${st.num}`, 'Posting', 'Posted', st.el);
    try {
      const data = await apiJson(`/api/tracker/local/issues/${st.num}/comments`, {
        method: 'POST',
        body: JSON.stringify({ repo: st.repo, body: text }),
      });
      st.issue = data.issue;
      ta.value = '';
      st.busy = false;
      if (fb) fb.ok({ doneText: 'Posted', doneDetail: 'Comment posted.' });
      else st.notice = 'Comment posted.';
      drawIssueView(st);
    } catch (err) {
      setViewerBusy(st, false, fb ? btn : null);
      const reason = err.message || 'Could not post comment.';
      if (fb) fb.fail({ reason });
      else st.msgEl.replaceChildren(banner(reason, 'bad'));
    }
  }

  async function loadIssue(st) {
    try {
      const q = encodeURIComponent(st.repo);
      const data = await apiJson(`/api/tracker/local/issues/${st.num}?repo=${q}`, { method: 'GET' });
      setTrackerType(st.repo, 'local');
      st.issue = data.issue;
      drawIssueView(st);
    } catch (err) {
      st.body.replaceChildren(banner(err.message || `Could not load issue #${st.num}.`, 'bad'));
    }
  }

  function openIssue(repo, number, opener, notice) {
    const num = Number(number);
    const { el, body, foot } = drawerShell(`Issue #${num}`, repo, 'viewer');
    body.append(h('p', 'tracker-hint', `Loading #${num}…`));
    const st = { repo, num, el, body, foot, issue: null, editing: false, busy: false, notice: notice || null };
    showDrawer(el, el.querySelector('[data-close-overlay]'), opener);
    syncFeedback(el);
    loadIssue(st);
  }

  window.DASH_LOCAL_ISSUES = { healthRecords, isLocal, setTrackerType, openComposer, openIssue, parseLabelsInput, refreshTimes };
})();
