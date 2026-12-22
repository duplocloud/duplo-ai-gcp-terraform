# The bootstrap hook installs helpdesk-upgrader namespaced, and it forces
# rbac.clusterScope and the collector Kubernetes grants off. Cloud Setup already
# holds cluster-admin, so this upgrade turns those grants on. reuse_values keeps
# the channel, schedule and provenance the hook wrote. The chart version stays
# the one already installed. The chart path follows the live image, because a
# self-upgrade can move the release from duplo-helpdesk-upgrader to
# duplo-ai-upgrader. The collector Role itself is written on the next upgrader run.
# Keep this Helm release in state when the collector is off. Dropping it would
# uninstall helpdesk-upgrader, which the hook installed and this module adopted.

data "kubernetes_resource" "helpdesk_upgrader" {
  api_version = "batch/v1"
  kind        = "CronJob"

  metadata {
    name      = "helpdesk-upgrader"
    namespace = var.namespace
  }

  depends_on = [helm_release.helpdesk]
}

locals {
  upgrader_image = try(
    data.kubernetes_resource.helpdesk_upgrader.object.spec.jobTemplate.spec.template.spec.containers[0].image,
    ""
  )
  upgrader_chart_label = try(
    data.kubernetes_resource.helpdesk_upgrader.object.metadata.labels["helm.sh/chart"],
    ""
  )
  upgrader_chart_version = (
    startswith(local.upgrader_chart_label, "helpdesk-upgrader-")
    ? trimprefix(local.upgrader_chart_label, "helpdesk-upgrader-")
    : ""
  )
  # Published at oci://quay.io/duplocloud/duplo-ai-upgrader-chart. Chart.yaml name stays helpdesk-upgrader.
  upgrader_chart = strcontains(local.upgrader_image, "duplo-ai-upgrader") ? "duplo-ai-upgrader-chart" : "helpdesk-upgrader"
  collector_k8s  = tostring(var.helpdesk_analytics_collector_enabled)
}

resource "helm_release" "upgrader_collector_rbac" {
  name            = "helpdesk-upgrader"
  repository      = "oci://quay.io/duplocloud"
  chart           = local.upgrader_chart
  version         = local.upgrader_chart_version
  namespace       = var.namespace
  upgrade_install = true
  reuse_values    = true
  timeout         = 300

  set = [
    { name = "rbac.clusterScope", value = local.collector_k8s },
    { name = "rbac.clusterScopeExtensions.collectorK8s", value = local.collector_k8s },
    { name = "rbac.namespaceScopeExtensions.collectorK8s", value = local.collector_k8s },
  ]

  depends_on = [data.kubernetes_resource.helpdesk_upgrader]

  lifecycle {
    precondition {
      condition     = local.upgrader_chart_version != "" && local.upgrader_image != ""
      error_message = "helpdesk-upgrader CronJob is missing its image or helm.sh/chart label."
    }
  }
}
