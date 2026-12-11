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
  const HELP = 'Commands: `Option A` to `Option D` | `more options` | `/model <cli> <model> <effort>` | `/review` | `/mockup` | `/file` | `/stop` | `/accept F<n>` | `/decline F<n> <reason>` | `/defer F<n>` | `/help`. Other text goes to the planner.';
  // The dispositions of a finding of the newest review round, by what is typed (PLAN_REVIEW.decideOf's how).
  const DISPOSE = { '/accept': 'accept', '/decline': 'decline', '/defer': 'defer' };
  const QUICK = ['/help', 'more options', '/review', '/mockup', '/file', '/stop'];
  const HISTORY_MAX = 50;  // the most lines sent from the page that ArrowUp walks back through
  const list = (a) => (a.length ? a.join(', ') : 'none');
  // The input's history (sent: the lines sent from the page, oldest first) with line added, trimmed: the last
  // HISTORY_MAX. A blank line is not kept.
  const remember = (sent, line) => {
    const t = typeof line === 'string' ? line.trim() : '';
    return (Array.isArray(sent) ? sent : []).concat(t ? [t] : []).slice(-HISTORY_MAX);
  };
  // The place in sent that ArrowUp (dir -1) or ArrowDown (dir 1) goes to from at (an index of sent, or sent.length or
  // null: the draft, after the newest line; -1: a line before the oldest, that the limit dropped while it was shown):
  // the new index (sent.length is the draft), or null when there is none.
  function recall(sent, at, dir) {
    const n = Array.isArray(sent) ? sent.length : 0, from = Number.isInteger(at) && at >= -1 && at <= n ? at : n;
    const to = from + dir;
    return n && to >= 0 && to <= n ? to : null;
  }
  // The history of a plan page's draft dr (parts/plan-page.js draftOf): dr.sent, the lines sent from the page, is the
  // project's, on every plan; the walk through it is each plan's own (dr.hist, by line key k: {at (an index of dr.sent,
  // -1 for a shown line the limit dropped, or null at the draft), draft (the text typed before ArrowUp), shown (the
  // text the walk put in the field)}), so a walk in one plan never takes or drops the draft of another.
  // Line sent in the plan of key k (typed: from the field, which it clears, so that plan's walk starts again at the
  // draft; a quick command leaves the field and the walk as they were). Each walk's place moves back by the lines that
  // the limit dropped; a shown line that was dropped is at -1, so ArrowDown gives the oldest line kept.
  function sentLine(dr, k, line, typed) {
    const walks = dr.hist || (dr.hist = {}), before = (dr.sent || []).length;
    dr.sent = remember(dr.sent, line);
    const dropped = before + (line.trim() ? 1 : 0) - dr.sent.length;
    if (typed) delete walks[k];
    for (const wk of Object.values(walks)) if (Number.isInteger(wk.at)) wk.at = Math.max(-1, wk.at - dropped);
  }
  // The field's text once a line sent from it (line) was refused, when the field now has now: the line, before a line
  // of what was typed since it was sent (bug: a refused line was lost when the user had started the next one).
  const unsentLine = (now, line) => (now ? `${line}\n${now}` : line);
  // The text that ArrowUp (dir -1) or ArrowDown (dir 1) puts in the field of the plan of key k, whose text is line, or
  // null where the arrow moves the caret: past either end, or in text with a line break that the walk did not put in.
  function walkTo(dr, k, dir, line) {
    const sent = dr.sent || [], walks = dr.hist || (dr.hist = {}), hs = walks[k], on = !!hs && Number.isInteger(hs.at);
    if (line.includes('\n') && !(on && line === hs.shown)) return null;
    const to = recall(sent, on ? hs.at : sent.length, dir);
    if (to === null) return null;
    const draft = on ? hs.draft : line, shown = to === sent.length ? draft || '' : sent[to];
    walks[k] = { at: to === sent.length ? null : to, draft, shown };
    return shown;
  }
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
  // /accept F<n>, /defer F<n> or /decline F<n> <reason> (words: the line split at its spaces; t: the line trimmed):
  // {how, id, reason}, or {error} for an id that is not F<n>, a /decline with no reason, or more words after the id
  // of /accept or /defer. Whether the round has that finding is the page's (plan-page.js chatDecide()).
  function dispose(words, t) {
    const cmd = words[0].toLowerCase(), how = DISPOSE[cmd], id = (words[1] || '').toUpperCase();
    const usage = how === 'decline' ? `${cmd} F<n> <reason>` : `${cmd} F<n>`;
    if (!/^F[1-9]\d*$/.test(id)) return { error: `Type ${usage}, for example ${usage.replace('F<n>', 'F1')}.` };
    const reason = t.slice(words[0].length).trim().slice(words[1].length).trim();
    if (how === 'decline' && !reason) return { error: `Declining ${id} needs a reason: /decline ${id} <reason>.` };
    if (how !== 'decline' && reason) return { error: `Type ${usage}: ${cmd} takes no text after the id.` };
    return { how, id, reason };
  }
  // What line asks for: {kind: 'none'} (blank), 'help', 'act' {act}, 'option' {id} (Option A to D), 'model' {seat},
  // 'decide' {how, id, reason} (/accept, /decline or /defer of finding id), 'turn' {text} (any other text, for the
  // planner), or 'error' {text} (a /model or disposition that is not whole, or a slash command not in the list).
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
    if (Object.hasOwn(DISPOSE, words[0].toLowerCase())) {
      const got = dispose(words, t);
      return got.error ? { kind: 'error', text: got.error } : Object.assign({ kind: 'decide' }, got);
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
  // The meta line has the actor, then the cost of the planner's run (its usd) as a chip and the line's time, when the
  // line has them.
  function msgEl(h, ctx, m, stop, to) {
    const box = h('div', `cli-msg ${m.role}`), meta = h('div', 'cli-msg-meta'), ms = Date.parse(m.time), when = h('span', 'cli-msg-when');
    meta.append(h('strong', null, m.actor));
    if (m.role === 'planner' && typeof m.usd === 'number' && Number.isFinite(m.usd)) when.append(ctx.chip(ctx.money(m.usd), 'quiet'), ' ');
    if (Number.isFinite(ms)) when.append(ctx.stamp(ms, { seconds: true }));
    if (when.childNodes.length) meta.append(when);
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
  // (logEl()'s), min (the log and the quick commands hidden), toggle() (Minimize or Expand chat), recall(dir, line):
  // the line that ArrowUp (-1) or ArrowDown (1) puts in the field, or null to leave it} (plan-page.js's).
  function el(h, ctx, api) {
    const sec = h('section', 'cli-console'), head = h('header', 'cli-head'), quick = h('div', 'cli-quick');
    sec.id = 'plan-chat';
    sec.setAttribute('aria-label', 'Plan chat');
    head.append(h('strong', 'cli-title', `conveyor plan > ${api.title}`));
    if (api.seat) head.append(ctx.chip(api.seat, 'info'));
    head.append(ctx.text.fill(h('span', 'board-from'), 'Type a question or a command (`/help`).', '', new Set(), 'why'));
    const tog = h('button', 'btn btn-sm btn-quiet', api.min ? 'Expand chat' : 'Minimize');
    tog.type = 'button'; tog.id = 'plan-chat-toggle';
    tog.setAttribute('aria-expanded', String(!api.min));
    tog.setAttribute('aria-controls', 'plan-chat-log');
    tog.addEventListener('click', api.toggle);
    head.append(tog);
    quick.hidden = !!api.min;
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
    input.addEventListener('keydown', (e) => {
      if (e.isComposing) return;
      if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); form.requestSubmit(); return; }
      // The lines sent from the page, while the field has one line or holds the line that the walk put in it (api.recall
      // gives null for other text with a line break, where the arrows move the caret).
      if ((e.key !== 'ArrowUp' && e.key !== 'ArrowDown') || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
      const v = api.recall(e.key === 'ArrowUp' ? -1 : 1, input.value);
      if (v === null) return;
      e.preventDefault();
      input.value = v;
      input.setSelectionRange(v.length, v.length);
    });
    go.type = 'submit'; go.disabled = api.busy;
    form.addEventListener('submit', (e) => { e.preventDefault(); if (!api.busy) api.send(input.value, true); });
    form.append(h('span', 'cli-sigil', '>'), input, go);
    const log = logEl(h, ctx, api.chat, api.stop, api.to);
    log.hidden = !!api.min;
    sec.append(head, log, quick, form);
    return sec;
  }
  window.PLAN_CHAT = { HELP, parse, savedAs, el, logEl, remember, recall, sentLine, unsentLine, walkTo };
})();
