# Native gRPC on AKS with Application Gateway for Containers

This standalone sample deploys a .NET 8 gRPC service to Azure Kubernetes Service
(AKS) and exposes it through Application Gateway for Containers (AGC).

The client-facing HTTPS listener:

- Negotiates native gRPC over HTTP/2.
- Terminates TLS at Application Gateway for Containers.
- Requires and validates a client certificate through `FrontendTLSPolicy`.

AGC then creates a separate HTTP/2-over-TLS connection to the private
Kubernetes service. `BackendTLSPolicy` validates the certificate presented by
the ASP.NET Core/Kestrel pod.

## Architecture

```text
.NET client / grpcurl
  |  TLS + ALPN h2 + trusted client certificate
  v
Application Gateway for Containers :443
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
| `infra/aks-agc*.bicep` | AKS, ACR, networking, identities, RBAC, AGC, frontend, and association |
| `k8s/aks-agc` | Deployment, ClusterIP Service, Gateway, GRPCRoute, and TLS policies |
| `scripts/deploy-aks-agc.ps1` | End-to-end deployment and verification |
| `scripts/new-mtls-test-certificates.ps1` | POC-only test PKI generation |
| `scripts/test-aks-agc-mtls.ps1` | Trusted and rejected-client acceptance tests |

## Prerequisites

- PowerShell 7 or Windows PowerShell 5.1.
- .NET 8 SDK.
- Azure CLI authenticated to the target tenant.
- Permission to create a resource group, AKS, ACR, managed identities, role
  assignments, networking, and Application Gateway for Containers resources.
- Sufficient regional quota for the selected VM size.
- A subscription and region that support AKS and Application Gateway for
  Containers.

The deployment script installs local copies of `kubectl`, `kubelogin`, Helm,
and grpcurl under the ignored `.azure` directory when required.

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
3. Deploys the Bicep infrastructure.
4. Installs the GA ALB Controller Helm chart.
5. Builds the server image through ACR Tasks.
6. Generates 30-day self-signed test certificates.
7. Creates Kubernetes Secrets and applies the workload and Gateway API resources.
8. Waits for the workload, Gateway, route, and TLS policies.
9. Runs trusted-client and rejected-client tests.

The final output includes the assigned fully qualified HTTPS endpoint and the
local paths to the generated test client material.

## Test manually

Replace `<assigned-agc-hostname>` with the hostname returned by the deployment:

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
