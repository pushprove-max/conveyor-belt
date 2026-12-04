// SPDX-License-Identifier: Apache-2.0
// A waiting card's screenshots on Needs you (panels/needs.js, which asks for them by name: DASH_APP.use), above its
// Approve: the project's own screenshots of the change (its shots: keepshots(), conveyor/lib/push.sh), each with its
// Before screenshot of the card's base commit when one was taken (beforeFile and baseCommit: beforeshots()), or paired
// by its name with the project's own Before screenshot (pairShots()).
(() => {
  'use strict';
  // Each file is named by its content, so it is read by that name only; a commit is a full hash.
  const SHOT = /^[0-9a-f]{40,64}\.(png|jpg|gif|webp)$/, COMMIT = /^[0-9a-f]{40,64}$/;
  // The screenshots of card c, only while they were kept for its kept patch as it is now (shots.patch is the card's
  // patch): an image of an older patch of the card is not shown as the current one. {base, list}: base is the commit
  // its Before screenshots show (null with none), and each of list is {file, caption, before}: before is its Before
  // image, null where none was taken, its name is not of a kept file, or the base commit is not given, as an image
  // with no commit could show any earlier main.
  function shotsOf(c) {
    const s = c && c.shots;
    if (!s || typeof s !== 'object' || typeof c.patch !== 'string' || c.patch === '' || s.patch !== c.patch || !Array.isArray(s.shots)) return { base: null, list: [] };
    const base = typeof s.baseCommit === 'string' && COMMIT.test(s.baseCommit) ? s.baseCommit : null;
    const list = s.shots.filter((x) => x && typeof x.file === 'string' && SHOT.test(x.file)).map((x) => ({
      file: x.file,
      caption: typeof x.caption === 'string' && x.caption ? x.caption : x.file,
      before: base && typeof x.beforeFile === 'string' && SHOT.test(x.beforeFile) ? x.beforeFile : null,
    }));
    return { base: list.some((x) => x.before) ? base : null, list };
  }
  // The side (before or after) and the pair key of a screenshot by its path in the folder (its caption): a name
  // <name>.before.<ext> or <name>.after.<ext>, or a file under a folder before/ or after/. null for any other path.
  const SUFFIX = /^(.+)\.(before|after)(\.(?:png|jpe?g|gif|webp))$/i, FOLDER = /^((?:.*\/)?)(before|after)\/(.+)$/i;
  function sideOf(path) {
    let m = SUFFIX.exec(path);
    if (m) return { side: m[2].toLowerCase(), key: m[1] + m[3], via: 'suffix (.before / .after)' };
    m = FOLDER.exec(path);
    return m ? { side: m[2].toLowerCase(), key: m[1] + m[3], via: 'folder (before/ + after/)' } : null;
  }
  // The screenshots of shotsOf()'s list as groups, in the order of their first screenshot. A group is {pair: false,
  // shot} or {pair: true, name, via, before, after, same}: via is how the two were paired, before and after are {file,
  // caption}, and same is true when the two files are one image (each file is named by its content), as the change
  // shows no visible change there. A
  // screenshot with a Before one of the base commit (before) is a pair of its own; the others pair by their paths
  // (sideOf()). keepshots() keeps at most 8 files, so at most 4 such pairs. A second screenshot for a side that is
  // already taken, and a side with no other, each stay a single screenshot: none is dropped. A file name not of a kept
  // file (SHOT) is not shown.
  function pairShots(list) {
    const slots = [], keys = new Map(), one = (x) => ({ file: x.file, caption: x.caption });
    for (const x of Array.isArray(list) ? list : []) {
      if (!x || typeof x.file !== 'string' || !SHOT.test(x.file)) continue;
      const own = typeof x.before === 'string' && SHOT.test(x.before), k = own ? null : sideOf(String(x.caption || ''));
      if (own) slots.push({ pair: true, name: x.caption, via: 'Option B (beforeFile)', before: { file: x.before, caption: x.caption }, after: one(x) });
      else if (!k || (keys.has(k.key) && keys.get(k.key)[k.side])) slots.push({ pair: false, shot: one(x) });
      else if (keys.has(k.key)) keys.get(k.key)[k.side] = one(x);
      else { const b = { key: k.key, via: k.via, [k.side]: one(x) }; keys.set(k.key, b); slots.push(b); }
    }
    return slots.map((s) => {
      if ('pair' in s) return s.pair ? { ...s, same: s.before.file === s.after.file } : s;
      if (!s.before || !s.after) return { pair: false, shot: s.before || s.after };
      return { pair: true, name: s.key, via: s.via, before: s.before, after: s.after, same: s.before.file === s.after.file };
    });
  }
  // The screenshots of card c drawn into its row li at each refresh, above its Approve: the row is kept. Each image
  // comes from the page's own server (GET /shot), which reads it from the card's kept folder on Conveyor's host.
  function shotsIn(li, c, ctx) {
    const h = ctx.h, { base, list } = shotsOf(c), old = li.querySelector(':scope > .yes-shots'), sig = JSON.stringify([c.repo, c.card, base, list]);
    if (old && old.dataset.sig === sig) return;
    if (old) old.remove();
    if (!list.length) return;
    const box = h('div', 'yes-shots'), ul = h('ul', 'shots');
    box.dataset.sig = sig;
    box.append(h('p', 'row-meta', `Screenshots from your project's run of this change (${list.length}):`));
    if (base) box.append(ctx.text.fill(h('p', 'row-meta'), `Each Before screenshot that Conveyor took shows the base commit \`${base.slice(0, 12)}\`, the main that the card was built on.`, null, new Set(), 'why'));
    const srcOf = (file) => `shot?${new URLSearchParams({ repo: c.repo, card: c.card, file })}`;
    const fig = (file, cap, label) => {
      const src = srcOf(file);
      const f = h('figure'), a = h('a'), img = h('img');
      a.href = src; a.target = '_blank'; a.rel = 'noopener';
      img.src = src; img.alt = label ? `${label}: ${cap}` : cap; img.loading = 'lazy';
      a.append(img);
      f.append(a, h('figcaption', null, label ? `${label}: ${cap}` : cap));
      return f;
    };
    ul.append(...pairShots(list).map((g) => {
      if (!g.pair) { const item = h('li', 'shot'); item.append(fig(g.shot.file, g.shot.caption, '')); return item; }
      return pairEl(h, g, fig, srcOf, box);
    }));
    box.append(ul);
    li.querySelector(':scope > .yes').before(box);
  }
  // A pair of screenshots (pairShots()) as one item, as the mockup draws it: its name, a Before / After chip, "No
  // visible change" when the two are one image, a Compare button and the Before and After images side by side, each
  // of which opens Compare too. Compare is a modal of the page's overlay slot (CT_OVERLAYS, v2.html): on a page with
  // none, the pair has no Compare and each image is a link to the image.
  function pairEl(h, g, fig, srcOf, box) {
    const item = h('li', 'shot shot-pair'), head = h('div', 'shot-head'), side = h('div', 'shot-side');
    head.append(h('code', 'shot-name', g.name), h('span', 'chip chip-info', 'Before / After'));
    if (g.same) head.append(h('span', 'chip chip-warn', 'No visible change'));
    item.append(head, side);
    if (!window.CT_OVERLAYS) { side.append(fig(g.before.file, g.before.caption, 'Before'), fig(g.after.file, g.after.caption, 'After')); return item; }
    const opener = (b) => { b.type = 'button'; b.setAttribute('aria-haspopup', 'dialog'); b.addEventListener('click', () => compare(h, g, srcOf, box, b)); return b; };
    head.append(opener(h('button', 'btn btn-quiet', 'Compare')));
    for (const [label, s] of [['Before', g.before], ['After', g.after]]) {
      const f = h('figure'), b = opener(h('button', 'shot-thumb')), img = h('img');
      img.src = srcOf(s.file); img.alt = `${label}: ${s.caption}`; img.loading = 'lazy';
      b.append(img);
      f.append(b, h('figcaption', null, `${label}: ${s.caption}`));
      side.append(f);
    }
    return item;
  }
  // The Compare dialog of pair g, wide, one at a time (#shot-compare), in the page's one overlay slot
  // (CT_OVERLAYS.dialog: Esc and Done close it and give the focus back to the control that opened it). It shows the
  // screenshots of the row's screenshot box: once that box leaves the page (a refresh found them stale, or the card
  // left Needs you), the dialog closes and goes. Side by side shows the two images; Curtain slider the curtain view.
  function compare(h, g, srcOf, box, from) {
    const OV = window.CT_OVERLAYS, doc = box.ownerDocument, was = doc.getElementById('shot-compare');
    if (was) was.remove();
    const card = h('div', 'modal-card wide shot-compare'), head = h('header', 'sheet-head'), body = h('div', 'sheet-body'), foot = h('footer', 'sheet-foot');
    card.id = 'shot-compare';
    card.setAttribute('role', 'dialog'); card.setAttribute('aria-modal', 'true'); card.setAttribute('aria-label', `Before / After: ${g.name}`);
    const done = h('button', 'btn btn-quiet', 'Done');
    done.type = 'button';
    done.addEventListener('click', () => OV.close(true));
    head.append(h('h2', null, 'Before / After'));
    foot.append(h('span', 'shot-files', `${g.before.file} → ${g.after.file}`), done);
    const tags = h('div', 'shot-head'), modes = h('div', 'rules-seg'), split = splitOf(h, g, srcOf), curtain = h('div', 'shot-curtain');
    tags.append(h('code', 'shot-name', g.name), h('span', 'chip chip-info', `Auto-paired (${g.via})`));
    if (g.same) tags.append(h('span', 'chip chip-warn', 'No visible change'));
    modes.setAttribute('role', 'group'); modes.setAttribute('aria-label', 'Compare mode');
    curtain.append(...curtainOf(h, g, srcOf)); curtain.hidden = true;
    const btn = (label, curtainOn) => {
      const b = h('button', 'btn rules-tog', label);
      b.type = 'button'; b.setAttribute('aria-pressed', String(!curtainOn));
      b.addEventListener('click', () => {
        curtain.hidden = !curtainOn; split.hidden = curtainOn;
        for (const x of modes.children) x.setAttribute('aria-pressed', String(x === b));
      });
      return b;
    };
    modes.append(btn('Side by side', false), btn('Curtain slider', true));
    tags.append(modes);
    body.append(tags, split, curtain);
    card.append(head, body, foot);
    OV.dialog(card, 'modal', null, from);
    const watch = new window.MutationObserver(() => {
      if (box.isConnected && card.isConnected && !card.hidden) return;
      watch.disconnect();
      if (OV.shows(card)) OV.close(false);
      card.remove();
    });
    watch.observe(doc.body, { childList: true, subtree: true });
  }
  // The side by side view of pair g: each image under its Before or After chip and its path.
  function splitOf(h, g, srcOf) {
    const split = h('div', 'shot-split');
    for (const [label, cls, s] of [['Before', 'chip-quiet', g.before], ['After', 'chip-ok', g.after]]) {
      const box = h('div', 'shot-card'), tag = h('div', 'shot-head'), img = h('img');
      tag.append(h('span', `chip ${cls}`, label), h('code', 'shot-name', s.caption));
      img.src = srcOf(s.file); img.alt = `${label}: ${s.caption}`;
      box.append(tag, img);
      split.append(box);
    }
    return split;
  }
  // The curtain view of pair g: the After image over the Before one, shown left of the place the Curtain slider (a
  // range of 0 to 100) gives, with a line at that place, an After chip at the left and a Before chip at the right. The
  // two images share one grid cell, so the taller one sets the height, and each is cut to its own side of that place:
  // at 100% only After shows, at 0% only Before, whatever their sizes. The cuts are set with CSSOM, as the page allows
  // no inline style.
  function curtainOf(h, g, srcOf) {
    const stage = h('div', 'shot-stage'), under = h('img'), back = h('div', 'shot-clip'), clip = h('div', 'shot-clip'), over = h('img'), line = h('div', 'shot-line'), range = h('input');
    under.src = srcOf(g.before.file); under.alt = `Before: ${g.before.caption}`;
    over.src = srcOf(g.after.file); over.alt = `After: ${g.after.caption}`;
    back.append(under); clip.append(over);
    stage.append(back, clip, line, h('span', 'chip chip-ok shot-tag-after', 'After'), h('span', 'chip chip-quiet shot-tag-before', 'Before'));
    Object.assign(range, { type: 'range', min: '0', max: '100', value: '50' });
    range.setAttribute('aria-label', 'Curtain slider');
    const bar = h('div', 'shot-range'), out = h('span', 'shot-pct');
    bar.append(h('span', null, 'Before'), range, out);
    const cut = () => {
      const p = Number(range.value);
      clip.style.clipPath = `inset(0 ${100 - p}% 0 0)`; back.style.clipPath = `inset(0 0 0 ${p}%)`; line.style.left = `${p}%`;
      out.textContent = `After (${p}%)`; range.setAttribute('aria-valuetext', `After ${p}%`);
    };
    range.addEventListener('input', cut); cut();
    return [stage, bar];
  }
  window.DASH_APP.part('needs-shots', () => ({ shotsOf, pairShots, shotsIn }));
})();
