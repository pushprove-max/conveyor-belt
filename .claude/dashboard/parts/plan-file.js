// SPDX-License-Identifier: Apache-2.0
// Plan's stage 5, File held issues (parts/plan-page.js draws it): the sticky live preview of the plan's batch, @1 (the
// umbrella) to @N in order, each with its exact Markdown body as it is filed, and its Created, Held, Visible change,
// Benefit and Mockup registration states apart, beside the plan's saved decisions (each an Edit link to stage 2), the
// stepper's foot and the chat. The batch and the filing journal are the plan record's batch and
// filing (GET api/plans, which `plan list` fills from planbatch() and planfiling() in lib/planrun.sh), each read whole
// or refused (batchOf, filingOf). Preflight (POST api/plans/<id>/preflight, `plan preflight`) runs each check of the
// filing on the host and files nothing: its answer is kept on the plan's planRev, and its refusal, as a refusal of
// File, is the batch validator's own text. File is armed only when the preflight of this planRev passed and each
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
  // The batch of plan record p: list, its issues {at, pos, title, body, ui, seen, section, approved, benefit} in order
  // (the engine's reading of each, planbatch()); refused when a batch is stored that a filing does not take (the
  // preflight says why); error when it has a batch of a shape this part does not read whole (then none is shown); none
  // with no batch.
  function batchOf(p) {
    const b = obj(p) ? p.batch : null;
    if (b === null || b === undefined) return { list: [], error: '', refused: false };
    if (b === 'refused') return { list: [], error: '', refused: true };
    const ok = Array.isArray(b) && b.length >= 2 && b.every((x, i) => obj(x) && x.at === i + 1 && typeof x.title === 'string' && typeof x.body === 'string'
      && typeof x.ui === 'boolean' && SEEN.includes(x.seen) && (x.section === null || typeof x.section === 'string') && typeof x.approved === 'boolean'
      && BENEFIT.includes(x.benefit));
    if (!ok) return { list: [], error: 'The plan list gave a batch that is not a list of 2 or more issues of the shape the Board reads, in order, so none is shown.', refused: false };
    return { list: b.map((x) => ({ ...x, pos: `@${x.at}` })), error: '', refused: false };
  }
  // The filing journal of plan record p for its batch of n issues: {state, reason, ended, issues by at}, null with none,
  // or error when it is of another shape. ended: its state is filing, but its command no longer runs.
  function filingOf(p, n) {
    const f = obj(p) ? p.filing : null;
    if (f === null || f === undefined) return { filing: null, error: '' };
    const issue = (x, i) => obj(x) && x.at === i + 1 && ISSUE.includes(x.state) && typeof x.title === 'string'
      && (x.url === null || typeof x.url === 'string') && (x.number === null || Number.isInteger(x.number))
      && typeof x.ready === 'boolean' && (x.attached === null || typeof x.attached === 'boolean') && typeof x.ui === 'boolean' && typeof x.mockup === 'boolean';
    if (!obj(f) || !JOURNAL.includes(f.state) || !(f.reason === null || typeof f.reason === 'string') || typeof f.running !== 'boolean'
      || !Array.isArray(f.issues) || f.issues.length !== n || !f.issues.every(issue)) {
      return { filing: null, error: 'The plan list gave a filing journal of a shape the Board does not read, or not of this batch, so its states are not shown.' };
    }
    return { filing: { state: f.state, reason: f.reason || '', ended: f.state === 'filing' && !f.running, issues: f.issues }, error: '' };
  }
  // What the visible change of issue x needs, as the engine reads it (seen): none (no section, or one that says
  // `Nothing visible changes.`), yes (your yes in the Board to this wording), changed (a yes to other wording:
  // cancelled) or ask; text, the section's wording. A `Visible change approved:` line in the batch body is the
  // planner's text, kept whatever the wording becomes, so it is no yes to this wording.
  function visibleNeed(x, yes) {
    const text = x.section;
    if (x.seen !== 'change') return { need: 'none', text };
    if (typeof yes === 'string') return { need: yes === text ? 'yes' : 'changed', text };
    return { need: 'ask', text };
  }
  // Each state of issue x apart, a [word, tone] each: Created, Held, Visible change, Benefit and Mockup registration,
  // from the journal's issue j (none before a filing) and yes, your yes to its wording. Only ready (the filing held it,
  // its built label off) says an issue is held: a filed one may not be held yet (one recorded by --found, or whose hold
  // failed), so while ready is false its hold is not confirmed.
  function statesOf(x, j, yes) {
    const created = !j || j.state === 'pending' ? ['Not created yet', null] : j.state === 'filed' ? [`Created #${j.number}`, 'ok']
      : j.state === 'ambiguous' ? ['Created? Look on GitHub', 'bad'] : ['Not created', 'warn'];
    const held = j && j.state === 'filed' ? (j.ready ? ['Held', 'ok'] : ['Hold not confirmed yet', 'warn']) : ['Held once created', null];
    const v = visibleNeed(x, yes);
    const visible = { none: ['No visible change', null], yes: ['Visible wording approved', 'ok'],
      changed: ['Wording changed: approve it again', 'bad'], ask: ['Visible change needs your yes', 'warn'] }[v.need];
    const benefit = { hold: ['Benefit hold: no live benefit', 'warn'], missing: ['No Benefit line', 'bad'], ok: ['Benefit stated', 'ok'] }[x.benefit];
    const ui = j ? j.ui : x.ui;
    const mockup = !ui ? ['No mockup lines', null] : j && j.mockup ? ['Mockup registered', 'ok'] : ['Mockup to register', 'info'];
    return { created, held, visible, benefit, mockup, need: v.need, text: v.text };
  }
  // The draft's state of plan id: {pre: the last preflight or File answer {rev, ok, text}, yes: your yes by issue at}.
  function stateOf(dr, id) {
    if (!obj(dr.file)) dr.file = {};
    if (!dr.file[id]) dr.file[id] = { pre: null, yes: {} };
    return dr.file[id];
  }
  // The words of the count of batch b (batchOf's): many(n) of its issues, or none for a refused batch, whose count is
  // not known (bug: it showed as a batch of 0 issues).
  const counted = (b, many, none) => (b.refused ? none : many(b.list.length));
  // Whether File may be armed on plan p now, why not, and its button's words.
  function gate(p, st) {
    const b = batchOf(p), { list, error, refused } = b, { filing } = filingOf(p, list.length);
    const no = (why) => ({ ok: false, why, label: counted(b, (n) => `File ${n} held issues`, 'File held issues') });
    if (refused) return no(REFUSED);
    if (error || !list.length) return no('The plan has no batch the Board can read: store one as its decision batch.');
    if (filing && filing.state === 'done') return no('The batch is filed.');
    if (filing && filing.state === 'filing' && !filing.ended) return no('A filing of the batch runs now.');
    if (filing) {
      const a = filing.issues.find((j) => j.state === 'ambiguous');
      return a ? no(`The filing stopped: say what GitHub holds for @${a.at} first, as below.`) : { ok: true, why: '', label: 'Go on with the filing' };
    }
    if (!st.pre || st.pre.rev !== p.planRev) return no(`Run Preflight on rev ${p.planRev} first.`);
    if (!st.pre.ok) return no('The preflight refused the batch: fix it, then run Preflight again.');
    const ask = list.find((x) => !['none', 'yes'].includes(visibleNeed(x, st.yes[x.at]).need));
    if (ask) return no(`Approve the visible change of ${ask.pos} first.`);
    return { ok: true, why: '', label: `File ${list.length} held issues` };
  }
  // What to do after a filing that stopped or whose command ended, a line each; none for a journal that did neither.
  function recovery(p, filing) {
    if (filing && filing.ended) {
      return ['The filing command ended before the filing did.',
        `Go on with the filing below, or run \`conveyor.sh plan file ${p.id}\`. If it was asking GitHub to create an issue when it ended, the filing stops and asks you to look for that issue on GitHub first.`];
    }
    if (!filing || filing.state !== 'stopped') return [];
    const a = filing.issues.find((j) => j.state === 'ambiguous'), out = [];
    if (filing.reason) out.push(`The filing stopped: ${filing.reason}`);
    if (a) {
      out.push(`@${a.at}, "${a.title}", may be on GitHub: its create was asked and gave no link. Look for it on GitHub.`);
      out.push(`If it is there, run \`conveyor.sh plan file ${p.id} --found <its link>\`. If it is not, run \`conveyor.sh plan file ${p.id} --not-filed\`.`);
      out.push('Then the filing goes on from the first issue not filed. No issue is filed twice.');
    } else out.push(`Go on with the filing below, or run \`conveyor.sh plan file ${p.id}\`: it goes on from the first step not done.`);
    return out;
  }
  // A journal issue as one line of the receipt.
  function record(j) {
    const said = { filed: `filed ${j.url || `#${j.number}`}`, ambiguous: 'ambiguous: may be on GitHub', unfiled: 'not filed', pending: 'pending' }[j.state];
    const more = j.state !== 'filed' ? [] : [j.ready ? 'held' : 'hold not confirmed yet', j.attached === null ? '' : j.attached ? 'attached to @1' : 'not attached yet',
      j.ui ? (j.mockup ? 'mockup registered' : 'mockup not registered yet') : ''].filter(Boolean);
    return [`@${j.at}`, [said].concat(more).join(' · ')];
  }
  const fill = (ctx, el, s) => ctx.text.fill(el, s, '', new Set(), 'why');
  function issueEl(h, ctx, x, j, st, api) {
    const s = statesOf(x, j, st.yes[x.at]), card = h('article', `plan-file-issue${x.at === 1 ? ' plan-file-umbrella' : ''}`), top = h('div', 'plan-bar-row');
    card.dataset.at = String(x.at);
    top.append(h('strong', 'plan-file-pos', x.pos));
    if (x.at === 1) top.append(ctx.chip('Umbrella', 'info'));
    top.append(fill(ctx, h('strong', 'plan-file-title'), x.title));
    const states = h('div', 'plan-bar-row plan-file-states');
    [['created', 'Created'], ['held', 'Held'], ['visible', 'Visible change'], ['benefit', 'Benefit'], ['mockup', 'Mockup registration']].forEach(([k, label]) => {
      const c = ctx.chip(s[k][0], s[k][1]);
      c.dataset.state = k; c.title = label;
      states.append(c);
    });
    card.append(top, states);
    if (s.need === 'ask' || s.need === 'changed') {
      const b = h('button', 'btn btn-sm', s.need === 'changed' ? 'Approve the new wording' : 'Approve visible wording');
      b.type = 'button'; b.id = `plan-file-yes-${x.at}`;
      b.addEventListener('click', () => api.approve(x.at, s.text));
      const v = h('div', 'why-block plan-file-visible');
      v.append(h('strong', 'why-label', `${SEE.slice(3)}:`), fill(ctx, h('span'), s.text));
      card.append(v, b);
    }
    const d = h('details', 'plan-file-md'), pre = h('pre', 'plan-file-body', x.body);
    d.append(h('summary', null, 'Exact Markdown body, as it is filed (a Depends on line names @k by its number once @k is filed)'), pre);
    card.append(d);
    return card;
  }
  // The filing journal of plan p: what to do next, then an issue a line.
  function receiptEl(h, ctx, p, filing) {
    const stop = filing.state === 'stopped' || filing.ended, r = h('div', `why-block plan-file-receipt${stop ? ' plan-file-stopped' : ''}`);
    r.dataset.by = stop ? 'code' : 'owner';
    r.append(h('strong', 'why-label', `Filing journal (${filing.ended ? 'its command ended' : filing.state})`));
    recovery(p, filing).forEach((l) => r.append(fill(ctx, h('span', 'why-line plan-file-step'), l)));
    filing.issues.forEach((j) => { const [at, said] = record(j), row = h('span', 'why-line plan-file-record'); row.dataset.at = String(j.at); row.append(h('strong', null, `${at} `), fill(ctx, h('span'), said)); r.append(row); });
    return r;
  }
  // What a redraw of root must keep of the stage 5 drawn in it: the preview's scroll and each open Markdown body, by
  // its issue's at, of the same plan. The function it gives puts both back on the new draw, once it is in the page.
  function hold(root) {
    const box = root.querySelector('#plan-file-preview');
    if (!box) return () => {};
    const top = box.scrollTop, plan = box.dataset.plan;
    const open = new Set(Array.from(box.querySelectorAll('.plan-file-issue'), (c) => (c.querySelector('details.plan-file-md[open]') ? c.dataset.at : null)).filter(Boolean));
    return () => {
      const now = root.querySelector('#plan-file-preview');
      if (!now || now.dataset.plan !== plan) return;
      now.querySelectorAll('.plan-file-issue').forEach((c) => {
        const d = c.querySelector('details.plan-file-md');
        if (d && open.has(c.dataset.at)) d.open = true;
      });
      now.scrollTop = top;
    };
  }
  // The heading of the decisions of a plan whose batch has n issues: before the planner stores a batch (none), there is
  // no batch to lock them in.
  const decisionsHead = (n) => (n > 0 ? 'Decisions locked in this batch' : 'Decisions saved in the plan');
  // The decisions of plan p as saved, which its batch (of n issues) was written from: each with its chosen option and
  // an Edit that opens it in stage 2 (api.decision).
  function decisionsEl(h, ctx, p, api, n) {
    const card = h('div', 'why-block plan-file-decisions'), { list } = window.PLAN_DEC.decisionsOf(p);
    card.append(h('strong', 'why-label', decisionsHead(n)));
    if (!list.length) card.append(h('span', 'why-line board-from', 'The plan has no saved decision.'));
    list.forEach((d) => {
      const row = h('span', 'why-line plan-bar-row plan-file-dec'), b = h('button', 'btn btn-sm btn-quiet', 'Edit');
      b.type = 'button'; b.id = `plan-file-dec-${d.id}`;
      b.addEventListener('click', () => api.decision(d.id));
      row.append(h('strong', null, d.id), fill(ctx, h('span'), `${d.title}: Option ${d.chosen || 'open'}`), b);
      card.append(row);
    });
    return card;
  }
  // The words of the draft turn that Draft the issues again arms on plan p: the planner gets the whole talk, so what
  // you asked in the chat (the wording of an issue, say) reaches it.
  const draftLabel = (p) => `Draft the issues of plan ${p.id} again from its decisions, its newest mockup and what you said in the chat`;
  // Stage 5 drawn from api: {plan, dr, busy, preflight(), file(), arm(act, body, label), approve(at, text), decision(id)}
  // (plan-page.js's; arm, its armNewest(): an action armed in the bar on the plan's planRev),
  // with the nodes of tail (the stepper's foot and the chat) under it in the left column; the preview is the right
  // column, the full height of both, so it stays in view while the page scrolls down to the chat.
  function el(h, ctx, api, tail) {
    const p = api.plan, st = stateOf(api.dr, p.id), b = batchOf(p), { list, error, refused } = b, f = filingOf(p, list.length), filing = f.filing;
    const sec = h('section', 'plan-stage plan-file'), box = h('div', 'plan-file-preview'), pre = h('div', 'plan-file-pre');
    const split = h('div', 'plan-file-split'), col = h('div', 'plan-file-col');
    sec.dataset.stage = '5';
    sec.append(h('h3', 'board-head', `5. File held issues (${counted(b, (n) => `${n} in batch`, 'batch refused')})`),
      fill(ctx, h('p', 'board-from'), 'The batch is filed in order: @1 is the umbrella, and each child is attached to it. Each issue is filed held. A UI child gets the approved mockup.'));
    [error, f.error].filter(Boolean).forEach((e) => sec.append(ctx.chip(e, 'bad')));
    sec.append(decisionsEl(h, ctx, p, api, list.length));
    box.id = 'plan-file-preview'; box.dataset.plan = p.id;
    const run = h('button', 'btn', api.busy ? 'Checking…' : 'Run preflight');
    run.type = 'button'; run.id = 'plan-preflight'; run.disabled = api.busy || !(list.length || refused) || Boolean(filing);
    run.addEventListener('click', api.preflight);
    pre.append(h('strong', null, `Preflight (${counted(b, (n) => `${n} issues, `, '')}rev ${p.planRev})`), run);
    if (st.pre && st.pre.rev !== p.planRev) pre.append(ctx.chip(`The last answer is of rev ${st.pre.rev}: run it again`, 'warn'));
    else if (st.pre && st.pre.ok) pre.append(ctx.chip('Checks pass', 'ok'));
    box.append(pre);
    if (st.pre && st.pre.rev === p.planRev && !st.pre.ok) {
      const why = h('div', 'why-block plan-file-refusal');
      why.dataset.by = 'code';
      why.append(h('strong', 'why-label', 'First refusal from the batch validator:'));
      box.append(fill(ctx, why, st.pre.text));
      // A batch drafted from decisions and mockups that did not change is fresh, so Review plan drafts it no more,
      // and a chat turn cannot store a batch: this draft turn is the Board's way to write it again.
      const again = h('button', 'btn', 'Draft the issues again');
      again.type = 'button'; again.id = 'plan-file-draft'; again.disabled = api.busy || Boolean(filing);
      again.addEventListener('click', () => api.arm('draft', { rev: p.planRev }, draftLabel(p)));
      box.append(again);
    }
    const g = gate(p, st), foot = h('div', 'plan-bar-row'), file = h('button', 'btn btn-primary', g.label);
    file.type = 'button'; file.id = 'plan-file'; file.disabled = api.busy || !g.ok;
    file.addEventListener('click', api.file);
    foot.append(file);
    if (g.why) foot.append(h('span', 'board-from', g.why));
    box.append(foot);
    if (filing) box.append(receiptEl(h, ctx, p, filing));
    list.forEach((x) => box.append(issueEl(h, ctx, x, filing ? filing.issues[x.at - 1] : null, st, api)));
    if (refused) box.append(h('p', 'board-from', REFUSED));
    else if (!list.length && !error) box.append(h('p', 'board-from', 'The plan has no batch yet. Ask the planner in the chat to store one as its decision batch.'));
    col.append(sec, ...tail);
    split.append(col, box);
    return split;
  }
  window.PLAN_FILE = { batchOf, filingOf, visibleNeed, statesOf, stateOf, gate, recovery, hold, decisionsHead, el };
})();
