#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

shotsproduct() {
  ckpt after_build
  mkdir -p "$FXWT/src" && echo change > "$FXWT/src/view.js" || fail "product change"
}

shotsblock() {
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  fx_in "${1:-}"'
    block c7 7 "$FXWT" "review 1: the second line is not the one the issue asks for"'
  [ -s "$ST/kept/c7/c7.patch" ] || fail "block lost the staged patch"
}

# A review block used to lose both screenshots unless the card waited for approval.
t_shotsvisibleoff() {
  shotsproduct
  local dir=$ST/kept/c7/shots after before
  after=$(git hash-object "$FXWT/a.txt")
  before=$(git -C "$FXWT" rev-parse HEAD:a.txt)
  tune '.review.screenshots = {dir:"renders", command:"mkdir -p renders && cp a.txt renders/view.png", before:true}' || fail "shots pack"
  shotsblock
  jq -e --arg a "$after.png" --arg b "$before.png" '.shots[] | select(.file == $a and .beforeFile == $b)' "$dir/shots.json" >/dev/null &&
    [ -s "$dir/$after.png" ] && [ -s "$dir/$before.png" ] || fail "review block did not pair the changed view with its base"
}

# Running the command again would overwrite the project's own After image.
t_shotsalreadywritten() {
  shotsproduct
  tune '.review.screenshots = {dir:"renders", command:"echo replacement > renders/view.png"}' || fail "shots pack"
  local image=$FXWT/renders/view.png
  mkdir "$FXWT/renders" && echo original > "$image" || fail "fixture image"
  local hash
  hash=$(git hash-object "$image")
  shotsblock
  jq -e --arg a "$hash.png" '.shots[] | select(.file == $a and .beforeFile == null)' "$ST/kept/c7/shots/shots.json" >/dev/null ||
    fail "block lost or replaced the project's own screenshot"
}

# An empty SHOTDIR hides an accidental call because keepshots rejects the worktree root.
t_shotsunset() {
  shotsproduct
  shotsblock 'keepshots() { touch "$ST/captured"; }'
  [ ! -e "$ST/captured" ] && [ ! -e "$ST/kept/c7/shots" ] || fail "block attempted capture without review.screenshots"
}

# A docs-only patch must not start the project's screenshot command.
t_shotsdocs() {
  ckpt after_build
  git -C "$FXWT" restore --staged --worktree a.txt || fail "remove fixture change"
  mkdir -p "$FXWT/docs" && echo text > "$FXWT/docs/x.md" || fail "docs change"
  tune '.review.screenshots = {dir:"renders", command:"touch ../captured"}' || fail "shots pack"
  shotsblock
  [ ! -e "$T/$CASE/cards/captured" ] || fail "block ran capture for docs"
}

# A second block must see the blocked record and return while the first command still waits.
t_shotsunlocked() {
  shotsproduct
  mkfifo "$FXWT.ready" "$FXWT.resume" || fail "capture barriers"
  tune '.review.screenshots = {dir:"renders", command:"echo ready > ../c7.ready && read -r -t 10 < ../c7.resume && mkdir renders && touch renders/view.png"}' || fail "shots pack"
  fx_in '
    exec {ready}<>"$FXWT.ready" {resume}<>"$FXWT.resume"
    block c7 7 "$FXWT" first &
    pid=$!
    read -r -t 10 <&"$ready" && block c7 7 "$FXWT" second
    rc=$?
    echo resume >&"$resume"
    wait "$pid" && [ "$rc" = 2 ]
  '
  [ "$RC" = 0 ] && [ -s "$ST/kept/c7/shots/shots.json" ] || fail "second block could not finish during capture"
}
