// SPDX-License-Identifier: Apache-2.0
// The Tests table's sort (panels/tests.js COLS): the head row, a sort button a column, and on a phone, where ct-panels.css
// hides the head row (issue 2679), the Sort select over the table, an option a column. Both sort through sortBy, so a
// column picked in the select sorts the rows as a first click on its heading does. Part of panels/tests.js, which asks
// for it by name (DASH_APP.use) and gives it what it uses; boot.js loads it before the panels.
(function () {
  'use strict';
  let S, COLS, button, say, draw;

  // Sort the table by the column with key `key`: a first pick sorts file names A to Z and any other column highest
  // first; a second click on the same heading reverses it. act: the control that keeps the focus after the draw.
  function sortBy(key, act) {
    const words = COLS.find((c) => c[0] === key)[1], on = S.sort && S.sort.key === key;
    S.sort = { key, dir: on ? (S.sort.dir === 'asc' ? 'desc' : 'asc') : key === 'file' ? 'asc' : 'desc' };
    S.keep = { act }; draw();
    say(`Sorted by ${words}, ${S.sort.dir === 'asc' ? (key === 'file' ? 'A to Z' : 'lowest first') : key === 'file' ? 'Z to A' : 'highest first'}`);
  }
  // The checkbox that selects every file that matches (the search and the filter, drawn or past Show more), or, when
  // all of them are, clears them; then how many are selected. act: select-all in the head row, select-pick on a phone.
  function selectAll(shownFiles, act) {
    const h = S.ctx.h, n = shownFiles.filter((f) => S.sel.has(f.file)).length, all = h('input', 'tests-check');
    all.type = 'checkbox'; all.dataset.act = act;
    all.checked = n > 0 && n === shownFiles.length; all.indeterminate = n > 0 && n < shownFiles.length;
    all.disabled = !shownFiles.length;
    all.setAttribute('aria-label', `Select the ${shownFiles.length} files that match`);
    all.onchange = () => {  // a property: the box the draw keeps takes its new copy's, which reads the files shown now
      const on2 = n < shownFiles.length;
      shownFiles.forEach((f) => (on2 ? S.sel.add(f.file) : S.sel.delete(f.file)));
      S.keep = { act }; draw();
      say(on2 ? `${S.sel.size} selected.` : 'Selection cleared for the files that match.');
    };
    return S.sel.size ? [all, h('span', 'tests-selected', `${S.sel.size} selected`)] : [all];
  }
  // The table's head row: a sort button a column, and the header checkbox (selectAll). col: the column the rows are
  // sorted by, or null.
  function headRow(shownFiles, col) {
    const h = S.ctx.h, head = h('tr');
    COLS.forEach(([key, words, , hint]) => {
      const th = h('th', key === 'status' ? 'tests-status' : undefined), on = col && col[0] === key, dir = on ? S.sort.dir : null;
      th.scope = 'col';
      th.setAttribute('aria-sort', on ? (dir === 'asc' ? 'ascending' : 'descending') : 'none');
      if (key === 'file') th.append(...selectAll(shownFiles, 'select-all'));
      const b = button(`${words}${on ? (dir === 'asc' ? ' ▲' : ' ▼') : ''}`, 'btn-quiet tests-sort', `sort-${key}`, `Sort by ${words}`, () => sortBy(key, `sort-${key}`));
      // The hint shows on hover and on focus (ct-board.css), and is read with the heading.
      const tip = h('span', 'tests-hint', hint);
      tip.id = `tests-hint-${key}`; tip.setAttribute('role', 'tooltip');
      b.setAttribute('aria-describedby', tip.id);
      th.append(b, tip); head.append(th);
    });
    return head;
  }
  // The bar over the table, shown on a phone only (ct-board.css), in place of the hidden head row: the checkbox that selects
  // every file that matches (selectAll), the Sort select, an option a column of COLS, the one sorted by with its arrow
  // (with no sort picked, "Sort by", which cannot be picked again, as no heading undoes a sort), and Reverse, which
  // reverses the sort as a second click on its heading does.
  function sortPick(shownFiles, col) {
    const h = S.ctx.h, box = h('div', 'tests-filters tests-sort-pick'), sel = h('select', 'field board-select'), pick = h('label', 'tests-sort-all');
    pick.append(...selectAll(shownFiles, 'select-pick'), 'All that match');
    sel.dataset.act = 'sort-pick'; sel.setAttribute('aria-label', 'Sort the test files by');
    if (!col) { const none = h('option', null, 'Sort by'); none.value = ''; none.disabled = true; sel.append(none); }
    COLS.forEach(([key, words]) => {
      const o = h('option', null, `${words}${col && col[0] === key ? (S.sort.dir === 'asc' ? ' ▲' : ' ▼') : ''}`);
      o.value = key; sel.append(o);
    });
    sel.value = col ? col[0] : '';
    sel.addEventListener('change', () => sortBy(sel.value, 'sort-pick'));
    const back = button('Reverse', 'btn-quiet', 'sort-flip', 'Reverse the sort', () => sortBy(S.sort.key, 'sort-flip'));
    back.disabled = !col;
    box.append(pick, sel, back);
    return box;
  }

  window.DASH_APP.part('tests-sort', function (shared) {
    ({ S, COLS, button, say, draw } = shared);
    return { headRow, sortPick };
  });
})();
