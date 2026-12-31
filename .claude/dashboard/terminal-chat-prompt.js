// SPDX-License-Identifier: Apache-2.0
// Pure rules and docked permission/question/picker card UI above the /terminal Chat composer.
// Reuses CT_TERM_STATUS.sanitizeProgramLabel for ANSI/control/bidi stripping and DASH_TERM_CHAT_MD.renderMarkdown for question text.
(() => {
  'use strict';

  const PROMPT_ID_RE = /^[A-Za-z0-9._:-]{1,128}$/;
  const CHOICE_ID_RE = /^[A-Za-z0-9._:-]{1,64}$/;
  const CLI_LABELS = Object.freeze({
    claude: 'Claude',
    codex: 'Codex',
    opencode: 'OpenCode',
    antigravity: 'Antigravity',
    foreman: 'Foreman Picker',
  });
  const PERMISSION_ACTIONS = new Set(['allow_once', 'allow_session', 'deny']);
  const DEFAULT_TITLES = new Set(['Question', 'Select an option', 'Permission requested']);

  function sanitizePromptText(raw, maxLen = 800) {
    const status = window.CT_TERM_STATUS;
    if (status && typeof status.sanitizeProgramLabel === 'function') {
      return status.sanitizeProgramLabel(raw, maxLen);
    }
    return '';
  }

  function sanitizePromptMultiline(raw, maxLen = 800) {
    if (typeof raw !== 'string') return '';
    const lines = raw.replace(/\r\n?/g, '\n').split('\n').map((line) => sanitizePromptText(line, maxLen));
    const joined = lines.join('\n').replace(/\n{3,}/g, '\n\n').trim();
    if (!joined) return '';
    const chars = Array.from(joined);
    return chars.length > maxLen ? chars.slice(0, maxLen).join('') : joined;
  }

  function appendRichText(parent, text, sessionId, sessionHost) {
    parent.append(window.DASH_TERM_CHAT_MD.renderMarkdown(document, text, { sessionId, sessionHost, inlineImages: false }));
  }

  function normalizeClientPrompt(raw) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
    if (typeof raw.id !== 'string' || !PROMPT_ID_RE.test(raw.id)) return null;
    if (!Number.isInteger(raw.rev) || raw.rev < 1) return null;
    if (raw.kind !== 'permission' && raw.kind !== 'question' && raw.kind !== 'pick') return null;
    const cli = typeof raw.cli === 'string' && Object.prototype.hasOwnProperty.call(CLI_LABELS, raw.cli)
      ? raw.cli
      : '';
    if (!cli) return null;
    const keepNewlines = raw.kind !== 'permission';
    const choices = [];
    if (Array.isArray(raw.choices)) {
      for (const item of raw.choices.slice(0, 12)) {
        if (!item || typeof item !== 'object') continue;
        if (typeof item.id !== 'string' || !CHOICE_ID_RE.test(item.id)) continue;
        const label = sanitizePromptText(item.label, 200);
        if (!label) continue;
        choices.push({
          id: item.id,
          label,
          description: keepNewlines ? sanitizePromptMultiline(item.description, 200) : sanitizePromptText(item.description, 200),
        });
      }
    }
    return {
      id: raw.id,
      rev: raw.rev,
      kind: raw.kind,
      cli,
      title: sanitizePromptText(raw.title, 120),
      command: sanitizePromptText(raw.command, 500),
      body: keepNewlines ? sanitizePromptMultiline(raw.body, 800) : sanitizePromptText(raw.body, 800),
      choices,
      multiSelect: raw.multiSelect === true,
      allowOther: raw.allowOther === true,
    };
  }

  function isAmbiguousPrompt(prompt) {
    if (!prompt || !Array.isArray(prompt.choices) || prompt.choices.length === 0) return true;
    if (prompt.kind === 'pick') return prompt.cli !== 'foreman' || prompt.choices.length > 4;
    if (prompt.kind === 'permission') {
      if (prompt.cli === 'claude' || prompt.cli === 'opencode') {
        return !prompt.choices.some((c) => PERMISSION_ACTIONS.has(c.id));
      }
      return prompt.cli !== 'codex';
    }
    return prompt.kind !== 'question';
  }

  function buildReplyBody({ prompt, action, choices = [], text = '', paneId = null }) {
    const body = {
      promptId: prompt.id,
      rev: prompt.rev,
      action,
    };
    if (Array.isArray(choices) && choices.length > 0) body.choices = choices.slice();
    const cleanText = sanitizePromptText(text, 500);
    if (cleanText) body.text = cleanText;
    if (typeof paneId === 'string' && /^%[0-9]+$/.test(paneId)) body.paneId = paneId;
    return body;
  }

  function isEditableTarget(target) {
    if (!target || typeof target !== 'object') return false;
    const tag = typeof target.tagName === 'string' ? target.tagName.toUpperCase() : '';
    if (tag === 'INPUT' || tag === 'SELECT' || tag === 'TEXTAREA') return true;
    return Boolean(target.isContentEditable
      || (typeof target.closest === 'function' && target.closest('[contenteditable]:not([contenteditable="false"])')));
  }

  function promptKeyAction(ev, { prompt, composerEmpty, composerInput, phoneLayout }) {
    if (!ev || ev.type !== 'keydown' || phoneLayout || !prompt || isAmbiguousPrompt(prompt)) return null;
    if (prompt.kind !== 'question' && prompt.kind !== 'pick') return null;
    if (ev.isComposing || ev.keyCode === 229) return null;
    if (ev.ctrlKey || ev.metaKey || ev.altKey || ev.shiftKey) return null;
    if (!composerEmpty) return null;
    const key = String(ev.key || '');
    if (!/^[1-9]$/.test(key)) return null;
    if (ev.target && ev.target !== composerInput && isEditableTarget(ev.target)) return null;
    const index = Number(key) - 1;
    if (index < 0 || index >= prompt.choices.length) return null;
    return { type: 'choice', index };
  }

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  function createPromptState() {
    return {
      prompt: null,
      key: '',
      replySeq: 0,
      selected: [],
      otherText: '',
      submitting: false,
      error: '',
      dom: null,
      renderedKey: '',
      renderedMode: '',
    };
  }

  function questionHeading(prompt) {
    const cliLabel = CLI_LABELS[prompt.cli] || prompt.cli;
    if (prompt.title && !DEFAULT_TITLES.has(prompt.title)) return `? ${prompt.title}`;
    return `? Question from ${cliLabel}`;
  }

  function permissionHeading(prompt, phone) {
    const label = prompt.title || 'Permission requested';
    return phone ? `⚠ Permission · ${label}` : `⚠ Permission requested · ${label}`;
  }

  function codexAllowSessionId(prompt) {
    const re = /\b(?:session|always|don'?t\s+ask|remember)\b/i;
    const deny = /^\s*(?:no\b|deny\b|reject\b|cancel\b|decline\b)/i;
    const hit = prompt.choices.find((c) => !deny.test(c.label) && re.test(c.label));
    return hit ? hit.id : null;
  }

  function codexAllowOnceOk(prompt) {
    const first = prompt.choices[0];
    if (!first) return false;
    const deny = /^\s*(?:no\b|deny\b|reject\b|cancel\b|decline\b)/i;
    const session = /\b(?:session|always|don'?t\s+ask|remember)\b/i;
    const allow = /\b(?:yes|allow|approve|proceed|accept)\b/i;
    return !deny.test(first.label) && !session.test(first.label) && allow.test(first.label);
  }

  function createTermChatPrompt(deps) {
    const { state, actions, sessionOf, isChatOpen, onSwitchToTerminal, onAfterReply } = deps;

    function ensureDom(entry) {
      const chat = entry && entry.chat;
      if (!chat) return null;
      const p = chat.promptState;
      if (p.dom) return p.dom;
      const dock = h(document, 'div', 'chat-prompt-dock');
      dock.hidden = true;
      chat.wrap.append(dock);
      p.dom = {
        dock,
        card: null,
        errEl: null,
        optButtons: new Map(),
        actionButtons: [],
        submitBtn: null,
        otherInput: null,
      };
      return p.dom;
    }

    function paneBadgeText(entry) {
      const session = sessionOf(entry.id);
      if (!session) return 'pane 1/1';
      const total = Number.isInteger(session.paneCount) && session.paneCount > 0 ? session.paneCount : 1;
      const idx = Number.isInteger(session.agentPaneIndex) && session.agentPaneIndex > 0
        ? Math.min(session.agentPaneIndex, total)
        : 1;
      return `pane ${idx}/${total}`;
    }

    function canSubmitSelection(p) {
      const prompt = p.prompt;
      if (!prompt || p.submitting || isAmbiguousPrompt(prompt)) return false;
      const hasOther = prompt.allowOther && sanitizePromptText(p.otherText, 500).length > 0;
      if (prompt.multiSelect) return p.selected.length > 0 || hasOther;
      return (p.selected.length === 1 && !hasOther) || (p.selected.length === 0 && hasOther);
    }

    function syncInteractiveState(entry) {
      const p = entry.chat.promptState;
      const dom = p.dom;
      if (!dom || !p.prompt) return;
      if (dom.errEl) {
        dom.errEl.textContent = p.error;
        dom.errEl.hidden = !p.error;
      }
      const selSet = new Set(p.selected);
      for (const [cid, opt] of dom.optButtons.entries()) {
        const active = selSet.has(cid);
        opt.row.classList.toggle('sel', active);
        opt.row.classList.toggle('is-disabled', p.submitting);
        if (p.prompt.multiSelect) opt.btn.setAttribute('aria-checked', String(active));
        else opt.btn.setAttribute('aria-pressed', String(active));
        opt.btn.disabled = p.submitting;
      }
      if (dom.otherInput) {
        if (dom.otherInput.value !== p.otherText) dom.otherInput.value = p.otherText;
        dom.otherInput.disabled = p.submitting;
      }
      for (const btn of dom.actionButtons) {
        btn.disabled = p.submitting;
      }
      if (dom.submitBtn) {
        dom.submitBtn.disabled = !canSubmitSelection(p);
      }
    }

    function isReplyTargetCurrent(entry, submittedKey, seq) {
      if (!entry || entry.disposed || state.tabs.get(entry.id) !== entry) return false;
      if (!state.unlocked || state.unloading) return false;
      const p = entry.chat && entry.chat.promptState;
      return Boolean(p && p.key === submittedKey && p.replySeq === seq);
    }

    async function sendReply(entry, action, choices = [], text = '') {
      const chat = entry && entry.chat;
      if (!chat) return;
      const p = chat.promptState;
      const prompt = p.prompt;
      if (!prompt || p.submitting) return;
      if (entry.disposed || state.tabs.get(entry.id) !== entry || !state.unlocked || state.unloading) return;
      const submittedKey = p.key;
      const seq = (p.replySeq += 1);
      p.submitting = true;
      p.error = '';
      syncInteractiveState(entry);
      const paneId = chat.composer ? chat.composer.paneId : null;
      const body = buildReplyBody({ prompt, action, choices, text, paneId });
      try {
        await actions.postJson(`/api/terms/${encodeURIComponent(entry.id)}/chat/reply`, body);
      } catch (err) {
        if (!isReplyTargetCurrent(entry, submittedKey, seq)) return;
        p.submitting = false;
        p.error = err && err.message ? sanitizePromptText(err.message, 240) : 'Could not send answer.';
        syncInteractiveState(entry);
        if (err && err.status === 409 && typeof onAfterReply === 'function') {
          onAfterReply(entry);
        }
        return;
      }
      if (!isReplyTargetCurrent(entry, submittedKey, seq)) return;
      applyPrompt(entry, null);
      if (typeof onAfterReply === 'function') onAfterReply(entry);
    }

    function makeTerminalBtn(cls) {
      const btn = h(document, 'button', cls, 'Answer in Terminal →');
      btn.type = 'button';
      return btn;
    }

    function renderAmbiguous(entry, dom, prompt) {
      const card = h(document, 'div', 'chat-prompt-card is-question is-ambiguous');
      card.setAttribute('role', 'region');
      card.setAttribute('aria-label', 'Waiting for input in terminal');
      card.append(h(document, 'strong', 'chat-prompt-title', 'Waiting for input in TUI'));
      const bodyEl = h(document, 'div', 'chat-prompt-muted');
      const session = sessionOf(entry.id);
      if (prompt.body) appendRichText(bodyEl, prompt.body, entry.id, session && session.host);
      else bodyEl.textContent = 'This program opened a custom interactive menu.';
      card.append(bodyEl);
      const termBtn = makeTerminalBtn('tbtn btn-pri chat-prompt-term-btn is-full');
      termBtn.addEventListener('click', () => onSwitchToTerminal(entry.id));
      card.append(termBtn);
      dom.dock.replaceChildren(card);
      dom.card = card;
      dom.errEl = null;
      dom.optButtons.clear();
      dom.actionButtons = [];
      dom.submitBtn = null;
      dom.otherInput = null;
    }

    function renderPermission(entry, dom, prompt, phone) {
      const card = h(document, 'div', 'chat-prompt-card is-permission');
      card.setAttribute('role', 'region');
      card.setAttribute('aria-label', phone ? 'Mobile permission card' : 'Permission request');
      const head = h(document, 'div', 'chat-prompt-head');
      head.append(h(document, 'strong', 'chat-prompt-title is-warn', permissionHeading(prompt, phone)));
      if (!phone) head.append(h(document, 'span', 'chat-prompt-meta', paneBadgeText(entry)));
      card.append(head);
      const preview = prompt.command || prompt.body;
      if (preview) card.append(h(document, 'div', 'chat-prompt-cmd', preview));
      const errEl = h(document, 'div', 'tbanner bad chat-prompt-err');
      errEl.setAttribute('role', 'alert');
      errEl.hidden = true;
      card.append(errEl);

      const acts = h(document, 'div', 'chat-prompt-acts');
      const actionButtons = [];
      const addPermBtn = (label, cls, action) => {
        const b = h(document, 'button', cls, label);
        b.type = 'button';
        b.addEventListener('click', () => sendReply(entry, action));
        acts.append(b);
        actionButtons.push(b);
      };
      const ids = new Set(prompt.choices.map((c) => c.id));
      if (prompt.cli === 'codex') {
        if (codexAllowOnceOk(prompt)) addPermBtn('Allow once', 'tbtn btn-ok', 'allow_once');
        if (codexAllowSessionId(prompt)) addPermBtn(phone ? 'Session' : 'Allow session', 'tbtn', 'allow_session');
        addPermBtn('Deny', 'tbtn btn-bad', 'deny');
      } else {
        if (ids.has('allow_once')) addPermBtn('Allow once', 'tbtn btn-ok', 'allow_once');
        if (ids.has('allow_session')) addPermBtn(phone ? 'Session' : 'Allow session', 'tbtn', 'allow_session');
        if (ids.has('deny')) addPermBtn('Deny', 'tbtn btn-bad', 'deny');
      }
      card.append(acts);
      const termBtn = makeTerminalBtn(phone ? 'tbtn chat-prompt-term-btn is-full' : 'tbtn chat-prompt-term-btn');
      termBtn.addEventListener('click', () => onSwitchToTerminal(entry.id));
      if (phone) card.append(termBtn);
      else acts.append(termBtn);

      dom.dock.replaceChildren(card);
      dom.card = card;
      dom.errEl = errEl;
      dom.optButtons.clear();
      dom.actionButtons = actionButtons;
      dom.submitBtn = null;
      dom.otherInput = null;
    }

    function toggleChoice(entry, cid) {
      const p = entry.chat.promptState;
      const prompt = p.prompt;
      if (!prompt || p.submitting) return;
      if (prompt.multiSelect) {
        const idx = p.selected.indexOf(cid);
        if (idx >= 0) p.selected.splice(idx, 1);
        else p.selected.push(cid);
      } else {
        p.selected = [cid];
        p.otherText = '';
      }
      p.error = '';
      syncInteractiveState(entry);
    }

    let optDescSeq = 0;

    function renderQuestion(entry, dom, prompt, phone) {
      const card = h(document, 'div', 'chat-prompt-card is-question');
      card.setAttribute('role', 'region');
      card.setAttribute('aria-label', 'Question from agent');
      const head = h(document, 'div', 'chat-prompt-head');
      head.append(h(document, 'strong', 'chat-prompt-title is-accent', questionHeading(prompt)));
      if (!phone) {
        const n = Math.min(prompt.choices.length, 9);
        head.append(h(document, 'span', 'chat-prompt-meta', prompt.multiSelect ? 'Select all that apply' : `Keys 1–${n} or tap`));
      }
      card.append(head);
      const session = sessionOf(entry.id);
      const sessionHost = session && session.host;
      if (prompt.body) {
        const bodyEl = h(document, 'div', 'chat-prompt-body');
        appendRichText(bodyEl, prompt.body, entry.id, sessionHost);
        card.append(bodyEl);
      }

      const optButtons = new Map();
      for (let i = 0; i < prompt.choices.length; i += 1) {
        const c = prompt.choices[i];
        const row = h(document, 'div', prompt.multiSelect ? 'chat-prompt-opt is-multi' : 'chat-prompt-opt');
        const btn = h(document, 'button', 'chat-prompt-opt-hit');
        btn.type = 'button';
        btn.dataset.choiceId = c.id;
        btn.setAttribute('role', prompt.multiSelect ? 'checkbox' : 'button');
        if (prompt.multiSelect) {
          const box = h(document, 'span', 'chat-prompt-check', '');
          box.setAttribute('aria-hidden', 'true');
          btn.append(box);
        }
        btn.append(h(document, 'span', 'chat-prompt-num', String(i + 1)));
        btn.append(h(document, 'span', 'chat-prompt-opt-label', c.label));
        btn.addEventListener('click', () => toggleChoice(entry, c.id));
        row.append(btn);
        if (c.description) {
          const desc = h(document, 'div', 'chat-prompt-opt-desc');
          desc.id = `chat-prompt-opt-desc-${(optDescSeq += 1)}`;
          appendRichText(desc, c.description, entry.id, sessionHost);
          btn.setAttribute('aria-describedby', desc.id);
          row.append(desc);
        }
        row.addEventListener('click', (ev) => {
          if (ev.target && typeof ev.target.closest === 'function'
            && ev.target.closest('a, button, input, select, textarea')) {
            return;
          }
          toggleChoice(entry, c.id);
        });
        card.append(row);
        optButtons.set(c.id, { row, btn });
      }

      let otherInput = null;
      if (prompt.allowOther) {
        otherInput = h(document, 'input', 'chat-prompt-other');
        otherInput.type = 'text';
        otherInput.placeholder = 'Other (optional custom reply)…';
        otherInput.setAttribute('aria-label', 'Custom reply');
        otherInput.maxLength = 500;
        otherInput.addEventListener('input', () => {
          const p = entry.chat.promptState;
          p.otherText = otherInput.value;
          if (!prompt.multiSelect && p.otherText.trim()) p.selected = [];
          p.error = '';
          syncInteractiveState(entry);
        });
        otherInput.addEventListener('keydown', (ev) => {
          if (ev.key === 'Enter' && !ev.isComposing && ev.keyCode !== 229) {
            ev.preventDefault();
            ev.stopPropagation();
            const p = entry.chat.promptState;
            if (canSubmitSelection(p)) sendReply(entry, 'submit', p.selected, p.otherText);
          }
        });
        card.append(otherInput);
      }

      const errEl = h(document, 'div', 'tbanner bad chat-prompt-err');
      errEl.setAttribute('role', 'alert');
      errEl.hidden = true;
      card.append(errEl);

      const acts = h(document, 'div', 'chat-prompt-acts');
      const submitBtn = h(document, 'button', 'tbtn btn-pri chat-prompt-submit', 'Submit answer');
      submitBtn.type = 'button';
      submitBtn.addEventListener('click', () => {
        const p = entry.chat.promptState;
        if (canSubmitSelection(p)) sendReply(entry, 'submit', p.selected, p.otherText);
      });
      const termBtn = makeTerminalBtn(phone ? 'tbtn chat-prompt-term-btn is-full' : 'tbtn chat-prompt-term-btn');
      termBtn.addEventListener('click', () => onSwitchToTerminal(entry.id));
      acts.append(submitBtn);
      if (!phone) acts.append(termBtn);
      card.append(acts);
      if (phone) card.append(termBtn);

      dom.dock.replaceChildren(card);
      dom.card = card;
      dom.errEl = errEl;
      dom.optButtons = optButtons;
      dom.actionButtons = [];
      dom.submitBtn = submitBtn;
      dom.otherInput = otherInput;
    }

    function render(entry) {
      const dom = ensureDom(entry);
      if (!dom) return;
      const p = entry.chat.promptState;
      const prompt = p.prompt;
      const show = Boolean(prompt && isChatOpen(entry));
      dom.dock.hidden = !show;
      if (!show) {
        if (p.renderedKey) {
          dom.dock.textContent = '';
          p.renderedKey = '';
          p.renderedMode = '';
        }
        return;
      }
      const phone = Boolean(state.phoneLayout);
      const mode = phone ? 'phone' : 'desktop';
      if (p.renderedKey !== p.key || p.renderedMode !== mode) {
        if (isAmbiguousPrompt(prompt)) renderAmbiguous(entry, dom, prompt);
        else if (prompt.kind === 'permission') renderPermission(entry, dom, prompt, phone);
        else renderQuestion(entry, dom, prompt, phone);
        p.renderedKey = p.key;
        p.renderedMode = mode;
      }
      syncInteractiveState(entry);
    }

    function applyPrompt(entry, rawPrompt) {
      const chat = entry && entry.chat;
      if (!chat) return;
      const p = chat.promptState;
      const next = normalizeClientPrompt(rawPrompt);
      const nextKey = next ? `${next.id}:${next.rev}` : '';
      if (nextKey !== p.key) {
        p.prompt = next;
        p.key = nextKey;
        p.replySeq += 1;
        p.selected = [];
        p.otherText = '';
        p.submitting = false;
        p.error = '';
      }
      render(entry);
    }

    function handleKeydown(entry, ev) {
      if (!entry || !entry.chat || !isChatOpen(entry)) return false;
      const p = entry.chat.promptState;
      const c = entry.chat.composer;
      const composerEmpty = !c || !c.draftText;
      const composerInput = c && c.dom ? c.dom.input : null;
      const act = promptKeyAction(ev, {
        prompt: p.prompt,
        composerEmpty,
        composerInput,
        phoneLayout: Boolean(state.phoneLayout),
      });
      if (!act) return false;
      const choice = p.prompt.choices[act.index];
      if (!choice) return false;
      ev.preventDefault();
      ev.stopPropagation();
      toggleChoice(entry, choice.id);
      return true;
    }

    return {
      createPromptState,
      ensureDom,
      applyPrompt,
      render,
      handleKeydown,
    };
  }

  window.DASH_TERM_CHAT_PROMPT = Object.freeze({
    sanitizePromptText,
    normalizeClientPrompt,
    isAmbiguousPrompt,
    buildReplyBody,
    promptKeyAction,
    createPromptState,
    createTermChatPrompt,
  });
})();
