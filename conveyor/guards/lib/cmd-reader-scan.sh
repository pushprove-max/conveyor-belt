#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Scanning helpers for conveyor/guards/lib/cmd-reader.sh (sourced, never run directly):
# ANSI-C escape decoding, matching parens/backticks, backtick unescaping, and heredoc body scanning.

_CMD_READER_SCAN_PL='
sub decode_ansi {
  my ($s) = @_;
  $s =~ s{\\(?:
    (a) | (b) | ([eE]) | (f) | (n) | (r) | (t) | (v) | (\\) | (\x27) | (") | (\?)
    | ([0-7]{1,3})
    | x([0-9A-Fa-f]{1,2})
    | u([0-9A-Fa-f]{1,4})
    | U([0-9A-Fa-f]{1,8})
    | c(.)
  )}{
    defined $1  ? "\a" :
    defined $2  ? "\b" :
    defined $3  ? "\e" :
    defined $4  ? "\f" :
    defined $5  ? "\n" :
    defined $6  ? "\r" :
    defined $7  ? "\t" :
    defined $8  ? "\x0b" :
    defined $9  ? "\\" :
    defined $10 ? "\x27" :
    defined $11 ? "\"" :
    defined $12 ? "?" :
    defined $13 ? chr(oct($13) & 0xff) :
    defined $14 ? chr(hex($14)) :
    defined $15 ? do { my $v = hex($15); $v < 128 ? chr($v) : do { my $u = ""; utf8::encode($u = chr($v)); $u } } :
    defined $16 ? do { my $v = hex($16); $v < 128 ? chr($v) : do { my $u = ""; utf8::encode($u = chr($v)); $u } } :
    chr(ord(uc($17)) ^ 0x40)
  }gxe;
  return $s;
}

sub find_matching_paren {
  my ($t, $start) = @_;
  my $len = length($t);
  my $depth = 1;
  my @cases;
  my $mode = "code";
  my $prev = "";
  my @hd;
  my $read_hd = sub {
    my ($pos) = @_;
    while (@hd) {
      my $h = shift @hd;
      while ($pos < $len) {
        my $nl = index($t, "\n", $pos);
        my $line = ($nl >= 0) ? substr($t, $pos, $nl - $pos) : substr($t, $pos);
        my $cmp = $line;
        $cmp =~ s/^\t+// if $h->{dash};
        $pos = ($nl >= 0) ? $nl + 1 : $len;
        last if $cmp eq $h->{tag};
      }
    }
    return $pos;
  };
  for (my $i = $start; $i < $len; $i++) {
    my $c = substr($t, $i, 1);
    my $n = ($i + 1 < $len) ? substr($t, $i + 1, 1) : "";
    if ($mode eq "sq") {
      $mode = "code" if $c eq "\x27";
    } elsif ($mode eq "asq") {
      if ($c eq "\\") { $i++; next }
      $mode = "code" if $c eq "\x27";
    } elsif ($mode eq "dq") {
      if ($c eq "\\") { $i++; next }
      elsif ($c eq "\"") { $mode = "code" }
      elsif ($c eq "\$" && $n eq "(") {
        my $e = find_matching_paren($t, $i + 2);
        return undef unless defined $e;
        $i = $e;
      } elsif ($c eq "`") {
        my $e = find_matching_bt($t, $i + 1, 1);
        return undef unless defined $e;
        $i = $e;
      }
    } elsif ($mode eq "comment") {
      if ($c eq "\n") {
        $mode = "code";
        $i = $read_hd->($i + 1) - 1 if @hd;
      }
    } else {
      if ($c eq "\\") { $i++; $prev = $n; next }
      elsif ($c eq "\x27") { $mode = "sq" }
      elsif ($c eq "\"") { $mode = "dq" }
      elsif ($c eq "\$" && $n eq "\x27") { $mode = "asq"; $i++ }
      elsif ($c eq "\$" && $n eq "(") { $depth++; $i++ }
      elsif ($c eq "#" && $comment_prev{$prev}) { $mode = "comment" }
      elsif ($c eq "`") {
        my $e = find_matching_bt($t, $i + 1, 0);
        return undef unless defined $e;
        $i = $e;
      } elsif ($c eq "<" && $n eq "<" && substr($t, $i + 2, 1) ne "<") {
        my $j = $i + 2;
        my $dash = 0;
        if ($j < $len && substr($t, $j, 1) eq "-") { $dash = 1; $j++ }
        while ($j < $len && (substr($t, $j, 1) eq " " || substr($t, $j, 1) eq "\t")) { $j++ }
        my $tag = "";
        while ($j < $len) {
          my $ch = substr($t, $j, 1);
          last if $ch =~ /^[ \t\n;|&()<>]$/;
          $tag .= $ch unless $ch eq "\x27" || $ch eq "\"" || $ch eq "\\";
          $j++;
        }
        push @hd, { tag => $tag, dash => $dash } if $tag ne "";
        $i = $j - 1;
      } elsif ($c eq "\n" && @hd) {
        $i = $read_hd->($i + 1) - 1;
      } elsif ($c eq "c" && substr($t, $i, 5) =~ /^case\s/
               && substr($t, $start, $i - $start) =~ /(?:^|[\n;|&(])[ \t]*(?:(?:$keyword|\{)[ \t]+)*\z/) {
        push @cases, $depth;
      } elsif (@cases && $c eq "e" && $prev =~ /[\s;]/ && substr($t, $i, 5) =~ /^esac\b/) {
        pop @cases;
      } elsif ($c eq "(") { $depth++ }
      elsif ($c eq ")") {
        # A case pattern can end in ) without an opening (.
        next if @cases && $cases[-1] == $depth;
        $depth--;
        return $i if $depth == 0;
      }
    }
    $prev = $c;
  }
  return undef;
}

sub find_matching_bt {
  my ($t, $start, $in_dq) = @_;
  my $len = length($t);
  for (my $i = $start; $i < $len; $i++) {
    my $c = substr($t, $i, 1);
    if ($c eq "\\") { $i++; next }
    return $i if $c eq "`";
  }
  return undef;
}

sub unescape_bt {
  my ($s, $in_dq) = @_;
  if ($in_dq) {
    $s =~ s/\\([\\\$`"])/$1/g;
  } else {
    $s =~ s/\\([\\\$`])/$1/g;
  }
  return $s;
}

sub scan_heredoc_body {
  my ($body, $depth, $line_no) = @_;
  my $len = length($body);
  my @subs;
  for (my $i = 0; $i < $len; $i++) {
    my $c = substr($body, $i, 1);
    my $n = ($i + 1 < $len) ? substr($body, $i + 1, 1) : "";
    if ($c eq "\\") {
      if ($n eq "\$" || $n eq "`" || $n eq "\\" || $n eq "\n") { $i++ }
      next;
    }
    if ($c eq "\$" && $n eq "(") {
      if (($i + 2) < $len && substr($body, $i + 2, 1) eq "(") {
        my $ae = arith_end($body, $i + 1);
        if (defined $ae) {
          push @subs, scan_heredoc_body(substr($body, $i + 3, $ae - $i - 4), $depth + 1, $line_no);
          $i = $ae;
          next;
        }
      }
      my $e = find_matching_paren($body, $i + 2);
      if (!defined $e) {
        emit("raw", "unclosed command substitution at line $line_no", substr($body, $i));
        last;
      }
      push @subs, substr($body, $i + 2, $e - $i - 2);
      $i = $e;
    } elsif ($c eq "`") {
      my $e = find_matching_bt($body, $i + 1, 1);
      if (!defined $e) {
        emit("raw", "unclosed backtick substitution at line $line_no", substr($body, $i));
        last;
      }
      push @subs, unescape_bt(substr($body, $i + 1, $e - $i - 1), 1);
      $i = $e;
    }
  }
  return @subs;
}
'
