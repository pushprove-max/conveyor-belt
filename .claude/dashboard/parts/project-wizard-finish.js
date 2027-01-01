// SPDX-License-Identifier: Apache-2.0
// Finish page renderer for the project wizard (parts/project-wizard.js): shows what was created,
// build readiness, what is still to do with fixes, open issues held count with a Queue link, and
// next-step links to Rules Setup Wizard and Plan built through CT_SHELL.addressOf().
// Loaded right after parts/project-wizard-create.js via DASH_PARTS in panels/index.js.
(() => {
  'use strict';

  let app = null;
  window.DASH_APP.core((given) => { app = given; return {}; });

  function navLink(hEl, label, cls, act, dest, sub, project, ps) {
    const addr = window.CT_SHELL && typeof window.CT_SHELL.addressOf === 'function'
      ? window.CT_SHELL.addressOf
      : null;
    const href = ps.finishLinkHref(window.location.href, dest, sub, project, addr);
    if (!href) return null;
    const a = hEl('a', cls, label);
    a.href = href;
    a.dataset.act = act;
    a.addEventListener('click', (e) => {
      if (e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      window.history.pushState(null, '', e.currentTarget.href);
      window.dispatchEvent(new window.PopStateEvent('popstate'));
    });
    return a;
  }

  function appendSummaryRows(hEl, info) {
    const list = hEl('dl', 'pw-review-list');
    const row = (k, v) => { if (v) list.append(hEl('dt', 'tracker-label', k), hEl('dd', 'board-from', v)); };
    row('Project name', info.name);
    row('Folder', info.folder);
    row('Repository', info.repo);
    row('Tracker', info.tracker);
    return list;
  }

  function appendNotReady(hEl, info, done) {
    if (!info.notReady) return;
    const msg = info.readiness && info.readiness !== 'ready'
      ? `This project is not ready to build (${info.readiness}).`
      : 'This project is not ready to build.';
    const banner = hEl('div', 'tracker-banner tracker-banner-bad', msg);
    banner.setAttribute('role', 'alert');
    done.append(banner);
  }

  const LINE_TONES = { missing: 'bad', warning: 'warn', note: 'quiet' };

  function appendTodo(hEl, chipEl, setFilled, info, done) {
    if (!info.todo.length) return;
    const ul = hEl('ul', 'pw-section pw-todo');
    ul.dataset.act = 'pw-still-to-do';
    info.todo.forEach((t) => {
      const li = hEl('li', 'board-from');
      const said = hEl('span');
      setFilled(said, t.fix ? `${t.issue} — Fix: ${t.fix}` : t.issue);
      li.append(chipEl(t.kind, LINE_TONES[t.kind]), ' ', said);
      ul.append(li);
    });
    done.append(hEl('h5', 'board-head', 'Still to do'), ul);
  }

  function appendHeld(hEl, info, ps, done, canOpen) {
    const row = hEl('div', 'pw-inline-actions');
    if (info.heldCount !== null) {
      const noun = info.heldCount === 1 ? 'issue is' : 'issues are';
      row.append(hEl('p', 'board-from', `${info.heldCount} open ${noun} held.`));
      if (canOpen && info.heldCount > 0) {
        const qLink = navLink(hEl, 'View held issues in Queue', 'btn btn-quiet', 'pw-finish-queue', 'queue', 'board', info.name, ps);
        if (qLink) row.append(qLink);
      }
    } else {
      row.append(hEl('p', 'board-from', 'Open issues start held until you release them.'));
      if (canOpen) {
        const qLink = navLink(hEl, 'Open Queue', 'btn btn-quiet', 'pw-finish-queue', 'queue', 'board', info.name, ps);
        if (qLink) row.append(qLink);
      }
    }
    done.append(row);
  }

  function appendSkeleton(hEl, info, done, canOpen) {
    if (!info.skeleton) return;
    const { number, ref, url, local } = info.skeleton;
    // The Board's own data can still lack a project this new, and issueLink() needs its tracker type to open the drawer.
    if (local) window.DASH_LOCAL_ISSUES.setTrackerType(info.name, 'local');
    const link = app.issueLink({ issue: number, issueKey: ref, url, repo: local && canOpen ? info.name : '' });
    const line = hEl('p', 'board-from');
    line.dataset.act = 'pw-finish-skeleton';
    line.append('Release ', link, ' first. It sets up the project skeleton. Let it land before you release other issues.');
    done.append(line);
  }

  const STEP_LABELS = {
    check: 'Check repository and tools',
    mkdir: 'Create project folder',
    copy: 'Prepare project files',
    'first-commit': 'Create first commit',
    repository: 'Create repository',
    push: 'Push first commit',
    clone: 'Clone repository',
    credential: 'Save tracker credential',
    setup: 'Configure project',
    preset: 'Apply preset',
    commit: 'Commit Conveyor pack',
    doctor: 'Verify project',
    skeleton: 'File the skeleton issue',
    'board-copy': 'Copy to this machine',
    'board-plugin': 'Turn on the Conveyor plugin',
  };

  // The Board's own last step: the title of its Try again, and what the finish page says until the step is done.
  const BOARD_STEPS = {
    'board-copy': ['Copy the project to this machine again', 'A Foreman cannot start here until the copy to this machine succeeds.'],
    'board-plugin': ['Turn on the Conveyor plugin again', 'A Claude Code Foreman cannot start here until the Conveyor plugin is on.'],
  };

  // The refusals of _pa_check_machine() (conveyor/lib/projectreview.sh), which the steps check and setup run. Matched from
  // their first word: a folder's name in another reason can hold the rest.
  // A job that an older engine refused keeps that engine's text, which ends before the instructions in parentheses.
  const COMPAT_REFUSAL_RE = /^the (?:machine's Conveyor|Board) .+: update Conveyor first(?: \(.+\))?$/;

  function stepTone(state) {
    return state === 'done' ? 'ok' : state === 'failed' ? 'bad' : state === 'running' ? 'info' : 'quiet';
  }

  function stepViewModel(s) {
    const name = s && typeof s.name === 'string' ? s.name : '';
    const state = s && typeof s.state === 'string' && s.state ? s.state : 'waiting';
    const rawLine = s && typeof s.lastLine === 'string' ? s.lastLine : '';
    const trimmedLine = rawLine.trim();
    const reason = s && typeof s.reason === 'string' ? s.reason.trim() : '';
    // projectadd.sh mirrors the failure reason into lastLine when lastLine is empty; show the refusal once.
    const fullOutput = trimmedLine && trimmedLine === reason ? '' : rawLine;
    const preview = fullOutput.replace(/\s*\r?\n\s*/g, ' ').trim();
    const showCopy = state === 'failed' && Object.hasOwn(BOARD_STEPS, name);
    const showUpdate = state === 'failed' && !showCopy && COMPAT_REFUSAL_RE.test(reason);
    return {
      name,
      state,
      tone: stepTone(state),
      label: STEP_LABELS[name] || name,
      reason,
      fullOutput,
      preview,
      showUpdate,
      showCopy,
    };
  }

  function stepsViewModels(steps) {
    return (Array.isArray(steps) ? steps : []).map(stepViewModel);
  }

  // A name that the step check refuses, before the job makes anything: on the Board already (_pa_check_host_name() in
  // conveyor/lib/projectadd.sh), or a repository of that name is there (_pa_step_check(), _pa_check_github_home()).
  const NAME_TAKEN_RE = /^(record name '.+' is already taken in |repository .+ already exists(;| on |$))/;

  // The failed step can come from an answer of the step Project. An old engine is not an answer.
  function canChangeAnswers(job) {
    if (job?.state !== 'failed') return false;
    const vm = stepsViewModels(job.steps).find((s) => s.state === 'failed');
    if (vm?.name === 'setup') return !vm.showUpdate;
    return vm?.name === 'check' && NAME_TAKEN_RE.test(vm.reason);
  }

  function setupTailKey(job, W, ps, machine) {
    if (!job) return 'none';
    if (ps.showFinishPage(job)) {
      const canOpen = ps.canOpenFinishLinks(job, job.name, machine);
      return `finish:${job.state}:${job.registered === false ? 0 : 1}:${job.registrationPending ? 1 : 0}:${job.registrationError || ''}:${canOpen ? 1 : 0}:${W.retrying ? 1 : 0}:${ps.copyMissing(job) ? 1 : 0}`;
    }
    if (job.state === 'failed') {
      return `failed:${ps.credentialPending(job) ? 1 : 0}:${W.retrying ? 1 : 0}:${canChangeAnswers(job) ? 1 : 0}`;
    }
    return `state:${job.state || ''}`;
  }

  // The place in el's text that is `chars` characters from its start, or its end when the text is shorter.
  function textPoint(el, chars) {
    const walk = document.createTreeWalker(el, window.NodeFilter.SHOW_TEXT);
    let last = null, left = chars;
    while (walk.nextNode()) {
      last = walk.currentNode;
      if (left <= last.length) return [last, left];
      left -= last.length;
    }
    return last ? [last, last.length] : [el, 0];
  }

  // Where a selection of the characters `from` to `to` of the text `was` is in the text `now`, as [start, end]. `to` is
  // Infinity when the selection goes on after this text. A selected character at the start or the end that both texts
  // share stays selected: "Set" of "6. Set up" is still "Set" in "Set up". In the part that changed, the selection
  // keeps its place, or moves back when the new part is too short for it. It never gets longer, but for new text
  // between two selected characters that stay.
  function selectionAfter(was, now, from, to) {
    const short = Math.min(was.length, now.length);
    let head = 0, tail = 0;
    while (head < short && was[head] === now[head]) head += 1;
    while (tail < short - head && was[was.length - 1 - tail] === now[now.length - 1 - tail]) tail += 1;
    const last = Math.min(to, was.length), partEnd = now.length - tail;
    const end = to > was.length - tail ? last + now.length - was.length : Math.min(to, partEnd);
    if (from < head) return [from, end];
    return [Math.max(head, end - (last - from), from < partEnd ? from : 0), end];
  }

  // Runs draw(), which can write any text in root, and keeps the user's text selection. New text in an element drops
  // the end of a selection that is in it, so each end that moved is put back at its place (selectionAfter) in the text
  // of the innermost element around it that is still in the page.
  function keepSelection(root, draw) {
    const sel = window.getSelection();
    if (!sel || sel.isCollapsed) { draw(); return; }
    const ends = () => [[sel.anchorNode, sel.anchorOffset], [sel.focusNode, sel.focusOffset]];
    const range = sel.getRangeAt(0);
    const forward = range.startContainer === sel.anchorNode && range.startOffset === sel.anchorOffset;
    // The count of characters in el before a place, or `outside` when the place is not in el.
    const charsTo = (el, node, offset, outside) => {
      if (!el.contains(node)) return outside;
      const before = document.createRange();
      before.setStart(el, 0);
      before.setEnd(node, offset);
      return before.toString().length;
    };
    const places = ends().map(([node, offset], i) => {
      const around = [];
      for (let el = node; el && root.contains(el); el = el.parentNode) {
        if (el.nodeType !== 1) continue;
        around.push({
          el, was: el.textContent,
          from: charsTo(el, range.startContainer, range.startOffset, 0),
          to: charsTo(el, range.endContainer, range.endOffset, Infinity),
        });
      }
      return { node, offset, around, side: (i === 0) === forward ? 0 : 1 };
    });
    draw();
    const now = ends();
    const moved = places.map(({ node, offset }, i) => now[i][0] !== node || now[i][1] !== offset);
    if (!moved.includes(true)) return;
    sel.setBaseAndExtent(...places.flatMap(({ node, offset, around, side }, i) => {
      const kept = moved[i] && around.find(({ el }) => el.isConnected);
      if (!kept) return [node, offset];
      return textPoint(kept.el, selectionAfter(kept.was, kept.el.textContent, kept.from, kept.to)[side]);
    }));
  }

  function create(d) {
    const { ps, hEl, mkBtn, chipEl, textField, fillText, trackerForm, resetWizard, runRetry, changeAnswers, machineData, W } = d;

    // text: what a command or the server said, so a "[likely]" in it (a folder's name) stays as it is.
    function setFilled(el, text) {
      if (el.dataset.raw === text) return;
      el.dataset.raw = text;
      el.replaceChildren();
      app.fill(el, text, null, new Set(), 'notes', false, undefined, true);
    }

    function setReason(el, reason) {
      setFilled(el, reason || '');
      app.setHidden(el, !reason);
    }

    function setOut(btn, vm) {
      const empty = !vm.preview;
      setFilled(btn, vm.preview);
      app.tip(btn, empty ? '' : [vm.fullOutput], true);
      if (btn.disabled !== empty) btn.disabled = empty;
      // The tip's title is the whole output as plain text, with no backticks.
      app.setAttr(btn, 'aria-label', empty ? `${vm.label}: no output` : `${vm.label} output: ${btn.title}`);
    }

    // action: what runRetry() does. Its key is the button's focus and its feedback, which stays on it when the page is
    // drawn again.
    function jobBtn(label, act, action, title) {
      const key = `pw:${action}`;
      const rb = mkBtn(label, 'btn-primary', act, title, () => runRetry(rb, action), W.retrying);
      rb.dataset.focus = key;
      window.ACT_FEEDBACK?.apply?.(rb, key);
      return rb;
    }
    const retryBtn = () => jobBtn('Try again', 'pw-retry', 'retry', 'Retry from the failed step');

    function updateBtn() {
      const ub = mkBtn('Update Conveyor', 'btn-primary btn-sm', 'pw-update-conveyor', 'Open the Conveyor Update dialog', () => {
        window.DASH_APP?.update?.openModal?.('overview', ub);
      });
      return ub;
    }

    function setStepAct(actEl, vm) {
      const kind = vm.showUpdate ? 'update' : vm.showCopy ? 'copy' : '';
      if ((actEl.dataset.kind || '') !== kind) {
        actEl.dataset.kind = kind;
        actEl.replaceChildren();
        if (kind === 'update') actEl.append(updateBtn());
        if (kind === 'copy') actEl.append(jobBtn('Try again', 'pw-copy-retry', 'copy', BOARD_STEPS[vm.name][0]));
      }
      app.setHidden(actEl, !kind);
    }

    function jobStepItem(vm) {
      const li = hEl('li', `pw-job-step pw-job-${vm.state}`);
      li.dataset.step = vm.name;
      li.dataset.state = vm.state;
      const head = hEl('div', 'pw-job-head');
      head.append(chipEl(vm.state, vm.tone), hEl('strong', 'pw-job-name', vm.label));
      const outBtn = hEl('button', 'pw-job-out');
      outBtn.type = 'button';
      const reasonEl = hEl('div', 'tracker-banner tracker-banner-bad pw-job-reason');
      reasonEl.setAttribute('role', 'alert');
      const actEl = hEl('div', 'pw-job-act');
      li.append(head, outBtn, reasonEl, actEl);
      setOut(outBtn, vm);
      setReason(reasonEl, vm.reason);
      setStepAct(actEl, vm);
      return li;
    }

    function patchStepItem(li, vm) {
      const nextCls = `pw-job-step pw-job-${vm.state}`;
      if (li.className !== nextCls) li.className = nextCls;
      if (li.dataset.state !== vm.state) {
        li.dataset.state = vm.state;
        const chip = li.querySelector('.pw-job-head > .chip'), next = chipEl(vm.state, vm.tone);
        chip.className = next.className;
        chip.replaceChildren(...next.childNodes);
      }
      setOut(li.querySelector('.pw-job-out'), vm);
      setReason(li.querySelector('.pw-job-reason'), vm.reason);
      setStepAct(li.querySelector('.pw-job-act'), vm);
    }

    function renderFinish(job) {
      const info = ps.finishSummary(job, trackerForm());
      const canOpen = ps.canOpenFinishLinks(job, info.name, machineData());
      const done = hEl('section', 'onboard-complete');
      const title = info.notReady
        ? `${info.name || 'Project'} is not ready to build`
        : `${info.name || 'Project'} is ready`;
      done.append(hEl('h4', 'board-head', title));
      if (info.registrationError) {
        const regErr = fillText(hEl('div', 'tracker-banner tracker-banner-bad'), info.registrationError);
        regErr.setAttribute('role', 'alert');
        done.append(regErr);
      } else if (info.pendingRegistration) {
        const adding = hEl('div', 'tracker-banner tracker-banner-warn', 'Adding it to the Board');
        adding.setAttribute('role', 'status');
        done.append(adding);
      }
      if (ps.canRegister(job)) {
        const row = hEl('div', 'pw-inline-actions');
        row.append(jobBtn('Add it to the Board', 'pw-register', 'register', 'Put this project on the Board'));
        done.append(row);
      }
      if (info.copyMissing) {
        const noCopy = hEl('div', 'tracker-banner tracker-banner-warn', BOARD_STEPS[ps.boardStep(job).name][1]);
        noCopy.setAttribute('role', 'status');
        noCopy.dataset.act = 'pw-finish-no-copy';
        done.append(noCopy);
      }
      appendNotReady(hEl, info, done);
      appendTodo(hEl, chipEl, setFilled, info, done);
      if (info.commitMessage) done.append(fillText(hEl('p'), info.commitMessage));
      if (info.commandsNotRun) {
        const note = hEl('div', 'tracker-banner tracker-banner-warn', "The project's own commands were not run.");
        note.setAttribute('role', 'status');
        note.dataset.act = 'pw-commands-not-run';
        done.append(note);
      }
      done.append(appendSummaryRows(hEl, info));
      appendHeld(hEl, info, ps, done, canOpen);
      appendSkeleton(hEl, info, done, canOpen);
      const next = hEl('div', 'pw-inline-actions');
      // Only link into the project once the Board lists it (host.json registered or machine.repos has it).
      if (canOpen) {
        const rulesLink = navLink(hEl, 'Set up rules', 'btn btn-primary', 'pw-finish-rules', 'rules', 'setup', info.name, ps);
        const planLink = navLink(hEl, 'Open Plan', 'btn btn-quiet', 'pw-finish-plan', 'plan', null, info.name, ps);
        if (rulesLink) next.append(rulesLink);
        if (planLink) next.append(planLink);
      }
      if (job.state === 'failed') next.append(retryBtn());
      next.append(mkBtn('Add another project', 'btn-quiet', 'pw-another', 'Start the wizard again', () => resetWizard()));
      done.append(next);
      return done;
    }

    function buildTailNodes(job) {
      if (!job) return [];
      if (ps.showFinishPage(job)) return [renderFinish(job)];
      if (job.state !== 'failed') return [];
      const out = [];
      if (ps.credentialPending(job)) {
        out.push(textField('Token (optional, only if needed to retry credential step)', W.retryToken, 'Paste token', 'pw-retry-token', null, (v) => { W.retryToken = v; }, 'password'));
      }
      const row = hEl('div', 'pw-inline-actions');
      row.append(retryBtn());
      out.push(row);
      if (canChangeAnswers(job)) {
        const cb = mkBtn('Change the answers', 'btn-quiet', 'pw-change-answers', 'Open the step Project with the answers of this job', () => changeAnswers(cb), W.retrying);
        cb.dataset.focus = 'pw:change';
        window.ACT_FEEDBACK?.apply?.(cb, 'pw:change');
        row.append(cb);
      }
      return out;
    }

    function patchStepsList(ol, steps) {
      const vms = stepsViewModels(steps);
      const existing = Array.from(ol.children).filter((el) => el.dataset && el.dataset.step);
      // A step added at the end keeps the items before it, with their focus.
      if (existing.length && existing.every((el, i) => el.dataset.step === vms[i]?.name)) {
        existing.forEach((el, i) => patchStepItem(el, vms[i]));
        ol.append(...vms.slice(existing.length).map(jobStepItem));
      } else {
        ol.replaceChildren(...vms.map(jobStepItem));
      }
      app.setHidden(ol, vms.length === 0);
    }

    function patchSetup(rootEl) {
      const job = W.job;
      if (!rootEl || !job) return false;
      const root = rootEl.querySelector('[data-pw="setup-root"]');
      if (!root) return false;
      const titleEl = root.querySelector('[data-pw="setup-title"]');
      const errEl = root.querySelector('[data-pw="setup-err"]');
      const noteEl = root.querySelector('[data-pw="setup-note"]');
      const metaEl = root.querySelector('[data-pw="setup-meta"]');
      const ol = root.querySelector('ol.pw-job-steps');
      const tailEl = root.querySelector('[data-pw="setup-tail"]');
      if (!titleEl || !errEl || !noteEl || !metaEl || !ol || !tailEl) return false;
      keepSelection(root, () => {
        app.setText(titleEl, job.state === 'done' ? 'Project added' : 'Set up');
        setReason(errEl, W.jobError || '');
        setReason(noteEl, W.jobNotice || '');
        app.setText(metaEl, `Job ${job.id}: ${job.state}`);
        patchStepsList(ol, job.steps);
        const nextTail = setupTailKey(job, W, ps, machineData());
        if (tailEl.dataset.key !== nextTail) {
          tailEl.dataset.key = nextTail;
          tailEl.replaceChildren(...buildTailNodes(job));
          window.ACT_FEEDBACK?.sync?.(tailEl);
        }
      });
      return true;
    }

    function bodySetup() {
      const job = W.job;
      const root = hEl('div', 'pw-section');
      root.dataset.pw = 'setup-root';
      const titleEl = hEl('h3', 'board-head', job && job.state === 'done' ? 'Project added' : 'Set up');
      titleEl.dataset.pw = 'setup-title';
      const errEl = hEl('div', 'tracker-banner tracker-banner-bad');
      errEl.dataset.pw = 'setup-err';
      errEl.setAttribute('role', 'alert');
      setReason(errEl, W.jobError || '');
      // What the CLI said about a retry that it did start.
      const noteEl = hEl('div', 'tracker-banner tracker-banner-warn');
      noteEl.dataset.pw = 'setup-note';
      noteEl.setAttribute('role', 'status');
      setReason(noteEl, W.jobNotice || '');
      root.append(titleEl, errEl, noteEl);
      if (!job) {
        root.append(hEl('p', 'tracker-hint', `Loading job ${W.jobId || ''}…`));
        return [root];
      }
      const metaEl = hEl('p', 'board-from', `Job ${job.id}: ${job.state}`);
      metaEl.dataset.pw = 'setup-meta';
      const ol = hEl('ol', 'pw-job-steps');
      const vms = stepsViewModels(job.steps);
      vms.forEach((vm) => ol.append(jobStepItem(vm)));
      ol.hidden = vms.length === 0;
      const tailEl = hEl('div', 'pw-section');
      tailEl.dataset.pw = 'setup-tail';
      tailEl.dataset.key = setupTailKey(job, W, ps, machineData());
      tailEl.append(...buildTailNodes(job));
      root.append(metaEl, ol, tailEl);
      return [root];
    }
    return { renderFinish, bodySetup, patchSetup, keepSelection };
  }

  window.DASH_APP.part('project-wizard-finish', () => ({ create, stepTone, stepViewModel, canChangeAnswers }));
})();
