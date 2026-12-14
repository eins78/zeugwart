#!/bin/bash
# T4 (is.ars.zeugwart.TEST-011): audit fail-closed. "Make the audit directory unwritable, send a request."
# The agent holds audit.tsv open with O_APPEND, so an unwritable directory alone would not stop
# a write to the open descriptor (and the user-immutable flag on the file does not stop one on
# APFS either; measured 2026-10-12). The broker therefore checks before every row that the open
# descriptor is still the file named audit.tsv; here the file is moved away and the directory
# made unwritable, so the reopen fails. Expected: -32004 and nothing performed.
source "$(dirname "$0")/lib.sh"
require_agent

T=$(mktemp -d /private/tmp/zeugwart-t4.XXXXXX); ROOT="$T/root"      # not a fixed name: another local user could have planted a tree there
mkdir -p "$ROOT"
with_test_client "$ROOT"
AUDIT="$LOGS/audit.tsv"
restore_logs() {
  chmod 755 "$LOGS" 2>/dev/null
  if [ -f "$AUDIT.t4-moved" ]; then
    # keep rows written during the test (a fresh audit.tsv may exist), then put the original back
    [ -f "$AUDIT" ] && cat "$AUDIT" >> "$AUDIT.t4-moved"
    mv -f "$AUDIT.t4-moved" "$AUDIT"
  fi
}
trap 'restore_logs; restore_table' EXIT

expect_ok fs ls test:
mv "$AUDIT" "$AUDIT.t4-moved"
chmod 500 "$LOGS"
echo "T4: audit file moved away, log directory unwritable"
expect_code -32004 fs mkdir test:never
expect_code -32004 fs ls test:
if [ -e "$ROOT/never" ]; then t_fail "mkdir was performed although the audit row failed"; else t_ok "nothing performed"; fi
if "$CLI" --client test ping >/dev/null 2>&1; then t_ok "sys.ping still answers"; else t_fail "ping failed"; fi
chmod 755 "$LOGS"
echo "T4: directory writable again (the broker recreates audit.tsv)"
expect_ok fs mkdir test:after
[ -d "$ROOT/after" ] && t_ok "writes resume once the audit log can be written again"
[ -f "$AUDIT" ] && grep -q 'fs.mkdir' "$AUDIT" && t_ok "the recreated audit.tsv holds the row"
trash "$T"
finish
