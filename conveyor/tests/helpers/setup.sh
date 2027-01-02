# SPDX-License-Identifier: Apache-2.0
# Case helpers from setup.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/install.sh"

# A sample project with no Conveyor in it, $S, with a CLAUDE.md and an AGENTS.md, on a feature branch, whose origin's default branch is trunk (with no
# refs/remotes/origin/HEAD to say so), beside the code repo ($D, the plugin copy at commit $B), and a gh,
# claude, codex and opencode stubbed in $G: gh's labels are $G/labels, those it created $G/created; it is signed out while
# $G/out is there. Like GitHub, it lists every label (no first page only) and refuses to create one the repo has
# under any case. The case's own host file names a readable terms file. All but the host file is made once per run
# (samplemake, lib.sh template) and copied.
sample() {
  coderepo; samplebase
  cp -a "$FIXTURE.sample/origin.git" "$T/$CASE/origin.git" && git -C "$S" remote set-url origin "$T/$CASE/origin.git" \
    || fail "the sample origin was not made"
  # The plugin's one release, v1.0.0, is the plugin copy's commit $B (gh lists $G/releases).
  git -C "$D" tag v1.0.0 "$B" && git -C "$D" push -q origin v1.0.0 || fail "the plugin's release was not made"
}
# Sample's writable repo, gh stubs, board-venv, releases, host file and empty Claude config dir, without coderepo or origin copy.
samplebase() {
  sampleenv; export XDG_DATA_HOME=$T/$CASE/data
  template sample samplemake && mkdir -p "$XDG_CONFIG_HOME/conveyor" "$XDG_DATA_HOME/conveyor" "$CLAUDE_CONFIG_DIR" && cp -a "$FIXTURE.sample/sample" "$S" \
    && cp -a "$FIXTURE.sample/gh" "$G" && cp -a "$FIXTURE.sample/board-venv" "$XDG_DATA_HOME/conveyor/board-venv" \
    && termsock \
    || fail "the sample repo was not made"
  echo '[{"tagName":"v1.0.0","isDraft":false,"isPrerelease":false}]' > "$G/releases"
  PATH=$G:$PATH
  # The machine's host file, with each CLI's route already set to its own login, as an earlier setup writes it: a case
  # of the route questions (t_setupproxy, t_apisetup) takes them out.
  echo 'case:Zed' > "$T/$CASE/terms"
  jq -n --arg t "$T/$CASE/terms" '{terms: $t, claudeProxy: {kind: "subscription"}, codexProxy: {kind: "subscription"}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
}
# The names sample sets for the case's folder, and its trap, also for a case whose sample comes copied in a template (doctordone).
sampleenv() {
  trap 'chmod -R u+w "$T/$CASE"' EXIT
  # CLAUDE_CONFIG_DIR: Claude Code's folder, the case's own.
  export S=$T/$CASE/sample G=$T/$CASE/gh XDG_CONFIG_HOME=$T/$CASE/config CLAUDE_CONFIG_DIR=$T/$CASE/claude
  # The Board's login store, the case's own: its certificate is beside it (board_page), never in ~/.claude/rulings.
  export CONVEYOR_DASHBOARD_AUTH=$T/$CASE/rulings/dashboard-auth.json
  # Keep conveyor-term's runtime socket dir and socket path inside the case temp dir, never /run/user/$UID or
  # ~/Library/Caches/conveyor-term (also works when a test overrides HOME, and stays short for macOS sun_path).
  export XDG_RUNTIME_DIR=$T/$CASE/run
  export CONVEYOR_TERM_SOCKET=$T/$CASE/run/t.sock
}
# Private 0700 dir and Unix socket at CONVEYOR_TERM_SOCKET so default local-mode doctor passes against $G/tmux.
termsock() {
  local s=$CONVEYOR_TERM_SOCKET
  (umask 077 && mkdir -p "${s%/*}" && chmod 700 "${s%/*}") && rm -f "$s" \
    && (cd "${s%/*}" && python3 -c 'import socket, sys; k = socket.socket(socket.AF_UNIX); k.bind(sys.argv[1])' "${s##*/}")
}
samplemake() { # <folder>: what sample copies, in <folder>: sample, origin.git, gh (G) and board-venv
  local S=$1/sample G=$1/gh
  mkdir -p "$S" "$G" "$1/board-venv/bin" && git -C "$S" init -q -b feature \
    && git init -q --bare -b trunk "$1/origin.git" && git -C "$S" remote add origin "$1/origin.git" \
    && echo '# Sample' > "$S/CLAUDE.md" && echo 'Read CLAUDE.md.' > "$S/AGENTS.md" && echo true > "$S/a.test.sh" && git -C "$S" add CLAUDE.md AGENTS.md a.test.sh \
    && git -C "$S" -c user.name=t -c user.email=t${AT}example.com commit -q -m one && git -C "$S" push -q origin feature:trunk \
    || return 1
  # core.untrackedCache set (keep, git's default), so setup's gitspeed() skips git's test of the file system, which
  # waits about 6 s in each case's setup run; t_setupgitspeed runs that test.
  git -C "$S" config --local core.untrackedCache keep || return 1
  printf '%s\n' Bug Feature > "$G/labels"
  # stub: setup's host gh, in $G and not $STUB, with the labels, releases and issues setup reads and writes
  cat > "$G/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "label list") [ "$*" = "label list --limit 10000 --json name --jq .[].name" ] && cat "$G/labels" ;;
  "label create") # like gh, a name before -- that starts with - is a flag: --help prints help, exits 0, creates nothing
    if [ "$3" = -- ]; then n=$4; elif [[ $3 == -* ]]; then exit 0; else n=$3; fi
    ! grep -qixF -- "$n" "$G/labels" && echo "$n" >> "$G/labels" && echo "$n" >> "$G/created" ;;
  "auth status") [ ! -e "$G/out" ] ;;
  "release list") cat "$G/releases" ;;
  "issue list") # $G/issues: the repo's issues, a JSON list of {number, state} (none: no issues); --state all: the newest, or
    # each as it stands when the call asks for the author
    i=$(cat "$G/issues" 2>/dev/null || echo '[]')
    if [[ " $* " == *" --state all --limit 1 "* ]]; then jq -c 'sort_by(-.number) | .[:1] | map({number})' <<<"$i"
    elif [[ " $* " == *" --state open "* ]]; then jq -c 'map(select(.state == "open") | {number})' <<<"$i"
    elif [[ " $* " == *" --state all "*" --json number,body,url,author "* ]]; then echo "$i"; else exit 1; fi ;;
  "api graphql") # who opened each open issue of $G/issues (openissues() asks it after the list, as `control release` reads
    # them): OWNER for each; any other question fails, as before
    [[ $* == *'authorAssociation author { login }'* ]] || exit 1
    jq -c '{data: {repository: {nameWithOwner: "example/sample", issues: {pageInfo: {hasNextPage: false, endCursor: null},
      nodes: map(select(.state == "open") | {number, authorAssociation: "OWNER", author: {login: "o"}, editor: null, parent: null, subIssues: {nodes: []}})}}}}' \
      <<<"$(cat "$G/issues" 2>/dev/null || echo '[]')" ;;
  "issue create") # each issue filed, its arguments as a JSON list a line in $G/filed, numbered from 101;
    # with $G/create-lost, the issue is filed but the answer does not arrive
    printf '%s\0' "${@:3}" | jq -cRs 'split("\u0000")[:-1]' >> "$G/filed" || exit 1
    [ ! -e "$G/create-lost" ] || { echo "HTTP 504: Gateway Timeout" >&2; exit 1; }
    echo "https://github.com/example/sample/issues/$((100 + $(wc -l < "$G/filed")))" ;;
  "repo view") # the repository's visibility (privmode()): $G/visibility, else PUBLIC; any other question fails, as before
    [[ $* == *' --json visibility'* ]] && echo "{\"visibility\": \"$(cat "$G/visibility" 2>/dev/null || echo PUBLIC)\"}" ;;
  *) exit 1 ;;
esac
EOF
  # claude: `plugin install <plugin>` records it in $G/claude-installs and, as Claude Code does, in its record of
  # installed plugins in CLAUDE_CONFIG_DIR; --version is a version doctor takes (2.1.337 or newer); a call with no
  # tools (doctor's askcheck()) answers $G/ask, else OK, in Claude's JSON (with no --output-format json, as Claude
  # Code does, only its result); anything else does nothing.
  # stub: setup's host claude, in $G and not $STUB, with plugin install and --version as doctor reads them
  cat > "$G/claude" <<'EOF'
#!/usr/bin/env bash
[ "$1" != --version ] || { echo '2.1.400 (Claude Code)'; exit 0; }
case " $* " in *" --tools "*) ;; *" --permission-mode default "*) cat > /dev/null; j=$(cat "$G/ask" 2>/dev/null || echo '{"type":"result","is_error":false,"subtype":"success","result":"OK","num_turns":1}')
  [[ " $* " == *" --output-format json "* ]] && echo "$j" || jq -r .result <<<"$j"; exit 0 ;; esac
[ "$1 $2" = "plugin install" ] || exit 0
mkdir -p "$CLAUDE_CONFIG_DIR/plugins" && echo "$3" >> "$G/claude-installs" \
  && jq -n --arg p "$3" '{version: 2, plugins: {($p): [{scope: "user"}]}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
EOF
  printf '#!/bin/sh\n' > "$G/codex" # stub: setup's host codex, in $G and not $STUB: one that is there and does nothing
  # An OpenCode that lists no models: the host's own, found otherwise, is asked `opencode models` by doctor and the
  # Board's check (hostclis), and can take its whole 20 s timeout to answer.
  # stub: setup's host opencode, in $G and not $STUB, that lists no models
  printf '#!/bin/sh\nexit 1\n' > "$G/opencode"
  # stub: `t`, the test command the setups here give the sample, which doctor looks for on the PATH
  printf '#!/bin/sh\n' > "$G/t"
  # stub: ssh, which doctor asks a build machine with: no machine answers, so no case reaches the network
  printf '#!/bin/sh\nexit 255\n' > "$G/ssh"
  # Keep setup's conveyor-term service install hermetic: never touch the host's systemd or launchd.
  printf '#!/bin/sh\necho "systemctl $*" >> "$G/svc"\ncase "$*" in *"is-active"*) exit 1;; esac\n' > "$G/systemctl"
  printf '#!/bin/sh\necho "launchctl $*" >> "$G/svc"\ncase "$*" in "print "*) exit 1;; esac\n' > "$G/launchctl"
  # stub: setup's host tmux 3.6 with -D/-N support and a live display-message answer for conveyor-term checks.
  cat > "$G/tmux" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != -V ] || { echo 'tmux 3.6'; exit 0; }
case "${1:-}:${2:-}:${3:-}" in
  -N:-S:/dev/null/conveyor-term-probe|-D:-S:/dev/null/conveyor-term-probe)
    printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2; exit 1 ;;
esac
[ "${4:-}" != display-message ] || { echo 4242; exit 0; }
exit 0
EOF
  chmod +x "$G/gh" "$G/claude" "$G/codex" "$G/opencode" "$G/systemctl" "$G/launchctl" "$G/tmux" "$G/t" "$G/ssh" || return 1
  # The Board's virtualenv, already made: its python3 records each pip call in $G/pip and, as pip with
  # --require-hashes does, fails unless the file it is given pins each package the Board imports, with a hash; it
  # fails to import the package $G/nopkg names. Bug: the file did not pin ast-grep-cli, so setup installed no ast-grep
  # binary for the plugin's bin/ast-grep to run, while the docs and doctor send the user to setup for it. An install
  # that passes puts the ast-grep binary beside python3, as pip does with ast-grep-cli.
  cat > "$1/board-venv/bin/python3" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" != "-m pip" ] || { echo "$*" >> "$G/pip"; r=${*: -1}
  for p in pyotp segno cryptography ast-grep-cli wsproto h11; do grep -q -- '--hash=sha256:' <<<"$(grep "^$p==" "$r")" || exit 1; done
  printf '#!/bin/sh\n' > "${0%/*}/ast-grep" && chmod +x "${0%/*}/ast-grep"; exit; }
[ ! -s "$G/nopkg" ] || [ "$*" != "-c import $(cat "$G/nopkg")" ]
EOF
  chmod +x "$1/board-venv/bin/python3"
}

# The cases below go on from a project setup made (setupdone): one after another, they and the case above made one case of 5 s.
setupdone() { sample; X=$D/conveyor/conveyor.sh; (cd "$S" && bash "$X" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --survey no >/dev/null) || fail "setup from nothing exited non-zero"; }

lanestubs() {
  sandboxstubs
  git -C "$S" branch trunk feature || fail "the default branch"
}
