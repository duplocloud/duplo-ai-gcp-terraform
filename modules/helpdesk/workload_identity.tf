resource "google_service_account" "workload" {
  for_each = local.workloads

  project      = var.project_id
  account_id   = local.sa_ids[each.key]
  display_name = "Helpdesk ${each.key} (${var.namespace}/${each.value})"
}

resource "google_service_account_iam_member" "this" {
  for_each = local.service_account_bindings

  service_account_id = each.value.service_account
  role               = each.value.role
  member             = each.value.member
}

resource "google_project_iam_member" "workload" {
  for_each = local.workload_role_grants

  project = var.project_id
  role    = each.value.role
  member  = google_service_account.workload[each.value.workload].member
}

# Backend reads and writes the DuploCloud AI buckets.
resource "google_storage_bucket_iam_member" "backend" {
  for_each = toset(local.buckets)

  bucket = each.value
  role   = "roles/storage.objectAdmin"
  member = google_service_account.workload["backend"].member
}

# First-run setup (DUPLOAI-5822): the keyless Vertex LLM provider the chart seeds impersonates this account, the way
# the AWS stack's backend assumes a dedicated Bedrock role. Only the backend may impersonate it.
resource "google_service_account" "llm_vertex" {
  project      = var.project_id
  account_id   = local.llm_vertex_sa_id
  display_name = "Helpdesk LLM provider (Vertex AI)"
}

resource "google_project_iam_member" "llm_vertex" {
  project = var.project_id
  role    = "roles/aiplatform.user"
  member  = google_service_account.llm_vertex.member
}

resource "google_service_account_iam_member" "llm_vertex_backend" {
  service_account_id = google_service_account.llm_vertex.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = google_service_account.workload["backend"].member
}
