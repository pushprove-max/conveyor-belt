# SPDX-License-Identifier: Apache-2.0
require "shellwords"

class Conveyor < Formula
  desc "Issue-to-merged-commit automation for AI coding agents"
  homepage "https://github.com/pushprove-max/conveyor-belt"
  # Versioned url + sha256 stanza will be added once a release tag includes
  # bin/conveyor and install.sh (v1.60.0 predates standalone bootstrap).
  head "https://github.com/pushprove-max/conveyor-belt.git", branch: "main"
  license "Apache-2.0"

  REPO_URL = "https://github.com/pushprove-max/conveyor-belt".freeze

  # Core dependencies needed by the thin launcher and Git-backed bootstrap.
  depends_on "bash"
  depends_on "git"
  depends_on "jq"

  on_macos do
    depends_on "coreutils"
    depends_on "findutils"
    depends_on "flock"
    depends_on "gnu-sed"
    depends_on "grep"
  end

  def install
    # Install only the thin launcher under Homebrew's prefix; never place an
    # engine checkout inside Homebrew's prefix. First-engine bootstrap runs from
    # the launcher outside Homebrew's post_install sandbox and scrubbed env so
    # $HOME writes, nested brew installs, and XDG_DATA_HOME all work.
    ref_args = build.head? ? ["--ref", "main"] : []
    clone_args = ["git", "clone", "--depth", "1"]
    clone_args.push("--branch", "main") if build.head?
    clone_args.push("--", REPO_URL)
    install_args = ["--repo", REPO_URL, *ref_args, "--no-launcher"]
    branch_flag = build.head? ? " --branch main" : ""
    manual_cmd = "git clone --depth 1#{branch_flag} #{REPO_URL} /tmp/conveyor-bootstrap && " \
                 "sh /tmp/conveyor-bootstrap/install.sh #{Shellwords.join(install_args)} && " \
                 "rm -rf /tmp/conveyor-bootstrap"

    launcher = File.read("bin/conveyor")
    shebang, body = launcher.split("\n", 2)
    odie "bin/conveyor must start with #!/usr/bin/env bash" unless shebang == "#!/usr/bin/env bash"

    bootstrap = <<~SH
      # Homebrew wrapper: bootstrap the first per-user engine on first run,
      # outside Homebrew's sandbox and env scrubbing (preserving XDG_DATA_HOME).
      if [ -n "${HOME:-}" ] \\
         && [ ! -e "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/default-version" ] \\
         && [ ! -L "${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/default-version" ]; then
        (
          set -eu
          data_dir=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor
          versions_dir=$data_dir/versions
          tmp=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-bootstrap.XXXXXX") || {
            echo "conveyor: cannot create temp directory to bootstrap Conveyor into $versions_dir/<sha>. Run:" >&2
            echo #{Shellwords.escape("  #{manual_cmd}")} >&2
            exit 1
          }
          trap 'rm -rf "$tmp"' EXIT
          trap 'exit 129' HUP
          trap 'exit 130' INT
          trap 'exit 143' TERM

          echo "conveyor: bootstrapping first engine into $versions_dir/<sha>" >&2
          if ! #{Shellwords.join(clone_args)} "$tmp/repo" < /dev/null >&2; then
            echo "conveyor: could not clone #{REPO_URL} to bootstrap Conveyor into $versions_dir/<sha>. Run:" >&2
            echo #{Shellwords.escape("  #{manual_cmd}")} >&2
            exit 1
          fi
          if [ ! -f "$tmp/repo/install.sh" ]; then
            echo "conveyor: #{REPO_URL} is missing install.sh; cannot bootstrap Conveyor into $versions_dir/<sha>" >&2
            exit 1
          fi
          if ! sh "$tmp/repo/install.sh" #{Shellwords.join(install_args)} < /dev/null >&2; then
            echo "conveyor: first-engine bootstrap into $versions_dir/<sha> failed. Run:" >&2
            echo #{Shellwords.escape("  #{manual_cmd}")} >&2
            exit 1
          fi
        ) || exit $?
      fi
    SH

    (bin/"conveyor").write("#{shebang}\n#{bootstrap}\n#{body}")
    chmod 0755, bin/"conveyor"
  end

  def caveats
    ref_flag = build.head? ? " --ref main" : ""
    branch_flag = build.head? ? " --branch main" : ""
    <<~EOS
      Conveyor installs only its thin launcher under Homebrew's prefix:
        #{opt_bin}/conveyor

      The engine checkout lives in per-user storage managed by Conveyor's
      Git-backed installer (never inside Homebrew's prefix):
        ${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/<sha>

      On first run, when no default version pointer exists yet, the launcher
      bootstraps your first engine into that per-user folder with
      install.sh --no-launcher, outside Homebrew's sandbox and using your
      current XDG_DATA_HOME, with no mandatory signing or confirmation gates.

      To bootstrap or update your per-user engine manually:
        git clone --depth 1#{branch_flag} #{REPO_URL} /tmp/conveyor-bootstrap
        sh /tmp/conveyor-bootstrap/install.sh --repo #{REPO_URL}#{ref_flag} --no-launcher
        rm -rf /tmp/conveyor-bootstrap

      Plugin files (.claude-plugin/, hooks/, commands/) remain intact in each
      installed version tree; Claude Code plugin activation is optional.
    EOS
  end

  test do
    launcher = bin/"conveyor"
    assert_path_exists launcher
    assert_predicate launcher, :executable?
    assert_equal ["conveyor"], bin.children.map { |p| p.basename.to_s }
    refute_path_exists prefix/"conveyor"
    refute_path_exists libexec/"conveyor"
    refute_path_exists prefix/".git"

    data_home = testpath/"data"
    fake_bin = testpath/"fake-bin"
    fake_bin.mkpath
    log = testpath/"git.log"
    (fake_bin/"git").write <<~SH
      #!/bin/sh
      printf '%s\\n' "$*" >> #{Shellwords.escape(log.to_s)}
      exit 1
    SH
    chmod 0755, fake_bin/"git"
    env = "XDG_DATA_HOME=#{Shellwords.escape(data_home.to_s)} PATH=#{Shellwords.escape("#{fake_bin}:#{ENV["PATH"]}")}"
    output = shell_output("#{env} #{Shellwords.escape(launcher.to_s)} version 2>&1", 1)
    assert_match "could not clone", output
    assert_match "install.sh --repo", output
    assert_match "conveyor/versions/<sha>", output
    assert_path_exists log
  end
end
