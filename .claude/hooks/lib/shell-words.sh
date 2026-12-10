#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shell-text readers shared by bash-guardrails.sh, machine-service-guard.sh and mac-test-refusal.sh:
# split_search_segments, seg_words, seg_words_into, load_words and shq. Sourced, never run; nothing here expands or runs the text it
# reads.

# Split a command line into segments at `;`, `&`, `|` and newlines, one per
# line, each prefixed 1 when it reads a pipe, 2 when it is the `||` alternative
# of the segment before, 3 when it follows `&&` (it may never run), and 0 otherwise. Quotes count only
# for segment boundaries (`rg 'a|b' src` is one segment). `$2 = \0` ends each
# segment with NUL instead, for a reader that must keep a multi-line quote whole.
split_search_segments() {
  local TEXT=$1 SEG="" QUOTE="" CHAR NEXT PIPE=0 I END=${2:-\\n} OP="" ANSI=0 RUN # OP = the last char if it is an unescaped, unquoted < or >
  # Bytes, not characters: in a UTF-8 locale each ${TEXT:I:1} counts the characters of the whole text again. The
  # characters this reads are ASCII, and no byte of a UTF-8 character is, so the output is the same.
  local LC_ALL=C
  for ((I=0; I<${#TEXT}; I++)); do
    # The text up to the next character this reader acts on is taken in one step: inside a quote, the next backslash
    # or quote mark (only the quote mark in plain single quotes); outside, the next one of \ ' " $ | & ; < > or a line
    # end. A step a character made a 45 KB quoted argument take minutes, past the hook's time limit.
    RUN=${TEXT:I}
    if [ -z "$QUOTE" ]; then RUN=${RUN%%[\\\'\"\$\|\&\;\<\>$'\n']*}; [ -z "$RUN" ] || OP=""
    elif [ "$QUOTE" = "'" ] && [ "$ANSI" = 0 ]; then RUN=${RUN%%\'*}
    else RUN=${RUN%%[\\$QUOTE]*}; fi
    SEG+=$RUN; I=$((I+${#RUN})); [ "$I" -lt "${#TEXT}" ] || break
    CHAR=${TEXT:I:1}; NEXT=${TEXT:I+1:1}
    # A backslash escapes the next character everywhere except inside single
    # quotes, so `"[^ \"]*|b"` stays one quoted span and its `|` is pattern
    # text, not a pipe. Without this the escaped quote closed the span early.
    # In a `$'...'` quote (ANSI=1) a backslash escapes too: `$'\';'` is one span.
    if [ "$CHAR" = '\' ] && { [ "$QUOTE" != "'" ] || [ "$ANSI" = 1 ]; }; then SEG+=$CHAR$NEXT; I=$((I+1)); OP=""; continue; fi
    if [ -n "$QUOTE" ]; then SEG+=$CHAR; [ "$CHAR" = "$QUOTE" ] && QUOTE="" ANSI=0; continue; fi
    case "$CHAR" in
      "'"|'"') QUOTE=$CHAR; SEG+=$CHAR; OP="" ;;
      '$') SEG+=$CHAR; OP=""; [ "$NEXT" = "'" ] && { QUOTE="'" ANSI=1; SEG+=$NEXT; I=$((I+1)); } ;;
      '|') [ "$OP" = '>' ] && { SEG+=$CHAR; OP=""; continue; } # `>|` is the clobber redirect
           printf "%s%s$END" "$PIPE" "$SEG"; SEG=""; PIPE=1
           if [ "$NEXT" = '|' ]; then PIPE=2; I=$((I+1)); elif [ "$NEXT" = '&' ]; then I=$((I+1)); fi ;;
      '&'|';'|$'\n')
        # `2>&1`, `>&2` and `&>` are redirections, not a background `&`: cutting
        # there made `cmd 2>&1 | jq` read as a stray `1` piped into jq.
        if [ "$CHAR" = '&' ] && { [ -n "$OP" ] || [ "$NEXT" = '>' ]; }; then SEG+=$CHAR; OP=""; continue; fi
        printf "%s%s$END" "$PIPE" "$SEG"; SEG=""; PIPE=0
        [ "$CHAR$NEXT" = '&&' ] && { PIPE=3; I=$((I+1)); } ;;
      *) SEG+=$CHAR; OP=${CHAR//[!<>]/} ;;
    esac
  done
  printf "%s%s$END" "$PIPE" "$SEG"
}

# sw_ansi <text> <i>: the `$'...'` whose `$` is character <i> of <text>, read as bash reads it (seg_words(), and
# live_mask() in machine-service-guard.sh): SW_RAW, its text up to its closing quote, each escaped character kept with
# its backslash (`${SW_RAW@E}` decodes it and runs nothing), and SW_END, the index of that closing quote.
sw_ansi() {
  local t=$1 j c; SW_RAW=''
  for ((j = $2 + 2; j < ${#t}; j++)); do
    c=${t:j:1}
    if [ "$c" = '\' ]; then SW_RAW+=${t:j:2}; j=$((j + 1)); elif [ "$c" = "'" ]; then break; else SW_RAW+=$c; fi
  done
  SW_END=$j
}
# Split one segment into words the way the shell would, expanding nothing:
# quotes group and are removed, and a backslash escapes as it does in bash.
# Deleting every quote and splitting on spaces turned `rg 'foo bar' src` into
# a pattern plus a stray `bar` path. An unquoted `>` also ends a word unless an
# fd number, `&`, `<` or `>` leads it: `foo>src/x` is `foo` plus a redirect.
# An unquoted `$'...'` or `$"..."` loses its `$` as in bash, with the escapes of `$'...'` decoded.
# A backslash before a line end, outside single quotes, joins the lines as bash does, and an unquoted line end ends a
# word. seg_words_into puts the words in the array SEG_WORDS, in this shell: a reader of many lines starts no
# process for each. seg_words prints them, each ended with NUL, never a line end: a word can hold one (`$'a\nb'`, a
# quoted multi-line text), and a reader that cut at line ends read one word as several. Read its words with
# `mapfile -d '' -t`.
seg_words() {
  local SEG_WORDS
  seg_words_into "$1"
  [ ${#SEG_WORDS[@]} = 0 ] || printf '%s\0' "${SEG_WORDS[@]}"
}
seg_words_into() {
  SEG_WORDS=()
  local TEXT=$1 W="" QUOTE="" HAVE=0 CHAR NEXT I RUN SW_LC=${LC_ALL-}
  local LC_ALL=C # bytes, as in split_search_segments; a `$'...'` is decoded in the caller's locale (SW_LC)
  for ((I=0; I<${#TEXT}; I++)); do
    # Inside a quote, the text up to its next stop (the quote mark, and a backslash in double quotes) is one step, as
    # in split_search_segments.
    if [ -n "$QUOTE" ]; then
      RUN=${TEXT:I}; if [ "$QUOTE" = "'" ]; then RUN=${RUN%%\'*}; else RUN=${RUN%%[\\\"]*}; fi
      W+=$RUN; I=$((I+${#RUN})); [ "$I" -lt "${#TEXT}" ] || break
    fi
    CHAR=${TEXT:I:1}; NEXT=${TEXT:I+1:1}
    if [ "$CHAR" = '\' ] && [ "$QUOTE" != "'" ] && [ "$NEXT" = $'\n' ]; then I=$((I+1)); continue; fi
    if [ "$CHAR" = '\' ] && [ "$QUOTE" != "'" ]; then
      HAVE=1
      if [ "$QUOTE" = '"' ] && [[ $NEXT != [\"\\\$\`] ]]; then W+=$CHAR; else W+=$NEXT; I=$((I+1)); fi
      continue
    fi
    if [ -n "$QUOTE" ]; then
      if [ "$CHAR" = "$QUOTE" ]; then QUOTE=""; else W+=$CHAR; fi
      continue
    fi
    case "$CHAR" in
      "'"|'"') QUOTE=$CHAR; HAVE=1 ;;
      # `$'...'` gives its text with backslash escapes decoded (`${RAW@E}` decodes, and runs nothing), and `$"..."`
      # gives its text as `"..."` does: bash passes `$'restart'` and `$"restart"` as `restart`, never `$restart`.
      '$') HAVE=1
           if [ "$NEXT" = '"' ]; then continue; fi
           if [ "$NEXT" != "'" ]; then W+=$CHAR; continue; fi
           local SW_RAW SW_END; sw_ansi "$TEXT" "$I"
           I=$SW_END; LC_ALL=$SW_LC; W+=${SW_RAW@E}; LC_ALL=C ;;
      ' '|$'\t'|$'\n') [ "$HAVE" = 1 ] && SEG_WORDS+=("$W"); W=""; HAVE=0 ;;
      '>') [[ $HAVE = 1 && ! $W =~ ^([0-9]*|&)$ && $W != *[\<\>] ]] && { SEG_WORDS+=("$W"); W=""; }; W+=$CHAR; HAVE=1 ;;
      *) W+=$CHAR; HAVE=1 ;;
    esac
  done
  [ "$HAVE" = 0 ] || SEG_WORDS+=("$W")
}

# WORDS = the segment's words, minus a leading `(`/`{` and the shell keywords
# that open a compound command, so `do rg x` and `(curl ...` read as the tool.
load_words() {
  mapfile -d '' -t WORDS < <(seg_words "$1")
  while [ ${#WORDS[@]} -gt 0 ]; do
    WORDS[0]=${WORDS[0]#"${WORDS[0]%%[!({]*}"}
    case "${WORDS[0]}" in
      ''|do|then|else|elif|if|while|until|'!') WORDS=("${WORDS[@]:1}") ;;
      # Bash's `time` keyword takes `-p`, then `--`: neither is the command.
      time) WORDS=("${WORDS[@]:1}"); [ "${WORDS[0]-}" = -p ] && WORDS=("${WORDS[@]:1}")
            [ "${WORDS[0]-}" = -- ] && WORDS=("${WORDS[@]:1}") ;;
      *) break ;;
    esac
  done
}

shq() { printf "'%s'" "${1//\'/\'\\\'\'}"; }
