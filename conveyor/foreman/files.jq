# SPDX-License-Identifier: Apache-2.0
# True when a Bash hook input's command files an issue (foreman.sh files says how it is read); run with jq -e.
# foreman.sh files and the plugin's filing and filed hook lines (filing-hook.sh) both read it.
# With --arg strict 1 (foreman.sh filed, for an output that links no issue), output_words first opens quoted scripts
# for bash -c, eval and output piped to a possible command runner. In the remaining command a quoted text
# with a space in it is read as one word, its spaces turned to _ and its other characters kept (a search for 'gh issue' or a
# title that says -X PATCH is no command, and a mutation in quotes still shows createIssue), except a command substitution
# ($(...) or backticks, at any depth and with parentheses in its own quotes) inside double quotes, which runs and is read
# as a command (scan reads the quotes as bash nests them; a backslash makes the next character text, except \` and \$ inside
# a backtick command, which bash reads as ` and $ when it reads that command, so they nest), a word that holds $ or a
# backtick after `issue` alone could be a search pattern, and a `gh api` call with -X PATCH edits an issue and files none,
# so none of them counts.
def strict: ($ARGS.named.strict // "") != "";
def flags: "(?>\\s+-(-[^\\s=]*(=\\S*|\\s+[^-\\s]\\S*)?|[^-\\s](\\s+[^-\\s]\\S*)?(?=\\s)|[^-\\s]\\S+))*";
def vword: if strict then "(?!)" else "(?!-)\\S*[$`]" end;
# The stack .k holds the open contexts: s, q ($'...') and d quotes, c for (, C for $(, m for the second ( of a (( or $(( (arithmetic,
# where << is a shift), P for ${...} (parameter expansion, where # starts no comment), b for a backtick, B for an escaped backtick (\`)
# inside a backtick command, which only another \` ends (a \` in a b opens a B), a for a case up to its esac (a ) that
# ends a case pattern ends no substitution), h for a # comment (a # that starts a word, out of quotes; quotes in it open
# nothing, and it ends at the line's end or at the backtick it is in, where a backslash makes the next character text, so
# \` does not end it; bash skips it, so scan drops its text); none open is the command itself. .p is the last character,
# but "a" after the ) of a $( or a closing backtick: the word goes on there, so a # after one is text, not a comment. A
# backslash and a newline out of single quotes and comments are a line continuation: bash removes both, so .p stays the
# character before them. In a comment out of backticks the newline still ends it, as it does in bash; in a backtick bash
# removes the pair before it reads the comment, so the comment goes on. An escape (\u, \x or %, as decoded reads it) is
# text in the word it is in: scan decodes it there, and what it gives opens no quote or comment, so a %20 in a URL does
# not make the # after it start a comment.
def hex: ascii_downcase | explode | reduce .[] as $c (0; . * 16 + if $c >= 97 then $c - 87 else $c - 48 end);
def esc: "\\\\u(?<u>[0-9a-fA-F]{4})|\\\\x(?<x>[0-9a-fA-F]{2})|%(?<p>[0-9a-fA-F]{2})";
def raw_esc: if .u then "\\u" + .u elif .x then "\\x" + .x else "%" + .p end;
# An escape of a backslash, a quote, a $, a backtick, a #, a bash delimiter (;&|()<>{}) or a line break is kept as it is
# written while parsing: bash decodes none out of a $'...' quote, so what decoded gives must never open a quote, comment,
# parameter expansion, redirection or separator in sh_parts or scan. decode_sep decodes delimiters and line breaks only
# after sh_parts has parsed the command, so bash -c $'x=repos/o/n\x3bgh api $x' still reaches filing_re and filed's text
# read. An escape of a space or a tab gives a no-break space: it is still a space to each reader, but bash ends no word
# there, so safe_one reads no word break in it (`-Hx%20-o <url>` is one header value, not an output file).
def decoded: gsub(esc; ([.u // .x // .p | hex] | implode) as $d
  | if $d | test("[\\\\'\"$`#;&|()<>{}\\n\\r]") then raw_esc
    elif $d | test("^[ \t]$") then ([160] | implode) else $d end);
def decode_sep: gsub(esc; ([.u // .x // .p | hex] | implode) as $d
  | if $d | test("[;&|()<>\\n\\r]") then $d else raw_esc end);
def is_quote: . == "s" or . == "q" or . == "d";
# A here-document (<< or <<- and its word, out of quotes, comments and arithmetic; <<< is a here-string) opens H at the
# next newline that ends a line of the command, and the line that is its word (quotes and backslashes removed, tabs before
# it removed for <<-) closes it, then the next pending one opens. When its word holds no quote or backslash, a backslash
# and a newline in it join two lines, as in bash, so the line they make is the one checked against the word. Each of its
# lines is scanned as a command line of its own, as bash can run it (bash <<EOF, or a $(...) in it), so its quotes are
# masked, but a quote or # in a line ends at the line's end, so an apostrophe in it hides no later line. .r reads the
# operator ("o") and its word ("w", at the stack depth .d), .hd holds the words read and not yet closed (q when the word
# is quoted), .l is the line read so far in H and .he is true after a backslash in an unquoted one.
def heredoc($c; $t; $e; $q; $n):
  if .r == "w" then (if $n == .d and ($e | not) and ($c | test("[\\s;&|()<>]")) then .hd += [{w: (.w | gsub("[\"'\\\\]"; "")), t: .t, q: (.w | test("[\"'\\\\]"))}] | .r = null else .w += $c end)
  elif .r == "o" then (if $c == "<" then .r = null elif $c == "-" and $q == "<" then .t = true elif $c == " " or $c == "\t" then .
    elif ($c | test("[\\n;&|()<>]")) then .r = null else .r = "w" | .w = $c | .d = $n end)
  elif $c == "<" and $q == "<" and ($e | not) and ($t | is_quote | not) and $t != "h" and $t != "H" and ((.k | map(select(test("^[mCb]$"))) | last) != "m")
  then .r = "o" | .t = false
  else . end
  | if $c == "\n" and (.hd | length) > 0 and .r == null and ($e | not) and (.k[-1] // "") != "H" and ($t | is_quote | not)
    then .k += ["H"] | .l = "" else . end;
def shell_scan($outer):
  . as $source
  | reduce (match("\(esc)|(?s:.)"; "g")) as $m ({o: [], k: [], e: false, p: "", r: null, hd: [], he: false};
  $m.string as $c
  | (.k[-1] // "") as $t | .e as $e | .p as $q | (.k | length) as $n | ($c | test("\\s")) as $w
  # Keep the original spelling for group detection, with each here-document isolated from shell syntax.
  | if $outer and .parts[-1].body != ($t == "H") then
      .parts += [{body: ($t == "H"), start: $m.offset}]
    else . end
  | if ($c | length) > 1 then (if $t == "h" then . else ($c | decoded) as $d
      | .o += [if ($d | test("\\s")) and ($t | is_quote) then "_" else $d end] | .p = "a" end) | .e = false
    elif .e then (if $c == "\n" and $t != "h" and $t != "q" then . else (if $c == "`" and $t != "h" and any(.k[]; . == "b") then (if $t == "B" then .k |= .[:-1] else .k += ["B"] end) else . end)
      | .o += [if $t == "h" then empty elif $w and ($t | is_quote) then "_" else $c end]
      | .p = (if $c == "$" and any(.k[]; . == "b") then "$" else "\\" end) end) | .e = false
    elif $t == "H" then (if .he then .he = false | (if $c == "\n" then . else .l += "\\" + $c end)
      elif $c == "\\" and (.hd[0].q | not) then .he = true elif $c != "\n" then .l += $c
      else (if $outer then . else .o += [(.l | shell_scan(false)), $c] end) | (if (if .hd[0].t then .l | sub("^\t+"; "") else .l end) == .hd[0].w
        then .k |= .[:-1] | .hd |= .[1:] else . end) | .l = "" end) | .p = $c
    elif $t == "h" then (if $c == "\n" then .k |= .[:-1] | .o += [$c] | .p = $c elif .k[-2] != "b" then . elif $c == "\\" then .e = true
      elif $c == "`" then .k |= .[:-2] | .o += [$c] | .p = "a" else . end)
    elif $t == "s" then (if $c == "\u0027" then .k |= .[:-1] else . end) | .o += [if $w then "_" else $c end] | .p = $c
    elif $t == "q" then (if $c == "\\" then .e = true elif $c == "\u0027" then .k |= .[:-1] else . end) | .o += [if $w then "_" else $c end] | .p = (if $c == "\\" then .p else $c end)
    elif $t == "d" then (if $c == "\\" then .e = true elif $c == "\"" then .k |= .[:-1] elif $c == "`" then .k += ["b"]
      elif $c == "(" and .p == "$" then .k += ["C"] else . end) | .o += [if $w then "_" else $c end] | .p = (if $c == "\\" then .p else $c end)
    elif $c == "#" and $t != "P" and (.p | test("^$|[\\s;&|()<>`]")) then .k += ["h"] | .p = $c
    else (if $t == "a" and ($c | test("[\\s;&|)`]")) and (.o | join("") | test("(^|[;&|()`\\n]|\\bin\\s)\\s*esac$")) then .k |= .[:-1] else . end)
      | (.k[-1] // "") as $t
      | (if $c == "\\" then .e = true elif $c == "\u0027" then .k += [if .p == "$" then "q" else "s" end] elif $c == "\"" then .k += ["d"]
      elif $c == "`" then (if $t == "b" then .k |= .[:-1] else .k += ["b"] end)
      elif $c == "{" and .p == "$" then .k += ["P"] elif $c == "}" and $t == "P" then .k |= .[:-1]
      elif $c == "(" then (if .p == "$" then .k += ["C"] elif $t == "P" and .p != "<" and .p != ">" then . else .k += [if .p == "(" then "m" else "c" end] end)
      elif $c == ")" and ($t == "c" or $t == "C" or $t == "m") then .k |= .[:-1]
      elif $w and (.o | join("") | test("(^|[;&|()`{!\\n]|\\b(do|then|else|if|elif|while|until|time)\\s)\\s*case$")) then .k += ["a"] else . end) | .o += [$c]
      | .p = (if ($c == "`" and $t == "b") or ($c == ")" and $t == "C") or ($c == "$" and .p == "$") then "a" elif $c == "\\" then .p else $c end)
    end | heredoc($c; $t; $e; $q; $n))
  | if $outer then range(0; .parts | length) as $i
      | {body: .parts[$i].body, c: $source[.parts[$i].start:.parts[$i+1].start]}
    else .o + (if .k[-1] == "H" then [.l | shell_scan(false)] else [] end) | join("") end;
def scan: shell_scan(false);
# searches: each quoted part of the words of a search command (rg, grep, egrep, fgrep or git grep at the start of a
# command) made _: its pattern is text it looks for, never a command (`rg 'gh issue create' f`). A double quote with a $,
# a backtick or a backslash in it, and any word after one, are kept: a command substitution there runs.
def searches: gsub("(?<c>(^|[;&|\\n({!`]|\\$\\()\\s*((do|then|else|elif|if|while|until|time)\\s+)*(rg|e?grep|fgrep|git\\s+grep)(?>\\s+(?>[^\\s;&|()<>'\"`$\\\\]|'[^']*'|\"[^\"`$\\\\]*\")+)*)";
  .c | gsub("'[^']*'|\"[^\"]*\""; "_"));
# sh_parts: splits bash text left-to-right into [{k, v}...] with no lookbehinds.
# Kinds: "u" unquoted, "e" escaped pair (\.) outside quotes, "s" '...', "q" $'...', "d" "...",
# "h" # comment (up to, not including, \n), "p" separator (; \n, or unredirected & or |).
# Tracks .dol (odd unescaped `$` right before the current char) so `$$'` is PID + plain single quote while `$'`,
# `$$$'` and `\$$'` open `$'...'`, .k (`P` for `${...}`, `C` for `$(...)`, `c` for `(...)`) so `#` starts no comment
# inside `${...}`, and .p (last char, "a" after an escape or `$$`) so `#` starts a comment only at start of input or
# after unescaped ASCII ` \t\n;&|(<>` `. An unclosed quote (such as an apostrophe in a here-doc body) is emitted as
# unquoted text and the rest is re-scanned from after it with the saved context stack .qk, so later lines still split at
# separators.
def sh_parts($docs):
  def push($k; $v): if (.out | length) > 0 and .out[-1].k == $k then .out[-1].v += $v else .out += [{k: $k, v: $v}] end;
  def addq($v): .out[-1].v += $v;
  def run($p0; $k0):
    # Keep the quote stack across a document, but never parse its contents as outer syntax.
    reduce (if $docs and contains("<<") then shell_scan(true) else {c: .} end
      | if .body then . else .c | match("\\\\(?s:.)|&>|\\n|;|#|'|\"|\\$|&|\\||\\{|\\}|\\(|\\)|[^\\\\\\n;#'\"$&|{}()]+|\\\\"; "g").string end) as $t
      ({out: [], q: "", p: $p0, dol: false, k: $k0, qk: []};
      if ($t | type) == "object" then
        if .q == "d" then addq($t.c) else push("body"; $t.c) end
      elif .q == "h" then
        if $t == "\n" then .q = "" | push("p"; $t) | .p = $t | .dol = false
        elif ($t | startswith("\\")) and ($t | endswith("\n")) then addq("\\") | .q = "" | push("p"; "\n") | .p = "\n" | .dol = false
        else addq($t) end
      elif .q == "s" then
        if $t == "'" or $t == "\\'" then addq($t) | .q = "" | .p = "'" | .dol = false
        else addq($t) | .p = $t[-1:] end
      elif .q == "q" then
        if $t == "'" then addq($t) | .q = "" | .p = "'" | .dol = false
        else addq($t) | .p = $t[-1:] end
      elif .q == "d" then
        if $t == "\"" then addq($t) | .q = "" | .p = "\"" | .dol = false
        else addq($t) | .p = $t[-1:] end
      elif ($t | startswith("\\")) and ($t | length) == 2 then
        push("e"; $t) | if $t == "\\\n" then . else .p = "a" | .dol = false end
      elif $t == "#" and (.k[-1] // "") != "P" and (.p | test("^$|[ \t\n;&|(<>`]")) then
        .out += [{k: "h", v: "#"}] | .q = "h" | .p = "#" | .dol = false
      elif $t == "'" then
        if .dol then
          (if (.out | length) > 0 and .out[-1].k == "u" and (.out[-1].v | endswith("$"))
           then .out[-1].v |= .[:-1] | .out += [{k: "q", v: "$'"}]
           else .out += [{k: "q", v: "'"}] end)
          | .q = "q" | .qk = .k | .p = "'" | .dol = false
        else .out += [{k: "s", v: "'"}] | .q = "s" | .qk = .k | .p = "'" | .dol = false end
      elif $t == "\"" then
        .out += [{k: "d", v: "\""}] | .q = "d" | .qk = .k | .p = "\"" | .dol = false
      elif $t == "$" then
        push("u"; $t) | if .dol then .p = "a" | .dol = false else .p = "$" | .dol = true end
      elif $t == "{" and .dol then
        push("u"; $t) | .k += ["P"] | .p = $t | .dol = false
      elif $t == "}" and (.k[-1] // "") == "P" then
        push("u"; $t) | .k |= .[:-1] | .p = $t | .dol = false
      elif $t == "(" then
        push("u"; $t) | (if .dol then .k += ["C"] elif (.k[-1] // "") == "P" and .p != "<" and .p != ">" then . else .k += ["c"] end) | .p = $t | .dol = false
      elif $t == ")" and ((.k[-1] // "") == "C" or (.k[-1] // "") == "c") then
        push("u"; $t) | .k |= .[:-1] | .p = $t | .dol = false
      elif $t == ";" or $t == "\n" or ($t == "&" and (.p != "<" and .p != ">")) or ($t == "|" and .p != ">") then
        push("p"; $t) | .p = $t | .dol = false
      else
        push("u"; $t) | .p = $t[-1:] | .dol = false
      end)
    | if (.q | is_quote) then
        .out[-1] as $last | .qk as $qk
        | (if $last.k == "q" and ($last.v | startswith("$'")) then ["$'", $last.v[2:]] else [$last.v[:1], $last.v[1:]] end) as [$op, $rest]
        | (.out[:-1] | if length > 0 and .[-1].k == "u" then .[:-1] + [{k: "u", v: (.[-1].v + $op)}] else . + [{k: "u", v: $op}] end)
          + ($rest | run($op[-1:]; $qk))
      else .out end;
  run(""; []) | map(select(.v != ""));
def sh_parts: sh_parts(false);
# cont: joins bash line continuations (backslash + newline outside single quotes, $'...' quotes and comments) before
# decoded runs, so a newline decoded from \\x0a, \\u000a or \\%0a after a backslash is never stripped as a continuation.
def cont:
  sh_parts | map(
    if .k == "e" then (if .v == "\\\n" then "" else .v end)
    elif .k == "d" then (.v | gsub("(?<b>\\\\\\\\)|\\\\\\n"; .b // ""))
    else .v end)
  | join("");
def masked: if strict then scan else cont | decoded | searches end;
# cmds: the command cut at each `;`, `&`, `|` and newline that ends a command; the `&` of a redirection (`&>x`, `2>&1`,
# `<&3`) and the `|` of `>|x` are part of the redirection, not an end.
def cmds: [splits(";|\\n|(?<![<>])&(?!>)|(?<!>)\\|")];
# qcmds: cmds, with no cut inside a quote, a # comment or after a backslash, where bash ends no command: a `gh api` edit
# whose quoted body has a newline or a `;` stays one command, so kept_tokens can read it whole, while a quote inside a
# # comment pairs with nothing on the next line.
def qtokens($docs):
  def flush: if .c == "" then . else .out += [{c, s, code}] | .c = "" | .s = "" | .code = "" end;
  reduce sh_parts($docs)[] as $t ({out: [], c: "", s: "", code: ""};
    if $t.k == "p" then (if .c != "" then .s += $t.v else . end)
    elif $t.k == "body" then flush | .out += [{body: true, c: $t.v, s: "", code: ""}]
    else (if .s != "" then flush else . end)
      | .c += $t.v | .code += (if $t.k == "u" then $t.v else "_" end) end)
  | flush | .out;
def qtokens: qtokens(false);
def qcmds: [qtokens[].c];
# call($prog; $flag; $end): a whole command that is $prog with only the flags $flag reads and one endpoint $end (after a
# `do`, `then`, `(`, `{`, `!` or `x=$(`); a word neither reads leaves it a filing. It reads the command with its quotes,
# as only they show that an expansion stays one word. api: call for `gh api`. anyflag: each flag of gh api with its
# value, which may hold single-quoted text and double-quoted text with no expansion, spaces and newlines in them too
# (a comment edit's `-f body='...'` with a code span or a `$` in it), and in double quotes a character after a
# backslash, which is text (`-f body="a \`b\` \$5"`), but out of quotes no expansion, glob, brace list or redirection
# character, which bash can split into more words (`-X $M`, M='POST repos/o/n/issues -f title=x --jq'); getflag: those of a GET (no field, no --input, a
# method only GET), with no expansion in a value; curlget and wgetget: the flags of a curl or wget that sends no body and sets no method, with a value in quotes or with no expansion
# (val). No value ends in a backslash, which joins the next line to the command.
def lch: "[\\w@%+=:,./-]";
# redir: a redirection (`2>err`, `>>log`, `<in`, `&>out`, `2>&1`, `>&-`), which adds no argument, so call reads it as
# a flag; its target is lch, single-quoted text, double-quoted text with no expansion or a file descriptor. A here-doc,
# a here-string, a process substitution or a target with an expansion is no redir, and leaves the command a filing.
def redir_op: "[0-9]*(>>?|>\\||&>>?|<|[<>]&)";
def redir_target: "(\(lch)+|'[^']*'|\"[^\"$`\\\\]*\"|&?[0-9]+-?|&-)";
def redir_pat($op): "\\s+\($op)\\s*\(redir_target)(?=\\s|$)";
def redir: redir_pat(redir_op);
# redir_after: a redirection immediately after `)` in a subshell (bash needs no space there), allowing another
# redirection, `)`, whitespace or end right after its target.
def redir_after: "(?>\(redir_op)\\s*\(redir_target)(?=\\s|[)0-9><&]|$))";
# outredir: output-only redirections (no <, <&, <> or fd 0), so a curl -K - pair keeps its stdin from the pipe.
def outredir: redir_pat("(?:[1-9][0-9]*(?:>>?|>\\||>&)|>>?|>\\||>&|&>>?)");
def callprefix: "^[\\s({!]*((do|then|else|elif|if|while|until|time)\\s+|\\w+=\\$\\(\\s*)*";
def call_r($prog; $flag; $end; $r): "\(callprefix)\($prog)(?>\($flag)|\($r))*\\s+\($end)(?>\($flag)|\($r))*[\\s)]*$";
def call($prog; $flag; $end): call_r($prog; $flag; $end; redir);
def api($flag; $end): call("gh\\s+api"; $flag; $end);
def val: "([^\\s$`'\"\\\\]+|'[^']*'|\"[^\"$`\\\\]*\")";
# curlopt($f; $v): curlget's flags with no value, and the flags $f with a value of the form $v (curlsend reads more
# flags, with a stricter value).
def curlopt($f; $v): "\\s+(-[sSLfiIknv]+|--(silent|show-error|location|fail|include|head|insecure|netrc|compressed|verbose)|(\($f))(=|\\s+)?\($v))(?=\\s|$)";
def curlget: curlopt("-[Hou]|--(header|output|user)"; val);
# curlg: a curl flag that sends each -d, --data or --data-urlencode value in the URL's query of a GET (-G or --get, a
# flag of its own, also in a group of short flags, not the value of another flag); curlq: curlget's flags, curlg and
# those data flags, each with a value of lch, in single quotes, or in double quotes with no expansion.
def curlq: "(?:\(curlopt("-[Hou]|--(header|output|user)|-[sSLfiIknvG]*d|--(data|data-urlencode)(?![\\w-])"; "(\(lch)+|'[^']*'|\"[^\"$`\\\\]*\")"))|\\s+(-[sSLfiIknv]*G[sSLfiIknv]*|--get)(?=\\s|$))";
def curlg: "(?=\\s+(-[sSLfiIknvG]*G|--get(?=\\s|$)))\(curlq)";
def wgetget:"\\s+(-[qS]+|--(quiet|server-response)|(-[qS]*O|--(output-document|header))(=|\\s+)?\(val))(?=\\s|$)";
def anyflag: "\\s+(--(paginate|slurp|include|silent|verbose)|-i|(-[XHfFqtp]|--(method|header|raw-field|field|input|jq|template|hostname|cache|preview))(=|\\s+)?(?>(?:[^\\s\\\\'\"$`*?\\[{}<>()]|'[^']*'|\"(?:[^\"$`\\\\]|\\\\(?s:.))*\"|['\"])+))(?=\\s|$)";
def getflag: "\\s+(--(paginate|slurp|include|silent|verbose)|-i|(-X|--method)(=|\\s+)?GET|(-[qtHp]|--(jq|template|header|hostname|cache|preview))(=|\\s+)?[^\\s$`\\\\]+)(?=\\s|$)";
# An endpoint word: wch is a character of it that is no space, `$`, backtick, quote or backslash (a glob or brace list
# character can be one: globbed reads a `gh api` with one as a filing before kept_tokens drops it), sch one of a host, owner
# or repo name (a letter, digit, `_`, `.` or `-`: no `?` or `#` ends the path there), and dvar a $name or ${name}, which
# inside double quotes stays one word. endword($p; $d): the word $p bare or in single quotes, or $d in double quotes.
# An unquoted variable or a command substitution leaves the command a filing.
def wch: "[^\\s$`'\"\\\\]";
def sch: "[\\w.-]";
def dvar: "\\$(\\w+|\\{\\w+\\})";
def endword($p; $d): "(\($p)|'\($p)'|\"\($d)\")";
def weburl: endword("https?://\(wch)+"; "https?://(\(wch)|\(dvar))+");
# ipath: the path of one issue or the comments, written out: a variable can hold a `?` that puts the rest in the query
# (R='o/n/issues?x=' in `repos/$R/issues/comments` posts to the issues list), and a part after it starts with a letter,
# digit or `_`, so no `..` takes it back to the list. gh's `{owner}` and `{repo}` are whole names too: gh fills them
# with the current repository's.
def ipath: "(https?://\(sch)+)?(/api/v3)?/?repos/(\\{owner\\}|\(sch)+)/(\\{repo\\}|\(sch)+)/issues/(comments|[0-9]+)(/\\w[\\w-]*)*(\\?\(wch)*)?";
# opath: a path of a repository's settings or other parts (`repos/<owner>/<repo>/environments/production`), written
# out, with no part that is `issues` in any case (so not the issues list, nor `import/issues`), `.` or `..` (so no part
# takes it back to the list), and no query.
def opath: "(https?://\(sch)+)?(/api/v3)?/?repos/(\\{owner\\}|(?!\\.\\.?(?!\(sch)))\(sch)+)/(\\{repo\\}|(?!\\.\\.?(?!\(sch)))\(sch)+)(/(?!(?i:issues)(?!\(sch)))(?!\\.\\.?(?!\(sch)))\(sch)+)+";
# What must stay true for a curl post this lets through: each word reaches curl as written, as one word, so no word
# can add a URL, a flag or a redirection. lch: the only characters a bare word may hold, those bash passes as text
# anywhere in a word (no expansion, brace list, glob, tilde, quote, redirection, history or comment character); sval:
# a value of lch, in single quotes, or in double quotes with only a dvar in it. curlsend: curlget's flags with no value,
# and a header, output, user, method or body flag (also last in a group of short flags, `-fsSd`), each with an sval;
# otherhost: a URL of lch to a host whose name holds no `github` (a local proxy), with no `/repos/`, `/graphql`,
# `/api/v3` or `..` in it, so it names no issues list. A curl of curlsend flags to one otherhost files no issue,
# whatever it sends.
def sval: "(\(lch)+|'[^']*'|\"([^\"$`\\\\]|\(dvar))*\")";
def curlsend: curlopt("-[sSLfiIknv]*[HoudX]|--(header|output|user|request|data|data-raw|data-binary|data-ascii|json)(?![\\w-])"; sval);
def otherhost: "https?://(?!\(sch)*(?i:github))\(sch)+(:[0-9]+)?(?!\(lch)*(?i:/repos/|/graphql|/api/v3|\\.\\.))(/\(lch)*)?";
# cfgok: a literal `printf` (optional `--`, format string, optional sval args with no newline or quote) or `echo`
# (optional `-n`/`-E`/`--`, literal text with only dvar or `\"` in double quotes) whose every line is blank, a comment,
# or an allowed curl config directive (no url, config, next, or short flag), with no forbidden backslash escape or
# printf `%` specifier other than `%s` / `%%`. csp allows `_` in strict mode where scan turns quoted spaces into `_`.
def csp: if strict then "[ \\t_]" else "[ \\t]" end;
def cfgbool: "silent|show-error|fail|location|head|verbose|compressed|insecure|netrc";
def cfgkv: "header|user|proxy-user|oauth2-bearer|user-agent|cookie|referer|request|data|data-raw|data-binary|data-ascii|data-urlencode|json|output|max-time|connect-timeout|retry|\(cfgbool)";
def cfgline: test("^\(csp)*(?:#.*|(?:--)?(?:\(cfgkv))(?:(?:\(csp)*[=:]\(csp)*|\(csp)+)(?:\"[^\"\\r\\n]*\"|'[^'\\r\\n]*'|\(lch)+))|(?:--)?(?:\(cfgbool)))?\(csp)*$");
def cfgval($raw):
  if ($raw | startswith("'")) and ($raw | endswith("'")) then $raw[1:-1]
  elif ($raw | startswith("\"")) and ($raw | endswith("\"")) then $raw[1:-1] | gsub("\\\\(?<c>[\"\\\\])"; .c)
  else $raw end;
def cfgfmt_ok:
  (test("\\\\(?![nt\"\\\\])") | not)
  and (gsub("%%"; "") | test("%(?!s)") | not)
  and (gsub("\\\\\\\\"; "_") | split("\n") | map(split("\\n")) | add // [] | all(cfgline));
def cfgtext_ok:
  (test("\\\\") | not)
  and (split("\n") | all(cfgline));
def cfgarg_safe: "(\(lch)+|'[^'\"\\n]*'|\"([^\"$`\\\\\\n]|\(dvar))*\")";
def cfg_printf:
  any(capture("\(callprefix)printf(?:\\s+--)?\\s+(?<fmt>'[^']*'|\"(?:[^\"$`\\\\]|\\\\[nt\"\\\\])*\"|\(lch)+)(?:\\s+\(cfgarg_safe))*\\s*$");
    (.fmt | cfgval(.)) | cfgfmt_ok);
def cfg_echo:
  any(capture("\(callprefix)echo(?:\\s+-[nE]+)*(?:\\s+--)?\\s+(?<w>(?:'[^']*'|\"(?:[^\"$`\\\\\\n]|\\\\\"|\(dvar))*\"|\(lch)+)+)\\s*$");
    (.w | [match("'[^']*'|\"(?:[^\"$`\\\\\\n]|\\\\\"|\(dvar))*\"|\(lch)+"; "g").string | cfgval(.)] | join("")) | cfgtext_ok);
def cfgok: cfg_printf or cfg_echo;
def curlcfgflag: "\\s+(-[sSLfiIknv]*K\\s*-|--config(=|\\s+)-)(?=\\s|$)";
def curlk: "(?:\(curlsend)|\(curlcfgflag))";
# checkissue_ok: `foreman check-issue` (including `foreman.sh ask <project> foreman check-issue` and `conveyor.sh foreman
# check-issue`) files nothing, unless its arguments hold a command substitution, process substitution, or heredoc
# outside single quotes.
def checkissue_lead: "^[\\s({!]*((?:do|then|else|elif|if|while|until|time)\\s+)*";
def checkissue: "\(callprefix)(?:bash\\s+)?(?:\(lch)+/)?(?:foreman\\.sh\\s+ask\\s+[\\w.-]+\\s+|conveyor\\.sh\\s+)?foreman\\s+check-issue(?=[\\s)]|$)";
# args_unsafe: checks arguments using bash quoting rules (# comments, $'...' quotes, single/double quotes, escapes) so
# a `$(` between apostrophes inside double quotes, after `$'\''`, or after `$$'\'` is caught.
def args_unsafe:
  sh_parts | map(
    if .k == "d" then (.v[1:-1] | gsub("\\\\(?s:.)"; ""))
    elif .k == "u" or .k == "p" then .v
    else "" end)
  | join("")
  | test("\\$\\(|`|[<>]\\(|(?<![<])<<");
# close_extra: true when an unquoted `)` is followed by anything other than whitespace, redirections (with or without
# space after `)`), `#` comments or more closing `)`, so `out=$(foreman check-issue a.md) gh issue create ...` is never
# dropped while `(cd /x && foreman check-issue "$f")2>&1 | tail -5` and `(foreman check-issue "$f")>/tmp/out` pass.
def close_extra:
  sh_parts | reduce .[] as $p ({seen: false, tail: ""};
    if .seen then (if $p.k == "h" then . else .tail += $p.v end)
    elif $p.k == "u" and ($p.v | contains(")")) then
      .seen = true | .tail = ($p.v | sub("^[^)]*\\)"; ""))
    else . end)
  | .seen and (.tail | test("^(\(redir_after)|[\\s)])*$") | not);
def checkissue_plain: test(checkissue) and (sub(callprefix; "") | (args_unsafe | not) and (close_extra | not));
# kept_tokens: the commands (with trailing separators) that file no issue, dropping single commands that safe_one clears
# and adjacent `printf|echo | curl -K - <otherhost>` pairs joined by a single `|`. Dropped commands: a `gh api` on one
# issue or the comments (`repos/<owner>/<repo>/issues/<n>` or `.../issues/comments`, any method, the path written out),
# a `gh api` on a repository path with no issues part (opath, any method), a `gh api` GET of any path (in double quotes,
# variables in it), a curl or wget GET of one URL (in double quotes, variables in it), a curl GET of one URL with its
# data in the query (curlq, with a curlg before or after the URL), a curl of one URL on a host that is not GitHub's
# (curlsend, otherhost), that same curl with `-K -` piped from a literal `printf` or `echo` passing cfgok, and `foreman
# check-issue`. A command with a space out of quotes that bash ends no word at (any but a space, a tab or a newline,
# such as the no-break space of a decoded %20) is kept: the readers would read two words where bash passes one.
def badspace:
  sh_parts | map(select((.k | is_quote) | not) | .v) | join("") | test("[^\\S \t\n]");
def safe_one(ci):
  (badspace | not)
  and (test(api(anyflag; endword(ipath; ipath)))
    or test(api(anyflag; endword(opath; opath)))
    or test(api(getflag; endword("(?!-)\(wch)+"; "(?!-)(\(wch)|\(dvar))+")))
    or test(call("curl"; curlget; weburl))
    or test(call("curl(?>\(curlq)|\(redir))*\(curlg)"; curlq; weburl))
    or test(call("curl"; curlq; "\(weburl)(?>\(curlq)|\(redir))*\(curlg)"))
    or test(call("curl"; curlsend; endword(otherhost; otherhost)))
    or test(call("wget"; wgetget; weburl))
    or ci);
def curlk_pair($prev; $cur):
  $prev.s == "|"
  and ($prev.c | (badspace | not) and cfgok)
  and ($cur.c | (badspace | not) and test(call_r("curl"; curlk; endword(otherhost; otherhost); outredir)));
def kept_tokens(ci):
  qtokens as $ts
  | reduce range(0; $ts | length) as $i ({skip: false, out: []};
      if .skip then .skip = false
      elif ($i + 1 < ($ts | length)) and curlk_pair($ts[$i]; $ts[$i + 1]) then .skip = true
      elif ($ts[$i].c | safe_one(ci)) then .
      else .out += [$ts[$i]] end)
  | .out;
# unedits: with strict, the commands that are a `gh api` PATCH dropped.
def unedits: if strict then cmds | map(select(test("\\bgh(-write)?\(flags)\\s+api(\\s+\\S+)*?\\s+(-X\\s*|--method[=\\s]\\s*)(?i:PATCH)\\b") | not)) | join(";") else . end;
# globbed: a `gh api` command with a glob (`*`, `?`, `[`) or a brace list (a `{` with a `,` or `..` after it in its word)
# out of quotes and not after a backslash, in any word: bash can make that word an issues path, or more words, which
# the filing test below cannot read (`gh api -X POST repos/o/n/issue[s] -f title=x`, with a file of that name). A quoted
# part and an escaped character are text, and gh's `{owner}` has no comma. With strict, a PATCH is dropped, as unedits
# drops it.
def globbed: qcmds | map(sh_parts | map(if .k == "u" then .v else "_" end) | join("")) | join(";") | unedits | cmds
  | any(test("\\bgh(-write)?\(flags)\\s+api(?!\\S)") and test("[*?\\[]|\\{\\S*(,|\\.\\.)"));
def writes: test("(?i:\\bpost\\b)|\\s-(-(data|json|form|upload-file|body)|[a-zA-Z]*[dFT])");
def strip_quotes: gsub("\\$?[\"\u0027]|\\\\(\\n|\\\\)?"; "");
# Match shell words even after env, a path or a pipe, but not a script name like foreman.sh.
def shell_word: "(?<![\\w.-])(((ba|da|a|k|mk|z|tc|c|fi|s)?sh|eval|busybox|source|xargs)\\b|\\.(?=\\s))";
# A variable in a file name changes where the text goes, not which command reads it.
def doc_args: "(?>[ \\t]+(?:\(sval)|&?[0-9]+-?|&-)|[ \\t]*\(redir_op)[ \\t]*((\(lch)|\(dvar))+|&?[0-9]+-?|&-|\(sval)))*";
# Text writers and filters never execute code in stdin; other non-shell heredocs are kept when unquoted, or when quoted and naming a filing tool or tracker.
def text_writer: "\(checkissue_lead)(?:[\\w./-]+/)?(cat|tee|head|tail|wc|sort|uniq|tr|cut|grep|rg|jq)(?=[ \\t<>]|$)";
def issues_re: "repos/[^/\\s]+/[^/\\s]+/issues(?![/\\w.-])|/graphql(?![/\\w.-])";
def doc_trigger_re: "(?<![\\w.-])(gh(-write)?|conveyor\\.sh|foreman\\.sh|research-file)(?![\\w.-])|\(issues_re)|(?i:\\bgithub\\.com\\b|\\bapi\\.github\\.)";
# Only a simple filter ends the search for a runner safely. A loop or group can run input after a separator.
def text_filter: "[ \\t]*(cat|tee|head|tail|wc|sort|uniq|tr|cut|grep|rg|jq|sed|awk)\(doc_args)[ \\t]*";
def text_pipe: "([ \\t]*\\|\(text_filter))*[ \\t]*";
def piped: test("^\\|&?\\n*$");
# A function's caller can redirect its output anywhere. Keep its whole body visible.
# Ordinary groups inherit a pipe or process substitution from their closing token.
def scoped_tokens:
  {"(": ")", "$(": ")", "<(": ")", ">(": ")", "{": "}", "`": "`", while: "done", until: "done", for: "done",
   select: "done", if: "fi", case: "esac"} as $close
  | "[^ \\t\\n;&|()<>=]+" as $name
  | "(?:function\\s+\($name)(?:\\s*\\(\\s*\\))?(?=\\s|$)|\($name)\\s*\\(\\s*\\))" as $signature
  | qtokens(true) as $ts
  | reduce range(0; $ts | length) as $i ({stack: [], out: $ts};
      .out[$i].grouped = any(.stack[]; .runs)
      # \\G resumes at the end of a signature or opener, including 'function f' without parentheses.
      | reduce ($ts[$i].code | scan("[$<>]?\\(|[)`]|\\G\\s*(?:(?:do|then|else|elif|!|time(?:\\s+-p)?)\\s+)*\\K(?:\($signature)|(?:[{}]|while|until|for|select|if|case|done|fi|esac)(?=\\s|[)<>]|$))")) as $word (.;
          # The body can start on the next line. Consume the signature as one word.
          if $word | test("^\($signature)$") then .function = true
          elif .stack[-1].close == $word then
            .stack[-1].start as $start
            | .stack |= .[:-1]
            | if ($ts[$i].s | piped) or ($ts[$i].code | contains(">("))
              then .out[range($start + 1; $i + 1)].grouped = true else . end
          elif $close[$word] then
            .function as $function
            | .function = false
            | .stack += [{close: $close[$word], start: $i,
                          runs: ($function or $word == "`" or ($close[$word] == ")" and $word != "("))}]
          else . end))
  | .out;
# Start at a command boundary outside quotes. Only a literal commit message may wrap the cat in "$(...)".
def textdoc:
  scoped_tokens as $ts
  | (first(range(0; $ts | length) | select($ts[.].c | contains("<<"))) // null) as $n
  | if $n == null then . else
    ($ts[:$n] | map(.c + .s) | join("")) as $before
    | ($ts[$n:] | map(.c + .s) | join("") | split("\n")) as $l
    | "(?<msg>git[ \\t]+commit[ \\t]+-m[ \\t]+\"\\$\\(cat)" as $message
    | ($l[0] | capture("\\A[ \\t]*(?:\($message)|(?!(done|fi|esac)\\b)\(lch)+)\(doc_args)[ \\t]*<<(?<t>-?)[ \\t]*(?:\\\\(?<bw>[\\w.-]+)|(?<q>['\"]?)(?<w>[\\w.-]+)\\k<q>)\(doc_args)\(text_pipe)\\z") // null) as $h
    | if $h == null or $ts[$n].grouped or ($l[0] | strip_quotes | test(shell_word)) then . else
      ($h.bw // $h.w) as $w
      | ($h.bw != null or $h.q != "") as $quoted
      | ($l[1:] | map(if $h.t == "-" then sub("^\t+"; "") else . end) | index([$w])) as $i
      | if $i == null or ($h.msg != null and (($l[$i+2] // "") | test("^[ \\t]*\\)\"") | not))
          or (($quoted | not) and ($l[1:$i+1] | any(test("\\$\\(|\u0060|\\\\$")))) then .
        elif $h.msg then
          # A quote opened after the message can span later lines.
          $before + ((($l[0] | split("$(")[0]) + ($l[$i+2:] | join("\n") | sub("^[ \\t]*\\)"; ""))) | textdoc)
        elif ($l[0] | (test(text_writer) or test(checkissue)) | not)
          and (($quoted | not) or ($l[1:$i+1] | join("\n") | test(doc_trigger_re))) then
          $before + ($l[0:$i+2] | join("\n"))
            + (if $i+2 < ($l | length) then "\n" + ($l[$i+2:] | join("\n") | textdoc) else "" end)
        else $before + $l[0] + "\n" + $l[$i+1]
          + (if $i+2 < ($l | length) then "\n" + ($l[$i+2:] | join("\n") | textdoc) else "" end)
        end
      end
    end;
# Keep curl's config for cfgok. For a shell script, strict must see spaces inside the quoted command too.
def output_words($outer):
  scoped_tokens | reverse | reduce .[] as $t ({out: [], runs: false, curl: false};
    (($t.s | piped) and .runs) as $runs
    | ($t.s == "|" and .curl) as $config
    | .curl = ($t.c | test("^\\s*curl\\s"))
    | .runs = ($runs or ($t.c | test("\\A\(text_filter)\\z") | not))
    | ($t.c | test("\\A[ \\t]*(echo|printf)[ \\t]")) as $print
    | .out += [($t.c |
        if $t.body then output_words($outer or $t.grouped)
        elif $print and $config then .
        elif ($print and ($outer or $runs or $t.grouped))
          or ((($print | not) or args_unsafe) and test("(\\A|\\$\\()[ \\t]*(\\S*/)?(eval|\(shell_word)[ \\t]+-[a-zA-Z]*c[a-zA-Z]*)[ \\t]"))
        then if strict then sh_parts | map(if .k == "s" or .k == "d" then .v[1:-1] | scan else .v end) | join("") else . end
        elif $print and (args_unsafe | not)
        then sh_parts | map(if .k | is_quote then "_" else .v end) | join("")
        else . end) + $t.s])
  | .out | reverse | join("");
def issue_var_re: "\\bissue\(flags)\\s+\(vword)";
def gh_argv_sep: "\\s*,[\\s;]*";
def gh_argv_flags: "(?:\(gh_argv_sep)-[^,\\s;]+(?:\(gh_argv_sep)[^,\\[\\];]+?)?)*";
def gh_argv_re: "gh(-write)?\(gh_argv_flags)\(gh_argv_sep)issue\(gh_argv_flags)\(gh_argv_sep)(create|new)\\b";
def gh_filing_re: "\\b(issue\(flags)\\s+(create|new)\\b|\(gh_argv_re)|gh(-write)?\(flags)\\s+issue\(flags)\\s+(?!-)\\S*[$`]|gh(-write)?\(flags)\\s+(?!-)\\S*[$`]|gh(-write)?\(flags)\\s+api\\s[^;&|\\n]*(\\bissues(?![/\\w-])|createIssue|=@|--input\\b|[$`]))";
def filing_re: "(\(gh_filing_re)|\(issue_var_re))";
def curl_k_re: "\\bcurl\\b.*\\s(-[a-zA-Z]*K|--config\\b)";
def wget_cfg_re: "\\bwget\\b.*\\s(-[a-zA-Z]*[ie]|--(config|input-file|execute)\\b)";
def expand_re: "\\bcurl\\b.*\\s--expand-(url|request-target)(?![\\w-])";
def url_computed:
  gsub("\\s+(--?(?:request|header|data(?:-raw|-binary|-ascii|-urlencode)?|json|output|user|max-time|connect-timeout|retry|retry-delay|retry-max-time|form|upload-file|cookie|cookie-jar|user-agent|referer|resolve|connect-to|write-out|proxy|proxy-user|oauth2-bearer|cacert|cert|key|capath|interface|range|dump-header|trace|trace-ascii)|-[sSLfiIknvGV]*[XHdmouAFbeEwT])(?:=|\\s+)?(?:'[^']*'|\"(?:[^\"\\\\]|\\\\(?s:.))*\"|\\S+)"; " ")
  | gsub("\\s+(-[sSLfiIknvGV]+|--[a-z][a-z-]*)(?=\\s|$)"; " ")
  | test("[$`]");
def cmd_why_s($raw; $s):
  if ($s | test("\\bcurl\\b.*\\s(-[a-zA-Z]*K\\s*-|--config(=|\\s+)-)(?=\\s|$)")) then
    "this curl reads a config from stdin (-K -), which the hook cannot read (pipe a literal printf or echo with no url line, or remove -K), so it may be an issue filing"
  elif ($s | test(curl_k_re)) then
    "this curl reads a config file (-K/--config), which the hook cannot read, so it may be an issue filing"
  elif ($s | test(wget_cfg_re)) then
    "this wget reads a config or input file, which the hook cannot read, so it may be an issue filing"
  elif ($s | test(expand_re) and test("\\{\\{") and writes) then
    "this curl expands its address (--expand-url or --expand-request-target), so its address is computed and it may be an issue filing"
  elif ($s | test("\\bcurl\\b") and test("[$`]") and writes) then
    if ($raw | url_computed) then
      "this curl's address is computed, so it may be an issue filing"
    elif ($s | test(issues_re)) then
      "this curl writes to a GitHub issues or GraphQL address, so it may be an issue filing"
    else
      "this curl sends a write with a variable or command substitution, so it may be an issue filing"
    end
  elif ($s | test("\\bwget\\b") and test("[$`]") and writes) then
    if ($s | test(issues_re)) then
      "this wget writes to a GitHub issues or GraphQL address, so it may be an issue filing"
    else
      "this wget sends a write with a variable or command substitution, so it may be an issue filing"
    end
  elif ($s | test(issues_re)) then
    "this command names a GitHub issues or GraphQL endpoint, so it may be an issue filing"
  elif ($s | test(issue_var_re)) then
    "this command has a variable or command substitution after the word issue, so it may be an issue filing"
  else null end;
def cmd_why:
  . as $raw
  | ($raw | decode_sep) as $d
  | cmd_why_s($raw; $d | strip_quotes | unedits)
    // (if $d != $raw then cmd_why_s($raw; $raw | strip_quotes | unedits) else null end);
def match_filing:
  test(filing_re)
  or test(issues_re)
  or (cmds | any(test(curl_k_re) or test(wget_cfg_re)
    or (test("\\b(curl|wget)\\b") and test("[$`]") and writes)
    or (test(expand_re) and test("\\{\\{") and writes)));
def kept_filing($kept; $g):
  ($kept | map(.c) | join(";")) as $raw
  | ($raw | decode_sep) as $d
  | $g or ($d | strip_quotes | unedits | match_filing)
    or ($d != $raw and ($raw | strip_quotes | unedits | match_filing));
# checkissue_dq: double-quoted capture `out="$(foreman check-issue ...)"` (including `| head -5`) stays one token in
# qtokens, so unwrap it only when the whole token ends at `)"`, holds no unsafe arg or text after `)`, runs a
# checkissue_plain command, and has no filing anywhere in its inner tokens.
def checkissue_dq:
  any(capture("\(checkissue_lead)\\w+=\"\\$\\(\\s*(?<inner>(?s:.*))\\)\"\\s*$");
    .inner
    | (args_unsafe | not)
    and (close_extra | not)
    and (qtokens | any(.c | checkissue_plain))
    and (kept_filing(kept_tokens(checkissue_plain); globbed) | not));
def checkissue_ok: checkissue_plain or checkissue_dq;
# With --arg text 1 (and strict) it prints the command as masked reads it, and tests nothing: filed counts the
# `issue create` calls in that text, so a quoted body that shows one is no call.
# With --arg why 1 it prints JSON describing why the command stayed a possible filing: {"kind":"gh"} for a gh filing
# or globbed command, {"kind":"other","part":<command>,"why":<reason>} for a non-gh command, or null.
.tool_input.command // ""
| if contains("<<") then textdoc else . end
| if test("\\b(echo|printf)\\b") or (strict and test(shell_word)) then output_words(false) else . end
| masked | if ($ARGS.named.text // "") != "" then decode_sep else
# globbed reads the commands before kept_tokens drops any: a read's bare endpoint or flag value can hold a brace list
# that bash makes into a post (`gh api {repos/o/n/issues,-f,title=x}`).
globbed as $g
| kept_tokens(checkissue_ok) as $kept
| if ($ARGS.named.why // "") != "" then
    if $g or ($kept | map(.c) | join(";") | decode_sep | strip_quotes | unedits | test(gh_filing_re)) then {kind: "gh"}
    else ($kept | map((.c | sub("^\\s+"; "") | sub("\\s+$"; "")) as $p | (.c | cmd_why) as $w | select($w != null) | {kind: "other", part: $p, why: $w}) | first // null) end
  else
    kept_filing($kept; $g)
  end end
