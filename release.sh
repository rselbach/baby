#!/usr/bin/env bash
# Builds a release Baby.app with build.sh, packages it into a signed DMG,
# notarizes the DMG once (which covers Baby.app and its helper), staples both,
# and packages build/Baby-<version>-macos-arm64.zip for the in-app updater.
# The ZIP is unpacked and checked the way the updater checks it.
#
# Needs uv (unless DMGBUILD is set), VERSION, and BUILD. Notarization
# authenticates with APPLE_ID, APPLE_TEAM_ID, and APPLE_APP_PASSWORD when all
# are set, else with the notarytool keychain profile NOTARY_PROFILE
# (default "baby-notary").
#
# Usage: VERSION=1.2.0 BUILD=42 ./release.sh [--skip-notarize] [--run-tests]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT
readonly APP="${ROOT}/build/Baby.app"
STAGING=""
TEST_PID=""

die() {
  echo "error: $*" >&2
  exit 1
}

# keeps the failing status: macOS's bash 3.2 otherwise exits with the trap's
# last status, so a failed build would report success
cleanup() {
  local status=$?
  if [[ -n "${TEST_PID}" ]]; then
    kill "${TEST_PID}" 2>/dev/null || true
    wait "${TEST_PID}" 2>/dev/null || true
  fi
  if [[ -n "${STAGING}" ]]; then
    rm -rf "${STAGING}"
  fi
  exit "${status}"
}

uses_apple_id() {
  [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" \
    && -n "${APPLE_APP_PASSWORD:-}" ]]
}

# submits the signed DMG once; Apple notarizes both the DMG and nested Baby.app
notarize_submit() {
  local submission="$1"
  local result="${STAGING}/notary.json"
  local auth=(--keychain-profile "${NOTARY_PROFILE:-baby-notary}")
  if uses_apple_id; then
    auth=(--apple-id "${APPLE_ID}" --team-id "${APPLE_TEAM_ID}"
      --password "${APPLE_APP_PASSWORD}")
  fi
  if ! xcrun notarytool submit "${submission}" "${auth[@]}" --wait \
    --timeout "${NOTARY_TIMEOUT:-30m}" --output-format json >"${result}"; then
    echo "notarytool submit failed" >&2
  fi
  local status=""
  status="$(plutil -extract status raw -o - "${result}")" || true
  if [[ "${status}" != "Accepted" ]]; then
    local id=""
    id="$(plutil -extract id raw -o - "${result}")" || true
    if [[ -z "${id}" ]]; then
      cat "${result}" >&2
      echo "error: notarization did not complete" >&2
      return 1
    fi
    echo "notarization ${status} (submission ${id}); log:" >&2
    xcrun notarytool log "${id}" "${auth[@]}" >&2 || true
    return 1
  fi
}

staple_and_validate() {
  local target="$1"
  xcrun stapler staple "${target}"
  xcrun stapler validate "${target}"
}

prepare_dmgbuild() {
  local out="$1"
  if [[ -n "${DMGBUILD:-}" ]]; then
    printf '%s\n' "${DMGBUILD}" >"${out}"
    return
  fi
  local venv="${STAGING}/dmgbuild-venv"
  uv venv --quiet "${venv}"
  uv pip install --quiet --python "${venv}" --require-hashes --no-deps \
    -r "${ROOT}/Resources/DMG/requirements.txt"
  printf '%s\n' "${venv}/bin/dmgbuild" >"${out}"
}

prepare_dmg_background() {
  local out="$1"
  local artwork="${ROOT}/Resources/DMG/background.png"
  sips -z 512 768 "${artwork}" --out "${STAGING}/background.png" >/dev/null &
  local p1=$!
  sips -s dpiWidth 144 -s dpiHeight 144 "${artwork}" \
    --out "${STAGING}/background@2x.png" >/dev/null &
  local p2=$!
  local rc=0
  wait "${p1}" || rc=$?
  wait "${p2}" || rc=$?
  if (( rc != 0 )); then
    return "${rc}"
  fi
  tiffutil -cathidpicheck "${STAGING}/background.png" \
    "${STAGING}/background@2x.png" -out "${out}"
}

build_dmg() {
  local dmg="$1"
  local notarized="$2"
  local identity="$3"
  local builder="$4"
  local background="$5"
  rm -f "${dmg}"
  "${builder}" \
    -s "${ROOT}/Resources/DMG/settings.py" -D "app=${APP}" \
    -D "background=${background}" Baby "${dmg}"
  if [[ "${notarized}" == "true" ]]; then
    codesign --sign "${identity}" --timestamp "${dmg}"
    codesign --verify --strict "${dmg}"
  fi
}

app_authority() {
  # drain upstream output so pipefail does not fail with SIGPIPE
  codesign --display --verbose=2 "${APP}" 2>&1 \
    | sed -n 's/^Authority=//p' \
    | awk 'NR == 1'
}

# extracts the SHA-1 fingerprint of Baby.app's leaf signing certificate so DMG
# signing uses the exact certificate even when two share a Common Name
app_leaf_sha1() {
  local certs="${STAGING}/certs"
  mkdir -p "${certs}"
  (cd "${certs}" && codesign --display --extract-certificates "${APP}" 2>/dev/null)
  shasum -a 1 "${certs}/codesign0" | awk '{print toupper($1)}'
}

# unpacks the ZIP the way the updater does and checks what it checks
verify_zip() {
  local zip="$1"
  local notarized="$2"
  local tool="$3"
  local unpacked="${STAGING}/unpacked"
  local check=(verify-app "${unpacked}/Baby.app" --version "${VERSION}"
    --build "${BUILD}")
  mkdir -p "${unpacked}"
  ditto -x -k "${zip}" "${unpacked}"
  if [[ "${notarized}" == "true" ]]; then
    "${tool}" "${check[@]}"
    xcrun stapler validate "${unpacked}/Baby.app"
    spctl --assess --type execute --verbose=2 "${unpacked}/Baby.app"
  else
    "${tool}" "${check[@]}" --ad-hoc
  fi
}

package_and_verify_zip() {
  local zip="$1"
  local notarized="$2"
  local tool="$3"
  rm -f "${zip}"
  ditto -c -k --sequesterRsrc --keepParent "${APP}" "${zip}"
  verify_zip "${zip}" "${notarized}" "${tool}"
}

run_swift_tests() {
  local build_system="${SWIFT_BUILD_SYSTEM:-native}"
  swift test --build-system "${build_system}" --package-path "${ROOT}"
}

ensure_update_tool() {
  local tool="${ROOT}/build/baby-update-tool"
  if [[ -x "${tool}" ]]; then
    return 0
  fi
  local build_system="${SWIFT_BUILD_SYSTEM:-native}"
  local build_args=(
    build -c release --build-system "${build_system}"
    --package-path "${ROOT}" --product baby-update-tool
  )
  swift "${build_args[@]}"
  local bin_dir
  bin_dir="$(swift "${build_args[@]}" --show-bin-path)"
  cp "${bin_dir}/baby-update-tool" "${tool}"
}

main() {
  local notarized="true"
  local run_tests="false"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --skip-notarize) notarized="false" ;;
      --run-tests) run_tests="true" ;;
      *) die "usage: VERSION=X.Y.Z BUILD=N $0 [--skip-notarize] [--run-tests]" ;;
    esac
    shift
  done
  if [[ -z "${VERSION:-}" || -z "${BUILD:-}" ]]; then
    die "set VERSION and BUILD"
  fi
  local partial="${APPLE_ID:-}${APPLE_TEAM_ID:-}${APPLE_APP_PASSWORD:-}"
  if [[ -n "${partial}" ]] && ! uses_apple_id; then
    die "set all of APPLE_ID, APPLE_TEAM_ID, and APPLE_APP_PASSWORD"
  fi
  case "${SWIFT_BUILD_SYSTEM:-native}" in
    native | swiftbuild) ;;
    *) die "unsupported SWIFT_BUILD_SYSTEM: ${SWIFT_BUILD_SYSTEM}" ;;
  esac

  STAGING="$(mktemp -d)"
  trap cleanup EXIT

  VERSION="${VERSION}" BUILD="${BUILD}" "${ROOT}/build.sh" &
  local build_pid=$!
  prepare_dmg_background "${STAGING}/background.tiff" &
  local bg_pid=$!
  prepare_dmgbuild "${STAGING}/dmgbuild.path" &
  local builder_pid=$!

  local prep_rc=0
  wait "${bg_pid}" || prep_rc=$?
  wait "${builder_pid}" || prep_rc=$?
  if (( prep_rc != 0 )); then
    kill "${build_pid}" 2>/dev/null || true
    wait "${build_pid}" 2>/dev/null || true
    exit "${prep_rc}"
  fi
  wait "${build_pid}"

  local builder
  builder="$(cat "${STAGING}/dmgbuild.path")"

  local authority
  authority="$(app_authority)"
  local dmg_identity=""
  if [[ "${notarized}" == "true" ]]; then
    if [[ "${authority}" != "Developer ID Application:"* ]]; then
      die "Baby.app is not signed with a Developer ID Application identity"
    fi
    dmg_identity="$(app_leaf_sha1)"
  fi

  local dmg="${ROOT}/build/Baby-${VERSION}-macos-arm64.dmg"
  build_dmg "${dmg}" "${notarized}" "${dmg_identity}" "${builder}" "${STAGING}/background.tiff"

  local test_log="${STAGING}/test.log"
  if [[ "${notarized}" == "true" ]]; then
    if [[ "${run_tests}" == "true" ]]; then
      run_swift_tests >"${test_log}" 2>&1 &
      TEST_PID=$!
    fi
    if ! notarize_submit "${dmg}"; then
      exit 1
    fi
    staple_and_validate "${dmg}" &
    local dmg_staple_pid=$!
    staple_and_validate "${APP}" &
    local app_staple_pid=$!
    local staple_rc=0
    wait "${dmg_staple_pid}" || staple_rc=$?
    wait "${app_staple_pid}" || staple_rc=$?
    if (( staple_rc != 0 )); then
      exit "${staple_rc}"
    fi
  elif [[ "${run_tests}" == "true" ]]; then
    run_swift_tests
  fi

  # wait for background tests before any fallback swift build to avoid .build lock contention
  local test_rc=0
  local tests_waited="false"
  local tool="${ROOT}/build/baby-update-tool"
  if [[ ! -x "${tool}" ]]; then
    if [[ -n "${TEST_PID}" ]]; then
      wait "${TEST_PID}" || test_rc=$?
      TEST_PID=""
      tests_waited="true"
      if [[ -f "${test_log}" ]]; then
        cat "${test_log}"
      fi
      if (( test_rc != 0 )); then
        exit "${test_rc}"
      fi
    fi
    ensure_update_tool
  fi

  local zip="${ROOT}/build/Baby-${VERSION}-macos-arm64.zip"
  hdiutil verify "${dmg}" &
  local verify_dmg_pid=$!
  package_and_verify_zip "${zip}" "${notarized}" "${tool}" &
  local zip_pid=$!

  local verify_rc=0
  wait "${verify_dmg_pid}" || verify_rc=$?
  wait "${zip_pid}" || verify_rc=$?

  if [[ -n "${TEST_PID}" ]]; then
    wait "${TEST_PID}" || test_rc=$?
    TEST_PID=""
    tests_waited="true"
    if [[ -f "${test_log}" ]]; then
      cat "${test_log}"
    fi
  fi

  if (( verify_rc != 0 )); then
    exit "${verify_rc}"
  fi
  if [[ "${tests_waited}" == "true" ]] && (( test_rc != 0 )); then
    exit "${test_rc}"
  fi

  echo "built ${zip}"
  echo "built ${dmg}"
}

main "$@"
