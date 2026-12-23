output "release_name" {
  description = "Helm release name"
  value       = helm_release.helpdesk.name
}

output "namespace" {
  description = "Kubernetes namespace of the DuploCloud AI release"
  value       = helm_release.helpdesk.namespace
}

output "chart_version" {
  description = "DuploCloud AI chart version"
  value       = helm_release.helpdesk.version
}

output "release_status" {
  description = "Helm release status"
  value       = helm_release.helpdesk.status
}

output "gateway_ip" {
  description = "IP address of the external Gateway (both hostnames point here)"
  value       = google_compute_global_address.gateway.address
}

output "backend_gsa_email" {
  description = "Google service account of the backend (Workload Identity)"
  value       = google_service_account.workload["backend"].email
}

output "agent_gsa_email" {
  description = "Google service account of duplo-agent (Vertex AI)"
  value       = google_service_account.workload["agent"].email
}

output "collector_gsa_email" {
  description = "Google service account of the analytics collector (null when disabled)"
  value       = try(google_service_account.workload["collector"].email, null)
}

output "a_record_names" {
  description = "A records created in Cloud DNS (managed DNS mode); empty otherwise"
  value       = [for r in google_dns_record_set.a : r.name]
}

output "storage_class_name" {
  description = "StorageClass of DuploCloud AI's shared volumes: created by modules/storage in filestore and existing modes, by the chart's NFS server in incluster mode"
  value       = local.storage_class_name
}

output "service_account_ids" {
  description = "Google service account ids by workload (<cluster_name>-<workload>, shortened to GCP's 30 characters)"
  value       = local.sa_ids
}

output "values" {
  description = "The rendered Helm values (secrets are not in them; they go through set_sensitive)"
  value       = local.rendered_values
}

output "llm_vertex_service_account" {
  description = "Service account the backend impersonates for the Vertex LLM provider (first-run setup)"
  value       = google_service_account.llm_vertex.email
}

output "llm_vertex_grants" {
  description = "What the Vertex service account may do, and who may impersonate it (for tests and audits)"
  value = {
    project_role  = google_project_iam_member.llm_vertex.role
    token_creator = google_service_account_iam_member.llm_vertex_backend.member
  }
}

output "gateway_lb_cleanup_wait" {
  description = "How long a destroy waits between removing the Helm release and deleting the SSL policy and address (gateway_destroy_wait; read by the tests)"
  value       = time_sleep.gateway_lb_cleanup.destroy_duration
}

output "upgrader_collector_rbac" {
  description = "Chart, version, and RBAC flags applied to helpdesk-upgrader, or null when skipped (read by the tests)"
  value = try({
    chart   = helm_release.upgrader_collector_rbac[0].chart
    version = helm_release.upgrader_collector_rbac[0].version
    set     = { for s in helm_release.upgrader_collector_rbac[0].set : s.name => s.value }
  }, null)
}
