#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Analyzer half of conveyor/guards/lib/cmd-reader.sh (sourced by it, never run directly):
# unwraps wrappers, classifies stdin-executing shells/interpreters, recurses into shell
# inputs (bash/sh/eval/ssh/su/git aliases/written scripts), and emits NUL-delimited records.

_CMD_READER_ANALYZE_PL='
sub split_env_s {
  my ($s) = @_;
  my @out;
  my ($w, $have, $q) = ("", 0, "");
  my $len = length($s);
  for (my $i = 0; $i < $len; $i++) {
    my $c = substr($s, $i, 1);
    if ($q eq "\x27") {
      if ($c eq "\x27") { $q = "" } else { $w .= $c }
    } elsif ($q eq "\"") {
      if ($c eq "\\" && $i + 1 < $len) { $w .= substr($s, ++$i, 1) }
      elsif ($c eq "\"") { $q = "" }
      else { $w .= $c }
    } else {
      if ($c eq "\\" && $i + 1 < $len) { $have = 1; $w .= substr($s, ++$i, 1) }
      elsif ($c eq "\x27" || $c eq "\"") { $have = 1; $q = $c }
      elsif ($c eq " " || $c eq "\t" || $c eq "\n") {
        if ($have) { push @out, $w; $w = ""; $have = 0 }
      } else { $have = 1; $w .= $c }
    }
  }
  push @out, $w if $have;
  return @out;
}

sub env_s_subs {
  return map {
    my $s = [];
    if ($research) {
      my $m = (index($_, "\$") >= 0 ? "v" : "") . (index($_, "~") >= 0 ? "t" : "");
      $arg_meta{$s} = $m if $m ne "";
    }
    $s;
  } @_;
}

my %active;
my @SHELL_BODIES;
our (%spec_pipe, %exact_pipe);
sub run_shell_body {
  my ($body, $depth, $spec) = @_;
  return if !defined $body || $body eq "" || $active{$body};
  $spec = ($spec_pipe{$body} && !$exact_pipe{$body}) ? 1 : 0 unless defined $spec;
  local $CWD = $CWD;
  local (%spec_pipe, %exact_pipe);
  local $in_nested = 1;
  push @SHELL_BODIES, [$CWD, $body] if $shells;
  run_text($body, $depth, 1, undef, $spec);
}

sub run_text {
  my ($text, $depth, $line_no, $stdin, $spec) = @_;
  # Scripts can reach the shell again through stdin, ssh or eval.
  return if $active{$text};
  local $active{$text} = 1;
  local $shell_depth = $depth;
  local $spec_mode = $spec_mode || ($spec ? 1 : 0);
  my ($pipes) = parse_shell($text, $depth, $line_no);
  return analyze_pipelines($pipes, $depth, $stdin);
}

sub subst_outputs {
  my ($word, $subs) = @_;
  return $word unless defined $subs && @$subs;
  for my $so (@$subs) {
    next unless defined $so->{raw} && @{$so->{outputs}};
    my $rep = join("\n", @{$so->{outputs}});
    my $pos = index($word, $so->{raw});
    substr($word, $pos, length($so->{raw}), $rep) if $pos >= 0;
  }
  return $word;
}

sub analyze_shell_args {
  my ($words, $sub_lists, $depth, $stdin, $same_shell) = @_;
  local $in_nested = 1;
  my @expanded;
  my $has_sub_out = 0;
  for my $idx (0 .. $#$words) {
    my $w = subst_outputs($words->[$idx], $sub_lists->[$idx]);
    $has_sub_out = 1 if $w ne $words->[$idx];
    push @expanded, $w;
  }
  my $joined = join(" ", @expanded);
  local $CWD = $CWD unless $same_shell;
  push @SHELL_BODIES, [$CWD, $joined] if $shells && $has_sub_out;
  run_text($joined, $depth + 1, 1, $stdin);
}

sub analyze_pipelines {
  my ($pipes, $depth, $stdin, $in_group) = @_;
  my @outputs;
  for my $pipe (@$pipes) {
    local %spec_pipe = %spec_pipe;
    local %exact_pipe = %exact_pipe;
    my $cmds = $pipe->{cmds};
    my $in_pipe = (@$cmds > 1) ? 1 : 0;
    my $pipe_cond = $pipe->{cond} || 0;
    my $pipe_bg = $pipe->{bg} || 0;
    my $prev_op = $pipe->{prev_op} || 0;
    my $next_and = $pipe->{next_and} || 0;
    my $top = ($depth == 0 && !$in_group && !$in_pipe && !$pipe_cond && !$pipe_bg && !$in_nested) ? 1 : 0;
    my $chain_ok = ($depth == 0 && !$in_group && !$in_pipe && !$pipe_bg && !$in_nested && $prev_op != 2) ? 1 : 0;
    local $cmd_chain = $in_remote ? "r" : ($chain_ok ? ($next_and ? "a" : "e") : "x");
    my @pipe_data = $stdin ? @$stdin : ();
    for my $idx (0 .. $#$cmds) {
      my @outs = analyze_cmd($cmds->[$idx], \@pipe_data, $depth, $top);
      push @pipe_data, @outs;
      if ($idx == $#$cmds) {
        push @outputs, @outs;
      }
    }
    if ($research && $depth == 0 && !$in_group && !$in_nested && (!$next_and || $in_pipe || $pipe_bg || $prev_op == 2)) {
      emit("brk");
    }
  }
  return @outputs;
}

my %written_bodies;
sub record_output {
  my ($file, @bodies) = @_;
  my $path = norm_path($file);
  return if $path eq "";
  for my $body (@bodies) {
    $body .= "\n" unless $body =~ /\n\z/;
    # A variable cat can replay every input, including the running destination.
    # A line inside a previous heredoc is not a separate write.
    if (exists $WRITTEN{$path} && $active{$WRITTEN{$path}}) {
      next if $body eq $WRITTEN{$path} || $written_bodies{$path}{$body};
    }
    $written_bodies{$path}{$body} = 1;
    $WRITTEN{$path} .= $body;
  }
}

my %SPECIAL_VARS = map { $_ => 1 } qw(
  HOME PWD OLDPWD DIRSTACK _ REPLY MAPFILE OPTARG OPTIND
  BASH_REMATCH PIPESTATUS RANDOM SRANDOM SECONDS LINENO
  EPOCHSECONDS EPOCHREALTIME HISTCMD FUNCNAME BASH_SOURCE
  BASH_LINENO BASH_COMMAND GROUPS
);

our ($cmd_line, $cmd_chain, %patterns, %shell_text);
sub emit_cmd {
  my ($args, $subs) = @_;
  if ($research) {
    my @m = map { $arg_meta{$_} // "" } @$subs;
    emit("meta", $cmd_chain // "x", @m);
  }
  emit("cmd", @$args);
}
sub analyze_cmd {
  my ($cmd, $pipe_data, $depth, $top) = @_;
  local $cmd_line = $cmd->{line};
  my @cmd_outs;

  # First, process command substitutions inside this command (they run first).
  for my $sub (@{$cmd->{subs}}) {
    local $CWD = $CWD;
    if ($sub->{is_arith}) {
      # Inside $((...)), << is a shift operator, not a heredoc: scan only for nested substitutions.
      my @nested = scan_heredoc_body($sub->{text}, $depth + 1, $sub->{line} // 1);
      for my $ns (@nested) {
        push @{$sub->{outputs}}, run_text($ns, $depth + 1, $sub->{line} // 1);
      }
      push @cmd_outs, @{$sub->{outputs}};
    } else {
      my @so = run_text($sub->{text}, $depth + 1, $sub->{line} // 1);
      $sub->{outputs} = \@so;
    }
  }

  # Collect heredoc bodies and unquoted heredoc substitutions.
  my @hd_bodies;
  for my $hd (@{$cmd->{heredocs}}) {
    if (!$hd->{quoted}) {
      local $CWD = $CWD;
      my @subs = scan_heredoc_body($hd->{body}, $depth + 1, $hd->{line});
      run_text($_, $depth + 1, $hd->{line}) for @subs;
    }
    $exact_pipe{$hd->{body}} = 1; delete $spec_pipe{$hd->{body}};
    push @hd_bodies, $hd->{body};
  }

  # Collect here-strings as stdin data too.
  my @hs_bodies = @{$cmd->{herestrings}};
  for (@hs_bodies) { $exact_pipe{$_} = 1; delete $spec_pipe{$_} }

  my @argv = @{$cmd->{argv}};
  my $head = @argv ? basename_of($argv[0]) : "";
  my $cwd = $CWD;
  local %patterns;
  local %shell_text;
  my @arg_subs = @{$cmd->{arg_subs}};
  for my $file (@{$cmd->{in_files}}) {
    my $is_spec = 0;
    for my $b (written_inputs($file, $cmd->{subs}, \$is_spec)) {
      if ($is_spec) { $spec_pipe{$b} = 1 unless $exact_pipe{$b} }
      else { $exact_pipe{$b} = 1; delete $spec_pipe{$b} }
      push @hd_bodies, $b;
    }
  }

  # Collect output text this command produces (heredocs, here-strings, echo/printf args).
  my $is_data_prod = $DATA_PRODUCERS{$head} ? 1 : 0;
  my @produced;
  my $stdin = [@hd_bodies, @hs_bodies, @$pipe_data];
  if ($cmd->{group}) {
    push @produced, analyze_pipelines($cmd->{group}, $depth, $stdin, 1);
    emit("brk") if $research && $depth == 0 && !$in_group && !$in_nested;
  } else {
    push @produced, @hd_bodies, @hs_bodies;
  }
  if ($head eq "cat" || $head eq "tee") {
    my @files = grep { $argv[$_] !~ /^-/ } 1..$#argv;
    if ($head eq "cat") {
      for (@files) {
        my $is_spec = 0;
        for my $b (written_inputs($argv[$_], $arg_subs[$_], \$is_spec)) {
          if ($is_spec) { $spec_pipe{$b} = 1 unless $exact_pipe{$b} }
          else { $exact_pipe{$b} = 1; delete $spec_pipe{$b} }
          push @produced, $b;
        }
      }
    }
    # Move the input so the pipeline does not accumulate a second copy at every cat.
    if ($head eq "tee" || !@files || @{$cmd->{out_files}} || grep { $_ eq "-" } @argv) {
      push @produced, splice @$pipe_data;
    }
    if ($head eq "tee" && @produced) {
      record_output($argv[$_], @produced) for @files;
    }
  }
  if ($is_data_prod && @argv > 1) {
    my $start = 1;
    $start = 2 if $head eq "printf" && $argv[1] =~ /%/;
    while ($start < @argv && $head eq "echo" && $argv[$start] =~ /^-[neE]+$/) { $start++ }
    if ($start < @argv) {
      my $out = join(" ", @argv[$start..$#argv]);
      $exact_pipe{$out} = 1; delete $spec_pipe{$out};
      push @produced, $out;
    }
  }
  if (@{$cmd->{out_files}} && @produced) {
    record_output($_, @produced) for @{$cmd->{out_files}};
  }

  push @cmd_outs, @produced;

  # Record standalone top-level plain assignments once; taint all other writes.
  if ($track_vars && @argv) {
    my $aa = $cmd->{arg_assign} // [];
    for my $i (0 .. $#argv) {
      last unless $aa->[$i];
      if ($aa->[$i] eq "taint") {
        taint_var($1) if $argv[$i] =~ /^([A-Za-z_][A-Za-z0-9_]*)(?:\[|\+=)/;
        next;
      }
      last unless $argv[$i] =~ /^([A-Za-z_][A-Za-z0-9_]*)=(.*)\z/s;
      my ($name, $val) = ($1, $2);
      if ($SPECIAL_VARS{$name} || $name eq "IFS") { taint_var($name) }
      elsif (@argv == 1 && $top && !$VAR_TAINT{$name} && !exists $VAR_SEEN{$name}
             && !@{$cmd->{subs}} && !@{$cmd->{heredocs}} && !@{$cmd->{herestrings}}) {
        $VAR_SEEN{$name} = 1;
        my $entry = "$name=" . ($aa->[$i] eq "ok" ? "u:" : "q:") . $val;
        if ($research) { emit("var", $entry) }
        else { push @PATH_OUT, "var:$entry" }
      } else {
        taint_var($name);
      }
    }
  }

  # Track simple directory changes for written-then-run scripts (mirrors cd_target() in cd-dir.sh).
  my ($cd_moved, $cd_dest) = cd_target(@argv);
  if ($cd_moved) {
    if ($cd_dest eq "" || $cd_dest eq "-" || $cd_dest =~ /[\$`]/) {
      $CWD = "-";
    } elsif ($CWD eq "-" && $cd_dest !~ m{^[/~]}) {
      $CWD = "-";
    } else {
      $CWD = norm_path($cd_dest);
    }
  }

  # Unwrap and analyze the command invocation itself.
  analyze_argv(\@argv, \@arg_subs, $depth, $stdin) if @argv;
  if ($paths) {
    local $CWD = $cwd;
    for my $i (0..$#argv) {
      next if $shell_text{$arg_subs[$i]};
      emit_paths($patterns{$arg_subs[$i]} ? "pattern" : "path", $argv[$i]);
    }
    emit_paths("path", @{$cmd->{in_files}}, @{$cmd->{out_files}});
  }
  return @cmd_outs;
}

sub cd_target {
  my (@argv) = @_;
  return (0, "") unless @argv;
  my $how = basename_of($argv[0]);
  return (0, "") unless $how eq "cd" || $how eq "pushd" || $how eq "popd";
  my $i = 1;
  my $keep = 0;
  while ($i < @argv && $argv[$i] =~ /^-.+/ && $argv[$i] !~ /^-[0-9]/) {
    if ($argv[$i] eq "--") { $i++; last }
    $keep = 1 if $how ne "cd" && index($argv[$i], "n") >= 0;
    $i++;
  }
  return (0, "") if $keep;
  return (1, "-") if $how eq "popd";
  if ($i >= @argv) {
    return $how eq "cd" ? (1, "~") : (1, "-");
  }
  my $target = $argv[$i];
  return (1, "-") if $target eq "-" || $target =~ /^[+-][0-9]+$/;
  return (1, $target);
}

sub is_launcher {
  my ($prog) = @_;
  return $SHELLS{$prog} || $prog =~ /^(?:ssh|su|eval)$/;
}

# A script or unfamiliar launcher can pass quoted commands to a shell or ssh.
sub analyze_launcher {
  my ($args, $subs, $start, $depth, $stdin) = @_;
  for my $i ($start .. $#$args) {
    my $prog = basename_of($args->[$i]);
    next unless is_launcher($prog);
    analyze_argv([@$args[$i..$#$args]], [@$subs[$i..$#$args]], $depth, $stdin);
    last;
  }
}

# Each word keeps its own substitution list through wrapper removal, even when two words are identical.
sub search_patterns {
  my ($flags, $args, $subs, $i) = @_;
  my (@explicit, $first);
  my $ended = 0;
  for (; $i < @$args; ++$i) {
    my $a = $args->[$i];
    if ($ended || $a !~ /^-./s) { $first //= $i; next }
    if ($a eq "--") { $ended = 1; next }
    if ($a =~ /^--([^=]+)(=.*)?\z/s) {
      my ($key, $value) = ($1, $2);
      next if (!defined $value || $key eq "color") && grep { $_ eq $key } @{$flags->{long}};
      return unless grep { $_ eq $key } @{$flags->{lv}};
      return if !defined $value && ++$i >= @$args;
      push @explicit, $i if $key eq "regexp";
      next;
    }
    for my $j (1..length($a)-1) {
      my $key = substr($a, $j, 1);
      next if index($flags->{s}, $key) >= 0;
      return if index($flags->{v}, $key) < 0;
      return if $j == length($a)-1 && ++$i >= @$args;
      push @explicit, $i if $key eq "e";
      last;
    }
  }
  push @explicit, $first if !@explicit && defined $first;
  $patterns{$subs->[$_]} = 1 for @explicit;
}

sub analyze_argv {
  my ($argv_ref, $subs_ref, $depth, $stdin) = @_;
  $stdin //= [];
  my @argv = @$argv_ref;
  my @asubs = @$subs_ref;

  # Strip leading VAR=VALUE, VAR+=VALUE and VAR[sub]=VALUE assignments.
  while (@argv && $argv[0] =~ /^[A-Za-z_][A-Za-z0-9_]*(?:\[.*?\])?\+?=/s) {
    shift @argv; shift @asubs;
  }
  return unless @argv;

  my $head = basename_of($argv[0]);
  my @rest = @argv[1..$#argv];
  my @rsubs = @asubs[1..$#asubs];

  if ($track_vars) {
    if ($head =~ /^(?:cd|pushd|popd)$/) {
      $VAR_TAINT{PWD} = 1;
    } elsif ($head =~ /^(?:eval|source|\.)$/) {
      $TAINT_ALL = 1;
    } elsif ($head =~ /^(?:export|declare|typeset|local|readonly|unset|read|mapfile|readarray|getopts|printf)$/) {
      my $exp_re = qr/[\$`*?\[{}~]/;
      my $safe_var_re = qr/^([A-Za-z_][A-Za-z0-9_]*)(?:\[([0-9]+)\])?\z/;
      my $safe_assign_re = qr/^([A-Za-z_][A-Za-z0-9_]*)(?:\[([0-9]+)\])?\+?=(.*)\z/s;
      if ($head eq "printf") {
        for (my $i = 0; $i < @rest; $i++) {
          last if $rest[$i] eq "--";
          if ($rest[$i] eq "-v" || $rest[$i] =~ /^-v(.+)/s) {
            my $vn = $rest[$i] eq "-v" ? ($rest[++$i] // "") : $1;
            if ($vn =~ $safe_var_re) {
              taint_var($1);
            } else { $TAINT_ALL = 1 }
            next;
          }
          if ($rest[$i] =~ $exp_re) { $TAINT_ALL = 1; last }
          last unless $rest[$i] =~ /^-/;
        }
      } else {
        my $is_assign_cmd = $head =~ /^(?:export|declare|typeset|local|readonly)$/;
        my $is_nameref_cmd = $head =~ /^(?:declare|typeset|local)$/;
        my $ended = 0;
        for my $a (@rest) {
          if (!$ended && $a eq "--") { $ended = 1; next }
          if (!$ended && $a =~ /^-/) {
            $TAINT_ALL = 1 if ($is_nameref_cmd && $a =~ /^-[A-Za-z]*n/) || $a =~ $exp_re;
            taint_var($1) if $head eq "read" && $a =~ /^-[A-Za-z]*a([A-Za-z_][A-Za-z0-9_]*)/;
            next;
          }
          if ($a =~ $safe_var_re) {
            taint_var($1);
          } elsif ($is_assign_cmd && $a =~ $safe_assign_re && $3 !~ $exp_re) {
            taint_var($1);
          } elsif ($a =~ $exp_re) {
            $TAINT_ALL = 1;
          }
        }
      }
    }
  }

  if ($paths) {
    my $i = 0;
    my $name = $head =~ /^[ef]grep$/ ? "grep" : $head;
    if ($head eq "git") {
      while ($i < @rest) {
        if ($rest[$i] eq "-C" || $rest[$i] eq "-c") { $i += 2; next }
        if ($rest[$i] =~ /^(?:--no-pager|--paginate|-p|-P|-[Cc].+)$/) { ++$i; next }
        last;
      }
      if ($i < @rest && $rest[$i] eq "grep") { $name = "git grep"; ++$i }
    }
    search_patterns($search_flags->{$name}, \@rest, \@rsubs, $i) if exists $search_flags->{$name};
  }

  # Wrappers
  if ($head eq "env") {
    my $dir_changed = 0;
    while (@rest) {
      my $o = $rest[0];
      if ($o eq "--") { shift @rest; shift @rsubs; last }
      if ($o eq "-S" || $o eq "--split-string") {
        shift @rest; shift @rsubs;
        my $sv = shift @rest // ""; shift @rsubs;
        my @sp = split_env_s($sv);
        if ($paths) { local $in_nested = 1; emit_paths("path", @sp) }
        unshift @rest, @sp;
        unshift @rsubs, env_s_subs(@sp);
        next;
      }
      if ($o =~ /^--split-string=(.*)$/s) {
        shift @rest; shift @rsubs;
        my @sp = split_env_s($1);
        if ($paths) { local $in_nested = 1; emit_paths("path", @sp) }
        unshift @rest, @sp;
        unshift @rsubs, env_s_subs(@sp);
        next;
      }
      if ($o =~ /^(-(?:[i0v]*C|[uP])|--(?:unset|chdir|default-signal|ignore-signal|block-signal|argv0))$/) {
        $dir_changed = 1 if $o =~ /^(?:--chdir|-[i0v]*C)$/;
        shift @rest; shift @rsubs; shift @rest; shift @rsubs; next;
      }
      if ($o =~ /^-/) {
        $dir_changed = 1 if $o =~ /^(?:--chdir=|-[i0v]*C.+)/;
        shift @rest; shift @rsubs; next;
      }
      last;
    }
    if (@rest) {
      local $cmd_chain = $cmd_chain;
      $cmd_chain = "x" if $dir_changed && ($cmd_chain // "x") ne "r";
      analyze_argv(\@rest, \@rsubs, $depth, $stdin);
    }
    return;
  }

  my $container = $head =~ /^(?:docker|podman)$/;
  my $container_val = qr/^(?:-[euwvpfHhlm]|--(?:
    env|env-file|user|workdir|detach-keys|context|host|config|volume|publish|name|network|mount|
    entrypoint|file|project-name|project-directory|profile|platform|hostname|label|memory|cpus|gpus|add-host|pull
  ))$/x;
  my %WRAP_VAL = (
    sudo     => qr/^(-[AbEHikKnPSsv]*[ughpCDRTUrt]|--(?:user|group|host|prompt|close-from|chdir|chroot|command-timeout|other-user))$/,
    exec     => qr/^-a$/,
    nice     => qr/^(-n|--adjustment)$/,
    timeout  => qr/^(-[sk]|--(?:signal|kill-after))$/,
    gtimeout => qr/^(-[sk]|--(?:signal|kill-after))$/,
    stdbuf   => qr/^(-[ioe]|--(?:input|output|error))$/,
    time     => qr/^(-[fo]|--(?:format|output))$/,
    xargs    => qr/^(-[IdEnPLsa]|--(?:arg-file|delimiter|eof|replace|max-args|max-procs|max-lines|max-chars))$/,
    command  => qr/^$/,
    builtin  => qr/^$/,
    nohup    => qr/^$/,
    setsid   => qr/^$/,
    corepack => qr/^--install-directory$/,
    uv       => qr/^(?:--(?:directory|project|config-file|cache-dir|python|with|with-editable|with-requirements|group|extra|index|default-index|index-url|extra-index-url|package|allow-insecure-host)|-p)$/,
    docker   => $container_val,
    podman   => $container_val,
    poetry   => qr/^(?:-[CP]|--(?:directory|project))$/,
    flock    => qr/^(?:-[wE]|--(?:timeout|conflict-exit-code))$/,
  );
  if (exists $WRAP_VAL{$head}) {
    my $vr = $WRAP_VAL{$head};
    my $sub = "";
    my $entrypoint;
    my $sudo_shell = 0;
    my $dir_changed = 0;
    while (@rest) {
      if (!$sub && $container && $rest[0] eq "compose") {
        shift @rest; shift @rsubs;
        next;
      }
      if (!$sub && (($head =~ /^(uv|poetry)$/ && $rest[0] eq "run") ||
                    ($container && $rest[0] =~ /^(exec|run)$/))) {
        $sub = shift @rest;
        shift @rsubs;
        next;
      }
      my $o = $rest[0];
      if ($container && $sub eq "run") {
        $entrypoint = $rest[1] if $o eq "--entrypoint";
        $entrypoint = $1 if $o =~ /^--entrypoint=(.*)$/;
      }
      if ($o eq "--") { shift @rest; shift @rsubs; last }
      $sudo_shell = 1 if $head eq "sudo" && $o =~ /^(?:--(?:login|shell)$|-[AbEHkKnPSv]*[is])/;
      if ($head eq "command" && $o =~ /^-[vV]+$/) {
        emit_cmd(\@argv, \@asubs);
        return;
      }
      if ($vr ne qr/^$/ && $o =~ $vr) {
        $dir_changed = 1 if ($head eq "sudo" && $o =~ /^(?:--(?:chdir|chroot)|-[AbEHikKnPSsv]*[DR])$/)
                         || ($head eq "uv" && $o eq "--directory")
                         || ($head eq "poetry" && $o =~ /^(?:-C|--directory)$/);
        shift @rest; shift @rsubs; shift @rest; shift @rsubs; next;
      }
      # An unknown option may take a value before the subcommand or the image.
      if ($container && $o =~ /^-/ && $o !~ /^(?:
          -[ditPTq]+|--(?:rm|detach|interactive|tty|init|privileged|read-only|no-deps|service-ports|quiet|version|help)|
          --[^=]+=.*|-[euwvpfHhlm].+
        )$/x) {
        my $reason = "unknown $head option $o at line $cmd_line";
        emit("raw", $reason, join(" ", @argv));
        # The option obscures the command boundary. Check possible interpreter input too.
        for my $arg (@argv) {
          my $prog = basename_of($arg =~ s/^--entrypoint=//r);
          next unless is_interp($prog);
          emit("code", $prog, $_) for @$stdin;
          last;
        }
        run_shell_body($_, $depth + 1) for @$stdin;
        return;
      }
      if ($o =~ /^-/) {
        $dir_changed = 1 if ($head eq "sudo" && $o =~ /^(?:--(?:chdir|chroot)=|-[AbEHikKnPSsv]*[DR].+)/)
                         || ($head eq "uv" && $o =~ /^--directory=/)
                         || ($head eq "poetry" && $o =~ /^(?:-C.+|--directory=)/);
        shift @rest; shift @rsubs; next;
      }
      last;
    }
    if ((($container || $head =~ /^(uv|poetry)$/) && !$sub) ||
        ($head eq "corepack" && (@rest == 0 || $rest[0] !~ /^(?:npm|pnpm|yarn)(?:@.*)?$/))) {
      emit_cmd(\@argv, \@asubs);
      return;
    }
    $rest[0] =~ s/\@.*// if $head eq "corepack";
    if (($container || $head =~ /^(timeout|gtimeout|flock)$/) && @rest) {
      shift @rest; shift @rsubs; # duration, lock, container or image
    }
    if ($head eq "flock" && @rest) {
      if ($rest[0] =~ /^(?:-c|--command)$/ && @rest > 1) {
        analyze_shell_args([$rest[1]], [$rsubs[1]], $depth, $stdin);
        return;
      }
      if ($rest[0] =~ /^(?:-c|--command=)(.+)$/s) {
        analyze_shell_args([$1], [$rsubs[0]], $depth, $stdin);
        return;
      }
    }
    if (defined $entrypoint && length $entrypoint) {
      analyze_argv([$entrypoint, @rest], [[], @rsubs], $depth, $stdin);
    }
    if (@rest) {
      local $cmd_chain = $cmd_chain;
      $cmd_chain = "x" if $dir_changed && ($cmd_chain // "x") ne "r";
      analyze_argv(\@rest, \@rsubs, $depth, $head eq "xargs" ? [] : $stdin);
    } elsif ($sudo_shell) {
      run_shell_body($_, $depth + 1) for @$stdin;
    }
    return;
  }

  # find ... -exec/-execdir/-ok/-okdir <cmd> ;|+
  if ($head eq "find") {
    emit_cmd(\@argv, \@asubs);
    my $i = 0;
    while ($i < @rest) {
      if ($rest[$i] =~ /^-(?:exec|execdir|ok|okdir)$/) {
        $i++;
        my (@ec, @es);
        while ($i < @rest && $rest[$i] ne ";" && $rest[$i] ne "+") {
          push @ec, $rest[$i];
          push @es, $rsubs[$i] // [];
          $i++;
        }
        analyze_argv(\@ec, \@es, $depth) if @ec;
      }
      $i++;
    }
    return;
  }

  # eval <args...>
  if ($head eq "eval") {
    emit("brk", "cwd") if $research && $depth == 0 && !$in_nested;
    return unless @rest;
    local $in_nested = 1;
    analyze_shell_args(\@rest, \@rsubs, $depth, undef, 1);
    return;
  }

  # source / . <script>
  if ($head eq "source" || $head eq ".") {
    run_script_if_written($rest[0], "shell", $depth, $rsubs[0]) if @rest;
    analyze_launcher(\@rest, \@rsubs, 1, $depth, $stdin);
    emit_cmd(\@argv, \@asubs);
    emit("brk", "cwd") if $research && $depth == 0 && !$in_nested;
    return;
  }

  # ssh [opts] host [cmd...]
  if ($head eq "ssh") {
    # OpenSSH also reads options after the host unless -- ended option parsing.
    my $ended = 0;
    for my $pass (1, 2) {
      while (!$ended && @rest && $rest[0] =~ /^-./) {
        my $o = shift @rest;
        shift @rsubs;
        if ($o =~ /^-[46AaCfGgKkMNnqsTtVvXxYy]*[BbcDEeFIiJLlmOopQRSWw]$/ && @rest) {
          $o = shift @rest;
          shift @rsubs;
        }
        $ended = 1 if $o eq "--";
      }
      if ($pass == 1) { shift @rest; shift @rsubs } # destination host
    }
    local $in_nested = 1;
    local $in_remote = 1;
    if (@rest) {
      analyze_shell_args(\@rest, \@rsubs, $depth, $stdin);
    } else {
      run_shell_body($_, $depth + 1) for @$stdin;
    }
    return;
  }

  # su ... -c <cmd>
  if ($head eq "su") {
    local $in_nested = 1;
    my ($i) = (0);
    while ($i < @rest) {
      my $o = $rest[$i];
      if ($o eq "--") { last }
      if ($o =~ /^(?:-[lmPp]*c(.+)?|--(?:session-)?command(?:=(.*))?)\z/s) {
        my $c = $1 // $2 // $rest[++$i];
        analyze_shell_args([$c], [$rsubs[$i]], $depth, $stdin) if defined $c;
        return;
      }
      $i++;
    }
    run_shell_body($_, $depth + 1) for @$stdin;
    emit_cmd(\@argv, \@asubs);
    return;
  }

  # Shells: bash, sh, dash, zsh, ksh, ash, csh, tcsh, fish
  if ($SHELLS{$head}) {
    my ($noexec, $has_c, $has_s) = (0, 0, 0);
    my $i = 0;
    while ($i < @rest) {
      my $o = $rest[$i];
      if ($o eq "--") { $i++; last }
      if ($o eq "--noexec") { $noexec = 1; $i++; next }
      if ($o =~ /^(--(?:rcfile|init-file))$/) { $i += 2; next }
      if ($o =~ /^--/) { $i++; next }
      if ($o =~ /^[-+][oO]$/) {
        my $val = $rest[$i + 1] // "";
        $noexec = 1 if $o eq "-o" && $val eq "noexec";
        $noexec = 0 if $o eq "+o" && $val eq "noexec";
        $i += 2;
        next;
      }
      if ($o =~ /^-([A-Za-z]+)$/) {
        my $b = $1;
        $noexec = 1 if index($b, "n") >= 0;
        $has_c = 1 if index($b, "c") >= 0;
        $has_s = 1 if index($b, "s") >= 0;
        $i++;
        if ($b =~ /[oO]$/) {
          my $val = $rest[$i] // "";
          $noexec = 1 if $b =~ /o$/ && $val eq "noexec";
          $i++;
        }
        last if $has_c;
        next;
      }
      last;
    }
    if ($noexec) {
      emit_cmd(\@argv, \@asubs);
      return;
    }
    if ($has_c) {
      if ($i < @rest) {
        $shell_text{$rsubs[$i]} = 1 if $paths;
        local $in_nested = 1;
        analyze_shell_args([$rest[$i]], [$rsubs[$i] // []], $depth, $stdin);
        analyze_launcher(\@rest, \@rsubs, $i + 1, $depth, $stdin);
      }
      return;
    }
    if (!$has_s && $i < @rest && $rest[$i] ne "-" && $rest[$i] ne "/dev/stdin") {
      run_script_if_written($rest[$i], "shell", $depth, $rsubs[$i]);
      analyze_launcher(\@rest, \@rsubs, $i + 1, $depth, $stdin);
    } else {
      run_shell_body($_, $depth + 1) for @$stdin;
    }
    emit_cmd(\@argv, \@asubs);
    return;
  }

  # Non-shell interpreters
  if (is_interp($head)) {
    my $i = 0;
    while ($i < @rest) {
      my $o = $rest[$i];
      if ($o eq "--") { $i++; last }
      if ($head =~ /^python/) {
        if ($o =~ /^-m(.*)$/ && ($1 ne "" || $i + 1 < @rest)) {
          my $module = $1 ne "" ? $1 : $rest[++$i];
          emit_cmd([$module, @rest[($i + 1)..$#rest]], [$rsubs[$i], @rsubs[($i + 1)..$#rsubs]]);
          analyze_launcher(\@rest, \@rsubs, $i + 1, $depth, $stdin);
          return;
        }
        if ($o eq "-c") { emit("code", $head, $rest[$i + 1]) if $i + 1 < @rest; return }
        if ($o =~ /^-c(.+)$/) { emit("code", $head, $1); return }
        if ($o =~ /^(-[WX]|--check-hash-based-pycs)$/) { $i += 2; next }
      } elsif ($head eq "node" || $head eq "nodejs") {
        if ($o =~ /^(-[ep]|--(?:eval|print))$/) { emit("code", $head, $rest[$i + 1]) if $i + 1 < @rest; return }
        if ($o =~ /^-[ep](.+)$/) { emit("code", $head, $1); return }
        if ($o =~ /^--(?:eval|print)=(.*)$/) { emit("code", $head, $1); return }
        if ($o =~ /^(-r|--(?:require|import|loader|input-type))$/) { $i += 2; next }
      } elsif ($head eq "perl" || $head eq "ruby") {
        if ($o =~ /^-[A-Za-z]*[eE]$/) { emit("code", $head, $rest[$i + 1]) if $i + 1 < @rest; return }
        if ($o =~ /^-[A-Za-z]*[eE](.+)$/) { emit("code", $head, $1); return }
      } elsif ($head eq "php") {
        if ($o eq "-r") { emit("code", $head, $rest[$i + 1]) if $i + 1 < @rest; return }
        if ($o =~ /^-r(.+)$/) { emit("code", $head, $1); return }
      } elsif ($head eq "osascript") {
        if ($o eq "-e") { emit("code", $head, $rest[$i + 1]) if $i + 1 < @rest; return }
        if ($o =~ /^-e(.+)$/) { emit("code", $head, $1); return }
      }
      last if $o eq "-";
      if ($o =~ /^-/) { $i++; next }
      last;
    }
    if ($i < @rest && $rest[$i] ne "-" && $rest[$i] ne "/dev/stdin") {
      run_script_if_written($rest[$i], $head, $depth, $rsubs[$i]);
      analyze_launcher(\@rest, \@rsubs, $i + 1, $depth, $stdin);
    } else {
      emit("code", $head, $_) for @$stdin;
    }
    emit_cmd(\@argv, \@asubs);
    return;
  }

  # git -c alias.<name>=!<cmd>
  if ($head eq "git") {
    for (my $i = 0; $i < @rest; $i++) {
      my $val;
      if ($rest[$i] eq "-c" && $i + 1 < @rest) { $val = $rest[$i + 1]; $i++ }
      elsif ($rest[$i] =~ /^-c(.+)$/) { $val = $1 }
      elsif ($rest[$i] eq "--") { last }
      if (defined $val && $val =~ /^alias\.[^=]+=!(.*)$/s) {
        local $CWD = $CWD;
        local $in_nested = 1;
        run_text($1, $depth + 1, 1);
      }
    }
  }

  # Direct execution of a script written earlier in the same command
  run_script_if_written($argv[0], "shell", $depth, $asubs[0]);
  emit_cmd(\@argv, \@asubs);

  # Search terms, file names and issue labels are data. Unknown launchers may forward stdin.
  return if $DATA_PRODUCERS{$head} || $head =~ /^(?:[ef]?grep|rg|cat|tee)$/;
  if ($head eq "gh") {
    my $i = 0;
    while ($i < @rest) {
      if ($rest[$i] =~ /\A(?:-R|--repo)\z/) { $i += 2 }
      elsif ($rest[$i] =~ /\A(?:-R|--repo=).+/) { $i++ }
      else { last }
    }
    return if $i < @rest && $rest[$i] =~ /\A(?:issue|pr)\z/;
  }
  analyze_launcher(\@rest, \@rsubs, 0, $depth, $stdin);
}

sub written_inputs {
  my ($path, $subs, $is_spec_ref) = @_;
  for my $sub (@{$subs // []}) {
    return @{$sub->{outputs}} if defined $sub->{raw} && $path eq $sub->{raw} && $path =~ /^<\(/;
  }
  return unless %WRITTEN && defined $path && $path ne "";
  if ($path =~ /[\$`]/) {
    # Variable paths can be reassigned after an earlier write under the same name,
    # so scan all written files; callers suppress prose-only unclosed/trailing-backslash
    # diagnostics while keeping every parsed command and non-prose raw error.
    $$is_spec_ref = 1 if $is_spec_ref;
    return values %WRITTEN;
  }
  my $np = norm_path($path);
  return exists $WRITTEN{$np} ? ($WRITTEN{$np}) : ();
}

sub run_script_if_written {
  my ($path, $role, $depth, $subs) = @_;
  my $is_spec = 0;
  for my $body (written_inputs($path, $subs, \$is_spec)) {
    if ($role eq "shell") { run_shell_body($body, $depth + 1, $is_spec) }
    else { emit("code", $role, $body) }
  }
}

run_text($INPUT, 0, 1);
if ($shells) {
  for my $b (@SHELL_BODIES) {
    print $b->[0], "\0", $b->[1], "\0";
  }
  exit 0;
}
if ($research) {
  print "taint\x001\x00*\x00" if $TAINT_ALL;
  print "taint\x001\x00$_\x00" for sort keys %VAR_TAINT;
}
for my $rec (@RECORDS) {
  my $kind = shift @$rec;
  if ($paths) {
    die "$rec->[0]\n" if $kind eq "raw";
    next;
  }
  print $kind, "\0", scalar(@$rec), "\0";
  print $_, "\0" for @$rec;
}
if ($paths) {
  print "taint:*\0" if $TAINT_ALL;
  print "taint:$_\0" for sort keys %VAR_TAINT;
  print "$_\0" for @PATH_OUT;
}
'
