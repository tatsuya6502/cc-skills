---
name: memory-gc
description: >
  Weekly, human-adjudicated garbage-collection pass over Claude Code's file-based project memory
  (MEMORY.md index + one-fact-per-file directory). Use whenever the user asks to run memory gc,
  clean up / tidy / triage project memory, check memory
  consistency ("is the memory consistent?", "is the index out of sync?"), asks why a memory was not
  recalled, or when the gc log's next-due date has passed (offer to run it). Also covers quick
  lint-only checks — run scripts/lint.sh without the full pass. Proposes all changes in a triage
  table FIRST and applies them only after the user approves in this conversation; never deletes
  files without explicit permission.
---

# memory-gc

Weekly gardening pass for the project memory. The design adapts batch-dedup / TTL-cleaner /
tier-promotion ideas from agent-memory systems to a file-based store with **human adjudication**
instead of LLM-automatic merge (files here have no git history — a wrong merge or delete is
unrecoverable, so a person approves every mutation).

## Ground rules

- **Memory dir** = the path shown in this session's "Memory" section of the system prompt. Never
  compute the encoded path from cwd yourself — worktrees share the main repo's memory dir and
  hand-encoding gets this wrong.
- **Move, never delete.** Archiving = `mv` into `archive/` + a line in `archive/INDEX.md`. Deleting
  a file requires the user's explicit permission for that specific file, every time.
- **Never overwrite an existing destination.** Files here have no git history, so a clobbered
  body is gone for good. Before writing an extraction/bundle file or `mv`-ing into `archive/`,
  check whether the destination path already exists; if it does, stop and propose a merge or a
  renamed slug instead of writing. Use `mv -n` (no-clobber) for the archive moves.
- **Markers are hints, not verdicts.** Measured on the 2026-07-12 initial pass: of 33 index lines
  carrying DONE/✅/closed markers, fewer than half were actually archivable — most were
  "✅ done + remaining PR/prod-apply" or carried durable warnings. Always read the body before
  proposing anything. Grep can nominate candidates; it cannot adjudicate them.
- **Index lines stay lean**: English, one line per memory, under ~500 characters anywhere in the
  index. Durable lines are held to a tighter, lint-enforced 160 characters; bundle lines (link
  title carries `(bundle)`, see Theme bundling) get the bundle cap — 300 by default,
  `bundle_cap=` in `gc-config.txt` overrides it (see Step 6). Exempt only when the link target
  is in the Durable allowlist (which includes the gc log by default). Active/Backlog lines are not
  length-checked. Running
  history belongs in the memory body; if an index line has grown into a changelog, first confirm
  the body contains the details (append them if not), then condense the line.
- **Durable is not a work-log shelf.** A `project_*` memory may sit in Durable only when it
  records a still-referenced fact about how the team or its processes work — e.g.
  `team_remote_flextime`, `deploy_approval_policy`, `memory_gc_log`. The exemption
  list is per-project data, so it lives in `<memory-dir>/durable-allowlist.txt` (one filename
  per line, `#` comments; deliberately not a `.md` so it stays out of the memory scans and
  recall — the same pattern `gc-config.txt` follows, see Step 6) — lint.sh itself carries
  only the universal `project_memory_gc_log.md` default and
  must never hardcode project-specific names (it is one global script serving every project
  on the machine). Extend the allowlist only with the user's OK. Work-log-derived
  project memories go through Step 3 (lesson extraction) and are then ARCHIVED. Extraction is
  the *precondition* of the archive, not an alternative to it — once the lessons are out, the
  source body moves to `archive/`. Demoting a work log into Durable is not an escape hatch.
- **Sandbox note**: Bash writes to the memory dir (`mkdir`/`mv`) fail with "Read-only file
  system" under the Bash sandbox, because `~/.claude/projects/` is one of the sandbox's
  built-in *protected paths*. The remedy is per-run: rerun the failing command with the
  sandbox disabled — it goes through the regular permission flow (a prompt in Manual mode,
  the classifier in auto mode) — and say in the report that the move ran unsandboxed. Do not ask the user to run the command themselves — hand-typed moves invite
  mistakes in a directory with no git history. Under strict sandbox mode
  (`allowUnsandboxedCommands: false`) the rerun is refused; then report which moves failed,
  leave their index lines untouched, and stop — do not improvise workarounds.
  If the user asks how to stop these prompts permanently, give them the facts rather than a
  setting: a protected path cannot be exempted — no `allowWrite` entry or `Edit` allow rule
  lifts the protection (see "Protected paths" in https://code.claude.com/docs/en/sandboxing).
  The only setting that would is `filesystem.disabled`, which turns off filesystem isolation
  for *every* path, so do not recommend it. Never edit `settings.json` for the user. The
  Write/Edit tools go through the permission system, not the sandbox, so writing new memory
  files is unaffected either way.
- **Token economy**: when more than ~10 bodies need reading, delegate the reads to one subagent
  (Sonnet/Opus) that returns per-file: status, pending items (verbatim), durable knowledge,
  archive-safety verdict. Keep the final adjudication in the main session.

## Procedure

### Step 0 — Lint (mechanical checks, no judgment)

```bash
bash <this-skill's-directory>/scripts/lint.sh <memory-dir>
```

Silent output = clean. Findings are prefixed `MEMORY-LINT:`. Multi-file findings (long lines,
review-due, misplaced project_*) are aggregated into one line per check so the SessionStart hook
stays compact — during a gc pass, unpack those lists into per-file triage rows. The plugin ships
a SessionStart hook that runs this script automatically (no argument: it derives the memory dir
from cwd and stays silent when there is none), so during a gc run this mainly re-confirms state
before and after applying changes.

Heads-up for the first run on an established memory set: expect a large pass, not a quick lint
fix. A memory directory that predates this skill has never met the Durable line-length or
section-budget rules, so the first lint can flag most Durable lines at once — the remedy is a
full bundling/condensing session (Step 2's MERGE rows and theme bundling below). Subsequent
weekly runs are small.

### Step 1 — Metrics

Report and compare against the previous run (recorded in `project_memory_gc_log.md`):
live file count, MEMORY.md lines and bytes, archive count, count of lines per section.

### Step 2 — Triage

Walk every index entry. For each candidate (marker hit, stale date, wrong section, or anything
lint flagged), read the body, then classify:

| Proposal | Meaning |
|---|---|
| ARCHIVE | Fully done / superseded / externally tracked; nothing pending owned by this memory |
| MOVE | Wrong section (e.g., done-ish work sitting in Active; durable fact stuck in Active) |
| MERGE | Duplicate or contradicting pair — propose the merged text. Theme bundling (below) is also proposed as MERGE rows |
| UPDATE | Body or index line is factually stale (verify external state first: `gh pr view` for PR memories, etc. — needs sandbox off) |
| PROMOTE | Team-sharable technical knowledge nominated for graduation into repo docs. gc only *nominates* — the promotion itself runs as a separate promote-knowledge pass with its own sharing filter, so err on the side of nominating |
| DELETE? | Self-obsoleting memory past its purpose (reminders after handoff). Requires explicit user OK |
| KEEP | Candidate examined, stays as is — record why so next gc skips the re-read |

TTL guidelines (from the maintenance plan):

- project + DONE ≥14 days (or handed off to a GitHub Issue/PR): propose ARCHIVE.
- Epics: keep until the epic closes, then extract lessons → ARCHIVE.
- ⏰ reminders: past-due must be flagged to the user, never silently archived.
- Evaluations: keep in Durable with a re-eval date; archive when superseded.
- feedback / reference / lesson (and allowlisted Durable project facts): body mtime > 90 days
  triggers a **4-way review** — the point is that "durable" is a claim to re-verify, not a
  permanent exemption. lint.sh lists the candidates (`review due (mtime >90d)`). For each one:
  - **still true** → append `reviewed: YYYY-MM-DD — still true` as the body's last line (the
    write refreshes mtime, deferring it one cycle); no index change needed.
  - **PROMOTE** → nominate for promote-knowledge (see triage table).
  - **MERGE** → fold into a sibling or theme bundle.
  - **ARCHIVE** → no longer true or no longer worth its index line.
- Index line over its lint cap (160 chars, or the bundle cap for a `(bundle)` line): UPDATE —
  rewrite the line (a bundle line becomes a keyword hook, see Theme bundling) after confirming
  every fact dropped from the line is in the body. Lint reports these aggregated; one UPDATE row
  per file. Exception: a bundle line that already *is* a keyword hook (no sentences, dates or
  history left to drop) and is still over the cap is not a line problem but a cap problem —
  propose raising `bundle_cap=` in `gc-config.txt` instead (Theme bundling explains why).
- Index over the whole-file byte threshold (20000, or `index_bytes=`): condense, archive, bundle
  and promote first. Exception: when the lines already are faithful keyword hooks and nothing is
  left to condense without dropping trigger words, propose setting `index_bytes=` in
  `gc-config.txt` (up to 24000) instead of shaving trigger words (see Step 6).
- Dated work-log memories: always ARCHIVE candidates.

### Step 3 — Lesson extraction (before archiving)

Scan each ARCHIVE candidate's body for ⚠️ / ⛔ / "Lesson" / hard-won config facts. Anything still
useful after the task dies gets its own file BEFORE the archive move:

- `lesson_<slug>.md` (metadata type: feedback) for failure-derived rules, using:

  ```markdown
  **Failure:** what went wrong, dated
  **Why:** root cause
  **How to apply:** the rule going forward (⛔ for hard prohibitions)
  Extracted YYYY-MM-DD (memory gc) from [[source-memory]] — details in archive/.
  ```

- `reference_<slug>.md` for procedures/config facts.

Project memories die; lessons survive.

### Step 4 — Present the proposal table and STOP

Show one table: `# | memory | section | proposal | reason (1 line)` — most impactful first,
KEEPs collapsed at the bottom. Then stop and ask the user to approve / veto per row (or
"all except N"). Do not touch any file before this. If running non-interactively (no user
available), output the table as the deliverable and apply nothing.

### Step 5 — Apply approved rows only

1. `mkdir -p <memory-dir>/archive` and `mv` approved files (rerun with the sandbox disabled
   when the sandbox refuses the write — see the sandbox note in the ground rules).
2. Append one line per file to `archive/INDEX.md`: `- [Title](file.md) — final state (archived YYYY-MM-DD)`.
3. Update MEMORY.md: remove archived lines, add extraction lines to Durable, apply approved
   MERGE/UPDATE/section moves. Keep untouched lines verbatim — churn hides real changes.
4. Re-run lint.sh; it must come back clean.
5. Report before/after metrics.

### Step 6 — Record the run

Update `project_memory_gc_log.md` (create from the template below if missing — the template
shows the Monday default; the weekday word follows the config, see below) AND its index line.
The index line must carry both dates — the SessionStart hook and other sessions read it there:

```text
- [memory-gc log](project_memory_gc_log.md) — Weekly gc (Mondays, manual). last run: YYYY-MM-DD; next due: YYYY-MM-DD. If today > next due, remind the user to run /memory-gc.
```

next due = the next occurrence of the gc weekday after the run date. The gc weekday defaults
to Monday; an optional `<memory-dir>/gc-config.txt` overrides it, and the same file holds the
three per-project size knobs that lint.sh reads:

```text
# memory-gc per-project config
weekday=Friday
bundle_cap=600      # default 300 — cap for "(bundle)" Durable index lines (lint check 7)
durable_budget=60   # default 45 — Durable entry budget (lint check 5)
index_bytes=23000   # default 20000, maximum 24000 — whole-file byte threshold (lint check 6)
```

With the file or a key absent, behavior is unchanged (Monday / 300 / 45 / 20000); a size value
that is not a positive integer is ignored. The weekday word in the index line ("Mondays")
follows the configured day so the line stays self-describing. Like `durable-allowlist.txt`
(ground rules), this is per-project data in a deliberately non-`.md` file, keeping it out of
the memory scans and recall. Change a knob only with the user's OK, and record the new value and
the reason in the gc log body.

`index_bytes=` differs from the other two knobs because it sits just under a real limit: Claude
Code loads only the first 25KB or 200 lines of MEMORY.md, whichever comes first, and drops the
rest (https://code.claude.com/docs/en/memory). 24000 is therefore a ceiling that cannot be
raised — lint rounds a higher value down to it and says so. Raising the knob buys headroom, not
a fix: if the index keeps growing, it reaches the ceiling too, and from there the only remedies
are archiving, splitting or merging bundles, and promoting knowledge out of memory. Say so when
proposing it.

In the body, append one line per run:
`YYYY-MM-DD: archived N, extracted M lessons, nominated P for promotion, index X lines / Y KB (was X'/Y'). Notes: ...`

List the approved PROMOTE nominations by name in the gc log body — they are the input queue for
the next promote-knowledge run, and that run may happen in a different session.

## Index layout (target state)

```markdown
# Memory Index
## Active — in-progress work                                 ≤22 entries
## Backlog & ideas — not started / on hold                   ≤10 entries
## Durable — evaluations / lessons / feedback / reference    ≤45 entries (durable_budget=)
## Archived
- Completed items live in [archive/](archive/INDEX.md) — not auto-loaded.
```

Every entry belongs to exactly one section; nothing below the Archived pointer. Only Active
lines may contain "next actions". New memories written by other sessions often get appended to
the bottom of the file — lint flags these; re-file them into the right section.

The per-section budgets and the whole-file byte threshold (20000, `index_bytes=` overrides it up
to 24000) are the primary size signals (lint enforces both); the line count is auxiliary. On a
mature index it is bytes, not entry count, that hit the harness's 25KB read limit, and
overlong bundle lines are the usual byte consumer. The index is loaded into every session, so
each line is a recurring token cost — a line has to earn its keep.

### Theme bundling (Durable)

Recall reads **only MEMORY.md**. Verified experimentally 2026-08-16 and re-verified 2026-10-10
(Claude Code 2.1.296): a planted memory file with a unique trigger word in its `description:`
was never recalled while unindexed — in the 2026-10-10 run the new session found it only because
the lint hook's orphan warning named the file and the model then grepped for it. The harness's
own memory instructions describe `description:` as an input to recall, but that was not
observed, so do not rely on it. (Harness-version-dependent — if the recall mechanism changes,
re-verify before relying on this.) Two consequences:

- A memory dropped from the index is effectively lost. Never split the index into hot/cold
  tiers — the "cold" tier would be invisible.
- Several single-fact Durable lines on one theme can be bundled into ONE themed file with ONE
  index line. This is safe **only if the index line keeps every trigger word** from the lines it
  replaces: the index line is the sole recall surface, so a dropped keyword is a lost recall
  path.

A bundle line keeps those trigger words as a **keyword list**, not as a compressed copy of the
bodies: topic terms and identifiers separated by semicolons — no sentences, dates, explanations
or running history (those live in the bundle body). An identifier that is itself a trigger word
(a flag name, a constant, a version) stays. Mark bundle lines by putting
`(bundle)` in the link title; lint holds them to the bundle cap instead of 160 — 300 by
default, which fits a faithful keyword list for 3–5 absorbed memories (≈220 chars). A bundle
line over the cap is one of two things, and the body tells you which:

- It still carries sentences, dates, values or history → it has turned into a body copy.
  Propose an UPDATE row that rewrites it as a keyword hook, after confirming every fact dropped
  from the line is in the body.
- It already is a keyword hook and is over the cap only because it absorbed more memories than
  the default assumes (a real index seen 2026-10-10 bundled 6–22 facts per line; 13 of its 17
  faithful hooks measured 304–567 chars) → the cap is wrong for this project, not the line.
  Propose setting `bundle_cap=` in `gc-config.txt` (Step 6) to a value the longest faithful
  hook fits under. The line cap and the Durable entry budget are proxies for the whole-file
  byte threshold, which `bundle_cap=` does not move, so raising the cap is safe while the index
  is under it (over it, see `index_bytes=` in Step 6). Dropping trigger words to fit
  is NOT a fix — each one is a lost recall path — and neither is moving them into
  `description:`, which removes them from the only recall surface.
  Splitting an oversized bundle into two themes is fine when it reads better; if that pushes
  Durable past its entry budget, `durable_budget=` is the matching knob.

Propose each bundling as MERGE rows in the triage table (one row per absorbed memory) and apply
only after approval. Mechanics follow "move, never delete": write the new bundle file (one
theme, full bodies merged, `[[old-name]]` back-links kept), then `mv` the absorbed originals
into `archive/` with INDEX.md lines noting "merged into <bundle>". Sizing guideline from a real
2026-08-16 pass: bundles of 3–5 same-theme lines each collapsed ≈19 index lines into 5.
