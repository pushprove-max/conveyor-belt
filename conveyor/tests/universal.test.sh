#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/firstcard.sh"

# The brief is prose. An external pack must not get this checkout's commands.
t_universalrules() {
  setup '[]'
  local rules
  fx_in 'CARDCTL="{}" cardrules "{}"'
  rules=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] || fail "could not read the fixture card rules: $rules"
  [[ $rules != *conveyor/conveyor.test.sh* && $rules != *'conveyor.sh run'* && $rules != *'conveyor.sh serve'* ]] \
    || fail "external card got local test or loop commands"
  [[ $rules == *"project pack's configured test command"* ]] || fail "card lacks the pack test instruction"
}

# Missing project rules must remove npm advice without disabling the heap cap.
t_universalheap() {
  local root=$T/$CASE/project hook=$SRC/guards/bash-guardrails.sh cmd msg rc
  git init -q "$root" && mkdir -p "$root/sub" "$root/.claude/rules" || fail "fixture setup"
  local CLAUDE_PROJECT_DIR=$root AGENT_KIND=codex
  export CLAUDE_PROJECT_DIR AGENT_KIND
  for cmd in 'node --test a.js' 'node --max-old-space-size=8192 --test a.js' 'node --test a.js && node --test b.js'; do
    [[ $cmd != *'&&'* ]] || AGENT_KIND=claude
    rc=0
    msg=$(cd "$root/sub" && bash "$hook" <<<"{\"tool_input\":{\"command\":\"$cmd\"}}" 2>&1) || rc=$?
    [[ $rc == 2 && $msg == *--max-old-space-size=4096* && $msg != *npm* && $msg != *tests.md* ]] \
      || fail "$cmd expected heap guidance alone, got $rc $msg"
  done
  touch "$root/.claude/rules/tests.md" || fail "fixture rules"
  rc=0
  msg=$(cd "$root/sub" && bash "$hook" <<<"{\"tool_input\":{\"command\":\"$cmd\"}}" 2>&1) || rc=$?
  [[ $rc == 2 && $msg == *'npm run test:files'* && $msg == *'.claude/rules/tests.md'* ]] \
    || fail "$cmd missed the root rules from a subdirectory, got $rc $msg"
}

# A leaf package hid the workspace runner and sent TypeScript to node --test.
t_universalrunner() {
  local root=$T/$CASE/project runner out file=apps/ui/src/a.test.tsx
  local pw=playwright
  mkdir -p "$root/apps/ui/src" && touch "$root/$file" && echo '{}' > "$root/apps/ui/package.json" || fail "workspace"
  for runner in vitest jest mocha "@$pw/test" "$pw"; do
    printf '{"devDependencies":{"%s":"1"}}\n' "$runner" > "$root/apps/package.json" || fail "manifest"
    out=$(cd "$root" && bash "$SRC/lib/filerun.sh" --which "$file") || fail "$runner: $out"
    # A hoisted runner must still load the leaf package's configuration.
    [[ $out == $'apps/ui\tnpx\t--no\t'* ]] || fail "$runner missed the leaf package: $out"
    case $runner in
      vitest) [[ $out == *$'\tvitest\trun\t'"$root/$file"$'\t'* ]] ;;
      jest) [[ $out == *$'\tjest\t--runTestsByPath\tsrc/a.test.tsx' ]] ;;
      mocha) [[ $out == *$'\tmocha\tsrc/a.test.tsx' ]] ;;
      *) [[ $out == *$'\t'"$pw"$'\ttest\t^('*'/apps/ui/src/a\.test\.tsx)$' ]] ;;
    esac || fail "$runner missed the test: $out"
  done
}

# A Rust unit test must run in the target that compiles its file: in another one cargo passes without running it.
# Bugs: shared, whose mod line a cfg can turn off in the library, ran there alone; v2, which a path names, had no run.
t_universalrust() {
  local root=$T/$CASE/project crate=$T/$CASE/project/crates/app bin=$T/$CASE/bin f out want
  mkdir -p "$bin" "$crate/src/bin/tool" "$crate/src/net" && touch "$crate/Cargo.toml" || fail "crate"
  cargostub "$bin" '[["lib","app","src/lib.rs"],["bin","my-app","src/main.rs"],["bin","tool","src/bin/tool/main.rs"]]'
  for f in lib main cli net net/http net/v2 shared bin/tool/main bin/tool/args lost; do echo '#[test] fn works() {}' > "$crate/src/$f.rs" || fail "$f"; done
  printf '%s\n' '#[cfg(feature = "extra")]' 'mod shared;' 'pub(crate) mod net;' >> "$crate/src/lib.rs"
  printf '%s\n' 'mod http;' '#[path = "net/v2.rs"]' 'mod backend;' >> "$crate/src/net.rs"
  printf '%s\n' '// mod lost;' 'mod cli;' 'mod shared;' >> "$crate/src/main.rs"
  echo 'mod args;' >> "$crate/src/bin/tool/main.rs"
  echo 'fn a() {}' > "$crate/src/plain.rs"
  while read -r f want; do
    out=$(cd "$root" && PATH=$bin:$PATH bash "$SRC/lib/filerun.sh" --which "crates/app/src/$f.rs") || fail "$f: $out"
    [ "$out" = $'crates/app\tcargo\ttest\t'"${want// /$'\t'}" ] || fail "$f ran as: $out"
  done <<'E'
lib --lib
net/http --lib
net/v2 --lib
shared --lib --bin my-app
main --bin my-app
cli --bin my-app
bin/tool/main --bin tool
bin/tool/args --bin tool
E
  for f in lost plain; do
    out=$(cd "$root" && PATH=$bin:$PATH bash "$SRC/lib/filerun.sh" --which "crates/app/src/$f.rs") && fail "$f was given a run: $out"
  done
  # A run of named cases must not run the rest of the crate.
  printf 'fail\tcrates/app/src/lib.rs\ttests::works\n' > "$bin/rerun"
  out=$(cd "$root" && CONVEYOR_TEST_RERUN=$bin/rerun PATH=$bin:$PATH bash "$SRC/lib/filerun.sh" --which crates/app/src/lib.rs)
  [ "$out" = $'crates/app\tcargo\ttest\t--lib\t--\t--exact\ttests::works' ] || fail "case filter: $out"
}

# An unconfigured TypeScript file must stop before Node can report a misleading result.
t_universalnorunner() {
  local root=$T/$CASE/project ext out
  mkdir -p "$root" && echo '{}' > "$root/package.json" || fail "empty package"
  for ext in ts tsx; do
    touch "$root/test.$ext" || fail "test file"
    out=$(cd "$root" && bash "$SRC/lib/filerun.sh" --which "test.$ext") && fail "unexpected fallback: $out"
    [[ $out == *runner* ]] || fail "no missing runner reason for .$ext: $out"
  done
}
