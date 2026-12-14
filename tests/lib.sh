#!/bin/bash
# Shared helpers for the T-scripts. They run against the INSTALLED, REGISTERED agent through the
# CLI in the bundle; nothing here runs `serve` from Terminal (that would test Terminal's grants).
#
# Test fixtures never go into a real root: each script appends a `test` client row whose root
# is a scratch directory under /private/tmp, sends SIGHUP (is.ars.zeugwart.TEST-002), and restores the table after.
set -uo pipefail

# The same settings as scripts/build-bundle.sh and scripts/install.sh.
BUNDLE_ID="${ZEUGWART_BUNDLE_ID:-is.ars.zeugwart}"
APP_NAME="${ZEUGWART_APP_NAME:-Zeugwart}"
ADMIN_CLIENT="${ZEUGWART_ADMIN_CLIENT:-agent}"
STATE="$HOME/Library/Application Support/$BUNDLE_ID"
TABLE="$STATE/clients.tsv"
LOGS="$HOME/Library/Logs/$BUNDLE_ID"
APP="$HOME/Applications/$APP_NAME.app"
CLI="$APP/Contents/MacOS/zeugwart-cli"
AGENT="$APP/Contents/MacOS/zeugwart"
AGENT_LABEL="$BUNDLE_ID"
TEST_CLIENT="test"
T_FAILED=0

t_ok()   { echo "  ok   $*"; }
t_fail() { echo "  FAIL $*"; T_FAILED=1; }

require_agent() {
  [ -x "$CLI" ] || { echo "no CLI at $CLI (install first)"; exit 2; }
  launchctl print "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null | grep -q 'state = running' \
    || { echo "agent $AGENT_LABEL is not running (register first)"; exit 2; }
}

agent_pid() {
  launchctl print "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null | awk '/^[[:space:]]*pid = /{print $3}'
}

reload_agent() {
  launchctl kill HUP "gui/$(id -u)/$AGENT_LABEL"
}

# with_test_client <root-path> [caps]
with_test_client() {
  local root="$1" caps="${2:-}"
  cp "$TABLE" "$TABLE.t-backup"
  printf '%s\tfs\t%s\t%s\tlist,stat,read,write,mkdir,remove,rename\t%s\n' "$TEST_CLIENT" "$TEST_CLIENT" "$root" "$caps" >> "$TABLE"
  reload_agent
  local sock="$STATE/clients/$TEST_CLIENT/sock"
  for _ in $(seq 1 50); do
    [ -S "$sock" ] && "$CLI" --client "$TEST_CLIENT" ping >/dev/null 2>&1 && return 0
    sleep 0.2
  done
  echo "test client socket did not come up"; restore_table; exit 2
}

restore_table() {
  if [ -f "$TABLE.t-backup" ]; then mv "$TABLE.t-backup" "$TABLE"; reload_agent; fi
}

# expect_code <code> <cli args...>: the CLI must fail with that JSON-RPC code.
expect_code() {
  local code="$1"; shift
  local err
  err=$("$CLI" --client "$TEST_CLIENT" "$@" 2>&1 >/dev/null)
  local rc=$?
  if [ $rc -ne 0 ] && echo "$err" | grep -q "broker error $code"; then
    t_ok "$* -> $code"
  else
    t_fail "$* -> rc=$rc: $err"
  fi
}

# expect_ok <cli args...>
expect_ok() {
  local out
  if out=$("$CLI" --client "$TEST_CLIENT" "$@" 2>&1); then t_ok "$*"; else t_fail "$* -> $out"; fi
}

finish() {
  restore_table
  if [ "$T_FAILED" = 0 ]; then echo "$(basename "$0"): PASS"; exit 0; else echo "$(basename "$0"): FAIL"; exit 1; fi
}
