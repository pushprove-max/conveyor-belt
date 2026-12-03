// SPDX-License-Identifier: Apache-2.0
// The Release panel's diff scan warnings (above the version and Release <version> in panels/release.js, which asks
// for it by name: DASH_APP.use): the snapshot's release.patternWarnings, release-prep's diff scan from the newest tag
// to the commit it tested (lib/relscan.sh): {sha, baseTag, count, items: [{kind, id, severity, file, line, summary}],
// error}. A callout shows while count is 1 or more, with each warning kept (at most 20) and its file:line; none for
// count 0, a scan that failed (its error) or no scan. A warning stops nothing: the callout changes no button. It has
// no shortcut to a Diff Scan view, by the owner's choice: the Board has no such view yet.
(() => {
  'use strict';
  const KINDS = { trap: 'Trap', pattern: 'Pattern', cascade: 'Cascade' };
  const fill = (ctx, el, s) => ctx.text.fill(el, s, null, new Set(), 'why');
  const one = (s) => String(s).replace(/[\s`]+/g, ' ').trim();  // a value as a code span holds it
  const line = (s) => String(s).replace(/\s+/g, ' ').trim();     // a summary on one line, its code spans kept
  // One warning as a line, or '' for an item of another shape: `<Kind> <id> (<severity>) at <file:line>: <summary>`.
  function itemLine(x) {
    if (!x || typeof x !== 'object' || !KINDS[x.kind] || typeof x.file !== 'string' || !one(x.file)) return '';
    const at = Number.isInteger(x.line) && x.line > 0 ? `${one(x.file)}:${x.line}` : one(x.file);
    const id = typeof x.id === 'string' && one(x.id) ? ` \`${one(x.id)}\`` : '';
    const sev = typeof x.severity === 'string' && /^P[0-3]$/.test(x.severity) ? ` (${x.severity})` : '';
    const sum = typeof x.summary === 'string' && one(x.summary) ? `: ${line(x.summary)}` : '';
    return `${KINDS[x.kind]}${id}${sev} at \`${at}\`${sum}.`;
  }
  // The callout of pw (the snapshot's release.patternWarnings), or null when it has no warning to show.
  function scanPart(ctx, pw) {
    if (!pw || typeof pw !== 'object' || !Number.isInteger(pw.count) || pw.count < 1) return null;
    const h = ctx.h, box = h('div', 'reason why-block release-scan');
    box.dataset.figure = 'scan';
    const lines = (Array.isArray(pw.items) ? pw.items : []).map(itemLine).filter(Boolean);
    const range = `${typeof pw.baseTag === 'string' ? one(pw.baseTag) : 'the newest tag'}..${typeof pw.sha === 'string' ? pw.sha.slice(0, 12) : 'HEAD'}`;
    const n = pw.count;
    fill(ctx, box.appendChild(h('div', 'why-text')),
      `The diff scan of \`${range}\` found ${n} ${n === 1 ? 'warning' : 'warnings'}. A warning does not stop the release. Read each one before you release.`);
    const ul = h('ul', 'release-scan-items');
    ul.append(...lines.map((l) => fill(ctx, h('li'), l)));
    if (n > lines.length) ul.append(fill(ctx, h('li'), `${n - lines.length} more not shown here.`));
    box.prepend(h('strong', 'why-label', 'Diff scan warnings'));
    box.append(ul);
    return box;
  }
  window.DASH_APP.part('release-scan', () => ({ scanPart }));
})();
