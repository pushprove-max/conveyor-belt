// SPDX-License-Identifier: Apache-2.0
// New plan uses the project's draft and the Planner menus shared with saved plans.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_START at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  function plannerEl(h, ctx, dr, seat, id, { role, view, select, paint }) {
    const box = h('div', 'inline-seat-bar');
    box.setAttribute('aria-label', 'Planner CLI, model, and effort');
    box.append(h('strong', 'plan-seat-name', 'Planner:'));
    const ro = CT().planRoster(role, seat);
    const move = (change) => {
      const next = CT().planSeatMove(role, seat, change);
      if (id) dr.reseat[id] = next;
      else dr.planner = next;
      dr.armed = null; dr.note = null; dr.startError = ''; paint();
    };
    const menu = (key, label, options, value) => {
      const opts = options.map((v) => [v, key === 'model' ? ctx.modelName(v, view.repo) : v]);
      if (!options.includes(value)) opts.unshift(['', 'Pick a ' + label]);
      const field = select(h, 'plan-planner-' + key, 'Planner ' + label, opts, value);
      field.disabled = !options.length;
      field.addEventListener('change', () => move({ [key]: field.value }));
      box.append(field);
      return field;
    };
    const bare = CT().bareModel(seat?.cli, seat?.model);
    const locked = CT().planEffortLock(seat, ro.efforts);
    menu('cli', 'CLI', ro.clis, seat?.cli);
    menu('model', 'model', ro.models, bare);
    const effortField = menu('effort', 'effort', ro.efforts, locked ? locked.effort : seat?.effort);
    if (locked) {
      effortField.disabled = true;
      effortField.title = locked.title;
    }
    if (!seat) return box;
    const price = formatPricePerMillion(view.d, seat);
    if (price) {
      const tag = h('span', 'board-from plan-seat-price', price);
      tag.title = 'Input / output price per 1M tokens';
      box.append(tag);
    }
    return box;
  }
  function pickIssue(api, record) {
    if (record === api.dr.record) return;
    api.dr.record = record;
    api.dr.brief = '';
    api.edited();
    api.paint();
  }
  function loadedIssueBox(h, api, selected, brief, count, fill) {
    const box = h('div', 'gh-loaded-box'), head = h('div', 'gh-head'), name = h('div', 'gh-name');
    const num = h('span', 'issue-pill', api.dr.targetRepo + api.dr.record), title = fill(h('strong'), selected.title);
    const body = window.PLAN_MD.el(h, typeof selected.body === 'string' ? selected.body : '');
    box.id = 'gh-loaded-box';
    num.id = 'gh-sel-num';
    title.id = 'gh-sel-title';
    body.id = 'gh-sel-body';
    name.append(num, title);
    head.append(name, api.button(h, 'Clear', 'btn btn-xs btn-quiet', 'btn-gh-clear', false, () => pickIssue(api, '')));
    box.append(head, body, briefLabel(h, brief, 'Refinement notes'), brief, count);
    return box;
  }
  function issuePane(h, ctx, api, selected, brief, count) {
    const { dr, button, loadIssues } = api, { rows = [], loading, error } = dr.issues || {};
    const pane = h('div', 'gh-panel'), row = h('div', 'gh-search-row'), search = h('input'), issueCount = h('p', 'board-from gh-count'), list = h('div', 'gh-list');
    pane.id = 'composer-issue-pane';
    if (!dr.targetRepo) {
      pane.append(h('p', 'board-from', 'Select a project to load its GitHub issues.'));
      return pane;
    }
    search.type = 'search';
    search.id = 'gh-search';
    search.placeholder = 'Filter open issues by number, title or label...';
    search.setAttribute('aria-label', 'Search GitHub issues');
    search.value = dr.issueQuery;
    row.append(search, button(h, 'Refresh issues', 'btn btn-sm', 'btn-gh-refresh', loading, loadIssues));
    issueCount.id = 'gh-count';
    list.id = 'gh-list';
    const fill = (el, text) => ctx.text.fill(el, text, '', new Set(), 'title');
    const draw = () => {
      list.replaceChildren();
      const matched = CT().planRecords(rows, dr.issueQuery);
      const ready = Boolean(dr.issues && Array.isArray(dr.issues.rows) && !loading && !error);
      issueCount.hidden = !ready;
      issueCount.textContent = ready ? CT().planIssueCount(matched.length, rows.length, Boolean(dr.issueQuery.trim())) : '';
      for (const issue of matched) {
        const id = `#${issue.number}`, active = issue === selected;
        const item = button(h, '', active ? 'gh-item selected' : 'gh-item', 'gh-' + issue.number, false, () => pickIssue(api, id));
        item.dataset.gh = issue.number;
        item.setAttribute('aria-pressed', String(active));
        const tags = h('div', 'gh-tags');
        tags.append(h('span', 'issue-pill', id));
        for (const label of Array.isArray(issue.labels) ? issue.labels : []) {
          if (typeof label?.name === 'string') tags.append(' ', fill(h('span', 'gh-label'), label.name));
        }
        item.append(tags, ' ', fill(h('strong'), issue.title));
        list.append(item);
      }
      if (!list.childElementCount) list.append(fill(h('p', 'board-from'), error ||
        (loading ? 'Loading issues…' : rows.length ? 'No matching issues.' : 'No open issues.')));
    };
    search.addEventListener('input', () => { dr.issueQuery = search.value; draw(); });
    draw();
    pane.append(row, issueCount, list);
    if (selected) pane.append(loadedIssueBox(h, api, selected, brief, count, fill));
    return pane;
  }
  function clipboardImages(data) {
    const image = (item) => item.type.startsWith('image/');
    const items = Array.from(data?.items || []).filter(image).map((item) => item.getAsFile()).filter(Boolean);
    return items.length ? items : Array.from(data?.files || []).filter(image);
  }
  function shotPicker(h, card, { dr, refresh, bindPaste }) {
    const shots = dr.shots;
    const picker = h('input');
    picker.type = 'file';
    picker.multiple = picker.hidden = true;
    picker.accept = 'image/png,image/jpeg,image/webp';
    function add(files) {
      if (dr.busy || !files.length) return;
      dr.shotError = '';
      for (const file of files) {
        // Match plan_image and PLAN_SHOT_COUNT in dashboard_server_plans.py before reading into memory.
        if (shots.length >= 8 || !picker.accept.split(',').includes(file.type) || file.size > (5 << 20) || !file.size) {
          dr.shotError = 'Image skipped. Attach up to 8 PNG, JPEG or WebP files of up to 5 MiB each.';
          continue;
        }
        const reader = new window.FileReader(), shot = { name: file.name || 'screenshot', src: '' };
        shots.push(shot);
        reader.onloadend = () => {
          if (dr.shots !== shots || !shots.includes(shot)) return;
          if (reader.result) shot.src = reader.result;
          else {
            shots.splice(shots.indexOf(shot), 1);
            dr.shotError = 'Could not read the image. Attach it again.';
          }
          refresh();
        };
        reader.readAsDataURL(file);
      }
      refresh();
    }
    picker.addEventListener('change', () => add(picker.files));
    bindPaste((e) => {
      if (!card.isConnected) return;
      const files = clipboardImages(e.clipboardData);
      if (!files.length) return;
      e.preventDefault();
      add(files);
    });
    bindDrop(card, add);
    return picker;
  }
  // Give the files dropped on box to add().
  function bindDrop(box, add) {
    box.addEventListener('dragover', (e) => {
      e.preventDefault();
      box.classList.add('drag-over');
    });
    box.addEventListener('dragleave', () => box.classList.remove('drag-over'));
    box.addEventListener('drop', (e) => {
      e.preventDefault();
      box.classList.remove('drag-over');
      add(e.dataTransfer?.files || []);
    });
  }
  function thumbnails(h, api, shots, removeShot) {
    const { button } = api;
    const thumbs = h('div', 'shot-thumbs');
    shots.forEach((shot, i) => {
      const tile = h('div', 'plan-thumb'), size = h('span'), meta = h('div', 'shot-thumb-meta');
      const img = h('img');
      img.alt = shot.name;
      img.onload = () => { size.textContent = img.naturalWidth + '×' + img.naturalHeight; };
      if (shot.src) img.src = shot.src;
      const zoom = button(h, '', 'shot-thumb', 'plan-zoom-' + i, !shot.src, () => {
        const body = h('div', 'sheet-body');
        body.append(img.cloneNode());
        // The workspace stays mounted when a list or image read replaces the composer.
        const opener = () => api.workspace.querySelector('#' + zoom.id);
        window.DASH_APP.use('needs-shots', {}).sheet(h, api.workspace, opener, 'Screenshot', 'Screenshot: ' + shot.name, body, shot.name);
      });
      zoom.append(img);
      meta.append(h('span', null, shot.name), size);
      tile.append(zoom);
      if (removeShot) tile.append(removeShot(shot, i));
      tile.append(meta);
      thumbs.append(tile);
    });
    return thumbs;
  }
  function screenshots(h, card, api) {
    const { dr, button, refresh } = api, shots = dr.shots ??= [];
    const strip = h('div', 'shot-bar'), top = h('div', 'shot-bar-top'), hint = h('div', 'shot-hint');
    const keys = h('span');
    keys.append('Press ', h('kbd', null, '⌘V'), ' / ', h('kbd', null, 'Ctrl+V'),
      ' to paste from clipboard, drag & drop images here, or attach files.');
    hint.append(h('strong', null, 'Screenshots:'), keys);
    const picker = shotPicker(h, card, api);
    top.append(picker, button(h, '+ Attach image', 'btn btn-xs', 'btn-shot-attach', dr.busy, () => picker.click()), hint);
    const thumbs = thumbnails(h, api, shots, (shot, i) => {
      const remove = button(h, '×', 'shot-remove', 'plan-remove-' + i, dr.busy, () => {
        shots.splice(i, 1);
        dr.shotError = '';
        refresh();
      });
      remove.title = 'Remove screenshot';
      remove.setAttribute('aria-label', 'Remove ' + shot.name);
      return remove;
    });
    strip.append(top, thumbs);
    if (dr.shotError) strip.append(h('span', 'board-from', dr.shotError));
    return strip;
  }
  function composerHead(h, api) {
    const { dr, src } = api;
    const tabs = h('div', 'ct-seg');
    tabs.setAttribute('role', 'group');
    tabs.setAttribute('aria-label', 'New plan source');
    for (const [key, label] of [['prompt', 'New idea'], ['issue', 'Load GitHub issue']]) {
      const active = key === src[0];
      const tab = api.button(h, label, active ? 'active' : '', 'plan-src-' + key, false, () => {
        if (active) return;
        if (key === 'issue') dr.idea = dr.brief;
        dr.brief = key === 'issue' ? '' : dr.idea;
        dr.record = '';
        dr.source = key;
        dr.briefTouched = false;
        dr.startError = '';
        api.edited();
        api.paint();
      });
      tab.setAttribute('aria-pressed', String(active));
      tabs.append(tab);
    }
    return tabs;
  }
  function projectField(h, dr, api) {
    const repos = api.projectRepos;
    if (!Array.isArray(repos) || !repos.length) return null;
    const wrap = h('div', 'composer-project'), label = h('label', 'composer-project-label', 'Project');
    label.htmlFor = 'plan-start-project';
    const field = api.select(h, 'plan-start-project', 'Project',
      [['', 'Choose a project'], ...repos.map((v) => [v, v])], dr.targetRepo);
    field.required = true;
    field.addEventListener('change', () => {
      dr.startRepo = repos.includes(field.value) ? field.value : '';
      api.edited();
      api.paint();
    });
    wrap.append(label, field);
    return wrap;
  }
  function briefLabel(h, brief, text) {
    const label = h('label', brief.id === 'plan-brief' ? 'sr-only' : null, text);
    label.htmlFor = brief.id;
    return label;
  }
  // Validation state for the New idea brief and inline Start planning error, using CT().planStartGate's rule and text.
  function briefValidation(dr, opts, gate) {
    const d = dr && typeof dr === 'object' ? dr : {};
    const startError = typeof d.startError === 'string' ? d.startError : '';
    if (d.source === 'issue' || opts?.running) return { invalid: false, error: startError };
    const g = gate || CT().planStartGate(d, opts);
    const blank = Boolean(g?.disabled && g.reason === 'brief');
    const touched = Boolean(d.briefTouched || (typeof d.brief === 'string' && d.brief.length > 0 && blank));
    if (blank && touched) return { invalid: true, error: g.title };
    return { invalid: false, error: startError };
  }
  function briefField(h, dr, issue) {
    const brief = h('textarea', 'composer-textarea');
    brief.id = issue ? 'gh-refine-note' : 'plan-brief';
    brief.placeholder = issue ? 'Optional: what do you want to clarify, change, or refine in this GitHub issue? (⌘V pastes screenshots too)'
      : 'Write your plan brief in plain English, or press ⌘V anywhere here to paste a screenshot...';
    brief.maxLength = CT().PLAN_MESSAGE_MAX;
    brief.value = dr.brief;
    return brief;
  }
  function applyBriefValidation(ctx, brief, startErr, issue, v) {
    const invalid = !issue && v.invalid;
    brief.classList.toggle('is-invalid', invalid);
    if (invalid) {
      brief.setAttribute('aria-invalid', 'true');
      brief.setAttribute('aria-describedby', startErr.id);
    } else {
      brief.removeAttribute('aria-invalid');
      brief.removeAttribute('aria-describedby');
    }
    startErr.replaceChildren();
    if (v.error) {
      ctx.text.fill(startErr, v.error, '', new Set(), 'why');
      startErr.hidden = false;
    } else startErr.hidden = true;
  }
  function bindBrief(brief, dr, issue, update, edited) {
    brief.addEventListener('input', () => {
      dr.brief = brief.value;
      dr.startError = '';
      if (!issue) dr.briefTouched = true;
      update();
      edited();
    });
    if (!issue) {
      brief.addEventListener('blur', () => {
        if (!dr.briefTouched) {
          dr.briefTouched = true;
          update();
        }
      });
    }
  }
  function composerFoot(h, api, card, count, startErr, startBtn) {
    const { seat, dr } = api;
    const foot = h('div', 'composer-foot'), strip = screenshots(h, card, api);
    const summary = h('div', 'shot-hint');
    const actions = h('div', 'plan-bar-row');
    if (seat) summary.append(h('span', null, `Uses ${seat.cli} · ${seat.model} (${seat.effort})`));
    const n = dr.shots.length;
    if (n) summary.append(h('strong', 'shot-count', `· ${n} screenshot${n === 1 ? '' : 's'} attached`));
    const keyHint = window.PLAN_STATE.submitHint(h, 'to start', 'plan-key-hint');
    if (summary.childNodes.length) summary.append('·');
    summary.append(keyHint);
    actions.append(api.discard, startErr, startBtn);
    if (count) foot.append(count);
    foot.append(summary, strip, actions);
    return foot;
  }
  const selectedIssue = (dr, repo) => dr.issues?.repo === repo && dr.issues?.rows?.find((x) => `#${x.number}` === dr.record);
  function el(h, ctx, api) {
    const { dr, src, seat } = api;
    const card = h('section', 'plan-stage plan-start composer-card');
    card.dataset.stage = '1';
    const issue = src[0] === 'issue';
    const selected = issue && selectedIssue(dr, dr.targetRepo);
    const action = selected ? `Refine ${dr.record}` : issue ? 'Load & refine issue' : 'Start planning';
    const expect = h('p', 'composer-expect', 'Starting a plan does not change GitHub. Confirm before you file issues or update an existing issue.');
    expect.id = 'plan-composer-expect';
    card.append(expect);
    const brief = briefField(h, dr, issue);
    const count = h('small', 'board-from');
    const startErr = h('span', 'composer-start-error');
    startErr.id = 'plan-start-error';
    startErr.setAttribute('role', 'alert');
    startErr.hidden = true;
    const startBtn = api.button(h, `${action} →`, 'btn btn-primary', 'plan-start', false, api.start);
    startBtn.dataset.focus = `plan:${dr.targetRepo || ''}:start`;
    startBtn.append(' ', costHintEl(h, ctx, null, seat));
    const update = () => {
      const used = CT().planStartText(dr).length;
      count.textContent = `${used.toLocaleString('en-US')} / ${brief.maxLength.toLocaleString('en-US')} characters`;
      const needProject = Boolean(api.projectRepos?.length);
      const project = dr.targetRepo;
      const gateOpts = { selected: Boolean(selected), blocked: api.blocked, running: api.running, needProject, project };
      const gate = CT().planStartGate(dr, gateOpts);
      startBtn.disabled = gate.disabled;
      startBtn.title = gate.title || `${action} (Cmd+Enter or Ctrl+Enter)`;
      applyBriefValidation(ctx, brief, startErr, issue, briefValidation(dr, gateOpts, gate));
      api.discard.disabled = Boolean(dr.busy || !CT().planDraftState(dr).hasDraft);
    };
    if (api.problem) card.append(h('p', 'why-block', api.problem));
    if (issue) card.append(issuePane(h, ctx, api, selected, brief, count));
    else card.append(briefLabel(h, brief, 'Brief'), brief);
    card.append(composerFoot(h, api, card, issue ? null : count, startErr, startBtn));
    update();
    bindBrief(brief, dr, issue, update, api.edited);
    brief.addEventListener('keydown', (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      if (!dr.busy && !startBtn.disabled) startBtn.click();
    });
    return composerBox(h, api, card);
  }
  function composerBox(h, api, card) {
    const { saved, dr } = api;
    const box = h(saved ? 'details' : 'section', 'new-plan');
    const heading = h(saved ? 'summary' : 'h2', null, 'Start a Plan');
    heading.id = 'plan-new';
    if (saved) {
      box.open = dr.composing !== false || CT().planDraftState(dr).hasDraft;
      heading.addEventListener('click', () => { dr.composing = !box.open; });
    }
    const tools = h('div', 'composer-tools');
    const project = projectField(h, dr, api);
    if (project) tools.append(project);
    tools.append(composerHead(h, api));
    box.append(heading, tools, card);
    return box;
  }
  // The price per 1M tokens of a seat's model, as its tile on Model prices gives it (parts/rules-prices.js seatPrice,
  // from the project's prices d.prices): "$<in> / $<out> per 1M", or "No price (not listed)" when no row prices it;
  // null with no model picked or no prices read. The model is priced by the ID Start plan sends (trimmed, then
  // CT_SHELL.sentModel: an OpenCode model as opencode:<model>).
  function formatPricePerMillion(d, seat) {
    const RP = window.RULES_PRICES, p = d && d.prices && typeof d.prices === 'object' ? d.prices : null;
    const model = seat && typeof seat.model === 'string' ? seat.model.trim() : '';
    if (!RP || !p || !model) return null;
    const id = CT().sentModel(seat.cli, model);
    const P = RP.priceFacts(p, RP.pricesShown(d), {}, {}), { r } = RP.seatPrice(P, P.priceAs(id));
    return r ? `${RP.usd(r.input)} / ${RP.usd(r.output)} per 1M` : 'No price (not listed)';
  }
  // Upfront cost cue for a paid LLM action button: estimated run cost (~$X.XX) when known for the selected seat
  // (plan.seatUsd for review actions, PLAN_DEC.moreUsd for chat), else "Paid run".
  // The mean across all planner runs cannot price a draft.
  function paidActionHint(ctx, plan, seat, kind = 'planner') {
    if (kind === 'draft') return 'Paid run';
    const D = window.PLAN_DEC;
    const u = kind === 'review' ? D.reviewSeatUsd(plan, seat) : D.moreUsd(null, plan, seat);
    return u === null ? 'Paid run' : ctx.money(u, true);
  }
  function costHintEl(h, ctx, plan, seat, kind) {
    return h('span', 'chip chip-warn cost-hint', paidActionHint(ctx, plan, seat, kind));
  }
  function startProblem(dr, repo, r, view) {
    if (!repo) return CT().planStartGate({}, { needProject: true, project: '' }).title;
    if (window.PLAN_ACTIONS.hostMissing(repo, view.hostRepos)) return `${repo} is no longer on this host.`;
    if (r.failed) return `Could not read plans for ${repo}. ${r.failed}`;
    if (r.readOnly) return `Read only. An admin can start a plan in ${repo}.`;
    if (!r.list) return `Reading plans for ${repo}…`;
    if (dr.source === 'issue' && dr.record && !selectedIssue(dr, repo)) return `Pick an open issue from ${repo}.`;
    return '';
  }
  function armStart({ targetRepo, dr, role, r, problem, paint, confirm }) {
    const got = problem ? { error: problem } : CT().planStartBody(dr, role);
    if (got.error) {
      dr.armed = null;
      dr.startError = got.error;
      if (dr.source !== 'issue') dr.briefTouched = true;
      dr.note = { word: 'not started', tone: 'bad', text: got.error };
      paint();
      return;
    }
    dr.startError = '';
    const b = got.body;
    if (dr.shots.length) b.shots = dr.shots.map(({ name, src }) => ({ name, data: src.split(',')[1] }));
    dr.armed = { act: 'start', id: null, repo: targetRepo, rev: CT().planRevOf(r.list, null),
      label: `Start a new plan on ${b.cli} · ${b.model} · ${b.effort}`, body: b };
    confirm();
  }
  // Prefill the New idea brief composer for repo without filing an issue or starting a plan run.
  function prefillBrief(repo, text) {
    const dr = window.PLAN_STATE.draftOf(repo);
    const max = CT().PLAN_MESSAGE_MAX || 40000;
    const raw = typeof text === 'string' ? text : '';
    const clipped = raw.length > max;
    const value = clipped ? raw.slice(0, max) : raw;
    Object.assign(dr, {
      screen: 'list',
      open: null,
      wait: null,
      waitBrief: '',
      source: 'prompt',
      record: '',
      brief: value,
      idea: value,
      briefTouched: false,
      startError: '',
      startRepo: repo,
      composing: true,
      armed: null,
      note: clipped ? { word: 'trimmed', tone: 'warn', text: `Findings were trimmed to ${max.toLocaleString('en-US')} characters to fit the plan brief limit.` } : null,
      prefillSeq: (dr.prefillSeq || 0) + 1,
    });
    return { clipped, length: value.length };
  }
  window.PLAN_START = { el, bindDrop, armStart, startProblem, plannerEl, thumbnails, formatPricePerMillion, paidActionHint, costHintEl, briefValidation, prefillBrief };
})();
