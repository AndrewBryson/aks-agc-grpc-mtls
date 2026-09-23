using Grpc.Core;

namespace GrpcDateTime.Server.Services;

public sealed class CurrentDateTimeService : DateTimeService.DateTimeServiceBase
{
    public override Task<CurrentDateTimeReply> GetCurrentDateTime(
        CurrentDateTimeRequest request,
        ServerCallContext context)
    {
        var now = DateTimeOffset.UtcNow;

        return Task.FromResult(new CurrentDateTimeReply
        {
            UtcIso8601 = now.ToString("O"),
            UnixTimeSeconds = now.ToUnixTimeSeconds()
        });
    }
}
