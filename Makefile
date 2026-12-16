SHELL := /bin/bash -o pipefail

CLUSTER_NAME ?= spiffe-runtime
SPIFFE_NS ?= spiffe-system
OPENBAO_NS ?= openbao
FLUX_NS ?= flux-system
TRUST_DOMAIN ?= example.org
SPIFFE_RUNTIME_VERSION ?= 0.0.3
FLUX_MIRROR_CONFIG ?= flux-mirror.ci.yaml
# Optional path to a Docker config.json containing cpar.dev credentials. When
# set, it replaces the local flux-mirror login for pull access.
CPAR_DOCKERCONFIG ?=
CPAR_DOCKER_CONFIG_DIR ?= $(CURDIR)/.cpar-docker
CPAR_DOCKER_ENV := DOCKER_CONFIG="$(CPAR_DOCKER_CONFIG_DIR)"
# Use the standalone binary when present, otherwise the Flux CLI plugin
# installed as `flux mirror`.
FLUX_MIRROR ?= $(shell if command -v flux-mirror >/dev/null 2>&1; then printf '%s' 'flux-mirror'; elif flux mirror version >/dev/null 2>&1; then printf '%s' 'flux mirror'; else printf '%s' 'flux-mirror'; fi)
RECEIVER_TOKEN ?= $(shell openssl rand -hex 16)
GIT_REF ?= refs/heads/$(shell git branch --show-current)
# Token used by Flux to clone this private example repository. In CI this is
# the workflow GITHUB_TOKEN; locally it falls back to the gh CLI login.
GIT_TOKEN ?= $(shell if [ -n "$${GITHUB_TOKEN:-}" ]; then printf '%s' "$$GITHUB_TOKEN"; elif [ -n "$${GH_TOKEN:-}" ]; then printf '%s' "$$GH_TOKEN"; else gh auth token 2>/dev/null; fi)
export GIT_TOKEN

OPENBAO_IMAGE ?= ghcr.io/openbao/openbao:2.7.3
SPIFFE_PLUGIN_IMAGE ?= cpar.dev/openbao/distroless-fips/spiffe-plugin:v0.0.3
OPENBAO_COMPOSED_IMAGE ?= localhost/openbao-spiffe-runtime:dev

export TF_VAR_cluster_name := $(CLUSTER_NAME)
export TF_VAR_git_ref := $(GIT_REF)
export TF_VAR_receiver_token := $(RECEIVER_TOKEN)

.PHONY: bootstrap
bootstrap: kind cpar-login openbao-image cpar-secrets apply

.PHONY: terraform-init
terraform-init:
	@for i in 1 2 3; do \
		terraform -chdir=terraform init -input=false && exit 0; \
		echo "Terraform init failed; retrying ($$i/3)" >&2; \
		sleep 15; \
	done; \
	exit 1

.PHONY: kind
kind: terraform-init
	terraform -chdir=terraform apply -input=false -auto-approve -target=kind_cluster.this

.PHONY: flux-mirror-check
flux-mirror-check:
	@if [ -n "$(CPAR_DOCKERCONFIG)" ]; then exit 0; fi; \
	command -v flux-mirror >/dev/null 2>&1 || flux mirror version >/dev/null 2>&1 || { \
		echo "flux-mirror or the Flux CLI mirror plugin (flux mirror) is required" >&2; \
		exit 1; \
	}

.PHONY: cpar-login
cpar-login: flux-mirror-check
	@mkdir -p "$(CPAR_DOCKER_CONFIG_DIR)"; \
	if [ -n "$(CPAR_DOCKERCONFIG)" ]; then \
		test -r "$(CPAR_DOCKERCONFIG)" || { echo "CPAR_DOCKERCONFIG is not readable: $(CPAR_DOCKERCONFIG)" >&2; exit 1; }; \
		cp "$(CPAR_DOCKERCONFIG)" "$(CPAR_DOCKER_CONFIG_DIR)/config.json"; \
	else \
		$(FLUX_MIRROR) login -f $(FLUX_MIRROR_CONFIG) --plaintext; \
		login_config="$${DOCKER_CONFIG:-$$HOME/.docker}/config.json"; \
		test -r "$$login_config" || { echo "flux-mirror login did not create $$login_config" >&2; exit 1; }; \
		cp "$$login_config" "$(CPAR_DOCKER_CONFIG_DIR)/config.json"; \
	fi; \
	chmod 700 "$(CPAR_DOCKER_CONFIG_DIR)"; \
	chmod 600 "$(CPAR_DOCKER_CONFIG_DIR)/config.json"

.PHONY: openbao-image
openbao-image:
	$(CPAR_DOCKER_ENV) docker build \
		--build-arg OPENBAO_IMAGE=$(OPENBAO_IMAGE) \
		--build-arg SPIFFE_PLUGIN_IMAGE=$(SPIFFE_PLUGIN_IMAGE) \
		-t $(OPENBAO_COMPOSED_IMAGE) \
		-f infrastructure/openbao/Dockerfile infrastructure/openbao
	kind load docker-image $(OPENBAO_COMPOSED_IMAGE) --name $(CLUSTER_NAME)

.PHONY: cpar-secrets
cpar-secrets: flux-mirror-check
	kubectl create namespace $(OPENBAO_NS) --dry-run=client -o yaml | kubectl apply -f - >/dev/null
	kubectl create namespace $(SPIFFE_NS) --dry-run=client -o yaml | kubectl apply -f - >/dev/null
	kubectl create namespace $(FLUX_NS) --dry-run=client -o yaml | kubectl apply -f - >/dev/null
	kubectl create namespace flux-operator-bootstrap --dry-run=client -o yaml | kubectl apply -f - >/dev/null
	@test -n "$${GIT_TOKEN}" || { echo "GIT_TOKEN, GITHUB_TOKEN or GH_TOKEN is required to sync this private repository" >&2; exit 1; }
	@kubectl -n $(FLUX_NS) create secret generic flux-system-auth \
		--from-literal=username=x-access-token \
		--from-literal=password="$${GIT_TOKEN}" \
		--dry-run=client -o yaml | kubectl apply -f - >/dev/null
	@if ! kubectl -n $(OPENBAO_NS) get secret openbao-unseal >/dev/null 2>&1; then \
		kubectl -n $(OPENBAO_NS) create secret generic openbao-unseal \
			--from-literal=key="$$(openssl rand -hex 32)" >/dev/null; \
	fi
	@test -r "$(CPAR_DOCKER_CONFIG_DIR)/config.json" || { echo "run make cpar-login first" >&2; exit 1; }
	@for ns in $(OPENBAO_NS) $(SPIFFE_NS) flux-operator-bootstrap; do \
		kubectl -n "$$ns" create secret generic cpar-pull \
			--type=kubernetes.io/dockerconfigjson \
			--from-file=.dockerconfigjson="$(CPAR_DOCKER_CONFIG_DIR)/config.json" \
			--dry-run=client -o yaml | kubectl apply -f - >/dev/null; \
	done

.PHONY: apply
apply: terraform-init
	terraform -chdir=terraform apply -input=false -auto-approve

.PHONY: e2e
e2e:
	bash ./scripts/e2e.sh

.PHONY: destroy
destroy:
	terraform -chdir=terraform destroy -input=false -auto-approve

.PHONY: fmt
fmt:
	terraform -chdir=terraform fmt
