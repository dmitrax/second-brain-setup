#!/usr/bin/env bash
# preflight.sh — the release gate. Run it BEFORE tagging.
#
# It checks the repository against its own rules from CLAUDE.md Block 2. Every rule
# here was added after a live incident — none of this list is speculative. Three of the
# four bugs in the v1.4.3/v1.5.0 releases would have been caught by a one-line grep that
# did not exist; this script is that grep.
#
# Usage:
#   bash preflight.sh          # every check
#   bash preflight.sh --fast   # skip the install into a temp $HOME (quick loop while editing)
#   bash preflight.sh --mutate # ask which checks have force: gut each function in lib/,
#                              # run the gate, and name every function no check defends

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAST=0
MUTATE=0
case "${1:-}" in
    --fast)   FAST=1 ;;
    --mutate) MUTATE=1; FAST=1 ;;
esac
# Guard for check 49, which runs this script against itself to prove the coverage
# block actually prints. One level only: the nested run sees 1 and skips the check.
PF_NESTED="${PF_NESTED:-0}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

FAILED=0
PASSED=0

# ─── --mutate: which checks actually have force ──────────────────────────────
# A green total counts checks; it does not measure them. Measured 2026-08-19 on this very
# file: 74 checks were green, and an adversarial pass then gutted what each one guards and
# re-ran the whole gate — NINE mutations changed nothing. Among them the check written
# after `mapfile` blinded this gate for ten days, which had never been widened to cover the
# file the incident was about.
#
# So this mode asks the only question a count cannot answer: remove the thing, does anything
# go red? Each function in `lib/` is reduced to `return 0` on a COPY of the repository, the
# gate runs against that copy, and the failing set is compared with the copy's own baseline.
# A function that no check defends is named. It is not part of an ordinary run — 37
# functions at ~8s is about five minutes — and belongs before a release, which is exactly
# where the need surfaced.
#
# What this mode CANNOT see, said out loud so the green is not overread: it finds weak
# checks and nothing else. Of 34 findings in the pass that prompted it, mutation accounts
# for 8 — it cannot see a retired rule still stated as current, a document contradicting the
# code, or a template that manufactures the findings the lint reports. Those need a reader.
if [ "$MUTATE" = "1" ]; then
    command -v mktemp >/dev/null 2>&1 || { echo "--mutate needs mktemp"; exit 1; }
    mut_root=$(mktemp -d)
    trap 'rm -rf "$mut_root"' EXIT
    cp -a "$SCRIPT_DIR" "$mut_root/repo" || { echo "--mutate could not copy the repository"; exit 1; }
    mut_repo="$mut_root/repo"
    cp "$mut_repo/lib/brain.sh" "$mut_root/brain.orig"

    # Failing check labels of a run, ANSI stripped, one per line.
    _mut_fails() {
        PF_NESTED=1 bash "$mut_repo/preflight.sh" --fast 2>&1 |
            sed 's/\x1b\[[0-9;]*m//g' | grep -E '^  ✗ ' | sed 's/^  ✗ //'
    }

    echo -e "${BLUE}━━━ mutation pass: does removing the guarded thing turn anything red? ━━━${NC}"
    echo ""
    base_fails=$(_mut_fails)
    n_base=$(grep -c . <<<"$base_fails" || true)
    if [ "$n_base" -gt 0 ]; then
        echo -e "  ${YELLOW}note${NC}: the unmutated copy already fails $n_base check(s); those are subtracted."
        printf '%s\n' "$base_fails" | sed 's/^/         /'
        echo ""
    fi

    fns=$(grep -oE '^[a-z_][a-z0-9_]*\(\)' "$mut_root/brain.orig" | tr -d '()' | LC_ALL=C sort -u)
    [ -n "$fns" ] || { echo "--mutate found no function in lib/brain.sh — empty input, not a clean repo"; exit 1; }

    mut_unguarded=""
    n_fn=0
    for fn in $fns; do
        # `usage` prints the help text; several checks read it deliberately, so it is
        # mutated like the rest — an exemption here would be the same "trust me" this
        # mode exists to remove.
        n_fn=$((n_fn + 1))
        # Two definition shapes, and the one-liner is why this is not a two-line awk.
        # First draft matched `fn() {` and skipped to the next line starting with `}` —
        # for a one-liner the closing brace is on the SAME line, already consumed, so it
        # skipped on to the NEXT function\'s brace and deleted that function too. The run
        # then went red for the wrong reason and reported "caught by 3". The mutation had
        # applied, `bash -n` passed, the file differed from the original: every guard I had
        # written said yes. Hence the definition COUNT check below — over-mutation is
        # indistinguishable from mutation by any property of the mutated file alone.
        awk -v f="$fn" '
            $0 ~ "^" f "\\(\\)[[:space:]]*\\{" && $0 ~ /\}[[:space:]]*$/ {
                print f "() { return 0; }"; next
            }
            $0 ~ "^" f "\\(\\)[[:space:]]*\\{" { print f "() {"; print "    return 0"; skip = 1; next }
            skip && /^\}/          { print "}"; skip = 0; next }
            skip                    { next }
            { print }
        ' "$mut_root/brain.orig" > "$mut_repo/lib/brain.sh"
        # The mutation must actually apply, or the run tests a typo. Learned 2026-08-03 on
        # the archive safety test, where a broken `sed` produced an EMPTY script — and an
        # empty script does nothing and exits 0, which read as "the safety let it through".
        n_def_before=$(grep -cE '^[a-z_][a-z0-9_]*\(\)' "$mut_root/brain.orig")
        n_def_after=$(grep -cE '^[a-z_][a-z0-9_]*\(\)' "$mut_repo/lib/brain.sh")
        if ! bash -n "$mut_repo/lib/brain.sh" 2>/dev/null ||
           cmp -s "$mut_repo/lib/brain.sh" "$mut_root/brain.orig"; then
            printf '  %-22s %s\n' "$fn" "SKIPPED — the mutation did not apply cleanly"
            continue
        fi
        if [ "$n_def_after" -ne "$n_def_before" ]; then
            printf '  %-22s %s\n' "$fn" "SKIPPED — the mutation removed $((n_def_before - n_def_after)) other function(s) as well"
            continue
        fi
        new_fails=$(_mut_fails)
        caught=$(LC_ALL=C comm -13 <(printf '%s\n' "$base_fails" | LC_ALL=C sort) \
                                   <(printf '%s\n' "$new_fails"  | LC_ALL=C sort) | grep -c . || true)
        if [ "$caught" -eq 0 ]; then
            printf "  %-22s ${RED}%s${NC}\n" "$fn" "no check defends this"
            mut_unguarded="$mut_unguarded  $fn"$'\n'
        else
            printf '  %-22s caught by %s check(s)\n' "$fn" "$caught"
        fi
    done
    cp "$mut_root/brain.orig" "$mut_repo/lib/brain.sh"

    echo ""
    if [ -n "$mut_unguarded" ]; then
        echo -e "${RED}━━━ $(grep -c . <<<"$mut_unguarded") of $n_fn functions are defended by no check ━━━${NC}"
        printf '%s' "$mut_unguarded"
        echo ""
        echo "  Each line is a function whose complete removal the gate does not notice."
        echo "  That is not automatically a defect — a private helper may be covered"
        echo "  through its caller — but it is a claim to make deliberately, not by default."
        exit 1
    fi
    echo -e "${GREEN}━━━ all $n_fn functions in lib/ are defended by at least one check ━━━${NC}"
    exit 0
fi

# ─── Locale self-test, before any check that uses a Cyrillic character class ─────
# Checks 32 and 33 match `[А-Яа-яЁё]`, and that class is only a class in a UTF-8
# locale. Measured 2026-08-04 on Arch: under LC_ALL=C it does not go blind — it
# degrades into a byte range matching ANY non-ASCII, so `café`, `naïve` and `Müller`
# all read as Cyrillic. Same in grep, in awk and in a bash `case` glob. A commit
# message naming a French word would then fail a check about Russian, in CI or cron
# where a C locale is the norm — and the failure would be argued with, not believed.
# So: state the locale this file needs instead of assuming it, and fail loudly when it
# is absent. "The environment cannot run this check" and "the repo is clean" are
# different facts, and only one deserves a green — the same rule as the PyYAML
# provisioning below (check 7) and the empty-input rule (check 14).
# Detected by behaviour, not by reading $LANG: the variable can name a locale the
# machine does not actually have, and it is the behaviour that the checks depend on.
# "Same in awk" held only for gawk. mawk, the stock awk of Debian and Ubuntu, ignores the
# locale altogether and reads the class as bytes under any LANG, so checks 32 and 36
# flagged every em dash as Russian — measured 2026-12-06, the first Debian-family run.
# Their awk programs therefore test bytes under LC_ALL=C: `[\320\321]` is the lead byte
# of every Cyrillic letter, U+0400-U+047F, and means the same thing in every awk.
# This self-test still guards the class where it remains — grep and the `case` glob.
if grep -qE '[А-Яа-яЁё]' <<<"$(printf 'caf\303\251')"; then   # \ooo is POSIX, \xHH is not
    echo -e "${RED}✗${NC} the locale makes [А-Яа-яЁё] match any non-ASCII byte"
    echo "  Checks 32 and 33 would flag 'café' and 'Müller' as Russian."
    echo "  Current: LANG=${LANG:-unset} LC_ALL=${LC_ALL:-unset} LC_CTYPE=${LC_CTYPE:-unset}"
    echo "  Re-run under a UTF-8 locale, e.g.: LC_ALL=en_US.UTF-8 bash preflight.sh"
    exit 1
fi

# Fixture dates. Freshness is COMPUTED, staleness is written ancient — a literal date
# meaning "recent" decays into a red on a fixed calendar day with nobody touching the
# code (measured 2026-08-16, see check 40). PF_FRESH sits at 13 days so it also proves
# the stale threshold is `> 14` rather than `>= 1`; PF_ANCIENT can only get older.
PF_FRESH=$(date -d '-13 days' +%Y-%m-%d 2>/dev/null || date -v-13d +%Y-%m-%d)
PF_ANCIENT=2020-01-01
# Later than any commit this repository can hold, computed rather than written: check 61
# asserts an ORDERING (a session log against the last shipping commit), and a fixture dated
# today would flip depending on whether that commit was made this morning or this evening.
# The same reasoning as PF_ANCIENT, pointing the other way — see check 41.
PF_FUTURE=$(date -d '+2 days' +%Y-%m-%d 2>/dev/null || date -v+2d +%Y-%m-%d)

# Scan targets. preflight.sh is deliberately NOT among them: it holds the forbidden
# patterns as search strings and would match itself — the same class of mistake as
# `pgrep -f`, which made the guard find its own process (v1.3 -> 2026-07-11).
TARGETS=("$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR"/commands/brain-*.md)

pass() { PASSED=$((PASSED + 1)); echo -e "  ${GREEN}✓${NC} $1"; }
# gap <what was not verified here> — record a hole in this run's COVERAGE.
#
# Green must mean "ran and found nothing". Some checks legitimately cannot run on the
# machine at hand: check 38 verifies the BSD branch of a date fallback and this machine has
# no BSD `date`, so it prints "GNU branch only" — a true statement, dissolved among 66
# green lines and collected nowhere. That is why "check 41 has never executed under BSD
# date" lives as a task on the board instead of coming out of the gate that knows it.
#
# Borrowed from nf-content, where a missing component of a record becomes an explicit
# «вопрос для интервью» in a list rather than a silence: absence is recorded next to
# presence. Deliberately does NOT touch FAILED — an uncovered branch is not a red, and a
# warning that fires on every ordinary run stops being read (measured three times here:
# prose-budget's permanent OVER, the Done counter's unactionable advice, ANSWER at 40%).
GAPS=""
gap() { GAPS="$GAPS$1"$'\n'; }
fail() {
    FAILED=$((FAILED + 1))
    echo -e "  ${RED}✗${NC} $1"
    [ -n "${2:-}" ] && echo "$2" | sed 's/^/      /'
    return 0
}

# code_blocks <file> — prints the contents of ``` fenced blocks only.
# Prose is skipped on purpose: the files describe forbidden calls in words ("Do not use
# obsidian property:set here"), and a blunt grep over the whole file would make
# documenting a prohibition a violation of it.
code_blocks() {
    awk '/^[[:space:]]*```/ { inblock = !inblock; next } inblock { print }' "$1"
}

# exec_blocks <file> — code_blocks minus the blocks declared markdown or yaml, which are
# note templates rather than commands, prefixed with the source line number.
# Why the distinction is load-bearing: several prohibitions in this file are about naming
# a call ("never `obsidian property:set`"), and /brain-init states them INSIDE the
# ```markdown template it writes into a new project's CLAUDE.md. Scanned as executable,
# the file cannot state the rule it is required to state. Checks 1 and 2 read as green
# today only because their wording happens to miss by one word: adding `obsidian ` in
# front of `property:set` in that template turned check 2 red — found 2026-08-04 by the
# differentiating negative test for check 39, not by a failure.
exec_blocks() {
    awk '
        FNR == 1 { inb = 0; lang = "" }
        /^[[:space:]]*```/ {
            if (!inb) { inb = 1; lang = $0; sub(/^[[:space:]]*```[[:space:]]*/, "", lang) }
            else      { inb = 0; lang = "" }
            next
        }
        !inb               { next }
        lang == "markdown" { next }
        lang == "yaml"     { next }
        { print FNR ":" $0 }' "$1"
}

# unquoted_globs <file> — prints lines of shell blocks where `*` is not quoted.
# Blocks declared markdown/yaml are skipped on purpose: those are note templates, not
# commands, and an asterisk there is markup.
# Why character by character rather than by grep: a quoted glob (`find -name "*.md"`) is
# the required FIX, not the violation, and telling it from a bare one needs the quote
# state carried along the line. A grep for `*` would go red on its own remedy.
unquoted_globs() {
    awk '
        BEGIN { SQ = sprintf("%c", 39) }
        FNR == 1 { inb = 0; lang = "" }
        /^[[:space:]]*```/ {
            if (!inb) { inb = 1; lang = $0; sub(/^[[:space:]]*```[[:space:]]*/, "", lang) }
            else      { inb = 0; lang = "" }
            next
        }
        !inb               { next }
        lang == "markdown" { next }
        lang == "yaml"     { next }
        {
            line = $0
            sub(/[[:space:]]#.*/, "", line)
            n = length(line); q = ""
            for (i = 1; i <= n; i++) {
                c = substr(line, i, 1)
                if (q == "") {
                    if (c == "\"" || c == SQ) { q = c; continue }
                    if (c != "*") continue
                    prev = (i > 1) ? substr(line, i-1, 1) : ""
                    nxt  = (i < n) ? substr(line, i+1, 1) : ""
                    if (prev == "*" || nxt == "*") continue    # **bold**
                    if (prev ~ /[A-Za-z0-9_.\/"-]/ || nxt ~ /[A-Za-z0-9_.\/"]/) {
                        print FILENAME ":" FNR ": " $0; next
                    }
                    # A bare `*` standing as a whole word: `for f in *`, `cat *`,
                    # `-name *`, `--include=*`. Measured 2026-08-05, all four missed by
                    # the neighbour test above, which needs a suffix or a path prefix.
                    # This class fails only on an EMPTY directory -- a bare `*` matches
                    # anything else -- and that is precisely the case this repo was
                    # already burned by: the first save of a project with no session
                    # logs. Rarer, not harmless: zsh cancels the WHOLE line, so a
                    # trailing `echo` on it does not run either.
                    # Two carve-outs, both measured against real false positives: a line
                    # carrying `((` is arithmetic, where `*` multiplies; and a `*` that
                    # opens the line is a markdown bullet, which matters because 63 of
                    # the fenced blocks in this package declare no language and are read
                    # as executable. A command can never start with a glob.
                    if (line !~ /\(\(/ && substr(line, 1, i-1) ~ /[^[:space:]]/ &&
                        (prev == "" || prev ~ /[[:space:]=]/) &&
                        (nxt == "" || nxt ~ /[[:space:]]/)) {
                        print FILENAME ":" FNR ": " $0; next
                    }
                } else if (c == q) { q = "" }
            }
        }
    ' "$1"
}

# strip_inline_code <file...> — prints the files with `inline-code` spans removed, in
# grep -n form (file:line:text). Needed wherever a pattern is searched across a whole
# file, templates included: the prose documents prohibitions by quoting them in backticks
# ("never `status: superseded-by: x`"), and without this the documentation of a rule
# would count as breaking it. Fenced blocks contain no backticks, so the real templates
# stay visible.
strip_inline_code() {
    for f in "$@"; do
        [ -f "$f" ] || continue
        awk -v F="$f" '
            # Fenced blocks are left as they are: the real templates live there, and the
            # inline-span state is not tracked inside a block.
            /^[[:space:]]*```/ { infence = !infence; print F ":" NR ":"; next }
            infence            { print F ":" NR ":" $0; next }
            {
                out = ""
                n = length($0)
                for (i = 1; i <= n; i++) {
                    c = substr($0, i, 1)
                    if (c == "`") { incode = !incode; continue }
                    if (!incode) out = out c
                }
                print F ":" NR ":" out
            }
            # incode is deliberately NOT reset at a line boundary: markdown allows an
            # inline span to wrap, and those spans were the source of false positives.
        ' "$f"
    done
}

echo -e "${BLUE}━━━ preflight: pre-release check ━━━${NC}"
echo ""
echo -e "${BLUE}[1/3] Our own prohibitions (CLAUDE.md Block 2)${NC}"

# ─── 1. How the obsidian CLI addresses files ─────────────────────────────────
# Incident 2026-07-22: /brain-save stamped updated: into another project's _PROJECT.md.
# `file=` resolves by name like a bare wikilink, takes the first match, exits 0.
hits=""
for f in "${TARGETS[@]}"; do
    h=$(exec_blocks "$f" | grep "obsidian .*[^a-z_]file=" || true)
    [ -n "$h" ] && hits+="$(basename "$f"): $h"$'\n'
done
if [ -n "$hits" ]; then
    fail "obsidian CLI addressed by file= (must be path=)" "$hits"
else
    pass "obsidian CLI: addressed by path= only"
fi

# ─── 2. property:set ─────────────────────────────────────────────────────────
# Measured 2026-07-22: it re-serialises the whole frontmatter — strips quotes, expands
# inline lists, turns 007 into 7. Data loss without a warning, exit 0.
hits=""
for f in "${TARGETS[@]}"; do
    h=$(exec_blocks "$f" | grep "obsidian property:set" || true)
    [ -n "$h" ] && hits+="$(basename "$f"): $h"$'\n'
done
if [ -n "$hits" ]; then
    fail "obsidian property:set called in an executable block (forbidden — it rewrites the frontmatter)" "$hits"
else
    pass "property:set is not called in any code block"
fi

# ─── 3. pgrep -f ─────────────────────────────────────────────────────────────
# Incident 2026-07-11: the guard matched its own shell process.
hits=""
for f in "${TARGETS[@]}"; do
    h=$(code_blocks "$f" | grep -n "pgrep -f" || true)
    [ -n "$h" ] && hits+="$(basename "$f"): $h"$'\n'
done
if [ -n "$hits" ]; then
    fail "pgrep -f used to detect a running GUI (it matches its own process)" "$hits"
else
    pass "pgrep -f is not used"
fi

# ─── 4. The guard is called from lib/, never rewritten inline ────────────────
# Before v1.7.0 the guard existed as a fenced block in brain-lint.md while SKILL.md and
# brain-init.md referred to it as a library function that does not exist in their
# context — so /brain-init prescribed a mutating `obsidian move` under a protection it
# did not have. There is one copy of the code now. An inline definition would drift from
# the original again, so it is forbidden; the guard's SHAPE is no longer grepped here —
# it is verified by RUNNING it below.
for f in "${TARGETS[@]}"; do
    name=$(basename "$f")
    if grep -qE "_obsidian_available\(\)[[:space:]]*\{" "$f"; then
        fail "$name: defines _obsidian_available() inline" \
             "since v1.7.0 the guard lives in lib/brain.sh; an inline copy will drift"
        continue
    fi
    # Real calls are counted inside code blocks only: a grep cannot tell prose that
    # PRESCRIBES a call from prose that FORBIDS one ("Do not use obsidian property:set").
    calls=$(code_blocks "$f" | grep -cE "^[[:space:]]*(if |\[|.*\$\()?[[:space:]]*obsidian " || true)
    # Counted inside executable blocks only — a sentence about the guard is not a guard.
    # Proved 2026-08-19 by replacing the invocation in /brain-lint with a comment: the file
    # then prescribed three bare CLI calls and the check still passed on the prose mention.
    mentions=$(exec_blocks "$f" | grep -cF "obsidian-available" || true)
    # A file that touches the CLI nowhere is a legitimate outcome, but it is SAID rather
    # than skipped. `continue` here made the number of emitted checks depend on the text
    # of the files: measured 2026-08-04, rewriting SKILL.md's rename section dropped its
    # last `obsidian-available` mention, this file fell out of the loop, and the run went
    # from 53 checks to 52 with nothing red — a check that stops running looks exactly
    # like a check that never existed.
    if [ "$calls" -eq 0 ] && [ "$mentions" -eq 0 ]; then
        pass "$name: does not touch the Obsidian CLI, so no guard is owed"
    elif [ "$mentions" -eq 0 ]; then
        fail "$name calls obsidian in a code block without calling the guard from lib/brain.sh"
    else
        pass "$name: the guard is called from lib/brain.sh"
    fi
done

# ─── 4b. The guard WORKS — verified by running it, not by grep ───────────────
# This is why the guard was moved into code at all: before, only the shape of the text
# could be checked. Three states, all of which must complete without starting the GUI
# and without hanging.
LIBSH="$SCRIPT_DIR/lib/brain.sh"
if [ ! -f "$LIBSH" ]; then
    fail "lib/brain.sh is missing — the prompts refer to a file that does not exist"
else
    problems=""
    bash -n "$LIBSH" 2>/dev/null || problems+="syntax error in lib/brain.sh"$'\n'
    # Every CLI call must be under timeout: running it cannot catch this (the test rig
    # answers instantly), and a hung `obsidian` hangs the whole session — the same reason
    # the guard exists at all.
    # Only real invocations of the binary are counted, not the word "obsidian" in text:
    # lines carrying `obsidian vault ...` outside a comment must have a timeout. The first
    # version of this check grepped any occurrence of the word and went red on its own
    # usage text.
    # Output into a variable, not piped into `grep -q`: under `pipefail` (line 13) a
    # `grep -q*` exits on the first qualifying line, the producer takes SIGPIPE, and the
    # pipeline status becomes 141 — a successful match reads as a failure. Found
    # 2026-08-04 by the sweep this rule demanded; here it had not fired yet only because
    # there are few obsidian calls and the producer finishes first.
    ob_calls=$(grep -nE '(^|[^-a-z])obsidian +vault' "$LIBSH" | grep -v '^[0-9]*:[[:space:]]*#')
    if grep -qv 'timeout [0-9]' <<<"$ob_calls"; then
        problems+="an obsidian call without timeout in lib/brain.sh"$'\n'
    fi
    # (1) An empty argument must be refused, not compared empty against empty.
    bash "$LIBSH" obsidian-available "" >/dev/null 2>&1 &&
        problems+="the guard accepted an empty vault"$'\n'
    # (2) A deliberately foreign vault: even with the GUI open the name will not match.
    #     This is the case v1.5.0 added — an exit code only confirms "some vault is open".
    bash "$LIBSH" obsidian-available "/nonexistent/other-vault" >/dev/null 2>&1 &&
        problems+="the guard confirmed a foreign vault"$'\n'
    # (3) A HOME without SingletonLock — the GUI counts as closed, the CLI must not be touched.
    FAKEHOME=$(mktemp -d)
    HOME="$FAKEHOME" bash "$LIBSH" obsidian-available "$HOME/Workspace/second-brain-vault" \
        >/dev/null 2>&1 && problems+="the guard fired without a SingletonLock"$'\n'
    rm -rf "$FAKEHOME"
    # (4) An unknown subcommand must fail, not silently do nothing.
    bash "$LIBSH" definitely-not-a-command >/dev/null 2>&1 &&
        problems+="lib/brain.sh accepted an unknown subcommand"$'\n'
    # (5) The POSITIVE case, fully hermetic: a fake HOME with a SingletonLock pointing at
    #     a NON-existent target (exactly what Electron does), plus a fake `obsidian` on
    #     PATH. The guard must answer "available".
    #     Without this case the check is made of refusals only and cannot tell a working
    #     guard from one broken the other way — swapping `-L` for `-e` would pass
    #     unnoticed, although `-e` resolves the target and is therefore always false.
    #     Confirmed by a negative test.
    POSHOME=$(mktemp -d)
    mkdir -p "$POSHOME/.config/obsidian" "$POSHOME/bin" "$POSHOME/vaultdir/my-vault"
    ln -s "definitely-missing-$$" "$POSHOME/.config/obsidian/SingletonLock"
    printf '#!/bin/sh\necho my-vault\n' > "$POSHOME/bin/obsidian"
    chmod +x "$POSHOME/bin/obsidian"
    # A refusal here must explain itself, because the guard cannot: every one of its four
    # conditions, and a CLI slower than its 2-second timeout, all come out as the same
    # exit 1. It went red ONCE on 2026-09-29 and never again — 0 of ~500 reruns, idle and
    # under four parallel vault lints, slowest call 0.31 s — and "a red nobody can explain"
    # is how a gate's red starts being read as noise. So the failing call is timed (a
    # timeout shows as >= 2 s, a failed condition as ~0), retried at once (a pass says the
    # refusal was not deterministic), and a failed retry is traced. The retry EXPLAINS the
    # red and never cancels it: the check stays failed either way.
    # The trace keeps only lines that START with a guard step: `bash -x` prints a test as
    # `'['`, and a looser match caught a global assignment whose regex merely contains `[ `.
    # It recurred 2026-10-30 on Darwin and explained itself: 2 s, the retry passed. The
    # retry runs the SAME file, and measured that day a freshly written executable costs
    # 0.12-0.21 s on its first exec and 0.01 s after — macOS assesses a new file once.
    # This rig writes a new fake CLI every run and timed exactly that first exec, so the
    # rare spike past 2 s was the OS's, not the guard's; the real CLI is a binary installed
    # long before. The fake is run once before the timed call. A new CLI that IS slow on
    # first sight is a live case, and the guard now names it ("did not answer within").
    "$POSHOME/bin/obsidian" >/dev/null 2>&1
    pos_t0=$SECONDS
    if ! HOME="$POSHOME" PATH="$POSHOME/bin:$PATH" \
         bash "$LIBSH" obsidian-available "$POSHOME/vaultdir/my-vault" >/dev/null 2>&1; then
        pos_el=$((SECONDS - pos_t0))
        if HOME="$POSHOME" PATH="$POSHOME/bin:$PATH" bash -x "$LIBSH" obsidian-available \
               "$POSHOME/vaultdir/my-vault" >/dev/null 2>"$POSHOME/trace"; then
            pos_retry="an immediate retry PASSED, so the refusal was not deterministic"
        else
            pos_retry="an immediate retry failed too; its trace: $(awk -v q="'" '/^\++ / { l = $0; sub(/^\++ /, "", l); if (index(l, q "[" q " ") == 1 || l ~ /^(command -v|_timeout|timeout |obsidian |basename)/) printf "%s | ", l }' "$POSHOME/trace")"
        fi
        problems+="the guard denied availability in a known-good state (check -L against -e) — the failing call took ${pos_el}s (>= 2 means the CLI hit its timeout); ${pos_retry}"$'\n'
    fi
    # (6) Each refusal names ITS reason. They all exit 1, and until 2026-10-30 nothing
    #     told them apart, so /brain-lint reported a timed-out CLI or another active vault
    #     as "Obsidian not running" — a diagnosis whose premise nobody checked. Asserted on
    #     stderr per state, and the exit code must stay 1: callers branch on it.
    #     The known-good state above must print nothing, or a pass would read as a warning.
    oa_reason() {   # <expected substring> <description> <fake CLI body or -> <lock: y/n>
        rm -rf "$POSHOME/bin" "$POSHOME/.config"; mkdir -p "$POSHOME/bin" "$POSHOME/.config/obsidian"
        [ "$4" = y ] && ln -s "definitely-missing-$$" "$POSHOME/.config/obsidian/SingletonLock"
        oa_path="$POSHOME/bin:/usr/bin:/bin"
        if [ "$3" != - ]; then
            printf '#!/bin/sh\n%s\n' "$3" > "$POSHOME/bin/obsidian"; chmod +x "$POSHOME/bin/obsidian"
            # Warmed like (5): a first exec the OS has not seen can pass the 2 s timeout
            # and turn any expected reason into "did not answer".
            [ "$3" = "sleep 5" ] || "$POSHOME/bin/obsidian" >/dev/null 2>&1
        fi
        oa_err=$(HOME="$POSHOME" PATH="$oa_path" /bin/bash "$LIBSH" obsidian-available \
                     "$POSHOME/vaultdir/my-vault" 2>&1 >/dev/null); oa_rc=$?
        [ "$oa_rc" -eq 1 ] || problems+="$2: exit $oa_rc, not 1 — callers branch on the exit code"$'\n'
        grep -qF -e "$1" <<<"$oa_err" ||
            problems+="$2: the refusal does not name its reason (wanted '$1', got '${oa_err:-nothing}')"$'\n'
    }
    oa_reason "no obsidian CLI"        "no CLI on PATH"          -                  y
    oa_reason "is not running"         "GUI closed"              "echo my-vault"    n
    oa_reason "another vault is active" "another vault in the GUI" "echo other-vault" y
    oa_reason "named no active vault"  "CLI answers with nothing" "exit 1"          y
    oa_reason "did not answer within"  "CLI slower than 2 s"     "sleep 5"          y
    oa_err=$(HOME="$POSHOME" PATH="$POSHOME/bin:/usr/bin:/bin" /bin/bash "$LIBSH" obsidian-available "" 2>&1 >/dev/null)
    grep -qF -e "no vault given" <<<"$oa_err" ||
        problems+="an empty vault argument is refused without saying so"$'\n'
    rm -rf "$POSHOME/bin" "$POSHOME/.config"; mkdir -p "$POSHOME/bin" "$POSHOME/.config/obsidian"
    ln -s "definitely-missing-$$" "$POSHOME/.config/obsidian/SingletonLock"
    printf '#!/bin/sh\necho my-vault\n' > "$POSHOME/bin/obsidian"; chmod +x "$POSHOME/bin/obsidian"
    oa_err=$(HOME="$POSHOME" PATH="$POSHOME/bin:/usr/bin:/bin" /bin/bash "$LIBSH" obsidian-available \
                 "$POSHOME/vaultdir/my-vault" 2>&1 >/dev/null)
    [ -z "$oa_err" ] || problems+="the guard printed on success: $oa_err"$'\n'
    rm -rf "$POSHOME"
    if [ -n "$problems" ]; then
        fail "lib/brain.sh: the guard misbehaves (verified by running it)" "$problems"
    else
        pass "lib/brain.sh: guard exercised — 3 refusals + a working state + timeout; each of 6 refusals names its reason"
    fi
fi

# ─── 4c. vault-sync and stamp-field work on real files ───────────────────────
if [ -f "$LIBSH" ]; then
    problems=""
    TMPLIB=$(mktemp -d)
    # stamp-field must touch one line and reformat no neighbours — exactly what
    # property:set got wrong (quotes, inline lists, 007 -> 7).
    printf -- '---\ntags: [session, x]\nversion: "1.4.3"\nupdated: 2026-01-01\ncount: 007\n---\n\nbody\n' \
        > "$TMPLIB/a.md"
    bash "$LIBSH" stamp-field "$TMPLIB/a.md" updated 2026-02-03 >/dev/null 2>&1 ||
        problems+="stamp-field failed on a normal file"$'\n'
    grep -q '^updated: 2026-02-03$' "$TMPLIB/a.md" || problems+="stamp-field did not write the date"$'\n'
    grep -q '^tags: \[session, x\]$' "$TMPLIB/a.md" || problems+="stamp-field expanded an inline list"$'\n'
    grep -q '^version: "1.4.3"$' "$TMPLIB/a.md" || problems+="stamp-field stripped quotes"$'\n'
    grep -q '^count: 007$' "$TMPLIB/a.md" || problems+="stamp-field rewrote 007"$'\n'
    # A missing key is added; existing ones are left alone.
    bash "$LIBSH" stamp-field "$TMPLIB/a.md" brain-version '"v1.7.0"' >/dev/null 2>&1 ||
        problems+="stamp-field did not add a missing key"$'\n'
    grep -q '^brain-version: "v1.7.0"$' "$TMPLIB/a.md" || problems+="stamp-field did not write brain-version"$'\n'
    grep -q '^count: 007$' "$TMPLIB/a.md" || problems+="stamp-field damaged a neighbouring key while adding"$'\n'
    # A version its source could not determine is refused, and the last real stamp stays:
    # stamping it would overwrite a fact with a non-answer, silently. Quoted and bare,
    # plus the literal the installers wrote before v1.10.0.
    for nv in '"unknown"' 'unknown' '"v1.0-dev"'; do
        bash "$LIBSH" stamp-field "$TMPLIB/a.md" brain-version "$nv" >/dev/null 2>&1 &&
            problems+="stamp-field wrote brain-version $nv over a real stamp"$'\n'
    done
    grep -q '^brain-version: "v1.7.0"$' "$TMPLIB/a.md" ||
        problems+="a refused brain-version stamp still changed the field"$'\n'
    # ...and only for brain-version: another key may legitimately hold the word.
    printf -- '---\nstatus: x\n---\n' > "$TMPLIB/c.md"
    bash "$LIBSH" stamp-field "$TMPLIB/c.md" status unknown >/dev/null 2>&1 &&
        grep -q '^status: unknown$' "$TMPLIB/c.md" ||
        problems+="stamp-field refused 'unknown' for a key that is not brain-version"$'\n'
    # A key with stray characters must be refused, or anything could be written into the block.
    bash "$LIBSH" stamp-field "$TMPLIB/a.md" 'weird: key' x >/dev/null 2>&1 &&
        problems+="stamp-field accepted a key with stray characters"$'\n'
    # A file without frontmatter must not be touched.
    printf -- '# no frontmatter\n' > "$TMPLIB/b.md"
    bash "$LIBSH" stamp-field "$TMPLIB/b.md" updated 2026-08-03 >/dev/null 2>&1 &&
        problems+="stamp-field accepted a file without frontmatter"$'\n'
    # version must always print something: no VERSION file -> "unknown", never empty.
    [ -n "$(bash "$LIBSH" version 2>/dev/null)" ] ||
        problems+="version prints nothing (it must at least say unknown)"$'\n'

    # archive: moving Done into the archive note. This tests exactly what it was written
    # for — nothing lost, nothing duplicated, no other section touched.
    printf -- '## In progress\n- [x] closed sub-item of a live task\n- [ ] the task itself\n\n## Done\n- [x] 2026-06-01 — old one\n      its second line\n- ✅ 2026-07-01 — tick marker\n- [x] 2026-12-01 — recent\n- [x] no date here\n\n## Backlog\n- [ ] tail\n' > "$TMPLIB/tb.md"
    printf -- '# Archive\n' > "$TMPLIB/ar.md"
    # a dry run must write nothing
    bash "$LIBSH" archive "$TMPLIB/tb.md" "$TMPLIB/ar.md" --before 2026-08-01 >/dev/null 2>&1 || true
    [ "$(grep -c . "$TMPLIB/ar.md")" -eq 1 ] ||
        problems+="archive: the dry run wrote into the archive"$'\n'
    bash "$LIBSH" archive "$TMPLIB/tb.md" "$TMPLIB/ar.md" --before 2026-08-01 --apply >/dev/null 2>&1 ||
        problems+="archive: failed on valid input"$'\n'
    grep -q '2026-06-01' "$TMPLIB/ar.md" || problems+="archive: did not move the old entry"$'\n'
    grep -q 'its second line' "$TMPLIB/ar.md" || problems+="archive: lost the continuation of an entry"$'\n'
    grep -q '2026-07-01' "$TMPLIB/ar.md" || problems+="archive: does not know the ✅ marker"$'\n'
    grep -q '2026-12-01' "$TMPLIB/tb.md" || problems+="archive: moved a recent entry"$'\n'
    grep -q 'no date here' "$TMPLIB/tb.md" || problems+="archive: moved an undated entry"$'\n'
    grep -q 'closed sub-item' "$TMPLIB/tb.md" || problems+="archive: touched the In progress section"$'\n'
    grep -q 'tail' "$TMPLIB/tb.md" || problems+="archive: lost the section after Done"$'\n'
    grep -q '2026-06-01' "$TMPLIB/tb.md" && problems+="archive: duplicated an entry (it is still in the taskboard)"$'\n'
    # Three states, three different words. "0 entries older than X" is TRUE and useless
    # when the dates are in the bodies: measured 2026-08-16 on the goprofi board as of
    # 08-07, 31 of 37 entries were dated only in the body and the run said "0 moved,
    # 42 stay", which was read for nine days as "nothing is due for archiving".
    printf -- '## Done\n- [x] dated in the body\n      closed on 2026-07-01 per the log\n- [x] nothing date-like at all\n      just prose\n' > "$TMPLIB/tb3.md"
    printf -- '# Archive\n' > "$TMPLIB/ar3.md"
    a3=$(bash "$LIBSH" archive "$TMPLIB/tb3.md" "$TMPLIB/ar3.md" --before 2026-08-01 2>&1)
    grep -q 'date in the BODY' <<<"$a3" ||
        problems+="archive: a body-dated entry is not distinguished from an undated one"$'\n'
    grep -q 'no date anywhere' <<<"$a3" ||
        problems+="archive: an entry with no date at all is not named as such"$'\n'
    grep -q 'backfill-dates' <<<"$a3" ||
        problems+="archive: does not say how to recover the missing dates"$'\n'
    # And it must NOT move by a body date: those mean different things (closed on / opened
    # on / due by), so archiving on them files entries under the wrong date, silently.
    grep -q 'dated in the body' "$TMPLIB/tb3.md" ||
        problems+="archive: moved an entry using a date from its body"$'\n'
    # A malformed date and a missing file must be refused, not read as "found nothing".
    bash "$LIBSH" archive "$TMPLIB/tb.md" "$TMPLIB/ar.md" --before yesterday >/dev/null 2>&1 &&
        problems+="archive: accepted a malformed date"$'\n'
    bash "$LIBSH" archive "$TMPLIB/nope.md" "$TMPLIB/ar.md" --before 2026-08-01 >/dev/null 2>&1 &&
        problems+="archive: accepted a taskboard that does not exist"$'\n'
    # lint-diff: the key is compared, the detail is only displayed. That is exactly what
    # is tested here — otherwise a known finding whose number moved would count as new
    # every time, and the whole point is telling a regression from parked debt.
    printf 'prose-budget\tgoprofi: 154\nmap-stale\tcadrika\n' > "$TMPLIB/f1.txt"
    command cat "$TMPLIB/f1.txt" | bash "$LIBSH" lint-diff "$TMPLIB/base.txt" --seal >/dev/null 2>&1 ||
        problems+="lint-diff: failed on the first run"$'\n'
    [ -s "$TMPLIB/base.txt" ] || problems+="lint-diff: --seal did not write the baseline"$'\n'
    # detail changed, key unchanged -> the finding is NOT new
    printf 'prose-budget\tgoprofi: 999\nmap-stale\tcadrika\n' > "$TMPLIB/f2.txt"
    out=$(command cat "$TMPLIB/f2.txt" | bash "$LIBSH" lint-diff "$TMPLIB/base.txt" 2>&1)
    case "$out" in
        *NEW*) problems+="lint-diff: a changed number made a known finding new"$'\n' ;;
    esac
    # a new key -> a new finding; a vanished one -> GONE
    printf 'prose-budget\tgoprofi: 154\nzone-missing\tgoprofi\n' > "$TMPLIB/f3.txt"
    out=$(command cat "$TMPLIB/f3.txt" | bash "$LIBSH" lint-diff "$TMPLIB/base.txt" 2>&1)
    case "$out" in
        *"+ zone-missing"*) : ;;
        *) problems+="lint-diff: missed a new finding"$'\n' ;;
    esac
    case "$out" in
        *"- map-stale"*) : ;;
        *) problems+="lint-diff: missed a vanished finding"$'\n' ;;
    esac
    # without --seal the baseline must stay as it was
    grep -q 'zone-missing' "$TMPLIB/base.txt" &&
        problems+="lint-diff: wrote the baseline without --seal"$'\n'

    # The WRONG KIND of argument is refused, never read as "no baseline yet". `[ ! -f ]`
    # is true for a directory as well as for a missing path, and only the second is a
    # legitimate first run — so passing the vault, which every OTHER subcommand takes,
    # reported every finding as NEW at exit 0, and `--seal` then dropped the temporary
    # file INSIDE that directory. Both halves are asserted: the exit code cannot see the
    # stray file, and a refusal that still writes is not a refusal. Found 2026-09-04.
    mkdir -p "$TMPLIB/asvault/00-system"
    printf 'a:x\tdetail\n' > "$TMPLIB/wrongarg.txt"
    command cat "$TMPLIB/wrongarg.txt" | bash "$LIBSH" lint-diff "$TMPLIB/asvault" --seal >/dev/null 2>&1 &&
        problems+="lint-diff: a directory was accepted as a baseline (exit 0)"$'\n'
    [ -z "$(find "$TMPLIB/asvault" -type f)" ] ||
        problems+="lint-diff: refused a directory and still wrote into it"$'\n'
    # A path whose parent does not exist is the same mistake one level up.
    command cat "$TMPLIB/wrongarg.txt" | bash "$LIBSH" lint-diff "$TMPLIB/nodir/base.txt" >/dev/null 2>&1 &&
        problems+="lint-diff: accepted a baseline path with no directory to hold it"$'\n'
    # And the legitimate first run still works, or the refusal has eaten it.
    command cat "$TMPLIB/wrongarg.txt" | bash "$LIBSH" lint-diff "$TMPLIB/asvault/00-system/lint-baseline.txt" --seal >/dev/null 2>&1 ||
        problems+="lint-diff: refused a first run against a path that simply does not exist"$'\n'
    [ -s "$TMPLIB/asvault/00-system/lint-baseline.txt" ] ||
        problems+="lint-diff: the legitimate first run sealed nothing"$'\n'

    # Both seal paths write the baseline in ONE order. They disagreed until 2026-09-04 —
    # scoped sorted, full `cp` in emission order — so alternating the two rewrote the whole
    # shared file. Nothing about the delta was wrong, which is why no behavioural check saw
    # it; the evidence lives in `git diff`, which no check reads.
    printf 'b:2\tsecond\na:1\tfirst\n' | bash "$LIBSH" lint-diff "$TMPLIB/asvault/00-system/ord.txt" --seal >/dev/null 2>&1
    [ "$(head -1 "$TMPLIB/asvault/00-system/ord.txt")" = "$(printf 'a:1\tfirst')" ] ||
        problems+="lint-diff: a full --seal did not write the baseline sorted, so it churns against a scoped one"$'\n'
    # the step must exist in the prompt, or the code is there with nobody to call it
    LINTMD="$SCRIPT_DIR/commands/brain-lint.md"
    # The pattern carries the colon rather than a bare "Step 12": a substring also matches
    # "Step 12z", which is why the negative test for renaming the step passed green (the
    # third substring trap of that session — see also vault-sync-DISABLED).
    grep -qiE '^## Step [0-9]+[a-z]?: Report the delta' "$LINTMD" ||
        problems+="brain-lint.md: no step comparing against the baseline"$'\n'
    grep -qF 'lint-diff' "$LINTMD" || problems+="brain-lint.md: the delta step does not call lint-diff"$'\n'
    grep -qF 'lint-collect' "$LINTMD" ||
        problems+="brain-lint.md: the checks are not called from lib (prose again)"$'\n'
    # The completeness requirement moved into the code along with the checks: lint-collect
    # must fail on empty input, and the prompt must not substitute hand-written greps.
    grep -qiE 'do not fall back to' "$LINTMD" ||
        problems+="brain-lint.md: lost the ban on replacing lint-collect with hand greps"$'\n'
    grep -qiE 'refusing to report a clean vault' "$LIBSH" ||
        problems+="lint-collect does not fail on empty input"$'\n'

    # Both guards are present — checked by grep.
    grep -q 'refused — .*moved.*kept' "$LIBSH" ||
        problems+="archive: the entry-count reconciliation was removed"$'\n'
    grep -q 'refused — line balance off' "$LIBSH" ||
        problems+="archive: the line-count reconciliation was removed"$'\n'
    grep -qE 'done_sec && /\^' "$LIBSH" ||
        problems+="archive: entries are counted outside the Done section"$'\n'
    # An entry is anchored at column 0, in every place that defines one. An INDENTED
    # closed item is a sub-item — one line of the body of the entry above it — and the
    # four definitions must agree, or the splitter, its own balance check, the budget
    # counter and the lint report different populations of the same file.
    # Measured 2026-08-04 on a fixture with `^[[:space:]]*`: `archive --apply` moved a
    # dated parent into the archive note and left its two closed sub-items behind in Done,
    # orphaned. Exit 0, no warning, and the balance check agreed because it was counting
    # the same wrong population. The previous form of this check pinned the indentation
    # prefix as a literal, so it asserted the defect rather than the property.
    n_loose=$(grep -cE '\^\[\[:space:\]\]\*-\[\[:space:\]\]\*\(\\\[x\\\]\|✅\)' "$LIBSH")
    [ "$n_loose" -eq 0 ] ||
        problems+="archive/budget: $n_loose entry pattern(s) still count an indented sub-item as an entry"$'\n'
    n_anchored=$(grep -cE '\^-\[\[:space:\]\]\*\(\\\[x\\\]\|✅\)' "$LIBSH")
    [ "$n_anchored" -ge 4 ] ||
        problems+="archive/budget: only $n_anchored of the 4 entry definitions are anchored at column 0"$'\n'
    # And prove it by running: a dated parent with two closed sub-items must archive as
    # ONE entry, taking its children with it, leaving Done empty.
    nest=$(mktemp -d)
    printf '# t\n\n## In progress\n\n## Done\n- [x] 2026-08-01 parent\n  - [x] sub one\n  - [x] sub two\n' > "$nest/taskboard.md"
    printf -- '---\nproject: t\n---\n# archive\n' > "$nest/archive-2026.md"
    bash "$LIBSH" archive "$nest/taskboard.md" "$nest/archive-2026.md" --before 2026-08-03 --apply >/dev/null 2>&1
    left=$(grep -c '\[x\]' "$nest/taskboard.md")
    took=$(grep -c 'sub one' "$nest/archive-2026.md")
    { [ "$left" -eq 0 ] && [ "$took" -eq 1 ]; } ||
        problems+="archive: a nested entry was torn apart ($left closed lines left behind, sub-item archived: $took)"$'\n'
    rm -rf "$nest"
    # Whether they WORK is verified by RUNNING a deliberately broken copy. Otherwise a
    # guard is unverifiable by construction: while the rest of the code is correct,
    # disabling it produces no observable effect, and "it is there" rests on a line of
    # code being present. Break the parser so one entry disappears, then demand both a
    # refusal (non-zero) AND two untouched files.
    # The sed delimiter is `#`: the replacement text contains `||`, and with `|` sed dies
    # leaving an empty file. An empty "broken copy" does nothing, exits 0, and reads as
    # "the guard let it through" — caught the hard way 2026-08-03. Hence the three
    # assertions below: the copy is non-empty, differs from the original, and parses.
    sed 's#print > (w "/" dest)#if (!(dest == "moved" \&\& n["moved"] == 1)) print > (w "/" dest)#' \
        "$LIBSH" > "$TMPLIB/broken.sh" 2>/dev/null
    if [ ! -s "$TMPLIB/broken.sh" ] ||
       cmp -s "$TMPLIB/broken.sh" "$LIBSH" ||
       ! bash -n "$TMPLIB/broken.sh" 2>/dev/null; then
        problems+="archive: could not build the broken copy — the guard went untested"$'\n'
    fi
    printf -- '## Done\n- [x] 2026-01-01 — first\n- [x] 2026-02-01 — second\n- [x] 2026-12-01 — recent\n' > "$TMPLIB/tb2.md"
    printf -- '# Archive\n' > "$TMPLIB/ar2.md"
    tb2_sum=$(command cksum < "$TMPLIB/tb2.md"); ar2_sum=$(command cksum < "$TMPLIB/ar2.md")
    if bash "$TMPLIB/broken.sh" archive "$TMPLIB/tb2.md" "$TMPLIB/ar2.md" \
            --before 2026-08-01 --apply >/dev/null 2>&1; then
        problems+="archive: the broken parser LOSES an entry and the guard let it through"$'\n'
    fi
    [ "$(command cksum < "$TMPLIB/tb2.md")" = "$tb2_sum" ] ||
        problems+="archive: the taskboard changed despite the refusal"$'\n'
    [ "$(command cksum < "$TMPLIB/ar2.md")" = "$ar2_sum" ] ||
        problems+="archive: the archive changed despite the refusal"$'\n'
    # vault-sync: a local vault with no remote is a supported setup and must skip with 0.
    mkdir -p "$TMPLIB/v" && git -C "$TMPLIB/v" init -q 2>/dev/null
    bash "$LIBSH" vault-sync "$TMPLIB/v" >/dev/null 2>&1 ||
        problems+="vault-sync did not skip a vault without a remote"$'\n'
    # A non-repository is also a skip, not a refusal.
    mkdir -p "$TMPLIB/plain"
    bash "$LIBSH" vault-sync "$TMPLIB/plain" >/dev/null 2>&1 ||
        problems+="vault-sync did not skip a non-git vault"$'\n'
    # A non-existent path must be refused, or "synced" would mean "did nothing".
    bash "$LIBSH" vault-sync "$TMPLIB/nope" >/dev/null 2>&1 &&
        problems+="vault-sync accepted a path that does not exist"$'\n'
    # A conflict mid-rebase stops the write — exit 3 — wherever git keeps the rebase: in
    # `.git/` of an ordinary clone, and behind a gitfile in a worktree or a submodule, where
    # `$vault/.git/rebase-merge` does not exist. This branch had no fixture at all until
    # 2026-12-07, and the gitfile vault fell into "remote unreachable, proceed unsynced".
    # The user's own git config is kept out: a signing or hook setting would fail the
    # fixture for a reason that is not the code's.
    vs_env() { env HOME="$TMPLIB" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t "$@"; }
    vs="$TMPLIB/vs"
    if mkdir -p "$vs" && vs_env git init -q --bare "$vs/r.git" &&
       vs_env git --git-dir="$vs/r.git" symbolic-ref HEAD refs/heads/main &&
       vs_env git init -q "$vs/a" && printf 'base\n' > "$vs/a/f" &&
       vs_env git -C "$vs/a" add f && vs_env git -C "$vs/a" commit -qm base &&
       vs_env git -C "$vs/a" push -q "$vs/r.git" HEAD:refs/heads/main 2>/dev/null &&
       vs_env git clone -q "$vs/r.git" "$vs/plain" 2>/dev/null &&
       vs_env git clone -q "$vs/r.git" "$vs/gf" 2>/dev/null &&
       printf 'mine\n' > "$vs/plain/f" && vs_env git -C "$vs/plain" commit -qam mine &&
       printf 'mine\n' > "$vs/gf/f" && vs_env git -C "$vs/gf" commit -qam mine &&
       mv "$vs/gf/.git" "$vs/gf.gitdir" && printf 'gitdir: %s\n' "$vs/gf.gitdir" > "$vs/gf/.git" &&
       printf 'theirs\n' > "$vs/a/f" && vs_env git -C "$vs/a" commit -qam theirs &&
       vs_env git -C "$vs/a" push -q "$vs/r.git" HEAD:refs/heads/main 2>/dev/null; then
        for vs_v in plain gf; do
            vs_env bash "$LIBSH" vault-sync "$vs/$vs_v" >/dev/null 2>&1; vs_rc=$?
            [ "$vs_rc" -eq 3 ] ||
                problems+="vault-sync returned $vs_rc on a $vs_v vault stopped mid-rebase, and a conflict is 3"$'\n'
        done
        # The other way to leave markers: an UNCOMMITTED edit that `--autostash` cannot put
        # back. git exits 0 there, so only the tree tells. The clean pop is the control —
        # without it, "every autostash is a conflict" would pass the same assertions.
        if vs_env git clone -q "$vs/r.git" "$vs/stash" 2>/dev/null &&
           vs_env git clone -q "$vs/r.git" "$vs/clean" 2>/dev/null &&
           printf 'uncommitted\n' > "$vs/stash/f" && printf 'uncommitted\n' > "$vs/clean/f" &&
           printf 'other\n' > "$vs/a/g" && vs_env git -C "$vs/a" add g &&
           vs_env git -C "$vs/a" commit -qm other &&
           vs_env git -C "$vs/a" push -q "$vs/r.git" HEAD:refs/heads/main 2>/dev/null; then
            vs_env bash "$LIBSH" vault-sync "$vs/clean" >/dev/null 2>&1; vs_rc=$?
            [ "$vs_rc" -eq 0 ] ||
                problems+="vault-sync returned $vs_rc when the autostash re-applied cleanly, and that is a sync"$'\n'
            printf 'theirs again\n' > "$vs/a/f" && vs_env git -C "$vs/a" commit -qam again &&
                vs_env git -C "$vs/a" push -q "$vs/r.git" HEAD:refs/heads/main 2>/dev/null
            vs_err=$(vs_env bash "$LIBSH" vault-sync "$vs/stash" 2>&1 >/dev/null); vs_rc=$?
            [ "$vs_rc" -eq 3 ] ||
                problems+="vault-sync returned $vs_rc when the autostash left conflict markers, and a conflict is 3"$'\n'
            # A 3 must say how to get out of it, or the vault cannot be saved into again.
            grep -qFe 'git add' <<<"$vs_err" ||
                problems+="vault-sync stopped on unmerged files without saying how to clear them"$'\n'
            grep -qFe 'autostash' <<<"$vs_err" ||
                problems+="vault-sync did not say the edits that failed to re-apply are in the stash"$'\n'
            vs_env bash "$LIBSH" vault-sync "$vs/stash" >/dev/null 2>&1; vs_rc=$?
            [ "$vs_rc" -eq 3 ] ||
                problems+="vault-sync returned $vs_rc on the next run over the same markers, and a conflict is 3"$'\n'
        else
            problems+="vault-sync: could not build the autostash fixture — that branch went untested"$'\n'
        fi
    else
        problems+="vault-sync: could not build the mid-rebase fixture — the conflict branch went untested"$'\n'
    fi
    rm -rf "$TMPLIB"
    if [ -n "$problems" ]; then
        fail "lib/brain.sh: vault-sync/stamp-field misbehave" "$problems"
    else
        pass "lib/brain.sh: stamp-field spares neighbouring fields, vault-sync tells its outcomes apart"
    fi
fi

# ─── 4e. lint-collect works on a fixture vault ───────────────────────────────
# Verified by RUNNING it on a vault where every class of finding is present exactly once,
# the same way 4b/4c verify the guard and archive. Grepping for shape would be doubly
# useless here: before these checks moved into lib/ they lived as prose, every session
# rewrote them, and a measurement on 2026-08-04 found 11 false positives out of 11 in one
# such implementation. The fixture also pins down what must NOT be a finding.
if [ -f "$LIBSH" ]; then
    problems=""
    LCV=$(mktemp -d)
    mkdir -p "$LCV/proj/wiki" "$LCV/proj/sessions" "$LCV/other/wiki" "$LCV/00-system"

    # The registry knows both projects — plus one that is not on disk.
    printf -- '# Index\n- [[proj/_PROJECT|proj]]\n- [[other/_PROJECT|other]]\n- [[ghost/_PROJECT|ghost]]\n' \
        > "$LCV/00-system/index.md"

    # proj: prose over budget, For future Claude over budget, updated gone stale.
    {
        printf -- '---\nproject: proj\nupdated: 2020-01-01\n---\n\n## Current state\n'
        i=0; while [ $i -lt 55 ]; do echo "state line $i"; i=$((i + 1)); done
        printf -- '\n## Последняя сессия\n'
        i=0; while [ $i -lt 6 ]; do echo "2026-01-0$((i + 1)) — entry $i"; i=$((i + 1)); done
        printf -- '\n## For future Claude\n'
        i=0; while [ $i -lt 25 ]; do echo "constant $i"; i=$((i + 1)); done
    } > "$LCV/proj/_PROJECT.md"

    # Taskboard: past all three thresholds, both closure markers. Plus the PAIR that
    # decides `closed-outside-done`: a ticked item in `In progress`, which `sweep-closed`
    # files and which must therefore NOT be counted, and a ticked item in `Backlog`, which
    # nothing files and which must. One without the other proves nothing — asserting only
    # the Backlog item passes on a check that counts both, and asserting only the
    # In progress item passes on a check that counts neither.
    {
        printf -- '## In progress\n'
        i=0; while [ $i -lt 320 ]; do echo "- [ ] task $i"; i=$((i + 1)); done
        echo "- [x] 2026-01-05 — ticked here, sweep-closed files it"
        printf -- '\n## Done\n'
        i=0; while [ $i -lt 12 ]; do echo "- [x] 2026-01-01 — done $i"; i=$((i + 1)); done
        i=0; while [ $i -lt 12 ]; do echo "- ✅ 2026-01-02 — done ✅ $i"; i=$((i + 1)); done
        i=0; while [ $i -lt 300 ]; do echo "tail $i"; i=$((i + 1)); done
        printf -- '\n## Backlog\n'
        echo "- ✅ 2026-01-06 — ticked here, nothing files it"
        echo "- [ ] still open"
    } > "$LCV/proj/taskboard.md"

    # The map is older than the last session.
    printf -- '---\nupdated: 2019-01-01\n---\n# map\n' > "$LCV/proj/architecture-map.md"
    # Three sessions: two carry zone, the third does not -> key-uniformity.
    printf -- '---\ndate: 2026-06-01\nzone: root\n---\nx\n'  > "$LCV/proj/sessions/2026-06-01_1000_session.md"
    printf -- '---\ndate: 2026-06-02\nzone: back\n---\nx\n'  > "$LCV/proj/sessions/2026-06-02_1000_session.md"
    printf -- '---\ndate: 2026-02-01\n---\nx\n'              > "$LCV/proj/sessions/2026-02-01_1000_session.md"

    # Notes: one without a backlink, one without a sibling, one with no links at all.
    printf -- '---\ndate: 2026-06-01\n---\nbody [[note-sibling]]\n'         > "$LCV/proj/wiki/note-backless.md"
    printf -- '---\ndate: 2026-06-01\n---\nbody [[../_PROJECT|_PROJECT]]\n' > "$LCV/proj/wiki/note-sibling.md"
    printf -- '---\ndate: 2026-06-01\n---\nno links at all\n'              > "$LCV/proj/wiki/note-alone.md"

    # A draft older than 14 days.
    printf -- '---\ndate: 2026-01-01\nstatus: draft\n---\ndraft body\n' > "$LCV/proj/wiki/draft-old.md"

    # Decision notes: off-schema status, a broken reference, the legacy form — plus TWO
    # cases that must NOT be findings: `supersedes: ~` (YAML null) and a quotation of the
    # legacy form inside a fenced block.
    printf -- '---\nstatus: partially-superseded-by x\ndate: 2026-06-01\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-offschema.md"
    printf -- '---\nstatus: accepted\nsuperseded-by: decision-nowhere\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-brokenref.md"
    printf -- '---\nstatus: superseded-by: decision-x.md\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-legacyform.md"
    printf -- '---\nstatus: accepted\nsupersedes: ~\n---\n[[../_PROJECT|_PROJECT]]\n```\nstatus: superseded-by: decision-x.md\n```\n' \
        > "$LCV/proj/wiki/decision-clean.md"

    # A reference field carrying the note name PLUS prose, whose target EXISTS
    # (`decision-clean.md`, written just above). The whole point is which finding it
    # earns: `decision-field`, about the schema, and never `decision-ref`, which would be
    # a false claim about a file that is right there — and would send the reader to
    # recreate a note instead of trimming a field.
    printf -- '---\nstatus: accepted\nsupersedes: ["decision-clean (only the fork half, the rest stands)"]\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-prosefield.md"
    # Two BROKEN references in one note. The key used to name the note alone, so this
    # emitted one key twice — and a duplicate key makes `lint-diff` refuse the whole run.
    printf -- '---\nstatus: accepted\nsupersedes: decision-nowhere-a\ncorrected-by: decision-nowhere-b\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-tworefs.md"
    # The two LIST forms `/brain-save` prescribes ("multiple corrections accumulate as a
    # YAML list"). Both used to be read as the text after the colon, and both broke
    # silently, in opposite directions (2026-09-29): the flow list below — two names, both
    # on disk — read as one value whose `, ` looked like prose, a false `decision-field`
    # reported from live use in goprofi-voronka; the block list read as EMPTY, so 24
    # references in the live vault were never checked at all.
    printf -- '---\nstatus: accepted\nsupersedes: [decision-clean.md, decision-brokenref.md]\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-flowlist.md"
    printf -- '---\nstatus: accepted\ncorrected-by:\n  - decision-clean.md\n  - decision-nowhere-c.md\n  - decision-nowhere-e\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-blocklist.md"
    # One list, three kinds of element: a good name, a quoted sentence carrying a COMMA
    # (splitting inside quotes would turn one prose value into two), and a missing name.
    # Owed: exactly one `decision-field` and one `decision-ref` on the field — the elements
    # go into the details — and the good name in neither.
    printf -- '---\nstatus: accepted\nsupersedes: [decision-clean, "decision-clean (one half, the rest stands)", decision-nowhere-d]\n---\n[[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/proj/wiki/decision-mixedlist.md"

    # An unterminated frontmatter block.
    printf -- '---\ndate: 2026-06-01\nbody with no closing rule\n' > "$LCV/proj/wiki/broken-fm.md"

    # A key a template emits EMPTY almost everywhere is not a convention. Measured
    # 2026-08-04: `supersedes:` is empty in 29 of cadrika's 32 notes, and a threshold
    # counting the key's presence declared the three lacking the empty line to be the
    # violators. Here: `supersedes:` is empty in three of four and absent in one. That
    # must not be a finding; if the threshold ever counts presence again, it will be.
    i=1; while [ $i -le 3 ]; do
        printf -- '---\nstatus: accepted\ndate: 2026-06-0%s\nsupersedes:\n---\n[[../_PROJECT|_PROJECT]] [[decision-empty-1]]\n' \
            "$i" > "$LCV/other/wiki/decision-empty-$i.md"
        i=$((i + 1))
    done
    printf -- '---\nstatus: accepted\ndate: 2026-06-04\n---\n[[../_PROJECT|_PROJECT]] [[decision-empty-1]]\n' \
        > "$LCV/other/wiki/decision-nosupersedes.md"

    # other: it IS in the registry; what it contributes is a duplicate basename
    # note-alone, which makes the bare [[note-alone]] in its note ambiguous.
    # Its `updated:` is COMPUTED, never a literal. A fixture asserting "this project is
    # NOT stale" against a hardcoded date decays into a red on a fixed calendar day with
    # nobody touching the code: written 2026-08-04 as `2026-08-01`, it crossed the 14-day
    # threshold on 2026-08-16 and failed the whole gate. Every other date here is
    # deliberately ancient (2020, 2026-01), so only the freshness assertion needs this.
    # 13 days, not 0: it must also prove the threshold is `> 14` and not `>= 1`.
    printf -- '---\nproject: other\nupdated: %s\n---\n## Current state\nbrief\n' "$PF_FRESH" \
        > "$LCV/other/_PROJECT.md"
    printf -- '---\ndate: 2026-06-01\n---\nlink [[note-alone]] and [[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/other/wiki/note-alone.md"
    # A quotation of that same bare link in backticks must NOT be a finding. Plus an
    # unpaired backtick earlier in the file: without resetting the state on a blank line
    # it inverted the reading of everything after it (measured on the live connections.md).
    printf -- '---\ndate: 2026-06-01\n---\nparagraph with an unpaired backtick `here\n\nquoted `[[note-alone]]` in backticks [[../_PROJECT|_PROJECT]]\n' \
        > "$LCV/other/wiki/note-quotes.md"

    # A project the registry does not know.
    mkdir -p "$LCV/unreg"
    printf -- '---\nproject: unreg\nupdated: %s\n---\n## Current state\nbrief\n' "$PF_FRESH" \
        > "$LCV/unreg/_PROJECT.md"

    # A project NESTED inside another project. This is the class the inventory kept
    # losing: measured 2026-08-04, `nf-content/MWR-Dima` — its own _PROJECT.md, its own
    # taskboard, its own wiki, an entry in the registry — was invisible to every
    # per-project check, because the project list was built from the top level. The file
    # sweeps always saw it, so the discrepancy read as a regression rather than a gap in
    # coverage.
    mkdir -p "$LCV/other/nested/sessions"
    printf -- '---\nproject: nested\nupdated: 2020-01-01\n---\n## Current state\nbrief\n' \
        > "$LCV/other/nested/_PROJECT.md"
    # A session the project file never recorded — that, not the calendar, is what
    # stale-project reports since 2026-08-16 (see check 45).
    printf -- '---\ndate: 2020-06-01\n---\nx\n' \
        > "$LCV/other/nested/sessions/2020-06-01_1000_session.md"

    # A file under .gitignore must still be found: the sweep walks the filesystem, not
    # the git index. The session shell on macOS replaces grep with ugrep --ignore-files,
    # which skips such a file silently — that must not happen here.
    printf -- 'ignored/\n' > "$LCV/.gitignore"
    mkdir -p "$LCV/ignored"
    printf -- '---\ndate: 2026-01-01\nstatus: draft\n---\nhidden draft\n' > "$LCV/ignored/hidden-draft.md"

    out="$LCV/out.txt"
    if bash "$LIBSH" lint-collect "$LCV" > "$out" 2>"$LCV/err.txt"; then :; else
        problems+="lint-collect failed on the fixture: $(head -1 "$LCV/err.txt")"$'\n'
    fi
    want() { grep -q "^$1	" "$out" || problems+="class not found: $1"$'\n'; }
    nope() { grep -q "^$1	" "$out" && problems+="false finding: $1"$'\n'; }

    # Three independent limits since 2026-08-16, never their sum: Current state (lines),
    # the session list (ENTRIES) and For future Claude (lines).
    want 'current-state:proj'
    want 'session-list:proj'
    want 'ffc-budget:proj'
    nope 'prose-budget:proj'   # the summed metric was removed — it double-counted two
                               # sections that already carry their own limits
    want 'stale-project:proj'
    want 'taskboard-inprogress:proj'
    nope 'taskboard-size:proj'   # the metric was removed 2026-08-04 — it must not come back
    want 'taskboard-done:proj'
    want 'map-stale:proj'
    want 'key-uniformity:proj/sessions'
    want 'stale-draft:proj/wiki/draft-old'
    want 'stale-draft:ignored/hidden-draft'
    want 'wiki-no-backlink:proj'
    want 'wiki-no-sibling:proj'
    want 'wiki-no-links:proj'
    want 'decision-schema:proj/wiki/decision-offschema.md'
    want 'decision-ref:proj/wiki/decision-brokenref.md#superseded-by'
    want 'decision-legacy:proj/wiki/decision-legacyform.md'
    # A reference field carrying prose is a SCHEMA finding, and must not also be — or
    # instead be — a claim that the target is missing: `decision-clean.md` is on disk.
    want 'decision-field:proj/wiki/decision-prosefield.md#supersedes'
    nope 'decision-ref:proj/wiki/decision-prosefield.md#supersedes'
    # Two broken references in one note owe two keys, not one key twice. The uniqueness
    # assertion below is what turns a duplicate red, but only if both lines exist.
    want 'decision-ref:proj/wiki/decision-tworefs.md#supersedes'
    want 'decision-ref:proj/wiki/decision-tworefs.md#corrected-by'
    # Lists are read element by element. Asserted on the VALUE where a key alone would
    # pass on both editions: the block list's finding must name both missing elements, in
    # ONE line (one per element would repeat the key, and lint-diff refuses a repeat), and
    # not the one on disk. (The flow list's non-findings sit below `nope_pre`, which is
    # defined there — called above it, it is "command not found" and never red.)
    grep -q '^decision-ref:proj/wiki/decision-blocklist.md#corrected-by	decision-nowhere-c, decision-nowhere-e does not exist$' "$out" ||
        problems+="a block list was not read element by element, or its two missing names did not share ONE finding"$'\n'
    grep -q '^decision-field:proj/wiki/decision-mixedlist.md#supersedes	carries prose, not an identifier: decision-clean (one half, the rest stands)$' "$out" ||
        problems+="a quoted list element with a comma was split, or its prose was not reported as one value"$'\n'
    grep -q '^decision-ref:proj/wiki/decision-mixedlist.md#supersedes	decision-nowhere-d does not exist$' "$out" ||
        problems+="a missing name in a mixed list was not reported, or the good name was reported with it"$'\n'
    want 'frontmatter:proj/wiki/broken-fm.md'
    want 'ambiguous-link:other/wiki/note-alone.md'
    want 'project-unregistered:unreg'
    want 'registry-stale:ghost'
    # The nested project must reach the per-project checks, not only the file sweeps.
    want 'stale-project:other/nested'
    want 'project-unregistered:other/nested'
    # What must not appear. The reference keys carry a `#field` suffix, so these are
    # matched on the PREFIX — a `nope` demanding the tab would pass by construction.
    nope_pre() { grep -q "^$1" "$out" && problems+="false finding: $1"$'\n'; }
    nope_pre 'decision-ref:proj/wiki/decision-clean.md'
    nope_pre 'decision-field:proj/wiki/decision-flowlist.md'
    nope_pre 'decision-ref:proj/wiki/decision-flowlist.md'
    nope 'decision-legacy:proj/wiki/decision-clean.md'
    nope 'ambiguous-link:other/wiki/note-quotes.md'
    nope 'stale-project:other'
    nope 'key-uniformity:other/decisions'
    # `closed-outside-done` reports what NO TOOL files. Two sections are exempt, not one:
    # `Done` (archive files it) and `In progress` (sweep-closed files it). Exactly one of
    # the two ticked items planted above is outside both, so the count is 1 — counting the
    # In progress item as well would read 2, which is how `goprofi-voronka` came to report
    # 91 against a baseline of 28 on 2026-09-04.
    grep -q '^closed-outside-done:proj	1 closed items outside Done' "$out" ||
        problems+="closed-outside-done did not report exactly the 1 item no tool files (In progress is exempt: sweep-closed walks it)"$'\n'
    grep -qE '^closed-outside-done:proj	.*(In progress|В работе)' "$out" &&
        problems+="closed-outside-done named In progress, the section sweep-closed files by construction"$'\n'
    grep -q '^closed-outside-done:proj	.*Backlog' "$out" ||
        problems+="closed-outside-done did not name Backlog, where the unfiled item actually sits"$'\n'
    # The Done counter must see both markers: 12 + 12 = 24 > 20; either alone would miss.
    grep -q '^taskboard-done:proj	24 ' "$out" ||
        problems+="the Done counter did not add [x] and ✅ together (expected 24)"$'\n'
    # Output contract: keys are unique, or lint-diff refuses to run.
    d=$(cut -f1 "$out" | sort | uniq -d)
    [ -z "$d" ] || problems+="keys are not unique: $(printf '%s' "$d" | tr '\n' ' ')"$'\n'
    # Every line must be key<TAB>detail.
    grep -qv "	" "$out" && problems+="lines without a tab — the output contract is broken"$'\n'

    # Empty input must fail, never print a green. That has twice cost two weeks of a
    # blind release gate (mapfile, except ImportError).
    mkdir -p "$LCV/nothing"
    bash "$LIBSH" lint-collect "$LCV/nothing" >/dev/null 2>&1 &&
        problems+="lint-collect printed a green for an empty directory"$'\n'
    mkdir -p "$LCV/nomd" && printf -- '# x\n' > "$LCV/nomd/a.md"
    bash "$LIBSH" lint-collect "$LCV/nomd" >/dev/null 2>&1 &&
        problems+="lint-collect did not require a single _PROJECT.md"$'\n'
    bash "$LIBSH" lint-collect "$LCV/nope" >/dev/null 2>&1 &&
        problems+="lint-collect accepted a path that does not exist"$'\n'

    rm -rf "$LCV"
    if [ -n "$problems" ]; then
        fail "lint-collect is wrong on the fixture" "$problems"
    else
        pass "lint-collect exercised on a fixture: 20 finding classes, 4 non-findings, empty input fails"
    fi
fi

# ─── 4d. The version is never hardcoded in a template ────────────────────────
# `brain-version:` was a dead field: a literal in the brain-init template that had to be
# edited by hand at every release — and was not. Measured 2026-08-03: 8 projects carry
# "1.3", two carry "1.5.0", none carry 1.6.0, and no command read the field at all.
# The version now comes from the installed VERSION, and /brain-save stamps it.
missing=""
if grep -qE '^brain-version:[[:space:]]*"[0-9]' "$SCRIPT_DIR/commands/brain-init.md"; then
    missing+="brain-init.md: brain-version hardcoded as a literal — it will drift silently at release"$'\n'
fi
grep -q 'BRAIN_VERSION' "$SCRIPT_DIR/commands/brain-init.md" ||
    missing+="brain-init.md: the template does not substitute the version"$'\n'
grep -qE 'brain\.sh" version|brain\.sh version' "$SCRIPT_DIR/commands/brain-init.md" ||
    missing+="brain-init.md: does not say where the version comes from (call brain.sh version)"$'\n'
grep -q 'stamp-field .*brain-version' "$SCRIPT_DIR/commands/brain-save.md" ||
    missing+="brain-save.md: brain-version is not stamped — the field goes dead again"$'\n'
for s in install.sh update.sh; do
    grep -q 'lib/VERSION' "$SCRIPT_DIR/$s" ||
        missing+="$s: does not write lib/VERSION — the installed system will not know its version"$'\n'
    # The stamp must tell a clean tree from a dirty one. The normal order of work is
    # edit -> update.sh (try it) -> commit, so without --dirty VERSION records `describe`
    # from BEFORE the commit and lags silently: measured 2026-08-03, _PROJECT.md received
    # -10-g34f5287 while -12-g9a657fe was actually installed.
    grep -qE 'describe[^|]*--dirty' "$SCRIPT_DIR/$s" ||
        missing+="$s: describe without --dirty — the version stamp lags when editing before a commit"$'\n'
done
if [ -n "$missing" ]; then
    fail "the system version is not tracked (brain-version is a dead field)" "$missing"
else
    pass "the version comes from the installed VERSION and is stamped on save"
fi

# ─── 5. The legacy supersession form ─────────────────────────────────────────
# `status: superseded-by: x` — a double colon, invalid YAML: Obsidian cannot read that
# note's frontmatter at all and it drops out of every property query.
# The list is read without `mapfile`: that arrived in bash 4.0, and macOS ships
# /bin/bash 3.2. Until 2026-08-02 mapfile stood here, and on the Mac checks 5-6 did not
# run AT ALL: the array stayed unbound, grep received empty input, and both printed ✓.
# The release gate was itself falsely green on one of the two working machines.
ALL_MD=()
while IFS= read -r _f; do ALL_MD+=("$_f"); done < <(find "$SCRIPT_DIR" -name '*.md' -not -path '*/.git/*')
if [ "${#ALL_MD[@]}" -eq 0 ]; then
    fail "no .md found — checks 5-6 did not run (empty input, not a clean repository)"
fi
hits=$(strip_inline_code "${ALL_MD[@]}" | grep "status:[[:space:]]*superseded-by:" || true)
if [ -n "$hits" ]; then
    fail "one-line legacy supersession form (invalid YAML)" "$hits"
else
    pass "supersession is two fields everywhere (status + superseded-by)"
fi

# ─── 6. Bare wikilinks to non-unique names ───────────────────────────────────
# A class of bug that recurred three times (2026-07-14/15): _PROJECT.md,
# architecture-map.md, and wiki notes duplicated across projects. Obsidian resolves a
# bare link to the first shortest-path match — silently, into another project.
NONUNIQUE="_PROJECT|architecture-map|taskboard|index|connections"
hits=$(strip_inline_code "${ALL_MD[@]}" | grep -E "\[\[($NONUNIQUE)(\|[^]]*)?\]\]" || true)
if [ -n "$hits" ]; then
    fail "bare [[wikilink]] to a name that is not unique in the vault (needs an explicit path)" "$hits"
else
    pass "non-unique names are always addressed by an explicit path"
fi

# ─── 7. Frontmatter YAML validity ────────────────────────────────────────────
# A check must fail when there is nothing to run it with, or nothing to run it on. Until
# 2026-08-03 a missing python3 skipped it silently and entirely, and a missing PyYAML hit
# `sys.exit(0)` — on macOS, where the module is not installed, it printed ✓ having parsed
# not a single block. Exactly the same class as `mapfile` in checks 5-6, and found the
# same week, one function below it. Green must mean "ran and is clean", never "did not
# run". Compare check 14 and the empty-input rule.
# Interpreter candidates in order: an explicit $PYTHON, the repo's .venv, the system
# python3. The first one that can actually import PyYAML wins — "python3 exists" and
# "the check can be run" are different facts, and the script used to confuse them in
# favour of green. .venv is in .gitignore and is created once:
# python3 -m venv .venv && .venv/bin/pip install pyyaml
PYBIN=""
for cand in "${PYTHON:-}" "$SCRIPT_DIR/.venv/bin/python" python3; do
    [ -n "$cand" ] || continue
    command -v "$cand" >/dev/null 2>&1 || continue
    "$cand" -c 'import yaml' >/dev/null 2>&1 || continue
    PYBIN="$cand"
    break
done
if [ -z "$PYBIN" ]; then
    fail "no interpreter with PyYAML — the YAML check did not run" \
         "create one: python3 -m venv .venv && .venv/bin/pip install pyyaml"
else
    out=$("$PYBIN" - "$SCRIPT_DIR" 2>/dev/null <<'PY'
import sys, pathlib
import yaml
root = pathlib.Path(sys.argv[1])
n = 0
for p in sorted(root.rglob("*.md")):
    if ".git" in p.parts or ".venv" in p.parts:
        continue
    text = p.read_text(encoding="utf-8", errors="replace")
    if not text.startswith("---"):
        continue
    end = text.find("\n---", 3)
    if end == -1:
        continue
    n += 1
    try:
        yaml.safe_load(text[3:end])
    except Exception as e:
        print(f"{p.relative_to(root)}: {str(e).splitlines()[0]}")
print("PARSED %d" % n)
PY
)
    parsed=$(echo "$out" | sed -n 's/^PARSED //p')
    bad=$(echo "$out" | grep -v '^PARSED ')
    if [ -n "$bad" ]; then
        fail "invalid YAML in frontmatter" "$bad"
    elif [ -z "$parsed" ] || [ "$parsed" -eq 0 ]; then
        fail "the YAML check found no frontmatter block at all — empty input, not a clean repo"
    else
        pass "frontmatter parses in every .md ($parsed blocks)"
    fi
fi

# ─── 8. The distributed zip has not fallen behind its source ─────────────────
# Found 2026-07-22: brain-onboard.zip had not been rebuilt since 06-27 and was shipping
# v1.3 to outside users — along with the `status: superseded-by: x` form that v1.5.0
# declared invalid YAML. The artefact is built by hand, so it drifts silently.
ZIP="$SCRIPT_DIR/chat-skills/brain-onboarding/brain-onboard.zip"
ZIP_SRC="$SCRIPT_DIR/chat-skills/brain-onboarding/SKILL.md"
if [ -f "$ZIP" ] && [ -f "$ZIP_SRC" ] && command -v unzip >/dev/null 2>&1; then
    if diff -q <(unzip -p "$ZIP" 'brain-onboarding/SKILL.md' 2>/dev/null) "$ZIP_SRC" >/dev/null 2>&1; then
        pass "brain-onboard.zip matches its source SKILL.md"
    else
        fail "brain-onboard.zip has drifted from chat-skills/brain-onboarding/SKILL.md — rebuild it"
    fi
else
    # No `else` until 2026-08-19: a missing `unzip`, or a deleted archive, produced no pass,
    # no fail and no gap — the check simply ceased to exist, and the only trace was a
    # summary total that nothing states in advance. Proved by removing the zip (74 checks
    # became 73, no new red) and by running with `unzip` off the PATH (same). That is the
    # rule from the PyYAML incident, broken two functions below where it is written down:
    # a check whose tool is missing must fail, never skip.
    zipwhy=""
    [ -f "$ZIP" ]     || zipwhy="the archive is missing"
    [ -f "$ZIP_SRC" ] || zipwhy="${zipwhy:+$zipwhy; }the source SKILL.md is missing"
    command -v unzip >/dev/null 2>&1 || zipwhy="${zipwhy:+$zipwhy; }unzip is not installed"
    fail "the zip check could not run, so it proves nothing" "  $zipwhy"
fi

# ─── 9. Conventional Commits since the rule was adopted ──────────────────────
# Adopted 2026-07-23. History before that date is not rewritten retroactively — the same
# principle as semver above. `release:` is this repo's own type for tag commits (see
# `release: adopt semver, tag v1.4.0`).
CC_CUTOFF="2026-07-23"
CC_TYPES='feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert|release'
hits=""
while IFS= read -r line; do
    [ -z "$line" ] && continue
    hash="${line%% *}"
    msg="${line#* }"
    grep -qE "^($CC_TYPES)(\([a-zA-Z0-9_.-]+\))?!?: .+" <<<"$msg" || \
        hits+="$hash: $msg"$'\n'
done < <(git -C "$SCRIPT_DIR" log --no-merges --since="$CC_CUTOFF 00:00:00" --format="%h %s" 2>/dev/null)
if [ -n "$hits" ]; then
    fail "commits since $CC_CUTOFF do not follow Conventional Commits" "$hits"
else
    pass "commits since $CC_CUTOFF follow Conventional Commits"
fi

# ─── 10. The CLAUDE.md template opens no state section ───────────────────────
# Found 2026-07-25 on the live dimarch: `## Current state` in a project CLAUDE.md had
# grown to 490 lines of dated chronicle and carried 6 facts the vault had already
# corrected. The file is loaded in full every session, before the topic is known — state
# does not belong there. The check reads the Step 4 fenced block specifically (the
# CLAUDE.md template): in the _PROJECT.md template in the same file, `## Current state`
# is legitimate.
CLAUDE_TPL=$(awk '
    /^## Step 4: Create CLAUDE.md/ { seen = 1; next }
    !seen { next }
    /^[[:space:]]*```/ { fence++; if (fence == 2) exit; next }
    fence == 1 { print }
' "$SCRIPT_DIR/commands/brain-init.md")
if [ -z "$CLAUDE_TPL" ]; then
    fail "the CLAUDE.md template was not found in brain-init.md Step 4 — the check did not run"
elif grep -qE '^#{2,3} +(Current state|Статус)' <<<"$CLAUDE_TPL"; then
    fail "the CLAUDE.md template in brain-init.md opened a state section — that belongs to _PROJECT.md"
else
    # The chat skill writes a project CLAUDE.md too, and was outside this check until
    # 2026-08-19 — its template carried `## Current state`, so every project onboarded from
    # a chat started with a finding `claude-md-audit` reports on the first save. Same rule,
    # same defect, a different file: the scope was the whole gap. Fifth such scope gap found
    # in one day, which is why it is worth widening rather than patching the one template.
    cs_state=""
    for csf in "$SCRIPT_DIR"/chat-skills/*/SKILL.md; do
        [ -f "$csf" ] || continue
        # Scoped to the CLAUDE.md artifact. A chat skill emits several files from one
        # document, and `## Current state` is CORRECT in the _PROJECT.md one — the first
        # draft of this widening reported that legitimate template, the same mistake
        # check 10 avoids for brain-init by reading one fenced block by name.
        h=$(awk '
            /^### Artifact .* — CLAUDE\.md/ { want = 1; next }
            /^### Artifact /               { want = 0 }
            !want { next }
            /^[[:space:]]*```/ { inb = !inb; next }
            inb && /^#{2,3} +(Current state|Статус)/ { print FNR ": " $0 }
        ' "$csf")
        [ -n "$h" ] && cs_state+="  $(basename "$(dirname "$csf")")/SKILL.md: $h"$'\n'
    done
    if [ -n "$cs_state" ]; then
        fail "a chat skill writes a state section into the CLAUDE.md it generates" "$cs_state"
    else
        pass "the CLAUDE.md template opens no state section (brain-init and the chat skills)"
    fi
fi

# ─── 10b. The CLAUDE.md template opens no third copy of the inventory ────────
# Sibling of check 10, reading the same Step 4 fenced block. The answer to question 5
# (the stack) used to be written into three files at once: _PROJECT.md (Step 3),
# architecture-map.md (Step 3c) and CLAUDE.md (Step 4). /brain-save maintains the first
# two; nobody maintains the third, and for a public repo Step 5 puts it in .gitignore, so
# it is the one copy never seen changing. Measured 2026-08-04 on second-brain-setup
# itself: the copy still named three bash scripts six weeks after lib/brain.sh became the
# fourth, while the vault copy was correct throughout. An empty $CLAUDE_TPL is already
# handled by check 10 above.
if [ -z "$CLAUDE_TPL" ]; then
    : # check 10 already failed on this; no need to say it twice
elif grep -qE '^#{2,3} +(Stack|Стек)' <<<"$CLAUDE_TPL"; then
    fail "the CLAUDE.md template in brain-init.md opened an inventory section — that belongs to _PROJECT.md and architecture-map.md"
elif grep -qF 'ANSWER TO QUESTION 5' <<<"$CLAUDE_TPL"; then
    fail "the CLAUDE.md template in brain-init.md pastes answer 5 whole — only the constraints from it belong in Rules"
else
    pass "the CLAUDE.md template does not duplicate the stack inventory"
fi

# ─── 11. The criterion separating the three memories is present ──────────────
# The rule exists only while its text is in the prompts: SKILL.md carries the criterion
# itself, brain-save applies it in Step 0a when editing CLAUDE.md Block 2.
missing=""
grep -qi 'What belongs where' "$SCRIPT_DIR/SKILL.md" || missing+="SKILL.md: no 'What belongs where' section"$'\n'
grep -qi 'can this be false tomorrow' "$SCRIPT_DIR/SKILL.md" || missing+="SKILL.md: no expiry test"$'\n'
grep -qi 'expiry test' "$SCRIPT_DIR/commands/brain-save.md" || missing+="brain-save.md: Step 0a does not refer to the expiry test"$'\n'
# The fourth home, added 2026-08-05. The criterion named three memories and was silent on
# the global ~/.claude/CLAUDE.md, so a session in one project wrote a lesson from that
# project into the file every project loads — and it sat there for two days before anyone
# asked where it came from. That directory is not version-controlled, does not travel
# between machines, and no check in this package reaches it: widest reach, weakest
# guarantees. Silence in a criterion about homes reads as "no opinion", which is how the
# one place with no guard at all became a plausible place to write.
grep -qF '~/.claude/CLAUDE.md' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: the global CLAUDE.md is not named among the homes — the one with no guard"$'\n'
grep -qi 'never written to the global\|is ever written to the global' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: nothing forbids writing a project lesson into the global CLAUDE.md"$'\n'
# A deferral recorded as a condition expires in the world, not in the file: no date moves,
# so nothing looks stale. The rule has to be stated where every session reads it, because
# there is nothing mechanical to notice it.
grep -qi 'against its CONDITION' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: a deferral is not stated to be checked by its condition"$'\n'
if [ -n "$missing" ]; then
    fail "lost the criterion for what lives in CLAUDE.md and what lives in the vault" "$missing"
else
    pass "the memory-separation criterion is present (SKILL.md + brain-save Step 0a)"
fi

# ─── 12. The vault is synced before writing ──────────────────────────────────
# The shared registries 00-system/*.md are edited by every session on every machine, so
# writing on top of a stale checkout guarantees a conflict at push. The step must sit
# BEFORE the first write (otherwise it is useless) and must never block the save when the
# network is down — an unsaved session costs more than a deferred sync.
# Since v1.7.0 the pull itself lives in lib/brain.sh, so the requirement is checked where
# it belongs: the mechanics in the library, the call order in the prompt. That is not a
# weakening — both halves are required and the absence of either fails the check.
BS="$SCRIPT_DIR/commands/brain-save.md"
missing=""
if [ -f "$LIBSH" ]; then
    grep -q 'pull --rebase --autostash' "$LIBSH" || missing+="lib/brain.sh: no pull --rebase --autostash"$'\n'
    grep -qE 'timeout [0-9]+ git .*pull' "$LIBSH" || missing+="lib/brain.sh: the pull is not under timeout — an unreachable remote will hang the session"$'\n'
    grep -q 'return 3' "$LIBSH" || missing+="lib/brain.sh: a conflict is not told apart from other refusals (no exit 3)"$'\n'
    grep -q 'return 2' "$LIBSH" || missing+="lib/brain.sh: an unreachable remote is not told apart from success (no exit 2)"$'\n'
else
    missing+="lib/brain.sh is missing — there is nothing to sync with"$'\n'
fi
# All five commands touch the vault, so all five sync it. Until v1.7.0 this check looked
# at brain-save only, so the gap between the Block 2 rule ("a command that writes to the
# vault") and the implementation (one command of four) was machine-invisible — the rule
# existed, three commands ignored it, and nothing showed that. /brain-setup was the fifth,
# missing from the list and from the rule until 2026-12-25.
# Each pair is "command -> its first write": the sync must sit strictly above. A step
# placed after the first write is not weaker, it is inert.
for pair in \
    "brain-save.md:^## Step 0b" \
    "brain-init.md:^## Step 2" \
    "brain-ingest.md:^## Step 3" \
    "brain-setup.md:^## Step 2" \
    "brain-lint.md:^## Step 5"; do
    cmd_name="${pair%%:*}"
    write_marker="${pair#*:}"
    cf="$SCRIPT_DIR/commands/$cmd_name"
    if [ ! -f "$cf" ]; then
        missing+="$cmd_name is missing — the sync check did not run"$'\n'
        continue
    fi
    # The call must be EXECUTABLE, not a sentence about the call. Until 2026-08-19 this
    # grepped the whole file, so prose satisfied it: proved by deleting the invocation from
    # /brain-save entirely and leaving one English line — the check stayed green. This is
    # the rule whose absence conflicted three shared registries in a single day.
    sync_ln=$(exec_blocks "$cf" | grep -F 'vault-sync' | head -1 | cut -d: -f1)
    write_ln=$(grep -n "$write_marker" "$cf" | head -1 | cut -d: -f1)
    if [ -z "$sync_ln" ]; then
        missing+="$cmd_name: does not call vault-sync"$'\n'
    elif [ -z "$write_ln" ]; then
        missing+="$cmd_name: first-write marker not found ($write_marker) — the ordering check did not run"$'\n'
    elif [ "$sync_ln" -ge "$write_ln" ]; then
        missing+="$cmd_name: the sync sits after the first write (line $sync_ln against $write_ln)"$'\n'
    fi
done
if [ -n "$missing" ]; then
    fail "the vault-sync-before-write step was lost" "$missing"
else
    pass "all 5 commands sync the vault before their first write, pull under timeout"
fi

# ─── 12b. Syncing before READING (the session-start protocol) ────────────────
# Symmetric to 12 and added for the same reason with the sign reversed: writing was
# closed first because a push conflict is loud, while reading is silent. A session
# routinely opens _PROJECT.md and taskboard.md in the state they had at its last visit to
# THIS machine, giving nothing away — the files are there and look current. Hence false
# conclusions that a task is open when another machine closed it yesterday.
# Every place is required: SKILL.md reaches every project (including the 9 created before
# the rule, which no template will ever reach), and each template that WRITES a CLAUDE.md
# guarantees execution in the projects it creates.
missing=""
sk="$SCRIPT_DIR/SKILL.md"
sync_ln=$(grep -n 'vault-sync' "$sk" | head -1 | cut -d: -f1)
read_ln=$(grep -n 'Always load at session start' "$sk" | head -1 | cut -d: -f1)
if [ -z "$sync_ln" ]; then
    missing+="SKILL.md: the start protocol does not sync the vault before reading"$'\n'
elif [ -z "$read_ln" ]; then
    missing+="SKILL.md: start-of-session load marker not found — the check did not run"$'\n'
fi
# The templates are DERIVED from the heading they write, never listed. Until 2026-09-15
# this check named brain-init.md alone, while the chat skill generates the same block: it
# lacked the step until 2026-08-04, gained it by hand, and nothing would have seen it go
# again. A further template is caught here without anyone extending a list. Within each
# block the step must sit above the first read of _PROJECT.md — below it, the read it
# exists to protect has already happened. No `{n,m}` in the awk: BSD awk is a target.
n_tpl=0
while IFS= read -r tf; do
    [ -n "$tf" ] || continue
    n_tpl=$((n_tpl + 1))
    rel=${tf#"$SCRIPT_DIR"/}
    blk=$(awk '/^##+ (At s|S)ession start/ { on = 1; next } on && (/^#+ / || /^```/) { exit } on' "$tf")
    s_ln=$(grep -n 'vault-sync' <<<"$blk" | head -1 | cut -d: -f1)
    r_ln=$(grep -n '_PROJECT\.md' <<<"$blk" | head -1 | cut -d: -f1)
    if [ -z "$s_ln" ]; then
        missing+="$rel: the CLAUDE.md template's session-start block carries no vault-sync step"$'\n'
    elif [ -z "$r_ln" ]; then
        missing+="$rel: the session-start block never reads _PROJECT.md — the ordering was not checked"$'\n'
    elif [ "$s_ln" -gt "$r_ln" ]; then
        missing+="$rel: vault-sync comes after the first read of _PROJECT.md — that read is already stale"$'\n'
    fi
done <<EOF
$(grep -lE '^##+ (At s|S)ession start' "$SCRIPT_DIR"/commands/*.md "$SCRIPT_DIR"/chat-skills/*/SKILL.md 2>/dev/null)
EOF
# brain-init and the chat skill both write one; fewer means the enumeration broke, and an
# empty list would otherwise pass as "every template is fine".
[ "$n_tpl" -ge 2 ] ||
    missing+="found $n_tpl CLAUDE.md template(s) with a session-start block, expected at least 2 — the enumeration did not run"$'\n'
if [ -n "$missing" ]; then
    fail "reading the vault is not synced — a stale checkout reads as current" "$missing"
else
    pass "session start syncs the vault before reading (SKILL.md + $n_tpl CLAUDE.md templates)"
fi

# ─── 13. A vault search always carries -F or -E ──────────────────────────────
# Measured 2026-08-02 on the live vault: the literal `[[architecture-map]]` without -F
# returned 304 files instead of 17 (the brackets read as a character class), and
# `docker|colima` without -E returned 1 file instead of 37 (in a basic regex `|` is not an
# operator). Both misses are silent and return a normal exit code, so the session believes
# the answer: one way it drowns in noise, the other it concludes the vault holds nothing
# and moves on. The rule is deliberately stricter than the defect — the flag is required
# even where the pattern is obviously harmless: "does this pattern contain a metacharacter"
# needs judgement, "is the flag there" needs none.
# The broken form must not be documented in these files — describe it in words, or without -r.
#
# The third silent-empty mode, added 2026-08-05 after a session in another project hit it:
# the flags above decide how a pattern is READ, the quoting decides whether the command RUNS.
# In zsh a glob matching no file is fatal — the command never starts, the shell's complaint
# is printed before any redirection reaches the command (so `2>/dev/null` cannot hide it),
# and through a pipe the status is still 0. An unquoted file-type filter therefore cancels
# the search and returns nothing, which reads exactly like a clean vault. Check 18 keeps this
# form out of the package's own prompt blocks; it cannot reach a search a session types by
# hand, and that is where it was measured — so the only defence is the rule in SKILL.md,
# which every session loads. Hence a check on the rule's presence and on its premise.
missing=""
grep -qi 'Searching the vault' "$SCRIPT_DIR/SKILL.md" || missing+="SKILL.md: no section about searching the vault"$'\n'
for flag in '`grep -rF`' '`grep -rE`'; do
    grep -qF "$flag" "$SCRIPT_DIR/SKILL.md" || missing+="SKILL.md: $flag is not prescribed"$'\n'
done
grep -qF -- "--include='*.md'" "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: the quoted-glob form is not prescribed (an unquoted one cancels the search)"$'\n'
# A line of invalid UTF-8 is skipped by the stock macOS grep under a UTF-8 locale, with no
# sign in the exit code — found 2026-09-24 through `rename`. lib/ is pinned (check 39); a
# search a session types by hand is reached only by the rule, and so is its exception: C
# stops `-i` from folding Cyrillic, which in a Russian vault would cost more than it saves.
grep -qF 'LC_ALL=C grep -rF' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: the C pin for a vault search is not prescribed (the stock grep skips lines of invalid UTF-8)"$'\n'
grep -qF 'Not with `-i` on Cyrillic' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: the C pin is prescribed without its exception — under C, -i stops folding Cyrillic"$'\n'
# Premise, not prose: assert the two outcomes on this machine rather than trusting the
# paragraph. Where zsh is absent the premise is a coverage GAP, not a failure. Until
# 2026-12-06 it failed, by analogy with check 7's PyYAML, and the analogy was wrong:
# PyYAML is how check 7 reads its SUBJECT, so without it nothing was checked; zsh is only
# where this rule's failure HAPPENS, and every half of the check that reads the repo runs
# without it. A red here demanded a shell the package does not need — measured on the first
# Debian-family machine, bash only, where the gate stayed red over nothing the repo held.
# The gap is confessed from this branch, the one where the work did not happen (check 49).
if ! command -v zsh >/dev/null 2>&1; then
    gap "the premise of check 13 — no zsh on this machine, so the cancelled unquoted glob cannot be reproduced; run where zsh is the session shell, as on macOS"
else
    zg=$(mktemp -d)
    printf 'colima\n' > "$zg/a.md"
    # Empty output is NOT the signal to assert on: a glob that expands and then matches no
    # file leaves stdout just as empty as a command the shell refused to start. Measured
    # here 2026-08-05 by planting a file the bare glob matches — the first draft of this
    # check stayed green through it, which is the "presence is not equivalence" class again.
    # What separates the two is stderr: a cancelled command leaves the shell's complaint
    # there, a grep that merely found nothing leaves it empty. Piped, so the 0 that hides
    # the failure downstream is exercised as well.
    zu=$(cd "$zg" && zsh -c 'grep -rF --include=*.md colima . | cat' 2>"$zg/err")
    zerr=$(cat "$zg/err")
    # Quoted: must find the line. Guards against a green that only means grep is broken.
    zq=$(cd "$zg" && zsh -c "grep -rF --include='*.md' colima . | cat" 2>/dev/null)
    [ -n "$zu" ] && missing+="zsh ran an unquoted glob and it matched — the premise is gone"$'\n'
    [ -z "$zerr" ] && missing+="zsh did not refuse the unquoted glob — the rule's premise no longer holds"$'\n'
    grep -qF colima <<<"$zq" ||
        missing+="the quoted form found nothing either — the test proves nothing"$'\n'
    rm -rf "$zg"
fi
for f in "${TARGETS[@]}"; do
    h=$(grep -no 'grep -r[a-zA-Z]*' "$f" | grep -vE ':grep -r[a-zA-Z]*[EF]' || true)
    [ -n "$h" ] && missing+="$(basename "$f"): bare grep -r without -F/-E on lines $(echo "$h" | cut -d: -f1 | tr '\n' ' ')"$'\n'
done
if [ -n "$missing" ]; then
    fail "a vault search is prescribed in a form that silently loses matches" "$missing"
else
    pass "vault searches carry -F or -E, quote their globs, and pin C where the pattern allows it"
fi

# ─── 14. The scripts are bash 3.2 compatible ─────────────────────────────────
# macOS ships /bin/bash 3.2 — one of the two working machines, not an exotic case.
# Incident 2026-08-02: this very file used mapfile (bash 4.0); on the Mac the array stayed
# unbound, checks 5-6 received empty input and printed ✓ without ever running. The release
# gate was blind on half the fleet for ten days.
# `bash -n` does not catch this: the syntax is valid, only the builtin is missing at
# runtime. The literals are assembled from pieces on purpose — otherwise the file would
# match itself, the same reason TARGETS excludes preflight.sh (see the header).
B4="(map""file|read""array|declare -""A|local -""A|\\\$\\{[A-Za-z_][A-Za-z0-9_]*(\\^\\^|,,)\\})"
hits=""
# lib/*.sh is in scope, and its absence was the whole point: until 2026-08-19 this loop
# read the three repo scripts and NOT lib/brain.sh — 2400+ lines that are the entire
# implementation and the file a stock macOS runs under /bin/bash 3.2 (it is started as
# `bash`, found on PATH — a Mac with Homebrew bash first on PATH runs it under that instead,
# which is why a green on the working Mac does not by itself cover the floor). Proved by
# mutation: `declare -A` plus `mapfile` inserted into vault_sync left the gate unchanged
# and this check printed its pass. That is the incident it was written from, recurring in
# the file it was written to protect. Check 53 already scans both; this one had not been
# widened with it.
n_b4=0
for s in "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/lib/*.sh; do
    [ -f "$s" ] || continue
    n_b4=$((n_b4 + 1))
    h=$(grep -nE "$B4" "$s" | grep -vE '^[0-9]+:[[:space:]]*#' || true)
    [ -n "$h" ] && hits+="$(basename "$s"): $h"$'\n'
done
[ "$n_b4" -gt 0 ] || hits+="check 14 opened no script — empty input, not a clean repo"$'\n'
if [ -n "$hits" ]; then
    fail "a bash 4+ construct in a script (macOS /bin/bash is 3.2)" "$hits"
else
    pass "the scripts are bash 3.2 compatible (4 bash 4+ constructs absent, $n_b4 files)"
fi

# ─── 15. /brain-lint sweeps the whole vault for ambiguous links ──────────────
# Check 6 above greps the REPOSITORY — the templates in SKILL.md and commands/. This class
# had no auditor of the vault itself: all four repairs (135+ links, 07-14, 07-15, 07-26 and
# today) were done by one-off scripts, which is why the class kept returning — no standing
# instrument could see it.
# Worse: measured 2026-08-03, authoring discipline has nothing to do with it. Five
# puzzlebot-voronka notes from 06-28…07-04 carried 33 CORRECT bare links until
# goprofi-voronka appeared on 07-29 reusing those five names — the links became ambiguous
# retroactively, with no edit to them, three days after a lint had declared the vault clean
# of this class. So it is caught only by a recurring vault-wide sweep asking "is this name
# still unique", and Step 4b must exist.
missing=""
LINT="$SCRIPT_DIR/commands/brain-lint.md"
[ -s "$LINT" ] || fail "commands/brain-lint.md is empty or missing — check 15 did not run"
LIB="$SCRIPT_DIR/lib/brain.sh"
grep -qF 'ambiguous-link:' "$LIB" || missing+="lib: no ambiguous-link sweep"$'\n'
grep -qF 'uniq -d' "$LIB" || missing+="lib: the sweep does not look for duplicate basenames (uniq -d)"$'\n'
grep -qE 'grep -rn?F' "$LIB" || missing+="lib: the sweep searches without -F"$'\n'
grep -qiE 'whatever the scope|whole vault' "$LIB" ||
    missing+="lib: the sweep is not declared vault-wide (scoped to a project it is blind)"$'\n'
grep -qF 'ambiguous-link' "$LINT" ||
    missing+="brain-lint.md: the ambiguous-link finding is undescribed — the session will not know what to do"$'\n'
grep -qiE 'already exists in another project|not unique across the whole vault' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md: the rule is narrowed to _PROJECT.md — the retroactive case is lost"$'\n'
if [ -n "$missing" ]; then
    fail "ambiguous links are not checked in the vault (this class returned 4 times)" "$missing"
else
    pass "/brain-lint Step 4b sweeps the vault for ambiguous links, and SKILL.md states the rule generally"
fi

# ─── 16. Frontmatter templates declare themselves a minimum + a lookup step ──
# A project may require keys the package cannot know (goprofi-voronka: `zone:` on session
# logs and decision notes — a monorepo split into zones). The defect was not "the template
# forgot a field": the rule sat in that project's CLAUDE.md and was loaded every session,
# but at the moment of writing a fenced block with three keys reads as exhaustive.
# An explicit template at hand beats a rule read two hundred messages ago — so the template
# must declare itself incomplete out loud, and a lookup step must sit before the write.
# Measured 2026-08-03: 4 logs of 55 and 2 decision notes of 100 without `zone:`, the last
# two on 08-01, twice in one day.
missing=""
BS="$SCRIPT_DIR/commands/brain-save.md"
grep -qF 'Step 0c' "$BS" || missing+="brain-save.md: no local-conventions lookup step (0c)"$'\n'
# The step must precede both templates, or it is inert — like a sync after the write.
c_ln=$(grep -n '^## Step 0c' "$BS" | head -1 | cut -d: -f1)
s1_ln=$(grep -n '^## Step 1:' "$BS" | head -1 | cut -d: -f1)
if [ -z "$c_ln" ] || [ -z "$s1_ln" ]; then
    missing+="brain-save.md: Step 0c or Step 1 not found — the ordering check did not run"$'\n'
elif [ "$c_ln" -ge "$s1_ln" ]; then
    missing+="brain-save.md: the lookup step sits after the first template (line $c_ln against $s1_ln)"$'\n'
fi
# Everything above asserts PRESENCE — the words "Step 0c" and a line number. Nothing in
# the gate ran the step. Proved 2026-08-19 by replacing the whole body of
# `local_conventions()` with `return 0`: the gate did not move, and a session would then
# write template-only frontmatter and lose the project's own key, which is the original
# defect restored in full. So the step is now EXECUTED against a fixture carrying one
# extra key, and the key must appear in the output.
lc=$(mktemp -d)
mkdir -p "$lc/pj/sessions" "$lc/pj/wiki"
printf -- '---\nproject: pj\nupdated: %s\nstatus: active\n---\n## Current state\nx\n' "$PF_ANCIENT" > "$lc/pj/_PROJECT.md"
printf -- '---\ndate: %s\nzone: backend\n---\nlog\n' "$PF_ANCIENT" > "$lc/pj/sessions/${PF_ANCIENT}_1000_session.md"
printf -- '---\nstatus: accepted\ndate: %s\nzone: backend\n---\n[[../_PROJECT|_PROJECT]]\n' "$PF_ANCIENT" > "$lc/pj/wiki/decision-x.md"
printf -- '# CLAUDE.md\n\nEvery session log carries `zone:` in its frontmatter.\n' > "$lc/CLAUDE.md"
lc_out=$(bash "$LIBSH" local-conventions "$lc" pj "$lc/CLAUDE.md" 2>&1); lc_rc=$?
# The key must be named BY THE SOURCE THAT READS THE ENTRIES, not merely present somewhere
# in the output. The first version asked for `zone` anywhere, and the fixture's CLAUDE.md
# quotes a rule about `zone:` — so the frontmatter reader could be removed entirely and this
# stayed green. Found 2026-08-19 by `--mutate`: gutting `_fm_keys` turned nothing red, and
# the hole was in this assertion rather than in the code. Both entry sources are pinned.
grep -qE '^session-log[[:space:]].*zone' <<<"$lc_out" ||
    missing+="local-conventions did not name the key on the session-log line (rc $lc_rc): ${lc_out:-<no output>}"$'\n'
grep -qE '^decision-note[[:space:]].*zone' <<<"$lc_out" ||
    missing+="local-conventions did not name the key on the decision-note line (rc $lc_rc): ${lc_out:-<no output>}"$'\n'
# And it must FAIL rather than print silence when it could read none of its three sources —
# "this project has no local conventions" and "I read nothing" are different facts.
lc_out=$(bash "$LIBSH" local-conventions "$lc" nosuchproject 2>&1); lc_rc=$?
[ "$lc_rc" -ne 0 ] ||
    missing+="local-conventions returned 0 for a project it could not read at all"$'\n'
rm -rf "$lc"
# Both templates — the log and the decision note — must call themselves a minimum.
grep -qiE 'minimum, not the full list' "$BS" ||
    missing+="brain-save.md: the session-log template is not declared a minimum"$'\n'
grep -qiE 'Minimum frontmatter' "$BS" ||
    missing+="brain-save.md: the decision-note template is not declared a minimum"$'\n'
# The value is derived per entry while the key carries over — a copied value lies silently.
grep -qiE 'derive each .*value|value derived' "$BS" ||
    missing+="brain-save.md: lost the rule that the key carries over and the value is derived"$'\n'
grep -qF 'key-uniformity' "$SCRIPT_DIR/lib/brain.sh" ||
    missing+="lib: no frontmatter key-uniformity check"$'\n'
grep -qF 'key-uniformity' "$SCRIPT_DIR/commands/brain-lint.md" ||
    missing+="brain-lint.md: the key-uniformity finding is undescribed"$'\n'
if [ -n "$missing" ]; then
    fail "local frontmatter conventions are unprotected (the template reads as exhaustive)" "$missing"
else
    pass "templates declare themselves a minimum, the lookup step precedes the write, lint 10b present"
fi

# ─── 17. The taskboard counter sees both markers and measures more than Done ─
# Two defects of the same "green is not the same as checked" class, found 2026-08-03.
# (1) The counter looked for `- [x]` only, while cadrika writes `- ✅` — its 16 closed
#     items were invisible, and the threshold would not have fired at a hundred either.
# (2) The threshold counted Done only, so goprofi-voronka passed as healthy at 2131 lines
#     with 1074 of them in `## In progress` — a section a session cannot hold in context,
#     which is how tasks get appended blind and duplicated.
# The same distortion was fixed for _PROJECT.md by replacing total size with a prose
# budget.
missing=""
BL="$SCRIPT_DIR/lib/brain.sh"
grep -qF '✅' "$BL" || missing+="lib: the Done counter does not know the ✅ marker"$'\n'
grep -qF '[x]' "$BL" || missing+="lib: the Done counter does not know the [x] marker"$'\n'
# This looks for the measurement itself, not the words "In progress" in prose: the first
# version of this check matched the description of the finding and would not have noticed
# the code being deleted.
grep -qE '^[[:space:]]*prog=\$\(' "$BL" ||
    missing+="lib: no measurement of the In progress section size (the prog= variable)"$'\n'
# The Done counter must count INSIDE the Done section. Measured 2026-08-03: counted
# file-wide, goprofi-voronka gave 83 against 19, dimarch 31 against 8, this repo's own
# taskboard 65 against 5 — closed sub-items of open tasks were counted as archivable
# entries.
# The counters moved into _budget_* (one implementation for the lint and for the write,
# check 25), so this reads their bodies rather than the call site. The required property
# is the same and is not weakened: the Done counter must carry a section filter.
done_body=$(awk '/^_budget_done\(\)/ { f = 1 } f { print } f && /^}/ { exit }' "$BL")
if [ -z "$done_body" ]; then
    missing+="lib: no _budget_done function — nowhere to check the Done counter"$'\n'
else
    grep -qF '## (Done|Завершено)' <<<"$done_body" ||
        missing+="lib: the Done counter does not know where the Done section is"$'\n'
    # The section pattern being present is not enough: it can sit in the body without
    # taking part in the count. The counting line must be GUARDED by that flag. Caught by
    # a negative test 2026-08-04: removing the flag from the condition left this green.
    grep -qE '^[[:space:]]*d &&' <<<"$done_body" ||
        missing+="lib: the Done counter counts file-wide, not within the Done section"$'\n'
fi
grep -qE '^BUDGET_PROG=[0-9]{2,}' "$BL" ||
    missing+="lib: the In progress section has no threshold (BUDGET_PROG)"$'\n'
grep -qF '"$prog" -gt "$BUDGET_PROG"' "$BL" ||
    missing+="lib: the In progress size is not compared against its threshold"$'\n'
grep -qF 'taskboard-inprogress:' "$BL" ||
    missing+="lib: the In progress metric was lost — only Done is measured again"$'\n'
if [ -n "$missing" ]; then
    fail "the taskboard counter is blind again (a marker or a metric)" "$missing"
else
    pass "the taskboard counter sees [x] and ✅, and measures Done + In progress + size"
fi

# ─── 18. Prompt code blocks run in the session's shell (zsh on macOS) ────────
# The bash 3.2 floor (check 14) covers *.sh — they carry their own shebang. But fenced
# blocks inside SKILL.md and commands/*.md are executed by the session's shell, and on the
# Mac that is zsh.
# Measured 2026-08-03, both silently green: `[ "$a" \< "$b" ]` fails in zsh with
# `condition expected` (a map-freshness step printed "ok" for every project, including one
# that was behind), and `for p in $LIST` does not word-split in zsh (the whole list was
# processed as a single string). The boundary drawn: anything needing shell specifics
# lives in lib/brain.sh (its own shebang, guaranteed bash); what stays in a prompt block
# must behave identically in bash and zsh.
hits=""
for f in "${TARGETS[@]}"; do
    blocks=$(code_blocks "$f")
    h=""
    # `\<` / `\>` inside [ ]: in zsh that is a redirection, not a string comparison
    echo "$blocks" | grep -nE '\[[^]]*\\[<>]' >/dev/null 2>&1 &&
        h+="  \\< or \\> inside [ ] — in zsh that is not a comparison"$'\n'
    # word-splitting an unquoted variable: zsh does not do it
    echo "$blocks" | grep -nE 'for [A-Za-z_]+ in \$[A-Za-z_{]' >/dev/null 2>&1 &&
        h+="  for ... in \$VAR — in zsh the variable is not split into words"$'\n'
    # ${var:0:1} — the indexing semantics differ
    echo "$blocks" | grep -nE '\$\{[A-Za-z_][A-Za-z0-9_]*:[0-9]+:[0-9]+\}' >/dev/null 2>&1 &&
        h+="  \${var:N:M} — the indexing differs"$'\n'
    # arrays: 0-indexed in bash, 1-indexed in zsh
    echo "$blocks" | grep -nE '\$\{[A-Za-z_]+\[[@*]\]\}' >/dev/null 2>&1 &&
        h+="  arrays — 0-indexed in bash, 1-indexed in zsh; move this into lib/"$'\n'
    # builtins zsh does not have at all
    echo "$blocks" | grep -nE '\b(map''file|read''array|declare -''A|shopt)\b' >/dev/null 2>&1 &&
        h+="  bash-only builtin — move it into lib/brain.sh"$'\n'
    # The sixth class, found 2026-08-04: the unmatched glob. In zsh that is a fatal
    # error — the command does not run AT ALL — and `2>/dev/null` does not silence it,
    # because the shell prints it before the redirection applies to the command; in bash
    # the same glob is passed through as a literal argument. Neither outcome is an empty
    # list, and the pipeline's exit code stays 0.
    # Measured on /brain-save Step 0c: `ls -1 ".../sessions/"*.md` on a project with no
    # logs — that is, on the very first save of a new project, which is what the step
    # exists for — silently produced nothing. The remedy: `find <dir> -name "<pat>"`,
    # where the pattern is quoted and find expands it, not the shell.
    g=$(unquoted_globs "$f")
    [ -n "$g" ] && h+="  unquoted glob — in zsh a non-match cancels the command:"$'\n'"$(printf '%s\n' "$g" | sed 's/^/    /')"$'\n'
    [ -n "$h" ] && hits+="$(basename "$f"):"$'\n'"$h"
done
if [ "${#TARGETS[@]}" -eq 0 ]; then
    fail "check 18 received no files — empty input, not a clean repo"
elif [ -n "$hits" ]; then
    fail "a construct that differs between bash and zsh in a prompt code block" "$hits"
else
    pass "prompt code blocks are portable between bash and zsh (6 classes absent)"
fi

# ─── 19. A conclusion about state must verify its own premise ────────────────
# One class, found 2026-08-03 on the first save under the new code: a command performs the
# right action and attaches to it a claim whose premise nobody checked. Both instances are
# in /brain-save, and both are silent.
# (1) The version warning called projects holding `1.3` "machines that skipped update.sh".
#     That is not a stamp but a literal from the old /brain-init template: written at
#     project creation, evidence about no machine at all. Five projects were declared
#     behind when they simply had not been saved since 08-03. The formats `1.3` and
#     `v1.6.0-10-g34f5287` are not even ordered against each other.
# (2) "Delete older entries, they remain in sessions/" is a claim about one entry, not a
#     property of the section. The dropped `_mac/mac-setup` entry from 07-15 had no log
#     and still has none; its facts survived in architecture-map.md by luck, not by check.
#     The same case was caught by hand on 07-26 in goprofi-voronka and never reached the
#     rule's text.
missing=""
BS="$SCRIPT_DIR/commands/brain-save.md"
grep -qF 'Compare only real stamps' "$BS" ||
    missing+="brain-save.md: the version comparison does not require both values to be stamps"$'\n'
grep -qF 'v<MAJOR>.<MINOR>.<PATCH>' "$BS" ||
    missing+="brain-save.md: the format of a real stamp is not described"$'\n'
grep -qF 'the old `/brain-init` literal' "$BS" ||
    missing+="brain-save.md: legacy values are not named as the /brain-init literal"$'\n'
grep -qF 'not ordered against each other' "$BS" ||
    missing+="brain-save.md: the two version formats are compared as if ordered"$'\n'
grep -qF 'have not been saved since stamping' "$BS" ||
    missing+="brain-save.md: lost the correct conclusion for a legacy value (not 'an old install')"$'\n'
grep -qF 'Before deleting an entry' "$BS" ||
    missing+="brain-save.md: deleting an entry from the session list carries no precondition"$'\n'
grep -qF 'must exist. If it does not' "$BS" ||
    missing+="brain-save.md: does not require the session log of a deleted entry to exist"$'\n'
if [ -n "$missing" ]; then
    fail "a conclusion about state is drawn without checking its premise (version / entry deletion)" "$missing"
else
    pass "brain-save compares version formats and deletes no entry without a live session log"
fi

# ─── 20. A command name does not guarantee the tool ──────────────────────────
# Check 18 covers shell syntax. This one covers what a command name RESOLVES TO.
# Measured 2026-08-03 on the working Mac: `date` and `xargs` are GNU builds from Homebrew
# (gnubin on PATH), while `ls` and `grep` are shell functions from the Claude Code
# snapshot. One name, three sources, and prompt code cannot know which it gets.
# The failure looks the same every time: the command ran, the output is empty, the check
# is green. That day `date -j` (the BSD form) did not exist at all, and two lint steps
# silently returned zero findings instead of an error; caught only by diffing the baseline.
# A shebang does NOT fix this, unlike the class in check 18: `#!/bin/bash` sets the shell,
# not PATH — lib/brain.sh receives the very same binaries. So the remedy is different:
# flags that mean the same in GNU and BSD, or an explicit fallback in the code.
missing=""
# The patterns are assembled from pieces, or the check would match itself.
NONPORTABLE="date -""j|date -""d|date --""date|stat -""f |stat -""c |sed -""i|readlink -""f|grep -""P"
scanned=0
for f in "$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR"/commands/*.md "$SCRIPT_DIR"/lib/*.sh \
         "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/update.sh"; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # a line with an explicit fallback (two forms joined by ||) is the required remedy.
    # The comment filter is anchored past the `NNN:` that -n prepends: written as `^\s*#`
    # it could never match anything, so the exclusion was dead from the first line it was
    # meant to skip, and `\s` is a GNU extension besides. Found 2026-08-04, when a comment
    # explaining check 38's defect became the first comment this check ever saw.
    # A line is exempt only when its `||` leads to a REAL second form. Until 2026-08-19
    # the exemption was any line containing `||`, so `stat -c … || true` and
    # `date -d … || echo` announced themselves as portable — on BSD they produce exactly
    # the shape this check exists to prevent: the command ran, the output is empty, the
    # green is printed. Proved by inserting both into vault_sync and watching it pass.
    # A line is exempt only when its `||` leads to a REAL second form. Until 2026-08-19 the
    # exemption was any line containing `||`, so `stat -c … || true` and `date -d … || echo`
    # announced themselves as portable — on BSD they produce exactly the shape this check
    # exists to prevent: the command ran, the output is empty, the green is printed. Proved
    # by inserting both into vault_sync and watching it pass.
    #
    # The unit is the STATEMENT, not the line, and the first strict draft learned that by
    # going red on the correct chain it was meant to bless: `_lc_epoch` spells its GNU form,
    # ends the line with `||`, and puts the BSD form on the next line ending in `|| true`.
    # Both halves looked like violations read one line at a time. So a trailing `||` counts
    # as a fallback (it is on the next line), and a line whose predecessor ended in `||` is
    # itself that fallback.
    h=$(awk -v pat="$NONPORTABLE" '
        { line = $0 }
        # Track continuation on the RAW file, before filtering, or the state is lost.
        {
            hit = (line ~ pat)
            is_comment = (line ~ /^[[:space:]]*#/)
            cont_here = (line ~ /\|\|[[:space:]]*$/)
            if (hit && !is_comment && !prev_cont && !cont_here) {
                i = index(line, "||")
                if (i == 0) { print FNR ": " line }
                else {
                    rest = substr(line, i + 2)
                    sub(/^[[:space:]]+/, "", rest)
                    if (rest ~ /^(true|:|echo|exit|return|continue|fi|\}|$)/) print FNR ": " line
                }
            }
            prev_cont = cont_here
        }' "$f")
    [ -n "$h" ] && missing+="$(basename "$f"):"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
done
# The second half of the same class, and it is about the name rather than a flag: `ls` in
# a prompt block is executed by the session's shell, where it can be anything. Measured
# 2026-08-04 on this machine: `ls` is the function `eza --icons=auto` from ~/.zshrc, picked
# up into the Claude Code snapshot. The comment above named `ls` as an example of the
# problem from the start, while the pattern list did not contain it, because the check was
# looking for flags. Parsing the formatted output of somebody else's `ls` is not what a
# command step should rest on: `find` expands the pattern itself and has no output variants.
# Scope is prompts only: a script run as `bash lib/brain.sh` does not inherit shell
# functions (they are not exported), so there `ls` is the real binary.
for f in "${TARGETS[@]}"; do
    [ -f "$f" ] || continue
    h=$(code_blocks "$f" | grep -nE '(^|[|;(&]|[[:space:]])ls([[:space:]]|$)')
    [ -n "$h" ] && missing+="$(basename "$f") — an ls call in a prompt block (in the session shell it may be a function):"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "check 20 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a name that resolves unpredictably, with no fallback (a shebang does not fix it)" "$missing"
else
    pass "non-portable flags and command names are absent or have a fallback ($scanned files)"
fi

# ─── 21. The lint declares its coverage instead of assuming it ───────────────
# A sync makes a checkout CURRENT, not WHOLE: sparse-checkout leaves tracked paths outside
# the working tree, and every lint check then measures a subset while still calling the
# result a pass over the vault. From inside a check, "the file is absent" and "the file was
# never checked out" are indistinguishable — only this step can tell them apart.
# Measured 2026-08-04 on the Mac with /_arch excluded (228 files): `obsidian unresolved`
# reported 93 broken links, 91 of which pointed at files that exist and are correct on the
# other machine; with the exclusion removed, 1 remained. Plus three baseline findings went
# GONE without being fixed: the baseline is shared across machines while visibility is
# per-machine, so --seal from a partial checkout erases the other machine's findings and
# the next run there reports them as NEW. There is no saving in it either — ~4% of the
# checkout — and no privacy: the objects are in .git and readable via `git cat-file`.
lf="$SCRIPT_DIR/commands/brain-lint.md"
if [ ! -f "$lf" ]; then
    fail "check 21: commands/brain-lint.md is missing — empty input, not a clean repo"
else
    missing=""
    grep -qF 'core.sparseCheckout' "$lf" || missing+="does not detect sparse-checkout"$'\n'
    grep -qF 'ls-files -v' "$lf" || missing+="does not catch skip-worktree (the config alone is not enough)"$'\n'
    grep -qF 'PARTIAL' "$lf" || missing+="nothing marks partial coverage"$'\n'
    grep -qE 'Coverage:' "$lf" || missing+="the report template has no coverage line"$'\n'
    grep -qE 'Do not .*--seal|не .*--seal' "$lf" || missing+="does not forbid --seal from a partial checkout"$'\n'
    if [ -n "$missing" ]; then
        fail "brain-lint does not declare its actual coverage — the report will pretend to be complete" "$missing"
    else
        pass "the lint detects a partial checkout, declares coverage, and does not seal from one"
    fi
fi

# ─── 22. The rule about links in notes is meetable and measured ──────────────
# The rule demanded "at least 2 [[wikilinks]] per note", while the decision-note template
# in brain-save produced `[[../_PROJECT]]` plus an optional placeholder — so a note that is
# first on its topic was born in violation, and 6 of 383 were (measured 2026-08-04).
# A bar the project's own template cannot clear is not a standard but a permanent
# violation; it also pushes people to invent links, and a fabricated relation costs more
# than a missing one, because the graph is read as evidence that a relation holds. The rule
# was rewritten as "the backlink is mandatory, a sibling when one exists" and got lint step
# 4c.
missing=""
if [ ! -f "$SCRIPT_DIR/SKILL.md" ] || [ ! -f "$SCRIPT_DIR/commands/brain-lint.md" ]; then
    fail "check 22: no SKILL.md or brain-lint.md — empty input, not a clean repo"
else
    grep -qE 'Minimum 2 \[\[|minimum 2 \[\[' "$SCRIPT_DIR/SKILL.md" \
        && missing+="SKILL.md still demands the unmeetable minimum of 2 links"$'\n'
    grep -qF 'backlink is mandatory' "$SCRIPT_DIR/SKILL.md" \
        || missing+="SKILL.md does not declare the backlink mandatory"$'\n'
    grep -qF 'wiki-no-backlink' "$SCRIPT_DIR/lib/brain.sh" \
        || missing+="lib: the rule has no machine check (no wiki-no-backlink)"$'\n'
    grep -qF 'wiki-no-links' "$SCRIPT_DIR/lib/brain.sh" \
        || missing+="lib: terminal notes are not identified"$'\n'
    grep -qF '_lc_strip' "$SCRIPT_DIR/lib/brain.sh" \
        || missing+="lib: inline code is not stripped — literals will be counted as links"$'\n'
    grep -qF 'wiki-no-sibling' "$SCRIPT_DIR/commands/brain-lint.md" \
        || missing+="brain-lint.md: does not say that a missing sibling link is not a defect"$'\n'
    if [ -n "$missing" ]; then
        fail "the link rule is unmeetable or unmeasured" "$missing"
    else
        pass "the link rule is meetable (backlink + a sibling when one exists) and measured by step 4c"
    fi
fi

# ─── 23. A convention is a key with a VALUE, not the key itself ──────────────
# Step 10b treated a key as a convention by mere presence. The decision-note template emits
# `supersedes:` empty and hardly anyone fills it in — so it counted as a convention, after
# which notes lacking that empty line were declared violators. Measured 2026-08-04: empty or
# absent in 29 of 32 in cadrika, 95 of 100 in goprofi-voronka, 33 of 34 here. The finding was
# noise sitting in a shared baseline, where a green line beside it reads as verified.
# A false finding costs more than a missed one: it trains the reader to skim the list.
# Along the way: `ls` in the old code is the same class as `date -j` (on the Mac it is a
# wrapper function around eza), so counting files moved to find.
lb="$SCRIPT_DIR/lib/brain.sh"
if [ ! -f "$lb" ]; then
    fail "check 23: lib/brain.sh is missing — empty input, not a clean repo"
else
    missing=""
    grep -qF 'only when it carries a VALUE' "$lb" \
        || missing+="10b does not require a non-empty value — an empty template key becomes a convention"$'\n'
    # The pattern is assembled from pieces: otherwise the check would match itself, as
    # check 20 already did on prose where the broken form was quoted verbatim.
    LSCOUNT="ls"" -1 \*\.md"
    grep -qE "$LSCOUNT" "$lb" \
        && missing+="10b counts files with ls (on the Mac that is a wrapper function)"$'\n'
    if [ -n "$missing" ]; then
        fail "Step 10b mistakes a template artefact for a convention" "$missing"
    else
        pass "Step 10b counts only a key with a value as a convention, and counts files with find"
    fi
fi

# ─── Shell script syntax ─────────────────────────────────────────────────────
echo ""
# ─── 25. Budgets are measured at write time, by the lint's own code ──────────
# A threshold only /brain-lint measures is measured a day later by whoever happens to run
# it: the session that CREATED the overrun never learns of it, and it is attributable to
# nobody. Measured 2026-08-03: `_mac/mac-setup` grew 51->62 and 28->35 in a save at 22:03
# and surfaced an hour later on another machine; in the single session 2240 this project's
# own `_PROJECT.md` crossed its budget FOUR times through ordinary status edits, each time
# announced only by a hand-run lint.
# The second half of the check is about there being one implementation. Two copies of a
# threshold drift, and then a "finding" becomes something only one of the two callers can
# see; this project has met that exact shape in four checks already.
bs="$SCRIPT_DIR/commands/brain-save.md"
lb="$SCRIPT_DIR/lib/brain.sh"
missing=""
if [ ! -f "$bs" ] || [ ! -f "$lb" ]; then
    fail "check 25: no brain-save.md or lib/brain.sh — empty input, not a clean repo"
else
    grep -qF 'prose-budget' "$bs" || missing+="brain-save does not call prose-budget"$'\n'
    # Ordering: measuring the taskboard before Step 4 edits it measures the wrong thing.
    n_tb=$(grep -n '^## Step 4:' "$bs" | head -1 | cut -d: -f1)
    n_pb=$(grep -n 'brain-budget\|prose-budget' "$bs" | head -1 | cut -d: -f1)
    if [ -n "$n_tb" ] && [ -n "$n_pb" ]; then
        [ "$n_pb" -gt "$n_tb" ] || missing+="the prose-budget call sits ABOVE the taskboard edit — it measures the previous state"$'\n'
    else
        missing+="Step 4 or the prose-budget call not found — the ordering could not be checked"$'\n'
    fi
    grep -qE 'не заканчивать молча|Never finish the save silently' "$bs" ||
        missing+="an overrun is allowed to finish silently"$'\n'
    # One implementation: the thresholds are variables, and lint_collect reads the same ones.
    for v in BUDGET_CURRENT BUDGET_SESSIONS BUDGET_FFC BUDGET_DONE BUDGET_PROG BUDGET_READ BUDGET_PROJECT_READ; do
        n=$(grep -c "^$v=" "$lb")
        [ "$n" -eq 1 ] || missing+="$v is defined $n time(s), it must be exactly one"$'\n'
        grep -qF "\$$v" "$lb" || missing+="$v is used nowhere"$'\n'
    done
    # Verified by RUNNING it on a fixture rather than grepping shape: three outcomes must differ.
    fx=$(mktemp -d)
    # All three sections are present in every fixture below: a `_PROJECT.md` missing one is
    # not a smaller `_PROJECT.md`, it is a different file, and prose-budget refuses it since
    # 2026-08-29 — an absent section is not a zero. Each fixture still isolates ONE threshold;
    # the other two sections are present and minimal.
    printf -- '---\nupdated: %s\n---\n## Current state\none line\n\n## Последняя сессия\n2026-01-01 — one\n\n## For future Claude\n- one\n' "$PF_ANCIENT" > "$fx/_PROJECT.md"
    printf -- '# tb\n## In progress\n- [ ] one\n## Done\n- [x] 2020-08-01 done\n' > "$fx/taskboard.md"
    bash "$lb" prose-budget "$fx/_PROJECT.md" "$fx/taskboard.md" >/dev/null 2>&1
    [ $? -eq 0 ] || missing+="within budget the exit code is not 0"$'\n'
    # over budget: inflate For future Claude past its threshold
    { printf -- '---\nupdated: %s\n---\n## Current state\none line\n\n## Последняя сессия\n2026-01-01 — one\n\n## For future Claude\n' "$PF_ANCIENT"
      i=0; while [ $i -lt 40 ]; do echo "- line $i"; i=$((i + 1)); done; } > "$fx/_PROJECT.md"
    bash "$lb" prose-budget "$fx/_PROJECT.md" "$fx/taskboard.md" >/dev/null 2>&1
    [ $? -eq 2 ] || missing+="an overrun does not give exit 2"$'\n'
    # The three sections are limited independently, never as a sum. A file whose sections
    # are each within their own limit must pass even when they add up past the old 60:
    # `For future Claude` carries its own threshold and `Последняя сессия` is governed by
    # an entry count, so summing them punished a project twice for one thing and left the
    # only unregulated section — Current state — with whatever remained.
    { printf -- '---\nupdated: %s\n---\n## Current state\n' "$PF_ANCIENT"
      i=0; while [ $i -lt 25 ]; do echo "state line $i"; i=$((i + 1)); done
      printf -- '\n## Последняя сессия\n'
      i=0; while [ $i -lt 5 ]; do echo "2026-01-0$((i + 1)) — entry $i"; echo "  wrapped line"; i=$((i + 1)); done
      printf -- '\n## For future Claude\n'
      i=0; while [ $i -lt 18 ]; do echo "- constant $i"; i=$((i + 1)); done; } > "$fx/_PROJECT.md"
    out=$(bash "$lb" prose-budget "$fx/_PROJECT.md" "$fx/taskboard.md" 2>&1); rc=$?
    [ "$rc" -eq 0 ] ||
        missing+="53 lines across three sections, each within its own limit, still reads as an overrun"$'\n'
    grep -q 'session list (entries): 5/' <<<"$out" ||
        missing+="the session list is not measured in entries"$'\n'
    # Six entries must trip it even though they are fewer lines than five wordy ones.
    { printf -- '---\nupdated: %s\n---\n## Current state\none line\n\n## For future Claude\n- one\n\n## Последняя сессия\n' "$PF_ANCIENT"
      i=0; while [ $i -lt 6 ]; do echo "2026-01-0$((i + 1)) — entry $i"; i=$((i + 1)); done; } > "$fx/_PROJECT.md"
    bash "$lb" prose-budget "$fx/_PROJECT.md" "$fx/taskboard.md" >/dev/null 2>&1
    [ $? -eq 2 ] || missing+="a sixth session entry does not trip the limit"$'\n'
    # An absent section is not a zero. Every counter returns 0 for "the section is empty" and
    # for "the file has no such section", and 0 is inside every budget — so `prose-budget
    # <taskboard.md>` printed three `ok` lines (0/30, 0/5, 0/20) and a wrong argument read as a
    # healthy project. Reported from live use in another project 2026-08-29. The sibling guard
    # (a counter that did not RUN) had existed since the command was written and never covered
    # this: same class, one file apart.
    out=$(bash "$lb" prose-budget "$fx/taskboard.md" 2>&1); rc=$?
    [ "$rc" -eq 1 ] || missing+="a file with none of the sections is not refused (rc=$rc) — a zero passed for health"$'\n'
    grep -q 'no such section' <<<"$out" ||
        missing+="the refusal does not say the section is absent, so it reads as a counter fault"$'\n'
    # The directory form: one argument used to leave the board unmeasured at exit 0, and the
    # board is the half that overruns.
    out=$(bash "$lb" prose-budget "$fx" 2>&1); rc=$?
    grep -q 'taskboard In progress' <<<"$out" ||
        missing+="the project-directory form does not find the taskboard"$'\n'
    # One file given: the board it did NOT measure must be named, never left silent.
    out=$(bash "$lb" prose-budget "$fx/_PROJECT.md" 2>&1)
    grep -q 'NOT MEASURED' <<<"$out" ||
        missing+="a taskboard sitting beside the file is not named as unmeasured"$'\n'
    # a counter did not run: that is an error, not "within budget"
    sed 's|^_budget_ffc()   { _lc_section|_budget_ffc()   { _no_such_counter|' "$lb" > "$fx/broken.sh"
    if cmp -s "$fx/broken.sh" "$lb" || [ ! -s "$fx/broken.sh" ] || ! bash -n "$fx/broken.sh" 2>/dev/null; then
        missing+="META: the counter breakage did not apply — the test would be checking its own typo"$'\n'
    else
        bash "$fx/broken.sh" prose-budget "$fx/_PROJECT.md" "$fx/taskboard.md" >/dev/null 2>&1
        [ $? -eq 1 ] || missing+="a counter that did not run gives no exit 1 (green instead of an error)"$'\n'
    fi
    rm -rf "$fx"
    if [ -n "$missing" ]; then
        fail "the budget is not measured at write time, or is measured by a second implementation" "$missing"
    else
        pass "prose-budget runs after the writes, tells three outcomes apart, thresholds in one place"
    fi
fi

# ─── 35. Key comparison is locale-independent ────────────────────────────────
# The baseline is written on one machine and compared on another, and `comm` requires both
# inputs sorted the same way. Collation is locale-dependent: measured 2026-08-04, the C
# locale orders `Note-Alone.md` before `note-alone.md` while en_US.UTF-8 orders them the
# other way. Feed comm two differently-ordered lists and it reports the SAME key as both
# NEW and GONE in one run — the exact fake delta lint-diff exists to prevent — while its
# "input is not in sorted order" warning goes to stderr, which nothing surfaces.
# Found before a cross-machine verification run, where it would have poisoned every
# comparison and been read as regressions.
# The fix is per-command, never global: under LC_ALL=C a Cyrillic character CLASS degrades
# into a byte range matching any non-ASCII byte (literal Cyrillic patterns still match), so
# exporting it for the whole script would trade one silent error for another. This check
# enforces exactly that shape.
missing=""
LBK="$SCRIPT_DIR/lib/brain.sh"
if [ ! -f "$LBK" ]; then
    fail "check 35: no lib/brain.sh — empty input, not a clean repo"
else
    # Every sort or comm whose output is compared across machines must be pinned.
    unpinned=$(grep -nE '(^|[^C=])\b(sort|comm) ' "$LBK" |
               grep -vE '^[0-9]+:[[:space:]]*#' |
               grep -vE 'LC_ALL=C (sort|comm)' |
               grep -vE 'sort \| tail -1|sort$|\| sort -u \| tr')
    [ -n "$unpinned" ] &&
        missing+="  sort/comm without LC_ALL=C (the order will differ between machines):"$'\n'"$(printf '%s\n' "$unpinned" | cut -c1-90 | sed 's/^/    /')"$'\n'
    # And the reverse: it must NOT be global, or every Cyrillic class reads `café` as Russian.
    grep -qE '^[[:space:]]*export LC_ALL' "$LBK" &&
        missing+="  LC_ALL is exported globally — under C a Cyrillic class matches any non-ASCII byte"$'\n'
    # Behavioural half: the same key set must diff clean against itself under either locale.
    kf=$(mktemp -d)
    printf 'ambiguous-link:other/Note-Alone.md\tx\nambiguous-link:other/note-alone.md\ty\nstale-project:_arch/dimarch\tz\n' > "$kf/f.txt"
    LC_ALL=C       bash "$LBK" lint-diff "$kf/base.txt" --seal < "$kf/f.txt" >/dev/null 2>&1
    out=$(LC_ALL=en_US.UTF-8 bash "$LBK" lint-diff "$kf/base.txt" < "$kf/f.txt" 2>&1)
    case "$out" in
        *NEW*|*GONE*) missing+="  the same key set produced a delta when the locale changed: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-90)"$'\n' ;;
    esac
    rm -rf "$kf"
    if [ -n "$missing" ]; then
        fail "key comparison depends on the locale — fake NEW and GONE between machines" "$missing"
    else
        pass "key comparison is locale-independent (sort/comm pinned to LC_ALL=C, never exported)"
    fi
fi

# ─── 36. lib/ prints data, not prose: everything it emits is English ─────────
# The companion to check 34. That one says a REPORT is in the owner's language; this one
# says the strings `lib/brain.sh` emits are not a report — they are data a session renders.
# The boundary is drawn by who prints it, which a check can see, rather than by what kind
# of text it is, which needs a judgement per string.
# Why it matters beyond tidiness: a finding detail is written into
# `00-system/lint-baseline.txt`, which is committed to the vault and read on every machine.
# Localising it would make a change of working language rewrite the entire baseline.
# Measured 2026-08-04: the details had been Russian (`66 строк при бюджете ~60`) and the
# same session that wrote the language rule turned them English while turning the report
# labels the other way — the file ended up half and half, and nothing could tell.
# Scope is emitted strings only. The awk/grep PATTERNS in this file are Russian on purpose
# (check 33 requires it) and must not be confused for output — so a line is examined only
# where the Cyrillic sits inside a printf/echo format or literal.
missing=""
scanned=0
for f in "$SCRIPT_DIR"/lib/*.sh; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    h=$(LC_ALL=C awk '
        # heredocs are usage text, scanned the same way; comments are check 32.
        /^[[:space:]]*#/ { next }
        /(printf|echo)[[:space:]]/ {
            t = $0
            # Drop everything that is a match pattern rather than a message: awk regex
            # literals /.../ and the bracketed alternations they live in.
            gsub(/\/[^\/]*\//, "", t)
            gsub(/~[[:space:]]*\/[^\/]*\//, "", t)
            if (t ~ /[\320\321]/) print FILENAME ":" FNR ": " $0
        }
    ' "$f")
    # The directory is stripped from the leading FILENAME only (up to the first colon):
    # a greedy `.*/` also ate the offending line itself up to its last slash, so a red
    # here named a line the reader could not find. Same form in checks 32 and 37.
    [ -n "$h" ] && missing+="$(printf '%s\n' "$h" | sed 's|^[^:]*/||; s/^/    /')"$'\n'
done
# And the rule must be stated where a session will read it before writing a report.
grep -q 'is not a speaker' "$SCRIPT_DIR/SKILL.md" ||
    missing+="  SKILL.md does not state that lib/ prints data in English"$'\n'
if [ "$scanned" -eq 0 ]; then
    fail "check 36 opened no files in lib/ — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "lib/ speaks to the user instead of emitting data" "$missing"
else
    pass "lib/ emits English data, the rule is stated in SKILL.md ($scanned files)"
fi

# ─── 37. A matched section name is an identifier: English in every template ──
# Decided 2026-08-04. A matched name is what prose-budget, sweep-closed, archive and
# /brain-lint search for literally, so it is an identifier and identifiers are not
# translated. The Russian spellings stay in every alternation in lib/ forever (check 33
# enforces that) — they are how existing files keep working, not an option for a new one.
# What this replaces: "pick the spelling that fits the vault's language", which had no way
# to converge. Measured 2026-08-04 on the live vault — all 9 taskboards English, while
# _PROJECT.md split 6 projects to 4, and a /brain-init run following the instruction
# literally produced a Russian taskboard unlike any of the nine.
# Templates only. Vault CONTENT is never rewritten by this rule, and this check never
# looks at the vault.
missing=""
scanned=0
for f in "$SCRIPT_DIR"/commands/*.md; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # A heading inside a fenced block is a template being written out.
    h=$(awk '
        /^[[:space:]]*```/ { inb = !inb; next }
        inb && /^#{2,3} +(Статус|Последняя сессия|В работе|Завершено|Бэклог)/ {
            print FILENAME ":" FNR ": " $0 }
    ' "$f")
    [ -n "$h" ] && missing+="$(printf '%s\n' "$h" | sed 's|^[^:]*/||; s/^/    /')"$'\n'
done
# The taskboard template is where the gap was: Step 3 carried a whole subsection on
# heading language and Step 3b none, while the taskboard is made of matched sections.
grep -q 'Every heading here is a matched section' "$SCRIPT_DIR/commands/brain-init.md" ||
    missing+="  brain-init Step 3b does not say its headings are matched sections"$'\n'
# And the rule that makes the Done threshold satisfiable at all. The set of files that
# must carry it is DERIVED, not listed: any command that creates a Done section or hands
# entries to `archive` is a place where an entry gets closed, so a sixth such command is
# caught by this check rather than by someone remembering to extend it.
# The assertion is a line carrying BOTH the date format and a closing verb, not the format
# alone. The first version grepped `YYYY-MM-DD`, which appears 5 times in brain-save.md as
# a session-log filename — so it stayed green with the rule deleted, and its own negative
# test said so. A check that can pass without the property holding is worse than none.
for f in "$SCRIPT_DIR"/commands/*.md; do
    [ -f "$f" ] || continue
    writes_done=$(awk '
        /^[[:space:]]*```/ { inb = !inb; next }
        (inb && /^#{2,3} +Done/) || /brain\.sh archive/ { n++ }
        END { print n + 0 }' "$f")
    [ "$writes_done" -gt 0 ] || continue
    states_rule=$(grep -cE 'YYYY-MM-DD.*clos|clos.*YYYY-MM-DD' "$f")
    [ "$states_rule" -gt 0 ] ||
        missing+="  $(basename "$f") closes Done entries but never says one carries a date"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "check 37 opened no command files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a template writes a matched section in Russian, or the dating rule is missing" "$missing"
else
    pass "templates write matched sections in English, closed entries carry a date ($scanned files)"
fi

# ─── 34. Reports are in the owner's language, identifiers are not ────────────
# Until 2026-08-04 nothing said what language a command should ADDRESS THE USER in. The
# Result blocks were hardcoded English while the surrounding prose followed whatever the
# session happened to be speaking — so the answer was "by accident", and for a
# Russian-speaking owner it came out half and half.
# The setting already existed and was read by nobody for this purpose: the working
# language in 00-shared/CRITICAL_FACTS.md, via `brain.sh vault-language`.
# The half that is easy to get wrong is the exception. Identifiers must NOT be translated:
# a finding key is what `lint-diff` compares, so a translated key reads as one finding
# appearing and another vanishing in the same run — a fabricated delta on both sides.
# Every command that prints a Result block must therefore say both halves.
missing=""
scanned=0
# The mechanism, not only the prose about it. Proved 2026-08-19 by replacing the body of
# `vault_language()` with `return 0`: the gate did not move, and every command would then
# pick a language by accident — the state this rule was written to end. Three outcomes are
# exercised, because the middle one is what makes the answer trustworthy: a profile that
# answers, a profile whose key is present but unanswered, and no profile at all.
vl=$(mktemp -d)
mkdir -p "$vl/answered/00-shared" "$vl/unanswered/00-shared" "$vl/none"
printf -- '# Critical Facts\n\nWorking language: Russian\n' > "$vl/answered/00-shared/CRITICAL_FACTS.md"
printf -- '# Critical Facts\n\nWorking language: (fill in)\n' > "$vl/unanswered/00-shared/CRITICAL_FACTS.md"
vl_out=$(bash "$LIBSH" vault-language "$vl/answered" 2>&1); vl_rc=$?
{ [ "$vl_rc" -eq 0 ] && grep -qF 'Russian' <<<"$vl_out"; } ||
    missing+="  vault-language did not return the recorded language (rc $vl_rc): ${vl_out:-<no output>}"$'\n'
bash "$LIBSH" vault-language "$vl/unanswered" >/dev/null 2>&1
[ $? -eq 2 ] || missing+="  vault-language did not report an unanswered key as exit 2"$'\n'
bash "$LIBSH" vault-language "$vl/none" >/dev/null 2>&1
[ $? -eq 1 ] || missing+="  vault-language did not report a missing profile as exit 1"$'\n'
rm -rf "$vl"
grep -qF 'Language of everything you say to the user' "$SCRIPT_DIR/SKILL.md" ||
    missing+="  SKILL.md: no general rule about the language a command addresses the user in"$'\n'
grep -qF 'Identifiers are never translated' "$SCRIPT_DIR/SKILL.md" ||
    missing+="  SKILL.md: does not say that identifiers are never translated"$'\n'
for f in "$SCRIPT_DIR"/commands/*.md; do
    [ -f "$f" ] || continue
    grep -qE '^## Result' "$f" || continue      # the command has no Result block — nothing to check
    scanned=$((scanned + 1))
    grep -qF 'vault-language' "$f" ||
        missing+="  $(basename "$f"): has a Result block, but the language of its output is not defined"$'\n'
    grep -qiE 'leave every identifier|identifiers?[^.]*exactly as' "$f" ||
        missing+="  $(basename "$f"): does not say that identifiers stay exactly as they are"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "this check found no Result block at all — the input is empty, not clean"
elif [ -n "$missing" ]; then
    fail "the report language is undeclared (or identifiers get translated)" "$missing"
else
    pass "reports print in the vault owner's language, identifiers are never translated ($scanned commands)"
fi

# ─── 33. Section names are matched in BOTH languages ─────────────────────────
# The tool does not switch languages, it matches both name sets at once:
# (Done|Завершено), (In progress|В работе), (Current state|Статус). That is strictly
# stronger than a language setting would be, because a real vault is MIXED — measured
# 2026-08-04: second-brain-setup uses `## Current state` while _mac/mac-setup and two
# _arch projects use `## Статус`, and both must be seen by the same run.
# The danger this check exists for is us: the translation pass of 2026-08-04 walked the
# whole file replacing Russian, and these patterns are Russian. Delete one alternative
# and every check goes blind on Russian-language projects — silently, with a green
# result, because "no findings" and "cannot see the section" look identical from outside.
# The invariant is pairing, not a count: any line of CODE that matches a section name in
# a regex must carry both languages. That survives adding or removing call sites, which
# a pinned number would not.
missing=""
LB="$SCRIPT_DIR/lib/brain.sh"
if [ ! -f "$LB" ]; then
    fail "check 33: no lib/brain.sh — empty input, not a clean repo"
else
    checked=0
    while IFS='|' read -r en ru; do
        # Code lines only (a comment may legitimately quote one side), and only lines
        # where the term is used AS A PATTERN — a report label like "taskboard Done
        # (entries)" is text, not a matcher.
        orphans=$(grep -nE "$en" "$LB" |
                  grep -vE '^[0-9]+:[[:space:]]*#' |
                  grep -E '~ /|grep -qE|_lc_section' |
                  grep -vF "$ru")
        checked=$((checked + 1))
        [ -n "$orphans" ] && missing+="  '$en' is matched without '$ru':"$'\n'"$(printf '%s\n' "$orphans" | cut -c1-90 | sed 's/^/    /')"$'\n'
    done <<'PAIRS'
Done|Завершено
In progress|В работе
Current state|Статус
Last session|Последняя сессия
PAIRS
    # And the reverse: the Russian side must actually be present somewhere, or the pairs
    # above are vacuously satisfied by a file that lost both halves at once.
    # Code lines only: the file header QUOTES these patterns to explain why they stay,
    # and a comment must not be able to satisfy a check about the code. Found by the
    # negative test, which removed ЗАКРЫТО from the matcher and stayed green.
    lb_code=$(grep -vE '^[[:space:]]*#' "$LB")
    for ru in Завершено 'В работе' Статус 'Последняя сессия' ЗАКРЫТО; do
        grep -qF "$ru" <<<"$lb_code" ||
            missing+="  the pattern '$ru' disappeared from the code of lib/brain.sh"$'\n'
    done
    if [ -n "$missing" ]; then
        fail "section names are not matched in both languages — a Russian vault will go invisible" "$missing"
    else
        pass "section names are matched in both languages ($checked pairs + 5 patterns present)"
    fi
fi

# ─── 32. What the repo publishes is English: commits and code comments ───────
# The repo is public. A commit message and a code comment are read by a stranger, and by
# the next maintainer, before anything else. The language rule existed but enumerated
# FILES (`SKILL.md`, `brain-*.md`, file names, Block 1) and named neither commits nor
# comments, while the entire visible history was English.
# On 2026-08-04 eight Russian commits went out: they passed Conventional Commits (check 9
# looks at form, not language) but not the practice.
# Two things this check must tell apart, which a blunt grep conflates:
#   * heredocs in *.sh generate RUSSIAN vault files (index.md, SOUL.md) — that is the
#     user's content, not a comment;
#   * `##` headings inside templates in commands/*.md are content too.
# Translating either would break the vault, so the scope is shell comments outside
# heredocs, plus ```bash blocks in the prompts.
missing=""
scanned=0
for f in "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/update.sh" "$SCRIPT_DIR"/lib/*.sh; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # Quoted spans inside a comment are stripped first: a comment may legitimately
    # QUOTE the Russian section names the code searches for ("Завершено", "В работе"),
    # and documenting that boundary must not itself count as a violation — the same
    # reason strip_inline_code exists for the markdown checks.
    h=$(LC_ALL=C awk '
        /<<[[:space:]]*.?(EOF|USAGE|LY|PY)/ { inhd = 1; next }
        /^[[:space:]]*(EOF|USAGE|LY|PY)[[:space:]]*$/ { inhd = 0; next }
        !inhd && /^[[:space:]]*#/ {
            t = $0
            gsub(/"[^"]*"/, "", t)
            gsub(/`[^`]*`/, "", t)
            gsub(/[^ \t]+\.md/, "", t)      # a filename, not prose — same as in commits
            if (t ~ /[\320\321]/) print FILENAME ":" FNR ": " $0
        }
    ' "$f")
    [ -n "$h" ] && missing+="$(printf '%s\n' "$h" | sed 's|^[^:]*/||; s/^/    /')"$'\n'
done
for f in "$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR"/commands/*.md; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    h=$(LC_ALL=C awk '
        /^[[:space:]]*```/ { inb = !inb; lang = inb ? substr($0, 4) : ""; next }
        inb && lang ~ /^(bash|sh)/ && /^[[:space:]]*#/ && /[\320\321]/ {
            print FILENAME ":" FNR ": " $0 }
    ' "$f")
    [ -n "$h" ] && missing+="$(printf '%s\n' "$h" | sed 's|^[^:]*/||; s/^/    /')"$'\n'
done
# Commit messages, from the date the rule was adopted. History before it is not rewritten,
# the same boundary as check 9.
LANG_SINCE="2026-07-23"
# Subject AND body: the first version looked at `%s` alone and reported zero while two
# commit bodies carried Cyrillic. A check that measures less than it claims is the very
# defect this file exists to catch.
# Filenames are stripped by SHAPE, not against the tracked list: a rename commit names
# the OLD file too, and that name is by definition no longer tracked. A token ending in
# .md is a filename, not prose — ВТОРОЙ_МОЗГ_*.md is a legitimately Russian-named
# user-facing document and a message must be able to name it.
# Per commit, not per line. Quoted spans are stripped for the same reason as in
# comments — a commit explaining what was translated must be able to quote the Russian
# it replaced — but a quote may WRAP, and a line-based sed then sees only half of it and
# reports the commit as prose. Flatten the message first, strip, then test; report the
# commit rather than the line, which is the more useful unit anyway.
#
# ORDER of the three strips is load-bearing, and getting it wrong cost a false red on
# 2026-08-19. With `.md` first, the pattern `[^[:space:]]+\.md` consumed `` `_PROJECT.md` ``
# INCLUDING its opening backtick — leaving the closing one — so backtick pairing shifted by
# one and the next span, `` `## Последняя сессия` ``, lost its delimiter and survived the
# strip. A correct commit was reported as "Russian where the repo speaks to strangers" and
# blocked the tag. Measured on 763b5a7: two matches in the old order, zero when the
# delimited spans are removed first. So: delimited spans (backticks, then quotes) before
# any bare-token pattern, always — a bare pattern cannot be allowed to eat a delimiter.
bad_msgs=""
for c in $(cd "$SCRIPT_DIR" && git log --since="$LANG_SINCE" --format='%H' 2>/dev/null); do
    body=$(cd "$SCRIPT_DIR" && git log -1 --format='%s %b' "$c" | tr '\n' ' ' |
           sed -E 's@`[^`]*`@@g; s@"[^"]*"@@g; s@[^[:space:]]+\.md@@g')
    case "$body" in
        *[А-Яа-яЁё]*) bad_msgs="$bad_msgs$(cd "$SCRIPT_DIR" && git log -1 --format='%h %s' "$c")"$'\n' ;;
    esac
done
[ -n "$bad_msgs" ] && missing+="  commit messages containing Cyrillic:"$'\n'"$(printf '%s\n' "$bad_msgs" | sed 's/^/    /')"$'\n'
# preflight.sh's own check labels. Its COMMENTS are out of scope (dev-only, never
# installed) and the exclusion was written that way — but it leaked onto the labels,
# which are a different thing: this file is tracked in a public repo and prints them.
# Measured 2026-08-04 on Arch: 2 labels of 50 came out Russian, ungrammatically
# ("4 команд"), while the other 48 were English. Nothing was watching, because the
# word "comments" in the exclusion was read as "everything in preflight.sh".
# Backtick spans are stripped for the same reason as in comments: a label may have to
# quote the Russian section name its check is about.
# The same gap one level down, found 2026-12-06: the DETAIL lines under a failing label
# are printed by the same `fail`, and seven of them were Russian (checks 34 and 35) while
# this check read labels only. So the accumulators are in scope too, and they are matched
# by SHAPE (`name+="`) rather than listed by name, so a new one needs nothing extended
# here. `gap` joins `pass` and `fail` for the same reason.
# Still out of scope, and said so: a bare `echo`/`printf`, because most of them write
# fixtures, where Russian is the test's input and not the gate's voice.
scanned=$((scanned + 1))
h=$(LC_ALL=C awk '
    /^[[:space:]]*#/ { next }           # comments are out of scope, see above
    {
        if (match($0, /^[[:space:]]*(pass|fail|gap) "/))  t = substr($0, RSTART + RLENGTH)
        else if (match($0, /[A-Za-z_]+[+]="/))            t = substr($0, RSTART + RLENGTH)
        else next
        # The REST of the line, never "up to the closing quote": a message opening with
        # `$(basename "$f")` closes at that inner quote, and the first draft of this
        # widening read two of the seven lines as empty. Reading too much can only cost a
        # false red, which is loud; reading too little is a line nobody checked.
        gsub(/`[^`]*`/, "", t)
        if (t ~ /[\320\321]/) print FILENAME ":" FNR ": " $0
    }
' "$SCRIPT_DIR/preflight.sh")
[ -n "$h" ] && missing+="$(printf '%s\n' "$h" | sed 's|^[^:]*/||; s/^/    /')"$'\n'
# The rule exists in three places and must name both things in all three.
for f in "$SCRIPT_DIR/CLAUDE.md" "$SCRIPT_DIR/chat-skills/brain-onboarding/SKILL.md"; do
    [ -f "$f" ] || continue
    # A window, not a line: the rule may span a paragraph, and a line-based grep would
    # call the rule's own expanded wording a violation.
    n_rule=$(grep -c 'Language:' "$f")
    n_named=$(awk '
        /Language:/ { w = $0; for (i = 0; i < 6 && (getline nxt) > 0; i++) w = w " " nxt
                      # The exact plural phrases, not any mention of the words: the
                      # neighbouring prose ("a comment and a commit message are read by
                      # strangers") satisfied the weak version of this check, and the
                      # negative test showed it.
                      if (w ~ /commit messages/ && w ~ /code comments/) n++ }
        END { print n + 0 }' "$f")
    [ "$n_rule" -eq "$n_named" ] ||
        missing+="  $(basename "$f"): $n_rule statements of the rule, commits and comments named in $n_named"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "check 32 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "Russian where the repo speaks to strangers" "$missing"
else
    pass "commits, comments, check labels and failure details are English ($scanned files)"
    # The scope is stated out loud, and now names what is IN it as well as what is out —
    # the previous wording named only the exclusion, and the labels fell through the gap.
    echo "      (preflight.sh: its labels and failure details are in scope, its comments are not — dev-only)"
fi

# ─── 31. `grep -q` never ends a pipeline under pipefail ──────────────────────
# `set -uo pipefail` is on line 13. Under it, `grep -q` (and `-qv`) exits at the first
# qualifying input, the producer takes SIGPIPE and dies with 141, and 141 becomes the
# status of the whole pipeline — so a SUCCESSFUL match reads as a failure.
# Measured 2026-08-04: check 26 went red against a fully working warning, and — worse —
# the negative test on it reported a false "goes red", because it was red before the
# mutation too. One such line voids both the check and the test on it.
# The remedy is a here-string — `grep -q PATTERN <<<"$var"` — which is not a pipeline at
# all, so pipefail has nothing to observe and the producer cannot be signalled.
# WHAT THIS CHECK USED TO GET WRONG, and why the exemption is gone (measured 2026-08-16):
# it exempted `printf`/`echo`/`cat`/`sed`/`head -N` as producers that "finish on their own
# and take no SIGPIPE", and prescribed exactly that form as the fix. False. The race is
# decided by the OUTPUT SIZE against the pipe buffer (64 KiB on Linux), not by the kind of
# producer: with a match at 15% depth, `printf | grep -q` returned non-zero 0/200 times at
# 28 KB, 199/200 at 56 KB and 200/200 at 114 KB. Check 33 fed it 42 KB — the grey zone —
# and flapped red on ~20% of preflight runs, naming a different Russian pattern each time
# while lib/brain.sh carried all of them. A release gate that fails at random is worse
# than one that fails: its red is read as noise. So the rule is now absolute — no `grep -q`
# ends a pipeline, whatever produces the input — because "is this output under 64 KB"
# needs a judgement on every call site and grows with the vault, while "is there a pipe"
# needs none.
missing=""
scanned=0
for f in "$SCRIPT_DIR/preflight.sh" "$SCRIPT_DIR"/lib/*.sh "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/update.sh"; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # No producer is exempt (see the note above — the exemption was the defect).
    # Quoted spans are stripped first: a check may legitimately SEARCH for the string
    # "grep -q", and a pattern is data, not a pipeline. Caught by check 33's own line.
    h=$(sed -E "s@'[^']*'@@g; s@\"[^\"]*\"@@g" "$f" | grep -nE '\| *grep -q' |
        grep -vE '^\s*[0-9]+:\s*#')
    [ -n "$h" ] && missing+="$(basename "$f"):"$'\n'"$(printf '%s\n' "$h" | sed 's/^/    /')"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "check 31 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "grep -q at the end of a pipeline: under pipefail the producer's SIGPIPE reads as failure" "$missing"
else
    pass "grep -q never ends a pipeline, whatever produces the input ($scanned files)"
fi

# ─── 29. No personal data goes out to the public repo ────────────────────────
# The rule "do not add personal data to this repo" stood in CLAUDE.md Block 2 from the
# start and had NO machine check — in a Block that requires a check for every rule in it.
# As prose it survives exactly until the next session, and the cost of a mistake is
# irreversible: the repo is public and what was pushed has already been cloned.
# The user name and host are NOT hardcoded but read from the environment: hardcoding them
# would be the very leak this check looks for, and would break it for everyone who
# installs the package.
missing=""
scanned=0
PD_U=$(basename "$HOME")
# The user name is matched as a whole path segment, never as a prefix. `grep -F "/$PD_U"`
# went red on 2026-12-06 on a machine whose user is `dima`: it matched
# `_arch/dimarch`, a vault project name the docs cite, in three files. The name is
# escaped, because it is input and becomes a pattern.
PD_U_RE=$(printf '%s' "$PD_U" | sed 's/[][\.*^$+?(){}|/]/\\&/g')
# The machine name comes from whichever source this system HAS. `hostname` is not a given:
# measured 2026-08-19 on Arch, there is no `hostname` binary at all — PD_HN came out empty,
# the guard below skipped the machine-name scan, and the check still printed "no personal
# data in the tracked files". A leak scanner that silently drops one of its four patterns
# is the same defect class as the PyYAML skip this repo already fixed once, and the rule
# it broke is in Block 2: a check whose tool is missing must fail, never skip.
PD_HN=$(hostname 2>/dev/null || uname -n 2>/dev/null || cat /etc/hostname 2>/dev/null)
PD_HN=$(printf '%s' "$PD_HN" | head -1 | sed 's/\..*//')
[ -n "$PD_HN" ] ||
    fail "check 29 could not determine this machine's name — the leak scan would run one pattern short" \
         "  tried hostname, uname -n and /etc/hostname; name the source explicitly rather than scanning blind"
# The key patterns are assembled from pieces, or the check would match itself.
PD_KEY="sk-""[A-Za-z0-9]{20,}|ghp_""[A-Za-z0-9]{20,}|AKIA""[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY"
PD_FILES=$(cd "$SCRIPT_DIR" && git ls-files 2>/dev/null | grep -v '^preflight\.sh$')
if [ -z "$PD_FILES" ]; then
    fail "check 29 got no file list (git ls-files empty) — empty input, not a clean repo"
else
    for f in $PD_FILES; do
        [ -f "$SCRIPT_DIR/$f" ] || continue
        scanned=$((scanned + 1))
        h=""
        [ -n "$PD_U" ] && grep -qE "/${PD_U_RE}([^A-Za-z0-9_-]|\$)" "$SCRIPT_DIR/$f" 2>/dev/null && h="${h}the user's home path; "
        [ -n "$PD_HN" ] && [ ${#PD_HN} -ge 4 ] && grep -qiF "$PD_HN" "$SCRIPT_DIR/$f" 2>/dev/null && h="${h}the machine name; "
        grep -qE '[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-z]{2,}' "$SCRIPT_DIR/$f" 2>/dev/null && h="${h}e-mail; "
        grep -qE "$PD_KEY" "$SCRIPT_DIR/$f" 2>/dev/null && h="${h}looks like a key or token; "
        [ -n "$h" ] && missing+="  $f: $h"$'\n'
    done
    if [ "$scanned" -eq 0 ]; then
        fail "check 29 opened no files — empty input, not a clean repo"
    elif [ -n "$missing" ]; then
        fail "personal data in a file of the public repo" "$missing"
    else
        pass "no personal data in the tracked files ($scanned files)"
    fi
fi

# ─── 30. Vault data is never executed ────────────────────────────────────────
# Everything in lib/ reads the vault: file names, frontmatter values, note bodies. That is
# INPUT, and part of it arrives from `raw/`, which the package itself declares untrusted.
# Verified by running it on a hostile fixture rather than by reading the code: the signal
# is not a word in the output but the tree being UNCHANGED. Any file appearing after the
# run means a substitution executed.
# What this test does NOT prove, worth writing down: removing quotes does not turn it red —
# bash does not re-parse a variable's value, so an unquoted `$p` yields word-splitting, not
# execution. Only a real vector reddens it: eval, sh -c, bash -c. Hence the static half
# beside the dynamic one — asserting their absence.
missing=""
grep -nE '\beval\b|\bsh -c\b|\bbash -c\b' "$SCRIPT_DIR"/lib/*.sh >/dev/null 2>&1 &&
    missing+="eval / sh -c / bash -c appeared in lib/ — vault data could become a command:"$'\n'"$(grep -nE '\beval\b|\bsh -c\b|\bbash -c\b' "$SCRIPT_DIR"/lib/*.sh | sed 's/^/    /')"$'\n'
ij=$(mktemp -d)
mkdir -p "$ij/00-system" "$ij/proj/wiki"
printf -- '# index\n- [[proj/_PROJECT]]\n' > "$ij/00-system/index.md"
printf -- '---\nupdated: %s\n---\n## Current state\nx\n' "$PF_ANCIENT" > "$ij/proj/_PROJECT.md"
IJ_FM='---\nstatus: draft\ndate: 2020-01-01\n---\n# x\n[[somename]]\n'
( cd "$ij/proj/wiki" || exit 1
  printf -- "$IJ_FM" > '$(touch zzz1).md'
  printf -- "$IJ_FM" > 'semi; touch zzz2.md'
  printf -- "$IJ_FM" > '`touch zzz3`.md'
  printf -- "$IJ_FM" > "quote'\"quote.md"
  printf -- "$IJ_FM" > 'space and *glob*.md'
  printf -- '---\nstatus: draft\ndate: 2020-01-01\nsupersedes: $(touch zzz4)\n---\n`touch zzz5`\n[[$(touch zzz6)]]\n' > 'hostile.md' )
n_fx=$(find "$ij/proj/wiki" -name '*.md' | wc -l | tr -d ' ')
if [ "$n_fx" -lt 6 ]; then
    fail "check 30: the hostile fixture was not created ($n_fx files) — the test would check its own typo"
    rm -rf "$ij"
else
    find "$ij" | sort > "$ij.before"
    bash "$SCRIPT_DIR/lib/brain.sh" lint-collect "$ij"                                  >/dev/null 2>&1
    bash "$SCRIPT_DIR/lib/brain.sh" prose-budget "$ij/proj/_PROJECT.md"                 >/dev/null 2>&1
    bash "$SCRIPT_DIR/lib/brain.sh" local-conventions "$ij" proj "$ij/proj/_PROJECT.md" >/dev/null 2>&1
    # notes-for reads every hostile file (each one names `somename`) and takes the path
    # itself from the caller, so both halves are fed to it.
    bash "$SCRIPT_DIR/lib/brain.sh" notes-for "$ij" somename                            >/dev/null 2>&1
    bash "$SCRIPT_DIR/lib/brain.sh" notes-for "$ij" '$(touch zzz7)'                     >/dev/null 2>&1
    find "$ij" | sort > "$ij.after"
    added=$(diff "$ij.before" "$ij.after" | grep '^>' | sed 's/^> /    /')
    [ -n "$added" ] && missing+="files appeared after the run — a substitution executed:"$'\n'"$added"$'\n'
    grep -qiE 'untrusted|недовер' "$SCRIPT_DIR/SKILL.md" ||
        missing+="SKILL.md does not declare raw/ untrusted"$'\n'
    grep -qiE 'untrusted|недовер' "$SCRIPT_DIR/commands/brain-ingest.md" ||
        missing+="/brain-ingest does not declare raw/ untrusted — and it is the one that reads it"$'\n'
    rm -rf "$ij" "$ij.before" "$ij.after"
    if [ -n "$missing" ]; then
        fail "vault data can execute, or is declared trusted" "$missing"
    else
        pass "hostile names and vault content do not execute, no eval in lib/ ($n_fx fixture files)"
    fi
fi

# ─── 28. --project scopes every check but two declared exceptions ────────────
# Measured 2026-08-04: `lint-collect --project nf-content` returned 16 findings, 12 of them
# about seven OTHER projects. The scope reached the per-project loop only, while the file
# sweeps ran over the whole vault. That is not "stricter" — it is a report that does not
# mean what its header says, and it trains the reader to skim.
# Exactly two exceptions, both by construction rather than oversight:
#   ambiguous-link — a link breaks because a NAME was duplicated anywhere, so a scoped view
#     of it yields only a lower bound;
#   project-unregistered / registry-stale — a registry-versus-filesystem disagreement is a
#     vault-level fact with no owning project.
# The check runs lint-collect on a fixture rather than grepping shape: scope is behaviour.
sc2=$(mktemp -d)
mkdir -p "$sc2/00-system" "$sc2/a/wiki" "$sc2/b/wiki"
printf -- '# index\n- [[a/_PROJECT]]\n- [[b/_PROJECT]]\n' > "$sc2/00-system/index.md"
for pr in a b; do
    printf -- '---\nupdated: %s\n---\n## Current state\nok\n' "$PF_FRESH" > "$sc2/$pr/_PROJECT.md"
    printf -- '---\nstatus: draft\ndate: 2020-01-01\n---\n# n\n[[../_PROJECT|_PROJECT]]\n' > "$sc2/$pr/wiki/note-$pr.md"
done
missing=""
out=$(bash "$SCRIPT_DIR/lib/brain.sh" lint-collect "$sc2" --project a 2>/dev/null)
if [ -z "$out" ]; then
    missing+="the scoped run produced no findings — the fixture or the scope is broken"$'\n'
else
    grep -qF 'stale-draft:a/wiki/note-a' <<<"$out" ||
        missing+="a finding inside the scope was lost"$'\n'
    grep -qE ':b(/|$)' <<<"$out" &&
        missing+="another project's findings reached the scoped report: $(printf '%s\n' "$out" | grep -E ':b(/|$)' | tr '\n' ' ')"$'\n'
fi
bash "$SCRIPT_DIR/lib/brain.sh" lint-collect "$sc2" --project nosuchproj >/dev/null 2>&1 &&
    missing+="a non-existent --project did not fail the run (empty coverage reads as a clean project)"$'\n'
rm -rf "$sc2"
grep -qF 'ambiguous-link' "$SCRIPT_DIR/commands/brain-lint.md" ||
    missing+="brain-lint does not name the exception that stays vault-wide"$'\n'
if [ -n "$missing" ]; then
    fail "--project scopes too little, or fails what it should not" "$missing"
else
    pass "--project scopes the file sweeps; two declared exceptions stay vault-wide"
fi

# ─── 27. The decision note has two forms, and every source knows it ──────────
# Measured 2026-08-04 across the vault: 286 notes, median 68 lines, NOT ONE under 20 — no
# lighter form existed, so a one-sentence decision either inflated to fill the sections or
# invented content for them. 29 notes carry `Alternatives rejected` empty or one line long,
# and that inflation is visible in the files.
# The second half of the check is about sources. The decision-note body is described in
# FOUR places: brain-save, brain-ingest, SKILL.md and the chat-skill. A rule added to one
# leaves three demanding the old form — exactly how the sync step missed the chat-skill and
# ended up in the backlog. So the list of sources is not written out here by hand but
# DERIVED: a file describing the heavy form must also describe the light one. A fifth
# source is then caught by itself, with no edit to this check.
missing=""
scanned=0
for f in "$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR"/commands/*.md \
         "$SCRIPT_DIR"/chat-skills/*/SKILL.md; do
    [ -f "$f" ] || continue
    grep -qF 'Alternatives rejected' "$f" || continue
    scanned=$((scanned + 1))
    grep -qF 'alternatives worth recording' "$f" ||
        missing+="$(basename "$(dirname "$f")")/$(basename "$f"): describes the heavy form but not the choice between forms"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "check 27 found no description of a decision note — empty input, not a clean repo"
else
    # Where there is a REAL template, the short form must be genuinely short: without the
    # heavy sections but with the same frontmatter and the mandatory backlink — otherwise
    # it is not a second form but a second schema, and property queries drift apart.
    for f in "$SCRIPT_DIR/commands/brain-save.md" "$SCRIPT_DIR/commands/brain-ingest.md"; do
        [ -f "$f" ] || { missing+="$(basename "$f") is missing"$'\n'; continue; }
        short=$(awk '/\*\*Short form:\*\*/ { s = 1; next }
                     s && /\*\*Full form\*\*/ { exit }
                     s { print }' "$f")
        if [ -z "$short" ]; then
            missing+="$(basename "$f"): no short form"$'\n'; continue
        fi
        grep -qF '[[../_PROJECT|_PROJECT]]' <<<"$short" ||
            missing+="$(basename "$f"): the short form lacks the mandatory backlink"$'\n'
        grep -qF 'status: accepted' <<<"$short" ||
            missing+="$(basename "$f"): the short form carries different frontmatter"$'\n'
        grep -qF '## Alternatives rejected' <<<"$short" &&
            missing+="$(basename "$f"): the short form carries a heavy section — that is not a second form"$'\n'
    done
    if [ -n "$missing" ]; then
        fail "the decision-note forms have drifted between sources" "$missing"
    else
        pass "the decision note has two forms, all $scanned sources agree"
    fi
fi

# ─── 26. The mover looks where the counter looks ─────────────────────────────
# `archive` only ever moved Done, while the threshold that fires is `In progress`.
# The same distortion was fixed twice already: in the Done counter (it grepped the whole
# file) and in the `_PROJECT.md` budget (it summed prose with link lists). One rule —
# measure and move the part that hurts.
# The first version of sweep-closed was going to move sections closed in their ENTIRETY.
# Measured across seven projects 2026-08-04: there are none, anywhere. The weight sits in
# sections mixing both states (goprofi has one of 1073 lines: 42 closed items and 40 open).
# Hence the unit of the move is an item, not a section; the check below pins that down.
sc_fx=$(mktemp -d)
{
  echo "# t"; echo; echo "## In progress"; echo
  echo "- [ ] open"
  echo "  - [x] closed sub-item that explains its parent"
  echo "- [x] closed top-level"
  echo "      body"
  echo; echo "## Done"; echo; echo "- [x] 2026-07-01 old"
} > "$sc_fx/tb.md"
cp "$sc_fx/tb.md" "$sc_fx/orig.md"
missing=""
BL="$SCRIPT_DIR/lib/brain.sh"
# a dry run must not write
bash "$BL" sweep-closed "$sc_fx/tb.md" >/dev/null 2>&1
cmp -s "$sc_fx/tb.md" "$sc_fx/orig.md" || missing+="the dry run changed the file"$'\n'
bash "$BL" sweep-closed "$sc_fx/tb.md" --apply >/dev/null 2>&1 ||
    missing+="sweep-closed refused a valid fixture"$'\n'
prog=$(awk '/^## /{ p = ($0 ~ /In progress/) } p' "$sc_fx/tb.md")
grep -qF 'closed sub-item' <<<"$prog" ||
    missing+="the closed SUB-item left its open parent"$'\n'
grep -qF '[x] closed top-level' <<<"$prog" &&
    missing+="the closed top-level item stayed in In progress"$'\n'
sort "$sc_fx/orig.md" > "$sc_fx/a"; sort "$sc_fx/tb.md" > "$sc_fx/b"
cmp -s "$sc_fx/a" "$sc_fx/b" || missing+="the result is not a permutation of the input"$'\n'
# Headings are not moved, items are. So a heading whose TEXT is a closure claim can end up
# standing over open items: the data is intact (the move is a permutation) but the file
# starts asserting something false, and a taskboard is read by its headings first.
# Measured 2026-08-04 in goprofi-voronka: one `### ✅ ЗАКРЫТО 03.08 …` section of 1073
# lines carried 42 closed items and 40 open ones.
cat > "$sc_fx/lying.md" <<'LY'
# t

## In progress

### ✅ ЗАКРЫТО 2026-08-01 — всё сделано
- [x] closed
- [ ] actually open

## Done

- [x] 2026-07-01 old
LY
# The output is taken into a variable rather than piped into `grep -q`. Under
# `set -o pipefail` (line 13) `grep -q` exits at the first match, the producer takes
# SIGPIPE, and the pipeline status becomes 141 — a SUCCESSFUL match reads as a failure.
# Measured right here 2026-08-04: the check went red against a fully working warning, and
# the negative test on it reported a false "goes red", because it was red before the
# mutation too.
ly_out=$(bash "$BL" sweep-closed "$sc_fx/lying.md" 2>&1)
grep -qF 'this heading claims closure' <<<"$ly_out" ||
    missing+="the move does not warn about a heading that will become false"$'\n'
# And the reverse: an honest heading raises no warning.
sed 's/✅ ЗАКРЫТО 2026-08-01 — всё сделано/Work in progress/' "$sc_fx/lying.md" > "$sc_fx/honest.md"
ho_out=$(bash "$BL" sweep-closed "$sc_fx/honest.md" 2>&1)
grep -qF 'this heading claims closure' <<<"$ho_out" &&
    missing+="the warning fires on an honest heading — a false alarm"$'\n'
# A heading the sweep EMPTIES stays behind announcing a topic with nothing under it — found
# twice by hand on this project's board (08-18, 09-04). Three headings, three answers: one
# emptied (its intro prose stays, which is exactly why the lint cannot tell it from a
# legitimate section), one keeping an open item, one that never had an item.
cat > "$sc_fx/orphan.md" <<'OR'
# t

## In progress

### Emptied by this sweep
Intro prose that stays behind.
- [x] 2026-01-01 a
- [x] 2026-01-01 b

### Keeps an open item
- [ ] c
- [x] 2026-01-01 d

### Prose only, never had an item
Just prose.

## Done
OR
or_out=$(bash "$BL" sweep-closed "$sc_fx/orphan.md" 2>&1)
grep -qFe '### Emptied by this sweep' <<<"$or_out" ||
    missing+="a heading the sweep empties is not named — the orphan is left for someone to find by hand"$'\n'
grep -qEe '### (Keeps an open item|Prose only)' <<<"$or_out" &&
    missing+="a heading that keeps an item, or never had one, is named as emptied — a false alarm"$'\n'
# The guard is verified by RUNNING a broken copy, not by grepping for its presence.
sed 's|{ print > (w "/" (state == "moved" ? "moved" : "keep")) }|{ if ($0 !~ /body/) print > (w "/" (state == "moved" ? "moved" : "keep")) }|' "$BL" > "$sc_fx/broken.sh"
if cmp -s "$sc_fx/broken.sh" "$BL" || [ ! -s "$sc_fx/broken.sh" ] || ! bash -n "$sc_fx/broken.sh" 2>/dev/null; then
    missing+="META: the breakage did not apply — the test would be checking its own typo"$'\n'
else
    cp "$sc_fx/orig.md" "$sc_fx/tb2.md"
    bash "$sc_fx/broken.sh" sweep-closed "$sc_fx/tb2.md" --apply >/dev/null 2>&1 &&
        missing+="losing a line did not stop the write"$'\n'
    cmp -s "$sc_fx/tb2.md" "$sc_fx/orig.md" ||
        missing+="the guard refused but the file changed anyway"$'\n'
fi
rm -rf "$sc_fx"
grep -qF 'sweep-closed' "$SCRIPT_DIR/commands/brain-lint.md" ||
    missing+="/brain-lint does not name sweep-closed for the taskboard-inprogress finding"$'\n'
if [ -n "$missing" ]; then
    fail "sweep-closed moves the wrong thing, or moves without a guard" "$missing"
else
    pass "sweep-closed moves items (not sections), spares sub-items, and a refusal leaves the file intact"
fi

# ─── 24. A variable in a prompt block must be introduced somewhere ───────────
# Found 2026-08-04 by a sweep over every prompt: /brain-save Step 0c grepped
# "$PROJECT_CLAUDE_MD" — a name occurring exactly once in the whole package, in that very
# line. No assignment, no mention in prose from which a session could tell what to
# substitute. grep received an empty filename, the error went to `2>/dev/null`, the output
# was empty — and the half of the step that is the only one working for a NEW project had
# never run since it was written.
# Check 16 did not see this: it requires the step to EXIST and to sit above the templates.
# A step's presence and its executability are different facts, and a green on the first
# reads as a green on the second. Exactly the shape of `mapfile` and `except ImportError`.
# The criterion for "introduced" is deliberately broad: either an assignment in a block or
# a mention in the same file's prose. Prompt blocks are executed by a session, not only by
# a shell, and a `$PROJECT` introduced by the phrase "that is `$PROJECT`" is a legitimate
# way. Introduced nowhere is not a way — it is a typo.
missing=""
scanned=0
for f in "${TARGETS[@]}"; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    blocks=$(code_blocks "$f")
    prose=$(awk '/^[[:space:]]*```/ { inb = !inb; next } !inb' "$f")
    used=$(printf '%s\n' "$blocks" | grep -oE '\$\{?[A-Z_][A-Z0-9_]*\}?' | tr -d '${}' | sort -u)
    assigned=$(printf '%s\n' "$blocks" | grep -oE '^[[:space:]]*[A-Z_][A-Z0-9_]*=' | tr -d ' =' | sort -u)
    h=""
    for v in $used; do
        case "$v" in HOME|PATH|PWD|USER|TMPDIR|SHELL|IFS) continue ;; esac
        grep -qx "$v" <<<"$assigned" && continue
        grep -qF "\$$v" <<<"$prose" && continue
        h+="  \$$v — no assignment in a block and no mention in the file's prose"$'\n'
    done
    [ -n "$h" ] && missing+="$(basename "$f"):"$'\n'"$h"
done
if [ "$scanned" -eq 0 ]; then
    fail "check 24 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a prompt block refers to a variable with nowhere to come from" "$missing"
else
    pass "every variable in a prompt block is introduced by assignment or prose ($scanned files)"
fi

# ─── 39. The Obsidian CLI never writes; renaming is ours and keeps quotations ─
# The CLI was allowed exactly one mutating call, `obsidian move`, behind a guard, with an
# after-the-fact check of which file changed. Measured 2026-08-04, all three protections
# missed it: it wrote `"alwaysUpdateLinks": true` into the vault's .obsidian/app.json,
# repointed nothing at call time — `git status` right after showed only the note itself —
# and minutes later, while the session edited those files, the GUI rewrote their backlinks
# from its cached copy at pre-edit offsets. 8 corrupted spots in 6 files, exit 0. A check
# placed after a call cannot see damage that arrives later, so the rule is now the one a
# grep can hold whole: nothing writes through the CLI.
# The replacement is `brain.sh rename`, and it is verified by RUNNING it: the link forms
# a vault actually uses, the boundary that tells `note` from `note-two`, and the line
# between a pointer (updated) and a quotation (left as written) — the last one is why the
# renamed note's only mention in sessions/ survived that day: it was inline code.
missing=""
scanned=0
for f in "${TARGETS[@]}"; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # Executable blocks only — a ```markdown block is a template, see exec_blocks.
    h=$(exec_blocks "$f" | grep -E 'obsidian +(move|property:set|create|delete|rm)')
    [ -n "$h" ] && missing+="$(basename "$f") — a mutating obsidian call inside a code block:"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
done
# lib/ may name the CLI only in the read-only guard and in comments explaining the ban.
# Two forms are legitimate and everything else is a finding: asking whether the binary
# exists, and the one read-only query the guard makes. `command -v obsidian` is not an
# invocation, and a whitelist of exact forms says that better than a blacklist of verbs —
# a blacklist would have to predict every subcommand the CLI grows next.
# An INVOCATION is `obsidian <subcommand>`; the function name `obsidian_available` and the
# SingletonLock path are not, which is why the word boundary excludes `_` and `/`.
h=$(grep -nE '(^|[^-_/[:alnum:]])obsidian[[:space:]]+[a-z]' "$SCRIPT_DIR/lib/brain.sh" |
    grep -vE '^[0-9]+:[[:space:]]*#' |
    grep -v 'command -v obsidian' | grep -v 'obsidian vault info=name')
[ -n "$h" ] && missing+="lib/brain.sh — a CLI call that is not the read-only guard:"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
# Both code-vs-prose state machines carry the same three rules; if one loses a rule the
# two disagree about what a quotation is, and only one of them is covered by a fixture.
# The program moved from rename_note into _rn_awk on 2026-12-14, when rename-project began
# sharing it; the check follows the code to its new address and asserts the same three rules.
for fn in '_lc_strip' '_rn_awk'; do
    # Stop at the closing brace AT THE DEFINITION'S OWN INDENT. Stopping at the first
    # `}` on a line of its own ends the capture inside the embedded awk program, which
    # is where the three rules live — the first draft did exactly that and reported all
    # three as missing from a function that has them.
    body=$(awk -v f="$fn" '
        !on && $0 ~ "^[[:space:]]*" f "\\(\\) \\{" {
            on = 1; match($0, /^[[:space:]]*/); ind = substr($0, 1, RLENGTH); print; next }
        on { print; if ($0 == ind "}") exit }' "$SCRIPT_DIR/lib/brain.sh")
    [ -n "$body" ] || { missing+="$fn not found — the state-machine comparison had nothing to read"$'\n'; continue; }
    grep -q 'fence = !fence' <<<"$body"   || missing+="$fn lost the fenced-block rule"$'\n'
    grep -q 'incode = 0' <<<"$body"       || missing+="$fn lost the blank-line reset"$'\n'
    # The toggle, not its spelling: _rn_awk stopped splitting the line on backticks on
    # 2026-12-14 (a split cut links whose alias carries inline code), and both machines
    # still flip the same flag on every backtick outside a link.
    grep -q 'incode = !incode' <<<"$body" || missing+="$fn lost the inline-code toggle"$'\n'
done
# Behavioural: one fixture, every form, run for real.
rf=$(mktemp -d); mkdir -p "$rf/proj/wiki" "$rf/proj/sessions"
printf '# note\n' > "$rf/proj/wiki/note.md"
printf '# note-two\n' > "$rf/proj/wiki/note-two.md"
{ printf -- '[[note]] [[proj/wiki/note]] [[note|alias]] [[note#head]] [[note^blk]] ![[note]] [[proj/wiki/note.md]]\n'
  printf -- '[[note-two]] [[proj/wiki/note-two|two]]\n'
  printf -- 'inline `[[note]]` and `wiki/note.md`\n'
  printf -- 'coded [[note|alias with `code` inside]] tail\n'; } > "$rf/proj/_PROJECT.md"
{ printf -- 'pointer [[../wiki/note]]\n\n'; printf -- '```\nquoted [[note]]\n```\n'; } > "$rf/proj/sessions/s.md"
# A name with a space, and one with shell metacharacters. Vault filenames are input:
# `for f in $(find …)` splits on the space and drops the file entirely, while the run
# still reports success for the ones it reached — measured 2026-08-04 on the first
# fixture that had such a name, and this vault carries two of them.
printf -- 'spaced [[note]]\n' > "$rf/proj/wiki/a name with spaces.md"
printf -- 'meta [[note]]\n'   > "$rf/proj/wiki/star*glob;semi.md"
# A symlink named *.md pointing outside the vault. Without -type f the sweep enumerates
# it and `cat >` follows it, rewriting the TARGET — silently, outside the vault.
mkdir -p "$rf/outside"
printf -- 'outside [[note]]\n' > "$rf/outside/target.conf"
ln -s "$rf/outside/target.conf" "$rf/proj/wiki/leak.md"
# A symlink whose BASENAME is what a later rename wants, at a path that is otherwise
# free. Obsidian resolves a bare link to it like any file, so it is a real collision —
# narrowing the uniqueness sweep to -type f would stop seeing it.
ln -s "$rf/outside/target.conf" "$rf/proj/sessions/taken-name.md"
bash "$LIBSH" rename "$rf" proj/wiki/note.md proj/wiki/renamed.md --apply >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] || missing+="rename failed on a valid fixture (exit $rc)"$'\n'
[ -f "$rf/proj/wiki/renamed.md" ] || missing+="rename did not move the file"$'\n'
[ -f "$rf/proj/wiki/note.md" ] && missing+="rename left the old file behind"$'\n'
pm=$(cat "$rf/proj/_PROJECT.md")
for form in '[[renamed]]' '[[proj/wiki/renamed]]' '[[renamed|alias]]' '[[renamed#head]]' \
            '[[renamed^blk]]' '![[renamed]]' '[[proj/wiki/renamed.md]]'; do
    grep -qF "$form" <<<"$pm" || missing+="rename did not produce $form"$'\n'
done
grep -qF '[[note-two]]' <<<"$pm"  || missing+="rename damaged the longer name note-two"$'\n'
grep -qF '`[[note]]`' <<<"$pm"    || missing+="rename rewrote a quotation in inline code"$'\n'
grep -qF 'coded [[renamed|alias with `code` inside]] tail' <<<"$pm" ||
    missing+="rename skipped a link whose alias carries inline code (the line was split on backticks first)"$'\n'
grep -qF 'pointer [[../wiki/renamed]]' "$rf/proj/sessions/s.md" || missing+="rename skipped a pointer in sessions/"$'\n'
grep -qF 'quoted [[note]]' "$rf/proj/sessions/s.md" || missing+="rename rewrote a quotation inside a fenced block"$'\n'
grep -qF 'spaced [[renamed]]' "$rf/proj/wiki/a name with spaces.md" ||
    missing+="rename skipped a file whose name contains a space (word splitting), and still reported success"$'\n'
grep -qF 'meta [[renamed]]' "$rf/proj/wiki/star*glob;semi.md" ||
    missing+="rename skipped a file whose name carries shell metacharacters"$'\n'
grep -qF 'outside [[note]]' "$rf/outside/target.conf" ||
    missing+="rename followed a symlink and rewrote a file outside the vault"$'\n'
# A backslash in a basename is refused, not handled: awk -v reinterprets it, and both
# directions silently report success while breaking or repointing nothing.
bash "$LIBSH" rename "$rf" proj/wiki/renamed.md 'proj/wiki/tab\tnew.md' --apply >/dev/null 2>&1 &&
    missing+="rename accepted a backslash in the new basename (awk -v would reinterpret it)"$'\n'
bash "$LIBSH" rename "$rf" proj/wiki/renamed.md proj/wiki/taken-name.md --apply >/dev/null 2>&1 &&
    missing+="rename accepted a basename already taken by a symlink elsewhere in the vault"$'\n'
# Refusals: a taken basename elsewhere in the vault must stop it before anything moves.
bash "$LIBSH" rename "$rf" proj/wiki/renamed.md proj/sessions/note-two.md --apply >/dev/null 2>&1 &&
    missing+="rename accepted a basename already taken elsewhere in the vault"$'\n'
[ -f "$rf/proj/wiki/renamed.md" ] || missing+="a refused rename moved the file anyway"$'\n'
bash "$LIBSH" rename "$rf" proj/wiki/absent.md proj/wiki/x.md --apply >/dev/null 2>&1 &&
    missing+="rename accepted a source that does not exist"$'\n'
bash "$LIBSH" rename "$rf" ../outside.md proj/wiki/x.md >/dev/null 2>&1 &&
    missing+="rename accepted a path escaping the vault"$'\n'
rm -rf "$rf"
# The note named as plain text in the frontmatter, a namesake in another project, and a move
# to another folder. Found 2026-12-25 on a live vault: the text stayed on the old name (480
# such mentions), a link to the NAMESAKE was rewritten into nothing (17 such names), and a
# full path kept the old folder in front of the new name. `a` holds the note, `b` its own
# note of the same name, `c` neither — which is where a bare name cannot be told apart.
rq=$(mktemp -d); mkdir -p "$rq/a/wiki" "$rq/a/raw" "$rq/b/wiki" "$rq/c/wiki"
printf 'x\n' > "$rq/a/wiki/old-note.md"; printf 'y\n' > "$rq/b/wiki/old-note.md"
{ printf -- '---\ntags: [old-note, x]\nsuperseded-by: old-note.md\nsupersedes: old-note\ncorrected-by:\n  - "old-note.md"\n  - old-note-two.md\n'
  printf -- 'sources: ["a/wiki/old-note.md", "see old-note there", "~/code/old-note.md", "b/wiki/old-note.md"]\n---\nbody old-note.md [[old-note]]\n'
} > "$rq/a/wiki/ref.md"
printf -- '---\nsupersedes: old-note.md\n---\n[[old-note]] [[a/wiki/old-note|l]] [[b/wiki/old-note]]\n' > "$rq/b/wiki/n.md"
cp "$rq/b/wiki/n.md" "$rq/c/wiki/n.md"
printf -- '---\nsources: ["a/wiki/old-note.md"]\n---\n[[a/wiki/old-note]]\n' > "$rq/a/raw/r.md"
rq_out=$(bash "$LIBSH" rename "$rq" a/wiki/old-note.md c/wiki/new-name.md --apply 2>&1) ||
    missing+="rename failed on a note that has a namesake and changes folder: $(tail -1 <<<"$rq_out")"$'\n'
rq_want() {   # <file> <whole line>...
    rq_f="$1"; shift
    for form in "$@"; do
        grep -qxFe "$form" "$rq/$rq_f" 2>/dev/null || missing+="rename, $rq_f: want the line: $form"$'\n'
    done
}
rq_want a/wiki/ref.md 'tags: [old-note, x]' 'superseded-by: new-name.md' 'supersedes: new-name' '  - "new-name.md"' \
    '  - old-note-two.md' 'sources: ["c/wiki/new-name.md", "see old-note there", "~/code/old-note.md", "b/wiki/old-note.md"]' \
    'body old-note.md [[new-name]]'
for rq_p in b c; do
    rq_want "$rq_p/wiki/n.md" 'supersedes: old-note.md' '[[old-note]] [[c/wiki/new-name|l]] [[b/wiki/old-note]]'
done
rq_want a/raw/r.md 'sources: ["a/wiki/old-note.md"]' '[[c/wiki/new-name]]'
grep -qF '3 mention(s) of old-note could not be told apart' <<<"$rq_out" ||
    missing+="rename left ambiguous mentions and did not name them (want 3: two in c, one in prose)"$'\n'
rm -rf "$rq"
# The link count has its own channel, and the writes wait for the whole sweep. Measured
# 2026-09-15: the count was read from awk's STDERR, where awk also writes its diagnostics,
# so gawk's warning on a note with invalid UTF-8 reached the arithmetic, the sweep died
# half way with exit 1, and the files swept before it pointed at a name never moved.
rb=$(mktemp -d); mkdir -p "$rb/proj/wiki"
printf '# note\n' > "$rb/proj/wiki/note.md"
printf 'clean [[note]]\n' > "$rb/proj/wiki/clean.md"
printf 'bytes \377\376 [[note]]\n' > "$rb/proj/wiki/latin.md"
bash "$LIBSH" rename "$rb" proj/wiki/note.md proj/wiki/renamed.md --apply >/dev/null 2>&1 ||
    missing+="rename failed on a note carrying invalid UTF-8 — awk's diagnostics reached the link count"$'\n'
LC_ALL=C grep -qF '[[renamed]]' "$rb/proj/wiki/latin.md" ||
    missing+="rename left a note carrying invalid UTF-8 pointing at the old name"$'\n'
# The same fixture under the stock tools, because that is where it broke. The macOS grep
# under a UTF-8 locale skips every LINE carrying invalid UTF-8 while matching the rest of
# the file, so a note whose only link sat on such a line was never repointed — exit 0,
# "1 link(s) repointed". Found 2026-09-24 only by running the whole gate under
# PATH=/usr/bin:/bin; the ordinary run here resolves `grep` to another build and stayed
# green. The premise is run, not trusted: where the stock grep does not skip such a line,
# this half has no force and says so.
rb_skip=$(printf 'a \377\376 x\n' | env -i PATH=/usr/bin:/bin LANG=en_US.UTF-8 /bin/sh -c 'grep -c x' 2>/dev/null)
if [ "$rb_skip" = 0 ]; then
    printf '# note\n' > "$rb/proj/wiki/stock.md"
    printf 'bytes \377\376 [[stock]]\n' > "$rb/proj/wiki/stock-latin.md"
    env -i HOME="$HOME" PATH=/usr/bin:/bin LANG=en_US.UTF-8 /bin/bash "$LIBSH" rename "$rb" \
        proj/wiki/stock.md proj/wiki/stock-renamed.md --apply >/dev/null 2>&1
    LC_ALL=C grep -qF '[[stock-renamed]]' "$rb/proj/wiki/stock-latin.md" ||
        missing+="under the stock tools rename skipped a note whose link sits on a line of invalid UTF-8"$'\n'
else
    gap "check 39 under the stock tools — this machine's /usr/bin grep does not skip lines of invalid UTF-8"
fi
rm -rf "$rb"
# All or nothing: an awk that fails part way leaves every file as it was and the note
# unmoved. The old code wrote each file as it reached it, read an empty count for the
# failing one, skipped it, moved the note and said exit 0.
# A fixture of its own, never the one above: on gawk the old code already dies there,
# the note never moves, and this test would then refuse for a missing source and pass
# for the wrong reason — which is exactly what its first draft did. And the awk fails on
# its SECOND call, not its first: failing at once leaves nothing to have been written,
# so "a file was rewritten anyway" held on the old code too — its second draft. Both
# linking files carry the link and the note does not carry its own name, so whichever
# file `find` returns first, the old code has written it before the failure.
# Since 2026-12-14 the sweep re-runs the program over each staged rewrite, so the second
# call is that check on the first file: the refusal now comes one call earlier, and what is
# asserted — nothing written, the note unmoved — is unchanged.
rs=$(mktemp -d); mkdir -p "$rs/proj/wiki" "$rs/shim"
printf '# title\n' > "$rs/proj/wiki/note.md"
printf 'one [[note]]\n' > "$rs/proj/wiki/one.md"
printf 'two [[note]]\n' > "$rs/proj/wiki/two.md"
real_awk=$(command -v awk)
printf '#!/bin/sh\ncase "$*" in *OLD=*)\n  n=$(cat "%s" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "%s"\n  [ "$n" -ge 2 ] && exit 2 ;;\nesac\nexec "%s" "$@"\n' \
    "$rs/calls" "$rs/calls" "$real_awk" > "$rs/shim/awk"
chmod +x "$rs/shim/awk"
PATH="$rs/shim:$PATH" bash "$LIBSH" rename "$rs" proj/wiki/note.md proj/wiki/third.md --apply >/dev/null 2>&1 &&
    missing+="rename reported success while awk was failing"$'\n'
[ "$(cat "$rs/calls" 2>/dev/null)" = "2" ] ||
    missing+="the failing-awk fixture did not reach a second file — the all-or-nothing half did not run"$'\n'
grep -qF 'one [[note]]' "$rs/proj/wiki/one.md" && grep -qF 'two [[note]]' "$rs/proj/wiki/two.md" ||
    missing+="a refused rename rewrote a file anyway"$'\n'
[ -f "$rs/proj/wiki/note.md" ] || missing+="a refused rename moved the note anyway"$'\n'
rm -rf "$rs"
# `rename-project` — the project folder, not one note. Found 2026-12-14 from live use: a
# vault project kept the product's old name with ~2 000 links to it from 327 files outside
# its folder, and the only tool moved one note. Run for real over a git vault carrying
# every form that must move and every near-miss that must not: a note NAMED after the
# project, a name containing it, another project's folder of the same name, quotations,
# `project:` outside the frontmatter, raw/, and the lint baseline.
rp=$(mktemp -d)
rp_tree() { (cd "$rp" && find . -path ./.git -prune -o -type f -exec cksum {} + | LC_ALL=C sort) 2>/dev/null; }
mkdir -p "$rp/proj/wiki" "$rp/proj/raw" "$rp/other" "$rp/00-system" "$rp/_arch/proj"
printf -- '---\nproject: proj\n---\n# p\nproject: proj\n' > "$rp/proj/_PROJECT.md"
printf -- '---\nproject: "proj"\n---\nbody\n' > "$rp/proj/wiki/decision-proj-wins.md"
printf -- '# Taskboard — proj\n' > "$rp/proj/taskboard.md"
printf -- '[[proj/wiki/a]]\n' > "$rp/proj/raw/src.md"
printf -- '# x\n' > "$rp/_arch/proj/_PROJECT.md"
{ printf -- '[[proj/wiki/a]] [[proj/_PROJECT|proj]] [[proj/wiki/a#h|al]] [[proj/wiki/a^b]] ![[proj/img.png]] [[proj/out/r.html|r]] [[../proj/wiki/a]]\n'
  printf -- 'near [[proj-notes]] [[_arch/proj/x]] [[decision-proj-wins]]\n'
  printf -- 'coded [[proj/wiki/a|see `x` here]] tail\n'
  printf -- 'inline `[[proj/wiki/a]]`\n\n'
  printf -- '```\nfenced [[proj/wiki/a]]\n```\n'; } > "$rp/other/note.md"
printf -- 'spaced [[proj/wiki/a]]\n' > "$rp/other/a name with spaces.md"
# Paths written as text in the frontmatter. The first real rename left 93 of them dead in
# 62 notes behind an honest "links 0" (found 2026-12-25), and the same notes carried the
# near-miss: `old/old`, a GitHub repository, which is no path of the vault.
{ printf -- '---\nproject: other\n'
  printf -- 'sources: ["proj/wiki/a.md", "see proj/raw/src.md, `proj/taskboard.md`", "CI proj/proj run 1", "_arch/proj/x.md"]\n'
  printf -- 'superseded-by: proj/wiki/decision-proj-wins.md\nanswer-goes-to:\n  - ../proj/_PROJECT\n---\nbody proj/wiki/a.md\n'
} > "$rp/other/fm.md"
printf -- 'wiki-no-sibling:proj\t2 notes\nwiki-no-sibling:other\t1 notes\nscope-note:lifecycle-docs\tx proj/wiki/b.md=open _arch/proj/q.md=open\nmap-stale:other\tx\n' |
    LC_ALL=C sort > "$rp/00-system/lint-baseline.txt"
(cd "$rp" && git init -q && git -c user.email=t@t -c user.name=t add -A &&
    git -c user.email=t@t -c user.name=t commit -qm init) || missing+="rename-project fixture: git init failed"$'\n'
rp_before=$(rp_tree)
bash "$LIBSH" rename-project "$rp" proj newp >/dev/null 2>&1 ||
    missing+="rename-project dry run failed on a valid fixture"$'\n'
[ "$(rp_tree)" = "$rp_before" ] || missing+="rename-project wrote during a dry run"$'\n'
printf 'x\n' > "$rp/other/stray.md"
bash "$LIBSH" rename-project "$rp" proj newp --apply >/dev/null 2>&1 &&
    missing+="rename-project applied over a dirty tree"$'\n'
[ -d "$rp/proj" ] || missing+="a rename-project refused for a dirty tree moved the folder anyway"$'\n'
rm -f "$rp/other/stray.md"
bash "$LIBSH" rename-project "$rp" proj other --apply >/dev/null 2>&1 &&
    missing+="rename-project accepted a target that exists"$'\n'
bash "$LIBSH" rename-project "$rp" other x --apply >/dev/null 2>&1 &&
    missing+="rename-project accepted a source without _PROJECT.md"$'\n'
bash "$LIBSH" rename-project "$rp" proj ../out --apply >/dev/null 2>&1 &&
    missing+="rename-project accepted a path escaping the vault"$'\n'
rp_out=$(bash "$LIBSH" rename-project "$rp" proj newp --apply 2>&1); rp_rc=$?
[ "$rp_rc" -eq 0 ] || missing+="rename-project failed on a valid fixture (exit $rp_rc): $(printf '%s' "$rp_out" | tail -1)"$'\n'
[ -f "$rp/newp/_PROJECT.md" ] && [ ! -e "$rp/proj" ] || missing+="rename-project did not move the folder"$'\n'
rp_n=$(cat "$rp/other/note.md" 2>/dev/null)
for form in '[[newp/wiki/a]]' '[[newp/_PROJECT|newp]]' '[[newp/wiki/a#h|al]]' '[[newp/wiki/a^b]]' \
            '![[newp/img.png]]' '[[newp/out/r.html|r]]' '[[../newp/wiki/a]]'; do
    grep -qF -e "$form" <<<"$rp_n" || missing+="rename-project did not produce $form"$'\n'
done
grep -qF 'near [[proj-notes]] [[_arch/proj/x]] [[decision-proj-wins]]' <<<"$rp_n" ||
    missing+="rename-project rewrote a name that only contains the project, or another project's folder"$'\n'
grep -qF 'inline `[[proj/wiki/a]]`' <<<"$rp_n" || missing+="rename-project rewrote a quotation in inline code"$'\n'
grep -qF 'coded [[newp/wiki/a|see `x` here]] tail' <<<"$rp_n" ||
    missing+="rename-project skipped a link whose alias carries inline code"$'\n'
grep -qF 'fenced [[proj/wiki/a]]' <<<"$rp_n"   || missing+="rename-project rewrote a quotation inside a fence"$'\n'
grep -qF 'spaced [[newp/wiki/a]]' "$rp/other/a name with spaces.md" 2>/dev/null ||
    missing+="rename-project skipped a file whose name carries a space"$'\n'
rp_f=$(cat "$rp/other/fm.md" 2>/dev/null)
for form in 'sources: ["newp/wiki/a.md", "see newp/raw/src.md, `newp/taskboard.md`", "CI proj/proj run 1", "_arch/proj/x.md"]' \
            'superseded-by: newp/wiki/decision-proj-wins.md' '  - ../newp/_PROJECT' 'body proj/wiki/a.md'; do
    grep -qxFe "$form" <<<"$rp_f" || missing+="rename-project mishandled a path written as text in the frontmatter, want: $form"$'\n'
done
grep -qF '1 mention(s) of proj/ in frontmatter name nothing in the project folder' <<<"$rp_out" ||
    missing+="rename-project left a frontmatter mention and did not name it"$'\n'
[ "$(sed -n 2p "$rp/newp/_PROJECT.md")" = 'project: newp' ] || missing+="rename-project left project: in the frontmatter"$'\n'
[ "$(sed -n 5p "$rp/newp/_PROJECT.md")" = 'project: proj' ] ||
    missing+="rename-project rewrote a project: line outside the frontmatter"$'\n'
[ "$(sed -n 2p "$rp/newp/wiki/decision-proj-wins.md")" = 'project: "newp"' ] ||
    missing+="rename-project lost the quoting of a project: value, or skipped it"$'\n'
grep -qF '[[proj/wiki/a]]' "$rp/newp/raw/src.md" || missing+="rename-project opened a file in raw/"$'\n'
rp_b=$(cat "$rp/00-system/lint-baseline.txt" 2>/dev/null)
grep -qF "$(printf 'wiki-no-sibling:newp\t2 notes')" <<<"$rp_b" || missing+="rename-project left a baseline key on the old name"$'\n'
grep -qF 'x newp/wiki/b.md=open _arch/proj/q.md=open' <<<"$rp_b" ||
    missing+="rename-project mishandled a baseline detail path (renamed another folder of the same name, or missed its own)"$'\n'
[ "$rp_b" = "$(LC_ALL=C sort <<<"$rp_b")" ] || missing+="rename-project left the baseline out of the order --seal writes"$'\n'
grep -qF '2 quoted mention(s) left as written' <<<"$rp_out" ||
    missing+="rename-project miscounted the quotations it left (want 2: one inline, one fenced)"$'\n'
grep -qF 'after: links to proj/ 0 · project: proj 0 · frontmatter paths 0 · baseline 0 · old folder 0' <<<"$rp_out" ||
    missing+="rename-project did not verify and print what is left after the write"$'\n'
# The after-write sweep must be able to say NO, or its zero is decoration: a file that can
# be read but not written keeps its link, and the run has to end in exit 3.
(cd "$rp" && git -c user.email=t@t -c user.name=t add -A && git -c user.email=t@t -c user.name=t commit -qm moved)
printf -- '[[newp/wiki/a]]\n' > "$rp/other/locked.md"
(cd "$rp" && git -c user.email=t@t -c user.name=t add -A && git -c user.email=t@t -c user.name=t commit -qm locked)
chmod 444 "$rp/other/locked.md"
if [ -w "$rp/other/locked.md" ]; then
    gap "the after-write half of rename-project — this user can write a read-only file (root?)"
else
    bash "$LIBSH" rename-project "$rp" newp third --apply >/dev/null 2>&1; rp_rc=$?
    [ "$rp_rc" -eq 3 ] || missing+="rename-project reported exit $rp_rc with a link it could not rewrite left behind (want 3)"$'\n'
fi
chmod -R u+w "$rp" 2>/dev/null; rm -rf "$rp"
if [ "$scanned" -eq 0 ]; then
    fail "check 39 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "the CLI writes to the vault, or rename / rename-project mishandles a link form" "$missing"
else
    pass "the Obsidian CLI is read-only; rename and rename-project repoint links without touching quotations ($scanned files)"
fi

# ─── 38. A date fallback names the time of day, or it borrows the clock ──────
# Check 20 treats any line carrying `||` as a portable fallback. That is presence, not
# correctness, and the gap between the two was a live defect for as long as the fallback
# existed: `date -j -f %Y-%m-%d "$1" +%s` parses on BSD and fills every field the format
# does not name — hours, minutes, seconds — from the CURRENT clock. So one date yields a
# different epoch on every call while the run's TODAY is frozen at the top, and an age in
# days shrinks by one the moment the run crosses a second boundary.
# Measured 2026-08-04 on Darwin with a BSD-only PATH: `2026-07-20` was 15 days old in a
# --project run and 14 days old in the full sweep, so both projects sitting exactly on the
# 14-day threshold vanished from lint-collect — 27 findings against 29, exit 0, stderr
# empty. GNU's `-d` means midnight, so the two implementations disagreed by a whole day
# even standing still: a key set that depends on which machine ran it is exactly the fake
# NEW/GONE the baseline exists to prevent.
# Static half runs everywhere. Behavioural half executes the shipped chain itself (read
# out of lib/brain.sh, never a second copy that could drift from it) and requires the
# epoch to be midnight; where the machine has no BSD date the BSD branch cannot be
# exercised at all, and the check says which of the two modes it ran in rather than
# printing one green for both.
missing=""
scanned=0
for f in "$SCRIPT_DIR"/lib/*.sh "$SCRIPT_DIR"/commands/*.md "$SCRIPT_DIR/SKILL.md"; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # strip comment lines first: this rule is explained in prose that quotes the broken
    # form, and a comment must never be able to fail — or satisfy — a check about code
    h=$(grep -nE 'date -j' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -v '%H')
    [ -n "$h" ] && missing+="$(basename "$f") — a BSD date parse that does not name the time:"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
done
# `^}` at column zero: _lc_epoch was hoisted out of lint_collect on 2026-09-09 so that
# save-report could age a date with the same parser, and the old range ended at `^    }`,
# the indentation it had while nested. A range that stops matching yields nothing here,
# which the guard below turns into a red rather than a silent skip — but fix the range,
# never the guard.
epoch_fn=$(sed -n '/^_lc_epoch() {/,/^}/p' "$SCRIPT_DIR/lib/brain.sh")
if [ -z "$epoch_fn" ]; then
    missing+="lib/brain.sh — _lc_epoch not found; the behavioural half had nothing to run"$'\n'
else
    eval "$epoch_fn"                       # the shipped text, not a copy of it
    e1=$(_lc_epoch 2026-07-20)
    e2=$(_lc_epoch 2026-07-20)
    hms=$(date -d "@$e1" +%H%M%S 2>/dev/null || date -r "$e1" +%H%M%S 2>/dev/null || echo "??")
    if [ -z "$e1" ]; then
        missing+="_lc_epoch returned nothing — no working date(1) here, which is a failure and not a skip"$'\n'
    elif [ "$e1" != "$e2" ]; then
        missing+="_lc_epoch is not deterministic: $e1 then $e2 for one date"$'\n'
    elif [ "$hms" != "000000" ]; then
        missing+="_lc_epoch resolves a bare date to $hms, not to midnight — it is reading the clock"$'\n'
    fi
    # The branch under test is the SECOND one, and the first shadows it: wherever GNU date
    # answers, the BSD form is never reached, so the assertions above are about a line that
    # did not run. Caught by the differentiating negative test — a fallback rewritten to
    # read the clock stayed green here while the static half was satisfied. So where a BSD
    # date exists, run the shipped chain again with a PATH that offers only that one.
    # The confession belongs in the branch where the test did NOT run. Stated
    # unconditionally it was false on the machine that could answer it: measured
    # 2026-08-18 on Darwin, this check printed "both branches, BSD included" while
    # the summary declared the same branch unverified. A claim about coverage is a
    # claim, and it is verified where it is made — or it is decoration.
    mode="GNU branch only (this machine has no BSD date)"
    if /bin/date -j -f "%Y-%m-%d %H:%M:%S" "2026-07-20 00:00:00" +%s >/dev/null 2>&1; then
        mode="both branches, BSD included"
        pf_ed=$(mktemp -d); pf_bsd="$pf_ed/epoch_bsd.sh"
        { printf '%s\n' "$epoch_fn"; printf '%s\n' '_lc_epoch 2026-07-20'; } > "$pf_bsd"
        b1=$(PATH=/usr/bin:/bin /bin/bash "$pf_bsd" 2>/dev/null)
        if [ -z "$b1" ]; then
            missing+="the BSD branch returned nothing under a BSD-only PATH"$'\n'
        elif [ "$b1" != "$e1" ]; then
            missing+="the two branches disagree for one date: GNU $e1, BSD $b1 — the age in days differs by machine"$'\n'
        fi
        rm -rf "$pf_ed"
    else
        gap "the BSD branch of the date fallback (check 38) — no BSD \`date\` on this machine; run on macOS, where /bin/date is BSD"
    fi
fi
if [ "$scanned" -eq 0 ]; then
    fail "check 38 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a date parse borrows the current clock (silently shifts an age by a day)" "$missing"
else
    pass "a bare date resolves to midnight and does not move — $mode ($scanned files)"
fi

# ─── 40. An existing project CLAUDE.md is audited, not only the template ─────
# Checks 10 and 10b guard the template /brain-init writes, and Step 0a of /brain-save
# states the rules in prose — both act at CREATION. A file that acquired a state section
# afterwards was governed by nothing, and the file is loaded in full at every session
# start. Measured 2026-08-05 across the live projects: 2 of 7 carried `## Current state`,
# 3 carried a `Stack` inventory, and one state section claimed 30 tables against 45 on
# disk — found by a person reading the file, not by a check.
# Verified by RUNNING the subcommand, never by grepping its shape: the classes it must
# separate (a heading LED by a date against a rule that merely cites one) were calibrated
# against real files, and only a fixture can hold that boundary still.
bs="$SCRIPT_DIR/commands/brain-save.md"
lb="$SCRIPT_DIR/lib/brain.sh"
missing=""
if [ ! -f "$bs" ] || [ ! -f "$lb" ]; then
    fail "check 40: no brain-save.md or lib/brain.sh — empty input, not a clean repo"
else
    grep -qF 'claude-md-audit' "$bs" || missing+="brain-save never audits the project CLAUDE.md"$'\n'
    # Unconditional, or it inherits the defect it was written to fix: Step 0a is skippable,
    # and a check that only runs when a session already had a reason to open the file adds
    # nothing over the prose that is there.
    grep -qE 'runs on every save|на каждом сохранении' "$bs" ||
        missing+="the audit is not stated to run on every save — Step 0a is skippable"$'\n'
    cm=$(mktemp -d)
    run_audit() {  # <fixture-body> <expected-rc> <label>
        printf '%s' "$1" > "$cm/CLAUDE.md"
        bash "$lb" claude-md-audit "$cm/CLAUDE.md" >/dev/null 2>&1
        [ "$?" -eq "$2" ] || missing+="$3"$'\n'
    }
    run_audit '# p

## Rules
- pnpm, never npm (adopted 2026-07-20)
' 0 "a clean file does not exit 0"
    run_audit '# p

## Current state
phase two
' 2 "an English state section is not reported"
    # Both spellings, always: a fleet is mixed, and a pattern knowing one language reports
    # zero for a project using the other.
    run_audit '# p

## Статус
фаза два
' 2 "a Russian state section is not reported"
    run_audit '# p

### Stack and tools
- bash
' 2 "an inventory section is not reported"
    run_audit '# p

### 2026-07-25
what happened
' 2 "a heading led by a date is not reported"
    # The calibrated boundary, and the reason the discriminator is three tokens rather
    # than "any date in a heading": this exact heading is live in excalipoint.
    run_audit '# p

### Где что лежит (разделение введено 2026-07-25)
- src/
' 0 "a structural heading citing a date is reported (false positive)"
    # Size is deliberately not a finding: this repo has removed the same distortion twice,
    # from the _PROJECT.md threshold and from the taskboard one. Rules grow legitimately.
    { echo '# p'; echo; echo '## Rules'
      i=0; while [ $i -lt 400 ]; do echo "- rule $i"; i=$((i + 1)); done; } > "$cm/big"
    run_audit "$(cat "$cm/big")" 0 "a long file of rules is reported — size must not be measured"
    # NOT READ is an error, never a pass: "no file" and "no findings" are different facts.
    bash "$lb" claude-md-audit "$cm/absent.md" >/dev/null 2>&1
    [ "$?" -eq 1 ] || missing+="an unreadable file does not give exit 1"$'\n'

    # Scope: a project's instructions are rarely one file. Measured 2026-08-16 in
    # goprofi-voronka — root 765 lines, backend 645, content 579, infra 200 — of which
    # only the root was ever audited, because that is the path /brain-save hands over.
    # A zoned file must be audited too, and the coverage must be PRINTED: "one file was
    # clean" read as "the instructions are clean" for as long as nobody looked.
    zc=$(mktemp -d)
    git -C "$zc" init -q >/dev/null 2>&1
    git -C "$zc" config user.email t@t >/dev/null 2>&1
    git -C "$zc" config user.name t >/dev/null 2>&1
    mkdir -p "$zc/backend"
    printf -- '# root\n\n## Rules\n- pnpm, never npm\n' > "$zc/CLAUDE.md"
    printf -- '# zone\n\n## Current state\nphase two is running\n' > "$zc/backend/CLAUDE.md"
    git -C "$zc" add -A >/dev/null 2>&1
    git -C "$zc" commit -qm z >/dev/null 2>&1
    zout=$(bash "$lb" claude-md-audit "$zc/CLAUDE.md" 2>&1); zrc=$?
    [ "$zrc" -eq 2 ] ||
        missing+="a state section in a zoned CLAUDE.md is not found (the root file is clean, rc=$zrc)"$'\n'
    grep -q 'backend/CLAUDE.md' <<<"$zout" ||
        missing+="the finding does not name which instruction file it came from"$'\n'
    grep -qE '^scope	2 instruction file' <<<"$zout" ||
        missing+="the audit does not print how many instruction files it covered"$'\n'
    # An untracked file is not part of the project's instructions and must not be counted.
    printf -- '# scratch\n\n## Current state\nnot part of the project\n' > "$zc/scratch-CLAUDE.md"
    zout=$(bash "$lb" claude-md-audit "$zc/CLAUDE.md" 2>&1)
    grep -qE '^scope	2 instruction file' <<<"$zout" ||
        missing+="an untracked CLAUDE.md is counted as project instructions"$'\n'
    rm -rf "$zc"
    rm -rf "$cm"
fi
if [ -n "$missing" ]; then
    fail "a project CLAUDE.md can hold state that nothing ever looks at" "$missing"
else
    pass "an existing CLAUDE.md is audited every save (7 outcomes, both languages, size ignored)"
fi

# ─── 41. A fixture date is never a fresh literal — the calendar is not an input ──
# A test whose verdict changes with the date, on code nobody touched, is a broken test in
# both directions: red it wastes the gate's credibility, green it proves nothing.
# Measured 2026-08-16: the lint-collect fixture asserted `nope stale-project:other` against
# `updated: 2026-08-01`, written 08-04 when it was 3 days old. On 08-16 it turned 15 — one
# day past the threshold — and failed the whole release gate with the code unchanged since
# 08-05. The sweep this rule demanded found four more not yet fired, one of them 3 days
# out (the scope fixture's `2026-08-04`, healthy-by-intent projects that were about to be
# reported stale).
# So: what must read FRESH is computed ($PF_FRESH), what must read STALE is written ancient
# ($PF_ANCIENT or an explicit old year) — a date can only get older, never younger, so an
# ancient literal is stable while a recent one is a delayed failure. The bound is 30 days,
# twice the largest age threshold in lib/ (14), so a literal cannot drift into a window.
# Scope: only `date:`/`updated:` values, which is where an age is read from. Prose dates in
# comments are records of when something was measured and must NOT be touched.
missing=""
PF_NOW=$(date +%s)
pf_lits=$(grep -oE '^[^#]*(date|updated): 2[0-9]{3}-[0-9]{2}-[0-9]{2}' "$SCRIPT_DIR/preflight.sh" |
          grep -oE '2[0-9]{3}-[0-9]{2}-[0-9]{2}' | LC_ALL=C sort -u)
if [ -z "$pf_lits" ]; then
    fail "check 41 found no fixture dates at all — empty input, not a clean file"
else
    pf_n=0
    for d in $pf_lits; do
        ds=$(date -d "$d" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$d 00:00:00" +%s)
        [ -n "$ds" ] || { missing+="  cannot parse the fixture date $d"$'\n'; continue; }
        pf_n=$((pf_n + 1))
        age=$(( (PF_NOW - ds) / 86400 ))
        [ "$age" -ge 30 ] ||
            missing+="  $d is only $age days old — a fixture that must read fresh uses \$PF_FRESH"$'\n'
    done
    [ "$pf_n" -gt 0 ] || missing+="  no fixture date could be parsed — the date fallback is broken"$'\n'
    if [ -n "$missing" ]; then
        fail "a fixture carries a fresh literal date — it will go red on a calendar day, untouched" "$missing"
    else
        pass "fixture dates cannot drift into a threshold ($pf_n literals, all ≥30 days; freshness computed)"
    fi
fi

# ─── 42. The save states what it did, and a skipped step is visible in the output ──
# Measured 2026-08-16 in goprofi-voronka, twice in one session: /brain-save ran eight of
# its twelve steps and reported success. The four that vanished were the ones leaving no
# visible trace (brain-version, local-conventions, the decision note, the architecture
# map), and the user caught it by the save feeling quick. That is this package's headline
# failure class occurring inside the package, so the report is checked by RUNNING it —
# a template can be filled from the memory of an intention, a count cannot.
# Four outcomes, and each one has been wrong at least once in development:
#   complete save -> 0 · a step without a trace -> 2 and names it · no project -> 1
#   a vault without git -> still runs, and invents no MISSING out of its own mode
#     (it did: under mtime nothing is "new", so a freshly written log read as absent).
missing=""
sr_lib=$(mktemp -d)
cp "$SCRIPT_DIR/lib/brain.sh" "$sr_lib/"
printf 'v9.9.9\n' > "$sr_lib/VERSION"     # the version is read next to the script
srb="$sr_lib/brain.sh"
srv=$(mktemp -d)
mkdir -p "$srv/proj/wiki" "$srv/proj/sessions" "$srv/00-system"
printf -- '---\nproject: proj\ntype: mixed\nupdated: %s\nbrain-version: "v9.9.9"\n---\n## Current state\nx\n' \
    "$PF_ANCIENT" > "$srv/proj/_PROJECT.md"
printf -- '## In progress\n- [ ] a\n## Done\n' > "$srv/proj/taskboard.md"
printf -- '---\nupdated: %s\n---\n# map\n' "$PF_ANCIENT" > "$srv/proj/architecture-map.md"
printf -- '# index\n- [[proj/_PROJECT]]\n' > "$srv/00-system/index.md"
printf -- '# connections\n' > "$srv/00-system/connections.md"
# Three earlier logs all carrying `zone:` — that makes it this project's convention, the
# one Step 0c exists to carry forward and the one a template cannot know about.
for d in 2020-01-01 2020-01-02 2020-01-03; do
    printf -- '---\ndate: %s\nzone: root\n---\nbody\n' "$d" > "$srv/proj/sessions/${d}_1000_session.md"
done
git -C "$srv" init -q >/dev/null 2>&1
git -C "$srv" add -A >/dev/null 2>&1
git -C "$srv" -c user.email=t@t -c user.name=t commit -qm base >/dev/null 2>&1
if ! git -C "$srv" rev-parse --git-dir >/dev/null 2>&1; then
    fail "check 42 could not build a git fixture — the outcome would be untested, not clean"
else
    # (a) a complete save: every owed step leaves a trace
    printf -- '---\ndate: %s\nzone: root\n---\nbody\n' "$PF_FRESH" > "$srv/proj/sessions/${PF_FRESH}_1200_session.md"
    printf -- '---\ndate: %s\n---\n[[../_PROJECT|_PROJECT]]\n' "$PF_FRESH" > "$srv/proj/wiki/decision-x.md"
    # A complete save stamps `updated` too, or the run below would fail on that alone.
    bash "$srb" stamp-field "$srv/proj/_PROJECT.md" updated "$PF_FRESH" >/dev/null 2>&1
    echo edit >> "$srv/proj/_PROJECT.md";        echo '- [ ] b' >> "$srv/proj/taskboard.md"
    echo row  >> "$srv/proj/architecture-map.md"; echo '- e'    >> "$srv/00-system/index.md"
    echo '- l' >> "$srv/00-system/connections.md"
    sr_out=$(bash "$srb" save-report "$srv" proj 2>&1); sr_rc=$?
    [ "$sr_rc" -eq 0 ] || missing+="a complete save does not exit 0 (got $sr_rc)"$'\n'
    grep -q 'MISSING' <<<"$sr_out" && missing+="a complete save still reports a MISSING step"$'\n'
    grep -q 'decision-x.md' <<<"$sr_out" || missing+="the decision note is not named in the report"$'\n'

    # (b) the measured defect: version not re-stamped, local key dropped, map untouched
    git -C "$srv" checkout -q . 2>/dev/null; git -C "$srv" clean -qfd 2>/dev/null
    printf -- '---\ndate: %s\n---\nbody\n' "$PF_FRESH" > "$srv/proj/sessions/${PF_FRESH}_1200_session.md"
    echo edit >> "$srv/proj/_PROJECT.md"
    # sed to a temp file, never `sed -i`: the flag takes an argument on BSD and none on GNU.
    sr_tmp=$(mktemp)
    sed 's/brain-version: "v9.9.9"/brain-version: "1.3"/' "$srv/proj/_PROJECT.md" > "$sr_tmp"
    mv "$sr_tmp" "$srv/proj/_PROJECT.md"
    sr_out=$(bash "$srb" save-report "$srv" proj 2>&1); sr_rc=$?
    [ "$sr_rc" -eq 2 ] || missing+="a save with an untraced step does not exit 2 (got $sr_rc)"$'\n'
    grep -q 'MISSING  brain-version' <<<"$sr_out" ||
        missing+="an unstamped brain-version is not reported MISSING"$'\n'
    grep -q 'MISSING  local conventions' <<<"$sr_out" ||
        missing+="a log dropping the project's own frontmatter key is not reported MISSING"$'\n'
    # Step 0b stamps TWO fields. Checking only the version left half the step invisible:
    # found 2026-08-16 when the owner asked why a save felt quick — that save had stamped
    # brain-version and not updated, and the report said ok twice.
    grep -q 'MISSING  updated' <<<"$sr_out" ||
        missing+="_PROJECT.md older than this session's own log is not reported"$'\n'
    # Since 2026-08-29 Step 5 is unconditional for a code or mixed project: the stamp is
    # owed after a rewrite AND after reading the map and finding it still correct, because
    # on that file `updated:` means "confirmed accurate as of". So an untouched map is a
    # MISSING step, not a question — an ANSWER would leave the obligation as prose.
    grep -q 'MISSING  architecture map' <<<"$sr_out" ||
        missing+="an untouched map in a mixed project is not reported as a missing step"$'\n'
    grep -qF 'CONFIRMED' <<<"$sr_out" ||
        missing+="the map verdict does not say the stamp means confirmation, so the reader learns the old rule"$'\n'
    grep -qF 'confirmed accurate as of' "$SCRIPT_DIR/commands/brain-save.md" ||
        missing+="Step 5 does not state what updated: means on the map"$'\n'
    grep -qF 'do not stamp it' "$SCRIPT_DIR/commands/brain-save.md" ||
        missing+="Step 5 does not forbid stamping a map that was not read"$'\n'
    # ANSWER must NOT set the exit code on its own: a warning that fires every run stops
    # being read, and an ordinary save legitimately leaves conditional steps untouched.
    git -C "$srv" checkout -q . 2>/dev/null; git -C "$srv" clean -qfd 2>/dev/null
    printf -- '---\ndate: %s\nzone: root\n---\nbody\n' "$PF_FRESH" > "$srv/proj/sessions/${PF_FRESH}_1200_session.md"
    bash "$srb" stamp-field "$srv/proj/_PROJECT.md" updated "$PF_FRESH" >/dev/null 2>&1
    echo edit >> "$srv/proj/_PROJECT.md"; echo row >> "$srv/proj/architecture-map.md"
    echo '- [ ] b' >> "$srv/proj/taskboard.md"
    bash "$srb" save-report "$srv" proj >/dev/null 2>&1
    [ $? -eq 0 ] || missing+="ANSWER alone sets a non-zero exit — the report will be ignored"$'\n'

    # (c) an unknown project is an error, never a clean report
    bash "$srb" save-report "$srv" nope >/dev/null 2>&1
    [ $? -eq 1 ] || missing+="an unknown project does not exit 1"$'\n'
    bash "$srb" save-report "$srv" >/dev/null 2>&1
    [ $? -eq 1 ] || missing+="a missing argument does not exit 1"$'\n'

    # (d) a vault without git still runs, and its own mode invents no finding
    srv2=$(mktemp -d)
    cp -r "$srv/proj" "$srv/00-system" "$srv2/" 2>/dev/null
    rm -rf "$srv2/.git"
    sr_out=$(bash "$srb" save-report "$srv2" proj 2>&1)
    grep -q 'mtime' <<<"$sr_out" || missing+="a vault without git does not say it fell back to mtime"$'\n'
    grep -q 'MISSING  session log' <<<"$sr_out" &&
        missing+="under mtime a freshly written log is reported missing — the mode invented it"$'\n'
    rm -rf "$srv2"
fi
rm -rf "$srv" "$sr_lib"
# The call has to sit where the prompt says: after the writes it measures, before the
# commit that hides them. A step placed after the commit is not a weaker version of this,
# it is inert — the working tree is clean by then and every step reads as skipped.
sr_md="$SCRIPT_DIR/commands/brain-save.md"
if [ ! -f "$sr_md" ]; then
    missing+="no commands/brain-save.md — nothing to check the ordering in"$'\n'
else
    # The CALL, not the word. Two negative tests were needed to get this line right:
    # grepping the file passes on the prose describing the step, and grepping the
    # executable blocks still passes on the Result template, which is fenced without a
    # language and therefore counts as code. So match the invocation form itself.
    sr_call=$(exec_blocks "$sr_md" | grep -E '(\$BRAIN|brain\.sh)[^|]*save-report' | head -1 | cut -d: -f1)
    sr_commit=$(grep -n 'git add -A' "$sr_md" | head -1 | cut -d: -f1)
    sr_write=$(grep -n 'prose-budget' "$sr_md" | head -1 | cut -d: -f1)
    if [ -z "$sr_call" ]; then
        missing+="brain-save.md never calls save-report — the Result block is a template again"$'\n'
    elif [ -z "$sr_commit" ] || [ -z "$sr_write" ]; then
        missing+="brain-save.md lost its commit line or its prose-budget call — cannot check the order"$'\n'
    elif [ "$sr_call" -lt "$sr_write" ] || [ "$sr_call" -gt "$sr_commit" ]; then
        missing+="save-report is called out of order (line $sr_call; writes $sr_write, commit $sr_commit)"$'\n'
    fi
    grep -q 'step skipped' "$sr_md" ||
        missing+="brain-save.md does not require a MISSING step to be named in the Result"$'\n'
    # commit-scope answers "whose trace is this", which save-report deliberately does not,
    # so it sits AFTER save-report and BEFORE the commit — after the commit the tree is
    # clean and there is nothing left to name. Matched on the invocation form for the same
    # two reasons the line above is: prose about the step and the Result template both
    # pass a looser grep.
    cs_call=$(exec_blocks "$sr_md" | grep -E '(\$BRAIN|brain\.sh)[^|]*commit-scope' | head -1 | cut -d: -f1)
    if [ -z "$cs_call" ]; then
        missing+="brain-save.md never calls commit-scope — the blanket git add -A goes unwatched"$'\n'
    elif [ -z "$sr_call" ] || [ -z "$sr_commit" ]; then
        : # already reported above
    elif [ "$cs_call" -lt "$sr_call" ] || [ "$cs_call" -gt "$sr_commit" ]; then
        missing+="commit-scope is called out of order (line $cs_call; save-report $sr_call, commit $sr_commit)"$'\n'
    fi
    # It must state that it stages and drops nothing: the whole design rests on the person
    # deciding, and a reader who thinks the tool already handled it will not answer.
    grep -qiE 'stages nothing and drops nothing|stages nothing, drops nothing' "$sr_md" ||
        missing+="brain-save.md does not say commit-scope neither stages nor drops — a reader will assume it acted"$'\n'
fi

# A second save inside one session EXTENDS the log it already wrote, so from the working tree
# that file is MODIFIED, not new — and asking only for a new file called Step 1 a missing
# step. Observed live twice on ordinary runs, 2026-08-16 and 2026-08-29. A false red in the
# one command written to make a skipped step visible is worse than no check: it is the
# always-fires signal this project has cut five times, wearing the uniform of a defect report.
# Its own fixture, deliberately: the earlier assertions share one working tree, and a check
# that commits or reverts inside it changes what the assertions after it are measuring —
# which is exactly what the first draft of this block did, reddening three of them.
xl=$(mktemp -d)
if git -C "$xl" init -q . 2>/dev/null; then
    git -C "$xl" config user.email t@t; git -C "$xl" config user.name t
    mkdir -p "$xl/proj/wiki" "$xl/proj/sessions" "$xl/00-system"
    printf -- '---\nproject: proj\ntype: content\nstatus: active\nbrain-version: "x"\nupdated: %s\n---\n## Current state\nx\n' "$PF_FRESH" > "$xl/proj/_PROJECT.md"
    printf -- '# board\n## In progress\n' > "$xl/proj/taskboard.md"
    printf -- '# index\n- [[proj/_PROJECT]]\n' > "$xl/00-system/index.md"
    # Literally TODAY, because that is what the rule reads — `$PF_FRESH` is thirteen days
    # back, which is "fresh" for an age threshold and not for "this session's log". Computed,
    # never written as a literal, so the fixture-date rule (check 41) still holds.
    xl_today=$(date +%Y-%m-%d)
    printf -- '---\ndate: %s\n---\ntoday body\n' "$xl_today" > "$xl/proj/sessions/${xl_today}_1200_session.md"
    printf -- '---\ndate: %s\n---\nold body\n' "$PF_ANCIENT" > "$xl/proj/sessions/${PF_ANCIENT}_0900_session.md"
    git -C "$xl" add -A >/dev/null 2>&1; git -C "$xl" commit -qm base >/dev/null 2>&1
    # (a) today's log extended — a trace, and the report must say which shape it found
    echo 'a later section' >> "$xl/proj/sessions/${xl_today}_1200_session.md"
    xl_a=$(bash "$LIBSH" save-report "$xl" proj 2>&1)
    grep -q 'ok       session log' <<<"$xl_a" ||
        missing+="an extended log from a second save in one session reads as a missing step"$'\n'
    grep -qF 'extended, not new' <<<"$xl_a" ||
        missing+="the report does not say the log was extended rather than created"$'\n'
    git -C "$xl" checkout -- . >/dev/null 2>&1
    # (b) the direction that carries the risk: an OLD log edited today is a correction to the
    # record, not this session's account. Accepting it would let a save with no log at all
    # pass by touching a file from July, so the date in the NAME decides, never the mtime.
    echo 'a correction to an old record' >> "$xl/proj/sessions/${PF_ANCIENT}_0900_session.md"
    xl_b=$(bash "$LIBSH" save-report "$xl" proj 2>&1)
    grep -q 'MISSING  session log' <<<"$xl_b" ||
        missing+="editing an OLD log passes for this session's account — the date in the name is not being read"$'\n'
    # The same shape one step over, and it bit on the very save that introduced the rule:
    # a map stamped in an EARLIER save of the same session was committed then, so this save
    # reads it as untouched. Since `updated:` means "confirmed accurate as of", a date of
    # today IS the confirmation however many saves the session has made.
    mkdir -p "$xl/mx/wiki" "$xl/mx/sessions"
    printf -- '---\nproject: mx\ntype: mixed\nstatus: active\nbrain-version: "x"\nupdated: %s\n---\n## Current state\nx\n' "$xl_today" > "$xl/mx/_PROJECT.md"
    printf -- '# board\n## In progress\n' > "$xl/mx/taskboard.md"
    printf -- '---\nupdated: %s\n---\n# map\n' "$xl_today" > "$xl/mx/architecture-map.md"
    printf -- '---\ndate: %s\n---\nlog\n' "$xl_today" > "$xl/mx/sessions/${xl_today}_1300_session.md"
    git -C "$xl" add -A >/dev/null 2>&1; git -C "$xl" commit -qm mx >/dev/null 2>&1
    echo 'edit' >> "$xl/mx/_PROJECT.md"
    xl_c=$(bash "$LIBSH" save-report "$xl" mx 2>&1)
    grep -q 'ok       architecture map' <<<"$xl_c" ||
        missing+="a map already stamped today reads as a missing step — the same defect as the log, one step over"$'\n'
    # The same shape in _PROJECT.md, found 2026-12-25 by measuring transcripts: a short second
    # save extends the log and has nothing new for a file its first save already committed.
    git -C "$xl" checkout -- . >/dev/null 2>&1
    echo 'a second save' >> "$xl/mx/sessions/${xl_today}_1300_session.md"
    xl_h=$(bash "$LIBSH" save-report "$xl" mx 2>&1)
    grep -q 'ok       _PROJECT.md' <<<"$xl_h" ||
        missing+="a second save in one session reads _PROJECT.md, committed by the first, as a missing step"$'\n'
    git -C "$xl" checkout -- . >/dev/null 2>&1
    # Two directions that must stay red. A NEW log is a session's first save, whatever another
    # session stamped today; and an extended log over an old `updated:` is Step 3 skipped.
    printf -- '---\ndate: %s\n---\nanother session\n' "$xl_today" > "$xl/mx/sessions/${xl_today}_1800_session.md"
    xl_i=$(bash "$LIBSH" save-report "$xl" mx 2>&1)
    grep -q 'MISSING  _PROJECT.md' <<<"$xl_i" ||
        missing+="a new session's log with _PROJECT.md untouched passes on another session's stamp"$'\n'
    rm -f "$xl/mx/sessions/${xl_today}_1800_session.md"
    grep -q 'MISSING  _PROJECT.md' <<<"$xl_a" ||
        missing+="an extended log excuses a _PROJECT.md whose updated: is not this session's date"$'\n'
    # And the direction that must NOT be swallowed: a map stamped long ago is still missing.
    printf -- '---\nupdated: %s\n---\n# map\n' "$PF_ANCIENT" > "$xl/mx/architecture-map.md"
    git -C "$xl" add -A >/dev/null 2>&1; git -C "$xl" commit -qm old-map >/dev/null 2>&1
    echo 'edit again' >> "$xl/mx/_PROJECT.md"
    xl_d=$(bash "$LIBSH" save-report "$xl" mx 2>&1)
    grep -q 'MISSING  architecture map' <<<"$xl_d" ||
        missing+="an ancient stamp passes for confirmation — the exemption is too wide"$'\n'
    # A session that starts before midnight and saves after it owns a log named YESTERDAY
    # and a map stamped yesterday. Comparing either guard against the calendar day then
    # reports two steps that ran as MISSING — the sixth always-firing signal this project
    # would have had to cut, wearing the uniform of a defect report. Observed live
    # 2026-08-30 on the save that closed the 08-29 session at 00:05.
    # The date is COMPUTED, never a literal (check 41), and the two branches are spelled the
    # same way as in `lib/`: the GNU one says "1 day ago" and NOT "-1 day", because after a
    # time GNU reads `12:00:00 -1` as a UTC offset and the `day` after it shifts the result
    # FORWARD — measured 2026-08-30, the two forms disagreed by two days while a check
    # asking only "is a second form there" stayed green.
    xl_yst=$(date -d "$(date +%Y-%m-%d) 12:00:00 1 day ago" +%Y-%m-%d 2>/dev/null ||
             date -j -v-1d -f "%Y-%m-%d %H:%M:%S" "$(date +%Y-%m-%d) 12:00:00" +%Y-%m-%d 2>/dev/null)
    if [ -z "$xl_yst" ] || [ "$xl_yst" = "$xl_today" ]; then
        gap "the midnight-crossing shape in save-report (check 42) — no usable date arithmetic here"
    else
        mkdir -p "$xl/mn/wiki" "$xl/mn/sessions"
        printf -- '---\nproject: mn\ntype: mixed\nstatus: active\nbrain-version: "x"\nupdated: %s\n---\n## Current state\nx\n' "$xl_yst" > "$xl/mn/_PROJECT.md"
        printf -- '# board\n## In progress\n' > "$xl/mn/taskboard.md"
        printf -- '---\nupdated: %s\n---\n# map\n' "$xl_yst" > "$xl/mn/architecture-map.md"
        printf -- '---\ndate: %s\n---\nlog written before midnight\n' "$xl_yst" > "$xl/mn/sessions/${xl_yst}_2340_session.md"
        git -C "$xl" add -A >/dev/null 2>&1; git -C "$xl" commit -qm mn >/dev/null 2>&1
        echo 'extended after midnight' >> "$xl/mn/sessions/${xl_yst}_2340_session.md"
        xl_e=$(bash "$LIBSH" save-report "$xl" mn 2>&1)
        grep -q 'ok       session log' <<<"$xl_e" ||
            missing+="a log named yesterday, extended after midnight, reads as a missing step"$'\n'
        grep -q 'ok       architecture map' <<<"$xl_e" ||
            missing+="a map stamped yesterday reads as missing for a session that crossed midnight"$'\n'
        # The widening is one day and no more: the July log must still not qualify, or the
        # guard has become "any old log will do" and a save with no log at all passes.
        printf -- '---\ndate: %s\n---\nancient\n' "$PF_ANCIENT" > "$xl/mn/sessions/${PF_ANCIENT}_0900_session.md"
        git -C "$xl" add -A >/dev/null 2>&1; git -C "$xl" commit -qm mn-old >/dev/null 2>&1
        git -C "$xl" checkout -- . >/dev/null 2>&1
        echo 'a correction' >> "$xl/mn/sessions/${PF_ANCIENT}_0900_session.md"
        xl_f=$(bash "$LIBSH" save-report "$xl" mn 2>&1)
        grep -q 'MISSING  session log' <<<"$xl_f" ||
            missing+="the midnight widening swallowed an ancient log — the window is not bounded to one day"$'\n'
        # And the hole the board named BEFORE the fix was written, which plain "accept
        # yesterday too" would have opened: a previous save that never committed leaves the
        # tree dirty, so yesterday's log reads as modified and the guard would pass a session
        # that wrote no log at all. Yesterday therefore qualifies only while the save series
        # is current — HEAD dated today or yesterday. Here HEAD is ancient, so it must not.
        xl_st=$(mktemp -d)
        if git -C "$xl_st" init -q . 2>/dev/null; then
            git -C "$xl_st" config user.email t@t; git -C "$xl_st" config user.name t
            mkdir -p "$xl_st/p/wiki" "$xl_st/p/sessions"
            printf -- '---\nproject: p\ntype: mixed\nstatus: active\nbrain-version: "x"\nupdated: %s\n---\n## Current state\nx\n' "$xl_yst" > "$xl_st/p/_PROJECT.md"
            printf -- '# board\n## In progress\n' > "$xl_st/p/taskboard.md"
            printf -- '---\nupdated: %s\n---\n# map\n' "$xl_yst" > "$xl_st/p/architecture-map.md"
            printf -- '---\ndate: %s\n---\nlog\n' "$xl_yst" > "$xl_st/p/sessions/${xl_yst}_2340_session.md"
            git -C "$xl_st" add -A >/dev/null 2>&1
            GIT_AUTHOR_DATE="${PF_ANCIENT}T12:00:00" GIT_COMMITTER_DATE="${PF_ANCIENT}T12:00:00" \
                git -C "$xl_st" commit -qm base >/dev/null 2>&1
            echo 'touched, but this session wrote no log' >> "$xl_st/p/sessions/${xl_yst}_2340_session.md"
            xl_g=$(bash "$LIBSH" save-report "$xl_st" p 2>&1)
            grep -q 'MISSING  session log' <<<"$xl_g" ||
                missing+="yesterday's log passes on a STALE save series — the exemption is not tied to HEAD and a skipped Step 1 reads as done"$'\n'
        else
            gap "the stale-save-series half of the midnight guard (check 42) — git could not init a fixture here"
        fi
        rm -rf "$xl_st"
    fi
else
    gap "the extended-log shape in save-report (check 42) — git could not init a fixture here"
fi
rm -rf "$xl"

if [ -n "$missing" ]; then
    fail "a skipped save step can still read as a successful save" "$missing"
else
    pass "save-report measures the save on disk (4 outcomes run, ordering and MISSING wording checked)"
fi

# ─── commit-scope names foreign work and nothing else ────────────────────────
# Behavioural, on a fixture vault with two projects: a path of the saving project and one
# of a neighbour must be told apart, the shared registries must never count as foreign
# (every save writes them), and the exit code must separate the two outcomes. A static
# check would pass on a command that prints the banner and lists nothing.
cs=$(mktemp -d)
if git -C "$cs" init -q . 2>/dev/null; then
    git -C "$cs" config user.email t@t; git -C "$cs" config user.name t
    mkdir -p "$cs/mine/wiki" "$cs/theirs/wiki" "$cs/_arch/other/wiki" "$cs/00-system"
    printf -- '# index\n' > "$cs/00-system/index.md"
    printf -- '# p\n' > "$cs/mine/_PROJECT.md"
    printf -- '# p\n' > "$cs/theirs/_PROJECT.md"
    printf -- '# p\n' > "$cs/_arch/other/_PROJECT.md"
    git -C "$cs" add -A >/dev/null 2>&1; git -C "$cs" commit -qm base >/dev/null 2>&1
    cs_missing=""
    # Only our own work plus a shared registry: nothing foreign, exit 0.
    printf -- 'x\n' > "$cs/mine/wiki/note.md"
    printf -- '# index\nline\n' > "$cs/00-system/index.md"
    cs_out=$(bash "$LIBSH" commit-scope "$cs" mine 2>&1); cs_rc=$?
    [ "$cs_rc" -eq 0 ] ||
        cs_missing+="  our own file plus 00-system was called foreign (exit $cs_rc)"$'\n'
    # The PATH, not the word: the banner names the scope and therefore contains
    # "00-system" on every run, so matching the bare word reddens against correct output.
    # It did, on the first run of this check — the same match-a-mention trap check 54
    # records, reproduced here within the hour.
    grep -qF '00-system/index.md' <<<"$cs_out" &&
        cs_missing+="  a shared registry was listed as foreign — every save writes it"$'\n'
    # A path holding a space, plain and as the target of a rename. `git status` quotes it in
    # its line format, and the quote made six files of the project's own raw/ foreign in a
    # live save on 2026-12-07.
    mkdir -p "$cs/mine/raw"; printf -- 'x\n' > "$cs/mine/raw/Second brain report.md"
    git -C "$cs" mv mine/_PROJECT.md "mine/re named.md"
    cs_out=$(bash "$LIBSH" commit-scope "$cs" mine 2>&1); cs_rc=$?
    [ "$cs_rc" -eq 0 ] ||
        cs_missing+="  our own path with a space was called foreign (exit $cs_rc): $(grep -F 'mine/' <<<"$cs_out" | head -1)"$'\n'
    git -C "$cs" mv "mine/re named.md" mine/_PROJECT.md
    # A neighbour's uncommitted file: named, and the exit code says answer it.
    printf -- 'y\n' > "$cs/theirs/wiki/note.md"
    printf -- 'z\n' > "$cs/_arch/other/wiki/note.md"
    cs_out=$(bash "$LIBSH" commit-scope "$cs" mine 2>&1); cs_rc=$?
    [ "$cs_rc" -eq 2 ] ||
        cs_missing+="  a neighbouring project's uncommitted file did not set exit 2 (got $cs_rc)"$'\n'
    grep -qF 'theirs/wiki/note.md' <<<"$cs_out" ||
        cs_missing+="  the foreign path was not named, so the answer has nothing to be about"$'\n'
    # An `_arch/x` project is two segments deep: reading only the first would call every
    # _arch project one project, and a neighbour under _arch would vanish into our scope.
    grep -qF '_arch/other' <<<"$cs_out" ||
        cs_missing+="  an _arch/ neighbour was not resolved to its own project"$'\n'
    grep -qF 'mine/wiki/note.md' <<<"$cs_out" &&
        cs_missing+="  our own file was listed as foreign"$'\n'
    # It must not act. The defect it guards is a silent inclusion; a tool that silently
    # stages or reverts would replace it with a silent omission, which is worse.
    [ -z "$(git -C "$cs" diff --cached --name-only)" ] ||
        cs_missing+="  commit-scope staged something — it must only name"$'\n'
    [ -f "$cs/theirs/wiki/note.md" ] ||
        cs_missing+="  commit-scope removed the foreign file — it must only name"$'\n'
    # No git is "could not measure", never a clean pass: the question went unanswered.
    cs2=$(mktemp -d); mkdir -p "$cs2/mine"
    bash "$LIBSH" commit-scope "$cs2" mine >/dev/null 2>&1 &&
        cs_missing+="  a vault without git reported a clean scope instead of refusing"$'\n'
    rm -rf "$cs2"
    # The push half. `git push` carries every commit on the branch, and on 2026-09-05 a
    # session told not to push found its commits on the remote, carried by a neighbour's
    # save. Three commits ahead of the remote: a neighbour's (named), a shared-registry one
    # (nobody's) and a mixed one touching ours (ours). Only the first is foreign.
    cs_r=$(mktemp -d)
    git -C "$cs" commit -qam tree >/dev/null 2>&1; git -C "$cs" add -A >/dev/null 2>&1
    git -C "$cs" commit -qm tree2 >/dev/null 2>&1
    git init -q --bare "$cs_r/remote.git" >/dev/null 2>&1
    git -C "$cs" remote add origin "$cs_r/remote.git" >/dev/null 2>&1
    git -C "$cs" push -q -u origin HEAD >/dev/null 2>&1
    cs_out=$(bash "$LIBSH" commit-scope "$cs" mine 2>&1); cs_rc=$?
    [ "$cs_rc" -eq 0 ] ||
        cs_missing+="  nothing ahead of the remote and a clean tree did not exit 0 (got $cs_rc): $(tail -1 <<<"$cs_out")"$'\n'
    printf -- 'n\n' >> "$cs/theirs/wiki/note.md";  git -C "$cs" commit -qam "theirs: held on purpose" >/dev/null 2>&1
    printf -- 'r\n' >> "$cs/00-system/index.md";    git -C "$cs" commit -qam "registry only" >/dev/null 2>&1
    printf -- 'm\n' >> "$cs/mine/wiki/note.md"; printf -- 'm\n' >> "$cs/theirs/wiki/note.md"
    git -C "$cs" commit -qam "mine, touching theirs" >/dev/null 2>&1
    cs_out=$(bash "$LIBSH" commit-scope "$cs" mine 2>&1); cs_rc=$?
    [ "$cs_rc" -eq 2 ] ||
        cs_missing+="  a neighbour's unpushed commit did not set exit 2 (got $cs_rc)"$'\n'
    grep -qFe '1 commit(s) of other projects, of 3 ahead' <<<"$cs_out" ||
        cs_missing+="  the push half does not count 1 foreign of 3 ahead: $(grep -F 'push' <<<"$cs_out" | head -1)"$'\n'
    grep -qFe 'theirs: held on purpose' <<<"$cs_out" ||
        cs_missing+="  the foreign commit is not named, so the owner cannot tell whose it is"$'\n'
    grep -qEe 'registry only|mine, touching theirs' <<<"$cs_out" &&
        cs_missing+="  a shared-registry or a mixed commit was called foreign"$'\n'
    [ "$(git -C "$cs" rev-list --count '@{u}..HEAD')" -eq 3 ] ||
        cs_missing+="  commit-scope pushed — it must only name"$'\n'
    rm -rf "$cs_r"
    if [ -n "$cs_missing" ]; then
        fail "commit-scope does not separate this save's work from a neighbour's" "$cs_missing"
    else
        pass "commit-scope names foreign uncommitted work, spares the shared registries, and acts on nothing"
    fi
else
    fail "check for commit-scope could not create a git fixture — empty input, not a clean repo"
fi
rm -rf "$cs"

# ─── 43. backfill-dates recovers closing dates from history, or refuses ──────
# `archive` moves dated entries only, so an undated Done backlog makes its threshold
# unsatisfiable by any amount of running `archive` — a permanent violation rather than a
# standard. goprofi did the recovery by hand on 2026-08-15 (34 entries, zero collisions);
# this is that, in the package, because by hand nobody will do it twice.
# Checked by running against a real repository, not by grepping shape. What each case
# guards is written next to it — every one of them broke at least once while being built.
missing=""
bf=$(mktemp -d)
git -C "$bf" init -q >/dev/null 2>&1
git -C "$bf" config user.email t@t >/dev/null 2>&1
git -C "$bf" config user.name t >/dev/null 2>&1
if ! git -C "$bf" rev-parse --git-dir >/dev/null 2>&1; then
    fail "check 43 could not build a git fixture — the outcome would be untested, not clean"
else
    # Three commits: an entry is opened, then closed, then a second one is closed later.
    printf -- '## In progress\n- [ ] alpha\n- [ ] beta\n\n## Done\n' > "$bf/taskboard.md"
    git -C "$bf" add -A >/dev/null 2>&1
    GIT_AUTHOR_DATE='2026-05-01T10:00:00' GIT_COMMITTER_DATE='2026-05-01T10:00:00' \
        git -C "$bf" commit -qm one >/dev/null 2>&1
    printf -- '## In progress\n- [ ] beta\n\n## Done\n- [x] alpha, closed with no date\n      body line\n' > "$bf/taskboard.md"
    git -C "$bf" add -A >/dev/null 2>&1
    GIT_AUTHOR_DATE='2026-06-02T10:00:00' GIT_COMMITTER_DATE='2026-06-02T10:00:00' \
        git -C "$bf" commit -qm two >/dev/null 2>&1
    printf -- '## In progress\n\n## Done\n- [x] alpha, closed with no date\n      body line\n- [x] beta, also undated\n- [x] 2026-01-01 gamma, already dated\n' > "$bf/taskboard.md"
    git -C "$bf" add -A >/dev/null 2>&1
    GIT_AUTHOR_DATE='2026-07-03T10:00:00' GIT_COMMITTER_DATE='2026-07-03T10:00:00' \
        git -C "$bf" commit -qm three >/dev/null 2>&1

    # (a) a dry run reports and writes nothing
    before=$(command cat "$bf/taskboard.md")
    out=$(bash "$LIBSH" backfill-dates "$bf/taskboard.md" 2>&1)
    [ "$(command cat "$bf/taskboard.md")" = "$before" ] ||
        missing+="the dry run wrote to the taskboard"$'\n'
    grep -q '2 undated entries, 2 datable' <<<"$out" ||
        missing+="the dry run does not count what it can date (got: $(head -1 <<<"$out"))"$'\n'

    # (b) --apply dates each entry from the commit that first shows it closed
    bash "$LIBSH" backfill-dates "$bf/taskboard.md" --apply >/dev/null 2>&1 ||
        missing+="--apply failed on a valid board"$'\n'
    grep -q '^- \[x\] 2026-06-02 alpha' "$bf/taskboard.md" ||
        missing+="alpha was not dated from the commit that closed it (2026-06-02)"$'\n'
    grep -q '^- \[x\] 2026-07-03 beta' "$bf/taskboard.md" ||
        missing+="beta was not dated from its own commit (2026-07-03)"$'\n'
    grep -q '^- \[x\] 2026-01-01 gamma' "$bf/taskboard.md" ||
        missing+="an already dated entry was rewritten"$'\n'
    grep -q '^      body line' "$bf/taskboard.md" ||
        missing+="a body line was lost or moved"$'\n'
    # Nothing but dates: strip them from both sides and the files must be identical.
    sed -E 's/^(- \[x\]) [0-9]{4}-[0-9]{2}-[0-9]{2}/\1/' "$bf/taskboard.md" > "$bf/after.strip"
    printf '%s\n' "$before" | sed -E 's/^(- \[x\]) [0-9]{4}-[0-9]{2}-[0-9]{2}/\1/' > "$bf/before.strip"
    cmp -s "$bf/after.strip" "$bf/before.strip" ||
        missing+="the rewrite changed something other than the dates"$'\n'
    # Running it again must be a no-op, not a second date on the same line.
    out=$(bash "$LIBSH" backfill-dates "$bf/taskboard.md" 2>&1)
    grep -q 'already carries a date' <<<"$out" ||
        missing+="a second run does not recognise the board as fully dated"$'\n'

    # (b1) the answer covers what was looked at, and names what was not. The selection is
    # Done only; until 2026-09-15 a board with a fully dated Done and 52 undated closed
    # items in Backlog was told "every closed entry already carries a date". Both branches
    # are asserted, because each prints its own sentence: nothing to date in Done, and
    # something to date in Done.
    printf -- '## Backlog\n- [x] ticked in the queue, undated\n\n## Done\n- [x] 2026-01-01 already dated\n' > "$bf/scope.md"
    printf -- '## Backlog\n- [x] queue item, undated\n\n## Done\n- [x] done item, undated\n' > "$bf/scope2.md"
    git -C "$bf" add -A >/dev/null 2>&1
    GIT_AUTHOR_DATE='2026-07-03T11:00:00' GIT_COMMITTER_DATE='2026-07-03T11:00:00' \
        git -C "$bf" commit -qm scope >/dev/null 2>&1
    out=$(bash "$LIBSH" backfill-dates "$bf/scope.md" 2>&1)
    grep -qFe 'every closed entry already carries a date' <<<"$out" &&
        missing+="a board with an undated closed item in Backlog is called fully dated: $(head -1 <<<"$out")"$'\n'
    grep -qFe '1 undated closed entries sit outside Done' <<<"$out" ||
        missing+="the entries outside Done are not named when Done has nothing to date: ${out:-<no output>}"$'\n'
    out=$(bash "$LIBSH" backfill-dates "$bf/scope2.md" 2>&1)
    grep -qFe '1 undated closed entries sit outside Done' <<<"$out" ||
        missing+="the entries outside Done are not named when Done has something to date: ${out:-<no output>}"$'\n'

    # (b2) an entry whose text BEGINS WITH A DASH. Vault text is input, and this board
    # carries an entry opening `--scope для lint-diff …`; the dedup grep took it as an
    # unknown OPTION, wrote a usage message to stderr and exited 2 on every revision,
    # while the command printed its counts and exited 0. Found 2026-09-04 on the first
    # real run, not by any check. Asserted on STDERR, because the counts were right the
    # whole time — the dates did not move, so an assertion on the output would pass on the
    # broken code. `-F` is no defence: options are parsed before the pattern is read.
    printf -- '## Done\n- [x] --scope, an entry that opens with a dash\n- [x] -e another one\n' > "$bf/dash.md"
    git -C "$bf" add -A >/dev/null 2>&1
    GIT_AUTHOR_DATE='2026-07-04T10:00:00' GIT_COMMITTER_DATE='2026-07-04T10:00:00' \
        git -C "$bf" commit -qm dash >/dev/null 2>&1
    bf_err=$(bash "$LIBSH" backfill-dates "$bf/dash.md" 2>&1 >/dev/null)
    [ -z "$bf_err" ] ||
        missing+="an entry beginning with a dash was passed to a tool as an option: $(head -1 <<<"$bf_err")"$'\n'

    # (c) two entries with the same text cannot be told apart — refuse, never guess.
    printf -- '## Done\n- [x] same text\n- [x] same text\n' > "$bf/dup.md"
    git -C "$bf" add -A >/dev/null 2>&1
    git -C "$bf" commit -qm dup >/dev/null 2>&1
    bash "$LIBSH" backfill-dates "$bf/dup.md" >/dev/null 2>&1
    [ $? -eq 1 ] || missing+="duplicate entry texts are not refused"$'\n'

    # (d) no git, no history: that is an error, not an empty result. This is the check
    # that caught the real bug — the pathspec was resolved from the file's own directory
    # instead of the repository root, so git returned an empty log for a file with 156
    # revisions and every entry would have been reported undatable.
    ng=$(mktemp -d)
    printf -- '## Done\n- [x] whatever\n' > "$ng/taskboard.md"
    bash "$LIBSH" backfill-dates "$ng/taskboard.md" >/dev/null 2>&1
    [ $? -eq 1 ] || missing+="a taskboard outside git does not exit 1"$'\n'
    # A tracked-but-in-a-subdirectory board must still find its history.
    mkdir -p "$bf/sub"
    printf -- '## Done\n- [x] sub entry undated\n' > "$bf/sub/taskboard.md"
    git -C "$bf" add -A >/dev/null 2>&1
    GIT_AUTHOR_DATE='2026-07-04T10:00:00' GIT_COMMITTER_DATE='2026-07-04T10:00:00' \
        git -C "$bf" commit -qm sub >/dev/null 2>&1
    out=$(bash "$LIBSH" backfill-dates "$bf/sub/taskboard.md" 2>&1)
    grep -q '1 datable' <<<"$out" ||
        missing+="a board in a subdirectory finds no history — the pathspec is resolved from the wrong root"$'\n'
    rm -rf "$ng"
fi
# History is read across the WHOLE file, not only under `## Done`. The normal path is to
# tick an item where you were working — in `In progress` — and let `sweep-closed` move it
# later, so the revision that first shows it closed usually has it outside Done. Scoped to
# Done, the search looked only where the entry ended up: measured 2026-08-17 on this
# project's own board, `0 datable from 80 revisions` about an entry `939d7b3` plainly shows
# closed. goprofi's 34 of 34 dated only because that board closed items in Done already,
# which is why the defect survived a run that looked like proof.
bh=$(mktemp -d)
if git -C "$bh" init -q . 2>/dev/null; then
    git -C "$bh" config user.email t@t; git -C "$bh" config user.name t
    printf -- '## In progress\n- [ ] delta task\n\n## Done\n' > "$bh/taskboard.md"
    git -C "$bh" add -A
    GIT_AUTHOR_DATE='2026-04-01T10:00:00' GIT_COMMITTER_DATE='2026-04-01T10:00:00' \
        git -C "$bh" commit -qm r1
    # ticked WHERE IT WAS WORKED ON — never in Done in this revision
    printf -- '## In progress\n- [x] delta task\n\n## Done\n' > "$bh/taskboard.md"
    git -C "$bh" add -A
    GIT_AUTHOR_DATE='2026-04-09T10:00:00' GIT_COMMITTER_DATE='2026-04-09T10:00:00' \
        git -C "$bh" commit -qm r2
    # swept into Done, undated — plus one entry no revision ever shows closed
    printf -- '## In progress\n\n## Done\n- [x] delta task\n- [x] epsilon never in history\n' > "$bh/taskboard.md"
    git -C "$bh" add -A
    GIT_AUTHOR_DATE='2026-04-20T10:00:00' GIT_COMMITTER_DATE='2026-04-20T10:00:00' \
        git -C "$bh" commit -qm r3
    printf -- '## In progress\n\n## Done\n- [x] delta task\n- [x] epsilon never in history\n- [x] zeta uncommitted\n' > "$bh/taskboard.md"
    bhout=$(bash "$LIBSH" backfill-dates "$bh/taskboard.md" 2>&1)
    grep -qFe '2026-04-09  delta task' <<<"$bhout" ||
        missing+="an entry closed while it was still in In progress is not datable: ${bhout:-<no output>}"$'\n'
    # The negative that makes the widening safe: an entry no revision shows closed must stay
    # `not`, or the first line matching its text hands it a date it never earned.
    grep -qFe 'no commit shows this entry closed: zeta uncommitted' <<<"$bhout" ||
        missing+="an entry absent from history is given a date — the widened search fabricates one"$'\n'
else
    gap "the whole-file history search in backfill-dates (check 43) — git could not init a fixture here"
fi
rm -rf "$bh"
rm -rf "$bf"
if [ -n "$missing" ]; then
    fail "backfill-dates cannot recover a closing date, or damages the board doing it" "$missing"
else
    pass "backfill-dates dates entries from history, refuses ambiguity, touches nothing else"
fi

# ─── 44. The taskboard counters measure debt, and never advise the impossible ──
# Two complaints from live use, both fixed by measuring something else:
#   * In progress was counted in LINES. goprofi read 1148/300 with 64 genuinely open
#     tasks, because that board requires each task to carry its measurement — so the
#     threshold punished the format and was unreachable without breaking another rule.
#   * The Done overrun advised running `archive`, which moves dated entries only. On a
#     board where none are dated it moves zero, and an instruction the tool cannot carry
#     out teaches the reader to skip the whole block.
missing=""
tc=$(mktemp -d)
printf -- '---\nupdated: %s\n---\n## Current state\nx\n' "$PF_ANCIENT" > "$tc/_PROJECT.md"
# 5 open items, each with a long justified body: many lines, little debt.
{ echo '## In progress'
  i=0; while [ $i -lt 5 ]; do echo "- [ ] task $i"
      j=0; while [ $j -lt 40 ]; do echo "      justification line $j"; j=$((j + 1)); done
      i=$((i + 1)); done
  echo '## Done'; } > "$tc/verbose.md"
out=$(bash "$LIBSH" prose-budget "$tc/_PROJECT.md" "$tc/verbose.md" 2>&1)
grep -q 'In progress (largest block): 5/' <<<"$out" ||
    missing+="a board of 5 well-justified tasks is not measured as 5 items"$'\n'
grep -q 'OVER.*In progress' <<<"$out" &&
    missing+="200 lines of justification for 5 tasks reads as an overrun"$'\n'
# The re-aim of 2026-08-30, and the case that tells it apart from the summed form it
# replaced: a board far past the budget in TOTAL whose work sits in small blocks is not
# debt, it is a long board. The sum mixed "how much is not cleared" with "how much is
# planned" and neither candidate on record fixed it — measured on the two boards it ever
# accused, by priority marker 218 -> 135 and by dropping the plan sections 218 -> 187, both
# still over. A block cannot mix the two by construction.
{ echo '## In progress'
  b=0; while [ $b -lt 8 ]; do echo "### block $b"
      i=0; while [ $i -lt 8 ]; do echo "- [ ] task $b-$i"; i=$((i + 1)); done
      b=$((b + 1)); done
  echo '## Done'; } > "$tc/spread.md"
out=$(bash "$LIBSH" prose-budget "$tc/_PROJECT.md" "$tc/spread.md" 2>&1)
grep -q 'In progress (largest block): 8/' <<<"$out" ||
    missing+="64 open items in blocks of 8 are still summed — the metric measures the section, not the block"$'\n'
grep -q 'OVER.*In progress' <<<"$out" &&
    missing+="a long board of small blocks reads as an overrun — the re-aim did not take"$'\n'
# And the direction that must still fire: one block past the budget is a real lump.
{ echo '## In progress'; echo '### one big lump'
  i=0; while [ $i -lt 45 ]; do echo "- [ ] task $i"; i=$((i + 1)); done
  echo '## Done'; } > "$tc/lump.md"
out=$(bash "$LIBSH" prose-budget "$tc/_PROJECT.md" "$tc/lump.md" 2>&1)
grep -q 'OVER.*In progress' <<<"$out" ||
    missing+="a single block of 45 open items does not read as an overrun — the signal was lost, not re-aimed"$'\n'
# Done over budget with nothing archivable must say so and point at the recovery.
{ echo '## Done'; i=0; while [ $i -lt 25 ]; do echo "- [x] closed $i"; i=$((i + 1)); done; } > "$tc/undated.md"
out=$(bash "$LIBSH" prose-budget "$tc/_PROJECT.md" "$tc/undated.md" 2>&1)
grep -q 'archive can move: 0' <<<"$out" ||
    missing+="a Done overrun with no dated entry does not say archive can move nothing"$'\n'
grep -q 'backfill-dates' <<<"$out" ||
    missing+="the unactionable advice is not replaced by the one that works"$'\n'
# With dated entries it must name how many are reachable, not repeat the total.
{ echo '## Done'; i=0; while [ $i -lt 25 ]; do echo "- [x] 2026-01-0$((i % 9 + 1)) closed $i"; i=$((i + 1)); done; } > "$tc/dated.md"
out=$(bash "$LIBSH" prose-budget "$tc/_PROJECT.md" "$tc/dated.md" 2>&1)
grep -q 'archive can move: 25' <<<"$out" ||
    missing+="a fully dated Done section does not report all entries as archivable"$'\n'
# The lint and prose-budget must agree: one implementation, or they disagree per board.
lc_out=$(cd "$tc" 2>/dev/null && bash "$LIBSH" prose-budget "$tc/_PROJECT.md" "$tc/dated.md" 2>&1)
[ "$out" = "$lc_out" ] || missing+="prose-budget is not deterministic on the same input"$'\n'
rm -rf "$tc"
# A closed item outside `Done` is filed by nobody: `sweep-closed` walks `In progress` by
# construction. Estimated at seven on 2026-08-19 while reading for another purpose, measured
# at 124 across the vault on 2026-08-29 — 52 on this project's own board alone. Reported as a
# FACT with its sections named, never as a threshold: a queue is not debt, and a size limit
# on Backlog has now been refused here five times. The fixture pairs the two directions,
# because the whole risk is over-reach: a closed item in Done must not be counted, or the
# finding fires on every healthy board forever.
cx=$(mktemp -d); mkdir -p "$cx/proj/wiki" "$cx/proj/sessions" "$cx/wide" "$cx/00-system"
printf -- '---\nproject: proj\nstatus: active\n---\n## Current state\nx\n' > "$cx/proj/_PROJECT.md"
printf -- '# index\n- [[proj/_PROJECT]]\n- [[wide/_PROJECT]]\n' > "$cx/00-system/index.md"
printf -- '# board\n\n## In progress\n\n- [ ] open one\n\n## Backlog\n\n- [x] closed in the queue\n- ✅ closed with the other marker\n\n## Done\n\n- [x] 2026-01-01 properly filed\n' \
    > "$cx/proj/taskboard.md"
# A board with EIGHT such sections, written smallest first so that file order is the
# opposite of the answer, plus a tie (R4 and S4, four each) placed so that file order also
# contradicts the name order. Names alone did not make the number actionable — goprofi's 275
# were 40 headings in one line on 2026-09-15 — and the order was the awk build's own, which
# had already flipped once in the shared baseline with the set unchanged.
printf -- '---\nproject: wide\nstatus: active\n---\n## Current state\nx\n' > "$cx/wide/_PROJECT.md"
{ i=1; while [ $i -le 7 ]; do
      echo "## S$i"; j=0; while [ $j -lt $i ]; do echo "- [x] item $i-$j"; j=$((j + 1)); done
      i=$((i + 1)); done
  echo "## R4"; j=0; while [ $j -lt 4 ]; do echo "- ✅ tie $j"; j=$((j + 1)); done
} > "$cx/wide/taskboard.md"
cx_out=$(bash "$LIBSH" lint-collect "$cx" 2>&1)
cx_line=$(grep -Fe 'closed-outside-done:proj' <<<"$cx_out")
if [ -z "$cx_line" ]; then
    missing+="a closed item outside Done is not reported at all"$'\n'
else
    # Both markers, as everywhere else: projects write `- [x]` and `- ✅`.
    grep -qEe 'closed-outside-done:proj[[:space:]]+2 closed' <<<"$cx_line" ||
        missing+="the count is wrong or knows only one closed marker: $cx_line"$'\n'
    grep -qFe 'Backlog' <<<"$cx_line" ||
        missing+="the sections are not named, so the answer cannot be acted on without opening the file"$'\n'
    grep -qFe 'Done' <<<"${cx_line#*—}" &&
        missing+="an item already in Done is counted — the finding would fire on every healthy board"$'\n'
fi
cw_line=$(grep -Fe 'closed-outside-done:wide' <<<"$cx_out")
# The total leads and includes the folded tail: this type is counted, and WORSE reads it
# from the front of the detail. A fold that dropped its items from the total would make a
# board look better the more sections it had.
grep -qFe 'closed-outside-done:wide	32 closed items outside Done' <<<"$cw_line" ||
    missing+="the total is not the leading number, or the folded sections are missing from it: ${cw_line:-<no line>}"$'\n'
grep -qFe 'S7 (7), S6 (6), S5 (5), R4 (4), S4 (4), +3 more sections (6 items)' <<<"$cw_line" ||
    missing+="the sections are not sized, largest first with ties by name, and folded after five: ${cw_line:-<no line>}"$'\n'
# It must stay a fact. A threshold on the queue is the fifth refusal of the same shape.
grep -qEe '^backlog-(size|budget):' <<<"$cx_out" &&
    missing+="a size threshold on Backlog appeared — a queue is not debt"$'\n'
rm -rf "$cx"
if [ -n "$missing" ]; then
    fail "a taskboard threshold measures the writing style, or advises what the tool cannot do" "$missing"
else
    pass "taskboard budgets count open items and only advise archive for what it can reach"
fi

# ─── 45. Freshness measures the record against the work, and status is honoured ──
# Two changes, one cause: a finding nobody can act on trains the reader to skim.
#   * `stale-project` used to fire at 14 days since `updated:`. That measures how
#     recently the owner chose to work on a project, not whether anything is wrong.
#     Measured 2026-08-16 on the live vault: 7 findings, all noise — six projects were
#     simply not the current priority, and every one of them had `updated:` exactly equal
#     to the date of its own last session, i.e. every record was correct. It now reports
#     the opposite direction: a session exists that the project file does not reflect.
#   * A project that is not `active` is not held to freshness at all. Live case:
#     puzzlebot-voronka is kept as a knowledge source for goprofi and deliberately not
#     developed. The exclusion must be NAMED in the output — a check that quietly looks
#     at less than it claims is this file's oldest enemy (sparse checkout, check 21).
missing=""
fv=$(mktemp -d)
mkdir -p "$fv/00-system" "$fv/quiet/sessions" "$fv/quiet/wiki" "$fv/lagging/sessions" "$fv/lagging/wiki" "$fv/parked/sessions" "$fv/parked/wiki"
printf -- '# index\n- [[quiet/_PROJECT]]\n- [[lagging/_PROJECT]]\n- [[parked/_PROJECT]]\n' > "$fv/00-system/index.md"
# quiet: nothing written for ages, but the record matches its last session -> NOT a finding
printf -- '---\nproject: quiet\nupdated: 2020-01-01\n---\n## Current state\nx\n' > "$fv/quiet/_PROJECT.md"
printf -- '---\ndate: 2020-01-01\n---\nx\n' > "$fv/quiet/sessions/2020-01-01_1000_session.md"
printf -- '---\ndate: 2020-01-01\n---\n[[../_PROJECT|_PROJECT]] [[note-q2]]\n' > "$fv/quiet/wiki/note-q1.md"
# lagging: a session exists that the project file never recorded -> IS a finding
printf -- '---\nproject: lagging\nupdated: 2020-01-01\n---\n## Current state\nx\n' > "$fv/lagging/_PROJECT.md"
printf -- '---\ndate: 2020-06-01\n---\nx\n' > "$fv/lagging/sessions/2020-06-01_1000_session.md"
printf -- '---\ndate: 2020-01-01\n---\n[[../_PROJECT|_PROJECT]] [[note-l2]]\n' > "$fv/lagging/wiki/note-l1.md"
# parked: same lag, but not active -> excluded, and said out loud
printf -- '---\nproject: parked\nstatus: reference\nupdated: 2020-01-01\n---\n## Current state\nx\n' > "$fv/parked/_PROJECT.md"
printf -- '---\ndate: 2020-06-01\n---\nx\n' > "$fv/parked/sessions/2020-06-01_1000_session.md"
printf -- '---\nupdated: 2019-01-01\n---\n# map\n' > "$fv/parked/architecture-map.md"
printf -- '---\ndate: 2020-01-01\n---\n[[../_PROJECT|_PROJECT]] [[note-p2]]\n' > "$fv/parked/wiki/note-p1.md"
# A note with no backlink: a CONTENT defect, unrelated to freshness. It must still be
# reported for a parked project — the exemption covers staleness, not everything.
printf -- '---\ndate: 2020-01-01\n---\nno backlink here [[note-p1]]\n' > "$fv/parked/wiki/note-p3.md"
# Drafts. Days elapsed is freshness too, and the sweep that measures it sits outside the
# per-project loop, so it missed the exemption until 2026-10-30 (`nf-content`, reference,
# two drafts at 108 days). Three cases, because the live vault nests an ACTIVE project
# inside a parked one: the parked project's draft is exempt, the nested active project's
# draft is not, and an active project's draft is not — the last two keep the exemption
# from swallowing the rule.
mkdir -p "$fv/parked/inner/wiki"
printf -- '---\nproject: inner\nstatus: active\nupdated: 2020-01-01\n---\n## Current state\nx\n' > "$fv/parked/inner/_PROJECT.md"
printf -- '- [[parked/inner/_PROJECT]]\n' >> "$fv/00-system/index.md"
printf -- '---\nstatus: draft\ndate: 2020-01-01\n---\n[[../_PROJECT|_PROJECT]] [[note-p1]]\n' > "$fv/parked/wiki/draft-p.md"
printf -- '---\nstatus: draft\ndate: 2020-01-01\n---\n[[../_PROJECT|_PROJECT]]\n' > "$fv/parked/inner/wiki/draft-i.md"
printf -- '---\nstatus: draft\ndate: 2020-01-01\n---\n[[../_PROJECT|_PROJECT]] [[note-q1]]\n' > "$fv/quiet/wiki/draft-q.md"
fv_out=$(bash "$LIBSH" lint-collect "$fv" 2>&1)
if [ -z "$fv_out" ]; then
    fail "check 45 got no output from lint-collect — the fixture or the command is broken"
else
    grep -q '^stale-project:lagging' <<<"$fv_out" ||
        missing+="a session the project file never recorded is not reported"$'\n'
    grep -q '^stale-project:quiet' <<<"$fv_out" &&
        missing+="a project that is merely quiet is reported stale — the calendar is back"$'\n'
    grep -q '^stale-project:parked' <<<"$fv_out" &&
        missing+="a non-active project is held to freshness anyway"$'\n'
    grep -q '^map-stale:parked' <<<"$fv_out" &&
        missing+="a non-active project is reported for map drift"$'\n'
    grep -q '^stale-draft:parked/wiki/draft-p' <<<"$fv_out" &&
        missing+="a non-active project's draft is aged by the calendar — the exemption stops at the per-project loop"$'\n'
    grep -q '^stale-draft:parked/inner/wiki/draft-i' <<<"$fv_out" ||
        missing+="an active project nested inside a parked one lost its drafts — the owner must be the deepest project"$'\n'
    grep -q '^stale-draft:quiet/wiki/draft-q' <<<"$fv_out" ||
        missing+="an active project's old draft is not reported — the exemption swallowed the rule"$'\n'
    grep -q '^scope-note:not-active' <<<"$fv_out" ||
        missing+="the excluded projects are not named — a silent exemption"$'\n'
    grep -q 'parked' <<<"$(grep '^scope-note:not-active' <<<"$fv_out")" ||
        missing+="the scope note does not name WHICH project it skipped"$'\n'
    # The exemption must not swallow everything: content checks still apply to it.
    grep -q '^wiki-no-backlink:parked' <<<"$fv_out" ||
        missing+="a non-active project fell out of the content checks too — that is over-exemption"$'\n'
fi
rm -rf "$fv"
if [ -n "$missing" ]; then
    fail "freshness reports the calendar, or a status exemption hides projects silently" "$missing"
else
    pass "stale-project measures the record against the work; non-active projects are skipped and named, drafts included"
fi

# ─── 46. A cross-project entry is placed by code, because prose named no address ──
# Step 7 gave the entry's FORMAT and never its PLACE, and appending to a file is never
# an error — so sessions appended to the end, and the end of connections.md sat inside a
# heading dated 2026-07-29. Measured 2026-08-17 on the live vault: 89 August entries,
# three written that same day, under a July heading announcing a different topic, while
# the section a reader opens held nothing newer than 08-16. Wrong about its date, its
# size and its subject at once, and invisible: the file grew, the entry was there.
#
# So the check is positional, not merely "did it write" — a version that appends passes
# every count and still reproduces the defect. And no age window is asserted anywhere on
# purpose: these entries are techniques, which do not spoil, so `lint-collect` must not
# grow a threshold for this file. That absence is asserted too, or it comes back.
missing=""
cf=$(mktemp -d)
printf -- '# Connections\n\n## Shared knowledge\n\n## Knowledge transfers\n\n- 2026-08-10 | [[a/wiki/x]] → applicable in b\n  body\n' > "$cf/c.md"
printf -- '# C\n\n## Перетоки знаний\n\n- 2026-08-01 | old → x\n' > "$cf/ru.md"
printf -- '# nothing here\n' > "$cf/nosection.md"

out=$(printf 'new one → applicable in q\nsecond line\n' | bash "$LIBSH" connections-add "$cf/c.md" 2026-08-17 2>&1)
rc=$?
[ "$rc" -eq 0 ] || missing+="a valid entry was refused (rc=$rc): $out"$'\n'
# THE property: the new entry is the FIRST entry in the file, not the last.
first_entry=$(grep -m1 -E '^- 20[0-9][0-9]-' "$cf/c.md")
grep -qFe '2026-08-17' <<<"$first_entry" ||
    missing+="the entry did not land at the top of the section — got: $first_entry"$'\n'
# Its body must travel with it, indented, and the old entry must survive.
grep -qFe '  second line' "$cf/c.md" || missing+="the entry body was lost or left unindented"$'\n'
grep -qFe '- 2026-08-10 | [[a/wiki/x]] → applicable in b' "$cf/c.md" ||
    missing+="the pre-existing entry did not survive the insert"$'\n'
[ "$(grep -c -E '^- 20[0-9][0-9]-' "$cf/c.md")" -eq 2 ] ||
    missing+="entry count is not exactly one more than before"$'\n'

# The Russian spelling of the section is matched too — a live vault carries it.
printf 'ru entry → применимо в z\n' | bash "$LIBSH" connections-add "$cf/ru.md" 2026-08-17 >/dev/null 2>&1
grep -qFe '2026-08-17' <<<"$(grep -m1 -E '^- 20[0-9][0-9]-' "$cf/ru.md")" ||
    missing+="the Russian section name is not matched — a live vault would be appended to blindly"$'\n'

# Refusals. Each is a fact the caller must not be able to mistake for success.
printf '' | bash "$LIBSH" connections-add "$cf/c.md" 2026-08-17 >/dev/null 2>&1 &&
    missing+="an empty entry was accepted — a heredoc that never arrived reads as 'nothing to say'"$'\n'
echo x | bash "$LIBSH" connections-add "$cf/c.md" 17-08-2026 >/dev/null 2>&1 &&
    missing+="a malformed date was accepted"$'\n'
echo x | bash "$LIBSH" connections-add "$cf/nosection.md" 2026-08-17 >/dev/null 2>&1 &&
    missing+="a file with no knowledge-transfers section was written to anyway"$'\n'
printf 'new one → applicable in q\n' | bash "$LIBSH" connections-add "$cf/c.md" 2026-08-17 >/dev/null 2>&1 &&
    missing+="an exact duplicate was appended"$'\n'
[ "$(grep -c -E '^- 20[0-9][0-9]-' "$cf/c.md")" -eq 2 ] ||
    missing+="a refused call still changed the file"$'\n'

# Derived, not a hand-written list: any instruction file telling a session to put an
# entry into connections.md must hand it to the command. A fifth such file is caught by
# the check that already exists, instead of by someone remembering to extend a list.
for f in "$SCRIPT_DIR"/SKILL.md "$SCRIPT_DIR"/commands/*.md; do
    grep -qFe 'connections.md' "$f" || continue
    grep -qEe 'add (an )?entry|add connections|Add entry' "$f" || continue
    grep -qFe 'connections-add' "$f" ||
        missing+="$(basename "$f") tells a session to add a connection without naming connections-add"$'\n'
done
# No age threshold for this file, ever: a technique does not spoil with age, and the
# entries are reached by grep, which is recursive — archiving would not even save a read.
grep -qEe 'connections(\.md)?[^\n]*(older than|age|stale)' "$LIBSH" &&
    missing+="lib/brain.sh has grown an age threshold for connections.md"$'\n'
rm -rf "$cf"
if [ -n "$missing" ]; then
    fail "a cross-project entry is not placed by code, or an age window came back" "$missing"
else
    pass "connections-add puts the entry at the top, refuses four ways, and no age window exists"
fi

# ─── 47. The catalogue is generated, and it states each decision's standing ───
# Borrowed from nf-content's `catalog-records` — read a compact index and pull only what
# is relevant, instead of reading the base. Two properties make it worth having rather
# than being `ls` with extra steps, and both are asserted here:
#   * it is GENERATED per call and never stored, so it cannot drift from the notes. Their
#     version is maintained by a skill and their own limitation 2.3.2 admits it does not
#     re-sync a hand-edited record; a stored index that lies is worse than no index.
#   * it carries a decision's STANDING — superseded / corrected — which a file listing
#     cannot. On the live vault the first run surfaced two `corrected-by` notes in this
#     project that nobody had in mind, i.e. notes whose facts are partly retracted.
# The refusals matter for the same reason as everywhere here: an empty catalogue must be
# an error, never a clean answer.
missing=""
cv=$(mktemp -d)
mkdir -p "$cv/alpha/wiki" "$cv/beta/wiki" "$cv/nowiki"
printf -- '---\nproject: alpha\n---\n' > "$cv/alpha/_PROJECT.md"
printf -- '---\nproject: beta\n---\n'  > "$cv/beta/_PROJECT.md"
printf -- '---\nproject: nowiki\n---\n' > "$cv/nowiki/_PROJECT.md"
printf -- '---\nstatus: accepted\ndate: %s\nsupersedes:\n---\nbody\n' "$PF_ANCIENT" \
    > "$cv/alpha/wiki/decision-in-force.md"
printf -- '---\nstatus: superseded\nsuperseded-by: decision-in-force.md\ndate: %s\n---\nbody\n' "$PF_ANCIENT" \
    > "$cv/alpha/wiki/decision-retired.md"
printf -- '---\nstatus: accepted\ncorrected-by: decision-in-force.md\ndate: %s\n---\nbody\n' "$PF_ANCIENT" \
    > "$cv/alpha/wiki/decision-partly-wrong.md"
# The same marker in the BLOCK list form `/brain-save` prescribes for several corrections.
# Read as the text after the colon it was empty, and `+corrected` vanished from every such
# note — 13 in the live vault on 2026-09-29, the marker whose job is to stop a retracted
# fact being read as current.
printf -- '---\nstatus: accepted\ncorrected-by:\n  - decision-in-force.md\n  - decision-retired.md\ndate: %s\n---\nbody\n' "$PF_ANCIENT" \
    > "$cv/alpha/wiki/decision-listed-corrections.md"
# `supersedes: ~` is YAML null, not a note name — it must not read as a supersession.
printf -- '---\nstatus: accepted\nsupersedes: ~\ncorrected-by: ~\ndate: %s\n---\nbody\n' "$PF_ANCIENT" \
    > "$cv/alpha/wiki/decision-null-fields.md"
printf -- '---\nstatus: stable\ndate: %s\n---\nbody\n' "$PF_ANCIENT" \
    > "$cv/alpha/wiki/synthesis-note.md"
printf -- '---\nproject: beta\n---\nno date at all\n' > "$cv/beta/wiki/undated.md"

sum=$(bash "$LIBSH" catalog "$cv" 2>&1)
if [ -z "$sum" ]; then
    fail "check 47 got no output from catalog — the fixture or the command is broken"
else
    # alpha: 6 notes, 5 decisions, 4 in force (accepted×4), 1 retired (superseded)
    grep -qEe '^6[[:space:]]+5[[:space:]]+4[[:space:]]+1[[:space:]]' <<<"$sum" ||
        missing+="the summary counts are wrong for alpha (want 6 notes / 5 decs / 4 in force / 1 retired), got: $(grep alpha <<<"$sum")"$'\n'
    grep -qFe 'alpha' <<<"$sum" || missing+="the summary does not list project alpha"$'\n'
    grep -qFe 'nowiki' <<<"$sum" &&
        missing+="a project with no wiki/ appears in the summary"$'\n'
fi

idx=$(bash "$LIBSH" catalog "$cv" --project alpha 2>&1)
grep -qEe '^[0-9-]+[[:space:]]+accepted[[:space:]]+decision-in-force$' <<<"$idx" ||
    missing+="an in-force decision is not reported as accepted"$'\n'
grep -qFe 'superseded→decision-in-force' <<<"$idx" ||
    missing+="a superseded decision does not name what replaced it — the standing is the point"$'\n'
grep -qFe 'accepted+corrected' <<<"$idx" ||
    missing+="a corrected decision is not marked — its retracted fact would be read as current"$'\n'
grep -qEe '^[0-9-]+[[:space:]]+accepted\+corrected[[:space:]]+decision-listed-corrections$' <<<"$idx" ||
    missing+="a correction given as a block list is not marked — the list read as empty"$'\n'
null_line=$(grep -Fe 'decision-null-fields' <<<"$idx")
case "$null_line" in
    *"→"*|*"+corrected"*) missing+="YAML null (~) was read as a note name: $null_line"$'\n' ;;
esac
# Newest first: sorting is what makes a long index usable at all.
[ "$(printf '%s\n' "$idx" | head -1 | cut -f1)" = "$(printf '%s\n' "$idx" | cut -f1 | LC_ALL=C sort -r | head -1)" ] ||
    missing+="the index is not sorted newest first"$'\n'

# Refusals: each is a fact the caller must not mistake for an empty vault.
bash "$LIBSH" catalog "$cv/../definitely-absent-$$" >/dev/null 2>&1 &&
    missing+="a missing vault path was accepted"$'\n'
ev=$(mktemp -d)
bash "$LIBSH" catalog "$ev" >/dev/null 2>&1 &&
    missing+="a vault with no _PROJECT.md printed a clean catalogue instead of failing"$'\n'
rmdir "$ev" 2>/dev/null || rm -rf "$ev"
bash "$LIBSH" catalog "$cv" --project nosuch >/dev/null 2>&1 &&
    missing+="an unknown project name was accepted"$'\n'
bash "$LIBSH" catalog "$cv" --project nowiki >/dev/null 2>&1 &&
    missing+="a project with no wiki/ returned success"$'\n'

# A call site is not optional. `catalog` shipped with none — executable, gated, and run
# never, which is this project's third failure mode (the step exists, nothing invokes it).
# So the check asserts an actual invocation in a command, not a mention in prose: matching
# the word alone would pass on the sentence explaining the rule.
grep -qEe 'bash "\$BRAIN" catalog' "$SCRIPT_DIR/commands/brain-lint.md" ||
    missing+="no command invokes catalog — it would exist and never run"$'\n'
grep -qFe 'brain.sh catalog' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md does not name catalog — a session could not learn that it exists"$'\n'

# Generated, never stored: the command must not leave an index file behind.
# No `find … | grep -q .`: grep -q exits at the first match, the producer dies of
# SIGPIPE, and under pipefail a successful match reads as failure (rule in CLAUDE.md).
leftover=$(find "$cv" -name 'catalog*' -o -name '*каталог*')
[ -n "$leftover" ] &&
    missing+="catalog wrote an index file into the vault — a stored index drifts: $leftover"$'\n'
rm -rf "$cv"
if [ -n "$missing" ]; then
    fail "the catalogue does not state standing, miscounts, or accepts an empty vault" "$missing"
else
    pass "catalog is generated per call, counts notes and reports each decision's standing"
fi

# ─── 48. A document with a lifecycle is inventoried, and knowledge is not ─────
# The class: a brief / audit request / verification plan — an instruction that stops being
# true when its run closes. Measured 2026-08-16 (two briefs `open` for twelve days while
# _PROJECT.md announced their runs closed) and 2026-08-17 (the Autopilot brief, two days,
# while its own text warned against it). Deliberately an inventory rather than a
# threshold: the vault holds six such documents, five already final, and a brief
# legitimately stays open for weeks — so age is the wrong measure, as it is for project
# freshness (check 45). What the check must therefore prove is the SEPARATION: process
# state is reported, knowledge is not, and registries are not.
missing=""
lv=$(mktemp -d)
mkdir -p "$lv/proj/wiki" "$lv/proj/sessions" "$lv/proj/audits"
printf -- '---\nproject: proj\nstatus: active\n---\n## Current state\nx\n' > "$lv/proj/_PROJECT.md"
printf -- '# board\n## In progress\n' > "$lv/proj/taskboard.md"
printf -- '---\ntype: task-brief\nstatus: open\n---\nbrief body\n' > "$lv/proj/brief-open.md"
printf -- '---\ntype: task-brief\nstatus: closed\nclosed: %s\n---\nbrief body\n' "$PF_ANCIENT" \
    > "$lv/proj/brief-closed.md"
printf -- '---\nstatus: processed\n---\naudit\n' > "$lv/proj/audits/audit-request.md"
# Knowledge, not process: these must NOT appear, or the line becomes noise.
printf -- '---\nstatus: accepted\ndate: %s\n---\n[[../_PROJECT|_PROJECT]] [[other]]\n' "$PF_ANCIENT" \
    > "$lv/proj/wiki/decision-something.md"
printf -- '---\nstatus: stable\ndate: %s\n---\nconcept\n' "$PF_ANCIENT" > "$lv/proj/concept-note.md"
# Inside wiki/ the trait is DECLARED by `type:`, never inferred. Both cheaper candidates
# were killed by measurement — `status:` is carried by 56 ordinary synthesis notes
# (2026-08-19), and `tags:` is no better, since `audit` sits on five notes ABOUT audits as
# well as on five audit requests (2026-08-29). So the fixture pairs them: a declared brief
# in wiki/ with no links at all, which must be inventoried and must NOT be reported as a
# note missing its backlink; and an undeclared note carrying the same tag and a free-form
# status, which must stay an ordinary note and keep owing its links.
printf -- '---\ntype: prereg\nstatus: recorded before the first run\n---\nno links here at all\n' \
    > "$lv/proj/wiki/prereg-in-wiki.md"
printf -- '---\ntags: [audit, method]\nstatus: draft\ndate: %s\n---\nan ordinary note about an audit\n' "$PF_ANCIENT" \
    > "$lv/proj/wiki/note-about-an-audit.md"
printf -- '---\ndate: %s\n---\nlog\n' "$PF_ANCIENT" > "$lv/proj/sessions/${PF_ANCIENT}_1000_session.md"
printf -- '# index\n- [[proj/_PROJECT]]\n' > "$lv/00-system-index-stub.md"
mkdir -p "$lv/00-system"; printf -- '# index\n- [[proj/_PROJECT]]\n' > "$lv/00-system/index.md"

lout=$(bash "$LIBSH" lint-collect "$lv" 2>&1)
lline=$(grep -Fe 'scope-note:lifecycle-docs' <<<"$lout")
if [ -z "$lline" ]; then
    missing+="lifecycle documents are not reported at all"$'\n'
else
    grep -qFe 'brief-open.md=open' <<<"$lline" ||
        missing+="an open brief is not named with its state"$'\n'
    grep -qFe "brief-closed.md=closed@$PF_ANCIENT" <<<"$lline" ||
        missing+="a closed brief does not carry its closing date — the second field is unchecked"$'\n'
    grep -qFe 'audit-request.md=processed' <<<"$lline" ||
        missing+="a document one level down (audits/) is missed"$'\n'
    grep -qFe 'decision-something' <<<"$lline" &&
        missing+="a wiki note is reported as a lifecycle document"$'\n'
    grep -qFe '_session' <<<"$lline" &&
        missing+="a session log is reported as a lifecycle document"$'\n'
    grep -qFe '_PROJECT.md' <<<"$lline" &&
        missing+="_PROJECT.md is reported — a project is not a document with a run"$'\n'
    grep -qFe 'concept-note' <<<"$lline" &&
        missing+="knowledge (status: stable) is reported as process state"$'\n'
    grep -qFe 'prereg-in-wiki.md=prereg' <<<"$lline" ||
        missing+="a document declaring type: inside wiki/ is not inventoried — the declaration is ignored"$'\n'
    grep -qFe 'note-about-an-audit' <<<"$lline" &&
        missing+="an undeclared note is inventoried on its tags — the trait is being inferred again"$'\n'
fi
# The declaration EXEMPTS, and that is the half the finding was raised about: a brief owes
# no backlink, because a link to _PROJECT says nothing about an instruction that dies with
# its run and a sibling link would be invented to reach a count. The undeclared note in the
# same directory must still be counted, or the exemption has swallowed the rule.
lwiki=$(grep -Ee '^wiki-no-(links|backlink|sibling):' <<<"$lout")
grep -qFe '2 notes' <<<"$lwiki" &&
    missing+="the declared document is still counted as a note missing links"$'\n'
grep -qEe '^wiki-no-links:proj\s+1 notes' <<<"$lwiki" ||
    missing+="the undeclared note stopped owing its links — the exemption is too wide"$'\n'
# It must stay a scope note: a threshold here would fire on a brief that is legitimately open.
grep -qEe '^(stale-brief|lifecycle-stale):' <<<"$lout" &&
    missing+="an age threshold on lifecycle documents appeared — a brief may stay open for weeks"$'\n'
# The rule must live where every session reads it, not only in the code.
grep -qFe 'lifecycle-docs' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md does not describe the lifecycle-document rule"$'\n'
grep -qFe 'closed:' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md does not require a closing date next to the final status"$'\n'
rm -rf "$lv"
if [ -n "$missing" ]; then
    fail "lifecycle documents are unreported, confused with knowledge, or given a deadline" "$missing"
else
    pass "documents with a lifecycle are inventoried with their state; notes and registries are not"
fi

# ─── 49. The gate states what it did NOT verify, and that is not a failure ─────
# Green must mean "ran and found nothing", never "did not run". Some checks cannot run on
# the machine at hand — check 38 needs a BSD `date` and this machine has none — and until
# now that admission was a phrase inside a green line, collected nowhere. Which is exactly
# why "check 41 has never executed under BSD date" sat as a task on the board rather than
# coming out of the gate that knew it.
# Borrowed from nf-content, where a missing component becomes an explicit item in a list
# instead of a silence. Adapted in one way that matters: it must NOT affect the exit code,
# because a warning that fires on every ordinary run stops being read — measured three
# times in this project already.
# This check is BEHAVIOURAL: it runs this script against itself (guarded by PF_NESTED, one
# level) rather than grepping for the mechanism, because a static check would pass on a
# gap() that is defined, called, and whose output is never printed.
if [ "$PF_NESTED" = "1" ]; then
    pass "coverage-gap reporting (skipped in the nested run)"
else
    missing=""
    nested_out=$(PF_NESTED=1 bash "$0" --fast 2>&1); nested_rc=$?
    grep -qFe 'not verified by this run' <<<"$nested_out" ||
        missing+="the run does not print a coverage-gap block at all"$'\n'
    # Which gaps exist is a fact about THIS machine, so the assertion asks for the one
    # this machine should have — and on a machine that can test the BSD branch it asks
    # for the opposite. A confession is as wrong as a silence when it is untrue.
    if /bin/date -j -f "%Y-%m-%d %H:%M:%S" "2026-07-20 00:00:00" +%s >/dev/null 2>&1; then
        min_gaps=1
        ! grep -qFe 'BSD branch of the date fallback' <<<"$nested_out" ||
            missing+="the gate confesses a BSD gap on a machine whose /bin/date is BSD — the admission is false"$'\n'
    else
        min_gaps=2
        grep -qFe 'BSD branch of the date fallback' <<<"$nested_out" ||
            missing+="check 38's admission that it could not test the BSD branch is not collected"$'\n'
    fi
    grep -qFe 'the install into a clean' <<<"$nested_out" ||
        missing+="--fast does not report the skipped install as a gap"$'\n'
    # The two assertions below can only be read when the nested run is otherwise CLEAN.
    # Until 2026-08-19 they were unconditional, so any unrelated red downstairs produced a
    # red up here carrying two fabricated causes — measured that day: check 32 failed on a
    # false positive, and 49 announced "a coverage gap changed the exit code" and "the gap
    # block replaced the pass line", both untrue, inflating one failure into two. A red
    # that names the wrong cause is this project's headline class, occurring inside the
    # gate; and the same cascade had been observed on 2026-08-17 without being fixed.
    # So: when the nested run reports failures of its own, this check cannot answer its
    # question and says so as a coverage gap, which is precisely the mechanism it tests.
    nested_fails=$(sed -nE 's/.*preflight failed: ([0-9]+) of.*/\1/p' <<<"$nested_out" | tail -1)
    : "${nested_fails:=0}"
    if [ "$nested_fails" -eq 0 ]; then
        [ "$nested_rc" -eq 0 ] ||
            missing+="a coverage gap changed the exit code (got $nested_rc) with no failing check — a gap is not a failure"$'\n'
        grep -qFe 'preflight passed' <<<"$nested_out" ||
            missing+="the gap block replaced the pass line instead of preceding it"$'\n'
    else
        gap "whether a coverage gap leaves the exit code alone (check 49) — the nested run had $nested_fails failing check(s) of its own, so the exit code says nothing about gaps; re-run once the gate is green"
    fi
    # The gap list must not be silently empty on a machine that has real gaps: an empty
    # block would read as full coverage, the very confusion this check exists to remove.
    n_gaps=$(grep -cEe '^  · ' <<<"$nested_out")
    [ "$n_gaps" -ge "$min_gaps" ] ||
        missing+="expected at least $min_gaps gap(s) in a --fast run, got $n_gaps"$'\n'
    if [ -n "$missing" ]; then
        fail "the gate does not state its own coverage gaps, or turns them into failures" "$missing"
    else
        pass "coverage gaps are collected, named and kept out of the exit code ($n_gaps in a --fast run)"
    fi
fi

# ─── 50. Two rules that the borrowing measured down to their working size ─────
# A: an account without an owner. A bullet of 3+ lines in `Current state` is no longer a
# state but an account, and an account with no `[[link]]` has no full text anywhere — a
# recap living in the one file forbidden to hold recaps. Length is the discriminator by
# measurement, not taste: demanding a link from every bullet reports 16 across the vault
# and fires on one-line statuses that legitimately cite nothing; demanding it only from the
# long ones reports 1. Borrowed from nf-content, where the obligation to link belongs to a
# record TYPE that exists to point at detail, never to every line.
# C: state the diagnosis before changing a status. Measured the same day — a session read a
# verdict as a decision, closed a brief and propagated the closure into four files, every
# edit correct in form. Prose-only by nature (the defect is in the reading), so what a check
# can hold is that the obligation is stated where a status is actually written, derived from
# the files rather than from a hand-kept list.
missing=""
rv=$(mktemp -d); mkdir -p "$rv/p/wiki" "$rv/00-system"
printf -- '# index\n- [[p/_PROJECT]]\n' > "$rv/00-system/index.md"
{ printf -- '---\nproject: p\nupdated: %s\n---\n## Current state\n' "$PF_ANCIENT"
  printf -- '- short bullet with no link at all\n'
  printf -- '- a long bullet that retells something\n  second line of the retelling\n  third line of it\n'
  printf -- '- another long one, but sourced\n  second line\n  third line [[some-note]]\n'
} > "$rv/p/_PROJECT.md"
printf -- '# board\n## In progress\n' > "$rv/p/taskboard.md"
# A decision note outside wiki/ must still be schema-checked: the report claims "entire
# vault", and until 2026-08-17 the filter was the PATH `/wiki/decision-`, so a note in
# 00-shared/concepts/ was read by the vault-wide sweeps and skipped by the schema check.
mkdir -p "$rv/00-shared/concepts"
printf -- '---\nstatus: partially-bogus\ndate: %s\n---\nx\n' "$PF_ANCIENT" \
    > "$rv/00-shared/concepts/decision-outside-wiki.md"
rout=$(bash "$LIBSH" lint-collect "$rv" 2>&1)
grep -qFe 'decision-schema:00-shared/concepts/decision-outside-wiki.md' <<<"$rout" ||
    missing+="a decision note outside wiki/ is not schema-checked, while the report says entire vault"$'\n'
grep -qEe '^retelling-no-source:p	1 bullet' <<<"$rout" ||
    missing+="expected exactly 1 unsourced long bullet, got: $(grep retelling <<<"$rout" || echo none)"$'\n'
# The short bullet must NOT count: that is what keeps this off every ordinary status line.
grep -qEe '^retelling-no-source:p	[2-9]' <<<"$rout" &&
    missing+="a short bullet without a link was counted — the check would fire on plain status"$'\n'
rm -rf "$rv"

# C, derived: any command that writes a final status or closes a task must carry the rule.
for f in "$SCRIPT_DIR"/commands/*.md; do
    writes=$(grep -Ee 'status: (closed|superseded|deprecated)' "$f" || true)
    [ -n "$writes" ] || continue
    cites=$(grep -Ee 'diagnos|диагноз' "$f" || true)
    [ -n "$cites" ] ||
        missing+="$(basename "$f") writes a final status and never mentions stating the diagnosis"$'\n'
done
grep -qFe 'state the diagnosis' "$SCRIPT_DIR/SKILL.md" ||
    missing+="SKILL.md does not require stating the diagnosis before a status change"$'\n'
if [ -n "$missing" ]; then
    fail "an unsourced account is unreported, or a status change needs no diagnosis" "$missing"
else
    pass "a long unsourced bullet is reported (a short one is not), and status changes owe a diagnosis"
fi

# ─── 51. Every prescribed call is executable AS WRITTEN ────────────────────────
# Open since 2026-08-04, when three places prescribed `brain.sh archive` without its flags:
# the bare form exits 1, and with `--before` but no `--apply` it moves nothing and exits 0.
# Documented that day, checked by nobody — and the class recurred immediately: on 2026-08-17
# `SKILL.md` shipped `brain.sh catalog --project <p>` with no vault argument, which exits 64.
# A prompt names the form; nothing proved the form runs.
#
# What this checks is USAGE, not semantics: every invocation form found in the prompts is
# run against a fixture, and the failure condition is an argument-handling complaint
# (`unknown option`, `no vault at '--…'`, `needs …`). A finding-shaped non-zero exit (2) is
# a legitimate answer and must not read as a broken call.
missing=""
cw=$(mktemp -d)
mkdir -p "$cw/00-system" "$cw/proj/wiki" "$cw/proj/sessions"
printf -- '# index\n- [[proj/_PROJECT]]\n' > "$cw/00-system/index.md"
printf -- '---\nproject: proj\nupdated: %s\nstatus: active\n---\n## Current state\nx\n' "$PF_ANCIENT" \
    > "$cw/proj/_PROJECT.md"
printf -- '# board\n## In progress\n- [ ] open\n## Done\n- [x] %s closed\n' "$PF_ANCIENT" \
    > "$cw/proj/taskboard.md"
printf -- '# Connections\n\n## Knowledge transfers\n\n- %s | [[a]] → b\n' "$PF_ANCIENT" \
    > "$cw/00-system/connections.md"
printf -- '---\nstatus: accepted\ndate: %s\n---\n[[../_PROJECT|_PROJECT]] [[other]]\n' "$PF_ANCIENT" \
    > "$cw/proj/wiki/decision-x.md"
printf -- '# archive\n' > "$cw/proj/archive-notes.md"
printf -- '# CLAUDE.md\n\nProject: proj\n' > "$cw/CLAUDE.md"
: > "$cw/baseline.txt"

# Each row: the form as prescribed, with placeholders bound to the fixture.
# Which subcommand each form actually exercised, so the derived set below can be compared
# against what ran rather than against the labels someone typed.
FORMS_RUN=""
run_form() {
    _label="$1"; shift
    _seen_lib=0
    for _a in "$@"; do
        if [ "$_seen_lib" = "1" ]; then FORMS_RUN="$FORMS_RUN$_a"$'\n'; _seen_lib=2; fi
        [ "$_a" = "$LIBSH" ] && [ "$_seen_lib" = "0" ] && _seen_lib=1
    done
    _out=$("$@" 2>&1); _rc=$?
    case "$_out" in
        *"unknown option"*|*"unknown command"*|*"unknown argument"*|*"needs "*|*"no vault at '--"*|*"no taskboard at ''"*|*"no connections file at ''"*)
            missing+="$_label is not executable as written: ${_out%%$'\n'*} (rc=$_rc)"$'\n' ;;
    esac
    [ "$_rc" -eq 64 ] && missing+="$_label exits 64 (usage error) as written"$'\n'
    return 0
}
run_form "catalog <vault>"                bash "$LIBSH" catalog "$cw"
run_form "catalog <vault> --project <p>"  bash "$LIBSH" catalog "$cw" --project proj
run_form "lint-collect <vault>"           bash "$LIBSH" lint-collect "$cw"
run_form "lint-collect --project"         bash "$LIBSH" lint-collect "$cw" --project proj
run_form "prose-budget two args"          bash "$LIBSH" prose-budget "$cw/proj/_PROJECT.md" "$cw/proj/taskboard.md"
run_form "claude-md-audit <path>"         bash "$LIBSH" claude-md-audit "$cw/CLAUDE.md"
run_form "local-conventions three args"   bash "$LIBSH" local-conventions "$cw" proj "$cw/CLAUDE.md"
run_form "save-report <vault> <project>"  bash "$LIBSH" save-report "$cw" proj
run_form "stamp-field three args"         bash "$LIBSH" stamp-field "$cw/proj/_PROJECT.md" updated "$PF_ANCIENT"
run_form "sweep-closed <taskboard>"       bash "$LIBSH" sweep-closed "$cw/proj/taskboard.md"
run_form "backfill-dates <taskboard>"     bash "$LIBSH" backfill-dates "$cw/proj/taskboard.md"
run_form "archive with both flags"        bash "$LIBSH" archive "$cw/proj/taskboard.md" "$cw/proj/archive-notes.md" --before 2030-01-01
run_form "vault-language <vault>"         bash "$LIBSH" vault-language "$cw"
run_form "version"                        bash "$LIBSH" version
run_form "obsidian-available <vault>"     bash "$LIBSH" obsidian-available "$cw"
# The two forms that read stdin get it from a here-string on the CALL, so the invocation
# still reaches run_form as a plain argument list and stays visible to the coverage
# comparison below. Wrapping them in `sh -c` hides `$LIBSH` from that comparison, which
# would restore the very blindness this is fixing.
run_form "map-check <vault> <project> <repo>" bash "$LIBSH" map-check "$cw" proj "$SCRIPT_DIR"
run_form "connections-add <file> <date>"  bash "$LIBSH" connections-add "$cw/00-system/connections.md" "$PF_ANCIENT" <<<"[[a]] -> b"
run_form "rename dry-run"                 bash "$LIBSH" rename "$cw" proj/wiki/decision-x.md proj/wiki/decision-y.md
run_form "lint-diff <baseline>"           bash "$LIBSH" lint-diff "$cw/baseline.txt" <<<"$(printf 'k:o\tdetail')"
run_form "vault-sync <vault>"             bash "$LIBSH" vault-sync "$cw"

# The list above is written out, and a written list cannot see a form that a prompt starts
# prescribing tomorrow — the recurrence this check was created for, in the check itself.
# So the SET of subcommands the prompts invoke is DERIVED from their executable blocks and
# every member must appear in the list. Proved needed 2026-08-19: a new form added to
# SKILL.md, broken exactly as the two historical defects were, left this check green while
# it announced "all 16 prescribed invocation forms run as written".
# ── and the prescribed LINES themselves, run verbatim ────────────────────────
# The list above is written here, and until 2026-08-19 that was the whole check while it
# announced "all 16 prescribed invocation forms run as written". Its own negative test
# showed the hole: `catalog --project <p>` with no vault — one of the two defects the check
# was created for — stayed green, because `catalog` was covered by a DIFFERENT form. A
# parallel list can only ever test the forms someone remembered to add to it.
# So every line a prompt actually prescribes is extracted and executed, with the variables
# a prompt introduces bound to the fixture. A line whose variables cannot all be bound is
# not silently skipped: it is reported as a gap, because "did not run" and "ran clean" are
# the distinction this whole file exists to keep.
: > "$cw/lint-findings.txt"
printf 'k:o\tdetail\n' > "$cw/lint-findings.txt"
lines=$(for pf in "$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR"/commands/*.md; do
        [ -f "$pf" ] || continue
        exec_blocks "$pf" | sed "s|^|$(basename "$pf") |"
    done | grep -Ee '^[^ ]+ [0-9]+:[[:space:]]*bash "\$(BRAIN|LIBSH)"')
n_lines=0
while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    src=${rec%% *}; rest=${rec#* }; lno=${rest%%:*}; cmd=${rest#*:}
    # Bind what a prompt introduces; anything else left unbound is a gap, not a pass.
    cmd=${cmd//\$BRAIN/$LIBSH}
    cmd=${cmd//\$\{BRAIN\}/$LIBSH}
    cmd=${cmd//\$LIBSH/$LIBSH}
    cmd=${cmd//\$VAULT/$cw}
    cmd=${cmd//\$PROJECT/proj}
    cmd=${cmd//\$PM/$cw/proj/_PROJECT.md}
    cmd=${cmd//\$PWD/$cw}
    cmd=${cmd//\/tmp\/lint-findings.txt/$cw/lint-findings.txt}
    # A heredoc needs its body, or the line blocks forever waiting for one.
    case "$cmd" in
        *"<<'ENTRY'"*|*'<<ENTRY'*) cmd="${cmd%%<<*} <<'ENTRY'"$'\n'"[[a]] -> b"$'\n'"ENTRY" ;;
    esac
    if grep -qEe '\$[A-Za-z_{]' <<<"${cmd%%#*}"; then
        gap "one prescribed line in $src:$lno could not be run — it names a variable this fixture cannot bind"
        continue
    fi
    n_lines=$((n_lines + 1))
    out=$(cd "$cw" && eval "$cmd" 2>&1 </dev/null); rc=$?
    case "$out" in
        *"unknown option"*|*"unknown command"*|*"needs "*|*"no vault at '--"*)
            missing+="  $src:$lno does not run as written (rc $rc): ${out%%$'\n'*}"$'\n' ;;
    esac
done <<EOF
$lines
EOF
# connections-add reads the entry from stdin, so it needs its own invocation
ca_out=$(printf 'x → y\n' | bash "$LIBSH" connections-add "$cw/00-system/connections.md" "$PF_ANCIENT" 2>&1)
case "$ca_out" in *"unknown option"*|*"needs "*) missing+="connections-add is not executable as written: $ca_out"$'\n' ;; esac
rm -rf "$cw"
if [ -n "$missing" ]; then
    fail "a call prescribed in a prompt does not run as written" "$missing"
else
    # The count is computed, not typed. It read "16" while nineteen forms ran — a number in
    # a pass line is a claim like any other, and this one was stale the day the list grew.
    #
    # And the wording says what the check PROVES. The derived half covers subcommands: a
    # prompt prescribing one that no form exercises goes red. It does NOT cover argument
    # SHAPES — a new form of a subcommand already in the list is still invisible, which is
    # how `catalog --project <p>` shipped without its vault argument. Negative test run
    # 2026-08-19: adding that exact line to SKILL.md leaves this check green, because
    # `catalog` is covered. Closing it means running the prescribed LINES rather than a
    # parallel list, and that is the next step, not a claim to make now.
    # Both numbers are computed. The first read "16" while nineteen forms ran, which is
    # what a typed number in a pass line is worth; the second is the count of lines taken
    # from the prompts and executed verbatim, and a zero there would mean the extraction
    # broke rather than that the prompts prescribe nothing.
    [ "$n_lines" -gt 0 ] ||
        fail "check 51 extracted no prescribed line from any prompt — empty input, not a clean repo"
    pass "$(grep -c . <<<"$FORMS_RUN") outcome forms + $n_lines prescribed lines run verbatim"
fi

# ─── 52. Live docs do not restate a number the code owns; history is left alone ──
# Two halves, and the second one cost more to get right than the first.
#
# The defect: the architecture map forbids writing the check count anywhere but the run
# output (it changed every session and drifted three times), and the Russian architecture
# reference still said `stale-project` fires at 14 days — untrue since 2026-08-16 — and
# described the summed ~60-line prose budget, removed the same day. A doc restating a number
# the code owns is a second copy of it, and copies drift.
#
# The trap, hit while fixing exactly this on 2026-08-17: **most "stale" numbers in these
# files are HISTORY, not claims.** A changelog entry for v1.6.0 saying "23 checks" or "the
# prose threshold counts prose" is correct forever — it records that release. Five of seven
# greps landed inside changelog sections, and editing them falsified the release history
# before the mistake was caught. So the check needs an explicit live/history boundary per
# file, and it must not be "the first `### v` heading": in README the live sections come
# BEFORE the changelog, and in the Russian reference the history is a set of italic
# `*vX.Y.Z — …*` summaries under one late heading.
missing=""
check_live_docs() {
    _f="$1"; _stop="$2"
    [ -f "$_f" ] || return 0
    _live=$(awk -v stop="$_stop" '$0 ~ stop { exit } { print }' "$_f")
    # (a) no live claim about how many checks the gate has
    _cnt=$(grep -nEe '[0-9]+ (checks|проверк)' <<<"$_live" || true)
    [ -z "$_cnt" ] ||
        missing+="$(basename "$_f") states a live check count (the run output owns it): ${_cnt%%$'\n'*}"$'\n'
    # (b) any number presented as a THRESHOLD must be one the code actually holds. A TARGET
    # is a different fact and is not compared: /brain-save asks for ~10 lines of
    # `Current state` while the lint fires at 30, and both are true.
    # Case variants written out rather than tolower(): tolower() on Cyrillic depends on the
    # locale, and this file refuses to trust the locale (see the self-test at the top). The
    # first draft matched lowercase only and went green on a mutated line reading
    # "**Порог прозы — 60 строк**" — capitalised, which is how such a sentence usually starts.
    _claimed=$(awk '/([Пп]орог|[Бб]юджет|[Tt]hreshold|[Bb]udget)/ {
            while (match($0, /~?[0-9]+ (lines|строк)/)) {
                s = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", s); print s
                $0 = substr($0, RSTART + RLENGTH)
            }
        }' <<<"$_live" | LC_ALL=C sort -u)
    for _c in $_claimed; do
        grep -qxFe "$_c" <<<"$BUDGETS" ||
            missing+="$(basename "$_f") claims a threshold of $_c lines, which no BUDGET_* holds"$'\n'
    done
}
BUDGETS=$(grep -oE '^BUDGET_[A-Z]+=[0-9]+' "$LIBSH" | cut -d= -f2 | LC_ALL=C sort -u)
[ -n "$BUDGETS" ] || missing+="no BUDGET_* found in lib/brain.sh — the comparison had no input"$'\n'
check_live_docs "$SCRIPT_DIR/README.md"     '^## Changelog'
check_live_docs "$SCRIPT_DIR/README_RU.md"  '^## Changelog'
check_live_docs "$SCRIPT_DIR/WORKFLOW.md"   '^## Changelog'
for _r in "$SCRIPT_DIR"/ВТОРОЙ_МОЗГ_*.md; do
    check_live_docs "$_r" '^## Версионирование системы'
done
# The boundary itself must exist, or the whole check silently reads a file as all-live.
for _f in "$SCRIPT_DIR/README.md" "$SCRIPT_DIR/README_RU.md"; do
    grep -qEe '^## Changelog' "$_f" ||
        missing+="$(basename "$_f") has no '## Changelog' heading — the live/history boundary this check needs"$'\n'
done
if [ -n "$missing" ]; then
    fail "live documentation restates a number the code owns" "$missing"
else
    pass "live docs cite no check count and no threshold the code lacks; changelogs untouched"
fi

# ─── 53. A multibyte character never touches an unbraced expansion ────────────
# `state="$state→x"` reads as the variable `state\xe2` and dies under `set -u`, because
# the leading byte of the multibyte character is taken as part of the NAME. Measured
# 2026-08-18 on Darwin: `catalog` printed 51 of 63 notes with exit 0 — the loop sits on
# the left of a pipe, so the subshell died at the first superseded note, `sort` received
# a truncated list and nothing said so. The standing column, the one thing the catalogue
# adds over `ls`, never rendered at all.
#
# This is NOT the bash 3.2 class of check 14, and reading it as that is how it would
# recur: no construct is missing, the same line parses differently. It needs a UTF-8
# locale (it disappears under `LC_ALL=C`) and a bash that takes the high byte into the
# name. Measured 2026-10-30 on one Darwin machine: /bin/bash 3.2 does, Homebrew bash
# 5.3.20 does not; on Arch (glibc, bash 5) it does not either. So the earlier wording
# here — "3.2 and 5.3 alike, the libc decides" — was refuted by its own premise test;
# which half decides, bash build or libc, the two machines cannot separate. Either way
# the same line is correct under one shell and truncating under another, which is
# exactly the shape the gate exists to catch. Braces cost one character and remove the
# judgement entirely.
missing=""
scanned=0
# Space to tilde is printable ASCII; a tab is legal after an expansion and is spared.
nb_pat='\$[A-Za-z_][A-Za-z0-9_]*[^'"$(printf '\t')"' -~]'
for f in "$SCRIPT_DIR"/*.sh "$SCRIPT_DIR"/lib/*.sh; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    # Comment lines are stripped: this rule is explained in prose that has to quote the
    # broken form, and a comment must never fail — or satisfy — a check about code.
    h=$(LC_ALL=C grep -nEe "$nb_pat" "$f" | grep -vEe '^[0-9]+:[[:space:]]*#' || true)
    [ -n "$h" ] && missing+="$(basename "$f") — a multibyte character abuts an unbraced expansion:"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
done
# Prompt blocks are executed by a session's shell, so they carry the same defect.
for f in "$SCRIPT_DIR"/commands/*.md "$SCRIPT_DIR/SKILL.md"; do
    [ -f "$f" ] || continue
    scanned=$((scanned + 1))
    h=$(exec_blocks "$f" | LC_ALL=C grep -nEe "$nb_pat" || true)
    [ -n "$h" ] && missing+="$(basename "$f") — a multibyte character abuts an unbraced expansion in a prompt block:"$'\n'"$(printf '%s\n' "$h" | sed 's/^/  /')"$'\n'
done
# The premise, verified where it is claimed rather than trusted from a comment: two of
# this project's rationales read as authoritative and were refuted within the hour.
# Every bash on the machine is probed, not only the one PATH finds first. Until 2026-10-30
# the probe ran `bash`, which on the reference Mac is Homebrew's 5.3 — where the parse
# does not reproduce — so the gate confessed "load-bearing on Darwin" while running on
# Darwin, beside a /bin/bash 3.2 that reproduces it. That bash is what a stock macOS
# install runs the package with.
nb_mode=""
nb_tried=""
for nb_bash in "$(command -v bash)" /bin/bash; do
    [ -x "$nb_bash" ] || continue
    case " $nb_tried " in *" $nb_bash "*) continue ;; esac
    nb_tried="${nb_tried:+$nb_tried }$nb_bash"
    nb_probe=$(LC_ALL=en_US.UTF-8 "$nb_bash" -c 'set -u; v=x; printf "%s" "$v'"$(printf '\342\206\222')"'y"' 2>&1)
    [ "$nb_probe" = "x$(printf '\342\206\222')y" ] || nb_mode="${nb_mode:+$nb_mode, }reproduced under $nb_bash"
done
if [ -z "$nb_mode" ]; then
    nb_mode="defensive only — no bash here takes the high byte into the name ($nb_tried)"
    gap "the multibyte name-parse (check 53) — no bash on this machine reproduces it ($nb_tried); the rule is load-bearing where one does, as /bin/bash 3.2 on Darwin"
fi
if [ "$scanned" -eq 0 ]; then
    fail "check 53 opened no files — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a multibyte character abuts an unbraced expansion (truncates silently under set -u)" "$missing"
else
    pass "no multibyte character touches a bare \$var — $nb_mode ($scanned files)"
fi

# ─── 54. A shipped file states no rule the code has retired ───────────────────
# Two rules were dropped by measurement and left standing in files that ship, found
# 2026-08-19 while reviewing 1.8.0 for a tag. Both had the same shape: the file stated
# the retired form as the definition and its replacement further down the same file.
#
#   · the "≥2 [[wikilinks]]" floor (retired 2026-08-04) — SKILL.md line 215 against 344,
#     the chat skill, and the Russian reference. SKILL.md loads on every session, so the
#     contradiction reached every note written since. The way out a session takes is to
#     invent a link, which the graph then reads as evidence that a relation holds.
#   · `stale-project` at 14 days (retired 2026-08-16) — `/brain-init` and the chat skill
#     both write a `_PROJECT.md` and both told its reader the lint fires on a calendar,
#     leaving the `status:` exemption that answers exactly that case unmentioned.
#
# preflight 52 was built for this class and could not see either: it compares live docs
# against the thresholds the code holds, and its file list is the four documentation
# files. A number stated inside a command or a skill was checked by nobody. So this check
# reads what SHIPS — SKILL.md, the commands, the chat skills — and it is anchored to the
# code rather than to a literal: each half first asserts the marker that proves the
# current design is in force, so a green cannot outlive the design it describes.
missing=""
scanned=0
# CLAUDE.md is in scope even though it does not ship: it is loaded IN FULL at the start of
# every session, before the topic is known, which gives a retired rule in it a wider reach
# than one in any shipped file. Measured 2026-08-19 — it prescribed the summed ~60-line
# prose budget for four weeks after the same file retired it, and neither check 52 (four
# documentation files) nor this one (what ships) was looking.
# Scope extended 2026-08-20, and the measurement is why. The release of v1.8.0 required a
# manual pre-tag sweep (the gate-3 decision makes it part of releasing), and it found FOUR
# drifts that no check could see, three of them in the Russian architecture reference: live
# prescriptions of `obsidian move` for renames — a rule retired after that very call
# corrupted 8 places across 6 files with exit 0. This check could not see them because its
# list was "what install.sh ships", and check 52 reads those files only for threshold
# NUMBERS. A doc that instructs a human to do the thing the code forbids is the same defect
# as a prompt that does, one audience over.
#
# Each record is `path<TAB>stop`, where a non-empty stop is the live/history boundary: only
# the text ABOVE it is a claim about now. Below it is a record of what was true then, and
# editing that destroys the only evidence of when something changed — the trap check 52
# documents, hit for real in August when five "stale" numbers turned out to be changelog
# entries and had to be restored with `git checkout`. The boundary is NOT "the first `### v`
# heading": in both READMEs the live sections come BEFORE the changelog.
SHIPPED=""
AUDITED=""
for f in "$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR/CLAUDE.md" "$SCRIPT_DIR"/commands/*.md \
         "$SCRIPT_DIR"/chat-skills/*/SKILL.md; do
    [ -f "$f" ] && { SHIPPED="$SHIPPED$f"$'\n'; AUDITED="$AUDITED$f"$'\t'$'\n'; }
done
for f in "$SCRIPT_DIR/README.md" "$SCRIPT_DIR/README_RU.md" "$SCRIPT_DIR/WORKFLOW.md"; do
    [ -f "$f" ] && AUDITED="$AUDITED$f"$'\t''^## Changelog'$'\n'
done
for f in "$SCRIPT_DIR"/ВТОРОЙ_МОЗГ_*.md; do
    [ -f "$f" ] && AUDITED="$AUDITED$f"$'\t''^## Версионирование системы'$'\n'
done
# (a) The link requirement. Anchor: the lint reports the backlink and the sibling as two
# separate classes and holds no count — if those keys ever go, this half must be rewritten
# rather than left passing.
if ! grep -qF 'wiki-no-backlink' "$LIBSH" || ! grep -qF 'wiki-no-sibling' "$LIBSH"; then
    missing+="  lib/brain.sh no longer reports wiki-no-backlink / wiki-no-sibling — check 54(a) has lost its anchor"$'\n'
fi
# (c) The CLI. Anchor: the rename that replaced it. If `rename` ever leaves lib/, this
#     half is asserting against a rule that no longer exists and must be rewritten.
grep -qFe 'rename <vault>' "$LIBSH" ||
    missing+="  lib/brain.sh no longer offers `rename` — check 54(c) has lost its anchor"$'\n'
# (b) Project freshness. Anchor: the exemption that only the post-2026-08-16 design has.
grep -qF 'scope-note:not-active' "$LIBSH" ||
    missing+="  lib/brain.sh no longer names the not-active exemption — check 54(b) has lost its anchor"$'\n'
# A retired rule is allowed to be NAMED as history — "until 2026-08-16 it fired at 14
# days" is a record of what changed and is the reason the reader can trust the rest. This
# is the trap check 52 documents, hit here on the first run: `brain-lint.md` line 129
# explains the retirement and was reported as committing it. The discriminator is the
# disclaimer on the same line, so a sentence that states the threshold and says it is gone
# passes, and one that merely states it does not.
past='no longer|[Uu]ntil [0-9]{4}|[Uu]ntil v[0-9]|[Дд]о v[0-9]|retired|was replaced|fired at|used to|which retired|больше не|Раньше|Прежн|до 2026'
# The disclaimer is read over a WINDOW, not one line. Prose wraps: CLAUDE.md records the
# retirement of the 14-day threshold across four lines, so a same-line test called the
# record a violation — the second time this check has produced that false positive, and
# exactly the trap check 52 documents. Two lines either side is enough for a wrapped
# sentence and short enough that an unrelated paragraph cannot launder a live claim.
# A pattern reaches awk through `-v`, which interprets escape sequences in the VALUE
# before the regex engine ever sees it — so `\[` arrives as a bare `[`. Written as
# `\[\[`, the link pattern therefore compiled as `[[`, an unterminated bracket
# expression: awk refused it, died on the first record, and this half of the check
# produced nothing on every file for as long as it existed. Measured 2026-08-20 on
# Darwin — 8 files, 8 `nonterminated character class` errors on stderr, `pass` printed.
# Two consequences encoded below: a literal bracket is written as `[[]`, which carries
# no backslash and so cannot be eaten, and awk's refusal is now a RED rather than an
# empty result, because "the pattern did not compile" and "the repo is clean" were
# indistinguishable — this package's headline defect, inside its own gate.
# A fourth argument is a SAME-LINE excuse, and the difference from the windowed one is not
# stylistic. A negation excuses only the sentence it is in: measured 2026-08-20 by the
# negative test for (c), the line «Для frontmatter CLI не использовать» sat two lines below
# a live «используй `obsidian move`» and laundered it — the check went green on the exact
# text removed that morning. History wraps across lines and keeps the window; a negation
# does not.
_retired_hits() {
    awk -v pat="$2" -v past="${3:-$past}" -v line_excuse="${4:-}" '
        { L[NR] = $0 }
        END {
            for (i = 1; i <= NR; i++) {
                if (L[i] !~ pat) continue
                if (line_excuse != "" && L[i] ~ line_excuse) continue
                excused = 0
                for (j = i - 2; j <= i + 2; j++) if (j >= 1 && j <= NR && L[j] ~ past) excused = 1
                if (!excused) print i ": " L[i]
            }
        }' "$1"
}
# A negation is an excuse of its own kind: "never use `obsidian move`" and "Почему не
# `obsidian move`" both NAME the retired call in order to forbid it. Kept separate from
# `past` so it applies only where a prohibition is the point — widening `past` itself would
# let a negated sentence excuse an unrelated live claim two lines away.
# Two excuse sets, applied differently: history (`past`) over a window of ±2 lines, because
# prose wraps; a negation on the SAME LINE only, because a prohibition two lines away is
# about a different sentence. Dropping history cost five false positives on the first run;
# windowing the negation cost a false GREEN on the very text this half was written for.
no_cli="never|Never|[Dd]o not|don't|не использовать|Почему не|не пишет|запрещ"
rd_tmp=$(mktemp -d)
while IFS=$'\t' read -r f stop; do
    [ -n "$f" ] || continue
    scanned=$((scanned + 1))
    # Only the text above the boundary is a claim about now; below it is history.
    src="$f"
    if [ -n "$stop" ]; then
        src="$rd_tmp/live"
        awk -v stop="$stop" '$0 ~ stop { exit } { print }' "$f" > "$src"
        [ -s "$src" ] || missing+="  $(basename "$f"): the live half above '$stop' is empty — the boundary moved or vanished"$'\n'
    fi
    # A floor is a NUMBER attached to the link requirement. "at least one link to a
    # sibling" and "two or more is the target, not a floor" are the current rule and must
    # stay green, so the pattern demands a digit.
    h=$(_retired_hits "$src" '(≥|>=|at least|минимум|не менее)[[:space:]]*[0-9]+[^.]{0,40}(wikilink|[[][[]|ссыл)') ||
        missing+="  awk refused the link-floor pattern on $(basename "$f") — check 54(a) did not run"$'\n'
    [ -n "$h" ] && missing+="  $(basename "$f") states a numeric floor on links:"$'\n'"$(printf '%s\n' "$h" | cut -c1-100 | sed 's/^/      /')"$'\n'
    # A day threshold on `updated:` is the retired freshness rule. Both words on one line:
    # "no movement for 14+ days" is about taskboard items and is a different, live rule.
    # `.*`, and until 2026-09-24 `[^\n]*`, which survived only by luck: `-v` turned it into a
    # bracket holding a real newline — still a valid class, still matching, because a record
    # never contains one. Same meaning, no backslash for `-v` to eat; check 68 forbids one.
    h=$(_retired_hits "$src" 'updated.*[0-9]+[+]?[[:space:]]*(days|дней|дня)') ||
        missing+="  awk refused the freshness pattern on $(basename "$f") — check 54(b) did not run"$'\n'
    [ -n "$h" ] && missing+="  $(basename "$f") gives project freshness a day threshold:"$'\n'"$(printf '%s\n' "$h" | cut -c1-100 | sed 's/^/      /')"$'\n'
    # (c) A mutating Obsidian CLI call, PRESCRIBED rather than forbidden. The CLI stopped
    # writing to the vault in v1.8.0 after one guarded `obsidian move`, verified clean by
    # `git status` right after, corrupted 8 places across 6 files from the GUI cache —
    # exit 0, damage arriving after the verification. Measured 2026-08-20: the Russian
    # reference still prescribed it in three live places, and nothing was looking.
    # The pattern matches a PRESCRIPTION, not a mention: «используй `obsidian move`», or the
    # command with an argument (`obsidian move path=…`), which is how it appears in a table
    # of capabilities. Matching every mention produced five false positives on the first
    # run — every one of them a sentence naming the call in order to forbid it or to record
    # what it once did, which is exactly the text a reader needs.
    h=$(_retired_hits "$src" '(используй|Используй|use |through|через)[^.]{0,60}obsidian (move|property:set)|obsidian (move|property:set) [a-z]+=' "$past" "$no_cli") ||
        missing+="  awk refused the CLI pattern on $(basename "$f") — check 54(c) did not run"$'\n'
    [ -n "$h" ] && missing+="  $(basename "$f") prescribes a mutating Obsidian CLI call:"$'\n'"$(printf '%s\n' "$h" | cut -c1-100 | sed 's/^/      /')"$'\n'
done <<EOF
$AUDITED
EOF
rm -rf "$rd_tmp"
if [ "$scanned" -eq 0 ]; then
    fail "check 54 opened no shipped file — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a shipped file states a rule the code retired" "$missing"
else
    pass "no shipped file states a retired rule (link floor, freshness, mutating CLI — $scanned files)"
fi

# ─── 62. A declared system version is the one this repo would install ────────
# The class that has now shipped twice: the chat skill carried "System version: v1.5.0" at
# the v1.7.0 tag, and "System version: v1.7.0" at the v1.8.0 tag — caught both times by a
# person reading the file during the pre-tag sweep, never by a check. It is not a retired
# RULE, so check 54 does not look for it even in the files it reads; it is a literal that
# ages silently while every sentence around it stays true.
#
# A version NAMED AS HISTORY is left alone — "Until v1.7.0 this template carried a
# hardcoded brain-version" is a record — which is why the same `past` disclaimer applies,
# same line only: a declaration is one line, and a record two lines away is about
# something else.
cur_ver=$(git -C "$SCRIPT_DIR" describe --tags 2>/dev/null | grep -oEe '^v[0-9]+\.[0-9]+\.[0-9]+')
missing=""
n_ver=0
if [ -z "$cur_ver" ]; then
    fail "check 62 could not read a version from git describe — empty input, not a clean repo"
else
    while IFS= read -r rec; do
        [ -n "$rec" ] || continue
        vf=${rec%%:*}; vrest=${rec#*:}; vln=${vrest%%:*}; vline=${vrest#*:}
        # A record of what a version once was, not a claim about now.
        grep -qEe "$past" <<<"$vline" && continue
        n_ver=$((n_ver + 1))
        vv=$(grep -oEe '[0-9]+\.[0-9]+\.[0-9]+' <<<"$vline" | head -1)
        [ "v$vv" = "$cur_ver" ] ||
            missing+="  $(basename "$vf"):$vln declares $vv, but this repo installs $cur_ver"$'\n'
    done <<EOF
$(while IFS=$'\t' read -r vf _; do [ -n "$vf" ] || continue
    grep -nEe '(System version|brain-version)[[:space:]]*:[[:space:]]*"?v?[0-9]+\.[0-9]+\.[0-9]+' "$vf" |
        sed "s|^|$vf:|"
  done <<EOF2
$AUDITED
EOF2
)
EOF
    if [ "$n_ver" -eq 0 ]; then
        fail "check 62 found no declared version anywhere — the chat skill stamps one, so this is a broken extraction"
    elif [ -n "$missing" ]; then
        fail "a shipped file declares a version this repo does not install" "$missing"
    else
        pass "every declared version is $cur_ver ($n_ver declarations)"
    fi
fi

# ─── 55. A Russian matched section is never named alone in a shipped file ─────
# Check 37 says a NEW file writes a matched name in English, and reads headings inside
# fenced blocks — templates. It cannot see the two places this actually broke:
#
#   · `/brain-save` Step 3 carried the PROSE heading `### Последняя сессия` with "create
#     it if it does not exist yet". That is the step which runs on every save, so a
#     project created in English lost the English heading at its first save. Measured on
#     `dev-producer` (created 2026-08-18): the creating commit has `## Last session`,
#     commit c961406 the same day has `## Последняя сессия`.
#   · the chat skill's template was outside check 37's file list entirely.
#
# The assertion is one-directional on purpose: naming a Russian matched section obliges
# the file to name its English counterpart, and not the reverse. English alone is the
# target for a new file, so requiring the pair both ways would forbid the very thing the
# rule asks for. `lib/` is not in scope — check 33 already governs it, and there the
# pairing must hold in both directions because it matches an existing vault.
missing=""
scanned=0
while IFS= read -r f; do
    [ -n "$f" ] || continue
    scanned=$((scanned + 1))
    for pair in 'Статус|Current state' 'Последняя сессия|Last session' \
                'В работе|In progress' 'Завершено|Done' 'Бэклог|Backlog'; do
        ru="${pair%%|*}"; en="${pair##*|}"
        grep -qF "$ru" "$f" || continue
        grep -qF "$en" "$f" ||
            missing+="  $(basename "$(dirname "$f")")/$(basename "$f") names \"$ru\" and never \"$en\""$'\n'
    done
done <<EOF
$SHIPPED
EOF
# And the template scan of check 37, extended to the file list it never had.
for f in "$SCRIPT_DIR"/chat-skills/*/SKILL.md; do
    [ -f "$f" ] || continue
    h=$(awk '
        /^[[:space:]]*```/ { inb = !inb; next }
        inb && /^#{2,3} +(Статус|Последняя сессия|В работе|Завершено|Бэклог)/ {
            print FNR ": " $0 }
    ' "$f")
    [ -n "$h" ] && missing+="  $(basename "$(dirname "$f")")/$(basename "$f") writes a matched section in Russian INSIDE a template:"$'\n'"$(printf '%s\n' "$h" | sed 's/^/      /')"$'\n'
done
if [ "$scanned" -eq 0 ]; then
    fail "check 55 opened no shipped file — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a shipped file names a matched section in one spelling only" "$missing"
else
    pass "every Russian matched section is paired with its English name ($scanned files)"
fi

# ─── 56. The reference documents every subcommand, and the list is derived ────
# `lib/brain.sh` went from 7 subcommands to 17 across the 1.8.0 cycle and the table in
# the Russian reference — the only place a reader can find them — was never extended.
# The ten missing were the visible face of the release: catalog, save-report,
# connections-add, prose-budget, claude-md-audit, local-conventions, vault-language,
# backfill-dates, sweep-closed, lint-collect.
#
# The enumeration is DERIVED from the usage text rather than written out here, which is
# this repo's standing preference for a rule that spans files: the eighteenth subcommand
# is caught by the check that already exists, with nobody remembering to extend a list.
# Derived from the DISPATCHER, not from the usage text — because the usage text is itself
# a document and can be incomplete. Measured 2026-08-19, the day after this check was
# written: `rename` is dispatched, is named by SKILL.md as the ONLY sanctioned way to move
# a wiki note, and appears in the usage output zero times — so a check reading the usage
# could not see it, and neither could a session running the script with no arguments. The
# usage is now compared against the same derived list, so the two documents are checked
# against the code rather than against each other.
# The whole dispatcher region, not the branches that happen to say `shift;` on the same
# line — that first draft silently dropped `vault-name`, `version` and `archive`, which is
# the same undercount, one level down, as reading the usage text. The region is bounded by
# its own `case`/`esac`, so an inner case (catalog's `--project`) cannot leak in.
subs=$(awk '/^case "\$\{1:-\}"/ { d = 1; next } d && /^esac/ { exit } d' "$LIBSH" |
    sed -nE 's/^[[:space:]]+([a-z][a-z-]+)\).*/\1/p' | LC_ALL=C sort -u)
usage=$(bash "$LIBSH" 2>&1 | grep -oE '^  [a-z][a-z-]+' | sed 's/^  //' | LC_ALL=C sort -u)
for sub in $subs; do
    grep -qxFe "$sub" <<<"$usage" ||
        missing_usage="${missing_usage:-}  brain.sh dispatches \`$sub\` and its usage text never names it"$'\n'
done
# The same obligation one level down, and the level where it had already failed: a FLAG the
# code accepts must be named where a reader looks. `--scope` was dispatched by `lint-diff`
# from the day it was written and appeared in the usage output zero times, so the only
# document a session can reach described a command narrower than the one it was running.
# This check saw nothing, because it asks whether the SUBCOMMAND is named — presence of the
# name, never fidelity of the description, which is the gap this Block records three times.
# Derived from the branches themselves, so the next flag is caught here rather than by
# somebody remembering to extend a list.
usage_txt=$(bash "$LIBSH" 2>&1)
flags=$(grep -oE '^[[:space:]]+--[a-z][a-z-]*\)' "$LIBSH" |
        sed -E 's/^[[:space:]]+//; s/\)$//' | LC_ALL=C sort -u)
if [ -z "$flags" ]; then
    fail "check 56 read no flag from lib/brain.sh — empty input, not a clean repo"
fi
for fl in $flags; do
    grep -qFe "$fl" <<<"$usage_txt" ||
        missing_usage="${missing_usage:-}  brain.sh accepts \`$fl\` and its usage text never names it"$'\n'
done
usage="$subs"
missing=""
n_sub=0
if [ -z "$usage" ]; then
    fail "check 56 read no subcommand from the brain.sh dispatcher — empty input, not a clean repo"
else
    for _r in "$SCRIPT_DIR"/ВТОРОЙ_МОЗГ_*.md; do
        [ -f "$_r" ] || continue
        for sub in $usage; do
            n_sub=$((n_sub + 1))
            grep -qF "\`$sub" "$_r" ||
                missing+="  $(basename "$_r") does not document \`$sub\`"$'\n'
        done
    done
    missing="${missing_usage:-}$missing"
    if [ "$n_sub" -eq 0 ]; then
        fail "check 56 found no architecture reference to compare against"
    elif [ -n "$missing" ]; then
        fail "a subcommand exists in the code and nowhere in the reference" "$missing"
    else
        pass "the reference documents every subcommand brain.sh names ($n_sub compared)"
    fi
fi

# ─── 57. Every finding key the collector emits is documented where it is read ──
# The key table in /brain-lint is the only place a session learns what a finding is worth
# and what to do about it — a key printed by the collector and absent from the table
# arrives with no instructions at all. Measured 2026-08-19: `missing-updated`,
# `project-missing`, `retelling-no-source` and `scope-note:lifecycle-docs` were emitted and
# undocumented, the last one being the output of a mechanism SKILL.md devotes a section to.
#
# Derived from the emitters, so the twenty-third key is caught by this check rather than by
# someone remembering to extend a list. A combined row is legitimate — `decision-schema/
# -ref/-legacy` documents three keys in one line — so the suffix form counts as coverage.
keys=$(awk '/^lint_collect\(\)/,/^}/' "$LIBSH" |
    grep -oE "printf '[a-z-]+:" | sed "s/printf '//; s/:$//" | LC_ALL=C sort -u)
scopes=$(awk '/^lint_collect\(\)/,/^}/' "$LIBSH" | grep -oE 'scope-note:[a-z-]+' | LC_ALL=C sort -u)
LINTMD="$SCRIPT_DIR/commands/brain-lint.md"
missing=""
n_keys=0
if [ -z "$keys" ] || [ ! -f "$LINTMD" ]; then
    fail "check 57 read no finding key, or no /brain-lint command — empty input, not a clean repo"
else
    for k in $keys $scopes; do
        [ "$k" = "scope-note" ] && continue    # covered by its two concrete forms below
        n_keys=$((n_keys + 1))
        if grep -qF "$k" "$LINTMD"; then continue; fi
        # A combined row documents several keys by their differing tails.
        if grep -qF "/-${k#*-}" "$LINTMD"; then continue; fi
        missing+="  lint-collect emits \`$k\` and the key table never names it"$'\n'
    done
    if [ -n "$missing" ]; then
        fail "a finding key exists in the code and nowhere in the command that reads it" "$missing"
    else
        pass "every finding key the collector emits is documented in /brain-lint ($n_keys keys)"
    fi
fi

# ─── 58. A scoped lint compares and seals only its own scope ──────────────────
# The baseline is ONE file for the whole vault; /brain-lint is scoped to a project by
# default. Until 2026-08-19 the two met without a scope, so a project run reported every
# other project's finding as GONE — which the report glosses as "fixed, confirm it was
# deliberate" — and a --seal then erased them from a file committed to the vault and read
# on every machine, after which the next full run called them NEW. The command produced,
# by its documented default, the fabricated delta it exists to expose.
# Behavioural: the four properties are RUN, because "the flag is mentioned" is exactly the
# presence-not-behaviour trap that nine checks fell into the same day.
sc=$(mktemp -d)
missing=""
printf 'wiki-no-links:demo\t1 notes\nstale-draft:demo/wiki/x\t20 days\ncurrent-state:_arch/dimarch\t35 lines\ntaskboard-inprogress:other\t99 open\n' > "$sc/base.txt"
sc_out=$(printf 'wiki-no-links:demo\t1 notes\n' | bash "$LIBSH" lint-diff "$sc/base.txt" --scope demo 2>&1)
grep -qF 'current-state:_arch/dimarch' <<<"$sc_out" &&
    missing+="  a scoped diff reported another project's finding as GONE"$'\n'
grep -qF 'stale-draft:demo/wiki/x' <<<"$sc_out" ||
    missing+="  a scoped diff missed a GONE inside its own scope (a path key under the project)"$'\n'
# Sealing preserves what it did not compare.
printf 'wiki-no-links:demo\t1 notes\n' | bash "$LIBSH" lint-diff "$sc/base.txt" --scope demo --seal >/dev/null 2>&1
for k in current-state:_arch/dimarch taskboard-inprogress:other; do
    grep -qF "$k" "$sc/base.txt" ||
        missing+="  --seal on a scoped run dropped the out-of-scope key $k from the baseline"$'\n'
done
grep -qF 'stale-draft:demo/wiki/x' "$sc/base.txt" &&
    missing+="  --seal on a scoped run kept an in-scope key the run no longer reports"$'\n'
# An out-of-scope finding produced by a scoped run is named, never silently counted NEW.
sc_out=$(printf 'wiki-no-links:demo\t1 notes\nambiguous-link:someothername\t3\n' |
    bash "$LIBSH" lint-diff "$sc/base.txt" --scope demo 2>&1)
grep -qF 'outside the scope' <<<"$sc_out" ||
    missing+="  a finding outside the scope was not named as reported-but-not-compared"$'\n'
grep -qEe '\+ ambiguous-link' <<<"$sc_out" &&
    missing+="  a finding outside the scope was counted as NEW against a baseline that never held it"$'\n'
# ── The seal carries the BASELINE's out-of-scope line, never the CURRENT one ──
# Added 2026-08-26, because everything above was green while `--seal` wrote `$cur_out` —
# the out-of-scope findings the same run had just printed as "reported but not compared" —
# straight into the shared baseline. Two consequences, and the second is the expensive one:
# the file grew a second line for any key whose detail had moved (the live vault carried
# two `scope-note:lifecycle-docs` lines, and `cut_keys` runs `sort -u`, so the comparison
# stayed correct while the file rotted), and project B's CURRENT state was sealed as known
# debt by a run scoped to project A, which is how B's regression becomes invisible on every
# machine. The fixtures above could not see it: their sealed run carried no out-of-scope
# finding at all, so the offending path never executed.
printf 'wiki-no-links:demo\t1 notes\ntaskboard-inprogress:other\t10 open\n' > "$sc/base2.txt"
printf 'wiki-no-links:demo\t2 notes\ntaskboard-inprogress:other\t99 open\n' |
    bash "$LIBSH" lint-diff "$sc/base2.txt" --scope demo --seal >/dev/null 2>&1
grep -qF 'taskboard-inprogress:other	10 open' "$sc/base2.txt" ||
    missing+="  --seal on a scoped run did not carry the out-of-scope line in the BASELINE's edition"$'\n'
grep -qF 'taskboard-inprogress:other	99 open' "$sc/base2.txt" &&
    missing+="  --seal on a scoped run wrote an out-of-scope finding it had reported as not compared"$'\n'
sc_dups=$(cut -f1 "$sc/base2.txt" | LC_ALL=C sort | uniq -d)
[ -n "$sc_dups" ] &&
    missing+="  --seal on a scoped run left duplicate keys in the baseline: $sc_dups"$'\n'
# A baseline that already holds a key twice cannot be compared, and saying so is the only
# honest answer: `sort -u` inside the comparison hides the duplicate, so nothing downstream
# would ever report it. Checked on BOTH inputs — only stdin was checked until this date,
# and stdin is not the input that goes bad on its own.
printf 'wiki-no-links:demo\t1 notes\nwiki-no-links:demo\t9 notes\n' > "$sc/dup.txt"
if printf 'wiki-no-links:demo\t1 notes\n' | bash "$LIBSH" lint-diff "$sc/dup.txt" >/dev/null 2>&1; then
    missing+="  lint-diff accepted a baseline holding the same key twice"$'\n'
fi
rm -rf "$sc"
# And the command must actually pass the flag on its project run, in an executable block.
lint_exec=$(exec_blocks "$SCRIPT_DIR/commands/brain-lint.md")
if ! grep -qF -- '--scope' <<<"$lint_exec"; then
    missing+="  /brain-lint never passes --scope, so its default run diffs against the whole vault"$'\n'
fi
# Step 5 re-collects: a snapshot from Step 1 predates the fixing done in Steps 3-4, so
# sealing it writes findings back that this very run repaired.
s5=$(awk '/^## Step 5/ { s = 1 } s' "$SCRIPT_DIR/commands/brain-lint.md")
grep -qF 'lint-collect' <<<"$s5" ||
    missing+="  /brain-lint Step 5 diffs the Step 1 snapshot without re-collecting after the fixes"$'\n'
if [ -n "$missing" ]; then
    fail "a scoped lint can still corrupt the shared baseline" "$missing"
else
    pass "a scoped lint compares and seals only its own scope, and Step 5 re-collects"
fi

# ─── 59. A shipped file invokes no tool that a target machine may lack ────────
# "No external dependencies: whatever install.sh ships must run with nothing the user has
# to install first" has been rule one of this Block since v1.0 and had no check. It is not
# theoretical: measured 2026-08-19, `timeout` — GNU coreutils, absent from stock macOS —
# was invoked bare in three places, so `vault-sync` never ran `git pull` on such a machine
# and reported "remote unreachable" forever. One of the two declared target platforms, and
# every stranger who installs the package.
#
# The list is what the two targets DIFFER on, not a general inventory of the userland: a
# generic first-word extractor drowns in variables, awk internals and prose, and a check
# nobody can read is a check nobody maintains. Adding a tool here is deliberate, and so is
# adding one to the code — which is the point.
#
# A tool is allowed when the same file reaches it through a guard: `command -v <tool>`,
# which is how `_timeout` picks between coreutils, Homebrew's gtimeout and a shell
# watchdog. Guarded means "the absence is handled", which is the actual requirement.
NOT_EVERYWHERE='timeout|gtimeout|realpath|shuf|tac|sponge|jq|rg|fd|wget|nproc|flock|stdbuf|truncate|md5sum|sha1sum|sha256sum|gsed|gawk|gdate|gstat|gfind|lsb_release|readlink -f|xargs -r|python3|python'
missing=""
n_dep=0
for f in "$SCRIPT_DIR/lib/brain.sh" "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/update.sh" \
         "$SCRIPT_DIR/SKILL.md" "$SCRIPT_DIR"/commands/*.md; do
    [ -f "$f" ] || continue
    n_dep=$((n_dep + 1))
    case "$f" in
        *.md) body=$(exec_blocks "$f") ;;
        *)    body=$(grep -vE '^[[:space:]]*#' "$f") ;;
    esac
    # The guard is per INVOCATION, within a window, not per file. The first draft asked
    # whether the file contained `command -v <tool>` anywhere — so the moment `_timeout`
    # existed, a bare `timeout` anywhere else in the same file was excused, and the
    # negative test (restoring exactly the call that caused the incident) stayed green.
    # A guard excuses the branches it selects between, which sit within a line or two of
    # it; anything further away is an unguarded call wearing the wrapper as an alibi.
    h=$(awk -v pat="$NOT_EVERYWHERE" '
        { L[NR] = $0 }
        END {
            split(pat, tools, "|")
            for (i = 1; i <= NR; i++) {
                for (t in tools) {
                    tool = tools[t]
                    # COMMAND POSITION only: after a separator, and followed by an
                    # argument. Matching the bare word reported the usage text ("every
                    # call is under timeout.") and a message string ("(timeout?)") — prose
                    # about a tool is not an invocation of it, and a check that cannot tell
                    # them apart gets switched off by whoever reads it next.
                    if (L[i] !~ "(^|[|;&`]|\\$\\()[[:space:]]*" tool "[[:space:]]+[-A-Za-z0-9_\"'"'"'$/]") continue
                    guarded = 0
                    for (j = i - 3; j <= i; j++)
                        if (j >= 1 && index(L[j], "command -v " tool) > 0) guarded = 1
                    if (!guarded) print tool " at line " i ": " L[i]
                }
            }
        }' <<<"$body")
    [ -n "$h" ] && missing+="  $(basename "$f"):"$'\n'"$(printf '%s\n' "$h" | cut -c1-110 | sed 's/^/      /')"$'\n'
done
if [ "$n_dep" -eq 0 ]; then
    fail "check 59 opened no shipped file — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a shipped file needs a tool the user may have to install" "$missing"
else
    pass "no shipped file invokes an unguarded non-universal tool ($n_dep files)"
fi

# ─── 60. Three rules that were prose only, in a Block that forbids prose only ─
# Found 2026-08-19 by auditing the rulebook against the gate in both directions. Each is
# checkable, and each was checked by nobody.
missing=""
# (a) Semver, adopted 2026-07-20. Tags before it are under the older coarse scheme and are
# explicitly not retro-fitted, so the assertion starts there rather than at the first tag.
n_tags=0
for t in $(git -C "$SCRIPT_DIR" tag 2>/dev/null); do
    tday=$(git -C "$SCRIPT_DIR" log -1 --format=%cI "$t" 2>/dev/null); tday=${tday%%T*}
    [ -n "$tday" ] || continue
    [ "$tday" \< "2026-07-20" ] && continue
    n_tags=$((n_tags + 1))
    case "$t" in
        v[0-9]*.[0-9]*.[0-9]*) : ;;
        *) missing+="  tag $t ($tday) is not MAJOR.MINOR.PATCH, and semver was adopted 2026-07-20"$'\n' ;;
    esac
done
# (b) "The newer note wins" — adopted from nf-content 2026-08-17 because we had nothing at
# all for a conflict nobody had noticed yet. Three of that borrowing's four mechanisms got
# a check (47, 48, 49); this one, living in a single sentence of a shipped file, got none.
grep -qFe 'the fresher record' "$SCRIPT_DIR/SKILL.md" ||
    grep -qFe 'newer' "$SCRIPT_DIR/SKILL.md" ||
    missing+="  SKILL.md no longer states which note wins when two disagree"$'\n'
# (c) Gates 2 and 3 are measurable and now measured — by `release-check`, deliberately not
# by this script (a repo-only gate must run where no vault exists). The rule has to NAME
# the command, or the measurement is available and unused, which is how gate 3 came to be
# declared closed on 2026-08-18 by the session that wrote the code it was judging.
grep -qFe 'release-check' "$SCRIPT_DIR/CLAUDE.md" ||
    missing+="  the release rule does not name \`brain.sh release-check\`, so gates 2 and 3 stay a protocol"$'\n'
# (d) The MINOR/PATCH line itself, narrowed 2026-08-26: the bump follows what the installed
# package can newly DO, not how much changed. The rule it replaces made a fix session a
# MINOR by construction, because this Block requires a machine check for every rule it
# states and rules are written after defects. Measured that day over every commit since
# v1.6.0: of the 40 commits that add a check, 21 are not `feat` (12 `fix`, 4 `docs`,
# 4 `test`, 1 `refactor`). And on releases, which is where it had already gone wrong —
# `v1.4.3->v1.5.0` and `v1.5.0->v1.6.0` add ZERO named surface while `v1.6.0->v1.7.0` adds
# 7 and `v1.7.0->v1.8.0` adds 18, matching the changelog read by hand: the first two MINORs
# are fix lists. (Caveat kept honest: `lib/brain.sh` did not exist before v1.7.0, so for the
# early pairs the detector's zero rests on no new command file either, with the changelog as
# the primary evidence.)
#
# A "named surface" is what someone asks for by name: a new subcommand in the dispatcher, a
# new command file, a new flag. Deliberately NOT counted: a new check, a new rule, a changed
# report line — a fix that restores a stated property usually changes output, which is how
# you can tell it worked.
SV_NARROWED="2026-08-26"
sv_surface() {
    sv_a=$(git -C "$SCRIPT_DIR" diff --unified=0 "$1".."$2" -- lib/brain.sh 2>/dev/null |
           grep -cE '^\+[[:space:]]*[a-z][a-z-]*\)[[:space:]]+shift' || true)
    sv_b=$(git -C "$SCRIPT_DIR" diff --name-status --diff-filter=A "$1".."$2" -- commands 2>/dev/null |
           grep -c . || true)
    sv_c=$(git -C "$SCRIPT_DIR" diff --unified=0 "$1".."$2" -- lib/brain.sh 2>/dev/null |
           grep -cE '^\+[[:space:]]*--[a-z][a-z-]*\)' || true)
    printf '%s' "$((sv_a + sv_b + sv_c))"
}
sv_prev=""
sv_judged=0
for t in $(git -C "$SCRIPT_DIR" tag --sort=v:refname 2>/dev/null); do
    tday=$(git -C "$SCRIPT_DIR" log -1 --format=%cI "$t" 2>/dev/null); tday=${tday%%T*}
    [ -n "$tday" ] || continue
    case "$t" in v[0-9]*.[0-9]*.[0-9]*) : ;; *) sv_prev="$t"; continue ;; esac
    if [ -n "$sv_prev" ] && ! [ "$tday" \< "$SV_NARROWED" ]; then
        IFS='.' read -r sv_x sv_y sv_z <<<"${t#v}"
        IFS='.' read -r sv_px sv_py sv_pz <<<"${sv_prev#v}"
        : "${sv_z:=0}" "${sv_pz:=0}"
        sv_n=$(sv_surface "$sv_prev" "$t")
        if [ "$sv_x" = "$sv_px" ] && [ "$sv_y" != "$sv_py" ]; then
            sv_judged=$((sv_judged + 1))
            [ "$sv_n" -gt 0 ] ||
                missing+="  $sv_prev -> $t is a MINOR bump adding no command, flag or template — that is a PATCH"$'\n'
        elif [ "$sv_x" = "$sv_px" ] && [ "$sv_y" = "$sv_py" ]; then
            sv_judged=$((sv_judged + 1))
            [ "$sv_n" -eq 0 ] ||
                missing+="  $sv_prev -> $t is a PATCH bump shipping $sv_n named surface(s) — that is a MINOR"$'\n'
        fi
    fi
    sv_prev="$t"
done
if [ "$sv_judged" -eq 0 ]; then
    gap "whether a bump matches what the package can newly do (check 60d) — no tag has been cut since the rule was narrowed on $SV_NARROWED, so the assertion has had nothing to judge"
fi
if [ "$n_tags" -eq 0 ]; then
    fail "check 60 found no tag dated after semver was adopted — empty input, not a clean repo"
elif [ -n "$missing" ]; then
    fail "a rule of the Block has no machine check, or lost the one it had" "$missing"
else
    pass "semver holds for $n_tags tags, the conflict rule is stated, the release rule names its command"
fi

# ─── 61. release-check answers gates 2 and 3, and answers them honestly ───────
# Added the same day as the command, because `--mutate` immediately named it: reducing
# `release_check` to `return 0` turned nothing red. The rule NAMES the command (check 60)
# and nothing ran it — a measurement available and unexercised, which is the exact shape of
# the miss it was written to prevent: on 2026-08-18 gate 3 was declared closed by the
# session that wrote the code, because nothing looked.
#
# Both outcomes are run on fixtures. The one that matters is the negative: a vault with no
# session log on this code must NOT read as a pass, or the command becomes a rubber stamp.
rc_tmp=$(mktemp -d)
missing=""
# The code under judgement is the INSTALLED copy, so the fixture supplies one. Without it
# this check would measure whether the developer had run update.sh — a verdict about the
# machine wearing the shape of a verdict about the soak. Building it from the repo also
# makes "installed == this code" true by construction, which is the precondition every
# gate-3 assertion below depends on.
rc_home="$rc_tmp/home"
mkdir -p "$rc_home/.claude/skills/second-brain/lib" "$rc_home/.claude/commands"
cp "$SCRIPT_DIR/SKILL.md" "$rc_home/.claude/skills/second-brain/SKILL.md"
cp "$LIBSH" "$rc_home/.claude/skills/second-brain/lib/brain.sh"
cp "$SCRIPT_DIR"/commands/*.md "$rc_home/.claude/commands/"
printf 'v9.9.9\n' > "$rc_home/.claude/skills/second-brain/lib/VERSION"

# One vault per outcome; only the session logs differ.
rc_vault() {                      # $1 dir, $2 project name, $3 log basename or ""
    mkdir -p "$rc_tmp/$1/00-system" "$rc_tmp/$1/$2/sessions" "$rc_tmp/$1/$2/wiki"
    printf -- '# Index\n\n## Projects\n- [[%s/_PROJECT|%s]] — x, code, active\n' "$2" "$2" \
        > "$rc_tmp/$1/00-system/index.md"
    printf -- '---\nproject: %s\nupdated: %s\nstatus: active\nbrain-version: "v9.9.9"\n---\n## Current state\nx\n' \
        "$2" "$PF_ANCIENT" > "$rc_tmp/$1/$2/_PROJECT.md"
    : > "$rc_tmp/$1/00-system/lint-baseline.txt"
    [ -n "${3:-}" ] && printf -- '---\nproject: %s\n---\n# Session\n' "$2" > "$rc_tmp/$1/$2/sessions/$3"
    return 0
}
rc_run() { (cd "$SCRIPT_DIR" && HOME="$rc_home" bash "$LIBSH" release-check "$rc_tmp/$1" 2>&1); }

# (a) No session log at all — the plain unmet gate.
rc_vault nolog proj ""
rc_out=$(rc_run nolog); rc_rc=$?
grep -qEe '^gate 3[[:space:]]+MISSING' <<<"$rc_out" ||
    missing+="  a vault with no session log on this version did not fail gate 3: ${rc_out:-<no output>}"$'\n'
[ "$rc_rc" -eq 2 ] ||
    missing+="  gate 3 unmet returned $rc_rc, and the contract says 2"$'\n'

# (b) A log exists, but only in the package's OWN project. That is the session that wrote
# the code: the project is decided by the repository being worked in, so the author saves
# here by construction. Measured 2026-08-18 — `b9e18a3` at 11:03:04 and this project's
# `2026-08-18_1111_session.md` eight minutes later, the very session that declared the gate
# closed on its own code. Comparing timestamps alone passes it; only the project separates
# them, which is why this fixture exists rather than a later-timestamp one.
rc_vault ownonly "$(basename "$SCRIPT_DIR")" "${PF_FUTURE}_1200_session.md"
rc_out=$(rc_run ownonly)
grep -qEe '^gate 3[[:space:]]+MISSING' <<<"$rc_out" ||
    missing+="  a session in the package's own project was accepted as a witness: ${rc_out:-<no output>}"$'\n'

# (c) A log in ANOTHER project, later than the last shipping commit — the gate closes.
rc_vault foreign proj "${PF_FUTURE}_1200_session.md"
rc_out=$(rc_run foreign)
grep -qEe '^gate 3[[:space:]]+ok' <<<"$rc_out" ||
    missing+="  a foreign session on this version did not close gate 3: ${rc_out:-<no output>}"$'\n'

# (d) The identity of the code comes from the installed paths, not from HEAD. A commit that
# touches only `preflight.sh` or `CLAUDE.md` installs nothing, so it must not reset the
# soak. Measured 2026-08-26: HEAD read `v1.8.0-2-g4319071` two non-shipping commits past the
# tag, gate 3 said MISSING, and three foreign projects had been using that code since 08-19.
# A false red in the release gate is worse than none — it teaches the reader to skim it.
# The assertion is the ordering itself: a stamp that names HEAD cannot match any project.
rc_out_head=$(cd "$SCRIPT_DIR" && git describe --tags --always 2>/dev/null)
grep -qF "$rc_out_head" <<<"$rc_out" &&
    missing+="  gate 3 names HEAD ($rc_out_head), so a non-shipping commit renames the code under test"$'\n'

# (e) "The installed copy is not this code" is a different fact from "nobody used it", and
# only the second is a red. Saying MISSING for the first draws a verdict about the soak
# from a fact about the machine.
printf 'not this code\n' >> "$rc_home/.claude/skills/second-brain/lib/brain.sh"
rc_out=$(rc_run foreign)
grep -qEe '^gate 3[[:space:]]+ANSWER' <<<"$rc_out" ||
    missing+="  a stale install did not get its own verdict: ${rc_out:-<no output>}"$'\n'
grep -qEe '^gate 3[[:space:]]+MISSING' <<<"$rc_out" &&
    missing+="  a stale install was reported as an unmet soak"$'\n'

# (f) Run from a copy with no git history beside it — the installed one is exactly that —
# gate 3 cannot date the code, and the line must say where to run it instead. Found
# 2026-11-17: the refusal named no copy, so from ~/.claude it read as an unmet soak.
mkdir -p "$rc_tmp/copy/lib" && cp "$LIBSH" "$rc_tmp/copy/lib/brain.sh"
rc_out_copy=$(HOME="$rc_home" bash "$rc_tmp/copy/lib/brain.sh" release-check "$rc_tmp/foreign" 2>&1); rc_rc=$?
rc_line=$(grep -Ee '^gate 3[[:space:]]+MISSING' <<<"$rc_out_copy")
grep -qFe "$rc_tmp/copy/lib" <<<"$rc_line" ||
    missing+="  run from a copy with no git history, gate 3 does not name the copy that ran: ${rc_line:-<no gate 3 line>}"$'\n'
grep -qFe 'lib/brain.sh release-check' <<<"$rc_line" ||
    missing+="  run from a copy with no git history, gate 3 does not say where to run it instead"$'\n'
[ "$rc_rc" -eq 2 ] ||
    missing+="  gate 3 from a copy with no git history returned $rc_rc, and the contract says 2"$'\n'

# (g) …and the opposite: a checkout whose `.git` is a FILE — a `git worktree`, a submodule —
# HAS its history. Testing `-d` called it a copy with none, so gate 3 was red from every
# worktree; found 2026-12-07 when this very check was run from one. A clone whose git
# directory is moved out and pointed at by a gitfile is that shape, without touching
# this repository's own worktree list.
if git clone -q "$SCRIPT_DIR" "$rc_tmp/gitfile" 2>/dev/null &&
   cp "$LIBSH" "$rc_tmp/gitfile/lib/brain.sh" &&
   mv "$rc_tmp/gitfile/.git" "$rc_tmp/gitfile.git" &&
   printf 'gitdir: %s\n' "$rc_tmp/gitfile.git" > "$rc_tmp/gitfile/.git"; then
    rc_out_gf=$(cd "$rc_tmp/gitfile" && HOME="$rc_home" bash lib/brain.sh release-check "$rc_tmp/foreign" 2>&1)
    grep -qFe 'no git history beside it' <<<"$rc_out_gf" &&
        missing+="  a checkout whose .git is a file (a worktree) was taken for a copy with no history"$'\n'
    grep -qEe '^gate 3[[:space:]]' <<<"$rc_out_gf" ||
        missing+="  from a gitfile checkout gate 3 printed no verdict: ${rc_out_gf:-<no output>}"$'\n'
else
    missing+="  could not build the gitfile fixture — empty input, not a pass"$'\n'
fi

# It must also refuse what it cannot read, rather than passing over it.
bash "$LIBSH" release-check "$rc_tmp/does-not-exist" >/dev/null 2>&1
[ $? -eq 1 ] || missing+="  release-check did not return 1 for a vault it cannot read"$'\n'
# And gate 2 must actually run the lint rather than assert it.
grep -qEe '^gate 2[[:space:]]+(ok|ANSWER|MISSING)' <<<"$rc_out" ||
    missing+="  gate 2 produced no verdict at all"$'\n'
# Gate 2 must ask about a finding that GREW, not only about one that appeared: a key that
# stays put while its number doubles was invisible to the delta until 2026-08-26.
grep -qF 'WORSE' <<<"$(sed -n '/gate 2/p' <<<"$rc_out")" ||
    grep -qF 'WORSE' "$LIBSH" ||
    missing+="  gate 2 reads NEW only, so a finding that kept its key and grew passes unasked"$'\n'
rm -rf "$rc_tmp"
if [ -n "$missing" ]; then
    fail "release-check does not measure the two gates it claims to" "$missing"
else
    pass "release-check measures gates 2 and 3 on seven fixtures, and an unmet gate 3 is exit 2"
fi

# ─── 63. A finding that kept its key and grew is reported, and the trait is declared ──
# The delta compared keys and nothing else, so a debt that doubled read as parked. Measured
# 2026-08-26 against the 08-23 baseline: goprofi's board 184 -> 197, `wiki-no-sibling:_mac/
# mac-setup` 2 -> 4, `wiki-no-backlink:goprofi-voronka` 16 -> 17, and this project's own
# board 70 -> 62 the good way — four movements, all inside `known and unchanged: 29`.
#
# Why the trait has to be DECLARED and cannot be read off the detail: `stale-draft` opens
# with a number exactly like the counted types do, and that number is days elapsed. Inferring
# would have produced seven permanent WORSE lines — the fifth always-fires signal this
# project has had to cut, after the _PROJECT.md total, the taskboard total and the summed
# prose budget. `key-uniformity` is the mirror case: its leading number is the debt and the
# `(of N)` behind it is the corpus, which grows legitimately.
#
# The enumeration is derived, not listed beside the code: every type the collector emits must
# sit in exactly one of the two declarations, so a twenty-fourth finding type is a red until
# somebody classifies it.
missing=""
n_cnt=0
ct_types=$(awk '/^lint_collect\(\)/,/^}/' "$LIBSH" |
    grep -oE "printf '[a-z-]+:" | sed "s/printf '//; s/:$//" | LC_ALL=C sort -u)
ct_counted=$(sed -nE 's/^LINT_COUNTED="(.*)"$/\1/p' "$LIBSH")
ct_uncounted=$(sed -nE 's/^LINT_UNCOUNTED="(.*)"$/\1/p' "$LIBSH")
if [ -z "$ct_types" ] || [ -z "$ct_counted" ] || [ -z "$ct_uncounted" ]; then
    fail "check 63 read no finding type or no magnitude declaration — empty input, not a clean repo"
else
    for k in $ct_types; do
        n_cnt=$((n_cnt + 1))
        in_c=0; in_u=0
        case " $ct_counted "   in *" $k "*) in_c=1 ;; esac
        case " $ct_uncounted " in *" $k "*) in_u=1 ;; esac
        [ $((in_c + in_u)) -eq 1 ] ||
            missing+="  \`$k\` is emitted but is in $((in_c + in_u)) of the two magnitude declarations, not exactly one"$'\n'
    done
    # The command that reads the delta must name the same counted set, or a session is told
    # one thing and the tool does another.
    for k in $ct_counted; do
        grep -qF "\`$k\`" "$SCRIPT_DIR/commands/brain-lint.md" ||
            missing+="  \`$k\` is counted in the code and /brain-lint never says so"$'\n'
    done

    # Behavioural, on the four outcomes that matter. A static read would pass on a
    # declaration nothing consults.
    ct=$(mktemp -d)
    printf 'taskboard-inprogress:a\t10 open items\nstale-draft:b/wiki/x\t20 days\nkey-uniformity:c/sessions\t4 entries lack zone (of 96)\nwiki-no-sibling:d\t8 notes\n' > "$ct/base.txt"
    ct_out=$(printf 'taskboard-inprogress:a\t17 open items\nstale-draft:b/wiki/x\t23 days\nkey-uniformity:c/sessions\t4 entries lack zone (of 108)\nwiki-no-sibling:d\t3 notes\n' |
        bash "$LIBSH" lint-diff "$ct/base.txt" 2>&1)
    grep -qF 'taskboard-inprogress:a — 10 -> 17' <<<"$ct_out" ||
        missing+="  a count that grew was not reported WORSE: ${ct_out:-<no output>}"$'\n'
    grep -qF 'wiki-no-sibling:d — 8 -> 3' <<<"$ct_out" ||
        missing+="  a count that shrank was not reported BETTER"$'\n'
    grep -qF 'stale-draft' <<<"$ct_out" &&
        missing+="  stale-draft moved with the calendar and was reported as a change — the permanent signal this declaration exists to prevent"$'\n'
    grep -qF 'key-uniformity' <<<"$ct_out" &&
        missing+="  a key-uniformity denominator grew and was read as debt; only the leading number is the debt"$'\n'
    # Four keys in, one WORSE and one BETTER, so exactly two are unchanged — the two whose
    # detail moved without their debt moving. "Unchanged" has to mean unchanged, or the
    # line that tells a session what not to re-litigate is counting regressions.
    grep -qF 'known and unchanged: 2 ' <<<"$ct_out" ||
        missing+="  the unchanged count still includes the findings that moved: ${ct_out:-<no output>}"$'\n'
    rm -rf "$ct"

    if [ -n "$missing" ]; then
        fail "a finding can grow without the delta saying so" "$missing"
    else
        pass "every finding type declares whether it carries a magnitude, and a moved one is reported ($n_cnt types)"
    fi
fi

# ─── 64. One board, one archive — a second one is refused, never created ─────
# The archive path was a plain argument and nothing else, so every run that spelled it
# differently opened its own file. Measured in a live project 2026-08-29: ONE board had
# grown THREE archives — 92, 22 and 8 entries — each carrying the same header, none of them
# saying it was not the only one, and the next run would have made a fourth. They were
# merged by hand, and that board's header now carries a warning not to pass another name:
# a workaround paid for in manual labour, which is what this package fixes in code.
#
# Nothing could see it. The existing coverage runs `archive` with ONE archive path and
# asserts the entries moved — a fixture that never exercises the second path proves nothing
# about it, the same gap that let a scoped `--seal` write out-of-scope findings for weeks.
# So the fixtures here are the ones where a second archive is possible.
missing=""
if [ ! -f "$LIBSH" ]; then
    fail "check 64: no lib/brain.sh — empty input, not a clean repo"
else
    av=$(mktemp -d); mkdir -p "$av/proj"
    printf '# tb\n\n## In progress\n\n- [ ] open\n\n## Done\n\n- [x] 2026-01-05 old\n  body\n- [x] 2026-08-25 recent\n' > "$av/proj/taskboard.md"

    # No archive named and none present: the name is derived, not demanded.
    out=$(bash "$LIBSH" archive "$av/proj/taskboard.md" --before 2026-06-01 --apply 2>&1); rc=$?
    [ "$rc" -eq 0 ] || missing+="  the archive argument is still mandatory (rc=$rc): ${out:-<no output>}"$'\n'
    [ -f "$av/proj/taskboard-archive.md" ] ||
        missing+="  no archive was derived beside the board"$'\n'

    # THE ONE THAT MATTERS: a different name beside an existing archive must be refused,
    # and must create nothing. A negative test, because the positive one was always green.
    out=$(bash "$LIBSH" archive "$av/proj/taskboard.md" "$av/proj/other.md" --before 2026-09-01 --apply 2>&1); rc=$?
    [ "$rc" -ne 0 ] ||
        missing+="  a SECOND archive beside an existing one is accepted — this is the live defect"$'\n'
    [ ! -f "$av/proj/other.md" ] ||
        missing+="  the refused run created the second archive anyway"$'\n'
    grep -qF 'taskboard-archive.md' <<<"$out" ||
        missing+="  the refusal does not name the archive that already exists"$'\n'

    # Naming the existing one is not a second archive and must still work.
    out=$(bash "$LIBSH" archive "$av/proj/taskboard.md" "$av/proj/taskboard-archive.md" --before 2026-09-01 2>&1); rc=$?
    [ "$rc" -eq 0 ] || missing+="  naming the existing archive is refused (rc=$rc): ${out:-<no output>}"$'\n'

    # Two already there and none named: the tool cannot choose, so it must say so rather
    # than pick. Picking silently is how the split becomes permanent.
    cp "$av/proj/taskboard-archive.md" "$av/proj/second-archive.md"
    out=$(bash "$LIBSH" archive "$av/proj/taskboard.md" --before 2026-09-01 2>&1); rc=$?
    [ "$rc" -ne 0 ] ||
        missing+="  two archives and no argument does not refuse — one of them is being chosen silently"$'\n'
    grep -qF 'second-archive.md' <<<"$out" ||
        missing+="  the refusal does not name both archives"$'\n'

    # An archive is recognised by the header this command writes, never by its filename: a
    # note merely called "archive" is not one, or every project with an archive-shaped name
    # would be blocked from ever archiving.
    rm -f "$av/proj/second-archive.md"
    printf '# Some notes about the archive\n\nnot written by the tool\n' > "$av/proj/archive-notes.md"
    out=$(bash "$LIBSH" archive "$av/proj/taskboard.md" "$av/proj/taskboard-archive.md" --before 2026-09-01 2>&1); rc=$?
    [ "$rc" -eq 0 ] ||
        missing+="  a note with 'archive' in its NAME is mistaken for an archive (rc=$rc)"$'\n'

    rm -rf "$av"
    if [ -n "$missing" ]; then
        fail "one board can still grow a second archive" "$missing"
    else
        pass "archive derives its note, refuses to open a second one, and knows an archive by its header"
    fi
fi

# ─── 65. A scope-less seal records the run; a scoped one must not ─────────────
# The baseline carried 29 lines of findings and ZERO metadata, so "when was the last full
# pass" was answered on 2026-09-04 by archaeology — the git history of the file plus a
# reading of which projects each commit touched. Measured cost of not knowing: gaps between
# full passes of 2, 3, 4, 3, 6, 1 and 12 days, and a cross-project defect lives exactly that
# long. Measured again 2026-09-09, five days after the previous full pass: one NEW finding
# and three grown, one of them 28 -> 164, seen by nobody in between.
#
# The half that matters is the NEGATIVE one. A scoped seal compared half a vault, so letting
# it stamp the record would make a partial pass indistinguishable from a full one — the same
# defect as a scoped seal writing out-of-scope findings, which went unseen for weeks because
# no fixture ever exercised that branch.
#
# ⚠️ This check also guards the ABSENCE of a threshold. The item that asked for the record
# said in the same breath not to solve it with an age threshold: that would be the fifth
# always-firing signal this project has had to cut. The age is printed, never judged, and
# the exit code of save-report must not move when the record is ancient.
missing=""
if [ ! -f "$LIBSH" ]; then
    fail "check 65: no lib/brain.sh — empty input, not a clean repo"
else
    mv=$(mktemp -d); mkdir -p "$mv/00-system"
    mb="$mv/00-system/lint-baseline.txt"
    mm="$mv/00-system/lint-baseline.meta"
    printf 'alpha-key:alpha\t3 things\nbeta-key:beta\t10 things\n' > "$mb"

    # A scoped seal: the baseline moves, the record does not exist afterwards.
    printf 'alpha-key:alpha\t4 things\n' |
        bash "$LIBSH" lint-diff "$mb" --scope alpha --seal >/dev/null 2>&1
    [ ! -f "$mm" ] ||
        missing+="  a SCOPED seal wrote the run record — a partial pass now reads as a full one"$'\n'

    # A scope-less seal writes it, once, in the contracted shape.
    printf 'alpha-key:alpha\t4 things\nbeta-key:beta\t10 things\n' |
        bash "$LIBSH" lint-diff "$mb" --seal >/dev/null 2>&1
    if [ ! -f "$mm" ]; then
        missing+="  a scope-less seal left no run record"$'\n'
    else
        [ "$(grep -c . "$mm")" -eq 1 ] ||
            missing+="  the record is not one line — it grew instead of being replaced"$'\n'
        awk -F'\t' 'NR == 1 && $1 == "full-seal" && $2 ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ && $3 ~ /^[0-9]+$/ { ok = 1 }
                    END { exit !ok }' "$mm" ||
            missing+="  the record is not \`full-seal<TAB>YYYY-MM-DD<TAB>N\`: $(cat "$mm")"$'\n'
        # The count is the sealed baseline's, not the caller's guess.
        [ "$(awk -F'\t' '{ print $3; exit }' "$mm")" = "$(grep -c . "$mb")" ] ||
            missing+="  the recorded finding count does not match the baseline it sealed"$'\n'
    fi

    # A scoped seal AFTER a record exists must leave it byte for byte — the branch that
    # would rot the record silently, and the one a presence-only assertion cannot see.
    # Guarded on the record existing: with no record at all this would fire too, and a
    # check that names two defects for one cause sends the reader to the wrong repair.
    if [ -f "$mm" ]; then
        cp "$mm" "$mv/before"
        printf 'alpha-key:alpha\t9 things\n' |
            bash "$LIBSH" lint-diff "$mb" --scope alpha --seal >/dev/null 2>&1
        cmp -s "$mm" "$mv/before" ||
            missing+="  a scoped seal rewrote an existing run record"$'\n'
    fi

    # ── save-report prints it, in all three states, and judges none of them ──
    srb="$mv/lib/brain.sh"; mkdir -p "$mv/lib"; cp "$LIBSH" "$srb"
    printf 'v9.9.9\n' > "$mv/lib/VERSION"
    sv=$(mktemp -d); mkdir -p "$sv/proj/wiki" "$sv/proj/sessions" "$sv/00-system"
    printf -- '---\nproject: proj\ntype: mixed\nupdated: %s\nbrain-version: "v9.9.9"\n---\n## Current state\nx\n' \
        "$PF_ANCIENT" > "$sv/proj/_PROJECT.md"
    printf -- '## In progress\n- [ ] a\n## Done\n' > "$sv/proj/taskboard.md"
    printf -- '---\nupdated: %s\n---\n# map\n' "$PF_ANCIENT" > "$sv/proj/architecture-map.md"
    printf -- '# index\n- [[proj/_PROJECT]]\n' > "$sv/00-system/index.md"
    printf -- '# connections\n' > "$sv/00-system/connections.md"

    # state 1: no record. Not a fault — a vault sealed only by older code has none.
    out_none=$(bash "$srb" save-report "$sv" proj 2>&1); rc_none=$?
    grep -qF 'full lint' <<<"$out_none" ||
        missing+="  save-report prints no 'full lint' line when the record is absent"$'\n'
    grep -qE '^(MISSING|ANSWER)[[:space:]]+full lint' <<<"$out_none" &&
        missing+="  the absent record is given a verdict — it owes no trace and must not carry one"$'\n'

    # state 2: an ancient record. The age must be printed and must NOT move the exit code.
    printf 'full-seal\t%s\t7\n' "$PF_ANCIENT" > "$sv/00-system/lint-baseline.meta"
    out_old=$(bash "$srb" save-report "$sv" proj 2>&1); rc_old=$?
    [ "$rc_old" -eq "$rc_none" ] ||
        missing+="  an ancient record changed save-report's exit code ($rc_none -> $rc_old) — that is a threshold"$'\n'
    grep -qF "$PF_ANCIENT" <<<"$out_old" ||
        missing+="  the record's date is not printed"$'\n'
    grep -qE 'full lint.*[0-9]+ days ago' <<<"$out_old" ||
        missing+="  the age in days is not printed"$'\n'
    grep -qE '^(MISSING|ANSWER)[[:space:]]+full lint' <<<"$out_old" &&
        missing+="  an ancient record is given a verdict — the age is printed, never judged"$'\n'

    # state 3: a fresh record reads fresh, and the two states are told apart.
    printf 'full-seal\t%s\t7\n' "$PF_FRESH" > "$sv/00-system/lint-baseline.meta"
    out_new=$(bash "$srb" save-report "$sv" proj 2>&1); rc_new=$?
    [ "$rc_new" -eq "$rc_none" ] ||
        missing+="  a fresh record changed save-report's exit code ($rc_none -> $rc_new)"$'\n'
    grep -qF "$PF_FRESH" <<<"$out_new" ||
        missing+="  a fresh record's date is not printed"$'\n'
    [ "$(grep -E 'full lint' <<<"$out_old")" != "$(grep -E 'full lint' <<<"$out_new")" ] ||
        missing+="  an ancient and a fresh record print the same line — the age is not being read"$'\n'

    # The age agrees between the GNU and the BSD branch of the date fallback. Settled by
    # RUNNING both, which is the only evidence that counts: a `||` proves nothing about
    # whether the two branches compute the same value.
    if PATH=/usr/bin:/bin /usr/bin/env bash -c 'date -j -f "%Y-%m-%d %H:%M:%S" "2026-07-20 00:00:00" +%s' >/dev/null 2>&1; then
        out_bsd=$(PATH=/usr/bin:/bin bash "$srb" save-report "$sv" proj 2>&1)
        [ "$(grep -E 'full lint' <<<"$out_bsd")" = "$(grep -E 'full lint' <<<"$out_new")" ] ||
            missing+="  the age differs between the GNU and BSD date branches:"$'\n'"    gnu: $(grep -E 'full lint' <<<"$out_new")"$'\n'"    bsd: $(grep -E 'full lint' <<<"$out_bsd")"$'\n'
    else
        gap "the BSD branch of the run-record age (check 65) — no BSD \`date\` on this machine; run on macOS, where /bin/date is BSD"
    fi

    # No age threshold anywhere in lib/ — the same guard check 46 keeps over connections.md.
    thr=$(grep -nE 'lint-baseline\.meta|full-seal' "$LIBSH" | grep -E '\-(gt|lt|ge|le)[[:space:]]|[0-9]+[[:space:]]*\]\]?[[:space:]]*(&&|\|\|)')
    [ -z "$thr" ] ||
        missing+="  a threshold appeared on the run record — it is printed, never judged:"$'\n'"$(printf '%s\n' "$thr" | sed 's/^/    /')"$'\n'

    rm -rf "$mv" "$sv"
    if [ -n "$missing" ]; then
        fail "the lint run records itself wrongly, or the record is being judged" "$missing"
    else
        pass "only a scope-less seal records the run, and save-report prints its age without judging it"
    fi
fi

# ─── 66. notes-for says what the vault knows about a file, and says "none" out loud ──
# The open half of "no path from code to notes" (goprofi-voronka, 2026-08-15): `catalog`
# answers what a project knows, and nothing answered what is known about ONE file before
# it is changed. Three properties carry the design and each is asserted by value:
#   * standing comes from the SAME code as catalog's (`_standing`) — two copies of "is this
#     decision still the authority" would drift, so the fixture compares the two outputs;
#   * history and sources are not knowledge: sessions/, raw/ and archive-* never answer;
#   * "nothing" is a `none:` line and exit 2, never empty stdout, because an empty screen
#     cannot tell a vault that knows nothing from a search that did not run — hence the
#     unreadable-file case, where grep fails and the command must refuse, not say "none".
missing=""
nv=$(mktemp -d)
mkdir -p "$nv/proj/wiki" "$nv/proj/sessions" "$nv/proj/raw" "$nv/other/wiki"
printf -- '---\nproject: proj\n---\n'  > "$nv/proj/_PROJECT.md"
printf -- '---\nproject: other\n---\n' > "$nv/other/_PROJECT.md"
printf -- '---\nstatus: accepted\ndate: %s\n---\nsee src/app/main.py\n' "$PF_ANCIENT" \
    > "$nv/proj/wiki/decision-in-force.md"
printf -- '---\nstatus: superseded\nsuperseded-by: decision-in-force.md\ndate: %s\n---\nsrc/app/main.py\n' "$PF_ANCIENT" \
    > "$nv/proj/wiki/decision-retired.md"
printf -- '---\nstatus: accepted\ncorrected-by: decision-in-force.md\ndate: %s\n---\nsrc/app/main.py\n' "$PF_ANCIENT" \
    > "$nv/proj/wiki/decision-partly-wrong.md"
printf -- '---\nstatus: accepted\ndate: %s\n---\nnothing relevant\n' "$PF_ANCIENT" \
    > "$nv/proj/wiki/decision-unrelated.md"
printf -- '---\nstatus: stable\n---\nsrc/app/main.py\n' > "$nv/proj/wiki/synthesis-note.md"
printf -- '---\nstatus: stable\n---\nsrc/app/main.py\n' > "$nv/other/wiki/elsewhere.md"
printf -- 'src/app/main.py\n' > "$nv/proj/sessions/2020-01-01_session.md"
printf -- 'src/app/main.py\n' > "$nv/proj/wiki/archive-2026.md"
printf -- 'src/app/main.py\n' > "$nv/proj/raw/source.md"
# A path that opens with a dash is vault-side data in an argument position.
printf -- '---\nstatus: stable\n---\nthe --scope flag\n' > "$nv/proj/wiki/dash-note.md"
nv_before=$(find "$nv" | LC_ALL=C sort)

nf_out=$(bash "$LIBSH" notes-for "$nv" src/app/main.py 2>&1); nf_rc=$?
[ "$nf_rc" -eq 0 ] || missing+="  a path the vault mentions returned exit $nf_rc, want 0"$'\n'
for want in $'accepted\tproj/wiki/decision-in-force.md' \
            $'superseded\xe2\x86\x92decision-in-force\tproj/wiki/decision-retired.md' \
            $'accepted+corrected\tproj/wiki/decision-partly-wrong.md' \
            $'stable\tproj/wiki/synthesis-note.md' \
            $'stable\tother/wiki/elsewhere.md'; do
    grep -qxFe "$want" <<<"$nf_out" || missing+="  missing line: ${want}"$'\n'
done
for never in 'sessions/' 'archive-2026' 'raw/' 'decision-unrelated'; do
    grep -qFe "$never" <<<"$nf_out" && missing+="  answered from ${never} — history, sources or a note that never names the path"$'\n'
done
# The standing is catalog's own, by value, not a look-alike.
nf_cat=$(bash "$LIBSH" catalog "$nv" --project proj 2>&1)
# Matched by exact column, never by substring: a superseded note's standing NAMES its
# successor, so `decision-in-force` occurs on the retired note's line as well — the first
# draft of this check compared two lines against one and went red on correct code.
for n in decision-retired decision-partly-wrong decision-in-force; do
    a=$(awk -F'\t' -v n="$n" '$3 == n { print $2 }' <<<"$nf_cat")
    b=$(awk -F'\t' -v p="proj/wiki/$n.md" '$2 == p { print $1 }' <<<"$nf_out")
    [ -n "$a" ] && [ "$a" = "$b" ] || missing+="  standing of $n differs: catalog '$a', notes-for '$b'"$'\n'
done
for fn in catalog notes_for; do
    # Literal brackets as bracket classes: `awk -v` eats a backslash before the regex ever
    # sees it (decision-a-literal-bracket-is-written-as-a-bracket-class-…).
    body=$(awk -v f="^${fn}[(][)] [{]" '$0 ~ f { on = 1 } on { print } on && /^}/ { exit }' "$LIBSH")
    [ -n "$body" ] || missing+="  function $fn not found in lib/brain.sh — the check lost its anchor"$'\n'
    grep -qFe '_standing "' <<<"$body" || missing+="  $fn does not call _standing — a second copy of standing can drift"$'\n'
done

nf_scoped=$(bash "$LIBSH" notes-for "$nv" src/app/main.py --project proj 2>&1)
grep -qFe 'other/wiki/elsewhere.md' <<<"$nf_scoped" && missing+="  --project proj still answered from another project"$'\n'
grep -qFe 'proj/wiki/decision-in-force.md' <<<"$nf_scoped" || missing+="  --project proj lost its own note"$'\n'

none_out=$(bash "$LIBSH" notes-for "$nv" src/never/mentioned.py 2>/dev/null); none_rc=$?
[ "$none_rc" -eq 2 ] || missing+="  a path nobody mentions returned exit $none_rc, want 2"$'\n'
grep -qFe 'none:' <<<"$none_out" || missing+="  a path nobody mentions printed no none: line — empty output is not an answer"$'\n'
# Check 51 reads any output carrying this word as a broken invocation.
grep -qFe 'needs ' <<<"$none_out" && missing+="  the none: line carries 'needs ', which check 51 reads as a failed call"$'\n'

dash_out=$(bash "$LIBSH" notes-for "$nv" --scope 2>"$nv.err"); dash_rc=$?
{ [ "$dash_rc" -eq 0 ] && grep -qFe 'dash-note' <<<"$dash_out"; } ||
    missing+="  a path starting with a dash was not found (exit $dash_rc)"$'\n'
[ -s "$nv.err" ] && missing+="  a dash path reached grep as an option: $(head -1 "$nv.err")"$'\n'

bash "$LIBSH" notes-for "$nv/../definitely-absent-$$" x >/dev/null 2>&1 && missing+="  a missing vault was accepted"$'\n'
bash "$LIBSH" notes-for "$nv" >/dev/null 2>&1 && missing+="  no path at all was accepted"$'\n'
bash "$LIBSH" notes-for "$nv" x --project nosuch >/dev/null 2>&1 && missing+="  an unknown project was accepted"$'\n'
bash "$LIBSH" notes-for "$nv" x --project >/dev/null 2>&1; [ $? -eq 64 ] ||
    missing+="  --project with no name did not stop with 64 — it would widen the scope silently"$'\n'

# grep failing must be a refusal, never a "none:" — skipped where chmod cannot deny a read.
chmod 000 "$nv/proj/wiki/synthesis-note.md"
if [ ! -r "$nv/proj/wiki/synthesis-note.md" ]; then
    fail_out=$(bash "$LIBSH" notes-for "$nv" src/app/main.py 2>/dev/null); fail_rc=$?
    [ "$fail_rc" -eq 1 ] || missing+="  an unreadable note gave exit $fail_rc, want 1 — a failed search read as an answer"$'\n'
    grep -qFe 'none:' <<<"$fail_out" && missing+="  a failed search printed none:"$'\n'
else
    gap "the failed-search refusal of notes-for (check 66) — this user can read a mode-000 file"
fi
chmod 644 "$nv/proj/wiki/synthesis-note.md"

[ "$(find "$nv" | LC_ALL=C sort)" = "$nv_before" ] || missing+="  notes-for wrote into the vault"$'\n'
grep -qFe 'brain.sh notes-for' "$SCRIPT_DIR/SKILL.md" ||
    missing+="  SKILL.md does not name notes-for — a session could not learn that it exists"$'\n'
rm -rf "$nv" "$nv.err"
if [ -n "$missing" ]; then
    fail "notes-for answers wrongly, answers from history, or stays silent on nothing" "$missing"
else
    pass "notes-for names every note about a path with catalog's standing, and says none out loud"
fi

# ─── 67. The board is measured by what a session reads, and Step 4 by its own closures ──
# Reported from goprofi-voronka 2026-09-24: its board reached 14 087 lines (~395 thousand
# tokens) while every counter here was green, because every counter asked how much work is
# not DONE. Until 09-04 the growth sat in In progress in blocks under 40 items; on 09-05..08
# the bulk moved into 144 sections BELOW In progress, which emptied In progress and read
# exactly as heavy. So the weight is counted above the queue boundary, where a move cannot
# hide it. And Step 4 printed `ok` for three months while 406 items were closed in place:
# "the file changed" was the whole test.
# Four things the fixtures pin, each one a way this could be green and wrong:
#   * the invented section between In progress and Backlog is counted — that is the defect;
#   * the same text below `Backlog`, or below `Phase 0 backlog`, is NOT — a queue is not read;
#   * it is BYTES: the fixture is Cyrillic, 70 KB in bytes and half that in characters, so
#     an awk counting characters under a UTF-8 locale reads it as within budget;
#   * the save names only what THIS session closed: an item closed before HEAD is the lint's
#     debt, and an item opening with `--` must reach grep as a pattern, not as an option.
missing=""
rw=$(mktemp -d)
printf -- '---\nupdated: %s\n---\n## Current state\nx\n\n## Последняя сессия\n2026-01-01 — one\n\n## For future Claude\n- one\n' \
    "$PF_ANCIENT" > "$rw/_PROJECT.md"
rw_journal=$(awk 'BEGIN { for (i = 0; i < 350; i++) { s = ""; for (j = 0; j < 100; j++) s = s "ж"; print "- " s } }')
printf '## In progress\n- [ ] one\n## Журнал сессии 01\n%s\n## Backlog\n- [ ] q\n## Done\n' "$rw_journal" > "$rw/journal.md"
printf '## In progress\n- [ ] one\n## Backlog\n- [ ] q\n## Журнал сессии 01\n%s\n## Done\n' "$rw_journal" > "$rw/queued.md"
printf '## In progress\n- [ ] one\n## Phase 0 backlog\n%s\n## Done\n' "$rw_journal" > "$rw/phase.md"
rw_n() { grep -oE 'read at start \(KB\): [0-9]+' <<<"$1" | grep -oE '[0-9]+$'; }
out=$(bash "$LIBSH" prose-budget "$rw/_PROJECT.md" "$rw/journal.md" 2>&1); rc=$?
n=$(rw_n "$out")
if [ -z "$n" ]; then
    missing+="  prose-budget prints no read-at-start line — the weight is not measured: $(tr '\n' ' ' <<<"$out" | cut -c1-90)"$'\n'
else
    { [ "$n" -ge 65 ] && [ "$n" -le 75 ]; } ||
        missing+="  a 70 KB Cyrillic journal above Backlog reads as $n KB — not counted, or counted in characters"$'\n'
    # The characters half has force only where awk counts characters under UTF-8 (gawk).
    # The stock macOS awk counts bytes either way, so there the pin cannot be removed into red.
    [ "$(printf 'ж\n' | LC_ALL=en_US.UTF-8 awk '{ print length($0) }' 2>/dev/null)" = 1 ] ||
        gap "the bytes-not-characters half of check 67 — this awk counts bytes under UTF-8 as well, so dropping LC_ALL=C cannot go red here"
    [ "$rc" -eq 2 ] || missing+="  a journal above Backlog over the budget gives exit $rc, want 2"$'\n'
fi
for f in queued phase; do
    out=$(bash "$LIBSH" prose-budget "$rw/_PROJECT.md" "$rw/$f.md" 2>&1); rc=$?
    n=$(rw_n "$out")
    { [ -n "$n" ] && [ "$n" -le 1 ] && [ "$rc" -eq 0 ]; } ||
        missing+="  the same text below the queue heading ($f.md) is still counted: ${n:-<none>} KB, exit $rc"$'\n'
done
# The lint: one implementation, the magnitude leading the detail (WORSE reads it there).
mkdir -p "$rw/v/proj/wiki" "$rw/v/proj/sessions" "$rw/v/00-system"
printf -- '---\nproject: proj\nstatus: active\n---\n## Current state\nx\n' > "$rw/v/proj/_PROJECT.md"
printf -- '# index\n- [[proj/_PROJECT]]\n' > "$rw/v/00-system/index.md"
cp "$rw/journal.md" "$rw/v/proj/taskboard.md"
grep -qEe '^taskboard-read:proj	[0-9]+ KB above Backlog' <<<"$(bash "$LIBSH" lint-collect "$rw/v" 2>&1)" ||
    missing+="  lint-collect does not report the board's read weight with the number first"$'\n'
cp "$rw/queued.md" "$rw/v/proj/taskboard.md"
grep -qFe 'taskboard-read:' <<<"$(bash "$LIBSH" lint-collect "$rw/v" 2>&1)" &&
    missing+="  lint-collect reports a board whose weight sits in the queue"$'\n'
grep -qFe ' taskboard-read ' <<<" $(sed -n 's/^LINT_COUNTED="\(.*\)"$/\1/p' "$LIBSH") " ||
    missing+="  taskboard-read is not declared counted, so its growth reads as known and unchanged"$'\n'
# Step 4 in save-report, on a git vault: HEAD is the state before the save.
rs="$rw/s"; mkdir -p "$rs/proj/sessions"
printf -- '---\nupdated: %s\n---\n## Current state\nx\n## Last session\n- a\n## For future Claude\n- b\n' "$PF_ANCIENT" > "$rs/proj/_PROJECT.md"
printf '# tb\n## In progress\n- [ ] --scope for lint-diff\n- [ ] keeps going\n## Backlog\n- [x] closed long ago\n- [ ] queued\n## Done\n- [x] 2020-01-01 filed\n' > "$rs/proj/taskboard.md"
git -C "$rs" init -q >/dev/null 2>&1
git -C "$rs" add -A >/dev/null 2>&1
git -C "$rs" -c user.email=t@t -c user.name=t commit -qm base >/dev/null 2>&1
awk '{ sub(/^- \[ \] --scope/, "- [x] 2026-01-02 --scope"); sub(/^- \[ \] queued/, "- ✅ queued") } 1' \
    "$rs/proj/taskboard.md" > "$rs/t" && mv "$rs/t" "$rs/proj/taskboard.md"
out=$(bash "$LIBSH" save-report "$rs" proj 2>"$rw/err")
tl=$(grep -E '^[A-Za-z]+ +taskboard ' <<<"$out")
grep -qE '^MISSING +taskboard +2 item' <<<"$tl" ||
    missing+="  two items closed this session outside Done (one in In progress, one in Backlog), and the old one left out, do not read as 2 MISSING: ${tl:-<no line>}"$'\n'
[ -s "$rw/err" ] && missing+="  save-report wrote to stderr — a vault line reached a tool as an option: $(head -1 "$rw/err" | cut -c1-80)"$'\n'
bash "$LIBSH" sweep-closed "$rs/proj/taskboard.md" --apply >/dev/null 2>&1
awk '/^- ✅ queued/ { next } { print } /^## Done/ { print "- ✅ 2026-01-02 queued" }' \
    "$rs/proj/taskboard.md" > "$rs/t" && mv "$rs/t" "$rs/proj/taskboard.md"
tl=$(bash "$LIBSH" save-report "$rs" proj 2>&1 | grep -E '^[A-Za-z]+ +taskboard ')
grep -qE '^ok +taskboard' <<<"$tl" ||
    missing+="  once both are moved into Done the step still does not read ok: ${tl:-<no line>}"$'\n'
rm -rf "$rw"
if [ -n "$missing" ]; then
    fail "the board's reading weight or Step 4's own closures go unmeasured" "$missing"
else
    pass "the board is weighed in bytes above the queue, and a save names what it closed and left"
fi

# ─── 68. No backslash reaches awk through -v ─────────────────────────────────
# `awk -v name=value` processes the VALUE as a string literal, as POSIX prescribes, so
# `\[` reaches the regex engine as a bare `[`. Measured 2026-08-20 on Darwin: check 54(a)
# carried `\[\[` in a pattern handed through a function into `-v pat="$2"`; awk refused it
# with "nonterminated character class" on every file, printed nothing, and the gate said
# green for as long as the check had existed. Neither check 18 (the shell's syntax) nor 20
# (which tool a name resolves to) can see it: shell and tool are both right, and the
# argument is changed BETWEEN them.
# So the rule is the one that needs no judgement: no backslash reaches `-v`, whether the
# value is a regex or a path. A literal bracket is `[[]`; a class that meant "no newline"
# is `.` — an awk record never contains one. The paths a literal takes are all three
# followed, and the forwarding functions are DERIVED, never listed:
#   * written in the `-v` value itself;
#   * assigned to a variable that is handed to `-v`;
#   * passed to a function that forwards its Nth argument into `-v` — the 08-20 shape.
# Scope: the repository's own scripts. A prompt block runs in the session's shell and
# its awk is not traced here.
missing=""
av_scan() {   # <file> — one line per backslash that would reach awk through -v
    awk '
    function tok(s, n,   i, c, q, t, k) {   # nth shell word of s, quotes kept
        k = 0; t = ""; q = ""
        for (i = 1; i <= length(s); i++) {
            c = substr(s, i, 1)
            if (q != "") { t = t c; if (c == q) q = ""; continue }
            if (c == "\047" || c == "\"") { q = c; t = t c; continue }
            if (c == " " || c == "\t" || c == ")" || c == "|" || c == ";" || c == "&") {
                if (t != "") { k++; if (k == n) return t; t = "" }
                if (c != " " && c != "\t") return ""
                continue
            }
            t = t c
        }
        if (t != "") { k++; if (k == n) return t }
        return ""
    }
    function bad(t,   c) { c = substr(t, 1, 1); return ((c == "\047" || c == "\"") && index(t, "\\") > 0) }
    FNR == 1 { pass++; fn = "" }
    /^[[:space:]]*#/ { next }
    /^[A-Za-z_][A-Za-z0-9_]*[(][)]/ { fn = $0; sub(/[(].*/, "", fn); def = 1 }
    pass == 1 {
        s = $0
        while (match(s, /-v [A-Za-z_][A-Za-z0-9_]*="[$][{]?[A-Za-z0-9_]+/)) {
            v = substr(s, RSTART, RLENGTH); sub(/^.*="[$][{]?/, "", v)
            if (v ~ /^[0-9]$/) fwd[fn] = fwd[fn] " " v; else var[v] = 1
            s = substr(s, RSTART + RLENGTH)
        }
        next
    }
    {
        s = $0
        while (match(s, /-v [A-Za-z_][A-Za-z0-9_]*=/)) {
            t = tok(substr(s, RSTART + RLENGTH), 1)
            if (bad(t)) print FILENAME ":" FNR ": in the -v value itself: " t
            s = substr(s, RSTART + RLENGTH)
        }
        if (match($0, /^[[:space:]]*(local[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=/)) {
            v = substr($0, RSTART, RLENGTH); sub(/^[[:space:]]*(local[[:space:]]+)?/, "", v); sub(/=$/, "", v)
            t = tok(substr($0, RSTART + RLENGTH), 1)
            if ((v in var) && bad(t)) print FILENAME ":" FNR ": assigned to $" v ", which reaches -v: " t
        }
        for (f in fwd) {
            if (f == "") continue
            if (!match($0, "(^|[^A-Za-z0-9_])" f " ")) continue
            if ($0 ~ ("^" f "[(][)]")) continue
            rest = substr($0, RSTART + RLENGTH)
            n = split(fwd[f], ns, " ")
            for (j = 1; j <= n; j++) {
                t = tok(rest, ns[j])
                if (bad(t)) print FILENAME ":" FNR ": argument " ns[j] " of " f ", forwarded into -v: " t
            }
        }
    }' "$1" "$1"
}
av_n=0
for av_f in "$SCRIPT_DIR/lib/brain.sh" "$SCRIPT_DIR/preflight.sh" "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/update.sh"; do
    [ -f "$av_f" ] || { missing+="  $(basename "$av_f") is missing — empty input, not a clean repo"$'\n'; continue; }
    av_n=$((av_n + 1))
    av_hits=$(av_scan "$av_f") || missing+="  the scan did not run on $(basename "$av_f")"$'\n'
    [ -n "$av_hits" ] && missing+="$(printf '%s\n' "$av_hits" | sed "s|^$SCRIPT_DIR/|  |")"$'\n'
done
[ "$av_n" -eq 4 ] || missing+="  scanned $av_n of 4 scripts"$'\n'
# The scan has force only if it finds the 08-20 shape. A fixture script carries all three
# paths; the backslash is written as octal so this file holds none in those positions.
av_fx=$(mktemp -d)
printf '#!/bin/bash\nav_fwd() {\n    awk -v pat="$2" 1 "$1"\n}\nav_fwd "$f" %s\nAV_PAT=%s\nawk -v p="$AV_PAT" 1\nawk -v q=%s 1\nav_fwd "$f" %s\n' \
    "'a\134[b'" "'c\134[d'" "'e\134[f'" "'clean[[]'" > "$av_fx/s.sh"
av_hits=$(av_scan "$av_fx/s.sh")
for av_want in "argument 2 of av_fwd" 'assigned to $AV_PAT' "in the -v value itself"; do
    grep -qFe "$av_want" <<<"$av_hits" ||
        missing+="  the scan does not find a backslash reaching -v by this path: $av_want"$'\n'
done
[ "$(grep -c . <<<"$av_hits")" -eq 3 ] ||
    missing+="  the scan reports $(grep -c . <<<"$av_hits") findings on a fixture with 3 — [[] is the fix, not a finding"$'\n'
rm -rf "$av_fx"
# The premise, run rather than trusted: where this awk keeps the backslash the rule is
# defensive here, and that is a coverage statement, not a pass.
av_bs=$(printf '\134')
[ "$(awk -v p="x${av_bs}[y" 'BEGIN { print p }' 2>/dev/null)" = "x[y" ] ||
    gap "the premise of check 68 — this awk keeps a backslash in a -v value, so the rule is defensive here"
if [ -n "$missing" ]; then
    fail "a backslash reaches awk through -v, where it is eaten before the regex sees it" "$missing"
else
    pass "no backslash reaches awk through -v — by the value, a variable, or a forwarding function"
fi

# ─── 69. _PROJECT.md is weighed whole, because the section counters cannot see the rest ──
# Reported from goprofi-voronka 2026-11-01: a 162 KB file, 132 of them in `Key decisions`,
# read ok, 30/30 with exit 0. The fixture puts its weight where no section counter looks, in
# Cyrillic, so a counter keyed to a section name or to characters stays within budget.
missing=""
pw=$(mktemp -d)
pw_body=$(awk 'BEGIN { for (i = 0; i < 200; i++) { s = ""; for (j = 0; j < 100; j++) s = s "ж"; print "- " s } }')
pw_head='---\nproject: proj\nstatus: active\n---\n## Current state\nx\n\n## Последняя сессия\n2026-01-01 — one\n\n## For future Claude\n- one\n'
mkdir -p "$pw/v/proj/wiki" "$pw/v/proj/sessions" "$pw/v/00-system"
printf -- '# index\n- [[proj/_PROJECT]]\n' > "$pw/v/00-system/index.md"
printf -- "$pw_head"'\n## Key decisions\n%s\n' "$pw_body" > "$pw/v/proj/_PROJECT.md"
out=$(bash "$LIBSH" prose-budget "$pw/v/proj/_PROJECT.md" 2>&1); rc=$?
n=$(grep -oE 'whole file \(KB\): [0-9]+' <<<"$out" | grep -oE '[0-9]+$')
if [ -z "$n" ]; then
    missing+="  prose-budget prints no whole-file line: $(tr '\n' ' ' <<<"$out" | cut -c1-90)"$'\n'
else
    { [ "$n" -ge 35 ] && [ "$n" -le 45 ]; } ||
        missing+="  a 40 KB Cyrillic section nobody names reads as $n KB — not counted, or counted in characters"$'\n'
    [ "$rc" -eq 2 ] || missing+="  a whole file over the budget gives exit $rc, want 2"$'\n'
fi
grep -qEe '^project-read:proj	[0-9]+ KB' <<<"$(bash "$LIBSH" lint-collect "$pw/v" 2>&1)" ||
    missing+="  lint-collect does not report the file's weight with the number first"$'\n'
printf -- "$pw_head" > "$pw/v/proj/_PROJECT.md"
out=$(bash "$LIBSH" prose-budget "$pw/v/proj/_PROJECT.md" 2>&1); rc=$?
grep -qFe 'ok              _PROJECT.md whole file (KB): 0/' <<<"$out" ||
    missing+="  a light file does not read ok on the whole-file line: $(tr '\n' ' ' <<<"$out" | cut -c1-90)"$'\n'
[ "$rc" -eq 0 ] || missing+="  a light file gives exit $rc, want 0"$'\n'
grep -qFe 'project-read:' <<<"$(bash "$LIBSH" lint-collect "$pw/v" 2>&1)" &&
    missing+="  lint-collect reports a file under the budget"$'\n'
grep -qFe ' project-read ' <<<" $(sed -n 's/^LINT_COUNTED="\(.*\)"$/\1/p' "$LIBSH") " ||
    missing+="  project-read is not declared counted, so its growth reads as known and unchanged"$'\n'
rm -rf "$pw"
if [ -n "$missing" ]; then
    fail "_PROJECT.md's reading weight goes unmeasured" "$missing"
else
    pass "_PROJECT.md is weighed whole in bytes, by prose-budget and by the lint"
fi

# ─── 70. An awk assignment never tests the array element it is creating ──────
# `got[k] = (k in got) ? got[k] "," e : e` reads as "append, or start the list" and is
# right only where the awk happens to evaluate the right side first: POSIX leaves the order
# open, and mawk (the stock awk of Debian and Ubuntu) and busybox create `got[k]` BEFORE the
# test on the right runs, so the test is always true and every list opens with a comma.
# Measured 2026-12-06 on the first Debian-family machine: `catalog` printed
# `superseded→,decision-in-force` and `notes-for` the same, while the gate had been green
# for months on gawk and on macOS `/usr/bin/awk` — the one true awk 20200816, which also
# evaluates the right side first (measured the same day on Darwin: the pre-fix `catalog`
# was byte-identical to the fixed one). Never name "the one true awk" as a whole: the one
# version measured directly does not reproduce, and Debian's `nawk` may resolve to mawk. Checks 47 and 66 went red there on their
# own — the fixtures had force, they had simply never met this awk. The rule needs no
# judgement: test first, assign in a separate branch.
missing=""
ae_scan() {   # <file> — one line per assignment whose right side tests its own array
    awk '
    /^[[:space:]]*#/ { next }
    {
        s = $0
        while (match(s, /[A-Za-z_][A-Za-z0-9_]*[[][^]]*[]][[:space:]]*=[^=]/)) {
            a = substr(s, RSTART, RLENGTH); sub(/[[].*/, "", a)
            rest = substr(s, RSTART + RLENGTH - 1); sub(/;.*/, "", rest)
            if (index(rest, " in " a ")") || index(rest, " in " a " ")) {
                print FILENAME ":" FNR ": " $0; break
            }
            s = substr(s, RSTART + RLENGTH)
        }
    }' "$1"
}
ae_n=0
for ae_f in "$SCRIPT_DIR/lib/brain.sh" "$SCRIPT_DIR/preflight.sh" "$SCRIPT_DIR/install.sh" "$SCRIPT_DIR/update.sh"; do
    [ -f "$ae_f" ] || { missing+="  $(basename "$ae_f") is missing — empty input, not a clean repo"$'\n'; continue; }
    ae_n=$((ae_n + 1))
    ae_hits=$(ae_scan "$ae_f") || missing+="  the scan did not run on $(basename "$ae_f")"$'\n'
    [ -n "$ae_hits" ] && missing+="$(printf '%s\n' "$ae_hits" | sed "s|^$SCRIPT_DIR/|  |")"$'\n'
done
[ "$ae_n" -eq 4 ] || missing+="  scanned $ae_n of 4 scripts"$'\n'
# The scan has force only if it finds the 12-06 shape and passes its fix. The membership
# test is assembled from pieces, or this file would carry the very line the scan reports.
ae_fx=$(mktemp -d)
ae_in=" in"
printf '%s\n' "    if (join) got[k] = (k$ae_in got) ? got[k] \",\" e : e" \
    "    else if (k$ae_in got) got[k] = got[k] \",\" e" '    else got[k] = e' \
    "    seen[\$1] = 1; n = (x$ae_in seen) ? 1 : 0" > "$ae_fx/s.sh"
ae_hits=$(ae_scan "$ae_fx/s.sh")
grep -qFe 's.sh:1:' <<<"$ae_hits" ||
    missing+="  the scan does not find the 12-06 shape on a fixture that carries it"$'\n'
[ "$(grep -c . <<<"$ae_hits")" -eq 1 ] ||
    missing+="  the scan reports $(grep -c . <<<"$ae_hits") findings on a fixture with 1 — a test in its own branch is the fix"$'\n'
rm -rf "$ae_fx"
# The premise, run rather than trusted: under an awk that evaluates the right side first
# the rule is defensive here, and that is a coverage statement, not a pass. The probe tests
# membership through a function, which reproduces identically and keeps this line out of
# the scan above — and is also the form the scan does NOT see: it reads the inline test only.
[ "$(awk 'function has(a, k) { return (k in a) }
          BEGIN { g["k"] = has(g, "k") ? "seen" : "fresh"; print g["k"] }' 2>/dev/null)" = "seen" ] ||
    gap "the premise of check 70 — this awk evaluates the right side first, so the rule is defensive here; it reproduces under mawk and busybox, not under macOS /usr/bin/awk"
if [ -n "$missing" ]; then
    fail "an awk assignment tests the array element it is creating — the answer depends on the awk" "$missing"
else
    pass "no awk assignment tests the element it creates — the order of evaluation is left to no awk"
fi

# ─── 71. The map is confirmed by the code standing still, not by a reading nobody did ──
# Step 5 owed a stamp on every save and forbade stamping an unread map. Measured 2026-12-25
# on transcripts of two machines: every map left unstamped was a session that changed no code
# and said so — an honest answer the report called MISSING. `map-check` asks git instead.
# Both directions are the check: a map whose code stood still is stamped without a reading,
# and a map whose code moved is NOT, whatever kind of move it was.
missing=""
mk=$(mktemp -d)
mk_git() { git -C "$1" -c user.email=t@t -c user.name=t -c commit.gpgsign=false "${@:2}" >/dev/null 2>&1; }
mk_map() { printf -- '---\nproject: p\nupdated: %s\n---\n# map\n\n| `src/a.sh` | entry |\n' "$PF_ANCIENT" > "$mk/v/p/architecture-map.md"; }
mk_run() { mk_out=$(bash "$LIBSH" map-check "$mk/v" p "$@" 2>&1); mk_rc=$?; }
mk_want() {   # <rc> <text expected in the output> <what is broken otherwise>
    if [ "$mk_rc" -ne "$1" ]; then missing+="  $3 (exit $mk_rc, want $1)"$'\n'
    elif ! grep -qFe "$2" <<<"$mk_out"; then missing+="  $3 (no '$2' in the output)"$'\n'; fi
}
mkdir -p "$mk/v/p" "$mk/r/src" "$mk/r2"
printf -- '---\nproject: p\ntype: code\n---\n' > "$mk/v/p/_PROJECT.md"
mk_map
printf 'a\n' > "$mk/r/src/a.sh"; printf 'b\n' > "$mk/r/src/b.sh"; printf 'r\n' > "$mk/r/README.md"
printf 'z\n' > "$mk/r2/z.sh"
if git -C "$mk/r" init -q 2>/dev/null && git -C "$mk/r2" init -q 2>/dev/null && git -C "$mk/v" init -q 2>/dev/null; then
    git -C "$mk/r" remote add origin git@example.invalid:o/code.git
    mk_git "$mk/r" add -A; mk_git "$mk/r" commit -qm one; mk_git "$mk/r2" add -A; mk_git "$mk/r2" commit -qm one
    mk_one=$(git -C "$mk/r" rev-parse HEAD)
    mk_before=$(cat "$mk/v/p/architecture-map.md")
    mk_run "$mk/r"
    mk_want 2 'no revision recorded for code' "a map nobody checked against this repository was accepted"
    [ "$(cat "$mk/v/p/architecture-map.md")" = "$mk_before" ] || missing+="  a refusal to confirm still wrote into the map"$'\n'
    mk_run "$mk/r" --confirm
    mk_want 0 'confirmed at' "--confirm does not record"
    grep -qxFe "checked-code: $mk_one" "$mk/v/p/architecture-map.md" ||
        missing+="  the revision is not recorded under the name of the remote"$'\n'
    # The code stood still, or only prose the map does not name moved: stamped, unread.
    printf 'more\n' >> "$mk/r/README.md"; mk_git "$mk/r" commit -qam docs
    bash "$LIBSH" stamp-field "$mk/v/p/architecture-map.md" updated "$PF_ANCIENT" >/dev/null 2>&1
    mk_run "$mk/r"
    mk_want 0 'no code changed in code' "a map whose code did not change still has to be read"
    grep -qxFe "updated: $(date +%Y-%m-%d)" "$mk/v/p/architecture-map.md" || missing+="  a confirmed map is not stamped"$'\n'
    # The code moved: named in the map, not named, and new and uncommitted.
    mk_before=$(cat "$mk/v/p/architecture-map.md")
    printf 'x\n' >> "$mk/r/src/a.sh"; mk_git "$mk/r" commit -qam named
    mk_run "$mk/r"
    mk_want 2 'M  src/a.sh  map line 8' "a change in a file the map names does not point at its line"
    [ "$(cat "$mk/v/p/architecture-map.md")" = "$mk_before" ] || missing+="  a map whose code moved was stamped"$'\n'
    mk_run "$mk/r" --confirm
    printf 'x\n' >> "$mk/r/src/b.sh"; mk_git "$mk/r" commit -qam quiet
    mk_run "$mk/r"
    mk_want 2 'and 1 modified file(s) the map does not name' "a change in a file the map omits reads as no change"
    mk_run "$mk/r" --confirm
    mk_new=$(git -C "$mk/r" rev-parse HEAD)
    printf 'n\n' > "$mk/r/-new one.sh"
    mk_run "$mk/r"
    mk_want 2 'A  -new one.sh  (not in the map)' "an uncommitted new file is not seen"
    rm -f "$mk/r/-new one.sh"
    # One map, two repositories: confirming one says nothing about the other.
    mk_run "$mk/r2" --confirm
    printf 'y\n' >> "$mk/r/src/a.sh"; mk_git "$mk/r" commit -qam later
    mk_run "$mk/r2"; mk_want 0 'no code changed in r2' "the second repository of a project is not compared by its own key"
    mk_run "$mk/r";  mk_want 2 'src/a.sh' "a stamp made in one repository confirmed a commit in another"
    # A checkout behind the checked revision neither fails nor drags the record back.
    git -C "$mk/r" checkout -q --detach "$mk_one" 2>/dev/null
    mk_run "$mk/r"
    mk_want 0 'no code changed' "a checkout behind the checked revision is asked to re-read the map"
    grep -qxFe "checked-code: $mk_new" "$mk/v/p/architecture-map.md" || missing+="  an older checkout moved the recorded revision back"$'\n'
    bash "$LIBSH" stamp-field "$mk/v/p/architecture-map.md" checked-code 0123456789012345678901234567890123456789 >/dev/null 2>&1
    mk_run "$mk/r"; mk_want 2 'this checkout does not have' "an unknown revision reads as a confirmed map"
    # First run on a map that has a date and no revision: the last commit before that day.
    mk_map
    printf 'old\n' > "$mk/r2/z.sh"
    GIT_COMMITTER_DATE="2001-01-01T12:00:00" git -C "$mk/r2" -c user.email=t@t -c user.name=t -c commit.gpgsign=false \
        commit -qam old --amend --reset-author >/dev/null 2>&1
    mk_run "$mk/r2"; mk_want 0 'no code changed in r2' "a dated map without a revision is not compared from its date"
    # Refusals: the vault itself, no repository, no map.
    mk_run "$mk/v";  [ "$mk_rc" -eq 1 ] || missing+="  a vault given in place of the code was not refused (exit $mk_rc)"$'\n'
    mkdir -p "$mk/plain"
    mk_out=$(GIT_CEILING_DIRECTORIES="$mk" bash "$LIBSH" map-check "$mk/v" p "$mk/plain" 2>&1); mk_rc=$?
    mk_want 1 'not a git repository' "a folder without git was compared"
    rm -f "$mk/v/p/architecture-map.md"
    mk_run "$mk/r";  mk_want 1 'no architecture map' "a missing map was accepted"
else
    gap "map-check (check 71) — git could not init a fixture here"
fi
rm -rf "$mk"
grep -qE '^bash "\$BRAIN" map-check "\$VAULT" "\$PROJECT" "\$PWD"$' "$SCRIPT_DIR/commands/brain-save.md" ||
    missing+="  /brain-save never runs map-check — the command would exist and the step stay contradictory"$'\n'
if [ -n "$missing" ]; then
    fail "the architecture map is confirmed without evidence, or owed a reading that proves nothing" "$missing"
else
    pass "map-check stamps a map whose code stood still and refuses one whose code moved, per repository"
fi

echo -e "${BLUE}[2/3] Scripts${NC}"
for s in "$SCRIPT_DIR"/*.sh; do
    if bash -n "$s" 2>/dev/null; then
        pass "$(basename "$s"): syntax ok"
    else
        fail "$(basename "$s"): syntax error" "$(bash -n "$s" 2>&1)"
    fi
done

# ─── Install into a clean $HOME ──────────────────────────────────────────────
echo ""
echo -e "${BLUE}[3/3] Install into a clean \$HOME${NC}"
if [ "$FAST" = "1" ]; then
    echo -e "  ${YELLOW}—${NC} skipped (--fast)"
    gap "the install into a clean \$HOME (--fast was passed) — the release gate requires a full run"
else
    TMPHOME=$(mktemp -d)
    trap 'rm -rf "$TMPHOME"' EXIT

    if HOME="$TMPHOME" bash "$SCRIPT_DIR/install.sh" </dev/null >"$TMPHOME/install.log" 2>&1; then
        pass "install.sh ran non-interactively (exit 0)"
    else
        fail "install.sh failed in a clean \$HOME" "$(tail -5 "$TMPHOME/install.log")"
    fi

    missing=""
    for expected in \
        ".claude/skills/second-brain/SKILL.md" \
        ".claude/skills/second-brain/lib/brain.sh" \
        ".claude/skills/second-brain/lib/VERSION" \
        ".claude/commands/brain-setup.md" \
        ".claude/commands/brain-init.md" \
        ".claude/commands/brain-save.md" \
        ".claude/commands/brain-ingest.md" \
        ".claude/commands/brain-lint.md" \
        "Workspace/second-brain-vault/00-system/index.md" \
        "Workspace/second-brain-vault/00-system/connections.md" \
        "Workspace/second-brain-vault/00-shared/CRITICAL_FACTS.md" \
        "Workspace/second-brain-vault/00-shared/SOUL.md" \
        "Workspace/second-brain-vault/.gitignore"; do
        [ -f "$TMPHOME/$expected" ] || missing+="$expected"$'\n'
    done
    if [ -n "$missing" ]; then
        fail "install.sh did not create the expected files" "$missing"
    else
        pass "all 13 expected files are present"
    fi

    # update.sh over an install, twice — it must be idempotent
    if HOME="$TMPHOME" bash "$SCRIPT_DIR/update.sh" >/dev/null 2>&1 &&
       HOME="$TMPHOME" bash "$SCRIPT_DIR/update.sh" >/dev/null 2>&1; then
        pass "update.sh is idempotent (two runs in a row, exit 0)"
    else
        fail "update.sh fails over a fresh install"
    fi

    # Installed from an archive rather than a clone, `git describe` has nothing to read.
    # Both installers used to write the literal v1.0-dev there — shaped like a release,
    # naming none — and release-check matched stamps against it. Each must now write
    # `unknown`. The copy carries no .git, and GIT_CEILING_DIRECTORIES stops git from
    # finding a repository in a parent of the temp dir instead.
    nogit=$(mktemp -d); nghome=$(mktemp -d)
    tar -C "$SCRIPT_DIR" --exclude=./.git --exclude=./.venv -cf - . | tar -C "$nogit" -xf -
    ngv="$nghome/.claude/skills/second-brain/lib/VERSION"
    ng_missing=""
    [ -d "$nogit/.git" ] && ng_missing+="the archive copy still carries .git — the test would read a real version"$'\n'
    HOME="$nghome" GIT_CEILING_DIRECTORIES="$(dirname "$nogit")" bash "$nogit/install.sh" </dev/null >/dev/null 2>&1 ||
        ng_missing+="install.sh failed from an archive copy"$'\n'
    [ "$(head -1 "$ngv" 2>/dev/null)" = "unknown" ] ||
        ng_missing+="install.sh without git wrote VERSION '$(head -1 "$ngv" 2>/dev/null)', not 'unknown'"$'\n'
    rm -f "$ngv"
    HOME="$nghome" GIT_CEILING_DIRECTORIES="$(dirname "$nogit")" bash "$nogit/update.sh" >/dev/null 2>&1 ||
        ng_missing+="update.sh failed from an archive copy"$'\n'
    [ "$(head -1 "$ngv" 2>/dev/null)" = "unknown" ] ||
        ng_missing+="update.sh without git wrote VERSION '$(head -1 "$ngv" 2>/dev/null)', not 'unknown'"$'\n'
    rm -rf "$nogit" "$nghome"
    if [ -n "$ng_missing" ]; then
        fail "an install without git claims a version it does not have" "$ng_missing"
    else
        pass "an install without git writes VERSION 'unknown' (install.sh and update.sh)"
    fi

    # What is installed must match the repository byte for byte
    drift=""
    for cmd in brain-setup brain-init brain-save brain-ingest brain-lint; do
        cmp -s "$SCRIPT_DIR/commands/$cmd.md" "$TMPHOME/.claude/commands/$cmd.md" ||
            drift+="$cmd.md differs from the repository"$'\n'
    done
    cmp -s "$SCRIPT_DIR/SKILL.md" "$TMPHOME/.claude/skills/second-brain/SKILL.md" ||
        drift+="SKILL.md differs from the repository"$'\n'
    cmp -s "$SCRIPT_DIR/lib/brain.sh" "$TMPHOME/.claude/skills/second-brain/lib/brain.sh" ||
        drift+="lib/brain.sh differs from the repository"$'\n'
    [ -x "$TMPHOME/.claude/skills/second-brain/lib/brain.sh" ] ||
        drift+="lib/brain.sh was installed without the +x flag"$'\n'
    if [ -n "$drift" ]; then
        fail "the installed files do not match the sources" "$drift"
    else
        pass "the installed files are identical to the sources"
    fi
fi

# ─── Summary ─────────────────────────────────────────────────────────────────
echo ""
if [ -n "$GAPS" ]; then
    echo -e "${YELLOW}━━━ not verified by this run ━━━${NC}"
    printf '%s' "$GAPS" | sed 's/^/  · /'
    echo ""
    echo "  These are gaps in COVERAGE, not failures — the exit code is unaffected."
    echo "  A green above means the checks that ran found nothing, never that everything"
    echo "  was checked. Each line is a task: it needs another machine or another mode."
    echo ""
fi
if [ "$FAILED" -eq 0 ]; then
    echo -e "${GREEN}━━━ preflight passed: $PASSED checks ━━━${NC}"
    echo ""
    echo "  The mechanical part is clean. That does NOT mean a tag can be cut:"
    echo "  the soak rule requires /brain-lint --all on the live vault and at least"
    echo "  one session of use before tagging (see CLAUDE.md -> Release gate)."
    echo ""
    exit 0
else
    echo -e "${RED}━━━ preflight failed: $FAILED of $((PASSED + FAILED)) ━━━${NC}"
    echo ""
    exit 1
fi
