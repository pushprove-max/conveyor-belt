# SPDX-License-Identifier: Apache-2.0
# Under the lock: the next qualifying issue that has no card yet: a follow-up (label conveyor-followup) before any
# other issue, then highest priority first, then oldest. An issue with any card is skipped: an open one is in
# flight or stopped mid-card, a blocked one waits on the owner, who gives it back with `retry`. An issue named in the
# retried file is a retried one: `pick retried` takes only those, and the answer says whether the pick is one
# ("<card> <issue> <true|false>"), because a retried card does not count toward a run's max-cards. A run limited by --only also takes the follow-ups
# filed from the issues it lists, and theirs: the landed lines name them, the whole chain (ups() of DEPS, lib/prompts.sh).
# A follow-up Conveyor filed (its body opens "Follow-up to #N (Conveyor card ...") is taken only once a landed line
# names it. It is filed before its parent lands, and until that landed line is written (or if the parent never
# lands and the follow-up could not be withdrawn) main does not hold the change it is to be built on. Any other
# open conveyor-followup issue, one given the label by hand, has no parent to wait for and is taken like the rest.
# No label but awaiting-deploy holds an issue back (no skip list); it holds every issue back, a follow-up
# too: its code is on main already.
# upnext() is that order as a list, every qualifying issue with no card: pick takes its first, the snapshot shows its
# first ten.
# The control record comes on top of all that. Each such issue gets hold (the record holds it) and rule (the
# rule that excludes it: an area label never built, "follow-ups", its priority, or "the weekly limit guard" while an
# account of the seats the record keeps for it is at the guard (cardheld()); null for none); those are left out
# of the list unless it is asked for whole (`all`, the snapshot's). The issues of the order list come first, in its
# order, then the order above. pick takes nothing at all unless the loop is running (state, above): it is handed the
# reading's percent and the open issues, both asked for before the lock (each may wait on the network, and every
# card's line waits on the lock), and reads the record itself under the lock.
# Dependencies (DEPS above) come on top of that too: each issue gets waits (the open issues it depends on, and
# the open follow-ups filed from them and from theirs, less those whose newest card landed, push on or off) and,
# in the whole list, stuck (it waits, through the chain, on an issue in a cycle: nothing will ever clear it). An issue
# that waits is left out of the list unless it is asked for whole, like a held one. A dependency that is open and not
# landed is waited for whatever keeps it off the belt (held, a label, blocked, building, waiting for a yes). That is the dependency guard of the
# control record, on unless `control dep-guard off`: only then does an issue `control force` names (forced) go into the
# list while it waits; nothing else (a release, the order list, a retry) lets one through.
# Approve before build (SEE above): an issue whose section names a change and that has no approval line gets
# before (unless the control record's rule "visible changes need the owner's yes" is off), and is left out of the list unless it is asked for whole, like a held one.
# The benefit check (BENEFIT, jq: benefitwait) holds an issue for the owner's yes on its benefit: it says no live case
# is known or the gain was not (or never) measured, names no risk it guards against (security, compliance, data loss,
# a silent fallback, fail-loud) and has no yes: a line starting `Benefit approved:` (the approval-line pattern of a
# visible change) with benefitYes (benefityes(), lib/benefit.sh): the account gh is signed in as, or the repository's
# owner, put such a line in the text and saved every version since. A collaborator or member (OPENEDBY's collaborator) can
# write or edit an issue's text, so the line alone is no yes; an issue with no benefitYes stays held. A `Visible change approved:` line is no
# yes to the benefit, and the rule "visible changes need the owner's yes" does not turn it off. The wording and the risk are read from the issue's other lines: a condition in an approval line (`; condition: security staff only`)
# names no risk the issue guards. A risk is named in a part of a sentence (benefitparts: cut at . ; ! ? after benefitpairs puts in place of each code span and quote pair only the risk words it holds (benefitquote; none when the pair holds a denial, benefitcarries: `"No data loss"`, or a risk said to be unaffected, untouched or unchanged, benefitunchanged: `"Security is unchanged"` stays whole, so benefitdenies reads it, but `"prevents data loss and leaves the public API unchanged"` keeps its risk), so no word or mark in a quote cuts, joins, denies or gives a reason, and `data.loss` is no risk; a pair goes on past a line end that is no new block (benefitwrap: one before a label too, as in a code span that wraps before `Retry:`); an ' or ’ between two letters or digits opens or closes none, a mark escaped with a backslash none, a quote mark alone in brackets none), a line end before a blank line, a list item or a heading (its mark then a space, so `*when` is emphasis), a quote, a table row, a code fence, a rule (a line of only three or more `-`, `*` or `_`, so `***when security checks run***` joins) or a label such as `Guards:` or `**Guards:**` (a capital, at most three words, a colon; bold ends at the colon, so `**Security: Check failed**` joins; a plain label only after a line that ends in . ; ! ? or that starts with a label, so wrapped prose such as `Security check failed:` joins), or after a heading line (any other is a space: a sentence
# can wrap; benefitfenced reads the lines inside a code fence (``` or ~~~, after list markers too) as unfenced() in foreman/filing-cause.sh marks them, the one reader of fences (benefitmarked(), lib/benefit.sh, gives each issue whose text says no live case is known that marked text, benefitmarked, and benefitwait holds such an issue without it), so no line there is a heading, label or list item; a blank line there and the opening fence line can each cut a denial from its risk when they end a part, and also when they do not, so benefitwait reads the text both ways (benefitparts(false) joins the whole block into one part, benefitparts(true) ends a part at each of them) and counts a risk as named only when both readings name it (benefitnamed gives the risks a part names, by benefitriskkey, less those after a without, unrelated, ... word, benefitwithout)), "but" (not one before "because", so benefitinside sees the "but because"), a word that starts a condition or a reason (when, if, unless, because, while, whereas, although, though), and
# a comma, "and" or "or", except one before a risk word with only "risk(s)", a "caused/followed/led by" phrase and a phrase that starts with during, in, on, ... (benefitphrase) after it, each of one to five words and no verb (benefitverb; a word it does not list counts as no verb, so when unsure the part joins the denial and the issue stays held: `and data loss during writes increases`); the phrase also takes no guard verb, verb in -ly or word in -ed, except a word in -ed first and before another word (`during failed upgrades`), any word but a verb after a determiner (`a supply`) and a present guard form without -s after a determiner and words that are no plural, only as the last word of the part or before of, during, in, ... or that, which, ... (`during an emergency stop`; in `with a single disk block the release` it is a verb), so `and data loss during upgrades doubled` does not join; then at most a "that" (or which, ...)
# clause with one verb group (helping verbs, benefitaux, and "not", then at most one other verb) that comes first, then only words that are no verb and no during, in, ... (nor a guard verb, benefitguardverb, after that other verb) and at most one last phrase of during, in, ... with its words as in benefitphrase but of any length (`that occurs during upgrades doubled` does not join, `that occurs during upgrades on hosts with slow disks` joins), or that comes after a subject with no verb (nor a guard verb, benefitguardverb, except a present one without -s after a determiner other than "these" or "those", which take a plural, and words that are no plural, benefitplural or benefitirregular: `the quick fix`)
# and has after it only words that are no verb, guard verb, verb in -ly (benefitlyverb) or word in -s (benefitplural) or -ed other than an adverb (benefitadverb), and at most one phrase of during, in, ... (benefitphrase, as above): `and data loss caused by write errors`, `and data loss that can occur during a restart`, `and data loss
# that concurrent writes can cause` and `... can cause overnight` join, `and data loss persists ...`, `and data loss that starts during a restart is possible`, `and data loss that the old write order caused can recur`, `... caused worsens`, `... caused doubled`, `... caused multiply`, `... caused during upgrades doubled`, `... that people stop can recur`, `... that these people stop can recur`, `... that occurs prevents recovery` and `... that occurs during upgrades prevents recovery` do not) that has a risk word (benefitrisk), is not
# under a denial from an earlier part (benefitnamed) and does not deny it. A denial (benefitcarries: a plain one, "without",
# "unrelated", "irrelevant", "independent", "regardless") goes on past "when", "if" and an "or", and past a comma only in a list that ends in "or"; an "and", a "but", a semicolon
# or a word of a reason or a condition of its own (unless, because, while, whereas, although, though) ends it (benefitkind). The denial goes on into such a part only when the part before it
# (benefitinside, with its Markdown emphasis marks * and _ at word edges left out: `**even** while`) ends in a "not" or "never" with no verb (benefitverb) before it, which denies the reason, or in "even" before "while" (`does not touch the cache even while
# security checks run`, `even while security is being checked`) unless the "while" part is one of the two harm shapes of benefitharm: a cause, lead to or result in before a risk word (`even while concurrent writes can cause data loss`), or a risk word that starts the part, with at most "risk(s)" and one phrase of during, in, ... (benefitprep) after it (any number of words, no verb), then only helping verbs and adverbs before occur, happen, recur, arise, persist, exist, possible or likely (`even while data loss during concurrent writes is possible`), each shape with only adverbs and one phrase of during, in, ... (of any length; a possessive, `worker's`, `workers'` or `workers’`, is a word) after it up to the end of the part (benefitharmend: `likely to be checked`, `likely unaffected` and `data loss warnings` are no harm); any other shape keeps the denial, or the part starts with "because" and a "but because" follows (`does not run because A but because B`: A is denied) that no main clause follows (benefitbutclaim: only a comma and a subject pronoun, `but because B, it leaves`, or a pronoun after a bare modal verb (benefitmodal, not a form of "be": `it was you who` is no new claim), `but because it must it logs`, starts a new claim; any other shape keeps A denied, so the issue waits for a yes), or, for a
# part that does not start with "because", has a "that", "which", "who", "whom", "whose" or "where" with no denial after it, so the reason is inside the denied thing;
# a "because" part after such a clause says why the act is denied, unless the sentence has a quote mark that benefitpairs did not pair (benefitquoted), which keeps it inside the denied thing.
# benefitpairs reads only these shapes: a Markdown code span (a run of backticks closed by a run of the same length), a pair of “ ”, of " ", of ‘ ’ or of ' ' (a ' after a letter or digit opens none: it ends a plural possessive, `the workers' restart`; a ' or ’ that no pair took is no quote mark only in that shape, after an "s" and before a space and a word, so benefitquoted does not see it; any other unpaired mark, as in `rejected it’.`, stays a quote mark), an apostrophe between two letters
# or digits (`won't`) and a quote mark alone in brackets (`(")`). Outside code spans a backslash escapes the next character as in JSON (`\\` is a backslash): an escaped mark (`\"`, made \u0004) opens and closes no pair but is a quote mark benefitquoted sees. A "because" inside a pair is gone with the rest of its words.
# benefitnamed marks the start of the "because" part with \u0002 (benefitparts turns \u0001 to \u0003,
# \ue000 and \ue001 in the text into spaces: \u0001 marks a cut, \ue000 a mark that is no quote, \ue001 a quote with no risk word.)
# So `does not affect security or introduce a compliance risk`, `does not alter when security checks run`, `renames
# the option not because security is at risk` and `does not alter the steps that run while security checks are active`
# name none; `runs without a lock and can cause data loss`, `does not retry failed writes because retrying can cause
# data loss`, `does not retry writes that fail because retrying can cause data loss` and `won't because retrying can cause data loss` name one. A part denies its risk (benefitdenies) with: a plain denial (benefitdeny:
# no, not, never, none, nothing, nor, neither, cannot, n't, also in _ emphasis, on both sides of the word, not in a name such as `.metadata_never_index`, `operator.not_`
# or `region_t`) before the risk word; after it with no "that", "which", "who", "whom", "whose" or "where" between (`prevents data loss on disks that never report write errors` names one); after such a clause on a risk that starts the part
# (or follows a, an, any, the, its, this or that and one word), at most two words between, as a verb (benefitverb) and "not" or "never", an "n't" or "cannot" not at once after the "that" (or which, ...) or after
# only adverbs (benefitadverb), nor a "do", "does", "did" or helping verb denial after a subject that is one word of benefitpronoun, or one word of benefitdet (a word that cannot stand alone as a subject: `this`, `these`, `those`, `any` and `his` can, so `that this triggers will not affect caching` keeps the issue held) and one word that is no verb, with two words after it and the second no
# benefitsubject or benefitprep word (the denial is then the clause's own verb: `Data loss on disks that sometimes do not flush worsens` and `that the cache does not flush worsens` name one; a longer subject can hold its own verb, as in `that the worker runs does not affect caching`, so the rule cannot tell whose denial it is and the issue stays held), then only words that are no verb, of any characters (a number cannot be a verb, so `on version 2` keeps the issue held), then at most a "that" (or which, ...) clause of any words (the rule cannot read its verbs, so `on version 2 that is in production` keeps it held too), to the part's end (`The startup security check that runs at boot is not affected by this cache change` names none, `Data loss on disks that do not flush still persists` one); "without", "unrelated", "irrelevant", "independent" or "regardless"
# with a risk word or "risk" after it, unless the words before it end in a guard of a risk: prevents, guards against, `Guards:`, `**Guards:**`, stops, avoids,
# blocks or fixes, then a risk word or a list of them (`data loss and compliance risks`), each with at most one "caused by", "followed by" or "led by" phrase of one or more words after it (`data loss caused by write errors`), then at most one
# phrase that starts with during, in, on, for, from, at, across, after, before, under, within or through and has one or more words
# (`during a retry of a failed write`, `on a worker's restart`), and no "whether", "how" or "why" comes before the guard: in `How this fix prevents data loss caused by write errors seems unclear` and `Whether this fix prevents data loss
# caused by write errors remains unclear without a compliance review` and `It is unclear whether this fix prevents data loss without ...` the guard is a question, not a claim, so its sentence names no risk with no "without" in it too (`How this fix prevents data loss is unclear`, `Verify whether this is correct: Guards: data loss`), unless the sentence has no risk after "without" and a guard comes before the "whether", "how" or "why" (`This fix prevents data loss by changing how the worker prevents data loss` names it; `This change fixes security review typos to explain whether the worker prevents data loss without ... risk` names none). The word denies what follows it, so that guarded risk stays named, and any other risk
# word before it (`security review`, `prevents security review delays`) names none; or "unaffected", "untouched",
# "unchanged", "unrelated" or "irrelevant" said of the risk itself (`Security is unaffected.`, `leaves security
# unchanged`). So `This change is unrelated to security.`, `The security review ended without finding any risk.` and
# `The security review ended without finding any compliance risk.` name none, and `data loss without a crash`, `Without
# a crash, the old write order can still cause data loss.`, `prevents data loss without adding a new security risk`,
# `prevents data loss without adding a new risk`, `prevents data loss during writes without adding a new security risk`
# and `prevents data loss and leaves the public API unchanged` name one. Such an issue gets the rule NOBENEFIT, as the
# run names it; the Board shows it as a rule of Conveyor's own (snapshot.sh), not one of Rules.
BENEFIT='def benefitrisk: "security|compliance|data[- ]loss|silent(ly)? fall[- ]?back|fail[- ]loud";
def benefitaux: "am|is|are|was|were|be|been|being|can|could|may|might|must|will|would|shall|should|do|does|did|has|have|had"; def benefitverb: "\(benefitaux)|stays?|stayed|remains?|remained|happens?|happened|occurs?|occurred|follows?|followed|results?|resulted|leads?|led|causes?|caused|becomes?|became|gets?|got|goes|went|comes?|came|persists?|persisted|continues?|continued|starts?|started|begins?|began|exists?|existed|appears?|appeared|arises?|arose|recurs?|recurred"; def benefitguardnow: "prevents?|avoids?|guards?|stops?|blocks?|fix(es)?"; def benefitguardverb: "\(benefitguardnow)|prevented|avoided|guarded|stopped|blocked|fixed"; def benefitlyverb: "(appl|compl|impl|multipl|repl|rel|suppl|all|rall|tall|bull|fl)(y|ies|ied)"; def benefitplural: "[a-z0-9-]*[abcdefghjklmnopqrtvwxyz]s"; def benefitirregular: "people|men|women|children";
def benefitcond: "when|if|unless|because|while|whereas|although|though"; def benefitprep: "during|in|on|for|from|at|across|after|before|under|within|through"; def benefitdet: "a|an|the|its|their|our|your|her|my"; def benefitpronoun: "we|it|they|you|he|she|i"; def benefitsubject: "\(benefitdet)|any|this|these|those|his|\(benefitpronoun)"; def benefitadverb: "sometimes|often|still|always|ever|also|just|seldom|already|today|tonight|tomorrow|yesterday|now|again|later|soon|yet|too|anyway|afterwards|nowadays|perhaps|besides|overseas|indoors|outdoors|(?!(\(benefitlyverb))\\b)[a-z]+ly"; def benefitphrasehead: "\\s+(\(benefitprep))(\\s+(?!(\(benefitverb))\\b)[a-z]+ed(?=\\s+[a-z0-9-]))?"; def benefitphraseword: "\\s+(\(benefitdet))(\\s+(?!((\(benefitverb)|\(benefitguardverb))\\b|(\(benefitplural)|\(benefitirregular))\\b))[a-z0-9-]+)*\\s+(?![a-z]+s\\b)(\(benefitguardnow))\\b(?=\\s*$|\\s+(\(benefitprep)|of|that|which|who|whom|whose|where)\\b)|\\s+(\(benefitdet))\\s+(?!((\(benefitverb))\\b|(?![a-z]+s\\b)(\(benefitguardnow))\\b))[a-z0-9-]+|\\s+(?!((\(benefitverb)|\(benefitguardverb)|\(benefitlyverb))\\b|[a-z]+ed\\b))[a-z0-9-]+"; def benefitphrase: "\(benefitphrasehead)(\(benefitphraseword)){1,5}";
def benefittext: [.body // "" | splits("\r?\n") | select(test("^(Visible change|Benefit) approved:") | not)] | join("\n") | gsub("[\u0000-\u0003]"; " "); def benefitlive: test("no live cases? (is |are |was |were )?known|\\b(not|never) (been )?measured"; "i");
def benefitfenced($split): split("\n") | map(if startswith("\u0002") then .[1:] + (if $split then "\n" else "" end) elif $split and test("^\u0001[ \\t]*$") then .[1:] else . end) | join("\n");
def benefitdeny: "(^|[^[:alnum:]_])(_+(no|not|never|none|nothing|nor|neither|cannot)_+|(no|not|never|none|nothing|nor|neither|cannot))($|[^[:alnum:]_])|n[^[:alnum:][:space:]_]t_*($|[^[:alnum:]_])";
def benefitwithout: "\\b(without|unrelated|irrelevant|independent|regardless)\\b"; def benefitcarries: test(benefitdeny; "i") or test(benefitwithout; "i");
def benefitunchanged: test("(\(benefitrisk))(\\s+[a-z]+){0,3}\\s+(is|are|was|were|stays?|stayed|remains?|remained|(can|could|may|might|must|will|would|shall|should)\\s+(be|stay|remain))\\s+([a-z]+\\s+)?(unaffected|untouched|unchanged|unrelated|irrelevant)\\b"; "i") or test("\\b(leaves?|keeps?)\\s+((the|its)\\s+)?(\(benefitrisk))(\\s+[a-z]+){0,3}\\s+(unaffected|untouched|unchanged)\\b"; "i");
def benefitquote: [.c | if benefitcarries or benefitunchanged then empty else match(benefitrisk; "gi").string end] | if length > 0 then " \(join(" ")) " else " \ue001 " end;
def benefitblock: "\n|$|([-*+]|[0-9]+[.)]|#{1,6})([ \\t]|$)|[>|]|```|~~~|(-{3,}|\\*{3,}|_{3,})[ \\t]*(\n|$)"; def benefitwrap: "\n(?![ \\t]*(\(benefitblock)))"; def benefitword: "[A-Z][[:alpha:]-]*( [[:alpha:]-]+){0,2}"; def benefitlabel: "\(benefitword):|\\*\\*\(benefitword):\\*\\*";
def benefitpairs: gsub("(?<c>(?<!`)(?<t>`+)(?!`)([^\n]|\(benefitwrap))*?(?<!`)\\k<t>(?!`))"; benefitquote) | gsub("\\\\(?<e>.)"; if (.e | explode[0] | IN(34, 39, 8216, 8217, 8220, 8221)) then ([4] | implode) else .e end)
    | gsub("(?<=[\\(\\[])[\"\u0027\u201c\u201d\u2018\u2019](?=[\\)\\]])"; "\ue000") | gsub("(?<=[[:alnum:]])[\u0027\u2019](?=[[:alnum:]])"; "\ue000")
    | reduce (["\u201c", "\u201d"], ["\"", "\""], ["\u2018", "\u2019"], ["\u0027", "\u0027"]) as [$o, $e] (.; gsub("\(if $o | explode == [39] then "(?<![[:alnum:]])" else "" end)(?<c>\($o)([^\($o)\($e)\n]|\(benefitwrap))*\($e))"; benefitquote))
    | gsub("(?<=[sS])[\\x{27}\\x{2019}](?=[ \\t]+[[:alpha:]])";"");
def benefitparts($split): benefitfenced($split) | gsub("(?<h>(^|\n)[ \\t]*#{1,6}([ \\t][^\n]*)?)(?=\n)"; "\(.h)\n") | gsub("(?<l>(^|\n)[ \\t]*(\(benefitlabel))[^\n]*)(?=\n[ \\t]*(\(benefitlabel)))"; "\(.l)\n") | gsub("\n(?![ \\t]*(\(benefitblock)|\\*\\*\(benefitword):\\*\\*))(?:(?<![.;!?]\n)|(?![ \\t]*\(benefitword):))"; " ") | gsub("\u0001"; "") | benefitpairs | splits("[.;!?\n]|\\bbut\\b(?!\\s+because\\b)"; "i")
    | reduce (gsub("(?<s>\\b(\(benefitcond))\\b|,|\\b(and|or)\\b)"; "\u0001\(.s)"; "i") | splits("\u0001")) as $s ([];
        if length > 0 and ($s | test("^\\s*(,|\\b(and|or)\\b)\\s*(nor\\s+)?((a|an|any|the|its)\\s+)?(\(benefitrisk))(\\s+risks?)?(\\s+(caused|followed|led)\\s+by(\\s+(?!(\(benefitverb))\\b)[a-z0-9-]+){1,5})?(\(benefitphrase))?(\\s+(that|which|who|whom|whose|where)((\\s+((\(benefitaux)|not|never|cannot)\\b|\\s+[a-z]+n[^[:alnum:][:space:]_]t\\b))*((\\s+(?!(\(benefitaux))\\b)(\(benefitverb))\\b)(\\s+(?!(\(benefitverb)|\(benefitguardverb)|\(benefitprep))\\b)[a-z0-9-]+)*|(\\s+(?!(\(benefitverb)|\(benefitprep))\\b)[a-z0-9-]+)*)(\(benefitphrasehead)(\(benefitphraseword))+)?|(\\s+(\(benefitdet)|this|any|his)\\b(\\s+(?!((\(benefitverb)|\(benefitguardverb)|not|never|cannot)\\b|[a-z]+n[^[:alnum:][:space:]_]t\\b|(\(benefitplural)|\(benefitirregular))\\b))[a-z0-9-]+)*\\s+(?![a-z]+s\\b)(\(benefitguardnow))\\b|\\s+(?!((\(benefitverb)|\(benefitguardverb)|not|never|cannot)\\b|[a-z]+n[^[:alnum:][:space:]_]t\\b))[a-z0-9-]+)+((\\s+((\(benefitaux)|not|never|cannot)\\b|\\s+[a-z]+n[^[:alnum:][:space:]_]t\\b))+(\\s+(?!(\(benefitaux))\\b)(\(benefitverb))\\b)?|\\s+(?!(\(benefitaux))\\b)(\(benefitverb))\\b)(\\s+(?!((\(benefitverb)|\(benefitguardverb)|\(benefitlyverb)|not|never|cannot)\\b|[a-z]+n[^[:alnum:][:space:]_]t\\b|(?!(\(benefitadverb))\\b)(\(benefitplural)|[a-z]+ed)\\b))[a-z0-9-]+)*(\(benefitphrase))?))?\\s*$"; "i"))
        then if length > 1 and (.[-1] | test("^\\s*,\\s*$")) then .[-1] as $c | .[:-1] | .[-1] += ($c + $s) else .[-1] += $s end else . + [$s] end);
def benefitguardhead: "\\b((\(benefitguardnow))|guards?(\\s+against|:(\\*\\*)?))\\s+((a|an|any|the|its)\\s+)?(\(benefitrisk))"; def benefitguard: "\(benefitguardhead)(\\s+risks?)?(\\s+(caused|followed|led)\\s+by(\\s+[a-z0-9-]+([a-z0-9-]+)*)+)?((\\s*,\\s*|\\s*,?\\s+(and|or)\\s+)((a|an|any|the|its)\\s+)?(\(benefitrisk))(\\s+risks?)?(\\s+(caused|followed|led)\\s+by(\\s+[a-z0-9-]+([a-z0-9-]+)*)+)?)*(\\s+(\(benefitprep))(\\s+[a-z0-9-]+([a-z0-9-]+)*)+)?\\s*$"; def benefitdenies: test("(\(benefitdeny)).*(\(benefitrisk))"; "i")
    or test("(\(benefitrisk))((?!\\b(that|which|who|whom|whose|where)\\b).)*(\(benefitdeny))"; "i")
    or test("^\\s*((,|\\b(and|or|\(benefitcond))\\b)\\s*)?((a|an|any|the|its|this|that)\\s+([a-z-]+\\s+)?)?(\(benefitrisk))(\\s+[a-z]+){0,2}\\s+(that|which|who|whom|whose|where)\\b(?!(\\s+(\(benefitadverb))\\b)*\\s+(((\(benefitverb))\\s+(not|never)|[a-z]+n[^[:alnum:][:space:]_]t|cannot)\\b))(?!\\s+((\(benefitdet))\\s+(?!((\(benefitverb)|not|never|cannot)\\b|[a-z]+n[^[:alnum:][:space:]_]t\\b))[a-z-]+|(\(benefitpronoun)))\\s+((do|does|did|can|could|will|would|may|might|must|shall|should)\\s+(not|never)|(?!(is|are|was|were|has|have|had)n)[a-z]+n[^[:alnum:][:space:]_]t|cannot)\\s+[a-z-]+\\s+(?!(\(benefitsubject)|\(benefitprep))\\b)[a-z-]+).*\\s(?!(that|which|who|whom|whose|where)\\b)[a-z-]+\\s+(((\(benefitverb))\\s+(not|never)|[a-z]+n[^[:alnum:][:space:]_]t|cannot)\\b)(\\s+(?!(\(benefitverb))\\b)\\S+)*(\\s+(that|which|who|whom|whose|where)\\b.*)?\\s*$"; "i")
    or ([splits(benefitwithout; "i")] as $w | if ($w[1:] | join(" ") | test("(\(benefitrisk))|\\brisks?\\b"; "i"))
      then $w[0] | test("^((?!\\b(whether|how|why)\\b).)*\(benefitguard)"; "i") | not
      else $w[0] | test("^((?!\(benefitguardhead)).)*\\b(whether|how|why)\\b.*\(benefitguardhead)"; "i") end)
    or benefitunchanged;
def benefitkind: sub("^\\s+"; "") | if startswith(",") then "comma" elif test("^and\\b"; "i") then "and" elif test("^or\\b"; "i") then "or" elif test("^(unless|because|while|whereas|although|though)\\b"; "i") then "reason" else "other" end;
def benefitquoted: test("[`\"\u0027\u201c\u201d\u2018\u2019\u0004]"); def benefitmodal: "can|could|may|might|must|will|would|shall|should"; def benefitbutclaim: benefitpronoun as $p | "[^,]*,\\s*(\($p))\\b|\\s*(\($p))\\s+(\(benefitmodal))\\s+(\($p))\\b";
def benefitharmend: "\\b(\\s+(\(benefitadverb))\\b)*(\(benefitphrasehead)(\(benefitphraseword))+)?[^[:alnum:]]*$"; def benefitharm: "^\\s*while\\b.*\\b(causes?|caused|causing|leads?\\s+to|led\\s+to|results?\\s+in|resulted\\s+in)\\s+((a|an|any|the|its)\\s+)?(\(benefitrisk))(\\s+risks?)?\(benefitharmend)|^\\s*while\\s+((a|an|any|the|its)\\s+)?(\(benefitrisk))(\\s+risks?)?(\\s+(\(benefitprep))(\\s+(?!(\(benefitverb))\\b)[a-z0-9-]+)+)?(\\s+(\(benefitaux)|\(benefitadverb)))*\\s+(occur(s|red)?|happen(s|ed)?|recur(s|red)?|arises?|arose|persist(s|ed)?|exists?|possible|likely)\(benefitharmend)"; def benefitinside($r; $s): gsub("(?<![[:alnum:]])[*_]+|[*_]+(?![[:alnum:]])"; "") | (test("\\b(not|never)\\s*$"; "i") and (test("\\b(\(benefitverb))\\s+(not|never)\\s*$"; "i") | not)) or ($s | test("\u0002\\s*because\\b((?!\\bbecause\\b).)*\\bbut\\s+because\\b(?!\(benefitbutclaim))"; "i")) or (($r | test("^\\s*while\\b"; "i") and (gsub("[\\x{e000}\\x{2019}]|(?<=[sS])\\x{27}(?![[:alnum:]])"; "") | test(benefitharm; "i") | not)) and test("\\beven\\s*$"; "i"))
    or ((($r | test("^\\s*because\\b"; "i") | not) or ($s | benefitquoted)) and test("\\b(that|which|who|whom|whose|where)\\b((?!(\(benefitdeny))).)*$"; "i"));
def benefitriskkey: ascii_downcase | gsub("[^a-z]"; "") | sub("^silently"; "silent"); def benefitnamed: [.[] | {t: ., k: benefitkind}] as $p
    | reduce range($p | length) as $i ({carry: false, named: []};
        (.carry and $p[$i].k != "and"
          and ($p[$i].k != "reason" or ($p[$i - 1].t | benefitinside($p[$i].t; ($p[:$i] | map(.t) | join("")) + "\u0002" + ($p[$i:] | map(.t) | join("")))))
          and ($p[$i].k != "comma" or ([$p[$i + 1:][] | .k | select(. != "comma")] | .[0]) == "or")) as $c
        | .named += (if ($c | not) and ($p[$i].t | test(benefitrisk; "i") and (benefitdenies | not)) then [$p[$i].t | [splits(benefitwithout; "i")] as $w | if ($w[1:] | join(" ") | test("(\(benefitrisk))|\\brisks?\\b"; "i")) then $w[0] | match(benefitguard; "i").string else $w[0] end | match(benefitrisk; "gi").string | benefitriskkey] else [] end)
        | .carry = ($c or ($p[$i].t | benefitcarries)))
    | .named;
def benefitwait: [.body // "" | splits("\r?\n")] as $l | (benefittext | benefitlive)
    and (.benefitmarked as $b | ($b | type) != "string" or ([$b | benefitparts(false) | benefitnamed[]] as $j | [$b | benefitparts(true) | benefitnamed[] | select(IN($j[]))] | length == 0))
    and ((.benefitYes == true and ($l | any(.[]; startswith("Benefit approved:")))) | not);'
NOBENEFIT='no live benefit: the issue says no live case is known or the gain was not measured, and names no risk it guards against; a line starting "Benefit approved:" releases it only when the repository owner or the GitHub account of Conveyor added that line'
# A run limited by --only that finds nothing to pick hears `wait` when an issue of its list is held, waits or
# waits for approval before its build (or for the owner's yes on its benefit, NOBENEFIT), and is not excluded or
# stuck: the run goes on polling for
# it instead of ending (a held one is neither landed, closed nor blocked: it is built once released).
# The weekly or monthly test-speed survey's card (lib/survey.sh) measures while the machine is quiet: its issue (titled
# "Test-speed survey, ...") gets the rule "the survey hour" outside the pack's test.surveyHour, local time
# (CONVEYOR_NOW when set), so it is picked only in that hour, on whichever day the loop has room for it then.
# UPREC and UPOLD, when set (the snapshot's), name files of what health reads of the card records and of the retried
# lines (HEALTHLINE, lib/views.sh: every field the order below reads), from their kept summaries: the snapshot then
# reads only the lines past them, not every line of the records each time (#398).
upnext() { # <open issues json> [retried] [all] [the control record, when the caller has read it]
  local k
  # pick() reads the queue once a pass, its plan outside the records' lock and its commit under it (UPKEPT, its list, and UPKEY, upkey() of the call it answers, lib/pickplan.sh: pickread(), below):
  # its own pick and lanequeue() ask with the same issues and mode, and get that list. Another call reads the queue.
  upkey k "$@"; if [ -n "${UPKEPT:-}" ] && [ "${UPKEY:-}" = "$k" ]; then printf '%s\n' "$UPKEPT"; return 0; fi
  upread "$@"
}
# upnext()'s reading of the queue, every time it is called. jq's status 3 is a compile error: upnext.jq does not fit the defs given with it (the file is read at the loop's commit, jqran(), lib/paths.sh, so a new commit's file no longer meets old defs: #2645); said in one line, and marked for the loop's turn (PICKJQ, run()), which restarts on the new code at once when its code is stale (turnbroke(), lib/run.sh).
upread() { # <open issues json> [retried] [all] [the control record, when the caller has read it]
  local c=${4:-} sh cards old gd n tsv e rc prog is
  # While the release limit is on (RELONLY, set by pick(), overlap() and drypick() from rellimit()), only that release's issues:
  # filtered here, so the same-file check judges the issue the pick then takes.
  if [ -n "${RELONLY:-}" ]; then tsv=$(RELONLY='' upnext "$@") && jq -c --argjson rel "$RELONLY" 'map(select(.number | IN($rel.issues[])))' <<<"$tsv"; return; fi
  [ -n "$c" ] || c=$(ctl) || return 1
  jqran prog upnext.jq && packget test.surveyHour sh && is=$(benefitmarked "$1") || return 1 # is: the issues as benefitwait reads them (lib/benefit.sh); prog: upnext.jq of the loop's commit, which fitsits defs below (lib/paths.sh)
  # The open issues whose own seats' accounts are at the guard: the pick, the same-file check, the dry pick and the
  # Board's order all leave them out, so none of them names an issue the loop will not start.
  # None held starts no jq to write the empty list (#1542). The list goes to jq as a file, not an argument: a big list
  # (bodies included) is over the argument limit, and a jq that does not start must stop the pick, not read as none held.
  gd=$(jq -r --slurpfile i <(printf '%s' "$1") 'select(.guard != null) | .cards // {} | keys[] | select(tonumber? | IN($i[0][].number))' <<<"$c" \
    | while read -r n; do ! cardheld "$c" "$n" || echo "$n"; done) || return 1
  [ -z "$gd" ] && gd='[]' || gd=$(jq -cs . <<<"$gd") || return 1
  # Read first, one after the other: a read that fails stops the pick (a process substitution's failure is not
  # passed back, and jq would read no cards at all, so every issue with a card would be picked again).
  if [ -n "${UPREC:-}" ]; then cards=$(<"$UPREC") && old=$(<"$UPOLD") || return 1
  else cards=$(recs) && old=$(olds) || return 1; fi
  # Each card of the landed list (landedall(), lib/records.sh) as its landed line, and the end lines of the ended list
  # (endedrecs()): their lines went to the archive, and their issues are still taken, landed or shut. They go before the
  # live lines, as older cards: an issue's newest card is a live one (landed(), DEPS; the issues filing slices).
  tsv=$(landedall) && e=$(endedrecs) || return 1
  [ -z "$e" ] || cards=$e$'\n'$cards
  [ -z "$tsv" ] || cards=$(jq -cR 'split("\t") | select(length >= 2 and (.[1] | test("^[0-9]+$")))
    | {card: .[0], issue: (.[1] | tonumber), step: "landed", sha: (.[2] // ""), time: (.[3] // "")}' <<<"$tsv")$'\n'$cards || return 1
  jq -c --slurpfile cards <(printf '%s' "$cards") --slurpfile retried <(printf '%s' "$old") --arg mode "${2:-}" --arg built "$BUILT" --argjson only "${ONLY:-null}" --argjson sh "$sh" \
    --argjson ctl "$c" --argjson ow "${PACKOWNERS:-[]}" --arg all "${3:-}" --arg fu "$FOLLOWUP" --argjson prio "$PRIOS" --arg area "$AREA" --argjson np "$NONPRODUCT" --argjson guarded "$gd" --arg nobenefit "$NOBENEFIT" \
    --arg shut "$SHUT" --arg own "$OWNSHUT" --arg eng "$ENGSHUT" "$DEPS$SEE$BENEFIT$LEVEL$OPENEDBY def tadone: $TADONE; ($prog"$'\n'") | map(del(.benefitmarked))" <<<"$is" || { rc=$?; [ "$rc" != 3 ] || { echo "conveyor: the pick's program $CODE/jq/upnext.jq does not compile on this loop's commit ${RAN:-(not known)}" >&2; [ -z "${PICKJQ:-}" ] || : > "$PICKJQ"; }; return "$rc"; }
}
# One Conveyor per machine (docs/setup.md, Run): the machine's settings are the host file's, over every project's loop.
# cap is the most cards building, reviewing or testing at once on this machine across every project (each project's
# own cap, its control record's, is its most at once on top); mode "pause" pauses every project (room()). Unset, each
# sets nothing: only the projects' own caps apply. Cards already running are never stopped by either.
# MACH holds, under MACH/lock, one file per project loop that asked (MACH/slots/<project>.json, a folder of their own,
# so no project's name takes the machine loop's own file, MACH/loop.json): {pid, started, running, wants, last}: its cards
# running at its last turn (or since, one more for each card granted), whether a card of it waits for a slot, and its
# place in the round-robin (last: the machine's count of slots granted when it last got one; MACH/seq is that count).
# A file whose loop is gone counts for nothing once no card of it runs (run: its project's run lock, which they hold). RUNNING is the loop's count of its cards running at this turn, set by
# run() before a pick; a pick outside a loop (none) never asks. A card a card on the belt waits on (urgent()), and a
# main-red fix (redfix()), go past their project's cap, never past the machine's.
MACH=${HOST%/*}/machine; MSLOT=$MACH/slots/$RTAG.json; RUNNING=''
# The restart's marker (machinerestart(), lib/machine.sh): {pid, started, since} of the machine-restart that waits for
# every project's cards to end. While that process lives, no project starts a new card (roomed()); one left by a
# machine-restart that was killed holds nothing. restarting prints the marker's pid when it holds.
RESTARTF=$MACH/restart.json
restarting() {
  local p t; [ -s "$RESTARTF" ] || return 1
  IFS=$'\t' read -r p t <<<"$(jq -r '[.pid, .started] | map(tostring) | join("\t")' "$RESTARTF" 2>/dev/null)" && p_alive "$p" "$t" && echo "$p"
}
ROOMF=${STATE%/*}/room.json # the card held back by the machine, while one is: {issue, reason, since}
# A host file that is there and does not read as one object is {unread: true}: the machine's cap and pause are
# not known, so no new card starts until it reads (roomed()). No host file (nohost(): a link that leads nowhere is
# a host file that does not read) sets nothing. Its dayUsd over 0 (the all-projects limit) is named for the Board.
mhost() {
  ! nohost || return 0
  local h; h=$(jq -cs 'if length != 1 or (.[0] | type) != "object" then {unread: true} else .[0]
    | {cap: (.cap | if type == "number" and . >= 1 then floor else null end), paused: (.mode == "pause")} + (.dayUsd | if type == "number" and . > 0 then {dayUsd: .} else {} end)
    | select(.cap != null or .paused or .dayUsd != null) end' "$HOST" 2>/dev/null) && echo "$h" || echo '{"unread":true}' # jq prints for no input, then fails
}
# <running> <wants> [<last>]: this loop's slot file, written under the machine lock; last is kept unless given.
slotput() {
  local l=${3:-}; [ -n "$l" ] || l=$(jq -r '.last // 0' "$MSLOT" 2>/dev/null) || l=0
  jq -cn --argjson p "$$" --arg t "$(p_started $$)" --argjson r "$1" --argjson w "$2" --argjson l "${l:-0}" --arg u "$STATE.run" \
    '{pid: $p, started: $t, running: $r, wants: $w, last: $l, run: $u}' > "$MSLOT.new" && mv -f "$MSLOT.new" "$MSLOT"
}
mlocked() { mkdir -p "$MACH/slots" && ( flock -w 30 4 || exit 1; "$@" ) 4>>"$MACH/lock"; }
# The loop's turn: its cards running now, and no card waiting for a slot when it does not ask for one (asking empty).
slotturn() { # <running> [asking]
  ! nohost || { rm -f "$MSLOT" "$ROOMF"; return 0; }
  [ -n "${2:-}" ] || rm -f "$ROOMF"
  mlocked slotput "$1" "$([ -n "${2:-}" ] && jq -r '.wants // false' "$MSLOT" 2>/dev/null || echo false)"
}
# The machine's yes to one more card of this project, for <issue>: 0 and its slot taken, or 1 with why on stdout
# (kept in ROOMF for health and the Board). The order: the machine paused, a restart that waits (restarting()), the cap, then the turn: among the
# projects with a card waiting for a slot, the one that got its last slot longest ago goes first. No host file holds
# nothing back.
room() { # <issue>
  local h; [ -n "$RUNNING" ] && ! nohost || { rm -f "$ROOMF"; return 0; }
  h=$(mhost); [ -n "$h" ] || h='{"cap":null,"paused":false}'
  # The machine's lock not taken: no gate was read, so no card starts.
  local why; why=$(mlocked roomed "$h") || why=${why:-"waiting for a machine slot: the machine's lock could not be taken"}
  if [ -z "$why" ]; then rm -f "$ROOMF"; return 0; fi
  jq -cn --argjson n "$1" --arg r "$why" --slurpfile o <(cat "$ROOMF" 2>/dev/null) \
    '{issue: $n, reason: $r, since: (($o[0] // {}) | if .issue == $n then .since else null end // (now | todate))}' > "$ROOMF.new" 2>/dev/null && mv -f "$ROOMF.new" "$ROOMF"
  echo "$why"; return 1
}
roomed() { # <machine settings>; under the machine lock: prints why not, else takes the slot
  local h=$1 r why='' used s p t mine f c
  if [ "$(jq -r .unread <<<"$h")" = true ]; then why="waiting for a machine slot: the host file could not be read, so the machine's cap and pause are not known"
  elif [ "$(jq -r .paused <<<"$h")" = true ]; then why="the machine's Conveyor is paused (the host file's mode)"
  elif restarting >/dev/null; then why="the machine's Conveyor restarts once every project's cards are done (conveyor.sh machine-restart): no new card starts until then"
  fi
  c=$(jq -r .cap <<<"$h")
  if [ -z "$why" ] && [ "$c" != null ]; then
    # The other loops alive: "<running> <wants> <last> <name>" each. A loop gone whose cards still run (each holds its
    # project's run lock, run() says why) keeps its slots until they end, and no card of it waits.
    s=$(for f in "$MACH"/slots/*.json; do
      [ -f "$f" ] && [ "$f" != "$MSLOT" ] || continue
      # Split on \037, not a tab: read joins tabs around an empty field, and a file a killed loop's last write left
      # with no start time ("started": "") gave its run lock as empty, so its cards still running were not counted.
      IFS=$'\037' read -r p t r w l u <<<"$(jq -r '[.pid, .started, .running, .wants, .last, .run] | map(if . == null then "" else tostring end) | join("\u001f")' "$f" 2>/dev/null)" || continue
      [ -n "$p" ] || continue
      p_alive "$p" "$t" || { w=false; [ -n "$u" ] && [ -e "$u" ] && ! ( flock -n 5 ) 5>>"$u"; } 2>/dev/null || continue
      f=${f##*/}; echo "$r $w $l ${f%.json}"
    done)
    used=$(( RUNNING + $(awk '{s += $1} END {print s + 0}' <<<"$s") ))
    mine=$(jq -r '.last // 0' "$MSLOT" 2>/dev/null) || mine=0; mine=${mine:-0}; t=${MSLOT##*/}; t=${t%.json}
    if [ "$used" -ge "$c" ]; then why="waiting for a machine slot: $used of the machine cap $c in use"
    else
      p=$(awk -v m="$mine" -v t="$t" '$2 == "true" && ($3 < m || ($3 == m && $4 < t)) {print $4; exit}' < <(sort -n -k3 <<<"$s"))
      [ -z "$p" ] || why="waiting for a machine slot: $p got its last slot before this project and goes first"
    fi
  fi
  if [ -n "$why" ]; then slotput "$RUNNING" true; echo "$why"; return 0; fi
  s=$(( $(cat "$MACH/seq" 2>/dev/null || echo 0) + 1 )); echo "$s" > "$MACH/seq"
  slotput "$((RUNNING + 1))" false "$s"
}
# Whether the card of issue <n> is held by the guard on the seats the record keeps for that issue (`control card`):
# an account they use (SEATCARD=<n> guardread, from its newest reading: the loop asked for it before the lock) is at
# the guard. Only that issue's card waits (upnext()'s rule "the weekly limit guard"); the queue goes on. An issue with
# no seats of its own is never held here:
# the loop's guard reads the project's seats.
cardheld() { # <control record> <issue>
  jq -e --arg n "$2" '.guard != null and (.cards // {} | has($n))' <<<"${1:-null}" >/dev/null 2>&1 || return 1
  [ "$(state "$1" "$(SEATCARD=$2 guardread "$1" | jq -r '.pct // empty')")" = "paused by guard" ]
}
# With the cap reached and no commit from run.sh redfix(): the test files the loop's own cards that wait for main (live
# mainWait, its cases `<file>: <name>` or a file) fail on, as a json list, when a card with no GitHub issue about one of
# them (a Tests page card in $TACARDS, the fix a Foreman files for main) is released and not picked: the loop picks it
# (testpick() reads REDFILES) in the slot beyond the cap, as for redfix() (issue 1813: four cards waited for main, its
# fix card for a slot). Nothing when there is none, when such a card of the loop's own in progress does not wait for main
# itself (one at a time), or with --only.
redtests() { # <the loop's own cards in progress, card ids one a line>
  [ -z "${ONLY:-}" ] && [ -s "$TACARDS" ] || return 0
  # Not picked is as testpick() reads it: no card yet, or a card given back (retry() moved its lines out: no line in the
  # card records or the ended list). Those lines unread: only an entry with no card, as testpick() then takes only those.
  local had h=true; had=$(stdb ask issue cards 0 && echo && endedrecs) || { had=''; h=false; }
  jq -c --slurpfile lv <(live) --rawfile had <(printf '%s' "$had") --argjson h "$h" --argjson own "$(jq -Rsc '[splits("\n") | select(. != "")]' <<<"$1")" '([$own[] | $lv[0][.].mainWait.cases[]? | strings
    | (index(": ") as $i | if $i then .[:$i] else . end)] | unique) as $f | select($f != []) | [.cards[]? | objects | select(.file | strings | IN($f[]))] as $tc
    | ([$had | splits("\n") | fromjson? | objects | .card | strings] | INDEX(.)) as $lines
    | select(all($tc[] | .card | strings | select(IN($own[])); $lv[0][.].mainWait? != null))
    | select(any($tc[]; (.held | not) and (.card == null or ($h and (.card | strings | $lines[.] == null))))) | $f' "$TACARDS" 2>/dev/null
}
# The release limit (docs/releases.md): while a release run is under way (its record, $CARDS/release/run.json, has not
# ended, or makes its coverage map, coverage: "running", and its process runs conveyor.sh) or a red one waits on a fix
# card that is still open, pick takes only that release's fix issues and fix cards and their review follow-ups (the
# follow-ups the card records name, live or in the ended list, and the review follow-up cards with no GitHub issue, by
# the follow-up label, that follow up one of them or depend on its card; and the GitHub sub-issues of an issue among
# them, as upnext() never takes the parent itself), at any depth, after the main-red fix card, which it always takes.
# Prints {issues, cards}: the issues and card ids pick may take (none while a run is under way, also between the
# release-prep and the release of one `release-run`, while it holds the release hold, and while a red one whose fixes
# have all landed or closed waits to run again: until its record says restarted or waitStopped);
# nothing while the limit is off: no release, a run that ended or was stopped (`release-run stop`), or a record that
# does not read. Whether a fix is open is read now (relfixlist(), lib/fulltest.sh), from the open issues the pick was
# given, the Tests page's cards and the card records: a fix filed since relfixes() last wrote the record's fixes holds
# the queue at once, and an open issue or a card that no longer says `Release fix: <version>` is no fix at once. An
# issue the control record holds (held, with adopted()'s holds: one an outsider opened) cannot start, so it never turns
# the limit on: else anyone could hold the whole queue by filing an issue that says `Release fix: <version>`. An
# issue the owner released is read with the text of the yes (relfixtexts(), lib/relfix.sh). The
# record's fixes add only the fixes not read now (a landed fix closed on GitHub), for their follow-ups; those not read in the last IDLE seconds (fixesRead) are read first (`relfixes record`), as `run` never
# reads them, and read again when the limit would go off just after a pick that saw an open fix. A read that fails stops the pick. The loop log says why each time the limit changes (the last reason is
# in RELLIMITF). A card on the belt is never stopped. A dry pick (DRYPICK) reads only: no `relfixes record`, no log.
RELLIMITF=${STATE%/*}/release-limit.txt
# Whether a release run is under way: a process of it holds the release lock (CARDS/release/lock), which release-run
# takes before its release-prep and keeps to the end of its release (releasego(), commands/release-prep.sh).
relunder() { [ -e "$CARDS/release/lock" ] && ! ( flock -n 9 ) 9>>"$CARDS/release/lock" 2>/dev/null; }
# The loop's code is stale and it would restart on the new commit (turncount(), lib/run.sh), but a release run is under
# way: it waits for the run's end, as a restart can end the run's processes with the loop's and the run is lost
# (issue 1868). True while it waits; said once a wait, when it begins.
RELWAITED=''
relwait() {
  relunder || { RELWAITED=''; return 1; }
  [ -n "$RELWAITED" ] || { RELWAITED=1; echo "conveyor: the loop's code is stale, but a release run is under way: the loop goes on on its code, and restarts on the new code once the run ends$([ -z "$FOLLOW" ] || [ "$SECONDS" -ge "$RESTARTGAP" ] || echo " and it has run $RESTARTGAP seconds")" >&2; } # RESTARTGAP: a loop from its checkout (turnopen(), lib/run.sh)
}
# <the record's pid>: the record of a release run whose process is gone, with no end written (killed with the loop
# that ran it, or by the system), is written as ended: stopped, ended now, with why in its reasons, as releasestop()
# writes a stop. Only holding the release lock, so no run is under way, and only while the record is still of that
# pid, so a run started since keeps its own. A record whose end was written before its coverage map loses the map's
# mark, and its state is the one that end holds (endState). Fails when the lock or the record cannot be written.
relgone() {
  local lk f=$CARDS/release/run.json rc=0
  { exec {lk}>>"$CARDS/release/lock"; } 2>/dev/null || return 1
  if flock -n "$lk"; then
    jq -c --arg p "$1" 'if (.pid // "" | tostring) != $p then . elif .ended != null then .state = (.endState // .state) | del(.coverage, .endState)
      else . + (.counts // {}) | del(.counts, .coverage) | .state = "stopped" | .ended = (now | todate)
        | .reasons = ((.reasons // []) + ["its process ended before it wrote its end: the run was lost, and must start again"]) end' "$f" > "$f.new" 2>/dev/null \
      && mv -f "$f.new" "$f" || { rm -f "$f.new"; rc=1; }
  fi
  exec {lk}>&-; return $rc
}
rellimit() { # <the open issues json, as the pick was given them>
  local f=$CARDS/release/run.json r k p v why set='' fc ta hd rd='' ys
  if [ -z "${DRYPICK:-}" ] && jq -e --argjson idle "${IDLE:-0}" 'objects | (.ended | type) == "string" and .restarted == null and .waitStopped == null and (.state | IN("failed", "waiting"))
    and (.fixesRead | numbers // 0) + $idle <= now' "$f" > /dev/null 2>&1; then
    rd=1; relfixes record || { echo "conveyor: the release limit: the fix cards of the red release could not be read; nothing is picked this turn" >&2; return 1; }
  fi
  if [ ! -e "$f" ]; then why="the release limit is off: no release has run; pick takes the queue in its order"
  elif ! r=$(jq -cer 'objects | [(if .ended == null or .coverage == "running" then "run" elif (.state | IN("failed", "waiting")) and .restarted == null and .waitStopped == null then "red" else "off" end),
      (.pid // "" | tostring), "\(.step // "release") \(.version // "")", (if .waitStopped != null then "failed, and its wait on its fix cards was stopped" else .state // "" end)] | join("\t")' "$f" 2>/dev/null); then
    why="the release limit is off: the release record $f could not be read; pick takes the queue in its order"
  else
    IFS=$'\t' read -r k p v r <<<"$r"
    # A record whose run died with no end written holds nothing: only a live run's process (as releasestop() checks it). It is written as ended (relgone()).
    if [ "$k" = run ] && ! { [[ $p =~ ^[1-9][0-9]*$ ]] && kill -0 "$p" 2>/dev/null && ps -o args= -p "$p" 2>/dev/null | grep -q 'conveyor\.sh'; }; then k=off r='ended with no record of its end'; [ -n "${DRYPICK:-}" ] || relgone "$p" || :; fi
    # `release-run` runs release-prep, then release, under one release hold (relhold(), lib/push.sh): between the two,
    # the record says release-prep ended (passed) and release has not written its start, but the run is still under way.
    # The file is read only when it is there, so a dry pick makes none.
    if [ "$k" = off ] && [ -e "$RELHOLD" ] && relheld; then k=held; fi
    if [ "$k" = red ]; then
      while :; do
      # Read first (a read that fails stops the pick), and given to jq as files: a long history is over the argument limit.
      fc=$(endedrecs) && fc=$fc$'\n'$(recs) && ta=$(jq -c '.cards | arrays' "${TACARDS:-/dev/null}" 2>/dev/null || echo '[]') \
        && hd=$(ctl) && hd=$(adopted "$hd" "${1:-[]}") && hd=$(jq -c '.held' <<<"$hd") && ys=$(relfixtexts "${1:-[]}") \
        && set=$(jq -c --arg fu "$FOLLOWUP" --argjson held "$hd" --slurpfile is <(printf '%s' "${1:-[]}") --slurpfile ys <(printf '%s' "$ys") --slurpfile lines <(printf '%s' "$fc") --slurpfile ta <(printf '%s' "${ta:-[]}") "$DEPS$RELFIXJQ"'
            $ta[0] as $ta | ($lines | map(select(.followups))) as $fc | def grow: . as $s
              | ($s.issues + [$fc[] | select((.issue | IN($s.issues[])) or (.card | IN($s.cards[]))) | .followups[] | numbers]
                  + [$is[0][] | select(.number | IN($s.issues[])) | (.parts // [])[] | .number | numbers]
                  + [$is[0][] | select(.umbrella | numbers | IN($s.issues[])) | .number] | unique) as $i
              | ($s.cards + [$ta[] | [.id, .card, (.was // [])[] | strings] as $ids | select(any($ids[]; IN($s.cards[])) or (.parent | IN($i[]))
                  or ((.labels // []) | index($fu) != null) and any(carddeps[]; IN($s.cards[])))
                  | $ids[]] | unique) as $c
              | {issues: $i, cards: $c} | if . == $s then . else grow end;
            ($is[0] | map(.number)) as $open | [$ta[] | .id, .card, (.was // [])[] | strings] as $tids
            | .version as $v | .ended as $e | (.notes.card // "") as $n
            | (.fixesOwn // [] | if type == "array" and all(.[]; type == "number") then . else error("its fixesOwn is not a list of issue numbers") end) as $own
            | (if .fixes | type == "array" then .fixes else [] end
              | map(select(if .issue | type == "number" then .issue | IN($open[]) | not else [.card, (.ids // [])[] | strings] | any(IN($tids[])) | not end))) as $old
            | (if $n != "" then [] else $ys[0] | map(.state = "OPEN") end | relfixlist($v; $e; $n; $lines; $ta)) as $now
            | if any($now[]; .state == "open" and (.issue | IN($held[]) | not)) then $old + $now
              | {issues: ([.[].issue | numbers] | unique), cards: ([.[] | .card, (.ids // [])[] | strings] | unique)} | grow
            elif any($old[], $now[]; .issue == null or (.issue as $i | ($i | IN($held[]) | not) and (($i | IN($own[])) or any($lines[]; .issue == $i)))) then "wait" else empty end' "$f") \
        || { echo "conveyor: the release limit: the fix cards of $v, the card records or the control record could not be read; nothing is picked this turn" >&2; return 1; }
      # No fix holds the limit, but the last pick saw an open fix, or the record's last read (within IDLE, as `run`
      # reads it in the background with no pick) lists a fix issue open that is no longer open: it closed since that
      # read, and who opened it (fixesOwn) is not yet known. The limit goes off only on a fresh read, once a call.
      [ -z "$set" ] && [ -z "${DRYPICK:-}" ] && [ -z "$rd" ] && { [[ $(cat "$RELLIMITF" 2>/dev/null) == "the release limit is on: $v waits on its fix cards;"* ]] \
        || jq -e --slurpfile is <(printf '%s' "${1:-[]}") '($is[0] | map(.number)) as $open
          | any(.fixes | arrays | .[]; .state == "open" and (.issue | numbers | IN($open[]) | not))' "$f" > /dev/null 2>&1; } || break
      rd=1; relfixes record || { echo "conveyor: the release limit: the fix cards of the red release could not be read; nothing is picked this turn" >&2; return 1; }
      done
      # Each fix landed or closed, and the run neither started again (restarted, relfixes()) nor its wait stopped: the
      # run is about to start again, so the limit stays on (issue 1846: the queue started between the two). Only a fix
      # the owner let start counts: a Tests page card, an issue a card record names, or one the record's fixesOwn lists
      # (relfixes(): the owner's, closed before a card took it), so an outsider's issue that says
      # `Release fix: <version>` and closed before adopted() held it holds nothing. A fixesOwn of another shape stops the pick.
      # An issue the owner released whose body changed after the yes (relfixtexts(), lib/relfix.sh) is no fix, open or
      # closed: a `Release fix: <version>` line added to it after a card built it holds nothing.
      case $set in '') ;; '"wait"') set=''; k='wait' ;; *) k=fix ;; esac
    fi
    case $k in
      run) set='{"issues": [], "cards": []}'; why="the release limit is on: $v is under way; pick takes only a main-red fix card until it ends" ;;
      held) set='{"issues": [], "cards": []}'; why="the release limit is on: a release run holds the release hold ($v $r, the next command not yet started); pick takes only a main-red fix card until it ends" ;;
      wait) set='{"issues": [], "cards": []}'; why="the release limit is on: $v waits to run again after its fix cards; pick takes only a main-red fix card" ;;
      fix) why="the release limit is on: $v waits on its fix cards; pick takes only them, their review follow-ups and a main-red fix card" ;;
      *) why="the release limit is off: $v ${r:-ended}; pick takes the queue in its order" ;;
    esac
  fi
  [ -n "${DRYPICK:-}" ] || [ "$(cat "$RELLIMITF" 2>/dev/null)" = "$why" ] || { echo "conveyor: $why" >&2; printf '%s\n' "$why" > "$RELLIMITF"; }
  [ -z "$set" ] || printf '%s\n' "$set"
}
# pick()'s read of the release limit: sets RELONLY (pick()'s) from rellimit(); 3 when it is not the limit the same-file
# check judged the queue under (RELSEEN, pick() below), saying so.
pickrel() { # <the open issues json, as the pick was given them>
  RELONLY=$(rellimit "$1") || return 1
  [ "${RELSEEN--}" = - ] || [ "$RELSEEN" = "$RELONLY" ] \
    || { echo "conveyor: the release limit changed after the same-file check; nothing is picked, and the next turn checks again" >&2; return 3; }
}
# The hold after an edit. An open issue not the owner's that the owner released (its released entry {at, sum}:
# relsums(), lib/control.sh), that the record does not hold, and whose body's sha256 is no longer that sum, is held
# again before it is picked: a card builds from the issue's text, and the owner said yes to the text as it was. It joins
# held, and its entry gets changed: the login of who last edited the body (editor, openissues() in lib/issues.sh; else
# its author), which the Board names ("Changed by @<login> after your yes"). One picked since that release (a picked
# line of it, in the card records or the retried lines, dated at or after it) is left as it is, so a card on the belt
# is never stopped. The owner's next release keeps the new body's sum. Prints the record, changed or not: the records
# are read only when a body changed.
edited() { # <control record> <open issues json>
  local x n s ch='' cards old
  # No release keeps a sum: no jq for it (#1542).
  [[ $1 == *'"sum":"'* ]] || { printf '%s\n' "$1"; return 0; }
  x=$(jq -c --argjson c "$1" '[.[] | ($c.released[.number | tostring] // null) as $r
      | select(($r | type) == "object" and $r.changed == null and (.number | IN($c.held[]) | not))
      | {n: .number, sum: $r.sum, at: $r.at, by: (.editor // .author.login? // "ghost"), body: (.body // "")}]' <<<"$2") || return 1
  for n in $(jq -r '.[].n' <<<"$x"); do
    s=$(jq -j --argjson n "$n" '.[] | select(.n == $n) | .body' <<<"$x" | p_sha256) && [ -n "$s" ] || return 1
    [ "$s" = "$(jq -r --argjson n "$n" '.[] | select(.n == $n) | .sum' <<<"$x")" ] || ch+=",$n"
  done
  [ -n "$ch" ] || { printf '%s\n' "$1"; return 0; }
  cards=$(recs) && old=$(olds) || return 1
  jq -c --argjson x "$x" --argjson ch "[${ch#,}]" --slurpfile cards <(printf '%s\n%s' "$cards" "$old" | jq -cR 'fromjson? | objects | select(.step == "picked")') \
    '[$x[] | select(.n | IN($ch[])) | . as $e | select(any($cards[]; .issue == $e.n and (.time // "") >= $e.at) | not)] as $h
    | .held = (.held + [$h[].n] | unique) | reduce $h[] as $e (.; .released[$e.n | tostring].changed = $e.by)' <<<"$1"
}
# The pick's hold after an edit (edited()), saved; the places of kept texts with none read again (relrevs(), lib/relfix.sh); then the kept bodies (RELBODIES) removed of issues no longer open
# whose released entry has no sum now (a hold took it out) and that no open card builds (a card with no landed, closed
# or blocked line). One is kept while its entry has the sum (the release limit reads a closed fix with the text of the
# yes: relfixtexts(), lib/relfix.sh), while a card of it is open, and for good once a card split it (wassplit(), lib/paths.sh,
# as its parts read it: sliceget()): relbody() refuses its text while the body is kept with no sum, and reads an edit as approved once it is gone.
rehold() { # <open issues json> [put: relrevs() keeps the places the pick's plan read, and reads none]
  local c new f n o r
  { c=$(ctl) && new=$(edited "$c" "$1") && [ -n "$new" ] && ctlput "$c" "$new" || return 1; } && relrevs "$1" "$new" "${2:-}"
  for f in "$RELBODIES"/*.md; do
    [ -e "$f" ] || continue
    [ -n "${o:-}" ] || o=" $(jq -r '[.[].number] | join(" ")' <<<"$1") $(jq -r '[.released // {} | to_entries[] | select(.value | objects | .sum | strings) | .key] | join(" ")' <<<"$new") " || return 1
    n=${f##*/}; n=${n%.md}; [[ $o == *" $n "* ]] && continue
    [[ $n =~ ^[1-9][0-9]*$ ]] || { rm -f "$f" "${f%.md}.rev" "${f%.md}.title"; continue; }
    wassplit "$n"; case $? in 0) continue ;; 1) ;; *) echo "conveyor: the records of #$n could not be read; the kept text of #$n is left as it is" >&2; return 1 ;; esac
    r=$(stdb ask issue cards "$n") || return 1
    jq -es --argjson n "$n" 'map(select(.issue == $n)) | group_by(.card) | any(all(.step | IN("landed", "closed", "blocked") | not))' >/dev/null <<<"$r"
    case $? in 0) ;; 1) rm -f "$f" "${f%.md}.rev" "${f%.md}.title" ;; *) echo "conveyor: the cards of #$n could not be read; the kept text of #$n is left as it is" >&2; return 1 ;; esac
  done
}
# The same-file check's own Depends on line (overlap()) keeps the owner's yes: when <issue>'s released entry {at, sum},
# not held again, still has the sum of the body depends() read before its edit (no one else changed the text since the
# release), the entry gets the sum of the body it wrote, and RELBODIES that body and its place (relrevnew(), lib/relfix.sh;
# none when it cannot be read, which the next pick reads again: relrevs()); else the pick holds the issue again for that edit (edited()).
# Any other entry (none, the owner's own issue's time, the sum of another text) is left as it is. Under the records' lock; a file that is not {was, now} with two strings is refused.
relkeep() { # <issue> <file: {was, now}, the bodies depends() read and wrote>
  local c new s w f=$RELBODIES/$1
  jq -e '(.was | type) == "string" and (.now | type) == "string" and (keys == ["now", "was"])' "$2" >/dev/null 2>&1 \
    || { echo "conveyor: #$1: $2 is not the bodies the Depends on line was written over" >&2; return 1; }
  c=$(ctl) && w=$(jq -j .was "$2" | p_sha256) && s=$(jq -j .now "$2" | p_sha256) && [ -n "$w" ] && [ -n "$s" ] || return 1
  jq -e --arg k "$1" --arg w "$w" '.released[$k] | objects | .sum == $w and .changed == null' <<<"$c" >/dev/null || return 0
  { mkdir -p "$RELBODIES" && jq -j .now "$2" > "$f.md.new" && relrevnew "$1" "$f.md.new" \
    && new=$(jq -c --arg k "$1" --arg s "$s" '.released[$k].sum = $s' <<<"$c") && ctlput "$c" "$new"; } || { rm -f "$f.md.new" "$f.rev.new"; return 1; }
  mv -f "$f.md.new" "$f.md" && relrevput "$1" # after the record: a kept text not the new sum's only fails a build after a later edit (relbody())
}
# The issue as a card is built from it (cardissueof(), lib/card.sh) and split (splitcheck(), lib/slices.sh). An issue not the owner's that the owner released
# (its released entry {at, sum}) whose body is no longer that sum has its body as it was at the release (RELBODIES): the
# body can change after the pick read it, while the same-file check runs or before the card's brief, and a change
# after the owner's yes never reaches the builder; the next pick holds the issue again (edited()), unless a card of it
# is on the belt. The `Visible change approved:` lines added since the release that the owner wrote follow that body
# (relyes(); also when the body is that sum again and has such a line, as a copy the owner added may stand for one the author took out), so visplan() and lintyes() (lib/card.sh, lib/lint.sh), and approved() (lib/issues.sh), which gives the
# card back for them, count the owner's later yes, and no line of anyone else. Fails when that body is not kept as
# released, and when the issue has a kept body but no released sum: a `control hold` after the pick takes the entry
# out and leaves the card on the belt, and the body GitHub shows then is not the one the owner said yes to. Such an issue has the title kept at the release (RELBODIES/<issue>.title, which edited() does not compare), so a title changed after the yes never reaches the builder; it fails with none kept (a release before titles were kept).
relbody() { # <issue> <the issue json, as gh issue view prints it>
  local r s k t
  r=$(ctl) && r=$(jq -r --arg k "$1" '.released[$k] | objects | .sum' <<<"$r") || return 1
  [ -n "$r" ] || [ ! -e "$RELBODIES/$1.md" ] || { echo "conveyor: #$1 was held after your yes, so its text is not read; release it again" >&2; return 1; }
  [ -n "$r" ] && s=$(jq -j '.body // ""' <<<"$2" | p_sha256) && [ -n "$s" ] && k=$(p_sha256 < "$RELBODIES/$1.md" 2>/dev/null || :) || { [ -z "$r" ] && printf '%s\n' "$2"; return; }; { t=$(cat -- "$RELBODIES/$1.title" 2>/dev/null) && [ -n "$t" ]; } || { echo "conveyor: #$1: its title at your yes is not kept, so its text is not read; release it again" >&2; return 1; }; set -- "$1" "$(jq -c --arg t "$t" '.title = $t' <<<"$2")"; [ -n "$2" ] || return 1
  [ "$s" != "$r" ] || { [ "$k" = "$r" ] && jq -e 'any((.body // "") | splits("\r?\n"); startswith("Visible change approved:"))' >/dev/null 2>&1 <<<"$2"; } || { printf '%s\n' "$2"; return 0; }
  [ "$k" = "$r" ] || { echo "conveyor: #$1 changed after your yes, and its text then is not kept" >&2; return 1; }
  relyes "$1" "$2"
}
# The release limit's fix list reads each issue the owner released by the text of the yes: relfixtexts() and relkept(). relyes() there adds the owner's `Visible change approved:` lines since the release to relbody()'s kept text.
. "${BASH_SOURCE[0]%/*}/relfix.sh" && . "${BASH_SOURCE[0]%/*}/benefit.sh" || return 1 # benefitmarked(), which upread() gives benefitwait the issues through
# The lanes (lib/cardlanes.sh): with LANESHELD (the lanes the loop's cards hold, lanestaken(): set by the loop's picks
# below the cap, turnpick(), lib/run.sh), a card starts only on a free lane that starts its kind (laneplan()), and its picked line names its kind and lane. A pick with no LANESHELD (past the cap, outside the loop, a dry pick) names none.
. "${BASH_SOURCE[0]%/*}/cardlanes.sh" || return 1
. "${BASH_SOURCE[0]%/*}/pickplan.sh" || return 1 # pick() runs pickrun() in two passes, PICKPASS: its plan outside the records' lock (plan), then its commit under it (commit). With no PICKPASS (the caller holds the lock), all of it at once.
pickread() { UPKEPT=$(upnext "$1" "$2") || return 1; upkey UPKEY "$1" "$2"; [ -n "$2" ] || [ ! -s "${TACARDS:-}" ] || { [ -n "${NOWONLY:-}" ] && [[ $(nowof "$3") != *'"'* ]]; } || TCKEPT=$(TCKEEP=1 testpick "$1") || TCKEPT=''; } # <open issues json> <retried or ""> <the control record>: the readings pickrun() chooses from, once a pass, in its variables: the queue (upnext(): UPKEPT, and UPKEY, upkey() of its call) and, when it may take a card with no GitHub issue, those cards (testpick() with TCKEEP: TCKEPT; none when the read fails). The plan's end, so that its gh calls are those of the commit's picks
pickrun() { # [retried or ""] [the weekly limit reading's percent] [the open issues, as asked() gives them] [the control record the reading was taken for]
  # shellcheck disable=SC2034 # TCKEPT: set by pickread(), read by tckept() (lib/pickplan.sh) through testpick() (lib/testaction.sh)
  local issues=${3:-} n card l again c u m f s RELONLY LANEON='' LANEOF='' LANETAKE='' UPKINDS='' k UPKEPT='' UPKEY='' TCKEPT=''
  local -A ik=()
  m=''
  check && c=$(ctl) || return 1
  # The loop's turn read <the control record> before its issues: what of its now they do not list has closed, unless `control now` asked for it since (adopted()). The plan saves these holds in a lockedfor step of its own, the places of kept texts read from GitHub before it (relrevs() read), and reads the record again, as the commit reads it; the commit then takes them as saved.
  [ -z "$issues" ] || [ "${PICKPASS:-}" = commit ] || if [ "${PICKPASS:-}" = plan ]; then relrevs "$issues" "$c" read; k=$(lockedfor pick fresh pickholds "$issues" "${4:-}" put) || return 1; [ "$k" != stale ] || { echo stale; return 0; }; c=$(ctl) || return 1; else pickholds "$issues" "${4:-}" || return 1; fi
  # The accounts changed since the loop read the record: its reading is another account's, and a paused pick (below) too
  # judges the guard with it; the next turn reads again. The same record is not read again: no jq for it (#1542).
  [ -z "${4:-}" ] || [ "$c" = "$4" ] || [ "$(acctkey "$c")" = "$(acctkey "$4")" ] || { echo wait; return 0; }
  [ -z "${4:-}" ] || [ "$c" = "$4" ] || [ -n "${BEYOND:-}" ] || jq -en --argjson a "$4" --argjson b "$c" --argjson d "$CAP0" --arg n "${TURNBUILDING:-}" '($b.cap // $d) as $k | $k >= ($a.cap // $d) or ($n != "" and $k > ($n | tonumber))' > /dev/null 2>&1 || { echo wait; return 0; } # the turn picks below the cap it read in <the control record> (cap, CAP0 when none: turnpick(), lib/run.sh); a lower one read here (`control cap` since) waits for the next turn's count, unless it still has a slot free for the turn's cards on the belt (TURNBUILDING, turnpick()). Not a pick beyond the cap (BEYOND)
  s=$(state "$c" "${2:-}"); [ "$s" = running ] || { [ "$s" != paused ] || [ -n "${NOWONLY:-}" ] || [ -n "$(blocknow "$c")" ] || pausepick "$c" "${2:-}" "${1:-}"; return; } # a pause lets the release's notes card alone through (pausepick(), lib/relfix.sh), never by the now pick (NOWONLY: it has no lanes), nor while the pause after cards blocked in a row stands (blocknow(), below)
  [ -n "$issues" ] || { echo wait; return 0; } # no list: the loop asked for none, the record not saying running a moment ago. It asks at its next turn.
  ! ghwait > /dev/null && ! nowjoined "$c" && [ -z "$(blocknow "$c")" ] || { echo wait; return 0; } # GitHub's limit for the account used up (lib/ghlimit.sh): no card before it resets, nor while an issue joined now after the loop's turn read the record (nowjoined(), lib/control.sh), nor while the pause after cards blocked in a row stands, read again here under the records' lock (lib/blockrun.sh: a card that wrote its block after the turn read the count, blockhold(), holds this pick too); the next turn asks again
  # The lanes (above). With a free lane that has kinds, what it starts hangs on the kinds queued: the release limit is
  # read first (pickrel(), below), then the queue (lanequeue()); each card below is passed over unless a free lane
  # starts its kind (LANETAKE), and the issues' kinds are kept by number (ik). LANEOF is the lane each kind starts on.
  # Lanes that are not those the same-file check judged the queue under (LANESEEN: lanekey(), given by turnpick()) start nothing.
  if [ -z "${BEYOND:-}" ] && [ -n "${LANESHELD:-}" ]; then
    [ "${LANESEEN--}" = - ] || [ "$LANESEEN" = "$(lanekey "$c")" ] \
      || { echo "conveyor: the lanes changed after the same-file check; nothing is picked, and the next turn checks again" >&2; echo wait; return 0; }
    l=$(lanejq "$c" "$LANESHELD" null) && LANEOF=$(jq -c .of <<<"$l") && k=$(jq -r .narrow <<<"$l") || return 1
    if [ "$k" = true ]; then
      LANEON=1
      pickrel "$issues" || { k=$?; [ "$k" = 3 ] || return 1; echo wait; return 0; }
      # The queue, read once (upnext()): lanequeue() and the pick below get this list; it ends with this pick. So are the cards with no GitHub issue, when the pick below asks for one (testpick(), lib/testaction.sh: TCKEPT): lanequeue()'s look and that pick read it.
      pickread "$issues" "${1:-}" "$c" || return 1
      l=$(lanequeue "$c" "$LANESHELD" "$issues" "${1:-}") || return 1
      UPKINDS=${l#*$'\n'}; [ "$UPKINDS" != "$l" ] || UPKINDS=''; l=${l%%$'\n'*}
      LANEOF=$(jq -c .of <<<"$l") && LANETAKE=" $(jq -r '.take | join(" ")' <<<"$l") " || return 1
      while read -r l k; do [ -z "$l" ] || ik[$l]=$k; done <<<"$UPKINDS"
    fi
  fi
  # The fix card of a red main commit (redpick(), lib/mainred.sh) goes ahead of the queue, as its P0 issue did; it counts
  # toward max-cards (not in `pick retried`), and a run limited by --only takes none. One that cannot be picked leaves
  # the queue to go on. The loop's pick of the record's now list (NOWONLY, turnpick(), lib/run.sh) takes none either.
  if [ -z "${1:-}" ] && [ -z "$ONLY${NOWONLY:-}" ] && [ -s "${MAINRED:-}" ] && { [ -z "${BEYOND:-}" ] || [ -n "${REDONLY:-}" ]; } && { [ -z "$LANEON" ] || [[ $LANETAKE == *" red "* ]]; } \
    && [ "${PICKPASS:-}" != plan ] && n=$(redpick) && [ -n "$n" ]; then echo "$n"; return 0; fi # the plan reads on: redpick() reads no GitHub, so the commit asks it
  # A pick for the slot beyond the project's cap (BEYOND, set by run(): redfix(), redtests()) takes a main-red fix card or nothing:
  # REDONLY's (redpick(), above: the plan asks the commit for it), or a Tests page card about a file of REDFILES (testpick()); with NOWONLY (control now), an issue of now (below).
  if [ -n "${BEYOND:-}" ] && [ -z "${NOWONLY:-}" ]; then
    [ "${PICKPASS:-}" != plan ] || { [ -z "${1:-}" ] || return 0; [ -z "${REDFILES:-}" ] || [ ! -s "${TACARDS:-}" ] || { TCKEEP=1 testpick "$issues" > /dev/null; echo plan; return 0; }; [ -z "${REDONLY:-}" ] || [ -n "$ONLY" ] || [ ! -s "${MAINRED:-}" ] || echo plan; return 0; };[ -z "${1:-}" ] && [ -n "${REDFILES:-}" ] && [ -s "${TACARDS:-}" ] && n=$(testpick "$issues") && [ -n "$n" ] && echo "$n"; return 0
  fi
  # The release limit (rellimit(), above): while it is on, the cards with no GitHub issue and the issues below are only that release's.
  # The same-file check judged the queue under the limit it read (RELSEEN, its OVLREL, given by turnpick(): unset when
  # it judged nothing): a limit that changed since (a stop, a run that began or ended, a fix filed) gives other issues,
  # which it never judged. Nothing is picked; the next turn checks again. The lanes may have read it already (above).
  [ -n "$LANEON" ] || pickrel "$issues" || { k=$?; [ "$k" = 3 ] || return 1; echo wait; return 0; }
  [ "${PICKPASS:-}" != plan ] || { [ -n "$LANEON" ] || pickread "$issues" "${1:-}" "$c" || return 1; echo plan; return 0; } # the readings made (with the lanes, above), the plan ends: what follows is the commit's
  # Then a card with no GitHub issue (testpick(), lib/testaction.sh), asked for at once, ahead of the queue, the same way.
  # A run limited by --only takes only the review follow-ups and split parts of the issues it names (testpick() reads ONLY).
  # It holds back a card as an issue is held: one that depends on an open issue, or has a label the owner set to never build.
  # One exception: the first issue upnext() gives is in the control record's order list (`control order`): ordered
  # issues and ordered cards go by their place in it, so testpick() is given that issue (m) and takes only a card placed
  # before it; with none, the issue starts before these cards, which the loop would otherwise start pick after pick
  # ahead of it. testpick() finds the issue's place in the order it reads itself: adopt() above may have taken pins out of the
  # order since $c was read, and a place from $c would then let a card jump the issue. With the lanes, that issue is the
  # first one a free lane starts: one no free lane starts holds back no card. The now pick (NOWONLY) takes only the ready cards with no GitHub issue of now (`control now <card id>`: testpick() given NOWCARDS, ahead of the pins and the queue), then the ready issues of now, in queue order.
  if [ -z "${1:-}" ] && [ -s "${TACARDS:-}" ] && { [ -z "${NOWONLY:-}" ] || [[ $(nowof "$c") == *'"'* ]]; }; then
    if [ -z "${NOWONLY:-}" ] && jq -e '.order != []' <<<"$c" >/dev/null; then
      u=$(upnext "$issues" "" | jq -r '.[] | "\(.number) \(.again)"') || return 1
      m=${u%%$'\n'*}; m=${m%% *}
      [ -z "$LANEON" ] || m=$(while read -r m _; do [ -n "$m" ] && [[ $LANETAKE == *" ${ik[$m]:-issue} "* ]] && { echo "$m"; break; }; done <<<"$u")
    fi
    if n=$(NOWCARDS=${NOWONLY:+$(nowof "$c")} testpick "$issues" "$m") && [ -n "$n" ]; then echo "$n"; return 0; fi
  fi
  [ -n "${u+x}" ] || u=$(upnext "$issues" "${1:-}" | jq -r --arg w "${NOWONLY:+$c}" '($w | if . == "" then null else fromjson.now end) as $w | .[] | select($w == null or (.number | IN($w[]))) | "\(.number) \(.again)"') || return 1
  [ -z "${NOISSUE:-}" ] || { ! ghmissed || { echo again; return 0; }; while read -r m; do [ -n "$m" ] && { [ -z "$LANEON" ] || [[ $LANETAKE == *" ${ik[${m% *}]:-issue} "* ]]; } && { echo issue; break; }; done <<<"$u"; [ -z "${PICKEMPTY:-}" ] || ! pickempty "$u" "$issues" "${1:-}" || echo empty; return 0; } # a pick of a card with no GitHub issue only (NOISSUE, turnpick(), lib/run.sh: its next one after such a card) takes no issue of the queue: it says issue when one is next (a free lane takes it), else nothing (empty when PICKEMPTY asks and no issue is ready at all, below)
  # The first issue whose fields for its picked line read as JSON: one that does not is named in the log and skipped,
  # and the next one is taken on this same pick, so it holds back no other ready issue. With the lanes, an issue no free
  # lane starts is passed over, and the line names the issue's kind and its lane (LANEOF); in the slot beyond the cap, why (BEYOND: control now).
  n=''
  while read -r m; do
    [ -n "$m" ] || continue
    [ -z "$LANEON" ] || [[ $LANETAKE == *" ${ik[${m% *}]:-issue} "* ]] || continue
    f=$(jq -c --argjson n "${m% *}" --arg fu "$FOLLOWUP" --argjson of "${LANEOF:-null}" --arg b "${BEYOND:-}" "$CARDKIND"'map(select(.number == $n))[0] | cardkind($fu) as $k
      | {title: (.title // "")[0:200], created: (.createdAt // "" | tostring), origin: cardorigin($fu)} + (if $b == "" then {} else {beyond: $b} end) + if $of == null then {} else {cardKind: $k} + ($of[$k] // null | if . == null then {} else {lane: .} end) end' <<<"$issues" 2>/dev/null) \
      && { n=$m; break; }
    echo "conveyor: the pick step could not read the title and created time of #${m% *} as JSON; #${m% *} is skipped, and the next ready issue is picked" >&2
  done <<<"$u"
  # The machine's yes (room()): a card it holds back waits, and the loop asks again at its next turn.
  ! ghmissed || { echo again; return 0; }; [ -z "$n" ] || room "${n% *}" >/dev/null || { echo wait; return 0; } # a pick's commit that lacked a GitHub read (lib/pickplan.sh) picks nothing
  if [ -z "$n" ]; then
    [ -z "$RUNNING" ] || slotturn "$RUNNING" # nothing to pick: no card of it waits for a slot
    { [ -n "$ONLY" ] && upnext "$issues" "${1:-}" all | jq -e --arg nb "$NOBENEFIT" 'any(.[]; (.rule == null or .rule == $nb) and (.stuck | not) and (.hold or .waits != [] or .before or .rule == $nb))' >/dev/null && echo wait; } \
      || [ -z "${PICKEMPTY:-}" ] || ! pickempty "$u" "$issues" "${1:-}" || echo empty; return 0 # PICKEMPTY (turnpick(), lib/run.sh): say empty when no card or issue is ready at all; every other stop that picks nothing says nothing
  fi
  again=${n#* }; n=${n% *}
  # A card id is its second, its project and its issue. One retried within the second its blocked card was picked in waits for
  # the next: the two would share a kept folder, and the patch kept there is what the new card starts from.
  while card="c$(date -u +%Y%m%dT%H%M%S)-$CTAG-$n"; stdb ask lines retried | grep -F "\"card\":\"$card\"" >/dev/null; do sleep 1; done
  l=$(line "$card" "$n" picked ok "$f") && pickedput "$l" "$n" "$card" && echo "$card $n $again"
}

# `pick --dry` (plan section 13, A7: the shadow-comparison contract): the issue pick would take now, from frozen inputs:
# an open-issues file as asked() gives it and a state folder (its card records, retried file, control record, landed
# list, ended list and weekly limit readings; a file it lacks is read as the loop starts it, empty). The guard is applied to the folder's newest
# reading as the loop applies it (lastpct): one older than LIMIT_OLD is no reading, else the dry pick would hold an
# issue the loop then picks; no new reading is asked for. It writes nothing, there or anywhere: no lock, no check mark, no hold of adopt() or edited() saved (the
# record is read with them) and no card. Prints the issue number, or nothing when pick would take none. The release
# limit (rellimit()) is applied as the pick applies it, from the project's release record, the folder's records and
# its Tests page's cards (testactions/cards.json), with no write: while a release runs, no issue.
drypick() { # <open issues file> <state folder>
  # shellcheck disable=SC2034 # DRYPICK is read by recs(), olds() and lastread() in lib/records.sh
  # shellcheck disable=SC2034 # LANDEDTSV and ENDED are read by landedall() and endedrecs() in lib/records.sh: the folder's own lists
  local issues c bad w DRYPICK=1 LANDEDTSV=$2/landed.tsv ENDED=$2/archive/ended.jsonl TACARDS=$2/testactions/cards.json RELONLY
  issues=$(jq -ce 'arrays' "$1") || { echo "conveyor: $1 is not a list of open issues" >&2; return 1; }
  READ=$2/$(basename "$STATE"); READ_OLD=$2/$(basename "$RETRIED"); CONTROL=$2/control.json; LIMIT=$2/$(basename "$LIMIT")
  [ -e "$READ" ] || READ=/dev/null; [ -e "$READ_OLD" ] || READ_OLD=/dev/null
  # Only the records' whole lines are read (check() says why), straight from the file: a copy would be a write.
  # A line the check refuses is left out, as the loop sets it aside (check(), views.sh) before it picks.
  w=$(($(wc -l < "$READ"))) || return 1
  bad=$(head -n "$w" "$READ" | jq -Rrn -f "$CODE/jq/check.jq") || return 1
  c=$(ctl) && c=$(adopted "$c" "$issues") && c=$(edited "$c" "$issues") && [ -n "$c" ] || return 1
  [ "$(state "$c" "$(guardread "$c" | jq -r '.pct // empty')")" = running ] || return 0
  RELONLY=$(READ=<(head -n "$w" "$READ" | awk -F'\t' 'NR == FNR { b[$1]; next } !(FNR in b)' <(printf '%s\n' "$bad") -) rellimit "$issues") || return 1
  READ=<(head -n "$w" "$READ" | awk -F'\t' 'NR == FNR { b[$1]; next } !(FNR in b)' <(printf '%s\n' "$bad") -) upnext "$issues" '' '' "$c" | jq -r '.[0].number // empty'
}

# The picks of the loop's turn (run(), lib/run.sh), in run()'s own variables: a card in every free slot, while the belt stays below the cap and each pick starts a card (the first pick that starts none ends the turn). Each pick after a start counts the card on the belt, reads the cap again from the control
# record (a `control cap` set since the turn began holds the next pick), stops while a session's API-side error is
# fresh (apifresh(), as turnask() does), reads the records the card started with (stdbkeeps), stops when a wake came since the turn's issue read (ISSUESWOKE), then runs every check
# the first one ran (turnpick(): the lanes, the machine's room, the control record under the records' lock) but the
# same-file check: that runs once a turn (OVLTURN), on the first pick below the cap, and judges the issues of every free
# slot in one model call (overlap()); the picks after it start those it judged, OVLN at most (after one that starts a card with no GitHub issue, which takes a lane, the next runs the check again, but only when no other such card comes first: OVLTURN again, turnpick(); so does the start of the last issue it judged). The turn's own control
# record (ctl) is kept: the guard's reading (pct) was taken for it. The picks share one plan (PICKTURN, pick(), lib/pickplan.sh), but in a turn that began while a release run was under way (relunder()), where each plans its own and the check runs again after each card with no GitHub issue.
# Its status is 0 when it started a card, 1 when it started none, and 2 when a pick found the loop's code stale and the loop may not pick on it (no more picks this turn; the loop restarts once its restart is due: due and new, turnopen() and turncount(), lib/run.sh). A pick that finds it stale while due is empty (engine code landed after the turn began) works out due as the next turn would (turnpicked(), turndue()): set (the next turn would pick on the same stale code), it picks again at once and the turn goes on (#2565); still empty (not a `serve`, a release run under way, the pinned install not there), the turn ends.
# No pick after the first is made once a wake came after the turn's issue read began (nudged, run()'s URG trap: a count of wakes, not ISSUESWOKE, the count as the read began), whatever the age of that read; checked just before each pick, after stdbkeeps; run() starts the next turn at once, which reads the issues again. Why the picks stopped goes in TURNEND, the turn line's end (turnlog(), lib/turns.sh): full (the cap), api (apifresh), wake (nudged), stale (status 2), else turnpick()'s TURNWHY (empty, judged or none).
# shellcheck disable=SC2034 # OVLTURN is read and set by turnpick() in lib/run.sh, PICKTURN by pick() in lib/pickplan.sh, TURNEND by turnlog() in lib/turns.sh
turnpicks() {
  local r s k OVLTURN=open OVLN='' PICKTURN=''; relunder || PICKTURN=$(mktemp -d) || PICKTURN=''
  turnpicked; r=$?; s=$r
  while [ "$r" = 0 ]; do
    building=$((building + 1)) inuse=$((inuse + 1)) RUNNING=$((RUNNING + 1))
    k=$(ctl 2>/dev/null | jq -r --argjson d "$CAP0" '.cap // $d' 2>/dev/null) && [ -n "$k" ] && cap=$k
    [ -z "${lim:-}" ] || [ "$cap" -le "$lim" ] || cap=$lim
    [ "$building" -lt "$cap" ] || { TURNEND=full; break; }; ! apifresh || { TURNEND=api; break; }
    stdbkeeps; [ "${nudged:-}" = "${ISSUESWOKE:-}" ] || { TURNEND=wake; break; }
    turnpicked; r=$?; [ "$r" != 2 ] || s=2
  done
  case $r in 1) TURNEND=${TURNWHY:-none} ;; 2) TURNEND=stale ;; esac; [ -z "$PICKTURN" ] || rm -rf "$PICKTURN"; return "$s"
}
turnpicked() { local r; turnpick; r=$?; [ "$r" = 2 ] && [ -z "${due:-}" ] || return "$r"; turndue; [ -n "$due" ] || return 2; [ "${nudged:-}" = "${ISSUESWOKE:-}" ] || { TURNWHY=wake; return 1; }; turnpick; } # one pick of turnpicks(), above; its pick again after a stale answer is a pick after the first, so a wake since the turn's issue read stops it as it stops turnpicks()

# The same-file check before a pick (docs/commands.md, Issues), run by the loop outside the records' lock, as a model
# call takes seconds and every card's line waits on that lock. Cards on the belt that change the same lines of a file
# clash when the second lands, and that card goes back to a fix session; holding every card that might share a file
# waits far longer. So the issues the free slots would take now (upnext's first <free slots>, in queue order) are read
# beside the cards on the belt (a card of an issue with a picked line and no landed, closed or blocked one) and beside
# each other by one short judgement, once a turn (turnpick(), lib/run.sh): the builder's CLI on the
# last model the pack's models.allowed lists for that CLI (the pack lists them best first: the seed is the first; none
# listed, the builder's own) at low effort, with no tools, OVERLAP_TIMEOUT at most. Only when it answers that an issue
# and card #N, or an issue #N before it in that list, clearly change the same part of the same file does the issue get
# `Depends on: #N` (depends(), the Board's "Depends on…", which refuses a cycle) and a one-line comment naming the file
# and #N; the open issues the pick reads then hold that line, so it takes the next issue, and this one waits on #N as
# any dependency does. OVLN is the count of judged issues with no dependency added: the turn starts no more issues than
# that on this judgement (turnpick(); a card with no GitHub issue it starts does not count, and the next pick judges again, as it does once that many have started: an issue then next is judged before it starts). A call that fails, times out or answers anything else, or a dependency that cannot be written, leaves
# the issues to be picked as they are (OVLN empty: no count). An issue is judged once against the same cards on the
# belt (OVL_SEEN), so a pick the machine holds back is not asked again at every turn; one that got a dependency is
# never judged again by this loop, so the owner's × on the Board is not undone. That line is the engine's own edit: an
# issue the owner released, whose text no one else changed, is not held again for it (relkeep()). CONVEYOR_OVERLAP_CMD runs in place of
# the CLI, the prompt on its stdin and the answer on its stdout (the tests' seam).
OVERLAP_TIMEOUT=90
declare -gA OVL_SEEN=()
OVERLAP='Queued issues are about to be built while other cards are being built (the cards on the belt). Two cards that
change the same lines of a file clash when the second one lands. Decide, for each queued issue in order, whether it
must wait for one of the cards on the belt or for a queued issue listed before it.
Answer DEPENDS only when the queued issue and that card or issue clearly change the same part of the same file: both
name the same function, the same test file or the same panel, for example. Sharing an area, a folder, or a file many
changes touch such as README.md is not enough. When in doubt, leave the issue out.
Answer with one line for each queued issue that must wait, and nothing else:
#<the queued issue> DEPENDS #<the number of the card'"'"'s issue, or of a queued issue before it>: <the file both change>
When no queued issue must wait, answer with exactly one line:
NONE'
# shellcheck disable=SC2034 # waits is run()'s (lib/run.sh)
overlap() { # <open issues json> <retried or ""> <the control record> [<free slots>, 1 when not given]: sets OVL to the open issues, with the lines it added, OVLREL and OVLN
  local all n belt ans d f r ln c q k=${4:-1} todo='' w b m l=() o=$3
  OVL=$1 OVLREL=- OVLN=''
  [ -n "$1" ] && all=$(turncards 2>/dev/null) || return 0
  # The record with the hold after an edit applied (edited()), as the pick applies it from the same issues before it
  # takes one (rehold()): else the check judges an issue the pick then holds, and the pick takes the next one unjudged.
  # When it cannot be applied, the pick's own rehold() fails too, and nothing is picked.
  c=$(edited "$3" "$1" 2>/dev/null) && [ -n "$c" ] || c=$3
  set -- "$1" "$2" "$c"
  # The release limit, as the pick reads it (rellimit()), given to upnext() as RELONLY: it then gives the issue the
  # pick takes. OVLREL keeps it (- when none was read): the pick after this check takes nothing when it reads another
  # (pick(): RELSEEN).
  r=$(rellimit "$1") || return 0
  OVLREL=$r
  belt=$(jq -cs '[group_by(.card)[] | select(.[0].issue != 0 and any(.step == "picked") and all(.step | IN("landed", "closed", "blocked") | not)) | .[0].issue] | unique' <<<"$all" 2>/dev/null) || return 0
  # With the lanes (LANESHELD, given by turnpick() as to the pick, lib/cardlanes.sh) and a free lane that has kinds, the
  # issues the picks take are the first ones a free lane starts (lanefirst()), so those are judged: under the lanes of
  # <the control record>, which each pick after this check compares with its own (LANESEEN, lanekey()). With no issue queued, nothing is judged, and the lanes' queue (lanequeue(): the cards with no GitHub issue, testpick()) is not read.
  ln=''; [ -z "${LANESHELD:-}" ] || ln=$(lanejq "$3" "$LANESHELD" null 2>/dev/null | jq -r .narrow) || return 0
  if [ "$ln" = true ]; then q=$(RELONLY=$OVLREL laneovl "$3" "$LANESHELD" "$OVL" "$2" "$k" 2>/dev/null); else
    q=$(READ=<(printf '%s\n' "$all") RELONLY=$OVLREL upnext "$OVL" "$2" '' "$3" 2>/dev/null | jq -r --argjson k "$k" '.[0:$k][].number'); fi || return 0
  q=$(jq -Rcn '[inputs | select(test("^[0-9]+$")) | tonumber]' <<<"$q") && [ "$q" != '[]' ] || return 0
  OVLN=$(jq length <<<"$q")
  # One issue and no card on the belt: nothing to judge it beside. Every issue judged against these cards already: no call.
  [ "$belt" != '[]' ] || [ "$OVLN" -gt 1 ] || return 0
  for n in $(jq -r '.[]' <<<"$q"); do [ -n "${OVL_SEEN[$n]+1}" ] || [ -n "${OVL_SEEN[$n $belt]+1}" ] || todo=1; OVL_SEEN[$n $belt]=1; done
  [ -n "$todo" ] || return 0
  # A failed call (its timeout too) judged nothing, but a release made while it ran still gives the pick its new text.
  ans=$(overlapcall "$q" "$belt" "$OVL" "$3") || { echo "conveyor: the same-file check of $(jq -r 'map("#\(.)") | join(", ")' <<<"$q") failed ($ans); they are picked without it" >&2; OVLN=''; ovlrel "$o" "$belt" '[]'; return 0; }
  ovlrel "$o" "$belt" "$q"
  [ "$ans" != NONE ] || return 0
  # One "<issue> TAB <#N> TAB <file>" line for each issue that waits, in queue order. Read from a list, not stdin:
  # depends() and gh_write ask GitHub.
  mapfile -t l <<<"$ans"
  for r in "${l[@]}"; do
    IFS=$'\t' read -r n d f <<<"$r"
    [ -z "${OVL_SEEN[$n]+1}" ] || continue # the owner's × on the Board is not undone
    b=$(mktemp) || b=''
    ans=$(DEPSBODY=$b depends "$n" add "$d" 2>&1) || { rm -f "$b"; echo "conveyor: #$n changes $f as #$d does, and the dependency could not be added ($ans); it is picked without it" >&2; continue; }
    OVL_SEEN[$n]=1 OVLN=$((OVLN - 1))
    w='is being built'; jq -e --argjson d "$d" 'index($d) != null' <<<"$belt" >/dev/null || w='is queued before it'
    gh_write issue comment "$n" --body "Conveyor: this issue now waits on #$d, which $w and changes the same part of $f. If that is wrong, remove it with the Board's Depends on… ×." >/dev/null 2>&1 \
      || echo "conveyor: #$n now waits on #$d; no comment could be added to it" >&2
    # The body written (depends(): DEPSBODY; the body read when the line was there already), which the pick reads: a
    # released issue's kept sum follows it (relkeep()), else the pick holds it again for this edit and takes the next one
    # unjudged. The pick reads it only when depends() read the body the check judged: an edit made while the check ran is
    # not read by this turn (nor with no file): the line is added to the issue the pick reads. Unless the owner released
    # that edit meanwhile: relkeep() moved its sum to the body written, so the pick reads it, and waits (ovlrel(), lib/relfix.sh).
    if [ -n "$b" ] && [ -s "$b" ]; then
      if [ -n "${LOCKHELD:-}" ]; then relkeep "$n" "$b"; else locked relkeep "$n" "$b"; fi \
        || echo "conveyor: #$n now waits on #$d; the sum of its released text could not follow the change, so the pick holds it again" >&2
      m=''; jq -e --argjson n "$n" --slurpfile b "$b" 'any(.[]; .number == $n and (.body // "") != $b[0].was)' <<<"$OVL" >/dev/null && m=$(jq -j .now "$b" | p_sha256) && [ -n "$m" ] && ctl 2>/dev/null | jq -e --arg k "$n" --arg s "$m" '.released[$k] | objects | .sum == $s and .changed == null' >/dev/null && OVLN=0 waits=1 || m=''
      OVL=$(jq -c --argjson n "$n" --slurpfile b "$b" --arg l "Depends on: #$d" --arg m "$m" \
        'map(if .number == $n then .body = (if (.body // "") == $b[0].was or $m != "" then $b[0].now else (.body // "") + "\n" + $l end) else . end)' <<<"$OVL")
    else OVL=$(jq -c --argjson n "$n" --arg l "Depends on: #$d" 'map(if .number == $n then .body = ((.body // "") + "\n" + $l) else . end)' <<<"$OVL")
    fi; r=$?; rm -f "$b"; [ "$r" = 0 ] || return 0
  done
}
# One answer from a model with no tools: the builder's CLI on the last model the pack's models.allowed lists for that CLI (none
# listed, the builder's own), at <effort>, <seconds> at most, run in <folder> (a scratch folder the caller removes), the answer
# left in <folder>/answer. Returns the CLI's exit (124: the timeout); when no CLI could be started, or a Claude seat sent back an
# error or an empty answer, 1 (or its exit) with why on stdout (nothing else is printed there). With ASKSEAT=judge it runs on the
# judge's seat, its own CLI and model (the split check, lib/slices.sh); ASKSEAT=reviewer, the reviewer's (doctor's check,
# askcheck()). <a JSON schema> (its text) goes to a claude that takes --json-schema (claudedyn(), lib/control.sh): its answer is then its structured_output, as JSON, when it gives one;
# to a codex that takes --output-schema (codexcaps() schema), made strict (CXSTRICT), as <folder>/schema.json, its answer then that JSON. Other CLIs, and one without the flag, are asked as with none.
askmodel() { # <folder> <seconds> <effort> <the control record, or ""> <prompt> [<a JSON schema>]
  local d=$1 p=$5 s a agent model acct rc js=() so=false
  s=$(seat "${ASKSEAT:-builder}" "$4") && jqget "$s" agent agent model model && modelsallowed a \
    || { echo "no ${ASKSEAT:-builder} model"; return 1; }
  [ -n "${ASKSEAT:-}" ] || model=$(jq -r --arg g "$agent" --arg m "$model" "$OKMODELS"'okmodels("builder")[$g] // [] | last // $m' <<<"$a") || model=''
  case $agent in
    claude) acct=$(acctenv "$(ctlacct "$4")") || { echo "$acct"; return 1; }; claudedyn; [ -z "${6:-}" ] || [ "$CONVEYOR_CLAUDESCHEMA" != 1 ] || { js=(--json-schema "$6"); so=true; } # CLAUDE_HL (lib/control.sh)
      (cd "$d" && proxyenv && cacheenv && acctrun "$acct" && exec timeout --kill-after=10 "$2" claude -p --model "$model" --effort "$3" --tools "" \
        --setting-sources "" --strict-mcp-config --no-session-persistence --output-format json "${CLAUDE_HL[@]}" "${js[@]}" <<<"$p" > "$d/raw" 2> "$d/err" 8>&- 9>&-); rc=$? ;;
    codex) model=$(codexmodel "$model") || { echo "$model"; return 1; }
      # The model id a family name resolved to, for a caller that records the call by the model it ran on (pickcall()); the schema, as the Codex can take it.
      printf '%s\n' "$model" > "$d/model"; codexcaps; [ -z "${6:-}" ] || [[ " $CODEX_CAPS " != *" schema "* ]] || { jq -c "$CXSTRICT" <<<"$6" > "$d/schema.json" && js=(--output-schema "$d/schema.json"); } || { echo "the JSON schema could not be written for Codex"; return 1; }
      # --json: its events go to err, the usage of each turn among them (codexread.jq), for a caller that records the call (pickcall()).
      (cd "$d" && codexargs && exec timeout --kill-after=10 "$2" codex exec --json --skip-git-repo-check -s read-only "${CODEX_PX[@]}" -m "$model" -c "model_reasoning_effort=\"$3\"" \
        -c 'web_search="disabled"' "${js[@]}" -o "$d/answer" - <<<"$p" > "$d/err" 2>&1 8>&- 9>&-); rc=$? ;;
    opencode) (REVIEW_TIMEOUT=$2 ocrun "$d" "$model" "$3" <<<"$p" > "$d/events" 2>/dev/null 8>&- 9>&-); rc=$?
      [ $rc != 0 ] || jq -Rrn "$OPENCODEANSWER" "$d/events" > "$d/answer" 2>/dev/null || rc=1 ;;
    # agy reads only, in the scratch folder (agyready readonly, lib/agy.sh).
    antigravity) s=$(agyready "$d" readonly) || { echo "$s"; return 1; }
      (REVIEW_TIMEOUT=$2 agyro "$d" "$model" "$3" <<<"$p" > "$d/events" 2>/dev/null 8>&- 9>&-); rc=$?
      [ $rc != 0 ] || jq -Rrn "$AGYANSWER" "$d/events" > "$d/answer" 2>/dev/null || rc=1 ;;
    *) rc=1 ;;
  esac
  # Its login failed and the proxy is the builder's fallback: asked again at once through the proxy.
  a=$d/answer; [ "$agent" != claude ] || a=$d/raw
  ! loginfallback "$rc" "$agent" "$a" "$d/err" || { PROXY_NOW=1 askmodel "$@"; return; }
  [ "$agent" = claude ] || return $rc
  # Claude's JSON answer: its result is the answer (asked with a schema, its structured_output, as JSON, when it has one). One that is
  # an error, or an empty result, fails the call with why, as a Claude seat can exit 0 with an empty result and no error (issue 800); with no JSON, a call that failed returns its exit, for the caller to name.
  s=$(jq -Rn '[inputs | fromjson? | objects | select(has("result") or has("is_error"))] | last // empty' "$d/raw" 2>/dev/null) || s=''
  [ -n "$s" ] || [ "$rc" = 0 ] || return $rc
  if [ -n "$s" ] && jq -e --argjson so "$so" '(.is_error != true) and (($so and .structured_output != null) or (.result | type == "string" and test("\\S")))' <<<"$s" >/dev/null 2>&1; then
    jq -j --argjson so "$so" 'if $so and .structured_output != null then .structured_output | if type == "string" then . else tojson end else .result end' <<<"$s" > "$d/answer"; return $rc
  fi
  a=$(cliwords "$(tail -n 20 "$d/err" 2>/dev/null)" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
  jq -rn --argjson j "${s:-null}" --arg s "${ASKSEAT:-builder}" --arg rc "$rc" --arg w "$(cliwords "$(jq -r '.result | strings' <<<"${s:-null}")" | paste -sd ' ' -)" --arg e "$a" '
    ($j.num_turns | if . == null then "no count of turns" elif . == 1 then "1 turn" else "\(.) turns" end) as $t
    | if $j == null then "the \($s) sent back no answer that reads as Claude'"'"'s JSON output (exit \($rc))"
      elif $j.is_error == true then "the \($s) sent back an error (exit \($rc), \($t))\(if $w == "" then "" else ": " + $w end)"
      else "the \($s) sent back an empty answer (exit \($rc), \($t))" end
    + (if $e == "" then "; no error output" else "; its error output: " + $e end)'
  [ "$rc" = 0 ] && return 1 || return $rc
}
# One same-file judgement of every queued issue (overlap()): prints NONE, or one "<issue>\t<#N>\t<file>" line for each
# issue that waits, else why not and fails. #N is a card's issue on the belt or a queued issue before it.
overlapcall() { # <the queued issues, a JSON array in queue order> <the belt's issues, a JSON array> <open issues json> <the control record>
  local p d rc s a
  p=$OVERLAP$'\n\n'$(jq -r --argjson q "$1" --argjson b "$2" 'def show: "#\(.number) \(.title // "")\n\((.body // "")[0:4000])\n"; . as $is |
    "# The queued issues\n" + ([$q[] as $n | $is[] | select(.number == $n)] | map(show) | join("\n")) + "\n# The cards on the belt\n" + (map(select(.number | IN($b[]))) | map(show) | join("\n"))' <<<"$3") \
    || { echo "the issues could not be read"; return 1; }
  d=$(mktemp -d) || { echo "no scratch folder"; return 1; }
  if [ -n "${CONVEYOR_OVERLAP_CMD:-}" ]; then
    (cd "$d" && exec timeout --kill-after=10 "$OVERLAP_TIMEOUT" bash -c "$CONVEYOR_OVERLAP_CMD" <<<"$p" > "$d/answer" 2>/dev/null 8>&- 9>&-); rc=$?
  else
    s=$(askmodel "$d" "$OVERLAP_TIMEOUT" low "$4" "$p"); rc=$?
    [ -z "$s" ] || { rm -rf "$d"; echo "$s"; return 1; }
  fi
  # Its lines (backticks and spaces around each dropped): NONE alone, or DEPENDS lines, each of a queued issue named
  # once, on a card of the belt or a queued issue before it, and one file. Any other line fails the whole answer.
  a=$(jq -Rrsn --argjson b "$2" --argjson q "$1" 'input | split("\n") | map(gsub("^[[:space:]`*]+|[[:space:]`*]+$"; "") | select(. != "")) as $l
      | if $l == ["NONE"] then "NONE" else
        [$l[] | capture("^#(?<q>[0-9]+) DEPENDS #(?<n>[0-9]+):[[:space:]]*(?<f>[^[:space:]][^\t]{0,198})$") | .q |= tonumber | .n |= tonumber] as $c
        | select($l != [] and ($c | length) == ($l | length) and ($c | map(.q) | unique | length) == ($c | length))
        | select(all($c[]; .n as $y | ($q | index($y)) as $j | .q as $x | ($q | index($x)) as $i
          | $i != null and (($y | IN($b[])) or ($j != null and $j < $i))))
        | $c | sort_by(.q as $x | $q | index($x)) | .[] | "\(.q)\t\(.n)\t\(.f)" end' "$d/answer" 2>/dev/null)
  rm -rf "$d"
  [ "$rc" = 0 ] || { echo "exit $rc; 124 is the ${OVERLAP_TIMEOUT}s timeout"; return 1; }
  [ -n "$a" ] || { echo "the answer was not NONE or DEPENDS lines, each of a queued issue on a card on the belt or an issue queued before it"; return 1; }
  printf '%s\n' "$a"
}
