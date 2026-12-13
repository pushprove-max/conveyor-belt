// SPDX-License-Identifier: Apache-2.0
// New plan uses the project's draft and the Planner menus shared with saved plans.
// It loads before plan-page.js (panels/index.js DASH_PARTS), which reads window.PLAN_START at each draw.
(() => {
  'use strict';
  const CT = () => window.CT_SHELL;
  function plannerEl(h, ctx, dr, seat, id, { role, view, select, paint }) {
    const box = h('div', 'inline-seat-bar');
    box.setAttribute('aria-label', 'Planner CLI, model, and effort');
    box.append(h('strong', 'plan-seat-name', 'Planner:'));
    const ro = CT().planRoster(role, seat);
    const move = (change) => {
      const next = CT().planSeatMove(role, seat, change);
      if (id) dr.reseat[id] = next;
      else dr.planner = next;
      dr.armed = null; dr.note = null; paint();
    };
    const menu = (key, label, options, value) => {
      const opts = options.map((v) => [v, key === 'model' ? ctx.modelName(v, view.repo) : v]);
      if (!options.includes(value)) opts.unshift(['', 'Pick a ' + label]);
      const field = select(h, 'plan-planner-' + key, 'Planner ' + label, opts, value);
      field.disabled = !options.length;
      field.addEventListener('change', () => move({ [key]: field.value }));
      box.append(field);
    };
    if (seat?.cli) box.append(h('span', 'cli-tag cli-' + seat.cli, seat.cli));
    menu('cli', 'CLI', ro.clis, seat?.cli);
    menu('model', 'model', ro.models, CT().bareModel(seat?.cli, seat?.model));
    menu('effort', 'effort', ro.efforts, seat?.effort);
    if (!seat) return box;
    const price = seatPriceText(view.d, seat);
    if (price && dr.screen === 'new') box.append(h('span', 'board-from plan-seat-price', price));
    return box;
  }
  // Keep a picked issue marked if it leaves the open list.
  function recordEl(h, api, src, recs) {
    const { dr } = api;
    if (!recs) return [h('p', 'board-from plan-record-none', `The Board has not read the ${src[2]} list of this project yet.`)];
    if (!recs.length && !dr.record) return [h('p', 'board-from plan-record-none', `No ${src[2]} is listed for this project.`)];
    const lab = h('label', 'plan-label', 'Select record'), kept = dr.record && !recs.some((x) => x.id === dr.record);
    const s = api.select(h, 'plan-record', `${src[1]} record`, [['', 'Pick a record']].concat(recs.map((x) => [x.id, x.label]),
      kept ? [[dr.record, `${dr.record} (no longer listed)`]] : []), dr.record);
    lab.htmlFor = 'plan-record';
    s.addEventListener('change', () => {
      const rec = recs.find((x) => x.id === s.value);
      dr.record = s.value;
      if (rec) dr.brief = rec.brief;
      dr.armed = null; dr.note = null; api.paint();
    });
    return [lab, s];
  }
  function shotPicker(h, card, { dr, refresh }) {
    const shots = dr.shots;
    const picker = h('input');
    picker.type = 'file';
    picker.multiple = picker.hidden = true;
    picker.accept = 'image/png,image/jpeg,image/webp';
    function add(files) {
      if (dr.busy || !files.length) return;
      dr.shotError = '';
      for (const file of files) {
        // Match plan_image and PLAN_SHOT_COUNT in dashboard_server_plans.py before reading into memory.
        if (shots.length >= 8 || !picker.accept.split(',').includes(file.type) || file.size > (5 << 20) || !file.size) {
          dr.shotError = 'Image skipped. Attach up to 8 PNG, JPEG or WebP files of up to 5 MiB each.';
          continue;
        }
        const reader = new window.FileReader(), shot = { name: file.name || 'screenshot', src: '' };
        shots.push(shot);
        reader.onloadend = () => {
          if (dr.shots !== shots || !shots.includes(shot)) return;
          if (reader.result) shot.src = reader.result;
          else {
            shots.splice(shots.indexOf(shot), 1);
            dr.shotError = 'Could not read the image. Attach it again.';
          }
          refresh();
        };
        reader.readAsDataURL(file);
      }
      refresh();
    }
    picker.addEventListener('change', () => add(picker.files));
    card.addEventListener('paste', (e) => {
      const files = Array.from(e.clipboardData?.files || []).filter((f) => f.type.startsWith('image/'));
      if (!files.length) return;
      e.preventDefault();
      add(files);
    });
    card.addEventListener('dragover', (e) => {
      e.preventDefault();
      card.classList.add('drag-over');
    });
    card.addEventListener('dragleave', () => card.classList.remove('drag-over'));
    card.addEventListener('drop', (e) => {
      e.preventDefault();
      card.classList.remove('drag-over');
      add(e.dataTransfer?.files || []);
    });
    return picker;
  }
  function screenshots(h, card, api) {
    const { dr, button, refresh } = api, shots = dr.shots ??= [];
    const strip = h('div', 'shot-bar'), top = h('div', 'shot-bar-top'), hint = h('div', 'shot-hint');
    const keys = h('span');
    keys.append('Press ', h('kbd', null, '⌘V'), ' / ', h('kbd', null, 'Ctrl+V'),
      ' to paste from clipboard, drag & drop images here, or attach files.');
    hint.append(h('strong', null, 'Screenshots:'), keys);
    const picker = shotPicker(h, card, api);
    top.append(hint, picker, button(h, '+ Attach Image', 'btn btn-xs', 'btn-shot-attach', dr.busy, () => picker.click()));
    const thumbs = h('div', 'shot-thumbs');
    shots.forEach((shot, i) => {
      const tile = h('div', 'plan-thumb'), size = h('span'), meta = h('div', 'shot-thumb-meta');
      const img = h('img');
      img.alt = shot.name;
      img.onload = () => { size.textContent = img.naturalWidth + '×' + img.naturalHeight; };
      if (shot.src) img.src = shot.src;
      const zoom = button(h, '', 'shot-thumb', 'plan-zoom-' + i, !shot.src, () => {
        const body = h('div', 'sheet-body');
        body.append(img.cloneNode());
        // The workspace stays mounted when a list or image read replaces the composer.
        const opener = () => api.workspace.querySelector('#' + zoom.id);
        window.DASH_APP.use('needs-shots', {}).sheet(h, api.workspace, opener, 'Screenshot', 'Screenshot: ' + shot.name, body, shot.name);
      });
      zoom.append(img);
      const remove = button(h, '×', 'shot-remove', 'plan-remove-' + i, dr.busy, () => {
        shots.splice(i, 1);
        dr.shotError = '';
        refresh();
      });
      remove.title = 'Remove screenshot';
      remove.setAttribute('aria-label', 'Remove ' + shot.name);
      meta.append(h('span', null, shot.name), size);
      tile.append(zoom, remove, meta);
      thumbs.append(tile);
    });
    strip.append(top, thumbs);
    if (dr.shotError) strip.append(h('span', 'board-from', dr.shotError));
    return strip;
  }
  function el(h, ctx, api) {
    const { dr, src, seat } = api, card = h('section', 'plan-stage plan-start composer-card');
    card.dataset.stage = '1';
    const head = h('div', 'composer-head'), tabs = h('div', 'mode-seg');
    tabs.setAttribute('role', 'tablist');
    tabs.setAttribute('aria-label', 'New plan source');
    for (const [key, label] of [['prompt', 'New Idea'], ['issue', 'Load GitHub Issue']]) {
      const active = key === src[0];
      const tab = api.button(h, label, active ? 'active' : '', 'plan-src-' + key, false, () => {
        if (active) return;
        dr.record = '';
        dr.source = key;
        api.edited();
        api.paint();
      });
      tab.setAttribute('role', 'tab');
      tab.setAttribute('aria-selected', String(active));
      tabs.append(tab);
    }
    head.append(h('div', 'composer-title', '+ Start New Plan'), tabs);
    card.append(head);
    if (src[2]) card.append(...recordEl(h, api, src, api.recs));
    const brief = h('textarea', 'composer-textarea');
    brief.id = 'plan-brief';
    brief.setAttribute('aria-label', 'What should change?');
    brief.placeholder = 'What do you want to build? Write it in plain English — or press ⌘V anywhere here to paste a screenshot...';
    brief.maxLength = CT().PLAN_MESSAGE_MAX; brief.value = dr.brief;
    const count = h('small', 'board-from');
    const update = () => {
      const used = CT().planStartText(dr).length;
      count.hidden = !used;
      count.textContent = `${used.toLocaleString('en-US')} / ${brief.maxLength.toLocaleString('en-US')} characters`;
    };
    update();
    brief.addEventListener('input', () => { dr.brief = brief.value; update(); api.edited(); });
    const foot = h('div', 'composer-foot'), summary = h('div', 'shot-hint');
    card.append(brief, count, screenshots(h, card, api));
    if (seat) summary.append(h('span', null, `Uses ${seat.cli} · ${seat.model} (${seat.effort})`));
    const n = dr.shots.length;
    if (n) summary.append(h('strong', 'shot-count', `· ${n} screenshot${n === 1 ? '' : 's'} attached`));
    foot.append(summary, api.button(h, 'Start Planning →', 'btn btn-primary', 'plan-start',
      api.blocked || dr.busy || dr.shots.some((shot) => !shot.src), api.start));
    card.append(foot);
    return card;
  }
  // The price per 1M tokens of a seat's model, as its tile on Model prices gives it (parts/rules-prices.js seatPrice,
  // from the project's prices d.prices): "$<in> / $<out> per 1M", or "No price (not listed)" when no row prices it;
  // null with no model picked or no prices read. The model is priced by the ID Start plan sends (trimmed, then
  // CT_SHELL.sentModel: an OpenCode model as opencode:<model>).
  function seatPriceText(d, seat) {
    const RP = window.RULES_PRICES, p = d && d.prices && typeof d.prices === 'object' ? d.prices : null;
    const model = typeof seat.model === 'string' ? seat.model.trim() : '';
    if (!RP || !p || !model) return null;
    const id = CT().sentModel(seat.cli, model);
    const P = RP.priceFacts(p, RP.pricesShown(d), {}, {}), { r } = RP.seatPrice(P, P.priceAs(id));
    return r ? `${RP.usd(r.input)} / ${RP.usd(r.output)} per 1M` : 'No price (not listed)';
  }
  window.PLAN_START = { el, plannerEl };
})();
