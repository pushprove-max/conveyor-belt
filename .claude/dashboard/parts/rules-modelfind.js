// SPDX-License-Identifier: Apache-2.0
// A seat's model, when its CLI's list (with the pack's models after it) holds more than 50 models (OpenCode lists
// hundreds): the Prices panel's find field (parts/rules-prices.js) in place of a menu, with the models that hold the
// typed text under it. Used by the Rules tab's seat rows (modelPick, parts/rules-rows.js) and the Presets editor's
// seats (seatModel, parts/rules-presets.js). Part of panels/rules.js, which asks for it by name (DASH_APP.use).
(() => {
  'use strict';
  let S;
  const OVER = 50, ROWS = 12;
  // Whether the list of models is a find field and not a menu.
  const findsModel = (listed) => listed.length > OVER;
  // The models of listed that hold q (case ignored, any part of the name), the one that is q first: the first ROWS of
  // them (rows), how many more match (more), and whether q is typed and not one of the list (unlisted).
  function modelHits(listed, q) {
    const lo = q.toLowerCase(), hits = listed.filter((m) => m.toLowerCase().includes(lo));
    const at = hits.indexOf(q);
    if (at > 0) hits.unshift(hits.splice(at, 1)[0]);
    return { rows: hits.slice(0, ROWS), more: Math.max(0, hits.length - ROWS), unlisted: q !== '' && !listed.includes(q) };
  }
  // The find field of a seat (act: its data-act, label: its words) with the model value in it. type(text): the draft
  // takes the text as typed, with no redraw, so the field keeps its focus and Save sends a model the list lacks. pick(m):
  // a row clicked, or the first row at Enter; a model of the list typed in full is the first row. leave() (optional):
  // the focus left the field and its rows, or Enter with no row; a press on a row keeps the focus in the field, so
  // the text typed is not taken first and the click picks the row. Each row's data-act names its model, so a redraw
  // gives the focus back to the row that had it (refocus, panels/rules.js).
  function modelFind({ cli, listed, value, act, label, pick, type, leave = null }) {
    const h = S.ctx.h, box = h('span', 'rules-model-find'), find = h('input', 'field rules-field rules-price-search');
    const clear = h('button', 'btn btn-quiet rules-model-clear', '×');
    const out = h('ul', 'rules-price-lines'), more = h('p', 'board-from rules-model-more'), note = h('p', 'board-from rules-model-note');
    box.setAttribute('role', 'group'); box.setAttribute('aria-label', label);
    find.type = 'text'; find.value = value; find.placeholder = `Find a ${cli} model`; find.dataset.act = `${act}-find`;
    find.setAttribute('aria-label', `${label}: find one, or type one in`);
    clear.type = 'button'; clear.dataset.act = `${act}-clear`; clear.setAttribute('aria-label', 'Clear model filter');
    let first = null;
    const fill = () => {
      const q = find.value.trim(), { rows: shown, more: n, unlisted } = modelHits(listed, q);
      first = shown[0] || null;
      clear.hidden = find.value === '';
      out.replaceChildren(...shown.map((m) => {
        const li = h('li', 'rules-price-line'), b = h('button', 'rules-price-linebtn');
        b.type = 'button'; b.dataset.act = `${act}-hit-${m}`; b.dataset.model = m;
        b.append(h('span', 'rules-price-linename', m));
        b.addEventListener('mousedown', (ev) => ev.preventDefault());
        b.addEventListener('click', () => pick(m));
        li.append(b);
        return li;
      }));
      out.hidden = !shown.length;
      more.textContent = shown.length && n ? `and ${n} more: type more` : '';
      more.hidden = !more.textContent;
      note.textContent = unlisted ? `${q} (not listed)` : '';
      note.hidden = !unlisted;
    };
    clear.addEventListener('mousedown', (ev) => ev.preventDefault());
    clear.addEventListener('click', () => { find.value = ''; S.ctx.focusInto(find); fill(); });
    find.addEventListener('input', () => { type(find.value); fill(); });
    find.addEventListener('keydown', (ev) => {
      if (ev.key !== 'Enter') return;
      if (first) { ev.preventDefault(); pick(first); } else if (leave) leave();
    });
    if (leave) box.addEventListener('focusout', (ev) => { if (!box.contains(ev.relatedTarget)) leave(); });
    box.append(find, clear, out, more, note);
    fill();
    return box;
  }
  window.DASH_APP.part('rules-modelfind', function (shared) {
    ({ S } = shared);
    return { findsModel, modelHits, modelFind };
  });
})();
