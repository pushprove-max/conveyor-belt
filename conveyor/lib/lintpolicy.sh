# SPDX-License-Identifier: Apache-2.0
# Lint policy diffing, owner approval checks, and visible-change approval helpers.
# Sourced by lib/lint.sh.

# Set card()'s ph and pf to the policy hash and the files still needing approval.
policycheck() { # <card> <worktree> <issue json> <kept body> <error variable>
  local c=$1 wt=$2 issue=$3 pb=$4 t pl
  local lb # the policy files the caller of `land-branch --lint-policy yes` approved (lintcalled()'s land)
  # The places of the diff are widened at least as far as in the hash the owner approved (lintpolicy()): all after
  # its hash, as a path in its widths can hold a space.
  ph=''; [ -z "$pb" ] || ph=$(jq -r '.policy // "" | index(" ") as $i | if $i then .[$i + 1:] else "" end' "$pb" 2>/dev/null) || ph=''
  { packget lint pl && pf=$(lintpolicy "$wt" "$(git -C "$wt" rev-parse HEAD)" "$pl" "$ph"); } || { printf -v "$5" '%s' "lint: the engine could not read the lint policy files that the change changes, so nothing landed"; return 1; }
  ph=${pf%%$'\n'*}; pf=$(tail -n +2 <<<"$pf")
  [ -z "$pf" ] || [ -z "$pb" ] || ! lintyes "$issue" "$pb" "$ph" || { echo "conveyor: card $c: its lint policy change is the one $OWNER approved"; pf=''; }
  # A policy file the card's issue names (lintcalled()) needs no yes, in every round: pf keeps only the others, so a
  # stop names only those. The kept hash (ph) is still the whole diff's, so a yes to that stop covers it as before.
  # So too a policy file the caller of `land-branch --lint-policy yes` approved (lintcalled()'s land).
  t=''; lb=''; if [ -n "$pf" ]; then
    local pk ix
    ix=$(git -C "$wt" rev-parse --path-format=absolute --git-path index) && pk=$(lintpackkeys "$wt" "$ix" "$(git -C "$wt" rev-parse HEAD)") || pk='lint push.ci'
    { t=$(lintcalled "$issue" "$pf" "$c" "$pk") && pf=$(jq -r '.other | join(", ")' <<<"$t") && lb=$(jq -r '.land | join(", ")' <<<"$t") && t=$(jq -r '.called | join(", ")' <<<"$t"); } \
      || { printf -v "$5" '%s' "lint: the engine could not read which lint policy files the card's issue calls for, so nothing landed"; return 1; }
  fi
  [ -z "$t" ] || echo "conveyor: card $c: lint policy: called for by the issue: $t"
  [ -z "$lb" ] || echo "conveyor: card $c: lint policy: approved at land-branch: $lb"
  # A new stop keeps the widths this diff needs on this main, never the old approval's: a width kept from it (one
  # number for every file, from before each file had its own) hashed the lines next to an edit, and a later main
  # edit of one of them asked for the yes again. So too when the yes covers the diff: ph is what a stop for a visible
  # change saves (visgate()) and what a fast merge widens from (settle(), lib/claim.sh).
  [ -z "$ph" ] || [ -z "$pb" ] || { ph=$(lintpolicy "$wt" "$(git -C "$wt" rev-parse HEAD)" "$pl") && ph=${ph%%$'\n'*} && [ -n "$ph" ]; } \
    || { printf -v "$5" '%s' "lint: the engine could not read the lint policy files that the change changes, so nothing landed"; return 1; }
}

# The lint policy that <worktree>'s staged change changes from <base>: the hash of that policy diff (each file's as
# lintpolicyhunks writes it, so a kept patch on a newer main mostly hashes the same) and the width of each file's
# places, by its path, `<hash> {"<path>": <width>, ...}` (one-line JSON), then its paths, one a line: each
# file that the lint.policy pathspecs of <lint field> (main's pack's) match, and .conveyor/project.json when its lint
# field changed (lintfield). A change that only removes lines from an exempt file (one that the files of a `ratchet: false`
# command match) only tightens, so it is left out. Nothing when no path is left. Fails when the change cannot be read.
# Paths are read whole, NUL-separated, so a name with a newline is one path. Each file's places are widened to one
# width, at least that file's in <least widths> (the hash's it is checked against, so a main that left only one copy
# of an approved place's lines does not drop its context lines and change the hash), 0 for a file it does not name. A
# number is every file's: an approval kept before each file had its own width hashed every file at that one.
lintpolicy() { # <worktree> <base> <lint field> [<least widths>]
  local a f p ix t h i k w lw=${4:-}; local -a ps xs ns fs=() lws ws=()
  local -A ex=()
  mapfile -d '' -t ps < <(jq -j '(.policy // [])[] + "\u0000"' <<<"${3:-null}")
  if [ ${#ps[@]} != 0 ]; then
    t=$(mktemp) || return 1
    # Each changed path: <added>\t<deleted>\t<path>.
    git -C "$1" diff --cached --no-renames -z --numstat "$2" -- "${ps[@]}" > "$t" || { rm -f "$t"; return 1; }
    mapfile -d '' -t ns < "$t"
    # The changed paths that each ratchet: false command's own pathspecs match (each command's set alone, so that its
    # :(exclude) entries apply only to it).
    for i in $(jq -r '(.commands // []) | to_entries[] | select(.value.ratchet == false) | .key' <<<"${3:-null}"); do
      mapfile -d '' -t xs < <(jq -j --argjson i "$i" '.commands[$i].files[] + "\u0000"' <<<"$3")
      git -C "$1" diff --cached --no-renames -z --name-only "$2" -- "${xs[@]}" > "$t" || { rm -f "$t"; return 1; }
      while IFS= read -r -d '' p; do ex["$p"]=1; done < "$t"
    done
    rm -f "$t"
    for p in "${ns[@]}"; do
      a=${p%%$'\t'*} p=${p#*$'\t'} p=${p#*$'\t'}
      [ -n "$p" ] || continue
      if [ "$a" != 0 ] || [ -z "${ex["$p"]:-}" ]; then fs+=("$p"); fi
    done
  fi
  ix=$(git -C "$1" rev-parse --path-format=absolute --git-path index) || return 1
  lintfield "$1" "$ix" "$2" && f=.conveyor/project.json || f=''
  [ ${#fs[@]} != 0 ] || [ -n "$f" ] || return 0
  # Each file's width (by path: a file a retry adds must not take another's): the widest its places need to be told
  # apart in <base>, and no less than its <least width>. One width for all hashed the lines next to an edit (#1575).
  mapfile -t lws < <(jq -rn --arg lw "$lw" '($lw | try fromjson catch null) as $o | $ARGS.positional[] as $p
    | if ($o | type) == "number" then $o elif ($o | type) == "object" then ($o[$p] // 0) else 0 end' --args "${fs[@]}")
  for k in "${!fs[@]}"; do w=${lws[$k]:-0}; [[ $w =~ ^[0-9]{1,6}$ ]] || w=0
    i=$(lintpolicyhunks "$1" "$2" "${fs[$k]}" "$w") || return 1; i=${i##*$'\n'}; [ "$i" -le "$w" ] || w=$i; ws+=("$w")
  done
  h=$({ for k in "${!fs[@]}"; do lintpolicyhunks "$1" "$2" "${fs[$k]}" "${ws[$k]}" || exit 1; done
    [ -z "$f" ] || git -C "$1" show ":$f" | jq -c '{lint, pushCi: .push.ci}'; } | git -C "$1" hash-object --stdin) && [ -n "$h" ] || return 1
  w=$(jq -cn '$ARGS.positional | (length / 2) as $n | [range($n) as $i | {(.[$i]): (.[$i + $n] | tonumber)}] | add // {}' --args "${fs[@]}" "${ws[@]}") || return 1
  printf '%s %s\n' "$h" "$w"; printf '%s\0' "${fs[@]}" ${f:+"$f"} | sort -zu | tr '\0' '\n'
}
# <worktree>'s staged diff of <path> from <base>, written the same for the same edit on a newer main where it can be
# told apart: no context lines, no index line, and each @@ header made `@@`, so lines main adds or removes away from
# the edit leave it as it was. A hunk's place is its removed lines, or, for a hunk that only adds, the line it follows.
# Each place is widened by <width> lines each side, and by one more again and again while <base>'s file names those
# lines more than once (a line such as `done` twice); widened, its lines are written after the header, the place's own
# lines marked: the same edit at another copy, or at a copy main adds, gives another text. The last line written is
# the widest any place got. Fails when the diff or <base>'s file cannot be read.
lintpolicyhunks() { # <worktree> <base> <path> <width>
  local o d rc=1
  o=$(mktemp) || return 1
  d=$(mktemp) || { rm -f "$o"; return 1; }
  # <base>'s file is empty when <base> has none (the change adds it).
  if git -C "$1" diff --cached --no-renames --binary -U0 "$2" -- ":(literal)$3" > "$d" \
    && { ! git -C "$1" cat-file -e "$2:$3" 2>/dev/null || git -C "$1" show "$2:$3" > "$o"; }; then
    # Header `@@ -<s>[,<c>] ...`: the hunk removes lines s to s+c-1, or, with c 0, adds after line s (0: at the top).
    awk -v w0="$4" 'FILENAME == ARGV[1] { o[++n] = $0; next }
      /^index / { next }
      # w: how many lines the place is widened by each side; a to e: the lines written after the header.
      /^@@ / { split(substr($2, 2), m, ","); s = m[1] + 0; c = (2 in m) ? m[2] + 0 : 1; l = c ? c : 1; print "@@"
        if (s == 0) next
        for (w = w0 + 0; ; w++) { a = s - w < 1 ? 1 : s - w; e = s + l - 1 + w > n ? n : s + l - 1 + w; k = 0
          for (p = 1; p + e - a <= n && k < 2; p++) { for (i = 0; i <= e - a && o[p + i] == o[a + i]; i++); if (i > e - a) k++ }
          if (k == 1) break }
        if (w > wm) wm = w
        # The lines of the place itself are marked "=": lines cut short at the start or end of the file can be the same
        # for two places (after the first or the second of a last done pair), and the mark tells them apart.
        if (w || !c) for (i = a; i <= e; i++) print (i < s || i > s + l - 1 ? " " : "=") o[i]
        next }
      { print }
      END { print wm + 0 }' "$o" "$d" && rc=0
  fi
  rm -f "$o" "$d"
  return $rc
}
# Whether the owner's yes covers the policy diff hashed <hash> (lintpolicy()'s `<hash> <widths>`; the hashes alone are compared): the card that stopped for it kept that hash in its <kept body file> (policy),
# and the issue now holds more approval lines than that body did, or than its policyyes says the stop's body did (a body a later card kept, keepbody(), lib/cardland.sh). A yes covers one diff: a change to a policy file after it gives another hash.
lintyes() { # <issue json> <kept body file> <hash>
  [ -n "$3" ] && jq -en --argjson now "$1" --slurpfile was "$2" --arg h "$3" "$SEE"'
    ($was[0] | objects) as $w | ($w.policy | split(" ")[0]) == ($h | split(" ")[0]) and ($now | approvals) > ($w | if .policyyes == null then approvals else .policyyes | numbers end)' >/dev/null 2>&1
}
# Space-separated subset of "lint push.ci" changed in .conveyor/project.json between <base> and <index> (both if unreadable).
lintpackkeys() { # <worktree> <index> <base>
  local a b keys=()
  a=$(git -C "$1" show "$3:.conveyor/project.json" 2>/dev/null | jq -c '{lint: (.lint // null), pushCi: (.push.ci // null)}' 2>/dev/null) || a=bad
  b=$(GIT_INDEX_FILE=$2 git -C "$1" show ":.conveyor/project.json" 2>/dev/null | jq -c '{lint: (.lint // null), pushCi: (.push.ci // null)}' 2>/dev/null) || b=bad
  [ "$a" != bad ] && [ "$b" != bad ] || { echo "lint push.ci"; return 0; }
  [ "$(jq -c .lint <<<"$a")" = "$(jq -c .lint <<<"$b")" ] || keys+=("lint")
  [ "$(jq -c .pushCi <<<"$a")" = "$(jq -c .pushCi <<<"$b")" ] || keys+=("push.ci")
  printf '%s\n' "${keys[*]}"
}
# Which lint policy files (lintpolicy()'s paths) the card's issue calls for, as JSON {called: [...], land: [...], other:
# [...]}: called, those
# that one body names by the file's path from the repository root, as a whole word, outside a fenced code block (the one
# fence reader, unfenced(), lib/issueform.sh); .conveyor/project.json (the pack's lint or push.ci field) only when that
# same body also names each changed field in <pack keys> (default "lint" when omitted for 3-arg callers; "lint push.ci"
# when passed empty). The bodies: the issue's own, and the one of the issue it comes from, read only as the owner
# approved it and only when the records show the link (a split part's parent: sliceget(); a review follow-up's:
# fuget(), lib/paths.sh). A card with no issue (number 0) counts only as such a part or follow-up: a main-red fix
# card's body is test output. A body that cannot be read, or that the fence reader refuses, names nothing, so the card
# stops for the yes as before (cardready(), lib/cardland.sh; settle(), lib/claim.sh). land: the others that the caller
# of `land-branch --lint-policy yes` approved (LANDLINTYES, one a line, landbranch(), lib/lane.sh). The yes is asked
# for the rest, other.
lintcalled() { # <issue json> <files, one a line> <card> [<pack keys>]
  local n p j='' a='' b='' pk=lint
  if [ $# -ge 4 ]; then pk=${4:-"lint push.ci"}; fi
  n=$(jq -r '.number // 0' <<<"$1") || return 1
  p=$(sliceparent "$1"); if [ -n "$p" ]; then j=$(sliceget "$p" "$n" "${3:-}") || j=''; else p=$(fuparent "$1"); [ -z "$p" ] || j=$(fuget "$p" "$n" "${3:-}") || j=''; fi
  if [ "$n" != 0 ] || [ -n "$j" ]; then a=$(jq -r '.body // "" | strings' <<<"$1") && a=$(unfenced 0 "" "$a") || a=''; fi
  [ -z "$j" ] || { b=$(jq -r '.body // "" | strings' <<<"$j") && b=$(unfenced 0 "" "$b"); } || b=''
  jq -cen --arg a "$a" --arg b "$b" --arg f "$2" --arg y "${LANDLINTYES:-}" --arg pk "$pk" '
    def esc: gsub("(?<c>[.*+?^$()\\[\\]{}|\\\\])"; "\\\(.c)");
    def keyok($t; $k): if $k == "lint" then $t | test("(^|[^A-Za-z0-9_-])lint(?![A-Za-z0-9_-])"; "i")
      else $t | test("(^|[^A-Za-z0-9_.-])" + ($k | esc) + "(?![A-Za-z0-9_-]|\\.[A-Za-z0-9_])"; "i") end;
    [$pk | split(" ")[] | select(. != "")] as $keys
    | def named($t; $x): ($t | test("(^|[^A-Za-z0-9_./-])" + ($x | esc) + "(?![A-Za-z0-9_/-]|\\.[A-Za-z0-9_])"))
      and ($x != ".conveyor/project.json" or (($keys | length) > 0 and all($keys[]; keyok($t; .))));
    [$y | split("\n")[] | select(. != "")] as $y
    | [$f | split("\n")[] | select(. != "")] | unique | map({f: ., c: (. as $x | named($a; $x) or named($b; $x)), y: IN($y[])})
    | {called: map(select(.c) | .f), land: map(select((.c | not) and .y) | .f), other: map(select((.c or .y) | not) | .f)}'
}
YESLINES='[.body // "" | splits("\r?\n") | select(startswith("Visible change approved:")) | sub("\\s+\\z"; "")]' # an issue's approval lines (jq, on its json), word for word but for the space at their end (sameyes(), visyes())
# The approval lines of <issue json> that are yeses to a visible change, as a JSON list (cardready(), keepbody()), by the <kept body file>: with its visiblelines, those lines still in the issue, word for word, each once, and after a stop that asked the yes to a visible change (visible), each line the stop's body did not hold too, less one for each of its other lines (yeses to lint policy alone) no longer there word for word: an edited lint line is no new yes (bug: editing its note made it count). A line that was there as a yes to lint policy alone never counts. After a stop for lint policy alone kept by an earlier engine: only the first visibleyes lines (all its lines when it has a policy hash and no count), and of those only the ones still first in the issue, in order, word for word. null (each line counts) with no such body, or after a stop that asked the yes to a visible change with none of these kept (visible, visgate()). Fails on a list, a count or a mark it cannot read.
vislines() { [ -n "$1" ] && [ -n "$2" ] && jq -e objects "$1" >/dev/null 2>&1 || { echo null; return 0; } # <kept body file> <issue json>
  jq -c --argjson now "$2" "def yes: $YESLINES; "'def take($pool): reduce .[] as $x ({pool: $pool, hit: [], miss: []}; (first(range(.pool | length) as $j | select(.pool[$j] == $x) | $j) // null) as $i | if $i == null then .miss += [$x] else .pool |= del(.[$i]) | .hit += [$x] end); if any(.policyyes, .visibleyes; . != null and (type != "number" or . < 0 or . >= 10000 or . != floor)) or (.visible | . != null and . != true) or (.visible and .visibleyes != null) or (.visiblelines | . != null and (type != "array" or length >= 10000 or any(.[]; type != "string"))) or (.visiblelines != null and .visibleyes != null) then error
    elif .visiblelines != null then . as $w | ($now | yes | take($w.visiblelines)) as $a | $a.hit + (if $w.visible then $a.miss | take($w | yes | take($w.visiblelines) | .miss) | .miss[(.pool | length):] else [] end) elif .visibleyes == null and (.visible or (.policy | type) != "string") then null else ($now | yes) as $is | yes[:.visibleyes // (yes | length)] as $was | $is[:[range($was | length) | select($was[.] != $is[.])] | first // ($was | length)] end' "$1" 2>/dev/null; }
visyes() { local l; l=$(vislines "$@") && jq -r 'if . == null then "" else length end' <<<"$l"; } # <kept body file> <issue json>: the count of vislines(), nothing for null (visplan())
lintstopbody() { jq -c --arg p "$2" --argjson l "$3" "def yes: $YESLINES; "'{body, policy: $p, visiblelines: ($l // yes)}' <<<"$1"; } # <issue json> <hash> <vislines() list>: the body a stop for lint policy alone keeps (cardready(); settle(), lib/claim.sh): the issue's, the policy diff's hash, and the list, else every approval line it holds
visstopbody() { jq -c --arg p "$2" --argjson l "$3" '{body} + (if $p == "" then {} else {policy: $p} end) + (if $l != null then {visiblelines: $l, visible: true} elif $p != "" then {visible: true} else {} end)' <<<"$1"; } # <issue json> <hash> <vislines() list>: the body a stop for a visible change keeps (visgate(), lib/card.sh): the issue's, with the policy diff's hash when set, and the list marked visible (each line after it is a yes to both); with no list, the mark alone where a hash is set. Bug: it kept no list, so the retry after took a lint yes for a visible one.
