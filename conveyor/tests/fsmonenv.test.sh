#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: core.fsmonitor=false (lib/nofsmonitor.sh) for the git calls the engine runs with an environment of its
# own making: the pack's push.env given with `env` (pushone(), theirs(), prfetch(), landingat() in lib/push.sh, and
# pushgaterun() in lib/contract.sh: pushenv()), and the clean run of the repair lane, which starts from `env -i`
# (cleanrun(), lib/mainred.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a GIT_CONFIG_COUNT in push.env hid the engine's pair, so the push, its hook and the fetches read
# core.fsmonitor from the checkout. Odd data: no item (the shell's pair stands), a count with its pairs, a count alone
# whose last pair is the shell's, an empty count, two counts (the last one counts), a last pair that is already the
# engine's, and a count that is not a number (refused, the array kept, the error naming it). The shell's own pairs
# stay as they were.
t_fsmonarray() {
  setup '[]'
  fx_in 'export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false
    a=(); nofsmonitor a; echo "none: ${#a[@]} items"
    a=(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.pushurl GIT_CONFIG_VALUE_0=x); nofsmonitor a; echo "pairs: ${a[*]}"
    a=(GIT_CONFIG_COUNT=1); nofsmonitor a; echo "count alone: ${a[*]}"
    a=(GIT_CONFIG_COUNT=); nofsmonitor a; echo "empty: ${a[*]}"
    a=(GIT_CONFIG_COUNT=3 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=a.b GIT_CONFIG_VALUE_0=c); nofsmonitor a; echo "two: ${a[*]}"
    a=(GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false); nofsmonitor a; echo "ours: ${a[*]}"
    a=(GIT_CONFIG_COUNT=x); nofsmonitor a 2>&1; echo "bad $?: ${a[*]}"; echo "shell: $GIT_CONFIG_COUNT ${GIT_CONFIG_KEY_1-none}"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "none: 0 items
pairs: GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=remote.origin.pushurl GIT_CONFIG_VALUE_0=x GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false
count alone: GIT_CONFIG_COUNT=1
empty: GIT_CONFIG_COUNT= GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false
two: GIT_CONFIG_COUNT=3 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=a.b GIT_CONFIG_VALUE_0=c GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false
ours: GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_1=core.fsmonitor GIT_CONFIG_VALUE_1=false
conveyor: GIT_CONFIG_COUNT=x is not a count
bad 1: GIT_CONFIG_COUNT=x
shell: 1 none" ] || fail "nofsmonitor on push.env arrays, with the shell's pair core.fsmonitor=false at 0, gave (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: with push.env setting GIT_CONFIG_COUNT, each git run under push.env read core.fsmonitor true from
# main's config: the push check's hook (pushgaterun()), the push and its pre-push hook (push(), pushone()), the
# remote's URLs and the fetch of each (theirs()) and the fetches (prfetch(), landingat()). c7 is ready to land (ckpt ready_to_land); each
# is called as its stage calls it, after a mark of its name. A git first on PATH records the core.fsmonitor and
# conveyor.kept that each push, fetch and remote call's environment gives, and main's hook what its own gives; a
# call under push.env reads conveyor.kept yes.
t_fsmonpushenv() {
  local real s want
  real=$(type -P git) || fail 'no git on PATH'
  ckpt ready_to_land
  git -C "$R" config core.fsmonitor true && jq '.push.env = {GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: "conveyor.kept", GIT_CONFIG_VALUE_0: "yes"}' "$R/.conveyor/project.json" > "$T/$CASE/p.json" \
    && mv "$T/$CASE/p.json" "$R/.conveyor/project.json" || fail "main's core.fsmonitor or push.env"
  # The command is read after git's leading -c and -C options: theirs() fetches with `git -c remote.<name>.url=... fetch`.
  # Bug: a logger that read only the first argument never saw that fetch, so its env could drop the pair unseen.
  s=$(printf '#!/usr/bin/env bash\na=("$@"); while [[ ${a[0]-} == -[cC] ]]; do a=("${a[@]:2}"); done\ncase ${a[0]-} in push | fetch | remote) printf "%%s %%s %%s\\n" "${a[0]}" "$(%q -C %q config --get core.fsmonitor)" "$(%q -C %q config --get conveyor.kept)" >> %q ;; esac\nexec %q "$@"' \
    "$real" "$R" "$real" "$R" "$STUB/gitcfg" "$real")
  printf '%s\n' "$s" > "$STUB/git" && chmod +x "$STUB/git" || fail "the git stub" # stub: one line per push, fetch and remote call: the config its environment gives
  printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE: run before a card lands, and as the push runs' \
    "printf 'hook %s %s\\n' \"\$(git config --get core.fsmonitor)\" \"\$(git config --get conveyor.kept)\" >> $(printf %q "$STUB/gitcfg")" \
    > "$R/.git/hooks/pre-push" && chmod +x "$R/.git/hooks/pre-push" || fail "main's pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'unset GIT_CONFIG_COUNT; nofsmonitor || exit 9; m() { echo "== $1" >> "$STUB/gitcfg"; }
    m gate; pushgaterun c7 "$FXWT" || echo "gate: $PUSH_WHY"
    m push; cd "$R" && land c7 7 "$FXWT" "title 7 (#7)" && read -r c n _ <<<"$(owed)" && push "$c" "$n" || echo "push failed"
    m theirs; theirs "$(git rev-parse HEAD)" "$R" > /dev/null
    m prfetch; prfetch > /dev/null || echo "prfetch failed"
    m landingat; landingat "$(git rev-parse HEAD)" > /dev/null; echo done'
  grep -qx 'done' "$T/$CASE/run.out" && ! grep -q 'failed\|^gate:' "$T/$CASE/run.out" || fail "the push check, push or fetches with push.env failed: $(cat "$T/$CASE/run.out")"
  for want in 'gate hook' 'push hook' 'push push' 'theirs remote' 'theirs fetch' 'prfetch fetch' 'landingat fetch'; do
    awk -v s="${want% *}" -v c="${want#* } false yes" '$1 == "==" { on = ($2 == s); next } on && $0 == c { f = 1 } END { exit !f }' "$STUB/gitcfg" \
      || fail "with push.env {GIT_CONFIG_COUNT: 1, conveyor.kept=yes} and main's core.fsmonitor true, the ${want#* } call of ${want% *} did not read core.fsmonitor false: $(cat "$STUB/gitcfg" 2>&1)"
  done
  ! grep -q ' true yes$' "$STUB/gitcfg" || fail "a git call under push.env read main's core.fsmonitor true: $(cat "$STUB/gitcfg")"
}

# Bug it catches: the repair lane's clean run (cleanrun(), from `env -i`) dropped the engine's pair, so the suite's
# git write-tree (.conveyor/test-changed.sh) read core.fsmonitor true from main's config.
t_fsmoncleanrun() {
  setup '[]'
  git -C "$R" config core.fsmonitor true || fail "main's core.fsmonitor"
  fx_in 'w=$T/$CASE/wt; git worktree add -q --detach "$w" && cleanrun "$w" "git config --get core.fsmonitor"; echo "rc $?"; cat "$w.test"'
  grep -qx 'rc 0' "$T/$CASE/run.out" && grep -qx false "$T/$CASE/run.out" && ! grep -qx true "$T/$CASE/run.out" \
    || fail "cleanrun of git config --get core.fsmonitor with main's core.fsmonitor true: want false, got $(cat "$T/$CASE/run.out")"
}
