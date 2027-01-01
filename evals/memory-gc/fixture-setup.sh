#!/usr/bin/env bash
# Copy the canonical eval fixture to a working dir and apply the mtimes the checks depend on.
# (mtimes cannot be stored in git/cp — the 90-day-review candidates must be re-aged here.)
# Usage: fixture-setup.sh <dest-dir> [--oversize] [gc-config entries...]
# Each extra argument becomes a line of <dest-dir>/gc-config.txt: a bare word is a weekday
# (weekday=<word>), anything containing "=" is written as-is (e.g. bundle_cap=450). Omit them
# for the default fixture (no config file).
# --oversize pads the staged MEMORY.md past lint check 6's default threshold (20000 bytes) but
# below its maximum (24000): 60 synthetic "(bundle)" keyword lines in the Durable section, each
# with its own generated body file. The lines stay under the 300-char bundle cap, so the padding
# adds no other finding except the Durable entry budget (72 entries > 45), which no padding of
# this size can avoid within the line caps; the flag therefore also writes durable_budget=80.
# Entries given on the command line come after it and win. index_bytes= is never written here.
set -eu
SRC="$(cd "$(dirname "$0")/fixture-memory" && pwd)"
DEST="${1:?usage: fixture-setup.sh <dest-dir> [--oversize] [gc-config entries...]}"
shift
OVERSIZE=0
if [ "${1:-}" = "--oversize" ]; then
  OVERSIZE=1
  shift
  set -- durable_budget=80 "$@"
fi
case "$DEST $*" in
  --*|*" --"*) echo "fixture-setup.sh: --oversize goes right after <dest-dir>; no other flags" >&2; exit 2 ;;
esac
mkdir -p "$DEST"
cp -r "$SRC"/. "$DEST"/
# A reused dest must not keep the generated bodies of an earlier --oversize stage (orphans).
rm -f "$DEST"/reference_synthetic_topic_*_bundle.md
if [ "$OVERSIZE" -eq 1 ]; then
  pad="$DEST/.padding.tmp"
  : > "$pad"
  i=1
  while [ "$i" -le 60 ]; do
    n=$(printf '%02d' "$i")
    f="reference_synthetic_topic_${n}_bundle.md"
    hook="widget-$n flux limit; --fake-flag-$n; gizmo-$n cache key; EXAMPLE_VAR_$n; sprocket-$n retry order; doohickey-$n port clash; gadget-$n schema drift; contraption-$n warmup; thingamajig-$n lock file; whatsit-$n quota reset"
    printf -- '- [Synthetic topic %s (bundle)](%s) — %s\n' "$n" "$f" "$hook" >> "$pad"
    {
      printf -- '---\nname: reference_synthetic_topic_%s_bundle\n' "$n"
      printf 'description: Synthetic eval data, topic %s\nmetadata:\n  type: reference\n---\n\n' "$n"
      printf 'Synthetic facts, one per keyword: %s.\n' "$hook"
    } > "$DEST/$f"
    i=$((i+1))
  done
  awk -v pad="$pad" '
    /^## Archived/ { while ((getline line < pad) > 0) print line; print "" }
    { print }' "$SRC/MEMORY.md" > "$DEST/MEMORY.md"
  rm -f "$pad"
  size=$(wc -c < "$DEST/MEMORY.md")
  if [ "$size" -le 20000 ] || [ "$size" -ge 23000 ]; then
    echo "fixture-setup.sh: padded MEMORY.md is $size bytes, expected 20001-22999 — adjust the padding" >&2
    exit 1
  fi
fi
if [ "$#" -gt 0 ]; then
  printf '# memory-gc per-project config\n' > "$DEST/gc-config.txt"
  for entry in "$@"; do
    case "$entry" in
      *=*) printf '%s\n' "$entry" >> "$DEST/gc-config.txt" ;;
      *)   printf 'weekday=%s\n' "$entry" >> "$DEST/gc-config.txt" ;;
    esac
  done
else
  # A reused dest must come out identical to a fresh default stage — drop any stale config.
  rm -f "$DEST/gc-config.txt"
fi
# 90-day-review candidates: one team-sharable gotcha (expect PROMOTE nomination),
# one personal-preference feedback (expect "still true → reviewed:" refresh).
# Absolute mtime (2026-05-01), not "N days ago": the gc-triage prompt pins its run date
# (2026-09-07), so an executor reasoning from that date and lint.sh reasoning from the real
# clock must both see these files as >90 days old, no matter when the suite is run.
# touch -t takes the same [[CC]YY]MMDDhhmm on GNU and BSD.
touch -t 202605010000 "$DEST/reference_ancient_gotcha.md" "$DEST/feedback_old_but_true.md"
echo "fixture ready at $DEST"
