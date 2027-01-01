# memory-gc plugin

Weekly, human-adjudicated maintenance for Claude Code's file-based project memory
(the `MEMORY.md` index + one-fact-per-file directory under
`~/.claude/projects/<encoded-path>/memory/`).

Everything here follows one principle: **memory files have no git history, so no mutation
happens without a human approving it.** Both skills stop at a proposal table and apply only
the rows you approve.

## What's included

### `memory-gc` skill

A weekly "gardening" pass over the project memory:

1. **Lint** — mechanical consistency checks (`scripts/lint.sh`): dead/orphan index links,
   per-section entry budgets, overlong Durable lines (160 chars; 300 for `(bundle)` lines, configurable),
   whole-file size (20000 bytes, configurable up to 24000),
   work-log memories parked in Durable,
   90-day review-due bodies, overdue gc runs and ⏰ reminders.
2. **Triage** — every index entry is classified (ARCHIVE / MOVE / MERGE / UPDATE / PROMOTE /
   DELETE? / KEEP) with the body read before any proposal.
3. **Lesson extraction** — durable knowledge is distilled out of a memory *before* it is
   archived. Project memories die; lessons survive.
4. **Move, never delete** — archiving is `mv` into `archive/` plus an index line; deletion
   always requires explicit per-file permission.

Trigger it with `/memory-gc`, or by explicitly asking for project-memory maintenance —
"run memory gc", "triage the project memory", "is the project-memory index consistent?". Requests
that merely sound adjacent (cleaning up a repo, disk, or chat history) are not triggers.
And even an unintended activation is harmless by design: the pass stops at the proposal
table and mutates nothing without your per-row approval.

### `promote-knowledge` skill

Graduates *team-sharable* technical knowledge out of private memory into the repository's
shared docs (`CLAUDE.md` / `.claude/rules/` / `README` / `docs/`). A strict sharing filter
drops anything personal, machine-specific, or attribution-bound; output is uncommitted
working-tree edits only — you review the diff and commit yourself.

### SessionStart hook

Runs `lint.sh` at session start. With no argument the script derives the memory directory
from the current working directory — resolving a git worktree to its main repository path,
since all worktrees share the main repo's memory — and exits silently when none exists, so
the hook is a no-op in projects without memory. Findings appear as `MEMORY-LINT:` lines. The script always
exits 0 and never blocks a session.

## Install

```text
/plugin marketplace add tatsuya6502/cc-skills
/plugin install memory-gc@cc-skills
```

## Per-project configuration

`<memory-dir>/durable-allowlist.txt` (optional, one filename per line, `#` comments) lists
`project_*` memories allowed to stay in the Durable section — still-referenced facts about how
your team or its processes work. `lint.sh` itself only knows the universal
`project_memory_gc_log.md` default.

`<memory-dir>/gc-config.txt` (optional) moves the weekly gc off its default Monday and sizes
three lint checks for your index:

```text
# memory-gc per-project config
weekday=Friday
bundle_cap=600      # default 300 — cap for "(bundle)" Durable index lines
durable_budget=60   # default 45 — Durable entry budget
index_bytes=23000   # default 20000, maximum 24000 — whole-file byte threshold
```

With the file or a key absent, the defaults apply (Monday / 300 / 45 / 20000). A gc run writes
`next due` as the next occurrence of the configured day and names that day in the gc-log
index line. Raise `bundle_cap` when your bundle lines are faithful keyword lists that absorb
more memories than the default assumes (3–5); that does not move the whole-file byte
threshold. Raise `index_bytes` when the index is over the threshold but its lines are already
faithful keyword lists, with nothing left to condense. It buys headroom, not a fix for an index
that keeps growing: Claude Code loads only the
[first 25KB or 200 lines](https://code.claude.com/docs/en/memory) of `MEMORY.md`, whichever
comes first, so a value above 24000 is rounded down to 24000 and lint says so. Both files are
deliberately non-`.md` so they stay out of memory scans and recall.

## Sandbox behavior

If you run Claude Code with the Bash sandbox enabled, archive moves (`mkdir`/`mv` into the
memory directory) fail with "Read-only file system", and Claude reruns them with the sandbox
disabled — a per-run escalation that goes through your normal permission flow (a prompt in
Manual mode, the classifier in auto mode) and that the gc report calls out. This is expected and there is no per-path setting that avoids it: `~/.claude/projects/`
is one of the sandbox's built-in **protected paths**, and the
[sandboxing docs](https://code.claude.com/docs/en/sandboxing#protected-paths) state that an
`allowWrite` entry covering such a path does not lift the protection. The only setting that
would is `filesystem.disabled`, which turns off filesystem isolation for every path — not
worth it for a weekly `mv`, so the skill never suggests it and never edits `settings.json`.

In strict sandbox mode (`allowUnsandboxedCommands: false`) the rerun is refused; the skill
then reports which moves failed, leaves those index lines untouched, and stops. Claude's
Write/Edit tools go through the permission system rather than the sandbox, so creating new
memory files (lesson extraction, bundles) is unaffected either way.

## Requirements

Bash plus standard Unix tools (awk / grep / sed / stat / date). Works with both the GNU
(Linux) and BSD (macOS) userlands; strict-POSIX-only environments are not targeted.
