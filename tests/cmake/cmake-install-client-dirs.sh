#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# tests/cmake/cmake-install-client-dirs.sh
#
# The CMake build takes the client's etc, bin, tmp and logs directories as the
# make build does (install-client-dirs.sh): -DINSTALLCLIENT{ETC,BIN,TMP,LOG}DIR.
# Unset, empty, or the default spelled otherwise, nothing moves and nothing is
# linked, and the client's home is 755 even under umask 077. Each relocated
# directory is linked back from its old place under XYMONCLIENTHOME, the
# drop-in directories the shipped configs include are made in the relocated
# etc, a reinstall succeeds, a relocated directory that already exists keeps
# its mode, and a real directory left where a link has to go stops the install
# before anything is installed.
#
# Not covered, because the CMake build does not do it: a client-only make build
# also fills these from the INSTALLETCDIR/BINDIR/TMPDIR configure.client takes.
#
# One client build of this tree, configured again for each layout, installed
# into scratch DESTDIRs. Run only through tests/testsuite-cmake: it configures
# and builds a CMake tree of its own.

set -euo pipefail
# shellcheck source=tests/lib/assert.sh
. "$(dirname "$0")/../lib/assert.sh"

[ -n "${XYMON_CMAKE_BUILDDIR:-}" ] || skip "not a CMake build (run through tests/testsuite-cmake)"
command -v cmake >/dev/null 2>&1 || skip "cmake not found"

ROOT=$(find_root)
work=$(mktempdir)
# bsd_local builds every path from XYMON_BSD_LOCALBASE, so the client's home is
# known on any platform: a client-only build's home is its XYMONTOPDIR.
home=/xc/libexec/xymon

configure() {  # configure [-DVAR=value...] -- (re)configure and build the one tree
	cmake -S "$ROOT" -B "$work/b" -DXYMON_VARIANT=client -DXYMON_LAYOUT=bsd_local -DXYMON_BSD_LOCALBASE=/xc \
		"$@" >"$work/configure.log" 2>&1 || fail "configuring a client build with $* failed: $(tail -5 "$work/configure.log")"
	cmake --build "$work/b" -j 4 >"$work/build.log" 2>&1 \
		|| fail "building the client with $* failed: $(tail -5 "$work/build.log")"
}

install_to() {  # install_to <stage> -- returns cmake's status
	DESTDIR=$1 cmake --install "$work/b" >"$1.log" 2>&1
}

# not_moved <stage> <what> -- the default layout: real directories, files in
# the client's home, nothing installed outside it.
not_moved() {
	local st=$1 what=$2 d
	for d in etc bin tmp logs; do
		[ -d "$st$home/$d" ] && [ ! -L "$st$home/$d" ] \
			|| fail "$what: $home/$d is not a real directory"
	done
	[ -f "$st$home/etc/xymonclient.cfg" ] || fail "$what: no xymonclient.cfg in $home/etc"
	[ -f "$st$home/bin/xymonclient.sh" ] || fail "$what: no xymonclient.sh in $home/bin"
	for dd in clientlaunch.d xymonclient.d; do
		[ -d "$st$home/etc/$dd" ] || fail "$what: no $home/etc/$dd, which the shipped config includes"
	done
	[ "$(ls "$st")" = xc ] || fail "$what: installed outside the client's home: $(ls "$st" | tr '\n' ' ')"
}

# ---- unset: the old layout, nothing linked, the home 755 under umask 077 ----
# A package may be built under umask 077; the xymon user must still enter the
# client's home.
configure
(umask 077 && install_to "$work/plain") || fail "cmake --install failed in the default layout: $(tail -5 "$work/plain.log")"
not_moved "$work/plain" "unset"
mode=$(ls -ld "$work/plain$home" | cut -c1-10)
[ "$mode" = drwxr-xr-x ] || fail "built under umask 077, the client's home $home is $mode, not drwxr-xr-x"

# ---- empty: the same as unset ------------------------------------------------
configure -DINSTALLCLIENTETCDIR= -DINSTALLCLIENTBINDIR= -DINSTALLCLIENTTMPDIR= -DINSTALLCLIENTLOGDIR=
install_to "$work/empty" || fail "cmake --install failed with every INSTALLCLIENT*DIR empty: $(tail -5 "$work/empty.log")"
not_moved "$work/empty" "every INSTALLCLIENT*DIR empty"

# ---- the default spelled otherwise: still the default, twice -----------------
# A trailing slash, a doubled slash, and a path through a symlinked parent all
# name $home/etc: no link, no stop, on the first install and the second. lnk is
# a link in the scratch root to the home, as /home is to /export/home on Solaris.
for spelling in slash:$home/etc/ dslash:${home%/xymon}//xymon/etc via:/lnk/etc; do
	st=$work/${spelling%%:*} to=${spelling#*:}
	mkdir -p "$st"
	[ "${spelling%%:*}" != via ] || ln -s "${home#/}" "$st/lnk"
	configure -DINSTALLCLIENTETCDIR="$to"
	for n in 1 2; do
		install_to "$st" || fail "install $n with INSTALLCLIENTETCDIR=$to, which is $home/etc, failed: $(tail -5 "$st.log")"
	done
	[ -d "$st$home/etc" ] && [ ! -L "$st$home/etc" ] \
		|| fail "INSTALLCLIENTETCDIR=$to was taken for a relocation: $home/etc is not a real directory"
	[ -f "$st$home/etc/xymonclient.cfg" ] || fail "INSTALLCLIENTETCDIR=$to put no xymonclient.cfg in $home/etc"
done

# ---- set: files where asked, the old paths linked to them -------------------
configure -DINSTALLCLIENTETCDIR=/etc/xymon-client -DINSTALLCLIENTBINDIR=/usr/libexec/xymon-client \
	-DINSTALLCLIENTTMPDIR=/var/tmp/xymon-client -DINSTALLCLIENTLOGDIR=/var/log/xymon-client/

st=$work/moved
install_to "$st" || fail "cmake --install failed with the directories relocated: $(tail -5 "$st.log")"
[ -f "$st/etc/xymon-client/xymonclient.cfg" ] \
	|| fail "INSTALLCLIENTETCDIR was not used: no xymonclient.cfg in /etc/xymon-client"
[ -f "$st/usr/libexec/xymon-client/xymonclient.sh" ] \
	|| fail "INSTALLCLIENTBINDIR was not used: no xymonclient.sh in /usr/libexec/xymon-client"
for dd in clientlaunch.d xymonclient.d; do
	[ -d "$st/etc/xymon-client/$dd" ] || fail "the relocated install made no /etc/xymon-client/$dd, which the shipped config includes"
done
# The trailing slash given for INSTALLCLIENTLOGDIR is not part of the link.
for pair in etc:/etc/xymon-client bin:/usr/libexec/xymon-client tmp:/var/tmp/xymon-client logs:/var/log/xymon-client; do
	d=${pair%%:*} to=${pair#*:}
	[ -d "$st$to" ] || fail "the relocated $d directory $to was not created"
	[ -L "$st$home/$d" ] || fail "$home/$d was not linked to its new place $to"
	got=$(readlink "$st$home/$d")
	[ "$got" = "$to" ] || fail "$home/$d links to '$got', expected '$to'"
done

install_to "$st" || fail "a second cmake --install of the same layout failed: $(tail -5 "$st.log")"
[ -L "$st$home/etc" ] || fail "a reinstall replaced the link $home/etc"

# A relocated directory that already exists keeps its mode: it may be shared
# with the rest of the system.
mkdir -p "$work/shared/etc/xymon-client"
chmod 700 "$work/shared/etc/xymon-client"
install_to "$work/shared" || fail "cmake --install failed into an existing relocated etc: $(tail -5 "$work/shared.log")"
mode=$(ls -ld "$work/shared/etc/xymon-client" | cut -c1-10)
[ "$mode" = drwx------ ] || fail "cmake --install changed an existing relocated etc's mode to $mode"

# A real directory where the link goes: an earlier install of the default
# layout. The install stops, says what to do, and installs nothing.
old=$work/old
mkdir -p "$old$home/etc"
if install_to "$old"; then
	fail "cmake --install went ahead with a real $home/etc where the link to /etc/xymon-client goes"
fi
# CMake wraps the message across lines: join them before matching.
said=$(tr -s ' \n' '  ' <"$old.log")
case $said in
*"$home/etc is a real directory"*"Move its contents to /etc/xymon-client"*) ;;
*) fail "the install stopped without saying why: $(tail -5 "$old.log")" ;;
esac
[ ! -e "$old/etc/xymon-client/xymonclient.cfg" ] \
	|| fail "the install stopped on the real $home/etc only after installing files"

pass "a CMake client install puts etc, bin, tmp and logs where INSTALLCLIENT*DIR say, links them back under XYMONCLIENTHOME, changes nothing when they are unset, empty or another spelling of the default, keeps the client's home 755, leaves an existing relocated directory's mode alone, and stops on a real directory in the way"
