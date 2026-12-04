# Azure load-balancing options for native gRPC

Native gRPC requires HTTP/2 semantics. A proxy may terminate one HTTP/2/TLS
connection and create another, but it must remain gRPC-aware or preserve the
protocol without downgrading the request to HTTP/1.1.

| Option | Native gRPC | Client mTLS | Typical use |
|--------|-------------|-------------|-------------|
| Azure Load Balancer | Yes, Layer 4 pass-through | Terminate in the application or another proxy | Simple VM or AKS TCP distribution |
| Azure App Service | Yes, HTTPS endpoint with gRPC configuration | Not suitable for native-gRPC client-certificate authentication | Managed application hosting |
| Classic Application Gateway | Depends on listener/backend mode; generic TCP pass-through can preserve gRPC | Pass-through requires backend termination; test ALPN behavior carefully for TLS proxy modes | VM and mixed HTTP workloads |
| Application Gateway for Containers | Yes, using Gateway API `GRPCRoute` | Yes, using `FrontendTLSPolicy` | AKS-native managed gateway; implemented by this sample |
| Azure API Management | Yes on supported gRPC configurations and tiers | Can validate client certificates at the gateway | API governance, policies, products, and developer experience |
| Self-managed Envoy, NGINX, HAProxy, or Traefik | Yes when explicitly configured for gRPC/HTTP/2 | Flexible | Maximum control with additional operational ownership |

## HTTP/2 continuity

HTTP/2 does not have to be one end-to-end TLS session. A gateway can terminate
the client connection and open a new backend connection. Both logical legs must
support the protocol required by native gRPC:

```text
Client -- gRPC over HTTP/2 --> gateway -- gRPC over HTTP/2 --> backend
```

This does not work:

```text
Client -- gRPC over HTTP/2 --> gateway -- HTTP/1.1 --> backend
```

Layer 4 pass-through is another valid design because the load balancer does not
interpret or downgrade the gRPC stream. In that model, the backend terminates
TLS and validates the client certificate.

## Why this distribution uses Application Gateway for Containers

- It supports native gRPC routes through Kubernetes Gateway API.
- `FrontendTLSPolicy` validates client certificates.
- `BackendTLSPolicy` protects and validates the independent backend TLS session.
- The Kubernetes Service remains private.
- The controller uses workload identity instead of stored Azure credentials.
- Private ingress (preview) disables public frontend access and uses an approved
  Private Link endpoint, private DNS, and the `azure-alb-internal` gateway class.
  The included Ubuntu VM exercises this path from the same VNet.

The trade-off is an AKS and Gateway API operating model, including controller
permissions, certificate lifecycle, Kubernetes upgrades, capacity planning,
observability, and workload availability engineering.

