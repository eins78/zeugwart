#!/bin/bash
# Install or upgrade the bundle under ~/Applications (docs/spec.md, "Packaging" and "Upgrade").
#
#   scripts/install.sh [--adhoc] [--no-register]
#
# Upgrade order: unregister the running agent, replace the bundle, register again.
# --no-register   first install only: put the bundle in place and stop, so that `register`
#                 (which starts the agent and so raises its first TCC prompts) runs when the owner
#                 is at the Mac, in the GUI session. Registering is then:
#                     ~/Applications/Zeugwart.app/Contents/MacOS/zeugwart register
#
# Uses the same ZEUGWART_BUNDLE_ID and ZEUGWART_APP_NAME as scripts/build-bundle.sh.
# The client table is installed from clients.example.tsv only when none is installed yet;
# an installed table is never overwritten (edit it in place, then send the agent SIGHUP).
set -euo pipefail
cd "$(dirname "$0")/.."

ADHOC=0; REGISTER=1
while [ $# -gt 0 ]; do
  case "$1" in
    --adhoc) ADHOC=1; shift ;;
    --no-register) REGISTER=0; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
BASE_ID="${ZEUGWART_BUNDLE_ID:-is.ars.zeugwart}"
BASE_NAME="${ZEUGWART_APP_NAME:-Zeugwart}"
if [ "$ADHOC" = 1 ]; then APP_NAME="$BASE_NAME-adhoc"; else APP_NAME="$BASE_NAME"; fi
SRC="dist/$APP_NAME.app"
DST="$HOME/Applications/$APP_NAME.app"
BIN="$DST/Contents/MacOS/zeugwart"

[ -d "$SRC" ] || { echo "no $SRC; run scripts/build-bundle.sh first" >&2; exit 1; }
mkdir -p "$HOME/Library/Logs/$BASE_ID"   # launchd does not create StandardErrorPath's directory
STATE="$HOME/Library/Application Support/$BASE_ID"
mkdir -p "$STATE" && chmod 700 "$STATE"
if [ "$ADHOC" = 0 ]; then
  if [ ! -e "$STATE/clients.tsv" ]; then
    cp clients.example.tsv "$STATE/clients.tsv"
    echo "== installed the example client table at $STATE/clients.tsv; edit its roots before registering"
  fi
  mkdir -p "$HOME/.local/bin"
  ln -sfn "$DST/Contents/MacOS/zeugwart-cli" "$HOME/.local/bin/zeugwart-cli"
fi

if [ -d "$DST" ]; then
  echo "== existing $DST: $("$BIN" version 2>&1)"
  echo "== unregister"
  "$BIN" unregister || echo "   (unregister failed or not registered; continuing)"
  trash "$DST"
fi

echo "== install $SRC -> $DST"
ditto "$SRC" "$DST"                      # ditto preserves the signature's extended attributes
codesign --verify --strict --verbose=2 "$DST"
"$BIN" version

if [ "$REGISTER" = 1 ]; then
  echo "== register (starts the agent; its first access raises the TCC prompts in the GUI session)"
  "$BIN" register
else
  echo "== installed, NOT registered. At the Mac, in the GUI session:"
  echo "   $BIN register && $BIN selftest"
fi
