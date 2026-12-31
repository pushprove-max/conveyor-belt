#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: research-file --plan, from the research lane's shell to a plan on the record's host.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/researchfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/engine.sh"

# After rf_setup or rf_ssh_setup: the lane's folders and the input files, all in its reports folder.
rp_files() {
  local G=$STUB/rp-sandbox
  RP=$RF_W/reports/research
  mkdir -p "$RP" "$G" "$T/$CASE/rptmp" || fail "the lane's folders"
  # The real sandbox where it starts; else a stand-in, so that the pipe is still tested.
  if ! bwrap --ro-bind / / --dev /dev --unshare-pid --proc /proc true 2>/dev/null; then sandboxstubs; fi
  RP_SANDBOX=$G
  printf '# Lane spec\n\nKeep one\n' > "$RP/spec.md"
  printf '<p>mock</p>' > "$RP/page.html"
  printf '\211PNG\r\n\032\none' > "$RP/one.png"
  printf '\211PNG\r\n\032\ntwo' > "$RP/two.png"
}

# <research-file argument>...: run it in the lane's shell, from the reports folder. Sets RP_OUT (its stdout),
# RP_ERR (its stderr) and RP_RC. They stay apart because the test cache's read tracer, which cannot write its manifest in
# the read-only sandbox, reports that on stderr.
rplan_run() {
  local cmd
  printf -v cmd '%q ' "$SRC/lanes/research-file" "$@"
  rp_shell "$cmd"
}

# <command>: run it in the lane's shell, as rplan_run says.
rp_shell() {
  local cmd=$1
  RP_OUT=$(cd "$RP" && PATH=$RP_SANDBOX:$PATH CONVEYOR_RESEARCH_CLI=claude CONVEYOR_RESEARCH_REPORTS=$RP \
    CONVEYOR_RESEARCH_DIR=$RF_LD TMPDIR=$T/$CASE/rptmp bash "$SRC/lanes/research-bash" -c "$cmd" 2>"$T/$CASE/rperr")
  RP_RC=$?
  RP_ERR=$(cat "$T/$CASE/rperr") || fail "research-file's stderr was not kept"
}

# <repo> <plan> <what was done>: the three lines, and no other, that a call that did it prints on stdout.
rp_said() {
  [ "$RP_RC" = 0 ] && [ "$RP_OUT" = "Plan $2 in $1: $3
Cost: \$0.00. No model ran.
Open in Plan: /?repo=$1&plan=$2#plan/decisions" ] || fail "expected \"$3\" of plan $2 in $1, got exit $RP_RC: $RP_OUT; stderr: $RP_ERR"
}

# <plans folder> <repo> [<that folder's path on the plan's host>]: seed a plan with every option there, then update its
# spec with and without a revision.
rp_seed_update() {
  local d id at=${3:-$1}
  rplan_run --plan spec.md --title "Lane plan" --mockup page.html --shot one.png --shot two.png
  id=$(ls "$1" 2>/dev/null | grep -E '^[0-9a-f]{12}$')
  [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "not one plan in $1 (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
  rp_said "$2" "$id" "created · rev 1"
  d=$1/$id
  jq -e --arg p "$(cd "$RP" && pwd -P)/spec.md" '.state == "seeded" and .planRev == 1 and .name == "Lane plan" and .spec.name == "spec.md"
    and .spec.sourcePath == $p and [.shots[].name] == ["one.png", "two.png"]' "$d/plan.json" >/dev/null || fail "wrong plan: $(cat "$d/plan.json")"
  # Bug it catches: a stored path is still in the staging folder, which is gone, so the planner gets no screenshot.
  jq -e --arg a "$at/$id/attachments/" 'all(.shots[]; .path == $a + .id + ".png")' "$d/plan.json" >/dev/null \
    || fail "a screenshot's path is not in $at/$id/attachments: $(jq -c .shots "$d/plan.json")"
  # The files are read by name, as a remote host's plan folder is at another path between calls.
  cmp -s "$RP/spec.md" "$d/artifacts/spec/spec.md" && cmp -s "$RP/page.html" "$d/artifacts/mockup/v1" \
    && cmp -s "$RP/one.png" "$d/attachments/$(jq -r '.shots[0].path | split("/") | last' "$d/plan.json")" \
    && cmp -s "$RP/two.png" "$d/attachments/$(jq -r '.shots[1].path | split("/") | last' "$d/plan.json")" \
    || fail "the plan's files are not the lane's"
  [ ! -s "$1/spend.jsonl" ] || fail "a seed spent: $(cat "$1/spend.jsonl")"

  printf '# Second\n' > "$RP/spec.md"
  rplan_run --plan spec.md --update "$id" --rev 1
  rp_said "$2" "$id" "Spec updated · rev 2"
  cmp -s "$RP/spec.md" "$d/artifacts/spec/spec.md" || fail "the update did not store the new spec"
  # Bug it catches: a dropped --rev, so a lane replaces a spec that someone changed after it read the plan.
  printf '# Third\n' > "$RP/spec.md"
  rplan_run --plan spec.md --update "$id" --rev 1
  [ "$RP_RC" = 1 ] && [[ $RP_ERR == *'not sent to Plan'* ]] && grep -qxF '# Second' "$d/artifacts/spec/spec.md" \
    || fail "an update of an old revision was not refused (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
  rplan_run --plan spec.md --update "$id"
  rp_said "$2" "$id" "Spec updated · rev 3"
}

# Bug it catches: a plan sent from the sandbox loses an option or its bytes, or prints an address the Board cannot open. The
# record's name is not the folder's name here, so an address made from the folder fails.
t_researchplanlocal() {
  local out id top
  rf_setup
  rp_files
  local -x PATH=$RF_PATH
  rp_seed_update "$ST/plans" alpha
  out=$(CONVEYOR_RESEARCH_CLI=claude bash "$SRC/lanes/research.sh" start <<<'{"source":"compact"}') || fail "the lane's start failed: $out"
  [[ $out == *'research-file --plan <spec.md>'*'--update <planId>'* ]] || fail "the lane's start does not name --plan: $out"

  # Bug it catches: a project made with --home local, whose remote is a folder of this machine, is refused for want of a
  # GitHub repository.
  git init -q --bare "$T/$CASE/home.git" && git -C "$R" remote set-url origin "$T/$CASE/home.git" || fail "the local home"
  rplan_run --plan spec.md
  [[ $RP_OUT =~ ^Plan\ ([0-9a-f]{12})\  ]] || fail "a project with a local home got no plan (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
  id=${BASH_REMATCH[1]}
  rp_said alpha "$id" "created · rev 1"

  # Bug it catches: a path with a .. is refused for the system's own link below /, as /tmp is on macOS and /bin on Linux.
  # Each leads two folders down, so /../.. after it is / again.
  for top in /tmp /bin ''; do [ ! -L "$top" ] || break; done
  [ -n "$top" ] && [[ $(cd "$top" && pwd -P) =~ ^/[^/]+/[^/]+$ ]] || fail "no system link below / that leads two folders down: '$top'"
  mkdir "$RP/draft" && printf '# Through a system link\n' > "$RP/spec.md" || fail "the new spec"
  rplan_run --plan "$top/../..$(cd "$RP" && pwd -P)/draft/../spec.md" --update "$id"
  rp_said alpha "$id" "Spec updated · rev 2"
  cmp -s "$RP/spec.md" "$ST/plans/$id/artifacts/spec/spec.md" || fail "the path through $top stored another spec"
}

# Bug it catches: with an ssh target, the plan is made on the lane's machine, or the host is given paths that only the
# lane's machine has. The ssh stub runs each command, the read of the record's repository too, with the host's checkout at
# the record's main, where the lane's machine has nothing.
t_researchplanremote() {
  local far=$T/$CASE/far n
  rf_ssh_setup
  rp_files
  mkdir -p "$far.host" "$T/$CASE/farconfig" && cp -a "$R/." "$far.host/" && mkdir -p "$far.host/conveyor" || fail "the host's checkout"
  # stub: the host's engine is this one; its folder in the host's checkout is all engine_at() asks for.
  printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$SRC/conveyor.sh" > "$far.host/conveyor/conveyor.sh"
  jq -cn --arg m "$far" '{ssh:"build.example.com", records:[{repo:"alpha-prod", main:$m}]}' > "$RF_HOSTF"
  local -x PATH=$RF_SSH_PATH RF_SSH_RUN=$T/$CASE/farconfig RF_SSH_FAR=$far
  rp_seed_update "$far.host/conveyor/state/plans" alpha-prod "$far/conveyor/state/plans"
  [ ! -e "$ST/plans" ] || [ -z "$(ls "$ST/plans")" ] || fail "a plan was made on the lane's machine: $(ls "$ST/plans")"

  # Bug it catches: a checkout of the lane's project at the record's path on this machine passes for the host's checkout
  # there, which is of another project, so the spec goes to that project.
  n=$(ls "$far.host/conveyor/state/plans")
  git init -q "$far" && git -C "$far" remote add origin https://github.com/example/alpha.git \
    && git -C "$far.host" remote set-url origin https://github.com/other/beta.git || fail "the other project"
  rplan_run --plan spec.md
  [ "$RP_RC" = 1 ] && [[ $RP_ERR == *'no record in'*'matches example/alpha'* ]] && [ "$(ls "$far.host/conveyor/state/plans")" = "$n" ] \
    || fail "the spec went to another project's checkout (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
  rm -rf "$far"

  # Bug it catches: a lost connection is reported as "not sent", so the lane sends the spec again and makes a second plan.
  RF_SSH_RUN=''
  echo 255 > "$RF_SSH_RC"
  rplan_run --plan spec.md
  [ "$RP_RC" = 1 ] && [[ $RP_ERR == *'did not confirm the plan (exit 255)'* && $RP_ERR != *'not sent to Plan'* && $RP_OUT != *'Open in Plan'* ]] \
    || fail "a lost connection was not reported as unknown (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
}

# <why> <research-file argument>...: a call that is refused for that reason and makes no plan.
rp_refused() {
  local why=$1
  shift
  rplan_run "$@"
  [ "$RP_RC" != 0 ] && [[ $RP_ERR == *"$why"* && $RP_OUT != *'Open in Plan'* ]] \
    || fail "research-file $* did not say \"$why\" (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
  [ ! -e "$ST/plans" ] || [ -z "$(ls "$ST/plans" | grep -vx index.lock)" ] || fail "research-file $* made a plan: $(ls "$ST/plans")"
}

# Bug it catches: a file that breaks the lane's path rules, is a link, is no regular file or is too large reaches Plan.
t_researchplanfiles() {
  rf_setup
  rp_files
  local -x PATH=$RF_PATH
  python3 -c 'print("x" * 300000)' > "$RP/big.md" && python3 -c 'print("<" * 5242880)' > "$RP/big.html" \
    && { printf '\211PNG\r\n\032\n'; head -c 5242880 /dev/zero; } > "$RP/big.png" \
    && ln -s spec.md "$RP/link.md" && ln -s page.html "$RP/link.html" && ln -s one.png "$RP/link.png" \
    && mkfifo "$RP/pipe.md" && mkdir "$RP/folder.md" && echo '# Draft' > "$RF_W/draft.md" \
    && echo '# Tracked' > "$RF_W/reports/tracked.md" && git -C "$RF_W" add -f reports/tracked.md || fail "the bad files"
  rp_refused "'big.md': exceeds 300000-byte" --plan big.md
  rp_refused "'big.html': exceeds 5242880-byte" --plan spec.md --mockup big.html
  rp_refused "'big.png': exceeds 5242880-byte" --plan spec.md --shot one.png --shot big.png
  rp_refused "'link.md': symlink" --plan link.md
  rp_refused "'link.html': symlink" --plan spec.md --mockup link.html
  rp_refused "'link.png': symlink" --plan spec.md --shot link.png
  # Bug it catches: only a link at the file's own name is refused, so a linked folder leads out of the allowed folders.
  mkdir "$RP/real" && cp "$RP/spec.md" "$RP/page.html" "$RP/one.png" "$RP/real/" && ln -s real "$RP/alias" || fail "the linked folder"
  rp_refused "/alias': symlink" --plan alias/spec.md
  rp_refused "/alias': symlink" --plan "$RP/alias/spec.md"
  rp_refused "/alias': symlink" --plan spec.md --mockup alias/page.html
  rp_refused "/alias': symlink" --plan spec.md --shot alias/one.png
  # Bug it catches: hop/.. is dropped as text before the link check, so spec.md is sent in place of other/spec.md.
  mkdir -p "$RP/other/subdir" && ln -s other/subdir "$RP/hop" && echo '# Other' > "$RP/other/spec.md" || fail "the link before .."
  rp_refused "/hop': symlink" --plan hop/../spec.md
  rp_refused "/hop': symlink" --plan "$RP/hop/../spec.md"
  rp_refused "/hop': symlink" --plan spec.md --shot hop/../../one.png
  # Bug it catches: a .. after a real folder is refused too.
  rp_refused "No such file" --plan real/../none.md
  rp_refused "FIFO (not a regular file)" --plan pipe.md
  rp_refused "not a regular file (directory)" --plan folder.md
  rp_refused "is a project file" --plan "$RF_W/draft.md"
  rp_refused "is a project file" --plan "$RF_W/reports/tracked.md"
  rp_refused "No such file" --plan none.md
}

# Bug it catches: a process in the sandbox writes its own request to the filer, with files that research-file refuses for
# their size or number, and the filer sends them on. The three kinds of file have a limit each.
t_researchplanlimits() {
  local want k
  rf_setup
  rp_files
  local -x PATH=$RF_PATH
  python3 - "$RP" <<'EOF' || fail "the requests"
import base64, json, sys
def f(name, n):
    return {"name": name, "data": base64.b64encode(b"x" * n).decode()}
ok, big = {"spec": f("spec.md", 9), "source": "/spec.md"}, 5242881
for k, req in {"spec": {**ok, "spec": f("spec.md", 300001)}, "mockup": {**ok, "mockup": f("a.html", big)},
               "screenshot": {**ok, "shots": [f("a.png", 9), f("b.png", big)]}, "count": {**ok, "shots": [f("a.png", 9)] * 9}}.items():
    with open(f"{sys.argv[1]}/{k}.json", "w") as o:
        o.write(json.dumps({"plan": req}) + "\n")
EOF
  for k in spec mockup screenshot count; do
    case $k in
      spec) want='the spec in the plan request is over 300000 bytes' ;;
      count) want='a plan takes at most 8 screenshots' ;;
      *) want="the $k in the plan request is over 5242880 bytes" ;;
    esac
    rp_shell "cat $k.json >&7 && IFS= read -r r <&6 && printf '%s\n' \"\$r\""
    jq -e --arg w "$want" '.ok == false and (.out | endswith($w))' <<<"$RP_OUT" >/dev/null \
      || fail "the filer took the raw request $k.json (exit $RP_RC): $RP_OUT; stderr: $RP_ERR"
  done
  [ ! -e "$ST/plans" ] || [ -z "$(ls "$ST/plans" | grep -vx index.lock)" ] || fail "a raw request made a plan: $(ls "$ST/plans")"
}

# Bug it catches: an input that the engine cannot take, or an option that an update would drop, is sent with no word of it.
t_researchplaninvalid() {
  rf_setup
  rp_files
  local -x PATH=$RF_PATH
  printf 'a\377b\n' > "$RP/latin.md"
  rp_refused "takes a Markdown file" --plan page.html
  rp_refused "not valid UTF-8" --plan latin.md
  rp_refused "not an HTML document" --plan spec.md --mockup spec.md
  rp_refused "PNG, JPEG or WebP" --plan spec.md --shot page.html
  rp_refused "1 to 80 characters" --plan spec.md --title ""
  rp_refused "is no plan of this host" --plan spec.md --update 0123456789ab
  rp_refused "replaces only the spec" --plan spec.md --update 0123456789ab --title New
  rp_refused "needs --update" --plan spec.md --rev 1
  # Bug it catches: a plan made in a project that the Board does not list, with an address that opens nothing.
  jq '.records = []' "$XDG_CONFIG_HOME/conveyor/host.json" > "$STUB/host" && mv "$STUB/host" "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the empty records"
  rp_refused "no record in" --plan spec.md
}
