# SPDX-License-Identifier: Apache-2.0
# The release privacy check for tracked files and commits since the last tag, with vendored-file handling (issue #4603).
# Sourced by commands/release-prep.sh, by lib/cardchecks.sh for relprivcommit(), and by lib/pushanyway.sh for
# quickprivacy().
declare -gA RELPRIV_VEND_FILES=() RELPRIV_VEND_COMMITS=()
# relmessage <commit>: the commit's message for the privacy check, with the email taken out of each Signed-off-by: or
# Co-authored-by: trailer whose last <email> is the commit's own author or committer email (case aside), which the
# commit already shows in its author fields. The rest of each such line, and every other email, is still checked.
# A trailer is a line of the message's trailer block: its last paragraph, when that is not the subject's and each of
# its lines is a `<token>: <value>` line or, after the first, one that starts with a space or tab (a folded value). Such
# a line anywhere else in the message is checked whole.
relmessage() {
  local m; m=$(git log -1 --format='%ae%n%ce' "$1") || return 1
  git log -1 --format=%B "$1" | RELA=${m%%$'\n'*} RELC=${m#*$'\n'} awk '
    BEGIN { a = tolower(ENVIRON["RELA"]); c = tolower(ENVIRON["RELC"]) }
    { l[NR] = $0 }
    END { n = NR; while (n > 0 && l[n] ~ /^[[:space:]]*$/) n--; s = n; while (s > 0 && l[s] !~ /^[[:space:]]*$/) s--
      t = s == 0 ? n + 1 : s + 1; for (i = s + 1; i <= n; i++) if (l[i] !~ /^[A-Za-z0-9][A-Za-z0-9-]*:/ && !(i > s + 1 && l[i] ~ /^[ \t]/)) t = n + 1
      for (i = 1; i <= NR; i++) { $0 = l[i]
        if (i >= t && tolower($0) ~ /^(signed-off-by|co-authored-by):/ && match($0, /<[^<>]*>[[:space:]]*$/)) {
          e = substr($0, RSTART + 1, RLENGTH - 1); sub(/>[[:space:]]*$/, "", e); e = tolower(e); if (e != "" && (e == a || e == c)) $0 = substr($0, 1, RSTART - 1) }
        print } }'
}
# Keep the live identities in the caller only. Send them to test scans by pipe, never in argv or a file.
relprivinit() {
  names || { _priverr="the privacy check could not read the pack's test paths"; return 1; }
  _privuser=$(id -un 2>/dev/null) && [ -n "$_privuser" ] \
    || { _priverr="the privacy check could not read the current account (id -un failed)"; return 1; }
  _privmail=$(git log --all --format='%ae%n%ce' "$1" -- 2>/dev/null | LC_ALL=C awk '!seen[$0]++') && [ -n "$_privmail" ] \
    || { _priverr="the privacy check could not read author and committer addresses from git log"; return 1; }
}
relprivtests() { # <terms> <file>...
  local _terms=$1 _err _rc
  shift
  _err=$(printf '%s\n%s\n' "$_privuser" "$_privmail" | "$HERE/privacy/check.sh" --test-files ${_terms:+--terms "$_terms"} "$@" 2>&1)
  _rc=$?
  if [ "$_rc" -gt 1 ]; then _priverr=${_err:-"privacy check exited $_rc"}; return 2; fi
  [ -z "$_err" ] || printf '%s\n' "$_err"
  return "$_rc"
}
# relvendored <sha> <vend-array-name> <nonvend-array-name> <test-array-name> <path>...
# Reads linguist-vendored from <sha>'s .gitattributes via git check-attr --source=<sha>, validates each
# (path, attr, value) triple and the total count, and splits paths by the rule for their added lines.
relvendored() {
  local _sha=$1 _pf _af _ef _err _p _a _v _n=0 _rc=0
  local -n _rv_vend=$2 _rv_nonvend=$3 _rv_tests=$4
  local -A _tests=()
  shift 4
  _rv_vend=() _rv_nonvend=() _rv_tests=()
  [ $# -gt 0 ] || return 0
  _pf=$(mktemp) && _af=$(mktemp) && _ef=$(mktemp) || { rm -f "${_pf:-}" "${_af:-}" "${_ef:-}"; return 1; }
  printf '%s\0' "$@" > "$_pf"
  if ! git check-attr --source="$_sha" -z --stdin linguist-vendored < "$_pf" > "$_af" 2> "$_ef"; then
    _err=$(cat "$_ef")
    rm -f "$_pf" "$_af" "$_ef"
    printf '%s\n' "${_err:-git check-attr failed}" >&2
    return 1
  fi
  testpaths -z < "$_pf" > "$_ef" || { rm -f "$_pf" "$_af" "$_ef"; return 1; }
  while IFS= read -r -d '' _p; do _tests["$_p"]=1; done < "$_ef"
  rm -f "$_ef"
  while IFS= read -r -d '' _p && IFS= read -r -d '' _a && IFS= read -r -d '' _v; do
    [ "$_a" = linguist-vendored ] || { _rc=1; break; }
    if [ -n "${_tests[$_p]:-}" ]; then _rv_tests+=("$_p")
    elif [ "$_v" = set ] || [ "$_v" = true ]; then _rv_vend+=("$_p")
    else _rv_nonvend+=("$_p"); fi
    _n=$((_n + 1))
  done < "$_af"
  rm -f "$_pf" "$_af"
  [ "$_rc" = 0 ] && [ "$_n" = "$#" ]
}
# reladdedlines <commit> <out-file> <path>...
# Writes added lines (their mark stripped, file headers excluded) for <path>... in <commit> to <out-file>.
# Git marks an added line with >, which starts no header line: by +, an added line "++ b/x" reads as the header +++ b/x.
# Fails closed on git show or grep errors (grep exit 1 means no added lines and succeeds).
reladdedlines() {
  local _c=$1 _out=$2 _pf _gf _rc _grc
  shift 2
  : > "$_out"
  [ $# -gt 0 ] || return 0
  _pf=$(mktemp) && _gf=$(mktemp) || { rm -f "${_pf:-}" "${_gf:-}"; return 1; }
  printf '%s\0' "$@" > "$_pf"
  xargs -0 git --literal-pathspecs show --format= --no-color --no-ext-diff --text -U0 --diff-merges=first-parent \
    --no-textconv --output-indicator-new='>' --no-renames "$_c" -- < "$_pf" > "$_gf"; _rc=$?
  rm -f "$_pf"
  if [ "$_rc" != 0 ]; then rm -f "$_gf"; return 1; fi
  LC_ALL=C grep -a '^>' "$_gf" | LC_ALL=C cut -c2- > "$_out"
  _grc=("${PIPESTATUS[@]}")
  rm -f "$_gf"
  [ "${_grc[0]}" -le 1 ] && [ "${_grc[1]}" = 0 ]
}
# _relpriv_parse <err-file> <map-name> [tmp-to-repo-map-name]
# Adds "privacy: passed over <n> hit(s) in <path>" lines to <map-name>; writes any other stderr line to stdout.
_relpriv_parse() {
  local _ef=$1 _line _n _p
  local -n _rp_dst=$2
  if [ -n "${3:-}" ]; then local -n _rp_alias=$3; fi
  while IFS= read -r _line || [ -n "$_line" ]; do
    if [[ $_line =~ ^privacy:\ passed\ over\ ([0-9]+)\ hits?\ in\ (.+)$ ]]; then
      _n=${BASH_REMATCH[1]} _p=${BASH_REMATCH[2]}
      if [ -n "${3:-}" ]; then _p=${_rp_alias["$_p"]:-$_p}; fi
      _rp_dst["$_p"]=$(( ${_rp_dst["$_p"]:-0} + _n ))
    else
      printf '%s\n' "$_line"
    fi
  done < "$_ef"
}
_relpriv_say() { # <map-name> <suffix>
  local -n _rs_m=$1
  local _f _total=0 _parts=() _s
  [ "${#_rs_m[@]}" -gt 0 ] || return 0
  while IFS= read -r _f; do
    _total=$((_total + _rs_m["$_f"]))
    _parts+=("$_f (${_rs_m["$_f"]})")
  done < <(printf '%s\n' "${!_rs_m[@]}" | LC_ALL=C sort)
  _s=$(printf ', %s' "${_parts[@]}")
  echo "conveyor: release: the privacy check passed over $_total hit$([ "$_total" = 1 ] || echo s) in vendored files$2: ${_s:2}"
}
relprivacy_report() { # [<last tag>]
  _relpriv_say RELPRIV_VEND_FILES ""
  [ -z "${1:-}" ] || _relpriv_say RELPRIV_VEND_COMMITS " in commits since $1"
}
# relprivcommit <commit> <the commit whose .gitattributes counts> <terms> <temporary folder> [<check.sh's option for
# vendored files>]: checks a commit's message and added lines, for relprivacy() and the push of a card to GitHub
# (cc_privacy_check(), lib/cardchecks.sh). 0 clean, 1 something found, 2 the check failed. Adds its passed-over counts to
# RELPRIV_VEND_COMMITS.
relprivcommit() {
  local _vopt=${5:---vendored} _c=$1 _terms=$3 _td=$4 _cf=$4/cp _mf=$4/msg _verr=$4/verr _rc _rc1=0 _rc2=0 _i _off _p
  local _cpaths=() _cvend=() _cnonvend=() _ctests=() _vfiles=() _batch=()
  local -A _alias=()
  _priverr=''
  git show --name-only -z --format= --diff-merges=first-parent --no-renames "$_c" -- \
    ':(icase,glob,exclude)**/*.'{gif,mp4,png,jpg,jpeg,webm,webp} > "$_cf" 2>/dev/null || return 2
  mapfile -d '' -t _cpaths < "$_cf"
  relvendored "$2" _cvend _cnonvend _ctests "${_cpaths[@]}" 2>/dev/null || return 2
  if ! relmessage "$_c" > "$_mf" || ! reladdedlines "$_c" "$_td/nv" "${_cnonvend[@]}" || ! cat "$_td/nv" >> "$_mf"; then
    _rc1=2
  else
    "$HERE/privacy/check.sh" ${_terms:+--terms "$_terms"} - < "$_mf" > /dev/null 2>&1; _rc1=$?
  fi
  if [ "${#_ctests[@]}" -gt 0 ]; then
    reladdedlines "$_c" "$_td/tests" "${_ctests[@]}" || return 2
    relprivtests "$_terms" "$_td/tests" > /dev/null; _rc=$?
    [ "$_rc" -le 1 ] || return 2
    [ "$_rc" = 0 ] || [ "$_rc1" != 0 ] || _rc1=1
  fi
  if [ "${#_cvend[@]}" -gt 0 ]; then
    for _i in "${!_cvend[@]}"; do
      _p=$_td/v$_i
      if ! reladdedlines "$_c" "$_p" "${_cvend[$_i]}"; then _rc2=2; break; fi
      if [ -s "$_p" ]; then _vfiles+=("$_p"); _alias["$_p"]=${_cvend[$_i]}; fi
    done
    if [ "$_rc2" != 2 ] && [ "${#_vfiles[@]}" -gt 0 ]; then
      for ((_off = 0; _off < ${#_vfiles[@]}; _off += 200)); do
        _batch=("${_vfiles[@]:_off:200}")
        "$HERE/privacy/check.sh" ${_terms:+--terms "$_terms"} "$_vopt" "${_batch[@]}" > /dev/null 2> "$_verr"; _rc=$?
        if [ "$_rc" = 0 ] || [ "$_rc" = 1 ]; then
          _relpriv_parse "$_verr" RELPRIV_VEND_COMMITS _alias > /dev/null
          [ "$_rc" = 0 ] || [ "$_rc2" = 2 ] || _rc2=1
        else
          _rc2=2
        fi
      done
    fi
  fi
  case "$_rc1:$_rc2" in 0:0) return 0 ;; [01]:[01]) return 1 ;; *) return 2 ;; esac
}
# relprivwhere, given what relprivcommit() was: names the files whose added lines hold what relprivcommit() found in the
# commit, from the paths it left in the folder, or "its message".
relprivwhere() {
  local _p _all=() _wvend=() _wnonvend=() _wtests=() _at=()
  mapfile -d '' -t _all < "$4/cp"
  relvendored "$2" _wvend _wnonvend _wtests "${_all[@]}" 2>/dev/null || { echo "its files"; return; }
  for _p in "${_wtests[@]}"; do
    reladdedlines "$1" "$4/one" "$_p" && relprivtests "$3" "$4/one" > /dev/null || _at+=("$_p")
  done
  for _p in "${_wnonvend[@]}"; do
    reladdedlines "$1" "$4/one" "$_p" && "$HERE/privacy/check.sh" ${3:+--terms "$3"} "$4/one" > /dev/null 2>&1 || _at+=("$_p")
  done
  for _p in "${_wvend[@]}"; do
    reladdedlines "$1" "$4/one" "$_p" && "$HERE/privacy/check.sh" ${3:+--terms "$3"} "$5" "$4/one" > /dev/null 2>&1 || _at+=("$_p")
  done
  [ "${#_at[@]}" != 0 ] || _at=("its message")
  _p=$(printf ', %s' "${_at[@]}"); echo "${_p:2}"
}
# Set the caller's pmode and terms. A missing named file blocks both commands in a public repository.
relprivacyenabled() {
  terms=$(termsfile)
  pmode=$(privmode)
  [ "$pmode" = public ] || return 1
  if [ -z "$terms" ] && termsnamed; then
    why+=("the host file's terms file cannot be read, so the privacy check cannot be made")
    return 1
  fi
}
# Prep can run from a checkout behind the fetched head, or test the landing branch.
relprepprivacy() {
  local terms pmode why=() allow=() passed=() dir rc
  if relprivacyenabled; then
    [[ -z $terms || $terms = /* ]] || terms=$PWD/$terms
    dir=$(mktemp -d) || { echo "conveyor: release-prep: the privacy check could not make a temporary folder" >&2; return 1; }
    if git worktree add -q --detach "$dir/wt" "$1"; then
      (
        cd "$dir/wt" || exit 1
        relprivacy "$1" "$2" "$terms" '' prep || exit 1
        [ "${#why[@]}" = 0 ] || { printf 'conveyor: release-prep: %s\n' "${why[@]}" >&2; exit 1; }
      )
      rc=$?
      git worktree remove --force "$dir/wt" && rmdir "$dir" || return 1
      return "$rc"
    fi
    rmdir "$dir"
    return 1
  fi
  [ "${#why[@]}" = 0 ] || { printf 'conveyor: release-prep: %s\n' "${why[@]}" >&2; return 1; }
}
relprivacyhits() {
  local line
  while IFS= read -r line; do why+=("$1: $line"); done <<< "$2"
}
# relprivacy <sha> <last> <terms> [<base>] [prep]: checks tracked files and commits since <last>, appending reasons to caller's why
# and allow-listed commits to caller's passed (reading caller's allow). Records passed-over counts in
# RELPRIV_VEND_FILES and RELPRIV_VEND_COMMITS without ever printing matched text. With <base>, a commit or tree, only the
# files that <sha> adds or changes since then are checked, an empty <last> means each commit of <sha>, a commit's
# reason names its files, and a private term in a vendored file is found too (quickprivacy(), lib/pushanyway.sh).
relprivacy() {
  local _vopt=--vendored${4:+-emails} _sha=$1 _last=$2 _terms=$3 _base=${4:-} _td _lf _vout _verr _err _other _out _msg _rc _c _bad
  local _tracked=() _tvend=() _tnonvend=() _list=(ls-files -z)
  [ -z "$_base" ] || _list=(diff --name-only -z --no-renames --diff-filter=d "$_base" "$_sha" --)
  RELPRIV_VEND_FILES=() RELPRIV_VEND_COMMITS=()
  local _privuser _privmail _priverr='' _ttests=() _off
  relprivinit "$_sha" || { why+=("$_priverr"); return 0; }
  _td=$(mktemp -d) || { why+=("the privacy check could not make a temporary folder"); return 0; }
  _lf=$_td/ls _vout=$_td/vout _verr=$_td/verr
  if ! git "${_list[@]}" > "$_lf"; then
    why+=("the tracked files could not be listed for the privacy check")
    rm -rf "$_td"; return 0
  fi
  mapfile -d '' -t _tracked < "$_lf"
  if ! relvendored "$_sha" _tvend _tnonvend _ttests "${_tracked[@]}" 2> "$_td/attrerr"; then
    _err=$(cat "$_td/attrerr")
    why+=("the privacy check could not read linguist-vendored attributes from ${_sha:0:12}: ${_err:0:300}")
    rm -rf "$_td"; return 0
  fi
  # A name that starts with - gets ./ before it: check.sh reads - as its stdin, and --json as an option.
  _tnonvend=("${_tnonvend[@]/#-/./-}") _tvend=("${_tvend[@]/#-/./-}")
  _bad=()
  _ttests=("${_ttests[@]/#-/./-}")
  for ((_off = 0; _off < ${#_ttests[@]}; _off += 200)); do
    relprivtests "$_terms" "${_ttests[@]:_off:200}" > "$_td/testout"; _rc=$?
    if [ "$_rc" = 1 ]; then _bad+=("$(cat "$_td/testout")")
    elif [ "$_rc" != 0 ]; then _bad+=("$_priverr"); fi
  done
  if [ "${#_tnonvend[@]}" -gt 0 ]; then
    _out=$(printf '%s\0' "${_tnonvend[@]}" | xargs -0 "$HERE/privacy/check.sh" ${_terms:+--terms "$_terms"} 2>&1); _rc=$?
    [ "$_rc" = 0 ] || _bad+=("${_out:-privacy check exited $_rc}")
  fi
  if [ "${#_tvend[@]}" -gt 0 ]; then
    printf '%s\0' "${_tvend[@]}" | xargs -0 "$HERE/privacy/check.sh" ${_terms:+--terms "$_terms"} "$_vopt" > "$_vout" 2> "$_verr"; _rc=$?
    _relpriv_parse "$_verr" RELPRIV_VEND_FILES > "$_td/other"
    _other=$(cat "$_td/other")
    if [ "$_rc" != 0 ]; then
      [ ! -s "$_vout" ] || _bad+=("$(cat "$_vout")")
      [ -z "$_other" ] || _bad+=("$_other")
      [ -s "$_vout" ] || [ -n "$_other" ] || _bad+=("privacy check exited $_rc")
    fi
  fi
  for _msg in "${_bad[@]}"; do
    relprivacyhits "the privacy check finds something in the tracked files, or cannot read one" "$_msg"
  done
  if [ -n "$_last$_base" ]; then
    git rev-list "$_sha" ${_last:+"^$_last"} > "$_td/revs" || why+=("the commits could not be listed for the privacy check")
    while read -r _c; do
      relprivcommit "$_c" "$_sha" "$_terms" "$_td" "$_vopt"; _rc=$?
      case $_rc in
        0) ;;
        1)
          if [[ " ${allow[*]} " == *" $_c "* ]]; then passed+=("$_c")
          elif [ "${5:-}" = prep ]; then
            echo "conveyor: release-prep: the privacy check found a hit in pushed commit ${_c:0:12}. Release needs the owner's yes with --allow-commit ${_c:0:12}."
          else
            why+=("the privacy check finds something in commits${_last:+ since $_last}: ${_c:0:12}${_base:+ ($(relprivwhere "$_c" "$_sha" "$_terms" "$_td" "$_vopt"))} (run conveyor/privacy/check.sh on each to see where)")
          fi ;;
        *)
          why+=("the privacy check finds something in commits${_last:+ since $_last}: ${_c:0:12} (the check failed${_priverr:+: $_priverr})") ;;
      esac
    done < "$_td/revs"
  fi
  rm -rf "$_td"
}
