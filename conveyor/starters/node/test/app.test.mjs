// SPDX-License-Identifier: Apache-2.0
import test from 'node:test';
import assert from 'node:assert/strict';
import { greet } from '../src/app.mjs';

test('greet returns a greeting', () => {
  assert.equal(greet('world'), 'hello, world');
  assert.equal(greet('friend'), 'hello, friend');
});
