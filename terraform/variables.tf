variable "cluster_name" {
  description = "Kind cluster name."
  type        = string
  default     = "spiffe-runtime"
}

variable "git_ref" {
  description = "Git ref Flux syncs from, e.g. refs/heads/main."
  type        = string
  default     = "refs/heads/main"
}

variable "receiver_token" {
  description = "Token for the notification-controller webhook Receiver."
  type        = string
  sensitive   = true
}

variable "spiffe_runtime_version" {
  description = "SPIFFE runtime chart version."
  type        = string
  default     = "0.0.3"
}

variable "revision" {
  description = "Bump to re-run the bootstrap Job without changing its inputs."
  type        = number
  default     = 1
}

variable "debug_on_failure" {
  description = "Relay bootstrap Job logs on failure."
  type        = bool
  default     = false
}
