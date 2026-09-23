using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string] $GatewayHostName,
    [string] $OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) '.azure\aks-agc-certs')
)

$ErrorActionPreference = 'Stop'

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null

function New-CertificateAuthority {
    param([string] $CommonName)

    $key = [RSA]::Create(3072)
    $request = [CertificateRequest]::new(
        "CN=$CommonName",
        $key,
        [HashAlgorithmName]::SHA256,
        [RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add(
        [X509BasicConstraintsExtension]::new($true, $false, 0, $true))
    $request.CertificateExtensions.Add(
        [X509KeyUsageExtension]::new(
            [X509KeyUsageFlags]::KeyCertSign -bor [X509KeyUsageFlags]::CrlSign,
            $true))
    $request.CertificateExtensions.Add(
        [X509SubjectKeyIdentifierExtension]::new($request.PublicKey, $false))

    $certificate = $request.CreateSelfSigned(
        [DateTimeOffset]::UtcNow.AddMinutes(-5),
        [DateTimeOffset]::UtcNow.AddDays(30))

    [pscustomobject]@{
        Key = $key
        Certificate = $certificate
    }
}

function New-SignedCertificate {
    param(
        [string] $CommonName,
        [X509Certificate2] $IssuerCertificate,
        [RSA] $IssuerKey,
        [Oid] $EnhancedKeyUsage,
        [string] $DnsName
    )

    $key = [RSA]::Create(3072)
    $request = [CertificateRequest]::new(
        "CN=$CommonName",
        $key,
        [HashAlgorithmName]::SHA256,
        [RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add(
        [X509BasicConstraintsExtension]::new($false, $false, 0, $true))
    $request.CertificateExtensions.Add(
        [X509KeyUsageExtension]::new(
            [X509KeyUsageFlags]::DigitalSignature -bor [X509KeyUsageFlags]::KeyEncipherment,
            $true))
    $enhancedKeyUsages = [OidCollection]::new()
    [void] $enhancedKeyUsages.Add($EnhancedKeyUsage)
    $request.CertificateExtensions.Add(
        [X509EnhancedKeyUsageExtension]::new($enhancedKeyUsages, $true))
    $request.CertificateExtensions.Add(
        [X509SubjectKeyIdentifierExtension]::new($request.PublicKey, $false))

    if ($DnsName) {
        $sanBuilder = [SubjectAlternativeNameBuilder]::new()
        $sanBuilder.AddDnsName($DnsName)
        $request.CertificateExtensions.Add($sanBuilder.Build())
    }

    $serial = [byte[]]::new(16)
    [RandomNumberGenerator]::Fill($serial)
    $signatureGenerator = [X509SignatureGenerator]::CreateForRSA(
        $IssuerKey,
        [RSASignaturePadding]::Pkcs1)
    $publicCertificate = $request.Create(
        $IssuerCertificate.SubjectName,
        $signatureGenerator,
        [DateTimeOffset]::UtcNow.AddMinutes(-5),
        [DateTimeOffset]::UtcNow.AddDays(30),
        $serial)
    $certificate = [RSACertificateExtensions]::CopyWithPrivateKey($publicCertificate, $key)

    [pscustomobject]@{
        Key = $key
        Certificate = $certificate
    }
}

function Write-CertificatePem {
    param([X509Certificate2] $Certificate, [string] $Path)
    [IO.File]::WriteAllText($Path, $Certificate.ExportCertificatePem(), [Text.UTF8Encoding]::new($false))
}

function Write-PrivateKeyPem {
    param([RSA] $Key, [string] $Path)
    [IO.File]::WriteAllText($Path, $Key.ExportPkcs8PrivateKeyPem(), [Text.UTF8Encoding]::new($false))
}

$serverCa = New-CertificateAuthority 'grpc-datetime-test-server-ca'
$clientCa = New-CertificateAuthority 'grpc-datetime-test-client-ca'
$untrustedClientCa = New-CertificateAuthority 'grpc-datetime-untrusted-client-ca'

$serverCertificate = New-SignedCertificate `
    -CommonName $GatewayHostName `
    -IssuerCertificate $serverCa.Certificate `
    -IssuerKey $serverCa.Key `
    -EnhancedKeyUsage ([Oid]::new('1.3.6.1.5.5.7.3.1', 'Server Authentication')) `
    -DnsName $GatewayHostName

$clientCertificate = New-SignedCertificate `
    -CommonName 'grpc-datetime-test-client' `
    -IssuerCertificate $clientCa.Certificate `
    -IssuerKey $clientCa.Key `
    -EnhancedKeyUsage ([Oid]::new('1.3.6.1.5.5.7.3.2', 'Client Authentication'))

$untrustedClientCertificate = New-SignedCertificate `
    -CommonName 'grpc-datetime-untrusted-client' `
    -IssuerCertificate $untrustedClientCa.Certificate `
    -IssuerKey $untrustedClientCa.Key `
    -EnhancedKeyUsage ([Oid]::new('1.3.6.1.5.5.7.3.2', 'Client Authentication'))

$passwordBytes = [byte[]]::new(24)
[RandomNumberGenerator]::Fill($passwordBytes)
$pfxPassword = [Convert]::ToBase64String($passwordBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')

Write-CertificatePem $serverCa.Certificate (Join-Path $OutputDirectory 'server-ca.cert.pem')
Write-CertificatePem $clientCa.Certificate (Join-Path $OutputDirectory 'client-ca.cert.pem')
Write-CertificatePem $untrustedClientCa.Certificate (Join-Path $OutputDirectory 'untrusted-client-ca.cert.pem')
Write-CertificatePem $serverCertificate.Certificate (Join-Path $OutputDirectory 'gateway-server.cert.pem')
Write-PrivateKeyPem $serverCertificate.Key (Join-Path $OutputDirectory 'gateway-server.key.pem')
Write-CertificatePem $clientCertificate.Certificate (Join-Path $OutputDirectory 'client.cert.pem')
Write-CertificatePem $untrustedClientCertificate.Certificate (Join-Path $OutputDirectory 'untrusted-client.cert.pem')
Write-PrivateKeyPem $clientCertificate.Key (Join-Path $OutputDirectory 'client.key.pem')
Write-PrivateKeyPem $untrustedClientCertificate.Key (Join-Path $OutputDirectory 'untrusted-client.key.pem')

$gatewayPfx = $serverCertificate.Certificate.Export(
    [X509ContentType]::Pkcs12,
    $pfxPassword)
[IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'gateway-server.pfx'), $gatewayPfx)
[IO.File]::WriteAllText(
    (Join-Path $OutputDirectory 'gateway-server.pfx.password.txt'),
    $pfxPassword,
    [Text.UTF8Encoding]::new($false))

$serverCa.Key.Dispose()
$clientCa.Key.Dispose()
$untrustedClientCa.Key.Dispose()
$serverCertificate.Key.Dispose()
$clientCertificate.Key.Dispose()
$untrustedClientCertificate.Key.Dispose()

[pscustomobject]@{
    GatewayHostName = $GatewayHostName
    OutputDirectory = $OutputDirectory
    ServerCaCertificate = Join-Path $OutputDirectory 'server-ca.cert.pem'
    GatewayPfx = Join-Path $OutputDirectory 'gateway-server.pfx'
    GatewayCertificate = Join-Path $OutputDirectory 'gateway-server.cert.pem'
    GatewayPrivateKey = Join-Path $OutputDirectory 'gateway-server.key.pem'
    ClientCaCertificate = Join-Path $OutputDirectory 'client-ca.cert.pem'
    ClientCertificate = Join-Path $OutputDirectory 'client.cert.pem'
    ClientPrivateKey = Join-Path $OutputDirectory 'client.key.pem'
    UntrustedClientCertificate = Join-Path $OutputDirectory 'untrusted-client.cert.pem'
    UntrustedClientPrivateKey = Join-Path $OutputDirectory 'untrusted-client.key.pem'
}
