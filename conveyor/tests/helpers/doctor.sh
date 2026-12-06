# SPDX-License-Identifier: Apache-2.0
# Case helpers from doctor.test.sh that other case files use too: each file that uses one sources this file.
. "$(dirname "${BASH_SOURCE[0]}")/setup.sh"

# A PATH holding every program this one does but <name>...: a folder of links, so the machine's own copy is gone too.
# The first of a name on PATH is the one linked; all are made by one ln, not one ln a program (thousands of them).
without() { local p=$T/$CASE/without-${*// /-} d f n fs=(); local -A seen; mkdir -p "$p"
  for d in ${PATH//:/ }; do for f in "$d"/*; do n=${f##*/}
    case " $* " in *" $n "*) ;; *) [ -x "$f" ] && [ -z "${seen["$n"]:-}" ] && seen["$n"]=1 && fs+=("$f") ;; esac
  done; done; [ ${#fs[@]} = 0 ] || ln -s "${fs[@]}" "$p/"; echo "$p"; }
# Each doctor case below is the sample, set up with its pin (doctordone), and the doctor runs it is about: one after
# another, about 3 s a run, they made one case of 10 s.
doctordone() { sample; X=$D/conveyor/conveyor.sh; (cd "$S" && bash "$X" setup --fast-lane no --research-lane no --owner Dana --product src/ --test t --spine no --survey no --pin >/dev/null) || fail "setup exited non-zero"; }
# The Board running (#108), for a doctor run with $T/$CASE/board first on PATH and CONVEYOR_DASHBOARD_PORT=8791: curl
# gets its login page, under its own certificate (there, beside the case's login store, sample), on the port the Board
# is set to.
boardup() {
  local tls; tls=$(dirname "${CONVEYOR_DASHBOARD_AUTH:?sample sets it}")/dashboard-tls
  mkdir -p "$T/$CASE/board" "$tls" && : > "$tls/cert.pem" && printf '#!/bin/sh\ncase "$*" in "-q -s --cacert "*/dashboard-tls/cert.pem" --max-time 2 https://127.0.0.1:8791/login") echo "<title>Conveyor Board</title>";; *) exit 7;; esac\n' > "$T/$CASE/board/curl" \
    && chmod +x "$T/$CASE/board/curl" || fail "the curl stub was not made"
}
# The pinned commit's install removed, as the fix of a damaged one leaves it.
uninstalled() { chmod -R u+w "$V/$B" && rm -rf "${V:?}/$B"; }
