mock_provider "google" {
  mock_data "google_client_config" {
    defaults = { access_token = "ya29.mock" }
  }
  mock_resource "google_compute_global_address" {
    defaults = { address = "34.120.0.10" }
  }
  mock_resource "google_service_account" {
    defaults = { email = "hd-backend@acme-prod.iam.gserviceaccount.com", member = "serviceAccount:hd-backend@acme-prod.iam.gserviceaccount.com", name = "projects/acme-prod/serviceAccounts/hd-backend@acme-prod.iam.gserviceaccount.com" }
  }
}
mock_provider "helm" {}
# Mock-only: the upgrader CronJob is only known after the bootstrap hook installs it.
mock_provider "kubernetes" {
  mock_data "kubernetes_resource" {
    defaults = {
      object = {
        metadata = {
          labels = {
            "helm.sh/chart"             = "helpdesk-upgrader-0.6.28"
            "app.kubernetes.io/version" = "0.6.28"
          }
        }
        spec = {
          jobTemplate = {
            spec = {
              template = {
                spec = {
                  containers = [{
                    image = "quay.io/duplocloud/duplo-helpdesk-upgrader:0.6.28"
                  }]
                }
              }
            }
          }
        }
      }
    }
  }
}
mock_provider "random" {}
mock_provider "time" {}

override_data {
  target = data.terraform_remote_state.platform
  values = {
    outputs = {
      cluster_name           = "hd-gke"
      cluster_endpoint       = "203.0.113.10"
      cluster_ca_certificate = "Q0E="
      workload_pool          = "acme-prod.svc.id.goog"
      network_name           = "hd-vpc"
      certificate_map_name   = "certmap-hd-helpdesk"
      dns_mode               = "external"
      dns_zone_name          = ""
      dns_zone_project       = "acme-prod"
    }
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
  state    = { bucket = "duplo-helpdesk-tfstate-acme-prod", region = "us-central1", platform_key = "deployments/hd/platform" }
  storage  = { mode = "filestore", values = {}, provides = {} }
  helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com" }, provides = {} }
  secrets  = { local_admin_password = "correct-horse-battery" }
}

run "storage_new_filestore" {
  command = apply

  assert {
    condition     = module.helpdesk.chart_version == "1.0.0"
    error_message = "chart_version must default to helpdesk chart 1.0.0"
  }

  assert {
    condition     = output.storage_class_name == "hd-gke-filestore"
    error_message = "New Filestore mode names the class after the deployment."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values).fullnameOverride == "duplo-ai-helpdesk"
    error_message = "The chart's names are set explicitly, matching the chart's own rule for this release name."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values).backend.persistence == { storageClass = "hd-gke-filestore", size = "100Gi" }
    error_message = "The backend claim uses the class from modules/storage at the 100Gi default."
  }
  assert {
    condition     = !can(yamldecode(module.helpdesk.values).filestore) && !can(yamldecode(module.helpdesk.values)["nfs-server"])
    error_message = "No chart release has filestore.* values, and the in-cluster NFS server stays off."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values).duploAgent.persistence == { existingClaim = "duplo-ai-helpdesk-backend" }
    error_message = "The agent shares the backend's volume, so the chart creates one Filestore instance, not two."
  }
  assert {
    condition     = strcontains(module.helpdesk.release_name, "duplo-ai-helpdesk")
    error_message = "The DuploCloud AI release is installed."
  }
}

run "storage_new_filestore_size" {
  command = plan

  variables {
    storage  = { mode = "filestore", values = { filestore_size = "2Ti", filestore_tier = "zonal" }, provides = {} }
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", release_name = "acme" }, provides = {} }
  }

  assert {
    condition     = yamldecode(module.helpdesk.values).backend.persistence.size == "2Ti"
    error_message = "The size option changes the Filestore size."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values).duploAgent.persistence.existingClaim == "acme-helpdesk-backend"
    error_message = "The agent's claim follows the chart's fullname: <release>-helpdesk when the release name lacks it."
  }
}

run "rejects_filestore_size_below_100gi" {
  command = plan

  variables {
    storage = { mode = "filestore", values = { filestore_size = "50Gi" }, provides = {} }
  }

  expect_failures = [var.storage]
}

run "rejects_bad_filestore_size" {
  command = plan

  variables {
    storage = { mode = "filestore", values = { filestore_size = "100GB" }, provides = {} }
  }

  expect_failures = [var.storage]
}

run "storage_existing_filestore" {
  command = apply

  variables {
    storage = { mode = "existing", values = {}, provides = { filestore_id = "projects/acme-prod/locations/us-central1-a/instances/corp", filestore_ip = "10.9.0.2", filestore_share = "share1" } }
  }

  assert {
    condition     = module.storage.nfs_server == "10.9.0.2:/share1"
    error_message = "Existing Filestore mode serves the share through the NFS provisioner."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values).backend.persistence.storageClass == "hd-gke-filestore" && !can(yamldecode(module.helpdesk.values).filestore)
    error_message = "The backend mounts the provisioner's class; the chart creates no Filestore."
  }
}

run "storage_in_cluster_nfs" {
  command = apply

  variables {
    storage = { mode = "incluster", values = { nfs_server_disk_size = "100Gi" }, provides = {} }
  }

  assert {
    condition     = module.storage.nfs_server == null
    error_message = "In-cluster NFS needs no provisioner; the chart runs the NFS server."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values)["nfs-server"].persistence.size == "100Gi"
    error_message = "The NFS disk size reaches the DuploCloud AI release."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values)["nfs-server"].storageClass.name == "hd-gke-nfs" && output.storage_class_name == "hd-gke-nfs"
    error_message = "The in-cluster NFS StorageClass is named per install, not a cluster-wide \"nfs\"."
  }
}

run "external_dns_lists_a_records" {
  command = apply

  assert {
    condition     = length(output.dns_records) == 2 && output.dns_records[0].type == "A" && output.dns_records[0].value == "34.120.0.10"
    error_message = "External DNS lists A records for both hostnames."
  }
  assert {
    condition     = output.load_balancer_hostname == "34.120.0.10"
    error_message = "The gateway IP is an output."
  }
  assert {
    condition     = length(module.helpdesk.a_record_names) == 0
    error_message = "External DNS creates no records."
  }
}

run "managed_dns_creates_a_records" {
  command = apply

  override_data {
    target = data.terraform_remote_state.platform
    values = {
      outputs = {
        cluster_endpoint     = "203.0.113.10"
        network_name         = "hd-vpc"
        certificate_map_name = "certmap-hd-helpdesk"
        dns_mode             = "managed"
        dns_zone_name        = "example-com"
        dns_zone_project     = "acme-prod"
      }
    }
  }

  assert {
    condition     = length(output.dns_records) == 0 && length(module.helpdesk.a_record_names) == 2
    error_message = "Managed DNS writes the A records itself and lists none."
  }
}

run "local_admin_signs_in" {
  command = plan

  assert {
    condition = (
      yamldecode(module.helpdesk.values).backend.extraEnv == [{ name = "Authentication__LocalAdminEmail", value = "admin@example.com" }]
      && yamldecode(module.helpdesk.values).config.authSuperUsers == "admin@example.com"
      && !can(yamldecode(module.helpdesk.values).secrets)
    )
    error_message = "The local admin is the only sign-in: no Google or Microsoft client IDs in the values."
  }

  assert {
    condition     = yamldecode(module.helpdesk.values).duploAgent.securityContext == { appArmorProfile = { type = "Unconfined" } }
    error_message = "the agent container runs AppArmor-unconfined so its bwrap sandbox can mount"
  }
}

run "generated_and_secret_outputs" {
  command = apply

  assert {
    condition     = length(nonsensitive(output.generated.jwt_shared_secret)) > 0 && nonsensitive(output.secrets.local_admin_password) == "correct-horse-battery"
    error_message = "Takeover can read the generated and passed-in secrets."
  }
}

run "plans_without_platform_outputs" {
  command = plan

  override_data {
    target = data.terraform_remote_state.platform
    values = { outputs = {} }
  }
}

run "ignores_a_saved_login_method" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { login_method = "google", local_admin_email = "admin@example.com" }, provides = {} }
  }

  assert {
    condition     = yamldecode(module.helpdesk.values).config.authSuperUsers == "admin@example.com"
    error_message = "A login_method saved by an older release is ignored; the local admin signs in."
  }
}

run "rejects_missing_admin_email" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = {}, provides = {} }
  }

  expect_failures = [var.helpdesk]
}

run "local_login_requires_password" {
  command = plan

  variables {
    secrets = {}
  }

  expect_failures = [var.secrets]
}

run "long_prefix_keeps_service_account_ids_within_30" {
  command = apply

  override_data {
    target = data.terraform_remote_state.platform
    values = { outputs = { name_prefix = "a-very-long-deployment-name-32ch-gke", cluster_endpoint = "203.0.113.10", dns_mode = "external" } }
  }

  assert {
    condition     = alltrue([for k, id in module.helpdesk.service_account_ids : length(id) <= 30 && endswith(id, k)])
    error_message = "Service account ids keep their purpose and stay within GCP's 30 characters."
  }
}

run "custom_namespace" {
  command = apply

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", namespace = "support-desk" }, provides = {} }
  }

  assert {
    condition     = module.helpdesk.namespace == "support-desk" && output.release.namespace == "support-desk" && output.release.name == "duplo-ai-helpdesk"
    error_message = "The Helm release goes into the chosen namespace."
  }
}

run "rejects_bad_namespace" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", namespace = "Support_Desk" }, provides = {} }
  }

  expect_failures = [var.helpdesk]
}

run "rejects_bad_admin_email" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "ad min@example.com" }, provides = {} }
  }

  expect_failures = [var.helpdesk]
}

run "accepts_an_admin_email_without_a_dot_as_earlier_releases_did" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@corp" }, provides = {} }
  }

  assert {
    condition     = yamldecode(module.helpdesk.values).config.authSuperUsers == "admin@corp"
    error_message = "A deployment saved with admin@corp keeps planning after the upgrade."
  }
}

run "rejects_two_admin_emails_in_one" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "ops,root@example.com" }, provides = {} }
  }

  expect_failures = [var.helpdesk]
}

run "accepts_an_admin_email_with_an_apostrophe_and_a_subdomain" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "'o'neil+ops@mail.example.co.uk" }, provides = {} }
  }

  assert {
    condition     = yamldecode(module.helpdesk.values).config.authSuperUsers == "'o'neil+ops@mail.example.co.uk"
    error_message = "The address reaches the Helm values intact, a leading quote included (it is JSON-quoted there)."
  }
}

run "rejects_bad_storage_mode" {
  command = plan

  variables {
    storage = { mode = "create", values = {}, provides = {} }
  }

  expect_failures = [var.storage]
}

run "values_match_aws" {
  command = plan

  assert {
    condition = (
      yamldecode(module.helpdesk.values).xterm.enabled == true
      && yamldecode(module.helpdesk.values).config.mongoDbDatabaseName == "duplo-ai-helpdesk"
      && yamldecode(module.helpdesk.values).config.aiStudioIsMasterDisabled == true
      && yamldecode(module.helpdesk.values).mongodb.backup.enabled == false
    )
    error_message = "As on AWS: the web terminal runs, the database name is fixed, and the MongoDB sub-chart backup is off."
  }
  assert {
    condition = yamldecode(module.helpdesk.values).upgrader.bootstrap == {
      enabled = true
      values  = { channels = { initialChannel = "hdst-stable" } }
    }
    error_message = "As on AWS: the upgrader hook is on and this install enrolls on hdst-stable."
  }
  assert {
    condition     = !can(yamldecode(module.helpdesk.values).mongodbBackup)
    error_message = "The chart's MongoDB dump keeps its own claim on the default Persistent Disk class (no Filestore instance, nothing orphaned on upgrade)."
  }
  assert {
    condition     = yamldecode(module.helpdesk.values).slackBackend == { enabled = false }
    error_message = "Slack is off by default."
  }
}

run "slack_backend" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = {
      local_admin_email                = "admin@example.com"
      slack_backend_enabled            = true
      slack_backend_image_tag          = "1.2.3"
      slack_helpdesk_default_agent     = "support"
      slack_helpdesk_default_workspace = "acme"
      slack_app_portals                = "[{\"portal\":\"acme\"}]"
    }, provides = {} }
    secrets = { local_admin_password = "correct-horse-battery", slack_app_token = "xapp-test", slack_bot_token = "xoxb-test" }
  }

  assert {
    condition = (
      yamldecode(module.helpdesk.values).slackBackend.enabled == true
      && yamldecode(module.helpdesk.values).slackBackend.image.tag == "1.2.3"
      && yamldecode(module.helpdesk.values).slackBackend.env == { helpdeskDefaultAgent = "support", helpdeskDefaultWorkspace = "acme" }
      && yamldecode(module.helpdesk.values).slackBackend.envFromSecret.data.DUPLO_SLACK_APP_PORTALS == "[{\"portal\":\"acme\"}]"
    )
    error_message = "Enabling Slack renders the Slack backend as on AWS."
  }
  assert {
    condition     = !strcontains(module.helpdesk.values, "xoxb-test") && !strcontains(module.helpdesk.values, "xapp-test")
    error_message = "The Slack tokens never appear in the values document; they go through set_sensitive."
  }
}

# A platform state written before the buckets layer was removed still has its bucket outputs; the app root ignores them.
run "platform_state_with_bucket_outputs_from_an_earlier_release" {
  command = plan

  override_data {
    target = data.terraform_remote_state.platform
    values = {
      outputs = {
        cluster_endpoint       = "203.0.113.10"
        cluster_ca_certificate = "Q0E="
        network_name           = "hd-vpc"
        bucket_name            = "corp-data"
        bucket_arn             = null
        userdata_bucket_name   = ""
        userdata_bucket_arn    = ""
        certificate_map_name   = "certmap-hd-helpdesk"
        dns_mode               = "external"
      }
    }
  }

  assert {
    condition     = strcontains(module.helpdesk.release_name, "duplo-ai-helpdesk")
    error_message = "The app root plans against a platform state that still has the old bucket outputs."
  }
}

run "dns_records_empty_until_lb_known" {
  command = apply

  override_resource {
    target = module.helpdesk.google_compute_global_address.gateway
    values = { address = "" }
  }

  assert {
    condition     = output.load_balancer_hostname == "" && length(output.dns_records) == 0
    error_message = "dns_records must be empty until the Gateway IP is known."
  }
}

run "backend_impersonation_accepts_service_account_emails" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", backend_impersonate_service_accounts = [
      "helpdesk-reader@acme-prod.iam.gserviceaccount.com",
      "123456789012-compute@developer.gserviceaccount.com",
      "acme-prod@appspot.gserviceaccount.com",
    ] }, provides = {} }
  }
}

run "backend_impersonation_rejects_other_text" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", backend_impersonate_service_accounts = ["projects/acme-prod/serviceAccounts/x"] }, provides = {} }
  }

  expect_failures = [var.helpdesk]
}

run "backend_impersonation_rejects_a_bare_domain" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", backend_impersonate_service_accounts = ["reader@gserviceaccount.com"] }, provides = {} }
  }

  expect_failures = [var.helpdesk]
}

run "existing_storage_requires_ip_and_share" {
  command = plan

  variables {
    storage = { mode = "existing", values = {}, provides = { filestore_ip = "10.9.0.2" } }
  }

  expect_failures = [var.storage]
}

# First-run setup (DUPLOAI-5822): the chart seeds a keyless Vertex LLM provider that impersonates a dedicated service
# account, which only the backend may impersonate.
run "first_run_setup_vertex" {
  command = apply

  override_resource {
    target = module.helpdesk.google_service_account.llm_vertex
    values = { email = "hd-llm-vertex@acme-prod.iam.gserviceaccount.com", name = "projects/acme-prod/serviceAccounts/hd-llm-vertex@acme-prod.iam.gserviceaccount.com", member = "serviceAccount:hd-llm-vertex@acme-prod.iam.gserviceaccount.com" }
  }

  assert {
    condition = yamldecode(module.helpdesk.values).firstRunSetup == {
      activeDeadlineSeconds = 840
      llm = { gcpVertex = {
        projectId      = "acme-prod"
        region         = "global"
        serviceAccount = "hd-llm-vertex@acme-prod.iam.gserviceaccount.com"
      } }
    }
    error_message = "The chart's first-run setup must get the Vertex project, region and service account, and a deadline under the 900 s helm_release timeout."
  }
  assert {
    condition     = output.llm_vertex_service_account == "hd-llm-vertex@acme-prod.iam.gserviceaccount.com"
    error_message = "The Vertex service account must be an output."
  }
  assert {
    condition     = module.helpdesk.llm_vertex_grants == { project_role = "roles/aiplatform.user", token_creator = "serviceAccount:hd-backend@acme-prod.iam.gserviceaccount.com" }
    error_message = "The Vertex service account calls Vertex, and only the backend may impersonate it."
  }
}

# GKE deletes the Gateway's load balancer some minutes after the Helm release goes. The SSL policy can only be
# deleted once the load balancer's HTTPS proxy is gone, so a destroy waits in between.
run "destroy_waits_for_the_gateway_load_balancer" {
  command = plan

  assert {
    condition     = module.helpdesk.gateway_lb_cleanup_wait == "5m"
    error_message = "the destroy waits 5 minutes between the Helm release and the SSL policy"
  }
}

run "destroy_wait_is_set_from_helpdesk_values" {
  command = plan

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", gateway_destroy_wait = "2m" }, provides = {} }
  }

  assert {
    condition     = module.helpdesk.gateway_lb_cleanup_wait == "2m"
    error_message = "helpdesk.values.gateway_destroy_wait reaches the module"
  }
}

# Chart 1.0.0 runs the analytics collector by default, so the values always say whether it runs (DUPLOAI-5913).
run "collector_on_by_default" {
  command = apply

  assert {
    condition     = yamldecode(module.helpdesk.values).collector.enabled == true
    error_message = "the collector runs by default"
  }
  assert {
    condition = module.helpdesk.upgrader_collector_rbac.set == {
      "rbac.clusterScope"                          = "true"
      "rbac.clusterScopeExtensions.collectorK8s"   = "true"
      "rbac.namespaceScopeExtensions.collectorK8s" = "true"
    }
    error_message = "the default collector install turns clusterScope and both collectorK8s flags on"
  }
  assert {
    condition = (
      module.helpdesk.upgrader_collector_rbac.chart == "helpdesk-upgrader"
      && module.helpdesk.upgrader_collector_rbac.version == "0.6.28"
    )
    error_message = "a live helpdesk-upgrader image keeps the helpdesk-upgrader chart path and the installed version"
  }
}

run "collector_off" {
  command = apply

  variables {
    helpdesk = { mode = "create", values = { local_admin_email = "admin@example.com", helpdesk_analytics_collector_enabled = false }, provides = {} }
  }

  assert {
    condition     = yamldecode(module.helpdesk.values).collector == { enabled = false }
    error_message = "turning the collector off must render collector.enabled: false; chart 1.0.0 runs it when the key is absent"
  }
  assert {
    condition = module.helpdesk.upgrader_collector_rbac.set == {
      "rbac.clusterScope"                          = "false"
      "rbac.clusterScopeExtensions.collectorK8s"   = "false"
      "rbac.namespaceScopeExtensions.collectorK8s" = "false"
    }
    error_message = "turning the collector off leaves clusterScope and both collectorK8s flags off"
  }
}

# A self-upgrade can move the live image to duplo-ai-upgrader. Chart.yaml name stays helpdesk-upgrader, so the
# helm.sh/chart label stays helpdesk-upgrader-[version], and the module has to pick the new OCI chart path.
run "self_upgraded_upgrader_picks_new_chart" {
  command = apply

  override_data {
    target = module.helpdesk.data.kubernetes_resource.helpdesk_upgrader[0]
    values = {
      object = {
        metadata = {
          labels = {
            "helm.sh/chart"             = "helpdesk-upgrader-1.0.4"
            "app.kubernetes.io/version" = "1.0.4"
          }
        }
        spec = {
          jobTemplate = {
            spec = {
              template = {
                spec = {
                  containers = [{
                    image = "quay.io/duplocloud/duplo-ai-upgrader:1.0.4"
                  }]
                }
              }
            }
          }
        }
      }
    }
  }

  assert {
    condition = (
      module.helpdesk.upgrader_collector_rbac.chart == "duplo-ai-upgrader-chart"
      && module.helpdesk.upgrader_collector_rbac.version == "1.0.4"
    )
    error_message = "a live duplo-ai-upgrader image selects duplo-ai-upgrader-chart and keeps the installed version"
  }
}

# Chart 0.2.24 has no upgrader hook, so the CronJob is absent. The data source
# fails the plan on a missing object, and this flag skips that read.
run "chart_without_upgrader_hook" {
  command = plan

  variables {
    helpdesk = {
      mode = "create"
      values = {
        local_admin_email       = "admin@example.com"
        chart_version           = "0.2.24"
        upgrader_collector_rbac = false
      }
    }
  }

  assert {
    condition     = module.helpdesk.chart_version == "0.2.24" && module.helpdesk.upgrader_collector_rbac == null
    error_message = "upgrader_collector_rbac = false must skip the collector RBAC upgrade"
  }
}
