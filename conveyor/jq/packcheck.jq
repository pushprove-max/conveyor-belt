# SPDX-License-Identifier: Apache-2.0
# The schema is checked with jq, not a JSON Schema library (the engine is bash + jq, plan section 4), so the schema
# may use only the keywords in KNOWN below: a schema using another fails every check rather than going unchecked.
def KNOWN: ["$schema", "$id", "$comment", "title", "description", "default", "type", "required", "properties",
  "additionalProperties", "items", "enum", "minimum", "maximum", "minLength", "minItems", "maxItems", "pattern", "if", "then"];
# A field the pack held once, and where its setting lives now.
def MOVED: {".judge": "the pack holds the review judge no more: it is set in the control record, with conveyor.sh control judge <on|off> and conveyor.sh control judge always [<kind>...], or on the Board"};
def is($t): $t == type or ($t == "integer" and type == "number" and . == floor);
# Every subschema is walked, not only those of fields the pack has, so an optional field cannot hide a keyword.
def unknown($p):
  (.if, .then | objects | unknown($p)),
  (keys - KNOWN | select(. != []) | "\($p): the schema uses \(join(", ")), which pack.sh does not check"),
  (.properties // {} | to_entries[] | .key as $k | .value | unknown("\($p).\($k)")),
  (.items | select(type == "object") | unknown("\($p)[]")),
  (.additionalProperties | select(type == "object") | unknown("\($p).*"));
def errs($s; $p):
  . as $v
  | if $s.type != null and ([$s.type] | flatten | any(. as $t | $v | is($t)) | not) then
      "\($p): \(type), not \([$s.type] | flatten | join(" or "))"
    else
      (if $s.if != null and $s.then != null and ([errs($s.if; $p)] == []) then errs($s.then; $p) else empty end),
      (if $s.enum != null and ($s.enum | any(.[]; . == $v) | not) then "\($p): \($v | tojson) is not one of \($s.enum | tojson)" else empty end),
      (if $s.minimum != null and type == "number" and . < $s.minimum then "\($p): \(.) is below \($s.minimum)" else empty end),
      (if $s.maximum != null and type == "number" and . > $s.maximum then "\($p): \(.) is above \($s.maximum)" else empty end),
      (if $s.minLength != null and type == "string" and length < $s.minLength then "\($p): shorter than \($s.minLength)" else empty end),
      # pattern: a regular expression of jq's test(), whose $ also matches before a last newline: a schema anchors with \A and \z.
      (if $s.pattern != null and type == "string" and (test($s.pattern) | not) then "\($p): \(tojson) does not match \($s.pattern)" else empty end),
      (if $s.minItems != null and type == "array" and length < $s.minItems then "\($p): fewer than \($s.minItems) items" else empty end),
      (if $s.maxItems != null and type == "array" and length > $s.maxItems then "\($p): more than \($s.maxItems) items" else empty end),
      (if type == "array" and $s.items != null then to_entries[] | .key as $i | .value | errs($s.items; "\($p)[\($i)]") else empty end),
      (if type == "object" then
         ($s.required // [] | .[] | select(. as $k | $v | has($k) | not) | "\($p).\(.): missing (required)"),
         (to_entries[] | .key as $k | .value
           | if $s.properties[$k] != null then errs($s.properties[$k]; "\($p).\($k)")
             elif $p == "" and ($k | IN(GONE[])) then empty
             elif $s.additionalProperties == false then "\($p).\($k): \(MOVED["\($p).\($k)"] // SECRETS["\($p).\($k)"] // "not a field of the schema")"
             elif ($s.additionalProperties | type) == "object" then errs($s.additionalProperties; "\($p).\($k)")
             else empty end)
       else empty end)
    end;
# The plugin is one pinned commit or what it follows (releases or main): a pack naming both, or neither, says which to set.
def plugin: objects | .plugin | objects | select(has("commit") == has("follow"))
  | ".plugin: \(if has("commit") then "both commit and follow are set" else "neither commit nor follow is set" end): set one, commit (a full commit id: the project runs that commit) or follow: \"releases\" (the project runs the plugin's newest release) or \"main\" (the plugin's main as it moves)";
# A lint command is a command to run or the engine's size check: one of run and size, never both.
def lintentry: objects | .lint | objects | .commands | arrays | to_entries[] | .key as $i | .value | objects | select(has("run") == has("size"))
  | ".lint.commands[\($i)]: \(if has("run") then "both run and size are set" else "neither run nor size is set" end): set one";
# The effort range of a model in the pick list of a seat (pick.<seat>.<model>) runs from its min up to its max, in the
# order its enum lists the efforts. Whether the model resolves to a CLI and its program takes the efforts is checked by
# `conveyor.sh pick models`, and the pick leaves out a model with no resolved CLI (PICKCLAMP, lib/modelpick.sh).
def pickrange($s): objects | .pick | objects | to_entries[] | .key as $k | .value | objects | to_entries[] | .key as $m | .value | objects
  | ($s.properties.pick.properties[$k].additionalProperties.properties.min.enum // []) as $o
  | .min as $mn | .max as $mx | ($o | index($mn)) as $lo | ($o | index($mx)) as $hi
  | select($lo != null and $hi != null and $lo > $hi)
  | ".pick.\($k).\($m): min \(.min) comes after max \(.max) (the efforts in order: \($o | join(", ")))";
# A card's least reviews are at most its most (review.minReviews, review.maxReviews, each its default when left out), as
# `control rules` holds rules.reviewsmin to rules.reviewsmax (reviewsbad(), pylib/control/rules.py).
def reviewrange($s): objects | .review | objects | ($s.properties.review.properties // {}) as $d
  | (.minReviews // $d.minReviews.default) as $mn | (.maxReviews // $d.maxReviews.default) as $mx
  | select(($mn | type) == "number" and ($mx | type) == "number" and $mn > $mx)
  | ".review.minReviews: \($mn) is more than review.maxReviews \($mx)";
# The Before screenshots are taken with review.screenshots.command (shotsetting(), lib/push.sh): before true with no
# command took none, and said nothing.
def shotsbefore: objects | .review | objects | .screenshots | objects | select(.before == true and has("command") == false)
  | ".review.screenshots: before is true but no command is set: set command, which writes main's screenshots into dir, or set before to false";
# push.ci must not name Conveyor's own release-suite commit status, which would deadlock release.
def pushci: objects | .push | objects | .ci | arrays | to_entries[]
  | select((.value | type == "string") and (.value | ascii_downcase) == "conveyor/release-suite")
  | ".push.ci[\(.key)]: cannot name conveyor/release-suite (Conveyor posts that status after the release suite)";
[$schema[0] | unknown("")] as $bad
| if $bad != [] then $bad[] elif length != 1 then "\(length) JSON documents, not one" else .[0] | errs($schema[0]; ""), plugin, lintentry, pickrange($schema[0]), reviewrange($schema[0]), shotsbefore, pushci end
