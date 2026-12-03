# SPDX-License-Identifier: Apache-2.0
# Sourced by foreman.sh after lib.sh (records, record_of, repo_slug) and filing-cause.sh, whose readers cut and read
# the command here as the filing checks read it (filing_parts, filing_cmd, heredocs, cd_dir, toplevel, shell_word).
# filing_targets <hook input> <records, as records prints them>: the records a filing command files in, "<repo> TAB
# <main>" each once, so foreman.sh filing marks and holds only those, and no other project's record. Each issue's part
# (filing_parts) is read at its filing command (filing_cmd): an issue filed with -R or --repo, or a `gh api`, curl or
# wget post to one issues list, is the record of that repository (record_of); `ask <project> testissue` the record of
# that name; one with neither the record of the checkout the command is in at that point (filing_checkout: the hook
# input's cwd, else this folder, moved by the `cd` commands before it, cd_dir). A repository with no record prints
# nothing for it: no record builds its issues. Nonzero, with what was not read on stdout, for a command it cannot read
# (filing_target), a folder cd_dir cannot know, a command that names GH_REPO (gh files where its value says), or one
# with a here-document whose word is not quoted and a `$(...)` or backquote part.
filing_targets() {
  local -x LC_ALL=C
  local cmd d pre p t parts=() bo j jc ja out=''
  cmd=$(jq -r '.tool_input.command // ""' <<<"$1" 2>/dev/null) || { echo 'the hook input was not read'; return 1; }
  [[ $cmd != *GH_REPO* ]] || { echo 'the command names GH_REPO'; return 1; }
  # The body of a here-document whose word is not quoted runs each `$(...)` and backquote part in it, which
  # filing_parts does not read (it reads no body): such a command is not read.
  t=$(uncommented "$cmd"); t=$(unquoted "$t")
  [[ ! $t =~ \<\<-?[[:space:]]*[A-Za-z_] || $cmd != *[\`]* && $cmd != *'$('* ]] || { echo 'a here-document whose word is not quoted, in a command with a $(...) or backquote part'; return 1; }
  d=$(jq -r '.cwd // empty | strings' <<<"$1" 2>/dev/null); [ -n "$d" ] || d=$PWD
  mapfile -d '' parts < <(filing_parts "$cmd"); printf -v t '%s' "${parts[@]}"; pre=${cmd:0:${#cmd} - ${#t}}
  for p in "${parts[@]}"; do
    # bo: the text before the part without its here-document bodies, its last line break kept, as filing_read reads it.
    bo=$(heredocs "$pre" 0); [[ $pre != *$'\n' ]] || bo+=$'\n'
    j=$(heredocs "$p" 0); j=${j//$'\\\n'/}
    jc=$(filing_cmd "$j"); ja=${j%%"$jc"*}
    t=$(filing_target "$jc") || { printf '%s, in: %s' "$t" "$jc"; return 1; }
    case $t in
      R$'\t'*) out+=$(record_of "${t#*$'\t'}" "$2")$'\n' ;;
      N$'\t'*) out+=$(awk -F'\t' -v r="${t#*$'\t'}" '$1 == r' <<<"$2")$'\n' ;;
      C) t=$(cd_dir "$d" "$j" "${#ja}" "$bo"); [ -n "$t" ] || { printf 'the folder it runs in is not known, in: %s' "$jc"; return 1; }
        t=$(filing_checkout "$t" "$2") || { printf '%s' "$t"; return 1; }
        out+=$t$'\n' ;;
    esac
    pre+=$p
  done
  grep -v '^$' <<<"$out" | awk '!seen[$0]++'
  return 0
}
# filing_checkout <folder> <records>: the record of the checkout the folder is in: the record of its remote's
# repository, else the record whose main is that checkout (a worktree of it too); nonzero, saying why, when neither.
filing_checkout() {
  local top v m rec main
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || { printf 'the folder %s is no git checkout' "$1"; return 1; }
  if v=$(repo_slug "$top"); then record_of "$v" "$2"; return 0; fi
  m=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); m=${m%/.git}
  while IFS=$'\t' read -r rec main; do [ -n "$main" ] && [ "$main" -ef "$m" ] && { printf '%s\t%s\n' "$rec" "$main"; return 0; }; done <<<"$2"
  printf "the checkout %s has no remote and is no record's main" "$top"; return 1
}
# filing_words <simple command>: FW, its words as Bash reads them (shell_word), its redirections left out (each
# `<file`, `> file`, `2>&1`, `<<'EOF'` and the like; one joined to a word ends it). A word that holds an expansion
# (word_expands) or a `<(`/`>(` process substitution is FW_X: its value is not known. An option word with an expansion keeps its plain name before it, then FW_X
# (`--body="$(cat a.md)"` is `--body=` FW_X, `-b"$x"` is `-b` FW_X), so an option whose value is not needed is read.
# The words are found in the command with its quoted text made x (unquoted) and then the inside of each `(...)` part
# (toplevel), so a quoted blank or one in a `$(...)` part cuts no word.
FW=() FW_X=$'\001'
filing_words() {
  local -x LC_ALL=C
  local s=$1 m i=0 n=${#1} st w mw j skip=0 re='^[0-9]*(<<<|<<-?|<>|[<>]&|&>>?|>>?\|?|<)(.*)$'
  m=$(unquoted "$s"); m=$(toplevel "$m"); FW=()
  while ((i < n)); do
    [[ ${m:i:1} != [[:space:]] ]] || { i=$((i + 1)); continue; }
    st=$i
    while ((i < n)) && [[ ${m:i:1} != [[:space:]] ]]; do [ "${m:i:1}" != '\' ] || i=$((i + 1)); i=$((i + 1)); done
    w=${s:st:i-st} mw=${m:st:i-st}
    # Bash ends a word, and a redirect's target, at an unquoted `<`, `>` or `&>` that starts no `<(`/`>(` process
    # substitution (dw_word): `--title</dev/null>` is `--title`, `</dev/null` and a `>` whose target is the next word.
    # The walk goes on from that cut, so the `/dev/null` Bash takes for that target is no argument of gh.
    j=0; [[ $mw =~ $re ]] && j=$((${#mw} - ${#BASH_REMATCH[2]}))
    for ((; j < ${#mw}; j++)); do
      [ "${mw:j:1}" != '\' ] || { j=$((j + 1)); continue; }
      [[ ${mw:j:1} == [\<\>] && ${mw:j+1:1} != '(' ]] || continue
      [ "$j" = 0 ] || [ "${mw:j-1:1}" != '&' ] || j=$((j - 1))
      ((j > 0)) && { w=${w:0:j} mw=${mw:0:j} i=$((st + j)); }
      break
    done
    if ((skip)); then skip=0; continue; fi
    if [[ $mw =~ $re ]]; then [ -n "${BASH_REMATCH[2]}" ] || skip=1; continue; fi
    if [[ $mw == *[\<\>]* ]]; then FW+=("$FW_X")
    elif ! word_expands "$w"; then FW+=("$(shell_word "$w")")
    elif [[ $w =~ ^(--?[A-Za-z][A-Za-z0-9-]*=?) ]]; then FW+=("${BASH_REMATCH[1]}$FW_X")
    else FW+=("$FW_X"); fi
  done
}
# word_expands <word>: 0 when the shell word has a `$` or a backquote outside single quotes and outside a `$'...'`
# quote (`"$repo"`, `a$b`), which Bash expands; a backslash before one escapes it.
word_expands() {
  local -x LC_ALL=C
  local s=$1 i=0 c q=''
  while ((i < ${#s})); do
    c=${s:i:1} i=$((i + 1))
    case $q:$c in
      s:"'" | a:"'" | d:'"') q='' ;;
      s:* ) ;;
      a:'\' ) i=$((i + 1)) ;;
      a:* ) ;;
      :"'") q=s ;;
      :'"') q=d ;;
      *:'\') i=$((i + 1)) ;;
      :'$') if [ "${s:i:1}" = "'" ]; then q=a i=$((i + 1)); else return 0; fi ;;
      d:'$' | *:'`') return 0 ;;
    esac
  done
  return 1
}
# filing_target <simple command>: where the filing command files, one line: "R TAB <owner/name>" for a repository it
# names, "N TAB <record>" for `ask <record> testissue`, "C" for the checkout it runs in. It reads only these programs:
# gh or gh-write (maybe with a path), `conveyor.sh gh-write` and `conveyor.sh testissue` (maybe after `bash`), `ask`
# (maybe after foreman.sh), curl and wget. Any other start (a `NAME=value` word, a wrapper such as env or timeout, a
# script) is not read: nonzero, saying what was not read.
filing_target() {
  filing_words "$1"
  case ${FW[0]-} in
    gh | */gh | gh-write | */gh-write) filing_gh 1 ;;
    *conveyor.sh) case ${FW[1]-} in gh-write) filing_gh 2 ;; testissue) echo C ;; *) echo "conveyor.sh ${FW[1]-}"; return 1 ;; esac ;;
    bash) case ${FW[1]-}:${FW[2]-} in
        *conveyor.sh:gh-write) filing_gh 3 ;; *conveyor.sh:testissue) echo C ;; *foreman.sh:ask) filing_ask 3 ;;
        *) echo "bash ${FW[1]-}"; return 1 ;;
      esac ;;
    *foreman.sh) [ "${FW[1]-}" = ask ] || { echo "foreman.sh ${FW[1]-}"; return 1; }; filing_ask 2 ;;
    ask) filing_ask 1 ;;
    curl | */curl | wget | */wget) filing_url 1 curl ;;
    "$FW_X") echo 'a program made by an expansion'; return 1 ;;
    *) echo "the program ${FW[0]-}"; return 1 ;;
  esac
}
# filing_ask <i>: FW from word i is `<record> testissue`: "N TAB <record>".
filing_ask() {
  [[ ${FW[$1]-} =~ ^[A-Za-z0-9._-]+$ && ${FW[$1 + 1]-} == testissue ]] || { echo "ask ${FW[$1]-} ${FW[$1 + 1]-}"; return 1; }
  printf 'N\t%s\n' "${FW[$1]}"
}
# filing_gh <i>: gh's arguments, FW from word i, as gh reads them: `issue create` (or `new`) with only gh issue
# create's own options, each with its value taken as gh takes it (`--title <v>`, `--title=<v>`, `-t <v>`, `-t<v>`), so a
# title such as `-Rexample/beta` is a title, not a repository; `-R` or `--repo` names the repository (one, written
# owner/name). `gh api` is read by filing_url. An option gh issue create does not have, a word made by an expansion where
# gh reads an option or the subcommand, a third word, or two repositories: not read.
filing_gh() {
  local i=$1 n=${#FW[@]} w dd='' r=() p=()
  while ((i < n)); do
    w=${FW[i]}; i=$((i + 1))
    if [ -n "$dd" ] || [[ $w != -?* ]]; then
      [ "${#p[@]}" != 0 ] || [ "$w" != api ] || { filing_url "$i"; return; }
      p+=("$w"); continue
    fi
    case $w in
      --) dd=1 ;;
      -R | --repo) ((i < n)) || { echo "$w with no value"; return 1; }; r+=("${FW[i]}"); i=$((i + 1)) ;;
      --repo=*) r+=("${w#--repo=}") ;;
      -R?*) w=${w#-R}; r+=("${w#=}") ;;
      -[abFlmpTt] | --assignee | --body | --body-file | --label | --milestone | --project | --recover | --template | --title)
        ((i < n)) || { echo "$w with no value"; return 1; }; i=$((i + 1)) ;;
      -[abFlmpTt]?* | --assignee=* | --body=* | --body-file=* | --label=* | --milestone=* | --project=* | --recover=* | --template=* | --title=*) ;;
      -e | -w | -h | --editor | --web | --help) ;;
      *) echo "the gh option ${w//$FW_X/<expansion>}"; return 1 ;;
    esac
  done
  [ "${#p[@]}" = 2 ] && [ "${p[0]}" = issue ] && [[ ${p[1]} == create || ${p[1]} == new ]] \
    || { echo "gh ${p[*]//$FW_X/<expansion>}"; return 1; }
  mapfile -t r < <(printf '%s\n' "${r[@]}" | awk 'NF && !seen[$0]++')
  case ${#r[@]} in
    0) echo C ;;
    1) [[ ${r[0]} =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || { echo "the repository ${r[0]//$FW_X/<expansion>}"; return 1; }; printf 'R\t%s\n' "${r[0]}" ;;
    *) echo "two repositories: ${r[*]//$FW_X/<expansion>}"; return 1 ;;
  esac
}
# filing_url <i> [curl]: a post to one repository's issues list, named by FW from word i (`repos/<owner>/<name>/issues`,
# maybe after `/` or https://api.github.com/): "R TAB <owner/name>". A word made by an expansion, no such list or two,
# or (for curl and wget) an option that reads more requests from a file (-K, --config, -i, --input-file) or adds one
# (--next, -:): not read.
filing_url() {
  local w s=() re='^(https://api\.github\.com/|/)?repos/([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/issues/?([?#].*)?$'
  for w in "${FW[@]:$1}"; do
    [[ $w != *"$FW_X"* ]] || { echo "a word made by an expansion: ${w//$FW_X/<expansion>}"; return 1; }
    [ -z "${2-}" ] || case $w in -K* | --config* | -i | -i?* | --input-file* | --next | -:) echo "the option $w"; return 1 ;; esac
    [[ $w =~ $re ]] && s+=("${BASH_REMATCH[2]}")
  done
  mapfile -t s < <(printf '%s\n' "${s[@]}" | awk 'NF && !seen[$0]++')
  case ${#s[@]} in
    1) printf 'R\t%s\n' "${s[0]}" ;;
    0) echo 'no issues list it posts to'; return 1 ;;
    *) echo "two issues lists: ${s[*]}"; return 1 ;;
  esac
}
# filing_bad <repo> <main> <output> <exit status> <what ran>: adds to the caller's bad the record, its main and why the
# command failed there: the output's last line, else (it printed nothing, as a host that does not answer may) what ran
# and its exit status, so a refusal never gives an empty reason.
filing_bad() {
  local l=${3##*$'\n'}
  [ -n "${l//[[:space:]]/}" ] || l="$5 printed nothing (exit $4)"
  bad+=("$1 (record main $2: $l)")
}
# filing_left <hook input> <records> <records queue_again left held, space-separated>: of those, FILING_OWN holds the
# ones this filing files in (filing_targets), which the Foreman sets back by hand; FILING_OTHER holds the rest, another
# filing's: they stay listed in $SF/held and the next filing's end sets them back, so the Foreman is never asked to
# change another project's start mode.
filing_left() {
  local t r
  FILING_OWN='' FILING_OTHER=''
  t=$(filing_targets "$1" "$2") || t=''
  for r in $3; do
    if cut -f1 <<<"$t" | grep -qxF -- "$r"; then FILING_OWN+="${FILING_OWN:+ }$r"; else FILING_OTHER+="${FILING_OTHER:+ }$r"; fi
  done
}
