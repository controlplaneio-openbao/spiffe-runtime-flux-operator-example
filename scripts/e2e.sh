#!/usr/bin/env bash
# Bootstraps the example and checks the product paths this example exists to
# show: Workload API, SPIFFE mTLS, SDS and the Broker API.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-spiffe-runtime}"
KEEP_CLUSTER="${KEEP_CLUSTER:-false}"
KUBE_CONTEXT="kind-${CLUSTER_NAME}"
FLUX_NS="${FLUX_NS:-flux-system}"
SPIFFE_NS="${SPIFFE_NS:-spiffe-system}"
OPENBAO_NS="${OPENBAO_NS:-openbao}"
ZOT_NS="${ZOT_NS:-zot}"

kubectl() { command kubectl --context "${KUBE_CONTEXT}" "$@"; }
log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31mFAIL: %s\033[0m\n' "$*" >&2; exit 1; }

PIDS=()
port_forward() {
  command kubectl --context "${KUBE_CONTEXT}" -n "$1" port-forward "service/$2" "$3:$4" >/dev/null 2>&1 &
  PIDS+=("$!")
}
cleanup() {
  local code=$?
  for pid in "${PIDS[@]:-}"; do
    kill "${pid}" >/dev/null 2>&1 || true
  done
  if [ "${code}" -ne 0 ] && command kubectl config get-contexts "${KUBE_CONTEXT}" >/dev/null 2>&1; then
    log "FAILURE (exit ${code}), dumping diagnostics"
    kubectl get pods -A -o wide || true
    kubectl -n "${FLUX_NS}" get fluxinstance/flux -o yaml || true
    kubectl get kustomizations,helmreleases,ocirepositories -A || true
    kubectl -n "${FLUX_NS}" describe kustomization/zot || true
    kubectl -n "${FLUX_NS}" get resourcesetinputproviders -o yaml || true
    kubectl -n "${ZOT_NS}" describe deployment/zot || true
    kubectl -n flux-operator-bootstrap logs job/flux-operator-bootstrap --tail=200 || true
    kubectl -n "${OPENBAO_NS}" logs job/openbao-setup --tail=120 || true
    kubectl -n "${FLUX_NS}" logs deploy/flux-operator --tail=200 || true
    kubectl -n "${SPIFFE_NS}" logs ds/spiffe-runtime-agent --tail=200 || true
    kubectl -n "${SPIFFE_NS}" logs deploy/spiffe-runtime-broker --tail=200 || true
    kubectl -n "${ZOT_NS}" logs deploy/zot --tail=200 || true
  fi
  if [ "${KEEP_CLUSTER}" != "true" ]; then
    log "Destroying the cluster"
    make -C "${ROOT_DIR}" destroy >/dev/null 2>&1 || true
  fi
  exit "${code}"
}
trap cleanup EXIT

for bin in terraform kubectl docker kind curl flux flux-mirror; do
  command -v "${bin}" >/dev/null 2>&1 || fail "required tool '${bin}' not found"
done

log "Bootstrapping the example"
make -C "${ROOT_DIR}" bootstrap

log "Waiting for the FluxInstance"
kubectl -n "${FLUX_NS}" wait fluxinstance/flux --for=condition=Ready --timeout=10m

log "Waiting for the OpenBao setup Job"
kubectl -n "${OPENBAO_NS}" wait job/openbao-setup --for=condition=complete --timeout=5m

log "Waiting for the SPIFFE runtime"
kubectl -n "${SPIFFE_NS}" rollout status ds/spiffe-runtime-agent --timeout=5m
kubectl -n "${SPIFFE_NS}" rollout status deploy/spiffe-runtime-broker --timeout=5m

log "Waiting for the infrastructure and apps"
for ks in "${FLUX_NS}/flux-system" "${FLUX_NS}/openbao" "${FLUX_NS}/spiffe-runtime" "${FLUX_NS}/envoy-gateway" "${FLUX_NS}/gateway" "${FLUX_NS}/zot"; do
  ns="${ks%%/*}"
  name="${ks#*/}"
  for _ in $(seq 1 60); do
    kubectl -n "${ns}" get "kustomization/${name}" >/dev/null 2>&1 && break
    sleep 5
  done
  kubectl -n "${ns}" wait "kustomization/${name}" --for=condition=Ready --timeout=15m
done
kubectl -n "${FLUX_NS}" wait resourcesets/apps --for=condition=Ready --timeout=15m
for name in frontend backend; do
  for _ in $(seq 1 60); do
    kubectl -n "${name}" get "kustomization/${name}" >/dev/null 2>&1 && break
    sleep 5
  done
  kubectl -n "${name}" wait "kustomization/${name}" --for=condition=Ready --timeout=15m
done
kubectl wait helmreleases --all -A --for=condition=Ready --timeout=10m

log "Checking the FluxInstance reports mTLS and Broker API"
[ "$(kubectl -n "${FLUX_NS}" get fluxinstance/flux -o jsonpath='{.status.spiffe.mtls.enabled}')" = "true" ] \
  || fail "FluxInstance does not report mTLS enabled"

log "Checking the Web UI through Envoy Gateway over SPIFFE mTLS"
port_forward envoy-gateway-system envoy 8080 80
for _ in $(seq 1 30); do
  code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: flux.localhost' http://127.0.0.1:8080/ || true)"
  [ "${code}" != "000" ] && break
  sleep 1
done
[ "${code}" = "200" ] || fail "Web UI through Envoy returned ${code}"

log "Checking the frontend through Envoy and the backend chain"
code="$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: frontend.localhost' http://127.0.0.1:8080/ || true)"
[ "${code}" = "200" ] || fail "frontend through Envoy returned ${code}"
curl -fsS -H 'Host: frontend.localhost' http://127.0.0.1:8080/echo >/dev/null \
  || fail "frontend to backend over SPIFFE mTLS failed"

log "Checking anonymous Zot access is rejected"
port_forward "${ZOT_NS}" zot 5000 5000
for _ in $(seq 1 30); do
  code="$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/v2/ || true)"
  [ "${code}" != "000" ] && break
  sleep 1
done
[ "${code}" = "401" ] || fail "Zot anonymous request returned ${code}, want 401"

log "Checking Flux object identity through the Broker API"
kubectl -n "${FLUX_NS}" wait resourcesetinputprovider/zot-tags --for=condition=Ready --timeout=10m
tags="$(kubectl -n "${FLUX_NS}" get resourcesetinputprovider/zot-tags -o jsonpath='{.status.exportedInputs[*].tag}')"
[ -n "${tags}" ] || fail "zot-tags exported no tags"

log "SUCCESS: Workload API, SPIFFE mTLS, SDS and Broker API paths passed"
