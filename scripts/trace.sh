#!/usr/bin/env bash
# Requirement trace: every requirement id cited anywhere in the code, the tests, the scripts or the
# docs must exist in docs/spec.md (as an anchor), and every decision id cited must have a record in
# docs/decisions/. Lists the spec ids that no code, test or script cites (information, not failure).
#   scripts/trace.sh            exit 1 on an unknown id
set -euo pipefail
cd "$(dirname "$0")/.."
SPEC=docs/spec.md
[ -f "$SPEC" ] || { echo "spec not found: $SPEC" >&2; exit 2; }
ID='is\.ars\.zeugwart\.[A-Z]+-[0-9]{3}'

spec_ids=$(grep -oE "id=\"$ID\"" "$SPEC" | sed 's/id="//; s/"//' | grep -v '\.DEC-' | sort -u)
record_ids=$(ls docs/decisions 2>/dev/null | grep -oE "^$ID" | sort -u)
cited_code=$(grep -rhoE "$ID" Sources tests scripts bundle Package.swift 2>/dev/null | sort -u)
cited_all=$(grep -rhoE "$ID" Sources tests scripts bundle Package.swift docs README.md 2>/dev/null | sort -u)

rc=0
for id in $cited_all; do
  case "$id" in
    *.DEC-*) grep -qxF "$id" <<<"$record_ids" || { echo "UNKNOWN decision id cited: $id"; rc=1; } ;;
    *)       grep -qxF "$id" <<<"$spec_ids"   || { echo "UNKNOWN requirement id cited: $id"; rc=1; } ;;
  esac
done

uncovered=0
for id in $spec_ids; do
  grep -qxF "$id" <<<"$cited_code" || uncovered=$((uncovered + 1))
done
echo "trace: $(wc -w <<<"$spec_ids" | tr -d ' ') requirement ids, $(wc -w <<<"$record_ids" | tr -d ' ') decision records, $(wc -w <<<"$cited_code" | tr -d ' ') ids cited in code/tests/scripts, $uncovered spec ids not cited there"
[ "$rc" = 0 ] && echo "trace: every cited id exists"
exit $rc
