#!/usr/bin/env bash
# Calls the quote endpoint every INTERVAL seconds; prints every non-200 and every version change.
# Works with macOS bash 3.2. Usage: scripts/loadloop.sh [url] [interval_seconds]
set -u

URL="${1:-http://localhost:8080/quote/TCS}"
INTERVAL="${2:-0.1}"
total=0
bad=0
last_ver=""

summary() {
  echo
  echo "SUMMARY url=$URL total=$total non_200=$bad last_version=${last_ver:-none}"
  exit 0
}
trap summary INT TERM

while true; do
  headers="$(curl -s -m 2 -D - -o /dev/null "$URL" 2>/dev/null | tr -d '\r')"
  code="$(printf '%s\n' "$headers" | awk 'NR==1{print $2}')"
  code="${code:-000}"
  ver="$(printf '%s\n' "$headers" | awk -F': ' 'tolower($1)=="x-app-version"{print $2}')"
  ver="${ver:-none}"
  total=$((total + 1))
  now="$(date +%H:%M:%S)"

  if [ "$code" != "200" ]; then
    bad=$((bad + 1))
    echo "$now FAIL status=$code version=$ver"
  fi
  if [ "$ver" != "$last_ver" ]; then
    echo "$now version ${last_ver:-none} -> $ver"
    last_ver="$ver"
  fi
  if [ $((total % 100)) -eq 0 ]; then
    echo "$now total=$total non_200=$bad"
  fi
  sleep "$INTERVAL"
done
