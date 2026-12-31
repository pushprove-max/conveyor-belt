// SPDX-License-Identifier: Apache-2.0
// Fix eligibility and split-part targeting shared by Needs you (panels/needs.js), /pulse (parts/units-actions.js)
// and Pulse (hooks/actions.ts parseFixes).
(() => {
  'use strict';
  // The block reasons with a fix Conveyor can run itself (docs/board.md, Needs you, which lists each): the reason's
  // start, the arguments the fix adds to retry after the issue, and what it does (its parts; n() is the issue as a new link). Each here is a kept patch that cannot
  // be used (card(), lib/card.sh): the issue is built again from nothing. A landing conflict has no Fix of its own: Retry already brings
  // the kept patch onto main in one session. A reason not here has no fix Conveyor can run, and shows no Fix. The Pulse pane reads this block in this form (hooks/actions.ts parseFixes).
const FIXES = [
  [/^(worktree: the kept patch of card \S+ could not be taken out of the worktree|review [0-9]+: the engine could not compare the port with the kept patch)/,
    ['--fresh'], (n) => ['Fix builds ', n(), ' again from nothing, without its kept work, which Conveyor cannot use. That work moves to kept-dropped/ in the state folder.']],
];
  const fixOf = (c) => (c.issue > 0 && typeof c.reason === 'string' ? FIXES.find(([re]) => re.test(c.reason)) || null : null);
  const target = (c) => (c.issue === 0 && typeof c.card === 'string' && c.card ? c.card : String(c.issue));
  const isPart = (c) => c.issue === 0 && window.DASH_APP.text.splitPart(c.name);
  const hasFresh = (c) => isPart(c) && c.waitsOn === null;
  // The Foreman's note on a blocked card (foreman/note.sh): a non-empty note while its session lives.
  // foremanHas: the Foreman works on the card (a note that is not a question to the owner).
  const foremanOf = (c) => (c && c.foreman && typeof c.foreman === 'object' && typeof c.foreman.note === 'string' && c.foreman.note.trim() ? c.foreman : null);
  const foremanHas = (c) => { const f = foremanOf(c); return !!f && f.ask !== true; };
  const retriedOf = (d) => (Array.isArray(d?.retried) ? d.retried : []).filter((x) => x && typeof x.card === 'string');
  const givenOf = (d) => new Set(retriedOf(d).map((x) => `${x.repo}\n${x.card}`));
  const isGiven = (given, c) => given.has(`${c.repo}\n${c.card}`);
  // A blocked card (including a failed push row) belongs to Foreman has it while it has a work note and was not given back.
  const foremanOwned = (c, given) => !isGiven(given, c) && foremanHas(c);
  // Cover the interval between POST acceptance and the next shared panel.
  const sending = new Map();
  const pushKey = (repo, card) => repo + '/' + card;
  function sentPush(repo, card) {
    sending.set(pushKey(repo, card), new Date().toISOString());
  }
  function pushOwner(c, given) {
    if (!c.push || c.fix?.state !== 'blocked') return null;
    const key = pushKey(c.repo, c.fix.card);
    const note = given && isGiven(given, c) ? null : c.foreman;
    const local = sending.get(key);
    if (local && [c.pushAskedAt, c.pushAnsweredAt, note?.since].some(at => Date.parse(at) >= Date.parse(local))) {
      sending.delete(key);
    }
    const sent = sending.get(key) || c.pushAskedAt;
    if (note?.ask) return null;
    const answered = note && (!sent || Date.parse(note.since) >= Date.parse(sent));
    const since = answered ? note.since : sent;
    return since ? 'With the Foreman since ' + window.DASH_APP.text.clock(since) : null;
  }
  function pushFailures(c) {
    const files = c.failedChecks || [];
    const last = new Map();
    let file = files.length === 1 ? files[0] : null;
    for (const line of (c.excerpt || '').split('\n')) {
      if (line.startsWith('== ')) file = line.slice(3);
      else if (file && window.DASH_APP.text.FAILLINE.test(line)) last.set(file, line);
    }
    return files.map(name => [name, last.get(name) || 'No failure line in the log excerpt']);
  }
  function pushActions(c) {
    if (c.fix?.state !== 'blocked') return [['push-now', 'Push now', 'n', []]];
    return [['retry', 'Retry the fix', 'r', [c.fix.card]], ['retry-fresh', 'Start the fix over', 'f', [c.fix.card]],
      ['ask-push', 'Ask the Foreman', 'a', [c.fix.card]]];
  }
  function poolAlertRow(alert, ctx, isAdmin) {
    const h = ctx.h;
    const box = h('div', 'banner-bad needs-pool-alert');
    box.dataset.poolAlert = alert.cli;
    box.setAttribute('role', 'alert');
    const title = h('div', 'needs-pool-alert-head');
    title.append(h('strong', null, `${alert.cliName} pool has no usable account on ${alert.hostLabel}: `), h('span', null, `${alert.summary}.`));
    if (alert.earliestRecovery) {
      title.append(' ', h('span', 'needs-pool-recovery', `Earliest recovery: ${alert.earliestRecovery}.`));
    }
    if (alert.runningClis.length) {
      title.append(' ', h('span', null, `${alert.runningClis.join(', ')} cards continue running.`));
    }
    box.append(title);
    const acts = h('div', 'needs-pool-acts');
    if (isAdmin && window.CT_CLI_SIGNIN?.open) {
      const openFromNeeds = (intent, account, from) => {
        const healthClis = window.DASH_APP.use?.('health-clis', {});
        const healthData = window.DASH_APP.partData?.('health');
        window.CT_CLI_SIGNIN.open({
          cli: alert.cli,
          intent,
          account,
          hostName: alert.hostLabel,
          existingNames: healthClis.existingNames ? healthClis.existingNames(healthData) : {},
          from,
          onSuccess: () => {
            healthClis.clearAcctCache?.();
            window.DASH_APP.refresh?.();
          },
        });
      };
      const signBtn = h('button', 'btn btn-primary', alert.canAddBackup ? `Sign in to ${alert.cliName} (${alert.signInAccount})` : `Sign in to ${alert.cliName}`);
      signBtn.type = 'button';
      signBtn.dataset.act = `needs-signin-${alert.cli}`;
      signBtn.addEventListener('click', () => openFromNeeds('reauth', alert.signInAccount, signBtn));
      acts.append(signBtn);
      if (alert.canAddBackup) {
        const addBtn = h('button', 'btn', `+ Add backup ${alert.cliName} account`);
        addBtn.type = 'button';
        addBtn.dataset.act = `needs-add-backup-${alert.cli}`;
        addBtn.addEventListener('click', () => openFromNeeds('add', null, addBtn));
        acts.append(addBtn);
      }
    }
    const link = h('a', 'btn btn-quiet', 'View all CLI accounts');
    link.href = 'index.html?tab=overview&view=health';
    link.dataset.act = `needs-view-accounts-${alert.cli}`;
    link.addEventListener('click', (e) => {
      if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      if (typeof ctx.goTo === 'function') ctx.goTo('health', { view: 'health' });
      else if (typeof ctx.setTab === 'function') ctx.setTab('overview', true, { view: 'health' });
    });
    acts.append(link);
    box.append(acts);
    return box;
  }
  window.DASH_APP.needActions = { FIXES, fixOf, target, isPart, hasFresh, foremanOf, foremanHas, retriedOf, givenOf, isGiven, foremanOwned, sentPush, pushOwner, pushActions, pushFailures, poolAlertRow };
})();
