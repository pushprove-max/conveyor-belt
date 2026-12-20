#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Sourced by duplicate-agent-guard.sh, git-safety.sh and the
# heap-cap check in bash-guardrails.sh: strip_quoted <command>
# prints the command with its data removed, so a hook reads only what bash runs.
#
# Quoted spans, comments and heredoc bodies are data (a brief that names a
# script, a grep for one, an issue body). One pass over the whole text; the
# old pair of seds worked line by line, so a multi-line issue body in double
# quotes was never stripped and a script name in its prose read as a command.
# What is NOT data: a `$(...)` inside double quotes runs, so the text inside
# it is read as commands again (nesting-aware), and a comment or heredoc ends
# where bash ends it, so an apostrophe in either cannot swallow the command
# that follows on the next line. A backtick inside double quotes runs too: the
# mark itself is printed, so a caller can tell the string was not all data.
# The body of a heredoc whose end word is not quoted is read as the inside of
# double quotes (bash expands it so), and what that read keeps is printed on
# its own line after the end line: a `$(...)` in the body runs.
# `<<` inside `$((...))`, `((...))` or `$[...]` is a shift and opens no heredoc:
# read as one, it hid every line after it up to a line holding the number.
# Not told apart: a shift in an array subscript or a `${x:1<<2}` offset.
#
# strip_quoted <command> <mark> keeps each quoted span as the WORD it is, for a
# caller that reads a call's arguments by position (git-safety.sh): removing
# `"/repo"` from `git -C "/repo" clean -fdx` hands `clean` to -C as its value.
# Every non-empty span prints the mark, so the caller can still tell quoted
# data from typed text. A span that is one plain token follows its mark as
# written, because that is the argument bash passes; a span holding a space or
# an operator is prose and prints the mark alone, so it still cannot read as a
# command. An empty span prints nothing. Without a mark the output is what it
# always was.
# A span that touches a backtick pair from outside (`"deploy.sh`x`"`) is part of a word bash builds with the pair's
# output, never a word of its own, so it prints the mark alone (GLUE): a caller that cuts at the backtick read it as
# a command.
# strip_quoted <command> <mark> ends also prints, on stderr, each here-document
# operator whose end word is not one plain word, bare, in one pair of quotes or
# after one backslash (bash-guardrails.sh refuses those for every hook).
#
# strip_quoted <command> <mark> <ends> <names> prints, instead, the command as
# written less the body and end line of each here-document that is only data:
# its end word is quoted (bash expands nothing in it), it is outside every
# bracket and substitution, and the command it is given to starts with a name
# the Perl regex <names> matches. The caller checks what else on the line
# could run that text (a pipe to a shell, a script it writes and runs). A
# here-document with no end word line (the last line may end the text) is not
# one bash and this reader agree on, so then the command is printed whole.
_STRIP_PLAIN_W='[A-Za-z0-9_][A-Za-z0-9_.-]*'
_STRIP_PLAIN_END="^<<-?[[:blank:]]*('$_STRIP_PLAIN_W'|\"$_STRIP_PLAIN_W\"|\\\\?$_STRIP_PLAIN_W)([[:space:];|&<>()]|\$)"
# Single-pass byte-mode Perl scanner: keeps every mode O(N) via index() and \G without copying suffixes,
# including recursive unquoted heredoc bodies in-process.
_STRIP_QUOTED_PL='
use bytes;
binmode STDIN; binmode STDOUT; binmode STDERR;
my ($mark, $ends, $names, $body_flag) = @ARGV;
$_ = defined $_ ? $_ : "" for ($mark, $ends, $names, $body_flag);
local $/;
my $text = <STDIN>;
$text = "" unless defined $text;
my $plain_w = q{[A-Za-z0-9_][A-Za-z0-9_.-]*};
my $plain_end_re = qr/^<<-?[[:blank:]]*(\x27$plain_w\x27|"$plain_w"|\\?$plain_w)([[:space:];|&<>()]|\z)/;
my $names_re = $names ne "" ? qr/^[[:space:]]*($names)([[:space:]]|\z)/ : undef;
my %arith_prev = map { $_ => 1 } ("\$", "", " ", "\t", "\n", ";", "&", "|");
my %comment_prev = map { $_ => 1 } ("", " ", "\t", "\n", ";", "&", "|", "(");

sub arith_end {
  my ($t, $k) = @_;
  my $n = 0;
  pos($t) = $k;
  while ($t =~ /\G[^()]*([()])/gc) {
    if ($1 eq "(") { $n++ }
    else {
      $n--;
      if ($n <= 0) {
        my $p = pos($t) - 1;
        return ($p > 0 && substr($t, $p - 1, 1) eq ")") ? $p : undef;
      }
    }
  }
  return undef;
}

sub seg_tail {
  my ($s) = @_;
  my $p = -1;
  for my $d (";", "&", "|", "(", ")", "\n") {
    my $r = rindex($s, $d);
    $p = $r if $r > $p;
  }
  return substr($s, $p + 1);
}

sub strip_run {
  my ($t, $mark, $ends, $names, $body) = @_;
  my $len = length($t);
  my ($span, $out, $mode, $prev, $depth, $tag, $dash, $line, $aend) = ("", "", ($body ? "dq" : "code"), "", 0, "", 0, "", 0);
  my ($raw, $keep, $tq, $hb, $bq, $glue) = ("", 0, 0, "", 0, 0);
  my (@stack, @bstack, @qt, @qd, @qq);
  my $keep_span = sub {
    if ($ends eq "commands" && ($bq || @stack)) {
      $out .= $bq ? $span : "\x27$span\x27";
    } elsif ($mark ne "" && $span ne "") {
      $out .= $mark;
      $out .= $span if !$glue && $span !~ /[[:space:];&|()<>]/;
    }
    $span = ""; $glue = 0;
  };
  my $body_runs = sub {
    if (!$tq && (index($hb, "\$(") >= 0 || index($hb, "`") >= 0)) {
      my $r = strip_run($hb, $mark, $ends, "", 1);
      $r =~ s/\n+\z//;
      $out .= "$r\n";
    }
    $hb = "";
  };
  my $heredoc_open = sub {
    my ($i) = @_;
    my $j = $i + 2;
    if ($ends ne "" && substr($t, $i, 80) !~ $plain_end_re) {
      my $msg = substr($t, $i, 26);
      my $nl = index($msg, "\n");
      $msg = substr($msg, 0, $nl) if $nl >= 0;
      print STDERR "$msg\n";
    }
    my ($ht, $hd, $hq) = ("", 0, 0);
    if ($j < $len && substr($t, $j, 1) eq "-") { $j++; $hd = 1 }
    while ($j < $len && (substr($t, $j, 1) eq " " || substr($t, $j, 1) eq "\t")) { $j++ }
    while ($j < $len) {
      my $c = substr($t, $j, 1);
      last if $c eq " " || $c eq "\t" || $c eq "\n" || $c eq ";" || $c eq "&" || $c eq "|" || $c eq "(" || $c eq ")" || $c eq "<" || $c eq ">";
      if ($c eq "\x27" || $c eq "\"" || $c eq "\\") { $hq = 1 } else { $ht .= $c }
      $j++;
    }
    if ($ht eq "") { }
    elsif ($tag eq "") { $tag = $ht; $dash = $hd; $tq = $hq; $hb = "" }
    else { push @qt, $ht; push @qd, $hd; push @qq, $hq }
    if (!($ht ne "" && $hq && $depth == 0 && !@stack && defined $names_re && seg_tail($out) =~ $names_re)) {
      $keep = 1;
    }
    $out .= "<<";
    return $i + 1;
  };
  for (my $i = 0; $i < $len; $i++) {
    my $s = $i;
    my $was = $mode;
    if ($mode eq "sq") {
      my $p = index($t, "\x27", $i);
      my $run = $p >= 0 ? substr($t, $i, $p - $i) : substr($t, $i);
      $span .= $run; $i += length($run);
    } elsif ($mode eq "dq") {
      pos($t) = $i;
      if ($t =~ /\G([^\\"\$`]+)/gc) { $span .= $1; $i += length($1) }
    } elsif ($mode eq "heredoc") {
      my $p = index($t, "\n", $i);
      my $run = $p >= 0 ? substr($t, $i, $p - $i) : substr($t, $i);
      $line .= $run; $i += length($run);
    } elsif ($mode eq "comment") {
      my $p = index($t, "\n", $i);
      $i = $p >= 0 ? $p : $len;
    } elsif ($mode eq "code") {
      pos($t) = $i;
      if ($t =~ /\G([^\\\x27"#<\n()$\[]+)/gc) {
        my $run = $1;
        $out .= $run;
        $prev = substr($run, -1);
        $i += length($run);
        $raw .= $run if $names ne "";
        if ($i >= $len) { last }
        $s = $i;
      }
    }
    my $ch = $i < $len ? substr($t, $i, 1) : "";
    my $next = ($i + 1) < $len ? substr($t, $i + 1, 1) : "";
    if ($mode eq "sq") {
      if ($ch eq "\x27") { $mode = "code"; $keep_span->() } else { $span .= $ch }
    } elsif ($mode eq "dq") {
      if ($ch eq "\\") { $span .= $next; $i++ }
      elsif ($ch eq "\"" && (!$body || @stack)) { $mode = "code"; $keep_span->() }
      elsif ($ch eq "\$" && $next eq "(") {
        if (($i + 2) < $len && substr($t, $i + 2, 1) eq "(" && $i >= $aend) {
          my $e = arith_end($t, $i + 1);
          $aend = $e if defined $e;
        }
        $keep_span->(); push @stack, $depth; push @bstack, $bq; $depth = 0; $mode = "code"; $out .= "\$("; $i++;
      } elsif ($ch eq "`" && $bq) { $keep_span->(); $bq = 0; $glue = 1; $out .= $ch }
      elsif ($ch eq "`") { $glue = 1; $keep_span->(); $bq = 1; $out .= $ch }
      else { $span .= $ch }
    } elsif ($mode eq "comment") {
      if ($ch eq "\n") {
        $mode = "code"; $out .= $ch;
        if ($tag ne "") { $mode = "heredoc"; $line = "" }
      }
    } elsif ($mode eq "heredoc") {
      if ($ch eq "\n") {
        my $hit = ($line eq $tag);
        if (!$hit && $dash) { (my $st = $line) =~ s/^\t+//; $hit = ($st eq $tag) }
        if ($hit) {
          $body_runs->();
          if (@qt) { $tag = shift @qt; $dash = shift @qd; $tq = shift @qq }
          else { $mode = "code"; $tag = ""; $out .= $ch }
        } elsif (!$tq) { $hb .= "$line\n" }
        $line = "";
      } else { $line .= $ch }
    } elsif ($mode eq "code") {
      if ($i >= $aend && $ch eq "(" && $next eq "(" && $arith_prev{$prev}) {
        my $e = arith_end($t, $i);
        $aend = $e if defined $e;
      } elsif ($i >= $aend && $prev eq "\$" && $ch eq "[") {
        my $c = index($t, "]", $i);
        $aend = $c >= 0 ? $c : $len;
      }
      if ($ch eq "\\") { $i++ }
      elsif ($ch eq "\x27") { $mode = "sq" }
      elsif ($ch eq "\"") { $mode = "dq"; $bq = 0 }
      elsif ($ch eq "#") { if ($comment_prev{$prev}) { $mode = "comment" } else { $out .= $ch } }
      elsif ($ch eq "<") {
        if ($next eq "<" && ($i + 2) < $len && substr($t, $i + 2, 1) eq "<") { $out .= "<<<"; $i += 2 }
        elsif ($next eq "<" && $i < $aend) { $out .= "<<"; $i++ }
        elsif ($next eq "<") { $i = $heredoc_open->($i) }
        else { $out .= $ch }
      } elsif ($ch eq "\n") {
        $out .= $ch;
        if ($tag ne "") { $mode = "heredoc"; $line = "" }
      } elsif ($ch eq "(") { $depth++; $out .= $ch }
      elsif ($ch eq ")") {
        if ($depth > 0) { $depth--; $out .= $ch }
        elsif ($ends eq "commands" && index($out, "\$(case ") >= 0 && substr($out, -4) ne "esac") { $out .= $ch }
        elsif (@stack) { $depth = pop @stack; $bq = pop @bstack; $out .= $ch; $mode = "dq" }
        else { $out .= $ch }
      } else { $out .= $ch }
    }
    $prev = $ch;
    if ($names ne "") {
      if ($was ne "heredoc" || $keep) { $raw .= substr($t, $s, $i - $s + 1) }
      elsif ($mode eq "code") { $raw .= "\n" }
    }
    $keep = 0 if $was eq "heredoc" && $mode eq "code";
  }
  if ($mode eq "heredoc") { $hb .= $line; $body_runs->() }
  if ($names eq "") { return $out }
  if ($mode eq "heredoc") {
    my $closed = 0;
    if (!@qt) {
      if ($line eq $tag) { $closed = 1 }
      elsif ($dash) { (my $st = $line) =~ s/^\t+//; $closed = 1 if $st eq $tag }
    }
    return $t unless $closed;
  }
  return $raw;
}

print strip_run($text, $mark, $ends, $names, $body_flag ne "");
'
strip_quoted() {
  printf '%s' "$1" | perl -e "$_STRIP_QUOTED_PL" -- "${2-}" "${3-}" "${4-}" "${_STRIP_BODY-}"
}
