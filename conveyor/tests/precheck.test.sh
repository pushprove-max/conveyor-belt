#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Setting cache variables alone left unchanged tsc and Vite commands writing to shared dependencies.
t_precheckpaths() {
  local out deps=$T/$CASE/deps
  setup '[]'
  mkdir -m 555 "$deps" && ln -s "$deps" "$R/node_modules" || fail "cannot link read-only dependencies"
  touch "$R/app.ts"
  # shellcheck disable=SC2016 # inspect the files inside precheck before cleanup
  tune --arg c 'set -e
    tsc --incremental --noEmit --skipLibCheck --tsBuildInfoFile node_modules/.tmp/app.tsbuildinfo app.ts
    # Exercise the default Vite path and metadata write without a Vite dependency.
    node --input-type=module -e '\''import { resolve } from "node:path";
      import { mkdir, writeFile } from "node:fs/promises";
      const dir = resolve("node_modules/.vite");
      await mkdir(dir, { recursive: true });
      await writeFile(resolve(dir, "_metadata.json"), "{}");'\''
    test -s "$TMPDIR/$PWD/node_modules/.tmp/app.tsbuildinfo"
    test -s "$TMPDIR/$PWD/node_modules/.vite/_metadata.json"
    touch "$STUB/checked-paths"' '.test.checkCommand = $c'
  out=$(cd "$R" && PATH="$SRC/../node_modules/.bin:$PATH" loop precheck 2>&1) || fail "precheck with unchanged paths: $out"
  [ -f "$STUB/checked-paths" ] && [ ! -e "$deps/.tmp" ] && [ ! -e "$deps/.vite" ] || fail "precheck did not isolate caches"
}

# A newer build from another card must not hide a type error in an older root file.
t_prechecksharedinfo() {
  local out dir other=$T/$CASE/other deps=$T/$CASE/deps info=node_modules/.tmp/tsconfig.app.tsbuildinfo
  setup '[]'
  tune '.linkFromMain = ["node_modules"] | .test.checkCommand = "tsc -b"'
  mkdir -p "$deps"
  for dir in "$R" "$other"; do
    mkdir -p "$dir/src"
    ln -s "$deps" "$dir/node_modules" || fail "cannot link shared dependencies"
    # Without incremental, tsc checks for a missing app.js even with noEmit and rebuilds.
    printf '{"compilerOptions":{"noEmit":true,"incremental":true,"skipLibCheck":true,"tsBuildInfoFile":"./%s"},"files":["src/app.ts"]}\n' "$info" > "$dir/tsconfig.json"
  done
  echo 'const value: number = "bad";' > "$R/src/app.ts"
  echo 'const value: number = 1;' > "$other/src/app.ts"
  touch -t 202601011005 "$R/src/app.ts" "$R/tsconfig.json"
  (cd "$other" && "$SRC/../node_modules/.bin/tsc" -b) || fail "cannot build clean sibling"
  test -s "$other/$info" && touch -r "$other/$info" "$other/stamp" || fail "missing shared build info"
  out=$(cd "$R" && PATH="$SRC/../node_modules/.bin:$PATH" loop precheck 2>&1) && fail "precheck accepted stale build info: $out"
  [[ $out == *src/app.ts*TS2322* ]] || fail "missing type error: $out"
  [ ! "$other/$info" -nt "$other/stamp" ] || fail "precheck touched shared build info"
}
