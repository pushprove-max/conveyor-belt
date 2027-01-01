// SPDX-License-Identifier: Apache-2.0
// The rules of the group GitHub checks (Rules, Landing & push), data in and data out, with no page
// (window.DASH_GITHUB_RULES): what a row shows for a setting and its setup job, the choices of the setup dialogs, the
// arguments of the actions, and their words, guess and Undo. parts/rules-github.js draws them.
(() => {
  'use strict';
  const list = (v) => (Array.isArray(v) ? v : []);
  const str = (v) => (typeof v === 'string' ? v : '');
  const base = (path) => str(path).split('/').pop();
  const plural = (n, one, many) => (n === 1 ? one : many);
  const WF_KEY = { card: 'cardChecksWorkflow', deploy: 'deployChecksWorkflow' };
  const ACTION = { card: 'card-checks', deploy: 'deploy-checks' };
  const KEYS = ['cardChecksWorkflow', 'cardChecksPaths', 'cardChecksWait', 'cardChecksRepair', 'deployChecksWorkflow', 'pushChecks', 'pushCi'];

  // An engine from before these settings keeps none of them in its record.
  const known = (c) => Boolean(c) && KEYS.every((k) => Object.prototype.hasOwnProperty.call(c, k));

  // The steps of a setup job, each [label, state]: waiting, running, failed or ok. A workflow that needs no change is
  // not added, so its test run is the one step.
  const STEPS = [['add', 'Add the workflow file'], ['merge', 'Merge the pull request'], ['test', 'Test run on GitHub']];
  function steps(job) {
    if (!job || job.kind !== 'setup') return [];
    const of = job.adds === false ? STEPS.slice(2) : STEPS, at = of.findIndex(([k]) => k === job.step);
    return of.map(([, label], i) => [label, job.state === 'done' || i < at ? 'ok' : i > at ? 'waiting' : job.state === 'failed' ? 'failed' : 'running']);
  }

  // The row of purpose (card or deploy): its chip ([text, tone] or null), the setup's steps, why a job failed, the main
  // button ({label, act: setup, again or null, off}) and whether Choose again is there. out: a start is on its way.
  function rowOf(purpose, c, job, draft, out) {
    const wf = str(c && c[WF_KEY[purpose]]), run = Boolean(job) && job.state === 'running', failed = Boolean(job) && job.state === 'failed';
    const setup = Boolean(job) && job.kind === 'setup', write = Boolean(job) && job.kind === 'write';
    const passed = setup && job.state === 'done' && job.workflow === wf;
    // What the agent's session came to is shown beside a workflow that is in use too: its dialog opens from here alone.
    const none = write && job.state === 'no_target', drafted = ready(job, draft);
    const view = { wf, chip: wf ? null : ['Off', 'quiet'], steps: setup && (run || failed) ? steps(job) : [], why: failed ? str(job.reason) : '', button: null, again: false, busy: run || out };
    if (wf && passed) view.chip = ['Test run passed', 'ok'];
    if (run && write) view.chip = ['The agent writes the workflow', 'info'];
    else if (run) view.chip = ['Setup runs', 'info'];
    else if (failed) view.chip = [write ? 'No workflow written' : 'Setup stopped', 'bad'];
    else if (none) view.chip = ['No staging target', 'warn'];
    else if (drafted) view.chip = ['Ready to add', 'ok'];
    if (out) view.button = { label: 'Starting…', act: null, off: true };
    else if (run) view.button = { label: write ? 'Writing it…' : 'Setting it up…', act: null, off: true };
    else if (failed) { view.button = { label: 'Try again', act: 'again', off: false }; view.again = true; }
    else if (!wf || none || drafted) view.button = { label: 'Set it up', act: 'setup', off: false };
    return view;
  }
  // The agent's workflow waits for the user's yes.
  const ready = (job, draft) => Boolean(job && job.kind === 'write' && job.state === 'done' && draft && draft.status === 'ok');

  // The arguments of github-checks that start a job again: a setup goes on at the step that failed (lib/ghcjobs.sh).
  function againArgs(job) {
    if (job.kind === 'write') return ['write'];
    if (job.mode === 'new') return ['setup', 'card', 'new', '--os', str(job.arg) || 'linux'];
    return job.mode === 'use' ? ['setup', job.purpose, 'use', `.github/workflows/${base(job.arg)}`] : ['setup', 'deploy', 'write', '--draft', str(job.arg)];
  }
  // The failed setup was of another draft than the one there now: the user sees the new one before it is added.
  const redrafted = (job, draft) => Boolean(job && job.kind === 'setup' && job.mode === 'write' && draft && draft.status === 'ok' && draft.hash !== job.arg);

  // The choices of a setup dialog. value: new, write, or the path of a workflow. off: it cannot be picked.
  function options(purpose, workflows) {
    const first = purpose === 'card'
      ? { value: 'new', title: 'Make a new check', what: 'Conveyor writes the file from the setup and test commands that this project already has.', off: false, change: true }
      : { value: 'write', title: 'Let Conveyor write it', what: 'An agent reads how this project deploys and writes the workflow. You see it before it is added. One agent session.', off: false, change: true };
    return [first].concat(list(workflows).filter((w) => w && str(w.path)).map((w) => ({
      value: w.path, title: `Use ${base(w.path)}`, off: Boolean(w.error), change: w.needsChange === true,
      what: w.error ? `Conveyor cannot read this file: ${w.error}`
        : `${str(w.name) || base(w.path)}. ${w.needsChange === true ? 'Conveyor adds what it needs to start it.' : 'Conveyor can start it as it is.'}`,
    })));
  }
  // What the picked choice costs and does. priv: whether the repository is private, null while it is not known.
  function costs(purpose, pick, priv) {
    if (pick.value === 'write') return ['Conveyor adds nothing to the repository until you see the workflow and choose Set it up.'];
    return [
      pick.change ? 'Set it up adds the file through a pull request, merges it, and starts one test run. You edit nothing.' : 'Set it up starts one test run of this workflow. You edit nothing.',
      `${purpose === 'card' ? 'Each finished card costs one GitHub run.' : 'Each release costs one GitHub run.'}${priv === true ? ' This repository is private, so the runs use its Actions minutes.' : priv === false ? '' : ' If this repository is private, the runs use its Actions minutes.'}`,
    ];
  }
  // more: the systems of a new check, or the hash of the draft that the user saw.
  const startArgs = (purpose, value, more) => (value === 'write' ? ['write'] : value === 'new' ? ['setup', 'card', 'new', '--os', more.join(',')]
    : value === 'draft' ? ['setup', 'deploy', 'write', '--draft', more] : ['setup', purpose, 'use', value]);
  // The missing keys in words: [the title, what to do], or null for none.
  function keyWords(missing) {
    const n = list(missing).length;
    if (!n) return null;
    return [`${n === 1 ? 'One key is' : `${n} keys are`} missing on GitHub: ${missing.join(', ')}`,
      `The deployment needs ${plural(n, 'it. Paste the key', 'them. Paste each key')} on the GitHub page that this button opens. Conveyor never sees ${plural(n, 'it', 'them')}.`];
  }

  // The checks in force after a push: those picked here, else the project file's push.ci.
  const pushNames = (c, pack) => { const own = list(c && c.pushChecks); return own.length ? own : list(pack).filter((x) => typeof x === 'string' && x.trim()); };
  // The checks after a push are On with no check left to wait for: the engine then starts no release and no automatic merge
  // (cienabled(), conveyor/lib/ci.sh), so the row keeps its On and Off.
  const pushStuck = (c, inForce) => Boolean(c) && c.pushCi === true && !inForce.length;
  // The engine reads one word clear as no value, and a name given twice as one: a check or file of that name goes twice.
  const names = (v) => (!v.length ? ['clear'] : v.length === 1 && v[0] === 'clear' ? ['clear', 'clear'] : v);
  // The engine reads a saved path as a Git glob, and one with each sign of a glob escaped as that name alone
  // (cc_matches_paths(), conveyor/lib/cardchecks.sh). globOf: a picked file or folder in that form. nameOf: its name as
  // the user knows it; any other glob stays as it is.
  const globOf = (path) => path.replace(/[\\*?[]/g, '\\$&');
  const nameOf = (glob) => { const path = glob.replace(/\\(.)/g, '$1'); return globOf(path) === glob ? path : glob; };
  // The items whose name a search finds, with those picked that the list has not (gone from the project) first.
  function found(all, picked, query, name = (x) => x) {
    const have = new Set(all), q = query.trim().toLowerCase();
    return picked.filter((x) => !have.has(x)).concat(all).filter((x) => !q || name(x).toLowerCase().includes(q));
  }

  const values = (a) => (a.every((x) => x === 'clear') && a.length === 1 ? [] : Array.from(new Set(a)));
  function words(action, a) {
    if (action === 'push-checks') { const v = values(a); return v.length ? `checks after a push: ${v.join(', ')}` : 'no checks chosen after a push'; }
    if (action === 'deploy-checks') return a[1] === 'clear' ? 'deployment test before a release off' : `deployment test before a release: ${base(a[1])}`;
    if (a[0] === 'workflow') return a[1] === 'clear' ? 'check of each card on GitHub off' : `check of each card on GitHub: ${base(a[1])}`;
    if (a[0] === 'paths') { const v = values(a.slice(1)); return v.length ? `GitHub check only for cards that change ${v.map(nameOf).join(', ')}` : 'GitHub check for every card'; }
    return a[0] === 'wait' ? `cards waiting on GitHub at once: ${a[1]}` : `repair of a failed check ${a[1]}`;
  }
  // The record r with the action done, and the row it is in.
  function guess(r, action, a) {
    if (action === 'push-checks') { r.pushChecks = values(a); return [r, 'push-ci']; }
    if (action === 'deploy-checks') { r.deployChecksWorkflow = a[1] === 'clear' ? null : a[1]; return [r, 'deploy-checks']; }
    if (a[0] === 'workflow') { r.cardChecksWorkflow = a[1] === 'clear' ? null : a[1]; return [r, 'card-checks']; }
    if (a[0] === 'paths') { r.cardChecksPaths = values(a.slice(1)); return [r, 'card-checks-paths']; }
    if (a[0] === 'wait') { r.cardChecksWait = Number(a[1]); return [r, 'card-checks-wait']; }
    r.cardChecksRepair = a[1] === 'on';
    return [r, 'card-checks-repair'];
  }
  // The action that puts back the value that the record c holds now.
  function undo(c, action, a) {
    if (action === 'push-checks') return [action, names(list(c.pushChecks))];
    if (action === 'deploy-checks') return [action, ['workflow', str(c.deployChecksWorkflow) || 'clear']];
    if (a[0] === 'workflow') return [action, ['workflow', str(c.cardChecksWorkflow) || 'clear']];
    if (a[0] === 'paths') return [action, ['paths', ...names(list(c.cardChecksPaths))]];
    return a[0] === 'wait' ? [action, ['wait', String(c.cardChecksWait)]] : [action, ['repair', c.cardChecksRepair === false ? 'off' : 'on']];
  }

  window.DASH_GITHUB_RULES = { base, known, steps, rowOf, ready, againArgs, redrafted, options, costs, startArgs, keyWords, pushNames, pushStuck, names, globOf, nameOf, found, words, guess, undo, WF_KEY, ACTION };
})();
