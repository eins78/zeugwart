#!/bin/bash
# T8 (is.ars.zeugwart.TEST-015): caps. A 17 MiB read, an 11 000-entry listing and more requests than the
# per-minute cap are each -32003, and the broker still answers sys.ping. The test row carries
# max_ops_per_min=100 so the third case needs 101 requests, not 7 000.
source "$(dirname "$0")/lib.sh"
require_agent

T=$(mktemp -d /private/tmp/zeugwart-t8.XXXXXX); ROOT="$T/root"      # not a fixed name: another local user could have planted a tree there
mkdir -p "$ROOT/many"
echo "small" > "$ROOT/f"
( cd "$ROOT/many" && seq 1 11000 | xargs touch )
with_test_client "$ROOT" "max_ops_per_min=100"
trap 'restore_table' EXIT

echo "T8: caps"
expect_code -32003 raw fs.read '{"root":"test","path":"f","offset":0,"len":17825792}'
expect_code -32003 raw fs.list '{"root":"test","path":"many"}'
expect_code -32003 raw fs.list '{"root":"test","path":"","max_entries":10001}'
expect_ok raw fs.read '{"root":"test","path":"f","offset":0,"len":16777216}'
# ops per minute: the window started with the first request above; burn the rest
refused=0
for i in $(seq 1 100); do
  if ! "$CLI" --client test fs stat test:f >/dev/null 2>&1; then refused=$((refused + 1)); fi
done
if [ "$refused" -ge 1 ]; then t_ok "rate cap hit ($refused refusals within the minute)"; else t_fail "no refusal after 104 requests with max_ops_per_min=100"; fi
if "$CLI" --client test ping >/dev/null 2>&1; then t_ok "sys.ping still answers"; else t_fail "ping failed under the cap"; fi
trash "$T"
finish
