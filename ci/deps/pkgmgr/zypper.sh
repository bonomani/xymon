#!/usr/bin/env bash
# openSUSE "zypper" backend plugin, sourced by install-packages.sh.
# shellcheck shell=bash

pkg_installed() {
  rpm -q "$1" >/dev/null 2>&1
}

pkg_available() {
  zypper --non-interactive info "$1" >/dev/null 2>&1
}

# ZYPP_MULTICURL=0 turns off libzypp's metalink multi-mirror downloader, so
# each file comes straight from download.opensuse.org's content-aware redirect
# rather than trying two mirrors first. The secondary arches (s390x, arm64) are
# thinly mirrored: the metalink's first mirrors 404 the arch's RPMs and only the
# third attempt -- the origin -- has them, which on an emulated lane turned a
# minutes-long install into hours. It is set through env so it survives the sudo
# in ci_deps_as_root, which would otherwise strip it.
#
# --no-recommends, as apt.sh's --no-install-recommends: what a package requires,
# not what it recommends. --no-refresh because pkg_pre_install() already
# refreshed, so the per-package installs need not re-check the metadata.
pkg_install_one() {
  ci_deps_as_root env ZYPP_MULTICURL=0 zypper --non-interactive --no-refresh install --no-recommends "$1"
}

pkg_pre_install() {
  # Refresh metadata before installing, over the same single-origin path.
  ci_deps_as_root env ZYPP_MULTICURL=0 zypper --non-interactive refresh
}
