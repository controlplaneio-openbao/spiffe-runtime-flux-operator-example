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
STATUS_PID=""

# Print compact, live cluster state while the script waits. GitHub streams
# step output, so this is the fastest way to see which object is stuck.
status_loop() {
  while :; do
    sleep 20
    echo
    echo "[status $(date -u +%H:%M:%S)] not-ready pods"
    kubectl get pods -A --no-headers 2>/dev/null \
      | awk '$4 != "Running" && $4 != "Completed"' | head -20 || true
    echo "[status $(date -u +%H:%M:%S)] pending pod scheduling reasons"
    kubectl get pods -A --field-selector=status.phase=Pending --no-headers 2>/dev/null \
      -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,REASON:.status.conditions[?(@.type=="PodScheduled")].reason,MESSAGE:.status.conditions[?(@.type=="PodScheduled")].message' \
      | head -10 || true
    kubectl get events -A --field-selector=reason=FailedScheduling --sort-by=.lastTimestamp 2>/dev/null \
      | tail -5 || true
    echo "[status $(date -u +%H:%M:%S)] not-ready Flux objects"
    kubectl get kustomizations -A --no-headers \
      -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,REASON:.status.conditions[?(@.type=="Ready")].reason,MESSAGE:.status.conditions[?(@.type=="Ready")].message' 2>/dev/null \
      | awk '$3 != "True"' | head -20 || true
    kubectl get helmreleases -A --no-headers \
      -o custom-columns='NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,REASON:.status.conditions[?(@.type=="Ready")].reason,MESSAGE:.status.conditions[?(@.type=="Ready")].message' 2>/dev/null \
      | awk '$3 != "True"' | head -20 || true
    kubectl get resourcesets,resourcesetinputproviders -A --no-headers \
      -o custom-columns='KIND:.kind,NS:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,REASON:.status.conditions[?(@.type=="Ready")].reason,MESSAGE:.status.conditions[?(@.type=="Ready")].message' 2>/dev/null \
      | awk '$4 != "True"' | head -20 || true
  done
}

# wait_condition prints the Ready (or Complete) condition whenever it changes,
# so a slow or stuck object explains itself before the timeout.
wait_condition() {
  local kind="$1" name="$2" ns="$3" type="$4" timeout="${5:-300}"
  local start=$SECONDS summary last="" status reason message failed
  while :; do
    summary="$(kubectl -n "$ns" get "$kind" "$name" \
      -o jsonpath="{.status.conditions[?(@.type=='$type')].status}|{.status.conditions[?(@.type=='$type')].reason}|{.status.conditions[?(@.type=='$type')].message}" 2>/dev/null || true)"
    status="${summary%%|*}"
    summary="${summary#*|}"
    reason="${summary%%|*}"
    message="${summary#*|}"
    if [ "$status" = "True" ]; then
      return 0
    fi
    if [ "$type" = "Complete" ]; then
      failed="$(kubectl -n "$ns" get "$kind" "$name" \
        -o jsonpath='{.status.conditions[?(@.type=="Failed")].status}' 2>/dev/null || true)"
      if [ "$failed" = "True" ]; then
        echo "  ${kind}/${name} failed" >&2
        return 1
      fi
    fi
    if [ "${summary}|$status" != "$last" ]; then
      echo "  ${kind}/${name}: status=${status:-unknown} reason=${reason:-unknown} ${message}"
      last="${summary}|$status"
    fi
    if [ $((SECONDS - start)) -ge "$timeout" ]; then
      echo "  timeout: ${kind}/${name} after ${timeout}s" >&2
      return 1
    fi
    sleep 5
  done
}

port_forward() {
  command kubectl --context "${KUBE_CONTEXT}" -n "$1" port-forward "service/$2" "$3:$4" >/dev/null 2>&1 &
  PIDS+=("$!")
}
cleanup() {
  local code=$?
  if [ -n "${STATUS_PID}" ]; then
    kill "${STATUS_PID}" >/dev/null 2>&1 || true
  fi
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
    for pod in $(kubectl get pods -A --field-selector=status.phase=Pending -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'); do
      ns="${pod%%/*}"; name="${pod#*/}"
      kubectl -n "${ns}" describe pod "${name}" || true
    done
    kubectl -n envoy-gateway-system get deployment -o yaml || true
    kubectl get events -A --sort-by=.lastTimestamp | tail -60 || true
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

for bin in terraform kubectl docker kind curl flux; do
  command -v "${bin}" >/dev/null 2>&1 || fail "required tool '${bin}' not found"
done
if [ -z "${CPAR_DOCKERCONFIG:-}" ] && ! command -v flux-mirror >/dev/null 2>&1 && ! flux mirror version >/dev/null 2>&1; then
  fail "flux-mirror or the Flux CLI mirror plugin (flux mirror) is required"
fi

log "Bootstrapping the example"
timeout 12m make -C "${ROOT_DIR}" bootstrap

status_loop &
STATUS_PID=$!

log "Waiting for the FluxInstance"
wait_condition fluxinstance flux "${FLUX_NS}" Ready 600

log "Waiting for the OpenBao setup Job"
wait_condition job openbao-setup "${OPENBAO_NS}" Complete 300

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
  wait_condition kustomization "${name}" "${ns}" Ready 600
done
wait_condition resourceset apps "${FLUX_NS}" Ready 600
for name in frontend backend; do
  for _ in $(seq 1 60); do
    kubectl -n "${name}" get "kustomization/${name}" >/dev/null 2>&1 && break
    sleep 5
  done
  wait_condition kustomization "${name}" "${name}" Ready 600
done
for entry in $(kubectl get helmreleases -A -o jsonpath='{range .items[*]}{.metadata.namespace}/{.metadata.name}{"\n"}{end}'); do
  wait_condition helmrelease "${entry#*/}" "${entry%%/*}" Ready 300
done

log "Checking the FluxInstance reports mTLS and Broker API"
[ "$(kubectl -n "${FLUX_NS}" get fluxinstance/flux -o jsonpath='{.status.spiffe.mtls.enabled}')" = "true" ] \
  || fail "FluxInstance does not report mTLS enabled"

log "Waiting for the Envoy proxy"
kubectl -n envoy-gateway-system wait --for=condition=available deployment \
  -l app.kubernetes.io/name=envoy --timeout=5m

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
wait_condition resourcesetinputprovider zot-tags "${FLUX_NS}" Ready 600
tags="$(kubectl -n "${FLUX_NS}" get resourcesetinputprovider/zot-tags -o jsonpath='{.status.exportedInputs[*].tag}')"
[ -n "${tags}" ] || fail "zot-tags exported no tags"

log "SUCCESS: Workload API, SPIFFE mTLS, SDS and Broker API paths passed"
