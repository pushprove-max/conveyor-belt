# SPDX-License-Identifier: Apache-2.0
"""Read the arguments after planissues in the order commands/parts.sh accepts them."""


def options(args):
    i = 3 if len(args) > 1 and args[1] == "--mockup" else 1
    umbrella = len(args) > i and args[i] == "--umbrella"
    return (i + 1 if umbrella else i), umbrella


def mode_index(args):
    """Position of --check or --filed, or the first title if neither is present."""
    return options(args)[0]


def first_title(args):
    i = mode_index(args)
    if i < len(args):
        if args[i] == "--check":
            return i + 1
        if args[i] == "--filed":
            return i + 2
    return i
