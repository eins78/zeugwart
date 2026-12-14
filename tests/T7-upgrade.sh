#!/bin/bash
# T7 (is.ars.zeugwart.TEST-014): upgrade, T0 again on the real broker. Snapshot the TCC rows, rebuild with a new
# CFBundleVersion, unregister, replace, register (scripts/install.sh does is.ars.zeugwart.UPG-001), snapshot again:
# no prompt (the agent answers at once and selftest reports every grant), no row change, and the
# launchd tests green again (T3b, T3c; T3a too when its settings are given).
# Builds with the same ZEUGWART_* settings as scripts/build-bundle.sh (ZEUGWART_SIGN_IDENTITY required).
#
#   tests/T7-upgrade.sh <build>      the new CFBundleVersion (an integer above the installed one)
#   T7_SKIP_T3=1                     only the cycle and the row comparison
source "$(dirname "$0")/lib.sh"
cd "$(dirname "$0")/.."

BUILD="${1:?new CFBundleVersion}"
T0=tests/T0-identity-stability.sh

require_agent
BEFORE=$("$AGENT" version 2>/dev/null)
echo "T7: installed: $BEFORE; upgrading to build $BUILD"
bash "$T0" snapshot "before-b$BUILD" >/dev/null 2>&1 || { echo "snapshot failed (needs a context with Full Disk Access)"; exit 2; }
bash scripts/build-bundle.sh --build "$BUILD" >"$LOGS/t7-build.log" 2>&1 || { tail -5 "$LOGS/t7-build.log"; t_fail "build failed"; finish; }
bash scripts/install.sh >"$LOGS/t7-install.log" 2>&1 || { tail -5 "$LOGS/t7-install.log"; t_fail "install failed"; finish; }
for _ in $(seq 1 30); do "$CLI" ping >/dev/null 2>&1 && break; sleep 1; done
AFTER=$("$AGENT" version 2>/dev/null)
[[ "$AFTER" == *"build=$BUILD" ]] && t_ok "agent answers as $AFTER" || t_fail "agent version after install: $AFTER"
bash "$T0" snapshot "after-b$BUILD" >/dev/null 2>&1
if bash "$T0" compare "before-b$BUILD" "after-b$BUILD" 2>&1 | grep -q '^PASS'; then t_ok "no TCC row change across the upgrade"; else bash "$T0" compare "before-b$BUILD" "after-b$BUILD"; t_fail "TCC rows changed"; fi
SELF=$("$CLI" selftest 2>&1)
echo "$SELF" | grep -q '"granted":false' && t_fail "selftest reports a grant missing: $SELF" || t_ok "selftest: every grant present, no prompt needed"
echo "$SELF" | grep -q '"ok":false' && t_fail "selftest reports a root failing" || t_ok "selftest: every root opens"
trash "$LOGS/t7-build.log" "$LOGS/t7-install.log" 2>/dev/null

if [ "${T7_SKIP_T3:-0}" = 1 ]; then finish; fi
for t in T3b-events-launchd T3c-mirror-quickcheck ${T3A_SOURCE:+T3a-mirror-launchd}; do
  echo "T7: $t on build $BUILD"
  if bash "tests/$t.sh" | tee "$LOGS/t7-$t.out" | grep -q 'PASS$'; then t_ok "$t green on build $BUILD"; else t_fail "$t failed on build $BUILD (see $LOGS/t7-$t.out)"; fi
done
finish
