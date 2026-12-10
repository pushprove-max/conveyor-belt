// SPDX-License-Identifier: Apache-2.0
// Change Done-when on a blocked split part of Needs you (panels/needs.js, which asks for it by name: DASH_APP.use):
// the owner writes the part's new Done-when items, one "- <text>" a line, and Change Done-when sends them as POST
// /control part <card id> amend <items> (`conveyor.sh part <card id> amend --done-when <file>`, which keeps the old
// items on an amend line of the card records). The part stays blocked: Retry, or Retry fresh where its row has it, then
// builds it against the new items. Items that the server would refuse are not sent, and the note under the box says
// why; the host's answer to a refusal shows there too, its parts in backticks as code spans.
(() => {
  'use strict';
  const MAX = 2500;  // the most characters the server takes (PART_DONE_WHEN, .claude/scripts/dashboard_server_base.py)
  const ITEM = /^- \S/;  // one item, as the server and partamend() (conveyor/lib/partwait.sh) read it
  // A character the server refuses in an item, as Python's isprintable() does (part_ok()): a tab, a CR or another
  // control or format character, and each space but the plain one (a no-break space that a paste brings, say).
  const UNPRINTABLE = /(?! )[\p{C}\p{Z}]/u;
  // A blank line, which the server skips: each character one that Python's isspace() takes (part_ok()'s strip()), but
  // U+001C to U+001F, which this check refuses by the line's number. Not trim(): it drops U+FEFF too, which the server
  // keeps and then refuses with no line named.
  const BLANK = /^[\t\n\v\f\r\x85\p{Zs}\p{Zl}\p{Zp}]*$/u;
  // Why the items x are not sent, or '' when they can be: no item, a line that is not one item, or too long.
  function whyNot(x) {
    const lines = x.split('\n').map((l, i) => [l, i + 1]).filter(([l]) => !BLANK.test(l));
    if (!lines.length) return 'write at least one item: a line that starts with a dash and a space';
    const bad = lines.find(([l]) => !ITEM.test(l) || UNPRINTABLE.test(l));
    if (bad) return `line ${bad[1]} is not one item: start it with a dash and a space, and use no tab and only plain spaces`;
    return x.length > MAX ? `the items have ${x.length} characters, more than ${MAX}` : '';
  }
  // Whether the split part c has the box: only when the snapshot gave it its place in the split (part {n, of}, the
  // snapshot's places(), conveyor/pylib/snapshot/cards.py) and it was not cut from a grown change (part.grown), as no
  // split line names one and partamendon() (conveyor/lib/partwait.sh) refuses it. A row with no part (one drawn from
  // the records while the snapshot is behind, fromRecords) cannot tell, so it has no box until a snapshot gives its part.
  function amendable(c) {
    const p = c && c.part;
    return !!p && typeof p === 'object' && Number.isInteger(p.n) && Number.isInteger(p.of) && p.grown !== true;
  }
  // The note after the items of part t changed: the buttons of its row that build it again (fresh: it has Retry fresh).
  const amendDone = (t, fresh) => `Done-when changed. ${fresh ? 'Retry or Retry fresh builds' : 'Retry builds'} ${t} against the new items.`;
  // The box for the blocked split part c, named t on the page; fresh: its row has Retry fresh (panels/needs.js hasFresh).
  function amendBox(c, t, ctx, fresh) {
    const h = ctx.h, box = h('div', 'answer part-amend'), note = h('p', 'answer-note');
    note.setAttribute('aria-live', 'polite');
    const items = h('textarea', 'field');
    items.rows = 3; items.maxLength = MAX; items.placeholder = '- <new Done-when item>';
    items.setAttribute('aria-label', `New Done-when items of ${t}, one a line`);
    const b = h('button', 'btn', 'Change Done-when');
    b.type = 'button';
    b.dataset.act = 'part-amend';
    b.addEventListener('click', () => {
      const why = typeof c.repo === 'string' && c.repo ? whyNot(items.value) : `the Board does not know which repository ${t} is in`;
      if (why) { note.textContent = `Not sent: ${why}.`; return; }
      b.disabled = true;
      note.textContent = 'Sending…';
      window.DASH_APP.controlSaid(ctx, { action: 'part', args: [c.card, 'amend', items.value], repo: c.repo })
        .then((r) => {
          b.disabled = false;
          // The host's refusal is drawn as a finding's text (app-text.js fill()): a part of it in backticks is a code span.
          note.textContent = r.ok ? amendDone(t, fresh) : '';
          if (!r.ok) window.DASH_APP.text.fill(note, `Not done: ${r.said}`, null, new Set(), 'declined');
        });
    });
    box.append(items, b, note);
    return box;
  }
  window.DASH_APP.part('needs-amend', () => ({ amendBox, amendable, whyNot, amendDone }));
})();
