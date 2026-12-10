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

- OpenBao runs from the upstream OpenBao chart in dev mode. It holds the PKI
  hierarchy and the Enterprise `spiffe-jwt` plugin.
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
| `flux` | Flux CLI; e2e and the CPAR token/OIDC flow |
| `mirror` CLI plugin (`flux mirror`) or standalone `flux-mirror` | CPAR token/OIDC flow only |
| `openssl` | generating the Receiver token |
| `git` | resolving `GIT_REF` and cloning the example |
| `make` | running the bootstrap targets |

For the CPAR token/OIDC flow, the Flux CLI plugin is used as
`flux mirror ...`; a standalone `flux-mirror` binary on `PATH` is also
accepted. The Makefile detects either form.

Optional: `gh` is only used as a fallback to obtain the GitHub token when
`GITHUB_TOKEN` and `GH_TOKEN` are unset.

You need CPAR pull access to:

- `openbao/distroless-fips/spiffe-agent`
- `openbao/distroless-fips/spiffe-plugin`
- `openbao/charts/spiffe-runtime`

## Bootstrap

Use either a Docker config file or a CPAR token:

```shell
# Option A: a dockerconfigjson with cpar.dev auth (recommended for sharing)
export CPAR_DOCKERCONFIG=/absolute/path/to/cpar-dockerconfig.json

# Option B: log in through flux-mirror
# export CPAR_TOKEN=...

# Optional when `gh auth token` is already available:
# export GITHUB_TOKEN=...

make bootstrap
```

With `CPAR_DOCKERCONFIG`, the Makefile uses the file for Docker pulls and
creates the Kubernetes pull Secrets directly; `flux-mirror` is not needed.

The Makefile creates the kind cluster, composes a local OpenBao image with the
SPIFFE JWT plugin, creates the CPAR pull Secrets and the Git credential Secret,
and runs the Terraform bootstrap. Terraform installs OpenBao, the SPIFFE runtime
chart and Flux Operator, then applies the `FluxInstance`.

The OpenBao setup Job provisions the PKI hierarchy, Kubernetes auth, the
`spiffe-jwt` plugin and the agent policy. It waits for OpenBao to become
reachable before configuring it.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="diagrams/terraform-bootstrap-dark.png">
  <img alt="Terraform bootstraps OpenBao, the SPIFFE runtime and Flux Operator" src="diagrams/terraform-bootstrap.png">
</picture>

The token/OIDC flow uses `flux-mirror.local.yaml` and `CPAR_TOKEN` locally, and
`flux-mirror.ci.yaml` with GitHub Actions OIDC in CI. CI runs `flux-mirror
login`, and the Makefile copies the resulting Docker config into
`.cpar-docker/config.json` for the image build and pull Secrets. Flux needs to
sync this private example repository, so the Makefile reads `GITHUB_TOKEN`,
`GH_TOKEN` or the `gh` CLI login and stores it in the `flux-system-auth` Secret.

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
infrastructure/openbao/    Enterprise OpenBao chart values and setup Job
infrastructure/spiffe-runtime/  SPIFFE runtime values and HelmRelease
infrastructure/envoy-gateway/   Envoy Gateway HelmRelease
infrastructure/gateway/    Gateway, routes and BackendTLSPolicies
infrastructure/zot/        Zot, its config and the object-identity RSIP
apps/                      podinfo frontend and backend
```

The OpenBao setup is intentionally disposable: dev mode keeps the example
simple. Production deployments use persistent storage, unseal and durable
OpenBao configuration.
