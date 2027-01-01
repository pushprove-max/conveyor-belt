<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand-dark.svg"><img src="docs/brand.svg" alt="Conveyor" width="320"></picture></p>

<p align="center"><strong>Conveyor is an agentic development environment with a software factory built in.<br>Work with agents directly, or hand them an issue and get back merged code.</strong></p>

<p align="center"><img src="https://img.shields.io/badge/harness-Claude%20Code%20%7C%20Codex%20%7C%20OpenCode%20%7C%20Antigravity-4ade80" alt="Runs Claude Code, Codex, OpenCode and Antigravity"> <img src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20WSL2-8b8cf8" alt="macOS, Linux and WSL2"> <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-4ade80" alt="License: Apache-2.0"></a></p>

<p align="center"><a href="#install">Install</a> · <a href="#what-conveyor-is">What it is</a> · <a href="#core-features">Features</a> · <a href="#quick-start">Quick start</a> · <a href="#requirements">Requirements</a> · <a href="#documentation">Docs</a></p>

<p align="center"><img src="docs/features/terminal-chat.png" alt="The Board's Terminal tab: the session list, project tabs, an agent session open in Chat and the Pulse dock" width="100%"></p>

## What Conveyor is

### Work with agents, on the Board or in /pulse

- **Terminal and Chat.** Open Claude Code, Codex, OpenCode or Antigravity sessions on the Board, and switch each between a terminal view and a chat view.
- **Virtual Browser.** Use a live browser next to a session, and mark up screenshots.
- **Fast and Research lanes.** Make hand edits in the Fast lane. Use the read-only Research lane for reports, mockups and new issues.
- **Pulse.** See every project's cards beside any CLI, or with `/pulse` in Claude Code ([Pulse](docs/units.md)).

### Hand over an issue

Release an issue and Conveyor picks it, builds it in its own git worktree, has a second model review the change, runs the tests, and lands one commit on your default branch. Push by hand or automatically, then cut a release. A card that needs a person stops in **Needs you** with its work kept.

<p align="center"><img src="docs/features/belt.png" alt="Live Floor: running cards with their steps, times, model, cost and tokens" width="100%"></p>

## Install

Homebrew installs the command-line tool and the Board:

```
brew tap pushprove-max/conveyor-belt https://github.com/pushprove-max/conveyor-belt
brew install --HEAD pushprove-max/conveyor-belt/conveyor
```

<details><summary>Install without Homebrew, or add the Claude Code plugin</summary>

From a copy of this repository, run the standalone installer:

```
sh install.sh
```

The optional Claude Code plugin adds the `/pulse` side pane, slash commands and session hooks ([Install](docs/setup.md#install)):

```
/plugin marketplace add pushprove-max/conveyor-belt
/plugin install conveyor-belt@conveyor-belt
```

</details>

## Core features

- **A second model reviews every card.** A judge rules on the findings, and accepted ones go back to be fixed.
- **Done-when items are checked twice,** by the builder with evidence and by the reviewer.
- **A card runs its own and mapped tests plus your core list** (the Card Spine). A release runs every test.
- **You choose the models.** Set the CLI, model and effort for building, reviewing and judging.
- **Spending has limits** per card, issue, project day and all projects, with pauses near usage caps.
- **A Foreman watches the belt** in any of the four CLIs and wakes on blocked cards, approvals and push errors.

<details><summary>See the path of a card, a review, Needs you and the 3D View</summary>

<p align="center"><img src="docs/how-it-works.svg" alt="An issue travels through Pick, Build, Review, Test, Land and Push. A review finding loops through Fix." width="100%"></p>
<p><img src="docs/features/review.png" alt="One card's steps on a timeline with review rounds" width="100%"></p>
<p><img src="docs/features/needs-you.png" alt="Needs you: cards that wait for a decision" width="100%"></p>
<p><img src="docs/belt-3d.gif" alt="3D View: cards travel along the belt from Build to Push" width="100%"></p>

</details>

## All features

Full tour with pictures: [All features](docs/features.md).

<details><summary>Agent sessions, decisions and remote use</summary>

- Sessions grouped by project, with three layouts and a phone view.
- Chat with questions you answer in place, a live steps list, `@` files, `/` skills and dictation.
- Quick Commands, session history, clear context, and handoff to another CLI.
- Virtual Browser beside a session, on this machine or a build host, with downloads, uploads, Snap & Annotate and live reload of local mockups.
- A compact limit for Claude, Codex and Antigravity sessions (**System > AI CLIs**).
- Needs you with recommended answers, standing approvals, and `away` and `auto` modes for the Foreman.
- Two-way connectors for Telegram, Slack, Discord and iMessage.
- Private remote access through Tailscale Serve, with authenticator codes.

[Terminals](docs/board.md#standalone-terminals) · [Needs you](docs/board.md#needs-you) · [Foreman](docs/foreman.md)
</details>

<details><summary>Planning, building and landing</summary>

- Plan workspace: start from an idea, an issue or a Markdown specification, compare mockups, ask another model to review, then file held issues.
- Trackers: GitHub, GitHub Enterprise Server, GitLab, Azure DevOps, Linear, Jira and Local Markdown.
- Queue forecast, dependencies, large-issue splitting, and rules for which issues enter the belt.
- Isolated worktrees, lint gates, one landing at a time.
- Review from P0 to P3, declined findings, follow-up cards, and a self-heals list for findings that do no harm.
- Push by hand, on landing, after a combined test run, or into one pull request. GitHub checks can run on each card.
- **Start now** for a ready card. Parts of a split issue build together unless one needs another.

[Plan page](docs/board.md#plan-page) · [Held issues and dependencies](docs/board.md#held-issues-and-dependencies) · [How a card goes](docs/cards.md)
</details>

<details><summary>Tests, audits, releases and metrics</summary>

- A card runs its own and mapped tests plus the Card Spine.
- Flaky test tracking, timing per file, and a warning for edits that weaken tests.
- Judge, debug, mutate, fix or trim tests from the Board.
- Code Audits: unused code, mismatched data, security, silent fallbacks, guard conflicts, resource leaks, concurrency, performance and commit patterns.
- Release notes checked against commits. Release tests run locally, over SSH, on a Namespace Devbox or on GitHub Actions.
- Deployment test, fix cards for failed runs, and metrics for throughput, spend and cycle time.
- SWE-bench Verified runs from the command line or the Board.

[Tests page](docs/board.md#tests-page) · [Releases](docs/releases.md) · [Benchmarks](docs/benchmarks.md)
</details>

<details><summary>Accounts, safety and privacy</summary>

- Several Claude accounts and Codex subscriptions, with automatic switching, local proxies or API keys.
- Guard hooks against unsafe commands, and your approval for pipeline changes.
- On public GitHub repositories, privacy checks block secrets, emails and home paths.
- Issues from outside people start held.

[Accounts](docs/board.md#accounts) · [Privacy](docs/configuration.md#privacy)
</details>

## Quick start

### Set up

In your project's main checkout:

```
conveyor setup
conveyor login <claude|codex|opencode|agy|gh>
```

For more projects, an admin can instead use **Add project** on the Board: choose an existing or new project, its repository and issue tracker, then confirm **Review** ([Add a project](docs/board.md#add-a-project)).

### The test map

Say yes when setup offers it, so cards can find the tests for their change ([The test map](docs/configuration.md#the-test-map)).

### Start

```
conveyor board --open
conveyor install-service
```

Issues start held. In **Queue**, select one, press **Release hold**, watch **Live Floor**, then press **Push landed**.

<details><summary>Start the Foreman (optional)</summary>

With the Claude Code plugin installed, set it up once, then make a session the Foreman:

```
/conveyor-belt:setup --foreman
/conveyor-belt:foreman
```

Other CLIs: see [Foreman](docs/foreman.md#start-it).
</details>

## Commands

Run `conveyor help` for the list and `conveyor status` for the state of the belt. Claude Code also gets slash commands ([Commands](docs/commands.md)).

## Requirements

macOS, Linux or Windows under WSL2, with bash 5.1+, jq 1.8+, git, `flock`, Python 3, `openssl`, `tmux` for the Board's terminals, `gh` when the project uses GitHub, and a signed-in AI CLI to build cards. Any project whose tests run from the shell works ([language support](docs/features.md#built-in-language-support)).

## Documentation

[Setup](docs/setup.md) · [Cards](docs/cards.md) · [Features](docs/features.md) · [Board](docs/board.md) · [Pulse](docs/units.md) · [Foreman](docs/foreman.md) · [Lanes](docs/lanes.md) · [Commands](docs/commands.md) · [Config](docs/configuration.md) · [Releases](docs/releases.md) · [Benchmarks](docs/benchmarks.md) · [Credits](docs/credits.md) · [Contributing](CONTRIBUTING.md) · [Conduct](CODE_OF_CONDUCT.md) · [Security](SECURITY.md)

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
