#!/bin/bash
# T6 (is.ars.zeugwart.TEST-013): EventKit parity. The CLI's `events list` and `reminders list`, served by the
# broker, must print what two existing EventKit commands print for the same arguments at the same
# moment. The commands are the operator's (the CLI's text format was made to match a pair of
# scripts a caller used before), given as:
#   T6_CALENDAR_CMD   e.g. "swift /path/to/calendar-script.swift"   (takes --days N [--render-days M])
#   T6_REMINDERS_CMD  e.g. "swift /path/to/reminders-script.swift"  (takes [--due N] [--skip-repeating])
# Calendar output is compared line for line (stdout and the NOTE on stderr); reminders output is
# compared as sorted lines, because the script prints its per-list blocks in whatever order its
# concurrent fetches complete.
#
# The scripts run under THIS shell's identity (a Terminal's grants); the CLI goes through the
# broker, whose grants are the bundle's. A 25 s timeout on the script side means the script could
# not get its grant here, not a broker failure: then run T6 from a Terminal that has it.
source "$(dirname "$0")/lib.sh"
CAL_CMD="${T6_CALENDAR_CMD:?set T6_CALENDAR_CMD (see the header)}"
REM_CMD="${T6_REMINDERS_CMD:?set T6_REMINDERS_CMD (see the header)}"
require_agent
W=$(mktemp -d /private/tmp/zeugwart-t6.XXXXXX)

compare_calendar() {   # args...
  "$CLI" events list "$@" >"$W/cli.out" 2>"$W/cli.err"; rc1=$?
  $CAL_CMD "$@" >"$W/script.out" 2>"$W/script.err"; rc2=$?
  if [ $rc1 -ne 0 ] || [ $rc2 -ne 0 ]; then t_fail "events list $*: cli rc=$rc1 ($(head -c 200 "$W/cli.err")), script rc=$rc2 ($(head -c 200 "$W/script.err"))"; return; fi
  if diff "$W/script.out" "$W/cli.out" >"$W/diff" && diff "$W/script.err" "$W/cli.err" >>"$W/diff"; then
    t_ok "events list $*: identical ($(wc -l <"$W/cli.out" | tr -d ' ') lines)"
  else
    t_fail "events list $*: differs"; sed 's/^/    /' "$W/diff"
  fi
}

compare_reminders() {   # args...
  "$CLI" reminders list "$@" >"$W/cli.out" 2>"$W/cli.err"; rc1=$?
  $REM_CMD "$@" >"$W/script.out" 2>"$W/script.err"; rc2=$?
  if [ $rc1 -ne 0 ] || [ $rc2 -ne 0 ]; then t_fail "reminders list $*: cli rc=$rc1 ($(head -c 200 "$W/cli.err")), script rc=$rc2 ($(head -c 200 "$W/script.err"))"; return; fi
  if diff <(sort "$W/script.out") <(sort "$W/cli.out") >"$W/diff"; then
    t_ok "reminders list $*: identical as sorted lines ($(grep -c '^- ' "$W/cli.out") items)"
  else
    t_fail "reminders list $*: differs"; sed 's/^/    /' "$W/diff"
  fi
}

compare_calendar --days 1
compare_calendar --days 7
compare_calendar --days 2 --render-days 1
compare_reminders --due 0 --skip-repeating
compare_reminders --due 14
# Without --due the broker applies the row's cap (due_days<=30) and the script returns every
# incomplete reminder, undated ones too; the bounded spelling is the comparable case.
compare_reminders --due 30
trash "$W"
if [ "$T_FAILED" = 0 ]; then echo "T6-eventkit-parity.sh: PASS"; exit 0; else echo "T6-eventkit-parity.sh: FAIL"; exit 1; fi
