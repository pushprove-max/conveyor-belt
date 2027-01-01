// SPDX-License-Identifier: Apache-2.0
// Continue in… dialog for /terminal: an editable CLI handoff (POST /api/terms/<id>/handoff preview & launch), or a spec
// sent to the Plan page. Also the Send spec to Plan dialog that the → Plan button of a Chat file link opens. Both send
// a spec with POST /api/terms/<id>/plan-seed (dashboard_server_term_plan.py): a preview, then the plan.
(() => {
  'use strict';

  const TITLE_MAX = 80; // characters of a plan's title, as plan_name_ok() in dashboard_server_plans.py
  const ROLE_RETRY_MS = 30000; // a read of the user's role that failed is made again after this
  const BRIEF = 'brief'; // the Spec source option of the session brief; a file's option has the value file:<path>
  const NO_ADDRESS = 'The plan is saved, but the Board returned no address for it. Open it from the Plan page.';
  const PLAN_SESSION_GONE = 'This session has ended. Its files can no longer be sent to Plan.';

  const CLI_LABELS = Object.freeze({
    claude: 'Claude',
    codex: 'Codex',
    opencode: 'OpenCode',
    antigravity: 'Antigravity',
  });
  const CLI_ORDER = ['codex', 'claude', 'opencode', 'antigravity'];

  function defaultTargetCli(sourceCli) {
    const src = String(sourceCli || '').toLowerCase();
    for (const cli of CLI_ORDER) {
      if (cli !== src) return cli;
    }
    return 'codex';
  }

  function defaultTargetLane(session) {
    return session && session.kind === 'lane-research' ? 'lane-research' : 'lane-fast';
  }

  function buildHandoffBody({ targetCli, targetLane, preview, brief }) {
    const body = { targetCli, preview: Boolean(preview) };
    if (targetLane === 'lane-fast' || targetLane === 'lane-research') body.targetLane = targetLane;
    if (typeof brief === 'string' && !preview) body.brief = brief;
    return body;
  }

  function handoffBlockedReason(session, agentState) {
    if (!session) return 'Select an active session to continue.';
    if (session.dead) return 'Ended sessions cannot be handed off. Use Session History to resume or start fresh.';
    if (session.kind === 'shell-host' || (typeof session.id === 'string' && session.id.startsWith('host-'))) {
      return 'Handoff to another CLI is not supported for remote sessions. An admin can select Plan page to send a spec.';
    }
    if (agentState === 'working') {
      return 'Source session is busy; wait until the active turn finishes before handing off.';
    }
    return '';
  }

  function collectHandoffEls(byId) {
    return {
      modalHandoff: byId('modal-handoff'),
      formHandoff: byId('form-handoff'),
      handoffClose: byId('handoff-close'),
      handoffCancel: byId('handoff-cancel'),
      handoffCli: byId('handoff-cli'),
      handoffLane: byId('handoff-lane'),
      handoffChip: byId('handoff-target-chip'),
      handoffMeta: byId('handoff-meta'),
      handoffWarnings: byId('handoff-warnings'),
      handoffBlocked: byId('handoff-blocked'),
      handoffBrief: byId('handoff-brief'),
      handoffRefresh: byId('handoff-refresh'),
      handoffError: byId('handoff-error'),
      handoffSubmit: byId('handoff-submit'),
      handoffDestCli: byId('handoff-dest-cli'),
      handoffDestPlan: byId('handoff-dest-plan'),
      handoffDestNote: byId('handoff-dest-note'),
      handoffCliPanel: byId('handoff-cli-panel'),
      handoffPlanPanel: byId('handoff-plan-panel'),
      handoffPlanSource: byId('handoff-plan-source'),
      handoffPlanSourceText: byId('handoff-plan-source-text'),
      handoffPlanRead: byId('handoff-plan-read'),
      handoffPlanFoot: byId('handoff-plan-foot'),
      handoffPlan: { ...collectPlanEls(byId, 'handoff-plan'), submit: byId('handoff-submit') },
      modalPlanSend: byId('modal-plan-send'),
      formPlanSend: byId('form-plan-send'),
      planSendClose: byId('plan-send-close'),
      planSendCancel: byId('plan-send-cancel'),
      planSendFile: byId('plan-send-file'),
      planSendFacts: byId('plan-send-facts'),
      planSend: collectPlanEls(byId, 'plan-send'),
    };
  }

  function collectPlanEls(byId, prefix) {
    return {
      target: byId(`${prefix}-target`),
      inSync: byId(`${prefix}-insync`),
      stale: byId(`${prefix}-stale`),
      title: byId(`${prefix}-title`),
      repo: byId(`${prefix}-repo`),
      mockups: byId(`${prefix}-mockups`),
      error: byId(`${prefix}-error`),
      result: byId(`${prefix}-result`),
      submit: byId(`${prefix}-submit`),
    };
  }

  function h(tag, cls, text) {
    const el = document.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined) el.textContent = text;
    return el;
  }

  // The live state of a session's agent, from its tab when it has one; null when it is not known.
  function agentStateOfSession(state, id) {
    const s = state.sessions.find((x) => x.id === id);
    const entry = state.tabs.get(id);
    const st = entry ? entry.status : 'idle';
    const ag = s && window.CT_TERM_STATUS?.resolveSessionAgentStatus?.(s, entry, st === 'connecting' ? 'idle' : st);
    return (ag && ag.state) || (s && !s.dead && s.agentState) || null;
  }

  // The paths of the Markdown files that Chat links in events, the newest message first, each once. Chat's own renderer
  // finds them, in a document that loads nothing.
  function specPaths(events, session) {
    const inert = document.implementation.createHTMLDocument('');
    const opts = { sessionId: session.id, sessionHost: session.host, onSendToPlan: () => {} };
    const found = new Set();
    for (const ev of [...events].reverse()) {
      if (!ev || !['user', 'assistant', 'prompt'].includes(ev.kind) || typeof ev.text !== 'string') continue;
      const drawn = window.DASH_TERM_CHAT_MD.renderMarkdown(inert, ev.text, opts);
      for (const button of drawn.querySelectorAll('[data-plan-path]')) found.add(button.dataset.planPath);
    }
    return [...found];
  }

  // The source of a preview's answer with its text: its file and the file's hash, or the session's brief. A file or a brief
  // that changed is another spec, which the user can send.
  const sourceKey = (found) => (found.spec ? `${found.spec.path}\n${found.spec.sha256}` : found.markdown);

  // The body of the submission: a new plan, or with plan, one of the preview's matchingPlans, its spec updated.
  // The server takes no title and no mockup for an update.
  function buildPlanBody({ repo, spec, plan, title, mockup }) {
    const body = { ...spec, repo, preview: false };
    if (plan) return { ...body, targetPlanId: plan.id, targetRev: plan.rev };
    return { ...body, title, ...(mockup ? { includeMockupPath: mockup } : {}) };
  }

  // The fields, the preview and the submission of a spec for one dialog. A source is {path} for a file of the session, or
  // {read} for other text: read() gives {markdown} with the other fields of a preview's answer, and a warning to show.
  // sending, which the dialogs share, has the submission of each session that has no answer yet: session id ->
  // {source, done}, done a promise of {saved, link}. A dialog that opens again waits for it, so a source is not sent twice.
  function createPlanForm({ els, state, actions, modal, isShown, canSync, mockupLabel, onChange, sending }) {
    let seq = 0;
    let sessionId = null;
    let earlier; // the session's submission that had no answer when the dialog opened; kept, as it can end before a source is chosen
    let source = null;
    let found = null; // the preview's answer
    let plan = null; // the plan to update, or null for a new one
    let choice; // the target the user chose: a plan's id, null for a new plan, or undefined until then
    let title = '';
    let titleEdited = false;
    let mockup; // the path to attach, null for none, or undefined until the user or a preview sets it
    let loading = false;
    let submitting = false;
    let saved = false;

    const post = (body) => actions.postJson(`/api/terms/${encodeURIComponent(sessionId)}/plan-seed`, body);
    const isCurrent = (mine) => mine === seq && state.openModal === modal && state.unlocked && !state.unloading;
    const message = (err) => (err && err.message) || 'Could not send the spec to Plan.';

    function paint() {
      const busy = loading || submitting || saved;
      const shownTitle = plan ? plan.title : title;
      if (els.title.value !== shownTitle) els.title.value = shownTitle;
      els.title.disabled = busy || !found || Boolean(plan);
      els.repo.disabled = busy || !els.repo.options.length;
      els.mockups.hidden = Boolean(plan) || !els.mockups.childElementCount;
      for (const box of els.mockups.querySelectorAll('input')) {
        box.checked = box.value === mockup;
        box.disabled = busy || box.dataset.oversize === '1';
      }
      if (canSync) {
        els.target.hidden = els.target.childElementCount < 2;
        for (const button of els.target.children) {
          const on = button.value === (plan ? plan.id : '');
          button.classList.toggle('active', on);
          button.setAttribute('aria-pressed', String(on));
          button.disabled = busy;
        }
        els.inSync.hidden = !plan || !plan.inSync;
        els.stale.hidden = !plan || plan.inSync;
      }
      if (isShown()) {
        els.submit.textContent = submitting ? 'Opening…' : (plan && !plan.inSync ? 'Update & open Plan →' : 'Open in Plan →');
        els.submit.disabled = busy || !found;
      }
      if (onChange) onChange({ found, loading, submitting });
    }

    function fillRepos() {
      const options = found.repos.map((repo) => {
        const option = h('option', '', repo);
        option.value = repo;
        return option;
      });
      if (!found.repo) {
        const none = h('option', '', 'Choose a project');
        none.value = '';
        options.unshift(none);
      }
      els.repo.replaceChildren(...options);
      els.repo.value = found.repo || '';
    }

    function fillMockups() {
      const { baseName, formatBytes } = window.DASH_TERM_CHAT_RUN;
      const fits = found.siblingMockups.filter((m) => !m.oversize);
      if (mockup === undefined || (mockup && !fits.some((m) => m.path === mockup))) mockup = fits.length ? fits[0].path : null;
      els.mockups.replaceChildren(...found.siblingMockups.map((m) => {
        const row = h('label', 'plan-check');
        const box = h('input');
        box.type = 'checkbox';
        box.value = m.path;
        box.dataset.oversize = m.oversize ? '1' : '';
        box.addEventListener('change', () => { mockup = box.checked ? m.path : null; paint(); });
        const text = h('span', '', `${mockupLabel}: `);
        text.append(h('code', '', m.name || baseName(m.path)), ` (${formatBytes(m.bytes)})`);
        if (m.oversize) text.append(h('span', 'plan-check-why', ' Too large: the file is over the Board’s limit for a mockup.'));
        row.append(box, text);
        return row;
      }));
    }

    function fillTargets() {
      // The server also gives the plans whose spec only has the same file name: a sync would replace another file's spec.
      const plans = found.matchingPlans.filter((p) => p.sourcePath === found.spec.path);
      plan = choice === null ? null : (plans.find((p) => p.id === choice) || plans[0] || null);
      els.target.replaceChildren(...[null, ...plans].map((p) => {
        const button = h('button', '', p ? `Sync to existing (${p.id})` : 'Create new plan');
        button.type = 'button';
        button.value = p ? p.id : '';
        if (p) button.title = `${p.title} · ${p.sourcePath}`;
        button.addEventListener('click', () => {
          plan = p;
          choice = p ? p.id : null;
          actions.setErr(els.error, '');
          paint();
        });
        return button;
      }));
    }

    // The plan of the source is saved: this dialog sends it no more, as that would make a second plan.
    function showSaved(link, text) {
      saved = true;
      if (!link) {
        actions.setErr(els.error, NO_ADDRESS);
        return;
      }
      els.result.replaceChildren(h('p', 'modal-note', text), window.DASH_TERM_CHAT_PLAN.buildPlanCard(document, link));
    }

    // Reads the preview of the source, for repo or else the session's own project. why: an error to show above it.
    async function load(repo, why = '') {
      const mine = (seq += 1);
      const from = source;
      found = null;
      plan = null;
      loading = true;
      actions.setErr(els.error, why);
      paint();
      try {
        const sent = earlier && await earlier.done; // the preview then has the plan that it saved
        if (!isCurrent(mine)) return;
        const got = from.path ? await post({ path: from.path, preview: true, ...(repo ? { repo } : {}) }) : await from.read();
        if (!isCurrent(mine)) return;
        found = got;
        if (!titleEdited) title = got.title;
        fillRepos();
        fillMockups();
        if (canSync) fillTargets();
        if (found.warning) actions.setErr(els.error, found.warning);
        if (sent && sent.saved && earlier.source === sourceKey(found)) showSaved(sent.link, 'You sent this spec before. Its plan is saved. Open it here.');
      } catch (err) {
        if (!isCurrent(mine)) return;
        actions.setErr(els.error, `${why ? `${why} ` : ''}Could not read the spec: ${message(err)}`);
      }
      loading = false;
      paint();
    }

    // For a dialog that opens for the session sid.
    function reset(sid) {
      sessionId = sid;
      earlier = sending.get(sid);
      clear();
    }

    function clear() {
      seq += 1;
      source = null;
      found = null;
      plan = null;
      choice = undefined;
      title = '';
      titleEdited = false;
      mockup = undefined;
      loading = false;
      submitting = false;
      saved = false;
      els.repo.replaceChildren();
      els.mockups.replaceChildren();
      if (canSync) els.target.replaceChildren();
      els.result.replaceChildren();
      actions.setErr(els.error, '');
      paint();
    }

    function setSource(next) {
      clear();
      source = next;
      load();
    }

    function problem() {
      const session = state.sessions.find((s) => s.id === sessionId);
      if (!session || session.dead) return PLAN_SESSION_GONE;
      if (!els.repo.value) return 'Choose a project.';
      const length = [...title.trim()].length;
      if (!plan && (length < 1 || length > TITLE_MAX)) return `Enter a title of 1 to ${TITLE_MAX} characters.`;
      return '';
    }

    async function submit() {
      if (!found || loading || submitting || saved || !state.unlocked) return;
      const wrong = problem();
      actions.setErr(els.error, wrong);
      if (wrong) return;
      const mine = (seq += 1);
      const sid = sessionId;
      submitting = true;
      paint();
      // The absolute path and the text of the preview: the session can change its folder or the file before the submission.
      const spec = source.path ? { path: found.spec.path, specSha256: found.spec.sha256 } : { markdown: found.markdown };
      const run = post(buildPlanBody({ repo: els.repo.value, spec, plan, title: title.trim(), mockup }))
        .then((res) => window.CT_TERM.planLink(res && res.url));
      sending.set(sid, { source: sourceKey(found), done: run.then((link) => ({ saved: true, link }), () => ({ saved: false })) });
      try {
        const link = await run;
        if (!isCurrent(mine)) {
          const text = link ? `Plan ${link.plan} in ${link.repo} is saved. Open it from the Plan page.` : NO_ADDRESS;
          if (state.unlocked && !state.unloading) actions.showNotice(text, sid, true);
          return;
        }
        submitting = false;
        const tab = link && window.open(link.href, '_blank');
        if (tab) {
          tab.opener = null;
          actions.setModalState(modal, false);
          return;
        }
        showSaved(link, 'The plan is saved, but the browser blocked its tab. Open it here.');
      } catch (err) {
        if (!isCurrent(mine)) {
          if (state.unlocked && !state.unloading) actions.showNotice(`Send to Plan: ${message(err)}`, sid, true);
          return;
        }
        submitting = false;
        if (err.status === 409 && source.path) { // the file or the plan is not as the preview showed it
          load(els.repo.value, message(err));
          return;
        }
        actions.setErr(els.error, message(err));
      } finally {
        sending.delete(sid);
      }
      paint();
    }

    els.title.addEventListener('input', () => { title = els.title.value; titleEdited = true; });
    // Another project has other plans to sync to; a form with no sync has nothing to read again.
    els.repo.addEventListener('change', () => { if (canSync && els.repo.value) load(els.repo.value); });

    return { paint, reset, setSource, submit, isSubmitting: () => submitting };
  }

  function createTermHandoff(deps) {
    const { els, state, actions, agentStateOf } = deps;
    let dest = 'cli';
    let openSeq = 0;
    let packet = null; // the context packet of the latest handoff preview
    let sourcesAsked = false;
    let roleAskedAt = 0;
    let sourceId = null;
    let modalSeq = 0;
    let loading = false;
    let submitting = false;
    let briefDirty = false;
    let blockedMsg = '';

    function sessionOf(id) {
      return state.sessions.find((s) => s.id === id) || null;
    }

    function currentTargetCli() {
      return (els.handoffCli && els.handoffCli.value) || 'codex';
    }

    function currentTargetLane() {
      return (els.handoffLane && els.handoffLane.value) || 'lane-fast';
    }

    function isAdmin() {
      return Boolean(state.me && state.me.role === 'admin');
    }

    // Reads the user's role once, and again later when that failed, then draws what depends on it.
    async function askRole() {
      if (state.me || state.meLoading || state.unauth || typeof actions.loadMe !== 'function') return;
      if (Date.now() - roleAskedAt < ROLE_RETRY_MS) return;
      roleAskedAt = Date.now();
      await actions.loadMe();
      if (!state.unlocked || state.unloading) return;
      syncDest();
      actions.syncChats();
    }

    // Whether Chat shows the → Plan buttons of entry: an admin, and a session that still runs.
    function canPlan(entry) {
      askRole();
      const session = sessionOf(entry.id);
      return isAdmin() && Boolean(session) && !session.dead && entry.status !== 'ended' && entry.status !== 'exited';
    }

    const sending = new Map();
    const sendForm = createPlanForm({
      sending,
      els: els.planSend,
      state,
      actions,
      modal: els.modalPlanSend,
      isShown: () => true,
      canSync: true,
      mockupLabel: 'Attach auto-detected mockup',
      onChange: ({ found, loading: reading }) => {
        if (found) {
          els.planSendFile.textContent = found.spec.name;
          const lines = found.spec.lines;
          els.planSendFacts.textContent = `${window.DASH_TERM_CHAT_RUN.formatBytes(found.spec.bytes)} · ${lines} line${lines === 1 ? '' : 's'}`;
        } else {
          els.planSendFacts.textContent = reading ? 'Reading…' : '';
        }
      },
    });
    const planForm = createPlanForm({
      sending,
      els: els.handoffPlan,
      state,
      actions,
      modal: els.modalHandoff,
      isShown: () => dest === 'plan',
      canSync: false,
      mockupLabel: 'Attach sibling HTML mockup',
      onChange: ({ found, submitting: sending }) => {
        const option = els.handoffPlanSource.selectedOptions[0];
        if (found && found.spec && option) option.textContent = `${option.value.slice('file:'.length)} (${window.DASH_TERM_CHAT_RUN.formatBytes(found.spec.bytes)})`;
        els.handoffPlanSource.disabled = sending || !els.handoffPlanSource.options.length;
        syncSourceText();
        syncDest();
      },
    });

    // The closed select cuts a long option, so its text is drawn in an element that wraps.
    function syncSourceText() {
      const option = els.handoffPlanSource.selectedOptions[0];
      els.handoffPlanSourceText.textContent = option ? option.textContent : '';
    }

    function openPlanSend(sid, path, opener) {
      if (!state.unlocked) return;
      sendForm.reset(sid);
      els.planSendFile.textContent = window.DASH_TERM_CHAT_RUN.baseName(path);
      actions.setModalState(els.modalPlanSend, true, els.planSendClose, opener);
      sendForm.setSource({ path });
    }

    function syncDest() {
      const plan = dest === 'plan';
      for (const [button, on] of [[els.handoffDestCli, !plan], [els.handoffDestPlan, plan]]) {
        button.classList.toggle('active', on);
        button.setAttribute('aria-pressed', String(on));
        button.disabled = submitting || planForm.isSubmitting();
      }
      if (!isAdmin()) els.handoffDestPlan.disabled = true;
      els.handoffDestNote.hidden = isAdmin();
      els.handoffDestNote.textContent = state.me ? 'Only an admin can send a spec to the Plan page.'
        : (state.meError ? `Plan page is off: ${state.meError}` : 'Reading your account permissions…');
      els.handoffCliPanel.hidden = plan;
      els.handoffPlanPanel.hidden = !plan;
      els.handoffRefresh.hidden = plan;
      els.handoffPlanFoot.hidden = !plan;
      els.handoffPlanFoot.textContent = packet
        ? [packet.repo, packet.gitSha && `SHA ${String(packet.gitSha).slice(0, 9)}`].filter(Boolean).join(' · ') : '';
    }

    function setDest(next) {
      dest = next;
      syncTargetLabels();
      if (dest === 'plan' && !sourcesAsked) loadSources();
    }

    // The session's own brief as a spec: the text that a handoff to another CLI starts from.
    async function readBrief(sid) {
      const body = buildHandoffBody({ targetCli: currentTargetCli(), targetLane: currentTargetLane(), preview: true });
      const res = await actions.postJson(`/api/terms/${encodeURIComponent(sid)}/handoff`, body);
      if (!res || !res.packet || typeof res.brief !== 'string' || !res.brief.trim()) throw new Error('The Board returned no session brief.');
      const repos = [...new Set(state.targets.map((t) => t.repo))].sort();
      const task = String(res.packet.originalTask || '').trim().split('\n')[0].replace(/\s+/g, ' ');
      return {
        markdown: res.brief,
        title: [...task].slice(0, TITLE_MAX).join('').trim(),
        repo: repos.includes(res.packet.repo) ? res.packet.repo : null,
        repos,
        siblingMockups: [],
        warning: Array.isArray(res.packet.changedFiles) ? '' : (res.warnings || []).join(' '),
      };
    }

    // Fills Spec source: first from the newest messages of the transcript and those that Chat has loaded, so that the user
    // can go on, then from each older page of the transcript.
    async function loadSources() {
      const mine = openSeq;
      const sid = sourceId;
      const isOpen = () => mine === openSeq && state.openModal === els.modalHandoff && state.unlocked && !state.unloading;
      const read = async (query) => {
        const page = await actions.fetchJson(`/api/terms/${encodeURIComponent(sid)}/chat?${query}`);
        if (!page || !Array.isArray(page.events)) throw new Error('the Board returned no messages');
        return page;
      };
      const failed = (err) => actions.setErr(els.handoffPlanRead,
        `Could not read all Chat messages, so a Markdown file can be missing here: ${(err && err.message) || 'the read failed'}`);
      sourcesAsked = true;
      actions.setErr(els.handoffPlanRead, '');
      els.handoffPlanSource.replaceChildren(h('option', '', 'Reading Chat messages…'));
      syncSourceText();
      let page = { events: [] };
      let fault = null;
      try {
        page = await read('tail=1');
      } catch (err) {
        fault = err;
      }
      if (!isOpen()) return;
      els.handoffPlanSource.replaceChildren();
      syncSourceText();
      if (!sessionOf(sid)) {
        actions.setErr(els.handoffPlanRead, PLAN_SESSION_GONE);
        return;
      }
      if (fault) failed(fault);
      const brief = h('option', '', 'Extracted session summary brief');
      brief.value = BRIEF;
      const more = h('option', '', 'Reading older messages…');
      more.disabled = true;
      els.handoffPlanSource.append(brief);
      const listed = new Set();
      const list = (events) => {
        for (const path of specPaths(events, sessionOf(sid))) {
          if (listed.has(path)) continue;
          listed.add(path);
          const option = h('option', '', path);
          option.value = `file:${path}`;
          brief.before(option);
        }
      };
      list([...(state.tabs.get(sid)?.chat?.events || []), ...page.events]);
      els.handoffPlanSource.value = els.handoffPlanSource.options[0].value;
      chooseSource();
      if (!page.hasMore) return;
      els.handoffPlanSource.append(more);
      try {
        while (page.hasMore) {
          page = await read(`before=${encodeURIComponent(page.beforeCursor)}`);
          if (!isOpen() || !sessionOf(sid)) return;
          if (page.reset) throw new Error('the session has a new transcript');
          list(page.events);
        }
      } catch (err) {
        if (isOpen()) failed(err);
      } finally {
        more.remove();
      }
    }

    function chooseSource() {
      const sid = sourceId;
      const value = els.handoffPlanSource.value;
      planForm.setSource(value === BRIEF ? { read: () => readBrief(sid) } : { path: value.slice('file:'.length) });
    }

    function syncTargetLabels() {
      syncDest();
      const cli = currentTargetCli();
      const label = CLI_LABELS[cli] || cli;
      if (els.handoffChip) {
        els.handoffChip.textContent = dest === 'plan' ? 'Target: Plan page' : `Target: ${label}`;
        els.handoffChip.className = dest === 'plan' ? 'chip chip-info' : `chip chip-cli-${cli}`;
      }
      if (dest === 'plan') {
        planForm.paint();
      } else if (els.handoffSubmit) {
        els.handoffSubmit.textContent = submitting ? 'Opening…' : `Open in ${label}`;
        els.handoffSubmit.disabled = Boolean(loading || submitting || blockedMsg);
      }
      if (els.handoffBlocked) {
        els.handoffBlocked.textContent = blockedMsg;
        els.handoffBlocked.hidden = !blockedMsg;
      }
      if (els.handoffRefresh) els.handoffRefresh.disabled = Boolean(loading || submitting || !sourceId);
    }

    function showWarnings(list) {
      if (!els.handoffWarnings) return;
      const clean = Array.isArray(list) ? list.filter((w) => typeof w === 'string' && w.trim()) : [];
      if (!clean.length) {
        els.handoffWarnings.hidden = true;
        els.handoffWarnings.textContent = '';
        return;
      }
      els.handoffWarnings.textContent = clean.join(' ');
      els.handoffWarnings.hidden = false;
    }

    function showMeta(got) {
      packet = got || null;
      if (!els.handoffMeta) return;
      if (!packet) {
        els.handoffMeta.textContent = '';
        return;
      }
      const parts = [];
      if (packet.repo) parts.push(`Project: ${packet.repo}`);
      if (packet.gitSha) parts.push(`SHA: ${String(packet.gitSha).slice(0, 12)}`);
      const changed = Array.isArray(packet.changedFiles) ? packet.changedFiles.length : null; // null: the Board could not read them
      parts.push(changed === null ? 'changed files not read' : `${changed} changed file${changed === 1 ? '' : 's'}`);
      els.handoffMeta.textContent = parts.join(' · ');
    }

    function isModalAlive(seq) {
      return seq === modalSeq && state.openModal === els.modalHandoff && state.unlocked && !state.unloading;
    }

    async function loadPreview(preserveBrief) {
      if (!sourceId || !state.unlocked) return;
      const seq = (modalSeq += 1);
      loading = true;
      actions.setErr(els.handoffError, '');
      syncTargetLabels();
      const body = buildHandoffBody({
        targetCli: currentTargetCli(),
        targetLane: currentTargetLane(),
        preview: true,
      });
      try {
        const res = await actions.postJson(`/api/terms/${encodeURIComponent(sourceId)}/handoff`, body);
        if (!isModalAlive(seq)) return;
        showMeta(res && res.packet);
        showWarnings(res && res.warnings);
        if ((!preserveBrief || !briefDirty) && els.handoffBrief) {
          els.handoffBrief.value = (res && typeof res.brief === 'string') ? res.brief : '';
          briefDirty = false;
        }
        blockedMsg = handoffBlockedReason(sessionOf(sourceId), agentStateOf(sourceId));
      } catch (err) {
        if (!isModalAlive(seq)) return;
        actions.setErr(els.handoffError, err && err.message ? err.message : 'Could not prepare handoff preview.');
      }
      loading = false;
      syncTargetLabels();
    }

    function open(sid, opener) {
      if (!state.unlocked || !els.modalHandoff) return;
      modalSeq += 1;
      openSeq += 1;
      const session = sessionOf(sid || state.activeId);
      sourceId = session ? session.id : null;
      dest = 'cli';
      sourcesAsked = false;
      els.handoffPlanSource.replaceChildren();
      planForm.reset(sourceId);
      askRole();
      briefDirty = false;
      loading = false;
      submitting = false;
      blockedMsg = handoffBlockedReason(session, sourceId ? agentStateOf(sourceId) : null);
      if (els.handoffCli) els.handoffCli.value = defaultTargetCli(session && session.cli);
      if (els.handoffLane) els.handoffLane.value = defaultTargetLane(session);
      if (els.handoffBrief) els.handoffBrief.value = '';
      showMeta(null);
      showWarnings([]);
      actions.setErr(els.handoffError, '');
      actions.setModalState(els.modalHandoff, true, els.handoffCli, opener);
      syncTargetLabels();
      if (session && !session.dead) loadPreview(false);
    }

    async function handleSubmit(ev) {
      ev.preventDefault();
      if (dest === 'plan') {
        planForm.submit();
        return;
      }
      if (!sourceId || loading || submitting || blockedMsg || !state.unlocked) return;
      const session = sessionOf(sourceId);
      const liveBlock = handoffBlockedReason(session, agentStateOf(sourceId));
      if (liveBlock) {
        blockedMsg = liveBlock;
        syncTargetLabels();
        return;
      }
      const seq = (modalSeq += 1);
      submitting = true;
      actions.setErr(els.handoffError, '');
      syncTargetLabels();
      const body = buildHandoffBody({
        targetCli: currentTargetCli(),
        targetLane: currentTargetLane(),
        preview: false,
        brief: els.handoffBrief ? els.handoffBrief.value : '',
      });
      try {
        const res = await actions.postJson(`/api/terms/${encodeURIComponent(sourceId)}/handoff`, body);
        if (!isModalAlive(seq)) return;
        submitting = false;
        const created = res && res.session;
        if (!created || !created.id) {
          actions.setErr(els.handoffError, 'Server returned no target session.');
          syncTargetLabels();
          return;
        }
        if (!state.sessions.some((s) => s.id === created.id)) state.sessions.push(created);
        actions.setModalState(els.modalHandoff, false);
        await actions.activateSession(created.id);
        if (seq !== modalSeq || !state.unlocked || state.unloading) return;
        if (res.sourceClosed) {
          await actions.loadTerms();
          if (seq !== modalSeq || !state.unlocked || state.unloading) return;
        }
        if (res.staged === false || res.stageError) {
          actions.showNotice(
            res.stageError ? `Opened ${created.label || created.id}, but brief was not staged: ${res.stageError}` : 'Opened session, but brief was not staged.',
            created.id,
            true,
          );
        } else if (Array.isArray(res.warnings) && res.warnings.length) {
          actions.showNotice(res.warnings.join(' '), created.id);
        }
      } catch (err) {
        if (!isModalAlive(seq)) return;
        submitting = false;
        actions.setErr(els.handoffError, err && err.message ? err.message : 'Could not hand off session.');
        syncTargetLabels();
      }
    }

    function wire() {
      if (els.handoffClose) els.handoffClose.addEventListener('click', () => actions.setModalState(els.modalHandoff, false));
      if (els.handoffCancel) els.handoffCancel.addEventListener('click', () => actions.setModalState(els.modalHandoff, false));
      if (els.handoffCli) els.handoffCli.addEventListener('change', () => { syncTargetLabels(); loadPreview(true); });
      if (els.handoffLane) els.handoffLane.addEventListener('change', () => { syncTargetLabels(); loadPreview(true); });
      if (els.handoffBrief) els.handoffBrief.addEventListener('input', () => { briefDirty = true; });
      if (els.handoffRefresh) els.handoffRefresh.addEventListener('click', () => { briefDirty = false; loadPreview(false); });
      if (els.formHandoff) els.formHandoff.addEventListener('submit', handleSubmit);
      els.handoffDestCli.addEventListener('click', () => setDest('cli'));
      els.handoffDestPlan.addEventListener('click', () => setDest('plan'));
      els.handoffPlanSource.addEventListener('change', chooseSource);
      for (const button of [els.planSendClose, els.planSendCancel]) {
        button.addEventListener('click', () => actions.setModalState(els.modalPlanSend, false));
      }
      els.formPlanSend.addEventListener('submit', (ev) => { ev.preventDefault(); sendForm.submit(); });
    }

    wire();

    return { open, openPlanSend, canPlan, syncTargetLabels };
  }

  window.DASH_TERM_HANDOFF = Object.freeze({
    CLI_LABELS,
    defaultTargetCli,
    defaultTargetLane,
    buildHandoffBody,
    handoffBlockedReason,
    agentStateOf: agentStateOfSession,
    collectHandoffEls,
    createTermHandoff,
  });
})();
