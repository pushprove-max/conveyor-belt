# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/install.sh: Board virtualenv and conveyor-term user-service helpers.

# Validates each package in BOARD_PKGS imports cleanly from the Board's virtualenv after filling from <req>.
# Skips wsproto and h11 when terminal mode is off (matching doctor()).
boardpkgs_ok() { # [requirements.txt]
  local req=${1:-$BOARD_REQ} p tmode='' tf=''
  { declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh"; } && tf=$(termpolicy 2>/dev/null) && tmode=$(termmode "$tf" 2>/dev/null) || tmode=''
  for p in $BOARD_PKGS; do
    if [ "$tmode" = off ] && { [ "$p" = wsproto ] || [ "$p" = h11 ]; }; then continue; fi
    "$BOARD_VENV/bin/python3" -c "import $p" 2>/dev/null \
      || { echo "conveyor: the Board's virtualenv $BOARD_VENV lacks $p after filling from $req" >&2; return 1; }
  done
}
# Ensures the Board's virtualenv exists with pip and every package in BOARD_PKGS, filling from <req> with hashes
# verified. Re-syncs when <req>'s content hash differs from the recorded stamp (including version bumps or packages not
# in BOARD_PKGS). Pass "force" (as setup() does) to run pip even when the stamp matches and every package imports.
boardvenv_sync() { # <requirements.txt> [force]
  local req=${1:-$BOARD_REQ} force=${2:-} stamp=$BOARD_VENV/.requirements.sha256 h='' tmp=''
  [ -f "$req" ] || { echo "conveyor: the Board's requirements file $req is missing" >&2; return 1; }
  h=$(p_sha256 < "$req") || { echo "conveyor: the Board's requirements file $req could not be hashed" >&2; return 1; }
  if [ "$force" != force ] && [ -x "$BOARD_VENV/bin/python3" ] \
    && [ -f "$stamp" ] && [ "$(<"$stamp")" = "$h" ] 2>/dev/null \
    && boardpkgs_ok "$req" >/dev/null 2>&1; then
    return 0
  fi
  # A virtualenv with no pip is what python3 -m venv leaves when ensurepip fails (no python3-venv): it is made again.
  { "$BOARD_VENV/bin/python3" -c 'import pip' 2>/dev/null || python3 -m venv --clear "$BOARD_VENV"; } \
    && "$BOARD_VENV/bin/python3" -m pip install -q --require-hashes -r "$req" \
    || { echo "conveyor: the Board's virtualenv $BOARD_VENV could not be filled from $req" >&2; return 1; }
  boardpkgs_ok "$req" || return 1
  tmp=$(mktemp "$stamp.XXXXXX") && printf '%s\n' "$h" > "$tmp" && mv -f "$tmp" "$stamp" \
    || { [ -z "${tmp:-}" ] || rm -f "$tmp"; echo "conveyor: the Board's requirements stamp $stamp could not be written" >&2; return 1; }
}
# Returns the .claude/scripts directory for conveyor-term: the installed $VERSIONS/<commit> copy when present,
# else this checkout's copy.
termservice_scripts() { # [<commit>]
  local c=${1:-}
  [ -n "$c" ] || enginepin c 2>/dev/null || c=''
  if [ -n "$c" ] && [ -f "$VERSIONS/$c/.claude/scripts/dashboard_term_service.sh" ]; then
    printf '%s\n' "$VERSIONS/$c/.claude/scripts"
  else
    printf '%s\n' "${HERE%/*}/.claude/scripts"
  fi
}
# Ensures the conveyor-term user service is installed and up to date when terminal mode is not off and tmux passes
# probe and -D checks. Records the installed unit/plist in USES so prune() protects its engine version. Warns without
# failing on malformed policy, missing jq, incompatible tmux, or install failure, so Board restarts and setup finish.
termservice_ensure() { # <scripts-dir>
  local scripts=${1:-} svc mode rc=0 f out bin='' line qsvc unit=''
  [ -n "$scripts" ] && svc=$scripts/dashboard_term_service.sh
  [ -n "${svc:-}" ] && [ -f "$svc" ] || return 0
  declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh" || return 0
  f=$(termpolicy) || return 0
  mode=$(termmode "$f") || rc=$?
  if [ "$rc" = 2 ]; then
    echo "warning: conveyor-term was not installed because terminal policy file $f could not be checked without jq; fix: install jq and run /conveyor-belt:setup" >&2
    return 0
  elif [ "$rc" != 0 ]; then
    echo "warning: conveyor-term was not installed because terminal policy file $f is invalid${mode:+ ($mode)}; fix: run conveyor.sh doctor to see the rewrite command" >&2
    return 0
  fi
  [ "$mode" != off ] || return 0
  if ! out=$(bash "$svc" probe 2>&1); then
    echo "warning: conveyor-term was not installed because tmux 3.2 or newer is missing or incompatible${out:+ (${out//$'\n'/; })}; fix: run /conveyor-belt:setup, or install tmux (brew install tmux, or sudo apt install tmux)" >&2
    return 0
  fi
  while IFS= read -r line; do
    case $line in tmux=?*) bin=${line#tmux=}; break ;; esac
  done <<<"$out"
  if ! out=$(termfgprobe "$bin" 2>&1); then
    echo "warning: conveyor-term was not installed because tmux does not support -D${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)" >&2
    return 0
  fi
  local sd_rc=0
  systemd_user_ok || sd_rc=$?
  [ "$sd_rc" -ne 2 ] || return 0
  if [ "$sd_rc" -ne 0 ]; then
    printf -v qsvc '%q' "$svc"
    echo "warning: conveyor-term was not installed because systemd --user is not available; no unit was written or service stopped" >&2
    echo "warning: run conveyor-term in the foreground instead: bash $qsvc run" >&2
    return 0
  fi
  if ! out=$(bash "$svc" install </dev/null 2>&1); then
    printf -v qsvc '%q' "$svc"
    echo "warning: conveyor-term service could not be installed${out:+ (${out//$'\n'/; })}; fix: run bash $qsvc install" >&2
    return 0
  fi
  # shellcheck source=/dev/null # $svc is chosen at run time (versioned or checkout dashboard_term_service.sh)
  if unit=$(set --; . "$svc" 2>&1 && term_unit_path 2>&1) && [ -n "$unit" ]; then
    mkdir -p "${USES%/*}" 2>/dev/null || :
    grep -qxF "$unit" "$USES" 2>/dev/null || echo "$unit" >> "$USES" \
      || echo "warning: could not record $unit in $USES for prune() protection" >&2
  else
    echo "warning: could not resolve conveyor-term unit path from $svc${unit:+ (${unit//$'\n'/; })} for prune() protection" >&2
  fi
  echo "conveyor: ensured the conveyor-term service from $svc"
}
