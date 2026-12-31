#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# tests/client/ports-without-netstat-linux.sh
#
# Pins what xymonclient-linux.sh sends for the port checks of a host without
# netstat: the files netstat takes its list from, each as it is in a section of
# its own, with the host's byte order before them, at the end of the report. A
# host with netstat sends none of them.
#
# Run on that block of the script, with a stub for cat, so it reads no socket.

set -euo pipefail
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/../lib/assert.sh"

SCRIPT="${XYMONCLIENT_LINUX:-$(find_root)/client/xymonclient-linux.sh}"
[ -f "$SCRIPT" ] || skip "$SCRIPT missing"

work=$(mktempdir)
mkdir "$work/bin"
sed -n '/^if ! command -v netstat/,/^exit$/p' "$SCRIPT" | sed '$d' > "$work/block.sh"
grep -q '\[byteorder\]' "$work/block.sh" || fail "the block for a host without netstat is gone from $SCRIPT, or changed"
[ "$(sed -n '/^if ! command -v netstat/,$p' "$SCRIPT" | grep -c -E '^(echo|if) ')" = 1 ] \
	|| fail "something is sent after /proc/net/tcp and its like: a report cut off by the size limit loses it"

stub() { printf '#!/bin/sh\n%s\n' "$2" > "$work/bin/$1"; chmod +x "$work/bin/$1"; }
stub cat 'echo "cat $*"'
sh=$(command -v sh)
ln -s "$(command -v od)" "$work/bin/od"
run() { PATH="$work/bin" "$sh" "$work/block.sh" 2>"$work/err"; }

out=$(run) || fail "the block exits non-zero without netstat: $(cat "$work/err")"
assert_equal "" "$(cat "$work/err")" "the block writes to the client's log"
order=$(sed -n 2p <<<"$out" | tr -d ' ')
case $order in
	1|256) ;;
	*) fail "[byteorder] is '$order', neither 1 nor 256" ;;
esac
assert_equal "[byteorder]
[nettcp]
cat /proc/net/tcp
[nettcp6]
cat /proc/net/tcp6
[netudp]
cat /proc/net/udp
[netudp6]
cat /proc/net/udp6" "$(sed 2d <<<"$out")" "without netstat, the kernel's files are not sent, or not as they are"

stub netstat 'echo "netstat ran"'
assert_equal "" "$(run)" "a host with netstat sends the kernel's files as well"

pass "a Linux client without netstat sends /proc/net/tcp, tcp6, udp and udp6 as they are, last, with its byte order"
