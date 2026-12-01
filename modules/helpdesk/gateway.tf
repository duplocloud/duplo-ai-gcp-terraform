# The external Gateway's IP is reserved up front, so the A records don't wait for the load balancer.
resource "google_compute_global_address" "gateway" {
  project = var.project_id
  name    = local.names.gateway
}

# TLS 1.2+ MODERN.
resource "google_compute_ssl_policy" "this" {
  project         = var.project_id
  name            = local.names.ssl_policy
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
}

# GKE deletes the Gateway's load balancer some minutes after the Helm release (and its Gateway) is gone, and the
# SSL policy and the reserved address can't be deleted while its HTTPS proxy and forwarding rule still use them
# ("resourceInUseByAnotherResource"). The release depends on this, so a destroy removes the release, waits, and
# only then deletes the policy and the address. Creating it does not wait.
resource "time_sleep" "gateway_lb_cleanup" {
  destroy_duration = var.gateway_destroy_wait

  depends_on = [google_compute_ssl_policy.this, google_compute_global_address.gateway]
}

# Managed DNS mode: A records in the Cloud DNS zone. Other modes emit them through dns_records.
resource "google_dns_record_set" "a" {
  for_each = var.dns_zone_name != "" ? { helpdesk = var.helpdesk_dns, xterm = var.helpdesk_xterm_dns } : {}

  project      = coalesce(var.dns_zone_project, var.project_id)
  managed_zone = var.dns_zone_name
  name         = "${each.value}."
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_global_address.gateway.address]
}
