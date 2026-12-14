#!/bin/bash
# T3c: the mirror's M3 behaviour on a scratch root (is.ars.zeugwart.TEST-010), through the installed agent and a
# scratch `test` client: the size+mtime quick check, mtimes preserved through fs.write, an
# oversize file skipped without failing the run, --checksum forcing the content compare, and
# --delete removing what is gone locally. Runs before the real archive roots carry the mirror.
source "$(dirname "$0")/lib.sh"

BASE=$(mktemp -d /private/tmp/zeugwart-t3c.XXXXXX)      # not a fixed name: another local user could have planted a tree there
SRC="$BASE/src"
ROOT="$BASE/root"
require_agent
mkdir -p "$SRC/d" "$ROOT"
printf 'one' > "$SRC/a.txt"
printf 'two' > "$SRC/d/b.txt"
ln -s a.txt "$SRC/link"
dd if=/dev/zero of="$SRC/big.bin" bs=1m count=0 seek=65 2>/dev/null     # sparse, 65 MiB: above the frame
touch -t 202001020304.05 "$SRC/a.txt"
with_test_client "$ROOT"

mirror() { "$CLI" --client "$TEST_CLIENT" mirror "$SRC" "$TEST_CLIENT" "$@" 2>&1; }
summary() { sed -n 's/^mirror .*: //p' | tail -1; }
mtime_ns() { /usr/bin/python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$1"; }

echo "T3c: first run writes the small files, skips the symlink and the oversize file"
S=$(mirror --delete | summary); echo "  | $S"
[[ "$S" == *"written=2 "* && "$S" == *"skipped_symlinks=1 "* && "$S" == *"skipped_oversize=1 "* && "$S" == *"failures=0" ]] && t_ok "$S" || t_fail "$S"
[ "$(cat "$ROOT/a.txt")" = "one" ] && [ "$(cat "$ROOT/d/b.txt")" = "two" ] && t_ok "content arrived" || t_fail "content differs"
[ ! -e "$ROOT/big.bin" ] && [ ! -e "$ROOT/link" ] && t_ok "oversize file and symlink not written" || t_fail "oversize file or symlink written"
[ "$(mtime_ns "$SRC/a.txt")" = "$(mtime_ns "$ROOT/a.txt")" ] && t_ok "mtime preserved to the nanosecond ($(mtime_ns "$ROOT/a.txt"))" || t_fail "mtime not preserved: $(mtime_ns "$SRC/a.txt") vs $(mtime_ns "$ROOT/a.txt")"

echo "T3c: second run is a quick check only (nothing read, nothing written)"
T1=$(date +%s%N 2>/dev/null || date +%s); ROWS_BEFORE=$(grep -c "	$TEST_CLIENT	fs.read	" "$LOGS/audit.tsv")
S=$(mirror --delete | summary); echo "  | $S"
ROWS_AFTER=$(grep -c "	$TEST_CLIENT	fs.read	" "$LOGS/audit.tsv")
[[ "$S" == *"written=0 unchanged=2 "* ]] && t_ok "unchanged=2" || t_fail "$S"
[ "$ROWS_BEFORE" = "$ROWS_AFTER" ] && t_ok "no fs.read in the audit log for the quick check" || t_fail "fs.read rows appeared ($ROWS_BEFORE -> $ROWS_AFTER)"

echo "T3c: --checksum compares content and finds nothing to write"
S=$(mirror --delete --checksum | summary); echo "  | $S"
ROWS_CHECK=$(grep -c "	$TEST_CLIENT	fs.read	" "$LOGS/audit.tsv")
[[ "$S" == *"written=0 unchanged=2 "* ]] && [ "$ROWS_CHECK" -gt "$ROWS_AFTER" ] && t_ok "unchanged=2 with fs.read rows" || t_fail "$S (read rows $ROWS_AFTER -> $ROWS_CHECK)"

echo "T3c: a changed file and a merely touched file are both rewritten, with their mtimes"
printf 'three' > "$SRC/a.txt"
touch -t 202001020304.05 "$SRC/d/b.txt"       # mtime moved, content same
S=$(mirror --delete | summary); echo "  | $S"
[[ "$S" == *"written=2 unchanged=0 "* ]] && [ "$(cat "$ROOT/a.txt")" = "three" ] && [ "$(cat "$ROOT/d/b.txt")" = "two" ] && t_ok "a.txt and b.txt rewritten" || t_fail "$S"
[ "$(mtime_ns "$SRC/a.txt")" = "$(mtime_ns "$ROOT/a.txt")" ] && [ "$(mtime_ns "$SRC/d/b.txt")" = "$(mtime_ns "$ROOT/d/b.txt")" ] && t_ok "both mtimes preserved" || t_fail "mtimes not preserved"
chmod 600 "$SRC/a.txt"
S=$(mirror --delete | summary); echo "  | $S"
[[ "$S" == *"written=1 unchanged=1 "* ]] && [ "$(stat -f %Lp "$ROOT/a.txt")" = "600" ] && t_ok "a mode change alone is rewritten and the bits arrive (600)" || t_fail "$S mode=$(stat -f %Lp "$ROOT/a.txt")"

echo "T3c: --delete removes what is gone locally, deepest first"
trash "$SRC/d"
S=$(mirror --delete | summary); echo "  | $S"
[[ "$S" == *"removed=2 "* ]] && [ ! -e "$ROOT/d" ] && t_ok "file and directory removed" || t_fail "$S"

echo "T3c: a dead socket fails fast with a non-zero exit (the callers' fallback trigger)"
if "$CLI" --client no-such-client ping >/dev/null 2>&1; then t_fail "ping to a missing socket succeeded"; else t_ok "ping to a missing socket exits non-zero"; fi

trash "$BASE"
finish
