FROM ghcr.io/thin-edge/tedge-demo-main-systemd:latest
ARG TARGETPLATFORM

# Allow ssh connection from container network
RUN sed -i 's|^ListenAddress 127.0.0.1|ListenAddress 0.0.0.0|g' /etc/ssh/sshd_config

# Disable tedge-container-plugin running on the host
RUN systemctl disable tedge-container-plugin

# Don't run the demo image's own MQTT broker and thin-edge.io services. The tests only use the
# tedge-container-bundle container, which publishes its ports (e.g. 127.0.0.1:1883) on this host,
# so a broker running here would block the container from starting ("address already in use").
# The demo image enables mosquitto since it switched to tedge-mosquitto-gnu (thin-edge/tedge-demo-container#171)
RUN systemctl mask mosquitto.service \
    && for service in tedge-agent tedge-mapper-c8y tedge-mapper-collectd collectd mqtt-logger; do \
        systemctl disable "$service.service" 2>/dev/null || true; \
    done

RUN tedge config unset c8y.proxy.client.host \
    && tedge config unset mqtt.client.host \
    && tedge config unset http.client.host
