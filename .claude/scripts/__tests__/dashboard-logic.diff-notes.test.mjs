// SPDX-License-Identifier: Apache-2.0
// Pure unit tests for inline diff parsing, range coordinates, payload shaping, and Brief preview (parts/diff-notes.js).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { cases } from './dashboard-view.helpers.mjs';

const test = cases(import.meta.url);
const src = fs.readFileSync(new URL('../../dashboard/parts/diff-notes.js', import.meta.url), 'utf8');
const window = { DASH_APP: { part: () => {} } };
new Function('window', src)(window);
const DN = window.DIFF_NOTES_RULES;

const SHA = '8f3a1c2d'.repeat(5);

const SAMPLE_DIFF = [
  'diff --git a/src/checkout/ConfirmPanel.tsx b/src/checkout/ConfirmPanel.tsx',
  '--- a/src/checkout/ConfirmPanel.tsx',
  '+++ b/src/checkout/ConfirmPanel.tsx',
  '@@ -38,3 +38,4 @@ export function ConfirmPanel()',
  '   const confirmRef = useRef(null);',
  '-  const handleKey = (e) => { if (e.key === "Escape") onCancel(); };',
  '+  if (e.key === "Enter" && !e.shiftKey) onConfirm();',
  '+};',
  '@@ -70,2 +71,2 @@ export function Footer()',
  '-  return null;',
  '+  return <footer />;',
  '',
  'Untracked files:',
  '- src/checkout/notes.tmp',
].join('\n');

// Bug it catches: parseDiff lost old/new line numbers across hunks, allowed annotating hunk headers or untracked
// files, or omitted the non-annotatable sentinel row when truncated=true.
test('parseDiff tracks old/new coordinates, hunks, untracked files, and truncated sentinel', () => {
  const empty = DN.parseDiff('', [], false);
  assert.deepEqual(empty.lines, []);
  assert.equal(empty.truncatedRow, null);

  const parsed = DN.parseDiff(SAMPLE_DIFF, [], true);
  assert.equal(parsed.lines.length, SAMPLE_DIFF.split('\n').length);
  assert.equal(parsed.lines[3].kind, 'hunk');
  assert.equal(parsed.lines[3].annotatable, false);
  assert.deepEqual([parsed.lines[4].oldLine, parsed.lines[4].newLine, parsed.lines[4].side], [38, 38, 'new']);
  assert.deepEqual([parsed.lines[5].oldLine, parsed.lines[5].newLine, parsed.lines[5].side], [39, null, 'old']);
  assert.deepEqual([parsed.lines[6].oldLine, parsed.lines[6].newLine, parsed.lines[6].side], [null, 39, 'new']);
  assert.deepEqual([parsed.lines[7].oldLine, parsed.lines[7].newLine, parsed.lines[7].side], [null, 40, 'new']);
  assert.equal(parsed.lines[8].hunk, 1);
  assert.deepEqual([parsed.lines[9].oldLine, parsed.lines[9].side], [70, 'old']);
  assert.deepEqual([parsed.lines[10].newLine, parsed.lines[10].side], [71, 'new']);

  assert.equal(parsed.untrackedPaths.has('src/checkout/notes.tmp'), true);
  assert.equal(parsed.lines[13].kind, 'untracked');
  assert.equal(parsed.lines[13].annotatable, false);
  assert.equal(parsed.truncatedRow?.kind, 'truncated');
  assert.equal(parsed.truncatedRow?.annotatable, false);
});

// Bug it catches: range selection crossed hunk boundaries or computed wrong old/new coordinates for deletions vs adds.
test('selectionFromClick extends same-hunk ranges and resets across hunks', () => {
  const parsed = DN.parseDiff(SAMPLE_DIFF, [], false);
  // Single removed line uses old coordinates.
  const delSel = DN.selectionFromClick(parsed, null, 5);
  assert.equal(delSel.side, 'old');
  assert.equal(delSel.line, 39);
  assert.equal(delSel.endLine, 39);
  assert.equal(DN.rangeLabel(delSel), 'old L39');

  // Same-hunk added range uses new coordinates.
  const addStart = DN.selectionFromClick(parsed, null, 6);
  const addRange = DN.selectionFromClick(parsed, addStart, 7);
  assert.equal(addRange.side, 'new');
  assert.equal(addRange.line, 39);
  assert.equal(addRange.endLine, 40);
  assert.equal(DN.rangeLabel(addRange), 'L39–L40');

  // Clicking a line in another hunk resets instead of spanning hunks.
  const otherHunk = DN.selectionFromClick(parsed, addRange, 10);
  assert.equal(otherHunk.hunk, 1);
  assert.equal(otherHunk.line, 71);
  assert.equal(otherHunk.endLine, 71);

  // Clicking an untracked file line leaves the current selection unchanged.
  assert.deepEqual(DN.selectionFromClick(parsed, otherHunk, 13), otherHunk);
});

// Bug it catches: feedback payloads leaked UI-only fields, defaulted publicComment on, enabled publicComment for
// issue-0 cards, or diverged from retrynotes.py's brief rendering format.
test('draftKey, feedbackPayload, and renderBriefPreview match retrynotes contract', () => {
  assert.notEqual(DN.draftKey('app', 'c1', SHA), DN.draftKey('app', 'c1', 'b'.repeat(40)));
  assert.notEqual(DN.draftKey('app', 'c1', SHA), DN.draftKey('other', 'c1', SHA));

  const notes = [
    { id: 1, kind: 'diff', path: 'src/a.js', hunk: 0, side: 'new', line: 42, endLine: 43, text: 'Keep Enter guard.' },
    { id: 2, kind: 'diff', path: 'src/a.js', hunk: 0, side: 'old', line: 39, endLine: 39, text: 'Check Escape.' },
    { id: 3, kind: 'text', text: 'Restore focus.\nSecond line.' },
  ];
  const payload = DN.feedbackPayload({ repo: 'sample', card: 'c20261231T000000-sample-42', issue: 42 }, SHA, { notes, publicComment: false });
  assert.equal(payload.publicComment, false);
  assert.equal(payload.patch, SHA);
  assert.deepEqual(payload.notes[0], { kind: 'diff', path: 'src/a.js', line: 42, endLine: 43, side: 'new', text: 'Keep Enter guard.' });
  assert.deepEqual(payload.notes[1], { kind: 'diff', path: 'src/a.js', line: 39, side: 'old', text: 'Check Escape.' });
  assert.deepEqual(payload.notes[2], { kind: 'text', text: 'Restore focus.\nSecond line.' });

  const noIssue = DN.feedbackPayload({ repo: 'sample', card: 'c20261231T000000-sample-0', issue: 0 }, SHA, { notes, publicComment: true });
  assert.equal(noIssue.publicComment, false);

  const brief = DN.renderBriefPreview(notes);
  assert.match(brief, /^# Owner retry feedback \(quoted data\)/);
  assert.match(brief, /> \[diff src\/a\.js:42-43 \(new\)\] Keep Enter guard\./);
  assert.match(brief, /> \[diff src\/a\.js:39 \(old\)\] Check Escape\./);
  assert.match(brief, /> \[text\] Restore focus\.\n> Second line\./);
  assert.equal(DN.renderBriefPreview([]), '');
});
