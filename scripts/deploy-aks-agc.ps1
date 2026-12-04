#Requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $SubscriptionId,
    [string] $Location = 'swedencentral',
    [string] $EnvironmentName = 'grpcdt',
    [string] $ResourceGroupName = 'rg-grpcdt-aks',
    [string] $NodeResourceGroupName = 'rg-grpcdt-aks-nodes',
    [string] $NodeVmSize = 'Standard_D2ds_v5',
    [string] $DeployerObjectId,
    [string] $ImageTag = (Get-Date -Format 'yyyyMMddHHmmss'),
    [string] $HelmVersion = 'v3.18.6',
    [string] $AlbControllerVersion = '1.13.1',
    [string] $TestVmSize = 'Standard_B2s',
    [string] $TestVmSshPublicKeyPath
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$certificateDirectory = Join-Path $root '.azure\aks-agc-certs'
$renderedDirectory = Join-Path $root '.azure\aks-agc-rendered'
$toolDirectory = Join-Path $root '.azure\tools'
$kubectlPath = Join-Path $toolDirectory 'kubectl.exe'
$kubeloginPath = Join-Path $toolDirectory 'kubelogin.exe'
$helmDirectory = Join-Path $toolDirectory 'helm'
$helmPath = Join-Path $helmDirectory 'windows-amd64\helm.exe'

function Invoke-NativeCommand {
    param(
        [Parameter(Mandatory)]
        [scriptblock] $Command,
        [Parameter(Mandatory)]
        [string] $FailureMessage
    )

    & $Command
    if ($LASTEXITCODE -ne 0) {
        throw $FailureMessage
    }
}

function Wait-ForProviderRegistration {
    param([Parameter(Mandatory)][string] $Namespace)

    az provider register --namespace $Namespace --only-show-errors | Out-Null
    for ($attempt = 1; $attempt -le 60; $attempt++) {
        $state = az provider show --namespace $Namespace --query registrationState -o tsv
        if ($state -eq 'Registered') {
            return
        }
        Start-Sleep -Seconds 10
    }

    throw "Resource provider $Namespace did not reach Registered state."
}

function Wait-ForJsonPathValue {
    param(
        [Parameter(Mandatory)][string[]] $KubectlArguments,
        [Parameter(Mandatory)][string] $JsonPath,
        [Parameter(Mandatory)][string] $ExpectedValue,
        [Parameter(Mandatory)][string] $Description
    )

    for ($attempt = 1; $attempt -le 60; $attempt++) {
        $value = & $kubectlPath @KubectlArguments -o "jsonpath=$JsonPath" 2>$null
        if ($LASTEXITCODE -eq 0 -and $value -match [regex]::Escape($ExpectedValue)) {
            return
        }
        Start-Sleep -Seconds 10
    }

    throw "$Description did not become ready."
}

az account set --subscription $SubscriptionId
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to select the Azure subscription.'
}

$account = az account show -o json | ConvertFrom-Json
if ($account.id -ne $SubscriptionId) {
    throw 'The active Azure subscription does not match the requested subscription.'
}

if ([string]::IsNullOrWhiteSpace($DeployerObjectId)) {
    $DeployerObjectId = az ad signed-in-user show --query id -o tsv
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($DeployerObjectId)) {
        throw 'Could not resolve the signed-in user object ID. Supply -DeployerObjectId when using a service principal or another non-user identity.'
    }
}

foreach ($provider in @(
    'Microsoft.ContainerService',
    'Microsoft.ContainerRegistry',
    'Microsoft.ManagedIdentity',
    'Microsoft.Network',
    'Microsoft.NetworkFunction',
    'Microsoft.ServiceNetworking',
    'Microsoft.Compute'
)) {
    Wait-ForProviderRegistration $provider
}

$env:AZURE_DEPLOYER_OBJECT_ID = $DeployerObjectId
if ([string]::IsNullOrWhiteSpace($TestVmSshPublicKeyPath)) {
    $sshDirectory = Join-Path $root '.azure\test-vm-ssh'
    New-Item -ItemType Directory -Force -Path $sshDirectory | Out-Null
    $sshKeyPath = Join-Path $sshDirectory 'id_ed25519'
    $TestVmSshPublicKeyPath = "$sshKeyPath.pub"
    if (-not (Test-Path $TestVmSshPublicKeyPath)) {
        Invoke-NativeCommand `
            -Command { ssh-keygen -t ed25519 -f $sshKeyPath -N '' -C 'grpc-private-ingress-test' } `
            -FailureMessage 'Failed to generate the test VM SSH key.'
    }
}
$env:AZURE_TEST_VM_SSH_PUBLIC_KEY = (Get-Content $TestVmSshPublicKeyPath -Raw).Trim()

$deployment = az deployment sub create `
    --name "grpc-datetime-aks-agc-$EnvironmentName" `
    --location $Location `
    --template-file (Join-Path $root 'infra\aks-agc-deploy.bicep') `
    --parameters (Join-Path $root 'infra\aks-agc-deploy.bicepparam') `
    --parameters `
        environmentName=$EnvironmentName `
        location=$Location `
        resourceGroupName=$ResourceGroupName `
        nodeResourceGroupName=$NodeResourceGroupName `
        nodeVmSize=$NodeVmSize `
        testVmSize=$TestVmSize `
    --query properties.outputs `
    --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) {
    throw 'AKS and Application Gateway for Containers infrastructure deployment failed.'
}

$aksClusterName = $deployment.aksClusterName.value
$registryName = $deployment.containerRegistryName.value
$registryLoginServer = $deployment.containerRegistryLoginServer.value
$albControllerClientId = $deployment.albControllerClientId.value
$applicationGatewayId = $deployment.applicationGatewayForContainersId.value
$applicationGatewayName = $deployment.applicationGatewayForContainersName.value
$frontendName = $deployment.frontendName.value
$frontendFqdn = $deployment.frontendFqdn.value
$testVmName = $deployment.testVmName.value
$privateEndpointName = $deployment.privateEndpointName.value

if ([string]::IsNullOrWhiteSpace($frontendFqdn)) {
    az extension show --name alb --only-show-errors 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        az extension add --name alb --only-show-errors | Out-Null
    }
    $frontendFqdn = az network alb frontend show `
        --resource-group $ResourceGroupName `
        --alb-name $applicationGatewayName `
        --name $frontendName `
        --query properties.fqdn `
        --output tsv
}
if ([string]::IsNullOrWhiteSpace($frontendFqdn)) {
    throw 'Application Gateway for Containers did not return a frontend FQDN.'
}

$frontendUri = "https://management.azure.com$applicationGatewayId/frontends/${frontendName}?api-version=2026-03-01"
$frontend = az rest --method get --url $frontendUri --output json | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or $frontend.properties.publicNetworkAccess -ine 'Disabled') {
    throw 'The AGC frontend must have public network access disabled.'
}
foreach ($connection in $frontend.properties.privateEndpointConnections) {
    if ($connection.properties.privateLinkServiceConnectionState.status -eq 'Pending') {
        Invoke-NativeCommand `
            -Command {
                az rest --method post `
                    --url "https://management.azure.com$($connection.id)/approve?api-version=2026-03-01" `
                    --body '{"properties":{"description":"Approved for same-VNet private-ingress testing"}}' `
                    --output none
            } `
            -FailureMessage 'Failed to approve the private endpoint connection.'
    }
}

$privateEndpointIp = $null
for ($attempt = 1; $attempt -le 30; $attempt++) {
    $endpoint = az network private-endpoint show `
        --resource-group $ResourceGroupName --name $privateEndpointName --output json | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) {
        throw 'Failed to read the AGC private endpoint.'
    }
    if ($endpoint.privateLinkServiceConnections[0].privateLinkServiceConnectionState.status -eq 'Approved') {
        $privateEndpointIp = az network nic show --ids $endpoint.networkInterfaces[0].id `
            --query 'ipConfigurations[0].privateIPAddress' --output tsv
        if ($LASTEXITCODE -ne 0) {
            throw 'Failed to read the private endpoint NIC address.'
        }
        if (-not [string]::IsNullOrWhiteSpace($privateEndpointIp)) { break }
    }
    Start-Sleep -Seconds 10
}
if ([string]::IsNullOrWhiteSpace($privateEndpointIp)) {
    throw 'The private endpoint was not approved or did not receive an IP address.'
}
Invoke-NativeCommand `
    -Command {
        az deployment group create --name 'grpc-private-dns' `
            --resource-group $ResourceGroupName `
            --template-file (Join-Path $root 'infra\aks-agc-private-dns.bicep') `
            --parameters gatewayHostName=$frontendFqdn privateEndpointIp=$privateEndpointIp `
                virtualNetworkId=$($deployment.virtualNetworkId.value) `
            --only-show-errors --output none
    } `
    -FailureMessage 'Failed to configure private DNS for the AGC frontend.'

New-Item -ItemType Directory -Force -Path $toolDirectory | Out-Null
if (-not (Test-Path $kubectlPath) -or -not (Test-Path $kubeloginPath)) {
    Invoke-NativeCommand `
        -Command {
            az aks install-cli `
                --install-location $kubectlPath `
                --kubelogin-install-location $kubeloginPath
        } `
        -FailureMessage 'Failed to install kubectl or kubelogin.'
}

if (-not (Test-Path $helmPath)) {
    New-Item -ItemType Directory -Force -Path $helmDirectory | Out-Null
    $helmArchive = Join-Path $helmDirectory "helm-$HelmVersion-windows-amd64.zip"
    Invoke-WebRequest `
        -Uri "https://get.helm.sh/helm-$HelmVersion-windows-amd64.zip" `
        -OutFile $helmArchive
    Expand-Archive -Path $helmArchive -DestinationPath $helmDirectory -Force
    Remove-Item -LiteralPath $helmArchive -Force
}

$env:PATH = "$toolDirectory;$($env:PATH)"
Invoke-NativeCommand `
    -Command {
        az aks get-credentials `
            --resource-group $ResourceGroupName `
            --name $aksClusterName `
            --overwrite-existing
    } `
    -FailureMessage 'Failed to obtain AKS credentials.'

Invoke-NativeCommand `
    -Command {
        & $kubeloginPath convert-kubeconfig -l azurecli
    } `
    -FailureMessage 'Failed to configure kubelogin for the AKS context.'

for ($attempt = 1; $attempt -le 30; $attempt++) {
    & $kubectlPath get nodes 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        break
    }
    if ($attempt -eq 30) {
        throw 'AKS access did not become available after RBAC propagation.'
    }
    Start-Sleep -Seconds 10
}

Invoke-NativeCommand `
    -Command {
        & $helmPath upgrade --install `
            alb-controller `
            oci://mcr.microsoft.com/application-lb/charts/alb-controller `
            --namespace azure-alb-system `
            --create-namespace `
            --version $AlbControllerVersion `
            --set albController.namespace=azure-alb-system `
            --set "albController.podIdentity.clientID=$albControllerClientId" `
            --wait `
            --timeout 10m
    } `
    -FailureMessage 'ALB Controller Helm deployment failed.'

Invoke-NativeCommand `
    -Command {
        az acr build `
            --registry $registryName `
            --image "grpc-datetime-server:$ImageTag" `
            --file (Join-Path $root 'src\GrpcDateTime.Server\Dockerfile') `
            $root `
            --only-show-errors
    } `
    -FailureMessage 'Container image build and push failed.'

Invoke-NativeCommand `
    -Command {
        & $kubectlPath apply -f (Join-Path $root 'k8s\aks-agc\namespace.yaml')
    } `
    -FailureMessage 'Failed to create the application namespace.'

& (Join-Path $root 'scripts\new-mtls-test-certificates.ps1') `
    -GatewayHostName $frontendFqdn `
    -OutputDirectory $certificateDirectory | Out-Null

& $kubectlPath create secret tls gateway-tls `
    --namespace grpc-datetime `
    --cert (Join-Path $certificateDirectory 'gateway-server.cert.pem') `
    --key (Join-Path $certificateDirectory 'gateway-server.key.pem') `
    --dry-run=client `
    --output yaml |
    & $kubectlPath apply -f -
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to create the gateway TLS secret.'
}

& $kubectlPath create secret generic client-ca `
    --namespace grpc-datetime `
    --from-file="ca.crt=$(Join-Path $certificateDirectory 'client-ca.cert.pem')" `
    --dry-run=client `
    --output yaml |
    & $kubectlPath apply -f -
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to create the client CA secret.'
}

& $kubectlPath create secret tls backend-tls `
    --namespace grpc-datetime `
    --cert (Join-Path $certificateDirectory 'gateway-server.cert.pem') `
    --key (Join-Path $certificateDirectory 'gateway-server.key.pem') `
    --dry-run=client `
    --output yaml |
    & $kubectlPath apply -f -
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to create the backend TLS secret.'
}

& $kubectlPath create secret generic backend-ca `
    --namespace grpc-datetime `
    --from-file="ca.crt=$(Join-Path $certificateDirectory 'server-ca.cert.pem')" `
    --dry-run=client `
    --output yaml |
    & $kubectlPath apply -f -
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to create the backend CA secret.'
}

if (Test-Path $renderedDirectory) {
    Remove-Item -LiteralPath $renderedDirectory -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $renderedDirectory | Out-Null

$image = "$registryLoginServer/grpc-datetime-server:$ImageTag"
$workloadTemplate = Get-Content (Join-Path $root 'k8s\aks-agc\workload.yaml') -Raw
$workloadTemplate.Replace('__CONTAINER_IMAGE__', $image) |
    Set-Content (Join-Path $renderedDirectory 'workload.yaml') -Encoding utf8NoBOM

$gatewayTemplate = Get-Content (Join-Path $root 'k8s\aks-agc\gateway.yaml') -Raw
$gatewayTemplate.
    Replace('__AGC_RESOURCE_ID__', $applicationGatewayId).
    Replace('__AGC_FRONTEND_NAME__', $frontendName).
    Replace('__BACKEND_TLS_SERVER_NAME__', $frontendFqdn) |
    Set-Content (Join-Path $renderedDirectory 'gateway.yaml') -Encoding utf8NoBOM

Invoke-NativeCommand `
    -Command {
        & $kubectlPath apply -f (Join-Path $renderedDirectory 'workload.yaml')
    } `
    -FailureMessage 'Failed to deploy the gRPC workload.'
Invoke-NativeCommand `
    -Command {
        & $kubectlPath apply -f (Join-Path $renderedDirectory 'gateway.yaml')
    } `
    -FailureMessage 'Failed to deploy the Gateway API resources.'

Invoke-NativeCommand `
    -Command {
        & $kubectlPath rollout status `
            deployment/grpc-datetime-server `
            --namespace grpc-datetime `
            --timeout 10m
    } `
    -FailureMessage 'The gRPC server deployment did not become ready.'

Wait-ForJsonPathValue `
    -KubectlArguments @('get', 'gateway', 'grpc-datetime-gateway', '-n', 'grpc-datetime') `
    -JsonPath '{.status.conditions[?(@.type=="Programmed")].status}' `
    -ExpectedValue 'True' `
    -Description 'The Application Gateway for Containers Gateway'
Wait-ForJsonPathValue `
    -KubectlArguments @('get', 'grpcroute', 'grpc-datetime-route', '-n', 'grpc-datetime') `
    -JsonPath '{.status.parents[*].conditions[?(@.type=="Accepted")].status}' `
    -ExpectedValue 'True' `
    -Description 'The gRPC route'
Wait-ForJsonPathValue `
    -KubectlArguments @('get', 'grpcroute', 'grpc-datetime-route', '-n', 'grpc-datetime') `
    -JsonPath '{.status.parents[*].conditions[?(@.type=="ResolvedRefs")].status}' `
    -ExpectedValue 'True' `
    -Description 'The gRPC route backend references'
Wait-ForJsonPathValue `
    -KubectlArguments @('get', 'frontendtlspolicy', 'grpc-datetime-client-auth', '-n', 'grpc-datetime') `
    -JsonPath '{.status.conditions[?(@.type=="Accepted")].status}' `
    -ExpectedValue 'True' `
    -Description 'The frontend mTLS policy'
Wait-ForJsonPathValue `
    -KubectlArguments @('get', 'backendtlspolicy', 'grpc-datetime-backend-tls', '-n', 'grpc-datetime') `
    -JsonPath '{.status.conditions[?(@.type=="Accepted")].status}' `
    -ExpectedValue 'True' `
    -Description 'The backend TLS policy'

dotnet build (Join-Path $root 'GrpcDateTime.sln') --configuration Release
if ($LASTEXITCODE -ne 0) {
    throw 'The .NET solution build failed before live testing.'
}

& (Join-Path $root 'scripts\test-aks-agc-private-ingress.ps1') `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName `
    -VmName $testVmName `
    -Location $Location `
    -GatewayHostName $frontendFqdn `
    -PrivateEndpointIp $privateEndpointIp `
    -CertificateDirectory $certificateDirectory

[pscustomobject]@{
    ResourceGroup = $ResourceGroupName
    AksCluster = $aksClusterName
    ContainerRegistry = $registryName
    ApplicationGatewayForContainers = $applicationGatewayName
    GrpcEndpoint = "https://$frontendFqdn"
    PrivateEndpointIp = $privateEndpointIp
    TestVm = $testVmName
    TestVmPrivateIp = $deployment.testVmPrivateIp.value
    TestCommand = "az vm run-command invoke -g $ResourceGroupName -n $testVmName --command-id RunShellScript --scripts 'sudo -u azureuser /home/azureuser/grpc-test/test.sh'"
    ClientCertificate = Join-Path $certificateDirectory 'client.cert.pem'
    ClientPrivateKey = Join-Path $certificateDirectory 'client.key.pem'
    ServerCaCertificate = Join-Path $certificateDirectory 'server-ca.cert.pem'
}
