# SPDX-License-Identifier: Apache-2.0
# True when a Bash hook input's command files an issue (foreman.sh files says how it is read); run with jq -e.
# foreman.sh files and the plugin's filing and filed hook lines (filing-hook.sh) both read it.
# With --arg strict 1 (foreman.sh filed, for an output that links no issue) it keeps only what shows a filing: a quoted text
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
# The stack .k holds the open contexts: s and d quotes, c for (, C for $(, m for the second ( of a (( or $(( (arithmetic,
# where << is a shift), b for a backtick, B for an escaped backtick (\`)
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
# An escape of a backslash, a quote, a $ or a backtick is kept as it is written: bash decodes none out of a $'...'
# quote, and in one it decodes \x and \u to plain text, so it escapes,
# quotes and expands nothing (a %5C, also after a \, before a `$(` in a double-quoted gh api value, or a %27 on each
# side of one, leaves the substitution one that runs). An escape of a space or a tab gives a no-break space: it is
# still a space to each reader, but bash ends no word there, so unfiled reads no word break in it (`-Hx%20-o <url>` is
# one header value, not an output file).
def decoded: gsub(esc; ([.u // .x // .p | hex] | implode) as $d
  | if $d | test("[\\\\'\"$`]") then (if .u then "\\u" + .u elif .x then "\\x" + .x else "%" + .p end)
    elif $d | test("^[ \t]$") then ([160] | implode) else $d end);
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
  elif $c == "<" and $q == "<" and ($e | not) and ($t | test("^[sdhH]$") | not) and ((.k | map(select(test("^[mCb]$"))) | last) != "m")
  then .r = "o" | .t = false
  else . end
  | if $c == "\n" and (.hd | length) > 0 and .r == null and ($e | not) and (.k[-1] // "") != "H" and ($t | test("^[sd]$") | not)
    then .k += ["H"] | .l = "" else . end;
def scan: reduce (match("\(esc)|(?s:.)"; "g").string) as $c ({o: [], k: [], e: false, p: "", r: null, hd: [], he: false};
  (.k[-1] // "") as $t | .e as $e | .p as $q | (.k | length) as $n | ($c | test("\\s")) as $w
  | if ($c | length) > 1 then (if $t == "h" then . else ($c | decoded) as $d
      | .o += [if ($d | test("\\s")) and ($t == "s" or $t == "d") then "_" else $d end] | .p = "a" end) | .e = false
    elif .e then (if $c == "\n" and $t != "h" then . else (if $c == "`" and $t != "h" and any(.k[]; . == "b") then (if $t == "B" then .k |= .[:-1] else .k += ["B"] end) else . end)
      | .o += [if $t == "h" then empty elif $w and ($t == "s" or $t == "d") then "_" else $c end]
      | .p = (if $c == "$" and any(.k[]; . == "b") then "$" else "\\" end) end) | .e = false
    elif $t == "H" then (if .he then .he = false | (if $c == "\n" then . else .l += "\\" + $c end)
      elif $c == "\\" and (.hd[0].q | not) then .he = true elif $c != "\n" then .l += $c
      else .o += [(.l | scan), $c] | (if (if .hd[0].t then .l | sub("^\t+"; "") else .l end) == .hd[0].w
        then .k |= .[:-1] | .hd |= .[1:] else . end) | .l = "" end) | .p = $c
    elif $t == "h" then (if $c == "\n" then .k |= .[:-1] | .o += [$c] | .p = $c elif .k[-2] != "b" then . elif $c == "\\" then .e = true
      elif $c == "`" then .k |= .[:-2] | .o += [$c] | .p = "a" else . end)
    elif $t == "s" then (if $c == "\u0027" then .k |= .[:-1] else . end) | .o += [if $w then "_" else $c end] | .p = $c
    elif $t == "d" then (if $c == "\\" then .e = true elif $c == "\"" then .k |= .[:-1] elif $c == "`" then .k += ["b"]
      elif $c == "(" and .p == "$" then .k += ["C"] else . end) | .o += [if $w then "_" else $c end] | .p = (if $c == "\\" then .p else $c end)
    elif $c == "#" and (.p | test("^$|[\\s;&|()<>`]")) then .k += ["h"] | .p = $c
    else (if $t == "a" and ($c | test("[\\s;&|)`]")) and (.o | join("") | test("(^|[;&|()`\\n]|\\bin\\s)\\s*esac$")) then .k |= .[:-1] else . end)
      | (.k[-1] // "") as $t
      | (if $c == "\\" then .e = true elif $c == "\u0027" then .k += ["s"] elif $c == "\"" then .k += ["d"]
      elif $c == "`" then (if $t == "b" then .k |= .[:-1] else .k += ["b"] end) elif $c == "(" then .k += [if .p == "$" then "C" elif .p == "(" then "m" else "c" end]
      elif $c == ")" and ($t == "c" or $t == "C" or $t == "m") then .k |= .[:-1]
      elif $w and (.o | join("") | test("(^|[;&|()`{!\\n]|\\b(do|then|else|if|elif|while|until|time)\\s)\\s*case$")) then .k += ["a"] else . end) | .o += [$c]
      | .p = (if ($c == "`" and $t == "b") or ($c == ")" and $t == "C") then "a" elif $c == "\\" then .p else $c end)
    end | heredoc($c; $t; $e; $q; $n)) | .o + (if .k[-1] == "H" then [.l | scan] else [] end) | join("");
# searches: each quoted part of the words of a search command (rg, grep, egrep, fgrep or git grep at the start of a
# command) made _: its pattern is text it looks for, never a command (`rg 'gh issue create' f`). A double quote with a $,
# a backtick or a backslash in it, and any word after one, are kept: a command substitution there runs.
def searches: gsub("(?<c>(^|[;&|\\n({!`]|\\$\\()\\s*((do|then|else|elif|if|while|until|time)\\s+)*(rg|e?grep|fgrep|git\\s+grep)(?>\\s+(?>[^\\s;&|()<>'\"`$\\\\]|'[^']*'|\"[^\"`$\\\\]*\")+)*)";
  .c | gsub("'[^']*'|\"[^\"]*\""; "_"));
def masked: if strict then scan else decoded | searches end;
# cmds: the command cut at each `;`, `&`, `|` and newline that ends a command; the `&` of a redirection (`&>x`, `2>&1`,
# `<&3`) and the `|` of `>|x` are part of the redirection, not an end. A backslash and newline are removed before it,
# as bash joins the two lines into one command.
def cmds: [splits(";|\\n|(?<![<>])&(?!>)|(?<!>)\\|")];
# qcmds: cmds, with no cut inside a quote or after a backslash, where bash ends no command: a `gh api` edit whose quoted
# body has a newline or a `;` stays one command, so unfiled can read it whole. A quote with no end is one character.
# unfiled reads it, which drops a command only when the whole of it is read (call), and globbed reads it. quoted: a
# single-quoted text, or a double-quoted one with a character after a backslash as text.
def quoted: "'[^']*'|\"(?:[^\"\\\\]|\\\\(?s:.))*\"";
def qcmds: [match("(?:\(quoted)|\\\\(?s:.)|[^;\\n&|'\"\\\\]|(?<=[<>])&|&(?=>)|(?<=>)\\||['\"\\\\])+"; "g").string];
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
def redir: "\\s+[0-9]*(>>?|>\\||&>>?|<|[<>]&)\\s*(\(lch)+|'[^']*'|\"[^\"$`\\\\]*\"|&?[0-9]+-?|&-)(?=\\s|$)";
def call($prog; $flag; $end): "^[\\s({!]*((do|then|else|elif|if|while|until|time)\\s+|\\w+=\\$\\(\\s*)*\($prog)(?>\($flag)|\(redir))*\\s+\($end)(?>\($flag)|\(redir))*[\\s)]*$";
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
# character can be one: globbed reads a `gh api` with one as a filing before unfiled drops it), sch one of a host, owner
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
# unfiled: the commands that file no issue dropped: a `gh api` on one issue or the comments (`repos/<owner>/<repo>/issues/<n>`
# or `.../issues/comments`, any method, the path written out), a `gh api` on a repository path with no issues part
# (opath, any method), a `gh api` GET of any path (in double quotes, variables
# in it), a curl or wget GET of one URL (in double quotes, variables in it), a curl GET of one URL with its data in the
# query (curlq, with a curlg before or after the URL), and a curl of one URL on a host that is not GitHub's (curlsend,
# otherhost). A command with a space out of quotes that bash ends no word at (any but a space, a tab or a newline, such
# as the no-break space of a decoded %20) is kept: the readers would read two words where bash passes one.
def unfiled: qcmds | map(select((gsub(quoted; "") | test("[^\\S \t\n]"))
    or (test(api(anyflag; endword(ipath; ipath)))
    or test(api(anyflag; endword(opath; opath)))
    or test(api(getflag; endword("(?!-)\(wch)+"; "(?!-)(\(wch)|\(dvar))+")))
    or test(call("curl"; curlget; weburl))
    or test(call("curl(?>\(curlq)|\(redir))*\(curlg)"; curlq; weburl))
    or test(call("curl"; curlq; "\(weburl)(?>\(curlq)|\(redir))*\(curlg)"))
    or test(call("curl"; curlsend; endword(otherhost; otherhost)))
    or test(call("wget"; wgetget; weburl)) | not))) | join(";");
# unedits: with strict, the commands that are a `gh api` PATCH dropped.
def unedits: if strict then cmds | map(select(test("\\bgh(-write)?\(flags)\\s+api(\\s+\\S+)*?\\s+(-X\\s*|--method[=\\s]\\s*)(?i:PATCH)\\b") | not)) | join(";") else . end;
# globbed: a `gh api` command with a glob (`*`, `?`, `[`) or a brace list (a `{` with a `,` or `..` after it in its word)
# out of quotes and not after a backslash, in any word: bash can make that word an issues path, or more words, which
# the filing test below cannot read (`gh api -X POST repos/o/n/issue[s] -f title=x`, with a file of that name). A quoted
# part and an escaped character are text, and gh's `{owner}` has no comma. With strict, a PATCH is dropped, as unedits
# drops it.
def globbed: qcmds | map(gsub("\(quoted)|\\\\(?s:.)"; "_")) | join(";") | unedits | cmds
  | any(test("\\bgh(-write)?\(flags)\\s+api(?!\\S)") and test("[*?\\[]|\\{\\S*(,|\\.\\.)"));
def writes: test("(?i:\\bpost\\b)|\\s-(-(data|json|form|upload-file|body)|[a-zA-Z]*[dFT])");
# textdoc: a whole command that is `cat`, redirections (redir) and one here-document whose word is quoted ('EOF' or "EOF"), its body
# up to its word's line or the end, and nothing after: bash expands nothing in that body and runs none of it, so it
# files nothing (an example of a filing shown to the owner). The strict read reads it as no filing: scan reads each
# line of a here-document as a command, as bash or a $(...) can run it.
def textdoc: split("\n") as $l
  | any($l[0] | capture("^\\s*cat(?>\(redir))*\\s+<<(?<t>-?)\\s*(?<q>['\"])(?<w>[\\w.-]+)\\k<q>(?>\(redir))*\\s*$");
    . as $h | $l[1:] | map(if $h.t == "-" then sub("^\t+"; "") else . end) | index([$h.w]) as $i
    | $i == null or ($l[$i + 2:] | all(. == "")));
# With --arg text 1 (and strict) it prints the command as masked reads it, and tests nothing: filed counts the
# `issue create` calls in that text, so a quoted body that shows one is no call.
.tool_input.command // "" | if strict and textdoc then "" else masked end | if ($ARGS.named.text // "") != "" then . else .
# A backslash and newline are joined before unfiled cuts the command (qcmds), as bash joins the two lines; an escaped
# backslash (`\\`) before a newline is kept, so that newline still ends the command.
| gsub("(?<b>\\\\\\\\)|\\\\\\n"; .b // "")
# globbed reads the commands before unfiled drops any: a read's bare endpoint or flag value can hold a brace list
# that bash makes into a post (`gh api {repos/o/n/issues,-f,title=x}`).
| globbed as $g
| unfiled
| gsub("\\$?[\"\u0027]|\\\\(\\n|\\\\)?"; "")
| unedits
| $g or test("\\b(issue(?>\\s+-(-[^\\s=]*(=\\S*|\\s+[^-\\s]\\S*)?|[^-\\s](\\s+[^-\\s]\\S*)?(?=\\s)|[^-\\s]\\S+))*\\s+((create|new)\\b|\(vword))|gh(-write)?\(flags)\\s+issue\(flags)\\s+(?!-)\\S*[$`]|gh(-write)?(?>\\s+-(-[^\\s=]*(=\\S*|\\s+[^-\\s]\\S*)?|[^-\\s](\\s+[^-\\s]\\S*)?(?=\\s)|[^-\\s]\\S+))*\\s+(?!-)\\S*[$`]|gh(-write)?(?>\\s+-(-[^\\s=]*(=\\S*|\\s+[^-\\s]\\S*)?|[^-\\s](\\s+[^-\\s]\\S*)?(?=\\s)|[^-\\s]\\S+))*\\s+api\\s[^;&|\\n]*(\\bissues(?![/\\w-])|createIssue|=@|--input\\b|[$`]))")
  or test("repos/[^/\\s]+/[^/\\s]+/issues(?![/\\w.-])|/graphql(?![/\\w.-])")
  or (cmds | any(test("\\bcurl\\b.*\\s(-[a-zA-Z]*K|--config\\b)") or test("\\bwget\\b.*\\s(-[a-zA-Z]*[ie]|--(config|input-file|execute)\\b)")
    or (test("\\b(curl|wget)\\b") and test("[$`]") and writes)
    or (test("\\bcurl\\b.*\\s--expand-(url|request-target)(?![\\w-])") and test("\\{\\{") and writes))) end
