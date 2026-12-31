#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# tests/rrd/netstat-linux-proc-net-snmp.sh
#
# The TCP and UDP counters of a Linux host, taken from /proc/net/snmp. Pins,
# through the real xymond_client and xymond_rrd:
#   - [netsnmp] is what is recorded wherever a client sends it, with a netstat
#     that works, without one, or with BusyBox's, whose [netstat] is empty;
#   - each dataset gets the counter "netstat -s" has for it, found by its name,
#     whatever other columns there are;
#   - a counter that is missing or no number is unknown, not another one's;
#   - an older client's [netstat] is recorded as before, and a host whose
#     client is updated goes on in the same RRD.

set -euo pipefail
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/../lib/assert.sh"

require_bin XYMOND_CLIENT "xymond/xymond_client"
require_bin XYMOND_RRD "xymond/xymond_rrd"
require_cc
require_gnu_make
ROOT=$(find_root)

work=$(mktempdir)
ts=$(date +%s)
mkdir -p "$work/tmp" "$work/home/etc" "$work/rrd"
: > "$work/home/etc/analysis.cfg"
: > "$work/hosts.cfg"

rrddef=$(xymon_makevar "$ROOT" RRDDEF)
rrdincdir=$(xymon_makevar "$ROOT" RRDINCDIR)
rrdlibs=$(xymon_makevar "$ROOT" RRDLIBS)
[ -n "$rrdlibs" ] || rrdlibs="-lrrd"
harness_ldflags=$(xymon_ldflags "$ROOT")
# shellcheck disable=SC2086  # configured flags are deliberate word-split lists
"$CC" -iquote "$ROOT/include" $rrddef $rrdincdir \
	-o "$work/rrd-lastupdate" \
	"$ROOT/tests/rrd/inode-unix-columns-harness.c" $rrdlibs $harness_ldflags \
	2>"$work/cc.log" || { cat "$work/cc.log" >&2; fail "librrd last-update harness does not compile"; }

snmp='Ip: Forwarding DefaultTTL InReceives
Ip: 1 64 786
Tcp: RtoAlgorithm RtoMin RtoMax MaxConn ActiveOpens PassiveOpens AttemptFails EstabResets CurrEstab InSegs OutSegs RetransSegs InErrs OutRsts InCsumErrors
Tcp: 1 200 120000 -1 104 105 106 107 108 114 113 116 0 0 0
Udp: InDatagrams NoPorts InErrors OutDatagrams RcvbufErrors SndbufErrors InCsumErrors IgnoredMulti MemErrors
Udp: 101 9 103 102 9 9 9 9 9
UdpLite: InDatagrams NoPorts InErrors OutDatagrams
UdpLite: 1 2 3 4'
# Other values than above, so that what is recorded tells which was read
cooked='Ip:
    786 total packets received
Tcp:
    204 active connection openings
    205 passive connection openings
    206 failed connection attempts
    207 connection resets received
    208 connections established
    214 segments received
    213 segments sent out
    216 segments retransmitted
Udp:
    201 packets received
    9 packets to unknown port received
    203 packet receive errors
    202 packets sent'

# record HOST NETSTAT [NETSNMP]: a client report through both programs; without
# a third argument the client sends no [netsnmp]. Prints the RRD's values, in
# the order of its datasets.
record() {
	local u
	{
		printf '@@client|%s|127.0.0.1|%s|linux|linux|\n[netstat]\n' "$ts" "$1"
		if [ -n "$2" ]; then printf '%s\n' "$2"; fi
		if [ $# -gt 2 ]; then printf '[netsnmp]\n%s\n' "$3"; fi
		printf '[mdstat]\nnone\n@@\n'
	} | env XYMONHOME="$work/home" XYMONTMP="$work/tmp" \
		"$XYMOND_CLIENT" --local --no-update --config="$work/home/etc/analysis.cfg" \
		>"$work/client.out" 2>"$work/client.log" \
		|| { cat "$work/client.log" >&2; fail "xymond_client exited non-zero"; }
	# Its messages follow each other without a newline in between
	sed "s/\\(.\\)data $1\\./\\1@data $1./" "$work/client.out" | tr '@' '\n' \
		| awk -v h="data $1.netstat" '$0 == h { p = 1; print; next } /^(data|status) / { p = 0 } p' > "$work/msg"
	{
		printf '@@data|%s|127.0.0.1|origin|%s|netstat|linux|/\n' "$ts" "$1"
		cat "$work/msg"
		printf '\n@@\n'
	} | env XYMONHOME="$work/home" XYMONTMP="$work/tmp" XYMONRUNDIR="$work/tmp" \
		HOSTSCFG="!$work/hosts.cfg" \
		"$XYMOND_RRD" --rrddir="$work/rrd" >"$work/worker.log" 2>&1 \
		|| { cat "$work/worker.log" >&2; fail "xymond_rrd exited non-zero"; }
	u=$("$work/rrd-lastupdate" "$work/rrd/$1/netstat.rrd" 2>/dev/null || true)
	awk '/^[0-9]+:/ { $1 = ""; sub(/^ */, ""); print; exit }' <<<"$u"
}

fromsnmp="101 102 103 104 105 106 107 108 U U U U 113 114 U 116"
fromcooked="201 202 203 204 205 206 207 208 U U U U 213 214 U 216"

assert_equal "$fromsnmp" "$(record none "" "$snmp")" "without netstat, /proc/net/snmp is not recorded as netstat -s was"
assert_equal "$fromsnmp" "$(record both "$cooked" "$snmp")" "with a netstat that works, /proc/net/snmp does not go first"
assert_equal "$fromcooked" "$(record older "$cooked")" "an older client's netstat -s is no longer recorded as before"
assert_equal "$fromcooked" "$(record empty "$cooked" "")" "with an empty [netsnmp], netstat -s is not recorded"

ts=$((ts+300))
assert_equal "$fromsnmp" "$(record older "" "$snmp")" "a host whose client is updated does not go on in its RRD"

# Columns added, moved and missing, and values that are not counters
odd='Tcp: RtoAlgorithm New CurrEstab ActiveOpens PassiveOpens InSegs OutSegsX OutSegs RetransSegs
Tcp: 1 5 108 104 -7 114 6 113 123456789012345678901
Udp: OutDatagrams InDatagrams InErrors
Udp: 102 101 x3'
assert_equal "101 102 U 104 U U U 108 U U U U 113 114 U U" "$(record odd "" "$odd")" \
	"counters are not found by name, or one that is missing or no number is not unknown"

pass "xymond records Linux TCP and UDP counters from /proc/net/snmp, and from netstat -s where a client does not send it"
