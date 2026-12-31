// SPDX-License-Identifier: Apache-2.0
// Decisions uses the plan list alone for saved marks. Only the question in view and its notes live in the draft.
(() => {
  'use strict';
  const LETTERS = Array.from('ABCDEFGH');
  const obj = (v) => (v && typeof v === 'object' && !Array.isArray(v) ? v : null);
  const text = (v) => (typeof v === 'string' && v.trim() ? v : null);
  const opt = (v) => (v === undefined || v === null || v === '' ? '' : v);
  // Match decwhy so Alt+n and "Option X" pick the same card on a saved decision.
  function decisionOf(d) {
    if (!obj(d) || !text(d.id) || !text(d.title) || !Array.isArray(d.options) || d.options.length < 2 || d.options.length > LETTERS.length) return null;
    if (typeof opt(d.category) !== 'string') return null;
    const options = d.options.map((o, i) => (obj(o) && o.id === LETTERS[i] && text(o.name)
      && ['summary', 'pros', 'cons', 'visual'].every((k) => typeof opt(o[k]) === 'string')
      && (o.visualHtml === undefined || typeof o.visualHtml === 'string')
      && [o.worksWellWhen, o.watchOutFor].every((v) => v === undefined || (Array.isArray(v) && v.every((s) => typeof s === 'string')))
      ? { id: o.id, name: o.name, summary: opt(o.summary), visual: opt(o.visual), visualHtml: opt(o.visualHtml),
        pros: o.worksWellWhen?.length ? o.worksWellWhen : [opt(o.pros)],
        cons: o.watchOutFor?.length ? o.watchOutFor : [opt(o.cons)] } : null));
    const cmp = d.comparison === undefined ? [] : d.comparison, n = options.length;
    if (options.includes(null) || typeof opt(d.summary) !== 'string') return null;
    if (!Array.isArray(cmp) || !cmp.every((r) => Array.isArray(r) && r.length === n + 1 && r.every((c) => typeof c === 'string'))) return null;
    const ids = options.map((o) => o.id), rec = opt(d.recommended), chosen = opt(d.chosen);
    if ((rec && !ids.includes(rec)) || (chosen && !ids.includes(chosen))) return null;
    return { id: d.id, title: d.title, summary: opt(d.summary), category: (text(d.category) || '').trim(), options, comparison: cmp, recommended: rec, chosen };
  }
  // The decisions of plan record p: list, those read whole (a second one of an id is left out), bad, the count left
  // out, and names, a Map of the name each one in list was saved as (p.decisionNames, in the order of p.decisions) to
  // its id; empty when p.decisionNames is no list of texts as long as p.decisions.
  function decisionsOf(p) {
    const raw = obj(p) && Array.isArray(p.decisions) ? p.decisions : [], seen = new Set(), list = [], names = new Map();
    const saved = obj(p) && Array.isArray(p.decisionNames) && p.decisionNames.length === raw.length && p.decisionNames.every(text) ? p.decisionNames : null;
    raw.forEach((d, i) => {
      const x = decisionOf(d);
      if (!x || seen.has(x.id)) return;
      seen.add(x.id); list.push(x);
      if (saved) names.set(saved[i], x.id);
    });
    return { list, bad: raw.length - list.length, names };
  }
  // The draft's state of plan id: {active (the decision in view), custom (by decision id), stale, pendingPick}.
  function stateOf(dr, id) {
    if (!obj(dr.dec)) dr.dec = {};
    if (!dr.dec[id]) dr.dec[id] = { active: '', custom: {}, stale: false, pendingPick: null };
    return dr.dec[id];
  }
  // A change is read only as the draft's own: a decision id such as `constructor` names an inherited function.
  const customOf = (st, d) => (Object.hasOwn(st.custom, d.id) && st.custom[d.id]) || '';
  // The decision in view: the one st names, else the first.
  const activeOf = (st, list) => list.find((d) => d.id === st.active) || list[0] || null;
  // The effective chosen option of decision d, reflecting any in-flight optimistic pick in st.pendingPick.
  function chosenOf(d, st) {
    if (!obj(d)) return '';
    const p = obj(st?.pendingPick);
    if (p && p.id === d.id) {
      if (p.option === 'none') return '';
      if (typeof p.option === 'string' && (!Array.isArray(d.options) || d.options.some((o) => o.id === p.option))) return p.option;
    }
    return typeof d.chosen === 'string' ? d.chosen : '';
  }
  // The pick of option o of decision id on plan record p, as the pick route takes it (POST api/plans/<id>/pick):
  // {body: {decision (the name it was saved as), option, rev (the planRev shown)}}; {none: true} when o is the option
  // p has chosen (the page reads the list again before it trusts that: decide() in plan-page.js); {cannot: why} when p
  // has no such decision or option, or gives no saved name of it.
  function pickOf(p, id, o) {
    const { list, names } = decisionsOf(p), d = list.find((x) => x.id === id), name = Array.from(names).find(([, x]) => x === id);
    if (!d) return { cannot: `The plan has no decision ${id}.` };
    if (o !== 'none' && !d.options.some((x) => x.id === o)) return { cannot: `${d.id} has no Option ${o}.` };
    if (d.chosen === o) return { none: true };
    if (!name || !Number.isInteger(p.planRev)) return { cannot: `The plan list gives no saved name or planRev of ${d.id}, so the Board cannot store its pick. Pick it with \`conveyor.sh plan pick\`.` };
    return { body: { decision: name[0], option: o, rev: p.planRev } };
  }
  // What prior artifact a decision change makes stale: a completed review round, a prior draft, or none on a new plan.
  function staleKind(p) {
    if (!obj(p)) return '';
    const r = window.PLAN_REVIEW.roundOf(p).round;
    if (r && r.state === 'done') return 'review';
    return p.batch != null ? 'draft' : '';
  }
  function staleNotice(p, st) {
    if (!obj(st) || !st.stale) return '';
    const kind = staleKind(p);
    if (kind === 'review') return 'Review stale. Update the draft and review it again.';
    if (kind === 'draft') return 'Draft stale. Update the draft on the Plan tab.';
    return '';
  }
  function unsentCustom(st, list) {
    if (!obj(st) || !obj(st.custom) || !Array.isArray(list)) return [];
    return list.reduce((out, d) => {
      const note = obj(d) && text(d.id) ? customOf(st, d).trim() : '';
      if (note) out.push({ id: d.id, title: d.title || '', note });
      return out;
    }, []);
  }
  function nextAction(p, next, busy) {
    if (next) return { label: 'Next decision →', draft: false };
    const draft = Boolean(obj(p) && p.batch == null && !window.PLAN_REVIEW.draftAction(p, busy, 0, p.filing).why);
    return { label: draft ? 'Draft plan →' : 'View plan →', draft };
  }
  // The change to decision d's option set to s: true when it changed (marks an existing draft or review stale).
  function custom(st, d, s, p) {
    if (customOf(st, d) === s) return false;
    st.custom[d.id] = s;
    // Clearing the field cannot undo a saved pick or a note already sent to the planner.
    if (st.stale !== true && staleKind(p)) st.stale = unsentCustom(st, p.decisions).length ? 'note' : false;
    return true;
  }
  // The planner's message of the choices the plan saved, a line a decided decision, with the change typed to it; ''
  // when none is decided.
  function choices(st, list) {
    return list.filter((d) => d.chosen).map((d) => {
      const c = customOf(st, d).trim();
      return `${d.id} (${d.title}): Option ${d.chosen}${c ? `, changed: ${c}` : ''}`;
    }).join('\n');
  }
  // The ids of the decisions of plan record p in revisit: each one an accepted finding of its newest round names
  // (PLAN_REVIEW.linksOf, by the round's names as liveNames gives them), while its text is the one the round reviewed:
  // its sha256 now (p.decisionShas, in the order of p.decisionNames: `plan list`, plandecisions() of lib/planrun.sh)
  // is the one the round's manifest gives its name. Empty with no round, no manifest or no shas of the record's shape.
  function revisitOf(p) {
    const R = window.PLAN_REVIEW, r = R.roundOf(p).round, { list, names } = decisionsOf(p), out = new Set();
    const shas = Array.isArray(p.decisionShas) && names.size && p.decisionShas.length === p.decisionNames.length && p.decisionShas.every(text) ? p.decisionShas : null;
    if (!r || !r.shas || !shas) return out;
    const nameOf = new Map(Array.from(names, ([n, id]) => [id, n])), ids = list.map((d) => d.id), live = R.liveNames(names, r, p.planRev);
    r.findings.filter((f) => f.disposition && f.disposition.state === 'accept').forEach((f) => R.linksOf(f, ids, live).decisions.forEach((id) => {
      const n = nameOf.get(id);
      if (n !== undefined && r.shas.get(n) === shas[p.decisionNames.indexOf(n)]) out.add(id);
    }));
    return out;
  }
  const isUsd = (x) => typeof x === 'number' && Number.isFinite(x) && x >= 0;
  const trimmed = (v) => (typeof v === 'string' ? v.trim() : '');
  function seatFields(src, fallbackCli) {
    const ct = window.CT_SHELL, cli = trimmed(src?.cli), c = cli || fallbackCli;
    const model = ct.bareModel(c, trimmed(src?.model));
    const effort = (c && model && ct.modelEncodesEffort(c, model)) || trimmed(src?.effort);
    return { cli, model, effort };
  }
  // Whether seat still matches plan's recorded seat on every field plan specifies, normalizing OpenCode's opencode:
  // prefix and Antigravity's embedded effort suffix so planner cost cues never quote a stale estimate after reseating.
  function seatMatchesPlan(p, seat) {
    if (!obj(seat)) return true;
    const rec = seatFields(p, trimmed(seat.cli)), cur = seatFields(seat, rec.cli);
    return (!rec.cli || cur.cli === rec.cli)
      && (!rec.model || cur.model === rec.model)
      && (!rec.effort || cur.effort === rec.effort);
  }
  // The mean cost in USD of one review seat matching seat on this host from p.seatUsd (`plan list`, planledgeragg() of
  // lib/planlist.sh), normalizing OpenCode's prefix and Antigravity's embedded effort; null when none matches.
  function reviewSeatUsd(p, seat) {
    if (!obj(p) || !Array.isArray(p.seatUsd) || !obj(seat)) return null;
    const s = seatFields(seat);
    if (!s.cli || !s.model || !s.effort) return null;
    const hit = p.seatUsd.find((row) => {
      if (!obj(row) || !isUsd(row.usd)) return false;
      const r = seatFields(row);
      return r.cli === s.cli && r.model === s.model && r.effort === s.effort;
    });
    return hit ? hit.usd : null;
  }
  // The mean cost in USD of one planner run on seat (defaulting to p's recorded seat) from p.runUsd (`plan list`,
  // planledgeragg() of lib/planlist.sh: of its spend ledger's priced run lines, a run that saved no answer too; null with
  // none). A record with no runUsd (an older engine's) takes it from messages, the plan's saved talk: of its planner
  // lines (each run's answer, planline()), those with a usd of 0 or more. null when reseated or none has one.
  function moreUsd(messages, p, seat) {
    if (obj(p) && !seatMatchesPlan(p, seat)) return null;
    if (obj(p) && Object.hasOwn(p, 'runUsd')) return isUsd(p.runUsd) ? p.runUsd : null;
    const u = (Array.isArray(messages) ? messages : []).filter((m) => obj(m) && m.role === 'assistant' && isUsd(m.usd));
    return u.length ? u.reduce((a, m) => a + m.usd, 0) / u.length : null;
  }
  // The Get 4 more options tooltip includes the cost to two decimals when available for the selected seat.
  const moreText = (ctx, messages, p, seat) => {
    const u = moreUsd(messages, p, seat);
    return `Generate 4 more options with the planner (paid run${u === null ? '' : `, ${ctx.money(u, true)}`})`;
  };
  // The Decisions tab counts chosen options (including any optimistic pick) except on decisions marked for revisit.
  const decidedOf = (list, again, st) => list.filter((x) => chosenOf(x, st) && !again.has(x.id)).length;
  const prevOf = (list, d) => {
    const at = Array.isArray(list) ? list.indexOf(d) : -1;
    return at > 0 ? list[at - 1] : undefined;
  };
  const nextOf = (list, d) => {
    const at = Array.isArray(list) ? list.indexOf(d) : -1;
    return at < 0 ? undefined : list[at + 1];
  };
  const nextClass = (chosen) => (chosen ? 'btn btn-ok btn-sm' : 'btn btn-sm');
  function recommendedPicks(list, st) {
    if (!Array.isArray(list)) return [];
    return list.reduce((out, d) => {
      if (obj(d) && text(d.id) && text(d.recommended) && !chosenOf(d, st)) out.push({ id: d.id, option: d.recommended });
      return out;
    }, []);
  }
  function shouldSkipCardClick(target, selectionText) {
    if (target?.closest?.('button, a, input, textarea, select')) return true;
    return Boolean(typeof selectionText === 'string' && selectionText.length > 0);
  }
  function sendChoicesHelp(ready, bad = 0) {
    if (bad) return `Cannot send choices while ${bad} decision${bad === 1 ? '' : 's'} of the plan could not be read.`;
    return ready
      ? 'Send all picks and notes to the planner for follow-up questions before drafting (paid).'
      : 'Pick every decision first to send all choices to the planner for follow-up questions before drafting.';
  }
  // Classify a Plan Decisions shortcut keydown event (after field/overlay guards): pick option A-H or step -1/+1, else null.
  function decisionKeyAction(e) {
    if (!e || e.defaultPrevented || e.isComposing) return null;
    const m = /^Digit([1-8])$/.exec(e.code || '');
    if (m && e.altKey && !e.ctrlKey && !e.metaKey) return { kind: 'pick', option: LETTERS[Number(m[1]) - 1] };
    if ((e.key === 'ArrowLeft' || e.key === 'ArrowRight') && !e.altKey && !e.ctrlKey && !e.metaKey && !e.shiftKey) {
      return { kind: 'step', delta: e.key === 'ArrowRight' ? 1 : -1 };
    }
    return null;
  }
  function rail(h, ctx, list, d, api, again, st) {
    const nav = h('nav', 'plan-dec-rail step-pills');
    nav.setAttribute('aria-label', 'Decisions');
    list.forEach((x, i) => {
      const c = chosenOf(x, st), revisit = again.has(x.id), done = c && !revisit;
      const b = api.button(h, '', 'step-pill plan-dec-row', `plan-dec-${i + 1}`, false, () => api.go(x.id));
      b.append(h('span', null, `#${i + 1}${revisit ? ' ! revisit' : done ? ' ✓' : ''}`), ' ',
        ctx.text.fill(h('span'), x.title, '', new Set(), 'title'));
      b.title = x.id + (c ? ' · ' + c : '');
      if (done) b.classList.add('done');
      if (x === d) { b.setAttribute('aria-current', 'step'); b.classList.add('active'); }
      nav.append(b);
    });
    return nav;
  }
  // The small picture of an option's layout (its visual: split, table or swim; any other, or none, a grid of 4), as
  // the approved walkthrough draws one in each card. It is made of empty blocks: it shows no text.
  const MINI = {
    split: [['mini-pane', ['mini-bar mini-bad', 'mini-bar mini-info mini-on', 'mini-bar mini-ok']], ['mini-pane', ['mini-bar mini-head mini-w65', 'mini-fill']]],
    table: [['mini-bar mini-head'], ['mini-bar mini-ok'], ['mini-bar mini-bad'], ['mini-bar']],
    swim: [['mini-lane', ['mini-tag', 'mini-pill mini-ok mini-w45', 'mini-pill mini-bad mini-w22']], ['mini-lane', ['mini-tag', 'mini-pill mini-info mini-w65']]],
    grid: [['mini-pane'], ['mini-pane'], ['mini-pane'], ['mini-pane']],
  };
  function previewTheme(root, matchMedia) {
    const el = root ?? (typeof document !== 'undefined' ? document.documentElement : null);
    const mm = matchMedia ?? window.matchMedia;
    return el?.dataset?.theme || (mm?.('(prefers-color-scheme: dark)')?.matches ? 'dark' : 'light');
  }
  function previewDoc(visualHtml, full = false) {
    const root = document.documentElement;
    const theme = previewTheme();
    const ink = window.getComputedStyle(root).color;
    const bodyCss = full
      ? `body { padding:16px; min-height:100%; color:${ink}; font:13px system-ui,sans-serif; overflow:auto }
body > svg { width:100%; height:auto }
a, button, input, select, textarea { pointer-events:none }`
      : `body { min-height:100vh; color:${ink}; font:13px system-ui,sans-serif;
  display:flex; align-items:center; justify-content:center }
body>* { max-width:100% }`;
    return `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'">
<meta name="color-scheme" content="${theme}">
<style>
* { box-sizing:border-box }
html,body { margin:0; background:transparent; color-scheme:${theme} }
${bodyCss}
</style>${visualHtml}`;
  }
  function watchPreview(doc, root, modal, OV, syncPick) {
    const bg = doc.getElementById('overlay-bg');
    const onBackdrop = (event) => {
      if (event.target === bg && OV.shows(modal)) OV.close(true);
    };
    bg.addEventListener('click', onBackdrop);
    const watch = new window.MutationObserver(() => {
      if (!root.isConnected) {
        watch.disconnect();
        bg.removeEventListener('click', onBackdrop);
        if (OV.shows(modal)) OV.close(false);
        modal.remove();
      } else if (!modal.isConnected || modal.hidden) {
        watch.disconnect();
        bg.removeEventListener('click', onBackdrop);
        modal.remove();
      } else syncPick();
    });
    watch.observe(doc.body, { childList: true, subtree: true });
    watch.observe(modal, { attributes: true, attributeFilter: ['hidden'] });
  }
  function previewDialog(h, OV) {
    const modal = h('dialog', 'modal-card opt-preview-modal');
    modal.open = true;
    const head = h('header', 'sheet-head');
    const heading = h('h2');
    heading.setAttribute('aria-live', 'polite');
    const close = h('button', 'btn btn-quiet', 'Close');
    const body = h('div', 'sheet-body');
    const frame = h('iframe');
    modal.id = 'plan-opt-preview-modal';
    modal.setAttribute('role', 'dialog');
    modal.setAttribute('aria-modal', 'true');
    heading.id = 'plan-opt-preview-heading';
    modal.setAttribute('aria-labelledby', heading.id);
    close.type = 'button';
    close.addEventListener('click', () => OV.close(true));
    head.append(heading, close);
    frame.setAttribute('sandbox', '');
    body.append(frame);
    const foot = h('footer', 'sheet-foot');
    modal.append(head, body, foot);
    return { modal, heading, close, frame, foot };
  }
  function openPreview(h, ctx, d, o, api, zoomBtn) {
    const OV = window.CT_OVERLAYS;
    const doc = zoomBtn.ownerDocument;
    doc.getElementById('plan-opt-preview-modal')?.remove();
    const { modal, heading, close, frame, foot } = previewDialog(h, OV);
    const root = api.workspace;
    const choice = zoomBtn.closest('.options-grid').dataset.choice;
    const options = d.options.filter((x) => x.visualHtml.trim());
    let thumbnail;
    const previous = api.button(h, 'Previous', 'btn', 'plan-preview-prev', false, () => show(prevOf(options, o)));
    const next = api.button(h, 'Next', 'btn', 'plan-preview-next', false, () => show(nextOf(options, o)));
    const choose = api.button(h, 'Choose', 'btn btn-primary', 'plan-preview-choose', false, () => {
      const pick = syncPick();
      if (choose.disabled) return;
      OV.close(true);
      pick.click();
    });
    function syncPick() {
      const pick = root.querySelector('#plan-opt-' + o.id);
      const grid = pick?.closest('.options-grid');
      choose.disabled = !pick || pick.disabled || grid.dataset.choice !== choice
        || pick.closest('.opt-card').querySelector('iframe')?.srcdoc !== thumbnail;
      return pick;
    }
    function show(option) {
      o = option;
      heading.replaceChildren();
      ctx.text.fill(heading, `Option ${o.id}: ${o.name}`, '', new Set(), 'title');
      frame.title = `Option ${o.id}: ${o.name} preview`;
      frame.srcdoc = previewDoc(o.visualHtml, true);
      thumbnail = previewDoc(o.visualHtml);
      previous.disabled = !prevOf(options, o);
      next.disabled = !nextOf(options, o);
      syncPick();
    }
    show(o);
    foot.append(previous, choose, next);
    const opener = () => root.querySelector('#' + zoomBtn.id);
    OV.dialog(modal, 'modal', close, opener);
    watchPreview(doc, root, modal, OV, syncPick);
  }
  function preview(h, ctx, d, o, api) {
    const box = h('span', 'opt-preview');
    if (o.visualHtml.trim()) {
      const frame = h('iframe');
      frame.setAttribute('sandbox', '');
      frame.setAttribute('inert', '');
      frame.setAttribute('aria-hidden', 'true');
      frame.srcdoc = previewDoc(o.visualHtml, false);
      const zoomBtn = h('button', 'btn btn-xs opt-zoom', 'Full size');
      zoomBtn.type = 'button';
      zoomBtn.id = 'plan-opt-zoom-' + o.id;
      zoomBtn.setAttribute('aria-label', `View option ${o.id} preview full size`);
      zoomBtn.setAttribute('aria-haspopup', 'dialog');
      zoomBtn.addEventListener('click', (event) => {
        event.stopPropagation();
        openPreview(h, ctx, d, o, api, zoomBtn);
      });
      box.append(frame, zoomBtn);
      return box;
    }
    box.setAttribute('aria-hidden', 'true');
    const kind = Object.hasOwn(MINI, o.visual) ? o.visual : 'grid', in1 = h('span', `mini mini-${kind}`);
    box.dataset.visual = kind;
    MINI[kind].forEach(([cls, kids]) => { const x = h('span', cls); (kids || []).forEach((k) => x.append(h('span', k))); in1.append(x); });
    box.append(in1);
    return box;
  }
  function card(h, ctx, d, o, i, api, chosen) {
    const on = chosen === o.id, article = h('article', `opt-card${on ? ' chosen' : ''}`), top = h('div', 'opt-head');
    const b = api.button(h, '', 'opt-pick', 'plan-opt-' + o.id, api.busy, () => api.pick(d.id, o.id));
    top.id = 'opt-head-' + o.id;
    b.dataset.opt = o.id;
    b.setAttribute('aria-labelledby', top.id);
    b.setAttribute('aria-pressed', String(on));
    b.title = `Shortcut: Alt+${i + 1}`;
    const name = h('span'), badges = h('span', 'opt-badges');
    name.append(h('span', 'opt-label', 'Option ' + o.id), ' ', ctx.text.fill(h('strong', 'opt-title'), o.name, '', new Set(), 'title'));
    if (d.recommended === o.id) badges.append(' ', h('span', 'badge-rec', 'Recommended'));
    if (on) badges.append(' ', h('span', 'badge-chosen', 'Chosen'));
    top.append(name, badges, b);
    article.append(top, preview(h, ctx, d, o, api));
    if (o.summary) article.append(' ', ctx.text.fill(h('span', 'opt-what'), o.summary, '', new Set(), 'title'));
    const trade = h('div', 'tradeoffs');
    for (const [cls, label, items] of [['opt-pro', 'Works well when', o.pros], ['opt-con', 'Watch out for', o.cons]]) {
      const col = h('div', cls);
      col.append(h('h4', null, label));
      for (const item of items) if (item) col.append(' ', ctx.text.fill(h('span'), item, '', new Set(), 'title'));
      if (col.children.length > 1) trade.append(' ', col);
    }
    if (trade.children.length) article.append(trade);
    article.addEventListener('click', (event) => {
      const pick = article.querySelector('button.opt-pick');
      if (!pick || pick.disabled) return;
      if (shouldSkipCardClick(event.target, window.getSelection?.()?.toString() || '')) return;
      pick.click();
    });
    return article;
  }
  function table(h, ctx, d, chosen) {
    const t = h('table', 'cmp-table'), head = h('tr'), body = h('tbody'), thead = h('thead');
    const cell = (tag, value, option) => ctx.text.fill(h(tag, option?.id === chosen ? 'chosen-cell' : null), value, '', new Set(), 'title');
    head.append(h('th'), ...d.options.map((o) => cell('th', `Option ${o.id}: ${o.name}`, o)));
    thead.append(head);
    d.comparison.forEach((r) => {
      const tr = h('tr'), th = cell('th', r[0]);
      th.scope = 'row';
      tr.append(th, ...r.slice(1).map((x, i) => cell('td', x, d.options[i])));
      body.append(tr);
    });
    t.append(thead, body);
    return t;
  }
  // Send the picks from this read and the latest notes as one confirmed planner turn.
  function sendChoices(api, st, list) {
    const said = choices(st, list);
    const message = `The choices made on the Board:\n${said}`;
    const over = Array.from(message).length - window.CT_SHELL.PLAN_MESSAGE_MAX;
    if (over > 0) {
      api.dr.note = { word: 'Too long', tone: 'bad', text: `Shorten the choices by ${over} characters.` };
      return api.paint();
    }
    const sentCustom = Object.fromEntries(list.filter((d) => d.chosen && customOf(st, d).trim()).map((d) => [d.id, customOf(st, d)]));
    api.turn(message, undefined, sentCustom);
  }
  function quickPick(h, api, d, o, chosen) {
    const pick = api.button(h, o.id, 'qp-btn', 'quick-' + o.id, api.busy, () => api.pick(d.id, o.id));
    pick.title = 'Choose option ' + o.id;
    pick.dataset.focus = `plan:${api.plan.id}:pick:${d.id}:${o.id}`;
    pick.setAttribute('aria-pressed', String(o.id === chosen));
    return pick;
  }
  function dockEl(h, ctx, d, st, prev, next, picks, chosen, list, bad, api) {
    const dock = h('div', 'plan-dec-actions');
    const f = h('input', 'field plan-dec-custom');
    f.id = 'plan-dec-custom'; f.maxLength = 800; f.value = customOf(st, d);
    f.placeholder = 'For example, use option A with a shorter label.';
    const apply = api.button(h, 'Send note', 'btn btn-primary btn-sm', 'plan-apply', api.busy || !f.value.trim(),
      () => api.turn(`Customize decision ${d.id}${chosen ? ', Option ' + chosen : ''}: ${f.value.trim()}`, 'Send note', { [d.id]: f.value }));
    apply.dataset.focus = `plan:${api.repo}:${api.plan.id}:step:apply`;
    apply.title = 'Send the note with or without a choice (Cmd+Enter or Ctrl+Enter). This starts a paid run.';
    apply.append(' ', window.PLAN_START.costHintEl(h, ctx, api.plan, api.seat));
    f.addEventListener('input', () => {
      apply.disabled = api.busy || !f.value.trim();
      api.custom(d.id, f.value);
    });
    f.addEventListener('keydown', (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      if (!api.busy && !apply.disabled) apply.click();
    });
    const more = api.button(h, 'Get 4 more options', 'btn btn-cost btn-sm', 'plan-more', api.busy || d.options.length === LETTERS.length, api.run);
    more.dataset.focus = `plan:${api.repo}:${api.plan.id}:step:more`;
    more.title = moreText(ctx, api.talk, api.plan, api.seat);
    more.append(' ', window.PLAN_START.costHintEl(h, ctx, api.plan, api.seat));
    const prevBtn = api.button(h, '← Prev', 'btn btn-sm', 'plan-dec-prev', !prev, () => prev && api.go(prev.id));
    const act = nextAction(api.plan, null, api.busy);
    const draftBtn = api.button(h, act.label, next ? 'btn btn-sm btn-quiet' : nextClass(chosen),
      next ? 'plan-dec-draft' : 'plan-dec-next', false, () => api.document(act.draft));
    if (act.draft) draftBtn.append(' ', window.PLAN_START.costHintEl(h, ctx, api.plan, api.seat, 'draft'));
    const help = ctx.text.fill(h('p', 'plan-dec-dock-help'),
      'Send note asks the planner to change this decision with or without a pick. Get 4 more options asks for more choices. Both cost money.',
      '', new Set(), 'why');
    const panel = h('div', 'plan-custom-panel');
    panel.id = 'plan-custom-panel';
    const label = h('label', null, 'Change this decision');
    label.htmlFor = f.id;
    panel.append(label, f, apply, help);
    const toggle = api.button(h, 'Customize ▾', 'btn btn-sm', 'plan-customize', false, () => {
      st.customizing = panel.hidden ? d.id : null;
      panel.hidden = !panel.hidden;
      toggle.setAttribute('aria-expanded', String(!panel.hidden));
    });
    panel.hidden = st.customizing !== d.id;
    toggle.setAttribute('aria-controls', panel.id);
    toggle.setAttribute('aria-expanded', String(!panel.hidden));
    picks.prepend(h('span', 'muted-xs', 'Quick pick:'));
    picks.append(toggle, more);
    const btns = h('div', 'plan-dec-btns'), footer = h('div', 'plan-dec-footer');
    btns.append(prevBtn);
    if (next) btns.append(api.button(h, nextAction(api.plan, next, api.busy).label, nextClass(chosen),
      'plan-dec-next', false, () => api.go(next.id)));
    const ready = !bad && list.every((x) => x.chosen);
    const keyHint = window.PLAN_STATE.submitHint(h, 'send note');
    keyHint.prepend(
      h('kbd', null, 'Alt+1'), '–', h('kbd', null, 'Alt+8'), ' pick · ',
      h('kbd', null, '←'), ' / ', h('kbd', null, '→'), ' switch decision · ',
    );
    footer.append(keyHint);
    const sendBtn = api.button(h, 'Send choices', 'btn btn-sm btn-cost', 'plan-send-choices', api.busy || !ready, () => sendChoices(api, st, list));
    sendBtn.dataset.focus = `plan:${api.repo}:${api.plan.id}:step:choices`;
    sendBtn.title = 'Send all saved picks and notes to the planner for follow-up questions before drafting (paid run).';
    sendBtn.append(' ', window.PLAN_START.costHintEl(h, ctx, api.plan, api.seat));
    btns.append(sendBtn, draftBtn);
    footer.append(ctx.text.fill(h('span', 'plan-dec-send-note'), sendChoicesHelp(ready, bad), '', new Set(), 'why'));
    dock.append(picks, btns, panel, footer);
    return dock;
  }
  function showTalk(ctx, box, talk) {
    const { h } = ctx, turns = window.PLAN_MD.proseTurns(talk?.messages);
    const latest = turns.findLast((t) => t.role === 'assistant');
    const history = box.querySelector('details');
    const earlier = turns.filter((t) => t !== latest);
    history.hidden = !earlier.length;
    history.lastChild.replaceChildren();
    for (const t of earlier) {
      history.lastChild.append(h('strong', null, t.role === 'user' ? 'You' : 'Planner'), window.PLAN_MD.el(h, t.text));
    }
    const answer = box.firstChild;
    answer.replaceChildren();
    if (talk?.failed) ctx.text.fill(answer, talk.failed, '', new Set(), 'why');
    if (talk?.failed && turns.length) answer.append(h('p', 'board-from', 'Showing the last conversation the Board could read.'));
    if (latest) answer.append(window.PLAN_MD.el(h, latest.text));
  }
  function replyEl(h, ctx, api, st) {
    const card = h('section', 'why-block plan-stage plan-reply'), box = h('div', 'plan-talk');
    const history = h('details');
    history.open = Boolean(st.historyOpen);
    history.ontoggle = () => { st.historyOpen = history.open; };
    history.append(h('summary', null, 'Earlier conversation'), h('div'));
    box.append(h('div'), history);
    showTalk(ctx, box, api.dr.talk[api.plan.id]);
    const row = h('div', 'plan-revise'), label = h('label', null, 'Reply to the planner');
    const field = h('textarea', 'field');
    label.htmlFor = field.id = 'plan-reply';
    field.value = st.reply || '';
    const send = api.button(h, 'Send reply', 'btn btn-cost', 'plan-send-reply', api.busy || !field.value.trim(),
      () => api.turn(field.value, 'Send reply', undefined, true));
    send.dataset.focus = `plan:${api.repo}:${api.plan.id}:step:reply`;
    send.append(' ', window.PLAN_START.costHintEl(h, ctx, api.plan, api.seat));
    field.oninput = () => {
      st.reply = field.value;
      send.disabled = api.busy || !field.value.trim();
    };
    field.onkeydown = (e) => {
      if (!window.PLAN_STATE.isSubmitKey(e)) return;
      e.preventDefault();
      send.click();
    };
    row.append(field, send, window.PLAN_STATE.submitHint(h, 'send reply'));
    card.append(h('h2', null, "Planner's reply"), box, label, row);
    return card;
  }
  function el(h, ctx, api) {
    const sec = h('section', 'plan-stage plan-decisions'), { list, bad } = decisionsOf(api.plan), st = stateOf(api.dr, api.plan.id);
    sec.dataset.stage = '2';
    if (window.PLAN_SPEC.seeded(api.plan)) {
      sec.append(window.PLAN_SPEC.nextEl(h, ctx, api));
      return sec;
    }
    sec.append(replyEl(h, ctx, api, st));
    if (!list.length) sec.append(h('h2', null, 'Decisions'));
    if (bad) sec.append(h('p', 'board-from', `${bad} decision${bad === 1 ? '' : 's'} of the plan could not be read, so ${bad === 1 ? 'it is' : 'they are'} not shown.`));
    const d = activeOf(st, list);
    if (!d) { sec.append(h('p', 'board-from', 'The plan has no decisions to show yet.')); return sec; }
    const at = list.indexOf(d), prev = prevOf(list, d), next = nextOf(list, d), chosen = chosenOf(d, st);
    const main = h('div', 'plan-dec-main'), line = h('header', 'doc-header'), grid = h('div', 'options-grid');
    const question = ctx.text.fill(h('h2'), d.title, '', new Set(), 'title');
    question.id = 'plan-question'; question.tabIndex = -1;
    line.append(h('div', 'eyebrow', `DECISION ${at + 1} OF ${list.length}`), question);
    if (d.category) line.append(ctx.text.fill(h('span', 'cat-pill'), d.category, '', new Set(), 'title'));
    if (d.summary) line.append(ctx.text.fill(h('p', 'doc-desc'), d.summary, '', new Set(), 'title'));
    const staleMsg = staleNotice(api.plan, st);
    if (staleMsg) line.append(ctx.chip(staleMsg, 'warn'));
    const recPicks = recommendedPicks(list, st);
    const headActs = h('div', 'plan-dec-head-acts');
    const clearBtn = api.button(h, 'Clear pick', 'btn btn-sm btn-quiet', 'plan-clear', api.busy || !chosen, () => api.pick(d.id, 'none', undefined, undefined, { btn: clearBtn }));
    clearBtn.dataset.focus = `plan:${api.plan.id}:pick:${d.id}:none`;
    headActs.append(clearBtn);
    if (recPicks.length) {
      const recBtn = api.button(h, 'Pick all recommended', 'btn btn-sm', 'plan-pick-recommended', api.busy, () => api.pickRecommended(undefined, { btn: recBtn }));
      recBtn.dataset.focus = `plan:${api.plan.id}:pick-recommended`;
      recBtn.title = `Pick the recommended option on ${recPicks.length} undecided decision${recPicks.length === 1 ? '' : 's'}.`;
      headActs.append(recBtn);
    }
    line.append(headActs);
    grid.setAttribute('role', 'group'); grid.setAttribute('aria-label', `Options of ${d.id}`);
    grid.dataset.choice = JSON.stringify([api.plan.id, d.id]);
    const picks = h('div', 'quick-picks');
    d.options.forEach((o, i) => {
      grid.append(card(h, ctx, d, o, i, api, chosen));
      picks.append(quickPick(h, api, d, o, chosen));
    });
    main.append(line, grid);
    if (d.comparison.length) {
      const compare = h('div', 'compare-wrap');
      compare.dataset.choice = grid.dataset.choice;
      compare.append(table(h, ctx, d, chosen));
      main.append(h('h2', null, 'How they compare'), compare);
    }
    main.append(dockEl(h, ctx, d, st, prev, next, picks, chosen, list, bad, api));
    sec.append(rail(h, ctx, list, d, api, revisitOf(api.plan), st), main);
    return sec;
  }
  window.PLAN_DEC = { LETTERS, decisionsOf, stateOf, activeOf, chosenOf, pickOf, staleKind, staleNotice, unsentCustom, nextAction, nextClass, custom, choices, revisitOf, reviewSeatUsd, moreUsd, moreText, decidedOf, prevOf, nextOf, recommendedPicks, shouldSkipCardClick, sendChoicesHelp, decisionKeyAction, previewTheme, showTalk, el };
})();
