// SPDX-License-Identifier: Apache-2.0
// Shared controls for Tests and Self-Heals. The panel owns selection and redraws on change.
window.DASH_APP.part('verify-ui', (ctx) => {
  'use strict';
  function selectionCounts(visibleIds, selectedSet) {
    const ids = new Set(visibleIds);
    let picked = 0;
    for (const id of ids) if (selectedSet.has(id)) picked++;
    return { visible: ids.size, picked, selected: selectedSet.size };
  }

  function radarBars(rows) {
    const ranked = [...rows].sort((a, b) => b.count - a.count);
    // A progress element requires a positive maximum even when all counts are zero.
    return ranked.map(({ label, count }) => ({ label, count, max: Math.max(1, ranked[0].count) }));
  }

  function filled(tag, cls, text) {
    return window.DASH_APP.text.fill(ctx.h(tag, cls), text, null, new Set(), 'why');
  }
  function button(label, click) {
    const b = ctx.h('button', 'btn btn-quiet', label);
    b.type = 'button';
    b.onclick = click;
    return b;
  }

  function resultBar(start, count, total, change, busy = false) {
    const bar = ctx.h('div', 'sh-chips sh-audit-pages');
    bar.setAttribute('role', 'status');
    const prev = button('Previous', () => change(-1)), next = button('Next', () => change(1));
    prev.disabled = busy || !start;
    next.disabled = busy || start + count >= total;
    bar.append(prev, ctx.h('span', 'sh-hint', total ? `${start + 1}–${start + count} of ${total}` : '0 results'), next);
    return bar;
  }

  function invertVisible(visibleIds, selectedSet) {
    const next = new Set(selectedSet);
    for (const id of new Set(visibleIds)) {
      if (next.has(id)) next.delete(id);
      else next.add(id);
    }
    return next;
  }
  function selToolbarEl(visibleIds, selectedSet, onChange, utility, pickAll) {
    const { visible, picked, selected } = selectionCounts(visibleIds, selectedSet);
    const bar = ctx.h('div', 'vfy-selbar');
    bar.setAttribute('role', 'region');
    bar.setAttribute('aria-label', 'Selection controls');
    const all = pickAll || button(`Select all visible (${visible})`, () => onChange(new Set([...selectedSet, ...visibleIds])));
    const invert = button('Invert', () => onChange(invertVisible(visibleIds, selectedSet)));
    const clear = button(selected ? `Clear (${selected})` : 'Clear', () => onChange(new Set()));
    if (!pickAll && picked === visible) {
      all.disabled = true;
      if (visible) {
        all.textContent = `All ${visible} visible selected ✓`;
        all.classList.replace('btn-quiet', 'btn-primary');
      }
    }
    invert.disabled = !visible;
    clear.disabled = !selected;
    for (const b of [all, invert, clear]) b.dataset.local = '';
    bar.append(all, invert, clear);
    if (utility) {
      const slot = ctx.h('div', 'vfy-utility');
      slot.append(utility);
      bar.append(slot);
    }
    return bar;
  }

  function kpiTileEl({ label, value, sub, status, tone, active = false, onClick }) {
    const tile = onClick ? button('', onClick) : ctx.h('div');
    tile.className = active ? 'vfy-kpi active' : 'vfy-kpi';
    if (onClick) tile.setAttribute('aria-pressed', String(active));
    const top = ctx.h('span', 'vfy-kpi-top');
    top.append(filled('span', 'vfy-label', label));
    if (status) top.append(ctx.chip(status, tone));
    tile.append(top, filled('strong', 'vfy-kpi-val', String(value)));
    if (sub) tile.append(filled('span', 'vfy-kpi-sub', sub));
    return tile;
  }

  function panelHeadEl(chips, facts) {
    const head = ctx.h('div', 'vfy-head');
    head.append(...chips);
    if (facts) head.append(filled('span', 'vfy-utility', facts));
    return head;
  }

  function scanBarEl(row, note, last) {
    const bar = ctx.h('section', 'vfy-scanbar'), notes = ctx.h('div', 'vfy-scan-note');
    notes.append(note, last);
    bar.append(row, notes);
    return bar;
  }

  function countEl(n, urgent = false) {
    return ctx.h('span', urgent ? 'vfy-count urgent' : 'vfy-count', String(n));
  }

  function table(box, labels, rows, empty) {
    const h = ctx.h, wrap = h('div', 'tests-scroll vfy-table'), tbl = h('table', 'tests-table');
    const head = h('tr'), thead = h('thead'), body = h('tbody');
    labels.forEach((x) => { const th = h('th', null, x); th.scope = 'col'; head.append(th); });
    if (!rows.length) {
      const td = h('td', 'board-from', empty);
      td.colSpan = labels.length;
      body.appendChild(h('tr')).append(td);
    }
    body.append(...rows);
    thead.append(head);
    tbl.append(thead, body);
    wrap.append(tbl);
    box.append(wrap);
  }

  function pillsEl(labels, current, change, labelOf = (key) => key) {
    const bar = ctx.h('div', 'tests-filters');
    for (const label of labels) {
      const b = button(labelOf(label), () => change(label));
      b.classList.add('rules-tog');
      b.dataset.local = '';
      b.setAttribute('aria-pressed', String(label === current));
      bar.append(b);
    }
    return bar;
  }

  function searchEl(label, value, change) {
    const field = ctx.h('input', 'field vfy-search');
    field.type = 'search';
    field.placeholder = label;
    field.setAttribute('aria-label', label);
    field.value = value;
    field.addEventListener('input', (e) => change(e.currentTarget.value));
    return field;
  }

  function inlineDismissEl(onDismiss, onCancel) {
    const bar = ctx.h('div', 'vfy-dismiss-bar');
    const reason = ctx.h('input', 'field');
    reason.placeholder = 'Reason for dismissal';
    reason.setAttribute('aria-label', reason.placeholder);
    bar.append(reason, button('Dismiss', () => onDismiss(reason.value)), button('Cancel', onCancel));
    return bar;
  }

  // One ranked list per column of .vfy-radar.
  function radarBarsEl(rows) {
    const list = ctx.h('ol', 'vfy-bars');
    for (const { label, count, max } of radarBars(rows)) {
      const row = ctx.h('li'), bar = ctx.h('progress');
      bar.max = max;
      bar.value = count;
      bar.setAttribute('aria-hidden', 'true');
      row.append(filled('span', '', label), ctx.h('strong', '', count), bar);
      list.append(row);
    }
    return list;
  }

  function quotePairEl(left, right) {
    const pair = ctx.h('div', 'vfy-quotes');
    for (const { file, line, text } of [left, right]) {
      const box = ctx.h('div'), head = ctx.h('div', 'vfy-quote-head');
      head.append(filled('code', 'vfy-tab-pill', `${file}:${line}`), window.DASH_APP.text.rawButton(text, 'Copy', 'btn-xs'));
      // Keep source whitespace and literal backticks intact.
      box.append(head, ctx.h('pre', '', text));
      pair.append(box);
    }
    return pair;
  }

  function filterButtons(label, choices, current, change) {
    const labels = new Map(choices);
    const group = pillsEl(labels.keys(), current, change, (value) => labels.get(value));
    group.className = 'seg';
    group.setAttribute('role', 'group');
    group.setAttribute('aria-label', label);
    return group;
  }

  return { filterButtons, selectionCounts, invertVisible, radarBars, selToolbarEl, kpiTileEl, panelHeadEl, scanBarEl, countEl,
    resultBar, table, searchEl, pillsEl, inlineDismissEl, radarBarsEl, quotePairEl };
});
