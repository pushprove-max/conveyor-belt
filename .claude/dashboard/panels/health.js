// SPDX-License-Identifier: Apache-2.0
// Health: is the machinery running. Its part: {host: {name, reachable, error}, records | null (one per Conveyor
// record: repoUrl (its repository's https address, else null), snapshotAt (when its kept snapshot was made, by the Board's clock, or null), snapshotEvery (the seconds after snapshotAt that the live feed reads it again, or null), snapshotBuildP95 (the p95 of a snapshot build's seconds on its host, or null), loop, state (as its control record says: a loop it stops is off, not stopped), newest, stuck, unpushed, fullTest, pushing ({stale} while a push is in progress | null), pushError, pushFailingSince, lastPushAt, gh, diskFreeKb, cycles, flaky: [{case, count, issue, files, url}] | null, untimed: the last card test runs that recorded no test times, 0 when one did | null, split: {kept, wouldSplit: {cards, reviewed, go, fixes}, split} | null: the cards the rule Split large issues checked, report: {runner, format, path, env, args, option}, the pack's test.report | null, timesPlan: {kind: report | wrap | card | any, ...} | null (what Record test times would do), quarantined: [{line, field, time}] | null: the card records' lines set aside, unknownRecords: {count, newest, line} | null: the card records of a field or step the engine does not know, serviceOld: {commit, refused, project} | null: the machine's Conveyor runs another commit, whose check refuses the pack), limit | null (the
// usage-limit reading of this machine's own login: only its Codex reading and, with billing "api", its api block (the week's dollars against the weekly cap) show here), limitError,
// limits: [{repo, account (null: the default login), uses (build, review), pct, readAt, email}] | null (the weekly limit of each account the cards run on, as the build machine's guard reads it),
// accounts: {error, list: [{machine (null: this machine), name, email, usedPct, fiveHourPct, resetsAt, readAt (when its figures were read), error,
// usedFor: [what it is used for] | null, cards (a card runs on it; null: not known), others (the Rules tab can move its work to another account)}]} | null,
// stream: {live, heardAt, since, error, rebuilding?} | null (Conveyor's live stream; its age is alive.js's), update: {checkedAt, head, error, ahead, moved: {from, to, at,
// restart, restartFailed?} | null, install?} | null (the main checkout brought forward to origin/main; install: the
// plugin's install an installed Board runs from, which does not move the checkout), pluginBugs: [{repo, projects, count, file, url}] (the plugin
// problems each Foreman noted, their file, and the Board's copy of it)}.
// A row whose chip is a fault or a warning is failing: the failing rows come first, faults before warnings, each with
// one line of what to do next ("Next: …"); the rows that are fine fold into one "N checks fine" that opens to them,
// except rows marked alwaysShow (such as Conveyor update status rows), which stay visible with their Next line.
// A row is one plain line: a long or many-line text (a push's output) shows its first line, cut, and the whole under
// "Show output"; a one-line error shows a plain sentence of what failed, the raw line under "Raw error"; a wait given in
// seconds ("retry after 1022 s") reads "try again in 17 min".
const HEALTH_LINE = 100; // the most characters a row's text shows before the rest goes under "Show output"
const ACCOUNTS_DOC = 'https://github.com/pushprove-max/conveyor-belt/blob/main/conveyor/README.md#accounts'; // how an account is added to the host file
window.DASH_APP.panel({
  id: 'health',
  title: 'Health',
  size: 'small',
  tab: 'overview',
  order: 3,
  projects: true,  // filtered to one project, its record's checks and the limits of its accounts alone; the host, this machine's limit and the accounts stay the machine's
  rows: 'all',  // a figures panel: every check shows
  rowSelector: '.checks > dt',
  isEmpty: (d) => !d.host.name && !d.records && !d.limit && !d.conveyorUpdate,
  empty(el, ctx) { window.DASH_APP.use('health-tuning', {}).bare(ctx, el, ctx.state('empty', 'No health reading yet', 'This checkout names no Conveyor host, and the Board read no usage limit.')); },
  error(el, message, ctx) { window.DASH_APP.use('health-tuning', {}).bare(ctx, el, ctx.state('error', 'The Board could not read Health', message)); },
  render(el, d, ctx) {
    const h = ctx.h, rows = [], steps = window.DASH_APP.use('health-steps', {});  // a Next step's buttons (parts/health-steps.js)
    // A project's Last push row: Push landed and Push now as the Dashboard code row has them (below), armed apart from that row's and another project's.
    const lastPair = (r) => window.DASH_APP.pushPair?.(r, ctx, ctx.redraw, `last:${r.repo}`) || null;
    // When the first kept snapshot shown as new turns old (oldMs, parts/health-snap.js): tick draws the panel again then (an equal part that comes again draws nothing).
    let snapOldAt = Infinity;
    // A row: its label, its chip and what it says; next is what to do when it is failing or stays visible (alwaysShow).
    // A row's output ({ tail } in its detail) is drawn here (ctx.output); the panel is drawn in place (ctx.patch), so
    // the row's "Show output" of the draw before stays the box it is while its output is the same, and stays open when
    // its output changed. A row is keyed by its label (the second row of one label by its place after it).
    // A lazy output ({ tail, lazy: true }: a failing push's log) is drawn only while its box on the page is open: closed,
    // it is the box and its summary alone, and its open draws the panel again (as the Flaky tests box, #2628).
    const keys = new Map();
    const lazy = (x, key) => {
      const live = Array.from(el.querySelectorAll('dd')).find((n) => n.dataset.key === `dd:${key}`)?.querySelector(':scope > details.output');
      if ((live && live.open) || typeof x.tail !== 'string' || !x.tail.trim()) return ctx.output(x.tail, null, x.label || null, null);
      const det = h('details', 'output');
      det.dataset.card = '';  // as ctx.output's box of no card, so the drawn box after the open stays open (patch)
      det.append(h('summary', null, x.label || 'Show output'));
      det.addEventListener('toggle', () => { if (det.open) ctx.redraw(); });
      return det;
    };
    const check = (label, chip, ...detail) => {
      const dd = h('dd'), n = keys.get(label) || 0, key = n ? `${label}#${n}` : label;
      keys.set(label, n + 1);
      const shown = detail.flat().map((x) => (x && Object.prototype.hasOwnProperty.call(x, 'tail') ? (x.lazy ? lazy(x, key) : ctx.output(x.tail, null, x.label || null, null)) : x));
      dd.append(chip, ...shown.filter(Boolean).map((x) => (typeof x === 'string' ? h('span', 'detail', x) : x)));
      const dt = h('dt', null, label);
      dt.dataset.check = label;
      dt.dataset.key = `dt:${key}`; dd.dataset.key = `dd:${key}`;
      const row = { dt, dd, next: null };
      rows.push(row);
      return row;
    };
    // A text from the host as one plain line: whole when short, else its first line cut, with the whole under "Show output".
    const plain = (text) => {
      if (typeof text !== 'string' || !text.trim()) return [];
      const t = healthWaits(text.trim(), ctx);
      if (t.length <= HEALTH_LINE && !t.includes('\n')) return [t];
      const first = t.split('\n')[0];
      return [h('span', 'detail', first.length > HEALTH_LINE ? `${first.slice(0, HEALTH_LINE - 1)}…` : first), { tail: t }];
    };
    // An error from the host or git: one line is a plain sentence with the raw line under "Raw error" (healthError); several lines are a log, drawn as plain() draws it.
    const error = (text) => {
      if (typeof text !== 'string' || text.trim().includes('\n')) return plain(text);
      const e = healthError(text, ctx);
      return e ? [e.line, { tail: e.raw, label: 'Raw error' }] : [];
    };
    // One row of a Health list (a test case or file), in a review finding's row styles: its name, a chip of its count
    // and the issue filed for it (f) as a link when there is one on a line; what more it says (why) under it. The
    // name's file (file, the start of name) is code linked to the file in the record's repository (repo: its repoUrl,
    // else its issue's), and why is drawn as a review finding's text (ctx.text.fill).
    const item = (repo, name, file, count, f, why) => {
      const T = ctx.text, row = h('li', 'output-finding'), head = h('div', 'finding-head'), said = h('p', 'finding-text');
      const url = repo || T.repoOf(f);
      if (file && name.startsWith(file)) {
        const c = h('code', 'why-code', file), to = T.fileUrl(url, file);
        said.append(to ? T.linkTo(c, to, 'finding-file') : c, name.slice(file.length));
      } else said.append(name);
      head.append(said, ctx.chip(count, 'quiet'));
      if (typeof f.issue === 'number' && f.issue > 0) head.append(ctx.issueLink(f));
      row.append(head);
      if (why) row.append(T.fill(h('p', 'detail'), why, url, new Set(T.pathsIn(why)), 'finding'));
      return row;
    };
    // On one machine (host.local, #112) Conveyor runs here: the row is this machine's, read with no SSH. A host file
    // that does not read says why in its error, which names the field to correct.
    const here = d.host.local === true;
    const name = here ? `This machine${d.host.name ? ` (${d.host.name})` : ''}` : d.host.name || 'Build machine';
    if (d.host.reachable === true) check(name, ctx.chip(here ? 'Conveyor read' : 'Reachable', 'ok'), error(d.host.error));
    else if (d.host.reachable === false) check(name, ctx.chip(here ? 'No answer' : 'Unreachable', 'bad'), error(d.host.error)).next = here
      ? 'Conveyor on this machine did not answer in time. The Board asks again in about a minute.'
      : 'Check the build machine is on and this computer reaches it over SSH.';
    else check(name, ctx.chip('Not checked', 'warn'), error(d.host.error)).next = 'The Board checks it again in about a minute. Before that check, correct the host file as the error says.';
    // How old what the page shows is: dataRow below (it draws its own next step). The Board's feed is restarted from
    // this row, after its next step (ctx.restartButton, with what the host answered beside it); the head shows a
    // restart too only while its mark says the feed is at fault (app.js). With no stream to tell the data's age, the
    // row is the restart alone, named for it.
    const s = d.stream, data = check(s && typeof s === 'object' ? 'Age of the data on this page' : 'Board\'s feed', h('span'));
    data.dd.restart = ctx.restartButton();
    if (s && typeof s === 'object') dataRow(data.dd, s, ctx);
    else data.dd.append(data.dd.restart);
    // A stuck card; one waiting on a same-file card names that card's issue and where it is (blocked, queued).
    // A main-red fix card (issue 0) by its name, "Main is red (<commit>)", as health gives it.
    const ref = (x) => (typeof x.name === 'string' && x.name ? x.name : `#${x.issue}`);
    const stuck = (s) => (s.step === 'waiting' && s.waitsOn && typeof s.waitsOn === 'object'
      ? `${ref(s)} waiting on ${typeof s.waitsOn.issue === 'number' ? ref(s.waitsOn) : 'a card'}${s.waitsOn.state ? ` (${s.waitsOn.state})` : ''}`
      : `${ref(s)} in ${s.step}`);
    // A card whose engine or own process is stopped by a signal (its stuck entry's stopped, health): nothing retries
    // it, so its next step is the SIGCONT to each stopped process (stopped.pid, stopped.pids, stopped.own; for a stopped
    // engine also each stopped process under it, the record's engineStopped.pids: a wrapper left stopped holds the
    // card), not a retry.
    const stoppedSaid = (s, r) => {
      const st = s.stopped, own = st.own && typeof st.own === 'object' ? st.own : {};
      const eng = st.of === 'engine' && r.engineStopped && Array.isArray(r.engineStopped.pids) ? r.engineStopped.pids : [];
      const pids = [...new Set([st.pid, ...eng, ...(Array.isArray(st.pids) ? st.pids : []), own.pid, ...(Array.isArray(own.pids) ? own.pids : [])].filter(Number.isInteger))];
      return `${ref(s)}: ${st.of === 'engine' ? 'Conveyor\'s engine' : 'the card\'s process'} is stopped by a signal, and nothing retries it. `
        + `Send it SIGCONT${pids.length ? `: kill -CONT ${pids.join(' ')}` : ''}.`;
    };
    (d.records || []).forEach((r) => {
      const of = d.records.length > 1 ? ` (${r.repo})` : '';
      for (const action of ['start', 'push']) {
        const wait = r.dispatch?.[action];
        if (!Number.isFinite(wait)) continue;
        const p95 = r.dispatch[action + 'P95'];
        const count = r.dispatch[action + 'Count'];
        check(`Last ${action} wait${of}`, ctx.chip(`${wait} s`, 'quiet'));
        if (Number.isFinite(p95)) check(`95th percentile of ${action} waits${of}`, ctx.chip(`${p95} s`, p95 < 1 ? 'ok' : 'warn'),
          `Target under 1 s. Sample size ${count}.`);
      }
      if (r.recordError) {
        check(`Record server${of}`, ctx.chip('Stopped', 'bad'),
          ctx.text.fill(h('span', 'detail'), r.recordError, r.repoUrl || null, new Set(), 'why')).next =
          'Check the service log and restart the loop.';
      }
      const guard = window.DASH_APP.use('health-snap', {}).guardRow(r.guard);
      if (guard) check(`Usage guard${of}`, ctx.chip(guard.chip, 'quiet'), guard.text);
      // A loop its control record stops is not meant to run: it is off, not a fault. One meant to run with no
      // loop process is.
      const off = !r.loop && r.state === 'stopped';
      // A running loop that starts no new card while the card folder's free disk is under the floor (state(), conveyor/lib/control.sh).
      const low = r.loop && typeof r.state === 'string' && r.state.startsWith('paused: free disk');
      const loop = check(`Conveyor${of}`, low ? ctx.chip('Paused', 'warn') : r.loop ? ctx.chip('Running', 'ok') : off ? ctx.chip('Off', 'quiet') : ctx.chip('Stopped', 'bad'),
        low ? r.state : off ? 'not meant to run' : null, r.newest ? 'last step recorded' : 'no step recorded', r.newest ? ctx.since(r.newest, ' ago') : null);
      if (low) loop.next = 'Free space on the disk that holds the cards folder. Picks start again on their own once free space is over the floor.';
      if (!r.loop && !off) loop.next = `Start Conveyor again on ${ctx.machine}: its machine command starts every project.`;
      // The kept snapshot this view is read from (conveyor.sh snapshot), shown only when it is over a minute old and its next read (snapshotEvery, plus the time a build takes: parts/health-snap.js) is late, or while the builds since it
      // fail (snapshotFailed {since, error}), as `foreman status` says it (#2609: an hour-old snapshot showed the belt paused while it ran).
      const snapAt = typeof r.snapshotAt === 'string' ? Date.parse(r.snapshotAt) : NaN, sf = r.snapshotFailed, oldMs = window.DASH_APP.use('health-snap', {}).oldMs(r.snapshotEvery, r.snapshotBuildP95);
      if (sf && typeof sf === 'object' && typeof sf.error === 'string') {
        const said = `the snapshot could not be made since ${typeof sf.since === 'string' ? sf.since : 'an unknown time'}: ${sf.error}`;
        check(`Snapshot (state record of Conveyor)${of}`, ctx.chip('Failing', 'bad'), ctx.text.fill(h('span', 'detail'), said, r.repoUrl || null, new Set(), 'why')).next =
          `The Board shows the last snapshot that was made. Run conveyor.sh snapshot --fresh in the project's checkout on ${ctx.machine} to see the whole error.`;
      } else if (!Number.isNaN(snapAt) && Date.now() - snapAt > oldMs) {
        check(`Snapshot (state record of Conveyor)${of}`, ctx.chip('Old', 'warn'), 'made', ctx.since(r.snapshotAt, ' ago')).next =
          `Conveyor makes a new snapshot after each change. If it stays old, run conveyor.sh snapshot --fresh in the project's checkout on ${ctx.machine}: it says why the snapshot cannot be made.`;
      } else if (!Number.isNaN(snapAt)) snapOldAt = Math.min(snapOldAt, snapAt + oldMs);
      if (r.restartWait) {
        check(`Loop restart${of}`, ctx.chip('Waiting', 'warn'),
          ctx.text.fill(h('span', 'detail'), `The loop has waited more than 15 minutes to restart. It waits for ${r.restartWait}.`, r.repoUrl || null, new Set(), 'why'));
      }
      if (r.queueError) {
        check(`Issue queue${of}`, ctx.chip('Read failed', 'bad'),
          ctx.text.fill(h('span', 'detail'), r.queueError, r.repoUrl || null, new Set(), 'why')).next =
          "If GitHub's limit is used up, picks wait for the reset. Otherwise, ready cards can still start from the saved queue. Check the issue reader on the build machine.";
      }
      if (r.postCheckError) {
        check(`Checks after landing${of}`, ctx.chip('Stopped', 'bad'),
          ctx.text.fill(h('span', 'detail'), r.postCheckError, r.repoUrl || null, new Set(), 'why')).next =
          'See the service log for the cause. The next landing starts the checks again.';
      }
      // The machine's Conveyor runs an older commit, whose check refuses this project's pack: it does not run the project.
      const so = r.serviceOld;
      if (so && typeof so === 'object' && typeof so.commit === 'string') {
        check(`Conveyor's version${of}`, ctx.chip('Too old for the pack', 'bad'),
          plain(`Conveyor ${so.commit.slice(0, 12)} on ${ctx.machine} refuses the pack: ${so.refused || 'its check failed'}`)).next =
          `Run conveyor.sh install-service in the project's checkout on ${ctx.machine}. It starts Conveyor again on ${typeof so.project === 'string' && so.project ? `the project's commit ${so.project.slice(0, 12)}` : "the project's commit"}.`;
      }
      // Each Last push row with landed cards not pushed has the row's Push landed and Push now: the pair greys a button
      // that cannot work now and says why, so the row does not guess that from the push's state.
      const pair = r.unpushed?.length ? lastPair(r) : null;
      // A failing push: one line of how long and which check, its output under "Show output" (drawn when opened: lazy).
      if (r.pushing?.unknown) check(`Last push${of}`, ctx.chip('Unknown', 'warn'), plain(r.pushing.unknown));
      else if (r.pushFailingSince) {
        const e = r.pushError || {}, line = h('span', 'detail');
        line.append('Push failing for ', ctx.since(r.pushFailingSince, ''), typeof e.check === 'string' && e.check ? `: ${e.check} failed` : '');
        // A failed check's fix card (pushError.fix) that leaves the owner nothing to do (needsYou false) keeps it out of Needs you.
        // A landed fix is on main whatever needsYou says: the engine sets needsYou for it when Auto-push landed cards is off or
        // no loop runs. Only a running loop pushes it by itself (owed(), conveyor/lib/push.sh).
        const fx = e.fix && typeof e.fix === 'object' ? e.fix : null;
        check(`Last push${of}`, ctx.chip('Failing', 'bad'), line, { tail: e.reason, lazy: true }, pair).next = e.kind !== 'check'
          ? 'Conveyor tries it again by itself. If a retry fails, it shows in Needs you.'
          : fx && (fx.state === 'landed' || fx.needsYou !== true)
            ? (fx.state === 'landed' ? `Conveyor's fix card ${fx.card} landed. ${r.loop ? `Conveyor pushes it next if Auto-push landed cards is on. If it is off, ${steps.pushHow(pair) || 'use Push now'}.`
              : `Conveyor is not running, so it does not push it. To push it, ${steps.pushHow(pair) || 'use Push now'}.`}`
              : `Conveyor's fix card ${fx.card || 'for it'} is ${fx.state === 'queued' ? 'queued' : `at ${fx.state}`}. The push waits until a fix lands on main. When that card lands, Conveyor pushes if Auto-push landed cards is on. If it is off, ${steps.pushHow(pair) || 'use Push now'}.`)
            : 'It is in Needs you. The push waits until a fix lands on main, and Conveyor does not try it again before that.';
      } else if (r.unpushed?.length) {
        check(`Last push${of}`, ctx.chip(`${r.unpushed.length} not pushed`, 'warn'), 'oldest landed', ctx.since(r.unpushed[0].since, ' ago'), pair).next = `Conveyor pushes after each landing. If Auto-push landed cards is off, ${steps.pushHow(pair) || 'Push landed on the Overview tab pushes them'}.`;
      } else check(`Last push${of}`, ctx.chip('All pushed', 'ok'), r.lastPushAt ? 'pushed' : 'no push recorded', r.lastPushAt ? ctx.since(r.lastPushAt, ' ago') : null);
      if (r.stuck.length) {
        const halted = r.stuck.filter((s) => s && s.stopped && typeof s.stopped === 'object');
        check(`Stuck cards${of}`, ctx.chip(`${r.stuck.length} stuck`, 'bad'), plain(r.stuck.map(stuck).join(', '))).next = [...halted.map((s) => stoppedSaid(s, r)),
          ...(halted.length < r.stuck.length ? ["Conveyor stops a stuck session and tries it again by itself. If the session stays stuck, read the card's last step in On the belt."] : [])].join(' ');
      }
      // A dependency cycle: its issues wait on each other, so none of them is ever picked.
      if (Array.isArray(r.cycles) && r.cycles.length) check(`Dependency cycles${of}`, ctx.chip(`${r.cycles.length} cycle${r.cycles.length === 1 ? '' : 's'}`, 'bad'),
        plain(r.cycles.map((c) => c.map((n) => `#${n}`).join(' ↔ ')).join('; '))).next = "Break each cycle: take one issue off another's Depends on: line on GitHub.";
      // The cases that failed and then passed in the last 7 days (conveyor/lib/flaky.sh: when run again, or on main in a
      // file the card did not change): how many on the row's line, and under "Show output" one line a test file (item),
      // with Fix failures (flakyTests()), and its cases under it: each case's name, a chip of how many times, the issue
      // filed for it as a link when there is one, and Keep this case off (flakyOff()). A record from before the snapshot
      // gave them has none. A case listed only as kept off by an older entry (count 0) is the Tests page's, not one of
      // those 7 days. The row ends with a link to the Tests page with only its Flaky files shown.
      if (Array.isArray(r.flaky)) {
        const cases = r.flaky.filter((f) => f && typeof f.case === 'string' && typeof f.count === 'number' && f.count > 0);
        if (cases.length) {
          const det = h('details', 'output'), list = h('ul', 'output-findings flaky-list'), byFile = new Map();
          // A case is "<file>: <case>", or the file alone when the run named no case (conveyor/lib/testrun.sh notpassed).
          // It goes under each test file it counts for (files, lib/snapshot.sh: a runner's case under the runner and
          // the case file that defines it), or under its own file in a snapshot from before files.
          const live = Array.from(el.querySelectorAll('dd')).find((x) => x.dataset.key === `dd:Flaky tests${of}`)?.querySelector(':scope > details.output');
          const own = (f) => /^(.+?): /.exec(f.case)?.[1] ?? f.case;
          cases.forEach((f) => {
            const files = Array.isArray(f.files) && f.files.length && f.files.every((x) => typeof x === 'string' && x) ? f.files : [own(f)];
            new Set(files).forEach((file) => byFile.set(file, [...(byFile.get(file) || []), f]));
          });
          // Each keyed by its file or case: the panel is drawn in place (ctx.patch), each row the node it is. They are made only while its box
          // on the page (live) is open (#2628: closed, they froze the Overview); its first open draws the panel again (later draws keep the box).
          if (live && live.open) list.append(...Array.from(byFile, ([file, fs]) => {
            const li = item(r.repoUrl, file, file, `${fs.length} ${fs.length === 1 ? 'case' : 'cases'}`, {}), sub = h('ul', 'output-findings flaky-list');
            li.dataset.key = `flaky-file:${file}`;
            // Fix failures only where the Tests page has a failure to fix: one a card's test step added since the Test
            // history start (cards, lib/snapshot.sh); a push's, a nightly run's, a Board user's or a case that passed
            // on main (flakycard(): the card's verdict) is no failure Fix failures acts on.
            if (fs.some((f) => typeof f.cards === 'number' && f.cards > 0)) li.querySelector('.finding-head').append(flakyTests(r.repo, file, ctx));
            sub.append(...fs.map((f) => {
              const named = f.case !== own(f), c = item(r.repoUrl, named ? f.case.slice(own(f).length + 2) : 'No case named: the run named the file only', null, `${f.count} ${f.count === 1 ? 'time' : 'times'}`, f, FLAKY_SAID.get(`${r.repo} ${f.case}`));
              c.dataset.key = `flaky:${f.case}`;
              // flaky-off takes "<file>: <case>" only (dashboard_server_control.py): a file alone has no case to keep off.
              if (named) c.querySelector('.finding-head').append(flakyOff(r.repo, f, ctx));
              return c;
            }));
            li.append(sub);
            return li;
          }));
          det.append(h('summary', null, 'Show output'), list); det.addEventListener('toggle', () => { if (det.open && !det.querySelector(':scope > ul > li')) ctx.redraw(); });
          check(`Flaky tests${of}`, ctx.chip(`${cases.length} case${cases.length === 1 ? '' : 's'}`, 'warn'),
            `${cases.length === 1 ? '1 case' : `${cases.length} cases`} failed and then passed in the last 7 days`, det).next =
            ['Fix each case, or the fixture under it. If a case has an issue, fix the case through that issue.', ' ', flakyTests(r.repo, null, ctx)];
        } else check(`Flaky tests${of}`, ctx.chip('None', 'ok'), 'no case failed and then passed in the last 7 days');
      }
      // The project's last card test runs recorded no test times (untimed: how many; conveyor/lib/views.sh): its test
      // command prints no `TESTRUN sec` lines and no report of its runner was read. When setup found a runner whose report Conveyor cannot read now (report: the pack's test.report with
      // no format), the row names the runner and the report option that would give the times.
      if (typeof r.untimed === 'number' && r.untimed > 0) {
        const rp = r.report && typeof r.report === 'object' && typeof r.report.runner === 'string' && !r.report.format && typeof r.report.option === 'string' ? r.report : null;
        // With a plan from the engine (timesPlan: report, wrap, card or any), the row says what the plan does; with none
        // the Board knows, the row points at the README. Its button runs the plan (an admin's: the Board refuses a
        // member) and shows whenever the row does. After a Done it stays greyed while the same plan is drawn (of).
        const words = timesWords(r.timesPlan) || (rp
          ? `Add the report option ${rp.option} to the test command, then run setup again: Conveyor reads each test file's times from that report. The section "Test file times" in conveyor/README.md tells more.`
          : 'Add them to the test command: the section "Test file times" in conveyor/README.md tells how.');
        check(`Test times${of}`, ctx.chip('Not recorded', 'warn'),
          `the last ${r.untimed === 1 ? 'card test run' : `${r.untimed} card test runs`} recorded no test times${rp ? `; the test command runs ${rp.runner}, and Conveyor cannot read its output` : ''}`,
          steps.timesSaid(r.repo)).next = [words, ' ', steps.recordTimesButton(ctx, r.repo,
            JSON.stringify(r.timesPlan ?? null))];  // the plan alone: another untimed run does not make it a new plan
      }
      // The cards the rule Split large issues checked (split: {kept, wouldSplit, split}; conveyor/lib/views.sh SPLITM):
      // how many it kept and would split, and the first-review GO rate and fix rounds of each, side by side.
      const sp = r.split && typeof r.split === 'object' ? r.split : null;
      if (sp) {
        const grp = (g) => (g && typeof g === 'object' && typeof g.cards === 'number' ? g : { cards: 0, reviewed: 0, go: 0, fixes: 0 });
        const k = grp(sp.kept), w = grp(sp.wouldSplit), n = typeof sp.split === 'number' ? sp.split : 0;
        const rate = (g) => (g.reviewed ? `first-review GO ${Math.round((g.go / g.reviewed) * 100)}%, ${(g.fixes / g.reviewed).toFixed(2)} fix rounds` : 'no review yet');
        // Its GO rate counts as the metrics' first-review rate does (ownverdict, conveyor/jq/metrics.jq), and has the same tip (panels/metrics.js).
        // ctx.tip() sets data-tip with the title, so a tap opens the tip on a phone too.
        ctx.tip(check(`Split check${of} (excludes archived cards)`, ctx.chip(`${k.cards + w.cards + n} checked`, 'ok'),
          `kept ${k.cards} (${rate(k)}); would split ${w.cards} (${rate(w)})${n ? `; split into slices ${n}` : ''}`).dt,
        'A first review counts as passed when the judge accepted none of its findings.');
      }
      // The landed cards whose last lint line skipped a command for a missing tool (unchecked; conveyor/lib/views.sh):
      // that command checked nothing of their change. A count, as Split check is; none shows no row.
      if (typeof r.unchecked === 'number' && r.unchecked > 0) check(`Lint check${of}`, ctx.chip(`${r.unchecked} unchecked`, 'ok'),
        `${r.unchecked === 1 ? '1 card' : `${r.unchecked} cards`} landed with a lint command skipped for a missing tool`);
      // The card records' lines the record check set aside (quarantined: [{line, field, time}]; conveyor/lib/views.sh
      // check()): the loop reads on without them, and the owner decides what each was. A line the check accepts again
      // goes back by itself (putback()), so the next step keeps a right record in place for that. The next step is drawn
      // by ctx.text.fill, its file names as code spans: one sentence as a plain string kept its backticks (sentenceList).
      // Its line is a text-sentence-line, inline beside the Next label: a why-line is a block (ct-panels.css).
      const quarantined = Array.isArray(r.quarantined) ? r.quarantined.filter((q) => q && typeof q === 'object') : [];
      if (quarantined.length) check(`Records set aside${of}`, ctx.chip(`${quarantined.length} line${quarantined.length === 1 ? '' : 's'}`, 'warn'),
        plain(quarantined.map((q) => `line ${q.line}: ${q.field} refused, ${q.time}`).join('; '))).next = ctx.text.fill(h('span'),
        'Look at each line in `quarantined.jsonl` in the state folder: when the record is right, fix `conveyor/pylib/schema.py` and keep the line, as the next record check puts it back; when the writer is wrong, fix the writer, then remove the line from that file.', null, new Set(), 'text-sentence');
      // The card records the record check refused only for a field or step it does not know (unknownRecords: {count,
      // newest, line}; conveyor/lib/views.sh unknownrecs()): a newer engine wrote them, so they stay in the records.
      // The line is drawn whole, not cut as plain() cuts a long one: its end says why no action is needed.
      const unk = r.unknownRecords && typeof r.unknownRecords === 'object' && typeof r.unknownRecords.count === 'number' ? r.unknownRecords : null;
      if (unk && unk.count > 0 && typeof unk.line === 'string' && unk.line.trim()) {
        check(`Records of a newer engine${of}`, ctx.chip(`${unk.count} line${unk.count === 1 ? '' : 's'}`, 'ok'), unk.line.trim());
      }
      // Each Claude route (routes; conveyor/lib/control.sh routesnow()): the subscription login and the API proxy, each
      // in the state the last session on it found. A failed login is a warning while a fallback proxy works.
      const routes = r.routes && typeof r.routes === 'object' ? r.routes : null;
      if (routes) {
        const sub = routes.subscription && typeof routes.subscription === 'object' ? routes.subscription : {};
        const px = routes.proxy && typeof routes.proxy === 'object' ? routes.proxy : {};
        const covered = px.route === 'fallback' && px.state === 'works';
        // When each role uses the proxy, as its route (roles) sets it.
        const when = { fallback: 'when its subscription login fails', proxy: 'always', subscription: 'never' };
        const roles = px.roles && typeof px.roles === 'object' ? px.roles : {};
        const uses = ['builder', 'reviewer'].filter((r) => when[roles[r]]).map((r) => `the ${r} ${when[roles[r]]}`).join(', ');
        const route = (name, s, tones) => {
          const state = typeof s.state === 'string' && s.state ? s.state : 'not checked';
          const tone = tones[state] || 'quiet';
          const where = typeof s.baseUrl === 'string' ? (uses ? `${s.baseUrl}, ${uses}` : s.baseUrl) : null;
          const row = check(`Claude route: ${name}${of}`, ctx.chip(state.charAt(0).toUpperCase() + state.slice(1), tone), where,
            typeof s.at === 'string' ? ctx.since(s.at, ' ago') : null);
          return tone === 'quiet' || tone === 'ok' ? null : row;
        };
        const bad = covered ? 'warn' : 'bad';
        const subRow = route('subscription login', sub, { works: 'ok', expired: bad, 'not set': bad });
        if (subRow) subRow.next = px.state === 'not set'
          ? `Sign in again on ${ctx.machine}: run claude, then /login. Or run /conveyor-belt:setup to set a local API proxy as the fallback.`
          : `Sign in again on ${ctx.machine}: run claude, then /login.`;
        const pxRow = route('API proxy', px, { works: 'ok', fails: 'bad' });
        if (pxRow) pxRow.next = `Start the proxy on ${ctx.machine}, or set the host file's claudeProxy to a proxy that runs. The blocked card shows its error.`;
      }
      const tNames = { github: 'GitHub', gitlab: 'GitLab', 'azure-devops': 'Azure DevOps', linear: 'Linear', local: 'Local Markdown' };
      const tType = typeof r.trackerType === 'string' && r.trackerType ? r.trackerType : (r.trackerHealth && typeof r.trackerHealth.type === 'string' ? r.trackerHealth.type : 'github');
      const tName = tNames[tType] || tType;
      const th = r.trackerHealth && typeof r.trackerHealth === 'object' ? r.trackerHealth : null;
      const tOk = th ? !!th.ok : !!r.gh;
      const tReached = th && th.reached !== undefined ? th.reached : r.ghReached;
      const tWhy = th && typeof th.why === 'string' && th.why ? th.why : null;
      const tRate = th && th.rateLimit && typeof th.rateLimit === 'object' ? th.rateLimit : null;
      const tRateTxt = tRate
        ? (tRate.limited && typeof tRate.until === 'string' && tRate.until ? `Rate limited until ${tRate.until}`
          : typeof tRate.remaining === 'number' && typeof tRate.limit === 'number' ? `${tRate.remaining}/${tRate.limit} API pts left`
          : typeof tRate.remaining === 'number' ? `${tRate.remaining} API pts left`
          : null)
        : null;
      const cfgBtn = h('button', 'btn btn-quiet', 'Configure');
      cfgBtn.type = 'button';
      cfgBtn.dataset.act = `tracker-configure-${r.repo}`;
      cfgBtn.addEventListener('click', () => {
        if (ctx.setTab) ctx.setTab('rules', true, { view: 'rules', group: 'tracker', repo: r.repo });
      });
      if (!tOk) {
        const fixHint = tType === 'github' ? `Run gh auth login on ${ctx.machine}, or configure credentials.` : `Configure ${tName} credentials in Rules -> Issue tracker.`;
        check(`Issue tracker (${tName})${of}`, ctx.chip('Not signed in', 'bad'), tWhy || `${tName} cannot read or close issues`, tRateTxt, cfgBtn).next = fixHint;
      } else if (tReached === false) {
        check(`Issue tracker (${tName})${of}`, ctx.chip('Not reached', 'warn'), tWhy || `${tName} is configured, but the reach check failed`, tRateTxt, cfgBtn).next =
          `Check the network and credentials on ${ctx.machine}.`;
      } else if (tType !== 'local' && tRate && tRate.limited) {
        check(`Issue tracker (${tName})${of}`, ctx.chip('Rate limited', 'warn'), tRateTxt || `${tName} rate limit reached`, cfgBtn).next =
          `Wait until the rate limit resets on ${ctx.machine}.`;
      } else {
        const label = tType === 'local' ? 'Offline' : 'Reachable';
        const detail = tType === 'local' ? 'local Markdown storage' : tRateTxt || `${tName} ready`;
        check(`Issue tracker (${tName})${of}`, ctx.chip(label, 'ok'), detail, cfgBtn);
      }
      if (typeof r.diskFreeKb === 'number' && r.diskFreeKb < 10485760) check(`Disk${of}`, ctx.chip('Low', 'warn'), `${(r.diskFreeKb / 1048576).toFixed(1)} GB free for cards`).next =
        'Free space on the disk that holds the cards folder.';
    });
    const lim = d.limit;
    // The bar is drawn with a scale, so its change is a transform.
    const bar = (pct, says) => {
      const meter = h('span', 'meter'), fill = h('span', 'meter-fill');
      fill.style.transform = `scaleX(${Math.max(0, Math.min(100, pct)) / 100})`;
      meter.append(fill);
      meter.setAttribute('role', 'img');
      meter.setAttribute('aria-label', says);
      return meter;
    };
    // Text, not a button: `cap` takes a new cap, not "one lower", so a button built from the cap this draw read could
    // raise a cap changed since (on the Rules tab, in another window).
    const SLOW = 'lower cards at once on the Rules tab to slow it.';
    // A machine that pays by API (billing "api") has a week of dollars against its weekly spending cap, not a
    // percent. It shows first; the subscription reading shows beside it only when there is one.
    const api = lim && lim.billing === 'api' ? lim.api : null;
    if (api) {
      const capped = typeof api.limitUsd === 'number' && api.limitUsd > 0;
      const resets = typeof api.timeLeftSec === 'number' ? `resets in ${ctx.dur(api.timeLeftSec)}` : null;
      const partial = api.complete ? null : 'the Board did not read and price every request';
      if (typeof api.spentUsd !== 'number') {
        check('Weekly spend', ctx.chip('Not read', 'warn'), capped ? `the weekly cap is ${ctx.money(api.limitUsd)}, but the Board could not price the spend this week` : 'the Board could not price the spend this week, and there is no weekly cap', resets).next =
          'The Board prices it again in about a minute.';
      } else if (capped) {
        const usedPct = api.spentUsd / api.limitUsd * 100; // the spend a measure (ctx.text), its bar the share spent
        const spent = ctx.text.measure('Weekly cap spent', ctx.money(api.spentUsd), ctx.money(api.limitUsd), usedPct / 100);
        let pace = ctx.chip('Under pace', 'ok'), next = null;
        if (usedPct >= 100) { pace = ctx.chip('Over the cap', 'bad'); next = `Raise the weekly cap, or wait for the reset; ${SLOW}`; }
        else if (usedPct >= 90) { pace = ctx.chip('Nearly used up', 'bad'); next = `Raise the weekly cap, or wait for the reset; ${SLOW}`; }
        else if (typeof api.underUsd === 'number' && api.underUsd < 0) { pace = ctx.chip('Over pace', 'warn'); next = `At this pace the cap runs out before it resets; ${SLOW}`; }
        check('Weekly spend', pace, spent, resets, partial).next = next;
      } else {
        check('Weekly spend', ctx.chip('No cap set', 'quiet'), ctx.text.measure('Spent this week', ctx.money(api.spentUsd)), resets, partial);
      }
    }
    // An old reading says when it was read and how long ago ("from 9:00 AM, 6 h 00 min ago"):
    // its figures may no longer be true. Null for a newer one, or one with no time.
    const old = (iso) => {
      if (!ctx.text.oldReading(iso)) return null;
      const s = h('span', 'detail');
      s.append(`from ${ctx.clock(iso)}, `, ctx.since(iso, ' ago'));
      return s;
    };
    const OLD_NEXT = 'The Board reads it again by itself when the wait from the usage server ends. The reason is beside it. Until then, these figures stay this old.';
    // The 7-day limit of each account the cards run on, as the build machine's guard reads it (limits), never this
    // machine's own login: the cards can run on another account. One row for one account; with more (a project's
    // builder and reviewer accounts, or more projects), each row names its project and account.
    const limits = Array.isArray(d.limits) ? d.limits.filter((l) => l && typeof l === 'object') : [];
    const USES = { build: 'build and fix', review: 'reviews' };
    const AGAIN = 'Conveyor reads it again before its next pick.';
    limits.forEach((l) => {
      const who = l.account || 'default';
      const label = limits.length > 1 ? `Usage limit of ${l.repo}: ${who}` : 'Usage limit';
      const of = `account ${who}, ${l.email || 'no email recorded'}: ${(Array.isArray(l.uses) ? l.uses : []).map((s) => USES[s] || s).join(' and ')}`;
      // Beside a weekly spend (api), an account with no subscription reading shows no row, as with no accounts.
      if (typeof l.pct !== 'number') { if (!api) check(label, ctx.chip('Not read', 'warn'), 'no reading yet', of).next = AGAIN; return; }
      const meter = bar(l.pct, `${Math.round(l.pct)} percent of the 7-day limit used`);
      const pct = h('span', 'detail');
      pct.append(ctx.number(`used:${l.repo}:${who}`, l.pct, (v) => `${Math.round(v)}%`), h('span', null, ' of the 7-day limit used'));
      const age = old(l.readAt);
      let chip = ctx.chip('Fine', 'ok'), next = null;
      if (l.pct >= 90) { chip = ctx.chip('Nearly used up', 'bad'); next = `Wait for the reset, or ${SLOW}`; }
      else if (age) { chip = ctx.chip('Old reading', 'warn'); next = AGAIN; }
      check(label, chip, meter, pct, of, age).next = next;
    });
    // A record whose every role runs on an API route (its routes' subscription roles are none; routesnow() in
    // conveyor/lib/control.sh) has no usage limit: it is billed per token. Its row is a fine check, with the cost the
    // session logs give for today (limit.today) in place of a reading. limit.today counts only the sessions of the
    // Board's own project (dashboard_limit.py build reads its main and workspaces), the record on the host's main
    // (steered), so it is shown on that record's row alone, and only on one machine (host.local): with a build
    // machine apart, the cards ran there and this machine's logs do not hold their cost.
    const viaApi = (Array.isArray(d.records) ? d.records : []).filter((r) => r && r.routes && r.routes.subscription
      && Array.isArray(r.routes.subscription.roles) && !r.routes.subscription.roles.length);
    const today = lim && lim.today && typeof lim.today.spentUsd === 'number' ? lim.today.spentUsd : null;
    viaApi.forEach((r) => {
      check(limits.length || viaApi.length > 1 ? `Usage limit of ${r.repo}` : 'Usage limit', ctx.chip('Fine', 'ok'), 'API route: no usage limit (billed per token)',
        !lim || d.host.local !== true || r.steered !== true ? null : today === null ? `the session logs give no cost today for ${r.repo}`
          : `${ctx.money(today)} spent today on ${r.repo} on this machine, from the session logs`);
    });
    if (d.limitError && !api && (!lim || !viaApi.length || viaApi.length < d.records.length))
      check('Usage limit', ctx.chip('Not read', 'warn'), error(d.limitError)).next = 'The Board tries again when it refreshes usage.';
    else if (!limits.length && !api && !viaApi.length) check('Usage limit', ctx.chip('Not read', 'warn'), 'no reading').next = AGAIN;
    // Codex's quota is its own reading: it shows whether or not Claude's was read.
    if (lim && lim.codex && typeof lim.codex.usedPct === 'number') check('Codex limit', ctx.chip(`${Math.round(lim.codex.usedPct)}% used`, lim.codex.usedPct >= 90 ? 'warn' : 'quiet'), old(lim.codex.readAt)).next =
      "Pick another reviewer on the Rules tab, or wait for Codex's reset.";
    // Every Claude account read, on this machine and on the Conveyor host, each with its own figures and what it is
    // used for. The email is shown here only.
    const acc = d.accounts && typeof d.accounts === 'object' ? d.accounts : null;
    // An account no card runs on (cards false) is one dim row with its reading and no next step: it has no work to
    // move. One the cards run on is told to move its work on the Rules tab only when the Rules tab has another account
    // to move it to (others); else to wait for its reset and where an account is added.
    (acc && Array.isArray(acc.list) ? acc.list : []).forEach((a) => {
      const used = typeof a.usedPct === 'number', age = used ? old(a.readAt) : null, idle = a.cards === false;
      const where = a.machine || 'this machine';
      // An expired login is the Board's own sentence, the host's error under "Raw error"; any other error is the host's (error()).
      const why = typeof a.error === 'string' && /^HTTP 401\b/.test(a.error)
        ? [`this login has expired: sign in again on ${where}`, { tail: a.error.trim(), label: 'Raw error' }] : error(a.error);
      const row = check(`Account ${a.name}${a.machine ? ` on ${a.machine}` : ' on this machine'}`,
        used ? ctx.chip(`${Math.round(a.usedPct)}% used`, idle ? 'quiet' : a.usedPct >= 90 ? 'bad' : age ? 'warn' : 'quiet') : ctx.chip('Not read', idle ? 'quiet' : 'warn'),
        a.email || 'no email recorded', age, typeof a.fiveHourPct === 'number' ? `5-hour window ${Math.round(a.fiveHourPct)}%` : null,
        Array.isArray(a.usedFor) ? a.usedFor.join('; ') : 'the Board does not know its use: it did not read the records', used && !age ? null : why);
      if (idle) return;
      const reset = typeof a.resetsAt === 'string' && a.resetsAt ? ` at ${ctx.when(a.resetsAt)}` : '';
      const doc = h('a', null, 'Accounts');
      doc.href = ACCOUNTS_DOC; doc.target = '_blank'; doc.rel = 'noopener';
      row.next = !used ? 'The Board reads it again in about a minute. If an account has no login, sign in to it again on its machine.'
        : a.usedPct < 90 && age ? OLD_NEXT
        : a.others === true ? `Move this account's work to another on the Rules tab, or wait for its reset${reset}.`
        : [`Wait for its reset${reset}. To move its work to another account, add one to `, h('code', null, 'accounts'), ` in ${ctx.machine === 'the build machine' ? "the build machine's" : 'the'} host file (`, doc, ').'];
    });
    if (acc && acc.error) check(d.host.local === true ? 'Accounts' : 'Host accounts', ctx.chip('Not read', 'warn'), error(acc.error)).next = 'The Board reads them again in about a minute.';
    // A checkout that could not be brought forward says why; the last move says whether the dashboard restarted on it. main ahead of origin/main (ahead, a count) says so,
    // with Push landed and Push now (DASH_APP.pushPair) for the steered record on one machine (host.local) only while a card that landed there waits for a push (the engine refuses push-now with none). That record is read from the whole part (ctx.unfiltered): with Show at another project, d holds that project's record alone.
    // A Board the plugin installed (install, its version or "install") does not update the project's checkout: the row
    // says which install it runs from, with no next step (installedCode, parts/health-snap.js).
    // When conveyorUpdate is present, render Conveyor version, Host / Board drift, CLI launcher, Board & Terminal
    // service, and Pinned projects checks (parts/update-rules.js) in place of the opaque Dashboard code row.
    // Otherwise preserve the existing Dashboard code row (installedCode or checkout record) unchanged.
    const whole = ctx.unfiltered && ctx.unfiltered();
    const updApi = window.DASH_APP.update || null;
    const updRules = window.UPDATE_RULES || null;
    const cu = (d.conveyorUpdate && typeof d.conveyorUpdate === 'object' ? d.conveyorUpdate : null)
      || (whole && whole.conveyorUpdate && typeof whole.conveyorUpdate === 'object' ? whole.conveyorUpdate : null)
      || (updApi && typeof updApi.cu === 'function' ? updApi.cu() : null);
    const updRows = cu && updRules && typeof updRules.healthChecksOf === 'function'
      ? updRules.healthChecksOf(cu, {
        me: updApi && typeof updApi.me === 'function' ? updApi.me() : null,
        checking: Boolean(updApi && typeof updApi.checking === 'function' && updApi.checking()),
        checkedAgo: updApi && typeof updApi.checkedAgo === 'function' ? updApi.checkedAgo() : '',
        pinAgo: updApi && typeof updApi.pinAgo === 'function' ? updApi.pinAgo() : '',
      })
      : null;
    const u = d.update, inst = window.DASH_APP.use('health-snap', {}).installedCode(u);
    if (Array.isArray(updRows) && updRows.length) {
      updRows.forEach((ur) => {
        const chipNode = updApi && typeof updApi.chipEl === 'function'
          ? updApi.chipEl(ur.chip.label, ur.chip.tone, ur.chip.spinner)
          : ctx.chip(ur.chip.label, ur.chip.tone === 'purple' ? 'quiet' : ur.chip.tone);
        const detail = [ctx.text.fill(h('span', 'detail'), ur.text, null, new Set(), 'text-sentence')];
        ur.actions.forEach((a) => {
          const btn = h('button', `btn btn-sm ${a.primary ? 'btn-primary' : 'btn-quiet'}`, a.label);
          btn.type = 'button';
          btn.dataset.act = `update-${a.id}`;
          if (a.disabled) btn.disabled = true;
          if (a.title) btn.title = a.title;
          btn.addEventListener('click', () => { if (updApi && typeof updApi.act === 'function') updApi.act(a.id, cu, null); });
          detail.push(btn);
        });
        if (ur.readonlyNote) detail.push(ctx.chip(ur.readonlyNote, 'quiet'));
        if (ur.output) detail.push(ur.output);
        const row = check(ur.label, chipNode, ...detail);
        if (ur.next) row.next = ctx.text.fill(h('span'), ur.next, null, new Set(), 'text-sentence');
        if (ur.alwaysShow) row.alwaysShow = true;
      });
    } else if (inst) {
      check('Dashboard code', ctx.chip(inst.chip, inst.tone), inst.text);
    } else if (u && typeof u === 'object') {
      const m = u.moved && typeof u.moved === 'object' ? u.moved : null, ahead = u.error && Number.isInteger(u.ahead) && u.ahead > 0 ? u.ahead : null;
      const recs = (ctx.unfiltered && ctx.unfiltered() || d).records, own = ahead && d.host.local === true && Array.isArray(recs) ? recs.find((r) => r && r.steered === true) : null, pair = own && Array.isArray(own.unpushed) && own.unpushed.length ? window.DASH_APP.pushPair?.(own, ctx, ctx.redraw) || null : null;
      const why = ahead ? [`main has ${ahead} ${ahead === 1 ? 'commit' : 'commits'} that origin/main does not. The Board updates itself after they are pushed.`, ...(pair || [])] : error(u.error);
      check('Dashboard code', u.error ? ctx.chip('Not updated', 'warn') : ctx.chip('Up to date', 'ok'), u.error ? why : (u.head ? `main at ${u.head}` : null),
        m ? `${m.restartFailed ? 'brought forward, restart failed' : m.restart ? 'restarted on new code' : 'brought forward'} ${m.from}..${m.to}` : null, m ? ctx.since(m.at, ' ago') : null).next =
        m && m.restartFailed ? 'Restart the Board on this machine to run the new code.' : pair ? `Push what landed: ${steps.pushHow(pair)}.`
          : ahead ? 'Push main to origin/main by hand. Push landed and Push now push only the cards that landed in this checkout.' : 'Make the main checkout the same as origin/main by hand. The reason is beside it.';
    }
    // The plugin problems a Foreman noted (conveyor/foreman/stop.sh): only the owner can fix or file them in the
    // plugin's repository, so each Foreman that noted one has a warning row, with a link to the Board's copy of its
    // file (url, served beside the page: a browser opens no file:// link from an https page). A grouped Foreman's
    // notes come once for each of its projects, so the project filter keeps them: the row is drawn once a file.
    const bugs = Array.isArray(d.pluginBugs) ? d.pluginBugs.filter((b, i, all) => b && b.count > 0 && typeof b.file === 'string'
      && all.findIndex((o) => o && o.file === b.file) === i) : [];
    bugs.forEach((b) => {
      const of = bugs.length > 1 && Array.isArray(b.projects) ? ` (${b.projects.join(', ')})` : '';
      const link = h('a', null, b.file);
      if (typeof b.url === 'string' && b.url) { link.href = b.url; link.target = '_blank'; link.rel = 'noopener'; }
      check(`Plugin problems${of}`, ctx.chip(`${b.count} noted`, 'warn'), `${b.count} plugin ${b.count === 1 ? 'problem' : 'problems'} noted in `, link).next =
        'Read each note under Plugin problems. Then fix it, or file it as an issue in the conveyor-belt repo. Then click Dismiss, unless you filed it with File on GitHub, which removes the note. When the Board says it filed the issue but could not remove the note, click Dismiss.';
    });
    const pane = pluginPane(bugs, ctx);
    // Failing first (faults, then warnings, each in the order drawn), each with its next step before its output; the
    // rest (unless alwaysShow is set) fold into "N checks fine". While a check here is a fault or another panel could
    // not read its data (ctx.faults()), the Data row and its restart stay out of the fold, where the texts that name
    // the restart send the owner (#115).
    const rank = (row) => healthRank(row.dd);
    const shown = (row) => rank(row) < 2 || row.alwaysShow || (row === data && (rows.some((r) => rank(r) === 0) || ctx.faults()));
    const failing = rows.filter(shown).sort((a, b) => rank(a) - rank(b));
    const fine = rows.filter((row) => !shown(row));
    const list = (rs) => {
      const dl = h('dl', 'checks');
      rs.forEach((row) => {
        if (row.next && (rank(row) < 2 || row.alwaysShow)) {
          const p = h('p', 'check-next', 'Next: ');
          p.append(...[].concat(row.next)); // a next step is its text, or its text and nodes (a link)
          row.dd.insertBefore(p, row.dd.querySelector(':scope > details.output'));
        }
        dl.append(row.dt, row.dd);
      });
      return dl;
    };
    // Drawn in place (#1940, ctx.patch): each row (its label and its line) stays the node it is, with its new text, and
    // what the owner opened stays open through a refresh: "checks fine", each row's "Show output" and Work now. A row
    // that turns failing or fine moves between the list and the fold.
    const keyed = (n, key) => { n.dataset.key = key; return n; };
    const out = [];
    if (failing.length) out.push(keyed(list(failing), 'failing'));
    if (pane) out.push(keyed(pane, 'pane'));
    if (fine.length) {
      const det = h('details', 'checks-fine');
      det.append(h('summary', null, `${fine.length} ${fine.length === 1 ? 'check' : 'checks'} fine`), list(fine));
      out.push(keyed(det, 'fine'));
    }
    out.push(keyed(healthWorkView(ctx, d), 'work'));
    // Under the Status, Performance and Machine tuning tabs (parts/health-tuning.js): out is the Status tab's. The checks failing (faults and warnings) are v2's Telemetry badge (parts/ct-shell.js healthFaults).
    ctx.patch(el, window.DASH_APP.use('health-tuning', {}).tabbed(ctx, out, el, d.host.local === true, d.cliVersions)); el.dataset.faults = String(rows.filter((r) => rank(r) < 2).length);
    // The Data row kept reads the stream of this draw when tick draws its age (dataRow).
    const live = Array.from(el.querySelectorAll('dd')).find((x) => x.dataset.key === data.dd.dataset.key);
    if (live && live !== data.dd) live.stream = data.dd.stream;
    if (Number.isFinite(snapOldAt)) el.dataset.snapOldAt = String(snapOldAt);
    else delete el.dataset.snapOldAt;
  },
  // Out of view (app-layout.js applyLayout): the Performance tab's read in flight is cancelled; tick reads again.
  away() { window.DASH_APP.use('health-tuning', {}).away(); },
  tick(el, ctx) {
    window.DASH_APP.use('health-tuning', {}).wake(el); // the Performance tab's live reads, back in view
    // A Live not heard from in time turns into its age, with no new data to say so, as a row does when alive.js brings
    // another heard time; a row whose rank changes, in the fold or pinned out of it, moves: the panel is drawn again.
    let moved = false;
    const f = typeof ctx.feed === 'function' ? ctx.feed() : { heardAt: null, lastHeardAt: null };
    const heardAt = `${f.heardAt || ''}|${f.lastHeardAt || ''}`;
    el.querySelectorAll('dd[data-heard-at]').forEach((dd) => {
      if (dd.dataset.heardAt === heardAt && !(Date.now() > Number(dd.dataset.liveUntil))) return;  // no liveUntil: NaN
      const was = healthRank(dd); dataRow(dd, dd.stream, ctx);
      ctx.textParts(dd);  // its Next step as the panel's draw gives it (a label, or a list of its sentences)
      if (healthRank(dd) !== was) moved = true;
    });
    // A kept snapshot shown as new that is now old (snapOldAt: its oldMs, parts/health-snap.js): the panel is drawn
    // again, with its Snapshot row.
    if (el.dataset.snapOldAt && Date.now() > Number(el.dataset.snapOldAt)) moved = true;
    if (moved) { ctx.redraw(); return; }
    el.querySelectorAll('[data-age-from]').forEach((n) => {
      const text = healthAge(n.dataset.ageFrom, ctx);
      if (n.textContent !== text) n.textContent = text;
    });
  },
});
// The Plugin problems pane (issue 1042): each note of each Foreman's plugin-bugs.md is a row with its time, card and
// text, and Dismiss, which removes that one line from the file (POST plugin-dismiss) and files nothing. With no note,
// there is no pane (null). A note dismissed here stays out until the next snapshot no longer has it, so it does not
// come back for a minute; one that failed says why in its row until the next try.
// File on GitHub (issue 1043; not on a note that names the issue it was filed as) asks the server for the issue the note proposes (POST plugin-preview) and opens it under
// the note, its title and body editable; File the issue sends the edited title and body (POST plugin-file), which the
// server checks for private text before gh runs. Only the note whose preview was confirmed is filed. A filed note
// leaves the list as a dismissed one does, and the new issue's link stays in the pane until the page loads again. A
// refused or failed filing keeps the preview open with the reason. The preview's fields are the same nodes at each
// redraw (the live feed draws the panel every few seconds), so the owner's edits, focus and caret stay.
// Record test times (conveyor/lib/setup.sh timesplan()): what the engine's plan does, in words, by its kind; null for a
// plan the Board does not know. The answer to the button, by repo, stays through the redraws of the live feed.
function timesWords(p) {
  if (!p || typeof p !== 'object') return null;
  if (p.kind === 'report' && p.report && typeof p.report.runner === 'string') {
    return `Record test times sets test.report in the pack to the report of ${p.report.runner}, so Conveyor reads each test file's times from it.`;
  }
  if (p.kind === 'wrap' && typeof p.file === 'string' && typeof p.command === 'string') {
    const fc = typeof p.fileCommand === 'string' && p.fileCommand ? `, and ${p.fileCommand} as test.fileCommand` : '';
    return `Record test times wraps the test command, which runs only ${p.file}, in the helper that prints test times, and saves ${p.command} as test.command${fc} in the pack.`;
  }
  if (p.kind === 'card' && typeof p.file === 'string') {
    return `Record test times files a held card, with no GitHub issue, to wrap each test file's run in ${p.file}: that script is yours. Release the card when you agree.`;
  }
  if (p.kind === 'any') return 'No plan fits your test command: Record test times files a card that changes it.';
  return null;
}
// The Flaky tests row's ways to the Tests page (parts/tests-actions.js fromAddress()): with a file, its Fix failures
// button opens that file's row there with the Fix failures preview (?fixfails=<file>), as the row's own button does;
// with none, the link that shows the Flaky files only (?filter=flaky). Each picks the record's project (?project= and
// ?repo=, ctx.pickRepo(), as the Machine panel's links do): with Show at every project, Tests shows the project choice.
// The ask goes in the Tests tab's new address alone (setTab's set): in this one, Back then Tests would read it again.
function flakyTests(repo, file, ctx) {
  const ask = file ? { fixfails: file, filter: null } : { filter: 'flaky', fixfails: null };
  const go = (e) => {
    if (e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    if (typeof repo === 'string' && repo) ctx.pickRepo(repo);
    ctx.setTab('tests', true, ask);
  };
  if (file) {
    const b = ctx.h('button', 'btn btn-quiet', 'Fix failures');
    b.type = 'button'; b.dataset.act = 'flaky-fix'; b.setAttribute('aria-label', `Fix failures: preview an issue for ${file} on the Tests page`);
    b.addEventListener('click', go);
    return b;
  }
  const a = ctx.h('a', null, 'Show the flaky files on the Tests page');
  a.href = `index.html?${new URLSearchParams({ tab: 'tests', filter: 'flaky', ...(typeof repo === 'string' && repo ? { project: repo, repo } : {}) })}`;
  a.dataset.act = 'flaky-tests';
  a.addEventListener('click', go);
  return a;
}
// Keep this case off (f: a Flaky tests case "<file>: <case>"): POST control flaky-off with the case and why, as the
// Tests page's Keep a case off sends it; what the Board answered shows under the case (FLAKY_SAID, by project and case).
const FLAKY_SAID = new Map();
function flakyOff(repo, f, ctx) {
  const b = ctx.h('button', 'btn btn-quiet', 'Keep this case off'), k = `${repo} ${f.case}`;
  b.type = 'button'; b.dataset.act = 'flaky-off'; b.setAttribute('aria-label', `Keep this case off card test steps: ${f.case}`);
  b.addEventListener('click', () => {
    b.disabled = true;
    FLAKY_SAID.delete(k);
    const why = `It failed and then passed ${f.count} ${f.count === 1 ? 'time' : 'times'} in the last 7 days. Kept off from the Board's Health tab.`;
    ctx.post('control', { action: 'flaky-off', args: [f.case, why], repo })
      .then((r) => window.DASH_APP.textOrStatus(r).then((t) => [r.ok, String(t).trim() || `the Board answered ${r.status}`]), (e) => [false, 'the Board did not answer', e?.localError])
      .then(([ok, said, error]) => {
        FLAKY_SAID.set(k, ok ? `Kept off: ${f.case}.` : error || `Not kept off:${ctx.refusal(said).replace(/\.$/, '')}.`);
        ctx.redraw();
      });
  });
  return b;
}
const PLUGIN_DISMISSED = new Set();
const PLUGIN_FAILED = new Map();
const PLUGIN_PREVIEW = new Map();
const PLUGIN_PREVIEW_IDS = { n: 0, next() { this.n += 1; return this.n; } };
const PLUGIN_FILED = [];
function pluginHitList(p, ctx) {
  const h = ctx.h, ul = h('ul', 'plugin-hits'), rules = window.DASH_APP.use('health-plugin', {});
  p.hits.forEach((hit) => {
    const target = hit.field === 'title' ? p.title : p.body;
    const base = p.hitBase ? p.hitBase[hit.field] : undefined;
    const slice = rules.privacyHitSlice(target.value, hit, base);
    const acceptable = rules.isAcceptablePrivacyHit(hit), key = rules.privacyAcceptKey(hit);
    const accepted = acceptable && p.accepted && p.accepted.has(key);
    const li = h('li', hit.kind === 'token' ? 'plugin-hit plugin-hit-token' : accepted ? 'plugin-hit plugin-hit-accepted' : 'plugin-hit');
    li.dataset.key = `hit:${hit.field}:${hit.line}:${hit.start}:${hit.end}:${hit.kind}`;
    const where = hit.field === 'title' ? 'title' : `body line ${hit.line}`;
    const snippet = h('span', 'plugin-hit-context');
    if (slice.before) snippet.append(slice.before);
    snippet.append(h('mark', 'plugin-hit-mark', slice.match));
    if (slice.after) snippet.append(slice.after);
    const change = h('button', 'btn btn-quiet', 'Change it');
    change.type = 'button'; change.dataset.act = 'plugin-hit-change';
    change.addEventListener('click', () => {
      const now = rules.privacyHitSlice(target.value, hit, base);
      ctx.focusInto(target);
      if (now.selStart !== null && now.selEnd !== null) target.setSelectionRange(now.selStart, now.selEnd);
    });
    li.append(ctx.chip(hit.kind, hit.kind === 'token' ? 'bad' : 'warn'), h('span', 'row-meta', where), snippet, change);
    if (acceptable) {
      if (accepted) li.append(ctx.chip('Accepted', 'ok'));
      const toggle = h('button', 'btn btn-quiet', accepted ? 'Undo' : 'Accept');
      toggle.type = 'button'; toggle.dataset.act = 'plugin-hit-toggle'; toggle.setAttribute('aria-pressed', accepted ? 'true' : 'false'); toggle.disabled = p.busy;
      toggle.addEventListener('click', () => { if (accepted) p.accepted.delete(key); else p.accepted.add(key); ctx.redraw(); });
      li.append(toggle);
    }
    ul.append(li);
  });
  return ul;
}
function pluginPreview(n, k, ctx) {
  const h = ctx.h, p = PLUGIN_PREVIEW.get(k);
  const box = h('div', 'plugin-preview');
  // A preview opened again is another box (its buttons file and cancel that preview): the panel is drawn in place.
  box.dataset.key = `preview:${p.id}`;
  const doc = p.title.ownerDocument, on = [p.title, p.body].find((x) => x === doc.activeElement);
  const caret = on ? [on.selectionStart, on.selectionEnd] : null;
  const send = h('button', 'btn', p.busy ? 'Filing…' : 'File the issue');
  send.type = 'button'; send.dataset.act = 'plugin-file'; send.disabled = p.busy;
  send.addEventListener('click', () => {
    // The title as sent: the field stays editable while the request is out, and the filed list names what was filed.
    const title = p.title.value, body = p.body.value;
    const rules = window.DASH_APP.use('health-plugin', {});
    const accepted = rules.buildAcceptedPayload(p.hits, p.accepted);
    const payload = accepted.length ? { file: n.file, line: n.line, title, body, accepted } : { file: n.file, line: n.line, title, body };
    p.busy = true; p.error = null;
    ctx.redraw();
    ctx.post('plugin-file', payload)
      .then((r) => r.text().then((t) => rules.parsePluginFileReply(r.ok, r.status, t)), () => rules.parsePluginFileReply(false, 0, 'the Board did not answer'))
      .then((res) => {
        const far = !res.ok && /^filed as (\S+) and removed here, but (.*?)\.?$/.exec(res.said); p.busy = false;  // the build machine kept its copy: the filed list says so
        if (res.ok || far) {
          PLUGIN_PREVIEW.delete(k); PLUGIN_DISMISSED.add(k); PLUGIN_FILED.push({ title, url: far ? far[1] : res.said, warn: far ? `Removed here, but ${far[2]}.` : '' });
        } else {
          // "filed as <link>, but the note could not be removed": filed all the same, so not "Not filed".
          if (res.hits.length) {
            p.hits = res.hits; p.accepted = rules.pruneAcceptedKeys(res.hits, p.accepted); p.hitBase = { title, body };
          }
          p.error = res.error;
        }
        ctx.redraw();
      });
  });
  const stop = h('button', 'btn btn-quiet', 'Cancel');
  stop.type = 'button'; stop.dataset.act = 'plugin-file-cancel'; stop.disabled = p.busy;
  stop.addEventListener('click', () => { PLUGIN_PREVIEW.delete(k); ctx.redraw(); });
  const field = (label, el) => { const l = h('label', 'plugin-field', label); l.append(el); return l; };
  const acts = h('div', 'plugin-acts'); acts.append(send, stop);
  box.append(h('p', 'row-meta', `Read the title and the body, and change them as necessary. File the issue files them in ${p.repo} on GitHub.`),
    field('Title', p.title), field('Body', p.body));
  if (p.error) box.append(h('p', 'warn-note', p.error));
  if (p.hits && p.hits.length) box.append(pluginHitList(p, ctx));
  box.append(acts);
  if (on) window.queueMicrotask(() => { if (on.isConnected) { ctx.focusQuiet(on); on.setSelectionRange(...caret); } });
  return box;
}
// bugs: the notes' files of the projects shown. A note dismissed or previewed is kept while the notes of all projects
// (whole: ctx.unfiltered) hold it, so one of a project not shown now is still dismissed, or still in its preview, when
// that project is shown again.
function pluginPane(bugs, ctx) {
  const h = ctx.h, key = (n) => `${n.file}\n${n.line}`, whole = ctx.unfiltered && ctx.unfiltered();
  const notesOf = (bs) => bs.flatMap((b) => (b && Array.isArray(b.notes) ? b.notes : [])
    .filter((n) => n && typeof n.line === 'string' && typeof n.text === 'string').map((n) => ({ ...n, file: b.file })));
  const all = notesOf(bugs), now = new Set(notesOf(whole && Array.isArray(whole.pluginBugs) ? whole.pluginBugs : bugs).map(key));
  PLUGIN_DISMISSED.forEach((k) => { if (!now.has(k)) PLUGIN_DISMISSED.delete(k); });
  PLUGIN_PREVIEW.forEach((p, k) => { if (!now.has(k) && !p.busy) PLUGIN_PREVIEW.delete(k); });
  const notes = all.filter((n) => !PLUGIN_DISMISSED.has(key(n)));
  if (!notes.length && !PLUGIN_FILED.length) return null;
  const pane = h('section', 'plugin-problems'), ul = h('ul', 'rows');
  notes.forEach((n) => {
    const li = h('li', 'row'), head = h('div', 'row-main'), meta = h('p', 'row-meta'), k = key(n);
    li.dataset.key = k;
    head.append(h('span', 'title', n.text));
    meta.append(h('span', null, n.at ? ctx.when(n.at) : 'time not noted'), h('span', null, n.card && n.card !== '-' ? `card ${n.card}` : 'no card'));
    const off = h('button', 'btn btn-quiet', 'Dismiss');
    off.type = 'button'; off.dataset.act = 'plugin-dismiss';
    off.addEventListener('click', () => {
      off.disabled = true;
      PLUGIN_FAILED.delete(k);
      ctx.post('plugin-dismiss', { file: n.file, line: n.line })
        .then((r) => r.text().then((t) => [r.ok, String(t).trim() || `the Board answered ${r.status}`]), () => [false, 'the Board did not answer'])
        .then(([ok, said]) => {
          if (ok) PLUGIN_DISMISSED.add(k); else if (/^dismissed here, but /.test(said)) { PLUGIN_DISMISSED.add(k); PLUGIN_FILED.push({ warn: `D${said.slice(1).replace(/\.$/, '')}.` }); } else PLUGIN_FAILED.set(k, `Not dismissed: ${said.replace(/\.$/, '')}.`);
          ctx.redraw();  // "dismissed here, but <why>": the note leaves the list, so the filed list keeps the build machine's error
        });
    });
    const file = h('button', 'btn btn-quiet', 'File on GitHub');
    file.type = 'button'; file.dataset.act = 'plugin-file-open'; file.disabled = PLUGIN_PREVIEW.has(k);
    file.addEventListener('click', () => {
      file.disabled = true;
      PLUGIN_FAILED.delete(k);
      ctx.post('plugin-preview', { file: n.file, line: n.line })
        .then((r) => r.text().then((t) => [r.ok, String(t).trim() || `the Board answered ${r.status}`]), () => [false, 'the Board did not answer'])
        .then(([ok, said]) => {
          let got = null;
          try { got = ok ? JSON.parse(said) : null; } catch (e) { said = 'the Board sent no issue to preview'; }
          if (got && typeof got.title === 'string' && typeof got.body === 'string' && typeof got.repo === 'string') {
            const title = h('input', 'plugin-title'), body = h('textarea', 'plugin-body');
            title.type = 'text'; title.value = got.title; body.rows = 8; body.value = got.body;
            PLUGIN_PREVIEW.set(k, { id: PLUGIN_PREVIEW_IDS.next(), title, body, repo: got.repo, busy: false, error: null, hits: [], hitBase: null, accepted: new Set() });
          } else PLUGIN_FAILED.set(k, `Not filed: ${(got ? 'the Board sent no issue to preview' : said).replace(/\.$/, '')}.`);
          ctx.redraw();
        });
    });
    // A note that names the issue it was filed as (conveyor/foreman/filed-note.ere) gets no File on GitHub: it is filed already.
    if (/(\s|[,;])filed as\s+(([A-Za-z0-9][A-Za-z0-9._-]*\/)?conveyor-belt\s*)?#[1-9][0-9]*([^0-9A-Za-z].*)? · evidence: /i.test(n.line)) li.append(head, meta, off);
    else li.append(head, meta, file, off);
    if (PLUGIN_FAILED.has(k)) li.append(h('p', 'warn-note', PLUGIN_FAILED.get(k)));
    if (PLUGIN_PREVIEW.has(k)) li.append(pluginPreview(n, k, ctx));
    ul.append(li);
  });
  pane.append(h('h3', 'group-title', 'Plugin problems'),
    h('p', 'row-meta', 'The Foreman noted these problems in Conveyor. File on GitHub shows the issue first, and files it only when you click File the issue. Dismiss removes a note from its file. It does not file an issue.'));
  if (notes.length) pane.append(ul);
  if (PLUGIN_FILED.length) {
    const done = h('ul', 'plugin-filed');
    const text = (s) => ctx.text.fill(h('span'), s, null, new Set(), 'plugin-filed');  // a finding's text: `x` is a code span
    PLUGIN_FILED.forEach((f) => {
      const li = h('li', f.url ? null : 'warn-note'), a = h('a', null, f.url || '');  // no url: a Dismiss's warning
      if (/^https:\/\/github\.com\/[^\s?#]+\/issues\/\d+$/.test(f.url)) { a.href = f.url; a.target = '_blank'; a.rel = 'noopener'; }
      if (f.url) li.append('Filed "', text(f.title), '" as ', a, f.warn ? '. ' : '');
      if (f.warn) li.append(text(f.warn));
      done.append(li);
    });
    pane.append(done);
  }
  return pane;
}
// Work now: what keeps the Conveyor host busy now, as the page server reads it (GET work: `conveyor.sh work` of each
// record): the busy processes by card and step, the heaviest first, a closed card's marked left over with the command
// that stops them, then the busy work no card owns. Read when the owner first opens it and on "Read again", never with
// the live feed; what was read, and whether it is open, are kept here through the panel's redraws (d: the panel's data).
const healthWork = { open: false, busy: false, data: null, error: null };
function healthWorkView(ctx, d) {
  const all = (ctx.unfiltered && ctx.unfiltered()) || d, h = ctx.h, w = healthWork, records = (all && Array.isArray(all.records) ? all.records : []).filter((r) => r && typeof r === 'object'); // the whole host's records (ctx.unfiltered), as GET work's: with Show at one project, d holds its record alone, which the one-record rule below gave another project's busy card
  const recordOf = (project) => records.find((r) => r.repo === project) || (records.length === 1 ? records[0] : null); // a busy card's project's Health record: the one of its name, else a Board of one project's one record (a host file with no records names it "project", the engine by its checkout's folder)
  const read = () => {
    if (w.busy) return;
    w.busy = true; w.error = null;
    ctx.redraw();
    window.fetch('work').then((r) => (r.ok ? r.json() : r.text().then((t) => Promise.reject(new Error(String(t).trim() || `the server answered ${r.status}`)))))
      .then((x) => { w.data = x && typeof x === 'object' ? x : null; }, (e) => { w.error = e && e.message ? e.message : 'no answer'; w.data = null; })
      .then(() => { w.busy = false; ctx.redraw(); });
  };
  const det = h('details', 'work-now');
  det.open = w.open;
  det.addEventListener('toggle', () => { w.open = det.open; if (det.open && !w.data && !w.error) read(); });
  det.append(h('summary', null, 'Work now'));
  const pct = (n) => `${Number(n) || 0}% of a core`;
  const procs = (list) => {
    const ul = h('ul', 'work-procs');
    // Each keyed by its process id: the panel is drawn in place (ctx.patch), each process's line the node it is.
    (Array.isArray(list) ? list : []).forEach((x) => { const li = h('li', null, `${pct(x.cpu)}  ${x.pid}  ${String(x.command || '')}`); li.dataset.key = `pid:${x.pid}`; ul.append(li); });
    return ul;
  };
  if (w.busy) det.append(h('p', 'work-state', 'Reading what keeps the machine busy…'));
  else if (w.error) det.append(h('p', 'work-state', `The Board could not read the work now: ${w.error}`));
  else if (w.data) {
    const groups = Array.isArray(w.data.groups) ? w.data.groups : [], other = Array.isArray(w.data.other) ? w.data.other : [];
    if (!groups.length && !other.length) det.append(h('p', 'work-state', 'Nothing is busy.'));
    groups.forEach((g) => {
      const div = h('div', g.closed ? 'work-group work-left' : 'work-group');
      const head = h('p', 'work-head fact-row'), repo = ctx.text.repoOf(recordOf(g.project)); // as parts (ctx.text): its issue (a link to issueUrl, falling back to repoUrl; else card id), its step (or left-over work) a chip, its CPU a measure
      const issueItem = g.issue ? g : { name: String(g.card || '') };
      head.append(ctx.text.named(g.issue ? 'issue' : 'card', ctx.text.issueLabel(issueItem), ctx.text.issueHref(issueItem, repo)), h('span', null, `(${g.project})`), g.closed ? ctx.chip('closed: left over', 'warn') : ctx.chip(`${g.step || 'unknown'} step`, 'info'), ctx.text.measure('CPU', pct(g.cpu))); div.append(head, procs(g.processes));
      if (g.stop) { const p = h('p', 'work-stop', 'Stop them: '); p.append(h('code', null, g.stop)); div.append(p); }
      det.append(div);
    });
    if (other.length) { const div = h('div', 'work-group work-other'); div.append(h('p', 'work-head', 'No card owns'), procs(other)); det.append(div); }
  }
  const again = h('button', 'btn btn-quiet', 'Read again');
  again.type = 'button';
  again.disabled = w.busy;
  again.addEventListener('click', read);
  det.append(again);
  return det;
}
// A row's place: 0 a fault (its chip bad), 1 a warning, 2 fine (ok, quiet, or no chip).
function healthRank(dd) {
  const c = dd.querySelector(':scope > .chip');
  return c && c.classList.contains('chip-bad') ? 0 : c && c.classList.contains('chip-warn') ? 1 : 2;
}
// A text the build machine gives, in the Board's words: a wait in seconds ("retry after 1022 s", dashboard_limit.py) is
// "try again in 17 min"; a failed fetch of main names GitHub, not git's remote branch.
function healthWaits(text, ctx) {
  return text.replace(/\bretry after ([0-9]+) s\b/g, (m, n) => `try again in ${ctx.dur(Number(n))}`)
    .replace(/\brate limited \(429\)/g, 'the usage server asked for a pause')
    .replace(/^origin\/main could not be fetched: /, 'the Board could not get main from GitHub: ');
}
// An error from the host as {line, raw}: line is a short plain sentence that says what failed, the words before the
// first ": " of its first line when they are more than one and fit HEALTH_LINE ("the Board could not get main from
// GitHub: fatal: …" is "The Board could not get main from GitHub."), else that line in the Board's words (healthWaits),
// cut to HEALTH_LINE. raw is the text as the host gave it, for a closed "Raw error" (with its Copy the raw text) under the
// sentence, also when the sentence says all of it. null for no text.
function healthError(text, ctx) {
  if (typeof text !== 'string' || !text.trim()) return null;
  const raw = text.trim(), t = healthWaits(raw, ctx), first = t.split('\n')[0], cut = first.indexOf(': '), head = cut > 0 ? first.slice(0, cut).trim() : '';
  const line = /\s/.test(head) && head.length < HEALTH_LINE ? `${head[0].toUpperCase()}${head.slice(1)}.`
    : first.length > HEALTH_LINE ? `${first.slice(0, HEALTH_LINE - 1)}…` : first;
  return { line, raw };
}
// data.js is built only on a change, so the stream's age comes from alive.js (ctx.feed().heardAt: when the Board's live
// feed last heard from the host, which beats every 10 s; alive.js is written and read every 15 s): a stream not heard
// from for STREAM_EXPIRE_MS is one whose feed or host has stopped, whatever its last word said.
const STREAM_EXPIRE_MS = 90000;
// The last heard time alive.js gave this page: when alive.js drops an expired heartbeat, the age still counts from it,
// not from data.js's heardAt, the time of the last content line, while that is older; a later one data.js publishes wins.
// seen: when this page first read it, by this page's clock.
const STREAM_HEARD = { at: null, seen: 0 };
// The later of two ISO times; one that is not a time gives way to the other.
const laterOf = (a, b) => (Date.parse(a) >= Date.parse(b) || Number.isNaN(Date.parse(b)) ? a || b : b);
// Each rebuilding snapshot ("<repo> <keptAt>"): the host's time its lag was written (at: keptAt + lag, in ms), and when
// this page first read that write (seen, by this page's clock).
const REBUILD_SEEN = new Map();
// How far behind a rebuilding snapshot x of stream.rebuilding is, in seconds: the host's time now less keptAt, so it ages
// between two writes of stream.json; with no keptAt, it is the lag as written.
function lagOf(x) {
  const kept = typeof x.keptAt === 'string' ? Date.parse(x.keptAt) : NaN;
  if (Number.isNaN(kept)) return x.lag;
  // The host's time now: the latest host time this page read (the lag's write, keptAt + lag, or the last heartbeat
  // alive.js gave), plus this page's time since it read it. Host times are taken only from the host, so a page clock
  // that is off from the host's adds nothing, and a heartbeat after the write counts the time before the page read it.
  const k = `${x.repo} ${x.keptAt}`, written = kept + x.lag * 1000, was = REBUILD_SEEN.get(k);
  const seen = was && was.at >= written ? was : { at: written, seen: Date.now() };
  for (const o of REBUILD_SEEN.keys()) if (o.startsWith(`${x.repo} `) && o !== k) REBUILD_SEEN.delete(o);
  REBUILD_SEEN.set(k, seen);
  const beat = Date.parse(STREAM_HEARD.at), ref = beat > seen.at ? { at: beat, seen: STREAM_HEARD.seen } : seen;
  return (ref.at + Math.max(0, Date.now() - ref.seen) - kept) / 1000;
}
// The Data row's chip and detail, drawn into dd: Live while Conveyor's stream is live, alive.js says the host was heard
// from in time, and this page's own feed is open; otherwise its age, counting each second: from when the host was last
// heard from (alive.js, or the last time it gave, else data.js's stream with no live feed running), or, with the stream
// up and this page reading data.js every 15 s, from when data.js was published. Its age carries its next step.
function dataRow(dd, s, ctx) {
  const h = ctx.h;
  const f = typeof ctx.feed === 'function' ? ctx.feed() : { open: false, updatedAt: null, heardAt: null };
  const heardAt = typeof f.heardAt === 'string' ? f.heardAt : null, heard = heardAt === null ? NaN : Date.parse(heardAt);
  const lastAt = typeof f.lastHeardAt === 'string' ? f.lastHeardAt : null, lastMs = lastAt === null ? NaN : Date.parse(lastAt);
  if (!Number.isNaN(lastMs) && !(Date.parse(STREAM_HEARD.at) >= lastMs)) Object.assign(STREAM_HEARD, { at: lastAt, seen: typeof f.lastHeardSeen === 'number' ? f.lastHeardSeen : Date.now() });
  if (!Number.isNaN(heard) && !(Date.parse(STREAM_HEARD.at) >= heard)) Object.assign(STREAM_HEARD, { at: heardAt, seen: Date.now() });
  const until = Number.isNaN(heard) ? 0 : heard + STREAM_EXPIRE_MS, live = !!s.live && Date.now() <= until;
  dd.stream = s;
  dd.dataset.heardAt = `${heardAt || ''}|${lastAt || ''}`;  // tick() draws the row again when alive.js brings another time
  delete dd.dataset.liveUntil;
  // A record whose host's snapshot is rebuilding past its time limit (dashboard_stream.py stream.rebuilding): its
  // counts come live, the rest is as old as the kept snapshot. Said when it is more than a minute behind. The list
  // holds only records whose own stream is up, so another record's feed that is down does not hide it; a stream.json
  // past its time is not read for it. How far behind it is: lagOf.
  const behind = Date.now() > until ? [] : (Array.isArray(s.rebuilding) ? s.rebuilding : [])
    .filter((x) => x && typeof x.repo === 'string' && typeof x.lag === 'number' && lagOf(x) > 60)
    .map((x) => { const el = h('span', 'detail fact-row'); el.append( // as parts (ctx.text): its state a warning chip, how far behind a measure
      h('span', null, `the ${x.repo} snapshot`), ctx.chip('rebuilding', 'warn'), ctx.text.measure('Behind', `${Math.floor(lagOf(x) / 60)}m`), h('span', null, 'counts are live')); return el; });
  if (live && f.open) {
    dd.dataset.liveUntil = String(until);
    dd.replaceChildren(ctx.chip('Live', 'ok'), h('span', 'detail', 'each change as it happens'), ...behind, ...(dd.restart ? [dd.restart] : []));
    return;
  }
  if (live || behind.length) dd.dataset.liveUntil = String(until); // a rebuilding note, live or not, goes when Live would
  const from = live ? (typeof f.updatedAt === 'number' ? new Date(f.updatedAt).toISOString() : null) : heardAt || laterOf(STREAM_HEARD.at, s.heardAt);
  const c = ctx.chip(healthAge(from, ctx), 'warn');
  if (typeof from === 'string') c.lastChild.dataset.ageFrom = from;
  // The stream's own error is one line from the host: its sentence, and the raw line under "Raw error" (healthError).
  const e = live || s.live ? null : healthError(s.error, ctx);
  // The build machine is named only when one is set up (ctx.machine, #112).
  const remote = ctx.machine === 'the build machine';
  const why = live ? `this page asks ${remote ? 'the build machine' : 'the Board'} for news every 15 s`
    : s.live ? 'the live feed stopped' : e ? e.line : 'the live stream is down';
  const next = live ? 'Reload the page to open its live feed again.'
    : `Reload the page. If the data stays old, ${remote ? 'make sure that the build machine is on. Then press' : 'press'} Restart the Board's feed, below.`;
  const raw = e ? ctx.output(e.raw, null, 'Raw error', dd.querySelector(':scope > details.output')) : null;
  dd.replaceChildren(c, h('span', 'detail', healthWaits(why, ctx)), ...behind, h('p', 'check-next', `Next: ${next}`), ...(dd.restart ? [dd.restart] : []), ...(raw ? [raw] : []));
}
// "N s old" (minutes and hours past two minutes); "Age unknown" with no time to count from.
function healthAge(iso, ctx) {
  const t = typeof iso === 'string' ? Date.parse(iso) : NaN;
  if (Number.isNaN(t)) return 'Age unknown';
  const sec = Math.max(0, Math.floor((Date.now() - t) / 1000));
  return sec < 120 ? `${sec} s old` : `${ctx.dur(sec)} old`;
}
