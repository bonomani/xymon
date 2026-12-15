#!/usr/bin/env bash
# check-lanes-in-catalog.py: a lane naming a platform the catalog does not have
# fails, naming the lane file and the id; a release the catalog selects and no
# lane runs only warns; a variant of a release a lane runs (-slim, -intel) is
# not reported at all.
set -euo pipefail
IFS=$' \t\n'

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "${script_dir}/../../.." && pwd)"
check="${repo_root}/ci/run/ref/check-lanes-in-catalog.py"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

tmpdir="$(mktemp -d)"
trap 'rm -rf "${tmpdir}"' EXIT
mkdir "${tmpdir}/lanes"

cat > "${tmpdir}/catalog.yml" <<'EOF'
platforms:
  openbsd-8_0: {platform_os: openbsd, runtime: vm}
  openbsd-7_9: {platform_os: openbsd, runtime: vm}
  debian-12: {platform_os: debian, runtime: docker}
  debian-12-slim: {platform_os: debian, runtime: docker}
EOF
cat > "${tmpdir}/lanes/debian.yml" <<'EOF'
generated:
  platforms:
    - platform_id: debian-12
EOF

# Every lane id in the catalog: passes, and only the unrun release warns.
cat > "${tmpdir}/lanes/openbsd.yml" <<'EOF'
generated:
  platforms:
    - platform_id: openbsd-7_9
EOF
out="$(python3 "${check}" --lanes-dir "${tmpdir}/lanes" --availability "${tmpdir}/catalog.yml" 2>&1)" \
  || fail "every lane id is in the catalog, yet the check failed: ${out}"
case "${out}" in *"::warning"*"openbsd.yml does not run openbsd-8_0"*) ;; *) fail "the unrun openbsd-8_0 was not warned about: ${out}" ;; esac
case "${out}" in *"debian-12-slim"*) fail "debian-12-slim, a variant of the debian-12 a lane runs, was reported: ${out}" ;; esac

# A lane id the catalog dropped: fails, and names the file and the id.
cat > "${tmpdir}/lanes/openbsd.yml" <<'EOF'
generated:
  platforms:
    - platform_id: openbsd-8_0
    - platform_id: openbsd-7_6
EOF
rc=0
out="$(python3 "${check}" --lanes-dir "${tmpdir}/lanes" --availability "${tmpdir}/catalog.yml" 2>&1)" || rc=$?
[ "${rc}" -eq 1 ] || fail "a lane naming openbsd-7_6, which the catalog does not have, exited ${rc}, not 1"
case "${out}" in *"::error"*"openbsd.yml names openbsd-7_6"*) ;; *) fail "the error does not name the lane file and the id: ${out}" ;; esac

# The tree as it stands.
python3 "${check}" >/dev/null || fail "the tree's own lane files name platforms its catalog does not have"

echo "PASS: check-lanes-in-catalog.py fails on a lane id the catalog lacks, warns on an unrun release, and ignores variants"
