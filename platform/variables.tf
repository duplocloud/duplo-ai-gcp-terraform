variable "deployment" {
  description = "The deployment: name, region, the two hostnames and the GCP project ID (account_id)"
  type = object({
    name       = string
    region     = string
    host       = string
    xterm_host = string
    account_id = string
  })
}

# One object per layer: { mode, values, provides }.
#   mode     = "create" or "existing" (dns: "managed" | "certificate" | "external")
#   values   = module variables the user changed; everything else uses the module default
#   provides = identifiers of the adopted resource (adopt modes only)
variable "network" {
  description = "Network layer (module vpc)"
  type        = any

  # An adopted network names the VPC, the node subnet and the subnet's Pod range. Its Service range is optional:
  # empty or GKE_MANAGED leaves it to GKE (for a subnet with only one secondary range). Changing it later, between a
  # named range and GKE_MANAGED/empty, replaces a cluster this deployment created (GKE fixes a cluster's ranges).
  validation {
    condition = try(var.network.mode, "") == "create" || alltrue([
      for k in ["vpc_id", "subnet_id", "pods_range_name"] : try(coalesce(var.network.provides[k]), "") != ""
    ])
    error_message = "network.mode \"existing\" needs network.provides.vpc_id, subnet_id and pods_range_name (the node subnet and its Pod secondary range)."
  }

  validation {
    # A missing Pod range is reported by the validation above; this one only compares two picked ranges.
    condition = (try(var.network.mode, "") == "create" || try(coalesce(var.network.provides.pods_range_name), "") == ""
    || try(coalesce(var.network.provides.pods_range_name), "") != try(coalesce(var.network.provides.services_range_name), ""))
    error_message = "network.provides.pods_range_name and services_range_name must be two different secondary ranges of the subnet. A subnet with only one secondary range can leave the Service range to GKE: set services_range_name to \"GKE_MANAGED\" (or leave it empty)."
  }

  validation {
    condition     = try(var.network.mode, "") == "create" || can(regex("^projects/[^/]+/regions/[^/]+/subnetworks/[^/]+$", var.network.provides.subnet_id))
    error_message = "network.provides.subnet_id must be a subnet path: projects/<project>/regions/<region>/subnetworks/<name>."
  }
}

variable "cluster" {
  description = "Cluster layer (module gke)"
  type        = any

  # An adopted cluster must be on the Network layer's VPC: Filestore and the Gateway attach to that VPC. The cluster's
  # VPC is required as provides.network_id so that this can be checked.
  validation {
    condition = (try(var.cluster.mode, "") != "existing" || (
      try(coalesce(var.cluster.provides.network_id), "") != ""
      && try(var.network.mode, "") != "create"
      && try(regex("projects/.+", var.cluster.provides.network_id), var.cluster.provides.network_id) == try(regex("projects/.+", var.network.provides.vpc_id), "")
    ))
    error_message = "An adopted cluster needs cluster.provides.network_id (its VPC), and it must be the network layer's VPC: network.mode \"existing\" with network.provides.vpc_id equal to it."
  }
}

# Deprecated and ignored: DuploCloud AI on GKE uses no Cloud Storage bucket, so the buckets layer was removed. Kept
# (with a default) so callers that still send it plan unchanged.
# tflint-ignore: terraform_unused_declarations # deprecated and ignored on purpose, see above
variable "buckets" {
  description = "Deprecated, ignored: the buckets layer was removed (DuploCloud AI on GKE uses no Cloud Storage bucket)"
  type        = any
  default     = null
}

variable "dns" {
  description = "Certificate and DNS layer (module dns)"
  type        = any
}

variable "common_tags" {
  description = "Labels added to every resource (lowercase keys and values)"
  type        = map(string)
  default     = {}
}
