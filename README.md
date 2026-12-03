# tedge-container-bundle

This project contains a container definition which configures all of the thin-edge.io components (including mosquitto) in a single container using the lightweight, container friendly init system, [s6-overlay](https://github.com/just-containers/s6-overlay).

[s6-overlay](https://github.com/just-containers/s6-overlay) is an init system which is designed to run multiple processes in a single container. It starts and supervises each service, in addition to supporting startup/initialization scripts. For more details about s6-overlay, check out the [s6-overlay documentation](https://github.com/just-containers/s6-overlay).

This repository might be helpful if you are looking for a simple container deployment of thin-edge.io and don't want to spawn multiple containers, and your device does not have access to a Kubernetes instance like ([k3s](https://k3s.io/)).


**Features**

The **tedge-container-bundle** provides the following features:

* All components running in a single container (can be easier to manage and deploy)
* Allow setting device certificate from environment variables (or a volume)
* Provide mapper url (e.g. `c8y.url`) via environment variables
* Default plugin configurations (log and config)
* Run container as non-root user
* Optional: [Cumulocity Deployment Manager (Private Preview)](#cumulocity-deployment-manager-private-preview) flows (opt-in)

## Getting Started

### Pre-requisites

The following are required in order to deploy the container

* docker

### Choose a setup

[Option 1: On Host Network](./docs/CONTAINER_OPTION1.md)

[Option 2a (Self-Signed Certificates): Container network (Recommended)](./docs/CONTAINER_OPTION2.md)

[Option 2b (Cumulocity Certificate Authority Preview): Container network (Recommended)](./docs/CONTAINER_OPTION2_with_ca.md)

[Option 2c (Basic Auth): Container network (Recommended)](./docs/CONTAINER_OPTION2_with_basic_auth.md)


### Settings

All of the thin-edge.io settings can be customized via environment variables which can be added via the `-e KEY=VALUE` to the `docker run` command:

```sh
TEDGE_C8Y_OPERATIONS_AUTO_LOG_UPLOAD=always
```

In addition, the following container specific settings are supported:

|Variable|Default|Description|
|---|---|---|
|`DEPLOYMENT_MANAGER`|`0`|Set to `1` to install the [Cumulocity Deployment Manager (Private Preview)](#cumulocity-deployment-manager-private-preview) flows on startup|
|`DEPLOYMENT_KEY`|`demo`|Deployment which the `c8y-deploy-poll` flow checks (letters, digits, `_` and `-` only). Only used when `DEPLOYMENT_MANAGER=1`|
|`MANAGE_CONTAINERS`|`1`|Set to `0` if the container has no access to a container engine (e.g. the docker socket is not mounted). This removes the container software management, log and service plugins (which would otherwise stop the software list from being reported) and disables the tedge-container-plugin service|
|`PERSIST_TEDGE_TOML`|`1`|Store the `tedge.toml` file in the data volume (`/data/tedge`), so it is kept across container updates|
|`PERSIST_MAPPER_CONFIGS`|`1`|Store the mapper configuration (`/etc/tedge/mappers`), including installed flows, in the data volume, so it is kept across container updates|

### Cumulocity Deployment Manager (Private Preview)

The image includes the thin-edge.io flows for the Cumulocity Deployment Manager, which is in Private Preview: [c8y-deploy-poll](https://github.com/thin-edge/tedge-flows-examples/tree/main/flows/c8y-deploy-poll), [c8y-deploy-status](https://github.com/thin-edge/tedge-flows-examples/tree/main/flows/c8y-deploy-status) and [c8y-deploy-operation](https://github.com/thin-edge/tedge-flows-examples/tree/main/flows/c8y-deploy-operation). The device then periodically checks whether a new version of a deployment is available for it, and installs it.

The flows are not installed by default, as the Deployment Manager is not yet available on all tenants. On a tenant without the Deployment Manager, the flows only check occasionally whether it is available. To enable the flows, set the `DEPLOYMENT_MANAGER=1` environment variable, and optionally the deployment to check with `DEPLOYMENT_KEY` (default `demo`):

```sh
docker run -d \
    --name tedge \
    -e DEPLOYMENT_MANAGER=1 \
    -e DEPLOYMENT_KEY=demo \
    ...
    ghcr.io/thin-edge/tedge-container-bundle:latest
```

Or, using the [c8y-tedge](https://github.com/thin-edge/c8y-tedge) go-c8y-cli extension:

```sh
c8y tedge container-bundle start --deployment-manager
```

To try out the Deployment Manager with multiple devices, see the [fleet example](./examples/fleet/), which starts several devices from a single docker compose file.

**Notes**

* The flows are installed on startup using the flow software management plugin, so they are listed in the device's software list (software type `flow`) and can be updated or removed from Cumulocity like any other flow
* The flows are stored in the data volume (`/data/tedge/mappers/c8y/flows`) when `PERSIST_MAPPER_CONFIGS=1` (the default). With `PERSIST_MAPPER_CONFIGS=0`, the flows are installed again whenever the container is recreated
* A flow which is already installed (e.g. a newer version installed from Cumulocity) is never overwritten, and a flow which was removed is not installed again. To install the bundled flows again, install them from Cumulocity, or run `rm /etc/tedge/mappers/c8y/.deployment-manager-flows` in the container and restart the container
* `DEPLOYMENT_KEY` is written to the `params.toml` file of the `c8y-deploy-poll` flow. If you edit the file and remove its first line (the "Managed by tedge-container-bundle" comment), the container no longer changes it
* Setting `DEPLOYMENT_MANAGER=0` again does not remove the flows. Remove them from the device's software list in Cumulocity, or from within the container:

    ```sh
    for flow in c8y-deploy-poll c8y-deploy-status c8y-deploy-operation; do
        /etc/tedge/sm-plugins/flow remove "c8y/$flow"
    done
    ```

* The flows are downloaded from the latest releases of [tedge-flows-examples](https://github.com/thin-edge/tedge-flows-examples) when the image is built. Use the `DEPLOY_FLOWS` build argument to pin a version (e.g. `--build-arg DEPLOY_FLOWS="c8y-deploy-poll@0.7.0 c8y-deploy-status c8y-deploy-operation"`), or set it to an empty value to build an image without the flows

### Development

#### Testing

The system tests are writing using the [RobotFramework](https://robotframework.org/) with some custom thin-edge.io libraries. Generally the test framework will spin up a new container engine environment (defined by the `TEST_IMAGE` variable). In the test itself, a new instance of the **tedge-container-bundle** will be created which the test then uses to check the specified functionality. Using this setup does bring a but if complexity into the setup, however it is necessary to ensure that the **tedge-container-bundle** can be tested against multiple container engine environments (e.g. docker, podman and different versions of each), whilst it also provides a test environment which does not pollute your host's container engine environment.

The following tools are required to run the tests:

* docker
* [docker-buildx-plugin](https://github.com/docker/buildx)
* [go-c8y-cli](https://goc8ycli.netlify.app/)
* Optional: [just](https://github.com/casey/just) - used to run project tasks
* python >= 3.9

After the project pre-requisites have been installed, you can start the container using the following steps:

1. First run only: Activate your Cumulocity session using [go-c8y-cli](https://goc8ycli.netlify.app/docs/gettingstarted/#creating-a-new-session)

    ```sh
    set-session
    ```

    **Note**

    Your go-c8y-cli session profile needs to have the following setting set (and you will have to run `set-session` again afterwards):

    ```sh
    c8y settings update session.alwaysIncludePassword true

    # Then re-activate the session
    set-session
    ```

2. Create a `.env` file containing the environment variables used for testing

    ```sh
    just init-dotenv
    ```

    **Note** This will write your current go-c8y-cli's session credentials to the `.env` file, so you don't need to use `set-session` every time.

3. Initialize the docker setup and install the python virtual environment

    ```sh
    just build-setup
    just venv
    ```

4. Build test images

    ```sh
    just build-test
    ```

5. Run system tests

    ```sh
    just test
    ```

#### Cumulocity Certificate Authority (Preview)

Note: These instructions use the Cumulocity certificate-authority feature and a UI change (pre-filling registration via a URL) which might not be deployed on your tenant.

**For Users**

See these [Instructions](./docs/CONTAINER_OPTION2_with_ca.md) which will detail how to start a tedge-container-bundle project using the new Cumulocity certificate-authority feature and a pre-built image.

**For Developers with go-c8y-cli**

1. Active your Cumulocity session using go-c8y-cli

    ```sh
    set-session
    ```

2. Start the local image (running in the foreground)

    ```sh
    docker compose up --build
    ```

3. Click on the registration url to be redirected to the Cumulocity URL in your browser and confirm the registration


**Notes**

You can change the default device enrollment by setting the following environment variables on the container. 

```sh
C8Y_DOMAIN=example-demo.eu-latest.cumulocity.com
DEVICE_ID=tedge_mydevice001
DEVICE_ONE_TIME_PASSWORD=<max_32_chars>
```

## Project structure

|Directory|Description|
|---|--|
|cont-init.d/|Initialization scripts which are run before the services are started|
|files/tedge/plugins/|Default thin-edge.io plugin configuration files to control defaults such as log and configuration management settings|
|files/tedge/tedge.toml|File based thin-edge.io default settings. An alternative, if you don't want to set thin-edge.io setting via environment settings|
|files/mosquitto/mosquitto.conf|Default mosquitto settings to control logging and data persistence|
|examples/fleet/|Docker compose example to start a fleet of devices with the Cumulocity Deployment Manager (Private Preview) flows enabled|

## Notes on s6-overlay

* Both the initialization scripts and services have access to the container's environment variables, which makes it much easier to configure the components.
* Standard Output and Standard Error are redirected to the PID 1 so that the log messages are visible from all services
* Run services under the container `USER`

## Contributions

#### PR Submissions

Contributions are welcomed, but please consider the following

* Does the change make sense for other users? If the answer is no, then maybe you should be just pulling in the `tedge-container-bundle` into your own Dockerfile using `FROM ghcr.io/thin-edge/tedge-container-bundle:<tag>`

* State the motivation of the change

* Write a system test (under `./tests`) and ensure all tests are passing (though the CI will also run this on the PR directly)

Finally, before submitting a PR you should run the following locally to ensure everything is formatted correct and there are no linting errors/warnings!

```sh
just venv
just lint
just format
```
