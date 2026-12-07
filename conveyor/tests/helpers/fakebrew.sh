# SPDX-License-Identifier: Apache-2.0
# A stand-in Homebrew for the cases of a macOS on another host: each file that uses it sources this file, after
# lib/portable.sh (P_GNUTOOLS).

# fakebrew: makes a Homebrew prefix at <prefix>: bin/gtimeout (p_brewprefix() finds the prefix by it), and each GNU tool
# p_tools() asks for (P_GNUTOOLS) in opt/<package>/libexec/gnubin, a stub that prints brew-<tool>. The caller adds its
# own uname, jq or other stubs.
fakebrew() { # <prefix>
  local g
  mkdir -p "$1/bin" || return 1
  for g in $P_GNUTOOLS; do
    mkdir -p "$1/opt/${g%%:*}/libexec/gnubin" && printf '#!/bin/sh\necho brew-%s\n' "${g#*:}" > "$1/opt/${g%%:*}/libexec/gnubin/${g#*:}" || return 1
  done
  printf '#!/bin/sh\n' > "$1/bin/gtimeout" && chmod +x "$1/bin/gtimeout" "$1"/opt/*/libexec/gnubin/*
}
