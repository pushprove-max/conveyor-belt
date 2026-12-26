// SPDX-License-Identifier: Apache-2.0
// Finish page renderer for the project wizard (parts/project-wizard.js): shows what was created,
// doctor faults with fixes and build readiness, open issues held count with a Queue link, and
// next-step links to Rules Setup Wizard and Plan built through CT_SHELL.addressOf().
// Loaded right after parts/project-wizard-create.js via DASH_PARTS in panels/index.js.
(() => {
  'use strict';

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

  function appendFaults(hEl, fillText, info, done) {
    if (!info.notReady) return;
    const msg = info.readiness && info.readiness !== 'ready'
      ? `This project is not ready to build (${info.readiness}).`
      : 'This project is not ready to build.';
    const banner = hEl('div', 'tracker-banner tracker-banner-bad', msg);
    banner.setAttribute('role', 'alert');
    done.append(banner);
    if (info.faults.length) {
      const ul = hEl('ul', 'pw-section');
      ul.dataset.act = 'pw-doctor-faults';
      info.faults.forEach((f) => {
        const li = hEl('li', 'board-from');
        fillText(li, f.fix ? `${f.issue} — Fix: ${f.fix}` : f.issue);
        ul.append(li);
      });
      done.append(ul);
    } else if (info.doctorReason) {
      done.append(fillText(hEl('p', 'board-from'), info.doctorReason));
    }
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

  function create(d) {
    const { ps, hEl, mkBtn, fillText, trackerForm, resetWizard, runRetry, machineData, W } = d;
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
      appendFaults(hEl, fillText, info, done);
      if (info.commitMessage) done.append(fillText(hEl('p'), info.commitMessage));
      if (info.commandsNotRun) {
        const note = hEl('div', 'tracker-banner tracker-banner-warn', "The project's own commands were not run.");
        note.setAttribute('role', 'status');
        note.dataset.act = 'pw-commands-not-run';
        done.append(note);
      }
      done.append(appendSummaryRows(hEl, info));
      appendHeld(hEl, info, ps, done, canOpen);
      const next = hEl('div', 'pw-inline-actions');
      // Only link into the project once the Board lists it (host.json registered or machine.repos has it).
      if (canOpen) {
        const rulesLink = navLink(hEl, 'Set up rules', 'btn btn-primary', 'pw-finish-rules', 'rules', 'setup', info.name, ps);
        const planLink = navLink(hEl, 'Open Plan', 'btn btn-quiet', 'pw-finish-plan', 'plan', null, info.name, ps);
        if (rulesLink) next.append(rulesLink);
        if (planLink) next.append(planLink);
      }
      if (job.state === 'failed') {
        next.append(mkBtn(W.retrying ? 'Retrying…' : 'Try again', 'btn-primary', 'pw-retry', 'Retry from the failed step', runRetry, W.retrying));
      }
      next.append(mkBtn('Add another project', 'btn-quiet', 'pw-another', 'Start the wizard again', () => resetWizard()));
      done.append(next);
      return done;
    }
    return { renderFinish };
  }

  window.DASH_APP.part('project-wizard-finish', () => ({ create }));
})();
