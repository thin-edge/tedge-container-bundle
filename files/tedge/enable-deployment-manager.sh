#!/bin/sh
# Install the Cumulocity Deployment Manager (Private Preview) flows which are
# included in the image (see download-flows.sh). Called on container startup
# when DEPLOYMENT_MANAGER=1.
#
# * The flows are installed via the flow software management plugin, so they are
#   listed in the device's software list and can be updated or removed from
#   Cumulocity like any other flow.
# * An installed flow is never overwritten, as it might have been updated from
#   Cumulocity (the flows are persisted in the data volume).
# * Each flow is only installed once. The names of the installed flows are recorded
#   in a state file (see STATE_FILE), so a flow which was removed afterwards (e.g.
#   from Cumulocity) is not installed again on the next startup. Delete the state
#   file to install the removed flows again.
# * The deployment evaluated by c8y-deploy-poll is set from DEPLOYMENT_KEY by
#   writing a params.toml file, but only if the flow does not have one yet, or if
#   the file was written by this script (see PARAMS_MARKER).
#
# Errors are logged as warnings and do not stop the container from starting.
#
# Environment variables:
#   DEPLOYMENT_KEY      Deployment evaluated by c8y-deploy-poll (default: demo)
#   DEPLOY_FLOWS_DIR    Directory with the flow archives
#                       (default: /usr/share/tedge-container-bundle/flows)
#   FLOWS_MAPPER        Mapper the flows are installed for (default: c8y)
#   FLOW_PLUGIN         Flow software management plugin (default: /etc/tedge/sm-plugins/flow)
#   TEDGE_CONFIG_DIR    thin-edge.io configuration directory (default: /etc/tedge)

DEPLOYMENT_KEY="${DEPLOYMENT_KEY-demo}"
DEPLOY_FLOWS_DIR="${DEPLOY_FLOWS_DIR:-/usr/share/tedge-container-bundle/flows}"
FLOWS_MAPPER="${FLOWS_MAPPER:-c8y}"
TEDGE_CONFIG_DIR="${TEDGE_CONFIG_DIR:-/etc/tedge}"
FLOW_PLUGIN="${FLOW_PLUGIN:-$TEDGE_CONFIG_DIR/sm-plugins/flow}"
FLOWS_DIR="$TEDGE_CONFIG_DIR/mappers/$FLOWS_MAPPER/flows"
POLL_FLOW="c8y-deploy-poll"
# Note: The state file must not be under the flows directory, as any *.toml file
# there is loaded as a flow
STATE_FILE="$TEDGE_CONFIG_DIR/mappers/$FLOWS_MAPPER/.deployment-manager-flows"
PARAMS_MARKER="# Managed by tedge-container-bundle (DEPLOYMENT_KEY)."

warn() {
    echo "WARNING: [deployment-manager] $*" >&2
}

info() {
    echo "[deployment-manager] $*" >&2
}

is_valid_key() {
    case "$1" in
        ""|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    return 0
}

# Set the deployment_key of the c8y-deploy-poll flow. A params.toml is only written
# if there is none, or if it was written by this script, so that user changes
# (e.g. made via the Cumulocity configuration management) are kept
set_deployment_key() {
    flow_dir="$1"
    params_file="$flow_dir/params.toml"

    if [ -z "$DEPLOYMENT_KEY" ]; then
        return 0
    fi

    if ! is_valid_key "$DEPLOYMENT_KEY"; then
        warn "Ignoring invalid DEPLOYMENT_KEY '$DEPLOYMENT_KEY'. Only letters, digits, '_' and '-' are allowed"
        return 1
    fi

    if [ -f "$params_file" ]; then
        if [ "$(head -n 1 "$params_file")" != "$PARAMS_MARKER" ]; then
            info "Keeping existing (user managed) params file. path=$params_file"
            return 0
        fi
        if grep -qx "deployment_key = \"$DEPLOYMENT_KEY\"" "$params_file"; then
            return 0
        fi
    fi

    info "Setting deployment_key=$DEPLOYMENT_KEY. path=$params_file"
    tmp_file="$flow_dir/.params.toml.tmp"
    if ! {
        echo "$PARAMS_MARKER"
        echo "# Remove the line above to stop the container from updating this file on startup."
        echo "# Settings which are not defined here are taken from params.toml.template"
        echo "deployment_key = \"$DEPLOYMENT_KEY\""
    } > "$tmp_file" || ! mv "$tmp_file" "$params_file"; then
        rm -f "$tmp_file"
        warn "Could not write params file. path=$params_file"
        return 1
    fi
}

was_installed() {
    [ -f "$STATE_FILE" ] && grep -qx "$1" "$STATE_FILE"
}

mark_installed() {
    if ! was_installed "$1"; then
        echo "$1" >> "$STATE_FILE" || warn "Could not update the state file. path=$STATE_FILE"
    fi
}

install_flow() {
    archive="$1"
    base=$(basename "$archive" .tar.gz)
    name="${base%_*}"
    version="${base##*_}"
    flow_dir="$FLOWS_DIR/$name"

    if [ -z "$name" ] || [ -z "$version" ] || [ "$name" = "$base" ]; then
        warn "Ignoring archive with an unexpected name (expected <flow>_<version>.tar.gz). path=$archive"
        return 1
    fi

    if [ -e "$flow_dir" ]; then
        info "Flow is already installed, leaving it unchanged. flow=$FLOWS_MAPPER/$name"
    elif was_installed "$name"; then
        info "Flow was removed after it was installed, so it is not installed again. flow=$FLOWS_MAPPER/$name (delete $STATE_FILE to install it again)"
        return 0
    else
        info "Installing flow $FLOWS_MAPPER/$name ($version)"
        if ! "$FLOW_PLUGIN" install "$FLOWS_MAPPER/$name" --module-version "$version" --file "$archive"; then
            warn "Failed to install flow $FLOWS_MAPPER/$name ($version)"
            return 1
        fi
    fi
    mark_installed "$name"

    if [ "$name" = "$POLL_FLOW" ]; then
        # An invalid key is only a warning, the flow then uses its default deployment
        set_deployment_key "$flow_dir" ||:
    fi
}

#
# Main
#
info "Enabling the Cumulocity Deployment Manager (Private Preview) flows"

if [ ! -x "$FLOW_PLUGIN" ]; then
    warn "The flow software management plugin is not installed, so the flows can't be installed. path=$FLOW_PLUGIN"
    exit 0
fi

if ! ls "$DEPLOY_FLOWS_DIR"/*.tar.gz >/dev/null 2>&1; then
    warn "No flow archives found. path=$DEPLOY_FLOWS_DIR"
    exit 0
fi

# The mapper creates its flows directory when it starts for the first time, which
# has not happened yet on the first startup of the container
if ! mkdir -p "$FLOWS_DIR"; then
    warn "Could not create the flows directory. path=$FLOWS_DIR"
    exit 0
fi

FAILED=0
for archive in "$DEPLOY_FLOWS_DIR"/*.tar.gz; do
    install_flow "$archive" || FAILED=1
done

# Hand the files over to the tedge user if the script was run as root
if [ "$(id -u)" = 0 ] && id tedge >/dev/null 2>&1; then
    chown -R tedge:tedge "$TEDGE_CONFIG_DIR/mappers/$FLOWS_MAPPER" ||:
fi

if [ "$FAILED" != 0 ]; then
    warn "Not all of the Cumulocity Deployment Manager flows could be installed"
fi
exit 0
