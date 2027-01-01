// SPDX-License-Identifier: Apache-2.0
// Unit tests for the pure helpers of the Chat status line (terminal-chat-status.js, window.DASH_TERM_CHAT_STATUS).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { test } from 'node:test';

const SRC = fs.readFileSync(new URL('../../dashboard/terminal-chat-status.js', import.meta.url), 'utf8');

function loadStatus() {
  const window = { addEventListener() {} };
  new Function('window', 'document', SRC)(window, { addEventListener() {} });
  return window.DASH_TERM_CHAT_STATUS;
}

// Bug it catches: the phone label kept the maker ("Gpt 5.4") when only a version follows it, kept a date, cut
// the model from a display name ("Opus 5.6" became "5.6"), or dropped the suffix that names another context window.
test('shortModelName drops the maker and the date, puts the version last, and keeps a context window suffix', () => {
  const { shortModelName } = loadStatus();
  for (const [name, short] of [
    ['claude-haiku-4-5-20251001', 'Haiku 4.5'],
    ['claude-3-5-sonnet-2024-10-22', 'Sonnet 3.5'],
    ['claude-opus-5-6', 'Opus 5.6'],
    ['claude-opus-5-6[1m]', 'Opus 5.6 [1m]'],
    ['claude-opus-5-6-20260115[1m]', 'Opus 5.6 [1m]'],
    ['anthropic/claude-opus-5.6', 'Opus 5.6'],
    ['gpt-6.2-sol', 'Sol 6.2'],
    ['gpt6.2-sol', 'Sol 6.2'],
    ['gpt-5.4', '5.4'],
    ['gpt5.4', '5.4'],
    ['openai/gpt-5.4-2026-03-05', '5.4'],
    ['gemini-4-neon', 'Neon 4'],
    ['o3-mini', 'O3 Mini'],
    ['opus', 'Opus'],
    ['Opus 5.6', 'Opus 5.6'],
    ['Opus 5.6 (1M)', 'Opus 5.6 (1M)'],
    ['20260115', '20260115'],
  ]) assert.equal(shortModelName(name), short, name);
});
