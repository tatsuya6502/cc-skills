#!/usr/bin/env bash
# memory-gc lint — mechanical consistency checks over a Claude Code project-memory directory.
# Usage: lint.sh [memory-dir]
#   No argument: derive the dir from $PWD (SessionStart-hook mode); exit silently if none exists.
# Output: findings prefixed "MEMORY-LINT:"; no output = clean. Always exits 0 (never blocks a session).
# Multi-file findings are aggregated into one line per check to keep hook output compact.

set -u
# Prefer a UTF-8 locale so text tools treat Durable lines (which may contain Japanese) as
# characters. C.UTF-8 is glibc-only (older macOS lacks it; macOS offers en_US.UTF-8), so
# auto-pick the first one available and fall back to C. The line-length check (7) does not
# depend on this: it counts characters itself (see nchars there).
utf8_loc() {
  for l in C.UTF-8 en_US.UTF-8; do
    if LC_ALL=$l locale charmap 2>/dev/null | grep -qi '^utf-8$'; then
      printf '%s\n' "$l"; return
    fi
  done
  printf 'C\n'
}
export LC_ALL=$(utf8_loc)

# .md link targets from stdin: "](slug.md)" -> "slug.md".
# POSIX grep/sed only — BSD grep (macOS) has no -P / \K support.
md_links() { grep -oE '\]\([^)]+\.md\)' | sed -e 's/^..//' -e 's/.$//'; }

# project_* memories allowed to live in Durable: still-referenced team/process facts.
# This script is global (one copy serves every project on the machine), so it carries NO
# per-project data: the built-in default covers only the gc log, which this skill creates in
# every project. Project-specific exemptions live in <memory-dir>/durable-allowlist.txt
# (one filename per line, '#' comments) — merged below after the memory dir is resolved.
# Extend an allowlist only with the user's OK (keep in sync with the SKILL.md ground rule).
DURABLE_PROJECT_ALLOWLIST="project_memory_gc_log.md"

MEMDIR="${1:-}"
if [ -z "$MEMDIR" ]; then
  # Hook mode: derive the encoded project dir from cwd. Memory lives under the MAIN
  # repository path (shared by all of its worktrees), so resolve a linked worktree's
  # cwd to the main worktree root before encoding ("git worktree list" always prints
  # the main worktree first). Fall back to $PWD outside git.
  ROOT=$(git worktree list --porcelain 2>/dev/null | head -1 | sed 's/^worktree //')
  [ -n "$ROOT" ] || ROOT="$PWD"
  ENC=$(printf '%s' "$ROOT" | sed 's|[^A-Za-z0-9]|-|g')
  MEMDIR="$HOME/.claude/projects/${ENC}/memory"
  if [ ! -d "$MEMDIR" ] && [ "$ROOT" != "$PWD" ]; then
    # The registered project may be the cwd itself (e.g. a project rooted in a
    # subdirectory of the repo) — try the plain cwd encoding before going silent.
    ENC=$(printf '%s' "$PWD" | sed 's|[^A-Za-z0-9]|-|g')
    MEMDIR="$HOME/.claude/projects/${ENC}/memory"
  fi
  [ -d "$MEMDIR" ] || exit 0
fi

IDX="$MEMDIR/MEMORY.md"
if [ ! -f "$IDX" ]; then
  echo "MEMORY-LINT: MEMORY.md missing in $MEMDIR"
  exit 0
fi

cd "$MEMDIR" || exit 0
TODAY=$(date +%F)

# Merge the per-project Durable allowlist, if present. Non-.md on purpose: the file is lint
# config, not a memory — it must stay out of the *.md scans, the index, and recall.
if [ -f durable-allowlist.txt ]; then
  extra=$(awk '{sub(/\r$/,"")} /^[[:space:]]*#/ {next} NF {print $1}' durable-allowlist.txt | tr '\n' ' ')
  DURABLE_PROJECT_ALLOWLIST="$DURABLE_PROJECT_ALLOWLIST $extra"
fi

# Per-project size knobs from gc-config.txt (same key=value file that holds weekday=, which
# only the skill reads). Defaults match the behaviour before each key existed:
#   bundle_cap=300      cap for "(bundle)" Durable lines (check 7); 300 assumes 3-5 absorbed
#                       memories — an index whose bundles absorb 6-22 facts each needs more
#   durable_budget=45   Durable entry budget (check 5)
#   index_bytes=20000   whole-file byte threshold (check 6), clamped to INDEX_BYTES_MAX
# The first two are proxies for the real limit: Claude Code loads only the first 25KB or 200
# lines of MEMORY.md, whichever comes first, and drops the rest
# (https://code.claude.com/docs/en/memory). index_bytes= only moves the warning, not that limit,
# so it is clamped below it: a project must not be able to silence this check while its
# index is being truncated, and the gap leaves room for the entries sessions add between two gc runs.
# Only positive integers of at most 9 digits are accepted (larger values would overflow the
# shell's `[ -gt ]`); anything else leaves the default in place.
BUNDLE_CAP=300
DURABLE_BUDGET=45
INDEX_BYTES_DEFAULT=20000
INDEX_BYTES_MAX=24000
INDEX_BYTES_CFG=""   # the configured value; empty = absent or invalid, so the default applies
cfg_int() {   # cfg_int <key> <default> — last matching "key=value" line wins; "# ..." comments
  v=$(awk -F= -v k="$1" '{sub(/\r$/,""); sub(/#.*/,"")} NF < 2 {next}   # (inline too) are dropped
        { key=$1; gsub(/[[:space:]]/,"",key); val=$2; gsub(/[[:space:]]/,"",val) }
        NF==2 && key==k && val ~ /^[0-9]+$/ && length(val) <= 9 && val+0 > 0 {out=val} END {print out}' gc-config.txt 2>/dev/null)
  printf '%s\n' "${v:-$2}"
}
if [ -f gc-config.txt ]; then
  BUNDLE_CAP=$(cfg_int bundle_cap 300)
  DURABLE_BUDGET=$(cfg_int durable_budget 45)
  INDEX_BYTES_CFG=$(cfg_int index_bytes "")
fi

# 1. Orphan files: live memories not referenced anywhere in the index
for f in *.md; do
  [ "$f" = "MEMORY.md" ] && continue
  [ -e "$f" ] || continue
  grep -qF "($f)" MEMORY.md || echo "MEMORY-LINT: orphan (not indexed): $f"
done

# 2. Dead links: index references to files that do not exist
md_links < MEMORY.md | sort -u | while read -r f; do
  [ -f "$f" ] || echo "MEMORY-LINT: dead index link: $f"
done

# 3. Entries appended below the '## Archived' pointer (misfiled additions by other sessions)
awk '/^## Archived/{a=1;next} a && /^- \[/{print "MEMORY-LINT: entry below Archived section (re-file it): " substr($0,1,80)}' MEMORY.md

# 4. Archived files missing from archive/INDEX.md
if [ -d archive ]; then
  for f in archive/*.md; do
    [ -f "$f" ] || continue   # unmatched glob leaves the literal 'archive/*.md'
    b=$(basename "$f")
    [ "$b" = "INDEX.md" ] && continue
    grep -qF "($b)" archive/INDEX.md 2>/dev/null || echo "MEMORY-LINT: archived file not in archive/INDEX.md: $b"
  done
fi

# 5. Per-section entry budgets (primary size signal): Active ≤22 / Backlog ≤10 / Durable ≤45
#    (Durable budget overridable via durable_budget= in gc-config.txt)
awk -v db="$DURABLE_BUDGET" '
  /^## Active/   {s="Active";  next}
  /^## Backlog/  {s="Backlog"; next}
  /^## Durable/  {s="Durable"; next}
  /^## Archived/ {s="";        next}
  s != "" && /^- \[/ {c[s]++}
  END {
    if (c["Active"]  > 22) print "MEMORY-LINT: Active section has "  c["Active"]  " entries (>22 budget) — finish or archive work items"
    if (c["Backlog"] > 10) print "MEMORY-LINT: Backlog section has " c["Backlog"] " entries (>10 budget) — prune stale ideas"
    if (c["Durable"] > db+0) print "MEMORY-LINT: Durable section has " c["Durable"] " entries (>" db " budget) — bundle / promote / archive"
  }' MEMORY.md

# 6. Whole-file size. Bytes are what hits the harness read limit in practice, so the byte check
#    is a primary signal alongside the per-section budgets; the line count stays auxiliary.
#    The finding names where its limit came from, and offers index_bytes= only while there is
#    room left to raise it.
lines=$(wc -l < MEMORY.md); bytes=$(wc -c < MEMORY.md)
[ "$lines" -gt 120 ] && echo "MEMORY-LINT: MEMORY.md is $lines lines (>120, auxiliary) — consider running /memory-gc"
index_bytes=${INDEX_BYTES_CFG:-$INDEX_BYTES_DEFAULT}
if [ "$index_bytes" -gt "$INDEX_BYTES_MAX" ]; then
  echo "MEMORY-LINT: index_bytes=$index_bytes in gc-config.txt is above the maximum $INDEX_BYTES_MAX (Claude Code loads only the first 25KB or 200 lines of MEMORY.md) — using $INDEX_BYTES_MAX"
  index_bytes=$INDEX_BYTES_MAX
fi
if [ "$bytes" -gt "$index_bytes" ]; then
  limit=">$index_bytes"
  [ -n "$INDEX_BYTES_CFG" ] && limit="$limit, index_bytes= in gc-config.txt"
  if [ "$index_bytes" -lt "$INDEX_BYTES_MAX" ]; then
    remedy="compact overlong index lines (see the line-length findings) or run /memory-gc — or, if every line already is a keyword hook, raise index_bytes in gc-config.txt (maximum $INDEX_BYTES_MAX)"
  else
    remedy="run /memory-gc to archive, bundle or promote entries; index_bytes is already at its maximum"
  fi
  echo "MEMORY-LINT: MEMORY.md is $bytes bytes ($limit; Claude Code drops everything after 25KB or 200 lines) — $remedy"
fi

# Collect Durable-section entry lines / file links once for checks 7-9
DURABLE_LINES=$(awk '/^## Durable/{d=1;next} /^## /{d=0} d && /^- \[/' MEMORY.md)
DURABLE_FILES=$(printf '%s\n' "$DURABLE_LINES" | md_links | sort -u)

# 7. Durable index lines over their cap — running-history leaking into the index.
#    Plain lines: 160 chars. Bundle lines (link title contains "(bundle)"): BUNDLE_CAP chars
#    (300 unless gc-config.txt says otherwise) — a bundle line must keep every trigger word of
#    the memories it replaced (recall reads only MEMORY.md), but as a keyword list, not as a
#    compressed copy of the bodies; 3-5 bundled memories fit in ~220 chars. Exempt: lines whose link target is in the Durable project allowlist (those index
#    lines are template-mandated or user-adjudicated — e.g. the gc-log line must carry both dates
#    plus the reminder sentence, which alone exceeds 160 chars).
long=""
longbundle=""
while IFS= read -r line; do
  [ -n "$line" ] || continue
  cap=160; isbundle=0
  title=${line%%"]("*}   # link title = text before the first "](" — "(bundle)" elsewhere in the line gets the plain cap
  if [ "$title" != "$line" ]; then
    case "$title" in *"(bundle)"*) cap=$BUNDLE_CAP; isbundle=1 ;; esac
  fi
  slug=$(printf '%s' "$line" | md_links | head -1)
  if [ -n "$slug" ]; then   # guard: an empty slug must not match allowlist padding
    case " $DURABLE_PROJECT_ALLOWLIST " in
      *" $slug "*) continue ;;
    esac
  fi
  # Count characters, not bytes, regardless of locale: drop UTF-8 continuation bytes
  # (0x80-0xBF) and count what is left. Octal ranges in tr are POSIX, so this works on
  # GNU and BSD even when utf8_loc had to fall back to C.
  nchars=$(printf '%s' "$line" | LC_ALL=C tr -d '\200-\277' | wc -c | tr -d ' ')
  if [ "$nchars" -gt "$cap" ]; then
    if [ "$isbundle" -eq 1 ]; then
      longbundle="$longbundle ${slug:-<no-link>}"
    else
      long="$long ${slug:-<no-link>}"
    fi
  fi
done <<EOF
$DURABLE_LINES
EOF
[ -n "$long" ] && echo "MEMORY-LINT: Durable line(s) >160 chars (move history into the body):$long"
[ -n "$longbundle" ] && echo "MEMORY-LINT: Durable bundle line(s) >$BUNDLE_CAP chars (rewrite as a keyword hook; confirm every dropped fact is in the body — or, if the line already is a keyword hook, raise bundle_cap in gc-config.txt):$longbundle"

# 8. Work-log project_* resident in Durable (outside the allowlist) — extract lessons, then archive
misplaced=""
for f in $DURABLE_FILES; do
  case "$f" in
    project_*)
      case " $DURABLE_PROJECT_ALLOWLIST " in
        *" $f "*) ;;
        *) misplaced="$misplaced $f" ;;
      esac
      ;;
  esac
done
[ -n "$misplaced" ] && echo "MEMORY-LINT: work-log project_* in Durable (extract lessons → archive):$misplaced"

# 9. Durable bodies untouched for >90 days — due for the 4-way review
#    (still true → append 'reviewed: YYYY-MM-DD' / PROMOTE / MERGE / ARCHIVE)
cutoff=$(( $(date +%s) - 90*86400 ))
due="" ; n=0
for f in $DURABLE_FILES; do
  [ -f "$f" ] || continue   # dead links already reported by check 2
  # GNU stat first, BSD stat (macOS) fallback
  m=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null || echo 0)
  if [ "$m" -gt 0 ] && [ "$m" -lt "$cutoff" ]; then
    due="$due $f" ; n=$((n+1))
  fi
done
[ -n "$due" ] && echo "MEMORY-LINT: Durable review due (mtime >90d, $n file(s); 4-way review at next gc):$due"

# 10. Weekly gc overdue (reads 'next due: YYYY-MM-DD' from the gc log's index line only —
#     another entry mentioning "next due:" must not shadow the gc schedule)
gcdue=$(grep -F 'project_memory_gc_log.md' MEMORY.md | grep -oE 'next due: [0-9]{4}-[0-9]{2}-[0-9]{2}' | head -1 | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}')
if [ -n "${gcdue:-}" ] && [ "$TODAY" \> "$gcdue" ]; then
  echo "MEMORY-LINT: weekly memory-gc overdue (next due was $gcdue) — remind the user to run /memory-gc"
fi

# 11. Past-due ⏰ reminders sitting in the index
grep '⏰' MEMORY.md | while read -r line; do
  d=$(printf '%s' "$line" | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -1)
  if [ -n "$d" ] && [ "$TODAY" \> "$d" ]; then
    echo "MEMORY-LINT: past-due ⏰ reminder: $(printf '%s' "$line" | cut -c1-100)"
  fi
done

exit 0
