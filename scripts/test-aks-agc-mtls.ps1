[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $GatewayHostName,

    [string] $CertificateDirectory = (
        Join-Path (Split-Path -Parent $PSScriptRoot) '.azure\aks-agc-certs'
    )
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$toolDirectory = Join-Path $root '.azure\tools\grpcurl'
$grpcurlPath = Join-Path $toolDirectory 'grpcurl.exe'
$protoPath = Join-Path $root 'protos\datetime.proto'
$endpoint = "${GatewayHostName}:443"
$serverUrl = "https://$GatewayHostName"

$requiredCertificates = @(
    'server-ca.cert.pem',
    'client.cert.pem',
    'client.key.pem',
    'untrusted-client.cert.pem',
    'untrusted-client.key.pem'
)
foreach ($fileName in $requiredCertificates) {
    if (-not (Test-Path (Join-Path $CertificateDirectory $fileName))) {
        throw "Missing certificate file: $fileName"
    }
}

if (-not (Test-Path $grpcurlPath)) {
    New-Item -ItemType Directory -Force -Path $toolDirectory | Out-Null
    $release = Invoke-RestMethod 'https://api.github.com/repos/fullstorydev/grpcurl/releases/latest'
    $asset = $release.assets |
        Where-Object { $_.name -match 'windows_x86_64\.zip$' } |
        Select-Object -First 1
    if (-not $asset) {
        throw 'Could not find the Windows x64 grpcurl release asset.'
    }

    $archivePath = Join-Path $toolDirectory $asset.name
    Invoke-WebRequest $asset.browser_download_url -OutFile $archivePath
    Expand-Archive -Path $archivePath -DestinationPath $toolDirectory -Force
    Remove-Item -LiteralPath $archivePath -Force
}

$commonArguments = @(
    '-cacert', (Join-Path $CertificateDirectory 'server-ca.cert.pem'),
    '-import-path', (Split-Path $protoPath),
    '-proto', (Split-Path $protoPath -Leaf),
    '-d', '{}',
    $endpoint,
    'datetime.DateTimeService/GetCurrentDateTime'
)

Write-Host 'Positive test: the .NET client presents the trusted client certificate.'
dotnet run `
    --project (Join-Path $root 'src\GrpcDateTime.Client\GrpcDateTime.Client.csproj') `
    --configuration Release `
    --no-build `
    -- `
    $serverUrl `
    --client-cert (Join-Path $CertificateDirectory 'client.cert.pem') `
    --client-key (Join-Path $CertificateDirectory 'client.key.pem') `
    --ca-cert (Join-Path $CertificateDirectory 'server-ca.cert.pem')
if ($LASTEXITCODE -ne 0) {
    throw 'The trusted-client .NET gRPC call failed.'
}

Write-Host 'Positive test: grpcurl presents the trusted client certificate.'
& $grpcurlPath `
    -cert (Join-Path $CertificateDirectory 'client.cert.pem') `
    -key (Join-Path $CertificateDirectory 'client.key.pem') `
    @commonArguments
if ($LASTEXITCODE -ne 0) {
    throw 'The trusted-client grpcurl call failed.'
}

Write-Host 'Negative test: a client without a certificate must be rejected.'
& $grpcurlPath @commonArguments 2>$null
if ($LASTEXITCODE -eq 0) {
    throw 'A client without a certificate was unexpectedly accepted.'
}

Write-Host 'Negative test: an untrusted client certificate must be rejected.'
& $grpcurlPath `
    -cert (Join-Path $CertificateDirectory 'untrusted-client.cert.pem') `
    -key (Join-Path $CertificateDirectory 'untrusted-client.key.pem') `
    @commonArguments 2>$null
if ($LASTEXITCODE -eq 0) {
    throw 'An untrusted client certificate was unexpectedly accepted.'
}

Write-Host 'All AKS Application Gateway for Containers mTLS tests passed.'

