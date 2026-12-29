#!/usr/bin/env bash
# shellcheck shell=bash
#
# Select, download and verify the TeslaMate release the add-on runs.
#
# Source this file and call `teslamate_select <version|latest>`. On return,
# TESLAMATE_VERSION, TESLAMATE_APP_DIR, TESLAMATE_ENTRYPOINT and
# TESLAMATE_DASHBOARDS describe a release that can be started.
#
# Releases come from the official teslamate/teslamate and teslamate/grafana
# images on Docker Hub and are cached in /data. The release bundled with the
# add-on image is always available as a last resort.
#
# Most functions are called from `if`, where bash ignores errexit, so every
# step that can fail is checked explicitly.
#
# The TESLAMATE_* results are read by the script that sources this one.
# shellcheck disable=SC2034

TESLAMATE_DATA="${TESLAMATE_DATA:-/data/teslamate}"
TESLAMATE_VERSIONS="${TESLAMATE_DATA}/versions"
TESLAMATE_LAST_USED="${TESLAMATE_DATA}/last-used"
TESLAMATE_VERSION_REGEX='^[0-9]+\.[0-9]+\.[0-9]+$'

readonly REGISTRY="https://registry-1.docker.io"
readonly REGISTRY_AUTH="https://auth.docker.io/token?service=registry.docker.io"
readonly MANIFEST_TYPES="application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json"

# registry_get <repository> <path> <output file>
# Returns 2 if the registry says the object does not exist, 1 on other errors.
registry_get() {
    local repository=$1 path=$2 output=$3 token status

    token=$(curl --silent --show-error --fail --retry 2 --connect-timeout 15 --max-time 60 \
        "${REGISTRY_AUTH}&scope=repository:${repository}:pull" | jq -r .token) || return 1

    status=$(curl --silent --show-error --location --retry 2 --connect-timeout 15 --max-time 900 \
        --header "Authorization: Bearer ${token}" \
        --header "Accept: ${MANIFEST_TYPES}" \
        --output "$output" --write-out '%{http_code}' \
        "${REGISTRY}/v2/${repository}/${path}") || return 1

    case "$status" in
        200) return 0 ;;
        404) return 2 ;;
        *)
            bashio::log.warning "Docker Hub returned HTTP ${status} for ${repository}/${path}"
            return 1
            ;;
    esac
}

# Print the newest released version published on Docker Hub.
teslamate_latest_version() {
    local tags latest

    tags=$(mktemp) || return 1
    if ! registry_get teslamate/teslamate "tags/list?n=1000" "$tags"; then
        rm -f "$tags"
        return 1
    fi
    latest=$(jq -r '.tags[]' "$tags" | grep -E "$TESLAMATE_VERSION_REGEX" | sort -V | tail -n 1)
    rm -f "$tags"

    [[ -n "$latest" ]] || return 1
    echo "$latest"
}

# fetch_image <repository> <tag> <history filter> <path regex> <destination>
#
# Extract the files matching <path regex> from the image's layers. Layers whose
# build command matches <history filter> are downloaded; if none does, all are.
fetch_image() {
    local repository=$1 tag=$2 filter=$3 paths=$4 destination=$5
    local work digest arch config status layer

    work="${destination}.work"
    mkdir -p "$work" "$destination" || return 1

    status=0
    registry_get "$repository" "manifests/${tag}" "${work}/manifest" || status=$?
    if [[ "$status" -eq 2 ]]; then
        bashio::log.error "TeslaMate version ${tag} does not exist: there is no ${repository}:${tag} image"
    fi
    [[ "$status" -eq 0 ]] || return 1

    # Multi-platform images list one manifest per architecture
    arch=$(dpkg --print-architecture) || return 1
    digest=$(jq -r --arg arch "$arch" \
        '[.manifests[]? | select(.platform.os == "linux" and .platform.architecture == $arch)][0].digest // empty' \
        "${work}/manifest") || return 1
    if [[ -n "$digest" ]]; then
        registry_get "$repository" "manifests/${digest}" "${work}/manifest" || return 1
    fi

    config=$(jq -r '.config.digest' "${work}/manifest") || return 1
    registry_get "$repository" "blobs/${config}" "${work}/config" || return 1

    # History entries that are not "empty" correspond one-to-one to the layers
    jq -r --arg filter "$filter" --slurpfile config "${work}/config" '
        [.layers[].digest] as $layers
        | [$config[0].history[] | select(.empty_layer != true) | .created_by] as $commands
        | [range($layers | length) | select(($commands[.] // "") | test($filter)) | $layers[.]] as $matching
        | (if ($matching | length) > 0 then $matching else $layers end)[]
    ' "${work}/manifest" > "${work}/layers" || return 1

    while read -r layer; do
        registry_get "$repository" "blobs/${layer}" "${work}/layer" || return 1
        if [[ "sha256:$(sha256sum "${work}/layer" | cut -d ' ' -f 1)" != "$layer" ]]; then
            bashio::log.warning "Checksum mismatch downloading ${repository}:${tag}"
            return 1
        fi
        tar -tf "${work}/layer" > "${work}/list" || return 1
        # grep fails when a layer has nothing we want, which is not an error
        grep -E "$paths" "${work}/list" > "${work}/wanted" || true
        if [[ -s "${work}/wanted" ]]; then
            tar -xf "${work}/layer" -C "$destination" --no-recursion -T "${work}/wanted" || return 1
        fi
    done < "${work}/layers"

    rm -rf "$work"
}

# verify_release <app dir> <entrypoint> <dashboards dir>
#
# A release is built against the system libraries of its own image. Check that
# it actually runs on the libraries of this add-on before relying on it.
verify_release() {
    local app=$1 entrypoint=$2 dashboards=$3 missing output

    if [[ ! -x "${app}/bin/teslamate" || ! -x "$entrypoint" ]]; then
        bashio::log.warning "TeslaMate release files are incomplete"
        return 1
    fi
    if [[ -z "$(find "$dashboards" -maxdepth 1 -name '*.json' -print -quit 2> /dev/null)" ]]; then
        bashio::log.warning "Grafana dashboards are missing"
        return 1
    fi

    missing=$(find "$app" -type f \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) -exec ldd {} + 2>&1 | grep 'not found' | sort -u || true)
    if [[ -n "$missing" ]]; then
        bashio::log.warning "This TeslaMate release needs system libraries this add-on does not have:"
        bashio::log.warning "$(head -n 5 <<< "$missing")"
        return 1
    fi

    if ! output=$(cd "$app" && bin/teslamate eval '{:ok, _} = Application.ensure_all_started(:crypto)' 2>&1); then
        bashio::log.warning "This TeslaMate release does not run on this add-on:"
        bashio::log.warning "$(tail -n 20 <<< "$output")"
        return 1
    fi
}

# download_release <version>: fetch into a staging directory, verify it, then
# move it into place so a partial download is never used.
download_release() {
    local version=$1 stage="${TESLAMATE_DATA}/staging"

    remove_tree "$stage" || return 1
    mkdir -p "$stage/release" "$TESLAMATE_VERSIONS" || return 1

    bashio::log.info "Downloading TeslaMate ${version}..."
    fetch_image teslamate/teslamate "$version" '^(COPY|ADD) ' \
        '^(\./)?(opt/app/|entrypoint\.sh$)' "$stage/teslamate" || return 1
    fetch_image teslamate/grafana "$version" '^COPY .*dashboards' \
        '^(\./)?dashboards(_internal)?/.*\.json$' "$stage/grafana" || return 1

    mv "$stage/teslamate/opt/app" "$stage/release/app" || return 1
    # The image ships these read-only, which would get in the way of pruning
    chmod -R u+w "$stage/release/app" || return 1
    mv "$stage/teslamate/entrypoint.sh" "$stage/release/entrypoint.sh" || return 1
    mkdir "$stage/release/dashboards" || return 1
    find "$stage/grafana" -type f -name '*.json' -exec mv -t "$stage/release/dashboards" {} + || return 1

    verify_release "$stage/release/app" "$stage/release/entrypoint.sh" "$stage/release/dashboards" || return 1

    remove_tree "${TESLAMATE_VERSIONS:?}/${version}" || return 1
    sync
    mv "$stage/release" "${TESLAMATE_VERSIONS}/${version}" || return 1
    remove_tree "$stage"
}

# The image directories are read-only, so make them writable before removing
remove_tree() {
    [[ -e "$1" ]] || return 0
    chmod -R u+w "$1" && rm -rf "$1"
}

use_bundled() {
    TESLAMATE_VERSION="$TESLAMATE_BUNDLED_VERSION"
    TESLAMATE_APP_DIR=/opt/app
    TESLAMATE_ENTRYPOINT=/entrypoint.sh
    TESLAMATE_DASHBOARDS=/dashboards
}

# use_cached <version>: use a previously downloaded release if it still works
use_cached() {
    local release="${TESLAMATE_VERSIONS}/$1"

    [[ -d "$release" ]] || return 1
    verify_release "${release}/app" "${release}/entrypoint.sh" "${release}/dashboards" || return 1

    TESLAMATE_VERSION="$1"
    TESLAMATE_APP_DIR="${release}/app"
    TESLAMATE_ENTRYPOINT="${release}/entrypoint.sh"
    TESLAMATE_DASHBOARDS="${release}/dashboards"
}

# use_version <version>: bundled, else cached, else downloaded
use_version() {
    local version=$1

    if [[ "$version" == "$TESLAMATE_BUNDLED_VERSION" ]]; then
        use_bundled
        return 0
    fi
    use_cached "$version" && return 0

    if ! download_release "$version"; then
        remove_tree "${TESLAMATE_DATA:?}/staging"
        bashio::log.error "Could not get TeslaMate ${version}"
        return 1
    fi
    use_cached "$version"
}

# The requested version is unavailable. Prefer the one that ran last, because
# the database already matches it, then the newest one available.
use_fallback() {
    local last=$1 version

    if [[ -n "$last" ]]; then
        if [[ "$last" == "$TESLAMATE_BUNDLED_VERSION" ]]; then
            use_bundled
            return 0
        fi
        use_cached "$last" && return 0
    fi

    while read -r version; do
        if [[ "$version" == "$TESLAMATE_BUNDLED_VERSION" ]]; then
            break
        fi
        use_cached "$version" && return 0
    done < <({
        ls "$TESLAMATE_VERSIONS" 2> /dev/null
        echo "$TESLAMATE_BUNDLED_VERSION"
    } | grep -E "$TESLAMATE_VERSION_REGEX" | sort -rV)

    use_bundled
}

# Keep only the release in use and the one that ran before it
prune_releases() {
    local keep=$1 previous=$2 release

    for release in "$TESLAMATE_VERSIONS"/*; do
        [[ -d "$release" ]] || continue
        case "${release##*/}" in
            "$keep" | "$previous") ;;
            *) remove_tree "$release" ;;
        esac
    done
}

# teslamate_select <version|latest>
teslamate_select() {
    local requested=$1 wanted="" last=""

    mkdir -p "$TESLAMATE_VERSIONS"
    remove_tree "${TESLAMATE_DATA:?}/staging"
    if [[ -f "$TESLAMATE_LAST_USED" ]]; then
        last=$(< "$TESLAMATE_LAST_USED")
    fi

    case "$requested" in
        "" | null) wanted="$TESLAMATE_BUNDLED_VERSION" ;;
        latest)
            if wanted=$(teslamate_latest_version); then
                bashio::log.info "The latest TeslaMate version is ${wanted}"
            else
                wanted=""
                bashio::log.error "Could not determine the latest TeslaMate version"
            fi
            ;;
        *)
            if [[ "$requested" =~ $TESLAMATE_VERSION_REGEX ]]; then
                wanted="$requested"
            else
                bashio::log.error "'${requested}' is not a TeslaMate version. Use a version such as ${TESLAMATE_BUNDLED_VERSION}, or 'latest'."
            fi
            ;;
    esac

    if [[ -z "$wanted" ]] || ! use_version "$wanted"; then
        use_fallback "$last"
        bashio::log.warning "Starting TeslaMate ${TESLAMATE_VERSION} instead"
    fi

    if [[ -n "$last" && "$(printf '%s\n%s\n' "$TESLAMATE_VERSION" "$last" | sort -V | tail -n 1)" != "$TESLAMATE_VERSION" ]]; then
        bashio::log.warning "TeslaMate ${TESLAMATE_VERSION} is older than ${last}, which last used this database. A database migrated by a newer version may not work with an older one."
    fi

    echo "$TESLAMATE_VERSION" > "$TESLAMATE_LAST_USED"
    prune_releases "$TESLAMATE_VERSION" "$last"
}
