// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  // Keep the same control through panel refreshes, including while the request is in flight.
  const controls = new Map();
  const af = () => window.ACT_FEEDBACK;
  const openAutopilot = () => {
    const dock = document.getElementById('action-dock');
    if (dock?.hidden) window.CT_OVERLAYS?.showDock?.(true);
    const drawer = document.getElementById('needs-autopilot');
    if (!drawer || drawer.hidden) document.getElementById('btn-autopilot-drawer')?.click();
  };
  function undo(ctx, repo, r) {
    if (!repo || !window.CT_SHELL.canUndoAuto(r)) return [];
    const key = JSON.stringify([repo, r.id]);
    const fbKey = `autopilot:${repo}:undo:${r.id}`;
    if (controls.has(key)) return controls.get(key);
    const button = ctx.h('button', 'btn btn-sm', 'Undo');
    button.type = 'button';
    button.dataset.focus = fbKey;
    button.onclick = async () => {
      if (af()?.isRunning(fbKey)) return;
      controls.set(key, [button]);
      const ctrl = af()?.start({ key: fbKey, focus: fbKey, btn: button, repo, page: 'Autopilot', running: 'Undoing', done: 'Undone', onShow: openAutopilot });
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'undo-auto', args: [r.id], repo });
      if (result.ok) {
        ctrl?.ok({ doneText: 'Undone', keepDisabled: true });
      } else if (result.taken) {
        ctrl?.fail({ reason: result.said, taken: true, takenTitle: 'Undone with warning' });
      } else {
        controls.delete(key);
        ctrl?.fail({ reason: result.said });
      }
    };
    return [button];
  }
  function standing(ctx, repo, { kind, label, on }, save) {
    const key = JSON.stringify([repo, kind]);
    const fbKey = `autopilot:${repo}:standing:${kind}`;
    if (controls.has(key)) return controls.get(key);
    const box = ctx.h('input');
    box.type = 'checkbox';
    box.checked = on;
    box.disabled = !repo || !kind;
    box.dataset.focus = fbKey;
    box.setAttribute('aria-label', label);
    if (box.disabled) return [box];
    box.onchange = async () => {
      if (af()?.isRunning(fbKey)) return;
      controls.set(key, [box]);
      const ctrl = af()?.start({ key: fbKey, focus: fbKey, btn: box, kind: 'toggle', repo, page: 'Autopilot', running: 'Saving', done: 'Saved', onShow: openAutopilot });
      const args = [kind, box.checked ? 'on' : 'off'];
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'standing', args, repo });
      controls.delete(key);
      if (result.taken) save(args, result.at);
      else box.checked = !box.checked;
      if (result.ok) ctrl?.ok();
      else ctrl?.fail({ reason: result.said, taken: result.taken, takenTitle: 'Saved with warning' });
    };
    return [box];
  }
  const savedKeywords = new Map();
  function keywordChip(ctx, repo, term, save) {
    const fbKey = `autopilot:${repo}:reserved:remove:${term}`;
    const remove = ctx.h('button', 'chip chip-quiet');
    remove.type = 'button';
    remove.disabled = !repo;
    remove.dataset.focus = fbKey;
    remove.setAttribute('aria-label', 'Remove ' + term);
    remove.append(ctx.text.fill(ctx.h('span'), term, null, new Set(), 'why'), '×');
    remove.onclick = () => save('remove', term, remove, fbKey);
    return remove;
  }
  function keywords(ctx, repo, reserved, rules, draft) {
    const key = JSON.stringify([repo, 'reserved']);
    if (controls.has(key)) return controls.get(key);
    const { h } = ctx;
    const editor = h('div', 'keywords');
    const chips = h('div', 'row-main');
    const form = h('form', 'row-meta');
    const input = draft && draft.dataset.repo === repo ? draft : h('input');
    input.dataset.repo = repo;
    input.placeholder = 'Keyword or phrase';
    input.setAttribute('aria-label', input.placeholder);
    input.required = true;
    const addKey = `autopilot:${repo}:reserved:add`;
    const add = h('button', 'btn btn-sm', 'Add');
    add.type = 'submit';
    add.dataset.focus = addKey;
    form.append(input, add);
    editor.append(h('div', 'row-meta', 'Questions mentioning these topics always wait for you.'), chips, form);
    const saved = savedKeywords.get(repo);
    let terms = rules.showSaved(saved, reserved) ? saved.over : reserved;
    function draw() {
      chips.replaceChildren();
      if (!terms.length) chips.append(h('span', 'row-meta', 'No keywords yet. Add a topic below.'));
      for (const term of terms) {
        const chip = keywordChip(ctx, repo, term, save);
        chips.append(chip);
        af()?.apply(chip, chip.dataset.focus);
      }
      add.disabled = input.disabled = !repo;
      af()?.apply(add, addKey);
    }
    async function save(op, term, btn, fbKey) {
      controls.set(key, editor);
      const [running, doneVerb] = af()?.verbs(op) || ['Working', 'Done'];
      const ctrl = af()?.start({ key: fbKey, focus: fbKey, btn, repo, page: 'Autopilot', running, done: doneVerb, onShow: openAutopilot });
      for (const el of editor.querySelectorAll('button, input')) if (el !== btn) el.disabled = true;
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'reserved', args: [op, term], repo });
      controls.delete(key);
      if (result.taken) {
        terms = window.CT_SHELL.keywordsAfter(terms, op, term);
        if (op === 'add') input.value = '';
        savedKeywords.set(repo, { repo, for: reserved, at: result.at, over: terms });
      }
      draw();
      if (result.ok) ctrl?.ok({ doneText: doneVerb, forceToast: op === 'remove' });
      else ctrl?.fail({ reason: result.said, taken: result.taken, takenTitle: `${doneVerb} with warning` });
    }
    form.onsubmit = e => {
      e.preventDefault();
      if (!add.disabled) save('add', input.value, add, addKey);
    };
    draw();
    return editor;
  }
  function targetOf(ctx) {
    const rawBoard = window.DASH_APP.partData('board');
    const board = rawBoard ? ctx.project(rawBoard) : rawBoard;
    const want = ctx.only(), stale = Boolean(want && board?.repo !== want);
    const repo = stale ? null : board?.repo;
    const needs = ctx.unfiltered();
    return {
      repo,
      board: stale ? null : board,
      data: window.CT_SHELL.autopilotOf(needs, stale ? want : repo),
    };
  }
  window.DASH_APP.part('needs-autopilot', ({ ctx }) => {
    const drawer = document.getElementById('needs-autopilot');
    const { h } = ctx;
    let { repo, board, data } = targetOf(ctx);
    const rules = window.DASH_APP.use('drawer-standing', { ctx, board, standing: data?.standing });
    if (Array.isArray(data?.standing)) data = { ...data, standing: rules.standing };
    // Landed today carries the build machine's day, which can differ from the browser's.
    const log = window.CT_SHELL.autopilotLog(data, window.DASH_APP.partData('landed')?.day, rules.kinds);
    const body = drawer.querySelector('.sheet-body');
    const draft = body.querySelector('.keywords input');
    const typing = draft === document.activeElement;
    body.replaceChildren();
    function section(title, ...content) {
      const el = h('section', 'dsec');
      el.append(h('h3', null, title), ...content);
      body.append(el);
      return (text, ...end) => {
        const row = h('div', 'drow');
        row.append(ctx.text.fill(h('span'), text, null, new Set(), 'why'), ...end);
        el.append(row);
        return row.firstChild;
      };
    }
    const { appendProvenance } = window.DASH_APP.use('needs-ask', {});
    const handled = section(`Handled Today Without Asking (${log.count})`,
      ...(log.count === 0 && !log.today.length ? [h('p', 'row-meta', 'Nothing handled autonomously today.')] : []));
    for (const r of log.today) {
      const at = ctx.parse(r.utc) ?? ctx.parse(r.time);
      const text = handled(r.answer, ...undo(ctx, repo, r));
      appendProvenance(ctx, text, r);
      if (at !== null) text.append(' ', h('time', 'row-meta', ctx.stamp(at)));
    }
    const rule = section('Standing-Yes Rules');
    for (const r of log.standing) {
      const text = rule(r.description, ...standing(ctx, repo, r, rules.save));
      text.prepend(h('strong', null, r.label), h('br'));
    }
    section('Always Ask Me Keywords', keywords(ctx, repo, log.reserved, rules, draft));
    if (typing && draft.isConnected) ctx.focusQuiet(draft);
    const recent = section('Recent Rulings Memory (rulings.jsonl)');
    for (const r of log.recent) {
      const text = recent([r.question, r.answer].filter(Boolean).join(' · '));
      appendProvenance(ctx, text, r);
    }
    af()?.sync(body);
  });
})();
