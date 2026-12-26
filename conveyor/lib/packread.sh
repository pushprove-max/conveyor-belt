# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/prompts.sh, first, so every shell that sources prompts.sh has these.
# One field of the project pack in main's checkout (lib/pack.sh: checked against the schema first). Read when it is
# used, so a pack a card changed counts from the next use; a pack that fails the check fails that use.
# The file is read at every use; the schema is read once, here, as the shell loads its engine code (SCHEMA_OWN), so a
# card goes on with the schema of the code it runs: an engine run from a checkout has main's files under it, and the
# schema of a newer commit can hold a keyword this code's check does not know. A card that switches to new code
# (switchcode(), lib/card.sh) takes the new schema with it (codediff() loads this file again). Only a check that
# passed is kept, keyed on the exact text of both (PACK_OK), so the same text is not checked again and any other
# text, an older copy put back among them, is. A use in a subshell keeps nothing, so packget sets a variable of the
# shell that calls it rather than printing the value. A bash variable cannot hold a NUL byte, so a file with one is
# refused (JSON never holds one) rather than read short.
PACK=$MAIN/.conveyor/project.json
. "$HERE/lib/pack.sh" || exit 1
. "$HERE/lib/pluginpin.sh" || exit 1
PACK_OK=()
# SCHEMA_RD: read's status, 1 for the whole text, 0 for a text cut at a NUL byte; empty when the file could not be read.
SCHEMA_OWN='' SCHEMA_RD=''
{ IFS= read -r -d '' SCHEMA_OWN; SCHEMA_RD=$?; } 2>/dev/null <"$SCHEMA"
# shellcheck disable=SC2034 # NAMED: read by names() (lib/prompts.sh), cleared here when the pack's or the schema's text changes
packok() { # PACK_T is the checked copy. PACK_OK keeps the exact file text.
  local a b raw='' card=''
  [ -f "$PACK" ] || { echo "conveyor pack: $PACK: no such file" >&2; return 1; }
  SCHEMA_T=$SCHEMA_OWN b=$SCHEMA_RD
  [ -n "$b" ] || { echo "conveyor pack: the schema $SCHEMA could not be read when the engine's code was loaded" >&2; return 1; }
  { IFS= read -r -d '' raw; a=$?; } <"$PACK" || return 1
  [ "$a$b" = 11 ] || { echo "conveyor pack: $PACK, or the schema $SCHEMA: not readable JSON: it holds a NUL byte" >&2; return 1; }
  [ "${CMD_RUN:-}" = check.sh ] || card=${CONVEYOR_CARDRUN:-${LOOPCARD:-}}
  [ "${#PACK_OK[@]}" = 2 ] && [ "$raw" = "${PACK_OK[0]}" ] && [ "$SCHEMA_T" = "${PACK_OK[1]}" ] \
    && { [ -n "$card" ] || [ "$PACK_T" = "$raw" ]; } && return 0
  NAMED='' PACK_OK=() PACK_T=$raw
  if ! a=$(packcheck "$PACK" "$raw" "$SCHEMA_T" 2>&1); then
    if [ -z "$card" ] || ! PACK_T=$(packtrim "$a"); then
      printf '%s\n' "$a" >&2; packnewer "$a" >&2; return 1
    fi
    packcheck "$PACK" "$PACK_T" "$SCHEMA_T" || return 1
  fi
  packall || return 1
  PACK_OK=("$raw" "$SCHEMA_T")
}
# Match diagnostics to actual JSON paths: a model name can itself contain dots.
packtrim() { # <packcheck errors>
  local schema=$MAIN/conveyor/schema/pack.schema.json p live status
  [[ $1 == *': not a field of the schema' ]] || return 1
  if [ -n "$OWN" ]; then
    p=$(packruns)
    [[ $p =~ ^[0-9a-f]{40}$ && $p != "$OWN" ]] || return 1
    schema=$VERSIONS/$p/conveyor/schema/pack.schema.json
  fi
  [ -f "$schema" ] || return 1
  { IFS= read -r -d '' live; status=$?; } <"$schema" || return 1
  [ "$status" = 1 ] && [ "$live" != "$SCHEMA_OWN" ] || return 1
  jq -ce --slurpfile newer "$schema" --arg prefix "conveyor pack: $PACK: " --rawfile errors <(printf %s "$1") '
    def field: map(if type == "number" then "[\(.)]" else ".\(.)" end) | join("");
    def declared:
      . as $path | reduce $path[:-1][] as $k ($newer[0];
        if ($k | type) == "number" then .items else .properties[$k] // .additionalProperties end)
      | (.properties[$path[-1]] | type) == "object";
    select(($newer | length) == 1)
    | (reduce paths as $p ({}; .[$prefix + ($p | field) + ": not a field of the schema"] += [$p])) as $index
    | ($errors | split("\n") | map($index[.])) as $matches
    | select(all($matches[]; length == 1 and (.[0] | declared)))
    | delpaths($matches | map(.[0]))' <<<"$PACK_T"
}
# The commit the project runs, read as plain JSON, never through this engine's check (a pack for newer Conveyor fails
# that check, and the commit is what names the newer Conveyor), chosen as engine_at() (foreman/lib.sh) chooses: for a
# pack that follows main or the releases, the commit taken (ENGINE); for any other pack, its plugin.commit. Empty for
# a pack with no plugin key (it runs the checkout, so an engine file a `take` left in .git names no commit it runs),
# for one that cannot be read, and when the file read names none.
packruns() {
  local m='' c=''
  pluginpin "$PACK" m c '' '' || return 0
  case $m in
    commit) printf '%s\n' "$c" ;;
    follow) enginecommit "$ENGINE" ;;
  esac
}
# The line an engine adds to its check's lines <lines> when they name a pack field its schema does not name: the pack
# may be for newer Conveyor than this one (a service left on an older engine). It names the fields, this engine's
# commit and the commit the project runs (packruns()), which the machine's service should run. Nothing for other
# lines, nor when the project runs this very commit, or names none: the field is then a mistake in the pack.
packnewer() { # <lines>
  local f p
  f=$(sed -n 's/^conveyor pack: .*: \(\.[^:]*\): not a field of the schema$/\1/p' <<<"$1" | paste -sd, - | sed 's/,/, /g')
  [ -n "$f" ] || return 0
  p=$(packruns)
  [ -n "$p" ] && [ "$p" != "$OWN" ] || return 0
  echo "conveyor pack: $PACK: this Conveyor ($([ -n "$OWN" ] && echo "commit $OWN" || echo "the code of $HERE")) does not know $f: the pack is for newer Conveyor, commit $p; run conveyor.sh install-service in $MAIN to start the machine's Conveyor on the project's commit"
}
# Every field the schema names, read from the checked text in one jq run (PACK_V: field to value, as packget gives it),
# so a use of the same text, in this shell or a subshell started after, starts no program for it. A field the schema
# does not name (under additionalProperties), whose read fails (a field under one of another type: checks as an array)
# or whose value holds a NUL (\u0000 in the pack) is read by its own run, as before, failing as it did.
declare -gA PACK_V=()
packall() {
  local x_ i_
  PACK_V=()
  mapfile -d '' -t x_ < <(jq -js '.[0] as $v | .[1] as $s | def fields: (.properties // {}) | to_entries[]
      | .key as $k | select($k | contains(".") | not) | $k, (.value | fields | "\($k).\(.)");
    ($s | fields as $f | try ([('"$GET"')] | first // "") catch empty | select(explode | all(. != 0)) | $f + "\u0000" + . + "\u0000"),
    "end\u0000"' <<<"$PACK_T"$'\n'"$SCHEMA_T") \
    && [ $((${#x_[@]} % 2)) = 1 ] && [ "${x_[-1]}" = end ] || return 1
  for ((i_ = 0; i_ < ${#x_[@]} - 1; i_ += 2)); do PACK_V[${x_[i_]}]=${x_[i_ + 1]}; done
}
# Several fields are read in one jq run (each value ended by a NUL), so a step that needs many starts one program; one
# whose fields are all in PACK_V starts none.
packget() { # <field> <variable> [<field> <variable>]...: sets each variable to its field's value (both texts on jq's input, not as arguments)
  local f_=() v_=() x_=() i_
  while [ $# -ge 2 ]; do f_+=("$1"); v_+=("$2"); shift 2; done
  packok || return 1
  for i_ in "${f_[@]}"; do [[ -v PACK_V[$i_] ]] || break; x_+=("${PACK_V[$i_]}"); done
  [ "${#x_[@]}" = "${#f_[@]}" ] || { x_=(); mapfile -d '' -t x_ < <(jq -js '.[0] as $v | .[1] as $s | $ARGS.positional[] as $f | ([('"$GET"')] | first // "") + "\u0000"' \
      --args "${f_[@]}" <<<"$PACK_T"$'\n'"$SCHEMA_T") && [ "${#x_[@]}" = "${#f_[@]}" ]; } || return 1
  for i_ in "${!v_[@]}"; do printf -v "${v_[i_]}" '%s' "${x_[i_]}"; done
}

TESTNOTYET='no test ran because the project has no tests yet'
testconfigured() { # <command asking to run tests>
  local tc
  packget test.command tc || return 1
  [ -n "$tc" ] || { echo "conveyor: $1: $TESTNOTYET" >&2; return 2; }
}
