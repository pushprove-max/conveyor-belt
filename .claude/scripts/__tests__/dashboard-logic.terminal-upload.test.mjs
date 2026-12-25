// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const window = {};
vm.runInNewContext(readFileSync(new URL('../../dashboard/terminal-upload.js', import.meta.url), 'utf8'), { window });
const { formatUploadPaths, supportedSession } = window.DASH_TERM_UPLOAD;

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
