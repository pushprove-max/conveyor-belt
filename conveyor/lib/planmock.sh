# SPDX-License-Identifier: Apache-2.0
PLANMOCKUPS=10           # the mockup versions a plan keeps (planmocksave())

# Keep draining the CLI pipe even if the preview process exits early.
planpreview() {
  . "$HERE/commands/mockup.sh" || { cat; return; }
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.planpreview "$1" "$MOCKUP_MAX" "$2" || :
  cat
}

# Run numbers are never reused. Check the record after finding each file.
planpreviewclean() {
  local f d n r pid ps
  for f in "$ST"/plans/*/runs/*.preview.{html,json}*; do
    [ -f "$f" ] || continue
    d=${f%/runs/*}
    n=${f##*/}
    n=${n%%.*}
    [[ ${f##*/} =~ ^[0-9]+\.preview\.(html|json)(\.[0-9]+)?$ ]] || continue
    if r=$(jq -ce --argjson n "$n" 'select(.state == "running" and .run == $n)' "$d/plan.json" 2>/dev/null) &&
      jqget "$r" pid pid pstart ps && p_alive "$pid" "$ps"; then continue; fi
    rm -f "$f" || :
  done
}

# Keep all parts of the answer after the last tool call. Earlier progress can itself mention HTML.
planmocktext() {
  jq -nrj --rawfile events "$1" 'reduce ($events | split("\n")[]) as $line ([];
    ($line | (fromjson? | objects) // {}) as $e |
    if ($e.type == "assistant" and any($e.message.content[]?; .type == "tool_use"))
      or ($e.type == "item.completed" and $e.item.type == "command_execution")
      or $e.type == "tool_use" or ($e.event == "step_update" and $e.step_update.step_type == "tool")
    then [] else . + [$line | '"$TATEXT"'] end)[]'
}

# <checkout> <run output>: check this attempt alone, before its worktree goes away.
planmockcheck() {
  planmocktext "$2" | PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.planreads "$1" "$2"
}

# <plan folder>: the numbers of its mockup versions (artifacts/mockup/v<n>), lowest first, one a line.
planmockvs() {
  local f
  for f in "$1"/artifacts/mockup/v*; do
    [[ -f $f && ${f##*/} =~ ^v[1-9][0-9]*$ ]] || continue
    printf '%s\n' "${f##*/v}"
  done | sort -n
}
# <id> <run> <answer> <usd of the run, JSON> <sources, JSON>: the HTML document of a mockup turn's answer, from its first `<!doctype html` or `<html` (any
# case) to its last `</html>`, saved (prvput(), lib/planreview.sh) as mockup/v<n>, n one more than the plan's highest
# version, and the lowest versions removed past PLANMOCKUPS; then the talk line: the text after the document and
# "[mockup v<n> saved]", with that usd and mockup v<n> (planline()). An artifact of another name (`mockup`, from before the versions) is left as it is. Exit 3,
# with nothing saved, when the answer has no such document. Return 1 for an empty source list or a save error.
# The caller holds the plan's lock.
planmocksave() {
  local d=$PLANS/$1 h=() vs v t k sha
  mapfile -d '' -t h < <(printf '%s' "$3" | python3 -I -S -c 'import re, sys
t = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
s = re.search(r"<!doctype html|<html", t, re.I)
e = s and re.search(r".*</html>", t[s.start():], re.I | re.S)
if e:
    a, b = s.start(), s.start() + e.end()
    o = t[b:].lstrip()
    sys.stdout.buffer.write((t[a:b] + "\0" + o + "\0").encode("utf-8", "surrogateescape"))') && wait "$!" || return 1
  [ "${#h[@]}" = 2 ] || return 3
  [ -n "$5" ] && [ "$5" != '[]' ] || return 1
  mapfile -t vs < <(planmockvs "$d")
  v=1; [ "${#vs[@]}" = 0 ] || v=$((vs[${#vs[@]} - 1] + 1))
  prvput "$1" mockup "v$v" "${h[0]}" > /dev/null || return 1
  for ((k = 0; k < ${#vs[@]} + 1 - PLANMOCKUPS; k++)); do rm -f "$d/artifacts/mockup/v${vs[k]}" || return 1; done
  t=${h[1]}; [ -z "$t" ] || t+=$'\n\n'
  sha=$(p_sha256 < "$d/artifacts/mockup/v$v") || return 1
  planline "$2" assistant "${t}[mockup v$v saved]" "{\"usd\": $4, \"mockup\": \"v$v\", \"sha256\": \"$sha\", \"from\": $5}" >> "$d/messages.jsonl"
}
