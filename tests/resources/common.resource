*** Settings ***
Library     Cumulocity
Library     DeviceLibrary    bootstrap_script=/dev/null


*** Variables ***
# Cumulocity settings
&{C8Y_CONFIG}
...                 host=%{C8Y_BASEURL= }
...                 username=%{C8Y_USER= }
...                 password=%{C8Y_PASSWORD= }
...                 tenant=%{C8Y_TENANT= }

# Docker adapter settings (to control which image is used in the system tests).
# The user just needs to set the IMAGE env variable
&{DOCKER_CONFIG}    image=%{TEST_IMAGE=}


*** Keywords ***
Setup Device
    [Documentation]    Start the tedge-container-bundle. Additional container env variables
    ...    can be given as a list of KEY=VALUE items, e.g. env=${list}
    [Arguments]    ${image}=    ${env}=${None}
    ${DEVICE_ID}=    DeviceLibrary.Setup    skip_bootstrap=${True}

    ${env_args}=    Set Variable    ${EMPTY}
    IF    $env
        FOR    ${item}    IN    @{env}
            ${env_args}=    Catenate    ${env_args}    --env '${item}'
        END
    END

    Transfer To Device    ${CURDIR}/../../test-images/common/container-bundle.sh    /usr/bin/
    Transfer To Device    ${CURDIR}/../*.tar.gz    /build/
    ${credentials}=    Cumulocity.Bulk Register Device With Cumulocity CA    external_id=${DEVICE_ID}    name=${DEVICE_ID}
    Execute Command
    ...    container-bundle.sh start --device-id '${DEVICE_ID}' --c8y-url '${C8Y_CONFIG.host}' --ca c8y --one-time-password '${credentials.one_time_password}' --image "${image}" ${env_args} --debug 2>&1

    Set Suite Variable    ${DEVICE_ID}
    Cumulocity.External Identity Should Exist    ${DEVICE_ID}    timeout=120

Setup Device With Self Signed Certificate
    [Arguments]    ${image}=
    ${DEVICE_ID}=    DeviceLibrary.Setup    skip_bootstrap=${True}

    Transfer To Device    ${CURDIR}/../../test-images/common/container-bundle.sh    /usr/bin/
    Transfer To Device    ${CURDIR}/../*.tar.gz    /build/
    Execute Command
    ...    container-bundle.sh start --device-id '${DEVICE_ID}' --c8y-url '${C8Y_CONFIG.host}' --ca self-signed --image "${image}" --debug 2>&1

    Set Suite Variable    ${DEVICE_ID}
    Cumulocity.External Identity Should Exist    ${DEVICE_ID}    timeout=120

Setup Device With Basic Auth Credentials
    [Arguments]    ${image}=
    ${DEVICE_ID}=    DeviceLibrary.Setup    skip_bootstrap=${True}

    ${creds}=    Cumulocity.Bulk Register Device With Basic Auth    external_id=${DEVICE_ID}

    Transfer To Device    ${CURDIR}/../../test-images/common/container-bundle.sh    /usr/bin/
    Transfer To Device    ${CURDIR}/../*.tar.gz    /build/
    Execute Command
    ...    container-bundle.sh start --device-id '${DEVICE_ID}' --c8y-url '${C8Y_CONFIG.host}' --auth-type basic --c8y-device-user '${creds.username}' --c8y-device-password '${creds.password}' --image "${image}" --debug 2>&1

    Set Suite Variable    ${DEVICE_ID}
    Cumulocity.External Identity Should Exist    ${DEVICE_ID}

Stop Device
    DeviceLibrary.Execute Command    container-bundle.sh stop --device-id '${DEVICE_ID}' --debug
    Cumulocity.Delete Managed Object And Device User    ${DEVICE_ID}
