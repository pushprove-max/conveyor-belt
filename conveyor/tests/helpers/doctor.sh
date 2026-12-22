# SPDX-License-Identifier: Apache-2.0
# Case helpers from doctor.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/setup.sh"

# A PATH holding every program this one does but <name>...: a folder of links, so the machine's own copy is gone too.
# The first of a name on PATH is the one linked; all are made by one ln, not one ln a program (thousands of them).
# The links are in <folder>/bin, beside an opt that links to Homebrew's: on macOS conveyor.sh's p_path() takes the
# prefix from the linked gtimeout, so it finds the gnubin folders there and puts back only <folder>/bin, not
# Homebrew's own bin with the programs left out.
without() { local w=$* p d f n o fs=(); p=$T/$CASE/without-${w// /-}; local -A seen; mkdir -p "$p/bin"
  o=$(p_brewprefix)/opt; [ ! -d "$o" ] || [ -e "$p/opt" ] || ln -s "$o" "$p/opt"
  for d in ${PATH//:/ }; do for f in "$d"/*; do n=${f##*/}
    case " $* " in *" $n "*) ;; *) [ -x "$f" ] && [ -z "${seen["$n"]:-}" ] && seen["$n"]=1 && fs+=("$f") ;; esac
  done; done; [ ${#fs[@]} = 0 ] || ln -s "${fs[@]}" "$p/bin/"; echo "$p/bin"; }
# Each doctor case below is the sample, set up with its pin (doctordone), and the doctor runs it is about. The set-up
# sample is made once per run (doctormake, lib.sh template) and copied, not set up again in each case. The copy names
# its own folder where the template's names its: in each text file (the git configs, the host file, the version
# folder's records), with the read-only files (the installed pin) kept so. Its git indexes still name the template's
# folder, as the indexes of each template copy do: git reads them again. Its make holds a lock (flock): cases that
# start at once wait for one setup, not each run one (a loser's read-only pin is one rm -rf cannot take out). The make
# holds no copy of the lock's descriptor, so a process setup leaves running does not keep the lock.
# Shared immutable doctor template (doctormake), made once per run under its lock; sets DOCTORTPL.
doctortpl() {
  { flock 9 && template doctor doctormake 9>&-; } 9>"$FIXTURE.doctor.lock" || fail "the set-up sample was not made"
  DOCTORTPL=$T/$(readlink "$FIXTURE.doctor")
}
# Put $G first on PATH, point D and X at <code-dir> (default $D), and leave any host serena off PATH (~1 s per doctor run).
doctorpath() {
  D=${1:-$D}
  case ":$PATH:" in *":$G:"*) ;; *) PATH=$G:$PATH ;; esac
  X=$D/conveyor/conveyor.sh
  # No serena: the machine's own is no case's, and its --version took about 1 s of each doctor run.
  ! command -v serena >/dev/null || nocmd serena "$T/$CASE/noserena" || fail "serena was not left out of PATH"
}
# Un-setup sample fixture without coderepo copy or dashboard.sh/serena probes: shares immutable $DOCTORTPL/code
# (stripped of dashboard.sh) and $FIXTURE.sample/origin.git, with private writable sample, gh, data, config and claude.
doctor_sample() {
  doctortpl; samplebase
  doctorpath "$DOCTORTPL/code"
}
doctordone() {
  local e ro; doctortpl; codeenv; sampleenv; mkdir -p "$T/$CASE" && cp -a "$DOCTORTPL/." "$T/$CASE/" || fail "the set-up sample was not copied"
  mapfile -d '' ro < <(find "$T/$CASE" ! -type l ! -perm -200 -print0); [ ${#ro[@]} = 0 ] || printf '%s\0' "${ro[@]}" | xargs -0 chmod u+w
  e=$(printf '%s' "$DOCTORTPL" | sed 's/[][\.*^$#]/\\&/g')
  grep -rlIZF --exclude-dir=objects -- "$DOCTORTPL" "$T/$CASE" | xargs -0 -r sed -i "s#$e#$T/$CASE#g" || fail "the copy's paths were not set"
  [ ${#ro[@]} = 0 ] || printf '%s\0' "${ro[@]}" | xargs -0 chmod u-w || fail "the copy's read-only files were not kept so"
  termsock || fail "the conveyor-term socket fixture was not made"
  doctorpath
}
doctormake() ( # <folder>: the sample, set up with its pin, made as a case whose folder is <folder>
  CASE=${1#"$T/"}; sample; X=$D/conveyor/conveyor.sh; trap - EXIT # sample's trap would make the pin's read-only files writable
  # Declare a GitHub remote so setup builds a GitHub project fixture rather than defaulting a folder origin to local.
  git -C "$S" remote set-url origin https://github.com/example/sample.git && git -C "$S" update-ref refs/remotes/origin/trunk HEAD \
    && git -C "$S" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk || fail "the sample github remote was not set"
  cd "$S" && bash "$X" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin >/dev/null || fail "setup exited non-zero"
  # No case reads doctor's line of the Board reading the project, whose run (dashboard.sh --check) took about 2.5 s of
  # each doctor: with no such file in the code repo's .claude, doctor says "not checked" in its place. That .claude is
  # a link to this checkout's (codemake): it becomes a folder of links to all but that one file, as a file removed
  # through the link would be this checkout's own.
  local c=$SRC/../.claude f; rm "$D/.claude" && mkdir -p "$D/.claude/scripts" || fail "the code repo's .claude was not made"
  for f in "$c"/*; do [ "${f##*/}" = scripts ] || ln -s "$f" "$D/.claude/" || fail "$f was not linked"; done
  for f in "$c"/scripts/*; do [ "${f##*/}" = dashboard.sh ] || ln -s "$f" "$D/.claude/scripts/" || fail "$f was not linked"; done
  rm -f "$CONVEYOR_TERM_SOCKET"
)
# The Board running (#108), for a doctor run with $T/$CASE/board first on PATH and CONVEYOR_DASHBOARD_PORT=8791: curl
# gets its login page, under its own certificate (there, beside the case's login store, sample), on the port the Board
# is set to.
boardup() {
  local tls; tls=$(dirname "${CONVEYOR_DASHBOARD_AUTH:?sample sets it}")/dashboard-tls
  mkdir -p "$T/$CASE/board" "$tls" && : > "$tls/cert.pem" && printf '#!/bin/sh\ncase "$*" in "-q -s --cacert "*/dashboard-tls/cert.pem" --max-time 2 https://127.0.0.1:8791/login") echo "<title>Conveyor Board</title>";; *) exit 7;; esac\n' > "$T/$CASE/board/curl" \
    && chmod +x "$T/$CASE/board/curl" || fail "the curl stub was not made"
}
