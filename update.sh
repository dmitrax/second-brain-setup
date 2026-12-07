#!/usr/bin/env bash
# update.sh — apply Second Brain skill changes to local Claude Code
# Run after editing SKILL.md or any commands/brain-*.md

set -e

SKILL_DIR="$HOME/.claude/skills/second-brain"
COMMANDS_DIR="$HOME/.claude/commands"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# --dirty: edit -> update.sh -> commit is the normal order, and without the suffix the
# stamp records `describe` from BEFORE the commit, lagging behind the code actually
# installed (measured 2026-08-03: -10-g34f5287 against the real -12-g9a657fe).
# No git (a package downloaded as an archive): say `unknown`, never invent a release.
# The literal `v1.0-dev` stood here until v1.10.0 and read as a real version downstream.
VERSION=$(git -C "$SCRIPT_DIR" describe --tags --always --dirty 2>/dev/null || echo "unknown")

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}━━━ Second Brain — applying $VERSION ━━━${NC}"
echo ""

mkdir -p "$SKILL_DIR" "$COMMANDS_DIR"

# SKILL.md
if [ -f "$SCRIPT_DIR/SKILL.md" ]; then
    cp "$SCRIPT_DIR/SKILL.md" "$SKILL_DIR/SKILL.md"
    echo -e "  ${GREEN}✓${NC} SKILL.md → $SKILL_DIR/"
else
    echo -e "  ${YELLOW}!${NC} SKILL.md not found — skipping"
fi

# lib/ — the deterministic helpers the prompts call. Must land before the commands
# that reference it: a command file pointing at a missing brain.sh is worse than an
# un-updated one, because its guard silently degrades to "CLI unavailable".
if [ -f "$SCRIPT_DIR/lib/brain.sh" ]; then
    mkdir -p "$SKILL_DIR/lib"
    cp "$SCRIPT_DIR/lib/brain.sh" "$SKILL_DIR/lib/brain.sh"
    chmod +x "$SKILL_DIR/lib/brain.sh"
    # Write the version next to the script: without it the installed system does not
    # know its own version and cannot warn that it lags behind the vault.
    printf '%s\n' "$VERSION" > "$SKILL_DIR/lib/VERSION"
    echo -e "  ${GREEN}✓${NC} lib/brain.sh + VERSION ($VERSION) → $SKILL_DIR/lib/"
else
    echo -e "  ${YELLOW}!${NC} lib/brain.sh not found — commands will fall back to no-CLI"
fi

# Commands
UPDATED=0
for cmd in brain-setup brain-init brain-save brain-ingest brain-lint; do
    src="$SCRIPT_DIR/commands/$cmd.md"
    if [ -f "$src" ]; then
        cp "$src" "$COMMANDS_DIR/$cmd.md"
        echo -e "  ${GREEN}✓${NC} /brain-${cmd#brain-} → $COMMANDS_DIR/"
        UPDATED=$((UPDATED + 1))
    else
        echo -e "  ${YELLOW}!${NC} $cmd.md not found — skipping"
    fi
done

echo ""
echo -e "${GREEN}━━━ Done: $UPDATED commands + SKILL.md applied ━━━${NC}"
echo ""
echo "  Version: $VERSION"
echo "  Restart active Claude Code sessions to pick up changes."
echo ""

# Remind about the vault if this was a breaking change.
# `|| true` is required: under `set -e` a bare assignment from a command that routinely
# exits non-zero (no exact tag — the normal state) aborts the script. The call used to
# sit inside an `if`, which forgave it; taking it out of the pipeline exposed that.
exact_tag=$(git -C "$SCRIPT_DIR" describe --tags --exact-match 2>/dev/null || true)
if grep -q "^v[0-9]*\.0" <<<"$exact_tag"; then
    echo -e "${YELLOW}⚠️  Major version detected.${NC}"
    echo "   Check migration guide before using on existing vaults."
    echo ""
fi
