# SPDX-License-Identifier: Apache-2.0
# Case helpers from slicesgrownedit.test.sh that other case files use too: each file that uses one sources this file.

# The body of <issue> in $STUB/filed made by the jq filter <filter> (on .body), its labels by <labels filter>.
editfiled() { # <issue> <filter> [<labels filter>]
  jq -c --argjson n "$1" "if .number == \$n then .body |= ($2) | .labels |= (${3:-.}) else . end" "$STUB/filed" > "$STUB/filed.new" \
    && mv "$STUB/filed.new" "$STUB/filed" || fail "#$1 could not be edited"
}
# gh issue list --label conveyor-followup gives only the issues with that label, as GitHub does.
listbylabel() {
  # stub: the shared gh stub's list reads $STUB/list-cmd; this one keeps the follow-up label's filter.
  printf '%s\n' 'case " $* " in *" --label conveyor-followup "*) issues() { jq -cs "(.[0] + .[1:]) | map(select(any(.labels[]?; .name == \"conveyor-followup\")))" "$STUB/issues.json" $(ls "$STUB/filed"); } ;; esac' > "$STUB/list-cmd"
}

# GitHub's list of open issues leaves out those in $STUB/closed.
openonly() {
  # stub: the shared stub's list keeps a closed issue.
  printf '%s\n' '[ "$4" != open ] || issues() { jq -cs --rawfile cl "$STUB/closed" "(.[0] + .[1:]) | (\$cl | split(\"\n\")) as \$c | map(select(.number | tostring | IN(\$c[]) | not))" "$STUB/issues.json" $(ls "$STUB/filed"); }' > "$STUB/list-cmd"
}
