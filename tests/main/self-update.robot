*** Settings ***
Resource            ../resources/common.resource
Library             DateTime

Test Setup          Setup Device
Test Teardown       Stop Device

Test Tags           self-update


*** Variables ***
# Timeout for a self update which replaces the container. The self_update workflow waits for the
# container to stop (sleep 60) and then before verifying the update (sleep 60). If the container is
# stopped before the tedge-agent has moved past the wait-for-container-stop state, then the new
# tedge-agent runs that state's sleep again, so an update can take around 140s
${SELF_UPDATE_TIMEOUT}      240


*** Test Cases ***
Trigger self update via local command
    [Tags]    self-update    test:retry(2)
    # WORKAROUND: Test fails sporadically due to the tedge-agent occasionally processing the command twice
    # Though it may have been fixed since 1.3.1
    ${cmd_id}=    DateTime.Get Current Date    time_zone=UTC    result_format=epoch
    ${topic}=    Set Variable    te/device/main///cmd/self_update/local-${cmd_id}
    ${operation}=    Cumulocity.Execute Shell Command
    ...    tedge mqtt pub -r -q 2 ${topic} '{"status":"init","image":"ghcr.io/thin-edge/tedge-container-bundle:99.99.1","containerName":"tedge"}'
    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}

    ${operation}=    Cumulocity.Execute Shell Command
    ...    echo Checking MQTT messages; timeout 2 tedge mqtt sub ${topic} || true
    ${operation}=    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}
    Should Contain    ${operation["c8y_Command"]["result"]}    "status":"successful"

Self update should only update if there is a new image
    ${operation}=    Cumulocity.Install Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.1", "softwareType": "container"}
    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}
    # robocop: disable=todo-in-comment
    # TODO: Robotframework does not provide an easy way to provide the datetime with timezone (which is required by c8y-api)
    # Cumulocity.Device Should Have Event/s    type=tedge_self_update    after=${date}    minimum=0    maximum=0

Self update using software update operation
    # pre-condition
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.1", "softwareType": "container"}
    ...    timeout=10

    ${operation}=    Cumulocity.Install Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.2", "softwareType": "container"}

    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}    timeout=${SELF_UPDATE_TIMEOUT}
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.2", "softwareType": "container"}

    # updater container should be removed (logs are already collected as part of the workflow)
    Cumulocity.Should Have Services    service_type=container    name=tedge-updater    min_count=0    max_count=0

Self update using an image installed from a file
    # pre-condition: the image is only available as a binary in Cumulocity, so any
    # attempt to pull it from a container registry would fail
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.1", "softwareType": "container"}
    ...    timeout=10

    ${url}=    Cumulocity.Create Inventory Binary
    ...    tedge-container-bundle
    ...    image
    ...    file=${CURDIR}/../images/tedge-container-bundle_99.99.3.tar.gz

    ${operation}=    Cumulocity.Install Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.3", "softwareType": "container", "url": "${url}"}

    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}    timeout=${SELF_UPDATE_TIMEOUT}
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.3", "softwareType": "container"}

Rollback when trying to install a non-tedge based image
    # pre-condition
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.1", "softwareType": "container"}
    ...    timeout=10

    ${operation}=    Cumulocity.Install Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/test-images/alpine:latest", "softwareType": "container"}

    Cumulocity.Operation Should Be FAILED    ${operation}    timeout=${SELF_UPDATE_TIMEOUT}
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.1", "softwareType": "container"}

Self update using software update operation using Container type
    # Change a tedge.toml value to see if it is persisted
    Execute Command
    ...    cmd=podman exec tedge test -L /etc/tedge/tedge.toml || docker exec tedge test -L /etc/tedge/tedge.toml
    ...    timeout=30
    Execute Command
    ...    cmd=podman exec tedge test -L /etc/tedge/mappers || docker exec tedge test -L /etc/tedge/mappers
    ...    timeout=30
    ${operation}=    Execute Shell Command    tedge config set c8y.availability.interval 61m
    Operation Should Be SUCCESSFUL    ${operation}

    # Add some data in the container data dir
    ${operation}=    Execute Shell Command    mkdir -p "$CONTAINER_DATA_DIR" && touch "$CONTAINER_DATA_DIR/foo"
    Operation Should Be SUCCESSFUL    ${operation}

    # pre-condition
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.1", "softwareType": "container"}
    ...    timeout=10
    Device Should Not Have Installed Software
    ...    {"name": "app20", "version": "ghcr.io/thin-edge/test-images/nginx:latest", "softwareType": "container"}
    ...    timeout=10

    ${operation}=    Cumulocity.Install Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.2", "softwareType": "container"}
    ...    {"name": "app20", "version": "ghcr.io/thin-edge/test-images/nginx:latest", "softwareType": "container"}

    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}    timeout=${SELF_UPDATE_TIMEOUT}
    Device Should Have Installed Software
    ...    {"name": "tedge", "version": "ghcr.io/thin-edge/tedge-container-bundle:99.99.2", "softwareType": "container"}
    ...    {"name": "app20", "version": "ghcr.io/thin-edge/test-images/nginx:latest", "softwareType": "container"}

    ${operation}=    Execute Shell Command    tedge config get c8y.availability.interval 2>/dev/null
    ${operation}=    Operation Should Be SUCCESSFUL    ${operation}
    Should Be Equal As Strings    ${operation["c8y_Command"]["result"]}    61m${\n}

    # check if the file still exists
    ${operation}=    Execute Shell Command    test -f "$CONTAINER_DATA_DIR/foo"
    ${operation}=    Operation Should Be SUCCESSFUL    ${operation}
