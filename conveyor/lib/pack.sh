#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The project pack reader (plan docs/plans/conveyor-plugin-2026-11-10.md, sections 5 and 6).
# Usage: pack.sh check [<pack>] | get <field> [<pack>]
#   check: exit 0 when the pack matches conveyor/schema/pack.schema.json, and the test links beside it (linkscheck())
#          hold no bad key; otherwise each mismatch on stderr, exit 1.
#   get:   checks the pack, then prints one field (dotted path, such as labels.built or tunables.poll): a string as it
#          is, anything else as compact JSON; a field left out prints the schema's default, or nothing when it has none.
#          A field the schema does not name is an error (exit 2).
# <pack> defaults to .conveyor/project.json at the top of the git checkout holding the current directory.
# The schema is checked with jq, not a JSON Schema library (the engine is bash + jq, plan section 4), so the schema
# may use only the keywords in KNOWN below: a schema using another fails every check rather than going unchecked.
# Sourced (by lib/packread.sh), it only defines SCHEMA, PACKGONE, CHECK, GET, LINKBAD and packcheck, for a check of the pack's
# text as read.
set -uo pipefail
# This file's folder by bash's own text handling, not a dirname program (a path with no slash is in the current folder).
PACKLIB=.; [[ ${BASH_SOURCE[0]} != */* ]] || PACKLIB=${BASH_SOURCE[0]%/*}
SCHEMA=$(cd "$PACKLIB/../schema" && pwd -P)/pack.schema.json; unset PACKLIB
# The top-level fields a pack may still hold that no Conveyor reads now, as a JSON list: the check takes each with any
# value and ignores it, and doctor names each one a pack holds as no longer used (doctor(), lib/setup.sh). The
# Board's check (packgone(), pylib/snapshot/facts.py) reads this line: keep it set once, to a list in single quotes.
PACKGONE='["landBatch"]'

CHECK='
def GONE: '"$PACKGONE"';
def KNOWN: ["$schema", "$id", "$comment", "title", "description", "default", "type", "required", "properties",
  "additionalProperties", "items", "enum", "minimum", "maximum", "minLength", "minItems", "maxItems", "pattern"];
# A field the pack held once, and where its setting lives now.
def MOVED: {".judge": "the pack holds the review judge no more: it is set in the control record, with conveyor.sh control judge <on|off> and conveyor.sh control judge always [<kind>...], or on the Board"};
def is($t): $t == type or ($t == "integer" and type == "number" and . == floor);
# Every subschema is walked, not only those of fields the pack has, so an optional field cannot hide a keyword.
def unknown($p):
  (keys - KNOWN | select(. != []) | "\($p): the schema uses \(join(", ")), which pack.sh does not check"),
  (.properties // {} | to_entries[] | .key as $k | .value | unknown("\($p).\($k)")),
  (.items | select(type == "object") | unknown("\($p)[]")),
  (.additionalProperties | select(type == "object") | unknown("\($p).*"));
def errs($s; $p):
  . as $v
  | if $s.type != null and ([$s.type] | flatten | any(. as $t | $v | is($t)) | not) then
      "\($p): \(type), not \([$s.type] | flatten | join(" or "))"
    else
      (if $s.enum != null and ($s.enum | any(.[]; . == $v) | not) then "\($p): \($v | tojson) is not one of \($s.enum | tojson)" else empty end),
      (if $s.minimum != null and type == "number" and . < $s.minimum then "\($p): \(.) is below \($s.minimum)" else empty end),
      (if $s.maximum != null and type == "number" and . > $s.maximum then "\($p): \(.) is above \($s.maximum)" else empty end),
      (if $s.minLength != null and type == "string" and length < $s.minLength then "\($p): shorter than \($s.minLength)" else empty end),
      # pattern: a regular expression of jq'"'"'s test(), whose $ also matches before a last newline: a schema anchors with \A and \z.
      (if $s.pattern != null and type == "string" and (test($s.pattern) | not) then "\($p): \(tojson) does not match \($s.pattern)" else empty end),
      (if $s.minItems != null and type == "array" and length < $s.minItems then "\($p): fewer than \($s.minItems) items" else empty end),
      (if $s.maxItems != null and type == "array" and length > $s.maxItems then "\($p): more than \($s.maxItems) items" else empty end),
      (if type == "array" and $s.items != null then to_entries[] | .key as $i | .value | errs($s.items; "\($p)[\($i)]") else empty end),
      (if type == "object" then
         ($s.required // [] | .[] | select(. as $k | $v | has($k) | not) | "\($p).\(.): missing (required)"),
         (to_entries[] | .key as $k | .value
           | if $s.properties[$k] != null then errs($s.properties[$k]; "\($p).\($k)")
             elif $p == "" and ($k | IN(GONE[])) then empty
             elif $s.additionalProperties == false then "\($p).\($k): \(MOVED["\($p).\($k)"] // "not a field of the schema")"
             elif ($s.additionalProperties | type) == "object" then errs($s.additionalProperties; "\($p).\($k)")
             else empty end)
       else empty end)
    end;
# The plugin is one pinned commit or what it follows (releases or main): a pack naming both, or neither, says which to set.
def plugin: objects | .plugin | objects | select(has("commit") == has("follow"))
  | ".plugin: \(if has("commit") then "both commit and follow are set" else "neither commit nor follow is set" end): set one, commit (a full commit id: the project runs that commit) or follow: \"releases\" (the project runs the plugin'"'"'s newest release) or \"main\" (the plugin'"'"'s main as it moves)";
# A lint command is a command to run or the engine'"'"'s size check: one of run and size, never both.
def lintentry: objects | .lint | objects | .commands | arrays | to_entries[] | .key as $i | .value | objects | select(has("run") == has("size"))
  | ".lint.commands[\($i)]: \(if has("run") then "both run and size are set" else "neither run nor size is set" end): set one";
# The effort range of a model in the pick list of a seat (pick.<seat>.<model>) runs from its min up to its max, in the
# order its enum lists the efforts. Whether the seat allows the model, and its program takes the efforts, rests on
# models.allowed as the host reads it (with the list Codex reports added), so `conveyor.sh pick models` checks that, and the
# pick leaves out a model the seat does not allow (PICKCLAMP, lib/modelpick.sh).
def pickrange($s): objects | .pick | objects | to_entries[] | .key as $k | .value | objects | to_entries[] | .key as $m | .value | objects
  | ($s.properties.pick.properties[$k].additionalProperties.properties.min.enum // []) as $o
  | .min as $mn | .max as $mx | ($o | index($mn)) as $lo | ($o | index($mx)) as $hi
  | select($lo != null and $hi != null and $lo > $hi)
  | ".pick.\($k).\($m): min \(.min) comes after max \(.max) (the efforts in order: \($o | join(", ")))";
# A card'"'"'s least reviews are at most its most (review.minReviews, review.maxReviews, each its default when left out), as
# `control rules` holds rules.reviewsmin to rules.reviewsmax (reviewsbad(), pylib/control/rules.py).
def reviewrange($s): objects | .review | objects | ($s.properties.review.properties // {}) as $d
  | (.minReviews // $d.minReviews.default) as $mn | (.maxReviews // $d.maxReviews.default) as $mx
  | select(($mn | type) == "number" and ($mx | type) == "number" and $mn > $mx)
  | ".review.minReviews: \($mn) is more than review.maxReviews \($mx)";
# The Before screenshots are taken with review.screenshots.command (shotsetting(), lib/push.sh): before true with no
# command took none, and said nothing.
def shotsbefore: objects | .review | objects | .screenshots | objects | select(.before == true and has("command") == false)
  | ".review.screenshots: before is true but no command is set: set command, which writes main'"'"'s screenshots into dir, or set before to false";
[$schema[0] | unknown("")] as $bad
| if $bad != [] then $bad[] elif length != 1 then "\(length) JSON documents, not one" else .[0] | errs($schema[0]; ""), plugin, lintentry, pickrange($schema[0]), reviewrange($schema[0]), shotsbefore end'

# get's field ($f) of the pack ($v) by the schema ($s): the field's schema, walked by its keys, and none means the
# schema does not name it (exit 2).
GET='($f | split(".")) as $p
| (reduce $p[] as $k ($s; if . == null then null else .properties[$k] // (.additionalProperties | if type == "object" then . else null end) end)) as $fs
| if $fs == null then "conveyor pack: \($f): not a field of the schema\n" | halt_error(2) end
| $v | getpath($p) | if . == null then (if $fs | has("default") then $fs.default else empty end) end | if type == "string" then . else tojson end'

# The check of the pack file, or, given them, of its text and the schema's text (the file is named in each message).
packcheck() { # <pack> [<its text> <the schema's text>]
  local out l
  if [ $# = 1 ]; then
    [ -f "$1" ] || { echo "conveyor pack: $1: no such file" >&2; return 1; }
    out=$(jq -rs --slurpfile schema "$SCHEMA" "$CHECK" "$1" 2>&1)
  else
    out=$(jq -rs --slurpfile schema <(printf '%s' "$3") "$CHECK" <<<"$2" 2>&1)
  fi || { echo "conveyor pack: $1: not readable JSON: $out" >&2; return 1; }
  [ -z "$out" ] || { while IFS= read -r l; do echo "conveyor pack: $1: $l"; done <<<"$out" >&2; return 1; }
}
# A key of .conveyor/test-links.json (the input) whose ** is not a whole path part (a/b**, **c): no link reader can
# match it (LINKRX, lib/prompts.sh, which reads this def), and the check below refuses it. linkparts: the key's path
# parts, two or more ** parts in a row as one, as they match the same paths (a/**/** is a/**, which matches a).
LINKBAD='def linkbad: split("/") | any(.[]; contains("**") and . != "**");
  def linkparts: split("/") | reduce .[] as $x ([]; if $x == "**" and .[-1:] == ["**"] then . else . + [$x] end);'
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

# The test links beside the pack file <pack> (test-links.json in its folder), when there: refused (each line on
# stderr, exit 1) when they are not one JSON object, and for each key with ** inside a path part, which it names.
linkscheck() { # <pack>
  local d=. f out l
  [[ $1 != */* ]] || d=${1%/*}
  f=$d/test-links.json
  [ -f "$f" ] || return 0
  out=$(jq -rs "$LINKBAD"'if length != 1 or (.[0] | type) != "object" then "not one JSON object"
    else .[0] | keys[] | select(linkbad) | "the key \(tojson) has ** inside a path part: ** stands only as a whole part, as in a/** or a/**/b.ts" end' "$f" 2>&1) \
    || out="not readable JSON: $out"
  [ -z "$out" ] || { while IFS= read -r l; do echo "conveyor pack: $f: $l"; done <<<"$out" >&2; return 1; }
}

# fnclash: allow usage: defined only when pack.sh runs as its own script: sourced (commands/tests.sh), it returns above
usage() { echo "usage: pack.sh check [<pack>] | get <field> [<pack>]" >&2; exit 2; }

cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in
  check) [ $# -le 1 ] || usage ;;
  get) [ $# -ge 1 ] && [ $# -le 2 ] || usage; field=$1; shift ;;
  *) usage ;;
esac
pack=${1:-$(git rev-parse --show-toplevel 2>/dev/null)/.conveyor/project.json}
packcheck "$pack" || exit 1
[ "$cmd" = get ] || { linkscheck "$pack"; exit; }
jq -r --arg f "$field" --slurpfile s "$SCHEMA" '. as $v | $s[0] as $s | '"$GET" "$pack"
