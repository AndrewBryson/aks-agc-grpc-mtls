#!/usr/bin/env bash
set -euo pipefail
umask 077

# Named managed Run Command parameters arrive as environment variables.
: "${gatewayHostName:?Missing gatewayHostName}"
: "${privateEndpointIp:?Missing privateEndpointIp}"
: "${serverCa:?Missing serverCa}"
: "${clientCertificate:?Missing clientCertificate}"
: "${clientKey:?Missing protected clientKey}"
: "${untrustedCertificate:?Missing untrustedCertificate}"
: "${untrustedKey:?Missing protected untrustedKey}"
: "${proto:?Missing proto}"

directory=/home/azureuser/grpc-test
install -d -m 700 -o azureuser -g azureuser "$directory"
printf '%s' "$serverCa" | base64 --decode > "$directory/server-ca.cert.pem"
printf '%s' "$clientCertificate" | base64 --decode > "$directory/client.cert.pem"
printf '%s' "$clientKey" | base64 --decode > "$directory/client.key.pem"
printf '%s' "$untrustedCertificate" | base64 --decode > "$directory/untrusted-client.cert.pem"
printf '%s' "$untrustedKey" | base64 --decode > "$directory/untrusted-client.key.pem"
printf '%s' "$proto" | base64 --decode > "$directory/datetime.proto"

if ! command -v grpcurl >/dev/null 2>&1; then
    version=1.9.4
    archive="grpcurl_${version}_linux_x86_64.tar.gz"
    temporary_directory=$(mktemp -d)
    trap 'rm -f "$temporary_directory/$archive" "$temporary_directory/checksums.txt"; rmdir "$temporary_directory"' EXIT
    curl --fail --silent --show-error --location --retry 3 \
        "https://github.com/fullstorydev/grpcurl/releases/download/v${version}/${archive}" \
        -o "$temporary_directory/$archive"
    curl --fail --silent --show-error --location --retry 3 \
        "https://github.com/fullstorydev/grpcurl/releases/download/v${version}/grpcurl_${version}_checksums.txt" \
        -o "$temporary_directory/checksums.txt"
    (cd "$temporary_directory"; grep "  ${archive}$" checksums.txt | sha256sum --check --status)
    tar -xzf "$temporary_directory/$archive" -C /usr/local/bin grpcurl
fi

if [[ "$gatewayHostName" == *.privatelink.alb.azure.com ]]; then
    clientHostName="${gatewayHostName%.privatelink.alb.azure.com}.alb.azure.com"
else
    clientHostName="$gatewayHostName"
fi
printf '%s\n' "$clientHostName" > "$directory/endpoint"
printf '%s\n' "$gatewayHostName" > "$directory/tls-authority"
printf '%s\n' "$privateEndpointIp" > "$directory/private-ip"
cat > "$directory/test.sh" <<'TEST'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
host=$(cat endpoint)
tls_authority=$(cat tls-authority)
expected_ip=$(cat private-ip)
resolved_ips=$(getent ahostsv4 "$host" | awk '{print $1}' | sort -u)
if [[ "$resolved_ips" != "$expected_ip" ]]; then
    echo "DNS mismatch: expected $expected_ip, got $resolved_ips" >&2
    exit 1
fi
echo "Private DNS: $host -> $resolved_ips"
echo "TLS authority: $tls_authority"
common=(-authority "$tls_authority" -connect-timeout 10 -max-time 30 -cacert server-ca.cert.pem
    -import-path . -proto datetime.proto -d '{}' "$host:443"
    datetime.DateTimeService/GetCurrentDateTime)
echo 'Trusted client:'
response=$(grpcurl -cert client.cert.pem -key client.key.pem "${common[@]}")
echo "$response"
printf '%s' "$response" | grep -q '"utcIso8601"'
printf '%s' "$response" | grep -q '"unixTimeSeconds"'
echo 'Missing client certificate:'
if grpcurl "${common[@]}" > missing-client.log 2>&1; then
    echo 'ERROR: client without a certificate was accepted' >&2
    exit 1
fi
cat missing-client.log
echo 'Untrusted client certificate:'
if grpcurl -cert untrusted-client.cert.pem -key untrusted-client.key.pem \
    "${common[@]}" > untrusted-client.log 2>&1; then
    echo 'ERROR: untrusted certificate was accepted' >&2
    exit 1
fi
cat untrusted-client.log
# Confirm the two rejections were not caused by a general service outage.
grpcurl -cert client.cert.pem -key client.key.pem "${common[@]}"
echo 'All private-ingress mTLS tests passed.'
TEST
chmod 700 "$directory/test.sh"
chown -R azureuser:azureuser "$directory"
runuser -u azureuser -- "$directory/test.sh"
