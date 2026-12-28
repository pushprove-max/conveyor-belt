// SPDX-License-Identifier: Apache-2.0
// View title, expiry, last read time and guide shared by the eight Self-heals views.
window.DASH_APP.part('heals-head', ({ S, h, swap, daysSaid, NOT_READ }) => {
  const RULES_AT = { view: 'settings', group: 'automation' };  // where Rules › Self-heals opens (headEl, drawHead)
  const CARDS_DOC ='https://github.com/pushprove-max/conveyor-belt/blob/main/docs/cards.md#harm-or-self-heals';
  const help = window.DASH_APP.use('heals-help', { h, doc: CARDS_DOC });
  const dropSaid = (days) => `An entry that nobody fixes, files in a batch card or sees again for ${days ? `${days} days` : 'the days of the setting'} leaves the list. The days are the Rules setting Self-heals expiry. A Real bug does not expire: it stays until it is fixed or dropped. The dropped entries keep each entry that leaves.`;
  // The guide starts closed and stays open through refreshes if the reader opens it.
  function aboutEl() {
    const box = h('details', 'sh-about'), sum = h('summary', 'btn btn-quiet', 'What is a self-heal?');
    sum.dataset.focus = 'about';
    box.open = S.aboutOpen;
    box.addEventListener('toggle', () => { S.aboutOpen = box.open; });
    const ul = h('ul', 'sh-about-list');
    [['what', 'A self-heal is a failure that fixes itself: a card waits longer, a step runs again, or wrong text is corrected at the next poll or turn. Nothing stays broken.'],
      ['harm', 'The judge sorts each review finding that it accepts by what its failure does. A harm finding gets a follow-up card at once. Harm is: data is lost or written wrong, wrong code lands or pushes, a check passes that should fail, the belt is stuck until a person frees it, a step stops and nobody is told, private text is published, or a security hole opens.'],
      ['kinds', 'Three kinds come to this list: Self-heals; Cleanup, when the fix changes nothing that the code does; and Already guarded, when another check already stops the bad result. The list also keeps Real bugs that wait for you: harm findings that got no follow-up card.'],
      ['round', 'A finding on this list does not stop a card and gets no fix round. Batch cards, filed from this page, fix the entries of an area, in as many cards as the build machine makes of them.'],
      ['drop', dropSaid(null)],
      ['logs', 'A finding seen in real logs or records is harm, also when it heals itself. A finding with no kind is harm.'],
    ].forEach(([k, text]) => { const li = h('li', null, text); li.dataset.about = k; ul.append(li); });
    const more = h('p', 'sh-about-more');  // Harm or self-heals: the help dialog on index.html (parts/heals-help.js)
    more.append('The full rules: ', help.control(ul), ' in docs/cards.md.');
    box.append(sum, ul, more);
    return box;
  }
  function headEl() {
    const ctx = S.ctx, box = h('div', 'sh-head'), side = h('div', 'sh-head-side');
    const pill = h('span', 'chip chip-info sh-pill');
    const link = h('a', 'btn btn-quiet sh-rules', 'Rules › Self-heals');
    link.addEventListener('click', (ev) => {
      if (ev.button || ev.ctrlKey || ev.metaKey || ev.shiftKey || ev.altKey) return; ev.preventDefault();  // a new tab or window opens it as a link
      // The Rules view (settings, its second name: parts/rules-studio.js) at the Automation group, which holds the
      // expiry setting (?group=, read by rules-rows.js at the Rules panel's draw, its search cleared). Both go in the
      // jump's new address alone (goTo's set): put in this one, Back brought them back here.
      ctx.goTo('rules', RULES_AT);
    });
    side.append(pill, h('span', 'sh-hint', 'Real bugs never expire'), h('span', 'sh-read'), aboutEl(), link);
    box.append(side);
    return box;
  }
  // The shared header's values: the expiry days, the Rules › Self-heals link, and when the list was read.
  function drawHead(m) {
    const ctx = S.ctx, head = S.parts.head, days = daysSaid(m), side = head.querySelector('.sh-head-side');
    // Rules › Self-heals opened in a new tab: the Rules view (?view=settings, parts/rules-studio.js) at the group that holds
    // the expiry setting (?group=automation, rules-rows.js), for the project Show picked (?project= and ?repo=, as setProject writes
    // them), so it opens that project's rules, not the project choice. Written at each draw: Show may change.
    const only = ctx.param('project');
    ctx.setAttr(head.querySelector('.sh-rules'), 'href', ctx.panelHref('rules', { ...RULES_AT, project: only, repo: only }));
    const [, title] = window.CT_SHELL.SUBS.selfheals.find(([key]) => key === S.drawnView);
    const { panelHeadEl } = window.DASH_APP.use('verify-ui', ctx);
    const project = ctx.only() || (m.lists.length === 1 ? m.lists[0].repo : 'All projects');
    const heading = panelHeadEl(title, [ctx.chip(`${project} · ${m.es.length} active self-heals`, 'info')], 'Control Tower v2 · Unified Verify View');
    if (head.firstChild === side) head.prepend(heading);
    else swap(head.firstChild, heading);
    ctx.setText(head.querySelector('.sh-pill'), days ? `Expires after ${days} days` : `Days an entry stays: ${NOT_READ}`);
    ctx.setText(head.querySelector('[data-about="drop"]'), dropSaid(days));
    const at = S.at === null ? null : new Date(S.at).toISOString().replace(/\.\d{3}Z$/, 'Z'), read = side.querySelector('.sh-read');
    read.hidden = at === null;
    if (at !== null && read.dataset.at !== at) { read.dataset.at = at; if (read.lastChild) read.lastChild.replaceWith(ctx.since(at, ' ago')); else read.append('List read ', ctx.since(at, ' ago')); }
  }
  return { headEl, drawHead };
});
