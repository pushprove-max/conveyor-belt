#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared command reader for PreToolUse guards (sourced, never run).
#
# cmd_read <command> prints NUL-delimited records describing what bash executes:
#   <kind>\0<argc>\0<arg0>\0...\0
# where <kind> is:
#   cmd  - an executed program (arg0) and its decoded arguments (arg1..), with
#          redirections removed and shell keywords/compound headers stripped
#   code - opaque source handed to a non-shell interpreter (arg0 = interpreter
#          name, arg1 = code text)
#   raw  - input the reader could not fully parse (arg0 = reason with line
#          number, arg1 = raw text) so callers fail closed
#
# Quoted arguments and here-documents with quoted end words are data unless
# passed to a shell, eval, ssh, su, or interpreter (directly, via a pipeline,
# or via a file written and executed in the same command). Command
# substitutions $(...), backticks, process substitutions <(...) / >(...), and
# unquoted here-document substitutions are extracted and parsed as commands.
# Arithmetic << inside $((...)), ((...)) or $[...] is a shift, not a heredoc.
# cmd_read <command> paths <search flags JSON> prints NUL-separated taint:, var:, path:, subpath:, pattern: and code: records, including redirects.
# cmd_read <command> shells prints NUL-separated <cwd>\0<body>\0 pairs for heredoc and written-script bodies run by a shell.

. "${BASH_SOURCE[0]%/*}/strip-quoted.sh" || return 1
. "${BASH_SOURCE[0]%/*}/cmd-reader-analyze.sh" || return 1

# Process calls in a non-shell interpreter's code record.
cmd_invoke_re() {
  CMD_INVOKE_RE='(^|[^[:alnum:]_])(system|exec(File)?(Sync)?|spawn(Sync)?|Popen|run|call|check_call|check_output|popen|shell_exec)[[:blank:]]*[(]'
  case $1 in
    perl|ruby) CMD_INVOKE_RE+='|(^|[^[:alnum:]_])(system|exec|spawn|popen)[[:blank:]]+|`' ;;
    php) CMD_INVOKE_RE+='|`' ;;
  esac
}

_CMD_READER_PL='
use bytes;
binmode STDIN; binmode STDOUT;
local $/;
my $INPUT = <STDIN>;
$INPUT = "" unless defined $INPUT;

my $MAX_DEPTH = 16;
my %SHELLS = map { $_ => 1 } qw(bash sh dash zsh ksh ash csh tcsh fish);
my %INTERPS = map { $_ => 1 } qw(python python2 python3 node nodejs perl ruby php osascript);
my %KEYWORDS = map { $_ => 1 } qw(if then else elif fi do done while until !);
my $keyword = join "|", keys %KEYWORDS;

sub is_interp {
  return $INTERPS{$_[0]} || $_[0] =~ /^python[23]\.\d+$/;
}
my %DATA_PRODUCERS = map { $_ => 1 } qw(echo printf);

my $paths = ($ARGV[0] // "") eq "paths";
my $shells = ($ARGV[0] // "") eq "shells";
my $search_flags;
if ($paths) {
  require JSON::PP;
  $search_flags = JSON::PP::decode_json($ARGV[1]);
}
our @RECORDS;
our (@PATH_OUT, %VAR_TAINT, %VAR_SEEN, $TAINT_ALL, $in_nested);
$TAINT_ALL = 0;
$in_nested = 0;
sub taint_var {
  my ($name) = @_;
  if ($name eq "IFS") { $TAINT_ALL = 1 }
  else { $VAR_TAINT{$name} = 1 }
}
my %WRITTEN;
our $CWD = "";

our ($shell_depth, $spec_mode);
sub emit {
  my ($kind, @args) = @_;
  return if $spec_mode && $kind eq "raw" && $args[0] =~ /^(?:unclosed |trailing backslash )/;
  if ($paths && $kind eq "code") {
    # Keep the expression intact too. A quoted path can be only a suffix of a computed filename.
    push @PATH_OUT, "code:$args[1]";
    while ($args[1] =~ /(["\x27])((?:\\[^\n]|(?!\1)[^\\\n])*)\1/g) {
      # Keep raw strings too. Only undo quoting here: data escapes are not shell syntax.
      my ($quote, $raw) = ($1, $2);
      my $decoded = $raw;
      $decoded =~ s/\\(["\x27])/$1/g;
      # JavaScript and double-quoted Perl and Ruby strings consume these path escapes.
      $decoded =~ s{\\([./])}{$1}g
        if $args[0] =~ /^node(?:js)?$/ || ($quote eq "\"" && $args[0] =~ /^(?:perl|ruby)$/);
      for my $s ($raw, $decoded ne $raw ? ($decoded) : ()) {
        emit_paths("path", $s);
        next unless $s =~ /[\s<>;&|]/;
        # Probe interpreter strings as shell, but syntax errors here can be prose.
        local @RECORDS;
        # Analyze even incomplete heredocs before classifying probe diagnostics. Bash can run them at EOF.
        local $in_nested = 1;
        run_text($s, $shell_depth + 1, 1);
        my @errors = grep { $_->[0] eq "raw" } @RECORDS;
        for my $error (@errors) {
          die "$error->[1]\n" unless $error->[1] =~
            /^(?:unclosed |trailing backslash |non-plain heredoc delimiter )/;
        }
        emit_paths("path", split /[\s<>;&|]+/, $s) if @errors;
      }
    }
    return;
  }
  push @RECORDS, [$kind, @args];
}

sub emit_paths {
  my $kind = shift;
  my $ek = ($kind eq "path" && $in_nested) ? "subpath" : $kind;
  for my $word (@_) {
    next if $word eq "";
    push @PATH_OUT, "$ek:$word";
    my $p = $word;
    $p =~ s/^(?:--?[\w-]+|\w+)=//;
    $p =~ s{^\$(?:PWD|\{PWD\})/}{};
    push @PATH_OUT, "$ek:$p" if $p ne $word;
    push @PATH_OUT, "$ek:$CWD/$p" if $CWD ne "" && $p !~ m{^/};
  }
}

sub basename_of {
  my ($s) = @_;
  $s =~ s{.*/}{};
  return $s;
}

sub norm_path {
  my ($p) = @_;
  return "" if !defined $p || $p eq "";
  if ($CWD ne "" && $p !~ m{^/}) {
    $p = "$CWD/$p";
  }
  my $abs = ($p =~ m{^/}) ? "/" : "";
  my @out;
  for my $part (split m{/+}, $p) {
    next if $part eq "" || $part eq ".";
    if ($part eq ".." && @out && $out[-1] ne "..") {
      pop @out;
    } else {
      push @out, $part;
    }
  }
  return $abs . join("/", @out);
}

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

# Parse shell text into a list of pipeline hashes:
#   { cmds => [ { argv => [...], out_files => [...], heredocs => [...],
#                 herestrings => [...], subs => [...], arg_subs => [...] }, ... ] }
# Each sub hash holds { text => ..., outputs => [...] }.
sub parse_shell {
  my ($text, $depth, $line_off) = @_;
  if ($depth > $MAX_DEPTH) {
    emit("raw", "command nesting exceeded limit $MAX_DEPTH at line $line_off", $text);
    return ([], []);
  }
  my $len = length($text);
  my @pipelines;
  my @cur_pipe;
  my @groups;
  my $function_name = 0;
  my $cur_cmd;
  my $in_case_pat = 0;
  my $case_depth = 0;
  my $expect_in = 0;
  my $pipe_cond = 0;
  my $in_loop_cond = 0;
  my @pending_loops;

  my $new_cmd = sub {
    return { argv => [], in_files => [], out_files => [], heredocs => [], herestrings => [],
             subs => [], arg_subs => [], arg_assign => [], kw_lead => 1,
             skip_redir => 0, is_out_redir => 0, is_herestr => 0,
             is_for_hdr => 0, is_loop_var => 0 };
  };
  $cur_cmd = $new_cmd->();

  my $open_group = sub {
    my ($end) = @_;
    push @groups, [$end, scalar @pipelines, [@cur_pipe], $pipe_cond];
    @cur_pipe = ();
    $pipe_cond = 0;
  };
  my $finish_cmd = sub {
    if ($cur_cmd->{group} || @{$cur_cmd->{argv}} || @{$cur_cmd->{heredocs}} || @{$cur_cmd->{subs}} || @{$cur_cmd->{out_files}} || @{$cur_cmd->{herestrings}}) {
      push @cur_pipe, $cur_cmd;
    }
    $cur_cmd = $new_cmd->();
  };
  my $close_group = sub {
    my ($end) = @_;
    return unless @groups && $groups[-1][0] eq $end;
    my (undef, $start, $outer, $outer_cond) = @{pop @groups};
    my @body = splice @pipelines, $start;
    # An empty case arm can still have substitutions in the selector or pattern.
    $finish_cmd->();
    push @body, { cmds => [@cur_pipe], cond => ($pipe_cond || $in_loop_cond > 0 ? 1 : 0), bg => 0 } if @cur_pipe;
    $cur_cmd->{group} = \@body;
    @cur_pipe = @$outer;
    $pipe_cond = $outer_cond;
  };

  my $line_no = $line_off;
  my $word = "";
  my $have_word = 0;
  my $word_quoted = 0;
  my $word_arg_subs = [];
  my $word_assign = "";
  my $word_rhs_sq = 0;
  my $word_rhs_dq_prefix = 0;
  my $reset_word = sub {
    $word = ""; $have_word = 0; $word_quoted = 0; $word_arg_subs = [];
    $word_assign = ""; $word_rhs_sq = 0; $word_rhs_dq_prefix = 0;
  };

  my $flush_word = sub {
    return unless $have_word;
    my $w = $word;
    my $as = $word_arg_subs;
    my $quoted = $word_quoted;
    my $assign = $word_assign;
    my $rhs_sq = $word_rhs_sq || ($word_rhs_dq_prefix && $w =~ /=~/);
    $reset_word->();

    if ($cur_cmd->{skip_redir}) {
      if ($cur_cmd->{is_out_redir}) {
        push @{$cur_cmd->{out_files}}, $w if $w ne "";
      } elsif ($cur_cmd->{is_herestr}) {
        push @{$cur_cmd->{herestrings}}, $w;
      } else {
        push @{$cur_cmd->{in_files}}, $w;
      }
      $cur_cmd->{skip_redir} = 0;
      $cur_cmd->{is_out_redir} = 0;
      $cur_cmd->{is_herestr} = 0;
      return;
    }

    return if $in_case_pat && ($quoted || $w ne "esac");
    if ($function_name) {
      $function_name = 0;
      return;
    }
    my $args = $cur_cmd->{argv};
    if (!$quoted && $w eq "{" && @$args && $args->[0] eq "time" &&
        (@$args == 1 || (@$args == 2 && $args->[1] eq "-p"))) {
      $cur_cmd = $new_cmd->();
    }
    if ($cur_cmd->{kw_lead} && !$quoted) {
      if ($w eq "function") {
        $function_name = 1;
        return;
      }
      if ($w eq "{" || $w eq "do" || $w eq "if") {
        if ($w eq "do") {
          my $is_cond = @pending_loops ? pop @pending_loops : 0;
          $in_loop_cond-- if $is_cond && $in_loop_cond > 0;
        }
        $open_group->($w eq "{" ? "}" : $w eq "do" ? "done" : "fi");
        return;
      }
      if ($w eq "}" || $w eq "done" || $w eq "fi") {
        $close_group->($w);
        return;
      }
      if ($w eq "while" || $w eq "until") {
        push @pending_loops, 1;
        $in_loop_cond++;
        return;
      }
      if ($w eq "for" || $w eq "select") {
        push @pending_loops, 0;
        $cur_cmd->{is_for_hdr} = 1;
        $cur_cmd->{is_loop_var} = 1;
        $cur_cmd->{kw_lead} = 0;
        return;
      }
      if ($w eq "case") {
        $open_group->("esac");
        $case_depth++;
        $expect_in = 1;
        $cur_cmd->{is_for_hdr} = 1;
        $cur_cmd->{kw_lead} = 0;
        return;
      }
      if ($w eq "esac") {
        $close_group->("esac");
        $case_depth-- if $case_depth > 0;
        $in_case_pat = 0;
        return;
      }
      if ($KEYWORDS{$w}) {
        return;
      }
    }
    $cur_cmd->{kw_lead} = 0;

    if ($expect_in && !$quoted && $w eq "in") {
      $expect_in = 0;
      $in_case_pat = 1;
      $cur_cmd->{kw_lead} = 1; # esac can immediately follow in.
      return;
    }
    if ($cur_cmd->{is_for_hdr}) {
      if ($cur_cmd->{is_loop_var}) {
        taint_var($w) if $paths && !$quoted && $w =~ /^[A-Za-z_][A-Za-z0-9_]*\z/;
        $cur_cmd->{is_loop_var} = 0;
      }
      emit_paths("path", $w) if $paths;
      return;
    }

    taint_var($1) if $paths && $assign =~ /^taint:(.+)\z/;
    $cur_cmd->{line} //= $line_no;
    push @{$cur_cmd->{argv}}, $w;
    push @{$cur_cmd->{arg_subs}}, $as;
    my $aa_val = $assign eq "ok" ? ($rhs_sq ? "sq" : "ok")
               : ($assign =~ /^taint:/ && $w =~ /^[A-Za-z_][A-Za-z0-9_]*(?:\[.*?\])?\+?=/s) ? "taint"
               : "";
    push @{$cur_cmd->{arg_assign}}, $aa_val;
  };

  my $end_cmd = sub {
    my ($is_pipe, $bg, $sets_cond) = @_;
    $flush_word->();
    $finish_cmd->();
    if (!$is_pipe) {
      if (@cur_pipe) {
        push @pipelines, { cmds => [@cur_pipe], cond => ($pipe_cond || $in_loop_cond > 0 ? 1 : 0), bg => $bg || 0 };
        @cur_pipe = ();
        $pipe_cond = $sets_cond || 0;
      } elsif ($sets_cond) {
        $pipe_cond = 1;
      }
    }
  };

  my @hd_queue;
  my $aend = 0;
  my $prev = "";
  my $mode = "code";

  for (my $i = 0; $i < $len; $i++) {
    my $c = substr($text, $i, 1);
    my $n = ($i + 1 < $len) ? substr($text, $i + 1, 1) : "";

    if ($mode eq "comment") {
      if ($c eq "\n") {
        $mode = "code";
        $end_cmd->(0);
        $line_no++;
        $i = read_heredocs($text, $i + 1, \@hd_queue, \$line_no, $depth) - 1 if @hd_queue;
        $prev = "\n";
      }
      next;
    }

    if ($mode eq "sq") {
      my $p = index($text, "\x27", $i);
      if ($p < 0) {
        emit("raw", "unclosed single quote at line $line_no", substr($text, $i));
        $have_word = 1;
        $word .= substr($text, $i);
        last;
      }
      $word .= substr($text, $i, $p - $i);
      $i = $p;
      $mode = "code";
      $prev = "\x27";
      next;
    }

    if ($mode eq "dq") {
      if ($c eq "\\") {
        $word_rhs_sq = 1 if $word_assign eq "ok";
        if ($n eq "\n") { $line_no++; $i++; next }
        if ($n =~ /^[\\\$`"]$/) { $word .= $n; $i++ }
        elsif ($i + 1 < $len) { $word .= $c . $n; $i++ }
        else { emit("raw", "trailing backslash in double quote at line $line_no", substr($text, $i)) }
        next;
      }
      if ($c eq "~" && $word_assign eq "ok") { $word_rhs_sq = 1 }
      if ($c eq "\"") { $mode = "code"; $prev = "\""; next }
      if ($c eq "\n") { $word .= $c; $line_no++; next }
      if ($c eq "\$" && $n eq "(") {
        if (($i + 2) < $len && substr($text, $i + 2, 1) eq "(" && $i >= $aend) {
          my $ae = arith_end($text, $i + 1);
          if (defined $ae) {
            my $inner = substr($text, $i + 3, $ae - $i - 4);
            my $sub_obj = { text => $inner, is_arith => 1, outputs => [] };
            push @{$cur_cmd->{subs}}, $sub_obj;
            $word .= substr($text, $i, $ae - $i + 1);
            $i = $ae;
            next;
          }
        }
        my $e = find_matching_paren($text, $i + 2);
        if (!defined $e) {
          emit("raw", "unclosed command substitution at line $line_no", substr($text, $i));
          last;
        }
        my $inner = substr($text, $i + 2, $e - $i - 2);
        my $raw_sub = substr($text, $i, $e - $i + 1);
        my $sub_obj = { text => $inner, raw => $raw_sub, outputs => [], line => $line_no };
        push @{$cur_cmd->{subs}}, $sub_obj;
        push @$word_arg_subs, $sub_obj;
        $word .= $raw_sub;
        $line_no += ($inner =~ tr/\n//);
        $i = $e;
        next;
      }
      if ($c eq "`") {
        my $e = find_matching_bt($text, $i + 1, 1);
        if (!defined $e) {
          emit("raw", "unclosed backtick substitution at line $line_no", substr($text, $i));
          last;
        }
        my $inner = unescape_bt(substr($text, $i + 1, $e - $i - 1), 1);
        my $raw_sub = substr($text, $i, $e - $i + 1);
        my $sub_obj = { text => $inner, raw => $raw_sub, outputs => [], line => $line_no };
        push @{$cur_cmd->{subs}}, $sub_obj;
        push @$word_arg_subs, $sub_obj;
        $word .= $raw_sub;
        $line_no += ($inner =~ tr/\n//);
        $i = $e;
        next;
      }
      $word .= $c;
      next;
    }

    # code mode
    if ($i >= $aend && $c eq "(" && $n eq "(" && $arith_prev{$prev}) {
      my $ae = arith_end($text, $i);
      $aend = $ae if defined $ae;
    } elsif ($i >= $aend && $prev eq "\$" && $c eq "[") {
      my $cl = index($text, "]", $i);
      $aend = ($cl >= 0) ? $cl : $len;
    }

    if ($c eq "\\") {
      if ($n eq "\n") { $line_no++; $i++; next }
      $have_word = 1;
      if ($word_assign eq "") { $word_assign = "no" }
      elsif ($word_assign eq "ok") { $word_rhs_sq = 1 }
      if ($i + 1 < $len) { $word .= $n; $i++; $prev = $n }
      else { emit("raw", "trailing backslash at line $line_no", substr($text, $i)) }
      next;
    }
    if ($c eq "\x27") {
      if ($word_assign eq "") { $word_assign = "no" }
      elsif ($word_assign eq "ok") { $word_rhs_sq = 1 }
      $mode = "sq"; $have_word = 1; $word_quoted = 1; next;
    }
    if ($c eq "\"") {
      if ($word_assign eq "") { $word_assign = "no" }
      elsif ($word_assign eq "ok" && $word =~ /=(?:~[^\/:]*)?\z/) { $word_rhs_dq_prefix = 1 }
      $mode = "dq"; $have_word = 1; $word_quoted = 1; next;
    }
    if ($c eq "#" && $comment_prev{$prev}) { $mode = "comment"; next }

    if ($c eq "\$" && $n eq "\x27") {
      if ($word_assign eq "") { $word_assign = "no" }
      elsif ($word_assign eq "ok") { $word_rhs_sq = 1 }
      my $raw = "";
      my $j = $i + 2;
      my $closed = 0;
      for (; $j < $len; $j++) {
        my $ch = substr($text, $j, 1);
        if ($ch eq "\\") {
          $raw .= substr($text, $j, 2);
          $line_no++ if ($j + 1 < $len && substr($text, $j + 1, 1) eq "\n");
          $j++;
        } elsif ($ch eq "\x27") {
          $closed = 1;
          last;
        } else {
          $line_no++ if $ch eq "\n";
          $raw .= $ch;
        }
      }
      if (!$closed) {
        emit("raw", "unclosed ANSI-C quote at line $line_no", substr($text, $i));
        last;
      }
      $have_word = 1;
      $word_quoted = 1;
      $word .= decode_ansi($raw);
      $i = $j;
      $prev = "\x27";
      next;
    }

    if ($c eq "\$" && $n eq "\"") {
      if ($word_assign eq "") { $word_assign = "no" }
      elsif ($word_assign eq "ok" && $word =~ /=(?:~[^\/:]*)?\z/) { $word_rhs_dq_prefix = 1 }
      $have_word = 1;
      $word_quoted = 1;
      $mode = "dq";
      $i++;
      next;
    }

    if (($c eq "\$" || $c eq "<" || $c eq ">") && $n eq "(") {
      $word_assign = "no" if $word_assign eq "";
      if ($c eq "\$" && ($i + 2) < $len && substr($text, $i + 2, 1) eq "(" && $i >= $aend) {
        my $ae = arith_end($text, $i + 1);
        if (defined $ae) {
          my $inner = substr($text, $i + 3, $ae - $i - 4);
          my $sub_obj = { text => $inner, is_arith => 1, outputs => [], line => $line_no };
          push @{$cur_cmd->{subs}}, $sub_obj;
          $have_word = 1;
          $word .= substr($text, $i, $ae - $i + 1);
          $i = $ae;
          $prev = ")";
          next;
        }
      }
      my $e = find_matching_paren($text, $i + 2);
      if (!defined $e) {
        emit("raw", "unclosed command substitution at line $line_no", substr($text, $i));
        last;
      }
      my $inner = substr($text, $i + 2, $e - $i - 2);
      my $raw_sub = substr($text, $i, $e - $i + 1);
      my $sub_obj = { text => $inner, raw => $raw_sub, outputs => [], line => $line_no };
      push @{$cur_cmd->{subs}}, $sub_obj;
      if ($c ne ">") {
        $have_word = 1;
        push @$word_arg_subs, $sub_obj;
        $word .= $raw_sub;
      }
      $line_no += ($inner =~ tr/\n//);
      $i = $e;
      $prev = ")";
      next;
    }

    if ($c eq "`") {
      $word_assign = "no" if $word_assign eq "";
      my $e = find_matching_bt($text, $i + 1, 0);
      if (!defined $e) {
        emit("raw", "unclosed backtick substitution at line $line_no", substr($text, $i));
        last;
      }
      my $inner = unescape_bt(substr($text, $i + 1, $e - $i - 1), 0);
      my $raw_sub = substr($text, $i, $e - $i + 1);
      my $sub_obj = { text => $inner, raw => $raw_sub, outputs => [], line => $line_no };
      push @{$cur_cmd->{subs}}, $sub_obj;
      $have_word = 1;
      push @$word_arg_subs, $sub_obj;
      $word .= $raw_sub;
      $line_no += ($inner =~ tr/\n//);
      $i = $e;
      $prev = "`";
      next;
    }

    if ($c eq " " || $c eq "\t") {
      $flush_word->();
      $prev = $c;
      next;
    }

    if ($c eq "\n") {
      $end_cmd->(0);
      $line_no++;
      $i = read_heredocs($text, $i + 1, \@hd_queue, \$line_no, $depth) - 1 if @hd_queue;
      $prev = "\n";
      next;
    }

    if ($c eq ";" || $c eq "&" || $c eq "|") {
      if ($in_case_pat && $c eq "|") {
        # Pattern separator inside case branch: a|b)
        $reset_word->();
        $prev = $c;
        next;
      }
      if ($c eq "&" && $n eq ">") {
        $flush_word->();
        my $skip = ($i + 2 < $len && substr($text, $i + 2, 1) eq ">") ? 2 : 1;
        $cur_cmd->{skip_redir} = 1;
        $cur_cmd->{is_out_redir} = 1;
        $i += $skip;
        $prev = ">";
        next;
      }
      if ($c eq ";") {
        if ($case_depth > 0 && ($n eq ";" || $n eq "&")) {
          $end_cmd->(0);
          $i++ if $n eq ";";
          $i++ if $n eq "&";
          $in_case_pat = 1;
          $prev = $n;
          next;
        }
        $end_cmd->(0);
        $prev = ";";
        next;
      }
      if ($c eq "|") {
        if ($n eq "|") {
          $end_cmd->(0, 0, 1);
          $i++;
        } elsif ($n eq "&") {
          $end_cmd->(1);
          $i++;
        } else {
          $end_cmd->(1);
        }
        $prev = "|";
        next;
      }
      if ($c eq "&") {
        if ($n eq "&") {
          $end_cmd->(0, 0, 1);
          $i++;
        } else {
          $end_cmd->(0, 1, 0);
        }
        $prev = "&";
        next;
      }
    }

    if ($c eq "(") {
      if (!$in_case_pat) {
        $flush_word->();
        $end_cmd->(0) if @{$cur_cmd->{argv}};
        $open_group->(")");
      }
      $prev = "(";
      next;
    }
    if ($c eq ")") {
      if ($in_case_pat) {
        $reset_word->();
        $in_case_pat = 0;
        $cur_cmd->{is_for_hdr} = 0;
        $cur_cmd->{kw_lead} = 1;
      } else {
        $end_cmd->(0);
        $close_group->(")");
      }
      $prev = ")";
      next;
    }

    # A continued line can split the two characters of a heredoc opener.
    if ($c eq "<" && substr($text, $i + 1, 3) eq "\\\n<") {
      substr($text, $i + 1, 2) = "";
      $len -= 2;
      $line_no++;
      $n = "<";
    }
    if ($c eq "<" && $n eq "<") {
      if (($i + 2) < $len && substr($text, $i + 2, 1) eq "<") {
        # Here-string <<<
        $flush_word->() if $have_word && ($word_quoted || $word !~ /^[0-9]*$/);
        $reset_word->();
        $cur_cmd->{skip_redir} = 1;
        $cur_cmd->{is_herestr} = 1;
        $i += 2;
        $prev = "<";
        next;
      }
      if ($i < $aend) {
        $have_word = 1;
        $word .= "<<";
        $i++;
        $prev = "<";
        next;
      }
      # Heredoc opener
      $flush_word->() if $have_word && ($word_quoted || $word !~ /^[0-9]*$/);
      $reset_word->();
      if (substr($text, $i, 120) !~ $plain_end_re) {
        my $nl = index($text, "\n", $i);
        my $snip = substr($text, $i, ($nl >= 0 ? $nl - $i : 40));
        emit("raw", "non-plain heredoc delimiter at line $line_no", $snip);
      }
      my $j = $i + 2;
      my $dash = 0;
      if ($j < $len && substr($text, $j, 1) eq "-") { $dash = 1; $j++ }
      while ($j < $len && (substr($text, $j, 1) eq " " || substr($text, $j, 1) eq "\t")) { $j++ }
      my ($tag, $quoted) = ("", 0);
      while ($j < $len) {
        my $ch = substr($text, $j, 1);
        last if $ch =~ /^[ \t\n;|&()<>]$/;
        if ($ch eq "\x27" || $ch eq "\"" || $ch eq "\\") { $quoted = 1 }
        else { $tag .= $ch }
        $j++;
      }
      if ($tag ne "") {
        my $hd = { tag => $tag, dash => $dash, quoted => $quoted, body => "", line => $line_no };
        push @{$cur_cmd->{heredocs}}, $hd;
        push @hd_queue, $hd;
      }
      $i = $j - 1;
      $prev = substr($text, $i, 1);
      next;
    }

    if ($c eq ">" || $c eq "<") {
      if ($have_word && ($word_quoted || $word !~ /^[0-9]*$/)) {
        $flush_word->();
      }
      $reset_word->();
      my $op_end = $i;
      if ($c eq ">" && ($n eq ">" || $n eq "|" || $n eq "&")) { $op_end = $i + 1 }
      elsif ($c eq "<" && ($n eq ">" || $n eq "&")) { $op_end = $i + 1 }
      my $op = substr($text, $i, $op_end - $i + 1);
      $i = $op_end;
      if ($op eq ">&" || $op eq "<&") {
        # fd dup like 2>&1: skip following digits or -
        if ($i + 1 < $len && substr($text, $i + 1, 1) =~ /^[0-9-]$/) {
          while ($i + 1 < $len && substr($text, $i + 1, 1) =~ /^[0-9-]$/) { $i++ }
          $prev = substr($text, $i, 1);
          next;
        }
        # >&file redirects stdout+stderr to file
        if ($op eq ">&") {
          $cur_cmd->{skip_redir} = 1;
          $cur_cmd->{is_out_redir} = 1;
        }
        $prev = "&";
        next;
      }
      $cur_cmd->{skip_redir} = 1;
      $cur_cmd->{is_out_redir} = ($c eq ">");
      $cur_cmd->{is_herestr} = 0;
      $prev = $c;
      next;
    }

    if ($word_assign eq "") {
      if ($c eq "=") {
        if ($word =~ /^([A-Za-z_][A-Za-z0-9_]*)\z/) { $word_assign = "ok" }
        elsif ($word =~ /^([A-Za-z_][A-Za-z0-9_]*)\+\z/) { $word_assign = "taint:$1" }
        else { $word_assign = "no" }
      } elsif ($c eq "[") {
        $word_assign = $word =~ /^([A-Za-z_][A-Za-z0-9_]*)\z/ ? "taint:$1" : "no";
      }
    }
    $have_word = 1;
    $word .= $c;
    $prev = $c;
  }

  $end_cmd->(0);
  if (@hd_queue) {
    emit("raw", "unclosed heredoc at line $line_no", $hd_queue[0]{tag});
  }
  if ($mode eq "dq") {
    emit("raw", "unclosed double quote at line $line_no", $word);
  }
  return (\@pipelines, []);
}

sub read_heredocs {
  my ($text, $pos, $queue, $line_no_ref, $depth) = @_;
  my $len = length($text);
  while (@$queue) {
    my $hd = shift @$queue;
    my $body = "";
    my $closed = 0;
    while ($pos < $len) {
      my $nl = index($text, "\n", $pos);
      my $line = ($nl >= 0) ? substr($text, $pos, $nl - $pos) : substr($text, $pos);
      # Bash joins continued lines before comparing an unquoted end word.
      while (!$hd->{quoted} && $nl >= 0 && $line =~ s/(?<!\\)((?:\\\\)*)\\\z/$1/) {
        $pos = $nl + 1;
        $$line_no_ref++;
        $nl = index($text, "\n", $pos);
        $line .= ($nl >= 0) ? substr($text, $pos, $nl - $pos) : substr($text, $pos);
      }
      my $cmp = $line;
      $cmp =~ s/^\t+// if $hd->{dash};
      if ($cmp eq $hd->{tag}) {
        $closed = 1;
        $pos = ($nl >= 0) ? $nl + 1 : $len;
        $$line_no_ref++ if $nl >= 0;
        last;
      }
      $body .= "$line\n";
      $pos = ($nl >= 0) ? $nl + 1 : $len;
      $$line_no_ref++ if $nl >= 0;
    }
    if (!$closed) {
      emit("raw", "unclosed heredoc $hd->{tag} at line $hd->{line}", $body);
    }
    $hd->{body} = $body;
  }
  return $pos;
}
'

cmd_read() {
  printf '%s' "$1" | perl -e "${_SHELL_LEX_PL}${_CMD_READER_PL}${_CMD_READER_ANALYZE_PL}" -- "${2-}" "${3-}"
}
