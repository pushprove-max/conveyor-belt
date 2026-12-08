# SPDX-License-Identifier: Apache-2.0
"""A match of a commit pattern (issue 3094): the `MATCH: <glob> | <regex>` a pattern scan's model may give under a LINT
pattern with no fixed signature (lib/patternscan.sh psparse()), as a detector of tools/commitaudit.py (pattern()'s
shape). limits() gives why a match breaks a limit: over MAXMATCH characters, a regex Python's re does not compile, or a
glob that is not GLOB. detector() counts the added lines of each file its glob fits (fnmatch, whose * also fits a /),
but the files that skipper() leaves out. skipper() gives the skip(path) of a detector, a match or a fixed signature,
which commitaudit.py applies() reads: it leaves out a file under a folder named fixtures, and a test file (one the
pack's test expression, TESTRX of lib/prompts.sh, finds) unless every file of <tracked> that the detector's globs fit
is a test file (a glob such as *.test.sh, or the fixed test-sleep; *, *.sh and a fixed signature of every file are not
such globs)."""
import fnmatch
import re

MAXMATCH = 200
# A [...] set holds any printable character but ] and white space, as fnmatch reads it (`[!@]`).
GLOB = re.compile(r'(?=.{1,200}\Z)(?![/-])(?:\[!?[^\]\s\x00-\x1f\x7f]+\]|[A-Za-z0-9_.*?/\[\]!-])+')
FIXTURES = re.compile(r'(^|/)fixtures/')


def limits(match, glob):
    """Why the match <match> of the glob <glob> breaks a limit; None when it breaks none."""
    if not isinstance(match, str) or not match:
        return 'the regular expression is empty'
    if len(match) > MAXMATCH:
        return f'over the {MAXMATCH}-character limit'
    try:
        re.compile(match)
    except re.error as e:
        return f'the regular expression does not compile: {e}'
    if not isinstance(glob, str) or not GLOB.fullmatch(glob):
        return f'the glob {glob!r} is not a file glob of A-Z, a-z, 0-9, _, ., *, ?, [, ], !, / and -, with any other printable character only in a [...] set'
    return None


def skipper(globs, testrx, tracked):
    """The skip(path) of a detector whose files are those <globs> fit; <testrx> the pack's test files' expression ('' for
    none), <tracked> the files of the head."""
    tests = re.compile(testrx) if testrx else None
    fits = [f for f in tracked if any(fnmatch.fnmatchcase(f, g) for g in globs)]
    alltests = bool(tests) and bool(fits) and all(tests.search(f) for f in fits)

    def skip(path):
        return bool(FIXTURES.search(path)) or (tests is not None and not alltests and bool(tests.search(path)))
    return skip


def detector(match, glob, testrx, tracked):
    """The match <match> of <glob>, within limits(), as a pattern of commitaudit.py; <testrx> and <tracked> as of
    skipper()."""
    return {'id': 'match', 'rx': re.compile(match), 'side': 'add', 'files': [glob], 'exclude': [],
            'reason': 'the match of the pattern', 'view': None, 'skip': skipper([glob], testrx, tracked)}
