// SPDX-License-Identifier: Apache-2.0
// Plan's Issues section shows the current check, the ordered batch with exact Markdown, saved picks and the mockup
// control map. The batch and the filing journal are the plan record's batch and
// filing (GET api/plans, which `plan list` fills from planbatch() and planfiling() in lib/planrun.sh), each read whole
// or refused (batchOf, filingOf). Preflight (POST api/plans/<id>/preflight, `plan preflight`) runs each check of the
// filing on the host and files nothing: its answer is kept on the plan's planRev, and its refusal, as a refusal of
// File, is the batch validator's own text. A new filing is armed only when the preflight of this planRev passed and each
// visible change has your yes to its wording now (gate): a yes is kept on the text of the section `## What customers
// or staff will see` it was given to, so a change to that wording cancels it. A filing that stopped part way shows its
// journal, an issue a line, and what to do next (recovery). Every text is set by textContent or the Board's text part,
// but a body, which shows as the exact Markdown filed. It loads before plan-page.js (panels/index.js DASH_PARTS), which
// reads window.PLAN_FILE at each draw.
(() => {
  'use strict';
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const SEE = '## What customers or staff will see';  // the visible-change section (lib/prompts.sh YESREVIEW)
  const JOURNAL = ['filing', 'stopped', 'done'], ISSUE = ['pending', 'filed', 'ambiguous', 'unfiled'];
  const SEEN = ['none', 'nothing', 'change'], BENEFIT = ['hold', 'missing', 'ok'];
  const REFUSED = 'The stored batch is not one a filing takes. Run preflight to see the batch validator\'s refusal.';
  const NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$/, SHA = /^[0-9a-f]{64}$/;  // an artifact's name, as lib/planreview.sh takes it
  // A UI issue's mockupRanges as planbatch() gives it: [[a, b]...] of whole numbers, 1 <= a <= b, or the filing's
  // refusal of its line (a string).
  const rangesOk = (r) => typeof r === 'string' || (Array.isArray(r) && r.length > 0
    && r.every((x) => Array.isArray(x) && x.length === 2 && Number.isInteger(x[0]) && Number.isInteger(x[1]) && x[0] >= 1 && x[1] >= x[0]));
  // Whether issue x's batchMockup and batchMockupSha are those of first (@1): a name and its sha256 digest, or null and
  // null; a batch item with no batchMockupSha key (an item from before the engine gave it) is read by name alone.
  const mockOk = (x, first) => (x.batchMockup === null || typeof x.batchMockup === 'string') && x.batchMockup === first.batchMockup
    && x.batchMockupSha === first.batchMockupSha && (x.batchMockupSha === undefined
      || (x.batchMockup === null ? x.batchMockupSha === null : typeof x.batchMockupSha === 'string' && /^[0-9a-f]{64}$/.test(x.batchMockupSha)));
  // The batch of plan record p: list, its issues {at, pos, role, title, body, ui, mockupLines, mockupRanges, batchMockup,
  // seen, section, approved, benefit} in order (the engine's reading of each, planbatch(); mockupLines the `Mockup
  // lines:` line of a UI issue, else null; mockupRanges its ranges in the batch's mockup as the filing reads them, else
  // null; batchMockup the name of the mockup the batch names and batchMockupSha its digest, the same on each issue, null
  // with none); refused when a
  // batch is stored that a filing does not take (the
  // preflight says why); error when it has a batch of a shape this part does not read whole (then none is shown); none
  // with no batch.
  function batchOf(p) {
    const b = obj(p) ? p.batch : null;
    if (b === null || b === undefined) return { list: [], error: '', refused: false, missingMockup: null };
    if (b === 'refused') {
      const m = p.batchMissingMockup;
      if (m !== undefined && m !== null && (typeof m !== 'string' || !NAME.test(m))) {
        return { list: [], error: 'The plan list gave a batch missing mockup name of a shape the Board does not read, so none is shown.', refused: false, missingMockup: null };
      }
      return { list: [], error: '', refused: true, missingMockup: m || null };
    }
    const ok = Array.isArray(b) && b.length >= 1 && b.length <= 40 && b.every((x, i) => obj(x) && x.at === i + 1 && typeof x.title === 'string' && typeof x.body === 'string'
      && typeof x.ui === 'boolean' && (x.ui ? typeof x.mockupLines === 'string' && rangesOk(x.mockupRanges) : x.mockupLines === null && x.mockupRanges === null)
      && mockOk(x, b[0]) && (!x.ui || x.batchMockup !== null)
      && SEEN.includes(x.seen) && (x.section === null || typeof x.section === 'string') && typeof x.approved === 'boolean'
      && BENEFIT.includes(x.benefit));
    if (!ok) return { list: [], error: 'The plan list gave a batch that is not a list of 1 to 40 issues of the shape the Board reads, in order, so none is shown.', refused: false, missingMockup: null };
    const list = b.map((x) => ({ ...x, pos: `@${x.at}`, role: b.length === 1 ? 'Issue' : x.at === 1 ? 'Parent' : 'Child' }));
    return { list, error: '', refused: false, missingMockup: null };
  }
  const filingIssueOk = (x, i) => obj(x) && x.at === i + 1 && ISSUE.includes(x.state) && typeof x.title === 'string'
    && (x.url === null || typeof x.url === 'string') && (x.number === null || Number.isInteger(x.number))
    && typeof x.ready === 'boolean' && (x.attached === null || typeof x.attached === 'boolean') && typeof x.ui === 'boolean' && typeof x.mockup === 'boolean';
  const filingQueueOk = (f) => (f.queue === undefined || typeof f.queue === 'boolean')
    && (f.queued === undefined || f.queued === null || typeof f.queued === 'string');
  const filingOk = (f, n) => obj(f) && JOURNAL.includes(f.state) && (f.reason === null || typeof f.reason === 'string')
    && typeof f.running === 'boolean' && filingQueueOk(f)
    && (f.digest === undefined || (typeof f.digest === 'string' && /^[a-f0-9]{64}$/.test(f.digest)))
    && (f.repo === undefined || typeof f.repo === 'string')
    && Array.isArray(f.issues) && f.issues.length === n && f.issues.every(filingIssueOk)
    && f.issues.filter((j) => j.state === 'ambiguous').length <= 1;
  // The filing journal of plan record p for its batch of n issues: {state, reason, repo, digest, ended, issues by at}, null with none,
  // or error when it is of another shape. ended: its state is filing, but its command no longer runs.
  function filingOf(p, n) {
    const f = obj(p) ? p.filing : null;
    if (f === null || f === undefined) return { filing: null, error: '' };
    if (!filingOk(f, n)) {
      return { filing: null, error: 'The plan list gave a filing journal of a shape the Board does not read, or not of this batch, so its states are not shown.' };
    }
    return { filing: { ...f, reason: f.reason || '', queue: f.queue === true, queued: f.queued ?? null, ended: f.state === 'filing' && !f.running }, error: '' };
  }
  // Whether Approve visible changes (rules.visible) is on or off in Rules part data d; null when unread or unknown.
  const visibleRuleOf = (d) => (typeof obj(obj(d?.control)?.rules)?.visible === 'boolean' ? d.control.rules.visible : null);
  // What the visible change of issue x needs, from the engine's reading (seen) and Approve visible changes
  // (visibleRule: true, false, or null when unread): nothing (`Nothing visible changes.`), no-approval (no section,
  // rule off), not-stated (no section, rule on), not-stated-unknown (no section, rule unread), yes (your yes in the
  // Board to this wording), changed (a yes to other wording: cancelled) or ask; text, the section's wording. A
  // `Visible change approved:` line in the batch body is the planner's text, kept whatever the wording becomes, so it
  // is no yes to this wording.
  function visibleNeed(x, yes, visibleRule) {
    const text = x.section;
    if (x.seen === 'nothing') return { need: 'nothing', text };
    if (x.seen !== 'change') {
      if (visibleRule === false) return { need: 'no-approval', text };
      if (visibleRule === true) return { need: 'not-stated', text };
      return { need: 'not-stated-unknown', text };
    }
    if (typeof yes === 'string') return { need: yes === text ? 'yes' : 'changed', text };
    return { need: 'ask', text };
  }
  const HELD_TIP = 'Filed on GitHub in held state so Conveyor does not start building until you release it in Queue.';
  const HELD_FILE_TIP = 'Creates GitHub issues in held state so Conveyor does not start building until you release them in Queue.';
  const QUEUE_FILE_TIP = 'Creates the GitHub issues and releases them, so Conveyor starts to build them when a slot is free.';
  const NO_RELEASE_WHY = 'You need permission to release an issue to file and queue.';
  const DEP_TIP = 'Depends on lines replace @k with the GitHub issue number once @k is filed.';
  const DEP_REF = /^Depends on:.*[:,\s]@\d+\b/i;
  const hasDepRefs = (body) => typeof body === 'string' && window.PLAN_MD.unfencedLines(body).some((line) => DEP_REF.test(line));
  const batchHasDepRefs = (list) => list.length > 1 && list.some((x) => hasDepRefs(x.body));
  const issueRef = (at, multi) => (multi ? `@${at}` : `Issue ${at}`);
  function issueChipOf(x, multiHasDeps) {
    if (x.role === 'Issue') return { text: `Issue ${x.at}`, title: '' };
    if (!multiHasDeps) return { text: `${x.pos} · ${x.role}`, title: '' };
    return { text: `${x.pos} · ${x.role}`, title: `Issue ${x.at} (${x.role}). Referenced as ${x.pos} in Depends on lines until filed.` };
  }
  const CREATED_BADGE = {
    ambiguous: { text: 'Created? Look on GitHub', tone: 'bad', title: 'GitHub did not return an issue link. Check GitHub before continuing.' },
    unfiled: { text: 'Not created', tone: 'warn', title: 'Filing stopped before this GitHub issue was created.' },
  };
  const VISIBLE_NOT_STATED_TIP = 'The issue has no section What customers or staff will see. Add the section, or write Nothing visible changes. in it.';
  const VISIBLE_BADGE = {
    nothing: { text: 'No visible change (as the issue says)', tone: null, title: 'The issue states Nothing visible changes. in its What customers or staff will see section.' },
    'no-approval': { text: 'No approval needed', tone: null, title: 'Approve visible changes is off for this project, so this issue waits for no approval. This badge does not say whether the page changes.' },
    'not-stated': { text: 'Visible change not stated', tone: 'warn', title: VISIBLE_NOT_STATED_TIP },
    'not-stated-unknown': { text: 'Visible change not stated', tone: null, title: VISIBLE_NOT_STATED_TIP },
    yes: { text: 'Visible wording approved', tone: 'ok', title: 'You approved the customer-facing visible-change wording for this issue.' },
    changed: { text: 'Wording changed: approve it again', tone: 'bad', title: 'The visible-change wording changed since your last approval. Review and approve it again.' },
    ask: { text: 'Visible change needs your yes', tone: 'warn', title: 'This issue includes customer-facing visible-change wording that needs your approval before filing.' },
  };
  const BENEFIT_BADGE = {
    hold: { text: 'Benefit hold: no live benefit', tone: 'warn', title: 'Benefit is marked as not yet live. Filing still works, and the issue stays held.' },
    missing: { text: 'No Benefit line', tone: 'bad', title: 'The issue is missing a Benefit line. Preflight requires one before filing.' },
    ok: { text: 'Benefit stated', tone: 'ok', title: 'The issue states its user or operator benefit.' },
  };
  function releaseState(x, j, filing, multi) {
    if (!(j?.state === 'filed' && j.ready && filing?.queue && filing?.queued)) return null;
    if (multi && j.at === 1) return 'parent';
    if (x?.benefit !== 'ok') return 'benefit-hold';
    return 'queued';
  }
  // Each state of issue x apart, a {text, tone, title} each: Created, Held (or Queued / Held as the parent after a
  // queued filing releases), Attachment, Visible change, Benefit and Mockup registration, from the journal's issue j
  // (none before a filing), yes (your yes to its wording), visibleRule (rules.visible, or null when unread) and
  // opts ({filing, multi}). Only ready (the filing held it, its built label off) says an issue is held or queued.
  function issueBadgeCopy(x, j, yes, visibleRule, opts = {}) {
    const filed = j?.state === 'filed';
    const created = !j || j.state === 'pending'
      ? { text: 'Not created yet', tone: null, title: 'No GitHub issue has been created for this task yet.' }
      : filed
        ? { text: `Created #${j.number}`, tone: 'ok', title: `Filed on GitHub as issue #${j.number}.` }
        : CREATED_BADGE[j.state];
    const rel = releaseState(x, j, opts.filing, opts.multi);
    const held = rel === 'queued'
      ? { text: 'Queued', tone: 'ok', title: 'Released so Conveyor starts to build it when a slot is free.' }
      : rel === 'parent'
        ? { text: 'Held as the parent', tone: null, title: 'Held as the parent issue until its children land. Queue the children instead.' }
        : rel === 'benefit-hold'
          ? { text: 'Held', tone: 'warn', title: 'Left held because this issue states no live benefit. Release it in Queue when ready.' }
          : filed
            ? (j.ready
              ? { text: 'Held', tone: 'ok', title: 'Held on GitHub so Conveyor waits until you release it in Queue.' }
              : { text: 'Hold not confirmed yet', tone: 'warn', title: 'Issue was filed, but Conveyor has not confirmed its held state yet.' })
            : { text: 'Held once created', tone: null, title: HELD_TIP };
    const v = visibleNeed(x, yes, visibleRule);
    const visible = VISIBLE_BADGE[v.need];
    const benefit = BENEFIT_BADGE[x.benefit];
    const ui = j ? j.ui : x.ui;
    const mockName = x.batchMockup ? `mockup "${x.batchMockup}"` : 'the plan mockup';
    const mockup = !ui
      ? { text: 'No mockup lines', tone: null, title: 'This issue has no Mockup lines reference.' }
      : j && j.mockup
        ? { text: 'Mockup registered', tone: 'ok', title: 'The plan mockup is registered on this filed issue.' }
        : filed
          ? { text: 'Mockup not registered yet', tone: 'warn', title: `Issue was filed, but ${mockName} is not registered on it yet. Continue filing to register it.` }
          : { text: 'Mockup attached', tone: 'info', title: `Will register ${mockName} on GitHub when filed.` };
    const attached = j?.attached
      ? { text: 'Attached to parent', tone: 'ok', title: 'Attached as a GitHub sub-issue of the parent issue.' }
      : filed
        ? { text: 'Not attached yet', tone: 'warn', title: 'Issue was filed, but it is not attached as a GitHub sub-issue of the parent issue yet. Continue filing to attach it.' }
        : { text: 'Not attached yet', tone: null, title: 'Will attach as a GitHub sub-issue of the parent issue once filed.' };
    return { created, held, attached, visible, benefit, mockup, need: v.need, text: v.text };
  }
  // A disposition or new round can change the filing gate without advancing planRev.
  const preKey = (p) => JSON.stringify([p.planRev, p.round, p.saved?.review, p.decisions, p.mockups, p.batch, p.batchFresh]);
  const currentPreflight = (p, pre) => pre && pre.key === preKey(p) && typeof pre.ok === 'boolean' ? pre : null;
  const CHANGED = 'The plan or review changed. Run preflight again.';
  // Per plan, pre holds the preflight result {rev, key, ok, text}, just {rev} for a superseded pass,
  // or null. The yes map holds the approved text for each issue by index.
  function stateOf(dr, id) {
    if (!obj(dr.file)) dr.file = {};
    if (!dr.file[id]) dr.file[id] = { pre: null, yes: {} };
    return dr.file[id];
  }
  // The words of the count of batch b (batchOf's): many(n) of its issues, or none for a refused batch, whose count is
  // not known (bug: it showed as a batch of 0 issues).
  const counted = (b, many, none) => (b.refused ? none : many(b.list.length));
  function continueGate(filing, answer, no, multi) {
    const a = filing?.issues.find((j) => j.state === 'ambiguous');
    if (answer?.resolution && (filing?.state !== 'stopped' || answer.journalSha !== filing.digest ||
      a?.at !== answer.at)) return no('The filing changed. Check GitHub again.');
    if (filing.state === 'done') return no('The batch is filed.');
    if (filing.state === 'filing' && !filing.ended) return no('A filing of the batch runs now.');
    if (a && !answer?.resolution) return no(`The filing stopped: say what GitHub holds for ${issueRef(a.at, multi)} first, as below.`);
    const left = filing.issues.filter((j) => j.state !== 'filed').length;
    return { ok: true, why: '', label: 'Continue filing', count: `${left} of ${filing.issues.length} ${filing.issues.length === 1 ? 'issue' : 'issues'} left to file` };
  }
  function preflightParts(list, yes) {
    const n = list.length, parts = [n ? `${n} ${n === 1 ? 'issue' : 'issues'} valid` : 'Batch format valid'];
    const holds = list.filter((x) => x.benefit === 'hold').length;
    const missing = list.filter((x) => x.benefit === 'missing').length;
    if (n > 0 && !missing) parts.push(holds ? (n === 1 ? 'benefit on hold' : `${holds} benefit ${holds === 1 ? 'hold' : 'holds'}`) : 'benefit stated');
    const vis = list.filter((x) => x.seen === 'change');
    if (!vis.length) parts.push('no visible-change approval needed');
    else {
      const pending = vis.filter((x) => visibleNeed(x, yes?.[x.at]).need !== 'yes').length;
      parts.push(pending ? `${pending} visible ${pending === 1 ? 'change' : 'changes'} awaiting approval` : 'visible wording approved');
    }
    parts.push(n === 1 ? 'held on create' : 'all held on create');
    return parts.join(' · ');
  }
  // Match validator wording only. Plan lines and review titles can mention unrelated issues.
  function refusedIssue(text, list) {
    const at = /^(?:conveyor: )?(?:(?:privacy|planissues): )?issue @?([1-9]\d*)(?=[: ]|$)/i.exec(text)?.[1]
      ?? /^conveyor: mockup line \d+: ".*" is .*no "## Controls" bullet of issue ([1-9]\d*)(?: can be shown to have it)?(?=\n|$)/.exec(text)?.[1]
      ?? /^conveyor: plan \S+: @(1), the umbrella,/.exec(text)?.[1];
    return list[Number(at) - 1]?.at;
  }
  function filingSummary({ filing, error }, count, pending) {
    const base = { passed: false, label: 'Run preflight', summary: '', title: 'Filing has already started.' };
    if (error) return { ...base, state: 'error', pill: 'Cannot read filing', tone: 'bad', title: error };
    if (filing?.state === 'done') return { ...base, state: 'filed', pill: 'Filed', tone: 'ok', title: 'This batch is already filed.' };
    if (!pending && (filing?.ended || filing?.state === 'stopped')) return { ...base, state: 'stopped', pill: 'Filing stopped', tone: 'warn' };
    const next = filing ? filing.issues.find((j) => j.state !== 'filed')?.at ?? count : 1;
    return { ...base, state: 'filing', pill: `Filing ${next} of ${count}`, tone: 'info' };
  }
  // Summarizes the current preflight result (already filtered by currentPreflight) for plan p and its batch b (from batchOf).
  function preflightSummary(p, b, pre, yes, running = false, journal = filingOf(p, b.list.length), pending = false) {
    if (p.filing || (pending && b.list.length)) return filingSummary(journal, b.list.length, pending);
    if (running) {
      return { state: 'running', passed: false, label: 'Running preflight…', pill: 'Checking', tone: 'info', summary: '',
        title: 'Running preflight checks on this batch.' };
    }
    if (!pre) {
      return { state: 'idle', passed: false, label: 'Run preflight', pill: 'Not checked', tone: 'info', summary: '',
        title: b.refused ? 'Run preflight to see why the batch validator refused this batch.'
          : 'Check batch format, Benefit lines, mockup references, and dependencies without creating GitHub issues.' };
    }
    if (!pre.ok) {
      return { state: 'failed', passed: false, label: 'Run preflight', pill: 'Preflight failed', tone: 'bad', summary: '',
        issue: refusedIssue(pre.text, b.list),
        title: 'The last preflight refused this batch. Fix the refusal and run Preflight again.' };
    }
    return { state: 'passed', passed: true, label: '✓ Preflight passed', pill: 'Preflight passed', tone: 'ok',
      summary: preflightParts(b.list, yes),
      title: 'Preflight checked batch format, Benefit lines, mockup references, and dependencies. No GitHub issues were created.' };
  }
  // Whether File may be armed on plan p now, why not, and its button's words.
  function gate(p, st, answer, noRelease = false) {
    const b = batchOf(p), { list, error, refused } = b, { filing, error: journalError } = filingOf(p, list.length);
    const label = counted(b, (n) => n === 1 ? 'File 1 held issue' : `File ${n} held issues`, 'File held issues');
    const queueLabel = counted(b, (n) => n === 1 ? 'File and queue 1 issue' : `File and queue ${n} issues`, 'File and queue issues');
    const queueWhy = noRelease ? NO_RELEASE_WHY : '';
    const no = (why) => ({ ok: false, why, label, queueLabel, queueWhy });
    if (refused) return no(REFUSED);
    if (journalError) return no(journalError);
    if (error || !list.length) return no(error || 'Draft the issues before you file them.');
    const multi = list.length > 1;
    if (filing || answer?.resolution) {
      const c = continueGate(filing, answer, no, multi);
      return c.ok ? { ...c, queueLabel, queueWhy } : c;
    }
    const ask = list.find((x) => ['ask', 'changed'].includes(visibleNeed(x, st.yes?.[x.at]).need));
    const approval = ask && `Approve the visible change of ${issueRef(ask.at, multi)} first.`;
    const check = (why) => approval ? no(`${approval} ${why}`) : { ...no(why), preflight: true };
    if (!st.pre || st.pre.rev !== p.planRev) return check(`The Board checks revision ${p.planRev} with Preflight before filing.`);
    if (st.pre.key !== preKey(p)) return check(CHANGED);
    if (!st.pre.ok) return check('The preflight refused the batch: fix it, then run Preflight again.');
    if (approval) return no(approval);
    return { ok: true, why: '', label, queueLabel, queueWhy, count: list.length === 1 ? '1 standalone issue' : `One parent and ${list.length - 1} ${list.length === 2 ? 'child' : 'children'}` };
  }
  // What to do after a filing that stopped or whose command ended, a line each; none for a journal that did neither.
  function recovery(p, filing, multi = batchOf(p).list.length > 1) {
    if (filing && filing.ended) {
      return ['The filing command ended before the filing did.',
        `Go on with the filing below, or run \`conveyor.sh plan file ${p.id}\`. If it was asking GitHub to create an issue when it ended, the filing stops and asks you to look for that issue on GitHub first.`];
    }
    if (!filing || filing.state !== 'stopped') return [];
    const a = filing.issues.find((j) => j.state === 'ambiguous'), out = [];
    if (filing.reason) out.push(`The filing stopped: ${filing.reason}`);
    if (a) {
      out.push(`${issueRef(a.at, multi)}, "${a.title}", may be on GitHub: its create was asked and gave no link. Look for it on GitHub.`);
      if (!filing.repo || !filing.digest) out.push(`If it is there, run \`conveyor.sh plan file ${p.id} --found <its link>\`. If it is not, run \`conveyor.sh plan file ${p.id} --not-filed\`.`);
    } else out.push(`Go on with the filing below, or run \`conveyor.sh plan file ${p.id}\`: it goes on from the first step not done.`);
    return out;
  }
  // A journal issue as one line of the receipt.
  function record(j, filing, x, multi) {
    const said = { filed: `filed ${j.url || `#${j.number}`}`, ambiguous: 'ambiguous: may be on GitHub', unfiled: 'not filed', pending: 'pending' }[j.state];
    const rel = releaseState(x, j, filing, multi);
    const heldWord = rel === 'queued' ? 'queued' : rel === 'parent' ? 'held as the parent'
      : rel === 'benefit-hold' ? 'held for no live benefit' : j.ready ? 'held' : 'hold not confirmed yet';
    const more = j.state !== 'filed' ? [] : [heldWord, j.attached === null ? '' : j.attached ? 'attached to parent' : 'not attached yet',
      j.ui ? (j.mockup ? 'mockup registered' : 'mockup not registered yet') : ''].filter(Boolean);
    return [issueRef(j.at, multi), [said].concat(more).join(' · ')];
  }
  const fill = (ctx, el, s) => ctx.text.fill(el, s, '', new Set(), 'why');
  function sourceOf(p, data, n) {
    if (!obj(data) || !Number.isInteger(data.rev) || data.rev !== p.planRev
      || !(data.markdown === null || typeof data.markdown === 'string')
      || data.mockup !== p.batch[0].batchMockup || !Array.isArray(data.issues) || data.issues.length !== n
      || !data.issues.every((x) => obj(x) && typeof x.body === 'string' && typeof x.title === 'string')) return null;
    return data;
  }
  function canEdit(p, source) {
    return source != null && source.rev === p.planRev && typeof source.markdown === 'string' && p.batchFresh === true
      && !p.deletedAt && !p.frozen && p.filing == null && !window.CT_SHELL.planBusy([p]);
  }
  async function fetchSource({ plan: p, repo }, n) {
    const hint = 'Could not read this revision. Reload the page to try again.';
    try {
      const data = await window.PLAN_STATE.get(`api/plans/${encodeURIComponent(p.id)}/draft?repo=${encodeURIComponent(repo)}`);
      const source = sourceOf(p, data, n);
      if (source) return source;
    } catch (cause) {
      throw new Error(hint, { cause });
    }
    throw new Error(hint);
  }
  function readSource(api, st, n) {
    const p = api.plan;
    if (st.read?.rev === p.planRev && st.read.frozen === p.frozen) return st.read;
    const read = { rev: p.planRev, frozen: p.frozen, message: 'Reading the saved draft…' };
    st.read = read;
    fetchSource(api, n).then((source) => { read.source = source; })
      .catch((error) => { read.message = error.message; })
      .finally(api.paint);
    return read;
  }
  const normWs = (s) => String(s || '').replace(/\r\n?/g, '\n').split('\n').map((l) => l.trimEnd()).join('\n').trim();
  // Whether the saved draft source body differs from the filed preview body beyond whitespace and a trailing
  // `Plan: <name> [<hex>]` footer added by heldform().
  function bodyDiffers(filed, source) {
    if (typeof source !== 'string') return false;
    const f = normWs(filed), r = normWs(source);
    if (f === r) return false;
    return f.replace(/(?:^|\n+)Plan:[ \t]+\S+(?:[ \t]+[0-9a-f]+)?$/, '').trim() !== r;
  }
  const TASK_META = /^(?:Labels|Benefit|Guards|Depends on|Mockup lines|Plan|Visible change approved):/i;
  const TASK_HEAD = /^#{1,6}[ \t]+(?:cause|what to build)[ \t]*$/i;
  function addLabels(raw, seen, labels) {
    for (const s of raw.split(',').map((x) => x.trim()).filter(Boolean)) {
      if (!seen.has(s)) { seen.add(s); labels.push(s); }
    }
  }
  // Extract a task's summary sentence and label pills from an issue body, skipping fenced blocks, headings and
  // metadata headers (`Labels:`, `Depends on:`, `Plan:`, etc.). Prefers `Benefit:`, then the first prose line under
  // `## Cause` or `## What to build`, then the first remaining prose line, then `Guards:`.
  function taskSummaryOf(body) {
    if (typeof body !== 'string' || !body.trim()) return { summary: '', labels: [] };
    const labels = [], seen = new Set();
    let benefit = '', guards = '', section = '', first = '', inTarget = false;
    for (const line of window.PLAN_MD.unfencedLines(body)) {
      if (/^#{1,6}(?:[ \t]|$)/.test(line)) { inTarget = TASK_HEAD.test(line); continue; }
      const lm = /^Labels:[ \t]*(.*)$/i.exec(line);
      if (lm) { addLabels(lm[1], seen, labels); continue; }
      const bm = /^Benefit:[ \t]*(.*)$/i.exec(line);
      if (bm) { benefit ||= bm[1].trim(); continue; }
      const gm = /^Guards:[ \t]*(.*)$/i.exec(line);
      if (gm) { guards ||= gm[1].trim(); continue; }
      if (TASK_META.test(line)) continue;
      if (inTarget) section ||= line;
      first ||= line;
    }
    return { summary: benefit || section || first || guards, labels };
  }
  const mdBody = (h, body) => {
    const box = h('div', 'plan-file-body');
    box.append(window.PLAN_MD.el(h, body));
    return box;
  };
  function disclosure(h, label, body, key, tip) {
    const d = h('details', 'plan-file-md'), summary = h('summary', null, label);
    d.dataset.markdown = key;
    if (tip) summary.title = tip;
    d.append(summary, mdBody(h, body));
    return d;
  }
  function reviseBox(h, ctx, api) {
    const { dr, plan: p } = api, box = h('div', 'plan-revise');
    const input = h('textarea', 'field'), busy = api.busy || dr.live?.id === p.id;
    dr.reviseText ||= {};
    input.id = 'plan-revise-input';
    const label = h('label', null, 'Revise');
    label.htmlFor = input.id;
    input.placeholder = 'Tell the planner what to change…';
    input.rows = 2;
    input.value = dr.reviseText[p.id] || '';
    input.disabled = busy;
    const send = api.button(h, 'Revise plan', 'btn btn-primary', 'plan-revise-send',
      busy || !input.value.trim(), () => api.revise(input.value));
    send.title = 'Revise plan (Cmd+Enter or Ctrl+Enter)';
    send.append(' ', window.PLAN_START.costHintEl(h, ctx, p, api.seat, 'draft'));
    const hint = window.PLAN_STATE.submitHint(h, 'to revise', 'board-from plan-key-hint plan-revise-hint');
    input.addEventListener('input', () => {
      dr.reviseText[p.id] = input.value;
      send.disabled = busy || !input.value.trim();
    });
    input.addEventListener('keydown', (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      if (!send.disabled) send.click();
    });
    box.append(label, input, send, hint);
    return box;
  }
  const OUTDATED = 'The decisions or mockup changed.';
  function planSource(h, ctx, api, read) {
    const { plan: p } = api, { source } = read;
    if (!source) return h('p', 'board-from', read.message);
    const card = h('article', 'plan-stage plan-source'), top = h('div', 'plan-bar-row');
    const frozen = p.frozen || p.filing != null, current = frozen || p.batchFresh === true;
    top.append(h('h3', 'grow', current ? 'Plan · current' : 'Plan · outdated'));
    card.append(top);
    if (frozen) card.append(h('small', null, 'Filing froze this batch. You can read it here.'));
    else if (!current) card.append(h('small', null, OUTDATED));
    if (!frozen) card.append(reviseBox(h, ctx, api));
    if (source.markdown === null) card.append(h('small', null, 'This batch names another plan file. You can read its issues below.'));
    else {
      card.append(window.PLAN_MD.el(h, source.markdown));
      if (!frozen) {
        top.append(api.button(h, 'Edit draft', 'btn', 'plan-edit', api.busy || !canEdit(p, source),
          () => window.PLAN_FILE_EDIT.editor(h, ctx, api, source.issues.length, { fill, canEdit, fetchSource })));
      }
    }
    return card;
  }
  function editIssue(h, ctx, api, source, at, recovery = false) {
    return api.button(h, recovery ? `Edit issue ${at}` : 'Edit issue', recovery ? 'btn btn-primary' : 'btn',
      (recovery ? 'plan-fix-' : 'plan-edit-issue-') + at, api.busy,
      () => window.PLAN_FILE_EDIT.editor(h, ctx, api, source.issues.length, { fill, canEdit, fetchSource }, at));
  }
  function issueEl(h, ctx, x, j, st, api, source, multi, multiDeps, visibleRule, filing) {
    const raw = source?.issues[x.at - 1];
    const s = issueBadgeCopy(x, j, st.yes[x.at], visibleRule, { filing, multi }), card = h('article', `plan-file-issue${x.role === 'Parent' ? ' plan-file-umbrella' : ''}`), top = h('div', 'plan-bar-row');
    card.dataset.at = String(x.at);
    const id = issueChipOf(x, multiDeps), idChip = ctx.chip(id.text, 'info');
    if (id.title) idChip.title = id.title;
    top.append(idChip, fill(ctx, h('strong', 'plan-file-title'), x.title));
    if (canEdit(api.plan, source)) top.append(editIssue(h, ctx, api, source, x.at));
    const states = h('div', 'plan-bar-row plan-file-states');
    ['created', 'held', 'attached', 'visible', 'benefit', 'mockup'].forEach((k) => {
      if (k === 'attached' && (!j || j.attached === null)) return;
      const c = ctx.chip('', s[k].tone);
      fill(ctx, c.lastChild, s[k].text);
      c.dataset.state = k; c.title = s[k].title;
      states.append(c);
    });
    card.append(top, states);
    if (!j && ['ask', 'changed', 'yes'].includes(s.need)) {
      const approved = s.need === 'yes';
      const v = h('div', 'why-block plan-file-visible' + (approved ? ' approved' : ''));
      const wording = h('div', 'why-line');
      wording.append(h('strong', 'why-label', `${SEE.slice(3)}: `), fill(ctx, h('span'), s.text));
      v.append(wording, api.button(h, approved ? 'Approved ✓' : 'Approve wording',
        approved ? 'btn btn-sm btn-quiet' : 'btn btn-sm btn-primary', `plan-file-yes-${x.at}`,
        api.busy || approved, () => api.approve(x.at, s.text)));
      card.append(v);
    }
    card.append(disclosure(h, 'Issue body (as filed)', x.body, x.pos, multi && hasDepRefs(x.body) ? DEP_TIP : ''));
    if (raw && bodyDiffers(x.body, raw.body)) {
      card.append(disclosure(h, 'Draft source Markdown (differs from filed body)', raw.body, `source-${x.at}`, multi && hasDepRefs(raw.body) ? DEP_TIP : ''));
    }
    window.PLAN_ACTIONS.appendIssueLink(h, card, j);
    return card;
  }
  function resolveEl(h, ctx, api, filing, x, multi) {
    const { repo, digest } = filing, row = h('div', 'plan-bar-row'), ref = issueRef(x.at, multi);
    const answer = { journalSha: digest, at: x.at };
    const queueBlocked = Boolean(filing?.queue && !filing?.queued && api.noRelease);
    function match() {
      if (queueBlocked) return;
      const box = h('dialog', 'modal-card plan-confirm'), head = h('div', 'plan-start-foot');
      const label = h('label', 'plan-name', 'Issue link'), input = h('input', 'field'), error = h('div', 'why-block');
      input.type = 'url';
      input.maxLength = 2048;
      label.append(input);
      error.setAttribute('role', 'alert');
      const close = () => { box.remove(); ctx.focusQuiet(document.getElementById('plan-found')); };
      box.setAttribute('aria-label', `Match ${ref}`);
      head.append(h('h2', 'grow', `Match ${ref}`), api.button(h, 'Close', 'btn btn-quiet', 'plan-match-close', false, close));
      box.append(head, label, error, api.button(h, 'Check link', 'btn btn-primary', 'plan-check-link', false, () => {
        const url = input.value.trim(), n = window.PLAN_ACTIONS.issueNumber(url);
        if (!n || url.length > 2048 || url !== `${repo}/issues/${n}` || filing.issues.some((j) => String(j.number) === n)) {
          return fill(ctx, error, `Use the link of another issue in ${repo}.`);
        }
        close();
        api.resolve({ ...answer, resolution: 'found', url }, `Claim issue #${n} for ${ref} after verification. Finish the remaining work.`);
      }));
      box.addEventListener('cancel', close);
      document.body.append(box);
      if (box.showModal) box.showModal();
      else box.open = true;
      ctx.focusQuiet(input);
    }
    const found = api.button(h, 'Found issue', 'btn', 'plan-found', api.busy || queueBlocked, match);
    const absent = api.button(h, 'Checked · no issue', 'btn btn-primary', 'plan-absent', api.busy || queueBlocked, () =>
      api.resolve({ ...answer, resolution: 'absent' }, `You checked GitHub and found no ${ref}. Create it now. Finish the remaining work.`));
    if (queueBlocked) found.title = absent.title = NO_RELEASE_WHY;
    row.append(found, absent);
    return row;
  }
  // The filing journal of plan p: what to do next, then an issue a line.
  function receiptEl(h, ctx, api, filing, list, multi) {
    const p = api.plan;
    const stop = filing.state === 'stopped' || filing.ended, r = h('div', `why-block plan-file-receipt${stop ? ' plan-file-stopped' : ''}`);
    r.dataset.by = stop ? 'code' : 'owner';
    r.append(h('strong', 'why-label', `Filing receipt (${filing.ended ? 'its command ended' : filing.state})`));
    recovery(p, filing, multi).forEach((l) => r.append(fill(ctx, h('span', 'why-line plan-file-step'), l)));
    const a = filing.issues.find((j) => j.state === 'ambiguous');
    if (filing.state === 'stopped' && a && filing.repo && filing.digest) {
      const x = list[a.at - 1];
      r.append(fill(ctx, h('strong'), `Check the title and body in ${filing.repo} before you continue.`),
        fill(ctx, h('span'), x.title), mdBody(h, x.body), resolveEl(h, ctx, api, filing, x, multi));
    }
    if (filing.queue && filing.queued) {
      let queuedCount = 0;
      const bheld = [];
      filing.issues.forEach((j) => {
        const rel = releaseState(list[j.at - 1], j, filing, multi);
        if (rel === 'queued') queuedCount += 1;
        else if (rel === 'benefit-hold') bheld.push(`${issueRef(j.at, multi)} (#${j.number})`);
      });
      const summary = bheld.length
        ? `${queuedCount ? `${queuedCount} queued` : 'No issue queued'}; held for no live benefit: ${bheld.join(', ')}.`
        : queuedCount ? `${queuedCount} ${queuedCount === 1 ? 'issue' : 'issues'} queued.` : '';
      if (summary) r.append(fill(ctx, h('span', 'why-line plan-file-step'), summary));
    }
    filing.issues.forEach((j) => { const [at, said] = record(j, filing, list[j.at - 1], multi), row = h('span', 'why-line plan-file-record'); row.dataset.at = String(j.at); row.append(h('strong', null, `${at} `), fill(ctx, h('span'), said)); r.append(row); });
    return r;
  }
  // What a redraw of root must keep of the issues drawn in it: the preview's scroll and each open Markdown body, by
  // its issue's at, of the same plan. The function it gives puts both back on the new draw, once it is in the page.
  function hold(root) {
    const restorePicker = window.PLAN_PICKER?.hold?.(root);
    const box = root.querySelector('#plan-file-preview');
    if (!box) return () => restorePicker?.();
    const top = box.scrollTop, plan = box.dataset.plan;
    const open = new Set(Array.from(box.querySelectorAll('[data-markdown][open]'), (d) => d.dataset.markdown));
    return () => {
      restorePicker?.();
      const now = root.querySelector('#plan-file-preview');
      if (!now || now.dataset.plan !== plan) return;
      now.querySelectorAll('[data-markdown]').forEach((d) => { d.open = open.has(d.dataset.markdown); });
      now.scrollTop = top;
    };
  }
  // The heading of the decisions of a plan whose batch has n issues: before the planner stores a batch (none), there is
  // no batch to lock them in.
  const decisionsHead = (n) => (n > 0 ? 'Decisions locked in this batch' : 'Decisions saved in the plan');
  function settledRow(d, i) {
    const option = d.options.find((o) => o.id === d.chosen);
    return {
      id: d.id,
      title: `${i + 1}. ${d.title}`,
      status: option ? `Option ${option.id}: ${option.name}` : 'Not chosen yet',
      chosen: Boolean(option),
      hint: `Open decision ${i + 1}: ${d.title}`,
    };
  }
  function decisionsEl(h, ctx, p, n, api) {
    const card = h('div', 'plan-summary'), { list } = window.PLAN_DEC.decisionsOf(p);
    card.setAttribute('aria-label', decisionsHead(n));
    if (!list.length) card.append(h('span', 'board-from', 'The plan has no saved decision.'));
    list.forEach((d, i) => {
      const item = settledRow(d, i);
      const row = api.button(h, '', 'plan-file-dec', `plan-settled-${i + 1}`, false, () => api.openDecision(item.id));
      row.dataset.decision = item.id;
      row.title = item.hint;
      row.append(fill(ctx, h('strong'), item.title), fill(ctx, h('span', item.chosen ? 'chosen' : ''), item.status));
      card.append(row);
    });
    return card;
  }
  // A mockup line that draws a control: MOCKUPCTL of commands/parts.sh, which its awk matches after tolower() (so here
  // with i, which also keeps A-Z out of the class after the tag).
  const MOCKUPCTL = /<(button|h[1-6]|a|select|summary|nav)([^a-z0-9_]|$)|role="tab"/i;
  // The label of control el, as the filing's label check reads it (labels() of pylib/foreman/mockup_labels.py): the
  // text it holds, each run of white space made one space; a select's is the option it shows (the last marked
  // selected, or else the first not disabled), by its label attribute when that is not empty, or else by its text; a
  // nav has none (its links and buttons have their own).
  function labelOf(el) {
    const one = (t) => String(t || '').replace(/\s+/g, ' ').trim(), tag = el.localName;
    if (tag === 'nav') return '';
    if (tag !== 'select') return one(el.textContent);
    const opts = Array.from(el.querySelectorAll('option'));
    const pick = opts.filter((o) => o.hasAttribute('selected')).pop() || opts.find((o) => !o.hasAttribute('disabled'));
    return pick ? one(pick.getAttribute('label') || pick.textContent) : '';
  }
  // The control map of mockup source html (its text as stored; the mockup the batch names, mockupOf) and batch list
  // (batchOf's): rows, a {line, tag, label, ats} for each line MOCKUPCTL counts, ats the issueRef(x.at, multi)
  // (`@k` for a batch, `Issue 1` for a standalone issue) of each issue whose range (mockupRanges, the engine's
  // own reading) holds it, in batch order; bad, a line for each issue whose `Mockup lines:` line the filing refuses,
  // with its refusal. tag: the tag
  // matched, or the one whose start tag holds role="tab" ('tab' when no tag holds it). The label is that of the
  // control's own markup alone, from its start tag to its own end tag (or the end of the text), read by the browser's
  // HTML parser (labelOf): so its text on later lines and a select's option are read whole, and no other part of the
  // mockup (a comment, a script, a tag left open, such as an <iframe> named in a script comment) can change it. A
  // control in a script's template string is read the same way: its label is then the text it holds in the source.
  function controlRows(html, list, multi = list.length > 1) {
    const src = String(html), lines = src.split('\n');
    const bad = [], ranges = list.map((x) => {
      const r = x.ui ? x.mockupRanges : [];
      if (typeof r === 'string') bad.push(`The filing will refuse ${issueRef(x.at, multi)}: ${r}`);
      return Array.isArray(r) ? r : [];
    });
    const rows = [];
    let off = 0;
    lines.forEach((l, i) => {
      const m = MOCKUPCTL.exec(l), line = i + 1;
      if (m) {
        const start = m[1] ? off + m.index : src.lastIndexOf('<', off + m.index);
        const t = start < 0 ? null : /^<([a-z][a-z0-9-]*)/i.exec(src.slice(start, start + 64));
        const tag = t ? t[1].toLowerCase() : 'tab';
        const end = t ? new RegExp(`</${tag}(?=[\\s/>])[^>]*>?`, 'ig') : null;
        if (end) end.lastIndex = start;
        const close = end && end.exec(src), stop = close ? close.index + close[0].length : src.length;
        const box = t ? new window.DOMParser().parseFromString(`<template>${src.slice(start, stop)}</template>`, 'text/html').querySelector('template') : null;
        const el = box && box.content.firstElementChild;
        rows.push({ line, tag, label: el ? labelOf(el) : '',
          ats: list.filter((x, k) => ranges[k].some(([a, b]) => a <= line && line <= b)).map((x) => issueRef(x.at, multi)) });
      }
      off += l.length + 1;
    });
    return { rows, bad };
  }
  // The mockups of plan record p: list ({name, digest}, the record's order, the last the newest), those read whole (a
  // second one of a name is left out), and bad, the count left out.
  function versionsOf(p) {
    const raw = obj(p) && Array.isArray(p.mockups) ? p.mockups : [], seen = new Set(), list = [];
    raw.forEach((v) => {
      if (!obj(v) || typeof v.name !== 'string' || !NAME.test(v.name) || typeof v.sha256 !== 'string' || !SHA.test(v.sha256) || seen.has(v.name)) return;
      const from = Array.isArray(v.from) ? v.from.filter((s) => typeof s === 'string' && s.trim()) : [];
      seen.add(v.name); list.push({ name: v.name, digest: v.sha256, ...(from.length ? { from } : {}) });
    });
    return { list, bad: raw.length - list.length };
  }
  // Count lines in the stored source. The cleaned preview can omit controls and shift line numbers.
  const docs = new Map();
  const docUrl = (repo, plan, v) => `plan/mockup?repo=${encodeURIComponent(repo)}&id=${encodeURIComponent(plan.id)}&name=${encodeURIComponent(v.name)}&sha256=${v.digest}&source=1`;
  function docState(repo, plan) {
    if (!repo || !obj(plan)) return null;
    const m = mapOf(versionsOf(plan).list, batchOf(plan));
    if (!m.v) return null;
    const doc = docs.get(docUrl(repo, plan, m.v));
    if (!doc) return 'unread';
    if (doc.failed) return doc.plan === plan ? ['failed', doc.failed] : 'retry';
    return typeof doc.text === 'string' ? 'ready' : 'loading';
  }
  function readDoc(repo, plan, v, done) {
    const url = docUrl(repo, plan, v);
    const was = docs.get(url);
    if (was && !(was.failed && was.plan !== plan)) return was;
    const doc = { plan };
    docs.set(url, doc);
    window.PLAN_STATE.get(url, (res) => {
      if (!res.ok) throw new Error(`the server answered ${res.status}`);
      const type = res.headers?.get('Content-Type') || '';
      if (type.split(';')[0].trim() !== 'text/plain') throw new Error(`the server gave ${type || 'no type'}, not the source as text/plain: restart the Board's server`);
      return res.text();
    }).then((text) => { doc.text = text; }).catch((e) => { doc.failed = e.message || String(e); }).finally(done);
    return doc;
  }
  // The mockup version of the control map of a plan whose versions are vs (versionsOf's list, oldest first)
  // and whose batch list (batchOf's) names a mockup or none: {v} the version the batch names, as the filing checks the
  // batch against it, else the newest; {why} when the batch names one the plan does not list, or one whose digest is
  // not the batch's (batchMockupSha: a filing froze it, then the mockup was saved again under that name); {} when the
  // plan has no version.
  // Bug: the map read the newest version, so a shorter mockup saved after the batch showed a refusal the filing never
  // gives; and it matched the name alone, so a filed batch's chips went on the controls of a mockup saved again.
  function mockupOf(vs, list) {
    const name = list.length ? list[0].batchMockup : null, sha = list.length ? list[0].batchMockupSha : undefined;
    if (!vs.length) return {};
    if (name === null) return { v: vs[vs.length - 1] };
    const v = vs.find((x) => x.name === name);
    if (!v) return { why: `The batch names the mockup ${name}, which the plan does not list.` };
    if (sha !== undefined && v.digest !== sha) return { why: `The mockup \`${name}\` was saved again after the batch was filed with it, so the map does not show it.` };
    return { v };
  }
  // The mockup of the control map of versions vs and batch b (batchOf's): mockupOf's, or {why} for a refused batch,
  // which names no mockup the Board can read (planbatch() refuses one whose mockup the plan no longer has).
  // Bug: a refused batch was drawn on the newest mockup, with No issue chips, in place of the one it names.
  function mapOf(vs, b) {
    if (b.missingMockup) return { why: `The batch names the mockup \`${b.missingMockup}\`, which the plan no longer has.` };
    if (b.refused) return { why: 'The stored batch is refused, so the map shows no mockup. Run preflight to see why, such as a mockup the batch names that the plan no longer has.' };
    return mockupOf(vs, b.list);
  }
  function showControls(vs, b) {
    const m = mapOf(vs, b);
    return Boolean(m.v || m.why || b.list.some((x) => x.ui));
  }
  // The Mockup control map of plan p and its batch b (batchOf's), built like decisionsEl: a row a control line of the
  // mockup version mapOf picks, its source as readDoc reads it (once a version; api.paint draws it once
  // read). Each refusal shows through the shared text part, so a value in backticks is a code span.
  function controlsEl(h, ctx, api, b, multi) {
    const p = api.plan, card = h('div', 'why-block plan-file-controls'), m = mapOf(versionsOf(p).list, b);
    const bad = (s) => { const c = ctx.chip('', 'bad'); fill(ctx, c.lastChild, s); return c; };
    const heading = h('strong', 'why-label', 'Mockup control map');
    heading.title = 'Interactive controls found in the saved mockup source and which issue covers each line.';
    card.append(heading);
    if (m.why) { card.append(bad(m.why)); return card; }
    if (!m.v) { card.append(h('span', 'why-line board-from', 'The plan has no mockup.')); return card; }
    const doc = readDoc(api.repo, p, m.v, api.paint);
    if (doc.failed) { card.append(bad(`The mockup could not be read: ${doc.failed}`)); return card; }
    if (typeof doc.text !== 'string') { card.append(h('span', 'why-line board-from', 'Reading the mockup')); return card; }
    const rs = controlRows(doc.text, b.list, multi);
    rs.bad.forEach((s) => card.append(bad(s)));
    const { rows } = rs;
    if (rows.length === 0 && rs.bad.length === 0) {
      card.append(h('span', 'why-line board-from', 'No interactive controls detected in this mockup.'));
      return card;
    }
    rows.forEach((r) => {
      const row = h('span', 'why-line plan-bar-row plan-file-ctl');
      row.dataset.line = String(r.line);
      row.append(fill(ctx, h('span'), `M${r.line} ${r.tag} "${r.label}"`), ...(r.ats.length ? r.ats.map((at) => ctx.chip(at, 'info')) : [ctx.chip('No issue', 'warn')]));
      card.append(row);
    });
    return card;
  }
  function refusalEl(h, ctx, api, text) {
    const p = api.plan;
    const why = h('div', 'why-block plan-file-refusal');
    why.dataset.by = 'code';
    why.append(h('strong', 'why-label', 'First refusal from the batch validator:'));
    fill(ctx, why, text);
    const fixes = h('div', 'plan-bar-row');
    const draftAgain = api.button(h, 'Draft again', 'btn', 'plan-file-draft',
      api.busy || Boolean(window.PLAN_REVIEW.draftWhy(p)) || window.CT_SHELL.planAtCap(p), () => api.draft(p));
    draftAgain.append(' ', window.PLAN_START.costHintEl(h, ctx, p, api.seat, 'draft'));
    fixes.append(draftAgain);
    why.append(fixes);
    return why;
  }
  function taskRowEl(h, ctx, x) {
    const row = h('div', 'task-row');
    row.id = 'task-' + x.at;
    row.tabIndex = -1;
    const { summary, labels } = taskSummaryOf(x.body);
    row.append(fill(ctx, h('strong'), `${x.at}. ${x.title}`));
    if (labels.length) {
      const tags = h('span', 'gh-tags');
      labels.forEach((l) => tags.append(fill(ctx, h('span', 'gh-label'), l)));
      row.append(tags);
    }
    if (summary) row.append(window.PLAN_MD.inline(h, h('div'), summary));
    return row;
  }
  function preflightBtn(h, api, ps, disabled) {
    const btn = api.button(h, ps.label, ps.passed ? 'btn plan-preflight-btn is-passed' : 'btn plan-preflight-btn', 'plan-preflight', disabled, api.preflight);
    btn.title = ps.title;
    if (ps.state === 'running') btn.setAttribute('aria-busy', 'true');
    return btn;
  }
  function preflightLine(g, ps) {
    if (ps.passed) return g.why ? `${g.why} ${ps.summary}.` : ps.summary;
    return g.why;
  }
  function fileBtnEl(h, api, g, filing, noRelease) {
    const label = g.label;
    const queueBlocked = Boolean(filing?.queue && !filing?.queued && noRelease);
    const continueTip = filing?.queue && !filing?.queued
      ? (filing.issues.length > 1
        ? 'Continue filing; the parent stays held and eligible children are released after filing.'
        : 'Continue filing; the issue is released after filing when live benefit is stated.')
      : 'Continue filing the remaining held issues on GitHub.';
    const btn = api.button(h, label, 'btn btn-ok', 'plan-file', api.busy || queueBlocked || !(g.ok || g.preflight), () => api.file(g.preflight));
    btn.title = queueBlocked ? g.queueWhy
      : filing ? (g.why || continueTip)
        : g.ok || g.preflight ? HELD_FILE_TIP : `${g.why} ${HELD_FILE_TIP}`;
    return btn;
  }
  function fileQueueBtnEl(h, api, g, filing, noRelease) {
    const running = Boolean(filing && filing.state === 'filing' && !filing.ended);
    if (filing && !running) return null;
    const disabled = Boolean(api.busy || running || noRelease || !(g.ok || g.preflight));
    const btn = api.button(h, g.queueLabel, 'btn', 'plan-file-queue', disabled, () => api.file(g.preflight, true));
    btn.title = noRelease ? `${NO_RELEASE_WHY} ${QUEUE_FILE_TIP}`
      : running ? (g.why || QUEUE_FILE_TIP)
        : g.ok || g.preflight ? QUEUE_FILE_TIP : `${g.why} ${QUEUE_FILE_TIP}`;
    return btn;
  }
  const COPY_MS = 2000;
  const COPY_MISS = 'No saved plan Markdown is loaded.';
  const COPY_STATUS = {
    ok: { label: '✓ Copied', title: '' },
    unavailable: { label: 'Copy unavailable', title: 'Clipboard access is not available in this browser.' },
    error: { label: 'Copy failed', title: 'Could not copy Markdown to the clipboard.' },
  };
  function readMarkdown(plan, r) {
    if (!plan || !Number.isInteger(plan.planRev) || !r) return { md: null, title: COPY_MISS };
    if (r.rev !== undefined && r.rev !== plan.planRev) return { md: null, title: COPY_MISS };
    if (!r.source) return { md: null, title: typeof r.message === 'string' && r.message.trim() ? r.message : COPY_MISS };
    const src = obj(r.source);
    if (!src || src.rev !== plan.planRev) return { md: null, title: COPY_MISS };
    if (src.markdown === null) return { md: null, title: 'This batch names another plan file, so no saved plan Markdown is loaded.' };
    if (typeof src.markdown === 'string' && src.markdown.trim()) return { md: src.markdown, title: '' };
    return { md: null, title: COPY_MISS };
  }
  // Button state for Copy Markdown and Download .md: enabled only when read holds saved Markdown for p's current
  // planRev. Inline copy confirmation or error persists for COPY_MS across polling redraws on the same planRev.
  function copyMarkdownState(p, read, copy, now = Date.now()) {
    const plan = obj(p), { md, title } = readMarkdown(plan, obj(read));
    if (!md) return { disabled: true, label: 'Copy Markdown', title, markdown: null };
    const c = obj(copy), active = Boolean(c && (c.rev === undefined || c.rev === plan.planRev) && Number.isFinite(c.until) && now < c.until);
    const shown = active && Object.hasOwn(COPY_STATUS, c.status) ? COPY_STATUS[c.status] : null;
    return { disabled: false, ...(shown || { label: 'Copy Markdown', title: '' }), markdown: md };
  }
  const slug = (s) => String(s || '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 64).replace(/-+$/, '');
  function markdownFilename(p) {
    if (!obj(p)) return 'plan.md';
    const title = slug(window.PLAN_ACTIONS.nameOf(p)), id = slug(p.id);
    return `${title || (id ? `plan-${id}` : 'plan')}.md`;
  }
  function setCopyState(api, st, rev, status) {
    const entry = { rev, status, until: Date.now() + COPY_MS };
    st.copy = entry;
    if (st.copyTimer) window.clearTimeout(st.copyTimer);
    st.copyTimer = window.setTimeout(() => {
      if (st.copy !== entry) return;
      st.copyTimer = null;
      api.paint();
    }, COPY_MS);
    api.paint();
  }
  function copyMarkdown(api, st, rev, text) {
    const clip = window.navigator?.clipboard;
    if (!clip || typeof clip.writeText !== 'function') {
      setCopyState(api, st, rev, 'unavailable');
      return;
    }
    Promise.resolve().then(() => clip.writeText(text)).then(
      () => setCopyState(api, st, rev, 'ok'),
      () => setCopyState(api, st, rev, 'error'),
    );
  }
  function downloadMarkdown(h, p, markdown) {
    if (!window.URL || typeof window.URL.createObjectURL !== 'function' || typeof window.Blob !== 'function') return;
    const url = window.URL.createObjectURL(new window.Blob([markdown], { type: 'text/markdown;charset=utf-8' }));
    const a = h('a');
    a.href = url;
    a.download = markdownFilename(p);
    document.body.append(a);
    try {
      a.click();
    } finally {
      a.remove();
      if (typeof window.URL.revokeObjectURL === 'function') window.URL.revokeObjectURL(url);
    }
  }
  function markdownActions(h, api, st, read) {
    const p = api.plan, ms = copyMarkdownState(p, read, st.copy, Date.now());
    const copyBtn = api.button(h, ms.label, 'btn btn-quiet', 'plan-md-copy', ms.disabled,
      () => copyMarkdown(api, st, p.planRev, ms.markdown));
    copyBtn.setAttribute('aria-live', 'polite');
    if (ms.title) copyBtn.title = ms.title;
    const dlBtn = api.button(h, 'Download .md', 'btn btn-quiet', 'plan-md-download', ms.disabled,
      () => downloadMarkdown(h, p, ms.markdown));
    if (ms.disabled && ms.title) dlBtn.title = ms.title;
    return [copyBtn, dlBtn];
  }
  function docActions(h, ctx, api, draft, list, st, read) {
    const p = api.plan, actions = h('div', 'plan-bar-row');
    actions.append(window.PLAN_REVIEW.draftButton(h, ctx, api, draft));
    if (draft.primary && draft.why) actions.append(fill(ctx, h('small', 'board-from'), draft.why));
    const reviewWhy = window.PLAN_REVIEW.reviewDrawerWhy(p);
    const review = api.button(h, 'Review with another model', 'btn btn-quiet', 'btn-open-drawer', Boolean(reviewWhy), api.review);
    if (reviewWhy) review.title = reviewWhy;
    actions.append(review, ...markdownActions(h, api, st, read));
    if (p.issueNum) {
      actions.append(api.button(h, `Update GitHub issue #${p.issueNum}`, 'btn btn-primary', 'btn-update-issue',
        api.busy || !list.length || !p.batchFresh, api.update));
    }
    return { actions, review };
  }
  function documentEl(h, ctx, api, list, draft, st, read) {
    const p = api.plan, section = h('section', 'plan-doc'), head = h('header', 'plan-doc-head');
    const { actions, review } = docActions(h, ctx, api, draft, list, st, read);
    head.append(h('h2', 'eyebrow', 'Implementation plan'), actions);
    section.append(head);
    if (!p.filing && !p.frozen) {
      const points = window.PLAN_FILE_EDIT.pointsEl(h, ctx, api, list, read?.source, { fill, canEdit, fetchSource });
      if (points) section.append(points);
    }
    if (p.unappliedCount > 0) section.append(window.PLAN_REVIEW.redraftRowEl(h, ctx, api, (el, s) => fill(ctx, el, s), draft));
    if (typeof p.draftRepair === 'string' && p.draftRepair.trim()) {
      const bar = h('div', 'plan-preflight-summary plan-draft-repair');
      bar.append(ctx.chip('Draft repaired', 'info'), fill(ctx, h('span'), p.draftRepair.trim()));
      section.append(bar);
    }
    const status = window.PLAN_REVIEW.statusEl(h, ctx, api, review);
    if (status) section.append(status);
    const shots = Array.isArray(p.shots) ? p.shots.filter((x) => x?.id && x.name) : [];
    if (shots.length) {
      const base = `api/plans/${encodeURIComponent(p.id)}/shots/`;
      section.append(h('h2', null, 'Attached reference screenshots'), window.PLAN_START.thumbnails(h, api,
        shots.map(({ id, name }) => ({ name, src: base + encodeURIComponent(id) + '?repo=' + encodeURIComponent(api.repo) }))));
    }
    section.append(h('h2', null, 'Settled decisions'), decisionsEl(h, ctx, p, list.length, api));
    const tasks = h('section', 'plan-tasks');
    tasks.append(h('h2', null, 'Implementation tasks'));
    if (list.length) {
      tasks.append(api.button(h, 'Go to Preflight & File →', 'btn btn-sm btn-primary', 'plan-go-file', false,
        () => document.getElementById('plan-file-step').click()));
    }
    if (p.batch == null) {
      const msg = window.CT_SHELL.planDraftInFlight(p)
        ? 'Drafting the plan and issues. Tasks will appear here when the draft finishes.'
        : `No draft yet. Click ${draft.label} to create the tasks.`;
      tasks.append(fill(ctx, h('p', 'board-from'), msg));
    }
    tasks.append(...list.map((x) => taskRowEl(h, ctx, x)));
    window.PLAN_PICKER?.mount?.(section, h, ctx, api, batchOf(p), list.length > 1);
    if (list.length) section.append(planSource(h, ctx, api, read));
    section.append(tasks);
    return section;
  }
  function busyReason(api, st, ps) {
    if (api.read.failed) return api.read.failed;
    if (api.read.readOnly) return 'This plan is read only.';
    if (st.running) return ps.label;
    return api.plan.live || api.dr.busy ? 'Wait for the current plan action to finish.' : 'The project is no longer on this Board.';
  }
  function filingBar(h, ctx, api, st, b, f, draft, result, source) {
    const p = api.plan, { list, refused } = b, { filing } = f;
    const g = gate(p, st, undefined, Boolean(api.noRelease));
    const ps = preflightSummary(p, b, result, st.yes, Boolean(st.running), f, api.dr.filingPending === p.id);
    const pre = h('div', 'plan-file-pre plan-bar-row');
    pre.id = 'plan-file-bar';
    pre.tabIndex = -1;
    const check = preflightBtn(h, api, ps, api.busy || !(list.length || refused) || Boolean(p.filing));
    if (window.PLAN_ACTIONS.filingStatus(h, ctx, pre, st, ps, filing)) return pre;
    if (ps.issue && canEdit(p, source)) pre.append(editIssue(h, ctx, api, source, ps.issue, true));
    pre.append(check);
    const outdated = draft.primary && list.length > 0;
    const reasons = outdated ? [`Plan · outdated. ${OUTDATED}`, draft.why] : [preflightLine(g, ps)];
    if (api.busy) reasons.push(busyReason(api, st, ps));
    if (check.disabled) {
      if (filing && !g.why) reasons.push(ps.title);
      check.setAttribute('aria-describedby', 'plan-file-reason');
    }
    if (outdated) {
      pre.append(window.PLAN_REVIEW.draftButton(h, ctx, api, draft));
    } else if (!draft.primary) {
      const file = fileBtnEl(h, api, g, filing, api.noRelease);
      const queue = fileQueueBtnEl(h, api, g, filing, api.noRelease);
      for (const btn of [file, queue].filter(Boolean)) {
        pre.append(btn);
        if (btn.disabled) btn.setAttribute('aria-describedby', 'plan-file-reason');
      }
      if (!filing) pre.append(h('small', 'board-from', 'Held issues wait for release in Queue. File and queue releases eligible issues after filing.'));
      if (queue || (filing?.queue && !filing.queued)) reasons.push(g.queueWhy);
    }
    const reason = fill(ctx, h('small', 'board-from plan-preflight-summary'), reasons.filter(Boolean).join(' '));
    reason.id = 'plan-file-reason';
    pre.append(reason);
    return pre;
  }
  function el(h, ctx, api) {
    const p = api.plan, st = stateOf(api.dr, p.id), b = batchOf(p), { list, error, refused } = b, f = filingOf(p, list.length), filing = f.filing;
    const draft = window.PLAN_REVIEW.draftAction(p, api.busy, list.length, filing), section = h('section', 'plan-stage');
    section.id = 'plan-document-view';
    const read = list.length ? readSource(api, st, list.length) : null;
    if (api.dr.sections[p.id] !== 'file' || (p.batch == null && !p.filing)) {
      section.append(documentEl(h, ctx, api, list, draft, st, read));
      return section;
    }
    const box = h('section', 'plan-stage plan-file plan-file-preview'), head = h('div', 'plan-bar-row');
    const result = currentPreflight(p, st.pre);
    box.id = 'plan-file-preview'; box.dataset.plan = p.id;
    const revChip = ctx.chip(`Revision ${p.planRev}`, 'info');
    revChip.title = `Revision ${p.planRev} of this plan`;
    const heading = h('h2', 'board-head', 'Issues');
    heading.id = 'plan-file-heading';
    heading.tabIndex = -1;
    head.append(heading, revChip);
    box.append(head);
    [error, f.error].filter(Boolean).forEach((e) => box.append(ctx.chip(e, 'bad')));
    box.append(filingBar(h, ctx, api, st, b, f, draft, result, read?.source));
    if (result && !result.ok && !filing) box.append(refusalEl(h, ctx, api, result.text));
    const multi = list.length > 1, multiDeps = batchHasDepRefs(list), visibleRule = visibleRuleOf(api.d);
    if (filing) box.append(receiptEl(h, ctx, api, filing, list, multi));
    if (list.length) {
      list.forEach((x) => box.append(issueEl(h, ctx, x, filing ? filing.issues[x.at - 1] : null, st, api, read.source, multi, multiDeps, visibleRule, filing)));
    } else if (refused) box.append(h('p', 'board-from', REFUSED));
    if (showControls(versionsOf(p).list, b)) {
      const details = h('details');
      details.dataset.markdown = 'controls';
      details.append(h('summary', null, 'Mockup controls'), controlsEl(h, ctx, api, b, multi));
      box.append(details);
    }
    section.append(box);
    return section;
  }
  window.PLAN_FILE = { versionsOf, sourceOf, canEdit, batchOf, filingOf, visibleRuleOf, visibleNeed, issueBadgeCopy, stateOf, preKey, currentPreflight, preflightSummary, hasDepRefs, issueChipOf, gate, recovery, hold, decisionsHead, settledRow, controlRows, mockupOf, mapOf, bodyDiffers, taskSummaryOf, showControls, docState, readDoc, copyMarkdownState, markdownFilename, el };
})();
