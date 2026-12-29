#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091,SC2012,SC2016,SC2030,SC2031,SC2034,SC2329
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/guild-cnode-runtime.XXXXXX")"
BASE_PATH="${PATH}"

cleanup() {
  rm -rf -- "${TEST_ROOT}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local context="$3"
  [[ "${actual}" == "${expected}" ]] ||
    fail "${context}: expected '${expected}', got '${actual}'"
}

for required_command in awk bash curl find git jq sed sha256sum; do
  command -v "${required_command}" >/dev/null 2>&1 ||
    fail "required command is unavailable: ${required_command}"
done

set +u
# shellcheck source=/dev/null
. "${REPO_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh"
# The focused deployment test exercises strict Git-tracked validation against a
# committed fixture. This profile integration test runs from the working tree,
# which may legitimately contain the Phase 3 files before they are committed.
eval "$(declare -f dispatcher_validate_cntools_tree |
  sed '1s/dispatcher_validate_cntools_tree/dispatcher_validate_cntools_tree_original/')"
dispatcher_validate_cntools_tree() {
  dispatcher_validate_cntools_tree_original "$1" N
}
# shellcheck source=/dev/null
. "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library"
# shellcheck source=/dev/null
. "${REPO_ROOT}/scripts/cnode-helper-scripts/deploy-cnode.sh"
GIT_SOURCE_ROOT="${REPO_ROOT}"
export GIT_SOURCE_ROOT
set -u

(
  NETWORK="mainnet"
  GUILD_DEPLOY_PREFLIGHT_BASH_BIN="true"
  cnode_deploy_preflight_snapshot
) || fail "cnode rejected its complete Guild snapshot payload set"

if (
  NETWORK="mainnet"
  GUILD_DEPLOY_PREFLIGHT_BASH_BIN="true"
  eval "$(declare -f dispatcher_source_path |
    sed '1s/dispatcher_source_path/dispatcher_source_path_original/')"
  dispatcher_source_path() {
    if [[ "$1" == "scripts/cnode-helper-scripts/mithril.library" ]]; then
      return 1
    fi
    dispatcher_source_path_original "$@"
  }
  cnode_deploy_preflight_snapshot
) >/dev/null 2>&1; then
  fail "cnode accepted a snapshot with a missing late helper payload"
fi

run_profile_state_test() (
  set +u
  NODE_HOME="${TEST_ROOT}/profile-state"
  mkdir -p "${NODE_HOME}/files"
  S_ARGS="dx"

  # Inherited execution state must not trigger unrelated profile actions.
  CNODE_DEPLOY_INSTALL_CNCLI="Y"
  CNODE_DEPLOY_INSTALL_OGMIOS="Y"
  INSTALL_CNCLI="Y"
  INSTALL_OGMIOS="Y"
  INSTALL_CSIGNER="Y"
  cnode_deploy_init_context() { :; }

  cnode_deploy_parse_flags
  assert_eq "${CNODE_DEPLOY_INSTALL_BINARY}" "Y" "cnode binary flag"
  assert_eq "${CNODE_DEPLOY_INSTALL_SIGNER}" "Y" "cnode signer flag"
  assert_eq "${CNODE_DEPLOY_INSTALL_CNCLI}" "N" "inherited CNCLI state"
  assert_eq "${CNODE_DEPLOY_INSTALL_OGMIOS}" "N" "inherited Ogmios state"
  assert_eq "${CNODE_DEPLOY_INSTALL_BLOCKPERF}" "N" "inherited blockperf state"
  assert_eq "${CNODE_DEPLOY_FORCE_CONFIG}" "N" "inherited config state"
)

run_initial_port_seed_test() (
  local node_root="${TEST_ROOT}/initial-port"
  mkdir -p "${node_root}/scripts"
  cp "${REPO_ROOT}/scripts/common-helper-scripts/env" \
    "${node_root}/scripts/env"
  NODE_HOME="${node_root}"
  NODE_PORT=4242

  cnode_deploy_seed_initial_env_port "N"
  grep -q '^CNODE_PORT=4242$' "${node_root}/scripts/env" ||
    fail "fresh cnode environment did not receive dispatcher NODE_PORT"

  sed 's/^CNODE_PORT=.*/CNODE_PORT=7777/' \
    "${node_root}/scripts/env" > "${node_root}/scripts/env.updated"
  mv -f "${node_root}/scripts/env.updated" "${node_root}/scripts/env"
  NODE_PORT=5252
  cnode_deploy_seed_initial_env_port "Y"
  grep -q '^CNODE_PORT=7777$' "${node_root}/scripts/env" ||
    fail "existing cnode environment port was overwritten"
)

run_release_metadata_test() (
  local node_root="${TEST_ROOT}/release-metadata"
  local valid_manifest="${REPO_ROOT}/files/node-implementations/cnode/release.json"
  local invalid_manifest="${node_root}/invalid-release.json"
  local release_fixture="${valid_manifest}"
  local requested_sources="${node_root}/requested-sources"
  local NETWORK="mainnet"

  mkdir -p "${node_root}/files"
  jq '.implementation = "dingo"' "${valid_manifest}" > "${invalid_manifest}"
  NODE_HOME="${node_root}"

  # The snapshot has release.json and no overlay for this network.
  dispatcher_source_path() {
    printf '%s\n' "$1" >> "${requested_sources}"
    [[ "$1" == "files/node-implementations/cnode/release.json" ]] || return 1
    printf '%s\n' "${release_fixture}"
  }
  curl() {
    fail "cnode release metadata attempted network access: $*"
  }

  cnode_deploy_install_release_metadata
  assert_eq \
    "$(tr '\n' ' ' < "${requested_sources}")" \
    "files/node-implementations/cnode/release.json files/node-implementations/cnode/networks/${NETWORK}.json " \
    "cnode release metadata snapshot paths"
  cmp -s "${valid_manifest}" "${node_root}/files/cnode-release.json" ||
    fail "cnode release metadata was not installed atomically"
  assert_eq "${CARDANO_NODE_VERSION}" \
    "$(jq -er '.version' "${valid_manifest}")" \
    "cardano-node manifest version"
  assert_eq "${CARDANO_CLI_VERSION}" \
    "$(jq -er '.companions["cardano-cli"].version' "${valid_manifest}")" \
    "cardano-cli manifest version"
  assert_eq "${CNODE_BUILD_GHC_VERSION}" \
    "$(jq -er '.build.toolchain.ghc' "${valid_manifest}")" \
    "GHC manifest version"
  assert_eq "${CNODE_BUILD_CABAL_VERSION}" \
    "$(jq -er '.build.toolchain.cabal' "${valid_manifest}")" \
    "Cabal manifest version"
  assert_eq "${CNODE_BUILD_LIBSODIUM_REF}" \
    "$(jq -er '.build.sourceDependencies.libsodium.ref' "${valid_manifest}")" \
    "libsodium manifest ref"
  assert_eq "${CNODE_BUILD_LIBSODIUM_VERSION}" \
    "$(jq -er '.build.sourceDependencies.libsodium.version' "${valid_manifest}")" \
    "libsodium manifest version"
  assert_eq "${CNODE_BUILD_SECP256K1_REF}" \
    "$(jq -er '.build.sourceDependencies.secp256k1.ref' "${valid_manifest}")" \
    "secp256k1 manifest ref"
  assert_eq "${CNODE_BUILD_SECP256K1_VERSION}" \
    "$(jq -er '.build.sourceDependencies.secp256k1.version' "${valid_manifest}")" \
    "secp256k1 manifest version"
  assert_eq "${CNODE_BUILD_BLST_REF}" \
    "$(jq -er '.build.sourceDependencies.blst.ref' "${valid_manifest}")" \
    "BLST manifest ref"
  assert_eq "${CNODE_BUILD_BLST_VERSION}" \
    "$(jq -er '.build.sourceDependencies.blst.version' "${valid_manifest}")" \
    "BLST manifest version"
  release_fixture="${invalid_manifest}"
  if (cnode_deploy_install_release_metadata >/dev/null 2>&1); then
    fail "invalid cnode release metadata was accepted"
  fi
  cmp -s "${valid_manifest}" "${node_root}/files/cnode-release.json" ||
    fail "invalid cnode release metadata replaced the installed manifest"
)

run_release_manifest_validation_tests() (
  local valid_manifest="${REPO_ROOT}/files/node-implementations/cnode/release.json"
  local candidate="${TEST_ROOT}/release-validation.json"
  local mutation context

  assert_manifest_rejected() {
    mutation="$1"
    context="$2"
    jq "${mutation}" "${valid_manifest}" > "${candidate}" ||
      fail "could not prepare ${context} manifest fixture"
    if cnode_deploy_validate_release_metadata "${candidate}" >/dev/null 2>&1; then
      fail "${context} manifest was accepted"
    fi
  }

  cnode_deploy_validate_release_metadata "${valid_manifest}" ||
    fail "checked-in cnode release manifest was rejected"

  jq '
    .tools.cncli.assets["linux-x86_64"] =
      "\\Acncli-[^/]+-ubuntu22-x86_64-unknown-linux-musl[.]tar[.]gz\\z"
  ' "${valid_manifest}" > "${candidate}"
  cnode_deploy_validate_release_metadata "${candidate}" ||
    fail "absolute anchored latest artifact selector was rejected"

  assert_manifest_rejected \
    'del(.version)' \
    "missing primary version"
  assert_manifest_rejected \
    '.version = "latest"' \
    "moving primary version"
  assert_manifest_rejected \
    '.version = "../11.0.1"' \
    "unsafe primary version"
  assert_manifest_rejected \
    'del(.artifacts["linux-aarch64"])' \
    "missing primary architecture"
  assert_manifest_rejected \
    'del(.tools.cncli.minimumVersion)' \
    "missing required CNCLI minimum"
  assert_manifest_rejected \
    '.artifacts["linux-x86_64"].filename = "cardano-node.tar.gz"' \
    "unexpected artifact filename metadata"
  assert_manifest_rejected \
    '.artifacts["linux-x86_64"].url = "http://example.test/cardano-node.tar.gz"' \
    "non-HTTPS artifact URL"
  assert_manifest_rejected \
    '.artifacts["linux-x86_64"].url += "\n"' \
    "newline-terminated artifact URL"
  assert_manifest_rejected \
    '.artifacts["linux-x86_64"].sha256 |= ascii_upcase' \
    "uppercase artifact checksum"
  assert_manifest_rejected \
    '.artifacts["linux-x86_64"].sha256 += "\n"' \
    "newline-terminated artifact checksum"
  assert_manifest_rejected \
    '.releasePolicy = {"mode": "pinned"}' \
    "legacy primary release policy"
  assert_manifest_rejected \
    '.tools.cncli.assets["linux-x86_64"] = "cncli-.*"' \
    "unanchored artifact selector"
  assert_manifest_rejected \
    '.tools.cncli.assets["darwin-x86_64"] = "^cncli-darwin$"' \
    "unsupported selector architecture"
  assert_manifest_rejected \
    'del(.tools.cncli.github)' \
    "latest tool without a GitHub repository"
  assert_manifest_rejected \
    '.tools.cncli.github = "https://github.com/cardano-community/cncli"' \
    "invalid compact GitHub repository"
  assert_manifest_rejected \
    '.tools.cncli.channel = "prerelease"' \
    "unsupported latest channel"
  assert_manifest_rejected \
    'del(.tools["catalyst-toolbox"])' \
    "missing required pinned tool"
  assert_manifest_rejected \
    '.tools.unreviewed = .tools["catalyst-toolbox"]' \
    "invalid extra tool"
  assert_manifest_rejected \
    'del(.companions["cardano-db-sync"].version)' \
    "pinned companion without a version"
  assert_manifest_rejected \
    '.companions["cardano-db-sync"].version = "latest"' \
    "moving companion version"
  assert_manifest_rejected \
    'del(.companions["cardano-db-sync"].artifacts["linux-x86_64"].sha256)' \
    "incomplete companion artifact"
  assert_manifest_rejected \
    '.tools.ghcup.channel = "stable"' \
    "latest-only metadata on a pinned tool"
  assert_manifest_rejected \
    'del(.managedInstallers.openblockperf)' \
    "missing managed openBlockPerf installer"
  assert_manifest_rejected \
    '.managedInstallers.openblockperf.version = "rolling"' \
    "invalid openBlockPerf release policy"
  assert_manifest_rejected \
    '.managedInstallers.openblockperf.installer.url = "http://example.test/blockperf-install.sh"' \
    "insecure openBlockPerf installer URL"
  assert_manifest_rejected \
    '.managedInstallers.openblockperf.installer.url |= sub("[0-9a-f]{40}"; "main")' \
    "mutable openBlockPerf installer URL"
  assert_manifest_rejected \
    '.managedInstallers.openblockperf.installer.version = "0.2.0"' \
    "inferable openBlockPerf installer version"
  assert_manifest_rejected \
    '.managedInstallers.openblockperf.installer.sha256 = "invalid"' \
    "invalid openBlockPerf installer checksum"
  assert_manifest_rejected \
    '.build.cardanoCli = "11.2.3.0"' \
    "a second, source-build cardano-cli version"
  assert_manifest_rejected \
    '.build.toolchain.ghc = {"version": "9.6.7"}' \
    "non-string GHC toolchain version"
  assert_manifest_rejected \
    '.build.sourceDependencies.blst.ref = "../outside-worktree"' \
    "unsafe source dependency ref"
  assert_manifest_rejected \
    '.build.sourceDependencies.blst.ref = "v0.3.14"' \
    "mutable source dependency tag"
)

run_release_resolver_tests() (
  local node_root="${TEST_ROOT}/release-resolver"
  local manifest="${node_root}/files/cnode-release.json"
  local manifest_tmp="${node_root}/files/cnode-release.json.tmp"
  local api_fixture="${node_root}/api.json"
  local api_base="${node_root}/api-base.json"
  local request_log="${node_root}/requests.log"
  local payload="${node_root}/payload"
  local downloaded="${node_root}/downloaded"
  local payload_sha expected_tag expected_url expected_sha destination url
  local component architecture minimum_version

  mkdir -p "${node_root}/files"
  cp "${REPO_ROOT}/files/node-implementations/cnode/release.json" "${manifest}"
  NODE_HOME="${node_root}"
  CNODE_RELEASE_MANIFEST="${manifest}"
  CURL_TIMEOUT=30
  DOWNLOAD_TIMEOUT=60

  # A compact pinned tool consumes only its concrete version and verified
  # architecture artifacts, and must never contact a release API.
  minimum_version="$(jq -er '.tools.cncli.minimumVersion' "${manifest}")"
  jq --arg minimum_version "${minimum_version}" '
    .tools.cncli = {
      version: "6.7.0",
      minimumVersion: $minimum_version,
      artifacts: {
        "linux-x86_64": {
          url: "https://example.test/cncli-6.7.0-linux-x86_64.tar.gz",
          sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        },
        "linux-aarch64": {
          url: "https://example.test/cncli-6.7.0-linux-aarch64.tar.gz",
          sha256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        }
      }
    }
  ' "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"
  cnode_deploy_validate_release_metadata "${manifest}" ||
    fail "valid compact pinned tool metadata was rejected"
  curl() {
    printf 'unexpected pinned resolver request\n' >> "${request_log}"
    return 22
  }
  while IFS=$'\t' read -r component architecture expected_tag expected_url \
    expected_sha; do
    cnode_deploy_resolve_tool "${component}" "${architecture}"
    assert_eq "${CNODE_RESOLVED_MODE}" "pinned" \
      "${component}/${architecture} pinned resolver mode"
    assert_eq "${CNODE_RESOLVED_TAG}" "${expected_tag}" \
      "${component}/${architecture} pinned resolver tag"
    assert_eq "${CNODE_RESOLVED_URL}" "${expected_url}" \
      "${component}/${architecture} pinned resolver URL"
    assert_eq "${CNODE_RESOLVED_SHA256}" "${expected_sha}" \
      "${component}/${architecture} pinned resolver checksum"
  done < <(
    jq -r '
      .tools.cncli as $tool |
      $tool.artifacts | to_entries[] |
      [
        "cncli",
        .key,
        $tool.version,
        .value.url,
        .value.sha256
      ] | @tsv
    ' "${manifest}"
  )
  [[ ! -e "${request_log}" ]] ||
    fail "pinned release policy contacted a release API"

  jq '.tools.cncli.minimumVersion = "99.0.0"' \
    "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "pinned resolver accepted a release below its tool minimum"
  fi
  jq --arg minimum_version "${minimum_version}" \
    '.tools.cncli.minimumVersion = $minimum_version' \
    "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"

  # Latest mode makes exactly one metadata request, selects the matching asset
  # from that response, and requires its GitHub-published SHA-256 digest.
  jq --arg minimum_version "${minimum_version}" '
    .tools.cncli = {
      version: "latest",
      github: "example/tool",
      minimumVersion: $minimum_version,
      assets: {
        "linux-x86_64": "^tool-linux-x86_64[.]tar[.]gz$",
        "linux-aarch64": "^tool-linux-aarch64[.]tar[.]gz$"
      }
    }
  ' "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"
  printf '%s\n' '{
    "tag_name": "v9.8.7",
    "draft": false,
    "prerelease": false,
    "assets": [
      {
        "name": "tool-linux-x86_64.tar.gz",
        "browser_download_url": "https://github.com/example/tool/releases/download/v9.8.7/tool-linux-x86_64.tar.gz",
        "digest": "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      },
      {
        "name": "tool-linux-aarch64.tar.gz",
        "browser_download_url": "https://github.com/example/tool/releases/download/v9.8.7/tool-linux-aarch64.tar.gz",
        "digest": "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      }
    ]
  }' > "${api_base}"
  cp -- "${api_base}" "${api_fixture}"
  : > "${request_log}"
  curl() {
    destination=""
    url=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -o)
          destination="$2"
          shift 2
          ;;
        -m)
          shift 2
          ;;
        -*)
          shift
          ;;
        *)
          url="$1"
          shift
          ;;
      esac
    done
    printf '%s\n' "${url}" >> "${request_log}"
    cp -- "${api_fixture}" "${destination}"
  }
  cnode_deploy_resolve_tool "cncli" "linux-aarch64"
  assert_eq "${CNODE_RESOLVED_MODE}" "latest" "latest resolver mode"
  assert_eq "${CNODE_RESOLVED_TAG}" "v9.8.7" "latest resolver tag"
  assert_eq "${CNODE_RESOLVED_VERSION}" "9.8.7" "latest resolver version"
  assert_eq "${CNODE_RESOLVED_FILENAME}" "tool-linux-aarch64.tar.gz" \
    "latest resolver architecture selection"
  assert_eq "${CNODE_RESOLVED_SHA256}" \
    "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" \
    "latest resolver digest"
  assert_eq "$(wc -l < "${request_log}" | tr -d '[:space:]')" "1" \
    "latest resolver API request count"
  grep -q '^https://api.github.com/repos/example/tool/releases/latest$' \
    "${request_log}" ||
    fail "stable latest resolver used the wrong GitHub endpoint"

  # GUILD_GITHUB_TOKEN reaches curl on stdin, never on its command line.
  eval "$(declare -f curl | sed '1s/^curl/logging_curl/')"
  curl() {
    printf '%s\n' "$*" > "${request_log}.args"
    cat > "${request_log}.config"
    logging_curl "$@"
  }
  GUILD_GITHUB_TOKEN="ghs_TestToken_0123" cnode_deploy_resolve_tool "cncli" "linux-aarch64"
  grep -Fxq 'header = "Authorization: Bearer ghs_TestToken_0123"' "${request_log}.config" ||
    fail "latest resolver did not send GUILD_GITHUB_TOKEN"
  if grep -Fq 'ghs_TestToken_0123' "${request_log}.args"; then
    fail "latest resolver put GUILD_GITHUB_TOKEN on the curl command line"
  fi
  GUILD_GITHUB_TOKEN="" cnode_deploy_resolve_tool "cncli" "linux-aarch64"
  if grep -Fq 'Authorization' "${request_log}.config"; then
    fail "latest resolver sent an Authorization header without a token"
  fi
  if (GUILD_GITHUB_TOKEN='bad" token' cnode_deploy_resolve_tool "cncli" "linux-aarch64" >/dev/null 2>&1); then
    fail "latest resolver accepted a malformed GUILD_GITHUB_TOKEN"
  fi
  assert_eq "${CNODE_RESOLVED_TAG}" "v9.8.7" "latest resolver tag with a token"
  eval "$(declare -f logging_curl | sed '1s/^logging_curl/curl/')"

  # Multiple matching assets, prereleases on the stable channel, missing
  # digests and cross-repository URLs must all fail closed.
  jq '.assets += [.assets[1]]' "${api_base}" > "${api_fixture}.invalid"
  mv -f "${api_fixture}.invalid" "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-aarch64" >/dev/null 2>&1); then
    fail "latest resolver accepted multiple matching assets"
  fi

  jq '.assets = [.assets[0]] | .prerelease = true' \
    "${api_base}" > "${api_fixture}.invalid"
  mv -f "${api_fixture}.invalid" "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "stable latest resolver accepted a prerelease"
  fi

  jq '.prerelease = false | .assets[0].digest = null' \
    "${api_base}" > "${api_fixture}.invalid"
  mv -f "${api_fixture}.invalid" "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "latest resolver accepted an asset without a GitHub digest"
  fi

  jq '
    .assets[0].digest =
      "sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc" |
    .assets[0].browser_download_url =
      "https://github.com/other/tool/releases/download/v9.8.7/tool-linux-x86_64.tar.gz"
  ' "${api_base}" > "${api_fixture}.invalid"
  mv -f "${api_fixture}.invalid" "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "latest resolver accepted a cross-repository asset URL"
  fi

  jq '
    .assets[0].browser_download_url =
      "https://github.com/example/tool/releases/download/v9.8.6/tool-linux-x86_64.tar.gz"
  ' "${api_base}" > "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "latest resolver accepted an asset URL for a stale release tag"
  fi

  jq '
    .assets[0].browser_download_url =
      "https://github.com/example/tool/releases/download/v9.8.7/different.tar.gz"
  ' "${api_base}" > "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "latest resolver accepted an asset URL with a different basename"
  fi

  minimum_version="$(jq -er '.tools.cncli.minimumVersion' "${manifest}")"
  jq '.tools.cncli.minimumVersion = "99.0.0"' \
    "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"
  cp -- "${api_base}" "${api_fixture}"
  if (cnode_deploy_resolve_tool "cncli" "linux-x86_64" >/dev/null 2>&1); then
    fail "latest resolver accepted a release below its tool minimum"
  fi
  jq --arg minimum_version "${minimum_version}" \
    '.tools.cncli.minimumVersion = $minimum_version' \
    "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"

  # The explicit "any" channel uses one release-list request and may select a
  # prerelease, while retaining the same exact-asset and digest requirements.
  jq '
    .tools.cncli.channel = "any"
  ' "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"
  jq '
    .prerelease = true |
    .assets[0].browser_download_url =
      "https://github.com/example/tool/releases/download/v9.8.7/tool-linux-x86_64.tar.gz" |
    .assets[0].digest =
      "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee" |
    [.]
  ' "${api_base}" > "${api_fixture}.any"
  mv -f "${api_fixture}.any" "${api_fixture}"
  : > "${request_log}"
  cnode_deploy_resolve_tool "cncli" "linux-x86_64"
  assert_eq "${CNODE_RESOLVED_TAG}" "v9.8.7" \
    "any-channel prerelease resolver tag"
  assert_eq "$(wc -l < "${request_log}" | tr -d '[:space:]')" "1" \
    "any-channel resolver API request count"
  grep -q '^https://api.github.com/repos/example/tool/releases?per_page=20$' \
    "${request_log}" ||
    fail "any-channel resolver used the wrong GitHub endpoint"

  # Artifact downloads use the resolved checksum for both pinned and latest
  # policies and leave checksum failures fatal.
  printf 'verified release payload\n' > "${payload}"
  payload_sha="$(sha256sum "${payload}" | awk '{print $1}')"
  CNODE_RESOLVED_COMPONENT="fixture-tool"
  CNODE_RESOLVED_VERSION="1.0.0"
  CNODE_RESOLVED_FILENAME="fixture-tool.tar.gz"
  CNODE_RESOLVED_URL="https://github.com/example/tool/releases/download/v1.0.0/fixture-tool.tar.gz"
  CNODE_RESOLVED_SHA256="${payload_sha}"
  curl() {
    destination=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -o)
          destination="$2"
          shift 2
          ;;
        -m)
          shift 2
          ;;
        -*)
          shift
          ;;
        *)
          shift
          ;;
      esac
    done
    cp -- "${payload}" "${destination}"
  }
  cnode_deploy_download_resolved_artifact "${downloaded}"
  cmp -s "${payload}" "${downloaded}" ||
    fail "verified artifact download changed the payload"
  CNODE_RESOLVED_SHA256="dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  if (cnode_deploy_download_resolved_artifact "${downloaded}.bad" >/dev/null 2>&1); then
    fail "artifact download accepted a checksum mismatch"
  fi
)

run_binary_staging_test() (
  local node_root="${TEST_ROOT}/binary-staging"
  local binary
  local -a expected_binaries=(
    cardano-node
    cardano-cli
    cardano-submit-api
    bech32
    cardano-address
    cardano-db-sync
  )

  HOME="${node_root}/home"
  NODE_HOME="${node_root}/node"
  TMPDIR="${node_root}/tmp"
  mkdir -p "${NODE_HOME}/bin" "${HOME}/tmp" "${TMPDIR}"
  for binary in "${expected_binaries[@]}"; do
    printf 'installed-%s\n' "${binary}" > "${NODE_HOME}/bin/${binary}"
    printf 'stale-%s\n' "${binary}" > "${HOME}/tmp/${binary}"
  done

  CNODE_SKIP_DBSYNC_DOWNLOAD="N"
  CARDANO_NODE_VERSION="fixture-node"
  CARDANO_CLI_VERSION="fixture-cli"
  CNODE_RELEASE_MANIFEST="${REPO_ROOT}/files/node-implementations/cnode/release.json"
  STUB_NODE_ARCHIVE_COMPLETE="N"

  cnode_deploy_load_release_metadata() { :; }
  cnode_deploy_architecture() { printf 'linux-x86_64\n'; }
  cnode_deploy_resolve_primary() {
    CNODE_RESOLVED_COMPONENT="cardano-node"
    CNODE_RESOLVED_VERSION="fixture-node"
    CNODE_RESOLVED_URL="https://fixture.invalid/cardano-node"
    CNODE_RESOLVED_SHA256="fixture-node"
  }
  cnode_deploy_resolve_companion() {
    CNODE_RESOLVED_COMPONENT="$1"
    CNODE_RESOLVED_VERSION="fixture-${1}"
    CNODE_RESOLVED_URL="https://fixture.invalid/$1"
    CNODE_RESOLVED_SHA256="fixture-$1"
  }
  cnode_deploy_download_resolved_artifact() {
    printf 'fixture archive\n' > "$1"
  }
  cnode_deploy_verify_binary_version() { return 0; }
  log_progress() { :; }
  log_info() { :; }
  log_ok() { :; }
  tar() {
    if [[ "$1" == "tzf" ]]; then
      case "$2" in
        cnode.tar.gz)
          printf './bin/cardano-node\n'
          if [[ "${STUB_NODE_ARCHIVE_COMPLETE}" == "Y" ]]; then
            printf './bin/cardano-submit-api\n./bin/bech32\n'
          fi
          ;;
        ccli.tar.gz)
          printf 'cardano-cli-x86_64-linux\n'
          ;;
        cnodedbsync.tar.gz)
          printf './cardano-db-sync\n'
          ;;
        *)
          return 2
          ;;
      esac
      return 0
    fi
    if [[ "$2" == "caddress.tar.gz" ]]; then
      printf 'fresh-cardano-address\n' > cardano-address
      return 0
    fi
    # zxf <archive> --transform=s#.*#<output>#, the form extraction uses
    local output="${3#--transform=s#.*#}"
    output="${output%#}"
    printf 'fresh-%s\n' "${output}" > "${output}"
  }

  if (download_cnodebins >/dev/null 2>&1); then
    fail "an incomplete node archive was completed with stale shared temporary files"
  fi
  for binary in "${expected_binaries[@]}"; do
    grep -q "^installed-${binary}$" "${NODE_HOME}/bin/${binary}" ||
      fail "failed binary staging changed the installed ${binary}"
  done

  STUB_NODE_ARCHIVE_COMPLETE="Y"
  download_cnodebins
  for binary in "${expected_binaries[@]}"; do
    grep -q "^fresh-${binary}$" "${NODE_HOME}/bin/${binary}" ||
      fail "validated binary staging did not install fresh ${binary}"
  done
)

run_common_hardware_wallet_install_test() (
  local node_root="${TEST_ROOT}/common-hardware-wallet"
  local message_log="${node_root}/messages.log"
  local common_manifest="${REPO_ROOT}/files/node-implementations/common/release.json"
  local expected_sha="" pinned_version=""

  HOME="${node_root}/home"
  NODE_HOME="${node_root}/node"
  TMPDIR="${node_root}/tmp"
  mkdir -p "${NODE_HOME}/bin" "${TMPDIR}"
  GUILD_SKIP_HARDWARE_WALLET_RULES="Y"
  expected_sha="$(
    jq -er '.tools["cardano-hw-cli"].artifacts["linux-x86_64"].sha256' \
      "${common_manifest}"
  )"
  pinned_version="$(jq -er '.tools["cardano-hw-cli"].version' "${common_manifest}")"
  dispatcher_common_tools_manifest() { printf '%s\n' "${common_manifest}"; }
  dispatcher_common_architecture() { printf 'linux-x86_64\n'; }
  curl() {
    local output=""
    while (( $# > 0 )); do
      if [[ "$1" == "--output" ]]; then
        output="$2"
        break
      fi
      shift
    done
    [[ -n "${output}" ]] || fail "hardware CLI download omitted its output path"
    printf 'fixture archive\n' > "${output}"
  }
  sha256sum() { printf '%s  %s\n' "${expected_sha}" "$1"; }
  log_info() { printf '%s\n' "$1" >> "${message_log}"; }
  log_progress() { :; }
  log_ok() { :; }
  tar() {
    local extract_dir=""
    [[ "$1" == "-xzf" && "$3" == "-C" ]] ||
      fail "unexpected hardware-wallet archive extraction: $*"
    extract_dir="$4"
    mkdir -p "${extract_dir}/cardano-hw-cli"
    printf '%s\n' \
      '#!/usr/bin/env bash' \
      "printf 'Cardano HW CLI Tool version ${pinned_version}\n'" \
      > "${extract_dir}/cardano-hw-cli/cardano-hw-cli"
    printf 'fixture hidraw\n' > "${extract_dir}/cardano-hw-cli/HID_hidraw.node"
    printf 'fixture hid\n' > "${extract_dir}/cardano-hw-cli/HID.node"
    chmod 0755 "${extract_dir}/cardano-hw-cli/cardano-hw-cli"
  }

  dispatcher_install_cardano_hw_cli
  grep -q '^#!/usr/bin/env bash$' "${NODE_HOME}/bin/cardano-hw-cli" ||
    fail "common hardware-wallet installer did not install Cardano Hardware CLI"
  [[ -f "${NODE_HOME}/bin/HID.node" &&
     -f "${NODE_HOME}/bin/HID_hidraw.node" ]] ||
    fail "common hardware-wallet installer omitted runtime companions"
  grep -q 'managed by the host' "${message_log}" ||
    fail "hardware-rule skip did not explain that device permissions are host-managed"
)

# cnode's -s x runs the common Cardano Signer installer, and its failure stops
# the deployment.
run_cnode_signer_step_test() (
  set +u
  local calls="${TEST_ROOT}/cnode-signer.calls"

  NODE_HOME="${TEST_ROOT}/cnode-signer"
  mkdir -p "${NODE_HOME}/files"
  S_ARGS="x"
  cnode_deploy_init_context() { :; }
  cnode_deploy_parse_flags
  CNODE_DEPLOY_REFRESH_PAYLOAD="N"
  cnode_deploy_validate_openssl3() { CNODE_DEPLOY_OPENSSL_BIN="/usr/bin/openssl"; }
  log_section() { :; }
  dispatcher_install_cardano_signer() { printf '%s\n' "${ACTIVE_FLAG}" >> "${calls}"; }
  # A later step shows whether the flow went on.
  CNODE_DEPLOY_INSTALL_BLOCKPERF="Y"
  download_blockperf() { printf 'later step\n' >> "${calls}"; }

  cnode_deploy_main_flow >/dev/null
  assert_eq "$(cat "${calls}")" $'-s x\nlater step' "cnode Cardano Signer step"
  if declare -F download_cardanosigner >/dev/null; then
    fail "cnode still has its own Cardano Signer installer"
  fi
  : > "${calls}"
  dispatcher_install_cardano_signer() { return 1; }
  if (cnode_deploy_main_flow >/dev/null 2>&1); then
    fail "cnode reported success after a failed Cardano Signer install"
  fi
  [[ ! -s "${calls}" ]] ||
    fail "cnode carried on after a failed Cardano Signer install"
)

run_managed_installer_policy_test() (
  local node_root="${TEST_ROOT}/managed-installer"
  local manifest="${node_root}/files/cnode-release.json"
  local manifest_tmp="${manifest}.tmp"
  local fake_installer="${node_root}/fake-blockperf-install.sh"
  local invocation_log="${node_root}/invocations.log"
  local installer_sha

  mkdir -p "${node_root}/files" "${node_root}/scripts"
  cp "${REPO_ROOT}/files/node-implementations/cnode/release.json" "${manifest}"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'if [[ "${1:-}" == "--version" ]]; then' \
    '  printf "blockperf-install.sh version 0.2.0\\n"' \
    '  exit 0' \
    'fi' \
    'printf "NEEDRESTART_MODE=%s|PACKAGE_VERSION=%s|INSTALL_DIR=%s|SERVICE_FILE=%s|%s\\n" "${NEEDRESTART_MODE:-}" "${PACKAGE_VERSION:-}" "${INSTALL_DIR:-}" "${SERVICE_FILE:-}" "$*" >> "${BLOCKPERF_TEST_LOG}"' \
    > "${fake_installer}"
  chmod 0755 "${fake_installer}"
  installer_sha="$(sha256sum "${fake_installer}" | awk '{print $1}')"
  jq --arg sha "${installer_sha}" \
    '.managedInstallers.openblockperf.installer.sha256 = $sha' \
    "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"

  NODE_HOME="${node_root}"
  NODE_NAME="cnode-test"
  NETWORK="preview"
  DOWNLOAD_TIMEOUT=30
  CNODE_RELEASE_MANIFEST="${manifest}"
  BLOCKPERF_TEST_LOG="${invocation_log}"
  BLOCKPERF_INSTALL_DIR="${node_root}/openblockperf"
  BLOCKPERF_SERVICE_FILE="${node_root}/openblockperf.service"
  sudo=""
  unset NODE_CONFIG_PATH
  export BLOCKPERF_TEST_LOG

  cnode_deploy_load_release_metadata() {
    CNODE_RELEASE_MANIFEST="${manifest}"
  }
  curl() {
    local destination=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -o)
          destination="$2"
          shift 2
          ;;
        -m)
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done
    cp -- "${fake_installer}" "${destination}"
  }
  log_progress() { :; }
  log_info() { :; }
  log_ok() { :; }

  local paths="INSTALL_DIR=${BLOCKPERF_INSTALL_DIR}|SERVICE_FILE=${BLOCKPERF_SERVICE_FILE}"

  download_blockperf
  tail -n 1 "${invocation_log}" |
    grep -qF "PACKAGE_VERSION=|${paths}|--install --yes " ||
    fail "latest openBlockPerf policy did not delegate an unpinned stable install"
  # Package installs must not restart the node of an unfinished deployment.
  tail -n 1 "${invocation_log}" | grep -qF "NEEDRESTART_MODE=l|" ||
    fail "openBlockPerf installer may restart services during deployment"
  # Without the instance config the installer still searches the node unit.
  ! tail -n 1 "${invocation_log}" | grep -qF -- "--node-config" ||
    fail "openBlockPerf received a node config that does not exist"

  # A kept installer copy alone must not turn a later run into an update.
  [[ -f "${node_root}/scripts/blockperf-install.sh" ]] ||
    fail "validated openBlockPerf installer was not kept"
  printf '{}\n' > "${node_root}/files/config.json"
  download_blockperf
  tail -n 1 "${invocation_log}" |
    grep -qF "PACKAGE_VERSION=|${paths}|--install --yes " ||
    fail "kept openBlockPerf installer selected update without an installation"
  tail -n 1 "${invocation_log}" |
    grep -qE -- "--node-config ${node_root}/files/config\.json$" ||
    fail "openBlockPerf did not receive the instance node config"

  # A virtualenv without config or service is an interrupted install.
  mkdir -p "${BLOCKPERF_INSTALL_DIR}/venv/bin"
  printf '#!/usr/bin/env bash\n' > "${BLOCKPERF_INSTALL_DIR}/venv/bin/blockperf"
  chmod 0755 "${BLOCKPERF_INSTALL_DIR}/venv/bin/blockperf"
  NODE_CONFIG_PATH="${node_root}/custom/config.json" download_blockperf
  tail -n 1 "${invocation_log}" |
    grep -qF "PACKAGE_VERSION=|${paths}|--reinstall --yes " ||
    fail "incomplete openBlockPerf installation was not reinstalled"
  tail -n 1 "${invocation_log}" |
    grep -qE -- "--node-config ${node_root}/custom/config\.json$" ||
    fail "NODE_CONFIG_PATH did not override the openBlockPerf node config"

  printf '{}\n' > "${BLOCKPERF_INSTALL_DIR}/config.json"
  : > "${BLOCKPERF_SERVICE_FILE}"
  jq '.managedInstallers.openblockperf.version = "0.0.35"' \
    "${manifest}" > "${manifest_tmp}"
  mv -f "${manifest_tmp}" "${manifest}"
  download_blockperf
  tail -n 1 "${invocation_log}" |
    grep -qF "PACKAGE_VERSION=0.0.35|${paths}|--update --yes " ||
    fail "pinned openBlockPerf policy did not update the complete installation"
)

run_source_checkout_test() (
  local source_root="${TEST_ROOT}/source-checkout"
  local upstream="${source_root}/upstream"
  local checkout="${source_root}/checkout"
  local other_upstream="${source_root}/other-upstream"
  local selected_commit

  mkdir -p "${upstream}" "${other_upstream}"
  git -C "${upstream}" init -q
  git -C "${upstream}" config user.name "Guild Operators Test"
  git -C "${upstream}" config user.email "guild-test@example.invalid"
  printf 'selected source\n' > "${upstream}/source.txt"
  git -C "${upstream}" add source.txt
  git -C "${upstream}" commit -q -m "selected source"
  selected_commit="$(git -C "${upstream}" rev-parse HEAD)"

  cnode_deploy_checkout_source \
    "${upstream}" "${checkout}" "${selected_commit}" "fixture source"
  assert_eq "$(git -C "${checkout}" rev-parse HEAD)" "${selected_commit}" \
    "source checkout commit"

  printf 'locally modified source\n' > "${checkout}/source.txt"
  if (cnode_deploy_checkout_source \
    "${upstream}" "${checkout}" "${selected_commit}" "fixture source" \
    >/dev/null 2>&1); then
    fail "source checkout accepted tracked content outside the manifest commit"
  fi
  git -C "${checkout}" checkout -q -- source.txt

  if (cnode_deploy_checkout_source \
    "${other_upstream}" "${checkout}" "${selected_commit}" "fixture source" \
    >/dev/null 2>&1); then
    fail "source checkout accepted a repository other than the manifest origin"
  fi
  if (cnode_deploy_checkout_source \
    "${upstream}" "${checkout}" "missing-source-ref" "fixture source" \
    >/dev/null 2>&1); then
    fail "source checkout accepted an unresolved manifest ref"
  fi
)

run_transaction_tests() (
  local fixture_root="${TEST_ROOT}/transaction"
  local fake_mv_bin="${fixture_root}/mv-bin"
  local real_mv
  local node_root remote_root source_counter mv_counter
  local target remote_file env_tmp before after status target_count
  mkdir -p "${fake_mv_bin}"
  real_mv="$(command -v mv)"

  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'count=0' \
    '[[ ! -f "${FAKE_MV_COUNTER}" ]] || read -r count < "${FAKE_MV_COUNTER}"' \
    'count=$((count + 1))' \
    'printf "%s\\n" "${count}" > "${FAKE_MV_COUNTER}"' \
    'if [[ "${count}" -eq "${FAKE_MV_FAIL_AT}" ]]; then' \
    '  exit 73' \
    'fi' \
    'exec "${FAKE_MV_REAL}" "$@"' \
    > "${fake_mv_bin}/mv"
  chmod 0755 "${fake_mv_bin}/mv"

  cnode_deploy_fetch() {
    local relative_path="${1#scripts/}"
    local destination="$2"
    local count=0

    [[ ! -f "${FAKE_SOURCE_COUNTER}" ]] ||
      read -r count < "${FAKE_SOURCE_COUNTER}"
    count=$((count + 1))
    printf '%s\n' "${count}" > "${FAKE_SOURCE_COUNTER}"
    if [[ -n "${FAKE_SOURCE_FAIL_AT:-}" &&
          "${count}" -eq "${FAKE_SOURCE_FAIL_AT}" ]]; then
      return 1
    fi
    cp -- "${FAKE_SOURCE_ROOT}/${relative_path}" "${destination}"
  }

  curl() {
    fail "common runtime transaction attempted network access: $*"
  }

  runtime_paths() {
    printf '%s\n' \
      "${node_root}/scripts/lib/deployment.library" \
      "${node_root}/scripts/lib/env.library" \
      "${node_root}/scripts/lib/node-api.library" \
      "${node_root}/scripts/lib/systemd.library" \
      "${node_root}/scripts/adapters/cnode.adapter" \
      "${node_root}/scripts/env"
  }

  runtime_snapshot() {
    while IFS= read -r target; do
      printf '%s ' "$(basename "${target}")"
      ls -ld "${target}" | awk '{printf "%s ", $1}'
      sha256sum "${target}" | awk '{print $1}'
    done < <(runtime_paths)
  }

  assert_no_transaction_artifacts() {
    if [[ -e "${node_root}/scripts/.common-runtime-install.lock" ]]; then
      fail "$1 left the common runtime lock behind"
    fi
    if find "${node_root}/scripts" \
      \( -name '.common-runtime-install.*' -o \
         -name '.*.commit.*' -o \
         -name '.*.restore.*' \) -print -quit | grep -q .; then
      fail "$1 left transaction staging files behind"
    fi
  }

  prepare_fixture() {
    local fixture_name="$1"

    node_root="${fixture_root}/${fixture_name}/node"
    remote_root="${fixture_root}/${fixture_name}/remote/scripts"
    source_counter="${fixture_root}/${fixture_name}/source.count"
    mv_counter="${fixture_root}/${fixture_name}/mv.count"
    mkdir -p \
      "${node_root}/scripts/archive" \
      "${node_root}/scripts/lib" \
      "${node_root}/scripts/adapters" \
      "${remote_root}/common-helper-scripts/lib" \
      "${remote_root}/common-helper-scripts" \
      "${remote_root}/cnode-helper-scripts"

    cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library" \
      "${REPO_ROOT}/scripts/common-helper-scripts/lib/env.library" \
      "${REPO_ROOT}/scripts/common-helper-scripts/lib/node-api.library" \
      "${REPO_ROOT}/scripts/common-helper-scripts/lib/systemd.library" \
      "${node_root}/scripts/lib/"
    cp "${REPO_ROOT}/scripts/common-helper-scripts/env" \
      "${node_root}/scripts/env"
    cp "${REPO_ROOT}/scripts/cnode-helper-scripts/cnode.adapter" \
      "${node_root}/scripts/adapters/cnode.adapter"

    cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/deployment.library" \
      "${REPO_ROOT}/scripts/common-helper-scripts/lib/env.library" \
      "${REPO_ROOT}/scripts/common-helper-scripts/lib/node-api.library" \
      "${REPO_ROOT}/scripts/common-helper-scripts/lib/systemd.library" \
      "${remote_root}/common-helper-scripts/lib/"
    cp "${REPO_ROOT}/scripts/common-helper-scripts/env" \
      "${remote_root}/common-helper-scripts/env"
    cp "${REPO_ROOT}/scripts/cnode-helper-scripts/cnode.adapter" \
      "${remote_root}/cnode-helper-scripts/cnode.adapter"

    env_tmp="${node_root}/scripts/.env-custom"
    sed \
      's/^#UPDATE_CHECK="Y".*/UPDATE_CHECK="N" # cnode-runtime-user-setting/' \
      "${node_root}/scripts/env" > "${env_tmp}"
    mv -f "${env_tmp}" "${node_root}/scripts/env"

    while IFS= read -r remote_file; do
      printf '\n# cnode-runtime-version=2\n' >> "${remote_file}"
    done <<EOF
${remote_root}/common-helper-scripts/lib/deployment.library
${remote_root}/common-helper-scripts/lib/env.library
${remote_root}/common-helper-scripts/lib/node-api.library
${remote_root}/common-helper-scripts/lib/systemd.library
${remote_root}/cnode-helper-scripts/cnode.adapter
${remote_root}/common-helper-scripts/env
EOF

    chmod 0644 \
      "${node_root}/scripts/env" \
      "${node_root}/scripts/lib/"*.library \
      "${node_root}/scripts/adapters/cnode.adapter" \
      "${remote_root}/common-helper-scripts/env" \
      "${remote_root}/common-helper-scripts/lib/"*.library \
      "${remote_root}/cnode-helper-scripts/cnode.adapter"

    NODE_HOME="${node_root}"
    CNODE_DEPLOY_FORCE_SCRIPTS="N"
    FAKE_SOURCE_ROOT="${remote_root}"
    FAKE_SOURCE_COUNTER="${source_counter}"
    export NODE_HOME CNODE_DEPLOY_FORCE_SCRIPTS
    export FAKE_SOURCE_ROOT FAKE_SOURCE_COUNTER
  }

  PATH="${BASE_PATH}"
  export PATH

  prepare_fixture "source-failure"
  before="$(runtime_snapshot)"
  printf '0\n' > "${source_counter}"
  FAKE_SOURCE_FAIL_AT=3
  export FAKE_SOURCE_FAIL_AT
  if updateCommonRuntimeBundle; then
    status=0
  else
    status=$?
  fi
  unset FAKE_SOURCE_FAIL_AT
  assert_eq "${status}" "2" "mid-source transaction status"
  after="$(runtime_snapshot)"
  assert_eq "${after}" "${before}" \
    "mid-source transaction changed installed runtime files"
  assert_no_transaction_artifacts "mid-source transaction"

  prepare_fixture "commit-failure"
  before="$(runtime_snapshot)"
  printf '0\n' > "${source_counter}"
  printf '0\n' > "${mv_counter}"
  FAKE_MV_COUNTER="${mv_counter}"
  FAKE_MV_FAIL_AT=2
  FAKE_MV_REAL="${real_mv}"
  export FAKE_MV_COUNTER FAKE_MV_FAIL_AT FAKE_MV_REAL
  PATH="${fake_mv_bin}:${BASE_PATH}"
  export PATH
  if updateCommonRuntimeBundle; then
    status=0
  else
    status=$?
  fi
  PATH="${BASE_PATH}"
  export PATH
  assert_eq "${status}" "2" "mid-commit transaction status"
  after="$(runtime_snapshot)"
  assert_eq "${after}" "${before}" \
    "mid-commit transaction did not restore the original runtime bundle"
  assert_no_transaction_artifacts "mid-commit transaction"
  if find "${node_root}/scripts/archive" -type f -print -quit | grep -q .; then
    fail "failed transaction published runtime archives"
  fi

  prepare_fixture "success"
  printf '0\n' > "${source_counter}"
  if updateCommonRuntimeBundle; then
    status=0
  else
    status=$?
  fi
  assert_eq "${status}" "0" "successful runtime transaction status"
  target_count=0
  while IFS= read -r target; do
    target_count=$((target_count + 1))
    grep -q '^# cnode-runtime-version=2$' "${target}" ||
      fail "successful transaction omitted $(basename "${target}")"
    find "${target}" -prune -perm 0644 -print -quit | grep -q . ||
      fail "successful transaction used the wrong mode for ${target}"
  done < <(runtime_paths)
  assert_eq "${target_count}" "6" "installed common runtime member count"
  grep -q '^UPDATE_CHECK="N" # cnode-runtime-user-setting$' \
    "${node_root}/scripts/env" ||
    fail "runtime transaction did not preserve the env user header"
  assert_eq \
    "$(find "${node_root}/scripts/archive" -type f | wc -l | tr -d '[:space:]')" \
    "6" \
    "successful runtime archive count"
  assert_no_transaction_artifacts "successful transaction"
)

run_custom_script_snapshot_test() (
  local fixture_root="${TEST_ROOT}/custom-script-snapshot"
  local source_root="${fixture_root}/source"
  local installed_root="${fixture_root}/installed"
  local installed_script="${installed_root}/fixture.sh"
  local before_failure=""

  mkdir -p \
    "${source_root}/scripts/cnode-helper-scripts" \
    "${installed_root}/archive"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'SOURCE_SETTING="template"' \
    '# Do NOT modify code below' \
    'printf "new runtime\n"' \
    > "${source_root}/scripts/cnode-helper-scripts/fixture.sh"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'SOURCE_SETTING="operator"' \
    '# Do NOT modify code below' \
    'printf "old runtime\n"' \
    > "${installed_script}"
  chmod 0644 "${installed_script}"

  GIT_SOURCE_ROOT="${source_root}"
  CNODE_DEPLOY_FORCE_SCRIPTS="N"
  curl() { fail "custom script refresh attempted network access: $*"; }
  cd "${installed_root}"
  updateWithCustomConfig fixture.sh

  grep -q '^SOURCE_SETTING="operator"$' "${installed_script}" ||
    fail "custom script refresh did not preserve the operator header"
  grep -Fq 'printf "new runtime\n"' "${installed_script}" ||
    fail "custom script refresh did not install the snapshot runtime"
  find "${installed_script}" -prune -perm 0755 -print -quit | grep -q . ||
    fail "custom script refresh did not set executable permissions"
  find "${installed_root}/archive" -type f -print -quit | grep -q . ||
    fail "custom script refresh did not archive the previous script"

  CNODE_DEPLOY_FORCE_SCRIPTS="Y"
  updateWithCustomConfig fixture.sh
  grep -q '^SOURCE_SETTING="template"$' "${installed_script}" ||
    fail "forced custom script refresh did not replace the operator header"

  before_failure="$(sha256sum "${installed_script}" | awk '{print $1}')"
  if (
    dispatcher_source_copy() { return 1; }
    updateWithCustomConfig fixture.sh
  ) >/dev/null 2>&1; then
    fail "custom script refresh accepted a failed snapshot copy"
  fi
  assert_eq \
    "$(sha256sum "${installed_script}" | awk '{print $1}')" \
    "${before_failure}" \
    "failed custom script snapshot refresh"
)

run_install_order_test() {
  local deploy_file="${REPO_ROOT}/scripts/cnode-helper-scripts/deploy-cnode.sh"
  local runtime_line first_component_line last_component_line retirement_line
  local recursive_mode_line cntools_framework_line cntools_launcher_line

  runtime_line="$(
    grep -n '^[[:space:]]*updateCommonRuntimeBundle ||' "${deploy_file}" |
      head -1 | cut -d: -f1
  )"
  first_component_line="$(
    grep -n '^[[:space:]]*updateWithCustomConfig "' "${deploy_file}" |
      head -1 | cut -d: -f1
  )"
  last_component_line="$(
    grep -n '^[[:space:]]*updateWithCustomConfig "' "${deploy_file}" |
      tail -1 | cut -d: -f1
  )"
  retirement_line="$(
    grep -n '^[[:space:]]*retire_legacy_systemd_orchestrator$' "${deploy_file}" |
      head -1 | cut -d: -f1
  )"
  recursive_mode_line="$(
    grep -nF -- '-path "${NODE_HOME}/scripts/cntools" -prune' \
      "${deploy_file}" | head -1 | cut -d: -f1
  )"
  cntools_framework_line="$(
    grep -n '^[[:space:]]*dispatcher_install_cntools_tree ||' "${deploy_file}" |
      head -1 | cut -d: -f1
  )"
  cntools_launcher_line="$(
    grep -n '^[[:space:]]*dispatcher_install_cntools_launcher ||' "${deploy_file}" |
      head -1 | cut -d: -f1
  )"
  [[ -n "${runtime_line}" && -n "${first_component_line}" &&
     -n "${last_component_line}" &&
     -n "${retirement_line}" && -n "${recursive_mode_line}" &&
     -n "${cntools_framework_line}" && -n "${cntools_launcher_line}" ]] ||
    fail "could not locate cnode runtime/dependent installation calls"
  (( runtime_line < first_component_line )) ||
    fail "common runtime is not installed before dependent scripts"
  (( last_component_line < retirement_line )) ||
    fail "legacy systemd orchestrator is retired before every replacement component refreshes"
  (( recursive_mode_line < cntools_framework_line )) ||
    fail "cnode does not exclude modular CNTools from its legacy recursive chmod"
  (( cntools_framework_line < cntools_launcher_line )) ||
    fail "cnode installs the public CNTools launcher before the modular tree"
  if grep -Eq 'updateWithCustomConfig "(blockPerf|logMonitor)[.]sh"|cnode-helper-scripts/(blockPerf|logMonitor)[.]sh$' "${deploy_file}"; then
    fail "cnode still installs the retired blockPerf.sh or logMonitor.sh"
  fi
  if grep -q 'updateWithCustomConfig "env"' "${deploy_file}"; then
    fail "env is still installed outside the common runtime transaction"
  fi
  if grep -Eq \
    'updateWithCustomConfig "cntools[.](sh|library)"|common-helper-scripts/cntools[.]library' \
    "${deploy_file}"; then
    fail "cnode still routes CNTools through the legacy per-file updater"
  fi
}

run_legacy_orchestrator_retirement_test() (
  local node_root="${TEST_ROOT}/legacy-systemd-orchestrator"
  local legacy_script="${node_root}/scripts/deploy-as-systemd.sh"
  local archived_script

  mkdir -p "${node_root}/scripts/archive"
  printf '%s\n' '#!/usr/bin/env bash' '# retired orchestrator fixture' \
    > "${legacy_script}"
  NODE_HOME="${node_root}"

  retire_legacy_systemd_orchestrator >/dev/null

  [[ ! -e "${legacy_script}" ]] ||
    fail "retired deploy-as-systemd.sh remained in the active scripts folder"
  archived_script="$(
    find "${node_root}/scripts/archive" -type f \
      -name 'deploy-as-systemd.sh_deprecated_*' -print -quit
  )"
  [[ -n "${archived_script}" ]] ||
    fail "retired deploy-as-systemd.sh was not archived"
  grep -q '^# retired orchestrator fixture$' "${archived_script}" ||
    fail "archived deploy-as-systemd.sh did not preserve its content"
)

# A refresh archives topologyUpdater.sh and removes its units, which the old
# deploy-as-systemd.sh wrote without an ownership marker. A same-name unit
# without the Topology Updater signature is left alone and reported.
run_topology_updater_retirement_test() (
  local node_root="${TEST_ROOT}/topology-updater-retirement"
  local legacy_script="${node_root}/scripts/topologyUpdater.sh"
  local output="${TEST_ROOT}/topology-updater-retirement.out"
  local archived_script unit

  mkdir -p "${node_root}/scripts/archive" "${node_root}/scripts/lib" "${node_root}/units"
  cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/systemd.library" "${node_root}/scripts/lib/"
  printf '%s\n' '#!/usr/bin/env bash' '# retired topology updater fixture' > "${legacy_script}"
  for unit in push.service push.timer fetch.service restart.service restart.timer; do
    printf '%s\n' '[Unit]' "Description=Cardano Node - Topology Updater - ${unit}" \
      > "${node_root}/units/cnode-tu-${unit}"
  done
  printf '%s\n' '[Unit]' 'Description=Operator timer' > "${node_root}/units/cnode-tu-restart.timer"
  printf '%s\n' '[Unit]' 'Description=BlockPerf' > "${node_root}/units/cnode-tu-blockperf.service"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "${SYSTEMCTL_LOG}"' > "${node_root}/systemctl"
  chmod 755 "${node_root}/systemctl"

  NODE_HOME="${node_root}"
  NODE_SERVICE="cnode"
  SYSTEMD_UNIT_DIR="${node_root}/units"
  SYSTEMCTL_BIN="${node_root}/systemctl"
  SYSTEMCTL_LOG="${node_root}/systemctl.log"
  SUDO="N"
  export SYSTEMCTL_LOG

  retire_topology_updater > "${output}" 2>&1

  [[ ! -e "${legacy_script}" ]] ||
    fail "retired topologyUpdater.sh remained in the active scripts folder"
  archived_script="$(
    find "${node_root}/scripts/archive" -type f \
      -name 'topologyUpdater.sh_deprecated_*' -print -quit
  )"
  [[ -n "${archived_script}" ]] ||
    fail "retired topologyUpdater.sh was not archived"
  grep -q '^# retired topology updater fixture$' "${archived_script}" ||
    fail "archived topologyUpdater.sh did not preserve its content"
  for unit in push.service push.timer fetch.service restart.service; do
    [[ ! -e "${node_root}/units/cnode-tu-${unit}" ]] ||
      fail "Topology Updater unit cnode-tu-${unit} was not removed"
    grep -qx "disable --now cnode-tu-${unit}" "${SYSTEMCTL_LOG}" ||
      fail "Topology Updater unit cnode-tu-${unit} was not stopped and disabled"
  done
  grep -qx 'daemon-reload' "${SYSTEMCTL_LOG}" ||
    fail "systemd was not reloaded after removing Topology Updater units"
  [[ -f "${node_root}/units/cnode-tu-restart.timer" ]] ||
    fail "a timer without the Topology Updater signature was removed"
  [[ -f "${node_root}/units/cnode-tu-blockperf.service" ]] ||
    fail "the BlockPerf unit was removed with Topology Updater"
  grep -q 'Could not remove every Topology Updater unit' "${output}" ||
    fail "a Topology Updater unit left in place was not reported"

  rm -f "${node_root}/units/cnode-tu-restart.timer" "${SYSTEMCTL_LOG}"
  retire_topology_updater > "${output}" 2>&1 ||
    fail "retiring Topology Updater twice failed"
  [[ ! -e "${SYSTEMCTL_LOG}" ]] ||
    fail "a second retirement touched systemd without Topology Updater units"
)

# A refresh archives the retired blockPerf.sh and logMonitor.sh and removes
# their units: unmarked ones from the earlier layout and marked ones from this
# layout, recognized by the script path in ExecStart or the owner line. A
# same-name unit for another script is left alone and reported.
run_blockperf_logmonitor_retirement_test() (
  local node_root="${TEST_ROOT}/blockperf-logmonitor-retirement"
  local output="${TEST_ROOT}/blockperf-logmonitor-retirement.out"
  local script archived_script

  mkdir -p "${node_root}/scripts/archive" "${node_root}/scripts/lib" "${node_root}/units"
  cp "${REPO_ROOT}/scripts/common-helper-scripts/lib/systemd.library" "${node_root}/scripts/lib/"
  for script in blockPerf.sh logMonitor.sh; do
    printf '%s\n' '#!/usr/bin/env bash' "# retired ${script} fixture" > "${node_root}/scripts/${script}"
  done
  printf '%s\n' '[Unit]' 'Description=Cardano Node - Block Performance' '[Service]' \
    "ExecStart=/bin/bash -l -c \"exec ${node_root}/scripts/blockPerf.sh -s\"" \
    > "${node_root}/units/cnode-tu-blockperf.service"
  printf '%s\n' '[Unit]' 'Description=Operator log monitor' '[Service]' \
    'ExecStart=/usr/local/bin/my-log-monitor' > "${node_root}/units/cnode-logmonitor.service"
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$*" >> "${SYSTEMCTL_LOG}"' > "${node_root}/systemctl"
  chmod 755 "${node_root}/systemctl"

  NODE_HOME="${node_root}"
  NODE_SERVICE="cnode"
  SYSTEMD_UNIT_DIR="${node_root}/units"
  SYSTEMCTL_BIN="${node_root}/systemctl"
  SYSTEMCTL_LOG="${node_root}/systemctl.log"
  SUDO="N"
  export SYSTEMCTL_LOG

  retire_blockperf_and_logmonitor > "${output}" 2>&1

  for script in blockPerf.sh logMonitor.sh; do
    [[ ! -e "${node_root}/scripts/${script}" ]] ||
      fail "retired ${script} remained in the active scripts folder"
    archived_script="$(
      find "${node_root}/scripts/archive" -type f -name "${script}_deprecated_*" -print -quit
    )"
    [[ -n "${archived_script}" ]] || fail "retired ${script} was not archived"
    grep -q "^# retired ${script} fixture$" "${archived_script}" ||
      fail "archived ${script} did not preserve its content"
  done
  [[ ! -e "${node_root}/units/cnode-tu-blockperf.service" ]] ||
    fail "the earlier layout's BlockPerf unit was not removed"
  grep -qx 'disable --now cnode-tu-blockperf.service' "${SYSTEMCTL_LOG}" ||
    fail "the BlockPerf unit was not stopped and disabled"
  grep -qx 'daemon-reload' "${SYSTEMCTL_LOG}" ||
    fail "systemd was not reloaded after removing the BlockPerf unit"
  [[ -f "${node_root}/units/cnode-logmonitor.service" ]] ||
    fail "a unit that does not start logMonitor.sh was removed"
  grep -q 'Could not remove the retired cnode-logmonitor.service' "${output}" ||
    fail "a logMonitor unit left in place was not reported"

  # A unit this layout wrote carries the owner line instead.
  rm -f "${SYSTEMCTL_LOG}"
  local library="${node_root}/scripts/lib/systemd.library" marker owner_prefix
  marker="$(sed -n 's/^SYSTEMD_GUILD_MARKER="\(.*\)"$/\1/p' "${library}")"
  owner_prefix="$(sed -n 's/^SYSTEMD_GUILD_OWNER_PREFIX="\(.*\)"$/\1/p' "${library}")"
  [[ -n "${marker}" && -n "${owner_prefix}" ]] || fail "could not read the managed unit markers"
  printf '%s\n' '[Unit]' 'Description=Log Monitor' '[Service]' 'ExecStart=/bin/true' \
    "${marker}" "${owner_prefix} ${node_root}/scripts/logMonitor.sh" \
    > "${node_root}/units/cnode-logmonitor.service"
  retire_blockperf_and_logmonitor > "${output}" 2>&1 ||
    fail "retiring blockPerf.sh and logMonitor.sh twice failed"
  [[ ! -e "${node_root}/units/cnode-logmonitor.service" ]] ||
    fail "a logMonitor unit with this layout's owner line was not removed"

  rm -f "${SYSTEMCTL_LOG}"
  retire_blockperf_and_logmonitor > "${output}" 2>&1 ||
    fail "retiring blockPerf.sh and logMonitor.sh a third time failed"
  [[ ! -e "${SYSTEMCTL_LOG}" ]] ||
    fail "a later retirement touched systemd without retired units"
)

run_profile_state_test
run_initial_port_seed_test
run_release_metadata_test
run_release_manifest_validation_tests
run_release_resolver_tests
run_binary_staging_test
run_common_hardware_wallet_install_test
run_cnode_signer_step_test
run_managed_installer_policy_test
run_source_checkout_test
run_transaction_tests
run_custom_script_snapshot_test
run_install_order_test
run_legacy_orchestrator_retirement_test
run_topology_updater_retirement_test
run_blockperf_logmonitor_retirement_test

printf 'cnode runtime transaction tests passed\n'
