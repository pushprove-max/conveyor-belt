#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The dashboard's page server, run for real: its certificate, its start over HTTPS alone, a login and a page through
# TLS, and the Board run from a release folder. What each route takes and refuses (the login, the page's own address,
# the error codes, the answers, the controls, the users) is dashboard-handlers*.test.py's, each request through the
# handler in process; its live feed (GET /events) over the socket is dashboard-stream.test.sh's.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# This file's own timeout is a GNU call: on macOS it runs Homebrew's, as Conveyor's does (portable.sh).
. "$HERE/../../../conveyor/lib/portable.sh"; p_tools
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
. "$HERE/../../../conveyor/tests/wait.sh"
SRV=$HERE/../dashboard_server.py
# The server runs on the Board's own virtualenv (conveyor.sh setup fills it), found before HOME is the test's own;
# XDG_DATA_HOME is kept for dashboard.sh, which finds it the same way.
export XDG_DATA_HOME=${XDG_DATA_HOME:-$HOME/.local/share}
PY=$XDG_DATA_HOME/conveyor/board-venv/bin/python3
"$PY" -c 'import pyotp, segno, cryptography' || { echo "FAIL: the Board's virtualenv $PY lacks its packages: run conveyor.sh setup" >&2; exit 1; }
# The parts below run side by side, each a server of its own (page has none), so the file takes its slowest part's
# time, not their sum. Each part's folders are under $TOP/<part>; PORTS holds a port for each part with a server, taken at
# once so no two are the same.
TOP=$(mktemp -d)
PORTS=($(python3 -c 'import socket
ss = [socket.socket() for _ in range(2)]
for s in ss: s.bind(("127.0.0.1", 0))
print(" ".join(str(s.getsockname()[1]) for s in ss))'))
# A stand-in for the owner's real host: the host file in the home this test is run from, naming a checkout whose
# conveyor.sh records every call and whose control record must come through untouched. Every part runs under it.
RH=$(mktemp -d)
mkdir -p "$RH/.config/conveyor" "$RH/main/conveyor/state"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/calls"\n' "$RH" > "$RH/main/conveyor/conveyor.sh"
chmod +x "$RH/main/conveyor/conveyor.sh"
echo '{"mode":"pause","cap":20,"guard":98,"held":[7,8]}' > "$RH/main/conveyor/state/control.json"
cp "$RH/main/conveyor/state/control.json" "$RH/control.before"
jq -n --arg m "$RH/main" '{host: "realhost", ssh: "user@realhost", main: $m}' > "$RH/.config/conveyor/host.json"
export HOME=$RH; unset XDG_CONFIG_HOME
PW='correct horse battery'
trap 'chmod -R u+w "$TOP"; rm -rf "$TOP" "$RH"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
[ -f "$SRV" ] || fail "no page server at $SRV"
# fresh <part> <port> -- the part's own folders, server port and stubs, its pass count, and its server ended when it
# ends. T is the served folder; M holds the decisions ledger and ruling log the answer address writes, outside the
# served tree; A holds the login store and the certificate, beside each other, outside the served folder, as in the
# real layout.
fresh() {
  T=$TOP/$1/t M=$TOP/$1/m A=$TOP/$1/a PORT=$2 PID='' pass=0
  trap '[ -z "$PID" ] || kill "$PID" 2>/dev/null' EXIT
  mkdir -p "$T" "$M/.claude/metrics" "$A"
  # This machine's host file (XDG_CONFIG_HOME, else HOME/.config) wins over the checkout's conveyor/host.json, so the
  # owner's real one would point every POST /control at the live loop. Bug: a run sent a real pause. Both are this
  # test's own folders, for the server and everything it runs.
  export HOME=$M/home XDG_CONFIG_HOME=$M/config
  mkdir -p "$HOME" "$XDG_CONFIG_HOME"
  export CONVEYOR_DASHBOARD_AUTH=$A/dashboard-auth.json
  # Every request below comes from this machine (127.0.0.1), which "No login on this device" lets in with no login
  # when it is on; it is off here, so these cases hold the login as every other device meets it. The setting itself
  # is dashboard-server-local.test.sh's.
  echo '{"noLoginHere": false}' > "$CONVEYOR_DASHBOARD_AUTH"
  CERT=$A/dashboard-tls/cert.pem JAR=$A/jar
  mkdir -p "$T/out" && echo page > "$T/out/index.html" && echo secret > "$T/outside"
  # The login page and the files it loads, as dashboard.sh copies them into the served folder.
  cp "$HERE"/../../dashboard/{login.html,login.js,login.css,icon.svg} "$T/out/"
  # An orca-ide stub on PATH records every call in sends: an answer is recorded in the ledger and the ruling log and
  # sent to no pane.
  F=$M/fake; mkdir -p "$F" "$M/bin" "$M/ws/Chief-of-Staff"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/sends"\necho "{\\"ok\\":true}"\n' "$F" > "$M/bin/orca-ide"
  chmod +x "$M/bin/orca-ide"
  : > "$F/sends"
  U=https://127.0.0.1:$PORT H=127.0.0.1:$PORT L=$M/ledgers/sample/decisions.jsonl
}
# ready -- what every part but the first begins with: a certificate, the first user (max, the admin), the server, and
# max logged in on this browser ($JAR, trusted).
ready() {
  cp -Rp "$SEED/." "$A/" || fail "ready: could not copy the certificate and the login store"
  serve
  [ "$(login "$JAR" true main-test)" = 200 ] || fail "ready: max could not log in: $(cat "$M/login.out")"
}
# done_part -- the part ran to its end: its pass count, for the file's total.
done_part() { echo "$pass" > "$T/../pass"; }
serve() { PATH="$M/bin:$PATH" XDG_CONFIG_HOME=$M/config CONVEYOR_MAIN=$M CONVEYOR_RULING_LOG=$M/rulings.jsonl CONVEYOR_WORKSPACES=$M/ws CONVEYOR_SCRATCH=$M/scratch "$PY" "$SRV" "$PORT" "$T/out" 2>>"$M/server.err" & PID=$!
  wait_until 'command curl -s --cacert "$CERT" -o /dev/null "https://127.0.0.1:$PORT/login" || ! kill -0 "$PID" 2>/dev/null'; }
# Every request below is made by the logged-in browser: the certificate is trusted and the cookie jar holds the login.
curl() { command curl --cacert "$CERT" -b "$JAR" "$@"; }
# bare <curl args> -- the same request from a browser that has not logged in.
bare() { command curl --cacert "$CERT" "$@"; }
# login <jar> <trust true|false> <label> [password] [user] -- prints the status; the body is in $M/login.out.
login() {
  command curl -s --cacert "$CERT" -c "$1" -o "$M/login.out" -w '%{http_code}\n' -X POST -H "Origin: $U" -H 'Content-Type: application/json' \
    --data-binary "{\"user\":\"${5:-max}\",\"password\":\"${4:-$PW}\",\"trust\":$2,\"label\":\"$3\"}" "$U/login"
}
cli() { "$PY" "$SRV" "$@"; }
mode() { python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$1"; }
PARTS=()
started() { PARTS+=("$1:$!"); } # <part>, after its ( ... ) &
# The certificate and the login store with max in it that ready() gives each part, made once here and copied, as a
# make-cert and an add-user (its scrypt) cost CPU time in each part. basics makes its own.
SEED=$TOP/seed; mkdir -p "$SEED"; echo '{"noLoginHere": false}' > "$SEED/dashboard-auth.json"
CONVEYOR_DASHBOARD_AUTH=$SEED/dashboard-auth.json cli make-cert >/dev/null \
  && printf '%s\n%s\n' "$PW" "$PW" | CONVEYOR_DASHBOARD_AUTH=$SEED/dashboard-auth.json cli add-user max >/dev/null \
  || fail "seed: could not make the certificate and add max"

( fresh basics "${PORTS[0]}"
# No certificate, no server: it never falls back to plain HTTP.
"$PY" "$SRV" "$PORT" "$T/out" >/dev/null 2>"$M/nocert.err" & NC=$!
wait_until '! kill -0 "$NC" 2>/dev/null'
if kill -0 "$NC" 2>/dev/null; then kill "$NC"; fail "no_certificate_refuses_to_start: the server kept running with no certificate"; fi
wait "$NC" && fail "no_certificate_refuses_to_start: it exited 0"
grep -q 'no certificate: run dashboard_server.py make-cert' "$M/nocert.err" || fail "no_certificate_refuses_to_start: said '$(cat "$M/nocert.err")'"
pass=$((pass + 2))
# An openssl first on PATH that writes as LibreSSL (macOS's /usr/bin/openssl) does: a req not told
# ec_param_enc:named_curve writes the curve's explicit parameters. Bug caught (#183): macOS's curl rejects that
# certificate, so the Board never opened, and make-cert kept the bad certificate on every install.
mkdir -p "$M/libressl" && printf '#!/usr/bin/env bash\nif [ "$1" = req ] && [[ " $* " != *" ec_param_enc:named_curve "* ]]; then set -- "$@" -pkeyopt ec_param_enc:explicit; fi\nexec %q "$@"\n' \
  "$(type -P openssl)" > "$M/libressl/openssl" && chmod +x "$M/libressl/openssl" || fail "make-cert: the openssl wrapper was not made"
named() { openssl x509 -in "$CERT" -noout -text | grep -q 'ASN1 OID: prime256v1'; }
PATH=$M/libressl:$PATH cli make-cert >/dev/null || fail "make-cert: could not make the certificate"
named || fail "make_cert_names_its_curve: under a LibreSSL-like openssl the key does not name prime256v1"
[ "$(mode "$A/dashboard-tls/key.pem")" = 600 ] || fail "make-cert: the key is not mode 0600"
openssl x509 -in "$CERT" -noout -ext subjectAltName | grep -q 'DNS:localhost.*IP Address:127.0.0.1' || fail "make-cert: the certificate does not name localhost and 127.0.0.1"
# A kept certificate with explicit parameters (made before the fix) is made again with no --force.
"$M/libressl/openssl" req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -keyout "$A/dashboard-tls/key.pem" -out "$CERT" -subj /CN=localhost 2>/dev/null \
  && ! named || fail "make-cert: the explicit-parameter certificate was not made"
PATH=$M/libressl:$PATH cli make-cert >/dev/null && named || fail "explicit_certificate_made_again: make-cert kept a certificate whose key does not name prime256v1"
SUM=$(cksum < "$CERT")
cli make-cert >/dev/null && [ "$(cksum < "$CERT")" = "$SUM" ] || fail "make-cert: a second run with no --force must keep the certificate"
cli make-cert --force >/dev/null && [ "$(cksum < "$CERT")" != "$SUM" ] || fail "make-cert: --force must make a new certificate"
# A certificate that names its curve but does not load with its key: the server exits at once on it. Bug caught
# (#200): make-cert kept it, so the Board's loop restarted a server that failed on every start.
SUM=$(cksum < "$CERT"); : > "$A/dashboard-tls/key.pem"
got=$(cli make-cert) && [ "$(cksum < "$CERT")" != "$SUM" ] && "$PY" -c 'import ssl, sys; ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain(*sys.argv[1:])' "$CERT" "$A/dashboard-tls/key.pem" \
  && [[ $got == "certificate $CERT cannot be loaded with its key "* ]] || fail "unloadable_certificate_made_again: make-cert said '$got' and left a certificate that does not load"
pass=$((pass + 7))
serve
# The first user is admin, though --admin was not given; the store is the owner's alone.
printf '%s\n%s\n' "$PW" "$PW" | cli add-user max >/dev/null || fail "set_password: refused a good password"
[ "$(mode "$CONVEYOR_DASHBOARD_AUTH")" = 600 ] || fail "set_password: the store is not mode 0600"
[ "$(login "$JAR" true main-test)" = 200 ] || fail "login: the right password was refused: $(cat "$M/login.out")"
[ "$(curl -s "$U/index.html")" = page ] || fail "serves_the_page: the page is not served over TLS"
got=$(bare -s -o /dev/null -w '%{http_code} %{redirect_url} %{size_download}' "$U/index.html")
[ "$got" = "302 $U/login 0" ] || fail "every_route_needs_login: GET /index.html with no login answered '$got', want 302 to /login with no body"
[ "$(command curl -s -m "$(loadlimit 5)" -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/index.html")" = 000 ] || fail "plain_http_gets_no_page: plain HTTP got an answer"
pass=$((pass + 6))
done_part
) & started basics

# Both writes come from the page's own address only. A JSON content type forces another site's page to
# ask first, the Origin must be the page's own, and the Host must be a name another site cannot point at this
# machine (DNS rebinding: its page then has a matching Origin), on this server's port.
# send <want> <case> <method> <path> <body> <content-type> <origin or -> <host>
send() {
  # curl matches cookies on the Host header it is given, so the login travels as an explicit header here.
  local got h=(-H "Content-Type: $6" -H "Host: $8" -H "Cookie: $(awk '$6 ~ /^pp_/ {printf "%s%s=%s", s, $6, $7; s = "; "}' "$JAR")")
  [ "$7" = - ] || h+=(-H "Origin: $7")
  got=$(curl -s -o "$M/send.out" -w '%{http_code}' -X "$3" "${h[@]}" --data-binary "$5" "$U$4")
  [ "$got" = "$1" ] || fail "$2: $3 $4 answered $got, want $1: $(cat "$M/send.out")"
  pass=$((pass + 1))
}

# POST /answer answers one open decision, at the snapshot the page read, and logs the ruling. The decision is in the
# ledger the host file's record names (records[].ledger), never the server's own checkout's: the page names the record.
ASKED=2026-10-18T12:00:00Z
dec() { printf '{"id":"%s","askedAt":"%s","question":"%s","proposedDefault":"wait a day","source":"main","answeredAt":null,"answer":null}\n' "$@"; }
ans() { printf '{"id":"%s","answer":"%s","askedAt":"%s","repo":"%s"}' "$1" "$2" "$3" "${4:-sample}"; }
J=application/json

# POST /restart kicks the collector job through dashboard.sh --restart. launchctl and systemctl stubs record argv;
# every part that runs dashboard.sh's service commands has them (service_stubs), so none reaches this machine's own.
service_stubs() {
  local c
  for c in launchctl systemctl; do
    cat > "$M/bin/$c" <<STUB
#!/usr/bin/env bash
printf '%s %s\n' "$c" "\$*" >> "$F/restarts"
[ ! -e "$F/restart-fail" ] || { echo 'restart refused' >&2; exit 1; }
STUB
    chmod +x "$M/bin/$c"
  done
}

# POST /control steers the loop from the Board. The host is the one conveyor/host.json names, at its ssh
# target; the ssh stub records the command it is given and runs it here, where the host's conveyor.sh and gh
# are stubs that record their arguments. So each case checks the command the host would run, quoting included.
# control_setup -- that host (HM), its stubs, and the host file naming it.
control_setup() {
HM=$M/host-main; mkdir -p "$HM/conveyor" "$M/conveyor" "${L%/*}"
# The approval and decline lines name the pack's owner, read by the real pack reader on the host; Quinn, not the checkout's own owner.
cp -R "$HERE/../../../conveyor/lib" "$HERE/../../../conveyor/schema" "$HM/conveyor/"
mkdir -p "$HM/.conveyor"; jq '.owner.name = "Quinn"' "$HERE/../../../conveyor/lib/test-pack.json" > "$HM/.conveyor/project.json"
cat > "$HM/conveyor/conveyor.sh" <<STUB
#!/usr/bin/env bash
# The Board's GitHub writes go through the host's gh-write (plan section 8, P5): recorded, then handed to gh.
[ "\$1" != gh-write ] || { shift; printf '%s\n' "\$*" >> "$F/gh-writes"; exec gh "\$@"; }
printf '%s %s\n' "CONVEYOR_MAIN=\$CONVEYOR_MAIN" "\$*" >> "$F/conveyor-calls"
# The last call's arguments one a line: conveyor-calls joins them with spaces, so an argument split in two reads the same there.
printf '%s\n' "\$@" > "$F/conveyor-args"
# A call with the Board's mark of a release after the label came off (unlabel), which control release reads.
[ -z "\${CONVEYOR_UNLABELED:-}" ] || printf '%s\n' "\$*" >> "$F/unlabeled-calls"
[ ! -e "$F/conveyor-refuse" ] || { echo "conveyor: \$(cat "$F/conveyor-refuse")" >&2; exit 2; }
case \$1 in
  # The waiting card is c1 of the issue in \$F/waiting, or the card of no issue in \$F/waiting-card.
  health) printf '{"waiting":[{"card":"%s","issue":%s}],"before":[{"issue":%s}]}\n' "\$(cat "$F/waiting-card" 2>/dev/null || echo c1)" "\$(cat "$F/waiting" 2>/dev/null || echo 0)" "\$(cat "$F/before" 2>/dev/null || echo 0)" ;;
  control) echo '{"mode":"run"}' ;;
  retry) echo "conveyor: issue #\$2 can be picked again" ;;
  shut) [ ! -e "$F/shut-none" ] || { echo "conveyor: issue #\$2 has no card; nothing changed" >&2; exit 4; }
    [ ! -e "$F/shut-fails" ] || { echo "conveyor: the card records do not check" >&2; exit 3; }
    # shut's check could not lock the records (flock on an unwritable \$STATE.checked.lock): exit 1, as shut.sh fails.
    [ ! -e "$F/shut-unlocked" ] || exit 1
    echo "conveyor: issue #\$2 was closed while card c1 was blocked; the card is closed" ;;
  machine) echo "conveyor: the machine's Conveyor: \$2" ;;
  # flaky: the GitHub writes made before it ran, so a case can check that flaky closed comes after the close.
  # And the folder it ran in, where its gh reads find the repository.
  flaky) cat "$F/gh-writes" > "$F/flaky-saw" 2>/dev/null || :; pwd > "$F/flaky-pwd" ;;
  # suite-machine check --json: the lines of the check; exit 1 with them when a need is missing, as the engine does.
  suite-machine) printf '{"kind":"ssh","name":"box.example.com","ok":false,"needs":[{"need":"jq","ok":false,"detail":"not installed"}],"cpus":4,"slots":3}\n'; exit 1 ;;
  # A test action's id (of its file, the last argument), or an issue's address (of its file, the first: the files of a
  # list run at the same time, so no count of the calls names them); a file named gone is not main's.
  testaction|testissue) [[ "\$*" != *gone* ]] || { echo "conveyor: the file is not a file of main" >&2; exit 2; }
    [ "\$1" != testissue ] || echo "\${CONVEYOR_FOREMAN-unset}:\${CLAUDE_CODE_SESSION_ID-unset}" >> "$F/testissue-mark"
    if [ "\$1" = testaction ]; then l=\${*: -1}; echo "id-\${l##*/}"; else l=\${2##*/}; echo "https://github.com/o/r/issues/\${l%%.*}"; fi ;;
esac
STUB
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/gh-calls"\npwd >> "%s/gh-pwd"\ncase "$1 $2" in "issue view") echo "Old body" ;; "issue edit") cat > "%s/gh-body" ;; esac\n' "$F" "$F" "$F" > "$M/bin/gh"
cat > "$M/bin/ssh" <<STUB
#!/usr/bin/env bash
[ ! -e "$F/ssh-down" ] || { echo 'ssh: connect to host: No route to host' >&2; exit 255; }
printf '%s\n' "\$*" >> "$F/ssh-calls"
sh -c "\${@: -1}"
STUB
chmod +x "$HM/conveyor/conveyor.sh" "$M/bin/gh" "$M/bin/ssh"
jq -n --arg m "$HM" --arg l "$L" '{host: "buildhost", ssh: "user@buildhost", main: $m, records: [{repo: "sample", main: $m, ledger: $l}]}' > "$M/conveyor/host.json"
}
# The host main the running server reports (GET /me, as the logged-in $GJ); any other than $HM is a real loop, so
# the test stops before a POST reaches it (kill: ctl runs inside $(...), where exit would end only that subshell).
# The header is read in bash, not by tr and awk. Two such headers fail.
host_guard() {
  local h l hm=''; h=$(command curl -s --cacert "$CERT" -b "$GJ" -D - -o /dev/null "$U/me")
  while IFS= read -r l; do
    l=${l%$'\r'}; [[ ${l,,} == 'x-conveyor-main: '* ]] && hm=${hm:+$hm$'\n'}${l#*: }
  done <<< "$h"
  [ "$hm" = "$HM" ] || { echo "FAIL: control_reaches_only_the_tests_host: the server's host main is '$hm', not $HM; nothing sent" >&2; kill "$$"; exit 1; }
}
ctl() {
  host_guard
  command curl -s --cacert "$CERT" -b "${2:-$A/ct}" -o "$M/ctl.out" -w '%{http_code}' -X POST -H "Origin: ${3:-$U}" \
    -H "Content-Type: ${4:-application/json}" --data-binary "$1" "$U/control"
}
# Every action names the record it is for: here the host file's one record, sample, on its main.
act() { jq -cn --arg a "$1" '{action: $a, args: $ARGS.positional, repo: "sample"}' --args -- "${@:2}"; }
fresh_control() { rm -f "$F/testissue-mark" "$F/conveyor-calls" "$F/unlabeled-calls" "$F/gh-calls" "$F/gh-writes" "$F/gh-pwd" "$F/gh-body" "$F/ssh-calls" "$F/conveyor-refuse" "$F/waiting" "$F/waiting-card" "$F/before" "$F/ssh-down" "$F/shut-none" "$F/shut-fails" "$F/shut-unlocked" "$F/flaky-saw" "$F/flaky-pwd"; }
calls() { cat "$F/conveyor-calls" 2>/dev/null; }

# The Board's account page, account.js, on a stub page (no server).
( fresh page 0
# The page: account.js, run on a stub page whose /me says member, removes the Users panel and never asks for the
# users; for an admin it keeps the panel and draws it from GET /users.
page_as() {
  node - "$HERE/../../dashboard/account.js" "$1" <<'EOF'
const src = require('fs').readFileSync(process.argv[2], 'utf8'), role = process.argv[3];
const el = () => ({ style: {}, children: [], dataset: {}, setAttribute() {}, addEventListener() {}, append(...c) { this.children.push(...c); }, replaceChildren(...c) { this.children = c; }, remove() { this.removed = true; } });
const els = {}, asked = [];
const document = { getElementById: (id) => (els[id] = els[id] || el()), createElement: el };
const json = (d) => Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(d) });
const window = { location: { assign() {}, origin: '' }, fetch(url) {
  asked.push(url);
  return url === 'me' ? json({ user: 'ana', role, created: null, lastLogin: null, mfa: false, password: true, devices: [] }) : json({ me: 'ana', users: [] });
} };
document.getElementById('panel-users').hidden = true; // as the old account page served it
// The Board's shared chip and text parts (app.js, parts/app-text.js), which account.js draws with: their words alone.
window.DASH_APP = { chip: (w, t) => Object.assign(document.createElement('span'), { className: `chip chip-${t}`, textContent: w }), text: { fill: (e, s) => Object.assign(e, { textContent: s }) } };
// The old account page loaded parts/ct-account.js first: its rules (sentFor, unnamed, qrSrc) alone, as it draws nothing with no document.
require('vm').runInNewContext(require('fs').readFileSync(require('path').join(require('path').dirname(process.argv[2]), 'parts/ct-account.js'), 'utf8'), { window, URLSearchParams });
require('vm').runInNewContext(src, { window, document });
const p = els['panel-users'];
setTimeout(() => console.log(`${asked.join(',')} ${p.removed ? 'removed' : p.hidden ? 'hidden' : 'shown'}`), 100);
EOF
}
# The old account page served the panel hidden (set above). v2's Account dialog draws nothing of the account until /me answers:
# dashboard-view.ct2-account.test.mjs.
[ "$(page_as member)" = 'me removed' ] || fail "member_does_not_see_the_users_panel: $(page_as member)"
[ "$(page_as admin)" = 'me,users shown' ] || fail "admin_sees_the_users_panel: $(page_as admin)"
# An admin resetting their own password keeps the page and its setup link: a reload would answer 401, go to /login and
# lose the only copy of the link. Another user's reset reloads as before. Either way the link is drawn on the page (in
# its box under the user).
reset_as() {
  node - "$HERE/../../dashboard/account.js" "$1" <<'EOF'
const src = require('fs').readFileSync(process.argv[2], 'utf8'), whom = process.argv[3];
const el = () => ({ style: {}, children: [], on: {}, attrs: {}, dataset: {}, classList: { add() {} }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(k, f) { this.on[k] = f; }, append(...c) { this.children.push(...c); }, replaceChildren(...c) { this.children = c; }, remove() { this.removed = true; } });
const els = {}, asked = [], made = [];
const document = { getElementById: (id) => (els[id] = els[id] || el()), createElement: () => { const e = el(); made.push(e); return e; } };
const json = (d) => Promise.resolve({ ok: true, status: 200, headers: { get: () => 'application/json' }, json: () => Promise.resolve(d) });
const u = (n) => ({ user: n, role: 'admin', created: null, lastLogin: null, mfa: false, password: true, devices: [] });
let reset = false, went = '';
const window = { location: { assign(to) { went = to; }, origin: 'https://example.com' }, setTimeout: () => 1, clearTimeout() {}, fetch(url, o) {
  asked.push(url + (o ? ':post' : ''));
  if (o) { reset = reset || whom === 'max'; return json({ link: '/setup#tok' }); }
  if (reset) return Promise.resolve({ ok: false, status: 401, text: () => Promise.resolve('') });
  return url === 'me' ? json(u('max')) : json({ me: 'max', users: [u('ana'), u('max')] });
} };
// The Board's shared chip and text parts (app.js, parts/app-text.js), which account.js draws with: their words alone.
window.DASH_APP = { chip: (w, t) => Object.assign(document.createElement('span'), { className: `chip chip-${t}`, textContent: w }), text: { fill: (e, s) => Object.assign(e, { textContent: s }) } };
// The old account page loaded parts/ct-account.js first: its rules (sentFor, unnamed, qrSrc) alone, as it draws nothing with no document.
require('vm').runInNewContext(require('fs').readFileSync(require('path').join(require('path').dirname(process.argv[2]), 'parts/ct-account.js'), 'utf8'), { window, URLSearchParams });
require('vm').runInNewContext(src, { window, document });
setTimeout(() => {
  // A reset acts on the second click: the first only arms the button (no browser dialog).
  const b = made.find((x) => x.attrs['aria-label'] === `Reset the password of ${whom}`);
  b.on.click(); b.on.click();
  setTimeout(() => console.log(`${asked.slice(2).join(',')} ${went || 'stayed'} ${made.some((e) => e.textContent === 'https://example.com/setup#tok')}`), 100);
}, 100);
EOF
}
[ "$(reset_as max)" = 'users:post stayed true' ] || fail "own_reset_keeps_its_setup_link: $(reset_as max)"
[ "$(reset_as ana)" = 'users:post,me,users stayed true' ] || fail "anothers_reset_reloads_the_page: $(reset_as ana)"
# Turning MFA on: while the recovery codes are on screen, the user's facts say the codes are on, not off as they were
# drawn with. Its mfa-on request names the user shown (as: GET /me's user and created), or the server cannot refuse it
# when another user has logged in since in another tab: the bug caught is an mfa-on sent with no as, or with an as whose created is lost (null).
mfa_turned_on() {
  node - "$HERE/../../dashboard/account.js" "$1" <<'EOF'
const src = require('fs').readFileSync(process.argv[2], 'utf8'), role = process.argv[3];
const el = () => ({ style: {}, children: [], on: {}, attrs: {}, dataset: {}, classList: { add() {} }, value: '123456', setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(k, f) { this.on[k] = f; }, append(...c) { this.children.push(...c); }, replaceChildren(...c) { this.children = c; }, replaceWith(n) { this.replacedBy = n; }, focus() {}, remove() { this.removed = true; } });
const els = {}, made = [];
const document = { getElementById: (id) => (els[id] = els[id] || el()), createElement: () => { const e = el(); made.push(e); return e; } };
const json = (d) => Promise.resolve({ ok: true, status: 200, headers: { get: () => 'application/json' }, json: () => Promise.resolve(d) });
let on = false, sentAs = 'none';
// created is a stamp() as the server gives it, not null: an as that drops it (null) is refused by the real server.
const u = () => ({ user: 'ana', role, created: '2026-01-02T03:04:05Z', lastLogin: null, mfa: on, password: true, devices: [] });
const window = { location: { assign() {}, origin: 'https://example.com' }, fetch(url, o) {
  if (!o) return json(url === 'me' ? u() : { me: 'ana', users: [u()] });
  if (JSON.parse(o.body).action === 'mfa-setup') return json({ secret: 'JBSWY3DPEHPK3PXP', uri: '' });
  on = true;
  sentAs = JSON.stringify(JSON.parse(o.body).as);
  return json({ recovery: ['1111-2222-3333-4444'] });
} };
const chips = (meta) => meta.children.filter((c) => /chip/.test(c.className)).map((c) => c.textContent).join('+');
const row = () => (role === 'admin' ? ` users:${chips(els['users-body'].children[0].children[0].children[1])}` : '');
// The Board's shared chip, text and time parts (app.js, parts/app-text.js), which account.js draws with: their words
// alone (stamp draws the account's Created time).
window.DASH_APP = { chip: (w, t) => Object.assign(document.createElement('span'), { className: `chip chip-${t}`, textContent: w }), text: { fill: (e, s) => Object.assign(e, { textContent: s }) }, stamp: () => 'then' };
// The old account page loaded parts/ct-account.js first: its rules (sentFor, unnamed, qrSrc) alone, as it draws nothing with no document.
require('vm').runInNewContext(require('fs').readFileSync(require('path').join(require('path').dirname(process.argv[2]), 'parts/ct-account.js'), 'utf8'), { window, URLSearchParams });
require('vm').runInNewContext(src, { window, document });
setTimeout(() => {
  const info = els['me-body'].children[1], before = chips(info);
  made.find((b) => b.attrs['aria-label'] === 'Turn on authenticator codes for your account').on.click();
  setTimeout(() => {
    made.filter((f) => f.on.submit).pop().on.submit({ preventDefault() {} });
    setTimeout(() => console.log(`${before} ${info.replacedBy ? chips(info.replacedBy) : 'unchanged'}${row()} ${els.note.textContent} as:${sentAs}`), 100);
  }, 100);
}, 100);
EOF
}
[ "$(mfa_turned_on member)" = 'Member+Authenticator codes off Member+Authenticator codes on Authenticator codes are on. as:{"user":"ana","created":"2026-01-02T03:04:05Z"}' ] || fail "mfa_on_redraws_the_users_facts: $(mfa_turned_on member)"
[ "$(mfa_turned_on admin)" = 'Admin+Authenticator codes off Admin+Authenticator codes on users:Admin+Authenticator codes on Authenticator codes are on. as:{"user":"ana","created":"2026-01-02T03:04:05Z"}' ] || fail "mfa_on_redraws_the_admins_own_row: $(mfa_turned_on admin)"
pass=$((pass + 6))
done_part
) & started page

( fresh standalone "${PORTS[1]}"; ready; control_setup; service_stubs
# Plan A9: the Board runs from its own files alone. Its release folder is no git checkout and holds only the
# Board's scripts, decision.sh and the page (no paths.sh, host-services.sh, peer-runtime.sh, .githooks/lib-workspaces.sh
# or test-hosts.json). The checkout is CONVEYOR_MAIN and has no conveyor/host.json: the host, its checkout and its
# ssh target are the ones this machine's host file (under XDG_CONFIG_HOME) names. It collects an open decision
# onto the page, reaches the host at that target, installs its own copy as the job (keeping CONVEYOR_MAIN and
# XDG_CONFIG_HOME), runs that job's loop (page copied from the release folder, no sync-install.sh), serves the page,
# records an answer and steers the loop.
# Bug caught: dashboard.sh died at its first line (`. paths.sh`), then found the host only through test-hosts.json
# and the checkout's conveyor/host.json, and the page and the job's script only in the checkout; the job it installed
# lost XDG_CONFIG_HOME. It must keep XDG_CACHE_HOME too: the job's account reads and their 429 deadline go in the
# folder the engine's guard and the Foreman's watcher use (issue 1087), and a job without it read another folder's.
SA=$M/standalone R=$M/standalone/release C=$HM
mkdir -p "$R/.claude/scripts" "$C/.claude/metrics" "$SA/config/conveyor" "$SA/userhome" "$SA/ws"
cp "$HERE"/../{dashboard*.sh,dashboard_server*.py,dashboard_stream.py,dashboard_limit*.py,dashboard_alerts.jq,dashboard_needs.json,decision.sh,hostfile.sh} "$R/.claude/scripts/"
cp -R "$HERE/../../dashboard" "$R/.claude/"
jq -n --arg m "$C" --arg l "$C/.claude/metrics/decisions.jsonl" '{host: "buildhost", ssh: "user@standalone", main: $m, records: [{repo: "sample", main: $m, ledger: $l}]}' > "$SA/config/conveyor/host.json"
[ ! -e "$C/conveyor/host.json" ] || fail "standalone setup: the checkout must have no conveyor/host.json"
dec d-alone "$ASKED" 'Standalone?' > "$C/.claude/metrics/decisions.jsonl"
: > "$M/rulings.jsonl"; fresh_control
# An array, not a function: `"${board[@]}" ... & PID=$!` is the command itself, so kill "$PID" stops the loop (a
# backgrounded function is a subshell, and the loop outlived the test).
board=(env -u CODEX_HOME CONVEYOR_MAIN="$C" HOME="$SA/userhome" XDG_CONFIG_HOME="$SA/config" XDG_CACHE_HOME="$SA/cache" PATH="$M/bin:$PATH" CONVEYOR_HOST_OS=Linux
  CONVEYOR_WORKSPACES="$SA/ws" CONVEYOR_SCRATCH="$SA/scratch" CONVEYOR_DASHBOARD_DIR="$SA/out" CONVEYOR_RULING_LOG="$M/rulings.jsonl"
  CONVEYOR_DASHBOARD_PORT="$PORT")
board() { "${board[@]}" "$@"; }
board timeout "$(loadlimit 120)" bash "$R/.claude/scripts/dashboard.sh" 2>"$SA/collect.err" || fail "standalone_board_collects: exited non-zero: $(cat "$SA/collect.err")"
sed -e '1s/^window\.DASH = //' -e '$s/;$//' "$SA/out/data.js" \
  | jq -e '.panels.needs.data.decisions | map(.id) == ["d-alone"]' >/dev/null \
  || fail "standalone_board_collects: the open decision is not on the page: $(head -c 600 "$SA/out/data.js")"
grep -q ' user@standalone ' "$F/ssh-calls" 2>/dev/null \
  || fail "standalone_board_reaches_the_host: no ssh to host.json's target: '$(cat "$F/ssh-calls" 2>/dev/null)'"
pass=$((pass + 2))
board bash "$R/.claude/scripts/dashboard.sh" --install >"$SA/install.out" 2>&1 \
  && grep -qF "ExecStart=\"$BASH\" \"$R/.claude/scripts/dashboard.sh\" --loop" "$SA/userhome/.config/systemd/user/dashboard.service" \
  && grep -qxF "Environment=\"XDG_CONFIG_HOME=$SA/config\"" "$SA/userhome/.config/systemd/user/dashboard.service" \
  && grep -qxF "Environment=\"XDG_CACHE_HOME=$SA/cache\"" "$SA/userhome/.config/systemd/user/dashboard.service" \
  && grep -qxF "Environment=\"CONVEYOR_MAIN=$C\"" "$SA/userhome/.config/systemd/user/dashboard.service" \
  || fail "standalone_board_installs: $(cat "$SA/install.out") $(cat "$SA/userhome/.config/systemd/user/dashboard.service" 2>/dev/null)"
pass=$((pass + 1))
# The job's loop, with the page server on this test's port. index.html goes first, so the one served is the loop's copy.
kill "$PID"; wait "$PID" 2>/dev/null; rm -f "$SA/out/index.html"
"${board[@]}" bash "$R/.claude/scripts/dashboard.sh" --loop >"$SA/loop.log" 2>&1 & PID=$!
wait_until 'command curl -s --cacert "$CERT" -o /dev/null "$U/login" || ! kill -0 "$PID" 2>/dev/null'
[ "$(login "$JAR" true standalone)" = 200 ] || fail "standalone_board_serves: login refused: $(cat "$M/login.out") $(cat "$SA/loop.log")"
GJ=$JAR
[ "$(curl -s -o /dev/null -w '%{http_code}' "$U/data.js")" = 200 ] || fail "standalone_board_serves: data.js is not served"
[ "$(curl -s -o "$SA/served.html" -w '%{http_code}' "$U/index.html")" = 200 ] && cmp -s "$SA/served.html" "$R/.claude/dashboard/index.html" \
  || fail "standalone_board_serves: /index.html is not the release folder's page: $(head -c 300 "$SA/served.html") $(cat "$SA/loop.log")"
# The cycle's end is written before the sync-install step, which a release folder has none of: the loop goes on quietly.
wait_until 'grep -q "\"lastCycleSec\":[0-9]" "$SA/out/.cycle" 2>/dev/null || ! kill -0 "$PID" 2>/dev/null'
# The loop's wait for its next cycle (its own sleep 60) begins once the step after the cycle's end is over.
wait_until 'pgrep -P "$PID" -f "^sleep 60\$" >/dev/null || ! kill -0 "$PID" 2>/dev/null' # sleep: the loop's own, named here to find it
grep -q '"lastCycleSec":[0-9]' "$SA/out/.cycle" && kill -0 "$PID" && ! grep -qE 'sync-install|unbound|No such file' "$SA/loop.log" \
  || fail "standalone_board_loops: $(cat "$SA/out/.cycle" 2>/dev/null) $(cat "$SA/loop.log")"
pass=$((pass + 4))
send 200 standalone_board_records_an_answer POST /answer "$(ans d-alone 'yes' "$ASKED")" $J "$U" "$H"
jq -e 'select(.id == "d-alone") | .answer == "yes" and .answeredAt != null' <(tail -1 "$C/.claude/metrics/decisions.jsonl") >/dev/null \
  && jq -e '.question == "Standalone?" and .answer == "yes"' "$M/rulings.jsonl" >/dev/null \
  || fail "standalone_board_records_an_answer: ledger $(tail -1 "$C/.claude/metrics/decisions.jsonl"); rulings $(cat "$M/rulings.jsonl")"
pass=$((pass + 1))
fresh_control
got=$(ctl "$(act pause)" "$JAR")
# The loop's live feed calls the host's conveyor.sh too, so the control call is found among its calls.
[ "$got" = 200 ] && calls | grep -qxF "CONVEYOR_MAIN=$HM control pause" && grep -q ' user@standalone bash -c ' "$F/ssh-calls" \
  || fail "standalone_board_steers_the_loop: answered $got '$(cat "$M/ctl.out")', ran '$(calls)' over '$(cat "$F/ssh-calls" 2>/dev/null)'"
pass=$((pass + 1))
# Bug it catches: the release folder has no conveyor/lib/paths.sh, and the server refused every --model a pattern scan
# was sent with, so the Tests page could not start a scan with the model the owner picked.
fresh_control
got=$(ctl "$(act pattern-scan --model claude:claude-opus-5-5:high)" "$JAR")
[ "$got" = 200 ] && grep -qxF "CONVEYOR_MAIN=$HM testaction pattern-scan --model claude:claude-opus-5-5:high" "$F/conveyor-calls" 2>/dev/null \
  || fail "standalone_board_scans_with_a_model: answered $got '$(cat "$M/ctl.out")', ran '$(calls)'"
pass=$((pass + 1))
done_part
) & started standalone

# Every part ended, and ran to its end (its pass count written last); the file's checks are theirs added up.
pass=0 bad=()
for p in "${PARTS[@]}"; do
  if wait "${p#*:}" && [ -s "$TOP/${p%%:*}/pass" ]; then pass=$((pass + $(cat "$TOP/${p%%:*}/pass"))); else bad+=("${p%%:*}"); fi
done
[ ${#bad[@]} -eq 0 ] || fail "these parts failed (their FAIL lines are above): ${bad[*]}"
# Nothing in the run reached the stand-in real host: its conveyor.sh was never called and its control record is unchanged.
[ ! -e "$RH/calls" ] && cmp -s "$RH/control.before" "$RH/main/conveyor/state/control.json" \
  || fail "real_host_untouched: calls '$(cat "$RH/calls" 2>/dev/null)', control record $(cat "$RH/main/conveyor/state/control.json")"
pass=$((pass + 1))
echo "PASS: dashboard-server ($pass checks)"
