# SPDX-License-Identifier: Apache-2.0
# Area-grouped batch card planning and filing for code audits (sourced by lib/codeaudit.sh).

# Build area-grouped, size- and body-limit-bounded batch chunks for ca_filebatch(). Reads rules.batchsize from
# control record <c> (default 10), maps each finding's paths (else card body) through labels.areaPaths
# (areamap()/AREAJQ), groups by area in wave/card order, and chunks by batchsize and CA_BATCH_BODY_MAX (default 60000).
ca_batchplan() { # <id> <rec json> <plan json> <control json>
  local id=$1 bsize bmax m sides=${CA_SIDES:-} side_labels=${CA_SIDE_LABELS:-'{}'}
  [ -n "$sides" ] && jq -e 'type == "array" and length >= 1 and all(.[]; type == "string" and . != "")' <<<"$sides" > /dev/null 2>&1 \
    || { echo "conveyor: invalid CA_SIDES for $CA_LABEL audit" >&2; return 1; }
  jq -e 'type == "object"' <<<"$side_labels" > /dev/null 2>&1 \
    || { echo "conveyor: invalid CA_SIDE_LABELS for $CA_LABEL audit" >&2; return 1; }
  bsize=$(jq -r '(.rules.batchsize | numbers | floor | select(. >= 1)) // 10' <<<"$4" 2>/dev/null) || bsize=''
  [[ $bsize =~ ^[1-9][0-9]*$ ]] || bsize=10
  bmax=${CA_BATCH_BODY_MAX:-$CA_BATCHBODYMAX}
  [[ $bmax =~ ^[1-9][0-9]*$ ]] || bmax=$CA_BATCHBODYMAX
  m=$(areamap) || return 1
  jq -cn --arg id "$id" --arg c "${CARDS:-}" --argjson m "$m" --argjson bsize "$bsize" --argjson bmax "$bmax" --arg topic "$CA_TOPIC" --argjson priority "$CA_PRIORITY" \
    --argjson sides "$sides" --argjson sideLabels "$side_labels" \
    --slurpfile rec <(printf '%s' "$2") --slurpfile plan <(printf '%s' "$3") "$AREAJQ$DWSECT"'
    def priolvl: ($priority[.ranked // .condition // .finding.condition // ""] // 3);
    def spanobj($f; $k): if $k != "" and ($f | type) == "object" then $f[$k] else null end;
    def sidelabel($k): (($sideLabels[$k] | strings | select(. != "")) // (($k[:1] | ascii_upcase) + $k[1:]));
    def txtfield($v; $label): if ($v | type) == "string" and $v != "" then "- \($label): \($v)" else empty end;
    def fmtloc:
      if type == "object" and (.path | type) == "string" and .path != "" then
        "`" + .path
        + (if (.startLine | type) == "number" then ":\(.startLine)" + (if (.endLine | type) == "number" and .endLine != .startLine then "-\(.endLine)" else "" end) else "" end)
        + "`" + (if (.symbol | type) == "string" and .symbol != "" then " (`\(.symbol)`)" else "" end)
      else null end;
    def details:
      [splits("\r?\n")]
      | reduce .[] as $ln ({fch: null, flen: 0, indw: false, out: []};
          if .fch == null then
            (if ($ln | test("^ {0,3}`{3,}[^`]*$")) then ($ln | capture("^ {0,3}(?<f>`{3,})").f)
             elif ($ln | test("^ {0,3}~{3,}")) then ($ln | capture("^ {0,3}(?<f>~{3,})").f)
             else null end) as $op
            | if $op != null then
                .fch = ($op[:1]) | .flen = ($op | length)
                | if .indw then . else .out += [$ln] end
              elif ($ln | dwhead) then .indw = true
              elif .indw and ($ln | test("^#{1,2}\\s")) then
                .indw = false | .out += [$ln | sub("^#{1,2}(?=\\s)"; "####")]
              elif .indw then .
              elif ($ln | test("^#{1,2}\\s")) then
                .out += [$ln | sub("^#{1,2}(?=\\s)"; "####")]
              else .out += [$ln] end
          else
            .fch as $fch | .flen as $flen
            | ($ln | test("^ {0,3}" + $fch + "{" + ($flen | tostring) + ",}\\s*$")) as $cl
            | (if $cl then .fch = null | .flen = 0 else . end)
            | if .indw then . else .out += [$ln] end
          end)
      | .out
      | until(length == 0 or (.[0] | test("\\S")); .[1:])
      | until(length == 0 or (.[-1] | test("\\S")); .[:-1])
      | join("\n");
    ($sides[0] // "") as $s0 | ($sides[1] // "") as $s1
    | ($rec[0].commit | strings // "") as $sha
    | ($rec[0].findings | arrays // [] | map(objects | select(.pairId | type == "string") | {key: .pairId, value: .}) | from_entries) as $fmap
    | def render($area; $items):
        "Consolidated \($topic) findings from audit `\($id)`"
        + (if $sha != "" then " at commit `\($sha)`" else "" end)
        + (if $area != "" then " (area: `\($area)`)" else "" end)
        + ". Fix each finding below in one change"
        + (if $items[0].finding.canonical then ", keeping canonical implementations as the single source of truth" else "" end)
        + ".\n\n## Findings\n\n"
        + ([$items | to_entries[] | (.key + 1) as $idx | .value as $it | $it.finding as $f
            | ($it.kind // $f.kind // null) as $kd | ($it.condition // $f.condition // null) as $cd
            | ($it.fix // $f.fix // null) as $fx
            | (if ($it.lintGuard // $f.lintGuard) == true then ", LINT-GUARD" else "" end) as $lg
            | ([$kd, $cd, (if $fx != null then $fx + $lg else null end)] | map(select(. != null and . != "")) | join(" / ")) as $cls
            | (spanobj($f; $s0) | fmtloc) as $can | (spanobj($f; $s1) | fmtloc) as $cpy
            | ($f.summary | strings // "") as $sum | ($it.body | details) as $det
            | (["### F\($idx): \($it.title)",
                "- Pair: `\($it.pairId)`",
                (if $cls != "" then "- Classification: \($cls)" else empty end),
                (if ($f.cwe | type) == "string" and $f.cwe != "" then "- CWE: \($f.cwe)" else empty end),
                (if $can != null then "- \(sidelabel($s0)): \($can)" else empty end),
                txtfield($f.trustBoundary; "Trust boundary"),
                txtfield($f.dataflow; "Dataflow"),
                txtfield($f.trigger; "Trigger"),
                txtfield($f.hiddenEffect; "Hidden effect"),
                txtfield($f.impact; "Impact"),
                txtfield($f.checked; "Checked"),
                txtfield($f.mismatch; "Mismatch"),
                txtfield($f.effect; "Effect"),
                txtfield($f.resource; "Resource"),
                txtfield($f.amplifier; "Amplifier"),
                txtfield($f.complexity; "Complexity"),
                txtfield($f.invariant; "Invariant"),
                (if $cpy != null then "- \(sidelabel($s1)): \($cpy)" else empty end),
                (if $sum != "" and $sum != $it.title then "- Summary: \($sum)" else empty end)]
               | join("\n"))
              + (if $det != "" then "\n\n" + $det else "" end)]
           | join("\n\n"))
        + "\n\n## Done when\n"
        + ([$items | to_entries[] | (.key + 1) as $idx | .value.body | dwbullets(.)[] | "- F\($idx): \(.)"] | join("\n"));
      def chunk($area):
        reduce .[] as $it ([];
          if length == 0 then [[$it]]
          elif (.[-1] | length) < $bsize and ((render($area; .[-1] + [$it]) | utf8bytelength) <= $bmax) then
            .[-1] += [$it]
          else . + [[$it]] end);
      [$plan[0].todo[] | ($fmap[.pairId] // {}) as $f
        | . + {finding: $f, area: ((((spanobj($f; $s0).path | strings // "") | areaof($m))
            // ((spanobj($f; $s1).path | strings // "") | areaof($m))
            // (.body | filingarea($m; $c)) // ""))}]
      | group_by(.area) | map(sort_by(.wave, .n)) | sort_by(.[0].wave, .[0].n)
      | [ .[] | .[0].area as $area | chunk($area)[] | (length) as $cnt
          | {area: $area, prio: ([.[] | priolvl] | min),
             title: ("\($topic) batch" + (if $area != "" then ": " + $area else "" end) + " (\($cnt) finding" + (if $cnt == 1 then "" else "s" end) + ")"),
             body: render($area; .), cardNums: [.[] | .n], pairIds: [.[] | .pairId], cards: [.[] | {n, pairId}]} ]'
}

# File 2+ selected $CA_LABEL audit cards as area-grouped, batchsize-bounded batch cards (called by spfile() under $id.filing
# lock, sharing spfile()'s nocard/held/queued/fm/why/prio/lbls locals). Records the single filed ref on every bundled
# card in .filed and via ca_mark() for every bundled pairId.
ca_filebatch() { # <id> <record file> <rec json> <plan json> <control json> <user lvl>
  local id=$1 f=$2 rec=$3 plan=$4 c=$5 user_lvl=$6 what="$CA_LABEL audit"
  local chunks list=() ch_json bi=0 area clvl title body nums cards_json ref='' pid qerr=0 r=0 pslockfd=''
  chunks=$(ca_batchplan "$id" "$rec" "$plan" "$c") \
    || { echo "conveyor: the batch cards of the $what $id could not be built; nothing filed" >&2; return 1; }
  mapfile -t list < <(jq -c '.[]' <<<"$chunks")
  for ch_json in "${list[@]}"; do
    bi=$((bi + 1))
    title=$(jq -r .title <<<"$ch_json") body=$(jq -r .body <<<"$ch_json")
    why=$(psprivate "$title" "$body")
    [ -z "$why" ] || { echo "conveyor: batch $bi of the $what $id $why; nothing filed" >&2; return 2; }
    if ! why=$(issueform "$body"); then
      echo "conveyor: batch $bi of the $what $id: ${why#Not run: }; nothing filed" >&2; return 2
    fi
  done
  jq -r '.before[]' <<<"$plan"
  bi=0
  for ch_json in "${list[@]}"; do
    bi=$((bi + 1))
    area=$(jq -r .area <<<"$ch_json") clvl=$(jq -r .prio <<<"$ch_json")
    title=$(jq -r .title <<<"$ch_json") body=$(jq -r .body <<<"$ch_json")
    nums=$(jq -r '.cardNums | map(tostring) | join(",")' <<<"$ch_json")
    cards_json=$(jq -c .cards <<<"$ch_json")
    ca_cardok "$cards_json" "$what $id" "batch $bi" batches || { r=1; break; }
    spfileopts "$c" "${user_lvl:-$clvl}" "$area"
    spfileone "$title" "$body" "$area" "batch $bi (cards $nums) of the $what $id" batches "Batch $bi (cards $nums)" || { r=1; break; }
    rec=$(jq -c --argjson ns "$(jq -c '.cardNums | map(tostring)' <<<"$ch_json")" --arg v "$ref" \
      'reduce $ns[] as $n (.; .filed[$n] = $v)' "$f") && taput "$f" "$rec" \
      || { echo "conveyor: batch $bi (cards $nums) of the $CA_LABEL audit $id is filed as $ref, but the record could not keep it: the batches after it were not filed, and a run again files it twice" >&2; r=1; break; }
    while IFS= read -r pid; do
      ca_mark "$id" "$pid" filed "$ref" \
        || { echo "conveyor: batch $bi (cards $nums) of the $CA_LABEL audit $id is filed as $ref, but finding $pid could not be set filed in $TESTACTS/$CA_STORE" >&2; r=1; }
    done < <(jq -r '.pairIds[]' <<<"$ch_json")
    [ "$r" = 0 ] || break
  done
  [ -z "$pslockfd" ] || exec {pslockfd}>&-
  return "$((r ? r : qerr))"
}
