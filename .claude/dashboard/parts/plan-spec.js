// SPDX-License-Identifier: Apache-2.0
// The spec of a saved plan: the Source spec card, Sync from file, the Update spec dialog, and the next steps of a plan
// made from a spec that has had no run. It loads before plan-page.js (panels/index.js DASH_PARTS).
(() => {
  'use strict';
  // PLAN_SPEC_START of dashboard_server_plans.py: the first message of a plan made from a spec. Steering notes follow it.
  const START = 'Plan from the attached spec. Ask only about the choices that it leaves open.';
  const firstMessage = (notes) => [START, notes.trim()].filter(Boolean).join('\n\n');
  const notesMax = () => window.CT_SHELL.PLAN_MESSAGE_MAX - START.length - 2;
  const FILE_TYPES = ['.md', '.markdown', '.txt'];
  const fill = (ctx, el, text) => ctx.text.fill(el, text, '', new Set(), 'why');
  // What the page keeps for the spec of plan id. open: null until the reader folds or opens the preview.
  const stateOf = (dr, id) => ((dr.spec ??= {})[id] ??= { open: null, read: null, save: false, steer: '' });
  function seeded(plan) {
    if (!plan?.spec || plan.state !== 'seeded') return false;
    const { list, bad } = window.PLAN_DEC.decisionsOf(plan);
    return !list.length && !bad;
  }
  const isOpen = (st, plan) => st.open ?? seeded(plan);
  // Which saved work no longer matches the plan (draft, review), and which of it a change of the spec made stale
  // (specDraft from batchStale, specReview from the reason prvstale() gives a round: conveyor/lib/planspec.sh).
  function staleOf(plan) {
    if (plan.frozen || plan.filing) return {};
    const R = window.PLAN_REVIEW, { round } = R.roundOf(plan);
    const draft = plan.batch != null && plan.batchFresh !== true;
    const review = Boolean(round?.state === 'done' && R.staleOf(round, false, plan.saved));
    return { draft, review, specDraft: draft && plan.batchStale === true, specReview: review && round.staleWhy.startsWith('the spec ') };
  }
  // What a new spec makes stale that is current now, in words; '' when nothing.
  function warning(plan) {
    const now = staleOf(plan), { round } = window.PLAN_REVIEW.roundOf(plan), out = [];
    if (plan.batch != null && !now.draft) out.push('the saved draft outdated');
    if (round?.state === 'done' && !now.review) out.push('the review stale');
    return out.length ? `A new spec makes ${out.join(' and ')}. Re-draft before you file.` : '';
  }
  // Read the spec when it is not the one read or asked for last. Show preview, Download, Sync and Replace read it always:
  // another tab can change it before this page's next list. A read that another one replaced changes nothing.
  // last: with again, the read whose text an open preview keeps until this one ends, so the reader's place stays.
  function load(api, st, again = false) {
    const { plan, repo } = api, sha = plan.spec.sha256;
    if (!again && st.read && (st.read.asked === sha || st.read.sha === sha)) return;
    const last = again && st.read ? (st.read.markdown === null ? st.read.last : st.read) : null;
    const read = st.read = { asked: sha, sha: '', name: '', markdown: null, error: '', node: null, last };
    window.PLAN_STATE.get(`api/plans/${encodeURIComponent(plan.id)}/spec?repo=${encodeURIComponent(repo)}`, async (res) => {
      if (!res.ok) throw new Error(String(await res.text()).trim() || `The server answered ${res.status}.`);
      const got = await res.json();
      if (['markdown', 'sha256', 'name'].some((k) => typeof got?.[k] !== 'string')) throw new Error('The server gave no spec.');
      Object.assign(read, { sha: got.sha256, name: got.name, markdown: got.markdown, last: null });
    }).catch((e) => { read.error = `Could not read the spec. ${e.message || e}`; }).then(() => {
      if (st.read !== read) return;
      if (st.save && !read.error) saveFile(api, st);
      api.paint();
    });
  }
  function saveFile({ h }, st) {
    st.save = false;
    window.PLAN_FILE.downloadMarkdown(h, st.read.markdown, st.read.name);
  }
  function download(api, st) {
    st.save = true;
    load(api, st, true);
    api.paint();
  }
  const hasType = (file, types) => types.some((x) => file.name.toLowerCase().endsWith(x));
  // The text of a picked or dropped file of types. Rejects with why the host would refuse it.
  async function readText(file, types) {
    if (!hasType(file, types)) throw new Error(`${file.name} is not a ${types.join(', ')} file.`);
    const bytes = await file.arrayBuffer();
    let text;
    try {
      text = new window.TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
    } catch {
      throw new Error(`${file.name} is not UTF-8 text.`);
    }
    if (text.includes('\0')) throw new Error(`${file.name} has a NUL byte, so it is not a text file.`);
    if (!text.trim()) throw new Error(`${file.name} is empty.`);
    return text;
  }
  // A picked or dropped spec file: {name, bytes, markdown}.
  // most: the server's limit in bytes (specBytes of parts/plan-state.js). With no limit the callers read no file.
  async function readFile(file, most) {
    if (hasType(file, FILE_TYPES) && file.size > most) {
      throw new Error(`${file.name} has ${file.size.toLocaleString('en-US')} bytes. A spec can have up to ${most.toLocaleString('en-US')}.`);
    }
    return { name: file.name, bytes: file.size, markdown: await readText(file, FILE_TYPES) };
  }
  // Send act (spec or spec-sync), then read the plans again. dialog: the Update dialog's state, which stays open on a failure.
  async function change(api, act, fields, btn, dialog) {
    const { ctx, dr, plan, repo } = api;
    if (dr.busy) return;
    const fb = window.PLAN_ACTIONS.startFb(repo, plan.id, act, btn, { allowNoBtn: true, onDraw: api.redrawFb });
    const tell = (word, tone, text) => { if (dr.open === plan.id) dr.note = { word, tone, text }; };
    Object.assign(dr, { busy: true, note: null });
    if (dialog) Object.assign(dialog, { saving: true, error: '' });
    api.paint();
    let got = null, why = '', lost = false;
    try {
      got = JSON.parse(await (await window.PLAN_ACTIONS.postPlan(ctx, repo, plan, act, fields)).text());
      if (typeof got?.message !== 'string' || typeof got.changed !== 'boolean') throw new Error('The reply did not say whether the spec changed.');
    } catch (e) {
      lost = window.PLAN_LIST.isLostReply(e);
      why = `${lost ? 'Check the plan before you retry. ' : ''}${e.message || e}`;
    }
    const st = stateOf(dr, plan.id);
    if (!why && isOpen(st, plan)) load(api, st, true);  // unchanged text too: an open preview can show an old error
    await api.reread(repo);
    dr.busy = false;
    if (dialog) dialog.saving = false;
    if (!why) {
      if (dialog && dr.specDialog === dialog) dr.specDialog = null;
      tell(got.changed ? 'updated' : 'unchanged', 'ok', got.message);
      fb?.ok({ doneText: got.changed ? undefined : 'Unchanged', detail: got.message });
    } else {
      if (!dialog) tell(lost ? 'unknown' : 'refused', 'bad', why);
      else if (!fb) dialog.error = why;
      if (lost) fb?.lost({ msg: why });
      else fb?.fail({ reason: why });
    }
    api.paint();
    if (dialog) ctx.focusQuiet(document.getElementById(why ? 'plan-cancel' : 'plan-spec-update'));
  }
  const fbKey = (api) => `plan:${api.repo}:${api.plan.id}:spec`;
  function closeDialog(api) {
    window.ACT_FEEDBACK?.clear?.(fbKey(api));
    api.dr.specDialog = null;
    api.paint();
    api.ctx.focusQuiet(document.getElementById('plan-spec-update'));
  }
  async function pick(api, state, files) {
    if (state.saving || api.off || !files.length) return;
    const turn = state.turn += 1;
    window.ACT_FEEDBACK?.clear?.(fbKey(api));
    Object.assign(state, { file: null, reading: files[0].name, error: '' });  // no older file can go while this one reads
    api.paint();
    let got, error = '';
    try {
      if (files.length > 1) throw new Error('Choose one spec file.');
      got = await readFile(files[0], api.read.specBytes);
    } catch (e) {
      error = e.message || String(e);
    }
    if (state.turn !== turn) return;  // another file was picked since
    Object.assign(state, { file: got || null, reading: '', error });
    api.paint();
  }
  function dialogEl(h, ctx, api, state) {
    const { button, plan, repo } = api, off = Boolean(state.saving || api.off), moved = state.rev !== plan.planRev;
    const { file } = state, most = api.read.specBytes;  // Replace sends the file this draw shows
    const dialog = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot'), heading = h('h2', null, 'Update spec');
    dialog.id = 'plan-spec-dialog';
    heading.id = 'plan-spec-heading';
    dialog.setAttribute('aria-labelledby', heading.id);
    const close = () => { if (!state.saving) closeDialog(api); };
    window.PLAN_ACTIONS.bindDismiss(dialog, close);
    window.PLAN_START.bindDrop(dialog, (files) => pick(api, state, files));
    head.append(heading, button(h, 'Close', 'btn btn-quiet', 'plan-close', Boolean(state.saving), close));
    dialog.append(head, ctx.text.fill(h('small'), `${repo} · ${window.PLAN_ACTIONS.titleOf(plan)}`, '', new Set(), 'title'));
    const warn = warning(plan);
    if (warn) dialog.append(h('div', 'plan-bar plan-spec-warn', warn));
    const drop = h('div', 'plan-spec-drop'), input = h('input');
    input.type = 'file';
    input.id = 'plan-spec-file';
    input.accept = FILE_TYPES.join();
    input.hidden = true;
    input.addEventListener('change', () => pick(api, state, input.files));
    drop.append(input, button(h, 'Choose .md spec file', 'btn btn-xs', 'plan-spec-choose', off, () => input.click()),
      most === null ? fill(ctx, h('span', 'board-from'), api.read.specWhy)
        : h('span', 'board-from', `Or drop a Markdown file here, up to ${most.toLocaleString('en-US')} bytes.`));
    dialog.append(drop);
    if (file) {
      const row = h('div', 'plan-bar-row plan-spec-picked');
      row.append(nameChip(ctx, file.name), h('span', 'board-from', window.BELT_RULES.diffBytes(file.bytes, 1)));
      dialog.append(row);
    } else if (state.reading) {
      const wait = ctx.text.fill(h('p', 'board-from'), `Reading ${state.reading}…`, '', new Set(), 'title');
      wait.setAttribute('role', 'status');
      dialog.append(wait);
    }
    if (plan.spec.sourcePath) {
      dialog.append(h('p', 'board-from', 'A file you pick here has no source path, so Sync from file goes away when the spec changes.'));
    }
    const error = h('div');
    error.setAttribute('role', 'alert');
    const why = moved && !state.saving ? 'This plan changed. Cancel and update the latest version.' : state.error;
    if (why) fill(ctx, error, why);
    const actions = h('div', 'plan-name-actions');
    const replace = button(h, 'Replace spec', 'btn btn-primary', 'plan-spec-replace', off || moved || !file, () => change(api, 'spec',
      { rev: state.rev, spec: { name: file.name, markdown: file.markdown } }, replace, state));
    replace.dataset.focus = fbKey(api);
    actions.append(button(h, 'Cancel', 'btn', 'plan-cancel', Boolean(state.saving), close), replace);
    dialog.append(error, actions);
    return dialog;
  }
  function nameChip(ctx, name) {
    const chip = ctx.chip('', 'info');
    chip.classList.add('plan-spec-name');
    ctx.text.fill(chip.lastElementChild, name, '', new Set(), 'title');
    return chip;
  }
  // Why the spec cannot change now, else ''.
  function offWhy({ plan, dr, read, busy }) {
    if (plan.frozen || plan.filing) return 'Filing has started.';
    if (read.readOnly) return 'Read only. An admin can change plans.';
    if (read.failed) return 'The Board could not read the plans.';
    if (read.specWhy) return read.specWhy;  // the server refuses each change of a spec while it cannot read its limit
    if (dr.busy || plan.live) return 'Wait for the current action.';
    return busy ? 'The project is no longer on this Board.' : '';
  }
  function headEl(h, ctx, api, st, open, stale) {
    const { button, plan, dr } = api, { spec } = plan, head = h('div', 'plan-spec-head');
    const info = h('div', 'plan-bar-row'), acts = h('div', 'plan-bar-row'), title = h('h2', null, 'Source spec');
    title.id = 'plan-spec-title';
    const meta = h('span', 'board-from', `${window.BELT_RULES.diffBytes(spec.bytes, 1)} · sha ${spec.sha256.slice(0, 8)}`);
    meta.title = spec.sha256;
    info.append(title, nameChip(ctx, spec.name), meta);
    const mockup = window.PLAN_FILE.versionsOf(plan).list.at(-1);
    if (mockup) info.append(ctx.chip(`Mockup ${mockup.name} attached`, 'ok'));
    if (stale.draft) info.append(ctx.chip('Draft outdated', 'warn'));
    if (stale.review) info.append(ctx.chip('Review stale', 'warn'));
    const preview = button(h, open ? 'Hide preview' : 'Show preview', 'btn btn-xs', 'plan-spec-preview', false, () => {
      st.open = !open;
      if (st.open) st.read = null;
      api.paint();
    });
    preview.setAttribute('aria-expanded', String(open));
    preview.setAttribute('aria-controls', 'plan-spec-body');
    acts.append(preview, button(h, 'Download .md', 'btn btn-xs', 'plan-spec-download', false, () => download(api, st)));
    if (spec.sourcePath) {
      const sync = button(h, 'Sync from file', 'btn btn-xs', 'plan-spec-sync', Boolean(api.off), () => change(api, 'spec-sync', {}, sync));
      sync.title = api.off || `Read ${spec.sourcePath} again`;
      acts.append(sync);
    }
    const update = button(h, 'Update spec (.md)', 'btn btn-xs', 'plan-spec-update', Boolean(api.off), () => {
      dr.specDialog = { id: plan.id, rev: plan.planRev, file: null, reading: '', turn: 0, error: '', saving: false };
      api.paint();
      ctx.focusQuiet(document.getElementById('plan-spec-choose'));
    });
    if (api.off) update.title = api.off;
    acts.append(update);
    head.append(info, acts);
    if (api.off && api.off === api.read.specWhy) {
      const line = h('div', 'plan-bar');
      line.dataset.tone = 'bad';
      line.setAttribute('role', 'alert');
      line.append(fill(ctx, h('span', 'plan-bar-what'), `You cannot change the spec now. ${api.off}`));
      head.append(line);
    }
    return head;
  }
  function bodyEl(h, ctx, api, st, open) {
    const { read } = st, body = h('div', 'plan-spec-body'), shown = open && read.last && !read.error ? read.last : read;
    body.id = 'plan-spec-body';
    body.dataset.scroll = `${api.plan.id}:${shown.sha}`;  // another text starts at its top
    body.setAttribute('aria-busy', String(!read.error && read.markdown === null));
    if (read.error) {
      const box = h('div', 'plan-bar');
      box.dataset.tone = 'bad';
      box.setAttribute('role', 'alert');
      box.append(fill(ctx, h('span', 'plan-bar-what'), read.error),
        api.button(h, 'Retry', 'btn btn-xs', 'plan-spec-retry', false, () => { load(api, st, true); api.paint(); }));
      body.append(box);
    } else if (shown.markdown === null) {
      const wait = h('p', 'board-from', 'Reading the spec…');
      wait.setAttribute('role', 'status');
      body.append(wait);
    } else {
      body.tabIndex = 0;
      body.setAttribute('role', 'region');
      body.setAttribute('aria-label', 'Source spec preview');
      body.append(shown.node ??= window.PLAN_MD.el(h, shown.markdown, null, false, true));  // the host limits its size
    }
    return body;
  }
  function bannerEl(h, api, stale) {
    const { plan } = api, bar = h('div', 'plan-bar plan-spec-banner'), text = h('span', 'plan-bar-what');
    const states = [stale.specDraft && 'Draft outdated', stale.specReview && 'Review stale'].filter(Boolean);
    const since = [stale.specDraft && 'draft', stale.specReview && 'review'].filter(Boolean).join(' and ');
    bar.dataset.tone = 'warn';
    bar.setAttribute('role', 'status');
    text.append(h('strong', null, `Spec updated · ${states.join(' · ')}.`), ` The attached spec changed since the last ${since}. `,
      stale.draft ? 'Re-draft to use the new spec before you file.' : 'You can review the draft again.');
    bar.append(text);
    if (stale.draft) {
      const { why } = window.PLAN_REVIEW.draftAction(plan, api.busy, 0, plan.filing);
      const btn = api.button(h, 'Re-draft plan & issues', 'btn btn-primary btn-xs', 'plan-spec-redraft', Boolean(why), () => api.draft(plan));
      btn.dataset.focus = `plan:${api.repo}:${plan.id}:draft:spec`;
      if (why) btn.title = why;
      btn.append(' ', window.PLAN_START.costHintEl(h, api.ctx, plan, api.seat, 'draft'));
      bar.append(btn);
    }
    return bar;
  }
  function seededEl(h, ctx, { plan }) {
    const bar = h('div', 'plan-bar plan-spec-seeded'), name = ctx.text.fill(h('strong'), plan.spec.name, '', new Set(), 'title');
    bar.dataset.tone = 'ok';
    const line = h('span', 'plan-bar-what');
    line.append('Seeded from ', name, `. Plan spend: ${window.PLAN_ACTIONS.spendOf(ctx, plan)}. Choose how to continue below.`);
    bar.append(line);
    return bar;
  }
  // The parts of the workspace above its stage for a plan with a spec: a banner, the card and the open dialog.
  function view(h, ctx, given) {
    const { plan, dr } = given;
    if (!plan.spec) return [];
    const api = { ...given, h, ctx, off: offWhy(given) }, st = stateOf(dr, plan.id), stale = staleOf(plan), open = isOpen(st, plan);
    if (open) load(api, st);
    const card = h('section', 'plan-spec');
    card.setAttribute('aria-labelledby', 'plan-spec-title');
    card.append(headEl(h, ctx, api, st, open, stale));
    if (open || (st.save && st.read)) card.append(bodyEl(h, ctx, api, st, open));
    const out = [card];
    if (stale.specDraft || stale.specReview) out.unshift(bannerEl(h, api, stale));
    else if (seeded(plan)) out.unshift(seededEl(h, ctx, api));
    if (dr.specDialog?.id === plan.id) out.push(dialogEl(h, ctx, api, dr.specDialog));
    return out;
  }
  function choice(h, api, { title, text, opens, label, id, cls, off, kind, run }) {
    const card = h('article', 'plan-spec-choice'), foot = h('div', 'plan-start-foot');
    const btn = api.button(h, label, `btn btn-xs ${cls}`, id, Boolean(off), run);
    btn.dataset.focus = `plan:${api.repo}:${api.plan.id}:${id}`;
    if (off) btn.title = off;
    btn.append(' ', window.PLAN_START.costHintEl(h, api.ctx, api.plan, api.seat, kind));
    foot.append(h('span', 'board-from', opens), btn);
    card.append(h('h3', null, title), h('p', 'board-from', text), foot);
    return card;
  }
  // The next steps of a seeded plan (parts/plan-decisions.js el() shows them in place of the empty Decisions).
  function nextEl(h, ctx, given) {
    const api = { ...given, ctx }, { plan } = api, st = stateOf(api.dr, plan.id);
    const box = h('div', 'plan-spec-steps'), label = h('label', null, 'Steering notes (optional)'), notes = h('textarea', 'field');
    label.htmlFor = notes.id = 'plan-spec-steer';
    notes.rows = 2;
    notes.maxLength = notesMax();
    notes.placeholder = 'For example, focus on section 4.';
    notes.value = st.steer;
    notes.addEventListener('input', () => { st.steer = notes.value; });
    const cards = h('div', 'plan-spec-next');
    cards.append(choice(h, api, {
      title: 'Surface open decisions', opens: 'Opens 2. Decisions', label: 'Surface open decisions →', id: 'plan-spec-surface', cls: 'btn-primary',
      text: 'The planner reads your spec and the code, keeps the settled choices, and asks only about the open ones.',
      off: api.busy && 'You cannot start a run now.',
      run: () => api.turn(firstMessage(st.steer), 'Surface open decisions'),
    }), choice(h, api, {
      title: 'Skip to Draft & issues', opens: 'Opens 3. Draft & Review', label: 'Draft plan & issues →', id: 'plan-spec-draft', cls: 'btn-ok', kind: 'draft',
      text: `If the spec settles every choice, draft the plan and its ${window.DASH_TRACKER.words(api.repo).issues} now.`,
      off: window.PLAN_REVIEW.draftAction(plan, api.busy, 0, plan.filing).why,
      run: () => api.document(true, st.steer.trim()),
    }));
    box.append(label, notes, cards);
    return box;
  }
  // What a redraw of the page depends on here (plan-page.js workSnap()).
  function snap(dr, plan) {
    if (!plan?.spec) return null;
    const st = dr.spec?.[plan.id], d = dr.specDialog?.id === plan.id ? dr.specDialog : null, r = st?.read;
    return [st?.open ?? null, Boolean(st?.save), r ? [r.asked, r.sha, r.error, r.markdown !== null] : null,
      d ? [d.rev, d.turn, Boolean(d.file), d.reading, d.error, d.saving] : null];
  }
  window.PLAN_SPEC = { view, nextEl, seeded, snap, stateOf, FILE_TYPES, hasType, readText, readFile, nameChip, firstMessage, notesMax };
})();
