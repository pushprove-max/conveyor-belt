# The one reading of a self-heals reader's answer, line by line, that HEALSCHECKJQ (lib/healscheck.sh) and HEALSFIXJQ
# (lib/healsfix.sh) share; each adds its own verdict words and the form of the text after the word.
# healsline: an answer line without its leading spaces, list marks, numbers and emphasis.
def healsline: gsub("^([[:space:]`*-]|[0-9]+[.)])+"; "");
# healsverdicts($reason; $bad), on [{id, v, rest, line}], each line that names an entry and a verdict word: {id, v, why}
# for each entry with one such line whose rest $reason captures a why from, a sentence with a letter; an entry with no
# line, two, or one whose rest does not match has none. With $bad true, each entry with lines but no verdict gets
# {id, v: null, why} instead, its why naming its lines (bug: a refused `STALE probably gone` gave no error and no line).
def healsverdicts($reason; $bad):
  group_by(.id) | .[]
  | (if length == 1 then first(.[0] | . as {id: $id, v: $v} | .rest | capture($reason)
      | {id: $id, v: $v, why: (.why | sub("[[:space:]]+$"; ""))} | select(.why | test("[[:alpha:]]"))) else empty end)
    // (if $bad then {id: .[0].id, v: null, why: ((if length == 1 then "its line " else "its lines " end)
      + (map("`\(.line | sub("^[[:space:]]+"; "") | sub("[[:space:]]+$"; "") | .[0:200])`") | join(" and "))
      + (if length == 1 then " is not `<id> <WORD>: <sentence>`" else " answer it more than once" end))} else empty end);
