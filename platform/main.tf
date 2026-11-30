locals {
  project_id = var.deployment.account_id

  create_network = var.network.mode == "create"
  create_cluster = var.cluster.mode == "create"
  create_dns     = contains(["managed", "external"], var.dns.mode)

  # Naming prefix for every created resource: <cluster_name>-<purpose>.
  cluster_name = try(var.cluster.values.cluster_name, null) != null ? var.cluster.values.cluster_name : "${var.deployment.name}-gke"

  # Each value comes from the module in create mode, otherwise from what the adopt mode provides. An adopted
  # subnet's Pod and Service ranges are the ones named in provides, never guessed from their names.
  network_id      = local.create_network ? module.vpc[0].network_id : try(var.network.provides.vpc_id, null)
  subnet_id       = local.create_network ? module.vpc[0].subnet_id : try(var.network.provides.subnet_id, null)
  pods_range_name = local.create_network ? module.vpc[0].pods_range_name : try(var.network.provides.pods_range_name, null)
  # An adopted subnet may have only one secondary range (for Pods): an empty Service range, or GKE_MANAGED (which
  # can't be a range name: those are lowercase), leaves it to GKE, which then uses its own range for Services.
  adopted_services_range = try(coalesce(var.network.provides.services_range_name), "")
  services_range_name = (local.create_network ? module.vpc[0].services_range_name
  : contains(["", "GKE_MANAGED"], local.adopted_services_range) ? null : local.adopted_services_range)

  gke_cluster_name       = local.create_cluster ? module.gke[0].cluster_name : try(var.cluster.provides.cluster_name, null)
  cluster_endpoint       = local.create_cluster ? module.gke[0].cluster_endpoint : try(var.cluster.provides.cluster_endpoint, null)
  cluster_ca_certificate = local.create_cluster ? module.gke[0].cluster_ca_certificate : try(var.cluster.provides.cluster_ca_certificate, null)
  workload_pool          = local.create_cluster ? module.gke[0].workload_pool : try(coalesce(var.cluster.provides.workload_pool), "${local.project_id}.svc.id.goog")
  node_service_account   = local.create_cluster ? module.gke[0].node_service_account : try(var.cluster.provides.node_service_account, "")

  # An adopt mode may provide every DNS value; a missing optional value falls back to the try() default.
  certificate_arn                = local.create_dns ? module.dns[0].certificate_id : try(var.dns.provides.certificate_arn, null)
  certificate_map_name           = local.create_dns ? module.dns[0].certificate_map_name : try(var.dns.provides.certificate_map_name, null)
  certificate_validation_records = local.create_dns ? module.dns[0].validation_records : try(var.dns.provides.certificate_validation_records, [])
  dns_zone_name                  = local.create_dns ? module.dns[0].dns_zone_name : try(var.dns.provides.dns_zone_name, "")
  dns_zone_project               = local.create_dns ? module.dns[0].dns_zone_project : try(var.dns.provides.dns_zone_project, local.project_id)
}

module "vpc" {
  source = "../modules/vpc"
  count  = local.create_network ? 1 : 0

  project_id               = local.project_id
  cluster_name             = local.cluster_name
  region                   = var.deployment.region
  subnet_cidr              = try(var.network.values.subnet_cidr, null)
  pods_cidr                = try(var.network.values.pods_cidr, null)
  services_cidr            = try(var.network.values.services_cidr, null)
  create_proxy_only_subnet = try(var.network.values.create_proxy_only_subnet, null)
  proxy_only_subnet_cidr   = try(var.network.values.proxy_only_subnet_cidr, null)
  nat_ip_allocation        = try(var.network.values.nat_ip_allocation, null)
  nat_static_ip_count      = try(var.network.values.nat_static_ip_count, null)

  depends_on = [google_project_service.apis]
}

module "gke" {
  source = "../modules/gke"
  count  = local.create_cluster ? 1 : 0

  project_id          = local.project_id
  region              = var.deployment.region
  cluster_name        = local.cluster_name
  network_id          = local.network_id
  subnet_id           = local.subnet_id
  pods_range_name     = local.pods_range_name
  services_range_name = local.services_range_name

  release_channel            = try(var.cluster.values.release_channel, null)
  node_machine_type          = try(var.cluster.values.node_machine_type, null)
  node_min                   = try(var.cluster.values.node_min, null)
  node_max                   = try(var.cluster.values.node_max, null)
  node_zones                 = try(var.cluster.values.node_zones, null)
  node_disk_size             = try(var.cluster.values.node_disk_size, null)
  node_disk_type             = try(var.cluster.values.node_disk_type, null)
  master_authorized_cidrs    = try(var.cluster.values.master_authorized_cidrs, null)
  enable_dns_endpoint        = try(var.cluster.values.enable_dns_endpoint, null)
  deletion_protection        = try(var.cluster.values.deletion_protection, null)
  cmek_key                   = try(var.cluster.values.cmek_key, null)
  control_plane_logs_enabled = try(var.cluster.values.control_plane_logs_enabled, null)
  additional_admin_members   = try(var.cluster.values.additional_admin_members, null)
  filestore_csi_enabled      = try(var.cluster.values.filestore_csi_enabled, null)
  # The provider's default_labels, which don't reach node VMs.
  node_labels = merge(var.common_tags, {
    "duplocloud-deployment" = var.deployment.name
    "duplocloud-managed-by" = "cloud-deployment-agent"
  })

  depends_on = [google_project_service.apis]
}

# The buckets layer is gone: DuploCloud AI on GKE never used its Cloud Storage buckets. Buckets an earlier release
# created are forgotten, not deleted: they stay in the project with their objects (delete them by hand if unneeded).
removed {
  from = module.gcs

  lifecycle {
    destroy = false
  }
}

# An adopted subnet's secondary ranges: a picked range that doesn't exist (deleted, renamed, another subnet's) would
# otherwise fail only at cluster creation. Read only when this deployment creates the cluster on the adopted subnet.
# tflint-ignore: terraform_unused_declarations # read only for its postconditions
data "google_compute_subnetwork" "adopted" {
  count     = !local.create_network && local.create_cluster ? 1 : 0
  self_link = "https://www.googleapis.com/compute/v1/${var.network.provides.subnet_id}"

  lifecycle {
    postcondition {
      condition     = contains(self.secondary_ip_range[*].range_name, local.pods_range_name)
      error_message = "The Pod range \"${local.pods_range_name}\" is not a secondary range of subnet ${var.network.provides.subnet_id} (it has: ${join(", ", self.secondary_ip_range[*].range_name)})."
    }
    postcondition {
      condition     = local.services_range_name == null || contains(self.secondary_ip_range[*].range_name, coalesce(local.services_range_name, "-"))
      error_message = "The Service range \"${coalesce(local.services_range_name, "-")}\" is not a secondary range of subnet ${var.network.provides.subnet_id} (it has: ${join(", ", self.secondary_ip_range[*].range_name)}). A subnet with only one secondary range can leave the Service range to GKE (GKE_MANAGED)."
    }
  }
}

module "dns" {
  source = "../modules/dns"
  count  = local.create_dns ? 1 : 0

  project_id         = local.project_id
  cluster_name       = local.cluster_name
  helpdesk_dns       = var.deployment.host
  helpdesk_xterm_dns = var.deployment.xterm_host
  create_dns_records = var.dns.mode == "managed"
  dns_zone_name      = try(var.dns.values.dns_zone_name, null)
  dns_project_id     = try(var.dns.values.dns_project_id, null)

  depends_on = [google_project_service.apis]
}
