#!/usr/bin/env bash
# incident.sh [COUNT] - incident day, step 2: apply COUNT breaks (default 2) picked at
# random from breaks/, silently, and write which ones to a record you open only when done.
#   ./incident.sh
#   ./incident.sh 1
# Run on the host right after revert-all.sh clean.
# A break tagged "# incident-group: NAME" shares that group with others; at most one break
# per group is picked (two control-plane breaks together can cost etcd its quorum).
# Before each break it waits, silently, until the API answers (up to 10 min).
# Record: .incident/record-YYYY-MM-DD-HHMM.txt (.incident/ is git-ignored).

source "$(dirname "$0")/lib.sh"

usage() { sed -n '2,10p' "$0"; }
parse_args "$@"
COUNT="${ARGS[0]:-2}"
[[ "$COUNT" =~ ^[1-9]$ ]] || die "usage: incident.sh [COUNT], COUNT 1-9"

command -v kubectl >/dev/null || die "kubectl not found on the host"
kubectl get --raw='/readyz' >/dev/null 2>&1 || die "API not answering; run revert-all.sh clean first"

# ---------------------------------------------------------------- 1. pick
mapfile -t ALL < <(ls "$LAB_DIR"/breaks/*.sh | shuf)
PICKED=()
GROUPS_USED=" "
for f in "${ALL[@]}"; do
  (( ${#PICKED[@]} < COUNT )) || break
  group="$(awk '/^# incident-group:/ { print $3; exit }' "$f")"
  if [[ -n "$group" ]]; then
    [[ "$GROUPS_USED" == *" $group "* ]] && continue
    GROUPS_USED+="$group "
  fi
  PICKED+=("$f")
done
(( ${#PICKED[@]} == COUNT )) || die "only ${#PICKED[@]} compatible breaks in breaks/, asked for $COUNT"

# ---------------------------------------------------------------- 2. apply, silently
mkdir -p "$LAB_DIR/.incident"
REC="$LAB_DIR/.incident/record-$(date +%F-%H%M).txt"
echo "incident started $(date '+%F %T')" > "$REC"

for f in "${PICKED[@]}"; do
  deadline=$((SECONDS + 600))
  until kubectl get --raw='/readyz' >/dev/null 2>&1; do
    (( SECONDS < deadline )) || die "API not answering after 10 min, between breaks. Open $REC, then revert-all.sh clean"
    sleep 5
  done
  if bash "$f" >> "$REC" 2>&1; then
    echo "applied $(basename "$f") at $(date +%T)" >> "$REC"
  else
    echo "FAILED  $(basename "$f") at $(date +%T)" >> "$REC"
    die "a break script failed, so the lab may be half-broken. Open $REC, then revert-all.sh clean"
  fi
done

say "$COUNT breaks applied at $(date +%T). Record: $REC (open it only when you're done)"
