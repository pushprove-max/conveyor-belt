# SPDX-License-Identifier: Apache-2.0
# The owner's yes on an issue's benefit (BENEFIT, lib/pick.sh), sourced by lib/issues.sh for openissues(), and the
# fences the benefit hold reads (benefitmarked(), below), sourced by lib/pick.sh for upread().
# The open issues given, each whose text has a line starting `Benefit approved:` with benefitYes: true when such a
# line was put in the text by the account gh is signed in as (GitHub's viewer: the account the Foreman adds the line
# with) or by the repository's owner (a user; an organization never edits). A collaborator can write or edit any
# issue's text, so who opened the issue or who last saved its text says nothing of who wrote the line. Each line is
# compared by its letters and digits only, in lower case (`norm`), so ` Benefit  approved: 2026-11-27` and
# `Benefit approved: 2026-11-27` are one line, and `Benefit approved? Waiting for the owner.` is another. The
# versions (with no edit, the text as opened) are read oldest first (`step`), and each version keeps groups of the
# owner's lines (`g`): a save by anyone else leaves none. A save by one of the two that adds lines, of lines that
# start with `Benefit approved:` and of all lines both, makes a group of them, with one yes for each added line less
# the most of them that can each be paired with a different line it takes out that may be another person's (of
# which the version before has more copies than the groups surely hold: a group surely holds each copy of a line
# beyond the number of lines its save took out that the copy can be a typo fix of, `mine`) and that it can be a
# typo fix of (`near`:
# each word, a run of letters and digits, or two words written as one, has a word of the other with at most one
# letter or digit added, taken out or changed, or two next to each other swapped, `one`, or with two letters (no
# digit) taken out and nothing else changed, `two`, where each word, also each of two written as one, keeps more
# letters than it loses or loses only doubled letters, and loses a first letter only when it doubles the letter beside
# it, so no word goes (`owenerr` and `aaowner` are `owner`, `mmss` is `ms`, and `owneerr2026` is `owner, 2026`, but `disapproved` is no fix of
# `approved`, nor `hr` of `ms`, nor `22` of `11`, nor `100` of `10000`, nor `savings` of `No savings`, nor `observed`
# of `No observed`, nor `NNTP` of `No NNTP`, nor `measured` of `unmeasured`), and no word is added or taken out,
# also not as the letters taken out of two written as one (`gone`: `nonproduction` is no fix of `No nonproduction`,
# nor `measured` of `A measured`, but `again` is a fix of `a ggain`, as the word left is not the same), `fits`: two words
# are not one only when that one is either word unchanged, so it keeps no letter of the other, `joined`: `ddrescue`
# is no fix of `dd, ddrescue`, but `cached` is one of `cache dd` and `cache` one of `cachee e`;
# `matched` pairs them). A group knows each of its lines by its place in the text: each later save's lines are
# paired with the lines before it, the most of them kept in their order (`align`), so a line the save takes out comes
# out of the group that has that line, also when other groups have copies of it (`drop`). Only when the same save also
# puts a copy in at another place (a move) can the copy taken out be either: then it comes out of the group it takes
# the most yeses from, and a copy kept takes the place of a copy put in. When a save takes out more copies of a line
# than the groups lose, a group's copy kept can be the one taken out (a heading moved round it): then each group's
# copy of that line is one that can be taken out, less a copy kept for sure (`sure`): one in the lines the save left
# as they were at the start or at the end that each longest pairing of the lines keeps (so not one that the same
# line beside it, or a copy taken out, can take the place of), and the copies left take the places of those kept and put in; the group then has one yes for each line left less those that can be paired
# with a line its save took out (`yeses`), and a group with no yes left is gone. So a quote of a collaborator's line
# (`> Benefit approved: ...`) is no yes, a `Benefit not approved:` line the owner makes an approval is one, and a
# new line kept from the save that fixed another keeps its yes when the fixed line goes. A fix of a typo
# in a collaborator's approval line is none either, also beside a fix of its spaces or of another line's, or of a
# typo in the word `Benefit`; the owner's new date in place of their own line keeps the yes, and two new lines in
# place of a collaborator's line give one, as does one in place of a note such as `Benefit: No live case known.`; a
# copy the owner adds and then takes out again leaves no yes for the copy that was there before it, taking out one of
# two copies the two put there in two saves leaves the other its yes, and taking out a collaborator's other line
# leaves the owner's line its yes. The issue has the yes when the newest version has a group. The yes is for the
# text they saw: that version and every one after it were saved
# by one of the two. A collaborator who rewrites the issue under the owner's line holds it again, and a later save by
# the owner (a typo fix, also one that fixes the spaces, case, marks or words of an approval line a collaborator
# wrote) does not release it: only a new yes does, a `Benefit approved:` line one of the two adds (a new date, the
# same line again, or one in place of a note that is not that line). The text, its edit history and the two accounts come from one GraphQL question asked after the list: the list's text only chooses which issues to ask about, so a line removed between
# the two reads gives no yes. History that cannot be read whole gives no yes: more than 100 versions, a version
# deleted from it, a newest version that is not the text, a first not saved by the author. The answer goes to jq as a
# file, not an argument: a long edit history is over the size of one argument.
benefityes() { # <open issues json>
  local qs='' n ns r
  ns=$(jq -r '.[] | select(any(.body // "" | splits("\r?\n"); startswith("Benefit approved:"))) | .number' <<<"$1") || return 1
  for n in $ns; do
    qs+=" i$n: issue(number: $n) { number body author { login } userContentEdits(first: 100) { totalCount nodes { editedAt deletedAt diff editor { login } } } }"
  done
  [ -n "$qs" ] || { printf '%s\n' "$1"; return 0; }
  # An issue deleted between the two reads makes gh fail with the others' answers: it gets no yes.
  r=$(gh api graphql -F owner='{owner}' -F repo='{repo}' -f query="query(\$owner: String!, \$repo: String!) { viewer { login }
    repository(owner: \$owner, name: \$repo) { owner { login }$qs } }") || jq -e '.data.viewer.login | strings' >/dev/null 2>&1 <<<"${r:-null}" \
    || { echo "conveyor: the benefit approvals of the open issues could not be read (gh api graphql)" >&2; return 1; }
  jq -c --slurpfile r <(printf '%s\n' "$r") '$r[0] as $r | def approvals: [splits("\r?\n") | select(startswith("Benefit approved:"))];
    def norm: ascii_downcase | gsub("[^a-z0-9]"; "");
    def tally: group_by(.) | map({key: .[0], value: length}) | from_entries;
    def pos: [0, .] | max;
    def words: ascii_downcase | [scan("[a-z0-9]+")];
    def forms($k): [splits("\r?\n") | select(norm == $k) | words] | unique;
    def one($s; $t): if ($s | length) < ($t | length) then one($t; $s) else ($s | explode) as $x | ($t | explode) as $y
      | (first(range($y | length) | select($x[.] != $y[.])) // ($y | length)) as $p
      | if ($x | length) == ($y | length) then $x[$p + 1:] == $y[$p + 1:] or ($x[$p] == $y[$p + 1] and $x[$p + 1] == $y[$p] and $x[$p + 2:] == $y[$p + 2:])
        else ($x | length) == ($y | length) + 1 and $x[$p + 1:] == $y[$p:] end end;
    def digits: [explode[] | select(. >= 48 and . <= 57)] | length;
    def squeeze: . as $c | [range(length) | select(. == 0 or $c[.] != $c[. - 1]) | $c[.]];
    def sub($w; $p): ($w | explode) as $x | ($p | explode) as $y | ($w | length) >= ($y | length) and ($w | digits) == ($p | digits)
      and (($y | length) > ($x | length) - ($y | length) or ($x | squeeze) == ($y | squeeze))
      and all(range($x | index($y[:1]) // 0); . as $i | $x[$i] == $x[$i + 1] or ($i > 0 and $x[$i] == $x[$i - 1]))
      and (reduce ($w | explode[]) as $c (0; if . < ($y | length) and $y[.] == $c then . + 1 else . end)) == ($y | length);
    def two($s; $t): if ($s | length) < ($t | length) then two($t; $s) else ($s | length) == ($t | length) + 2 and sub($s; $t) end;
    def two($p; $q; $t): if ($p + $q | length) != ($t | length) + 2 then two($p + $q; $t)
      else any(range([1, ($p | length) - 2] | max; ([($p | length), ($t | length) - 1] | min) + 1); . as $k | sub($p; $t[:$k]) and sub($q; $t[$k:])) end;
    def gone($p; $q; $t): $p == $t or $q == $t;
    def joined($p; $q; $t): (one($p + $q; $t) or two($p; $q; $t)) and (gone($p; $q; $t) | not);
    def fits($a; $b): reduce range($a | length + 1) as $i ([]; . as $m | . + [reduce range($b | length + 1) as $j ([];
        . + [($i == 0 and $j == 0) or ($i > 0 and $j > 0 and $m[$i - 1][$j - 1] and (one($a[$i - 1]; $b[$j - 1]) or two($a[$i - 1]; $b[$j - 1])))
          or ($i > 1 and $j > 0 and $m[$i - 2][$j - 1] and joined($a[$i - 2]; $a[$i - 1]; $b[$j - 1]))
          or ($i > 0 and $j > 1 and $m[$i - 1][$j - 2] and joined($b[$j - 2]; $b[$j - 1]; $a[$i - 1]))])]) | .[-1][-1];
    def near($x; $y): any($x[]; . as $p | any($y[]; fits($p; .)));
    def matched: . as $adj
      | def aug($i): def go($rs): if $rs == [] then .ok = false
          else ($rs[0] | tostring) as $r | if .seen[$r] then go($rs[1:]) else .seen[$r] = true
            | if .m[$r] == null then .m[$r] = $i | .ok = true
              else aug(.m[$r]) | if .ok then .m[$r] = $i else go($rs[1:]) end end end end;
        go($adj[$i]);
      reduce range($adj | length) as $i ({m: {}, n: 0}; .seen = {} | aug($i) | .n += (if .ok then 1 else 0 end)) | .n;
    def yeses: [.k | to_entries[] | .key as $s | range(.value) | $s] as $ks | ($ks | length) - ([$ks[] as $s | .e[$s] // []] | matched);
    def mine($n): [.[] | (.k[$n] // 0) - (.e[$n] // [] | length) | pos] | add // 0;
    def align($p; $q): ($p | length) as $lp | ($q | length) as $lq | ([$lp, $lq] | min) as $mn
      | (first(range($mn) | select($p[.] != $q[.])) // $mn) as $b
      | (first(range($mn - $b) | select($p[$lp - 1 - .] != $q[$lq - 1 - .])) // ($mn - $b)) as $s
      | $p[$b:$lp - $s] as $x | $q[$b:$lq - $s] as $y | ($x | length) as $n | ($y | length) as $w
      | (reduce range($n - 1; -1; -1) as $i ([[range($w + 1) | 0]]; .[-1] as $nx
        | . + [reduce range($w - 1; -1; -1) as $j ([0]; . + [if $x[$i] == $y[$j] then $nx[$j + 1] + 1 else ([$nx[$j], .[-1]] | max) end]) | reverse])) as $t
      | ({i: 0, j: 0, m: {}} | until(.i >= $n or .j >= $w; if $x[.i] == $y[.j] then .m["\(.i)"] = .j | .i += 1 | .j += 1
          elif $t[$n - .i - 1][.j] >= $t[$n - .i][.j + 1] then .i += 1 else .j += 1 end) | .m) as $m
      | [[range($lp) | if . < $b then . elif . >= $lp - $s then . - $lp + $lq else ($m["\(. - $b)"] // null | if . == null then null else . + $b end) end], $b, $lq - $s];
    def lcsn($x; $y): ($y | length) as $w | reduce $x[] as $c ([range($w + 1) | 0]; . as $r
      | reduce range($w) as $j ([0]; . + [if $c == $y[$j] then $r[$j] + 1 else ([$r[$j + 1], .[-1]] | max) end])) | .[-1];
    def sure($pv; $nv; $m; $lo; $hi): ([$m[] | numbers] | length) as $n
      | reduce (range($pv | length) | select($m[.] != null and ($m[.] < $lo or $m[.] >= $hi) and ($pv[.] | startswith("Benefit approved:")))
          | . as $i | select(lcsn($pv[:$i] + $pv[$i + 1:]; $nv) < $n)) as $i ([]; .[$m[$i]] = true);
    def drop($m; $xs; $un; $sure): map(.p |= map_values(map($m[.])))
      | reduce ([.[] | .p | keys[]] | unique[]) as $k (.;
          [.[] | .p[$k] // [] | .[]] as $all | (($xs[$k] // 0) - ($un[$k] // [] | length)) as $r
          | (if $r > ([$all[] | select(. == null)] | length) then [(($un[$k] // []) + [$all[] | numbers | select($sure[.] != true)] | sort),
              map(if .p[$k] then .p[$k] |= map(if . != null and $sure[.] != true then null else . end) else . end)]
            else [$un[$k] // [], .] end) as [$f, $g0] | $g0
          | ([[.[] | .p[$k] // [] | .[] | select(. == null)] | length, $r] | min) as $d
          | reduce range($d) as $_ (.; . as $g | ([range(length) | select(any($g[.].p[$k] // [] | .[]; . == null))]
              | min_by(. as $i | [($g[$i] | .k[$k] -= 1 | yeses) - $g[$i].c, $i])) as $i
            | .[$i].p[$k] |= (index([null]) as $z | del(.[$z])) | .[$i].k[$k] -= 1 | .[$i].c = (.[$i] | yeses))
          | reduce range(length) as $i ({g: ., u: 0}; reduce range(.g[$i].p[$k] // [] | length) as $z (.;
              if .g[$i].p[$k][$z] == null then .g[$i].p[$k][$z] = $f[.u] | .u += 1 else . end)) | .g)
      | map(.p |= map_values(map(numbers)) | .k = (.p | map_values(length)) | .c = yeses | select(.c > 0))
      | map(.p |= map_values(select(length > 0)) | .k |= map_values(select(. > 0)));
    def step($x; $who): ($x.text | [approvals[] | norm] | tally) as $a | ($x.text | [splits("\r?\n") | norm] | tally) as $l
      | if ($x.by | IN($who[])) | not then {a: $a, l: $l, t: $x.text, g: []}
        else .a as $pa | .l as $pl | .g as $pg | .t as $pt
        | [$pl | to_entries[] | .key as $n | [.value - ($l[$n] // 0), .value - ($pg | mine($n))] | min | pos | range(.) | $n] as $gone
        | [$a | to_entries[] | .key as $n | [.value - ($pa[$n] // 0), ($l[$n] // 0) - ($pl[$n] // 0)] | min | pos | range(.) | $n] as $added
        | ($gone | map(. as $k | $pt | forms($k))) as $gw
        | ({k: ($added | tally), e: ($added | unique | map(. as $s | ($x.text | forms($s)) as $f
            | {key: $s, value: [range($gw | length) | select(near($gw[.]; $f))]}) | from_entries)} | .c = yeses) as $n
        | [$pt | splits("\r?\n")] as $pv | [$x.text | splits("\r?\n")] as $nv | align($pv; $nv) as [$m, $lo, $hi]
        | ([range($pv | length) | select($m[.] == null) | $pv[.] | select(startswith("Benefit approved:")) | norm] | tally) as $xs
        | (reduce ($m[] | numbers) as $j ([]; .[$j] = true)) as $hit
        | ([range($nv | length) | select($hit[.] != true) | {key: ($nv[.] | select(startswith("Benefit approved:")) | norm), value: .}]
          | group_by(.key) | map({key: .[0].key, value: map(.value)}) | from_entries) as $un
        | (if $xs == {} then [] else sure($pv; $nv; $m; $lo; $hi) end) as $sure
        | ($pg | drop($m; $xs; $un; $sure)) as $kg | [$kg[] | .p[][]] as $used
        | ($n | .p = (.k | with_entries(.key as $s | .value as $c | .value = (($un[$s] // []) - $used)[:$c]))) as $n
        | {a: $a, l: $l, t: $x.text, g: ($kg + (if $n.c > 0 then [$n] else [] end))} end;
    def versions: if .userContentEdits.totalCount == 0 then [{by: .author.login, text: .body}]
      else .userContentEdits.nodes | sort_by(.editedAt) | map({by: .editor.login, text: (if .deletedAt == null then .diff else null end)}) end;
    def yes($who): versions as $v | .body as $b
      | .userContentEdits.totalCount == (.userContentEdits.nodes // [] | length) and all($v[]; .text | type == "string")
      and $v[-1].text == $b and $v[0].by == .author.login
      and (reduce $v[] as $x ({a: {}, l: {}, t: "", g: []}; step($x; $who)) | .g != []);
    [$r.data.viewer.login, $r.data.repository.owner.login | strings] as $who | [$r.data.repository // {} | .[] | objects | select(.number != null)] as $got
    | map(.number as $n | (first($got[] | select(.number == $n)) // null) as $i | if $i == null then . else .benefitYes = ($i | yes($who)) end)' <<<"$1"
}
# The code fences in the text the benefit hold reads (benefitwait, BENEFIT in lib/pick.sh, which upread() gives the
# issues this way): each issue whose text says no live case is known or the gain was not measured (benefitlive) gets
# benefitmarked, that text (benefittext) as unfenced() marks it (foreman/filing-cause.sh, the one reader of code
# fences: \001 before each line in a block, \002 before its opening fence). benefitwait holds such an issue that has no
# benefitmarked. Only those issues run awk, one each; a jq or awk that fails fails the call.
. "${BASH_SOURCE[0]%/*}/../foreman/filing-cause.sh" || return 1
benefitmarked() { # <open issues json>
  local ts t m=()
  ts=$(jq -c "$BENEFIT"' .[] | benefittext | if benefitlive then . else null end' <<<"$1") || return 1
  [[ $ts == *'"'* ]] || { printf '%s\n' "$1"; return 0; } # no issue with that text: the list as it is
  while IFS= read -r t; do
    [ "$t" = null ] || { t=$(jq -r . <<<"$t") && t=$(unfenced 0 "" "$t" 1) && t=$(printf '%s' "$t" | jq -Rs .); } || return 1
    m+=("$t")
  done <<<"$ts"
  jq -c --slurpfile m <(printf '%s\n' "${m[@]}") '[., $m] | transpose | map(.[0] + if .[1] == null then {} else {benefitmarked: .[1]} end)' <<<"$1"
}
