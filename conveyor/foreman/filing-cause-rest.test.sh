#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing) reads a curl or wget post to an issues list (filing-cause-rest.sh
# rest_data, issue_files and filing_part of filing-cause.sh) as GitHub does: the one body written in the command, its
# JSON `body` decoded, is what the benefit and Done-when checks read.
# Bug caught: a curl `-d` JSON post to an issues list with no benefit line was only held, not refused, as issue_files
# read only gh api's field options and only a bare `repos/...` path, not a URL.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# case_ <name>: a project alpha (its main checkout M) and a host file naming it, with no ssh host.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it in M. The record
# asks (control) go to the tests' seam, which answers that new issues start in the queue.
hook() {
  (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' \
    | CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_ASK="case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac" bash "$SRC/foreman.sh" filing 2>&1)
}
U=https://api.github.com/repos/example/alpha/issues
# GOOD: a post whose JSON body has a benefit line and a `\n`-written Done-when section.
GOOD="curl $U -d '{\"title\":\"x\",\"body\":\"Benefit: the owner asked for it.\\n\\n## Done when\\n- The row shows.\"}'"

# Each body option is its own command, so each one is shown read. Bug caught (E1): a `-G` or `--get` in a quoted
# title was read as the option, so the post was held. Bug caught (E2): a query after `/issues` hid the issues list.
# Bug caught (E3): a `Benefit:` in the title, two bodies (curl joins them with `&`: no JSON) and a body that is no JSON
# passed, as the command text was read, not the JSON `body`. Bug caught (E5): a quoted option (`'-d'`, `"--json"`) was
# not read, so the post was held. Bug caught (E6): a post with no benefit line after a good one, or after a post to one
# issue that has one, passed, as the command was read as one request and its first curl was read. Bug caught (F1): a
# `-d` last in a word of short options (`-fsSd`) was not read, so the post was held. Bug caught (F2): a `-G` read before
# curl's `--next` was read for the later post too, so it was held. Bug caught (F3): a `gh api` read after the curl was
# taken as the filing command, so the post was held. Bug caught (F4, F5, F7): a quote in the JSON body's text was read
# as the start of a line, so a quoted `"Benefit: ..."` passed. Bug caught (F6): a shell variable in the body was read as
# its name, so a blank benefit line passed. Bug caught (fix E1): a `gh api` post after a good curl post was read in the
# curl's part, so the curl's body hid the gh post's missing benefit line. Bug caught (fix E3): the value of a long option
# (`--user-agent '--next'`, `'-:'`, `--expand-header`, `--url`) was read as curl's `--next`, so the post was dropped.
# Bug caught (follow-up F1): a redirection (`>/dev/null`, `2>`, `&>`) after `--user-agent` let its word be taken as the
# value, so the quoted `'--next'` after it split the post. Bug caught (fix E1): a process substitution (`> >(cat)`, or
# `<(cat)` as the value) was not read as one word, and its `)` ended the command, so the post was held. Bug caught (follow-up F2): the value of `--request-target`
# was skipped, so a POST that names the issues list only there passed. Bug caught (follow-up F3): an Enterprise
# `--request-target /api/v3/repos/...` with the host in another word was not read as an issues list, so it passed. Bug
# caught (follow-up F1 of the Enterprise fix): a `{{name}}` in `--expand-request-target` or `--expand-url`, which curl
# fills from `--variable`, was read unexpanded, so the post skipped the checks; a name rest_data cannot read (set by
# `%ENV`, given a function, never set in the command) could name the list, so those posts are refused too: the `%u`
# case's old value names one issue, so a stale value would let it pass. Bug caught (fix E1): a redirection between
# `--expand-request-target` and its value hid the target from issue_files, so the post skipped the checks. Bug caught
# (follow-up F1): an `--expand-url` whose issues path curl joins from two variables (`{{a}}{{b}}`, b holding `issues`)
# has no literal issues path, so files.jq let it pass before rest_data read it. Bug caught (follow-up F2): such a post
# after a good one started no part of its own (filing_parts), so the good post's part hid it. Bug caught (fix E1): the
# `&` of `&>/dev/null` or `2>&1` was read as the end of the command (files.jq, filing_parts), so such a post was not
# read or only `$GOOD` was. Bug caught (fix E2): a `curl` given as an option's value (`--user-agent 'curl'`) started a
# part, which cut the body from the target, so the post passed. Bug caught (self-heal): a backslash and newline before
# `--expand-url` put `curl` and the option in two parts of files.jq's cmds, so the post skipped the checks; files.jq's
# unfiled cut the command at that newline again before the two lines were joined.
# part, which cut the body from the target, so the post passed. Bug caught (self-heal E1): the `)` of a `> >(cat)` or a
# `-o >(cat)` in a post after a good one was read as the end of the command (filing_parts), so the post
# started no part of its own and only `$GOOD` was read. Bug caught (fix E1): a group nested in the process substitution
# (`>(cat | (cat))`, `>(tee >(cat) | (cat))`) still ended it at its inner `)`; a curl in a nested group must still be read.
# Bug caught (follow-up F1): a `case` pattern's `)` in the process substitution (`> >(case x in x) :;; esac)`) was read
# as its close, so the post after it started no part. Bug caught (follow-up F2): the nested parentheses were made
# spaces, so of two `$(curl ...)` posts in one process substitution only the first (good) one was read.
# Bug caught (follow-up of F2): the first part started at the command's start (`cat`), so a first post nested in a
# `$(...)` was masked by toplevel and never read: a bad first post before a good one passed.
t_refused() {
  local c out dw='\n\n## Done when\n- The row shows.' sp="--variable 'a=https://api.github.com/repos/example/alpha/' --variable b=issues"
  case_ refused
  for c in "curl --netrc -X POST $U -H 'Content-Type: application/json' -d '{\"title\":\"example\"}'" \
    "curl $U --json '{\"title\":\"example\"}'" "curl $U --data '{\"title\":\"example\"}'" \
    "curl $U --data-raw '{\"title\":\"example\"}'" "curl $U --data-binary '{\"title\":\"example\"}'" \
    "curl $U --data-ascii '{\"title\":\"example\"}'" "curl $U -d'{\"title\":\"example\"}'" \
    'wget --post-data=title=example https://ghe.example.com/api/v3/repos/example/alpha/issues' \
    "curl $U -d '{\"title\":\"Explain the -G flag\"}'" "curl $U -d '{\"title\":\"Explain --get\"}'" \
    "curl '$U?per_page=30' -d '{\"title\":\"example\"}'" \
    "curl $U -d '{\"title\":\"Benefit: a row\",\"body\":\"No line.\"}'" \
    "curl $U -d '{\"title\":\"x\"}' -d '{\"body\":\"Benefit: a row\"}'" "curl $U -d 'Benefit: a row'" \
    "curl $U -d '{\"title\":\"x\",\"body\":7}'" "curl $U '-d' '{\"title\":\"example\"}'" \
    "curl $U \"--json\" '{\"title\":\"example\"}'" "$GOOD && curl $U -d '{\"title\":\"example\"}'" \
    "curl $U/7 -d '{\"body\":\"Benefit: a row\"}'; curl $U -d '{\"title\":\"example\"}'" \
    "curl --netrc -H 'Content-Type: application/json' -fsSd '{\"title\":\"example\"}' $U" \
    "curl -G -d state=open $U --next --json '{\"title\":\"example\"}' $U" \
    "curl --netrc --json '{\"title\":\"example\"}' $U; gh api repos/example/alpha/issues" \
    "curl $U -d '{\"title\":\"x\",\"body\":\"See \\\"Benefit: a row\\\".$dw\"}'" \
    "curl $U -d '{\"title\":\"x\",\"body\":\"The issue template says \\\"Benefit: required\\\".$dw\"}'" \
    "curl --json '{\"title\":\"x\",\"body\":\"The label says \\\"Benefit: a row\\\".$dw\"}' $U" \
    "EMPTY=; curl --netrc --json '{\"title\":\"x\",\"body\":\"Benefit: '\"\$EMPTY\"'$dw\"}' $U" \
    "$GOOD; gh api repos/example/alpha/issues -f title=example -f body=example" \
    "curl --netrc $U --user-agent '--next' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent '-:' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --expand-header '--next' --json '{\"title\":\"example\"}'" \
    "curl --url $U --url '--next' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent >/dev/null '--next' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent >/dev/null '-:' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent 2>/dev/null '--next' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent &>/dev/null '--next' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent > >(cat) '--next' --json '{\"title\":\"example\"}'" \
    "curl --netrc $U --user-agent <(cat) --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://api.github.com --request-target /repos/example/alpha/issues --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://api.github.com --expand-request-target /repos/example/alpha/issues --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://ghe.example.com --request-target /api/v3/repos/example/alpha/issues --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://ghe.example.com --expand-request-target /api/v3/repos/example/alpha/issues --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://ghe.example.com --variable api=/api/v3 --expand-request-target '{{api}}/repos/example/alpha/issues' --json '{\"title\":\"example\"}'" \
    "curl --netrc --variable 'u=$U' --expand-url '{{u}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://ghe.example.com --variable api=/api/v3 --expand-request-target >/dev/null '{{api}}/repos/example/alpha/issues' --json '{\"title\":\"example\"}'" \
    "curl --netrc --http1.1 https://ghe.example.com --variable api=/api/v3 --expand-request-target>/dev/null '{{api}}/repos/example/alpha/issues' --json '{\"title\":\"example\"}'" \
    "curl --netrc --variable 'v=$U' --variable 'u=$U/7' --variable %u --expand-url '{{u}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc --variable 'v=$U' --variable 'u=$U/7' --expand-variable 'u={{v}}' --expand-url '{{u}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc --variable 'u=$U' --expand-url '{{u:trim}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc --variable 'v=$U' --expand-url '{{u}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc $sp --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc $sp \\
  --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "$GOOD && curl --netrc $sp --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "curl --netrc $sp &>/dev/null --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "$GOOD && curl --netrc $sp 2>&1 &>/dev/null --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "$GOOD && curl --netrc $sp > >(cat) --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "$GOOD && curl --netrc $sp -o >(cat) $U --json '{\"title\":\"example\"}'" \
    "$GOOD && curl --netrc $sp > >(cat | (cat)) --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "$GOOD && curl --netrc -o >(tee >(cat) | (cat)) $U --json '{\"title\":\"example\"}'" \
    "$GOOD && cat > >(cat | (curl --netrc $U --json '{\"title\":\"example\"}'))" \
    "$GOOD && curl --netrc $sp > >(case x in x) :;; esac) --expand-url '{{a}}{{b}}' --json '{\"title\":\"example\"}'" \
    "cat > >(echo \$($GOOD) \$(curl --netrc $U --json '{\"title\":\"example\"}'))" \
    "cat > >(echo \$(curl --netrc $U --json '{\"title\":\"example\"}') \$($GOOD))" \
    "$GOOD && curl --netrc &>/dev/null $U --json '{\"title\":\"example\"}'" \
    "curl --netrc $sp --json '{\"title\":\"example\"}' --user-agent 'curl' --expand-url '{{a}}{{b}}'" \
    "curl --netrc --json '{\"title\":\"example\"}' -A curl $U"; do
    out=$(hook "$c")
    jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs a line \"Benefit:"))' <<<"$out" >/dev/null \
      || fail "a curl or wget post with no benefit line was not refused for it; command: $c; output: $out"
  done
  # The Done-when check reads the same expanded target: a body with a benefit line and no Done-when section.
  c="curl --netrc --http1.1 https://ghe.example.com --variable api=/api/v3 --expand-request-target '{{api}}/repos/example/alpha/issues' --json '{\"title\":\"x\",\"body\":\"Benefit: the owner asked for it.\"}'"
  out=$(hook "$c")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section"))' <<<"$out" >/dev/null \
    || fail "a curl post with no Done-when section was not refused for it; command: $c; output: $out"
}

# Bug caught (E3): the Done-when check did not read a `-d` body, so a post whose JSON body has a benefit line and a
# `\n`-written Done-when section was refused. Bug caught (E6): two good posts joined with `&&` were read as one request
# with two bodies and refused; a list read with curl's `-fsS` before a good post was read as a gh api field post.
# Bug caught: an escaped backslash (`\\`) before a newline was joined like a line continuation, so the list read on the
# next line was read as part of the `echo` before it, not dropped as a read, and was refused as a filing.
t_passes() {
  local c out
  case_ passes
  for c in "$GOOD" "$GOOD && $GOOD" "curl -fsS '$U?state=open' | jq length; $GOOD" \
    "curl $U/7 -d '{\"state\":\"closed\"}'; $GOOD" "echo a \\\\
curl -fsS '$U?state=open'"; do
    out=$(hook "$c"); [ -z "$out" ] || fail "a curl post with a benefit line and a Done-when section, or a read, was refused; command: $c; output: $out"
  done
}

# A body that cannot be read (from a file or stdin, empty or missing), a `-G` read and a post to one issue are held or
# let pass, never refused: they may only read issues, and refusing them would block those reads.
t_held() {
  local c out
  case_ held
  for c in "curl $U -d @reports/create.json" "curl $U -d -" "curl $U -d ''" "curl $U -d" \
    "curl -G $U -d state=open" "curl $U --get -d state=open" "curl -fsSG $U -d state=open" "curl $U/7 -d '{\"state\":\"closed\"}'"; do
    out=$(hook "$c"); [ -z "$out" ] || fail "a curl post whose body cannot be read, or a read, was refused; command: $c; output: $out"
  done
}

# By design, filing_url (filing-target.sh) does not read the project of a curl command with `--next` (it adds a
# request) or of one that names no issues list it can read (an `--expand-url` with a `{{name}}` in its path, which
# files.jq counts as a filing): foreman.sh filing refuses each after the body checks. Each command here is refused for
# that, not for its body. Bug caught (E3 after `-G`): a good post after a `-G` read and `--next` was refused for its
# benefit line or Done-when section. Bug caught (fix E2): a list read and a PATCH to one issue joined by `--next` were
# read as one post to the list, so they were refused for a benefit line. A PATCH to one issue whose `--expand-url` takes
# its path from variables, alone or in its own part after a good post, is read as no post to the list.
t_project() {
  local c why out
  case_ project
  while IFS=$'\t' read -r why c; do
    out=$(hook "$c")
    jq -e --arg w "Not run: the project this command files an issue in could not be read ($why" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | startswith($w))' <<<"$out" >/dev/null \
      || fail "a curl command was not refused for its project ($why), after its body was read; command: $c; output: $out"
  done <<EOF
the option --next,	curl -sG -d state=open $U --next ${GOOD#curl }
the option --next,	curl -G -d state=open $U --next -X PATCH --json '{"state":"closed"}' $U/7
no issues list it posts to,	$GOOD && curl --variable 'a=https://api.github.com/repos/example/alpha/' --variable b=issues --variable n=7 --expand-url '{{a}}{{b}}/{{n}}' -X PATCH --json '{"state":"closed"}'
no issues list it posts to,	curl --variable n=7 --variable u=x --expand-url '$U/{{n}}' -X PATCH --json '{"state":"closed"}'
EOF
}

cases=(refused passes held project)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause-rest]"
