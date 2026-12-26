#!/usr/bin/env bash
# Every binary the networks with pins of their own install, on this machine's architecture:
# the checksum matches and the binary runs and reports the pinned version. A node
# the network follows as "latest" (Musashi) is the newest release, checked
# against GitHub's digest. GITHUB_TOKEN, when set, lifts GitHub's limit for
# requests without one.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/guild-network-binaries.XXXXXX")"
trap 'rm -rf -- "${WORK}"' EXIT

case "$(uname -m)" in
  aarch64|arm64) ARCHITECTURE="linux-aarch64" ;;
  *) ARCHITECTURE="linux-x86_64" ;;
esac

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

check_component() { # $1 = binary, $2 = version, $3 = url, $4 = sha256
  local binary="$1" version="$2" url="$3" sha="$4"
  local archive="${WORK}/${sha}.tar.gz" extract="${WORK}/${sha}" found="" reported=""

  if [[ ! -f "${archive}" ]]; then
    curl --fail --silent --show-error --location --retry 2 --output "${archive}" "${url}" ||
      fail "could not download ${url}"
    [[ "$(sha256sum "${archive}" | awk '{print $1}')" == "${sha}" ]] ||
      fail "${url} does not match its pinned checksum"
    mkdir -p "${extract}"
    tar -xzf "${archive}" -C "${extract}" || fail "could not extract ${url}"
  fi
  # The cardano-cli releases name it after the architecture, such as cardano-cli-x86_64-linux.
  found="$(find "${extract}" -type f \( -name "${binary}" -o -name "${binary}-*-linux" \) | head -n 1)"
  [[ -n "${found}" ]] || fail "${url} has no ${binary}"
  chmod 0755 "${found}"
  reported="$("${found}" --version 2>&1 | head -n 1)" || fail "${binary} ${version} did not run: ${reported}"
  if [[ "${version}" == latest ]]; then
    local pattern="^${binary} [0-9]+([.][0-9]+){1,3}( |$)"
    [[ "${reported}" =~ ${pattern} ]] ||
      fail "${binary} from ${url} reports '${reported}', not a version"
    version="${reported#"${binary} "}"
    version="${version%% *}"
  else
    [[ "${reported}" == *" ${version}"* ]] ||
      fail "${binary} from ${url} reports '${reported}', expected ${version}"
  fi
  printf '  %-18s %-12s %s\n' "${binary}" "${version}" "ok"
}

# The archive of the newest release an overlay follows, as "url sha256 tag".
latest_artifact() { # $1 = overlay
  local repository selector channel releases="${WORK}/releases.json"
  repository="$(jq -er '.github' "$1")" || fail "$1 names no GitHub repository"
  selector="$(jq -er --arg arch "${ARCHITECTURE}" '.assets[$arch]' "$1")" ||
    fail "$1 has no ${ARCHITECTURE} asset selector"
  channel="$(jq -r '.channel // "stable"' "$1")"
  curl --fail --silent --show-error --location --retry 2 \
    --header "Accept: application/vnd.github+json" --config - --output "${releases}" \
    "https://api.github.com/repos/${repository}/releases?per_page=20" \
    <<< "${GITHUB_TOKEN:+header = \"Authorization: Bearer ${GITHUB_TOKEN}\"}" ||
    fail "could not list the ${repository} releases"
  jq -er --arg selector "${selector}" --arg channel "${channel}" '
    [.[] | select(.draft == false and ($channel == "any" or .prerelease == false))][0] as $release |
    [$release.assets[] | select(.name | test($selector))] |
    if length == 1 and (.[0].digest | test("^sha256:[0-9a-f]{64}$"))
    then "\(.[0].browser_download_url) \(.[0].digest | ltrimstr("sha256:")) \($release.tag_name)"
    else error("no single asset with a digest") end
  ' "${releases}" ||
    fail "the newest ${repository} release has no single ${ARCHITECTURE} archive with a digest"
}

SHARED_RELEASE="${ROOT_DIR}/files/node-implementations/cnode/release.json"
for overlay in "${ROOT_DIR}"/files/node-implementations/cnode/networks/*.json; do
  printf '%s on %s\n' "$(basename "${overlay}" .json)" "${ARCHITECTURE}"
  if [[ "$(jq -r '.version' "${overlay}")" == latest ]]; then
    read -r url sha tag <<< "$(latest_artifact "${overlay}")"
    printf '  newest release     %s\n' "${tag}"
    check_component cardano-node latest "${url}" "${sha}"
  else
    # An overlay without a node of its own installs the shared one.
    node_release="${overlay}"
    jq -e 'has("version")' "${overlay}" >/dev/null || node_release="${SHARED_RELEASE}"
    check_component cardano-node \
      "$(jq -er '.version' "${node_release}")" \
      "$(jq -er --arg arch "${ARCHITECTURE}" '.artifacts[$arch].url' "${node_release}")" \
      "$(jq -er --arg arch "${ARCHITECTURE}" '.artifacts[$arch].sha256' "${node_release}")"
  fi
  cli_release="${overlay}"
  jq -e '.companions | has("cardano-cli")' "${overlay}" >/dev/null || cli_release="${SHARED_RELEASE}"
  check_component cardano-cli \
    "$(jq -er '.companions["cardano-cli"].version' "${cli_release}")" \
    "$(jq -er --arg arch "${ARCHITECTURE}" '.companions["cardano-cli"].artifacts[$arch].url' "${cli_release}")" \
    "$(jq -er --arg arch "${ARCHITECTURE}" '.companions["cardano-cli"].artifacts[$arch].sha256' "${cli_release}")"
  if [[ "$(jq -r '.companions["cardano-db-sync"].version // empty' "${overlay}")" != "" ]]; then
    check_component cardano-db-sync \
      "$(jq -er '.companions["cardano-db-sync"].version' "${overlay}")" \
      "$(jq -er --arg arch "${ARCHITECTURE}" '.companions["cardano-db-sync"].artifacts[$arch].url' "${overlay}")" \
      "$(jq -er --arg arch "${ARCHITECTURE}" '.companions["cardano-db-sync"].artifacts[$arch].sha256' "${overlay}")"
  fi
done
printf 'network-binaries: PASS\n'
