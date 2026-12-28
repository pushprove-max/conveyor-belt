# SPDX-License-Identifier: Apache-2.0
def suite_word(x, first, extra, longest):
    """Whether x is one word of control suite-machine: ASCII letters and digits and the characters extra, the first
    of them a letter, a digit or one of first, at most longest long."""
    def alnum(c):
        return c.isascii() and c.isalnum()
    return 0 < len(x) <= longest and (alnum(x[0]) or x[0] in first) and all(alnum(c) or c in extra for c in x)


def suite_dir_ok(x):
    """Whether x is a folder control suite-machine --dir takes: ~, a folder under ~/ or a full path."""
    rest = x.removeprefix('~')
    return x == '~' or (len(x) <= 256 and rest.startswith('/') and all((c.isascii() and c.isalnum()) or c in '._/@+-' for c in rest))


def setup_at_ok(x):
    """Whether x is a devbox's set-up time, as control suite-machine reads it: 2026-11-20T15:04:00Z (digits and colons)."""
    digits = '0123456789'
    return (len(x) == 20 and x[4] == x[7] == '-' and x[10] == 'T' and x[19] == 'Z'
            and all(c in digits for c in x[:4] + x[5:7] + x[8:10]) and all(c in digits + ':' for c in x[11:19]))
