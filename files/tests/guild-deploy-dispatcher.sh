#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=/dev/null
. "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh"
unset GUILD_DEPLOY_STRICT_REF

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

if grep -q 'UPDATE_CHECK' \
  "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh"; then
  fail "dispatcher still contains obsolete self-update compatibility state"
fi
if dispatcher_usage | grep -Eq '(^|[[:space:]])-u([[:space:]]|$)'; then
  fail "dispatcher usage still advertises the removed -u option"
fi
dispatcher_usage | grep -Eq '(^|[[:space:]])-g([[:space:]]|$)' ||
  fail "dispatcher usage does not advertise the repository account option"
dispatcher_usage | grep -Eq '^[[:space:]]+w[[:space:]]+cardano-hw-cli' ||
  fail "dispatcher usage does not advertise hardware wallets as a common option"
dispatcher_usage |
  sed -n '/All implementations:/,/cnode only/p' |
  grep -Eq '^[[:space:]]+x[[:space:]]+Cardano Signer' ||
  fail "dispatcher usage does not advertise Cardano Signer as a common option"

missing_git_error=""
if missing_git_error="$(
  command() {
    if [[ "${1:-}" = "-v" && "${2:-}" = "git" ]]; then
      return 1
    fi
    builtin command "$@"
  }
  dispatcher_prepare_snapshot 2>&1
  )"; then
  fail "dispatcher continued without Git"
fi
case "${missing_git_error}" in
  *"Install Git and re-run guild-deploy.sh."*) ;;
  *) fail "missing-Git error does not explain how to continue" ;;
esac

assert_eq() {
  [[ "$1" = "$2" ]] || fail "expected '$2', got '$1'"
}

run_defaults_case() (
  unset CNODE_NAME CNODE_PATH NODE_NAME NODE_PARENT NODE_PORT
  unset NETWORK BRANCH DOWNLOAD_TIMEOUT
  unset PACKAGE_MANAGER_OUTPUT
  unset GUILD_DEPLOY_STRICT_REF
  unset CNODE_SKIP_DBSYNC_DOWNLOAD SKIP_DBSYNC_DOWNLOAD
  unset GUILD_SKIP_HARDWARE_WALLET_RULES
  NODE_IMPLEMENTATION="$1"
  NODE_PARENT="/tmp/guild-dispatcher-test"
  [[ "${NODE_IMPLEMENTATION}" == "cnode" ]] || NETWORK="preprod"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NODE_NAME}" "$1"
  assert_eq "${NODE_HOME}" "/tmp/guild-dispatcher-test/$1"
  assert_eq "${DOWNLOAD_TIMEOUT}" "600"
  assert_eq "${PACKAGE_MANAGER_OUTPUT}" "compact"
  assert_eq "${GUILD_DEPLOY_STRICT_REF}" "N"
  assert_eq "${GUILD_SKIP_HARDWARE_WALLET_RULES}" "N"
  case "${NODE_IMPLEMENTATION}" in
    cnode)
      assert_eq "${NODE_PORT}" "6000"
      assert_eq "${CNODE_SKIP_DBSYNC_DOWNLOAD}" "N"
      ;;
    dingo) assert_eq "${NODE_PORT}" "3001" ;;
    amaru) assert_eq "${NODE_PORT}" "3000" ;;
  esac
)

run_defaults_case cnode
run_defaults_case dingo
run_defaults_case amaru

(
  unset CNODE_NAME CNODE_PATH NODE_NAME NETWORK BRANCH
  unset CNODE_SKIP_DBSYNC_DOWNLOAD
  unset GUILD_SKIP_HARDWARE_WALLET_RULES
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="/tmp/guild-dispatcher-test"
  NODE_PORT="03001"
  DOWNLOAD_TIMEOUT="00600"
  SKIP_DBSYNC_DOWNLOAD="Y"
  CNODE_SKIP_HARDWARE_WALLET_RULES="Y"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NODE_PORT}" "3001"
  assert_eq "${DOWNLOAD_TIMEOUT}" "600"
  assert_eq "${CNODE_SKIP_DBSYNC_DOWNLOAD}" "Y"
  assert_eq "${GUILD_SKIP_HARDWARE_WALLET_RULES}" "Y"
  [[ -z "${CNODE_SKIP_HARDWARE_WALLET_RULES+x}" ]] ||
    fail "legacy cnode hardware-rule input leaked into the selected profile"
  [[ -z "${SKIP_DBSYNC_DOWNLOAD+x}" ]] ||
    fail "legacy db-sync skip input leaked into the cnode profile"
)

for invalid_input in port timeout dbsync hardware_rules package_output strict_ref; do
  if (
    unset CNODE_NAME CNODE_PATH NODE_NAME NETWORK BRANCH
    unset NODE_PORT DOWNLOAD_TIMEOUT
    unset PACKAGE_MANAGER_OUTPUT
    unset GUILD_DEPLOY_STRICT_REF
    unset CNODE_SKIP_DBSYNC_DOWNLOAD SKIP_DBSYNC_DOWNLOAD
    unset GUILD_SKIP_HARDWARE_WALLET_RULES
    NODE_IMPLEMENTATION="cnode"
    NODE_PARENT="/tmp/guild-dispatcher-test"
    case "${invalid_input}" in
      port) NODE_PORT=70000 ;;
      timeout) DOWNLOAD_TIMEOUT=0 ;;
      dbsync) CNODE_SKIP_DBSYNC_DOWNLOAD="yes" ;;
      hardware_rules) GUILD_SKIP_HARDWARE_WALLET_RULES="yes" ;;
      package_output) PACKAGE_MANAGER_OUTPUT="quiet-ish" ;;
      strict_ref) GUILD_DEPLOY_STRICT_REF="yes" ;;
    esac
    NETWORK_EXPLICIT="N"
    BRANCH_EXPLICIT="N"
    BRANCH_PRESET="N"
    SUDO="N"
    dispatcher_set_defaults
  ) >/dev/null 2>&1; then
    fail "dispatcher accepted invalid ${invalid_input} input"
  fi
done

(
  unset CNODE_NAME CNODE_PATH NODE_NAME NETWORK BRANCH
  NODE_IMPLEMENTATION="dingo"
  NODE_PARENT="/tmp/guild-dispatcher-test"
  NETWORK="preprod"
  CNODE_SKIP_DBSYNC_DOWNLOAD="Y"
  GUILD_SKIP_HARDWARE_WALLET_RULES="Y"
  NETWORK_EXPLICIT="Y"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  [[ -z "${CNODE_SKIP_DBSYNC_DOWNLOAD+x}" ]] ||
    fail "cnode-only db-sync input was exported to an alternate profile"
  assert_eq "${GUILD_SKIP_HARDWARE_WALLET_RULES}" "Y"
  [[ -z "${CNODE_SKIP_HARDWARE_WALLET_RULES+x}" ]] ||
    fail "legacy cnode hardware-rule input was exported to an alternate profile"
)

COMMON_TOOLS_MANIFEST="${REPO_ROOT}/files/node-implementations/common/release.json"
dispatcher_validate_common_tools_manifest "${COMMON_TOOLS_MANIFEST}" ||
  fail "dispatcher rejected the common Guild tool manifest"
# The hardware CLI pin may be a final release or a pre-release.
for pinned_version in 1.21.0 1.21.0-beta.1; do
  pinned_manifest="${TMPDIR:-/tmp}/guild-common-tools-pinned.$$.json"
  jq --arg version "${pinned_version}" '.tools["cardano-hw-cli"].version = $version' \
    "${COMMON_TOOLS_MANIFEST}" > "${pinned_manifest}"
  dispatcher_validate_common_tools_manifest "${pinned_manifest}" || {
    rm -f -- "${pinned_manifest}"
    fail "dispatcher rejected cardano-hw-cli ${pinned_version}"
  }
  rm -f -- "${pinned_manifest}"
done
for common_manifest_corruption in version version_suffix checksum mutable_ledger extra_tool \
  signer_pinned signer_repository signer_minimum signer_no_minimum \
  signer_unanchored signer_control signer_architecture signer_channel; do
  invalid_manifest="${TMPDIR:-/tmp}/guild-common-tools-invalid.$$.json"
  case "${common_manifest_corruption}" in
    version)
      jq '.tools["cardano-hw-cli"].version = "latest"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    version_suffix)
      jq '.tools["cardano-hw-cli"].version = "1.21.0-beta 1"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_pinned)
      jq '.tools["cardano-signer"].version = "1.35.0"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_repository)
      jq '.tools["cardano-signer"].github = "example/cardano-signer"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_minimum)
      jq '.tools["cardano-signer"].minimumVersion = "latest"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_no_minimum)
      jq 'del(.tools["cardano-signer"].minimumVersion)' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_unanchored)
      jq '.tools["cardano-signer"].assets["linux-x86_64"] = "cardano-signer"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_control)
      jq '.tools["cardano-signer"].assets["linux-x86_64"] = "^cardano-signer\n$"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_architecture)
      jq 'del(.tools["cardano-signer"].assets["linux-aarch64"])' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    signer_channel)
      jq '.tools["cardano-signer"].channel = "any"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    checksum)
      jq '.tools["cardano-hw-cli"].artifacts["linux-x86_64"].sha256 = "invalid"' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    mutable_ledger)
      jq '.supportArtifacts.hardwareWalletRules.ledger.url |= sub("[0-9a-f]{40}"; "main")' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
    extra_tool)
      jq '.tools.unreviewed = .tools["cardano-hw-cli"]' \
        "${COMMON_TOOLS_MANIFEST}" > "${invalid_manifest}"
      ;;
  esac
  if dispatcher_validate_common_tools_manifest "${invalid_manifest}"; then
    rm -f -- "${invalid_manifest}"
    fail "dispatcher accepted corrupt common tool metadata: ${common_manifest_corruption}"
  fi
  rm -f -- "${invalid_manifest}"
done

# Cardano Signer comes from the newest stable GitHub release in the common
# manifest. GitHub and the download are stubbed; the archive is a real tarball.
run_cardano_signer_install_test() (
  local root="" fixtures="" api_fixture="" request_log="" download_fixture=""
  local signer_manifest="${COMMON_TOOLS_MANIFEST}" installed=""
  local release_url="https://github.com/gitmachtl/cardano-signer/releases/download"

  root="$(mktemp -d "${TMPDIR:-/tmp}/guild-signer-test.XXXXXX")"
  trap 'rm -rf -- "${root}"' EXIT
  fixtures="${root}/fixtures"
  api_fixture="${fixtures}/releases.json"
  request_log="${root}/requests.log"
  HOME="${root}/home"
  NODE_HOME="${root}/node"
  TMPDIR="${root}/tmp"
  installed="${NODE_HOME}/bin/cardano-signer"
  mkdir -p "${HOME}/.cabal/bin" "${NODE_HOME}/bin" "${TMPDIR}" "${fixtures}"

  dispatcher_common_tools_manifest() { printf '%s\n' "${signer_manifest}"; }
  dispatcher_common_architecture() { printf 'linux-x86_64\n'; }
  log_progress() { :; }
  log_ok() { :; }
  curl() {
    local output="" url="" argument=""
    while (( $# > 0 )); do
      argument="$1"
      shift
      case "${argument}" in
        --output) output="$1"; shift ;;
        --connect-timeout|--max-time|--header) shift ;;
        https://*) url="${argument}" ;;
      esac
    done
    [[ -n "${output}" && -n "${url}" ]] || return 1
    printf '%s\n' "${url}" >> "${request_log}"
    case "${url}" in
      https://api.github.com/*) cp -- "${api_fixture}" "${output}" ;;
      "${release_url}"/*) cp -- "${download_fixture}" "${output}" ;;
      *) return 1 ;;
    esac
  }

  # signer_archive <name> <reported version> <plain|dot|extra|symlink|nested>
  signer_archive() {
    local name="$1" reported="$2" layout="$3" dir="${fixtures}/$1"
    local -a members=(cardano-signer)
    mkdir -p "${dir}"
    case "${layout}" in
      symlink)
        ln -s /bin/true "${dir}/cardano-signer"
        ;;
      nested)
        mkdir -p "${dir}/bin"
        printf 'not reached\n' > "${dir}/bin/cardano-signer"
        members=(bin)
        ;;
      *)
        printf '%s\n' '#!/usr/bin/env bash' \
          "[[ \"\${1:-}\" == --version ]] && printf 'cardano-signer %s\\n' '${reported}'" \
          > "${dir}/cardano-signer"
        chmod 0755 "${dir}/cardano-signer"
        [[ "${layout}" != dot ]] || members=(./cardano-signer)
        if [[ "${layout}" == extra ]]; then
          printf 'notes\n' > "${dir}/README.md"
          members+=(README.md)
        fi
        ;;
    esac
    tar -czf "${fixtures}/${name}.tar.gz" -C "${dir}" "${members[@]}"
    printf '%s\n' "${fixtures}/${name}.tar.gz"
  }

  # signer_releases <archive> <stable tag>: a newer prerelease and draft, the
  # stable release, and an older one.
  signer_releases() {
    local sha="" size=""
    sha="$(sha256sum "$1" | awk '{print $1}')"
    size="$(wc -c < "$1" | tr -d '[:space:]')"
    jq -n --arg tag "$2" --arg sha "sha256:${sha}" --argjson size "${size}" \
      --arg base "${release_url}" '
      def asset($tag; $name): {
        name: $name, state: "uploaded", size: $size, digest: $sha,
        browser_download_url: "\($base)/\($tag)/\($name)"
      };
      ($tag | ltrimstr("v")) as $version |
      [
        {tag_name: "v9.0.0", draft: true, prerelease: false,
         published_at: "2030-01-01T00:00:00Z",
         assets: [asset("v9.0.0"; "cardano-signer-9.0.0_linux-x64.tar.gz")]},
        {tag_name: "v8.0.0-rc1", draft: false, prerelease: true,
         published_at: "2029-01-01T00:00:00Z",
         assets: [asset("v8.0.0-rc1"; "cardano-signer-8.0.0-rc1_linux-x64.tar.gz")]},
        {tag_name: $tag, draft: false, prerelease: false,
         published_at: "2028-01-01T00:00:00Z",
         assets: [
           asset($tag; "cardano-signer-\($version)_linux-x64.tar.gz"),
           asset($tag; "cardano-signer-\($version)_linux-arm64.tar.gz"),
           asset($tag; "cardano-signer-\($version)_mac-x64.tar.gz")
         ]},
        {tag_name: "v1.20.0", draft: false, prerelease: false,
         published_at: "2020-01-01T00:00:00Z",
         assets: [asset("v1.20.0"; "cardano-signer-1.20.0_linux-x64.tar.gz")]}
      ]' > "${api_fixture}"
  }

  assert_signer_unchanged() {
    [[ "$("${installed}" --version)" == "cardano-signer 1.35.0" ]] ||
      fail "a failed Cardano Signer install ($1) changed the installed binary"
    [[ -z "$(find "${NODE_HOME}/bin" -name '.cardano-signer.install.*' -print -quit)" &&
       -z "$(find "${TMPDIR}" -mindepth 1 -print -quit)" ]] ||
      fail "a failed Cardano Signer install ($1) left staging files"
  }

  assert_signer_rejected() { # $1 = case, $2 = archive, $3 = stable tag
    download_fixture="$2"
    signer_releases "$2" "$3"
    if (dispatcher_install_cardano_signer) >/dev/null 2>&1; then
      fail "Cardano Signer installer accepted $1"
    fi
    assert_signer_unchanged "$1"
  }

  # Install: the stable release wins over a newer prerelease and draft, and
  # the old ~/.cabal/bin copy is removed.
  printf 'old\n' > "${installed}"
  printf 'old\n' > "${HOME}/.cabal/bin/cardano-signer"
  download_fixture="$(signer_archive good 1.35.0 plain)"
  signer_releases "${download_fixture}" v1.35.0
  dispatcher_install_cardano_signer >/dev/null ||
    fail "Cardano Signer installer failed on a valid release"
  [[ "$("${installed}" --version)" == "cardano-signer 1.35.0" ]] ||
    fail "Cardano Signer installer did not install the newest stable release"
  [[ "$(stat -c '%a' "${installed}")" == "755" ]] ||
    fail "Cardano Signer was installed with the wrong mode"
  [[ ! -e "${HOME}/.cabal/bin/cardano-signer" ]] ||
    fail "Cardano Signer installer left the old ~/.cabal/bin copy"
  grep -Fxq "https://api.github.com/repos/gitmachtl/cardano-signer/releases?per_page=100" \
    "${request_log}" ||
    fail "Cardano Signer installer asked GitHub the wrong question"
  grep -Fxq "${release_url}/v1.35.0/cardano-signer-1.35.0_linux-x64.tar.gz" \
    "${request_log}" ||
    fail "Cardano Signer installer downloaded the wrong asset"
  assert_signer_unchanged "valid release"

  # A tarball with ./cardano-signer and other files installs the binary only.
  download_fixture="$(signer_archive dotted 1.35.0 dot)"
  signer_releases "${download_fixture}" v1.35.0
  dispatcher_install_cardano_signer >/dev/null ||
    fail "Cardano Signer installer rejected ./cardano-signer"
  download_fixture="$(signer_archive extra 1.35.0 extra)"
  signer_releases "${download_fixture}" v1.35.0
  dispatcher_install_cardano_signer >/dev/null ||
    fail "Cardano Signer installer rejected an archive with other files"
  [[ ! -e "${NODE_HOME}/bin/README.md" ]] ||
    fail "Cardano Signer installer extracted more than the binary"
  assert_signer_unchanged "archive with other files"

  assert_signer_rejected "a binary reporting another version" \
    "$(signer_archive wrong-version 1.34.0 plain)" v1.35.0
  assert_signer_rejected "a symbolic link for the binary" \
    "$(signer_archive symlink 1.35.0 symlink)" v1.35.0
  assert_signer_rejected "a binary only in a subdirectory" \
    "$(signer_archive nested 1.35.0 nested)" v1.35.0
  assert_signer_rejected "a release without an X.Y.Z version" \
    "$(signer_archive two-part 1.35 plain)" v1.35

  download_fixture="$(signer_archive checksum 1.35.0 plain)"
  signer_releases "${download_fixture}" v1.35.0
  jq '.[2].assets[0].digest = "sha256:\("0" * 64)"' "${api_fixture}" > "${api_fixture}.next"
  mv -f -- "${api_fixture}.next" "${api_fixture}"
  if (dispatcher_install_cardano_signer) >/dev/null 2>&1; then
    fail "Cardano Signer installer accepted an archive with the wrong checksum"
  fi
  assert_signer_unchanged "wrong checksum"

  signer_manifest="${fixtures}/minimum.json"
  jq '.tools["cardano-signer"].minimumVersion = "1.36.0"' \
    "${COMMON_TOOLS_MANIFEST}" > "${signer_manifest}"
  assert_signer_rejected "a release below the minimum version" \
    "$(signer_archive below-minimum 1.35.0 plain)" v1.35.0
  signer_manifest="${COMMON_TOOLS_MANIFEST}"

  rm -f -- "${installed}"
  mkdir "${installed}"
  if (dispatcher_install_cardano_signer) >/dev/null 2>&1; then
    fail "Cardano Signer installer replaced a directory"
  fi
)
run_cardano_signer_install_test

(
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="/tmp/guild-dispatcher-test///"
  NODE_NAME="nå-node"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NODE_PARENT}" "/tmp/guild-dispatcher-test"
  assert_eq "${CNODE_PATH}" "/tmp/guild-dispatcher-test"
  assert_eq "${NODE_HOME}" "/tmp/guild-dispatcher-test/n___node"
  [[ "${NODE_SERVICE}" =~ ^[a-z0-9_]+$ ]] ||
    fail "Unicode top-level name produced an unsafe service name"
)

inherited_tmp="${TEST_DIR:-${TMPDIR:-/tmp}}/guild-inherited-source-test.$$"
mkdir -p "${inherited_tmp}"
printf 'keep\n' > "${inherited_tmp}/sentinel"
(
  GUILD_SOURCE_TMP_DIR="${inherited_tmp}"
  GIT_SOURCE_ROOT="${inherited_tmp}/repository"
  DISPATCHER_SOURCE_TMP_OWNED="Y"
  guild_deploy_main -h >/dev/null
)
[[ -f "${inherited_tmp}/sentinel" ]] ||
  fail "dispatcher cleanup removed an inherited source directory"
rm -rf -- "${inherited_tmp}"

(
  unset NODE_NAME NETWORK BRANCH
  CNODE_NAME="legacy-cnode-name"
  NODE_IMPLEMENTATION="dingo"
  NODE_PARENT="/tmp/guild-dispatcher-test"
  NETWORK="preprod"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NODE_NAME}" "dingo"
  assert_eq "${NODE_HOME}" "/tmp/guild-dispatcher-test/dingo"
)

(
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH
  NODE_IMPLEMENTATION="dingo"
  NODE_PARENT="/tmp/guild-dispatcher-test"
  NODE_NAME="relay one"
  NETWORK_EXPLICIT="Y"
  NETWORK="preprod"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NODE_NAME}" "relay_one"
  assert_eq "${NODE_HOME}" "/tmp/guild-dispatcher-test/relay_one"
)

TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/guild-dispatcher-test.XXXXXX")"
trap 'rm -rf "${TEST_DIR}"' EXIT

obsolete_update_marker="${TEST_DIR}/obsolete-update-option-ran"
obsolete_update_target="${TEST_DIR}/obsolete_update"
if (
  dispatcher_prepare_snapshot() {
    touch "${obsolete_update_marker}"
  }
  unset NODE_IMPLEMENTATION NETWORK BRANCH G_ACCOUNT
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="obsolete-update"
  SUDO="N"
  guild_deploy_main -u
) >/dev/null 2>&1; then
  :
fi
# Commands written for the old dispatcher keep working: -u is ignored.
[[ -e "${obsolete_update_marker}" ]] ||
  fail "the old -u option stopped the dispatcher before source snapshot preparation"
[[ ! -e "${obsolete_update_target}" ]] ||
  fail "the ignored -u option changed the deployment target"

target_token_path="${TEST_DIR}/target-state.json"
assert_eq "$(dispatcher_target_state_token "${target_token_path}")" "absent"
printf 'first state\n' > "${target_token_path}"
first_target_token="$(dispatcher_target_state_token "${target_token_path}")"
assert_eq \
  "$(dispatcher_target_state_token "${target_token_path}")" \
  "${first_target_token}"
printf 'second state\n' > "${target_token_path}"
[[ "$(dispatcher_target_state_token "${target_token_path}")" != "${first_target_token}" ]] ||
  fail "target-state token did not change with deployment metadata"
ln -s "${target_token_path}" "${TEST_DIR}/target-state-link.json"
if dispatcher_target_state_token "${TEST_DIR}/target-state-link.json" >/dev/null 2>&1; then
  fail "target-state token accepted a symbolic-link manifest"
fi

package_apt_success_fixture() {
  printf '%s\n' \
    'Get:1 https://example.invalid stable InRelease [123 kB]' \
    'N: Repository metadata changed its Suite value' \
    'W: Fixture warning remains visible' \
    '2 upgraded, 1 newly installed, 0 to remove and 4 not upgraded.' \
    'Setting up alpha (1.0-1) ...' \
    'Setting up beta:amd64 (2.0-1) ...' \
    'Reading package lists... Done'
}

package_dnf_success_fixture() {
  printf '%s\n' \
    'Downloading Packages:' \
    'Transaction Summary' \
    'Install  2 Packages' \
    'Installed:' \
    '  gamma.x86_64 1.0-1 repo' \
    '  delta.noarch 2.0-1 repo' \
    'Complete!'
}

package_dnf5_success_fixture() {
  printf '%s\n' \
    'Updating and loading repositories:' \
    'Repositories loaded.' \
    'Package Arch Version Repository Size' \
    'Installing:' \
    ' gamma x86_64 1.0-1 repo 1 MiB' \
    'Installing dependencies:' \
    ' delta noarch 2.0-1 repo 2 MiB' \
    'Upgrading:' \
    ' epsilon x86_64 3.0-1 repo 3 MiB' \
    'Transaction Summary:' \
    ' Installing: 2 packages' \
    ' Upgrading: 1 package' \
    'After this operation 6 MiB will be used.'
}

package_notice_overflow_fixture() {
  local notice_number
  for notice_number in {1..14}; do
    printf 'W: Fixture notice %d\n' "${notice_number}"
  done
}

package_failure_fixture() {
  local diagnostic_number
  printf '%s\n' \
    'Get:1 https://example.invalid stable InRelease' \
    'E: Unable to fetch fixture package metadata' >&2
  for diagnostic_number in {1..13}; do
    printf 'Error: Additional fixture failure %d\n' \
      "${diagnostic_number}" >&2
  done
  return 42
}

package_argv_fixture() {
  [[ "$1" == "argument with spaces" && "$2" == "--literal" ]]
}

compact_package_output="$(
  PACKAGE_MANAGER_OUTPUT="compact"
  TMPDIR="${TEST_DIR}"
  dispatcher_run_package_command \
    "fixture apt installation" package_apt_success_fixture 2>&1
)"
grep -F "Package transaction: 2 upgraded, 1 newly installed" \
  <<< "${compact_package_output}" >/dev/null ||
  fail "compact package output omitted the apt transaction summary"
grep -F "Changed packages: alpha, beta:amd64" \
  <<< "${compact_package_output}" >/dev/null ||
  fail "compact package output omitted changed apt packages"
grep -F "N: Repository metadata changed" \
  <<< "${compact_package_output}" >/dev/null ||
  fail "compact package output omitted an apt notice"
grep -F "W: Fixture warning remains visible" \
  <<< "${compact_package_output}" >/dev/null ||
  fail "compact package output omitted an apt warning"
if grep -F "Get:1" <<< "${compact_package_output}" >/dev/null; then
  fail "compact package output leaked apt download progress"
fi

compact_dnf_output="$(
  PACKAGE_MANAGER_OUTPUT="compact"
  TMPDIR="${TEST_DIR}"
  dispatcher_run_package_command \
    "fixture dnf installation" package_dnf_success_fixture 2>&1
)"
grep -F "Package transaction: Install  2 Packages" \
  <<< "${compact_dnf_output}" >/dev/null ||
  fail "compact package output omitted the dnf transaction summary"
grep -F "Changed packages: gamma.x86_64, delta.noarch" \
  <<< "${compact_dnf_output}" >/dev/null ||
  fail "compact package output omitted changed dnf packages"
if grep -F "Downloading Packages" <<< "${compact_dnf_output}" >/dev/null; then
  fail "compact package output leaked dnf download progress"
fi

compact_dnf5_output="$(
  PACKAGE_MANAGER_OUTPUT="compact"
  TMPDIR="${TEST_DIR}"
  dispatcher_run_package_command \
    "fixture dnf5 installation" package_dnf5_success_fixture 2>&1
)"
grep -F "Package transaction: Installing: 2 packages" \
  <<< "${compact_dnf5_output}" >/dev/null ||
  fail "compact package output omitted the dnf5 install summary"
grep -F "Package transaction: Upgrading: 1 package" \
  <<< "${compact_dnf5_output}" >/dev/null ||
  fail "compact package output omitted the dnf5 upgrade summary"
grep -F "Changed packages: gamma, delta, epsilon" \
  <<< "${compact_dnf5_output}" >/dev/null ||
  fail "compact package output omitted changed dnf5 packages"
if grep -F "Updating and loading repositories" \
  <<< "${compact_dnf5_output}" >/dev/null; then
  fail "compact package output leaked dnf5 repository progress"
fi

notice_overflow_output="$(
  PACKAGE_MANAGER_OUTPUT="compact"
  TMPDIR="${TEST_DIR}"
  dispatcher_run_package_command \
    "fixture notice overflow" package_notice_overflow_fixture 2>&1
)"
grep -F "2 additional package-manager notices omitted" \
  <<< "${notice_overflow_output}" >/dev/null ||
  fail "compact package output omitted its bounded-notice summary"
if grep -F '\n' <<< "${notice_overflow_output}" >/dev/null; then
  fail "compact package output rendered a literal newline escape"
fi

verbose_package_output="$(
  PACKAGE_MANAGER_OUTPUT="verbose"
  dispatcher_run_package_command \
    "fixture verbose installation" package_apt_success_fixture 2>&1
)"
grep -F "Get:1 https://example.invalid" \
  <<< "${verbose_package_output}" >/dev/null ||
  fail "verbose package output did not stream raw command output"
if grep -F "Package transaction:" <<< "${verbose_package_output}" >/dev/null; then
  fail "verbose package output duplicated the compact summary"
fi

set +e
failed_package_output="$(
  PACKAGE_MANAGER_OUTPUT="compact"
  TMPDIR="${TEST_DIR}"
  dispatcher_run_package_command \
    "fixture failed installation" package_failure_fixture 2>&1
)"
failed_package_status=$?
set -e
assert_eq "${failed_package_status}" "42"
grep -F "fixture failed installation failed (exit 42)" \
  <<< "${failed_package_output}" >/dev/null ||
  fail "compact package failure omitted its label and exit status"
grep -F "E: Unable to fetch fixture package metadata" \
  <<< "${failed_package_output}" >/dev/null ||
  fail "compact package failure hid package-manager diagnostics"
grep -F "2 additional diagnostic lines omitted" \
  <<< "${failed_package_output}" >/dev/null ||
  fail "compact package failure omitted its bounded-diagnostic summary"
if grep -F '\n' <<< "${failed_package_output}" >/dev/null; then
  fail "compact package failure rendered a literal newline escape"
fi
failed_package_log="$(
  sed -n 's/^  Full output: //p' <<< "${failed_package_output}"
)"
[[ -f "${failed_package_log}" ]] ||
  fail "compact package failure did not retain its full output"
if find "${failed_package_log}" ! -perm 0600 -print -quit | grep -q .; then
  fail "retained package failure output is not private"
fi
rm -f -- "${failed_package_log}"

PACKAGE_MANAGER_OUTPUT="compact" \
  dispatcher_run_package_command \
    "fixture argv preservation" package_argv_fixture \
    "argument with spaces" "--literal" ||
  fail "package runner did not preserve command arguments"

if find "${TEST_DIR}" -name 'guild-package-output.*' -print -quit |
  grep -q .; then
  fail "package runner left a temporary output file"
fi

mkdir -p "${TEST_DIR}/existing"
printf '%s\n' \
  '{' \
  '  "schemaVersion": 1,' \
  '  "deploymentStatus": "deployed",' \
  '  "implementation": "cnode",' \
  '  "network": "preview",' \
  '  "branch": "alpha",' \
  '  "repository": "guild-test-fork/guild-operators",' \
  '  "serviceName": "existing",' \
  '  "nodeVersion": "",' \
  '  "targetNodeVersion": "",' \
  '  "metricsProvider": "prometheus",' \
  '  "capabilities": {' \
  '    "n2c": true,' \
  '    "localCli": true,' \
  '    "metrics": true,' \
  '    "forging": true' \
  '  }' \
  '}' > "${TEST_DIR}/existing/.deployment.json"

account_override_trace="${TEST_DIR}/account-override.trace"
(
  dispatcher_prepare_snapshot() {
    printf '%s\n' "${G_ACCOUNT}" > "${account_override_trace}"
  }
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH
  G_ACCOUNT="user-header-account"
  NODE_PARENT="${TEST_DIR}"
  SUDO="N"
  guild_deploy_main \
    -g authoritative-account \
    -i cnode \
    -n preview \
    -p "${TEST_DIR}" \
    -t existing \
    -b alpha
) >/dev/null
assert_eq "$(< "${account_override_trace}")" "authoritative-account"

invalid_account_marker="${TEST_DIR}/invalid-account-snapshot"
if (
  dispatcher_prepare_snapshot() {
    touch "${invalid_account_marker}"
  }
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH
  G_ACCOUNT="user-header-account"
  NODE_PARENT="${TEST_DIR}"
  SUDO="N"
  guild_deploy_main \
    -g invalid/account \
    -i cnode \
    -n preview \
    -p "${TEST_DIR}" \
    -t invalid-account \
    -b alpha
) >/dev/null 2>&1; then
  fail "dispatcher accepted an invalid explicit repository account"
fi
[[ ! -e "${invalid_account_marker}" ]] ||
  fail "invalid explicit repository account reached snapshot preparation"

(
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH G_ACCOUNT
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="existing"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  G_ACCOUNT_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NETWORK}" "preview"
  assert_eq "${BRANCH}" "alpha"
  assert_eq "${G_ACCOUNT}" "guild-test-fork"
)

mkdir -p "${TEST_DIR}/incomplete"
jq 'del(.network) | .serviceName = "incomplete"' \
  "${TEST_DIR}/existing/.deployment.json" \
  > "${TEST_DIR}/incomplete/.deployment.json"
if (
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH G_ACCOUNT
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="incomplete"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  G_ACCOUNT_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
) >/dev/null 2>&1; then
  fail "dispatcher accepted incomplete authoritative deployment metadata"
fi

validate_branch_name "feature/node-adapters" || fail "valid branch was rejected"
validate_branch_name "_alpha" || fail "Git-valid underscore-prefixed branch was rejected"
if validate_branch_name "../unsafe"; then
  fail "unsafe branch was accepted"
fi
for invalid_branch in \
  "feature/.hidden" \
  "feature/component.lock/child" \
  "feature/end." \
  'feature/@{unsafe'; do
  if validate_branch_name "${invalid_branch}"; then
    fail "Git-invalid branch was accepted: ${invalid_branch}"
  fi
done
(
  # shellcheck source=/dev/null
  . "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
  deployment_branch_valid "_alpha" ||
    fail "runtime branch grammar rejected dispatcher-valid _alpha"
  for invalid_branch in \
    "feature/.hidden" \
    "feature/component.lock/child" \
    "feature/end." \
    'feature/@{unsafe'; do
    if deployment_branch_valid "${invalid_branch}"; then
      fail "runtime branch grammar accepted Git-invalid branch: ${invalid_branch}"
    fi
  done
)
if validate_implementation "unknown"; then
  fail "unknown implementation was accepted"
fi

mkdir -p "${TEST_DIR}/physical-target"
ln -s "${TEST_DIR}/physical-target" "${TEST_DIR}/target-alias"
physical_lock_key="$(
  NODE_HOME="${TEST_DIR}/physical-target/node"
  dispatcher_lock_key
)"
alias_lock_key="$(
  NODE_HOME="${TEST_DIR}/target-alias/./redundant/../node"
  dispatcher_lock_key
)"
assert_eq "${alias_lock_key}" "${physical_lock_key}"
(
  NODE_HOME="${TEST_DIR}/target-alias/./node"
  canonical_target="$(dispatcher_canonical_target_path "${NODE_HOME}")"
  GUILD_DEPLOY_LOCK_HELD_FOR="${canonical_target}"
  export GUILD_DEPLOY_LOCK_HELD_FOR
  unset DISPATCHER_LOCK_KIND DISPATCHER_LOCK_PATH
  unset DISPATCHER_LOCK_CANONICAL_TARGET DISPATCHER_LOCK_OWNER_PID
  unset DEPLOYMENT_TARGET_LOCK_OWNED
  deployment_target_lock_acquire "${NODE_HOME}"
  assert_eq "${DEPLOYMENT_TARGET_LOCK_OWNED}" "Y"
  dispatcher_target_lock_is_owned "${TEST_DIR}/physical-target/node" ||
    fail "dispatcher did not own the canonical target lock after ignoring forged reentrancy metadata"
  deployment_target_lock_release
)
(
  NODE_HOME="${TEST_DIR}/target-alias/./node"
  canonical_target="$(dispatcher_canonical_target_path "${NODE_HOME}")"
  GUILD_DEPLOY_LOCK_HELD_FOR="${canonical_target}"
  export GUILD_DEPLOY_LOCK_HELD_FOR
  unset DISPATCHER_LOCK_KIND DISPATCHER_LOCK_PATH
  unset DISPATCHER_LOCK_CANONICAL_TARGET DISPATCHER_LOCK_OWNER_PID
  # shellcheck source=/dev/null
  . "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
  deployment_target_lock_acquire "${NODE_HOME}"
  assert_eq "${DEPLOYMENT_TARGET_LOCK_OWNED}" "Y"
  deployment_local_lock_is_owned "${canonical_target}" ||
    fail "runtime library did not take a real lock after ignoring forged reentrancy metadata"
  deployment_target_lock_release
)

# A fresh target lock removes the stage folders a SIGKILL left behind. Other
# names, files, symlinks, CNTools recovery copies and the stage of a nested
# acquisition are kept.
stale_stage_fixture() {
  local scripts_directory="$1/scripts"
  local stage_name

  rm -rf "$1" "${TEST_DIR}/stage-link-target"
  mkdir -p "${scripts_directory}" "${TEST_DIR}/stage-link-target"
  for stage_name in .common-runtime-stage.Ab12Cd .common-runtime-install.Ab12Cd \
      .cntools-install.Ab12Cd; do
    mkdir -p "${scripts_directory}/${stage_name}/candidate"
    printf 'stale\n' > "${scripts_directory}/${stage_name}/candidate/env"
  done
  mkdir -p "${scripts_directory}/.cntools-install.Kept12/previous/.transactions" \
    "${scripts_directory}/.common-runtime-stage.notes" \
    "${scripts_directory}/custom-scooper"
  printf 'keep\n' > "${scripts_directory}/.common-runtime-stage.File12"
  printf 'keep\n' > "${TEST_DIR}/stage-link-target/marker"
  ln -s "${TEST_DIR}/stage-link-target" "${scripts_directory}/.common-runtime-stage.Link12"
}

assert_stale_stages_removed() {
  local scripts_directory="$1/scripts"
  local stage_name

  for stage_name in .common-runtime-stage.Ab12Cd .common-runtime-install.Ab12Cd \
      .cntools-install.Ab12Cd; do
    [[ ! -e "${scripts_directory}/${stage_name}" ]] ||
      fail "$2 left the stale ${stage_name} folder"
  done
  [[ -d "${scripts_directory}/.cntools-install.Kept12/previous/.transactions" ]] ||
    fail "$2 removed a CNTools recovery copy"
  [[ -d "${scripts_directory}/.common-runtime-stage.notes" &&
     -d "${scripts_directory}/custom-scooper" ]] ||
    fail "$2 removed a folder that is not a stage folder"
  [[ -f "${scripts_directory}/.common-runtime-stage.File12" ]] ||
    fail "$2 removed a file named like a stage folder"
  [[ -L "${scripts_directory}/.common-runtime-stage.Link12" &&
     -f "${TEST_DIR}/stage-link-target/marker" ]] ||
    fail "$2 removed or followed a symlink named like a stage folder"
}

(
  NODE_HOME="${TEST_DIR}/stale-stage-library"
  stale_stage_fixture "${NODE_HOME}"
  unset GUILD_DEPLOY_LOCK_HELD_FOR DEPLOYMENT_TARGET_LOCK_OWNED
  unset DISPATCHER_LOCK_KIND DISPATCHER_LOCK_PATH
  unset DISPATCHER_LOCK_CANONICAL_TARGET DISPATCHER_LOCK_OWNER_PID
  # shellcheck source=/dev/null
  . "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
  deployment_target_lock_acquire "${NODE_HOME}"
  assert_stale_stages_removed "${NODE_HOME}" "runtime library lock"
  mkdir "${NODE_HOME}/scripts/.common-runtime-stage.Live12"
  deployment_target_lock_acquire "${NODE_HOME}"
  assert_eq "${DEPLOYMENT_TARGET_LOCK_DEPTH}" "2"
  [[ -d "${NODE_HOME}/scripts/.common-runtime-stage.Live12" ]] ||
    fail "runtime library nested lock removed a live stage folder"
  deployment_target_lock_release
  deployment_target_lock_release
)
(
  NODE_HOME="${TEST_DIR}/stale-stage-dispatcher"
  stale_stage_fixture "${NODE_HOME}"
  unset GUILD_DEPLOY_LOCK_HELD_FOR DEPLOYMENT_TARGET_LOCK_OWNED
  unset DISPATCHER_LOCK_KIND DISPATCHER_LOCK_PATH
  unset DISPATCHER_LOCK_CANONICAL_TARGET DISPATCHER_LOCK_OWNER_PID
  deployment_target_lock_acquire "${NODE_HOME}"
  assert_eq "${DEPLOYMENT_TARGET_LOCK_OWNED}" "Y"
  assert_stale_stages_removed "${NODE_HOME}" "dispatcher lock"
  mkdir "${NODE_HOME}/scripts/.common-runtime-install.Live12"
  (
    deployment_target_lock_acquire "${NODE_HOME}"
    assert_eq "${DEPLOYMENT_TARGET_LOCK_OWNED}" "N"
  )
  [[ -d "${NODE_HOME}/scripts/.common-runtime-install.Live12" ]] ||
    fail "dispatcher re-entrant lock removed a live stage folder"
  deployment_target_lock_release
)

path_injection_marker="${TEST_DIR}/path-injection-ran"
if (
  unset CNODE_NAME CNODE_PATH NODE_NAME NETWORK BRANCH
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="${TEST_DIR}/unsafe\$(touch${IFS}${path_injection_marker})"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
) >/dev/null 2>&1; then
  fail "dispatcher accepted shell syntax in a deployment path"
fi
[[ ! -e "${path_injection_marker}" ]] ||
  fail "deployment path validation executed injected shell syntax"

if (
  unset CNODE_NAME CNODE_PATH NODE_NAME NETWORK BRANCH
  NODE_IMPLEMENTATION="amaru"
  NODE_PARENT="${TEST_DIR}"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
) >/dev/null 2>&1; then
  fail "alternate implementation accepted an implicit network"
fi

mkdir -p "${TEST_DIR}/future_schema"
printf '%s\n' \
  '{' \
  '  "schemaVersion": 2,' \
  '  "deploymentStatus": "deployed",' \
  '  "implementation": "cnode",' \
  '  "network": "mainnet",' \
  '  "branch": "master",' \
  '  "serviceName": "future-schema"' \
  '}' > "${TEST_DIR}/future_schema/.deployment.json"
if (
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="future-schema"
  NETWORK_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
) >/dev/null 2>&1; then
  fail "dispatcher accepted a future deployment manifest schema"
fi

for invalid_manifest_case in zero-byte dangling-symlink; do
  invalid_manifest_dir="${invalid_manifest_case//-/_}"
  mkdir -p "${TEST_DIR}/${invalid_manifest_dir}"
  case "${invalid_manifest_case}" in
    zero-byte)
      : > "${TEST_DIR}/${invalid_manifest_dir}/.deployment.json"
      ;;
    dangling-symlink)
      ln -s "${TEST_DIR}/${invalid_manifest_dir}/missing.json" \
        "${TEST_DIR}/${invalid_manifest_dir}/.deployment.json"
      ;;
  esac
  if (
    unset CNODE_NAME CNODE_PATH NETWORK BRANCH G_ACCOUNT
    NODE_IMPLEMENTATION="cnode"
    NODE_PARENT="${TEST_DIR}"
    NODE_NAME="${invalid_manifest_case}"
    NETWORK_EXPLICIT="N"
    NETWORK_PRESET="N"
    BRANCH_EXPLICIT="N"
    BRANCH_PRESET="N"
    G_ACCOUNT_PRESET="N"
    SUDO="N"
    dispatcher_set_defaults
  ) >/dev/null 2>&1; then
    fail "dispatcher accepted ${invalid_manifest_case} deployment metadata"
  fi
  if (
    NODE_HOME="${TEST_DIR}/${invalid_manifest_dir}"
    # shellcheck source=/dev/null
    . "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
    deployment_branch_exists() { return 0; }
    deployment_set_branch "_alpha"
  ) >/dev/null 2>&1; then
    fail "runtime branch update accepted ${invalid_manifest_case} deployment metadata"
  fi
done

mkdir -p "${TEST_DIR}/resume_deploying"
jq '.deploymentStatus = "deploying" | .serviceName = "resume_deploying"' \
  "${TEST_DIR}/existing/.deployment.json" \
  > "${TEST_DIR}/resume_deploying/.deployment.json"
(
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH G_ACCOUNT
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="resume-deploying"
  NETWORK_EXPLICIT="N"
  NETWORK_PRESET="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  G_ACCOUNT_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NETWORK}" "preview"
  assert_eq "${BRANCH}" "alpha"
)

for semantic_case in cnode-metrics dingo-capability amaru-capability extra-capability; do
  semantic_dir="${semantic_case//-/_}"
  mkdir -p "${TEST_DIR}/${semantic_dir}"
  case "${semantic_case}" in
    cnode-metrics)
      jq --arg service "${semantic_dir}" \
        '.serviceName = $service | .metricsProvider = "otel"' \
        "${TEST_DIR}/existing/.deployment.json" \
        > "${TEST_DIR}/${semantic_dir}/.deployment.json"
      semantic_implementation="cnode"
      ;;
    dingo-capability)
      jq --arg service "${semantic_dir}" '
        .serviceName = $service |
        .implementation = "dingo" |
        .network = "preprod" |
        .capabilities.localCli = false |
        .capabilities.forging = false
      ' "${TEST_DIR}/existing/.deployment.json" \
        > "${TEST_DIR}/${semantic_dir}/.deployment.json"
      semantic_implementation="dingo"
      ;;
    amaru-capability)
      jq --arg service "${semantic_dir}" '
        .serviceName = $service |
        .implementation = "amaru" |
        .network = "preview" |
        .metricsProvider = "otel" |
        .capabilities.n2c = false |
        .capabilities.localCli = false |
        .capabilities.metrics = false |
        .capabilities.forging = false
      ' "${TEST_DIR}/existing/.deployment.json" \
        > "${TEST_DIR}/${semantic_dir}/.deployment.json"
      semantic_implementation="amaru"
      ;;
    extra-capability)
      jq --arg service "${semantic_dir}" '
        .serviceName = $service |
        .capabilities.experimental = false
      ' "${TEST_DIR}/existing/.deployment.json" \
        > "${TEST_DIR}/${semantic_dir}/.deployment.json"
      semantic_implementation="cnode"
      ;;
  esac
  if (
    unset CNODE_NAME CNODE_PATH NETWORK BRANCH G_ACCOUNT
    NODE_IMPLEMENTATION="${semantic_implementation}"
    NODE_PARENT="${TEST_DIR}"
    NODE_NAME="${semantic_case}"
    NETWORK_EXPLICIT="N"
    NETWORK_PRESET="N"
    BRANCH_EXPLICIT="N"
    BRANCH_PRESET="N"
    G_ACCOUNT_PRESET="N"
    SUDO="N"
    dispatcher_set_defaults
  ) >/dev/null 2>&1; then
    fail "dispatcher accepted inconsistent ${semantic_case} manifest semantics"
  fi
  if (
    NODE_HOME="${TEST_DIR}/${semantic_dir}"
    # shellcheck source=/dev/null
    . "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
    deployment_branch_exists() { return 0; }
    deployment_set_branch "_alpha"
  ) >/dev/null 2>&1; then
    fail "runtime branch update accepted inconsistent ${semantic_case} manifest semantics"
  fi
done

# A deployment made before Amaru block production has forging=false in its
# manifest. A later guild-deploy.sh run and the runtime branch update accept
# both values.
for amaru_forging in false true; do
  amaru_forging_dir="amaru_forging_${amaru_forging}"
  mkdir -p "${TEST_DIR}/${amaru_forging_dir}"
  jq --arg service "${amaru_forging_dir}" --argjson forging "${amaru_forging}" '
    .serviceName = $service |
    .implementation = "amaru" |
    .metricsProvider = "otel" |
    .capabilities.n2c = false |
    .capabilities.localCli = false |
    .capabilities.forging = $forging
  ' "${TEST_DIR}/existing/.deployment.json" \
    > "${TEST_DIR}/${amaru_forging_dir}/.deployment.json"
  (
    unset CNODE_NAME CNODE_PATH NETWORK BRANCH G_ACCOUNT
    NODE_IMPLEMENTATION="amaru"
    NODE_PARENT="${TEST_DIR}"
    NODE_NAME="amaru-forging-${amaru_forging}"
    NETWORK_EXPLICIT="N"
    NETWORK_PRESET="N"
    BRANCH_EXPLICIT="N"
    BRANCH_PRESET="N"
    G_ACCOUNT_PRESET="N"
    SUDO="N"
    dispatcher_set_defaults
    assert_eq "${NETWORK}" "preview"
    assert_eq "${BRANCH}" "alpha"
  ) || fail "dispatcher rejected an Amaru manifest with forging=${amaru_forging}"
  (
    NODE_HOME="${TEST_DIR}/${amaru_forging_dir}"
    # shellcheck source=/dev/null
    . "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
    deployment_branch_exists() { return 0; }
    deployment_set_branch "_alpha"
  ) >/dev/null 2>&1 ||
    fail "runtime branch update rejected an Amaru manifest with forging=${amaru_forging}"
done

mkdir -p "${TEST_DIR}/partial_dingo/scripts/adapters"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'NODE_ADAPTER_IMPLEMENTATION="dingo"' \
  > "${TEST_DIR}/partial_dingo/scripts/adapters/dingo.adapter"
(
  unset CNODE_NAME CNODE_PATH NETWORK BRANCH
  NODE_IMPLEMENTATION="dingo"
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="partial-dingo"
  NETWORK="preprod"
  NETWORK_EXPLICIT="Y"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
  assert_eq "${NODE_HOME}" "${TEST_DIR}/partial_dingo"
)

mkdir -p "${TEST_DIR}/legacy_network_conflict/files"
printf '%s\n' '{}' > "${TEST_DIR}/legacy_network_conflict/files/config.json"
printf '%s\n' '{"networkMagic": 2}' \
  > "${TEST_DIR}/legacy_network_conflict/files/shelley-genesis.json"
if (
  unset CNODE_NAME CNODE_PATH BRANCH
  NODE_IMPLEMENTATION="cnode"
  NODE_PARENT="${TEST_DIR}"
  NODE_NAME="legacy-network-conflict"
  NETWORK="mainnet"
  NETWORK_EXPLICIT="N"
  NETWORK_PRESET="Y"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  SUDO="N"
  dispatcher_set_defaults
) >/dev/null 2>&1; then
  fail "legacy target accepted a preset network conflicting with genesis"
fi

mkdir -p "${TEST_DIR}/interrupted/scripts"
printf 'legacy-branch\n' > "${TEST_DIR}/interrupted/scripts/.env_branch"
(
  unset PROFILE_METRICS_PROVIDER
  PROFILE_TARGET_NODE_VERSION='v-target'
  installed_version=$'version "quoted"\\path\nnext'
  dispatcher_detect_node_version() {
    printf '%s' "${installed_version}"
  }
  NODE_IMPLEMENTATION="amaru"
  NODE_HOME="${TEST_DIR}/interrupted"
  NODE_SERVICE="interrupted"
  NETWORK="preview"
  BRANCH="alpha"
  G_ACCOUNT="cardano-community"
  GUILD_SOURCE_REVISION="0123456789abcdef0123456789abcdef01234567"
  DEPLOYMENT_FILE="${NODE_HOME}/.deployment.json"
  dispatcher_mark_in_progress
  assert_eq "$(jq -r '.deploymentStatus' "${DEPLOYMENT_FILE}")" "deploying"
  assert_eq "$(jq -r '.implementation' "${DEPLOYMENT_FILE}")" "amaru"
  assert_eq "$(jq -r '.nodeVersion' "${DEPLOYMENT_FILE}")" "${installed_version}"
  assert_eq "$(jq -r '.targetNodeVersion' "${DEPLOYMENT_FILE}")" "${PROFILE_TARGET_NODE_VERSION}"
  assert_eq "$(jq -r '.sourceRevision' "${DEPLOYMENT_FILE}")" "${GUILD_SOURCE_REVISION}"
  [[ -f "${NODE_HOME}/scripts/.env_branch" ]] ||
    fail "legacy branch sidecar was archived before deployment completed"
  dispatcher_write_manifest deployed
  assert_eq "$(jq -r '.deploymentStatus' "${DEPLOYMENT_FILE}")" "deployed"
  [[ ! -f "${NODE_HOME}/scripts/.env_branch" ]] ||
    fail "legacy branch sidecar was not archived after deployment"
  find "${NODE_HOME}/scripts/archive" -name '.env_branch_migrated_*' -print -quit |
    grep -q . || fail "archived legacy branch sidecar was not found"
)

mkdir -p "${TEST_DIR}/archive-failure/scripts"
printf 'legacy-branch\n' > "${TEST_DIR}/archive-failure/scripts/.env_branch"
(
  NODE_IMPLEMENTATION="cnode"
  NODE_HOME="${TEST_DIR}/archive-failure"
  NODE_SERVICE="archive_failure"
  NETWORK="mainnet"
  BRANCH="master"
  G_ACCOUNT="cardano-community"
  DEPLOYMENT_FILE="${NODE_HOME}/.deployment.json"
  dispatcher_mark_in_progress
  if (
    mv() {
      if [[ "$*" == *"/scripts/.env_branch"* ]]; then
        return 1
      fi
      command mv "$@"
    }
    dispatcher_write_manifest deployed
  ) >/dev/null 2>&1; then
    fail "final manifest commit succeeded after legacy branch archival failed"
  fi
  assert_eq "$(jq -r '.deploymentStatus' "${DEPLOYMENT_FILE}")" "deploying"
  [[ -f "${NODE_HOME}/scripts/.env_branch" ]] ||
    fail "failed legacy branch archival removed the source sidecar"
  if find "${NODE_HOME}" -maxdepth 1 -name '.deployment.json.tmp.*' -print -quit |
    grep -q .; then
    fail "failed legacy branch archival left a staged manifest"
  fi
)

mkdir -p "${TEST_DIR}/existing-update"
printf '%s\n' \
  '{' \
  '  "schemaVersion": 1,' \
  '  "deploymentStatus": "deployed",' \
  '  "implementation": "cnode",' \
  '  "network": "mainnet",' \
  '  "branch": "master"' \
  '}' > "${TEST_DIR}/existing-update/.deployment.json"
(
  unset PROFILE_TARGET_NODE_VERSION PROFILE_METRICS_PROVIDER
  NODE_IMPLEMENTATION="cnode"
  NODE_HOME="${TEST_DIR}/existing-update"
  NODE_SERVICE="existing-update"
  NETWORK="mainnet"
  BRANCH="alpha"
  G_ACCOUNT="cardano-community"
  DEPLOYMENT_FILE="${NODE_HOME}/.deployment.json"
  dispatcher_mark_in_progress
  assert_eq "$(jq -r '.deploymentStatus' "${DEPLOYMENT_FILE}")" "deploying"
  assert_eq "$(jq -r '.branch' "${DEPLOYMENT_FILE}")" "alpha"
)

mkdir -p "${TEST_DIR}/manifest-write-failure"
if (
  NODE_IMPLEMENTATION="cnode"
  NODE_HOME="${TEST_DIR}/manifest-write-failure"
  NODE_SERVICE="write-failure"
  NETWORK="mainnet"
  BRANCH="master"
  G_ACCOUNT="cardano-community"
  DEPLOYMENT_FILE="${NODE_HOME}/.deployment.json"
  mv() { return 1; }
  dispatcher_write_manifest deployed
) >/dev/null 2>&1; then
  fail "manifest write reported success when atomic replacement failed"
fi
[[ ! -e "${TEST_DIR}/manifest-write-failure/.deployment.json" ]] ||
  fail "failed manifest replacement left a deployment manifest"
if find "${TEST_DIR}/manifest-write-failure" -name '.deployment.json.tmp.*' -print -quit |
  grep -q .; then
  fail "failed manifest replacement left a temporary file"
fi

if (
  failing_profile() {
    mkdir -p "${NODE_HOME}"
    dispatcher_mark_in_progress
    return 1
  }
  dispatcher_load_profile() {
    PROFILE_ENTRYPOINT="failing_profile"
  }
  dispatcher_adopt_snapshot() {
    GIT_SOURCE_ROOT="${REPO_ROOT}"
    GUILD_SOURCE_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  }
  unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH
  SUDO="N"
  GUILD_DEPLOY_SNAPSHOT_STAGE="ready"
  GUILD_DEPLOY_SOURCE_ACCOUNT="cardano-community"
  GUILD_DEPLOY_SOURCE_BRANCH="master"
  GUILD_DEPLOY_SOURCE_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  GUILD_DEPLOY_TARGET_PATH="$(dispatcher_canonical_target_path "${TEST_DIR}/failed_profile")"
  GUILD_DEPLOY_TARGET_STATE_TOKEN="absent"
  guild_deploy_main \
    -i dingo \
    -n preprod \
    -p "${TEST_DIR}" \
    -t failed-profile
) >/dev/null 2>&1; then
  fail "dispatcher reported success after a deployment profile failed"
fi
assert_eq \
  "$(jq -r '.deploymentStatus' "${TEST_DIR}/failed_profile/.deployment.json")" \
  "deploying"

# A component that fails after the scripts and configuration are installed
# must not keep the node from starting.
if (
  failing_component_profile() {
    mkdir -p "${NODE_HOME}"
    dispatcher_mark_in_progress
    dispatcher_mark_payload_ready
    return 1
  }
  dispatcher_load_profile() {
    PROFILE_ENTRYPOINT="failing_component_profile"
  }
  dispatcher_adopt_snapshot() {
    GIT_SOURCE_ROOT="${REPO_ROOT}"
    GUILD_SOURCE_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  }
  unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH
  SUDO="N"
  GUILD_DEPLOY_SNAPSHOT_STAGE="ready"
  GUILD_DEPLOY_SOURCE_ACCOUNT="cardano-community"
  GUILD_DEPLOY_SOURCE_BRANCH="master"
  GUILD_DEPLOY_SOURCE_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  GUILD_DEPLOY_TARGET_PATH="$(dispatcher_canonical_target_path "${TEST_DIR}/failed_component")"
  GUILD_DEPLOY_TARGET_STATE_TOKEN="absent"
  guild_deploy_main \
    -i dingo \
    -n preprod \
    -p "${TEST_DIR}" \
    -t failed-component
) >/dev/null 2>&1; then
  fail "dispatcher reported success after a component install failed"
fi
assert_eq \
  "$(jq -r '.deploymentStatus' "${TEST_DIR}/failed_component/.deployment.json")" \
  "deployed"

source_helper_root="${TEST_DIR}/source-helper"
mkdir -p "${source_helper_root}/safe"
printf 'snapshot payload\n' > "${source_helper_root}/safe/payload"
ln -s payload "${source_helper_root}/safe/payload-link"
ln -s safe "${source_helper_root}/safe-link"
(
  GIT_SOURCE_ROOT="${source_helper_root}"
  dispatcher_source_copy "safe/payload" "${TEST_DIR}/source-copy"
)
assert_eq "$(cat "${TEST_DIR}/source-copy")" "snapshot payload"
for unsafe_path in \
  "/etc/passwd" \
  "../source-helper/safe/payload" \
  "safe/../safe/payload" \
  "safe/payload-link" \
  "safe-link/payload" \
  "safe/missing"; do
  if (
    GIT_SOURCE_ROOT="${source_helper_root}"
    dispatcher_source_copy "${unsafe_path}" "${TEST_DIR}/unsafe-copy"
  ) >/dev/null 2>&1; then
    fail "snapshot source helper accepted unsafe path: ${unsafe_path}"
  fi
done

install_root="${TEST_DIR}/dispatcher-install"
mkdir -p "${install_root}/scripts/archive"
awk '
  /^#CURL_TIMEOUT=60/ {
    print "CURL_TIMEOUT=17                     # operator customization"
    next
  }
  { print }
  /^# Do NOT modify code below/ {
    print "# stale-runtime-marker"
  }
' "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" \
  > "${install_root}/scripts/guild-deploy.sh"
chmod 0755 "${install_root}/scripts/guild-deploy.sh"
(
  NODE_HOME="${install_root}"
  GIT_SOURCE_ROOT="${REPO_ROOT}"
  dispatcher_install_self
) >/dev/null
grep -q '^CURL_TIMEOUT=17 .*operator customization$' \
  "${install_root}/scripts/guild-deploy.sh" ||
  fail "dispatcher install did not preserve the operator user-variable header"
if grep -q '^# stale-runtime-marker$' "${install_root}/scripts/guild-deploy.sh"; then
  fail "dispatcher install retained stale runtime code"
fi
assert_eq \
  "$(find "${install_root}/scripts/archive" -type f | wc -l | tr -d '[:space:]')" \
  "1"
(
  NODE_HOME="${install_root}"
  GIT_SOURCE_ROOT="${REPO_ROOT}"
  dispatcher_install_self
) >/dev/null
assert_eq \
  "$(find "${install_root}/scripts/archive" -type f | wc -l | tr -d '[:space:]')" \
  "1"

atomic_root="${TEST_DIR}/dispatcher-atomic-failure"
mkdir -p "${atomic_root}/scripts/archive"
cp "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" \
  "${atomic_root}/scripts/guild-deploy.sh"
printf '\n# stale-runtime-marker\n' >> "${atomic_root}/scripts/guild-deploy.sh"
chmod 0755 "${atomic_root}/scripts/guild-deploy.sh"
atomic_checksum="$(sha256sum "${atomic_root}/scripts/guild-deploy.sh" | awk '{print $1}')"
if (
  NODE_HOME="${atomic_root}"
  GIT_SOURCE_ROOT="${REPO_ROOT}"
  mv() { return 1; }
  dispatcher_install_self
) >/dev/null 2>&1; then
  fail "dispatcher install ignored an atomic replacement failure"
fi
assert_eq \
  "$(sha256sum "${atomic_root}/scripts/guild-deploy.sh" | awk '{print $1}')" \
  "${atomic_checksum}"
if find "${atomic_root}/scripts" -name '.guild-deploy.sh.install.*' -print -quit |
  grep -q .; then
  fail "failed dispatcher install left a staging file"
fi

invalid_profile_root="${TEST_DIR}/invalid-profile-source"
mkdir -p "${invalid_profile_root}/scripts/dingo-helper-scripts"
printf 'if then\n' \
  > "${invalid_profile_root}/scripts/dingo-helper-scripts/deploy-dingo.sh"
if (
  GIT_SOURCE_ROOT="${invalid_profile_root}"
  NODE_IMPLEMENTATION="dingo"
  curl() { fail "profile loading attempted network access: $*"; }
  dispatcher_load_profile
) >/dev/null 2>&1; then
  fail "dispatcher sourced a deployment profile that failed shell validation"
fi

snapshot_remote="${TEST_DIR}/snapshot-remote"
mkdir -p \
  "${snapshot_remote}/scripts/cnode-helper-scripts" \
  "${snapshot_remote}/scripts/dingo-helper-scripts"
git -C "${snapshot_remote}" init -q
git -C "${snapshot_remote}" symbolic-ref HEAD refs/heads/master
git -C "${snapshot_remote}" config user.name "Guild Operators Test"
git -C "${snapshot_remote}" config user.email "guild-test@example.invalid"
printf 'fixture license\n' > "${snapshot_remote}/LICENSE"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'NODE_PARENT="/remote/header/must-not-win"' \
  'SUDO="Y"' \
  '# Do NOT modify code below' \
  'GUILD_DEPLOY_SNAPSHOT_CAPABLE="Y"' \
  '{' \
  '  printf "stage=%s\\n" "${GUILD_DEPLOY_SNAPSHOT_STAGE:-}"' \
  '  printf "account=%s\\n" "${GUILD_DEPLOY_SOURCE_ACCOUNT:-}"' \
  '  printf "branch=%s\\n" "${GUILD_DEPLOY_SOURCE_BRANCH:-}"' \
  '  printf "expected_revision=%s\\n" "${GUILD_DEPLOY_SOURCE_REVISION:-}"' \
  '  printf "revision=%s\\n" "${GUILD_SOURCE_REVISION:-}"' \
  '  printf "root=%s\\n" "${GIT_SOURCE_ROOT:-}"' \
  '  printf "node_parent=%s\\n" "${NODE_PARENT:-}"' \
  '  printf "sudo=%s\\n" "${SUDO:-}"' \
  '  printf "arg=%s\\n" "$@"' \
  '} > "${SNAPSHOT_CHILD_LOG:?}"' \
  'exit "${SNAPSHOT_CHILD_STATUS:-0}"' \
  > "${snapshot_remote}/scripts/cnode-helper-scripts/guild-deploy.sh"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'deploy_dingo_profile() { :; }' \
  > "${snapshot_remote}/scripts/dingo-helper-scripts/deploy-dingo.sh"
git -C "${snapshot_remote}" add LICENSE scripts
git -C "${snapshot_remote}" commit -q -m "master snapshot"
master_revision="$(git -C "${snapshot_remote}" rev-parse HEAD)"
git -C "${snapshot_remote}" checkout -q -b feature/snapshot
printf 'feature snapshot\n' > "${snapshot_remote}/feature-marker"
git -C "${snapshot_remote}" add feature-marker
git -C "${snapshot_remote}" commit -q -m "feature snapshot"
feature_revision="$(git -C "${snapshot_remote}" rev-parse HEAD)"
git -C "${snapshot_remote}" checkout -q master
git -C "${snapshot_remote}" checkout -q -b historical-dispatcher
grep -v '^GUILD_DEPLOY_SNAPSHOT_CAPABLE="Y"$' \
  "${snapshot_remote}/scripts/cnode-helper-scripts/guild-deploy.sh" \
  > "${snapshot_remote}/scripts/cnode-helper-scripts/guild-deploy.sh.tmp"
mv \
  "${snapshot_remote}/scripts/cnode-helper-scripts/guild-deploy.sh.tmp" \
  "${snapshot_remote}/scripts/cnode-helper-scripts/guild-deploy.sh"
git -C "${snapshot_remote}" add scripts/cnode-helper-scripts/guild-deploy.sh
git -C "${snapshot_remote}" commit -q -m "historical dispatcher"
git -C "${snapshot_remote}" checkout -q master

validation_checkout="${TEST_DIR}/snapshot-validation"
git clone -q --branch master "${snapshot_remote}" "${validation_checkout}"
(
  NODE_IMPLEMENTATION="dingo"
  GIT_SOURCE_ROOT="${validation_checkout}"
  dispatcher_validate_snapshot "${validation_checkout}"
) >/dev/null
printf 'untracked payload\n' > "${validation_checkout}/untracked-payload"
if (
  GIT_SOURCE_ROOT="${validation_checkout}"
  dispatcher_source_path untracked-payload
) >/dev/null 2>&1; then
  fail "snapshot source helper accepted an untracked payload"
fi
printf 'dirty tracked payload\n' >> "${validation_checkout}/LICENSE"
if (
  NODE_IMPLEMENTATION="dingo"
  GIT_SOURCE_ROOT="${validation_checkout}"
  dispatcher_validate_snapshot "${validation_checkout}"
) >/dev/null 2>&1; then
  fail "snapshot validation accepted modified tracked payloads"
fi

configure_local_git_remote() {
  local local_repository="$1"
  GIT_CONFIG_COUNT=1
  GIT_CONFIG_KEY_0="url.file://${local_repository}.insteadOf"
  GIT_CONFIG_VALUE_0="https://github.com/fixture-account/guild-operators.git"
  export GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
}

GUILD_DEPLOY_USER_HEADER="$(
  dispatcher_extract_user_header \
    "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh"
)"

snapshot_child_log="${TEST_DIR}/snapshot-child.log"
(
  trap cleanup_dispatcher EXIT
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  BRANCH="feature/snapshot"
  REPO_RAW="https://raw.invalid/fixture-account/guild-operators"
  URL_RAW="${REPO_RAW}/${BRANCH}"
  NODE_IMPLEMENTATION="dingo"
  NODE_PARENT="${TEST_DIR}/expected-parent"
  SUDO="N"
  export NODE_PARENT SUDO
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${snapshot_child_log}"
  export SNAPSHOT_CHILD_LOG
  dispatcher_prepare_snapshot -i dingo -n preprod -b feature/snapshot
) >/dev/null
grep -q '^stage=ready$' "${snapshot_child_log}" ||
  fail "snapshot child did not receive the ready stage"
grep -q '^account=fixture-account$' "${snapshot_child_log}" ||
  fail "snapshot child did not receive the resolved repository account"
grep -q '^branch=feature/snapshot$' "${snapshot_child_log}" ||
  fail "snapshot child did not receive the selected branch"
grep -q "^revision=${feature_revision}$" "${snapshot_child_log}" ||
  fail "snapshot child did not receive the selected commit"
grep -q "^expected_revision=${feature_revision}$" "${snapshot_child_log}" ||
  fail "snapshot child did not receive the expected source revision"
grep -q "^node_parent=${TEST_DIR}/expected-parent$" "${snapshot_child_log}" ||
  fail "snapshot dispatcher allowed its remote user header to replace local settings"
grep -q '^sudo=N$' "${snapshot_child_log}" ||
  fail "snapshot dispatcher did not preserve the local sudo setting"
assert_eq "$(grep -c '^arg=' "${snapshot_child_log}")" "6"
snapshot_checkout="$(sed -n 's/^root=//p' "${snapshot_child_log}")"
[[ ! -e "${snapshot_checkout%/repository}" ]] ||
  fail "successful snapshot deployment left its temporary checkout"

# Run from memory, as with bash <(curl ...): the caller has no file to give
# the user variables from. The deployment's own copy gives them when there is
# one, else the branch's guild-deploy.sh does.
memory_home="${TEST_DIR}/memory-parent/memnode"
memory_child_log="${TEST_DIR}/snapshot-memory.log"
memory_snapshot() {
  (
    trap cleanup_dispatcher EXIT
    TMPDIR="${TEST_DIR}"
    G_ACCOUNT="fixture-account"
    BRANCH="feature/snapshot"
    REPO_RAW="https://raw.invalid/fixture-account/guild-operators"
    URL_RAW="${REPO_RAW}/${BRANCH}"
    NODE_IMPLEMENTATION="dingo"
    NODE_HOME="${memory_home}"
    GUILD_DEPLOY_USER_HEADER=""
    configure_local_git_remote "${snapshot_remote}"
    SNAPSHOT_CHILD_LOG="${memory_child_log}"
    export SNAPSHOT_CHILD_LOG
    dispatcher_prepare_snapshot -i dingo -n preprod -b feature/snapshot
  ) >/dev/null
}
memory_snapshot
grep -q '^node_parent=/remote/header/must-not-win$' "${memory_child_log}" ||
  fail "run from memory without a deployment, the branch's user header was not used"
mkdir -p "${memory_home}/scripts"
printf '%s\n' '#!/usr/bin/env bash' 'NODE_PARENT="/installed/header"' 'SUDO="N"' \
  '# Do NOT modify code below' 'true' > "${memory_home}/scripts/guild-deploy.sh"
memory_snapshot
grep -q '^node_parent=/installed/header$' "${memory_child_log}" ||
  fail "run from memory, the deployment's own user header was not used"
grep -q '^sudo=N$' "${memory_child_log}" ||
  fail "run from memory, the deployment's own sudo setting was not used"

# The whole start, as bash <(curl ...) runs it: the script is not a file. It
# reaches the snapshot's dispatcher, and points at the deployment's own copy.
# The target looks like an incomplete Dingo deployment, which the start accepts.
touch "${memory_home}/scripts/dingo.sh" "${memory_home}/scripts/dingo.env"
rm -f "${memory_child_log}"
memory_output="$(
  TMPDIR="${TEST_DIR}"
  SUDO="N"
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${memory_child_log}"
  export TMPDIR SUDO SNAPSHOT_CHILD_LOG
  bash <(cat "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh") \
    -g fixture-account -i dingo -n preprod -b feature/snapshot \
    -p "${TEST_DIR}/memory-parent" -t memnode 2>&1
)" || fail "guild-deploy.sh run from memory failed: ${memory_output}"
grep -q '^stage=ready$' "${memory_child_log}" ||
  fail "guild-deploy.sh run from memory did not reach the snapshot dispatcher: ${memory_output}"
grep -q '^node_parent=/installed/header$' "${memory_child_log}" ||
  fail "guild-deploy.sh run from memory did not keep the deployment's user header"
grep -qF "This deployment has its own guild-deploy.sh: ${memory_home}/scripts/guild-deploy.sh" <<< "${memory_output}" ||
  fail "a copy other than the deployment's own did not point at it: ${memory_output}"
memory_output="$(
  TMPDIR="${TEST_DIR}"
  SUDO="N"
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${memory_child_log}"
  export TMPDIR SUDO SNAPSHOT_CHILD_LOG
  cp "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" "${memory_home}/scripts/guild-deploy.sh"
  bash "${memory_home}/scripts/guild-deploy.sh" -g fixture-account -i dingo -n preprod -b feature/snapshot \
    -p "${TEST_DIR}/memory-parent" -t memnode 2>&1
)" || fail "the deployment's own guild-deploy.sh failed: ${memory_output}"
grep -qF "This deployment has its own guild-deploy.sh" <<< "${memory_output}" &&
  fail "the deployment's own copy pointed at itself"

fallback_child_log="${TEST_DIR}/snapshot-fallback.log"
(
  trap cleanup_dispatcher EXIT
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  BRANCH="missing-branch"
  REPO_RAW="https://raw.invalid/fixture-account/guild-operators"
  URL_RAW="${REPO_RAW}/${BRANCH}"
  NODE_IMPLEMENTATION="dingo"
  GUILD_DEPLOY_STRICT_REF="N"
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${fallback_child_log}"
  export SNAPSHOT_CHILD_LOG
  dispatcher_prepare_snapshot -i dingo -n preprod -b missing-branch
) >/dev/null 2>&1
grep -q '^branch=master$' "${fallback_child_log}" ||
  fail "missing snapshot branch did not fall back to master"
grep -q "^revision=${master_revision}$" "${fallback_child_log}" ||
  fail "fallback snapshot did not use the master commit"

strict_ref_child_log="${TEST_DIR}/snapshot-strict-ref.log"
strict_ref_error_log="${TEST_DIR}/snapshot-strict-ref.err"
if (
  trap cleanup_dispatcher EXIT
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  BRANCH="missing-strict-ref"
  REPO_RAW="https://raw.invalid/fixture-account/guild-operators"
  URL_RAW="${REPO_RAW}/${BRANCH}"
  NODE_IMPLEMENTATION="dingo"
  GUILD_DEPLOY_STRICT_REF="Y"
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${strict_ref_child_log}"
  export SNAPSHOT_CHILD_LOG
  dispatcher_prepare_snapshot -i dingo -n preprod -b missing-strict-ref
) >/dev/null 2>"${strict_ref_error_log}"; then
  fail "strict ref selection fell back to master for a missing ref"
fi
grep -q "strict ref selection prevents fallback to master" \
  "${strict_ref_error_log}" ||
  fail "strict missing-ref failure did not explain that fallback was prevented"
[[ ! -e "${strict_ref_child_log}" ]] ||
  fail "strict missing-ref failure executed a snapshot dispatcher"

historical_child_log="${TEST_DIR}/snapshot-historical.log"
historical_error_log="${TEST_DIR}/snapshot-historical.err"
if (
  trap cleanup_dispatcher EXIT
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  BRANCH="historical-dispatcher"
  NODE_IMPLEMENTATION="dingo"
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${historical_child_log}"
  export SNAPSHOT_CHILD_LOG
  dispatcher_prepare_snapshot -i dingo -n preprod -b historical-dispatcher
) >/dev/null 2>"${historical_error_log}"; then
  fail "snapshot bootstrap executed a historical raw-download dispatcher"
fi
grep -q 'predates snapshot deployment' "${historical_error_log}" ||
  fail "historical dispatcher failure did not explain the compatibility boundary"
[[ ! -e "${historical_child_log}" ]] ||
  fail "historical dispatcher was executed before compatibility validation"

transient_error_log="${TEST_DIR}/snapshot-transient.err"
if (
  trap cleanup_dispatcher EXIT
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  BRANCH="feature/snapshot"
  NODE_IMPLEMENTATION="dingo"
  configure_local_git_remote "${snapshot_remote}"
  dispatcher_clone_snapshot() { return 1; }
  dispatcher_prepare_snapshot -i dingo -n preprod -b feature/snapshot
) >/dev/null 2>"${transient_error_log}"; then
  fail "snapshot bootstrap fell back to master after an existing ref failed to clone"
fi
grep -q 'although the remote ref exists' "${transient_error_log}" ||
  fail "existing-ref clone failure was misclassified as a missing branch"

if (
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  configure_local_git_remote "${TEST_DIR}/missing-repository"
  SUDO="N"
  guild_deploy_main \
    -i dingo \
    -n preprod \
    -p "${TEST_DIR}" \
    -t clone-failure-target \
    -b master
) >/dev/null 2>&1; then
  fail "dispatcher accepted an unavailable master snapshot"
fi
[[ ! -e "${TEST_DIR}/clone_failure_target" ]] ||
  fail "source clone failure changed the deployment target"

stale_target_profile_called="${TEST_DIR}/stale-target-profile-called"
if (
  dispatcher_load_profile() {
    touch "${stale_target_profile_called}"
  }
  unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH G_ACCOUNT
  SUDO="N"
  GUILD_DEPLOY_SNAPSHOT_STAGE="ready"
  GUILD_DEPLOY_SOURCE_ACCOUNT="cardano-community"
  GUILD_DEPLOY_SOURCE_BRANCH="master"
  GUILD_DEPLOY_SOURCE_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  GUILD_DEPLOY_TARGET_PATH="$(dispatcher_canonical_target_path "${TEST_DIR}/different-target")"
  GUILD_DEPLOY_TARGET_STATE_TOKEN="absent"
  guild_deploy_main \
    -i dingo \
    -n preprod \
    -p "${TEST_DIR}" \
    -t stale-target
) >/dev/null 2>&1; then
  fail "snapshot child accepted a different target path than the bootstrap"
fi
[[ ! -e "${stale_target_profile_called}" ]] ||
  fail "snapshot child loaded a profile before checking its target path"

if (
  stale_target_profile() {
    touch "${stale_target_profile_called}"
  }
  dispatcher_load_profile() {
    PROFILE_ENTRYPOINT="stale_target_profile"
  }
  unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH G_ACCOUNT
  SUDO="N"
  GUILD_DEPLOY_SNAPSHOT_STAGE="ready"
  GUILD_DEPLOY_SOURCE_ACCOUNT="cardano-community"
  GUILD_DEPLOY_SOURCE_BRANCH="master"
  GUILD_DEPLOY_SOURCE_REVISION="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
  GUILD_DEPLOY_TARGET_PATH="$(dispatcher_canonical_target_path "${TEST_DIR}/stale_target")"
  GUILD_DEPLOY_TARGET_STATE_TOKEN="file:1-1"
  guild_deploy_main \
    -i dingo \
    -n preprod \
    -p "${TEST_DIR}" \
    -t stale-target
) >/dev/null 2>&1; then
  fail "snapshot child accepted a deployment target changed during checkout"
fi
[[ ! -e "${stale_target_profile_called}" ]] ||
  fail "snapshot child loaded a profile before checking target state"

full_snapshot_remote="${TEST_DIR}/full-snapshot-remote"
mkdir -p \
  "${full_snapshot_remote}/scripts/cnode-helper-scripts" \
  "${full_snapshot_remote}/scripts/dingo-helper-scripts"
git -C "${full_snapshot_remote}" init -q
git -C "${full_snapshot_remote}" symbolic-ref HEAD refs/heads/master
git -C "${full_snapshot_remote}" config user.name "Guild Operators Test"
git -C "${full_snapshot_remote}" config user.email "guild-test@example.invalid"
printf 'fixture license\n' > "${full_snapshot_remote}/LICENSE"
cp "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" \
  "${full_snapshot_remote}/scripts/cnode-helper-scripts/guild-deploy.sh"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'deploy_dingo_profile() {' \
  '  mkdir -p "${NODE_HOME}/scripts/archive"' \
  '  PROFILE_TARGET_NODE_VERSION="fixture"' \
  '  dispatcher_mark_in_progress' \
  '}' \
  > "${full_snapshot_remote}/scripts/dingo-helper-scripts/deploy-dingo.sh"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  'deploy_cnode_profile() { mkdir -p "${NODE_HOME}/files"; }' \
  > "${full_snapshot_remote}/scripts/cnode-helper-scripts/deploy-cnode.sh"
git -C "${full_snapshot_remote}" add LICENSE scripts
git -C "${full_snapshot_remote}" commit -q -m "full dispatcher snapshot"
full_snapshot_revision="$(git -C "${full_snapshot_remote}" rev-parse HEAD)"
(
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  configure_local_git_remote "${full_snapshot_remote}"
  SUDO="N"
  guild_deploy_main \
    -i dingo \
    -n preprod \
    -p "${TEST_DIR}" \
    -t snapshot-e2e \
    -b master
) >/dev/null
full_snapshot_target="${TEST_DIR}/snapshot_e2e"
[[ -x "${full_snapshot_target}/scripts/guild-deploy.sh" ]] ||
  fail "snapshot deployment did not install its dispatcher"
assert_eq \
  "$(jq -r '.deploymentStatus' "${full_snapshot_target}/.deployment.json")" \
  "deployed"
assert_eq \
  "$(jq -r '.sourceRevision' "${full_snapshot_target}/.deployment.json")" \
  "${full_snapshot_revision}"
if find "${TEST_DIR}" -maxdepth 1 -type d -name 'guild-operators-source.*' \
  -print -quit | grep -q .; then
  fail "end-to-end snapshot deployment left a temporary checkout"
fi

# Each implementation takes the networks it has configuration for, and no other.
for network_config in "${REPO_ROOT}"/files/configs/{cnode,dingo,amaru}/*/; do
  network="$(basename "${network_config}")"
  implementation="$(basename "$(dirname "${network_config}")")"
  dispatcher_network_supported "${implementation}" "${network}" ||
    fail "${implementation} has configuration for ${network}, but refuses to deploy it"
done
# "prepord" is a deliberate typing error of preprod; "cnode:" has no network name.
for unknown_network in cnode:guild cnode:prepord cnode: dingo:guild cnode:dijkstra cnode:musashi dingo:dijkstra dingo:musashi amaru:dijkstra; do
  if dispatcher_network_supported "${unknown_network%%:*}" "${unknown_network#*:}"; then
    fail "${unknown_network%%:*} accepts the unknown network '${unknown_network#*:}'"
  fi
done

# An unknown network, such as the retired guild network, is refused before
# anything changes: no profile runs and there is no target folder.
unknown_network_log="${TEST_DIR}/unknown-network.log"
if (
  unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH G_ACCOUNT
  TMPDIR="${TEST_DIR}"
  SUDO="N"
  export TMPDIR SUDO
  configure_local_git_remote "${full_snapshot_remote}"
  bash "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" \
    -g fixture-account -n guild -p "${TEST_DIR}" -t unknown-network -s pd -b master
) > "${unknown_network_log}" 2>&1; then
  fail "guild-deploy.sh accepted the retired guild network"
fi
grep -qF "Unknown network 'guild' for cnode." "${unknown_network_log}" ||
  fail "guild-deploy.sh did not say that the network is unknown: $(< "${unknown_network_log}")"
[[ ! -e "${TEST_DIR}/unknown_network" ]] ||
  fail "guild-deploy.sh changed the target before it refused the unknown network"

# The testnets that are no longer supported are refused by name, and an existing
# deployment on one of them stays exactly as it is.
target_state() { (cd "$1" && find . -type f -exec cksum {} + | LC_ALL=C sort); }
refuses_removed_testnet() { # $1 = network, $2 = target name, then more arguments
  local network="$1" target="$2" log="${TEST_DIR}/removed-testnet.log" before=""
  shift 2
  [[ ! -d "${TEST_DIR}/${target}" ]] || before="$(target_state "${TEST_DIR}/${target}")"
  if (
    unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH G_ACCOUNT
    TMPDIR="${TEST_DIR}"
    SUDO="N"
    export TMPDIR SUDO
    configure_local_git_remote "${full_snapshot_remote}"
    bash "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" \
      -g fixture-account -p "${TEST_DIR}" -t "${target}" -b master "$@"
  ) > "${log}" 2>&1; then
    fail "guild-deploy.sh accepted ${network} for ${target}"
  fi
  grep -qF "The ${network} testnet is no longer supported. Nothing was changed" "${log}" ||
    fail "guild-deploy.sh did not say that ${network} is no longer supported: $(< "${log}")"
  if [[ -n "${before}" ]]; then
    [[ "$(target_state "${TEST_DIR}/${target}")" == "${before}" ]] || fail "guild-deploy.sh changed the ${network} deployment it refused"
  else
    [[ ! -e "${TEST_DIR}/${target}" ]] || fail "guild-deploy.sh made a target for ${network}"
  fi
}
for removed in dijkstra:6 musashi:164; do
  network="${removed%%:*}"
  refuses_removed_testnet "${network}" "new_${network}" -n "${network}" -s pd
  for implementation in cnode dingo; do
    # A deployment with a manifest, refreshed with and without its network.
    target="${implementation}_${network}"
    mkdir -p "${TEST_DIR}/${target}/files" "${TEST_DIR}/${target}/scripts"
    jq --arg network "${network}" --arg service "${target}" --arg implementation "${implementation}" \
      '.network = $network | .serviceName = $service | .implementation = $implementation' \
      "${full_snapshot_target}/.deployment.json" > "${TEST_DIR}/${target}/.deployment.json"
    printf '# kept\n' > "${TEST_DIR}/${target}/scripts/env"
    refuses_removed_testnet "${network}" "${target}" -i "${implementation}"
    refuses_removed_testnet "${network}" "${target}" -i "${implementation}" -n "${network}" -s f
    # Another network does not take the deployment over.
    if (
      unset NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NETWORK BRANCH G_ACCOUNT
      SUDO="N"; export SUDO
      configure_local_git_remote "${full_snapshot_remote}"
      bash "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh" \
        -g fixture-account -p "${TEST_DIR}" -t "${target}" -b master -i "${implementation}" -n preview
    ) >/dev/null 2>&1; then
      fail "guild-deploy.sh moved the ${network} deployment to preview"
    fi
    [[ "$(jq -r '.network' "${TEST_DIR}/${target}/.deployment.json")" == "${network}" ]] ||
      fail "guild-deploy.sh changed the network of the ${network} deployment"
  done
  # A deployment without a manifest is recognised by its genesis.
  target="legacy_${network}"
  mkdir -p "${TEST_DIR}/${target}/files" "${TEST_DIR}/${target}/scripts"
  printf '{"networkMagic": %s}\n' "${removed#*:}" > "${TEST_DIR}/${target}/files/shelley-genesis.json"
  printf '{}\n' > "${TEST_DIR}/${target}/files/config.json"
  refuses_removed_testnet "${network}" "${target}"
done

installed_target="$(cd "${full_snapshot_target}" && pwd)"
installed_dispatcher="${installed_target}/scripts/guild-deploy.sh"
unmanaged_dispatcher="${TEST_DIR}/unmanaged/scripts/guild-deploy.sh"
mkdir -p "$(dirname "${unmanaged_dispatcher}")"
cp "${installed_dispatcher}" "${unmanaged_dispatcher}"

# Prints the target inputs that reach dispatcher_set_defaults, before the
# regular /opt/cardano/<implementation> defaults are applied.
installed_target_selection() (
  local dispatcher="$1"
  local preset="$2"
  shift 2
  dispatcher_set_defaults() {
    printf '%s|%s|%s\n' \
      "${NODE_PARENT:-}" "${NODE_NAME:-}" "${NODE_IMPLEMENTATION:-}"
    exit 0
  }
  unset NODE_IMPLEMENTATION CNODE_IMPLEMENTATION
  unset NODE_PARENT NODE_NAME CNODE_PATH CNODE_NAME
  [[ -z "${preset}" ]] || export "${preset?}"
  DISPATCHER_DIR="$(dirname "${dispatcher}")"
  DISPATCHER_SCRIPT_PATH="${dispatcher}"
  guild_deploy_main "$@" | tail -n 1
)

installed_selection="$(dirname "${installed_target}")|snapshot_e2e|dingo"
assert_eq \
  "$(installed_target_selection "${installed_dispatcher}" "")" \
  "${installed_selection}"
assert_eq \
  "$(installed_target_selection "${installed_dispatcher}" "" -i dingo)" \
  "${installed_selection}"
assert_eq \
  "$(installed_target_selection "${installed_dispatcher}" "" -t override-target)" \
  "|override-target|"
assert_eq \
  "$(installed_target_selection "${installed_dispatcher}" "" -p "${TEST_DIR}")" \
  "${TEST_DIR}||"
assert_eq \
  "$(installed_target_selection "${installed_dispatcher}" "NODE_NAME=header-target")" \
  "|header-target|"
assert_eq \
  "$(installed_target_selection "${installed_dispatcher}" "" -i cnode)" \
  "||cnode"
assert_eq \
  "$(installed_target_selection "${DISPATCHER_SCRIPT_PATH}" "")" \
  "||"
assert_eq \
  "$(installed_target_selection "${unmanaged_dispatcher}" "")" \
  "||"

installed_run_log="${TEST_DIR}/installed-dispatcher.log"
(
  unset NODE_IMPLEMENTATION CNODE_IMPLEMENTATION
  unset NODE_PARENT NODE_NAME CNODE_PATH CNODE_NAME
  unset NETWORK BRANCH G_ACCOUNT
  TMPDIR="${TEST_DIR}"
  SUDO="N"
  export TMPDIR SUDO
  configure_local_git_remote "${full_snapshot_remote}"
  bash "${installed_dispatcher}"
) > "${installed_run_log}" 2>&1 ||
  fail "installed dispatcher could not update its own deployment without -p/-t"
grep -qF "Using ${installed_target}, where this guild-deploy.sh is installed" \
  "${installed_run_log}" ||
  fail "installed dispatcher did not report its inferred target"
grep -qxF "  Target         : ${installed_target}" "${installed_run_log}" ||
  fail "installed dispatcher did not select its own deployment"
grep -qxF "  Network        : preprod" "${installed_run_log}" ||
  fail "installed dispatcher did not restore its stored network"
assert_eq \
  "$(jq -r '.deploymentStatus' "${installed_target}/.deployment.json")" \
  "deployed"

failure_child_log="${TEST_DIR}/snapshot-child-failure.log"
if (
  trap cleanup_dispatcher EXIT
  TMPDIR="${TEST_DIR}"
  G_ACCOUNT="fixture-account"
  BRANCH="feature/snapshot"
  REPO_RAW="https://raw.invalid/fixture-account/guild-operators"
  URL_RAW="${REPO_RAW}/${BRANCH}"
  NODE_IMPLEMENTATION="dingo"
  configure_local_git_remote "${snapshot_remote}"
  SNAPSHOT_CHILD_LOG="${failure_child_log}"
  SNAPSHOT_CHILD_STATUS=37
  export SNAPSHOT_CHILD_LOG SNAPSHOT_CHILD_STATUS
  dispatcher_prepare_snapshot -i dingo -n preprod
); then
  fail "snapshot dispatcher child failure was reported as success"
else
  child_status=$?
fi
assert_eq "${child_status}" "37"
failure_checkout="$(sed -n 's/^root=//p' "${failure_child_log}")"
[[ ! -e "${failure_checkout%/repository}" ]] ||
  fail "failed snapshot deployment left its temporary checkout"

printf 'guild-deploy dispatcher tests passed\n'
