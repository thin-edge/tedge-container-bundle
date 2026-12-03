*** Settings ***
Documentation       Cumulocity Deployment Manager (Private Preview) flows, which are only
...                 installed when the container is started with DEPLOYMENT_MANAGER=1

Resource            ../resources/common.resource

Suite Setup         Setup Device    env=${DEPLOYMENT_MANAGER_ENV}
Suite Teardown      Stop Device


*** Variables ***
${DEPLOYMENT_KEY}               tedge-container-bundle-test
@{DEPLOYMENT_MANAGER_ENV}       DEPLOYMENT_MANAGER=1    DEPLOYMENT_KEY=${DEPLOYMENT_KEY}


*** Test Cases ***
Deployment flows are installed
    Cumulocity.Device Should Have Installed Software
    ...    c8y/c8y-deploy-poll
    ...    c8y/c8y-deploy-status
    ...    c8y/c8y-deploy-operation
    ...    timeout=90

Deployment key is set from the DEPLOYMENT_KEY env variable
    ${operation}=    Cumulocity.Execute Shell Command
    ...    cat /etc/tedge/mappers/c8y/flows/c8y-deploy-poll/params.toml
    ${operation}=    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}
    Should Contain    ${operation["c8y_Command"]["result"]}    deployment_key = "${DEPLOYMENT_KEY}"

Deployment flows are persisted in the data volume
    ${operation}=    Cumulocity.Execute Shell Command
    ...    ls -d /data/tedge/mappers/c8y/flows/c8y-deploy-poll /data/tedge/mappers/c8y/flows/c8y-deploy-status /data/tedge/mappers/c8y/flows/c8y-deploy-operation
    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}

Removed deployment flow is not installed again after a restart
    ${operation}=    Cumulocity.Uninstall Software    {"name": "c8y/c8y-deploy-status", "softwareType": "flow"}
    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}    timeout=60
    Cumulocity.Device Should Not Have Installed Software    c8y/c8y-deploy-status    timeout=30

    DeviceLibrary.Execute Command    container-bundle.sh restart

    # The shell command is only run once the container has started again, and the
    # software list is sent again on startup (after the bundled flows were checked)
    ${operation}=    Cumulocity.Execute Shell Command
    ...    test ! -e /etc/tedge/mappers/c8y/flows/c8y-deploy-status && test -d /etc/tedge/mappers/c8y/flows/c8y-deploy-poll
    Cumulocity.Operation Should Be SUCCESSFUL    ${operation}    timeout=60
    Cumulocity.Device Should Have Installed Software    c8y/c8y-deploy-poll    timeout=60
    Cumulocity.Device Should Not Have Installed Software    c8y/c8y-deploy-status
