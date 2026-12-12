// SPDX-License-Identifier: Apache-2.0
// Shared by plansafe and the Board. A document denied process access cannot check permissions or ignore SIGTERM.
import assert from 'node:assert/strict';
import cp from 'node:child_process';
import fs from 'node:fs';
import { createRequire, syncBuiltinESMExports } from 'node:module';
import path from 'node:path';
import { ran } from '../mockup-diff.mjs';

const file = path.resolve(process.argv[2], 'isolation.html');
const mods = path.resolve(createRequire(import.meta.url).resolve('jsdom'), '../../..');
fs.writeFileSync(file, `<body><script>
document.body.innerHTML = '<button>Save</button>';
let result = 'exposed';
try { window.constructor.constructor('return process')(); } catch { result = 'denied'; }
document.body.insertAdjacentHTML('beforeend', '<button>' + result + '</button>');
</script>`);

// Preload in the real child. Require a receipt even on timeout so a missing probe cannot pass.
const probe = `
  import assert from 'node:assert/strict';
  import { writeSync } from 'node:fs';
  assert.deepEqual(Object.keys(process.env), []);
  assert.equal(process.permission.has('fs.read', ${JSON.stringify(file)}), false);
  assert.equal(process.permission.has('fs.read', ${JSON.stringify(mods)}), false);
  assert.equal(process.permission.has('fs.write', ${JSON.stringify(file)}), false);
  assert.equal(process.permission.has('child'), false);
  process.on('SIGTERM', () => {});
  writeSync(2, 'permissions checked\\n');
`;
const { spawnSync } = cp;
const children = [];
cp.spawnSync = (cmd, args, opts) => {
  const code = probe + (children.length ? 'await new Promise(resolve => setTimeout(resolve, 60000));' : '');
  const child = spawnSync(cmd, ['--import=data:text/javascript,' + encodeURIComponent(code), ...args], opts);
  children.push(child);
  return child;
};
syncBuiltinESMExports();

assert.deepEqual(ran(file), [{ kind: 'button', text: 'Save' }, { kind: 'button', text: 'denied' }]);
assert.throws(() => ran(file, 1000), { message: 'its scripts did not finish in 1000 ms' });
assert.equal(children.length, 2);
for (const child of children) assert.match(child.stderr, /^permissions checked$/m);
const timed = children[1];
assert.equal(timed.error?.code, 'ETIMEDOUT');
assert.equal(timed.signal, 'SIGKILL');
assert.throws(() => process.kill(timed.pid, 0), { code: 'ESRCH' });
