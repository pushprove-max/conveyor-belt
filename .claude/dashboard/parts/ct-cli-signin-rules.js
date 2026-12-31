// SPDX-License-Identifier: Apache-2.0
// Pure, DOM-free validation and error-mapping rules for the 4-CLI Dashboard Sign-In Modal (parts/ct-cli-signin.js).
// Mirrors canonical constants and URL/code validators from conveyor/pylib/login_common.py and dashboard_server_base.py.
// Loaded in index.html immediately before parts/ct-cli-signin.js; exposed as window.CT_CLI_SIGNIN_RULES.
(() => {
  'use strict';

  const CLIS = Object.freeze(['claude', 'codex', 'antigravity', 'opencode']);
  const MULTI_CLIS = new Set(['claude', 'codex']);
  const TERMINAL_PHASES = new Set(['succeeded', 'failed', 'cancelled', 'expired']);
  const ACCOUNT_NAME_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/;
  const CODEX_CODE_RE = /^[A-Za-z0-9][A-Za-z0-9-]{3,31}$/;
  const CLAUDE_PATH_RE = /^\/(?:cai\/)?oauth\/authorize$/;
  const AGY_AUTH_PATH_RE = /^\/o\/oauth2\/(?:v2\/)?auth$/;
  const AGY_CHALLENGE_PATH_RE = /^\/(?:v3\/)?signin\/continue$/;
  const AGY_CALLBACK = 'https://antigravity.google/oauth-callback';
  const AGY_CHALLENGE_PARAMS = new Set([
    'sarp', 'scc', 'continue', 'plt', 'flowName', 'flowEntry',
    'authuser', 'hl', 'tl', 'rart', 'cid', 'gl', 'service',
    'ifkv', 'osid', 'passive', 'followup', 'ddm', 'dsh',
  ]);
  const AGY_CONTINUE_HOSTS = new Set([
    'accounts.google.com', 'antigravity.google',
    'developers.google.com', 'cloud.google.com', 'google.com',
  ]);
  const OPENCODE_MANUAL_CMD = 'conveyor.sh login opencode';
  const MAX_CODE_BYTES = 512;
  const MAX_URL_LENGTH = 4096;
  const CLI_LABELS = Object.freeze({
    claude: 'Claude',
    codex: 'Codex',
    antigravity: 'Antigravity',
    opencode: 'OpenCode',
  });
  const CLI_TTLS = Object.freeze({ claude: 600, codex: 900, antigravity: 300, opencode: 900 });

  const ERROR_DETAILS = Object.freeze({
    account_busy: ['Account in use', 'A live card is currently using this account.', 'Wait for the active card to finish before removing or re-authenticating this account.'],
    account_in_use: ['Account referenced by projects', 'One or more projects still reference this account.', 'Remove this account from those projects in Rules first. No project rules were changed.'],
    account_not_found: ['Account not found', 'This account was not found on the build host.', 'Refresh the account list and try again.'],
    cancelled: ['Sign-in cancelled', 'The sign-in attempt was cancelled.', 'Start a new sign-in when you are ready.'],
    cli_missing: ['CLI not installed', 'This CLI is not installed on the build host.', 'Install it on the build host, then try signing in again.'],
    code_already_used: ['Code already submitted', 'A code has already been accepted for this sign-in.', 'Wait for verification to finish, or cancel and start a new sign-in.'],
    code_rejected: ['Code rejected', 'The pasted code was rejected.', 'Check that you copied the full one-time code or callback URL and try again.'],
    conflict_committing: ['Sign-in is saving credentials', 'This sign-in is already committing credentials and cannot be cancelled.', 'Wait a moment for it to complete.'],
    credential_store_unavailable: ['Credential store unavailable', 'The credential store is unavailable on the build host.', 'Check the build host keyring or file auth store, then restart sign-in.'],
    duplicate_identity: ['Duplicate provider account', 'This provider account is already registered.', 'Re-sign in to the existing account row instead of adding a duplicate.'],
    duplicate_name: ['Account name already exists', 'An account with this name is already registered.', 'Choose a different name or re-sign in to the existing account.'],
    forbidden: ['Access denied', 'This session or flow token cannot access that sign-in job.', 'Close this dialog and start a new sign-in as an admin.'],
    host_error: ['Unexpected host response', 'The build host returned an unexpected response.', 'Try again. If it keeps failing, check the host service log.'],
    host_start_failed: ['Could not start host command', 'The Board could not start the sign-in command on the build host.', 'Check that the host is reachable and Conveyor is installed.'],
    host_timeout: ['Host timed out', 'The build host did not respond in time.', 'Try again when the host is less busy.'],
    host_too_old: ['Host engine too old', 'The host engine does not support browser sign-in yet.', 'Update Conveyor on the build host, then try signing in again.'],
    host_unreachable: ['Host unreachable', 'The build host did not answer.', 'Check SSH or local service health and try again.'],
    identity_mismatch: ['Account identity mismatch', 'The signed-in identity does not match the existing account.', 'Sign in with the same provider account, or add a new named account instead.'],
    inspection_failed: ['Project inspection failed', 'One or more projects could not be inspected for account references.', 'Fix the affected project records before removing this account.'],
    invalid_input: ['Invalid input', 'The request input is invalid.', 'Use letters, numbers, dots, underscores, or hyphens (starting with a letter or number).'],
    invalid_prompt_url: ['Invalid authorization URL', 'The host returned an authorization URL that failed validation.', 'Do not open unverified links. Restart sign-in or check the host engine.'],
    invalid_url: ['Rejected URL', 'The authorization URL was rejected.', 'Restart sign-in and verify the host engine is up to date.'],
    login_expired: ['Sign-in expired', 'This sign-in attempt timed out before finishing.', 'Start a new sign-in attempt to get a fresh link or code.', true],
    login_failed: ['Sign-in failed', 'The sign-in attempt did not succeed.', 'Try starting sign-in again.', true],
    no_active_job: ['No active sign-in job', 'No matching sign-in job was found on the host.', 'Start a new sign-in attempt.', true],
    reserved_name: ['Reserved account name', 'That account name is reserved.', 'Choose a name other than default (or review for Codex).'],
    unsupported: ['Operation not supported', 'This CLI supports only a single host login.', 'Use Re-sign in for this CLI instead of adding a named account.'],
    verification_required: ['Verification required', 'Google asked for extra account verification (VALIDATION_REQUIRED). This attempt has ended.', 'Complete verification using the link below, then click Restart Antigravity sign-in.', true],
    worker_busy: ['Another sign-in is running', 'Another sign-in job is already active on this host.', 'Finish or cancel the active sign-in first, then try again.'],
  });

  const isTerminalPhase = (phase) => typeof phase === 'string' && TERMINAL_PHASES.has(phase);

  function utf8Len(str) {
    const TE = (typeof window !== 'undefined' && window.TextEncoder) || (typeof globalThis !== 'undefined' && globalThis.TextEncoder);
    if (typeof TE === 'function') return new TE().encode(str).length;
    return unescape(encodeURIComponent(str)).length;
  }

  function hasBadUrlChars(raw) {
    if (typeof raw !== 'string' || !raw || raw.length > MAX_URL_LENGTH) return true;
    for (let i = 0; i < raw.length; i += 1) {
      const c = raw.charCodeAt(i);
      if (c <= 32 || c === 127 || c === 92) return true;
    }
    return false;
  }

  function isLoopbackHost(host) {
    const h = String(host || '').replace(/^\[|\]$/g, '').toLowerCase();
    if (!h) return false;
    if (h === 'localhost' || h.endsWith('.localhost') || h === '::1' || h === '0.0.0.0' || h === '::') return true;
    if (/^127(?:\.\d{1,3}){3}$/.test(h)) return true;
    return false;
  }

  function parseHttpsBase(raw, allowedHosts) {
    if (hasBadUrlChars(raw) || !raw.startsWith('https://')) return null;
    try {
      const u = new URL(raw);
      if (u.protocol !== 'https:' || (u.port && u.port !== '443') || u.username || u.password) return null;
      const host = (u.hostname || '').toLowerCase();
      if (!allowedHosts.has(host)) return null;
      return u;
    } catch {
      return null;
    }
  }

  function hasLoopbackRedirect(query) {
    let params;
    try {
      params = new URLSearchParams(query);
    } catch {
      return false;
    }
    for (const val of params.values()) {
      let cand = val;
      for (let i = 0; i < 3; i += 1) {
        try {
          const p = new URL(cand);
          if (isLoopbackHost(p.hostname)) return true;
        } catch {
          // Not a full URL yet; still try decoding below.
        }
        try {
          const decoded = decodeURIComponent(cand);
          if (decoded === cand) break;
          cand = decoded;
        } catch {
          break;
        }
      }
    }
    return false;
  }

  function validateAuthUrl(cli, raw) {
    if (cli === 'claude') {
      const u = parseHttpsBase(raw, new Set(['claude.ai', 'claude.com']));
      if (!u || !CLAUDE_PATH_RE.test(u.pathname) || !u.search || u.search === '?') return null;
      if (hasLoopbackRedirect(u.search)) return null;
      return raw;
    }
    if (cli === 'codex') {
      const u = parseHttpsBase(raw, new Set(['auth.openai.com']));
      if (!u || u.pathname !== '/codex/device' || u.search) return null;
      return raw;
    }
    if (cli === 'antigravity') {
      const u = parseHttpsBase(raw, new Set(['accounts.google.com']));
      if (!u || !AGY_AUTH_PATH_RE.test(u.pathname)) return null;
      const redirects = u.searchParams.getAll('redirect_uri');
      if (redirects.length !== 1 || redirects[0] !== AGY_CALLBACK) return null;
      return raw;
    }
    return null;
  }

  function validateChallengeUrl(raw) {
    const u = parseHttpsBase(raw, new Set(['accounts.google.com']));
    if (!u || !AGY_CHALLENGE_PATH_RE.test(u.pathname)) return null;
    const entries = Array.from(u.searchParams.entries());
    if (!entries.length) return null;
    for (const [key, val] of entries) {
      if (!AGY_CHALLENGE_PARAMS.has(key)) return null;
      if (key === 'continue' || key === 'followup') {
        const inner = parseHttpsBase(val, AGY_CONTINUE_HOSTS);
        if (!inner || hasLoopbackRedirect(inner.search)) return null;
      }
    }
    return raw;
  }

  // Strict allowlist validation without trimming, stripping, or lowercasing invalid characters.
  function validateName(cli, intent, rawName, existingNames = []) {
    if (!MULTI_CLIS.has(cli)) {
      return intent === 'add'
        ? { ok: false, error: 'unsupported', message: `${CLI_LABELS[cli] || cli} supports only a single host login.` }
        : { ok: true, name: null };
    }
    if (intent !== 'add') {
      if (rawName === null || rawName === undefined || rawName === '' || rawName === 'default') {
        return { ok: true, name: null };
      }
      if (typeof rawName !== 'string' || !ACCOUNT_NAME_RE.test(rawName)) {
        return { ok: false, error: 'invalid_input', message: 'Use 1–64 letters, numbers, dots, underscores, or hyphens, starting with a letter or number.' };
      }
      if (cli === 'codex' && rawName.toLowerCase() === 'review') {
        return { ok: false, error: 'reserved_name', message: '"review" is reserved for Codex.' };
      }
      return { ok: true, name: rawName };
    }
    if (typeof rawName !== 'string' || !rawName.length) {
      return { ok: false, error: 'invalid_input', message: 'Enter an account name.' };
    }
    if (!ACCOUNT_NAME_RE.test(rawName)) {
      return { ok: false, error: 'invalid_input', message: 'Use 1–64 letters, numbers, dots, underscores, or hyphens, starting with a letter or number. Spaces and symbols are not allowed.' };
    }
    const low = rawName.toLowerCase();
    if (low === 'default') {
      return { ok: false, error: 'reserved_name', message: '"default" is reserved. Choose another account name.' };
    }
    if (cli === 'codex' && low === 'review') {
      return { ok: false, error: 'reserved_name', message: '"review" is reserved for Codex. Choose another account name.' };
    }
    const existing = Array.isArray(existingNames) ? existingNames : [];
    if (existing.some((n) => typeof n === 'string' && n.toLowerCase() === low)) {
      return { ok: false, error: 'duplicate_name', message: `An account named "${rawName}" already exists.` };
    }
    return { ok: true, name: rawName };
  }

  function validatePastedInput(cli, raw) {
    if (typeof raw !== 'string' || !raw.length) {
      return { ok: false, error: 'code_rejected', message: cli === 'antigravity'
        ? `Paste the authorization code or the ${AGY_CALLBACK} URL.`
        : 'Paste the one-time authorization code.' };
    }
    if (utf8Len(raw) > MAX_CODE_BYTES) {
      return { ok: false, error: 'code_rejected', message: `Input exceeds the ${MAX_CODE_BYTES}-byte limit.` };
    }
    for (let i = 0; i < raw.length; i += 1) {
      const c = raw.charCodeAt(i);
      if (c < 32 || c === 127 || (c >= 0x80 && c <= 0x9f)) {
        return { ok: false, error: 'code_rejected', message: 'Control characters and newlines are not allowed in the code.' };
      }
    }
    if (/\s/.test(raw)) {
      return { ok: false, error: 'code_rejected', message: 'Remove leading, trailing, or internal spaces from the pasted code.' };
    }
    if (cli === 'antigravity' && raw.startsWith('https://')) {
      const u = parseHttpsBase(raw, new Set(['antigravity.google']));
      if (!u || u.pathname !== '/oauth-callback' || !u.searchParams.get('code')) {
        return { ok: false, error: 'code_rejected', message: `Paste the full ${AGY_CALLBACK}?code=... URL or just the authorization code.` };
      }
    }
    return { ok: true };
  }

  function errorDetail(code, serverMessage, cli) {
    const key = typeof code === 'string' && Object.hasOwn(ERROR_DETAILS, code) ? code : 'login_failed';
    const [title, defaultMsg, hint, canRestart] = ERROR_DETAILS[key];
    const message = key === 'verification_required'
      ? defaultMsg
      : (typeof serverMessage === 'string' && serverMessage.trim() ? serverMessage.trim() : defaultMsg);
    return {
      code: key,
      title,
      message,
      hint: key === 'verification_required' && cli === 'antigravity'
        ? 'Complete Google verification using the link below, then click Restart Antigravity sign-in.'
        : hint,
      canRestart: Boolean(canRestart),
    };
  }

  function countdownText(expiresAt, nowMs = Date.now()) {
    if (!expiresAt) return '';
    const end = typeof expiresAt === 'number' ? expiresAt * 1000 : Date.parse(expiresAt);
    if (!Number.isFinite(end)) return '';
    const left = Math.max(0, Math.ceil((end - nowMs) / 1000));
    if (left === 0) return 'Expired';
    const m = Math.floor(left / 60), s = left % 60;
    return `${m}:${String(s).padStart(2, '0')}`;
  }

  function opencodeWsUrl(loc, jobId, cols = 100, rows = 30) {
    const proto = loc && loc.protocol === 'http:' ? 'ws:' : 'wss:';
    const host = loc && loc.host ? loc.host : '';
    const c = Math.max(20, Math.min(500, Math.trunc(Number(cols) || 100)));
    const r = Math.max(5, Math.min(200, Math.trunc(Number(rows) || 30)));
    return `${proto}//${host}/ws/accounts/login?job=${encodeURIComponent(jobId)}&cols=${c}&rows=${r}`;
  }

  if (typeof window !== 'undefined') {
    window.CT_CLI_SIGNIN_RULES = Object.freeze({
      CLIS,
      MULTI_CLIS,
      TERMINAL_PHASES,
      ACCOUNT_NAME_RE,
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
    });
  }
})();
