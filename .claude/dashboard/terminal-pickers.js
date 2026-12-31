// SPDX-License-Identifier: Apache-2.0
// Chat composer @ tracked-file picker, / discovered-skills picker, / CLI commands picker, and synced Quick Commands
// popover/bottom-sheet for /terminal (wired into terminal-chat-composer.js).
(() => {
  'use strict';

  const ALLOWED_CLIS = new Set(['claude', 'codex', 'opencode', 'antigravity']);
  const CMD_ID_RE = /^[A-Za-z0-9._-]{1,64}$/;
  const CMD_LABEL_MAX = 80;
  const CMD_TEXT_MAX = 4096;

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function isRemoteSession(session) {
    return Boolean(session && (session.kind === 'shell-host'
      || (typeof session.id === 'string' && session.id.startsWith('host-'))));
  }

  function detectActiveTrigger(text, caret) {
    const str = String(text || '');
    const pos = Number.isInteger(caret) ? Math.max(0, Math.min(caret, str.length)) : str.length;
    const before = str.slice(0, pos);
    const m = /(^|[\s(])(@([^\s@]*)|\/([^\s/]*))$/.exec(before);
    if (!m) return null;
    const token = m[2];
    const triggerChar = token[0];
    const query = triggerChar === '@' ? m[3] : m[4];
    const start = pos - token.length;
    return {
      kind: triggerChar === '@' ? 'file' : 'command',
      triggerChar,
      start,
      end: pos,
      query,
    };
  }

  function formatFileInsertion(rawPath) {
    const clean = String(rawPath || '').replace(/[\r\n`]/g, '').trim();
    return clean ? `\`${clean}\`` : '';
  }

  function formatCommandInsertion(item) {
    if (!item || typeof item !== 'object') return '';
    if (item.native === true && typeof item.insert === 'string' && item.insert.trim()) {
      return item.insert.trim();
    }
    const rawInsert = typeof item.insert === 'string' ? item.insert.trim() : '';
    if (rawInsert && !rawInsert.startsWith('/')) return rawInsert;
    const name = typeof item.name === 'string' ? item.name.trim() : '';
    const desc = typeof item.description === 'string' ? item.description.trim() : '';
    if (item.kind === 'skill') {
      return desc ? `Use skill ${name}: ${desc}` : `Use skill ${name}`;
    }
    return desc ? `${name}: ${desc}` : name;
  }

  function replaceTriggerRange(text, range, insertion) {
    const str = String(text || '');
    const ins = String(insertion || '');
    const start = range && Number.isInteger(range.start) ? Math.max(0, Math.min(range.start, str.length)) : str.length;
    const end = range && Number.isInteger(range.end) ? Math.max(start, Math.min(range.end, str.length)) : start;
    const after = str.slice(end);
    const needsSpace = ins && (!after || !/^\s/.test(after));
    const piece = needsSpace ? `${ins} ` : ins;
    const next = str.slice(0, start) + piece + after;
    return { text: next, caret: start + piece.length };
  }

  function canRunQuickCommand({ writable, working, sendingQueued }) {
    return Boolean(writable && !working && !sendingQueued);
  }

  function validateCommandDraft({ label, text, cli }) {
    const cleanLabel = String(label || '').trim();
    const rawText = String(text || '');
    const cleanCli = cli ? String(cli).trim() : '';
    if (!cleanLabel) return { ok: false, error: 'Enter a command label.' };
    if (cleanLabel.length > CMD_LABEL_MAX) return { ok: false, error: `Label must be ${CMD_LABEL_MAX} characters or fewer.` };
    if (!rawText.trim()) return { ok: false, error: 'Enter command text.' };
    if (rawText.length > CMD_TEXT_MAX) return { ok: false, error: `Command text must be ${CMD_TEXT_MAX} characters or fewer.` };
    if (cleanCli && !ALLOWED_CLIS.has(cleanCli)) return { ok: false, error: 'Invalid CLI filter.' };
    return {
      ok: true,
      entry: { label: cleanLabel, text: rawText, ...(cleanCli ? { cli: cleanCli } : {}) },
    };
  }

  function newCommandId(existing) {
    const used = new Set((Array.isArray(existing) ? existing : []).map((c) => c && c.id).filter(Boolean));
    for (let i = 1; i < 10000; i += 1) {
      const cand = `cmd-${Date.now().toString(36)}-${i}`;
      if (CMD_ID_RE.test(cand) && !used.has(cand)) return cand;
    }
    return `cmd-${Math.random().toString(36).slice(2, 10)}`;
  }

  function buildQuickCommandsPutBody({ repo, global, repoCommands }) {
    const body = {};
    if (Array.isArray(global)) body.global = global;
    if (repo && Array.isArray(repoCommands)) {
      body.repo = repo;
      body.repoCommands = repoCommands;
    }
    return body;
  }

  function keyboardInsetPx(win) {
    const vv = win && win.visualViewport;
    if (!vv) return 0;
    const innerH = Number(win.innerHeight) || 0;
    const vvH = Number(vv.height) || 0;
    const vvTop = Number(vv.offsetTop) || 0;
    return Math.max(0, Math.round(innerH - vvH - vvTop));
  }

  function createPickerState() {
    return {
      mode: null, // null | 'file' | 'command' | 'builtin' | 'quick'
      range: null,
      query: '',
      items: [],
      activeIdx: 0,
      loading: false,
      error: '',
      truncated: false,
      reqSeq: 0,
      quickSaveSeq: 0,
      suppressInput: false,
      quickGlobal: [],
      quickRepo: [],
      quickLoaded: false,
      quickSaving: false,
      managing: false,
      editScope: 'global',
      editId: null,
      editLabel: '',
      editText: '',
      editCli: '',
      editError: '',
      form: null, // the open Manage form in the page: { el, sync }
      listKey: '', // what the Quick Commands rows in the page were made from
      dom: null,
      vvHandler: null,
      rowObserver: null,
    };
  }

  function createTermPickers(deps) {
    const {
      state, actions, sessionOf, isSessionWritable, isEffectivelyWorking, isSendingQueued, submitTextNow,
    } = deps;

    function isEntryAlive(entry, seq) {
      if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
      if (!state.unlocked || state.unloading) return false;
      const p = entry.chat && entry.chat.composer && entry.chat.composer.pickers;
      if (!p) return false;
      if (seq !== undefined && seq !== p.reqSeq) return false;
      return true;
    }

    function pickerOf(entry) {
      const c = entry && entry.chat && entry.chat.composer;
      if (!c) return null;
      if (!c.pickers) c.pickers = createPickerState();
      return c.pickers;
    }

    function syncViewportInset(p) {
      if (!p || !p.dom || !p.dom.pop) return;
      const vv = window.visualViewport;
      if (!vv) return;
      // The sheet ends above the button row, so a second tap on its button can close it.
      const row = p.dom.row.getBoundingClientRect();
      const rowInset = row.height > 0 ? Math.round(window.innerHeight - row.top) : 0;
      const raised = Math.max(0, rowInset - keyboardInsetPx(window));
      p.dom.pop.style.setProperty('--kbd-inset', `${keyboardInsetPx(window) + raised}px`);
      const visible = Math.round(vv.height) - raised;
      if (visible > 0) p.dom.pop.style.setProperty('--picker-vvh', `${visible}px`);
    }

    function bindViewport(p) {
      if (p.vvHandler || !window.visualViewport) return;
      p.vvHandler = () => syncViewportInset(p);
      window.visualViewport.addEventListener('resize', p.vvHandler);
      window.visualViewport.addEventListener('scroll', p.vvHandler);
      // The page moves the button row only after the keyboard's own resize event.
      if (typeof window.ResizeObserver === 'function') {
        p.rowObserver = new window.ResizeObserver(p.vvHandler);
        p.rowObserver.observe(p.dom.wrap);
      }
    }

    function unbindViewport(p) {
      if (!p || !p.vvHandler || !window.visualViewport) return;
      window.visualViewport.removeEventListener('resize', p.vvHandler);
      window.visualViewport.removeEventListener('scroll', p.vvHandler);
      p.vvHandler = null;
      if (p.rowObserver) p.rowObserver.disconnect();
      p.rowObserver = null;
    }

    function attach(entry, dom) {
      const p = pickerOf(entry);
      if (!p || p.dom) return;

      const leftGroup = h(document, 'span', 'chat-cbar-left');
      const filesBtn = h(document, 'button', 'tbtn chat-picker-btn chat-files-btn', '@ Files');
      filesBtn.type = 'button';
      filesBtn.setAttribute('aria-expanded', 'false');

      const skillsBtn = h(document, 'button', 'tbtn chat-picker-btn chat-skills-btn', '/ Skills');
      skillsBtn.type = 'button';
      skillsBtn.setAttribute('aria-expanded', 'false');

      const commandsBtn = h(document, 'button', 'tbtn chat-picker-btn chat-commands-btn', '/ Commands');
      commandsBtn.type = 'button';
      commandsBtn.setAttribute('aria-expanded', 'false');

      const quickBtn = h(document, 'button', 'tbtn chat-picker-btn chat-quick-btn', 'Quick Commands');
      quickBtn.type = 'button';
      quickBtn.setAttribute('aria-expanded', 'false');

      const handoffBtn = h(document, 'button', 'tbtn chat-picker-btn chat-handoff-btn', 'Continue in…');
      handoffBtn.type = 'button';

      const cbar = dom.attachBtn && dom.attachBtn.parentNode;
      if (cbar) {
        leftGroup.append(dom.attachBtn, filesBtn, skillsBtn, commandsBtn, quickBtn, handoffBtn);
        cbar.insertBefore(leftGroup, cbar.firstChild);
      }

      const pop = h(document, 'section', 'chat-picker-pop');
      pop.hidden = true;
      pop.setAttribute('role', 'dialog');
      pop.setAttribute('aria-label', 'Composer picker');

      const head = h(document, 'div', 'chat-picker-head');
      const titleEl = h(document, 'strong', '', '');
      const headActs = h(document, 'span', 'chat-picker-head-acts');
      const manageBtn = h(document, 'button', 'tbtn chat-picker-manage', 'Manage');
      manageBtn.type = 'button';
      manageBtn.hidden = true;
      const closeBtn = h(document, 'button', 'tbtn chat-picker-close', 'Close');
      closeBtn.type = 'button';
      headActs.append(manageBtn, closeBtn);
      head.append(titleEl, headActs);

      const filterInput = h(document, 'input', 'chat-picker-filter');
      filterInput.type = 'search';
      filterInput.placeholder = 'Filter…';
      filterInput.setAttribute('aria-label', 'Filter suggestions');
      filterInput.autocomplete = 'off';
      filterInput.spellcheck = false;

      const errEl = h(document, 'div', 'tbanner bad chat-picker-err');
      errEl.setAttribute('role', 'alert');
      errEl.hidden = true;

      const body = h(document, 'div', 'chat-picker-body');
      pop.append(head, filterInput, errEl, body);
      dom.comp.append(pop);

      filesBtn.addEventListener('click', () => {
        if (p.mode === 'file') close(entry, true);
        else openSuggest(entry, 'file', '', null);
      });
      skillsBtn.addEventListener('click', () => {
        if (p.mode === 'command') close(entry, true);
        else openSuggest(entry, 'command', '', null);
      });
      commandsBtn.addEventListener('click', () => {
        if (p.mode === 'builtin') close(entry, true);
        else openSuggest(entry, 'builtin', '', null);
      });
      quickBtn.addEventListener('click', () => {
        if (p.mode === 'quick') close(entry, true);
        else openQuick(entry);
      });
      handoffBtn.addEventListener('click', () => {
        if (typeof actions.openHandoff === 'function') actions.openHandoff(entry.id, handoffBtn);
      });
      manageBtn.addEventListener('click', () => {
        p.managing = !p.managing;
        p.editId = null;
        p.editError = '';
        renderPop(entry);
      });
      closeBtn.addEventListener('click', () => close(entry, true));
      filterInput.addEventListener('input', () => {
        if (p.mode && p.mode !== 'quick') {
          p.query = filterInput.value;
          p.activeIdx = 0;
          fetchSuggest(entry, p.mode, p.query);
        }
      });
      filterInput.addEventListener('keydown', (ev) => {
        handleKeydown(entry, ev);
      });

      p.dom = { wrap: entry.chat.wrap, row: leftGroup, filesBtn, skillsBtn, commandsBtn, quickBtn, handoffBtn, pop, titleEl, manageBtn, closeBtn, filterInput, errEl, body };
    }

    function close(entry, restoreFocus) {
      const p = pickerOf(entry);
      if (!p || !p.mode) return false;
      p.mode = null;
      p.range = null;
      p.query = '';
      p.items = [];
      p.activeIdx = 0;
      p.loading = false;
      p.error = '';
      p.truncated = false;
      p.managing = false;
      p.editId = null;
      p.editError = '';
      p.reqSeq += 1;
      unbindViewport(p);
      if (p.dom && p.dom.pop) p.dom.pop.hidden = true;
      render(entry, entry.chat.composer.dom);
      if (restoreFocus && entry.chat && entry.chat.composer && entry.chat.composer.dom) {
        const input = entry.chat.composer.dom.input;
        if (input && typeof actions.focusQuiet === 'function') actions.focusQuiet(input);
      }
      return true;
    }

    function insertText(entry, insertion, range) {
      const c = entry.chat && entry.chat.composer;
      const dom = c && c.dom;
      if (!c || !dom || !dom.input || !insertion) return;
      const cur = c.draftText || dom.input.value || '';
      const activeRange = range || {
        start: Number.isInteger(dom.input.selectionStart) ? dom.input.selectionStart : cur.length,
        end: Number.isInteger(dom.input.selectionEnd) ? dom.input.selectionEnd : cur.length,
      };
      const replaced = replaceTriggerRange(cur, activeRange, insertion);
      c.draftText = replaced.text;
      dom.input.value = replaced.text;
      if (typeof dom.input.setSelectionRange === 'function') {
        dom.input.setSelectionRange(replaced.caret, replaced.caret);
      }
      const p = pickerOf(entry);
      if (p) p.suppressInput = true;
      try {
        dom.input.dispatchEvent(new window.Event('input', { bubbles: true }));
      } finally {
        if (p) p.suppressInput = false;
      }
    }

    function chooseSuggestItem(entry, item) {
      const p = pickerOf(entry);
      if (!p || !item) return;
      const range = p.range;
      const text = p.mode === 'file' ? formatFileInsertion(item.path || item.value || item.label) : formatCommandInsertion(item);
      close(entry, true);
      insertText(entry, text, range);
    }

    async function fetchSuggest(entry, kind, query) {
      const p = pickerOf(entry);
      if (!p) return;
      const session = sessionOf(entry.id);
      if (isRemoteSession(session)) {
        p.loading = false;
        p.items = [];
        p.error = 'Suggestions are not supported for remote sessions.';
        renderPop(entry);
        return;
      }
      const seq = (p.reqSeq += 1);
      p.loading = true;
      p.error = '';
      renderPop(entry);
      const url = `/api/terms/${encodeURIComponent(entry.id)}/suggest?kind=${encodeURIComponent(kind)}&q=${encodeURIComponent(query || '')}`;
      try {
        const res = await actions.fetchJson(url);
        if (!isEntryAlive(entry, seq)) return;
        p.items = Array.isArray(res && res.items) ? res.items : [];
        p.truncated = Boolean(res && res.truncated);
        p.activeIdx = 0;
        p.error = '';
      } catch (err) {
        if (!isEntryAlive(entry, seq)) return;
        p.items = [];
        p.truncated = false;
        p.error = err && err.message ? err.message : 'Could not load suggestions.';
      }
      p.loading = false;
      renderPop(entry);
    }

    function openSuggest(entry, kind, query, range) {
      const p = pickerOf(entry);
      if (!p || !isSessionWritable(entry)) return;
      // The rows of another picker are not a list of this one: handleKeydown reads them as the filter before.
      if (p.mode !== kind) p.items = [];
      p.mode = kind;
      p.query = query || '';
      p.range = range || null;
      p.managing = false;
      p.activeIdx = 0;
      p.error = '';
      bindViewport(p);
      if (p.dom && p.dom.filterInput) {
        p.dom.filterInput.value = p.query;
      }
      render(entry, entry.chat.composer.dom);
      fetchSuggest(entry, kind, p.query);
    }

    async function fetchQuickCommands(entry) {
      const p = pickerOf(entry);
      if (!p) return;
      const session = sessionOf(entry.id);
      const repo = session && session.repo ? session.repo : '';
      const seq = (p.reqSeq += 1);
      p.loading = true;
      p.error = '';
      renderPop(entry);
      const url = repo ? `/api/terms/commands?repo=${encodeURIComponent(repo)}` : '/api/terms/commands';
      try {
        const res = await actions.fetchJson(url);
        if (!isEntryAlive(entry, seq)) return;
        p.quickGlobal = Array.isArray(res && res.global) ? res.global : [];
        p.quickRepo = Array.isArray(res && res.repoCommands)
          ? res.repoCommands
          : (repo && res && res.repos && Array.isArray(res.repos[repo]) ? res.repos[repo] : []);
        p.quickLoaded = true;
        p.error = '';
      } catch (err) {
        if (!isEntryAlive(entry, seq)) return;
        p.error = err && err.message ? err.message : 'Could not load quick commands.';
      }
      p.loading = false;
      renderPop(entry);
    }

    function openQuick(entry) {
      const p = pickerOf(entry);
      if (!p || !state.unlocked) return;
      p.mode = 'quick';
      p.range = null;
      p.managing = false;
      p.editId = null;
      p.editError = '';
      bindViewport(p);
      render(entry, entry.chat.composer.dom);
      fetchQuickCommands(entry);
    }

    async function saveQuickScope(entry, scope, nextList) {
      const p = pickerOf(entry);
      if (!p || p.quickSaving) return;
      const session = sessionOf(entry.id);
      const repo = session && session.repo ? session.repo : '';
      if (scope === 'repo' && !repo) {
        p.editError = 'No project repo is attached to this session.';
        renderPop(entry);
        return;
      }
      const saveSeq = (p.quickSaveSeq += 1);
      p.quickSaving = true;
      p.editError = '';
      renderPop(entry);
      const payload = scope === 'repo'
        ? buildQuickCommandsPutBody({ repo, repoCommands: nextList })
        : buildQuickCommandsPutBody({ global: nextList });
      const url = repo ? `/api/terms/commands?repo=${encodeURIComponent(repo)}` : '/api/terms/commands';
      try {
        const res = await actions.putJson(url, payload);
        if (!isEntryAlive(entry) || saveSeq !== p.quickSaveSeq) return;
        p.quickGlobal = Array.isArray(res && res.global) ? res.global : p.quickGlobal;
        p.quickRepo = Array.isArray(res && res.repoCommands) ? res.repoCommands : p.quickRepo;
        p.quickLoaded = true;
        p.editId = null;
        p.editLabel = '';
        p.editText = '';
        p.editCli = '';
        p.editError = '';
        dropForm(p);
      } catch (err) {
        if (!isEntryAlive(entry) || saveSeq !== p.quickSaveSeq) return;
        p.editError = err && err.message ? err.message : 'Could not save quick commands.';
      } finally {
        if (saveSeq === p.quickSaveSeq) p.quickSaving = false;
      }
      if (isEntryAlive(entry) && p.mode === 'quick') renderPop(entry);
    }

    // The next render makes a new Manage form. Every other render keeps the form, and so the focus, caret and keyboard.
    function dropForm(p) {
      if (p.form) p.form.el.remove();
      p.form = null;
    }

    function clearBody(p) {
      dropForm(p);
      p.listKey = '';
      p.dom.body.textContent = '';
    }

    function renderQuickSection(entry, p, title, scope, list) {
      const wrap = [];
      wrap.push(h(document, 'div', 'chat-picker-sec', title));
      if (!list.length) {
        wrap.push(h(document, 'div', 'chat-picker-empty', `No ${scope === 'repo' ? 'project' : 'global'} commands saved.`));
        return wrap;
      }
      for (const cmd of list) {
        const row = h(document, 'div', 'chat-picker-row');
        row.dataset.commandId = cmd.id;
        row.dataset.commandScope = scope;
        const info = h(document, 'div', 'chat-picker-item-btn');
        const main = h(document, 'span', 'chat-picker-item-main');
        main.append(h(document, 'strong', '', cmd.label));
        if (cmd.cli) main.append(h(document, 'span', `chip chip-cli-${cmd.cli}`, cmd.cli));
        info.append(main, h(document, 'span', 'chat-picker-desc mono', cmd.text));

        const acts = h(document, 'span', 'chat-picker-acts');
        if (p.managing) {
          const editBtn = h(document, 'button', 'tbtn', 'Edit');
          editBtn.type = 'button';
          editBtn.addEventListener('click', () => {
            p.editScope = scope;
            p.editId = cmd.id;
            p.editLabel = cmd.label;
            p.editText = cmd.text;
            p.editCli = cmd.cli || '';
            p.editError = '';
            dropForm(p);
            renderPop(entry);
          });
          const delBtn = h(document, 'button', 'tbtn btn-bad', 'Delete');
          delBtn.type = 'button';
          delBtn.addEventListener('click', () => {
            const next = list.filter((it) => it.id !== cmd.id);
            saveQuickScope(entry, scope, next);
          });
          acts.append(editBtn, delBtn);
        } else {
          const insBtn = h(document, 'button', 'tbtn chat-cmd-insert', 'Insert');
          insBtn.type = 'button';
          insBtn.addEventListener('click', () => {
            close(entry, true);
            insertText(entry, cmd.text, null);
          });
          const runBtn = h(document, 'button', 'tbtn btn-pri chat-cmd-run', 'Run');
          runBtn.type = 'button';
          runBtn.setAttribute('aria-label', `Run ${cmd.label}`);
          runBtn.addEventListener('click', () => {
            const sess = sessionOf(entry.id);
            if (!canRunQuickCommand({
              writable: isSessionWritable(entry),
              working: isEffectivelyWorking(entry) || Boolean(sess && !sess.dead && sess.agentState === 'working'),
              sendingQueued: isSendingQueued(entry),
            })) return;
            close(entry, false);
            submitTextNow(entry, cmd.text);
          });
          acts.append(insBtn, runBtn);
        }
        row.append(info, acts);
        wrap.push(row);
      }
      return wrap;
    }

    // Sets the button states of the rows in place.
    function syncQuickRows(entry, p, session) {
      const rowButtons = (sel) => p.dom.body.querySelectorAll(`.chat-picker-row ${sel}`);
      if (p.managing) {
        for (const btn of rowButtons('button')) btn.disabled = p.quickSaving;
        return;
      }
      const writable = isSessionWritable(entry);
      const runAllowed = canRunQuickCommand({
        writable,
        working: isEffectivelyWorking(entry) || Boolean(session && !session.dead && session.agentState === 'working'),
        sendingQueued: isSendingQueued(entry),
      });
      for (const btn of rowButtons('.chat-cmd-insert')) btn.disabled = !writable;
      for (const btn of rowButtons('.chat-cmd-run')) {
        btn.disabled = !runAllowed;
        btn.title = runAllowed ? 'Run immediately' : 'Unavailable while busy or locked';
      }
    }

    function renderQuickBody(entry, p) {
      const { body } = p.dom;
      const session = sessionOf(entry.id);
      const repo = session && session.repo ? session.repo : '';
      if (!p.managing) dropForm(p);
      else if (!p.form) {
        p.form = renderManageForm(entry, p);
        body.prepend(p.form.el);
      }
      if (p.form) p.form.sync();
      const listKey = JSON.stringify([p.managing, repo, p.quickGlobal, p.quickRepo]);
      if (listKey !== p.listKey) {
        p.listKey = listKey;
        for (const el of [...body.children]) if (!p.form || el !== p.form.el) el.remove();
        body.append(...renderQuickSection(entry, p, 'Global', 'global', p.quickGlobal));
        if (repo) body.append(...renderQuickSection(entry, p, `Project (${repo})`, 'repo', p.quickRepo));
      }
      syncQuickRows(entry, p, session);
    }

    function renderManageForm(entry, p) {
      const session = sessionOf(entry.id);
      const repo = session && session.repo ? session.repo : '';
      const form = h(document, 'form', 'chat-picker-form');
      form.noValidate = true;

      const labelInput = h(document, 'input');
      labelInput.type = 'text';
      labelInput.placeholder = 'Label (e.g. Check diff & tests)';
      labelInput.setAttribute('aria-label', 'Command label');
      labelInput.value = p.editLabel;

      const textInput = h(document, 'textarea');
      textInput.placeholder = 'Prompt or command text';
      textInput.setAttribute('aria-label', 'Command text');
      textInput.value = p.editText;

      const metaRow = h(document, 'div', 'chat-picker-form-row');
      const scopeSel = h(document, 'select');
      scopeSel.setAttribute('aria-label', 'Command scope');
      const optGlobal = h(document, 'option', '', 'Global');
      optGlobal.value = 'global';
      scopeSel.append(optGlobal);
      if (repo) {
        const optRepo = h(document, 'option', '', `Project (${repo})`);
        optRepo.value = 'repo';
        scopeSel.append(optRepo);
      }
      scopeSel.value = (p.editScope === 'repo' && repo) ? 'repo' : 'global';
      scopeSel.disabled = Boolean(p.editId);

      const cliSel = h(document, 'select');
      cliSel.setAttribute('aria-label', 'CLI filter');
      for (const [val, text] of [['', 'Any CLI'], ['claude', 'Claude'], ['codex', 'Codex'], ['opencode', 'OpenCode'], ['antigravity', 'Antigravity']]) {
        const opt = h(document, 'option', '', text);
        opt.value = val;
        cliSel.append(opt);
      }
      cliSel.value = p.editCli || '';
      metaRow.append(scopeSel, cliSel);

      const editErr = h(document, 'div', 'tbanner bad chat-picker-err');
      editErr.setAttribute('role', 'alert');

      const acts = h(document, 'div', 'chat-picker-form-acts');
      if (p.editId) {
        const cancelEditBtn = h(document, 'button', 'tbtn', 'Cancel edit');
        cancelEditBtn.type = 'button';
        cancelEditBtn.addEventListener('click', () => {
          p.editId = null;
          p.editLabel = '';
          p.editText = '';
          p.editCli = '';
          p.editError = '';
          dropForm(p);
          renderPop(entry);
        });
        acts.append(cancelEditBtn);
      }
      const saveBtn = h(document, 'button', 'tbtn btn-pri chat-cmd-save', p.editId ? 'Save changes' : 'Add command');
      saveBtn.type = 'submit';
      acts.append(saveBtn);

      labelInput.addEventListener('input', () => { p.editLabel = labelInput.value; });
      textInput.addEventListener('input', () => { p.editText = textInput.value; });
      scopeSel.addEventListener('change', () => { p.editScope = scopeSel.value; });
      cliSel.addEventListener('change', () => { p.editCli = cliSel.value; });

      form.addEventListener('submit', (ev) => {
        ev.preventDefault();
        const checked = validateCommandDraft({ label: labelInput.value, text: textInput.value, cli: cliSel.value });
        if (!checked.ok) {
          p.editError = checked.error;
          renderPop(entry);
          return;
        }
        const scope = scopeSel.value === 'repo' ? 'repo' : 'global';
        const srcList = scope === 'repo' ? p.quickRepo : p.quickGlobal;
        let nextList;
        if (p.editId) {
          nextList = srcList.map((it) => (it.id === p.editId ? { id: it.id, ...checked.entry } : it));
        } else {
          nextList = srcList.concat([{ id: newCommandId(srcList), ...checked.entry }]);
        }
        saveQuickScope(entry, scope, nextList);
      });

      form.append(labelInput, textInput, metaRow, editErr, acts);
      return {
        el: form,
        sync() {
          // An alert is read out again each time its text is set.
          if (editErr.textContent !== p.editError) editErr.textContent = p.editError;
          editErr.hidden = !p.editError;
          saveBtn.disabled = p.quickSaving;
        },
      };
    }

    function renderPop(entry) {
      const p = pickerOf(entry);
      if (!p || !p.dom) return;
      const d = p.dom;
      const open = Boolean(p.mode);
      d.pop.hidden = !open;
      d.filesBtn.classList.toggle('on', p.mode === 'file');
      d.filesBtn.setAttribute('aria-expanded', String(p.mode === 'file'));
      d.skillsBtn.classList.toggle('on', p.mode === 'command');
      d.skillsBtn.setAttribute('aria-expanded', String(p.mode === 'command'));
      d.commandsBtn.classList.toggle('on', p.mode === 'builtin');
      d.commandsBtn.setAttribute('aria-expanded', String(p.mode === 'builtin'));
      d.quickBtn.classList.toggle('on', p.mode === 'quick');
      d.quickBtn.setAttribute('aria-expanded', String(p.mode === 'quick'));
      if (!open) return;
      syncViewportInset(p);
      const session = sessionOf(entry.id);
      const cliName = window.DASH_TERM_UI.sessionCliLabel(session);

      d.pop.dataset.pickerMode = p.mode;
      d.manageBtn.hidden = p.mode !== 'quick';
      d.manageBtn.textContent = p.managing ? 'Done' : 'Manage';
      d.filterInput.hidden = p.mode === 'quick';
      d.errEl.textContent = p.error;
      d.errEl.hidden = !p.error;

      if (p.mode === 'file') {
        d.titleEl.textContent = '@ Tracked files · Inserts backticked path';
        d.filterInput.placeholder = 'Filter tracked files…';
      } else if (p.mode === 'command') {
        d.titleEl.textContent = '/ Skills & commands';
        d.filterInput.placeholder = 'Filter commands and skills…';
      } else if (p.mode === 'builtin') {
        d.titleEl.textContent = `/ Commands of ${cliName}`;
        d.filterInput.placeholder = 'Filter commands…';
      } else {
        d.titleEl.textContent = 'Quick Commands (Global & Project)';
      }

      if (p.mode === 'quick' && !p.loading) {
        renderQuickBody(entry, p);
        return;
      }
      clearBody(p);
      if (p.loading) {
        d.body.append(h(document, 'div', 'chat-picker-empty', p.mode === 'builtin' ? `Reading the commands of ${cliName}…` : 'Loading…'));
        return;
      }

      if (p.mode === 'builtin' && p.error && !isRemoteSession(session)) {
        const retryBtn = h(document, 'button', 'tbtn chat-picker-retry', 'Try again');
        retryBtn.type = 'button';
        retryBtn.addEventListener('click', () => fetchSuggest(entry, 'builtin', p.query));
        d.body.append(retryBtn);
        return;
      }

      if (!p.items.length) {
        d.body.append(h(document, 'div', 'chat-picker-empty', p.error ? '' : 'No matching items.'));
        return;
      }
      for (let i = 0; i < p.items.length; i += 1) {
        const item = p.items[i];
        const row = h(document, 'div', 'chat-picker-row' + (i === p.activeIdx ? ' active' : ''));
        row.dataset.pickerIndex = String(i);
        const btn = h(document, 'button', 'chat-picker-item-btn');
        btn.type = 'button';
        const main = h(document, 'span', 'chat-picker-item-main');
        main.append(h(document, 'span', 'chat-picker-label', item.label || item.path || item.name));
        if (p.mode === 'command') {
          const badge = item.native === true
            ? h(document, 'span', 'chip chip-ok', 'native')
            : h(document, 'span', 'chip chip-warn', 'prose');
          main.append(badge);
        }
        btn.append(main);
        if (item.description) btn.append(h(document, 'span', 'chat-picker-desc', item.description));
        btn.addEventListener('click', () => chooseSuggestItem(entry, item));

        const insBtn = h(document, 'button', 'tbtn', 'Insert');
        insBtn.type = 'button';
        insBtn.addEventListener('click', () => chooseSuggestItem(entry, item));
        row.append(btn, insBtn);
        d.body.append(row);
      }
      if (p.truncated) {
        d.body.append(h(document, 'div', 'chat-picker-empty', 'More matches exist — type more to narrow.'));
      }
    }

    function render(entry, dom) {
      const p = pickerOf(entry);
      if (!p) return;
      if (!p.dom && dom) attach(entry, dom);
      if (!p.dom) return;
      const writable = isSessionWritable(entry);
      const session = sessionOf(entry.id);
      const remote = isRemoteSession(session);
      p.dom.filesBtn.disabled = !writable;
      p.dom.skillsBtn.disabled = !writable;
      p.dom.commandsBtn.disabled = !writable;
      p.dom.quickBtn.disabled = !state.unlocked;
      p.dom.handoffBtn.disabled = !state.unlocked || !session || session.dead || remote || typeof actions.openHandoff !== 'function';
      renderPop(entry);
    }

    function handleInput(entry, dom) {
      const p = pickerOf(entry);
      if (!p || p.suppressInput || !dom || !dom.input || !isSessionWritable(entry)) return;
      const text = dom.input.value;
      const caret = Number.isInteger(dom.input.selectionStart) ? dom.input.selectionStart : text.length;
      const trig = detectActiveTrigger(text, caret);
      if (!trig) {
        if (p.mode !== 'quick') close(entry, false);
        return;
      }
      const sameMode = p.mode === trig.kind;
      const sameQuery = p.query === trig.query;
      p.range = { start: trig.start, end: trig.end };
      if (!sameMode || !sameQuery) {
        openSuggest(entry, trig.kind, trig.query, p.range);
      }
    }

    function handleKeydown(entry, ev) {
      const p = pickerOf(entry);
      if (!p || !p.mode || p.mode === 'quick') return false;
      if (ev.isComposing || ev.keyCode === 229) return false;
      if (ev.key === 'Escape') {
        ev.preventDefault();
        ev.stopPropagation();
        close(entry, true);
        return true;
      }
      const plain = !ev.shiftKey && !ev.ctrlKey && !ev.metaKey && !ev.altKey;
      if (p.loading && (p.mode === 'builtin' || p.items.length)) {
        // No rows show until the answer comes: Enter must not pick one of the list before, or send the typed text.
        // Files and Skills with no list before leave Enter to the composer.
        if (ev.key !== 'Enter' || !plain) return false;
        ev.preventDefault();
        ev.stopPropagation();
        return true;
      }
      if (!p.items.length) return false;
      if (ev.key === 'ArrowDown') {
        ev.preventDefault();
        p.activeIdx = (p.activeIdx + 1) % p.items.length;
        renderPop(entry);
        return true;
      }
      if (ev.key === 'ArrowUp') {
        ev.preventDefault();
        p.activeIdx = (p.activeIdx - 1 + p.items.length) % p.items.length;
        renderPop(entry);
        return true;
      }
      if ((ev.key === 'Enter' || ev.key === 'Tab') && plain) {
        ev.preventDefault();
        ev.stopPropagation();
        chooseSuggestItem(entry, p.items[p.activeIdx] || p.items[0]);
        return true;
      }
      return false;
    }

    function handleEscape(entry) {
      const p = pickerOf(entry);
      if (!p || !p.mode) return false;
      return close(entry, true);
    }

    function dispose(entry) {
      const p = entry && entry.chat && entry.chat.composer && entry.chat.composer.pickers;
      if (!p) return;
      p.reqSeq += 1;
      p.quickSaveSeq += 1;
      p.quickSaving = false;
      unbindViewport(p);
    }

    return {
      attach,
      render,
      handleInput,
      handleKeydown,
      handleEscape,
      dispose,
      close,
      openSuggest,
      openQuick,
    };
  }

  window.DASH_TERM_PICKERS = Object.freeze({
    isRemoteSession,
    detectActiveTrigger,
    formatFileInsertion,
    formatCommandInsertion,
    replaceTriggerRange,
    canRunQuickCommand,
    validateCommandDraft,
    newCommandId,
    buildQuickCommandsPutBody,
    keyboardInsetPx,
    createPickerState,
    createTermPickers,
  });
})();
