// SPDX-License-Identifier: Apache-2.0
// Pure rules of Plugin problems preview privacy hits (parts/health-plugin.js, DASH_APP part 'health-plugin').
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const parts = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/parts/health-plugin.js', import.meta.url), 'utf8'), {
  window: { DASH_APP: { part: (name, fn) => { parts[name] = fn; } } },
  Map,
  Set,
});
const {
  isPrivacyHit, isAcceptablePrivacyHit, privacyAcceptKey, buildAcceptedPayload, pruneAcceptedKeys,
  parsePluginFileReply, privacyHitSlice, privacyReview,
} = parts['health-plugin']();

test('a moved token still blocks filing even if its key is present beside an accepted warning', () => {
  const hits = [{ field: 'title', kind: 'private term', text: 'Private' }, { field: 'body', kind: 'token', text: 'Secret' }];
  const accepted = new Set(hits.map(privacyAcceptKey));
  const fields = { title: 'Private', body: 'Edited\nSecret' };
  assert.equal(privacyReview(hits, accepted, fields).blocked, true);
  fields.body = '';
  assert.equal(privacyReview(hits, accepted, fields).blocked, false);
  accepted.clear();
  assert.equal(privacyReview(hits, accepted, fields).blocked, true);
});
const AT = '@';
const H = '/home';

// Bug it catches (#4010): malformed 422 payloads (unknown kind, bad offsets, empty text) could crash hit rendering or
// masquerade as valid hits instead of falling back to a plain error message.
test('parsePluginFileReply accepts valid 422 hit JSON and falls back for invalid shapes', () => {
  const hit = { field: 'body', line: 1, start: 4, end: 18, text: `bob${AT}gmail.com`, kind: 'email' };
  const ok422 = parsePluginFileReply(false, 422, JSON.stringify({ error: 'nothing was filed: the privacy check found 1 hit', hits: [hit] }));
  assert.equal(ok422.ok, false);
  assert.equal(ok422.hits.length, 1);
  assert.equal(ok422.error, 'Not filed: nothing was filed: the privacy check found 1 hit.');

  assert.equal(isPrivacyHit({ ...hit, kind: 'other' }), false);
  assert.equal(isPrivacyHit({ ...hit, end: hit.start }), false);
  assert.equal(isPrivacyHit({ ...hit, line: 0 }), false);
  const bad422 = parsePluginFileReply(false, 422, JSON.stringify({ error: 'bad', hits: [{ ...hit, kind: 'other' }] }));
  assert.equal(bad422.hits.length, 0);
  const plain = parsePluginFileReply(false, 500, 'nothing was filed: terms file missing');
  assert.deepEqual([plain.ok, plain.hits.length, plain.error], [false, 0, 'Not filed: nothing was filed: terms file missing.']);
});

// Bug it catches (#4010): Change it computed wrong textarea selection offsets on multi-line bodies or selected stale
// positions after the user edited the matched text.
test('privacyHitSlice computes surrounding words and selection offsets, clearing selection when edited', () => {
  const email = `bob${AT}gmail.com`;
  const body = `first line\n${'a'.repeat(30)} ${email} ${'z'.repeat(30)}\n${H}/alice`;
  const line2Start = 'first line\n'.length + 31;
  const sliced = privacyHitSlice(body, { field: 'body', line: 2, start: 31, end: 31 + email.length, text: email, kind: 'email' });
  assert.equal(sliced.match, email);
  assert.ok(sliced.before.startsWith('…'), sliced.before);
  assert.ok(sliced.after.endsWith('…'), sliced.after);
  assert.equal(body.slice(sliced.selStart, sliced.selEnd), email);
  assert.equal(sliced.selStart, line2Start);

  const edited = privacyHitSlice(body.replace(email, 'redacted'), { field: 'body', line: 2, start: 31, end: 31 + email.length, text: email, kind: 'email' });
  assert.deepEqual([edited.selStart, edited.selEnd, edited.match], [null, null, email]);
});

// Bug it catches (E1): editing an earlier line, an earlier hit on the same line, or adding newlines shifted later
// hits out of their recorded offsets, and editing the first of two identical hits must not jump to the second.
test('privacyHitSlice relocates untouched hits after edits when baseText is supplied', () => {
  const email = `bob${AT}gmail.com`, home = `${H}/alice`;
  const multi = `contact ${email}\npath ${home}`;
  const homeHit = { field: 'body', line: 2, start: 5, end: 5 + home.length, text: home, kind: 'home path' };
  const shorterLine1 = `contact x\npath ${home}`;
  const s1 = privacyHitSlice(shorterLine1, homeHit, multi);
  assert.equal(shorterLine1.slice(s1.selStart, s1.selEnd), home);
  assert.equal(s1.before, 'path ');

  const withNewline = `\n\n${multi}`;
  const s2 = privacyHitSlice(withNewline, homeHit, multi);
  assert.equal(withNewline.slice(s2.selStart, s2.selEnd), home);
  assert.equal(s2.before, 'path ');

  const sameLine = `contact ${email} and ${home}`;
  const sameLineHit2 = { field: 'body', line: 1, start: sameLine.indexOf(home), end: sameLine.indexOf(home) + home.length, text: home, kind: 'home path' };
  const sameLineEdited = `contact x and ${home}`;
  const s3 = privacyHitSlice(sameLineEdited, sameLineHit2, sameLine);
  assert.equal(sameLineEdited.slice(s3.selStart, s3.selEnd), home);
  assert.equal(s3.before, 'contact x and ');

  const dup = `a ${home} and ${home}`;
  const dup1 = { field: 'body', line: 1, start: 2, end: 2 + home.length, text: home, kind: 'home path' };
  const dup2 = { field: 'body', line: 1, start: dup.lastIndexOf(home), end: dup.lastIndexOf(home) + home.length, text: home, kind: 'home path' };
  const dupEdited = `a x and ${home}`;
  assert.deepEqual([privacyHitSlice(dupEdited, dup1, dup).selStart, privacyHitSlice(dupEdited, dup1, dup).selEnd], [null, null]);
  const sDup2 = privacyHitSlice(dupEdited, dup2, dup);
  assert.equal(dupEdited.slice(sDup2.selStart, sDup2.selEnd), home);

  const three = `contact ${email} and ${home} end secret`;
  const midHit = { field: 'body', line: 1, start: three.indexOf(home), end: three.indexOf(home) + home.length, text: home, kind: 'home path' };
  const bothSidesEdited = `contact x and ${home} end y`;
  const sMid = privacyHitSlice(bothSidesEdited, midHit, three);
  assert.equal(bothSidesEdited.slice(sMid.selStart, sMid.selEnd), home);
});

// Bug it catches (follow-up to #4010): deleting an earlier hit with its line or trailing space when the next hit
// shares leading characters made commonAffixes() absorb the start of the surviving hit into pre, leaving an empty
// search span so Change it selected nothing and dropped surrounding words. Also ensures widening stops before
// wholly unchanged affix duplicates when editing one of two identical hits and deleting the space between them.
test('privacyHitSlice finds surviving hit sharing prefix with deleted earlier hit without jumping to affix duplicates', () => {
  const alice = `${H}/alice`, bob = `${H}/bob`;
  const multi = `path ${alice}\npath ${bob}`;
  const bobLine2 = { field: 'body', line: 2, start: 5, end: 5 + bob.length, text: bob, kind: 'home path' };
  const line1Deleted = `path ${bob}`;
  const sLine = privacyHitSlice(line1Deleted, bobLine2, multi);
  assert.equal(line1Deleted.slice(sLine.selStart, sLine.selEnd), bob);
  assert.deepEqual([sLine.before, sLine.match, sLine.after], ['path ', bob, '']);

  const sameLine = `see ${alice} ${bob}`;
  const bobSameLine = { field: 'body', line: 1, start: sameLine.indexOf(bob), end: sameLine.indexOf(bob) + bob.length, text: bob, kind: 'home path' };
  const firstDeleted = `see ${bob}`;
  const sSame = privacyHitSlice(firstDeleted, bobSameLine, sameLine);
  assert.equal(firstDeleted.slice(sSame.selStart, sSame.selEnd), bob);
  assert.deepEqual([sSame.before, sSame.match, sSame.after], ['see ', bob, '']);

  const dup = `a ${bob} ${bob}`;
  const dup1 = { field: 'body', line: 1, start: 2, end: 2 + bob.length, text: bob, kind: 'home path' };
  const dup2 = { field: 'body', line: 1, start: dup.lastIndexOf(bob), end: dup.lastIndexOf(bob) + bob.length, text: bob, kind: 'home path' };
  const dup1EditedTight = `a ${bob.slice(0, -1)}${bob}`;
  assert.deepEqual([privacyHitSlice(dup1EditedTight, dup1, dup).selStart, privacyHitSlice(dup1EditedTight, dup1, dup).selEnd], [null, null]);
  assert.equal(dup1EditedTight.slice(privacyHitSlice(dup1EditedTight, dup2, dup).selStart, privacyHitSlice(dup1EditedTight, dup2, dup).selEnd), bob);
  const dup2EditedTight = `a ${bob}x`;
  assert.deepEqual([privacyHitSlice(dup2EditedTight, dup2, dup).selStart, privacyHitSlice(dup2EditedTight, dup2, dup).selEnd], [null, null]);
  assert.equal(dup2EditedTight.slice(privacyHitSlice(dup2EditedTight, dup1, dup).selStart, privacyHitSlice(dup2EditedTight, dup1, dup).selEnd), bob);
});

// Bug it catches (#4010 slice 2): token hits could be added to the accepted payload, duplicate hits sent twice, or
// accepted keys for removed hits stayed sticky after a 422 re-check.
test('accepted-hit helpers exclude tokens, deduplicate payload triples, and prune stale keys', () => {
  const email = `bob${AT}gmail.com`, home = `${H}/alice`, tok = 'sk-' + 'f'.repeat(24);
  const hits = [
    { field: 'body', line: 1, start: 0, end: email.length, text: email, kind: 'email' },
    { field: 'body', line: 2, start: 0, end: email.length, text: email, kind: 'email' },
    { field: 'body', line: 3, start: 0, end: home.length, text: home, kind: 'home path' },
    { field: 'body', line: 4, start: 0, end: tok.length, text: tok, kind: 'token' },
  ];
  assert.equal(isAcceptablePrivacyHit(hits[0]), true);
  assert.equal(isAcceptablePrivacyHit(hits[3]), false);
  const keys = new Set(hits.map(privacyAcceptKey));
  assert.equal(JSON.stringify(buildAcceptedPayload(hits, keys)), JSON.stringify([
    { field: 'body', kind: 'email', text: email },
    { field: 'body', kind: 'home path', text: home },
  ]));
  const pruned = pruneAcceptedKeys([hits[2], hits[3]], keys);
  assert.deepEqual([...pruned], [privacyAcceptKey(hits[2])]);
});
