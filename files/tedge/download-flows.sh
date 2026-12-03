#!/bin/sh
# Download thin-edge.io flow archives from the GitHub releases of the
# tedge-flows-examples repository (used when building the image)
#
# Usage:
#   download-flows.sh <outdir> <flow>[@<version>] ...
#
# Examples:
#   download-flows.sh /usr/share/tedge-container-bundle/flows c8y-deploy-poll c8y-deploy-status
#   download-flows.sh /usr/share/tedge-container-bundle/flows c8y-deploy-poll@0.6.1
#
# Each flow is released with the tag "<flow>-v<version>". Without a version (or with
# "latest"), the latest release of the flow is downloaded. Each archive is saved as
# "<outdir>/<flow>_<version>.tar.gz", so that the version can be passed to the flow
# software management plugin when the flow is installed.
#
# The versions are read from the repository's git tags (git ls-remote, so git
# is required) rather than the GitHub REST API, as the unauthenticated API rate
# limit (60 requests per hour per IP address) is easily hit on shared CI runners.
#
# Environment variables:
#   FLOWS_REPO      GitHub repository (default: thin-edge/tedge-flows-examples)
#   FLOWS_MAPPER    Mapper the flows are released for (default: c8y)
set -e

FLOWS_REPO="${FLOWS_REPO:-thin-edge/tedge-flows-examples}"
FLOWS_MAPPER="${FLOWS_MAPPER:-c8y}"

if [ $# -lt 1 ]; then
    echo "Usage: $0 <outdir> <flow>[@<version>] ..." >&2
    exit 1
fi

OUT_DIR="$1"
shift

if [ $# -eq 0 ]; then
    echo "No flows given, nothing to download" >&2
    exit 0
fi

mkdir -p "$OUT_DIR"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

CURL_OPTS="-fsSL --retry 5 --retry-delay 2 --retry-connrefused"

# Print the released versions of a flow (newest first), from the repository's tags.
# Only plain <major>.<minor>.<patch> versions are considered (no pre-releases)
flow_versions() {
    if [ ! -f "$TMP_DIR/tags" ]; then
        # Use git's plain text output rather than parsing the binary response of the
        # smart HTTP endpoint, which is not portable (e.g. busybox tr).
        # Write to a file first, so an error is not masked by the pipeline
        repo_url="https://github.com/$FLOWS_REPO.git"
        attempt=1
        while ! git ls-remote --tags --refs "$repo_url" > "$TMP_DIR/refs"; do
            if [ "$attempt" -ge 5 ]; then
                echo "Failed to read the tags from $repo_url" >&2
                exit 1
            fi
            attempt=$((attempt + 1))
            sleep 2
        done
        sed -n 's|.*refs/tags/\(.*\)$|\1|p' "$TMP_DIR/refs" | sort -u > "$TMP_DIR/tags"
        if [ ! -s "$TMP_DIR/tags" ]; then
            echo "No tags found in $repo_url" >&2
            exit 1
        fi
    fi
    sed -n "s/^$1-v\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\1/p" "$TMP_DIR/tags" \
        | sort -t. -k1,1nr -k2,2nr -k3,3nr
}

# Download a flow release, return non-zero if the release (asset) does not exist
download_flow() {
    # The '/' of the flow name ("<mapper>/<flow>") is encoded as "%2F" in the file
    # name, which GitHub stores as ".2F"
    url="https://github.com/$FLOWS_REPO/releases/download/$1-v$2/${FLOWS_MAPPER}.2F$1_$2.tar.gz"
    echo "Downloading flow $FLOWS_MAPPER/$1 ($2) from $url" >&2
    # shellcheck disable=SC2086
    curl $CURL_OPTS -o "$3" "$url"
}

for item in "$@"; do
    name="${item%@*}"
    version=""
    case "$item" in
        *@*) version="${item#*@}" ;;
    esac

    case "$name" in
        ""|*[!A-Za-z0-9_-]*)
            echo "Invalid flow name: '$name'" >&2
            exit 1
            ;;
    esac

    file="$TMP_DIR/${name}.tar.gz"

    if [ -n "$version" ] && [ "$version" != "latest" ]; then
        download_flow "$name" "$version" "$file"
    else
        # Try the newest versions first, but fall back to an older one in case the
        # newest tag was pushed before its release assets were published
        candidates=$(flow_versions "$name" | head -n 3)
        if [ -z "$candidates" ]; then
            echo "Could not find a release of the flow: $name" >&2
            exit 1
        fi
        version=""
        for candidate in $candidates; do
            if download_flow "$name" "$candidate" "$file"; then
                version="$candidate"
                break
            fi
            echo "Could not download flow $name ($candidate), trying an older version" >&2
        done
        if [ -z "$version" ]; then
            echo "Could not download any release of the flow: $name" >&2
            exit 1
        fi
    fi

    # Remove any other version of the same flow, so only one archive per flow exists
    rm -f "$OUT_DIR/${name}"_*.tar.gz
    mv "$file" "$OUT_DIR/${name}_${version}.tar.gz"
    chmod 644 "$OUT_DIR/${name}_${version}.tar.gz"
    echo "Saved flow $FLOWS_MAPPER/$name ($version) to $OUT_DIR/${name}_${version}.tar.gz" >&2
done
