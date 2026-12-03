# SPDX-License-Identifier: Apache-2.0
# The Foreman's filing test files run the filing and filed hooks through this. Sourced, never run; it lives in a tests/
# folder and holds `helper` in its name for the reasons casesreport-helper.sh gives.
# hook_stdout <dir> <command>...: runs the command in <dir>, with this call's stdin, and prints its stdout only. Its
# stderr goes on to the caller's stderr (the case log, or a file the caller names). Claude Code reads a hook's deny on
# stdout only, so a test that took stderr in as well counted a deny printed to stderr as a refusal
# (filing-hook.test.sh t_stderr).
hook_stdout() { local d=$1; shift; (cd "$d" && "$@"); }
