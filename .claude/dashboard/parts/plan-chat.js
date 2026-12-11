// SPDX-License-Identifier: Apache-2.0
// Plan's chat console, on every stage of the stepper (parts/plan-page.js draws it below the stage): the project's chat
// log, the quick commands and the line to type in. parse() reads a line; plan-page.js does what it asks with the same
// dispatcher as its buttons, so a command arms the same confirmation, bound to the plan's planRev, as its button.
// Other text goes to the planner as a turn, whose answer comes into the log as it is written, with Stop. Every text is
// set by textContent or .value. It loads before plan-page.js (panels/index.js DASH_PARTS), which reads
// window.PLAN_CHAT at each draw.
(() => {
  'use strict';
  // The commands that arm an action (plan-page.js ACTS), by what is typed.
  const ACTS = { 'more options': 'more', '/review': 'review', '/mockup': 'mockup', '/file': 'file', '/stop': 'stop' };
  const USAGE = 'Type /model <cli> <model> <effort>, for example /model codex gpt-6.2-sol low.';
  const HELP = 'Commands: `Option A` to `Option D` | `more options` | `/model <cli> <model> <effort>` | `/review` | `/mockup` | `/file` | `/stop` | `/help`. Other text goes to the planner.';
  const QUICK = ['/help', 'more options', '/review', '/mockup', '/file', '/stop'];
  const list = (a) => (a.length ? a.join(', ') : 'none');
  // /model's seat, from words (the line split at its spaces), the Planner's Rules role and planModels (the Rules
  // part's), each word as typed: {seat}, or {error} for a CLI, model or effort the roster (CT_SHELL.planRoster) does
  // not list whole, or a seat that cannot start. No part of a word is matched, and nothing is put in for one.
  function model(words, role, planModels) {
    const CT = window.CT_SHELL;
    if (words.length !== 4) return { error: USAGE };
    if (!role) return { error: 'The build machine names no models yet.' };
    const [, cli, m, effort] = words, clis = CT.planRoster(role, { cli }, planModels).clis;
    if (!clis.includes(cli)) return { error: `Unknown CLI "${cli}". The CLIs here: ${list(clis)}.` };
    const ro = CT.planRoster(role, { cli, model: m }, planModels);
    if (!ro.models.includes(m)) return { error: `Model "${m}" is not listed for ${cli}. Listed: ${list(ro.models)}.` };
    if (!ro.efforts.includes(effort)) return { error: `Effort "${effort}" is not one that ${m} takes. It takes: ${list(ro.efforts)}.` };
    if (ro.cannot) return { error: `The Planner cannot start: ${ro.cannot}.` };
    return { seat: { cli, model: m, effort, other: false } };
  }
  // What line asks for: {kind: 'none'} (blank), 'help', 'act' {act}, 'option' {id} (Option A to D), 'model' {seat},
  // 'turn' {text} (any other text, for the planner), or 'error' {text} (a /model that is not whole, or a slash command
  // that is not one of the list).
  function parse(line, role, planModels) {
    const t = typeof line === 'string' ? line.trim() : '', low = t.toLowerCase(), words = t.split(/\s+/);
    if (!t) return { kind: 'none' };
    if (low === '/help') return { kind: 'help' };
    if (Object.hasOwn(ACTS, low)) return { kind: 'act', act: ACTS[low] };
    const o = /^option ([a-d])$/i.exec(t);
    if (o) return { kind: 'option', id: o[1].toUpperCase() };
    if (words[0].toLowerCase() === '/model') {
      const got = model(words, role, planModels);
      return got.error ? { kind: 'error', text: got.error } : { kind: 'model', seat: got.seat };
    }
    if (t.startsWith('/')) return { kind: 'error', text: `Unknown command ${words[0]}. Type /help for the commands.` };
    return { kind: 'turn', text: t };
  }
  // The mockup version (a number) that saved planner line m of chat saved, or 0 for a line of another turn: its
  // mockup ('v<n>', planmocksave(), lib/planrun.sh, as CT_SHELL.planTalk() reads it; null on another turn's line). A
  // line saved before the engine wrote mockup has none: it gives the version its last line names (PLAN_MD.mockupTurn())
  // when that is newer than each version an earlier mockup turn saved, as the engine saves each version once, the
  // newest last; a talk answer that quotes that line repeats a version. Bugs: one marked line made every line with no
  // mockup a talk answer, so an older mockup answer that repeated a saved decision block showed it as a button; then
  // every such line was read by its text alone, so an older talk answer that quoted the line lost its buttons.
  // mockupRun: the plan's last mockup turn (its record's, plango()), or none. A line with no mockup of that run is that
  // turn; one of a later run is none; one of an earlier run that names the version of that turn, or a newer one, quotes
  // it. Bug: a talk answer that quoted "[mockup v1 saved]" before the v1 mockup took v1, so the real v1 turn read as talk.
  function mockupOf(chat, m, mockupRun) {
    const num = (x) => (x.mockup === undefined ? window.PLAN_MD.mockupTurn(x.text) : Number(/^v([1-9]\d*)$/.exec(x.mockup)?.[1] ?? 0));
    const last = Number.isInteger(mockupRun) ? chat.find((x) => x.role === 'planner' && x.saved && x.run === mockupRun) : undefined;
    const at = last ? num(last) : 0;
    let top = 0;
    for (const x of chat) {
      if (x.role !== 'planner' || !x.saved) continue;
      const n = num(x), old = x.mockup === undefined;
      let v = old && n <= top ? 0 : n;
      if (old && Number.isInteger(mockupRun) && x.run !== mockupRun && (x.run > mockupRun || (at && n >= at))) v = 0;
      if (x === m) return v;
      top = Math.max(top, v);
    }
    return 0;
  }
  // What the engine saved from planner line m (planfinish(), lib/planrun.sh), as PLAN_MD.el's to gives it: kind 'talk',
  // its decision blocks but those that its notes of the same run name (notSaved: "decision block <k> not saved: why",
  // plandecnote()); 'draft', its plan and issues blocks (plandraftsave()); or null, no block: a live answer (saved only
  // at its end) or a mockup turn's (mockupOf()). A draft turn is run draftRun (the plan's last, plango()) or one whose
  // prompt is that run's (the owner's line of the run, or the last one before it, as a resumed turn has none).
  // mockupRun: the plan's last mockup turn (mockupOf()).
  function savedAs(chat, m, draftRun, mockupRun) {
    if (!m.saved || m.mockup || mockupOf(chat, m, mockupRun)) return { kind: null };
    const ask = (n) => chat.filter((x) => x.role === 'you' && x.saved && x.run <= n).pop(), a = ask(m.run);
    const d = Number.isInteger(draftRun) ? ask(draftRun) : undefined;
    if (m.run === draftRun || (a && d && a.text === d.text)) return { kind: 'draft' };
    return { kind: 'talk', notSaved: new Set(chat.filter((x) => x.role === 'error' && x.saved && x.run === m.run)
      .map((x) => /^decision block (\d+) not saved:/.exec(x.text)).filter(Boolean).map((x) => Number(x[1]))) };
  }
  // to: the page's moves and what it knows of the plan, for the blocks of the planner's answer (PLAN_MD.el's to).
  function msgEl(h, ctx, m, stop, to) {
    const box = h('div', `cli-msg ${m.role}`), meta = h('div', 'cli-msg-meta');
    meta.append(h('strong', null, m.actor));
    if (m.live) {
      meta.append(ctx.chip('writing', 'info'));
      const b = h('button', 'btn btn-quiet', 'Stop');
      b.type = 'button'; b.id = 'plan-chat-stop';
      b.addEventListener('click', stop);
      meta.append(b);
    }
    const body = h('div', 'cli-msg-body');
    // The planner's answer as Markdown (parts/plan-md.js); a line of the user, an error or a note as a reason is drawn.
    // A live answer shows a fenced block that is not closed yet as the line "writing a block".
    if (!m.text) body.textContent = 'No text yet.';
    else if (m.role === 'planner') body.append(window.PLAN_MD.el(h, m.text, to, !!m.live));
    else ctx.text.fill(body, m.text, '', new Set(), 'why');
    box.append(meta, body);
    return box;
  }
  // The log of chat ([{role: you, planner, system or error; actor; text; live; run; saved}]); stop: Stop of the answer
  // written now; to: the plan's, for the blocks of the planner's answers (msgEl()), or none to draw them as code.
  function logEl(h, ctx, chat, stop, to) {
    const log = h('div', 'cli-log');
    log.id = 'plan-chat-log';
    log.setAttribute('role', 'log');
    if (!chat.length) log.append(h('p', 'board-from', 'Ask the planner a question, or type /help for the commands.'));
    chat.forEach((m) => log.append(msgEl(h, ctx, m, stop, to && m.role === 'planner' ? { ...to, ...savedAs(chat, m, to.draftRun, to.mockupRun) } : to)));
    return log;
  }
  // The console from api: {title, seat (the planner's, in words), chat, line (the text typed and not sent), busy,
  // send(line, typed: true from the line field, which a quick command leaves as it is), stop(), typed(line), to
  // (logEl()'s)} (plan-page.js's).
  function el(h, ctx, api) {
    const sec = h('section', 'cli-console'), head = h('header', 'cli-head'), quick = h('div', 'cli-quick');
    sec.id = 'plan-chat';
    sec.setAttribute('aria-label', 'Plan chat');
    head.append(h('strong', 'cli-title', `conveyor plan > ${api.title}`));
    if (api.seat) head.append(ctx.chip(api.seat, 'info'));
    head.append(ctx.text.fill(h('span', 'board-from'), 'Type a question or a command (`/help`).', '', new Set(), 'why'));
    quick.append(h('span', 'board-from', 'Commands:'));
    QUICK.forEach((c) => {
      const b = h('button', 'cli-chip', c);
      b.type = 'button'; b.dataset.cliCmd = c; b.disabled = api.busy;
      b.addEventListener('click', () => api.send(c));
      quick.append(b);
    });
    const form = h('form', 'cli-input-bar'), input = h('textarea', 'field cli-input'), go = h('button', 'btn btn-primary', 'Send');
    form.id = 'plan-chat-form';
    input.id = 'plan-chat-input'; input.rows = 1; input.maxLength = 20000; input.value = api.line;
    input.placeholder = 'Type a question, Option B, /model codex gpt-6.2-sol low, /review…';
    input.setAttribute('aria-label', 'Message or command for the plan');
    input.addEventListener('input', () => api.typed(input.value));
    input.addEventListener('keydown', (e) => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); form.requestSubmit(); } });
    go.type = 'submit'; go.disabled = api.busy;
    form.addEventListener('submit', (e) => { e.preventDefault(); if (!api.busy) api.send(input.value, true); });
    form.append(h('span', 'cli-sigil', '>'), input, go);
    sec.append(head, logEl(h, ctx, api.chat, api.stop, api.to), quick, form);
    return sec;
  }
  window.PLAN_CHAT = { HELP, parse, savedAs, el, logEl };
})();
