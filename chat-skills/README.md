# Chat Skills

📖 [Читать на русском](README_RU.md)

Skills for Claude.ai — complement the Claude Code slash commands
from the main second-brain-setup system.

Unlike `commands/brain-*.md` (which run inside Claude Code),
these skills work in any Claude chat, Claude.ai Projects, and Cowork.

## Available skills

### brain-onboard

Onboards any project into the Second Brain system without opening Claude Code.

Invoke in any chat that has project context — the skill scans the conversation,
asks only for missing info, and generates a complete ready-to-use file package:
`CLAUDE.md`, `_PROJECT.md`, `taskboard.md`, a setup script, and — for code and mixed
projects — `architecture-map.md`.

**Install:** upload the ready-made `brain-onboarding/brain-onboard.zip` to Claude.ai → Customize → Skills  
**Trigger:** Slash command — `/brain-onboard`  
**Works in:** regular chats, Claude.ai Projects, Cowork

**When to use:**
- You have been working on a project in chat and want to move to Claude Code
- You have an existing project on disk and want to connect it to the vault
- You want a fully filled CLAUDE.md instead of the generic `/brain-init` template

**Relation to brain-init:**  
`/brain-init` creates a generic project structure from inside Claude Code.  
`/brain-onboard` creates the same structure but with real content extracted
from the conversation — use it when you have project context in a chat.

## Adding more skills

Each skill lives in its own subfolder with a `SKILL.md` (required) and `LICENSE.txt`,
plus the zip that is actually uploaded to Claude.ai → Customize → Skills. Its entries sit
under the skill's folder name, and the release gate checks that the zipped `SKILL.md` is
identical to the source — so after editing `SKILL.md`, rebuild the zip from `chat-skills/`:

```bash
cd chat-skills && rm -f brain-onboarding/brain-onboard.zip \
  && python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED); [z.write(f) for f in sys.argv[2:]]; z.close()' \
       brain-onboarding/brain-onboard.zip brain-onboarding/SKILL.md brain-onboarding/LICENSE.txt
# or, where `zip` is installed (stock Debian has none):
# zip brain-onboarding/brain-onboard.zip brain-onboarding/SKILL.md brain-onboarding/LICENSE.txt
```

```
chat-skills/
    [skill-name]/
        SKILL.md      ← must start with YAML frontmatter (name + description)
        LICENSE.txt
        <name>.zip    ← what is uploaded; rebuilt after every SKILL.md change
```
