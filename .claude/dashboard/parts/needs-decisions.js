// SPDX-License-Identifier: Apache-2.0
// Visible-change approval (yesActions) and open decision answering (decisionRow) for Needs you (panels/needs.js).
// Uses ACT_FEEDBACK for progress, refusals, lost answers, and host-fact toast messages so progress appears once.
(() => {
  'use strict';
  const af = () => window.ACT_FEEDBACK;
  const openNeeds = () => window.CT_OVERLAYS?.showDock?.(true, 'all');
  const setNote = (note, text) => {
    note.textContent = text || '';
    note.hidden = !text;
  };
  function filesOf(h, c) {
    const f = c.files && typeof c.files === 'object' ? c.files : {};
    const paths = Array.isArray(f.paths) ? f.paths.filter((p) => typeof p === 'string') : null;
    const count = typeof f.count === 'number' && Number.isFinite(f.count) ? f.count : paths ? paths.length : null;
    const box = h('div', 'yes-files');
    if (count === null) { box.append(h('p', 'row-meta', 'Files changed: not recorded')); return box; }
    const label = `${count} file${count === 1 ? '' : 's'} changed`;
    if (!paths || !paths.length) { box.append(h('p', 'row-meta', label)); return box; }
    const det = h('details', 'yes-paths'), list = h('ul', 'paths');
    det.append(h('summary', null, `${label}: show the list`));
    list.append(...paths.map((p) => h('li', null, p)));
    if (count > paths.length) list.append(h('li', 'row-meta', `and ${count - paths.length} more`));
    det.append(list);
    box.append(det);
    return box;
  }
  function yesActions(ctx, controlSaid, c, before = false) {
    const { h } = ctx;
    const box = h('div', 'yes'), note = h('p', 'answer-note');
    note.setAttribute('aria-live', 'polite');
    note.hidden = true;
    const card = !before && !(c.issue > 0), t = card ? `card ${c.card}` : `#${c.issue}`;
    const condition = h('input', 'field'), why = h('input', 'field');
    condition.type = 'text'; condition.maxLength = 300; condition.placeholder = 'Condition';
    condition.setAttribute('aria-label', `Condition for the yes to ${t}`);
    why.type = 'text'; why.maxLength = 300; why.placeholder = 'Why not';
    why.setAttribute('aria-label', `Why not, for ${t}`);
    const entry = before ? `before:${c.repo}#${c.issue}` : `waiting:${c.card}`;
    [['condition', condition], ['why', why]].forEach(([k, f]) => {
      const was = ctx.kept('draft', `${entry}:${k}`);
      if (typeof was === 'string') f.value = was;
      f.addEventListener('input', () => ctx.keep('draft', `${entry}:${k}`, f.value));
    });
    const acts = {
      approve: { label: 'Approve', ask: `Click again to approve ${t}`, field: null },
      condition: { label: 'Approve with this condition', ask: `Click again to approve ${t} with this condition`, field: condition },
      decline: { label: 'Decline', ask: `Click again to decline ${t}`, field: why },
    };
    let armed = null, busy = false;
    const buttons = {};
    const draw = () => {
      for (const [k, a] of Object.entries(acts)) {
        const b = buttons[k];
        b.textContent = armed === k ? a.ask : a.label;
        b.setAttribute('aria-pressed', String(armed === k));
        b.toggleAttribute('data-armed', armed === k);
        b.disabled = busy;
      }
      condition.disabled = busy; why.disabled = busy;
    };
    const said = (k) => { const f = acts[k].field; return f ? f.value.replace(/\s+/g, ' ').trim() : ''; };
    const send = (k) => {
      const text = said(k);
      const action = k === 'decline' ? 'decline' : 'approve';
      const args = [card ? String(c.card) : String(c.issue)].concat(text ? [text] : []);
      const [running, done] = af()?.verbs(action, args) || ['Working', 'Done'];
      const fbKey = `needs:yes:${entry}:${k}`, focus = `needs-yes:${entry}:${k}`;
      if (af()?.isRunning(fbKey)) return;
      for (const other of Object.keys(acts)) {
        if (other === k) continue;
        const otherKey = `needs:yes:${entry}:${other}`;
        if (!af()?.isRunning(otherKey)) af()?.clear(otherKey);
      }
      busy = true; armed = null; draw(); setNote(note, '');
      const ctrl = af()?.start({ key: fbKey, focus, btn: buttons[k], repo: c.repo, page: 'Needs you', running, done, onShow: openNeeds });
      controlSaid(ctx, { action, args, repo: c.repo })
        .then((r) => {
          const li = box.closest('li');
          if (r.taken) { ctx.keep('draft', `${entry}:condition`, ''); ctx.keep('draft', `${entry}:why`, ''); }
          if (!r.ok) {
            if (r.taken) {
              if (li) li.classList.add('is-pending');
              ctrl?.fail({ reason: r.said, taken: true, takenTitle: `${done} with warning` });
            } else {
              if (li) li.classList.remove('is-pending');
              busy = false; draw();
              ctrl?.fail({ reason: r.localError || `Not done: ${r.said}` });
            }
            return;
          }
          if (li) li.classList.add('is-pending');
          box.querySelectorAll('.answer').forEach((a) => { a.hidden = true; });
          const wait = `${t} leaves Needs you in about a minute`;
          const detail = before
            ? (action === 'approve'
              ? `Approved${text ? ' with the condition' : ''}: ${wait}, and Conveyor builds it in its turn.`
              : `Declined${text ? ': your reason is on the issue' : ''}. ${wait}. It stays held, and Conveyor does not build it. To build it, queue it on the Board.`)
            : (action === 'approve'
              ? `Approved${text ? ' with the condition' : ''}: ${wait} and returns to the belt.`
              : card ? `Declined${text ? ': your reason is on the card' : ''}. ${wait}. It is shut, and nothing of it lands.`
                : `Declined${text ? ': your reason is on the issue' : ''}. ${wait}. It stays off the belt, and Conveyor keeps its patch. To build it, queue it on the Board.`);
          ctrl?.ok({ doneText: done, detail, forceToast: true, keepDisabled: true });
        });
    };
    const press = (k) => {
      if (busy) return;
      if (typeof c.repo !== 'string' || !c.repo) { setNote(note, `Not sent: the Board does not know which repository ${t} is in.`); return; }
      if (acts[k].field && !said(k)) {
        setNote(note, k === 'decline' ? 'Say why first.' : 'Type the condition first.');
        ctx.focusInto(acts[k].field);
        return;
      }
      if (armed !== k) {
        armed = k; draw();
        const then = before
          ? (k === 'decline' ? 'the reason goes on the issue, and the issue stays held' : 'the approval goes on the issue, and Conveyor builds the issue in its turn')
          : card ? (k === 'decline' ? 'the reason goes on the card and the card is shut' : 'the approval goes on the card and the card resumes from its kept patch')
            : (k === 'decline' ? 'the reason goes on the issue and the card stays held' : 'the approval goes on the issue and the card resumes from its kept patch');
        setNote(note, `${acts[k].ask}: ${then}.`);
        return;
      }
      send(k);
    };
    for (const k of Object.keys(acts)) {
      const b = h('button', k === 'approve' ? 'btn btn-primary' : 'btn');
      b.type = 'button';
      b.dataset.act = k;
      b.dataset.focus = `needs-yes:${entry}:${k}`;
      b.addEventListener('click', () => press(k));
      buttons[k] = b;
    }
    condition.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); press('condition'); } });
    why.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); press('decline'); } });
    condition.addEventListener('input', () => { if (armed === 'condition') { armed = null; draw(); } });
    why.addEventListener('input', () => { if (armed === 'decline') { armed = null; draw(); } });
    draw();
    const one = h('div', 'answer'), two = h('div', 'answer'), three = h('div', 'answer');
    one.append(buttons.approve);
    two.append(condition, buttons.condition);
    three.append(why, buttons.decline);
    if (!before) box.append(filesOf(h, c));
    box.append(one, two, three, note);
    for (const k of Object.keys(acts)) af()?.apply(buttons[k], `needs:yes:${entry}:${k}`);
    return box;
  }
  // What a reply of POST /answer, read by saidOf, means for the row. A 2xx can still say that a picker stayed open
  // (_answer_picker() in dashboard_server_answer.py): the answer is recorded, and the owner must see why.
  function answerResult({ ok, status, said, taken }) {
    const pickerOpen = ok && said.includes("; a session's picker could not be answered: ");
    if (ok && !pickerOpen) return { ok: true, taken: true, msg: 'Answered: it leaves Needs you in about a minute.' };
    return { ok: false, taken, msg: pickerOpen || status >= 500 ? said : `Not recorded: ${said}` };
  }
  function decisionRow(ctx, askPart, saidOf, sendChoice, x) {
    const { h } = ctx;
    const draftOf = (d) => `${d.repo}:${d.id}@${d.askedAt}`;
    const draft = draftOf(x);
    const keyOf = (slot) => `needs:decision:${draft}:${slot}`;
    const send = (btn, text, controls, note, slot) => {
      if (controls.some((b) => b.disabled)) return;
      if (!text) { if (note) setNote(note, 'Type an answer first, or pick one.'); return; }
      if (note) setNote(note, '');
      const lock = (on) => { controls.forEach((b) => { b.disabled = on; }); };
      const fbKey = keyOf(slot), focus = btn.dataset.focus || fbKey;
      btn.dataset.focus = focus;
      controls.forEach((b) => {
        if (b !== btn && b.dataset?.afKey && !af()?.isRunning(b.dataset.afKey)) af()?.clear(b.dataset.afKey);
      });
      lock(true);
      const ctrl = af()?.start({ key: fbKey, focus, btn, repo: x.repo, page: 'Needs you', running: 'Answering', done: 'Answered', onShow: openNeeds });
      ctx.post('answer', { id: x.id, answer: text, askedAt: x.askedAt, repo: x.repo })
        .then((r) => saidOf(r).then(({ ok, status, said, taken }) => {
          if (taken) ctx.keep('draft', draft, '');
          return answerResult({ ok, status, said, taken });
        }), () => ({ ok: false, taken: false, msg: `Not recorded: ${window.DASH_APP.NO_ANSWER}.` }))
        .then(({ ok, taken, msg }) => {
          if (ok) {
            ctrl?.ok({ doneText: 'Answered', detail: msg, forceToast: true, keepDisabled: true });
            return;
          }
          if (taken) {
            ctrl?.fail({ reason: msg, taken: true, takenTitle: 'Answered with warning' });
            return;
          }
          lock(false);
          ctrl?.fail({ reason: msg });
        });
    };
    const li = h('li', 'row'), head = h('div', 'row-main');
    head.append(h('span', 'title', x.question), ctx.chip('Decision', 'info'));
    const meta = h('p', 'row-meta');
    if (x.repo) meta.append(ctx.tag(x.repo));
    meta.append(h('span', null, x.id), ctx.since(x.askedAt, ' ago'));
    li.append(head, meta);
    const was = ctx.kept('draft', draft);
    const answer = typeof was === 'string' ? was : '';
    const triage = askPart.triageRow(x, 'decisions', ctx, sendChoice, !!answer);
    const form = triage?.querySelector('.answer') || h('div', 'answer');
    const note = triage?.querySelector('.answer-note') || h('p', 'answer-note');
    note.setAttribute('aria-live', 'polite');
    note.hidden = true;
    const field = triage?.querySelector('.field') || h('input', 'field');
    const typed = triage?.querySelector('.btn-primary') || h('button', 'btn btn-primary', 'Answer');
    const controls = triage ? [...triage.querySelectorAll(askPart.actionControls)] : [field, typed];
    if (!triage) {
      field.type = 'text'; field.maxLength = 500; field.placeholder = x.proposedDefault || 'Your answer';
    }
    field.setAttribute('aria-label', `Answer to ${x.id}`);
    field.value = answer;
    field.addEventListener('input', () => ctx.keep('draft', draft, field.value));
    let options = Array.isArray(x.options) ? x.options : [];
    if (!options.length && x.proposedDefault) options = [x.proposedDefault];
    if (triage && !['answer', 'review'].includes(x.triage.recommended.action)) options = [];
    const ends = (s) => (s ? [h('span', 'option-space', s.replace(/\s/g, '␣'))] : []), part = (o) => /^(\s*)([\s\S]*?)(\s*)$/.exec(o);
    options.forEach((o, i) => {
      const slot = `opt:${i}`;
      const b = h('button', 'btn btn-option'), mine = o === x.proposedDefault, [, lead, mid, tail] = part(o), said = h('span', 'option-said');
      said.append(...ends(lead)); ctx.text.fill(said, mid, null, new Set(), 'why-said', true); said.append(...ends(tail)); b.append(said); b.type = 'button';
      b.dataset.focus = `needs-decision:${draft}:${slot}`;
      b.dataset.afKey = keyOf(slot);
      b.setAttribute('aria-label', `Option ${i + 1}: ${o}${mine ? ', the proposed default' : ''}`);
      if (mine) b.append(ctx.chip('Default', 'info'));
      b.addEventListener('click', () => send(b, o, controls, note, slot));
      form.append(b);
      controls.push(b);
    });
    typed.type = 'button';
    typed.dataset.focus = `needs-decision:${draft}:answer`;
    typed.dataset.afKey = keyOf('answer');
    typed.addEventListener('click', () => send(typed, field.value.trim(), controls, note, 'answer'));
    field.addEventListener('keydown', (e) => { if (e.key === 'Enter') send(typed, field.value.trim(), controls, note, 'answer'); });
    if (triage) {
      if (!note.isConnected) {
        const wrap = triage.querySelector('.custom-wrap');
        if (wrap) wrap.after(note);
        else triage.append(note);
      }
      li.append(triage);
    } else {
      form.append(field, typed);
      li.append(form, note);
    }
    controls.forEach((b) => { if (b.dataset?.afKey) af()?.apply(b, b.dataset.afKey); });
    if (controls.some((b) => { const s = b.dataset?.afKey && af()?.stateOf(b.dataset.afKey); return s && (s.phase === 'run' || s.phase === 'ok' || s.taken); })) {
      controls.forEach((b) => { b.disabled = true; });
    }
    return li;
  }
  window.DASH_APP.part('needs-decisions', () => ({ yesActions, decisionRow, answerResult }));
})();
