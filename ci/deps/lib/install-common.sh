#!/usr/bin/env bash
set -euo pipefail

CI_DEPS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ci_deps_enable_trace() {
  if [[ -n "${CI:-}" || -n "${DEBUG:-}" ]]; then
    set -x
  fi
}

ci_deps_init_cli() {
  mode="install"
  print_list="0"
  report_json_path="${CI_DEPS_REPORT_JSON:-}"
  build_tool="${CI_DEPS_BUILD_TOOL:-}"
  family=""
  os_name=""
  version=""
  report_pkgmgr=""
}

ci_deps_parse_cli() {
  local require_family="${1:-1}"
  local require_os="${2:-1}"
  shift 2 || true

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --print)
        print_list="1"
        if [[ "${mode}" == "install" ]]; then
          mode="print"
        fi
        shift
        ;;
      --check-only)
        mode="check"
        shift
        ;;
      --install)
        mode="install"
        shift
        ;;
      --report-json)
        report_json_path="${2:-}"
        shift 2
        ;;
      --report-json=*)
        report_json_path="${1#*=}"
        shift
        ;;
      --build-tool)
        build_tool="${2:-}"
        shift 2
        ;;
      --build-tool=*)
        build_tool="${1#*=}"
        shift
        ;;
      --family)
        family="$2"
        shift 2
        ;;
      --os)
        os_name="$2"
        shift 2
        ;;
      --version)
        version="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown argument: $1" >&2
        usage
        exit 1
        ;;
    esac
  done

  if [[ "${require_family}" == "1" && -z "${family}" ]]; then
    echo "Missing required --family flag." >&2
    usage
    exit 2
  fi

  if [[ "${require_os}" == "1" && -z "${os_name}" ]]; then
    echo "Missing required --os flag." >&2
    usage
    exit 2
  fi
}

ci_deps_setup_variant_defaults() {
  ENABLE_LDAP="${ENABLE_LDAP:-ON}"
  ENABLE_SNMP="${ENABLE_SNMP:-ON}"
  VARIANT="${VARIANT:-server}"
  DEPS_VARIANT="${VARIANT}"
  case "${VARIANT}" in
    server|client|localclient)
      ;;
    *)
      echo "Unsupported VARIANT: ${VARIANT}" >&2
      exit 2
      ;;
  esac

  CI_COMPILER="${CI_COMPILER:-}"
}

ci_deps_build_os_key() {
  os_key="${os_name}"
  if [[ -n "${version}" ]]; then
    os_key="${os_name}_${version}"
  fi
}

ci_deps_init_linux_installer() {
  local pkgmgr="${1:-}"
  shift || true

  if [[ -z "${pkgmgr}" ]]; then
    echo "Missing package manager for Linux installer initialization" >&2
    exit 2
  fi

  ci_deps_init_cli
  ci_deps_parse_cli 1 1 "$@"
  ci_deps_setup_variant_defaults
  report_pkgmgr="${pkgmgr}"
  ci_deps_build_os_key
  ci_deps_resolve_packages "${pkgmgr}" "${family}" "${os_key}"
}

ci_deps_resolve_packages() {
  local pkgmgr="$1"
  local family_key="$2"
  local os_key="$3"
  local apply_ci_compiler="${4:-1}"
  local packages_output=""
  local -a resolver_args=()

  resolver_args=(
    --variant "${DEPS_VARIANT}"
    --family "${family_key}"
    --os "${os_key}"
    --pkgmgr "${pkgmgr}"
    --enable-ldap "${ENABLE_LDAP}"
    --enable-snmp "${ENABLE_SNMP}"
  )
  if [[ -n "${build_tool}" ]]; then
    resolver_args+=(--build-tool "${build_tool}")
  fi

  packages_output="$("${CI_DEPS_DIR}/packages-from-yaml.sh" "${resolver_args[@]}")"

  PKGS=()
  while IFS= read -r pkg; do
    [[ -n "${pkg}" ]] && PKGS+=("${pkg}")
  done <<< "${packages_output}"

  if [[ "${#PKGS[@]}" -eq 0 ]]; then
    echo "No packages resolved for variant=${DEPS_VARIANT} family=${family_key} os=${os_key} pkgmgr=${pkgmgr}" >&2
    exit 1
  fi

  if [[ "${apply_ci_compiler}" == "1" && "${CI_COMPILER}" == "clang" && "${pkgmgr}" != "brew" && "${pkgmgr}" != "port" ]]; then
    # macOS runners already provide clang via Command Line Tools/Xcode, and
    # neither Homebrew nor MacPorts ships a plain `clang` package (MacPorts
    # only has versioned ports such as clang-18), so never request it on macOS.
    PKGS+=(clang)
  fi
}

ci_deps_sort_unique_file() {
  local file="${1:-}"
  sort -u "${file}" -o "${file}"
}

ci_deps_sorted_file_diff() {
  local left="${1:-}"
  local right="${2:-}"
  local outfile="${3:-}"

  comm -23 "${left}" "${right}" > "${outfile}"
}

ci_deps_count_file_lines() {
  local file="${1:-}"
  awk 'END { print NR + 0 }' "${file}"
}

ci_deps_json_escape() {
  local value="${1:-}"
  local xtrace_was_on=0

  if [[ "${-}" == *x* ]]; then
    xtrace_was_on=1
    set +x
  fi

  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\n'/\\n}"
  value="${value//$'\r'/\\r}"
  value="${value//$'\t'/\\t}"

  printf '%s' "${value}"

  if [[ "${xtrace_was_on}" == "1" ]]; then
    set -x
  fi
}

ci_deps_write_json_string_field() {
  local outfile="${1:-}"
  local key="${2:-}"
  local value="${3:-}"
  local trailing="${4:-1}"

  printf '  "%s": "%s"' "$(ci_deps_json_escape "${key}")" "$(ci_deps_json_escape "${value}")" >> "${outfile}"
  if [[ "${trailing}" == "1" ]]; then
    printf ',\n' >> "${outfile}"
  else
    printf '\n' >> "${outfile}"
  fi
}

ci_deps_write_json_number_field() {
  local outfile="${1:-}"
  local key="${2:-}"
  local value="${3:-0}"
  local trailing="${4:-1}"

  printf '  "%s": %s' "$(ci_deps_json_escape "${key}")" "${value}" >> "${outfile}"
  if [[ "${trailing}" == "1" ]]; then
    printf ',\n' >> "${outfile}"
  else
    printf '\n' >> "${outfile}"
  fi
}

ci_deps_write_json_array_field() {
  local outfile="${1:-}"
  local key="${2:-}"
  local file="${3:-}"
  local trailing="${4:-1}"
  local first="1"
  local item=""

  printf '  "%s": [' "$(ci_deps_json_escape "${key}")" >> "${outfile}"
  while IFS= read -r item || [[ -n "${item}" ]]; do
    [[ -n "${item}" ]] || continue
    if [[ "${first}" == "0" ]]; then
      printf ', ' >> "${outfile}"
    fi
    printf '"%s"' "$(ci_deps_json_escape "${item}")" >> "${outfile}"
    first="0"
  done < "${file}"
  printf ']' >> "${outfile}"
  if [[ "${trailing}" == "1" ]]; then
    printf ',\n' >> "${outfile}"
  else
    printf '\n' >> "${outfile}"
  fi
}

ci_deps_extract_pkg_bases_from_pkg_info() {
  local infile="${1:-}"

  awk '
    {
      token = $1
      if (token ~ /^[[:alnum:]_.+-]+-[0-9][[:alnum:]_.+~-]*$/) {
        base = token
        sub(/-[0-9][[:alnum:]_.+~-]*$/, "", base)
        print base
      }
    }
  ' "${infile}"
}

ci_deps_capture_pkg_add_like_packages() {
  local pkg_info_bin="${1:-}"
  local outfile="${2:-}"
  local raw_file=""
  local dbdir=""
  local entry=""
  local base=""

  if [[ -z "${pkg_info_bin}" || -z "${outfile}" ]]; then
    return 2
  fi

  raw_file="$(mktemp -t ci-deps-pkg-info.XXXXXX)"
  if [[ -x "${pkg_info_bin}" ]]; then
    if "${pkg_info_bin}" -a > "${raw_file}" 2>/dev/null; then
      ci_deps_extract_pkg_bases_from_pkg_info "${raw_file}" > "${outfile}"
      if [[ -s "${outfile}" ]]; then
        ci_deps_sort_unique_file "${outfile}"
        rm -f "${raw_file}"
        return 0
      fi
    fi

    if "${pkg_info_bin}" -q -a > "${raw_file}" 2>/dev/null; then
      ci_deps_extract_pkg_bases_from_pkg_info "${raw_file}" > "${outfile}"
      if [[ -s "${outfile}" ]]; then
        ci_deps_sort_unique_file "${outfile}"
        rm -f "${raw_file}"
        return 0
      fi
    fi
  fi
  rm -f "${raw_file}"

  : > "${outfile}"
  for dbdir in /var/db/pkg /usr/pkg/pkgdb /usr/pkgdb; do
    [[ -d "${dbdir}" ]] || continue
    for entry in "${dbdir}"/*; do
      [[ -d "${entry}" ]] || continue
      base="$(basename "${entry}" | sed -E 's/-[0-9][[:alnum:]_.+~-]*$//')"
      [[ -n "${base}" ]] && printf '%s\n' "${base}" >> "${outfile}"
    done
    if [[ -s "${outfile}" ]]; then
      ci_deps_sort_unique_file "${outfile}"
      return 0
    fi
  done

  return 2
}

ci_deps_capture_installed_packages() {
  local outfile="${1:-}"

  case "${report_pkgmgr:-}" in
    apt)
      dpkg-query -W -f='${Package}\n' > "${outfile}"
      ;;
    dnf|yum|zypper)
      rpm -qa --qf '%{NAME}\n' > "${outfile}"
      ;;
    apk)
      apk info > "${outfile}"
      ;;
    pacman)
      pacman -Qq > "${outfile}"
      ;;
    brew)
      brew list --formula > "${outfile}"
      ;;
    port)
      # MacPorts: list installed port names (first column of `port installed`).
      # Piping through awk masks port's exit status when nothing is installed.
      port -q installed 2>/dev/null | awk '{print $1}' > "${outfile}"
      ;;
    pkg)
      /usr/sbin/pkg query '%n' > "${outfile}"
      ;;
    pkg_add)
      ci_deps_capture_pkg_add_like_packages /usr/sbin/pkg_info "${outfile}"
      ;;
    pkgin)
      ci_deps_capture_pkg_add_like_packages /usr/pkg/bin/pkg_info "${outfile}"
      ;;
    *)
      echo "Package inventory is not supported for package manager: ${report_pkgmgr:-<unset>}" >&2
      return 2
      ;;
  esac

  ci_deps_sort_unique_file "${outfile}"
}

ci_deps_collect_missing_packages() {
  local check_fn="${1:-}"
  local outfile="${2:-}"
  local pkg=""

  : > "${outfile}"
  for pkg in "${PKGS[@]}"; do
    if ! "${check_fn}" "${pkg}"; then
      printf '%s\n' "${pkg}" >> "${outfile}"
    fi
  done
  ci_deps_sort_unique_file "${outfile}"
}

ci_deps_write_json_report() {
  local outfile="${1:-}"
  local requested_file="${2:-}"
  local present_before_file="${3:-}"
  local missing_before_file="${4:-}"
  local direct_new_file="${5:-}"
  local missing_after_file="${6:-}"
  local all_new_file="${7:-}"
  local indirect_new_file="${8:-}"
  local target_rc="${9:-0}"
  local command_status="success"
  local family_value="${family:-bsd}"
  local report_mode_value="${DEP_MODE:-${mode}}"

  if [[ "${target_rc}" -ne 0 ]]; then
    if [[ "${mode}" == "check" ]]; then
      command_status="missing"
    else
      command_status="failed"
    fi
  fi

  mkdir -p "$(dirname "${outfile}")"
  : > "${outfile}"

  printf '{\n' >> "${outfile}"
  ci_deps_write_json_string_field "${outfile}" "mode" "${report_mode_value}"
  ci_deps_write_json_string_field "${outfile}" "installer_mode" "${mode}"
  ci_deps_write_json_string_field "${outfile}" "status" "${command_status}"
  ci_deps_write_json_number_field "${outfile}" "command_exit_code" "${target_rc}"
  ci_deps_write_json_string_field "${outfile}" "variant" "${VARIANT:-server}"
  ci_deps_write_json_string_field "${outfile}" "enable_ldap" "${ENABLE_LDAP:-ON}"
  ci_deps_write_json_string_field "${outfile}" "enable_snmp" "${ENABLE_SNMP:-ON}"
  ci_deps_write_json_string_field "${outfile}" "family" "${family_value}"
  ci_deps_write_json_string_field "${outfile}" "os" "${os_name}"
  ci_deps_write_json_string_field "${outfile}" "version" "${version}"
  ci_deps_write_json_string_field "${outfile}" "package_manager" "${report_pkgmgr}"
  ci_deps_write_json_array_field "${outfile}" "requested_packages" "${requested_file}"
  ci_deps_write_json_array_field "${outfile}" "requested_already_present" "${present_before_file}"
  ci_deps_write_json_array_field "${outfile}" "requested_missing_before" "${missing_before_file}"
  ci_deps_write_json_array_field "${outfile}" "requested_newly_installed" "${direct_new_file}"
  ci_deps_write_json_array_field "${outfile}" "requested_missing_after" "${missing_after_file}"
  ci_deps_write_json_array_field "${outfile}" "all_newly_installed" "${all_new_file}"
  ci_deps_write_json_array_field "${outfile}" "indirect_newly_installed" "${indirect_new_file}"
  printf '  "counts": {\n' >> "${outfile}"
  printf '    "requested_packages": %s,\n' "$(ci_deps_count_file_lines "${requested_file}")" >> "${outfile}"
  printf '    "requested_already_present": %s,\n' "$(ci_deps_count_file_lines "${present_before_file}")" >> "${outfile}"
  printf '    "requested_missing_before": %s,\n' "$(ci_deps_count_file_lines "${missing_before_file}")" >> "${outfile}"
  printf '    "requested_newly_installed": %s,\n' "$(ci_deps_count_file_lines "${direct_new_file}")" >> "${outfile}"
  printf '    "requested_missing_after": %s,\n' "$(ci_deps_count_file_lines "${missing_after_file}")" >> "${outfile}"
  printf '    "all_newly_installed": %s,\n' "$(ci_deps_count_file_lines "${all_new_file}")" >> "${outfile}"
  printf '    "indirect_newly_installed": %s\n' "$(ci_deps_count_file_lines "${indirect_new_file}")" >> "${outfile}"
  printf '  },\n' >> "${outfile}"
  ci_deps_write_json_string_field "${outfile}" "unneeded_packages_status" "undetermined" "0"
  printf '}\n' >> "${outfile}"
}

ci_deps_run_installer_with_report() {
  local installed_fn="${1:-}"
  local available_fn="${2:-}"
  local install_fn="${3:-}"
  local pre_install_fn="${4:-}"
  local install_banner="${5:-}"
  # Uniform install banner for every package manager when the caller passes none.
  install_banner="${install_banner:-=== Install (${report_pkgmgr:-packages}) ===}"
  local requested_file=""
  local present_before_file=""
  local missing_before_file=""
  local direct_new_file=""
  local missing_after_file=""
  local all_new_file=""
  local indirect_new_file=""
  local installed_before_file=""
  local installed_after_file=""
  local file=""
  local target_rc=0
  local -a install_specs=()
  local -a check_specs=()
  local -a tmp_report_files=()

  for file in \
    requested_file present_before_file missing_before_file direct_new_file \
    missing_after_file all_new_file indirect_new_file installed_before_file \
    installed_after_file; do
    local created_file=""
    created_file="$(mktemp -t ci-deps-report.XXXXXX)"
    tmp_report_files+=("${created_file}")
    printf -v "${file}" '%s' "${created_file}"
  done

  # "|| target_rc=$?", not "if ! cmd; then target_rc=$?": after "!" the
  # status is the negation's, 0, and the failure would be reported as success.
  ci_deps_capture_installed_packages "${installed_before_file}" || target_rc=$?
  if [[ "${target_rc}" -ne 0 ]]; then
    ci_deps_write_json_report \
      "${report_json_path}" \
      "${requested_file}" \
      "${present_before_file}" \
      "${missing_before_file}" \
      "${direct_new_file}" \
      "${missing_after_file}" \
      "${all_new_file}" \
      "${indirect_new_file}" \
      "${target_rc}"
    rm -f -- "${tmp_report_files[@]}"
    return "${target_rc}"
  fi

  install_specs=("${PKGS[@]}")
  ci_deps_resolve_package_alternatives "${installed_fn}" "${available_fn}"
  check_specs=("${PKGS[@]}")
  printf '%s\n' "${check_specs[@]}" > "${requested_file}"
  ci_deps_sort_unique_file "${requested_file}"
  ci_deps_collect_missing_packages "${installed_fn}" "${missing_before_file}"
  ci_deps_sorted_file_diff "${requested_file}" "${missing_before_file}" "${present_before_file}"

  case "${mode}" in
    print)
      printf '%s\n' "${check_specs[@]}"
      ;;
    check)
      if [[ -s "${missing_before_file}" ]]; then
        target_rc=1
        if [[ "${print_list}" == "1" ]]; then
          cat "${missing_before_file}"
        fi
      fi
      ;;
    install)
      if [[ "${print_list}" == "1" ]]; then
        printf '%s\n' "${check_specs[@]}"
      fi
      if [[ -n "${pre_install_fn}" ]]; then
        "${pre_install_fn}"
      fi
      if [[ -n "${install_banner}" ]]; then
        echo "${install_banner}"
      fi
      PKGS=("${install_specs[@]}")
      ci_deps_install_packages_with_alternatives \
          "${installed_fn}" "${available_fn}" "${install_fn}" || target_rc=$?
      ;;
    *)
      echo "Unsupported mode: ${mode}" >&2
      target_rc=2
      ;;
  esac

  if [[ "${mode}" == "install" ]]; then
    ci_deps_capture_installed_packages "${installed_after_file}" || true
    PKGS=("${check_specs[@]}")
    ci_deps_collect_missing_packages "${installed_fn}" "${missing_after_file}"
  else
    cp -f "${installed_before_file}" "${installed_after_file}"
    cp -f "${missing_before_file}" "${missing_after_file}"
  fi

  ci_deps_sorted_file_diff "${missing_before_file}" "${missing_after_file}" "${direct_new_file}"
  ci_deps_sorted_file_diff "${installed_after_file}" "${installed_before_file}" "${all_new_file}"
  ci_deps_sorted_file_diff "${all_new_file}" "${direct_new_file}" "${indirect_new_file}"

  ci_deps_write_json_report \
    "${report_json_path}" \
    "${requested_file}" \
    "${present_before_file}" \
    "${missing_before_file}" \
    "${direct_new_file}" \
    "${missing_after_file}" \
    "${all_new_file}" \
    "${indirect_new_file}" \
    "${target_rc}"

  rm -f -- "${tmp_report_files[@]}"
  return "${target_rc}"
}

ci_deps_run_installer_modes() {
  local installed_fn="${1:-}"
  local available_fn="${2:-}"
  local install_fn="${3:-}"
  local pre_install_fn="${4:-}"
  local install_banner="${5:-}"
  # Uniform install banner for every package manager when the caller passes none.
  install_banner="${install_banner:-=== Install (${report_pkgmgr:-packages}) ===}"
  local -a pkg_specs=()

  if [[ -z "${installed_fn}" ]]; then
    echo "Missing package check callback function" >&2
    exit 2
  fi
  if [[ -z "${install_fn}" ]]; then
    echo "Missing package install callback function" >&2
    exit 2
  fi

  if [[ -n "${report_json_path:-}" ]]; then
    ci_deps_run_installer_with_report \
      "${installed_fn}" "${available_fn}" "${install_fn}" "${pre_install_fn}" "${install_banner}"
    return $?
  fi

  if [[ "${mode}" == "install" && -n "${pre_install_fn}" ]]; then
    "${pre_install_fn}"
  fi

  pkg_specs=("${PKGS[@]}")
  ci_deps_resolve_package_alternatives "${installed_fn}" "${available_fn}"

  ci_deps_mode_print_or_exit
  ci_deps_mode_check_or_exit "${installed_fn}"
  ci_deps_mode_install_print

  if [[ "${mode}" == "install" ]]; then
    if [[ -n "${install_banner}" ]]; then
      echo "${install_banner}"
    fi
    PKGS=("${pkg_specs[@]}")
    ci_deps_install_packages_with_alternatives \
      "${installed_fn}" "${available_fn}" "${install_fn}"
  fi
}

ci_deps_trim() {
  local val="${1:-}"
  val="${val#"${val%%[![:space:]]*}"}"
  val="${val%"${val##*[![:space:]]}"}"
  printf '%s' "${val}"
}

ci_deps_parse_alternative_candidates() {
  local spec="${1:-}"
  local cand=""
  local -a raw=()

  IFS='|' read -r -a raw <<< "${spec}"
  for cand in "${raw[@]}"; do
    cand="$(ci_deps_trim "${cand}")"
    [[ -n "${cand}" ]] && printf '%s\n' "${cand}"
  done
}

# Resolve alternative expressions (e.g. "ssl|openssl") to a single package
# for list/check flows. This does not perform retries and is intentionally
# deterministic for print/check output.
ci_deps_resolve_package_alternatives() {
  local installed_fn="${1:-}"
  local available_fn="${2:-}"
  local spec=""
  local cand=""
  local first=""
  local chosen=""
  local -a resolved=()
  local -a candidates=()

  if [[ -z "${installed_fn}" ]]; then
    echo "Missing installed-check callback for alternative package resolution" >&2
    exit 2
  fi

  for spec in "${PKGS[@]}"; do
    if [[ "${spec}" != *"|"* ]]; then
      resolved+=("${spec}")
      continue
    fi

    candidates=()
    while IFS= read -r cand; do
      candidates+=("${cand}")
    done < <(ci_deps_parse_alternative_candidates "${spec}")

    first=""
    chosen=""

    for cand in "${candidates[@]}"; do
      if [[ -z "${first}" ]]; then
        first="${cand}"
      fi
      if "${installed_fn}" "${cand}"; then
        chosen="${cand}"
        break
      fi
    done

    if [[ -z "${chosen}" && -n "${available_fn}" ]]; then
      for cand in "${candidates[@]}"; do
        if "${available_fn}" "${cand}"; then
          chosen="${cand}"
          break
        fi
      done
    fi

    if [[ -z "${chosen}" ]]; then
      chosen="${first}"
    fi
    if [[ -z "${chosen}" ]]; then
      echo "Invalid alternative package expression: '${spec}'" >&2
      exit 2
    fi

    if [[ "${chosen}" != "${spec}" ]]; then
      echo "Resolved package alternative '${spec}' -> '${chosen}'" >&2
    fi
    resolved+=("${chosen}")
  done

  PKGS=("${resolved[@]}")
}

# Install packages with real fallback retries for alternative expressions.
# For "pkg1|pkg2", installation attempts pkg1 first, then pkg2, while
# honoring installed/available callbacks when provided.
ci_deps_install_packages_with_alternatives() {
  local installed_fn="${1:-}"
  local available_fn="${2:-}"
  local install_fn="${3:-}"
  local spec=""
  local pkg=""
  local success=0
  local -a candidates=()

  if [[ -z "${installed_fn}" ]]; then
    echo "Missing installed-check callback for alternative package install" >&2
    exit 2
  fi
  if [[ -z "${install_fn}" ]]; then
    echo "Missing install callback for alternative package install" >&2
    exit 2
  fi

  for spec in "${PKGS[@]}"; do
    if [[ "${spec}" != *"|"* ]]; then
      pkg="$(ci_deps_trim "${spec}")"
      [[ -z "${pkg}" ]] && continue
      if "${installed_fn}" "${pkg}"; then
        continue
      fi
      if "${install_fn}" "${pkg}"; then
        continue
      fi
      echo "Failed to install package '${pkg}'" >&2
      return 1
    fi

    candidates=()
    while IFS= read -r pkg; do
      candidates+=("${pkg}")
    done < <(ci_deps_parse_alternative_candidates "${spec}")

    success=0

    for pkg in "${candidates[@]}"; do
      if "${installed_fn}" "${pkg}"; then
        success=1
        break
      fi

      if [[ -n "${available_fn}" ]] && ! "${available_fn}" "${pkg}"; then
        echo "Alternative '${pkg}' is not available, trying next for '${spec}'"
        continue
      fi

      echo "Trying package alternative '${pkg}' for '${spec}'"
      if "${install_fn}" "${pkg}"; then
        success=1
        break
      fi

      echo "Install failed for alternative '${pkg}', trying next for '${spec}'"
    done

    if [[ "${success}" != "1" ]]; then
      echo "Failed to install any package alternative for '${spec}'" >&2
      return 1
    fi
  done
}

ci_deps_mode_print_or_exit() {
  if [[ "${mode}" == "print" ]]; then
    printf '%s\n' "${PKGS[@]}"
    exit 0
  fi
}

ci_deps_mode_check_or_exit() {
  local check_fn="${1:-}"
  local missing=0
  local missing_pkgs=()
  local pkg=""

  if [[ "${mode}" != "check" ]]; then
    return 0
  fi

  if [[ -z "${check_fn}" ]]; then
    echo "Missing package check callback function" >&2
    exit 2
  fi

  for pkg in "${PKGS[@]}"; do
    if ! "${check_fn}" "${pkg}"; then
      missing=1
      missing_pkgs+=("${pkg}")
    fi
  done

  if [[ "${print_list}" == "1" && "${missing}" == "1" ]]; then
    printf '%s\n' "${missing_pkgs[@]}"
  fi
  exit "${missing}"
}

ci_deps_mode_install_print() {
  if [[ "${mode}" == "install" && "${print_list}" == "1" ]]; then
    printf '%s\n' "${PKGS[@]}"
  fi
}

ci_deps_as_root() {
  if command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    "$@"
  fi
}

ci_deps_retry_command() {
  local retry_attempts="${CI_DEPS_RETRY_ATTEMPTS:-3}"
  local retry_sleep_secs="${CI_DEPS_RETRY_SLEEP_SECS:-5}"
  local retry_attempt=1
  local retry_rc=0

  if [[ "${retry_attempts}" -lt 1 ]]; then
    retry_attempts=1
  fi

  while true; do
    if "$@"; then
      return 0
    else
      retry_rc=$?
    fi
    if [[ "${retry_attempt}" -ge "${retry_attempts}" ]]; then
      return "${retry_rc}"
    fi
    echo "Command failed with exit ${retry_rc}; retrying (${retry_attempt}/${retry_attempts}) in ${retry_sleep_secs}s" >&2
    sleep "${retry_sleep_secs}"
    retry_attempt=$((retry_attempt + 1))
  done
}

ci_deps_apt_get_once() {
  local acquire_retries="${CI_DEPS_APT_ACQUIRE_RETRIES:-5}"

  ci_deps_retry_command \
    ci_deps_as_root env DEBIAN_FRONTEND=noninteractive TZ=Etc/UTC \
    apt-get -o "Acquire::Retries=${acquire_retries}" "$@"
}

# Freexian's Extended LTS carries Debian releases after Debian's own security
# support: on 2026-10-03 bullseye-security still served its index, but the
# files it listed were gone from every Debian mirror (404), and Freexian held
# the same versions byte for byte. The keyring hash is the one Freexian
# publishes at https://www.freexian.com/lts/extended/docs/how-to-use-extended-lts/
CI_DEPS_ELTS_URL="http://deb.freexian.com/extended-lts"
CI_DEPS_ELTS_KEYRING="freexian-archive-keyring_2022.06.08_all.deb"
CI_DEPS_ELTS_KEYRING_SHA256="a8160d1aa1a40aa9988bf0b389b650550c7460ec3b4ec1d847778fe44b9c4dbc"

# Switch a Debian system's security source to Freexian ELTS, when Freexian
# carries this release. Tried for every Debian release alike: where Freexian
# has nothing for it, this says so and returns non-zero, and the install's
# own failure stands. Plain HTTP on purpose -- ca-certificates may be the very
# package that failed -- which is safe because the keyring is checked against
# the published hash and apt checks the repository's signatures.
ci_deps_apt_debian_fallback() {
  local codename="" id="" helper=/usr/lib/apt/apt-helper tmp f

  [[ "${CI_DEPS_ELTS_FALLBACK_DONE:-0}" == 1 ]] && return 1
  CI_DEPS_ELTS_FALLBACK_DONE=1
  [[ -r /etc/os-release ]] || return 1
  id="$(. /etc/os-release && printf '%s' "${ID:-}")"
  codename="$(. /etc/os-release && printf '%s' "${VERSION_CODENAME:-}")"
  [[ "${id}" == debian && -n "${codename}" && -x "${helper}" ]] || return 1

  tmp="$(mktemp -d)"
  if ! "${helper}" download-file "${CI_DEPS_ELTS_URL}/dists/${codename}/Release" "${tmp}/Release" >/dev/null 2>&1; then
    echo "apt fallback: Freexian ELTS carries no ${codename}; the failure above stands" >&2
    rm -rf "${tmp}"
    return 1
  fi
  echo "apt fallback: installing from Debian failed; switching ${codename}-security to Freexian ELTS" >&2
  if ! "${helper}" download-file "${CI_DEPS_ELTS_URL}/pool/main/f/freexian-archive-keyring/${CI_DEPS_ELTS_KEYRING}" \
      "${tmp}/${CI_DEPS_ELTS_KEYRING}" "SHA256:${CI_DEPS_ELTS_KEYRING_SHA256}" >/dev/null 2>&1; then
    echo "apt fallback: could not fetch the Freexian keyring, or its SHA256 did not match" >&2
    rm -rf "${tmp}"
    return 1
  fi
  ci_deps_as_root dpkg -i "${tmp}/${CI_DEPS_ELTS_KEYRING}" >/dev/null
  rm -rf "${tmp}"

  # Drop Debian's security source rather than add Freexian beside it: the two
  # list the same versions, and apt could keep picking the broken one.
  if [[ -f /etc/apt/sources.list ]]; then
    ci_deps_as_root sed -i "/[[:space:]]${codename}-security[[:space:]]/d" /etc/apt/sources.list
  fi
  for f in /etc/apt/sources.list.d/*.sources; do
    [[ -f "${f}" ]] || continue
    ci_deps_as_root awk -v s="${codename}-security" '
      BEGIN { RS = ""; ORS = "\n\n" }
      { if ($0 ~ ("(^|[[:space:]])" s "([[:space:]]|$)")) print $0 "\nEnabled: no"; else print }
    ' "${f}" | ci_deps_as_root tee "${f}.new" >/dev/null && ci_deps_as_root mv "${f}.new" "${f}"
  done
  echo "deb ${CI_DEPS_ELTS_URL} ${codename} main contrib non-free" |
    ci_deps_as_root tee /etc/apt/sources.list.d/freexian-elts.list >/dev/null
}

ci_deps_apt_get() {
  local rc=0

  ci_deps_apt_get_once "$@" && return 0
  rc=$?
  case "${1:-}" in
    install|upgrade|dist-upgrade|full-upgrade) ;;
    *) return "${rc}" ;;
  esac
  ci_deps_apt_debian_fallback || return "${rc}"
  ci_deps_apt_get_once update || return $?
  if ! ci_deps_apt_get_once "$@"; then
    echo "apt fallback: the install failed from Freexian ELTS too" >&2
    return 1
  fi
}

ci_deps_parse_os_release() {
  local os_release="/etc/os-release"
  local key=""
  local value=""

  CI_DEPS_OS_ID=""
  CI_DEPS_OS_VERSION_ID=""

  [[ -r "${os_release}" ]] || return 1

  while IFS='=' read -r key value; do
    case "${key}" in
      ID)
        value="${value%\"}"
        value="${value#\"}"
        CI_DEPS_OS_ID="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')"
        ;;
      VERSION_ID)
        value="${value%\"}"
        value="${value#\"}"
        CI_DEPS_OS_VERSION_ID="${value}"
        ;;
    esac
  done < "${os_release}"

  return 0
}

ci_deps_find_rocky_gpgkey() {
  local rocky_major="${1:-}"
  local rocky_gpgkey=""
  local first_match=""

  rocky_gpgkey="/etc/pki/rpm-gpg/RPM-GPG-KEY-Rocky-${rocky_major}"
  if [[ ! -r "${rocky_gpgkey}" ]]; then
    rocky_gpgkey="/etc/pki/rpm-gpg/RPM-GPG-KEY-rockyofficial"
  fi
  if [[ ! -r "${rocky_gpgkey}" ]]; then
    first_match="$(
      find /etc/pki/rpm-gpg -maxdepth 1 -type f -name 'RPM-GPG-KEY-Rocky-*' 2>/dev/null \
        | head -n 1 || true
    )"
    rocky_gpgkey="${first_match}"
  fi
  if [[ -z "${rocky_gpgkey}" || ! -r "${rocky_gpgkey}" ]]; then
    return 1
  fi

  printf '%s\n' "${rocky_gpgkey}"
}

ci_deps_install_rocky_fallback_repo() {
  local rocky_major="${1:-}"
  local rocky_gpgkey="${2:-}"
  local repo_dest="${3:-/etc/yum.repos.d/ci-rocky-fallback.repo}"
  local repo_file=""

  if [[ -z "${rocky_major}" || -z "${rocky_gpgkey}" ]]; then
    echo "Missing Rocky repo parameters (major/gpgkey)" >&2
    return 1
  fi

  repo_file="$(mktemp)"
  {
    printf '%s\n' '[ci-rocky-baseos]'
    printf '%s\n' 'name=CI Rocky BaseOS fallback mirrors'
    printf '%s\n' "baseurl=https://mirror.rackspace.com/rocky/${rocky_major}/BaseOS/\$basearch/os/"
    printf '%s\n' "        https://mirror.math.princeton.edu/pub/rocky/${rocky_major}/BaseOS/\$basearch/os/"
    printf '%s\n' "        https://mirrors.sonic.net/rocky/${rocky_major}/BaseOS/\$basearch/os/"
    printf '%s\n' "        https://ftp.iij.ad.jp/pub/linux/rocky/${rocky_major}/BaseOS/\$basearch/os/"
    printf '%s\n' 'enabled=1'
    printf '%s\n' 'gpgcheck=1'
    printf '%s\n' "gpgkey=file://${rocky_gpgkey}"
    printf '%s\n' 'skip_if_unavailable=1'
    printf '\n'

    printf '%s\n' '[ci-rocky-appstream]'
    printf '%s\n' 'name=CI Rocky AppStream fallback mirrors'
    printf '%s\n' "baseurl=https://mirror.rackspace.com/rocky/${rocky_major}/AppStream/\$basearch/os/"
    printf '%s\n' "        https://mirror.math.princeton.edu/pub/rocky/${rocky_major}/AppStream/\$basearch/os/"
    printf '%s\n' "        https://mirrors.sonic.net/rocky/${rocky_major}/AppStream/\$basearch/os/"
    printf '%s\n' "        https://ftp.iij.ad.jp/pub/linux/rocky/${rocky_major}/AppStream/\$basearch/os/"
    printf '%s\n' 'enabled=1'
    printf '%s\n' 'gpgcheck=1'
    printf '%s\n' "gpgkey=file://${rocky_gpgkey}"
    printf '%s\n' 'skip_if_unavailable=1'
    printf '\n'

    printf '%s\n' '[ci-rocky-extras]'
    printf '%s\n' 'name=CI Rocky Extras fallback mirrors'
    printf '%s\n' "baseurl=https://mirror.rackspace.com/rocky/${rocky_major}/extras/\$basearch/os/"
    printf '%s\n' "        https://mirror.math.princeton.edu/pub/rocky/${rocky_major}/extras/\$basearch/os/"
    printf '%s\n' "        https://mirrors.sonic.net/rocky/${rocky_major}/extras/\$basearch/os/"
    printf '%s\n' "        https://ftp.iij.ad.jp/pub/linux/rocky/${rocky_major}/extras/\$basearch/os/"
    printf '%s\n' 'enabled=1'
    printf '%s\n' 'gpgcheck=1'
    printf '%s\n' "gpgkey=file://${rocky_gpgkey}"
    printf '%s\n' 'skip_if_unavailable=1'
  } > "${repo_file}"

  ci_deps_as_root install -m 0644 "${repo_file}" "${repo_dest}"
  rm -f "${repo_file}"
}

ci_deps_configure_rocky_fallback_repos() {
  local os_hint="${1:-}"
  local version_hint="${2:-}"
  local repo_dest="${3:-/etc/yum.repos.d/ci-rocky-fallback.repo}"
  local os_id="${os_hint}"
  local rocky_major="${version_hint}"
  local rocky_gpgkey=""

  os_id="$(printf '%s' "${os_id}" | tr '[:upper:]' '[:lower:]')"
  if [[ -z "${os_id}" ]]; then
    ci_deps_parse_os_release || true
    os_id="${CI_DEPS_OS_ID:-}"
  fi
  case "${os_id}" in
    rocky|rockylinux)
      ;;
    *)
      return 1
      ;;
  esac

  if [[ -z "${rocky_major}" || "${rocky_major}" == "latest" ]]; then
    if [[ -z "${CI_DEPS_OS_VERSION_ID:-}" ]]; then
      ci_deps_parse_os_release || true
    fi
    rocky_major="${CI_DEPS_OS_VERSION_ID%%.*}"
  fi
  [[ -n "${rocky_major}" ]] || rocky_major="8"

  rocky_gpgkey="$(ci_deps_find_rocky_gpgkey "${rocky_major}")" || {
    echo "Unable to locate Rocky Linux RPM GPG key in /etc/pki/rpm-gpg" >&2
    return 1
  }

  ci_deps_install_rocky_fallback_repo "${rocky_major}" "${rocky_gpgkey}" "${repo_dest}"
}

ci_deps_detect_rpm_basearch() {
  local basearch="${1:-}"

  if [[ -z "${basearch}" ]]; then
    if [[ -n "${ARCHITECTURE:-}" ]]; then
      basearch="${ARCHITECTURE}"
    fi

    if [[ -z "${basearch}" && -n "${ARTIFACT_ARCH:-}" ]]; then
      basearch="${ARTIFACT_ARCH}"
    fi

    if [[ -z "${basearch}" ]] && command -v rpm >/dev/null 2>&1; then
      basearch="$(rpm --eval '%{_host_cpu}' 2>/dev/null || true)"
      if [[ "${basearch}" == "%{_host_cpu}" ]]; then
        basearch=""
      fi
    fi

    if [[ -z "${basearch}" ]] && command -v uname >/dev/null 2>&1; then
      basearch="$(uname -m 2>/dev/null || true)"
    fi
  fi

  case "${basearch}" in
    amd64|x86-64)
      basearch="x86_64"
      ;;
    arm64)
      basearch="aarch64"
      ;;
    powerpc64le)
      basearch="ppc64le"
      ;;
    arm32v7|arm/v7|armv7|armv7l|armv7hl)
      basearch="armhfp"
      ;;
  esac

  if [[ -n "${basearch}" ]]; then
    printf '%s\n' "${basearch}"
    return 0
  fi

  return 1
}

ci_deps_centos7_vault_root() {
  local basearch="${1:-}"

  basearch="$(ci_deps_detect_rpm_basearch "${basearch}" || true)"

  case "${basearch}" in
    aarch64|armhfp|ppc64le)
      printf '%s\n' "https://vault.centos.org/altarch/7.9.2009"
      ;;
    *)
      printf '%s\n' "https://vault.centos.org/7.9.2009"
      ;;
  esac
}

ci_deps_install_centos7_vault_repo() {
  local repo_dest="${1:-/etc/yum.repos.d/centos7-vault.repo}"
  local repo_basearch="${2:-}"
  local repo_file=""
  local vault_root=""

  vault_root="$(ci_deps_centos7_vault_root "${repo_basearch}")"

  repo_file="$(mktemp)"
  cat > "${repo_file}" <<'EOF'
[centos7-vault-base]
name=CentOS 7 Vault Base
baseurl=__CI_DEPS_CENTOS7_VAULT_ROOT__/os/$basearch/
enabled=1
gpgcheck=0

[centos7-vault-updates]
name=CentOS 7 Vault Updates
baseurl=__CI_DEPS_CENTOS7_VAULT_ROOT__/updates/$basearch/
enabled=1
gpgcheck=0

[centos7-vault-extras]
name=CentOS 7 Vault Extras
baseurl=__CI_DEPS_CENTOS7_VAULT_ROOT__/extras/$basearch/
enabled=1
gpgcheck=0
EOF

  sed -i "s|__CI_DEPS_CENTOS7_VAULT_ROOT__|${vault_root}|g" "${repo_file}"

  ci_deps_as_root install -m 0644 "${repo_file}" "${repo_dest}"
  rm -f "${repo_file}"
}

ci_deps_install_epel7_altarch_repo() {
  local repo_dest="${1:-/etc/yum.repos.d/epel7-altarch.repo}"
  local repo_file=""

  repo_file="$(mktemp)"
  cat > "${repo_file}" <<'EOF'
[ci-epel7-altarch]
name=EPEL 7 AltArch armhfp rebuild
baseurl=https://vault.centos.org/altarch/7/epel/$basearch/
enabled=1
gpgcheck=0
skip_if_unavailable=1
EOF

  ci_deps_as_root install -m 0644 "${repo_file}" "${repo_dest}"
  rm -f "${repo_file}"
}

ci_deps_install_epel7_archive_repo() {
  local repo_dest="${1:-/etc/yum.repos.d/epel7-archive.repo}"
  local repo_file=""

  repo_file="$(mktemp)"
  cat > "${repo_file}" <<'EOF'
[ci-epel7-archive]
name=EPEL 7 Archive
baseurl=https://archives.fedoraproject.org/pub/archive/epel/7/$basearch/
enabled=1
gpgcheck=0
EOF

  ci_deps_as_root install -m 0644 "${repo_file}" "${repo_dest}"
  rm -f "${repo_file}"
}

ci_deps_centos7_has_epel_archive() {
  local basearch="${1:-}"

  basearch="$(ci_deps_detect_rpm_basearch "${basearch}" || true)"

  case "${basearch}" in
    x86_64|aarch64|ppc64le|armhfp)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}
