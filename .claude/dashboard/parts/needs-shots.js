// SPDX-License-Identifier: Apache-2.0
// A waiting card's screenshots on Needs you (panels/needs.js, which asks for them by name: DASH_APP.use), above its
// Approve: the project's own screenshots of the change (its shots: keepshots(), conveyor/lib/push.sh), each with its
// Before screenshot of the card's base commit when one was taken (beforeFile and baseCommit: beforeshots()).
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
    if (base) box.append(ctx.text.fill(h('p', 'row-meta'), `Each Before screenshot shows the base commit \`${base.slice(0, 12)}\`, the main that the card was built on.`, null, new Set(), 'why'));
    const fig = (file, cap, label) => {
      const src = `shot?${new URLSearchParams({ repo: c.repo, card: c.card, file })}`;
      const f = h('figure'), a = h('a'), img = h('img');
      a.href = src; a.target = '_blank'; a.rel = 'noopener';
      img.src = src; img.alt = label ? `${label}: ${cap}` : cap; img.loading = 'lazy';
      a.append(img);
      f.append(a, h('figcaption', null, label ? `${label}: ${cap}` : cap));
      return f;
    };
    ul.append(...list.map((s) => {
      const item = h('li', 'shot');
      item.append(...(s.before ? [fig(s.before, s.caption, 'Before'), fig(s.file, s.caption, 'After')] : [fig(s.file, s.caption, '')]));
      return item;
    }));
    box.append(ul);
    li.querySelector(':scope > .yes').before(box);
  }
  window.DASH_APP.part('needs-shots', () => ({ shotsOf, shotsIn }));
})();
