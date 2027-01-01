// SPDX-License-Identifier: Apache-2.0
// The Rules panel's group GitHub checks (Landing & push): the check of each card, the checks after a push and the
// deployment test before a release, with the dialogs that set them up. Its rules are in parts/rules-github-rules.js. Part
// of panels/rules.js, which asks for it by name (DASH_APP.use); boot.js loads it before the panels.
// A setup runs on the build machine (`conveyor.sh github-checks start`), so it goes on when this page is closed: the
// rows read how far it is (GET api/github-checks/state), again every POLL_MS while one runs and the rows are in view.
(() => {
  'use strict';
  let S, ctl, row, seg, choice, stepper, send, post, button, draw, fbDirect, newer, offLine;
  const G = window.DASH_GITHUB_RULES;
  const POLL_MS = 4000, STALE_MS = 60000, LIST_MS = 300000, PAGE = 50;
  const NAME = { card: 'Check each card on GitHub', deploy: 'Deployment test before a release' };
  const OSES = [['linux', 'Linux'], ['windows', 'Windows'], ['macos', 'macOS']];
  // By project: data (the state read last), error, at, loading; timer; list (what GitHub lists), listAt, listError.
  const READ = new Map();
  // By project and purpose: a start that is on its way (out) or that the host refused, with its start again.
  const STARTS = new Map();
  const of = (repo) => { if (!READ.has(repo)) READ.set(repo, { data: null, error: '', at: 0, loading: null, timer: null, list: null, listAt: 0, listError: '', listing: null }); return READ.get(repo); };
  const isAdmin = () => Boolean(window.DASH_APP.update && window.DASH_APP.update.isAdmin());
  const onGitHub = () => Boolean(S.ctx.text.ownerRepo(S.d.repoUrl));
  const jobOf = (repo, purpose) => { const d = of(repo).data; return (d && d[purpose]) || null; };
  const runs = (d) => Boolean(d) && ['card', 'deploy'].some((p) => d[p] && d[p].state === 'running');
  // A page that cannot say who the user is (no update part) keeps the controls off.
  const adminOnly = (el) => { if (window.DASH_APP.update) window.DASH_APP.update.adminOnly(el); else el.disabled = true; };
  // A text of GitHub, the agent or the host, with its paths and code marked, never as HTML.
  const said = (el, text) => window.DASH_APP.text.fill(el, text, null, new Set(), 'notes');
  function alertLine(text) {
    const p = S.ctx.h('p', 'rules-refused');
    p.setAttribute('role', 'alert');
    return said(p, text);
  }

  // ---- reads ----
  function read(repo, what, more = '') {
    return window.fetch(`api/github-checks/${what}?repo=${encodeURIComponent(repo)}${more}`).then((r) => r.text().then((t) => {
      if (!r.ok) throw new Error(t.trim() || `the host answered ${r.status}`);
      return JSON.parse(t).data;
    }), () => { throw new Error('the host did not answer'); });
  }
  function readState(repo) {
    const s = of(repo), was = s.data, had = JSON.stringify([was, s.error]);
    return read(repo, 'state').then((d) => { s.data = d; s.error = ''; }, (e) => { s.error = e.message; }).then(() => {
      s.at = Date.now();
      const ended = s.data !== was && ['card', 'deploy'].some((p) => was && was[p] && was[p].state === 'running' && !(s.data[p] && s.data[p].state === 'running'));
      if (ended) s.list = null;
      return ended ? readRecord(repo) : null;
    }).then(() => {
      if (JSON.stringify([s.data, s.error]) !== had && S.d && S.d.repo === repo) draw();
      plan(repo);
    });
  }
  // The job that ended has set the workflow in the control record: the rows show it before the next snapshot.
  function readRecord(repo) {
    return post('record', [], repo).then((r) => {
      if (r.rec) window.DASH_APP.control.answered(null, repo, r.rec, r.at);
      else of(repo).error = `the Board could not read the rules again: ${r.said}`;
    }, () => { of(repo).error = 'the Board could not read the rules again: the host did not answer'; });
  }
  // One read at a time for a project; a read asked for while one is out comes after it, so it sees a start made since.
  function load(repo) {
    const s = of(repo), p = (s.loading || Promise.resolve()).then(() => readState(repo));
    s.loading = p;
    p.then(() => { if (s.loading === p) s.loading = null; });
    return p;
  }
  function inView() {
    const set = document.querySelector('.rules-set[data-set="landing"]');
    return Boolean(set) && !set.hidden && !document.hidden;
  }
  function plan(repo) {
    const s = of(repo);
    if (s.timer) window.clearTimeout(s.timer);
    s.timer = runs(s.data) ? window.setTimeout(() => { s.timer = null; if (S.d && S.d.repo === repo && inView()) load(repo); }, POLL_MS) : null;
  }
  function loadList(repo) {
    const s = of(repo);
    if (s.list && Date.now() - s.listAt < LIST_MS) return Promise.resolve(s.list);
    if (!s.listing) {
      s.listing = read(repo, 'list').then((d) => {
        const again = s.listError;
        s.list = d; s.listAt = Date.now(); s.listError = '';
        if (again && S.d && S.d.repo === repo) draw();  // a dialog read it: the rows drop their error
        return d;
      },
        (e) => { s.listError = e.message; throw e; }).finally(() => { s.listing = null; });
    }
    return s.listing;
  }
  // The rows el are drawn or their group was picked (index(), parts/rules-rows.js): the reads they need, while in view.
  function githubSeen(el) {
    const set = el.querySelector('.rules-set[data-set="landing"]'), c = ctl();
    if (!set || set.hidden || S.probe || !onGitHub() || !G.known(c)) return;
    const repo = S.d.repo, s = of(repo);
    if (!s.loading && (Date.now() - s.at > STALE_MS || (runs(s.data) && !s.timer))) load(repo);
    // The names of the other workflows, for the menus of the rows that are set up.
    if (isAdmin() && (c.cardChecksWorkflow || c.deployChecksWorkflow) && !s.list && !s.listError && !s.listing) loadList(repo).then(() => draw(), () => draw());
    if (s.data && isAdmin()) prepare(repo, c);
  }

  // ---- start a job ----
  const goAct = (purpose) => `${G.ACTION[purpose]}-go`;
  function start(purpose, args, repo = S.d.repo) {
    const id = `${repo}|${purpose}`, key = `gh-start|${id}`, now = STARTS.get(id);
    if (!isAdmin() || (now && now.out)) return;
    const again = () => start(purpose, args, repo);
    if (window.ACT_FEEDBACK) window.ACT_FEEDBACK.clear(key);
    STARTS.set(id, { out: true, key, again });
    draw();
    const fb = fbDirect(document.querySelector(`[data-act="${goAct(purpose)}"]`), key, repo, 'rules', 'Starting…', 'Started', again);
    const refused = (reason) => { STARTS.set(id, { out: false, key, again, reason }); if (fb) fb.fail({ reason }); draw(); };
    post('github-checks', args, repo).then((r) => {
      if (!r.ok) { refused(S.ctx.refusal(r.said)); return null; }
      return load(repo).then(() => { STARTS.delete(id); if (window.ACT_FEEDBACK) window.ACT_FEEDBACK.clear(key); draw(); });
    }, () => { refused('the host did not answer'); return load(repo); });
  }

  // ---- dialogs ----
  // The dialog that is open, {repo, dlg, shut}, or null. By purpose, the closed dialog that the main button of its row
  // opens: {repo, key, dlg, show}. It is on the page with the row, so it opens at once, and a missing key is known then.
  let openNow = null;
  const WAITING = new Map();
  // A dialog is of the project it was made for: when Rules shows another one (Back, a pick), it goes and saves nothing.
  function leave(repo) {
    if (openNow && openNow.repo !== repo) openNow.shut();
    WAITING.forEach((w, purpose) => { if (w.repo !== repo) { w.dlg.remove(); WAITING.delete(purpose); } });
  }
  const seesDraft = (purpose, job, draft) => purpose === 'deploy' && (G.ready(job, draft) || G.redrafted(job, draft));
  function rowDialog(purpose) {
    const repo = S.d.repo, job = jobOf(repo, purpose), draft = (of(repo).data || {}).draft, act = goAct(purpose);
    return seesDraft(purpose, job, draft) ? readyDialog(draft, act) : setupDialog(purpose, null, act);
  }
  function prepare(repo, c) {
    ['card', 'deploy'].forEach((purpose) => {
      const job = jobOf(repo, purpose), { draft } = of(repo).data, { button: b } = G.rowOf(purpose, c, job, draft, false), was = WAITING.get(purpose);
      const key = b && b.act === 'setup' ? JSON.stringify([repo, job && job.state, job && job.reason, seesDraft(purpose, job, draft) && draft.hash]) : '';
      if (was && was.key !== key) { was.dlg.remove(); WAITING.delete(purpose); }
      if (key && !WAITING.has(purpose) && !(openNow && openNow.dlg.isConnected)) WAITING.set(purpose, { repo, key, ...rowDialog(purpose) });
    });
  }
  function openRow(purpose) {
    const w = WAITING.get(purpose);
    WAITING.delete(purpose);
    if (isAdmin()) (w || rowDialog(purpose)).show();
  }
  // A closed dialog with its title and chip, its parts, and its last row of buttons, Cancel first; show() opens it. act:
  // the button of the row that takes the focus back; the row can be drawn again while the dialog is open.
  function dialog(title, chipText, tone, act, parts, buttons) {
    const h = S.ctx.h, repo = S.d.repo, dlg = h('dialog', 'modal-card wide rules-gh-modal'), head = h('header', 'ct-between'), foot = h('div', 'ct-row-wrap rules-wf-end');
    dlg.setAttribute('aria-label', title);
    head.append(h('h3', null, title), S.ctx.chip(chipText, tone));
    const shut = () => { if (dlg.close) dlg.close(); else dlg.remove(); };
    foot.append(button('Cancel', 'btn-quiet', 'gh-cancel', 'Cancel', shut), ...buttons);
    dlg.append(head, ...parts, foot);
    dlg.addEventListener('close', () => {
      dlg.remove();
      const back = document.querySelector(`[data-act="${act}"]`);
      if (back && !back.disabled) S.ctx.focusQuiet(back);
    });
    document.body.append(dlg);
    const show = () => {
      openNow = { repo, dlg, shut };
      if (dlg.showModal) dlg.showModal(); else dlg.setAttribute('open', '');
    };
    return { dlg, shut, show };
  }
  // Show the file: text() gives the file, or the change of an existing one, once it is opened. reset() empties it.
  function fileFold(text) {
    const h = S.ctx.h, fold = h('details', 'gh-file'), pre = h('pre', 'rules-wf-code');
    let turn = 0;
    fold.append(h('summary', null, 'Show the file'), pre);
    const fill = () => {
      const mine = turn += 1;
      pre.textContent = 'Reading the file…';
      text().then((t) => { if (mine === turn) pre.textContent = t; }, (e) => { if (mine === turn) pre.textContent = `Could not read the file: ${e.message}`; });
    };
    fold.addEventListener('toggle', () => { if (fold.open) fill(); });
    return { fold, reset: () => { turn += 1; pre.textContent = ''; if (fold.open) fill(); } };
  }
  // The missing keys of a deployment workflow, with Check again and the page that adds one, whose address the host gives
  // with the names: it is of the repository they were read from. use: the workflow's path, or '' for the agent's.
  // onKnown(ok): whether no key is missing, false while that is not known.
  function keyBox(repo, onKnown) {
    const h = S.ctx.h, box = h('div', 'gh-keys');
    let turn = 0;
    const check = (use) => {
      const mine = turn += 1;
      onKnown(false);
      box.replaceChildren(h('p', 'row-meta', 'Reading the names of the keys on GitHub…'));
      read(repo, 'secrets', use ? `&use=${encodeURIComponent(use)}` : '').then((d) => {
        if (mine !== turn) return;
        const words = G.keyWords(d.missing);
        onKnown(!words);
        box.replaceChildren();
        if (words) box.append(opened(words, use, d.url));
      }, (e) => {
        if (mine !== turn) return;
        box.replaceChildren(alertLine(`Could not read the names of the keys on GitHub: ${e.message}`), againBtn(use));
      });
    };
    const againBtn = (use) => button('Check again', 'btn-quiet', 'gh-keys-again', 'Check again', () => check(use));
    const opened = ([title, what], use, page) => {
      const one = h('div', 'gh-opt'), acts = h('span', 'ct-row-wrap');
      acts.append(button('Add the key on GitHub', 'btn-quiet', 'gh-keys-add', 'Add the key on GitHub, in a new tab',
        () => window.open(page, '_blank', 'noopener')), againBtn(use));
      one.append(h('strong', null, title), h('span', 'row-meta', what), acts);
      return one;
    };
    return { box, check, clear: () => { turn += 1; box.replaceChildren(); onKnown(true); } };
  }

  // The setup of purpose, closed: show() opens it and reads the workflows. pick: the choice at first (a workflow's path);
  // without one, the first.
  function setupDialog(purpose, pick, act) {
    const h = S.ctx.h, repo = S.d.repo, group = h('div', 'gh-opts'), osRow = h('div', 'ct-row-wrap gh-os'), cost = h('div', 'gh-cost'), note = h('div', 'gh-note');
    const oses = new Set(['linux', 'windows']);
    let opts = G.options(purpose, []), on = pick || opts[0].value, keysOk = true;
    group.setAttribute('role', 'radiogroup');
    const question = purpose === 'card' ? 'What should GitHub do for each card?' : 'What should GitHub do before a release?';
    group.setAttribute('aria-label', question);
    const chosen = () => opts.find((o) => o.value === on) || null;
    const file = fileFold(() => read(repo, 'show', on === 'new' ? `&purpose=card&os=${osList().join(',')}` : `&purpose=${purpose}&use=${encodeURIComponent(on)}`));
    const keys = keyBox(repo, (ok) => { keysOk = ok; fresh(); });
    const go = button('Set it up', 'btn-primary', 'gh-confirm', 'Set it up', () => {
      const args = G.startArgs(purpose, on, osList());
      shut();
      start(purpose, args, repo);
    });
    const osList = () => OSES.map(([k]) => k).filter((k) => oses.has(k));
    const fresh = () => {
      const o = chosen(), priv = of(repo).list ? of(repo).list.private : null;
      go.textContent = on === 'write' ? 'Write it' : 'Set it up';
      go.setAttribute('aria-label', go.textContent);
      go.disabled = !o || o.off || !keysOk;
      osRow.hidden = on !== 'new';
      file.fold.hidden = on === 'write';
      cost.replaceChildren(...(o ? G.costs(purpose, o, priv).map((t) => h('p', 'row-meta', t)) : []));
      group.querySelectorAll('[role="radio"]').forEach((b) => {
        const yes = b.dataset.value === on;
        b.setAttribute('aria-checked', String(yes)); b.classList.toggle('on', yes); b.tabIndex = yes ? 0 : -1;
      });
    };
    const choose = (value) => {
      if (value === on) return;
      on = value;
      file.reset();
      if (purpose === 'deploy' && on !== 'write') keys.check(on); else keys.clear();
      fresh();
    };
    const drawOpts = () => {
      group.replaceChildren(...opts.map((o) => {
        const b = h('button', 'gh-opt');
        b.type = 'button'; b.setAttribute('role', 'radio'); b.dataset.value = o.value; b.disabled = o.off;
        b.append(h('strong', null, o.title), h('span', 'row-meta', o.what));
        b.addEventListener('click', () => choose(o.value));
        return b;
      }));
      fresh();
    };
    group.addEventListener('keydown', (e) => {
      const by = { ArrowDown: 1, ArrowRight: 1, ArrowUp: -1, ArrowLeft: -1 }[e.key];
      if (!by) return;
      e.preventDefault();
      const all = Array.from(group.querySelectorAll('[role="radio"]')).filter((b) => !b.disabled), at = all.findIndex((b) => b.dataset.value === on);
      const next = all[(at + by + all.length) % all.length];
      choose(next.dataset.value);
      S.ctx.focusInto(next);
    });
    osRow.append(h('span', 'row-meta', 'Run it on'), ...OSES.map(([k, name]) => {
      const b = button(name, 'rules-tog gh-tick', `gh-os-${k}`, name, () => {
        if (oses.has(k) && oses.size === 1) return;  // a check runs on one system at least
        if (oses.has(k)) oses.delete(k); else oses.add(k);
        b.setAttribute('aria-pressed', String(oses.has(k)));
        file.reset();
      });
      b.setAttribute('aria-pressed', String(oses.has(k)));
      return b;
    }));
    const job = jobOf(repo, purpose), parts = [h('p', 'row-meta', question)];
    if (job && job.state === 'no_target') parts.push(alertLine(`The agent found no staging or preview target in this project: ${job.reason}`));
    const { dlg, shut, show } = dialog(NAME[purpose], 'Setup', 'info', act, parts.concat(group, note, osRow, file.fold, keys.box, cost), [go]);
    drawOpts();
    return { dlg, show: () => {
      show();
      S.ctx.focusInto(group.querySelector('[aria-checked="true"]'));
      note.append(h('p', 'row-meta', 'Reading the workflows on GitHub…'));
      loadList(repo).then((d) => {
        if (!dlg.isConnected) return;
        const held = document.activeElement && group.contains(document.activeElement);
        opts = G.options(purpose, d.workflows);
        note.replaceChildren();
        if (!chosen()) { on = opts[0].value; note.append(alertLine(`${G.base(pick)} is not on ${d.defaultBranch} any more.`)); }
        drawOpts();
        if (held) S.ctx.focusInto(group.querySelector('[aria-checked="true"]'));
        if (purpose === 'deploy' && on !== 'write') keys.check(on);
      }, (e) => { if (dlg.isConnected) note.replaceChildren(alertLine(`Could not read the workflows on GitHub: ${e.message}`)); });
    } };
  }
  // The agent's workflow, to be seen before it is added, closed: show() opens it. The setup gets the hash of the draft
  // shown here, so the host refuses it when the draft was written again since.
  function readyDialog(draft, act) {
    const h = S.ctx.h, repo = S.d.repo;
    const go = button('Set it up', 'btn-primary', 'gh-confirm', 'Set it up', () => { shut(); start('deploy', G.startArgs('deploy', 'draft', draft.hash), repo); });
    const other = button('Choose again', 'btn-quiet', 'gh-other', 'Choose again', () => { shut(); setupDialog('deploy', null, act).show(); });
    const keys = keyBox(repo, (ok) => { go.disabled = !ok; });
    const file = fileFold(() => Promise.resolve(draft.workflow));
    const cost = h('div', 'gh-cost');
    const priced = () => cost.replaceChildren(...G.costs('deploy', { value: 'draft', change: true }, of(repo).list ? of(repo).list.private : null).map((t) => h('p', 'row-meta', t)));
    priced();
    const { dlg, shut, show } = dialog(NAME.deploy, 'Ready to add', 'ok', act, [said(h('p', 'row-meta'), draft.summary), keys.box, file.fold, cost], [other, go]);
    keys.check('');
    // GitHub's list says whether the repository is private, for the cost.
    return { dlg, show: () => { show(); loadList(repo).then(priced, (e) => { cost.append(alertLine(`Could not read whether the repository is private: ${e.message}`)); }); } };
  }
  // A list to pick from with checkboxes and a search. all() gives the items; put(picked) saves them.
  function pickDialog(title, act, { what, find, none, picked, all, put }) {
    if (!isAdmin() || S.probe) return;
    const h = S.ctx.h, on = new Set(picked), field = h('input', 'field gh-find'), ul = h('ul', 'rules-spine-files gh-list'), more = h('p', 'rules-spine-more board-from', 'Reading the list…');
    let items = null, shown = PAGE;
    field.type = 'search'; field.placeholder = find; field.setAttribute('aria-label', find);
    const now = () => Array.from(on);
    const save = button('Save', 'btn-primary', 'gh-save', `Save: ${title}`, () => { shut(); put(now()); });
    const fresh = () => { save.disabled = !items || (on.size === picked.length && picked.every((x) => on.has(x))); };
    const fill = () => {
      const hit = G.found(items, picked, field.value);
      ul.replaceChildren(...hit.slice(0, shown).map((x) => {
        const li = h('li'), lab = h('label', 'rules-check'), b = h('input');
        b.type = 'checkbox'; b.checked = on.has(x); b.setAttribute('aria-label', x);
        b.addEventListener('change', () => { if (b.checked) on.add(x); else on.delete(x); fresh(); });
        lab.append(b, h('code', 'rules-spine-name', x));
        li.append(lab);
        return li;
      }));
      more.replaceChildren(hit.length ? `Showing ${Math.min(shown, hit.length)} of ${hit.length}` : field.value.trim() ? 'Nothing matches the search' : none);
      if (hit.length > shown) more.append(' ', button('Show more', 'btn-quiet', 'gh-more', 'Show more', () => { const at = shown; shown += PAGE; fill(); S.ctx.focusInto(ul.querySelectorAll('input')[at]); }));
    };
    field.addEventListener('input', () => { shown = PAGE; if (items) fill(); });
    const { dlg, shut, show } = dialog(title, 'Setup', 'info', act, what.map((t) => h('p', 'row-meta', t)).concat(field, ul, more), [save]);
    show();
    fresh();
    all().then((got) => { if (dlg.isConnected) { items = got; fill(); fresh(); } },
      (e) => { if (dlg.isConnected) more.replaceWith(alertLine(`Could not read the list: ${e.message}`)); });
  }
  function checksDialog(names, act) {
    const pack = G.pushNames(null, S.d.packPushCi), repo = S.d.repo;
    pickDialog('Choose checks', act, { find: 'Find a check', picked: names, none: 'GitHub has no check on the last commit of the main branch or the landing branch.',
      what: ['A release and an automatic merge wait until these checks pass on GitHub. They run already, so this adds no GitHub run.']
        .concat(pack.length ? [`With no check chosen here, the checks of the project file apply: ${pack.join(', ')}.`] : []),
      all: () => loadList(repo).then((d) => d.checks.map((x) => x.name)), put: (v) => send('push-checks', G.names(v)) });
  }
  function foldersDialog(paths, act) {
    const repo = S.d.repo;
    pickDialog('Choose folders', act, { find: 'Find a folder or file', picked: paths, none: 'The project has no folder and no file.',
      what: ['Only a card that changes one of these runs on GitHub. With none chosen, every card does.'],
      all: () => read(repo, 'paths').then((d) => d.paths), put: (v) => send('card-checks', ['paths', ...G.names(v)]) });
  }

  // ---- rows ----
  // A row whose line under its name is what, and whose help is more. parent: the row it belongs to.
  function ghRow(key, name, what, more, parent, ...kids) {
    const h = S.ctx.h, el = row(key, name, what, ...kids);
    el.querySelector('.rules-key').replaceWith(window.DASH_APP.ruleKey(S.ctx, `${S.d.repo}:${key}`, h('span', 'board-label', name), what + (more ? ` ${more}` : ''), what));
    if (parent) el.dataset.parent = parent;
    return el;
  }
  function pills(names) {
    const box = S.ctx.h('span', 'rules-ci-pills');
    box.append(...names.map((n) => S.ctx.h('span', 'rules-ci-pill', n)));
    return box;
  }
  function wfSelect(purpose, wf, off) {
    const h = S.ctx.h, sel = h('select', 'field board-select'), s = of(S.d.repo), known = s.list ? s.list.workflows : [];
    const opt = (value, text, no) => { const o = h('option', null, text); o.value = value; o.selected = value === wf; o.disabled = Boolean(no); sel.append(o); };
    sel.setAttribute('aria-label', NAME[purpose]); sel.dataset.act = `${G.ACTION[purpose]}-pick`; sel.disabled = off;
    opt('', 'Off');
    if (!known.some((w) => w.path === wf)) opt(wf, G.base(wf));
    known.forEach((w) => opt(w.path, G.base(w.path), w.error));
    sel.addEventListener('change', () => {
      const to = sel.value;
      sel.value = wf;  // another workflow is set only after its test run passed
      if (to) setupDialog(purpose, to, sel.dataset.act).show(); else send(G.ACTION[purpose], ['workflow', 'clear']);
    });
    return sel;
  }
  function setupRow(purpose, c, ok, what, more) {
    const h = S.ctx.h, repo = S.d.repo, job = jobOf(repo, purpose), s = of(repo), draft = s.data && s.data.draft;
    const st = STARTS.get(`${repo}|${purpose}`), v = G.rowOf(purpose, c, job, draft, Boolean(st && st.out)), kids = [];
    if (v.wf) kids.push(wfSelect(purpose, v.wf, v.busy));
    if (v.wf && s.listError) {
      kids.push(alertLine(`The menu does not show the other workflows, as they could not be read on GitHub: ${s.listError}`),
        button('Read again', 'btn-quiet', `${G.ACTION[purpose]}-list`, `${NAME[purpose]}: read the workflows again`, () => loadList(repo).then(() => draw(), () => draw())));
    }
    if (v.chip) kids.push(S.ctx.chip(...v.chip));
    if (v.steps.length) {
      const ul = h('ul', 'rules-suite-steps');
      ul.append(...v.steps.map(([label, state]) => {
        const li = h('li', 'rules-suite-step');
        li.append(S.ctx.chip(state, { ok: 'ok', running: 'info', failed: 'bad', waiting: 'quiet' }[state]), h('span', null, label));
        return li;
      }));
      kids.push(ul);
    }
    if (v.why) kids.push(alertLine(v.why));
    if (s.error) kids.push(alertLine(`Could not read how far the setup is: ${s.error}`));
    const runUrl = job && job.state === 'failed' && typeof job.url === 'string' && job.url.startsWith(`${S.d.repoUrl}/actions/runs/`) ? job.url : null;
    if (runUrl) {
      const a = h('a', 'btn btn-quiet', 'View failed run');
      a.href = runUrl; a.target = '_blank'; a.rel = 'noopener';
      kids.push(a);
    }
    const act = goAct(purpose);
    if (v.again) kids.push(button('Choose again', 'btn-quiet', `${act}-other`, `${NAME[purpose]}: choose again`, () => setupDialog(purpose, null, `${act}-other`).show()));
    const b = v.button || (st ? { label: 'Try again' } : null);  // a refused start keeps a button for its reason
    if (b) {
      const go = button(b.label, 'btn-primary', act, `${NAME[purpose]}: ${b.label.toLowerCase()}`, () => {
        if (st && !st.out) st.again();
        else if (b.act === 'again' && !G.redrafted(job, draft)) start(purpose, G.againArgs(job));
        else openRow(purpose);
      });
      if (st) go.dataset.focus = st.key;
      go.disabled = Boolean(b.off);
      kids.push(go);
    }
    if (!ok) kids.push(newer(false));
    return ghRow(G.ACTION[purpose], NAME[purpose], what, more, null, ...kids);
  }
  function rulesGithub(el, c) {
    if (!S.probe) leave(S.d.repo);
    if (!onGitHub()) return;
    const ok = G.known(c), rows = [];
    const put = (...r) => { rows.push(...r); el.append(...r); };
    put(setupRow('card', c, ok, 'A finished card runs this workflow on GitHub before it lands. If it fails, the card is fixed first.',
      'The card gives its place on the belt to another card while it waits. GitHub tests the card as it was built. If main moves in the meantime, the check after the push covers the two together.'));
    if (ok && c.cardChecksWorkflow) {
      const paths = c.cardChecksPaths, n = c.cardChecksWait;
      put(ghRow('card-checks-paths', 'Only for cards that change', 'A card that changes no other file lands without a GitHub run.', '', 'card-checks',
        paths.length ? pills(paths) : S.ctx.chip('Every card', 'quiet'),
        button('Choose folders', 'btn-quiet', 'card-checks-paths-pick', 'Only for cards that change: choose folders', () => foldersDialog(paths, 'card-checks-paths-pick'))));
      put(ghRow('card-checks-wait', 'Cards waiting on GitHub at once', 'More cards wait their turn. A waiting card uses no place on the belt.', '', 'card-checks',
        stepper('Cards waiting on GitHub at once', String(n), () => send('card-checks', ['wait', String(n - 1)]), () => send('card-checks', ['wait', String(n + 1)]), n > 1, n < 20)));
    }
    const names = G.pushNames(c, S.d.packPushCi), on = Boolean(c) && c.pushCi !== false, stuck = G.pushStuck(c, names);
    const cOn = choice('On', 'push-ci-on', 'Checks after a push: on', on, () => { if (!on) send('push-ci', ['on']); });
    const cOff = choice('Off', 'push-ci-off', 'Checks after a push: off', !on, () => { if (on) send('push-ci', ['off']); });
    put(ghRow('push-ci', 'Checks after a push', 'A release and an automatic merge wait until these checks pass on GitHub.', '', null,
      names.length ? pills(names) : S.ctx.chip('None', 'quiet'),
      button('Choose checks', names.length ? 'btn-quiet' : 'btn-primary', 'push-ci-pick', 'Checks after a push: choose checks', () => checksDialog(names, 'push-ci-pick')),
      names.length || stuck ? seg('Checks after a push', cOn, cOff) : null,
      stuck ? alertLine('On, but no check is chosen, so no release and no automatic merge can start. Choose a check, or choose Off.') : null,
      !ok ? newer(false) : names.length ? offLine(on, 'an automatic merge and a release wait for local tests only') : null));
    const fix = Boolean(c) && c.cardChecksRepair !== false;
    put(ghRow('card-checks-repair', 'Repair a failed check', 'When a check fails after a push, Conveyor files one fix card with the failed step and its log.',
      'After two fix cards in a row for the same check, it stops and asks you. It never runs a failed deployment again by itself.', 'push-ci',
      seg('Repair a failed check', choice('On', 'card-checks-repair-on', 'Repair a failed check: on', fix, () => { if (!fix) send('card-checks', ['repair', 'on']); }),
        choice('Off', 'card-checks-repair-off', 'Repair a failed check: off', !fix, () => { if (fix) send('card-checks', ['repair', 'off']); })), ok ? null : newer(false)));
    put(setupRow('deploy', c, ok, 'A release runs this workflow after the test suite and waits for it to pass.', ''));
    rows.forEach((r) => r.querySelectorAll('.rules-ctl :is(button, select)').forEach((b) => { if (ok) adminOnly(b); else b.disabled = true; }));
  }

  window.DASH_APP.part('rules-github', function (shared) {
    ({ S, ctl, row, seg, choice, stepper, send, post, button, draw, fbDirect, newer, offLine } = shared);
    return { rulesGithub, githubSeen };
  });
})();
