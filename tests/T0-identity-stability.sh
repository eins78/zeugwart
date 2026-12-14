#!/bin/bash
# T0, identity stability (is.ars.zeugwart.TEST-004, milestone M0). Measurement side only; the agent does the listing.
#
# Runs from a context that has Full Disk Access (a Terminal granted it), because the user
# TCC.db is readable only with FDA. Reads are read-only (sqlite3 mode=ro). It never writes to
# TCC.db, never runs tccutil, never grants anything.
#
#   tests/T0-identity-stability.sh snapshot <label>     expected rows (both bundle ids + Terminal), plus
#                                                      EVERY row modified since the baseline, so a grant
#                                                      keyed to a path or to another responsible process
#                                                      (misattribution) shows up too; both saved
#   tests/T0-identity-stability.sh compare <a> <b>      diff two snapshots (pass: no difference)
#   tests/T0-identity-stability.sh log [--adhoc]        listing results from the agent's own log
#   tests/T0-identity-stability.sh status               registration status of both bundles
#
# Pass for the Developer ID build (is.ars.zeugwart.TEST-004): after the rebuild with a new CFBundleVersion,
# re-sign, unregister, replace, register: no prompt, the log shows "list ok" for every target,
# and `compare` shows no change in the rows (same csreq, same last_modified).
# The ad-hoc counter-case must do the opposite: prompt again or fail.
source "$(dirname "$0")/lib.sh"
set -euo pipefail
DB="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
OUT="$LOGS"
mkdir -p "$OUT"

query() {
  sqlite3 -header "file:$DB?mode=ro" "
    select service, client, client_type, auth_value, auth_reason,
           indirect_object_identifier, hex(csreq) as csreq_hex,
           datetime(last_modified,'unixepoch') as last_modified
    from access
    where client in ('$BUNDLE_ID','$BUNDLE_ID-adhoc','com.apple.Terminal')
      and service in ('kTCCServiceSystemPolicyDocumentsFolder','kTCCServiceFileProviderDomain',
                      'kTCCServiceCalendar','kTCCServiceReminders','kTCCServiceSystemPolicyAppData')
    order by client, service, indirect_object_identifier;"
}

rows() { local n; n=$(wc -l < "$1"); echo $(( n > 0 ? n - 1 : 0 )); }   # minus the header line

# Baseline for "modified since": set by the first snapshot (or from an existing before-v1 file).
BASELINE="$OUT/t0-baseline.epoch"
baseline_epoch() {
  if [ ! -f "$BASELINE" ]; then
    if [ -f "$OUT/t0-snapshot-before-v1.tsv" ]; then stat -f %m "$OUT/t0-snapshot-before-v1.tsv" > "$BASELINE"; else date +%s > "$BASELINE"; fi
  fi
  cat "$BASELINE"
}

query_since() {
  sqlite3 -header "file:$DB?mode=ro" "
    select service, client, client_type, auth_value, auth_reason, indirect_object_identifier,
           datetime(last_modified,'unixepoch') as last_modified
    from access where last_modified >= $1 order by last_modified, client, service;"
}

case "${1:-}" in
  snapshot)
    label="${2:?label}"
    file="$OUT/t0-snapshot-$label.tsv"
    query | tee "$file"
    echo "-- saved $file ($(rows "$file") expected-client rows)"
    since="$(baseline_epoch)"
    sfile="$OUT/t0-snapshot-$label-since-baseline.tsv"
    echo "-- every row modified since baseline $(date -r "$since" '+%Y-%m-%d %H:%M:%S') (any client, any service):"
    query_since "$since" | tee "$sfile"
    echo "-- saved $sfile ($(rows "$sfile") rows)"
    ;;
  compare)
    a="$OUT/t0-snapshot-${2:?a}.tsv"; b="$OUT/t0-snapshot-${3:?b}.tsv"
    if diff -u "$a" "$b"; then echo "PASS: no TCC row change between $2 and $3"; else echo "ROWS CHANGED between $2 and $3"; exit 1; fi
    ;;
  log)
    if [ "${2:-}" = "--adhoc" ]; then f="$OUT/t0-adhoc.log"; else f="$OUT/stderr.log"; fi
    [ -f "$f" ] || { echo "no log at $f (agent not started yet)"; exit 1; }
    echo "-- $f: $(grep -c 'list ok' "$f") ok, $(grep -c 'list FAIL' "$f") failed"
    grep -E ' start |list ' "$f" | tail -n 12
    ;;
  status)
    for app in "$APP_NAME" "$APP_NAME-adhoc"; do
      bin="$HOME/Applications/$app.app/Contents/MacOS/zeugwart"
      if [ -x "$bin" ]; then echo "$app: $("$bin" version) :: $("$bin" status 2>&1)"; else echo "$app: not installed"; fi
    done
    launchctl list 2>/dev/null | grep -F "$BUNDLE_ID" || echo "launchctl: no $BUNDLE_ID job loaded"
    ;;
  *) sed -n '2,21p' "$0"; exit 2 ;;
esac
