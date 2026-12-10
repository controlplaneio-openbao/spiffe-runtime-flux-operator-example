module "flux_operator_bootstrap" {
  # The Terraform Registry is returning 502 for this module; pin the released
  # tag directly until the registry recovers.
  source     = "git::https://github.com/controlplaneio-fluxcd/terraform-kubernetes-flux-operator-bootstrap.git?ref=v0.11.0"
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
      # The setup Job waits for OpenBao, then provisions PKI, auth, and the
      # spiffe-jwt plugin. It runs alongside the chart installs.
      yamls = [file("${path.root}/../infrastructure/openbao/setup.yaml")]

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
      version     = "0.62.0"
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
