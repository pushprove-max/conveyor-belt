#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The project pack reader (pack.sh) against the schema, on a pack of its own (test-pack.json). A host project's own pack
# is checked by that project's .conveyor/project.test.sh (plan D3).
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
PACK=$SRC/test-pack.json
SCHEMA=$SRC/../schema/pack.schema.json
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
pk() { bash "$SRC/pack.sh" "$@"; }
# A copy of the test pack with one jq edit applied.
edited() { jq "$1" "$PACK" > "$T/pack.json" && echo "$T/pack.json"; }

# Bug: a pack missing a required field, top-level or nested, passes the check and the engine reads an empty value.
t_required() {
  for f in $(jq -r '.required[]' "$SCHEMA") labels.built test.command models.allowed.codex; do
    p=$(edited "delpaths([\"$f\" | split(\".\")])")
    out=$(pk check "$p" 2>&1) && fail "a pack without $f passed"
    grep -qF ".$f: missing (required)" <<<"$out" || fail "the failure for a pack without $f does not name it: $out"
    pk get remote "$p" >/dev/null 2>&1 && fail "get read a pack without $f"
  done
  :
}

# Bug: a pack whose field has the wrong type, an unknown (misspelt) field or a value under the schema's minimum passes.
t_mismatch() {
  for e in '.tunables.poll = "30"' '.tunables.poll = 1.5' '.labels.priorities = "P0"' '.push.env.X = 1' '.remote = ""' \
           '.tunables.pol = 30' '.lable = {}' '.tunables.poll = 0' '.productPaths = []'; do
    out=$(pk check "$(edited "$e")" 2>&1) && fail "a pack with $e passed"
    [ -n "$out" ] || fail "a pack with $e failed with no reason"
  done
  out=$(pk check "$(edited '.tunables.pol = 30')" 2>&1); grep -qF '.tunables.pol: not a field of the schema' <<<"$out" || fail "an unknown field is not named: $out"
  echo '{' > "$T/broken.json"; pk check "$T/broken.json" >/dev/null 2>&1 && fail "a pack that is not JSON passed"
  pk check "$T/none.json" >/dev/null 2>&1 && fail "a missing pack passed"
  : > "$T/empty.json"; pk check "$T/empty.json" >/dev/null 2>&1 && fail "an empty pack passed"
  { cat "$PACK"; cat "$PACK"; } > "$T/two.json"; pk check "$T/two.json" >/dev/null 2>&1 && fail "a pack of two JSON documents passed"
  :
}

# Bug (#2992): test.cardSpine, the Card Spine, took a value the card's list cannot read (a string, an item that is no
# path, an empty path), or the test settings took an unknown key beside it; a list of paths, or none, is a pack.
t_cardspine() {
  local e
  for e in '.test.cardSpine = ["a.test.sh", "b/c.test.sh"]' '.test.cardSpine = []'; do
    out=$(pk check "$(edited "$e")" 2>&1) || fail "a pack with $e failed: $out"
  done
  [ "$(pk get test.cardSpine "$(edited '.test.cardSpine = ["a.test.sh"]')")" = '["a.test.sh"]' ] || fail "get does not print the Spine as JSON"
  for e in '.test.cardSpine = "a.test.sh"|.test.cardSpine: ' '.test.cardSpine = [1]|.test.cardSpine[0]: ' \
           '.test.cardSpine = [""]|.test.cardSpine[0]: shorter than 1' '.test.cardSpines = ["a.test.sh"]|.test.cardSpines: not a field of the schema'; do
    out=$(pk check "$(edited "${e%%|*}")" 2>&1) && fail "a pack with ${e%%|*} passed"
    grep -qF "${e#*|}" <<<"$out" || fail "the failure for ${e%%|*} does not name ${e#*|}: $out"
  done
}

# Bug: get prints the wrong thing: a string quoted, a list not as JSON, no default for a field left out, or a value
# for a field the schema does not name.
t_get() {
  [ "$(pk get labels.built "$PACK")" = awaiting-deploy ] || fail "labels.built: $(pk get labels.built "$PACK")"
  [ "$(pk get productPaths "$PACK")" = '["src/","shared/","lambdas/","infra/","web/","ml/"]' ] || fail "productPaths: $(pk get productPaths "$PACK")"
  p=$(edited 'del(.tunables, .checks)')
  [ "$(pk get tunables.poll "$p")" = 30 ] || fail "the default of tunables.poll: $(pk get tunables.poll "$p")"
  [ "$(pk get checks "$p")" = '[]' ] || fail "the default of checks: $(pk get checks "$p")"
  [ "$(pk get tunables.closeWait "$(edited '.tunables.closeWait = 0')")" = 0 ] || fail "a set 0 was read as unset"
  # Bug: a default of false (`false // empty` in jq) printed nothing, as if the schema had no default.
  [ "$(pk get test.slowIssues "$(edited 'del(.test.slowIssues)')")" = false ] || fail "the default false of test.slowIssues: $(pk get test.slowIssues "$T/pack.json")"
  [ -z "$(pk get foreman "$PACK")" ] || fail "an unset field with no default printed something"
  pk get tunables.nope "$PACK" >/dev/null 2>&1; [ $? = 2 ] || fail "a field the schema does not name was not refused with exit 2"
  # The pack is found from the current directory's checkout when no path is given.
  git init -q "$T/co" && mkdir -p "$T/co/.conveyor" "$T/co/sub" && jq '.defaultBranch = "trunk"' "$PACK" > "$T/co/.conveyor/project.json"
  [ "$(cd "$T/co/sub" && pk get defaultBranch)" = trunk ] || fail "the default pack location was not found"
}

# Bug: a schema keyword pack.sh does not implement (maxLength, here, on string fields) is silently ignored, so a pack
# goes unchecked, including on an optional field the pack leaves out (foreman.model: the test pack has no foreman).
t_keyword() {
  known=$(sed -n '/def KNOWN:/,/];/p' "$SRC/pack.sh"); [ -n "$known" ] || fail "pack.sh has no KNOWN list"
  grep -qF '"maxLength"' <<<"$known" && fail "maxLength is now in pack.sh's KNOWN: pick a keyword it does not check"
  mkdir -p "$T/lib" "$T/schema"; cp "$SRC/pack.sh" "$T/lib/"
  for e in '.properties.remote.maxLength = 1' '.properties.foreman.properties.model.maxLength = 1'; do
    jq "$e" "$SCHEMA" > "$T/schema/pack.schema.json"
    out=$(bash "$T/lib/pack.sh" check "$PACK" 2>&1) && fail "a schema with $e passed"
    grep -qF 'the schema uses maxLength, which pack.sh does not check' <<<"$out" || fail "the unchecked keyword of $e is not named: $out"
  done
}

# Bug: a schema's pattern on a string field is not enforced, so a pack value it refuses passes; or a good value, or an
# optional field the pack leaves out (foreman.model), is refused; or a value with a last newline passes a \z anchor.
t_pattern() {
  mkdir -p "$T/lib" "$T/schema"; cp "$SRC/pack.sh" "$T/lib/"
  jq '.properties.remote.pattern = "\\Aorig[a-z]*\\z" | .properties.foreman.properties.model.pattern = "\\Ax"' "$SCHEMA" > "$T/schema/pack.schema.json"
  bash "$T/lib/pack.sh" check "$PACK" >/dev/null 2>&1 || fail "a pack whose remote origin matches the pattern was refused"
  for v in '"upstream"' '""' '"origin\n"'; do
    out=$(bash "$T/lib/pack.sh" check "$(edited ".remote = $v")" 2>&1) && fail "a pack with remote $v passed the pattern"
    grep -qF ".remote: $v does not match \\Aorig[a-z]*\\z" <<<"$out" || fail "the failure for remote $v does not name the pattern: $out"
  done
}

# Bugs: a model's effort range in a seat's pick list (pick.<seat>.<model>) whose min comes after its max, or that
# names an effort no program takes, or a seat that is none, passed the check; a good list, with a bound left out, was
# refused; or the schema's order of the efforts is not the engine's (EFFORTS' opencode list, which holds every effort
# in order: the judge's pick fits an effort to the range by it, PICKCLAMP in modelpick.sh).
t_effort() {
  pk check "$(edited '.pick = {builder: {"claude-opus-5-5": {min: "medium", max: "high"}, "claude-sonnet-5-5": {}}, judge: {"gpt-6-sol": {max: "low"}}}')" >/dev/null || fail "a good pick list was refused"
  out=$(pk check "$(edited '.pick = {builder: {"claude-opus-5-5": {min: "high", max: "low"}}}')" 2>&1) && fail "a range whose min comes after its max passed"
  grep -qF '.pick.builder.claude-opus-5-5: min high comes after max low' <<<"$out" || fail "the reversed range is not named: $out"
  for e in '{reviewer: {m: {min: "huge"}}}' '{fixer: {m: {min: "low"}}}' '{judge: {m: {least: "low"}}}' '{judge: ["m"]}'; do
    pk check "$(edited ".pick = $e")" >/dev/null 2>&1 && fail "a pack with pick $e passed"
  done
  eval "$(grep '^EFFORTS=' "$SRC/paths.sh")"
  [ "$(jq -c '.properties.pick.properties | [.[].additionalProperties.properties[].enum] | unique' "$SCHEMA")" = "[$(jq -c .opencode <<<"$EFFORTS")]" ] \
    || fail "the schema's efforts are not EFFORTS' order: $(jq -c '.properties.pick' "$SCHEMA")"
}

# Bugs: a lint command with both run and size, or neither, passes the check, so the engine reads one as the other or
# runs `null`; a size entry with no limit passes; a good size entry is refused.
t_lintsize() {
  pk check "$(edited '.lint = {commands: [{files: ["*.sh"], size: {file: 400, exempt: ".conveyor/size-exempt"}}]}')" >/dev/null || fail "a good size entry was refused"
  # Each: <the command>|<the failure's text after .lint.commands[0]>.
  for e in '{files: ["*.sh"], run: "x", size: {file: 4, exempt: "e"}}|: both run and size are set: set one' \
           '{files: ["*.sh"]}|: neither run nor size is set: set one' '{files: ["*.sh"], size: {exempt: "e"}}|.size.file: missing (required)'; do
    out=$(pk check "$(edited ".lint = {commands: [${e%%|*}]}")" 2>&1) && fail "a pack with lint command ${e%%|*} passed"
    grep -qF ": .lint.commands[0]${e#*|}" <<<"$out" || fail "the failure for lint command ${e%%|*} does not say ${e#*|}: $out"
  done
}

# Bugs: the opt-in test.shellAccel is refused as not a field of the schema, a value that is not a boolean (the string
# "true", 1, null) passes so the engine reads it as on, or a pack that leaves it out reads anything but false (off).
t_shellaccel() {
  for v in true false; do pk check "$(edited ".test.shellAccel = $v")" >/dev/null || fail "a pack with test.shellAccel = $v was refused"; done
  for v in '"true"' 1 null '[]'; do
    out=$(pk check "$(edited ".test.shellAccel = $v")" 2>&1) && fail "a pack with test.shellAccel = $v passed"
    grep -qF '.test.shellAccel' <<<"$out" || fail "the failure for test.shellAccel = $v does not name the field: $out"
  done
  [ "$(pk get test.shellAccel "$(edited 'del(.test.shellAccel)')")" = false ] || fail "the default of test.shellAccel: $(pk get test.shellAccel "$T/pack.json")"
  [ "$(pk get test.shellAccel "$(edited '.test.shellAccel = true')")" = true ] || fail "a set true of test.shellAccel: $(pk get test.shellAccel "$T/pack.json")"
}

# Bug (#2049): test.poolCommand, the command a card's test step starts its persistent test workers with, was refused
# as no field of the schema, or a value that is no command (a number, a list, an empty text) passed and the engine
# ran it. A pool command passes and get reads it; each other value fails, the failure naming the field.
t_poolcommand() {
  local p out e
  p=$(edited '.test.poolCommand = "node pool.mjs"'); pk check "$p" > /dev/null || fail "a pack with a test.poolCommand was refused: $(pk check "$p" 2>&1)"
  [ "$(pk get test.poolCommand "$p")" = 'node pool.mjs' ] || fail "get did not read test.poolCommand: $(pk get test.poolCommand "$p" 2>&1)"
  for e in 1 '["node"]' '""'; do
    out=$(pk check "$(edited ".test.poolCommand = $e")" 2>&1) && fail "a pack with test.poolCommand $e passed"
    grep -qF '.test.poolCommand' <<<"$out" || fail "the failure for test.poolCommand $e does not name it: $out"
  done
}

# Bugs: the object form of review.screenshots ({dir, command, before}, for the Before screenshots) was refused, a
# string folder was refused once the object form came, or a wrong object (no dir, an unknown key, a before that is not
# true or false) passed. get prints the object as JSON, which keepshots() and beforeshots() read.
t_screenshots() {
  local p e out
  p=$(edited '.review.screenshots = "shots"'); pk check "$p" > /dev/null && [ "$(pk get review.screenshots "$p")" = shots ] \
    || fail "the string form was refused or read wrong: $(pk check "$p" 2>&1)"
  p=$(edited '.review.screenshots = {dir: "shots", command: "npm run shots", before: true}'); pk check "$p" > /dev/null \
    && [ "$(pk get review.screenshots "$p")" = '{"dir":"shots","command":"npm run shots","before":true}' ] \
    || fail "the object form was refused or read wrong: $(pk check "$p" 2>&1; pk get review.screenshots "$p" 2>&1)"
  # Each is <the value>|<what its failure must name>.
  for e in '{command: "x", before: true}|.review.screenshots.dir: missing' '{dir: "s", run: "x"}|.review.screenshots.run' \
           '{dir: "s", before: "yes"}|.review.screenshots.before' '{dir: ""}|.review.screenshots.dir' '""|.review.screenshots' '3|.review.screenshots'; do
    out=$(pk check "$(edited ".review.screenshots = ${e%%|*}")" 2>&1) && fail "review.screenshots ${e%%|*} passed"
    grep -qF "${e#*|}" <<<"$out" || fail "the failure for review.screenshots ${e%%|*} does not name ${e#*|}: $out"
  done
}

# A pack that still holds landBatch, which no Conveyor reads now (PACKGONE). Bugs: the check refuses it as not a field
# of the schema, so every engine command fails on a pack that was right before; or the allowance reaches a landBatch
# under another field, or another unknown top-level field, which stay errors.
t_gone() {
  local out
  out=$(pk check "$(edited '.landBatch = 8')" 2>&1) || fail "a pack holding landBatch 8 was refused: $out"
  out=$(pk check "$(edited '.test.landBatch = 8')" 2>&1) && fail "a pack holding test.landBatch passed"
  grep -qF '.test.landBatch: not a field of the schema' <<<"$out" || fail "test.landBatch is not named: $out"
  pk check "$(edited '.landBatches = 8')" > /dev/null 2>&1 && fail "a pack holding landBatches passed"
  :
}

ALL="required mismatch cardspine get keyword pattern effort lintsize shellaccel poolcommand screenshots gone"
SEL=${CONVEYOR_SHELL_TEST_CASE:-$ALL}; SEL=${SEL//,/ }
for CASE in $SEL; do case " $ALL " in *" $CASE "*) ;; *) echo "unknown case $CASE" >&2; exit 2 ;; esac; done
for CASE in $SEL; do ( "t_$CASE" ) || exit 1; echo "ok $CASE"; done
