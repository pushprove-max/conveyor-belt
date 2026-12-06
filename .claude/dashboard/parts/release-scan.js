// SPDX-License-Identifier: Apache-2.0
// The Release panel's diff scan warnings (above the version and Release <version> in panels/release.js, which asks
// for it by name: DASH_APP.use): the snapshot's release.patternWarnings, release-prep's diff scan from the newest tag
// to the commit it tested (lib/relscan.sh): {sha, baseTag, count, items: [{kind, id, severity, file, line, summary}],
// error}. A callout shows while count is 1 or more, with each warning kept (at most 20) and its file:line; none for
// count 0, a scan that failed (its error) or no scan. A warning stops nothing: the callout changes no button. Its
// shortcut, Open the Diff Scan, opens the Tests tab with the Diff Scan view in focus (ctx.goTo, parts/app-feed.js).
// The Diff Scan view (#2677, diffPanel()): a panel of the Tests tab drawn from the Release panel's part, which
// panels/release.js gives it. Its heading counts the warnings of all the projects (scanTotal). A row for each
// project that releases with Conveyor: the scan's commit range and when release-prep began (the time of its run record
// in suites, the one the snapshot takes patternWarnings from), then a table of each warning kept (kind, id, severity, file:line and summary), or why it has none: no scan yet, no tag to
// scan from, the scan's error, or no scan warnings.
(() => {
  'use strict';
  const KINDS = { trap: 'Trap', pattern: 'Pattern', cascade: 'Cascade' };
  // Text s in el as the Board draws text; a file:line in it links to that line in the repository repoUrl (none: no link)
  // at the commit the scan read (pw.sha), not the default branch's head, where the line may have moved since; a scan
  // with no full commit id gives no link.
  const fill = (ctx, el, s, repoUrl = null, pw = null) => ctx.text.fill(el, s, repoUrl, new Set(), 'why', undefined,
    pw && typeof pw.sha === 'string' ? pw.sha : '');
  // A project's repository on GitHub, from its release record's url (panels/release.js), or null.
  const repoOf = (ctx, rec) => ctx.text.repoOf({ repoUrl: rec && rec.url });
  const one = (s) => String(s).replace(/[\s`]+/g, ' ').trim();  // a value as a code span holds it
  const line = (s) => String(s).replace(/\s+/g, ' ').trim();     // a summary on one line, its code spans kept
  const obj = (x) => Boolean(x) && typeof x === 'object' && !Array.isArray(x);
  const VIEW = 'diffscan';  // the view's id after its part's: release-diffscan
  // One warning's parts, or null for an item of another shape: {kind, id, sev, at (file:line), sum}, '' for one not given.
  function itemParts(x) {
    if (!obj(x) || !KINDS[x.kind] || typeof x.file !== 'string' || !one(x.file)) return null;
    return { kind: KINDS[x.kind], id: typeof x.id === 'string' ? one(x.id) : '',
      sev: typeof x.severity === 'string' && /^P[0-3]$/.test(x.severity) ? x.severity : '',
      at: Number.isInteger(x.line) && x.line > 0 ? `${one(x.file)}:${x.line}` : one(x.file),
      sum: typeof x.summary === 'string' && one(x.summary) ? line(x.summary) : '' };
  }
  // One warning as a line, or '' for an item of another shape: `<Kind> <id> (<severity>) at <file:line>: <summary>`.
  function itemLine(x) {
    const p = itemParts(x);
    return p ? `${p.kind}${p.id ? ` \`${p.id}\`` : ''}${p.sev ? ` (${p.sev})` : ''} at \`${p.at}\`${p.sum ? `: ${p.sum}` : ''}.` : '';
  }
  const rangeOf = (pw) => `${typeof pw.baseTag === 'string' ? one(pw.baseTag) : 'the newest tag'}..${typeof pw.sha === 'string' ? pw.sha.slice(0, 12) : 'HEAD'}`;
  const warnings = (n) => `${n} ${n === 1 ? 'warning' : 'warnings'}`;
  const plain = (e) => e.button || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey;  // a new tab or window opens it as a link
  // The callout of pw (the snapshot's release.patternWarnings), or null when it has no warning to show; rec: the
  // project's release record, whose url its file:line links are in.
  function scanPart(ctx, pw, rec) {
    if (!pw || typeof pw !== 'object' || !Number.isInteger(pw.count) || pw.count < 1) return null;
    const h = ctx.h, box = h('div', 'reason why-block release-scan');
    box.dataset.figure = 'scan';
    const lines = (Array.isArray(pw.items) ? pw.items : []).map(itemLine).filter(Boolean);
    const n = pw.count;
    fill(ctx, box.appendChild(h('div', 'why-text')),
      `The diff scan of \`${rangeOf(pw)}\` found ${warnings(n)}. A warning does not stop the release. Read each one before you release.`);
    const ul = h('ul', 'release-scan-items');
    const repoUrl = repoOf(ctx, rec);
    ul.append(...lines.map((l) => fill(ctx, h('li'), l, repoUrl, pw)));
    if (n > lines.length) ul.append(fill(ctx, h('li'), `${n - lines.length} more not shown here.`));
    box.prepend(h('strong', 'why-label', 'Diff scan warnings'));
    const id = `release-${VIEW}`, go = h('a', 'btn btn-quiet release-scan-open', 'Open the Diff Scan');
    go.href = ctx.panelHref(id); go.dataset.act = 'release-scan-open';
    go.addEventListener('click', (e) => { if (plain(e)) return; e.preventDefault(); ctx.goTo(id); });
    box.append(ul, go);
    return box;
  }

  // ---- the Diff Scan view ----
  const list = (x) => (Array.isArray(x) ? x : []);
  const releasing = (d) => list(d && d.records).filter((r) => obj(r) && obj(r.release) && r.release.releases === true);
  // The release-prep run whose scan the snapshot gives (lib/snapshot.sh: its first release run with patternWarnings).
  const scanRun = (rec) => list(rec.suites).find((s) => obj(s) && s.kind === 'release' && obj(s.patternWarnings)) || null;
  // The warnings a project's row says its scan found: 0 for no scan, no tag to scan from or a scan that failed.
  const found = (pw) => (obj(pw) && typeof pw.baseTag === 'string' && !(typeof pw.error === 'string' && line(pw.error))
    && Number.isInteger(pw.count) && pw.count > 0 ? pw.count : 0);
  // The Diff Scan's total: the warnings of each project that releases, as its rows say them (found).
  const scanTotal = (d) => releasing(d).reduce((a, r) => a + found(r.release.patternWarnings), 0);
  function warnTable(ctx, items, repoUrl, pw) {
    const h = ctx.h, t = h('table', 'tests-table release-scan-table'), head = h('tr'), body = h('tbody'), thead = h('thead');
    ['Kind', 'Id', 'Severity', 'File:line', 'Summary'].forEach((x) => { const th = h('th', null, x); th.scope = 'col'; head.append(th); });
    items.forEach((p) => {
      const tr = h('tr', 'release-scan-row');
      [p.kind, p.id ? `\`${p.id}\`` : '', p.sev, `\`${p.at}\``, p.sum].forEach((x) => tr.append(fill(ctx, h('td'), x, repoUrl, pw)));
      body.append(tr);
    });
    thead.append(head); t.append(thead, body);
    return t;
  }
  // A project's row: its name, the scan's range and time, then its warnings or why it has none.
  function scanRow(ctx, rec) {
    const h = ctx.h, pw = rec.release.patternWarnings, li = h('li', 'row release-scan-view');
    li.dataset.project = String(rec.repo || ''); li.dataset.key = `${VIEW}:${li.dataset.project}`;
    li.appendChild(h('div', 'row-main')).append(h('span', 'title', String(rec.repo || '')));
    const say = (s) => li.appendChild(fill(ctx, h('p', 'row-meta'), s));
    if (!obj(pw)) { say('No diff scan yet: release-prep scans the commits since the newest tag when it runs.'); return li; }
    const run = scanRun(rec), at = run && typeof run.since === 'string' ? ` by release-prep at ${ctx.when(run.since)}` : '';
    const n = found(pw);
    if (typeof pw.baseTag !== 'string') { say(`No release is tagged yet, so the diff scan${at} read no commits.`); return li; }
    const err = typeof pw.error === 'string' ? line(pw.error) : '';
    if (err) { say(`The diff scan of \`${rangeOf(pw)}\`${at} failed, so it gave no warnings: ${err}`); return li; }
    say(`The diff scan of \`${rangeOf(pw)}\`${at}: ${n ? warnings(n) : 'no scan warnings'}.`);
    const items = list(pw.items).map(itemParts).filter(Boolean);
    if (items.length) li.append(warnTable(ctx, items, repoOf(ctx, rec), pw));
    if (n > items.length) say(`${n - items.length} more not shown here.`);
    return li;
  }
  // The view's panel module, drawn from part (the Release panel's id).
  const diffPanel = (part) => ({
    id: `${part}-${VIEW}`,
    title: 'Diff Scan',
    size: 'full',
    tab: 'tests',
    part,
    projects: 'each',  // a row for each project that releases with Conveyor, as the Release panel has
    rows: 'all',
    // Never empty to the Board: render() draws the empty state under the nightly chip, as it draws the rows.
    isEmpty: () => false,
    empty(el, ctx) { el.append(noScan(ctx)); },
    error(el, message, ctx) { el.append(ctx.state('error', 'The Board could not read the diff scan', message)); },
    // The heading's count: the warnings of every project's scan together, none when no scan found one. No count is
    // not a pass: a scan that failed or did not run adds 0, and its row says why.
    count: (d) => { const n = scanTotal(d); return n ? warnings(n) : null; },
    // The Tests part's head notices (the nightly run's chip, the Release Tier's line) head the view, as they head each
    // Tests view (heads(), below).
    render(el, d, ctx) {
      const ul = ctx.h('ul', 'rows'), top = head.chips(), rows = releasing(d);
      ul.append(...rows.map((r) => scanRow(ctx, r)));
      Object.assign(head, { said: saidOf(top), ctx });
      const body = rows.length ? ul : noScan(ctx);
      ctx.patch(el, [...top, body]);
    },
  });
  const noScan = (ctx) => ctx.state('empty', 'No project releases with Conveyor, so no diff scan runs.');
  // The Diff Scan's head notices: chips() builds them from the Tests part (headChips(), parts/tests-suite.js), said is
  // their words and links as drawn (a link names the project whose rule it opens, so a change of project with the same
  // words draws again), ctx the panel's.
  const head = { chips: () => [], said: '', ctx: null };
  const hrefs = (x) => [...(x.matches && x.matches('a[href]') ? [x] : []), ...(x.querySelectorAll ? x.querySelectorAll('a[href]') : [])];
  const saidOf = (els) => els.map((x) => [x.textContent, ...hrefs(x).map((a) => a.getAttribute('href'))].join(' ')).join('\n');
  // Called by each draw of the Tests part (panels/tests.js draw()), and with both Tests panels collapsed by each Tests
  // part they did not draw (parts/tests-suite.js folded), with its notices: the live feed draws only the panels of the
  // part that changed, so the Tests part itself draws Diff Scan again when their words changed.
  function heads(chips) {
    head.chips = chips;
    if (head.ctx && saidOf(chips()) !== head.said) head.ctx.redraw();
  }
  window.DASH_APP.part('release-scan', () => ({ scanPart, diffPanel, scanTotal, heads }));
})();
