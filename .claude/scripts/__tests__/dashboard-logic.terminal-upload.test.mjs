// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const window = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/terminal-upload.js', import.meta.url), 'utf8'), { window });
const { formatUploadPaths, supportedSession, ownsUpload } = window.DASH_TERM_UPLOAD;
vm.runInNewContext(readFileSync(new URL('../../dashboard/terminal-paste.js', import.meta.url), 'utf8'), { window });
const { classifyClipboard } = window.DASH_TERM_PASTE;

test('only a single local screenshot qualifies for image paste, even when the browser lists it twice', () => {
  const local = { kind: 'shell-local', id: 's1' };
  const shot = { type: 'image/png', name: 'image.png' };
  const pdf = { type: 'application/pdf', name: 'report.pdf' };
  const items = [{ getAsFile: () => shot }];
  assert.equal(classifyClipboard({ items, files: [shot] }, local).kind, 'image');
  assert.equal(classifyClipboard({ items }, { kind: 'shell-host', id: 'host-s2' }).kind, 'files');
  assert.equal(classifyClipboard({ items: [{ getAsFile: () => null }] }, local), null);
  for (const files of [[pdf], [shot, pdf], [shot, shot]]) {
    const result = classifyClipboard({ files }, local);
    assert.equal(result.kind, 'files');
    assert.deepEqual([...result.files], files);
  }
});

test('a reused session ID or newer upload cannot inherit a late response', () => {
  const entry = {};
  const batch = { targetId: 's1', entry, seq: 1 };
  const state = { unlocked: true, activeId: 's1', tabs: new Map([['s1', entry]]) };
  const ui = { upload: batch };
  assert.ok(ownsUpload({ state, ui }, batch));
  ui.upload = { ...batch, seq: 2 };
  assert.equal(ownsUpload({ state, ui }, batch), false);
  state.tabs.set('s1', {});
  assert.equal(ownsUpload({ state, ui }, ui.upload), false);
});

test('upload paths stay separate shell arguments even with apostrophes and command substitutions', () => {
  assert.equal(formatUploadPaths(['/tmp/A_1.+-b', "/a b/c'd", '/$(id)']), "/tmp/A_1.+-b '/a b/c'\\''d' '/$(id)' ");
  assert.equal(formatUploadPaths([]), '');
  for (const path of [null, '', 'relative', '/a\nb', '/a\r', '/a\x1b', '/a\x7f', '/a\u2028b']) {
    assert.throws(() => formatUploadPaths(['/ok', path]), /invalid file path/);
  }
});

test('the Foreman restriction does not block Claude or other CLI sessions on local and build hosts', () => {
  assert.equal(supportedSession({ kind: 'foreman', cli: 'codex' }), false);
  for (const session of [{ kind: 'foreman', cli: 'claude' }, { kind: 'shell-local' }, { kind: 'shell-host' }, { kind: 'research', cli: 'codex' }]) {
    assert.equal(supportedSession(session), true);
  }
});
