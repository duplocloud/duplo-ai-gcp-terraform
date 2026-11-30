mock_provider "google" {
  mock_data "google_compute_zones" {
    defaults = { names = ["us-central1-a", "us-central1-b", "us-central1-c"] }
  }
  mock_resource "google_compute_network" {
    defaults = { id = "projects/acme-prod/global/networks/hd-vpc" }
  }
  mock_resource "google_compute_subnetwork" {
    defaults = { id = "projects/acme-prod/regions/us-central1/subnetworks/hd-vpc-nodes-usc1" }
  }
  # An adopted subnet (data.google_compute_subnetwork.adopted) with the two ranges the existing_network runs pick.
  mock_data "google_compute_subnetwork" {
    defaults = {
      secondary_ip_range = [
        { range_name = "gke-pods", ip_cidr_range = "10.4.0.0/14", reserved_internal_range = "" },
        { range_name = "gke-services", ip_cidr_range = "10.8.0.0/20", reserved_internal_range = "" },
      ]
    }
  }
}

override_module {
  target = module.gke
  outputs = {
    cluster_name           = "hd-gke"
    cluster_endpoint       = "203.0.113.10"
    cluster_ca_certificate = "Q0E="
    workload_pool          = "acme-prod.svc.id.goog"
    node_service_account   = "hd-gke-node@acme-prod.iam.gserviceaccount.com"
  }
}

override_resource {
  target = module.dns[0].google_certificate_manager_dns_authorization.this
  values = {
    dns_resource_record = [{ name = "_acme-challenge.helpdesk.example.com.", type = "CNAME", data = "abc.authorize.certificatemanager.goog." }]
  }
}

variables {
  deployment = {
    name       = "hd"
    region     = "us-central1"
    host       = "helpdesk.example.com"
    xterm_host = "helpdesk-xterm.example.com"
    account_id = "acme-prod"
  }
  network = { mode = "create", values = {}, provides = {} }
  cluster = { mode = "create", values = {}, provides = {} }
  dns     = { mode = "managed", values = { dns_zone_name = "example-com" }, provides = {} }
}

run "greenfield" {
  command = apply

  assert {
    condition     = length(module.vpc) == 1 && length(module.gke) == 1 && length(module.dns) == 1
    error_message = "Every layer is created in greenfield."
  }
  assert {
    condition     = output.bucket_name == null && output.bucket_arn == null && output.userdata_bucket_name == null
    error_message = "The buckets layer is gone; its outputs stay, always null."
  }
  assert {
    condition     = output.cluster_name == "hd-gke" && output.workload_pool == "acme-prod.svc.id.goog"
    error_message = "Cluster outputs come from the gke module."
  }
  assert {
    condition     = output.pods_range_name == "hd-gke-pods" && output.subnet_id == "projects/acme-prod/regions/us-central1/subnetworks/hd-vpc-nodes-usc1"
    error_message = "Network outputs come from the vpc module."
  }
  assert {
    condition     = output.dns_mode == "managed" && output.dns_zone_name == "example-com" && length(module.dns[0].validation_records) == 2
    error_message = "Managed DNS writes validation records into the zone."
  }
}

run "names_follow_the_aws_convention" {
  command = apply

  assert {
    condition = alltrue([
      output.name_prefix == "hd-gke",
      module.vpc[0].network_name == "hd-gke-vpc",
      module.vpc[0].services_range_name == "hd-gke-services",
      module.dns[0].certificate_map_name == "hd-gke-certmap",
    ])
    error_message = "Resources are named <cluster_name>-<purpose>."
  }
}

run "long_names_stay_within_gcp_limits" {
  command = apply

  variables {
    deployment = {
      name       = "a-very-long-deployment-name-32ch"
      region     = "us-central1"
      host       = "helpdesk.example.com"
      xterm_host = "helpdesk-xterm.example.com"
      account_id = "a-thirty-character-project-id"
    }
  }

  assert {
    condition = alltrue([
      length(module.vpc[0].network_name) <= 63,
      length(module.dns[0].certificate_map_name) <= 63,
    ])
    error_message = "Names over a GCP limit are shortened with a hash, never over the limit."
  }
}

run "existing_network" {
  command = apply

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "gke-services"
      }
    }
  }

  assert {
    condition     = length(module.vpc) == 0 && output.vpc_id == "projects/acme-prod/global/networks/corp"
    error_message = "An adopted network creates nothing and passes through."
  }
  assert {
    condition     = output.pods_range_name == "gke-pods" && output.services_range_name == "gke-services"
    error_message = "The adopted subnet's Pod and Service ranges are the ones picked, not guessed from their names."
  }
}

run "existing_network_requires_picked_ranges" {
  command = plan

  variables {
    network = {
      mode     = "existing"
      values   = {}
      provides = { vpc_id = "projects/acme-prod/global/networks/corp", subnet_id = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1" }
    }
  }

  expect_failures = [var.network]
}

run "existing_network_with_one_range_leaves_services_to_gke" {
  command = apply

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "GKE_MANAGED"
      }
    }
  }

  # a subnet with a single secondary (alias IP) range
  override_data {
    target = data.google_compute_subnetwork.adopted[0]
    values = { secondary_ip_range = [{ range_name = "gke-pods", ip_cidr_range = "172.16.0.0/12", reserved_internal_range = "" }] }
  }

  assert {
    condition     = output.pods_range_name == "gke-pods" && output.services_range_name == null
    error_message = "GKE_MANAGED leaves the Service range to GKE (no services_secondary_range_name)."
  }
}

run "existing_network_without_a_service_range_leaves_it_to_gke" {
  command = apply

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = null
      }
    }
  }

  assert {
    condition     = output.services_range_name == null
    error_message = "An empty or null Service range is GKE-managed too."
  }
}

run "existing_network_rejects_a_pod_range_the_subnet_does_not_have" {
  command = plan

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gone-pods"
        services_range_name = "gke-services"
      }
    }
  }

  expect_failures = [data.google_compute_subnetwork.adopted]
}

run "existing_network_rejects_a_range_the_subnet_does_not_have" {
  command = plan

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "gone-services"
      }
    }
  }

  expect_failures = [data.google_compute_subnetwork.adopted]
}

run "existing_network_rejects_one_range_for_both" {
  command = plan

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "gke-pods"
      }
    }
  }

  expect_failures = [var.network]
}

run "existing_network_rejects_a_bad_subnet" {
  command = plan

  variables {
    network = {
      mode     = "existing"
      values   = {}
      provides = { vpc_id = "projects/acme-prod/global/networks/corp", subnet_id = "corp-usc1", pods_range_name = "p", services_range_name = "s" }
    }
  }

  expect_failures = [var.network]
}

run "existing_cluster" {
  command = apply

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "gke-services"
      }
    }
    cluster = {
      mode   = "existing"
      values = {}
      provides = {
        cluster_name           = "corp-gke"
        cluster_endpoint       = "198.51.100.7"
        cluster_ca_certificate = "Q0E="
        workload_pool          = "acme-prod.svc.id.goog"
        network_id             = "https://www.googleapis.com/compute/v1/projects/acme-prod/global/networks/corp"
      }
    }
  }

  assert {
    condition     = length(module.gke) == 0 && output.cluster_name == "corp-gke" && output.cluster_endpoint == "198.51.100.7"
    error_message = "An adopted cluster creates nothing and passes through."
  }
}

run "existing_cluster_rejects_another_vpc" {
  command = plan

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "gke-services"
      }
    }
    cluster = {
      mode     = "existing"
      values   = {}
      provides = { cluster_name = "other-gke", cluster_endpoint = "198.51.100.8", cluster_ca_certificate = "Q0E=", network_id = "projects/acme-prod/global/networks/other" }
    }
  }

  expect_failures = [var.cluster]
}

run "existing_cluster_rejects_a_new_vpc" {
  command = plan

  variables {
    cluster = {
      mode     = "existing"
      values   = {}
      provides = { cluster_name = "corp-gke", cluster_endpoint = "198.51.100.7", cluster_ca_certificate = "Q0E=", network_id = "projects/acme-prod/global/networks/corp" }
    }
  }

  expect_failures = [var.cluster]
}

run "existing_cluster_requires_its_network_id" {
  command = plan

  variables {
    network = {
      mode   = "existing"
      values = {}
      provides = {
        vpc_id              = "projects/acme-prod/global/networks/corp"
        subnet_id           = "projects/acme-prod/regions/us-central1/subnetworks/corp-usc1"
        pods_range_name     = "gke-pods"
        services_range_name = "gke-services"
      }
    }
    cluster = {
      mode     = "existing"
      values   = {}
      provides = { cluster_name = "corp-gke", cluster_endpoint = "198.51.100.7", cluster_ca_certificate = "Q0E=" }
    }
  }

  expect_failures = [var.cluster]
}

# Inputs from a caller that still sends the removed buckets layer plan unchanged (the variable is ignored).
run "a_buckets_layer_from_an_older_caller_is_ignored" {
  command = plan

  variables {
    buckets = { mode = "create", values = { lifecycle_enabled = true }, provides = {} }
  }

  assert {
    condition     = output.bucket_name == null
    error_message = "The buckets variable is accepted and ignored."
  }
}

run "dns_external" {
  command = apply

  variables {
    dns = { mode = "external", values = {}, provides = {} }
  }

  assert {
    condition     = length(module.dns) == 1 && output.dns_zone_name == "" && length(output.certificate_validation_records) == 2
    error_message = "External DNS creates the certificate and emits its validation records."
  }
}

run "dns_certificate" {
  command = apply

  variables {
    dns = {
      mode     = "certificate"
      values   = {}
      provides = { certificate_map_name = "corp-certmap", certificate_arn = "projects/acme-prod/locations/global/certificates/corp" }
    }
  }

  assert {
    condition     = length(module.dns) == 0 && output.certificate_map_name == "corp-certmap" && length(output.certificate_validation_records) == 0
    error_message = "An adopted certificate map creates nothing."
  }
}

run "dns_certificate_without_optional_provides" {
  command = apply

  variables {
    dns = { mode = "certificate", values = {}, provides = { certificate_map_name = "corp-certmap" } }
  }

  assert {
    condition = (output.certificate_map_name == "corp-certmap" && output.certificate_arn == null
    && output.dns_zone_name == "" && output.dns_zone_project == "acme-prod" && length(output.certificate_validation_records) == 0)
    error_message = "An adopted certificate map plans with only its name; the other DNS values fall back as on AWS."
  }
}
