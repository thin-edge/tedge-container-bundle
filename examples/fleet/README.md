# Fleet of tedge-container-bundle devices

This example starts several tedge-container-bundle instances from a single [docker-compose.yaml](./docker-compose.yaml) file, where each instance is a separate device in Cumulocity. It is a quick way to try out the Cumulocity Deployment Manager (Private Preview) with more than one device, so the Deployment Manager flows are enabled on all of the devices (`DEPLOYMENT_MANAGER=1`).

The instances are set up so they don't conflict with each other:

* No ports are published
* The docker socket is not mounted, so the devices can't manage containers on the host (`MANAGE_CONTAINERS=0` and `SERVICE_TEDGE_CONTAINER_PLUGIN=0`)
* Each device has its own volumes for its certificate and data

## Prerequisites

* docker (with the compose plugin)
* [go-c8y-cli](https://goc8ycli.netlify.app/), with an active session (`set-session`)
* A Cumulocity tenant with the certificate-authority feature enabled (used to enroll the devices)

## Create a fleet using the c8y-tedge extension

The [c8y-tedge](https://github.com/thin-edge/c8y-tedge) go-c8y-cli extension can register the devices and generate the docker compose file for you:

```sh
c8y extension install thin-edge/c8y-tedge
c8y tedge container-bundle fleet start --count 3
```

## Create a fleet manually

1. Change to this directory

    ```sh
    cd examples/fleet
    ```

2. Register the devices in Cumulocity and write the `.env` file

    The devices are registered using the Cumulocity certificate-authority feature, where each device uses a one-time password to download its device certificate on the first startup. `C8Y_DOMAIN` is set by go-c8y-cli when a session is activated.

    ```sh
    PREFIX="tedge-fleet-$(date +%s)"
    (
        echo "C8Y_DOMAIN=$C8Y_DOMAIN"
        echo "DEPLOYMENT_KEY=demo"
        echo "DEVICE_PREFIX=$PREFIX"
        for i in 1 2 3; do
            DEVICE_ID="${PREFIX}-$i"
            DEVICE_ONE_TIME_PASSWORD=$(openssl rand -hex 16)
            c8y deviceregistration register-ca --id "$DEVICE_ID" --one-time-password "$DEVICE_ONE_TIME_PASSWORD" >/dev/null \
                || { echo "Failed to register $DEVICE_ID" >&2; exit 1; }
            echo "DEVICE_ID_$i=$DEVICE_ID"
            echo "DEVICE_ONE_TIME_PASSWORD_$i=$DEVICE_ONE_TIME_PASSWORD"
        done
    ) > .env.tmp && mv .env.tmp .env
    ```

    The command is run in a subshell, so `exit 1` only stops it (and the `.env` file is not written) if a device can't be registered, e.g. when the certificate-authority feature is not enabled.

    Set `DEPLOYMENT_KEY` to the key of the deployment that the devices should check (letters, digits, `_` and `-` only).

3. Start the devices

    ```sh
    docker compose up -d
    ```

    You can follow the startup of a device using:

    ```sh
    docker compose logs -f device1
    ```

4. Check that the devices are registered

    ```sh
    c8y devices list --name "$PREFIX*" --select id,name
    ```

    The Deployment Manager flows (`c8y/c8y-deploy-poll`, `c8y/c8y-deploy-status` and `c8y/c8y-deploy-operation`) are listed with the software type `flow` on the **Software** tab of each device in the Device management application.

## Stop and remove the fleet

Stop the devices (the device certificates and data are kept in the volumes):

```sh
docker compose down
```

Stop the devices and delete their volumes:

```sh
docker compose down --volumes
```

The devices are not deleted from Cumulocity. You can delete them using the prefix of the device IDs (`DEVICE_PREFIX` in the `.env` file):

```sh
PREFIX=$(sed -n 's/^DEVICE_PREFIX=//p' .env)
c8y devices list --name "$PREFIX*" --includeAll | c8y devices delete --withDeviceUser
```

## Add more devices

To run more than three devices:

1. Copy one of the services (e.g. `device3`) in the [docker-compose.yaml](./docker-compose.yaml) file and replace the number in the service name, in the `DEVICE_ID_<n>` and `DEVICE_ONE_TIME_PASSWORD_<n>` variables, and in the volume names
2. Add the new volumes to the `volumes` section at the end of the file
3. Register the new devices and add their `DEVICE_ID_<n>` and `DEVICE_ONE_TIME_PASSWORD_<n>` values to the `.env` file (as in step 2 above)
4. Run `docker compose up -d` again, which only starts the new devices

For larger fleets, the `c8y tedge container-bundle fleet start --count <n>` command generates the file for you.

## Notes

* The one-time password is only used for the first startup. Afterwards the device uses the certificate stored in its `device<n>-certs` volume, and it renews it automatically
* If `DEVICE_ONE_TIME_PASSWORD_<n>` is empty, the device generates a one-time password and prints a registration link in its logs instead
* By default the latest image is used. Use another one by setting `TEDGE_BUNDLE_IMAGE` in the `.env` file, e.g. `TEDGE_BUNDLE_IMAGE=ghcr.io/thin-edge/tedge-container-bundle:<version>`
