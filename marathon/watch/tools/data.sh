#!/usr/bin/env bash
# The athlete's synced data (runs, coach state, phone and watch diagnostics) in a Claude Code session.
# The iPhone app uploads it to a PRIVATE repository (More → Sync for Claude); never copy it into this
# public repository.
#
#   tools/data.sh pull                 fetch the latest (clones on first use)
#   tools/data.sh runs                 every run, newest first
#   tools/data.sh audit [latest|<id>]  one run end to end (<id>: a started_at prefix, e.g. 2026-12-13)
#   tools/data.sh state                the coach: step, limits and evidence, profile, readiness, niggles
#   tools/data.sh log [phone|watch] [pattern]   the diagnostics logs (crashes and hangs are in phone.log)
#   tools/data.sh path                 where the data is
#
# A new session must first attach the repository: add_repo dgkenn/zone-two-data (then this script clones it).
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${ZT_DATA:-/home/user/zone-two-data}"
REPO="${ZT_REPO:-https://github.com/dgkenn/zone-two-data}"
for d in /opt/swift-*/usr/bin; do [ -x "$d/swift" ] && PATH="$d:$PATH"; done

zt() { (cd "$HERE/Core" && swift run -q zt "$@"); }

case "${1:-}" in
  pull)
    if [ -d "$DATA/.git" ]; then git -C "$DATA" pull -q --ff-only && echo "updated: $(git -C "$DATA" log -1 --format='%cd %s')"
    else git clone -q "$REPO" "$DATA" && echo "cloned to $DATA"; fi ;;
  runs) zt runs "$DATA" ;;
  audit) zt audit "$DATA" "${2:-latest}" ;;
  state) zt state "$DATA" ;;
  log)
    f="$DATA/diagnostics/${2:-phone}.log"
    [ -f "$f" ] || { echo "no $f yet"; exit 1; }
    if [ -n "${3:-}" ]; then grep -i -- "$3" "$f" | tail -n 200; else tail -n 200 "$f"; fi ;;
  path) echo "$DATA" ;;
  *) sed -n '2,15p' "$0"; exit 1 ;;
esac
