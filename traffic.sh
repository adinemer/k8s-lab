#!/usr/bin/env bash
# traffic.sh - steady request loop against the drill app, logging failures (unit P0-09).
#   ./traffic.sh                                   # w1's NodePort, 5 requests a second
#   URL=http://192.168.150.22:30080/ ./traffic.sh  # another node
# Run on the host, in its own terminal, before a rollout or a break; stop it with Ctrl-C.
# Every failed request prints one line: time, curl exit code, HTTP status
# (curl exit 7 = connection refused, 28 = timed out; http 000 = no HTTP answer).
# Every 50 requests it prints a progress line; on Ctrl-C it prints the totals.
# Optional: LOG=/tmp/traffic.log also appends the failure lines to a file.

set -uo pipefail                                   # no -e: a failed curl is data, not an error

URL="${URL:-http://192.168.150.21:30080/}"
INTERVAL="${INTERVAL:-0.2}"                        # seconds between requests
TIMEOUT="${TIMEOUT:-2}"                            # seconds before a request counts as failed
LOG="${LOG:-}"

sent=0
failed=0

summary() {
  echo
  echo "==> $sent requests, $failed failed"
  exit 0
}
trap summary INT TERM

echo "==> $URL every ${INTERVAL}s, timeout ${TIMEOUT}s (Ctrl-C to stop)"
while true; do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$URL")"
  rc=$?
  sent=$((sent + 1))
  if (( rc != 0 )) || [[ "$code" != 2* ]]; then
    failed=$((failed + 1))
    line="$(date +%T.%3N) FAIL curl_exit=$rc http=$code"
    echo "$line"
    [[ -n "$LOG" ]] && echo "$line" >> "$LOG"
  fi
  (( sent % 50 == 0 )) && echo "$(date +%T) $sent sent, $failed failed"
  sleep "$INTERVAL"
done
