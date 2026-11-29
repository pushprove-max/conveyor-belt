#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing, filing-cause.sh filing_read) reads a relative body file from the folder
# the command runs in: the hook input's cwd, moved by each `cd` in the command before the file is named (cd_dir).
# Bug caught: the hook read a relative `body.md` from its own folder, so after `cd /tmp/order && ... "$(cat body.md)"`
# it checked a different file than the one the command filed, and an issue with no `## Cause` section got through.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha and a host file naming it; in the hook's folder ($M) a body.md with a Cause section, in
# $O (the folder a command changes to) a body.md with only a Benefit line.
case_() {
  T=$B/$1 M=$B/$1/alpha O=$B/$1/order CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" "$O" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '## Cause\nThe cache is stale.\nBenefit: the live case.\n' > "$M/body.md" \
    && printf 'Benefit: the live case.\n' > "$O/body.md" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# hook <command> [<cwd>]: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it, the hook
# run in $M and the input's cwd the given folder (none when not given).
hook() {
  (cd "$M" && jq -cn --arg c "$1" --arg d "${2:-}" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}} + (if $d == "" then {} else {cwd: $d} end)' \
    | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing 2>&1)
}
# refused <command> [<cwd>]: the hook refuses it for its missing Cause section, having read the file: the refusal for a
# body file it cannot read names "## Cause" too, so that one is no proof the command's folder was used.
refused() {
  out=$(hook "$@")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Cause") and (contains("cannot be read") | not))' <<<"$out" >/dev/null \
    || fail "a body with no Cause section in the command's folder was not refused; command: $1; cwd: ${2:-none}; output: $out"
}
# lastonly: 0 when $out is only the Done-when refusal (no_donewhen), the last check, after the Cause check these cases
# are about (filing-donewhen.test.sh checks that one).
lastonly() { jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null; }
# filed <command> [<cwd>]: the hook lets it through with no word, or with lastonly.
filed() { out=$(hook "$@"); [ -z "$out" ] || lastonly || fail "a body with a Cause section in the command's folder was refused; command: $1; cwd: ${2:-none}; output: $out"; }

# The issue's own command: `cd` to a folder whose body.md has no Cause section, then `"$(cat body.md)"`.
# Bug: the `cd` text before a `"$(cat ...)"` word was cut at the word's place in the filing command, not in the whole
# command, so `cd $O && ...` lost the end of its folder and the file was called unreadable, not checked.
t_cdcat() {
case_ cdcat
refused "cd $O && foreman.sh ask alpha testissue conveyor/x.test.sh 'Fix host check' \"\$(cat body.md)\""
refused "cd $O; gh issue create --title x --label bug --body \"\$(< body.md)\""
# A relative cd moves from the folder before it; a cd after the body word does not move it.
refused "cd $T && cd order && gh issue create --title x --label bug --body \"\$(cat body.md)\""
filed "gh issue create --title x --label bug --body \"\$(cat body.md)\"; cd $O"
}
# The input's cwd is the folder the command runs in, though the hook runs elsewhere.
t_cwd() {
case_ cwd
refused "gh issue create --title x --label bug --body-file body.md" "$O"
filed "cd $M && gh issue create --title x --label bug --body-file body.md" "$O"
# Bug (review E1): a `cd` in a title's backquote part runs in a subshell, yet it moved the folder the hook read, both
# for this issue's body file and for the next issue's: $M/body.md was checked while gh filed $O/body.md.
refused "gh issue create --title \"\`true; cd $M; printf x\`\" --label bug --body-file body.md" "$O"
refused "gh issue create --title \"\`true; cd $M; printf x\`\" --label bug --body-file $M/body.md; gh issue create --title b --label bug --body-file body.md" "$O"
# Bug (review E2): such a `cd` made the folder unknown, so a good relative body file in the cwd was refused as unread.
filed "gh issue create --title \"\`true; cd $O; printf x\`\" --label bug --body-file body.md" "$M"
# Bug (review E3): a `cd` in the backquote part that holds the filing command too was skipped, so $M/body.md was
# checked while gh filed $O/body.md; both the `--body-file` and the `"$(cat ...)"` body are read from that folder, and a
# `cd` right after the opening backquote was not seen as a cd at all.
refused "u=\`true; cd $O; gh issue create --repo OWNER/REPO --title x --label bug --body-file body.md\`" "$M"
refused "u=\`cd $O; gh issue create --title x --label bug --body \"\$(cat body.md)\"\`" "$M"
# Bug (self-heal moved up to harm): a backquote part holding a `cd` and two filings is cut into two parts, so the
# first part ends with the backquote still open; that part's cd then moved the folder for a third filing after the
# closing backquote. The hook checked $M/body.md, while Bash files $O/body.md, which has no Cause section.
refused "u=\`cd $M; gh issue create --title a --label bug --body-file $M/body.md; gh issue create --title b --label bug --body-file $M/body.md\`; gh issue create --title c --label bug --body-file body.md" "$O"
# Bug (the same self-heal): an older backquote check made every cd in a still-open part unknown, so the two filings in
# the part, which Bash reads from $M, had their good relative body.md refused as unread.
filed "u=\`cd $M; gh issue create --title a --label bug --body-file body.md; gh issue create --title b --label bug --body-file body.md\`; gh issue create --title c --label bug --body-file $M/body.md" "$O"
# Bug (review E2): a cd in a part nested with escaped backquotes runs in its own subshell, yet the count dropped the
# escaped ones, so the hook read $M/body.md where Bash reads $O/body.md. The folder is unknown: refused as unread.
local c
for c in "u=\`x=\\\`cd $M; pwd\\\`; gh issue create --title x --label bug --body-file body.md\`" \
  "u=\`x=\\\`cd $M; pwd\\\`; gh issue create --title x --label bug --body \"\$(cat body.md)\"\`"; do
  out=$(hook "$c" "$O")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("cannot be read"))' <<<"$out" >/dev/null \
    || fail "a cd in a nested backquote part let its folder's body.md stand in; command: $c; cwd: $O; output: $out"
done
}
# `--body-file` (and its `< file` for `-`) is read from the folder of the `cd` before it.
t_cdfile() {
case_ cdfile
refused "cd $O && gh issue create --title x --label bug --body-file body.md"
refused "cd $O && gh issue create --title x --label bug --body-file - < body.md"
}
# A folder the hook cannot know (a cd to an expansion) leaves a relative body file unread: refused with its name.
t_unknown() {
case_ unknown
out=$(hook "cd \"\$X\" && gh issue create --title x --label bug --body-file body.md")
jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("the body file body.md cannot be read"))' <<<"$out" >/dev/null \
  || fail "a relative body file after a cd to an expansion was not refused as unread; command: cd \"\$X\" && gh issue create --title x --label bug --body-file body.md; output: $out"
}
# Bug (review E1): a `cd` that may not move the shell the command files from (one in a subshell, a pipe, after `||`,
# or after `&&` with a `;` before the filing, so it may be skipped) moved the folder the hook read: `(cd $M) && ...`
# checked $M/body.md while Bash filed $O/body.md. Such a cd leaves the folder unknown, so the relative file is refused.
# Bug (review E1, again): a cd after `;` inside a compound command (`if false; then :; cd $M; fi`, a loop, a `{ }`
# group, a function body) counted as sure to run, though Bash skips it; the last command checks the next part's folder.
# Bug (review E1, third time): each issue's part was read alone, so a filing inside the skipped branch started a part
# after `then`, and its `:; cd $M` moved the folder for the next filing (for a `--body-file` and a `"$(cat ...)"` body).
# Bug (review E2): a `{` touching a redirection (`{>/dev/null :`) was not read as a group, so its cd counted.
# Bug (review E4): a cd after a line break or `;` inside a backquote substitution (``: "`:<newline>cd $M<newline>`"``)
# counted, though it runs in a subshell; the parentheses check saw no backquote.
# Bug (review E4, again): a comment in an earlier backquote part outside a quote (``: `: # note` ``) hid that part's
# closing backquote, so the count before the cd came out even and the cd counted.
t_unsure() {
case_ unsure
local c
for c in "(cd $M) && gh issue create --title x --label bug --body-file body.md" \
  "cd $M | cat; gh issue create --title x --label bug --body-file body.md" \
  "false || cd $M; gh issue create --title x --label bug --body-file body.md" \
  "false && cd $M; gh issue create --title x --label bug --body-file body.md" \
  "if false; then cd $M; fi; gh issue create --title x --label bug --body-file body.md" \
  "if false; then :; cd $M; fi; gh issue create --title x --label bug --body-file body.md" \
  "while false; do :; cd $M; done; gh issue create --title x --label bug --body-file body.md" \
  "false && { :; cd $M; }; gh issue create --title x --label bug --body-file body.md" \
  "f() { :; cd $M; }; gh issue create --title x --label bug --body-file body.md" \
  "gh issue create --title a --label bug --body-file $M/body.md; if false; then :; cd $M; fi; gh issue create --title b --label bug --body-file body.md" \
  "gh issue create --title a --label bug --body-file $M/body.md; if false; then gh issue create --title b --label bug --body-file $M/body.md; :; cd $M; fi; gh issue create --title c --label bug --body-file body.md" \
  "gh issue create --title a --label bug --body-file $M/body.md; if false; then gh issue create --title b --label bug --body-file $M/body.md; :; cd $M; fi; gh issue create --title c --label bug --body \"\$(cat body.md)\"" \
  "false && {>/dev/null :; cd $M; }; gh issue create --title x --label bug --body-file body.md"; do
  # Refused with the folder unknown, never only for the Done-when section: a hook that read $M/body.md passes the Cause
  # check, and $M/body.md has no Done-when section either.
  out=$(hook "$c" "$O")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null && ! lastonly \
    || fail "a cd that may not move the filing shell let its folder's body.md stand in; command: $c; cwd: $O; output: $out"
done
# A cd in a backquote part that closes before the filing leaves the folder known as $O.
for c in ": \"\`:"$'\n'"cd $M"$'\n'"\`\"; gh issue create --title x --label bug --body-file body.md" \
  ": \"\`:; cd $M\`\"; gh issue create --title x --label bug --body \"\$(cat body.md)\"" \
  "gh issue create --title a --label bug --body-file $M/body.md; : \"\`:"$'\n'"cd $M"$'\n'"\`\"; gh issue create --title b --label bug --body-file body.md" \
  ": \`: # note\`"$'\n'": \"\`:"$'\n'"cd $M"$'\n'"\`\"; gh issue create --title x --label bug --body-file body.md" \
  ": \`: # note\`"$'\n'": \"\`:"$'\n'"cd $M"$'\n'"\`\"; gh issue create --title x --label bug --body \"\$(cat body.md)\"" \
  "gh issue create --title a --label bug --body-file $M/body.md; : \`: # note\`"$'\n'": \"\`:"$'\n'"cd $M"$'\n'"\`\"; gh issue create --title b --label bug --body-file body.md"; do
  # The Cause refusal for $O/body.md, not any refusal (review E2): a hook that read $M/body.md passes the Cause check
  # and is refused only for its missing Done-when section.
  refused "$c" "$O"
done
# Bug: the same hidden backquote made the rest of the line a comment, so the hook saw no filing at all and let it run.
refused ": \`: # note\`; gh issue create --title x --label bug --body-file body.md" "$O"
# Bug (review E1): a `#` touching the closing backquote (`` `...`#tag ``) is part of that word, not a comment, but the
# hook read it as one and so saw no filing after it.
refused ": \`: # note\`#tag; gh issue create --title x --label bug --body-file body.md" "$O"
# Bug: an escaped backquote in that comment (`` `: # \` # note` ``) ends no part in Bash, but the hook closed the part
# there and read the second `#` as a comment that hid the filing after the real closing backquote.
refused ": \`: # \\\` # note\`; gh issue create --title x --label bug --body-file body.md" "$O"
# A cd after a backquote substitution that has closed still moves the filing shell: the check counts backquotes.
filed ": \"\`:\`\"; cd $M; gh issue create --title x --label bug --body-file body.md" "$O"
}
# Bug (review E2): body_file's offset counts bytes and the cut counted characters, so after a title of `é` characters
# the cut took in a `cd` after the body file, and the valid local body.md was checked in ../order. Any UTF-8 locale.
t_utf8() {
case_ utf8
local u c
u=$(locale -a 2>/dev/null | grep -im1 'utf-\{0,1\}8$') || u=${LC_ALL:-${LANG:-C}}
c="gh issue create --title $(printf 'é%.0s' {1..40}) --label bug --body-file body.md; cd ../order"
out=$(LC_ALL=$u hook "$c" "$M"); [ -z "$out" ] || lastonly || fail "a cd after the body file moved its folder in $u; command: $c; cwd: $M; output: $out"
}
# A cd in one issue's part moves the folder for the next issue the command files.
t_parts() {
case_ parts
refused "gh issue create --title a --label bug --body-file body.md; cd $O; gh issue create --title b --label bug --body-file body.md"
# Bug (review E3): the text before a part lost the line break it ended in, so a bare `cd` on its own line ran into the
# next filing as `cdgh`, no cd: the hook checked $M/body.md, while Bash goes to $HOME and files $O/body.md.
export HOME=$O
refused $'gh issue create --title a --label bug --body-file body.md\ncd\ngh issue create --title b --label bug --body-file body.md' "$M"
refused $'gh issue create --title a --label bug --body-file body.md\ncd\ngh issue create --title b --label bug --body "$(cat body.md)"' "$M"
}

# Bug (review E2, the same miss for the cd word): `cd>/dev/null $O` was no cd to the hook, and `cd >/dev/null $O` went
# to $HOME, so a body.md with a Cause section in $M or $HOME stood in for $O/body.md, which Bash files. A redirection
# at the cd leaves the folder unknown, so the relative file is refused.
t_redir() {
case_ redir
cp "$M/body.md" "$HOME/body.md" || fail "the fixture was not made"
local c
for c in "cd>/dev/null $O; gh issue create --title x --label bug --body-file body.md" \
  "cd >/dev/null $O; gh issue create --title x --label bug --body-file body.md"; do
  out=$(hook "$c" "$M")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null \
    || fail "a cd with a redirection let another folder's body.md stand in; command: $c; cwd: $M; output: $out"
done
# Bug (self-heal moved up to harm): a redirection after the cd's folder was not read, so `cd $M >/dev/null/out` moved
# the hook to $M, though Bash cannot open /dev/null/out, skips the cd and files $O/body.md, which has no Cause section;
# the same for a `"$(cat ...)"` body and for a later filing in the batch. The folder is unknown, so the relative file
# is refused as unread; a deny for $M/body.md's missing Done-when section alone is the bug.
for c in "cd $M >/dev/null/out; gh issue create --title x --label bug --body-file body.md" \
  "cd $M 2>/dev/null/out; gh issue create --title x --label bug --body-file body.md" \
  "cd $M </dev/null/in; gh issue create --title x --label bug --body-file body.md" \
  "cd $M>/dev/null/out; gh issue create --title x --label bug --body \"\$(cat body.md)\"" \
  "gh issue create --title a --label bug --body-file $M/body.md; cd $M >/dev/null/out; gh issue create --title b --label bug --body-file body.md"; do
  out=$(hook "$c" "$O")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("the body file body.md cannot be read"))' <<<"$out" >/dev/null \
    || fail "a cd that a failed redirection skips let its folder's body.md stand in; command: $c; cwd: $O; output: $out"
done
# A quoted `>` in the folder name is no redirection: the cd still moves the folder.
mkdir -p "$T/a>b" && cp "$O/body.md" "$T/a>b/body.md" || fail "the fixture was not made"
refused "cd '$T/a>b'; gh issue create --title x --label bug --body-file body.md" "$M"
}

cases=(cdcat cwd cdfile unknown unsure utf8 parts redir)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause-cwd]"
