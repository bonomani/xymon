#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# tests/server/ports-linux-proc-net.sh
#
# A Linux host without netstat sends /proc/net/tcp, tcp6, udp and udp6, and the
# server makes netstat's list from them. Pins, through the real xymond_client
# and on the same sockets recorded both ways (tests/fixtures/linux-ports):
#   - the list is netstat's, line by line, the blanks at its end included: a line
#     without a state is counted only with them;
#   - PORT rules, on addresses, states and counts, give the same result;
#   - so they do for a big-endian host;
#   - a host that sends [ports] is judged from that, whatever else it sends;
#   - a last line that is cut off is left out, and without a byte order that is
#     known nothing is made up.

set -euo pipefail
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/../lib/assert.sh"

require_bin XYMOND_CLIENT xymond/xymond_client

here=$(cd "$(dirname "$0")" && pwd)
fix="$here/../fixtures/linux-ports"
work=$(mktempdir)
mkdir -p "$work/home"
cat > "$work/analysis.cfg" <<'CFG'
HOST=*
	PORT LOCAL=%[.:]8001$ STATE=LISTEN TEXT=v4listen
	PORT LOCAL=0.0.0.0:8001 TEXT=v4exact
	PORT LOCAL=:::8003 STATE=LISTEN TEXT=dualstack
	PORT LOCAL=127.0.0.1:8003 STATE=ESTABLISHED MIN=1 MAX=1 TRACK=mapped TEXT=v4mapped
	PORT LOCAL=::1:8005 MIN=3 COLOR=yellow TEXT=toofew
	PORT LOCAL=%^fd00:1:2:3:4:5:6:7:8006$ MIN=2 MAX=2 TEXT=ipv6
	PORT REMOTE=10.9.9.9:81 STATE=SYN_SENT TEXT=synsent
	PORT STATE=TIME_WAIT MIN=0 MAX=2 TRACK=timewait TEXT=timewait
	PORT STATE=%WAIT EXSTATE=TIME_WAIT MIN=2 MAX=2 TEXT=otherwaits
	PORT STATE=ESTABLISHED REMOTE=127.0.0.1:5302 TEXT=udpconnected
	PORT LOCAL=fe80::1234:5305 TEXT=linklocal
	PORT STATE=LISTEN EXLOCAL=%[.:]800[1-6]$ MIN=0 MAX=0 TEXT=unexpected
	PORT LOCAL=%[.:]9999$ TEXT=absent
CFG

sections() { # ORDER PREFIX
	local f
	printf '[ports]\n[byteorder]\n%s\n' "$1"
	for f in tcp tcp6 udp udp6; do printf '[net%s]\n' "$f"; cat "$fix/$2$f"; done
}

# ports: the "ports" status and port counts of the client report on stdin
ports() {
	{
		printf '@@client|1755640000|127.0.0.1|h.test|linux|linux|\n'
		cat
		printf '[mdstat]\nnone\n@@\n'
	} | env XYMONHOME="$work/home" XYMONTMP="$work" \
		"$XYMOND_CLIENT" --local --no-update --config="$work/analysis.cfg" \
		>"$work/out" 2>"$work/stderr.log" || fail "xymond_client exited non-zero: $(cat "$work/stderr.log")"
	# The kinds of message follow each other, some without a newline in between
	awk '{ gsub(/(data|status) h,test\./, "\n&"); print }' "$work/out" \
		| awk '/^status(\/[^ ]*)? h,test\./ || /^data h,test\./ { p = /h,test\.(ports|portcounts)( |$)/ } p'
}

sed 's/|$//' "$fix/netstat" > "$work/netstat"
want=$( { printf '[ports]\n'; cat "$work/netstat"; } | ports)
assert_contains "&green linklocal (found 1" "$want" "a line without a state is not counted for netstat's list, so nothing is compared"
assert_contains "&red absent (found 0" "$want" "the rules are not applied to netstat's list, so nothing is compared"
assert_contains "&green v4mapped (found 1" "$want" "the rules are not applied to netstat's list, so nothing is compared"
assert_contains "timewait:2" "$want" "no port counts are made from netstat's list, so nothing is compared"

assert_equal "$want" "$(sections "    1" "" | ports)" \
	"/proc/net does not give the list, the rules' results and the counts that netstat does"
assert_equal "$want" "$(sections "  256" be- | ports)" \
	"a big-endian host's /proc/net does not give what netstat does"

got=$( { printf '[ports]\n'; cat "$work/netstat"; sections "    1" "" | sed -e 1d -e 's/1F43/2222/'; } | ports)
assert_equal "$want" "$got" "a host that sends [ports] is not judged from it alone"

got=$( { sections "    1" "" | sed '/^\[netudp6\]/,$d'; printf '[netudp6]\n   0: 0000000000000000000000000'; echo; } | ports)
assert_contains "udp        0      0 127.0.0.1:5306" "$got" "the lines before one that is cut off are lost"
assert_not_contains "udp6" "$got" "a line that is cut off is reported"

for order in "" "77"; do
	got=$(sections "$order" "" | ports)
	assert_not_contains "8001 " "$got" "with byte order '$order', addresses are made up"
done

pass "PORT rules give the same results from /proc/net as from netstat, on a little- and a big-endian host"
