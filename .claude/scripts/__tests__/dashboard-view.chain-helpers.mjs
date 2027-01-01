// SPDX-License-Identifier: Apache-2.0
// Shared engine fixture for Board Chain tests (dashboard-view.plan-chain.test.mjs,
// dashboard-view.ct2-heals-models.test.mjs): keeps only the read-tracer CONVEYOR_ vars from an enclosing test run,
// exports the isolated XDG/git/stub environment, defines loop() and setup_main(), and runs gitfence().
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

export const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../..');
const KEEP = new Set(['CONVEYOR_DEPS_OUT', 'CONVEYOR_DEPS_ROOT']);
export const ENGINE_ENV = Object.fromEntries(
  Object.entries(process.env).filter(([k]) => !k.startsWith('CONVEYOR_') || KEEP.has(k)),
);
export const ENGINE_PREAMBLE = `set -u
T=$1; shift
SRC=$ROOT/conveyor
export XDG_DATA_HOME=\${XDG_DATA_HOME:-$HOME/.local/share}
export XDG_CONFIG_HOME=$T/cfg XDG_STATE_HOME=$T/state HOME=$T R=$T/main STUB=$T/stub GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com PATH=$STUB:$PATH
loop() { CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/cards bash "$SRC/conveyor.sh" "$@"; }
setup_main() {
  mkdir -p "$STUB" "$R/.conveyor" && git init -q -b main "$R" && git -C "$R" commit -q --allow-empty -m init \\
    && cp "$SRC/lib/test-pack.json" "$R/.conveyor/project.json"
}
. "$SRC/tests/helpers/gitfence.sh" && gitfence "$T" || exit 1`;

export const runEngine = (script, dir, args = [], opts = {}) =>
  spawnSync('bash', ['-c', `${ENGINE_PREAMBLE}\n${script}`, 'bash', dir, ...args], {
    env: { ...ENGINE_ENV, ROOT },
    encoding: 'utf8',
    timeout: opts.timeout ?? 120000,
  });
