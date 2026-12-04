# Native gRPC on AKS with Application Gateway for Containers

This standalone sample deploys a .NET 8 gRPC service to Azure Kubernetes Service
(AKS) and exposes it through **private ingress** on Application Gateway for
Containers (AGC). An Ubuntu 24.04 test VM shares the gateway VNet and reaches
the frontend through an approved Azure Private Link endpoint and private DNS.

Private ingress is currently **preview**. This sample uses AGC API
`2026-03-01`, a newly created association, and ALB Controller `1.13.1`.
See Microsoft's [private ingress overview](https://learn.microsoft.com/azure/application-gateway/for-containers/private-ingress)
and [Gateway API guide](https://learn.microsoft.com/azure/application-gateway/for-containers/how-to-private-ingress-gateway-api).

The client-facing HTTPS listener:

- Negotiates native gRPC over HTTP/2.
- Terminates TLS at Application Gateway for Containers.
- Requires and validates a client certificate through `FrontendTLSPolicy`.

AGC then creates a separate HTTP/2-over-TLS connection to the private
Kubernetes service. `BackendTLSPolicy` validates the certificate presented by
the ASP.NET Core/Kestrel pod.

## Architecture

```text
Ubuntu test VM / grpcurl (same VNet)
  |  Private DNS resolves the AGC hostname to the private endpoint IP
  v
Private Link endpoint (snet-private-endpoints)
  |  TLS + ALPN h2 + trusted client certificate
  v
Application Gateway for Containers private frontend :443 (no public IP)
  |  FrontendTLSPolicy validates the client CA
  |  GRPCRoute selects the gRPC service and method
  |  New HTTP/2-over-TLS connection
  v
AKS ClusterIP Service :5001
  v
ASP.NET Core gRPC pod :5001
```

See [`docs/SOLUTION-DESIGN.html`](docs/SOLUTION-DESIGN.html) for the shareable
design summary and [`docs/LOAD-BALANCING-OPTIONS.md`](docs/LOAD-BALANCING-OPTIONS.md)
for a concise comparison with other Azure approaches.

## What is included

| Path | Purpose |
|------|---------|
| `src/GrpcDateTime.Server` | ASP.NET Core gRPC server and container definition |
| `src/GrpcDateTime.Client` | .NET test client with PEM client-certificate support |
| `protos/datetime.proto` | gRPC service contract |
| `infra/aks-agc*.bicep` | AKS, ACR, private AGC frontend/endpoint, private DNS, Ubuntu VM, NAT, identities, and RBAC |
| `k8s/aks-agc` | Deployment, ClusterIP Service, Gateway, GRPCRoute, and TLS policies |
| `scripts/deploy-aks-agc.ps1` | End-to-end deployment and verification |
| `scripts/new-mtls-test-certificates.ps1` | POC-only test PKI generation |
| `scripts/test-aks-agc-mtls.ps1` | Trusted and rejected-client acceptance tests |
| `scripts/test-aks-agc-private-ingress.ps1` | Runs private DNS and mTLS checks on the Ubuntu VM via managed Run Command |
| `scripts/test-aks-agc-private-ingress.sh` | Installs grpcurl and prepares a reusable test on the Ubuntu VM |

## Prerequisites

- PowerShell 7.4+ on Windows and OpenSSH `ssh-keygen`.
- .NET 8 SDK.
- Azure CLI authenticated to the target tenant.
- Permission to create a resource group, AKS, ACR, managed identities, role
  assignments, networking, VM Run Command, and Application Gateway for Containers resources.
- Sufficient regional quota for the AKS node and the test VM.
- A subscription and region that support AKS and Application Gateway for
  Containers.

The deployment script installs local copies of `kubectl`, `kubelogin`, and Helm
under the ignored `.azure` directory when required. Linux grpcurl is installed
on the test VM, with its archive checked against the release checksum.

By default, the script grants the signed-in user the AKS Cluster User and AKS
RBAC Cluster Admin roles on the new POC cluster. For service-principal
automation, supply the intended principal object ID through
`-DeployerObjectId`.

## Configure the deployment

The script accepts the target subscription and environment settings as
parameters. No subscription ID is embedded in this distribution.

Review these defaults before deploying:

- Region: `swedencentral`
- Resource group: `rg-grpcdt-aks`
- AKS node resource group: `rg-grpcdt-aks-nodes`
- Node size: `Standard_D2ds_v5`
- Node count: one
- VNet: `10.40.0.0/16`
- AKS subnet: `10.40.0.0/22`
- AGC association subnet: `10.40.4.0/24`
- Private endpoint subnet: `10.40.5.0/24`
- Ubuntu test VM subnet: `10.40.6.0/24`
- Test VM: Ubuntu 24.04 LTS, `Standard_B2s`, username `azureuser`
- Test VM has no public IP; its NSG denies all inbound connections
- NAT gateway and one public IP provide **outbound-only** test VM connectivity
- Gateway class: `azure-alb-internal`; frontend public access: `Disabled`
- Pod CIDR: `10.244.0.0/16`
- Service CIDR: `10.42.0.0/16`

Change the Bicep network ranges if they overlap networks to which the cluster
will be connected. Confirm regional VM and service availability before
deployment.

## Deploy

From this directory:

```powershell
.\scripts\deploy-aks-agc.ps1 `
  -SubscriptionId '<target-subscription-id>' `
  -Location 'swedencentral' `
  -EnvironmentName 'grpcdt' `
  -ResourceGroupName 'rg-grpcdt-aks' `
  -NodeResourceGroupName 'rg-grpcdt-aks-nodes'
```

For non-interactive deployment, add
`-DeployerObjectId '<principal-object-id>'`.

The script:

1. Selects the requested subscription and registers required providers.
2. Resolves the signed-in user for AKS RBAC.
3. Generates an SSH key under `.azure\test-vm-ssh` (or uses `-TestVmSshPublicKeyPath`)
   and deploys the Bicep infrastructure, including the private-only test VM.
4. Approves the private endpoint if pending, creates a private DNS zone for the
   exact frontend hostname with an apex A record, and links it to the VNet.
5. Installs ALB Controller `1.13.1` (private ingress requires `1.13+`).
6. Builds the server image through ACR Tasks.
7. Generates 30-day self-signed test certificates.
8. Creates Kubernetes Secrets and applies the workload and Gateway API resources.
9. Waits for the workload, Gateway, route (including backend references), and TLS policies.
10. Runs private DNS, trusted-client, missing-certificate, and untrusted-certificate
    checks **on the Ubuntu VM**, not on the deployment workstation.

The final output includes the assigned fully qualified HTTPS endpoint and the
private endpoint IP, test VM name, and local paths to the generated test client
material. Deployment does not delete existing resources. When replacing a
public deployment, remove it deliberately first; do not assume an incremental
deployment removes a previously created public frontend.

## Test from the Ubuntu VM

The VM has **no inbound SSH exposure**. Run the preinstalled test through Azure
Run Command from PowerShell or Azure Cloud Shell:

```powershell
az vm run-command invoke `
  --resource-group 'rg-grpcdt-aks' `
  --name 'vm-grpcdt-test' `
  --command-id RunShellScript `
  --scripts 'sudo -u azureuser /home/azureuser/grpc-test/test.sh' `
  --query 'value[].message' --output tsv
```

The test checks DNS resolves to the expected private endpoint IP, calls the RPC
with the trusted certificate, rejects missing/untrusted certificates, and
confirms a trusted call still succeeds. Azure Run Command requires management
permissions on the VM; it does not require public network access to the VM.

The test connects using the `*.alb.azure.com` hostname, which resolves through
a CNAME to the private DNS zone. The POC certificate is issued for the
`*.privatelink.alb.azure.com` hostname, so grpcurl uses that name as its TLS and
HTTP/2 authority while still validating the server certificate.

The test files are in `/home/azureuser/grpc-test` (directory mode `700`, private
keys mode `600`). The deployment transfers private keys using **protected**
managed Run Command parameters, never in the script source or output.
The short-lived test client keys remain on this POC VM for repeat testing;
restrict VM/Run Command access accordingly.

An individual Linux call, run on the VM:

```bash
cd /home/azureuser/grpc-test
grpcurl \
  -authority "$(cat tls-authority)" \
  -cacert server-ca.cert.pem \
  -cert client.cert.pem \
  -key client.key.pem \
  -import-path . -proto datetime.proto \
  -d '{}' \
  "$(cat endpoint):443" \
  datetime.DateTimeService/GetCurrentDateTime
```

## Test from another privately connected client

The Windows command below only works from a client with private connectivity
and DNS resolution to the VNet (for example via VPN). The public internet cannot
reach this frontend. Replace `<assigned-agc-hostname>` with the deployment output:

```powershell
.\.azure\tools\grpcurl\grpcurl.exe `
  -cacert .\.azure\aks-agc-certs\server-ca.cert.pem `
  -cert .\.azure\aks-agc-certs\client.cert.pem `
  -key .\.azure\aks-agc-certs\client.key.pem `
  -import-path .\protos `
  -proto datetime.proto `
  -d '{}' `
  <assigned-agc-hostname>:443 `
  datetime.DateTimeService/GetCurrentDateTime
```

Or run the complete positive and negative test set:

```powershell
.\scripts\test-aks-agc-mtls.ps1 `
  -GatewayHostName '<assigned-agc-hostname>'
```

## Important caveats

- This is a POC topology with one AKS node and one application replica. It is
  not highly available.
- Private ingress is preview and requires a newly supported association, API
  `2026-03-01` or later, and ALB Controller `1.13+`.
- Private ingress protects the **application frontend**, not the AKS management
  API or ACR, which retain their existing access configuration.
- NAT's public IP is for VM outbound traffic only, not an AGC frontend or SSH
  endpoint. The VM, NAT gateway, public IP, Private Link, and DNS incur charges.
- Frontend mTLS terminates at AGC. The backend does not receive the original
  client certificate or TLS session.
- The generated certificates are short-lived and self-signed. Use an approved
  production CA, secure key custody, automated renewal, and expiry monitoring.
- The backend certificate SAN must match the SNI and SAN configured by
  `BackendTLSPolicy`.
- The sample uses TCP readiness/liveness probes. Production services should
  consider the standard gRPC health protocol and AGC custom health probes.
- Validate streaming calls, timeouts, message limits, keepalive, connection
  draining, and retry behavior against real application traffic.
- Use multiple nodes and replicas, topology spread, disruption budgets,
  monitoring, log collection, policy enforcement, and tested rollback for
  production.
- Review every Bicep role assignment against the customer's governance and
  least-privilege requirements.

## Clean up

Deleting the application resource group removes most resources. AKS uses a
separate node resource group, so verify both groups before deleting:

```powershell
az group delete --name 'rg-grpcdt-aks' --yes --no-wait
az group delete --name 'rg-grpcdt-aks-nodes' --yes --no-wait
```

Deletion is destructive. Confirm the resolved resource-group names and contents
before running these commands.
