#!/usr/bin/env bash
# breaks/p0-09-readiness-probe-fails.sh - P0-09 break: roll out a version of drill/web
# whose readiness probe fails (path /not-ready, nginx answers 404).
# Used by re-drills and by incident.sh. Run from a clean snapshot (drill app deployed).
# Expected: one surge pod stays 0/1 Running, the old 3 keep serving, the rollout stalls
# and, after progressDeadlineSeconds (600 s), reports ProgressDeadlineExceeded.
# Undo: kubectl -n drill rollout undo deployment/web
#       (or: revert-all.sh clean)

set -euo pipefail

kubectl -n drill patch deployment web --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/path","value":"/not-ready"}]' \
  >/dev/null

echo "break applied"
