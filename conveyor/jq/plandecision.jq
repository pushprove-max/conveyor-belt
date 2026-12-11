# SPDX-License-Identifier: Apache-2.0
# The form of a decision of a plan, the one check of it: the end of a planner's turn (planfinish(), plandecsave() of
# lib/planrun.sh) saves a block that has it, and `plan list` (plandecisions()) gives null for a decision that has not.
# The form is the one the Board's Decisions stage draws (parts/plan-decisions.js decisionOf): {id, title, summary?,
# category?, options: 2 to 4 of {id, name, summary?, pros?, cons?, visual?} with the ids A, B, C, D in that order,
# comparison?: rows of [label, one cell an option], recommended? and chosen?: an option's id}.
# decwhy: why the input is not of the form, or null when it is. The id is a file name too (decision/<id>), so it is
# matched to its very end (no line end after it), and batch (the filing's) and plan, in any case (a volume that
# ignores case reads Batch as batch), are not ids of a decision. A comparison given is a list (the Board reads null as
# no decision).
def decwhy:
  def str: type == "string";
  def txt: str and test("\\S");
  def opt($k): .[$k] == null or (.[$k] | str);
  def pick($k; $ids): .[$k] == null or .[$k] == "" or (.[$k] as $v | $ids | index([$v]) != null);
  ["A", "B", "C", "D"] as $l
  | if type != "object" then "it is not one JSON object"
    elif (.id | str and test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\\z")) | not then "its id is not 1 to 64 letters, digits, dots, dashes and underscores that start with a letter or digit"
    elif (.id | ascii_downcase) as $i | $i == "batch" or $i == "plan" then "its id may not be \(.id)"
    elif (.title | txt) | not then "it has no title"
    elif ([opt("summary"), (.category == null or (.category | str and length <= 40))] | all) | not then "its summary is not text, or its category is not text of 40 characters at most"
    elif (.options | type) != "array" or (.options | length) < 2 or (.options | length) > 4 then "it does not have 2 to 4 options"
    elif [.options | to_entries[] | .key as $i | .value
          | type == "object" and .id == $l[$i] and (.name | txt) and opt("summary") and opt("pros") and opt("cons") and opt("visual")] | all | not
      then "its options are not A, B, C and D in that order, each with a name, and summary, pros, cons and visual as text"
    elif (.options | length) as $n | has("comparison")
          and ((.comparison | type) != "array" or ([.comparison[] | type == "array" and length == $n + 1 and all(.[]; type == "string")] | all | not))
      then "its comparison is not rows of a label and one cell for each option"
    elif [.options[].id] as $ids | (pick("recommended"; $ids) and pick("chosen"; $ids)) | not then "its recommended or chosen is not the id of one of its options"
    else null end;
# fenceblocks($w): of an answer as the one fence reader marks it (unfenced with <mark> 1, lib/issueform.sh: \u0002
# before the opening fence of a block, \u0001 before each line in it), the texts of its blocks of the word $w (a word
# of letters), in order: the lines of each block whose opening fence is three backticks and the word, not in another
# block (a block quoted in a longer fence is an example), each up to its closing line of backticks. A block that ends
# with no such line (the end of the answer, or a list item's end) gives null. decblocks: its decision blocks; a draft
# turn's plan and issues blocks are read here too (plandraftsave(), lib/planrun.sh).
def fenceblocks($w):
  reduce split("\n")[] as $x ({b: [], c: null};
    (if .c == null then .
     elif ($x | startswith("\u0001")) then .c += [$x[1:]]
     elif ($x | test("\\A\\s*```+\\s*\\z")) then .b += [.c | join("\n")] | .c = null
     else .b += [null] | .c = null end)
    | if .c == null and ($x | test("\\A\u0002\\s*```" + $w + "\\s*\\z")) then .c = [] else . end)
  | .b + (if .c == null then [] else [null] end);
def decblocks: fenceblocks("decision");
# decblock($max): of a block's text (decblocks), {dec: the decision, its chosen dropped (the choice is the owner's)},
# or {why: why it is not saved}: no closing line, over $max bytes, not JSON, or not of the form (decwhy). decof: the
# same of a block's parsed value, for the form alone.
def decof:
  (if type == "object" then del(.chosen) else . end) as $d
  | ($d | decwhy) as $w | if $w == null then {dec: $d} else {why: $w} end;
def decblock($max):
  if . == null then {why: "it has no closing line of three backticks"}
  elif utf8bytelength > $max then {why: "it is over \($max) bytes"}
  else (try {v: fromjson} catch null) as $p
    | if $p == null then {why: "it is not JSON"} else $p.v | decof end
  end;
