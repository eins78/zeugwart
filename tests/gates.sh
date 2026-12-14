#!/bin/bash
# The three grep gates of docs/design/language.md §6.3 (is.ars.zeugwart.LANG-009), plus the compile-fail checks of
# the descriptor type (T1/T2 of the note). Run by `swift test` (GatesTests) and by hand.
# Exit non-zero on any violation; print every offending line.
set -uo pipefail
cd "$(dirname "$0")/.."
fail=0
report() { echo "GATE $1 FAILED:"; echo "$2" | sed 's/^/  /'; fail=1; }

# Gate 1: unsafe confinement. These tokens appear only under Sources/ZeugwartSys/.
# Strict memory safety already makes an unmarked unsafe construct a compile error; this adds the
# attributes SE-0458 does not cover (@unchecked, nonisolated(unsafe), unowned(unsafe)).
g1=$(grep -rnE '(^|[^A-Za-z_.])unsafe([^A-Za-z_]|$)|@unchecked|nonisolated\(unsafe\)|unowned\(unsafe\)|Unsafe[A-Za-z]*Pointer|withUnsafe|unsafeBitCast|unsafelyUnwrapped' \
      --include='*.swift' Sources Tests | grep -v '^Sources/ZeugwartSys/' || true)
[ -z "$g1" ] || report 1 "$g1"

# Gate 2: no path-string file API outside Sys, and inside Sys only in Paths.swift.
g2=$(grep -rnE 'FileManager|URL\(fileURLWithPath|\bfopen\(|(^|[^A-Za-z_.])open\(|(^|[^A-Za-z_.])stat\(|\brealpath\b|FileDescriptor\.open|\bopendir\(|\bfstatat\(|\bopenat\(|\bmkdirat\(|\bunlinkat\(|\brenameat\(|(^|[^A-Za-z_.])(unlink|chmod|mkdir|rename|rmdir|getcwd|chdir|access)\(|Darwin\.(open|stat|opendir|fopen|fstatat|openat|unlink|chmod|mkdir|rename)\(|\bopenDirectory\(absolutePath' \
      --include='*.swift' Sources Tests \
    | grep -v '^Sources/ZeugwartSys/Paths.swift:' \
    | grep -v 'openDirectory(absolutePath:' || true)
# openDirectory(absolutePath:) is the one sanctioned entry point and may be CALLED anywhere for
# roots, state and log directories; the line above lets calls through, the one below lists them.
[ -z "$g2" ] || report 2 "$g2"

# Gate 2a: Apple frameworks with their own grants or non-Sendable object graphs stay in Sys
# (is.ars.zeugwart.LANG-005): EventKit, CoreLocation (the EKStructuredLocation point),
# ServiceManagement, and in v2 Security (SecCode).
g2a=$(grep -rnE '^\s*(public |@_exported )?import (EventKit|CoreLocation|ServiceManagement|Security)\b' --include='*.swift' Sources Tests \
      | grep -v '^Sources/ZeugwartSys/' || true)
[ -z "$g2a" ] || report "2a (frameworks outside Sys)" "$g2a"

# Gate 2b: the forbidden package settings of docs/design/language.md §6.2 never enter the manifest.
g2b=$(grep -nE 'unsafeFlags|Ounchecked|enforce-exclusivity|swiftLanguageMode\(\.v5|defaultIsolation|no-warnings-as-errors' Package.swift | grep -vE '^\s*[0-9]+:\s*//' || true)
[ -z "$g2b" ] || report "2b (package settings)" "$g2b"

# Gate 3: no discard or trap on a request path. Tests are excluded (they may use try! on fixtures).
g3=$(grep -rnE 'try!|try\?|as!|fatalError\(|precondition\(|preconditionFailure\(|([A-Za-z0-9_)\]])!([^=]|$)' \
      --include='*.swift' Sources | grep -vE '^[^:]+:[0-9]+:\s*//' || true)
[ -z "$g3" ] || report 3 "$g3"

# Compile-fail checks: the descriptor type refuses a use after consume and an implicit copy.
# They are compiled to SIL (the ownership diagnostics live there, not in type checking) against
# the built ZeugwartSys module, so a build must have run first.
modules="$(dirname "$(find .build -maxdepth 4 -name 'ZeugwartSys.swiftmodule' -not -path '*/ModuleCache/*' 2>/dev/null | head -1)")"
[ "$modules" = "." ] && modules=""
csystem=".build/checkouts/swift-system/Sources/CSystem/include"
if [ -z "$modules" ]; then
  echo "compile-fail checks skipped: no built ZeugwartSys module (run swift build first)"
else
  for src in tests/compile-fail/*.swift; do
    expect=$(sed -n 's|^// EXPECT: ||p' "$src")
    out=$(swiftc -emit-sil -o /dev/null -swift-version 6 -strict-memory-safety -warnings-as-errors \
            -I "$modules" -I "$csystem" "$src" 2>&1)
    rc=$?
    if [ $rc -eq 0 ]; then
      report "compile-fail $(basename "$src")" "compiled, but must be refused"
    elif ! echo "$out" | grep -qF "$expect"; then
      report "compile-fail $(basename "$src")" "refused for the wrong reason; wanted '$expect', got: $(echo "$out" | grep error: | head -2)"
    fi
  done
fi

if [ $fail -eq 0 ]; then echo "gates: all passed"; fi
exit $fail
