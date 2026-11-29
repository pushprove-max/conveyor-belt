# Conveyor

Conveyor turns your GitHub issues into reviewed, tested commits on your default branch.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/brand-dark.svg"><img src="docs/brand.svg" alt="Conveyor" width="420"></picture><br>
<img src="https://img.shields.io/badge/Claude%20Code-plugin-8b8cf8" alt="Claude Code: plugin"> <img src="https://img.shields.io/badge/harness-Claude%20Code%20%7C%20Codex%20%7C%20OpenCode-4ade80" alt="harness: Claude Code | Codex | OpenCode"> <img src="https://img.shields.io/badge/platform-macOS%20%7C%20Linux-8b8cf8" alt="platform: macOS | Linux"> <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-4ade80" alt="License: Apache-2.0"></a> <a href="https://github.com/pushprove-max/conveyor-belt/stargazers"><img src="https://img.shields.io/github/stars/pushprove-max/conveyor-belt" alt="GitHub stars"></a></p>

<p align="center"><img src="docs/demo.gif" alt="A one-minute demo. Conveyor is set up in a terminal, and new issues go onto the belt as cards. On the Board, the cards go through build, review, fix and test, and land as commits. The Tests page shows the CPU time of each test file, and a model explains why a file got slower. In Claude Code, the Foreman brings a blocked card to the owner, and /units shows the belt." width="100%"><br>
<a href="docs/demo.mp4">The same demo as an MP4, sharper</a></p>

Conveyor is a Claude Code plugin that turns GitHub issues into merged commits, one card per issue. Conveyor builds
each card in a fresh git worktree. A second model reviews it, a fix session fixes what the review finds, and the
card's tests run. Then Conveyor lands one commit on your default branch. It pushes when you press "Push landed" on the
Board, or on its own once you turn push on in the Rules tab. A card that needs a person waits for you, and the other
cards go on.

<p align="center"><img src="docs/belt-3d.gif" alt="The Board's Belt 3D view: cards move through Build, Review, Fix, Test, Land and Push, one card goes back to Fix after a review finding, a blocked card waits in red, cards land, and a click on a card opens its steps, review rounds and cost." width="100%"></p>

<p align="center"><img src="docs/how-it-works.svg" alt="Issues drop onto a belt and travel through Pick, Build, Review, Test, Land and Push. A review finding loops through Fix. A block parks the card with its work kept until Retry sends it back to Pick." width="100%"></p>

## Requirements

A default setup needs macOS or Linux, bash 5.1 or newer, jq 1.8 or newer, git, `flock`, Python 3, the GitHub CLI (`gh`, signed
in), the Claude Code CLI and the Codex CLI. On Debian or Ubuntu, Python 3 also needs `python3-venv`. The Codex CLI
runs the default reviewer. Without it, the reviewer runs on Claude. If you set your own `models.allowed` in
`.conveyor/project.json`, remove its `codex` models, then run `/conveyor-belt:setup` again. Conveyor runs its
sessions in Claude Code, Codex or OpenCode.
`/conveyor-belt:setup` installs each one that is missing or too old. It also installs ast-grep, a code search that
matches syntax, which Claude Code sessions run as `ast-grep`. [Setup](docs/setup.md#requirements) lists each
requirement with its minimum version.

## Install

```
/plugin marketplace add pushprove-max/conveyor-belt
/plugin install conveyor-belt@conveyor-belt
```

## Set up

In Claude Code, in your project's checkout, run `/conveyor-belt:setup`. It asks who approves a change that users will
see, where the product code is and the command that runs the tests. Then it installs the newest release of Conveyor
and saves its settings: the project's settings in `.conveyor/project.json`, and this machine's settings in your home
folder. It gives the command that commits `.conveyor/project.json`. Commit that file on your default branch. Last,
setup runs doctor, which checks the setup ([Setup](docs/setup.md#setup)).

Then open the Board's **Rules** tab. Until you set up the project, the tab shows its setup above the panels. Start
from a preset or another project, or from the defaults, and confirm the rules in each step
([Set up a new repository](docs/board.md#set-up-a-new-repository)).

## The test map

The test map tells which test files cover which source files. Setup makes it with the coverage tool of your language.
A card never runs the whole suite. It runs each of its test files alone, with `test.fileCommand` or the runner of
its language ([Configuration](docs/configuration.md)). With the map, a card runs only the tests that cover its change.
The test step of each card is then much faster. Answer yes when setup offers to make the map. The first map needs
one whole run of your suite, and setup is the time for that run. To make the map later, run `/conveyor-belt:setup` again. After that, the map stays
current by itself. A whole run on main makes it again when it is due. A card adds the test files that it adds.
`/units` shows how far the run is, and then the state of the map
([The test map](docs/configuration.md#the-test-map)).

## Start

Setup's last question is "Start Conveyor now as this machine's service?". To start it later, run
`/conveyor-belt:setup` again in your project's checkout and answer yes ([Run](docs/setup.md#run)).

## Large work: a parent issue and its parts

To keep a large piece of work as one issue, make it a parent and its smaller issues its GitHub sub-issues (its parts).
Each part has its own number and its own card. Conveyor never builds the parent. When all its parts are closed,
Conveyor closes the parent with a comment that names them. `conveyor.sh parts <parent> <issue>...` attaches issues to
a parent ([Issues](docs/commands.md#issues)).

## Review findings

The judge gives each review finding a kind, by what its failure does. A `harm` finding loses data or writes it
wrong, lands wrong code, or leaves the belt stuck until a person acts. A `self-heals` finding heals itself: a card
waits longer, a step runs again, or the next poll corrects a text. A `cleanup` finding changes nothing that the code
does. An `already guarded` finding names a second guard, and another check already stops the bad result. A
`docs drift` finding is a guide or README that does not match what the code does. A finding that was seen in real logs
or records is `harm`, also when it heals itself. A card's fix rounds fix the findings in its
change. At the last review, only a `harm` finding in the change stops the card. A `harm` finding outside the change
becomes a follow-up card at once. A finding of another kind outside the change, in a follow-up card, or still open at
the last review goes to the self-heals list, or to the docs list for `docs drift`. A `docs drift` finding on a line
that the card changed does not go to the docs list: the card's fix rounds fix it. On the Board, you file one card for
an area, and that card fixes all of the area's entries. `conveyor.sh heals docs <area>` files a docs sweep card for an
area of the docs list. With the rule `rules.docsweeps` on (`conveyor.sh control rules docsweeps=on`; it is off at
first), the loop also files one docs sweep card for each area that has entries and no open docs sweep card, at most
one card for each area in 24 hours ([Harm or self-heals](docs/cards.md#harm-or-self-heals)).

## The Board

The Board is a local web page that shows the belt: what needs you, the cards and their steps, what landed and what
each card cost. Its tabs are Overview, 3D View, Rules, Tests, Self-heals and Benchmarks. Overview is the live page:
Pause and stop, Needs you, Health, On the belt, Lanes, Held and queued issues, All open issues, Push and tests,
Metrics, Cost, Landed today, Release, Declined findings and Queue forecast. The Rules tab holds the settings, such as
how many cards run at once and which model builds, reviews and judges, with Projects and Foremen
([how to install it](docs/board.md#install-the-board), [Tabs and panels](docs/board.md#tabs-and-panels)).

## Tests

Conveyor measures the CPU time of each test file on every card. It finds the files that got slower or that are
flaky. Its test rules can file an issue for such a file.
On the Board's Tests page, you can ask a model to judge if a test checks what it should, or to explain why a file got
slower ([Tests page](docs/board.md#tests-page)).

## /units

`/units` shows the belt inside Claude Code: what needs you, the cards on the belt and their steps, the queue and what
landed today. It also shows the belt in a side pane, and with the pane on, a toast when a card needs you or lands. It comes with the
plugin, so there is nothing more to install ([/units](docs/units.md)).

## Foreman

The Foreman is a Claude Code session in your project's main checkout. It brings you blocked cards, changes that wait
for your yes and push errors. Set it up with `/conveyor-belt:setup --foreman` ([Foreman](docs/foreman.md)).

## More

[Setup](docs/setup.md) · [How a card goes](docs/cards.md) · [Commands](docs/commands.md) · [Configuration](docs/configuration.md) ·
[The Board](docs/board.md) · [Foreman](docs/foreman.md) · [Lanes](docs/lanes.md) · [/units](docs/units.md) ·
[Releases](docs/releases.md) · [Benchmarks](docs/benchmarks.md) · [Credits](docs/credits.md) ·
[Contributing](CONTRIBUTING.md) · [Code of conduct](CODE_OF_CONDUCT.md) · [Security policy](SECURITY.md)

## License

Apache-2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
