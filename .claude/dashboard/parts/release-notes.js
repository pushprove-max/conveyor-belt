// SPDX-License-Identifier: Apache-2.0
// The Release panel's notes part (#release-notes, under step 1 of panels/release.js, which asks for it by name:
// DASH_APP.use): the release notes of the version in the field, read from the build machine (GET release-notes?repo=…
// &version=…, .claude/scripts/dashboard_server_pages.py): the draft saved in the state folder, else
// docs/releases/<version>.md on main. Edit reads them again and opens them in a text box, with an Edit | Preview switch
// (Preview shows the box's text as the notes show); Save and check sends the text (POST release-notes), which
// replaces <version>.md in the state folder, the one file the release writes into its release commit; Cancel drops the
// edit. The release notes style check runs on each Save, and its findings show under the box while it holds the text
// saved: they never stop the Save (the release checks the style again, release-prep.sh).
(() => {
  'use strict';
  const read = new Map();   // `<repo> <version> <draft|main>` -> {state: reading | read | failed, text, said}, read once a page
  const edits = new Map();  // `<repo> <version>` -> the text in the open box, kept through a redraw
  const saves = new Map();  // `<repo> <version>` -> the last Save: {state: saving | saved | refused, said, findings, checked, text}
  const modes = new Map();  // `<repo> <version>` -> 'preview' while the open box shows as a preview (else Edit)
  // `<repo> <version>` -> the id of the box's open (Edit), its data-edit: a box opened again after Cancel is a new field
  // to the reload guard (parts/app-feed.js), not the one the owner typed in before.
  const opens = new Map();
  let opened = 0;
  const NO_ANSWER = 'the build machine did not answer. Make sure that it is on. Then try again';
  // The text as the server saves it: line ends made \n, with one at its end.
  const asSaved = (t) => { const s = String(t).replace(/\r\n?/g, '\n'); return s.endsWith('\n') ? s : `${s}\n`; };
  const fill = (ctx, el, s) => ctx.text.fill(el, s, null, new Set(), 'notes');

  // open: Edit's read, which opens the box with the text read (another tab may have saved since the notes were shown).
  function load(ctx, repo, v, key, open = false) {
    read.set(key, { state: 'reading' });
    window.fetch(`release-notes?repo=${encodeURIComponent(repo)}&version=${encodeURIComponent(v)}`)
      .then((r) => (r.ok ? r.json() : r.text().then((t) => { throw new Error(String(t).trim() || `the Board answered ${r.status}`); })))
      .then((j) => {
        const ok = j && typeof j.text === 'string' && ['draft', 'main', 'none'].includes(j.source);
        read.set(key, ok ? { state: 'read', text: j.text } : { state: 'failed', said: 'the Board gave no notes' });
        if (ok && open) { edits.set(`${repo} ${v}`, j.text); opens.set(`${repo} ${v}`, String(opened += 1)); }
      },
      (e) => read.set(key, { state: 'failed', said: (e && e.message) || NO_ANSWER }))
      .then(() => ctx.redraw());
  }

  function send(ctx, repo, v, text) {
    const at = `${repo} ${v}`;
    saves.set(at, { state: 'saving' }); ctx.redraw();
    ctx.post('release-notes', { repo, version: v, text })
      .then((r) => (r.ok ? r.json().then((j) => {
        // The text saved is the version's draft now, whichever file the panel showed before.
        const kept = { state: 'read', text: asSaved(text) };
        read.set(`${at} draft`, kept); read.set(`${at} main`, kept);
        edits.delete(at); modes.delete(at);
        saves.set(at, { state: 'saved', findings: (Array.isArray(j.findings) ? j.findings : []).map(String), checked: j.checked !== false, text: kept.text });
      }) : r.text().then((t) => saves.set(at, { state: 'refused', said: String(t).trim() ? ctx.refusal(String(t).trim()) : `the build machine answered ${r.status}` }))),
      () => saves.set(at, { state: 'refused', said: NO_ANSWER }))
      .catch(() => saves.set(at, { state: 'refused', said: 'the Board could not read the answer. Open the notes again to see what is saved' }))
      .then(() => ctx.redraw());
  }

  // The notes as text: a heading line (#) in bold, a "- " line an item of a list, any other line a paragraph.
  function shown(h, ctx, text) {
    const box = h('div', 'release-notes-text');
    let ul = null;
    for (const line of String(text).split('\n').map((l) => l.trim())) {
      const head = /^#{1,6}\s+(.*)$/.exec(line), item = /^[-*]\s+(.*)$/.exec(line);
      if (item) {
        if (!ul) { ul = h('ul', 'release-notes-list'); box.append(ul); }
        ul.append(fill(ctx, h('li'), item[1]));
      } else {
        ul = null;
        if (line) box.append(fill(ctx, h(head ? 'h4' : 'p', head ? 'release-notes-head' : null), head ? head[1] : line));
      }
    }
    if (!box.childNodes.length) box.append(h('p', 'row-meta', 'The notes are empty.'));
    return box;
  }

  // What the last Save did, under the box: the style check's findings of the text saved, or why it was not saved.
  // text: the text shown now (the box's, else the notes read). The findings are of the text saved: when the text
  // shown is another (the owner typed, or Edit read another tab's Save), they are not shown.
  function saidEl(h, ctx, sv, text) {
    const box = h('div', 'release-notes-check');
    box.setAttribute('role', 'status');
    if (sv.state === 'saving') { box.append(h('p', 'row-meta', 'Saving…')); return box; }
    if (sv.state === 'refused') { box.append(fill(ctx, h('p', 'warn-note'), `Not saved: ${sv.said}`)); return box; }
    if (asSaved(text) !== sv.text) { box.append(h('p', 'row-meta', 'The text changed after the last Save. Save and check runs the style check again.')); return box; }
    const n = sv.findings.length;
    box.append(h('p', 'row-meta', !sv.checked ? 'Saved. The style check did not run.'
      : n ? `Saved. The style check found ${n} ${n === 1 ? 'break' : 'breaks'} of the notes style. The release refuses notes that break it: edit them before you release.`
        : 'Saved. The style check found nothing.'));
    if (n) {
      const ul = h('ul', 'release-notes-findings');
      sv.findings.forEach((f) => { const li = fill(ctx, h('li', 'why-block'), f); li.dataset.by = 'code'; ul.append(li); });
      box.append(ul);
    }
    return box;
  }

  const button = (h, label, act, title) => { const b = h('button', 'btn', label); b.type = 'button'; b.dataset.act = act; b.title = title; return b; };

  // The open box's Edit | Preview switch: one pressed at a time, Edit at each open of the box.
  function modeSwitch(h, ctx, at, preview) {
    const seg = h('div', 'seg');
    seg.setAttribute('role', 'group'); seg.setAttribute('aria-label', 'Release notes mode');
    for (const [mode, label, title] of [['edit', 'Edit', 'Show the text box.'], ['preview', 'Preview', 'Show the text in the box as the notes show.']]) {
      const b = h('button', null, label);
      b.type = 'button'; b.dataset.act = `notes-mode-${mode}`; b.title = title;
      b.setAttribute('aria-pressed', String(preview === (mode === 'preview')));
      b.addEventListener('click', () => { if (mode === 'preview') modes.set(at, mode); else modes.delete(at); ctx.redraw(); });
      seg.append(b);
    }
    return seg;
  }

  // The part for version v of repo; drafted: the snapshot names a draft of v in the state folder (else the notes are
  // main's docs/releases/<v>.md). The notes are read once for each, so a draft that comes is read again.
  function notesPart(ctx, repo, v, drafted) {
    const h = ctx.h, at = `${repo} ${v}`, key = `${at} ${drafted ? 'draft' : 'main'}`, part = h('div', 'release-notes');
    part.dataset.figure = 'release-notes';
    if (!read.has(key)) load(ctx, repo, v, key);
    const got = read.get(key), sv = saves.get(at);
    if (got.state === 'reading') { part.append(h('p', 'row-meta', 'Reading the notes…')); return part; }
    if (got.state === 'failed') {
      const again = button(h, 'Read again', 'notes-read', 'Read the notes from the build machine again.');
      again.addEventListener('click', () => { read.delete(key); ctx.redraw(); });
      part.append(fill(ctx, h('p', 'warn-note'), `The Board could not read the notes: ${got.said}`), again);
      return part;
    }
    // said: the line of the last Save, which the open box replaces as the owner types.
    const said = sv ? saidEl(h, ctx, sv, edits.has(at) ? edits.get(at) : got.text) : null;
    if (edits.has(at)) part.append(...editEls(ctx, repo, v, sv));
    else {
      const acts = h('div', 'release-notes-acts'), edit = button(h, 'Edit', 'notes-edit', 'Open the notes in a text box.');
      edit.addEventListener('click', () => { modes.delete(at); load(ctx, repo, v, key, true); ctx.redraw(); });
      acts.append(edit);
      part.append(shown(h, ctx, got.text), acts);
    }
    if (said) part.append(said);
    return part;
  }

  // The open box of version v of repo, with its Edit | Preview switch, Save and check, and Cancel. sv: the last Save.
  function editEls(ctx, repo, v, sv) {
    const h = ctx.h, at = `${repo} ${v}`, acts = h('div', 'release-notes-acts');
    const box = h('textarea', 'field release-notes-edit');
    // The label names the project: a new copy of the page knows a typed box by its label (parts/app-feed.js), and
    // two projects can be at one version.
    box.value = edits.get(at); box.setAttribute('aria-label', `Release notes of ${repo} ${v}`);
    // Cleared, it is still an edit: a new copy of the page waits for it (parts/app-feed.js). Its value is the open's id.
    box.dataset.edit = opens.get(at) || '0';
    // As the owner types, the line of the last Save says whether its findings are of the text in the box. The line is
    // found on the page at each input: a redraw in place keeps the page's nodes, not the ones this draw made
    // (ctx.patch, parts/app-parts.js), and box.closest reads the box on the page.
    box.addEventListener('input', () => {
      edits.set(at, box.value);
      const part = box.closest('[data-figure="release-notes"]'), was = part && part.querySelector(':scope > .release-notes-check');
      const now = was && sv && saidEl(h, ctx, sv, box.value);
      if (now && now.textContent !== was.textContent) was.replaceWith(now);
    });
    // Preview shows the text in the box as the panel shows notes. The box stays in the page, hidden, so a new copy of
    // the page still waits for the edit (parts/app-feed.js, busy()), and Save sends its text.
    const preview = modes.get(at) === 'preview';
    box.hidden = preview;
    const saving = !!sv && sv.state === 'saving';
    const save = button(h, 'Save and check', 'notes-save', `Save the notes as ${v}.md in the state folder, and run the style check on them. The release writes them into its release commit.`);
    const cancel = button(h, 'Cancel', 'notes-cancel', 'Close the box. The edit is not saved.');
    save.disabled = saving; cancel.disabled = saving; box.readOnly = saving;
    save.addEventListener('click', () => { if (!(saves.get(at) && saves.get(at).state === 'saving')) send(ctx, repo, v, box.value); });
    cancel.addEventListener('click', () => {
      edits.delete(at); modes.delete(at);
      if (saves.get(at) && saves.get(at).state === 'refused') saves.delete(at);
      ctx.redraw();
    });
    acts.append(save, cancel);
    return [modeSwitch(h, ctx, at, preview), box, ...(preview ? [shown(h, ctx, box.value)] : []), acts];
  }
  window.DASH_APP.part('release-notes', () => ({ notesPart }));
})();
