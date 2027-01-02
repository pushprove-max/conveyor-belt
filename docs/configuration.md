# Configuration

Conveyor reads three sets of settings: the pack (the project's settings), the host file (this machine's settings) and
the control record (what the loop does now).

## The pack

The pack is `.conveyor/project.json` in the project. You commit it. It says how Conveyor works in that project:
the owner, the product paths, the test commands, the labels, the models, the branch (`defaultBranch`) and the
engine the project runs (`plugin`, [Setup](setup.md#following-releases-or-main-or-pinning-a-commit)).
`conveyor/schema/pack.schema.json` describes every field. Every card reads the plugin's rules in
`conveyor/rules/card-core.md`, with the self-check a session does before it ends
([Build](cards.md#build)). When `.conveyor/card-rules.md` is present, every card also reads the project's own rules
from it, after the plugin's rules. When the pack sets `ruleFiles`, every full card reads those repository files next.
When the pack defines `areas` (mapping path globs to area rule files), a card also
gets each area rule file whose glob matches a path named in the issue's title or body, either as written or by its
trailing path segments (when the path's first folder is not at the repository root and the full path exists in the
checkout), in the pack's order and each file once.
Conveyor reads those rule files from the project checkout, not from the plugin.
`areas` matches paths named in the issue's title or body, not paths from the card's eventual git diff.
This setting is separate from `review.pageFiles`, which gates whether lane issues need a mockup or a reason at filing time.

To apply your own UI interaction rules on UI cards (including `Mockup: none` cards), commit a tracked
`.conveyor/rules/ui-interaction.md` file in the project:

```markdown
# UI interaction rules

- Every action works by keyboard and shows visible focus.
- Overlays close on Escape and return focus to the control that opened them.
- Async actions show waiting, success, failure and retry states.
- Recoverable failures keep the text or choices the user already entered.
- Controls and primary actions stay reachable on narrow screens.
- Respect reduced motion, and do not make hover the only way to reach an action.
```

Then map your UI globs to that file under `areas` in `.conveyor/project.json`:

```json
{
  "areas": {
    "src/ui/*": ".conveyor/rules/ui-interaction.md",
    "src/components/*": ".conveyor/rules/ui-interaction.md"
  }
}
```

Conveyor ignores pack fields it does not know. **Needs you** and `conveyor doctor` list those fields.
Conveyor still rejects a wrong value for a field it knows. Run `conveyor.sh check` to find a misspelled
field. Setup also checks field names.

If a card adds a field to the schema and uses it in the pack, the running engine checks the pack before
the card lands. If the engine does not know the field yet, the schema lands first. Conveyor keeps the
setting in `.conveyor/pack-pending.json`. When an engine that knows the field runs, Conveyor adds the
setting to the pack automatically.

If Conveyor cannot read the pack, it starts no new cards. A push already in progress uses the last
valid pack. Correct the file to let Conveyor start cards again.

Some pack settings that this site names:

- `ruleFiles`: an optional list of trusted repository-relative paths read into every full card's static rules after
  `.conveyor/card-rules.md`. Setup can put your `CLAUDE.md` and `AGENTS.md` here ([Setup](setup.md)). It is empty by
  default and takes at most 10 entries, deduplicated in order, with a total
  cap of 32,768 bytes across all listed files. Each path must stay inside the repository: Conveyor refuses leading `/`,
  `..`, `.`, empty path segments, backslashes, control characters, local secret paths (such as `.env*`, `.git`, `.ssh`,
  `.aws`, `.pem`, `.key` and credential files), missing files, symlinks, FIFOs and non-regular files, and stops the
  card naming the path and reason. Builders with `buildPrompt` set to `lean` get these files too, with the short
  rules in place of the core rules. When `.conveyor/card-rules.md` and these files are long together, these
  builders get the path of a copy to read, not the text ([The lean build start](cards.md#the-lean-build-start)). When Claude Code accepts `--append-system-prompt`, Conveyor
  sends the core rules, `.conveyor/card-rules.md` and `ruleFiles` in the system prompt so cards share a prompt cache.
  If those assembled static rules exceed 65,536 bytes or no longer match the card prompt, Conveyor keeps all rules in
  the user message instead. Changing a file in `ruleFiles` changes the system-rule hash, so warm Claude sessions
  invalidate and the next fix starts a new session.
- `review.pageFiles` lists project files and folders in `.conveyor/project.json`. End a folder name with `/`.
  For example, `"pageFiles": [".claude/dashboard/"]` covers each page in that folder. The list starts empty.
  When an issue names a listed path, both lanes require `--mockup <file>` or `--no-mockup "<reason>"`.
  See [Lane files](lanes.md#lane-files) for `--attach`, view checks and `--mockup-update`.
- `review.proof`: the proof a review finding needs. `any`, the default, takes any proof that can be reproduced. `real`
  asks for a proof with what the project really runs ([How a card goes](cards.md#review-and-the-judge)).
- `review.trustPaths`: globs of your project's files at a trust boundary, written as `tests.patterns` takes them
  ([How test files are found](#how-test-files-are-found)). It is empty by default and takes at most 50 globs. A card whose change changes a file that one of them matches gets a
  security checklist in its review. A change that adds a line with a shell call, a fetch, a file read or write, a
  password, secret, token or permission word, an SQL query or page markup gets it too, with no glob.
  Terms such as `auth`, `authenticate` and `authorize` count. Words such as `author` and `authored` do not.
  A line that is all comment does not, and neither does a line in a Markdown doc, a `docs/` folder or a test file, or a
  word such as `tokens` or `input_tokens`. A match in a comment after code on the same line still counts. A file that a glob matches gets the checklist even when it is a doc or a test file. The checklist
  asks the reviewer to trace untrusted input to where it is used, to check who may act, to find a check that fails
  open and to find a secret in code, a log or a fixture. Each such finding needs a concrete attack path, else it is an
  `UNPROVEN:` line ([conveyor/README.md](../conveyor/README.md)).
- `review.minReviews` and `review.maxReviews` set the project defaults for **Least reviews per card** (1)
  and **Most reviews per card** (3). On the Board, open **Rules** → **Models & AI** → **Reviews**.
  You can also run `conveyor.sh control rules reviewsmin=2 reviewsmax=4` in the project. These rules
  override the pack. Use whole numbers from 1 to 50, with the minimum at or below the maximum.
  The minimum sets when new minor findings can end the reviews. A clean review always ends them.
  At `reviewsmax`, Conveyor stops fixing P2 and P3 findings. After a GO or with only minor findings,
  the card goes to its tests and lands. Conveyor groups open minor findings into follow-ups and releases them
  unless a filing rule holds them or sends them to the self-heals list.
  It fixes open P0 and P1 findings and reviews each fix until none remain, except when two
  consecutive rounds past `reviewsmax` keep making no P0 or P1 progress on the files those fixes
  changed (`sameClass: true`). Then Conveyor blocks the card with its patch and findings kept
  (`repeat`) and never lands it. A later change, such as
  a test fix, lint fix or merge, still gets the review it needs.
  The dollar limits (`cardusd` and `issueusd`) still apply. A serious fix that does not hold blocks
  the card for its automatic retry. A failed test that a fix did not repair, a request for your yes
  or a session question can still stop the card.
- `review.wording`: a file with the wording of `/conveyor-belt:review` in place of `conveyor/rules/review.md`.
- `review.screenshots`: the folder where your project's own run writes screenshots. The Board shows them beside the
  approval of a visible change ([Board](board.md#needs-you)). To capture pages of an app, set
  `{"dir": "shots", "command": "npm run shots"}`. Have the command write images to `dir` and tell Git to ignore that folder.
  On a card with a mockup, Conveyor runs the command from the card's worktree before review. The reviewer gets
  the mockup and up to 12 PNG, JPG or WebP files from that run and the latest build or fix's `conveyor.sh shots` run.
  Conveyor leaves the screenshots out of the card's change.
  Set `SHOT_TIMEOUT` in Conveyor's environment to limit the command in seconds (default 120).
  To get Before screenshots too, add `"before": true`. The pack check refuses `before` true with no `command`.
  If a blocked card's kept patch changes product files, Conveyor keeps screenshots even if `rules.visible` is off.
  If the folder has no images and you set `command`, Conveyor runs it in the card's worktree first.
  With `before` on, Conveyor then runs `command` in a temporary checkout of the card's
  base commit, after it links the dependencies. It reads `command` from the pack on main, never from the card's
  change. Each image that `command` writes at the path of a kept screenshot becomes that screenshot's Before image,
  as `beforeFile` in the card's `shots.json`, with the base commit as `baseCommit`. The time limit is
  `SHOTS_CMD_TIMEOUT` seconds in the environment of Conveyor, 120 when it is not set. When `command` fails or does
  not stop in time, the card keeps its screenshots of the change alone, and `beforeError` in `shots.json` says why.
  The temporary checkout is removed each time.
- `owners`: the GitHub logins or GitLab usernames whose issues count as yours ([Who opened an issue](#who-opened-an-issue)).
  It is empty by default.
- `tracker`: optional issue tracker configuration in `.conveyor/project.json`. Legacy packs that omit `tracker` or
  `tracker.type` keep defaulting to `github` with no migration step. For a full capability comparison across all five
  providers, see [Choosing an issue tracker](setup.md#choosing-an-issue-tracker). If a login or connection fails,
  **Health** shows the reason from the first check that failed. If a tracker update times out, the Board reports
  the error. It keeps the issue list only if the update saved it before the timeout. Keep only non-secret
  provider fields in this block:
  - `type`: `github` (default), `gitlab`, `azure-devops`, `linear`, `jira` or `local`.
  - `host`, `repo`, `project`, `org` and `team`: provider coordinates. `host` is the tracker host name, such as
    `github.com`, `gitlab.example.com` or `dev.azure.com`. `repo` is the repository path or slug, including nested
    subgroups for GitLab such as `group/sub/repo`. `project` is the provider project name or ID. `org` is the
    organization name or slug. `team` is the team key or ID.
  - `workItemType`, `areaPath` and `useWorkItems`: settings for trackers that use work items, such as GitLab and Azure
    DevOps. `useWorkItems` is `true` or `false`. On GitLab, it defaults to `true` and controls whether Conveyor uses
    GraphQL Work Item hierarchy links before falling back to `Follow-up of #N` descriptions.
  - `stateMap` and `markdownFields`: `stateMap` maps normalized Conveyor state names to provider state names. For
    `azure-devops`, it uses keys `open` (comma-separated list), `closed`, and `notPlanned`, defaulting to the
    `Agile` preset (`open`: `New, Active`, `closed`: `Closed`, `notPlanned`: `Removed`) and recognizing `Basic`
    (`open`: `To Do, Doing`, `closed`: `Done`, `notPlanned`: `Done`) and `Scrum` (`open`: `New, Approved, Committed`,
    `closed`: `Done`, `notPlanned`: `Removed`), plus custom overrides. For `linear`, `stateMap` accepts only `done`
    and `canceled` (defaulting to the team's first `completed` and `canceled` issue states). `markdownFields` lists
    provider field names that hold Markdown text (default `["System.Description"]` for `azure-devops`, which enables
    `multilineFieldsFormat: "Markdown"` on create and edit and `format=markdown` on comments). For `jira`, `stateMap`
    accepts `done` and `canceled` and picks matching transition IDs when closing issues.
  - `queueFilter`: optional scope for `jira` open-issue listing. Set it to a saved numeric filter ID or a JQL clause
    without `ORDER BY` or unbalanced parentheses. Conveyor wraps the clause as
    `project = "<project>" AND (<jql>) AND statusCategory != Done` and keeps open-issue reconciliation independent of
    it.
  - GitHub credentials: without `authRef`, Conveyor uses the signed-in `gh` CLI for `tracker.host` (default
    `github.com`). With an `authRef`, Conveyor uses that profile for `tracker test` and the project's GitHub calls,
    passing `GH_TOKEN` (`GH_ENTERPRISE_TOKEN` for another host than `github.com`) only to each `gh` call and never
    falling back to the `gh` login. For every `authRef` method (`cli`, `env` and `token`), `tracker test` runs
    `gh api user` and then checks repo and label access.
  - GitLab credentials: without `authRef`, Conveyor reads `GITLAB_TOKEN` or runs `glab config get token --host <host>`.
    With an `authRef`, Conveyor validates that entry before calling the GitLab API.
  - Azure DevOps credentials: `AZDO_PAT` (Basic auth) and the `az account get-access-token` fallback (Entra bearer
    token) apply only to `https://dev.azure.com`. For an on-prem Azure DevOps Server URL or any other non-default
    host, create an `authRef` with `conveyor.sh tracker auth set <ref> --type azure-devops --method <cli|env|token>
    --host <base_url>` and set `tracker.authRef`. Azure DevOps reports `create_label` and `close_on_push` as `no`
    in `conveyor.sh tracker capabilities` (or `false` with `--json`). A child you close by hand counts as closed
    for its umbrella. Conveyor holds a reopened work item for the owner.
  - Linear credentials: `LINEAR_API_KEY` (raw API key, or `lin_oauth_...` OAuth bearer token) applies only to
    `https://api.linear.app`. An `authRef` saved without `--host` also applies only to `https://api.linear.app`. For
    another host, create an `authRef` with `conveyor.sh tracker auth set <ref> --type linear --method <env|token>
    --host <base_url>` and set `tracker.authRef`. Conveyor never forwards Linear's `tracker.authRef` to a paired Git
    forge driver.
  - Jira credentials: for Jira Cloud (`*.atlassian.net`), save an `authRef` with `--type jira --host <base_url>
    --user <email> --method <env|token>` (or pass `--token-stdin` with `JIRA_EMAIL` during `tracker test`).
    For Jira Server or Data Center, omit `--user` and pass a Bearer personal access token. Jira uses REST v3 with ADF
    on Cloud and REST v2 with text bodies on Server and Data Center. It reports `create_label`, `edit_history`,
    `close_on_push`, and `forge` as `no` in `conveyor.sh tracker capabilities`.
  - `syncPriority` and `closeOnPush`: `true` or `false` flags. For `linear`, `syncPriority` (default `true`) syncs
    Linear `priority` values (`1` Urgent to `P0`, `2` High to `P1`, `3` Medium to `P2`, `4` Low to `P3`, `0` No
    priority) with `P0`-`P3` labels in both directions. For other tracker types, Conveyor checks `syncPriority` in the
    schema but does not read it yet. `closeOnPush` is checked in the schema and stored, but no tracker driver reads it
    yet. Close-on-push behavior comes from each driver's fixed `close_on_push` capability in
    `conveyor.sh tracker capabilities`. For `linear`, that capability is always `false`, so Conveyor moves Linear
    issues to `done` and posts a landed-commit comment after `git push` succeeds.
  - `storage`, `path` and `autoCommit`: local tracker settings. `storage` is `state` (default, Conveyor's state folder)
    or `repo` (the repository). `path` is a relative directory path for issue files. It defaults to `local-issues` for
    `state` storage and `.conveyor/issues` for `repo` storage. Paths that escape the base folder, use `.git`, or point
    through a symlink fail. Each issue lives in `<NNNN>.md` with YAML frontmatter and an append-only
    `<!-- conveyor:comments -->` section. Label and reopen events append to `events.jsonl`, and `next-id` tracks the
    next issue number under `.lock`. `autoCommit` is `true` or `false` and is checked in the schema and stored, but
    Conveyor does not read it yet and does not commit local issue edits automatically. When `visibility` is unset,
    `state` storage defaults to `private` and `repo` storage defaults to `public`.
  - `visibility`: `public` or `private`. It hints at repository visibility for the tracker or forge.
  - `forge`: With `auto` or `same`, Conveyor reads the Git remote to find the GitHub, GitLab or Azure Repos
    repository for pull or merge requests. Conveyor uses the tracker's `authRef` there only when the service
    and host match. Otherwise it uses the code host's own login. With `none` or no Git remotes, there is no
    code host. Set `tracker.repo` to the repository that holds your GitHub issues in a checkout with no remote.
  - `authRef`: key name in the machine-local tracker auth store at `$XDG_CONFIG_HOME/conveyor/tracker-auth.json`
    (fallback `$HOME/.config/conveyor/tracker-auth.json`).

  **Secrets never go in `.conveyor/project.json`.** The pack check (`conveyor.sh check`) refuses `token`, `apiKey`, `pat`
  and `password` inside `tracker`. Each fails with `.tracker.<key>: secret key '<key>' is not allowed in
  .conveyor/project.json: store credentials outside the repository and reference them with tracker.authRef`. The pack
  check also refuses `null`, unknown fields and values outside the allowed enum lists.

  **Credential storage (`tracker-auth.json`).** Store credentials outside the repository in
  `$XDG_CONFIG_HOME/conveyor/tracker-auth.json` (fallback `$HOME/.config/conveyor/tracker-auth.json`), written at mode
  `0600`. The store uses `version: 1` and a `refs` object keyed by ref name (`1` to `64` characters matching
  `[A-Za-z0-9][A-Za-z0-9._-]*`). Each entry holds `type`, `method` (`cli`, `env` or `token`), optional `host` and
  `org`, plus `envVar` (for `env`) or `token` (for `token`, passed on stdin via `--token-stdin`). Writes take an
  exclusive lock on `tracker-auth.lock`, refuse symlinked, hard-linked, non-regular, or wrong-owner files and
  directories, and replace the file atomically. `conveyor.sh tracker auth list` masks tokens to their last 4 characters
  (`****` for 4 characters or fewer).

  **Switching trackers.** Changing `tracker.type` on an existing project refuses while cards run on that project. After
  you switch in **Rules → Issue tracker**, Conveyor holds open issues on the new tracker until you release them.
- `pipelineFiles`: the files that change how cards are built, reviewed, fixed, tested, landed or pushed. A follow-up
  that changes one is filed held.
- `labels.areaPaths`: the path-to-area map. `paths` gives the area label of each path from the top of your checkout. A
  path that ends in `/` is a folder and names each file under it. When two paths name a file, the longer one wins.
  `other` is the area label of each file that no path names. For example: `{"paths": {"src/": "area:app", "docs/":
  "area:docs"}, "other": "area:tooling"}`. An entry of the self-heals list or the docs list gets the area of the file
  that its finding names. When the finding names no file, the entry gets the area label of its issue, or no area. Each
  issue or card that Conveyor files gets an area label. A follow-up or a split part gets the area of its parent. When
  the parent has none, a follow-up gets the area of the file that its first finding names, else `other`. Each other
  filing gets the area of the file that it names, else `other`. An entry
  that you move up to harm is a follow-up. Its parent is the issue or card that put it on the list. **File on GitHub**
  keeps the area of its card. With no map, an entry gets the area label of its issue, or no area. A follow-up or a
  split part gets the area label of its parent. When the parent of an entry that you move up to harm has none, it gets
  the area of the entry. **File on GitHub** keeps the area of its card, a flaky-test issue gets `<areaPrefix>engine`
  when `nonProductAreas` names it, and the other filings get no area label.
  `conveyor.sh doctor` says when the map is not set. When the loop reads the open issues, it gives each open issue with
  no area label (held issues too) the area of the first file that its body names, else `other`, in the background after
  it saves the list so no pick waits for it. The picker also uses that map to skip an unlabeled issue whose mapped area
  is set to Never build before GitHub gets the label. When GitHub says a label of the map is missing, it makes that label and
  tries again. It keeps each other label, hold and order, and leaves any issue that already has an area label as it is.
  It labels at most 20 issues on each read. With a read-only repository role it skips writes. GitHub gives no
  read-only check for a fine-grained token's Issues write permission, so with a write role and a read-only fine-grained
  token the loop tries one write before GitHub refuses it. When GitHub refuses a write for lack of permission, it logs
  one line with the issue and pauses area labeling for an hour; when GitHub refuses one issue, it logs one line with the
  issue and waits an hour from that failure before it tries that issue again. After you add the map, run `conveyor.sh heals areas` ([Commands](commands.md))
  for the entries of the self-heals list and the docs list that have no area; it also makes each label of the map on
  GitHub and labels every open issue with no area in one pass. An area label that `nonProductAreas` does not name makes
  an issue product work.
- `plugin`: the engine the project runs. When the project follows the plugin's releases or `main` and takes a new
  commit, the loop restarts on that commit unless it can read which files the commit changes and none of them is
  engine code. Engine code is each file that the loop or its cards run or read from the engine: the files under
  `conveyor/` with the card rules in `conveyor/rules/`, `shim.sh`, the guard hooks in `.claude/hooks/`, the
  `bin/ast-grep` and `bin/cb-ast` wrappers, and the scripts in `.claude/scripts/` that the loop runs (`decision.sh` and the `dashboard_limit*.py` files). The engine's
  tests, the files in `conveyor/state/` and `conveyor/README.md` are not engine code. After a commit that changes no
  engine code, the loop goes on picking cards with no restart, and its log says "Conveyor commit <sha> changes no
  engine code; the loop goes on without a restart". Until a `serve` loop restarts on a new commit, it goes on picking
  cards into its free slots. Each of these cards goes on with the code it started with, and the restarted loop keeps
  it. A loop that runs from a checkout starts each of these cards on the checkout's new code. Any card that a loop starts
  from a checkout on a new commit, or on the loop's current commit when the checkout's engine files match that commit,
  keeps a copy of that commit's engine files beside its worktree, `<card>.code` in the cards folder. It runs all of that
  commit's files from that copy: its Python, jq, JSON, schema and tools files, its core card rules and its guard hooks.
  A later commit of the checkout does not change them, even when it moves or removes one. When the card takes a newer
  commit of the checkout, a copy of that commit replaces the old copy. The copy goes when the card ends. Cards that
  load the same commit share its engine files and companion scripts in `codecache/<commit>.bundle` under
  `${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/projects/` outside the checkout. This copy excludes the engine tests.
  A loop start keeps the copies of the
  20 newest commits there and removes the rest. It also removes any old `codecache` folder left in `conveyor/state/`
  once no card is live and no lock is held. When a card reads these
  copies at that time, when a running card started to load its code less than 10 minutes before, or when a card was
  picked less than 10 minutes before with no worktree or closing line yet, the loop start removes none. It also removes
  none when the card records cannot be read. If any of those
  still holds at the next loop start, that start removes none either. A later loop start removes the old copies once
  none of them holds. While a release run is in progress, the loop does not restart:
  it goes on with its current code and restarts on the new commit when the run ends (a loop that runs from a
  checkout also waits for the period that is given below). A loop that you start with `serve` from a checkout of the plugin
  uses the same rule for each new commit of that checkout. It does not stop picking cards when such a commit lands,
  and it restarts only after it has run for its restart gap (10 minutes by default, or the seconds set by the
  restart-gap environment variable in [conveyor/README.md](../conveyor/README.md)). When you change the pin (`plugin.commit`), a loop that
  runs from an installed commit always restarts. A loop that you start from a checkout does not restart when the pin
  changes.
- `auto.reserved`: what `/conveyor-belt:auto` never decides ([Foreman](foreman.md)).
- `auto.standing`: the kinds of routine step that the Foreman takes without asking you. The kinds are `asked-fix` (a
  fix you asked for is filed and queued at once), `review-followup` (a follow-up that only finishes or corrects the
  change of a card you approved is queued), `release-check` (a failed check in a release you asked for gets its fix
  cards, with the cards of failed test files bundled by area, then the release goes on), `fixed-block` (a card blocked by a cause that a landed fix removed waits on that
  fix and is tried again), `review-retry` (a card blocked by its review is tried again, one time for each issue or each part with no issue, with no wake
  of the Foreman, unless the review marks a visible change as unapproved or another hold applies),
  `shut-on-main` (shut a card whose change is already on main), `push-retry` (retry a safe push once
  per failed head) and `first-test-retry` (log the failure and
  retry once when tests first block a card). Each kind starts off. See [Standing yes](foreman.md#standing-yes).
- `auto.pushStop`: the standing kind `push-stop`, `true` (the default) or `false`. While it is on, the Foreman stops a
  slow push without asking you when a fix of its failure already landed or its result is no longer needed.
  `conveyor.sh auto standing push-stop on|off` sets it.
- `test.full`: the full test suite, which "Push landed" runs. Setup sets it to your test command. `test.main`: the whole test on main. The loop runs it only while the control rule `rules.nightly` is on, and that rule is off by default ([The control record](#the-control-record)). `test.mainAt`: a time of day, `"HH:MM"` in the machine's local time, after which the whole test on main runs once a day; unset, it runs at most once an hour. `test.survey`: the test-speed survey, `"weekly"` or `"monthly"` (`true` is `"monthly"`); unset or `false`, it is off.
  `test.firstSurvey`: whether setup filed a first test-speed survey. Setup asks for a survey only when you give
  `--survey`. Without it, setup files no survey. It keeps a saved answer, and writes `false` when there is none. Setup does not write `test.main` or `test.rules`,
  so the whole test on main and the test rules stay off until you set them.
- `test.cache`: `"off"` (the default) or `"manifest"`. `test.fullPerFile`: `true` or `false` (the default). With
  `"manifest"`, the full test suite does not run a test file whose inputs did not change. After a fix or a move of
  `main`, a card can also skip a file whose inputs match a saved pass
  ([The test cache of the full test suite](#the-test-cache-of-the-full-test-suite)).
- `test.passEnv`: names of values in this machine's environment that the release suite gets when it runs on a box
  over ssh or a devbox, for example `["PRERENDER_BOOTSTRAP_SECRET"]`. Each value goes on the input of the command
  that starts the suite: in an ssh session on a box over ssh, and in a `devbox ssh` session on a devbox. Conveyor writes
  it to no file on the box, but a file that the suite writes itself can hold it. Each name has capital letters,
  digits and `_`, and does not start with a digit. The pack check refuses any other entry and names it
  ([Where the suite runs](releases.md#where-the-suite-runs)).
- `coverageMap`: the coverage map that each release makes again and commits, when its suite passed. `command` writes the map, and `file` is
  the path of the map from the top of your checkout ([Releases](releases.md), step 4). Unset, no release makes a map.
  The release tells the command the commit of the last release's map, so that the command can keep the rows of that
  map that no change can affect. A command that does not use it makes the whole map each time.
- `release.after`: a command that `conveyor.sh release` runs once, after it pushes `main` and the tag of a release
  whose suite passed ([Releases](releases.md), step 6). Use it to record the released commit, for example for your
  deploy. Unset, nothing runs after a release.
- `release.versionCommand`: a command that `conveyor.sh release` runs before the release commit, to set the version
  in your own files, such as the version that your deploy reads and your list of releases. Each `{version}` in it
  becomes the version, such as `1.4.0`. The files that it changes or adds go into the release commit. It may change
  only tracked files and files that it adds: a change to a file that Git does not track and that was there before it
  ran stops the release. When it fails,
  the release stops before the commit and the tag ([Releases](releases.md), step 6). When it changes a file, the
  project's checks (`test.checkCommand`) run on the checkout before the commit, and the release stops when they fail.
  With no `test.checkCommand`, the release says that the files are released unchecked. It must be a string that is not
  empty. `setup` does not ask for it: add it to the pack by hand, for example
  `"release": {"versionCommand": "sed -i.bak 's/^VERSION=.*/VERSION={version}/' app.env && rm app.env.bak"}`.
  Unset, the release changes no version file, except the plugin's own for a Claude Code plugin.
- `release.notesStyle`: the path, from the top of your checkout, of a text file with your own layout for the release
  notes, for example `"release": {"notesStyle": "docs/notes-style.md"}`. The file has at most 4,000 characters.
  Conveyor reads it from the commit that it releases. The notes draft follows the file in place of the layout of
  [Release notes](releases.md#release-notes), and the style check lets a `###` heading pass. All the other rules of
  the notes stay on: no issue number, commit hash, path or file name, and no "Closes" line. When that commit does
  not have the file, or the file is too long, `release-prep` and `release` stop before the draft and the suite and
  give the setting and the file. `conveyor.sh doctor` gives the same problem. Empty or unset, the notes have the
  layout of [Release notes](releases.md#release-notes).
- `test.control`: test files, as paths from the top of your checkout, that tell a broken machine from a broken main.
  When a card's failing cases fail on main too, the ones of these that passed before with main's content run beside
  them. When no test passed before with main's content, as with a test command that records no passes, all of
  these run. When none of them passes, Conveyor checks each failing case alone. A case is main's when main changed
  its test file, or a file that the test map links to it, after the last landing whose tests ran that case. That case gets
  a "Main is red" card. For each other case, the machine is at fault: no "Main is red" card opens for it, and the
  loop picks no card until the failing files pass again ([Cards](cards.md#tests)). Empty by default. When it is empty, no control
  runs, and a failure on main is main's unless its test file passed before with the same inputs.
- `test.shellAccel`: `true` or `false`, in `.conveyor/project.json`. The default is `false`. The pack check accepts
  only `true` and `false`. Any other value fails the pack check. Your own test commands run the same way with `true`
  and `false`: only the tests of Conveyor itself read this setting.
- `linkFromMain`: the folders, as paths from the top of your checkout, that each card's worktree links from your
  checkout, such as `node_modules`. These are the dependencies its build and tests need. Setup fills it from the
  ignored dependency folders it finds, when you answer yes ([Setup](setup.md#setup)).
- `worktree.setup`: a command that each new worktree runs once, from its top, before the build and the tests, for
  example `npm ci`. Use it in place of `linkFromMain` when a card can change a lockfile. When it fails, the card is
  blocked with the end of its output.
- `tunables.preventSleep`: set this to `true` in the project pack to keep the computer awake while `run` or `serve`
  runs local cards. The default is `false`. Conveyor uses `caffeinate` on macOS and `systemd-inhibit` on Linux.
  When the last card ends, the computer can sleep again, even if `serve` waits for work. If the tool cannot keep
  the computer awake, the loop warns once and the cards continue.
- `tunables.pushRetry`: the seconds between two tries of a push that failed for the network or the remote, or
  because the pre-push hook stopped its checks at its time limit, and between two tries of an idle merge that GitHub
  refused. After `push-stop`, the next push also waits this time, unless main has moved.
- `tunables.pushSlowMin`: the minutes that one push can run before the Foreman gets a wake about it. The default is
  20 and the minimum is 1. While the same push runs, the wake comes again each time that many minutes pass
  ([Foreman](foreman.md)).
- `tunables.pushWaitMin`: the minutes that the oldest landed commit can wait for a push before the Foreman gets a wake,
  when at least two pushes failed or were stopped since it landed. The default is 60 and the minimum is 1. The wake
  comes again each time that many minutes pass.
- `tunables.minFreeDiskGb`: the free disk floor, in GB, of the folder that holds the card worktrees. The default is
  3. Before each pick, the loop reads the free space of that folder. When it is under the floor, no new card starts,
  and the loop's state, `foreman status` and the Board's health say `paused: free disk <n> GB under the <floor> GB
  floor`. Cards that already run go on. When the free space is over the floor again, picks start again by
  themselves. When the free space cannot be read, the loop picks as usual. Set it to 0 to turn the floor off.
- `tunables.sessionTestSlots`: the most test slots that a test run in a card's build, fix or rebase session holds at
  one time. The default is 2. The loop's own test step keeps its full share.
- `tunables.healsFixedInterval` sets the minimum wait in seconds after a successful Self-heals check of landings.
  The default is 21,600 seconds (six hours). Set it to 0 to allow a check at the next upkeep job. After a failed call,
  the loop still waits one hour.
- `tunables.codexResumeAge`: the most seconds between the end of a Codex session and a fix that continues its
  thread. The default is 1,800. The minimum is 1.
- `tunables.fixWarmPing`: the seconds without an answer from the model after which Conveyor sends the card's last Claude session one
  short request from the end of the card's build, through the checks before its review, and while its review runs, so
  that the fix can continue that session from the prompt cache. The default is 240. Conveyor sends two at most after
  each build, fix or rebase session, and two at most in each review. Conveyor sends no requests when Fix session
  is `fresh` or when you set `tunables.fixWarmPing` to 0 ([Cards](cards.md#review-and-the-judge)).
- `push.landAs`: the rule Land as, `main` (the default) or `pr`, until the control record sets it ([Land
  as](#land-as)).
- `push.prMerge`: the rule Merge PR, `button` (the default), `release` or `idle`, until the control record sets it
  ([Merge PR](#merge-pr)).
- `push.ci`: optional list of named GitHub check runs and commit statuses that must pass before Conveyor merges an
  idle landing pull request or releases a commit ([Remote CI checks](#remote-ci-checks)). Leave it unset to stay local.
- `lanes.research`: the research lane's `cli` (`claude` by default, or `codex`, `opencode`, `antigravity`), `model`
  (from the builder list for that CLI) and `effort`. `conveyor.sh lane research create` configures all four CLIs with
  read-only tracked files, writable `reports/research/`, `research-file` for held issue filing and Foreman messages,
  and the shared research-lane guard. Your MCP servers and the project's stay enabled ([Lanes](lanes.md)).
- `prices`: model prices, added models and aliases for this project alone, by model ID. They win here over the
  machine's prices, which every project uses ([Model prices for the machine](#model-prices-for-the-machine)). Write them
  in the pack only when this project must have a price of its own. Each entry can have:
  - `input`, `output` and `cacheRead`, together, and `cacheWrite`: prices in dollars per million tokens. They win
    over the Board's built-in price of that model. A model with no built-in price is priced at them. With no
    `cacheWrite`, a 5-minute cache write costs 1.25 times `input`. An OpenCode model
    (`opencode:<provider>/<model>`) with prices uses them, not the cost that OpenCode reports.
  - `name`: the display name on the Board. The ID does not change.
  - `provider`: `claude`, `openai`, `opencode`, `antigravity` or `other`, where an added model is listed in Model prices
    on the Board. On the Board, a model with an entry here shows "Set in" with the name of this project, and **Use the
    machine's price** takes the entry out of the pack.
  - `aliases`: other model IDs for the same model, for example a proxy's ID. A session with one of these IDs is priced
    as this model and shows its display name. A model ID that has a built-in price keeps the built-in price when it is
    only an alias here, and your machine's price for it does not apply in this project.

  For example: `{"claude-sonnet-4-6": {"aliases": ["anthropic/claude-sonnet-4-6"]}, "my-model": {"name": "My model",
  "provider": "other", "input": 1, "output": 2, "cacheRead": 0.1}}`.

## How test files are found

If your project has no pack and no tests, run `conveyor.sh setup --no-tests`. Leave out `--test` and `--product`.
On the Board's **Add a project** page, set **No tests yet** to **yes**.
You can also put `--no-tests` in `setupArgs`. Setup writes `test.command` as `""` and `productPaths` as `[]`.
It leaves out `test.full` and `test.fileCommand`.

The pack must include `test.command`. An empty string means the project has no tests yet. Only then can
`productPaths` be empty. With an empty list, Conveyor counts every tracked file except tests and documents
(`.md`, `.txt`, `.rst`) as product code.

Conveyor must know which files of your project are tests. It uses this to find the tests that a card adds or
changes and to keep tests out of product code.

The pack's `tests.patterns` is a list of globs that name your test files. Each glob is matched against a path from the
root of the repository:

- `*` and `?` match inside one folder name. `**` matches across folders.
- A glob that ends in `/`, for example `tests/`, matches each file in a folder of that name.
- A glob matches at any depth. A glob that starts with `/`, for example `/t/*.sh`, matches only from the root.

```json
"tests": {"patterns": ["src/test-*.mjs", "tests/"]}
```

When you set `tests.patterns`, it replaces the default. Without it, Conveyor uses a default for the common
conventions: `__tests__/`, `*.test.*`, `*.spec.*`, `test_*.py`, `*_test.py`, `*_test.go`, `tests/`, `test/`, `spec/`,
`*_spec.rb`, `*Test.java`, `*Tests.cs`, `*Tests.swift`, `test-*.mjs`, `*.t` and `t/*.sh`.

Some parts of Conveyor use a smaller list of test files: the Tests page, the flaky-test record, the search for the file
that holds a failed case, and the record of the test files that a card changed. They always keep files named `*.test.*`
(including a test runner whose path contains `.test.`), plus the non-runner files that your `tests.patterns` match.
When you do not set `tests.patterns`, they use `*.test.*` files plus Python `test_*.py` files that are not test runners
and do not sit under fixture, helper, mock, stub, support, or testdata folders.

The record of the test files that a card changed counts the test cases that the card deleted. The hollow-case check
uses the same forms to find the cases. Conveyor reads these forms of case:

- Shell: a `t_<name>()` or `test<name>()` function, or a bats `@test`.
- JavaScript and TypeScript (`node:test`, Jest, Vitest): a `test(` or `it(` call, also with `.only` or `.skip`, with a
  literal name on the same line, such as `test('adds two numbers', ...)`. A name from a variable, a template with
  `${...}`, or a `test.each` table is not a case.
- Python (pytest): a `def test<name>(` or an `async def test<name>(`.
- Go: a `func Test<Name>(`.

A test file in another language is still a test file. The record lists it with no case count.

Your test runner is never a test file, also when a glob matches it. The test runner is a file that `test.command`,
`test.full`, `test.main` or `test.fileCommand` names, or a file that a `package.json` script of those commands names, for example
`scripts/run-tests.mjs` in `"test": "node scripts/run-tests.mjs"`. When a shell script of those commands starts a file
by its path, as in `node scripts/run-tests.mjs`, that file is a runner too. A file that matches `tests.patterns` and
that the script starts, by its path or from a list or a variable, as in `bash "$t"`, stays a test file. Each file in `test.wholeCommands` is a runner too. Given no list, the runner runs every test. So a card's
list of tests never holds a runner: when the test map, the links or a list of failed tests names one, the card leaves
it off, and the card's test log names it. A card
that changes the runner runs the test files that name the runner, and the tests that the test map and
`.conveyor/test-links.json` give it. The card's list and the test map show the runner with the reason "the test
runner, not a test".

For a push or post-landing repair, Conveyor runs each of the card's test files alone, on main's code without the fix, with
`test.fileCommand`. Then it runs the files that failed there again, with the fix, the same way. It adds the path of the file at the end of the command, for example `"fileCommand": "node --test"`.
With no `test.fileCommand`, it runs the file with the runner of its language
([Which tests a card runs](#which-tests-a-card-runs)). It does not run `test.command` or the full suite for this check.
When Conveyor has no runner for a file, the check stops with exit 2 and runs no test. The reason says that the pack
sets no `test.fileCommand` and that Conveyor cannot run the file itself, and it names `test.fileCommand`: set it to a
command that runs one test file.

For these repairs, the card goes back to its
build if no file matches the patterns and no test file named in Done when fails without the fix and passes with it.
If it still has none, the card is blocked. A change that
edits only documents (`.md`, `.txt`, `.rst`) or comments and has no linked or named test is the exception: Conveyor
skips the check and sends the card to its review. Otherwise, when the change has a file in a folder named `tests`,
`test`, `__tests__` or `spec` that the patterns miss, the reason is `no test file found in the change (patterns: <list>):
the change has <file>, which the patterns miss`. When it has no such file, the reason is `no test file found in the
change: the change adds or changes no test`,
and the patterns are not the cause. When a test file runs other test
files, the check stops it, and the reason tells you to set `test.fileCommand`. A result line that names no test file of
the card's worktree does not count as another test file. An example is a line about a fixture file that a test of
your own test runner prints. Correct `tests.patterns` or
`test.fileCommand`, then retry the card. When your test files run alone as plain scripts, for example `node <file>`,
setup suggests that value when the pack has no `test.fileCommand`.

If the test command or a file command exits with code 126 or 127, Conveyor treats the run
as incomplete. If your runner reports a failure without naming a case, include a `FAIL: <why>`
line or a stack trace. Conveyor needs that evidence on both the card and main to count the
file as failing on main too.

Setup suggests patterns from the config of your test runner, or when the default misses your test files
([Setup](setup.md#setup)). With an empty command, `conveyor.sh doctor` says the first card that adds code adds tests.
With a test command, it shows a `missing:` line when the patterns match no tracked file. It
also shows one when they miss a file that your test command runs: a file that a glob in the command, or in the
runner's config that setup reads, matches.

## Tests inside product files

Some tests are in the same file as the code that they test, for example a Rust `#[cfg(test)]` module or a Python
doctest. For a push or post-landing repair, Conveyor finds new tests in the product files the card changes. It runs
each such product file alone on main's code, with these tests and without the rest of the change, in the way it runs a
test file: with `test.fileCommand`, else with the runner of its language, else the check stops with exit 2 and names
`test.fileCommand`. At least one test must fail there.

The first card with code in a project also runs the tests inside the product files that it changes, when Conveyor has a
runner for them. It has one for Rust files under `src/` that contain a test case. A file with only helpers under
`#[cfg(test)]` does not count. It runs Python doctests when the project's pytest settings contain `--doctest-modules`.
It does not run tests of the `elixir` kind. If you set `test.fileCommand`, that command runs the Rust and Python files
and the kinds that you add. When it uses pytest, doctests also need `--doctest-modules` in the command or in the pytest
settings. Later cards do not look for tests inside product files. [Which tests a card runs](#which-tests-a-card-runs)
says how they get their test files.

Conveyor knows these kinds of test:

| Kind | Files | A test block |
|---|---|---|
| `rust` | `*.rs` | `#[cfg(test)]` or `#[test]` and the item after it, up to the bracket that closes the item |
| `python` | `*.py` | a `"""` or `'''` string with a `>>>` line in it |
| `elixir` | `*.ex`, `*.exs` | a `@doc """` or `"""` string with an `iex>` line in it |

To add a kind, add an entry to `tests.inline` in `.conveyor/project.json`. An entry has these fields:

- `files`: the globs of the files, as in `tests.patterns`.
- `start`: a POSIX extended regular expression. A test block starts where it matches.
- `end`: `braces` or a regular expression. With `braces`, the block ends where the brackets that open after `start`
  close. A `;` before the first bracket also ends it. With a regular expression, the block ends where it matches.
- `has`: a regular expression. This field is optional. When you set it, a block is a test only if one of its lines
  matches it.

```json
"tests": {"inline": {"zig": {"files": ["*.zig"], "start": "^[[:space:]]*test[[:space:]]", "end": "braces"}}}
```

Conveyor adds your entries to the kinds in the table. An entry with the name of a kind in the table replaces that
kind. Conveyor also counts the brackets inside strings.

A new test and the fix can be on the same line. Then Conveyor cannot take out the fix alone, and the card goes back
to its build. If they are still on the same line after the build, the card is blocked with the reason
`the new test and the fix are in the same lines of <file>; bugproof cannot take out the fix alone`. Put the test on
lines of its own, then retry the card.

## Which tests a card runs

A card never runs the whole suite. It runs each of its test files alone with the pack's `test.fileCommand`, or on the
workers of `test.poolCommand`. With `test.fileCommand`, Conveyor adds the path of the file at the end of the command.
When Conveyor asks `test.fileCommand` to run a failed file again, the command must run it even if it has a saved pass.
With `test.poolCommand`, Conveyor sends each file path on the worker's stdin. The files run at the same time, each on a
test slot of its own:
a file uses the slot of the card's test run when no other file of the card uses it, else a free slot of the pool. A card never
runs more files at once than it holds slots. A file waits until a slot is free. The output shows each file whole, in
the order of the card's list. When the time limit of the run stops it, Conveyor stops every file that runs. The suite command (`test.full`) runs when you click Push landed or
Run full test suite in Push and tests on the Overview tab, and in a release. These do not always run every file. When the suite passed
on the same commit, no test runs. After a suite run on an earlier commit, the files that failed there run again, and
so do the files that the commits since then add or change, and the files that `test.command` picks for those changes.
A change to the `test` settings of the pack, or to a file that its suite commands name (`test.full` and
`test.wholeCommands`, not `test.command` or `test.changed`), runs the whole suite. With `test.cache` set to
`"manifest"`, or with `full-test --no-cache`, Run full test suite and Push landed do not use an earlier suite run
([releases.md](releases.md)). In this repository the suite is `.conveyor/test-full.sh`. It runs each area file under
`conveyor/tests/`. It does not run the whole engine test, even when `test.command` picks
it, so each engine case runs once. With `test.cache` set to `"manifest"`, the suite also does not run a file whose
inputs did not change ([The test cache of the full test suite](#the-test-cache-of-the-full-test-suite)). The whole
test on main runs `test.main`.

To save the start time of your test runtime on each file, set `test.poolCommand` in the pack. It is a command that
starts one test worker, which runs many test files one after another. A card's test step then starts one worker on
each test slot that the run holds, and no more workers than files. It sends each worker the path of one file at a time
from the top of your checkout, one path a line on the worker's stdin. For each file, the worker prints these lines on
its stdout:

```
== <file>
<the output of the file>
TESTRUN sec<TAB><file><TAB><clock seconds><TAB><CPU seconds>
-- ok <file>
```

It prints `-- FAIL <file>` in place of `-- ok <file>` when the file fails. Then it reads the next path. When all files
have a result, Conveyor ends the worker and closes its stdin. A worker that still runs 30 seconds later is stopped, and
its files keep their results. Conveyor reads
the first `-- ok <file>` or `-- FAIL <file>` line after the previous file's result (or from the start of the worker's
output for its first file) as the result of that file. It does not require `== <file>` before that line, and it removes
`== <file>` from the file's output. If a line of the file's own output can look like one of these lines, put a
character before it. The two workers below put a space
before each line of output that starts with `-- ok `, `-- FAIL ` or `-- timeout `. The card's
output shows each file as a run of one file shows it. A file that runs past its time limit (its `# timeout:` line)
stops its worker only, and the other workers go on. When a worker stops before the `-- ok` or `-- FAIL` line of its
file, that file fails. The next file starts a new worker. With the rule Stop a card's tests at the first failure, the
first failure stops the other workers (`conveyor/README.md`, Control). A run of failed files alone, and the check of a bug card, use
`test.fileCommand`.

For pytest, Conveyor has a worker of this kind: `conveyor/tools/reporters/conveyor_pytest_worker.py` in the plugin.
Set `test.poolCommand` to `python3 <its path>`, and put your pytest arguments after the path. The worker imports
pytest one time, and it loads the modules that the `conftest.py` at the top of your checkout imports one time. pytest
still runs that `conftest.py` for each file, but its imports are already done. On Linux, each file runs in a copy of the worker, so
the module globals that one file sets do not go to the next file. On macOS, each file runs in the worker itself, and
the worker removes the modules of your checkout that the file imported. The worker also puts a space before an end
line that your `conftest.py` writes, or that a test writes after its file has ended. Your code runs in a process
that the started worker reads, and the started worker keeps only its own end lines. Thus a line that your code writes
to any output it has cannot give the result of a file.

For `node:test`, Conveyor has a worker of this kind too: `conveyor/tools/reporters/conveyor_node_worker.mjs` in the
plugin. Set `test.poolCommand` to `node <its path>`. The worker runs each file in a process of its own, so the globals
and the failures of one file do not go to the next file. It runs only files whose names end in `.test.mjs` or
`.test.js`. Any other file fails, and its output names the file.

A suite plan (`conveyor.sh testaction suite-plan`, [commands.md](commands.md)) gives the matching worker as a toggle
of `test.poolCommand`. It does this when `test.poolCommand` is not set and a card runs 20 or more test files of one
language with one runner: `node --test` for files that all end in `.test.mjs` or `.test.js`, or pytest. The runner is
the one a card uses: `test.fileCommand` when you set it, else the runner of the file's language from its package
(above). For a suite that a card runs with Vitest, Jest, `go test` or `cargo test`, the plan gives a card to write in
place of the toggle. The card keeps each test file where a card can still run it, and it has a `## Done when`
section, so you can file it from the plan. A suite of more than one runner gets neither, because the workers of
`test.poolCommand` run every file of a card. A suite on any other runner, such as Bun or a script of your own in
`test.fileCommand`, also gets neither. The built-in workers run each file from the checkout's root. So when a card
runs the files from another folder (a package below the root, or a `cd` in `test.fileCommand`), the plan gives no
toggle.

A release's suite run is serial or parallel, as you choose for each run (`--serial` or `--parallel` after
`conveyor.sh release-prep <version>`; [releases.md](releases.md)). Conveyor tells the suite command the choice.
A full test run (`conveyor.sh full-test`, or Run full test suite on the Board) uses the mode set by `control suite-mode`
and the number set by Test files at once, unless the caller sets either value in the environment (`conveyor/README.md`,
The full test suite).
`.conveyor/test-full.sh` runs one file at a time in a serial run. In a parallel run, the script runs several files at once on the machine's test slots, never more
files than the pool has slots (`testSlots` in [the host file](#the-host-file)). In both runs, the engine's case files under
`conveyor/tests/` run together as one of these files: their cases run at the same time on the test slots. In a serial
run, each of these files shows its result when its last case ends. In a parallel run, all their results show when
the last of their cases ends. Their results can show in a different order from the order of the run.

A test file can set its own time limit with a line `# timeout: <seconds>` among the comments at its top. Words after
the number are a note. Past that limit, Conveyor stops the file and every process that it started, and the output says
that the file timed out. A file without that line has the time limit of the card's test run (`testTimeout`). On a
busy machine, the limit of the line is longer ([The load factor](#the-load-factor)). The limit counts only the time
that the file's cases run. Two waits do not count: the wait of its cases for a free test slot (a file of
`conveyor/tests/`), and the wait of its runner for room in the temp folder before its cases start (the host file's
`testTmpWaitSec`, [setup.md](setup.md)). Your own runner can tell Conveyor its waits in the same way
([conveyor/README.md](../conveyor/README.md)).

While another test file holds a share on the same disk, the card can show “waits for room in the temp folder:
200 MB free, 384 MB needed”. The Test step pauses its clock for this wait unless another file in the same
run is active. It checks the space again when a file ends. If no file holds a share and there is still too
little room, the step stops without a test result. **Needs you** shows the machine problem and the five
largest entries in the temp folder. Free space
and retry the card. Only a runner without a shares folder waits up to `testTmpWaitSec` seconds.

If the pack has no `test.fileCommand`, Conveyor runs each test file with the runner of its language, from the folder
of the package that holds the file: `node --test`, vitest, jest or `bun test` under a `package.json`, `pytest`, `go
test` for the package of a `_test.go` file, `cargo test` for a `tests/<name>.rs` file, and `rspec`. For a Rust file
under `src/` with a test inside, it runs the unit tests of the library (`cargo test --lib`) or of the program
(`cargo test --bin <name>`) that the file is part of. If the file is part of more than one, it runs the tests of each.
When a card's test files include several files of one library or program, these tests run once.
But each file in `test.cardSpine` always runs, so two Spine files of one library run its tests twice. It also runs
the class of a `src/<set>/java/` (or `kotlin/`, `groovy/`) file with Gradle or Maven, through `gradlew` or `mvnw` when
the project has one. It runs the class named as a `.cs` file with `dotnet test`, and the class named as a
`Tests/<target>/` file with `swift test`. It runs a `*Test.php` file with PHPUnit, a `*_test.exs` file with `mix test`,
and a `*_test.dart` file with `flutter test` or `dart test`. For a `.c`, `.cc`, `.cpp` or `.cxx` file, it runs the
CTest test with the same name as the file, in the `build/` folder of the CMake project. That folder must already
contain the build. If Conveyor has no
runner for a test file of a card, the card stops at its test step, and Needs you shows the reason. A push or post-landing repair can stop earlier at Build.
If the pack has no `test.fileCommand` and Conveyor has no runner for one of the
project's test files, `conveyor.sh doctor` shows a `warning:` line that names that file.

A card runs the test files that its change adds or changes, as `tests.patterns` finds them. A shared helper or a test
runner is not a test file here. A shared helper is a file in a folder named `__mocks__`, `__fixtures__`, `fixture`,
`fixtures`, `helper`, `helpers`, `support`, `testdata`, `mock`, `mocks`, `stub` or `stubs`, a `lib.<ext>` right in a
test folder, or a file whose name holds helper, helpers, setup, fixture, fixtures, mock, mocks, stub, stubs,
`conftest` or `globals` as a word (split at `.`, `_` and `-`). A folder's name words count only inside a test folder
(`test`, `tests` or `__tests__`): `tests/usage-stub/` makes its files shared helpers, but `mock-server/tests/test_api.py`
stays a test file. A file whose name or folder holds one of those words but is named as a test, such as
`setup.test.<ext>`, stays a test file; a file in a folder named exactly as one of those folder names is a shared helper
whatever its name. A failure on main of a shared helper's path that is not named as a test makes no fix card.

A helper module in a test folder is not a test file here either. This is a file in a `test`, `tests` or `__tests__`
folder whose name matches none of the name globs of `tests.patterns` (such as `*.test.*` or `test_*.py`, not a
folder glob such as `test/`), in a folder that also holds a file named as a test. A file in a folder below such a
test folder is a helper module too when a file of the test folder names it, as a test imports a file of
`tests/lib/`. Such a file holds no test: the tests import it. The card does not run the helper. It
runs the test files that `.conveyor/test-links.json` links to the helper, and the test files that name it without
its extension, as an import does.

A card never runs a helper module, a shared helper or a data file (`.json`, `.yaml`, `.yml`, `.toml`, `.ini`, `.cfg`,
`.conf` or `.lock`) as a test, though `tests.patterns` matches it. This is true when the change does not touch the
file and the test map, a link or a name match finds it for a changed file, as `__tests__/fixtures/<name>.json` for a
change to `<name>.ts`. In its place, the card runs the test files that name it without its extension, as an import
or a file read does. When no test names it, the card skips it, and that is not a failure. Its list of tests names
each such file under `notTests`, with the reason.

Of a test file that is on main, the card runs only the test cases that the change adds or changes. A case is a
`t_<case>() {` line, the comment lines above it, and the lines to its closing `}`. Conveyor gives these cases to
your command ([conveyor/README.md](../conveyor/README.md)). A command that does not read them runs each file whole. A
file runs whole when the change touches a line outside all cases, such as a helper or setup, when the file is new, or
when no changed case is found in it. The card's test step says "the card ran 3 changed cases of 3 test files", and
the Board shows this note with the step. The card also runs at most 5 of the test files linked to the
other files of the change, as below, and the note says how many ran and how many did not. A saved pass does not add a test file to the list.

If the change adds or changes no test file, the card runs 5 of the test files linked to the changed files:

- the test files that `.conveyor/test-links.json` links to a changed file, if your project has that file
  (`{"<file>": ["<test file>", ...]}`), and the test files that the [test map](#the-test-map) says cover it. A key
  with a `*` links each file that it matches, and the `*` matches any characters except `/`. A `**` that is a whole
  part of the path matches zero or more folders, so `src/adapters/**` links each file under `src/adapters/` at any
  depth, and `src/**/api.ts` links each `api.ts` under `src/`. A file that more than one key matches gets the test
  files of each key. The pack check (`conveyor.sh doctor`) refuses a key with `**` in a part with other characters,
  such as `a/b**`, and names the key;
- if neither gives a test, the test files whose name holds the name of that file, from the nearest folders. For
  example, a change to `src/cart/total.js` runs the test file of `total` in `src/cart/`, not one in another folder.

With or without a test file in the change, the card also runs each test file that `.conveyor/test-links.json` links
to a changed file. A link with no `#<case>` runs that file whole, also when the changed file is a test file of which the change
touches only one case: that change can make another test file run in full. A link can also name one case of a test file, as
`"<test file>#<case>"`, with a case name of letters, digits, `_` and `-`. The card then runs only that case of the
file, together with the cases of the file that the card changes. If another link names the same file without a case,
the file runs whole. Conveyor ignores a link with any other text after the `#` and gives an error that names that
link. With a test file in the change, such a file takes none of the 5
places: it runs past them. With no test file in the change, such a file takes one of the 5 places, after the files
that `test.command` lists when the pack sets `test.changed`. Each one that the 5 leave out runs past them, and the
card's test step says how many of them ran past the 5.

When the pack sets `test.changed`, the files that `test.command` lists go on the card's list, also past the 5, in two
cases: `test.command` leaves out a linked file, or it marks its list as narrowed because it chose only some cases of
the files (`conveyor/README.md` gives the file it writes). A cap chooses at most 3 times the setting
`test.cardFiles` (below) of them. When it lists fewer than 5,
the other places go in the order below. For a file on its list, `test.command` can also name the function of the
change that selected that file (`conveyor/README.md` gives the form). The card's list then gives that file the reason
`cov:<function>`, not the name of the changed file.

A change to a document (`.md`, `.txt`, `.rst`) adds only the test files that `.conveyor/test-links.json` links to it
or that the test map says cover it. A document is never on the list, even when it is in a test folder. When the pack
sets `test.changed`, the files that `test.command` lists for the change run first, in the order of its list. When it
narrows its list to more than 3 times `test.cardFiles`, the cap chooses that many of them: first the files that failed
most recently, then the linked files, then the others. Then the files that failed most recently in a test step run, then the others in the order of the test map. The 5 places go in
this order too. The card's test step
says this, and the Board shows the note with the step. If no test file is linked to the change, the card runs no
test. The card's test line says so. When the change also changes code, the test line fails, and the card goes back to
a fix session once, to link a test that covers the change, or to add one when the card rules ask for it. A change of documents or of comments alone does not go back. If the
next test step again finds no linked test, the card lands, and its `landed` line has `zeroTests: true`.

By default, Conveyor scans past findings for the **What the review will check** section of the build prompt
and each review fix prompt. To skip the scan and leave out the section, turn off **What the review will check**
under **Testing & checks**, **Card checks** on the Rules tab or run `conveyor.sh control rules willcheck=off`.
Run `conveyor.sh control rules willcheck=on` to turn it back on.

On a bug card, the builder finds or writes a failing case. The review checks whether each new test would fail without the fix.

The rule **Stop a card's tests at the first failure** is on in a new project. When it is on, the first failed case
ends the card's test run. No other test file starts, and Conveyor stops the files that still run. The output, the
test line and the Board name the files that did not run. When the step runs the failed test file again, the cases
after the failed one run too. The cases of that file that passed run again too, unless the test command can leave
out one case of a file. When the rule is off, the card runs every case that it selects. A release's suite runs every
case with either setting. When main is red, Conveyor keeps running the selected tests after a failure.
It does the same for a main-red fix card, after GO and after a last review that leaves no P0 or P1.
Before review, if main is red and all the failures also occur on main, the card goes to review
without another test run.
It still skips flaky cases and files that passed with the same inputs. The Rules tab's row in
Capacity sets the rule, as do `conveyor.sh control rules failfast=off` and `failfast=on`.

The rule **Only the Test step runs tests** is off in a new project. When it is on, the card rules that a build, fix
or rebase session gets do not tell the session to run tests. Conveyor leaves out each paragraph of the rules that
starts with the line `Your own test runs, in a build or fix session:`. This applies to `conveyor/rules/card-core.md`,
to your `.conveyor/card-rules.md` and to your area rule files. In place of these paragraphs, the rules say that the
Test step runs the tests, and that the session reads the result of the last Test step. That result is in the file
`<worktree>.test` beside the card's worktree. The card's command guard also refuses each test command that the
session gives: a named case, the changed tests or a named test file. Put your own rules about test runs in a paragraph that starts with
that line. When the rule is off, a session gets the rules as the files hold them. The Rules tab's row in Capacity
sets the rule, as do `conveyor.sh control rules teststeponly=on` and `teststeponly=off`. The rule never leaves out
the self-check in `conveyor/rules/card-core.md`, as it is not in such a paragraph.

The rule **Skip the Test step** is off in a new project. When it is on, a card's Test step runs no test. The run of
the card's tests before its first review is part of the Test step: it does not run, and the card has no test line
before that review. After the review, and after each fix round, the card goes on to land with no test run. The check
of a main-red repair does not run its tests on main's code. The card's test line has the result `skipped`, and its reason is
`the rule Skip the Test step is on: no test ran`. The Board leaves the Test step out of the card's track, out of
**Show the time of every step** and out of the card's details in the 3D view. A Test step that failed or is in progress
stays. The lint check, the
product checks, the project's checks, the reviews, the landing and the push run as usual. The run before a push and a
release's suite do not change. The rule leaves the test runs of the build and fix sessions as they are: a session
runs the tests of its change while it works, unless the rule **Only the Test step runs tests** is on. Two checks
still run tests with the rule on: the check of a Tests page card on its test file, and the run of a main-red fix
card's cases on main when its session made no change. The rule is refused while **Only the Test step runs tests** is
on, and that rule is refused while this one is on: neither the Test step nor the session would run the card's
tests. The refusal names the
other rule. When a preset would turn on one of the two while the other is on, its preview marks that rule `kept:
refused`, and Apply leaves it as it is and applies the others. When the rule is on, the brief of a build or fix
session says that the Test step does not run the changed tests before the card lands. [Push](cards.md#push)
tells when tests run before a push. The Rules tab's row in Capacity sets the
rule, as do `conveyor.sh control rules testskip=on` and `testskip=off`. When `test.cardSpine` lists a file,
`control rules testskip=on` turns the rule on and shows a warning: "The Spine is set, but the rule Skip the Test step
is on: cards do not run it, and the card rules do not name it".

The rule **Test step** is On in a new project. Its other choice is **Off with 1 card** (`teststep=solo`). With it, a
card skips its own tests while Cards at once is one. Conveyor still runs hidden tests because the builder cannot
run them. With one card on the belt, no other card lands between the card's
build and its landing, so the Test step would repeat the session's own test runs. When Cards at once is more than one,
or off, the Test step runs again, and the row on the Rules tab says why. A card also keeps its Test step when another
card is still on the belt, when another card landed after it started, or when it started while **Only the Test step
runs tests** was on. A main-red fix card keeps its Test step always. The rule is refused while **Only the Test
step runs tests** is on, and that rule is refused while this one is Off with 1 card: no test would run before a card
lands. The card's test line has the result `skipped`, and its reason is `the rule Test step is Off with 1 card and
Cards at once is 1: the card's own tests did not run`. The run before a push has no pass from that step. It can
still reuse a pass with the same inputs from an earlier run. The Rules tab's row in Capacity sets the rule, as do `conveyor.sh control rules teststep=solo` and
`teststep=on`.

Use **Mutation check** on the Tests page to [check a file](../conveyor/README.md#mutation-checks).

Conveyor withdraws a Done-when item that sets a mutation target unless the owner's decisions
name it. The build and review briefs list the item under `Withdrawn`. If Conveyor withdraws every item, it blocks
the card before the build and leaves the issue open. To keep the target, name the item in the owner's decisions.

When a run fails, the card runs again only the files that did not pass. After a fix, Conveyor also checks
[saved passes](#the-test-cache-of-the-full-test-suite) when the pack sets `test.cache` to `"manifest"`.

Before each push, Conveyor runs the test files changed by the landings since the last push and those that
failed in that push. For cards without an issue that left their tests to the push, it also runs the test files
linked to their changes. Each file runs alone. If a file fails, Conveyor finds the landing that broke it, files
a main-fix card, and holds the push ([Push](cards.md#push)).

`push.check` in `.conveyor/project.json` turns this run on or off. It is on in a new project. Set it to `false`, and
a push runs no test first, unless Push after a combined test run is on (below). `conveyor.sh control push-check on`
or `off`, or the Rules tab's **Test before a push**, sets it in the control record, and that value wins over the
pack's. `conveyor.sh control push-check default` clears it, so the pack's holds again.

The rule **Push after a combined test run** is off in a new project. When it is off, the loop pushes each card when
it lands. When it is on, the loop pushes all the cards that landed since the last push together. It runs the tests
on main first, even when Test before a push is off. The run starts before the set count or time if no card is
running and the loop can pick no queued card, or if a release waits for a commit in the batch. When every fix card
of a failed release has landed, Conveyor pushes those fixes so `release-prep` can start again.

With both `rules.push` and `rules.pushbatch` on, cards with or without an issue run only their own changed test
files before landing. Follow-ups and self-heals also leave the batch tests and `test.checkCommand` to the push.
Cards that repair a red main or fix a release still run the usual Test step and checks before landing.
Turn either rule off to restore the usual checks
on each card. If Conveyor builds itself, run the loop from an install so it cannot load unchecked changes from main.

If a check fails, Conveyor holds the batch. The push line names the landing that broke the file, or says that the
file failed before those landings. The batch waits for main to move and each fix card to close or land.
If a fix card is blocked, a later landing releases its hold when it changes a failed test file or a file
the record links to that test. After a successful push, Conveyor closes the blocked card if nobody took it
again and each case file passed in the run or has a kept pass for the pushed commit.
Conveyor retries the batch when it is due. In `/pulse`, a successful push stays green while main is ahead of the remote
between batches.

After the files pass, Conveyor runs lint if enabled, the project checks and `test.checkCommand` once on the batch.
This run replaces the separate checks after landing. The checks use the last pushed commit as their base.
If a check fails, Conveyor records the landings and the failure for a main-fix card. The push waits until main
changes and each fix card closes or lands. A blocked fix card for a batch check keeps holding the push until it
closes or lands, because a later landing only clears a hold when it changes a failed test file or a linked file.
If the checks cannot run, Conveyor tries the push again later. Turning off batching releases a batch check hold
only if no landing in the push still needs its deferred checks.
Push landed runs the batch checks on the commit the full suite tested, without repeating the tests. Push anyway runs no
batch check.
With no test command, Conveyor skips the test files and still runs the batch checks.

Two settings in the control record change the run:

- `pushbatchwhen` sets when the run is due. A number from 1 to 100 makes it due when that many landings are not
  pushed. A UTC time of day, `HH:MM`, makes it due once that time has come after a landing that is not pushed.
  `conveyor.sh control rules pushbatchwhen=<1-100|HH:MM>` sets it.
- `pushbatchtests` sets which tests run. `linked` runs the test files that the landings
  changed. For a card without an issue that left its tests to the push, it also runs the files linked to
  the card's changes. After a failed push it also runs the files that failed. The other files run at a release.
  Each file runs once unless it already passed with the same inputs. `all` runs
  every test file of main, each one alone, but not the pack's runners of the whole suite (`test.wholeCommands`).
  `conveyor.sh control rules pushbatchtests=<linked|all>` sets it.

After a push test fails, both settings start from that run. Conveyor selects failed and unfinished files
and the test files changed by newer landings. For newer cards without an issue that left their tests to the push,
it also selects the files linked to their changes. A second try that passed counts
as a pass. With `linked`, kept passes can reduce the list further. If the tested commit is outside the new
commit's history or the push test settings, test commands or tools changed, Conveyor logs why and makes
the usual selection. It does the same if any newer commit has no landing record, such as a commit you
made by hand on main. If the failed commit is in the new commit's history, the files that failed still run.
This rule does not change the release suite.

The rule needs a pack that can run one test file at a time: `test.fileCommand`, or a `test.list` form that gives the
test command one file. If the pack cannot, Conveyor does not push, and the push line says why. The rule Push on
landing must also be on. A `conveyor.sh run` that ends while the rule holds a push exits 1 and says so. The Rules
tab's row in Landing & push sets the rule and both settings, as do `conveyor.sh control rules pushbatch=on` and
`pushbatch=off`.

For a push or post-landing repair, Conveyor runs at most `test.cardFiles` test files on main's code
(set in `.conveyor/project.json`). If
more are linked, the files that failed most recently in a test step run first. The same setting caps a card's
Test step. Of the more test files that `test.command` names for the change, the cap chooses at most `test.cardFiles`. Of a
list that `test.command` narrows, it chooses at most 3 times `test.cardFiles`. Each time, it chooses the files that failed most
recently first. Another rule can still run a file that the cap of the narrowed list did not choose: a link, its last
pass, a case of it that failed in the last run, or the cap of the more test files. The card's own test files always run. The list's
`left` counts the files that did not run.

The run before a push and the test map can run one test file with `test.command` when the pack has no
`test.fileCommand`. The pack's `test.list` tells how `test.command` takes the file:

- `args`: the path is added at the end of the command, for example `npm test` followed by the path. If the command
  already names its test files, for example `node --test checks/*.js`, use `placeholder`.
- `placeholder`: the path goes where `{files}` is in the command, for example `"command": "npx jest {files} --ci"`.

A test file's run can report more test files than it was given. Then Conveyor stops the run at once, with every
process that the run started. The card stops at its test step, and the reason names the file that ran the others.
The check of a repair on main's code follows the same rule. The full suite of a release has no such limit.

### The Card Spine

The setting `test.cardSpine` in `.conveyor/project.json` splits your tests in two tiers. The Card Tier is the list
of test files in the setting: the tests of your core state and the faults you must never ship. The Release Tier is
every other test file in the repository. Keep the Card Tier small, so that a card's Test step stays fast.

The Test step reads `test.cardSpine` from main. A card can change the contents of a file on that list, but it
cannot rename, move or delete the file.

Use `conveyor.sh tests spine` to see and change the list:

- `conveyor.sh tests spine` shows the list, the median run time of each file, the total time and whether cards run
  the Spine.
- `conveyor.sh tests spine core` shows the core paths (below). Each path in `pipelineFiles` shows with the word
  `pipelineFiles` beside it. Each glob in `areas` whose rule file has the line `Core: yes` shows with that rule file
  beside it.
- `conveyor.sh tests spine add <test file>...` adds files to the list and to `pipelineFiles`. It refuses a path that
  git does not track, a file that is not in the newest commit of the default branch, or a file that is not a test
  file by your test patterns, and changes nothing.
- `conveyor.sh tests spine remove <test file>...` takes files out of the list, and `conveyor.sh tests spine clear`
  takes out all of them. Each file also leaves `pipelineFiles` when `add` put it there. An entry that was in
  `pipelineFiles` before `add`, and each folder, stays. The setting `test.spinePipelineFiles` lists the entries that
  `add` put there. Only the command writes it.
- `conveyor.sh tests spine add <test file>... remove <test file>...` adds and removes in one change. When it refuses
  a file of either list, it changes nothing.
- After each change, the command asks whether to commit the pack, as `conveyor.sh setup pack-commit` does. Add
  `--commit yes` or `--commit no` to give the answer at once.

You can also edit `test.cardSpine` in `.conveyor/project.json`. List each test file by its path from the repository
root and commit the files. List shared helpers in `test.spineHelpers`. `tests reset` protects files in both lists
even if you leave them out of `pipelineFiles`.
`conveyor.sh doctor` names each file of the list that git does not track, and says when the rule Skip the Test step
is on.

A Release-Tier file runs in a card that changes it, at Push landed, in a run of chosen files by hand, in the nightly
run when `rules.nightly` is on, at Run full test suite and at a release. So while the setting lists a file, Conveyor
tells you when your Release Tier has gone long without a whole run. When the last whole-suite run is more than 14
days old, or there is none, `conveyor.sh doctor` prints a line such as "Release Tier: 40 files, last whole run
2026-11-16". The Tests page on the Board shows the same line at its top at all times, as a warning when the run is
that old. The date is the last time that every file ran together in Run full test suite, Push landed or a release
without reusing cached passes. A nightly whole run (`test.main`) does not move that date, even when it passes. Some
files can have run since then: the Tests page shows the last run of each file. A run of chosen files by hand is not
a whole run. When `test.cache` is
set, a run that uses passes from the cache is not a whole run either. When `test.full` is set,
`conveyor.sh full-test --no-cache` runs every file and makes a new whole run. With no `test.full`, `full-test` runs
nothing, so the line of `conveyor.sh doctor` tells you to set `test.full` first. Neither notice starts a run.

When the setting lists a file, the usual Test step selects these files and no others. With both push rules on,
an ordinary card runs only the files it adds or changes. A batch does not add the Spine to its list.

- each file in `test.cardSpine`
- the test files that the card's change adds or changes
- each file of a case that failed in the card's last run

This is the same for a card's own run and a run after a session changed the card. The test map, the links in
`.conveyor/test-links.json` and `test.changed` do not add a file to the list. They also do not
remove a Spine file from it. The list's reasons show `spine` for each Spine file. A "Main is red" fix card does not
add links to `.conveyor/test-links.json`.

Each path is from the repository root, and it must be a test file that the repository tracks. When a path is missing,
is not tracked, or is not a test file by your test patterns, the card stops at its Test step. The reason names the
path.

These do not change:

- The run before the first review runs only the test files that the card's change adds or changes.
- Run full test suite, Push landed and `release-prep` run every test file of both tiers. The tests that
  `release-prep` runs on its draft of the release notes are also as before.

When the setting lists a file, the card rules and the review also name the Spine and list the core paths. This applies only when
the rule Skip the Test step is off and `pipelineFiles` names a core path. Even with Skip the Test step off, setting **Test step** to **Off with 1 card** (`teststep=solo`) can still skip
the Test step. When an ordinary card runs alone while Cards at once is one (and **Only the Test step runs tests**
was off when it started), Conveyor skips that card's own tests, including the Spine. When Skip the Test
step is on, or `pipelineFiles` is empty, the card rules and the review do not name the Spine, as with no Spine. Which
tests a change needs is the same with and without a Spine ([Which tests a change
needs](cards.md#which-tests-a-change-needs)). A card that starts after you change the rule follows the new rule. A core path is a path in
`pipelineFiles`, a file under one, or a path that a glob in `areas` maps to an area rule file with the line
`Core: yes`. The line must be one of the first 10 lines of the file, with no other text on it. An area rule file
without the line is not core, whatever its words say. A project with no `areas` has only `pipelineFiles` as its core.
When the project has a Spine and `areas`, and no area rule file has the line, `conveyor doctor` shows the line "No
area rule file is marked core (Core: yes): only pipelineFiles are core paths" one time.
The card rules and the review list the core globs. This holds also when the issue does not name the path. To make an
area core, put the line `Core: yes` in the first 10 lines of its rule file. To see which paths are core, run
`conveyor.sh tests spine core`.

With a Spine, a change with no code that a caller can run needs no check. That is a change to only test files, to only
test files and pages that no test reads, or to only comments in product files.

When `test.cardSpine` is not set, or is an empty list, a card chooses its test files as the sections above say.

#### The recommended two-tier setup

Use this setup for a new project, and for a project that moves from a large test suite:

1. Put a small, fast set of test files in the Spine with `conveyor.sh tests spine add`: the tests of your core state
   and of the faults you must never ship. The command also puts them in `pipelineFiles`, so a change to them gets the
   pipeline review.
2. Put the test for each other bug in the Release-Tier test file of the behavior that it is about, not in a Spine
   file and not in a new file for each bug. A card that adds the test still runs it, as the card changes that file.
   Each release runs it with every other test file.
3. Keep the control rule `rules.nightly` off ([The control record](#the-control-record)). It is off at first. Turn
   it on only when you also want `serve` to run the whole test on main (`test.main`) by itself. While the rule is
   on, `test.mainAt` sets the earliest time of day for its daily run, which starts once main has a new commit.
   Without `test.mainAt`, it can run at most once an hour.

##### A project with an existing test suite

Use the `tests reset` commands ([Commands](commands.md)) to move a large suite to the two tiers:

1. `conveyor.sh tests reset report` shows each test file with its run time, its failures and a class. It changes
   nothing.
2. `conveyor.sh tests reset plan` writes `.conveyor/tests-reset.plan.json` with the lists `spine`, `keep`, `remove`
   and `undecided`. Change the lists if necessary.
3. `conveyor.sh tests reset replay` runs the test files of past fix commits against the plan and shows the bugs that
   the plan misses. Move the test file of each such bug to `keep`. After you change the plan, run `tests reset
   replay` again: `apply` refuses a plan that changed after the replay.
4. Commit the plan file on main. This is your approval.
5. `conveyor.sh tests reset apply` tags main's head `archive/pre-test-reset` and makes the branch `tests-reset`:
   the `remove` files are gone, and the Spine is set from `spine`. When the pack already sets a Spine, `apply` keeps
   that Spine. Correct each line that it prints, then land the
   branch with `conveyor.sh land-branch tests-reset`.
6. Set the control rules as the last line of `apply` says: Skip the Test step off and `rules.nightly` off.

The Board's Tests page has the report, plan and apply steps in its **Suite Reset** view
([Suite reset](board.md#suite-reset)). The view has no replay step: run `conveyor.sh tests reset replay` from a shell
before you apply. The view then shows the past bugs that the plan would miss. The view and the commands use the same
plan file.

#### Setup's Spine question

When the pack sets no Spine and the project has a test file, setup asks "Run a short list of core tests on each card
(the Card Spine), and every test at a release?" (yes, no or later). From a shell, answer with `setup --spine
yes|no|later`.

- On yes, setup proposes a first list. When the record of suite runs has a failure, the list is the 8 fastest test
  files that failed at least once. Otherwise it is the 8 test files that git changed most often in the last 90 days.
  The list is shorter when fewer files qualify. When no file qualifies, setup proposes no list, and you type the
  files. Confirm or edit the list, and give each file with `--spine-files <test file>`. Setup writes the list with `conveyor.sh tests spine add`, so the same checks apply. Setup also says
  if the rule Run the Test step is on, because a card runs the Spine only while that rule is on. Setup does not
  change the rule.
- On no or later, setup writes no Spine. After later, `conveyor doctor` shows the line "No Card Spine is set: see
  tests spine" one time.

Setup does not ask the question when the pack has a Spine or when the project has no test file. Setup asks it again
on each run until the pack has a Spine.

Setup does not file a test-speed survey or turn on the test rules. The large-suite features (the test cache, the
flaky list, the suite host, the full test suite and the Tests page) work as before for a project that uses them.

### The load factor

A busy machine runs tests more slowly, so a file can fail only because it ran out of time. To prevent this,
Conveyor gives a test run more time when the machine is busy. As a card's test step, the push check or a release's
suite starts, Conveyor reads the 1-minute load average and divides it by the number of cores. This is the load
factor. The factor is never less than 1 and never more than 3, so a test that becomes more than 3 times slower still
fails.

Conveyor multiplies the time limit of a test file's `# timeout:` line by the factor. The machine can get busier
while the file runs. So when the file gets to its limit, Conveyor reads the factor again. If the new factor is
higher, the file gets the longer limit, and it is not stopped yet. When a file runs past a multiplied limit, the
output gives the limit of the `# timeout:` line and the factor. Conveyor also multiplies the
time limit of a card's whole test run (`testTimeout`) and the time limit of a push and its pre-push hook
(`pushTimeout`) by the factor. When a card's test run goes past its multiplied limit, the reason of the card gives
that multiplied limit. The push check runs each file alone with `testTimeout` as its limit, and
multiplies that limit by the factor too. This limit stays fixed. For a batch of files, the push check reads the
load again as each file starts and gives the file that factor for its own waits.
When a file runs past the limit, the reason of the held push gives the limit and the
factor. In loop, card and snapshot runs (such as `conveyor.sh run`, `conveyor.sh serve` and `conveyor.sh snapshot`),
Conveyor gives the usage guard's Claude limit reading 30 seconds times the factor. A busy machine then does not stop
that reading before it gets an answer. `conveyor.sh health` and `conveyor.sh bench swe` keep the 30-second limit.

Each test run gets the factor in the environment variable `CONVEYOR_LOAD_FACTOR`, for example `1`, `1.5` or `3`. A
test that checks a time budget of its own can multiply its budget by this value. A run that starts inside another
test run keeps the factor of that run, and does not read it again.

## The test cache of the full test suite

Set `test.cache` to `"manifest"` in `.conveyor/project.json` to keep the full test suite from running test files
whose inputs did not change. The default is `"off"`: each file runs. With `"manifest"`, Run full test suite and Push
landed run each test file under a read tracer one time. The tracer records each file that the test
reads, each path that it looks for and does not find, and each folder that it lists. When the test passes, Conveyor
keeps that list and hashes the test's inputs into a cache key. The key covers the test file, those listed paths, and
the test command. It also covers the system and Bash version, the versions of `git`, `jq`, `node`, `python3`, `ruff`
and `shellcheck`, and the values of `LANG`, `LC_ALL`, `LC_CTYPE` and `TZ`. Conveyor checks up to 8 passes per test
file, starting with the one it used last. It ignores passes from earlier versions of the trace format. If a key
matches, Conveyor skips the file, prints `-- ok <file> (cached)` and counts it as passed. If only an older pass
matches, Conveyor runs the file again.

Conveyor keeps a pass only if it can check what the file read and the inputs stayed the same. The run names
each pass it could not keep and gives the reason. The Tests page shows the count for the last run with the
cache. Each new kind of fault goes on the self-heals list. If an input changed during the run, the loop tries
the file once more on a free slot when no card or push waits for one.

When a test loads a Bash file or imports a Python module, Conveyor can keep the pass after you change the body of
a function the test did not call. It checks the functions the test called, the names and order of all functions,
and the code outside them. If the test also reads the file as text or prints a function, Conveyor checks the whole
file. It does the same if it cannot tell where functions start and end or if the call record is incomplete.

When Python reads a compiled file in `__pycache__`, Conveyor checks the whole `.py` source file.
It ignores the `__pycache__` folder in folder lists and skips lists of its contents.

When a test reads a folder linked from the main checkout by `linkFromMain`, Conveyor checks the link and the
package files in each parent folder up to the checkout root. The test runs again when a matching file changes.

| Linked folder | Files Conveyor checks |
| --- | --- |
| `node_modules` | `package.json`, `package-lock.json`, `npm-shrinkwrap.json`, `pnpm-lock.yaml`, `yarn.lock`, `bun.lock`, `bun.lockb` |
| `.venv`, `venv` | `poetry.lock`, `uv.lock`, `Pipfile.lock` |
| `vendor` | `Gemfile.lock`, `composer.lock` |
| `.bundle` | `Gemfile.lock` |
| `target` | `Cargo.lock` |
| `Pods` | `Podfile.lock` |

Conveyor keeps no pass if any linked folder the test reads has no matching file or is absent from the table.
Keep the linked dependencies in sync with the package files. Conveyor does not check each file inside the link.

Before it applies the store limit (`TC_KEEP`), Conveyor reserves the eight passes it used most recently for each
current test file. If a file has fewer than eight passes, Conveyor keeps them all.
A file counts while it exists on main or in any linked worktree.
Passes for removed files and older cache formats count toward the store limit without a reserved place.
It fills the space left in the store with the passes it used most recently. The store can exceed
5,000 passes to keep each file's share.

For a test that starts Bubblewrap (`bwrap`), Conveyor checks the files that the test read in the
sandbox at their paths outside it. When a bind copies a file, the copy cannot identify the original.
Conveyor counts the whole source file as an input.

These test files always run:

- a file whose entry in `test.files` sets `"noCache": true` (the default is `false`);
- a file whose sandbox hides reads or prevents Conveyor from checking the trace;
- a file that reads an input that Conveyor cannot read again or that changes
  between the test's read and the cache check. The run log names the test file, the path and the reason.
- each file of a run of failed cases alone.

Conveyor also checks inputs outside your checkout. A change to the contents or mode of a file such as
`/etc/gitconfig` ends the pass. So does a missing path that now exists or a change to the names in a folder
the test listed. For files under `/sys` and `/run`, Conveyor checks only that the file exists and has the same mode.

The tracer skips `$TMPDIR`, `/usr`, `/lib`, `/proc`, `/dev`, `/tmp`, `/etc/ld.so*`, `/bin/sh`, `/etc/ssl`,
`/etc/ubuntu-fips` and `/var/lib/crypto-config`.
  The run's own log folder does not count: Conveyor empties it for each run. The Git folders of a card's own
  worktree also do not count: its folder under the common Git folder's `worktrees/`, and the common Git folder
  including the list in `worktrees/`. A read in the folder of another worktree still counts. The machine's host file and the shell
  test accelerator's build in your cache folder also do not count: they set where and how a test runs, not its
  result. The card runner also reads its case list and slot timer. For files run through `test.fileCommand`,
  Node can load its own program without losing the pass. Node's clock check and initial heap sizing do not
  count. A test that reads CPU or memory limits directly still records those paths.
  A program that you start by its name looks for itself in each `PATH` folder. A test file that runs through
  `test.fileCommand` under the tracer gets a `PATH` that finds the same programs with no lookup in your home folder,
  and a private `HOME`. The runner sets `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_RUNTIME_DIR` and
  `XDG_DATA_HOME` under that home. The private runtime directory links to your systemd manager socket
  when it exists, so a test can use `systemd-run --user --scope`. With `test.fullPerFile: true`, if a `PATH` folder is in your home folder,
  start the program by its full path.

With `"manifest"`, a suite run does not use the passes of an earlier suite run. Thus a file that always runs is not
skipped. `conveyor.sh full-test --no-cache` runs each file, whatever `test.cache` is, and it does not use an earlier
suite run either. The cache is off, and the output gives
the reason, when the tracer is not available (macOS, or no `gcc`). It is also off when the host file's
`testCacheSpotCheck` is not correct, or when the pack sets neither `test.fullPerFile` nor `test.fileCommand`.

How the files run with the cache:

- `test.fullPerFile: true`: `test.full` runs and keeps the per-file contract. It does not run the files that the
  cache keeps, and it runs each other test file in a process of its own, under the tracer, with a read list of its
  own. The description of `test.fullPerFile` in `conveyor/schema/pack.schema.json` gives the environment variables
  that tell `test.full` which files to skip and where each read list goes.
- `test.fullPerFile: false`, the default: `test.full` does not run. Each file that the cache does not keep runs alone
  through `test.fileCommand`, under the tracer, on the machine's test slots.

With `"manifest"` and `test.fileCommand` set, Conveyor traces each test file a card runs. Even on its first
Test step, a card can use another card's pass for a whole file, including a Card Spine file. After it gets a
test slot, Conveyor checks the inputs again. If they match, it skips the file. The test line's `why` says
`kept from the run at <sha>` with the commit of the run that passed. If the tracer is unavailable or Conveyor
cannot verify the pass, the file runs.

Conveyor uses no other card's pass for a test file the card adds or changes, a failed test that must run
again, a selection of cases or a `noCache` file. If the merge is in doubt, Conveyor runs the whole list.
After a fix or a move of main, Conveyor checks the card's own whole passes once it has a test slot,
even with `test.changed` set. A file runs again if a recorded input changed during the wait.
If the card and main stayed the same, a pass the card did not save still counts,
even when another run saved a manifest for the same file.
With `test.poolCommand` set, the files run on its workers
and Conveyor keeps no pass of them.

The host file's `testCacheSpotCheck` is the percentage of the files that the cache keeps that run anyway, chosen at
random ([Setup](setup.md#setup)). When one of them fails, the output gives a cache-integrity warning with the file.
Conveyor removes the kept passes of that file and runs each file again with no cache. The result of that run is the
result of the suite.

## Git settings of a test run

Each test file that runs in its own process gets private home, cache, data, runtime and settings folders.
Conveyor writes the file's Git settings before the test starts. Files that run in a pool share a home.
A test that needs a list of worktrees must make its own repository.
Conveyor ignores the main checkout's list of worktrees.
The test's `GIT_CONFIG_GLOBAL` gives it a fixed test identity and sets `core.fsync=none`, `gc.auto=0`, `commit.gpgsign=false` and
`advice.detachedHead=false`. A test that makes many commits does not wait for the disk or for git's automatic
cleanup, and it needs no signing key. Your global git config does not change.

## Test progress

A card in its Test step shows how many test cases have run, for example "142 of 205 tests". For this count, the test
command must print `TESTRUN cases=N` and mark each case when it ends (`conveyor/README.md`, The test step). Conveyor
has a reporter that does this for four test runners: node:test, pytest, Vitest and Jest.

`conveyor.sh setup` looks for these runners in the pack's `test.fileCommand`, the command that a card runs its test
files with. It also looks in each `package.json` script and each shell script of your project that the command runs,
and in the scripts that those scripts run. A `package.json` script can be in another folder, named by `--prefix`,
`-C`, `--dir`, `--cwd` or a `cd` before it. A runner counts only where a command runs it: as the command itself, or
after `npx`, `bunx`, `pnpx`, `npm`, `pnpm`, `yarn` or `bun` (with `exec`, `x` or `dlx`), `uv run`, `poetry run`,
`pipenv run`, `pdm run`, `hatch run` or `python -m`. A runner also counts after a shell script of your project
that runs its own arguments (`"$@"`), such as `scripts/with-lock.sh node --test`, and after `env` with its options,
such as `env -u NAME node --test`. A runner that a comment, a message
(`echo`) or other quoted text names does not count. A command that goes on to the next line with `\` counts as one line. For each runner it finds, it copies the reporter into `.conveyor/reporters/`
in your project and adds the reporter to `test.fileCommand`:

- node:test: `NODE_OPTIONS="${NODE_OPTIONS:-}$([[ ${NODE_OPTIONS:-} == *--test-reporter=* ]] || echo " --test-reporter=spec --test-reporter-destination=stdout") --test-reporter=\"$PWD/.conveyor/reporters/node-test.mjs\" --test-reporter-destination=stdout"`
  goes before the command. It adds node's spec output only when `NODE_OPTIONS` names no reporter already.
- pytest: `PYTEST_ADDOPTS="${PYTEST_ADDOPTS:-} -p conveyor_pytest" PYTHONPATH="$PWD/.conveyor/reporters${PYTHONPATH:+:$PYTHONPATH}"`
  goes before the command.
- Vitest: `--reporter=default --reporter=./.conveyor/reporters/vitest.mjs` goes at the end of the command.
- Jest: `--reporters=default --reporters=./.conveyor/reporters/jest.cjs` goes at the end of the command.

When the pack has no `test.fileCommand`, a card runs each test file with Conveyor's own runner. Setup then changes
nothing, and says that cards show their test files ("3 of 6 test files") or the step only. To get case progress, set
`test.fileCommand` (setup asks for it as `--file-command`) and run setup again. Setup never changes `test.command`,
`test.report`, or the scripts of your project.

The settings for node:test and pytest also reach a runner that a script starts. When the command or a script gives
node its own `--test-reporter`, setup does not change the command, because node stops when its reporters and their
destinations do not pair. It prints the options to add to that node command. Setup adds the Vitest or Jest options only
when `test.fileCommand` runs the runner itself. When a script runs Vitest or Jest, setup does not change the script.
It prints the options and the script, and you add the options there. It prints one line for each script that runs
the runner. The reporter's path in that line starts from the folder that the runner runs in, for example
`../.conveyor/reporters/vitest.mjs` for a `package.json` script in `web/`. When `test.fileCommand` has more than one part
(with `;`, `&&` or `|`), setup does not change it: it prints the setting and the runner that it is for. When setup
finds none of the four runners, it changes nothing, and cards show their test files or the step only.

Setup prints one line for each change: each reporter that it wrote, and the old and the new `test.fileCommand`. When
setup runs again, it does not add a reporter that `test.fileCommand` already names. It writes a reporter again only
when the copy in your project is different. `conveyor.sh setup pack-commit` commits the reporters with the pack,
because a card's worktree has only the files that are committed.

If you run `test.fileCommand` yourself outside Conveyor, the node:test reporter prints one
`TESTRUN skip` line per file with the counts of skipped and todo cases. The other reporters do nothing.
A skipped or todo case gets no mark. node:test and Jest give the count of a test file when that
file ends, and mark each case when it ends. So while a file runs, the number of done cases can be more than the count.

To stop setup from adding a reporter, run `conveyor.sh setup --test-progress no` (`/conveyor-belt:setup` asks this
question). To take out a reporter that setup added, remove its setting from `test.fileCommand` in
`.conveyor/project.json`, delete its file in `.conveyor/reporters/`, and then run `conveyor.sh setup pack-commit`,
which also removes the file from the commit. Run setup with `--test-progress no` after that, or setup adds the reporter
again.

## Self-heals audit limits

Use **SSOT Drift** to compare copies with their source, **Silent Fallbacks** to find hidden failures
and **Guard Conflicts** to find guards that block features or contradict other guards.
Each wave sends the judge up to 40 groups and 128 KiB of evidence.
SSOT Drift, Silent Fallbacks, Guard Conflicts, Dead Code, Contract Drift, Security, Concurrency, Resource Leaks
and Performance keep sending waves until they cover the scanner's list or reach a stop.
Commit Patterns has its own runner.
The waves share one time limit. Set `tunables.testActionTimeout` in the project pack to change it
for all test actions. The default is 900 seconds.

For **SSOT Drift** only, set these environment variables on the process that runs the audit.

| Variable | Limit | Range | Default |
|---|---|---|---|
| `SSOT_MAX_BATCHES` | Waves per window | 1 to 100 | 3 |
| `SSOT_MAX_GROUPS` | Groups per wave | 1 to 40 | 40 |
| `SSOT_MAX_BYTES` | Bytes per wave | 256 to 131072 | 131072 |

When you file an SSOT batch, `SSOT_BATCH_BODY_MAX` sets the body size at which Conveyor starts a new card.
The default is 60000 bytes. Conveyor keeps each finding whole.

Conveyor saves each wave's findings, cards and skips before it starts the next wave.
With `--batches-dir`, the scanner writes one window of files at a time. The existing
`--max-batches` option sets the window size. It can take more than 100 windows to finish.
Without `--batches-dir`, the scanner returns one bounded request.

To continue after a stop, start the same audit again with the same project, commit, area,
judge, fallbacks and profile. Conveyor checks the evidence again and sends only outstanding pairs.
It checks the daily spending limits before each call. A stop never starts another run.
The new test action names the earlier action in `resumedFrom`. Each call counts toward cost once.
After a complete run, you can check open findings again.

The test action shows the current wave in `batch` and the wave count in `batches`.
Before the scan ends, unknown counts are `null`. The `coverage` fields mean the following.

| Field | What it counts or shows |
|---|---|
| `candidateGroupsTotal` | Groups the scanner found |
| `handledGroups` | Groups the scanner excluded as handled |
| `includedGroups` | Groups in request files |
| `reviewedPairs`, `remainingPairs` | Required pairs with and without a valid finding or skip |
| `reviewedGroups`, `remainingGroups` | Groups with every required decision and groups still pending |
| `incompleteReason`, `resumable` | Why coverage stopped and whether you can continue |

If one group is too large, Conveyor can split the requested pairs and keep the evidence intact.
If a single pair still exceeds the limit, check its ID and the byte limit in the reason.
Only a complete scan of the whole project can advance the watermark.

The `SKIP` ledger excludes a pair until its evidence fingerprint changes.
If coverage falls short, check which groups remain before you change the limits.
After a fix lands, `verify` checks the original symbols or guard inputs on the default branch.
If a limit prevents that check, Conveyor reports `Could not verify`.

## Self-heals expiry

The rule `healsdays` sets how many days an entry of the Self-heals list can go unfixed and unseen
before it leaves the list. An entry of effect harm does not expire. A parked `cleanup` entry (a follow-up kept on
the list for a harm batch card) does not expire either. The number is from 1 to 3650, and 30 at first. `conveyor.sh control rules healsdays=<days>` sets any number in that range. The row **Self-heals expiry** on the Rules tab sets 7, 14, 30, 60 or 90 days, and also shows the number in force when it is another.

An entry that a batch card holds does not expire. Any other entry that nobody has seen again for that many days moves to a record
of expired entries, with the date and the reason `expired`. A finding that the judge sorts to the list again takes
its entry back until [the archive run](commands.md) moves it. A finding seen again
while its entry is on the list is of the card that saw it: the next batch card of its area waits until that card lands or
closes. An entry that a shut batch card gave back counts its days from that day. An entry with no date of its own is dated
when Conveyor first checks the list, so it stays for the whole number of days. Conveyor checks the list at most once a minute.

## Batch card size

The rule `batchsize` (`rules.batchsize` in the control record) sets the most entries one batch card of the Self-heals
list or one docs sweep card holds. The number is from 1 to 20, and 10 at first. A control record with no `rules.batchsize`, or with a value
that does not read, gives 10. `conveyor.sh control rules batchsize=<1-20>` sets it and refuses any other value. The
row **Batch card size** on the Rules tab shows the current size. Type a whole number from 1 to 20 or use **−** and **+**.
The rule applies to each batch card and docs sweep card filed after you set it: by **Batch fix** and **File docs sweep card** on the Board, by
`conveyor.sh heals batch` and `conveyor.sh heals docs`, and by the rules **Auto-file docs sweeps**, **Auto-file harm batches** and **Auto-file self-heals batches**. A card
filed before keeps its entries.

For automatic harm and Self-heals batches, Conveyor groups ready entries in each area by file before it applies
the size limit. It keeps cleanup entries separate and queues the group whose first entry expires soonest.

## Self-heals fix

The pack's `heals.fix` sets the default models of `conveyor.sh heals fix` ([Commands](commands.md)).
`conveyor.sh control heals fix.fixer|fix.judge|fix.second [<cli>] <model> [<effort>]` sets a model in the control
record, and that setting wins over the pack. The five **Self-heals** rows on the Rules tab (**Models & AI**) set
**Check: first reader**, **Check: second reader**, **Fix: fixer**, **Fix: judge** and **Fix: larger model** with CLI,
model and effort menus; click **Save** to save a row, **Cancel** to discard edits, or **Undo** to restore the previous
step setting. **Default** shows the model the step will use ([Board](board.md)).

For both check readers and each fix step the pack leaves unset, Conveyor reads `defaults.heals` in
`control-defaults.json`. Conveyor keeps the default even when Claude does not list that model.

- `fixer`: the model that fixes the entries first.
- `judge`: the model that grades each fixed entry.
- `second`: the model that takes each entry the first steps did not pass.
- `estimate`: the dollars that one entry is estimated to cost, with the three steps on these models. Not set: 0.10.
  With a `control heals fix.*` setting, the Board gives no estimate until a run on it is done.

Each step runs on the CLI of its model, at the effort that its `control heals` setting gives. With no such effort, it
runs at medium effort on Claude and Codex. OpenCode runs with no variant and Antigravity uses the model's own effort.
The pack's `fixer`, `judge` and `second` can be any well-formed model of any installed CLI (resolved by the model
catalog or prefix: `claude-`, `gpt-`, `opencode:`, `gemini-`). When a model has no resolvable CLI, `heals fix` does
not start and names it.

For each file, `heals fix` checks that only comment or doc text changed and that no other file changed.
It rejects edits to tool instructions such as `shellcheck` or `@ts-ignore`. It applies the size limits in
`lint.commands`. The JavaScript and TypeScript proofs look for packages in
main's `node_modules` first.

Before each landing, Conveyor sets up dependencies in the check worktree and runs `test.checkCommand` once
on the combined changes on current main. The command holds a test slot. If it fails, Conveyor checks main
alone. If main passes, Conveyor checks the two halves separately and splits each failing half again.
If main fails or all files fail, Conveyor keeps the branch. Failed entries stay open with the check's reason.
The rest must pass together. The models, prompts, judge rules, size limits and card checks stay the same.

The judge and second model each have a branch, `heals-fix/<run id>/judge` and `heals-fix/<run id>/second`.
Each lands the files that fit main. Conveyor checks each merged file against main again. It never chooses a side
in a conflict. The second model gets one more pass on the current text of files that did not fit. Only comment
and doc changes that pass the checks can land in the last commit. The first extra pass uses
`heals-fix/<run id>/retry`. Later passes use `retry1`, `retry2` and so on. The same dollar
limit, models and judge apply. A failed commit leaves its entries open without changing the other results.

Conveyor removes a branch after it lands. It keeps failed branches for up to three runs. To land saved work,
run `conveyor.sh heals fix land <run id>` or click **Land the saved work** twice on the Board. The same checks apply.

## Dollar limits

When Codex resumes a session, only the new tokens count toward the limits. If Codex gives the total for the
thread, Conveyor subtracts the previous counts for fresh input, cache writes, cache reads and output.
If Codex gives the counts for the turn alone, Conveyor uses them as they are.

The correction covers Codex rounds from 2026-12-02 on. It skips rounds that the engine already counted
by turn. It checks the engine on the card's `worktree` line and any change on a `start` line.
Stop the loop and plan runs on the build machine.
From a full Conveyor Git checkout with the recorded engine commits, run this command once.
Add a `--project` pair for each other project.

```sh
PYTHONPATH=conveyor python3 -m pylib.correct_codex "${CODEX_HOME:-$HOME/.codex}/models_cache.json" \
  --project conveyor/state .conveyor/project.json
```

Use the project's state folder and pack file. The command saves each file with the suffix
`.before-codex` before it changes the file. If you run it again after an interruption, it numbers new
backups and keeps the earlier ones. It prints the sum for each affected card and the cost
through landing. Later calls also count toward the limits. Each changed step keeps its original
counts and cost in `codexCorrection`. Check entries with `estimate` for the lower and upper bounds.
When the counts alone do not prove a resume, the limits keep the higher amount.
Keep the Codex `sessions` folder beside `models_cache.json` for the correction. Conveyor matches safety
checks to their parent thread or, for older cards, to the card folder and step times. The report
compares each project's daily card tokens and dollars before and after correction. It lists unpriced
steps, changed lines and lines marked `estimate`. Each stored copy counts as a line. The daily
cost counts each call once. Tokens exclude cache reads. A safety check with no price adds
tokens only.

The rules `cardusd` and `issueusd` set the most a card can spend, and the most all the cards of one issue can spend
together. Each is a whole number of dollars from 1 to 100000, or `off`. At first `cardusd` is 10 and `issueusd` is 25.
`conveyor.sh control rules cardusd=<dollars|off>` and `conveyor.sh control rules issueusd=<dollars|off>` set them.

Before each build, fix or rebase session, Conveyor adds up the cost of the steps in the card records, with the calls of
the judge in their reviews, the split check and the fast
resolver's call that merges conflicts with main (a `fit` line), at the list price of their models (the prices of
[The Board](board.md#rules), with the pack's `prices` over them). The limits for a card, an issue and a day exclude Foreman, lane, plan and self-heal sessions.
The card counts its own steps. The
issue counts the steps of all its cards, split parts and local review follow-up cards (follow-ups of follow-ups too),
also the cards that `conveyor.sh retry` took out of the records. Each local review follow-up card records its parent
issue and root issue on its `picked` line. Other cards with no issue have no issue limit.

At a limit, Conveyor does not start the session. It blocks the card and keeps its work as a patch. The issue limit is
checked first. The reason names the limit and what was spent, for example `stopped at the dollar limit of the card: it
spent $12 of $10`. Conveyor does not end a step that runs, so a card can pass a limit by one step. A Claude Code
build, fix or rebase session is the exception when its `claude` takes `--max-budget-usd` and at least one limit is on
(not `off`): Conveyor gives it the smaller of the dollars the card has left under `cardusd` and the dollars its issue
has left under `issueusd` (or under the raised limit of its issue), counting only the limits that are not `off`, and
Claude Code stops the session at that amount. With less than $1 left under any active limit, Conveyor does not start the
session and blocks the card, as at the limit. The reason says what is left, for
example `stopped at the dollar limit of the card: it has $0.20 of $10 left, less than the $1 a session needs`. When
the model API refuses a try and Conveyor tries again, the next try gets that amount less what the refused tries spent,
never more. A build that ends with exit 0, zero output tokens, no reply and no change counts as a model API failure, so
Conveyor retries it that way and does not resume it. Any other build that exits 0 with no reply and no change is
resumed one time only when its output identifies a session to resume (a session ID with a model response or item).
The resumed build gets that amount less what the earlier tries spent, never more. If Conveyor cannot resume it, or
if the resumed build also ends with no reply and no change, the card is blocked. A main-red fix card is the exception: its
cases run again on main, and when they all pass and main did not move while they ran, the card closes as not needed. When the earlier tries left
less than one cent of that amount, Conveyor does not try again or resume: the card is blocked, and the reason says
`its tries spent all that its dollar limit left`. To let the card go on,
raise the limit or set it to `off`, and give the card back with `conveyor.sh retry <issue>`. When a step has no price, the total is
not known and the limits are not checked: the session starts, and the log of the loop says so. The dollars a Claude Code
session gets then count only the steps that have a price.

To let one issue go on without a change to the limits of the other cards, run `conveyor.sh retry <issue> --usd
<dollars>`. The value is a whole number of dollars from 1 to 100000. For that issue, it replaces both `cardusd` and
`issueusd`: each card of the issue, and all of its cards together, can spend up to it. If you retry a split part
by its issue number, you raise the shared limit of its parent. This also applies to parts of a change that grew.
Other issues keep the project limits. The raise stays until you set a new value with `--usd`.
`retry` refuses a value at or below
what the cards of the issue spent, says that amount, and does not give the card back. It also refuses when that amount
is not known. At the raised limit, the reason says so, for example `stopped at the dollar limit of issue #12 (raised
for this issue): its cards spent $31 of $30`.

The rule `dayusd` sets a daily limit: near it, Conveyor starts no new card until the next day, unless you change the limit. Cards already in
flight go on, so the day's spend can pass the limit. It is a whole number of dollars from 1 to 100000, or
`off`. At first it is `off`. `conveyor.sh control rules dayusd=<dollars|off>` sets it. The day is the local day of the
machine that runs Conveyor, from midnight. Today's spend counts all of Conveyor's costs for the project: card steps that ended today (including cards that `conveyor.sh retry` took out of the records), Foreman, lanes, plans, self-heals, research reviews, compare readings and test actions. It also includes model calls to check issues before filing, prepare release notes and suggest rules for repeated findings. In a host project, `planissues --check` checks paths. The judge runs when you file the plan.
The Board writes today's Foreman and lane totals to `outside-cost.json` in each project's state folder whenever those figures change. These totals include non-interactive Codex, Claude, Antigravity and OpenCode runs that a Foreman or a lane starts from a shell command, in any folder, and their child sessions. Calls recorded in Conveyor's own spend files stay out of `outside-cost.json`. It writes the IDs of the models that they ran to `outside-models.json` there. `outside-cost.json` holds only the day, the reading time, the dollar totals and the counts with no price (no session text, name or path). A file from another day counts as 0. When the Board is off, the last reading of today still counts, and the pause reason gives its reading time once it is more than 15 minutes old. If the file is missing or unreadable, Conveyor keeps picking on card steps and the local spend records, and Health reports that the outside cost was not read.
On one machine, OpenCode and Antigravity Foreman calls and all plan, self-heal, research review, compare reading and test action calls count once from the build machine's own spend files, never from `outside-cost.json` too.
A step or call with no price is not counted, and the log of the loop says so.

When today's spend is 90% or more of the daily limit, Conveyor starts no new card: no issue, review follow-up or split
part. Running cards, Foremen and lanes are not stopped. Health and `foreman status` show the total and, when outside costs are present, the split by kind, for example `paused by daily limit: today's spend $1362 is 90% or more of the $1500 daily limit (cards $1190, Foreman $121, lanes $51)`. Picks start again the next day, or
when you raise the limit or set it to `off`.

## Blocked cards in a row

When a number of cards in a row end blocked, Conveyor starts no new card. A fault that blocks every card, such as a
broken rule, prompt or tool, then does not block the whole queue and spend the day's money. The rule `blockrun` sets
the number. It is a whole number from 0 to 100. At first it is 3, and `0` turns the pause off.
`conveyor.sh control rules blockrun=<0-100>` sets it.

A card shut by you does not count, and a card that waits for your yes to a visible change or to a lint policy change
does not count. A split part that waits on a shut part does not count. A card that is blocked because its process
stopped when the machine or the loop stopped does not count. A card that lands sets the count back to zero. A blocked card that you give back with
`conveyor.sh retry` leaves the count.

While the pause stands, cards already in flight go on. The loop log says
`picks paused: 3 cards in a row blocked: #7, #8, #9`, and the Foreman gets a wake with the same reason.
`conveyor.sh health` shows the reason as `blockPause`, also when no loop runs. A loop that you start again does not
pick a card while the pause stands. To start the
picks again, find and fix the cause of the blocks, and then run `conveyor.sh control resume`. A
`conveyor.sh control release` of an issue or of a card that you run also sets the count back to zero. When Conveyor
cannot read the count, the picks also stop, and `conveyor.sh control resume` starts the count again.

## Timed pause and quiet hours

A timed pause sets `mode` to `"pause"` and stores a UTC ISO-8601 end time in `pauseUntil` (in the project's control
record for `conveyor.sh control pause`, or in the host file for `conveyor.sh machine pause`). When that time passes,
Conveyor clears `pauseUntil`, sets `mode` back to running, and logs `conveyor: timed pause ended at <time>; resuming`.
A project timed pause does not clear a sign-in pause (`signin` is not `null`). Plain `pause`, `resume`, and `stop`
clear `pauseUntil` ([Commands](commands.md)).

`rules.quiet` in the control record sets recurring UTC quiet hours as `HH:MM-HH:MM`, or `null` when off
with `conveyor.sh control rules quiet=<HH:MM-HH:MM|off>`. On the Board, go to **Rules › Belt & lanes**.
Enter the times in the time zone shown beside **Quiet hours**. The Board converts them to UTC when you save.
Start and end must differ, and overnight windows such as `22:00-06:00` work. From the start time up to the end
time in UTC, Conveyor starts no new cards and reports `paused by quiet hours (until <HH:MM> UTC)`. Running cards
finish, and picks resume when the window ends.

## Split large issues

The rule **Split large issues** on the Rules tab sets what Conveyor does with a large issue before it builds it. It
has three settings: Off, Shadow and On. On is the default for a new project. A project that set the rule keeps its
own setting. `conveyor.sh control rules split=shadow` sets Shadow, `split=off` sets Off and `split=on` sets On.

Conveyor checks an issue when it picks it, before the card builds it. If the check fails, Conveyor tries again
the next time it picks the issue. After a completed check, Conveyor checks again only if you edit the title or
body or if two or more cards of the issue have blocked. It does not check follow-ups, the
slices of a split issue, or fix cards that have no issue. A retry that starts from a kept patch skips the check,
also when Conveyor applies the patch with a three-way merge.

The check for an issue with two or more blocked cards ignores the limits below and always asks the judge. The judge also gets
why each of the last two blocked cards stopped, and is told that Conveyor built the issue twice and nothing landed.
If `retry --fresh` dropped the work of those cards after they blocked, the judge is also told that this work is on no
branch, and that each slice names only files as they are on main and what the slice builds itself. Conveyor counts
only completed checks toward the limit of one such check per issue text. It skips the check when the kept patch of the last
blocked card waits only for your yes. In Shadow, the card's `split` line
records the verdict and the card builds the issue. In On, a split is filed as below, and no slice takes the kept patch
of a blocked card. For any other answer, Conveyor builds the issue as one card. The `split` line of this check holds
`forced: true`.

First, code measures the issue: its Done-when items, the file paths and the area labels that it names, and its length.
It counts the items of the Done when section (a section headed Acceptance criteria or Definition of done counts the
same). When the issue has no such section, or the section has no items, it counts the items of an inline `Done when:`
line instead, split at `; `. The limits are
`split.doneWhen`, `split.files`, `split.areas` and `split.chars` in `.conveyor/project.json`. The defaults are
6 Done-when items, 8 files, 4 areas and 5,000 characters. When the issue is under
all of them, Conveyor keeps it whole and asks no model, except for the check of an issue with two or more blocked cards.
`conveyor.sh split-limits` prints these four limits and `split.partFiles` (below), and
`conveyor.sh split-limits files=5` or `files=default` sets one ([Commands](commands.md#every-command-conveyorsh-takes)). The next check uses the new limit.

When the issue reaches one limit, Conveyor asks the judge (Judge on the Rules tab). The judge gets the issue
and the files that it names, as they are on main. The judge is told to keep each slice to at most `split.partFiles`
files, tests included, with documentation (`*.md`) left out. This limit is for each slice. It does not decide when an
issue is split. Set it on the Rules tab (**Split large issues: Files per slice**) or with
`conveyor.sh split-limits partFiles=4`. Conveyor does not count the files of an answer.

The judge keeps the issue whole if all slices would have to wait their turn to change the same files.
It combines a small slice with the slice it needs if the small slice changes only one file, changes 150 lines
or fewer, or has one or two closely related Done-when items.

If a replacement exceeds that file limit, Conveyor asks the judge for separate cards. The first moves all callers
to the new code. Only the new code runs from then on. A later card waits for the first and removes the old code
and its tests. It covers the Done-when items about the old code. A replacement that fits in one slice can stay together.

Conveyor asks the judge to give each slice only Done-when items that the build and test sessions can
check. A slice can test how approval works. It must not require the owner to approve the slice, a reviewer to sign
off, anyone to merge, release or deploy the change, or a repo-wide full-suite command (such as `test.full` or
`local-checks.sh --full`) to pass inside the sandbox. Conveyor drops full-suite commands from slice Done-when lists
and rejects a slice that holds nothing else.

The judge gets `split.doneWhen` as the limit for each slice. Conveyor counts the items left in each slice.
If any slice exceeds the limit, Conveyor asks once more and gives the slice, count and limit. If the second
split still exceeds the limit but meets the rules below, Conveyor uses it. The `split` line names each slice
over the limit.

The judge answers keep, or split into 2 to 6 slices:

- Each slice has a title, Done-when items of its own and the Done-when items of the issue that it covers.
- Each active Done-when item of the issue (other than Conveyor-owned full-suite commands) is in exactly one slice.
- Each slice is a complete change that works alone, never half a feature.
- A slice that changes the same code as an earlier slice gets a `Depends on:` line for that slice.
- Each slice lists the files it will change. A folder path ending in `/` includes all files under it.
  If only one Done-when item remains in a slice, Conveyor rejects
  the split if that slice shares a file with any slice it depends on.

When the answer breaks one of these rules, or holds no JSON object, Conveyor asks the judge one more time. The second
prompt keeps the first prompt and adds the reason and the first answer. Conveyor checks the second answer with the same
rules and timeout. If the second answer breaks a rule too, or the call fails, Conveyor keeps the issue whole. Conveyor
does not ask again on that card when the first call fails or times out, or when the judge answers keep. The card's `split` line
records the final verdict, the slices and the reason, and always includes `tokens` (zero counts by default). When
Conveyor asked the judge twice, the line also has `first` with the first reason and answer, and `sec`, `tokens` and
`usage` hold the sums of both calls. When Conveyor asked the judge, the line also has the judge's model and the seconds
of the call (`sec`). If the judge's program gave
usage, `tokens` holds those counts and the line also has the token split (`usage`). If the judge's program gave no usage,
`tokens` keeps zero counts, `usage` is absent and the line has `unread` with the reason. The Board counts a priced call in the cost of the card, in the dollars of
**Metrics** (under judge in the cost by step), and as a session of the judge's model.

- **Off**: Conveyor checks no issue.
- **Shadow**: the card's `split` line records the verdict and the slices, and Conveyor builds the issue as one card.
  The card on the Board shows "Would have split into N".
- **On**: Conveyor files each slice as a follow-up of the issue: it has the follow-up label, and its body starts with
  `Follow-up of #N`. The slices of a queued issue go in the queue. The slices of a held issue are held. If the issue
  is in the pick order, its slices take its place in the order. The `split` line records if the slices are held. The
  issue becomes their umbrella: Conveyor holds it and does not build it. The slices become its GitHub sub-issues, and
  Conveyor adds a comment that names the slice for each Done-when item. Held on the Board names its slices. Conveyor
  closes the issue when each of its slices is closed or landed ([Issues](commands.md#issues)). An issue split before its slices
  were sub-issues closes when the last slice lands, or closes because main already does what it asks.
  If the issue gets a `Depends on:` line after the pick and before Conveyor files any slices (for example during the
  judge call), Conveyor files no slices, gives the card back to the queue and records no split. If the issue gets a
  `Depends on:` line while its slices are filed, Conveyor gives the card back to the queue and does not record the
  split. The slices it filed, issues or cards with no GitHub issue, wait until the next card of the issue, which the loop picks when
  the issue no longer waits, records the split. In either case, when the judge was asked, its usage is on a `judge` line of the card. Conveyor files
  no slice, and builds the issue whole, when a slice that an earlier card filed for the issue in an earlier version is still
  open, or when it cannot read the
  open follow-ups of the issue. The `split` line tells why. If a card stops after it records the split and before it
  holds the issue, the loop holds the issue and blocks the card. The issue stays held as the umbrella of its slices,
  and Conveyor closes it when the last slice lands. Do not retry it.

A card can stop while it files the slices of a split. When the rule is On, you did not edit the issue, and the issue
can still be split (it does not carry the follow-up label, and for another person's issue Conveyor can still read the
text you released), the next card of the issue files the slices that are missing, unless Conveyor must block the card.
A kept slice that depends on a slice filed again also
gets `Depends on:` the new slice. Conveyor does not pick a slice that the stopped card filed until the next card of
the issue records the split or withdraws that slice. It does not pick a slice that the recorded split does not keep.
It does not pick a kept slice until its `Depends on:` lines name each new slice that
it depends on. When Conveyor reads the issues again after the split is recorded, the slice's own `Depends on:`
lines count, so a change made after the split stays, for example `conveyor.sh control depends <slice> remove
<issue>`. The Board and a run with `--only` show the split as the reason. An issue that
only quotes the text of a slice, in a code block or a quote, is not held. In all other cases, Conveyor ends the
stopped split. For GitHub issue slices, the issue gets back the place of those slices in the pick order, and Conveyor
holds them and then withdraws them. For slices that are cards in the queue with no GitHub issue, Conveyor takes them
out of the queue with no hold and no change to the pick order. If you turn the rule Off, or if
the issue gained the follow-up label or can no longer be split, Conveyor records why it ended the split and skips
the split check. With the rule Off or the follow-up label, Conveyor builds the issue whole. If you turn the rule back
On and retry the same issue, Conveyor checks it again even if you did not edit it. Conveyor blocks the card and does
not build the issue in these conditions:

- it cannot read the records that tell if a card stopped in a split,
- it cannot read the issue,
- it cannot read those slices or the queue of cards with no GitHub issue,
- for slices that are cards with no GitHub issue, a part that left the queue cannot be matched to one slice of the plan
  (its picked line lacks an entry or title, no slice or more than one slice has its title, or another part is already in
  that slice),
- for slices that are cards with no GitHub issue, a slice of the plan is missing and a branch landed with `land-branch`
  that left the queue could be that slice,
- GitHub does not confirm that it closed one of the GitHub slices,
- a card already took one of the GitHub slices,
- when taking slice cards out of the queue, one already left the queue (because a card picked it or it landed: then
  Conveyor takes none of them out) or one stays in the queue.

When a GitHub slice of a split cannot be filed, Conveyor holds all the other slices of that split,
filed or kept from the stopped card, and then withdraws them. It blocks the card when a card already took one of
them, or when GitHub does not confirm that it closed one of them. When a slice card with no GitHub issue cannot be
made, Conveyor takes the other slice cards of that split out of the queue, and blocks the card if one already left or
stays in the queue. If GitHub does not confirm a close, the slice can
stay held. When a later card files the split whole and the issue is queued, that card queues such a slice again. A
kept slice that you held stays held until you release it.
GitHub can save a slice although its create fails, for example
when it times out. Conveyor then looks for that slice in the open issues and withdraws it with the others. If Conveyor
cannot read the open issues, or the slice is not in them yet, it blocks the card, because GitHub can still save it.
When the privacy check stops a slice before Conveyor sends it, Conveyor does not block the card for that slice.

The Health panel shows the cards that Conveyor checked while the rule was Shadow or On: how many it kept and how many
would split, and the first-review GO rate and the fix rounds of each group. A first review whose findings the judge
all declined or found outside the card's change counts as a GO.

## Pick settings

Set **Pick settings** to **Off** or **On** on the Rules tab. Off is the default. You can also run
`conveyor.sh control rules pick=off` or `conveyor.sh control rules pick=on`.

With On, Conveyor picks once per card, after the split check and before the build. Each slice of a split issue gets
its own pick. Fix cards that have no issue get no pick. Code puts the card in a group, and no model is asked:

- **small**, **medium** or **large**: small when the issue is under all the `split` limits in `.conveyor/project.json`.
  Medium when it is under two times each of these limits. Else large.
- **pipeline**, **docs** or **code**: pipeline when the issue names a path in `pipelineFiles`. Else docs when it has
  the label `documentation`, or when each path that it names is a Markdown file or a file under `docs/`. Else code.

The group is the two words, for example "small docs". The choice is the builder the card uses.
When you set the builder of a card (`conveyor.sh control card <issue> builder [<cli>] <model>`), the choice is your
setting, and the pick says `owner`. Each step line of the card from then on, up to its end, has a `pick` field:
`group`, `choice` (model and effort), `by` (`owner` or `auto`) and `mode`. A retry or restart keeps the group.

- **Off**: Conveyor records no pick, and asks the judge nothing.
- **On**: Conveyor records the pick and uses the judge's seats unless you set them for the issue.

### The judge's choice of seats

With On, Conveyor asks the project's judge one time before each card, as Pick for me does
([Settings for one card](#settings-for-one-card)). The judge chooses a model and an effort for the builder, the
reviewer and the judge of the card. You can set a pick list for each seat: the models that the judge can give the
seat, each with its own effort range. The judge sees only the models of the list and the efforts in each range.
Conveyor then fits each choice to the pack:

- For a seat with a pick list, a model that the list does not name changes to the model of the list that is
  nearest in price. When the price of a model is not known, it changes to the project's model for the seat, if the
  list names it, else to the first model of the list.
- For a seat with no pick list, the judge can give the seat any model of the catalog for any installed CLI, at any
  effort that the model takes (see the list below).
- An effort outside the range of the model changes to the nearest end of the range.

The pick list changes only the judge's choice. It does not restrict the settings that you set by hand, the model menus
or Pick for me.

Set a pick list in `.conveyor/project.json` as `pick.<builder|reviewer|judge>`: an object with a key for each model,
and `{"min": "<effort>", "max": "<effort>"}` as its value. Each model must resolve to a CLI (from the catalog or by
prefix: `claude-`, `gpt-`, `opencode:`, `gemini-`). Each effort must be one that the model's CLI takes: Claude takes `low`, `medium`, `high`, `xhigh` and `max`, and
Codex takes `minimal`, `low`, `medium`, `high` and `xhigh`. An Antigravity model takes the efforts that `agy models`
lists for it: `agy models` lists `gemini-4-neon-low` to `gemini-4-neon-xhigh`, so `gemini-4-neon-high` takes no
`max`. A model that `agy models` lists no efforts for takes each effort that `agy` takes. You can leave out `min` or `max`: then the range has no
limit on that side. For example, `"builder": {"claude-opus-5-6": {"min": "medium", "max": "high"}}` changes a choice
of Sonnet 5.6 at `low` to Opus 5.6 at `medium`.

On the Board's Rules tab, the **Pick settings** row shows each seat on its own lines, with its pick list or **All
models, any effort**. Each model of the catalog has a checkbox. Select the models that the
judge can give the seat. For each selected model, choose the lowest and the highest effort, or **Any** for no limit.
Then click **Save** for the seat. When you clear all the checkboxes of a seat and click **Save**, Conveyor removes its
list. `conveyor.sh pick models <builder|reviewer|judge> <model>[=<min>-<max>]...` and `conveyor.sh pick models
<seat> clear` do the same, for example `pick models builder claude-opus-5-6=medium-high claude-sonnet-5-6=-low`.
Conveyor refuses a model with no resolvable CLI, an effort that the model does not take, and a lowest
effort that comes after the highest effort. Then the pack does not change.

The `pick` field of the card has `asked`: the three seats as Conveyor fitted them, and the judge's model. Each seat
has the model and effort that the judge gave (`asked`) and its reason. A seat that Conveyor changed has `clamp`,
which says what changed and why. When the judge fails, times out or names no model, `asked` has `failed` with the
reason, and the card uses the project's seats. On the Board, a card shows the seats it runs on, with the judge's
reason and the clamp for each seat the judge chose ([Settings for one card](board.md#settings-for-one-card)).

With On, the card uses these seats, with these exceptions:

- A seat that you set for the issue (`control card`) keeps your setting.
- When the project sets a light judge (`control judge light`), it replaces both the picked judge and any judge set for
  the issue (`control card`) on reviews with no P0 finding and no change to `pipelineFiles`.
- When a seat of the judge's choice runs on a Claude account at either usage limit, the card uses the project's
  seats, and `asked` has `guard` with the reason.

The judge's call has a card line of its own, step `seats`, with its tokens. The Board counts its cost in the cost of
the card. A card that starts again for the same issue (a retry or a restart) asks the judge again, as each card does.
If the judge fails, the card uses the project's builder unless you set one for the issue.

The Cost panel shows the picked cards in a table with one row for each group and builder.


## Judge replay

A judge replay tells you how a different judge would rule on the findings that your judge already ruled on. It runs
only when you start it. Start it from the Cost panel on the Board, or with
`conveyor.sh pick replay judge [<cli>] <model> [<effort>] [--last <n>]`. Any well-formed model of an installed CLI works.
Name its CLI before the model if needed. With no effort, the effort is medium.

The replay takes the newest review lines, in the card records and the retried lines, where the judge accepted,
declined or ruled OUTSIDE findings. By default it takes 20. `--last <n>` sets a different number. For each review, the replay judge
gets the same findings, the issue, the change of the card, and the findings declined on the cards of the issue that
the recorded judge read before it waited for its CLI. A decline made or replaced during that wait is not in the list.
An older review line that does not record when its judge read the list uses the time of the review less the judge's
seconds. For such a line, the list can hold a decline made during that wait.
Each finding has its `proof line` mark, which the engine reads again from the finding and
the change, as it does in a review. When a fix round came before the review and the review line keeps the findings
that the fix round was told to fix, the replay judge also gets them, each with its `E<n>` ID and, when the judge gave
one, the reason that the judge accepted it, as the recorded judge got them. An older review line does not keep them,
and its replay gets no such findings. These are the lines that the review recorded.

The change is the one that the review read, on the commit that the review ran on. Each review line keeps the staged
tree that its review read, so a review that a fix round came after, such as a first NO-GO review, is replayed on its
change from before that fix. A git ref under `refs/conveyor/reviewed/` holds each such tree, so `git gc` keeps it.
The archive run removes the ref when no review in the card records or the retried lines uses the tree.
It keeps the trees of reviews still in progress. Git can remove a tree after it loses its ref. A review line without
the tree in git uses the commit that landed, or the kept patch of a blocked card. A review is skipped when it has
none of these. It is also skipped when the change does not apply on that commit, or is not the change that the judge
read: the patch-id must be the one that the review line keeps. For a finding of a kind that the project always
accepts, the replay uses the ruling that the judge itself gave. A finding that the judge ruled OUTSIDE, also one that
went to the self-heals list, is compared as an OUTSIDE ruling: the replay agrees only when it also rules OUTSIDE.

The replay changes no card and no setting, and it runs no tests. The result shows:

- How many findings the replay judge ruled on as the recorded judge did.
- Each finding where the two rulings are different, with its severity (`P0` to `P3`, or none), the recorded ruling,
  the replay ruling (accept, decline or outside) and the reason that the replay judge gave. The command prints these
  findings as a table, one row for each, before its result line, for you to decide which ruling is correct.
- The findings that got no answer, for example when a judge call fails.
- The cost of the replay, and the cost of the recorded judge on the same reviews.

`--estimate` prints the estimated cost and calls no model: the token use of the recorded judge, at the price of the
model that you chose. On the Board, **Estimate the cost** shows this estimate, and **Run the replay** starts the
replay after a second click. Only an admin can start a replay. Only one replay can run at a time.

Each replay writes one line to `replays.jsonl` in the state folder. The line has the result and the usage of each
judge call, also of a call that failed. The Cost panel shows the last replay of each project beside the Pick settings
table.

## The project's checks

Set `test.checkCommand` in `.conveyor/project.json` to a command that runs your project's checks, for example a lint
or shellcheck. Conveyor runs it in the card's worktree at the start of the Test step, except on ordinary cards
when both `rules.push` and `rules.pushbatch` are on. Then it runs once before the push.
A release also runs it on your checkout when `release.versionCommand` changed a file, before
the release commit ([Releases](releases.md), step 6). Exit 0 means that the checks pass.

Conveyor gives the checks `CONVEYOR_LOAD_FACTOR` and runs them once more at normal priority if the command exits
with 124 or every failure reports a time limit. The second result counts, and if it passes, the Test step on the
Board shows why the checks ran again.

`conveyor precheck` gives the check command a temporary folder in `TMPDIR`. For Node commands that inherit
`NODE_OPTIONS`, Conveyor redirects TypeScript build information and Vite's default caches under `node_modules`
to that folder. If a TypeScript build information file already exists, Conveyor copies it there for
the incremental check. Conveyor resets the copy's timestamp so `tsc -b` checks this card's sources
even if another card wrote the file later. Conveyor removes the folder when the command ends.

When the checks fail at the start of a Test step, no test file runs. The test line names the command.
The card goes to one fix session with the output. Conveyor checks the fix and blocks the card if the checks
fail again. This does not use one of the card's 3 test-fix rounds.

When the same change fits cleanly onto a newer main, Conveyor can reuse a passing check even if the
card's tests have yet to pass. It runs the checks again if the command changes or main changes a file
under `.conveyor/`, a path in `test.triggers` or a file the command names.
Your test command can read the original result in its test log folder. The exit is in
`checks/<commit>-<tree>.rc` and the output is in `checks/<commit>-<tree>.out`.

Without `test.checkCommand`, Conveyor runs no such checks.

## Lint

The pack's `lint` field lists your project's lint commands. `conveyor.sh lint` runs them on a change, and `conveyor.sh
doctor` tries each one ([Commands](commands.md)). When the rule Lint check is on, each card runs them before each
review and before it lands ([Lint](cards.md#lint)). The exception is a review of the change that a fix of lint
findings at the landing gate left: while no other session changes it, no lint command runs before that review, because
the landing gate checks it. Without a `lint` field, or with the rule off, no lint command runs in a card.

With the rule on and a `lint` field, Claude and Codex card sessions also run `conveyor.sh lint` before they end.
Claude uses the `Stop` hook in `card-settings.json`. Codex gets the hook through `-c hooks.Stop=`.
An `agy` build, fix or rebase session does the same, from the `Stop` hook in its
`.agents/hooks.json`. Findings that fail the check keep the session going one time, so that it can fix
them. A command that cannot run lets the session end ([Lint](cards.md#lint)).

`lint.commands` is a list. Each entry has these keys:

- `files`: git pathspecs of the source files that the command reads.
- `triggers`: git pathspecs of the scripts, config files, manifests and lock files that change the command's result.
  They are never given to the command as sources. The default is none.
- `run`: a shell command. `{files}` in it becomes the list of files, each one quoted for the shell. A command without
  `{files}` runs on the whole project.
- `fix` is an optional shell command for an entry with `run`. Include `{files}` for the files with findings
  from the change. Use a command that applies safe fixes and exits 0 on success, such as
  `ruff check --fix-only --force-exclude {files}`. The gate gives it the same test slot rules, time limit
  and environment as `run`. Like `run`, `fix` is lint policy.
  Conveyor checks each file separately. The tool can insert lines anywhere. It can change or remove
  only lines the card added or changed. If any edit breaks this rule, Conveyor discards all the tool's
  edits to that file and sends its findings to a fix session. Otherwise it keeps all the edits for the
  [next check](cards.md#lint).
- `ratchet`: `false` makes every finding of the command count, on any line. The default is `true`.
- `complexity`: the rule codes of the command that measure size, such as a limit on the length of a function.
- `size`: in place of `run`, Conveyor's own check of the length of files ([The size entry](#the-size-entry)).

An entry has `run` or `size`, not both.

`lint.policy` is a list of git pathspecs of the files that are lint policy, for example the config files of your
linters. The `lint` field itself is always lint policy. With the rule Lint check on, a card that changes lint policy
stops for your yes after its review. It does not stop when its issue names that file, or for policy files that the
branch changed when you ran `conveyor.sh land-branch <branch> --lint-policy yes` ([Lint](cards.md#lint)). A policy
file that a fix round adds still stops the card. Conveyor reads `lint.policy` from
the pack of your main checkout, not from the card's change.

Git matches the pathspecs. A `*` also matches a `/`, and `:(exclude)<pathspec>` leaves files out.

Conveyor runs the commands from the pack on main. It compares the pack at the base of the change with the pack
in the changed tree to decide which files each command gets.

- A command with `{files}` gets the changed files that `files` matches. A renamed file has its new path. A deleted
  file is never given.
- A new or changed command gets every file in the tree that `files` matches. The same applies when a file that
  its `triggers` match changes. Moving a command in the list or changing only `lint.policy` does not widen the check.
- Every command gets all its matches when a setting in `lint` outside `commands` and `policy` changes, or when
  Conveyor cannot read `lint` from the base or the changed tree.
- When no file is left, the command is not called, and its result is `no files`.
- A command without `{files}` runs when a changed file, also a deleted one, matches `files` or when the rules above
  call for all its matches. If no file in the tree matches `files`, the result is `no files`.

The tree is the worktree as `git add -A` would stage it: a file that is not tracked yet and not ignored is a file of
the tree.

How a command runs: from the top of the worktree, with `bash -o pipefail -c`, on a test slot, for at most 5 minutes.
In `conveyor.sh lint`, `GIT_INDEX_FILE` names a copy of the index that holds the tree, so `git ls-files` in the
command also lists the files that are not tracked yet. `conveyor.sh doctor` gives the command the index of the main
checkout, so there `git ls-files` lists only the tracked files.
Conveyor reads the commands from the pack of your main checkout. The scripts and config files that a command loads
come from the worktree. A card's worktree can be older than a command that you add to main with its script. When the
command has files to check, and a file that its `triggers` match is on main, but main added it after the card's commit
and the card's tree does not have it, the command does not run on that tree. Its result is `skipped: missing <file>, which main added
after the commit of this tree: it runs on the change on main as it is now`. Before the landing gate, the card's change
goes onto main as it is now, so there the tree has the file and the command runs on the change. Put the command's
script in its `triggers`.

A finding is a line of the command's output in this form: `<path>:<line>[:<column>]: <text>`. The path is a file of
the tree, from its top, with no `./`. A path can hold spaces and colons. The first word of the text is the rule code.
Conveyor does not read other lines as findings.

The four results:

- Pass: the command exits 0 and prints no finding.
- Findings: the command exits 1 to 125 and prints one finding or more.
- Skipped: the first line is `lint: missing <tool>` and the command exits 127. Use this when the tool is not
  installed. Conveyor also skips a command that has files to check, but that it does not run because the tree does
  not have a trigger file that main added (above). Its result is `skipped: missing <file>, which main added after the commit of this tree: it runs
  on the change on main as it is now`.
- Execution error: any other result. For example, exit 126, exit 128 or more (also with findings), an exit 127
  without that first line, an exit 1 to 125 with no finding, an exit 0 with findings, or a command that runs for
  longer than 5 minutes.

### The size entry

An entry with `size` in place of `run` checks the length of files. Conveyor does this check itself, with no tool and
no test slot. `size` has two keys:

- `file`: the most lines that a file can have.
- `exempt`: the path of the exempt file, from the top of the project.

A file in the entry's scope with more lines than `file` is a finding, unless the exempt file names it. The finding is
on line `file` + 1, and its text is `size <n> lines, limit <file>`. A last line with no newline is a line. A symbolic
link or a submodule is not counted.

The exempt file has one line for each file that can have more lines than `file`: the path of the file, from the top
of the project. A file that the exempt file names can grow. A line can also name a function: the path, a tab, then
the name of the function. Your own command that checks the length of functions can read these lines. A line for a
function does not exempt its file. When there is no exempt file, no file is exempt. Conveyor reads the exempt file
from the card's tree.

The entry gets its files as a command with `{files}` does. The exempt file is always a trigger of the entry, also
when `triggers` does not name it. So when a card changes the exempt file, Conveyor checks every file of the tree that
`files` matches. When a card removes the line of a file from the exempt file and that file still has more lines than
`file`, the card gets a finding for it, also when the card does not change the file.

Every finding of a size entry is the card's, as with `ratchet: false`, and there is no base run. A renamed file has
its new path. So a renamed exempt file that has more lines than `file` is a finding until the exempt file names its
new path.

### The ratchet

The ratchet decides which findings of a card are the card's own. An old finding that the card did not cause does not
count against the card. Base is the commit that the card's worktree is on.

Every finding of a command with `ratchet: false` is the card's. For any other command, the ratchet judges each
finding:

- A finding on a line that the card added or changed is the card's. Every line of a new file is a changed line.
- A finding with a `complexity` code on a changed line of a file that base has is an exception. It is the card's only
  when the base lines that the card's change replaced do not have the same finding.
- A finding on another line is the card's when base does not have the same finding on that line. Conveyor finds that
  line of base through the diff, so a line that moved down by one is compared with the line above it in base. A
  renamed file is compared with the file under its old path in base.

The same finding has the same file, line, rule code and text. A finding with a `complexity` code on a changed line
can be on any of the base lines that the card's change replaced. The numbers in the text must be equal, but not in a
finding with a `complexity` code. One base finding matches one finding of the card at most. So two equal findings
against one base finding give one finding of the card.

Conveyor gets the base findings from one run of the command on base, in a worktree at `cards/mainrun/<card>.lint` in
the cards folder. A command with `{files}` gets only the files that hold a finding to compare, each under its base
path. A command without `{files}` runs on the whole project. When no finding needs a base finding, Conveyor makes no
base run.

Before the base run, Conveyor makes the base worktree's copies of the files that the command's `triggers` and
`lint.policy` match equal to the card's. It writes each file that the card has and deletes each file that the card
deleted. The other files stay as base has them, also the trigger files of an earlier command. So a card that makes
a rule stricter gets no finding for old code that it did not touch. When a folder above such a file is a link in base
and a folder in the card, Conveyor puts a folder in place of the link for the base run. When the card has a file
where base has a folder, Conveyor deletes that folder for the base run. Before the next command's base run, the
link or the folder is back as base has it.

The base worktree uses the same dependency folders as the card's worktree. Conveyor does not run `worktree.setup`
there. The base run holds one test slot, as the card's run does. Conveyor removes the base worktree when the run
ends. When the base run ends in an execution error or as skipped, the result of the command is an execution error.

For example:

```json
"lint": {
  "commands": [
    {"files": ["*.py"], "triggers": ["pyproject.toml"], "complexity": ["C901"], "run": "ruff check --output-format concise {files}"},
    {"files": ["*.py", ":(exclude)tests/fixtures/*"], "size": {"file": 500, "exempt": ".conveyor/size-exempt"}}
  ]
}
```

### Promoting recurring SSOT findings to lint rules

A pattern scan (`conveyor.sh testaction pattern-scan`, [Commands](commands.md)) reads commits and self-heals to find
bug classes that repeat. Commits or self-heals sometimes repeat a reuse or single-source-of-truth (SSOT) violation,
such as bypassing or copying a canonical helper, parser, formatter or UI primitive. When a deterministic check can
reliably catch that pattern, the scan prefers a `LINT` pattern and card. The proposed card bans the raw or duplicate
pattern and names the project's canonical replacement.

To turn a proposed card into an active lint check:

1. Review the proposed `LINT` card from the scan and file it with `conveyor.sh pattern-scan file <id> --cards <n>` or
   from the Board's Tests page.
2. In that card, add the rule through your project's linter config, `ast-grep`, or a pack lint script that prints
   `<path>:<line>[:<column>]: <text>` findings.
3. Add the command to `lint.commands` if no existing entry runs it, and list its script or config file in `triggers`
   and `lint.policy`.

After the card lands, Conveyor runs the check on later cards before review and at the landing gate while the rule Lint
check is on. If the pattern has a fixed signature or a matched `MATCH` expression, later history scans also count hits
before and after the landing commit. Patterns that a lint check cannot reliably catch stay in the other tiers
(`AREA-RULE`, `BRIEF-HINT`, `TEST-INVARIANT`, `REFACTOR` and `RULE-AUDIT`).

## The test map

The test map tells which test files cover which source files. With it, a card runs the tests that cover its change,
not only the tests with a matching name.

Setup makes the map. It runs your whole suite once with the coverage tool of your language, and it asks you first:

| Language | Tool | How it runs |
|---|---|---|
| Node | V8 coverage (`NODE_V8_COVERAGE`) | one test file at a time |
| Python | coverage.py with dynamic contexts | the whole suite once, one context for each test function |
| Go | `go test -coverprofile` | one package at a time |
| Rust | `cargo llvm-cov` | one test binary at a time |
| Ruby | SimpleCov | one spec file at a time |

Setup finds the language from the files at the root of the repository: `go.mod`, `Cargo.toml`, `Gemfile` or `.rspec`,
`package.json`, then `pyproject.toml`, `setup.py`, `setup.cfg`, `pytest.ini` or `tox.ini`. For Node and Ruby, each
test file runs with `test.fileCommand`, or with `test.command` and the file as `test.list` gives it. Without these,
Node uses `node --test` and Ruby uses `rspec`.

Setup writes the map to `.conveyor/test-map.json`, with the commit and the test command that it was made on. The
field `built` gives the commit of the last whole build of the map. Each whole build sets `built` to the same commit
as `commit`. Setup
then shows how many source files and test files it mapped, and how long the run took. For Node, Go, Rust and Ruby,
if a test file fails under the run, the map does not include it, and the run continues with the other files. For
Python, the suite runs once: the map does not include a test file that has a failed test, and it includes the other
files. The map also does not include a
Node test file that imports `claude-code/testing`, because that file runs only under the test runner of Claude Code.
The map keeps a list of these files, each with the reason, and setup shows how many there are. If your language has
no tool in the table, if the tool fails, or if no test file is mapped, setup tells you. Your cards then find their
tests by name.

To make the map by hand, run `conveyor.sh testmap build`, or click **Build the test map** on the Board's Tests page.
The build runs on the build machine, on a test slot, and makes the map as setup does. The command returns when the
build starts. Only one build runs at a time. `conveyor.sh testmap stop` stops the build, and the map that was there
stays. The file `.conveyor/test-map.build.json` keeps the start, the end, the result and the reason of the last
build. When a build fails, the reason gives the first line of the error, from the run or from the save of the map.
The files of that run stay in the folder `test-map.failed` in the state folder until the next build starts: `pairs`,
`skipped`, `err` (the error of the run), `save.err` (the error of the save) and `log` (the output of the run). When `test.map` is `off`, the command tells you how to turn the map on: remove `test.map` from the pack, then
run setup with `--test-map yes`, or run `conveyor.sh testmap build` again. When your language has no tool in the
table, or the tool is not installed, the command tells you why. When `test.map` names a map that your project keeps itself, the command tells you that Conveyor does not make that map.

To bring the map to the head of main without a whole build, run `conveyor.sh testmap update`. The update reads
`git diff --name-status -M` from the `commit` of the map to `HEAD`. It runs again these test files: each test file
that the diff adds, changes or renames to, and each test file that the map gives for a file that the diff changes,
deletes or renames from. A change to `package.json`, a lockfile, `go.mod` or another manifest goes through the same
diff. For Python, the suite runs once, and the update reads the coverage of only these test files. For Go, coverage
is for each package, so the update runs again all the test files of each package that holds one of these files, or
that holds a test file that the diff deletes or renames from. A test file that
runs again gets its new rows. All other rows stay as they are. A file that the diff deletes or renames from leaves
the map. The update sets `commit` to the head of main when the update started, and `made` to now. When a change
lands on main while the test files run, the update fails and keeps the map as it was: the test files could have read
the change. The next update runs them again. The update keeps `built` and `seconds`, and it adds
`updated`: `at` (when), `seconds` (how long the update took) and `ran` (how many test files ran again). A Node test
file that imports `claude-code/testing` does not run, so `ran` does not count it. When no test
file must run again, the update writes the map at once with `ran` 0, and takes no test slot. Otherwise the update
runs as a build by hand does, and `.conveyor/test-map.build.json` gives `kind` as `update` (a build gives `build`).
When an update fails, the map stays as it was, and the files of the run stay in `test-map.failed`. A test that reads
a file that coverage does not see (a data file, a fixture or a script that it starts) does not run again when only
that file changes. Its rows stay until the next whole build.

The update builds the whole map in place of an update, and tells you why, in these cases:

- There is no map.
- The map was made with another test command than `test.command`.
- The `commit` of the map is not in the history of main.
- The language of your project is not the language of the map.

When `test.map` is `off`, or names a map that your project keeps itself, the command does not update the map and
tells you why.

The map stays current in these ways:

- The whole test on main (`test.main`) and the release check (`release-prep`) make the map again when the map is due.
  The map is due when its `built` commit is more commits behind than `test.mapAge`, or when it was made with
  another test command. A map with no `built` field counts from its `commit`.
  Coverage is then on for that run: `NODE_V8_COVERAGE` for Node, and coverage.py in each Python process for Python.
  If the run passes, Conveyor makes the map from the coverage of that run. It does not run the suite a second time.
  A Go, Rust or Ruby run cannot collect coverage in this way. For these languages, if the run passes, Conveyor runs
  the tests a second time with the tool that setup uses, and makes the map from that run.
- A source file that the map does not cover gets the test files that `.conveyor/test-links.json` links to it. If
  that file gives no test, the source file gets its tests by name. If no test has a matching name, the card runs no
  test for that file.

To turn the map off, set `test.map` to `off` in the pack. Cards then find their tests by name. To use a map that your
project keeps, set `test.map` to its path from the root of the repository. Conveyor reads it in each card's worktree
and does not make it again. The file can be a JSON object (`{"<source file>": ["<test file>", ...]}`) or lines of
areas, one JSON object on each line: `{"area": "<name>", "file": "<source file>"}`, `{"area": "<name>", "test":
"<test file>"}`, `{"area": "<name>", "tests": "all"}`, `{"area": "<name>", "why": "<text>"}` or `{"outside":
"<path>"}`. A test file named without a folder is the tracked
test file of that name. A card does not run the whole suite for the files of an area whose tests are `"all"`. A card
that changes this map runs the tests of each source file whose tests the change changes: the tests that the map gave
the file before and the tests that it gives the file now.

## The host file

The host file, `~/.config/conveyor/host.json`, holds this machine's settings: the terms file, the projects (`records`),
the machine's `cap` and pause, `testSlots`, `reserveCores`, the Claude accounts, the model `prices` and the Foreman's
groups. Setup writes it. [Setup](setup.md#the-host-file) lists its keys, and [Run](setup.md#run) says what each
machine setting does.

### Model prices for the machine

`prices` in the host file holds your model prices, added models and aliases for every project on the machine. Its
entries have the same keys as `prices` in [the pack](#the-pack). Set them on the Board's Rules tab
(Model prices, [The Board](board.md#rules)) or with `conveyor.sh prices` ([Commands](commands.md)). You can save from any
project, and each project uses the change at its next snapshot.

For each model, Conveyor uses the first price that it finds: the one in the project's pack, then the one in the host
file, then the built-in price.

A price that you save counts from that time on. A step that ran before keeps its cost. If the model had no price
then, the step takes the first price that you save for it. Undo of a change also counts from that time on: a step that ran at the price that you undo keeps its cost. Conveyor keeps the earlier
prices in `pricesWas` in the host file, so do not remove that key. It does not see a price that you change by hand in the host file or in a
pack: such a change also counts for earlier steps.

When the host file has no `prices`, the next start of a loop makes the list from the packs of the machine's projects.
It copies an entry that is the same in each pack that has it. An entry that differs between packs stays in those packs,
and the log of the loop names its model. Conveyor does not change or commit a pack. If a pack does not read, or is
not at its project's folder (for example, its disk is not mounted), no list is made and `conveyor.sh prices` saves
nothing. The message names the pack. Mount the disk, or take the project out of `records`, and the next start or save tries again.

### Adding projects and project job state

Set up the first project on a machine with `conveyor setup`, which creates `~/.config/conveyor/host.json` and prepares
the machine for the Board. After that, a Board admin can add existing projects or create new ones with **Add project**
on the Board ([Add a project](board.md#add-a-project)), or with `conveyor.sh project add` and
`conveyor.sh project create` ([Commands](commands.md)).

The wizard changes nothing until you confirm **Review** and start the background job. Here is what each job phase
changes on disk and in configuration:

- **Inspect (`project inspect`)**: reads a private temporary copy and removes it on exit or failure. Leaves a given
  folder unchanged.
- **Test connection (`tracker test`)**: checks access in memory without writing credentials to disk.
- **Repository setup (`mkdir`, `copy`, `first-commit`, `repository`, `push`, or `clone`)**: creates the target folder
  or clones into it, writes starter or validated template files without `.git`, commits `main`, creates or connects
  `origin`, and pushes `main`.
- **Credential (`credential`)**: writes `tracker.authRef` entries to `$XDG_CONFIG_HOME/conveyor/tracker-auth.json`
  (fallback `$HOME/.config/conveyor/tracker-auth.json`, mode `0600`). Tokens arrive on stdin and are never stored in
  job, state, or log files.
- **Configure (`setup`, `preset`, `commit`)**: writes `.conveyor/project.json`, registers the project in `records`
  inside `host.json`, holds existing open issues so nothing builds until released, and commits the pack. The Board
  wizard has no control for a starting preset or skipping the pack commit; only the CLI `--answers` file can set
  `preset` (adding a `preset` step) or `commitPack: false` (skipping the commit in `commit`). On a remote build
  machine, finishing the job adds `{repo, main}` to the Board's own `host.json`.
- **Verify (`doctor`)**: reads project state without changing configuration and reports faults, build readiness, and
  held open issues.

Job metadata, step state, and logs live under `$XDG_CONFIG_HOME/conveyor/machine/project-jobs` (fallback
`$HOME/.config/conveyor/machine/project-jobs`). One job runs at a time, guarded by `project-add.lock`.

A machine-only project (**Keep on this machine only**, or `--home local`) stores a bare repository at
`$XDG_DATA_HOME/conveyor/repos/<name>.git` (fallback `$HOME/.local/share/conveyor/repos/<name>.git`) and sets
`tracker.type` to `"local"` (`storage: "state"` by default, or `storage: "repo"`) and `tracker.forge` to `"none"`. It has no remote account, no backup
off this machine, and no pull requests. Cards land straight on `main` without calling `gh`. When the running Conveyor
is its own Git clone and `setupArgs` omits `--pin`, `project create` adds `--pin` so it does not call `gh` to look up
releases.

### A notice to a webhook

When a card waits for you, the Board and the Foreman show it. To also get a message when you are away from both, set
`notify.webhookEnv` in the host file to the name of an environment variable that holds the address of a webhook:

```json
{ "notify": { "webhookEnv": "MY_WEBHOOK_URL" } }
```

The key is not set by default, and then nothing is sent. Nothing is sent either when the variable is empty or its value
is not an `https://` address. The host file holds the name of the variable, never the address.

A card gets one notice when it is blocked and its decision is open in Needs you, or when it stops for your yes to a
visible change or to a change of lint policy. The notice is one HTTPS POST with the header
`Content-Type: application/json` and this body:

```json
{"text": "Conveyor: card <card id> (#<issue number>) waits for the owner: <reason>"}
```

The reason is the first line of the block reason, cut to 200 characters. The notice holds no diff, no file content, no
project name and no machine name.

A notice is sent once for each card. The engine keeps the ids of the cards it sent in `notify/sent` in the state folder,
and writes an id only after the webhook answers with a 2xx code. When the send fails (no answer in 10 seconds, or a
code that is not 2xx), the engine logs one line that does not hold the address, and sends the notice again in the next
pass.

### Machine-wide updates

The `updates` object in `~/.config/conveyor/host.json` sets how Conveyor updates this machine. Change these settings
in **Rules › All projects** on the Board (except `keepVersions`), with `conveyor.sh self-update policy`, or directly in
`host.json`. Invalid keys or values exit with an error instead of falling back to defaults.

- `mode`: `"auto"`, `"notify"`, or `"off"` (default `"auto"`). `"auto"` installs updates automatically when allowed.
  `"notify"` alerts without installing. `"off"` stops automatic installs and hides the alert-strip row. An installed
  Board still runs `self-update check --json` on each update pass.
- `channel`: `"releases"` or `"main"` (default `"releases"`). `"releases"` follows published `vX.Y.Z` tags. `"main"`
  follows pushed `main` commits.
- `when`: `"idle"` or `"window"` (default `"idle"`). Under `mode: "auto"`, `"idle"` starts an update only when the belt
  is idle, and `"window"` starts one only inside `windowUtc` and when the belt is idle.
- `windowUtc`: `"HH:MM-HH:MM"` in UTC (default `"03:00-05:00"`). Sets the quiet window used when `when` is `"window"`.
- `checkMinutes`: integer from `15` to `1440` (default `30`). Sets how long a cached upstream check stays fresh.
- `keepVersions`: integer from `2` to `10` (default `3`). Sets how many taken commits `prune` keeps in
  `${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions/` for each project. `prune` also keeps `pin.commit` and any
  commit still used by running cards, loops, services, or another project. Set it in `host.json` or with
  `conveyor.sh self-update policy keep=<n>`.
- `pin`: `null` or an object with `version`, `commit` (40-character lowercase hex SHA), `at` (UTC ISO timestamp),
  `by` (actor name), and `reason` (0 to 240 characters). A non-null pin pauses auto-update until cleared. Rollback
  and version pinning write this object automatically.

An automatic update never installs a commit that the running commit already contains. Before it starts an apply, the
Board's update pass and `self-update apply --auto` run `git merge-base --is-ancestor <target> <running commit>` in the
plugin repository (fetching the target into `mirror.git` first when local repositories do not hold it). If the target
is an ancestor of the running commit, automatic update skips it with the reason `older`. If the commit order cannot be
read (for example, the fetch fails, the history is shallow, or the running commit id is unavailable), automatic update
skips it with the reason `unknown-order`. Without `--target`, `self-update apply` fetches the latest commit or release
for `updates.channel` first instead of using the cached check result. If that fetch fails, it exits with the reason and
changes nothing. On `channel: "main"`, if the fetched commit matches or is an ancestor of `default-version`,
`self-update apply` without `--target` changes nothing and says the engine is up to date. `self-update apply --target`,
`self-update pin`, and `self-update rollback` can still move to an older commit.

An automatic update never enters the waiting drain or holds back a ready card. With `when: "idle"`, and inside
`windowUtc` with `when: "window"`, `self-update apply --auto` reads every project in `host.json` first and checks again
before restarting. If a card is running, a release run is under way, a card waits for a machine slot, or a released
issue or queued card is ready in any project, the update stops with state `idle` and reason `belt-busy` and writes no
restart marker. The next update pass checks again. A manual `self-update apply` drains as before. A card that becomes
ready during the short restart waits only for `RESTART_LIMIT`.

An automatic update does not repeat a target commit whose last automatic attempt ended `failed` or `cancelled`. Before
it starts an apply, the Board's update pass and `self-update apply --auto` read `self-update-history.jsonl` in
`~/.config/conveyor/machine/`. If the last entry for the target commit is an automatic attempt with state `failed`,
automatic update skips it with the reason `failed-before`. If it is an automatic attempt with state `idle` and error
`cancelled`, automatic update skips it with the reason `cancelled-before`. A new target commit or a manual
`self-update apply` clears `failed-before` and `cancelled-before` for that target, and the Board's update row shows the
skip reason. If `self-update-history.jsonl` is a symlink, is not a regular file, cannot be read, or contains an invalid
JSONL line, the Board's update pass skips automatic update with the reason `history-invalid`, and
`self-update apply --auto` exits `1` with a read error instead of printing `history-invalid`. A new target commit does
not clear `history-invalid`. A manual `self-update apply` replaces the path with a new regular file (when it is not a
directory), which clears `history-invalid` for an unreadable file, a non-regular file, or a symlink whose target has no
invalid JSONL. Because the manual append keeps existing lines (including lines read through a symlink), an invalid
JSONL line remains until you fix or remove `self-update-history.jsonl`, or until later entries push the line past the
history limit.

When a pick starts no card because the machine holds back new cards, the loop prints the refusal reason from
`room.json` once until the reason changes. This covers the machine cap, the host pause, another project's turn, an
unread host file, a machine lock timeout, and a restart marker. For a restart marker, the loop prints the reason once
for each marker. It does not repeat that line while the same marker stays in place. That includes when the marker moves
into the applying step or when another refusal happens in between.

On the Board, any signed-in user can view update status and the version list. Only a Board admin can change update
policy, trigger checks, apply updates, roll back, pin, unpin, skip a version, cancel a drain, or sync the Board
([Board update endpoints](#board-update-endpoints)).

When a loop runs from a checkout with no commit in `machine/loop.json`, `conveyor.sh self-update status` prints
`checkout` for the machine instead of `stopped` (and sets `running.machineState` to `"checkout"` with
`running.machineCommit` as `null` in `--json` output). When no machine process runs, `self-update status` still prints
`stopped`, and an update or `conveyor.sh install-service` starts the service as before. In the `checkout` state,
`self-update apply --auto` and the Board's update pass do not treat a project's engine commit as the running machine
commit, so an automatic update still starts while keeping the `failed-before` and `cancelled-before` rules. If
`updates.mode` is `off` or no installed version exists for the target, the update leaves the running checkout process
alone; if no unpinned, non-checkout project exists to restart it from, the update fails and leaves the checkout process
running so automatic updates do not repeat. In any of these cases you can restart it by hand with
`conveyor.sh install-service` in a project checkout that pins or follows a commit. A skipped or failed restart is
recorded with step `machine-restart` and shown as a warning in **System › Health** until the machine runs the target
commit (or any known commit for a no-commit warning).

Each update refreshes `default-version` and a regular-file `~/.local/bin/conveyor` launcher atomically. Conveyor
leaves symlinked launchers (such as Homebrew installs) and absent launchers unchanged. It also leaves other file types
unchanged and reports a warning in **System › Health**.

On a two-machine setup over SSH, the build host runs the update stages and passes `servicecheck` before the Board
device installs that commit, refreshes its own `~/.local/bin/conveyor`, and runs `conveyor.sh board` to renew the
Board and `conveyor-term`.

A project-level `plugin.commit` pin in `.conveyor/project.json` takes precedence over machine-wide `updates.mode`,
`updates.channel`, and `updates.pin` for that project. Machine-wide updates, rollbacks, and pins skip it. A project
that uses `plugin.follow` obeys `updates.pin` and `updates.mode`, and when unpinned uses `updates.channel` if set in
`host.json` (otherwise its own `plugin.follow` value).

### Board update endpoints

The Board serves HTTP endpoints under `/api/update` for machine-wide Conveyor updates. The handlers run
`conveyor.sh self-update` locally on one machine, or over SSH on a separate build host.

Any signed-in user can read status and versions:

- `GET /api/update`: returns `self-update status --json` with `skipped` read from `update-dismissed.json` in the Board
  output folder. It returns `500` if `update-dismissed.json` is a symlink, not a regular file, or invalid JSON with
  anything other than the single key `skipped` (`vX.Y.Z` or `null`).
- `GET /api/update/versions`: returns `self-update versions --json`. It accepts only `?limit=` from `1` to `50`.

Only a Board admin can call `POST /api/update/*`. Each request needs a valid session, `Content-Type: application/json`,
an allowed origin, and a JSON body of at most 4096 bytes. Signed-out requests return `401`, and non-admin members
return `403` with `only an admin manages Conveyor updates`. Every accepted `POST` logs a ruling row with the acting
admin user.

- `POST /api/update/check`: runs `self-update check --json`. Accepts optional `channel` (`releases` or `main`) and
  `force` (boolean).
- `POST /api/update/apply`: runs `self-update apply`. Accepts optional `target` (40-character lowercase hex commit id),
  `mode` (`idle` or `now`), `reason` (0 to 240 printable characters), and `scope` (`machine` or `board-only`).
  `scope: "board-only"` requires `target` and updates only this device's Board, `conveyor-term`, and
  `$HOME/.local/bin/conveyor`. `self-update apply` has no `--reason` flag, so `reason` is recorded in the ruling row
  and server log.
- `POST /api/update/rollback`: runs `self-update rollback`. Accepts optional `target`, `mode`, and `reason`.
- `POST /api/update/pin`: runs `self-update pin`. Requires `target`, with optional `version` (1 to 128 printable
  characters), `mode`, and `reason`. Pinning the commit already running returns `200` synchronously. Switching to a
  different commit returns `202` before the worker runs.
- `POST /api/update/unpin`: runs `self-update unpin`. Takes an empty JSON object.
- `POST /api/update/cancel`: runs `self-update cancel`. Takes an empty JSON object.
- `POST /api/update/skip`: atomically writes `{"skipped": "vX.Y.Z"}` or `{"skipped": null}` to
  `update-dismissed.json` in the Board output folder. Refuses symlinks with `409`.
- `POST /api/update/policy`: runs `self-update policy`. Requires at least one of `mode` (`auto`, `notify`, or `off`),
  `channel` (`releases` or `main`), `when` (`idle` or `window`), `windowUtc` (`HH:MM-HH:MM`), `checkMinutes` (15 to
  1440), or `keepVersions` (2 to 10).

`apply`, `rollback`, and a switching `pin` flush HTTP `202` before the switch runs. On two machines, the Board runs
the update on the build host first and waits for the build host's drain window and update stages to finish. Only after
remote `servicecheck` passes does it install the commit on this device, refresh `$HOME/.local/bin/conveyor`, and run
`conveyor.sh board` to renew the Board and `conveyor-term`.

## Remote access (Tailscale)

An admin can turn on private Tailscale Serve HTTPS from **Account & Security › Remote access**. When Tailscale is not
installed yet, the Board can install and run it for its own user with no administrator password:

- On macOS, it runs `brew install --formula tailscale` (never the cask) and writes `com.conveyor.tailscale` in
  `~/Library/LaunchAgents/`. Without Homebrew, the tab shows the manual download links instead.
- On Linux, it downloads the stable static archive from `pkgs.tailscale.com`, checks its published SHA-256, extracts it
  under `tailscale/bin/` beside `dashboard-auth.json`, and writes `conveyor-tailscale.service` under
  `${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/`.
- The user service runs `tailscaled --tun=userspace-networking` with its own socket (`tailscale/tailscaled.sock`) and
  state folder (`tailscale/state/`, mode `0700`). Job progress stays in `tailscale-install.json` (mode `0600`) beside
  `dashboard-auth.json`, so reloads and restarts show the same step.
- While Conveyor's own `tailscaled` runs, the Board identifies the program behind each loopback connection (`lsof` on
  macOS, `/proc` on Linux) before it applies **No login on this device**. Connections from `tailscaled` or from an
  unknown program require a login.
- Funnel, Tailscale SSH, advertised routes and exit nodes are never turned on.
- **Remove Tailscale** and `dashboard.sh --uninstall` sign out, stop the user service, delete its state folder and
  remove the program only when Conveyor installed it. A Tailscale already on the computer is left alone.

## Standalone terminals

Browser terminals on `/terminal` default to `local` mode when `dashboard-term.json` is absent. In `local` mode,
signed-in Board admins use `/terminal` directly with their Board session on this machine or remotely. On this machine,
**No login on this device** also opens `/terminal` when no non-admin session is active. If `dashboard-term.json` is a symlink, non-regular file, unreadable, or invalid
JSON, terminals fail closed to `off`. Configure them from the command line or through the authenticated admin endpoint
`POST /api/terms/policy`. The Board never reads terminal enablement from the host file. See
[Standalone terminals](board.md#standalone-terminals) for page controls and the embedded Pulse dock.

### CLI and HTTP enrollment

The policy lives in `dashboard-term.json` beside the Board's login store with file mode `0600`. The server updates it
atomically under a file lock. When the file is absent, `/terminal` uses `local` mode for signed-in Board admins (or
**No login on this device** on loopback when no non-admin session is active).
Enroll or disable terminals with `dashboard_server.py terminals`:

```bash
dashboard_server.py terminals off
dashboard_server.py terminals local --owner <admin> [--origin <https-url>]
dashboard_server.py terminals admin-mfa --owner <admin> --origin <https-url>
```

- `off` writes explicit `mode: "off"`, disables `/terminal` and hides the **Terminal** link on the Board until you
  re-enable it from the command line or via `POST /api/terms/policy`.
- `local` allows signed-in Board admins (on this machine and remotely) and **No login on this device** on loopback
  (when no non-admin session is active), with no separate terminal password or forced authenticator prompt. Explicit `local` mode stays enabled when the owner changes their
  password or authenticator settings (a password change still ends old Board sessions). Non-admin members receive
  `403` with `admin access is required to use terminals` on `/api/terms` and `/api/terms/<id>/history`, and `/terminal`
  shows that notice. Same-origin and `Host` checks accept an IP literal, `localhost`, `*.local`, `*.ts.net`, `*.lan`,
  `*.home.arpa`, or `*.internal` on the Board server's port, or the active enrolled HTTPS `--origin` (even on another
  port, such as port 443). Unknown cross-origin `Origin` headers and other hostnames return `403`. An explicit
  `--origin` stays enforced if set.
- `admin-mfa` is opt-in and requires a signed-in session for the enrolled admin, a fresh authenticator code and an exact
  match on the enrolled HTTPS `--origin` (including port 443 behind a proxy). Repeated wrong terminal MFA codes trigger
  only an in-memory per-user cooldown capped at 60 seconds and do not trigger the 15-minute Board login lockout. Active
  grants are stored in `dashboard-term-grants.json` (`0600`) beside the Board's login store so trusted-device sessions
  keep their grant across Board restarts.

Admins can also update the policy over HTTPS with `POST /api/terms/policy` (`Content-Type: application/json`, from an
allowed origin and `Host` on the server's port or the active enrolled HTTPS `--origin`):

- `{"mode": "off"}`: disables terminals.
- `{"mode": "local", "owner"?: "<admin>", "origin"?: "<loopback-https-url>"}`: the request to save `local` mode must
  come from a direct loopback connection (peer IP and `Host` on the server's port, never proxy headers), and any
  `origin` must be an exact loopback HTTPS URL. Once saved, `local` mode allows both loopback connections and signed-in
  Board admins connecting remotely. It preserves `owner` pinning when `owner` is named. Without a named session,
  loopback access uses the existing local access rules and cannot downgrade an active `admin-mfa` policy.
- `{"mode": "admin-mfa", "origin": "<https-url>", "code": "<totp-or-recovery>", "owner"?: "<admin>"}`: requires a live
  named admin session (never `pp_device` alone), an exact valid HTTPS `origin`, an admin with MFA configured, and a
  fresh code checked under the auth store lock.

Every HTTP policy update writes `dashboard-term.json` atomically (`0600`, `O_NOFOLLOW`, file lock), clears the policy
cache, revokes active unlock grants and WebSocket tickets on disable or policy change, and writes an audit entry without
secrets.

### Session limits and timing

- Terminal access follows the Board auth session (no 15-minute idle or 8-hour absolute grant expiry).
- WebSocket ticket TTL: 15 seconds, single-use, bound to session or grant, terminal session, origin and peer IP.
- Active WebSocket auth recheck interval: every 5 seconds.
- Open terminals: no limit, on one device or on several. Conveyor does not disconnect a terminal or end a session to
  make room for another one.
- History capture sizes: 2,000 or 10,000 plain-text lines.
- Output flow control: 16 KiB binary frames, pause PTY reads at 256 KiB unacknowledged, resume at 64 KiB, detach after
  30 seconds stalled.

For live sessions, `GET /api/terms` reports `agentState` (`idle`, `working` or `waiting`) when activity is known.
When `agentSource` is `hook`, the response can include `agentUpdatedAt` in UTC and `agentDetail` (`permission`,
`question`, `auth` or `prompt`). For a shell without a current hook state, `agentSource` is `shell`. The shell
is idle at its own prompt and working while it runs a command. Exited sessions have no activity fields.

Use `GET /api/terms?state=1` to check activity. Each session includes its `id`, `dead` flag, activity fields, and any set `mode`, `model`, and `effort` values.
The Board shares the result for four seconds. To make the Board read the sessions again, add `fresh=1`.
After three seconds without output, it checks the visible pane for a prompt. On a build host, it checks only when it knows the socket path and can retry the connection.
Local and remote checks share a two-second limit. If a pane check times out, the hook state still shows.
If the build host takes too long to list sessions, the activity check omits them. You can still request the full list.
If the Board finds a prompt, it reports `waiting` with `agentSource` set to `pane`. The time in
`agentUpdatedAt` stays the same until the wait ends. For a wait on a build host, `waitingSince` gives the
start of the wait by the clock of the Board's machine, because the clock of the build host can differ. It is correct to
about a second. It is absent until the Board has read that clock, and when the connection was too slow in the last
check to compare the clocks. `waitingBy` is then there in its place: a time, by the clock of the Board's machine, by which
the wait had begun. If the last working hook and the last output are both
over 60 seconds old, a pane without a prompt counts as idle. The full list uses the last pane result.

### The conveyor-term service

Terminal sessions run inside a dedicated per-user foreground `tmux` service named `conveyor-term`
(`conveyor-term.service` on Linux, `com.conveyor.term` on macOS). Keeping terminals outside the Board service lets
sessions survive Board restarts.

- Manage the service with `.claude/scripts/dashboard_term_service.sh` (`install`, `uninstall`, `run`, `ensure`,
  `render-unit`, `render-config`, `write-config`, `probe`, `socket-path`, `tmux`). Creating a local terminal session
  starts `conveyor-term` detached on demand when the socket is not yet running. On Linux, it uses
  `conveyor-term.service` when installed, or a transient `systemd-run --user --scope` unit outside `dashboard.service`.
  On macOS, it starts `tmux start-server` directly. Use `install` for boot or login persistence (`conveyor-term.service`
  on Linux, `com.conveyor.term` on macOS). Running `install` or `write-config` reloads the config on an active server
  without closing sessions.
- The socket lives in a private `0700` directory owned by your user: `$XDG_RUNTIME_DIR/conveyor-term/tmux.sock` on
  Linux, or `~/Library/Caches/conveyor-term/tmux.sock` on macOS. On macOS, when that default path is 104 bytes or
  longer, Conveyor falls back to `/tmp/ct-<uid>/tmux.sock`.
- The service requires `tmux` 3.2 or newer (with `-D` and `-N` support) and `wsproto` and `h11` in the Board's
  virtualenv.
- The generated tmux config keeps the default prefix (`C-b`), shows the status bar (`status on`), and turns on
  `mouse on`, `focus-events on` and `set-clipboard on`. It probes the installed `tmux` before adding
  `window-size latest`, `extended-keys on`, `allow-passthrough on` and `terminal-features` entries for `RGB`,
  `usstyle` and (on `tmux` 3.4 or newer) `hyperlinks`. `set-clipboard on` lets plain programs inside panes use OSC 52
  writes (`external` drops them). The terminal page ignores OSC 52 read queries (`?`) and never reads the browser
  clipboard, though tmux answers `?` locally from its own top paste buffer. At the end, `source-file -q ~/.tmux.conf`
  loads your own overrides; keep `exit-empty off` and `exit-unattached off` there so sessions survive disconnects.

### Build-host SSH launcher

The build-host shell target (`shell-host`) connects with non-multiplexed SSH (`ssh -tt` with `ControlMaster=no`,
`ControlPath=none`, `EscapeChar=none` and `StrictHostKeyChecking=accept-new`). Forwarding follows the user's
`~/.ssh/config`. Polling errors and multiplexed socket resets leave active terminal sessions running. After an SSH or
remote listing failure, `GET /api/terms` keeps the last `hostError` (when the failure returned an error) and skips
polling the build host for 5 seconds, doubling on each repeated failure up to 60 seconds. Starting a build-host shell
from the Board bypasses this wait and clears it on success, so new remote sessions can take up to that wait to appear
on the terminal page. The remote build host must run its own `conveyor-term` service.

### xterm.js isolation

`@xterm/xterm` 6.0.0, `@xterm/addon-fit` 0.11.0, `@xterm/addon-web-links` 0.12.0, `@xterm/addon-unicode11` 0.9.0,
`@xterm/addon-webgl` 0.19.0, `@xterm/addon-search` 0.16.0, `@xterm/addon-image` 0.9.0, `@xterm/addon-progress` 0.2.0,
`@xterm/addon-program-status` 0.1.0 and `@xterm/addon-ligatures` 0.11.0-beta.334 are vendored under
`.claude/dashboard/vendor/xterm/` and loaded only on `/terminal`. When touch is the main way you point, the terminal
uses the built-in DOM renderer from the start. Otherwise it uses WebGL2 when available and falls back to the DOM
renderer on errors or context loss. Ligatures stay off by default; set `{"ligatures":true}` in
`localStorage` under `conveyor-terminal-prefs-1` to turn them on with locally installed fonts. `/terminal` does not set
a `<meta http-equiv="Content-Security-Policy">` tag, so it does not restrict WebAssembly decoders, inline images or
fonts. The server still sends `Content-Security-Policy: frame-ancestors 'self'` on `/terminal` routes so only the Board
can frame it. The rest of the Board keeps `script-src 'self'` and `img-src 'self'` with no `'wasm-unsafe-eval'`.

## Cores kept for you

The host file's `reserveCores` keeps cores out of all card work, so that your terminal and apps always have free
cores. It is 0 when the host file does not set it.

- A number keeps that many cores: the highest-numbered cores of the machine. `"reserveCores": 2` on a machine with
  16 cores keeps cores 14 and 15.
- A list of core numbers keeps those cores. `"reserveCores": [0, 1]` keeps cores 0 and 1.

No test slot is on a kept core, and the pool of test slots is never larger than the cores that are left. Card build,
fix and review sessions and card test runs start with `taskset` on the cores that are left. Conveyor always leaves one
core for card work: a setting that keeps every core leaves the lowest of them.

`conveyor.sh doctor` and the **Reserved cores** row on the Board's Rules tab show the kept cores and the number
of test slots that are left. To change the setting, edit the host file.

macOS cannot keep a process off a core, so the setting is not available there. Doctor and the Rules tab say so, with
the reason. On Linux, the setting needs `taskset` (util-linux).

## The Foreman's keepalive ceiling

Set `foreman.keepaliveMaxPct` in the host file to a whole number from 1 to 100. At that percent of either
the weekly or the 5-hour Claude subscription limit, the waiter pauses idle keepalive turns. The default is
90% if the setting is missing or invalid. Set it to 0 to turn off this check.

The waiter uses saved readings for the Foreman's Claude login until each limit resets. Without a reset time,
it uses a weekly reading for up to 30 minutes and ignores a 5-hour reading. It skips the check when it has
no reading or the session uses an API key or a proxy.

## Compact limits for Terminal sessions

In `~/.config/conveyor/host.json`, set the token limit for each CLI. The Foreman, the lanes and other sessions
that you start or resume from Terminal use the new value the next time they start.

| Host key | Default |
|---|---|
| `compact.claude` | 400,000 tokens |
| `compact.codex` | 240,000 tokens |
| `compact.antigravity` | The CLI's own limit |

Use a whole number from 100,000 to 1,000,000, or `"cli"` for the CLI's own limit. For example,
`"compact": {"claude": 350000, "codex": "cli"}` sets Claude Code to 350,000 and leaves the choice to Codex.
Remove a key to use its default. If the host file is absent, card sessions use the defaults without a warning.
A wrong value stops that CLI and names the key. A model with a smaller
context keeps its own limit. Conveyor leaves your CLI settings files alone.

## The Foreman's compact point

The host file's `foreman.compactAt` sets when Claude Code makes the Foreman's session short. It is a whole number from
1 to 100: the percent of the effective context limit at which Claude Code compacts the session. When the host file does not set
it, nothing changes: Claude Code compacts near the end of the context. A long Foreman session reads all its kept context
again on every turn, so a lower point costs less.

`/conveyor-belt:setup --foreman` writes the number as `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE` in the `env` of the Foreman's
settings and of `.claude/settings.local.json` in the main checkout, and `conveyor.sh foreman` starts the session with it.
When you take the key out of the host file, the next setup takes the variable out of both files. A value that is not a
whole number from 1 to 100 makes setup fail with a line that names `foreman.compactAt` and the value, and it changes
neither file. After a compact, the start text and the rules reach the session again.

## The Foreman's subagent model

The host file's `foreman.subagentModel` sets the model of the subagents that the Foreman starts. The Foreman's own
model does not change. A less costly model for the subagents makes the Foreman cost less.

- Not set, or `null`: setup reads `defaults.foremanSubagent` in `control-defaults.json`.
  If the project's Claude list lacks the default, setup tells you and uses the first model on the list.
  If setup cannot read the list, it keeps the default.
- `"inherit"`: the subagents use the Foreman's own model.
- A model name, such as `"claude-haiku-5-5"`: setup checks the name against the project's Claude models. A name has only letters,
  digits and the characters `.`, `_`, `:` and `-`.

If the list lacks a name you set, setup uses `"inherit"`. The Foreman warns you if it reads the list at startup and
the name is still missing. If setup cannot read the list, it keeps the name you gave.

`/conveyor-belt:setup --foreman` writes the model as `CLAUDE_CODE_SUBAGENT_MODEL` in the `env` of the Foreman's
settings and of `.claude/settings.local.json` in the main checkout, and `conveyor.sh foreman` starts the session with
it. With `"inherit"`, the next setup takes the variable out of both files. A value of another kind, an empty text, or a
text with a different character makes setup fail with a line that names `foreman.subagentModel` and the value, and it
changes neither file. Run setup again after you change the setting.

## The Foreman's MCP servers

`conveyor.sh foreman` starts the Foreman's session with no MCP server from your own Claude Code settings. The tools of
those servers go into each request of the session, so a session without them costs less. The host file's
`foreman.mcpConfig` changes this:

- Not set, or `null`: the session starts with `--strict-mcp-config`, and no MCP server loads.
- `"inherit"`: the session loads the MCP servers of your Claude Code settings.
- The path of an MCP config file, such as `"~/.config/conveyor/foreman-mcp.json"`: the session loads only the servers
  of that file. A path that starts with `~` starts in your home folder. Another relative path, such as `"mcp.json"`,
  starts in the main checkout of the project.

When `claude --help` does not list `--strict-mcp-config`, the session starts without that flag, and Claude Code loads
your own servers. When you give `conveyor.sh foreman` your own `--mcp-config` or `--strict-mcp-config`, the session
uses yours, and the setting adds no flag.

A value of another kind, an empty text, or a path of a file that is not there or that cannot be read
makes `/conveyor-belt:setup --foreman` and `conveyor.sh foreman` fail. The error line names `foreman.mcpConfig` and
the value. Setup then changes no file, and `conveyor.sh foreman` starts no session.

## The control record

Each project has a control record in its state folder. It holds what the loop builds and in what order, the rules,
the models of each seat (a seat is the builder, the reviewer or the judge), the judge and the
accounts. `conveyor.sh control` or the Board's Rules tab sets it. Every value is a setting:

- the number of cards at once (`conveyor.sh control cap`, or Cards at once on the Rules tab),
- the lanes: the kinds of card that each card at once can start, and in which order (`conveyor.sh control lanes`, or
  Lanes on the Rules tab; [Lanes](#lanes)),
- the usage at which no new card starts (`guard`, `guard5h`, `codexGuard`, and `codexGuard5h`; Codex guards default to off),
- project account policy (`accountOrder`, `account`, and `reviewAccount`): `accountOrder` sets an ordered pool per CLI (`claude` and `codex`), where `null` stands for the host's default login. Newly added Claude and Codex accounts register in `host.json` (`accounts` and `codexAccounts`) as standby (`Off`) and never spend on a project until an admin turns them `On` in Rules and saves. While `accountOrder.claude` is set, `account` stays synced to its first entry, and `reviewAccount` must be `null` (follow Claude order), `"default"` (when the pool includes `null`), or an included named account. When a session hits a confirmed usage limit or login refusal mid-step, Conveyor continues on the next eligible account in a fresh session on the same worktree without resuming across accounts, keeps step spend and `attemptAccounts` rollover history (never emails), and spends `$0.00` on paid API fallback for quota limits. Paid API fallback runs only when every eligible account fails sign-in. For the default Codex login, set `codexAuthHome` in `host.json` to a mode-`0700` credential-only folder,
- the builder, reviewer and judge, each a CLI, a model and an effort, and the ones an issue has of its own ([Settings
  for one card](#settings-for-one-card)),
- the rules: P0 to P3, follow-ups, push, visible changes, split large issues and the dependency guard,
- **Fix P3 review findings** (`rules.p3fix`) under **Models & AI** → **Reviews**. It starts off,
  including in older projects with no saved value, even when `P3` is on for queue picks.
  With `p3fix=off`, Conveyor normally lists accepted P3 findings as `MINOR:` without a fix or follow-up.
  A review with only these findings gets a GO if the reviewer confirms every Done-when item.
  A missing confirmation gives accepted P3 findings a fix round even with the rule off.
  Run `conveyor.sh control rules p3fix=on` to handle P3 findings like P2 findings.
- whether to skip the judge for a whole review with a P0 or P1 finding. With **Skip P0/P1** on the Rules tab's
  Judge row (the default), Conveyor keeps all findings for the fix or for follow-ups after the last review.
  This includes P3 findings even with `p3fix=off`.
  Select **Judge P0/P1** or run `conveyor.sh control judge skip-p01 off` to have the judge check these reviews too.
  `conveyor.sh control judge skip-p01 on` restores the default. P2, P3 and untagged findings alone do not skip the judge,
- the levels at which the judge can decline a finding as a rare case. Select P2, P3 or both under **May decline as a
  rare case** on the Rules tab or use `conveyor.sh control judge rare <level>...`. The command rejects P0 and P1.
  A rare case is a finding whose proof needs an input, timing or setup that the project runs only rarely.
  `conveyor.sh control judge rare none` clears the levels. By default, the judge declines no finding as a rare case,
- the light judge (`conveyor.sh control judge light [<cli>] <model> [effort]`). **Skip P0/P1** applies to both judges.
  For reviews that need a judge, the light judge takes the place of the main judge (the project's judge, a picked judge
  or a judge set with `control card`) if there is no P0 finding and the change touches no file of the pack's `pipelineFiles`.
  The model can be any model of any installed CLI (name its CLI if it is not in the
  catalog and does not start with `claude-`, `gpt-`, `opencode:` or `gemini-`).
  `conveyor.sh control judge light default` takes it off. By default there is no light judge,
- where new issues start: yours (`start`) and a collaborator's (`startCollaborator`; [Who opened an
  issue](#who-opened-an-issue)),
- Land as: `main` or `pr` (`conveyor.sh control land-as main|pr`, or Land as on the Rules tab; [Land
  as](#land-as)),
- Merge PR: `button`, `release` or `idle` (`conveyor.sh control pr-merge button|release|idle`, or Merge PR on the
  Rules tab; [Merge PR](#merge-pr)),
- the test run before a push (`conveyor.sh control push-check on|off`), when you set it over the pack's `push.check`,
- `fixSession`: where a review fix or a test fix runs. With `resume`, the default, the fix resumes the card's build
  session within the time limit for its CLI. With `fresh`, each such fix starts a new session with the same prompt, as
  it does when no session can be resumed. The fixes of the checks that run before a card lands (docs, lint, project
  checks and the others) resume the build session with either value. With `fresh`, the one
  fix round of a review's `harm` P2 findings does not run, as when the session goes cold: Conveyor files those
  findings ([Cards](cards.md)).
  `conveyor.sh control fix-session resume|fresh` sets it, as does Fix session on the Rules tab. Each fix line in the
  card records shows the value it ran with as `fixSession`: `resume`, `fresh`, or `lost` when no session was there to
  resume (with `fixResumeMiss` naming why). `conveyor.sh perf --range <range> --json` compares the values ([Commands](commands.md)),
- `buildPrompt`: the card rules each builder gets, `full` (all rules) or `lean` (short rules).
  A record without it reads as `full`. `conveyor.sh control build-prompt full|lean`
  sets it, as does Build prompt on the Rules tab ([The lean build start](cards.md#the-lean-build-start)),
- `rules.flakyheld`: whether Conveyor holds a flaky-test issue it files for files that failed
  before a push or in its hook and then passed alone. It is off at first, so the loop can pick that issue. A flaky-test issue that Conveyor
  files for a case that failed in runs from many sources is not held by this rule, but while new issues start held
  (`conveyor.sh control start held`), it starts held as any new issue does. `conveyor.sh control flakyheld on|off` sets
  it, as does `conveyor.sh control rules flakyheld=on|off`,
- `rules.docsweeps`: whether the loop files docs sweep cards. It is off at first, and a control record with no
  `rules.docsweeps` reads as off. When it is on, the loop files docs sweep cards of at most `rules.batchsize` entries each for each area of the docs list that
  has entries and no open docs sweep card, at most one sweep for each area in 24 hours. When it is off, only
  `conveyor.sh heals docs <area>` (or "File docs sweep card" on the Board) files them.
  `conveyor.sh control rules docsweeps=on|off` sets it
  ([Harm or self-heals](cards.md#harm-or-self-heals)),
- `rules.nightly`: whether the loop runs the nightly whole-suite test, the pack's `test.main` on main. It is opt-in:
  it is off at first, and a control record with no `rules.nightly` reads as off. When it is off, `serve` runs no
  whole test on main, even when the pack sets `test.main` or `test.mainAt`. The suite still runs in the release check
  (`release-prep`) and in `conveyor.sh full-test` (**Run full test suite** on the Board), and `conveyor.sh main-test`
  still runs it when you call it. When it is on, the loop runs it on the pack's schedule: once a day after
  `test.mainAt`, or at most once an hour without it. `conveyor.sh control rules nightly=on|off` sets it, as does
  **Nightly whole-suite test** on the Rules tab. While the pack sets `test.main` and the rule is off,
  `conveyor.sh doctor` prints the note "test.main is set, but the nightly run is off (rules.nightly): the whole test
  on main runs only when you start it", and the Tests page shows it as a chip. The first loop start in a project
  whose control record has no `rules.nightly` also puts one line in **Needs you**, with the command that turns the rule
  on. The record then keeps `nightlyAsked: true`, so the line shows one time. None of these notices starts a run,
- `rules.harmbatch`: whether the loop files harm batch cards. It is off at first, and a control record with no
  `rules.harmbatch` reads as off. When it is on, the loop files one harm batch card for each area of the self-heals
  list that has parked `harm` or `cleanup` entries and no open harm batch card. A parked entry went on the list in
  place of a follow-up. The card holds up to `rules.batchsize` ([Batch card size](#batch-card-size), 10 at first) of those entries and goes
  to the queue, so you do not have to release it. The loop files it when the loop has a free slot. When it is off,
  only `conveyor.sh heals batch <area>` (or "Batch fix" on the Board) files one.
  `conveyor.sh control rules harmbatch=on|off` sets it
  ([Harm or self-heals](cards.md#harm-or-self-heals)),
- `rules.healbatch`: the rule Auto-file self-heals batches. It is off at first, and a control record with no
  `rules.healbatch` reads as off. When it is on, the loop files one Self-heals batch card for each area of the
  self-heals list that has ready entries that are not harm batch entries and no open card holding one of those entries
  for that area (a card filed by hand with harm batch entries alone does not block it). The card
  holds up to `rules.batchsize` ([Batch card size](#batch-card-size), 10 at first) of those entries and goes to the queue. The loop files it when the loop has a free slot. When it is
  off, only `conveyor.sh heals batch <area>` (or "Batch fix" on the Board) files one.
  `conveyor.sh control rules healbatch=on|off`, or **Auto-file self-heals batches** on the Board's Rules tab, sets it,
  and a preset holds it,
- `rules.p2followups` sets how Conveyor files findings even at `reviewsmax` when a review has no P0 or P1.
  A finding with no level counts as P1. The setting starts at `queue`, and a control record with no `rules.p2followups` reads as
  `queue`. With `queue`, each follow-up goes to the queue. With `hold`, Conveyor files each follow-up held, so it
  waits for your release. With `batch`, Conveyor files no follow-up: each finding goes on the self-heals list as a
  `harm` entry for a harm batch card. The entry gets the area of the file that the finding names (when `labels.areaPaths` is set and the finding names a
  file), else the parent issue's area. A finding with the mark `[cleanup]` goes on the list
  as a `cleanup` entry, and a harm batch card takes it too. When `rules.harmbatch` is off, parked entries wait for a
  manual batch: Conveyor warns when you set `p2followups=batch` with `harmbatch=off`, when you turn `harmbatch=off`
  while `p2followups=batch`, and when a review parks findings under that pair. A review that has a P0 or P1 finding files its
  follow-ups as `queue` does, whatever the rule.
  `conveyor.sh control rules p2followups=queue|hold|batch` sets it
  ([Harm or self-heals](cards.md#harm-or-self-heals)).

Every card on the belt counts against the cards at once, in any step. A card that waits counts too: for example, a
card that waits to land after a card that changes the same files. Only a card that lands or pushes, or has landed or
pushed, does not count.

### Lanes

When the cards at once are more than one, each card at once is a lane. The lanes are Card 1, Card 2 and so on. A lane
can name the kinds of card that it can start. A lane that names no kind is open, and it starts every kind. With no
lanes set, every lane is open.

The kinds are GitHub issues (`issue`), review follow-ups (`followup`: follow-up cards with no GitHub issue; a follow-up
that is a GitHub issue is a GitHub issue), test fixes (`test`: Tests page cards and
flaky-test issues), main-red fixes (`red`), release fixes (`release`: a card with a `Release fix: <version>` line), hand
branches (`hand`: land-branch cards) and self-heals batches (`heal`). A card of two kinds counts as the last kind of
this list that it is.

The kinds of a lane have an order, and the first kind starts first. A free lane starts the first card in the queue of
its first kind. When the queue has no card of that kind, the lane starts a card of its second kind, and so on. Cards of
one kind start in the order of the queue. An open lane starts the next card in the queue. When a card can start on two
free lanes, it starts on a lane that names its kind before an open lane.

While the queue has no card of its kinds, a lane with kinds stays free for them. Thus a test fix starts at once when it
comes. With `conveyor.sh control lanes lend on` (Lends itself to any card, on the Rules tab), such a lane starts the
next card of any kind. Then a test fix can wait until that card ends. `conveyor.sh control lanes lend off` sets the
default again.

While lanes do not lend themselves, no lane starts a queued card of a kind that no lane takes. Such a card starts on
no lane only when a card on the belt waits for it, or when it fixes a red main and all the cards at once are on the
belt. Each such kind shows in Needs you on the Board, with the number of its cards in the queue and a link to Lanes on
the Rules tab. Give a lane that kind, or let lanes lend themselves, and the item goes.

While lanes do not lend themselves, a queued card waits when each lane that takes its kind has a card on the belt. It
waits even when other lanes are free. Normally it starts only when one of those lanes is free again, and then the lane's
kinds go in their order, so a card of an earlier kind can start first. The loop can still start it on no lane when a
card on the belt waits for it and no other card starts (see below), when `conveyor.sh control now` asks for it, or
when it fixes a red main and all the cards at once are on the belt. The snapshot names each such
kind in `queue.laneBusy`: the kind, the number of its queued cards, those cards, and the lanes that take it (Card 1 is
1). `conveyor.sh foreman status` and the Foreman's live summary show each such kind on one line, as `<repo> waits for a lane: <count> <kind> card(s);
Card <n>, ... take <kind> and are busy; lending is off`. When the control record changed after the snapshot was made,
or when the status falls back to a saved snapshot, the line says `<repo> waited for a lane when the snapshot was made: <count> <kind> card(s); Card <n>, ... took <kind> and were busy; lending was off` (ending with `; the control record changed after it` when the control record changed).

A card keeps its lane until it ends. A change of the lanes applies to the next card that a lane starts. A card that
lands keeps its lane too, although it does not count against the cards at once: when its landing fails, it works again
on that lane. A queued card that a card on the belt waits for starts on a free lane of its kind. When no free lane runs
its kind and no other card starts, it starts on no lane, so that the wait can end. When you lower the cards
at once, the last lanes go, and their kinds go with them. When you raise it, the new lanes are open. A lane that
`conveyor.sh control lanes` saves past the cards at once stays in the record, and comes back with its kinds when you
raise the cards at once. A change on Lanes on the Rules tab, and its Undo, keep that lane too. When the lanes change
after a change on the Rules tab, for example with `conveyor.sh control lanes`, its Undo changes no lanes and says why,
and **Last change here** shows no Undo for it. This is also true when the Board does not show the new lanes yet,
because the host refuses the Undo. A lower cards at once that cut lanes gets the same check on the lanes its Undo puts
back. The Undo of a change to the cards at once changes nothing when the cards at once it puts back would cut a lane
that has kinds. The control record
keeps at most 100 lanes, as many as the highest cap, so each card at once has its lane. With one card at once, the one
lane is open. On the Rules tab, the lanes fill a row and go on to a new row when they do not fit. On a screen 720 px
wide or less, the lanes stack, one lane to a row.

`conveyor.sh control lanes '<lanes>'` sets the lanes: a JSON array with Card 1 first. Each lane is an array of kinds in
their order, and `[]` is an open lane. For example, `conveyor.sh control lanes '[[], ["test", "red"]]'` keeps Card 2 for
test fixes and main-red fixes, test fixes first. `conveyor.sh control lanes '<lanes>' from '<was>'` sets them only
while the record holds the lanes `<was>` (`[]` when it lists none), and else changes nothing.
`conveyor.sh control lanes edit '<lanes>'` changes only some lanes:
Card 1 first, each item a lane's kinds, or `null` to keep that lane. Each lane past the list stays as saved too. For
example, `conveyor.sh control lanes edit '[["issue"], null]'` gives Card 1 GitHub issues and keeps every other lane. A change on Lanes on the
Rules tab, and its Undo, is sent this way, so it does not remove a lane that it does not show, or one that was given kinds
after the Board last read the project. A starting shape is different: it sets each lane shown, and keeps only the lanes
past those. It is sent with `from` the lanes the Board read, so if the lanes changed after the Board last read the
project, the shape changes nothing and the Rules tab shows why. `from '<was>'` after the lanes of an edit works as it does for `control lanes`: the Undo on the Rules tab
is sent with it. The Rules tab shows the queue as it goes through the lanes, and each
card on the belt shows its lane ("Card 2") in the color of its kind.

Setup writes the control record of a new project. In it, new issues start held, and each issue that is open at setup
is held. Thus Conveyor builds no issue until you release it. Without this, the first loop would queue and build the
whole backlog of the project. Release an issue with `conveyor.sh control release <issue>` or on the Board. To let new
issues go into the Queue by themselves, run `conveyor.sh control start queue`, or set where new issues start on the
Rules tab. A second setup keeps the record as it is.

Each other value of a new project starts on Conveyor's default values (`conveyor/README.md`, Control). A record keeps each value it sets.
With the default push rule, Conveyor lands each card and pushes when you press "Push landed" on the Board, or on its
own once you turn push on in the Rules tab.
Only the keys it leaves out take those defaults. `default` sets a value back: for example `conveyor.sh control cap off`
or `conveyor.sh control model default`. For a seat, the default is the first model of the catalog in that seat's CLI
order ([Models](#models)).

Every project can use every installed CLI and model. A model set with its CLI runs as set. A model set without a CLI
runs on the CLI whose catalog lists it, else by prefix (`claude-` for Claude, `gpt-` for Codex, `opencode:` for
OpenCode, `gemini-` for Antigravity). Any other name is refused and asks you to name its CLI. If a builder or reviewer
in the control record already has such a name with no CLI, it runs on the default seat. The loop and
`conveyor.sh doctor` print a warning that names the seat and model and asks you to name its CLI. The loop prints it
once, then only when it changes. A seat whose CLI is not installed does not start, and `conveyor.sh doctor` names it.

Models can run on a second route: an API proxy, or the provider's own API with your own key. `claudeProxy` in the
host file, or the pack's `models.claudeProxy`, sets the route for Claude. `codexProxy` in the host file sets the
route for Codex. In the host file, the route's `kind` is one of three. The pack's `models.claudeProxy` is always a
proxy.

- `subscription`: the CLI's own login only. The host file sets nothing else.
- `proxy` (also when `kind` is not set): a proxy at `baseUrl`. `keyEnv` names the variable that holds its key, and
  the proxy gets the key as a Bearer token.
- `api`: the provider's own API at `baseUrl`, for example `https://api.anthropic.com` for Claude or
  `https://api.openai.com/v1` for Codex. `keyEnv` names the key's variable: `ANTHROPIC_API_KEY` or `OPENAI_API_KEY`.
  Claude gets the key as its API key (`x-api-key`), never as a Bearer token.

Conveyor gives Codex's route to each Codex session as Codex's own provider settings, so Codex's `config.toml` does
not change. With no `codexProxy`, Codex uses its own login. A key that Codex keeps
itself, from `codex login --with-api-key`, is Codex's own login: the `subscription` route.

For builds, fixes, reviews and judge calls, Conveyor sets `CODEX_HOME` to
`$XDG_DATA_HOME/conveyor/codex` (normally `~/.local/share/conveyor/codex`). Codex stores its sessions there.
Only `auth.json` links to your Codex home (`$CODEX_HOME` if you set it, otherwise `~/.codex`).
If the login is missing or Codex refuses it, run `codex login` in your terminal.
Cards still read the project's `AGENTS.md`. They do not load your personal instructions, plugins, skills or hooks.
When a fix resumes a thread in your old home, it keeps that home's settings. Your terminal sessions and lanes
keep their own home.

The host file never holds a key, only the name of its variable. Each session reads the key when it starts, from the
first of these that has it:

1. The `env` of Claude Code's settings file, `~/.claude/settings.json`, under the name that `keyEnv` gives.
2. The key file that the route's `keyFile` names. The file holds the key as its first line. It must be yours, and
   only you may read or write it (mode 600). Conveyor does not read a key file with a looser mode.
3. The environment that Conveyor runs in. The machine's service starts with a bare environment, so its cards do not
   get a key from there. Keep the key in one of the first two places.

The `roles` of each route set the route of each role, `builder` (build, fix and rebase) and `reviewer` (review):

- `proxy` or `api`, or a role that `roles` does not name: the role's sessions always run on the second route.
- `fallback`: the role's sessions run on the CLI's own login first. If the login is missing, expired or refused
  before work starts, Conveyor runs the step again at once on the second route. This includes a Codex judge, model
  call, test action or check that fails because Codex cannot refresh its access token. Conveyor also retries a Codex build,
  fix or review if Codex loses its sign-in during the work. The card counts the tokens from both tries.
  If the Claude route has no key, the session gets a stand-in key, so it does not try the
  failed login again. A step that fails on both routes is blocked, and its reason names both causes.
- `subscription`: the role's sessions never run on the second route.

`conveyor.sh doctor` shows each role's route. For a second route, it says where the service reads the key, or that
the service finds no key. For each part of a route that setup or the pack sets, it makes one call as the service makes
it, and shows the result: the CLI's own login, the proxy through the CLI, or the API with the key. A proxy that
works with no key is shown as a proxy that needs no key. When the API has no key, or a proxy refuses a call with no
key, doctor shows a `missing:` line that says where to put the key. Setup and doctor show a `conveyor: checking` line
before each of these calls, because a call can take some time.

The card's record and its timeline on the Board say which route each step used. The Board's Health shows each Claude
route, the subscription login and the second route, with its state: works, expired, not set, fails, or not checked.

The usage guard watches Claude and Codex subscription accounts for the builder, fix, test-fix and reviewer seats.
It checks each account's latest reading in the saved history, even if another account has many newer readings.
It skips an account that only the judge uses.

In the control record, `guard` sets the Claude weekly percentage and `guard5h` sets the Claude five-hour percentage.
`codexGuard` sets the Codex weekly percentage and `codexGuard5h` sets the Codex five-hour percentage.
The five-hour Claude guard and both Codex guards are off by default (`null`). Use `conveyor.sh control guard-5h 80`
or `conveyor.sh control codex-guard 80` and `conveyor.sh control codex-guard-5h 80` to pause new picks when an account
reaches that threshold. Cards in progress continue.
Each guard works with the other guards off. A missing five-hour reading cannot pause picks.

`conveyor.sh health` shows the CLI (`cli`), account, window, reading, threshold (`at`) and reset time (`resetsAt`)
under `guard`. If both windows hold picks, `seven_day` comes first. Check `fiveHourAt`, `fiveHourReading` and
`fiveHourResetsAt` for the Claude five-hour limit, highest reading and its reset time. Check `codexAt` and
`codexFiveHourAt` for the Codex guard thresholds, and `accounts` for each tracked Claude and Codex account status
(`in use`, `at guard`, `limit until HH:MM`, `sign in needed`, or `standby`).
`fiveHourAvailable` is true when an account reports five-hour usage, even at 0%.
Conveyor saves the readings and reset times in `limit.jsonl`. Codex accounts are saved under `codex:` (default) or
`codex:<name>` with opaque `sig` identifiers in the usage cache.

In the snapshot, `health.guard.state` shows `no-subscription` if none of those seats uses a subscription.
It shows `never-read` if Conveyor has no reading for the accounts it checks. If Claude asks Conveyor to wait
after an HTTP 429 response and the guard does not hold picks, the state is `backoff`.
Otherwise, `fresh` means the reading is within `tunables.limitOld` in the project pack.
If Claude stops answering, an older reading at or above the guard still pauses picks until that window resets
(`stale-held`). At reset, picks can resume while Conveyor waits for a new reading (`reset-pending`).
Without a valid reset time, an old reading cannot pause picks. Conveyor leaves old readings out of card results.

A role on the second route is billed per token and has no usage limit. Conveyor does not read the usage limit of its
account, and it does not wait for one before a pick. A `fallback` role's account is read, because each of its sessions
starts on the CLI's own login. When no role runs on the subscription, the Usage limit row in Health says `API route: no
usage limit (billed per token)`. Each such project has its own row. When Conveyor runs on the Board's machine, the
row of the Board's own project also gives that project's cost today on that machine, from the session logs.
[Setup](setup.md#setup) finds the routes this machine can use and writes `claudeProxy` and `codexProxy` for you.

### Who opened an issue

Conveyor puts each open issue in one of three groups, by who opened it:

- `you`: the repository's owner, or a GitHub login or GitLab username in the pack's `owners` list (empty by default).
  The issues that the Foreman and Conveyor file are yours too, because they use your account.
- `collaborator`: a person you invited to the repository, or a member of its organization.
- `outside`: anyone else, and each issue when Conveyor cannot tell who opened it. A person who had a pull request
  merged but has no access is `outside` too. The snapshot marks that person with `pastContributor`.

Each group has its own start rule:

- Your new issues start where `start` says: `conveyor.sh control start queue` or `conveyor.sh control start held`.
  With `held`, the pick holds each new issue that has no release, also one filed outside the Foreman's session. The
  Board shows it in Held with **New, not released**.
- A collaborator's new issues start where `startCollaborator` says: `conveyor.sh control start collaborator queue` or
  `conveyor.sh control start collaborator held`. It is `held` by default. Any other word changes nothing. `start`
  does not hold a collaborator's issue. When you set `startCollaborator` to `held`, a collaborator's issues that are
  open then keep their place.
- An outside issue always starts held, whatever the two rules say. The Board shows it in Held with "Opened by someone
  outside the project: release it to build it".

The reason: on a public repository, anyone with a GitHub account can open an issue, and a card builds from the text
of its issue with tools that change files. Thus text from outside the project gets to a build only after you read it
and release the issue. A collaborator's new issue gets to a build with no release only when `startCollaborator` is
`queue` at the time Conveyor first sees it. Release an issue with `conveyor.sh control release <issue>` or on the Board, and Conveyor builds it as it
builds other issues. A held issue that you release stays released when a rule changes.

#### Held again after an edit

When you release an issue that is not yours, the control record keeps `released[<issue>]` as `{at, sum}`: the time
of your release and the sha256 of the issue's text at that time. Conveyor keeps that text in
`conveyor/state/released-bodies/<issue>.md`, and the issue's title at that time in
`conveyor/state/released-bodies/<issue>.title`. It removes the files when the issue is closed, you have held it again,
no card of the issue is open, and Conveyor did not split the issue.
For your own issues,
`released[<issue>]` is only the time.

Before each pick, Conveyor compares the text of each such issue with the kept sum. If GitHub names you as the last
editor of the new text, Conveyor keeps that text and its sum and leaves the issue in the queue. It checks the login
against the repository owner and the pack's `owners` list, ignoring case. When the Foreman changes the text with
`gh issue edit`, Conveyor checks the edit and saves the approved text as soon as the command succeeds.

If someone else changed the text or GitHub cannot confirm who edited it, Conveyor holds the issue again, with the
reason "Changed by @<login> after your yes: read it again to build it". If the editor is unknown, Conveyor shows
the author's login or `ghost` if the author is unknown too. `released[<issue>]` then
also has `changed: <login>`. Read the new text, then release the issue again: the new release keeps the sum of the
new text. Conveyor does not hold your own issue again after you edit it. A card that is on the belt already is not
stopped, but its builder gets the text that you released, not the changed text. The builder also gets the title that
you released, not a changed title. A changed title does not hold the issue again. If Conveyor kept no title when you
released the issue, the card cannot read the issue: release it again. If you hold the issue after Conveyor takes it
and before its card reads it, the card stops, and its reason tells you to release the issue again. When Conveyor splits
an issue, Conveyor holds that umbrella while keeping its saved release entry, and `conveyor.sh control hold` leaves it
out while the split holds it so its parts can still read it. Conveyor keeps the saved text file of a split issue even
after the issue closes. If you hold a split issue after it is no longer held (for example after it closes), Conveyor
drops its saved release entry and its parts can no longer read it. `conveyor.sh control release` cannot restore that
entry for a split whose slices are GitHub issues (Conveyor refuses the release, even after the issue is closed) or for
any closed umbrella (because `control release` saves a checksum only for open issues). The card also gets each
`Visible change approved:` line that you, or the Board, added after the release, and each such line counts as your
yes. A line that someone else added does not count. No line counts when GitHub does not give the whole edit history
of the issue. A version deleted from the history has no text, and Conveyor still counts lines around it as below. At
your release, Conveyor reads the edit
history and keeps the place of its newest version, which must have the text that Conveyor keeps. It counts lines
only from that place, also when that version or an earlier one is deleted from the history. It does not use a clock, so a clock
on your host that is slow or fast does not change the result. When Conveyor cannot read the whole edit history, or
the text changed before Conveyor read it, Conveyor keeps the text you released, but no
place. The issue reader tries again when it updates the queue, also after you add your yes. The place is the newest version with the
kept text, and no place when a version after it was deleted. Until Conveyor has a place, no line counts. If the
place stays unknown, release the issue again. When the edit history has more than 100 versions, Conveyor keeps no place and does not read it again, and no
line counts. When the edit history grows past 100 versions after Conveyor keeps the place, no line counts.
If the reader cannot get the history to check an approval, it keeps the saved queue and reports why.
No line counts when the version at the kept place has a different text. Conveyor counts the copies of each line, not where they are. Each copy that you add counts, and
each copy that you remove stops one of yours from counting, even if someone else wrote that copy. If someone else
removes a copy of your line, also a copy that was in the text you released, your copies still count while the text has that many copies. When a version after the kept place is deleted
from the edit history, Conveyor reads it and the next version with text as one save. If only you or the Board saved
them, the copies you added or removed count as usual. If only someone else saved them, your earlier copies still count.
If you and someone else both saved them, or GitHub does not name who saved one, no copy from before or in that save
counts. Split large issues also reads the text that you released, so it does not file parts from the
changed text. If you hold the issue after its card was picked, Split large issues does not split that card.
`foreman status` shows the held
issue as "changed by @<login> after your yes".

The snapshot gives `by: {login, role, pastContributor}` for each open issue, each queued and held issue, and each card
of an open issue. `role` is the group. A follow-up or a split part of an issue that is not yours has a line in its
body with the login of the person who opened that issue. The snapshot shows that login as `from`.

### The benefit hold

An issue that says its gain was not measured waits for your yes. Conveyor holds an open issue when a line of
its text starts with `Benefit:` or `Guards:` and a space, and says `Not measured` or `No live case`. The words can be
in any case. A line in a code fence does not count. Conveyor reads only that line: a risk that the issue names does
not release it. The Board shows the issue as skipped by the rule `no live benefit` ([Build](cards.md#build)).

The owner is the repository's owner, the GitHub account that Conveyor uses (the account gh is signed in as) or a login
in the pack's `owners` list. An approval line starts with `Benefit approved:` and a space, then your reason, and has at
most 500 characters. For example: `Benefit approved: 2026-12-02, approve and build`. An approval line in a code fence
does not count, so you can show the form in a fence and the issue stays held. Conveyor does not read code fences in
text that has a line that starts an HTML block or comment (such as `<!--`, `<details>`, or a tag alone on its
line), a code fence in a quote (a `>` line that opens a fence), or a carriage return (CR) not in a CRLF line end. So an approval line in such a comment or text
does not count, and a claim in such an issue holds it, also in a code fence. The loop's log names the line. Use the
label for a yes there. One of these releases the issue:

- Your release of the issue: releasing it on the Board or running `conveyor.sh control release --benefit <issue>` writes an
  entry in `released` of the control record, which lifts the rule (an earlier release counts too). A release by the
  engine itself does not write an entry and does not lift the rule. A later hold removes the entry, so the rule holds
  the issue again.
- A comment by the owner with an approval line. Conveyor reads the newest 100 comments. A comment that someone edited
  does not count, because each account that can write to the repository can edit any comment. To approve again, add
  a new comment.
- The label `benefit-approved`, when the owner added it last. When another person adds or removes the label after
  that, the issue is held again. Conveyor reads the newest 100 label changes.
- An approval line that the owner adds to the issue text. Conveyor reads the edit history of the text. The line counts
  only when no version that another person saved has a line that starts with `Benefit` (in any case, also after marks
  such as `>` or `**`), other than a `Benefit:` line. The edit that adds the approval line can add only approval lines
  and empty lines (also in a code fence), and must keep each other line as it was, in or out of a code fence. So an edit that changes a code
  fence to show an example line outside it does not release the issue. When the owner corrects a typo in another person's approval line, the issue stays held. To change
  other text, do it in a different edit. A later edit by the owner keeps the approval while the line stays in the
  text. When the owner takes the line out, the approval ends: a correction of another person's line does not bring
  it back. When another person edits the text after the owner, the issue is held again. The text
  does not release the issue when its edit history has more than 100 versions or a deleted version.

A `Visible change approved:` line does not release the issue.

Set **Approve visible changes** (`rules.visible`) on the Board. With it off, the reviewer still reports an unmet
approval condition as a finding. If the reviewer says a change to product files differs from the section or
its conditions, Conveyor asks the builder to fix the difference once, then reviews the result.
A difference in wording alone does not stop the card.
When the card lands, Conveyor posts any difference the last review reports on the issue.
If the reviewer has no section or condition to check and omits
`USER-VISIBLE`, Conveyor keeps the verdict and records `unknown`. With approval on, or with a section or
condition to check, the reviewer gets one more try to give the required line before Conveyor blocks the card.

### Rules presets

A Rules preset is a named set of rule values. You apply it to a project in one step, and Undo puts back each rule that
the last apply changed unless a check refuses the restored values. A preset holds only the rules that it sets. A rule that is not in the preset stays as the project has it.

One list of presets serves every project on the machine. Factory default is the only built-in preset. It comes with
Conveyor, and a release updates it. You cannot edit a built-in preset: **Duplicate to edit** makes your copy. Your presets are in `presets.json` in the
folder of the host file (`$XDG_CONFIG_HOME/conveyor/`, else `$HOME/.config/conveyor/`). When that file is missing or
cannot be read, the list has the built-in presets only, with a line that says so. A rule in the file that this version
of Conveyor does not know is listed as skipped.

The presets `solo`, `full-belt`, `careful`, `low-spend`, `overnight`, `pull-request-flow` and `hotfix` are no longer
built-in presets. A project that applied one of them keeps its id and the values it applied. `conveyor.sh preset list`
shows that id with the note "no longer a built-in preset", and so does the Presets panel. You cannot apply it again.
**Put back the preset** (`conveyor.sh preset putback`) and **Undo** (`conveyor.sh preset undo`) still work. Your
presets stay as they are, also a preset that you copied from one of them. A new preset of yours never gets one of
these ids. No built-in preset sets a model.

Factory default (version 5) holds the rules that Conveyor recommends for a new project. It sets Cards at once (`cap`) to `6`.
It sets 6 lanes: lanes 1, 4 and 5 take `release`, `followup`, `issue`, `heal`, `test`; lanes 2 and 3 take `release`,
`followup`, `issue`, `test`, `heal`; lane 6 takes `red`, `hand`. Lanes do not lend themselves. The weekly pause is
off. Test files at once is 8, in parallel, on this machine (`suiteMachine` `local`). New issues start held, and a
collaborator's new issues start in the queue. Test before a push is off. Push, the judge and the dependency guard are on.
The judge skips a review with a P0 or P1 finding (`judgeSkipP01`): all its findings go to the fix. The preset clears both judge lists: the levels the
judge can decline as rare (`judgeRare`) and the kinds it always accepts (`judgeAlways`). Land
as is `pr` and Merge PR is `idle`. Fix session is `resume`. The rules: P0 to P3 and follow-ups on, visible changes
off, Split large issues on, Pick settings off, lint on, Test step on, Stop a card's tests at the first failure off, Only the Test step runs
tests off, Skip the Test step off, Push after a combined test run on (after 5 landings, `pushbatchtests` set to `linked`). Of the rules of
Cards with no GitHub issue, only the foreman's issues are on. Self-heals expiry is 90 days, Batch card size 10,
follow-up depth 3, `blockrun` 3, the dollar limits 20 a card, 50 an issue and none a day. `flakyheld`, `docsweeps`,
`harmbatch` and `healbatch` are off, Never build is empty, and
reviews are 2 to 3. Factory default sets no seat, model, CLI or account. A rule that a control record does not hold
keeps the value Conveyor gives it. Factory default changes a project only in three cases: you apply it, you confirm its values in the Board's Setup with
**Factory defaults** picked on Step 0 (clicking **Keep this value** on a row saves that rule's preset value at once,
and clicking **Next** or **Finish** saves the remaining rules of that step), or `/conveyor-belt:setup` writes the
project's first control record. A project that applied an earlier version keeps its values and shows "version 5 is ready".

A preset can set Cards at once, the weekly pause, Test files at once, the release suite mode, the test rules, Test
before a push, the combined test run, the builder, reviewer, judge and Tests seats, the judge's settings, the
priorities and follow-ups, where new issues start, the dependency guard, Split large issues, Pick settings, the dollar
limits, Self-heals expiry, push, Land as, Merge PR, lint, visible changes and the five rules of Cards with no GitHub
issue. It can also set the lanes (`lanes`) and whether they lend themselves (`laneLend`), the Card account and the
Review account (`account`, `reviewAccount`), the fix and test fix seats (`fix`, `testFix`), Fix session
(`fixSession`), where a collaborator's new
issues start (`startCollaborator`), Release suite runs on (`suiteMachine`), and the rules `blockrun`, `dayusd`,
`batchsize` (Batch card size), `docsweeps`, `harmbatch`, `healbatch`, `flakyheld`, `followupdepth`, `never` (Never build),
`reviewsmax`, `reviewsmin` and `minorstop`. A preset saved from a project holds each of these at the project's value.
A preset never holds the per-card settings
(`cards`), `filing`, `testsFrom`, the held, released, forced or pinned issues, or the host file's settings.
It never holds the time a devbox last ran its setup (`setupAt`).

An apply writes the preset's values to the control record in one write, with the checks of `conveyor.sh control`. An
apply, put back or undo that would leave `reviewsmin` over `reviewsmax` is refused, as `control rules` refuses it. The
record then keeps the preset's name, its version and the values it applied. A seat whose CLI the machine has not
installed stays as it is. An account that the host file does not list stays as it is. A devbox for Release suite runs
on stays as it is on a machine with no `devbox` command. A named devbox that `devbox list` does not show stays as it is
too. Apply sets a devbox under this project's own tag, as `conveyor.sh control suite-machine devbox` does. On the Board,
only an admin changes Release suite runs on (`suiteMachine`), the usage guard (`guard`), Card account (`account`) or
Review account (`reviewAccount`). A member's apply or Put back keeps them, and a member's Undo of an apply that changed
any of them is refused. The preview marks each of these `kept`. Apply writes Cards at once before the lanes, in the
same write. When an apply, Put back or Undo changes Cards at once or the lanes, and the project would then have more
lanes than Cards at once, Conveyor refuses it and changes nothing. For apply, this holds when the preset's lanes are
the same as the project's, and when you skip one of the two. The default of Cards at once applies when the project has Cards at once Off. When the preset's lanes drop a lane that has
kinds, the preview lists that lane as removed. When a preset sends a collaborator's new issues to Held, the
collaborators' issues that are open now stay where they are, as with `conveyor.sh control start collaborator held`. A rule
that the checks refuse with the project's other rules, for example Test step Off with 1 card while Only the Test step
runs tests is On, stays as it is too, and the preview says why. The others apply. Cards
on the belt keep the step that they are in: the new rules hold from each card's next step. A preset is a copy, not a
link: an edit, a delete or a release changes no project. A project whose preset has a newer version shows "version N
is ready", and a project that changed a rule since shows how many. Put back sets those rules to the values of the
version that was applied. A new version changes a project only when you apply it. After a delete, no new preset gets
the id of the deleted one.

On the Board, the **Presets** panel is the first panel of the Rules tab ([Rules presets](board.md#rules-presets)). Its
line **Preset in use** shows the preset in force. Its list shows every preset and the projects that use it. The preset
that you pick shows each rule that would change, with a box to skip it and Also apply to for the other projects. The
preset editor saves your presets, and its **Copy the file** button copies the preset's file as it is now. The same
commands work in a shell:

- `conveyor.sh preset list`, `preset show <id>` and `preset diff <id>`,
- `conveyor.sh preset apply <id> [--version <n>] [--skip <rule>]...` and `preset undo [--at <time>]`: with
  `--version`, the apply is refused when the preset has a newer version than the one that you previewed. With `--at`,
  the undo is refused when the last apply is not the one made at that time. A rule that you skip, or that the apply
  keeps, does not count as a rule changed since,
- `conveyor.sh preset putback [<rule>...]`: the rules named, or every rule, back to the values of the preset in
  force,
- `conveyor.sh preset save <name> [--id <id> [--version <n>]] [--what <text>] [--from <id>] [--set <set>]`: with no
  `--set`, the project's rules now; with `--id`, a new version of your preset. With `--version`, the save is refused
  when the preset is no longer at the version that you edited. The preset editor sends it, so a save from another
  Board tab or a shell since you opened the editor is not lost to a stale draft. A devbox suite machine in `--set` can
  give its `size` alone: the save adds the tag and idle stop that `control suite-machine devbox` gives. An `actions`
  suite machine in `--set` can omit `machines`: the save fills in the default from `defaults.suiteActions.machines` in
  `control-defaults.json`. `presets.json` keeps the 20 newest versions of each
  of your presets, and a save after the 20th removes the oldest,
- `conveyor.sh preset export [<id>]`: one file, `{"conveyorPreset": 1, "id", "name", "what", "from", "version",
  "set"}`, with no issue number in it. It can name accounts, by name only, and the machine that runs the release
  suite, so check them before you share the file. With no id, it holds the project's rules now,
- `conveyor.sh preset import <file> [--save]`: checks each value and lists each rule it skips; it applies nothing,
- `conveyor.sh preset delete <id>`.

## Land as

Land as sets where the push sends the cards that landed. Either way, each card lands on your local default branch, in
order, and each next card builds on the last.

- `main`: the push sends main to the default branch of the remote (`remote` and `defaultBranch` in the pack). Each
  issue closes when the push reaches the remote (see [Build](cards.md#build)).
- `pr`: the push sends main to the branch `conveyor/landing` and keeps one pull request open from it into the
  default branch. The first push opens the pull request, and so does the first push after you merge it. Each later
  push updates it. Conveyor never pushes the default branch, except that a release pushes its commits and tag. The
  issues close when you merge the pull request.
  Before each push, Conveyor fetches the default branch of the remote. If that fetch fails, nothing is pushed, and
  the push says why. Otherwise a new pull request could list cards that a pull request you merged already holds.

At each push, Conveyor writes the pull request's body again. It lists every card in it, in the order they landed: the
issue reference, the title, the card id, its
Done-when check (how many items are met, and each `D<n>` line of the reply, met or not met), its fix rounds and the tests it ran (each file, with the cases it ran of a file it ran in part).
In the title and the `D<n>` lines, an issue after a closing word shows without its `#`: `Fixes #7` shows as
`Fixes issue 7`. The merge then closes only the issues of the `Closes #N` lines.
When the code repository is public on GitHub, GitLab or Azure Repos, Conveyor replaces each report line that
the privacy check flags with `(left out: the privacy check flags this line)` in the pull request body.
It replaces a flagged title with `(no title)`. The card records keep the whole line, and the push does not stop.

If your pack has a `tracker` block, `tracker.forge` controls how Conveyor lands cards.

- With `tracker.forge` set to `auto` or `same`, Land as `pr` opens, updates, reads, and merges the pull or merge
  request on the GitHub, GitLab or Azure Repos remote.
- With `tracker.forge` set to `none`, Land as `main` pushes directly with no forge calls, and Land as `pr` fails
  because no forge is configured.

When GitHub or GitLab hosts the code and issues in the same repository, the commit and the pull request say
`Closes #N`. For issues elsewhere, Conveyor writes `Issue #N` or a Linear key such as `Closes ENG-42`. This keeps
the merge from closing an unrelated issue with the same number. Conveyor closes the issue through the tracker
after a direct push or after you or Conveyor merge the request.

The pack's `push.landAs` sets the rule for the project. `conveyor.sh control land-as main|pr`, or Land as on the Board's
Rules tab, sets it in the control record, and the record wins over the pack. `conveyor.sh control land-as default`
clears it, so the pack's value holds again. The rule Push on landing still
decides when a push happens. The loop reads Push on landing and Land as again just before each push it starts. If
you turn Push on landing off first, no loop push starts after that, also when you change Land as next. A push
that already started (the Board shows "Getting the push ready" or a later push status) keeps the rules it read and
can still send commits.

## Merge PR

Merge PR sets who merges the pull request of Land as `pr`. You can merge the pushed commit while the next push
runs its tests. If the branch moves after Conveyor reads the head commit, the merge fails. Check the new head
before you try again.

- `button` (the default): only you merge it. Use **Merge** in Push and tests on the Board's Overview tab, or `conveyor.sh pr merge`.
  When a merge updates the engine, the loop tries to restart an older Board at its next check for updates.
  If the Board cannot restart, Conveyor reports the error and keeps the new engine.
- `release`: the release merges it. `release-prep` runs the whole suite on `conveyor/landing` while its pull request
  is open, and on the default branch on GitHub when none is open. `release` checks
  that head first: the checkout must be on the local default branch, at the head of `conveyor/landing`, while the pull
  request is open, and at the
  head of the default branch on GitHub when none is open. When all checks pass and the pull request is open, it merges
  the pull request, then makes the release on top of the merge. With no open pull request, it merges nothing and makes
  the release on the default branch. A release
  that a check stops merges nothing.
- `idle`: Conveyor merges it when no card is on the belt and no issue or card with no GitHub issue can be picked. While
  a failed release waits on its fix cards, unrelated queued work does not hold the merge. Before its suite,
  `release-prep` holds the merge while a ready card with no GitHub issue waits to start, even though the release limit
  is on, or when the queue or those cards cannot be read. When Test before a push or Push
  after a combined test run is on, Conveyor first runs the test files the cards changed, those that failed on the last merge attempt, and (for cards without an issue that left their tests to the push) the test files linked to their changes (every test file with `pushbatchtests` `all`), each one alone, on the head of
  `conveyor/landing`. With Push after a combined test run on, the batch checks also apply.
  Conveyor merges only when they all pass. A file that fails goes to a main-fix card, as in the run
  before a push. This run needs a pack that can run one test file at a time: `test.fileCommand`, or a `test.list` form
  that can give the test command one file. When both rules are off, Conveyor merges with no test run first. When
  the pack cannot run one test file, Conveyor merges with no test run first while Push after a combined test run is
  off, and does not merge while it is on ([Which tests a card runs](#which-tests-a-card-runs)).

With every rule, **Merge** shows in Push and tests on the Overview tab while a pull request is open. Conveyor merges with a merge
commit. Then your local default branch moves to the remote's default branch, Conveyor closes the issues of the cards
in the pull request, and the next push opens a new pull request.

Land as `pr` needs merge commits allowed on the repository: GitHub refuses the merge on a repository that allows only
squash or rebase merges. `conveyor.sh doctor` shows a `missing:` line when merge commits are off and tells you to turn
on Allow merge commits in the repository's Settings on GitHub. You can also run `gh repo edit --enable-merge-commit`.

When GitHub refuses a merge (a failed check, a conflict), the pull request stays open. The Board shows GitHub's reason
beside **Merge**, and the Foreman gets the same reason. With Merge PR set to `idle`, Conveyor tries the same commit
again after `tunables.pushRetry` seconds. Repeated refusals on the same commit keep the first alert time so the
Foreman does not wake again for the same refusal.

The pack's `push.prMerge` sets the rule for the project. `conveyor.sh control pr-merge button|release|idle`, or Merge
PR on the Board's Rules tab, sets it in the control record, and the record wins over the pack. `conveyor.sh control
pr-merge default` clears it, so the pack's value holds again.

## Remote CI checks

Set `push.ci` in `.conveyor/project.json` to an array of non-empty check names to gate automatic idle merges and
releases on named GitHub check runs and commit statuses. Leave `push.ci` unset to run local checks only. Do not list
`conveyor/release-suite` in `push.ci`: Conveyor posts that status itself after the release suite, so gating on it
would block every release.

Check-run names match exactly, and commit-status contexts match without regard to case. Conveyor groups check runs by
producer and name, keeps the latest attempt for each producer, and requires every distinct producer and any matching
commit status to report `success`. `pending`, `queued`, `in_progress`, `skipped`, `neutral`, `cancelled`, `timed_out`,
`action_required`, missing checks, malformed replies, and API errors never count as green.

On private repositories, fine-grained personal access tokens cannot read GitHub check runs (including on GHES 3.19).
Use a classic token or OAuth token with `repo` scope, or a GitHub App with `Checks: Read`. When check runs return HTTP
403 or 404, Conveyor reports `unavailable` and does not fall back to commit statuses alone.

Protect your GitHub check definitions by adding `.github/workflows/` to `lint.policy` in `.conveyor/project.json`.
Card edits to `push.ci` itself require owner approval under Lint check unless the issue names both
`.conveyor/project.json` and `push.ci`.

On any machine, run `conveyor.sh control push-ci off` to ignore `push.ci` and run locally without editing
`.conveyor/project.json`. Run `control push-ci default` to follow `.conveyor/project.json` again, or `control push-ci
on` when `push.ci` or `control.pushChecks` is set. Presets never change `pushCi`, and card sessions and the Foreman
cannot run `control push-ci`.

You can also store GitHub checks choices in the control record (admin only; presets never change them):

- `cardChecksWorkflow`: workflow path under `.github/workflows/` for per-card checks (`null` by default).
- `cardChecksPaths`: list of paths or globs for per-card checks (empty by default, which means every card).
- `cardChecksWait`: how many cards wait on checks at once, from 1 to 20 (default `3`).
- `cardChecksRepair`: whether automatic repair of failed checks is on (default `true`).
- `deployChecksWorkflow`: workflow path under `.github/workflows/` for pre-release deployment tests (`null` by default).
  A release waits for it to pass ([The deployment test](releases.md#the-deployment-test)).
- `pushChecks`: list of check names to wait for after a push (empty by default). When non-empty, Conveyor uses this list
  in place of `push.ci`. When empty, `push.ci` works as before.

Set them in **GitHub checks** on the Board's Rules tab ([The Board](board.md)), or with
`conveyor.sh control card-checks`, `conveyor.sh control deploy-checks`, and
`conveyor.sh control push-checks`. Use `conveyor.sh github-checks` to list workflows and checks, render or update
workflow files without manual YAML edits, and run resumable setup.

When a chosen check of the last push is red and `cardChecksRepair` is on, Conveyor files one released card with no
GitHub issue. It is not a `mainred` card: the belt keeps running and no other card waits for it. The card names the
check, the failed job and step, the run link, the landed cards of that push, and the end of the job log (6,000
characters at most, marked as data and not as instructions). When the job or log cannot be read, the card states why.
The running loop (`conveyor.sh serve`) reads the checks once a minute, so the Board and the Foreman can be closed. If
you turn repair off or a newer push goes out while Conveyor reads the log, it files no card for the old push.

Conveyor files at most one fix card for each check and push. A later red push for the same check files nothing while
its fix card is open or not yet in that push. After two landed fix cards in a row for the same check still fail,
Conveyor files no third card and puts the check under **Needs you** with the run link. When a later push fails the
same check, the link changes to the run of that push. A green result sets the count to 0. A missing or unreadable
check files nothing, and Conveyor never starts a failed workflow run for a push again by itself.

When `cardChecksWorkflow` is set, Conveyor runs that workflow for each card after Review and Test, before the card
lands. A card whose change has no file in `cardChecksPaths` lands with no run. The step of the card's records is
`github`. Conveyor pushes the change to the branch `conveyor/ci/<card>`, and in a public repository the privacy check
first reads the change and each commit of `main` that is not on GitHub yet. It then starts the workflow on that branch,
with the card's id as `conveyor_run`, and reads the run every 20 seconds. The workflow file is the one in the card's
change. The remote must push to the repository that it fetches from: with another push URL, the card is blocked and
nothing is pushed.

While a card waits on GitHub, it takes no place under **Cards at once** and holds none of its files, so other cards
build and land. `cardChecksWait` sets how many cards run on GitHub at once. The other cards wait for their turn.

- The run passes: the card lands. When `main` moved and the change still fits, no second run starts. When a session
  changes the code, the new change runs on GitHub again.
- The run fails: one session gets the failed job, its failed step and the end of the log (6,000 characters at most) and
  fixes the change. The new change runs on GitHub again. These sessions count with those for failed tests. With
  `cardChecksRepair` off, the card is blocked with the link of the run.
- The run is cancelled or does not start, or GitHub gives no answer 6 times in a row: Conveyor starts the run again
  once. If that fails too, the card is blocked with the reason and the link.
- The run goes past `testTimeout` in `.conveyor/project.json`: Conveyor cancels it and blocks the card. A run that
  ended after that time does not count.
- The loop stops or starts again during the wait, also after `conveyor.sh control stop`: the issue's next card takes up
  the change and goes on with the same run. If that run failed, `cardChecksRepair` decides if the card fixes the change or is
  blocked, as above. The run keeps its place under `cardChecksWait`, and its branch, until it ends on GitHub, also when
  it goes past `testTimeout` while the loop is stopped.

To land a card without its check, run `conveyor.sh github-checks skip <card>`, or press **Land without it** on the card
in **On the Belt** as an admin. The card's records name who did it.

Conveyor deletes the branch when the card lands, is blocked or is shut. A card that stopped with the loop keeps its
branch for the card that takes its work up. Each hour, Conveyor deletes the `conveyor/ci/` branches that no open card
uses. It touches no other branch.

Manual `conveyor.sh pr merge` (and the Board's **Merge** button) is never blocked by `push.ci`.

Example workflow for a project using `push.ci: ["Gate"]`:

```yaml
on:
  pull_request:
  push:
    branches: [main]
jobs:
  build:
    runs-on: ubuntu-latest
    steps: [uses: actions/checkout@v4, run: npm test]
  deploy:
    runs-on: ubuntu-latest
    concurrency: { group: preview, cancel-in-progress: false }
    steps: [uses: actions/checkout@v4, run: ./scripts/preview.sh]
  Gate:
    if: always()
    needs: [build, deploy]
    runs-on: ubuntu-latest
    steps:
      - run: test "${{ needs.build.result }}" = success && test "${{ needs.deploy.result }}" = success
```

## Models

Each seat (Builder, Reviewer, Judge, Release notes, Tests) is a CLI and a model. The CLI is one of `claude`, `codex`, `opencode` and
`antigravity` (the `agy` command) that is installed on the machine that runs the loop. Each seat can run
on `antigravity`. The model is one that the CLI lists, or any name you type. On the Rules
tab, Other… in the model list gives a field for the name, and the model in force then says "(not listed)". A model the
CLI cannot run fails in the card, and the card shows the error.

`conveyor.sh control model|reviewer|judge <cli> <model> [effort]`, or the Rules tab, sets a seat. `default` clears it.
`conveyor.sh control tests <cli> <model> [effort]` sets the Tests seat. `conveyor.sh control audits <scanner|default> --model <cli>:<model>:<effort> [--fallback <cli>:<model>:<effort>]... [--skeptic <cli>:<model>:<effort>|off]` saves a default primary, up to two fallback models and an optional Skeptic cross-check model for one Code Audit scanner (or `default` for all scanners). Pass `--skeptic <cli>:<model>:<effort>|off` alone to update or clear the Skeptic on a saved entry, or pass `conveyor.sh control audits <scanner|default> --reset` to clear the entry. When a Code Audit runs, Conveyor resolves explicit `--model`, `--fallback` and `--skeptic` flags first, then `control.audits.<scanner>`, then `control.audits.default`, and finally the Tests seat. `conveyor.sh control fix|test-fix <cli> <model> [effort]`
sets the fix and test fix seats (`default`: the card's builder). The effort is one that the CLI takes; an OpenCode
builder, fix or test-fix seat's effort is checked by one OpenCode run before it is saved ([OpenCode builder](../conveyor/README.md#opencode-builder)). The judge can run on the reviewer's CLI, and the Rules tab then says it is of
the same family. Left at default, the judge runs on another CLI than the reviewer's.

### Release notes for a card

On the Rules tab, open **Models & AI** and find **Release notes** under **Card seats**.
Each project keeps two settings in `control.json`.

- `rules.relnotes` starts at `true`. Conveyor writes notes when a card lands, also for each part of a split issue. It skips review follow-ups.
  Use `conveyor.sh control rules relnotes=off` to stop these calls or `conveyor.sh control rules relnotes=on` to start them again.
- `relnotes` sets the seat. Use `conveyor.sh control relnotes <cli> <model> [effort]` to choose the model.
  Use `conveyor.sh control relnotes default` to clear the seat (`null`). Conveyor then looks for a light model on the builder's CLI first.
  `conveyor.sh doctor` warns if this seat cannot start. The warning does not change build readiness.
  If Conveyor finds no light model, the card's release notes step tells you how to set one.

### Settings for one card

An issue can have its own builder, reviewer and judge, before it is picked or while its card is on the belt. Each one
is a model and an effort. A seat you do not set uses the project's.

- `conveyor.sh control card <issue> builder|reviewer|judge [<cli>] <model> [effort]` sets one seat. Every project can
  use every installed CLI and model. The record saves `cli` alongside `model` (older records without `cli` are resolved
  from the catalog or by prefix: `claude-`, `gpt-`, `opencode:`, `gemini-`). A model that no catalog has and that
  has no known prefix is refused until you name its CLI. The effort is one that the model's CLI takes. With no effort,
  an OpenCode builder runs with no variant. Any other seat uses the project's effort, or `medium` (no effort on
  Antigravity) when the model's CLI does not take that effort.
- `conveyor.sh control card <issue> <seat> clear` clears one seat. `conveyor.sh control card <issue> clear` clears
  all three.
- `conveyor.sh control card <issue> pick` asks the project's judge one time to choose the three seats for the issue.
  The judge gets the issue's text, its size and areas, the catalog models and their prices. It answers with a model,
  an effort (none for a model whose CLI takes none) and one line of reason for each seat. This changes nothing. To use the choice, set the seats.

The control record keeps these settings by issue number, so a retry of the card keeps them. The card's build, fix
and fitting sessions use its builder. Its review uses its reviewer, and its judge calls use its judge, except that when the project sets a light judge
(`control judge light`), the light judge replaces it on reviews with no P0 finding and no change to `pipelineFiles`. A step that
already runs keeps its settings. The next step uses the new ones. On the Board, each card has Settings and Pick for
me ([The Board](board.md#settings-for-one-card)).

The host asks each CLI for its models:

- Codex: the models that your Codex account can use, from Codex's models cache (`models_cache.json` in `~/.codex`, or
  in `CODEX_HOME` when you set it). Codex gets the list again when it runs, so a new model shows up with no edit.
  When there is no cache, the host asks `codex debug models`.
- OpenCode: `opencode models`, one `<provider>/<model>` a line.
- Antigravity: `agy models`, one model a line.
- Claude Code answers an `initialize` request for the Conveyor account. This sends no prompt.
  For an alias such as `opus`, the menu lists the full model ID that Claude Code returns.

Each seat lists only the models its CLI reports. Each model appears once, in the order the CLI first
reports it. Choose `Other…` to type a name. If a CLI drops a model, the seat keeps that model. You can
still start the seat.

`conveyor.sh clis` reads the lists again and prints them. The Board does not offer a CLI that is not installed. A seat
set to a CLI that the host no longer has is marked on the Board, and the loop starts no card on it. Dispatch checks
all seven effective seats (`builder`, `reviewer`, `fix`, `testFix`, `judge`, `judgeLight`, and `tests`), and a card's
own dispatch checks its per-card overrides, including local validation of API proxy and subscription-fallback routes
(with no paid probes). `conveyor.sh doctor` checks per-card overrides too.

Conveyor checks the lists every ten minutes. If a CLI fails, `conveyor.sh clis` and `conveyor.sh doctor`
say which CLI failed and why. Conveyor keeps that CLI's last list and the time it read it. If the CLI has
never answered, it offers no models. Conveyor tries again at the next check.

Conveyor ignores the legacy `allowed` key under `models` in older packs.

On the first run, Conveyor reads the default models from `control-defaults.json` in the engine's `lib` folder.
When you clear a seat, Conveyor picks the first model of the catalog in that seat's CLI order, with the judge
skipping the reviewer's CLI:

- for the builder: `claude`, `opencode` (as `opencode:<provider>/<model>`), `codex` and `antigravity`,
- for the reviewer and the judge: `codex`, `claude`, `opencode` and `antigravity`.

An issue's own seats ([Settings for one card](#settings-for-one-card)) can use any installed CLI and model too.
If `agy models` lists `gemini-4-neon-high`, you can set the seat to `gemini-4-neon` with effort `high`.

A model that a seat is set to, or that the catalog offers, can have no price. The Rules tab shows such a
model under Model prices with the chip "No price": a seat's model in its seat's tile, another in the fold of the
models not in use. A model that the card sessions of the last 30 days used, and that no price prices, shows under
"Also ran in the last 30 days" with "No price".

Needs you counts a model with no price only after it ran: in any step of a card in the last 30 days, archived cards
too, or in the Foreman or a lane. For the lanes and the Foreman's Claude and Codex sessions, it counts the last 7 days,
and a new model can take about 10 minutes to show. The Board does not have to be open for this. One line counts the models of all projects, with a link to Model prices. A model that is only
offered or set gives no line.
Add the price on the Rules tab (Model prices), or with `conveyor.sh prices add`. At its next check, the loop takes the
model off the count. Conveyor does not file an issue in your repository for a missing price. When the belt runs a Claude or Codex
model that has no built-in price, Conveyor also adds one note for it to the Plugin problems pane on the Overview tab. From
that pane, you can file the note in the plugin's repository. After you file or dismiss the note, Conveyor does not add
it again, from this project or from another project in its Foreman group. An OpenCode model does not need a price: the Board shows the cost
that OpenCode reports. Needs you does not count `codex-auto-review`, the name that Codex gives to its own approval checks.
Codex does not say which model does these checks, so their cost is not known. Metrics shows their tokens with **no price**,
and the cost totals do not include them.

To use OpenCode for a seat:

1. Install OpenCode 2.x on the machine that runs the loop (`npm install -g @opencode/cli`). Conveyor refuses OpenCode
   1.x, and `conveyor.sh doctor` names this install command. Sign in to each provider with
   `opencode auth login`, or set the provider's key in `~/.config/opencode/opencode.json`. `opencode models` lists the
   models it can reach.
2. Set the seat: `conveyor.sh control reviewer opencode openrouter/<model> high`, or
   `conveyor.sh control judge opencode openrouter/<model>`, or pick OpenCode and then the model on the Rules tab.
   With more than 50 models, the Rules tab shows a find field in place of the model menu: type a part of the name
   and click the model, or press × to clear the filter ([Rules](board.md#rules)).

For each seat, the builder, fix and test-fix seats too, OpenCode gets the effort as the model's variant
(`<provider>/<model>#<effort>`); a seat with no effort runs with no variant. A model that has no such variant fails
with "Variant unavailable", and the card is blocked as a session that did not start. OpenCode reviews are read-only: it can
read and search, but it cannot edit files or run commands. On OpenCode 2.x, each OpenCode run starts with
`--standalone`, so it does not use the shared `opencode service`, which does not have the read-only settings. Plugins
that you installed for OpenCode load on 2.x. For the OpenCode and Codex builders, see OpenCode builder
and Codex builder in [conveyor/README.md](../conveyor/README.md).

To use Antigravity for a seat:

1. Install the Antigravity CLI (`agy`) on the machine that runs the loop, and sign in ([Setup](setup.md)).
2. Set the seat: `conveyor.sh control model antigravity <model> [effort]` for the builder,
   `conveyor.sh control reviewer antigravity <model> [effort]`, `conveyor.sh control judge antigravity <model> [effort]`
   or `conveyor.sh control tests antigravity <model> [effort]`. `agy models` lists the models. The effort must be one
   that `agy models` lists for the model. If it lists no efforts for the model, the effort can be any that `agy` takes.

With no effort, `agy` uses its default for the model. An Antigravity reviewer, judge or Tests seat is read-only: it
can read, list and search the files of the folder it runs in ([Commands](commands.md)). For a review or judge call,
Conveyor also puts the staged change and any review files in a separate folder beside the worktree (`<worktree>.rv`)
and gives `agy` read access to it (`--add-dir`). The seat can also run one search command at a time in those folders, in
the `agy` sandbox: `rg`, `grep`, `find`, `ls`, `cb-ast run`, or (in the worktree alone) `git diff` (with `--cached` or
two revisions), `show`, `log` or `grep`. When a prompt is too long to send inline, Conveyor writes it to
`<worktree>.in/prompt.md` and gives `agy` read access to `<worktree>.in` (`--add-dir`). The guard lets `read_file` and
`view_file` read that one file when neither `<worktree>.in` nor `prompt.md` is a symbolic link, and Conveyor removes
`<worktree>.in` when `agy` ends. Conveyor refuses a command with a chain, a pipe, a redirect, a substitution, a flag
that writes or a path outside the worktree and `<worktree>.rv`, and every other tool call. A path that is a symbolic
link to a file outside the worktree and `<worktree>.rv` is refused.

For an Antigravity, Claude or OpenCode review, Conveyor also checks `AGENTS.md` in the worktree first. If `AGENTS.md`
is a symbolic link to a file outside the worktree, cannot be read, or changes while Conveyor reads it, Conveyor stops
the review before it starts.

## Schedules & Automations

Conveyor stores scheduled automations per project under the project's state folder (`automations/<id>/definition.json`, `state.json`, and `runs/`). Manage them from the **Rules** tab (**Schedules** view, `?tab=rules&view=automations`) or with `conveyor.sh automation` ([Commands](commands.md#scheduled-automations)).

Each schedule accepts these fields:

- `id`: lowercase identifier using letters, digits, `-`, or `_` (1 to 64 characters).
- `name`: display name for the schedule.
- `cadence`: `daily` or `weekly`.
- `day`: weekday (`mon` to `sun` or `1` to `7`) when `cadence` is `weekly`. Omit it for `daily`.
- `time`: run time in 24-hour `HH:MM` format.
- `timezone`: IANA timezone name. Defaults to `UTC`.
- `cli`: `claude`, `codex`, `opencode`, or `antigravity`.
- `model` and `effort`: optional overrides for the selected CLI.
- `gateCmd`: shell command run in a detached worktree of `HEAD` before any model call. Exit `0` runs the read-only investigation and passes stdout as evidence. Exit `1` skips the run at `$0`. Any other exit code marks the run as `gate-failed` at `$0`.
- `gateTimeoutSec`: positive integer timeout in seconds for the gate command.
- `budgetUsd`: optional daily dollar limit for the automation. Set a number of `0` or greater.
- `action`: `plan` (saves a findings report and offers **Open findings in Plan**) or `held-issue` (files one held issue when findings exist).
- `prompt`: instructions sent to the investigation run when the gate exits `0`.
- `enabled`: boolean controlling scheduled runs.

Admins manage schedules through `/api/automations`, `/api/automations/<id>/run`, `/api/automations/<id>/toggle`, and `DELETE /api/automations/<id>`. Any signed-in viewer can read definitions and run history. `GET /api/automations/<id>/runs` includes each run's status badge, cost, gate outcome, and bounded Markdown report contents when the report exists inside the automation's `runs/` folder. Symlinks and paths outside `runs/` are refused, and missing or unreadable reports return an explicit `findingsError`.

## Privacy

Conveyor's state stays on your machine. The card records, the declined list, the decisions and the Board's users are
local files. Only the Board's signed-in users can see the Board.

Before the engine or the Board writes to GitHub, the privacy check (`conveyor/privacy/check.sh`) reads the text. It
looks for email addresses, home paths, access tokens and keys, and every word of your terms
file, when you have one. An address at `example.com`, `example.org` or `example.net` (or a subdomain of one), an address containing `noreply`
(in any case), a git SSH address such as `git@github.com`, and a home path of the user `dev` are not hits.
Conveyor skips picture names such as `icon@2x.png` and still checks the same line for email addresses.
A login inside a web address after `<scheme>://` (with no `/`, `?`, `#`, space, quote or separator between the scheme
and `@`) is not an email hit either. A login that holds `@` or `%40` is still a hit. An email in the path,
query or fragment of a web address, a `mailto:` address, and `user:pass@host:path` with no scheme are still hits. The
token pattern still checks the login of a web address.
`support@github.com`, the sign-off address that GitHub's bots write in a commit
(`Signed-off-by: dependabot[bot] <support@github.com>`), is not a hit either. Any other address at `github.com` that
does not contain `noreply` is still a hit. The repository's visibility on GitHub decides what a hit does: `public`, or `private` for a private or
internal repository. The pack's `privacy.mode` is not read. Conveyor keeps the visibility in the state folder's `privacy-visibility.json` and reads GitHub again at most once
an hour. When GitHub does not answer, the kept visibility stays in use. In a public repository, or when Conveyor has
no visibility kept and GitHub does not answer, a hit posts nothing, and the state folder's `privacy` folder keeps the
text. In a private repository, Conveyor does not run the check, and it posts the text with no warning. Filing a note
from the Board's Plugin problems pane is an exception: the Board always runs the privacy check first, even in a
private repository, and files nothing on a hit. A write gets the check of a public repository when
Conveyor cannot show that it goes to the project's own repository on the pack's configured GitHub host
(`tracker.host` in `.conveyor/project.json`, or `github.com` when unset): `--repo`, `-R`, `GH_REPO` or an `api` path
`repos/<owner>/<name>` names another repository, an argument is a URL of another repository or host, an `api` path
names no repository (such as `graphql`), `GH_HOST` names a host other than the pack's configured host, the pack
remote's URL names a different host, `tracker.type` is set to something other than `github`, `tracker.host` is not a
valid hostname, or the write has an option that Conveyor does not know (such as `--hostname`). `conveyor.sh release` runs the
privacy check only when the repository is public on GitHub. In a private repository, it does not check the release
notes, the tracked files, the commits or the coverage map. `gh-write <gh arguments>` runs a `gh` write
through the same check. Before the privacy check, Conveyor refuses to file an issue whose body has no `## Done when`
line at the start of a line with a `- <item>` bullet under it, or has a second such section. It posts nothing and
says what the body needs. For a second section, it gives the line numbers of the headings. A section in a fenced code
block does not count as the section. A fenced `# Done when` or `## Done when` heading at the start of a line counts as
a second heading only when it changes the items Conveyor reads from the section, for example when it comes before the
section or before one of its bullets. A fenced heading after the section's last bullet passes if it leaves the
section's items unchanged. A fenced code block in the section with a bullet at the indent of the section's own
bullets, or with a `#` or `##` line before one of them, also makes Conveyor refuse the body. Conveyor also refuses a
body whose code fences it cannot read, and names the line: a carriage return (CR) not in a CRLF line end, or a line
that starts an HTML block or comment (such as `<!--`, `<details>`, or a tag alone on its line), or a code fence in a
quote (a `>` line that opens a fence).

The terms file is optional. It holds words that must never reach GitHub, such as people's names, private host names
and client names, one a line. To use one, name it in the host file as `"terms": "<file>"`. With no terms file, the
check runs with no word list. When the host file names a terms file that cannot be read, a `public` project posts
nothing and blocks a card whose commit message has `Rollout:` lines before it lands, and `conveyor.sh doctor` names
the file.

When a card's reply names a word of your terms file, the card records keep `[private]` in its place. This applies
to the Done-when lines, the reason and the result. The landing pull request and the comment on a blocked card's
issue then show `[private]`, and the word does not stop their posts.
