#!/usr/bin/env bash
# brain.sh — deterministic helpers for the second-brain commands.
#
# Why this file exists: everything here used to live as fenced code blocks inside
# SKILL.md and commands/*.md, where it looked like code but was never executed as
# code — not run, not tested, not even syntax-checked, only re-enacted by an LLM
# from memory. All four bugs in v1.4.3/v1.5.0 were in those blocks. A block also
# runs in the *session's* shell, which is zsh on macOS, where `[ a \< b ]` fails
# and unquoted word-splitting does not happen; this file has its own shebang and
# is always invoked as `bash .../brain.sh`, so its semantics are fixed.
#
# Scope rule: only what is deterministic belongs here. Judgement — what to write,
# which convention a project follows, whether a fact belongs in CLAUDE.md — stays
# in the prompts. See CLAUDE.md Block 2.
#
# bash 3.2 floor: macOS ships /bin/bash 3.2 and it is one of the two machines.
# No mapfile/readarray, no declare -A, no ${var^^}.
#
# Language: every message this file prints is English — the package is installed by
# people who may not read Russian, and the Russian documentation is separate
# (README_RU.md, WORKFLOW.md, ВТОРОЙ_МОЗГ_*.md). The Cyrillic that remains is NOT
# text: it is search patterns matching section names inside a user's vault
# ("Завершено", "В работе", "Статус", "Последняя сессия", "ЗАКРЫТО"). Translating
# those would stop the checks from seeing a Russian-language vault at all. Do not
# "finish the translation" here — add patterns for new languages instead.

set -u

usage() {
    cat <<'USAGE'
usage: brain.sh <command> [args]

  obsidian-available <vault>   exit 0 if the Obsidian GUI is up AND the active
                               vault is the one given; 1 otherwise, and the
                               reason on stderr (no CLI / not running / another
                               vault / no answer in 2 s). Never starts the app,
                               never blocks: every call is under timeout.
  vault-name                   print the active vault's name (empty if none).
  vault-sync <vault>           pull the vault before the first write.
                               exit 0 synced or skipped on purpose
                               exit 2 remote unreachable  -> warn, keep going
                               exit 3 rebase conflict     -> stop, write nothing
  stamp-field <file> <k> <v>   set one frontmatter key, touching that one line
                               and nothing else. Adds the key if absent.
  version                      print the installed version (from the VERSION file
                               written by install.sh/update.sh), or "unknown".
  archive <taskboard> [<archive>] --before <YYYY-MM-DD> [--apply]
                               move closed entries older than the date from the
                               taskboard's Done section into the archive note.
                               Dry-run unless --apply. Refuses on any imbalance.
                               The archive is optional: without it the one beside the
                               board is used, or `taskboard-archive.md` is created. A
                               name that would open a SECOND archive beside an existing
                               one is refused — one board, one record.
  backfill-dates <taskboard> [--apply]
                               give every undated closed entry the date of the first
                               commit that shows it closed. archive can only move dated
                               entries, so an undated Done section is a threshold no
                               amount of archiving can satisfy. Refuses outside git and
                               on entries it cannot tell apart. Dry-run unless --apply;
                               the rewrite must differ from the original by dates alone.
  sweep-closed <taskboard> [--apply]
                               move closed top-level items, with their bodies, from
                               the In progress section into Done — the section the
                               threshold keeps firing on and `archive` never touched.
                               A closed sub-item never moves alone: its text explains
                               the open parent above it. Dry-run unless --apply, and
                               the result must be a permutation of the input.
  catalog <vault> [--project <name>]
                               print a GENERATED index of the vault's notes. Without
                               --project: one line per project — notes, decisions, how
                               many are still in force, how many retired, newest date.
                               With --project: one line per note, newest first, carrying
                               each decision's state (accepted / superseded→<note> /
                               +corrected). Never stored, so it cannot drift out of sync
                               with the notes; borrowed from nf-content's catalog-records,
                               where the same index is maintained by hand and may.
  notes-for <vault> <path> [--project <name>]
                               what the vault knows about ONE file of code, asked before
                               changing it: every note naming <path> literally (as a
                               substring), one line each as standing<TAB>note, the
                               standing computed by the same code as catalog's.
                               sessions/, raw/ and archive-* are not searched — history
                               and sources, not knowledge. Nothing found is a none: line
                               on stdout, never empty output.
                               exit 0 found · 2 none · 1 could not search.
  map-check <vault> <project> <repo-dir> [--confirm]
                               is the architecture map still true of the code? Compares
                               the repository with the revision the map was last checked
                               against (key `checked-<repo>` in the map; on the first
                               run, the last commit before its updated: day). No code
                               changed: stamps the map, nothing to read. Code changed:
                               lists the changed files with the map lines naming them
                               and stamps nothing. --confirm records that those rows
                               were compared: updated: today, revision HEAD.
                               exit 0 stamped · 2 rows to compare · 1 cannot compare.
  connections-add <connections.md> <YYYY-MM-DD>
                               read one cross-project entry from stdin and insert it at
                               the TOP of the knowledge-transfers section. The address is
                               the point: Step 7 named the entry's format and not its
                               place, so sessions appended to the end of the file, which
                               sat inside a heading dated weeks earlier. Writes at once —
                               an append has nothing to preview, and a default no-op
                               would read as a recorded connection. Refuses an empty
                               entry, a missing section, a bad date and an exact
                               duplicate; verifies the count grew by exactly one.
  prose-budget <project dir | _PROJECT.md> [taskboard.md]
                               measure what /brain-lint measures, at the moment of
                               writing instead of a day later: the three prose sections
                               and the whole-file weight of _PROJECT.md, and the three
                               taskboard metrics (Done, the largest In progress block,
                               and the weight read above Backlog). Given the
                               project directory it finds both files itself; given one
                               file it names the taskboard it did NOT measure. A section
                               the file lacks is refused, never counted as a zero — zero
                               is inside every budget, so a wrong file read as healthy.
                               exit 0 within budget · 2 over · 1 could not measure.
  claude-md-audit <CLAUDE.md>  report what a project CLAUDE.md holds that expires: a
                               state section, a copy of the stack inventory, a heading
                               led by a date. Size is deliberately not measured — rules
                               grow legitimately. Takes the path, never guesses it.
                               exit 0 clean · 2 findings · 1 could not read the file.
  vault-language <vault>       print the working language recorded in the vault's
                               CRITICAL_FACTS.md, accepting every spelling the key has
                               had. Raw value, never normalised — a real answer may name
                               two languages for two purposes.
                               exit 0 answered · 1 no profile file · 2 key unanswered.
  local-conventions <vault> <project> [claude-md]
                               print the frontmatter KEYS this project uses beyond
                               the template (from its latest session log and decision
                               note) and any rule its CLAUDE.md states. Keys only —
                               values are a judgement per entry. Fails when it could
                               read none of the three, so silence cannot pass for
                               "this project has no local conventions".
  save-report <vault> <project>
                               print what this save actually left on disk — session log,
                               wiki notes, decision notes, version stamp, _PROJECT.md,
                               taskboard, map, index, connections, local keys — measured
                               against the vault's working tree, so a skipped step shows
                               up as MISSING instead of as a filled-in template line.
                               Run it AFTER the writes and BEFORE the commit.
                               It also prints, as context and never as a verdict, how
                               old the vault's last scope-less lint seal is, read from
                               00-system/lint-baseline.meta. That line carries no
                               threshold and cannot change the exit code: a project save
                               compares only its own project by design, so a neighbour's
                               regression is invisible here until someone runs --all.
                               exit 0 every owed step left a trace · 2 one did not
                               · 1 could not measure.
  commit-scope <vault> <project>
                               name every uncommitted path in the vault that belongs to
                               ANOTHER project, so the blanket `git add -A` that follows
                               cannot sweep a neighbouring session's work into this
                               commit without anyone saying so. It drops nothing and
                               stages nothing — a cross-project write is legitimate and
                               common, so the decision stays with the person.
                               It also names every commit already ahead of the upstream
                               that belongs to another project: the next push carries
                               those too. It pushes nothing and holds nothing.
                               Run it AFTER save-report and BEFORE the commit.
                               exit 0 nothing foreign · 2 foreign paths or unpushed
                               foreign commits, answer in words · 1 could not measure.
  lint-collect <vault> [--project P]
                               run every mechanical vault check and print each
                               finding as `key<TAB>detail` on stdout. Fails, never
                               prints a green, when its input is empty.
  lint-diff <baseline> [--scope P] [--seal] [--allow-empty]
                               read findings on stdin (one per line, `key<TAB>detail`),
                               print what is NEW and what is GONE against the baseline,
                               what got WORSE and BETTER while keeping its key, and how
                               many are unchanged. A magnitude is DECLARED per finding
                               type in LINT_COUNTED/LINT_UNCOUNTED, never inferred from
                               the detail: a counted detail opens with its number, and
                               so does an uncounted one whose number is days elapsed.
                               --scope limits the comparison AND the seal to one
                               project; out-of-scope findings are printed but neither
                               compared nor written back. --seal rewrites the baseline.
                               An empty stdin against a populated baseline is refused:
                               a broken producer and a clean vault look the same from
                               here. --allow-empty is the deliberate way through.
                               A seal WITHOUT --scope also records the run in
                               00-system/lint-baseline.meta (one line: date and finding
                               count). A scoped seal never touches it — that run compared
                               half a vault, and letting it stamp the record would make a
                               partial pass indistinguishable from a full one.
  release-check <vault>        answer gates 2 and 3 of the release rule by measuring them.
                               Gate 2 runs the lint against this vault and reads the
                               delta's EXIT STATUS, not its text — a refusal prints no
                               NEW line and would otherwise come out as "0 NEW".
                               Gate 3 identifies the code by the INSTALLED copy, never by
                               HEAD: a commit touching only preflight.sh or CLAUDE.md
                               ships nothing yet renames what is under test, and no stamp
                               in any vault could then match. The code is dated by the
                               last commit touching an installed path, an install that
                               differs from the repo gets its own verdict, and the witness
                               must be a session in ANOTHER project — the session that
                               writes the code saves into this one by construction, and
                               /brain-save names the log at save time, so timestamps alone
                               would pass it. Both gates were a protocol nothing checked:
                               on 2026-08-18 gate 3 was declared closed by the session that
                               had written the code. Not part of preflight.sh on purpose:
                               that stays repo-only and must run where no vault exists.
                               Run it from a CLONE of the package repository: the installed
                               copy has no git history and answers gate 3 with MISSING.
                               exit 0 both gates answered · 2 one is not met · 1 cannot read
  rename-project <vault> <old-project> <new-project> [--apply]
                               move a whole project folder and repoint everything that
                               names it: every link whose FIRST path component is the
                               project (bare, aliased, #heading, ^block, ![[embed]], any
                               extension), an alias equal to the old name, `project:` in
                               the first frontmatter block, a path written there as text
                               (`sources:`, `superseded-by:`, any key) when it names
                               something the project folder holds, and the lint baseline's
                               keys and detail paths. A mention that names nothing there —
                               `old/old`, a repository — is listed. Quotations in
                               inline code and fences are counted, never changed; raw/ is
                               moved, never opened; a heading that names the project is
                               listed for the session.
                               Dry run without --apply. Refuses a dirty tree on --apply,
                               an existing target, and a source without _PROJECT.md.
                               Never commits. exit 0 done · 1 refused · 3 something still
                               points at the old name after the write.
  rename <vault> <old-rel-path> <new-rel-path> [--apply]
                               rename a wiki note and repoint every link form to it —
                               bare, path-qualified, aliased, #heading, ^block, ![[embed]]
                               — and its name written as text in the first frontmatter
                               block (`superseded-by:`, `sources:`, any key but a label
                               such as `tags`). A note of the same name in another project
                               keeps its links; a mention that cannot be told apart is
                               listed, not guessed. A full path follows the note into a
                               new folder.
                               The Obsidian CLI is never used for this: it wrote settings
                               into the vault and let the GUI splice links into unrelated
                               sentences from a stale cache. Refuses a basename already
                               taken elsewhere in the vault. A pointer is repointed, a
                               QUOTATION is not — `wiki/name.md` in prose records what was
                               created that day — and the run prints how many quoted
                               mentions it left. Dry-run unless --apply.
USAGE
}

# ── shared helpers ───────────────────────────────────────────────────────────
# Hoisted to file scope 2026-09-09, when `save-report` needed to age a date too.
# It was nested inside `lint_collect` and therefore unreachable from anywhere else,
# and the alternative — a second date parser one function over — is the "two copies
# drift" class this package already records for thresholds and for CLAUDE.md.

# Portable: GNU date first, BSD date second. Neither -> empty.
# The BSD branch spells the time out. `date -j -f %Y-%m-%d` fills every field the
# format does not name from the CURRENT clock, so the same date parses one second
# later on every call while TODAY stays frozen at the top of the run: measured
# 2026-08-04 on Darwin, `2026-07-20` was 15 days old at the start of a full
# lint-collect and 14 days old by the time the loop reached it, and two projects
# sitting exactly on the 14-day threshold vanished from the output. Exit 0, stderr
# empty. GNU's `-d` means midnight, so the two implementations also disagreed by a
# day even without the drift — a key set that differs per machine is precisely the
# fake NEW/GONE the baseline exists to prevent.
_lc_epoch() {
    date -d "$1" +%s 2>/dev/null ||
        date -j -f "%Y-%m-%d %H:%M:%S" "$1 00:00:00" +%s 2>/dev/null || true
}

# ── release-check ────────────────────────────────────────────────────────────
# Gates 2 and 3 of the release rule were the only two nothing measured, and they are the
# two that decide a tag. Gate 1 (preflight) is a script; these were a protocol, kept in a
# person's head — and on 2026-08-18 gate 3 was declared closed by a session that had
# written the code it was judging, which is the one thing the rule forbids in so many words.
#
# It lives here and NOT in `preflight.sh` on purpose: the gate is repo-only and installs
# into a clean temporary $HOME, so it can run on a machine that has no vault, and a check
# that silently needs one would be a green meaning "did not run". This reads the vault; the
# release rule names both commands and their order.
#
# Gate 2 is EXECUTED rather than attested — collect and diff, right here, and report.
# Gate 3 is inferred from what a foreign session leaves behind: a session log dated after
# the commit under test, in a project stamped with that same version. Neither half is a
# judgement, so neither is left to memory.
release_check() {
    vault="${1:-}"
    [ -d "$vault" ] || { echo "release-check: no vault at '${vault:-}'" >&2; return 1; }
    repo=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)
    # `-e`, not `-d`: in a `git worktree` or a submodule `.git` is a FILE pointing at the
    # real git directory, and `-d` declared such a checkout to have no history at all.
    [ -e "$repo/.git" ] || repo=""
    rc_status=0

    # ── gate 2: the lint has actually been run on this vault, by running it ──
    rc_tmp="${TMPDIR:-/tmp}/brain-release.$$"
    if lint_collect "$vault" > "$rc_tmp" 2>/dev/null; then
        n_find=$(grep -c . "$rc_tmp" || true)
        base="$vault/00-system/lint-baseline.txt"
        if [ -f "$base" ]; then
            # The status is read, not just the text. `lint_diff` refuses on a corrupt
            # baseline and on an empty producer, and both refusals print no "NEW" line —
            # so parsing the output alone turns a refusal into "0 NEW", which is this
            # package's own headline defect appearing inside its release gate. Found
            # 2026-08-26, minutes after the baseline guard above was added: gate 2 said
            # `ok, 0 NEW` while a hand-run diff on the same vault said 3.
            delta=$(lint_diff "$base" < "$rc_tmp" 2>&1); rc_delta=$?
            n_new=$(printf '%s' "$delta" | sed -nE 's/^NEW since last lint \(([0-9]+)\).*/\1/p')
            # A finding that KEPT its key and grew is a regression too, and it is the one
            # the delta was blind to until 2026-08-26. Asking about NEW alone would let a
            # board go 184 -> 197 between two releases without a word.
            n_worse=$(printf '%s' "$delta" | sed -nE 's/^WORSE since last lint \(([0-9]+)\).*/\1/p')
            : "${n_new:=0}"; : "${n_worse:=0}"
            if [ "$rc_delta" -ne 0 ]; then
                echo "gate 2  MISSING   the delta could not be read — the baseline itself is the problem:"
                printf '%s\n' "$delta" | sed 's/^/          /'
                rc_status=2
            elif [ "$n_new" -eq 0 ] && [ "$n_worse" -eq 0 ]; then
                echo "gate 2  ok        lint run here: $n_find findings, nothing new and nothing worse"
            else
                echo "gate 2  ANSWER    lint run here: $n_find findings, $n_new NEW and $n_worse WORSE — say whether each is this release"
            fi
        else
            echo "gate 2  MISSING   no baseline at $base — a delta cannot be read, so nothing was ever sealed"
            rc_status=2
        fi
    else
        echo "gate 2  MISSING   lint-collect could not run against $vault"
        rc_status=2
    fi
    rm -f "$rc_tmp"

    # ── gate 3: a session other than the one that wrote the code has used it ──
    if [ -z "$repo" ]; then
        # The usual cause is not a broken setup but the wrong copy: the installed one under
        # ~/.claude/skills has no git history beside it, so it can never date the code it
        # is. Found 2026-11-17 — gate 3 read as red from there and ok from a clone. Name
        # the copy that ran and the copy that can answer, so the line is not read as a soak.
        echo "gate 3  MISSING   this copy has no git history beside it ($(cd "$(dirname "$0")" 2>/dev/null && pwd)) — run it from a clone of the package: bash <clone>/lib/brain.sh release-check <vault>"
        rm -f "$rc_tmp"; return 2
    fi
    # The code under test is what gets INSTALLED, never HEAD. A commit touching only
    # `preflight.sh` or `CLAUDE.md` changes nothing a session can run, yet `git describe
    # HEAD` renames the thing under judgement and no stamp in the vault can ever match it.
    # Measured 2026-08-26: HEAD read `v1.8.0-2-g4319071` (two non-shipping commits past the
    # tag), gate 3 reported MISSING, and the gate was in fact closed — the last shipping
    # commit was `39f859f` of 08-19 and three foreign projects had used it since. A false
    # red in the release gate is worse than none: it gets read as noise.
    #
    # Rejected, and worth writing down: recomputing VERSION from the shipping paths instead.
    # The `release: vX` commit itself ships nothing, so `describe` over shipping paths would
    # call v1.8.0's own code `v1.7.0-N-g39f859f` — the version would understate itself.
    code_when=$(git -C "$repo" log -1 --format=%cI -- SKILL.md commands lib install.sh update.sh 2>/dev/null)
    code_sha=$(git -C "$repo" log -1 --format=%h  -- SKILL.md commands lib install.sh update.sh 2>/dev/null)
    if [ -z "$code_when" ]; then
        echo "gate 3  MISSING   no commit touches the installed paths — nothing to judge"
        return 2
    fi
    code_min=$(printf '%s' "$code_when" | cut -c1-16)

    # The version is read from the INSTALLED copy, because that is what a session ran and
    # what `/brain-save` stamps into a project. Reading it here through brain_version()
    # would resolve against this script's own directory — the repo, which carries no
    # VERSION file — and answer "unknown" every time.
    inst_dir="$HOME/.claude/skills/second-brain"
    ver=""
    [ -r "$inst_dir/lib/VERSION" ] && ver=$(head -1 "$inst_dir/lib/VERSION")
    # `v1.0-dev` counts as unknown too: installers before v1.10.0 wrote it when there was no
    # git to ask, and matching stamps against it would confirm a soak on code nobody can name.
    if ! _version_known "$ver"; then
        echo "gate 3  ANSWER    the installed copy does not know its version ('${ver:-no VERSION file}'), so no stamp can be matched to this code"
        echo "          run ./update.sh from a git clone, then use the package from another project"
        return $rc_status
    fi
    # "The installed copy is not this code" and "nobody has used this code" are different
    # facts, and only the second is a red. Saying MISSING for the first would be a verdict
    # about the soak drawn from a fact about the machine.
    stale_files=""
    for f in SKILL.md lib/brain.sh; do
        cmp -s "$repo/$f" "$inst_dir/$f" || stale_files="$stale_files $f"
    done
    for f in "$repo"/commands/*.md; do
        [ -f "$f" ] || continue
        cmp -s "$f" "$HOME/.claude/commands/$(basename "$f")" || stale_files="$stale_files commands/$(basename "$f")"
    done
    if [ -n "$stale_files" ]; then
        echo "gate 3  ANSWER    the installed copy ($ver) is not this code — run ./update.sh first"
        echo "         differs:$stale_files"
        return $rc_status
    fi

    # A `-dirty` stamp means the working tree is ahead of every commit, so the commit time
    # bounds nothing and printing it as the code's age would be a true verdict carrying a
    # false premise. The stamp is what binds there — a project can only carry `-dirty` if a
    # session ran against exactly this uncommitted tree.
    code_note=""
    case "$ver" in
        *-dirty) code_note=" — the working tree is ahead of $code_sha, so the stamp binds, not the date" ;;
    esac

    # A session that counts, on three conditions at once:
    #   * it belongs to ANOTHER project. The session that writes the code saves into this
    #     package's own project by construction — the project is decided by the repository
    #     being worked in. Measured 2026-08-18: `b9e18a3` at 11:03:04 and this project's
    #     `2026-08-18_1111_session.md` eight minutes later, which is the very session that
    #     declared the gate closed on its own code.
    #   * its log is stamped LATER than the commit. The log file is created by /brain-save,
    #     i.e. at save time, so "later than the commit" alone would have passed that same
    #     08-18 author — it is the project that separates them, and the time only closes
    #     the cheap hole of a foreign save that happened earlier the same day.
    #   * its project carries this version. A log alone says a session happened; the stamp
    #     says it happened ON THIS CODE.
    # Four logs of 350 carry no HHMM (June-July, two of them lint runs): time unknown reads
    # as 00:00, so such a log counts only on a strictly later day.
    own=$(basename "$repo")
    witnesses=""
    while IFS= read -r pm <&3; do
        [ -n "$pm" ] || continue
        pdir=$(dirname "$pm")
        prel=${pdir#"$vault"/}
        [ "$prel" != "$own" ] || continue
        pver=$(sed -nE 's/^brain-version:[[:space:]]*"?([^"]*)"?[[:space:]]*$/\1/p' "$pm" | head -1)
        [ "$pver" = "$ver" ] || continue
        while IFS= read -r log <&4; do
            [ -n "$log" ] || continue
            lbase=$(basename "$log")
            lday=$(printf '%s' "$lbase" | cut -c1-10)
            case "$lday" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) : ;; *) continue ;; esac
            lhm=$(printf '%s' "$lbase" | sed -nE 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}_([0-9]{2})([0-9]{2})_.*/\1:\2/p')
            [ -n "$lhm" ] || lhm="00:00"
            if [ "${lday}T${lhm}" \> "$code_min" ]; then
                witnesses="${witnesses}  ${prel}/${lbase}"$'\n'
            fi
        done 4<<EOF4
$(find "$pdir/sessions" -name '*_session.md' 2>/dev/null | LC_ALL=C sort)
EOF4
    done 3<<EOF3
$(find "$vault" -name '_PROJECT.md' -not -path '*/.git/*' 2>/dev/null | LC_ALL=C sort)
EOF3
    if [ -n "$witnesses" ]; then
        echo "gate 3  ok        $ver ($code_sha, $code_min)$code_note has been used by a session in another project:"
        printf '%s' "$witnesses"
    else
        echo "gate 3  MISSING   no session in another project, stamped $ver, saved after $code_sha ($code_min)$code_note"
        echo "          the soak is not a waiting period, it is evidence — use the package, then re-run"
        rc_status=2
    fi
    return $rc_status
}

# ── lint-diff ────────────────────────────────────────────────────────────────
# Measured 2026-08-03: a full YAML pass over 646 frontmatter blocks takes 0.19s and
# the ambiguous-link sweep 0.1s — the machine half of a lint costs nothing, so
# there is nothing to save by scanning fewer files. What actually costs is the
# session re-reading and re-judging every finding, including the ones parked since
# July. So the incremental part belongs here: run every check in full, then show
# only the delta against the previous run.
#
# This is also what separates a one-off debt payment from routine upkeep — the two
# were indistinguishable before, which made a whole day's cost look like today's tax.
#
# A finding is `key<TAB>detail`: the key is stable (type + object) and is what gets
# compared; the detail may carry changing numbers and is only displayed. Putting a
# number in the key would report a known problem as new every time it moves.
lint_diff() {
    base=""; seal=""; allow_empty=""; scope=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --seal)        seal="--seal" ;;
            --allow-empty) allow_empty=1 ;;
            --scope)       shift; scope="${1:-}"
                           [ -n "$scope" ] || { echo "lint-diff: --scope needs a project" >&2; return 64; } ;;
            -*)            echo "lint-diff: unknown option '$1'" >&2; return 64 ;;
            *)             if [ -n "$base" ]; then
                               echo "lint-diff: one baseline path, got a second: '$1'" >&2; return 64
                           fi
                           base="$1" ;;
        esac
        shift
    done
    [ -n "$base" ] || { echo "lint-diff: need a baseline path" >&2; return 1; }
    # A BASELINE PATH, and the wrong kind of thing is refused rather than read as a
    # first run. `[ ! -f "$base" ]` below is true for a directory too, so passing the
    # vault — which every OTHER subcommand takes, and which is therefore the natural
    # mistake — printed "no baseline at <vault>", declared all findings NEW and exited
    # 0; with --seal, `cp` then dropped a file named after the temporary into the
    # directory, i.e. an untracked `brain-lint-cur.NNNN` in the vault root that the
    # next `git add -A` from /brain-save would commit. Both halves are this package's
    # headline shape: a failure indistinguishable from success, and it was found
    # 2026-09-04 on the first natural attempt at the call. "There is no baseline yet"
    # is a legitimate state; "you handed me a directory" is not, and only a
    # non-existent path can mean the first. Same refusal `vault-sync` already makes.
    if [ -e "$base" ] && [ ! -f "$base" ]; then
        echo "lint-diff: '$base' is not a regular file — it takes the BASELINE path," >&2
        echo "  not the vault: \$VAULT/00-system/lint-baseline.txt" >&2
        return 2
    fi
    base_dir=$(dirname "$base")
    if [ ! -d "$base_dir" ]; then
        echo "lint-diff: no directory '$base_dir' to hold a baseline at '$base'" >&2
        return 2
    fi

    cur="${TMPDIR:-/tmp}/brain-lint-cur.$$"
    cat > "$cur"
    # Keys must be unique: type plus object. Two different objects sharing one key
    # ("stale-draft" for three separate files) collapse into one, and fixing one of
    # them is invisible to the diff because the key stays put. Caught on the very
    # first live baseline, where the type had been written without the object.
    #
    # Both inputs are checked, not just stdin. Until 2026-08-26 only stdin was, and the
    # baseline was the input that could actually go bad on its own: a scoped `--seal`
    # wrote out-of-scope CURRENT findings next to the baseline's own line for the same
    # key (see the seal branch below), so the file grew a second line per key whose
    # detail had moved. Measured that day in the live vault — two `scope-note:lifecycle-docs`
    # lines. Nothing noticed, because `cut_keys` runs `sort -u` and a duplicate key
    # collapses there silently: the comparison stays correct while the file rots.
    _dup_keys() { cut -f1 "$1" | LC_ALL=C sort | uniq -d; }
    dup=$(_dup_keys "$cur")
    if [ -n "$dup" ]; then
        echo "lint-diff: keys are not unique — add the object to the key:" >&2
        printf '%s\n' "$dup" | sed 's/^/  /' >&2
        rm -f "$cur"; return 1
    fi
    if [ -f "$base" ]; then
        dup=$(_dup_keys "$base")
        if [ -n "$dup" ]; then
            echo "lint-diff: the baseline holds the same key twice — it cannot be compared:" >&2
            printf '%s\n' "$dup" | sed 's/^/  /' >&2
            echo "  Delete the stale line by hand; a key names one object, so one line is right." >&2
            rm -f "$cur"; return 1
        fi
    fi

    # An empty stdin against a POPULATED baseline is the dangerous case, and it was
    # unguarded until 2026-08-19: every finding was reported GONE, exit 0, and --seal
    # wrote a zero-byte baseline into the vault — so the next run on any machine reports
    # the lot as NEW. That is exactly the fabricated delta the baseline exists to prevent,
    # produced by the baseline's own tool. Measured: `lint-collect /nonexistent | lint-diff
    # base --seal` emptied a 3-key baseline and returned 0, because the collector's
    # non-zero exit is invisible here (this file runs under `set -u`, NOT `pipefail` — a
    # pipeline reports its LAST command). "The producer broke" and "the vault went clean"
    # are the same observation from inside, so the tie is broken by refusing and saying so.
    if [ ! -s "$cur" ] && [ -s "$base" ] && [ -z "$allow_empty" ]; then
        echo "lint-diff: no findings on stdin, but the baseline holds $(grep -c . "$base")" >&2
        echo "  A broken producer and a vault that went clean are indistinguishable here." >&2
        echo "  Check the collector's exit code first. When the vault really is clean," >&2
        echo "  pass --allow-empty; only then will --seal empty the baseline." >&2
        rm -f "$cur"; return 1
    fi
    if [ ! -s "$cur" ] && [ ! -f "$base" ]; then
        # No findings and no baseline is a legitimate first clean run, but an empty
        # stdin usually means the caller's pipeline broke. Say which one it is.
        echo "lint-diff: no findings on stdin and no baseline yet — nothing to compare"
        [ "$seal" = "--seal" ] && : > "$base"
        rm -f "$cur"; return 0
    fi
    if [ ! -f "$base" ]; then
        echo "lint-diff: no baseline at $base — treating all $(grep -c . "$cur") findings as new"
        sed 's/^/  NEW  /' "$cur"
        # Sorted, like the other two writers. This branch was the third one and was still
        # `cp` after the seal block was fixed on 2026-09-04 — a file with three writers
        # needs all three checked, and the check that caught it was written expecting one.
        [ "$seal" = "--seal" ] && LC_ALL=C sort -u "$cur" > "$base"
        rm -f "$cur"; return 0
    fi

    # LC_ALL=C on every sort that feeds comm, and on comm itself. Collation is
    # locale-dependent: measured 2026-08-04, the C locale orders `Note-Alone.md` before
    # `note-alone.md` while en_US.UTF-8 orders them the other way, and `comm` requires
    # both inputs ordered the same way. Pinning makes the order a property of the code
    # rather than of whichever machine happens to run it.
    #
    # What this comment claimed until 2026-08-04 and what measuring it showed:
    #   - claimed: an unpinned run reports the SAME key as both NEW and GONE.
    #     Not reproducible on Arch (glibc 2.4x, coreutils 9.11): `sort` and `comm` read
    #     one environment, so they agree, and glibc's collation has a codepoint tiebreak
    #     that keeps `sort -u` from collapsing keys distinct only in punctuation or case.
    #     Whether BSD `sort`/`comm` behave differently is untested — see the taskboard.
    #   - claimed: exporting LC_ALL=C globally would blind the Cyrillic patterns.
    #     Measured false in the dangerous direction. Literal patterns (`Статус`,
    #     `Завершено`) match fine under C — they are byte sequences. The character
    #     CLASS `[А-Яа-яЁё]` does not stop matching either; under C it degrades into a
    #     byte range that matches ANY non-ASCII, so `café` reads as Cyrillic.
    # So the pinning stays — it costs nothing and removes a machine-dependent property
    # from a cross-machine comparison — but it is defence, not a repair of a measured
    # break. Still not exported globally: over-matching classes are the reason now.
    # Anything asserting an equivalent of `[А-Яа-яЁё]` must state the locale it needs
    # instead of assuming one; preflight self-tests exactly that before using the class.
    # ── scope ────────────────────────────────────────────────────────────────
    # The baseline is ONE file for the whole vault while a lint run is scoped to a project
    # by default. Until 2026-08-19 the two were compared regardless: a scoped run reported
    # every other project's finding as GONE — which the report glosses as "fixed, confirm it
    # was deliberate" — and `--seal` then erased them from a file that is committed to the
    # vault and read on every machine, so the next full run reported the lot as NEW. The
    # command manufactured, by its own documented default, exactly the fabricated delta it
    # exists to expose.
    #
    # So a scope splits BOTH sides. Baseline lines outside the scope are carried through a
    # seal untouched; current findings outside it are named and not compared — a scoped run
    # legitimately produces some, because two sweeps stay vault-wide by design, and silently
    # counting them as NEW would be the same fabrication in the other direction.
    #
    # Attribution is by prefix against the scope given, not by parsing the key: the object
    # is `demo`, `_arch/dimarch`, `goprofi-voronka/wiki/note.md` — one, two or many segments
    # — and "does it start with P, at a segment boundary" needs no grammar for any of them.
    base_cmp="$base"
    if [ -n "$scope" ]; then
        base_in="${TMPDIR:-/tmp}/brain-lint-basein.$$"
        base_out="${TMPDIR:-/tmp}/brain-lint-baseout.$$"
        cur_out="${TMPDIR:-/tmp}/brain-lint-curout.$$"
        cur_in="${TMPDIR:-/tmp}/brain-lint-curin.$$"
        : > "$base_in"; : > "$base_out"; : > "$cur_in"; : > "$cur_out"
        _scope_split() {
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                obj=${line%%	*}; obj=${obj#*:}
                case "$obj" in
                    "$scope"|"$scope"/*) printf '%s\n' "$line" >> "$2" ;;
                    *)                   printf '%s\n' "$line" >> "$3" ;;
                esac
            done < "$1"
        }
        _scope_split "$base" "$base_in" "$base_out"
        _scope_split "$cur"  "$cur_in"  "$cur_out"
        n_out=$(grep -c . "$cur_out" || true)
        if [ "$n_out" -gt 0 ]; then
            echo "outside the scope '$scope', reported but not compared ($n_out):"
            cut -f1 "$cur_out" | sed 's/^/  · /'
        fi
        mv "$cur_in" "$cur"
        base_cmp="$base_in"
    fi

    cut_keys() { cut -f1 "$1" | LC_ALL=C sort -u; }
    new_keys="${TMPDIR:-/tmp}/brain-lint-new.$$"
    gone_keys="${TMPDIR:-/tmp}/brain-lint-gone.$$"
    LC_ALL=C comm -23 <(cut_keys "$cur") <(cut_keys "$base_cmp") > "$new_keys"
    LC_ALL=C comm -13 <(cut_keys "$cur") <(cut_keys "$base_cmp") > "$gone_keys"

    n_new=$(grep -c . "$new_keys"); n_gone=$(grep -c . "$gone_keys")
    n_same=$(( $(cut_keys "$cur" | grep -c .) - n_new ))

    # A key present on both sides can still have moved. Only types declared in
    # LINT_COUNTED are read this way, and only their LEADING integer — see the
    # declaration for why the trait cannot be inferred from the detail.
    moved="${TMPDIR:-/tmp}/brain-lint-moved.$$"
    awk -F'\t' -v counted=" $LINT_COUNTED " '
        NR == FNR { was[$1] = $2; next }
        ($1 in was) {
            t = $1; sub(/:.*/, "", t)
            if (index(counted, " " t " ") == 0) next
            a = was[$1]; b = $2
            if (a !~ /^[0-9]+/ || b !~ /^[0-9]+/) next
            if (b + 0 > a + 0)      printf "worse\t%s\t%s\t%s\n",  $1, a + 0, b + 0
            else if (b + 0 < a + 0) printf "better\t%s\t%s\t%s\n", $1, a + 0, b + 0
        }' "$base_cmp" "$cur" > "$moved"
    n_worse=$(grep -c '^worse' "$moved" || true)
    n_better=$(grep -c '^better' "$moved" || true)
    n_same=$(( n_same - n_worse - n_better ))

    if [ "$n_new" -gt 0 ]; then
        echo "NEW since last lint ($n_new):"
        while read -r k; do
            [ -n "$k" ] || continue
            awk -F'\t' -v k="$k" '$1 == k { print "  + " $1 (NF > 1 ? " — " $2 : "") }' "$cur"
        done < "$new_keys"
    fi
    if [ "$n_worse" -gt 0 ]; then
        echo "WORSE since last lint ($n_worse) — same finding, bigger:"
        awk -F'\t' '$1 == "worse" { printf "  ^ %s — %s -> %s\n", $2, $3, $4 }' "$moved"
    fi
    if [ "$n_gone" -gt 0 ]; then
        echo "GONE since last lint ($n_gone):"
        sed 's/^/  - /' "$gone_keys"
    fi
    if [ "$n_better" -gt 0 ]; then
        echo "BETTER since last lint ($n_better):"
        awk -F'\t' '$1 == "better" { printf "  v %s — %s -> %s\n", $2, $3, $4 }' "$moved"
    fi
    echo "known and unchanged: $n_same (parked debt, not this session's regression)"

    if [ "$seal" = "--seal" ]; then
        if [ -n "$scope" ]; then
            # In-scope lines are replaced; out-of-scope lines are carried through from the
            # BASELINE, verbatim. `$cur_out` must never appear here — those are the current
            # findings this run printed as "reported but not compared", and sealing them
            # would record another project's state as known debt on the strength of a run
            # that deliberately looked away from it. Measured 2026-08-26: a scoped seal on
            # `alpha` wrote `beta 99 open items` beside the baseline's `beta 10`, giving two
            # lines for one key, and the live vault already carried such a pair. Worse than
            # the duplicate: B's regression becomes parked debt on every machine, and the
            # only run that could have caught it is the one that sealed it.
            cat "$cur" "$base_out" | LC_ALL=C sort -u > "$base"
            echo "baseline updated: $base ($(grep -c . "$cur") in scope, $(grep -c . "$base_out" || true) carried over, $(grep -c . "$cur_out" || true) left uncompared)"
        else
            # Sorted, exactly as the scoped branch above writes it. Until 2026-09-04 this
            # was `cp`, i.e. the collector's emission order, so the two seal paths
            # disagreed about the file's order and every alternation between `--all` and
            # `--scope` rewrote the WHOLE shared baseline. Seen on the 09-02 reseal: three
            # lines had really changed and the diff moved a dozen. That is noise in the one
            # file whose entire job is to make a small delta legible, and it maximises the
            # chance of a conflict in a file every machine edits — the failure the
            # sync-before-write rule exists to prevent. The comparison never cared (it
            # sorts both sides), so nothing was wrong with the delta; the FILE was rotting.
            LC_ALL=C sort -u "$cur" > "$base"
            echo "baseline updated: $base"
            # The scope-less seal is the ONLY writer of the run record, and the scoped
            # branch above deliberately leaves it alone: that run compared half a vault,
            # so letting it stamp "recorded" would make a partial pass look like a full
            # one — the same defect as sealing out-of-scope findings, one file over.
            #
            # Why a record at all, measured 2026-09-04: the baseline carried 29 lines of
            # findings and ZERO metadata, so "when was the last full pass" had to be
            # answered by archaeology — the git history of the file plus a reading of
            # which projects each commit touched. A one-off investigation, not a query.
            # What it costs to not know: gaps between full passes of 2, 3, 4, 3, 6, 1 and
            # 12 days, and a cross-project defect lives exactly that long. Measured again
            # 2026-09-09, five days after the previous full pass: one NEW finding and
            # three that had grown, one of them 28 -> 164, seen by nobody in between.
            #
            # ⚠️ It is PRINTED, never judged. An age threshold here would be one more
            # always-firing signal in a project that has already cut the summed prose
            # budget, the taskboard total, `stale-project`'s calendar, the Done counter's
            # unreachable advice and a map stamp that fired by construction — and the item
            # that asked for this record said so in the same breath. No ordinal here on
            # purpose: a running tally in prose goes stale, see CLAUDE.md Block 2.
            #
            # The record names what this command can actually verify. Findings arrive on
            # stdin, so the absence of `--scope` says the COMPARISON covered everything,
            # not that the collector did: a project-scoped collect piped into an unscoped
            # diff would report the rest of the vault GONE, loudly, but nothing here can
            # see the producer's arguments. So the line says "scope-less seal", which is
            # the fact, rather than "full vault scan", which would be an inference.
            #
            # Its address comes from the baseline's own directory, never from an argument.
            # A record addressed by the caller gets a new record on every spelling — one
            # board grew THREE archives that way before `archive` derived the path, and
            # `connections-add` exists for the same reason.
            meta="$(dirname "$base")/lint-baseline.meta"
            printf 'full-seal\t%s\t%s\n' "$(date +%Y-%m-%d)" "$(grep -c . "$base" || true)" > "$meta"
            echo "run recorded: $meta"
        fi
    fi
    [ -n "$scope" ] && rm -f "$base_in" "$base_out" "$cur_out"
    rm -f "$cur" "$new_keys" "$gone_keys" "$moved"
}

# ── archive ──────────────────────────────────────────────────────────────────
# Moving Done entries used to mean the model reading several hundred lines and
# retyping them almost verbatim — measured 2026-07-22, it ate most of a session,
# and the first attempt silently duplicated three entries. Cutting text is not a
# language task: the model picks the boundary (a date), the script moves the
# bytes. Nothing is summarised, reworded or dropped here by design.
#
# An entry starts at `- [x] YYYY-MM-DD` or `- ✅ YYYY-MM-DD` and continues through
# every following line until the next such marker — both forms exist across
# projects, and a counter that knows only one reports zero for the other.
archive_done() {
    tb="${1:-}"; ar="${2:-}"; before="${3:-}"; apply="${4:-}"
    [ -f "$tb" ] || { echo "archive: no taskboard at '${tb:-}'" >&2; return 1; }
    tb_dir=$(cd "$(dirname "$tb")" && pwd) || return 1

    # One board, one archive. The name was a plain argument and nothing else, so every run
    # that spelled it differently opened its own file. Measured in a live project 2026-08-29:
    # ONE board had grown THREE archives — 92, 22 and 8 entries — each carrying the same
    # header, none of them saying it was not the only one, and the next run would have made a
    # fourth. They were merged by hand, and that board's header now warns the reader not to
    # pass another name: a workaround paid for in manual labour, which is the shape of a
    # defect this package fixes in code and not in prose.
    #
    # Existing archives are found by the header this command writes, never by the filename:
    # a note merely called "archive" is then not mistaken for one, and one that was renamed
    # still counts. `grep -l` ends the pipeline here on purpose — `-q` would exit at the
    # first match and signal `find`.
    existing=$(find "$tb_dir" -maxdepth 1 -type f -name "*.md" \
                    -exec grep -l "Moved out of the taskboard by" {} + 2>/dev/null | LC_ALL=C sort)
    n_ex=$(printf '%s' "$existing" | grep -c . || true)
    if [ -z "$ar" ]; then
        if [ "$n_ex" -gt 1 ]; then
            echo "archive: this board already has $n_ex archives — merge them by hand first, then name the survivor:" >&2
            printf '%s\n' "$existing" | sed 's|^|  |' >&2
            return 1
        elif [ "$n_ex" -eq 1 ]; then
            ar="$existing"
        else
            ar="$tb_dir/taskboard-archive.md"
        fi
        echo "archive: archive note $ar"
    elif [ ! -f "$ar" ] && [ "$n_ex" -gt 0 ]; then
        echo "archive: '$ar' does not exist and this board already has an archive — a second one splits the record:" >&2
        printf '%s\n' "$existing" | sed 's|^|  |' >&2
        echo "  pass that path, or no path at all and it is used automatically" >&2
        return 1
    elif [ "$n_ex" -gt 1 ]; then
        # Named explicitly and it exists, so the caller means it — but say what else is there
        # rather than let one board's record stay split without a word.
        echo "archive: note — this board has $n_ex archives; writing only to $ar"
    fi
    # The archive note is CREATED when it does not exist, under --apply. Refusing was a
    # dead end: nothing in the package ever created one — not /brain-init, not install.sh —
    # and no prompt named its path, so the remedy prescribed for `taskboard-done` failed on
    # its first use in every project, with a message naming a file the user had no way to
    # know they were supposed to make. Measured 2026-08-19. A dry run says it would create
    # rather than creating, so the default stays a no-op.
    if [ ! -f "$ar" ]; then
        case "$ar" in
            "") echo "archive: need an archive-note path as the second argument" >&2; return 1 ;;
        esac
        if [ "$apply" = "--apply" ]; then
            [ -d "$(dirname "$ar")" ] || { echo "archive: no directory for '$ar'" >&2; return 1; }
            printf '# Archive — closed tasks\n\nMoved out of the taskboard by `brain.sh archive`.\nThe taskboard keeps what is open; this file keeps what is done and dated.\n' > "$ar" ||
                { echo "archive: could not create '$ar'" >&2; return 1; }
            echo "archive: created $ar"
        else
            echo "archive: $ar does not exist yet — --apply would create it"
        fi
    fi
    case "$before" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) : ;;
        *) echo "archive: --before needs YYYY-MM-DD, got '${before:-}'" >&2; return 1 ;;
    esac

    work="${TMPDIR:-/tmp}/brain-archive.$$"
    mkdir -p "$work" || return 1
    awk -v before="$before" -v w="$work" '
        BEGIN { part = "head" }
        # Section boundaries: Done starts at its heading, ends at the next ## heading.
        /^## / {
            if (part == "done") { part = "tail" }
            else if ($0 ~ /^## (Done|Завершено)/) { print > (w "/head"); part = "done"; next }
        }
        part != "done" { print > (w "/" part); next }
        {
            # A `###` sub-heading inside Done belongs to the BOARD, not to the entry above
            # it. Until 2026-08-19 it fell through to `dest` and travelled with whichever
            # entry came before: a fixture with `### July` / two July entries / `### August`
            # / two August entries archived `### August` into the archive note, leaving the
            # August entries under `### July` — the board then asserting that August work
            # closed in July, and the archive note ending on a heading with nothing under it.
            # Both balance checks passed by construction: no entry and no line was lost,
            # they were merely filed under a heading that now lies. `sweep-closed` states
            # the rule for its own direction ("a heading is not moved — only items are");
            # `archive` moved them, into a different file.
            # The heading and any prose following it stay in the board. An entry under it
            # still moves when it is due — only the heading stops travelling.
            if ($0 ~ /^###+[[:space:]]/) {
                print > (w "/kept"); dest = "kept"; cur_undated = 0; next
            }
            # New entry? `- [x] 2026-08-03` / `- ✅ 2026-08-03`, at column 0 only.
            # An INDENTED closed item is a sub-item of the entry above it, not an entry:
            # it is one line of the body of that entry and must travel with it. Anchoring this
            # at ^[[:space:]]* instead tore parents from their children — measured
            # 2026-08-04 on a fixture, `--apply` moved a dated parent into the archive
            # note and left its two closed sub-items behind in Done, orphaned and
            # meaningless. Silently: exit 0, and the balance check below agreed, because
            # it counted the same wrong population (2 moved + 2 kept = 4).
            # Continuation lines fall through to `dest` below, which is what makes the
            # sub-items follow their parent once they stop being counted as entries.
            if ($0 ~ /^-[[:space:]]*(\[x\]|✅)/) {
                entry++                       # a new entry begins; body lines follow
                d = ""
                if (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/))
                    d = substr($0, RSTART, RLENGTH)
                # No date -> keep. Never move what we cannot date.
                dest = (d != "" && d < before) ? "moved" : "kept"
                n[dest]++
                # Three states, three different words — see the note above the function.
                # `undatable` is the one that used to be silent: the entry carries no date
                # in its head, but its BODY does, so "nothing to archive" was read as
                # "nothing is due" when it meant "I am not looking where the date is".
                if (d == "") { undated_head++; body_date = 0; cur_undated = 1 }
                else         { cur_undated = 0 }
                next_is_body = 1
            }
            # A body line of an entry whose head carried no date: remember that a date
            # exists down here, but never USE it — measured 2026-08-16 on the goprofi
            # taskboard as of 08-07, body dates mean several different things
            # ("Исправлено 07.08" is a closing date, "(заведено 2026-07-31)" is not,
            # "со сроком 2026-08-02" is a deadline). Moving by them would archive
            # entries by the wrong date, silently.
            if (cur_undated && $0 !~ /^-[[:space:]]*(\[x\]|✅)/ &&
                $0 ~ /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]|[0-9][0-9]?\.[0-9][0-9]/) {
                if (!body_date) { body_date = 1; undatable++ }
            }
            if (dest == "") { print > (w "/head"); next }   # prose before the first entry
            print > (w "/" dest)
        }
        END {
            print n["moved"] + 0 > (w "/n_moved")
            print n["kept"]  + 0 > (w "/n_kept")
            print undated_head + 0 > (w "/n_undated")
            print undatable + 0 > (w "/n_undatable")
        }
    ' "$tb" || { rm -rf "$work"; return 1; }

    for f in head kept moved tail n_moved n_kept; do : > "$work/$f.z"; done
    for f in head kept moved tail; do [ -f "$work/$f" ] || : > "$work/$f"; done
    n_moved=$(cat "$work/n_moved" 2>/dev/null || echo 0)
    n_kept=$(cat "$work/n_kept" 2>/dev/null || echo 0)
    n_undated=$(cat "$work/n_undated" 2>/dev/null || echo 0)
    n_undatable=$(cat "$work/n_undatable" 2>/dev/null || echo 0)

    # Balance check before touching anything. The first hand-rolled archiving in
    # this repo duplicated three entries; a count that does not add up means stop.
    # Count inside the Done section only, by a separate pass: closed items also
    # appear under In progress (sub-items of an open task), and counting the whole
    # file compares two different populations — which is exactly what the first
    # version of this check did, and it refused on a perfectly good taskboard.
    # Same anchor as the splitter above, deliberately: a balance check that counts a
    # different population than the thing it is balancing cannot detect anything.
    total_before=$(awk '
        /^## / { done_sec = ($0 ~ /^## (Done|Завершено)/); next }
        done_sec && /^-[[:space:]]*(\[x\]|✅)/ { n++ }
        END { print n + 0 }
    ' "$tb")
    if [ "$((n_moved + n_kept))" -ne "$total_before" ]; then
        echo "archive: refused — $n_moved moved + $n_kept kept != $total_before in file" >&2
        rm -rf "$work"; return 1
    fi

    echo "archive: $n_moved entries older than $before, $n_kept stay (of $total_before)"
    # Say which of the three states the untouched entries are in. "0 moved" used to be
    # the whole message, and it reads as "nothing is due for archiving" when it can also
    # mean "36 entries are due and I cannot see their dates" — a green answering a
    # different question than the one asked, which is this package's headline defect
    # class. Measured 2026-08-16 on goprofi's taskboard as of 08-07: 5 entries dated in
    # the head, 31 dated only in the body, 1 with no date at all.
    if [ "$n_undated" -gt 0 ]; then
        if [ "$n_undatable" -gt 0 ]; then
            echo "archive: $n_undatable of them carry a date in the BODY, not in the entry line —"
            echo "archive:   not moved on purpose: a body date may be when the task was opened or due,"
            echo "archive:   not when it closed. Recover the real ones with: brain.sh backfill-dates $tb"
        fi
        no_date=$((n_undated - n_undatable))
        [ "$no_date" -gt 0 ] &&
            echo "archive: $no_date carry no date anywhere — date them by hand or with backfill-dates"
    fi
    if [ "$apply" != "--apply" ]; then
        echo "archive: dry-run, nothing written (pass --apply)"
        rm -rf "$work"; return 0
    fi
    if [ "$n_moved" -eq 0 ]; then
        echo "archive: nothing to move"; rm -rf "$work"; return 0
    fi

    cp "$tb" "$work/tb.bak"; cp "$ar" "$work/ar.bak"
    cat "$work/head" "$work/kept" "$work/tail" > "$work/tb.new" || { rm -rf "$work"; return 1; }
    { cat "$ar"; echo; cat "$work/moved"; } > "$work/ar.new" || { rm -rf "$work"; return 1; }

    # Every moved line must exist in the new archive, and the taskboard must have
    # shrunk by exactly what the archive gained.
    moved_lines=$(grep -c . "$work/moved")
    tb_before=$(grep -c . "$tb"); ar_before=$(grep -c . "$ar")
    tb_after=$(grep -c . "$work/tb.new"); ar_after=$(grep -c . "$work/ar.new")
    if [ "$((tb_before - tb_after))" -ne "$moved_lines" ] ||
       [ "$((ar_after - ar_before))" -ne "$moved_lines" ]; then
        echo "archive: refused — line balance off (taskboard -$((tb_before - tb_after)), archive +$((ar_after - ar_before)), moved $moved_lines)" >&2
        rm -rf "$work"; return 1
    fi

    mv "$work/tb.new" "$tb" && mv "$work/ar.new" "$ar"
    echo "archive: moved $n_moved entries ($moved_lines lines) into $(basename "$ar")"
    rm -rf "$work"
}

# ── backfill-dates ───────────────────────────────────────────────────────────
# Recover the closing date of a Done entry from the file's own git history: the date of
# the FIRST commit in which that entry appears closed. `archive` moves dated entries and
# refuses undated ones, so an undated backlog makes the Done threshold unsatisfiable by
# any amount of running `archive` — a permanent violation rather than a standard, which
# this project classifies as a defect in the rule, not in the board.
#
# Why git and not the text: measured 2026-08-16 on the goprofi taskboard as of 08-07,
# 31 of 37 entries carried a date ONLY in the body, and those dates mean different
# things — "Исправлено 07.08" is a closing date, "(заведено 2026-07-31)" is an opening
# one, "со сроком 2026-08-02" is a deadline. Reading them would date entries wrongly and
# silently. The first commit that shows the entry closed is not an opinion.
#
# What the date means, stated because it is not quite "when the work finished": it is
# when the closure was first COMMITTED under the entry's current wording. Re-wording an
# entry after closing it moves its key, so the date found is that of the re-wording. That
# is a bounded error in one direction (never earlier than the real closure) and it beats
# the alternative on offer, which is no date at all — goprofi did exactly this by hand on
# 2026-08-15 for 34 entries, with zero key collisions and zero re-opened items.
#
# The key is the entry head with the marker, dates and markdown noise stripped. ASCII
# operations only: a character class like [^[:alnum:]] behaves differently for Cyrillic
# between gawk, mawk and the BSD awk on macOS, and the vault is full of Cyrillic.
_bf_key_awk='
function bfkey(s) {
    sub(/^-[[:space:]]*(\[x\]|\[ \]|✅)[[:space:]]*/, "", s)
    gsub(/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/, "", s)
    gsub(/[`*_]/, "", s)
    gsub(/[[:space:]]+/, " ", s)
    sub(/^ /, "", s); sub(/ $/, "", s)
    # Deliberately NOT truncated. substr() counts bytes in mawk and in the BSD awk, so a
    # cut at N would split a Cyrillic character in half — and a key holding invalid UTF-8
    # is the class that already cost this project three checks in a row, because GNU grep
    # returns zero matches on such input. The whole line costs nothing to hold.
    return s
}'

# Closed entry keys of one taskboard, read from stdin.
# The HISTORY side is not scoped to Done, and the asymmetry with the `need` side below is
# deliberate. `need` asks "which entries in Done lack a date", because Done is where archive
# needs one. This asks "when did this text first appear closed", and the answer is often a
# revision where the entry was still in `In progress` — that is the normal path: you tick it
# where you were working, `sweep-closed` moves it later. Scoped to Done, the search looked
# only where the entry ended up and reported `0 datable from 80 revisions` about an entry a
# commit plainly showed closed. Found 2026-08-17 on this project's own board; goprofi's 34
# of 34 dated only because that board happened to close items in Done already.
# The negative test that must accompany it: an entry that was never `- [x]` stays `not`, or
# the first line matching its text hands it a false date.
_bf_keys() {
    awk "$_bf_key_awk"'
        /^-[[:space:]]*(\[x\]|✅)/ { k = bfkey($0); if (k != "") print k }
    '
}

backfill_dates() {
    tb="${1:-}"; apply="${2:-}"
    [ -f "$tb" ] || { echo "backfill-dates: no taskboard at '${tb:-}'" >&2; return 1; }
    dir=$(cd "$(dirname "$tb")" && pwd) || return 1
    base=$(basename "$tb")
    if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        # No history means no source of truth. Refuse loudly: "cannot look" and
        # "nothing to find" are different facts, and only one deserves a clean exit.
        echo "backfill-dates: $dir is not a git repository — there is no history to read" >&2
        return 1
    fi
    rel=$(git -C "$dir" ls-files --full-name -- "$base" 2>/dev/null | head -1)
    [ -n "$rel" ] || { echo "backfill-dates: $base is not tracked by git — no history to read" >&2; return 1; }
    # `--full-name` is relative to the repository ROOT, so every git call below has to run
    # from there. Run from the file's own directory instead and the pathspec resolves to
    # `<dir>/<dir>/<file>`, which matches nothing: git exits 0 with an empty log, and the
    # backfill would have reported "no entry is datable" about a file with 156 revisions.
    top=$(git -C "$dir" rev-parse --show-toplevel) || return 1

    work="${TMPDIR:-/tmp}/brain-backfill.$$"
    mkdir -p "$work" || return 1

    # Which entries need a date: closed, in Done, no date in the entry line.
    awk "$_bf_key_awk"'
        /^## / { d = ($0 ~ /^## (Done|Завершено)/); next }
        d && /^-[[:space:]]*(\[x\]|✅)/ && $0 !~ /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ {
            k = bfkey($0); if (k != "") print k
        }
    ' "$tb" > "$work/need"
    n_need=$(grep -c . "$work/need")
    # The selection above is Done only, so the answer is about Done only — and the entries
    # it did not look at are named in both branches. Until 2026-09-15 this said "every
    # closed entry already carries a date" about the whole file while 52 undated closed
    # items sat in this project's own Backlog: a diagnosis whose premise the command never
    # checked, which is the class check 19 exists for. The same gap made `/brain-lint`'s
    # "date them before moving them" an order no tool could carry out.
    n_out=$(awk '/^## / { d = ($0 ~ /^## (Done|Завершено)/); next }
                 !d && /^-[[:space:]]*(\[x\]|✅)/ && $0 !~ /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ { c++ }
                 END { print c + 0 }' "$tb")
    [ "$n_out" -gt 0 ] &&
        echo "backfill-dates: $n_out undated closed entries sit outside Done and were not looked at — this dates Done only; move them there, then run it again"
    if [ "$n_need" -eq 0 ]; then
        echo "backfill-dates: every closed entry in Done already carries a date — nothing to do there"
        rm -rf "$work"; return 0
    fi
    # Duplicate keys would each claim the other's date. Refuse, as lint-diff does.
    dup=$(LC_ALL=C sort "$work/need" | uniq -d)
    if [ -n "$dup" ]; then
        echo "backfill-dates: refused — these entries are indistinguishable by their text:" >&2
        printf '%s\n' "$dup" | sed 's/^/  /' >&2
        rm -rf "$work"; return 1
    fi

    # Walk the history oldest first; the first commit showing a key as closed dates it.
    : > "$work/found"
    n_rev=0
    git -C "$top" log --format='%H %ad' --date=short --reverse -- "$rel" > "$work/revs" 2>/dev/null
    while read -r sha day; do
        [ -n "$sha" ] || continue
        n_rev=$((n_rev + 1))
        git -C "$top" show "$sha:$rel" 2>/dev/null | _bf_keys |
            while IFS= read -r k; do
                [ -n "$k" ] || continue
                # `-e`, because the pattern is VAULT TEXT and an entry legitimately
                # begins with a dash: this board carries one opening `--scope для
                # lint-diff …`, which grep read as an unknown OPTION. Found 2026-09-04 on
                # the first real run: eight greps wrote a usage message to stderr and
                # exited 2, so the `||` fired on every revision and appended a duplicate
                # each time — while the command printed "21 datable, 0 not" and exited 0.
                # Measured rather than assumed, because the rationale matters more than
                # the fix here: the DATES were NOT wrong. `_bf_keys` yields closed entries
                # only, so the first line appended for a key still comes from the earliest
                # revision showing it closed, which is what the lookup takes. The cost was
                # a silent subroutine failure on ordinary vault text plus an unbounded
                # temp file — and a guard that stops working the moment the dedup matters.
                # `-F` does not help: option parsing happens before the pattern is read.
                grep -qxF -e "$k" <<<"$(cut -f2- "$work/found")" || printf '%s\t%s\n' "$day" "$k" >> "$work/found"
            done
    done < "$work/revs"
    if [ "$n_rev" -eq 0 ]; then
        echo "backfill-dates: git knows no revision of $rel — nothing to read" >&2
        rm -rf "$work"; return 1
    fi

    # Report before writing: which entries got a date, which the history cannot date.
    n_hit=0; n_miss=0
    : > "$work/plan"
    while IFS= read -r k; do
        [ -n "$k" ] || continue
        day=$(awk -F'\t' -v key="$k" '$2 == key { print $1; exit }' "$work/found")
        if [ -n "$day" ]; then
            n_hit=$((n_hit + 1)); printf '%s\t%s\n' "$day" "$k" >> "$work/plan"
        else
            n_miss=$((n_miss + 1))
            printf 'backfill-dates:   no commit shows this entry closed: %s\n' "$(cut -c1-60 <<<"$k")"
        fi
    done < "$work/need"

    echo "backfill-dates: $n_need undated entries, $n_hit datable from $n_rev revisions, $n_miss not"
    if [ "$apply" != "--apply" ]; then
        [ "$n_hit" -gt 0 ] && head -5 "$work/plan" |
            while IFS="$(printf '\t')" read -r day k; do
                printf 'backfill-dates:   %s  %s\n' "$day" "$(cut -c1-60 <<<"$k")"
            done
        echo "backfill-dates: dry-run, nothing written (pass --apply)"
        rm -rf "$work"; return 0
    fi
    if [ "$n_hit" -eq 0 ]; then
        echo "backfill-dates: nothing to write"; rm -rf "$work"; return 0
    fi

    cp "$tb" "$work/tb.bak"
    # -v, not a trailing PLAN=... assignment: an operand assignment is applied when awk
    # reaches that argument, which is AFTER BEGIN has run, so the plan would be read from
    # an empty filename. Caught by awk going fatal; had BEGIN not used it, it would have
    # been a silent no-op instead.
    awk -v PLAN="$work/plan" "$_bf_key_awk"'
        BEGIN { FS = "\t"
                while ((getline line < PLAN) > 0) { split(line, a, "\t"); date[a[2]] = a[1] } }
        /^## / { d = ($0 ~ /^## (Done|Завершено)/) }
        {
            if (d && $0 ~ /^-[[:space:]]*(\[x\]|✅)/ && $0 !~ /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/) {
                k = bfkey($0)
                if (k in date) {
                    # Insert right after the marker, the position `archive` reads.
                    match($0, /^-[[:space:]]*(\[x\]|✅)/)
                    print substr($0, 1, RLENGTH) " " date[k] substr($0, RLENGTH + 1)
                    next
                }
            }
            print
        }
    ' "$tb" > "$work/tb.new" || { rm -rf "$work"; return 1; }

    # Two safeties, both refusing rather than repairing. (1) the entry count may not
    # change; (2) stripping the inserted dates again must reproduce the original byte
    # for byte — that is what proves nothing but a date was touched.
    c_old=$(awk '/^## /{d=($0 ~ /^## (Done|Завершено)/); next} d && /^-[[:space:]]*(\[x\]|✅)/{n++} END{print n+0}' "$tb")
    c_new=$(awk '/^## /{d=($0 ~ /^## (Done|Завершено)/); next} d && /^-[[:space:]]*(\[x\]|✅)/{n++} END{print n+0}' "$work/tb.new")
    if [ "$c_old" -ne "$c_new" ]; then
        echo "backfill-dates: refused — entry count changed $c_old -> $c_new" >&2
        rm -rf "$work"; return 1
    fi
    sed -E 's/^(-[[:space:]]*(\[x\]|✅)) [0-9]{4}-[0-9]{2}-[0-9]{2}/\1/' "$work/tb.new" > "$work/tb.strip"
    sed -E 's/^(-[[:space:]]*(\[x\]|✅)) [0-9]{4}-[0-9]{2}-[0-9]{2}/\1/' "$tb"           > "$work/tb.orig.strip"
    if ! cmp -s "$work/tb.strip" "$work/tb.orig.strip"; then
        echo "backfill-dates: refused — the rewrite changed something other than a date" >&2
        rm -rf "$work"; return 1
    fi
    cat "$work/tb.new" > "$tb" || { rm -rf "$work"; return 1; }
    echo "backfill-dates: dated $n_hit entries from git history (backup: $work/tb.bak)"
    return 0
}

# ── version ──────────────────────────────────────────────────────────────────
# The installed system used to have no way to state its own version: update.sh
# computed one, printed it to stdout and wrote it nowhere. So no command could
# say "this machine runs 1.3 while the vault is already on 1.6.0 — run
# update.sh", and the drift stayed invisible until something behaved oddly.
# Every value that means "the installed copy does not know its version", in ONE place.
# `brain_version` prints `unknown` when no VERSION file sits next to the script, and the
# installers before v1.10.0 wrote the literal `v1.0-dev` whenever `git describe` failed —
# a package downloaded as an archive rather than cloned. That literal is shaped like a
# release and names none, so it read as a real version everywhere a consumer checked for
# `unknown` alone. The installers now write `unknown`; `v1.0-dev` stays here because
# copies installed before the change keep it until their next update.
_version_known() {
    case "${1:-}" in
        ''|unknown|v1.0-dev) return 1 ;;
    esac
    return 0
}

brain_version() {
    v="$(dirname "$0")/VERSION"
    if [ -r "$v" ]; then
        head -1 "$v"
    else
        echo "unknown"
    fi
}

# ── rename ───────────────────────────────────────────────────────────────────
# Renames a note and repoints every [[wikilink]] to it. This exists because
# `obsidian move` — the one mutating CLI call the package used to prescribe — was
# measured on 2026-08-04 doing three things nobody asked for. It wrote
# `"alwaysUpdateLinks": true` into the vault's own .obsidian/app.json; it updated no
# link at the time of the call (git status right after showed only the note itself);
# and minutes later, while the session was editing those files, the GUI rewrote their
# backlinks from its own cached copy, at offsets valid for the pre-edit text — 8
# corrupted spots across 6 files, exit 0, nothing on stderr. A verification placed
# right after a mutating call cannot see damage that arrives afterwards, which is why
# the answer is not a better guard but no CLI write at all.
#
# Two lines this draws, both learned from that incident:
#   * A POINTER is updated, a QUOTATION is not. `[[name]]` in a session log points at a
#     note that still exists under a new name, so repointing keeps the old statement
#     true; `` `wiki/name.md` `` in prose is a record of what was created that day, and
#     rewriting it would falsify history. Measured the same day: the only mention of the
#     renamed note in sessions/ was inline code, which is exactly why `obsidian
#     unresolved` never flagged it.
#   * The target's LAST PATH COMPONENT must match in full. A substring replace renames
#     `note` inside `note-two`; the scan below compares components, never text.
#
# The code-vs-prose state machine here is the same three rules as `_lc_strip` inside
# lint-collect (fence toggles, blank line resets, backticks split the line) — if you
# change one, change the other; preflight 39 asserts both still carry all three.
rename_note() {
    vault="${1:-}"; old_rel="${2:-}"; new_rel="${3:-}"; apply="${4:-}"
    [ -n "$vault" ] && [ -n "$old_rel" ] && [ -n "$new_rel" ] || {
        echo "rename: need <vault> <old-relative-path> <new-relative-path> [--apply]" >&2; return 1; }
    [ -d "$vault" ] || { echo "rename: no vault at $vault" >&2; return 1; }
    case "$old_rel" in /*|*..*) echo "rename: give a path relative to the vault, got '$old_rel'" >&2; return 1 ;; esac
    case "$new_rel" in /*|*..*) echo "rename: give a path relative to the vault, got '$new_rel'" >&2; return 1 ;; esac
    [ -f "$vault/$old_rel" ] || { echo "rename: no file at $old_rel" >&2; return 1; }
    [ -e "$vault/$new_rel" ] && { echo "rename: $new_rel already exists" >&2; return 1; }

    old_base=$(basename "$old_rel" .md)
    new_base=$(basename "$new_rel" .md)
    [ "$old_base" = "$new_base" ] && { echo "rename: the basename does not change — nothing to repoint" >&2; return 1; }

    # A backslash in a basename is refused rather than handled, because the value travels
    # into awk through `-v`, and POSIX `awk -v` runs escape processing on the VALUE. Both
    # directions are silent-wrong-answer, measured 2026-08-04: renaming *to* `tab\there`
    # writes that name to disk while rewriting every link to `[[tab<TAB>here]]` and
    # reporting success — every link broken, nothing said; renaming *from* a name that
    # already carries one yields an OLD matching nothing, so the file moves and zero links
    # are repointed, again reporting success. Passing the values through `ENVIRON[]`
    # instead would handle it, but a backslash in a note name is not a case worth
    # supporting — refusing states that, and a refusal is loud.
    case "$old_rel$new_rel" in
        *\\*) echo "rename: a backslash in a note name is not supported (awk -v would reinterpret it); rename the file by hand" >&2; return 1 ;;
    esac

    # Read-time uniqueness: a bare [[link]] resolves to the first shortest-path match,
    # so a basename that already exists elsewhere makes every link to it ambiguous the
    # moment this one lands. Refuse rather than create the class the lint hunts for.
    # No -type f here on purpose, unlike the rewrite loop below: this asks whether the
    # NAME is taken, and Obsidian resolves a link to a symlink named foo.md just as it
    # does to a regular file. Narrowing this to regular files would stop seeing exactly
    # the collision it exists to prevent.
    clash=$(cd "$vault" && find . -name "$new_base.md" -not -path './.git/*' | sed 's|^\./||')
    [ -n "$clash" ] && {
        echo "rename: the basename $new_base is already taken in this vault, links to it would be ambiguous:" >&2
        printf '%s\n' "$clash" | sed 's/^/  /' >&2
        return 1; }

    rn_tmp=$(mktemp -d) || return 1
    _rn_sweep "$vault" base "$old_base" "$new_base" "$rn_tmp" "$old_rel" "$new_rel" || { rm -rf "$rn_tmp"; return 1; }
    links=$rn_links; touched=$rn_touched; quoted=$rn_quoted; names=$rn_paths
    # Writes happen here and only here, after every file has been read and counted, so a
    # refusal anywhere in the sweep leaves the vault exactly as it was.
    if [ "$apply" = "--apply" ] && [ -f "$rn_tmp/srcs" ]; then
        i=0
        while IFS= read -r s; do
            i=$((i + 1))
            cat "$rn_tmp/w.$i" > "$s"
        done < "$rn_tmp/srcs"
    fi
    rn_open=""; [ -s "$rn_tmp/left" ] && rn_open=$(cat "$rn_tmp/left")
    rm -rf "$rn_tmp"

    if [ "$apply" = "--apply" ]; then
        if git -C "$vault" rev-parse --git-dir >/dev/null 2>&1; then
            git -C "$vault" mv "$old_rel" "$new_rel" 2>/dev/null || mv "$vault/$old_rel" "$vault/$new_rel"
        else
            mv "$vault/$old_rel" "$vault/$new_rel"
        fi
        printf 'rename: %s -> %s, %s link(s) and %s frontmatter mention(s) repointed in %s file(s), %s quoted mention(s) left as written\n' \
            "$old_rel" "$new_rel" "$links" "$names" "$touched" "$quoted"
    else
        printf 'rename: dry run — would move %s -> %s and repoint %s link(s) and %s frontmatter mention(s) in %s file(s); %s quoted mention(s) stay as written (pass --apply)\n' \
            "$old_rel" "$new_rel" "$links" "$names" "$touched" "$quoted"
    fi
    if [ -n "$rn_open" ]; then
        printf '%s mention(s) of %s could not be told apart — left as written, decide each by hand:\n' \
            "$(grep -c . <<<"$rn_open")" "$old_base"
        sed -n '1,20p' <<<"$rn_open" | sed 's/^/  /'
    fi
}

# One copy of the link-rewriting program, used by `rename` (MODE=base: the LAST path
# component must equal OLD in full) and by `rename-project` (MODE=prefix: the FIRST
# component, after any ./ or ../, must be the project folder). The counts travel in a file
# the caller names, never on stderr, which is where awk writes its own diagnostics.
# The code-vs-prose state machine below is the same three rules as `_lc_strip` inside
# lint-collect (fence toggles, blank line resets, backticks split the line) — if you change
# one, change the other; preflight 39 asserts both still carry all three.
#
# ENTF names a file listing the entries of the project folder, one per line; empty for
# `rename`. It is what tells a path from a name that merely reads the same (see fixpaths).
# For `rename` the sweep sets three globals per file: rn_op, the path of the note without
# `.md`; rn_np, its new path when the folder changes too (else empty); rn_text, whether the
# frontmatter text may be edited; rn_dup, whether another note carries the same basename;
# rn_in, where the file lives — `same` project, one that has its `own` note of that name, or
# `other`.
_rn_awk() {   # <mode> <old> <new> <counts file> <source> [<entries file>]
    LC_ALL=C awk -v MODE="$1" -v OLD="$2" -v NEW="$3" -v CNT="$4" -v ENTF="${6:-}" \
        -v OP="${rn_op:-}" -v NP="${rn_np:-}" -v TXT="${rn_text:-0}" \
        -v DUP="${rn_dup:-0}" -v IN="${rn_in:-same}" '
            function firstsep(s,   a, b, c, m) {
                a = index(s, "|"); b = index(s, "#"); c = index(s, "^"); m = 0
                if (a > 0) m = a
                if (b > 0 && (m == 0 || b < m)) m = b
                if (c > 0 && (m == 0 || c < m)) m = c
                return m
            }
            # Compare the last path component in full, never a substring: [[note]] and
            # [[note-two]] differ, and so do [[a/note]] and [[b/note]] only in prefix.
            function retarget(inner,   m, tgt, rest, pre, base, i, p, ext) {
                m = firstsep(inner)
                if (m > 0) { tgt = substr(inner, 1, m - 1); rest = substr(inner, m) }
                else       { tgt = inner; rest = "" }
                if (MODE == "prefix") return reproject(tgt, rest)
                pre = ""; base = tgt; i = 0
                while ((p = index(substr(tgt, i + 1), "/")) > 0) i = i + p
                if (i > 0) { pre = substr(tgt, 1, i); base = substr(tgt, i + 1) }
                ext = ""
                if (length(base) > 3 && substr(base, length(base) - 2) == ".md") {
                    ext = ".md"; base = substr(base, 1, length(base) - 3)
                }
                if (base != OLD) return inner
                # A unique basename needs no more than this. Where another note shares it, the
                # path decides: `[[b/wiki/note]]` is not `a/wiki/note`, and rewriting it broke a
                # link that was correct (found 2026-12-25, with 17 such names in a live vault).
                if (DUP + 0) {
                    p = whose(pre OLD)
                    if (p == "ambiguous") left[++nleft] = "[[" inner "]]"
                    if (p != "ours") return inner
                }
                hits++
                return renamed(pre) ext rest
            }
            # A project rename moves a FOLDER: a target is repointed when its first path
            # component (after any ./ or ../) is the project, never when a name merely
            # contains it — [[proj-notes]] and [[other/proj/x]] are other things. An alias
            # that IS the old project name is the project shown by name, so it follows.
            function reproject(tgt, rest,   lead, body, p) {
                lead = ""; body = tgt
                while (1) {
                    if (substr(body, 1, 3) == "../")     { lead = lead "../"; body = substr(body, 4) }
                    else if (substr(body, 1, 2) == "./") { lead = lead "./";  body = substr(body, 3) }
                    else break
                }
                if (index(body, OLD "/") != 1) return tgt rest
                hits++
                body = NEW substr(body, length(OLD) + 1)
                p = index(rest, "|")
                if (p > 0 && substr(rest, p + 1) == OLD) { rest = substr(rest, 1, p) NEW; aliases++ }
                return lead body rest
            }
            # `project:` in the FIRST frontmatter block, its value exactly the old name, bare
            # or quoted; the quoting and a trailing CR are kept.
            function isfmproject(line,   pre, val, cr, q, inner, tail) {
                if (!match(line, /^project:[ \t]*/)) return 0
                pre = substr(line, 1, RLENGTH); val = substr(line, RLENGTH + 1); cr = ""; tail = ""
                if (substr(val, length(val)) == "\r") { cr = "\r"; val = substr(val, 1, length(val) - 1) }
                while (length(val) > 0 && (substr(val, length(val)) == " " || substr(val, length(val)) == "\t")) {
                    tail = substr(val, length(val)) tail; val = substr(val, 1, length(val) - 1)
                }
                q = ""; inner = val
                if (length(val) >= 2 && (substr(val, 1, 1) == "\"" || substr(val, 1, 1) == "\047") &&
                    substr(val, length(val)) == substr(val, 1, 1)) {
                    q = substr(val, 1, 1); inner = substr(val, 2, length(val) - 2)
                }
                if (inner != OLD) return 0
                fmline = pre q NEW q tail cr
                return 1
            }
            # The new name behind the old prefix. When the note changes folder as well, a path
            # that named it is written anew from the vault root: keeping the old folder in front
            # of the new name pointed every such link at nothing.
            function renamed(w) { return (NP != "" && w != "" && whose(w OLD) == "ours") ? NP : w NEW }
            # Which note does this path name — `ours`, `theirs`, or `ambiguous`? Leading ./ and
            # ../ carry no name. The full path is ours; a tail of it (`wiki/note`, `note`) is
            # ours unless another note shares the basename and the file sits elsewhere.
            function whose(p) {
                while (1) {
                    if (substr(p, 1, 3) == "../")     p = substr(p, 4)
                    else if (substr(p, 1, 2) == "./") p = substr(p, 3)
                    else break
                }
                if (p == OP) return "ours"
                if (length(p) >= length(OP) ||
                    substr(OP, length(OP) - length(p)) != "/" p) return "theirs"
                if (!(DUP + 0) || IN == "same") return "ours"
                return (IN == "own") ? "theirs" : "ambiguous"
            }
            # The note named as plain text in the FIRST frontmatter block: `superseded-by:
            # note.md`, `sources: ["p/wiki/note.md"]`. No link form covers it, so a rename left
            # it dead and said nothing (found 2026-12-25; 480 such mentions in a live vault).
            # With `.md` or a path it is a pointer wherever it stands. The bare name is one only
            # as a whole value or list element, and never under a key that holds labels: a tag
            # may spell a note name without meaning the note. What is left is listed.
            function fixnames(s,   out, i, j, L, a, ext, pre, w, l, r) {
                if (match(s, /^[A-Za-z_-]+:/)) fkey = substr(s, 1, RLENGTH - 1)
                out = ""; L = length(OLD)
                while ((i = index(s, OLD)) > 0) {
                    pre = out substr(s, 1, i - 1); a = substr(s, i + L); ext = ""
                    if (substr(a, 1, 3) == ".md") { ext = ".md"; a = substr(a, 4) }
                    j = length(pre)
                    while (j > 0 && substr(pre, j, 1) ~ /[A-Za-z0-9_.~\/-]/) j--
                    w = substr(pre, j + 1)
                    if (a ~ /^[A-Za-z0-9_\/-]/ || a ~ /^[.][A-Za-z0-9]/ ||
                        (w != "" && substr(w, length(w)) != "/") ||
                        (j > 1 && substr(pre, j - 1, 2) == "[[" && index(a, "]]") > 0)) {
                        out = pre OLD ext; s = a; continue
                    }
                    r = whose(w OLD)
                    if (r == "ours" && w == "" && ext == "") {
                        if (fkey ~ /^(tags|aliases|name|title|project|type)$/) r = "theirs"
                        else {
                            l = substr(pre, 1, j); sub(/["\047]?$/, "", l); sub(/[ \t]+$/, "", l)
                            if (!(l ~ /^[A-Za-z_-]+:$/ || l ~ /[[,]$/ || l ~ /^[ \t]*-$/) ||
                                a !~ /^["\047]?[ \t\r]*([],]|$)/) r = "ambiguous"
                        }
                    }
                    if (r == "ours") { paths++; out = substr(pre, 1, j) renamed(w) ext }
                    else { if (r == "ambiguous") left[++nleft] = w OLD ext; out = pre OLD ext }
                    s = a
                }
                return out s
            }
            # `s` starts right after "OLD/": is the next component something the project
            # folder really holds? A `.md` entry also answers without its extension.
            function isentry(s,   k, c, d) {
                for (k = 1; k <= nent; k++) {
                    if (index(s, ENT[k]) != 1) continue
                    c = substr(s, length(ENT[k]) + 1, 1)
                    d = substr(s, length(ENT[k]) + 2, 1)
                    if (c ~ /[A-Za-z0-9_-]/ || (c == "." && d ~ /[A-Za-z0-9_-]/)) continue
                    return 1
                }
                return 0
            }
            # A path written as plain text in the FIRST frontmatter block — `sources:`,
            # `superseded-by:`, or a key only one project has — is a pointer exactly as a
            # link is, and no link form covers it. The rename of 2026-12-14 left 93 of them
            # dead in 62 notes and reported zero left; another project moved 26 files by hand
            # ten days later. The project folder decides what is a path: the same notes carry
            # `old/old` and `old/old.org`, which are GitHub repositories and must stay. What is
            # left is listed, never silent. A [[link]] is the business of the pass below, which
            # also knows about its alias.
            function fixpaths(s,   out, i, j, pre, L, t) {
                out = ""; L = length(OLD) + 1
                while ((i = index(s, OLD "/")) > 0) {
                    pre = out substr(s, 1, i - 1); j = length(pre)
                    while (1) {
                        if (j >= 3 && substr(pre, j - 2, 3) == "../")     j -= 3
                        else if (j >= 2 && substr(pre, j - 1, 2) == "./") j -= 2
                        else break
                    }
                    if ((j > 0 && substr(pre, j, 1) ~ /[A-Za-z0-9_.\/-]/) ||
                        (j > 1 && substr(pre, j - 1, 2) == "[[" && index(substr(s, i), "]]") > 0))
                        out = pre OLD "/"
                    else if (isentry(substr(s, i + L))) { paths++; out = pre NEW "/" }
                    else {
                        t = substr(s, i)
                        if (match(t, /[]` \t",;)]/)) t = substr(t, 1, RSTART - 1)
                        left[++nleft] = t; out = pre OLD "/"
                    }
                    s = substr(s, i + L)
                }
                return out s
            }
            # A quotation is counted, not changed — so a run never claims to have
            # repointed something it deliberately left alone.
            function countquoted(s) { if (index(s, QMARK) > 0) quoted++ }
            BEGIN {
                QMARK = (MODE == "prefix") ? OLD "/" : OLD
                if (ENTF != "") while ((getline e < ENTF) > 0) {
                    if (e == "") continue
                    ENT[++nent] = e
                    if (length(e) > 3 && substr(e, length(e) - 2) == ".md")
                        ENT[++nent] = substr(e, 1, length(e) - 3)
                }
            }
            FNR == 1 && $0 ~ /^---[ \t\r]*$/ { infm = 1; print; next }
            infm && $0 ~ /^---[ \t\r]*$/ { infm = 0; print; next }
            infm && MODE == "prefix" && isfmproject($0) { fields++; print fmline; next }
            infm && MODE == "prefix" { $0 = fixpaths($0) }
            infm && MODE == "base" && TXT + 0 { $0 = fixnames($0) }
            /^[[:space:]]*```/ { fence = !fence; countquoted($0); print; next }
            fence              { countquoted($0); print; next }
            !NF                { incode = 0; print; next }
            # A backtick toggles code, except inside a link opened outside code: there the
            # link runs to its own ]] whatever its alias carries. Splitting the line on
            # backticks first cut `[[x|alias with `code`]]` in two, read the half link as
            # unterminated and counted it as a quotation — 32 such links on the first real
            # project rename (2026-12-14), and `rename` had skipped them the same way since
            # it was written. _lc_strip drops only the code and leaves [[ ]] in the text, so
            # the lint already read these links as links; this brings the rewrite in line.
            {
                s = $0; out = ""
                while (s != "") {
                    b = index(s, "`"); l = incode ? 0 : index(s, "[[")
                    if (l > 0 && (b == 0 || l < b)) {
                        j = index(substr(s, l + 2), "]]")
                        if (j > 0) {
                            out = out substr(s, 1, l + 1) retarget(substr(s, l + 2, j - 1)) "]]"
                            s = substr(s, l + j + 3)
                            continue
                        }
                    }
                    if (b == 0) { if (incode) countquoted(s); out = out s; break }
                    seg = substr(s, 1, b - 1)
                    if (incode) countquoted(seg)
                    out = out seg "`"; incode = !incode
                    s = substr(s, b + 1)
                }
                print out
            }
            END {
                print hits + 0 " " quoted + 0 " " aliases + 0 " " fields + 0 " " paths + 0 > CNT
                for (k = 1; k <= nleft; k++) print left[k] > CNT
            }
        ' "$5"
}

# The sweep shared by `rename` and `rename-project`: reads every *.md, stages every rewrite,
# writes nothing. Results land in rn_links / rn_touched / rn_quoted / rn_alias / rn_fields /
# rn_paths / rn_raw; the staged copies in <tmp>/w.N, their targets listed in <tmp>/srcs, the
# frontmatter mentions that are no path of the project in <tmp>/left. Returns 1 on
# any failure; the caller owns <tmp> and removes it.
_rn_project() {   # <path in the vault> : its project, two segments under _arch/ and _mac/
    case "$1" in
        _*/*/*) l="${1#*/}"; printf '%s\n' "${1%%/*}/${l%%/*}" ;;
        */*)    printf '%s\n' "${1%%/*}" ;;
        *)      printf '%s\n' . ;;
    esac
}

_rn_sweep() {   # <vault> base|prefix <old> <new> <tmp> [<old path> <new path>, for base]
    vault="$1"; mode="$2"; old="$3"; new="$4"; rn_tmp="$5"
    case "$mode" in base) who=rename ;; *) who=rename-project ;; esac
    rn_touched=0; rn_links=0; rn_quoted=0; rn_alias=0; rn_fields=0; rn_raw=0; rn_paths=0
    rn_ent=""; rn_op=""; rn_np=""; rn_text=0; rn_dup=0; rn_in=same; rn_twins=""
    if [ "$mode" = base ]; then
        rn_op="${6%.md}"; rn_home=$(_rn_project "$6")
        [ "$(dirname "$6")" = "$(dirname "$7")" ] || rn_np="${7%.md}"
        rn_twins=$(cd "$vault" && find . -name "$old.md" -not -path './.git/*' | sed 's|^\./||' |
            while IFS= read -r l; do [ "$l" = "$6" ] || _rn_project "$l"; done)
        [ -n "$rn_twins" ] && rn_dup=1
    fi
    if [ "$mode" = prefix ]; then
        # The folder is still under the old name before the move and under the new one in the
        # after-write sweep. An empty list would read every path as "not ours" — a refusal.
        rn_ent="$rn_tmp/entries"; rn_dir="$vault/$old"
        [ -d "$rn_dir" ] || rn_dir="$vault/$new"
        find "$rn_dir" -mindepth 1 -maxdepth 1 2>/dev/null | sed 's|.*/||' > "$rn_ent"
        [ -s "$rn_ent" ] || { echo "$who: could not list $rn_dir — nothing was changed" >&2; return 1; }
    fi
    # Read the list through a redirect, never `for f in $(find …)`: word splitting drops
    # every name containing a space, and the run still reports success for the files it
    # did reach. Measured 2026-08-04 on the first fixture that had such a name — the file
    # kept a link to the old name and the summary said 2 files, exit 0. Process
    # substitution rather than a pipe, because the counters below must survive the loop.
    while IFS= read -r f; do
        src="$vault/$f"
        # raw/ is immutable by the package's own rule, and a project rename moves those files
        # without opening them. A note rename has always swept them and keeps doing so —
        # changing that is a different decision. What is left there is counted, never silent.
        if [ "$mode" = prefix ]; then
            case "/$f" in
                */raw/*) LC_ALL=C grep -qF -e "[[$old/" "$src" 2>/dev/null && rn_raw=$(( rn_raw + 1 ))
                         continue ;;
            esac
        fi
        # C, because the stock macOS grep under a UTF-8 locale skips every LINE carrying
        # invalid UTF-8 — the rest of the file matches, so no exit code betrays it. Found
        # 2026-09-24 by running the gate under PATH=/usr/bin:/bin: a note whose only link sat
        # on such a line was never repointed, and the run reported success. The same class
        # as gnu-grep-returns-zero-matches-on-invalid-utf8, from the BSD side; every grep in
        # this file that searches vault TEXT carries the pin.
        LC_ALL=C grep -qF -e "$old" "$src" 2>/dev/null || continue
        if [ "$mode" = base ]; then
            # The text of a raw/ file is not this command's to edit; its links it has always swept.
            rn_text=1; rn_in=other
            case "/$f" in */raw/*) rn_text=0 ;; esac
            rn_here=$(_rn_project "$f")
            if [ "$rn_here" = "$rn_home" ]; then rn_in=same
            elif grep -qxF -e "$rn_here" <<<"$rn_twins"; then rn_in=own; fi
        fi
        # The count travels on its OWN channel and never on stderr, which is where awk
        # writes its own diagnostics. Measured 2026-09-15: gawk's "Invalid multibyte data"
        # warning on a note with invalid UTF-8 landed in `$(( quoted + q ))`, the sweep died
        # with exit 1 half way, and the files swept before it pointed at a name that was
        # never moved. LC_ALL=C removes that warning's cause — the program compares bytes
        # and carries no character class a C locale would blur — and the channel removes
        # every other stderr line's route into the arithmetic.
        rm -f "$rn_tmp/n"
        _rn_awk "$mode" "$old" "$new" "$rn_tmp/n" "$src" "$rn_ent" > "$rn_tmp/out" 2>"$rn_tmp/err" || {
            echo "$who: awk failed on $f — nothing was changed:" >&2
            sed 's/^/  /' "$rn_tmp/err" >&2; return 1; }
        h=""; q=""; al=""; fl=""; pa=""
        { read -r h q al fl pa < "$rn_tmp/n"; } 2>/dev/null
        # Five non-negative integers or a refusal. Coercing a bad value to 0 would skip
        # the file's links and still report success — the failure this guard replaces.
        case "$h:$q:$al:$fl:$pa" in
            *[!0-9:]*|:*|*:|*::*)
                echo "$who: no link count for $f — nothing was changed" >&2
                return 1 ;;
        esac
        rn_quoted=$(( rn_quoted + q ))
        while IFS= read -r l; do printf '%s: %s\n' "$f" "$l"; done < <(sed 1d "$rn_tmp/n") >> "$rn_tmp/left"
        [ $(( h + fl + pa )) -gt 0 ] || continue
        # Every rewrite is a line-for-line substitution, so a line count that moved means the
        # program did something else — refuse before anything is written.
        if [ "$(LC_ALL=C awk 'END { print NR }' "$src")" != "$(LC_ALL=C awk 'END { print NR }' "$rn_tmp/out")" ]; then
            echo "$who: the rewrite of $f changed its line count — nothing was changed" >&2; return 1
        fi
        # And a rewrite leaves nothing for itself to find: the same program over its own output
        # has to count zero, or one form was half-handled.
        rm -f "$rn_tmp/n2"
        _rn_awk "$mode" "$old" "$new" "$rn_tmp/n2" "$rn_tmp/out" "$rn_ent" >/dev/null 2>&1
        h2=""; fl2=""; pa2=""
        { read -r h2 _ _ fl2 pa2 < "$rn_tmp/n2"; } 2>/dev/null
        if [ "${h2:-x}:${fl2:-x}:${pa2:-x}" != "0:0:0" ]; then
            echo "$who: $f still points at $old after its own rewrite — nothing was changed" >&2; return 1
        fi
        rn_links=$(( rn_links + h )); rn_alias=$(( rn_alias + al )); rn_fields=$(( rn_fields + fl ))
        rn_paths=$(( rn_paths + pa )); rn_touched=$(( rn_touched + 1 ))
        rn_what="$h link(s)"
        [ "$fl" -gt 0 ] && rn_what="$rn_what, project field"
        [ "$pa" -gt 0 ] && rn_what="$rn_what, $pa frontmatter path(s)"
        printf '  %s (%s)\n' "$f" "$rn_what"
        # Staged, not written: a refusal on a LATER file must not leave this one repointed.
        { cp "$rn_tmp/out" "$rn_tmp/w.$rn_touched" && printf '%s\n' "$src" >> "$rn_tmp/srcs"; } || {
            echo "$who: could not stage $f — nothing was changed" >&2; return 1; }
    # -type f: a symlink named *.md would otherwise be enumerated, and `cat > "$src"`
    # follows it — rewriting the symlink's TARGET instead of the link, silently, and
    # outside the vault when the target points there. A symlink whose target is itself
    # inside the vault loses nothing by being skipped: the target is enumerated on its
    # own and rewritten once.
    done < <(cd "$vault" && find . -type f -name '*.md' -not -path './.git/*' | sed 's|^\./||')
}

# ── rename-project ───────────────────────────────────────────────────────────
# Moves a whole project folder and repoints every pointer at it. `rename` moves one note
# and matches the LAST path component; a project is the FIRST one, and a folder carries
# more than links: the `project:` field of its notes and the lint baseline's keys, which
# name the project. Found 2026-12-14 from live use — a vault project kept the product's old
# name for weeks, with 1 989 links to it from 327 files outside its folder, because the
# only tool moved one note and a hand-run `sed` would have rewritten quotations, note names
# that contain the word, and prose that records the old name as history.
#   * A pointer is updated, a quotation is not, exactly as in `rename`; the same program.
#   * `[[old-notes]]` and `[[other/old/x]]` are not the project: only a first component.
#   * A path written as text in the first frontmatter block is repointed when it names
#     something the project folder holds; `old/old`, a repository, is not one and is listed.
#   * The baseline is rewritten in place and re-sorted the way both `--seal` branches write
#     it; lint-baseline.meta names no project and is left alone.
#   * raw/ is moved, never opened.
#   * Nothing is written until every file has been read; the tree must be clean before
#     --apply, so the rename is one reviewable commit; the command never commits.
#   * After the write it sweeps again and must find nothing — exit 3 if it does.
rename_project() {
    vault="${1:-}"; old="${2:-}"; new="${3:-}"; apply="${4:-}"
    [ -n "$vault" ] && [ -n "$old" ] && [ -n "$new" ] || {
        echo "rename-project: need <vault> <old-project> <new-project> [--apply]" >&2; return 1; }
    case "$apply" in ""|--apply) ;; *) echo "rename-project: unknown argument '$apply'" >&2; return 1 ;; esac
    [ -d "$vault" ] || { echo "rename-project: no vault at $vault" >&2; return 1; }
    for rp_name in "$old" "$new"; do
        case "$rp_name" in
            /*|*/|-*|.*|*..*|*//*)
                echo "rename-project: give a project path relative to the vault, got '$rp_name'" >&2; return 1 ;;
            *[!A-Za-z0-9._/-]*)
                echo "rename-project: '$rp_name' carries a character a project name does not (letters, digits, . _ - and / only)" >&2
                return 1 ;;
        esac
    done
    [ "$old" = "$new" ] && { echo "rename-project: the name does not change" >&2; return 1; }
    [ -f "$vault/$old/_PROJECT.md" ] || {
        echo "rename-project: $old is not a project here — no $old/_PROJECT.md" >&2; return 1; }
    [ -e "$vault/$new" ] && { echo "rename-project: $new already exists in the vault" >&2; return 1; }
    case "$new/" in "$old"/*) echo "rename-project: $new would sit inside $old" >&2; return 1 ;; esac
    rp_parent=$(dirname "$new")
    [ "$rp_parent" = . ] || [ -d "$vault/$rp_parent" ] || {
        echo "rename-project: no folder $rp_parent for $new to land in" >&2; return 1; }

    rp_git=0; rp_dirty=""
    if git -C "$vault" rev-parse --git-dir >/dev/null 2>&1; then
        rp_git=1
        rp_dirty=$(git -C "$vault" status --porcelain 2>/dev/null)
    fi
    if [ "$apply" = --apply ] && [ -n "$rp_dirty" ]; then
        echo "rename-project: the vault has uncommitted changes — commit or stash them first, so the rename is one reviewable commit:" >&2
        printf '%s\n' "$rp_dirty" | sed -n '1,10p' | sed 's/^/  /' >&2
        return 1
    fi

    rp_tmp=$(mktemp -d) || return 1
    _rn_sweep "$vault" prefix "$old" "$new" "$rp_tmp" || { rm -rf "$rp_tmp"; return 1; }
    rp_links=$rn_links; rp_touched=$rn_touched; rp_quoted=$rn_quoted
    rp_alias=$rn_alias; rp_fields=$rn_fields; rp_raw=$rn_raw; rp_paths=$rn_paths

    rp_base="$vault/00-system/lint-baseline.txt"; rp_keys=0
    if [ -f "$rp_base" ]; then
        _rp_baseline "$old" "$new" "$rp_base" "$rp_tmp/bn" > "$rp_tmp/base.raw" 2>"$rp_tmp/err" || {
            echo "rename-project: could not rewrite the lint baseline — nothing was changed:" >&2
            sed 's/^/  /' "$rp_tmp/err" >&2; rm -rf "$rp_tmp"; return 1; }
        { read -r rp_keys < "$rp_tmp/bn"; } 2>/dev/null
        case "${rp_keys:-x}" in *[!0-9]*|"") echo "rename-project: no count from the baseline rewrite — nothing was changed" >&2
                                         rm -rf "$rp_tmp"; return 1 ;; esac
        LC_ALL=C sort -u "$rp_tmp/base.raw" > "$rp_tmp/base"
        if [ $(( $(wc -l < "$rp_tmp/base") )) -ne $(( $(wc -l < "$rp_base") )) ]; then
            echo "rename-project: two baseline lines became one under the new name — nothing was changed" >&2
            rm -rf "$rp_tmp"; return 1
        fi
        rp_dup=$(cut -f1 "$rp_tmp/base" | LC_ALL=C sort | uniq -d)
        if [ -n "$rp_dup" ]; then
            echo "rename-project: the new name repeats a baseline key — nothing was changed:" >&2
            printf '%s\n' "$rp_dup" | sed 's/^/  /' >&2; rm -rf "$rp_tmp"; return 1
        fi
    fi

    rp_rc=0
    if [ "$apply" = --apply ]; then
        if [ -f "$rp_tmp/srcs" ]; then
            i=0
            while IFS= read -r s; do
                i=$((i + 1))
                cat "$rp_tmp/w.$i" > "$s"
            done < "$rp_tmp/srcs"
        fi
        [ "$rp_keys" -gt 0 ] && cat "$rp_tmp/base" > "$rp_base"
        if [ "$rp_git" = 1 ]; then
            git -C "$vault" mv "$old" "$new" || {
                echo "rename-project: links are rewritten but git mv failed — the folder was NOT moved; restore with git checkout" >&2
                rm -rf "$rp_tmp"; return 1; }
        else
            mv "$vault/$old" "$vault/$new" || {
                echo "rename-project: links are rewritten but the folder was NOT moved" >&2; rm -rf "$rp_tmp"; return 1; }
        fi
        printf 'rename-project: %s -> %s, %s link(s) repointed in %s file(s) (%s alias(es)), %s project: field(s), %s frontmatter path(s), %s baseline rewrite(s); %s quoted mention(s) left as written; lint-baseline.meta untouched\n' \
            "$old" "$new" "$rp_links" "$rp_touched" "$rp_alias" "$rp_fields" "$rp_paths" "$rp_keys" "$rp_quoted"
        # The claim is verified, not inferred: the same sweep over the moved vault must find
        # nothing left to repoint, and the baseline nothing left to rename.
        rp_chk=$(mktemp -d) || { rm -rf "$rp_tmp"; return 1; }
        if _rn_sweep "$vault" prefix "$old" "$new" "$rp_chk" >/dev/null; then
            rp_left_links=$rn_links; rp_left_fields=$rn_fields; rp_left_paths=$rn_paths
        else
            rp_left_links=x; rp_left_fields=x; rp_left_paths=x
        fi
        rm -rf "$rp_chk"
        rp_left_keys=0
        if [ -f "$rp_base" ]; then
            rp_left_keys=x
            _rp_baseline "$old" "$new" "$rp_base" "$rp_tmp/bn2" >/dev/null 2>&1 &&
                { read -r rp_left_keys < "$rp_tmp/bn2"; } 2>/dev/null
        fi
        rp_left_dir=0; [ -e "$vault/$old" ] && rp_left_dir=1
        printf 'after: links to %s/ %s · project: %s %s · frontmatter paths %s · baseline %s · old folder %s\n' \
            "$old" "$rp_left_links" "$old" "$rp_left_fields" "$rp_left_paths" "$rp_left_keys" "$rp_left_dir"
        [ "$rp_left_links:$rp_left_fields:$rp_left_paths:$rp_left_keys:$rp_left_dir" = "0:0:0:0:0" ] || rp_rc=3
        rp_dir="$new"
    else
        printf 'rename-project: dry run — would move %s -> %s and repoint %s link(s) in %s file(s) (%s alias(es)), %s project: field(s), %s frontmatter path(s), %s baseline rewrite(s); %s quoted mention(s) stay as written (pass --apply)\n' \
            "$old" "$new" "$rp_links" "$rp_touched" "$rp_alias" "$rp_fields" "$rp_paths" "$rp_keys" "$rp_quoted"
        [ -n "$rp_dirty" ] && echo "note: the vault has uncommitted changes — --apply will refuse until they are committed"
        rp_dir="$old"
    fi
    [ "$rp_raw" -gt 0 ] &&
        printf '%s file(s) under raw/ still name %s/ — raw/ is immutable and was not opened\n' "$rp_raw" "$old"
    if [ -s "$rp_tmp/left" ]; then
        printf '%s mention(s) of %s/ in frontmatter name nothing in the project folder (a repository, say) — left as written:\n' \
            "$(( $(wc -l < "$rp_tmp/left") ))" "$old"
        sed -n '1,20p' "$rp_tmp/left" | sed 's/^/  /'
    fi

    # A heading that names the project is prose: a product's old name in history is not an
    # identifier, and only the session can tell which is which. Named, never rewritten.
    rp_word=$(basename "$old")
    rp_prose=$(cd "$vault" && {
        for f in "$rp_dir/_PROJECT.md" "$rp_dir/taskboard.md" "$rp_dir/architecture-map.md"; do
            [ -f "$f" ] || continue
            LC_ALL=C grep -n -w -F -e "$rp_word" "$f" | LC_ALL=C grep -E '^[0-9]+:#' | sed "s|^|$f:|"
        done
        [ -f 00-system/index.md ] &&
            LC_ALL=C grep -n -F -e "[[$rp_dir/_PROJECT" 00-system/index.md |
            LC_ALL=C grep -w -F -e "$rp_word" | sed 's|^|00-system/index.md:|'
    })
    if [ -n "$rp_prose" ]; then
        echo "prose naming $rp_word — review by hand, the command does not rewrite it:"
        printf '%s\n' "$rp_prose" | cut -c1-160 | sed 's/^/  /'
    fi
    rm -rf "$rp_tmp"
    return "$rp_rc"
}

# The lint baseline names projects in two places: the key (`type:<project>` or
# `type:<project>/<path>`) and paths inside the detail. A detail path is renamed only at a
# boundary — `x/old/…` is another project's folder that happens to share the name.
_rp_baseline() {
    # FS and OFS are set in BEGIN, never through -v or -F: awk -v processes escapes in the
    # value, so no backslash is handed to awk that way (see preflight 68).
    LC_ALL=C awk -v OLD="$1" -v NEW="$2" -v CNT="$4" '
        BEGIN { FS = OFS = "\t" }
        function fixpath(p) {
            if (p == OLD || index(p, OLD "/") == 1) { n++; return NEW substr(p, length(OLD) + 1) }
            return p
        }
        function fixdetail(s,   out, i, prev, L) {
            out = ""; L = length(OLD) + 1
            while ((i = index(s, OLD "/")) > 0) {
                if (i > 1) prev = substr(s, i - 1, 1)
                else prev = (out == "") ? "" : substr(out, length(out), 1)
                if (prev == "" || prev !~ /[A-Za-z0-9_.\/-]/) { out = out substr(s, 1, i - 1) NEW "/"; n++ }
                else out = out substr(s, 1, i - 1 + L)
                s = substr(s, i + L)
            }
            return out s
        }
        {
            c = index($1, ":")
            if (c > 0) $1 = substr($1, 1, c) fixpath(substr($1, c + 1))
            for (k = 2; k <= NF; k++) $k = fixdetail($k)
            print
        }
        END { print n + 0 > CNT }
    ' "$3"
}

# ── obsidian-available ───────────────────────────────────────────────────────
# Electron keeps a SingletonLock symlink in its userData dir while it runs — on
# every OS. Test it with -L, not -e: the link deliberately points at a target
# that does not exist, so -e reads false even while Obsidian is up.
# Never use `pgrep -f obsidian` here: -f matches the full command line of every
# process, including the shell running this guard, whose own invocation text
# contains the word — a guaranteed false positive that then cold-starts the GUI.
# Comparing `vault info=name` to the vault we mean is the point: a zero exit code
# only proves *some* vault is open, and every CLI path is relative to that one,
# so with another vault switched on in the GUI a write lands there, silently.
#
# Every refusal is exit 1 — callers branch on it and must keep doing so — and names its
# reason on stderr, because the reasons are different facts and a report needs the right
# one. Until 2026-10-30 they were indistinguishable, and `/brain-lint` printed "Obsidian
# not running" for all of them: a CLI slower than the timeout, or another vault switched
# on in the GUI, was reported as a closed app — a diagnosis whose premise nobody checked.
obsidian_available() {
    vault="${1:-}"
    [ -n "$vault" ] || { echo "obsidian-available: no vault given" >&2; return 1; }
    command -v obsidian >/dev/null 2>&1 ||
        { echo "obsidian-available: no obsidian CLI on PATH" >&2; return 1; }
    { [ -L "$HOME/Library/Application Support/obsidian/SingletonLock" ] ||
      [ -L "$HOME/.config/obsidian/SingletonLock" ]; } ||
        { echo "obsidian-available: Obsidian is not running" >&2; return 1; }
    oa_name=$(_timeout 2 obsidian vault info=name 2>/dev/null); oa_rc=$?
    [ "$oa_name" = "$(basename "$vault")" ] && return 0
    if [ "$oa_rc" -eq 124 ]; then
        echo "obsidian-available: Obsidian is running, but its CLI did not answer within 2 s" >&2
    elif [ -z "$oa_name" ]; then
        echo "obsidian-available: Obsidian is running, but its CLI named no active vault (exit $oa_rc)" >&2
    else
        echo "obsidian-available: another vault is active in Obsidian — $(printf '%s' "$oa_name" | head -1)" >&2
    fi
    return 1
}

# ── vault-sync ───────────────────────────────────────────────────────────────
# The vault is shared across machines and several of its files are append-only
# registries that every session on every machine edits (00-system/index.md,
# 00-system/connections.md, each project's _PROJECT.md). Writing on top of a
# stale checkout conflicts at push time by construction, in exactly those files;
# pull first and the same write is a fast-forward.
vault_sync() {
    vault="${1:-}"
    if [ -z "$vault" ] || [ ! -d "$vault" ]; then
        echo "vault-sync: no vault at '${vault:-}'" >&2
        return 1
    fi
    # A local-only vault is a supported setup — skip silently, never `git init`
    # or add a remote on the user's behalf.
    git -C "$vault" rev-parse --git-dir >/dev/null 2>&1 || {
        echo "sync skipped: not a git repo"; return 0; }
    remotes=$(git -C "$vault" remote)
    [ -n "$remotes" ] || {
        echo "sync skipped: no remote"; return 0; }

    out=$(_timeout 30 git -C "$vault" pull --rebase --autostash 2>&1)
    rc=$?

    # Last *non-empty* line: git pads its output, and a warning whose reason is a
    # blank string tells the session nothing about why the sync did not happen.
    last=$(echo "$out" | grep -v '^[[:space:]]*$' | tail -1)
    [ -n "$last" ] || last="git exited $rc with no output (timeout?)"

    # Mid-rebase means the conflict must stop the write entirely: writing into a
    # tree that is mid-rebase mixes two sessions into one unreviewable diff and
    # lands conflict markers inside the notes themselves.
    # Where the rebase lives is git's answer, never `$vault/.git/...`: in a worktree or a
    # submodule `.git` is a FILE pointing elsewhere, the guessed path never exists, and
    # until 2026-12-07 such a vault fell through to "proceed unsynced" — exit 2, a session
    # writing into a tree stopped mid-rebase. `--git-path` is relative to the vault for an
    # ordinary clone and absolute behind a gitfile, so both are resolved here.
    rb_merge=$(git -C "$vault" rev-parse --git-path rebase-merge 2>/dev/null)
    rb_apply=$(git -C "$vault" rev-parse --git-path rebase-apply 2>/dev/null)
    case "$rb_merge" in /*) ;; ?*) rb_merge="$vault/$rb_merge" ;; esac
    case "$rb_apply" in /*) ;; ?*) rb_apply="$vault/$rb_apply" ;; esac
    if { [ -n "$rb_merge" ] && [ -d "$rb_merge" ]; } || { [ -n "$rb_apply" ] && [ -d "$rb_apply" ]; }; then
        echo "CONFLICT: rebase stopped, vault is mid-rebase — write nothing" >&2
        # Order matters: `>&2` first (fd1 := current fd2), then silence fd2.
        # Written `2>/dev/null >&2` the list would be copied into the already
        # redirected fd2 — i.e. into /dev/null — and vanish without a trace.
        git -C "$vault" diff --name-only --diff-filter=U >&2 2>/dev/null
        return 3
    fi
    # Unmerged paths stop the write too, WHATEVER git returned — the rebase is not the only
    # way to leave markers in the tree. `--autostash` re-applies local changes after a
    # rebase that succeeded; when that pop conflicts, git exits 0, leaves `UU` in the tree
    # and keeps the changes in the stash. And on the next run `pull` refuses the unmerged
    # file without starting a rebase, so the same tree then read as "remote unreachable".
    # Measured 2026-12-07: rc 0 with markers in the note, then rc 2 on every later run —
    # a session wrote on top of conflict markers, told first "synced", then "offline".
    unmerged=$(git -C "$vault" diff --name-only --diff-filter=U 2>/dev/null)
    if [ -n "$unmerged" ]; then
        echo "CONFLICT: unmerged files in the vault — write nothing" >&2
        printf '%s\n' "$unmerged" >&2
        # The way out, because a 3 nobody can clear is a vault nobody can save into: it stays
        # 3 until every path is `git add`ed, including after the markers were fixed in an
        # editor. The stash hint reads the NEWEST entry only — git keeps an autostash after a
        # conflicting pop, so a glob over the whole list would cite one from weeks ago.
        echo "to clear: resolve the markers in each path above, then git add it" >&2
        [ "$(git -C "$vault" stash list --max-count=1 --format=%gs 2>/dev/null)" = "autostash" ] &&
            echo "the newest stash entry is an autostash: edits that did not re-apply are there too — git stash drop it once resolved" >&2
        return 3
    fi
    if [ $rc -eq 0 ]; then
        echo "$last"
        return 0
    fi
    # Anything else (offline, DNS, auth, timeout) must not block the save: an
    # unsaved session is a worse loss than a deferred sync, and the push at the
    # end surfaces the divergence anyway.
    echo "WARN: vault sync failed, proceeding unsynced — $last" >&2
    return 2
}

# ── _timeout: the tool is not guaranteed to exist ────────────────────────────
# `timeout` is GNU coreutils. Stock macOS does not ship it — one of the two declared
# target machines, and every stranger who installs this package. Measured 2026-08-19 on a
# PATH without it: `vault-sync` never ran `git pull` at all, rc=127 fell into the
# catch-all branch, and the command reported "remote unreachable → warn and keep going".
# So every save, lint and init on such a machine works from a stale checkout forever,
# blaming the network — the exact failure the sync step exists to prevent, wearing the
# costume of a handled error.
#
# This is the class CLAUDE.md already records for `date`, `stat` and `sed`: a command name
# does not guarantee the tool. `date` got a fallback; `timeout` had none, and no check was
# looking, because check 20 scans for non-portable FLAGS and `timeout` is a whole command.
#
# Order: coreutils `timeout`, Homebrew's `gtimeout`, then a shell implementation — the
# watchdog is a background subshell that TERMs the job, which is all we need here (kill
# the pull, keep the session). The shell branch returns the job's own status, or 124 when
# it was killed, matching coreutils so the callers need no special case.
_timeout() {
    _to_secs="$1"; shift
    if command -v timeout >/dev/null 2>&1; then
        timeout "$_to_secs" "$@"
    elif command -v gtimeout >/dev/null 2>&1; then
        gtimeout "$_to_secs" "$@"
    else
        "$@" &
        _to_job=$!
        ( sleep "$_to_secs"; kill -TERM "$_to_job" 2>/dev/null ) &
        _to_watch=$!
        wait "$_to_job" 2>/dev/null; _to_rc=$?
        kill -TERM "$_to_watch" 2>/dev/null
        wait "$_to_watch" 2>/dev/null
        # 143 = TERM. coreutils reports a timed-out command as 124; match that, so a
        # caller cannot tell the branches apart by exit code alone.
        [ "$_to_rc" -eq 143 ] && _to_rc=124
        return "$_to_rc"
    fi
}

# ── stamp-updated ────────────────────────────────────────────────────────────
# Never `obsidian property:set`: it does not edit the field it is given, it
# parses the whole frontmatter and re-serializes it — quotes stripped, inline
# lists expanded to block form, `007` reinterpreted as `7`. No warning, exit 0.
# This touches one line and cannot reformat anything else.
stamp_field() {
    file="${1:-}"
    key="${2:-}"
    val="${3:-}"
    if [ ! -f "$file" ]; then
        echo "stamp-field: no such file: ${file:-}" >&2
        return 1
    fi
    if [ -z "$key" ] || [ -z "$val" ]; then
        echo "stamp-field: need <file> <key> <value>" >&2
        return 1
    fi
    case "$key" in
        *[!A-Za-z0-9_-]*) echo "stamp-field: refusing odd key '$key'" >&2; return 1 ;;
    esac
    # A version its source could not determine is not a version. Stamping it overwrites
    # the project's last real stamp with a non-answer, silently — so it is refused and
    # the old stamp stays. Exit 2, not 1: nothing is broken, there is simply nothing true
    # to write, and the save says so in one line. Scoped to brain-version on purpose:
    # another key may legitimately hold the word `unknown`.
    if [ "$key" = "brain-version" ] && ! _version_known "$(printf '%s' "$val" | tr -d '"')"; then
        echo "stamp-field: refusing brain-version $val — the installed copy does not know its version; the previous stamp is kept" >&2
        return 2
    fi
    [ "$(head -1 "$file")" = "---" ] || {
        echo "stamp-field: $file has no frontmatter block" >&2; return 1; }
    # And the block must CLOSE. Without a closing `---` the awk below never sets
    # `done_fm`, so its "a line starting with `key:`" rule applies to the WHOLE file and
    # every body line beginning with the key is replaced by the stamp. Measured
    # 2026-08-19 on a fixture: a note whose body carried `updated: this is prose` lost
    # that line, exit 0, with the expected `updated: <date>` printed as if all was well.
    # This input class is not hypothetical — `lint-collect` reports `frontmatter: block
    # not terminated`, so the vault is known to contain it. The `[ ! -s "$tmp" ]` guard
    # below cannot see it: the result is not empty, only wrong.
    awk 'NR > 1 && /^---[[:space:]]*$/ { found = 1; exit } END { exit !found }' "$file" || {
        echo "stamp-field: $file has an unterminated frontmatter block — refusing" >&2
        return 1; }

    tmp="$file.brain-tmp.$$"
    awk -v k="$key" -v d="$val" '
        NR == 1 { print; next }
        !done_fm && /^---[[:space:]]*$/ {
            if (!seen) { print k ": " d }           # key absent -> add it
            done_fm = 1; print; next
        }
        !done_fm && index($0, k ":") == 1 { print k ": " d; seen = 1; next }
        { print }
    ' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }

    # Refuse to install a result that lost the frontmatter or the file body.
    if [ ! -s "$tmp" ]; then
        rm -f "$tmp"; echo "stamp-field: refused, result was empty" >&2; return 1
    fi
    mv "$tmp" "$file"
    LC_ALL=C grep -m1 "^$key:" "$file"
}

# ── sweep-closed ─────────────────────────────────────────────────────────────
# `archive` moves Done into the archive note. That is the wrong end of the file:
# the threshold that keeps firing is `## In progress`, and the tool never looked
# there. Same distortion already fixed twice — the Done counter that read the whole
# file, and the `_PROJECT.md` budget that summed prose with link lists. Measure and
# move the part that hurts.
#
# What hurts, measured 2026-08-04 across seven projects: not sections. Zero `###`
# sections under In progress are closed outright — the first version of this was
# going to move whole sections and would have moved nothing anywhere. The weight is
# in single sections mixing both states: `goprofi-voronka` carries one of 1073 lines
# holding 42 closed items and 40 open ones, titled CLOSED. So the unit is the item:
# closed top-level items with their bodies move to Done, open ones stay.
# Effect at the time of writing: 346 -> 218 lines here (under the 300 threshold),
# 1074 -> 701 in goprofi — not enough there alone, and said rather than rounded up.
#
# Why the threshold matters at all: an In progress section a session cannot hold in
# context gets appended to blind. Measured 2026-07-31 in goprofi — a task was entered
# twice because the first copy sat below the chunk that had been read.
#
# A closed SUB-item never moves on its own. Its text usually explains the open parent
# it sits under, and that is the same reason `archive` must never touch Backlog.
#
# The safety property is stronger than archive's and simpler to state: the result is a
# permutation of the input. Same number of lines, same multiset of lines, nothing
# written that was not there — including no generated heading for the moved block.
sweep_closed() {
    tb="${1:-}"; apply="${2:-}"
    [ -f "$tb" ] || { echo "sweep-closed: no taskboard at '${tb:-}'" >&2; return 1; }
    grep -qE '^## (Done|Завершено)' "$tb" || {
        echo "sweep-closed: no Done section in $tb — nowhere to move to" >&2; return 1; }
    grep -qE '^## .*(In progress|В работе)' "$tb" || {
        echo "sweep-closed: no In progress section in $tb — nothing to sweep" >&2; return 1; }

    work="${TMPDIR:-/tmp}/brain-sweep.$$"
    mkdir -p "$work" || return 1
    awk -v w="$work" '
        BEGIN { part = "pre"; state = "" }
        function flush() { state = "" }
        /^## / {
            flush()
            if ($0 ~ /In progress|В работе/) { print > (w "/pre"); part = "keep"; next }
            if (part == "keep") part = "post_head"
            if (part == "post_head" && $0 ~ /^## (Done|Завершено)/) {
                print > (w "/post_head"); part = "post_tail"; next
            }
        }
        part != "keep" { print > (w "/" part); next }
        # inside In progress: classify top-level items only (column 0)
        /^- \[x\]|^- ✅/ { state = "moved"; n_moved++; print > (w "/moved"); next }
        /^- \[ \]/       { state = "keep";  n_kept++;  print > (w "/keep");  next }
        /^#+[[:space:]]/ { flush(); print > (w "/keep"); next }
        # A column-0 list marker that is NOT one of the two recognised checkbox forms
        # starts a NEW top-level item, and nothing here proves it closed — so it stays,
        # and the previous state stops leaking into it. Until 2026-08-19 such a line fell
        # through to the inheritance rule below: a fixture whose board carried
        # `- Note: an open reminder with no checkbox` after a closed entry filed that
        # reminder under `## Done`, exit 0, reporting "1 closed items -> Done". The
        # permutation and line-count safeties cannot see it — the result IS a permutation,
        # only of the wrong partition. Not counted as a kept ENTRY: the numbers in the
        # report are about checkbox items, and inflating them would trade one wrong number
        # for another.
        # NOTE for editors: this awk program is single-quoted, so no apostrophes here.
        /^[-*+][[:space:]]/ || /^[0-9]+[.)][[:space:]]/ {
            state = "keep"; print > (w "/keep"); next
        }
        { print > (w "/" (state == "moved" ? "moved" : "keep")) }
        END { print n_moved + 0 > (w "/n_moved"); print n_kept + 0 > (w "/n_kept") }
    ' "$tb" || { rm -rf "$work"; return 1; }

    for f in pre keep moved post_head post_tail; do [ -f "$work/$f" ] || : > "$work/$f"; done
    n_moved=$(cat "$work/n_moved" 2>/dev/null || echo 0)
    n_kept=$(cat "$work/n_kept" 2>/dev/null || echo 0)
    # `grep -c ''` prints 0 AND exits 1 on an empty file, so `|| echo 0` appended a SECOND
    # zero and the report read `(0\n0 lines)`. awk gives the count with a zero exit, so the
    # fallback that produced the defect is not needed at all. Found 2026-08-17 by reading
    # the tool's own output during a save.
    moved_lines=$(awk 'END { print NR }' "$work/moved")

    if [ ! -s "$work/post_head" ]; then
        echo "sweep-closed: refused — Done heading not found while splitting" >&2
        rm -rf "$work"; return 1
    fi
    echo "sweep-closed: $n_moved closed items ($moved_lines lines) -> Done, $n_kept open ones stay"
    # Say what this move does NOT solve. `archive` never moves an undated entry — that
    # is deliberate, it cannot place what it cannot date — and In progress items were
    # historically written without one. So a sweep can put the taskboard's Done count
    # over its own threshold with entries no later step can take away, and without this
    # line the next run would report that as new debt of unknown origin. Measured here
    # 2026-08-04: of 30 swept items 24 carried no date, Done went 11 -> 41, and
    # `archive --before` could take only 6.
    if [ "$n_moved" -gt 0 ]; then
        # No `|| echo 0` here: grep -c always prints a count and exits 1 when that
        # count is zero, so the fallback would append a second line and the arithmetic
        # below would fail on a two-line value. Caught by check 26 on a dateless fixture.
        n_dated=$(LC_ALL=C grep -cE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]' "$work/moved" 2>/dev/null)
        n_undated=$((n_moved - ${n_dated:-0}))
        if [ "$n_undated" -gt 0 ]; then
            echo "sweep-closed: $n_undated of them carry no date — archive cannot move those, they stay in Done"
            # Where that date used to be: the item often has none because it sat in
            # the section HEADING, and headings are not moved. So the sweep does not
            # merely leave an item undated — it separates it from the only date it
            # ever had. That has to be said BEFORE the loss, not by the next lint.
            # Measured 2026-08-04 on this project's own taskboard: 33 of 35 entries
            # in Done carried no date, and archive could take 2.
            dated_h=$(awk '
                /^## / { inprog = ($0 ~ /In progress|В работе/); h = ""; next }
                !inprog { next }
                /^### / { h = $0; next }
                h != "" && /^-[[:space:]]*(\[x\]|✅)/ && $0 !~ /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ {
                    if (h ~ /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]|[0-9][0-9]\.[0-9][0-9]/) seen[h] = 1
                }
                END { for (k in seen) print k }
            ' "$tb")
            if [ -n "$dated_h" ]; then
                echo "sweep-closed: their date sits in the heading, and headings are not moved —"
                printf '%s\n' "$dated_h" | sed 's/^/sweep-closed:   /'
                echo "sweep-closed:   moving them separates the items from the only date they have."
                echo "sweep-closed:   Date the items themselves BEFORE moving, or archive can never take them"
            fi
        fi

        # A heading is not moved — only items are — so a heading whose own text is a
        # closure claim can end up standing over the open items that stayed. The file
        # loses nothing (this is a permutation), but it starts asserting something
        # false, and a taskboard is read by its headings first.
        # Measured 2026-08-04 in goprofi-voronka: one `### CLOSED 03.08 …` section
        # of 1073 lines held 42 closed items and 40 open ones. Sweeping it would have
        # left "CLOSED" as the title of forty open tasks. That is not a defect of the
        # sweep, it is bookkeeping that predates it — but the sweep is what makes it
        # visible, so the sweep is what has to say it.
        awk '
            /^## / { inprog = ($0 ~ /In progress|В работе/); h = ""; next }
            !inprog { next }
            /^### / { h = $0; open = 0; next }
            h != "" && /^- \[ \]/ { if (open++ == 0) lying[h] = 1 }
            END { for (k in lying) if (k ~ /✅|ЗАКРЫТО|DONE|CLOSED|ЗАВЕРШ/) print k }
        ' "$tb" | while IFS= read -r bad; do
            [ -n "$bad" ] || continue
            echo "sweep-closed: WARNING — this heading claims closure but open items remain under it:"
            echo "sweep-closed:   $bad"
            echo "sweep-closed:   the move loses nothing, but this heading becomes false — split the section by hand"
        done
    fi
    # The second way a heading that stays behind goes wrong, and the quieter one: the sweep
    # takes EVERY item from under it, and the heading goes on announcing a topic with nothing
    # under it — or with only its introductory prose, which reads as work not yet begun.
    # Found twice on this project's own board: three such headings on 2026-08-18, four on
    # 2026-09-04 after 52 items moved, each tidied by hand. The lint cannot find them: a
    # heading with prose and no item is also how a legitimate section looks (two of four on
    # 08-18 were exactly that), and measured 2026-09-24 there were none left on any board to
    # find. Only this command knows the heading HAD items a moment ago, so it says so, in the
    # dry run too — before the orphan exists. Checked by preflight 26.
    awk '
        FNR == 1 { f++; h = ""; ip = (f == 2) }
        f == 1 && /^## / { ip = ($0 ~ /In progress|В работе/); h = ""; next }
        !ip { next }
        /^#+[[:space:]]/ { h = $0; next }
        h != "" && (/^- \[[ x]\]/ || /^- ✅/) { if (f == 1) was[h]++; else now[h]++ }
        END { for (k in was) if (!(k in now)) print k }
    ' "$tb" "$work/keep" | LC_ALL=C sort | while IFS= read -r empty; do
        [ -n "$empty" ] || continue
        echo "sweep-closed: no item stays under this heading — remove it, or say under it where the work went:"
        echo "sweep-closed:   $empty"
    done
    if [ "$n_moved" -eq 0 ]; then rm -rf "$work"; return 0; fi
    if [ "$apply" != "--apply" ]; then
        echo "sweep-closed: dry run, nothing written (pass --apply)"
        rm -rf "$work"; return 0
    fi

    cat "$work/pre" "$work/keep" "$work/post_head" "$work/moved" "$work/post_tail" > "$work/new" ||
        { rm -rf "$work"; return 1; }

    # Permutation check, both halves. Line count alone would miss a swap; the sorted
    # multiset alone would miss a duplicate paired with a loss of the same size.
    if [ "$(grep -c '' "$work/new")" -ne "$(grep -c '' "$tb")" ]; then
        echo "sweep-closed: refused — line count changed ($(grep -c '' "$tb") -> $(grep -c '' "$work/new"))" >&2
        rm -rf "$work"; return 1
    fi
    LC_ALL=C sort "$tb" > "$work/a.sorted"; LC_ALL=C sort "$work/new" > "$work/b.sorted"
    if ! cmp -s "$work/a.sorted" "$work/b.sorted"; then
        echo "sweep-closed: refused — the multiset of lines changed, this is not a permutation" >&2
        diff "$work/a.sorted" "$work/b.sorted" | head -6 >&2
        rm -rf "$work"; return 1
    fi

    cp "$tb" "$work/tb.bak"
    mv "$work/new" "$tb" || { rm -rf "$work"; return 1; }
    echo "sweep-closed: moved $n_moved items ($moved_lines lines) into Done"
    rm -rf "$work"
}

# ── budgets ──────────────────────────────────────────────────────────────────
# One implementation, two callers. /brain-lint measures these a day later; /brain-save
# measures them at the moment of writing. A second implementation is exactly how a
# finding becomes something only one of the two can see — the defect this package has
# now met in four separate checks. So the thresholds and the counters live here once,
# and both callers read the same numbers.
#
# Why /brain-save needs them at all: the lint reports an overrun to whoever runs the
# lint, which is a maintenance session, hours or days after the write that caused it.
# Measured 2026-08-03: `_mac/mac-setup` went 51→62 and 28→35 in a save at 22:03 and
# surfaced an hour later on another machine; and in one session this project's own
# `_PROJECT.md` crossed its budget four times through ordinary status edits, each time
# announced only by a lint run by hand. A session cannot be relied on to run that lint,
# so the measurement belongs at the write.
# Three sections, three independent limits — never their sum.
# The sum was the defect. `For future Claude` already had its own limit of 20 and was
# counted again inside the 60; `Последняя сессия` is already governed by "keep the last
# ~5 entries" and was counted again as lines. So two thirds of the budget was regulating
# what another rule already regulated, and the only unregulated section — Current state —
# got whatever was left, which on a busy project was nothing. Measured 2026-08-16 over
# every revision since the budget was introduced: goprofi-voronka was OVER in 66 of 96
# revisions (peak 162) and _arch/dimarch in 11 of 14 (peak 201), while both sit at 58-60
# today because sessions squeeze them there every save. A warning that fires two runs out
# of three is not a warning. This is the same duplicate-signal removal already performed
# once on the taskboard, where a whole-file threshold restated two targeted ones.
# Current state: measured 12-35 across the vault; SKILL.md asks for ~10 and 30 is the
# point past which it is demonstrably a recap rather than a status.
BUDGET_CURRENT=30
# Entries, not lines: the rule was always "keep the last ~5 entries", and the same 5
# entries span 5 lines in one project and 26 in another — lines measure how wordy each
# entry is, which is the author's judgement, not debt.
BUDGET_SESSIONS=5
BUDGET_FFC=20
BUDGET_DONE=20
# Items, not lines — see _budget_prog. 40 open top-level tasks is roughly what the two
# outlier boards exceed and every other board sits far below (next largest: 4).
BUDGET_PROG=40
# Kilobytes of the board a session READS at start: everything above the queue — see
# _budget_read. A cost, not a debt, which is why it is not one more reading of the
# In progress counter above. 64 KB is roughly 19 thousand tokens. Measured 2026-09-24 over
# every revision of all 15 boards: goprofi-voronka above it in 398 of 459 (from 08-01, at
# 1 600 lines — the board reached 14 087 before anyone noticed), this project in 57 of 139
# (August, before the 09-15 clean-up took it from 143 to 60 KB), the other 13 never. It
# fires on goprofi on the day it was set (92 KB), which the owner chose knowingly.
BUDGET_READ=64
# Kilobytes of the WHOLE `_PROJECT.md`, which a session reads in full at start. The section
# counters above count non-blank lines of three sections, so they cannot see a section none
# of them names, nor a line's length. Measured 2026-11-01: goprofi-voronka's file was 162 KB
# (~60 thousand tokens), 132 of them in `Key decisions`, and prose-budget answered ok, 30/30,
# exit 0. Across the 16 projects that day: 162, then 30.6, 28.7, the rest 18 and below.
BUDGET_PROJECT_READ=32

# ── which findings carry a magnitude ─────────────────────────────────────────
# The delta compares KEYS, so a debt that grows keeps its key and reads as parked.
# Measured 2026-08-26 against the 08-23 baseline: goprofi's In progress went 184 -> 197,
# `wiki-no-sibling:_mac/mac-setup` DOUBLED 2 -> 4, and this project's own board improved
# 70 -> 62 — all four inside `known and unchanged: 29`.
#
# The fix is not "compare the detail". A detail changes on its own: `stale-draft` counts
# days elapsed and grows every night, which would make seven permanent WORSE lines and a
# fifth signal nobody reads — this project has already cut four of those. So the magnitude
# is DECLARED, per finding type, exactly as the lifecycle-document measurement of 08-19
# concluded: a trait must be declared, never inferred. `stale-draft` is the case that
# proves declaration is needed — its detail opens with a number like the counted ones do.
#
# Convention for a counted type: its detail OPENS with the magnitude. Two types were
# rewritten on 2026-08-26 to obey it (`current-state`, `ffc-budget`), which changes their
# detail text only — the key is what the baseline compares, so no delta was fabricated.
# Every type the collector emits must appear in exactly one of these two lists; a new type
# is a red until it is classified, which is what keeps the enumeration derived rather than
# remembered.
LINT_COUNTED="ambiguous-link closed-outside-done current-state ffc-budget key-uniformity project-read retelling-no-source session-list taskboard-done taskboard-inprogress taskboard-read wiki-no-backlink wiki-no-links wiki-no-sibling"
# Not counted, and why: `stale-draft` is time elapsed, not debt; `scope-note` is an
# inventory; the rest state a fact that is either true or absent and carry no number.
LINT_UNCOUNTED="decision-field decision-legacy decision-ref decision-schema frontmatter map-stale missing-updated project-missing project-unregistered registry-stale scope-note stale-draft stale-project"

# non-blank lines of one '## ' section, heading excluded. Top-level, not nested in
# lint_collect: prose-budget needs the same counter, and a copy would be a second
# implementation of a threshold that must read identically from both callers.
_lc_section() {
    awk -v pat="$2" '/^## /{ p = ($0 ~ pat); next } p && NF' "$1" | grep -c .
}

_budget_current() { _lc_section "$1" '^## (Current state|Статус)'; }
# Entries of the session list: a line that starts with a date. Both heading spellings.
_budget_sessions() {
    awk '/^## / { p = ($0 ~ /^## (Last session|Последняя сессия)/); next }
         p && /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ { n++ }
         END { print n + 0 }' "$1"
}
# Both spellings, like every other matched name in this file. It read English only until
# 2026-08-29, which no vault had yet exercised (all 13 `_PROJECT.md` head this section in
# English) — but the presence test beside it names both, and a counter disagreeing with its
# own presence test is how a section reads as present and measures zero.
_budget_ffc()   { _lc_section "$1" '^## (For future Claude|Для будущего Claude)'; }
# Both markers, always: projects write closed items as `- [x]` and as `- ✅`, and a
# counter that knows one reports zero for a project using the other. Count inside Done
# only — a closed sub-item under an open task is not an archivable entry.
_budget_done() {
    awk '/^## / { d = ($0 ~ /^## (Done|Завершено)/); next }
         d && /^-[[:space:]]*(\[x\]|✅)/ { n++ }
         END { print n + 0 }' "$1"
}
# How many Done entries `archive` can actually move: the ones carrying a date in the
# entry line, which is the only place it reads. One implementation, two callers (the lint
# and prose-budget) — the advice "run archive" is worthless when this is 0, and both
# callers have to say the same number or they will disagree about the same board.
_budget_done_dated() {
    awk '/^## / { d = ($0 ~ /^## (Done|Завершено)/); next }
         d && /^-[[:space:]]*(\[x\]|✅)/ && /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ { n++ }
         END { print n + 0 }' "$1"
}

# Open top-level items in In progress — ITEMS, not lines.
# Lines were the wrong unit and the complaint came from a live project: goprofi-voronka
# read 1148/300 with 64 genuinely open tasks, ~18 lines each, because that board requires
# every task to carry its measurement and its mechanism. The threshold was therefore
# unreachable without breaking another rule of that project, which by this project's own
# classification makes it a permanent violation rather than a standard. Counting items
# measures the debt (how much is open) instead of the writing style (how well each item is
# justified), and it is comparable between projects that record tasks differently.
# Measured 2026-08-16 across 10 boards: 130, 60, 4, 3, 3, 0, 0, 0, 0, 0 open items against
# 2084, 494, 55, 10, 4, 2, 2, 2, 1, 1 lines — the two projects the line threshold caught
# are exactly the two the item threshold catches, so no signal is lost in the change.
# The LARGEST single `###` block of open items inside `In progress`, not their sum.
# Measured 2026-08-30 on the two boards the summed form ever accused, which is what the
# rule asks for — one board is not enough, their plan share differs. The sum mixes two
# quantities with different meanings, "how much is not cleared" and "how much is planned":
# goprofi carried 218 open items of which 17 are a sprint order and 14 a session plan, and
# neither of the candidates on record brings it under budget (by priority marker 135, by
# excluding the plan sections 187). A block cannot mix them by construction, and it isolates
# exactly what the analysis called genuine debt: goprofi's largest is the 40-item
# "Разборы 02-03.08", while this project's 51 items sit in blocks of at most 8.
# Items before the first `###` are one block too — most boards have no subsections at all.
_budget_prog() {
    awk '/^## / { p = ($0 ~ /In progress|В работе/); next }
         !p { next }
         /^### / { n = 0; next }
         /^-[[:space:]]*\[ \]/ { n++; if (n > mx) mx = n }
         END { print mx + 0 }' "$1"
}

# The heading of that largest block, so the finding names where to look rather than only
# how many. Empty when the items sit before the first `###`.
_budget_prog_where() {
    awk '/^## / { p = ($0 ~ /In progress|В работе/); next }
         !p { next }
         /^### / { h = substr($0, 5); n = 0; next }
         /^-[[:space:]]*\[ \]/ { n++; if (n > mx) { mx = n; mh = h } }
         END { print mh }' "$1"
}

# Kilobytes a session reads at start: every line above the first `##` heading that opens
# the queue (`Backlog`, any case, `Бэклог`) or the record (`Done`, `Завершено`). The session
# reads that part in full, so whatever sits there is paid for at every start.
#
# Why a second quantity when In progress is already counted: every counter here answers
# "how much work is not done" — lines, then items, then the largest block — and the failure
# reported from goprofi-voronka on 2026-09-24 was not that. It was "how much there is to
# READ". The board grew to 14 087 lines (~395 thousand tokens) with every counter green,
# and the history shows how: until 09-04 the growth sat in In progress in blocks under 40
# items, so the largest-block counter held; on 09-05..08 the bulk was moved into 144 new
# sections BELOW In progress, which took In progress from 656 KB to 36 KB and cost the
# reader nothing. No counter keyed to a section name can see a move like that. A counter
# keyed to the queue boundary can, because there are only two places a thing can go: above
# it, where it is read and counted here, or below it, where it is queue.
# `backlog` in lower case too: `_arch/dimarch` keeps `## Phase 0 backlog`..`Phase 4 backlog`
# and those are queue by name. Bytes, not characters, hence C for this awk alone: a byte is
# what a token is made of, and a UTF-8 awk would count Cyrillic at half its weight. The
# pattern is literal alternation, no character class, so C does not blind it.
_budget_read() {
    LC_ALL=C awk '/^## / && /Backlog|backlog|Бэклог|бэклог|Done|Завершено/ { exit }
                  { b += length($0) + 1 }
                  END { print int(b / 1024) }' "$1"
}

# Kilobytes of the whole file: every section is read at start, named or not. Bytes under C
# for the same reason as `_budget_read`.
_budget_project_read() {
    LC_ALL=C awk '{ b += length($0) + 1 } END { print int(b / 1024) }' "$1"
}

# A section the file does not HAVE is not a section of length zero. Every counter above
# returns 0 for both, and 0 is inside every budget — so `prose-budget <taskboard.md>` printed
# three `ok` lines (0/30, 0/5, 0/20) for a file carrying none of the sections, and a wrong
# argument came out looking like a healthy project. The guard inside `report` catches a
# counter that did not RUN; this is its twin, a counter that ran against a file it was never
# given, and the twin was missed for as long as the guard existed. Reported from live use in
# another project 2026-08-29 and reproduced here the same day.
# Measured before making it fatal: all 13 `_PROJECT.md` in the live vault carry all three
# sections, so refusing an absent one refuses nothing legitimate.
_budget_or_absent() {  # <file> <heading regex> <counter fn> — the value, or the word absent
    if LC_ALL=C grep -qE "$2" "$1"; then "$3" "$1"; else printf 'absent'; fi
}

# prose-budget <project dir | _PROJECT.md> [taskboard.md]
#   exit 0 within budget · 2 over budget · 1 could not measure
#
# The directory form exists because the single-file form was the defect: one argument
# measured `_PROJECT.md` and left the board unmeasured at exit 0, and the board is the half
# that overruns. A caller that names the project names both files, and the listing is done
# here rather than by a glob at the call site.
prose_budget() {
    pm="${1:-}"; tb="${2:-}"
    [ -n "$pm" ] || { echo "prose-budget: need <project dir | _PROJECT.md> [taskboard.md]" >&2; return 1; }
    if [ -d "$pm" ]; then
        pdir="$pm"
        pm="$pdir/_PROJECT.md"
        [ -f "$pm" ] || { echo "prose-budget: no _PROJECT.md in $pdir" >&2; return 1; }
        [ -n "$tb" ] || { [ -f "$pdir/taskboard.md" ] && tb="$pdir/taskboard.md"; }
    fi
    [ -f "$pm" ] || { echo "prose-budget: no such file: $pm" >&2; return 1; }
    over=0
    report() {  # <label> <value> <budget>
        # A non-numeric value means the counter did not run. Without this, `[ "" -gt 60 ]`
        # errors on stderr and falls to the else branch, printing "ok" for a measurement
        # that never happened — the exact false green this command exists to prevent.
        # Hit live while writing it: _lc_section was nested inside lint_collect and
        # unreachable from here, and the first output said ok for both prose sections.
        case "$2" in
            absent)      echo "prose-budget: '$1' — the file has no such section; that is not a zero" >&2
                         over=2; return 1 ;;
            ''|*[!0-9]*) echo "prose-budget: counter '$1' returned no number ('$2') — nothing was measured" >&2
                         over=2; return 1 ;;
        esac
        if [ "$2" -gt "$3" ]; then
            printf 'OVER +%s  %s: %s/%s\n' "$(( $2 - $3 ))" "$1" "$2" "$3"
            over=1
        else
            printf 'ok              %s: %s/%s\n' "$1" "$2" "$3"
        fi
    }
    report "_PROJECT.md Current state" \
           "$(_budget_or_absent "$pm" '^## (Current state|Статус)' _budget_current)" "$BUDGET_CURRENT"
    report "_PROJECT.md session list (entries)" \
           "$(_budget_or_absent "$pm" '^## (Last session|Последняя сессия)' _budget_sessions)" "$BUDGET_SESSIONS"
    report "_PROJECT.md For future Claude" \
           "$(_budget_or_absent "$pm" '^## (For future Claude|Для будущего Claude)' _budget_ffc)" "$BUDGET_FFC"
    report "_PROJECT.md whole file (KB)" "$(_budget_project_read "$pm")" "$BUDGET_PROJECT_READ"
    if [ -z "$tb" ]; then
        # Name the file that was NOT measured when one is sitting right there: a scope this
        # command declined to cover is stated, never left to the caller to notice.
        if [ -f "$(dirname "$pm")/taskboard.md" ]; then
            echo "taskboard.md                       NOT MEASURED — one sits beside it: $(dirname "$pm")/taskboard.md"
        else
            echo "taskboard.md                       not given — only the _PROJECT.md sections measured"
        fi
    elif [ ! -f "$tb" ]; then
        # NOT READ, never silence: "no taskboard" and "no overrun" are different facts.
        echo "taskboard.md                       NOT READ — no file at $tb"
    else
        dn=$(_budget_or_absent "$tb" '^## (Done|Завершено)' _budget_done)
        dnd=$(_budget_done_dated "$tb")
        report "taskboard Done (entries)" "$dn" "$BUDGET_DONE"
        # Never advise `archive` without saying how much of it archive can reach: the
        # advice was unactionable on every board whose entries are undated, and an
        # instruction the tool cannot carry out devalues the whole block of output.
        if [ "$dn" != absent ] && [ "$dn" -gt "$BUDGET_DONE" ]; then
            if [ "$dnd" -eq 0 ]; then
                echo "        of them archive can move: 0 — date them first: brain.sh backfill-dates $tb"
            else
                echo "        of them archive can move: $dnd (the rest carry no date in the entry line)"
            fi
        fi
        report "taskboard In progress (largest block)" \
               "$(_budget_or_absent "$tb" '^## (In progress|В работе)' _budget_prog)" "$BUDGET_PROG"
        # No _budget_or_absent: a board with no queue heading is read whole, and that is its
        # true weight rather than an absent section.
        report "taskboard read at start (KB)" "$(_budget_read "$tb")" "$BUDGET_READ"
    fi
    [ "$over" -eq 2 ] && return 1   # a counter did not run — not the same as "within budget"
    [ "$over" -eq 1 ] && return 2
    return 0
}

# ── claude-md-audit ──────────────────────────────────────────────────────────
# claude-md-audit <CLAUDE.md>
#   exit 0 clean · 2 findings · 1 could not read the file
#
# The rules this measures already existed and were already checked — but only against
# the TEMPLATE `/brain-init` writes (preflight 10, 10b) and the prose of `/brain-save`
# Step 0a. Nothing ever looked at a project CLAUDE.md that already exists, so a file that
# acquired a state section after creation kept it indefinitely. Measured 2026-08-05
# across the live projects: 2 of 7 carry `## Current state`, 3 carry a `Stack` inventory,
# and one of the state sections had drifted to "30 tables" against 45 on disk — exactly
# the failure the rule predicts, found by a human reading the file rather than by any
# check. This is the same lesson as the prose budget: a rule enforced only at creation is
# enforced once, and the file it governs is loaded in full at every session start.
#
# Why it takes the file as an argument instead of finding it: the vault records no path
# to a project's code, and there is no honest way to derive one. Resolving by basename is
# the "resolve by name" class this package has been burned by three times, and guessing a
# root makes the answer depend on which machine runs it — on a machine where the repo is
# not checked out, "absent" and "clean" become the same observation. `/brain-save` runs
# inside the project and already hands `$PWD/CLAUDE.md` to `local-conventions`, so at the
# one moment the check is worth running, the path is a fact rather than a guess.
#
# Deliberately NOT measured: file size. `dimarch` reached 1080 lines and that was the
# visible symptom, but this project's own CLAUDE.md is 648 lines of rules that all belong
# there. Summing legitimate rules with chronicle is the same distortion already removed
# twice — from the `_PROJECT.md` threshold and from the taskboard one. Measure the part
# that hurts: the sections that carry state, not the total.
# Audit ONE file. The public entry point below runs this over every instruction file the
# repository has, because a project's instructions are rarely one file.
_cma_one() {
    f="$1"
    found=0
    # Both spellings, always — a live fleet is mixed, and a pattern that knows one
    # language reports zero for a project using the other.
    st=$(grep -nE '^#{2,4} +(Current state|Статус)' "$f")
    if [ -n "$st" ]; then
        found=1
        printf 'state-section\t%s\n' "$(printf '%s' "$st" | head -1)"
        echo "  state belongs in _PROJECT.md — this file is read in full before the topic is known"
    fi
    iv=$(grep -nE '^#{2,4} +(Stack|Стек)' "$f")
    if [ -n "$iv" ]; then
        found=1
        printf 'inventory-section\t%s\n' "$(printf '%s' "$iv" | head -1)"
        echo "  third copy of what _PROJECT.md and architecture-map.md own — move any"
        echo "  constraint into the rules and delete the section, never update it"
    fi
    # A date is flagged only when it is the SUBJECT of the heading, which is what a
    # chronicle entry looks like — `## 2026-07-25`, `### Session 2026-08-04`,
    # `### ✅ ЗАКРЫТО 03.08`. A date further along is usually a rule stating when it was
    # adopted, which belongs here: measured 2026-08-05, matching any date in a heading
    # flagged `### Где что лежит (разделение введено 2026-07-25)`, a structural heading
    # in excalipoint, while the three-token form left all 7 live files clean.
    dh=$(awk '/^#{2,4} / {
             t = $0; sub(/^#+[[:space:]]*/, "", t)
             n = split(t, w, /[[:space:]]+/); lim = (n < 3) ? n : 3
             for (i = 1; i <= lim; i++)
                 if (w[i] ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}/ ||
                     w[i] ~ /^[0-9]{2}\.[0-9]{2}(\.[0-9]{2,4})?$/) { print FNR ": " $0; next }
         }' "$f")
    if [ -n "$dh" ]; then
        found=1
        printf 'dated-heading\t%s heading(s) led by a date\n' "$(printf '%s\n' "$dh" | grep -c .)"
        printf '%s\n' "$dh" | sed 's/^/  /'
    fi

    [ "$found" -eq 1 ] && return 2
    return 0
}

# claude-md-audit <CLAUDE.md>
#   exit 0 clean · 2 findings · 1 could not read the file
#
# Scope: the file given AND every other CLAUDE.md tracked in the same repository. A
# project's instructions are not one file — measured 2026-08-16 in goprofi-voronka, they
# are four (root 765 lines, backend 645, content 579, infra 200: 2189 lines, 172 KB) and
# only the root one was ever audited, because that is the path /brain-save happens to
# hand over. Three files out of four were watched by nobody. The scope is printed rather
# than assumed — a check that quietly covers less than it claims is the defect this file
# exists for, and "one file was clean" must never be read as "the instructions are clean".
# Size is still deliberately not measured: rules grow legitimately, and this project has
# removed a size threshold twice for exactly that reason.
claude_md_audit() {
    f="${1:-}"
    [ -n "$f" ] || { echo "claude-md-audit: need <CLAUDE.md>" >&2; return 1; }
    # NOT READ, never silence: "no file" and "no findings" are different facts, and only
    # one of them is worth a zero exit.
    [ -f "$f" ] || { echo "claude-md-audit: no such file: $f" >&2; return 1; }

    # Canonicalise before comparing: `git rev-parse --show-toplevel` resolves symlinks,
    # so where /tmp and /var are symlinks (macOS) the given path and the path git prints
    # name one file in two spellings, and the string compare below counts it twice.
    dir=$(cd "$(dirname "$f")" && pwd -P) || return 1
    f="$dir/$(basename "$f")"
    files="$f"
    if git -C "$dir" rev-parse --show-toplevel >/dev/null 2>&1; then
        top=$(git -C "$dir" rev-parse --show-toplevel)
        # Tracked files only: an untracked CLAUDE.md in someone's scratch directory is not
        # part of the project's instructions. `ls-files` prints paths from the root.
        others=$(git -C "$top" ls-files -- '*CLAUDE.md' 'CLAUDE.md' 2>/dev/null |
                 while IFS= read -r rel; do
                     [ -f "$top/$rel" ] || continue
                     [ "$top/$rel" = "$f" ] || echo "$top/$rel"
                 done)
        [ -n "$others" ] && files="$f
$others"
    fi
    n_files=$(grep -c . <<<"$files")
    n_lines=0
    while IFS= read -r one; do
        [ -n "$one" ] || continue
        n_lines=$(( n_lines + $(grep -c '' "$one") ))
    done <<<"$files"
    printf 'scope\t%s instruction file(s), %s lines loaded at session start\n' "$n_files" "$n_lines"

    rc=0
    while IFS= read -r one; do
        [ -n "$one" ] || continue
        out=$(_cma_one "$one"); one_rc=$?
        if [ "$one_rc" -eq 2 ]; then
            rc=2
            printf '%s:
' "${one#$(dirname "$f")/}"
            printf '%s
' "$out" | sed 's/^/  /'
        fi
    done <<<"$files"
    [ "$rc" -eq 0 ] &&
        echo "ok  no state section, no inventory copy and no dated chronicle in any of them"
    return "$rc"
}

# ── vault-language ───────────────────────────────────────────────────────────
# What language this vault's owner works in, so templates write headings they can read.
#
# The key has been spelled four ways across the package's own history — `Language:`,
# `Working language:`, `Язык работы:` — and the live vault carries a fourth variant with
# both languages in one value ("Russian in chat, English in code and commits"). So this
# does NOT normalise to a token: it prints the raw value and lets the session judge.
# Deterministic extraction belongs here, the judgement belongs in the prompt — and a
# value naming two languages for two purposes is exactly the judgement a token would
# destroy.
#
# Distinguishes "no such file" from "no such key": the first means the profile was never
# set up and the session should say so, the second means the owner never answered. Only
# one of those is fixed by asking them.
vault_language() {
    vault="${1:-}"
    [ -n "$vault" ] || { echo "vault-language: need <vault>" >&2; return 1; }
    cf="$vault/00-shared/CRITICAL_FACTS.md"
    if [ ! -f "$cf" ]; then
        echo "vault-language: NOT READ — no $cf" >&2
        return 1
    fi
    val=$(awk '
        /^[[:space:]]*(Working language|Language|Язык работы)[[:space:]]*:/ {
            sub(/^[^:]*:[[:space:]]*/, "")
            gsub(/^[[:space:]]+|[[:space:]]+$/, "")
            if ($0 != "" && $0 !~ /^\(/) { print; exit }
        }' "$cf")
    if [ -z "$val" ]; then
        echo "vault-language: key present but unanswered (or absent) in $cf" >&2
        return 2
    fi
    printf '%s\n' "$val"
}

# ── local-conventions ────────────────────────────────────────────────────────
# Which frontmatter keys THIS project requires beyond the package's template.
#
# Why it is code now: it was a fenced block in /brain-save Step 0c and both of its
# halves were broken in ways nothing could report. The CLAUDE.md half grepped
# "$PROJECT_CLAUDE_MD" — a variable nothing in this package ever assigns, so grep
# received an empty filename, its error went to /dev/null, and the half that mattered
# most for a *new* project never ran at all. The session-log half globbed
# `<sessions>/`*.md in the session's shell: in zsh an unmatched glob aborts the
# command before any redirection applies, so on a project with no logs yet — exactly
# the case the step exists for — it printed a shell error and no result, exit 0.
#
# Both are the shape this project keeps meeting: the step is present, a check that it
# is present goes green, and it runs on nothing. So this one distinguishes "looked and
# found nothing" from "could not look" in its own output, and fails outright when it
# could read neither source — silence from a step that never ran is indistinguishable
# from a project that has no local conventions, and only one of those is safe to act on.
#
# It reports KEYS only, never values. The session that surfaced this wrote a log
# tagged `zone: root` (it crossed both zones) and, minutes later, a decision note
# tagged `zone: backend` (it was about delivery). A copied value is silently wrong,
# which is worse than an absent field.
_fm_keys() {
    awk '/^---[[:space:]]*$/ { c++; if (c == 2) exit; next }
         c == 1 && /^[A-Za-z_-]+:/ { k = $0; sub(/:.*/, "", k); print k }' "$1"
}

local_conventions() {
    vault="${1:-}"; project="${2:-}"; cmd_md="${3:-./CLAUDE.md}"
    [ -n "$vault" ] && [ -n "$project" ] || {
        echo "local-conventions: need <vault> <project> [claude-md]" >&2; return 1; }
    pdir="$vault/$project"
    [ -d "$pdir" ] || { echo "local-conventions: no such project: $pdir" >&2; return 1; }

    looked=0
    for kind in sessions decisions; do
        case "$kind" in
            sessions)  dir="$pdir/sessions"; pat='*_session.md';  label='session-log' ;;
            decisions) dir="$pdir/wiki";     pat='decision-*.md'; label='decision-note' ;;
        esac
        # find, never a glob: unmatched, a glob is a fatal error in zsh and a literal
        # argument in bash, and neither of those is an empty list.
        latest=""
        [ -d "$dir" ] && latest=$(find "$dir" -maxdepth 1 -type f -name "$pat" | LC_ALL=C sort | tail -1)
        if [ -z "$latest" ]; then
            printf '%s\tnone yet — nothing of this kind written in this project\n' "$label"
            continue
        fi
        keys=$(_fm_keys "$latest" | LC_ALL=C sort -u | tr '\n' ' ')
        keys=${keys% }
        if [ -z "$keys" ]; then
            printf '%s\tNOT READ — %s has no frontmatter block\n' "$label" "$(basename "$latest")"
            continue
        fi
        looked=$((looked + 1))
        printf '%s\t%s (from %s)\n' "$label" "$keys" "$(basename "$latest")"
    done

    if [ -f "$cmd_md" ]; then
        looked=$((looked + 1))
        # Two passes, and the wider one is reported as a count rather than dropped.
        # A rule that requires a key almost always names it with a colon, so the
        # narrow pass carries the signal — but "almost always" is not a licence to
        # cap silently: a rule phrased without a key would vanish, and a step that
        # quietly sees less than it claims is the defect this whole file exists for.
        # Never grep for a specific key here: `zone:` was hardcoded in the prompt
        # version, which put one project's convention inside a package shipped to
        # everyone, and would still miss any key not named in advance.
        wide=$(grep -nE '(frontmatter|required|обязательн|must include|требует|должн)' "$cmd_md")
        hits=$(printf '%s\n' "$wide" | grep -E '[A-Za-z_-]+:' | head -10)
        n_wide=$(printf '%s\n' "$wide" | grep -c .)
        n_hits=$(printf '%s\n' "$hits" | grep -c .)
        if [ -n "$hits" ]; then
            printf '%s\n' "$hits" | while IFS= read -r line; do
                printf 'claude-md\t%s\n' "$line"
            done
        else
            printf 'claude-md\tno rule naming a frontmatter key in %s\n' "$cmd_md"
        fi
        if [ "$n_wide" -gt "$n_hits" ]; then
            printf 'claude-md\t+%s more line(s) mention frontmatter but name no key — grep %s if a rule looks missing\n' \
                   "$((n_wide - n_hits))" "$cmd_md"
        fi
    else
        printf 'claude-md\tNOT READ — no file at %s\n' "$cmd_md"
    fi

    if [ "$looked" -eq 0 ]; then
        echo "local-conventions: read nothing at all — no session log, no decision note," >&2
        echo "  and no $cmd_md. An empty result here would be indistinguishable from" >&2
        echo "  'this project has no local conventions'. Fix the path and re-run." >&2
        return 1
    fi
}

# ── save-report ──────────────────────────────────────────────────────────────
# What /brain-save actually did, measured on disk instead of recalled from intent.
#
# The defect this exists for, measured 2026-08-16 in goprofi-voronka, twice in one
# session: a save ran EIGHT of its twelve steps and reported success. The four that
# vanished were the ones that leave no visible trace — the version stamp, the local
# conventions lookup, the decision note, the architecture map — and the miss was caught
# by the user noticing the save felt quick, not by anything the command printed. That is
# the package's own headline failure class ("a failure indistinguishable from success")
# occurring inside the package: session saved, commit made, everything green.
#
# Why a template could not fix it: the old Result block listed the lines but asked for no
# numbers, so it was filled from the memory of what the session meant to do. A count has
# to be counted. So the shell reports the facts and the session explains them — the same
# split as `archive` (the model picks the boundary, the shell moves the bytes).
#
# Three verdicts, and the middle one is the point:
#   ok       the step left a trace on disk
#   MISSING  a step that is owed unconditionally left none          -> exit 2
#   ANSWER   a conditional step left none: legitimate, but the session must SAY why
# ANSWER never sets the exit code. A warning that fires on every run stops being read —
# this project has measured that twice (prose-budget's permanent OVER, the Done counter's
# unreachable advice), and a save that ends in a red on the ordinary case would train
# exactly the blindness the report is built to remove.
#
# The premise is stated, not assumed (preflight 19): the report says what it measured
# against, because a clean working tree means "nothing written yet" before the commit and
# "already committed" after it, and those are different facts about the same silence.
_sr_line() {   # <verdict> <label> <detail>
    printf '%-8s %-20s %s\n' "$1" "$2" "$3"
}

# Uncommitted paths of a vault, one `XY path` per line, the path as it is on disk.
# Read with -z because the line format QUOTES any path holding a space (core.quotePath does
# not switch that off), and a leading quote defeats every comparison with a project prefix:
# on 2026-12-07 a save called six files of its own `raw/` foreign, beside the one that was.
# Under -z a rename is two records, the new name first; the old one is dropped here.
_git_changes() {   # <vault>
    git -C "$1" status --porcelain -uall -z 2>/dev/null | tr '\0' '\n' |
        LC_ALL=C awk 'skip { skip = 0; next } { print; if (substr($0, 1, 2) ~ /[RC]/) skip = 1 }'
}

# Paths of one kind out of _git_changes.
#   want=new  untracked or added · want=mod  tracked and modified · want=any  either
_sr_sel() {   # <want> <prefix> ; changes on stdin
    awk -v want="$1" -v pfx="$2" '
        length($0) < 4 { next }
        { st = substr($0, 1, 2); p = substr($0, 4)
          if (index(p, pfx) != 1) next
          isnew = (st ~ /\?/ || st ~ /A/)
          if (want == "new" && !isnew) next
          if (want == "mod" &&  isnew) next
          print p }'
}

_sr_count() { grep -c . <<<"$1"; }

# Closed top-level items outside Done, one line each, from the file on stdin — the same
# markers and the same column-0 rule as `closed-outside-done`, so a closed sub-item under an
# open parent is not an item.
_sr_closed_out() {
    awk '/^## / { d = ($0 ~ /^## (Done|Завершено)/); next }
         !d && /^-[[:space:]]*(\[x\]|✅)/ { print }'
}
# Of those, the ones HEAD does not already carry: what this session closed and left.
# `-e` because every such line begins with a dash, and a vault value in the argument
# position is read as an option — the defect `backfill-dates` shipped with on 09-04.
_sr_closed_left() {   # <vault> <path inside the vault>
    sr_was=$(git -C "$1" show "HEAD:$2" 2>/dev/null | _sr_closed_out)
    _sr_closed_out < "$1/$2" | while IFS= read -r l; do
        grep -qxFe "$l" <<<"$sr_was" || printf '%s\n' "$l"
    done
}

# The calendar day before today, anchored at noon so a DST shift cannot move it.
# Both branches name hours, minutes and seconds: BSD `date` fills every field the format
# does not name from the CURRENT clock, so a bare date parses to today's time-of-day and
# the answer changes on every call.
# The GNU branch says "1 day ago" and NOT "-1 day": after a time, GNU reads `12:00:00 -1`
# as a UTC offset of minus one hour and the `day` that follows shifts the result FORWARD.
# Measured 2026-08-30 on Darwin with both builds present: the two branches disagreed by two
# days (GNU 08-31, BSD 08-29, today 08-30) while a check asking only "is a second form
# there" stayed green. Verify a fallback by RUNNING both, never by reading them.
_sr_yesterday() {
    date -d "$(date +%Y-%m-%d) 12:00:00 1 day ago" +%Y-%m-%d 2>/dev/null ||
        date -j -v-1d -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 12:00:00" +%Y-%m-%d 2>/dev/null ||
        true
}

save_report() {
    vault="${1:-}"; project="${2:-}"
    [ -n "$vault" ] && [ -n "$project" ] || {
        echo "save-report: need <vault> <project>" >&2; return 1; }
    pdir="$vault/$project"
    [ -d "$pdir" ] || { echo "save-report: no such project: $pdir" >&2; return 1; }

    sr_missing=0; sr_answer=0
    verdict() {   # <verdict> <label> <detail>
        case "$1" in
            MISSING) sr_missing=$((sr_missing + 1)) ;;
            ANSWER)  sr_answer=$((sr_answer + 1)) ;;
        esac
        _sr_line "$1" "$2" "$3"
    }

    # ── what "this session" means here, said out loud ────────────────────────
    # `new` means untracked-or-added, which only git can tell. Under mtime every path
    # looks modified, so asking for `new` there would report a freshly written log as
    # absent — a MISSING invented by the measuring mode rather than by the save. Found
    # exactly that way while testing: the log existed, _PROJECT.md was reported updated
    # from the same list, and the log was still called untouched.
    sr_new=new
    if git -C "$vault" rev-parse --git-dir >/dev/null 2>&1; then
        sr_mode=git
        changes=$(_git_changes "$vault")
        _sr_line base "working tree" "uncommitted changes in $vault (run BEFORE the commit)"
    else
        # No git: mtime is all there is, and it cannot tell a new file from an edited
        # one. Say so rather than guessing — a vault without git is a supported setup.
        sr_mode=mtime
        sr_new=any
        sr_today=$(date +%Y-%m-%d)
        changes=$(find "$vault" -name '*.md' -not -path '*/.git/*' -newermt "$sr_today 00:00:00" 2>/dev/null |
                  sed "s|^$vault/||; s|^|M  |")
        _sr_line base "mtime" "no git in the vault — files touched today; created vs updated cannot be told apart"
    fi

    # ── 1. session log (Step 1) — owed unconditionally ───────────────────────
    logs=$(_sr_sel "$sr_new" "$project/sessions/" <<<"$changes" | grep '_session\.md$')
    n_logs=$(_sr_count "$logs")
    # A second save inside one session extends the log it already wrote, so from the working
    # tree the file is MODIFIED, not new — and asking only for a new file called that a
    # missing step. Measured live 2026-08-29 on the second save of one session, the second
    # observation of it (first 2026-08-16). A false MISSING is worse than no check: this
    # report exists to be read, and a line that cries wolf on an ordinary run is the signal
    # this project has had to cut five times.
    # The date in the NAME is what qualifies a modified log, never the mtime: an old log
    # edited today is a correction to the record, not this session's account, and counting
    # it would let a save with no log at all pass by touching a file from July.
    if [ "$n_logs" -eq 0 ]; then
        # Yesterday qualifies ONLY while the save series is current — that is, the vault's
        # HEAD is dated today or yesterday. Plain "accept yesterday too" was rejected on the
        # board before it was written, and the objection is real, not theoretical: a previous
        # save that never committed leaves the tree dirty, so yesterday's log reads as
        # modified and the guard would say ok for a session that wrote no log at all — the
        # exact skip this report exists to catch. Tying it to HEAD closes that: a stale
        # series fails the test, and the conservative direction is a MISSING on an abnormal
        # tree rather than a green on a skipped step.
        sr_head=$(git -C "$vault" log -1 --format=%cd --date=format:%Y-%m-%d 2>/dev/null || true)
        sr_days="$(date +%Y-%m-%d)"
        case "$sr_head" in
            "$(date +%Y-%m-%d)"|"$(_sr_yesterday)") sr_days="$sr_days|$(_sr_yesterday)" ;;
        esac
        logs=$(_sr_sel mod "$project/sessions/" <<<"$changes" |
               grep -E "/($sr_days)_[0-9]*_session\.md$")
        n_logs=$(_sr_count "$logs")
        [ "$n_logs" -gt 0 ] && sr_log_note=" (extended, not new — a later save in the same session)"
    fi
    # The session's OWN date, not the calendar's, and it is derived once here so the map
    # guard below cannot disagree with this one. A session that starts before midnight and
    # saves after it owns a log named yesterday; comparing either guard against `date +%F`
    # then reports a step that ran as MISSING. Falls back to today when no log was accepted,
    # which keeps the map guard exactly as strict as it was.
    sr_sdate=$(printf '%s' "$logs" | sed -n 's|.*/\([0-9-]\{10\}\)_[0-9]*_session\.md$|\1|p' | sort | tail -1)
    [ -n "$sr_sdate" ] || sr_sdate=$(date +%Y-%m-%d)
    if [ "$n_logs" -gt 0 ]; then
        verdict ok "session log" "$(printf '%s' "$logs" | tr '\n' ' ')${sr_log_note:-}"
    else
        verdict MISSING "session log" "no new file under $project/sessions/, and no log named for today or yesterday was edited — Step 1 left no trace"
    fi

    # ── 2. wiki notes (Step 2) ───────────────────────────────────────────────
    w_new=$(_sr_sel "$sr_new" "$project/wiki/" <<<"$changes")
    w_mod=$(_sr_sel mod "$project/wiki/" <<<"$changes")
    n_wnew=$(_sr_count "$w_new"); n_wmod=$(_sr_count "$w_mod")
    # Conditional, so zero is ANSWER and not ok. Until 2026-08-19 the verdict was `ok` in
    # both branches — a green line, in the one command written to make a skipped step
    # visible, for the step whose own numbers say nothing happened. Its sibling below
    # (decision notes) already answered zero with ANSWER, and an asymmetry between two
    # conditional steps means one of them is wrong; the rule says which — a conditional
    # step with no trace is usually legitimate and must be answered in words. Answering
    # costs a sentence ("no note was worth writing this session") and buys the difference
    # between that and Step 2 never running.
    if [ "$sr_mode" = mtime ]; then
        if [ "$((n_wnew + n_wmod))" -gt 0 ]; then
            verdict ok "wiki" "$((n_wnew + n_wmod)) notes touched"
        else
            verdict ANSWER "wiki" "no note created or updated — say why in one line"
        fi
    elif [ "$((n_wnew + n_wmod))" -gt 0 ]; then
        verdict ok "wiki" "$n_wnew created, $n_wmod updated"
    else
        verdict ANSWER "wiki" "no note created or updated — say why in one line"
    fi

    # ── 3. decision notes (Step 2b) — conditional, and the one most often skipped ──
    d_new=$(printf '%s\n' "$w_new" | grep '/decision-[^/]*\.md$')
    n_dec=$(_sr_count "$d_new")
    if [ "$n_dec" -gt 0 ]; then
        verdict ok "decision notes" "$(printf '%s' "$d_new" | sed 's|.*/||' | tr '\n' ' ')"
    else
        verdict ANSWER "decision notes" "none created — say whether a decision was made and where it went"
    fi

    # ── 4. brain-version (Step 0b) — owed unconditionally ────────────────────
    # Equality of two strings, never an ordering: nine projects carry the literal `1.3`
    # left by an old template, and `1.3` against `v1.7.0-34-g0ad2e5c` is not a comparison
    # at all (preflight 19). The question here is only "was it re-stamped this save".
    pm="$pdir/_PROJECT.md"
    if [ ! -f "$pm" ]; then
        verdict MISSING "brain-version" "no _PROJECT.md at $pm — nothing to stamp"
    else
        stamped=$(_lc_fm "$pm" brain-version | tr -d '"')
        installed=$(brain_version)
        if ! _version_known "$installed"; then
            # Nothing to compare against: this copy was never installed (no VERSION file
            # next to the script — normal when running straight out of the repo). Naming
            # a MISSING here would be a verdict about the project drawn from a fact about
            # the caller, which is the "diagnosis whose premise was never checked" class.
            _sr_line "n/a" "brain-version" "the running copy reports no usable version ('${installed:-none}') — nothing to compare '$stamped' against"
        elif [ -z "$stamped" ]; then
            verdict MISSING "brain-version" "_PROJECT.md carries no brain-version: field; installed is $installed"
        elif [ "$stamped" = "$installed" ]; then
            verdict ok "brain-version" "$stamped"
        else
            # States the difference, never why it exists. The report knows the two values
            # differ; it does NOT know whether Step 0b ran — the stamp is also stale when
            # the package was updated since the last save, which is the normal case for a
            # project not touched today. Saying "Step 0b did not run" is a diagnosis whose
            # premise was never checked, the class preflight 19 exists for. Caught
            # 2026-08-16 by previewing the report against goprofi, where 0b had run fine.
            verdict MISSING "brain-version" "_PROJECT.md says '$stamped', installed is '$installed' — re-stamp it (Step 0b)"
        fi

        # Step 0b stamps TWO fields, and only one of them was ever checked here. Found
        # 2026-08-16 by the owner asking why a save had felt quick: that save had run
        # `stamp-field brain-version` and not `stamp-field updated`, and this report said
        # `ok` twice — once for the version, once for "_PROJECT.md updated", which only
        # means the file changed. On a fixture carrying `updated: 2020-01-01` the report
        # was equally green. Half a step, invisible, inside the very command written to
        # make skipped steps visible. The lint catches it later (stale-project compares
        # the record to the last session); at write time nothing did.
        upd=$(_lc_fm "$pm" updated)
        newest_log=$(printf '%s\n' "$logs" | sed 's|.*/||; s|_.*||' | LC_ALL=C sort | tail -1)
        if [ -z "$upd" ]; then
            verdict MISSING "updated" "_PROJECT.md carries no updated: field"
        elif [ -n "$newest_log" ] &&
             [ "$(printf '%s\n%s\n' "$upd" "$newest_log" | LC_ALL=C sort | head -1)" = "$upd" ] &&
             [ "$upd" != "$newest_log" ]; then
            # sort, never `[ a \< b ]`: that form fails in zsh with "condition expected",
            # and this package does not use a construct it forbids elsewhere just because
            # this file happens to run under bash.
            verdict MISSING "updated" "_PROJECT.md says '$upd', this session's log is '$newest_log' — stamp the date too (Step 0b)"
        else
            _sr_line ok "updated" "$upd"
        fi
    fi

    # ── 5. _PROJECT.md (Step 3) — owed unconditionally ───────────────────────
    if [ -n "$(_sr_sel any "$project/_PROJECT.md" <<<"$changes")" ]; then
        verdict ok "_PROJECT.md" "updated"
    elif [ -n "${sr_log_note:-}" ] && [ "$(_lc_fm "$vault/$project/_PROJECT.md" updated)" = "$sr_sdate" ]; then
        # The shape the log and the map already had: an earlier save of this session wrote
        # the file and committed it. Narrower than the map on purpose — `updated:` alone is
        # not enough, since another session may have saved this project earlier today; only
        # an EXTENDED log says that this save is not the session's first.
        verdict ok "_PROJECT.md" "written $sr_sdate by an earlier save of this session"
    else
        verdict MISSING "_PROJECT.md" "unchanged — Step 3 left no trace"
    fi

    # ── 6. taskboard (Step 4) ────────────────────────────────────────────────
    # "The file changed" is not evidence that the step's rule was kept. Step 4 says a
    # completed task MOVES to Done, and goprofi-voronka closed 406 items in place over three
    # months — `✅ Сделано 18.09` written as a heading where the work sat — while its Done
    # section was never filled once and every save of the period printed `ok` here. So an
    # item closed by THIS session and left outside Done is Step 4 not run, and says so.
    # This session's closures only, never the board's history: the old ones are
    # `closed-outside-done` in the lint, and a save cannot be failed for debt it did not
    # create. Compared against HEAD, which is the state before this save; under mtime there
    # is no such state, and a comparison that cannot be made is skipped, never guessed.
    if [ -n "$(_sr_sel any "$project/taskboard.md" <<<"$changes")" ]; then
        sr_left=""
        [ "$sr_mode" = git ] && [ -f "$pdir/taskboard.md" ] &&
            sr_left=$(_sr_closed_left "$vault" "$project/taskboard.md")
        if [ -n "$sr_left" ]; then
            verdict MISSING "taskboard" "$(_sr_count "$sr_left") item(s) closed this session and left outside Done — sweep-closed --apply for In progress, by hand elsewhere: $(head -1 <<<"$sr_left" | cut -c1-70)"
        else
            verdict ok "taskboard" "updated"
        fi
    elif [ ! -f "$pdir/taskboard.md" ]; then
        verdict ANSWER "taskboard" "no taskboard.md in this project — say whether one is due"
    else
        verdict ANSWER "taskboard" "unchanged — say whether nothing opened, closed or moved"
    fi

    # ── 7. architecture map (Step 5) — owed by code and mixed projects only ──
    ptype=$(_lc_fm "$pm" type)
    amap="$project/architecture-map.md"
    case "$ptype" in
        code|mixed)
            # `updated:` already carrying today is a trace in its own right, and the git
            # diff cannot see it: a map stamped in an earlier save of the SAME session was
            # committed then, so this save reads it as untouched. Identical to the session
            # log one step over — found the same day, by this report running on its own
            # save. Since the stamp means "confirmed accurate as of", a date of today IS
            # the confirmation, however many saves the session has made.
            if [ -n "$(_sr_sel any "$amap" <<<"$changes")" ]; then
                verdict ok "architecture map" "updated"
            elif [ "$(_lc_fm "$vault/$amap" updated)" = "$sr_sdate" ]; then
                verdict ok "architecture map" "already stamped $sr_sdate — confirmed in an earlier save of this session"
            elif [ ! -f "$vault/$amap" ]; then
                verdict MISSING "architecture map" "type: $ptype and no architecture-map.md exists"
            else
                # MISSING, not ANSWER, since 2026-08-29: Step 5 became UNCONDITIONAL for a
                # code or mixed project — only its rewriting half is conditional, and the
                # stamp is owed either way, because on this file `updated:` means "confirmed
                # accurate as of" rather than "changed on". Before that the step stamped
                # only after a rewrite while `map-stale` fired as soon as the newest session
                # log was younger than the stamp, so the finding fired by construction after
                # every session that touched no structure and the only way to clear it was
                # the stamp the step forbade. An ANSWER here would leave the new obligation
                # as prose, which is how this project shipped the same class three times.
                verdict MISSING "architecture map" "unchanged (type: $ptype) — Step 5 stamps updated: on a map it CONFIRMED, not only on one it rewrote; run map-check, it reads the code, not the map"
            fi ;;
        "") verdict ANSWER "architecture map" "_PROJECT.md declares no type: — say whether the map applies" ;;
        *)  _sr_line "n/a" "architecture map" "type: $ptype — Step 5 does not apply" ;;
    esac

    # ── 8. index.md (Step 6) — owed WHEN notes were created ──────────────────
    idx_touched=$(_sr_sel any "00-system/index.md" <<<"$changes")
    if [ -n "$idx_touched" ]; then
        verdict ok "index.md" "updated"
    elif [ "$n_wnew" -gt 0 ]; then
        verdict MISSING "index.md" "$n_wnew new notes and no entry in 00-system/index.md — Step 6 left no trace"
    else
        _sr_line "n/a" "index.md" "no new notes to register"
    fi

    # ── 9. connections.md (Step 7) ───────────────────────────────────────────
    if [ -n "$(_sr_sel any "00-system/connections.md" <<<"$changes")" ]; then
        verdict ok "connections.md" "updated"
    else
        verdict ANSWER "connections.md" "unchanged — say whether anything applies to another project"
    fi

    # ── 10. local conventions (Step 0c) ──────────────────────────────────────
    # The step that leaves the least trace of all: it does not write a file, it makes the
    # session write the right keys. So check the RESULT — does the new log carry the keys
    # this project's earlier logs carry? Keys only, never values: the same session wrote
    # `zone: root` on a log and `zone: backend` on a decision note, and a copied value is
    # silently wrong where an absent one is merely missing.
    if [ "$n_logs" -eq 0 ]; then
        _sr_line "n/a" "local conventions" "no new log to check the keys of"
    else
        newlog="$vault/$(printf '%s\n' "$logs" | head -1)"
        conv=$(_conv_keys "$pdir/sessions" '*_session.md' "$newlog")
        if [ -z "$conv" ]; then
            _sr_line "n/a" "local conventions" "fewer than 3 earlier logs — no convention to compare against"
        else
            have=$(_fm_keys_valued "$newlog")
            lack=""
            while read -r k; do
                [ -n "$k" ] || continue
                grep -qxF "$k" <<<"$have" || lack="$lack $k"
            done <<<"$conv"
            if [ -n "$lack" ]; then
                verdict MISSING "local conventions" "the new log lacks the key(s) its predecessors carry:$lack"
            else
                verdict ok "local conventions" "the new log carries every key its predecessors do"
            fi
        fi
    fi

    # ── vault context, not a step: when was the last scope-less lint ─────────
    # A project save compares only its own project BY DESIGN — the rule is that a run
    # reports only what it compared — so a neighbour's regression is seen by nobody until
    # somebody remembers `--all`. Measured 2026-09-04: nine of the fourteen baseline
    # writes since 08-03 came from sessions of this one project, i.e. the full pass
    # happens when its owner looks in, with gaps of up to twelve days. Measured again
    # 2026-09-09, five days on: one NEW finding and three grown, one of them 28 -> 164.
    #
    # Printed through `_sr_line` DIRECTLY, never through `verdict()`: this is not a step
    # of the save, it owes no trace, and routing it through the counters would let vault
    # maintenance change the exit code of a project's save. It carries the `base` verdict
    # for the same reason the measuring-mode line above does — neither is ok/MISSING/n/a.
    #
    # ⚠️ No threshold, deliberately, and this is the second place it must be said or the
    # next session adds one: an age here would fire on almost every save, which is the
    # signal this project has already had to cut five times.
    #
    # An absent record is not a fault: a vault sealed only by older code has none, and the
    # next scope-less `--seal` writes it. Saying MISSING there would be a verdict about
    # the vault drawn from a fact about the code that sealed it.
    sr_meta="$vault/00-system/lint-baseline.meta"
    if [ -f "$sr_meta" ]; then
        sr_mday=$(awk -F'\t' '$1 == "full-seal" { print $2; exit }' "$sr_meta")
        sr_mn=$(awk -F'\t' '$1 == "full-seal" { print $3; exit }' "$sr_meta")
        sr_me=$(_lc_epoch "${sr_mday:-}")
        if [ -n "$sr_me" ]; then
            sr_age=$(( ( $(date +%s) - sr_me ) / 86400 ))
            _sr_line base "full lint" "last scope-less seal: $sr_mday ($sr_age days ago, ${sr_mn:-?} findings)"
        else
            # A date the record carries but no `date(1)` here can parse. Say which fact is
            # missing rather than printing an age computed from nothing.
            _sr_line base "full lint" "last scope-less seal: ${sr_mday:-<no date in the record>} (age not computable here)"
        fi
    else
        _sr_line base "full lint" "no scope-less seal on record — the next \`/brain-lint --all\` will write one"
    fi

    # ── the line the session cannot skip reading ─────────────────────────────
    if [ "$sr_missing" -gt 0 ]; then
        printf 'save-report: %s step(s) left no trace, %s need a stated answer\n' "$sr_missing" "$sr_answer"
        return 2
    fi
    printf 'save-report: every owed step left a trace, %s need a stated answer\n' "$sr_answer"
    return 0
}

# ── catalog ──────────────────────────────────────────────────────────────────
# A generated index of the vault's notes: what exists, and — for decisions — what is
# still the authority.
#
# Borrowed from the nf-content skill stack (`catalog-records`), where the argument is
# stated plainly: read a compact catalogue and pull only the relevant records, instead
# of reading the base. Our open 🔴 task said the same thing from the other side — there
# is no path from a file to the notes about it, only a grep on a luckily remembered word.
#
# Two things had to change in the borrowing, and they are the reason this is not a copy:
#   * SCALE. Their catalogue indexes 52 records in 265 lines, so reading it whole is
#     cheap. We hold 511 notes (383 of them decisions), and goprofi-voronka alone has
#     220 — an index of everything would cost more than the grep it replaces. So the
#     default is a per-project summary (one line each) and the full list is per project.
#   * OWNERSHIP. Theirs is maintained by a skill and can therefore drift; their own
#     limitation 2.3.2 says it does not re-sync a record edited by hand. Ours is
#     GENERATED on every call and never stored, so it cannot drift — and it is not a
#     second copy of knowledge, which our own rule forbids.
# What it adds over `ls`: a decision's state. 383 decisions exist and some are retired;
# today the only way to know which is to open the file.
_cat_fm() {
    # Print `date<TAB>status` of one note, reading the frontmatter only: the first block
    # between the opening and closing `---`. The reference fields are NOT read here — they
    # can be lists, and a list is `_fm_refs`'s job (see there for what reading them on
    # one line cost).
    awk '
        NR == 1 && $0 != "---" { exit }
        NR > 1 && /^---[[:space:]]*$/ { exit }
        /^date:/         { sub(/^date:[[:space:]]*/, "");         d = $0 }
        /^status:/       { sub(/^status:[[:space:]]*/, "");       s = $0 }
        END { printf "%s\t%s\n", d, s }
    ' "$1" 2>/dev/null
}

# ── _fm_refs ─────────────────────────────────────────────────────────────────
# The note names a reference field (`supersedes`, `superseded-by`, `corrected-by`) holds,
# one per line as `key<TAB>name` — or, with -j, one line of the keys' values in argument
# order, TAB-separated, each a comma-joined list. Names arrive bare: quotes, `[[ ]]`, an
# `|alias` and `.md` are stripped; `~`, `null` and an empty list yield nothing.
#
# A field holds a LIST as often as a scalar — `/brain-save` prescribes one ("multiple
# corrections accumulate as a YAML list") — and the readers took the text after the colon
# on the same line. Measured 2026-09-29 across the vault, both list forms broke silently,
# in opposite directions:
#   * the flow form `[a.md, b.md]` was stripped as ONE value, so the `, ` between the names
#     read as whitespace in a name: a false `decision-field … carries prose` about two
#     notes that both exist (reported from live use in goprofi-voronka on 09-27);
#   * the block form (`key:` and `  - a.md` below it) read as EMPTY: 24 references in 13
#     notes of 6 projects were never checked by the lint, and `catalog`/`notes-for` dropped
#     `+corrected` from every such note — the marker whose whole job is to stop a reader
#     trusting a retracted fact.
# The second is the worse one: a false red gets reported, a check that never ran does not.
# One reader for all three callers, so the forms cannot be understood differently by the
# lint and by the listing.
#
# A flow list is split on commas OUTSIDE quotes: an element may be a quoted sentence, and
# splitting it would turn one prose value into several. Only the frontmatter at line 1 is
# read; a `---` further down is a rule in the body.
_fm_refs() {   # [-j] <file> <key>...
    _fr_join=0
    if [ "${1:-}" = "-j" ]; then _fr_join=1; shift; fi
    _fr_file="$1"; shift
    awk -v keys="$*" -v join="$_fr_join" '
        function clean(e,   f) {
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", e)
            f = substr(e, 1, 1)
            if (length(e) >= 2 && (f == "\"" || f == "\047") && substr(e, length(e), 1) == f)
                e = substr(e, 2, length(e) - 2)
            sub(/^\[\[/, "", e); sub(/\]\]$/, "", e); sub(/\|.*/, "", e); sub(/\.md$/, "", e)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", e)
            return (e == "~" || e == "null") ? "" : e
        }
        function add(k, e) {
            e = clean(e)
            if (e == "") return
            # Never `got[k] = (k in got) ? ... : e`: whether the left-hand element exists
            # before the right-hand test runs is up to the awk. gawk and macOS
            # /usr/bin/awk evaluate the right side first; mawk (stock awk on Debian and
            # Ubuntu) and busybox create the element first, so the test is always true and
            # every list opens with a comma — `superseded→,decision-x`. Measured 2026-12-06.
            if (!join) printf "%s\t%s\n", k, e
            else if (k in got) got[k] = got[k] "," e
            else got[k] = e
        }
        BEGIN { nk = split(keys, K, " ") }
        NR == 1 && !/^---[[:space:]]*$/ { exit }
        /^---[[:space:]]*$/ { c++; blk = ""; if (c == 2) exit; next }
        blk != "" && /^[[:space:]]*-([[:space:]]|$)/ {
            v = $0; sub(/^[[:space:]]*-[[:space:]]*/, "", v); add(blk, v); next
        }
        { blk = "" }
        {
            for (i = 1; i <= nk; i++) if (index($0, K[i] ":") == 1) break
            if (i > nk) next
            k = K[i]; v = substr($0, length(k) + 2)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            if (v == "") { blk = k; next }
            if (substr(v, 1, 1) != "[" || substr(v, 1, 2) == "[[") { add(k, v); next }
            v = substr(v, 2); sub(/\][[:space:]]*$/, "", v)
            cur = ""; q = ""
            for (j = 1; j <= length(v); j++) {
                ch = substr(v, j, 1)
                if (q != "") { if (ch == q) q = ""; cur = cur ch; continue }
                if (ch == "\"" || ch == "\047") { q = ch; cur = cur ch; continue }
                if (ch == ",") { add(k, cur); cur = ""; continue }
                cur = cur ch
            }
            add(k, cur)
        }
        END {
            if (!join) exit
            for (i = 1; i <= nk; i++) printf "%s%s", (i > 1 ? "\t" : ""), got[K[i]]
            printf "\n"
        }
    ' "$_fr_file" 2>/dev/null
}

catalog() {
    vault="${1:-}"; only="${2:-}"
    [ -d "$vault" ] || { echo "catalog: no vault at '${vault:-}'" >&2; return 1; }
    cd "$vault" || return 1

    projects=$(find . -name '_PROJECT.md' -not -path './.git/*' |
        sed 's|/_PROJECT.md$||; s|^\./||' | LC_ALL=C sort -u)
    # Empty input must fail, never print a clean catalogue: "no projects" and "I could not
    # enumerate them" are different facts and only one deserves an exit 0.
    if [ -z "$projects" ]; then
        echo "catalog: no _PROJECT.md anywhere under $vault — refusing to print an empty catalogue" >&2
        return 1
    fi
    if [ -n "$only" ]; then
        grep -qxFe "$only" <<<"$projects" ||
            { echo "catalog: no project '$only' in $vault" >&2; return 1; }
        projects="$only"
    fi

    if [ -z "$only" ]; then
        printf 'notes\tdecs\tinforce\tretired\tnewest\tproject\n'
        # `while read` over find, never `for f in $(find …)`: a filename with a space would
        # split into two words and the note would be read as two missing files.
        printf '%s\n' "$projects" | while IFS= read -r p; do
            [ -n "$p" ] && [ -d "$p/wiki" ] || continue
            n_all=0; n_dec=0; n_force=0; n_ret=0; dates=""
            while IFS= read -r f; do
                [ -n "$f" ] || continue
                n_all=$((n_all + 1))
                fm=$(_cat_fm "$f")
                d=$(printf '%s' "$fm" | cut -f1); s=$(printf '%s' "$fm" | cut -f2)
                case "$(basename "$f")" in
                    decision-*)
                        n_dec=$((n_dec + 1))
                        case "$s" in
                            superseded|deprecated) n_ret=$((n_ret + 1)) ;;
                            *) n_force=$((n_force + 1)) ;;
                        esac ;;
                esac
                case "$d" in
                    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) dates="$dates$d
" ;;
                esac
            done <<EOF
$(find "$p/wiki" -maxdepth 1 -name '*.md')
EOF
            # Newest date via sort, never `[ "$a" \> "$b" ]` — that form fails in zsh, and
            # this package does not use what it forbids others (taskboard, 2026-08-16).
            newest=$(printf '%s' "$dates" | grep -v '^$' | LC_ALL=C sort -r | head -1)
            printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$n_all" "$n_dec" "$n_force" "$n_ret" "${newest:-—}" "$p"
        done
        return 0
    fi

    # Per-project index: one line per note, newest first.
    p="$only"
    [ -d "$p/wiki" ] || { echo "catalog: $p has no wiki/ — nothing to index" >&2; return 1; }
    # Counted BEFORE the loop: the loop's output goes through a pipe to sort, so anything
    # it increments lives in a subshell and reads as 0 outside — the same defect that made
    # a prose-budget counter report `ok` for a section it never measured.
    n=$(find "$p/wiki" -maxdepth 1 -name '*.md' | grep -c .)
    if [ "$n" -eq 0 ]; then
        echo "catalog: $p/wiki holds no notes" >&2
        return 1
    fi
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        fm=$(_cat_fm "$f")
        d=$(printf '%s' "$fm" | cut -f1)
        s=$(printf '%s' "$fm" | cut -f2)
        refs=$(_fm_refs -j "$f" superseded-by corrected-by)
        sb=$(printf '%s' "$refs" | cut -f1)
        cb=$(printf '%s' "$refs" | cut -f2)
        base=$(basename "$f" .md)
        state=$(_standing "$base" "$s" "$sb" "$cb")
        printf '%s\t%s\t%s\n' "${d:-0000-00-00}" "$state" "$base"
    done <<EOF | LC_ALL=C sort -r
$(find "$p/wiki" -maxdepth 1 -name '*.md')
EOF
    return 0
}

_standing() {
    # The standing column of one note — the value `catalog` and `notes-for` both print.
    # One copy on purpose: two would drift, and "is this decision still the authority"
    # would get a different answer depending on which command was asked.
    #   $1 basename without .md · $2 status · $3 superseded-by · $4 corrected-by
    _st="-"
    case "$1" in
        decision-*)
            _st="${2:-?}"
            # A note can be in force AND carry a correction to one of its facts; the
            # marker says "trust it, but read the correction" and must not be lost in
            # a listing, or the reader is misled by exactly the note that was fixed.
            [ -n "$4" ] && [ "$4" != "~" ] && _st="${_st}+corrected"
            [ -n "$3" ] && [ "$3" != "~" ] && _st="${_st}→$(basename "$3" .md)"
            ;;
        *) [ -n "$2" ] && _st="$2" ;;
    esac
    printf '%s' "$_st"
}

# ── notes-for ────────────────────────────────────────────────────────────────
# What the vault knows about ONE file of code, asked before changing it. `catalog`
# answers "what does this project know"; this answers "what is there about
# bot/notifications/sweep.py". Found in live use in goprofi-voronka on 2026-08-15: about to
# edit a file, a session learnt of the three decisions and the invariant map about it only
# by grepping a luckily remembered word.
#
# The match is the path taken literally, as a substring: pass the most specific form the
# notes use. Not searched: sessions/ and archive-* (a record of what happened, not what
# holds), raw/ (sources — untrusted, and not knowledge), .git and .obsidian.
#
# Nothing found is a line on STDOUT and exit 2, never empty output: an empty stdout cannot
# tell "the vault knows nothing about this file" from a search that did not run, and that
# answer is the one this command exists to make trustworthy.
notes_for() {
    vault="${1:-}"; nf_target="${2:-}"; only="${3:-}"
    [ -d "$vault" ] || { echo "notes-for: no vault at '${vault:-}'" >&2; return 1; }
    [ -n "$nf_target" ] ||
        { echo "notes-for: no path given — notes-for <vault> <path> [--project <name>]" >&2; return 1; }
    cd "$vault" || return 1
    root="."
    if [ -n "$only" ]; then
        [ -f "$only/_PROJECT.md" ] || { echo "notes-for: no project '$only' in $vault" >&2; return 1; }
        root="$only"
    fi
    # `-e`: the path is data in an argument position, and one that starts with a dash
    # would be read as an option (the backfill-dates defect of 2026-09-04). `LC_ALL=C`:
    # a literal matches as bytes either way, while GNU grep under a UTF-8 locale can
    # report zero matches in a file carrying invalid UTF-8.
    hits=$(LC_ALL=C grep -rlF --include='*.md' --exclude='archive-*' \
               --exclude-dir=sessions --exclude-dir=raw --exclude-dir=.git --exclude-dir=.obsidian \
               -e "$nf_target" "$root" 2>/dev/null)
    rc=$?
    # 1 is "no match", the legitimate empty answer; above it grep itself failed, and that
    # must never be read as the vault knowing nothing.
    if [ "$rc" -gt 1 ]; then
        echo "notes-for: the search itself failed (grep exit $rc) — nothing was measured" >&2
        return 1
    fi
    if [ -z "$hits" ]; then
        printf 'none: no note mentions %s (scope: %s; sessions/, raw/, archive-* not searched)\n' \
            "$nf_target" "${only:-whole vault}"
        return 2
    fi
    printf '%s\n' "$hits" | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do
        [ -n "$f" ] || continue
        fm=$(_cat_fm "$f")
        s=$(printf '%s' "$fm" | cut -f2)
        refs=$(_fm_refs -j "$f" superseded-by corrected-by)
        sb=$(printf '%s' "$refs" | cut -f1); cb=$(printf '%s' "$refs" | cut -f2)
        printf '%s\t%s\n' "$(_standing "$(basename "$f" .md)" "$s" "$sb" "$cb")" "$f"
    done
    return 0
}

# ── map-check ────────────────────────────────────────────────────────────────
# Step 5 of /brain-save owed a stamp on every save and forbade stamping an unread map, so a
# session that changed no code had two ways to comply: read up to 77 KB to learn nothing, or
# report the step as skipped. Measured 2026-12-25 on transcripts of two machines: every map
# the saves left unstamped was exactly this — "the code did not change, I did not read it".
#
# What confirms a map is not the reading, it is that the code it describes did not move, and
# git knows that. So the map records the revision it was last checked against, one key per
# repository (`checked-<repo>`): a project may keep several repositories under one map, and a
# date shared by them would let a save in one confirm a commit nobody looked at in another.
map_check() {
    vault="${1:-}"; mc_p="${2:-}"; mc_dir="${3:-}"; mc_ok="${4:-}"
    [ -d "$vault" ] || { echo "map-check: no vault at '${vault:-}'" >&2; return 1; }
    [ -n "$mc_p" ] && [ -f "$vault/$mc_p/_PROJECT.md" ] ||
        { echo "map-check: no project '${mc_p:-}' in $vault" >&2; return 1; }
    mc_map="$vault/$mc_p/architecture-map.md"
    [ -f "$mc_map" ] || { echo "map-check: no architecture map at $mc_map — nothing to check, write it first" >&2; return 1; }
    mc_top=$(git -C "${mc_dir:-.}" rev-parse --show-toplevel 2>/dev/null)
    mc_head=$(git -C "${mc_dir:-.}" rev-parse --verify -q HEAD 2>/dev/null)
    if [ -z "$mc_top" ] || [ -z "$mc_head" ]; then
        echo "map-check: '${mc_dir:-.}' is not a git repository with a commit — nothing to compare; read the map whole, then stamp-field it" >&2
        return 1
    fi
    if [ "$mc_top" = "$(git -C "$vault" rev-parse --show-toplevel 2>/dev/null)" ]; then
        echo "map-check: '$mc_dir' is the vault, not the project's code — give the repository" >&2
        return 1
    fi
    # The name comes from the remote, so two machines with different folders share one key.
    mc_repo=$(git -C "$mc_top" remote get-url origin 2>/dev/null)
    [ -n "$mc_repo" ] || mc_repo="$mc_top"
    mc_repo=$(basename "$mc_repo" .git | LC_ALL=C tr -c 'A-Za-z0-9_\n-' '-')
    mc_key="checked-$mc_repo"
    mc_rev=$(_lc_fm "$mc_map" "$mc_key")
    mc_new="$mc_head"
    if [ -n "$mc_rev" ]; then
        if ! git -C "$mc_top" cat-file -e "$mc_rev^{commit}" 2>/dev/null; then
            mc_base=""
            mc_why="the map was checked against $mc_rev, which this checkout does not have: pull, or the history was rewritten"
        elif [ "$mc_rev" != "$mc_head" ] && git -C "$mc_top" merge-base --is-ancestor "$mc_head" "$mc_rev" 2>/dev/null; then
            # This checkout is BEHIND the checked revision: only its own edits can be news,
            # and the newer record must not be replaced by an older one.
            mc_base="$mc_head"; mc_new="$mc_rev"
        else
            mc_base="$mc_rev"
        fi
    else
        # First run: the last commit before the day the map was stamped. The day itself is
        # included on purpose — a commit made after the stamp would otherwise be lost.
        mc_u=$(_lc_fm "$mc_map" updated)
        mc_base=""
        case "$mc_u" in
            [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9])
                mc_base=$(git -C "$mc_top" rev-list -1 --before="$mc_u 00:00:00" HEAD 2>/dev/null) ;;
        esac
        mc_why="no revision recorded for $mc_repo, and no commit older than the map (updated: ${mc_u:-absent})"
    fi

    if [ "$mc_ok" = "--confirm" ]; then
        _mc_stamp || return 1
        echo "map-check: confirmed at $(printf '%.12s' "$mc_new") — recorded on your word that the rows were compared"
        return 0
    fi
    if [ -z "$mc_base" ]; then
        echo "map-check: LOOK — $mc_why"
        echo "  read the map whole, correct it, then run this again with --confirm"
        return 2
    fi

    # Committed since the base, plus whatever is in the tree now. One line per path.
    mc_diff=$(git -C "$mc_top" -c core.quotePath=false diff --name-status --no-renames "$mc_base" "$mc_head" 2>/dev/null) ||
        { echo "map-check: git could not compare $mc_base with HEAD — nothing was measured" >&2; return 1; }
    mc_list=$({ printf '%s\n' "$mc_diff"
                _git_changes "$mc_top" | LC_ALL=C awk '{
                    c = substr($0, 1, 2); s = "M"
                    if (c ~ /[?A]/) s = "A"; else if (c ~ /D/) s = "D"
                    print s "\t" substr($0, 4) }'
              } | LC_ALL=C awk -F '\t' 'NF > 1 && !seen[$2]++')
    mc_out=""
    if [ -n "$mc_list" ]; then
        # Prose counts only when the map names it. Code always counts: listed when it was
        # added, deleted or is named in the map, otherwise counted.
        mc_out=$(printf '%s\n' "$mc_list" | LC_ALL=C awk -F '\t' '
            FNR == NR { n++; st[n] = $1; p[n] = $2; b[n] = $2; sub(/.*\//, "", b[n]); next }
            { for (i = 1; i <= n; i++)
                  if (index($0, p[i])) { if (cf[i]++ < 5) full[i] = full[i] " " FNR }
                  else if (index($0, b[i])) { if (cb[i]++ < 5) base[i] = base[i] " " FNR } }
            END {
                for (i = 1; i <= n; i++) {
                    prose = (b[i] ~ /\.(md|txt)$/ || b[i] ~ /^(LICENSE|\.gitignore)$/)
                    if (prose && !cf[i]) { docs++; continue }
                    at = cf[i] ? full[i] : base[i]
                    if (st[i] == "M" && at == "") { quiet++; continue }
                    rows++
                    if (rows <= 40) print "  " st[i] "  " p[i] (at == "" ? "  (not in the map)" : "  map line" at)
                }
                if (rows > 40) print "  … and " (rows - 40) " more: this is a rewrite, read the map whole"
                print "@ " rows + 0 " " quiet + 0 " " docs + 0
            }' - "$mc_map")
        case "$mc_out" in *"@ "*) : ;; *) echo "map-check: the comparison did not run — nothing was measured" >&2; return 1 ;; esac
    fi
    mc_sum=$(printf '%s\n' "$mc_out" | sed -n 's/^@ //p')
    mc_rows=$(printf '%s' "$mc_sum" | cut -d' ' -f1); mc_quiet=$(printf '%s' "$mc_sum" | cut -d' ' -f2)
    mc_docs=$(printf '%s' "$mc_sum" | cut -d' ' -f3)
    if [ "${mc_rows:-0}" -eq 0 ] && [ "${mc_quiet:-0}" -eq 0 ]; then
        _mc_stamp || return 1
        echo "map-check: ok — no code changed in $mc_repo since $(printf '%.12s' "$mc_base") (${mc_docs:-0} prose file(s) the map does not name); stamped"
        return 0
    fi
    echo "map-check: LOOK — code changed in $mc_repo since $(printf '%.12s' "$mc_base"), the map is not stamped"
    printf '%s\n' "$mc_out" | grep -v '^@ '
    [ "$mc_quiet" -gt 0 ] && echo "  and $mc_quiet modified file(s) the map does not name"
    echo "  compare these rows only, rewrite what moved, then run this again with --confirm"
    return 2
}
_mc_stamp() {
    stamp_field "$mc_map" updated "$(date +%Y-%m-%d)" >/dev/null &&
        stamp_field "$mc_map" "$mc_key" "$mc_new" >/dev/null
}

# ── connections-add ──────────────────────────────────────────────────────────
# Insert one cross-project entry at the TOP of the knowledge-transfers section.
#
# Why the address is code and not an instruction. Step 7 of /brain-save said "add
# entry to connections.md" and gave the entry's format, but never said WHERE in the
# file it goes — so a session appended to the end, and the end of that file was
# inside a heading dated 2026-07-29. Measured 2026-08-17 on the live vault: 89
# August entries, three written that same day, sat under a July heading announcing a
# different topic, while the section a reader opens carried nothing newer than 08-16.
# The heading was wrong about its date, its size and its subject at once, and every
# save made it wronger. A format named in prose leaves "where" to be re-derived by
# every session; this one was re-derived wrongly for three weeks and nothing saw it,
# because appending to a file is never an error.
#
# It writes immediately, with NO --apply, deliberately unlike `archive`,
# `sweep-closed` and `backfill-dates`. Those move existing content and a dry run
# shows what would move; an append has nothing to preview but the line the caller
# just wrote. And a default that does nothing would fail twice here: the session
# reports the connection recorded, then `save-report` reads connections.md as
# unchanged and prints ANSWER — which that same session explains away as "nothing
# crossed into another project". That is the package's headline class, manufactured
# by its own defaults. One appended entry is small and reversible; a silent no-op
# that reads as success is not.
#
# Both section spellings are matched, never switched between: a live vault holds
# `## Перетоки знаний` while install.sh seeds `## Knowledge transfers`, and one run
# has to see both. A matched name is an identifier — new files write the English one.
connections_add() {
    file="${1:-}"; day="${2:-}"
    [ -f "$file" ] || { echo "connections-add: no connections file at '${file:-}'" >&2; return 1; }
    case "$day" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
        *) echo "connections-add: needs a date as YYYY-MM-DD, got '${day:-}'" >&2; return 1 ;;
    esac

    hdr=$(awk '/^## (Перетоки знаний|Knowledge transfers)/ { print FNR; exit }' "$file")
    # Refuse rather than create the section: a file without it is either the wrong
    # file or a vault whose registry was renamed, and appending a fresh heading to
    # either one buries the entry exactly as the defect above did.
    # The message names the English heading only: this file emits English data, and the
    # Russian spelling is matched by the pattern above, not spoken about. Check 36 caught
    # the first draft, which quoted both — a section name is an identifier, but a
    # sentence built around it is speech, and lib/ does not speak.
    [ -n "$hdr" ] ||
        { echo "connections-add: no '## Knowledge transfers' section in $file" >&2; return 1; }

    body=$(cat)
    # An empty entry must fail loudly. "The author had nothing to say" and "the
    # heredoc never reached the command" are different facts, and appending a bare
    # date would record the second as the first.
    [ -n "$(printf '%s' "$body" | tr -d '[:space:]')" ] ||
        { echo "connections-add: empty entry on stdin — nothing to add" >&2; return 1; }

    work="${TMPDIR:-/tmp}/brain-connadd.$$"
    mkdir -p "$work" || return 1
    printf '%s\n' "$body" | awk -v day="$day" '
        NR == 1 { sub(/^[ \t]+/, ""); sub(/^-[ \t]*/, ""); print "- " day " | " $0; next }
        { sub(/^[ \t]+/, ""); print ($0 == "" ? "" : "  " $0) }
    ' > "$work/entry"
    # A trailing blank inside the entry would double up against the file's own.
    awk 'BEGIN{n=0} {l[n++]=$0} END{while (n>0 && l[n-1]=="") n--; for (i=0;i<n;i++) print l[i]}' \
        "$work/entry" > "$work/entry.trim" && mv "$work/entry.trim" "$work/entry"

    head1=$(sed -n '1p' "$work/entry")
    # `-e` is load-bearing: the pattern starts with "- ", which grep reads as an option
    # otherwise. Caught by the fixture on the first run — the duplicate check reported
    # the error to stderr, added the duplicate anyway and exited 0.
    if LC_ALL=C grep -qxFe "$head1" "$file"; then
        echo "connections-add: refused — this exact entry is already in $(basename "$file")" >&2
        rm -rf "$work"; return 1
    fi

    n_before=$(grep -c '^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] |' "$file" || true)
    # Insert after the heading, and after the blank line that follows it if there is
    # one, so the result reads the same whether or not the file keeps that blank.
    nextline=$(sed -n "$((hdr + 1))p" "$file")
    at="$hdr"
    [ -z "$(printf '%s' "$nextline" | tr -d '[:space:]')" ] && at=$((hdr + 1))
    awk -v at="$at" -v ins="$work/entry" '
        { print }
        FNR == at {
            if (at == FNR && substr($0, 1, 3) == "## ") print ""
            while ((getline l < ins) > 0) print l
            print ""
        }
    ' "$file" > "$work/out" || { rm -rf "$work"; return 1; }

    n_after=$(grep -c '^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] |' "$work/out" || true)
    if [ "$n_after" -ne "$((n_before + 1))" ]; then
        echo "connections-add: refused — entry count went $n_before -> $n_after, expected one more" >&2
        rm -rf "$work"; return 1
    fi
    # Verify the POSITION, do not just claim it. Found by the negative test on check 46:
    # with the insertion point mutated to the end of the file, this command still printed
    # "added at the top of the section" — a true action carrying a false sentence, which
    # is the one thing a report here must never do.
    first_now=$(grep -m1 -Ee '^- [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] \|' "$work/out")
    if [ "$first_now" != "$head1" ]; then
        echo "connections-add: refused — the entry did not land first; top is: $first_now" >&2
        rm -rf "$work"; return 1
    fi
    cat "$work/out" > "$file" || { rm -rf "$work"; return 1; }
    rm -rf "$work"
    echo "connections-add: added at the top of the section, $n_after entries"
}

# ── lint-collect ─────────────────────────────────────────────────────────────
# Every check /brain-lint used to describe in prose, as code that actually runs.
#
# Why it moved: the prompt's checks were re-implemented from scratch by each
# session, so their false positives differed every run and could not be told from
# findings without reading each one by hand. Measured 2026-08-04 on the soak run:
# a from-scratch implementation of the decision-reference check produced 11
# findings, all 11 false — 9 `supersedes: ~` (YAML null, not a note name), one
# `corrected-by: ../sessions/...` (a relative path, the file is there), and one
# quotation of the legacy form inside a fenced block of the note documenting that
# very bug. Zero real. A step whose output cannot be compared between runs gives
# `lint-diff` nothing to diff.
#
# Output contract: one finding per line, `key<TAB>detail`. The key is stable —
# type plus object, never a changing number — and is what lint-diff compares.
# Keys must be unique; lint-diff refuses a set that repeats one.
#
# READ THIS BEFORE EDITING ANY printf BELOW. The two halves of a finding line are
# governed differently, and only one of them is safe to touch:
#   - the DETAIL (after the tab) is display text. Rewrite it freely, in English —
#     it is data a session renders, never a sentence shown to the owner as written.
#   - the KEY (before the tab) is a contract with `00-system/lint-baseline.txt`,
#     which lives in the vault and is shared across machines. Renaming one emits a
#     GONE for the old name and a NEW for the new one, for a finding that did not
#     change — a fabricated regression on one side and a fabricated fix on the
#     other, in the same run. Dropping a check silently retires every finding it
#     owned, which is indistinguishable from those findings being fixed.
#     So: changing a key is a deliberate act that must be announced to the user and
#     followed by an explicit re-seal, never folded into an unrelated edit.
# The rule was written only in `commands/brain-lint.md` until 2026-08-04 — read by
# the session RUNNING a lint, while keys are renamed by the session editing this
# file. A warning in the wrong file is not a warning.
#
# NOT moved here, deliberately: the full YAML parse. It needs PyYAML, and this
# package promises no external dependencies — `install.sh` ships SKILL.md,
# commands/ and lib/ only. It stays in preflight.sh, where PyYAML is a dev-only
# dependency of the release gate. What survives here is the structural subset
# that needs no parser: an unterminated block, the legacy double-colon form, an
# off-schema `status:`. Findings that leave with the parser: none today — the
# vault has been at 0 invalid blocks since 2026-07-22.
lint_collect() {
    vault="${1:-}"; only=""
    shift 2>/dev/null || true
    while [ $# -gt 0 ]; do
        case "$1" in
            --project) shift; only="${1:-}" ;;
            *) echo "lint-collect: unknown argument '$1'" >&2; return 1 ;;
        esac
        shift
    done
    if [ -z "$vault" ] || [ ! -d "$vault" ]; then
        echo "lint-collect: no vault at '${vault:-}'" >&2
        return 1
    fi
    cd "$vault" || return 1

    # An empty input must fail the check, never print a green. "Found nothing" and
    # "never looked" are different facts and only one of them deserves a pass —
    # this cost two weeks of a blind release gate twice already.
    # LC_ALL=C: the file list determines the order findings are emitted in, and the
    # baseline is a file compared across machines. Byte order is the same everywhere.
    ALL_MD=$(find . -name '*.md' -not -path './.git/*' | LC_ALL=C sort)
    if [ -z "$ALL_MD" ]; then
        echo "lint-collect: no markdown found under '$vault' — refusing to report a clean vault" >&2
        return 1
    fi

    # Scope for the file-level sweeps. Until now --project scoped only the per-project
    # loop, so a project-scoped lint still reported every other project's stale drafts
    # and missing backlinks — measured 2026-08-04: `--project nf-content` returned 12
    # findings about seven other projects. That is not a stricter check, it is a report
    # that does not mean what its header says, and it trains the reader to skim.
    # The one sweep that stays vault-wide is the ambiguous-link one, and by construction:
    # a bare link breaks because a name was duplicated ANYWHERE, so a scoped view of it
    # would produce only a lower bound. That exception is stated where it happens.
    # A scope matching nothing fails, never returns quiet: a typo'd project name would
    # otherwise read as a clean project.
    if [ -n "$only" ]; then
        SCOPED_MD=$(printf '%s\n' "$ALL_MD" | while read -r p; do
            [ "${p#./$only/}" != "$p" ] && echo "$p"
        done)
        if [ -z "$SCOPED_MD" ]; then
            echo "lint-collect: --project '$only' matched no markdown under $vault" >&2
            return 1
        fi
    else
        SCOPED_MD="$ALL_MD"
    fi

    LC_TMP=$(mktemp -d) || return 1
    mkdir -p "$LC_TMP/clean"
    # shellcheck disable=SC2064
    trap "rm -rf '$LC_TMP'" EXIT

    # Strip fenced blocks and inline code, keeping the line count intact so a hit's
    # line number still addresses the same line after cleaning.
    #
    # Two things a `sed 's/`[^`]*`//g'` per line gets wrong, both measured on this
    # vault: a fenced block removed with `next` shifts every later line number, and
    # an inline span that *wraps* across a newline leaves its tail looking like
    # prose — line 29 of the bare-wikilink decision note ends a span opened on line
    # 28, so a per-line strip paired the wrong backticks and kept a quoted
    # `[[_PROJECT]]` as if it were a live link. Carrying the in-code flag across
    # lines is what fixes it; sed cannot, being line-oriented by construction.
    _lc_strip() {
        awk '
            /^[[:space:]]*```/ { fence = !fence; print ""; next }
            fence { print ""; next }
            # An inline span cannot cross a blank line in markdown, so reset there.
            # Without the reset a single unpaired backtick anywhere flips the reading
            # of the whole rest of the file: measured on 00-system/connections.md,
            # 831 inline backticks — an odd count — turned two quoted examples on
            # lines 319 and 1413 into "live" links. Bounding the state to a paragraph
            # keeps multi-line spans working and confines the damage to one paragraph.
            !NF { incode = 0; print ""; next }
            {
                n = split($0, part, "`"); out = ""
                for (i = 1; i <= n; i++) {
                    if (!incode) out = out part[i]
                    if (i < n) incode = !incode
                }
                print out
            }' "$1"
    }
    _lc_clean() {  # cached cleaned copy of a file; prints its path
        c="$LC_TMP/clean/$(printf '%s' "$1" | tr '/.' '__')"
        [ -f "$c" ] || _lc_strip "$1" > "$c"
        printf '%s\n' "$c"
    }
    TODAY=$(date +%s)

    # ── inventory ────────────────────────────────────────────────────────────
    # The registry is the authority on what a project is, not the filesystem
    # layout. Measured 2026-08-04: `find -maxdepth 2` sees 6 projects, the
    # registry lists 11, and a hand-built list produced 10 — `nf-content/MWR-Dima`
    # is nested inside another project, so every per-project check had silently
    # skipped it while the file-level sweeps saw it all along. A baseline whose
    # key set depends on how a session happened to enumerate projects reports the
    # difference as a regression.
    REG="00-system/index.md"
    REG_P=""
    [ -f "$REG" ] && REG_P=$(grep -oE '\[\[[^]|]*_PROJECT[^]]*\]\]' "$REG" |
        sed 's/\[\[//; s/\]\]//; s/|.*//; s|/_PROJECT$||' | LC_ALL=C sort -u)
    FS_P=$(find . -name '_PROJECT.md' -not -path './.git/*' |
        sed 's|/_PROJECT.md$||; s|^\./||' | LC_ALL=C sort -u)
    if [ -z "$FS_P" ]; then
        echo "lint-collect: no _PROJECT.md anywhere — refusing to report a clean vault" >&2
        return 1
    fi
    # These lists come from the FILESYSTEM, one path per line, so they are read line by
    # line and never word-split. `for p in $FS_P` split them on spaces and expanded globs:
    # measured 2026-08-19, a project directory named `my project` produced six fabricated
    # keys — project-unregistered, registry-stale and project-missing, twice each, for the
    # halves `my` and `project` — while the vault-wide sweeps in the same run named it
    # correctly, so the report contradicted itself; and a directory named `pj-*` beside
    # `pj-a` emitted the same key twice, which makes `lint-diff` refuse the whole run with
    # "keys are not unique", blaming the key design rather than the filename. The rule
    # about unquoted word-splitting was already written for prompt blocks (preflight 18);
    # nothing was checking `lib/`, where the input is untrusted vault content.
    while IFS= read -r p <&3; do
        [ -n "$p" ] || continue
        grep -qxF "$p" <<<"$REG_P" || \
            printf 'project-unregistered:%s\tin the vault, absent from %s\n' "$p" "$REG"
    done 3<<EOF
$FS_P
EOF
    while IFS= read -r p <&3; do
        [ -n "$p" ] || continue
        [ -f "$p/_PROJECT.md" ] || \
            printf 'registry-stale:%s\tlisted in %s, no such file\n' "$p" "$REG"
    done 3<<EOF
$REG_P
EOF
    PROJECTS="$FS_P"
    [ -n "$only" ] && PROJECTS="$only"

    # ── per project ──────────────────────────────────────────────────────────
    # A project that is not `active` is not held to the freshness rules. The schema is
    # `active` (the default when the field is absent) against anything else — `reference`,
    # `paused`, `archived` all mean the same thing to the tool: no work is expected here,
    # so "no work happened" is not a finding. The distinction between them is for the
    # reader, exactly as with a decision note's status.
    # The exclusion is never silent: excluded projects are named in the output, because a
    # check that quietly looks at less than it claims is the defect this file exists for.
    # Live case that forced this: puzzlebot-voronka is kept as a knowledge source for
    # goprofi-voronka and is deliberately not developed — reporting it as stale every run
    # is noise that cannot be acted on.
    NOT_ACTIVE=""
    while IFS= read -r P <&3; do
        [ -n "$P" ] || continue
        st=$(_lc_fm "$P/_PROJECT.md" status)
        case "$st" in
            ""|active) : ;;
            *) NOT_ACTIVE="$NOT_ACTIVE $P($st)" ;;
        esac
    done 3<<EOF
$PROJECTS
EOF
    [ -n "$NOT_ACTIVE" ] &&
        printf 'scope-note:not-active\tfreshness checks skipped for:%s\n' "$NOT_ACTIVE"

    # ── documents with a lifecycle, which live outside wiki/ and sessions/ ────
    # A brief, an audit request, a verification plan: not a wiki note (it dies when its
    # run closes) and not a session log (it is an instruction, not an account). Nothing
    # watched them. Measured 2026-08-16: two verification briefs stood at `status: open`
    # for twelve days while _PROJECT.md already announced their runs closed; 2026-08-17:
    # the Autopilot brief did the same for two days, and the brief's own text warns
    # against exactly that. A field has to be remembered; that is the whole defect.
    #
    # This is deliberately an INVENTORY, not a threshold. Measured before writing it:
    # the whole vault holds six such documents and five are already in a final state, so
    # a warning would fire on one draft that the baseline already carries — and a brief
    # legitimately stays open for weeks, which makes age the wrong measure (the same
    # reason `stale-project` stopped counting days). Printing the state of each on every
    # lint makes "open while the work is done" visible without inventing a deadline.
    # `scope-note:`-shaped key so the detail can change without a fake NEW/GONE.
    LIFECYCLE=""
    while IFS= read -r P <&3; do
        [ -n "$P" ] || continue
        while IFS= read -r lf; do
            [ -n "$lf" ] || continue
            case "$(basename "$lf")" in
                _PROJECT.md|taskboard.md|architecture-map.md|CLAUDE.md) continue ;;
            esac
            lst=$(_lc_fm "$lf" status)
            [ -n "$lst" ] || continue
            # `accepted`/`stable` mark knowledge, not a process — a concept note carries
            # them and has no lifecycle to report.
            case "$lst" in accepted|stable) continue ;; esac
            lcl=$(_lc_fm "$lf" closed)
            LIFECYCLE="$LIFECYCLE ${lf#./}=$lst${lcl:+@$lcl}"
        done <<EOF
$(find "$P" -maxdepth 2 -name '*.md' -not -path "*/wiki/*" -not -path "*/sessions/*" 2>/dev/null)
EOF
        # Inside wiki/ the declaration is `type:`, and it has to be, because the two
        # cheaper traits were killed by measurement. `status:` is carried by 56 ordinary
        # synthesis notes (measured 2026-08-19), so a rule reading it would sweep them all;
        # `tags:` is no better — measured 2026-08-29, `audit` sits on five ordinary
        # goprofi notes ABOUT audits as well as on cadrika's five audit requests, so the
        # same tag names a document and a note about one. `type:` is carried by nobody
        # else: four files in the whole vault, all four genuine documents with a process.
        # Same conclusion the 08-19 measurement reached and the delta's magnitude rule
        # reached independently — a trait is DECLARED, never inferred.
        while IFS= read -r lf; do
            [ -n "$lf" ] || continue
            ltp=$(_lc_fm "$lf" type)
            [ -n "$ltp" ] || continue
            lst=$(_lc_fm "$lf" status); lcl=$(_lc_fm "$lf" closed)
            LIFECYCLE="$LIFECYCLE ${lf#./}=${ltp}${lst:+/$lst}${lcl:+@$lcl}"
        done <<EOF
$(find "$P/wiki" -maxdepth 1 -name '*.md' 2>/dev/null)
EOF
    done 3<<EOF
$PROJECTS
EOF
    [ -n "$LIFECYCLE" ] &&
        printf 'scope-note:lifecycle-docs\tstate is a field, not a location — verify each against the work:%s\n' "$LIFECYCLE"

    while IFS= read -r P <&3; do
        [ -n "$P" ] || continue
        f="$P/_PROJECT.md"
        [ -f "$f" ] || { printf 'project-missing:%s\tno _PROJECT.md\n' "$P"; continue; }
        p_status=$(_lc_fm "$f" status)
        case "$p_status" in ""|active) p_active=1 ;; *) p_active=0 ;; esac

        cur=$(_budget_current "$f")
        sess=$(_budget_sessions "$f")
        ffc=$(_budget_ffc "$f")
        [ "$cur" -gt "$BUDGET_CURRENT" ] && printf 'current-state:%s\t%s lines against ~%s — Current state holds status and open blockers only\n' "$P" "$cur" "$BUDGET_CURRENT"
        [ "$sess" -gt "$BUDGET_SESSIONS" ] && printf 'session-list:%s\t%s entries against ~%s — drop the oldest, the account stays in sessions/\n' "$P" "$sess" "$BUDGET_SESSIONS"
        [ "$ffc" -gt "$BUDGET_FFC" ] && printf 'ffc-budget:%s\t%s lines against ~%s — For future Claude\n' "$P" "$ffc" "$BUDGET_FFC"
        # The detail opens with the magnitude, so a file that keeps growing reads WORSE.
        prd=$(_budget_project_read "$f")
        [ "$prd" -gt "$BUDGET_PROJECT_READ" ] && printf 'project-read:%s\t%s KB against ~%s — the whole file is read at every session start\n' "$P" "$prd" "$BUDGET_PROJECT_READ"

        # A bullet in `Current state` that runs three lines or more is no longer a state —
        # it is an account of something, and an account without a `[[link]]` has no owner
        # elsewhere, which is how a recap ends up living in the one file that must not hold
        # recaps ([[decision-project-md-links-not-duplicates-wiki…]]).
        #
        # Length is the discriminator, and that is a measurement rather than taste: asking
        # every bullet for a link reports 16 across the vault and would fire on a one-line
        # status ("1.8.0 in progress, steps 1-4 closed") that legitimately cites nothing;
        # asking only the long ones reports exactly **1** in the whole vault today. Borrowed
        # from nf-content, where the obligation to link is attached to a record TYPE whose
        # purpose is to point at detail rather than restate it, never to every line.
        retell=$(awk '
            /^## (Current state|Статус)/ { f = 1; next }
            /^## / { f = 0 }
            f && /^- / {
                if (n > 0 && lines >= 3 && !haslink) bad++
                n++; lines = 1; haslink = ($0 ~ /\[\[/); next
            }
            f && n > 0 { lines++; if ($0 ~ /\[\[/) haslink = 1 }
            END { if (n > 0 && lines >= 3 && !haslink) bad++; print bad + 0 }
        ' "$f")
        [ "$retell" -gt 0 ] && printf 'retelling-no-source:%s\t%s bullet(s) of 3+ lines carry no [[link]] — an account needs an owner elsewhere\n' "$P" "$retell"

        upd=$(_lc_fm "$f" updated)
        if [ -z "$upd" ]; then
            printf 'missing-updated:%s\t_PROJECT.md has no updated: field\n' "$P"
        else
            us=$(_lc_epoch "$upd")
            if [ -z "$us" ]; then
                echo "lint-collect: cannot parse date '$upd' in $f (no working date(1))" >&2
                return 1
            fi
            # THE RECORD LAGGING THE WORK, not the calendar. This used to fire at 14 days
            # since the last `updated:`, which measures how recently the owner chose to
            # work on a project — not whether anything is wrong with it. Measured
            # 2026-08-16 on the live vault: 7 findings, all noise. Six of those projects
            # are simply not the current priority ("I work by need, not by schedule") and
            # the seventh is kept as a reference source; every one of them had
            # `updated:` exactly equal to the date of its own last session, i.e. every
            # record was correct. A finding nobody can act on trains the reader to skim.
            # What IS worth reporting is the opposite direction: a session was written and
            # the project file was not updated with it — the save skipped Step 0b, or the
            # file was edited by hand. That is the same class `save-report` catches at
            # write time, caught here for every machine and every past save.
            last_s=$(find "$P/sessions" -name '*_session.md' 2>/dev/null |
                     sed 's|.*/||; s|_.*||' | LC_ALL=C sort | tail -1)
            if [ -n "$last_s" ] && [ "$p_active" -eq 1 ]; then
                ls_e=$(_lc_epoch "$last_s")
                if [ -n "$ls_e" ] && [ "$ls_e" -gt "$us" ]; then
                    printf 'stale-project:%s\tlast session %s, _PROJECT.md updated %s — the save did not stamp it\n' \
                        "$P" "$last_s" "$upd"
                fi
            fi
        fi

        tb="$P/taskboard.md"
        if [ -f "$tb" ]; then
            # Both markers, always: projects use `- [x]` and `- ✅` interchangeably
            # and a counter that knows one reports zero for a project using the other.
            # Count inside Done only — a closed sub-item under an open task is not
            # an archivable entry (65 file-wide against 5 in Done, measured).
            dn=$(_budget_done "$tb")
            prog=$(_budget_prog "$tb")
            # The detail names the ACTIONABLE part: archive only moves dated entries,
            # and "archive it" is useless advice when not one entry carries a date.
            dnd=$(_budget_done_dated "$tb")
            [ "$dn" -gt "$BUDGET_DONE" ] && printf 'taskboard-done:%s\t%s closed entries in Done, %s dated — archive can move only those\n' "$P" "$dn" "$dnd"
            # Counted on the largest block, never on the sum — see `_budget_prog`.
            if [ "$prog" -gt "$BUDGET_PROG" ]; then
                pw=$(_budget_prog_where "$tb")
                printf 'taskboard-inprogress:%s\t%s open items in one block%s\n' "$P" "$prog" \
                       "${pw:+ — $pw}"
            fi
            # What a session reads at start, in KB — see `_budget_read`. The detail opens
            # with the magnitude, so a board that keeps growing reads WORSE, not "known".
            rd=$(_budget_read "$tb")
            [ "$rd" -gt "$BUDGET_READ" ] &&
                printf 'taskboard-read:%s\t%s KB above Backlog — read in full at every session start\n' "$P" "$rd"
            # A closed item outside Done is filed by nobody, ever. `sweep-closed` walks
            # `In progress` by construction — right for its job, since that is the section
            # the threshold measures — so a task ticked in `Backlog` stays there for good.
            # Measured 2026-08-29: 52 such items on this board alone (508 lines of Backlog),
            # 28 in goprofi, 23 and 20 in the dimarch pair — against an estimate of seven
            # made on 08-19 by reading for another purpose. Deliberately a FACT and not a
            # threshold: the queue is not debt, and a size threshold on Backlog has been
            # refused here on the same grounds a fifth time. It names the sections so the
            # answer is actionable without opening the file.
            #
            # TWO sections are exempt, not one, and the second was missing until
            # 2026-09-04: `Done`, which `archive` files, and `In progress`, which
            # `sweep-closed` files — the very sentence three lines above. Counting
            # `In progress` made the finding's own claim ("nothing files them") false
            # about every item it named there, and inflated the count by the whole
            # section: `goprofi-voronka` read 91 against a baseline of 28, the 63
            # difference being exactly its ticked items in `In progress`. Nothing saw it
            # for six days because the defect needs a board that has ticked items there
            # and has not run `sweep-closed`, and no board had any when the check
            # shipped — which is also why the declared measurement above (52/28/23/20)
            # is a Backlog-only count that the code never actually computed. The exempt
            # list is the sections a TOOL reaches; a section reached by nobody is the
            # finding.
            #
            # Each section carries its size, largest first, and the tail is folded. The
            # names alone did not make the number actionable: on 2026-09-10 goprofi's 164
            # were 98 in a session plan, ~28 in sections its owner keeps AS done and 19 in
            # Backlog — three different answers under one figure, and by 09-15 the detail
            # was 40 headings in one line (275 items). The order is sorted, never left to
            # `for (k in …)`: that order is the awk build's, the detail is written into the
            # shared baseline, and it already flipped there with the set unchanged —
            # `Backlog, 🚨 Блокеры…` sealed 08-30, `🚨 Блокеры…, Backlog` 09-04. Ties break
            # on the name under LC_ALL=C for the same reason. The total stays the leading
            # number, because this type is counted (LINT_COUNTED) and WORSE reads it there.
            cod=$(awk '/^## / { f = ($0 ~ /^## (Done|Завершено|In progress|В работе)/); if (!f) s = $0; next }
                       !f && /^-[[:space:]]*(\[x\]|✅)/ { n[s]++ }
                       END { for (k in n) { h = k; sub(/^#+[[:space:]]*/, "", h)
                                            if (h == "") h = "(before any section)"
                                            print n[k] "\t" h } }' "$tb" |
                  LC_ALL=C sort -t $'\t' -k1,1nr -k2,2 |
                  awk -F '\t' -v k=5 '{ t += $1
                                        if (NR <= k) s = s (s ? ", " : "") $2 " (" $1 ")"
                                        else { m++; r += $1 } }
                                      END { if (m) s = s ", +" m " more sections (" r " items)"
                                            print (t + 0) "\t" s }')
            cod_n=${cod%%	*}; cod_s=${cod#*	}
            [ "$cod_n" -gt 0 ] && printf 'closed-outside-done:%s\t%s closed items outside Done — nothing files them: %s\n' "$P" "$cod_n" "$cod_s"
        fi

        am="$P/architecture-map.md"
        [ "$p_active" -eq 0 ] && am=""   # not active: no work, so no map drift to report
        if [ -f "$am" ]; then
            mu=$(_lc_fm "$am" updated)
            ls_=$(find "$P/sessions" -maxdepth 1 -name '*_session.md' 2>/dev/null |
                  sed 's|.*/||' | cut -c1-10 | LC_ALL=C sort | tail -1)
            if [ -n "$mu" ] && [ -n "$ls_" ]; then
                a=$(_lc_epoch "$mu"); b=$(_lc_epoch "$ls_")
                [ -n "$a" ] && [ -n "$b" ] && [ "$b" -gt "$a" ] && \
                    printf 'map-stale:%s\tmap %s against session %s\n' "$P" "$mu" "$ls_"
            fi
        fi

        _lc_keys "$P/sessions" '*.md' "$P/sessions"
        _lc_keys "$P/wiki" 'decision-*.md' "$P/decisions"
    done 3<<EOF
$PROJECTS
EOF

    # ── stale drafts ─────────────────────────────────────────────────────────
    # Days elapsed is a freshness measure, so a project that is not `active` is exempt
    # here exactly as in the per-project loop. Until 2026-10-30 it was not: the exemption
    # was written for `stale-project` and `map-stale` and this sweep, sitting outside that
    # loop, never learned it — `nf-content` (status: reference) carried two drafts at 108
    # days while `scope-note:not-active` said freshness was skipped for it. The owner is
    # the DEEPEST project holding the file: the live vault nests an active
    # `nf-content/MWR-Dima` inside the parked `nf-content`, and its drafts still count.
    printf '%s\n' "$SCOPED_MD" | grep -v '/raw/' | while read -r p; do
        [ "$(_lc_fm "$p" status)" = "draft" ] || continue
        d=$(_lc_fm "$p" date); [ -n "$d" ] || continue
        ds=$(_lc_epoch "$d"); [ -n "$ds" ] || continue
        owner=""
        while IFS= read -r P; do
            [ -n "$P" ] || continue
            case "${p#./}" in "$P"/*) [ "${#P}" -gt "${#owner}" ] && owner="$P" ;; esac
        done <<EOF
$FS_P
EOF
        if [ -n "$owner" ]; then
            case "$(_lc_fm "$owner/_PROJECT.md" status)" in ""|active) : ;; *) continue ;; esac
        fi
        days=$(( (TODAY - ds) / 86400 ))
        [ "$days" -gt 14 ] && printf 'stale-draft:%s\t%s days\n' "$(echo "${p#./}" | sed 's|\.md$||')" "$days"
    done

    # ── decision-note schema ─────────────────────────────────────────────────
    # `~` is YAML null, not a filename; a value may be a relative path; and the
    # legacy form is quoted inside the note that documents it. All three produced
    # false positives on the 2026-08-04 soak run — the whole reason this is code.
    # Matched by FILENAME, not by folder: a decision note is a decision note wherever it
    # lives. Measured 2026-08-17 on a fixture — with the old `/wiki/decision-` filter, a
    # note in `00-shared/concepts/` carrying an off-schema status was invisible, while
    # `frontmatter` and `ambiguous-link` (vault-wide sweeps) saw the same folder fine. Zero
    # live instances today (no decision-* outside wiki/), so this closes a gap between the
    # report's claim of "entire vault" and what part of it was actually read, rather than
    # fixing a present defect. `raw/` stays excluded: it is untrusted input, not our record.
    printf '%s\n' "$SCOPED_MD" | grep -Ee '/decision-[^/]*\.md$' | grep -v '/raw/' | while read -r p; do
        st=$(_lc_fm "$p" status)
        case "$st" in
            accepted|superseded|deprecated) ;;
            "") printf 'decision-schema:%s\tno status:\n' "${p#./}" ;;
            *)  printf 'decision-schema:%s\tstatus off-schema: %s\n' "${p#./}" "$st" ;;
        esac
        # legacy one-line form, frontmatter only (a fenced quote of it is not one)
        awk '/^---[[:space:]]*$/ { c++; next } c == 1 && /^status:[[:space:]]*superseded-by:/ { found = 1 }
             END { exit !found }' "$p" && \
            printf 'decision-legacy:%s\tone-line status: superseded-by: — invalid YAML\n' "${p#./}"
        for k in supersedes superseded-by corrected-by; do
            # Every element of the field, whatever its form — scalar, flow list, block
            # list. Reading the text after the colon as ONE value called a two-name list
            # prose and never saw a block list at all; `_fm_refs` says what that cost.
            refs=$(_fm_refs "$p" "$k" | cut -f2)
            [ -n "$refs" ] || continue
            prose=""; missing=""
            while IFS= read -r v; do
                # An identifier field holds an identifier and nothing else. A note name is
                # kebab-case by rule, so whitespace in the value means prose got in, and
                # the right finding is about the SCHEMA — reporting `does not exist` there
                # is a false claim about the target, which usually exists. Measured
                # 2026-09-04 across the whole vault: 68 non-empty values in these three
                # fields, exactly ONE with whitespace: a `supersedes:` in goprofi holding
                # the note name followed by a parenthesised sentence saying which half of
                # the old decision it reversed. Its target was on disk the whole time
                # while the lint called it missing — a false claim about existence on a
                # true defect of schema, which sends the reader to recreate a note instead
                # of trimming a field. The value is not quoted here: it is Russian, and a
                # comment in a shipped script is read by strangers. Same hedge CLAUDE.md
                # already bans in `status:`, moved one field over: the degree of a partial
                # supersession belongs in the new note's body, which in that case already
                # carried it. `continue` so one defect yields one finding, never both.
                case "$v" in
                    *[[:space:]]*) prose="${prose:+${prose}, }${v}"; continue ;;
                esac
                base="${v##*/}"
                # Output into a variable, not `find | grep -q .`: under pipefail grep -q
                # exits on the first line, find dies of SIGPIPE with 141, and the pipeline
                # status then says "not found" about a file that exists. It fires exactly
                # where a basename is duplicated — the very class this vault carries
                # (see ambiguous-link).
                hits=$(find . -name "$base.md" -not -path './.git/*')
                [ -n "$hits" ] || missing="${missing:+${missing}, }${v}"
            done <<EOF
$refs
EOF
            # The key names the note AND the field, and each field owes at most ONE
            # finding of each type however many elements it lists — the elements go into
            # the detail. This loop runs over three fields and keyed on the note alone
            # once, so a note with two broken references emitted the same key twice — and
            # a duplicate key is not a cosmetic problem here: the uniqueness guard at the
            # top of `lint-diff` refuses the run, so one such note anywhere in the vault
            # would take the delta down for every project on every machine. Found
            # 2026-09-04 while adding the sibling emitter below; a list with two broken
            # elements would have been the third way in. `#field` and not a second colon:
            # the scope filter reads the object as everything after the FIRST colon.
            [ -z "$prose" ] || \
                printf 'decision-field:%s#%s\tcarries prose, not an identifier: %s\n' "${p#./}" "$k" "$prose"
            [ -z "$missing" ] || \
                printf 'decision-ref:%s#%s\t%s does not exist\n' "${p#./}" "$k" "$missing"
        done
    done

    # ── frontmatter structure (no parser needed) ─────────────────────────────
    printf '%s\n' "$SCOPED_MD" | while read -r p; do
        [ "$(head -1 "$p")" = "---" ] || continue
        awk 'NR == 1 { next } /^---[[:space:]]*$/ { ok = 1; exit } END { exit ok }' "$p" && \
            printf 'frontmatter:%s\tblock not terminated\n' "${p#./}"
    done

    # ── ambiguous bare links ─────────────────────────────────────────────────
    # A link breaks by the *existence of a duplicate name anywhere*, so this runs
    # over the whole vault whatever the scope: a name unique when the link was
    # written stops being unique the moment another project reuses the basename,
    # and every already-correct link in the older project turns ambiguous with no
    # edit to it. sessions/ and archive-* are history and are not rewritten.
    printf '%s\n' "$ALL_MD" | sed 's|.*/||; s|\.md$||' | LC_ALL=C sort | uniq -d > "$LC_TMP/dup"
    : > "$LC_TMP/amb"
    while read -r name; do
        [ -n "$name" ] || continue
        grep -rnF --include='*.md' "[[$name]]" . 2>/dev/null |
            grep -v '/sessions/' | grep -v '/archive-' |
            while IFS= read -r hit; do
                hf=${hit%%:*}; rest=${hit#*:}; ln=${rest%%:*}
                # A quoted example inside a note that documents this very bug is not
                # a link. Check the *line*, not the file: this vault explains the bug
                # in prose, so a file almost always contains both forms — a file-wide
                # test passes every hit in it. And never just drop lines containing a
                # backtick: a real bare link and an unrelated backtick share a line
                # often enough (confirmed live in goprofi-voronka/_PROJECT.md).
                grep -qF "[[$name]]" <<<"$(sed -n "${ln}p" "$(_lc_clean "$hf")")" || continue
                echo "${hf#./}" >> "$LC_TMP/amb"
            done
    done < "$LC_TMP/dup"
    # One key per file, count in the detail: the key must be stable, and a per-hit
    # key would repeat — lint-diff refuses a set with duplicate keys.
    LC_ALL=C sort "$LC_TMP/amb" | uniq -c | while read -r n hf; do
        printf 'ambiguous-link:%s\t%s bare links\n' "$hf" "$n"
    done

    # ── links per wiki note ──────────────────────────────────────────────────
    printf '%s\n' "$ALL_MD" | while read -r p; do cat "$(_lc_clean "$p")"; done |
        grep -oE '\[\[[^]|]+' | sed 's/^\[\[//; s|.*/||' | LC_ALL=C sort | uniq -c > "$LC_TMP/inc"
    : > "$LC_TMP/links"
    printf '%s\n' "$SCOPED_MD" | grep '/wiki/' | while read -r p; do
        base=$(basename "$p" .md)
        # An archive is a registry the tool writes, not a note somebody authored. The name
        # is a weaker signal than a declaration and stays only because existing archives
        # predate `type:`; a new one declares `type: archive` and is caught below.
        case "$base" in archive-*) continue ;; esac
        # A document with a process is not a wiki note: it is an instruction that dies with
        # its run, so a backlink to _PROJECT says nothing about it and a sibling link would
        # be invented to satisfy a count — which this project forbids in so many words.
        # It is reported by state in the lifecycle inventory above instead.
        [ -n "$(_lc_fm "$p" type)" ] && continue
        proj=$(printf '%s' "${p#./}" | sed 's|/wiki/.*||')
        tg=$(grep -oE '\[\[[^]|]+' "$(_lc_clean "$p")" | sed 's/^\[\[//')
        sib=$(printf '%s\n' "$tg" | grep -v '_PROJECT$' | grep -c .)
        bl=$(printf '%s\n' "$tg" | grep -c '_PROJECT$')
        if [ "$sib" -eq 0 ] && [ "$bl" -eq 0 ]; then echo "no-links	$proj" >> "$LC_TMP/links"
        elif [ "$bl" -eq 0 ];                   then echo "no-backlink	$proj" >> "$LC_TMP/links"
        elif [ "$sib" -eq 0 ];                  then echo "no-sibling	$proj" >> "$LC_TMP/links"
        fi
    done
    # Counted per project, not per note: 29 one-line fixes are one debt, and a
    # per-note key would rewrite the baseline on every note anyone touches.
    LC_ALL=C sort "$LC_TMP/links" | uniq -c | while read -r n cls proj; do
        case "$cls" in
            no-links)    printf 'wiki-no-links:%s\t%s notes\n' "$proj" "$n" ;;
            no-backlink) printf 'wiki-no-backlink:%s\t%s notes\n' "$proj" "$n" ;;
            no-sibling)  printf 'wiki-no-sibling:%s\t%s notes\n' "$proj" "$n" ;;
        esac
    done
}

# Frontmatter key uniformity within one project. A key counts as a convention
# only when it carries a VALUE in most entries: a key emitted empty by a template
# and filled by nobody is an artefact, not a rule — `supersedes:` is empty in 29
# of 32 cadrika notes, and counting presence alone made the three that lack the
# empty line look like violations. A false finding costs more than a missed one:
# it teaches the reader to skim.
# Value of one frontmatter key, first block only. Top-level, not nested inside
# lint_collect: save-report reads the same fields, and a helper reachable from one caller
# only is how prose-budget once printed "ok" for a measurement that never ran.
_lc_fm() {     # <file> <key>
    # The delimiter is matched with trailing whitespace allowed, everywhere. Until
    # 2026-08-19 five readers used a strict /^---$/ while stamp_field and _fm_keys used the
    # tolerant form, so a CRLF file or a `--- ` line made the strict half see an EMPTY
    # frontmatter. Measured on a fixture: two notes carrying `status: accepted` were
    # reported `decision-schema … no status:` — fabricated keys that go into the shared
    # baseline, and acting on one adds a SECOND status: key to a live note; a genuinely
    # off-schema note (`partially-superseded-by`) was reported as "no status" instead of
    # its real violation; a CRLF note with an unterminated block produced no
    # `frontmatter: block not terminated` finding while its byte-identical LF twin did;
    # and `catalog` listed both as `0000-00-00 ?`, sorting them below everything in an
    # index whose whole claim is "newest first".
    awk -v k="$2" '/^---[[:space:]]*$/ { c++; next }
         c == 1 && index($0, k ":") == 1 {
             sub(/^[^:]*:[[:space:]]*/, ""); gsub(/"/, "")
             gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }' "$1"
}

# The keys of one entry that actually carry a value. One implementation, three callers
# (_lc_keys twice, save-report once): a second copy of "what counts as a filled key"
# would let the lint and the save disagree about the same file.
_fm_keys_valued() {
    awk '/^---[[:space:]]*$/ { c++; next }
         c == 1 && /^[A-Za-z_-]+:/ {
             k = $0; sub(/:.*/, "", k)
             v = $0; sub(/^[A-Za-z_-]+:[[:space:]]*/, "", v)
             gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
             if (v != "" && v != "[]" && v != "\"\"" && v != "~" && v != "null") print k
         }' "$1" | LC_ALL=C sort -u
}

# The keys a project treats as a convention: carried with a value by more than 60% of
# entries of that kind. Same threshold for the lint and for the save, for the same
# reason as above. `exclude` leaves the entry under test out of its own baseline.
_conv_keys() {   # <dir> <pattern> [exclude-file]
    _ck_dir="$1"; _ck_pat="$2"; _ck_skip="${3:-}"
    [ -d "$_ck_dir" ] || return 0
    _ck_files=$(find "$_ck_dir" -maxdepth 1 -name "$_ck_pat" | LC_ALL=C sort)
    [ -n "$_ck_skip" ] && _ck_files=$(grep -vxF "$_ck_skip" <<<"$_ck_files")
    _ck_n=$(grep -c . <<<"$_ck_files")
    [ "$_ck_n" -lt 3 ] && return 0
    printf '%s\n' "$_ck_files" | while read -r f; do
        [ -n "$f" ] && _fm_keys_valued "$f"
    done | LC_ALL=C sort | uniq -c | awk -v n="$_ck_n" '$1 > n * 0.6 { print $2 }'
}

_lc_keys() {
    dir="$1"; pat="$2"; label="$3"
    [ -d "$dir" ] || return 0
    files=$(find "$dir" -maxdepth 1 -name "$pat" | LC_ALL=C sort)  # not ls: it may be a
    n=$(printf '%s\n' "$files" | grep -c .)                # shell function (eza)
    [ "$n" -lt 3 ] && return 0
    kt=$(mktemp); ct=$(mktemp)
    _conv_keys "$dir" "$pat" > "$ct"
    printf '%s\n' "$files" | while read -r f; do
        have=$(_fm_keys_valued "$f")
        while read -r k; do
            [ -n "$k" ] || continue
            grep -qxF "$k" <<<"$have" || echo "$k"
        done < "$ct"
    done | LC_ALL=C sort | uniq -c | while read -r cnt k; do
        printf 'key-uniformity:%s\t%s entries lack %s (of %s)\n' "$label" "$cnt" "$k" "$n"
    done
    rm -f "$kt" "$ct"
}

# ── commit-scope ─────────────────────────────────────────────────────────────
# The vault is one git repository holding every project, and `/brain-save` ends with a
# blanket `git add -A` — so a second session running in another project at the same time
# has its uncommitted files swept into this commit. Caught live 2026-08-30: a goprofi
# session committed between the writes and the commit here, and `git add -A` carried a
# 96-line `goprofi-voronka/output/*.md` that this session never wrote. Nothing could see
# it: `save-report` asks whether a step LEFT a trace, never whose trace it is.
#
# What this deliberately does NOT do is narrow the `add`. Measured 2026-09-04 over the
# vault's history: 820 commits since 06-01, **70 touching more than one project** once
# the shared registries and `.obsidian` are set aside — a cross-project write is a
# legitimate, common act (this very package's board carries tasks landed from other
# projects). Scoping the add to `<project>/ 00-system/` would have dropped those 70
# silently, and a silent omission is worse than a silent inclusion: it is the failure
# indistinguishable from success that this package exists to hunt. There is also nothing
# to narrow in practice — the commit is made by the operator's own shell alias, which the
# package cannot reach. So the shell measures and the person judges, as with save-report.
# Owner of each vault path on stdin, as `owner<TAB>path`. `_arch/x` and `_mac/x` are two
# segments deep, everything else one. `00-system`, `00-shared` and `.obsidian` belong to
# no project and print nothing — every save writes the first two by design. One function
# for both halves of commit-scope: two copies of "whose is this path" would drift, and
# then the tree and the push would disagree about the same file.
_path_owner() {
    awk -F/ '
        NF == 0 || $0 == "" { next }
        $1 == "00-system" || $1 == "00-shared" || $1 == ".obsidian" { next }
        NF < 2 { next }                            # a file at the vault root
        { print (($1 ~ /^_/) ? $1 "/" $2 : $1) "\t" $0 }'
}

commit_scope() {
    vault="${1:-}"; project="${2:-}"
    [ -n "$vault" ] && [ -n "$project" ] || {
        echo "commit-scope: need <vault> <project>" >&2; return 1; }
    [ -d "$vault/$project" ] || {
        echo "commit-scope: no such project: $vault/$project" >&2; return 1; }
    if ! git -C "$vault" rev-parse --git-dir >/dev/null 2>&1; then
        # A vault without git is a supported setup, and there is no commit to scope.
        # Say which question went unanswered rather than printing a clean-looking pass.
        echo "commit-scope: $vault is not a git repository — no commit to scope, nothing measured"
        return 1
    fi
    cs_rc=0
    echo "commit-scope: scope is $project plus 00-system, 00-shared and .obsidian"

    # ── the tree: what `git add -A` would put into this save's commit ──
    cs_changes=$(_git_changes "$vault")
    if [ -z "$cs_changes" ]; then
        echo "commit-scope: the working tree is clean — nothing staged, nothing to name"
    else
        # The status letters are the first two columns and a space follows, so three
        # characters come off the front.
        cs_foreign=$(printf '%s\n' "$cs_changes" | sed 's/^...//' |
                     _path_owner | awk -F'\t' -v me="$project" '$1 != me')
        if [ -z "$cs_foreign" ]; then
            echo "commit-scope: ok — every uncommitted path belongs to this save"
        else
            cs_n=$(printf '%s\n' "$cs_foreign" | grep -c .)
            cs_who=$(printf '%s\n' "$cs_foreign" | cut -f1 | LC_ALL=C sort -u | tr '\n' ' ')
            echo "commit-scope: ANSWER — $cs_n uncommitted path(s) outside this save, in: $cs_who"
            printf '%s\n' "$cs_foreign" | cut -f2 | sed 's/^/  /'
            echo "  Say in the Result block whether these are yours. They are NOT staged or dropped"
            echo "  by this command: a cross-project write is legitimate, and only you know which."
            cs_rc=2
        fi
    fi

    # ── the push: what the next `git push` carries besides this save ──
    # A permission to push is given to a SESSION and exercised by the REPOSITORY: `git push`
    # is indivisible and carries every commit on the branch. Measured on the Mac 2026-09-15:
    # 18 of 336 pushes carried commits of another project (32 commits), and on 2026-09-05 a
    # session that had been told not to push found its commits on the remote, taken there by
    # a neighbour's save. On 2026-09-24 the count was made by hand before a push — five
    # goprofi commits among six — and the owner decided knowing it. That count is this half.
    # It names and decides nothing: whether to hold a push is the owner's call. A shared
    # push is a property of one vault, not a defect — decided 2026-12-07 — so naming what
    # it carries is the whole remedy, and nothing here holds a commit back.
    # Compared against the tracking ref as of the last sync, never fetched here: Step 0 of
    # the save synced, and a fetch from inside a report is a write nobody asked for.
    cs_up=$(git -C "$vault" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || cs_up=""
    if [ -z "$cs_up" ]; then
        echo "commit-scope: no upstream branch — nothing is pushed, the push half does not apply"
        return "$cs_rc"
    fi
    cs_list=$(git -C "$vault" rev-list --reverse "$cs_up..HEAD" 2>/dev/null) || {
        echo "commit-scope: could not list the commits ahead of $cs_up — the push half was not measured"
        return 1; }
    cs_ahead=$(printf '%s' "$cs_list" | grep -c .)
    cs_pf=""
    for cs_c in $cs_list; do
        cs_own=$(git -C "$vault" show -z --name-only --format= "$cs_c" | tr '\0' '\n' |
                 _path_owner | cut -f1 | LC_ALL=C sort -u)
        # Foreign: it touches some project and not this one. A commit touching only the
        # shared registries is nobody's, and one touching ours as well is ours.
        [ -n "$cs_own" ] || continue
        grep -qxFe "$project" <<<"$cs_own" && continue
        cs_pf+="$(git -C "$vault" log -1 --format='%h %s' "$cs_c" | cut -c1-100)	$(printf '%s' "$cs_own" | tr '\n' ' ')"$'\n'
    done
    if [ -z "$cs_pf" ]; then
        echo "commit-scope: push — $cs_ahead commit(s) already ahead of $cs_up, none of another project's"
        return "$cs_rc"
    fi
    cs_pn=$(printf '%s' "$cs_pf" | grep -c .)
    cs_pw=$(printf '%s' "$cs_pf" | cut -f2 | tr ' ' '\n' | grep . | LC_ALL=C sort | uniq -c |
            awk '{ printf "%s%s (%s)", (NR > 1 ? ", " : ""), $2, $1 }')
    echo "commit-scope: ANSWER — the next push carries $cs_pn commit(s) of other projects, of $cs_ahead ahead of $cs_up: $cs_pw"
    printf '%s' "$cs_pf" | cut -f1 | sed 's/^/  /'
    echo "  Their session may have held them on purpose. Name them when you ask to push; this"
    echo "  command neither pushes nor holds anything."
    return 2
}

case "${1:-}" in
    obsidian-available) shift; obsidian_available "${1:-}" ;;
    vault-name)         _timeout 2 obsidian vault info=name 2>/dev/null || true ;;
    rename)             shift; rename_note "${1:-}" "${2:-}" "${3:-}" "${4:-}" ;;
    rename-project)     shift; rename_project "${1:-}" "${2:-}" "${3:-}" "${4:-}" ;;
    vault-sync)         shift; vault_sync "${1:-}" ;;
    stamp-field)        shift; stamp_field "${1:-}" "${2:-}" "${3:-}" ;;
    version)            brain_version ;;
    lint-diff)          shift; lint_diff "$@" ;;
    release-check)      shift; release_check "${1:-}" ;;
    local-conventions)  shift; local_conventions "${1:-}" "${2:-}" "${3:-./CLAUDE.md}" ;;
    vault-language)     shift; vault_language "${1:-}" ;;
    prose-budget)       shift; prose_budget "${1:-}" "${2:-}" ;;
    claude-md-audit)    shift; claude_md_audit "${1:-}" ;;
    sweep-closed)       shift; sweep_closed "${1:-}" "${2:-}" ;;
    save-report)        shift; save_report "${1:-}" "${2:-}" ;;
    commit-scope)       shift; commit_scope "${1:-}" "${2:-}" ;;
    backfill-dates)     shift; backfill_dates "${1:-}" "${2:-}" ;;
    lint-collect)       shift; lint_collect "$@" ;;
    connections-add)    shift; connections_add "${1:-}" "${2:-}" ;;
    map-check)          shift; mc_a1="${1:-}"; mc_a2="${2:-}"; mc_a3="${3:-}"; mc_a4=""
                        shift 2>/dev/null || true; shift 2>/dev/null || true; shift 2>/dev/null || true
                        while [ $# -gt 0 ]; do
                            case "$1" in
                                --confirm) mc_a4="--confirm" ;;
                                *) echo "map-check: unknown option '$1'" >&2; exit 64 ;;
                            esac
                            shift
                        done
                        map_check "$mc_a1" "$mc_a2" "$mc_a3" "$mc_a4" ;;
    catalog)            shift; cat_v="${1:-}"; cat_p=""
                        shift 2>/dev/null || true
                        while [ $# -gt 0 ]; do
                            case "$1" in
                                --project) shift; cat_p="${1:-}" ;;
                                *) echo "catalog: unknown option '$1'" >&2; exit 64 ;;
                            esac
                            shift
                        done
                        catalog "$cat_v" "$cat_p" ;;
    notes-for)          shift; nf_v="${1:-}"; nf_path="${2:-}"; nf_p=""
                        shift 2>/dev/null || true; shift 2>/dev/null || true
                        while [ $# -gt 0 ]; do
                            case "$1" in
                                # An empty name would silently widen the scope to the
                                # whole vault — a scope quietly covering more than asked.
                                --project) shift; nf_p="${1:-}"
                                           [ -n "$nf_p" ] ||
                                               { echo "notes-for: --project takes a name" >&2; exit 64; } ;;
                                *) echo "notes-for: unknown option '$1'" >&2; exit 64 ;;
                            esac
                            shift
                        done
                        notes_for "$nf_v" "$nf_path" "$nf_p" ;;
    archive)            shift
                        a_tb="${1:-}"; a_ar=""; a_before=""; a_apply=""
                        shift 2>/dev/null || true
                        # The archive path is optional, so position 2 is only a path when
                        # it is not a flag — otherwise `--before` would be eaten as a name.
                        case "${1:-}" in
                            --*) : ;;
                            "")  : ;;
                            *)   a_ar="$1"; shift ;;
                        esac
                        while [ $# -gt 0 ]; do
                            case "$1" in
                                --before) shift; a_before="${1:-}" ;;
                                --apply)  a_apply="--apply" ;;
                                *) echo "archive: unknown option '$1'" >&2; exit 64 ;;
                            esac
                            shift
                        done
                        archive_done "$a_tb" "$a_ar" "$a_before" "$a_apply" ;;
    -h|--help|help|"")  usage ;;
    *)                  echo "brain.sh: unknown command '$1'" >&2; usage >&2; exit 64 ;;
esac
