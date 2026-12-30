#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# tests/xymonnet/xymonping-options.sh
#
# Pins that xymonping refuses an out-of-range or non-numeric --max-pps by name,
# and accepts a valid one quietly. The guard is in main()'s option loop
# (xymonnet/xymonping.c), emitted while parsing arguments and before any socket
# is opened, so the check needs no ICMP socket and runs for any user -- the
# exit code, which depends on whether this user gets an unprivileged socket,
# does not enter into it.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tests/lib/assert.sh
. "$here/../lib/assert.sh"

require_bin XYMONPING xymonnet/xymonping

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Zero is below the 1..1000000 range and is refused by name.
"$XYMONPING" --max-pps=0 </dev/null >"$work/out" 2>"$work/err" || :
grep -q 'Ignoring --max-pps=0' "$work/err" \
	|| { cat "$work/err" >&2; fail "--max-pps=0 is out of range and should be refused by name"; }

# A non-numeric value is refused the same way.
"$XYMONPING" --max-pps=abc </dev/null >"$work/out" 2>"$work/err" || :
grep -q 'Ignoring --max-pps=abc' "$work/err" \
	|| { cat "$work/err" >&2; fail "a non-numeric --max-pps should be refused by name"; }

# A value inside the range is accepted silently.
"$XYMONPING" --max-pps=100 </dev/null >"$work/out" 2>"$work/err" || :
if grep -q 'max-pps' "$work/err"; then
	cat "$work/err" >&2; fail "a valid --max-pps should not be warned about"
fi

pass "xymonping refuses an out-of-range or non-numeric --max-pps by name and accepts a valid one quietly"
