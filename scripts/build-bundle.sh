#!/bin/bash
# Build, assemble and sign Zeugwart.app (docs/spec.md, "Packaging" and "Signing").
#
#   ZEUGWART_SIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAMID>)" \
#     scripts/build-bundle.sh [--build N] [--probe] [--adhoc]
#
# --build N   CFBundleVersion (default: UTC timestamp YYYYMMDDHHMM). T0 bumps this between rounds.
# --probe     registration dry run: the launchd job runs `version` instead of `serve`, so launchd,
#             SMAppService and the log path can be checked without touching any protected path.
# --adhoc     the T0 counter-case: bundle id <bundle id>-adhoc, signed ad-hoc (-), no hardened
#             runtime, so its designated requirement is one cdhash per build. Needs no identity.
#
# Settings (environment):
#   ZEUGWART_SIGN_IDENTITY   required unless --adhoc: the keychain name of a Developer ID
#                            Application identity. Only the name is used; the key stays in the keychain.
#   ZEUGWART_BUNDLE_ID       default is.ars.zeugwart. TCC grants are keyed to the bundle id and the
#                            designated requirement, so an install that already holds grants under
#                            another id keeps that id here; changing it means granting again.
#   ZEUGWART_APP_NAME        default Zeugwart (the bundle's file and display name).
#   ZEUGWART_ADMIN_CLIENT    default agent: the client allowed to call sys.selftest, and the CLI's
#                            default client.
#
# Output: dist/<App>.app, signed and verified. Nothing is installed or registered here.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD="$(date -u +%Y%m%d%H%M)"
VERSION="0.0.1"
ADHOC=0
AGENT_COMMAND="serve"
while [ $# -gt 0 ]; do
  case "$1" in
    --build) BUILD="$2"; shift 2 ;;
    --adhoc) ADHOC=1; shift ;;
    --probe) AGENT_COMMAND="version"; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

BASE_ID="${ZEUGWART_BUNDLE_ID:-is.ars.zeugwart}"
BASE_NAME="${ZEUGWART_APP_NAME:-Zeugwart}"
ADMIN_CLIENT="${ZEUGWART_ADMIN_CLIENT:-agent}"
for v in "$BASE_ID" "$BASE_NAME" "$ADMIN_CLIENT"; do
  case "$v" in ''|.|..|*[!A-Za-z0-9._-]*) echo "not a plain name: '$v'" >&2; exit 2 ;; esac
done
if [ "$ADHOC" = 1 ]; then
  APP_NAME="$BASE_NAME-adhoc"; BUNDLE_ID="$BASE_ID-adhoc"; LOG_NAME="t0-adhoc.log"; IDENTITY="-"
else
  APP_NAME="$BASE_NAME"; BUNDLE_ID="$BASE_ID"; LOG_NAME="stderr.log"
  IDENTITY="${ZEUGWART_SIGN_IDENTITY:?set ZEUGWART_SIGN_IDENTITY to your Developer ID Application identity (see the header)}"
fi
if [ "$AGENT_COMMAND" = "version" ]; then LOG_NAME="probe.log"; fi
# Both bundles log into the main bundle's log directory, which install.sh creates.
LOG_DIR="$HOME/Library/Logs/$BASE_ID"
APP="dist/$APP_NAME.app"

echo "== swift build -c release"
swift build -c release --product zeugwart
swift build -c release --product zeugwart-cli

echo "== assemble $APP ($BUNDLE_ID, build $BUILD)"
if [ -e "$APP" ]; then trash "$APP"; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents"
cp .build/release/zeugwart "$APP/Contents/MacOS/zeugwart"
cp .build/release/zeugwart-cli "$APP/Contents/MacOS/zeugwart-cli"
sed -e "s|__BUNDLE_ID__|$BUNDLE_ID|g" -e "s|__APP_NAME__|$APP_NAME|g" \
    -e "s|__VERSION__|$VERSION|g" -e "s|__BUILD__|$BUILD|g" -e "s|__ADMIN_CLIENT__|$ADMIN_CLIENT|g" \
    bundle/Info.plist.in > "$APP/Contents/Info.plist"
sed -e "s|__BUNDLE_ID__|$BUNDLE_ID|g" -e "s|__LOG_DIR__|$LOG_DIR|g" -e "s|__LOG_NAME__|$LOG_NAME|g" \
    -e "s|__AGENT_COMMAND__|$AGENT_COMMAND|g" \
    bundle/launchagent.plist.in > "$APP/Contents/Library/LaunchAgents/$BUNDLE_ID.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
plutil -lint "$APP/Contents/Info.plist" "$APP/Contents/Library/LaunchAgents/$BUNDLE_ID.plist"

echo "== sign"
# Inside-out: the second Mach-O first, then the bundle (whose seal covers it).
if [ "$ADHOC" = 1 ]; then
  codesign --force --sign - "$APP/Contents/MacOS/zeugwart-cli"
  codesign --force --sign - "$APP"
else
  # Never ad-hoc, never "Apple Development"; hardened runtime on (docs/spec.md, "Signing").
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP/Contents/MacOS/zeugwart-cli"
  # The bundle's main Mach-O carries the hardened-runtime resource-access entitlement for
  # Calendars (bundle/Zeugwart.entitlements); the CLI needs none.
  codesign --force --options runtime --timestamp --entitlements bundle/Zeugwart.entitlements --sign "$IDENTITY" "$APP"
fi

echo "== verify"
codesign --verify --strict --verbose=2 "$APP"
echo "-- designated requirement:"
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /  /p'
echo "-- signature:"
codesign -dvv "$APP" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Signature|CDHash|Runtime Version|Flags)=' | sed 's/^/  /'
echo "-- entitlements:"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -E '^\s*\[Key\]|^\s*\[Value\]|<key>|<true/>' | sed 's/^/  /'
"$APP/Contents/MacOS/zeugwart" version
echo "== ready: $APP"
