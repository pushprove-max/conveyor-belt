#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: doctor's exit status with the repository's merge setting (doctormerge(), lib/setup.sh). Its own file,
# to keep landas.test.sh under the 600 lines a case file may have. The helpers are doctor.test.sh's (doctordone) and
# setup.test.sh's (sample).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bug it catches: doctor() dropped the return of doctormerge(), so it passed with merge commits off. The test project of
# t_landmergeoff (landmerge.test.sh) fails doctor for other reasons, which hides that. Here it is the sample set up with
# its pin (doctordone), whose doctor passes, so the merge setting alone gives the exit: 1 when it is false, 0 when it
# is true, and 0 when GitHub gives no answer.
t_landmergeexit() {
  local X out rc a
  doctordone
  # A service whose conveyor.sh is there is no missing piece (as in t_doctor).
  mkdir -p "$XDG_CONFIG_HOME/systemd/user" "$T/$CASE/mgh" && printf '[Service]\nExecStart="/bin/bash" "%s" machine\n' "$V/$B/conveyor/conveyor.sh" > "$XDG_CONFIG_HOME/systemd/user/conveyor-machine.service" \
    && jq '.push.landAs = "pr"' "$S/.conveyor/project.json" > "$T/$CASE/pack" && cp "$T/$CASE/pack" "$S/.conveyor/project.json" \
    || fail "the fixture could not be made"
  # $T/$CASE/allow holds the mergeCommitAllowed the stub gives to the graphql read (no file: the call gives nothing).
  # stub: GitHub's repository settings, which the sample's gh stub does not answer
  printf '#!/usr/bin/env bash\n[[ "$*" = "api graphql "*" --jq .data.repository.mergeCommitAllowed" ]] || exec "%s/gh" "$@"\n[ -e "%s/allow" ] && cat "%s/allow"\n' "$G" "$T/$CASE" "$T/$CASE" > "$T/$CASE/mgh/gh" \
    && chmod +x "$T/$CASE/mgh/gh" || fail "the gh stub was not made"
  for a in false true none; do
    if [ $a = none ]; then rm -f "$T/$CASE/allow"; else echo $a > "$T/$CASE/allow"; fi
    out=$(cd "$S" && PATH=$T/$CASE/mgh:$PATH bash "$X" doctor 2>&1); rc=$?
    case $a in
      false) [ $rc = 1 ] && [ "$(grep -c '^missing' <<<"$out")" = 1 ] && grep -q '^missing: merge commits allowed on the repository' <<<"$out" \
        || fail "doctor with Land as pr and mergeCommitAllowed false did not fail on that fault alone (exit $rc): $out" ;;
      true) [ $rc = 0 ] && grep -qx 'ok: the repository allows merge commits, which Land as pr needs to merge its pull request' <<<"$out" \
        || fail "doctor with Land as pr and mergeCommitAllowed true did not pass (exit $rc): $out" ;;
      none) [ $rc = 0 ] && grep -q '^not checked: whether the repository allows merge commits' <<<"$out" \
        || fail "doctor with Land as pr and no answer from GitHub did not pass with the not checked line (exit $rc): $out" ;;
    esac
  done
}
