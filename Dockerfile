ARG TEDGE_TAG=2.1.0
# thin-edge.io base image name: tedge, tedge-main
ARG TEDGE_IMAGE=tedge

# Download the Cumulocity Deployment Manager (Private Preview) flows in a separate stage
# which runs on the build platform (the archives are platform independent), so they are
# only downloaded once for a multi-platform build and the download does not invalidate the
# cache of the other layers. The flows are only installed when DEPLOYMENT_MANAGER=1.
# Use the latest releases, unless pinned (e.g. "c8y-deploy-poll@0.6.1"), or set it to an
# empty value to not include any flows.
# The "latest" versions are resolved when this layer is built, so a builder with a warm cache
# keeps using the cached versions. Set DEPLOY_FLOWS_CACHE_BUST to a new value (e.g. the date),
# or use "--no-cache-filter flows", to download the latest versions again
FROM --platform=$BUILDPLATFORM ghcr.io/thin-edge/${TEDGE_IMAGE}:${TEDGE_TAG} AS flows
ARG DEPLOY_FLOWS="c8y-deploy-poll c8y-deploy-status c8y-deploy-operation"
ARG DEPLOY_FLOWS_CACHE_BUST=
USER root
COPY files/tedge/download-flows.sh /usr/bin/
RUN apk add --no-cache curl git \
    && mkdir -p /flows \
    && if [ -n "$DEPLOY_FLOWS" ]; then \
        download-flows.sh /flows $DEPLOY_FLOWS; \
    fi

FROM ghcr.io/thin-edge/${TEDGE_IMAGE}:${TEDGE_TAG}
ARG TARGETPLATFORM
ARG S6_OVERLAY_VERSION=3.2.3.0
ARG DATA_DIR=/data/tedge
# Match default tedge uid/gid used by Yocto images
ARG USERID=999
ARG GROUPID=992

USER root

# Notes: ca-certificates is required for the initial connection with c8y, otherwise the c8y cert is not trusted
# to test out the connection. But this is only needed for the initial connection, so it seems unnecessary
RUN apk add --no-cache \
        mosquitto \
        jq \
        bash \
        curl \
        shadow \
        sudo

# Install s6-overlay
# Based on https://github.com/just-containers/s6-overlay#which-architecture-to-use-depending-on-your-targetarch
RUN case ${TARGETPLATFORM} in \
        "linux/amd64")  S6_ARCH=x86_64  ;; \
        "linux/arm64")  S6_ARCH=aarch64  ;; \
        "linux/arm/v6")  S6_ARCH=armhf  ;; \
        "linux/arm/v7")  S6_ARCH=arm  ;; \
        *) echo "Unsupported target platform: TARGETPLATFORM=$TARGETPLATFORM"; exit 1 ;; \
    esac \
    && curl https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz -L -s --output /tmp/s6-overlay-noarch.tar.xz \
    && tar -C / -Jxpf /tmp/s6-overlay-noarch.tar.xz \
    && curl https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-${S6_ARCH}.tar.xz -L -s --output /tmp/s6-overlay-${S6_ARCH}.tar.xz \
    && tar -C / -Jxpf /tmp/s6-overlay-${S6_ARCH}.tar.xz \
    && rm -f /tmp/s6-overlay-noarch.tar.xz \
    && rm -f /tmp/s6-overlay-${S6_ARCH}.tar.xz

# Add custom service definitions (e.g. s6-overlay) and community plugins
RUN rm -f /etc/tedge/system.toml
RUN wget -O - https://thin-edge.io/install-services.sh | sh -s -- s6_overlay \
    && apk add --no-cache \
        tedge-command-plugin \
        tedge-apk-plugin \
        # Enable easier management of containers using docker compose
        # without requiring the cli to be installed on the host (as read-only filesystems)
        # might not have access to it
        # Note: Volumes should be configured to persist the docker compose files
        docker-cli-compose \
        "tedge-container-plugin-ng" \
    # Support updating from older images which still use the deprecated self type
    && ln -s /usr/bin/tedge-container /etc/tedge/sm-plugins/self \
    # Keep the packaged tedge-container-plugin service script, as it is replaced by a wrapper
    # which supports disabling the service (see below)
    && mkdir -p /usr/share/tedge-container-bundle \
    && mv /etc/s6-overlay/s6-rc.d/tedge-container-plugin/run /usr/share/tedge-container-bundle/tedge-container-plugin.run
COPY files/tedge/tedge-container-plugin/run /etc/s6-overlay/s6-rc.d/tedge-container-plugin/run

# Set an explicit uid and gid to allow better control
# when sharing files/sockets from the host to the non-root user
# running in the container
# Set permissions of all files under /etc/tedge
# TODO: Can thin-edge.io set permissions during installation?
RUN usermod -u "$USERID" tedge \
    && groupmod -g "$GROUPID" tedge \
    # create empty folder so basic auth credentials can be mounted to it
    && mkdir -p /etc/tedge/credentials \
    && chown -R tedge:tedge /etc/tedge \
    && chown -R tedge:tedge /var/tedge \
    # allow the container plugins to be removed on startup when MANAGE_CONTAINERS=0
    && mkdir -p /usr/share/tedge/log-plugins /usr/share/tedge/service-plugins \
    && chown tedge:tedge /usr/share/tedge/log-plugins /usr/share/tedge/service-plugins \
    # original tedge settings
    && echo "tedge    ALL = (ALL) NOPASSWD:SETENV: /usr/bin/tedge, /etc/tedge/sm-plugins/[a-zA-Z0-9]*, /bin/sync, /sbin/init" > /etc/sudoers.d/tedge  \
    && echo "tedge    ALL = (ALL) NOPASSWD:SETENV: /usr/bin/tedge-write /etc/*" >> /etc/sudoers.d/tedge \
    && echo "tedge    ALL = (ALL) NOPASSWD:SETENV: /usr/share/tedge/log-plugins/[a-zA-Z0-9]*" >> /etc/sudoers.d/tedge \
    && echo "tedge    ALL = (ALL) NOPASSWD:SETENV: /usr/share/tedge/config-plugins/[a-zA-Z0-9]*" >> /etc/sudoers.d/tedge \
    # additional sudoers rules
    && echo "tedge  ALL = (ALL) NOPASSWD:SETENV: /bin/sync, /sbin/init, /usr/bin/tedgectl, /bin/kill" >/etc/sudoers.d/tedge-system \
    # respect all tedge-container-plugin env variables when running commands under sudo
    && echo 'Defaults  env_keep += "CONTAINER_*"' >/etc/sudoers.d/tedge-containers \
    && echo "tedge  ALL = (ALL) NOPASSWD:SETENV: /usr/bin/tedge-container, /usr/bin/docker, /usr/bin/podman, /usr/bin/podman-remote, /usr/bin/podman-compose" >>/etc/sudoers.d/tedge-containers \
    && echo "tedge  ALL = (ALL) NOPASSWD:SETENV: /usr/bin/fix-permissions.sh" >> /etc/sudoers.d/tedge-fix-permissions
# Custom init. scripts - e.g. write env variables data to files
COPY cont-init.d/*  /etc/cont-init.d/

# mosquitto configuration
COPY files/mosquitto/mosquitto.conf /etc/mosquitto/mosquitto.conf
RUN mkdir -p "$DATA_DIR" \
    && chown -R tedge:tedge "$DATA_DIR" \
    && sed -i "s|persistence_location .*|persistence_location $DATA_DIR/|g" /etc/mosquitto/mosquitto.conf

# Add custom thin-edge.io configuration (e.g. plugin config)
COPY files/tedge/tedge.toml /etc/tedge/
COPY files/tedge/plugins/*.toml /etc/tedge/plugins/
COPY files/tedge/c8y_RemoteAccessConnect /etc/tedge/operations/c8y/
COPY files/tedge/c8y_RemoteAccessConnect /etc/tedge/operations/c8y/
COPY files/tedge/launch-remote-access.sh /usr/bin/
# Self update workflow
COPY files/tedge/software_update.toml /etc/tedge/operations/
COPY files/tedge/self_update.toml /etc/tedge/operations/
# Self update compatibility script for updating from images <= 20241126.1855
COPY files/tedge/self_update.sh /usr/bin/
# Container log_upload customer handler
COPY files/tedge/container-logs.sh /usr/bin/
COPY files/tedge/log_upload.toml /etc/tedge/operations/
COPY files/tedge/log_upload_container.toml /etc/tedge/operations/
# Script to fix the permissions / ownership which is called on container startup
COPY files/tedge/fix-permissions.sh /usr/bin/
# Helper script to set the Cumulocity Basic Auth more easily
COPY files/tedge/set-c8y-basic-auth.sh /usr/bin/
# Cumulocity Deployment Manager (Private Preview) flows, installed on startup when DEPLOYMENT_MANAGER=1
COPY files/tedge/enable-deployment-manager.sh /usr/bin/
COPY --from=flows /flows /usr/share/tedge-container-bundle/flows

# certificate renewal service
COPY files/tedge/cert-renewer/service /etc/s6-overlay/s6-rc.d/cert-renewer
RUN touch /etc/s6-overlay/s6-rc.d/user/contents.d/cert-renewer
COPY files/tedge/cert-renewer/renew.sh /usr/bin/

ENV S6_BEHAVIOUR_IF_STAGE2_FAILS=2
ENV S6_CMD_WAIT_FOR_SERVICES_MAXTIME=30000


# Control which mappers are running
# You can see the list of thin-edge.io services and the related env variable
# in the service definition under:
# * https://github.com/thin-edge/tedge-services/tree/main/services/s6-overlay/s6-rc.d
ENV SERVICE_MOSQUITTO=1

ENV SERVICE_TEDGE_MAPPER_AWS=0
ENV SERVICE_TEDGE_MAPPER_AZ=0
ENV SERVICE_TEDGE_MAPPER_C8Y=1
ENV SERVICE_TEDGE_MAPPER_LOCAL=0
ENV SERVICE_TEDGE_MAPPER_COLLECTD=0

ENV SERVICE_TEDGE_AGENT=1
ENV SERVICE_C8Y_FIRMWARE_PLUGIN=0
ENV SERVICE_TEDGE_CONTAINER_PLUGIN=1
# Set MANAGE_CONTAINERS=0 if the container has no access to a container engine (e.g. no docker socket),
# to remove the container plugins and disable the tedge-container-plugin service
ENV MANAGE_CONTAINERS=1


# Control thin-edge.io settings via env variables
ENV TEDGE_C8Y_PROXY_BIND_ADDRESS=0.0.0.0
ENV TEDGE_HTTP_BIND_ADDRESS=0.0.0.0
ENV TEDGE_RUN_LOCK_FILES=false
ENV TEDGE_MQTT_CLIENT_HOST=127.0.0.1
ENV TEDGE_HTTP_CLIENT_HOST=127.0.0.1
ENV TEDGE_C8Y_PROXY_CLIENT_HOST=127.0.0.1
# Store the agent information in the persistent data
# but don't share too much data as it can be destructive
ENV TEDGE_AGENT_STATE_PATH="$DATA_DIR/agent"
ENV TEDGE_LOGS_PATH="$DATA_DIR/logs"

# ensure tedge-container-plugin data is stored in a persistent directory
ENV CONTAINER_DATA_DIR="$DATA_DIR/tedge-container-plugin/data"
ENV CONTAINER_REGISTRY_CREDENTIALS_PATH="$DATA_DIR/tedge-container-plugin/credentials.toml"

# Certificate renewal service settings
ENV RENEW_INTERVAL_SEC=3600
ENV CERT_RENEW_PUBLISH_EVENTS=1
ENV C8Y_CA=0

# Persist tedge.toml under /data/tedge/tedge.toml by using
# a symlink from /etc/tedge/tedge.toml to /data/tedge/tedge.toml
# This allows the tedge.toml to be maintained across updates
ENV PERSIST_TEDGE_TOML=1

# Persist the mappers configuration under /data/tedge/mappers by using
# a symlink from /etc/tedge/mappers to /data/tedge/mappers.
# This allows the mappers configuration to be maintained across updates
ENV PERSIST_MAPPER_CONFIGS=1

# Cumulocity Deployment Manager (Private Preview)
# Use DEPLOYMENT_MANAGER=1 to install the deployment flows (c8y-deploy-poll, c8y-deploy-status
# and c8y-deploy-operation) included in the image on startup. It is off by default as the
# Deployment Manager is not yet available on all Cumulocity tenants.
# Removing the flows (e.g. via Cumulocity) is respected, and setting it back to 0 does not
# remove flows which were already installed.
ENV DEPLOYMENT_MANAGER=0
# Deployment which is evaluated by the c8y-deploy-poll flow (letters, digits, '_' and '-' only)
ENV DEPLOYMENT_KEY=demo

EXPOSE 1883
EXPOSE 8000
EXPOSE 8001

USER "tedge"
# Allow users to re-use the container for one-off commands
# to ensure the thin-edge.io version remains the same
CMD [ "/init" ]
