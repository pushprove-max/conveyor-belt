# SPDX-License-Identifier: Apache-2.0
# Fixtures of a project's first card with code (setupquestions.test.sh, firstcard.test.sh), and the cargo stub universal.test.sh uses too.

sq_land() {
  fx_in 'cd "$R" && claim c7 "$FXWT" "$BASHPID" >/dev/null || exit 3
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") cmsg=$(jq -r .msg "$FXWT.ready") ro="[]" mates=()
    go="" br="" sprompt="" last="" ups="" left="" dec="" yesfrom="" tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" away="" docpass="" mk=""
    session() { printf "%s\n" "$2" > "$STUB/fix"; return 1; }
    cardlanding
    [ "$go" = landed ] || [ -s "$STUB/fix" ]'
}

# Main with no test command, and the worktree of the first card.
sq_empty() {
  tune '.test = {command:""} | .productPaths = []' || fail "empty pack"
  git -C "$R" add -f .conveyor/project.json || fail "stage empty pack"
  fx_wt ':'
  git -C "$R" push -q origin main || fail "push empty pack"
  echo '{"msg":"first card"}' > "$FXWT.ready"
}

sq_first() {
  local file=first.check
  setup "[$(issue 7 2026-01-01)]"
  # Store the file before clearing the runner. Hidden put must run it on main to accept it.
  if [ "${3:-}" = hidden ]; then
    tune '.test.fileCommand = "bash"' || fail "hidden setup"
    echo 'test -f app.sh && bash app.sh' > "$STUB/hidden.sh"
    (cd "$R" && loop hidden put 7 tests/h.test.sh "$STUB/hidden.sh" --says "The app runs.") || fail "store hidden test"
  fi
  sq_empty
  case ${3:-} in
    skip) loop control rules testskip=on >/dev/null || fail "skip rule" ;;
    solo) loop control cap 1 >/dev/null && loop control rules teststep=solo >/dev/null || fail "solo rule" ;;
  esac
  if [ "$1" = ignore ]; then
    echo cache >> "$FXWT/.gitignore"
  else
    if [ "$1" = testonly ]; then file=first.test.check; else echo 'echo one' > "$FXWT/app.sh"; fi
    if [ "$1" != missing ]; then
      printf '%s\n' 'pwd -P > "$STUB/first-run"' "[[ \$(bash app.sh) = $1 ]]" > "$FXWT/$file"
      jq --arg cmd "${2:-bash}" --arg file "$file" '.test = {command:("bash " + $file),fileCommand:$cmd} | .tests.patterns = ["*.check","tests/"] | .productPaths = ["app.sh"]' \
        "$R/.conveyor/project.json" > "$FXWT/.conveyor/project.json" || fail "worktree settings"
    fi
  fi
  git -C "$FXWT" add -A || fail "stage first change"
  "${@:4}" # a case's own step before the landing, when it gives one
  sq_land
  [ "$RC" = 0 ] || fail "first card: $(tail "$T/$CASE/run.out")"
}

# A first card that sets test.command and no test.fileCommand, with the default test patterns: <file> <content> each.
# SQPACK, a jq filter the case sets, changes its pack. The language's runner is a stub in $STUB (sq_runner), which is on PATH.
sq_own() { # [<file> <content>]...
  setup "[$(issue 7 2026-01-01)]"
  sq_empty
  jq '.test = {command:"run-suite"} | del(.tests) | .productPaths = ["src/"] | '"${SQPACK:-.}" "$R/.conveyor/project.json" > "$FXWT/.conveyor/project.json" || fail "worktree settings"
  while [ $# -gt 1 ]; do
    mkdir -p "$(dirname "$FXWT/$1")" && printf '%s\n' "$2" > "$FXWT/$1" || fail "write $1"; shift 2
  done
  git -C "$FXWT" add -A || fail "stage first change"
}
# A test runner <name> in $STUB: it adds its arguments to $STUB/runs, prints <output> and exits <exit>.
sq_runner() { # <name> [output] [exit]
  printf '%s\n' "${2:-}" > "$STUB/$1.out"
  printf '#!/bin/sh\necho "%s $*" >> "$STUB/runs"\ncat "$STUB/%s.out"\nexit %s\n' "$1" "$1" "${3:-0}" > "$STUB/$1" && chmod +x "$STUB/$1" || fail "stub $1"
}

# A cargo in <folder> that gives `cargo metadata` of the crate it runs in, with <targets>, [[<kind>, <name>, <root>]...],
# as cargo prints them, and hands any other command to <folder>/cargo-run.
cargostub() { # <folder> <targets json>
  printf '%s\n' "$2" > "$1/targets.json"
  # shellcheck disable=SC2016 # expanded by the stub
  printf '%s\n' '#!/bin/sh' 'd=$(dirname "$0")' '[ "$1" = metadata ] || exec "$d/cargo-run" "$@"' \
    'jq -c --arg p "$(pwd -P)" "{packages: [{manifest_path: (\$p + \"/Cargo.toml\"), targets: map({kind: [.[0]], name: .[1], src_path: (\$p + \"/\" + .[2])})}]}" "$d/targets.json"' \
    > "$1/cargo" && chmod +x "$1/cargo" || fail "stub cargo"
}
# A first Rust card of the files given, as sq_own, whose unit tests end with <output> and <exit>.
sq_rust() { # <output> <exit> [<file> <content>]...
  local out=$1 rc=$2; shift 2
  sq_own Cargo.toml '[package]' "$@"
  cargostub "$STUB" '[["lib","app","src/lib.rs"]]'
  sq_runner cargo-run "$out" "$rc"
  sq_land
}
