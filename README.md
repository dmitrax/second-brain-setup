# Second Brain for Claude Code

[📖 Читать на русском](README_RU.md)

> Personal knowledge management system for Claude Code + Obsidian.
> Persistent memory that grows with every session.

Based on Andrej Karpathy's [LLM Knowledge Bases](https://x.com/karpathy) pattern
and the [implementation guide](https://t.me/alex_magnier) by @alex_magnier.

---

## What makes this different

Most second brains are a place to put notes. This one is a memory with a **contract**, and
the contract is executable.

- **Every rule the project states has a machine check.** A rule that lives only as prose
  survives exactly as long as the next session's attention — this repo shipped the same
  class of bug three separate times before that became a rule. `preflight.sh` checks the
  repository against every mechanical rule in `CLAUDE.md` and installs into a clean
  temporary `$HOME` before a release is allowed.
- **The checks are themselves tested.** `preflight.sh --mutate` guts each function in
  `lib/` in turn and requires the gate to go red. It exists because a gate that was green
  that same morning stayed green when the guarded behaviour was cut out of **8 of its
  checks** — the count was measuring the presence of checks, not their strength.
- **Release conditions are measured, not attested.** `brain.sh release-check` runs the lint
  against the live vault and reports the delta, then looks for a session in **another**
  project that has actually used the installed code. It was added after a soak condition
  was declared met by the very session that wrote the code it was judging.
- **A save reports what it left on disk, not what it meant to do.** `brain.sh save-report`
  reads the vault's working tree and gives every step one of four verdicts. It was written
  after a save ran eight of its twelve steps and reported success.
- **Thresholds are measured before adoption and removed when they fire always.** Several
  metrics have been cut for exactly that: a warning that fires on most runs stops being
  read. Each removal is stated out loud, because a metric that disappears silently is
  indistinguishable from debt somebody cleared.
- **Rejections are recorded with the number that killed them.** Ideas that look right and
  measure wrong are written down as refusals, so they are not re-proposed a year later —
  including borrowed mechanisms that work elsewhere and do not transfer here.

The trade-off is deliberate: this is slower to change than a folder of notes, and it is
meant for knowledge you will still rely on in six months.

## What it deliberately does not do

- No external dependencies. Whatever `install.sh` ships runs with nothing you must install
  first. (The release gate alone needs PyYAML; it is never shipped.)
- No inference where a declaration will do. A trait that exempts a file from a rule is
  declared in its frontmatter, never guessed from its name, tags or status — every attempt
  to guess produced more false findings than real ones.
- No size thresholds on things that grow legitimately. Rules grow, queues grow, decision
  lists grow; measuring them punishes good practice.

---

## The problem

Claude Code has no memory between sessions. Every time you start a new session,
you re-explain the project context. Over a week, that's hours of wasted time.

## The solution

An Obsidian vault as external memory, connected to Claude Code via `CLAUDE.md`.
Five slash commands to manage it. The vault grows with every session.

```
projects/dotfiles/        ← your code (existing repo)
    CLAUDE.md             ← the bridge to vault

~/Workspace/second-brain-vault/   ← Obsidian vault (private git repo)
    dotfiles/             ← project knowledge
        _PROJECT.md       ← what, why, current status
        taskboard.md      ← project tasks
        architecture-map.md  ← code orientation map (code/mixed projects)
        raw/              ← source files (configs, transcripts, docs)
        wiki/             ← compiled knowledge (Claude writes this)
            decision-*.md ← decision records (immutable, ADR-lite)
        sessions/         ← session logs
    00-system/            ← index.md, connections.md
    00-shared/            ← CRITICAL_FACTS.md, SOUL.md
```

At session start, Claude reads `CRITICAL_FACTS.md`, `_PROJECT.md`, and the part of
`taskboard.md` above `## Backlog` in full — the queue only by its headings, `## Done` not at
all — and immediately knows the full context. No re-explaining. What that read costs is
measured: `/brain-lint` reports a `_PROJECT.md` over 32 KB and a board over 64 KB above
`Backlog`.
In code projects it reads `architecture-map.md` before the first edit of code — a
route/module map that replaces repository scanning.


## Quick Start

```bash
# 1. Clone this repo
git clone https://github.com/dmitrax/second-brain-setup
cd second-brain-setup

# 2. Install (creates vault + copies slash commands to ~/.claude/)
bash install.sh

# 3. Fill your profile (one time)
cd ~/Workspace/projects/any-folder && claude
> /brain-setup

# 4. Create your first project
mkdir ~/Workspace/projects/dotfiles && cd ~/Workspace/projects/dotfiles && claude
> /brain-init dotfiles

# 5. Work. Save. Repeat.
> /brain-save
```

## Commands

| Command | When |
|---|---|
| `/brain-setup` | One time after install — fill your profile |
| `/brain-init [name]` | Create a new project |
| `/brain-save` | End of every session |
| `/brain-ingest raw/[file]` | Process a source file into wiki |
| `/brain-lint` | Audit current project |
| `/brain-lint --all` | Weekly full vault audit |

## How it works

**Two separate spaces, one bridge:**

```
~/.claude/                        Claude Code global config
    skills/second-brain/
        SKILL.md                  ← passive skill, auto-loaded
        lib/brain.sh              ← deterministic code the prompts call
        lib/VERSION               ← what version is installed
    commands/
        brain-*.md                ← slash commands

~/Workspace/projects/[project]/
    CLAUDE.md                     ← BRIDGE: points to vault + project rules

~/Workspace/second-brain-vault/   ← Obsidian vault (private)
    [project]/                    ← one folder per project
```

**AI-First note format** — every wiki note has a `## For future Claude` section
that tells Claude exactly when and how to use it. The Obsidian graph grows
as Claude adds `[[wikilinks]]` between notes.

**Rewrite, not append** — when processing a new source, Claude rewrites existing
notes instead of creating duplicates. Knowledge stays clean and current.

**Decision notes** — immutable `decision-<slug>-because-<reason>.md` records in `wiki/`.
When a decision changes, a new note supersedes the old one — nothing is deleted or rewritten.

## Chat Skills

Skills for Claude.ai that complement the Claude Code commands.
Work in any chat, Claude.ai Projects, and Cowork — no Claude Code needed.

| Skill | Trigger | When |
|---|---|---|
| `brain-onboard` | `/brain-onboard` | Onboard a project from chat to Claude Code |

Install: zip the skill folder → Claude.ai → Customize → Skills.
See [chat-skills/README.md](chat-skills/README.md) for details.

## Compatibility

The skill files (`SKILL.md`, `brain-*.md`) are written in English and follow
the [AGENTS.md open standard](https://agentsfoundation.ai).

Works with: Claude Code, Codex CLI, Gemini CLI, Cursor, Windsurf.
For non-Claude agents: rename `CLAUDE.md` → `AGENTS.md`.

## Versioning

Semver since v1.4.0 (`MAJOR.MINOR.PATCH`). The bump is decided by what the installed
package can newly **do**, not by how much changed: `MINOR` — it gained something you would
ask for by name (a command, a flag, a report, a template); `PATCH` — it stopped being
wrong, including when the fix changes output or ships a new gate check; `MAJOR` — a
breaking change with a migration script. A new check in `preflight.sh` is never a `MINOR`
on its own — the rulebook requires one for every rule it states, and rules are written
after defects. Narrowed 2026-08-26; earlier tags keep the number they were released under.
Tags `v1.0`–`v1.3` predate semver entirely, under a coarser "v1.x = additive only" scheme,
and are not retro-fitted either.

```bash
# Update the installed system after pulling changes
bash update.sh

# Which version is actually installed
bash ~/.claude/skills/second-brain/lib/brain.sh version
```

**Upgrading from v1.1 → v1.2:**
```bash
# No vault migration needed — all changes are additive.
# Run update.sh to get the new command files:
bash update.sh

# For existing code/mixed projects, create architecture-map.md manually
# or let Claude generate it on your next session:
# > Create architecture-map.md for this project from the current codebase

# Add updated: field to existing _PROJECT.md files (optional, enables stale detector):
# updated: 2026-06-09
```

**Upgrading from v1.0 → v1.1** (vault path changed):
```bash
mv ~/Documents/second-brain-vault ~/Workspace/second-brain-vault
# Then update Vault: line in each project's CLAUDE.md
```

## Language

| File | Language | Audience |
|---|---|---|
| `SKILL.md`, `commands/brain-*.md` | English | Claude Code (machine) |
| `WORKFLOW.md` | Russian | User guide (human) |
| `ВТОРОЙ_МОЗГ_v1.10.0.md` | Russian | Architecture reference |
| `README.md` | English | GitHub |
| `README_RU.md` | Russian | GitHub (an independent document for Russian readers, not a translation) |
| `chat-skills/brain-onboarding/SKILL.md` | English | Claude.ai Skills (machine) |
| `chat-skills/README.md` / `README_RU.md` | English / Russian | GitHub |
| `lib/brain.sh` output | English | data a session reads, then writes the sentence around it in the owner's language |

User guide and architecture doc in Russian:
- [WORKFLOW.md](WORKFLOW.md) — step-by-step guide
- [ВТОРОЙ_МОЗГ_v1.10.0.md](ВТОРОЙ_МОЗГ_v1.10.0.md) — full architecture


## Changelog

### v1.10.0 — 2026-12-14

One new subcommand and two new findings, both about what a session reads at start, plus fixes
found by using the package on three machines and three different `awk`s. `update.sh` is the
whole upgrade: note formats, headings and existing vaults are untouched.

- **`notes-for <vault> <path> [--project <p>]` says what the vault knows about one file of
  code**, asked before changing it: every note that names the path literally, newest first,
  with a decision's standing (`accepted`, `superseded→<note>`, `+corrected`) computed by the
  same code as `catalog`. It does not search `sessions/`, `raw/` or `archive-*`. Nothing found
  is a `none:` line and exit 2, never an empty output.
- **`project-read` weighs the whole `_PROJECT.md`** (over 32 KB), because every byte of it is
  read at session start. The section budgets could not see a link list: a live 162 KB file
  answered `ok 30/30`. `prose-budget` prints the whole-file line too.
- **`taskboard-read` weighs the board above `Backlog`** (over 64 KB, about 19k tokens). A live
  board reached 14,087 lines with every counter green, because the counters asked how much
  work was undone, not how much a session reads. The session start now reads above `Backlog`
  in full, the queue by its headings, and `Done` not at all.
- Fixes, each found by use:
  - A version nobody can determine is `unknown`, never a release-shaped literal: an install
    without git writes it, and `stamp-field` refuses to stamp it into `brain-version`
    (exit 2, previous stamp kept).
  - `save-report` names every item this session closed and left outside `Done`.
  - `commit-scope` also names commits of other projects already ahead of upstream, which the
    next push would carry.
  - `rename` writes only after the whole sweep, counts links on its own channel, and reaches
    lines carrying invalid UTF-8, stock macOS `grep` included.
  - `sweep-closed` names every heading it empties, in the dry run too.
  - The reference fields `supersedes` / `superseded-by` / `corrected-by` are read as lists in
    both YAML forms: the flow form no longer reports notes on disk as prose, and the block
    form, which read as empty, is checked at last.
  - Under `mawk` and busybox `awk`, `catalog` and `notes-for` no longer open a list with a
    comma (`superseded→,x`).
  - A draft is exempt from aging while its project is not `active`.
  - `obsidian-available` names why it refused — no CLI, not running, another vault, or no
    answer in 2 s — instead of reporting every case as "not running".
  - `release-check` run from an installed copy names that copy and points at a clone, and a
    clone that is a git worktree or a submodule is no longer read as having no history.
  - `vault-sync` stops the save on any unmerged path, including a conflicting autostash pop
    that git reports as success, and in a worktree vault.

`preflight.sh` grew 84 → 90 checks, and it now runs on `mawk` and on machines without `zsh`.

**Upgrading from v1.9.0 → v1.10.0:** run `update.sh`, and nothing else. `project-read` and
`taskboard-read` are new finding types, so on the first lint they show in the delta as NEW — a
new metric, not new debt. The list-reading fix can surface `decision-ref` findings that were
never checked before.

### v1.9.0 — 2026-09-15

One new subcommand, one new record and one new finding, plus fixes found by using the
package rather than by the gate. `update.sh` is the whole upgrade: note formats, headings and
existing vaults are untouched.

- **`commit-scope` names work that is not this save's.** The vault is one repository holding
  every project, and `/brain-save` ends in a blanket `git add -A`, so a parallel session's
  uncommitted files rode along into the wrong commit. The command lists the uncommitted paths
  that belong to other projects, between `save-report` and the commit. It names and never
  acts: 70 of 820 vault commits since June legitimately touch more than one project, so
  narrowing the add would trade a silent inclusion for a silent omission.
- **The full lint pass records itself.** A scope-less `lint-diff --seal` writes
  `00-system/lint-baseline.meta` — date and finding count — and `save-report` prints its age.
  Before, "when was the last full pass" was answered by git archaeology, and the measured gaps
  between full passes ran up to 12 days, which is exactly how long a cross-project regression
  lives unseen. Only the scope-less seal writes the record, because a scoped run compared half
  a vault; the age is printed and never judged, since a threshold would fire on nearly every
  save.
- **`closed-outside-done` reports ticked items no tool will ever file.** `sweep-closed` walks
  `In progress` by construction, so an item ticked in `Backlog` stayed there for good. The
  finding counts them and names the sections with their sizes, largest first. It is a fact,
  not a threshold: a queue is not debt.
- **A document with a process declares `type:` in `wiki/`** and is inventoried by state
  instead of owing the three link rules; an undeclared note beside it still owes them.
  `status:` and `tags:` were measured as candidates and rejected — both are carried by
  ordinary notes.
- Fixes, each found by use:
  - `prose-budget` printed `ok 0/30 · ok 0/5 · ok 0/20` for a file without the sections it
    measures; a missing section is now refused, and given a project directory it measures
    the taskboard too.
  - `archive` opened a new archive for every spelling of its path — one live board had grown
    three; the path is derived now, and a second archive beside an existing one is refused.
  - `lint-diff` handed a directory read it as "no baseline yet" and declared every finding
    NEW at exit 0; it now refuses.
  - `save-report` no longer reports a skipped step for a session that crosses midnight, or
    for the second save inside one session.
  - The `In progress` threshold counts the largest `###` block, not the sum, so a roadmap no
    longer reads as debt.
  - `backfill-dates` reads history across the whole file, no longer passes entry text where
    it can be read as a flag, and names the undated closed entries outside `Done` it did not
    date.
  - A reference field carrying prose beside a note name is reported as a schema defect
    (`decision-field`), not as a missing target.
  - Every path writes the shared baseline in one order, so alternating `--all` and `--scope`
    no longer rewrites the whole file.
  - `updated:` on the architecture map means "confirmed accurate as of", so `map-stale` no
    longer fires by construction after a session that touched no structure.

`preflight.sh` grew 81 → 84 checks.

**Upgrading from v1.8.1 → v1.9.0:** run `update.sh`, and nothing else. The first full
`/brain-lint --all` after upgrading writes `lint-baseline.meta`; until then `save-report` says
there is no record. `closed-outside-done` is a new finding type, so on the first run it shows
in the delta as NEW — a new metric, not new debt.

### v1.8.1 — 2026-08-29

Four fixes in `lib/brain.sh`, every one of them green in `preflight.sh` at the time it was
found. `update.sh` is the whole upgrade: note formats, headings and existing vaults are
untouched.

- **A scoped lint sealed findings it had refused to compare.** `lint-diff --scope A --seal`
  wrote the current findings — the ones the same run had printed two lines earlier as
  "reported but not compared" — straight into the shared baseline. The file then grew a
  second line for every out-of-scope key whose detail had moved (the live vault carried two
  such duplicates, invisible because the comparison runs `sort -u`, so a duplicate collapses
  there while the file rots), and project B's state was sealed as known debt by a run scoped
  to A, after which B's regression is invisible on every machine. Key uniqueness is now
  checked on **both** inputs, not only on stdin — stdin was never the input that can go bad
  on its own.
- **The delta reports what grew, not only what appeared.** A finding that keeps its key and
  gets bigger used to read as parked debt. Against the 08-23 baseline four had moved — a
  board 184 → 197, one project's missing backlinks 16 → 17 — and all four sat inside `known
  and unchanged`. `WORSE` and `BETTER` name them now, on a magnitude **declared** per
  finding type in `LINT_COUNTED` / `LINT_UNCOUNTED` rather than inferred from the detail:
  `stale-draft` also opens with a number, and that number is days elapsed, so inferring the
  trait would have produced seven permanent `WORSE` lines.
- **`release-check` judges the installed copy, not `HEAD`.** A commit touching only
  `preflight.sh` or `CLAUDE.md` ships nothing, yet it renamed the code under test and no
  stamp in any vault could match — gate 3 reported `MISSING` while the gate was in fact
  closed, its last shipping commit nine days old and used by three foreign projects since.
  It now reads the installed `VERSION`, dates the code from the last commit touching an
  installed path, gives a stale install its own verdict instead of `MISSING`, and requires
  the witness to be a session in **another** project — the session that writes the code
  saves into this one by construction, and timestamps alone would pass it because
  `/brain-save` creates the log at save time.
- **Gate 2 reads its producer's exit status instead of parsing its text.** With the baseline
  guard in place, a refusal — which prints no `NEW` line — came out as `gate 2 ok, 0 NEW`
  while a hand-run diff on the same vault said 3. A failure indistinguishable from success,
  occurring inside this package's own release gate.

`preflight.sh` grew 79 → 81 checks; checks 58 and 61 gained behavioural fixtures, and every
assertion was mutated to confirm it goes red with the guarded behaviour removed.

**Upgrading from v1.8.0 → v1.8.1:** run `update.sh`, and nothing else. If you keep a shared
`lint-baseline.txt`, a scoped `--seal` from an earlier version may have left duplicate lines
in it; they collapse on the next full `--seal` and cost nothing meanwhile.

### v1.8.0 — 2026-08-20

- **The gate now asks whether its own checks have force.** `preflight.sh --mutate` guts
  each function in `lib/` in turn, runs the whole gate, and names every function no check
  defends. It was written because a gate of 74 checks was green that same morning while
  mutation removed the guarded behaviour from **8 of them and not one went red** — the
  count was measuring the presence of checks, not their strength. All 38 functions are
  now defended; the mode is 38 gate runs and takes minutes, deliberately.
- **Release gates 2 and 3 are measured, not attested.** `brain.sh release-check` runs the
  lint against the live vault and reports the delta, then looks for a session log dated on
  or after HEAD in a project stamped with the version HEAD describes — both halves,
  because a log alone says a session happened while the stamp says it happened *on this
  code*. Added after gate 3 was declared closed by the session that had written the code it
  was judging, which is the one thing that condition forbids in so many words.
- **The Obsidian CLI no longer writes to the vault at all.** A single guarded `obsidian
  move`, addressed by `path=` and verified clean by `git status` right after, wrote
  `"alwaysUpdateLinks": true` into the vault's own settings and then let the GUI splice
  links from a stale cache into the middle of unrelated sentences — **8 places across 6
  files**, exit 0. A verification placed *after* a call cannot see damage that arrives
  after it, so the rule is absolute. Renames go through `brain.sh rename`, which repoints
  every link form itself, refuses a basename already taken elsewhere, and prints how many
  quoted mentions it deliberately left alone.
- **`/brain-save` reports what it actually did, measured from the vault's working tree.**
  Before this, a save ran **eight steps of twelve and reported success** — the four that
  vanished were exactly the ones that leave no visible output, and the miss was caught by
  the user noticing the save felt fast. Each step now prints `ok`, `MISSING` (an owed step
  with no trace — an error) or `ANSWER` (a conditional step that must be answered in words).
- **The three prose sections of `_PROJECT.md` are limited independently**, not as one sum:
  `Current state` 30 lines, the session list 5 entries, `For future Claude` 20 lines. The
  summed budget re-regulated what other rules already governed and therefore fired
  constantly — measured across every revision since it was introduced, one project was
  OVER in **66 of 96** revisions. A warning that fires two runs out of three is not a
  warning.
- **Project freshness measures the record against the work, never the calendar.** The old
  "14 days since `updated:`" reported how recently the owner chose to work on something —
  a fact about priorities. Measured on the live vault: **7 findings, all noise**. It now
  reports the opposite and rare direction: a session log that `_PROJECT.md` does not
  reflect. A project carrying `status: reference` / `paused` / `archived` is exempt, and
  the exemption is named in the output.
- **Decision notes got a short form.** Measured across the vault: 286 notes, median **68
  lines, not one under 20**, and 29 carrying an empty `Alternatives rejected`. One weight
  for decisions of every size means a one-sentence decision either inflates to fill the
  sections or invents content for them — and the worst outcome is the note nobody wrote.
  One question chooses the form: were there alternatives worth recording?
- **The lint scopes and seals per project.** `--project` / `--scope` mean a scoped run
  compares and seals only its own scope, instead of erasing another project's findings from
  a baseline that is shared across machines. `/brain-lint` also re-collects before the diff,
  so it cannot seal findings the same run just repaired.
- **New library commands**, each replacing a step that prose could describe but not place:
  `catalog` generates a note index per call — never stored, because a stored index is a
  second copy of the knowledge — and states each decision's standing; `connections-add`
  inserts a registry entry at the top of its section and verifies the position it claims
  (measured before: **89 August entries filed under a July heading**); `backfill-dates`
  recovers closing dates from git history for entries that `archive` could otherwise never
  move.
- **The gate states what it did not verify.** Checks that could not exercise a branch on
  this machine emit a coverage gap, collected and printed under "not verified by this run"
  — deliberately **without** touching the exit code, because an uncovered branch is not a
  failure and a warning that fires on every ordinary run stops being read.
- **Language splits by audience, and identifiers are never translated.** Everything this
  repo publishes is English, including `lib/` output, which is data a session reads before
  writing the sentence around it in the vault owner's language. A finding key is what the
  baseline compares, so a translated key would read as one finding appearing and another
  vanishing in the same run.
- **`preflight.sh` grew 37 → 79 checks.** Each encodes a live incident, and new checks are
  negative-tested by breaking a copy and requiring the check to go red.

**Upgrading from v1.7.0 → v1.8.0:** run `update.sh`. Nothing breaks — existing notes,
headings and formats are untouched, and every new rule is additive. Two behaviour changes
worth knowing: renames now go through `brain.sh rename` instead of the Obsidian CLI, and
`/brain-save` ends with a report whose `MISSING` and `ANSWER` lines expect an answer.

### v1.7.0 — 2026-08-04

- **Executable code moved out of the prompts into `lib/brain.sh`.** The measurement behind
  it: 575 lines of real bash (`install`/`update`/`preflight`) had produced no bug in the
  project's history, against 288 lines of code blocks inside prompts that held **all four**
  bugs of v1.4.3/v1.5.0 — code that looks like code but is never run, tested, or even
  syntax-checked. The guard is now one copy everyone calls, plus `vault-sync`,
  `stamp-field`, `version`, `archive` and `lint-diff`. `preflight` tests them by **running**
  them, which is what the extraction was for.
- **Every command syncs the vault before its first write — and reading syncs too.** Several
  vault files are append-only registries edited by every session on every machine, so a
  write on a stale checkout conflicts by construction. Reading needed it more: on a stale
  checkout `_PROJECT.md` and `taskboard.md` are present, readable and look current, so a
  session silently works from "as of my last visit to this machine". Unreachable remote
  warns and proceeds; a conflict stops the write.
- **The installed system knows its own version.** `install.sh`/`update.sh` write
  `lib/VERSION`, `brain.sh version` reads it, `/brain-init` stamps the real value instead
  of a hardcoded literal, and `/brain-save` re-stamps it on every save. Measured before the
  fix: 8 projects claimed `1.3`, two claimed `1.5.0`, none the version actually released.
- **Frontmatter templates declare themselves a minimum**, with a step that looks up the
  project's local keys *before* the first write. A project may require keys this package
  cannot know; an explicit template at hand beats a rule read two hundred messages ago.
  The key carries over and is checkable, the value is a judgement made per entry.
- **`/brain-lint` gained five steps.** Step 0c declares an incomplete checkout and refuses
  to seal a baseline from one. Step 4b sweeps the whole vault for bare `[[links]]` to
  non-unique names — a correct link goes bad on its own the moment another project reuses
  the basename, which is why this runs every time and not just for new projects. Step 4c
  measures links per note. Step 10b checks frontmatter key uniformity within a project.
  Step 12 reports the **delta** against the previous run: NEW first, then GONE, then the
  count of parked debt nobody needs to re-litigate.
- **The "minimum 2 wikilinks" rule is gone**, replaced by one that a template can satisfy:
  the `[[../_PROJECT|_PROJECT]]` backlink always, plus a sibling link when a genuinely
  related note exists. The old floor was unsatisfiable for a note that is first on its
  topic — it demanded either a permanent violation or an invented link.
- **Prompt code blocks must be portable**, because the session's shell is zsh on macOS,
  and a command name does not guarantee the tool it resolves to (`#!/bin/bash` fixes the
  shell, not `PATH`). Both classes failed silently green before the rule.
- **The vault is checked out whole on every machine.** `sparse-checkout` leaves tracked
  paths out of the working tree, and from inside any check "absent" and "not checked out"
  are the same observation — measured: 93 unresolved links of which 91 were phantoms, and
  three shared-baseline findings going GONE with nobody having fixed them.
- **`preflight.sh` grew 23 → 37 checks.** Each encodes a live incident; several are
  negative-tested by deliberately breaking a copy and requiring the check to go red.

**Upgrading from v1.6.0 → v1.7.0:** run `update.sh` — it now also installs `lib/`. Nothing
breaks: existing notes and formats are untouched. If your vault uses `sparse-checkout`, the
lint will say so and decline to seal its baseline rather than reporting a partial vault as
whole.

### v1.6.0 — 2026-08-03

- **`/brain-save` syncs the vault before its first write** — `git pull --rebase
  --autostash` under `timeout`, skipped silently when the vault has no remote. Several
  vault files are append-only registries that every session on every machine edits, so
  writing on top of a stale checkout conflicted at push time by construction. An
  unreachable remote warns and proceeds; a conflict mid-rebase stops the write entirely,
  so markers can never land inside notes.
- **Vault searches must declare literal or pattern** — `grep -F` for note names and
  `[[wikilinks]]`, `grep -E` for alternation. A bare `grep -r` treats the pattern as a
  *basic* regex, which is wrong in both directions and silent in both: on a live vault,
  literal `[[architecture-map]]` matched 304 files without `-F` against 17 with it, and
  `docker|colima` matched 1 file without `-E` against 37 with it. The near-empty result
  is the expensive one — it reads as "the vault knows nothing about this".
- **`corrected-by:` marks a partially stale decision note** — when the decision still
  holds but a supporting fact in its body has been disproved. `status` and body stay
  untouched; `superseded` would falsely retire a rule still in force. The marker lives
  in the note being corrected, not only as a backlink from the new one.
- **`status:` on a decision note is binary** — exactly `accepted` / `superseded` /
  `deprecated`, never a hedge like `partially-superseded-by`. Degree of change belongs
  in the new note's body, which must restate the parts of the old scope that still hold.
  Off-schema values are invisible to every property query; `/brain-lint` flags them.
- **`/brain-lint`'s `_PROJECT.md` size check counts prose only** (~60 lines across
  `Current state`, `Последняя сессия`, `For future Claude`), not total file length.
  Link-list sections grow legitimately with a project's decision count, and folding
  them into a total made a well-kept large project look like the worse violator.
- **`preflight.sh` — an executable release gate**, 23 checks over the repo's own rules
  plus an install into a clean `$HOME`. Every check encodes a past incident; three of
  the four bugs in v1.4.3/v1.5.0 were catchable by a one-line grep that did not exist.
  Needs a Python with PyYAML (`python3 -m venv .venv && .venv/bin/pip install pyyaml`);
  `install.sh` never ships it, so the package keeps its no-dependencies promise.
- **Repo scripts hold a bash 3.2 floor** — macOS ships it as `/bin/bash`. No `mapfile`,
  `declare -A`, or `${var^^}`. This is not style: `preflight.sh` used `mapfile`, so two
  checks received empty input and **printed a pass without ever running** for ten days.
  Hence the general rule now enforced across the gate — a check must fail hard when its
  input is empty, or when the tool it needs is absent. Green means "ran and found
  nothing", never "did not run".

**Upgrading from v1.5.0 → v1.6.0:** run `update.sh`. Nothing breaks — the new rules add
checks and steps, no existing note format changes. If your vault has no git remote, the
new sync step skips itself silently.

### v1.5.0 — 2026-07-22

- **`_obsidian_available()` now verifies *which* vault is open**, comparing
  `obsidian vault info=name` against `basename "$VAULT"` instead of only checking the
  exit code. Every CLI path is relative to the active vault, so a different vault
  switched on in the GUI silently redirected writes — exit 0, no warning. The expected
  name is derived from the vault path, never hardcoded.
- **`/brain-save` Step 0b no longer uses `obsidian property:set`** — it edits the
  `updated:` frontmatter field directly. `property:set` re-serializes the *entire*
  frontmatter: it strips quotes (`"1.4.3"` → `1.4.3`), expands inline lists to block
  form (`tags: [session]`), and reinterprets numeric-looking values (`007` → `7`, real
  data loss). `/brain-save` no longer needs the guard at all; `/brain-lint` keeps it
  for read-only queries.
- **Decision-note supersession is now two fields** — `status: superseded` plus
  `superseded-by: <file>`. The previous one-line `status: superseded-by: <file>` was
  invalid YAML (double colon = compact nested mapping), which made Obsidian unable to
  parse that note's frontmatter at all. `/brain-lint` Step 10 now flags the legacy form.

**Upgrading from v1.4.x → v1.5.0:** run `update.sh`. Existing notes using the one-line
`status: superseded-by:` form keep working as text but stay invisible to property
queries — split them into two fields (`/brain-lint` will point them out).

### v1.4.0 — 2026-07-20

- **`_PROJECT.md` no longer duplicates wiki content** — `Current state` (status/blockers
  only), `Последняя сессия` (now mandatory, capped at ~5 one-line entries), and the
  file's own `For future Claude` (bounded ~15-20 lines) all link to wiki/decision notes
  instead of restating their mechanism. Fixes a real drift found live: one project's
  `_PROJECT.md` had grown to 519 lines by repeating full session recaps that already
  existed in wiki notes.
- **`/brain-lint`**: new size/duplication checks for all three sections above — flags
  fire independent of the ~120-line threshold, catching the pattern earlier.
- Adopted semver (see `CLAUDE.md` Key rules) — this release is the first tagged under it.

**Upgrading from v1.3 → v1.4.0:**
```bash
# No vault migration needed — all changes are additive (new rules + lint checks).
bash update.sh
```

### v1.3 — 2026-06-23

- **Obsidian CLI integration** — optional enhancement when Obsidian 1.12.7+ is running with CLI enabled.
- **`_obsidian_available()` guard** — every CLI call is wrapped; system falls back to filesystem
  if Obsidian is not running, or if the open vault is not the one the command means.
- **`/brain-lint`**: Step 1 uses `obsidian orphans` when available; new Step 1b checks broken links (`obsidian unresolved`, `obsidian deadends`); Step 11 adds link validation for architecture-map; Result block reports `Broken links (CLI)`.
- **`/brain-save`**: Step 0b edits the `updated:` frontmatter field directly and uses no CLI at all
  (since v1.5.0 — `property:set` re-serialized the whole frontmatter and lost data).
- **`SKILL.md`**: new Principles rule — use `obsidian move` for renames to preserve [[backlinks]]; never rename via filesystem while Obsidian is running.
- **`/brain-init`**: CLAUDE.md template includes `### Obsidian CLI` section.

**Upgrading from v1.2 → v1.3:**
```bash
# No vault migration needed — all changes are additive.
bash update.sh
# To enable CLI: Obsidian → Settings → General → Command line interface
```

### v1.2 — 2026-06-09

- **architecture-map.md** — new file for code/mixed projects: route/module → file → data source → components. Read at session start; never scan the repo. `/brain-save` keeps it current. `/brain-lint` checks freshness.
- **Decision notes (ADR-lite)** — `wiki/decision-<slug>-because-<reason>.md`. Immutable records with Y-statement, alternatives, consequences. Superseded not rewritten. `/brain-save` creates them on trigger.
- **Critical thinking & warn clause** in all CLAUDE.md templates: no auto-flattery; one-line warning before destructive actions.
- **Tier navigation** in session start: no full vault or repository scan — index + grep.
- **`updated:` field** in `_PROJECT.md` frontmatter. Bumped by `/brain-save`. Used by `/brain-lint` stale detector (14-day threshold).
- **`/brain-lint` additions**: stale project detector, size check, decision consistency, architecture-map freshness.
- **`/brain-save` session log** sharpened: adds "What worked" and "Tech debt found, not fixed" sections.
- Decision notes flat in `wiki/` (removed `wiki/decisions/` subfolder convention).
- `brain-init` now asks for project type (code / content / config / mixed).

### v1.1 — 2026-06-08

**Vault path moved to `~/Workspace/` — fixes iCloud Drive conflict on macOS.**

- Default path: `~/Documents/second-brain-vault/` → `~/Workspace/second-brain-vault/`
- `install.sh` now creates `~/Workspace/` if absent
- Recommended code projects location: `~/Workspace/projects/` (not required)
- Cross-device path consistency: same on macOS and Linux

**Chat Skills:**
- `brain-onboard` — new Claude.ai skill: onboards any project from chat context
  into the Second Brain vault (generates CLAUDE.md, _PROJECT.md, taskboard.md)

### v1.0 — 2026-06-01

Initial release.

- 5 slash commands: `/brain-setup`, `/brain-init`, `/brain-save`, `/brain-ingest`, `/brain-lint`
- One vault, autonomous projects (each project is a self-contained root-level folder)
- AI-First note format: YAML frontmatter + `## For future Claude`
- Wikilinks rule: minimum 2 `[[links]]` per note for Obsidian graph
- `raw/` files treated as untrusted source material (prompt injection protection)
- Git-based sync across devices (no paid Obsidian Sync needed)

---

## Credits

- [Andrej Karpathy](https://x.com/karpathy) — LLM Knowledge Bases pattern
- [@alex_magnier](https://t.me/alex_magnier) — Claude Code + Obsidian guide
- [Eugeniu Ghelbur](https://github.com/eugeniughelbur/obsidian-second-brain) — AI-First vault, `## For future Claude` pattern

## License

MIT
