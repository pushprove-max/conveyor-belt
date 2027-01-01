# SPDX-License-Identifier: Apache-2.0
# The standing kinds of routine yes: the pack's auto.standing, each kind a step the owner said yes to ahead of time, so
# the Foreman takes it without asking (and, for review-followup, the engine: followups(), lib/followups.sh). The
# Foreman's watcher takes review-retry in its place (foreman/watch-conveyor.sh reviewretry()), and so does the engine's
# loop while auto is on (lib/needsask.sh needsretry()). Each kind but push-stop
# is off until the owner turns it on: setup writes the list empty, and the owner turns a kind on or off
# (`conveyor.sh auto standing <kind> on|off`). push-stop is on until the owner turns it off, so the pack's auto.pushStop
# holds it and not the list (standinglist). The Foreman is told the kinds that are on, with their limits, at its
# start (foreman.sh asks each of its records for `conveyor.sh auto standing`, on the host that has the record). Each act under a kind is one row of the
# ruling log, source "standing", with its kind (standinglog); the Foreman then tells the owner in one line (a
# review-retry act the watcher takes and logs, and no one tells the owner of). What no kind and no auto pass may take,
# as it waits for the owner, is heldlist's: the pack's auto.reserved and the owner's profile items.
# Sourced by commands/auto.sh and lib/followups.sh, after lib/prompts.sh (packget), by lib/views.sh for HELDIN and
# automode alone, and by lanes/research-file for standinglog alone. The Foreman's Python reads HELDIN from here (pylib/foreman/common_wake.py heldin).
# Test seam: CONVEYOR_RULING_LOG (the ruling log).
STANDING_KINDS=(asked-fix review-followup release-check fixed-block review-retry shut-on-main push-retry first-test-retry push-stop)
# How the decision of a card blocked by its review, after review-retry gave its issue back once, says so
# (needsask(), lib/needsask.sh): auto decide leaves such a decision to the owner (commands/auto.sh).
# shellcheck disable=SC2034 # RRAGAIN is read by needsask() in lib/needsask.sh and by commands/auto.sh
RRAGAIN='is blocked by its review again, after review-retry gave its issue back once'
# The answer a retry by review-land (landable(), commands/retry.sh) gives the card's open decision blocked-<card> before it
# gives the card back. needsask() (lib/needsask.sh) reopens a decision so closed whose card is still blocked: that retry
# ended before it moved the card's lines.
# shellcheck disable=SC2034 # RLCLOSED is read by commands/retry.sh and lib/needsask.sh
RLCLOSED='Closed: review-land gave the card back to land, the standing order of the owner while auto is on'
# automode <state folder>/auto/mode.json: the auto mode while it is on, as JSON, {scope: full|narrow, since, log};
# fails while it is off or the file is not of that shape. Read by commands/auto.sh (mode), foreman/stop.sh,
# lib/needsask.sh (needsauto() and needsretry()) and commands/retry.sh (landable()).
automode() { jq -ce 'select(type == "object" and (.scope == "full" or .scope == "narrow") and (.since | type == "string") and (.log | type == "string"))' "$1" 2>/dev/null; }
# HELDIN, jq defs: how a text (.) holds a word or item of heldlist's list $l, in any case and on word boundaries, so
# a reserved "rea" holds "the rea check" and not "already" or "create" (issue 1657: such a block was left for the
# owner by accident). An edge of the item that is not a letter, digit or _ (a path's "/", a "[security]" tag) needs no
# boundary. heldin($l): true when the text holds one; heldnames($l): the ones it holds, in the list's order. Read by
# lib/needsask.sh, lib/views.sh (landable), commands/auto.sh, lib/followups.sh and pylib/foreman/common_wake.py (retryable).
# shellcheck disable=SC2034 # HELDIN is read by the files named above
HELDIN='def heldre: (if test("\\A\\w") then "(?<!\\w)" else "" end) + gsub("(?<c>[\\\\^$.|?*+()\\[\\]{}])"; "\\\(.c)")
    + (if test("\\w\\z") then "(?!\\w)" else "" end);
  def heldnames($l): . as $t | [$l[] | select(. as $w | $t | test($w | heldre; "i"))];
  def heldin($l): heldnames($l) | length > 0;
  def unapproved: test("\\A\\[P[0-3]\\]\\s*\\[visible-unapproved\\]");
  def approvalblock: startswith("the fix for ") and (ltrimstr("the fix for ") | unapproved);'
# The ruling log's path (conveyor/guards/lib/rulings.sh rulings_log, of main's checkout); fails when it cannot be named.
rulingslog() { [ -z "${CONVEYOR_RULING_LOG:-}" ] || { echo "$CONVEYOR_RULING_LOG"; return; }; CONVEYOR_MAIN=$MAIN bash -c '. "$1" && rulings_log' _ "$HERE/guards/lib/rulings.sh"; }
# The owner's written profile of how they decide (owner-way.md, in the folder foreman/lib.sh FD names): its path when
# it is there and not empty; fails when there is none.
profilefile() {
  local f
  f=$(CONVEYOR_MAIN=$MAIN bash -c '. "$1" > /dev/null && printf %s "$FD"' _ "$HERE/foreman/lib.sh") && [ -n "$f" ] || return 1
  [ -s "$f/owner-way.md" ] && printf %s "$f/owner-way.md"
}
# The items of the profile's "Never decide; ask" and "Hard lines" sections, as a JSON list: each "- " or "* " line under
# either heading (any level), trimmed, in two forms, as the question's text has no Markdown marks: with no marks
# (**bold**, _italic_, ~~struck~~, a [link](url)'s text only) outside its `code` spans, whose text is kept as written;
# and as written with only the code spans' backticks taken out, so a path such as .claude/scripts/__tests__/ written
# with no backticks is still held. On a build host, whose Foreman's folder has no profile, the items the owner's machine
# sent with their rulings (`auto rulings`, their {source: "profile", held} row in <state folder>/auto/rulings.jsonl)
# are added. [] with neither; fails when either cannot be read.
profileheld() {
  local f l='[]' s=$ST/auto/rulings.jsonl
  if f=$(profilefile); then
    [ -r "$f" ] || return 1
    l=$(awk '/^#+[[:space:]]/ { h = tolower($0); sub(/^#+[[:space:]]+/, "", h); sub(/[[:space:]]+$/, "", h); on = (h == "never decide; ask" || h == "hard lines"); next }
      on && /^[[:space:]]*[-*][[:space:]]+[^[:space:]]/ { sub(/^[[:space:]]*[-*][[:space:]]+/, ""); print }' "$f" \
      | jq -Rsc 'def trim: gsub("^\\s+|\\s+$"; "");
        def plain: gsub("\\[(?<t>[^\\]]*)\\]\\([^)]*\\)"; "\(.t)") | gsub("[*~]"; "") | gsub("(?<!\\w)_+|_+(?!\\w)"; "");
        split("\n") | map(select(trim != "") | (split("`") | to_entries | map(if .key % 2 == 0 then .value | plain else .value end) | join("") | trim),
          (gsub("`"; "") | trim)) | map(select(. != "")) | unique') || return 1
  fi
  [ ! -e "$s" ] || l=$(jq -ncR --argjson l "$l" '$l + [inputs | fromjson? | objects | select(.source == "profile") | .held[]? | strings] | unique' "$s") || return 1
  printf '%s\n' "$l"
}
# heldlist <var>: what waits for the owner, as one JSON list in <var>: the words of the pack's auto.reserved and the
# profile's items (profileheld). auto decide holds a decision that holds one (case-insensitive); lib/needsask.sh names
# each one a question's cut would hide (askcut()) and gives back no card whose block reason holds one (needsretry()).
# Fails when either cannot be read.
heldlist() {
  local h_ p_
  packget auto.reserved h_ && p_=$(profileheld) && h_=$(jq -c --argjson p "$p_" '. + $p' <<<"$h_") || return 1
  printf -v "$1" %s "$h_"
}
# auto's log (the mode's log, commands/auto.sh). autologged <log>: its decisions, the entries under "## Decisions", an
# entry whose answer could not be recorded left out. autowaiting <log>: the entries under "## Waiting for the owner": a
# "- <id>: " line, or a "### " entry with its "- **...**" lines. autosum <log>: the log, printed with its "## Summary"
# made again from those two, as auto decide leaves it after each entry.
autologged() { awk '/^## / { on = ($0 == "## Decisions") } on && /^### / { n++ } on && /^- \*\*Recorded:\*\* no/ { n-- } END { print n + 0 }' "$1" 2>/dev/null || echo 0; }
autowaiting() { awk '/^## / { on = ($0 == "## Waiting for the owner") } on && (/^### / || (/^- / && !/^- \*\*/)) { n++ } END { print n + 0 }' "$1" 2>/dev/null || echo 0; }
autosum() {
  local n h; n=$(autologged "$1") h=$(autowaiting "$1")
  S="Decided for the owner: $n. Waiting for the owner: $h. Last pass: $(date '+%F %H:%M')." awk '
    /^## Summary$/ { print; print ""; print ENVIRON["S"]; print ""; skip = 1; next } skip && /^## / { skip = 0 } !skip { print }' "$1"
}
standinglist() { # <var>: the kinds that are on, as one JSON list in <var>; fails when the pack cannot be read
  local l_ p_
  packget auto.standing l_ auto.pushStop p_ && l_=$(jq -c --argjson p "$p_" 'if $p then . + ["push-stop"] else . end' <<<"$l_") || return 1
  printf -v "$1" %s "$l_"
}
standingon() { # <kind>: 0 when that kind is on
  local s_; standinglist s_ && jq -e --arg k "$1" 'index($k) != null' <<<"$s_" >/dev/null
}
# <kind> <what was done> [engine] [source] [tag] [extra_json]: the act's row in the ruling log, as ruling-log.sh writes
# a row (its id, utc, time; source default "standing", id tag default "s", kind or extra_json fields, the act as its
# answer, pick equal to source), under the log's own lock. Prints the row's id. With a third word "engine" (the engine's
# own log of a follow-up it let through, fufile()), the row has by "engine": the Foreman's stop check (foreman/stop.sh)
# takes no such row for an act on a blocked card, as its answer quotes findings, which can name any card. The seventh
# word is for an act that has one row: the UTC time its step was taken, with kind and card in extra_json. A row of the
# log with the same source, kind and card is this act, logged before: no row is written. The act's whole row, that one
# or the new one, is then printed in place of the id. A row of an engine before the field card names its card in its
# answer alone, in one of the two texts the runners of review-retry write (needsretry(), lib/needsask.sh; retryacts(),
# pylib/foreman/common_wake.py). It counts too, but only from a later second than the step: that engine logged an act
# with no check of the retry, and in one second the times do not tell which came first, so there a second row is written
# rather than none for the step. The log is read under the lock the row is written under, so of two writers of one act
# the second finds the first's row. With no such row, a line that is not one JSON object can be the act's own, so the
# act is refused with that line's number. A row starts a line of its own, also after a write that was cut short.
standinglog() { # <kind> <what was done> [engine] [source] [tag] [extra_json] [since]
  local rl pre now stamp utc time id row had='' src=${4:-standing} tag=${5:-s} extra=${6:-} since=${7:-}
  rl=$(rulingslog) && [ -n "$rl" ] || { echo "conveyor: the ruling log cannot be named, so the $1 act was not logged" >&2; return 1; }
  pre=$(bash -c '. "$1" && rulings_prefix' _ "$HERE/guards/lib/rulings.sh") || { echo "conveyor: the host file's rulingPrefix is not letters and digits, so the $1 act was not logged" >&2; return 1; }
  now=$(date +%s); printf -v stamp '%(%Y%m%d-%H%M%S)T' "$now"; printf -v time '%(%Y-%m-%d %H:%M:%S %Z)T' "$now"
  utc=$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$now")
  id=$pre-$stamp-$tag-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')
  row=$(jq -cn --arg id "$id" --arg utc "$utc" --arg time "$time" --arg src "$src" --arg k "$1" --arg w "$2" --arg by "${3:-}" --argjson extra "${extra:-null}" \
    '{id: $id, utc: $utc, time: $time, source: $src, question: null, answer: $w, pick: $src}
      + (if $extra != null then $extra else {kind: $k} end)
      + (if $by == "" then {} else {by: $by} end)') || return 1
  mkdir -p "${rl%/*}" 2>/dev/null
  { { flock -w 10 9 \
      && { [ -z "$since" ] || had=$(jq -nrR --argjson row "$row" --arg since "$since" '[inputs | fromjson? // null] as $rows | first(($rows[] | objects
        | select(.source == $row.source and .kind == $row.kind and (.card == $row.card or .card == null and .utc > $since and (.answer | strings
          | startswith("retried ") and (endswith(" (card \($row.card)): it was blocked by its review")
            or endswith(": its card \($row.card) was blocked by its review"))))) | tojson),
          ($rows | to_entries[] | select(.value | type != "object") | .key + 1))' "$rl"); } \
      && { [ -n "$had" ] || { { [ -z "$(tail -c 1 "$rl")" ] || echo >&9; } && printf '%s\n' "$row" >&9; }; }; } 9>>"$rl"; } 2>/dev/null \
    || { echo "conveyor: the ruling log $rl could not be ${since:+read or }written, so the $1 act was not logged" >&2; return 1; }
  [[ $had != [0-9]* ]] || { echo "conveyor: line $had of the ruling log $rl is not one JSON object (a write cut short?), so the $1 act was not logged: mend or remove that line, then log the act again" >&2; return 1; }
  if [ -n "$since" ]; then printf '%s\n' "${had:-$row}"; else printf '%s\n' "$id"; fi
}
# What the Foreman is told about the kinds that are on, with their limits, and what it still asks the owner; nothing
# when none is on. <run> is how the Foreman runs this engine; <reserved> the pack's auto.reserved, as words. With
# <start> (the Foreman's start, which names its run), the still-ask line even when no kind is on: the Foreman's role
# line (foreman.sh) names that list as what goes to the owner.
standingrules() { # <run> <reserved> [<start>]
  local s_
  standinglist s_ || return 1
  if [ "$(jq 'length' <<<"$s_")" != 0 ]; then standingkinds "$1" "$s_"; elif [ -z "${3:-}" ]; then return 0; fi
  echo "- Still ask the owner, whatever the kind: new engine behavior (how the engine builds, reviews, fixes, tests, lands or pushes) or a release, each one the owner did not ask for; a design choice; anything about $2. When unsure, ask."
}
# The header and the rule of each kind on in <kinds> (a json list), for standingrules.
standingkinds() { # <run> <kinds>
  local s_=$2 k
  cat <<EOF
# STANDING YES

The owner said yes ahead of time to these kinds of step. Take each one without asking (but review-retry, which the watcher takes itself), even where other rules wait for the owner. Run each command after \`$1\`. Log each act with \`auto act <kind> "<what you did, with the issue or card>"\` and put the line it prints in your next reply.
EOF
  for k in "${STANDING_KINDS[@]}"; do
    jq -e --arg k "$k" 'index($k) != null' <<<"$s_" >/dev/null || continue
    case $k in
      asked-fix) echo "- asked-fix: the owner reports a problem or asks for a fix. File the issue, then release it at once (\`control release <issue>\`)." ;;
      review-followup) echo "- review-followup: a review follow-up of a card the owner approved. Release it when it only finishes or corrects that card's change. The engine does not hold, and logs, one whose finding names only that card's files and no auto.reserved word: tell the owner of each too." ;;
      release-check) echo "- release-check: a check fails in a release the owner asked for (a false privacy hit, a red test file). File its fix cards as \`auto standing release-check how\` says, and release them. Then do what \`auto standing release-check how\` prints." ;;
      fixed-block) echo "- fixed-block: a landed fix removed a blocked card's cause. Add \`Depends on: #<fix>\` to its issue, then run \`retry <issue> --fresh\`." ;;
      review-retry) echo "- review-retry: a card blocked by its review (\"the fix for <finding> did not hold after <n> rounds\"). The watcher retries it once per issue, or once per part or other card with no issue, and logs it: you take no step for it, log nothing and tell the owner nothing of it. On a wake for such a card, do what \`auto standing review-retry how\` prints." ;;
      push-retry) echo '- push-retry: for a safe Needs You push failure, run `push-now` once per failed head and log it with `auto act push-retry "Retried push of <sha>"`.' ;;
      shut-on-main) echo "- shut-on-main: when Needs You says the change is already on main, run \`shut <card> --done\` for a split part so dependent parts can start. For any other card, run \`shut <card>\`." ;;
      first-test-retry) echo '- first-test-retry: the first time tests block a card, run `gh-write issue comment <issue> --body "<failure>"`, then `retry <issue>` once. For a card without an issue, run `retry <card>` once. In either case, log the retry with `auto act first-test-retry "Retried <card> after <failure>"`.' ;;
      push-stop) echo '- push-stop: stop a slow push, only as the procedure "A slow push" says: a fix of its failure already landed, or its result is no longer needed. Run `push-stop --job <pushing.job of health> --why "<reason>"`. It logs the act itself, so run no `auto act` for it. Put the "Done without asking" line it prints in your next reply.' ;;
    esac
  done
}
# The rest of a kind's rule, which standingrules leaves out so the Foreman's start fits its size limit. The rule names
# it as an `auto standing <kind> how` command run like its others: by the engine on the record's host, the same engine
# that printed the rule, so a Foreman's machine with an older engine still reads it (a file of the Foreman's own engine
# could not). Nonzero for a kind with no such rest.
standinghow() { # <kind>
  case $1 in
    release-check) echo "For the red test files of a failed suite, run \`release-run fixcards <version>\`: it files their fix cards bundled by area, at most 10 files of one area a card, and none for a file that an open fix card of that version names. For another check (a privacy hit), file one fix card with the line \`Release fix: <version>\` in its body. Once every fix card has landed, the engine starts \`release-run prep <version>\` for a red test file; for another check, go on with the release." ;;
    review-retry) echo "When the review marks a visible change as unapproved, ask the owner. Do not retry the card."
      echo "The rule covers a card with no GitHub issue too (a split part or a review follow-up, for example). The watcher retries it by its card ID, once for the part, though each retry has a new card ID. A review block of that part that the belt or the Foreman already retried counts as that one retry."
      echo "Only a landing starts the count again. The owner or the Foreman can retry the work by hand without starting the count again."
      echo "Other wakes for a review block have five causes. The first is a failed retry. The second is a retry that worked but that the watcher could not log (\"was retried (review-retry), but the act was not logged\"). The third is a block whose reason holds a word of auto.reserved or an item of the owner's profile, which the watcher leaves blocked for the owner (its wake says \"review-retry left it for the owner: its reason names <the words>\"). The fourth is a block the watcher did not retry, as it could not read auto.reserved or the owner's profile on the card's host. The fifth is a second such block of an issue that review-retry already gave back once (the watcher, or the engine while the watcher was down), or of a part with no issue that already got its one retry. It waits for the owner in Needs you, with both block reasons when it has an issue. Act on the reason of a failed retry. A failed retry whose reason says that review-retry already gave the issue back once, or that a retry already gave the work of the card back once, is such a second block. A failed retry whose reason says that review-retry is not on in the pack means that the owner turned it off: ask the owner. A failed retry whose reason says that review-retry left the card for the owner is a block of the third cause: ask the owner. One whose reason says that a later card took over the work needs no step. A retry that was not logged worked: log nothing, and do not say that the retry failed. Ask the owner for the last three, do not retry them, and do not say that a retry failed: no retry ran." ;;
    *) echo "conveyor: auto: the standing kind $1 has no more to its rule than auto standing prints" >&2; return 1 ;;
  esac
}
