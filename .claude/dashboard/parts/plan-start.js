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
    const { targetRepo, record } = api.dr;
    const num = h('span', 'issue-pill', record.startsWith('#') ? targetRepo + record : record), title = fill(h('strong'), selected.title);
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
      pane.append(h('p', 'board-from', 'Select a project to load its issues.'));
      return pane;
    }
    search.type = 'search';
    search.id = 'gh-search';
    search.placeholder = 'Filter open issues by number, title or label...';
    search.setAttribute('aria-label', `Search ${trackerOf(dr).issues}`);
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
        const id = recordOf(issue), active = issue === selected;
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
  function shotPicker(h, card, api) {
    const { dr, refresh, bindPage } = api, shots = dr.shots;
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
    const paste = (e) => {
      if (!card.isConnected || covered(card)) return;
      const files = clipboardImages(e.clipboardData);
      if (!files.length) return;
      e.preventDefault();
      add(files);
    };
    bindPage({ paste, ...dropHandlers((files) => dropFiles(h, api, add, Array.from(files)), card) });
    return picker;
  }
  // Whether an overlay (parts/ct-overlays.js), such as the command palette, covers the part of the page that holds el.
  const covered = (el) => Boolean(el.closest('[inert]'));
  // The listeners that give dropped files to add(). mark: the element that shows the drag. A drag of text stays the browser's.
  // While an overlay covers mark, a drop adds nothing, and the browser still does not open the file.
  function dropHandlers(add, mark) {
    const text = (e) => Boolean(e.dataTransfer?.types && !Array.from(e.dataTransfer.types).includes('Files'));
    return {
      dragover: (e) => {
        if (text(e)) return;
        e.preventDefault();
        if (covered(mark)) {
          if (e.dataTransfer) e.dataTransfer.dropEffect = 'none';
          return;
        }
        mark.classList.add('drag-over');
      },
      dragleave: () => mark.classList.remove('drag-over'),
      drop: (e) => {
        if (text(e)) return;
        e.preventDefault();
        mark.classList.remove('drag-over');
        if (!covered(mark)) add(e.dataTransfer?.files || []);
      },
    };
  }
  function bindDrop(box, add) {
    for (const [name, fn] of Object.entries(dropHandlers(add, box))) box.addEventListener(name, fn);
  }
  // The files dropped on Brief & Plans: a Markdown file opens Import spec, where an .html file is the mockup and any other
  // file is a spec to check. Images are screenshots.
  function dropFiles(h, api, addShots, files) {
    const { hasType } = window.PLAN_SPEC;
    if (api.dr.busy || !files.length) return;
    if (api.dr.source !== 'spec') {
      if (!files.some((f) => hasType(f, ['.md', '.markdown']))) return addShots(files);
      setSource(api, 'spec');
    }
    const images = files.filter((f) => f.type.startsWith('image/')), rest = files.filter((f) => !images.includes(f));
    const mockups = rest.filter((f) => hasType(f, MOCKUP_TYPES)), specs = rest.filter((f) => !mockups.includes(f));
    if (specs.length) takeFile(h, api, 'spec', specs);
    if (mockups.length) takeFile(h, api, 'mockup', mockups);
    addShots(images);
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
  // Import spec: what draft dr holds. spec and mockup: the file read, the name of one still being read, why one was
  // refused, and turn, the newest read. from: where the title came from.
  const MOCKUP_TYPES = ['.html'];
  function importOf(dr) {
    const slot = () => ({ file: null, reading: '', error: '', turn: 0 });
    return dr.imported ??= { spec: slot(), mockup: slot(), title: '', from: '', notes: '' };
  }
  function importSnap({ imported: imp }) {
    return imp && [imp.spec, imp.mockup].map((x) => [x.turn, x.reading, x.error, Boolean(x.file)]);
  }
  const noBom = (markdown) => markdown.replace(/^\uFEFF/, '');  // with it, PLAN_MD reads a first line "# Title" as text
  // The title a spec starts with, 80 characters at most: the first H1 of its preview (heads), else its file name.
  function titleFrom(name, heads) {
    const clean = (text) => CT().planShortTitle((text || '').replace(/[\p{Cc}\p{Zl}\p{Zp}\s]+/gu, ' '), 80);
    const h1 = clean(heads.find((text) => text.trim()));
    return h1 ? { title: h1, from: '# H1' } : { title: clean(name.replace(/\.[^.]*$/, '')), from: 'file name' };
  }
  async function takeFile(h, api, key, files) {
    const { dr, refresh, read } = api;
    if (dr.busy || !files.length) return;
    const imp = importOf(dr), slot = imp[key], turn = slot.turn += 1, { readFile, readText } = window.PLAN_SPEC;
    Object.assign(slot, { file: null, reading: files[0].name, error: '' });  // no older file can go while this one reads
    dr.composing = true;
    api.edited();
    refresh();
    let file = null, error = '';
    try {
      const [first] = files;
      if (files.length > 1) throw new Error(`Choose one ${key} file.`);
      if (key === 'mockup') file = { name: first.name, html: await readText(first, MOCKUP_TYPES) };  // the host checks its size
      else if (!read.specBytes) throw new Error(limitWhy(read));
      else file = await readFile(first, read.specBytes);
    } catch (e) {
      error = e.message || String(e);
    }
    if (dr.imported !== imp || slot.turn !== turn) return;  // another file, Clear or Discard came since
    Object.assign(slot, { file, reading: '', error });
    if (key === 'spec' && file) {
      const heads = [];
      file.node = window.PLAN_MD.el(h, noBom(file.markdown), null, false, true, heads);  // the preview, which importBox() shows
      Object.assign(imp, titleFrom(file.name, heads));
    }
    refresh();
  }
  const limitWhy = (read) => read.specWhy || 'The Board has not read its spec limit yet.';
  function clearFiles(ctx, api, keys, focus) {
    const imp = importOf(api.dr);
    for (const key of keys) Object.assign(imp[key], { file: null, reading: '', error: '', turn: imp[key].turn + 1 });
    if (!imp.spec.file) imp.title = '';
    api.edited();
    api.paint();
    ctx.focusQuiet(document.getElementById(focus));
  }
  function fileInput(h, api, key, types) {
    const input = h('input');
    input.type = 'file';
    input.id = `plan-import-${key}-file`;
    input.accept = types.join();
    input.hidden = true;
    input.addEventListener('change', () => takeFile(h, api, key, Array.from(input.files)));
    return input;
  }
  function alertEl(h, ctx, text) {
    const line = h('div', 'composer-start-error');
    line.setAttribute('role', 'alert');
    return ctx.text.fill(line, text, '', new Set(), 'why');
  }
  function readingEl(h, ctx, name) {
    const line = ctx.text.fill(h('span', 'board-from'), `Reading ${name}…`, '', new Set(), 'title');
    line.setAttribute('role', 'status');
    return line;
  }
  function importDrop(h, ctx, api) {
    const { dr, read, button } = api, { spec } = importOf(dr), box = h('div', 'plan-spec-drop');
    const input = fileInput(h, api, 'spec', window.PLAN_SPEC.FILE_TYPES), most = read.specBytes;
    box.append(input, button(h, 'Choose .md spec file', 'btn btn-xs', 'plan-import-choose', Boolean(dr.busy || !most), () => input.click()),
      most ? h('span', 'board-from', `Drop a Markdown spec (.md, up to ${most.toLocaleString('en-US')} bytes) anywhere here. You can drop an .html mockup or screenshots too.`)
        : ctx.text.fill(h('span', 'board-from'), limitWhy(read), '', new Set(), 'why'));
    if (spec.reading) box.append(readingEl(h, ctx, spec.reading));
    if (spec.error) box.append(alertEl(h, ctx, spec.error));
    return box;
  }
  function importHead(h, ctx, api) {
    const { dr, button } = api, { spec: { file }, mockup } = importOf(dr), off = Boolean(dr.busy);
    const head = h('div', 'plan-spec-head'), info = h('div', 'plan-bar-row'), acts = h('div', 'plan-bar-row');
    if (file) {
      const lines = file.markdown.replace(/\r?\n$/, '').split('\n').length;
      info.append(window.PLAN_SPEC.nameChip(ctx, file.name),
        h('span', 'board-from', `${window.BELT_RULES.diffBytes(file.bytes, 1)} · ${lines.toLocaleString('en-US')} line${lines === 1 ? '' : 's'}`));
    }
    if (mockup.file) {
      const chip = ctx.chip('', 'ok');
      ctx.text.fill(chip.lastElementChild, `Mockup: ${mockup.file.name}`, '', new Set(), 'title');
      info.append(chip);
      acts.append(button(h, 'Remove mockup', 'btn btn-xs', 'plan-import-unmock', off, () => clearFiles(ctx, api, ['mockup'], 'plan-import-mock')));
    } else {
      const input = fileInput(h, api, 'mockup', MOCKUP_TYPES);
      acts.append(input, button(h, '+ Attach .html mockup', 'btn btn-xs', 'plan-import-mock', off, () => input.click()));
    }
    if (mockup.reading) info.append(readingEl(h, ctx, mockup.reading));
    if (mockup.error) info.append(alertEl(h, ctx, mockup.error));
    if (file || mockup.file) acts.append(button(h, 'Clear', 'btn btn-xs', 'plan-import-clear', off, () => clearFiles(ctx, api, ['spec', 'mockup'], 'plan-import-choose')));
    head.append(info, acts);
    return head;
  }
  function importBox(h, ctx, api, title) {
    const { spec: { file, turn }, from } = importOf(api.dr), box = h('section', 'plan-spec');
    box.setAttribute('aria-label', 'Imported spec');
    box.append(importHead(h, ctx, api));
    if (!file) return box;
    const name = h('div', 'plan-import-title'), body = h('div', 'plan-spec-body');
    name.append(briefLabel(h, title, `Plan title (from ${from})`), title);
    body.id = 'plan-import-preview';  // a redraw puts the focus back by it (captureFocus() of parts/plan-patch.js)
    body.dataset.scroll = `import:${turn}`;  // another file starts at its top
    body.tabIndex = 0;
    body.setAttribute('role', 'region');
    body.setAttribute('aria-label', 'Imported spec preview');
    body.append(file.node);
    box.append(name, body);
    return box;
  }
  function importEl(h, ctx, api) {
    const { dr, button } = api, imp = importOf(dr), { spec, mockup } = imp;
    const { card, startErr, startBtn } = composerCard(h, ctx, api, 'Start planning');
    const save = button(h, 'Save to plans ($0)', 'btn', 'plan-seed', false, () => api.saveSpec(save));
    save.dataset.focus = `plan:${dr.targetRepo || ''}:seed`;
    const title = h('textarea', 'field'), notes = h('textarea', 'field'), steps = h('div', 'plan-spec-steps');
    title.id = 'plan-import-title';
    title.rows = 2;  // for a browser with no field-sizing (ct-views.css), which grows the field with its text
    title.value = imp.title;
    // A title is one line, wrapped to fit: Enter adds no line break, and one that is pasted is removed, as a
    // one-line input does. Bug: a space in its place made a title of 80 characters too long.
    title.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && !e.isComposing && !window.PLAN_STATE.isSubmitKey(e)) e.preventDefault();
    });
    title.addEventListener('input', () => {
      const { value, selectionStart, selectionEnd } = title, oneLine = (text) => text.replaceAll('\n', '');
      if (!value.includes('\n')) return;
      title.value = oneLine(value);
      title.setSelectionRange(oneLine(value.slice(0, selectionStart)).length, oneLine(value.slice(0, selectionEnd)).length);
    });
    notes.id = 'plan-import-notes';
    notes.rows = 2;
    notes.maxLength = window.PLAN_SPEC.notesMax();
    notes.placeholder = 'For example, focus on section 4.';
    notes.value = imp.notes;
    title.disabled = notes.disabled = Boolean(dr.busy);  // the files and texts sent stay as they are until the reply
    steps.append(briefLabel(h, notes, 'Steering notes (optional)'), notes);
    const update = () => {
      const gate = CT().planStartGate(dr, { blocked: api.blocked, running: api.running, needProject: Boolean(api.projectRepos?.length), project: dr.targetRepo });
      const invalid = gate.reason === 'title';
      for (const btn of [save, startBtn]) {
        btn.disabled = gate.disabled;
        btn.title = gate.title;
      }
      applyBriefValidation(ctx, title, startErr, false, { invalid, error: invalid ? gate.title : dr.startError });
      api.discard.disabled = Boolean(dr.busy || !CT().planDraftState(dr).hasDraft);
    };
    for (const [field, key] of [[title, 'title'], [notes, 'notes']]) {
      field.addEventListener('input', () => {
        imp[key] = field.value;
        dr.startError = '';
        update();
        api.edited();
      });
      bindSubmit(field, dr, startBtn);
    }
    if (api.problem) card.append(h('p', 'why-block', api.problem));
    card.append(importDrop(h, ctx, api));
    if (spec.file || mockup.file || mockup.reading || mockup.error) card.append(importBox(h, ctx, api, title));
    card.append(steps, composerFoot(h, api, card, null, startErr, startBtn, save));
    update();
    return composerBox(h, api, card);
  }
  const shotsBody = (shots) => (shots.length ? { shots: shots.map(({ name, src }) => ({ name, data: src.split(',')[1] })) } : {});
  // The body of POST api/plans/seed (without repo) that saves the import of draft dr as a plan with no run.
  function seedBody(dr) {
    const { spec: { file }, mockup, title } = dr.imported;
    return { spec: { name: file.name, markdown: file.markdown }, title: title.trim(), ...shotsBody(dr.shots),
      ...(mockup.file ? { mockup: mockup.file } : {}) };
  }
  // The host takes no message with no run, so the notes go to the plan's page (openTaken() of parts/plan-send.js).
  const seedAction = (dr, repo) => ({ act: 'seed', id: null, repo, notes: dr.imported.notes.trim(), body: seedBody(dr) });
  function specStart(dr, role) {
    const got = CT().planSeatSent(dr.planner, role, 'Planner', 'start a plan');
    return got.error ? got : { body: { ...seedBody(dr), seat: got.seat, launch: 'step', message: window.PLAN_SPEC.firstMessage(dr.imported.notes) } };
  }
  function setSource(api, key) {
    const { dr } = api;
    if (dr.source === 'prompt') dr.idea = dr.brief;
    dr.brief = key === 'prompt' ? dr.idea : '';
    dr.record = '';
    dr.source = key;
    dr.briefTouched = false;
    dr.startError = '';
    api.edited();
    api.paint();
  }
  function composerHead(h, api) {
    const { src, dr } = api;
    const tabs = h('div', 'ct-seg');
    tabs.setAttribute('role', 'group');
    tabs.setAttribute('aria-label', 'New plan source');
    for (const [key, sourceName, record] of CT().PLAN_SOURCES) {
      const name = key === 'issue' ? trackerOf(dr).issue : sourceName;
      const active = key === src[0];
      const tab = api.button(h, record ? `Load ${name}` : name, active ? 'active' : '', 'plan-src-' + key, false, () => {
        if (!active) setSource(api, key);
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
    brief.placeholder = issue ? `Optional: what do you want to clarify, change, or refine in this ${trackerOf(dr).issue}? (⌘V pastes screenshots too)`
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
  function bindSubmit(field, dr, startBtn) {
    field.addEventListener('keydown', (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      if (!dr.busy && !startBtn.disabled) startBtn.click();
    });
  }
  // Discard draft in the action row of Import spec: first on a wide page, else last. The query is the one that gives the
  // row its wide layout in ct-views.css. It moves in the DOM, so that Tab goes through the row as it shows.
  function placeDiscard(row) {
    const discard = row.querySelector('#plan-discard');
    const wide = typeof window.matchMedia !== 'function' || window.matchMedia('(min-width: 701px)').matches;
    if (discard === (wide ? row.firstElementChild : row.lastElementChild)) return;
    const focused = document.activeElement === discard;
    if (wide) row.prepend(discard);
    else row.append(discard);
    if (focused) window.DASH_FOCUS.focusQuiet(discard);
  }
  function placeAgain() {
    const row = document.getElementById('plan-seed')?.parentElement;
    if (row) placeDiscard(row);
  }
  function composerFoot(h, api, card, count, startErr, startBtn, save) {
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
    actions.append(api.discard, startErr, ...(save ? [save] : []), startBtn);
    if (save) {
      placeDiscard(actions);
      window.addEventListener('resize', placeAgain);  // one listener for all draws, as it is the same function
    }
    if (count) foot.append(count);
    foot.append(summary, strip, actions);
    return foot;
  }
  // The words of the tracker of the draft's project, and an issue's key there, which the draft names it by.
  const trackerOf = (dr) => window.DASH_TRACKER.words(dr.targetRepo);
  const recordOf = (issue) => window.DASH_TRACKER.issueKeyOf(issue.key, issue.number);
  const selectedIssue = (dr, repo) => dr.issues?.repo === repo && dr.issues?.rows?.find((x) => recordOf(x) === dr.record);
  // The card of each source, with its Start button (action) and the line of its error.
  function composerCard(h, ctx, api, action) {
    const card = h('section', 'plan-stage plan-start composer-card');
    card.dataset.stage = '1';
    const expect = h('p', 'composer-expect', `Starting a plan does not change ${trackerOf(api.dr).name}. Confirm before you file issues or update an existing issue.`);
    expect.id = 'plan-composer-expect';
    card.append(expect);
    const startErr = h('span', 'composer-start-error');
    startErr.id = 'plan-start-error';
    startErr.setAttribute('role', 'alert');
    startErr.hidden = true;
    const startBtn = api.button(h, `${action} →`, 'btn btn-primary', 'plan-start', false, api.start);
    startBtn.dataset.focus = `plan:${api.dr.targetRepo || ''}:start`;
    startBtn.append(' ', costHintEl(h, ctx, null, api.seat));
    return { card, startErr, startBtn };
  }
  function el(h, ctx, api) {
    const { dr, src } = api;
    if (src[0] === 'spec') return importEl(h, ctx, api);
    const issue = src[0] === 'issue';
    const selected = issue && selectedIssue(dr, dr.targetRepo);
    const action = selected ? `Refine ${dr.record}` : issue ? 'Load & refine issue' : 'Start planning';
    const { card, startErr, startBtn } = composerCard(h, ctx, api, action);
    const brief = briefField(h, dr, issue);
    const count = h('small', 'board-from');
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
    bindSubmit(brief, dr, startBtn);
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
    const P = RP.priceFacts(p, RP.pricesShown(d), {}, {}, RP.packsShown(d)), { r } = RP.seatPrice(P, P.priceAs(id));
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
  function armStart({ targetRepo, dr, role, r, problem, paint, confirm, arm }) {
    const spec = dr.source === 'spec';
    const got = problem ? { error: problem } : spec ? specStart(dr, role) : CT().planStartBody(dr, role);
    if (got.error) {
      dr.armed = null;
      dr.startError = got.error;
      if (dr.source === 'prompt') dr.briefTouched = true;
      dr.note = { word: 'not started', tone: 'bad', text: got.error };
      paint();
      return;
    }
    dr.startError = '';
    const b = got.body, a = { act: 'start', id: null, repo: targetRepo, rev: CT().planRevOf(r.list, null), body: b };
    if (spec) {
      const { cli, model, effort } = b.seat;
      return arm({ ...a, words: 'new plan', label: `Import ${b.spec.name} and start planning on ${cli} · ${model} · ${effort}` });
    }
    // Where the picked issue was listed: the server refuses it when the project keeps its issues elsewhere by then.
    const from = b.issue === undefined ? null : selectedIssue(dr, targetRepo)?.from;
    Object.assign(b, from ? { issueFrom: from } : {}, shotsBody(dr.shots));
    dr.armed = { ...a, label: `Start a new plan on ${b.cli} · ${b.model} · ${b.effort}` };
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
  window.PLAN_START = { el, bindDrop, importSnap, seedAction, armStart, startProblem, plannerEl, thumbnails, formatPricePerMillion, paidActionHint, costHintEl, briefValidation, prefillBrief };
})();
