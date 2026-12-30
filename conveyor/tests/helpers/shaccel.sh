# SPDX-License-Identifier: Apache-2.0
# Case helpers from shaccel.test.sh that other case files use too: each file that uses one sources this file.

# Whether this host can build the builtins: Linux with gcc.
shaccel_host() { [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null; }

# Runs <command> with the NAME=value pairs given, and without the loader's names that the run inherits: a test runner
# can set BASH_ENV (test-changed.sh sets its hook there), and a shell that has loaded the builtins sets the others.
shaccel_env() { # [NAME=value ...] <command> [args]
  env -u BASH_ENV -u CONVEYOR_SH_ACCEL_SO -u CONVEYOR_SH_ACCEL_NEXT -u CONVEYOR_SH_ACCEL_CACHED_ONLY \
    -u CONVEYOR_SH_ACCEL_LOADER -u CONVEYOR_SH_ACCEL_CACHED_BY_LOADER -u CONVEYOR_SH_ACCEL_NO_COMPILE \
    -u CONVEYOR_SH_ACCEL_CMDS "$@"
}
