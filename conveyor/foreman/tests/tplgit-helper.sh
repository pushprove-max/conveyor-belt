# SPDX-License-Identifier: Apache-2.0
# A Foreman test file that makes its empty checkout once, at its top level, and copies it into each case, makes it
# through this. Sourced, never run; it lives in a tests/ folder and holds `helper` in its name for the reasons
# casesreport-helper.sh gives.
# tpl_init <dir>: an empty git checkout at <dir> that reads no global git config. The checkout is made before any case
# points HOME and XDG_CONFIG_HOME at its scratch folders, so with no GIT_CONFIG_GLOBAL of its own it would read the
# build user's ~/.gitconfig (init.defaultBranch, init.templateDir), and through the test step's GIT_CONFIG_GLOBAL
# (lib/testgit.sh, which includes that file) as well.
tpl_init() { GIT_CONFIG_GLOBAL=/dev/null git init -q "$1"; }
