# ControlPlane Enterprise for SPIFFE with Flux Operator

Zero-trust GitOps with OpenBao-backed SPIFFE identities: mTLS between the Flux
controllers, Envoy Gateway, the Flux Web UI and workloads, plus Flux object
identity through the SPIFFE Broker API when Flux talks to Zot.

This is a runnable example of the ControlPlane Enterprise for SPIFFE product.
It uses the Enterprise SPIFFE runtime artifacts (agent, OpenBao plugin, Helm
chart). Everything else is upstream: OpenBao, Flux, Envoy Gateway, Zot and the
demo apps.

## What it demonstrates

- **Workload API**: Flux controllers, flux-operator, Envoy and the apps fetch
  their X.509-SVIDs from the agent over the CSI-mounted socket.
- **SPIFFE mTLS**: Flux controllers authenticate each other and the Web UI;
  Envoy authenticates to Flux and the apps; the apps authenticate each other.
- **SDS**: Envoy Gateway fetches its client SVID and the trust bundle from the
  agent's SDS endpoint.
- **Broker API**: flux-operator fetches a JWT-SVID for a
  `ResourceSetInputProvider` object and uses it to read repository tags from Zot.

## Architecture

- OpenBao runs from the upstream OpenBao chart in standalone mode with
  static auto-unseal. It holds the PKI hierarchy and the Enterprise
  `spiffe-jwt` plugin.
- The SPIFFE runtime agent runs as a DaemonSet, serves the Workload API, SDS and
  the Broker API, and signs workload SVIDs through OpenBao.
- Flux Operator and the Flux controllers run with SPIFFE mTLS enabled.
- Envoy Gateway fronts the Flux Web UI, the notification Receiver and the apps.
- Zot validates the JWT-SVID through the SPIFFE runtime OIDC discovery service.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/mtls-artifacts-dark.png">
  <img alt="Flux artifacts and events over SPIFFE mTLS" src="diagrams/mtls-artifacts.png">
</picture>

## Requirements

Install these locally:

| Binary | Used for |
|---|---|
| `docker` | building and loading the local OpenBao image |
| `kind` | creating the cluster and loading images |
| `terraform` | kind cluster and Flux bootstrap |
| `kubectl` | namespaces, pull Secrets and inspection |
| `gh` | authenticated GitHub CLI for the Flux Git sync token |
| `openssl` | generating the Receiver token |
| `git` | resolving `GIT_REF` and cloning the example |
| `make` | running the bootstrap targets |

You need CPAR pull access to:

- `openbao/distroless-fips/spiffe-agent`
- `openbao/distroless-fips/spiffe-plugin`
- `openbao/charts/spiffe-runtime`

## Bootstrap

Bootstrap with your CPAR Docker config:

```shell
export CPAR_DOCKERCONFIG=./config.json
make bootstrap
```

The Makefile uses the file for Docker pulls and creates the Kubernetes pull
Secrets directly. It reads the Flux Git sync token from your existing
authenticated `gh` CLI.

The Makefile creates the kind cluster, composes a local OpenBao image with the
SPIFFE JWT plugin, creates the CPAR pull Secrets, the Git credential Secret and
the OpenBao static auto-unseal key, and runs the Terraform bootstrap. Terraform
installs OpenBao, the SPIFFE runtime chart and Flux Operator, then applies the
`FluxInstance`.

OpenBao self-initializes declaratively from `infrastructure/openbao/config.hcl`
when it first starts, provisioning the PKI hierarchy, Kubernetes auth, the
`spiffe-jwt` plugin and the agent policy before serving requests. The root
token is revoked once initialization completes.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/terraform-bootstrap-dark.png">
  <img alt="Terraform bootstraps OpenBao, the SPIFFE runtime and Flux Operator" src="diagrams/terraform-bootstrap.png">
</picture>

CI runs `flux-mirror login` with `flux-mirror.ci.yaml` and GitHub Actions OIDC;
the Makefile copies the resulting Docker config into `.cpar-docker/config.json`
for the image build and pull Secrets. This is internal to the workflow and does
not change the local recipe.

Forward Envoy to open the example:

```shell
kubectl -n envoy-gateway-system port-forward svc/envoy 8080:80
```

- Flux Web UI: <http://flux.localhost:8080>
- Frontend app: <http://frontend.localhost:8080>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/mtls-ingress-dark.png">
  <img alt="Envoy Gateway routes HTTP to Flux and apps over SPIFFE mTLS" src="diagrams/mtls-ingress.png">
</picture>

## Object identity with Zot

`ResourceSetInputProvider/zot-tags` uses a ServiceAccount annotated with the
SPIFFE credential provider. flux-operator asks the Broker API for a JWT-SVID
whose subject is the RSIP object, then presents it to Zot with audience
`zot-registry`. Zot verifies the token against
`http://spiffe-runtime-oidc-discovery.spiffe-system.svc:8080` and allows read
access to the mirrored `stefanprodan/podinfo` repository.

```shell
kubectl -n flux-system get resourcesetinputprovider zot-tags -o yaml
```

## Apps and tenancy

Each directory under `apps/` becomes a restricted namespace. The app workloads
get their own SPIFFE identities, and Envoy calls the frontend with its stable
SPIFFE ID.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/apps-tenancy-dark.png">
  <img alt="Each app gets its own restricted namespace" src="diagrams/apps-tenancy.png">
</picture>

## Layout

```text
terraform/                 kind cluster and Flux Operator bootstrap
clusters/kind/             FluxInstance, infrastructure and apps
infrastructure/openbao/    Enterprise OpenBao chart values and declarative self-init config
infrastructure/spiffe-runtime/  SPIFFE runtime values and HelmRelease
infrastructure/envoy-gateway/   Envoy Gateway HelmRelease
infrastructure/gateway/    Gateway, routes and BackendTLSPolicies
infrastructure/zot/        Zot, its config and the object-identity RSIP
apps/                      podinfo frontend and backend
```

The OpenBao data is intentionally disposable: kind has no persistent storage
provisioner, so the example mounts an emptyDir and generates a static
auto-unseal key in a Secret. Production deployments use durable storage and an
external KMS or HSM seal; the declarative self-initialization in `config.hcl`
applies unchanged.
