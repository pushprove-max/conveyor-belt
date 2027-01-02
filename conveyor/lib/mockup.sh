# SPDX-License-Identifier: Apache-2.0
[ "${ISSUEFORM_SRC-}" = "${BASH_SOURCE[0]%/*}/issueform.sh" ] || . "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1 # DWSHOTWIDTHS

# The approved mockup of a card's issue (issue 2036): the file `conveyor.sh mockup` stored (MOCKUPS/<issue>.html,
# commands/mockup.sh), copied to <worktree>.mockup.html, beside the worktree so no `git add` takes it (tidy(),
# lib/push.sh, removes it with the card's other files; block() keeps it, below), and the brief line that names it (cardopen(), lib/card.sh). Copied
# once, as the card starts (a retried card starts again, so it gets a fresh copy): a mockup stored again while the card
# runs reaches only the next card. A slice of a split (its body opens "Follow-up of #N: slice ", lib/slices.sh,
# lib/splithelpers.sh), filed as an issue or as a card with no issue, with no mockup of its own gets that of its parent issue N;
# a review follow-up (its body opens "Follow-up to #N (Conveyor card ", fuparent() in lib/paths.sh), filed either way,
# gets that of issue N. Up that chain (a follow-up of a follow-up, of a slice), the first issue with a stored mockup
# gives it, at most FUDEPTHMAX (lib/paths.sh) steps back; each step past the first reads that issue (ghissue(),
# lib/ghlimit.sh; a slice's parent is the read cardopen() made, SLICEJ, bug: a second read that GitHub's limit refused
# sent the slice back to the queue; one that read did not get is read again and kept only as the owner approved its
# text, ownedtext(), lib/paths.sh, so a parent held after the yes, or never released and not the owner's, gives no
# mockup). The search takes the nearest attached files and can read parents for those files alone, even when
# no mockup is stored. An issue up the chain that cannot be read gives no mockup
# (said on stderr), as before the chain was read; one GitHub's limit refused fails with 3, printing that issue's number,
# so cardopen() (lib/card.sh) gives the card back and names it. Any other card of issue 0 gets none. A copy left from an earlier start is removed first.
# Sourced by lib/card.sh.
# A card that blocks keeps its copy with its patch (block(), lib/push.sh), so a retry that would land that patch on its
# kept review, with no review, has it reviewed again when its own copy is not the one that review read (mockupsame(),
# resumeplan() in lib/card.sh), except a legacy review-land retry.
# A mockup with a <pre> element (a terminal view drawn as fixed-width text, issue 2916) also gets its frames as text
# (mockupframes(), below) in <worktree>.mockup.frames.txt beside the copy, removed with it as the card ends; block()
# does not keep it, as a retry makes it again from its copy. Its brief lines follow the mockup line. Frames text over
# MOCKUPFRAMESMAX characters is not written, and those lines are left out.
# Prints the lines, or nothing; fails, saying why, when the copy or its frames file cannot be made (1) or GitHub's limit
# refused a read (3).
cardmockup() { # <worktree> <issue number> <issue json>
  local n=$2 j=$3 i=0 rc f
  local bundle
  bundle=$(jq -r '.body // "" | split("\n")[] | capture("^Stored files: (?<id>lane-[a-zA-Z0-9_-]+)\\r?$").id' <<<"$j") || return 1
  [ -z "$bundle" ] || cardattachments "$1" "$n" "$bundle" || return 1
  rm -f "$1.mockup.html" "$1.mockup.frames.txt"
  [ "$n" != 0 ] && [ -f "$MOCKUPS/$n.html" ] || n=''
  while [ -z "$n" ]; do
    n=$(sliceparent "$j"); [ -n "$n" ] || n=$(fuparent "$j") # lib/paths.sh
    [ -n "$n" ] || return 0
    # Keep the nearest bundle while looking for the first approved mockup.
    if [ -z "$bundle" ] && [ -f "$MOCKUPS/$n.bundle" ]; then
      bundle=$(<"$MOCKUPS/$n.bundle") && [[ $bundle =~ ^lane-[a-zA-Z0-9_-]+$ ]] || { echo "invalid stored files for #$n"; return 1; }
      cardattachments "$1" "$n" "$bundle" || return 1
    fi
    [ ! -f "$MOCKUPS/$n.html" ] || break
    if ! compgen -G "$MOCKUPS/*.html" > /dev/null; then
      [ -z "$bundle" ] && compgen -G "$MOCKUPS/*.bundle" > /dev/null || return 0
    fi
    i=$((i + 1)); [ "$i" -lt "$FUDEPTHMAX" ] || return 0
    if [ -n "${SLICEP:-}" ] && [ "$n" = "$SLICEP" ] && [ -n "${SLICEJ:-}" ]; then j=$SLICEJ rc=0; else j=$(ghissue "$n" parent); rc=$?; fi # SLICEP, SLICEJ: the slice's parent, read as the card started (slicepre(), lib/paths.sh), not read again; a parent that read did not get (SLICEJ "") is read as any issue up the chain is (bug: its mockup search stopped there)
    [ "$rc" != 0 ] || [ "$n" != "${SLICEP:-}" ] || [ -n "${SLICEJ:-}" ] || j=$(ownedtext "$n" "$j") || rc=1 # as the owner approved its text (ownedtext(), lib/paths.sh), as sliceget() reads it: one held after the yes, or never released and not the owner's, is refused. Bug: its text now, which the owner never approved, chose the mockup
    [ "$rc" != 3 ] || { echo "conveyor: GitHub's limit refused the read of issue #$n, which this card follows up, to find its approved mockup" >&2; printf '%s\n' "$n"; return 3; }
    [ "$rc" = 0 ] && [ -n "$j" ] || { echo "conveyor: issue #$n, which this card follows up, could not be read, so the card has no mockup from it" >&2; return 0; }
    n=''
  done
  cp "$MOCKUPS/$n.html" "$1.mockup.html" 2>/dev/null || { rm -f "$1.mockup.html"; echo "the engine could not copy the approved mockup $MOCKUPS/$n.html to $1.mockup.html"; return 1; }
  f=$(mockupframes "$1.mockup.html" 2>&1) && { [ -z "$f" ] || printf '%s\n' "$f" > "$1.mockup.frames.txt"; } \
    || { rm -f "$1.mockup.html" "$1.mockup.frames.txt"; echo "the engine could not write the frames of the approved mockup $MOCKUPS/$n.html to $1.mockup.frames.txt: ${f:0:300}"; return 1; }
  printf 'Mockup (the approved spec): %s.mockup.html. Compare the page you change with it.\n' "$1"
  [ -z "$f" ] || printf '%s\n' "Its terminal frames as text: $1.mockup.frames.txt. A terminal view you change matches its frame line for line: the parts of each line in the frame's order, its labels and its marks. Name each line that differs and why. $MOCKUPMARKS" \
    'The review reports a line of a changed terminal view that differs from its frame, with no reason in the issue, as a P2 finding.' \
    'The review reports a marked run of a changed terminal view that has another emphasis than its mark, with no reason in the issue, as a P2 finding.'
}
cardattachments() { # <worktree> <issue> <bundle>
  local f
  [ -d "$MOCKUPS/$3" ] || { echo "missing stored files for #$2 ($3)"; return 1; }
  if [ -f "$MOCKUPS/$3/mockup.html" ] && [ ! -f "$MOCKUPS/$2.html" ]; then
    echo "missing approved mockup for #$2 ($3)"
    return 1
  fi
  for f in "$MOCKUPS/$3"/*; do
    [ "${f##*/}" != mockup.html ] || continue
    mkdir -p "$1.attachments.d" && cp "$f" "$1.attachments.d/" || { echo "could not copy $f"; return 1; }
    printf 'Attached: %s.attachments.d/%s\n' "$1" "${f##*/}"
  done
}
MOCKUPFRAMESMAX=200000
# The sentence of the frames line that gives the marks of the frames (issue 2917) their meaning.
MOCKUPMARKS="The marks in braces are the look: give each run of the view the same emphasis as its mark's line under ## Styles (color role, bold, filled, underlined), with the view's own style names. Add a test that reads those styles only where the card rule \`Tests a change needs\` asks for a check. A mark whose rule only highlights what is new in the mockup is no style of the view: name it and leave it out."
# The text of each <pre> element of an HTML file (tags removed, entities decoded, the newline after <pre> and the
# newlines at its end left out), each led by `## <the text of the nearest heading before it>` and `width <the
# longest line's characters>` (of the text with no marks), a blank line between two; nothing for a file with no <pre>,
# or when the text, marks and `## Styles` section included, is over MOCKUPFRAMESMAX characters. In a frame, an element
# with a class is written `{<class>}<its text>{/}` (nested ones nest; one with no class adds no mark) and a `{` or `}`
# of the text is doubled. When a frame has a mark, the text opens with `## Styles`: a line `<class>: <declarations>`
# for each class the frames use, in order of first use, of the rules of the file's <style> elements whose selector
# ends with `.<class>` (comments out, a rule in @media read as one at the top), in file order, only color, background,
# font-weight, font-style and text-decoration, joined with `; `; each `var(--name)` followed by ` (<value>)` that the
# last `:root` rule sets for it; `<class>: no rule` when no rule has one. The same text as frames() of
# .claude/scripts/mockup-diff.mjs --frames. jq, not node: the engine does not run node.
mockupframes() { # <html file>
  # shellcheck disable=SC2016 # a jq program
  # --rawfile, not -R: jq's -R splits a character of several bytes at its read buffer into U+FFFD replacement characters.
  jq -nrj --argjson max "$MOCKUPFRAMESMAX" --rawfile html "$1" '
    def hex: ascii_downcase | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));
    def chr: if . > 0 and . < 1114112 and (. < 55296 or . > 57343) then [.] | implode else [65533] | implode end;
    def ent: gsub("&(?<e>#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);"; .e as $e
      | if $e | test("^#[xX]") then $e[2:] | hex | chr elif $e[0:1] == "#" then $e[1:] | tonumber | chr
        else {lt: "<", gt: ">", amp: "&", quot: "\"", apos: ([39] | implode), nbsp: ([160] | implode)}[$e] // "&\($e);" end);
    def txt: gsub("<[^>]*>"; "") | ent;
    def flat: gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");
    def void: IN("area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr");
    # The marked text of a frame and its class tokens in order: a stack holds, for each open element, whether it has a mark.
    def marks: reduce (match("<[^>]*>|[^<]+|<"; "g").string) as $t ({s: "", st: [], c: []};
      if $t | test("^</") then (if .st == [] then . else (if .st[-1] then .s += "{/}" else . end) | .st |= .[:-1] end)
      elif $t | test("^<[a-zA-Z]") then
        ([$t | match("\\sclass\\s*=\\s*(?:\"([^\"]*)\"|\u0027([^\u0027]*)\u0027|([^\\s>\"\u0027]+))"; "i") | .captures[] | .string // empty][0] // "" | ent | flat) as $k
        | ($t | test("/>$") or ($t | capture("^<(?<n>[^\\s/>]+)").n | ascii_downcase | void)) as $v
        | (if $k == "" then . else .s += "{\($k)}" | .c += ($k | split(" ")) end)
        | if $v then (if $k == "" then . else .s += "{/}" end) else .st += [$k != ""] end
      elif $t == "<" or ($t | startswith("<") | not) then .s += ($t | ent | gsub("(?<b>[{}])"; .b + .b))
      else . end);
    def rules: [match("<style(?:\\s[^>]*)?>([\\s\\S]*?)</style\\s*>"; "gi") | .captures[0].string // ""] | join("\n")
      | gsub("/\\*[\\s\\S]*?\\*/"; "") | [match("([^{}]*)\\{([^{}]*)\\}"; "g")
      | {s: (.captures[0].string // "" | split(",") | map(flat)),
         d: [.captures[1].string // "" | split(";")[] | capture("^(?<p>[^:]*):(?<v>[\\s\\S]*)$") | [(.p | flat), (.v | flat)]]}];
    def styles($cls): rules as $r
      | (reduce ($r[] | select(any(.s[]; . == ":root")) | .d[] | select(.[0] | startswith("--"))) as [$k, $v] ({}; .[$k] = $v)) as $root
      | ["## Styles"] + [$cls[] as $c | [$r[] | select(any(.s[]; endswith(".\($c)"))) | .d[]
          | select(.[0] | ascii_downcase | IN("color", "background", "font-weight", "font-style", "text-decoration"))
          | "\(.[0]): \(.[1] | gsub("(?<x>var\\(\\s*(?<n>--[\\w-]+)[^)]*\\))"; .x + (if $root[.n] then " (\($root[.n]))" else "" end)))"]
        | "\($c): \(if . == [] then "no rule" else join("; ") end)"] | join("\n") + "\n";
    # Each heading and <pre> with the text up to its own end tag. One lazy search for both passes the limit of the regex
    # engine on a large file with a tag that no end tag closes (a <pre> in a style comment), so the tags are paired
    # here. Start tags use lookahead so a <style inside a CSS comment cannot consume </style>; <script> is skipped
    # like <style> so a quoted <style> inside it cannot open one; comments and quoted tag attributes (including on
    # <style> and <script> opening tags) do not open or close either.
    def blocks: . as $h
      | (reduce (match("<!--|-->|<(?:style|script)(?=[\\s/>])|</(?:style|script)\\s*>|<(?=[a-zA-Z/!?])|>|\"|\u0027"; "gi") | {t: (.string | ascii_downcase), a: .offset, b: (.offset + .length)}) as $x
          ({s: null, stag: null, sa: 0, c: false, tag: false, q: null, r: []};
          if .s != null then (.s as $s | if ($x.t | startswith("</" + $s)) then .r += [{a: .sa, b: $x.b}] | .s = null else . end)
          elif .c then (if $x.t == "-->" then .c = false else . end)
          elif .q != null then (if $x.t == .q then .q = null else . end)
          elif .tag then (if $x.t == "\"" or $x.t == "\u0027" then .q = $x.t elif $x.t == ">" then .tag = false | (if .stag != null then .s = .stag | .stag = null else . end) else . end)
          elif $x.t == "<!--" then .c = true
          elif ($x.t == "<style" or $x.t == "<script") then . += {stag: $x.t[1:], sa: $x.a, tag: true}
          elif $x.t == "<" then .tag = true
          else . end)
        | if .s != null or .stag != null then .r + [{a: .sa, b: ($h | length)}] else .r end) as $st
      | [match("</(h[1-6]|pre)\\s*>"; "gi") | {n: (.captures[0].string | ascii_downcase), a: .offset, b: (.offset + .length)}] as $ends
      | foreach (match("<(h[1-6]|pre)(?:\\s[^>]*)?>"; "gi") | {n: .captures[0].string, a: .offset, b: (.offset + .length)}) as $o ({p: 0};
          .e = null
          | if $o.a < .p or any($st[]; $o.a >= .a and $o.a < .b) then . else
              .e = first(($ends[] | select(.a >= $o.b and .n == ($o.n | ascii_downcase))), null)
              | if .e then .p = .e.b else . end end;
          select(.e) | [$o.n, $h[$o.b:.e.a]]);
    $html
    | reduce blocks as [$t, $in]
      ({h: "", f: [], c: []}; if ($t | ascii_downcase) == "pre" then
         ($in | gsub("\r"; "") | txt | sub("^\n"; "") | sub("\n+$"; "")) as $x
         | ($in | gsub("\r"; "") | marks) as $m
         | .c += $m.c
         | .f += ["## \(.h)\nwidth \($x | split("\n") | map(length) | max // 0)\n\($m.s | sub("^\n"; "") | sub("\n+(?<m>(\\{/\\})*)$"; .m))\n"]
       else .h = ($in | txt | flat) end)
    | (reduce .c[] as $k ([]; if index([$k]) then . else . + [$k] end)) as $cls
    | (if $cls == [] then .f else [$html | styles($cls)] + .f end)
    | join("\n") | if length > $max then "" else . end'
}
# Build and fix prompts use the project's command when set. Only the standalone fallback needs an HTML page.
MOCKUPSHOTS='If your change touches an HTML page, run conveyor.sh shots <mockup> <page> once it is done, read the pictures, and name each difference in spacing, color and wrapping in your reply under "Look:". Fix each one that the issue does not explain. For the Board'"'"'s page (a page that loads app.js) with no data.js beside it, run conveyor.sh shots <mockup> <page> --data <snapshot.json>: shots refuses that page without it. The snapshot is a JSON file of the Board'"'"'s data with a panels object; the output of conveyor.sh snapshot has none. For a change with no page (a terminal view, an engine change), skip it. The page'"'"'s pictures are taken with the Needs you list closed; add `?dock=open` to the page to picture the list. Default captures are '"$DWSHOTWIDTHS"'; do not require uncaptured viewport widths unless the issue explicitly defines a custom check command.'
mockupshots() { # <worktree>
  [ -f "$1.mockup.html" ] || return 0
  mkdir -p "$1.shots.d" && touch "$1.shots.d/start" || return 1
  if shotsetting mockup && [ -n "$SHOTCMD" ]; then
    printf 'Run `%s` from the worktree. Compare the screenshots in %s with %s.mockup.html. Report each difference under "Look:". Fix each one the issue does not explain. Do not stage screenshots.\n' "$SHOTCMD" "$SHOTDIR" "$1"
    return
  fi
  printf '%s\n' "$MOCKUPSHOTS"
}

# Both the engine's git wrapper and timed cardgit stage the builder's and reviewer's worktree.
mockupexcludes() { # <worktree> <pathspec array>
  local -n specs=$2
  local SHOTDIR SHOTCMD root dir f
  shotsetting mockup && [ -n "$SHOTCMD" ] || return 0
  root=$(cd "$1" && pwd -P) && dir=$(cd "$1/$SHOTDIR" 2>/dev/null && pwd -P) && [[ $dir == "$root"/* ]] || return 0
  while IFS= read -r -d '' f; do
    specs+=(":(exclude,literal)${f#"$root"/}")
  done < <(shotfind "$dir")
}

mockupreviewshots() { # <worktree>
  [ -f "$1.mockup.html" ] || return 0
  local root dir f n=0 dirs=() start=$1.shots.d/start
  printf '# Visual mockup check\nCompare the rendered screenshots with %s.mockup.html. Flag layout or formatting regressions (raw JSON dumps, missing cards or sections, broken controls) as [P1] or [P2]. At each available width, check for clipped or overlapping content, hidden actions and text that is hard to read. Flag wasted space only when it hides useful content or actions. Name the affected view, width and consequence. Respect intentional differences the issue explains.\n' "$1"
  if shotsetting mockup; then
    if [ -n "$SHOTCMD" ] && ! { mkdir -p "$1.shots.d" && touch "$1.shots.d/capture" && runshotcmd "$1"; }; then
      echo 'The screenshot command failed. Report that you could not verify the current rendering.'
    elif root=$(cd "$1" && pwd -P) && dir=$(cd "$1/$SHOTDIR" 2>/dev/null && pwd -P) && [[ $dir == "$root"/* ]]; then
      dirs+=("$dir")
      [ -z "$SHOTCMD" ] || start=$1.shots.d/capture
    fi
  fi
  [ ! -d "$1.shots.d/shots" ] || dirs+=("$1.shots.d/shots")
  for dir in "${dirs[@]}"; do
    [ "$dir" != "$1.shots.d/shots" ] || start=$1.shots.d/start
    while IFS= read -r -d '' f; do
      [[ -f $start && $f -nt $start ]] || continue
      case ${f,,} in *.png|*.jpg|*.webp) ;; *) continue ;; esac
      printf '%s\n' "$f"
      # Three mockup views and three pages at the three default widths produce 18 images; cap at 24.
      (( ++n < 24 )) || return 0
    done < <(shotfind "$dir")
  done
  [ "$n" -gt 0 ] || echo 'No screenshots are available. Say that you could not check the rendering.'
}
# Whether two mockup copies (each a file that may not be there) are the same: both none, or the same bytes.
mockupsame() { # <copy> <copy>
  if [ -e "$1" ]; then [ -f "$2" ] && cmp -s "$1" "$2"; else [ ! -e "$2" ]; fi
}
