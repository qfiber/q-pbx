#!/usr/bin/env bash
# The test suite in N partitions side by side (default 4; more was not faster on 20 cores), each with its own database
# (qpbx_test<n>): the files that cannot run async then run in parallel with each other.
# Extra arguments go to every `mix test` (e.g. --warnings-as-errors). Fails if any partition fails.
set -euo pipefail
n=${QPBX_TEST_PARTITIONS:-4}
cd "$(dirname "$0")/.."
export MIX_ENV=test
mix compile --warnings-as-errors >/dev/null
logs=$(mktemp -d) && trap 'rm -rf "$logs"' EXIT
pids=()
for i in $(seq 1 "$n"); do
  # Its own folder for temporary files: the partitions number theirs alike, and overwrote each other's.
  mkdir "$logs/tmp$i"
  # At most 10 tests at once in each (its pool has 12 connections; the default is 2 per core).
  TMPDIR="$logs/tmp$i" MIX_TEST_PARTITION=$i mix test --partitions "$n" --max-cases 10 "$@" >"$logs/$i.log" 2>&1 &
  pids+=($!)
done
failed=0
for i in $(seq 1 "$n"); do
  if ! wait "${pids[$((i - 1))]}"; then
    failed=1
    echo "== partition $i failed:"
    sed -n '/^  [0-9]*) test/,$p' "$logs/$i.log" | grep -v '^\s*$' | head -60
  fi
done
total=$(cat "$logs"/*.log | sed -n 's/^\([0-9]*\) tests, \([0-9]*\) failures\{0,1\}.*/\1 \2/p' | awk '{t+=$1; f+=$2} END {print t " tests, " f " failures"}')
echo "$total ($n partitions)"
exit $failed
