# check() in views.sh: every line that is not one whole record of a known step, as `<line number> TAB <field> TAB
# <kind>`: the field the check refused (one not in the list below, a required one missing, or the first whose value it
# refuses), "(not JSON)", "(not an object)", or "step" when only the fields together are refused for that step; the
# kind, unknown or bad (kind, below).
# A test run's failures (testfails(), lib/testrun.sh); stopped, only of a run that timed out: the files begun and not
# ended (testaction.sh testfacts() reads it); notRun, only of a run that stopped at its first failure: the files it did
# not run or did not finish; ownLimit, only when there is one: the files each stopped by its own time limit. A case
# has its name and line, and a failed TAP case's expected and actual when its block gives them, each a string.
def fails: type == "object" and (keys - ["stopped", "notRun", "ownLimit"]) == ["files", "of", "timeout"] and (.of | . == null or type == "number")
  and (.stopped // [] | type == "array" and all(type == "string"))
  and ((has("ownLimit") | not) or (.ownLimit | type == "array" and all(type == "string")))
  and (.notRun // [] | type == "array" and all(type == "string"))
  and (.files | type == "array" and all((.file | type == "string") and (.cases | type == "array" and all(type == "object" and (keys - ["actual", "expected"]) == ["line", "name"] and all(type == "string")))))
  and (.timeout | . == null or (type == "object" and keys == ["file", "sec"]));
# A Test step's mutation check (mutgate(), lib/mutate.sh): each file checked, its seed, its counts, each mutant it did
# not catch, and its score (null with why: no score).
def mutfiles: type == "array" and all(.[]; type == "object" and (keys - ["why"]) == ["file", "killed", "noresult", "score", "seed", "survived", "tried"]
  and (.file | type == "string") and ([.seed, .tried, .killed, .noresult] | all(type == "number"))
  and (if .score == null then (.why | type == "string") else (.score | type == "number") and (has("why") | not) end)
  and (.survived | type == "array" and all(.[]; type == "object" and keys == ["after", "before", "kind", "line", "source"]
    and (.line | type == "number") and ([.after, .before, .kind, .source] | all(type == "string")))));
# diag: a session's tool, context and CLI counts and names (SESSIONREAD, CODEXREAD): only these keys, each of its type.
def diagok: type == "object" and (keys - ["cli", "compactions", "serviceTier", "toolOutBytes", "toolOutMax", "toolsExposed", "toolsExtra"]) == []
  and all(to_entries[]; if .key | IN("cli", "serviceTier") then .value | type == "string"
    elif .key == "toolsExtra" then .value | type == "object" and all(.[]; type == "number") else .value | type == "number" end);
# slotWaitAt: when a test step waited for slots (testrec(), lib/testrun.sh): [[<from>, <to>], ...], epoch seconds, from
# no later than to. ok and typed both check it: bug: ok took any value on a test line, [9] among them.
def waitpairs: type == "array" and length > 0 and all(.[]; type == "array" and length == 2 and all(.[]; type == "number") and .[0] <= .[1]);
def need: ["card", "issue", "reason", "result", "sha", "step", "time", "tokens"];
def known: ["product", "title", "usage", "kept", "leftover", "followups", "outside", "sec", "visible", "branch", "base", "created", "counts", "of", "model", "effort",
  "stats", "tests", "diff", "limit", "depth", "spent", "unread", "retriedAt", "judgedAt", "pingedAt", "head", "yesFrom", "paths", "pid", "started", "tail", "firstTry", "doneWhen", "doneWhenItems", "doneWhenHolds", "excerpts", "batch", "failures", "rerun", "repo", "account", "reviewAccount", "engine", "stalls", "judge", "patch", "main", "seen", "tree", "reused", "cost", "survived", "sameClass", "answers", "trust", "scope", "portDiff",
  "wait", "slotWait", "slotWaitAt", "runEnd", "run", "slotsFree", "selected", "ended", "list", "coverage", "slow", "timed", "times", "clocks", "carried", "partial", "kind", "check", "why", "wholeSuite", "ranCases", "ranWhole", "caseTotal", "verdicts", "mainRun", "refused", "mainRed", "testFile", "noIssue", "beyond", "lane", "cardKind", "origin", "lockSec", "reloadSec", "bookSec", "willcheckLockSec", "willcheckSec","entry","speed", "testedits", "route", "speedcheck", "retriedWhy", "retriedBy", "waitSec", "wide", "pr", "doneLines", "ran", "checks", "mutation", "mutationResumes", "split", "grown", "rollout", "plan", "pick","lint", "stop", "pass", "rounds", "flaky", "waitFor", "log", "brokeMain", "class", "waitsOn", "resumed", "resumedFix", "resumedEmpty", "resumeLost", "port", "alsoUsed", "cacheFirst", "diag", "misses", "missModels", "proofLines", "waits", "before", "replaces", "slices", "handed", "tip", "done", "amend", "decision", "skipped", "wontfix"];
def steps: ["picked", "split", "worktree", "deps", "brief", "start", "build", "review", "test", "fix", "rebase", "filed", "landed", "closed", "blocked", "push", "pushed", "issue", "bugproof", "grown", "lint", "seats", "judge", "amend", "decision", "warm"];
# Each required field's own test.
def needok($k): if $k == "issue" then .issue | type == "number" elif $k == "time" then (try (.time | fromdate | type == "number") catch false)
  elif $k == "tokens" then .tokens | type == "object" and keys == ["claude", "codex"] and all(type == "number")
  elif $k == "step" then .step | IN(steps[]) else .[$k] | type == "string" end;
def ok: . as $r | (keys - known) == need
        and all(need[]; . as $k | $r | needok($k))
        # A bugproof line: the bug-card check was skipped (bugproof.sh bugproof()), its reason saying why; or a speed-up card's check
        # held (ok) or not (fail), with its file's CPU seconds on record and now (speedproof.sh speedproof(), optproof()), and the fix
        # it made with the test files it added or changed (a line written before the fix was recorded has neither); or
        # test.command, given the check's test files, ran far more (wide: {given, ran, command}).
        and (.wide == null or (.step == "bugproof" and .result == "wide" and (.wide | type == "object" and keys == ["command", "given", "ran"]
          and (.command | type == "string") and ([.given, .ran] | all(type == "number")))))
        and (.step != "bugproof" or (.result == "skipped" and .speed == null) or (.result == "wide" and .speed == null and .wide != null) or ((.result | IN("ok", "fail"))
          and (.speed | type == "object" and (.file | type == "string") and ([.before, .after] | all(. == null or type == "number"))
            and (keys == ["after", "before", "file"] or (keys == ["after", "before", "file", "fix", "into"]
              and (.fix | IN("sped up", "split", "merged", "deleted")) and (.into | type == "array" and all(.[]; type == "string")))))))
        and (.speed == null or .step == "bugproof")
        and (.step != "start" or (.of | IN("build", "review", "fix", "test", "file", "land", "rebase", "split")))
        # A judge line (reviewlines(), lib/card.sh): the judge of a review, result failed with its reason when it failed.
        and (.step != "judge" or (.of == "review" and (.result | IN("ok", "failed"))))
        # A warm line (warmstop(), lib/claudelast.sh): one keep-warm ping of a review pass, result failed when it got no answer.
        and (.step != "warm" or (.result | IN("ok", "failed")))
        # port: the rebase line of a card's automatic port (landconflict(), lib/cardland.sh).
        and (.port == null or (.step == "rebase" and .port == true))
        # A land step's start line that opens a card's wait for a release run (releasewait(), lib/push.sh) or for
        # another card's landing turn (landwait(), lib/claim.sh); any step's start line that opens a card's wait for room
        # under the card cap (caphold(), lib/cardland.sh).
        and (.waitFor == null or (.step == "start" and ((.of == "land" and (.waitFor | IN("release", "turn"))) or .waitFor == "cap")))
        and (.counts // {P0: 0, P1: 0, P2: 0, P3: 0} | type == "object" and keys == ["P0", "P1", "P2", "P3"] and all(type == "number"))
        and (.created // "" | type == "string")
        # done: a split part shut as done on main (partdone(), lib/partwait.sh) lands with done "main", no commit and no product.
        and (.step != "landed" or ((.sha | length) > 0 and (.product | type == "boolean") and .done == null) or (.done == "main" and .sha == "" and .product == null))
        and (.done == null or (.step == "landed" and .done == "main"))
        and (.followups // [] | type == "array" and all(type == "number"))
        # outside: on a filed line, the findings the judge found outside the card's change, each with the follow-up filed
        # for it (followups(), lib/followups.sh): its issue number, or the id of a follow-up card with no GitHub issue.
        and (.outside == null or (.step == "filed" and (.outside | type == "array" and length > 0
          and all(type == "object" and keys == ["finding", "issue"] and (.finding | type == "string") and (.issue | type | IN("number", "string"))))))
        # rollout: the rollout actions a review named, or a landed card carries (rollouts(), lib/prompts.sh); [] on the
        # review line of a GO of the whole change that named none (card()).
        and (.rollout == null or ((.step | IN("review", "landed")) and (.step == "review" or (.rollout | length > 0))
          and (.rollout | type == "array" and all(type == "object" and keys == ["action", "fails", "place"] and all(type == "string")))))
        and (.visible // "" | type == "string") and (.branch // "" | type == "string") and (.base // "" | type == "string") and (.mainRed // "" | type == "string")
        # tip: a land-branch card's picked line names the branch's commit it lands (pickbranch(), lib/lane.sh).
        and (.tip == null or (.step == "picked" and (.tip | type == "string" and test("^([0-9a-f]{40}|[0-9a-f]{64})$"))))
        # testFile: a Tests page card's picked line names its test file (testpick(), lib/testaction.sh).
        and (.testFile == null or (.step == "picked" and (.testFile | type == "string")))
        # noIssue: the picked line of another card with no GitHub issue (a Foreman order, a review follow-up, a release fix card or a split part) names what the Board shows it as.
        and (.noIssue == null or (.step == "picked" and (.noIssue | type == "string")))
        and (.model // "" | type == "string") and (.effort // "" | type == "string") and (.head // "" | type == "string") and (.unread // "" | type == "string")
        and (.patch // "" | type == "string") and (.main // "" | type == "string") and (.seen // "" | type == "string")
        # tree: on a review line, the staged tree it read, which a ref keeps (heldtree(), lib/claim.sh), for a judge replay (lib/replay.sh).
        and (.tree // "" | type == "string")
        # route: the route a Claude or Codex session took when a proxy is set (session1(), claudereview(), codexreview()).
        and (.route // "proxy" | IN("proxy", "subscription"))
        # reused: a test line's says it reused a pass (true); a review line's is the time of the review it reuses.
        and (if .step == "test" then (.reused // false | type == "boolean") else (.reused // "2000-01-01T00:00:00Z" | fromdate | type == "number") end)
        and (.retriedAt // "2000-01-01T00:00:00Z" | fromdate | type == "number")
        # judgedAt: when a judge's call ended (judged(), lib/review.sh), on its judge line.
        and (.judgedAt // "2000-01-01T00:00:00Z" | fromdate | type == "number")
        # pingedAt: when a keep-warm ping ended (warmping(), lib/claudelast.sh), on its warm line alone.
        and ((has("pingedAt") | not) or (.step == "warm" and (.pingedAt | type == "string") and (.pingedAt | fromdate | type == "number")))
        # speedcheck: the version of the speed check that blocked the card; retriedWhy: why the loop retried it itself;
        # retriedBy: who gave it back (retry(), lib/issues.sh).
        and (.speedcheck // 0 | type == "number") and (.retriedWhy // "" | type == "string") and (.retriedBy // "" | type == "string")
        # waitSec: the seconds a landed or blocked card waited on other cards and for main to change (card(), block()).
        and (.waitSec // 0 | type == "number")
        # waits: the waits of a step line that is not a start line, one {name, sec} a name (line(), lib/records.sh).
        and ((has("waits") | not) or (.step != "start" and (.waits | type == "array" and length > 0 and all(.[]; type == "object" and keys == ["name", "sec"] and (.name | type == "string") and (.sec | type == "number")))))
        # brokeMain: a test line's card whose landing turned main red (verdicts()); class: a blocked line's block class (block()).
        and (.brokeMain == null or (.step == "test" and (.brokeMain | type == "string")))
        and (.class == null or (.step == "blocked" and (.class | type == "string")))
        # waitsOn: the sibling card, shut without landing, a blocked card with no GitHub issue waits on (partshut(), lib/partwait.sh).
        and (.waitsOn == null or (.step == "blocked" and (.waitsOn | type == "string")))
        # doneLines: the reply's D<n> lines on a session's line with a Done-when check (checked(), lib/donewhen.sh).
        and (.doneLines // [] | type == "array" and all(type == "string"))
        # checks: a test line of a Test step the project's checks ended before any test ran (card(), donewhen.sh treecheck()).
        and (.checks // true | . == true)
        # before: a test line, or the start line of the test step, of the run before the card's first review session (pretest(), lib/cardland.sh).
        and (.before == null or ((.step == "test" or (.step == "start" and .of == "test")) and .before == "review"))
        # pr: the pull request a pushed line's push went into, with the rule Land as pr (pushone(), lib/push.sh).
        and (.pr // 0 | type == "number")
        # flaky: a pushed line's push went on over a pre-push hook that failed naming test files that each passed alone:
        # the files, and the issues that hold them (pushone(), lib/push.sh; flakypush(), lib/flaky.sh).
        and (.flaky == null or (.step == "pushed" and (.flaky | type == "object" and keys == ["files", "issues"]
          and (.files | type == "array" and length > 0 and all(type == "string")) and (.issues | type == "array" and all(type == "number")))))
        # cost: the dollars an OpenCode review's own usage report gave (OCREVIEWREAD).
        and (.sec // 0 | type == "number") and (.cost // 0 | type == "number") and (.limit // 0 | type == "number") and (.depth // 0 | type == "number") and (.yesFrom // 0 | type == "number") and (.stalls // 0 | type == "number") and (.resumed // 0 | type == "number") and (.resumedFix // true | type == "boolean") and (.resumedEmpty // true | type == "boolean") and (.resumeLost // true | type == "boolean")
        and (.paths // [] | type == "array" and all(type == "string")) and (.batch // [] | type == "array" and all(type == "string"))
        and (.pid // 0 | type == "number") and (.repo // "" | type == "string") and (.started // "" | type == "string") and (.tail // "" | type == "string")
        and (.account // "" | type == "string") and (.reviewAccount // "" | type == "string") and (.engine // "" | type == "string")
        # alsoUsed: what an earlier try on another model counted (BOTHTRIES, APIFOLD), [{model, usage, stats}], stats the
        # models that try said ran it ({byModel, models}), when it said.
        and (.alsoUsed // [] | type == "array" and all(type == "object" and (.model | type == "string") and (.usage | type == "object")
          and (.stats // {} | type == "object")))
        # cacheFirst: the cache read and write tokens of a Claude session's first answer that has usage (SESSIONREAD).
        and (.cacheFirst // {read: 0, write: 0} | type == "object" and keys == ["read", "write"] and all(type == "number"))
        and (.diag // {} | diagok)
        # misses: a Claude step's prompt-cache misses by cause, each a count and the tokens written again (cachemisses(), lib/claudelast.sh).
        and (.misses == null or (.misses | type == "object" and keys == ["prefix", "tool", "wait"]
          and all(type == "object" and keys == ["n", "tokens"] and all(type == "number"))))
        # missModels: the models of the tries whose misses a step sums (addmisses(), jq/tryfold.jq).
        and (.missModels // [] | type == "array" and all(type == "string"))
        and (.stats // {} | type == "object") and (.judge // {} | type == "object") and (.firstTry // {} | type == "object") and (.spent // {step: "build"} | type == "object" and (.step | IN("build", "fix", "rebase", "review")))
        and (.tests // {} | type == "object" and all(. == null or type == "number"))
        # A NO-GO review's findings that came back after a fix round (card.sh): each its id and how many fix rounds.
        and (.survived // [] | type == "array" and all(.[]; type == "object" and (.id | type == "string") and (.rounds | type == "number")))
        # A NO-GO review that found more of the same kind after a fix round (donewhen.sh sameclass()): only ever true.
        and ((has("sameClass") | not) or .sameClass == true)
        # A review that was given the security check (card.sh cardreview(), lib/trust.sh): only ever true, on a review line.
        and ((has("trust") | not) or (.trust == true and .step == "review"))
        # What a review read (card.sh cardreview()): the whole change, the fix alone (fixonly()) or a last review it reuses; on a review line.
        and ((has("scope") | not) or (.step == "review" and (.scope | IN("whole", "fix", "reused"))))
        # A review of a port's difference from its kept patch (card.sh cardreview()): only ever true, on a review line
        # with no scope. A name of its own, not a scope: an older check knows scope and would set such a line aside
        # as bad, where a name it does not know leaves the line for a newer reader (kind, below).
        and ((has("portDiff") | not) or (.portDiff == true and .step == "review" and (has("scope") | not)))
        # Why the fix loop ended (card.sh, loopstop()), on the review that ended it and the filed line, with the
        # reviews counted then: this card's (pass) and its earlier cards' (rounds).
        and (has("stop") | not) == ((has("pass") or has("rounds")) | not)
        and (.stop == null or ((.step | IN("review", "filed")) and (.stop | IN("go", "max-reviews", "rebased", "test-fix", "lint-fix", "land", "repeat", "new-p2"))
          and ([.pass, .rounds] | all(type == "number" and . >= 0))))
        # A review's answers on the findings fix rounds were told (card.sh, donewhen.sh answers()): each its id, answer and first record.
        and (.answers // [] | type == "array" and all(.[]; type == "object" and (.id | type == "string") and (.answer | type == "string") and (.first | type == "object")))
        and ([.wait, .slotWait, .run, .slotsFree] | all(. == null or type == "number"))
        # A test line's slot waits and its runs' end (testrec(), lib/testrun.sh), on no other step.
        and (.slotWaitAt == null or (.step == "test" and (.slotWaitAt | waitpairs))) and (.runEnd == null or (.step == "test" and (.runEnd | type == "number")))
        and (.selected // {files: null, filesOf: null, cases: null, casesOf: null} | type == "object" and keys - ["kept"] == ["cases", "casesOf", "files", "filesOf"] and all(. == null or type == "number"))
        # The cases the run counted as it ran them (testrec()): a whole number above 0, or no field.
        and ((has("caseTotal") | not) or (.caseTotal | type == "number" and . > 0 and . == floor))
        and (.ended // "passed" | IN("passed", "failed", "killed", "timed out", "nothing selected"))
        # How a test step's first run picked its files (testlist(), testrun.sh): the whole suite and why, or the
        # changed tests, how many and by what (the test map or names), with the map's age when known.
        and (.list // {mode: "whole", why: ""} | type == "object" and ((.mode == "whole" and (.why | type == "string"))
          or (.mode == "changed" and (.files | type == "number") and (.by | type == "string") and (.age // 0 | type == "number"))))
        # The changed lines no test reached, from the run's coverage report (uncovered(), testlist.sh), or why unknown.
        and (.coverage // {unknown: ""} | type == "object" and (if has("unknown") then keys == ["unknown"] and (.unknown | type == "string")
          else keys == ["checked", "count", "uncovered"] and ([.count, .checked] | all(type == "number"))
            and (.uncovered | type == "array" and all(type == "object" and keys == ["file", "lines"] and ([.file, .lines] | all(type == "string")))) end))
        # The test files over the CPU budget, on a line written while test files had one (none is written now, #349):
        # before and finding only of a file the card changed; no cpu on a line written while the budget was clock
        # seconds. The records still hold such lines.
        and (.slow // [] | type == "array" and all(type == "object" and (.file | type == "string") and ([.sec, .budget, .cpu // 0] | all(type == "number"))
          and (.changed | type == "boolean") and (.before // 0 | type == "number") and (.finding // false | type == "boolean")
          and (.from // "" | type == "string") and (keys - ["before", "finding", "cpu", "from"] == ["budget", "changed", "file", "sec"])))
        # The CPU seconds of every test file the run timed (testlist.sh slowtests()), {file: cpu}: a later card's before.
        and (.times // {} | type == "object" and all(type == "number"))
        # The clock seconds of the same files (testlist.sh slowtests()), {file: sec}: the snapshot's tests part.
        and (.clocks // {} | type == "object" and all(type == "number"))
        # The files an earlier step timed and this one kept as passed, not run (testlist.sh carriedrec()).
        and (.carried // [] | type == "array" and all(type == "string"))
        # The files the step ran only some cases of, and timed none of (testlist.sh partran()).
        and (.partial // [] | type == "array" and all(type == "string"))
        # Why each test file ran (testrec()), {file: [reasons]}; wholeSuite: the run ran every engine case file.
        and (.why // {} | type == "object" and all(type == "array" and all(type == "string")))
        and (.wholeSuite // true | . == true)
        # The files a run began (testrec()): why may name files it kept off.
        and (.ran // [] | type == "array" and all(type == "string"))
        # The cases a run of only part of a file selected (testrec()), {file: [cases]}.
        and (.ranCases // {} | type == "object" and all(type == "array" and all(type == "string")))
        # The files of ranCases whose case lines name every case the file holds (testrec()): each was run whole.
        and (.ranWhole // [] | type == "array" and all(type == "string"))
        # A test line of a run the owner's skip-tests ended (lib/skiptests.sh): skipped "owner", on a skipped (land) or a failed (fix) line alone.
        and (.skipped == null or (.step == "test" and .skipped == "owner" and (.result | IN("skipped", "fail"))))
        # The Test step's mutation check (mutgate(), lib/mutate.sh), on a test line; a build or fix session's
        # (mutsession()) on its build or fix line, with mutationResumes, how many times the session was resumed.
        and ((.mutation // null) == null or (.step | IN("test", "build", "fix"))) and (.mutation // [] | mutfiles)
        and ((.mutationResumes // null) == null or ((.step | IN("build", "fix")) and (.mutationResumes | type == "number" and . >= 0 and . == floor) and (.mutation // null) != null))
        # A full run the test step refused (tests()): "refused full run: <why>".
        and (.refused // "refused full run: " | type == "string" and startswith("refused full run: "))
        # A picked line's slot beyond the cap (pick(): a main-red fix, issue 612, or an issue of the control record's now): why it took one.
        and (.beyond // "main is red" | IN("main is red", "control now"))
        # A picked line's lane (a whole number from 1) and its card's kind (pick(): lib/cardlanes.sh).
        and (.lane // 1 | type == "number" and . >= 1 and . == floor)
        and (.cardKind // "issue" | IN("issue", "followup", "test", "red", "release", "hand", "heal"))
        # A picked line's origin (cardorigin(), lib/cardlanes.sh; read by origin, jq/metrics.jq), when it names one.
        and (.origin // "other" | IN("github-issue", "split-slice", "review-followup", "main-red", "release-fix", "other"))
        # A picked line's seconds the pick held the records' lock (line(), lockedfor(): lib/records.sh), 0 or more.
        and ((has("lockSec") | not) or (.step == "picked" and (.lockSec | type == "number" and . >= 0)))
        # A start line's seconds its code reload took (began(), lib/card.sh), 0 or more.
        and ((has("reloadSec") | not) or (.step == "start" and (.reloadSec | type == "number" and . >= 0)))
        # A build or fix line's seconds willcheck() waited for the records' lock and read and filtered them (willtimed(), lib/willcheck.sh), 0 or more.
        and ((has("willcheckLockSec") | not) or (.step == "build" or .step == "fix") and (.willcheckLockSec | type == "number" and . >= 0))
        and ((has("willcheckSec") | not) or (.step == "build" or .step == "fix") and (.willcheckSec | type == "number" and . >= 0))
        # A Tests page card's picked line: the id of the entry it was picked from (testpick()).
        and (.entry // "" | type == "string")
        # The times of the test files the card changed (testlist.sh slowtests()): cpu null when the runner gave none.
        and (.timed // [] | type == "array" and all(type == "object" and keys == ["cpu", "file", "sec"] and (.file | type == "string")
          and (.sec | type == "number") and (.cpu | . == null or type == "number")))
        # A failed push line's kind (push()): its check failed, or anything else did; a check failure names the check.
        # log: the path of the push's own log.
        and (.kind // "transport" | IN("check", "transport")) and (.check // "" | type == "string") and (.log // "" | type == "string")
        and (.failures // {of: null, files: [], timeout: null} | fails)
        # Each failure's verdict (mainred.sh verdicts()), and the run of the failing cases on main.
        and (.verdicts // [] | type == "array" and all(type == "object" and keys == ["case", "verdict"] and (.case | type == "string") and (.verdict | IN("card", "main", "machine", "flaky"))))
        and (.mainRun // {sha: "", sec: 0, exit: 0} | type == "object" and keys == ["exit", "sec", "sha"] and (.sha | type == "string") and ([.sec, .exit] | all(type == "number")))
        # A run that went again (tests()): the first run's exit and failures, and the end of its output.
        and (.rerun // {exit: 1, failures: {of: null, files: [], timeout: null}} | type == "object" and (keys - ["tail"]) == ["exit", "failures"] and (.exit | type == "number") and (.failures | fails)
          and (.tail // "" | type == "string"))
        and (.doneWhen // {items: 0, met: 0, failed: []} | type == "object" and (keys - ["notes"]) == ["failed", "items", "met"]
          and (.items | type == "number") and (.met | type == "number") and (.failed | type == "array" and all(type == "string"))
          and ((has("notes") | not) or (.notes | type == "array" and all(type == "string"))))
        # Each Done-when item of the check (donewhen.sh donewhen()): the issue's text and the reply's D<n> line; and the D<n> a review
        # said hold (its DONE-WHEN lines).
        and (.doneWhenItems // [] | type == "array" and all(type == "object" and keys == ["n", "said", "text"] and (.n | type == "number")
          and (.text | type == "string") and (.said | . == null or type == "string")))
        and (.doneWhenHolds // [] | type == "array" and all(type == "number"))
        # The lines a review's findings cite, from the tree it read (excerpts(), lib/review.sh).
        and (.excerpts // [] | type == "array" and all(type == "object" and keys == ["at", "from", "lines", "side"]
          and (.at | type == "string") and (.from | type == "number") and (.side == "new" or .side == "old" or .side == "fix")
          and (.lines | type == "array" and all(type == "string"))))
        # proofLines: on a review line, how many findings' proofs quote a line the staged tree has (match), another text or no
        # such line (differs), or no quote (none) (proofline(), lib/donewhen.sh).
        and (.proofLines == null or (.step == "review" and (.proofLines | type == "object" and keys == ["differs", "match", "none"] and all(type == "number"))))
        # bookSec: on a review line, its seconds outside the reviewer's and the judge's calls (bookstamp(), lib/records.sh), 0 or more.
        and ((has("bookSec") | not) or (.step == "review" and (.bookSec | type == "number" and . >= 0)))
        # What a landed card did to the test files main had (testedits()): counts null on a file it could not read.
        and (.testedits // [] | type == "array" and all(type == "object" and keys == ["casesDeleted", "changedExpected", "file", "read", "removedAsserts", "skipsAdded", "timeoutsRaised"]
          and (.file | type == "string") and (.read | type == "boolean") and (.read as $read
          | [.removedAsserts, .changedExpected, .skipsAdded, .timeoutsRaised, .casesDeleted] | all(if $read then type == "number" else . == null end))))
        and (.diff // {files: 0, added: 0, removed: 0} | type == "object" and keys == ["added", "files", "removed"] and all(type == "number"))
        # A split line (splitcheck(), lib/slices.sh): kept or split, the rule's setting, the issue's text and size,
        # the verdict and why, the slices of a split, the issues filed for them and whether they started held (On), the
        # labels of each part made a card with no GitHub issue, by its id (splitcards(); partrestore() reads them), the
        # card whose unrecorded plan this card finished or ended (resumed), the answer that broke the rules, forced: true
        # when the check was made for an issue with two blocked cards. The plan: on the
        # start line of the filing, the split it files and whether its slices are cards with no GitHub issue. Replaces:
        # on the start line of a grown change's filing (growcheck()), the earlier slices it closes, each {n, files}; slices,
        # beside it, the slices it files, each {files} (growopen(), growleft()). Handed:
        # on a start line of a filing (growresume()), the slices that a card closed and stopped before it recorded, each
        # {n, files, to}: the files of it whose holds and waits this card handed to the slices filed in their place, and
        # those slices (to, which a line written before it was recorded has not).
        # A card's pick (modelpick(), lib/modelpick.sh), on each of its lines from the pick on: its group, the
        # builder chosen, by whom, whether it is a trial, and the rule's setting; on a trial card, the pipeline files its
        # change touches (trialflag()), when there are any; on a card of a promoted group on the challenger
        # (pickpromote()), promoted: true; on a card of the rule On that is not a trial, the reviewer and judge seats
        # the owner promoted from a replay result (pickseats()), seats; asked, the judge's pick of the three seats
        # (pickjudge()): {failed: why}, or each seat {model, effort, why, asked: {model, effort} as the judge gave them,
        # clamp: why the pack moved it} or {why, asked, clamp} (no model allowed), model, the judge's, and guard, why
        # the card kept its seats (at the weekly limit guard); on a trial card, trialEffort, the effort it builds at; on a
        # card that builds on the judge's builder (pickjudge()), judged: true.
        and (.pick == null or (.pick | type == "object" and (keys - ["pipeline", "promoted", "seats", "asked", "trialEffort", "judged"]) == ["by", "choice", "group", "mode", "trial"] and (.group | type == "string")
          and ((has("asked") | not) or (.asked | type == "object" and (if has("failed") then keys == ["failed"] and (.failed | type == "string")
            else (keys - ["guard"]) == ["builder", "judge", "model", "reviewer"] and (.model | type == "string") and (.guard == null or (.guard | type == "string"))
              and all(.builder, .reviewer, .judge; type == "object"
              and (if has("model") then (keys - ["clamp"]) == ["asked", "effort", "model", "why"] and (.model | type == "string") and (.effort == null or (.effort | type == "string"))
                and (.why == null or (.why | type == "string")) and (.asked | type == "object" and keys == ["effort", "model"])
                and (.clamp == null or (.clamp | type == "string")) else keys == ["asked", "clamp", "why"] and (.clamp | type == "string") end)) end)))
          and ((has("trialEffort") | not) or (.trial == true and (.trialEffort | type == "string")))
          and (.pipeline == null or (.trial and (.pipeline | type == "array" and length > 0 and all(type == "string"))))
          and ((has("promoted") | not) or (.promoted == true and .trial == false))
          and ((has("judged") | not) or (.judged == true and .trial == false and .mode == "on" and .by == "auto"))
          and ((has("seats") | not) or (.trial == false and .mode == "on" and (.seats | type == "object" and length > 0 and all(keys[]; IN("reviewer", "judge"))
            and all(.[]; type == "object" and keys == ["effort", "model"] and all(.[]; type == "string")))))
          and (.choice | type == "object" and keys == ["effort", "model"] and (.model | type == "string") and (.effort == null or (.effort | type == "string")))
          and (.by | IN("owner", "auto")) and (.trial | type == "boolean") and (.mode | IN("shadow", "on"))))
        and ((.step == "split") == (.split != null))
        # A split part's amend (partamend(), lib/partwait.sh), on its split card: the part's entry id, its card (null
        # when not picked yet), the items replaced and the new ones (1 or more).
        and ((.step == "amend") == (.amend != null))
        and (.amend == null or (.result == "ok" and (.amend | type == "object" and keys == ["card", "entry", "new", "old"] and (.entry | type == "string")
          and (.card == null or (.card | type == "string")) and ([.old, .new] | all(type == "array" and all(.[]; type == "string"))) and .new != [])))
        # A build session's question to the owner (askowner(), lib/decision.sh): its question and 2 to 4 options.
        and ((.step == "decision") == (.decision != null))
        and (.decision == null or (.result == "ok" and (.decision | type == "object" and keys == ["options", "question"] and (.question | type == "string")
          and (.options | type == "array" and length >= 2 and length <= 4 and all(.[]; type == "string")))))
        # The owner's answer that ends the card with no change (askowner(), lib/decision.sh), on the build line it resumed.
        and (.wontfix == null or (.step == "build" and .result == "ok" and (.wontfix | type == "string")))
        and (.plan == null or (.step == "start" and .of == "file" and (.plan | type == "object" and keys == ["cards", "split"]
          and (.cards | type == "boolean") and (.split | type == "object" and .verdict == "split" and (.slices | type == "array")))))
        and (.replaces == null or (.step == "start" and .of == "file" and (.replaces | type == "array"
          and all(type == "object" and (keys == ["files", "n"] or (keys == ["files", "n", "open"] and .open == true)) and (.n | type == "number")
            and (.files | type == "array" and all(type == "string"))))))
        and (.slices == null or (.step == "start" and .of == "file" and (.replaces | type == "array") and (.slices | type == "array" and length > 0
          and all(type == "object" and keys == ["files"] and (.files | type == "array" and length > 0 and all(type == "string"))))))
        and (.handed == null or (.step == "start" and .of == "file" and (.handed | type == "array" and length > 0
          and all(type == "object" and (keys - ["to"]) == ["files", "n"] and (.n | type == "number") and (.files | type == "array" and length > 0 and all(type == "string"))
            and ((has("to") | not) or (.to | type == "array" and length > 0 and all(type == "number")))))))
        and (.split == null or ((.result | IN("kept", "split")) and (.split | type == "object"
          and (keys - ["slices", "filed", "cards", "held", "resumed", "answer", "forced", "labels"]) == ["hash", "mode", "size", "verdict", "why"]
          and ((has("labels") | not) or (.labels | type == "object" and all(type == "array" and all(type == "string"))))
          and (.resumed // "" | type == "string") and ((has("forced") | not) or .forced == true)
          and (.held // false | type == "boolean")
          and (.mode | IN("shadow", "on")) and ([.hash, .why, .answer // ""] | all(type == "string"))
          and (.verdict | IN("under", "keep", "split", "invalid", "failed")) and ((.verdict == "split") == ($r.result == "split"))
          and (.size | type == "object" and keys == ["areas", "chars", "doneWhen", "files"] and all(type == "number"))
          and (.slices // [] | type == "array" and all(type == "object" and keys == ["covers", "dependsOn", "doneWhen", "title"] and (.title | type == "string")
            and ([.covers, .dependsOn] | all(type == "array" and all(type == "number"))) and (.doneWhen | type == "array" and all(type == "string"))))
          and (.filed // [] | type == "array" and all(type == "number")) and (.cards // [] | type == "array" and all(type == "string")))))
        # A lint line (lintline(), lib/lint.sh): the gate's result, each command's result, seconds and findings of the
        # change, whether the tools ran as installed and the gate that ran it (a line written before the gate was
        # recorded has none).
        and ((.step == "lint") == (.lint != null))
        and (.lint == null or ((.result | IN("pass", "findings", "error")) and (.lint | type == "object" and (keys - ["gate"]) == ["asInstalled", "commands"]
          and (.gate == null or (.gate | IN("review", "land", "wait"))) and (.asInstalled | type == "boolean") and (.commands | type == "array" and all(type == "object" and (keys - ["reported", "why"]) == ["findings", "n", "result", "run", "sec"]
            and ([.findings, .n, .sec] | all(type == "number")) and ([.result, .run] | all(type == "string"))
            and (.why == null or (.why | type == "string"))
            and (.reported == null or (.reported | type == "array" and all(type == "object" and keys == ["file", "line", "text"] and (.line | type == "number") and ([.file, .text] | all(type == "string"))))))))))
        # A grown line (growcheck(), lib/slices.sh): a change past split.growFiles files, the judge's verdict on it, the
        # slices of a split, the issues filed for them and the files left (On), the open slices of earlier cards
        # closed in place of its slices (withdrawn, On), the cards made for a split part's slices (cards, On), the answer that broke the rules.
        and ((.step == "grown") == (.grown != null))
        and (.grown == null or ((.result | IN("kept", "split")) and (.grown | type == "object"
          and (keys - ["core", "slices", "filed", "cards", "withdrawn", "after", "answer"]) == ["files", "limit", "mode", "verdict", "why"]
          and (.cards // [] | type == "array" and all(type == "string"))
          and (.mode | IN("shadow", "on")) and ([.why, .answer // ""] | all(type == "string")) and ([.files, .limit, .after // 0] | all(type == "number"))
          and (.verdict | IN("keep", "split", "invalid", "failed")) and ((.verdict == "split") == ($r.result == "split"))
          and (.core // [] | type == "array" and all(type == "string"))
          and (.slices // [] | type == "array" and all(type == "object" and keys == ["dependsOn", "doneWhen", "files", "title"] and (.title | type == "string")
            and (.dependsOn | type == "array" and all(type == "number")) and ([.doneWhen, .files] | all(type == "array" and all(type == "string")))))
          and ([.filed, .withdrawn] | all(. // [] | type == "array" and all(type == "number"))))));
# Each known field's own type, whatever the step (the types pylib/schema.py's CardRecord gives them): ok tests each
# with the rules of its step; kind tests these alone on a line of a step this check does not know (a newer engine's),
# so that such a line with a known field of the wrong type is bad, and set aside, not unknown.
def typed:
  def alt(f): . == null or . == false or f;
  def strs: type == "array" and all(.[]; type == "string");
  def nums: type == "array" and all(.[]; type == "number");
  def date: type == "string" and (try (fromdate | type == "number") catch false);
  all(.sec, .cost, .limit, .depth, .yesFrom, .stalls, .resumed, .mutationResumes, .speedcheck, .waitSec, .pr, .pid; alt(type == "number"))
  and all(.visible, .branch, .base, .created, .model, .effort, .unread, .head, .started, .tail, .repo, .account, .reviewAccount,
    .engine, .patch, .main, .seen, .tree, .mainRed, .entry, .retriedWhy, .retriedBy, .log, .check; alt(type == "string"))
  and all(.paths, .batch, .carried, .partial, .ran, .ranWhole, .doneLines, .missModels; alt(strs)) and all(.followups, .doneWhenHolds; alt(nums))
  and all(.stats, .firstTry, .judge; alt(type == "object")) and all(.resumedFix, .resumedEmpty, .resumeLost; alt(type == "boolean"))
  and all(.testFile, .noIssue, .brokeMain, .class, .waitsOn; . == null or type == "string")
  and all(.wait, .slotWait, .run, .slotsFree; . == null or type == "number")
  and (.slotWaitAt | . == null or waitpairs) and (.runEnd | . == null or type == "number")
  and (.stop | . == null or IN("go", "max-reviews", "rebased", "test-fix", "lint-fix", "land", "repeat", "new-p2"))
  and (.waitFor | . == null or IN("release", "turn", "cap")) and (.before | . == null or . == "review") and (.done | . == null or . == "main")
  and (.skipped | . == null or . == "owner") and (.port | . == null or . == true)
  and (.ended | alt(IN("passed", "failed", "killed", "timed out", "nothing selected"))) and (.kind | alt(IN("check", "transport")))
  and (.beyond | alt(IN("main is red", "control now"))) and (.cardKind | alt(IN("issue", "followup", "test", "red", "release", "hand", "heal")))
  and (.origin | alt(IN("github-issue", "split-slice", "review-followup", "main-red", "release-fix", "other")))
  and (.route | alt(IN("proxy", "subscription"))) and all(.wholeSuite, .checks; alt(. == true))
  and ((has("sameClass") | not) or .sameClass == true) and ((has("trust") | not) or .trust == true)
  and ((has("scope") | not) or (.scope | IN("whole", "fix", "reused"))) and ((has("portDiff") | not) or .portDiff == true)
  and ((has("caseTotal") | not) or (.caseTotal | type == "number" and . > 0 and . == floor))
  and ((has("lockSec") | not) or (.lockSec | type == "number" and . >= 0))
  and ((has("reloadSec") | not) or (.reloadSec | type == "number" and . >= 0))
  and ((has("bookSec") | not) or (.bookSec | type == "number" and . >= 0))
  and ((has("willcheckLockSec") | not) or (.willcheckLockSec | type == "number" and . >= 0))
  and ((has("willcheckSec") | not) or (.willcheckSec | type == "number" and . >= 0))
  and (.retriedAt | alt(date)) and (.judgedAt | alt(date)) and ((has("pingedAt") | not) or (.pingedAt | date)) and (.reused | alt(type == "boolean" or date))
  and (.refused | alt(type == "string" and startswith("refused full run: "))) and (.lane | alt(type == "number" and . >= 1 and . == floor))
  and (.counts | alt(type == "object" and keys == ["P0", "P1", "P2", "P3"] and all(type == "number")))
  and (.tests | alt(type == "object" and all(. == null or type == "number")))
  and (.diff | alt(type == "object" and keys == ["added", "files", "removed"] and all(type == "number")))
  and (.spent | alt(type == "object" and (.step | IN("build", "fix", "rebase", "review"))))
  and (.doneWhen | alt(type == "object" and (keys - ["notes"]) == ["failed", "items", "met"] and ([.items, .met] | all(type == "number"))
    and (.failed | strs) and ((has("notes") | not) or (.notes | strs))))
  and (.doneWhenItems | alt(type == "array" and all(type == "object" and keys == ["n", "said", "text"] and (.n | type == "number")
    and (.text | type == "string") and (.said | . == null or type == "string"))))
  and (.excerpts | alt(type == "array" and all(type == "object" and keys == ["at", "from", "lines", "side"] and (.at | type == "string")
    and (.from | type == "number") and (.side | IN("new", "old", "fix")) and (.lines | strs))))
  and (.failures | alt(fails)) and (.mutation | alt(mutfiles))
  and (.rerun | alt(type == "object" and (keys - ["tail"]) == ["exit", "failures"] and (.exit | type == "number") and (.failures | fails)
    and (.tail | alt(type == "string"))))
  and (.survived | alt(type == "array" and all(.[]; type == "object" and (.id | type == "string") and (.rounds | type == "number"))))
  and (.answers | alt(type == "array" and all(.[]; type == "object" and (.id | type == "string") and (.answer | type == "string") and (.first | type == "object"))))
  and (.selected | alt(type == "object" and keys - ["kept"] == ["cases", "casesOf", "files", "filesOf"] and all(. == null or type == "number")))
  and (.list | alt(type == "object" and ((.mode == "whole" and (.why | type == "string"))
    or (.mode == "changed" and (.files | type == "number") and (.by | type == "string") and (.age | alt(type == "number"))))))
  and (.coverage | alt(type == "object" and (if has("unknown") then keys == ["unknown"] and (.unknown | type == "string")
    else keys == ["checked", "count", "uncovered"] and ([.count, .checked] | all(type == "number"))
      and (.uncovered | type == "array" and all(type == "object" and keys == ["file", "lines"] and ([.file, .lines] | all(type == "string")))) end)))
  and (.slow | alt(type == "array" and all(type == "object" and (.file | type == "string") and ([.sec, .budget, .cpu // 0] | all(type == "number"))
    and (.changed | type == "boolean") and (.before // 0 | type == "number") and (.finding // false | type == "boolean")
    and (.from // "" | type == "string") and (keys - ["before", "finding", "cpu", "from"] == ["budget", "changed", "file", "sec"]))))
  and (.timed | alt(type == "array" and all(type == "object" and keys == ["cpu", "file", "sec"] and (.file | type == "string")
    and (.sec | type == "number") and (.cpu | . == null or type == "number"))))
  and all(.times, .clocks; alt(type == "object" and all(type == "number"))) and all(.why, .ranCases; alt(type == "object" and all(strs)))
  and (.verdicts | alt(type == "array" and all(type == "object" and keys == ["case", "verdict"] and (.case | type == "string")
    and (.verdict | IN("card", "main", "machine", "flaky")))))
  and (.mainRun | alt(type == "object" and keys == ["exit", "sec", "sha"] and (.sha | type == "string") and ([.sec, .exit] | all(type == "number"))))
  and (.testedits | alt(type == "array" and all(type == "object" and keys == ["casesDeleted", "changedExpected", "file", "read", "removedAsserts", "skipsAdded", "timeoutsRaised"]
    and (.file | type == "string") and (.read | type == "boolean") and (.read as $read
    | [.removedAsserts, .changedExpected, .skipsAdded, .timeoutsRaised, .casesDeleted] | all(if $read then type == "number" else . == null end)))))
  and (.alsoUsed | alt(type == "array" and all(type == "object" and (.model | type == "string") and (.usage | type == "object") and (.stats | alt(type == "object")))))
  and (.cacheFirst | alt(type == "object" and keys == ["read", "write"] and all(type == "number")))
  and (.diag | alt(diagok))
  and (.misses | . == null or (type == "object" and keys == ["prefix", "tool", "wait"] and all(type == "object" and keys == ["n", "tokens"] and all(type == "number"))))
  and (.proofLines | . == null or (type == "object" and keys == ["differs", "match", "none"] and all(type == "number")))
  and (.outside | . == null or (type == "array" and length > 0
    and all(type == "object" and keys == ["finding", "issue"] and (.finding | type == "string") and (.issue | type | IN("number", "string")))))
  and (.rollout | . == null or (type == "array" and all(type == "object" and keys == ["action", "fails", "place"] and all(type == "string"))))
  and (.tip | . == null or (type == "string" and test("^([0-9a-f]{40}|[0-9a-f]{64})$")))
  and ((has("waits") | not) or (.waits | type == "array" and length > 0 and all(.[]; type == "object" and keys == ["name", "sec"] and (.name | type == "string") and (.sec | type == "number"))))
  and (.flaky | . == null or (type == "object" and keys == ["files", "issues"] and (.files | strs and length > 0) and (.issues | nums)))
  and (.speed | . == null or (type == "object" and (.file | type == "string") and ([.before, .after] | all(. == null or type == "number"))
    and (keys == ["after", "before", "file"] or (keys == ["after", "before", "file", "fix", "into"] and (.fix | IN("sped up", "split", "merged", "deleted")) and (.into | strs)))))
  and (.wide | . == null or (type == "object" and keys == ["command", "given", "ran"] and (.command | type == "string") and ([.given, .ran] | all(type == "number"))))
  and (.amend | . == null or (type == "object" and keys == ["card", "entry", "new", "old"] and (.entry | type == "string")
    and (.card == null or (.card | type == "string")) and ([.old, .new] | all(strs)) and .new != []))
  and (.decision | . == null or (type == "object" and keys == ["options", "question"] and (.question | type == "string")
    and (.options | strs and length >= 2 and length <= 4)))
  and (.wontfix | . == null or type == "string")
  and (.plan | . == null or (type == "object" and keys == ["cards", "split"] and (.cards | type == "boolean")
    and (.split | type == "object" and .verdict == "split" and (.slices | type == "array"))))
  and (.replaces | . == null or (type == "array" and all(type == "object" and (keys == ["files", "n"] or (keys == ["files", "n", "open"] and .open == true))
    and (.n | type == "number") and (.files | strs))))
  and (.slices | . == null or (type == "array" and length > 0 and all(type == "object" and keys == ["files"] and (.files | strs and length > 0))))
  and (.handed | . == null or (type == "array" and length > 0 and all(type == "object" and (keys - ["to"]) == ["files", "n"] and (.n | type == "number")
    and (.files | strs and length > 0) and ((has("to") | not) or (.to | nums and length > 0)))))
  and (.split | . == null or (type == "object" and (keys - ["slices", "filed", "cards", "held", "resumed", "answer", "forced", "labels"]) == ["hash", "mode", "size", "verdict", "why"]
    and ((has("labels") | not) or (.labels | type == "object" and all(strs))) and (.resumed | alt(type == "string"))
    and ((has("forced") | not) or .forced == true) and (.held | alt(type == "boolean")) and (.mode | IN("shadow", "on"))
    and ([.hash, .why, .answer // ""] | all(type == "string")) and (.verdict | IN("under", "keep", "split", "invalid", "failed"))
    and (.size | type == "object" and keys == ["areas", "chars", "doneWhen", "files"] and all(type == "number"))
    and (.slices | alt(type == "array" and all(type == "object" and keys == ["covers", "dependsOn", "doneWhen", "title"] and (.title | type == "string")
      and ([.covers, .dependsOn] | all(nums)) and (.doneWhen | strs))))
    and (.filed | alt(nums)) and (.cards | alt(strs))))
  and (.lint | . == null or (type == "object" and (keys - ["gate"]) == ["asInstalled", "commands"] and (.gate | . == null or IN("review", "land", "wait"))
    and (.asInstalled | type == "boolean") and (.commands | type == "array" and all(type == "object" and (keys - ["reported", "why"]) == ["findings", "n", "result", "run", "sec"]
      and ([.findings, .n, .sec] | all(type == "number")) and ([.result, .run] | all(type == "string")) and (.why | . == null or type == "string")
      and (.reported | . == null or (type == "array" and all(type == "object" and keys == ["file", "line", "text"] and (.line | type == "number") and ([.file, .text] | all(type == "string")))))))))
  and (.grown | . == null or (type == "object" and (keys - ["core", "slices", "filed", "cards", "withdrawn", "after", "answer"]) == ["files", "limit", "mode", "verdict", "why"]
    and (.cards | alt(strs)) and (.mode | IN("shadow", "on")) and ([.why, .answer // ""] | all(type == "string")) and ([.files, .limit, .after // 0] | all(type == "number"))
    and (.verdict | IN("keep", "split", "invalid", "failed")) and (.core | alt(strs))
    and (.slices | alt(type == "array" and all(type == "object" and keys == ["dependsOn", "doneWhen", "files", "title"] and (.title | type == "string")
      and (.dependsOn | nums) and ([.doneWhen, .files] | all(strs)))))
    and ([.filed, .withdrawn] | all(alt(nums)))))
  and (.pick | . == null or (type == "object" and (keys - ["pipeline", "promoted", "seats", "asked", "trialEffort", "judged"]) == ["by", "choice", "group", "mode", "trial"] and (.group | type == "string")
    and ((has("asked") | not) or (.asked | type == "object" and (if has("failed") then keys == ["failed"] and (.failed | type == "string")
      else (keys - ["guard"]) == ["builder", "judge", "model", "reviewer"] and (.model | type == "string") and (.guard == null or (.guard | type == "string"))
        and all(.builder, .reviewer, .judge; type == "object"
        and (if has("model") then (keys - ["clamp"]) == ["asked", "effort", "model", "why"] and (.model | type == "string") and (.effort == null or (.effort | type == "string"))
          and (.why == null or (.why | type == "string")) and (.asked | type == "object" and keys == ["effort", "model"])
          and (.clamp == null or (.clamp | type == "string")) else keys == ["asked", "clamp", "why"] and (.clamp | type == "string") end)) end)))
    and ((has("trialEffort") | not) or (.trial == true and (.trialEffort | type == "string")))
    and (.pipeline == null or (.trial and (.pipeline | strs and length > 0)))
    and ((has("promoted") | not) or (.promoted == true and .trial == false))
    and ((has("judged") | not) or (.judged == true and .trial == false and .mode == "on" and .by == "auto"))
    and ((has("seats") | not) or (.trial == false and .mode == "on" and (.seats | type == "object" and length > 0 and all(keys[]; IN("reviewer", "judge"))
      and all(.[]; type == "object" and keys == ["effort", "model"] and all(.[]; type == "string")))))
    and (.choice | type == "object" and keys == ["effort", "model"] and (.model | type == "string") and (.effort == null or (.effort | type == "string")))
    and (.by | IN("owner", "auto")) and (.trial | type == "boolean") and (.mode | IN("shadow", "on"))));
def good: try ok catch false;
# The field refused: one the list does not know, then a required one missing, then the first other field whose removal
# makes the record pass, then the first required one other than the step whose own test fails, then, on a line of a
# step this check does not know (a newer engine's), the first other field not of its type (typed, the field alone);
# else the step, whose fields together fail. Bug: such a line with sec "9" was said to fail at its step.
def why: if type != "object" then "(not an object)" else . as $r
  | first((keys - known - need)[], (need - keys)[], ((keys - need)[] | select(. as $k | $r | del(.[$k]) | good)),
      (need[] | select(. != "step" and (. as $k | $r | needok($k) | not))),
      (select(.step | type == "string" and (IN(steps[]) | not)) | (keys - need)[] | select(. as $k | {($k): $r[$k]} | try typed catch false | not)),
      "step") end;
# The kind of a refusal: unknown when only a name this check does not know refuses the record (a newer engine wrote it):
# without its keys not in the lists it passes, or its step is a text not in steps, its other required fields pass and
# each known field is of its type (typed). bad for every other refusal.
def kind: if type != "object" then "bad" else . as $r | ($r | delpaths([(keys - known - need)[] | [.]])) as $k
  | if ($k | good) or (($k.step | type == "string" and (IN(steps[]) | not)) and all(need[] | select(. != "step"); . as $f | $k | needok($f))
      and ($k | try typed catch false))
    then "unknown" else "bad" end end;
[inputs] | to_entries[] | (.key + 1) as $n | (try (.value | fromjson | {r: .}) catch null)
  | if . == null then "\($n)\t(not JSON)\tbad" elif .r | good then empty else "\($n)\t\(.r | why)\t\(.r | kind)" end
