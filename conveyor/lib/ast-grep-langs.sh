# SPDX-License-Identifier: Apache-2.0
# File-extension to ast-grep language table from the pinned version (ast-grep-cli 0.51.3,
# .claude/scripts/requirements.txt): crates/language/src/registry.rs.
# Shared by hooks/ast-grep.sh and briefsglang() (conveyor/lib/briefsg.sh).
# Each language ast-grep parses counts, including CSS, HCL, HTML, JSON, Markdown and YAML.
# shellcheck disable=SC2034 # read by hooks/ast-grep.sh and conveyor/lib/briefsg.sh
AST_GREP_EXT_LANGS="\
bash:bash bats:bash cgi:bash command:bash env:bash fcgi:bash ksh:bash sh:bash tmux:bash tool:bash zsh:bash \
c:c h:c cc:cpp hpp:cpp cpp:cpp c++:cpp hh:cpp cxx:cpp cu:cpp ino:cpp cs:csharp css:css scss:css dart:dart \
ex:elixir exs:elixir go:go hs:haskell hcl:hcl nomad:hcl tf:hcl tfvars:hcl workflow:hcl html:html htm:html \
xhtml:html java:java cjs:javascript js:javascript mjs:javascript jsx:javascript json:json kt:kotlin \
ktm:kotlin kts:kotlin lua:lua markdown:markdown md:markdown nix:nix php:php py:python py3:python pyi:python \
bzl:python bazel:python rb:ruby rbw:ruby gemspec:ruby rs:rust scala:scala sc:scala sbt:scala sol:solidity \
swift:swift tsx:tsx ts:typescript cts:typescript mts:typescript yaml:yaml yml:yaml zig:zig"
