#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Checks of the project pack and changes to it while a card runs.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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
  packget lint lint && fail "a strict read reused the card result"
  # Only the CLI dispatch can show that check stays strict with an inherited card id.
  CONVEYOR_CARDRUN=c7 loop check > "$T/$CASE/check" 2>&1 && fail "check accepted the newer fields"
  grep -qF '.models.future: not a field of the schema' "$T/$CASE/check" || fail "check missed the unknown field"
  LOOPCARD=1
  tuned '.models.typo = true' packget lint lint && fail "card accepted a typo"
  tuned '.models = {allowed: false}' packget lint lint && fail "card accepted invalid models"
  commit=$(git -C "$R" rev-parse HEAD) || fail "fixture commit"
  OWN=old
  tune --arg commit "$commit" '.plugin = {commit:$commit}' || fail "pin the installation"
  packget lint lint && fail "an installed card trusted the checkout schema"
  mkdir -p "$VERSIONS/$commit" && ln -s "$R/conveyor" "$VERSIONS/$commit/conveyor" || fail "install the schema"
  packget lint lint || fail "the loop card could not read the newer installed pack"
}
