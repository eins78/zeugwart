#!/bin/bash
# T2 (is.ars.zeugwart.TEST-006): the admin client's socket, approached by other local users.
#
# Runs as root, because only root can both verify the socket is live (as its owner) and run a
# probe as a different user without a password:
#     sudo T2_USER=<another local user> <repo>/tests/T2-peer-uid.sh
# With a non-default bundle id or admin client, pass ZEUGWART_BUNDLE_ID / ZEUGWART_ADMIN_CLIENT
# the same way (sudo drops the caller's environment).
#
# Every path is pinned to the OWNER of this script file (the user who installed the broker), never
# to $HOME: under sudo, $HOME is root's or the admin account's, and the earlier version of this
# test pointed at the wrong place. The probe is inline python3, which every user can execute;
# the earlier version ran the CLI from ~/Applications (0700), so "permission denied" came from
# execve, not from connect(2), and matched the pass pattern without ever touching the socket.
#
# Two probes:
#   1. as T2_USER (required): connect(2) must fail with EACCES. ~/Library is 0700, the socket
#      directory is 0700, the socket file is 0600; the kernel refuses before the broker sees
#      anything. The marker line printed by the probe carries the uid it ran as and the errno.
#   2. as root: connect(2) succeeds (root passes every mode bit), so the broker's own peer-uid
#      check must answer -32001 and write an `unauthorised` row to the audit log. That is the
#      spec's literal pass criterion, on the live socket.
set -uo pipefail

OWNER=$(stat -f %Su "$0")
OWNER_UID=$(id -u "$OWNER")
OWNER_HOME=$(dscl . -read "/Users/$OWNER" NFSHomeDirectory | awk '{print $2}')
OTHER="${T2_USER:?set T2_USER to a local user other than the owner}"
BUNDLE_ID="${ZEUGWART_BUNDLE_ID:-is.ars.zeugwart}"
ADMIN_CLIENT="${ZEUGWART_ADMIN_CLIENT:-agent}"
CLI="$OWNER_HOME/Applications/${ZEUGWART_APP_NAME:-Zeugwart}.app/Contents/MacOS/zeugwart-cli"
SOCK="$OWNER_HOME/Library/Application Support/$BUNDLE_ID/clients/$ADMIN_CLIENT/sock"
T_FAILED=0
t_ok()   { echo "  ok   $*"; }
t_fail() { echo "  FAIL $*"; T_FAILED=1; }

if [ "$(id -u)" != 0 ]; then
  echo "T2 must run as root. In a Terminal of an admin user:"
  echo "    sudo T2_USER=<user> $(cd "$(dirname "$0")" && pwd)/T2-peer-uid.sh"
  exit 3
fi
[ -n "$OWNER_HOME" ] || { echo "cannot resolve the home of $OWNER"; exit 2; }
[ "$OTHER" != "$OWNER" ] || { echo "T2_USER must be a user other than the owner $OWNER"; exit 2; }
id -u "$OTHER" >/dev/null 2>&1 || { echo "no such user: $OTHER"; exit 2; }
OTHER_UID=$(id -u "$OTHER")
[ -x "$CLI" ] || { echo "no CLI at $CLI (install first)"; exit 2; }
[ -S "$SOCK" ] || { echo "no $ADMIN_CLIENT socket at $SOCK (register first)"; exit 2; }
echo "owner=$OWNER($OWNER_UID) other=$OTHER($OTHER_UID) socket=$SOCK"

# Liveness, as the owner: the socket must be the running broker's, or EACCES below proves nothing.
if ping=$(sudo -n -u "$OWNER" "$CLI" --client "$ADMIN_CLIENT" ping 2>&1); then
  t_ok "broker answers its owner: $ping"
else
  echo "the broker does not answer its owner ($OWNER): $ping"; exit 2
fi

# The probe. It prints exactly one marker line, so the shell can tell "ran and connect failed"
# (T2_CONNECT_ERRNO) from "ran and connected" (T2_CONNECTED) from "never ran" (no marker).
PROBE='
import errno, os, socket, sys
path = sys.argv[1]
uid = os.getuid()
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(5)
try:
    s.connect(path)
except OSError as e:
    code = e.errno if e.errno is not None else -1
    print("T2_CONNECT_ERRNO %d %d %s" % (uid, code, errno.errorcode.get(code, str(e))))
    sys.exit(0)
s.sendall(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"sys.ping\"}\n")
buf = b""
try:
    while not buf.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        buf += chunk
except OSError as e:
    print("T2_CONNECTED %d read-error %s" % (uid, e))
    sys.exit(0)
print("T2_CONNECTED %d %s" % (uid, buf.decode("utf-8", "replace").strip()))
'

echo "probe 1: connect as $OTHER"
out=$(sudo -n -u "$OTHER" /usr/bin/python3 -c "$PROBE" "$SOCK" 2>&1); rc=$?
case "$out" in
  *"T2_CONNECT_ERRNO $OTHER_UID 13 EACCES"*)
    t_ok "connect(2) as uid $OTHER_UID failed with EACCES, before the broker was reached" ;;
  *"T2_CONNECT_ERRNO $OTHER_UID "*)
    t_fail "connect(2) as uid $OTHER_UID failed, but not with EACCES: $out" ;;
  *"T2_CONNECTED $OTHER_UID "*)
    t_fail "uid $OTHER_UID reached the socket: $out" ;;
  *)
    t_fail "the probe did not run as $OTHER (no marker, rc=$rc): $out" ;;
esac

echo "probe 2: connect as root (connect succeeds; the broker must refuse)"
start_ns=$(( $(date +%s) * 1000000000 ))
out=$(/usr/bin/python3 -c "$PROBE" "$SOCK" 2>&1); rc=$?
case "$out" in
  *'T2_CONNECTED 0 '*'"code":-32001'*)
    t_ok "broker answered uid 0 with -32001: ${out#*T2_CONNECTED 0 }" ;;
  *"T2_CONNECTED 0 "*)
    t_fail "root connected but the broker did not answer -32001: $out" ;;
  *)
    t_fail "root probe did not connect (rc=$rc): $out" ;;
esac
sleep 0.2
row=$(sudo -n -u "$OWNER" "$CLI" audit tail 50 2>/dev/null \
      | awk -F'\t' -v t="$start_ns" -v c="$ADMIN_CLIENT" '$1 >= t && $2 == c && $3 == "sys.ping" && $9 == "unauthorised"' | tail -1)
if [ -n "$row" ]; then
  t_ok "audit row: $(echo "$row" | tr '\t' ' ')"
else
  t_fail "no unauthorised audit row for the root probe"
fi

if [ "$T_FAILED" = 0 ]; then echo "T2-peer-uid.sh: PASS"; exit 0; else echo "T2-peer-uid.sh: FAIL"; exit 1; fi
