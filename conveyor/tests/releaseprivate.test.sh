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

# Prep used to draft and test before reporting tracked hits, and release hid all but five.
t_relprepprivacy() {
  local out hit n cmd
  export XDG_CONFIG_HOME=$T/$CASE/config
  runsetup true
  relmodel '- A fix'
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo 'case:FixtureTerm' > "$STUB/terms" &&
    jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" &&
    echo PUBLIC > "$STUB/visibility" || fail "public privacy fixture"
  out=$(loop release-prep 1.1.0 2>&1) && [ "$(cat "$STUB/full-at")" = "$O" ] &&
    ! grep -q 'allow-commit' <<<"$out" || fail "clean prep did not test the fetched commit: $out"
  printf 'FixtureTerm %s\n' {1..6} > "$R/sample.txt" && git -C "$R" add sample.txt &&
    git -C "$R" commit -qm 'add sample' && git -C "$R" push -q origin main &&
    hit=$(git -C "$R" rev-parse --short=12 HEAD) || fail "push tracked hits"
  # No notes for 1.2.0. Clean the local copy only, so prep must read the remote commit.
  for cmd in release release-prep; do
    if [ "$cmd" = release-prep ]; then : > "$R/sample.txt"; fi
    out=$(loop "$cmd" 1.2.0 2>&1)
    [ $? = 1 ] && [ ! -e "$STUB/notes-prompt" ] && [ "$(cat "$STUB/full-at")" = "$O" ] ||
      fail "$cmd drafted or tested despite tracked hits: $out"
    for n in {1..6}; do
      grep -q "tracked files, or cannot read one: sample\.txt:$n: private term (terms file line 1)$" <<<"$out" ||
        fail "$cmd did not name sample.txt:$n on its own line: $out"
    done
  done
  git -C "$R" commit -qam 'clear sample' && git -C "$R" push -q origin main || fail "clear tracked hits"
  out=$(loop release-prep 1.1.0 2>&1) && grep -q "owner's yes.*--allow-commit $hit" <<<"$out" &&
    [ "$(cat "$STUB/full-at")" = "$(git -C "$R" rev-parse HEAD)" ] ||
    fail "prep must warn about pushed $hit and still test the clean head: $out"
}

# A forced text diff exposed compressed bytes as terms. Only the mixed commit's text and the message should hit.
t_relmedia() {
  local msg; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo 'case:Zed' > "$STUB/terms" && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" && printf '\0Zed\n' > "$R/docs/a.PNG" && git -C "$R" add -A && git -C "$R" commit -qm 'add image' \
    && git -C "$R" commit --allow-empty -qm 'mention Zed' && msg=$(git -C "$R" rev-parse HEAD) \
    && printf '\0pixels\n' > "$R/docs/a.PNG" && echo Zed > "$R/new.txt" && git -C "$R" add -A && git -C "$R" commit -qm 'update image and text' \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the media fixture could not be made"
  cutrefused 1.1.0 "commits since v1.0.0: ${O:0:12} [(]run" "commits since v1.0.0: ${msg:0:12} [(]run"
  jq -e '[.reasons[] | select(contains("commits since v1.0.0:"))] | length == 2' "$T/$CASE/cards/release/run.json" > /dev/null ||
    fail "the image-only commit was reported as a privacy hit"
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

# Samples in a test helper used to stop releases. A mixed commit must still expose product and message hits.
t_reltestsamples() {
  setup '[]'
  # CamelCase words are samples, but an AWS key can be random even with no digits.
  local at=@ home=/home sample key=AKIA words=FakeSecretForTestingOnly
  sample="fixture${at}sample.invalid $home/invented/path ghp_$(printf '%036d' 7)"
  mkdir -p "$R/tests/helpers" && echo 'privateword' > "$STUB/terms" \
    && git -C "$R" tag samplebase \
    && printf '%s\n' "$sample" "xoxb-1234567890-1234567890-$words" "sk-$words$words" > "$R/tests/helpers/data.js" \
    && git -C "$R" add tests && git -C "$R" commit -qm samples \
    && echo "$sample" >> "$R/tests/helpers/data.js" && echo "$sample" > "$R/app.js" \
    && git -C "$R" add app.js tests && git -C "$R" commit -qm mixed \
    && git -C "$R" commit -q --allow-empty -m "$sample" \
    && printf '%s\n' privateword "$home/checkaccount/path" "writer${at}example.com" "${key}W7FCDX4RKM2LQ3VZ" "${key}QWRTYUPLKMJNHGFD" > "$R/live.test.js" \
    && git -C "$R" add live.test.js && GIT_AUTHOR_EMAIL="writer${at}example.com" git -C "$R" commit -qm live \
    || fail "could not make the test and product commits"
  fx_in 'cd "$R" || exit 9
    id() { if [ "$1" = -un ]; then echo checkaccount; else command id "$@"; fi; }
    why=() allow=() passed=()
    relprivacy "$(git rev-parse HEAD)" samplebase "$STUB/terms" samplebase
    result=${why[*]}
    echo "$result"
    [[ $result != *"tests/helpers/data.js"* && $result != *"$(git rev-parse --short=12 HEAD~3)"* &&
       $result == *"$(git rev-parse --short=12 HEAD~2) (app.js)"* &&
       $result == *"$(git rev-parse --short=12 HEAD~1) (its message)"* &&
       $result == *"$(git rev-parse --short=12 HEAD) (live.test.js)"* &&
       $result == *"live.test.js:1: private term"* && $result == *"live.test.js:2: home path"* &&
       $result == *"live.test.js:3: email"* && $result == *"live.test.js:4: token"* &&
       $result == *"live.test.js:5: token"* &&
       $result != *"checkaccount"* && $result != *"writer@"* ]]'
  [ "$RC" = 0 ] || fail "sample refused, real hit missed or identity printed: $(cat "$T/$CASE/run.out")"
}

# Bug (#4603): release refused a public release for emails and private terms inside bundled third-party libraries.
# With linguist-vendored set in the released commit's .gitattributes, email and private term hits in the vendored file
# and the commit that added it (and its merge commit) are passed over, and the output reports the count and file name.
t_relvendoredpass() {
  local out AT=@; export XDG_CONFIG_HOME=$T/$CASE/config; runsetup true
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$R/vendor/lib" && echo 'case:Zed' > "$STUB/terms" \
    && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" \
    && printf 'vendor/** linguist-vendored\n' > "$R/.gitattributes" \
    && printf '/* copyright author%sgmail.com */\nfunction Zed(){}\n' "$AT" > "$R/vendor/lib/pkg.min.js" \
    && git -C "$R" checkout -qb side-v \
    && git -C "$R" add -A && git -C "$R" commit -qm 'chore: add bundled lib' \
    && git -C "$R" checkout -q main && git -C "$R" merge -q --no-ff side-v -m 'merge bundled lib' \
    && git -C "$R" push -q origin main || fail "the vendored fixture could not be made"
  out=$(loop release 1.1.0 2>&1) || fail "release 1.1.0 refused email/term in vendored file: $out"
  grep -qF 'the privacy check passed over 2 hits in vendored files: vendor/lib/pkg.min.js (2)' <<<"$out" \
    && grep -qF 'the privacy check passed over 4 hits in vendored files in commits since v1.0.0: vendor/lib/pkg.min.js (4)' <<<"$out" \
    && ! grep -qF "author${AT}gmail.com" <<<"$out" && ! grep -qF 'Zed' <<<"$out" \
    || fail "release 1.1.0 output missing vendored summary or leaked matched text: $out"
}

# Bug (#4603): a token or home path inside a linguist-vendored file must still refuse the release.
t_relvendoredtoken() {
  local tok H=/home; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true
  tok=ghp_$(printf 'a%.0s' {1..36}) # put together here, so this file holds no token itself
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$R/vendor/lib" && echo 'case:Zed' > "$STUB/terms" \
    && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" \
    && printf 'vendor/** linguist-vendored\n' > "$R/.gitattributes" \
    && printf 'const k = "%s";\nconst p = "%s/alice/x";\n' "$tok" "$H" > "$R/vendor/lib/pkg.min.js" \
    && git -C "$R" add -A && git -C "$R" commit -qm 'chore: add bad vendored lib' \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the vendored token fixture could not be made"
  cutrefused 1.1.0 'tracked files.*vendor/lib/pkg\.min\.js:1: token' 'tracked files.*vendor/lib/pkg\.min\.js:2: home path' \
    "commits since v1.0.0: ${O:0:12}"
}

# Bug (#4603): the same email or term in a non-vendored file, a file with -linguist-vendored, or a commit message must
# still refuse the release.
t_relvendorednonvend() {
  local c1 c2 c3 AT=@; export XDG_CONFIG_HOME=$T/$CASE/config; cutsetup true
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$R/vendor/lib" && echo 'case:Zed' > "$STUB/terms" \
    && jq -n --arg t "$STUB/terms" '{terms: $t}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && echo PUBLIC > "$STUB/visibility" \
    && printf 'vendor/** linguist-vendored\nvendor/lib/ours.js -linguist-vendored\n' > "$R/.gitattributes" \
    && printf 'ask someone%sgmail.com\n' "$AT" > "$R/app.js" \
    && git -C "$R" add -A && git -C "$R" commit -qm 'feat: add app' && c1=$(git -C "$R" rev-parse HEAD) \
    && printf 'Zed\n' > "$R/vendor/lib/ours.js" \
    && git -C "$R" add -A && git -C "$R" commit -qm 'feat: add unvendored file' && c2=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" commit --allow-empty -qm 'chore: mention Zed' && c3=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the non-vendored fixture could not be made"
  cutrefused 1.1.0 'tracked files.*app\.js:1: email' 'tracked files.*vendor/lib/ours\.js:1: private term' \
    "commits since v1.0.0: ${c3:0:12}" "commits since v1.0.0: ${c2:0:12}" "commits since v1.0.0: ${c1:0:12}"
}

# Bug (#4603, E2): relprivacy silently passed when privacy/check.sh exited with an unexpected non-zero code (e.g. 137)
# on commit messages/non-vendored diffs, or exited non-zero with empty output on tracked vendored or non-vendored files.
t_relvendoredfail() {
  local c d=$T/$CASE/fakehere
  setup '[]'
  mkdir -p "$R/vendor/lib" "$d/privacy" || fail "the fixture could not be made"
  printf 'vendor/** linguist-vendored\n' > "$R/.gitattributes"
  printf 'ok\n' > "$R/app.js"
  printf 'ok\n' > "$R/vendor/lib/pkg.min.js"
  git -C "$R" add -A && git -C "$R" commit -qm 'base' && git -C "$R" tag v1.0.0 \
    && printf 'next\n' > "$R/app.js" && printf 'next\n' > "$R/vendor/lib/pkg.min.js" \
    && git -C "$R" add -A && git -C "$R" commit -qm 'change both' && c=$(git -C "$R" rev-parse HEAD) \
    || fail "the git fixture could not be made"
  cat > "$d/privacy/check.sh" <<'EOF'
#!/usr/bin/env bash
case "${MODE:-}" in
  vend-empty) for a in "$@"; do [ "$a" = --vendored ] && exit 137; done; exit 0 ;;
  nonvend-empty) for a in "$@"; do [ "$a" = --vendored ] && exit 0; done; exit 137 ;;
  commit-137) [ "${1-}" = - ] && exit 137; exit 0 ;;
  commit-137-vend-1) [ "${1-}" = - ] && exit 137; for a in "$@"; do [ "$a" = --vendored ] && exit 1; done; exit 0 ;;
esac
exit 0
EOF
  chmod +x "$d/privacy/check.sh"
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "cd \"\$R\" && . \"\$HERE/lib/relprivacy.sh\" || exit 9
    HERE='$d'
    sha='$c' last=v1.0.0
    export MODE=vend-empty; why=() allow=() passed=()
    relprivacy \"\$sha\" \"\$last\" ''
    printf -v w '%s\n' \"\${why[@]}\"
    grep -qE 'tracked files, or cannot read one: privacy check exited [0-9]+' <<<\"\$w\" || { echo \"case1: \${why[*]}\"; exit 1; }
    export MODE=nonvend-empty; why=() allow=() passed=()
    relprivacy \"\$sha\" \"\$last\" ''
    printf -v w '%s\n' \"\${why[@]}\"
    grep -qE 'tracked files, or cannot read one: privacy check exited [0-9]+' <<<\"\$w\" || { echo \"case2: \${why[*]}\"; exit 1; }
    export MODE=commit-137; why=() allow=(\"$c\") passed=()
    relprivacy \"\$sha\" \"\$last\" ''
    printf -v w '%s\n' \"\${why[@]}\"
    grep -qF 'commits since v1.0.0: ${c:0:12} (the check failed)' <<<\"\$w\" && [ \"\${#passed[@]}\" = 0 ] || { echo \"case3: \${why[*]} passed=\${passed[*]}\"; exit 1; }
    export MODE=commit-137-vend-1; why=() allow=(\"$c\") passed=()
    relprivacy \"\$sha\" \"\$last\" ''
    printf -v w '%s\n' \"\${why[@]}\"
    grep -qF 'commits since v1.0.0: ${c:0:12} (the check failed)' <<<\"\$w\" && [ \"\${#passed[@]}\" = 0 ] || { echo \"case4: \${why[*]} passed=\${passed[*]}\"; exit 1; }"
  [ "$RC" = 0 ] || fail "relprivacy did not fail closed on unexpected exit codes: $(cat "$T/$CASE/run.out")"
}
