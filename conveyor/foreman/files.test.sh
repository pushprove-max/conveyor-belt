#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 400
# The Foreman's filing hook (foreman.sh filing, which reads files.jq) lets through a command that files no issue: an edit
# of an issue or a comment, a read, and a search whose quoted pattern holds filing words (#2034). Bug caught: a chain
# of `gh issue edit` commands ending in a `gh api -X PATCH .../issues/comments/<id> -F body=@<file>`, an
# `rg 'gh issue create'` and a `gh api "repos/$R/issues/comments"` read were each refused as a new issue with no
# Benefit line, or with no project read, so an owner's order to rewrite issue bodies could not run.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha, a host file naming it and a body file b.md with no Benefit line; every record command is noted in calls.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" && printf '## What happens now\nIt breaks.\n' > "$M/b.md" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# hook <command>: foreman.sh filing's stdout for the command as the Foreman's PreToolUse hook sees it (Claude Code reads
# the decision from stdout alone); its stderr goes to $T/err. HOOK_SH, set by a case, runs in place of foreman.sh.
hook() { (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | CONVEYOR_FOREMAN=1 bash "${HOOK_SH:-$SRC/foreman.sh}" filing 2>"$T/err"); }
# allowed <command>: the hook prints nothing for it, on stdout or stderr, and asks no record to hold new issues: it files none.
allowed() {
  out=$(hook "$1")
  [ -z "$out" ] && [ ! -s "$T/err" ] && [ ! -e "$T/calls" ] || fail "a command that files no issue was refused or held; command: $1; output: $out; stderr: $(cat "$T/err" 2>/dev/null); calls: $(cat "$T/calls" 2>/dev/null)"
}
# filing <command>: the hook still reads it as a filing: refused (b.md has no Cause section and no Benefit line) or held.
# Bug caught: any diagnostic on stderr, a deny on stderr (review F2) or any control call passed as a refusal or a
# hold; only a PreToolUse deny on a line of its own on stdout, or the call that sets alpha's new issues to start held, counts.
filing() {
  out=$(hook "$1")
  printf '%s\n' "$out" | jq -Rne '[inputs | fromjson? | select(.hookSpecificOutput.permissionDecision == "deny")] != []' > /dev/null 2>&1 \
    || grep -qx 'alpha control start held' "$T/calls" 2>/dev/null \
    || fail "a command that files an issue was neither refused nor held; command: $1; output: $out; stderr: $(cat "$T/err" 2>/dev/null); calls: $(cat "$T/calls" 2>/dev/null)"
  rm -f "$T/calls"
}

# D1: `gh issue edit` with a body file that has no Benefit line, alone and in the issue's chain, edits an issue: allowed.
t_edit() {
case_ edit
allowed 'gh issue edit 5 -R o/n --body-file b.md'
allowed 'for n in 5 6; do gh issue edit $n -R o/n --body-file b.md; done; gh api -X PATCH repos/o/n/issues/comments/9 -F body=@b.md'
}

# D2: a PATCH of a comment, a PATCH of one issue and reads of the comments list (also with the project in a variable)
# file nothing, whatever method or body file they carry. A post to the issues list, also with the project in a
# variable, and one with its body read from a file, still files one.
t_api() {
case_ api
allowed 'gh api -X PATCH repos/o/n/issues/comments/9 -F body=@b.md'
allowed "gh api 'repos/o/n/issues/comments?per_page=100' --paginate"
allowed 'gh api "repos/$R/issues/comments?per_page=100" --paginate'
allowed 'gh api repos/o/n/issues/7 -X PATCH -F body=@b.md'
allowed 'gh api "repos/$R/issues?state=open" --paginate'
filing 'gh api repos/o/n/issues -F body=@b.md'
filing 'gh api "repos/$R/issues" -f title=x'
filing 'gh api -X POST repos/o/n/issues -F body=@b.md'
filing 'gh api $EP --paginate'
# An unquoted expansion in the endpoint can split into field words (`-f title=x`), which make gh api post: the read
# and one-issue exceptions keep a filing check for it (review E1).
filing 'gh api repos/o/n/x$X --paginate'
filing 'gh api repos/$R/issues/comments'
filing 'gh api "repos/$(echo o/n)/issues/comments"'
# Bug caught (follow-up F1 of #2034): a variable in double quotes stays one word but can hold a query delimiter, so
# with R='o/n/issues?x=' this posts to the issues list; a `..` after the issue does the same.
filing 'gh api -X POST "repos/$R/issues/comments" -F body=@b.md'
filing 'gh api -X POST repos/o/n/issues/7/.. -F body=@b.md'
# Bug caught (review E1): gh's `{owner}` and `{repo}` placeholders, which gh fills with the current repository, were
# no names of the one-issue path, so an edit that used them was refused as a filing.
allowed 'gh api -X PATCH repos/{owner}/{repo}/issues/7 -F body=@b.md'
filing 'gh api repos/o/n/issues/7 -f body=x; gh api repos/o/n/issues --input b.json'
}

# A gh api write to a repository path with no issues part (environment settings, #2886) files no issue: allowed. Bug
# caught: any `gh api` with `--input` was read as a filing, so the Foreman could not set an environment's protection
# rules. A post to the issues list, the import list or a path that `..` takes back to it still files one.
t_settings() {
case_ settings
allowed "gh api -X PUT repos/o/n/environments/production --input b.json --jq '.name'"
allowed 'gh api -X POST repos/o/n/environments/production/deployment-branch-policies -f name=main'
filing 'gh api -X POST repos/o/n/issues -f title=x'
filing 'gh api -X POST repos/o/n/import/issues --input b.json'
filing 'gh api -X POST repos/o/n/environments/../issues --input b.json'
filing 'gh api -X PUT repos/o/n/environments/production --input b.json; gh api repos/o/n/issues --input b.json'
# Bug caught (follow-up F1 of #2886): a redirection is no flag, so a settings write that sends its errors to a file
# was refused as a filing. A redirection adds no argument; one to an expansion is still not read as a plain word.
allowed 'gh api -X PUT repos/o/n/environments/production --input b.json 2>err'
allowed 'gh api -X PUT repos/o/n/environments/production --input b.json >out 2>&1'
filing 'gh api -X PUT repos/o/n/issues --input b.json 2>err'
# Bug caught (follow-up F2 of #2886): an unquoted expansion, brace list or glob in a flag value splits into more words;
# with M='POST repos/o/n/issues -f title=x --jq' the written path becomes the jq expression and gh posts an issue.
filing 'gh api -X $M repos/o/n/environments/production'
filing 'gh api -X `cat m` repos/o/n/environments/production'
filing 'gh api -X {POST,repos/o/n/issues} repos/o/n/environments/production'
filing 'gh api -X $M repos/o/n/issues/7'
# Bug caught (follow-up F1 of the review of #2886): with a file repos/o/n/issues in the folder, bash makes issue[s] or
# issue{s,} into the issues path, but the filing test read only a written-out `issues`, so these posts to the issues
# list ran. The hook reads no file, so a glob counts whether or not a file matches. A brace in quotes, and gh's
# {owner} with no comma, are text: that read still runs. The `[` in the quoted --jq of the graphql read below, and
# the quoted brace list `'{name,color}'` (a `{` with a `,`, which out of quotes files), fail if the glob check stops
# masking quotes, for globs and for brace lists.
filing 'gh api -X {POST,repos/o/n/issue[s],-f,title=x,--jq} repos/o/n/environments/production'
filing 'gh api -X POST repos/o/n/issue[s] -f title=x'
filing 'gh api -X POST repos/o/n/issue{s,} -f title=x'
# Bug caught (follow-up F1 of the review of #2886): the read exception took a bare brace list as a GET endpoint or a
# GET flag value and dropped the command before the glob check ran; bash splits each list into words that add
# `-f title=x`, so gh posts to the issues list.
filing 'gh api {repos/o/n/issues,-f,title=x}'
filing 'gh api -H {a:b,-f,title=x} repos/o/n/issues'
allowed "gh api graphql -F owner={owner} -f query='{ repository(owner: \"o\", name: \"n\") { labels(first: 1) { nodes { name } } } }' --jq '.data[0]'"
allowed "gh api repos/o/n/labels --jq '{name,color}'"
}

# D3: filing words in a search's quoted pattern are text, not a command; a filing after the search, or in a command
# substitution in its double-quoted pattern, still files.
t_search() {
case_ search
allowed "rg -n 'gh_write|gh issue create' some/file"
allowed 'grep -q "gh issue create" some/file && echo found'
filing "rg -n 'x' some/file; gh issue create --title y --body-file b.md"
filing 'grep "$(gh issue create --title y --body-file b.md)" some/file'
filing "bash -c 'gh issue create --title y --body-file b.md'"
}

# #2117: an edit of a comment with an inline body that holds a code span, a `$`, a `;` and a new line files no issue.
# Bug caught: a gh api flag value with a space was not read, and the command was cut at the `;` and the new line in
# the quote, so the backtick or `$` in the body was taken for an expansion and the edit was refused as an issue with
# no Benefit line. A post of the same body to the issues list is still refused for its missing Benefit line.
t_comment() {
case_ comment
allowed "gh api -X PATCH repos/o/n/issues/comments/9 -f body='The \`Depends\` line let #2057 build; it costs \$5.
It stays.'"
allowed "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"Depends on #2056; it stays.\""
# Bug caught (follow-up F1 of #2117): a backslash in a double-quoted body was not read, so an escaped code span or `$`,
# which bash sends as text, was taken for an expansion and the edit was refused for a missing Benefit line.
allowed "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"The \\\`Depends\\\` line costs \\\$5.\""
# An escaped backslash ends its escape: the `$(` after it still runs, so the command still files.
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"\\\\\$(gh issue create -t y --body-file b.md)\""
# Bug caught (review E1): the hook decodes %5C to a backslash, which bash does not, so the `$(` after it was read as
# escaped text and the edit was let through while bash runs the filing in it.
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"%5C\$(gh issue create -t y --body-file b.md)\""
# Bug caught (review E1 again): a \ before the %5C, which bash keeps as text, paired with the backslashes the hook
# decoded it to, so the last of them was read as escaping the `$(`; a \x5c after a \ did the same.
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"\\%5C\$(gh issue create -t y --body-file b.md)\""
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"\\\\x5c\$(gh issue create -t y --body-file b.md)\""
# Bug caught: a %27 on each side was decoded to single quotes, so the `$(` between them was read as quoted text.
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=%27\$(gh issue create -t y --body-file b.md)%27"
# Bug caught: a %22 on each side was decoded to double quotes, so the `;` between them was read as quoted text.
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=%22; gh issue create -t y --body-file b.md; x=%22"
# Bug caught: a \x24 or a ` was decoded to a $ or a backtick, so text that bash sends as it is was read as a
# command substitution that files, and the edit was refused.
allowed "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"\\x24(gh issue create -t y --body-file b.md)\""
allowed "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"\\u0060gh issue create -t y --body-file b.md\\u0060\""
# The same text in a post to the issues list is still a filing: the Foreman's filing hook reads only gh issue create
# (pylib/foreman/filing_cause.py filing_shape), so it is refused as a command the hook does not read.
local c="gh api repos/o/n/issues -f title=x -f body='The \`Depends\` line let #2057 build; it costs \$5.'"
out=$(hook "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("not gh issue create (gh api"))' <<<"$out" >/dev/null \
  || fail "a post to the issues list was not refused as a filing command the hook does not read; command: $c; output: $out"
# A command substitution in a double-quoted body runs, and a `;` after the quote ends the edit: both still file.
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"\$(gh issue create -t y --body-file b.md)\""
filing "gh api -X PATCH repos/o/n/issues/comments/9 -f body=\"it's\"; gh issue create -t y --body-file b.md; x=\"it's\""
}

# #2177: a curl that sends a body to a host that is not GitHub's, with a header value read from a file through a
# variable, files no issue. Bug caught: any curl with a body and an expansion was read as a possible filing, and the
# hook refused a test request to a local model proxy because it could read no project from it. The same post to
# GitHub's issues list, or a second URL, an unquoted variable or a command substitution beside it, still files.
t_curl() {
case_ curl
local q="'"
allowed "K=\$(cat ~/.config/proxy/master.key); curl -s -X POST -H \"x-goog-api-key: \$K\" -H ${q}Content-Type: application/json${q} -d ${q}{\"contents\":[]}${q} http://127.0.0.1:4000/v1beta/models/m:generateContent"
filing "K=\$(cat ~/.config/proxy/master.key); curl -s -X POST -H \"Authorization: token \$K\" -d ${q}{\"title\":\"x\"}${q} https://api.github.com/repos/o/n/issues"
filing "curl -s -H \"a: \$K\" -d @b.json https://ghe.example.com/api/v3/repos/o/n/issues"
filing "curl -s -H \"a: \$K\" -d x http://127.0.0.1:4000/x https://api.github.com/repos/o/n/issues"
filing "curl -s -H \$K -d x http://127.0.0.1:4000/x"
filing "curl -s -H \"\$(gh issue create -t y --body-file b.md)\" -d x http://127.0.0.1:4000/x"
# Bug caught (review E1): a bare value with a brace list or a glob was read as one word, but bash makes a second URL
# of it, so the body went to the issues list unheld.
filing "curl -s -H \"a: \$K\" -H x{,https://api.github.com/repos/o/n/issues} -d ${q}{}${q} http://127.0.0.1:4000/x"
filing "curl -s -H \"a: \$K\" -d x -o x* http://127.0.0.1:4000/x"
# Bug caught (review E4): a redirection was read as the -o value, but bash removes it, so curl took the next -H as the
# output file and the GitHub URL after it as a second URL.
filing "curl -s -H \"a: \$K\" -d ${q}{}${q} -o >out -H https://api.github.com/repos/o/n/issues http://127.0.0.1:4000/x"
# Bug caught (review E2): --data-ascii, a body flag curl reads as -d, was not read, so the same request was refused.
allowed "curl -s -H \"x-goog-api-key: \$K\" --data-ascii ${q}{\"contents\":[]}${q} http://127.0.0.1:4000/v1/x"
# Bug caught (review E5): a body flag last in a group of short flags (-fsSd) was not read, so the request was refused.
allowed "curl -fsSd ${q}{\"contents\":[]}${q} -H \"x-goog-api-key: \$K\" http://127.0.0.1:4000/v1/x"
# Bug caught (follow-up F1): a %20 (or %09) at the end of a bare -H value was decoded as a space, so the GitHub URL
# after it was read as the value of a -o in that word; bash keeps %20-o in the header value, so curl posted to both
# URLs. The strict read (foreman.sh filed) decoded it the same way. A %20 in a quoted header value is still one word.
local c
for c in "curl -s -X POST -H \"a: \$K\" -Hx:y%20-o https://api.github.com/repos/o/n/issues -d ${q}{\"title\":\"x\"}${q} http://127.0.0.1:4000/x" \
  "curl -s -X POST -H \"a: \$K\" -Hx:y%09-o https://api.github.com/repos/o/n/issues -d ${q}{\"title\":\"x\"}${q} http://127.0.0.1:4000/x"; do
  filing "$c"
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e --arg strict 1 -f "$SRC/files.jq" >/dev/null \
    || fail "the strict read (foreman.sh filed) did not read a filing; command: $c"
done
# The $K makes the command a filing unless kept_tokens drops it, so this fails if the %20 in the quoted value keeps it.
allowed "curl -s -H \"x-goog-api-key: a%20\$K\" -d ${q}{}${q} http://127.0.0.1:4000/v1/x"
# Bug caught: a GET with its data in the query (-G, also in a group of short flags, or --get) was read as a post to
# the issues list, so a read of open issues set new issues to start held. A -G that is a header's value is no flag:
# curl posts the -d body, and that still files.
allowed "curl -fsSG https://api.github.com/repos/o/n/issues -d state=open"
allowed "curl https://api.github.com/repos/o/n/issues --get --data-urlencode ${q}q=a b${q}"
filing "curl -H -G https://api.github.com/repos/o/n/issues -d title=x"
}

# Bug caught (#3981): `curl -K -` piped from a literal `printf` or `echo` with safe config directives (no `url`,
# `config` or `next` line) to a non-GitHub host was refused as a filing, and a `curl` to a computed address gave a
# generic "command list (;)" refusal that did not name the curl part.
t_curl_cfg() {
case_ curl_cfg
local q="'" c
local k1="printf 'header = \"Authorization: Bearer %s\"\\n' \"\$K\" | curl -sS -K - https://api.resend.com/webhooks | jq '...'"
allowed "$k1"
allowed "echo start; $k1; echo end"
allowed "echo 'header = \"Authorization: Bearer abc\"' | curl -sS -K - https://api.resend.com/webhooks"
allowed "echo \"header = \\\"Authorization: Bearer \$K\\\"\" | curl -sS -K - https://api.resend.com/webhooks"
allowed "printf 'header = \"x: %s\"\\n' \"\$K\" | curl -sS --config=- https://api.resend.com/webhooks"
allowed "printf 'header = \"x: %s\"\\n' \"\$K\" | curl -sSK- https://api.resend.com/webhooks"
jq -cn --arg c "$k1" '{tool_input: {command: $c}}' | jq -e --arg strict 1 -f "$SRC/files.jq" >/dev/null \
  && fail "the strict read (foreman.sh filed) read a safe curl -K - pipe as a filing; command: $k1"
# `curl -K` with a GitHub url line, an unreadable config or a non-pipe link stays a filing.
for c in \
  "curl -sS -K - https://api.resend.com/webhooks" \
  "curl -sS -K /tmp/c https://api.resend.com/webhooks" \
  "printf 'url = \"https://api.github.com/repos/o/n/issues\"\\n' | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: 1\"\\nurl = \"https://api.github.com/repos/o/n/issues\"\\n' | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'config = \"/tmp/x\"\\n' | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: 1\"\\nnext\\nurl = \"https://api.github.com/repos/o/n/issues\"\\n' | curl -sS -K - https://api.resend.com/webhooks" \
  "printf '%s\\n' \"url = https://api.github.com/repos/o/n/issues\" | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: %b\"\\n' \"\$K\" | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: 1\"\\012url = \"https://api.github.com/repos/o/n/issues\"\\n' | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: 1\"%0aurl = \"https://api.github.com/repos/o/n/issues\"\\n' | curl -sS -K - https://api.resend.com/webhooks" \
  "echo -e 'header = \"x: 1\"\\nurl = \"https://api.github.com/repos/o/n/issues\"' | curl -sS -K - https://api.resend.com/webhooks" \
  "cat cfg | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: %s\"\\n' \"\$K\"; curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: %s\"\\n' \"\$K\" || curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: %s\"\\n' \"\$K\" | cat | curl -sS -K - https://api.resend.com/webhooks" \
  "printf 'header = \"x: %s\"\\n' \"\$K\" | curl -sS -K - https://api.github.com/repos/o/n/issues" \
  "printf 'header = \"x: %s\"\\n' \"\$K\" | curl -sS -K - -K /tmp/x https://api.resend.com/webhooks" \
  "printf 'header = \"x: %s\"\\n' \"\$K\" | curl -sS -K - https://api.resend.com/webhooks; gh issue create --title x --body-file b.md"; do
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e -f "$SRC/files.jq" >/dev/null \
    || fail "files.jq dropped a curl -K command it must refuse; command: $c"
done
# Bug caught (follow-up F1 of #3981): line-continuation stripping ran after decoded, turning \\x0a, \\u000a or \\%0a
# into a backslash+newline that collapsed a url line into a # comment, and also stripped single-quoted \<LF>.
for c in \
  'printf "# key\\x0aurl = \"https://api.github.com/repos/o/n/issues\"\\ndata = \"{}\"\\n" | curl -sS -K - https://api.resend.com/webhooks' \
  'printf "# key\\u000aurl = \"https://api.github.com/repos/o/n/issues\"\\ndata = \"{}\"\\n" | curl -sS -K - https://api.resend.com/webhooks' \
  'printf "# key\\%0aurl = \"https://api.github.com/repos/o/n/issues\"\\ndata = \"{}\"\\n" | curl -sS -K - https://api.resend.com/webhooks' \
  $'printf \'# key\\\nurl = "https://api.github.com/repos/o/n/issues"\' | curl -sS -K - https://api.resend.com/webhooks'; do
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e -f "$SRC/files.jq" >/dev/null \
    || fail "files.jq dropped a curl -K command with escaped newline; command: $c"
done
# End-to-end hook check: Case 2 is refused with a message quoting the curl part and saying its address is computed.
local k2="curl -s -m 20 -X POST \"\$(cat \$D/sink.url)\" -d ${q}{\"t\":1}${q}"
for c in "$k2" "echo setup; $k2"; do
  out=$(hook "$c")
  jq -e --arg p "$k2" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains($p) and contains("address is computed"))' <<<"$out" >/dev/null \
    || fail "computed-address curl was not refused naming the curl part and computed address; command: $c; output: $out"
done
# A real filing in a command list keeps its existing refusal.
c="echo hi; gh issue create --title x --body-file b.md"
out=$(hook "$c")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("has a command list (;)"))' <<<"$out" >/dev/null \
  || fail "a real filing in a command list did not keep its existing refusal; command: $c; output: $out"
# Bug caught (follow-up F2 of #3981): kept_filing and cmd_why omitted decode_sep for issues_re, curl_k_re,
# wget_cfg_re, curl/wget writes and expand_re, so \x3b hid curl filings and broke cmd_why.
for c in \
  "bash -c \$${q}curl -d @b.json https://api.github.com/repos/o/n/issues\\x3btrue${q}" \
  "bash -c \$${q}cd /tmp\\x3bcurl -K c${q}" \
  "curl%3b -d x \$U"; do
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e -f "$SRC/files.jq" >/dev/null \
    || fail "files.jq dropped a curl command with an encoded delimiter; command: $c"
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e --arg why 1 -f "$SRC/files.jq" | jq -e '.kind == "other"' >/dev/null \
    || fail "files.jq --arg why 1 gave no reason for a curl command with an encoded delimiter; command: $c"
done
for c in \
  "bash -c \$${q}curl -d @b.json https://api.github.com/repos/o/n/issues\\x3btrue${q}" \
  'cd /tmp\x3bcurl -K c'; do
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e --arg strict 1 -f "$SRC/files.jq" >/dev/null \
    || fail "the strict read dropped a curl command with an encoded delimiter; command: $c"
done
}

# Bug caught (#3981): `foreman check-issue` matched `\bissue ... $f.md` after the hyphen in `check-issue`, so the draft
# check in a loop was refused as a filing. It files nothing in any shape, unless its args hold a substitution or heredoc.
t_checkissue() {
case_ checkissue
local c ci='foreman.sh ask alpha-platform foreman check-issue /tmp/iss/$f.md --kind fix 2>&1 | head -5'
allowed "$ci"
allowed "for f in a b; do $ci; done"
allowed "out=\"\$($ci)\""
allowed 'out="$(foreman check-issue /tmp/iss/$f.md --kind fix)"'
allowed 'conveyor.sh foreman check-issue /tmp/iss/$f.md --kind fix'
allowed 'S=/tmp/x; bash conveyor/conveyor.sh foreman check-issue $S/a.md --kind fix'
allowed 'S=/tmp/x; bash conveyor/foreman/foreman.sh ask alpha foreman check-issue $S/a.md --kind fix'
allowed 'bash /opt/conveyor/foreman.sh ask alpha foreman check-issue "$f" --kind fix'
allowed 'foreman check-issue /tmp/iss/$f.md --kind fix'
# Bug caught (follow-ups of #3981: F1, F2, F3, F4): # comments and $'...' quotes broke quote pairing in qtokens/args_unsafe/scan,
# bare ( inside ${...} pushed c above P so # hid the rest of the line, decoded %0a must not end a comment before qtokens,
# and checkissue_ok ignored commands after the closing `)` of `out=$(...)` or `out="$(...)"`.
for c in \
  'S=/tmp/x; bash conveyor/conveyor.sh foreman check-issue $S/a.md --kind fix; gh issue create --title "$T"' \
  'S=/tmp/x; bash conveyor/foreman/foreman.sh ask alpha foreman check-issue $S/a.md --kind fix; gh issue create --title "$T"' \
  'foreman.sh ask alpha foreman check-issue "$(gh issue create --title x --body-file b.md)"' \
  'foreman.sh ask alpha foreman check-issue <(gh issue create --title x --body-file b.md)' \
  $'foreman.sh ask alpha foreman check-issue <<EOF\n$(gh issue create --title x --body-file b.md)\nEOF' \
  'foreman.sh ask alpha foreman check-issue /tmp/a.md && gh issue create --title x --body-file b.md' \
  $'foreman check-issue b.md # it\'s a draft\ngh issue create --title \'x\' --body-file b.md' \
  $'foreman check-issue b.md # %0aforeman check-issue \'\ngh issue create --title it\\\'s --body-file b.md' \
  'foreman check-issue ${x:- ( # } ; gh issue create --title x --body-file b.md' \
  'foreman check-issue ${x:- (( # } ; gh issue create --title x --body-file b.md' \
  'foreman check-issue ${x:- $((1+2)) # } ; gh issue create --title x --body-file b.md' \
  "foreman check-issue \$'\\'' \$(gh issue create --title x --body-file b.md) \$'\\''" \
  'out=$(foreman check-issue a.md) gh issue create --title x --body-file b.md' \
  'out=$(foreman check-issue a.md) "gh issue create"' \
  'out="$(foreman check-issue a.md)" gh issue create --title x --body-file b.md' \
  'out="$(foreman check-issue a.md 2>&1 | gh issue create --title x --body-file b.md)"' \
  'out="$(foreman check-issue a.md; gh issue create --title x --body-file b.md)"' \
  'out="$(foreman check-issue a.md) $(gh issue create --title x --body-file b.md)"'; do
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e -f "$SRC/files.jq" >/dev/null \
    || fail "files.jq dropped a check-issue command with a filing or substitution; command: $c"
done
# The strict read (foreman.sh filed) catches F1 (bare ( inside ${...}), F2b ($'\''...), F3 (%0a in comment and command after closing paren) too.
for c in \
  $'foreman check-issue b.md # it\'s a draft\ngh issue create --title \'x\' --body-file b.md' \
  $'foreman check-issue b.md # %0aforeman check-issue \'\ngh issue create --title it\\\'s --body-file b.md' \
  'foreman check-issue ${x:- ( # } ; gh issue create --title x --body-file b.md' \
  'foreman check-issue ${x:- (( # } ; gh issue create --title x --body-file b.md' \
  'foreman check-issue ${x:- $((1+2)) # } ; gh issue create --title x --body-file b.md' \
  "foreman check-issue \$'\\'' \$(gh issue create --title x --body-file b.md) \$'\\''" \
  'out=$(foreman check-issue a.md) gh issue create --title x --body-file b.md' \
  'out="$(foreman check-issue a.md)" gh issue create --title x --body-file b.md' \
  'out="$(foreman check-issue a.md; gh issue create --title x --body-file b.md)"'; do
  jq -cn --arg c "$c" '{tool_input: {command: $c}}' | jq -e --arg strict 1 -f "$SRC/files.jq" >/dev/null \
    || fail "the strict read dropped a check-issue command with a filing; command: $c"
done
}

# Bug caught: the strict read (foreman.sh filed) read each line of a quoted here-document fed to cat as a command, so
# an example of a filing shown to the owner, which files nothing, made filed tell the Foreman to hold the issues it
# filed. A here-document that bash runs (bash <<'EOF', cat piped to bash) or a line after its end still files.
t_heredoc() {
case_ heredoc
local c ex=$'\nHere\'s an example:\ngh api repos/o/n/issues -f title=a --jq .number\nEOF'
strict() { jq -cn --arg c "$1" '{tool_input: {command: $c}}' | jq -e --arg strict 1 -f "$SRC/files.jq" >/dev/null; }
# Printed examples and non-shell input triggered the hook. A shell or substitution can run the same words.
# An unpiped group or a missed fi) used to make ordinary examples look executable.
for c in "echo 'gh issue create'" 'printf "%s\n" "gh issue create" | cat' \
  $'if [ -f b.md ]; then\necho \'next: gh issue create\'\nfi' \
  $'for x in a; do\ncat > b.md <<\'EOF\'\ngh issue create\nEOF\ndone' \
  $'for x in a; do cat > b.md <<\'EOF\'\ngh issue create --title x --body-file b.md\nEOF\ndone' \
  $'if [ -f a ]; then cat > b.md <<\'EOF\'\ngh issue create --title x --body-file b.md\nEOF\nfi' \
  $'N=$(if [ -f a ]; then echo 1; else echo 2; fi)\ncat > b.md <<\'EOF\'\ngh issue create\nEOF' \
  $'cat > "$TMPDIR/b.md" <<\'EOF\'\ngh issue create\nEOF' \
  $'cd x && cat > b.md <<\'EOF\'\ngh issue create\nEOF' \
  $'mkdir -p d\ncat > d/b.md <<\'EOF\'\ngh issue create\nEOF' \
  $'cat > a.md <<\'EOF\'\ntext\nEOF\ncat > b.md <<\'EOF\'\ngh issue create\nEOF' \
  $'git commit -m "$(cat <<\'EOF\'\nfix: stop gh issue create refusals\nEOF\n)"' \
  $'git commit -m "$(cat <<\'EOF\'\ngh issue create\nEOF\n)" && git status' \
  $'tee out <<\'EOF\'\n$(gh issue create)\nEOF' \
  $'foreman.sh ask alpha foreman check-issue <<EOF\ngh issue create --title x --body-file b.md\nEOF' \
  $'python3 - <<\'PY\'\nwith open("a.txt") as f:\n    s = f.read()\ns = s.replace("issue $x", "y")\nPY' \
  $'python3 - <<\"PY\"\ns = "issue $x"\nPY' \
  $'python3 - <<\\PY\ns = "issue $x"\nPY' \
  $'python3 - "$F" <<\'PY\'\ns = "issue $x"\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["gh", "issue", "list"])\nPY'; do
  allowed "$c"
  strict "$c"
  [ "$?" = 1 ] || fail "strict did not return false for text; command: $c"
done
# Bug caught (#4688): textdoc dropped every non-shell heredoc body, letting quoted python3 heredocs run gh issue create
# (via os.system or subprocess.run argv lists) or hit a tracker endpoint without triggering the filing hook.
for c in \
  $'python3 - <<\'PY\'\nimport os\nos.system("gh issue create --title x")\nPY' \
  $'G=gh\npython3 - <<PY\nimport os\nos.system("$G issue create --title x")\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["gh", "issue", "create", "--title", "x"])\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["gh", "-R", "o/n", "issue", "create", "--title", "x"])\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["gh", "issue", "-R", "o/n", "create", "--title", "x"])\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run([\n  "gh",\n  "issue",\n  "create",\n  "--title", "x",\n])\nPY' \
  $'python3 - <<\'PY\'\nimport urllib.request\nurllib.request.urlopen("https://api.github.com/repos/o/n/issues")\nPY' \
  $'python3 - <<\'PY\'\n# conveyor.sh\ns = "issue $x"\nPY' \
  $'python3 - <<\'PY\'\n# foreman.sh\ns = "issue $x"\nPY' \
  $'python3 - <<\'PY\'\n# research-file\ns = "issue $x"\nPY' \
  $'python3 - <<\'PY\'\ns = "issue $x"\nPY\ngh issue create --title x'; do
  filing "$c"
done
for c in \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["gh", "issue", "create", "--title", "x"])\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run(["gh", "issue", "-R", "o/n", "create", "--title", "x"])\nPY' \
  $'python3 - <<\'PY\'\nimport subprocess\nsubprocess.run([\n  "gh",\n  "issue",\n  "create",\n  "--title", "x",\n])\nPY' \
  $'python3 - <<\'PY\'\nimport urllib.request\nurllib.request.urlopen("https://api.github.com/repos/o/n/issues")\nPY' \
  $'python3 - <<\'PY\'\ns = "issue $x"\nPY\ngh issue create --title x'; do
  strict "$c" || fail "strict missed a python3 heredoc filing; command: $c"
done
c="bash -c 'gh issue create'"
strict "$c" || fail "strict missed a shell script; command: $c"
# A comment inside eval must end with the script, before the next filing.
c='eval "echo #"; gh issue create'
strict "$c" || fail "a script comment hid a later filing; command: $c"
c='echo $(bash -c "gh issue create")'
strict "$c" || fail "strict missed a script in a substitution; command: $c"
# Remote shells, stdin scripts and compound pipelines can run the example even after a separator.
for c in "ssh host" "source /dev/stdin" ". /dev/stdin"; do
  c+=$' <<\'EOF\'\ngh issue create\nEOF'
  filing "$c"
  strict "$c" || fail "strict missed a shell reading stdin; command: $c"
done
# A separator hid the enclosing runner. A quoted redirect also hid the filing after the closing quote.
local file='gh issue create --title x --body-file b.md'
# Function and time prefixes hid the group whose output goes to bash.
for c in "eval 'gh issue create'" 'echo "$(gh issue create)"' "printf '%s' 'gh issue create' | cat | bash" \
  "f() { cd x; echo '$file'; }; f | bash" "time { cd x; echo '$file'; } | bash" \
  $'f() {\ncat <<\'EOF\'\n'"$file"$'\nEOF\n}; f | bash' \
  $'while read -r l; do eval "$l"; done <<\'EOF\'\n'"$file"$'\nEOF' \
  $'{\ncat <<\'EOF\'\n'"$file"$'\nEOF\n} | bash' \
  $'eval "$(\ncat <<\'EOF\'\n'"$file"$'\nEOF\n)"' \
  $'echo \'\ncat <<"EOF"\n\'; '"$file" \
  $'git commit -m \'\ncat <<"EOF"\n\'; '"$file" \
  $'git commit -m "$(cat <<\'EOF\'\ntext\nEOF\n)" && echo \'\ncat <<"true"\n\'; '"$file"$'\ntrue' \
  "while true; do :; echo 'gh issue create'; done | bash" \
  "if true; then :; echo 'gh issue create'; fi | bash" \
  "{ cd x; echo '$file'; } | bash" "{ cd x; printf '%s' '$file'; } | bash" \
  "bash <(true; echo 'gh issue create')" \
  "eval \$(true; echo 'gh issue create')" \
  "echo 'gh issue create' | ssh host" "echo 'issue create' | xargs gh" \
  'echo "gh issue create" | while read -r l; do eval "$l"; done' \
  "printf 'gh issue create' | { cat; } | bash" $'echo "gh issue create" | \nbash' \
  $'sh <<EOF\ngh issue create\nEOF' $'tee out <<EOF\n$(gh issue create)\nEOF' \
  $'cat <<EOF | bash\ngh issue create\nEOF' $'tee out <<EOF\ntext\nEOF\ngh issue create'; do
  filing "$c"
  strict "$c" || fail "strict missed an executable filing; command: $c"
done
strict "cat <<'EOF' >/dev/null$ex" && fail "the strict read read a filing in a cat here-document; command: cat <<'EOF' >/dev/null$ex"
# Bug caught (self-heals list): textdoc took only a single-quoted word, so a "EOF" one was read as a filing.
strict "cat <<\"EOF\"$ex" && fail "the strict read read a filing in a cat here-document with a double-quoted word; command: cat <<\"EOF\"$ex"
for c in "bash <<'EOF'$ex" "cat <<'EOF' | bash$ex" $'cat <<\'EOF\'\nx\nEOF\ngh api repos/o/n/issues -f title=a'; do
  strict "$c" || fail "the strict read read no filing; command: $c"
done
}

# Review F2: a deny written to stderr refuses nothing, as Claude Code reads a PreToolUse decision from stdout alone.
# Bug caught: hook() merged stderr into stdout, so a filing hook whose deny() wrote to stderr still passed filing().
# A wrapper sends the real hook's stdout to stderr, as such a deny() would; the command is one the curl case files.
t_stderr() {
case_ stderr
local c="curl -s -H \"a: \$K\" -d @b.json https://ghe.example.com/api/v3/repos/o/n/issues"
printf '%s\n' '#!/usr/bin/env bash' "exec bash $(printf %q "$SRC/foreman.sh") \"\$@\" >&2" > "$T/stderr-hook.sh" || fail "the wrapper was not made"
(HOOK_SH=$T/stderr-hook.sh; filing "$c") 2>/dev/null && fail "a deny on stderr passed as a refusal; command: $c; stderr: $(cat "$T/err" 2>/dev/null)"
grep -qF '"permissionDecision":"deny"' "$T/err" || fail "the hook gave no deny on stderr, so the case proves nothing; command: $c; stderr: $(cat "$T/err" 2>/dev/null); calls: $(cat "$T/calls" 2>/dev/null)"
}

cases=(edit api settings search comment curl curl_cfg checkissue heredoc stderr)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
times > "$B/cpu"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
times >> "$B/cpu"
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
# Bug caught (#3096): the `# timeout:` limit is wall time, but the cases' hook calls (two Python starts each) cost some
# 25 CPU seconds, so at a limit of 60 a loaded Test step ran the file past it at random (exit 124). The CPU time
# of the cases, all waited for above, does not change with load: it must stay within a quarter of the file's limit
# (read as the runner reads it, FILELIMIT in lib/testrun.sh), so a file that grows near its limit fails on every run.
# The CPU time is the runner's own reading of two `times` outputs (case_cpu in tests/lib.sh). Its failures print
# `FAIL: `, the line of a file that names no case (testfails, lib/testrun.sh), so a rerun runs the whole file: a
# `FAIL [<name>]: ` line would queue a case this file does not have.
eval "$(sed -n '/^FILELIMIT=/p' "$SRC/../lib/testrun.sh")"
eval "$(sed -n '/^case_cpu() {/,/^}/p' "$SRC/../tests/lib.sh")"
lim=$(awk "${FILELIMIT:-}" "$SRC/files.test.sh")
[[ $lim =~ ^[1-9][0-9]*$ ]] || { echo "FAIL: files.test.sh:no time limit was read from the file's # timeout: line (FILELIMIT, lib/testrun.sh): '$lim'" >&2; exit 1; }
CASE_CPU=''; case_cpu "$B/cpu" || { echo "FAIL: files.test.sh:times gave no children's CPU time (case_cpu, tests/lib.sh): $(cat "$B/cpu")" >&2; exit 1; }
ms=$CASE_CPU
[ $((ms * 4)) -le $((lim * 1000)) ] \
  || { echo "FAIL: files.test.sh:the cases took ${ms} ms of CPU, over a quarter of the file's limit of ${lim} s, so a loaded run can pass that limit: raise the # timeout: line, or make the cases cheaper" >&2; exit 1; }
echo "ok [files]"
