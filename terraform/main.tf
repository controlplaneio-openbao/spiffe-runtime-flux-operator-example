module "flux_operator_bootstrap" {
  source     = "controlplaneio-fluxcd/flux-operator-bootstrap/kubernetes"
  version    = "0.11.0"
  depends_on = [kind_cluster.this]

  bootstrap_namespace        = "flux-operator-bootstrap"
  create_bootstrap_namespace = false
  revision                   = var.revision
  debug_on_failure           = var.debug_on_failure

  job = {
    registry_credentials_secret = {
      name = "cpar-pull"
    }
  }

  gitops_resources = {
    instance_yaml = file("${path.root}/../clusters/kind/flux-system/flux-instance.yaml")

    prerequisites = {
      # OpenBao self-initializes from this ConfigMap on startup, provisioning
      # PKI, auth, and the spiffe-jwt plugin before serving requests.
      yamls = [
        yamlencode({
          apiVersion = "v1"
          kind       = "ConfigMap"
          metadata = {
            name      = "openbao-declarative-config"
            namespace = "openbao"
          }
          data = {
            "config.hcl" = file("${path.root}/../infrastructure/openbao/config.hcl")
          }
        })
      ]

      charts = [
        {
          name             = "openbao"
          repository       = "ghcr.io/openbao/charts/openbao"
          version          = "0.30.8"
          namespace        = "openbao"
          create_namespace = false
          values_yaml      = file("${path.root}/../infrastructure/openbao/values.yaml")
          flux_adoption_check = {
            resource  = "statefulsets"
            api_group = "apps"
            name      = "openbao"
            namespace = "openbao"
          }
        },
        {
          name             = "spiffe-runtime"
          repository       = "cpar.dev/openbao/charts/spiffe-runtime"
          version          = var.spiffe_runtime_version
          namespace        = "spiffe-system"
          create_namespace = false
          values_yaml      = file("${path.root}/../infrastructure/spiffe-runtime/values.yaml")
          flux_adoption_check = {
            resource  = "daemonsets"
            api_group = "apps"
            name      = "spiffe-runtime-agent"
            namespace = "spiffe-system"
          }
        },
      ]
    }

    operator_chart = {
      version     = "0.x"
      values_yaml = file("${path.root}/../clusters/kind/flux-system/flux-operator-values.yaml")
    }
  }

  managed_resources = {
    secrets_yaml = <<-YAML
      apiVersion: v1
      kind: Secret
      metadata:
        name: receiver-token
      type: Opaque
      stringData:
        token: '${replace(var.receiver_token, "'", "''")}'
    YAML
    runtime_info = {
      labels = {
        "reconcile.fluxcd.io/watch" = "Enabled"
      }
      data = {
        git_ref = var.git_ref
      }
    }
  }
}
