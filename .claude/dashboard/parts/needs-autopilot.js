// SPDX-License-Identifier: Apache-2.0
(() => {
  'use strict';
  // Keep the same control through panel refreshes, including while the request is in flight.
  const controls = new Map();
  function undo(ctx, repo, r) {
    if (!repo || !window.CT_SHELL.canUndoAuto(r)) return [];
    const key = JSON.stringify([repo, r.id]);
    if (controls.has(key)) return controls.get(key);
    const button = ctx.h('button', 'btn btn-sm', 'Undo');
    button.type = 'button';
    const error = ctx.h('span', 'bad');
    error.setAttribute('role', 'alert');
    button.onclick = async () => {
      error.remove();
      button.disabled = true;
      controls.set(key, [button]);
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'undo-auto', args: [r.id], repo });
      if (result.ok) button.textContent = 'Undone';
      else {
        error.replaceChildren();
        button.before(ctx.text.fill(error, result.said, null, new Set(), 'why'));
        if (result.taken) controls.set(key, [error, button]);
        else {
          controls.delete(key);
          button.disabled = false;
        }
      }
    };
    return [button];
  }
  function standing(ctx, repo, { kind, label, on }, save) {
    const key = JSON.stringify([repo, kind]);
    if (controls.has(key)) return controls.get(key);
    const box = ctx.h('input');
    box.type = 'checkbox';
    box.checked = on;
    box.disabled = !repo || !kind;
    box.setAttribute('aria-label', label);
    if (box.disabled) return [box];
    const error = ctx.h('span', 'bad');
    error.setAttribute('role', 'alert');
    box.onchange = async () => {
      error.remove();
      box.disabled = true;
      controls.set(key, [box]);
      const args = [kind, box.checked ? 'on' : 'off'];
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'standing', args, repo });
      controls.delete(key);
      box.disabled = false;
      if (result.taken) save(args, result.at);
      else box.checked = !box.checked;
      if (!result.ok) {
        error.replaceChildren();
        box.before(ctx.text.fill(error, result.said, null, new Set(), 'why'));
      }
    };
    return [box];
  }
  const savedKeywords = new Map();
  function keywordChip(ctx, repo, term, save) {
    const remove = ctx.h('button', 'chip chip-quiet');
    remove.type = 'button';
    remove.disabled = !repo;
    remove.setAttribute('aria-label', 'Remove ' + term);
    remove.append(ctx.text.fill(ctx.h('span'), term, null, new Set(), 'why'), '×');
    remove.onclick = () => save('remove', term);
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
    const add = h('button', 'btn btn-sm', 'Add');
    add.type = 'submit';
    const error = h('span', 'bad');
    error.setAttribute('role', 'alert');
    form.append(input, add);
    editor.append(h('div', 'row-meta', 'Questions mentioning these topics always wait for you.'), chips, form, error);
    const saved = savedKeywords.get(repo);
    let terms = rules.showSaved(saved, reserved) ? saved.over : reserved;
    function draw() {
      chips.replaceChildren();
      if (!terms.length) chips.append(h('span', 'row-meta', 'No keywords yet. Add a topic below.'));
      for (const term of terms) chips.append(keywordChip(ctx, repo, term, save));
      add.disabled = input.disabled = !repo;
    }
    async function save(op, term) {
      controls.set(key, editor);
      error.replaceChildren();
      for (const el of editor.querySelectorAll('button, input')) el.disabled = true;
      const result = await window.DASH_APP.controlSaid(ctx, { action: 'reserved', args: [op, term], repo });
      controls.delete(key);
      if (result.taken) {
        terms = window.CT_SHELL.keywordsAfter(terms, op, term);
        if (op === 'add') input.value = '';
        savedKeywords.set(repo, { repo, for: reserved, at: result.at, over: terms });
      }
      draw();
      if (!result.ok) ctx.text.fill(error, result.said, null, new Set(), 'why');
    }
    form.onsubmit = e => {
      e.preventDefault();
      if (!add.disabled) save('add', input.value);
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
    const handled = section(`Handled Today Without Asking (${log.count})`,
      ...(log.count === 0 && !log.today.length ? [h('p', 'row-meta', 'Nothing handled autonomously today.')] : []));
    for (const r of log.today) {
      const at = ctx.parse(r.utc) ?? ctx.parse(r.time);
      const text = handled(r.answer, ...undo(ctx, repo, r));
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
    for (const r of log.recent) recent([r.question, r.answer].filter(Boolean).join(' · '));
  });
})();
