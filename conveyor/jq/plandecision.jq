# SPDX-License-Identifier: Apache-2.0
# The form of a decision of a plan, the one check of it: the end of a planner's turn (planfinish(), plandecsave() of
# lib/planrun.sh) saves a block that has it, and `plan list` (plandecisions()) gives null for a decision that has not.
# decwhy: why the input is not of the form, or null when it is. The id is a file name too (decision/<id>), so it is
# matched to its very end (no line end after it), and batch (the filing's) and plan, in any case (a volume that
# ignores case reads Batch as batch), are not ids of a decision. A comparison given is a list (the Board reads null as
# no decision).
def decwhy:
  def str: type == "string";
  def txt: str and test("\\S");
  def opt($k): .[$k] == null or (.[$k] | str);
  def pick($k; $ids): .[$k] == null or .[$k] == "" or (.[$k] as $v | $ids | index([$v]) != null);
  def texts($k): (has($k) | not) or (.[$k] | type == "array" and all(.[]; str));
  ["A", "B", "C", "D", "E", "F", "G", "H"] as $l
  | if type != "object" then "it is not one JSON object"
    elif (.id | str and test("\\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\\z")) | not then "its id is not 1 to 64 letters, digits, dots, dashes and underscores that start with a letter or digit"
    elif (.id | ascii_downcase) as $i | $i == "batch" or $i == "plan" then "its id may not be \(.id)"
    elif (.title | txt) | not then "it has no title"
    elif ([opt("summary"), (.category == null or (.category | str and length <= 40))] | all) | not then "its summary is not text, or its category is not text of 40 characters at most"
    elif (.options | type) != "array" or (.options | length) < 2 or (.options | length) > ($l | length) then "it does not have 2 to 8 options"
    elif [.options | to_entries[] | .key as $i | .value
          | type == "object" and .id == $l[$i] and (.name | txt) and opt("summary") and opt("pros") and opt("cons") and opt("visual")
            and ((has("visualHtml") | not) or (.visualHtml | str)) and texts("worksWellWhen") and texts("watchOutFor")] | all | not
      then "use consecutive option ids from A through H, a name, text for summary, pros, cons, visual and visualHtml, and lists of text for worksWellWhen and watchOutFor"
    elif (.options | length) as $n | has("comparison")
          and ((.comparison | type) != "array" or ([.comparison[] | type == "array" and length == $n + 1 and all(.[]; type == "string")] | all | not))
      then "its comparison is not rows of a label and one cell for each option"
    elif [.options[].id] as $ids | (pick("recommended"; $ids) and pick("chosen"; $ids)) | not then "its recommended or chosen is not the id of one of its options"
    else null end;
# fenceblocks($w): of an answer as the one fence reader marks it (unfenced with <mark> 1, lib/issueform.sh: \u0002
# before the opening fence of a block, \u0001 before each line in it), the texts of its blocks of the word $w (a word
# of letters), in order: the lines of each top-level block whose opening fence is three or more backticks or tildes,
# optional horizontal space and the word (any case), not in another block (a block quoted in a longer fence is an
# example), each up to its closing line of backticks or tildes. A block that ends with no such line (the end of the
# answer, or a list item's end) gives null. decblocks: its decision blocks; a draft turn's plan and issues blocks are
# read here too (plandraftsave(), lib/plandraft.sh).
# Keep the line range so a prompt can replace a saved block without changing its neighbours.
def fenceranges($w):
  reduce (split("\n") | to_entries[]) as $line ({b: [], c: null};
    $line.value as $x |
    (if .c == null then .
     elif ($x | startswith("\u0001")) then .c += [$x[1:]]
     elif ($x | test("\\A\\s*(?:```+|~~~+)\\s*\\z")) then
       .b += [{start: .start, end: $line.key, text: (.c | join("\n"))}] | .c = null
     else .b += [null] | .c = null end)
    | if .c == null and ($x | test("\\A\u0002\\s*(?:```+|~~~+)[ \\t]*" + $w + "\\s*\\z"; "i")) then .c = [] | .start = $line.key else . end)
  | .b + (if .c == null then [] else [null] end);
def fenceblocks($w): fenceranges($w) | map(.text);
def decblocks: fenceblocks("decision");
# decnorm: normalize planner shorthand before decwhy: an option's pros or cons list of texts becomes one "; "-joined
# text, and a comparison row object {label, cells} of text and list of texts becomes [label, cells...]. Any other value
# passes through unchanged so decwhy refuses invalid items.
def decnorm:
  if type == "object" and (.options | type) == "array" then .options |= map(if type == "object" then with_entries(
      if (.key == "pros" or .key == "cons") and (.value | type) == "array" and all(.value[]; type == "string") then .value |= join("; ") else . end)
    else . end) else . end
  | if type == "object" and (.comparison | type) == "array" then .comparison |= map(
      if type == "object" and keys == ["cells", "label"] and (.label | type) == "string" and (.cells | type) == "array"
        and all(.cells[]; type == "string") then [.label] + .cells else . end) else . end;
# decblock($max): of a block's text (decblocks), {dec: the decision, its chosen dropped (the choice is the owner's)},
# or {why: why it is not saved}: no closing line, over $max bytes, not JSON, or not of the form (decwhy, after
# decnorm). decof: the same of a block's parsed value, for the form alone.
def decof:
  (if type == "object" then del(.chosen) else . end) as $d
  | ($d | decwhy) as $w | if $w == null then {dec: $d} else {why: $w} end;
def decblock($max):
  if . == null then {why: "it has no closing line of three backticks"}
  elif utf8bytelength > $max then {why: "it is over \($max) bytes"}
  else (try {v: fromjson} catch null) as $p
    | if $p == null then {why: "it is not JSON"} else $p.v | decnorm | decof end
  end;
