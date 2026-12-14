#!/bin/bash
# T3a, the mirror half of T3 (is.ars.zeugwart.TEST-008): `zeugwart-cli mirror` runs from launchd with no Terminal
# ancestor into a real root, and the destination then matches the source.
# A throwaway launchd job runs the mirror; afterwards this script, from the Terminal context,
# checks the destination against the source with rsync in dry-run, checksum mode (so mtimes on
# the destination side do not matter).
#
#   T3A_SOURCE=<local dir> T3A_ROOT=<root id>[:<sub>] T3A_DEST=<the root's real path>[/<sub>] \
#     tests/T3a-mirror-launchd.sh
#   T3A_EXCLUDES="…"   space-separated names to exclude on both sides (default: ".git .gitkeep")
#   tests/T3a-mirror-launchd.sh run    (what the launchd job executes)
#
# T3A_ROOT must be a root of the admin client's table row with write, mkdir and remove verbs.
# The mirror runs with --delete: everything under the destination that is not in the source is
# removed. Point it at a root you can lose or at a copy.
source "$(dirname "$0")/lib.sh"

SOURCE="${T3A_SOURCE:?set T3A_SOURCE (see the header)}"
ROOT="${T3A_ROOT:?set T3A_ROOT (see the header)}"
DEST="${T3A_DEST:?set T3A_DEST (see the header)}"
EXCLUDES="${T3A_EXCLUDES:-.git .gitkeep}"
LABEL="$BUNDLE_ID.t3a"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
OUT="$LOGS/t3a.out"

if [ "${1:-}" = "run" ]; then
  args=()
  for e in $EXCLUDES; do args+=(--exclude "$e"); done
  {
    echo "ppid=$PPID tree: $(ps -o comm= -p $PPID)"
    "$CLI" mirror "$SOURCE" "$ROOT" --delete "${args[@]}" -v
    echo "exit=$?"
  } > "$OUT" 2>&1
  exit 0
fi

require_agent
[ -f "$OUT" ] && trash "$OUT"
# The job inherits nothing from this shell, so the settings travel as EnvironmentVariables.
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$(cd "$(dirname "$0")" && pwd)/T3a-mirror-launchd.sh</string><string>run</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>T3A_SOURCE</key><string>$SOURCE</string>
    <key>T3A_ROOT</key><string>$ROOT</string>
    <key>T3A_DEST</key><string>$DEST</string>
    <key>T3A_EXCLUDES</key><string>$EXCLUDES</string>
    <key>ZEUGWART_BUNDLE_ID</key><string>$BUNDLE_ID</string>
    <key>ZEUGWART_APP_NAME</key><string>$APP_NAME</string>
    <key>ZEUGWART_ADMIN_CLIENT</key><string>$ADMIN_CLIENT</string>
  </dict>
  <key>RunAtLoad</key><false/>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
launchctl bootstrap "gui/$(id -u)" "$PLIST" || { echo "bootstrap failed"; exit 2; }
launchctl kickstart "gui/$(id -u)/$LABEL"
for _ in $(seq 1 180); do [ -f "$OUT" ] && grep -q '^exit=' "$OUT" && break; sleep 1; done
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
trash "$PLIST"

echo "T3a: mirror from launchd"
if [ -f "$OUT" ]; then sed 's/^/  | /' "$OUT"; else t_fail "no output from the launchd job"; finish; fi
grep -q '^ppid=1 ' "$OUT" && t_ok "job ran under launchd (ppid 1)" || t_fail "job did not run under launchd"
if grep -q '^exit=0' "$OUT"; then t_ok "mirror exited 0 under launchd"; else t_fail "mirror failed under launchd"; fi
rsync_ex=()
for e in $EXCLUDES; do rsync_ex+=(--exclude="$e"); done
diffs=$(rsync -rlin --delete --checksum "${rsync_ex[@]}" "$SOURCE/" "$DEST/" 2>&1 | grep -E '^(>f|<f|\*deleting|cd\+)' || true)
if [ -z "$diffs" ]; then
  t_ok "rsync dry run finds no content difference between the source and the destination"
else
  t_fail "rsync dry run differences:"; echo "$diffs" | head -20 | sed 's/^/    /'
fi
finish
