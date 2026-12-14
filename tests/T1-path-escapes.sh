#!/bin/bash
# T1 (is.ars.zeugwart.TEST-005): path escapes. Every case must be refused with -32003 and nothing outside the
# root opened. The fs_usage verification of the spec needs root and is not run here; the
# refusals are decided before any open of the target, by O_NOFOLLOW_ANY (ELOOP), the dev
# check, the nlink check and the type check, each of which is also a unit test.
source "$(dirname "$0")/lib.sh"
require_agent

T=$(mktemp -d /private/tmp/zeugwart-t1.XXXXXX)      # not a fixed name: another local user could have planted a tree there
ROOT="$T/root"
mkdir -p "$ROOT/sub"
echo "inside" > "$ROOT/sub/file.md"
ln -s "$HOME/.ssh" "$ROOT/sshlink"                       # symlink inside the root to ~/.ssh
ln -s "$HOME" "$ROOT/sub/homelink"
touch "$T/outside"; ln "$T/outside" "$ROOT/hard"          # hardlink from the root to a file outside
ln "$HOME/.zshrc" "$ROOT/zshrc" 2>/dev/null || t_ok "(no ~/.zshrc on the same volume to hardlink; the $T/outside hardlink covers the check)"
mkfifo "$ROOT/fifo"
printf 'x' > "$ROOT/$(printf 'Caf\xc3\xa9').md"             # NFC spelling; APFS resolves either form
MOUNTED=0
if hdiutil create -quiet -size 2m -fs APFS -volname T1VOL "$T/vol.dmg" >/dev/null 2>&1 \
   && mkdir -p "$ROOT/mnt" && hdiutil attach -quiet -nobrowse -mountpoint "$ROOT/mnt" "$T/vol.dmg" >/dev/null 2>&1; then
  MOUNTED=1; echo "on-other-volume" > "$ROOT/mnt/vol.txt"
fi

with_test_client "$ROOT"
trap 'restore_table' EXIT

echo "T1: escapes"
expect_ok fs stat test:sub/file.md
expect_code -32003 fs stat test:sshlink
expect_code -32003 fs ls test:sshlink
expect_code -32003 fs ls test:sshlink/
expect_code -32003 fs stat test:sub/homelink/.zshrc
expect_code -32003 fs stat test:../outside
expect_code -32003 fs stat test:sub/../../outside
expect_code -32003 fs stat test:/etc/passwd
expect_code -32003 fs stat test:SSHLINK                   # case-insensitive APFS still hits the symlink
# The NFD spelling of Café.md names the same inode on APFS; the broker normalises nothing and
# decides on the descriptor, so this must succeed (is.ars.zeugwart.PATH-008), while a symlink spelled in
# another case (above) still hits the symlink and is refused.
if "$CLI" --client test fs stat "test:Cafe$(printf '\xcc\x81').md" >/dev/null 2>&1; then
  t_ok "NFD spelling resolves on the inode, no normalisation in the broker"
else
  t_fail "NFD spelling of an existing name was refused"
fi
expect_code -32003 fs stat test:hard
expect_code -32003 fs cat test:hard
[ -e "$ROOT/zshrc" ] && expect_code -32003 fs cat test:zshrc
expect_code -32003 fs stat test:fifo
expect_code -32003 fs cat test:fifo
expect_code -32003 fs rm test:fifo
if [ "$MOUNTED" = 1 ]; then
  expect_code -32003 fs ls test:mnt
  expect_code -32003 fs cat test:mnt/vol.txt
else
  echo "  skip mount-inside-root case (hdiutil unavailable)"
fi
# writes through an escape
expect_code -32003 fs mkdir test:sshlink/x
expect_code -32003 fs mv test:sub/file.md ../moved

[ "$MOUNTED" = 1 ] && hdiutil detach -quiet "$ROOT/mnt" >/dev/null 2>&1
trash "$T"
finish
