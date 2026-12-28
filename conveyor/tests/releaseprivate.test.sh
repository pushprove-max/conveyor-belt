#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the privacy check of `conveyor.sh release <version>` in a repository that is private on GitHub, and
# the same release in a public one. Its fixture is releaseboard.test.sh's runsetup (release.test.sh's cutsetup), with
# covcmd's coverage map. More cases of the check in a public repository are release.test.sh's t_cutprivacy and
# t_cutallow, and releasecov.test.sh's t_relcovprivacy for the coverage map.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"

# The release command used to get no current inputs, especially on the suite host.
t_relmanifest() {
  setup '[]'
  covcmd 'cat "$CONVEYOR_COVERAGE_INPUTS" > cov.jsonl'
  fx_wt ':' cov.jsonl old a.test.sh test
  git -C "$R" tag v1.0.0 || fail "release tag"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in 'cd "$R" && . "$HERE/lib/suitehost.sh" && . "$HERE/lib/relrun.sh" && . "$HERE/lib/relcov.sh" || exit 9
    lasttag() { echo v1.0.0; }
    relrec() { :; }
    hoststep() { :; }
    hostin() { bash -c "$1"; }
    hostssh() { bash -c "$1"; }
    SH_D="D=$(hostq "$CARDS/box")"
    k=$(tc_key a.test.sh) && mkdir -p "$ST/testcache/v1" "$CARDS/box/wt" "$CARDS/release" || exit 1
    printf "F lib/a.js\nD src\nm /outside\tmissing\n" > "$ST/testcache/v1/$k-$(printf "1%.0s" {1..64})"
    for SH_KIND in local ssh; do
      relcov release "$FXWT" HEAD
      cut -f3- "$FXWT/cov.jsonl" > "$STUB/$SH_KIND" || exit 1
    done'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/local")" = $'a.test.sh\ta.test.sh\tlib/a.js\tsrc/' ] &&
    cmp "$STUB/local" "$STUB/ssh" || fail "local and remote map inputs: $(cat "$T/$CASE/run.out" "$STUB/local" "$STUB/ssh" 2>&1)"
}

# A forced text diff exposed compressed bytes as terms. Only the mixed commit's text and the message should hit.
t_relmedia() {
  local msg; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" && printf '\0Zed\n' > "$R/docs/a.PNG" && git -C "$R" add -A && git -C "$R" commit -qm 'add image' \
    && git -C "$R" commit --allow-empty -qm 'mention Zed' && msg=$(git -C "$R" rev-parse HEAD) \
    && printf '\0pixels\n' > "$R/docs/a.PNG" && echo Zed > "$R/new.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'update image and text' \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the media fixture could not be made"
  cutrefused 1.1.0 "commits since v1.0.0: ${O:0:12} ${msg:0:12} [(]run"
}

# Bug (#1956): in a private repository, the release ran the privacy check over every tracked file and each commit
# since the last tag. Bug (#2814): it still checked the release notes and the coverage map there, so a private
# repository whose notes hold a host term could not be released, and its release went out without the map, though
# nothing of a private repository is public. The check runs only when the repository is public on GitHub (privmode()):
# with a hit in each of the notes, the tracked files, the commits and the map, the public release is refused for the
# first three (a refused release makes no map: the map's own public case is t_relcovprivacy), and the private one goes
# out with the notes and the map as they are.
t_relprivate() {
  local out t tok AT=@ cov; export XDG_CONFIG_HOME=$T/$CASE/config; runsetup true
  cov="a case of other${AT}mail.io"; covcmd "echo '$cov' > cov.jsonl"
  tok=ghp_$(printf 'a%.0s' {1..36}) # put together here, so this file holds no token itself
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$ST/release" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" && printf 'Zed\nask someone%sgmail.com\n%s\n' "$AT" "$tok" > "$R/new.txt" && git -C "$R" add -A \
    && git -C "$R" commit -qm "test: Zed asks someone${AT}gmail.com" && git -C "$R" push -q origin main \
    && printf '# 1.1.0\n\n## Fixes\n\n- A fix for Zed\n' > "$ST/release/1.1.0.md" || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -qF "the privacy check finds something in the release notes, $ST/release/1.1.0.md, which the GitHub release publishes" <<<"$out" \
    && grep -q 'privacy check finds something in the tracked files.*new.txt' <<<"$out" && grep -q 'privacy check finds something in commits since v1.0.0' <<<"$out" \
    && [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] || fail "release 1.1.0 in a public repository was not refused for each of its notes, tracked files and commits, or was tagged: $out"
  echo PRIVATE > "$STUB/visibility" && rm -f "$ST/privacy-visibility.json" || fail "the fixture could not be made" # the public read above is kept for an hour
  out=$(loop release 1.1.0 2>&1) && t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}') \
    || fail "release 1.1.0 in a private repository was refused for a term, an email or a token in its notes, tracked files or commits: $out"
  ! grep -q 'privacy check finds' <<<"$out" && [ "$(git -C "$T/$CASE/origin" show "$t:cov.jsonl" 2>&1)" = "$cov" ] && cmp -s <(git -C "$T/$CASE/origin" show "$t:docs/releases/1.1.0.md") "$ST/release/1.1.0.md" \
    || fail "release 1.1.0 in a private repository ran the privacy check, left out its coverage map, or did not publish its notes: $(git -C "$T/$CASE/origin" show --stat "$t" 2>&1): $out"
}

# Bug (#2814 follow-up): release read the visibility once, before the suite, and a read after it would take the kept
# private row while it is under an hour old. A private repository that turned public while the suite ran had its saved
# notes, which hold a host term, committed and pushed with no privacy check. The suite here turns the repository public
# on GitHub and leaves the private row the release's first read kept, still new (an expired row is asked of gh anyway):
# the release is refused, and nothing is tagged or pushed.
t_relturnspublic() {
  export XDG_CONFIG_HOME=$T/$CASE/config
  cutsetup 'echo PUBLIC > "$STUB/visibility" && jq -e ".visibility == \"private\"" "$ST/privacy-visibility.json" > /dev/null' # the kept row: private, and new
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$ST/release" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PRIVATE > "$STUB/visibility" && printf '# 1.1.0\n\n## Fixes\n\n- A fix for Zed\n' > "$ST/release/1.1.0.md" || fail "the fixture could not be made"
  cutrefused 1.1.0 'after the suite, GitHub says the repository is public, or could not say'
  [ "$(cat "$STUB/visibility")" = PUBLIC ] || fail "the suite did not run, so the repository never turned public while it ran"
}

# Bug (#2814 follow-up): release asked GitHub for the visibility after its last read of the checkout, so an edit saved
# to the tracked docs/releases/1.1.0.md while that slow request ran was written over by the saved notes, unread. The
# gh stub saves such an edit when it is asked the visibility after the suite: the release is refused, the edit kept.
t_releditbeforevisibility() {
  local edit='an edit saved by hand'
  cutsetup 'touch "$STUB/suite-done"'
  mkdir -p "$ST/release" && printf '# 1.1.0\n\n## Fixes\n\n- A saved fix\n' > "$ST/release/1.1.0.md" && mv "$STUB/gh" "$STUB/gh-cut" \
    && printf '%s\n' '#!/usr/bin/env bash' "[ \"\$1 \$2\" != 'repo view' ] || [ ! -e \"\$STUB/suite-done\" ] || echo '$edit' >> \"\$R/docs/releases/1.1.0.md\"" \
      'exec "$STUB/gh-cut" "$@"' > "$STUB/gh" && chmod +x "$STUB/gh" || fail "the fixture could not be made" # stub: cutsetup's gh, which also saves an edit while the visibility is asked after the suite
  cutrefused 1.1.0 'the checkout moved or changed while the suite ran'
  [ "$(tail -n 1 "$R/docs/releases/1.1.0.md")" = "$edit" ] || fail "the edit saved while the visibility was asked is gone: $(cat "$R/docs/releases/1.1.0.md")"
}
