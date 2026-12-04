#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $SubscriptionId,
    [Parameter(Mandatory)][string] $ResourceGroupName,
    [Parameter(Mandatory)][string] $VmName,
    [Parameter(Mandatory)][string] $Location,
    [Parameter(Mandatory)][string] $GatewayHostName,
    [Parameter(Mandatory)][string] $PrivateEndpointIp,
    [string] $CertificateDirectory = (
        Join-Path (Split-Path -Parent $PSScriptRoot) '.azure\aks-agc-certs'
    )
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

function Read-Base64File {
    param([string] $Path)
    [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path))
}

$parameters = @(
    @{ name = 'gatewayHostName'; value = $GatewayHostName }
    @{ name = 'privateEndpointIp'; value = $PrivateEndpointIp }
    @{ name = 'serverCa'; value = Read-Base64File (Join-Path $CertificateDirectory 'server-ca.cert.pem') }
    @{ name = 'clientCertificate'; value = Read-Base64File (Join-Path $CertificateDirectory 'client.cert.pem') }
    @{ name = 'untrustedCertificate'; value = Read-Base64File (Join-Path $CertificateDirectory 'untrusted-client.cert.pem') }
    @{ name = 'proto'; value = Read-Base64File (Join-Path $root 'protos\datetime.proto') }
)
$protectedParameters = @(
    @{ name = 'clientKey'; value = Read-Base64File (Join-Path $CertificateDirectory 'client.key.pem') }
    @{ name = 'untrustedKey'; value = Read-Base64File (Join-Path $CertificateDirectory 'untrusted-client.key.pem') }
)
$script = (Get-Content (Join-Path $PSScriptRoot 'test-aks-agc-private-ingress.sh') -Raw).Replace("`r`n", "`n")
$commandName = "private-ingress-test-$(Get-Date -Format 'yyyyMMddHHmmss')"
$requestPath = Join-Path $root ".azure\$commandName.json"
$request = @{
    location = $Location
    properties = @{
        source = @{ script = $script }
        parameters = $parameters
        protectedParameters = $protectedParameters
        timeoutInSeconds = 600
        asyncExecution = $false
    }
}
# A request file avoids Windows command-line limits and putting keys in process arguments.
try {
    $request | ConvertTo-Json -Depth 10 | Set-Content $requestPath -Encoding utf8NoBOM
    $uri = "https://management.azure.com/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Compute/virtualMachines/$VmName/runCommands/${commandName}?api-version=2024-11-01"
    az rest --method put --url $uri --body "@$requestPath" --output none
    if ($LASTEXITCODE -ne 0) {
        throw 'Failed to execute the private-ingress tests on the Ubuntu VM.'
    }
}
finally {
    Remove-Item -LiteralPath $requestPath -Force
}
for ($attempt = 1; $attempt -le 90; $attempt++) {
    $result = az vm run-command show `
        --subscription $SubscriptionId `
        --resource-group $ResourceGroupName `
        --vm-name $VmName `
        --name $commandName `
        --expand instanceView --output json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) {
        throw 'Failed to retrieve the private-ingress test result.'
    }
    if ($result.instanceView.executionState -in @('Succeeded', 'Failed', 'Canceled', 'TimedOut')) {
        break
    }
    Start-Sleep -Seconds 10
}
Write-Host $result.instanceView.output
if ($result.instanceView.executionState -ne 'Succeeded' -or
    $result.instanceView.exitCode -ne 0 -or
    $result.instanceView.output -notmatch 'All private-ingress mTLS tests passed\.') {
    throw "Private-ingress tests failed: $($result.instanceView.error)"
}
