// SPDX-License-Identifier: Apache-2.0
// Needs you (panels/needs.js) shares triage actions across blocked cards, asks and decisions.
// A precedent can put an ask's matching option first. Decide keeps its original number and question time.
// Success shows Handled on a triage row and greys an ordinary ask. A refusal restores the buttons.
(() => {
  'use strict';
  function choices(x, kind) {
    const { recommended: rec, alternatives } = x.triage;
    const valid = (a) => ['retry', 'comment-retry', 'unblock', 'shut', 'decide', 'answer', 'review', 'push-now', 'merge-pr'].includes(a?.action)
      && Array.isArray(a.args) && a.args.every((v) => typeof v === 'string' || Number.isSafeInteger(v));
    if (!valid(rec)) return [];
    const other = Array.isArray(alternatives) ? alternatives.filter(valid) : [];
    if (kind === 'asks' && rec.action === 'answer' && x.options?.length) {
      const options = x.options.map((o, i) => ({
        label: `Option ${i + 1}: ${o}`, action: 'decide', args: [x.card, i + 1],
      }));
      const match = x.options.indexOf(x.triage.ruling?.answer);
      if (match > 0) options.unshift(...options.splice(match, 1));
      return [...options, { label: 'Shut card', action: 'shut', args: [x.card] }, ...other];
    }
    if (kind === 'blocked' && rec.action === 'retry' && rec.args?.[1] === '--usd' && x.issue > 0) {
      const extra = [];
      if (!other.some((a) => a.action === 'retry' && a.args.includes('--fresh')))
        extra.push({ label: 'Retry fresh', action: 'retry', args: [x.issue, '--fresh'] });
      if (!other.some((a) => a.action === 'unblock'))
        extra.push({ label: 'Hold', action: 'unblock', args: [x.issue] });
      return [rec, ...extra, ...other];
    }
    return [rec, ...other];
  }
  const optionArgs = (x, number) => [x.card, String(number), '--asked', x.since];
  function controlArgs(x, choice) {
    const args = choice.args.map(String);
    if (choice.action === 'decide') {
      if (args[0] !== x.card || !x.since || !x.options?.[Number(args[1]) - 1]) return null;
      return optionArgs(x, args[1]);
    }
    // The host adds --hold to unblock.
    if (choice.action === 'unblock' && args[1] === '--hold') return [args[0]];
    return args;
  }
  const actionControls = 'button:not(.save-rule), input';
  function submission(x, ctx, sent, box, fill) {
    const { h } = ctx, note = h('div', 'answer-note');
    note.setAttribute('role', 'status');
    const submit = async (action, args, option) => {
      const lock = (on) => { for (const b of box.querySelectorAll(actionControls)) b.disabled = on; };
      lock(true);
      note.textContent = 'Sending…';
      let result = await sent(ctx, { repo: x.repo, action, args }, x);
      if (action === 'depends' && result.ok) {
        result = await sent(ctx, { repo: x.repo, action: 'release', args: [args[0]] });
      }
      note.replaceChildren();
      if (!result.ok) {
        lock(result.taken);
        fill(note, result.taken || result.localError ? result.said : `Not done: ${result.said}`);
        return;
      }
      if (action === 'ask-push') {
        lock(false);
        window.DASH_APP.needActions.sentPush(x.repo, args[0]);
        ctx.redraw();
      } else note.append(ctx.chip('Handled', 'ok'));
      if (option) note.append(' ', sentNote(Number(option) - 1));
    };
    return { note, submit };
  }
  function triageControls(x, kind, ctx, sent, box, fill) {
    const { h } = ctx;
    const toggle = h('button', 'btn', 'Custom…'), wrap = h('div', 'answer custom-wrap');
    const field = h('input', 'field'), run = h('button', 'btn btn-primary', 'Run');
    toggle.type = run.type = 'button';
    field.maxLength = 500;
    field.placeholder = 'Type custom instruction, scope comment, or decision answer...';
    field.setAttribute('aria-label', 'Custom instruction');
    wrap.append(field, run);
    const show = (open) => {
      wrap.hidden = !open;
      toggle.setAttribute('aria-expanded', String(open));
      if (open && field.isConnected) ctx.focusInto(field);
    };
    toggle.addEventListener('click', () => show(wrap.hidden));
    const { note, submit } = submission(x, ctx, sent, box, fill);
    // decisionRow connects the same bar to the decision's draft and /answer.
    if (kind !== 'decisions') run.addEventListener('click', () => {
      const text = field.value.trim();
      if (!text) { ctx.focusInto(field); return; }
      if (kind === 'blocked') submit('comment-retry', [String(x.issue), text]);
      else if (/^\d+$/.test(text)) submit('decide', optionArgs(x, text), text);
      else submit('decide', [x.card, text]);
    });
    return { toggle, wrap, note, show, submit };
  }
  function triageRow(x, kind, ctx, sent, open = false) {
    if (!x.triage) return null;
    const { h } = ctx, { diag, ruling } = x.triage;
    const box = h('div', 'triage'), form = h('div', 'answer');
    const fill = (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why');
    if (diag) box.append(fill(h('div', 'diag-strip why-block'), diag));
    if (ruling) {
      const citation = [ruling.utc, ruling.question, ruling.answer].filter(Boolean).join(' · ');
      if (citation) box.append(fill(h('p', 'hint precedent'), `Precedent: ${citation}`));
    }
    const { toggle, wrap, note, show, submit } = triageControls(x, kind, ctx, sent, box, fill);
    show(open);
    choices(x, kind).forEach((choice, i) => {
      const { action, label } = choice;
      const args = controlArgs(x, choice);
      if (!args) return;
      const b = h('button', `btn btn-option ${i ? 'alt-btn' : 'rec-btn btn-ok'}`);
      b.type = 'button';
      // renew keeps the old click handler when the label stays the same.
      b.dataset.act = JSON.stringify([x.repo, action, args]);
      if (!i) b.append(h('strong', null, 'Recommended'), ' ');
      fill(b, label || action);
      b.addEventListener('click', () => {
        const row = b.closest('li');
        if (action === 'review' || action === 'answer') {
          if (kind === 'decisions') return show(true);
          const more = row.querySelector(':scope > .block-more');
          if (more) { more.hidden = false; more.open = true; }
          const target = row.querySelector(':scope > .block-more summary, .rec-btn[data-option]');
          if (target) ctx.focusInto(target);
          else show(true);
          return;
        }
        submit(action, args, b.dataset.option);
      });
      if (action === 'decide') b.dataset.option = args[1];
      form.append(b);
    });
    if (!form.querySelector('.rec-btn')) return null;
    box.append(form);
    if (kind !== 'blocked' || x.issue > 0) {
      form.append(toggle);
      box.append(wrap);
    }
    standingControls(x, ctx, sent, form, fill);
    box.append(note, triageDetails(x, kind, ctx, fill));
    return box;
  }
  function pushWaitChip(x, ctx) {
    const n = x.unpushed?.length;
    return n ? ctx.chip(n === 1 ? '1 landing waits' : n + ' landings wait', 'warn') : null;
  }
  function actionButton(h, x, form, submit) {
    return (label, action, args, cls) => {
      const b = h('button', 'btn ' + cls, label);
      b.type = 'button';
      b.dataset.act = JSON.stringify([x.repo, action, args]);
      b.addEventListener('click', () => submit(action, args));
      form.append(b);
      return b;
    };
  }
  function ciWarnEl(x, ctx) {
    const api = window.DASH_REMOTE_CI;
    const w = api?.ciWarning?.(x.remoteCi, x.repoUrl);
    if (!w) return null;
    const h = ctx.h, wrap = h('div', 'ci-merge-warn');
    wrap.dataset.ci = w.state;
    const detail = h('span', 'ci-merge-detail');
    const fill = (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why');
    api.fillCiWarningDetail(detail, h, w, fill);
    wrap.append(ctx.chip(w.chip, w.tone), detail);
    if (w.url && w.linkLabel) {
      const a = h('a', 'push-sha ci-link', w.linkLabel);
      a.href = w.url;
      a.target = '_blank';
      a.rel = 'noopener';
      wrap.append(a);
    }
    return wrap;
  }
  function pushActionButtons(x, button, recommended = true, ctx = null) {
    const pr = x.landingPr?.number, merge = Number.isSafeInteger(pr) && pr > 0;
    const n = x.unpushed?.length, commits = n === 1 ? 'commit' : 'commits';
    if (x.fix?.state === 'blocked') {
      for (const [id, name, key, args] of window.DASH_APP.needActions.pushActions(x)) {
        const fresh = id === 'retry-fresh';
        const control = button(name, fresh ? 'retry' : id, fresh ? [...args, '--fresh'] : args, recommended && id === 'retry' ? 'rec-btn btn-ok' : 'alt-btn');
        control.dataset.key = key;
        control.setAttribute('aria-keyshortcuts', key);
      }
      return;
    }
    button(n ? `Push now · Pushes ${n} ${commits}` : 'Push now', 'push-now', [], recommended ? 'rec-btn btn-ok' : 'alt-btn');
    if (merge) {
      const warn = ctx ? ciWarnEl(x, ctx) : null;
      const btn = button(`Merge PR #${pr}`, 'merge-pr', [String(pr)], 'alt-btn');
      if (warn) {
        const actions = ctx.h('div', 'ci-merge-actions');
        const link = warn.querySelector('a.ci-link');
        if (link) actions.append(link);
        actions.append(btn);
        warn.append(actions);
        return warn;
      }
    }
  }
  // Reuse row nodes when a card moves between Needs you groups (e.g. blocked <-> Foreman has it)
  // so open Inspect diff / output folds and keyboard focus survive the move.
  function collectCardMoves(el, items, groups, ctx) {
    const targetGroup = new Map();
    for (const k of groups) {
      for (const x of items[k] || []) targetGroup.set(`${x.repo}\n${x.card}`, k);
    }
    const moved = new Map(), wasActive = document.activeElement;
    let keepFocus = false;
    for (const k of groups) {
      const rows = el.querySelector(`[data-group="${k}"] .rows`);
      if (!rows) continue;
      for (const li of rows.children) {
        const id = li.dataset?.card;
        const to = id ? targetGroup.get(id) : null;
        if (!to || to === k) continue;
        moved.set(id, li);
        if (wasActive && li.contains(wasActive)) keepFocus = true;
      }
    }
    return {
      moved,
      restore() {
        if (keepFocus && wasActive?.isConnected && document.activeElement !== wasActive) {
          ctx.focusQuiet(wasActive);
        }
      },
    };
  }
  function syncRowAttrs(li, fresh) {
    li.classList.toggle('ops-item', fresh.classList.contains('ops-item'));
    if (fresh.tabIndex === 0) li.tabIndex = 0;
    else if (li.getAttribute('tabindex') === '0') li.removeAttribute('tabindex');
  }
  // Keep a pending row's Undo bar and disable any triage controls drawn during a redraw or group move.
  function renewRow(li, fresh, ctx, keepPending) {
    const answer = keepPending && (li.classList.contains('is-pending') || li.classList.contains('is-sending')) ? li.querySelector(':scope > .answer') : null;
    ctx.renew(li, fresh);
    syncRowAttrs(li, fresh);
    if (!answer) return;
    const now = li.querySelector(':scope > .answer');
    if (now && now !== answer) now.replaceWith(answer);
    else if (!now) li.insertBefore(answer, li.querySelector(':scope > .row-meta'));
    li.querySelectorAll(':scope > .triage').forEach((el) => el.querySelectorAll(actionControls).forEach((x) => { x.disabled = true; }));
  }
  function shutCardButton(x, button, cls) {
    return button('Shut card', 'shut', x.part ? [x.card, '--done'] : [x.card], cls);
  }
  function pushFailureRows(x, ctx, fill) {
    return window.DASH_APP.needActions.pushFailures(x).map(([file, line]) => {
      const row = ctx.h('div', 'why-block');
      row.append(ctx.text.named('test', file), ' ', fill(ctx.h('span'), line));
      return row;
    });
  }
  function customRow(x, ctx, sent) {
    const { h } = ctx, box = h('div', 'triage');
    const fill = (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why');
    if (x.push) {
      const form = h('div', 'act-row'), { note, submit } = submission(x, ctx, sent, box, fill);
      const warn = pushActionButtons(x, actionButton(h, x, form, submit), false, ctx);
      if (warn) form.append(warn);
      box.append(form, note);
      return box;
    }
    // Work already on main: Shut card, as opsRow() has it. Only --done records a split part as landed, and starts the parts that wait on it.
    if (x.onMain === true) {
      const form = h('div', 'act-row'), { note, submit } = submission(x, ctx, sent, box, fill);
      shutCardButton(x, actionButton(h, x, form, submit), 'alt-btn');
      box.append(form, note);
      return box;
    }
    if (!(x.issue > 0)) return null;
    const form = h('div', 'answer');
    const { toggle, wrap, note, show } = triageControls(x, 'blocked', ctx, sent, box, fill);
    show(false);
    form.append(toggle);
    box.append(form, wrap, note);
    return box;
  }
  function opsDiagnostic(x, ctx, fill, kind) {
    const { h } = ctx;
    const diag = h('div', 'diag-strip');
    const { diag: reason, guardrail, recommended } = x.triage || {};
    if (x.push) {
      diag.append(...pushFailureRows(x, ctx, fill), fill(h('div', 'why-block'), x.reason || ''));
      if (x.foreman?.note) diag.append(fill(h('div'), x.foreman.note));
      return diag;
    }
    if (kind === 'whole') diag.append(fill(h('div'), x.title || x.reason || 'The whole-feature review did not run.'));
    else if (kind === 'pipeline' && x.cost) {
      if (reason && reason !== x.title) diag.append(fill(h('div'), reason));
      diag.append(fill(h('div'), `Cost to every card: ${x.cost}`));
    } else diag.append(fill(h('div'), reason || x.reason || x.tail || ''));
    const why = kind === 'pipeline' && guardrail ? `Guardrail: ${guardrail}` : guardrail || recommended?.why;
    if (why && why !== reason) diag.append(fill(h('div', 'ruling-line'), why));
    return diag;
  }
  function pushControls(x, ctx, head, fill, button) {
    const wait = pushWaitChip(x, ctx);
    head.append(ctx.chip('Push', 'bad'), fill(ctx.h('span'), x.title || 'Push failed'));
    if (wait) head.append(wait);
    if (x.fix?.state === 'blocked') {
      const since = window.DASH_APP.needActions.pushOwner(x);
      if (since) head.append(ctx.chip(since, 'info'));
    }
    return pushActionButtons(x, button, true, ctx);
  }
  function heldCardControls(x, h, head, fill, button) {
    head.append(fill(h('span'), x.title), fill(h('span', 'hint'), x.label));
    button('Release', 'release', [x.card], 'rec-btn btn-ok');
    button('Shut', 'shut', [x.card], 'alt-btn');
  }
  function wholeDismissControls(x, ctx, sent, li, head, form, note, fill) {
    head.append(ctx.chip('REVIEW FAILED', 'bad'), ctx.issueLink(x));
    const off = ctx.h('button', 'btn alt-btn', 'Dismiss');
    off.type = 'button';
    off.dataset.act = JSON.stringify([x.repo, 'whole-dismiss', [String(x.issue)]]);
    off.addEventListener('click', async () => {
      off.disabled = true;
      const g = li.closest('[data-group]');
      li.hidden = true;
      if (g && Array.from(g.querySelectorAll('.rows > li')).every((el) => el.hidden)) g.hidden = true;
      note.replaceChildren();
      const r = await sent(ctx, { repo: x.repo, action: 'whole-dismiss', args: [String(x.issue)] }, x);
      if (!r.ok) {
        li.hidden = false;
        if (g) g.hidden = false;
        off.disabled = false;
        fill(note, r.localError || `Not dismissed: ${r.said}`);
      }
    });
    form.append(off);
  }
  function opsRow(x, ctx, sent, kind) {
    const { h } = ctx, { push, issue, dependency, triage } = x;
    const fill = (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why-said');
    const li = h('li', 'row ops-item'), head = h('div', 'item-title');
    const box = h('div', 'triage'), form = h('div', 'act-row'), { note, submit } = submission(x, ctx, sent, box, fill);
    const button = actionButton(h, x, form, submit);
    if (kind === 'whole') {
      wholeDismissControls(x, ctx, sent, li, head, form, note, fill);
    } else if (kind === 'stopped' || kind === 'nightly') {
      const stopped = kind === 'stopped';
      head.append(ctx.chip(stopped ? 'STOPPED' : 'NIGHTLY OFF', stopped ? 'bad' : 'warn'), fill(h('span'), x.title || ''));
      if (stopped) button('Resume loop', 'resume', [], 'rec-btn btn-ok');
      else button('Enable nightly', 'rules', ['nightly=on'], 'rec-btn btn-ok');
    } else if (kind === 'onMain') {
      head.append(ctx.chip('ALREADY ON MAIN', 'ok'), ctx.cardLink(x), fill(h('span'), x.title || x.card));
      shutCardButton(x, button, 'rec-btn btn-ok');
      if (triage) standingControls(x, ctx, sent, form, fill);
    } else if (kind === 'heldCards') {
      heldCardControls(x, h, head, fill, button);
    } else if (kind === 'pipeline') {
      const badge = ctx.chip('NEW · AUTO-FILED', 'quiet');
      badge.classList.add('auto-filed');
      head.append(badge, fill(h('span'), `#${issue} ${x.title || 'untitled'}`));
      button('Close as stale noise', 'close', [String(issue)], 'rec-btn btn-ok');
      button(`Release #${issue}`, 'release', [String(issue)], 'alt-btn');
      button('Keep held', 'hold', [String(issue)], 'alt-btn');
    } else if (push) {
      if (x.fix?.state === 'blocked') li.tabIndex = 0;
      const warn = pushControls(x, ctx, head, fill, button);
      if (warn) form.append(warn);
      if (triage) standingControls(x, ctx, sent, form, fill);
    } else {
      head.append(ctx.chip('DEP SHUT', 'warn'), fill(h('span'), `#${issue} ${x.title || 'untitled'} waits on closed #${dependency}`));
      if (x.direct === true) button(`Remove dep #${dependency} & release`, 'depends', [String(issue), 'remove', String(dependency)], 'rec-btn btn-ok');
      button(`Close #${issue}`, 'close', [String(issue)], 'alt-btn');
    }
    head.append(ctx.tag(x.repo));
    box.append(form, note);
    li.append(head, opsDiagnostic(x, ctx, fill, kind), box);
    return li;
  }
  function standingControls(x, ctx, sent, form, fill) {
    const { h } = ctx, { alwaysRule } = x.triage;
    if (typeof alwaysRule?.kind === 'string' && alwaysRule.kind) {
      const save = fill(h('button', 'btn save-rule'), 'Always do this');
      const status = h('span', 'hint');
      status.setAttribute('role', 'status');
      const args = [alwaysRule.kind, 'on'];
      save.type = 'button';
      save.title = alwaysRule.label || alwaysRule.kind;
      save.dataset.act = JSON.stringify([x.repo, 'standing', args]);
      save.addEventListener('click', async () => {
        save.disabled = true;
        status.replaceChildren();
        save.dispatchEvent(new window.CustomEvent('open-drawer', { bubbles: true }));
        // Saving a rule leaves the card available for its own action.
        const result = await sent(ctx, { repo: x.repo, action: 'standing', args });
        if (result.ok) fill(status, 'Rule saved');
        else {
          save.disabled = false;
          fill(status, result.localError || `Not done: ${result.said}`);
        }
      });
      form.append(save, status);
    }
  }
  function triageDetails(x, kind, ctx, fill) {
    const { h } = ctx, { diag, recommended } = x.triage;
    const more = h('details', 'block-more');
    more.append(fill(h('summary'), 'Inspect diag & logs'));
    const why = recommended.why || diag || recommended.label;
    if (why) more.append(fill(h('div', 'why-block'), why));
    if (kind !== 'blocked' && x.tail) {
      const output = ctx.output(x.tail, x.card, null, null, ctx.text.repoOf(x), x.repo);
      if (output) more.append(output);
    }
    return more;
  }
  // The row of card x; link: the card's link, as Needs you draws it for its other cards; sent: Needs you's POST
  // /control, read as {ok, said} (controlSaid, panels/needs.js).
  function askRow(x, ctx, link, sent) {
    const h = ctx.h, li = h('li', 'row'), head = h('div', 'row-main');
    head.append(link, h('span', 'title', x.title || 'untitled'), ctx.chip('Asks you', 'warn'));
    const meta = h('p', 'row-meta');
    meta.append(ctx.tag(x.repo), ctx.since(x.since, ' ago'));
    const ask = h('div', 'reason why-block');
    ask.append(h('strong', 'why-label', 'Its question'), ctx.text.fill(h('div', 'why-text'), x.question, x.repoUrl || null, new Set(), 'why'));
    const triage = triageRow(x, 'asks', ctx, sent);
    if (triage) {
      li.append(head, meta, ask, triage);
      return li;
    }
    const form = h('div', 'answer'), note = h('p', 'answer-note');
    note.setAttribute('aria-live', 'polite');
    const buttons = x.options.map((o, i) => {
      const b = ctx.text.fill(h('button', 'btn btn-option'), o, null, new Set(), 'why');
      b.type = 'button'; b.dataset.option = String(i + 1);
      b.setAttribute('aria-label', `Option ${i + 1}: ${o}`);
      return b;
    });
    const lock = (on) => { buttons.forEach((b) => { b.disabled = on; }); };
    buttons.forEach((b, i) => b.addEventListener('click', () => {
      if (b.disabled) return;
      lock(true);
      note.textContent = 'Sending…';
      // The time the shown question was asked goes with its option: the host refuses it when the card asks another
      // question now, or waits on none (answered, shut or blocked), so a stale button never answers what it does not show.
      sent(ctx, { action: 'decide', args: optionArgs(x, i + 1), repo: x.repo })
        .then((r) => {
          if (!r.ok) { lock(false); note.replaceChildren(); ctx.text.fill(note, r.localError || `Not done: ${r.said}`, null, new Set(), 'why'); return; }
          li.classList.add('is-pending');
          note.textContent = sentNote(i);
        });
    }));
    form.append(...buttons);
    li.append(head, meta, ask, form, note);
    return li;
  }
  // What the row says once the host took option i (from 0): the answer is written, but the card can still block, as
  // its dollar limits block it once the session that asked has spent them (askowner(), lib/decision.sh).
  function sentNote(i) {
    return `Sent option ${i + 1}. The card goes on with it, unless its dollar limit is spent: then it blocks. The Board shows which in about a minute.`;
  }
  window.DASH_APP.part('needs-ask', () => ({ askRow, sentNote, choices, triageRow, customRow, opsRow, pushFailureRows, pushWaitChip, collectCardMoves, syncRowAttrs, renewRow, actionControls }));
})();
