#!/bin/bash
# T3b: the events half of T3 (is.ars.zeugwart.TEST-009). A temporary launchd job with no Terminal ancestor runs
# `zeugwart-cli events list` and `reminders list`; both must exit 0 and print the day
# heading / list blocks. The grants are the broker's, so the CLI's context does not matter for
# TCC; what this proves is that a caller with no UI session gets its events through the broker.
source "$(dirname "$0")/lib.sh"

LABEL="$BUNDLE_ID.t3b"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
OUT="$LOGS/t3b.out"

if [ "${1:-}" = "run" ]; then
  {
    echo "ppid=$PPID tree: $(ps -o comm= -p $PPID)"
    "$CLI" events list --days 1; echo "events_exit=$?"
    "$CLI" reminders list --due 0 --skip-repeating; echo "reminders_exit=$?"
    echo "exit=0"
  } > "$OUT" 2>&1
  exit 0
fi

require_agent
[ -f "$OUT" ] && trash "$OUT"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$(cd "$(dirname "$0")" && pwd)/T3b-events-launchd.sh</string><string>run</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>ZEUGWART_BUNDLE_ID</key><string>$BUNDLE_ID</string>
    <key>ZEUGWART_APP_NAME</key><string>$APP_NAME</string>
    <key>ZEUGWART_ADMIN_CLIENT</key><string>$ADMIN_CLIENT</string>
  </dict>
  <key>RunAtLoad</key><false/>
</dict></plist>
PL
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
launchctl bootstrap "gui/$(id -u)" "$PLIST" || { echo "bootstrap failed"; exit 2; }
launchctl kickstart "gui/$(id -u)/$LABEL"
for _ in $(seq 1 90); do [ -f "$OUT" ] && grep -q '^exit=' "$OUT" && break; sleep 1; done
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
trash "$PLIST"

echo "T3b: events and reminders from launchd"
if [ -f "$OUT" ]; then sed 's/^/  | /' "$OUT"; else t_fail "no output from the launchd job"; finish; fi
grep -q '^ppid=1 ' "$OUT" && t_ok "job ran under launchd (ppid 1)" || t_fail "job did not run under launchd"
grep -q '^events_exit=0' "$OUT" && grep -qE '^(## [0-9]{4}-|\(no events\))' "$OUT" && t_ok "events list exited 0 with a day heading" || t_fail "events list failed"
grep -q '^reminders_exit=0' "$OUT" && t_ok "reminders list exited 0" || t_fail "reminders list failed"
finish
