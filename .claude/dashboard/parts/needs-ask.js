// SPDX-License-Identifier: Apache-2.0
// Needs you (panels/needs.js) shares triage actions across blocked cards, asks and decisions.
// A precedent can put an ask's matching option first. Decide keeps its original number and question time.
// ACT_FEEDBACK shows progress and the result on the pressed button, with notes in the shared message. A refusal restores the buttons.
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
  const af = () => window.ACT_FEEDBACK;
  const openNeeds = () => window.CT_OVERLAYS?.showDock?.(true, 'all');
  const actionControls = 'button:not(.save-rule), input';
  function submission(x, ctx, sent, box) {
    const submit = async (action, args, option, btn = null, keyOverride = null) => {
      const lock = (on, skip = null) => { for (const b of box.querySelectorAll(actionControls)) if (b !== skip) b.disabled = on; };
      const [running, doneVerb] = af()?.verbs(action, args) || ['Working', 'Done'];
      const fbKey = keyOverride || `needs:triage:${x.repo}:${x.card || x.issue || x.id}:${action}:${JSON.stringify(args)}`;
      const focus = btn?.dataset?.focus || fbKey;
      if (btn) btn.dataset.focus = focus;
      lock(true, btn);
      const ctrl = af()?.start({ key: fbKey, focus, btn, repo: x.repo, page: 'Needs you', running, done: doneVerb, onShow: openNeeds });
      let result = await sent(ctx, { repo: x.repo, action, args }, x);
      if (action === 'depends' && result.ok) {
        result = await sent(ctx, { repo: x.repo, action: 'release', args: [args[0]] });
      }
      if (!result.ok) {
        if (result.taken) {
          lock(true, btn);
          ctrl?.fail({ reason: result.said, taken: true, takenTitle: `${doneVerb} with warning` });
        } else {
          lock(false);
          ctrl?.fail({ reason: result.localError ? result.said : `Not done: ${result.said}` });
        }
        return;
      }
      if (action === 'ask-push') {
        lock(false);
        ctrl?.ok({ doneText: doneVerb, detail: result.said || undefined, forceToast: true });
        window.DASH_APP.needActions.sentPush(x.repo, args[0]);
        ctx.redraw();
      } else {
        lock(true, btn);
        ctrl?.ok({
          doneText: doneVerb,
          detail: option ? sentNote(Number(option) - 1) : undefined,
          keepDisabled: true,
        });
      }
    };
    return { submit };
  }
  function triageControls(x, kind, ctx, sent, box) {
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
    const { submit } = submission(x, ctx, sent, box);
    const customKey = `needs:triage:${x.repo}:${x.card || x.issue || x.id}:custom`;
    run.dataset.focus = `needs-triage:${x.repo}:${x.card || x.issue || x.id}:custom`;
    // decisionRow connects the same bar to the decision's draft and /answer.
    if (kind !== 'decisions') run.addEventListener('click', () => {
      const text = field.value.trim();
      if (!text) { ctx.focusInto(field); return; }
      if (kind === 'blocked') submit('comment-retry', [String(x.issue), text], undefined, run, customKey);
      else if (/^\d+$/.test(text)) submit('decide', optionArgs(x, text), text, run, customKey);
      else submit('decide', [x.card, text], undefined, run, customKey);
    });
    return { toggle, wrap, show, submit, syncCustom: () => af()?.apply(run, customKey) };
  }
  function appendProvenance(ctx, target, r, repoUrl = null) {
    const prov = window.CT_SHELL.rulingProvenance(r);
    if (!prov) return;
    const { h } = ctx;
    const meta = h('span', 'ruling-provenance');
    if (prov.label) meta.append(ctx.text.fill(h('span', 'row-meta'), prov.label, repoUrl, new Set(), 'why'), ' ');
    const badge = ctx.chip(prov.badge, 'info');
    badge.classList.add('ruling-via');
    meta.append(badge);
    target.append(' ', meta);
  }
  function triageRow(x, kind, ctx, sent, open = false) {
    if (!x.triage) return null;
    const { h } = ctx, { diag, ruling } = x.triage;
    const box = h('div', 'triage'), form = h('div', 'answer');
    const fill = (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why');
    if (diag) box.append(fill(h('div', 'diag-strip why-block'), diag));
    if (ruling) {
      const citation = [ruling.utc, ruling.question, ruling.answer].filter(Boolean).join(' · ');
      if (citation) {
        const p = fill(h('p', 'hint precedent'), `Precedent: ${citation}`);
        appendProvenance(ctx, p, ruling, x.repoUrl || null);
        box.append(p);
      }
    }
    const { toggle, wrap, show, submit, syncCustom } = triageControls(x, kind, ctx, sent, box);
    show(open);
    choices(x, kind).forEach((choice, i) => {
      const { action, label } = choice;
      const args = controlArgs(x, choice);
      if (!args) return;
      const b = h('button', `btn btn-option ${i ? 'alt-btn' : 'rec-btn btn-ok'}`);
      b.type = 'button';
      // renew keeps the old click handler when the label stays the same.
      b.dataset.act = JSON.stringify([x.repo, action, args]);
      b.dataset.focus = `needs-triage:${x.repo}:${x.card || x.issue || x.id}:${action}:${JSON.stringify(args)}`;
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
        submit(action, args, b.dataset.option, b);
      });
      if (action === 'decide') b.dataset.option = args[1];
      form.append(b);
      af()?.apply(b, `needs:triage:${x.repo}:${x.card || x.issue || x.id}:${action}:${JSON.stringify(args)}`);
    });
    if (!form.querySelector('.rec-btn')) return null;
    box.append(form);
    if (kind !== 'blocked' || x.issue > 0) {
      form.append(toggle);
      box.append(wrap);
      if (kind !== 'decisions') syncCustom();
    }
    standingControls(x, ctx, sent, form, fill);
    box.append(triageDetails(x, kind, ctx, fill));
    return box;
  }
  function pushWaitChip(x, ctx) {
    const n = x.unpushed?.length;
    return n ? ctx.chip(n === 1 ? '1 landing waits' : n + ' landings wait', 'warn') : null;
  }
  // ask: what a second click does, for an action that takes two. A redraw with another ask takes the first click back
  // (data-arm: morph(), parts/app-parts.js), so the second click does only what the button says.
  function actionButton(ctx, x, form, submit) {
    return (label, action, args, cls, ask) => {
      const b = ctx.h('button', 'btn ' + cls, label), go = () => submit(action, args, undefined, b);
      b.type = 'button';
      b.dataset.act = JSON.stringify([x.repo, action, args]);
      b.dataset.focus = `needs-triage:${x.repo}:${x.card || x.issue || x.id}:${action}:${JSON.stringify(args)}`;
      if (ask) { b.dataset.arm = [...args, ask].join(' '); ctx.twice(b, 'final', `Click again: ${ask}`, go); } else b.addEventListener('click', go);
      form.append(b);
      af()?.apply(b, `needs:triage:${x.repo}:${x.card || x.issue || x.id}:${action}:${JSON.stringify(args)}`);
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
      for (const [id, name, key, args, ask] of window.DASH_APP.needActions.pushActions(x)) {
        const fresh = id === 'retry-fresh';
        const control = button(name, fresh ? 'retry' : id, fresh ? [...args, '--fresh'] : args, recommended && id === 'retry' ? 'rec-btn btn-ok' : 'alt-btn', ask);
        control.dataset.key = key;
        control.setAttribute('aria-keyshortcuts', key);
      }
      return;
    }
    button(n ? `Push now · Pushes ${n} ${commits}` : 'Push now', 'push-now', [], recommended ? 'rec-btn btn-ok' : 'alt-btn');
    const anyway = window.DASH_APP.needActions.pushActions(x).find(([a]) => a === 'push-anyway');
    if (anyway) button(anyway[1], anyway[0], anyway[3], 'alt-btn', anyway[4]);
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
    for (const kind of ['ops-item', 'fm-item']) li.classList.toggle(kind, fresh.classList.contains(kind));
    if (fresh.tabIndex === 0) li.tabIndex = 0;
    else if (li.getAttribute('tabindex') === '0') li.removeAttribute('tabindex');
  }
  // Keep a pending row's Undo bar (in a blocked card's fold More, parts/needs-foreman.js) and disable any triage controls drawn during a redraw or group move.
  function renewRow(li, fresh, ctx, keepPending) {
    const bar = ':scope > .answer, :scope > .fm-more > .answer';
    const answer = keepPending && (li.classList.contains('is-pending') || li.classList.contains('is-sending')) ? li.querySelector(bar) : null;
    ctx.renew(li, fresh);
    syncRowAttrs(li, fresh);
    if (!answer) return;
    const now = li.querySelector(bar);
    if (now && now !== answer) now.replaceWith(answer);
    else if (!now) li.insertBefore(answer, li.querySelector(':scope > .row-meta'));
    li.querySelectorAll('.triage').forEach((el) => el.querySelectorAll(actionControls).forEach((x) => { x.disabled = true; }));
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
    if (x.push) {
      const form = h('div', 'act-row'), { submit } = submission(x, ctx, sent, box);
      const warn = pushActionButtons(x, actionButton(ctx, x, form, submit), false, ctx);
      if (warn) form.append(warn);
      box.append(form);
      return box;
    }
    // Work already on main: Shut card, as opsRow() has it. Only --done records a split part as landed, and starts the parts that wait on it.
    if (x.onMain === true) {
      const form = h('div', 'act-row'), { submit } = submission(x, ctx, sent, box);
      shutCardButton(x, actionButton(ctx, x, form, submit), 'alt-btn');
      box.append(form);
      return box;
    }
    if (!(x.issue > 0)) return null;
    const form = h('div', 'answer');
    const { toggle, wrap, show, syncCustom } = triageControls(x, 'blocked', ctx, sent, box);
    show(false);
    form.append(toggle);
    box.append(form, wrap);
    syncCustom();
    if (x.triage) standingControls(x, ctx, sent, form, (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why-said'));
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
  function wholeDismissControls(x, ctx, sent, li, head, form) {
    head.append(ctx.chip('REVIEW FAILED', 'bad'), ctx.issueLink(x));
    const fbKey = `needs:whole-dismiss:${x.repo}:${x.issue}:${x.since || ''}`;
    const off = ctx.h('button', 'btn alt-btn', 'Dismiss');
    off.type = 'button';
    off.dataset.act = JSON.stringify([x.repo, 'whole-dismiss', [String(x.issue)]]);
    off.dataset.focus = fbKey;
    off.addEventListener('click', async () => {
      const ctrl = af()?.start({ key: fbKey, focus: fbKey, btn: off, repo: x.repo, page: 'Needs you', running: 'Dismissing', done: 'Dismissed', onShow: openNeeds });
      const g = li.closest('[data-group]');
      li.hidden = true;
      if (g && Array.from(g.querySelectorAll('.rows > li')).every((el) => el.hidden)) g.hidden = true;
      const r = await sent(ctx, { repo: x.repo, action: 'whole-dismiss', args: [String(x.issue)] }, x);
      if (r.ok) {
        ctrl?.ok({ doneText: 'Dismissed', forceToast: true });
        return;
      }
      li.hidden = false;
      if (g) g.hidden = false;
      ctrl?.fail({ reason: r.taken ? r.said : (r.localError || `Not dismissed: ${r.said}`), taken: r.taken });
    });
    form.append(off);
    af()?.apply(off, fbKey);
  }
  function opsRow(x, ctx, sent, kind) {
    const { h } = ctx, { push, issue, dependency, triage } = x;
    const fill = (el, s) => ctx.text.fill(el, s, x.repoUrl || null, new Set(), 'why-said');
    const li = h('li', 'row ops-item'), head = h('div', 'item-title');
    const box = h('div', 'triage'), form = h('div', 'act-row'), { submit } = submission(x, ctx, sent, box);
    const button = actionButton(ctx, x, form, submit);
    if (kind === 'whole') {
      wholeDismissControls(x, ctx, sent, li, head, form);
    } else if (kind === 'stopped' || kind === 'nightly') {
      const stopped = kind === 'stopped';
      head.append(ctx.chip(stopped ? 'STOPPED' : 'NIGHTLY OFF', stopped ? 'bad' : 'warn'), fill(h('span'), x.title || ''));
      if (stopped) button('Resume loop', 'resume', [], 'rec-btn btn-ok');
      else button('Enable nightly', 'rules', ['nightly=on'], 'rec-btn btn-ok');
    } else if (kind === 'pushRuns') {
      head.append(ctx.chip('Push', 'info'), fill(h('span'), x.title));
      button('Push anyway', 'push-anyway', [x.at], 'alt-btn', x.ask);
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
    box.append(form);
    li.append(head, opsDiagnostic(x, ctx, fill, kind), box);
    return li;
  }
  function standingControls(x, ctx, sent, form, fill) {
    const { h } = ctx, { alwaysRule } = x.triage;
    if (typeof alwaysRule?.kind === 'string' && alwaysRule.kind) {
      const fbKey = `needs:standing:${x.repo}:${x.card || x.issue || x.id}:${alwaysRule.kind}`;
      const save = fill(h('button', 'btn save-rule'), 'Always do this');
      const args = [alwaysRule.kind, 'on'];
      save.type = 'button';
      save.title = alwaysRule.label || alwaysRule.kind;
      save.dataset.act = JSON.stringify([x.repo, 'standing', args]);
      save.dataset.focus = fbKey;
      save.addEventListener('click', async () => {
        save.dispatchEvent(new window.CustomEvent('open-drawer', { bubbles: true }));
        const ctrl = af()?.start({ key: fbKey, focus: fbKey, btn: save, repo: x.repo, page: 'Needs you', running: 'Saving', done: 'Saved', onShow: openNeeds });
        // Saving a rule leaves the card available for its own action.
        const result = await sent(ctx, { repo: x.repo, action: 'standing', args });
        if (result.ok) ctrl?.ok({ doneText: 'Saved', keepDisabled: true });
        else ctrl?.fail({ reason: result.taken || result.localError ? result.said : `Not done: ${result.said}`, taken: result.taken });
      });
      form.append(save);
      af()?.apply(save, fbKey);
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
    const form = h('div', 'answer');
    const buttons = x.options.map((o, i) => {
      const b = ctx.text.fill(h('button', 'btn btn-option'), o, null, new Set(), 'why');
      b.type = 'button'; b.dataset.option = String(i + 1);
      b.dataset.focus = `needs-ask:${x.repo}:${x.card}:${i + 1}`;
      b.setAttribute('aria-label', `Option ${i + 1}: ${o}`);
      return b;
    });
    const lock = (on, skip = null) => { buttons.forEach((b) => { if (b !== skip) b.disabled = on; }); };
    buttons.forEach((b, i) => b.addEventListener('click', () => {
      if (b.disabled) return;
      const fbKey = `needs:ask:${x.repo}:${x.card}:${i + 1}`;
      if (af()?.isRunning(fbKey)) return;
      buttons.forEach((other, j) => {
        if (j === i) return;
        const otherKey = `needs:ask:${x.repo}:${x.card}:${j + 1}`;
        if (!af()?.isRunning(otherKey)) af()?.clear(otherKey);
      });
      const ctrl = af()?.start({ key: fbKey, focus: b.dataset.focus, btn: b, repo: x.repo, page: 'Needs you', running: 'Sending', done: 'Sent', onShow: openNeeds });
      lock(true, b);
      // The time the shown question was asked goes with its option: the host refuses it when the card asks another
      // question now, or waits on none (answered, shut or blocked), so a stale button never answers what it does not show.
      sent(ctx, { action: 'decide', args: optionArgs(x, i + 1), repo: x.repo })
        .then((r) => {
          if (!r.ok) {
            if (r.taken) {
              li.classList.add('is-pending');
              ctrl?.fail({ reason: r.said, taken: true, takenTitle: 'Sent with warning' });
            } else {
              lock(false);
              ctrl?.fail({ reason: r.localError ? r.said : `Not done: ${r.said}` });
            }
            return;
          }
          li.classList.add('is-pending');
          ctrl?.ok({ doneText: 'Sent', detail: sentNote(i), forceToast: true, keepDisabled: true });
        });
    }));
    form.append(...buttons);
    buttons.forEach((b, i) => af()?.apply(b, `needs:ask:${x.repo}:${x.card}:${i + 1}`));
    li.append(head, meta, ask, form);
    return li;
  }
  // What the row says once the host took option i (from 0): the answer is written, but the card can still block, as
  // its dollar limits block it once the session that asked has spent them (askowner(), lib/decision.sh).
  function sentNote(i) {
    return `Sent option ${i + 1}. The card goes on with it, unless its dollar limit is spent: then it blocks. The Board shows which in about a minute.`;
  }
  const BATCH_WORDS = { done: 'done', notDone: 'failed', notSent: 'not sent', skipped: 'skipped',
    activeChip: 'Running', doneChip: 'Done', badChip: 'Failed', waitChip: 'Waiting',
    notSentChip: 'Not sent', skipChip: 'Skipped', noRefLink: true };
  const BATCH_KEY = 'needs:run-safe', BATCH_FOCUS = 'needs-run-safe';
  // Keep successful controls out of the next batch while the snapshot still lists their cards.
  function drawBatch(el, ctx, controls, controlSaid) {
    const af = window.ACT_FEEDBACK;
    let bar = el.querySelector('.batch-bar');
    const bodyLabel = (body) => [body.action, ...(Array.isArray(body.args) ? body.args : [])].filter(Boolean).join(' ');
    const paint = () => {
      if (!bar) return;
      for (const key of bar.sent) if (!bar.controls.has(key)) bar.sent.delete(key);
      const st = af?.stateOf(BATCH_KEY);
      const hasVisibleFailure = (st?.items || []).some((k) => st.itemStates.get(k)?.state === 'not-filed' && bar.controls.has(k));
      const hasRetryable = (st?.retryKeys || []).some((k) => bar.controls.has(k) && !bar.sent.has(k));
      if (st?.phase === 'bad' && !hasRetryable && !hasVisibleFailure) {
        af.clear(BATCH_KEY);
      }
      const cur = af?.stateOf(BATCH_KEY);
      const run = bar.querySelector('#btn-run-safe');
      const list = bar.querySelector('.batch-items');
      const remaining = bar.controls.size - bar.sent.size;
      if (cur) {
        const retryable = (cur.retryKeys || []).filter((k) => bar.controls.has(k) && !bar.sent.has(k));
        run.dataset.focus = BATCH_FOCUS;
        run.disabled = cur.phase === 'bad' ? retryable.length === 0 : true;
        delete run.dataset.afOwn;
        af.apply(run, BATCH_KEY);
        if (cur.phase === 'bad' && !retryable.length) {
          delete run.dataset.afRetry;
          run.dataset.afOwn = '1';
          run.disabled = remaining === 0 || bar.running;
          run.textContent = `Run ${remaining} Safe Recommended`;
          run.onclick = remaining > 0 ? () => runBatch(null) : null;
        }
      } else {
        delete run.dataset.afOwn;
        run.textContent = `Run ${remaining} Safe Recommended`;
        run.disabled = remaining === 0 || bar.running;
        run.onclick = () => runBatch(null);
      }
      if (list) {
        const showList = Boolean(cur && cur.items.length && (cur.phase === 'run' || cur.phase === 'bad'));
        list.hidden = !showList;
        if (showList) {
          list.replaceChildren();
          for (const k of cur.items) {
            const body = bar.lastBodies.get(k) || bar.controls.get(k);
            if (!body) continue;
            const li = ctx.h('li', 'af-card');
            li.dataset.item = k;
            const lab = ctx.h('span', 'batch-item-label');
            if (body.repo) lab.append(ctx.tag(body.repo), ' ');
            lab.append(ctx.text.fill(ctx.h('span'), bodyLabel(body), null, new Set(), 'notes'));
            li.append(lab);
            const slot = af.rowState(li, BATCH_KEY, k, null, null, false);
            if (slot) li.append(slot);
            list.append(li);
          }
        }
      }
      bar.hidden = remaining === 0 && !cur?.phase?.match(/^(run|bad)$/);
    };
    const runBatch = async (retryKeys) => {
      if (bar.running || af?.isRunning(BATCH_KEY)) return;
      const filter = retryKeys ? new Set(retryKeys.map(String)) : null;
      const runList = Array.from(bar.controls.entries())
        .filter(([k]) => !bar.sent.has(k) && (!filter || filter.has(k)));
      if (!runList.length) { paint(); return; }
      for (const [k, body] of runList) bar.lastBodies.set(k, body);
      const keys = runList.map(([k]) => k);
      const ctrl = af?.start({
        key: BATCH_KEY, focus: BATCH_FOCUS, btn: retryKeys ? null : bar.querySelector('#btn-run-safe'),
        repo: '', page: 'Needs you', dest: '', sub: '',
        running: 'Running', done: (n) => `${n} ${n === 1 ? 'action' : 'actions'} done`,
        itemNoun: ['action', 'actions'], itemWords: BATCH_WORDS,
        items: keys, hasRows: true, customOutcomes: true, retry: Boolean(retryKeys),
        onDraw: () => { if (bar.isConnected) paint(); },
        onRetry: (ks) => runBatch(ks),
      }) || null;
      const outcomes = new Map(keys.map((k) => [k, { state: 'waiting' }]));
      const failedKeys = [];
      let answered = 0, doneCount = 0, failedCount = 0, skippedCount = 0;
      bar.running = true;
      ctrl?.progress({ completed: 0, outcomes });
      paint();
      for (const [key, body] of runList) {
        if (!bar.isConnected) break;
        if (bar.sent.has(key)) {
          outcomes.set(key, { state: 'skipped', reason: 'Already sent' });
          skippedCount += 1;
          answered += 1;
          ctrl?.progress({ completed: answered, outcomes });
          paint();
          continue;
        }
        if (!bar.controls.has(key)) {
          outcomes.set(key, { state: 'skipped', reason: 'No longer in Needs you' });
          skippedCount += 1;
          answered += 1;
          ctrl?.progress({ completed: answered, outcomes });
          paint();
          continue;
        }
        outcomes.set(key, { state: 'filing' });
        ctrl?.progress({ completed: answered, outcomes });
        paint();
        const result = await bar.send(key, body);
        if (result.ok) {
          outcomes.set(key, { state: 'filed' });
          doneCount += 1;
        } else {
          outcomes.set(key, { state: 'not-filed', reason: result.localError || result.said || 'Refused' });
          failedCount += 1;
          // A taken reply (such as 5xx "ruling NOT logged") must never be retried or sent twice.
          if (!result.taken) failedKeys.push(key);
        }
        answered += 1;
        ctrl?.progress({ completed: answered, outcomes });
        if (bar.isConnected) paint();
      }
      bar.running = false;
      if (failedCount) {
        const firstReason = Array.from(outcomes.values()).find((v) => v.state === 'not-filed')?.reason || '';
        const sum = af?.rules?.summaryText(doneCount, failedCount, 0, skippedCount, BATCH_WORDS) || '';
        const reason = failedCount === 1 && firstReason ? firstReason : (firstReason ? `${sum}: ${firstReason}` : sum);
        ctrl?.fail({
          outcomes,
          retryKeys: failedKeys,
          summary: sum,
          reason,
        });
      } else {
        ctrl?.ok({
          count: doneCount,
          doneText: !doneCount && skippedCount ? 'Nothing done' : undefined,
          note: skippedCount ? `${skippedCount} skipped` : '',
        });
      }
      if (bar.isConnected) paint();
    };
    if (!bar) {
      bar = ctx.h('div', 'batch-bar');
      bar.sent = new Set();
      bar.running = false;
      bar.lastBodies = new Map();
      // Reserve the recommendation before either the row or the batch can send it twice.
      bar.send = async (key, body) => {
        bar.sent.add(key);
        paint();
        const result = await controlSaid(ctx, body);
        if (!result.taken) bar.sent.delete(key);
        if (bar.isConnected) paint();
        return result;
      };
      const run = ctx.h('button', 'btn btn-sm');
      run.type = 'button';
      run.id = 'btn-run-safe';
      run.dataset.focus = BATCH_FOCUS;
      const list = ctx.h('ul', 'af-list batch-items');
      list.hidden = true;
      bar.append(run, list);
      el.prepend(bar);
    }
    bar.controls = controls;
    paint();
    return bar;
  }
  window.DASH_APP.part('needs-ask', () => ({ askRow, sentNote, choices, triageRow, customRow, opsRow, pushFailureRows, pushWaitChip, collectCardMoves, syncRowAttrs, renewRow, actionControls, drawBatch, appendProvenance }));
})();
