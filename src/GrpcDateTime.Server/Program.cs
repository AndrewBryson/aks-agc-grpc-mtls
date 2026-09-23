using GrpcDateTime.Server.Services;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using System.Security.Cryptography.X509Certificates;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddGrpc();
var grpcHttpsPortValue = Environment.GetEnvironmentVariable("GRPC_HTTPS_PORT");
if (int.TryParse(grpcHttpsPortValue, out var grpcHttpsPort))
{
    var certificatePath = Environment.GetEnvironmentVariable("GRPC_HTTPS_CERTIFICATE_PATH")
        ?? throw new InvalidOperationException("GRPC_HTTPS_CERTIFICATE_PATH is required.");
    var privateKeyPath = Environment.GetEnvironmentVariable("GRPC_HTTPS_PRIVATE_KEY_PATH")
        ?? throw new InvalidOperationException("GRPC_HTTPS_PRIVATE_KEY_PATH is required.");
    var certificate = X509Certificate2.CreateFromPemFile(certificatePath, privateKeyPath);

    builder.WebHost.ConfigureKestrel(options =>
    {
        options.ListenAnyIP(grpcHttpsPort, listenOptions =>
        {
            listenOptions.Protocols = HttpProtocols.Http2;
            listenOptions.UseHttps(certificate);
        });
    });
}
else if (string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable("HTTP20_ONLY_PORT")))
{
    builder.WebHost.ConfigureKestrel(options =>
    {
        options.ListenAnyIP(5000, listenOptions =>
        {
            listenOptions.Protocols = HttpProtocols.Http2;
        });
    });
}

var app = builder.Build();

app.MapGrpcService<CurrentDateTimeService>();
app.MapGet("/", () => "Use a gRPC client to call datetime.DateTimeService/GetCurrentDateTime.");
app.MapGet("/health", () => Results.Ok(new { status = "healthy" }));

app.Run();
