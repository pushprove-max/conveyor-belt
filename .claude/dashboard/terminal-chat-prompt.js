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

  function sanitizePromptMultiline(raw, maxLen) {
    if (typeof raw !== 'string') return '';
    const lines = raw.replace(/\r\n?/g, '\n').split('\n').map((line) => sanitizePromptText(line, maxLen));
    const joined = lines.join('\n').replace(/\n{3,}/g, '\n\n').trim();
    if (!joined) return '';
    const chars = Array.from(joined);
    return chars.length > maxLen ? chars.slice(0, maxLen).join('') : joined;
  }

  // The same limit and ending as hooks/term-state.sh and dashboard_server_term_prompt.py.
  const QUESTION_BODY_MAX = 8000;
  const QUESTION_BODY_MORE = '…\nThe rest is in Term.';

  function sanitizeQuestionBody(question) {
    const text = sanitizePromptMultiline(question.body, Infinity);
    const chars = Array.from(text);
    if (chars.length <= QUESTION_BODY_MAX) {
      return { body: text, bodyCut: question.bodyCut === true || Boolean(question.bodySha) };
    }
    const body = chars.slice(0, QUESTION_BODY_MAX - QUESTION_BODY_MORE.length).join('').trimEnd() + QUESTION_BODY_MORE;
    return { body, bodyCut: true };
  }

  function appendRichText(parent, text, sessionId, sessionHost) {
    parent.append(window.DASH_TERM_CHAT_MD.renderMarkdown(document, text, { sessionId, sessionHost, inlineImages: false }));
  }

  // The ending of a cut text is not Markdown: a code block that the cut left open would take it in, and Copy code too.
  function appendQuestionBody(parent, question, sessionId, sessionHost) {
    const text = question.body;
    const cut = question.bodyCut && text.endsWith(QUESTION_BODY_MORE);
    appendRichText(parent, cut ? text.slice(0, -QUESTION_BODY_MORE.length) : text, sessionId, sessionHost);
    if (cut) parent.append(h(document, 'div', 'chat-prompt-more', QUESTION_BODY_MORE));
  }

  const PROMPT_QUESTIONS_MAX = 4;

  function normalizeChoices(rawChoices, keepNewlines, descriptionLimit) {
    const choices = [];
    if (!Array.isArray(rawChoices)) return choices;
    for (const item of rawChoices.slice(0, 12)) {
      if (!item || typeof item !== 'object') continue;
      if (typeof item.id !== 'string' || !CHOICE_ID_RE.test(item.id)) continue;
      const label = sanitizePromptText(item.label, 200);
      if (!label) continue;
      choices.push({
        id: item.id,
        label,
        description: keepNewlines ? sanitizePromptMultiline(item.description, descriptionLimit) : sanitizePromptText(item.description, 200),
      });
    }
    return choices;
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
    const descriptionLimit = cli === 'claude' && raw.kind === 'question' ? 600 : 200;
    const choices = normalizeChoices(raw.choices, keepNewlines, descriptionLimit);
    let questions = null;
    if (Object.prototype.hasOwnProperty.call(raw, 'questions')) {
      if (raw.kind !== 'question' || !Array.isArray(raw.questions)
        || raw.questions.length < 2 || raw.questions.length > PROMPT_QUESTIONS_MAX) {
        return null;
      }
      questions = [];
      for (const q of raw.questions) {
        if (!q || typeof q !== 'object' || Array.isArray(q)) return null;
        questions.push({
          header: sanitizePromptText(q.header, 120),
          ...sanitizeQuestionBody(q),
          choices: normalizeChoices(q.choices, true, descriptionLimit),
          multiSelect: q.multiSelect === true,
          allowOther: q.allowOther === true,
        });
      }
    }
    const out = {
      id: raw.id,
      menu: raw.id.startsWith('menu:'),
      quietMs: raw.quietMs,
      rev: raw.rev,
      kind: raw.kind,
      cli,
      title: sanitizePromptText(raw.title, 120),
      command: sanitizePromptText(raw.command, 500),
      ...(keepNewlines ? sanitizeQuestionBody(raw) : { body: sanitizePromptText(raw.body, 800) }),
      choices,
      multiSelect: raw.multiSelect === true,
      allowOther: raw.allowOther === true,
    };
    if (questions) out.questions = questions;
    return out;
  }

  function isAmbiguousPrompt(prompt) {
    if (!prompt) return true;
    if (prompt.kind === 'question') {
      if (!['claude', 'antigravity', 'opencode', 'codex'].includes(prompt.cli)) return true;
      const questions = prompt.questions || [prompt];
      if (prompt.questions && (questions.length < 2 || questions.length > PROMPT_QUESTIONS_MAX)) {
        return true;
      }
      return questions.some((q) => !q || !Array.isArray(q.choices) || q.choices.length === 0
        || (prompt.cli === 'codex' && q.multiSelect)
        || (prompt.questions && prompt.cli === 'claude' && q.choices.length > (q.allowOther ? 8 : 9)));
    }
    if (!Array.isArray(prompt.choices) || prompt.choices.length === 0) return true;
    if (prompt.kind === 'pick') return prompt.cli !== 'foreman' || prompt.choices.length > 4;
    if (prompt.kind === 'permission') {
      if (prompt.cli === 'claude' || prompt.cli === 'opencode') {
        return !prompt.choices.some((c) => PERMISSION_ACTIONS.has(c.id));
      }
      return prompt.cli !== 'codex';
    }
    return true;
  }

  function buildReplyBody({ prompt, action, choices = [], text = '', answers = null, paneId = null }) {
    const body = {
      promptId: prompt.id,
      rev: prompt.rev,
      action,
    };
    if (Array.isArray(answers) && answers.length > 0) {
      body.answers = answers.map((a) => {
        const entry = {};
        if (Array.isArray(a.selected) && a.selected.length > 0) entry.choices = a.selected.slice();
        else if (Array.isArray(a.choices) && a.choices.length > 0) entry.choices = a.choices.slice();
        const clean = sanitizePromptText(a.otherText !== undefined ? a.otherText : (a.text || ''), 500);
        if (clean) entry.text = clean;
        return entry;
      });
    } else {
      if (Array.isArray(choices) && choices.length > 0) body.choices = choices.slice();
      const cleanText = sanitizePromptText(text, 500);
      if (cleanText) body.text = cleanText;
    }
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

  function promptKeyAction(ev, { prompt, composerEmpty, composerInput, phoneLayout, activeQuestion = null }) {
    if (!ev || ev.type !== 'keydown' || phoneLayout || !prompt || isAmbiguousPrompt(prompt)) return null;
    if (prompt.kind !== 'question' && prompt.kind !== 'pick') return null;
    if (ev.isComposing || ev.keyCode === 229) return null;
    if (ev.ctrlKey || ev.metaKey || ev.altKey || ev.shiftKey) return null;
    if (!composerEmpty) return null;
    const key = String(ev.key || '');
    if (!/^[1-9]$/.test(key)) return null;
    if (ev.target && ev.target !== composerInput && isEditableTarget(ev.target)) return null;
    const index = Number(key) - 1;
    const choices = activeQuestion && Array.isArray(activeQuestion.choices) ? activeQuestion.choices : prompt.choices;
    if (index < 0 || index >= choices.length) return null;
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
      step: 0,
      answers: [],
      selected: [],
      otherText: '',
      submitting: false,
      error: '',
      dom: null,
      renderedKey: '',
      renderedMode: '',
      renderedStep: -1,
      scrollKey: '',
      scrollTop: 0,
    };
  }

  function questionHeading(prompt, info = null) {
    const cliLabel = CLI_LABELS[prompt.cli] || prompt.cli;
    if (info && info.isMultiQ) {
      const place = `${info.index + 1} of ${info.total}`;
      if (info.q.header && !DEFAULT_TITLES.has(info.q.header)) return `? ${place} · ${info.q.header}`;
      return `? ${place} · Question from ${cliLabel}`;
    }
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
      dock.addEventListener('scroll', () => {
        if (!dock.hidden) p.scrollTop = dock.scrollTop;
      }, { passive: true });
      p.dom = {
        dock,
        card: null,
        errEl: null,
        optButtons: new Map(),
        actionButtons: [],
        backBtn: null,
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

    function activeStepInfo(p) {
      const prompt = p.prompt;
      if (prompt && prompt.kind === 'question' && Array.isArray(prompt.questions) && prompt.questions.length >= 2) {
        const total = prompt.questions.length;
        const index = Math.max(0, Math.min(p.step, total - 1));
        if (!p.answers[index]) p.answers[index] = { selected: [], otherText: '' };
        return { q: prompt.questions[index], ans: p.answers[index], index, total, isMultiQ: true };
      }
      return { q: prompt, ans: p, index: 0, total: 1, isMultiQ: false };
    }

    function hasValidQuestionAnswer(q, ans) {
      if (!q || !ans) return false;
      const hasOther = q.allowOther && sanitizePromptText(ans.otherText, 500).length > 0;
      if (q.multiSelect) return ans.selected.length > 0 || hasOther;
      return (ans.selected.length === 1 && !hasOther) || (ans.selected.length === 0 && hasOther);
    }

    function canSubmitSelection(p) {
      const prompt = p.prompt;
      if (!prompt || p.submitting || isAmbiguousPrompt(prompt)) return false;
      const info = activeStepInfo(p);
      if (info.isMultiQ && info.index === info.total - 1) {
        return prompt.questions.every((q, i) => hasValidQuestionAnswer(q, p.answers[i]));
      }
      return hasValidQuestionAnswer(info.q, info.ans);
    }

    function syncInteractiveState(entry) {
      const p = entry.chat.promptState;
      const dom = p.dom;
      if (!dom || !p.prompt) return;
      if (dom.errEl) {
        dom.errEl.textContent = p.error;
        dom.errEl.hidden = !p.error;
      }
      const info = activeStepInfo(p);
      const selSet = new Set(info.ans.selected);
      for (const [cid, opt] of dom.optButtons.entries()) {
        const active = selSet.has(cid);
        opt.row.classList.toggle('sel', active);
        opt.row.classList.toggle('is-disabled', p.submitting);
        if (info.q.multiSelect) opt.btn.setAttribute('aria-checked', String(active));
        else opt.btn.setAttribute('aria-pressed', String(active));
        opt.btn.disabled = p.submitting;
      }
      if (dom.otherInput) {
        if (dom.otherInput.value !== info.ans.otherText) dom.otherInput.value = info.ans.otherText;
        dom.otherInput.disabled = p.submitting;
      }
      for (const btn of dom.actionButtons) {
        btn.disabled = p.submitting;
      }
      if (dom.backBtn) {
        dom.backBtn.disabled = p.submitting;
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

    async function sendReply(entry, action, choices = [], text = '', answers = null) {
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
      const body = buildReplyBody({ prompt, action, choices, text, answers, paneId });
      try {
        await actions.postJson(`/api/terms/${encodeURIComponent(entry.id)}/chat/reply`, body);
      } catch (err) {
        if (!isReplyTargetCurrent(entry, submittedKey, seq)) return;
        p.submitting = false;
        p.error = err && err.message ? sanitizePromptText(err.message, 240) : 'Could not send answer.';
        if (prompt.menu) p.menuQuietUntil = window.performance.now() + prompt.quietMs;
        syncInteractiveState(entry);
        if (!prompt.menu && err && err.status === 409 && typeof onAfterReply === 'function') {
          onAfterReply(entry);
        }
        return;
      }
      if (!isReplyTargetCurrent(entry, submittedKey, seq)) return;
      p.submitting = false;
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
      if (prompt.body) appendQuestionBody(bodyEl, prompt, entry.id, session && session.host);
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
      dom.backBtn = null;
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
      dom.backBtn = null;
      dom.submitBtn = null;
      dom.otherInput = null;
    }

    function keepCodexDraft(p) {
      // Editing or reviewing an answer cannot undo answers Codex already received.
      return p.prompt?.cli === 'codex' && !p.prompt.menu && p.prompt.kind === 'question' && (p.submitting || p.error);
    }

    function toggleChoice(entry, cid) {
      const p = entry.chat.promptState;
      const prompt = p.prompt;
      if (!prompt || p.submitting) return;
      const info = activeStepInfo(p);
      if (info.q.multiSelect) {
        const idx = info.ans.selected.indexOf(cid);
        if (idx >= 0) info.ans.selected.splice(idx, 1);
        else info.ans.selected.push(cid);
      } else {
        info.ans.selected = [cid];
        info.ans.otherText = '';
      }
      if (!keepCodexDraft(p)) p.error = '';
      syncInteractiveState(entry);
    }

    function advanceOrSubmit(entry) {
      const p = entry.chat.promptState;
      if (!canSubmitSelection(p)) return;
      const info = activeStepInfo(p);
      if (info.isMultiQ && info.index < info.total - 1) {
        p.step = info.index + 1;
        if (!keepCodexDraft(p)) p.error = '';
        render(entry);
        return;
      }
      if (info.isMultiQ) sendReply(entry, 'submit', [], '', p.answers);
      else sendReply(entry, 'submit', p.selected, p.otherText);
    }

    let optDescSeq = 0;

    function renderQuestion(entry, dom, prompt, phone) {
      const p = entry.chat.promptState;
      const info = activeStepInfo(p);
      const q = info.q;
      const card = h(document, 'div', 'chat-prompt-card is-question');
      card.setAttribute('role', 'region');
      card.setAttribute('aria-label', 'Question from agent');
      const head = h(document, 'div', 'chat-prompt-head');
      head.append(h(document, 'strong', 'chat-prompt-title is-accent', questionHeading(prompt, info)));
      if (!phone) {
        const n = Math.min(q.choices.length, 9);
        head.append(h(document, 'span', 'chat-prompt-meta', q.multiSelect ? 'Select all that apply' : `Keys 1–${n} or tap`));
      }
      card.append(head);
      const session = sessionOf(entry.id);
      const sessionHost = session && session.host;
      if (q.body) {
        const bodyEl = h(document, 'div', 'chat-prompt-body');
        appendQuestionBody(bodyEl, q, entry.id, sessionHost);
        card.append(bodyEl);
      }

      const optButtons = new Map();
      for (let i = 0; i < q.choices.length; i += 1) {
        const c = q.choices[i];
        const row = h(document, 'div', q.multiSelect ? 'chat-prompt-opt is-multi' : 'chat-prompt-opt');
        const btn = h(document, 'button', 'chat-prompt-opt-hit');
        btn.type = 'button';
        btn.dataset.choiceId = c.id;
        btn.setAttribute('role', q.multiSelect ? 'checkbox' : 'button');
        if (q.multiSelect) {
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
      if (q.allowOther) {
        otherInput = h(document, 'input', 'chat-prompt-other');
        otherInput.type = 'text';
        otherInput.placeholder = 'Other (optional custom reply)…';
        otherInput.setAttribute('aria-label', 'Custom reply');
        otherInput.maxLength = 500;
        otherInput.addEventListener('input', () => {
          const st = entry.chat.promptState;
          const cur = activeStepInfo(st);
          cur.ans.otherText = otherInput.value;
          if (!cur.q.multiSelect && cur.ans.otherText.trim()) cur.ans.selected = [];
          if (!keepCodexDraft(st)) st.error = '';
          syncInteractiveState(entry);
        });
        otherInput.addEventListener('focus', () => {
          if (typeof window.ResizeObserver !== 'function') return;
          // The phone's keyboard makes the card's space smaller: keep this box in view while it has the focus.
          const ro = new window.ResizeObserver(() => {
            if (otherInput.isConnected) otherInput.scrollIntoView({ block: 'nearest' });
            else ro.disconnect();
          });
          ro.observe(dom.dock);
          otherInput.addEventListener('blur', () => ro.disconnect(), { once: true });
        });
        otherInput.addEventListener('keydown', (ev) => {
          if (ev.key === 'Enter' && !ev.isComposing && ev.keyCode !== 229) {
            ev.preventDefault();
            ev.stopPropagation();
            advanceOrSubmit(entry);
          }
        });
        card.append(otherInput);
      }

      const errEl = h(document, 'div', 'tbanner bad chat-prompt-err');
      errEl.setAttribute('role', 'alert');
      errEl.hidden = true;
      card.append(errEl);

      const acts = h(document, 'div', 'chat-prompt-acts');
      let backBtn = null;
      if (info.isMultiQ && info.index > 0) {
        backBtn = h(document, 'button', 'tbtn chat-prompt-back', 'Back');
        backBtn.type = 'button';
        backBtn.addEventListener('click', () => {
          const st = entry.chat.promptState;
          if (st.submitting) return;
          st.step = Math.max(0, info.index - 1);
          if (!keepCodexDraft(st)) st.error = '';
          render(entry);
        });
        acts.append(backBtn);
      }
      const isNextStep = info.isMultiQ && info.index < info.total - 1;
      const submitBtn = h(
        document,
        'button',
        isNextStep ? 'tbtn btn-pri chat-prompt-next' : 'tbtn btn-pri chat-prompt-submit',
        isNextStep ? 'Next' : 'Submit answer',
      );
      submitBtn.type = 'button';
      submitBtn.addEventListener('click', () => advanceOrSubmit(entry));
      const termBtn = makeTerminalBtn(phone ? 'tbtn chat-prompt-term-btn is-full' : 'tbtn chat-prompt-term-btn');
      termBtn.addEventListener('click', () => {
        entry.chat.promptState.error = '';
        onSwitchToTerminal(entry.id);
      });
      acts.append(submitBtn);
      if (!phone) acts.append(termBtn);
      card.append(acts);
      if (phone) card.append(termBtn);

      dom.dock.replaceChildren(card);
      dom.card = card;
      dom.errEl = errEl;
      dom.optButtons = optButtons;
      dom.actionButtons = [];
      dom.backBtn = backBtn;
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
          p.renderedStep = -1;
        }
        return;
      }
      const phone = Boolean(state.phoneLayout);
      const mode = phone ? 'phone' : 'desktop';
      const step = activeStepInfo(p).index;
      if (p.renderedKey !== p.key || p.renderedMode !== mode || p.renderedStep !== step) {
        if (isAmbiguousPrompt(prompt)) renderAmbiguous(entry, dom, prompt);
        else if (prompt.kind === 'permission') renderPermission(entry, dom, prompt, phone);
        else renderQuestion(entry, dom, prompt, phone);
        // A new prompt or step opens at its top. A card drawn again, as after a tab switch or a turned phone, stays where it was.
        if (p.scrollKey !== `${p.key}:${step}`) p.scrollTop = 0;
        p.scrollKey = `${p.key}:${step}`;
        dom.dock.scrollTop = p.scrollTop;
        p.renderedKey = p.key;
        p.renderedMode = mode;
        p.renderedStep = step;
      }
      syncInteractiveState(entry);
    }

    function applyPrompt(entry, rawPrompt, pollStarted) {
      const chat = entry && entry.chat;
      if (!chat) return;
      const p = chat.promptState;
      const next = normalizeClientPrompt(rawPrompt);
      // Moving the mark redraws the menu before the reply returns.
      if (p.prompt?.menu && p.submitting && (!next || next.id === p.prompt.id)) return;
      // Arrow keys restart the server's quiet wait. A poll started then cannot confirm dismissal.
      if (p.prompt?.menu && p.error && !next && pollStarted < p.menuQuietUntil) return;
      // Codex can hide the picker between answers. Keep the draft through the reply and any partial failure.
      if (!next && keepCodexDraft(p)) return;
      const nextKey = next ? `${next.id}:${next.rev}` : '';
      if (nextKey !== p.key) {
        const sameMenu = next?.menu && next.id === p.prompt?.id;
        p.prompt = next;
        p.key = nextKey;
        p.replySeq += 1;
        p.step = 0;
        p.answers = next && Array.isArray(next.questions)
          ? next.questions.map(() => ({ selected: [], otherText: '' }))
          : [];
        p.selected = [];
        p.otherText = '';
        p.submitting = false;
        if (!sameMenu) p.error = '';
        p.renderedStep = -1;
      }
      render(entry);
    }

    function handleKeydown(entry, ev) {
      if (!entry || !entry.chat || !isChatOpen(entry)) return false;
      const p = entry.chat.promptState;
      const c = entry.chat.composer;
      const composerEmpty = !c || !c.draftText;
      const composerInput = c && c.dom ? c.dom.input : null;
      const info = p.prompt ? activeStepInfo(p) : null;
      const act = promptKeyAction(ev, {
        prompt: p.prompt,
        composerEmpty,
        composerInput,
        phoneLayout: Boolean(state.phoneLayout),
        activeQuestion: info ? info.q : null,
      });
      if (!act) return false;
      const choice = info.q.choices[act.index];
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
