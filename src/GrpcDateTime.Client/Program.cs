using Grpc.Net.Client;
using GrpcDateTime;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;

var serverAddress = args.Length > 0 ? args[0] : "http://localhost:5000";
ClientOptions options;

try
{
    options = ParseOptions(args.Skip(1).ToArray());
}
catch (ArgumentException exception)
{
    Console.Error.WriteLine(exception.Message);
    WriteUsage();
    return 2;
}

if (!Uri.TryCreate(serverAddress, UriKind.Absolute, out var serverUri) ||
    (serverUri.Scheme != Uri.UriSchemeHttp && serverUri.Scheme != Uri.UriSchemeHttps))
{
    WriteUsage();
    return 2;
}

if (options.ClientCertificatePath is null ^ options.ClientKeyPath is null)
{
    Console.Error.WriteLine("--client-cert and --client-key must be supplied together.");
    WriteUsage();
    return 2;
}

using var pemClientCertificate = options.ClientCertificatePath is null
    ? null
    : X509Certificate2.CreateFromPem(
        File.ReadAllText(options.ClientCertificatePath),
        File.ReadAllText(options.ClientKeyPath!));
using var clientCertificate = pemClientCertificate is null
    ? null
    : new X509Certificate2(
        pemClientCertificate.Export(X509ContentType.Pkcs12),
        (string?)null,
        X509KeyStorageFlags.Exportable | X509KeyStorageFlags.PersistKeySet);
using var trustedServerCa = options.CaCertificatePath is null
    ? null
    : X509Certificate2.CreateFromPem(File.ReadAllText(options.CaCertificatePath));
using var handler = new HttpClientHandler();

if (clientCertificate is not null)
{
    handler.ClientCertificates.Add(clientCertificate);
}

if (trustedServerCa is not null)
{
    handler.ServerCertificateCustomValidationCallback = (_, certificate, _, policyErrors) =>
    {
        if (certificate is null ||
            (policyErrors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0 ||
            (policyErrors & SslPolicyErrors.RemoteCertificateNotAvailable) != 0)
        {
            return false;
        }

        using var chain = new X509Chain();
        chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        chain.ChainPolicy.CustomTrustStore.Add(trustedServerCa);
        chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
        return chain.Build(certificate);
    };
}

using var channel = GrpcChannel.ForAddress(
    serverUri,
    new GrpcChannelOptions
    {
        HttpHandler = handler
    });
var client = new DateTimeService.DateTimeServiceClient(channel);

try
{
    var reply = await client.GetCurrentDateTimeAsync(new CurrentDateTimeRequest());
    Console.WriteLine($"Server UTC time: {reply.UtcIso8601}");
    Console.WriteLine($"Unix time: {reply.UnixTimeSeconds}");
    return 0;
}
catch (Exception exception)
{
    Console.Error.WriteLine($"gRPC request to {serverUri} failed: {exception.Message}");
    return 1;
}

static ClientOptions ParseOptions(string[] optionArguments)
{
    string? clientCertificatePath = null;
    string? clientKeyPath = null;
    string? caCertificatePath = null;

    for (var index = 0; index < optionArguments.Length; index += 2)
    {
        if (index + 1 >= optionArguments.Length)
        {
            throw new ArgumentException($"Missing value for {optionArguments[index]}.");
        }

        var value = Path.GetFullPath(optionArguments[index + 1]);
        switch (optionArguments[index])
        {
            case "--client-cert":
                clientCertificatePath = value;
                break;
            case "--client-key":
                clientKeyPath = value;
                break;
            case "--ca-cert":
                caCertificatePath = value;
                break;
            default:
                throw new ArgumentException($"Unknown option: {optionArguments[index]}");
        }
    }

    return new ClientOptions(clientCertificatePath, clientKeyPath, caCertificatePath);
}

static void WriteUsage()
{
    Console.Error.WriteLine(
        "Usage: GrpcDateTime.Client <http-or-https-server-address> " +
        "[--client-cert <pem>] [--client-key <pem>] [--ca-cert <pem>]");
}

internal sealed record ClientOptions(
    string? ClientCertificatePath,
    string? ClientKeyPath,
    string? CaCertificatePath);
