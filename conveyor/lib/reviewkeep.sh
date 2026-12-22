# SPDX-License-Identifier: Apache-2.0
# Kept events, err and session files for failed reviews (reviewkeep(), keptnote(), kepterr(), nostartkept(), nostartsaid()).
# A failed review's events, err and session file (only a Codex review has one, and only when rollout() finds it: none
# for a run that ended before its thread.started event), copied to the card's kept folder ($ST/kept/<card>) as
# <card>.review.events, .err and .session (<card>.review-2.events and so on for a later review). Prints "; its events are
# kept in <name>" with the events file's name in that folder, or nothing when its events could not be kept (a reason
# that names the events file may point at the err file beside it: nostartsaid()). Fails when any of the three could not be
# copied: the caller then leaves the session file where Codex wrote it, as the only copy. A Codex review's (codex given)
# gets <name>.events.codex beside them too: its events can be empty, the API's refusal said on its err alone, and
# perf_streamread() (lib/perf.sh) reads such events as Codex's only with that file.
reviewkeep() { # <worktree> <session file, or ""> [codex]
  local c=${1##*/} d n=1 b rc=0
  d=$ST/kept/$c; b=$c.review; while [ -e "$d/$b.events" ]; do n=$((n + 1)); b=$c.review-$n; done
  mkdir -p "$d" 2>/dev/null && cp "$1.events" "$d/$b.events" 2>/dev/null \
    || { echo "conveyor: card $c: a failed review's events could not be kept in $d" >&2; return 1; }
  [ "${3:-}" != codex ] || : > "$d/$b.events.codex" 2>/dev/null || :
  # Bug: the err copy was in the events copy's chain, so an err that could not be copied (a full disk) dropped the note
  # of an events file already kept, and nostartsaid() said the words could not be kept. A part copy is removed: no err in
  # the kept folder tells nostartsaid() that the err was not kept.
  cp "$1.err" "$d/$b.err" 2>/dev/null || { rm -f "$d/$b.err"; echo "conveyor: card $c: a failed review's err could not be kept in $d" >&2; rc=1; }
  [ -z "$2" ] || cp "$2" "$d/$b.session" 2>/dev/null || { echo "conveyor: card $c: a failed review's session file could not be kept in $d" >&2; rc=1; }
  printf '; its events are kept in %s' "$b.events"; return $rc
}
# The note reviewkeep() printed (its last "; its events are kept in <name>") in a reason <text>, for a reason that replaces
# the review's own (a stall, or the API's refusal at each try): prints it, or nothing. Bug: it read the whole reason, so a CLI's words below its first line ending "; its events are kept in <a URL>" put that URL (and a credential in it) in a reason, which goes to a GitHub comment: the note is read from the first line alone, where reviewkeep() puts it, and only a name of reviewkeep()'s shape is kept.
keptnote() { # <reason text>
  local l=${1%%$'\n'*} n; [[ $l == *'; its events are kept in '* ]] || return 0; n=${l##*; its events are kept in }; n=${n%%[;[:space:]]*}
  [[ $n =~ ^[A-Za-z0-9._-]+\.review(-[0-9]+)?\.events$ ]] && printf '; its events are kept in %s' "$n"; return 0
}
# Succeeds when reviewkeep()'s <note> names kept events whose err the kept folder holds beside them; fails for no note
# (reviewleft() in lib/records.sh, nostartsaid(), apitries() in lib/session.sh).
kepterr() { # <reviewkeep()'s note, or "">
  local n=${1##*; its events are kept in }; [ -n "$1" ] && [ -e "$ST/kept/${n%.review*}/${n%.events}.err" ]
}
# nostart()'s reason (NOSTART_WHY) with reviewkeep()'s note at the end of its first line, the CLI's words below it, for a
# Claude or OpenCode review (a Codex review's reason holds none of its words: nostartsaid()). Bug: the reason was
# NOSTART_WHY alone, so it no longer named the kept events file.
nostartkept() { # <reviewkeep()'s note>
  printf '%s%s\n%s' "${NOSTART_WHY%%$'\n'*}" "$1" "${NOSTART_WHY#*$'\n'}"
}
# nostart()'s reason (NOSTART_WHY) with no word of the CLI's: its first line alone, naming the kept events or err file
# (reviewkeep()) where it pointed at "its words below": the CLI's words are in its events, or in its err when it wrote them
# to stderr alone. With no note (nothing was kept) it names the card's kept folder that could not hold them and, as the
# folder to make writable, the nearest one of it, kept or the state folder that is there, so staff have a step they can
# take: that step comes right after the cause, before the step that needs the words.
# With no err beside the kept events file (its copy failed), it says the words are in the kept events file or only in the err
# that could not be kept: Codex can write a settings error to stderr alone, so the events file may not hold them.
nostartsaid() { # <reviewkeep()'s note> <worktree>
  local w=${NOSTART_WHY%%$'\n'*} k=kept/${2##*/} where='its words in the kept events or err file' h
  if [ -n "$1" ]; then
    kepterr "$1" || where='its words, in the kept events file or only in its err that could not be kept,'
    printf '%s%s' "${w//its words below/$where}" "$1"
  elif [[ $w == *'its words below'* ]]; then
    # h: the cause and exit, up to the last "): " before the words (nostart()'s "<cause> (<exit>): <todo>"); the step
    # staff can take comes first, then the todo that needs the words. Bug: the todo came first.
    h=${w%%its words below*}; h=${h%): *}; [ "$h" != "${w%%its words below*}" ] || h=''
    [ -d "$ST/$k" ] || k=kept; [ -d "$ST/$k" ] || k=''
    if [ -n "$h" ]; then w=${w#"$h): "}
      printf '%s): its words could not be kept in kept/%s in the state folder: make %sthe state folder writable, so that the next try keeps them; then %s' \
        "$h" "${2##*/}" "${k:+$k in }" "${w//its words below/its words}"
    else printf '%s; its words could not be kept in kept/%s in the state folder: make %sthe state folder writable, so that the next try keeps them' \
      "${w//its words below/its words}" "${2##*/}" "${k:+$k in }"; fi
  else printf '%s' "$w"; fi
}
