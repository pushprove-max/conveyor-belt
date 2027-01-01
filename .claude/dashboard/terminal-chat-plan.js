// SPDX-License-Identifier: Apache-2.0
// The Open in Plan card of the /terminal Chat view: one Board plan address (CT_TERM.planLink) with the plan's details
// from GET /api/plans. terminal-chat-md.js draws it for an address in a message, and terminal-chat-run.js for the line
// that research-file --plan prints. Also the → Plan button beside a Markdown file's link, which opens the dialog of
// terminal-handoff.js.
(() => {
  'use strict';

  const { baseName, formatBytes } = window.DASH_TERM_CHAT_RUN;
  const SPEC_RE = /\.(?:md|markdown)$/i; // as TERM_PLAN_SPEC_EXTS in dashboard_server_term_plan.py
  const LIST_MS = 60000; // a project's plan list, or a file's size, this old is read again
  const PRINTED = /^\s*Open in Plan: (\S+)\s*$/; // as plan() in conveyor/pylib/foreman/lane_files.py prints it
  const reads = new Map(); // address -> {at, ask}
  let sizeTurn = Promise.resolve(); // one size at a time: a read on the build host is an SSH connection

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

  function plansOf(repo, since) {
    return readSince(`/api/plans?repo=${encodeURIComponent(repo)}&includeTrash=1`, since, async (res) => {
      const list = await res.json();
      if (!Array.isArray(list)) throw new Error('Invalid plan list');
      return list;
    });
  }

  // The Board has no read of a file's size alone, so this takes the file as its link does.
  async function fillSize(el, url) {
    if (!el.isConnected) return; // as in fillCard()
    try {
      el.textContent = formatBytes(await readSince(url, Date.now() - LIST_MS, async (res) => (await res.blob()).size));
    } catch (e) {
      el.textContent = 'Size not read';
      el.title = e.message || String(e);
    }
  }

  async function findPlan(link, drawnAt) {
    const find = (list) => list.find((p) => p && p.id === link.plan);
    // A plan made after the last read is not in that list: read again before the card says there is none.
    const plan = find(await plansOf(link.repo, drawnAt - LIST_MS)) || find(await plansOf(link.repo, drawnAt));
    if (!plan) throw new Error(`${link.repo} has no plan ${link.plan}`);
    return plan;
  }

  async function fillCard(doc, link, { card, title, meta, note }) {
    const drawnAt = Date.now();
    // Chat draws each message again on every poll and drops the copies it does not need: only a card on the page reads.
    await null;
    if (!card.isConnected) return;
    let plan;
    try {
      plan = await findPlan(link, drawnAt);
    } catch (e) {
      note.textContent = `Plan details not read: ${e.message || e}`;
      return;
    }
    const name = [plan.name, plan.title].find((v) => typeof v === 'string' && v.trim());
    if (title && name) title.textContent = name;
    const facts = [];
    if (plan.spec) {
      meta.prepend(h(doc, 'span', 'chat-plan-pill', 'Spec imported'));
      facts.push(`${plan.spec.name} (${formatBytes(plan.spec.bytes)})`);
    }
    const mockup = Array.isArray(plan.mockups) ? plan.mockups.at(-1) : null;
    if (mockup) facts.push(`${mockup.name} mockup`);
    if (facts.length) note.before(h(doc, 'span', null, facts.join(' + ')));
    note.textContent = Number.isFinite(plan.spent) ? `$${plan.spent.toFixed(2)} spent` : 'Spend not priced yet';
  }

  // label: a node with the title to show, or null for the plan's own name.
  function buildPlanCard(doc, link, label) {
    const card = h(doc, 'div', 'chat-plan-card');
    const info = h(doc, 'div', 'chat-plan-info');
    const title = h(doc, 'strong');
    title.append(label || 'Plan');
    const meta = h(doc, 'div', 'chat-plan-meta');
    const note = h(doc, 'span', null, 'Reading plan details…');
    meta.append(h(doc, 'span', 'chat-plan-id', link.plan), h(doc, 'span', null, link.repo), note);
    info.append(title, meta);
    // No chat-link class: terminal-page.js would send a Board on localhost to the Virtual Browser, which is not signed in.
    const open = h(doc, 'a', 'btn btn-primary', 'Open in Plan →');
    open.href = link.href;
    open.target = '_blank';
    open.rel = 'noopener noreferrer';
    card.append(info, open);
    fillCard(doc, link, { card, title: label ? null : title, meta, note });
    return card;
  }

  // One card for each plan whose address the commands in events printed.
  function printedPlanCards(doc, events) {
    const links = new Map();
    for (const ev of events) {
      if (ev.stepKind !== 'run' || typeof ev.output !== 'string') continue;
      for (const line of ev.output.split('\n')) {
        const m = PRINTED.exec(line);
        const link = m && window.CT_TERM.planLink(m[1]);
        if (link) links.set(link.href, link);
      }
    }
    return [...links.values()].map((link) => buildPlanCard(doc, link));
  }

  // link, a file's link in Chat, with the file's size and the → Plan button beside it when the file is Markdown and
  // opts.onSendToPlan is set.
  function withPlanButton(doc, link, path, opts) {
    if (typeof opts.onSendToPlan !== 'function' || !SPEC_RE.test(path)) return link;
    const chip = h(doc, 'span', 'chat-spec');
    const send = h(doc, 'button', 'chat-spec-plan', '→ Plan');
    send.type = 'button';
    send.title = `Send ${baseName(path)} to Plan`;
    send.dataset.planPath = path;
    send.addEventListener('click', () => opts.onSendToPlan(path, send));
    const size = h(doc, 'span', 'chat-spec-size');
    chip.append(link, size, send);
    const url = window.CT_TERM.terminalFileUrl(opts.sessionId, path, null);
    sizeTurn = sizeTurn.then(() => fillSize(size, url));
    return chip;
  }

  window.DASH_TERM_CHAT_PLAN = Object.freeze({ buildPlanCard, printedPlanCards, withPlanButton });
})();
