// SPDX-License-Identifier: Apache-2.0
// The Open in Plan card of the /terminal Chat view: one Board plan address (CT_TERM.planLink) with the plan's details
// from GET /api/plans. terminal-chat-md.js draws it for an address in a message, and terminal-chat-run.js for the line
// that research-file --plan prints. Also the size beside the link of a Markdown file or an HTML mockup, and the → Plan
// button of a Markdown file, which opens the dialog of terminal-handoff.js.
(() => {
  'use strict';

  const { baseName } = window.DASH_TERM_CHAT_RUN;
  const SPEC_RE = /\.(?:md|markdown)$/i; // as TERM_PLAN_SPEC_EXTS in dashboard_server_term_plan.py
  const HTML_RE = /\.html$/i;
  // "mockup" in a spec and what is directly after it: `file`, "file", [label](file), ](file) of a link's label, or a word.
  const SPEC_MOCKUP = /(?<![\w/])mockups?(?![\w./-])[ \t:=|*_('<–—-]*\n?[ \t]*(?=`([^`\n]+)`|"([^"\n]+)"|\[[^\]\n]*\]\(<?([^)>\n]+)|\]\(<?([^)>\n]+)|([^\s"'`<>()[\]{}|*]+))/gi;
  const HEREDOC = /(?<!<)<<-?[ \t]*(['"]?)(\w+)\1([^\n]*)\n(?:[\s\S]*?\n)??[ \t]*\2(?:\n|$)/g;
  // A comment, a word with its quotes, or one character that ends a command.
  const SHELL_WORD = /#[^\n]*|(?:\\[\s\S]|'[^']*'|"(?:\\[\s\S]|[^"\\])*"|[^\s\\'";&|()])+|[;&|()\n]/g;
  const SHELL_QUOTED = /\\([\s\S])|'([^']*)'|"((?:\\[\s\S]|[^"\\])*)"/g;
  const LIST_MS = 60000; // a project's plan list, or a file's size, this old is read again
  const PRINTED = /^\s*Open in Plan: (\S+)\s*$/; // as plan() in conveyor/pylib/foreman/lane_files.py prints it
  const reads = new Map(); // address -> {at, ask}
  const cards = new WeakMap(); // card -> {at, fill}: when its details were read, and the function that reads them
  const mockups = new Map(); // session ID -> Map of a spec's path or a command's event ID -> the paths it names
  let sizeTurn = Promise.resolve(); // one size or redraw at a time: a read on the build host is an SSH connection

  function h(doc, tag, cls, text) {
    const el = doc.createElement(tag);
    if (cls) el.className = cls;
    if (text !== undefined && text !== null) el.textContent = String(text);
    return el;
  }

  // What take(answer) gives for the address url, from a read that started at since or later.
  function readSince(url, since, take) {
    const had = reads.get(url);
    if (had && had.at >= since) return had.ask;
    const ask = (async () => {
      const res = await window.fetch(url, { cache: 'no-store' });
      if (!res.ok) throw new Error(String(await res.text()).trim() || `the server answered ${res.status}`);
      return take(res);
    })();
    const got = { at: Date.now(), ask };
    reads.set(url, got);
    ask.catch(() => { if (reads.get(url) === got) reads.delete(url); });
    return ask;
  }

  // {at, list}: a project's plans, and when their read started.
  function plansOf(repo, since) {
    const at = Date.now();
    return readSince(`/api/plans?repo=${encodeURIComponent(repo)}&includeTrash=1`, since, async (res) => {
      const list = await res.json();
      if (!Array.isArray(list)) throw new Error('Invalid plan list');
      return { at, list };
    });
  }

  // path from the folder dir, with no . or .. in it.
  function pathFrom(dir, path) {
    const parts = [];
    for (const part of (path.startsWith('/') ? path : `${dir}/${path}`).split('/')) {
      if (part === '..') parts.pop();
      else if (part && part !== '.') parts.push(part);
    }
    return (path.startsWith('/') || dir.startsWith('/') ? '/' : '') + parts.join('/');
  }

  // The paths of the .html files that text, a spec in the folder dir, names as a mockup: the word "mockup" is directly
  // before the file. A file that the spec only mentions is none, also with "mockup" in its name.
  function specMockups(text, dir) {
    const found = [];
    for (const m of text.matchAll(SPEC_MOCKUP)) {
      const path = m.slice(1).find((file) => file !== undefined).trim().replace(/[.,;:!?_]+$/, '');
      if (!HTML_RE.test(path)) continue;
      found.push(pathFrom(dir, path));
      // A spec can also write a path from the root of its repo.
      if (path.includes('/') && !/^\.{0,2}\//.test(path)) found.push(pathFrom('', path));
    }
    return found;
  }

  // The path that each research-file --plan in command, a shell command, gives to --mockup. Other words of it, such as
  // the plan's title, name no mockup.
  function commandMockups(command) {
    const runs = [[]];
    // A heredoc's text and a line's continuation are no words.
    const text = command.replace(HEREDOC, '$3\n').replace(/\\\n/g, '');
    for (const [raw] of text.matchAll(SHELL_WORD)) {
      if (/^[;&|()\n]$/.test(raw)) runs.push([]);
      else if (!raw.startsWith('#')) runs.at(-1).push(raw.replace(SHELL_QUOTED, (_, one, two, three) => one ?? two ?? three.replace(/\\(["\\$`])/g, '$1')));
    }
    const found = [];
    for (const words of runs) {
      const at = words.findIndex((word) => baseName(word) === 'research-file');
      const args = at < 0 ? [] : words.slice(at + 1);
      if (!args.some((arg) => /^--plan(?:=|$)/.test(arg))) continue;
      args.forEach((arg, i) => {
        const path = arg === '--mockup' ? args[i + 1] : /^--mockup=(.*)$/.exec(arg)?.[1];
        if (path) found.push(pathFrom('', path));
      });
    }
    return found;
  }

  // One of a and b is from the root of the disk and the other from the session's folder, and they can be the same file.
  function canBeSameFile(a, b) {
    if (a.startsWith('/') === b.startsWith('/')) return false;
    return a.startsWith('/') ? a.endsWith(`/${b}`) : b.endsWith(`/${a}`);
  }

  const PLAN_WORD = /^(?:plan|spec|specification|proposal|design|prd|rfc)$/i;
  const OTHER_WORD = /^(?:review|results?|audit|brainstorm|synthesis|validation|analysis|report|prompt|reply)$/i;
  const PLAN_HEADING = /^(?:\d+(?:\.\d+)*[.):]?\s+)?(?:done when|acceptance criteria|definition of done|what to build|implementation (?:plan|steps|phases)|steps|phases)\b/i;

  function isPlan(path, text) {
    const words = baseName(path).replace(SPEC_RE, '').split(/[-_. ]/);
    if (PLAN_WORD.test(words.at(-1))) return true;
    if (words.some(word => OTHER_WORD.test(word))) return false;

    const { FENCE, HEAD, fenceEnd } = window.DASH_TERM_CHAT_MD;
    const lines = text.split(/\r\n?|\n/);
    let title;
    let hasSection = false;
    for (let i = 0; i < lines.length; i += 1) {
      if (FENCE.test(lines[i])) {
        i = fenceEnd(lines, i)[0];
        continue;
      }
      const heading = HEAD.exec(lines[i]);
      if (!heading) continue;
      if (heading[1] === '#' && title === undefined) title = heading[2];
      if (PLAN_HEADING.test(heading[2])) hasSection = true;
    }
    if (title && title.split(/\W+/).some(word => OTHER_WORD.test(word))) return false;
    // A hyphen joins words in a title such as Code-My-Spec.
    return hasSection || Boolean(title && title.split(/[^\w-]+/).some(word => PLAN_WORD.test(word)));
  }

  // The Board has no read of a file's size alone, so this takes the file as its link does, and a spec's text with it.
  // real: the file's path on its host, with no links in it, as the server encodes it. since: as in readSince().
  function readFile(sessionId, path, since) {
    return readSince(window.CT_TERM.terminalFileUrl(sessionId, path, null), since, async (res) => {
      const real = res.headers.get('X-File-Path');
      if (!real) throw new Error('the server did not give the path of the file');
      const file = await res.blob();
      if (!SPEC_RE.test(path)) return { bytes: file.size, real };
      const text = await file.text();
      const named = specMockups(text, path.slice(0, path.lastIndexOf('/') + 1));
      return { bytes: file.size, real, named, plan: isPlan(path, text) };
    });
  }

  // Box holds an HTML file's link, with the file's size while it is named as a mockup.
  function drawMockup(doc, box) {
    sizeTurn = sizeTurn.then(async () => {
      const { sessionId, path } = box.dataset;
      const linked = pathFrom('', path);
      const named = [...(mockups.get(sessionId) || new Map()).values()].flat();
      const since = Date.now(); // an earlier read can be of a file that was replaced after it
      let isMockup = named.includes(linked);
      let why = '';
      for (const mockup of isMockup ? [] : new Set(named.filter((m) => canBeSameFile(m, linked)))) {
        let file = mockup;
        try {
          const { real } = await readFile(sessionId, file, since);
          file = linked;
          isMockup = (await readFile(sessionId, file, since)).real === real;
        } catch (e) {
          why = `${file}: ${e.message || e}`;
        }
        if (isMockup) break;
      }
      if (!isMockup && why) box.title = why;
      else box.removeAttribute('title');
      if (isMockup === box.classList.contains('chat-spec')) return;
      box.classList.toggle('chat-spec', isMockup);
      if (!isMockup) {
        box.querySelector('.chat-spec-size').remove();
        return;
      }
      const size = h(doc, 'span', 'chat-spec-size');
      box.append(size);
      await fillSize(doc, size, sessionId, path);
    });
  }

  // Keeps the paths that source names as mockups, and draws again each HTML file's link on the page. Chat draws a
  // command again on every poll: the same paths change nothing.
  function noteMockups(doc, sessionId, source, paths) {
    if (!mockups.has(sessionId)) mockups.set(sessionId, new Map());
    const sources = mockups.get(sessionId);
    if (sources.has(source) && sources.get(source).join('\n') === paths.join('\n')) return;
    sources.set(source, paths);
    for (const box of doc.querySelectorAll('.chat-html')) drawMockup(doc, box);
  }

  async function fillSize(doc, el, sessionId, path) {
    if (!el.isConnected) return; // as in fillCard()
    try {
      const { bytes, named, plan } = await readFile(sessionId, path, Date.now() - LIST_MS);
      el.textContent = window.BELT_RULES.diffBytes(bytes, 1);
      if (named) {
        noteMockups(doc, sessionId, path, named);
        return plan;
      }
    } catch (e) {
      el.textContent = 'Size not read';
      el.title = e.message || String(e);
    }
    if (!SPEC_RE.test(path)) el.append(' · HTML mockup');
  }

  async function findPlan(link, drawnAt) {
    // A plan made after the last read is not in that list: read again before the card says there is none.
    for (const since of [drawnAt - LIST_MS, drawnAt]) {
      const { at, list } = await plansOf(link.repo, since);
      const plan = list.find((p) => p && p.id === link.plan);
      if (plan) return { at, plan };
    }
    throw new Error(`${link.repo} has no plan ${link.plan}`);
  }

  // The card's line below its title: what plan gives (null: its details are not read), then note.
  function drawMeta(doc, link, meta, plan, note) {
    const facts = [];
    if (plan && plan.spec) facts.push(`${plan.spec.name} (${window.BELT_RULES.diffBytes(plan.spec.bytes, 1)})`);
    const mockup = plan && Array.isArray(plan.mockups) ? plan.mockups.at(-1) : null;
    if (mockup) facts.push(`${mockup.name} mockup`);
    meta.replaceChildren();
    if (plan && plan.spec) meta.append(h(doc, 'span', 'chat-plan-pill', 'Spec imported'));
    meta.append(h(doc, 'span', 'chat-plan-id', link.plan), h(doc, 'span', null, link.repo));
    if (facts.length) meta.append(h(doc, 'span', null, facts.join(' + ')));
    meta.append(h(doc, 'span', null, note));
  }

  // own: the card's entry in cards.
  async function fillCard(doc, link, own, { card, title, meta }) {
    const drawnAt = Date.now();
    own.at = Infinity; // refreshPlanCards() starts no second read before this one ends
    // Chat draws each message again on every poll and drops the copies it does not need: only a card on the page reads.
    await null;
    if (!card.isConnected) {
      own.at = 0;
      return;
    }
    let found;
    try {
      found = await findPlan(link, drawnAt);
    } catch (e) {
      own.at = Date.now();
      drawMeta(doc, link, meta, null, `Plan details not read: ${e.message || e}`);
      return;
    }
    const { at, plan } = found;
    own.at = at;
    const name = [plan.name, plan.title].find((v) => typeof v === 'string' && v.trim());
    if (title && name) title.textContent = name;
    const spent = window.CT_SHELL.planSpendAmount(plan);
    drawMeta(doc, link, meta, plan, spent === null ? 'Spend not priced yet' : `$${spent.toFixed(2)} spent`);
  }

  // Chat keeps the card of a message that did not change: each card in root with old details reads them again.
  function refreshPlanCards(root) {
    for (const card of root.querySelectorAll('.chat-plan-card')) {
      const own = cards.get(card);
      if (own.at < Date.now() - LIST_MS) own.fill();
    }
  }

  function renderChecklist(doc, steps) {
    const marks = { done: '✓', in_progress: '◐', pending: '○', failed: '✗', skipped: '–' };
    const card = h(doc, 'div', 'chat-checklist');
    const head = h(doc, 'div', 'chat-checklist-head', 'Steps');
    const done = steps.filter((item) => item.status === 'done').length;
    head.append(h(doc, 'span', 'chat-checklist-count', `${done} of ${steps.length} done`));
    card.append(head);
    for (const { title, status } of steps) {
      const row = h(doc, 'div', `chat-checklist-item is-${status}`);
      const mark = h(doc, 'span', 'chat-checklist-mark', marks[status]);
      mark.setAttribute('aria-label', status.replace('_', ' '));
      row.append(mark, h(doc, 'span', '', title));
      card.append(row);
    }
    return card;
  }

  // label: a node with the title to show, or null for the plan's own name.
  function buildPlanCard(doc, link, label) {
    const card = h(doc, 'div', 'chat-plan-card');
    const info = h(doc, 'div', 'chat-plan-info');
    const title = h(doc, 'strong');
    title.append(label || 'Plan');
    const meta = h(doc, 'div', 'chat-plan-meta');
    drawMeta(doc, link, meta, null, 'Reading plan details…');
    info.append(title, meta);
    const open = window.DASH_TERM_CHAT_MD.makeSafeLink(doc, link.href, 'Open in Plan →', false);
    // No chat-link class: terminal-page.js would send a Board on localhost to the Virtual Browser, which is not signed in.
    open.className = 'btn btn-primary';
    card.append(info, open);
    const own = { at: 0, fill: () => fillCard(doc, link, own, { card, title: label ? null : title, meta }) };
    cards.set(card, own);
    own.fill();
    return card;
  }

  // The plans whose address the commands in events printed: event -> its links. A plan is with the first that printed it.
  function printedPlans(events) {
    const seen = new Set();
    const printed = new Map();
    for (const ev of events) {
      if (ev.stepKind !== 'run' || typeof ev.output !== 'string') continue;
      for (const line of ev.output.split('\n')) {
        const m = PRINTED.exec(line);
        const link = m && window.CT_TERM.planLink(m[1]);
        if (!link || seen.has(link.href)) continue;
        seen.add(link.href);
        printed.set(ev, [...(printed.get(ev) || []), link]);
      }
    }
    return printed;
  }

  // Markdown links show the size and, for plans and specs, the send button. drawMockup handles HTML links.
  function withPlanButton(doc, link, path, opts) {
    if (HTML_RE.test(path)) {
      const box = h(doc, 'span', 'chat-html');
      Object.assign(box.dataset, { sessionId: opts.sessionId, path });
      box.append(link);
      // A turn later the link is on the page, and the steps drawn with it have named their mockups.
      sizeTurn = sizeTurn.then(() => drawMockup(doc, box));
      return box;
    }
    if (!SPEC_RE.test(path)) return link;
    const chip = h(doc, 'span', 'chat-spec');
    // Continue in… collects every Markdown path from a detached render, before any file reads.
    chip.dataset.planPath = path;
    const size = h(doc, 'span', 'chat-spec-size');
    chip.append(link, size);
    sizeTurn = sizeTurn.then(async () => {
      const plan = await fillSize(doc, size, opts.sessionId, path);
      if (!plan || !chip.isConnected || typeof opts.onSendToPlan !== 'function') return;
      const send = h(doc, 'button', 'chat-spec-plan', '→ Plan');
      send.type = 'button';
      send.title = `Send ${baseName(path)} to Plan`;
      send.addEventListener('click', () => opts.onSendToPlan(path, send));
      chip.append(send);
    });
    return chip;
  }

  window.DASH_TERM_CHAT_PLAN = Object.freeze({ buildPlanCard, commandMockups, noteMockups, printedPlans, refreshPlanCards, renderChecklist, withPlanButton });
})();
