FROM mcr.microsoft.com/dotnet/sdk:8.0 AS build
WORKDIR /src

COPY src/GrpcDateTime.Server/GrpcDateTime.Server.csproj src/GrpcDateTime.Server/
COPY protos/datetime.proto protos/
RUN dotnet restore src/GrpcDateTime.Server/GrpcDateTime.Server.csproj

COPY src/GrpcDateTime.Server/ src/GrpcDateTime.Server/
RUN dotnet publish src/GrpcDateTime.Server/GrpcDateTime.Server.csproj \
    --configuration Release \
    --no-restore \
    --output /app/publish \
    /p:UseAppHost=false

FROM mcr.microsoft.com/dotnet/aspnet:8.0 AS final
WORKDIR /app
ENV ASPNETCORE_URLS=http://+:5000 \
    DOTNET_EnableDiagnostics=0
EXPOSE 5000 5001
COPY --from=build /app/publish .
USER $APP_UID
ENTRYPOINT ["dotnet", "GrpcDateTime.Server.dll"]
