# SPDX-License-Identifier: Apache-2.0
# The review of a plan: `conveyor.sh plan artifact | review | decide | gate` (commands/plan.sh, plancmd() in
# lib/planrun.sh). A plan's decisions, mockups and specs are its artifacts. A review round freezes them, with the talk, in a
# packet no one may write; 1 to PRVSEATS reviewers read it, each with a lens of its own and blind to the others (the
# ones on Codex one at a time, after the others, which run at once); then an optional Judge, who is not one of the reviewers, reads their findings with no seat named. Kept with
# the plan, in PLANS/<id>:
#   artifacts/<decision|mockup|spec>/<name>  the artifact's text. Each change is one more planRev (plansave()) and makes
#                       the latest round stale (prvput(), planspecstore()).
#   reviews/<n>/packet/ round n's packet, read-only: plan.json, messages.jsonl, artifacts/, manifest.json (the sha256
#                       of each artifact, prvmanifest()) and key.json {commitSha, planRev, artifactManifestSha}.
#   reviews/<n>/round.json  {round, key, state (running, done, failed or stopped), pid and pstart (the review command while it
#                       runs), stale, staleBy ("accept" or "change", or null), staleWhy, reason, seats: [{seat, role (reviewer or judge), cli, model, effort,
#                       lens, status (running, ok, failed or skipped), reason}], consensus {of (each reviewer seat,
#                       failed ones too), ok, failed}, findings: [{id, seat, severity, title, detail, quotes (each with
#                       its match), quoteMatch, verdict, judgeWhy, consensus {raised, of}, disposition, decided}],
#                       created, updated}. quoteMatch is the check of the quotes (prvquotes()), verdict the Judge's and
#                       disposition the owner's (prvset()): no one of them sets another. decided counts the owner's
#                       writes of the finding's disposition (0, or absent, before the first), so a decision made on
#                       what was read names what it saw (prvdecide() --decided).
#   reviews/<n>/seats/<k>.prompt, .out, .err  seat k's prompt, CLI output and errors. A reviewer's output and errors
#                       are written here only when each seat, the Judge too, has ended (prvblind()).
#   reviews/exceptions.jsonl  a line for each finding the owner has declined, and not decided again since: {round,
#                       finding, severity, title, reason, time}.
# A seat runs as a plan's run does (planexec()), read-only, in a detached worktree of the packet's commit, and its spend
# goes to the planning ledger (planspend()). A round starts only when the plan has some of its cap left and a batch
# drafted from its decisions, mockups and specs as they are (`plan draft`, planbatchfresh() of lib/plandraft.sh); its seats
# are not cut at the cap. Sourced by commands/plan.sh after lib/planrun.sh.
PRVSEATS=6 # the most reviewer seats a round takes; the Judge is not one of them
PRVSEV='["P0","P1","P2","P3"]'
PRVHOW="Read only: change no file, run no command that writes, and file nothing. A P0 is a flaw that must stop the plan from being filed, a P1 one to fix before the work starts, a P2 one to fix and a P3 a small one."
# The answers a seat must give, read as an allowlist: a reviewer's {"findings": [...]}, each finding {severity, title,
# detail?, quotes?}, each quote a line of the project {file, line, text} or words of an artifact {artifact, anchor};
# the Judge's {"verdicts": [...]}, each {finding, verdict, same?, why?}, one for each finding of the round.
PRVOK='def quoteok: type == "object" and ((keys == ["file", "line", "text"] and (.file | type == "string" and test("^[^/]") and (test("(^|/)\\.\\.(/|$)") | not))
    and (.line | type == "number" and . >= 1 and . == floor) and (.text | type == "string" and test("\\S")))
  or (keys == ["anchor", "artifact"] and (.artifact | type == "string" and test("^(decision|mockup|spec)/[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")) and (.anchor | type == "string" and test("\\S"))));
def findok($sev): type == "object" and has("severity") and has("title") and ((keys - ["detail", "quotes", "severity", "title"]) == [])
  and (.severity | IN($sev[])) and (.title | type == "string" and test("\\S")) and ((.detail // "") | type == "string")
  and ((.quotes // []) | type == "array" and all(.[]; quoteok));
def findingsok($sev): type == "object" and keys == ["findings"] and (.findings | type == "array" and all(.[]; findok($sev)));
def verdictsok($ids): type == "object" and keys == ["verdicts"] and (.verdicts | type == "array" and (map(.finding?) | sort) == ($ids | sort)
  and all(.[]; type == "object" and has("finding") and has("verdict") and ((keys - ["finding", "same", "verdict", "why"]) == [])
    and (.finding | IN($ids[])) and (.verdict | IN("valid", "invalid", "unclear")) and ((.why // "") | type == "string")
    and ((.same // []) | type == "array" and all(.[]; IN($ids[])))));'
# <id>: the number of its latest review round, 0 with none.
prvlast() {
  local f x n=0
  for f in "$PLANS/$1"/reviews/*/round.json; do
    x=${f%/round.json}; x=${x##*/}
    if [[ -f $f && $x =~ ^[1-9][0-9]*$ ]] && [ "$x" -gt "$n" ]; then n=$x; fi
  done
  echo "$n"
}
# <id> <round> <jq filter> [jq option...]: round.json changed by the filter, updated now, through a new file moved over it.
prvsave() {
  local f=$PLANS/$1/reviews/$2/round.json t
  t=$f.$BASHPID
  jq -c "${@:4}" --arg now "$(clock)" "($3) | .updated = \$now" "$f" > "$t" && mv -f "$t" "$f" || { rm -f "$t"; return 1; }
}
# <artifacts folder> [list]: its manifest, a JSON array of {artifact (decision/<name>, mockup/<name> or spec/<name>), sha256}, by name.
# The specs are read with no link followed (planspecpy(), lib/planspec.sh). When they are refused, it says why on stderr and
# fails; with list, for plan list, {artifact: "spec", sha256: null} stands for them, so the manifest matches no review or draft.
prvmanifest() {
  local f m s specs='' rc=0
  # A linked artifacts folder is refused also when the folder behind it has no spec: the plan's own spec can be hidden so.
  # The specs come first, so that a linked artifacts folder is named before a file behind it is opened.
  if [ -L "$1" ] || [ -L "$1/spec" ] || [ -e "$1/spec" ]; then
    specs=$(planspecpy manifest "$1") || rc=$?
    if [ "$rc:${2-}" = 2:list ]; then specs='{"artifact":"spec","sha256":null}'
    elif [ "$rc" != 0 ]; then return 1; fi
  fi
  m=$(for f in "$1"/decision/* "$1"/mockup/*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    s=$(p_sha256 < "$f") && jq -cn --arg a "${f#"$1"/}" --arg s "$s" '{artifact: $a, sha256: $s}' || exit 1
  done) || return 1
  jq -sc 'sort_by(.artifact)' <<<"$m $specs"
}
# A round stale by an accept (or a legacy round with no staleBy whose staleWhy ends with the accept text).
PRVSTALEACCEPT='def accepttail: "was accepted: the plan must change and be reviewed again"; def acceptwhy($id): "the finding \($id) \(accepttail)"; def stalebyaccept: .stale == true and ((.staleBy == "accept") or ((.staleBy == null) and (.staleWhy | type == "string") and (.staleWhy | endswith(accepttail))));'
# <id> <why>: the latest round marked stale by a change, with why, unless it is already stale for a non-accept reason.
# Overwrites a round that is only stale by an accept so it stops taking decisions. The caller holds the plan's lock.
prvstale() {
  local n
  n=$(prvlast "$1")
  [ "$n" -gt 0 ] || return 0
  ! jq -e "$PRVSTALEACCEPT"'(.stale == true) and (stalebyaccept | not)' "$PLANS/$1/reviews/$n/round.json" > /dev/null || return 0
  prvsave "$1" "$n" '. + {stale: true, staleBy: "change", staleWhy: $w}' --arg w "$2"
}
# <file | -> <what it is>: its text (planmsg()), or exit 2 when it cannot be read or holds no text.
prvread() { planmsg "$1" 2> /dev/null || plandie "$2 $1 cannot be read or holds no text; nothing changed"; }
# <id> decision|mockup|spec <name> <file | ->: the artifact stored (prvput(), or planspecstore() for spec).
prvartifact() {
  local m f=$4 tmp rc=0
  [[ $2 == decision || $2 == mockup || $2 == spec ]] || { plandie "an artifact is a decision, a mockup or a spec, not $2; nothing changed"; return; }
  [[ $3 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || { plandie "\"$3\" is no artifact name: letters, digits, dots, dashes and underscores, 64 at most; nothing changed"; return; }
  if [ "$f" != - ]; then
    [[ $f == /* ]] || f=$CALLED/$f
    [[ -f $f && ! -L $f ]] || { plandie "the artifact file $4 must be a regular file and not a link; nothing changed"; return; }
  fi
  if [ "$2" = spec ]; then
    tmp=$(mktemp "${TMPDIR:-/tmp}/conveyor-spec.XXXXXX") || return 1
    m=$(planspecval "$4" "$tmp" '' '' '' '' '' '') || { rm -f "$tmp"; return 2; }
    planlocked "$1" planspecstore "$1" "$3" "$tmp" "$m" || rc=$?
    rm -f "$tmp"; return "$rc"
  fi
  m=$(prvread "$4" "the artifact file") || return
  planlocked "$1" prvput "$1" "$2" "$3" "$m" --check
}
# <id> <kind> <name> <text> [--check]: plan artifact checks the changed draft under the same lock.
# Write the artifact, then one more planRev (for decision/batch, draftRepair and batchStale cleared)
# and the latest round stale, and for a decision
# the record's ground complete when its live run has its worktree (plangrounded(), lib/planrun.sh); nothing when its
# text is as it was. The caller holds the plan's lock. The text is written first to .<name>.<pid>, a name the readers
# that take no lock (the Board's mockup read: .claude/scripts/dashboard_server_plans.py) never glob and no artifact has, then renamed. Bug:
# written to <name>.<pid>, it was read as one more decision, or a half-written one.
prvput() {
  local id=$1 f=$PLANS/$1/artifacts/$2/$3 t=$PLANS/$1/artifacts/$2/.$3.$BASHPID rev filt='.'
  if [ -f "$f" ] && [ "$(<"$f")" = "$4" ]; then echo "conveyor: plan $id: the $2 $3 is as it was; nothing changed"; return 0; fi
  mkdir -p "${f%/*}" && printf '%s\n' "$4" > "$t" && mv -f "$t" "$f" || { rm -f "$t"; return 1; }
  [ "$2/$3" != decision/batch ] || filt='del(.draftRepair, .batchStale)'
  local batch=$PLANS/$id/artifacts/decision/batch b points=''
  if [ "${5:-}" = --check ] && [ -f "$batch" ]; then
    if [ "$2/$3" = decision/batch ] || ! b=$(pfbatch "$batch") || [ -z "$b" ] ||
      jq -e --arg path "$2/$3" '
      $path == ("decision/" + .plan) or $path == ("mockup/" + .mockup)' <<<"$b" >/dev/null; then
      points=$(pfrecheck "$id") || return 1
      filt+=' | .draftPoints = $points[0]'
    fi
  fi
  plansave "$id" "$filt" --slurpfile points <(printf '%s' "$points") && rev=$(jq -r .planRev "$PLANS/$id/plan.json") || return 1
  [ "$2" != decision ] || plangrounded "$id" || return 1
  prvstale "$id" "the $2 $3 changed: planRev $rev" || return 1
  echo "conveyor: plan $id: the $2 $3 stored; planRev $rev"
}
# --seat <cli>,<model>,<effort>,<lens> (1 to PRVSEATS) [--judge <cli>,<model>,<effort>]: the round's seats, a JSON
# array (the reviewers 1 to n, then the Judge), each checked as a plan's seat is (planseat()); exit 2 on a wrong one.
prvseats() {
  local s=() j='' a k=0 cli model effort lens x out=()
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || { plandie "$1 needs a value; nothing started"; return; }
    case $1 in
      --seat) s+=("$2") ;;
      --judge) [ -z "$j" ] || { plandie "a review takes one --judge at most; nothing started"; return; }; j=$2 ;;
      *) plandie "plan review takes --seat and --judge, not $1; nothing started"; return ;;
    esac
    shift 2
  done
  [ ${#s[@]} -ge 1 ] && [ ${#s[@]} -le "$PRVSEATS" ] || { plandie "a review takes 1 to $PRVSEATS --seat, not ${#s[@]}; nothing started"; return; }
  for a in "${s[@]}"; do
    k=$((k + 1)); IFS=, read -r cli model effort lens x <<<"$a"
    [[ -z $x && $lens =~ ^[a-z][a-z0-9-]{0,31}$ ]] || { plandie "--seat is <cli>,<model>,<effort>,<lens>, the lens small letters, digits and dashes, not $a; nothing started"; return; }
    planseat "$cli" "$model" "$effort" || return
    out+=("$(jq -cn --argjson k "$k" --arg c "$cli" --arg m "$model" --arg e "$effort" --arg l "$lens" '{seat: $k, role: "reviewer", cli: $c, model: $m, effort: $e, lens: $l, status: "running", reason: null}')") || return 1
  done
  if [ -n "$j" ]; then
    IFS=, read -r cli model effort x <<<"$j"
    [[ -z $x && -n $effort ]] || { plandie "--judge is <cli>,<model>,<effort>, not $j; nothing started"; return; }
    planseat "$cli" "$model" "$effort" || return
    out+=("$(jq -cn --argjson k "$((k + 1))" --arg c "$cli" --arg m "$model" --arg e "$effort" '{seat: $k, role: "judge", cli: $c, model: $m, effort: $e, lens: null, status: "running", reason: null}')") || return 1
  fi
  printf '%s\n' "${out[@]}" | jq -cs .
}
# <id> <seats>: the next round's packet frozen, read-only, and its round.json written (running, this command's pid);
# prints the round's number. Refused (exit 2) while a run of the plan or a round lives, when the plan has no batch or
# one drafted from other decisions, mockups and specs (planbatchfresh(), lib/plandraft.sh), or when the plan has spent its
# cap or a run's spend has no price. The caller holds the plan's lock, so no pick lands between the check and the packet.
prvfreeze() {
  local id=$1 d=$PLANS/$1 r state pid ps cap s n sha p m key
  r=$(<"$d/plan.json") && jqget "$r" state state pid pid pstart ps planusd cap || return 1
  [ "$state" != running ] || ! p_alive "$pid" "$ps" || { plandie "plan $id has a live run: review it when the run ends; nothing started"; return; }
  s=$(planbatchfresh "$id") || return 1
  [ "$s" = true ] || { plandie "the plan has no draft of its issues for the decisions, mockups and spec as they are: run plan draft $id; nothing started"; return; }
  n=$(prvlast "$id")
  if [ "$n" -gt 0 ]; then
    jqget "$(<"$d/reviews/$n/round.json")" state state pid pid pstart ps || return 1
    [ "$state" != running ] || ! p_alive "$pid" "$ps" || { plandie "review round $n of plan $id runs; nothing started"; return; }
  fi
  s=$(planspent "$id") || return 1
  [ "$s" != null ] || { plandie "the spend of a run of plan $id has no price, so its cap of \$$cap cannot be held; nothing started"; return; }
  jq -en --argjson s "$s" --argjson c "$cap" '$s < $c' > /dev/null || { plandie "plan $id has spent \$$s of its cap of \$$cap; nothing started"; return; }
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { plandie "$BRANCH has no commit; nothing started"; return; }
  n=$((n + 1)); p=$d/reviews/$n/packet
  # A folder of round n with no round.json is a freeze cut off before its end (prvlast() counts no such round): it goes,
  # read-only packet too. Bug: its packet refused the copy of plan.json, so each later review of the plan failed.
  [ ! -e "$d/reviews/$n" ] || { chmod -R u+w "$d/reviews/$n" && rm -rf "$d/reviews/$n"; } || return 1
  mkdir -p "$p/artifacts" "$d/reviews/$n/seats" && cp "$d/plan.json" "$p/" || return 1
  [ ! -f "$d/messages.jsonl" ] || cp "$d/messages.jsonl" "$p/" || return 1
  [ ! -d "$d/artifacts" ] || cp -R "$d/artifacts/." "$p/artifacts/" || return 1
  m=$(prvmanifest "$p/artifacts") && printf '%s\n' "$m" > "$p/manifest.json" || return 1
  key=$(jq -cn --arg c "$sha" --argjson r "$(jq .planRev "$p/plan.json")" --arg a "$(p_sha256 <<<"$m")" '{commitSha: $c, planRev: $r, artifactManifestSha: $a}') || return 1
  printf '%s\n' "$key" > "$p/key.json" && chmod -R a-w "$p" || return 1
  jq -cn --argjson n "$n" --argjson k "$key" --argjson p "$$" --arg ps "$(p_started "$$")" --argjson s "$2" --arg now "$(clock)" \
    '{round: $n, key: $k, state: "running", pid: $p, pstart: $ps, stale: false, staleBy: null, staleWhy: null, reason: null, seats: $s, consensus: null, findings: [], created: $now, updated: $now}' \
    > "$d/reviews/$n/round.json" || return 1
  echo "$n"
}
# Keep the full manifest for the round key, but send only the latest mockup and the batch's.
prvpacket() {
  local a s n batch=$1/artifacts/decision/batch named=''
  n=$(planmockvs "$1" | tail -n 1) || return 1
  if [ -f "$batch" ]; then
    named=$(pfbatch "$batch" | jq -r '.mockup // ""') || return 1
  fi
  printf '## The talk of the plan, oldest first\n\n'
  [ ! -f "$1/messages.jsonl" ] || jq -r '"### \(if .role == "user" then "The owner" elif .role == "note" then "A note of the engine" else "The planner" end)\n\n\(.text)\n"' "$1/messages.jsonl"
  printf '## The decisions, mockups and specs\n\n'
  while read -r a s; do
    if [[ $a == mockup/* && $a != "mockup/${n:+v$n}" && $a != "mockup/$named" ]]; then continue; fi
    printf '### %s (sha256 %s)\n\n%s\n\n' "$a" "$s" "$(<"$1/artifacts/$a")"
  done < <(jq -r '.[] | "\(.artifact) \(.sha256)"' "$1/manifest.json")
}
# <packet> <seat> <lens> <commit>: a reviewer's prompt. It names no other seat.
prvask() {
  printf '%s\n' "You are reviewer $2 of a plan of work. Other reviewers read it apart from you. Find the flaws of its architecture, its security (its CSP too) and its scope, and most of all those your lens names." \
    "Lens: $3" "This folder is the project at commit $4: read what you need of it. $PRVHOW" \
    'Give each flaw quotes that show it: a line of the project as {"file": "<path>", "line": <number>, "text": "<words of that line>"}, or words of a decision, mockup or spec as {"artifact": "<decision, mockup or spec>/<name>", "anchor": "<its words>"}.' \
    'Flag duplication against existing repository helpers or data sources (with repository file/line quotes) or parallel implementations across proposed parts (with artifact anchors).' \
    'For state changes, trace concurrent writes, retries and a crash partway through. Flag any invalid state, lost update or repeated effect they can cause.' \
    'End your answer with one JSON object, with nothing after it: {"findings": [{"severity": "P0", "title": "...", "detail": "...", "quotes": [...]}]}, or {"findings": []} when you find no flaw.' ''
  prvpacket "$1"
}
# <packet> <findings> <commit>: the Judge's prompt: the findings with no seat, CLI or model named.
prvjudgeask() {
  printf '%s\n' "You are the Judge of a review of a plan of work. Reviewers who did not see each other's work gave the findings below, and you are not told who gave each. Say of each one if it is valid, invalid or unclear, and name the other findings that are the same flaw." \
    "This folder is the project at commit $3: read what you need of it. $PRVHOW" \
    'End your answer with one JSON object, with nothing after it: {"verdicts": [{"finding": "F1", "verdict": "valid", "same": ["F3"], "why": "..."}]}, one entry a finding.' '' '## The findings' ''
  jq -r '.[] | "### \(.id) (\(.severity)): \(.title)\n\n\(.detail)\n\nQuotes: \(.quotes | tojson)\n"' <<<"$2"
  prvpacket "$1"
}
# <output> <key>: the JSON object that starts at the last {"<key>": of the answer's text, read from its CLI's output
# (TATEXT); nothing when there is none that parses.
prvanswer() {
  jq -nc --rawfile events "$1" --arg k "$2" '[$events | split("\n")[] | '"$TATEXT"'] | join("") as $t
    | [$t | match("\\{\\s*\"" + $k + "\"\\s*:"; "g")] | last | select(. != null)
    | $t[.offset:] | sub("\\s*(```)?\\s*$"; "") | fromjson? // empty'
}
# <seats folder> <seat> <cli> <model> <effort> <worktree>: the seat's CLI run on its prompt (planexec(); a Codex seat
# keeps a session file until prvspend() prices it), its output and errors where the caller sends them; the CLI's exit.
prvexec() { ( planexec "$3" "$4" "$5" "$6" ) < "$1/$2.prompt"; }
# prvexec()'s arguments: prvexec() run by a seat's own process, started in the background (prvblind(), prvjudge()),
# in a child of its own (prvend()). A stop's TERM to the seat (prvcut()) ends that child, and a TERM that came before
# the child was known is acted on once it is (bug: a TERM after the trap was set but before the CLI started let the
# CLI run on). The seat ends once its CLI has, so its output is whole before it is priced, and with PRVCUT when its CLI
# failed. A seat that had ended by itself keeps its own exit.
prvseat() {
  local cut='' w='' x y c=''
  trap 'cut=1 w=1; [ -z "${c:-}" ] || prvend "$c"' TERM
  prvexec "$@" & c=$!
  [ -z "$cut" ] || prvend "$c"
  wait "$c"; x=$?
  # A wait the TERM cut short: the CLI's own exit is waited for again (127: it was waited for already).
  while [ -n "$w" ]; do w=''; wait "$c"; y=$?; [ "$y" = 127 ] || x=$y; done
  [ -z "$cut" ] || [ "$x" = 0 ] || x=$PRVCUT
  return "$x"
}
# <pid>: true when the process is a child of this shell: a reaped child's pid can be another process's by now.
prvmine() { [ "$(ps -o ppid= -p "$1" 2> /dev/null | tr -d ' ')" = "$BASHPID" ]; }
# <pid>: a seat's run of prvexec(), a child of this shell (prvseat()), ended with each process under it: held (STOP)
# so it starts no more, each process under it ended (taend()), then told to end (TERM). Never taend() on the child
# itself, which stays a zombie until it is waited on. A pid that is not this shell's child is left alone.
prvend() {
  local p
  prvmine "$1" || return 0
  kill -STOP "$1" 2> /dev/null
  for p in $(pgrep -P "$1" 2> /dev/null); do taend "$p"; done
  kill -TERM "$1" 2> /dev/null; kill -CONT "$1" 2> /dev/null
}
# <seat pid>: the seat ended for a stop: the seat's process told (TERM), and it ends its CLI (prvseat()). A pid that is
# not this shell's child is left alone (bug: a seat's reaped pid, taken by another process, was signalled).
prvcut() {
  ! prvmine "$1" || kill -TERM "$1" 2> /dev/null
  return 0
}
# The TERM prvreview() traps (plan stop, prvhalt()): the round marked stopped, and each seat that runs (the caller's
# prvlive, still this shell's child) ended here (prvcut()), not only by prvwait(): a TERM that came after prvwait() read
# the mark but before its wait began does not cut that wait short (bug: the seat ran on, so the stop waited in vain and
# its grace's taend() could end the review before it priced the seat).
prvterm() {
  local p
  prvstopped=1
  for p in "${prvlive[@]}"; do prvcut "$p"; done
}
# <seat pid>: waits for the seat (prvseat()), a child of this shell, and returns its exit, then takes it out of the
# caller's prvlive. Once the review is stopped
# (the TERM prvreview() traps, which cuts a wait short), the seat is ended (prvcut()) and waited on again. plan stop
# (prvhalt()) signals the review command alone, so no process of the review that prices a seat or saves the round is
# ended by it: the review ends its seats itself (bug: the stop's TERM to each process of the review ended the one that
# wrote a seat's ledger row).
prvwait() {
  local rc p q=()
  [ -z "${prvstopped:-}" ] || prvcut "$1"
  wait "$1"; rc=$?
  # Still this shell's child: the wait was cut short.
  while [ -n "${prvstopped:-}" ] && prvmine "$1"; do prvcut "$1"; wait "$1"; rc=$?; done
  for p in "${prvlive[@]}"; do [ "$p" = "$1" ] || q+=("$p"); done
  prvlive=("${q[@]}")
  return "$rc"
}
# <path>: a pipe made at that path, opened, then its path removed: sets the caller's prvr (its read end) and prvw (its
# write end). The third descriptor only keeps the read end's open from waiting for a writer.
prvpipe() {
  local t
  mkfifo "$1" || return 1
  exec {t}<> "$1" {prvw}> "$1" {prvr}< "$1" || { rm -f "$1"; return 1; }
  exec {t}>&-
  rm -f "$1"
}
# <cli> <model> <effort>: serve planuse() requests for prvwatch() over stdin (one temp path a line) and stdout (one
# JSON line a request). Reuses planuse() directly so live reviewer spend matches settled spend across all four CLIs.
prvusage() {
  local p u
  while IFS= read -r p; do
    u='{}'
    if [ -f "$p" ] && [ ! -L "$p" ]; then
      u=$(planuse "$1" "$2" "$3" "$p" 2> /dev/null) || u='{}'
      u=${u%%$'\n'*}
      [ -n "$u" ] || u='{}'
    fi
    printf '%s\n' "$u"
  done
}
# <live json> <seat> <role> <cli> <model> <effort> <worktree> [watch flags...]: forward stdin to stdout unchanged while
# updating mode-0600 live progress JSON via pylib.planreads.
prvwatch() {
  local live=$1 k=$2 role=$3 cli=$4 model=$5 effort=$6 wt=$7
  shift 7
  [ -d "${CODE:-}" ] || CODE=$HERE
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.planreads --watch "$live" --seat "$k" --role "$role" --cli "$cli" --model "$model" --effort "$effort" --checkout "$wt" "$@"
}
# <done pipe> <output pipe> <errors pipe> <seat> <prvseat()'s arguments>: a seat's own process (prvblind()). The seat
# runs (prvseat()) with its output and errors in two temporary files deleted at once, which this process alone holds,
# and the seat holds none of the three pipes. When the seats directory exists, stdout streams through prvwatch() in
# blind mode so seats/<k>.live.json updates while seats/*.out stays absent until the round finishes. prvseat() runs in
# this shell so its TERM trap handles plan stop directly; once it returns, late TERM is ignored until prvwatch() drains
# and "<seat> <exit>" plus output and errors are sent to the pipes.
prvreport() {
  local dw=$1 po=$2 pe=$3 k=$4 f t wo ro we re rc s=$5 c=$7 m=$8 e=$9 wt=${10} d='' wr='' ww='' wp='' qr='' qw='' ar='' aw='' up='' prvr='' prvw=''
  shift 4
  for f in o e; do
    t=$(mktemp "${TMPDIR:-/tmp}/conveyor-seat.XXXXXX") || return 1
    if [ "$f" = o ]; then exec {wo}> "$t" {ro}< "$t"; else exec {we}> "$t" {re}< "$t"; fi || { rm -f "$t"; return 1; }
    rm -f "$t"
  done
  if [ -d "$s" ] && d=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-pipe.XXXXXX") && prvpipe "$d/w"; then
    wr=$prvr ww=$prvw
    if prvpipe "$d/q" && qr=$prvr qw=$prvw && prvpipe "$d/a" && ar=$prvr aw=$prvw; then
      rmdir "$d"
      prvusage "$c" "$m" "$e" <&"$qr" >&"$aw" \
        {dw}>&- {po}>&- {pe}>&- {ro}>&- {re}>&- {wo}>&- {we}>&- {wr}>&- {ww}>&- {qw}>&- {ar}>&- {qr}>&- {aw}>&- & up=$!
      exec {qr}>&- {aw}>&-
      prvwatch "$s/$k.live.json" "$k" reviewer "$c" "$m" "$e" "$wt" --blind --usage-req-fd 3 --usage-res-fd 4 \
        <&"$wr" 1>&"$wo" 2>&"$we" 3>&"$qw" 4<&"$ar" \
        {dw}>&- {po}>&- {pe}>&- {ro}>&- {re}>&- {wr}>&- {wo}>&- {ww}>&- {qw}>&- {ar}>&- & wp=$!
      exec {wr}>&- {qw}>&- {ar}>&-
    else
      [ -z "$qr" ] || exec {qr}<&- {qw}>&-
      rmdir "$d"
      prvwatch "$s/$k.live.json" "$k" reviewer "$c" "$m" "$e" "$wt" --blind <&"$wr" 1>&"$wo" 2>&"$we" \
        {dw}>&- {po}>&- {pe}>&- {ro}>&- {re}>&- {wr}>&- {wo}>&- {ww}>&- & wp=$!
      exec {wr}>&-
    fi
    prvseat "$@" 1>&"$ww" 2>&"$we" {dw}>&- {po}>&- {pe}>&- {ro}>&- {re}>&- {wo}>&-; rc=$?
    trap '' TERM
    exec {ww}>&-
    wait "$wp" 2> /dev/null || :
    [ -z "$up" ] || wait "$up" 2> /dev/null || :
  else
    [ -z "$d" ] || rm -rf "$d"
    prvseat "$@" 1>&"$wo" 2>&"$we" {dw}>&- {po}>&- {pe}>&- {ro}>&- {re}>&-; rc=$?
  fi
  exec {wo}>&- {we}>&-
  echo "$k $rc" >&"$dw"
  cat <&"$ro" >&"$po" && exec {po}>&- && cat <&"$re" >&"$pe"
}
# <seats folder> <worktree> <reviewer seat json>...: the reviewers run at once (prvexec()), blind to each other: the
# output and errors of each go to a temporary file deleted before the seat starts, which only that seat's own process
# holds (prvreport()), so no seat can open the work of another by a path, and the Judge after them neither. This shell
# holds only pipes, and a seat's pipes carry nothing until that seat has ended (bug: this shell held each seat's file,
# so a seat that ran read another's output through /proc/<this shell>/fd/<n>). Each seat is read when it says it has
# ended, in the order they end, then reaped by its pid (prvwait()): no `wait -n`, which before bash 5.3 can miss a seat
# that ended before the wait began (bug: the review then failed before it priced its seats). When each has ended, sets
# the caller's prvo[seat], prve[seat] and prvrc[seat]: its output, its errors and its CLI's exit.
prvblind() {
  local s=$1 wt=$2 d x k c m e f rc prvr prvw dr dw fds=() or=() ow=() er=() ew=() pids=()
  shift 2
  d=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-pipe.XXXXXX") || return 1
  prvpipe "$d/done" || { rm -rf "$d"; return 1; }
  dr=$prvr dw=$prvw
  for x in "$@"; do
    k=$(jq .seat <<<"$x") && prvpipe "$d/o$k" && or[k]=$prvr ow[k]=$prvw && prvpipe "$d/e$k" || { rm -rf "$d"; return 1; }
    er[k]=$prvr ew[k]=$prvw; fds+=("${or[k]}" "${ow[k]}" "${er[k]}" "${ew[k]}")
  done
  rmdir "$d"
  # No seat starts after a stop; a seat that runs is ended by it (prvterm(), prvwait()).
  for x in "$@"; do
    [ -z "${prvstopped:-}" ] || break
    jqget "$x" seat k cli c model m effort e || return 1
    ( for f in "$dr" "${fds[@]}"; do [ "$f" = "${ow[k]}" ] || [ "$f" = "${ew[k]}" ] || exec {f}>&-; done
      prvreport "$dw" "${ow[k]}" "${ew[k]}" "$k" "$s" "$k" "$c" "$m" "$e" "$wt" ) & pids[k]=$!; prvlive+=("$!")
  done
  for f in "$dw" "${ow[@]}" "${ew[@]}"; do exec {f}>&-; done
  for k in "${!or[@]}"; do [ -n "${pids[k]:-}" ] || for f in "${or[k]}" "${er[k]}"; do exec {f}<&-; done; done
  # A stop's TERM does not end the read: prvterm() cuts each seat, and each says it has ended. A seat's process that
  # ended with no word (the done pipe's end: no seat holds it) is read empty, with its process's exit.
  while [ "${#pids[@]}" -gt 0 ]; do
    rc=''
    if ! read -r k rc <&"$dr"; then for k in "${!pids[@]}"; do break; done; rc=''; fi
    [ -n "${pids[k]:-}" ] || return 1
    prvo[k]=$(cat <&"${or[k]}") && prve[k]=$(cat <&"${er[k]}") || return 1
    for f in "${or[k]}" "${er[k]}"; do exec {f}<&-; done
    prvwait "${pids[k]}"; x=$?
    prvrc[k]=${rc:-$x}
    unset 'pids[k]'
  done
  exec {dr}<&-
}
# <exit> <errors>: why a seat whose CLI ended with that exit failed, "" when it did not.
prvwhy() {
  if [ "$1" = 124 ]; then echo "the seat took more than $PLANLIMIT seconds"
  elif [ "$1" != 0 ]; then echo "exit $1: $(cliwords "$2" | tail -n 5)"; fi
}
# <id> <round> <seat json> [<output file>]: the seat's spend, from its output (seats/<seat>.out when no file is
# given), added to the ledger; then a Codex seat's session file (rollout()) removed, so no seat after it can read it.
prvspend() {
  local k c m e o line
  jqget "$3" seat k cli c model m effort e || return 1
  o=${4:-$PLANS/$1/reviews/$2/seats/$k.out}
  line=$(jq -cn --arg p "$1" --argjson n "$2" --argjson k "$k" --arg now "$(clock)" --arg c "$c" --arg m "$m" --arg e "$e" \
    '{plan: $p, review: $n, seat: $k, time: $now, cli: $c, model: $m, effort: $e}') || return 1
  # Hold index.lock so plan move cannot replace spend.jsonl while a review seat appends.
  planlocked "$1" planspend "$line" "$c" "$m" "$e" "$o" > /dev/null || return 1
  [ "$c" != codex ] || rm -f "$(rollout "$o")"
}
# <id> <round> <worktree> <reviewer seat json>...: those reviewers run at once (prvblind()), then each one's spend
# added to the ledger (prvspend()), from a temporary file of its output deleted at once, as the seats folder gets the
# outputs only after the Judge, and each live sidecar removed once settled. So each spend is kept by a stop while the Judge runs, and the session file of a Codex
# seat is gone before the next group starts. Sets the caller's prvo, prve and prvrc as prvblind() does.
prvgroup() {
  local id=$1 n=$2 wt=$3 x k y
  shift 3
  prvblind "$PLANS/$id/reviews/$n/seats" "$wt" "$@" || return 1
  for x in "$@"; do
    k=$(jq .seat <<<"$x") || return 1
    [ -n "${prvrc[k]+set}" ] || continue # a seat a stop kept from starting: it spent nothing
    y=$(mktemp "${TMPDIR:-/tmp}/conveyor-seat.XXXXXX") || return 1
    printf '%s' "${prvo[k]}${prvo[k]:+$'\n'}" > "$y" && prvspend "$id" "$n" "$x" "$y" || { rm -f "$y"; return 1; }
    rm -f "$y" "$PLANS/$id/reviews/$n/seats/$k.live.json" "$PLANS/$id/reviews/$n/seats/$k.live.json".*
  done
}
# <seats> <seat> <why, or "" when ok>: the seats with that one's status set.
prvstatus() {
  jq -c --argjson k "$2" --arg w "$3" 'map(if .seat == $k then . + (if $w == "" then {status: "ok", reason: null}
    elif ($w | startswith("skipped: ")) then {status: "skipped", reason: $w[9:]} else {status: "failed", reason: $w} end) else . end)' <<<"$1"
}
# <round folder> <commit> <findings>: the findings with each quote's match and their quoteMatch: a line of the project
# matches when the file at the commit has that line and the line holds the quote's text (its ends trimmed); an artifact's
# words when the packet's copy still has the manifest's sha256 and holds them. match is match, mismatch (the line or
# artifact is there, the words are not), missing (no such file, line or artifact; a folder or a link is no file) or changed (the packet's copy no
# longer has its sha256); quoteMatch is verified (each quote matches), failed or none (no quote). The findings, a quote
# and the Judge's verdicts reach jq by file or stdin here and in prvreview(), never as one argument: a finding's detail
# has no bound, and Linux refuses one argument over 128 KiB (bug: such a review ended in a jq error).
prvquotes() {
  local d=$1 q a l t x m res=()
  while IFS= read -r q; do
    m=missing
    if jq -e 'has("file")' <<<"$q" > /dev/null; then
      jqget "$q" file a line l text t || return 1
      t=${t#"${t%%[![:space:]]*}"}; t=${t%"${t##*[![:space:]]}"}
      # Only a file's text: the tree entry of that very path, a blob of a plain or an executable file, and the object
      # git resolves the path to (a folder's listing, whose path is a tree, or a link's target is no line of the
      # project). git prints the entry's path in its own form (./docs/a as docs/a), so the objects are compared.
      x=''; IFS= read -rd '' x < <(git --literal-pathspecs -C "$MAIN" ls-tree -z "$2" -- "$a" 2> /dev/null)
      if [[ $x =~ ^100(644|755)\ blob\ ([0-9a-f]+)$'\t' ]] && [ "$(git -C "$MAIN" rev-parse -q --verify "$2:$a" 2> /dev/null)" = "${BASH_REMATCH[2]}" ] \
        && x=$(awk -v n="$l" 'NR == n { print; f = 1 } END { exit !f }' < <(git -C "$MAIN" cat-file blob "${BASH_REMATCH[2]}")); then
        if [[ $x == *"$t"* ]]; then m=match; else m=mismatch; fi
      fi
    else
      jqget "$q" artifact a anchor t || return 1
      x=$(jq -r --arg a "$a" '.[] | select(.artifact == $a) | .sha256' "$d/packet/manifest.json") || return 1
      if [ -n "$x" ] && [ -f "$d/packet/artifacts/$a" ]; then
        if [ "$(p_sha256 < "$d/packet/artifacts/$a")" != "$x" ]; then m=changed
        elif [[ $(<"$d/packet/artifacts/$a") == *"$t"* ]]; then m=match; else m=mismatch; fi
      fi
    fi
    res+=("$(jq -c --arg m "$m" '{f, q, m: $m}' <<<"$q")") || return 1
  done < <(jq -c 'to_entries[] | .key as $f | .value.quotes | to_entries[] | {f: $f, q: .key} + .value' <<<"$3")
  printf '%s\n' "${res[@]}" | jq -cs --slurpfile fs <(printf '%s\n' "$3") '$fs[0] as $fs | reduce .[] as $r ($fs; .[$r.f].quotes[$r.q].match = $r.m)
    | map(. + {quoteMatch: (if (.quotes | length) == 0 then "none" elif all(.quotes[]; .match == "match") then "verified" else "failed" end)})'
}
# <seats folder> <seat> <cli> <model> <effort> <worktree>: the Judge's seat run with stdout streamed through
# prvwatch() (non-blind) into seats/<k>.out while prvseat() keeps its own shell and TERM trap for plan stop.
prvjudgeseat() {
  local s=$1 k=$2 c=$3 m=$4 e=$5 wt=$6 wo='' we='' d='' wr='' ww='' wp='' prvr='' prvw='' rc
  exec {wo}> "$s/$k.out" {we}> "$s/$k.err" || return 1
  if [ -d "$s" ] && d=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-pipe.XXXXXX") && prvpipe "$d/w"; then
    wr=$prvr ww=$prvw
    rmdir "$d"
    prvwatch "$s/$k.live.json" "$k" judge "$c" "$m" "$e" "$wt" <&"$wr" 1>&"$wo" 2>&"$we" \
      {wr}>&- {wo}>&- {we}>&- {ww}>&- & wp=$!
    exec {wr}>&-
    prvseat "$@" 1>&"$ww" 2>&"$we" {wo}>&-; rc=$?
    trap '' TERM
    exec {ww}>&-
    wait "$wp" 2> /dev/null || :
  else
    [ -z "$d" ] || rm -rf "$d"
    prvseat "$@" 1>&"$wo" 2>&"$we"; rc=$?
  fi
  exec {wo}>&- {we}>&-
  return "$rc"
}
# <id> <round> <seats> <findings> <commit> <worktree>: the Judge's seat, if the round has one, run on the findings
# with no seat named, after each reviewer has ended; sets the caller's prvjv to {seats (the Judge's status set),
# verdicts}. A round with no finding skips the Judge, and so does a round stopped before it. It runs in the caller's
# shell, not a subshell, and waits for the Judge's seat there (prvwait()), so a stop (the TERM prvreview() traps) ends
# the Judge's CLI and the caller prices it (bug: a subshell the TERM ended lost the Judge's spend). A Judge that a stop
# ended says so as its reason.
prvjudge() {
  local j k c m e s=$PLANS/$1/reviews/$2/seats why='' y vs='[]' seats=$3 rc
  j=$(jq -c 'first(.[] | select(.role == "judge")) // empty' <<<"$3") || return 1
  if [ -n "$j" ]; then
    jqget "$j" seat k cli c model m effort e || return 1
    if [ -n "${prvstopped:-}" ]; then why="skipped: the round was stopped"
    elif [ "$(jq length <<<"$4")" = 0 ]; then why="skipped: no finding to judge"
    else
      prvjudgeask "$PLANS/$1/reviews/$2/packet" "$4" "$5" > "$s/$k.prompt" || return 1
      prvjudgeseat "$s" "$k" "$c" "$m" "$e" "$6" & rc=$!; prvlive+=("$rc")
      prvwait "$rc"; rc=$?
      why=$(prvwhy "$rc" "$(cat "$s/$k.err" 2> /dev/null)")
      [ -z "$why" ] || [ "$rc" != "$PRVCUT" ] || why="stopped by plan stop"
      if [ -z "$why" ]; then
        y=$(prvanswer "$s/$k.out" verdicts | jq -c --argjson ids "$(jq -c 'map(.id)' <<<"$4")" "$PRVOK"'if verdictsok($ids) then .verdicts else empty end') || return 1
        if [ -n "$y" ]; then vs=$y; else why="its answer does not end with a verdicts object of the form asked"; fi
      fi
    fi
    seats=$(prvstatus "$3" "$k" "$why") || return 1
  fi
  prvjv=$(printf '%s\n%s\n' "$seats" "$vs" | jq -cs '{seats: .[0], verdicts: .[1]}')
}
# The round's end, from the files $jf ({seats, verdicts}, prvjudge()) and $ff (the findings), each read with
# --slurpfile: each finding's verdict and why, and its consensus: raised is the count of reviewer seats whose findings
# the Judge named the same flaw as it (its own seat among them), of the count of reviewer seats, failed ones too. The
# same flaw is each finding a chain of the Judge's `same` links reaches, a link read both ways (bug: with F1 same F2
# and F2 same F3, F1 and F3 counted one seat too few).
PRVEND='$jf[0] as $j | $ff[0] as $f | ($j.seats | map(select(.role == "reviewer"))) as $r | ($r | length) as $of
  | ($j.verdicts | map({key: .finding, value: .}) | from_entries) as $v | ($f | map({key: .id, value: (.seat | tostring)}) | from_entries) as $by
  | (reduce ($j.verdicts[] | .finding as $a | (.same // [])[] | [$a, .], [., $a]) as $e ({}; .[$e[0]] += [$e[1]])) as $nb
  | def grown: [.[], ($nb[.[]] // [])[]] | unique;
  ($r | map(select(.status == "ok")) | length) as $ok
  | . + {state: (if $ok == 0 then "failed" else "done" end), pid: null, pstart: null, seats: $j.seats,
    consensus: {of: $of, ok: $ok, failed: ($r | map(select(.status == "failed")) | length)},
    findings: ($f | map(.id as $i | ($v[$i] // {}) as $x | ([$i] | until(. as $g | grown == $g; grown)) as $g
      | . + {verdict: ($x.verdict // null), judgeWhy: ($x.why // null), consensus: {raised: ([$g[] | $by[.]] | unique | length), of: $of}, disposition: null, decided: 0}))}'
# A round's end by plan stop (prvreview(), prvhalt()): stopped, and each seat that had not ended skipped.
PRVSTOP='. + {state: "stopped", pid: null, pstart: null, reason: "stopped by plan stop",
  seats: (.seats | map(if .status == "running" then . + {status: "skipped", reason: "the round was stopped"} else . end))}'
# The exit of a seat that plan stop ended as its CLI ran (prvseat()): a TERM's, as the stop sends one.
PRVCUT=143
# <id> [--rev <planRev>] <seat option...>: one review round, run to its end by this command: its packet frozen (prvfreeze()), its
# reviewers run in one read-only worktree of the packet's commit, each blind to the others (those on other CLIs at
# once, then each Codex one alone), then the Judge
# (prvjudge()); a seat whose CLI fails or whose answer is not of the form asked is failed. Prints the round's sum.
# A TERM (plan stop, prvhalt()) stops the round: no seat starts after it, the seats that run are ended (prvterm()), the
# seats that ran are priced once each, as only this command holds their outputs, and the round is saved stopped
# (PRVSTOP), each seat that the stop kept from starting skipped; the command then ends with 143, as
# a TERM it did not trap would end it. A seat that the stop ended (PRVCUT) says it was stopped; one that had ended by
# itself keeps its own reason (bug: a seat that had timed out before the stop was saved as stopped by it).
# A step that fails once the worktree is made (prvseated()) drops the worktree and marks the round failed.
prvreview() {
  local id=$1 rev='' seats n d s wt sha x y k l why ss=() cx=() prvo=() prve=() prvrc=() fs='[]' prvstopped='' prvjv='' prvlive=() rc=0
  shift
  if [ "${1-}" = --rev ]; then
    [[ $# -ge 2 && $2 =~ ^(0|[1-9][0-9]{0,8})$ ]] || { plandie "plan review --rev takes a planRev, not ${2:-nothing}; nothing started"; return; }
    rev=$2; shift 2
  fi
  seats=$(prvseats "$@") || return
  trap prvterm TERM
  n=$(planlocked "$id" planat "$id" "$rev" prvfreeze "$id" "$seats") || return
  d=$PLANS/$id/reviews/$n; s=$d/seats; wt=$CARDS/plans/$id.review$n
  sha=$(jq -r .key.commitSha "$d/round.json") || return 1
  if ! x=$(mkdir -p "$CARDS/plans" 2>&1 && git -C "$MAIN" worktree add -q --detach "$wt" "$sha" 2>&1 < /dev/null \
    && { ! jq -e 'any(.[]; .cli == "antigravity")' <<<"$seats" > /dev/null || agyready "$wt" readonly; } && chmod -R a-w "$wt" 2>&1); then
    planwtdrop "$wt"
    x="the read-only worktree could not be made: ${x:0:400}"
    planlocked "$id" prvsave "$id" "$n" '. + {state: "failed", pid: null, pstart: null, reason: $w}' --arg w "$x"
    plandie "plan $id: review round $n: $x" 1; return
  elif ! x=$(planshotcopy "$d/packet/plan.json" "$wt"); then
    planwtdrop "$wt"
    planlocked "$id" prvsave "$id" "$n" '. + {state: "failed", pid: null, pstart: null, reason: $w}' --arg w "$x"
    plandie "plan $id: review round $n: $x" 1; return
  fi
  prvseated || rc=$?
  [ "$rc" != 0 ] || return 0
  rm -f "$s"/*.live.json "$s"/*.live.json.*
  planwtdrop "$wt"
  planlocked "$id" prvsave "$id" "$n" 'if .state == "running" then . + {state: "failed", pid: null, pstart: null, reason: $w} else . end' \
    --arg w "the review command failed (exit $rc) before the round's end" || return 1
  return "$rc"
}
# The round of prvreview() once its worktree is made, in prvreview()'s locals: each reviewer's prompt, the reviewers
# and the Judge run and priced, and the round saved done or failed (PRVEND) or stopped (PRVSTOP, exit 143).
prvseated() {
  mapfile -t ss < <(jq -c '.[] | select(.role == "reviewer")' <<<"$seats")
  for x in "${ss[@]}"; do
    jqget "$x" seat k lens l || return 1
    prvask "$d/packet" "$k" "$l" "$sha" > "$s/$k.prompt" || return 1
  done
  # The reviewers on other CLIs at once, then each Codex reviewer alone: a Codex seat's session file, which another
  # seat running then could read, is priced and removed before the next seat starts (prvgroup()).
  mapfile -t cx < <(printf '%s\n' "${ss[@]}" | jq -c 'select(.cli != "codex")')
  [ "${#cx[@]}" = 0 ] || [ -n "$prvstopped" ] || prvgroup "$id" "$n" "$wt" "${cx[@]}" || return 1
  for x in "${ss[@]}"; do [ -n "$prvstopped" ] || [ "$(jq -r .cli <<<"$x")" != codex ] || prvgroup "$id" "$n" "$wt" "$x" || return 1; done
  for x in "${ss[@]}"; do
    k=$(jq .seat <<<"$x") || return 1
    [ -n "${prvrc[k]+set}" ] || continue # a seat a stop kept from starting stays running, then skipped (PRVSTOP)
    why=$(prvwhy "${prvrc[k]}" "${prve[k]}")
    [ -z "$why" ] || [ -z "$prvstopped" ] || [ "${prvrc[k]}" != "$PRVCUT" ] || why="stopped by plan stop"
    if [ -z "$why" ]; then
      y=$(prvanswer <(printf '%s\n' "${prvo[k]}") findings | jq -c --argjson sev "$PRVSEV" --argjson k "$k" "$PRVOK"'if findingsok($sev)
        then .findings | map({seat: $k, severity, title, detail: (.detail // ""), quotes: (.quotes // [])}) else empty end') || return 1
      if [ -n "$y" ]; then fs=$(printf '%s\n%s\n' "$fs" "$y" | jq -cs 'add') || return 1
      else why="its answer does not end with a findings object of the form asked"; fi
    fi
    seats=$(prvstatus "$seats" "$k" "$why") || return 1
  done
  fs=$(jq -c 'to_entries | map({id: "F\(.key + 1)"} + .value)' <<<"$fs") && fs=$(prvquotes "$d" "$sha" "$fs") || return 1
  prvjudge "$id" "$n" "$seats" "$fs" "$sha" "$wt" && x=$prvjv || return 1
  planwtdrop "$wt"
  # Each seat has ended: the reviewers' work is written to the seats folder only now, then the Judge's spend (the
  # reviewers' is in the ledger already).
  for y in "${ss[@]}"; do
    k=$(jq .seat <<<"$y") || return 1
    [ -n "${prvrc[k]+set}" ] || continue # a seat a stop kept from starting has no work (bug: its unset output ended the review)
    printf '%s' "${prvo[k]}${prvo[k]:+$'\n'}" > "$s/$k.out" && printf '%s' "${prve[k]}${prve[k]:+$'\n'}" > "$s/$k.err" || return 1
  done
  while IFS= read -r y; do
    k=$(jq .seat <<<"$y") && { [ ! -f "$s/$k.out" ] || prvspend "$id" "$n" "$y"; } || return 1
  done < <(jq -c '.[] | select(.role == "judge")' <<<"$seats")
  rm -f "$s"/*.live.json "$s"/*.live.json.*
  if [ -n "$prvstopped" ]; then
    planlocked "$id" prvsave "$id" "$n" '.seats = $jf[0].seats | '"$PRVSTOP" --slurpfile jf <(printf '%s\n' "$x") || return 1
    echo "conveyor: plan $id: review round $n stopped"; return 143
  fi
  planlocked "$id" prvsave "$id" "$n" "$PRVEND" --slurpfile jf <(printf '%s\n' "$x") --slurpfile ff <(printf '%s\n' "$fs") || return 1
  jq -r --arg id "$id" '"conveyor: plan \($id): review round \(.round): \(.consensus.ok) of \(.consensus.of) reviewer seats answered and \(.consensus.failed) failed"
    + ((first(.seats[] | select(.role == "judge")) | ", the Judge \(.status)") // "")
    + "; \(.findings | length) findings, \([.findings[] | select(.severity == "P0")] | length) of them P0" + (if .stale then "; stale: \(.staleWhy)" else "" end)' "$d/round.json"
}
# <id>: the number of its latest round when that round runs (its round.json says running), else nothing.
prvrunning() {
  local n
  n=$(prvlast "$1")
  [ "$n" -gt 0 ] || return 0
  jq -e '.state == "running"' "$PLANS/$1/reviews/$n/round.json" > /dev/null 2>&1 && echo "$n"
  return 0
}
# <id> <round>: the running round stopped: its review command alone is told (TERM, with no lock held, as the command
# takes the plan's lock to save the round stopped), and it ends its seats, prices those that ran and saves the round
# (prvreview()); this prices none, so each seat's spend is in the ledger once. No other process of the review is
# signalled here (bug: a TERM to each ended the one that wrote a seat's ledger row). This waits for the command to
# end; one still running 120 seconds on is ended with each process under it (taend()). A round still running after
# that (its command was gone, or killed before its save) is saved stopped here, and its worktree removed. Prints the
# state the round ended in.
prvhalt() {
  local id=$1 n=$2 f=$PLANS/$1/reviews/$2/round.json pid ps state i
  jqget "$(<"$f")" pid pid pstart ps || return 1
  if p_alive "$pid" "$ps"; then
    kill -TERM "$pid" 2> /dev/null
    for ((i = 0; i < 1200; i++)); do p_alive "$pid" "$ps" || break; sleep 0.1; done
    ! p_alive "$pid" "$ps" || taend "$pid"
  fi
  planwtdrop "$CARDS/plans/$id.review$n"
  rm -f "$PLANS/$id/reviews/$n/seats"/*.live.json "$PLANS/$id/reviews/$n/seats"/*.live.json.*
  planlocked "$id" prvsave "$id" "$n" 'if .state == "running" then '"$PRVSTOP"' else . end' || return 1
  state=$(jq -r .state "$f") || return 1
  if [ "$state" = stopped ]; then echo "conveyor: plan $id: review round $n stopped"
  else echo "conveyor: plan $id: review round $n ended $state before the stop reached it; nothing stopped"; fi
}
# <id> <findings> accept|defer|decline|open [<reason file | ->] [--round <n> [--decided <counts>]]: the owner's
# disposition of one finding or up to 200 comma-separated findings of the latest round (prvset()); open takes one back.
# A decline needs a reason with some text. With --round, only when n is the latest round: the same id in another round
# is another finding. With --decided, one count per finding in the same order, comma-separated, only while each count
# is still that finding's count of dispositions written (decided): none was written since the caller read it.
prvdecide() {
  local why='' n='' k='' f
  local -a fs=() ks=()
  local -A seen=()
  if [ $# -ge 7 ] && [ "${*:$#-1:1}" = --decided ]; then k=${!#}; set -- "${@:1:$#-2}"; fi
  if [ $# -ge 5 ] && [ "${*:$#-1:1}" = --round ]; then n=${!#}; set -- "${@:1:$#-2}"; fi
  [ $# -ge 3 ] && [ $# -le 4 ] || { plandie "plan decide takes <id> <findings> <how> [<reason file>] [--round <n> [--decided <counts>]], not: $*; nothing changed"; return; }
  [[ $2 =~ ^[^[:space:],]+(,[^[:space:],]+)*$ ]] || { plandie "findings must be one id or comma-separated ids with no spaces, not \"$2\"; nothing changed"; return; }
  IFS=, read -r -a fs <<<"$2"
  [ ${#fs[@]} -le 200 ] || { plandie "plan decide takes at most 200 findings at once, not ${#fs[@]}; nothing changed"; return; }
  for f in "${fs[@]}"; do
    [ -z "${seen[$f]+set}" ] || { plandie "finding $f is named more than once; nothing changed"; return; }
    seen[$f]=1
  done
  [ -z "$n" ] || [[ $n =~ ^[1-9][0-9]{0,5}$ ]] || { plandie "--round is a review round's number, not $n; nothing changed"; return; }
  if [ -n "$k" ]; then
    [[ $k =~ ^(0|[1-9][0-9]{0,5})(,(0|[1-9][0-9]{0,5}))*$ ]] || { plandie "--decided is a finding's count of dispositions written (or comma-separated counts), not $k; nothing changed"; return; }
    IFS=, read -r -a ks <<<"$k"
    [ ${#ks[@]} -eq ${#fs[@]} ] || { plandie "--decided needs ${#fs[@]} count(s) for ${#fs[@]} finding(s), not ${#ks[@]}; nothing changed"; return; }
  fi
  [[ $3 == accept || $3 == defer || $3 == decline || $3 == open ]] || { plandie "a finding is decided accept, defer, decline or open, not $3; nothing changed"; return; }
  if [ $# = 4 ]; then why=$(prvread "$4" "the reason file") || return
  elif [ "$3" = decline ]; then plandie "a decline needs a reason file with some text; nothing changed"; return; fi
  planlocked "$1" prvset "$1" "$2" "$3" "$why" "$n" "$k"
}
# <id> <findings> <how> <reason, or ""> [<round, or ""> [<counts, or "">]]: the disposition set on each finding of the
# latest round, done and not stale by a change (open sets it back to null), in one save of round.json, with each
# decided count one up. A round named that is not the latest, a missing finding, or a decided count that is not the
# finding's count now refuses the whole call and names the finding. The findings' earlier lines of
# reviews/exceptions.jsonl go, and a decline adds its own, so the file holds the declines in force. An accept marks
# the round stale with staleBy: "accept" (keeping the existing staleWhy if it still names an accepted finding); open,
# decline or defer updates staleWhy to a remaining accepted finding or clears stale when none remain on an accept-stale
# round. The caller holds the plan's lock.
prvset() {
  local id=$1 n d r x=$PLANS/$1/reviews/exceptions.jsonl k=${6:-} fjson kjson='' bad
  local -a fs=() ks=()
  n=$(prvlast "$id")
  [ "$n" -gt 0 ] || { plandie "plan $id has no review; nothing changed"; return; }
  [ -z "${5:-}" ] || [ "$5" = "$n" ] || { plandie "review round $5 of plan $id is not its latest (round $n): read the review again; nothing changed"; return; }
  d=$PLANS/$id/reviews/$n; r=$(<"$d/round.json") || return 1
  jq -e "$PRVDONE" <<<"$r" > /dev/null || { plandie "review round $n of plan $id has not ended well; nothing changed"; return; }
  jq -e "$PRVSTALEACCEPT"'(.stale | not) or stalebyaccept' <<<"$r" > /dev/null \
    || { plandie "review round $n of plan $id is stale ($(jq -r .staleWhy <<<"$r")): review the plan again; nothing changed"; return; }
  IFS=, read -r -a fs <<<"$2"
  fjson=$(jq -cn '$ARGS.positional' --args "${fs[@]}") || return 1
  bad=$(jq -r --argjson fs "$fjson" '(.findings | map(.id)) as $ids | ($fs | map(select(. as $f | ($ids | index($f)) == null)) | first) // empty' <<<"$r") || return 1
  [ -z "$bad" ] || { plandie "review round $n of plan $id has no finding $bad; nothing changed"; return; }
  if [ -n "$k" ]; then
    IFS=, read -r -a ks <<<"$k"
    kjson=$(jq -cn '$ARGS.positional | map(tonumber)' --args "${ks[@]}") || return 1
    bad=$(jq -r --argjson fs "$fjson" --argjson ks "$kjson" '(.findings | map({key: .id, value: (.decided // 0)}) | from_entries) as $dec
      | [range($fs | length) | select($dec[$fs[.]] != $ks[.]) | $fs[.]] | first // empty' <<<"$r") || return 1
    [ -z "$bad" ] || { plandie "finding $bad of review round $n of plan $id was decided again after you read it: read the review again; nothing changed"; return; }
  fi
  prvsave "$id" "$n" "$PRVSTALEACCEPT"'($fs | map({key: ., value: true}) | from_entries) as $want
    | .findings |= map(if (.id | type == "string") and $want[.id] then
        .decided = (.decided // 0) + 1
        | .disposition = (if $h == "open" then null else {state: $h, reason: (if $w == "" then null else $w end), time: $now} end)
      else . end)
    | ([.findings[] | select(.disposition.state? == "accept" and (.id | type == "string")) | .id]) as $acc
    | if $h == "accept" or stalebyaccept then
        if ($acc | length) == 0 then
          . + {stale: false, staleBy: null, staleWhy: null}
        elif stalebyaccept and (.staleWhy as $w | any($acc[]; $w == acceptwhy(.))) then
          if $h == "accept" then . + {staleBy: "accept"} else . end
        else
          . + {stale: true, staleBy: "accept", staleWhy: acceptwhy(if $h == "accept" then $fs[0] else $acc[0] end)}
        end
      else . end' \
    --argjson fs "$fjson" --arg h "$3" --arg w "$4" || return 1
  if [ -f "$x" ]; then
    local tmp=$x.$BASHPID
    jq -c --argjson n "$n" --argjson fs "$fjson" 'select(.round != $n or (.finding as $f | ($fs | index($f)) == null))' "$x" > "$tmp" \
      && mv -f "$tmp" "$x" || { rm -f "$tmp"; return 1; }
  fi
  [ "$3" != decline ] || jq -c --argjson n "$n" --argjson fs "$fjson" --arg w "$4" --arg now "$(clock)" \
    '($fs | map({key: ., value: true}) | from_entries) as $want | .findings[] | select((.id | type == "string") and $want[.id])
      | {round: $n, finding: .id, severity, title, reason: $w, time: $now}' "$d/round.json" >> "$x" || return 1
  echo "conveyor: plan $id: finding $2 of review round $n: $3"
}
# Older rounds may lack consensus or say done when no reviewer answered.
PRVDONE='.state == "done" and (.consensus == null or (.consensus.ok | type == "number" and . >= 1))'
# <id>: only a completed review replaces the previous verdict, even after a stop or failure.
prvcompleted() {
  jq -nc 'reduce (inputs | select('"$PRVDONE"')) as $r ({round:0, findings:[]};
      if $r.round > .round then $r else . end)' "$PLANS/$1"/reviews/*/round.json
}
prvblockers() {
  jq -c '.round as $n | [.findings[] | select(.severity == "P0" and .disposition == null)
      | {round: $n, id, title}]'
}
# <id>: review is optional. An open P0 in the last completed round stops filing.
prvgate() {
  local id=$1 n open why round
  [ "$(prvlast "$id")" -gt 0 ] || return 0
  round=$(prvcompleted "$id") && n=$(jq -r .round <<<"$round") || return 1
  [ "$n" -gt 0 ] || return 0
  open=$(prvblockers <<<"$round") || return 1
  why=$(jq -r '.[0] | select(.) | "the P0 finding \(.id) of review round \(.round) is open: \(.title)"' <<<"$open") || return 1
  [ -z "$why" ] || { plandie "plan $id may not be filed: $why. Complete a new review (plan review) or record a decision on a current finding (plan decide)."; return; }
  echo "conveyor: plan $id may be filed: review round $n"
  jq -r '.findings[] | select(.disposition.state == "decline") | "conveyor: exception: \(.id) (\(.severity)) declined: \(.disposition.reason)"' <<<"$round"
}
