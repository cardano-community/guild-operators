#!/usr/bin/env bash
# shellcheck disable=SC1090,SC2034,SC2154,SC2317,SC2329
# shellcheck source=/dev/null

##########################################
# User Variables - Change as desired     #
# command line flags override set values #
##########################################
#G_ACCOUNT="cardano-community"       # Override GitHub account if using a fork
#NODE_IMPLEMENTATION="cnode"         # cnode | dingo | amaru
#NETWORK="mainnet"                   # Network selected for the node implementation
#BRANCH="master"                     # Guild Operators repository branch
#NODE_PARENT="/opt/cardano"          # Parent directory for the node installation
#NODE_NAME="cnode"                   # Top-level directory/service name
#NODE_PORT=                           # Node-to-node port (Default: cnode 6000, dingo 3001, amaru 3000)
#CURL_TIMEOUT=60                     # Download timeout in seconds
#DOWNLOAD_TIMEOUT=600                # Large binary download timeout in seconds
#SUDO="Y"                            # Set to N in containers already running as root
#PACKAGE_MANAGER_OUTPUT="compact"    # compact | verbose
#GUILD_SKIP_HARDWARE_WALLET_RULES="N" # Skip host udev rules when using -s w
#
# cnode-specific variables
#CNODE_SKIP_DBSYNC_DOWNLOAD="N"      # Skip cardano-db-sync when using cnode -s d
######################################
# Do NOT modify code below           #
######################################

# Pre-release networks deploy from this branch unless a deployment has stored
# its own, and their pin updates land here (PINS_BRANCH in pins.yml).
GUILD_PRERELEASE_BRANCH="alpha"

export LANG="C.UTF-8"
export LC_ALL="${LANG}"
GUILD_DEPLOY_SNAPSHOT_CAPABLE="Y"

DISPATCHER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER_SCRIPT_PATH="${DISPATCHER_DIR}/$(basename "${BASH_SOURCE[0]}")"

if [[ -t 1 ]] && command -v tput >/dev/null 2>&1; then
  STYLE_RESET="$(tput sgr0 2>/dev/null || true)"
  STYLE_BOLD="$(tput bold 2>/dev/null || true)"
  STYLE_RED="$(tput setaf 1 2>/dev/null || true)"
  STYLE_GREEN="$(tput setaf 2 2>/dev/null || true)"
  STYLE_YELLOW="$(tput setaf 3 2>/dev/null || true)"
  STYLE_CYAN="$(tput setaf 6 2>/dev/null || true)"
else
  STYLE_RESET=""
  STYLE_BOLD=""
  STYLE_RED=""
  STYLE_GREEN=""
  STYLE_YELLOW=""
  STYLE_CYAN=""
fi

log_info() {
  printf "%s  i %s%s\n" "${STYLE_CYAN}" "$1" "${STYLE_RESET}"
}

log_warn() {
  printf "%s  ! %s%s\n" "${STYLE_YELLOW}" "$1" "${STYLE_RESET}" >&2
}

log_progress() {
  local detail="${2:-}"
  printf "  .. %s%s\n" "$1" "$([[ -n "${detail}" ]] && printf ' (%s)' "${detail}")"
}

log_ok() {
  local detail="${2:-}"
  printf "%s  OK %s%s%s\n" "${STYLE_GREEN}" "$1" "$([[ -n "${detail}" ]] && printf ' (%s)' "${detail}")" "${STYLE_RESET}"
}

err_exit() {
  printf "\n%sDeployment failed: %s%s\n" "${STYLE_RED}" "${1:-unknown error}" "${STYLE_RESET}" >&2
  exit 1
}

dispatcher_package_output_summary() {
  local output_file="$1"
  local line=""
  local packages=""

  while IFS= read -r line; do
    [[ -n "${line}" ]] &&
      log_info "Package transaction: ${line}"
  done < <(
    awk '
      function emit(value) {
        if (!seen[value]++) {
          print value
        }
      }
      {
        sub(/\r$/, "")
        sub(/^[[:space:]]+/, "")
      }
      /^[0-9]+ upgraded, [0-9]+ newly installed, [0-9]+ to remove/ {
        emit($0)
      }
      /^(Install|Upgrade|Remove|Downgrade|Reinstall)[[:space:]]+[0-9]+ Package(s)?([[:space:](]|$)/ {
        emit($0)
      }
      /^(Installing|Upgrading|Reinstalling|Replacing|Removing|Downgrading|Skipping):[[:space:]]+[0-9]+ package(s)?([[:space:](]|$)/ {
        emit($0)
      }
      /^(Nothing to do|All packages are up to date)[.!]?$/ {
        emit($0)
      }
    ' "${output_file}"
  )

  packages="$(
    awk '
      function remember(value) {
        sub(/^[[:space:]]+/, "", value)
        sub(/[,:][[:space:]]*$/, "", value)
        if (value != "" && !seen[value]++) {
          names[++count] = value
        }
      }
      {
        sub(/\r$/, "")
      }
      $1 == "Setting" && $2 == "up" {
        remember($3)
        next
      }
      $1 == "Removing" {
        remember($2)
        next
      }
      /^(Dependency )?(Installed|Updated|Upgraded|Removed|Downgraded|Reinstalled):[[:space:]]*$/ {
        result_section = 1
        next
      }
      /^(Installing|Upgrading|Reinstalling|Replacing|Removing|Downgrading)( dependencies| weak dependencies)?:[[:space:]]*$/ {
        result_section = 1
        next
      }
      result_section && /^[[:space:]]+/ {
        remember($1)
        next
      }
      result_section {
        result_section = 0
      }
      /^(Dependency )?(Installed|Updated|Upgraded|Removed|Downgraded|Reinstalled):[[:space:]]+[^[:space:]]/ {
        value = $0
        sub(/^[^:]+:[[:space:]]*/, "", value)
        split(value, fields, /[[:space:]]+/)
        remember(fields[1])
      }
      END {
        limit = count < 12 ? count : 12
        for (i = 1; i <= limit; i++) {
          printf "%s%s", (i > 1 ? ", " : ""), names[i]
        }
        if (count > limit) {
          printf " (+%d more)", count - limit
        }
      }
    ' "${output_file}"
  )"
  [[ -z "${packages}" ]] ||
    log_info "Changed packages: ${packages}"

  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    case "${line}" in
      N:*) log_info "${line}" ;;
      *) log_warn "${line}" ;;
    esac
  done < <(
    awk '
      {
        sub(/\r$/, "")
        sub(/^[[:space:]]+/, "")
        normalized = tolower($0)
        if ($0 ~ /^[NWE]:/ || normalized ~ /^(warning:|error:|dpkg: warning:|debconf:|failed to )/) {
          if (!seen[$0]++) {
            if (++count <= 12) {
              print
            } else {
              omitted++
            }
          }
        }
      }
      END {
        if (omitted > 0) {
          printf "W: %d additional package-manager notices omitted; use verbose output to inspect them.\n", omitted
        }
      }
    ' "${output_file}"
  )
}

dispatcher_package_failure_summary() {
  local label="$1"
  local status="$2"
  local output_file="$3"
  local line=""
  local diagnostics=""

  log_warn "${label} failed (exit ${status})."
  diagnostics="$(
    awk '
      {
        sub(/\r$/, "")
        normalized = tolower($0)
        if ($0 ~ /^(E:|Err:)/ || normalized ~ /(^|[^[:alpha:]])(error|failed|failure|unable|cannot|could not|no match for argument|conflict|gpg error)([^[:alpha:]]|$)/) {
          if (!seen[$0]++) {
            if (++count <= 12) {
              print
            } else {
              omitted++
            }
          }
        }
      }
      END {
        if (omitted > 0) {
          printf "[%d additional diagnostic lines omitted]\n", omitted
        }
      }
    ' "${output_file}"
  )"

  if [[ -n "${diagnostics}" ]]; then
    printf "  Package-manager diagnostics:\n" >&2
    while IFS= read -r line; do
      printf "    %s\n" "${line}" >&2
    done <<< "${diagnostics}"
  fi

  printf "  Last 20 output lines:\n" >&2
  tail -n 20 "${output_file}" |
    while IFS= read -r line; do
      printf "    %s\n" "${line%$'\r'}" >&2
    done
  printf "  Full output: %s\n" "${output_file}" >&2
}

dispatcher_run_package_command() {
  local label="$1"
  local output_file=""
  local status=0
  shift

  [[ $# -gt 0 ]] || {
    log_warn "No command was provided for ${label}."
    return 2
  }

  if [[ "${PACKAGE_MANAGER_OUTPUT:-compact}" == "verbose" ]]; then
    "$@"
    return
  fi

  if ! output_file="$(
    umask 077
    mktemp "${TMPDIR:-/tmp}/guild-package-output.XXXXXX"
  )"; then
    log_warn "Could not create a compact output buffer; showing ${label} output."
    "$@"
    return
  fi

  if "$@" > "${output_file}" 2>&1; then
    dispatcher_package_output_summary "${output_file}"
    rm -f -- "${output_file}"
    return 0
  else
    status=$?
  fi

  dispatcher_package_failure_summary "${label}" "${status}" "${output_file}"
  return "${status}"
}

dispatcher_directory_has_entries() {
  local directory="${1:-}"
  local first_entry=""

  [[ -d "${directory}" ]] || return 1
  first_entry="$(find "${directory}" -mindepth 1 -print -quit 2>/dev/null)"
  [[ -n "${first_entry}" ]]
}

dispatcher_systemd_unit_installed() {
  local unit_name="${1:-}"
  local unit_directory="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"

  [[ "${unit_name}" =~ ^[A-Za-z0-9_.@:-]+[.]service$ ]] || return 1
  [[ -f "${unit_directory}/${unit_name}" &&
     ! -L "${unit_directory}/${unit_name}" ]]
}

# Printed by an experimental implementation's profile before it deploys to mainnet.
dispatcher_mainnet_notice() {
  log_warn "${1:-This node} is still under heavy development. Try it on preview or preprod first; running it on mainnet is at your own responsibility."
}

# Print the curl config that sends GUILD_GITHUB_TOKEN with a GitHub API request,
# or nothing when it isn't set. Returns 1 for a malformed token.
# Without a token GitHub allows 60 API requests an hour per IP address, which
# hosts sharing an address, such as CI runners, can use up. Pass the output to
# curl with `--config -` on stdin, so the token never shows in the process list;
# curl doesn't pass it on to another host on a redirect.
dispatcher_github_api_config() {
  [[ -n "${GUILD_GITHUB_TOKEN:-}" ]] || return 0
  # Token formats change, so refuse only what would break the quoted header.
  [[ "${GUILD_GITHUB_TOKEN}" != *[[:space:][:cntrl:]\"\\]* ]] || return 1
  printf 'header = "Authorization: Bearer %s"\n' "${GUILD_GITHUB_TOKEN}"
}

# Resolve the newest published GitHub release of $2 and its one asset matching
# the selector $3. Channel $4 is "any" (the default, prereleases included) or
# "stable" (prereleases skipped).
dispatcher_resolve_github_release() {
  local component="$1"
  local repository="$2"
  local selector="$3"
  local channel="${4:-any}"
  local api_url api_config="" response_file resolved_line expected_url digest

  DISPATCHER_RELEASE_TAG=""
  DISPATCHER_RELEASE_VERSION=""
  DISPATCHER_RELEASE_ASSET=""
  DISPATCHER_RELEASE_URL=""
  DISPATCHER_RELEASE_SHA256=""
  DISPATCHER_RELEASE_PRERELEASE=""
  DISPATCHER_RELEASE_PUBLISHED_AT=""

  [[ "${component}" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || {
    err_exit "Invalid component name supplied to the GitHub release resolver."
    return 1
  }
  [[ "${repository}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || {
    err_exit "Invalid GitHub repository configured for ${component}."
    return 1
  }
  [[ -n "${selector}" && "${selector}" != *$'\n'* &&
     "${selector}" != *$'\r'* && "${selector}" != *$'\t'* ]] || {
    err_exit "Invalid release-asset selector configured for ${component}."
    return 1
  }
  [[ "${channel}" == "any" || "${channel}" == "stable" ]] || {
    err_exit "Unsupported release channel '${channel}' for ${component}."
    return 1
  }

  api_url="https://api.github.com/repos/${repository}/releases?per_page=100"
  response_file="$(
    umask 077
    mktemp "${TMPDIR:-/tmp}/guild-${component}-release-api.XXXXXX"
  )" || {
    err_exit "Could not stage GitHub release metadata for ${component}."
    return 1
  }

  api_config="$(dispatcher_github_api_config)" || {
    rm -f -- "${response_file}"
    err_exit "GUILD_GITHUB_TOKEN is not a valid GitHub token."
    return 1
  }

  if ! curl --fail --silent --show-error --location \
    --connect-timeout "${CURL_TIMEOUT:-20}" \
    --max-time "${CURL_TIMEOUT:-60}" \
    --header "Accept: application/vnd.github+json" \
    --header "X-GitHub-Api-Version: 2022-11-28" \
    --config - \
    "${api_url}" --output "${response_file}" <<< "${api_config}"; then
    rm -f -- "${response_file}"
    err_exit "Could not resolve the newest published ${component} release from GitHub."
    return 1
  fi

  if ! resolved_line="$(
    jq -er --arg selector "${selector}" --arg channel "${channel}" '
      [
        .[] |
        select(
          .draft == false and
          (.prerelease | type) == "boolean" and
          ($channel == "any" or .prerelease == false) and
          (.published_at | type) == "string" and
          (.published_at | length) > 0
        )
      ] |
      sort_by(.published_at) |
      last as $release |
      if ($release | type) != "object" or
         ($release.tag_name | type) != "string" or
         ($release.tag_name | length) == 0 or
         ($release.assets | type) != "array"
      then
        error("no published release")
      else
        [
          $release.assets[] |
          select(
            .state == "uploaded" and
            (.name | type) == "string" and
            (.name | test($selector))
          )
        ] as $matches |
        if ($matches | length) != 1 then
          error("asset selector did not match exactly one uploaded asset")
        else
          $matches[0] as $asset |
          if ($asset.browser_download_url | type) != "string" or
             ($asset.digest | type) != "string" or
             ($asset.size | type) != "number" or
             $asset.size <= 0
          then
            error("selected asset metadata is incomplete")
          else
            [
              $release.tag_name,
              $asset.name,
              $asset.browser_download_url,
              $asset.digest,
              ($release.prerelease | tostring),
              $release.published_at
            ] | @tsv
          end
        end
      end
    ' "${response_file}" 2>/dev/null
  )"; then
    rm -f -- "${response_file}"
    err_exit "Newest ${component} release metadata did not select exactly one valid asset."
    return 1
  fi
  rm -f -- "${response_file}"

  IFS=$'\t' read -r DISPATCHER_RELEASE_TAG DISPATCHER_RELEASE_ASSET \
    DISPATCHER_RELEASE_URL digest DISPATCHER_RELEASE_PRERELEASE \
    DISPATCHER_RELEASE_PUBLISHED_AT <<< "${resolved_line}"
  [[ "${DISPATCHER_RELEASE_TAG}" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || {
    err_exit "Newest ${component} release returned an unsafe tag."
    return 1
  }
  [[ "${DISPATCHER_RELEASE_ASSET}" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ &&
     "${DISPATCHER_RELEASE_ASSET}" != "." &&
     "${DISPATCHER_RELEASE_ASSET}" != ".." ]] || {
    err_exit "Newest ${component} release returned an unsafe asset filename."
    return 1
  }
  expected_url="https://github.com/${repository}/releases/download/${DISPATCHER_RELEASE_TAG}/${DISPATCHER_RELEASE_ASSET}"
  [[ "${DISPATCHER_RELEASE_URL}" == "${expected_url}" ]] || {
    err_exit "Newest ${component} asset URL does not match its repository, tag, and filename."
    return 1
  }
  [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] || {
    err_exit "Newest ${component} asset does not publish a valid GitHub SHA-256 digest."
    return 1
  }
  DISPATCHER_RELEASE_VERSION="${DISPATCHER_RELEASE_TAG#v}"
  [[ "${DISPATCHER_RELEASE_VERSION}" =~ ^[0-9][A-Za-z0-9._+-]*$ ]] || {
    err_exit "Newest ${component} release returned an unsupported version tag."
    return 1
  }
  DISPATCHER_RELEASE_SHA256="${digest#sha256:}"
}

dispatcher_usage() {
  cat <<-EOF

	Usage: guild-deploy.sh [-g account] [-i <cnode|dingo|amaru>] [-n <network>] [-p path] [-t name] [-b branch] [-s flags]

	Common Guild Operators deployment entrypoint.

	-g    GitHub account that owns the Guild Operators repository (Default: stored deployment account, then cardano-community)
	-i    Node implementation (Default: cnode)
	-n    Network. cnode defaults to mainnet; alternate implementations require an explicit supported network
	-p    Parent path below which the top-level folder is created (Default: /opt/cardano)
	-t    Alternate top-level folder/service name (Default: selected implementation)
	      Without -p and -t, the copy installed as <target>/scripts/guild-deploy.sh
	      defaults to its own <target> and implementation
	-b    Guild Operators repository branch (Default: stored deployment branch, then master;
	      the pre-release networks dijkstra and musashi use their own default branch)
	-C    Check only: report what this run would do, including any binary move, and change nothing
	-s    Selective install flags. All implementations:
	        p  runtime OS prerequisites
	        d  selected node implementation binaries
	        f  force configuration overwrite (backups are kept)
	        u  update the kept configuration in place for this release (backups are kept)
	        s  force helper-script overwrite
	        w  cardano-hw-cli and host device rules
	        x  Cardano Signer (newest release, 1.24.0 or newer)
	      cnode and Amaru (Dingo rejects this):
	        r  openBlockPerf
	      cnode only (dingo and amaru reject these):
	        b  Haskell build toolchain (GHCup, GHC, Cabal, secp256k1, blst)
	        l  libsodium fork for source builds
	        m  Mithril signer and client
	        c  CNCLI
	        o  Ogmios
	      Unsupported flags fail explicitly.
	-h    Show this help

	Package-manager output is compact by default. Set
	PACKAGE_MANAGER_OUTPUT=verbose to stream it without filtering.
	Set GUILD_DEPLOY_STRICT_REF=Y to reject a missing selected ref instead
	of falling back to master.

	Examples:
	  ./guild-deploy.sh -n mainnet -s pd
	  ./guild-deploy.sh -g my-guild-fork -n mainnet
	  ./guild-deploy.sh -i dingo -n preprod -s pd
	  ./guild-deploy.sh -i amaru -n preview -t amaru-preview -s pd

	EOF
}

deployment_json_get() {
  local file="$1"
  local key="$2"
  [[ -s "${file}" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -er --arg key "${key}" '.[$key] // empty' "${file}" 2>/dev/null
    return
  fi
  sed -nE \
    -e 's/^[[:space:]]*"'"${key}"'"[[:space:]]*:[[:space:]]*"([^"]*)".*$/\1/p' \
    -e 's/^[[:space:]]*"'"${key}"'"[[:space:]]*:[[:space:]]*([0-9]+|true|false)[[:space:]]*,?.*$/\1/p' \
    "${file}" | head -n 1
}

validate_implementation() {
  case "$1" in
    cnode|dingo|amaru) return 0 ;;
    *) return 1 ;;
  esac
}

validate_branch_name() {
  local branch="$1"
  local component
  local -a components

  [[ "${branch}" =~ ^[A-Za-z0-9_][A-Za-z0-9._/-]*$ ]] || return 1
  [[ "${branch}" != */ &&
     "${branch}" != *..* &&
     "${branch}" != *//* &&
     "${branch}" != *@\{* &&
     "${branch}" != "@" &&
     "${branch}" != *. ]] || return 1
  IFS='/' read -r -a components <<< "${branch}"
  for component in "${components[@]}"; do
    [[ -n "${component}" &&
       "${component}" != .* &&
       "${component}" != *.lock ]] || return 1
  done
}

validate_account_name() {
  [[ "$1" =~ ^[A-Za-z0-9_.-]+$ ]]
}

dispatcher_source_relative_path_valid() {
  local relative_path="${1:-}"
  local component
  local -a components

  [[ -n "${relative_path}" &&
     "${relative_path}" != /* &&
     "${relative_path}" != *$'\n'* &&
     "${relative_path}" != *$'\r'* ]] || return 1
  IFS='/' read -r -a components <<< "${relative_path}"
  for component in "${components[@]}"; do
    [[ -n "${component}" &&
       "${component}" != "." &&
       "${component}" != ".." ]] || return 1
  done
}

dispatcher_source_path() {
  local relative_path="${1:-}"
  local current_path="${GIT_SOURCE_ROOT:-}"
  local component
  local repository_root=""
  local source_root=""
  local -a components

  dispatcher_source_relative_path_valid "${relative_path}" || return 2
  [[ -n "${current_path}" &&
     "${current_path}" = /* &&
     -d "${current_path}" &&
     ! -L "${current_path}" ]] || return 2
  source_root="$(cd -- "${current_path}" && pwd -P)" || return 2
  current_path="${source_root}"

  IFS='/' read -r -a components <<< "${relative_path}"
  for component in "${components[@]}"; do
    current_path="${current_path}/${component}"
    [[ ! -L "${current_path}" ]] || return 2
  done
  [[ -f "${current_path}" ]] || return 1
  repository_root="$(git -C "${source_root}" rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "${repository_root}" && "${repository_root}" = "${source_root}" ]]; then
    git -C "${source_root}" ls-files --error-unmatch \
      -- "${relative_path}" >/dev/null 2>&1 || return 2
  fi
  printf '%s\n' "${current_path}"
}

# Resolve a tracked source directory without following symbolic links. Directory
# payloads are kept separate from dispatcher_source_path so regular file
# callers retain their deliberately small contract.
dispatcher_source_directory() {
  local relative_path="${1:-}"
  local current_path="${GIT_SOURCE_ROOT:-}"
  local component
  local repository_root=""
  local source_root=""
  local -a components

  dispatcher_source_relative_path_valid "${relative_path}" || return 2
  [[ -n "${current_path}" &&
     "${current_path}" = /* &&
     -d "${current_path}" &&
     ! -L "${current_path}" ]] || return 2
  source_root="$(cd -- "${current_path}" && pwd -P)" || return 2
  current_path="${source_root}"

  IFS='/' read -r -a components <<< "${relative_path}"
  for component in "${components[@]}"; do
    current_path="${current_path}/${component}"
    [[ ! -L "${current_path}" ]] || return 2
  done
  [[ -d "${current_path}" ]] || return 1
  repository_root="$(git -C "${source_root}" rev-parse --show-toplevel 2>/dev/null || true)"
  if [[ -n "${repository_root}" && "${repository_root}" = "${source_root}" ]]; then
    [[ -n "$(git -C "${source_root}" ls-files -- "${relative_path}")" ]] || return 2
  fi
  printf '%s\n' "${current_path}"
}

dispatcher_source_copy() {
  local relative_path="${1:-}"
  local destination="${2:-}"
  local source_path=""

  [[ -n "${destination}" ]] || return 2
  source_path="$(dispatcher_source_path "${relative_path}")" || {
    log_warn "Guild source payload is missing or unsafe: ${relative_path:-empty path}"
    return 1
  }
  cp -- "${source_path}" "${destination}"
}

dispatcher_preflight_source_payloads() {
  local relative_path=""
  local source_path=""

  for relative_path in "$@"; do
    source_path="$(dispatcher_source_path "${relative_path}")" || {
      log_warn "Required Guild source payload is missing or unsafe: ${relative_path}"
      return 1
    }
    [[ -s "${source_path}" ]] || {
      log_warn "Required Guild source payload is empty: ${relative_path}"
      return 1
    }
  done
}

dispatcher_preflight_shell_payloads() {
  local relative_path=""
  local source_path=""
  local bash_bin="${GUILD_DEPLOY_PREFLIGHT_BASH_BIN:-bash}"

  for relative_path in "$@"; do
    source_path="$(dispatcher_source_path "${relative_path}")" || {
      log_warn "Required Guild shell payload is missing or unsafe: ${relative_path}"
      return 1
    }
    [[ -s "${source_path}" ]] || {
      log_warn "Required Guild shell payload is empty: ${relative_path}"
      return 1
    }
    "${bash_bin}" -n "${source_path}" || {
      log_warn "Required Guild shell payload failed validation: ${relative_path}"
      return 1
    }
  done
}

dispatcher_preflight_json_payloads() {
  local relative_path=""
  local source_path=""

  command -v jq >/dev/null 2>&1 || {
    log_warn "jq is required to validate Guild JSON payloads; re-run with -s p."
    return 1
  }
  for relative_path in "$@"; do
    source_path="$(dispatcher_source_path "${relative_path}")" || {
      log_warn "Required Guild JSON payload is missing or unsafe: ${relative_path}"
      return 1
    }
    jq -e 'type == "object"' "${source_path}" >/dev/null 2>&1 || {
      log_warn "Required Guild JSON payload failed validation: ${relative_path}"
      return 1
    }
  done
}

# dispatcher_render_release_metadata <implementation> <destination>: write the
# node type's release.json, with what the network's overlay pins differently. A
# null entry removes a component the network has no build of. An overlay whose
# node is "latest" replaces release.json's node archives with the release to follow.
dispatcher_render_release_metadata() {
  local manifests="files/node-implementations/$1" destination="$2"
  local release="" overlay="" status=0

  release="$(dispatcher_source_path "${manifests}/release.json")" || return 1
  overlay="$(dispatcher_source_path "${manifests}/networks/${NETWORK}.json")" || status=$?
  case "${status}" in
    0)
      jq -s '
        (.[0] * .[1]) |
        .companions |= with_entries(select(.value != null)) |
        if .version == "latest" then del(.artifacts) else . end
      ' "${release}" "${overlay}" > "${destination}"
      ;;
    1) cat -- "${release}" > "${destination}" ;; # no overlay for this network
    *) return 1 ;;
  esac
}

dispatcher_common_tools_manifest() {
  dispatcher_source_path "files/node-implementations/common/release.json"
}

dispatcher_validate_common_tools_manifest() {
  local manifest="${1:-}"

  [[ -f "${manifest}" && ! -L "${manifest}" && -s "${manifest}" ]] ||
    return 1
  jq -e '
    def strict_https:
      type == "string" and test("\\Ahttps://[^[:space:]]+\\z");
    def concrete_version:
      type == "string" and test("\\A[0-9]+([.][0-9]+){1,3}\\z");
    def sha256:
      type == "string" and test("\\A[0-9a-f]{64}\\z");
    def artifact:
      keys == ["sha256", "url"] and
      (.url | strict_https) and
      (.sha256 | sha256);
    def artifact_map:
      keys == ["linux-aarch64", "linux-x86_64"] and
      all(.[]; artifact);
    def anchored_selector:
      type == "string" and
      length > 2 and
      startswith("^") and
      endswith("$") and
      (test("[[:cntrl:]]") | not);
    # Cardano Signer follows its newest stable release from this repository,
    # no older than minimumVersion. Every other common tool is pinned.
    def latest_signer:
      keys == ["assets", "github", "minimumVersion", "version"] and
      .version == "latest" and
      .github == "gitmachtl/cardano-signer" and
      (.minimumVersion | concrete_version) and
      (.assets | keys == ["linux-aarch64", "linux-x86_64"]) and
      all(.assets[]; anchored_selector);
    def hardware_wallet_rules:
      keys == ["ledger", "trezor"] and
      (.ledger | artifact) and
      (.trezor | artifact) and
      (.ledger.url |
        test("\\Ahttps://raw\\.githubusercontent\\.com/LedgerHQ/udev-rules/[0-9a-f]{40}/add_udev_rules\\.sh\\z")) and
      .trezor.url == "https://data.trezor.io/udev/51-trezor.rules";
    def managed_installer:
      keys == ["installer", "version"] and
      (.version == "latest" or (.version | concrete_version)) and
      (.installer | artifact) and
      (.installer.url |
        type == "string" and
        test("\\Ahttps://raw\\.githubusercontent\\.com/cardano-foundation/openblockperf/[0-9a-f]{40}/blockperf-install\\.sh\\z"));
    keys == ["managedInstallers", "schemaVersion", "scope", "supportArtifacts", "tools"] and
    .schemaVersion == 1 and
    .scope == "guild-tools" and
    (.tools | keys == ["cardano-hw-cli", "cardano-signer"]) and
    (.tools["cardano-hw-cli"] |
      keys == ["artifacts", "version"] and
      (.version | concrete_version) and
      (.artifacts | artifact_map)) and
    (.tools["cardano-signer"] | latest_signer) and
    (.managedInstallers | keys == ["openblockperf"]) and
    (.managedInstallers.openblockperf | managed_installer) and
    (.supportArtifacts | keys == ["hardwareWalletRules"]) and
    (.supportArtifacts.hardwareWalletRules | hardware_wallet_rules)
  ' "${manifest}" >/dev/null
}

dispatcher_common_architecture() {
  case "$(uname -m)" in
    x86_64|amd64) printf 'linux-x86_64\n' ;;
    aarch64|arm64) printf 'linux-aarch64\n' ;;
    *) return 1 ;;
  esac
}

dispatcher_privileged() {
  if [[ -n "${sudo:-}" ]]; then
    ${sudo} "$@"
  elif [[ "${SUDO:-Y}" == "Y" ]]; then
    sudo "$@"
  else
    "$@"
  fi
}

# Make the folders above a deployment that aren't there yet, and let only their
# owner write to them: Dingo refuses to bootstrap below a folder that group or
# other users can write to. A umask can't see to that: a default ACL on the folder
# above overrides it, as on GitHub's runners, and sudo may set its own. A folder
# that is already there keeps its mode, since other users may share it.
dispatcher_make_parent_folders() { # $1 = deployment folder
  local folder
  local -a missing=()

  folder="$(dirname -- "$1")"
  while [[ ! -e "${folder}" && ! -L "${folder}" ]]; do
    missing=("${folder}" "${missing[@]}")
    folder="$(dirname -- "${folder}")"
  done
  for folder in "${missing[@]}"; do
    # Made in the meantime, or the same folder by another name, as in a/../b.
    [[ ! -d "${folder}" ]] || continue
    dispatcher_privileged mkdir -- "${folder}" || return 1
    dispatcher_privileged chmod go-w "${folder}" || return 1
  done
}

dispatcher_install_hardware_wallet_rules() (
  local manifest="${1:-}"
  local release_data=""
  local ledger_url="" ledger_sha="" trezor_url="" trezor_sha=""
  local staging_dir="" ledger_file="" trezor_file="" actual_sha=""
  local rule_owner="" changed="N"

  if [[ "${GUILD_SKIP_HARDWARE_WALLET_RULES:-N}" == "Y" ]]; then
    log_info "Skipped hardware-wallet udev rules; device permissions are managed by the host."
    return 0
  fi
  if [[ -L "/etc/udev/rules.d/20-hw1.rules" ||
        -L "/etc/udev/rules.d/51-trezor.rules" ]]; then
    log_warn "Hardware-wallet udev rule targets must not be symbolic links."
    return 1
  fi
  [[ ! -f "/etc/udev/rules.d/20-hw1.rules" ||
     ! -f "/etc/udev/rules.d/51-trezor.rules" ]] || return 0
  dispatcher_validate_common_tools_manifest "${manifest}" || {
    log_warn "Invalid common Guild tool metadata: ${manifest:-missing}"
    return 1
  }
  command -v udevadm >/dev/null 2>&1 || {
    log_warn "udevadm is required to install hardware-wallet device rules; re-run with -s p."
    return 1
  }
  rule_owner="$(id -un 2>/dev/null)" || {
    log_warn "Could not resolve the hardware-wallet rule owner."
    return 1
  }
  [[ "${rule_owner}" =~ ^[A-Za-z0-9._-]+$ ]] || {
    log_warn "The hardware-wallet rule owner is unsafe: ${rule_owner}"
    return 1
  }
  release_data="$(
    jq -er '
      .supportArtifacts.hardwareWalletRules |
      [.ledger.url, .ledger.sha256, .trezor.url, .trezor.sha256] | @tsv
    ' "${manifest}"
  )" || return 1
  IFS=$'\t' read -r ledger_url ledger_sha trezor_url trezor_sha \
    <<< "${release_data}"

  staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/guild-hardware-rules.XXXXXX")" ||
    return 1
  trap 'rm -rf -- "${staging_dir}"' EXIT
  ledger_file="${staging_dir}/add_udev_rules.sh"
  trezor_file="${staging_dir}/51-trezor.rules"

  if [[ ! -f "/etc/udev/rules.d/20-hw1.rules" ]]; then
    curl --fail --silent --show-error --location \
      --connect-timeout "${CURL_TIMEOUT:-20}" \
      --max-time "${DOWNLOAD_TIMEOUT:-600}" \
      "${ledger_url}" --output "${ledger_file}" || return 1
    actual_sha="$(sha256sum "${ledger_file}" | awk '{print $1}')" || return 1
    [[ "${actual_sha}" == "${ledger_sha}" ]] || {
      log_warn "Ledger udev installer failed SHA-256 verification."
      return 1
    }
    bash -n "${ledger_file}" >/dev/null 2>&1 || {
      log_warn "Ledger udev installer failed shell validation."
      return 1
    }
    dispatcher_privileged bash "${ledger_file}" >/dev/null 2>&1 || return 1
    dispatcher_privileged sed \
      -e "s@TAG+=\"uaccess\"@OWNER=\"${rule_owner}\", TAG+=\"uaccess\"@g" \
      -i /etc/udev/rules.d/20-hw1.rules || return 1
    log_info "Installed checksum-verified Ledger udev rules."
    changed="Y"
  fi

  if [[ ! -f "/etc/udev/rules.d/51-trezor.rules" ]]; then
    curl --fail --silent --show-error --location \
      --connect-timeout "${CURL_TIMEOUT:-20}" \
      --max-time "${DOWNLOAD_TIMEOUT:-600}" \
      "${trezor_url}" --output "${trezor_file}" || return 1
    actual_sha="$(sha256sum "${trezor_file}" | awk '{print $1}')" || return 1
    [[ "${actual_sha}" == "${trezor_sha}" ]] || {
      log_warn "Trezor udev rules failed SHA-256 verification."
      return 1
    }
    dispatcher_privileged install -m 0644 "${trezor_file}" \
      /etc/udev/rules.d/51-trezor.rules || return 1
    dispatcher_privileged sed \
      -e "s@TAG+=\"uaccess\"@OWNER=\"${rule_owner}\", TAG+=\"uaccess\"@g" \
      -i /etc/udev/rules.d/51-trezor.rules || return 1
    log_info "Installed checksum-verified Trezor udev rules."
    changed="Y"
  fi

  if [[ "${changed}" == "Y" ]]; then
    dispatcher_privileged udevadm control --reload-rules >/dev/null 2>&1 || return 1
    dispatcher_privileged udevadm trigger >/dev/null 2>&1 || return 1
  fi
)

dispatcher_install_cardano_hw_cli() (
  set -e
  local manifest="" architecture="" release_data=""
  local version="" url="" expected_sha="" actual_sha=""
  local staging_dir="" archive="" extract_dir="" payload_root=""
  local payload="" payload_name="" version_output="" installed_version=""
  local install_stage=""
  local -a payload_names

  for required_command in \
    awk bash curl find head id install jq mkdir mktemp mv rm rmdir sed \
    sha256sum tar tr uname wc; do
    command -v "${required_command}" >/dev/null 2>&1 ||
      err_exit "Required command '${required_command}' is missing; re-run with -s p."
  done
  manifest="$(dispatcher_common_tools_manifest)" ||
    err_exit "Common Guild tool metadata is missing from the source snapshot."
  dispatcher_validate_common_tools_manifest "${manifest}" ||
    err_exit "Invalid common Guild tool metadata: ${manifest}"
  architecture="$(dispatcher_common_architecture)" ||
    err_exit "Unsupported cardano-hw-cli architecture: $(uname -m)"
  release_data="$(
    jq -er --arg arch "${architecture}" '
      .tools["cardano-hw-cli"] as $tool |
      [$tool.version, $tool.artifacts[$arch].url,
       $tool.artifacts[$arch].sha256] | @tsv
    ' "${manifest}"
  )" || err_exit "Could not resolve cardano-hw-cli for ${architecture}."
  IFS=$'\t' read -r version url expected_sha <<< "${release_data}"

  log_progress "Downloading cardano-hw-cli" "${version}"
  staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/guild-cardano-hw-cli.XXXXXX")" ||
    err_exit "Could not create a private cardano-hw-cli staging directory."
  trap '[[ -z "${install_stage}" ]] || rm -rf -- "${install_stage}"; rm -rf -- "${staging_dir}"' EXIT
  archive="${staging_dir}/cardano-hw-cli.tar.gz"
  extract_dir="${staging_dir}/extract"
  mkdir "${extract_dir}"
  curl --fail --silent --show-error --location \
    --connect-timeout "${CURL_TIMEOUT:-20}" \
    --max-time "${DOWNLOAD_TIMEOUT:-600}" \
    "${url}" --output "${archive}" ||
    err_exit "Could not download cardano-hw-cli ${version}."
  actual_sha="$(sha256sum "${archive}" | awk '{print $1}')" ||
    err_exit "Could not calculate the cardano-hw-cli archive checksum."
  [[ "${actual_sha}" == "${expected_sha}" ]] ||
    err_exit "cardano-hw-cli ${version} failed SHA-256 verification."
  tar -xzf "${archive}" -C "${extract_dir}" ||
    err_exit "Could not extract cardano-hw-cli ${version}."
  payload_root="${extract_dir}/cardano-hw-cli"
  payload_names=(HID_hidraw.node HID.node cardano-hw-cli)
  [[ -z "$(find "${extract_dir}" -type l -print -quit)" &&
     -z "$(find "${payload_root}" -mindepth 1 -maxdepth 1 ! -type f -print -quit)" &&
     "$(find "${payload_root}" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d '[:space:]')" == "3" ]] ||
    err_exit "The verified cardano-hw-cli archive contains unsafe payload entries."
  for payload_name in "${payload_names[@]}"; do
    [[ -f "${payload_root}/${payload_name}" &&
       ! -L "${payload_root}/${payload_name}" ]] ||
      err_exit "The verified cardano-hw-cli archive has an unexpected layout."
  done
  version_output="$("${payload_root}/cardano-hw-cli" version 2>&1)" ||
    err_exit "The staged cardano-hw-cli executable could not be started."
  installed_version="$(
    sed -nE 's/^Cardano HW CLI Tool version v?([^[:space:]]+).*$/\1/p' \
      <<< "${version_output}" | head -n 1
  )"
  [[ "${installed_version}" == "${version}" ]] ||
    err_exit "Staged cardano-hw-cli reported '${installed_version:-unknown}', expected ${version}."

  mkdir -p "${NODE_HOME}/bin" ||
    err_exit "Could not prepare ${NODE_HOME}/bin."
  install_stage="$(mktemp -d "${NODE_HOME}/bin/.cardano-hw-cli.install.XXXXXX")" ||
    err_exit "Could not stage cardano-hw-cli in ${NODE_HOME}/bin."
  for payload_name in "${payload_names[@]}"; do
    payload="${payload_root}/${payload_name}"
    install -m 0755 "${payload}" "${install_stage}/${payload_name}" ||
      err_exit "Could not stage ${payload_name}."
  done
  for payload_name in "${payload_names[@]}"; do
    mv -f -- "${install_stage}/${payload_name}" \
      "${NODE_HOME}/bin/${payload_name}" ||
      err_exit "Could not install ${payload_name}."
  done
  rmdir "${install_stage}"
  install_stage=""

  dispatcher_install_hardware_wallet_rules "${manifest}" ||
    err_exit "Could not install hardware-wallet device rules."
  log_ok "Deployed cardano-hw-cli" "${version}"
)

# Cardano Signer, which CNTools runs for Catalyst (CIP-36) keys and Calidus
# (CIP-88) registrations: the newest stable GitHub release, no older than the
# common manifest's minimumVersion. Only the archive's top-level
# cardano-signer file is extracted; it is staged in ${NODE_HOME}/bin, must
# report the release's version, and then replaces the installed copy in one
# rename.
dispatcher_install_cardano_signer() (
  local manifest="" architecture="" repository="" selector="" minimum=""
  local version="" actual_sha="" staging_dir="" archive="" extract_dir=""
  local member_list="" member="" install_stage="" version_output=""
  local target="" cabal_copy=""

  for required_command in \
    awk curl find grep install jq mkdir mktemp mv rm rmdir sha256sum sort \
    tar timeout tr uname wc; do
    command -v "${required_command}" >/dev/null 2>&1 ||
      err_exit "Required command '${required_command}' is missing; re-run with -s p."
  done
  manifest="$(dispatcher_common_tools_manifest)" ||
    err_exit "Common Guild tool metadata is missing from the source snapshot."
  dispatcher_validate_common_tools_manifest "${manifest}" ||
    err_exit "Invalid common Guild tool metadata: ${manifest}"
  architecture="$(dispatcher_common_architecture)" ||
    err_exit "Unsupported Cardano Signer architecture: $(uname -m)"
  repository="$(jq -er '.tools["cardano-signer"].github' "${manifest}")" ||
    err_exit "Could not read the Cardano Signer repository."
  selector="$(jq -er --arg arch "${architecture}" \
    '.tools["cardano-signer"].assets[$arch]' "${manifest}")" ||
    err_exit "No Cardano Signer release asset is defined for ${architecture}."
  minimum="$(jq -er '.tools["cardano-signer"].minimumVersion' "${manifest}")" ||
    err_exit "Could not read the minimum Cardano Signer version."

  log_progress "Resolving the newest Cardano Signer release" "${architecture}"
  dispatcher_resolve_github_release \
    "cardano-signer" "${repository}" "${selector}" stable ||
    err_exit "Could not resolve the newest Cardano Signer release."
  version="${DISPATCHER_RELEASE_VERSION}"
  # CNTools reads 'cardano-signer X.Y.Z' from --version.
  [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    err_exit "Cardano Signer release ${DISPATCHER_RELEASE_TAG} has no X.Y.Z version."
  printf '%s\n%s\n' "${minimum}" "${version}" | LC_ALL=C sort -C -V ||
    err_exit "The newest Cardano Signer release ${version} is older than the required ${minimum}."

  log_progress "Downloading Cardano Signer" "${version}"
  staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/guild-cardano-signer.XXXXXX")" ||
    err_exit "Could not create a private Cardano Signer staging directory."
  trap '[[ -z "${install_stage}" ]] || rm -rf -- "${install_stage}"; rm -rf -- "${staging_dir}"' EXIT
  archive="${staging_dir}/cardano-signer.tar.gz"
  extract_dir="${staging_dir}/extract"
  mkdir -- "${extract_dir}" ||
    err_exit "Could not prepare the Cardano Signer extraction directory."
  curl --fail --silent --show-error --location \
    --connect-timeout "${CURL_TIMEOUT:-20}" \
    --max-time "${DOWNLOAD_TIMEOUT:-600}" \
    "${DISPATCHER_RELEASE_URL}" --output "${archive}" ||
    err_exit "Could not download Cardano Signer ${version}."
  actual_sha="$(sha256sum "${archive}" | awk '{print $1}')" ||
    err_exit "Could not calculate the Cardano Signer archive checksum."
  [[ "${actual_sha}" == "${DISPATCHER_RELEASE_SHA256}" ]] ||
    err_exit "Cardano Signer ${version} failed SHA-256 verification."

  member_list="$(tar -tzf "${archive}")" ||
    err_exit "Could not read the Cardano Signer ${version} archive."
  member="$(grep -xE '(\./)?cardano-signer' <<< "${member_list}" || true)"
  [[ -n "${member}" && "${member}" != *$'\n'* ]] ||
    err_exit "The Cardano Signer ${version} archive has no single top-level cardano-signer file."
  tar -xzf "${archive}" -C "${extract_dir}" --no-same-owner -- "${member}" ||
    err_exit "Could not extract Cardano Signer ${version}."
  [[ -f "${extract_dir}/cardano-signer" && ! -L "${extract_dir}/cardano-signer" &&
     "$(find "${extract_dir}" -mindepth 1 | wc -l | tr -d '[:space:]')" == "1" ]] ||
    err_exit "The Cardano Signer ${version} archive entry is not a regular file."

  mkdir -p -- "${NODE_HOME}/bin" ||
    err_exit "Could not prepare ${NODE_HOME}/bin."
  target="${NODE_HOME}/bin/cardano-signer"
  [[ -L "${target}" || ! -d "${target}" ]] ||
    err_exit "${target} is a directory."
  install_stage="$(mktemp -d "${NODE_HOME}/bin/.cardano-signer.install.XXXXXX")" ||
    err_exit "Could not stage Cardano Signer in ${NODE_HOME}/bin."
  install -m 0755 -- "${extract_dir}/cardano-signer" "${install_stage}/cardano-signer" ||
    err_exit "Could not stage the Cardano Signer binary."
  version_output="$(timeout 60 "${install_stage}/cardano-signer" --version 2>/dev/null)" ||
    err_exit "The staged Cardano Signer ${version} could not be started."
  [[ "${version_output}" =~ ^cardano-signer[[:space:]]+([0-9]+\.[0-9]+\.[0-9]+)$ &&
     "${BASH_REMATCH[1]}" == "${version}" ]] ||
    err_exit "Staged Cardano Signer reported '${version_output:-nothing}', expected 'cardano-signer ${version}'."
  mv -fT -- "${install_stage}/cardano-signer" "${target}" ||
    err_exit "Could not install Cardano Signer ${version}."
  rmdir -- "${install_stage}" && install_stage=""

  # Earlier releases also left a copy in ~/.cabal/bin, which may come first in PATH.
  cabal_copy="${HOME}/.cabal/bin/cardano-signer"
  if [[ -L "${cabal_copy}" || -f "${cabal_copy}" ]]; then
    rm -f -- "${cabal_copy}" ||
      log_warn "Could not remove the old ${cabal_copy}; remove it so ${target} is used."
  fi
  log_ok "Deployed Cardano Signer" "${version}"
)

# openBlockPerf is the same collector on cardano-node and Amaru. Guild already
# knows the node kind, unit, network and OS user, so -s r can run the installer
# unattended. The current client is a musl binary under INSTALL_DIR/bin.
# $1 = haskell or amaru
dispatcher_install_openblockperf() {
  local node_kind="${1:-}"
  local manifest="" installer_dir="" installer="" staged=""
  local install_dir="" service_file="" binary="" service_user=""
  local package_version="" installer_url="" expected_sha="" actual_sha=""
  local version_output="" installer_version="" mode="install" unit=""
  local -a args=()

  case "${node_kind}" in
    haskell|amaru) ;;
    *)
      err_exit "openBlockPerf needs node kind haskell or amaru."
      return 1
      ;;
  esac
  [[ -n "${NODE_HOME:-}" && -n "${NODE_NAME:-}" && -n "${NODE_SERVICE:-}" &&
     -n "${NETWORK:-}" ]] || {
    err_exit "openBlockPerf install needs NODE_HOME, NODE_NAME, NODE_SERVICE and NETWORK."
    return 1
  }

  for required_command in awk bash chmod curl jq mktemp mv sha256sum; do
    command -v "${required_command}" >/dev/null 2>&1 || {
      err_exit "Required command '${required_command}' is missing; re-run with -s p."
      return 1
    }
  done

  manifest="$(dispatcher_common_tools_manifest)" || {
    err_exit "Common Guild tool metadata is missing from the source snapshot."
    return 1
  }
  dispatcher_validate_common_tools_manifest "${manifest}" || {
    err_exit "Invalid common Guild tool metadata: ${manifest}"
    return 1
  }

  install_dir="${BLOCKPERF_INSTALL_DIR:-/opt/cardano/openblockperf}"
  service_file="${BLOCKPERF_SERVICE_FILE:-/etc/systemd/system/openblockperf.service}"
  binary="${install_dir}/bin/blockperf"
  unit="${NODE_SERVICE}.service"
  service_user="${SUDO_USER:-$(id -un)}"
  if [[ "${service_user}" == "root" || -z "${service_user}" ]]; then
    err_exit "openBlockPerf cannot run as root. Re-run guild-deploy.sh as the node OS user."
    return 1
  fi

  if [[ -d "${NODE_HOME}/scripts" ]]; then
    installer_dir="${NODE_HOME}/scripts"
  else
    installer_dir="${HOME}/tmp"
    mkdir -p "${installer_dir}" || {
      err_exit "Failed to create installer directory: ${installer_dir}"
      return 1
    }
  fi
  installer="${installer_dir}/blockperf-install.sh"

  # A leftover Python venv is not a complete Rust install.
  if [[ -x "${binary}" && -f "${install_dir}/config.json" && -f "${service_file}" ]]; then
    mode="update"
  fi

  package_version="$(jq -er '.managedInstallers.openblockperf.version' "${manifest}")" || {
    err_exit "Could not read openBlockPerf release policy."
    return 1
  }
  installer_url="$(jq -er '.managedInstallers.openblockperf.installer.url' "${manifest}")" || {
    err_exit "Could not read the openBlockPerf installer URL."
    return 1
  }
  expected_sha="$(jq -er '.managedInstallers.openblockperf.installer.sha256' "${manifest}")" || {
    err_exit "Could not read the openBlockPerf installer checksum."
    return 1
  }
  [[ "${package_version}" == "latest" ]] && package_version=""

  staged="$(mktemp "${installer_dir}/.blockperf-install.XXXXXX")" || {
    err_exit "Could not stage the openBlockPerf installer."
    return 1
  }
  log_progress "Downloading checksum-pinned openBlockPerf installer"
  if ! curl -fsSL -m "${DOWNLOAD_TIMEOUT:-600}" "${installer_url}" -o "${staged}"; then
    rm -f -- "${staged}"
    err_exit "Download of the release-policy openBlockPerf installer failed."
    return 1
  fi
  actual_sha="$(sha256sum "${staged}" | awk '{print $1}')" || {
    rm -f -- "${staged}"
    err_exit "Could not calculate the openBlockPerf installer checksum."
    return 1
  }
  if [[ "${actual_sha}" != "${expected_sha}" ]] ||
     ! bash -n "${staged}" >/dev/null 2>&1 ||
     ! chmod 0755 "${staged}"; then
    rm -f -- "${staged}"
    err_exit "openBlockPerf installer failed checksum, syntax, or permission validation."
    return 1
  fi
  version_output="$("${staged}" --version 2>/dev/null)" || {
    rm -f -- "${staged}"
    err_exit "openBlockPerf installer could not report its version."
    return 1
  }
  if [[ "${version_output}" =~ ^blockperf-install\.sh[[:space:]]version[[:space:]]([0-9]+([.][0-9]+){1,3})$ ]]; then
    installer_version="${BASH_REMATCH[1]}"
  elif [[ "${version_output}" =~ ^([0-9]+([.][0-9]+){1,3})$ ]]; then
    installer_version="${BASH_REMATCH[1]}"
  else
    rm -f -- "${staged}"
    err_exit "openBlockPerf installer did not report a valid version."
    return 1
  fi
  log_info "Validated openBlockPerf installer v${installer_version}."
  mv -f "${staged}" "${installer}" || {
    rm -f -- "${staged}"
    err_exit "Could not install the validated openBlockPerf installer."
    return 1
  }

  args=(
    "--${mode}" --yes
    --node-kind "${node_kind}"
    --node-systemd-unit "${unit}"
    --node-unit-name "${unit}"
    --network "${NETWORK}"
    --node-name "${NODE_NAME}"
    --user-context "${service_user}"
    --install-dir "${install_dir}"
  )
  log_progress "Running openBlockPerf installer" "${mode}/${node_kind}"
  [[ -t 1 ]] && printf "\n"
  # needrestart must only list services: a restarted node would refuse to
  # start while the deployment is unfinished.
  dispatcher_privileged env NEEDRESTART_MODE=l \
    RELEASE_VERSION="${package_version}" \
    INSTALL_DIR="${install_dir}" \
    SERVICE_FILE="${service_file}" \
    "${installer}" "${args[@]}" || {
    err_exit "openBlockPerf installer failed."
    return 1
  }
  [[ -x "${binary}" ]] || {
    err_exit "openBlockPerf installer finished without ${binary}."
    return 1
  }
  dispatcher_privileged "${binary}" completions || {
    err_exit "openBlockPerf bash completions could not be installed."
    return 1
  }
  if [[ -n "${package_version}" ]]; then
    log_ok "Deployed openBlockPerf" "${package_version}, pinned"
  else
    log_ok "Deployed openBlockPerf" "latest stable"
  fi
}

dispatcher_validate_cntools_tree() {
  local tree="${1:-}"
  local require_tracked="${2:-N}"
  local bash_bin="${GUILD_DEPLOY_PREFLIGHT_BASH_BIN:-bash}"
  local source_root="${GIT_SOURCE_ROOT:-}"
  local repository_root=""
  local entry=""
  local relative_path=""
  local source_tree_relative=""
  local tracked_found="N"
  local version=""
  local -a required_files required_directories retired_files

  case "${require_tracked}" in
    Y|N) ;;
    *) return 2 ;;
  esac
  [[ -n "${tree}" && "${tree}" = /* && -d "${tree}" && ! -L "${tree}" ]] || {
    log_warn "The CNTools source tree is missing or unsafe."
    return 1
  }
  tree="$(cd -- "${tree}" && pwd -P)" || return 1
  [[ -x "${bash_bin}" ]] || command -v "${bash_bin}" >/dev/null 2>&1 || {
    log_warn "Bash is required to validate CNTools."
    return 1
  }
  "${bash_bin}" -c '
    (( BASH_VERSINFO[0] > 4 ||
       (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) ))
  ' >/dev/null 2>&1 || {
    log_warn "Bash 4.4 or newer is required to run CNTools."
    return 1
  }
  command -v jq >/dev/null 2>&1 || {
    log_warn "jq is required to validate CNTools; re-run with -s p."
    return 1
  }

  required_directories=(
    core
    lib
    modules
    modules/root
  )
  required_files=(
    VERSION
    cntools_main.sh
    core/action.sh
    core/gum.sh
    core/health.sh
    core/log.sh
    core/menu.sh
    core/startup.sh
    core/theme.sh
    core/update.sh
    lib/number.sh
    modules/root/module.json
  )
  retired_files=(
    cntools.sh
    cntools_gum.sh
    core/ui.sh
  )
  for relative_path in "${required_directories[@]}"; do
    [[ -d "${tree}/${relative_path}" && ! -L "${tree}/${relative_path}" ]] || {
      log_warn "Required CNTools directory is missing or unsafe: ${relative_path}"
      return 1
    }
  done
  for relative_path in "${required_files[@]}"; do
    [[ -f "${tree}/${relative_path}" &&
       ! -L "${tree}/${relative_path}" &&
       -s "${tree}/${relative_path}" ]] || {
      log_warn "Required CNTools file is missing, empty, or unsafe: ${relative_path}"
      return 1
    }
  done
  for relative_path in "${retired_files[@]}"; do
    [[ ! -e "${tree}/${relative_path}" &&
       ! -L "${tree}/${relative_path}" ]] || {
      log_warn "Retired CNTools file is still present: ${relative_path}"
      return 1
    }
  done

  if [[ "${require_tracked}" = "Y" ]]; then
    for relative_path in .state .cache .transactions; do
      [[ ! -e "${tree}/${relative_path}" && ! -L "${tree}/${relative_path}" ]] || {
        log_warn "The CNTools source snapshot must not contain runtime data: ${relative_path}"
        return 1
      }
    done
    [[ -n "${source_root}" && -d "${source_root}" && ! -L "${source_root}" ]] || return 1
    source_root="$(cd -- "${source_root}" && pwd -P)" || return 1
    repository_root="$(git -C "${source_root}" rev-parse --show-toplevel 2>/dev/null)" || return 1
    repository_root="$(cd -- "${repository_root}" && pwd -P)" || return 1
    [[ "${repository_root}" = "${source_root}" &&
       "${tree}" == "${source_root}/"* ]] || return 1
    source_tree_relative="${tree#"${source_root}"/}"
    git -C "${source_root}" diff --quiet --no-ext-diff \
      -- "${source_tree_relative}" || {
      log_warn "CNTools contains modified or deleted tracked files."
      return 1
    }
    git -C "${source_root}" diff --cached --quiet --no-ext-diff \
      -- "${source_tree_relative}" || {
      log_warn "CNTools contains staged tracked changes."
      return 1
    }
    while IFS= read -r -d '' relative_path; do
      tracked_found="Y"
      entry="${source_root}/${relative_path}"
      [[ -f "${entry}" && ! -L "${entry}" && -s "${entry}" ]] || {
        log_warn "CNTools tracked payload is missing, empty, or unsafe: ${relative_path#"${source_tree_relative}"/}"
        return 1
      }
    done < <(git -C "${source_root}" ls-files -z -- "${source_tree_relative}")
    [[ "${tracked_found}" = "Y" ]] || return 1
  fi

  while IFS= read -r -d '' entry; do
    relative_path="${entry#"${tree}"/}"
    [[ "${entry}" != "${tree}" &&
       -n "${relative_path}" &&
       "${relative_path}" != *$'\n'* &&
       "${relative_path}" != *$'\r'* ]] || {
      log_warn "CNTools contains an unsafe path."
      return 1
    }
    if [[ -L "${entry}" ]]; then
      log_warn "CNTools must not contain symbolic links: ${relative_path}"
      return 1
    elif [[ -d "${entry}" ]]; then
      :
    elif [[ -f "${entry}" ]]; then
      [[ -s "${entry}" ]] || {
        log_warn "CNTools contains an empty file: ${relative_path}"
        return 1
      }
      if [[ "${require_tracked}" = "Y" ]]; then
        git -C "${source_root}" ls-files --error-unmatch \
          -- "${entry#"${source_root}"/}" >/dev/null 2>&1 || {
          log_warn "CNTools contains an untracked file: ${relative_path}"
          return 1
        }
      fi
    else
      log_warn "CNTools contains an unsupported filesystem entry: ${relative_path}"
      return 1
    fi
  done < <(find "${tree}" -mindepth 1 \
    \( -path "${tree}/.state" -o -path "${tree}/.cache" -o \
       -path "${tree}/.transactions" \) -prune -o -print0)

  version="$(< "${tree}/VERSION")"
  [[ "$(awk 'END { print NR }' "${tree}/VERSION")" = "1" &&
     "${version}" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || {
    log_warn "CNTools VERSION must contain one semantic version."
    return 1
  }

  while IFS= read -r -d '' entry; do
    "${bash_bin}" -n "${entry}" >/dev/null 2>&1 || {
      log_warn "CNTools shell validation failed: ${entry#"${tree}"/}"
      return 1
    }
  done < <(find "${tree}" \
    \( -path "${tree}/.state" -o -path "${tree}/.cache" -o \
       -path "${tree}/.transactions" \) -prune -o \
    -type f -name '*.sh' -print0)
  while IFS= read -r -d '' entry; do
    jq -e 'type == "object"' "${entry}" >/dev/null 2>&1 || {
      log_warn "CNTools metadata validation failed: ${entry#"${tree}"/}"
      return 1
    }
  done < <(find "${tree}/modules" -type f -name 'module.json' -print0)

  # shellcheck disable=SC2016
  "${bash_bin}" -c '
    tree="$1"
    CNTOOLS_MODULE_ROOT="${tree}/modules/root"
    CNTOOLS_LIB_DIR="${tree}/lib"
    CNTOOLS_VALIDATION_BASH="$2"
    source "${tree}/core/menu.sh"
    cntools_menu_validate_tree
  ' _ "${tree}" "${bash_bin}" >/dev/null 2>&1 || {
    log_warn "CNTools menu tree failed semantic validation."
    return 1
  }
}

dispatcher_preflight_cntools_tree() {
  local source_directory=""

  source_directory="$(
    dispatcher_source_directory 'scripts/common-helper-scripts/cntools'
  )" || {
    log_warn "The CNTools source directory is missing or unsafe."
    return 1
  }
  dispatcher_validate_cntools_tree "${source_directory}" Y
}

dispatcher_preflight_cntools_launcher() {
  dispatcher_preflight_shell_payloads \
    'scripts/common-helper-scripts/cntools.sh'
}

dispatcher_target_state_token() {
  local manifest_path="${1:-${DEPLOYMENT_FILE:-}}"
  local checksum_output=""

  [[ -n "${manifest_path}" ]] || return 2
  if [[ -L "${manifest_path}" ]]; then
    return 2
  elif [[ -e "${manifest_path}" ]]; then
    [[ -f "${manifest_path}" && -r "${manifest_path}" ]] || return 2
    checksum_output="$(cksum < "${manifest_path}")" || return 2
    [[ "${checksum_output}" =~ ^([0-9]+)[[:space:]]+([0-9]+)$ ]] || return 2
    printf 'file:%s-%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
  else
    printf 'absent\n'
  fi
}

dispatcher_snapshot_revision() {
  local source_root="${1:-${GIT_SOURCE_ROOT:-}}"
  local revision=""

  revision="$(git -C "${source_root}" rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" ||
    return 1
  [[ "${revision}" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]] || return 1
  printf '%s\n' "${revision}" | tr '[:upper:]' '[:lower:]'
}

dispatcher_validate_snapshot() {
  local source_root="${1:-}"
  local expected_dispatcher=""
  local profile_path=""
  local repository_root=""

  command -v git >/dev/null 2>&1 ||
    err_exit "Git is required. Install Git and re-run guild-deploy.sh."
  [[ -n "${source_root}" && -d "${source_root}" && ! -L "${source_root}" ]] ||
    err_exit "The prepared Guild Operators source snapshot is unavailable."
  source_root="$(cd -- "${source_root}" && pwd -P)" ||
    err_exit "Could not resolve the Guild Operators source snapshot."
  repository_root="$(git -C "${source_root}" rev-parse --show-toplevel 2>/dev/null)" ||
    err_exit "The prepared source snapshot is not a Git checkout."
  repository_root="$(cd -- "${repository_root}" && pwd -P)" ||
    err_exit "Could not resolve the prepared Git checkout."
  [[ "${repository_root}" = "${source_root}" ]] ||
    err_exit "The prepared source snapshot has an unexpected repository root."
  git -C "${source_root}" diff --quiet --no-ext-diff -- ||
    err_exit "The prepared source snapshot contains modified tracked files."
  git -C "${source_root}" diff --cached --quiet --no-ext-diff -- ||
    err_exit "The prepared source snapshot contains staged tracked changes."

  GIT_SOURCE_ROOT="${source_root}"
  GUILD_SOURCE_REVISION="$(dispatcher_snapshot_revision "${source_root}")" ||
    err_exit "Could not resolve the source snapshot revision."
  expected_dispatcher="$(dispatcher_source_path 'scripts/cnode-helper-scripts/guild-deploy.sh')" ||
    err_exit "The source snapshot does not contain a safe guild-deploy.sh."
  grep -qx 'GUILD_DEPLOY_SNAPSHOT_CAPABLE="Y"' "${expected_dispatcher}" ||
    err_exit "The selected branch predates snapshot deployment. Run its matching historical guild-deploy.sh instead."
  dispatcher_source_path 'LICENSE' >/dev/null ||
    err_exit "The source snapshot does not contain a safe LICENSE file."
  profile_path="$(dispatcher_source_path "$(dispatcher_profile_relative_path)")" ||
    err_exit "The source snapshot does not contain the selected deployment profile."
  bash -n "${expected_dispatcher}" ||
    err_exit "The source snapshot guild-deploy.sh failed shell validation."
  bash -n "${profile_path}" ||
    err_exit "The selected deployment profile failed shell validation."
  export GIT_SOURCE_ROOT GUILD_SOURCE_REVISION
}

dispatcher_adopt_snapshot() {
  local source_root=""

  source_root="$(cd -- "${DISPATCHER_DIR}/../.." && pwd -P)" ||
    err_exit "Could not resolve the source snapshot used to run guild-deploy.sh."
  dispatcher_validate_snapshot "${source_root}"
  dispatcher_validate_prepared_dispatcher "${DISPATCHER_SCRIPT_PATH}"
}

dispatcher_clone_snapshot() {
  local branch="${1:-}"
  local repository_url="${2:-}"
  local destination="${3:-}"

  GIT_TERMINAL_PROMPT=0 git -c advice.detachedHead=false \
    clone --quiet --depth 1 --single-branch --no-tags \
    --branch "${branch}" "${repository_url}" "${destination}"
}

dispatcher_remote_ref_status() {
  local ref_name="${1:-}"
  local repository_url="${2:-}"

  GIT_TERMINAL_PROMPT=0 git ls-remote --quiet --exit-code --refs \
    "${repository_url}" \
    "refs/heads/${ref_name}" \
    "refs/tags/${ref_name}" >/dev/null 2>&1
}

dispatcher_compose_snapshot_dispatcher() {
  local source_file="${1:-}"
  local staged_file=""
  local runtime_body=""

  [[ -n "${GUILD_DEPLOY_USER_HEADER:-}" &&
     -f "${source_file}" &&
     ! -L "${source_file}" ]] ||
    err_exit "Could not preserve the local guild-deploy.sh user header."
  [[ "$(grep -c '^# Do NOT modify code below' "${source_file}" 2>/dev/null)" = "1" ]] ||
    err_exit "The source snapshot guild-deploy.sh has an invalid user-variable boundary."
  runtime_body="$(awk '/^# Do NOT modify code below/{copy=1} copy' "${source_file}")"
  [[ -n "${runtime_body}" ]] ||
    err_exit "Could not read the source snapshot guild-deploy.sh runtime."

  staged_file="$(mktemp "$(dirname "${source_file}")/.guild-deploy.sh.prepared.XXXXXX")" ||
    err_exit "Could not stage the source snapshot guild-deploy.sh."
  if ! printf '%s\n%s\n' "${GUILD_DEPLOY_USER_HEADER}" "${runtime_body}" > "${staged_file}" ||
     ! bash -n "${staged_file}" ||
     ! chmod 0755 "${staged_file}"; then
    rm -f -- "${staged_file}"
    err_exit "Could not compose a validated source snapshot guild-deploy.sh."
  fi
  SNAPSHOT_DISPATCHER_PATH="${staged_file}"
}

dispatcher_validate_prepared_dispatcher() {
  local prepared_file="${1:-}"
  local source_file="${GIT_SOURCE_ROOT}/scripts/cnode-helper-scripts/guild-deploy.sh"
  local prepared_header=""
  local prepared_runtime=""
  local source_runtime=""

  [[ -f "${prepared_file}" && ! -L "${prepared_file}" &&
     "$(dirname "${prepared_file}")" = "${GIT_SOURCE_ROOT}/scripts/cnode-helper-scripts" ]] ||
    err_exit "Snapshot mode requires a prepared guild-deploy.sh inside the source checkout."
  case "$(basename "${prepared_file}")" in
    .guild-deploy.sh.prepared.*) ;;
    *) err_exit "Snapshot mode received an unexpected dispatcher path." ;;
  esac
  prepared_header="$(dispatcher_extract_user_header "${prepared_file}")" ||
    err_exit "The prepared guild-deploy.sh has an invalid user-variable header."
  [[ "${prepared_header}" = "${GUILD_DEPLOY_USER_HEADER:-}" ]] ||
    err_exit "The prepared guild-deploy.sh did not preserve the invoking user header."
  prepared_runtime="$(awk '/^# Do NOT modify code below/{copy=1} copy' "${prepared_file}")"
  source_runtime="$(awk '/^# Do NOT modify code below/{copy=1} copy' "${source_file}")"
  [[ -n "${prepared_runtime}" && "${prepared_runtime}" = "${source_runtime}" ]] ||
    err_exit "The prepared guild-deploy.sh runtime does not match the source snapshot."
  bash -n "${prepared_file}" ||
    err_exit "The prepared guild-deploy.sh failed shell validation."
}

dispatcher_prepare_snapshot() {
  local repository_url=""
  local snapshot_dispatcher=""
  local child_status=0
  local remote_ref_status=0
  local -a original_args=("$@")

  command -v git >/dev/null 2>&1 ||
    err_exit "Git is required. Install Git and re-run guild-deploy.sh."
  GUILD_SOURCE_TMP_DIR="$(
    umask 077
    mktemp -d "${TMPDIR:-/tmp}/guild-operators-source.XXXXXX"
  )" || err_exit "Could not create a temporary source directory."
  DISPATCHER_SOURCE_TMP_OWNED="Y"
  GIT_SOURCE_ROOT="${GUILD_SOURCE_TMP_DIR}/repository"
  GUILD_SOURCE_TMP_DIR="$(cd -- "${GUILD_SOURCE_TMP_DIR}" && pwd -P)" ||
    err_exit "Could not resolve the temporary source directory."
  GIT_SOURCE_ROOT="${GUILD_SOURCE_TMP_DIR}/repository"
  chmod 0700 "${GUILD_SOURCE_TMP_DIR}" ||
    err_exit "Could not secure the temporary source directory."
  repository_url="https://github.com/${G_ACCOUNT}/guild-operators.git"

  log_progress "Preparing Guild Operators source snapshot" "${G_ACCOUNT}/${BRANCH}"
  if ! dispatcher_clone_snapshot "${BRANCH}" "${repository_url}" "${GIT_SOURCE_ROOT}"; then
    if [[ "${BRANCH}" = "master" ]]; then
      err_exit "Could not clone ${G_ACCOUNT}/guild-operators branch master."
    fi
    if dispatcher_remote_ref_status "${BRANCH}" "${repository_url}"; then
      err_exit "Could not clone ${G_ACCOUNT}/guild-operators branch '${BRANCH}', although the remote ref exists."
    else
      remote_ref_status=$?
    fi
    [[ "${remote_ref_status}" -eq 2 ]] ||
      err_exit "Could not verify ${G_ACCOUNT}/guild-operators branch '${BRANCH}' after the clone failed."
    if [[ "${GUILD_DEPLOY_STRICT_REF:-N}" = "Y" ]]; then
      err_exit "Guild repository ref '${BRANCH}' was not found; strict ref selection prevents fallback to master."
    fi
    log_warn "Branch '${BRANCH}' was not found; falling back to master."
    [[ "${GIT_SOURCE_ROOT}" = "${GUILD_SOURCE_TMP_DIR}/repository" ]] ||
      err_exit "Refusing to clear an unexpected source checkout path."
    rm -rf -- "${GIT_SOURCE_ROOT}"
    BRANCH="master"
    URL_RAW="${REPO_RAW}/${BRANCH}"
    export BRANCH URL_RAW
    dispatcher_clone_snapshot "${BRANCH}" "${repository_url}" "${GIT_SOURCE_ROOT}" ||
      err_exit "Could not clone ${G_ACCOUNT}/guild-operators branch master."
  fi

  dispatcher_validate_snapshot "${GIT_SOURCE_ROOT}"
  snapshot_dispatcher="$(dispatcher_source_path 'scripts/cnode-helper-scripts/guild-deploy.sh')" ||
    err_exit "Could not locate guild-deploy.sh in the prepared source snapshot."
  # Run from memory, as with bash <(curl ...), there was no file to read the
  # user variables from: take them from the deployment's own copy, or else
  # from the branch.
  if [[ -z "${GUILD_DEPLOY_USER_HEADER:-}" ]]; then
    if [[ -f "${NODE_HOME:-}/scripts/guild-deploy.sh" && ! -L "${NODE_HOME}/scripts/guild-deploy.sh" ]]; then
      GUILD_DEPLOY_USER_HEADER="$(dispatcher_extract_user_header "${NODE_HOME}/scripts/guild-deploy.sh")" ||
        GUILD_DEPLOY_USER_HEADER=""
    fi
    if [[ -z "${GUILD_DEPLOY_USER_HEADER}" ]]; then
      GUILD_DEPLOY_USER_HEADER="$(dispatcher_extract_user_header "${snapshot_dispatcher}")" ||
        err_exit "The source snapshot guild-deploy.sh has an invalid user-variable header."
    fi
  fi
  dispatcher_compose_snapshot_dispatcher "${snapshot_dispatcher}"
  snapshot_dispatcher="${SNAPSHOT_DISPATCHER_PATH}"
  dispatcher_validate_prepared_dispatcher "${snapshot_dispatcher}"
  log_ok "Source snapshot ready" "${GUILD_SOURCE_REVISION:0:12}"

  if GUILD_DEPLOY_SNAPSHOT_STAGE="ready" \
     GUILD_DEPLOY_SOURCE_ACCOUNT="${G_ACCOUNT}" \
     GUILD_DEPLOY_SOURCE_BRANCH="${BRANCH}" \
     GUILD_DEPLOY_SOURCE_REVISION="${GUILD_SOURCE_REVISION}" \
     GUILD_DEPLOY_TARGET_PATH="${GUILD_DEPLOY_TARGET_PATH:-}" \
     GUILD_DEPLOY_TARGET_STATE_TOKEN="${GUILD_DEPLOY_TARGET_STATE_TOKEN:-}" \
     GUILD_DEPLOY_USER_HEADER="${GUILD_DEPLOY_USER_HEADER:-}" \
     bash "${snapshot_dispatcher}" "${original_args[@]}"; then
    child_status=0
  else
    child_status=$?
  fi
  return "${child_status}"
}

validate_deployment_path() {
  [[ "${1:-}" =~ ^/[A-Za-z0-9._/+@:-]+$ ]]
}

dispatcher_canonical_target_path() {
  local target="${1:-}"
  local canonical="/"
  local candidate
  local component
  local -a components

  validate_deployment_path "${target}" || return 2
  IFS='/' read -r -a components <<< "${target}"
  for component in "${components[@]}"; do
    case "${component}" in
      ""|.)
        continue
        ;;
      ..)
        if [[ "${canonical}" != "/" ]]; then
          canonical="${canonical%/*}"
          [[ -n "${canonical}" ]] || canonical="/"
        fi
        ;;
      *)
        candidate="${canonical%/}/${component}"
        if [[ -L "${candidate}" && ! -e "${candidate}" ]]; then
          return 2
        elif [[ -d "${candidate}" ]]; then
          canonical="$(cd -P -- "${candidate}" 2>/dev/null && pwd -P)" ||
            return 2
        elif [[ -e "${candidate}" ]]; then
          return 2
        else
          canonical="${candidate}"
        fi
        ;;
    esac
  done
  printf '%s' "${canonical}"
}

sanitize_node_name() {
  local LC_ALL=C
  printf '%s' "${1//[^A-Za-z0-9]/_}"
}

dispatcher_lock_key() {
  local canonical_target
  canonical_target="$(dispatcher_canonical_target_path "${1:-${NODE_HOME:-}}")" ||
    return 2
  printf '%s' "${canonical_target}" |
    cksum |
    awk '{printf "%s-%s", $1, $2}'
}

dispatcher_target_lock_is_owned() {
  local requested_target="${1:-}"
  local canonical_target
  canonical_target="$(dispatcher_canonical_target_path "${requested_target}")" ||
    return 1
  [[ "${DISPATCHER_LOCK_CANONICAL_TARGET:-}" = "${canonical_target}" &&
     "${DISPATCHER_LOCK_OWNER_PID:-}" = "$$" ]] || return 1

  case "${DISPATCHER_LOCK_KIND:-}" in
    flock)
      [[ -n "${DISPATCHER_LOCK_PATH:-}" &&
         ! -L "${DISPATCHER_LOCK_PATH}" &&
         -f "${DISPATCHER_LOCK_PATH}" &&
         -O "${DISPATCHER_LOCK_PATH}" ]] || return 1
      : 2>/dev/null >&9 || return 1
      flock -n 9 >/dev/null 2>&1 || return 1
      ;;
    directory)
      [[ -n "${DISPATCHER_LOCK_PATH:-}" &&
         -d "${DISPATCHER_LOCK_PATH}" &&
         ! -L "${DISPATCHER_LOCK_PATH}" &&
         -O "${DISPATCHER_LOCK_PATH}" ]] || return 1
      ;;
    *)
      return 1
      ;;
  esac
}

# Matches deployment_remove_stale_stages in deployment.library: a fresh lock
# means that no process of this user is staging in the target, so stage folders
# it still owns were left by a SIGKILL or a power loss. A CNTools stage that
# holds the previous tree is a recovery copy and is kept.
dispatcher_remove_stale_stages() {
  local canonical_target="${1:-}"
  local scripts_directory="${canonical_target}/scripts"
  local stage_path

  [[ -n "${canonical_target}" &&
     -d "${scripts_directory}" &&
     ! -L "${scripts_directory}" ]] || return 0
  while IFS= read -r -d '' stage_path; do
    [[ -O "${stage_path}" && ! -L "${stage_path}" ]] || continue
    if [[ "${stage_path##*/}" == .cntools-install.* &&
          ( -e "${stage_path}/previous" || -L "${stage_path}/previous" ) ]]; then
      continue
    fi
    rm -rf -- "${stage_path}" 2>/dev/null || true
  done < <(
    find "${scripts_directory}" -mindepth 1 -maxdepth 1 -type d \
      \( -name '.common-runtime-stage.??????' -o \
         -name '.common-runtime-install.??????' -o \
         -name '.cntools-install.??????' \) -print0 2>/dev/null
  )
  return 0
}

dispatcher_acquire_target_lock() {
  local lock_base
  local lock_key
  local canonical_target
  lock_base="/tmp/guild-operators-deployment-locks-$(id -u)"
  canonical_target="$(dispatcher_canonical_target_path "${NODE_HOME:-}")" ||
    err_exit "Unable to resolve a safe physical deployment target for ${NODE_HOME:-unset}."

  if [[ -L "${lock_base}" ]] ||
     { [[ -e "${lock_base}" ]] && [[ ! -d "${lock_base}" || ! -O "${lock_base}" ]]; }; then
    err_exit "Unsafe deployment lock directory: ${lock_base}"
  fi
  (umask 077 && mkdir -p "${lock_base}") ||
    err_exit "Unable to create deployment lock directory ${lock_base}."
  chmod 0700 "${lock_base}" ||
    err_exit "Unable to secure deployment lock directory ${lock_base}."

  lock_key="$(dispatcher_lock_key "${canonical_target}")" ||
    err_exit "Unable to derive the deployment lock key."
  if command -v flock >/dev/null 2>&1; then
    DISPATCHER_LOCK_PATH="${lock_base}/${lock_key}.lock"
    if [[ -L "${DISPATCHER_LOCK_PATH}" ]] ||
       { [[ -e "${DISPATCHER_LOCK_PATH}" ]] && [[ ! -O "${DISPATCHER_LOCK_PATH}" ]]; }; then
      err_exit "Unsafe deployment lock file: ${DISPATCHER_LOCK_PATH}"
    fi
    if ! exec 9>"${DISPATCHER_LOCK_PATH}"; then
      err_exit "Unable to open deployment lock ${DISPATCHER_LOCK_PATH}."
    fi
    if ! flock -n 9; then
      exec 9>&-
      err_exit "Another deployment or branch update is active for ${NODE_HOME}."
    fi
    DISPATCHER_LOCK_KIND="flock"
  else
    DISPATCHER_LOCK_PATH="${lock_base}/${lock_key}.lock.d"
    if ! mkdir "${DISPATCHER_LOCK_PATH}" 2>/dev/null; then
      err_exit "Another deployment or branch update is active for ${NODE_HOME}, or a stale lock exists at ${DISPATCHER_LOCK_PATH}."
    fi
    DISPATCHER_LOCK_KIND="directory"
  fi
  DISPATCHER_LOCK_CANONICAL_TARGET="${canonical_target}"
  DISPATCHER_LOCK_OWNER_PID="$$"
  GUILD_DEPLOY_LOCK_HELD_FOR="${canonical_target}"
  export GUILD_DEPLOY_LOCK_HELD_FOR
  dispatcher_remove_stale_stages "${canonical_target}"
}

dispatcher_release_target_lock() {
  case "${DISPATCHER_LOCK_KIND:-}" in
    flock)
      flock -u 9 2>/dev/null || true
      exec 9>&-
      ;;
    directory)
      rmdir "${DISPATCHER_LOCK_PATH}" 2>/dev/null || true
      ;;
  esac
  DISPATCHER_LOCK_KIND=""
  DISPATCHER_LOCK_PATH=""
  DISPATCHER_LOCK_CANONICAL_TARGET=""
  DISPATCHER_LOCK_OWNER_PID=""
  unset GUILD_DEPLOY_LOCK_HELD_FOR
}

# Profiles use the same interface as the installed deployment library. The
# dispatcher already owns the target lock, so nested profile transactions are
# explicitly re-entrant without opening a second lock.
deployment_target_lock_acquire() {
  local requested_home="${1:-${NODE_HOME:-}}"
  local requested_canonical
  local node_canonical
  requested_canonical="$(dispatcher_canonical_target_path "${requested_home}")" ||
    return 2
  node_canonical="$(dispatcher_canonical_target_path "${NODE_HOME:-}")" ||
    return 2
  [[ "${requested_canonical}" = "${node_canonical}" ]] ||
    return 2
  if [[ "${GUILD_DEPLOY_LOCK_HELD_FOR:-}" = "${requested_canonical}" ]] &&
     dispatcher_target_lock_is_owned "${requested_home}"; then
    DEPLOYMENT_TARGET_LOCK_OWNED="N"
    return 0
  fi
  dispatcher_acquire_target_lock
  DEPLOYMENT_TARGET_LOCK_OWNED="Y"
}

deployment_target_lock_release() {
  if [[ "${DEPLOYMENT_TARGET_LOCK_OWNED:-N}" = "Y" ]]; then
    dispatcher_release_target_lock
  fi
  DEPLOYMENT_TARGET_LOCK_OWNED="N"
}

# Install the implementation adapter, common env, and four common libraries as
# one generation. Profiles supply their already-validated implementation name,
# payload fetch function, and force-overwrite choice. The function runs in a
# subshell so its traps and lock bookkeeping cannot leak into the dispatcher.
dispatcher_install_common_runtime_bundle() (
  local implementation="${1:-}"
  local fetch_function="${2:-}"
  local force_scripts="${3:-N}"
  local bundle_count=6
  local stage_root=""
  local target_lock_acquired="N"
  local transaction_active="N"
  local committed_count=0
  local i rollback_index rollback_ok restore_tmp
  local target_dir target_name relative_path archive_name archive_stamp
  local old_header new_runtime
  local -a targets sources downloads candidates changed
  local -a commit_tmps backups existed

  validate_implementation "${implementation}" || {
    log_warn "Cannot install a common runtime for unknown implementation '${implementation}'."
    return 2
  }
  declare -F "${fetch_function}" >/dev/null 2>&1 || {
    log_warn "Common runtime payload fetch function '${fetch_function}' is unavailable."
    return 2
  }
  case "${force_scripts}" in
    Y|N) ;;
    *)
      log_warn "Invalid common runtime force-overwrite value '${force_scripts}'."
      return 2
      ;;
  esac

  targets=(
    "${NODE_HOME}/scripts/lib/deployment.library"
    "${NODE_HOME}/scripts/lib/env.library"
    "${NODE_HOME}/scripts/lib/node-api.library"
    "${NODE_HOME}/scripts/lib/systemd.library"
    "${NODE_HOME}/scripts/adapters/${implementation}.adapter"
    "${NODE_HOME}/scripts/env"
  )
  sources=(
    "scripts/common-helper-scripts/lib"
    "scripts/common-helper-scripts/lib"
    "scripts/common-helper-scripts/lib"
    "scripts/common-helper-scripts/lib"
    "scripts/${implementation}-helper-scripts"
    "scripts/common-helper-scripts"
  )
  downloads=()
  candidates=()
  changed=()
  commit_tmps=()
  backups=()
  existed=()

  _dispatcher_runtime_rollback() {
    local rollback_count="$1"

    rollback_ok="Y"
    for (( rollback_index = rollback_count - 1; rollback_index >= 0; rollback_index-- )); do
      [[ "${changed[rollback_index]:-N}" == "Y" ]] || continue
      if [[ "${existed[rollback_index]:-N}" == "Y" ]]; then
        target_dir="$(dirname "${targets[rollback_index]}")"
        target_name="$(basename "${targets[rollback_index]}")"
        restore_tmp="$(mktemp "${target_dir}/.${target_name}.restore.XXXXXX")" || {
          rollback_ok="N"
          continue
        }
        if ! cp -p -- "${backups[rollback_index]}" "${restore_tmp}" ||
           ! mv -f -- "${restore_tmp}" "${targets[rollback_index]}"; then
          rm -f -- "${restore_tmp}"
          rollback_ok="N"
          continue
        fi
        if ! cmp -s "${backups[rollback_index]}" "${targets[rollback_index]}"; then
          rollback_ok="N"
        fi
      elif ! rm -f -- "${targets[rollback_index]}"; then
        rollback_ok="N"
      fi
    done
    [[ "${rollback_ok}" == "Y" ]]
  }

  _dispatcher_runtime_cleanup() {
    local saved_status="${1:-$?}"
    local cleanup_index

    trap - EXIT HUP INT TERM
    if [[ "${transaction_active}" == "Y" && ${committed_count} -gt 0 ]]; then
      _dispatcher_runtime_rollback "${committed_count}" || true
    fi
    for (( cleanup_index = 0; cleanup_index < bundle_count; cleanup_index++ )); do
      [[ -n "${commit_tmps[cleanup_index]:-}" ]] &&
        rm -f -- "${commit_tmps[cleanup_index]}"
    done
    [[ -n "${stage_root}" && -d "${stage_root}" ]] &&
      rm -rf -- "${stage_root}"
    if [[ "${target_lock_acquired}" == "Y" ]]; then
      deployment_target_lock_release
    fi
    return "${saved_status}"
  }

  trap '_dispatcher_runtime_cleanup "$?"' EXIT
  trap 'exit 2' HUP INT TERM

  deployment_target_lock_acquire "${NODE_HOME}" || return 2
  target_lock_acquired="Y"
  stage_root="$(mktemp -d "${NODE_HOME}/scripts/.common-runtime-install.XXXXXX")" ||
    return 2

  # A fetch or validation failure happens before any installed member changes.
  for (( i = 0; i < bundle_count; i++ )); do
    downloads[i]="${stage_root}/download.${i}"
    candidates[i]="${stage_root}/candidate.${i}"
    target_name="$(basename "${targets[i]}")"
    relative_path="${sources[i]}/${target_name}"
    if ! "${fetch_function}" "${relative_path}" "${downloads[i]}"; then
      log_warn "Failed to stage common runtime member: ${target_name}"
      return 2
    fi
    if [[ ! -s "${downloads[i]}" ]] ||
       ! bash -n "${downloads[i]}" >/dev/null 2>&1; then
      log_warn "Staged common runtime member failed validation: ${target_name}"
      return 2
    fi
  done

  for (( i = 0; i < bundle_count - 1; i++ )); do
    cp -- "${downloads[i]}" "${candidates[i]}" || return 2
  done

  if [[ "${force_scripts}" != "Y" && -f "${targets[5]}" ]] &&
     grep -q '^# Do NOT modify code below' "${targets[5]}" 2>/dev/null &&
     grep -q '^# Do NOT modify code below' "${downloads[5]}" 2>/dev/null; then
    old_header="$(awk '/^# Do NOT modify code below/{exit} {print}' "${targets[5]}")"
    new_runtime="$(awk 'copy || /^# Do NOT modify code below/{copy=1; print}' "${downloads[5]}")"
    printf '%s\n%s\n' "${old_header}" "${new_runtime}" > "${candidates[5]}" ||
      return 2
  else
    cp -- "${downloads[5]}" "${candidates[5]}" || return 2
  fi
  if ! bash -n "${candidates[5]}" >/dev/null 2>&1; then
    log_warn "Preserved common env header failed shell validation."
    return 2
  fi

  for (( i = 0; i < bundle_count; i++ )); do
    chmod 0644 "${candidates[i]}" || return 2
    changed[i]="N"
    if [[ ! -f "${targets[i]}" ]] ||
       ! cmp -s "${targets[i]}" "${candidates[i]}" ||
       [[ -z "$(find "${targets[i]}" -prune -perm 0644 -print)" ]]; then
      changed[i]="Y"
    fi
  done

  # Prepare same-directory replacements and rollback copies before committing.
  for (( i = 0; i < bundle_count; i++ )); do
    [[ "${changed[i]}" == "Y" ]] || continue
    target_dir="$(dirname "${targets[i]}")"
    target_name="$(basename "${targets[i]}")"
    [[ -d "${target_dir}" ]] || return 2
    commit_tmps[i]="$(mktemp "${target_dir}/.${target_name}.commit.XXXXXX")" ||
      return 2
    if ! cp -- "${candidates[i]}" "${commit_tmps[i]}" ||
       ! chmod 0644 "${commit_tmps[i]}"; then
      return 2
    fi

    backups[i]="${stage_root}/backup.${i}"
    if [[ -e "${targets[i]}" ]]; then
      existed[i]="Y"
      cp -p -- "${targets[i]}" "${backups[i]}" || return 2
    else
      existed[i]="N"
    fi
  done

  transaction_active="Y"
  for (( i = 0; i < bundle_count; i++ )); do
    committed_count=$((i + 1))
    [[ "${changed[i]}" == "Y" ]] || continue
    if ! mv -f -- "${commit_tmps[i]}" "${targets[i]}"; then
      if _dispatcher_runtime_rollback "${committed_count}"; then
        transaction_active="N"
      fi
      return 2
    fi
    commit_tmps[i]=""
    if ! cmp -s "${candidates[i]}" "${targets[i]}" ||
       [[ -z "$(find "${targets[i]}" -prune -perm 0644 -print)" ]]; then
      if _dispatcher_runtime_rollback "${committed_count}"; then
        transaction_active="N"
      fi
      return 2
    fi
  done
  transaction_active="N"

  archive_stamp="$(date +%s)"
  for (( i = 0; i < bundle_count; i++ )); do
    [[ "${changed[i]}" == "Y" && "${existed[i]:-N}" == "Y" ]] || continue
    target_name="$(basename "${targets[i]}")"
    if [[ ${i} -eq 5 ]]; then
      archive_name="${target_name}_bkp${archive_stamp}"
    else
      archive_name="${sources[i]//\//_}_${target_name}_bkp${archive_stamp}"
    fi
    cp -f -- "${backups[i]}" "${NODE_HOME}/scripts/archive/${archive_name}" ||
      log_warn "Could not archive the previous ${target_name}; the runtime bundle is installed."
  done

  return 0
)

dispatcher_cntools_copy_tree() {
  cp -R -- "$1/." "$2/"
}

dispatcher_cntools_move_tree() {
  mv -- "$1" "$2"
}

# Runtime data is never executed or normalized as downloaded script payload.
dispatcher_cntools_runtime_data_safe() {
  local directory="${1:-}" entry="" mode=""

  [[ "${directory}" = /* && -d "${directory}" &&
     ! -L "${directory}" && -O "${directory}" ]] || return 1
  while IFS= read -r -d '' entry; do
    [[ ! "${entry}" =~ [[:cntrl:]] && ! -L "${entry}" &&
       -O "${entry}" && -r "${entry}" &&
       ( ( -d "${entry}" && -x "${entry}" ) || -f "${entry}" ) ]] || return 1
    if mode="$(stat -c '%a' -- "${entry}" 2>/dev/null)"; then :
    elif mode="$(stat -f '%Lp' "${entry}" 2>/dev/null)"; then :
    else return 1; fi
    [[ "${mode}" =~ ^[0-7]{3,4}$ ]] && (( (8#${mode} & 077) == 0 )) || return 1
  done < <(find "${directory}" -print0)
}

# Install the complete CNTools directory as a single generation. The old tree
# is kept inside the same-filesystem staging directory until the candidate has
# been installed and revalidated, which permits rollback on every failure.
dispatcher_install_cntools_tree() (
  local source_directory=""
  local scripts_directory="${NODE_HOME:-}/scripts"
  local target_directory="${NODE_HOME:-}/scripts/cntools"
  local stage_root=""
  local candidate_directory=""
  local previous_directory=""
  local persisted_directory=""
  local target_lock_acquired="N"
  local target_existed="N"
  local previous_moved="N"
  local candidate_moved="N"
  local transaction_active="N"

  _dispatcher_cntools_safe_remove() {
    local remove_path="${1:-}"

    if [[ -n "${stage_root}" &&
          "${remove_path}" = "${stage_root}" &&
          "$(dirname "${remove_path}")" = "${scripts_directory}" &&
          "$(basename "${remove_path}")" == .cntools-install.* &&
          -d "${remove_path}" &&
          ! -L "${remove_path}" ]]; then
      rm -rf -- "${remove_path}"
    elif [[ "${remove_path}" = "${target_directory}" &&
            -d "${remove_path}" &&
            ! -L "${remove_path}" ]]; then
      rm -rf -- "${remove_path}"
    else
      return 1
    fi
  }

  _dispatcher_cntools_permissions_valid() {
    local cntools_tree="${1:-}"
    local runtime_directory=""

    [[ -n "${cntools_tree}" &&
       -d "${cntools_tree}" &&
       ! -L "${cntools_tree}" &&
       -z "$(find "${cntools_tree}" \
         \( -path "${cntools_tree}/.state" -o -path "${cntools_tree}/.cache" -o \
            -path "${cntools_tree}/.transactions" \) -prune -o \
         -type d ! -perm 0755 -print -quit)" &&
       -z "$(find "${cntools_tree}" \
         \( -path "${cntools_tree}/.state" -o -path "${cntools_tree}/.cache" -o \
            -path "${cntools_tree}/.transactions" \) -prune -o -type f \
         ! -path "${cntools_tree}/cntools_main.sh" \
         ! -perm 0644 -print -quit)" &&
       -n "$(find "${cntools_tree}/cntools_main.sh" -prune \
         -type f -perm 0755 -print)" ]] || return 1
    for runtime_directory in "${cntools_tree}/.state" "${cntools_tree}/.cache" \
        "${cntools_tree}/.transactions"; do
      if [[ -e "${runtime_directory}" || -L "${runtime_directory}" ]]; then
        dispatcher_cntools_runtime_data_safe "${runtime_directory}" || return 1
      fi
    done
    return 0
  }

  _dispatcher_cntools_cleanup() {
    local saved_status="${1:-$?}"
    local cleanup_stage="Y"

    trap - EXIT HUP INT QUIT TERM
    if [[ "${transaction_active}" = "Y" ]]; then
      if [[ "${candidate_moved}" = "Y" &&
            ! -e "${candidate_directory}" &&
            ! -L "${candidate_directory}" &&
            ( -e "${target_directory}" || -L "${target_directory}" ) ]]; then
        _dispatcher_cntools_safe_remove "${target_directory}" || {
          log_warn "Could not remove an invalid CNTools candidate during rollback."
          cleanup_stage="N"
        }
      fi
      if [[ "${previous_moved}" = "Y" &&
            -d "${previous_directory}" &&
            ! -L "${previous_directory}" ]]; then
        if [[ -e "${target_directory}" || -L "${target_directory}" ]]; then
          log_warn "Could not restore the previous CNTools tree because the target is occupied; recovery copy remains at ${previous_directory}."
          cleanup_stage="N"
        elif ! command mv -- "${previous_directory}" "${target_directory}"; then
          log_warn "Could not restore the previous CNTools tree from ${previous_directory}."
          cleanup_stage="N"
        fi
      fi
    fi
    if [[ "${cleanup_stage}" = "Y" &&
          -n "${stage_root}" && -d "${stage_root}" ]]; then
      _dispatcher_cntools_safe_remove "${stage_root}" ||
        log_warn "Could not remove CNTools staging directory ${stage_root}."
    fi
    if [[ "${target_lock_acquired}" = "Y" ]]; then
      deployment_target_lock_release
    fi
    return "${saved_status}"
  }

  trap '_dispatcher_cntools_cleanup "$?"' EXIT
  trap 'exit 2' HUP INT QUIT TERM

  [[ -n "${NODE_HOME:-}" &&
     "${NODE_HOME}" = /* &&
     -d "${NODE_HOME}" &&
     ! -L "${NODE_HOME}" &&
     -d "${scripts_directory}" &&
     ! -L "${scripts_directory}" ]] || {
    log_warn "The CNTools target layout is missing or unsafe."
    return 2
  }
  deployment_target_lock_acquire "${NODE_HOME}" || return 2
  target_lock_acquired="Y"
  if [[ -e "${target_directory}" || -L "${target_directory}" ]]; then
    [[ -d "${target_directory}" &&
       ! -L "${target_directory}" &&
       -O "${target_directory}" ]] || {
      log_warn "The installed CNTools target is not a safe owned directory."
      return 2
    }
    target_existed="Y"
  fi

  source_directory="$(
    dispatcher_source_directory 'scripts/common-helper-scripts/cntools'
  )" || {
    log_warn "The CNTools source directory is missing or unsafe."
    return 2
  }
  dispatcher_validate_cntools_tree "${source_directory}" Y || return 2

  stage_root="$(mktemp -d "${scripts_directory}/.cntools-install.XXXXXX")" || return 2
  [[ "$(dirname "${stage_root}")" = "${scripts_directory}" &&
     "$(basename "${stage_root}")" == .cntools-install.* &&
     -d "${stage_root}" &&
     ! -L "${stage_root}" &&
     -O "${stage_root}" ]] || return 2
  candidate_directory="${stage_root}/candidate"
  previous_directory="${stage_root}/previous"
  mkdir "${candidate_directory}" || return 2

  dispatcher_cntools_copy_tree "${source_directory}" "${candidate_directory}" || {
    log_warn "Could not stage the CNTools source tree."
    return 2
  }
  dispatcher_validate_cntools_tree "${candidate_directory}" N || return 2
  find "${candidate_directory}" -type d -exec chmod 0755 {} + || return 2
  find "${candidate_directory}" -type f -exec chmod 0644 {} + || return 2
  chmod 0755 "${candidate_directory}/cntools_main.sh" || return 2
  _dispatcher_cntools_permissions_valid "${candidate_directory}" || {
    log_warn "Could not normalize CNTools file permissions."
    return 2
  }
  dispatcher_validate_cntools_tree "${candidate_directory}" N || return 2

  # Copy preferences and saved packages after script permissions are normalized.
  # The previous generation retains its own copies for every rollback path.
  for persisted_directory in .state .transactions; do
    if [[ "${target_existed}" = Y &&
          ( -e "${target_directory}/${persisted_directory}" ||
            -L "${target_directory}/${persisted_directory}" ) ]]; then
      dispatcher_cntools_runtime_data_safe "${target_directory}/${persisted_directory}" || {
        log_warn "CNTools persisted data is not owned and private (${persisted_directory}); the current installation was left unchanged."
        return 2
      }
      [[ ! -e "${candidate_directory}/${persisted_directory}" &&
         ! -L "${candidate_directory}/${persisted_directory}" ]] || return 2
      (umask 077; cp -Rp -- "${target_directory}/${persisted_directory}" \
        "${candidate_directory}/${persisted_directory}") || {
        log_warn "Could not preserve CNTools persisted data (${persisted_directory}); the current installation was left unchanged."
        return 2
      }
      dispatcher_cntools_runtime_data_safe "${candidate_directory}/${persisted_directory}" || return 2
    fi
  done

  transaction_active="Y"
  if [[ "${target_existed}" = "Y" ]]; then
    previous_moved="Y"
    dispatcher_cntools_move_tree "${target_directory}" "${previous_directory}" || {
      log_warn "Could not stage the previous CNTools installation."
      return 2
    }
  fi
  candidate_moved="Y"
  dispatcher_cntools_move_tree "${candidate_directory}" "${target_directory}" || {
    log_warn "Could not install the staged CNTools tree."
    return 2
  }
  dispatcher_validate_cntools_tree "${target_directory}" N || return 2
  _dispatcher_cntools_permissions_valid "${target_directory}" || return 2
  transaction_active="N"
  return 0
)

# Replace the public CNTools entrypoint only after a complete modular tree is
# installed. Existing legacy files are archived before the exact launcher is
# moved into place, so a failed post-install check can restore the prior state.
dispatcher_install_cntools_launcher() (
  local scripts_directory="${NODE_HOME:-}/scripts"
  local target_tree="${NODE_HOME:-}/scripts/cntools"
  local target_launcher="${NODE_HOME:-}/scripts/cntools.sh"
  local legacy_library="${NODE_HOME:-}/scripts/cntools.library"
  local archive_directory="${NODE_HOME:-}/scripts/archive"
  local bash_bin="${GUILD_DEPLOY_PREFLIGHT_BASH_BIN:-bash}"
  local source_launcher=""
  local candidate_launcher=""
  local archive_launcher=""
  local archive_library=""
  local restore_tmp=""
  local target_lock_acquired="N"
  local target_existed="N"
  local library_existed="N"
  local launcher_changed="N"
  local launcher_installed="N"
  local library_retired="N"
  local transaction_active="N"

  _dispatcher_cntools_launcher_rollback() {
    local rollback_ok="Y"

    # Restore the library before the old launcher. If library recovery fails,
    # keep the new launcher active rather than restoring an unusable monolith.
    if [[ "${library_retired}" = "Y" &&
          "${library_existed}" = "Y" ]]; then
      if [[ -f "${legacy_library}" && ! -L "${legacy_library}" ]]; then
        library_retired="N"
      elif [[ -e "${legacy_library}" || -L "${legacy_library}" ]]; then
        rollback_ok="N"
      else
        restore_tmp="$(mktemp "${scripts_directory}/.cntools.library.restore.XXXXXX")" ||
          rollback_ok="N"
        if [[ -n "${restore_tmp}" ]] &&
           cp -p -- "${archive_library}" "${restore_tmp}" &&
           mv -f -- "${restore_tmp}" "${legacy_library}"; then
          restore_tmp=""
          library_retired="N"
        else
          [[ -n "${restore_tmp}" ]] && rm -f -- "${restore_tmp}"
          rollback_ok="N"
        fi
      fi
    fi
    if [[ "${launcher_installed}" = "Y" && "${rollback_ok}" = "Y" ]]; then
      if [[ "${target_existed}" = "Y" ]]; then
        restore_tmp="$(mktemp "${scripts_directory}/.cntools.sh.restore.XXXXXX")" ||
          rollback_ok="N"
        if [[ -n "${restore_tmp}" ]] &&
           cp -p -- "${archive_launcher}" "${restore_tmp}" &&
           mv -f -- "${restore_tmp}" "${target_launcher}"; then
          restore_tmp=""
        else
          [[ -n "${restore_tmp}" ]] && rm -f -- "${restore_tmp}"
          rollback_ok="N"
        fi
      elif ! rm -f -- "${target_launcher}"; then
        rollback_ok="N"
      fi
    fi
    [[ "${rollback_ok}" = "Y" ]]
  }

  _dispatcher_cntools_launcher_cleanup() {
    local saved_status="${1:-$?}"

    trap - EXIT HUP INT QUIT TERM
    if [[ "${transaction_active}" = "Y" ]]; then
      _dispatcher_cntools_launcher_rollback ||
        log_warn "Could not completely restore the previous CNTools launcher state."
    fi
    [[ -n "${candidate_launcher}" ]] && rm -f -- "${candidate_launcher}"
    [[ -n "${restore_tmp}" ]] && rm -f -- "${restore_tmp}"
    if [[ "${target_lock_acquired}" = "Y" ]]; then
      deployment_target_lock_release
    fi
    return "${saved_status}"
  }

  trap '_dispatcher_cntools_launcher_cleanup "$?"' EXIT
  trap 'exit 2' HUP INT QUIT TERM

  source_launcher="$(
    dispatcher_source_path 'scripts/common-helper-scripts/cntools.sh'
  )" || {
    log_warn "The CNTools launcher source is missing or unsafe."
    return 2
  }
  dispatcher_preflight_cntools_launcher || return 2
  [[ -n "${NODE_HOME:-}" &&
     "${NODE_HOME}" = /* &&
     -d "${NODE_HOME}" &&
     ! -L "${NODE_HOME}" &&
     -d "${scripts_directory}" &&
     ! -L "${scripts_directory}" ]] || {
    log_warn "The CNTools launcher target layout is missing or unsafe."
    return 2
  }

  deployment_target_lock_acquire "${NODE_HOME}" || return 2
  target_lock_acquired="Y"
  dispatcher_validate_cntools_tree "${target_tree}" N || {
    log_warn "The installed CNTools tree is unavailable or invalid."
    return 2
  }
  if [[ -e "${target_launcher}" || -L "${target_launcher}" ]]; then
    [[ -f "${target_launcher}" &&
       ! -L "${target_launcher}" &&
       -s "${target_launcher}" ]] || {
      log_warn "The installed CNTools launcher is not a safe regular file."
      return 2
    }
    target_existed="Y"
  fi
  if [[ -e "${legacy_library}" || -L "${legacy_library}" ]]; then
    [[ -f "${legacy_library}" &&
       ! -L "${legacy_library}" &&
       -s "${legacy_library}" ]] || {
      log_warn "The installed legacy CNTools library is not a safe regular file."
      return 2
    }
    library_existed="Y"
  fi
  if [[ -e "${archive_directory}" || -L "${archive_directory}" ]]; then
    [[ -d "${archive_directory}" &&
       ! -L "${archive_directory}" ]] || {
      log_warn "The CNTools archive directory is unsafe."
      return 2
    }
  else
    mkdir -m 0755 -- "${archive_directory}" || return 2
  fi

  candidate_launcher="$(mktemp "${scripts_directory}/.cntools.sh.install.XXXXXX")" ||
    return 2
  cp -- "${source_launcher}" "${candidate_launcher}" || return 2
  chmod 0755 "${candidate_launcher}" || return 2
  "${bash_bin}" -n "${candidate_launcher}" >/dev/null 2>&1 || return 2

  if [[ "${target_existed}" = "N" ]] ||
     ! cmp -s "${candidate_launcher}" "${target_launcher}" ||
     [[ -z "$(find "${target_launcher}" -prune -perm 0755 -print)" ]]; then
    launcher_changed="Y"
  fi
  if [[ "${launcher_changed}" = "N" &&
        "${library_existed}" = "N" ]]; then
    return 0
  fi

  if [[ "${launcher_changed}" = "Y" &&
        "${target_existed}" = "Y" ]]; then
    archive_launcher="$(
      mktemp "${archive_directory}/cntools.sh_bkp$(date +%s).XXXXXX"
    )" || return 2
    cp -p -- "${target_launcher}" "${archive_launcher}" || return 2
  fi
  if [[ "${library_existed}" = "Y" ]]; then
    archive_library="$(
      mktemp "${archive_directory}/cntools.library_bkp$(date +%s).XXXXXX"
    )" || return 2
    cp -p -- "${legacy_library}" "${archive_library}" || return 2
  fi

  transaction_active="Y"
  if [[ "${launcher_changed}" = "Y" ]]; then
    mv -f -- "${candidate_launcher}" "${target_launcher}" || return 2
    candidate_launcher=""
    launcher_installed="Y"
    "${bash_bin}" -n "${target_launcher}" >/dev/null 2>&1 || return 2
    cmp -s "${source_launcher}" "${target_launcher}" || return 2
    [[ -n "$(find "${target_launcher}" -prune -perm 0755 -print)" ]] ||
      return 2
  fi
  if [[ "${library_existed}" = "Y" ]]; then
    library_retired="Y"
    rm -f -- "${legacy_library}" || return 2
    [[ ! -e "${legacy_library}" && ! -L "${legacy_library}" ]] || return 2
  fi
  transaction_active="N"
  return 0
)

# The networks each implementation can be deployed on.
dispatcher_network_supported() { # $1 = implementation, $2 = network
  case "$1:$2" in
    cnode:mainnet|cnode:preprod|cnode:preview|cnode:dijkstra|cnode:musashi|dingo:mainnet|dingo:preprod|dingo:preview|dingo:dijkstra|dingo:musashi|amaru:mainnet|amaru:preprod|amaru:preview) return 0 ;;
    *) return 1 ;;
  esac
}

detect_legacy_network() {
  local genesis="${NODE_HOME}/files/shelley-genesis.json"
  local magic=""
  if [[ -s "${genesis}" ]] && command -v jq >/dev/null 2>&1; then
    magic="$(jq -er '.networkMagic' "${genesis}" 2>/dev/null || true)"
  fi
  case "${magic}" in
    764824073) printf 'mainnet' ;;
    1) printf 'preprod' ;;
    2) printf 'preview' ;;
    6) printf 'dijkstra' ;;
    164) printf 'musashi' ;;
    *) return 1 ;;
  esac
}

detect_partial_target_network() {
  case "${NODE_IMPLEMENTATION}" in
    cnode)
      detect_legacy_network
      ;;
    dingo)
      if [[ -s "${NODE_HOME}/scripts/dingo.env" ]]; then
        sed -n 's/^CARDANO_NETWORK="\([^"]*\)".*/\1/p' \
          "${NODE_HOME}/scripts/dingo.env" | head -n 1
      elif [[ -s "${NODE_HOME}/files/dingo.yaml" ]]; then
        sed -n 's/^[[:space:]]*network:[[:space:]]*"\([^"]*\)".*/\1/p' \
          "${NODE_HOME}/files/dingo.yaml" | head -n 1
      fi
      ;;
    amaru)
      if [[ -s "${NODE_HOME}/scripts/amaru.env" ]]; then
        sed -n 's/^AMARU_NETWORK="\([^"]*\)".*/\1/p' \
          "${NODE_HOME}/scripts/amaru.env" | head -n 1
      fi
      ;;
  esac
}

partial_target_matches_implementation() {
  local adapter="${NODE_HOME}/scripts/adapters/${NODE_IMPLEMENTATION}.adapter"
  if [[ -f "${adapter}" ]] &&
     grep -q "^NODE_ADAPTER_IMPLEMENTATION=\"${NODE_IMPLEMENTATION}\"$" "${adapter}"; then
    return 0
  fi

  case "${NODE_IMPLEMENTATION}" in
    cnode)
      [[ -f "${NODE_HOME}/scripts/cnode.sh" || -f "${NODE_HOME}/files/config.json" ]]
      ;;
    dingo)
      [[ -f "${NODE_HOME}/scripts/dingo.sh" &&
         ( -f "${NODE_HOME}/scripts/dingo.env" || -f "${NODE_HOME}/files/dingo.yaml" ) ]]
      ;;
    amaru)
      [[ -f "${NODE_HOME}/scripts/amaru.sh" && -f "${NODE_HOME}/scripts/amaru.env" ]]
      ;;
  esac
}

# The copy installed at <target>/scripts/guild-deploy.sh manages <target>
# unless -p/-t, NODE_PARENT/NODE_NAME, or the legacy CNODE_PATH/CNODE_NAME
# select another one, or the implementation requested differs from the stored
# one. Only the bootstrap stage infers this: the snapshot child runs from the
# temporary checkout, inherits the exported NODE_PARENT, NODE_NAME, and
# NODE_IMPLEMENTATION, and must match GUILD_DEPLOY_TARGET_PATH.
dispatcher_select_installed_target() {
  local installed_home=""
  local installed_parent=""
  local installed_name=""
  local manifest=""
  local stored_schema=""
  local stored_implementation=""
  local requested_implementation="${NODE_IMPLEMENTATION:-${CNODE_IMPLEMENTATION:-}}"

  [[ -z "${NODE_PARENT:-}${NODE_NAME:-}${CNODE_PATH:-}${CNODE_NAME:-}" ]] || return 0
  [[ "$(basename "${DISPATCHER_SCRIPT_PATH}")" = "guild-deploy.sh" &&
     "$(basename "${DISPATCHER_DIR}")" = "scripts" ]] || return 0
  installed_home="$(dirname "${DISPATCHER_DIR}")"
  installed_parent="$(dirname "${installed_home}")"
  installed_name="$(basename "${installed_home}")"
  manifest="${installed_home}/.deployment.json"
  validate_deployment_path "${installed_parent}" &&
    [[ "${installed_name}" =~ ^[A-Za-z0-9_]+$ ]] || return 0
  [[ -f "${manifest}" && ! -L "${manifest}" ]] || return 0
  stored_schema="$(deployment_json_get "${manifest}" schemaVersion || true)"
  stored_implementation="$(deployment_json_get "${manifest}" implementation || true)"
  [[ "${stored_schema}" = "1" ]] &&
    validate_implementation "${stored_implementation}" || return 0
  [[ -z "${requested_implementation}" ||
     "${requested_implementation}" = "${stored_implementation}" ]] || return 0

  NODE_IMPLEMENTATION="${stored_implementation}"
  NODE_PARENT="${installed_parent}"
  NODE_NAME="${installed_name}"
  log_info "Using ${installed_home}, where this guild-deploy.sh is installed (pass -p/-t to choose another target)."
}

dispatcher_set_defaults() {
  : "${LEGACY_CNODE_TARGET:=N}"
  : "${NETWORK_PRESET:=N}"
  [[ -z "${G_ACCOUNT:-}" ]] && G_ACCOUNT="cardano-community"
  [[ -z "${GUILD_DEPLOY_STRICT_REF:-}" ]] && GUILD_DEPLOY_STRICT_REF="N"
  [[ -z "${CURL_TIMEOUT:-}" ]] && CURL_TIMEOUT=60
  [[ -z "${DOWNLOAD_TIMEOUT:-}" ]] && DOWNLOAD_TIMEOUT=600
  [[ -z "${SUDO:-}" ]] && SUDO="Y"
  [[ -z "${PACKAGE_MANAGER_OUTPUT:-}" ]] && PACKAGE_MANAGER_OUTPUT="compact"
  case "${PACKAGE_MANAGER_OUTPUT}" in
    compact|verbose) ;;
    *) err_exit "PACKAGE_MANAGER_OUTPUT must be compact or verbose." ;;
  esac
  case "${GUILD_DEPLOY_STRICT_REF}" in
    Y|N) ;;
    *) err_exit "GUILD_DEPLOY_STRICT_REF must be Y or N." ;;
  esac

  [[ -z "${NODE_IMPLEMENTATION:-}" ]] && NODE_IMPLEMENTATION="${CNODE_IMPLEMENTATION:-cnode}"
  validate_implementation "${NODE_IMPLEMENTATION}" || err_exit "Unknown node implementation '${NODE_IMPLEMENTATION}'. Expected cnode, dingo, or amaru."

  if [[ -z "${NODE_PORT:-}" ]]; then
    case "${NODE_IMPLEMENTATION}" in
      cnode) NODE_PORT=6000 ;;
      dingo) NODE_PORT=3001 ;;
      amaru) NODE_PORT=3000 ;;
    esac
  fi
  if [[ ! "${NODE_PORT}" =~ ^[0-9]+$ ]] ||
     (( 10#${NODE_PORT} < 1 || 10#${NODE_PORT} > 65535 )); then
    err_exit "NODE_PORT must be an integer from 1 to 65535."
  fi
  NODE_PORT="$((10#${NODE_PORT}))"
  if [[ ! "${DOWNLOAD_TIMEOUT}" =~ ^[0-9]+$ ]] ||
     (( 10#${DOWNLOAD_TIMEOUT} < 1 )); then
    err_exit "DOWNLOAD_TIMEOUT must be a positive integer."
  fi
  DOWNLOAD_TIMEOUT="$((10#${DOWNLOAD_TIMEOUT}))"

  if [[ -z "${CNODE_SKIP_DBSYNC_DOWNLOAD:-}" &&
        -n "${SKIP_DBSYNC_DOWNLOAD:-}" ]]; then
    CNODE_SKIP_DBSYNC_DOWNLOAD="${SKIP_DBSYNC_DOWNLOAD}"
  fi
  [[ -z "${CNODE_SKIP_DBSYNC_DOWNLOAD:-}" ]] &&
    CNODE_SKIP_DBSYNC_DOWNLOAD="N"
  case "${CNODE_SKIP_DBSYNC_DOWNLOAD}" in
    Y|N) ;;
    *) err_exit "CNODE_SKIP_DBSYNC_DOWNLOAD must be Y or N." ;;
  esac
  unset SKIP_DBSYNC_DOWNLOAD

  if [[ -z "${GUILD_SKIP_HARDWARE_WALLET_RULES:-}" &&
        -n "${CNODE_SKIP_HARDWARE_WALLET_RULES:-}" ]]; then
    GUILD_SKIP_HARDWARE_WALLET_RULES="${CNODE_SKIP_HARDWARE_WALLET_RULES}"
  fi
  [[ -z "${GUILD_SKIP_HARDWARE_WALLET_RULES:-}" ]] &&
    GUILD_SKIP_HARDWARE_WALLET_RULES="N"
  case "${GUILD_SKIP_HARDWARE_WALLET_RULES}" in
    Y|N) ;;
    *) err_exit "GUILD_SKIP_HARDWARE_WALLET_RULES must be Y or N." ;;
  esac
  unset CNODE_SKIP_HARDWARE_WALLET_RULES

  [[ -z "${NODE_PARENT:-}" ]] && NODE_PARENT="${CNODE_PATH:-/opt/cardano}"
  validate_deployment_path "${NODE_PARENT}" ||
    err_exit "The parent path must be absolute and contain only letters, digits, /, ., _, +, @, :, or -: ${NODE_PARENT}"
  while [[ "${NODE_PARENT}" != "/" && "${NODE_PARENT}" = */ ]]; do
    NODE_PARENT="${NODE_PARENT%/}"
  done
  validate_deployment_path "${HOME:-}" ||
    err_exit "HOME must be an absolute path containing only deployment-safe characters."

  if [[ -z "${NODE_NAME:-}" ]]; then
    if [[ "${NODE_IMPLEMENTATION}" = "cnode" && -n "${CNODE_NAME:-}" ]]; then
      NODE_NAME="${CNODE_NAME}"
    else
      NODE_NAME="${NODE_IMPLEMENTATION}"
    fi
  fi
  NODE_NAME="$(sanitize_node_name "${NODE_NAME}")"
  [[ "${NODE_NAME}" =~ ^[A-Za-z0-9_]+$ ]] ||
    err_exit "The top-level folder name must resolve to ASCII letters, digits, or underscore."

  NODE_HOME="${NODE_PARENT%/}/${NODE_NAME}"
  NODE_SERVICE="$(printf '%s' "${NODE_NAME}" | tr '[:upper:]' '[:lower:]')"
  validate_deployment_path "${NODE_HOME}" ||
    err_exit "The computed deployment path contains unsupported characters: ${NODE_HOME}"
  [[ "${NODE_SERVICE}" =~ ^[a-z0-9_]+$ ]] ||
    err_exit "The computed service name is invalid: ${NODE_SERVICE}"
  DEPLOYMENT_FILE="${NODE_HOME}/.deployment.json"
  if [[ "${DISPATCHER_LOCK_TARGET:-N}" = "Y" ]]; then
    dispatcher_acquire_target_lock
  fi

  local stored_implementation=""
  local stored_network=""
  local stored_branch=""
  local stored_schema=""
  local stored_status=""
  local stored_repository=""
  local stored_service=""
  local stored_account=""
  if [[ -L "${DEPLOYMENT_FILE}" ||
        ( -e "${DEPLOYMENT_FILE}" && ! -s "${DEPLOYMENT_FILE}" ) ]]; then
    err_exit "Deployment metadata is empty or an unsafe symbolic link: ${DEPLOYMENT_FILE}"
  elif [[ -s "${DEPLOYMENT_FILE}" ]]; then
    command -v jq >/dev/null 2>&1 ||
      err_exit "jq is required to validate existing deployment metadata at ${DEPLOYMENT_FILE}."
    if ! jq -e '
      type == "object" and
      .schemaVersion == 1 and
      (.deploymentStatus == "deploying" or .deploymentStatus == "deployed") and
      (.implementation == "cnode" or .implementation == "dingo" or .implementation == "amaru") and
      (.network | type == "string" and length > 0) and
      (.branch | type == "string" and length > 0) and
      (.repository | type == "string" and test("^[A-Za-z0-9_.-]+/guild-operators$")) and
      ((has("sourceRevision") | not) or
        (.sourceRevision | type == "string" and test("^[0-9a-f]{40}([0-9a-f]{24})?$"))) and
      (.serviceName | type == "string" and length > 0) and
      (.nodeVersion | type == "string") and
      (.targetNodeVersion | type == "string") and
      (.metricsProvider | type == "string" and length > 0) and
      (.capabilities | type == "object") and
      (.capabilities | keys == ["forging", "localCli", "metrics", "n2c"]) and
      (.capabilities.n2c | type == "boolean") and
      (.capabilities.localCli | type == "boolean") and
      (.capabilities.metrics | type == "boolean") and
      (.capabilities.forging | type == "boolean") and
      (
        (.implementation == "cnode" and
          .metricsProvider == "prometheus" and
          .capabilities.n2c == true and
          .capabilities.localCli == true and
          .capabilities.metrics == true and
          .capabilities.forging == true) or
        (.implementation == "dingo" and
          .metricsProvider == "prometheus" and
          .capabilities.n2c == true and
          .capabilities.localCli == true and
          .capabilities.metrics == true and
          .capabilities.forging == true) or
        (.implementation == "amaru" and
          .metricsProvider == "otel" and
          .capabilities.n2c == false and
          .capabilities.localCli == false and
          .capabilities.metrics == true and
          # false in a manifest written before Amaru block production; the
          # next guild-deploy.sh run writes true.
          (.capabilities.forging | type == "boolean"))
      )
    ' "${DEPLOYMENT_FILE}" >/dev/null 2>&1; then
      err_exit "Deployment metadata is malformed, incomplete, or unsupported: ${DEPLOYMENT_FILE}"
    fi
    stored_schema="$(deployment_json_get "${DEPLOYMENT_FILE}" schemaVersion || true)"
    stored_status="$(deployment_json_get "${DEPLOYMENT_FILE}" deploymentStatus || true)"
    stored_implementation="$(deployment_json_get "${DEPLOYMENT_FILE}" implementation || true)"
    stored_network="$(deployment_json_get "${DEPLOYMENT_FILE}" network || true)"
    stored_branch="$(deployment_json_get "${DEPLOYMENT_FILE}" branch || true)"
    stored_repository="$(deployment_json_get "${DEPLOYMENT_FILE}" repository || true)"
    stored_service="$(deployment_json_get "${DEPLOYMENT_FILE}" serviceName || true)"

    [[ "${stored_schema}" = "1" ]] ||
      err_exit "Unsupported or invalid deployment manifest schema in ${DEPLOYMENT_FILE}."
    case "${stored_status}" in
      deploying|deployed) ;;
      *) err_exit "Invalid deployment status in ${DEPLOYMENT_FILE}." ;;
    esac
    [[ -n "${stored_implementation}" ]] || err_exit "Invalid deployment manifest: ${DEPLOYMENT_FILE}"
    [[ -n "${stored_network}" && -n "${stored_branch}" && -n "${stored_repository}" ]] ||
      err_exit "Deployment manifest is missing authoritative target metadata: ${DEPLOYMENT_FILE}"
    [[ "${stored_implementation}" = "${NODE_IMPLEMENTATION}" ]] || err_exit "Target ${NODE_HOME} belongs to '${stored_implementation}', not '${NODE_IMPLEMENTATION}'. Choose another -t value."
    dispatcher_network_supported "${stored_implementation}" "${stored_network}" ||
      err_exit "Unsupported network '${stored_network}' for '${stored_implementation}' in ${DEPLOYMENT_FILE}."
    [[ -n "${stored_service}" && "${stored_service}" = "${NODE_SERVICE}" ]] ||
      err_exit "Deployment manifest serviceName '${stored_service:-missing}' does not match target service '${NODE_SERVICE}'."

    if [[ -n "${stored_repository}" ]]; then
      [[ "${stored_repository}" =~ ^([A-Za-z0-9_.-]+)/guild-operators$ ]] ||
        err_exit "Invalid repository in deployment manifest: ${stored_repository}"
      stored_account="${BASH_REMATCH[1]}"
      if [[ "${G_ACCOUNT_PRESET:-N}" != "Y" ]]; then
        G_ACCOUNT="${stored_account}"
      fi
    fi

    if [[ "${NETWORK_EXPLICIT}" != "Y" && "${NETWORK_PRESET}" != "Y" && -n "${stored_network}" ]]; then
      NETWORK="${stored_network}"
    elif [[ -n "${NETWORK:-}" && -n "${stored_network}" && "${NETWORK}" != "${stored_network}" ]]; then
      err_exit "Target ${NODE_HOME} is configured for '${stored_network}', not '${NETWORK}'. Use a separate target directory."
    fi

    if [[ "${BRANCH_EXPLICIT}" != "Y" && "${BRANCH_PRESET}" != "Y" && -n "${stored_branch}" ]]; then
      BRANCH="${stored_branch}"
    fi
  elif [[ -d "${NODE_HOME}" ]] && find "${NODE_HOME}" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null | grep -q .; then
    local detected_network=""
    if partial_target_matches_implementation; then
      detected_network="$(detect_partial_target_network || true)"
      if [[ "${NETWORK_EXPLICIT}" != "Y" && "${NETWORK_PRESET}" != "Y" &&
            -z "${NETWORK:-}" && -n "${detected_network}" ]]; then
        NETWORK="${detected_network}"
      elif [[ -n "${NETWORK:-}" && -n "${detected_network}" &&
              "${NETWORK}" != "${detected_network}" ]]; then
        err_exit "Target ${NODE_HOME} is configured for '${detected_network}', not '${NETWORK}'. Use a separate target directory."
      fi

      if [[ "${NODE_IMPLEMENTATION}" = "cnode" ]]; then
        LEGACY_CNODE_TARGET="Y"
        if [[ "${BRANCH_EXPLICIT}" != "Y" && "${BRANCH_PRESET}" != "Y" && -s "${NODE_HOME}/scripts/.env_branch" ]]; then
          BRANCH="$(head -n 1 "${NODE_HOME}/scripts/.env_branch")"
        fi
        log_info "Legacy cnode target detected; it will be migrated to .deployment.json."
      else
        log_info "Incomplete ${NODE_IMPLEMENTATION} deployment detected; it will be resumed."
      fi
    elif ! find "${NODE_HOME}" -mindepth 1 \( -type f -o -type l \) -print -quit 2>/dev/null | grep -q .; then
      log_info "Empty deployment directory skeleton detected; deployment will resume."
    else
      err_exit "Refusing to deploy into non-empty unrecognized target ${NODE_HOME}."
    fi
  fi

  if [[ -z "${NETWORK:-}" ]]; then
    if [[ "${NODE_IMPLEMENTATION}" = "cnode" && "${LEGACY_CNODE_TARGET}" != "Y" ]]; then
      NETWORK="mainnet"
    elif [[ "${NODE_IMPLEMENTATION}" = "cnode" ]]; then
      err_exit "Could not determine the network of legacy target ${NODE_HOME}; specify it with -n."
    else
      err_exit "The ${NODE_IMPLEMENTATION} profile requires a network: specify it with -n, for example -n preprod or -n preview."
    fi
  fi
  if [[ -z "${BRANCH:-}" ]]; then
    case "${NETWORK}" in
      dijkstra|musashi)
        BRANCH="${GUILD_PRERELEASE_BRANCH}"
        log_info "${NETWORK} is a pre-release network, so it deploys from ${BRANCH}. Use -b to choose another branch."
        ;;
      *) BRANCH="master" ;;
    esac
  fi
  validate_branch_name "${BRANCH}" || err_exit "Invalid branch name '${BRANCH}'."
  validate_account_name "${G_ACCOUNT}" || err_exit "Invalid GitHub account '${G_ACCOUNT}'."

  [[ "${SUDO}" = "Y" ]] && sudo="sudo" || sudo=""
  if [[ "${SUDO}" = "Y" && "$(id -u)" -eq 0 ]]; then
    err_exit "Please run as a non-root user, or set SUDO=N for a controlled container build."
  fi

  REPO_RAW="https://raw.githubusercontent.com/${G_ACCOUNT}/guild-operators"
  URL_RAW="${REPO_RAW}/${BRANCH}"

  export G_ACCOUNT GUILD_DEPLOY_STRICT_REF
  export CURL_TIMEOUT DOWNLOAD_TIMEOUT SUDO sudo
  export PACKAGE_MANAGER_OUTPUT
  export GUILD_SKIP_HARDWARE_WALLET_RULES
  export NODE_IMPLEMENTATION NODE_PARENT NODE_NAME NODE_HOME NODE_SERVICE
  export NODE_PORT NETWORK BRANCH REPO_RAW URL_RAW S_ARGS
  if [[ "${NODE_IMPLEMENTATION}" = "cnode" ]]; then
    export CNODE_SKIP_DBSYNC_DOWNLOAD
  else
    unset CNODE_SKIP_DBSYNC_DOWNLOAD
  fi

  # Compatibility aliases used by the current cnode implementation profile.
  CNODE_PATH="${NODE_PARENT}"
  CNODE_NAME="${NODE_NAME}"
  CNODE_HOME="${NODE_HOME}"
  CNODE_VNAME="${NODE_SERVICE}"
  export CNODE_PATH CNODE_NAME CNODE_HOME CNODE_VNAME
}

dispatcher_profile_relative_path() {
  case "${NODE_IMPLEMENTATION}" in
    cnode) printf 'scripts/cnode-helper-scripts/deploy-cnode.sh' ;;
    dingo) printf 'scripts/dingo-helper-scripts/deploy-dingo.sh' ;;
    amaru) printf 'scripts/amaru-helper-scripts/deploy-amaru.sh' ;;
  esac
}

dispatcher_load_profile() {
  local relative_path
  relative_path="$(dispatcher_profile_relative_path)"
  PROFILE_PATH="$(dispatcher_source_path "${relative_path}")" ||
    err_exit "Could not load ${relative_path} from the prepared source snapshot."
  log_progress "Loading ${NODE_IMPLEMENTATION} deployment profile" "${BRANCH}"

  if ! bash -n "${PROFILE_PATH}"; then
    err_exit "Deployment profile ${relative_path} failed shell validation."
  fi
  # shellcheck source=/dev/null
  if ! . "${PROFILE_PATH}"; then
    err_exit "Deployment profile ${relative_path} failed while loading."
  fi

  local function_name="deploy_${NODE_IMPLEMENTATION}_profile"
  declare -F "${function_name}" >/dev/null ||
    err_exit "Deployment profile ${relative_path} does not expose ${function_name}."
  PROFILE_ENTRYPOINT="${function_name}"
}

# Binary layout
#
# Every binary a deployment runs lives in ${NODE_HOME}/bin. Older deployments
# keep theirs in ~/.local/bin, shared by all deployments of the OS user. The
# preflight below changes nothing on the target. It either stops with
# instructions, or records which tools to copy across so the deployment keeps
# running the versions it has now.

dispatcher_layout_primary_binary() {
  case "${1:-${NODE_IMPLEMENTATION}}" in
    dingo) printf 'dingo' ;;
    amaru) printf 'amaru' ;;
    *) printf 'cardano-node' ;;
  esac
}

# What a shell of this user runs today, ignoring any deployment it has activated.
dispatcher_layout_effective_tool() {
  (
    if [[ -n "${GUILD_ACTIVE_HOME:-}" ]]; then
      PATH=":${PATH}:"
      PATH="${PATH//:${GUILD_ACTIVE_HOME}\/bin:/:}"
      PATH="${PATH#:}"
      PATH="${PATH%:}"
    fi
    PATH="${PATH}:${HOME}/.local/bin"
    command -v "$1" 2>/dev/null
  )
}

dispatcher_layout_tool_version() {
  timeout 30 "$1" version 2>/dev/null | head -n 1 | awk '{print $2}'
}

dispatcher_layout_version_at_least() {
  [[ -n "${2:-}" ]] && printf '%s\n%s\n' "$1" "$2" | sort -C -V
}

# A variable the operator set in this deployment's env file. That file is
# sourced by every Guild script, so reading it this way adds no new trust.
dispatcher_layout_env_value() {
  local env_file="${NODE_HOME}/scripts/env"

  [[ -f "${env_file}" ]] || return 0
  (
    # shellcheck disable=SC2034  # read by the evaluated line
    CNODE_HOME="${NODE_HOME}"
    eval "$(grep -E "^${1}=" "${env_file}" | tail -n 1)" 2>/dev/null
    printf '%s' "${!1:-}"
  )
}

# The node and CLI versions the release for this network requires.
dispatcher_layout_cnode_minimums() {
  local manifest="" overlay=""

  manifest="$(dispatcher_source_path "files/node-implementations/cnode/release.json" 2>/dev/null)" ||
    return 1
  overlay="$(dispatcher_source_path "files/node-implementations/cnode/networks/${NETWORK}.json" 2>/dev/null)" ||
    overlay=""
  if [[ -n "${overlay}" ]]; then
    jq -ers '(.[0] * .[1]) | [.version, .companions["cardano-cli"].version] | @tsv' \
      "${manifest}" "${overlay}" 2>/dev/null
  else
    jq -er '[.version, .companions["cardano-cli"].version] | @tsv' "${manifest}" 2>/dev/null
  fi
}

dispatcher_layout_command() {
  local flags="$1"
  local command="./guild-deploy.sh"

  [[ "${NODE_IMPLEMENTATION}" = "cnode" ]] || command+=" -i ${NODE_IMPLEMENTATION}"
  [[ -z "${flags}" ]] || command+=" -s ${flags}"
  command+=" -n ${NETWORK} -t ${NODE_NAME} -p ${NODE_PARENT}"
  [[ "${BRANCH}" = "master" ]] || command+=" -b ${BRANCH}"
  printf '%s' "${command}"
}

# Stop before anything changes. The caller's deployment is exactly as it was.
dispatcher_layout_stop() {
  printf "\n%sStopped before changing anything on %s.%s\n\n" \
    "${STYLE_RED}" "${NODE_HOME}" "${STYLE_RESET}" >&2
  printf '%s\n' "$@" >&2
  printf '\n' >&2
  exit 1
}

# Stop when the target cannot hold or run binaries, or lacks the room for them.
dispatcher_layout_check_target() {
  local want_download="$1"
  local probe="" needed_kb=102400 free_kb="" tool=""

  [[ -w "${NODE_HOME}" ]] ||
    dispatcher_layout_stop \
      "${NODE_HOME} is not writable by $(id -un), so binaries cannot be installed there." \
      "Run this as the user that owns the deployment, or fix the folder's ownership."

  probe="$(mktemp -d "${NODE_HOME}/.bin-check.XXXXXX" 2>/dev/null)" ||
    dispatcher_layout_stop \
      "Could not create files in ${NODE_HOME}. Check that the disk is not read-only or full."
  printf '#!/bin/sh\nexit 0\n' > "${probe}/probe" 2>/dev/null
  chmod 0755 "${probe}/probe" 2>/dev/null
  if ! "${probe}/probe" >/dev/null 2>&1; then
    rm -rf -- "${probe}"
    dispatcher_layout_stop \
      "Programs cannot run from ${NODE_HOME}, which is probably mounted with noexec." \
      "Remount that disk without noexec, then run this again."
  fi
  rm -rf -- "${probe}"

  [[ "${want_download}" = "Y" ]] && needed_kb=$(( needed_kb + 716800 ))
  for tool in "${BINARY_LAYOUT_COPY[@]}"; do
    needed_kb=$(( needed_kb + $(du -Lk "${HOME}/.local/bin/${tool}" | awk '{print $1}') ))
  done
  free_kb="$(df -Pk "${NODE_HOME}" | awk 'NR==2{print $4}')"
  if [[ "${free_kb}" =~ ^[0-9]+$ ]] && (( free_kb < needed_kb )); then
    dispatcher_layout_stop \
      "${NODE_HOME} needs about $(( needed_kb / 1024 )) MB free for binaries, but has $(( free_kb / 1024 )) MB." \
      "Free up some space, then run this again."
  fi
}

# True when the network's config.json names a Dijkstra genesis in this release and
# the deployment's kept config.json does not. The network's node, cardano-node 12,
# does not start without one. -s u adds it, and -s f replaces the file.
dispatcher_layout_config_lacks_genesis() {
  local config="${NODE_HOME}/files/config.json" shipped=""
  local names='[.. | objects | has("DijkstraGenesisFile")] | any'

  [[ -f "${config}" && ! "${S_ARGS:-}" =~ [uf] ]] || return 1
  shipped="$(dispatcher_source_path "files/configs/cnode/${NETWORK}/config.json" 2>/dev/null)" ||
    return 1
  jq -e "${names}" "${shipped}" >/dev/null 2>&1 &&
    jq -e "${names} | not" "${config}" >/dev/null 2>&1
}

# Decide what a cnode deployment needs. Sets BINARY_LAYOUT_NOTES as well.
dispatcher_layout_check_cnode() {
  local want_download="$1"
  local node_override="" cli_override=""
  local node_binary="" cli_binary="" node_version="" cli_version=""
  local minimums="" minimum_node="" minimum_cli=""
  local strict="Y" needed_flags="d"
  local -a needed=("Install the required versions as well:")

  node_override="$(dispatcher_layout_env_value CNODEBIN)"
  cli_override="$(dispatcher_layout_env_value CCLI)"
  [[ "$(dispatcher_layout_env_value STRICT_VERSION_CHECK)" != "N" ]] || strict="N"

  minimums="$(dispatcher_layout_cnode_minimums || true)"
  if dispatcher_layout_config_lacks_genesis; then
    [[ "${want_download}" != "Y" ]] ||
      dispatcher_layout_stop \
        "cardano-node ${minimums%%$'\t'*} does not start with this deployment's config.json, because it names no Dijkstra genesis." \
        "" \
        "Update the configuration as well. u changes config.json and topology.json in place" \
        "to what this release needs, and keeps a backup of each:" \
        "  $(dispatcher_layout_command "u${S_ARGS:-}")"
    needed_flags="du"
    needed=(
      "Install the required versions as well, and update config.json and topology.json: the new"
      "node does not start without a Dijkstra genesis in config.json. A backup of each is kept:"
    )
  fi

  if [[ -n "${node_override}" ]]; then
    node_binary="${node_override}"
  elif [[ -x "${NODE_HOME}/bin/cardano-node" ]]; then
    node_binary="${NODE_HOME}/bin/cardano-node"
  else
    node_binary="$(dispatcher_layout_effective_tool cardano-node || true)"
  fi
  if [[ -n "${cli_override}" ]]; then
    cli_binary="${cli_override}"
  elif [[ -x "${NODE_HOME}/bin/cardano-cli" ]]; then
    cli_binary="${NODE_HOME}/bin/cardano-cli"
  else
    cli_binary="$(dispatcher_layout_effective_tool cardano-cli || true)"
  fi

  if [[ -z "${node_binary}" || ! -x "${node_binary}" ]]; then
    node_binary=""
    if [[ "${want_download}" != "Y" ]] && dispatcher_directory_has_entries "${NODE_HOME}/db"; then
      dispatcher_layout_stop \
        "This deployment has a chain database, but $(id -un) has no cardano-node." \
        "If it belongs to another OS user, run this as that user." \
        "Otherwise install the binaries:" \
        "  $(dispatcher_layout_command "${needed_flags}${S_ARGS:-}")"
    fi
    return 0
  fi

  [[ -n "${minimums}" && "${strict}" = "Y" ]] || return 0
  IFS=$'\t' read -r minimum_node minimum_cli <<< "${minimums}"
  node_version="$(dispatcher_layout_tool_version "${node_binary}")"
  [[ -n "${cli_binary}" && -x "${cli_binary}" ]] &&
    cli_version="$(dispatcher_layout_tool_version "${cli_binary}")"

  if [[ "${minimum_node}" = "latest" ]]; then
    # The network follows the newest node release (Musashi), so no version is too old.
    BINARY_LAYOUT_NOTES+=("cardano-node ${node_version:-unknown}; this network follows the newest release")
    minimum_node="${node_version:-unknown}"
  else
    BINARY_LAYOUT_NOTES+=("cardano-node ${node_version:-unknown}, needs at least ${minimum_node}")
  fi
  BINARY_LAYOUT_NOTES+=("cardano-cli ${cli_version:-not found}, needs at least ${minimum_cli}")

  # An override keeps winning after a download, so it cannot be fixed with -s d.
  if [[ -n "${node_override}" ]] &&
     ! dispatcher_layout_version_at_least "${minimum_node}" "${node_version}"; then
    dispatcher_layout_stop \
      "CNODEBIN in ${NODE_HOME}/scripts/env points at cardano-node ${node_version:-unknown}, but these scripts need at least ${minimum_node}." \
      "That setting would keep running the old binary, and the node would not start after its next restart." \
      "Upgrade that binary, or remove the CNODEBIN line so the deployment uses its own copy."
  fi
  if [[ -n "${cli_override}" ]] &&
     ! dispatcher_layout_version_at_least "${minimum_cli}" "${cli_version}"; then
    dispatcher_layout_stop \
      "CCLI in ${NODE_HOME}/scripts/env points at cardano-cli ${cli_version:-unknown}, but these scripts need at least ${minimum_cli}." \
      "That setting would keep running the old binary, and the node would not start after its next restart." \
      "Upgrade that binary, or remove the CCLI line so the deployment uses its own copy."
  fi
  [[ -z "${node_override}" ]] ||
    BINARY_LAYOUT_NOTES+=("CNODEBIN in scripts/env is respected. Deployments will not update that file.")
  [[ -z "${cli_override}" ]] ||
    BINARY_LAYOUT_NOTES+=("CCLI in scripts/env is respected. Deployments will not update that file.")

  [[ "${want_download}" != "Y" ]] || return 0
  if ! dispatcher_layout_version_at_least "${minimum_node}" "${node_version}" ||
     ! dispatcher_layout_version_at_least "${minimum_cli}" "${cli_version}"; then
    dispatcher_layout_stop \
      "These scripts need cardano-node ${minimum_node} and cardano-cli ${minimum_cli}." \
      "This deployment has cardano-node ${node_version:-unknown} and cardano-cli ${cli_version:-not found}." \
      "Refreshing only the scripts would stop the node from starting at its next restart." \
      "" \
      "${needed[@]}" \
      "  $(dispatcher_layout_command "${needed_flags}${S_ARGS:-}")" \
      "" \
      "The running node is not touched. The new version takes effect when you restart it," \
      "and a major upgrade can replay the ledger for several hours, so test on a relay first."
  fi
}

# Which of the shared tools this deployment should get its own copy of.
dispatcher_layout_select_copies() {
  local want_download="$1"
  local tool="" shared="${HOME}/.local/bin"
  local -a tools=(cardano-hw-cli cardano-signer gum fzf)

  if [[ "${NODE_IMPLEMENTATION}" = "cnode" ]]; then
    tools+=(cncli ogmios mithril-signer mithril-client)
    # -s d installs these itself.
    [[ "${want_download}" = "Y" ]] ||
      tools+=(cardano-node cardano-cli cardano-submit-api bech32 cardano-address cardano-db-sync)
  fi
  for tool in "${tools[@]}"; do
    [[ ! -e "${NODE_HOME}/bin/${tool}" && -x "${shared}/${tool}" && ! -d "${shared}/${tool}" ]] ||
      continue
    # A binary found earlier on PATH is what runs today, and still will.
    [[ "$(dispatcher_layout_effective_tool "${tool}")" = "${shared}/${tool}" ]] || continue
    BINARY_LAYOUT_COPY+=("${tool}")
    if [[ "${tool}" = "cardano-hw-cli" ]]; then
      local module=""
      for module in HID.node HID_hidraw.node; do
        [[ ! -f "${shared}/${module}" ]] || BINARY_LAYOUT_COPY+=("${module}")
      done
    fi
  done
}

dispatcher_binary_layout_preflight() {
  local primary="" want_download="N" layout="new"

  BINARY_LAYOUT_COPY=()
  BINARY_LAYOUT_NOTES=()
  BINARY_LAYOUT_ACTION=""
  primary="$(dispatcher_layout_primary_binary)"
  [[ "${S_ARGS:-}" != *d* ]] || want_download="Y"

  if [[ ! -f "${DEPLOYMENT_FILE:-}" && "${LEGACY_CNODE_TARGET:-N}" != "Y" &&
        ! -f "${NODE_HOME}/scripts/env" ]]; then
    BINARY_LAYOUT_ACTION="New deployment: binaries will go in ${NODE_HOME}/bin."
    return 0
  fi
  if [[ -x "${NODE_HOME}/bin/${primary}" ]]; then
    layout="current"
  elif [[ -x "${HOME}/.local/bin/${primary}" ]] ||
       { [[ "${NODE_IMPLEMENTATION}" = "cnode" ]] &&
         [[ -n "$(dispatcher_layout_effective_tool "${primary}")" ]]; }; then
    layout="shared"
  fi

  # Dingo and Amaru are not on master yet, so a fresh download replaces the old
  # layout and its suffixed CLI names instead of a copy.
  if [[ "${NODE_IMPLEMENTATION}" != "cnode" && "${layout}" = "shared" && "${want_download}" != "Y" ]]; then
    dispatcher_layout_stop \
      "This ${NODE_IMPLEMENTATION} deployment keeps its binaries in ${HOME}/.local/bin." \
      "Install them into the deployment with:" \
      "  $(dispatcher_layout_command "d${S_ARGS:-}")" \
      "The new version takes effect when you restart the service."
  fi
  if [[ "${NODE_IMPLEMENTATION}" = "cnode" ]]; then
    dispatcher_layout_check_cnode "${want_download}"
  fi

  case "${layout}" in
    current)
      BINARY_LAYOUT_ACTION="Binaries are already in ${NODE_HOME}/bin."
      return 0
      ;;
    shared|new)
      dispatcher_layout_select_copies "${want_download}"
      ;;
  esac
  if [[ "${want_download}" = "Y" || ${#BINARY_LAYOUT_COPY[@]} -gt 0 ]]; then
    dispatcher_layout_check_target "${want_download}"
  fi
  if [[ "${want_download}" = "Y" ]]; then
    BINARY_LAYOUT_ACTION="Install the pinned versions into ${NODE_HOME}/bin. They take effect when the service restarts."
  else
    BINARY_LAYOUT_ACTION="Keep the current versions. No restart is needed."
  fi
  if [[ ${#BINARY_LAYOUT_COPY[@]} -gt 0 ]]; then
    BINARY_LAYOUT_ACTION+=" Copy unchanged from ${HOME}/.local/bin: ${BINARY_LAYOUT_COPY[*]}."
  fi
}

dispatcher_binary_layout_print() {
  local note=""

  printf "\n%sBinary layout check%s\n" "${STYLE_BOLD}" "${STYLE_RESET}"
  printf "  Target : %s\n" "${NODE_HOME}"
  for note in "${BINARY_LAYOUT_NOTES[@]}"; do
    printf "  Found  : %s\n" "${note}"
  done
  printf "  Action : %s\n" "${BINARY_LAYOUT_ACTION}"
}

# The old CNTools left priv/wallet, pool and asset writable by the group under a
# umask of 0002, the default for Ubuntu users. CNTools now refuses to work with
# them, so a target coming from the old layout has this write access removed.
# Read access is left as it is.
dispatcher_layout_private_items() {
  [[ "${LEGACY_CNODE_TARGET:-N}" = "Y" && -d "${NODE_HOME}/priv" ]] || return 0
  find "${NODE_HOME}/priv" -mindepth 1 -user "$(id -un)" \
    \( -type d -o -type f \) -perm /022 -print 2>/dev/null
}

dispatcher_layout_protect_private_folders() {
  local item="" count=0

  while IFS= read -r item; do
    chmod go-w -- "${item}" ||
      err_exit "Could not remove group and other write access from ${item}."
    count=$(( count + 1 ))
  done < <(dispatcher_layout_private_items)
  (( count == 0 )) ||
    log_ok "Removed group and other write access under ${NODE_HOME}/priv, which CNTools requires" "${count} items"
}

# Copy to a temporary folder first. When there is no bin folder yet, one rename
# makes the whole set appear at once, so no script ever sees part of it.
dispatcher_copy_shared_binaries() {
  local stage="" tool="" source_file=""

  find "${NODE_HOME}" -mindepth 1 -maxdepth 1 -type d \
    \( -name '.bin-migrate.*' -o -name '.bin-check.*' \) -exec rm -rf {} + 2>/dev/null
  [[ ${#BINARY_LAYOUT_COPY[@]} -gt 0 ]] || return 0

  log_progress "Copying binaries into the deployment" "${NODE_HOME}/bin"
  stage="$(mktemp -d "${NODE_HOME}/.bin-migrate.XXXXXX")" ||
    err_exit "Could not create a temporary folder in ${NODE_HOME}."
  for tool in "${BINARY_LAYOUT_COPY[@]}"; do
    source_file="${HOME}/.local/bin/${tool}"
    if ! cp -pL -- "${source_file}" "${stage}/${tool}" ||
       ! cmp -s -- "${source_file}" "${stage}/${tool}"; then
      rm -rf -- "${stage}"
      err_exit "Could not copy ${source_file} to ${NODE_HOME}. Nothing was changed; run this again."
    fi
  done
  for tool in cardano-node cardano-cli; do
    [[ -f "${stage}/${tool}" ]] || continue
    if [[ "$(dispatcher_layout_tool_version "${stage}/${tool}")" != \
          "$(dispatcher_layout_tool_version "${HOME}/.local/bin/${tool}")" ]]; then
      rm -rf -- "${stage}"
      err_exit "The copy of ${tool} does not report the same version as ${HOME}/.local/bin/${tool}."
    fi
  done
  chmod 0755 "${stage}" ||
    err_exit "Could not set permissions on ${stage}."
  if [[ ! -e "${NODE_HOME}/bin" ]]; then
    mv -- "${stage}" "${NODE_HOME}/bin" ||
      err_exit "Could not move the copied binaries into ${NODE_HOME}/bin."
  else
    for tool in "${BINARY_LAYOUT_COPY[@]}"; do
      mv -n -- "${stage}/${tool}" "${NODE_HOME}/bin/${tool}" ||
        err_exit "Could not move ${tool} into ${NODE_HOME}/bin."
    done
    rm -rf -- "${stage}"
  fi
  BINARY_LAYOUT_COPIED="Y"
  log_ok "Binaries copied unchanged" "${#BINARY_LAYOUT_COPY[@]} files"
}

# Other deployments of this user that still run from ~/.local/bin.
dispatcher_layout_shared_users() {
  local candidate="" implementation="" primary=""
  local -a candidates=("${NODE_PARENT}"/*)
  local -A seen=()

  while IFS= read -r candidate; do
    candidates+=("${candidate}")
  done < <(sed -nE 's/^export [A-Z0-9_]+_HOME="?([^"]+)"?$/\1/p' "${HOME}/.bashrc" 2>/dev/null)
  for candidate in "${candidates[@]}"; do
    [[ -n "${candidate}" && "${candidate}" != "${NODE_HOME}" && -z "${seen[${candidate}]:-}" ]] || continue
    seen["${candidate}"]=1
    [[ -O "${candidate}" && -f "${candidate}/scripts/env" ]] || continue
    implementation="$(jq -r '.implementation // "cnode"' "${candidate}/.deployment.json" 2>/dev/null || true)"
    primary="$(dispatcher_layout_primary_binary "${implementation:-cnode}")"
    [[ -x "${candidate}/bin/${primary}" ]] || printf '%s\n' "${candidate}"
  done
}

# The command that moves each item still on ~/.local/bin over. On cnode only
# the Mithril signer names a binary path: its unit (written by -d) and
# mithril.env's CARDANO_CLI_PATH (written by -e). Every other cnode unit starts
# a script, so one that names ~/.local/bin was made by hand.
dispatcher_binary_layout_unit_advice() {
  local item="" signer="N" reinstall="N"
  local signer_unit="${NODE_SERVICE}-mithril-signer.service"
  local -a commands=() custom=()

  for item in "$@"; do
    case "${item}" in
      "${NODE_HOME}/mithril/mithril.env")
        commands+=("${NODE_HOME}/scripts/mithril-signer.sh -e   # asks the relay and metrics questions again")
        signer="Y"
        ;;
      "${signer_unit}")
        commands+=("${NODE_HOME}/scripts/mithril-signer.sh -d")
        signer="Y"
        ;;
      *)
        if [[ "${NODE_IMPLEMENTATION}" == dingo || "${NODE_IMPLEMENTATION}" == amaru ]]; then
          [[ "${reinstall}" == "Y" ]] ||
            commands+=("${NODE_HOME}/scripts/${NODE_IMPLEMENTATION}.sh install")
          reinstall="Y"
        else
          custom+=("${item}")
        fi
        ;;
    esac
  done
  if [[ "${signer}" == "Y" ]]; then
    if [[ -f "${SYSTEMD_UNIT_DIR:-/etc/systemd/system}/${signer_unit}" ]]; then
      commands+=("sudo systemctl restart ${signer_unit}")
    else
      commands+=("# then restart mithril-signer")
    fi
  fi
  if [[ ${#commands[@]} -gt 0 ]]; then
    printf "  To move them over, run:\n"
    printf "    %s\n" "${commands[@]}"
  fi
  if [[ ${#custom[@]} -gt 0 ]]; then
    printf "  The guild scripts didn't write %s; change the path in it to %s/bin by hand.\n" \
      "${custom[*]}" "${NODE_HOME}"
  fi
}

# What is left for the operator after a deployment. Nothing here changes files:
# ~/.local/bin may be serving other deployments, custom units or hand-kept tools.
dispatcher_binary_layout_report() {
  local shared="${HOME}/.local/bin"
  local tool="" unit="" other=""
  local -a old_copies=() differs=() units=() others=()

  [[ -d "${NODE_HOME}/bin" ]] || return 0
  for tool in cardano-node cardano-cli cardano-submit-api bech32 cardano-address cardano-db-sync \
    cncli ogmios cardano-signer mithril-signer mithril-client cardano-hw-cli HID.node HID_hidraw.node \
    gum fzf dingo amaru otelcol-contrib; do
    [[ -f "${shared}/${tool}" && -f "${NODE_HOME}/bin/${tool}" ]] || continue
    old_copies+=("${tool}")
    cmp -s -- "${shared}/${tool}" "${NODE_HOME}/bin/${tool}" || differs+=("${tool}")
  done
  for unit in "${SYSTEMD_UNIT_DIR:-/etc/systemd/system}/${NODE_SERVICE}"*.service; do
    [[ -f "${unit}" ]] && grep -qF -- "${HOME}/.local/bin" "${unit}" 2>/dev/null && units+=("$(basename "${unit}")")
  done
  if [[ -f "${NODE_HOME}/mithril/mithril.env" ]] &&
     grep -qF -- "${HOME}/.local/bin" "${NODE_HOME}/mithril/mithril.env" 2>/dev/null; then
    units+=("${NODE_HOME}/mithril/mithril.env")
  fi

  if [[ "${BINARY_LAYOUT_COPIED:-N}" = "Y" ]]; then
    printf "\n  This deployment now runs from %s/bin.\n" "${NODE_HOME}"
    # After -s d the shared files are older than these scripts allow.
    if [[ "${S_ARGS:-}" != *d* ]]; then
      printf "  To undo the copy, rename that folder and the deployment returns to the shared files:\n"
      printf "    mv %s/bin %s/bin.disabled\n" "${NODE_HOME}" "${NODE_HOME}"
    fi
  fi
  if [[ ${#units[@]} -gt 0 ]]; then
    printf "\n  These still run binaries from %s:\n" "${shared}"
    printf "    %s\n" "${units[@]}"
    dispatcher_binary_layout_unit_advice "${units[@]}"
  fi
  [[ ${#old_copies[@]} -gt 0 ]] || return 0
  printf "\n  Old copies in %s are no longer used by this deployment:\n" "${shared}"
  printf "    %s\n" "${old_copies[*]}"
  if [[ ${#differs[@]} -gt 0 ]]; then
    printf "  At a prompt they run first unless you source activate, and these now differ: %s\n" "${differs[*]}"
  fi
  while IFS= read -r other; do
    others+=("${other}")
  done < <(dispatcher_layout_shared_users)
  if [[ ${#others[@]} -gt 0 ]]; then
    printf "  Keep them for now. These deployments still use them:\n"
    printf "    %s\n" "${others[@]}"
  elif [[ ${#units[@]} -eq 0 ]]; then
    printf "  No other deployment of this user needs them, so you can remove them:\n"
    printf "    cd %s && rm -f %s\n" "${shared}" "${old_copies[*]}"
  fi
}

# Commands typed by hand use this to pick a deployment's binaries.
dispatcher_install_activate() {
  local source_file=""
  local target="${NODE_HOME}/scripts/activate"
  local staged=""

  source_file="$(dispatcher_source_path "scripts/common-helper-scripts/activate")" || {
    log_warn "The source snapshot has no activate script."
    return 0
  }
  staged="$(mktemp "${target}.tmp.XXXXXX")" ||
    err_exit "Could not stage ${target}."
  if ! cp -- "${source_file}" "${staged}" ||
     ! chmod 0644 "${staged}" ||
     ! mv -f -- "${staged}" "${target}"; then
    rm -f -- "${staged}"
    err_exit "Could not install ${target}."
  fi
}

dispatcher_extract_user_header() {
  local source_file="${1:-}"

  [[ -f "${source_file}" ]] || return 1
  [[ "$(grep -c '^# Do NOT modify code below' "${source_file}" 2>/dev/null)" = "1" ]] ||
    return 1
  awk '/^#!/{copy=1} /^# Do NOT modify code below/{exit} copy' "${source_file}"
}

dispatcher_install_self() {
  local source_file=""
  local target_file="${NODE_HOME}/scripts/guild-deploy.sh"
  local archive_dir="${NODE_HOME}/scripts/archive"
  local staged_file=""
  local user_header=""
  local runtime_body=""

  source_file="$(dispatcher_source_path 'scripts/cnode-helper-scripts/guild-deploy.sh')" ||
    err_exit "Could not stage guild-deploy.sh from the prepared source snapshot."
  [[ -d "${NODE_HOME}/scripts" ]] ||
    err_exit "Deployment profile completed without creating ${NODE_HOME}/scripts."
  if [[ -L "${target_file}" ||
        ( -e "${target_file}" && ! -f "${target_file}" ) ]]; then
    err_exit "Refusing to replace unsafe dispatcher target ${target_file}."
  fi

  if [[ -f "${target_file}" ]]; then
    user_header="$(dispatcher_extract_user_header "${target_file}")" ||
      err_exit "Installed guild-deploy.sh has an invalid user-variable header."
  elif [[ -n "${GUILD_DEPLOY_USER_HEADER:-}" ]]; then
    user_header="${GUILD_DEPLOY_USER_HEADER}"
  else
    user_header="$(dispatcher_extract_user_header "${source_file}")" ||
      err_exit "Source guild-deploy.sh has an invalid user-variable header."
  fi
  runtime_body="$(awk '/^# Do NOT modify code below/{copy=1} copy' "${source_file}")"
  [[ -n "${user_header}" && -n "${runtime_body}" ]] ||
    err_exit "Could not prepare the installed guild-deploy.sh."

  staged_file="$(mktemp "${NODE_HOME}/scripts/.guild-deploy.sh.install.XXXXXX")" ||
    err_exit "Could not create dispatcher installation staging file."
  if ! printf '%s\n%s\n' "${user_header}" "${runtime_body}" > "${staged_file}" ||
     ! bash -n "${staged_file}" ||
     ! chmod 0755 "${staged_file}"; then
    rm -f -- "${staged_file}"
    err_exit "Could not validate the installed guild-deploy.sh candidate."
  fi

  if [[ -f "${target_file}" ]] &&
     cmp -s "${target_file}" "${staged_file}" &&
     [[ -n "$(find "${target_file}" -prune -perm 0755 -print)" ]]; then
    rm -f -- "${staged_file}"
    log_ok "guild-deploy.sh is current" "${target_file}"
    return 0
  fi

  mkdir -p "${archive_dir}" || {
    rm -f -- "${staged_file}"
    err_exit "Could not create the dispatcher archive directory."
  }
  if [[ -f "${target_file}" ]]; then
    cp -p -- "${target_file}" \
      "${archive_dir}/guild-deploy.sh_bkp$(date +%s).$$" || {
      rm -f -- "${staged_file}"
      err_exit "Could not archive the installed guild-deploy.sh."
    }
  fi
  mv -f -- "${staged_file}" "${target_file}" || {
    rm -f -- "${staged_file}"
    err_exit "Could not atomically install guild-deploy.sh."
  }
  log_ok "guild-deploy.sh installed" "${target_file}"
}

dispatcher_capability_default() {
  local capability="$1"
  case "${NODE_IMPLEMENTATION}:${capability}" in
    cnode:n2c|cnode:local_cli|cnode:metrics|cnode:forging) printf 'true' ;;
    dingo:n2c|dingo:local_cli|dingo:metrics|dingo:forging) printf 'true' ;;
    amaru:metrics|amaru:forging) printf 'true' ;;
    *) printf 'false' ;;
  esac
}

dispatcher_metrics_provider() {
  if [[ -n "${PROFILE_METRICS_PROVIDER:-}" ]]; then
    printf '%s' "${PROFILE_METRICS_PROVIDER}"
  else
    case "${NODE_IMPLEMENTATION}" in
      cnode|dingo) printf 'prometheus' ;;
      amaru) printf 'otel' ;;
    esac
  fi
}

dispatcher_detect_node_version() {
  local binary=""
  local binary_path=""
  case "${NODE_IMPLEMENTATION}" in
    cnode) binary="cardano-node" ;;
    dingo) binary="dingo" ;;
    amaru) binary="amaru" ;;
  esac
  if [[ -x "${NODE_HOME}/bin/${binary}" ]]; then
    binary_path="${NODE_HOME}/bin/${binary}"
  elif [[ -x "${HOME}/.local/bin/${binary}" ]]; then
    binary_path="${HOME}/.local/bin/${binary}"
  elif command -v "${binary}" >/dev/null 2>&1; then
    binary_path="$(command -v "${binary}")"
  else
    return 0
  fi

  if [[ "${NODE_IMPLEMENTATION}" = "amaru" ]]; then
    "${binary_path}" --version 2>/dev/null | head -n 1 | tr -d '\r' || true
  else
    "${binary_path}" version 2>/dev/null | head -n 1 | tr -d '\r' || true
  fi
}

dispatcher_json_escape() {
  local value="${1:-}"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\b'/\\b}"
  value="${value//$'\f'/\\f}"
  value="${value//$'\n'/\\n}"
  value="${value//$'\r'/\\r}"
  value="${value//$'\t'/\\t}"
  printf '%s' "${value}"
}

dispatcher_validate_capability() {
  case "$1" in
    true|false) return 0 ;;
    *) err_exit "Deployment profile supplied an invalid capability value '$1'." ;;
  esac
}

dispatcher_write_manifest() {
  local deployment_status="${1:-deployed}"
  local announce="${2:-Y}"
  [[ -d "${NODE_HOME}" ]] || err_exit "Deployment profile completed without creating ${NODE_HOME}."
  case "${deployment_status}" in
    deploying|deployed) ;;
    *) err_exit "Invalid deployment status '${deployment_status}'." ;;
  esac

  local node_version
  local manifest_tmp
  local cap_n2c
  local cap_local_cli
  local cap_metrics
  local cap_forging
  local metrics_provider
  local target_node_version
  local pending_file pending_separator=''
  local -a pending_files=()
  node_version="$(dispatcher_detect_node_version)"
  target_node_version="${PROFILE_TARGET_NODE_VERSION:-}"
  manifest_tmp="$(mktemp "${NODE_HOME}/.deployment.json.tmp.XXXXXX")" ||
    err_exit "Unable to create a temporary deployment manifest in ${NODE_HOME}."
  cap_n2c="${PROFILE_CAP_N2C:-$(dispatcher_capability_default n2c)}"
  cap_local_cli="${PROFILE_CAP_LOCAL_CLI:-$(dispatcher_capability_default local_cli)}"
  cap_metrics="${PROFILE_CAP_METRICS:-$(dispatcher_capability_default metrics)}"
  cap_forging="${PROFILE_CAP_FORGING:-$(dispatcher_capability_default forging)}"
  metrics_provider="$(dispatcher_metrics_provider)"
  dispatcher_validate_capability "${cap_n2c}"
  dispatcher_validate_capability "${cap_local_cli}"
  dispatcher_validate_capability "${cap_metrics}"
  dispatcher_validate_capability "${cap_forging}"

  if ! {
    printf '{\n'
    printf '  "schemaVersion": 1,\n'
    printf '  "deploymentStatus": "%s",\n' "$(dispatcher_json_escape "${deployment_status}")"
    printf '  "implementation": "%s",\n' "$(dispatcher_json_escape "${NODE_IMPLEMENTATION}")"
    printf '  "network": "%s",\n' "$(dispatcher_json_escape "${NETWORK}")"
    printf '  "branch": "%s",\n' "$(dispatcher_json_escape "${BRANCH}")"
    printf '  "repository": "%s/guild-operators",\n' "$(dispatcher_json_escape "${G_ACCOUNT}")"
    if [[ -n "${GUILD_SOURCE_REVISION:-}" ]]; then
      printf '  "sourceRevision": "%s",\n' "$(dispatcher_json_escape "${GUILD_SOURCE_REVISION}")"
    fi
    printf '  "serviceName": "%s",\n' "$(dispatcher_json_escape "${NODE_SERVICE}")"
    printf '  "nodeVersion": "%s",\n' "$(dispatcher_json_escape "${node_version}")"
    printf '  "targetNodeVersion": "%s",\n' "$(dispatcher_json_escape "${target_node_version}")"
    printf '  "metricsProvider": "%s",\n' "$(dispatcher_json_escape "${metrics_provider}")"
    # Kept configuration files this release would change. The refresh left them
    # as they were; guild-deploy.sh -s u updates them. gLiveView shows this.
    read -r -a pending_files <<< "${PROFILE_PENDING_CONFIG_FILES:-}"
    if (( ${#pending_files[@]} > 0 )); then
      printf '  "pendingConfigUpdate": {\n'
      printf '    "reason": "%s",\n' "$(dispatcher_json_escape "${PROFILE_PENDING_CONFIG_REASON:-}")"
      printf '    "files": ['
      for pending_file in "${pending_files[@]}"; do
        printf '%s"%s"' "${pending_separator}" "$(dispatcher_json_escape "${pending_file}")"
        pending_separator=', '
      done
      printf ']\n'
      printf '  },\n'
    fi
    printf '  "capabilities": {\n'
    printf '    "n2c": %s,\n' "${cap_n2c}"
    printf '    "localCli": %s,\n' "${cap_local_cli}"
    printf '    "metrics": %s,\n' "${cap_metrics}"
    printf '    "forging": %s\n' "${cap_forging}"
    printf '  }\n'
    printf '}\n'
  } > "${manifest_tmp}"; then
    rm -f -- "${manifest_tmp}"
    err_exit "Unable to write the temporary deployment manifest."
  fi

  if command -v jq >/dev/null 2>&1; then
    if ! jq -e . "${manifest_tmp}" >/dev/null 2>&1; then
      rm -f -- "${manifest_tmp}"
      err_exit "Generated deployment manifest is invalid."
    fi
  fi
  if ! chmod 644 "${manifest_tmp}"; then
    rm -f -- "${manifest_tmp}"
    err_exit "Unable to set deployment manifest permissions."
  fi

  if [[ "${deployment_status}" = "deployed" && -f "${NODE_HOME}/scripts/.env_branch" ]]; then
    if ! mkdir -p "${NODE_HOME}/scripts/archive"; then
      rm -f -- "${manifest_tmp}"
      err_exit "Unable to create the legacy branch archive directory."
    fi
    if ! mv -f -- "${NODE_HOME}/scripts/.env_branch" \
      "${NODE_HOME}/scripts/archive/.env_branch_migrated_$(date +%s).$$"; then
      rm -f -- "${manifest_tmp}"
      err_exit "Unable to archive the legacy scripts/.env_branch file."
    fi
  fi
  if ! mv -f -- "${manifest_tmp}" "${DEPLOYMENT_FILE}"; then
    rm -f -- "${manifest_tmp}"
    err_exit "Unable to atomically replace ${DEPLOYMENT_FILE}."
  fi
  if [[ "${deployment_status}" = "deployed" && "${announce}" = "Y" ]]; then
    log_ok "Deployment metadata updated" "${DEPLOYMENT_FILE}"
  fi
}

# An existing deployment is best refreshed with its own copy of
# guild-deploy.sh: it knows the deployment's target and keeps its user
# variables, and it updates itself on every run. Any other copy still works.
dispatcher_note_installed_copy() {
  local installed="${NODE_HOME}/scripts/guild-deploy.sh"
  [[ -f "${installed}" ]] || return 0
  [[ ! -f "${DISPATCHER_SCRIPT_PATH}" || ! "${DISPATCHER_SCRIPT_PATH}" -ef "${installed}" ]] || return 0
  log_info "This deployment has its own guild-deploy.sh: ${installed}. Use it for later refreshes; it knows the deployment's target and keeps its settings."
}

# The kept files this release would change, repeated at the end because the
# profile's own warning scrolls away in a long run.
dispatcher_pending_config_report() {
  local -a pending_files=()
  read -r -a pending_files <<< "${PROFILE_PENDING_CONFIG_FILES:-}"
  (( ${#pending_files[@]} > 0 )) || return 0
  printf "\n  %s! Kept as they were, although this release changes them:%s %s\n" \
    "${STYLE_YELLOW}" "${STYLE_RESET}" "${pending_files[*]}"
  [[ -z "${PROFILE_PENDING_CONFIG_REASON:-}" ]] || printf "    %s\n" "${PROFILE_PENDING_CONFIG_REASON}"
  printf "    Update them in place, keeping a backup:\n      %s/scripts/guild-deploy.sh -s u\n" "${NODE_HOME}"
}

dispatcher_mark_in_progress() {
  dispatcher_write_manifest deploying
}

# The node and its helpers need only the scripts and configuration. Profiles
# call this once those are in place, so a later failure in another component,
# such as a binary or tool download, cannot keep the node from starting.
dispatcher_mark_payload_ready() {
  dispatcher_write_manifest deployed N
}

cleanup_dispatcher() {
  if [[ "${DISPATCHER_SOURCE_TMP_OWNED:-N}" = "Y" &&
        -n "${GUILD_SOURCE_TMP_DIR:-}" &&
        "${GIT_SOURCE_ROOT:-}" = "${GUILD_SOURCE_TMP_DIR}/repository" &&
        "$(basename "${GUILD_SOURCE_TMP_DIR}")" = guild-operators-source.* &&
        -d "${GUILD_SOURCE_TMP_DIR}" &&
        ! -L "${GUILD_SOURCE_TMP_DIR}" ]]; then
    rm -rf -- "${GUILD_SOURCE_TMP_DIR}"
  fi
  dispatcher_release_target_lock
}

guild_deploy_main() {
  local snapshot_stage="${GUILD_DEPLOY_SNAPSHOT_STAGE:-bootstrap}"
  local resolved_source_account="${GUILD_DEPLOY_SOURCE_ACCOUNT:-}"
  local resolved_source_branch="${GUILD_DEPLOY_SOURCE_BRANCH:-}"
  local expected_source_revision="${GUILD_DEPLOY_SOURCE_REVISION:-}"
  local expected_target_path="${GUILD_DEPLOY_TARGET_PATH:-}"
  local expected_target_state="${GUILD_DEPLOY_TARGET_STATE_TOKEN:-}"
  local current_target_state=""
  local inherited_user_header="${GUILD_DEPLOY_USER_HEADER:-}"
  local -a original_args=("$@")

  # Never trust source or cleanup paths inherited from the caller's environment.
  unset GUILD_DEPLOY_SNAPSHOT_STAGE GUILD_DEPLOY_SOURCE_ACCOUNT
  unset GUILD_DEPLOY_SOURCE_BRANCH GUILD_DEPLOY_SOURCE_REVISION
  unset GUILD_DEPLOY_TARGET_PATH
  unset GUILD_DEPLOY_TARGET_STATE_TOKEN
  unset GUILD_DEPLOY_USER_HEADER
  GIT_SOURCE_ROOT=""
  GUILD_SOURCE_REVISION=""
  GUILD_SOURCE_TMP_DIR=""
  DISPATCHER_SOURCE_TMP_OWNED="N"
  unset GUILD_DEPLOY_LOCK_HELD_FOR
  unset DISPATCHER_LOCK_KIND DISPATCHER_LOCK_PATH
  unset DISPATCHER_LOCK_CANONICAL_TARGET DISPATCHER_LOCK_OWNER_PID
  unset PROFILE_PATH PROFILE_ENTRYPOINT PROFILE_TARGET_NODE_VERSION
  unset PROFILE_METRICS_PROVIDER PROFILE_CAP_N2C PROFILE_CAP_LOCAL_CLI
  unset PROFILE_CAP_METRICS PROFILE_CAP_FORGING
  trap cleanup_dispatcher EXIT

  NODE_IMPLEMENTATION_EXPLICIT="N"
  NETWORK_EXPLICIT="N"
  NETWORK_PRESET="N"
  NODE_NAME_EXPLICIT="N"
  BRANCH_EXPLICIT="N"
  BRANCH_PRESET="N"
  G_ACCOUNT_PRESET="N"
  LEGACY_CNODE_TARGET="N"
  DISPATCHER_LOCK_TARGET="N"
  DEPLOY_CHECK_ONLY="N"
  BINARY_LAYOUT_COPIED="N"
  S_ARGS="${S_ARGS:-}"
  [[ -n "${BRANCH:-}" ]] && BRANCH_PRESET="Y"
  [[ -n "${NETWORK:-}" ]] && NETWORK_PRESET="Y"
  [[ -n "${G_ACCOUNT:-}" ]] && G_ACCOUNT_PRESET="Y"
  OPTIND=1

  while getopts ":g:i:n:p:t:s:b:hCu" opt; do
    case "${opt}" in
      g)
        G_ACCOUNT="${OPTARG}"
        G_ACCOUNT_PRESET="Y"
        ;;
      i)
        NODE_IMPLEMENTATION="${OPTARG}"
        NODE_IMPLEMENTATION_EXPLICIT="Y"
        ;;
      n)
        NETWORK="${OPTARG}"
        NETWORK_EXPLICIT="Y"
        ;;
      p) NODE_PARENT="${OPTARG}" ;;
      t)
        NODE_NAME="${OPTARG}"
        NODE_NAME_EXPLICIT="Y"
        ;;
      s) S_ARGS="${OPTARG}" ;;
      b)
        BRANCH="${OPTARG}"
        BRANCH_EXPLICIT="Y"
        ;;
      h)
        dispatcher_usage
        return 0
        ;;
      C) DEPLOY_CHECK_ONLY="Y" ;;
      u)
        [[ "${snapshot_stage}" != "bootstrap" ]] ||
          log_info "-u is no longer needed and is ignored."
        ;;
      :)
        err_exit "Option -${OPTARG} requires an argument."
        ;;
      \?)
        dispatcher_usage >&2
        err_exit "Unknown option -${OPTARG}."
        ;;
    esac
  done
  shift $((OPTIND - 1))
  [[ $# -eq 0 ]] || err_exit "Unexpected positional arguments: $*"

  case "${snapshot_stage}" in
    bootstrap)
      # Run from memory, as with bash <(curl ...), the script is not a file;
      # the snapshot step then finds the user variables itself.
      if [[ -f "${DISPATCHER_SCRIPT_PATH}" ]]; then
        GUILD_DEPLOY_USER_HEADER="$(dispatcher_extract_user_header "${DISPATCHER_SCRIPT_PATH}")" ||
          err_exit "The running guild-deploy.sh has an invalid user-variable header."
      else
        GUILD_DEPLOY_USER_HEADER=""
      fi
      dispatcher_select_installed_target
      DISPATCHER_LOCK_TARGET="Y"
      ;;
    ready)
      validate_account_name "${resolved_source_account}" ||
        err_exit "The prepared source snapshot has an invalid repository account."
      validate_branch_name "${resolved_source_branch}" ||
        err_exit "The prepared source snapshot has an invalid branch."
      [[ "${expected_source_revision}" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] ||
        err_exit "The prepared source snapshot has an invalid expected revision."
      G_ACCOUNT="${resolved_source_account}"
      BRANCH="${resolved_source_branch}"
      G_ACCOUNT_PRESET="Y"
      BRANCH_PRESET="Y"
      GUILD_DEPLOY_USER_HEADER="${inherited_user_header}"
      [[ -n "${expected_target_path}" &&
         "${expected_target_path}" = /* &&
         "${expected_target_path}" != *$'\n'* &&
         "${expected_target_path}" != *$'\r'* ]] ||
        err_exit "The prepared source snapshot has an invalid target path."
      [[ "${expected_target_state}" = "absent" ||
         "${expected_target_state}" =~ ^file:[0-9]+-[0-9]+$ ]] ||
        err_exit "The prepared source snapshot has invalid target-state metadata."
      DISPATCHER_LOCK_TARGET="Y"
      ;;
    *)
      err_exit "Invalid internal Guild source snapshot stage."
      ;;
  esac

  dispatcher_set_defaults
  if [[ "${snapshot_stage}" = "bootstrap" ]]; then
    dispatcher_note_installed_copy
    GUILD_DEPLOY_TARGET_PATH="${DISPATCHER_LOCK_CANONICAL_TARGET}"
    GUILD_DEPLOY_TARGET_STATE_TOKEN="$(dispatcher_target_state_token "${DEPLOYMENT_FILE}")" ||
      err_exit "Could not record the deployment state before preparing the source snapshot."
    export GUILD_DEPLOY_TARGET_PATH GUILD_DEPLOY_TARGET_STATE_TOKEN
    dispatcher_release_target_lock
    dispatcher_prepare_snapshot "${original_args[@]}"
    return $?
  fi
  [[ "${DISPATCHER_LOCK_CANONICAL_TARGET}" = "${expected_target_path}" ]] ||
    err_exit "The deployment target path changed while its source snapshot was prepared. Re-run guild-deploy.sh."
  current_target_state="$(dispatcher_target_state_token "${DEPLOYMENT_FILE}")" ||
    err_exit "Could not verify the deployment state after preparing the source snapshot."
  [[ "${current_target_state}" = "${expected_target_state}" ]] ||
    err_exit "The deployment target changed while its source snapshot was prepared. Re-run guild-deploy.sh."
  dispatcher_adopt_snapshot
  [[ "${GUILD_SOURCE_REVISION}" = "${expected_source_revision}" ]] ||
    err_exit "The prepared source snapshot revision changed before deployment."

  # Nothing on the target has changed up to this point. The branch that is
  # deployed decides which networks there are, so the running copy doesn't check.
  dispatcher_network_supported "${NODE_IMPLEMENTATION}" "${NETWORK}" ||
    err_exit "Unknown network '${NETWORK}' for ${NODE_IMPLEMENTATION}. Check the name given with -n: mainnet, preprod or preview, and for cnode and dingo also dijkstra or musashi."
  dispatcher_binary_layout_preflight
  if [[ "${DEPLOY_CHECK_ONLY}" = "Y" ]]; then
    if [[ -n "$(dispatcher_layout_private_items)" ]]; then
      BINARY_LAYOUT_ACTION+=" Remove group and other write access under ${NODE_HOME}/priv, which CNTools requires."
    fi
    if [[ "${NODE_IMPLEMENTATION}" = "cnode" && -e "${NODE_HOME}/scripts/topologyUpdater.sh" ]]; then
      BINARY_LAYOUT_ACTION+=" Archive the retired topologyUpdater.sh and remove its systemd units, if installed."
    fi
    dispatcher_binary_layout_print
    printf "\n  Check only: nothing was changed.\n\n"
    return 0
  fi
  dispatcher_copy_shared_binaries
  dispatcher_layout_protect_private_folders

  printf "\n%sGuild Operators deployment%s\n" "${STYLE_BOLD}" "${STYLE_RESET}"
  printf "  Implementation : %s\n" "${NODE_IMPLEMENTATION}"
  printf "  Target         : %s\n" "${NODE_HOME}"
  printf "  Network        : %s\n" "${NETWORK:-not selected}"
  printf "  Branch         : %s\n" "${BRANCH}"
  printf "  Source         : %s\n" "${GUILD_SOURCE_REVISION:0:12}"
  printf "  Flags          : %s\n" "${S_ARGS:-script/config refresh}"

  PROFILE_MANAGED="Y"
  export PROFILE_MANAGED
  dispatcher_load_profile
  "${PROFILE_ENTRYPOINT}" ||
    err_exit "${NODE_IMPLEMENTATION} deployment profile failed."
  dispatcher_install_self
  dispatcher_install_activate
  dispatcher_write_manifest deployed

  printf "\n%sDeployment finished%s\n" "${STYLE_GREEN}${STYLE_BOLD}" "${STYLE_RESET}"
  dispatcher_pending_config_report
  dispatcher_binary_layout_report
  printf "\n  To refresh this deployment later, run its own copy:\n    %s/scripts/guild-deploy.sh\n" "${NODE_HOME}"
  printf "\n  To use this deployment's binaries in a shell:\n    source %s/scripts/activate\n" "${NODE_HOME}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  guild_deploy_main "$@"
fi
