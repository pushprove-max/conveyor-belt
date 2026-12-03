# SPDX-License-Identifier: Apache-2.0
# Record lifecycle cases: a state folder with a card in each place the engine keeps card lines (lib/paths.sh,
# lib/archive.sh), and the check that a reader of card lines reads all of them. A case file that tests a reader of
# the card records sources this file. Every file it makes is under the folder the caller names.

RM_MAX=500 # the length of the legacy card's title: a field at its full length, which a reader must keep whole

# rm_seed <state folder> <YYYY-MM, this month>: under <state folder>, one card in each place:
#   cards.jsonl                          rmactive, an active card (picked)
#   retried.jsonl                        rmretried, a blocked card that retry took out of the card records
#   archive/cards-<last month>.jsonl.gz  rmarchived, a landed card of the month before <YYYY-MM>
#   cards.jsonl                          rmlegacy, an adopted card in the old shape (no repo, no tokens), with a
#                                        title of RM_MAX characters
# The month is an argument, so the archive file's name does not hang on the clock.
rm_seed() {
  local d=$1 m=$2 y n prev
  [[ -n $d && $m =~ ^([0-9]{4})-([0-9]{2})$ ]] || { echo "rm_seed: <state folder> <YYYY-MM>, not '$d' '$m'" >&2; return 1; }
  y=$((10#${BASH_REMATCH[1]})) n=$((10#${BASH_REMATCH[2]}))
  ((n >= 1 && n <= 12)) || { echo "rm_seed: no month $m" >&2; return 1; }
  if ((n == 1)); then prev=$(printf '%04d-12' $((y - 1))); else prev=$(printf '%04d-%02d' "$y" $((n - 1))); fi
  mkdir -p "$d/archive" || { echo "rm_seed: could not make $d/archive" >&2; return 1; }
  rmline rmactive 1 picked "$m-01T00:00:00Z" > "$d/cards.jsonl" \
    && rmline rmretried 2 blocked "$m-01T00:00:00Z" > "$d/retried.jsonl" \
    && rmline rmarchived 3 landed "$prev-15T00:00:00Z" | gzip -c > "$d/archive/cards-$prev.jsonl.gz" \
    && jq -cn --arg t "$(printf "%${RM_MAX}s" '' | tr ' ' x)" \
      '{card:"rmlegacy",issue:4,step:"adopted",time:"2020-01-01T00:00:00Z",result:"ok",title:$t}' >> "$d/cards.jsonl" \
    || { echo "rm_seed: could not write the records under $d" >&2; return 1; }
}
rmline() { # <card> <issue> <step> <time>: one card line in the shape the engine writes now
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --arg t "$4" \
    '{card:$c,issue:$n,step:$s,time:$t,tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",repo:"example",title:"t"}'
}

# rm_check <reader> <state folder>: runs `<reader> <state folder>`, which prints the card lines it read (JSON, one a
# line). It fails (status 1, what is wrong on stderr) when a card of rm_seed is not there, or when the legacy card's
# title is not whole (RM_MAX characters).
rm_check() {
  local out c
  out=$("$1" "$2" 2>&1) || { echo "rm_check: $1 $2 failed: $out" >&2; return 1; }
  for c in rmactive rmretried rmarchived rmlegacy; do
    jq -e --arg c "$c" 'select(.card == $c)' <<<"$out" > /dev/null 2>&1 || { echo "rm_check: $1 did not read card $c" >&2; return 1; }
  done
  jq -e --argjson n "$RM_MAX" 'select(.card == "rmlegacy") | .title | length == $n' <<<"$out" > /dev/null 2>&1 \
    || { echo "rm_check: $1 did not keep the legacy card's title of $RM_MAX characters whole" >&2; return 1; }
}
