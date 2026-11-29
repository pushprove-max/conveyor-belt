#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# filing-cause-rest.sh: how the filing hook reads a curl or wget post to an issues list (issue_files and filing_part of
# filing-cause.sh, which sources this file). Its name selects its tests (filing-cause-rest.test.sh) by its stem.
# rest_data <command>: the request bodies the first curl or wget command in the text that names an issues list (a word
# `[https://<host>][/api/v3]/repos/<owner>/<repo>/issues`, as issue_files reads it; in curl's `--expand-url` and
# `--expand-request-target`, after curl puts in each `{{name}}`: rest_target) sends (RD_C: 1 when there is one,
# and the other values are 0 or empty when there is none). Its words are read as Bash reads them, outside `$(...)`
# (toplevel), up to the unquoted `;`, `&`, `|`, newline or `)` that ends it: a quoted option (`'-d'`) is the option,
# and an option written in a title (`-d '{"title":"Explain the -G flag"}'`) is text, as is the value of an option that
# takes one (`--user-agent '--next'`: RD_LONG, rest_short). RD_N: how many bodies are written in the command (`-d`, `--data`,
# `--data-raw`, `--data-binary`, `--data-ascii`, `--json`, wget's `--post-data`; `-d` also last in a word of short
# options, `-fsSd`: rest_short), RD_F: how many are read from a file or stdin (`-d @x.json`, `-d -`) or are empty, RD_V:
# the last body written in the command, as Bash reads it. A transfer (up to curl's `--next`) with `-G` or `--get` sends
# its bodies as a query (a read), and one that names no issues list files no issue: their bodies are not counted
# (rest_next), and RD_G is 0 when rest_data ends. Always 0.
RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V=''
# RD_LONG: curl's long options that take a value (`curl --help all`), but for its body options, `--url` and
# `--request-target` (whose value can name the issues list) and `--variable` (whose value `--expand-url` and
# `--expand-request-target` can use: rest_variable), which rest_data reads itself. rest_data skips the value of one, and of its `--expand-` form, in a curl command, so a value
# that looks like an option (`--user-agent '--next'`, `--header '-:'`) is not read as one.
RD_LONG=' abstract-unix-socket alt-svc aws-sigv4 cacert capath cert cert-type ciphers config connect-timeout connect-to
 continue-at cookie cookie-jar create-file-mode crlfile curves data-urlencode delegation dns-interface dns-ipv4-addr
 dns-ipv6-addr dns-servers doh-url dump-header ech egd-file engine etag-compare etag-save expect100-timeout form
 form-string ftp-account ftp-alternative-to-user ftp-method ftp-port ftp-ssl-ccc-mode happy-eyeballs-timeout-ms
 haproxy-clientip header hostpubmd5 hostpubsha256 hsts interface ip-tos ipfs-gateway keepalive-cnt keepalive-time key
 key-type knownhosts krb libcurl limit-rate local-port login-options mail-auth mail-from mail-rcpt max-filesize
 max-redirs max-time netrc-file noproxy oauth2-bearer output output-dir parallel-max parallel-max-host pass
 pinnedpubkey preproxy proto proto-default proto-redir proxy proxy-cacert proxy-capath proxy-cert proxy-cert-type
 proxy-ciphers proxy-crlfile proxy-header proxy-key proxy-key-type proxy-pass proxy-pinnedpubkey proxy-service-name
 proxy-tls13-ciphers proxy-tlsauthtype proxy-tlspassword proxy-tlsuser proxy-user proxy1.0 pubkey quote random-file
 range rate referer request resolve retry retry-delay retry-max-time sasl-authzid service-name sigalgs
 socks4 socks4a socks5 socks5-gssapi-service socks5-hostname speed-limit speed-time ssl-sessions stderr telnet-option
 tftp-blksize time-cond tls-max tls13-ciphers tlsauthtype tlspassword tlsuser trace trace-ascii trace-config
 unix-socket upload-file upload-flags url-query user user-agent variable vlan-priority write-out '
RD_LONG=${RD_LONG//$'\n'/}
rest_data() {
  local -x LC_ALL=C
  local r d k='' p='' u=0 tu=0 x=0 sn=0 sf=0 sv=''
  local -A rv=()
  # A word: parts with no unquoted blank and no unquoted character that ends a word.
  # A process substitution (`<(cat)`, `>(cat)`, its text made x by toplevel) is a part of a word: Bash gives its
  # `/dev/fd/<n>` path as an argument, or as the word of a redirection (`> >(cat)`).
  local w="^(\\\$'([^'\\\\]|\\\\.)*'|'[^']*'|\"([^\"\\\\]|\\\\.)*\"|\\\\.|[<>]\\(x*\\)|[^[:space:]'\"\\\\;&|<>()\`])+"
  local il='^(https?://[^/[:space:]]+)?(/api/v3)?/?repos/[^/[:space:]]+/[^/[:space:]]+/issues([^/[:alnum:]_.-]|$)'
  local rd='^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})?(<<<|<<-?|<>|<&|>&|>>|>\||&>>|&>|<|>)[[:blank:]]*'
  local ps='^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})?[<>]\('
  RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V=''
  r=$(toplevel "$1")
  while [ -n "$r" ]; do
    if [[ $r =~ ^[[:blank:]]+ ]]; then r=${r:${#BASH_REMATCH[0]}}; continue; fi
    # A redirection (`>/dev/null`, `2>x`, `&>x`, `{fd}<x`) and its word are no argument of the command, so they never
    # take the place of an option's value. A `<(` or `>(` (also after digits, `2>(cat)`) starts a word, not a redirection.
    if ! [[ $r =~ $ps ]] && [[ $r =~ $rd ]]; then
      r=${r:${#BASH_REMATCH[0]}}
      [[ ! $r =~ $w ]] || r=${r:${#BASH_REMATCH[0]}}
      continue
    fi
    if ! [[ $r =~ $w ]]; then
      # The command ends: when it names no issues list (a post to one issue), the next curl or wget is read.
      if [ "$RD_C" = 1 ] && [[ ${r:0:1} == [$'\n'\;\&\|\)] ]]; then
        rest_next
        [ "$u" = 0 ] || break
        RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V='' k='' sn=0 sf=0 sv=''
      fi
      r=${r:1}; continue
    fi
    d=${BASH_REMATCH[0]} r=${r:${#BASH_REMATCH[0]}} x=0
    ! rest_expands "$d" || x=1
    [[ $d != *[\"\'\\]* ]] || d=$(shell_word "$d")
    if [ "$RD_C" = 0 ]; then
      [[ $d == curl || $d == wget || $d == */curl || $d == */wget ]] && RD_C=1 p=${d##*/}
      continue
    fi
    # The value of an option (k: 1 a body, u a URL, s another value) is never read as an option.
    if [ -n "$k" ]; then
      case $k in
        1) rest_word "$d" ;;
        u) [[ ! $d =~ $il ]] || tu=1 ;;
        e) rest_target "$d" ;;
        v | ev) rest_variable "$d" ;;
      esac
      k=''; continue
    fi
    [[ ! $d =~ $il ]] || tu=1
    case $d in
      --get) RD_G=1 ;;
      --next) rest_next ;;
      --data | --data-raw | --data-binary | --data-ascii | --json | --post-data) k=1 ;;
      --data=* | --data-raw=* | --data-binary=* | --data-ascii=* | --json=* | --post-data=*) rest_word "${d#*=}" ;;
      --url | --request-target) k=u ;;
      --expand-url | --expand-request-target) [ "$p" != curl ] || k=e ;;
      --variable) [ "$p" != curl ] || k=v ;;
      --expand-variable) [ "$p" != curl ] || k=ev ;;
      --expand-data | --expand-data-raw | --expand-data-binary | --expand-data-ascii | --expand-json) k=s ;;
      --*) [ "$p" != curl ] || [[ $RD_LONG != *" ${d#--expand-} "* && $RD_LONG != *" ${d#--} "* ]] || k=s ;;
      -[!-]*) rest_short "${d:1}" ;;
    esac
  done
  # A body option with no word after it sends no body written in the command.
  [ "$k" != 1 ] || RD_F=$((RD_F + 1))
  rest_next
  [ "$u" = 1 ] || RD_N=0 RD_F=0 RD_G=0 RD_C=0 RD_V=''
  return 0
}
# rest_short <letters>: reads one word of curl's short options (`-fsSd`, `-G`) for rest_data, with its letters after the
# `-`, as curl reads it: each letter of an option with no value is read in turn (`-G` sets RD_G, `-:` is `--next`), and
# the first letter of an option with a value takes the rest of the word, or the next word when no letters are left
# (k: 1 for `-d`, whose value is a body, s for another option, whose value is skipped). A letter that is no option of
# curl's ends the word: curl then stops with an error and sends nothing.
rest_short() {
  local s=$1 c
  while [ -n "$s" ]; do
    c=${s:0:1} s=${s:1}
    case $c in
      G) RD_G=1 ;;
      :) rest_next ;;
      [#0-46BIJLMNORSVZafgijklnpqsv]) ;;
      d) if [ -n "$s" ]; then rest_word "$s"; else k=1; fi; return 0 ;;
      [ACDEFHKPQTUXYbcehmortuwxyz]) [ -n "$s" ] || k=s; return 0 ;;
      *) return 0 ;;
    esac
  done
}
# rest_next: ends one transfer of the command rest_data reads (curl's `--next` or `-:`, and the command's end), whose
# bodies since the last end are sn, sf and sv: a transfer with `-G` or `--get` sends them as a query (a read), and one
# that names no issues list (tu is 0: a PATCH to one issue) files no issue, so they are taken back out of RD_N, RD_F and
# RD_V. curl reads `-G` and the URL again for each transfer, so RD_G and tu are then 0; u is 1 once a transfer names one.
rest_next() {
  if [ "$RD_G" = 1 ] || [ "$tu" = 0 ]; then RD_N=$sn RD_F=$sf RD_V=$sv; fi
  [ "$tu" = 0 ] || u=1
  RD_G=0 tu=0 sn=$RD_N sf=$RD_F sv=$RD_V
}
# rest_variable <value>: reads the value of curl's `--variable` (k v) or `--expand-variable` (k ev) for rest_data. Only
# a `--variable name=text` with no shell expansion (x 0) sets rv[name] to the text; every other form (`%ENV`,
# `name@file`, an expanded value) makes the name's value one rest_data cannot read, so it is taken out of rv.
rest_variable() {
  local n
  [[ $1 =~ ^%?([A-Za-z0-9_]+) ]] || return 0
  n=${BASH_REMATCH[1]}
  unset 'rv[$n]'
  if [ "$k" = v ] && [ "$x" = 0 ] && [[ $1 =~ ^[A-Za-z0-9_]+= ]]; then rv[$n]=${1#*=}; fi
}
# rest_target <value>: reads the value of curl's `--expand-url` or `--expand-request-target` for rest_data: tu is 1
# when it names the issues list (il) once curl puts in each `{{name}}` the text rv holds for that name. A use rest_data
# cannot read (a name rv does not hold: set by `%ENV`, a file or a config file; a function, `{{name:trim}}`; an escaped
# `\{{`; a `{{` with no `}}`) could name the list, so tu is 1 then too and the checks read the post.
rest_target() {
  local s=$1 o='' n
  while [[ $s == *'{{'* ]]; do
    o+=${s%%'{{'*} s=${s#*'{{'}
    n=${s%%'}}'*}
    if [[ $o == *\\ || $s != *'}}'* || ! $n =~ ^[A-Za-z0-9_]+$ ]] || [ -z "${rv[$n]+x}" ]; then tu=1; return 0; fi
    o+=${rv[$n]} s=${s#*'}}'}
  done
  [[ ! $o$s =~ $il ]] || tu=1
}
# rest_word <body>: counts one body of rest_data: in RD_F when it is empty or read from a file or stdin, else in RD_N
# (and RD_V). A body with an expansion (x is 1: rest_expands) is counted in RD_N with no text in RD_V: what it sends
# cannot be read, so the checks find no benefit line in it.
rest_word() {
  if [ -z "$1" ] || [ "$1" = - ] || [[ $1 == @* ]]; then RD_F=$((RD_F + 1))
  elif [ "$x" = 1 ]; then RD_N=$((RD_N + 1)) RD_V=''
  else RD_N=$((RD_N + 1)) RD_V=$1; fi
}
# rest_expands <word>: 0 when the shell word, as written, has an expansion Bash makes outside a single quote: a `$`
# before a name, a digit, `{`, `(` or a special parameter, or a backquote. `'$x'`, `$'...'` and `\$x` have none.
rest_expands() {
  local s=$1 i=0 c q=''
  while ((i < ${#s})); do
    c=${s:i:1} i=$((i + 1))
    if [ "$q" = "'" ]; then [ "$c" != "'" ] || q=''; continue; fi
    if [ "$q" = a ]; then case $c in "'") q='' ;; '\') i=$((i + 1)) ;; esac; continue; fi
    case $c in
      '\') i=$((i + 1)) ;;
      '`') return 0 ;;
      '"') if [ "$q" = '"' ]; then q=''; else q='"'; fi ;;
      "'") [ -n "$q" ] || q="'" ;;
      '$')
        if [ -z "$q" ] && [ "${s:i:1}" = "'" ]; then q=a i=$((i + 1))
        elif [[ ${s:i:1} == [A-Za-z_0-9\{\(@*#?\$!-] ]]; then return 0; fi ;;
    esac
  done
  return 1
}
# rest_body: prints the issue body of the one body written in the command rest_data read, its JSON `body` string, as
# GitHub reads it; nothing for two bodies (curl joins them with `&`, which is no JSON), for one that is no JSON object,
# and for one with no string `body`: the checks then find no benefit line and no Done-when section.
rest_body() {
  [ "$RD_N" = 1 ] && [ "$RD_F" = 0 ] || return 0
  jq -r 'if type == "object" and (.body | type) == "string" then .body else "" end' <<<"$RD_V" 2>/dev/null || :
}
# rest_post: 0 when the command rest_data read posts a body written in it: one or more bodies, none from a file or stdin
# (the bodies of a transfer with `-G` or `--get` are not counted). issue_files reads a curl or wget command by its body options only (its `-f`, fail, or `-F`,
# form, is no gh api field); the issues list is the path `/issues` with no `/`, word character, `.` or `-` after it, as
# files.jq reads it, so a query (`/issues?per_page=30`) is the list too. A body read from a file or stdin (`-d @x.json`,
# `-d -`) cannot be read, so issue_files holds that command and does not refuse it.
rest_post() { [ "$RD_N" -gt 0 ] && [ "$RD_F" = 0 ] && [ "$RD_G" = 0 ]; }
