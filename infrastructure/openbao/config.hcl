# Declarative self-initialization, applied once on first startup with empty
# storage. Production-mode self-init requires an auto-unseal seal; this
# example uses the built-in static seal and a key injected from a Secret.
plugin_directory = "/openbao/plugins"

plugin "secret" "openbao-spiffe-jwt" {
  command = "openbao-spiffe-jwt"
  version = "v0.0.3"
}

seal "static" {
  current_key_id = "example"
  current_key    = "env://OPENBAO_UNSEAL_KEY"
}

initialize "setup" {
  request "mount-pki-root" {
    operation = "update"
    path      = "sys/mounts/pki-svid"
    data = {
      type = "pki"
    }
  }

  request "tune-pki-root" {
    operation = "update"
    path      = "sys/mounts/pki-svid/tune"
    data = {
      max_lease_ttl = 315360000 # 87600h
    }
  }

  request "generate-root" {
    operation = "update"
    path      = "pki-svid/root/generate/internal"
    data = {
      common_name = "example.org"
      ttl         = "87600h"
      key_type    = "ec"
      key_bits    = 256
    }
  }

  request "mount-pki-int" {
    operation = "update"
    path      = "sys/mounts/pki-int"
    data = {
      type = "pki"
    }
  }

  request "tune-pki-int" {
    operation = "update"
    path      = "sys/mounts/pki-int/tune"
    data = {
      max_lease_ttl = 157680000 # 43800h
    }
  }

  request "generate-intermediate-csr" {
    operation = "update"
    path      = "pki-int/intermediate/generate/internal"
    data = {
      common_name = "example.org intermediate"
      key_type    = "ec"
      key_bits    = 256
    }
  }

  request "sign-intermediate" {
    operation = "update"
    path      = "pki-svid/root/sign-intermediate"
    data = {
      csr = {
        eval_source     = "response"
        eval_type       = "string"
        initialize_name = "setup"
        response_name   = "generate-intermediate-csr"
        field_selector  = ["data", "csr"]
      }
      format = "pem_bundle"
      ttl    = "43800h"
    }
  }

  request "set-signed-intermediate" {
    operation = "update"
    path      = "pki-int/intermediate/set-signed"
    data = {
      certificate = {
        eval_source     = "response"
        eval_type       = "string"
        initialize_name = "setup"
        response_name   = "sign-intermediate"
        field_selector  = ["data", "certificate"]
      }
    }
  }

  request "write-workload-role" {
    operation = "update"
    path      = "pki-int/roles/workload"
    data = {
      allowed_uri_sans  = "spiffe://example.org/ns/*,spiffe://example.org/broker-endpoint"
      allow_any_name    = true
      enforce_hostnames = false
      require_cn        = false
      key_type          = "ec"
      key_bits          = 256
      no_store          = true
      ttl               = "1h"
      max_ttl           = "24h"
    }
  }

  request "mount-spiffe-jwt" {
    operation = "update"
    path      = "sys/mounts/spiffe-jwt"
    data = {
      type = "openbao-spiffe-jwt"
    }
  }

  request "configure-spiffe-jwt" {
    operation = "update"
    path      = "spiffe-jwt/config"
    data = {
      trust_domain        = "example.org"
      max_ttl             = "10m"
      issuer              = "http://spiffe-runtime-oidc-discovery.spiffe-system.svc:8080"
      allowed_sub_ceiling = "spiffe://example.org/ns/*"
    }
  }

  request "write-spiffe-jwt-agent-role" {
    operation = "update"
    path      = "spiffe-jwt/roles/agent"
    data = {
      allowed_sub       = "spiffe://example.org/ns/*"
      allowed_audiences = "*"
      ttl               = "5m"
      max_ttl           = "10m"
    }
  }

  request "write-agent-policy" {
    operation = "update"
    path      = "sys/policies/acl/agent"
    data = {
      policy = <<-POLICY
        path "pki-int/sign/workload" { capabilities = ["create", "update"] }
        path "pki-svid/ca_chain" { capabilities = ["read"] }
        path "spiffe-jwt/issue/agent" { capabilities = ["create", "update"] }
        path "spiffe-jwt/jwks" { capabilities = ["read"] }
        POLICY
    }
  }

  request "enable-kubernetes-auth" {
    operation = "update"
    path      = "sys/auth/kubernetes"
    data = {
      type = "kubernetes"
    }
  }

  request "configure-kubernetes-auth" {
    operation = "update"
    path      = "auth/kubernetes/config"
    data = {
      kubernetes_host = "https://kubernetes.default.svc"
      kubernetes_ca_cert = {
        eval_source = "file"
        eval_type   = "string"
        path        = "/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
      }
    }
  }

  request "write-kubernetes-auth-agent-role" {
    operation = "update"
    path      = "auth/kubernetes/role/agent"
    data = {
      bound_service_account_names      = "spiffe-runtime-agent"
      bound_service_account_namespaces = "spiffe-system"
      token_policies                   = "agent"
      ttl                              = "1h"
    }
  }
}
