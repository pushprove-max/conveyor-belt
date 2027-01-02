// SPDX-License-Identifier: Apache-2.0
// Unified 4-CLI Dashboard Sign-In Modal (index.html, #cli-signin): admin-only add/reauth flow for Claude, Codex,
// Antigravity, and OpenCode backed by /api/accounts/login/* and /ws/accounts/login. Uses pure rules from
// parts/ct-cli-signin-rules.js (loaded immediately before this file). Never logs, stores, or echoes pasted codes.
(() => {
  'use strict';

  const R = window.CT_CLI_SIGNIN_RULES;
  if (!R) return;
  const {
    CLIS,
    MULTI_CLIS,
    CODEX_CODE_RE,
    AGY_CALLBACK,
    OPENCODE_MANUAL_CMD,
    CLI_LABELS,
    CLI_TTLS,
    isTerminalPhase,
    validateName,
    validateAuthUrl,
    validateChallengeUrl,
    validatePastedInput,
    errorDetail,
    countdownText,
    opencodeWsUrl,
  } = R;

  if (typeof document === 'undefined' || typeof window === 'undefined') {
    if (typeof window !== 'undefined') window.CT_CLI_SIGNIN = Object.freeze({ rules: R });
    return;
  }

  const POLL_INTERVAL_MS = 2000;
  const byId = (id) => document.getElementById(id);
  const el = (tag, cls, text) => {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text !== undefined && text !== null) n.textContent = text;
    return n;
  };
  const isAdmin = () => Boolean(window.DASH_APP?.update?.isAdmin?.());
  const existingFor = (cli) => {
    const map = st.existingNames;
    return map && Array.isArray(map[cli]) ? map[cli] : [];
  };

  const st = {
    open: false,
    cli: 'claude',
    intent: 'add',
    account: null,
    hostName: 'local',
    existingNames: {},
    nameDraft: '',
    nameError: null,
    jobId: null,
    flowToken: null,
    phase: 'idle',
    prompt: null,
    error: null,
    verificationUrl: null,
    expiresAt: null,
    codeAccepted: false,
    starting: false,
    submitting: false,
    cancelling: false,
    cancelError: null,
    manualFallback: false,
    fallbackReason: '',
    codeError: null,
    pollTimer: null,
    tickTimer: null,
    ws: null,
    term: null,
    fitAddon: null,
    termStatus: '',
    termSeq: 0,
    onSuccess: null,
    opencodeTicketTried: null,
    flowGen: 0,
  };

  let codeInputEl = null;
  let xtermLoading = null;

  function clearCodeInput() {
    if (codeInputEl) codeInputEl.value = '';
    const live = byId('cli-signin-code');
    if (live) live.value = '';
    st.codeError = null;
  }

  function stopTimers() {
    if (st.pollTimer !== null) { window.clearTimeout(st.pollTimer); st.pollTimer = null; }
    if (st.tickTimer !== null) { window.clearInterval(st.tickTimer); st.tickTimer = null; }
  }

  function disposeTerminal() {
    st.termSeq += 1;
    if (st.ws) {
      const ws = st.ws;
      st.ws = null;
      try { if (ws.readyState === 1) ws.send(JSON.stringify({ type: 'close' })); } catch { /* closing */ }
      try { ws.close(1000, 'closed'); } catch { /* closing */ }
    }
    if (st.fitAddon) {
      try { st.fitAddon.dispose?.(); } catch { /* ignore */ }
      st.fitAddon = null;
    }
    if (st.term) {
      try { st.term.dispose?.(); } catch { /* ignore */ }
      st.term = null;
    }
    st.termStatus = '';
  }

  function resetJobFields() {
    st.jobId = null;
    st.flowToken = null;
    st.phase = 'idle';
    st.prompt = null;
    st.error = null;
    st.verificationUrl = null;
    st.expiresAt = null;
    st.codeAccepted = false;
    st.starting = false;
    st.submitting = false;
    st.cancelError = null;
    st.manualFallback = false;
    st.fallbackReason = '';
    st.opencodeTicketTried = null;
  }

  async function postJson(url, body) {
    const res = await window.fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    });
    let data;
    const ct = res.headers?.get?.('content-type') || '';
    if (/json/i.test(ct)) {
      try { data = await res.json(); } catch { data = null; }
    } else {
      const txt = await res.text().catch(() => '');
      try { data = txt ? JSON.parse(txt) : null; } catch { data = txt ? { message: txt.trim() } : null; }
    }
    return { ok: res.ok, status: res.status, data };
  }

  async function cancelActiveJob() {
    st.flowGen += 1;
    clearCodeInput();
    stopTimers();
    disposeTerminal();
    if (!st.jobId || !st.flowToken || isTerminalPhase(st.phase)) {
      resetJobFields();
      return true;
    }
    const jobId = st.jobId, flowToken = st.flowToken;
    st.cancelling = true;
    st.cancelError = null;
    render();
    try {
      const res = await postJson('/api/accounts/login/cancel', { jobId, flowToken });
      st.cancelling = false;
      if (!res.ok && res.data?.error === 'conflict_committing') {
        st.cancelError = errorDetail('conflict_committing', res.data?.message, st.cli);
        render();
        return false;
      }
      resetJobFields();
      return true;
    } catch {
      st.cancelling = false;
      resetJobFields();
      return true;
    }
  }

  function updateCountdowns() {
    if (!st.expiresAt) return;
    const body = byId('cli-signin-body');
    if (!body) return;
    const text = countdownText(st.expiresAt);
    body.querySelectorAll('[data-signin-countdown]').forEach((node) => {
      if (node.textContent !== text) node.textContent = text;
    });
  }

  function startCountdown() {
    if (st.tickTimer !== null) window.clearInterval(st.tickTimer);
    st.tickTimer = window.setInterval(updateCountdowns, 1000);
  }

  function pollViewKey() {
    const p = st.prompt;
    return [
      st.phase,
      p?.mode || '',
      p?.url || '',
      p?.code || '',
      st.error?.code || '',
      st.verificationUrl || '',
      st.codeAccepted ? '1' : '0',
    ].join('\0');
  }

  function schedulePoll(jobId, flowToken) {
    if (st.pollTimer !== null) window.clearTimeout(st.pollTimer);
    st.pollTimer = window.setTimeout(() => pollJob(jobId, flowToken), POLL_INTERVAL_MS);
  }

  function applyJob(job) {
    if (!job || typeof job !== 'object') return;
    st.phase = job.phase || st.phase;
    st.expiresAt = job.expiresAt || st.expiresAt;
    st.codeAccepted = Boolean(job.codeAccepted);
    st.verificationUrl = job.cli === 'antigravity' && job.verificationUrl
      ? validateChallengeUrl(job.verificationUrl)
      : null;
    if (job.phase === 'waiting' && job.prompt) {
      if (job.cli === 'opencode' && job.prompt.mode === 'pty') {
        st.prompt = { mode: 'pty' };
      } else if (job.cli === 'codex') {
        const url = validateAuthUrl('codex', job.prompt.url);
        const code = typeof job.prompt.code === 'string' && CODEX_CODE_RE.test(job.prompt.code) ? job.prompt.code : null;
        if (url && code) st.prompt = { url, code };
        else { st.prompt = null; st.error = errorDetail('invalid_prompt_url', null, job.cli); }
      } else {
        const url = validateAuthUrl(job.cli, job.prompt.url);
        if (url) st.prompt = { url };
        else { st.prompt = null; st.error = errorDetail('invalid_prompt_url', null, job.cli); }
      }
    } else if (job.phase !== 'waiting') {
      st.prompt = null;
    }
    if (job.error) {
      st.error = errorDetail(job.error, null, job.cli);
    } else if (job.phase === 'expired') {
      st.error = errorDetail('login_expired', null, job.cli);
    } else if (job.phase === 'cancelled') {
      st.error = errorDetail('cancelled', null, job.cli);
    } else if (job.phase === 'failed' && !st.error) {
      st.error = errorDetail('login_failed', null, job.cli);
    }
  }

  async function pollJob(jobId, flowToken) {
    if (!st.open || st.jobId !== jobId || st.flowToken !== flowToken || isTerminalPhase(st.phase)) return;
    const beforeKey = pollViewKey();
    try {
      const res = await postJson('/api/accounts/login/poll', { jobId, flowToken });
      if (!st.open || st.jobId !== jobId || st.flowToken !== flowToken) return;
      if (res.data?.job) applyJob(res.data.job);
      if (!res.ok) {
        st.error = errorDetail(res.data?.error || 'host_error', res.data?.message, st.cli);
        if (!res.data?.job) st.phase = 'failed';
      }
      if (isTerminalPhase(st.phase)) {
        stopTimers();
        clearCodeInput();
        disposeTerminal();
        if (st.phase === 'succeeded' && typeof st.onSuccess === 'function') st.onSuccess(st.cli, st.account);
        render();
        return;
      }
      if (st.cli === 'opencode' && st.phase === 'waiting' && st.prompt?.mode === 'pty' && st.opencodeTicketTried !== jobId && !st.manualFallback) {
        st.opencodeTicketTried = jobId;
        connectOpencode(jobId, flowToken);
      } else if (pollViewKey() !== beforeKey) {
        render();
      } else {
        updateCountdowns();
      }
      schedulePoll(jobId, flowToken);
    } catch {
      if (!st.open || st.jobId !== jobId || st.flowToken !== flowToken) return;
      st.error = errorDetail('host_unreachable', null, st.cli);
      if (pollViewKey() !== beforeKey) render();
      schedulePoll(jobId, flowToken);
    }
  }

  async function startLogin() {
    if (!isAdmin() || st.starting || st.cancelling) return;
    if (MULTI_CLIS.has(st.cli) && st.intent === 'add') {
      const chk = validateName(st.cli, 'add', st.nameDraft, existingFor(st.cli));
      if (!chk.ok) {
        st.nameError = chk;
        render();
        return;
      }
      st.account = chk.name;
    }
    st.nameError = null;
    clearCodeInput();
    stopTimers();
    disposeTerminal();
    st.starting = true;
    st.error = null;
    st.verificationUrl = null;
    st.manualFallback = false;
    st.fallbackReason = '';
    st.opencodeTicketTried = null;
    render();
    const payload = { cli: st.cli, intent: MULTI_CLIS.has(st.cli) ? st.intent : 'reauth' };
    if (MULTI_CLIS.has(st.cli) && st.account && st.account !== 'default') payload.account = st.account;
    else if (MULTI_CLIS.has(st.cli) && st.intent === 'add') payload.account = st.nameDraft;
    const gen = ++st.flowGen;
    try {
      const res = await postJson('/api/accounts/login/start', payload);
      if (gen !== st.flowGen || !st.open) {
        st.starting = false;
        if (res.ok && res.data?.job?.jobId && res.data.flowToken && !isTerminalPhase(res.data.job.phase)) {
          postJson('/api/accounts/login/cancel', { jobId: res.data.job.jobId, flowToken: res.data.flowToken }).catch(() => {});
        }
        return;
      }
      st.starting = false;
      if (!res.ok || !res.data?.ok || !res.data.job || !res.data.flowToken) {
        st.error = errorDetail(res.data?.error || 'login_failed', res.data?.message, st.cli);
        st.phase = 'failed';
        render();
        return;
      }
      st.jobId = res.data.job.jobId;
      st.flowToken = res.data.flowToken;
      applyJob(res.data.job);
      startCountdown();
      if (st.cli === 'opencode' && st.phase === 'waiting' && st.prompt?.mode === 'pty') {
        st.opencodeTicketTried = st.jobId;
        connectOpencode(st.jobId, st.flowToken);
      }
      render();
      if (!isTerminalPhase(st.phase)) schedulePoll(st.jobId, st.flowToken);
    } catch {
      st.starting = false;
      if (!st.open) return;
      st.error = errorDetail('host_unreachable', null, st.cli);
      st.phase = 'failed';
      render();
    }
  }

  async function submitCode() {
    const input = byId('cli-signin-code') || codeInputEl;
    const raw = input ? input.value : '';
    // Clear the pasted code input immediately before validating or sending.
    clearCodeInput();
    if (!st.jobId || !st.flowToken || st.submitting) return;
    const chk = validatePastedInput(st.cli, raw);
    if (!chk.ok) {
      st.codeError = chk.message;
      render();
      return;
    }
    st.submitting = true;
    st.error = null;
    render();
    try {
      const res = await postJson('/api/accounts/login/code', { jobId: st.jobId, flowToken: st.flowToken, code: raw });
      st.submitting = false;
      if (!st.open) return;
      if (!res.ok || !res.data?.ok) {
        st.error = errorDetail(res.data?.error || 'code_rejected', res.data?.message, st.cli);
        render();
        return;
      }
      st.codeAccepted = true;
      st.phase = 'verifying';
      render();
      schedulePoll(st.jobId, st.flowToken);
    } catch {
      st.submitting = false;
      if (!st.open) return;
      st.error = errorDetail('host_unreachable', null, st.cli);
      render();
    }
  }

  function loadXtermAssets() {
    if (typeof window.Terminal === 'function') return Promise.resolve(true);
    if (xtermLoading) return xtermLoading;
    xtermLoading = new Promise((resolve) => {
      if (!document.querySelector('link[href="/vendor/xterm/xterm.css"]')) {
        const css = el('link');
        css.rel = 'stylesheet';
        css.href = '/vendor/xterm/xterm.css';
        document.head.append(css);
      }
      const addScript = (src) => new Promise((ok, bad) => {
        const s = el('script');
        s.src = src;
        s.async = false;
        s.addEventListener('load', ok, { once: true });
        s.addEventListener('error', bad, { once: true });
        document.head.append(s);
      });
      addScript('/vendor/xterm/xterm.js')
        .then(() => addScript('/vendor/xterm/addon-fit.js').catch(() => {}))
        .then(() => resolve(typeof window.Terminal === 'function'))
        .catch(() => resolve(false));
    });
    return xtermLoading;
  }

  async function connectOpencode(jobId, flowToken) {
    const seq = ++st.termSeq;
    st.termStatus = 'Requesting ephemeral terminal…';
    render();
    let ticketRes;
    try {
      ticketRes = await postJson('/api/accounts/login/ticket', { jobId, flowToken });
    } catch {
      if (seq !== st.termSeq || !st.open) return;
      st.manualFallback = true;
      st.fallbackReason = 'Terminal access could not be reached. Run this command on the build host instead.';
      render();
      return;
    }
    if (seq !== st.termSeq || !st.open) return;
    if (!ticketRes.ok || !ticketRes.data?.ok || !ticketRes.data.ticket || typeof window.WebSocket !== 'function') {
      st.manualFallback = true;
      st.fallbackReason = ticketRes.data?.message || 'Terminals are disabled or not granted for this session. Run this command on the build host instead.';
      render();
      return;
    }
    const ok = await loadXtermAssets();
    if (seq !== st.termSeq || !st.open) return;
    if (!ok) {
      st.manualFallback = true;
      st.fallbackReason = 'The terminal renderer could not load. Run this command on the build host instead.';
      render();
      return;
    }
    const mount = byId('cli-signin-term');
    if (!mount) return;
    mount.replaceChildren();
    // Ephemeral non-tmux PTY: zero scrollback, no auto-links, no OSC52.
    const term = new window.Terminal({
      scrollback: 0,
      linkHandler: null,
      convertEol: false,
      allowProposedApi: false,
      cursorBlink: true,
      fontSize: 12,
      cols: 100,
      rows: 24,
    });
    if (typeof term.parser?.registerOscHandler === 'function') {
      term.parser.registerOscHandler(52, () => true);
    }
    let fitAddon = null;
    if (window.FitAddon?.FitAddon) {
      fitAddon = new window.FitAddon.FitAddon();
      term.loadAddon(fitAddon);
    }
    term.open(mount);
    try { fitAddon?.fit?.(); } catch { /* ignore in narrow/headless layouts */ }
    const cols = term.cols || 100, rows = term.rows || 24;
    const wsUrl = opencodeWsUrl(window.location, jobId, cols, rows);
    const ws = new window.WebSocket(wsUrl, ['conveyor-term-v1', `conveyor-ticket-${ticketRes.data.ticket}`]);
    ws.binaryType = 'arraybuffer';
    st.term = term;
    st.fitAddon = fitAddon;
    st.ws = ws;
    st.termStatus = 'Connecting to /ws/accounts/login…';
    const statusEl = byId('cli-signin-term-status');
    if (statusEl) statusEl.textContent = st.termStatus;
    ws.addEventListener('open', () => {
      if (st.ws !== ws) return;
      st.termStatus = 'Connected (ephemeral PTY · no scrollback · auto-links off · OSC52 off)';
      const n = byId('cli-signin-term-status');
      if (n) n.textContent = st.termStatus;
    });
    ws.addEventListener('message', (ev) => {
      if (st.ws !== ws) return;
      if (typeof ev.data === 'string') return;
      if (ev.data instanceof ArrayBuffer) term.write(new Uint8Array(ev.data));
      else if (ev.data && typeof ev.data.arrayBuffer === 'function') {
        ev.data.arrayBuffer().then((buf) => { if (st.ws === ws) term.write(new Uint8Array(buf)); });
      }
    });
    ws.addEventListener('close', () => {
      if (st.ws === ws) st.ws = null;
      const n = byId('cli-signin-term-status');
      if (n && !isTerminalPhase(st.phase)) n.textContent = 'Terminal connection closed.';
    });
    ws.addEventListener('error', () => {
      if (st.ws !== ws) return;
      st.manualFallback = true;
      st.fallbackReason = 'Terminal WebSocket connection failed. Run this command on the build host instead.';
      disposeTerminal();
      render();
    });
    if (typeof term.onData === 'function') {
      term.onData((data) => {
        if (st.ws !== ws || ws.readyState !== 1) return;
        const enc = new window.TextEncoder().encode(data);
        ws.send(enc);
      });
    }
  }

  async function switchCli(cli) {
    if (cli === st.cli || !CLIS.includes(cli)) return;
    const cancelled = await cancelActiveJob();
    if (!cancelled) return;
    st.cli = cli;
    st.intent = MULTI_CLIS.has(cli) ? 'add' : 'reauth';
    st.account = null;
    st.nameDraft = '';
    st.nameError = null;
    render();
  }

  async function closeModal(force = false) {
    if (!st.open) return;
    const ok = await cancelActiveJob();
    if (!ok && !force) return;
    st.open = false;
    const dlg = byId('cli-signin');
    if (window.CT_OVERLAYS?.shows?.(dlg)) window.CT_OVERLAYS.close(true);
    else if (dlg) dlg.hidden = true;
  }

  function handleOverlayClose() {
    if (!st.open) return;
    st.open = false;
    cancelActiveJob();
  }

  const copyBtn = (text, label) => window.DASH_APP.text.rawButton(text, label, 'cli-copy');

  function extLink(href, label, cls = 'btn btn-primary') {
    const a = el('a', cls, label);
    a.href = href;
    a.target = '_blank';
    a.rel = 'noopener noreferrer';
    return a;
  }

  function renderErrorBox(err) {
    const box = el('div', 'banner-bad cli-signin-error');
    box.setAttribute('role', 'alert');
    box.append(el('strong', null, err.title), ' ', el('span', null, err.message));
    if (err.hint) box.append(el('div', 'cli-signin-hint', err.hint));
    return box;
  }

  function renderBody() {
    const body = byId('cli-signin-body');
    if (!body) return;
    codeInputEl = null;
    const wrap = el('div', 'cli-signin-wrap');

    const tabs = el('div', 'seg cli-signin-tabs');
    tabs.setAttribute('role', 'tablist');
    tabs.setAttribute('aria-label', 'CLI provider');
    CLIS.forEach((cli) => {
      const b = el('button', `btn${cli === st.cli ? ' active' : ''}`, CLI_LABELS[cli]);
      b.type = 'button';
      b.dataset.signinTab = cli;
      b.setAttribute('role', 'tab');
      b.setAttribute('aria-selected', String(cli === st.cli));
      b.disabled = st.cancelling;
      b.addEventListener('click', () => switchCli(cli));
      tabs.append(b);
    });
    wrap.append(tabs);

    const card = el('div', 'cli-signin-card');
    const head = el('div', 'cli-signin-head');
    const chipCls = st.cli === 'antigravity' ? 'chip-agy' : `chip-${st.cli}`;
    const modeLabel = MULTI_CLIS.has(st.cli) && st.intent === 'add' ? 'Add account' : 'Re-sign in';
    head.append(el('span', null, ''), el('span', 'cli-signin-ttl', `${CLI_TTLS[st.cli]}s TTL`));
    head.firstChild.append(el('span', `chip ${chipCls}`, CLI_LABELS[st.cli]), ' ', el('strong', null, modeLabel));
    if (st.expiresAt && !isTerminalPhase(st.phase)) {
      const cd = el('span', 'chip chip-quiet cli-signin-cd', countdownText(st.expiresAt));
      cd.dataset.signinCountdown = '1';
      head.append(cd);
    }
    card.append(head);

    if (st.cancelError) card.append(renderErrorBox(st.cancelError));

    if (st.phase === 'succeeded') {
      const ok = el('div', 'banner-ok cli-signin-ok');
      ok.append(el('strong', null, `${CLI_LABELS[st.cli]} sign-in complete.`), ' Credentials stay on ', el('code', null, st.hostName), '.');
      card.append(ok);
    } else if (st.error) {
      card.append(renderErrorBox(st.error));
    }

    if (st.cli === 'antigravity' && st.error?.code === 'verification_required') {
      if (st.verificationUrl) {
        const row = el('div', 'cli-signin-actions');
        row.append(extLink(st.verificationUrl, 'Open Google verification', 'btn'));
        card.append(row);
      }
      const restart = el('button', 'btn btn-primary', 'Restart Antigravity sign-in');
      restart.type = 'button';
      restart.dataset.signinRestart = 'antigravity';
      restart.addEventListener('click', () => { resetJobFields(); startLogin(); });
      const actRow = el('div', 'cli-signin-actions');
      actRow.append(restart);
      card.append(actRow);
    }

    const showStart = !st.jobId || (isTerminalPhase(st.phase) && st.phase !== 'succeeded' && !(st.cli === 'antigravity' && st.error?.code === 'verification_required'));
    if (showStart) {
      const desc = st.cli === 'claude'
        ? 'Uses stdout OAuth link and one-time pasted code (localhost redirects are rejected).'
        : st.cli === 'codex'
          ? 'Uses empty-stage device code sign-in. Credentials stay isolated on the build host.'
          : st.cli === 'antigravity'
            ? `Uses Google OAuth with callback ${AGY_CALLBACK}.`
            : 'Uses an ephemeral non-tmux PTY over /ws/accounts/login. Providers requiring a localhost callback may need CLI sign-in on the host.';
      card.append(el('div', 'cli-signin-desc', desc));

      if (MULTI_CLIS.has(st.cli) && st.intent === 'add') {
        const field = el('label', 'cli-signin-field');
        field.append(el('span', null, 'New account name'));
        const inp = el('input', 'field cli-signin-name');
        inp.type = 'text';
        inp.id = 'cli-signin-name';
        inp.autocomplete = 'off';
        inp.spellcheck = false;
        inp.placeholder = st.cli === 'claude' ? 'e.g. second' : 'e.g. team-2';
        inp.value = st.nameDraft;
        inp.addEventListener('input', () => {
          st.nameDraft = inp.value;
          const chk = validateName(st.cli, 'add', inp.value, existingFor(st.cli));
          st.nameError = inp.value.length && !chk.ok ? chk : null;
          const errNode = byId('cli-signin-name-err');
          if (errNode) {
            errNode.textContent = st.nameError ? st.nameError.message : '';
            errNode.hidden = !st.nameError;
          }
        });
        field.append(inp);
        card.append(field);
        const nameErr = el('p', 'warn-note cli-signin-name-err', st.nameError ? st.nameError.message : '');
        nameErr.id = 'cli-signin-name-err';
        nameErr.setAttribute('role', 'alert');
        nameErr.hidden = !st.nameError;
        card.append(nameErr);
      }

      const startRow = el('div', 'cli-signin-actions');
      const startBtn = el('button', 'btn btn-primary', st.starting ? 'Starting…' : 'Start sign-in');
      startBtn.type = 'button';
      startBtn.dataset.signinStart = st.cli;
      startBtn.disabled = st.starting || st.cancelling;
      startBtn.addEventListener('click', startLogin);
      startRow.append(startBtn);
      card.append(startRow);
    }

    if (st.phase === 'waiting' && st.prompt) {
      if (st.cli === 'claude' && st.prompt.url) {
        card.append(el('div', 'oauth-url', st.prompt.url));
        const acts = el('div', 'cli-signin-actions');
        acts.append(extLink(st.prompt.url, 'Open Claude sign-in'), copyBtn(st.prompt.url, 'Copy link'));
        card.append(acts);
        card.append(renderCodeForm('Paste authorization code (sent once via 0600 FIFO)…'));
      } else if (st.cli === 'codex' && st.prompt.url && st.prompt.code) {
        const dev = el('div', 'device-code');
        dev.append(el('span', 'device-code-val', st.prompt.code), copyBtn(st.prompt.code, 'Copy code'), extLink(st.prompt.url, 'Open OpenAI'));
        card.append(dev);
        const warn = el('div', 'banner-warn cli-signin-confirm');
        const acctLabel = st.account || 'default';
        warn.append(el('strong', null, 'Confirm host & account: '), el('code', null, acctLabel), ' on ', el('code', null, st.hostName), '. Never enter a code from another site or person.');
        card.append(warn);
        const wait = el('div', 'cli-signin-wait');
        wait.append('Waiting for confirmation · expires in ');
        const cd = el('strong', null, countdownText(st.expiresAt) || '—');
        cd.dataset.signinCountdown = '1';
        wait.append(cd);
        card.append(wait);
      } else if (st.cli === 'antigravity' && st.prompt.url) {
        card.append(el('div', 'oauth-url', st.prompt.url));
        const acts = el('div', 'cli-signin-actions');
        acts.append(extLink(st.prompt.url, 'Open Google sign-in'), copyBtn(st.prompt.url, 'Copy link'));
        card.append(acts);
        card.append(renderCodeForm(`Paste code or ${AGY_CALLBACK}?code=…`));
      } else if (st.cli === 'opencode' && st.prompt.mode === 'pty') {
        card.append(el('div', 'cli-signin-desc', 'Note: OpenCode providers that redirect to localhost cannot complete through a remote browser session. Use the command below on the build host if needed.'));
        if (st.manualFallback) {
          const fb = el('div', 'banner-warn cli-signin-fallback');
          fb.append(el('div', null, st.fallbackReason || 'Interactive terminal is unavailable.'));
          const cmdRow = el('div', 'cli-signin-actions');
          cmdRow.append(el('code', 'oauth-url', OPENCODE_MANUAL_CMD), copyBtn(OPENCODE_MANUAL_CMD, 'Copy command'));
          fb.append(cmdRow);
          card.append(fb);
        } else {
          const status = el('div', 'cli-signin-term-status', st.termStatus || 'Connecting…');
          status.id = 'cli-signin-term-status';
          const termBox = el('div', 'term-embed cli-signin-term');
          termBox.id = 'cli-signin-term';
          card.append(status, termBox);
        }
      }
    } else if (st.phase === 'verifying' || st.phase === 'committing') {
      card.append(el('div', 'cli-signin-wait', st.phase === 'committing' ? 'Saving verified credentials on the build host…' : 'Verifying sign-in with provider…'));
    }

    const foot = el('div', 'cli-signin-foot');
    if (st.jobId && !isTerminalPhase(st.phase)) {
      const cancelBtn = el('button', 'btn btn-quiet', st.cancelling ? 'Cancelling…' : 'Cancel sign-in');
      cancelBtn.type = 'button';
      cancelBtn.dataset.signinCancel = '1';
      cancelBtn.disabled = st.cancelling;
      cancelBtn.addEventListener('click', async () => { await cancelActiveJob(); render(); });
      foot.append(cancelBtn);
    }
    const closeBtn = el('button', 'btn', 'Close');
    closeBtn.type = 'button';
    closeBtn.addEventListener('click', () => closeModal());
    foot.append(closeBtn);

    wrap.append(card, foot);
    body.replaceChildren(wrap);
  }

  function renderCodeForm(placeholder) {
    const form = el('div', 'cli-signin-code-form');
    const inp = el('input', 'field oauth-url cli-signin-code');
    inp.type = 'text';
    inp.id = 'cli-signin-code';
    inp.autocomplete = 'off';
    inp.spellcheck = false;
    inp.setAttribute('autocapitalize', 'off');
    inp.placeholder = placeholder;
    inp.value = '';
    codeInputEl = inp;
    const submit = el('button', 'btn btn-primary', st.submitting ? 'Submitting…' : 'Finish sign-in');
    submit.type = 'button';
    submit.dataset.signinSubmit = '1';
    submit.disabled = st.submitting;
    submit.addEventListener('click', submitCode);
    inp.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); submitCode(); } });
    form.append(inp, submit);
    if (st.codeError) {
      const err = el('p', 'warn-note', st.codeError);
      err.setAttribute('role', 'alert');
      form.append(err);
    }
    return form;
  }

  function render() {
    if (!st.open) return;
    renderBody();
  }

  function open(opts = {}) {
    if (!isAdmin()) return false;
    const dlg = byId('cli-signin');
    if (!dlg) return false;
    const cli = CLIS.includes(opts.cli) ? opts.cli : 'claude';
    const intent = MULTI_CLIS.has(cli) && opts.intent === 'add' ? 'add' : 'reauth';
    stopTimers();
    disposeTerminal();
    clearCodeInput();
    resetJobFields();
    st.open = true;
    st.cli = cli;
    st.intent = intent;
    st.account = intent === 'reauth' && typeof opts.account === 'string' && opts.account ? opts.account : null;
    st.hostName = typeof opts.hostName === 'string' && opts.hostName ? opts.hostName : 'local';
    st.existingNames = opts.existingNames && typeof opts.existingNames === 'object' ? opts.existingNames : {};
    st.nameDraft = '';
    st.nameError = null;
    st.onSuccess = typeof opts.onSuccess === 'function' ? opts.onSuccess : null;
    const title = byId('cli-signin-title');
    if (title) title.textContent = 'Sign in to CLI accounts';
    render();
    if (window.CT_OVERLAYS?.dialog) window.CT_OVERLAYS.dialog(dlg, 'modal', null, opts.from || null);
    else dlg.hidden = false;
    if (!dlg.dataset.overlayBound) {
      dlg.dataset.overlayBound = '1';
      dlg.addEventListener('ct-overlay-close', handleOverlayClose);
    }
    dlg.querySelectorAll('[data-signin-close]').forEach((b) => {
      if (!b.dataset.bound) {
        b.dataset.bound = '1';
        b.addEventListener('click', () => closeModal());
      }
    });
    if (opts.autoStart && (intent === 'reauth' || !MULTI_CLIS.has(cli))) startLogin();
    return true;
  }

  // Ensure Escape also clears pasted code and cancels active jobs.
  document.addEventListener('keydown', (e) => {
    const dlg = byId('cli-signin');
    if (e.key === 'Escape' && st.open && (!window.CT_OVERLAYS?.shows || window.CT_OVERLAYS.shows(dlg))) {
      e.preventDefault();
      e.stopImmediatePropagation();
      closeModal();
    }
  }, true);

  window.CT_CLI_SIGNIN = Object.freeze({
    rules: R,
    open,
    close: closeModal,
    isOpen: () => st.open,
    postJson,
    _switchCli: switchCli,
  });
})();
