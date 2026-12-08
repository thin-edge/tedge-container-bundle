#!/command/with-contenv sh
# shellcheck shell=sh
set -e
echo "Current User: $(whoami)"

# Cumulocity certificate-authority feature
CA=${CA:-self-signed}
SHOW_REGISTRATION_BANNER=${SHOW_REGISTRATION_BANNER:-0}

# DEVICE_ID is only used for the initial device enrollment
# afterwards the device.id is taken from the device's certificate
DEVICE_ID=${DEVICE_ID:-}
DEVICE_ONE_TIME_PASSWORD=${DEVICE_ONE_TIME_PASSWORD:-}
FIX_PERMISSIONS=${FIX_PERMISSIONS:-1}

# Use default value based on the hostname
if [ -z "$DEVICE_ID" ]; then
    DEVICE_ID="tedge_$(hostname || host)"
fi

MAX_CONNECT_ATTEMPTS=${MAX_CONNECT_ATTEMPTS:-5}
MAX_RANDOM_WAIT=${MAX_RANDOM_WAIT:-15}

DATA_DIR=${DATA_DIR:-/data/tedge}
# Use PERSIST_TEDGE_TOML=1 to enable creating a symlink for the /etc/tedge/tedge.toml
# to /data/tedge/tedge.toml, to allow persisting tedge.toml info across upgrades
PERSIST_TEDGE_TOML=${PERSIST_TEDGE_TOML:-1}

# Use PERSIST_MAPPER_CONFIGS=1 to enable creating a symlink for the /etc/tedge/mappers/
# directory to /data/tedge/mappers/, to allow persisting mapper config files (e.g.
# /etc/tedge/mappers/c8y/mapper.toml) across container updates
PERSIST_MAPPER_CONFIGS=${PERSIST_MAPPER_CONFIGS:-1}

# migrate the tedge config to use mapper specific logic
MIGRATE_TEDGE_CONFIG_V2=${MIGRATE_TEDGE_CONFIG_V2:-1}

# Use DEPLOYMENT_MANAGER=1 to install the Cumulocity Deployment Manager (Private Preview) flows
DEPLOYMENT_MANAGER=${DEPLOYMENT_MANAGER:-0}

# Use MANAGE_CONTAINERS=0 when the container has no access to a container engine (e.g. the
# docker socket is not mounted). The container related software management, log and service
# plugins are then removed, as they fail without an engine (e.g. the software list would not be
# reported), and the tedge-container-plugin service is disabled
MANAGE_CONTAINERS=${MANAGE_CONTAINERS:-1}

#
# device certificate loaders
#
load_from_env() {
    #
    # Load certificate (base64 encoded) from env variables
    # Note: Use if one of CERTPRIVATE or CERTPUBLIC is provided, as
    # the private key is optional when using the pkcs11 (cryptoki) interface
    #
    if [ -z "${CERTPRIVATE:-}" ] && [ -z "${CERTPUBLIC:-}" ]; then
        return 1
    fi
    echo "Loading device certificate from environment variables" >&2

    if [ -n "${CERTPRIVATE:-}" ]; then
        echo "Writing thin-edge.io private key from env 'CERTPRIVATE' (decoding from base64) to file" >&2
        CERT_FILE_KEY="$(tedge config get device.key_path)"
        printf '%s' "$CERTPRIVATE" | tr -d '"' | base64 -d > "$CERT_FILE_KEY"
        chmod 600 "$CERT_FILE_KEY"
    fi

    if [ -n "${CERTPUBLIC:-}" ]; then
        echo "Writing thin-edge.io private key from env 'CERTPUBLIC' (decoding from base64) to file" >&2
        CERT_FILE_PUB="$(tedge config get device.cert_path)"
        printf '%s' "$CERTPUBLIC" | tr -d '"' | base64 -d > "$CERT_FILE_PUB"
        chmod 644 "$CERT_FILE_PUB"
    fi
}

load_from_secrets() {
    #
    # Load certificates from docker secrets, see https://docs.docker.com/reference/cli/docker/secret/create/
    # Note: Due to permissions problems, copy the secrets from the /run read-only path to /etc/tedge/device-certs/
    #
    if [ ! -f /run/secrets/certificate_private_key ] || [ ! -f /run/secrets/certificate_public_key ]; then
        return 1
    fi

    echo "Loading device certificate from docker secrets" >&2

    CERT_FILE_KEY="$(tedge config get device.key_path)"
    cat /run/secrets/certificate_private_key > "$CERT_FILE_KEY"
    chmod 600 "$CERT_FILE_KEY"

    CERT_FILE_PUB="$(tedge config get device.cert_path)"
    cat /run/secrets/certificate_public_key > "$CERT_FILE_PUB"
    chmod 644 "$CERT_FILE_PUB"
}

load_from_file() {
    CERT_FILE_KEY="$(tedge config get device.key_path)"
    CERT_FILE_PUB="$(tedge config get device.cert_path)"

    if [ ! -f "$CERT_FILE_KEY" ] || [ ! -f "$CERT_FILE_PUB" ]; then
        return 1
    fi

    # Don't actually do anything, but confirm the presence of device certificates
    echo "Loading device certificates from file (no-op)"
}

get_auth_mode() {
    value=$(tedge config get c8y.auth_method ||:)
    output=certificate
    case "$value" in
        auto)
            if [ -f "$(tedge config get c8y.credentials_path)" ]; then
                output=basic
            fi
            ;;
        basic)
            output=basic
            ;;
        certificate)
            output=certificate
            ;;
    esac
    echo "$output"
}

load_c8y_basic_auth_from_env() {
    if [ -z "$C8Y_DEVICE_USER" ] && [ -z "$C8Y_DEVICE_PASSWORD" ]; then
        return 1
    fi

    echo "Loading device basic auth credentials from environment variables" >&2
    set-c8y-basic-auth.sh "$C8Y_DEVICE_USER" "$C8Y_DEVICE_PASSWORD"
}

load_c8y_basic_auth_from_secrets() {
    if [ ! -f /run/secrets/credentials ]; then
        return 1
    fi

    echo "Loading device basic auth credentials from docker secrets" >&2
    CREDENTIALS_PATH=$(tedge config get c8y.credentials_path)
    cat /run/secrets/credentials > "$CREDENTIALS_PATH"
    chmod 600 "$CREDENTIALS_PATH"
}

load_c8y_basic_auth_from_file() {
    CREDENTIALS_PATH=$(tedge config get c8y.credentials_path)
    if [ ! -f "$CREDENTIALS_PATH" ]; then
        return 1
    fi

    # Don't actually do anything, but confirm the presence of device credentials
    echo "Loading device basic auth credentials from file (no-op)"
}

create_tedge_config_symlink() {
    # Store the tedge.toml under the data dir, and
    # use a symlink from /etc/tedge/tedge.toml to point to the data dir.
    # This enables users to retain customized tedge.toml files across container
    # updates
    DATA_DIR_TEDGE_TOML="$DATA_DIR/tedge.toml"
    ETC_TEDGE_TOML="/etc/tedge/tedge.toml"

    if [ ! -d "$DATA_DIR" ]; then
        echo "Warning: Data dir does not exist, so skipping creation of symlink under $DATA_DIR" >&2
        return 0
    fi

    if [ -L "$ETC_TEDGE_TOML" ]; then
        echo "tedge.toml symlink already exists. path=$ETC_TEDGE_TOML" >&2
        return 0
    fi

    # move any existing tedge.toml to data dir (if it does not already exist)
    if [ ! -f "$DATA_DIR_TEDGE_TOML" ]; then
        if [ -f "$ETC_TEDGE_TOML" ]; then
            echo "Moving existing tedge.toml file from $ETC_TEDGE_TOML to $DATA_DIR_TEDGE_TOML" >&2
            cp "$ETC_TEDGE_TOML" "$DATA_DIR_TEDGE_TOML"
            rm -f "$ETC_TEDGE_TOML"
        else
            echo "Creating empty file"
            touch "$DATA_DIR_TEDGE_TOML"
        fi
    fi

    echo "Creating symlink from $DATA_DIR_TEDGE_TOML to /etc/tedge/tedge.toml" >&2
    ln -sf "$DATA_DIR_TEDGE_TOML" "$ETC_TEDGE_TOML" || echo "Warning: Failed to create tedge.toml symlink" >&2
    echo "Successfully created tedge.toml symlink" >&2
}

create_mapper_configs_symlink() {
    # Store the mappers config directory under the data dir, and
    # use a symlink from /etc/tedge/mappers to point to the data dir.
    # This enables users to retain customized mapper config files (e.g.
    # /etc/tedge/mappers/c8y/mapper.toml) across container updates.
    # A directory-level symlink is used so that any future mappers are
    # also persisted without needing to enumerate them explicitly.
    DATA_DIR_MAPPERS="$DATA_DIR/mappers"
    ETC_TEDGE_MAPPERS="/etc/tedge/mappers"

    if [ ! -d "$DATA_DIR" ]; then
        echo "Warning: Data dir does not exist, so skipping creation of mappers symlink under $DATA_DIR" >&2
        return 0
    fi

    if [ -L "$ETC_TEDGE_MAPPERS" ]; then
        echo "mappers symlink already exists. path=$ETC_TEDGE_MAPPERS" >&2
        return 0
    fi

    # Seed the data dir with any existing mapper configs from the image,
    # using no-overwrite so that user data in the volume always takes precedence
    if [ -d "$ETC_TEDGE_MAPPERS" ]; then
        echo "Seeding $DATA_DIR_MAPPERS from existing $ETC_TEDGE_MAPPERS" >&2
        mkdir -p "$DATA_DIR_MAPPERS"
        cp -rn "$ETC_TEDGE_MAPPERS/." "$DATA_DIR_MAPPERS/"
        rm -rf "$ETC_TEDGE_MAPPERS"
    else
        mkdir -p "$DATA_DIR_MAPPERS"
    fi

    echo "Creating symlink from $DATA_DIR_MAPPERS to $ETC_TEDGE_MAPPERS" >&2
    ln -sf "$DATA_DIR_MAPPERS" "$ETC_TEDGE_MAPPERS" || echo "Warning: Failed to create mappers symlink" >&2
    echo "Successfully created mappers symlink" >&2
}

############
# Main
############
# fix permissions in case if the tedge user has had its uid/gid changed across a container update
if [ "$FIX_PERMISSIONS" = 1 ]; then
    RUN_CMD=
    if command -V sudo >/dev/null 2>&1 && grep -q '^NoNewPrivs:[[:space:]]*0$' /proc/self/status; then
        export DATA_DIR
        RUN_CMD="sudo -E DATA_DIR=$DATA_DIR"
    else
        echo "Warning: sudo is not installed and/or NoNewPrivs is active. Running command as current user" >&2
    fi
    $RUN_CMD /usr/bin/fix-permissions.sh
fi

if [ "$PERSIST_TEDGE_TOML" = 1 ]; then
    create_tedge_config_symlink
fi

if [ "$PERSIST_MAPPER_CONFIGS" = 1 ]; then
    create_mapper_configs_symlink
fi

# upgrade configuration
if [ "$MIGRATE_TEDGE_CONFIG_V2" = 1 ]; then
    tedge config upgrade ||:
    tedge refresh-bridges ||:
fi

# Create the agent state folder
AGENT_STATE=$(tedge config get agent.state.path)
mkdir -p "$AGENT_STATE"

if [ "$MANAGE_CONTAINERS" = 0 ]; then
    echo "Removing the container plugins (MANAGE_CONTAINERS=0)" >&2
    for SM_PLUGIN in container container-group container-image self; do
        rm -f "/etc/tedge/sm-plugins/$SM_PLUGIN" || echo "WARNING: Failed to remove sm-plugin. name=$SM_PLUGIN" >&2
    done
    for PLUGIN_TYPE in log-plugins service-plugins; do
        for PLUGIN in container container-group; do
            rm -f "/usr/share/tedge/$PLUGIN_TYPE/$PLUGIN" || echo "WARNING: Failed to remove $PLUGIN_TYPE. name=$PLUGIN" >&2
        done
    done
fi

# Cumulocity Deployment Manager (Private Preview): install the deployment flows included in
# the image (after the mappers symlink is created, so the flows are persisted).
# Don't fail as it is an optional feature
if [ "$DEPLOYMENT_MANAGER" = 1 ]; then
    enable-deployment-manager.sh || echo "WARNING: Failed to enable the Cumulocity Deployment Manager flows" >&2
fi

# Try loading device and basic auth from multiple locations taking the first successful function
# Don't fail as users are allowed to start up a container without a device certificate (e.g. when only running the tedge-agent)
load_from_env || load_from_secrets || load_from_file ||:

load_c8y_basic_auth_from_env || load_c8y_basic_auth_from_secrets || load_c8y_basic_auth_from_file ||:

# Support variable set by go-c8y-cli
if [ -n "$C8Y_DOMAIN" ] && [ -z "${TEDGE_C8Y_URL:-}" ]; then
    echo "Setting c8y.url from C8Y_DOMAIN env variable. $C8Y_DOMAIN" >&2
    tedge config set c8y.url "$C8Y_DOMAIN"
fi

# set device.id for basic auth case which requires it, though when
# using a device certificate, the device.id will take precedence
if [ -n "$DEVICE_ID" ]; then
    tedge config set device.id "$DEVICE_ID"
fi

random_sleep() {
    VALUE=$(awk "BEGIN { srand(); print int(rand()*32768 % $MAX_RANDOM_WAIT) }")
    echo "Sleeping ${VALUE}s" >&2
    sleep "$VALUE" 
}

get_random_code() {
    awk '
function rand_string(n,         s,i) {
    for ( i=1; i<=n; i++ ) {
        s = s chars[int(1+rand()*numChars)]
    }
    return s
}
BEGIN{
    srand()
    for (i=48; i<=122; i++) {
        char = sprintf("%c", i)
        if ( char ~ /[[:alnum:]]/ ) {
            chars[++numChars] = char
        }
    }

    for (i=1; i<=1; i++) {print rand_string(30)}
}'
}

show_registration_banner() {
    TARGET_URL=$(tedge config get c8y.http 2>/dev/null ||:)
    cat <<EOT
------------------------------------------------------
Cumulocity Registration URL
------------------------------------------------------

https://${TARGET_URL}/apps/devicemanagement/index.html#/deviceregistration?externalId=${DEVICE_ID}&one-time-password=${DEVICE_ONE_TIME_PASSWORD}

EOT
}

# Resolve which auth mode is being used
AUTH_METHOD=$(get_auth_mode)

#
# Connect the mappers (if they are configured and not already connected)
#

# create local mapper folder
mkdir -p /etc/tedge/mappers/local

MAPPERS="c8y az aws"
for MAPPER in $MAPPERS; do
    if tedge config get "${MAPPER}.url" 2>/dev/null; then

        case "$MAPPER" in
            c8y)
                case "$AUTH_METHOD" in
                    certificate)
                        if [ "$CA" = "c8y" ]; then
                            # Register device using the Cumulocity certificate-authority feature
                            PUBLIC_CERT=$(tedge config get device.cert_path 2>/dev/null ||:)
                            if [ ! -f "$PUBLIC_CERT" ]; then
                                if [ -z "$DEVICE_ONE_TIME_PASSWORD" ]; then
                                    DEVICE_ONE_TIME_PASSWORD=$(get_random_code)
                                    SHOW_REGISTRATION_BANNER=1
                                fi

                                if [ "$SHOW_REGISTRATION_BANNER" = 1 ]; then
                                    show_registration_banner
                                fi

                                # Download certificate
                                echo "Downloading certificate. device-id=$DEVICE_ID" >&2
                                if ! tedge cert download c8y --device-id "$DEVICE_ID" --one-time-password "$DEVICE_ONE_TIME_PASSWORD" --retry-every 5s --max-timeout 300s; then
                                    echo "WARNING: Failed to download certificate" >&2
                                fi
                            fi
                        fi
                    ;;
                esac
                ;;
        esac

        # Connect (with retries)
        attempt=1
        while :; do
            if tedge reconnect "$MAPPER"; then
                echo "Successfully connected to $MAPPER" >&2
                break
            fi
            if [ "$attempt" -ge "$MAX_CONNECT_ATTEMPTS" ]; then
                echo "Couldn't connect to $MAPPER but continuing anyway" >&2
                # Manually create the bridge placeholder file as it is
                # used by the 'tedge connect c8y --test' command to determine if the
                # bridge is configured or not.
                # This mechanism will most likely change in the future, but for now create
                # the file anyway to ensure that the test command still works until a longer
                # term fix is available.
                # See https://github.com/thin-edge/thin-edge.io/issues/4309
                touch /etc/tedge/mosquitto-conf/$MAPPER-bridge.conf ||:
                break
            fi
            attempt=$((attempt + 1))
            random_sleep
        done
    fi
done

# Check which bridges are present
echo "--- mosquitto-conf directory ---" >&2
ls -l /etc/tedge/mosquitto-conf/
