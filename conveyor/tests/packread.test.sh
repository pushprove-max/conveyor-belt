#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Checks of the project pack and changes to it while a card runs.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# Host lookups in subshells used to repeat the schema check for the same write.
t_packprivhere() {
  setup '[]'
  git -C "$R" remote set-url origin https://github.com/o/r.git || fail "set origin"
  fx_in '
    unset GH_HOST
    REMOTE=origin
    PACK_OK=()
    python3() {
      if [ "${5:-}" = check-text ]; then echo checked >> "$STUB/checks"; fi
      command python3 "$@"
    }
    privhere o/r "issue comment" issue comment 7 --body hello &&
      grep -c checked "$STUB/checks" &&
      echo >> "$PACK" &&
      privhere o/r "issue comment" issue comment 7 --body hello &&
      grep -c checked "$STUB/checks"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'1\n2' ] \
    || fail "expected one check per pack text (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A sibling lands new pack fields while a card still runs the old reader.
t_packskew() {
  setup '[]'
  local -x MAIN=$R HERE=$SRC OWN='' CONVEYOR_CARDRUN='' LOOPCARD='' VERSIONS=$R/versions
  local lint models commit
  . "$SRC/lib/packread.sh"
  mkdir -p "$R/conveyor/schema" && jq '.properties.models.properties.future = {type:"boolean", futureKeyword:true}
    | .properties.pick.properties.builder.additionalProperties.properties.future = {type:"string"}' "$SCHEMA" > "$R/conveyor/schema/pack.schema.json" || fail "new schema"
  tune '.models.future = true | .pick.builder["model.2"].future = "added" | .lint = {commands:[]}' || fail "new pack"
  CONVEYOR_CARDRUN=c7
  packget lint lint models models && [ "$lint" = '{"commands":[]}' ] \
    && jq -e 'has("future") | not' <<<"$models" >/dev/null || fail "new fields blocked the card or leaked into models"
  CONVEYOR_CARDRUN=''
  packget lint lint || fail "the running engine stopped reading the pack after the card"
  loop control hold 7 >/dev/null && loop control release 7 >/dev/null || fail "unknown fields blocked control release"
  # Only the CLI dispatch can show that check stays strict with an inherited card id.
  CONVEYOR_CARDRUN=c7 loop check > "$T/$CASE/check" 2>&1 && fail "check accepted the newer fields"
  grep -qF '.models.future: not a field of the schema' "$T/$CASE/check" || fail "check missed the unknown field"
  LOOPCARD=1
  tuned '.models.typo = true' loop check > "$T/$CASE/typo" 2>&1 && fail "check accepted a typo"
  grep -qF '.models.typo: not a field of the schema' "$T/$CASE/typo" || fail "check did not name the typo"
  tuned '.models = {allowed: false}' packget lint lint && fail "card accepted invalid models"
  commit=$(git -C "$R" rev-parse HEAD) || fail "fixture commit"
  OWN=old
  tune --arg commit "$commit" '.plugin = {commit:$commit}' || fail "pin the installation"
  packget lint lint || fail "the installed engine stopped before it could take the new schema"
  mkdir -p "$VERSIONS/$commit" && ln -s "$R/conveyor" "$VERSIONS/$commit/conveyor" || fail "install the schema"
  packget lint lint || fail "the loop card could not read the newer installed pack"
  # Doctor must report what the service reads, even though check rejects the new fields.
  (
    . "$SRC/lib/install.sh" || exit 1
    servedhere() { return 0; }
    machinecommit() { echo "$service"; }
    service=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    mkdir -p "$VERSIONS/$service" && ln -s "$SRC" "$VERSIONS/$service/conveyor" || exit 1
    [ -z "$(machinerefuses)" ] &&
      tuned 'del(.models.future, .pick.builder["model.2"].future) | .models.allowed = false' machinerefuses |
        grep -qF .models.allowed
  ) || fail "doctor refused ignored fields or missed an invalid known value"
}

# The old engine must be able to push the schema before its replacement applies the field.
t_packlanding() {
  setup '[]'
  # A second landing for the same path must replace the first deferred value.
  echo '[{"path":["review","pageFiles"],"value":["old/"]}]' > "$R/.conveyor/pack-pending.json"
  git -C "$R" add -f .conveyor/project.json .conveyor/pack-pending.json || fail "track the fixture pack before branching"
  fx_wt 'mkdir -p conveyor/schema &&
    jq . "$SRC/schema/pack.schema.json" > conveyor/schema/pack.schema.json &&
    git add -f conveyor/schema/pack.schema.json &&
    jq ".review.pageFiles = [\".claude/dashboard/\"]" .conveyor/project.json > next && mv next .conveyor/project.json' seed start
  fx_in 'cd "$R" || exit 1
    poststart() { :; }
    SCHEMA_OWN=$(jq "del(.properties.review.properties.pageFiles)" "$SCHEMA") || exit 1
    locked land c7 7 "$FXWT" "new setting" "{}" &&
    packfollow && test -f .conveyor/pack-pending.json &&
    packcheck "$PACK" "$(<"$PACK")" "$SCHEMA_OWN" && names &&
    push c7 7 && test "$(git rev-parse origin/main)" = "$(git rev-parse HEAD)" || exit 2
    SCHEMA_OWN=$(<conveyor/schema/pack.schema.json)
    # A heals fix owns the turn. Waiting here would stall the picker and record a phantom card.
    exec {turn}>>"$HEALSFIX.turn" && flock "$turn" &&
    packfollow && test -f .conveyor/pack-pending.json && exec {turn}>&- || exit 3
    packfollow && test ! -e .conveyor/pack-pending.json &&
    packget review.pageFiles pages && test "$pages" = "[\".claude/dashboard/\"]"'
  [ "$RC" = 0 ] || fail "the schema or its automatic follow-up did not land ($RC): $(cat "$T/$CASE/run.out")"
}

# A host has no engine schema in its tree. Editing a known field must preserve an unrelated newer one.
t_packhostedit() {
  setup '[]'
  tune '.review.future = true' && git -C "$R" add -f .conveyor/project.json || fail "seed host pack"
  fx_wt 'jq ".review.minReviews = 1" .conveyor/project.json > next && mv next .conveyor/project.json' seed start
  fx_in 'cd "$R" || exit 1
    poststart() { :; }
    locked land c7 7 "$FXWT" "host edit" "{}" &&
    jq -e ".review.future and .review.minReviews == 1" "$PACK" && test ! -e .conveyor/pack-pending.json'
  [ "$RC" = 0 ] || fail "host pack edit lost or refused a newer field: $(cat "$T/$CASE/run.out")"
}

# A concurrent invalid write must stop picks without taking the active push's settings away.
t_packpushread() {
  pushfix false
  # Only a push to the fixture remote shows that the broken write did not stop a later push stage.
  pushnow 'cd "$R" || exit 1
    eval "real$(declare -f pushrules)"
    pushrules() { echo "{" > "$PACK"; realpushrules; }
    push c2 2 || exit 2
    told=""
    packturn && test -n "$nopack"' &&
    [ "$(git -C "$R" rev-parse origin/main)" = "$l2" ] && grep -q "last valid pack" "$T/$CASE/push.out" ||
    fail "the active push lost its pack or picks continued: $(cat "$T/$CASE/push.out")"
}
