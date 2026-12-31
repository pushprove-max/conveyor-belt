# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# Repeat issues (README.md, Repeat issues): a block reason that recurs on REPEAT_CARDS different cards within
# REPEAT_DAYS days gets one held issue that names each card, so its cause is fixed once, not once a card. block()
# (lib/push.sh) calls repeatfile() in the background once the blocked line is written. The count is read from the card
# records, the retried lines and the ended list (the blocked lines of the window), by the reason's signature
# (repeatsig()); the record keeps only the issues filed and the notes written: {filed: [{sig, issue}], noted: [{sig,
# time}]}. A signature with an open issue (a reopened older one among them) adds nothing; once all its issues are
# closed, only the blocks after the newest closing count, and the new issue names that closed one. The issue is filed
# only in the plugin's own repository (repeatown()): in a host project, whose repository holds no engine code, the
# report is a plugin-problem note in the Foreman's plugin-bugs.md (repeatnote()), which the Board files to the
# plugin's repository on the owner's yes or dismisses. A note still there adds nothing, as an open issue; once it is
# gone, only the blocks after its time count. An issue is filed with the built label until it is held. At REPEAT_OPEN open repeat issues and notes nothing is filed: the next block that reaches the count
# files once one of them is closed. A block for the owner's yes (yesforms(), lib/records.sh) waits for a yes; it is no
# failure, and is not counted; nor is a block of a session that changed nothing and said why (NOCHANGE, lib/records.sh),
# a main-red fix card's whose cases still fail (NCRED) among them: its cause is the one its reply names, one a card;
# nor is a block of a session that changed nothing and asks the owner or waits for the owner's decision (ASKSOWNER,
# NEEDSOWNER, lib/records.sh): it did what the rules ask, and each card has its own question;
# nor is the block of a card the owner shut while it ran (OWNSHUT, lib/issues.sh: shutopen(), lib/stuck.sh), the owner's own act;
# nor is the block of a card stopped at a dollar limit (USDSTOPAT, usdstop(), lib/records.sh): a configured budget limit, not a fault of the engine;
# nor is the block of a card whose process was gone (GONE, lib/run.sh, which alone writes that reason, so it is set
# wherever that block is written; gonestop()): a stop of the machine or its service, not a fault of the engine (bug #2644);
# nor is the block of a card stopped at a configured dollar limit (USDSTOPAT, lib/records.sh): a budget limit set by the
# owner, not a fault of the engine. One writer at a time: a lock of its own, held through the filing, so two cards that
# make the third block at once file one issue.
. "${BASH_SOURCE[0]%/*}/ghremote.sh" || return 1 # ghparse(), which repeatown() reads both URLs with
[ -n "${DROPNOTES:-}" ] || . "${BASH_SOURCE[0]%/*}/dwunmet.sh" || return 1 # DROPNOTES
REPEAT_DAYS=30 REPEAT_CARDS=3 REPEAT_OPEN=3
# 0 when <the first line of a blocked reason> is the block of a card whose process was gone (GONE, revive(),
# lib/run.sh): that reason alone, or with block()'s note (lib/push.sh) that its comment was not posted on the issue, a
# note of GitHub or the privacy check, no fault of the card. Any other text after GONE (a change that could not be
# kept, evidence not moved) is a fault of its own, and counts. Bug (#2644): the note made a stop's block count.
gonestop() { # <the first line of a blocked reason>
  [ -n "${GONE:-}" ] || return 1
  local w
  for w in this "the review's findings"; do
    [[ $1 == "$GONE" || $1 == "$GONE [$w not posted on the issue: "* || $1 == "$GONE [$w could not be posted on the issue]" ]] && return 0
  done
  return 1
}
# jq: the signature of a reason: its first line, with card ids, words that hold a /, commit ids (7 to 40 hex
# characters, one a digit at least: a word of the letters a to f alone is a word), #<n> and other digit runs each
# made N, spaces collapsed, cut to 60 characters. Keep a session's last CLI error whole after that prefix.
# A Done-when block (dwchecked(), lib/donewhen.sh) starts with a fixed
# 60-character opening, so its signature uses the kind of the first failure after it, under "Done-when: ", without any
# trailing note block() (lib/push.sh) adds when the patch, comment or evidence fails.
REPEATSIG='def norm: gsub("\\bc[0-9]{8}T[0-9]{6}(-[A-Za-z0-9_]+)*"; "N") | gsub("[^[:space:]]*/[^[:space:]]*"; "N")
  | gsub("\\b(?=[a-f]*[0-9])[0-9a-f]{7,40}\\b"; "N") | gsub("#[0-9]+"; "N") | gsub("[0-9]+"; "N")
  | gsub("[[:space:]]+"; " ") | ltrimstr(" ") | rtrimstr(" ");
  '"$DROPNOTES"'
  def sessionfailed: test("session failed \\(exit [0-9]+[^)]*\\): ");
  def sig: (split("\n")[0] // "")
  | if startswith("the Done-when check failed again after its one fix session: ") then
      ("Done-when: " + ((.[60:] | dropnotes | split("; ")[0] // "")
        | if test("^D[0-9]+: no `D[0-9]+ met:` or `D[0-9]+ not met:` line in the `## Done when` section that ends the reply$") then "no met or not met line"
          elif test("^D[0-9]+ was reported not met: ") then "not met: " + (sub("^D[0-9]+ was reported not met: "; "") | gsub("\\[(?:likely|uncertain)\\]"; ""; "i") | norm)
          elif test("^.+? added in .+ is not named in the reply$") then "\(capture("^(?<k>.+?) added in .+ is not named in the reply$").k) is not named in the reply"
          else norm end)) | .[0:60] | rtrimstr(" ")
    elif sessionfailed then
      dropnotes | capture("^(?<prefix>.*?session failed \\(exit [0-9]+[^)]*\\): )(?<error>.*)$")
      | (.prefix | norm) + " " + .error
    else norm | .[0:60] end;'
repeatsig() { jq -nr --arg r "${1%%$'\n'*}" "$REPEATSIG"' $r | sig'; } # <reason>
repeatsput() { printf '%s\n' "$2" > "$1.new" && mv -f "$1.new" "$1" || { rm -f "$1.new"; return 1; }; } # <file> <the record>
# Read the closing times and the open count in one request. Missing answers stay unknown.
repeatstates() { # <record>
  local q a
  q=$(jq -r '[.filed[].issue] | unique | map(" i\(.): issue(number: \(.)) { state closedAt }") | join("")' <<<"$1") || return 1
  [ -n "$q" ] || { echo '{}'; return 0; }
  a=$(issuesask "$q" 20) || echo "conveyor: GitHub could not read all repeat issues. Unread issues count as open." >&2
  jq -c '.data.repository // {}' <<<"${a:-null}"
}
# The project is the plugin's own repository: main's origin and the plugin's (manifestrepo(), lib/install.sh), each read
# as <host>\t<owner>/<name> by ghparse() (lib/ghremote.sh), are one, with no regard to case. Fails when they differ or
# either cannot be read.
repeatown() {
  local p o
  p=$(manifestrepo 2>/dev/null) && o=$(git -C "$MAIN" remote get-url origin 2>/dev/null) || return 1
  ghparse "$p" '' p && ghparse "$o" '' o && [ "${p,,}" = "${o,,}" ]
}
# The signature's note is in <plugin-bugs.md>: a line "- ... · Repeated block: <sig> (<n> cards in ...", as repeatnote() writes it.
# REPEATNOTEAT is then the first such line's first word after "- ": the time its project wrote it.
repeatnoted() { # <plugin-bugs.md> <sig>
  local l
  while IFS= read -r l; do
    [[ $l == "- "* && ${l#*" · Repeated block: $2 ("} =~ ^[0-9]+\ cards\ in\  ]] && { l=${l#- }; REPEATNOTEAT=${l%% *}; return 0; }
  done < <(grep -F -- " · Repeated block: $2 (" "$1" 2>/dev/null)
  return 1
}
# The signatures of the repeated-block notes in <plugin-bugs.md>, each once: every project of a Foreman group writes
# its notes in that one file.
repeatnotesigs() { # <plugin-bugs.md>
  { grep -F -- ' · Repeated block: ' "$1" 2>/dev/null || :; } \
    | jq -Rr 'select(startswith("- ")) | capture(" · Repeated block: (?<s>.+?) \\([0-9]+ cards in [0-9]+ days\\): ").s' | sort -u
}
# Keeps a note of <sig> in <notes file> on <record file> with <note time> (else <now> when that time is not a date),
# so once the note is gone only blocks after it count.
repeatnotekeep() { # <record file> <record> <sig> <note time> <now> <notes file>
  local at
  at=$(jq -nr --arg w "$4" --arg t "$5" 'if [$w | fromdate?] == [] then $t else $w end') || at=$5
  repeatsput "$1" "$(jq -c --arg s "$3" --arg t "$at" '.noted += [{sig: $s, time: $t}]' <<<"$2")" \
    || { echo "conveyor: repeated block \"$3\": its note is in $6, but the repeat record could not be written" >&2; return 1; }
}
# A host project's report: one plugin-problem note appended to the Foreman's plugin-bugs.md (foremandir(),
# lib/control.sh), in foreman/stop.sh's line form, under the lock noprice() takes there (noprice.lock), so no note the
# Board's File or Dismiss rewrites meanwhile is lost; then {sig, time} on the record's noted list. Nothing is filed in
# the project's repository, the note written or not. The projects of a Foreman group share that file, and each has a
# repeat record of its own, so under the lock the file itself is read again: a note of the signature there already (another
# project's) adds none, and the open issues with the notes of other signatures there make the REPEAT_OPEN cap. The
# note names no path of this machine: its reason has $HOME as ~, and its evidence is the state folder's repeats.json
# by name, as the Board files the note's text unchanged and refuses a home path.
repeatnote() { # <record file> <record> <sig> <cards> <now> <open repeat issues>
  local notes l r out
  r=$(jq -r '.[-1].reason | split("\n")[0] | .[0:300]' <<<"$4") || return 1
  [ -z "${HOME:-}" ] || [ "$HOME" = / ] || r=${r//"$HOME/"/\~/}
  l=$(jq -r --arg s "$3" --arg t "$5" --arg r "$r" --argjson d "$REPEAT_DAYS" \
    '"- \($t) · card \(.[-1].card) · Repeated block: \($s) (\(length) cards in \($d) days): \($r) · evidence: repeats.json in the state folder"' <<<"$4") || return 1
  if ! notes=$(foremandir 2>/dev/null)/plugin-bugs.md; then out="the Foreman's folder could not be found"
  else
    # Says "there <its time>" (the note is kept on the record, below), or the count of open issues and notes when that
    # is the cap, or writes the note and says nothing.
    out=$( { mkdir -p "${notes%/*}" && { flock -w 30 9 || exit 1
        ! repeatnoted "$notes" "$3" || { echo "there $REPEATNOTEAT"; exit 0; }
        n=$(( $6 + $(repeatnotesigs "$notes" | grep -cvxF -- "$3") ))
        [ "$n" -lt "$REPEAT_OPEN" ] || { echo "$n"; exit 0; }
        { [ -s "$notes" ] || printf '%s\n\n' "$PLUGINNOTESHEAD"; printf '%s\n' "$l"; } >> "$notes"; } 9>>"${notes%/*}/noprice.lock"; } 2>/dev/null) \
      || out="$notes could not be written"
  fi
  # A note of the signature there already (another project's) is kept on the record with the time its project wrote it
  # (now when that time is not a date), so once it is gone only the blocks after it count. Bugs: nothing was kept, and
  # the blocks before it counted again; the time this project saw it was kept, and blocks after the note did not count.
  case $out in
    '') ;;
    'there '*) repeatnotekeep "$1" "$2" "$3" "${out#there }" "$5" "$notes"; return ;;
    *[!0-9]*) echo "conveyor: repeated block \"$3\": no plugin-problem note could be written ($out); nothing filed" >&2; return 1 ;;
    *) echo "conveyor: repeated block \"$3\": $out repeat issues are open, the most at once; nothing filed until one is closed" >&2; return 0 ;;
  esac
  repeatnotekeep "$1" "$2" "$3" "$5" "$5" "$notes"
}
repeatfile() { # <card> <issue> <the reason of its blocked line>
  local f=${STATE%/*}/repeats.json lock rc=0
  local YES LINTYES; yesforms '*'
  # shellcheck disable=SC2053 # the yes forms as glob patterns: '*' stands for any owner, so an older line's owner counts too
  local l=${3%%$'\n'*} k; k=$(nckept "$1")$NCREPLY
  [[ -n $l && $3 != $YES* && $3 != $LINTYES* && $l != "$NOCHANGE$k"* && $l != "$NOCHANGE$NCRED"*"$k"* && $l != "${OWNSHUT:?}"* \
    && ${l#*: } != "$ASKSOWNER"* && ${l#*: } != "$NEEDSOWNER"* && $l != "${USDSTOPAT:?}"* && ${l#*: } != "${USDSTOPAT:?}"* ]] && ! gonestop "$l" || return 0
  { exec {lock}>>"$f.lock"; } 2>/dev/null && flock "$lock" || { echo "conveyor: card $1: the repeat record could not be locked; its block reason is not counted" >&2; return 1; }
  repeatcount "$f" "$1" "$3" || rc=1
  exec {lock}>&-; return $rc
}
# Under repeatfile()'s lock: the count of the reason's signature and the filing when it reaches REPEAT_CARDS.
repeatcount() { # <record file> <card> <reason>
  local f=$1 rec sig n='' s at='' old='' now lines tried ended arch archok='' cards open=0 m title body out c u usd labels notes=''
  if [ -e "$f" ]; then
    # Only the shape written below is read (a record with no noted list, as written before notes, has none): another
    # one is said and nothing is filed, as filing on it could file one issue twice.
    rec=$(jq -ce 'select(type == "object" and (.filed | type == "array") and all(.filed[]; type == "object" and (.sig | type == "string") and (.issue | type == "number"))
        and ((has("noted") | not) or (.noted | type == "array" and all(.[]; type == "object" and (.sig | type == "string") and ([.time | strings | fromdate?] | length == 1)))))
      | .noted //= []' "$f" 2>/dev/null) \
      || { echo "conveyor: card $2: the repeat record $f is not {filed: [{sig, issue}], noted: [{sig, time}]}; nothing filed" >&2; return 1; }
  else rec='{"filed":[],"noted":[]}'; fi
  sig=$(repeatsig "$3") && [ -n "$sig" ] || return 0
  # The notes of a host project are read in the Foreman's plugin-bugs.md, when the record holds one.
  [ "$(jq '.noted | length' <<<"$rec")" = 0 ] || notes=$(foremandir 2>/dev/null)/plugin-bugs.md \
    || { echo "conveyor: repeated block \"$sig\": the Foreman's folder could not be found to read its notes; nothing filed" >&2; return 1; }
  # Each issue filed for the signature, not only the last: one closed and then reopened is open again. Any open one
  # adds nothing; else the count starts at the newest closing, and that issue is the one the new issue names.
  local states=''
  while IFS= read -r n; do
    [ -n "$states" ] || states=$(repeatstates "$rec") || return 1
    s=$(jq -r --arg k "i$n" '.[$k] | "\(.state)\t\(.closedAt // "")"' <<<"$states") || return 1
    case ${s%%$'\t'*} in
      OPEN) return 0 ;;
      CLOSED) [ -n "$old" ] && [[ ! ${s#*$'\t'} > $at ]] || { at=${s#*$'\t'} old=$n; } ;;
      *) echo "conveyor: repeated block \"$sig\": the state of #$n could not be read; nothing filed" >&2; return 0 ;;
    esac
  done < <(jq -r --arg s "$sig" '[.filed[] | select(.sig == $s) | .issue] | unique | .[]' <<<"$rec")
  # Its newest note: one still in plugin-bugs.md adds nothing; else the count starts at its time when that is after
  # the newest closing (no closed issue to name then).
  s=$(jq -r --arg s "$sig" '[.noted[] | select(.sig == $s) | .time] | max // empty' <<<"$rec")
  if [ -n "$s" ]; then repeatnoted "$notes" "$sig" && return 0; [[ ! $s > $at ]] || { at=$s old=''; }; fi
  now=$(clock)
  # The blocked lines of the live records, the retried lines and the ended list (archive/ended.jsonl: the end lines of
  # each card the archive run moved out, its blocked line among them, which a card shut two days before still has).
  lines=$(stdb ask lines cards 2>/dev/null) && tried=$(stdb ask lines retried 2>/dev/null) && ended=$(endedrecs 2>/dev/null) \
    || { echo "conveyor: repeated block \"$sig\": the card records could not be read; nothing filed" >&2; return 1; }
  # Each card's newest blocked line of the signature, within REPEAT_DAYS days and after the closing of its last issue,
  # oldest first; a no-change block with the session's reply (as repeatfile() leaves out) is not one of them.
  cards=$(jq -cs --arg s "$sig" --arg now "$now" --arg at "$at" --argjson d "$REPEAT_DAYS" --arg repo "${REPO:-}" \
    --arg nc "$NOCHANGE" --arg red "$NOCHANGE$NCRED" --arg k "$(nckept '@CARD@')$NCREPLY" "$REPEATSIG"'
    ($now | fromdate) as $t | (($at | fromdate?) // 0) as $a
    | [.[] | objects | select(.step == "blocked" and (.reason | type) == "string" and (.repo // $repo) == $repo)
        | ((.time | fromdate?) // 0) as $e | (.card | tostring) as $c | ($k | split("@CARD@") | join($c)) as $kc
        | select($e > $t - $d * 86400 and $e > $a and (.reason | sig) == $s
            and ((.reason | split("\n")[0]) as $l | ($l | startswith($nc + $kc)) or ($l | startswith($red) and contains($kc)) | not))]
    | group_by(.card) | map(max_by(.time)) | sort_by(.time)' <<<"$ended"$'\n'"$lines"$'\n'"$tried") || return 1
  [ "$(jq length <<<"$cards")" -ge "$REPEAT_CARDS" ] || return 0
  # The open repeat issues: each issue filed for another signature, a reopened older one among them. One whose state is
  # unread may be open, and counts. So does each note of another signature in the Foreman's plugin-bugs.md, which every
  # project of its group writes (repeatnote() counts them so in a host project); a note of this signature already there
  # stops filing in the plugin's own repository too and keeps its time on the record, as repeatnote() does. Bugs: the
  # plugin's own project counted only the notes on its own record, and never checked plugin-bugs.md for a note of the
  # same signature, so with three notes of a host project (one matching) it filed a duplicate fourth report.
  [ -n "$states" ] || states=$(repeatstates "$rec") || return 1
  open=$(jq --arg s "$sig" --argjson states "$states" '[.filed[] | select(.sig != $s) | .issue]
    | unique | map(select($states["i\(.)"].state != "CLOSED")) | length' <<<"$rec") || return 1
  repeatown || { repeatnote "$f" "$rec" "$sig" "$cards" "$now" "$open"; return; }
  [ -n "$notes" ] || notes=$(foremandir 2>/dev/null)/plugin-bugs.md || notes=''
  if [ -n "$notes" ] && repeatnoted "$notes" "$sig"; then repeatnotekeep "$f" "$rec" "$sig" "$REPEATNOTEAT" "$now" "$notes"; return; fi
  [ -z "$notes" ] || open=$((open + $(repeatnotesigs "$notes" | grep -cvxF -- "$sig")))
  [ "$open" -lt "$REPEAT_OPEN" ] || { echo "conveyor: repeated block \"$sig\": $open repeat issues are open, the most at once; nothing filed until one is closed" >&2; return 0; }
  # Each card's cost, as spent() sums it: its sessions, reviews and judge calls (SPENTSTEPS, lib/records.sh) at list price.
  # A card of the ended list or of the retried file may have its step lines in the archive (archrecs()): an archived
  # card's build stays there when retry() moves its end lines from the ended list to the retried file (moveout(),
  # lib/issues.sh). Its archive lines are read, and a live or retried line that is a copy of one (archless, lib/records.sh,
  # as usdcheck(), commands/retry.sh, reads them) is not, which would count its blocked line twice; its cost is
  # not known when the archive could not be read. A card with no such line has all its lines live.
  usd='{}'
  while IFS= read -r c; do
    u=null
    if ! grep -qF "\"card\":\"$c\"" <<<"$ended"$'\n'"$tried"; then u=$(jq -cs --arg c "$c" "[.[] | objects | select(.card == \$c)] | $SPENTSTEPS" <<<"$lines" 2>/dev/null | stepsusd)
    elif [ -n "$archok" ] || { arch=$(archrecs 2>/dev/null) && archok=1; }; then
      u=$(jq -cn --arg c "$c" --slurpfile a <(grep -F "\"card\":\"$c\"" <<<"$arch") "$ARCHLESS (\$a | map(objects | select(.card == \$c))) as \$a
        | [inputs | objects | select(.card == \$c)] | archless(\$a) + \$a | $SPENTSTEPS" <<<"$lines"$'\n'"$tried" 2>/dev/null | stepsusd)
    fi
    usd=$(jq -c --arg c "$c" --argjson u "${u:-null}" '.[$c] = $u' <<<"$usd")
  done < <(jq -r '.[].card' <<<"$cards")
  m=$(jq length <<<"$cards")
  title="Repeated block: $sig ($m cards in $REPEAT_DAYS days)"; title=${title:0:200}
  body=$(jq -rn --arg s "$sig" --argjson cs "$cards" --argjson usd "$usd" --arg old "$old" --arg at "$at" --argjson d "$REPEAT_DAYS" "$REPEATSIG"'
    (if $cs[-1].reason | split("\n")[0] | sessionfailed then "" else ", its digits, paths, commit ids and card ids taken out" end) as $note
    | "\($cs | length) cards of this repository were blocked in \($d) days with the same reason\($note):\n\n`\($s)`\n\n"
    + (if $old != "" then "#\($old) was closed on \($at[0:10]), and this reason came back on \($cs | length) cards since.\n\n" else "" end)
    + "The cards:\n"
    + ([$cs[] | "- \(.card) (issue #\(.issue)), blocked at \(.time), " + ($usd[.card] | if type == "number" then "$\((. * 100 | round) / 100)" else "cost not known" end)] | join("\n"))
    + "\n\nThe reason of the newest card:\n\n> \($cs[-1].reason)\n\nFix the cause in the engine or add a check that stops it, then close this issue.\n\n## Done when\n- The cause of this reason is fixed, or a check stops it, and a case forces that cause."') || return 1
  # The labels of a flaky issue (flakylabels(), lib/flaky.sh): the pack's type and last priority, then <areaPrefix>engine.
  labels=()
  [ -z "${TYPE:-}" ] || labels+=(--label "$TYPE")
  [ -z "${PRIOS:-}" ] || labels+=(--label "$(jq -r '.[-1]' <<<"$PRIOS")")
  labels+=(--label "${AREA:-}engine")
  gh_write label create -- "${AREA:-}engine" >/dev/null 2>&1 # it fails when the label is there already
  # Made with the built label, which the pick skips, until the hold is in the control record (as testissue() does):
  # without it the loop could pick the issue between its create and its hold.
  out=$(gh_write issue create --title "$title" "${labels[@]}" --label "$BUILT" --body "$body" 2>&1 </dev/null); n=$(grep -oE '/issues/[0-9]+' <<<"$out" | tail -n 1); n=${n##*/}
  [ -n "$n" ] || { echo "conveyor: repeated block \"$sig\": its issue could not be filed: ${out:0:600}" >&2; return 1; }
  repeatsput "$f" "$(jq -c --arg s "$sig" --argjson n "$n" '.filed += [{sig: $s, issue: $n}]' <<<"$rec")" \
    || { echo "conveyor: repeated block \"$sig\": #$n is filed with the $BUILT label, which the belt skips, but the repeat record could not be written" >&2; return 1; }
  out=$(locked control hold "$n" 2>&1 >/dev/null) \
    || { echo "conveyor: repeated block \"$sig\": #$n is filed, but could not be held: ${out:0:300}: hold it (conveyor.sh control hold $n), and take the $BUILT label off it, which the belt skips" >&2; return 1; }
  gh_write issue edit "$n" --remove-label "$BUILT" >/dev/null 2>&1 </dev/null \
    || { echo "conveyor: repeated block \"$sig\": #$n is held, but the $BUILT label could not be taken off it: take it off before you release it (conveyor.sh control release $n), as the belt skips an issue with it" >&2; return 1; }
}
