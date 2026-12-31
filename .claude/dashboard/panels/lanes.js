// SPDX-License-Identifier: Apache-2.0
// Lanes: the owner's worktrees beside the belt, for each project (record) of the host file. Its part: {records:
// [{repo, fast, research}], cardsError}; a lane is null when the host file names no folder for it, else {present, branch,
// ahead, subject, dirty, tracked, resetBlocked, run: {cli, startedAt, lastAt, active, topic} | null}, and fast also carries landing: the card
// that lands its change ({state: none | belt | waiting | blocked | landed, ...}), null when the cards were not read.
// Each lane is a card: its project's tag, the lane's name and state, its branch with the commits ahead of main and the
// files not committed each as a count of its own, and the command that applies to it now with Copy.
// A project with neither lane named says "No lanes set up" and the command that makes one, with Copy.
// A card that landed on an earlier day has no since: the lane says "on an earlier day", not a time.
(function () {
  const REASON_LINE = 100; // the most characters a blocked landing's reason line shows
  const n = (k, one, many) => `${k} ${k === 1 ? one : many}`;
  // A reason as the Board draws text: code in backticks as code spans, file paths linked in repoUrl.
  const fill = (ctx, el, s, repoUrl) => ctx.text.fill(el, s, repoUrl || null, new Set(), 'landing');
  // The landing's block: its chip line, and for a blocked one its reason's line too.
  function landing(l, ctx, cardsError, repo) {
    const x = l.landing, h = ctx.h, p = h('p', 'row-meta'), box = h('div', 'finding-sub lane-landing');
    box.append(p);
    // The reader's reason (it names files and internal parts) on tap only.
    if (!x) p.append(ctx.chip('Landing not read', 'warn'), h('span', null, `${n(l.ahead, 'commit', 'commits')} ahead of main`), ctx.tip(h('span', null, `The Board could not read the cards. ${ctx.retry}`), ctx.details(cardsError)), ctx.restartButton(`fast:${repo}`));
    else if (x.state === 'belt') p.append(ctx.chip('Landing: on the belt', 'info'), ...(x.card ? [h('code', 'lane-card-id', x.card)] : []), x.step === 'review' ? ctx.text.measure('Review', String(x.review ?? '—'), String(x.of ?? '—')) : h('span', null, x.step), ctx.since(x.since, ' in this step'));
    else if (x.state === 'waiting') {
      // Its reason a sentence in the Board's reason block (.why-block), under the chip, as a blocked one's.
      p.append(ctx.chip('Landing: waiting for your yes', 'warn'));
      const said = String(x.reason || '').trim();
      if (said) box.append(fill(ctx, h('p', 'reason why-block landing-reason'), said, x.repoUrl));
    }
    else if (x.state === 'blocked') {
      // Its reason as one line of its own, a sentence in the Board's reason block (.why-block), under the chip and
      // before the log ("Show output"): the reason's first line, cut; the whole on hover.
      const said = typeof x.reason === 'string' ? x.reason.trim() : '', first = said.split('\n')[0];
      const shown = !first ? 'no reason recorded' : first.length > REASON_LINE ? `${first.slice(0, REASON_LINE - 1)}…` : first;
      const why = fill(ctx, h('p', 'reason why-block landing-reason'), shown, x.repoUrl);
      if (said !== shown) why.title = said;
      p.append(ctx.chip('Landing: blocked', 'bad'));
      box.append(why);
    }
    else if (x.state === 'landed') p.append(ctx.chip('Landed', 'ok'), h('span', null, `${x.since ? `at ${ctx.clock(x.since)}` : 'on an earlier day'}; reset the lane to main before the next change`));
    else p.append(ctx.chip('Not landing', 'quiet'), fill(ctx, h('span'), `\`${LAND}\` starts it`));
    return box;
  }
  // Commits ahead of main have their own chip. A clean lane can be idle with commits ready to land.
  function laneStatus(l) {
    if (l.run?.active) return { word: 'Working', tone: 'ok' };
    if (typeof l.dirty === 'number' && l.dirty > 0) {
      return { word: 'Not committed', tone: 'quiet', detail: `${n(l.dirty, 'file', 'files')} changed, not committed` };
    }
    if (l.dirty === 0 && typeof l.ahead === 'number') {
      return { word: 'Idle', tone: 'quiet', detail: l.ahead > 0 ? l.subject : null };
    }
    return { word: 'Change not read', tone: 'warn' };
  }
  function status(l, head, li, ctx) {
    const h = ctx.h, run = l.run, { word, tone, detail } = laneStatus(l);
    let line = null;
    if (run?.active) {
      line = h('p', 'reason');
      line.append(fill(ctx, h('span'), `Working: ${run.topic || 'no prompt yet'}, last activity `), ctx.since(run.lastAt, ' ago'));
    } else if (detail) line = fill(ctx, h('p', 'reason'), detail);
    head.append(ctx.chip(word, tone));
    const meta = h('p', 'row-meta lane-branch');
    meta.append(h('span', null, 'Branch:'), l.branch ? h('code', null, l.branch) : h('span', null, 'none'));
    if (typeof l.ahead === 'number' && l.ahead > 0) meta.append(ctx.chip(`${n(l.ahead, 'commit', 'commits')} ahead of main`, 'ok'));
    if (typeof l.dirty === 'number' && l.dirty > 0) meta.append(ctx.chip(`${l.dirty} uncommitted`, 'warn'));
    if (run?.cli) meta.append(ctx.chip(run.cli, 'quiet'));
    if (run && !run.active) meta.append(h('span', null, 'last session'), ctx.since(run.lastAt, ' ago'));
    li.append(meta);
    if (line) li.append(line);
  }
  const MAKE = 'conveyor.sh lane fast create', LAND = 'conveyor.sh lane fast land', RESET = 'conveyor.sh lane fast reset';
  const RESEARCH = 'conveyor.sh lane research create';
  // The command that applies to a lane now (conveyor/commands/lane.sh), or null: a lane with no worktree, the command
  // that makes it; a Fast lane whose card landed, reset; one with commits ahead and no card landing them now, land.
  // Neither while a tracked file has a change (tracked): land and reset refuse one (lanehere, conveyor/lib/lane.sh).
  // Reset is also hidden when an untracked or ignored file collides with a path main tracks (resetBlocked: checkout -B
  // refuses to overwrite it). A lane read by a build machine with an older dashboard.sh has no tracked: its count of
  // all the files not committed (dirty) stands in. The lane's line says how many are not committed.
  function commandOf(name, l) {
    const fast = name === 'Fast lane', changed = typeof l.tracked === 'number' ? l.tracked : l.dirty;
    if (!l.present) return fast ? MAKE : RESEARCH;
    if (!fast || (typeof changed === 'number' && changed > 0)) return null;
    const st = l.landing ? l.landing.state : null;
    if (st === 'landed') return l.resetBlocked === true ? null : RESET;
    return typeof l.ahead === 'number' && l.ahead > 0 && st !== 'belt' && st !== 'waiting' ? LAND : null;
  }
  // The command as code, with Copy (ctx.copyActs) beside it.
  function command(cmd, ctx) {
    const box = ctx.h('div', 'lane-cmd');
    box.append(ctx.h('code', null, cmd), ctx.copyActs(cmd, 'Copy'));
    return box;
  }
  // Whether a lane card shows Open in Terminal: Fast lane or Research lane with a present worktree while terminals are enabled.
  const canOpenTerminal = (name, l, terminalsOn) => (name === 'Fast lane' || name === 'Research lane') && Boolean(l && l.present) && terminalsOn === true;
  const laneOpenKind = (name) => (name === 'Research lane' ? 'lane-research' : 'lane-fast');
  const laneHref = (name, repo) => `/terminal?open=${laneOpenKind(name)}&repo=${encodeURIComponent(String(repo))}`;
  function openLaneLink(ctx, name, repo) {
    const a = ctx.h('a', 'btn btn-primary lane-term-link', 'Open in Terminal');
    a.href = laneHref(name, repo);
    a.dataset.act = name === 'Research lane' ? 'open-research-lane' : 'open-fast-lane';
    a.target = '_blank';
    a.rel = 'noopener';
    return a;
  }
  function lane(name, repo, l, ctx, more) {
    const h = ctx.h, li = h('li', 'row finding-card lane-card');
    const head = h('div', 'row-main');
    head.append(h('span', name === 'Fast lane' ? 'chip chip-info' : 'chip chip-purple', name), ctx.tag(repo));
    li.append(head);
    li.dataset.lane = name;
    li.dataset.repo = repo;
    li.dataset.key = `${repo}:${name}`;
    if (!l.present) {
      head.append(ctx.chip('No worktree', 'quiet'));
      li.append(h('p', 'row-meta', `No ${name} worktree on the machine the dashboard runs on.`));
    } else more(li, head);
    const cmd = commandOf(name, l);
    if (cmd) li.insertBefore(command(cmd, ctx), li.querySelector(':scope > .lane-landing'));
    if (canOpenTerminal(name, l, ctx.terminalsOn())) {
      const acts = h('div', 'row-acts lane-acts');
      acts.append(openLaneLink(ctx, name, repo));
      head.append(acts);
    }
    return li;
  }
  // The rules, for their plain tests (dashboard-logic.lanes.test.mjs).
  window.DASH_APP.part('lanes-rules', () => ({ laneStatus, commandOf, canOpenTerminal, laneHref, MAKE, LAND, RESET, RESEARCH }));
  window.DASH_APP.panel({
    id: 'lanes',
    title: 'Lanes',
    help: [['.panel-head', 'afterend', 'A lane is a worktree of the project for work outside the belt.']],  // app.js, panel()
    size: 'small',
    tab: 'overview',
    order: 5,
    closed: true,
    projects: true,
    rows: 'all',  // every project's lanes, always all
    isEmpty: (d) => !Array.isArray(d.records) || d.records.length === 0,
    empty(el, ctx) { el.append(ctx.state('empty', 'No lanes set up', `Nobody set up a project on ${ctx.machine} yet. After you set one up, run ${MAKE} in its checkout to make its Fast lane.`)); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the lanes', message)); },
    render(el, d, ctx) {
      const h = ctx.h, ul = h('ul', 'rows lane-cards');
      for (const r of d.records) {
        const repo = String(r.repo);
        if (r.fast) ul.append(lane('Fast lane', repo, r.fast, ctx, (li, head) => {
          status(r.fast, head, li, ctx);
          const l = r.fast, open = typeof l.ahead === 'number' && l.ahead > 0;
          if (open) li.append(landing(l, ctx, d.cardsError, repo));
          // Its repository (the landing's repoUrl): the review's file paths link to their lines in it. The lane's output
          // drawn before stays the box it is (ctx.patch) while its text is the same, and open when it changed.
          const out = open && l.landing && l.landing.state === 'blocked' ? ctx.output(l.landing.tail, l.landing.card, null, null, l.landing.repoUrl) : null;
          if (out) li.append(out);
        }));
        if (r.research) ul.append(lane('Research lane', repo, r.research, ctx, (li, head) => status(r.research, head, li, ctx)));
        if (!r.fast && !r.research) {
          // A project whose record names no lane: not an error, and the command that makes one.
          const li = h('li', 'row finding-card lane-card'), head = h('div', 'row-main');
          head.append(ctx.tag(repo), ctx.chip('No lanes set up', 'quiet'));
          li.dataset.repo = repo; li.dataset.key = `${repo}:none`;
          li.append(head, h('p', 'row-meta', 'Run this in its checkout to make its Fast lane.'), command(MAKE, ctx));
          ul.append(li);
        }
      }
      // Drawn in place (#1940): each lane's card (by project and lane) stays the node it is, with its new text.
      ctx.patch(el, [ul]);
    },
  });
}());
