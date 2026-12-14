#!/usr/bin/env bash
# Scrub check: the tree must not carry anything that belongs to one machine or one person's setup.
# Shapes only, so the check itself names nothing it guards: a home path other than the unit tests'
# fake one, a concrete signing identity or team id, credential shapes, UUIDs, IPv4 literals other
# than loopback, a date with a clock time, and an installed client table.
#   scripts/scrub-check.sh [tree]     (default: the repository root). Exit 1 on any hit.
set -u
cd "${1:-$(dirname "$0")/..}" || exit 2
fail=0
EXCL=(--exclude-dir=.git --exclude=.git --exclude-dir=.build --exclude-dir=dist --exclude=scrub-check.sh)
report() { if [ -n "$2" ]; then printf '== %s ==\n%s\n' "$1" "$2"; fail=1; fi; }
g() { grep -rnI "${EXCL[@]}" "$@" . 2>/dev/null; }

# /Users/x is the unit tests' fake home; "/Users/$NAME" is a dscl record path built at run time.
report "home path"            "$(g -E '/Users/[^/x"$ ]|/Users/x[A-Za-z0-9]' || true)"
report "signing identity"     "$(g -E 'Developer ID Application: [A-Za-z]|leaf\[subject\.OU\] = [A-Z0-9]{10}| \([A-Z0-9]{10}\)' || true)"
report "credential shape"     "$(g -E -- '-----BEGIN [A-Z ]*PRIVATE KEY-----|\bghp_[A-Za-z0-9]{20,}|\bgithub_pat_[A-Za-z0-9_]{20,}|\bsk-[A-Za-z0-9_-]{20,}|\bxox[abposcer]-' || true)"
report "uuid"                 "$(g -iE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' || true)"
# Toolchain build numbers such as swiftlang-6.2.4.1.4 have the same shape and are allowed.
report "IPv4 literal"         "$(grep -rnoIE "${EXCL[@]}" '(^|[^0-9.-])([0-9]{1,3}\.){3}[0-9]{1,3}([^0-9.]|$)' . 2>/dev/null | grep -vE '(127\.0\.0\.1|0\.0\.0\.0)[^0-9]?$' || true)"
report "date with clock time" "$(g -E '20[0-9]{2}-[01][0-9]-[0-3][0-9][ T,]+[0-2][0-9]:[0-5][0-9]' || true)"
if [ -e clients.tsv ]; then report "installed client table" "clients.tsv (commit clients.example.tsv only)"; fi

[ "$fail" = 0 ] && echo "scrub check: clean"
exit $fail
