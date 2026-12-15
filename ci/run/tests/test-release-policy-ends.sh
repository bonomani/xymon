#!/usr/bin/env bash
# Release policy "ends": per family, variant and architecture, the newest and
# the oldest numbered release the lane file lists; "newest" is still one lane.
# The expected releases come from an "all" run of the same lane files and
# catalog, so a catalog refresh does not break the test.
set -euo pipefail
IFS=$' \t\n'

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/../../.." && pwd)"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT

# ids FAMILY POLICY -- the platform ids of a server, amd64 matrix, one per line
ids() {
  local out="${tmpdir}/$1-$2.out"
  (
    cd "${repo_root}/ci/run/ref"
    python3 build-ref-make-matrix.py --selected-family "$1" --selected-variant server \
      --selected-arch amd64 --selected-coverage-policy all --selected-rolling-policy include \
      --selected-release-policy "$2" --goal verify --build-tool make --compiler auto \
      --profile default --install-mode auto --github-output "${out}" >/dev/null 2>&1
  ) || fail "$1: the matrix did not build with release policy $2"
  grep -oE '"platform_id": ?"[a-z0-9_-]+"' "${out}" | sed -E 's/.*"([^"]+)"$/\1/' | sort -u
}

# numbered IDS -- the ids whose version is a number (not edge, latest, ...),
# sorted by version
numbered() {
  grep -E -- '-[0-9]+(_[0-9]+)*$' | awk -F- '{print $NF "\t" $0}' \
    | sort -t_ -k1,1n -k2,2n | cut -f2
}

checked=0
for family in openbsd netbsd freebsd alpine fedora ubuntu; do
  all="$(ids "${family}" all)"
  newest="$(ids "${family}" newest)"
  ends="$(ids "${family}" ends)"
  nums="$(printf '%s\n' "${all}" | numbered)"
  [ -n "${nums}" ] || continue
  want="$(printf '%s\n%s\n' "$(printf '%s\n' "${nums}" | head -n1)" "$(printf '%s\n' "${nums}" | tail -n1)" | sort -u)"

  [ "$(printf '%s\n' "${newest}" | wc -l)" -eq 1 ] || fail "${family}: newest kept more than one lane: ${newest}"
  [ "${newest}" = "$(printf '%s\n' "${nums}" | tail -n1)" ] || fail "${family}: newest kept ${newest}, not the newest numbered release"
  [ "${ends}" = "${want}" ] || fail "${family}: ends kept $(echo ${ends}), expected the oldest and newest listed: $(echo ${want})"
  checked=$((checked + 1))
done

[ "${checked}" -ge 3 ] || fail "only ${checked} families had numbered releases to check"
echo "PASS: release policy ends keeps the oldest and newest numbered release listed, newest keeps one (${checked} families)"
