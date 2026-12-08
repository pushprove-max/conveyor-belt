# SPDX-License-Identifier: Apache-2.0
"""The rule files of a pattern scan (tools/commitaudit.py): the defenses part of its dossier (defenses()), and the note
on a card whose RULE line is like a rule those files have (notes(), which commitaudit.py similar() runs). It uses
Python's standard library only, and only reads."""
import fnmatch
import json
import os
import re

from pylib.nofollow import read as nofollowread

CONVEYOR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIMIT = re.compile(r'wc -c < "\$f"\)" -le (\d+)')
# A rule of fewer content words is not compared; the start of a list item; the tiers of a card that adds a check, and
# the sentence their note ends with.
MINWORDS = 5
LISTITEM = re.compile(r'\s*(?:[-*+]|\d+[.)])\s+')
CHECKTIERS = ('LINT', 'TEST-INVARIANT', 'REFACTOR')
CHECKNOTE = "If this check replaces that rule, say so in the card's text before you file it."
# The words that are not content words (at most 100); not, never, without and no are kept, as each turns a rule round.
STOPWORDS = frozenset({
    'a', 'an', 'the', 'and', 'or', 'but', 'if', 'then', 'else', 'of', 'to', 'in', 'on', 'at', 'by', 'for', 'with', 'from',
    'as', 'into', 'onto', 'is', 'are', 'was', 'were', 'be', 'been', 'being', 'it', 'its', 'this', 'that', 'these', 'those',
    'there', 'their', 'they', 'them', 'we', 'you', 'your', 'our', 'us', 'i', 'me', 'my', 'do', 'does', 'did', 'done', 'has',
    'have', 'had', 'so', 'such', 'than', 'too', 'very', 'can', 'could', 'may', 'might', 'must', 'shall', 'should', 'will',
    'would', 'each', 'every', 'all', 'any', 'some', 'one', 'which', 'who', 'what', 'when', 'where', 'how', 'also', 'only',
    'just', 'about', 'over', 'under', 'up', 'out'})


def words(path):
    try:
        with open(path, encoding='utf-8') as fh:
            return len(fh.read().split())
    except (OSError, UnicodeDecodeError):
        return None


def corerules():
    """The path of the engine's core card rules: CONVEYOR_CARD_RULES, else conveyor/rules/card-core.md."""
    return os.environ.get('CONVEYOR_CARD_RULES') or os.path.join(CONVEYOR, 'rules', 'card-core.md')


def packof(repo):
    """The pack's areas ({<glob>: <rule file>}) and lint commands (a list); a pack of a shape it does not know is a
    ValueError or a TypeError."""
    packfile = os.path.join(repo, '.conveyor', 'project.json')
    try:
        with open(packfile, encoding='utf-8') as fh:
            pack = json.load(fh)
    except FileNotFoundError:
        pack = {}
    except (OSError, json.JSONDecodeError) as e:
        raise ValueError(f'the pack {packfile} cannot be read: {e}') from None
    areas, lint = (pack.get('areas') or {}, pack.get('lint') or {}) if isinstance(pack, dict) else (None, None)
    if not isinstance(areas, dict) or not all(isinstance(v, str) for v in areas.values()):
        raise ValueError(f'the pack {packfile}: areas is not an object of <glob>: <rule file>')
    cmds = lint.get('commands', []) if isinstance(lint, dict) else None
    if not isinstance(cmds, list):
        raise TypeError(f'the pack {packfile}: lint.commands is not a list')
    return areas, cmds


def defenses(repo):
    """The rules and lint commands a card works under; a pack of a shape it does not know is a ValueError."""
    limit = None
    try:
        with open(os.path.join(CONVEYOR, 'tests', 'cardrules.test.sh'), encoding='utf-8') as fh:
            m = LIMIT.search(fh.read())
            limit = int(m[1]) if m else None
    except OSError:
        pass
    areas, cmds = packof(repo)
    scripts = []
    for i, c in enumerate(cmds, 1):
        # The two kinds of lint command lib/lint.sh runs: a run command, or the size check (its LINTRUN label).
        if isinstance(c, dict) and isinstance(c.get('run'), str):
            scripts.append(c['run'])
        elif isinstance(c, dict) and isinstance(c.get('size'), dict) and isinstance(c['size'].get('file'), int):
            scripts.append(f'size, limit {c["size"]["file"]} lines')
        else:
            raise TypeError(f'the pack {os.path.join(repo, ".conveyor", "project.json")}: lint command {i} has neither a run command nor a size limit')
    # The pack's rule files are counted only inside the repository (repotext()): a link out of it counts as None.
    root = os.path.realpath(repo)
    top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        def count(path):
            got = repotext(top, root, path)
            return None if got is None else len(got[1].split())
        rules = count(os.path.join(repo, '.conveyor', 'card-rules.md'))
        arearules = [{'glob': g, 'file': f, 'words': count(os.path.join(repo, f))} for g, f in areas.items()]
    finally:
        os.close(top)
    return {'cardCoreWords': words(corerules()), 'cardCoreLimit': limit, 'cardRulesWords': rules,
            'areaRules': arearules, 'lintScripts': scripts}


def paragraphs(text):
    """Each paragraph (lines up to an empty line) and each list item of a rule file's text, as one line; a heading
    line ends a paragraph and is none: it names rules and says none."""
    out, cur = [], []
    for line in [*text.splitlines(), '']:
        m, head = LISTITEM.match(line), line.lstrip().startswith('#')
        if not line.strip() or m or head:
            if cur:
                out.append(' '.join(cur))
            cur = [line[m.end():].strip()] if m else []
        else:
            cur.append(line.strip())
    return out


def stem(w):
    """A word with its plural and tense endings cut (rules, ruled, ruling: rul)."""
    if len(w) > 4 and w.endswith(('ies', 'ied')):
        w = w[:-3] + 'y'
    elif len(w) > 3 and w.endswith('s') and not w.endswith('ss'):
        w = w[:-1]
    for end in ('ing', 'ed'):
        if w.endswith(end) and len(w) - len(end) >= 3:
            w = w[:-len(end)]
            break
    return w[:-1] if len(w) > 3 and w.endswith('e') else w


def contents(text):
    """The content words of a text: lower case, no word of STOPWORDS, endings cut (stem()), n't read as not."""
    return {stem(w) for w in re.findall(r'[a-z0-9]+', re.sub(r"n't\b", ' not', text.lower())) if w not in STOPWORDS}


def repotext(top, root, path, core=False):
    """(<name>, <text>) of a rule file, or None when it is not read: only a file whose real path is inside the
    repository <root> (its real path, open as the folder <top>), or the core card rules, is read. The real path is read
    below <top> with no link followed (nofollow.read(), which refuses a .. part), so a link put in place after the
    realpath is not followed out of the repository. A file outside the repository is named by its file name alone."""
    rel = os.path.relpath(os.path.realpath(path), root)
    raw, name = nofollowread(top, os.fsencode(rel)), rel
    try:
        if raw is None and core:
            with open(path, 'rb') as fh:
                raw, name = fh.read(), os.path.basename(path)
        return None if raw is None else (name, raw.decode('utf-8'))
    except (OSError, UnicodeDecodeError):
        return None


def readrule(top, root, path, core=False):
    """(<name>, [(<paragraph>, <its content words>)]) of a rule file read by repotext(), or None when it is not read."""
    got = repotext(top, root, path, core)
    return None if got is None else (got[0], [(p, contents(p)) for p in paragraphs(got[1])])


def notes(repo, cards, changed, similar):
    """{<n>: <note>} for each card of <cards> ([{n, tier, target, proof, rule}]) whose rule shares <similar> or more of
    its content words with a paragraph or list item of the rule files defenses() reads: the core card rules, the pack's
    card rules and, for a card whose target is an area rule file or whose proof commit (<changed>(<sha>): the files it
    changed) changed a file that fits that file's glob, that area rule file. The share is the rule's words the paragraph
    has, of the rule's words. A RULE-AUDIT card, a card with no rule and a rule of fewer than MINWORDS content words are
    not compared. Cards of another shape are a ValueError."""
    if not isinstance(cards, list) or not all(isinstance(c, dict) and type(c.get('n')) is int for c in cards):
        raise ValueError('the cards are not a list of objects, each with a number n')
    root = os.path.realpath(repo)
    areas, _ = packof(repo)
    globs = {}
    for g, f in areas.items():
        globs.setdefault(f, []).append(g)
    top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        base = [r for r in (readrule(top, root, corerules(), True), readrule(top, root, os.path.join(repo, '.conveyor', 'card-rules.md'))) if r]
        scoped = [(f, gs, readrule(top, root, os.path.join(repo, f))) for f, gs in globs.items()]
    finally:
        os.close(top)
    out = {}
    for c in cards:
        rule = c.get('rule')
        want = contents(rule) if isinstance(rule, str) and c.get('tier') != 'RULE-AUDIT' else set()
        if len(want) < MINWORDS:
            continue
        files = [p for s in c.get('proof') or [] if isinstance(s, str) and re.fullmatch(r'[0-9a-f]{40,64}', s) for p in changed(s)]
        best, share = None, 0.0
        for name, paras in base + [r for f, gs, r in scoped if r and (c.get('target') == f or any(fnmatch.fnmatchcase(p, g) for p in files for g in gs))]:
            for text, got in paras:
                if len(want & got) / len(want) > share:
                    best, share = (name, text), len(want & got) / len(want)
        if best and share >= similar:
            cut = best[1][:100]
            if cut.count('`') % 2:
                # The cut ends inside a code span: end the excerpt before its opening backtick.
                cut = cut[:cut.rindex('`')].rstrip()
            note = f'Similar to a rule you have, in {best[0]}: {cut}'
            out[str(c['n'])] = f'{note} {CHECKNOTE}' if c.get('tier') in CHECKTIERS else note
    return out
