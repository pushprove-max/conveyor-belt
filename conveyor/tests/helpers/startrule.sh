# SPDX-License-Identifier: Apache-2.0
# Case helpers from startrule.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# The start of each start-rule case (t_start, t_startheld, t_startqueue), which run side by side: #4 open. These cases
# check which issues are picked, not what lands: each card's build changes nothing, so the card ends after its build
# (blocked: no change to review), with no review, tests or landing. t_start and t_startheld run the loop; the others
# ask the dry pick (drypicks()), as the loop's pick reads the same record.
startsetup() {
  setup "[$(issue 4 2000-01-01T00:00:00Z P2)]"; C=$ST/control.json; echo : > "$STUB/build"
  ctl() { loop control "$@" 2>&1; }
  picks() { st 'select(.step == "picked") | .issue' | sort -n | tr '\n' ' '; }
  add() { jq -c ". + [$1]" "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"; }
}

out() { jq -c --arg a "$2" --arg l "${3:-o}" '.authorAssociation = $a | .author = {login: $l}' <<<"$1"; } # <issue json> <authorAssociation> [<author login>]

# #5 (opened outside by n5, released): its text becomes the last of <edits> (a JSON list of [login, text], oldest
# first, the first as n5 opened it; a third item true: that version deleted from the history, as GitHub then gives it
# with no text, or a time: deleted then), with that edit history (the gh stub's edits), of [<total>] versions. Version
# <n> (from 1) is saved at <Y5, else 2026>-01-0<n>T00:00:00Z.
edits5() { # <edits> [<total>]
  jq -c --argjson e "$1" --argjson n "${2:-null}" --arg y "${Y5:-2026}" 'map(if .number == 5 then .body = $e[-1][1] | .editTotal = $n
    | .edits = [$e | to_entries[] | {by: .value[0], at: "\($y)-01-0\(.key + 1)T00:00:00Z", text: .value[1],
        deleted: (.value[2] == true or (.value[2] | type) == "string"), deletedAt: (.value[2] | if type == "string" then . else null end)}] else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
}
# #5 held and then released by the owner, with its history as it is now (edits5()).
release5() { ctl hold 5 > /dev/null && ctl release 5 > /dev/null || fail "cannot release #5"; }
# The card's issue (cardissueof(), as cardopen() gives it to visplan() and lintyes()) of #5, released and then edited
# as <edits> (edits5()), is the released text 'body of 5' and then <the lines> it should count.
yes5() { # <edits> <the lines, as a JSON string> <what the edits are> [<total>] [<commands before>]
  edits5 "$1" "${4:-}"; fx_in "${5:-} cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -c --argjson l "$2" '.body == "body of 5" + $l' "$STUB/brief")" = true ] \
    || fail "cardissueof c1-5 5 (exit $RC) after $3 (edits $1) did not give the released text 'body of 5' with the lines $2: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
}

# cardissueof() of #5, released as 'body of 5' and one approval line, after <edits> (edits5()), gives the released
# text and no line more.
noyes5() { # <edits> <what the edits are>
  edits5 "$1"; fx_in "cardissueof c1-5 5 '' '' > \"\$STUB/brief\""
  [ "$RC" = 0 ] && [ "$(jq -c '.body' "$STUB/brief")" = '"body of 5\nVisible change approved: yes"' ] \
    || fail "cardissueof c1-5 5 (exit $RC) after $2 (edits $1) counted a line as a new yes: $(cat "$STUB/brief"); $(cat "$T/$CASE/run.out")"
}
