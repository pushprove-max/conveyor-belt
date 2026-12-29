// SPDX-License-Identifier: Apache-2.0
// The Declined panel's rules as the Board reads them (panels/declined.js expired, nextLeave, indexOf, near, refSig,
// leadPlace), called with plain data and parts/app-text.js's real text helpers.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const read = (rel) => readFileSync(new URL(`../../dashboard/${rel}`, import.meta.url), 'utf8');
const parts = {}, noop = () => {};
const el = (tag, cls, text) => ({ tag, cls, text, kids: [], dataset: {}, append(...x) { this.kids.push(...x); } });
const num = (v) => typeof v === 'number' && Number.isFinite(v);
const app = { h: el, bind: (f) => f(), findingText: {}, num, tagged: (s, lead, text) => text(s) };
const ctx = {
  window: {
    DASH_APP: {
      core: (fn) => Object.assign(app, fn(app)),
      get text() { return app.findingText; },
      part: (name, fn) => { parts[name] = fn; },
      panel: noop,
      use: () => ({}),
    },
    sessionStorage: { getItem: () => null, setItem() {} },
  },
};
vm.runInNewContext(read('parts/app-text.js'), ctx);
vm.runInNewContext(read('panels/declined.js'), ctx);
const { shown, expired, nextLeave, indexOf, near, refSig, leadPlace } = parts['declined-rules']();

test('Open drops non-findings only when priority, file and line are all absent', () => {
  const why = 'This line is preamble prose, not a defect.';
  const lines = ['I traced both fixes.', '**Confirmations**', '[P3] Claim.', 'See `src/a.js`.', 'Line 17 fails.', 'Claim.']
    .map((finding, i) => ({ finding, why: i === 1 ? 'Not a finding.' : i === 5 ? 'Out of scope.' : why }));
  assert.deepEqual(shown({ lines }, T), lines.slice(2));
});
test('an unapproved mark before the ID must not hide the declined finding location', () => {
  assert.equal(leadPlace('[P1] [visible-unapproved] [E3] a.txt:2 Table omits this.'), 'a.txt:2');
});

const DAY = 86400000, T = Date.parse('2026-11-09T17:00:00Z');
const REPO = 'https://github.com/example/sample';
const at = (ms) => ({ time: new Date(ms).toISOString() });
const rec = (id, ms, finding, extra = {}) => ({
  repo: 'sample', repoUrl: REPO, id, time: typeof ms === 'number' ? new Date(ms).toISOString() : ms,
  card: `c-${id}`, issue: 63, name: null, finding, by: 'judge', why: 'not now', ...extra,
});

// Bug it catches: the rule read the page's clock itself, so whether a line was still open could not be told for a
// time given, and a line that leaves at a set time was not found before it left.
test('expired and nextLeave: a line leaves 7 days after its time, and the next to leave is the soonest still in', () => {
  assert.equal(expired(at(T - 7 * DAY), T), true, 'at 7 days it has left');
  assert.equal(expired(at(T - 7 * DAY + 1), T), false, 'a millisecond before, it is in');
  assert.equal(expired({ time: 'not a time' }, T), false, 'a line with no readable time stays');
  assert.equal(nextLeave([at(T - DAY), at(T - 6 * DAY), at(T - 8 * DAY), { time: null }], T), T + DAY, 'the soonest of the lines still in');
  assert.equal(nextLeave([at(T - 8 * DAY)], T), null, 'none left to leave');
});

// Bug it catches (#3640): indexOf rebuilt its per-repo index on every render of the same (lines, rest), and leadPlace
// failed to match leading severity/tag prefixes or accepted line ranges / trailing word chars.
test('indexOf memoization and leadPlace: reuses index for same (lines, rest) and parses only exact leading file:line', () => {
  const lines = [rec('d1', T, '[P1] src/a.js:10 First.')], rest = [rec('d0', T - 1000, '[P2] src/b.js:20 Old.')];
  const ix1 = indexOf(lines, rest);
  assert.equal(indexOf(lines, rest), ix1, 'same (lines, rest) reuses cached index');
  assert.notEqual(indexOf(lines.slice(), rest), ix1, 'new lines array invalidates cache');
  const ixNoRest = indexOf(lines, undefined);
  assert.equal(indexOf(lines), ixNoRest, 'absent rest normalizes to the same cached index');
  assert.notEqual(indexOf(lines, rest), ixNoRest, 'new rest array invalidates cache');

  assert.equal(leadPlace('[P0] a.js:1 Claim.'), 'a.js:1');
  assert.equal(leadPlace('[P2] [E1] [cleanup] src/a.js:42: Claim.'), 'src/a.js:42');
  assert.equal(leadPlace('[P1][F2] lib/x_y.sh:7 Claim.'), 'lib/x_y.sh:7');
  assert.equal(leadPlace('[P1] src/a.js:42-50 Range with hyphen.'), null, 'rejects ASCII hyphen range');
  assert.equal(leadPlace('[P1] src/a.js:42–50 Range with en-dash.'), null, 'rejects en-dash range');
  assert.equal(leadPlace('[P1] src/a.js:42x Trailing word char.'), null, 'rejects trailing word char');
  assert.equal(leadPlace('src/a.js:42 Missing severity.'), null, 'rejects missing [P<n>]');
});

// Bug it catches (#3640): indexing by leading file:line dropped equal-timestamp entries, leaked newer/other-repo/same-key
// or invalid-date entries, collapsed duplicate locations, or lost known paths from other findings.
test('near and atPlace: preserves timestamp, invalid-date, same-key, project, duplicate-location and known-path rules', () => {
  const target = rec('cur', T, '[P1] src/cur.js:5 Current.', { why: 'Repeats `target.js:10` and `short.sh:9`.' });
  const eq1 = rec('eq1', T, '[P1] [E1] src/target.js:10 Equal-time first. Proof: more.');
  const eq2 = rec('eq2', T, '[P2] [cleanup] src/target.js:10 Equal-time second.');
  const older = rec('old', T - 5000, '[P3] src/target.js:10 Older dup. Also cites lib/short.sh:9.');
  const ranged = rec('rng', T - 1000, '[P1] src/target.js:10-12 Range must not match.');
  const newer = rec('new', T + 5000, '[P1] src/target.js:10 Newer must not match. Mentions future/only.js:1.');
  const badDate = rec('bad', 'not-a-date', '[P1] src/target.js:10 Invalid date. Mentions bad/only.js:1.');
  const otherRepo = rec('oth', T - 1000, '[P1] src/target.js:10 Other repo. Mentions other/only.js:1.', { repo: 'widget' });
  const dupKey = rec('cur', T - 1000, '[P1] src/target.js:10 Same key must be excluded. Mentions samekey/only.js:1.');

  const ix = indexOf([target, eq1, eq2, newer, badDate, otherRepo], [older, ranged, dupKey]);
  const ns = near(target, ix);
  assert.deepEqual(Array.from(ns.atPlace('src/target.js:10'), (e) => e.y.id), ['eq1', 'eq2', 'old'],
    'keeps equal-time in pool order + older duplicates, excludes self/newer/range/bad-date/other-repo');
  assert.equal(ns.known.has('lib/short.sh'), true, 'includes path from older finding');
  assert.equal(ns.known.has('future/only.js'), false, 'excludes path from newer finding');
  assert.equal(ns.known.has('bad/only.js'), false, 'excludes path from invalid-date finding');
  assert.equal(ns.known.has('other/only.js'), false, 'excludes path from other repo');
  assert.equal(ns.known.has('samekey/only.js'), false, 'excludes path from same-key entry');

  const badTarget = rec('xbad', 'nope', '[P1] src/own.js:1 Own.', { why: 'See `src/target.js:10`.' });
  const nsBad = near(badTarget, ix);
  assert.equal(nsBad.atPlace('src/target.js:10').length, 0, 'invalid target date matches no kin');
  assert.deepEqual([...nsBad.known], ['src/own.js', 'src/target.js'], 'invalid target date keeps only own paths (not kin lib/short.sh)');
  assert.equal(nsBad.knownDigest, '0');
});

// Bug it catches (#3640): row signatures serialized all historical findings and failed to invalidate cleanly on
// referenced name/issue/first-sentence, judged-finding shadowing, or known-path changes.
test('refSig: compact key tracks judged precedence, referenced label/first-sentence and known-path changes without unreferenced history', () => {
  const fText = '[P1] src/a.js:10 Exact judged finding. Proof: same.';
  const target = rec('cur', T, '[P2] src/cur.js:2 Cur.', {
    round: 1,
    findings: [{ n: 2, finding: fText }],
    why: 'Repeats `a.js:10`.',
  });
  const histShadowed = rec('h1', T - 1000, fText, { issue: 40, why: 'SECRET_SHADOWED_WHY' });
  const histMatch = rec('h2', T - 2000, '[P1] src/a.js:10 Earlier claim. Proof: SECRET_PROOF_TEXT.', {
    issue: 41, why: 'SECRET_MATCH_WHY',
  });
  const histUnrelated = rec('h3', T - 3000, '[P3] src/a.js:99 UNRELATED_FINDING_TEXT.', {
    issue: 42, why: 'UNRELATED_WHY_TEXT',
  });

  const sigOf = (lines, rest) => {
    const ix = indexOf(lines, rest);
    return JSON.parse(JSON.stringify(refSig(target, near(target, ix))));
  };

  const s1 = sigOf([target], [histShadowed, histMatch, histUnrelated]);
  const s1Json = JSON.stringify(s1);
  assert.doesNotMatch(s1Json, /UNRELATED_FINDING_TEXT|UNRELATED_WHY_TEXT|SECRET_PROOF_TEXT|SECRET_MATCH_WHY|SECRET_SHADOWED_WHY/,
    'compact refSig omits unreferenced findings, proofs, and why texts');
  assert.deepEqual(s1[1], [['src/a.js:10', [['sample:h2', '#41', '[P1] src/a.js:10 Earlier claim.']]]],
    'judged finding shadows exact h1 match and keeps compact [key, label, first] for h2');

  // Changing an unrelated historical finding with the same path keeps refSig identical.
  const sSame = sigOf([target], [histShadowed, histMatch, { ...histUnrelated, finding: '[P3] src/a.js:99 Changed unrelated.', why: 'other' }]);
  assert.deepEqual(sSame, s1, 'unrelated finding edit with same path does not invalidate refSig');

  // Changing referenced finding's name, issue, first sentence, or unshadowing h1 invalidates refSig.
  const sName = sigOf([target], [histShadowed, { ...histMatch, name: 'Main is red (abc)' }, histUnrelated]);
  assert.notDeepEqual(sName, s1, 'referenced name change invalidates refSig');
  assert.equal(sName[1][0][1][0][1], 'Main is red (abc)');

  const sIssue = sigOf([target], [histShadowed, { ...histMatch, issue: 99 }, histUnrelated]);
  assert.notDeepEqual(sIssue, s1, 'referenced issue change invalidates refSig');

  const sFirst = sigOf([target], [histShadowed, { ...histMatch, finding: '[P1] src/a.js:10 Updated claim. Proof: x.' }, histUnrelated]);
  assert.notDeepEqual(sFirst, s1, 'referenced first sentence change invalidates refSig');

  const sUnshadow = sigOf([target], [{ ...histShadowed, finding: '[P1] src/a.js:10 Exact judged finding. Proof: different.' }, histMatch, histUnrelated]);
  assert.equal(sUnshadow[1][0][1].length, 2, 'changing shadowed finding proof unshadows it into refSig');

  // Adding a new path to kin changes knownDigest (which can resolve or break short paths like a.js:10).
  const sPath = sigOf([target], [histShadowed, histMatch, { ...histUnrelated, finding: '[P3] other/a.js:99 Ambiguous path.' }]);
  assert.notEqual(sPath[0], s1[0], 'adding a kin path changes knownDigest');
  assert.deepEqual(sPath[1], [], 'ambiguous short path stops matching src/a.js:10');
});
