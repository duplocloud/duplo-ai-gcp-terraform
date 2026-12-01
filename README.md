# duplo-ai-gcp-terraform

DuploCloud AI is [DuploCloud](https://duplocloud.com)'s AI agent platform for DevOps: AI agents work tickets alongside
your team, with a web interface and optional Slack integration. This repository is the OpenTofu / Terraform code
that deploys DuploCloud AI into your own Google Cloud project: a VPC, a private GKE cluster, shared storage, a
Google-managed certificate with DNS, and the DuploCloud AI Helm release behind a Gateway API load balancer.

Every layer can be **created** or can **adopt** something you already have: an existing VPC and subnet,
GKE cluster, Filestore instance or certificate map. Adopted resources are read, never modified, so
the same code serves a new project (greenfield) and one with an established platform (brownfield).

You can use this repository on its own. DuploCloud's managed deployment tooling also uses this repository and
pins tagged releases. It follows the same layout, inputs and output names as the AWS and Azure versions,
[`duplo-ai-aws-terraform`](https://github.com/duplocloud/duplo-ai-aws-terraform) and
[`duplo-ai-azure-terraform`](https://github.com/duplocloud/duplo-ai-azure-terraform).

- [Architecture](#architecture)
- [Requirements](#requirements)
- [Helm chart](#helm-chart)
- [Quick start](#quick-start)
- [Repository layout](#repository-layout)
- [Configuration](#configuration)
- [Resource naming](#resource-naming)
- [Outputs](#outputs)
- [Destroying a deployment](#destroying-a-deployment)
- [Security](#security)
- [Tests](#tests)
- [Contributing](#contributing)
- [Terraform and OpenTofu](#terraform-and-opentofu)
- [License](#license)

## Architecture

```mermaid
flowchart LR
  subgraph platform["platform root (Google Cloud APIs)"]
    vpc["network<br/>VPC, subnet, NAT"] --> gke["cluster<br/>GKE Standard"]
    dns["dns<br/>certificate, map, records"]
  end
  subgraph app["app root (Kubernetes and Helm)"]
    storage["storage<br/>Filestore or NFS"] --> helpdesk["helpdesk<br/>Helm release, Gateway"]
  end
  platform -- "remote state (GCS)" --> app
```

| Layer | Root | Module | Creates | AWS counterpart |
|---|---|---|---|---|
| `network` | platform | `vpc` | VPC, node subnet with Pod and Service ranges, proxy-only subnet, Cloud Router and NAT, firewall | `vpc` |
| `cluster` | platform | `gke` | Regional GKE Standard with private nodes, Workload Identity, Filestore CSI driver, node pool | `eks` |
| `dns` | platform | `dns` | Certificate Manager certificate and map, DNS authorizations, Cloud DNS records | `dns` |
| `storage` | app | `storage` | The Filestore StorageClass, or the NFS provisioner for an existing Filestore share (in-cluster NFS is the chart's) | `efs` + `addons` (shared files) |
| `helpdesk` | app | `helpdesk` | Namespace, Workload Identity service accounts, gateway IP, SSL policy, A records, Helm release | `helpdesk` |

There are two roots because the `app` root configures its Kubernetes and Helm providers from a cluster that
must already exist. Apply `platform` first, then `app`; `app` reads the platform outputs from the platform
state with `terraform_remote_state`.

## Requirements

- OpenTofu 1.10 or later (CI runs 1.13). Terraform 1.10+ also works but is not tested here.
- A GCS bucket for state, ideally versioned and with uniform bucket-level access. The examples use
  `duplo-helpdesk-tfstate-<project_id>`; any name works.
- A DuploCloud AI license token (passed as `secrets.licensing_token`).
- Vertex AI access in the project to the Anthropic Claude models DuploCloud AI uses (enable them in Vertex AI Model
  Garden). The `platform` root enables the Vertex AI API. On a fresh install the chart's first-run setup creates a
  Vertex LLM provider so the first ticket works. It tries Claude Sonnet 5.5 and Opus 5.5 first, then Sonnet 5,
  Sonnet 4.6, Opus 4.8 and Haiku 4.5, and registers only the models that answer (DuploCloud AI chart 1.0.0 and
  later). If none answers, its log (`kubectl logs -n <namespace> job/<release>-first-run-setup`) says so
  and the install still succeeds without an LLM.
- Google credentials for the target project with these roles:

| Role | Needed for |
|---|---|
| `roles/serviceusage.serviceUsageAdmin` | Enabling the required APIs |
| `roles/compute.admin` | VPC, subnets, router, NAT, firewall, reserved IP, SSL policy |
| `roles/container.admin` | GKE cluster and node pool, Kubernetes and Helm resources (also on an adopted cluster) |
| `roles/file.editor` | The Filestore instance the CSI driver creates (`filestore` storage mode) |
| `roles/storage.admin` | The state bucket, when DuploCloud Cloud Setup creates it; and when upgrading a deployment from a release with the buckets layer, removing the backend's access to those buckets |
| `roles/iam.serviceAccountAdmin` | Node and workload service accounts, Workload Identity bindings |
| `roles/iam.serviceAccountUser` | Attaching the node service account to the node pool |
| `roles/resourcemanager.projectIamAdmin` | Project IAM bindings for those service accounts |
| `roles/dns.admin` | Records in the Cloud DNS zone (on the zone's project) |
| `roles/certificatemanager.owner` | Certificate, DNS authorizations, certificate map |
| `roles/aiplatform.user` | Only with DuploCloud Cloud Setup, which checks Claude answers on Vertex AI as this account before installing |

## Helm chart

The `app` root installs the DuploCloud AI Helm chart, which is still published as `oci://quay.io/duplocloud/helpdesk`,
at the version set by `helpdesk.values.chart_version`. The chart's source is at
[github.com/duplocloud/duplo-ai-helm](https://github.com/duplocloud/duplo-ai-helm).

## Quick start

Example inputs for a new project are in [`examples/greenfield/`](examples/greenfield/). Replace
`my-gcp-project`, the hostnames and the Cloud DNS zone with your own.

```bash
# 1. platform
cd platform
cat > backend.hcl <<EOF
bucket = "duplo-helpdesk-tfstate-my-gcp-project"
prefix = "deployments/hd/platform"
EOF
tofu init -backend-config=backend.hcl
tofu plan -var-file=../examples/greenfield/platform.tfvars.json -out=platform.tfplan
tofu apply platform.tfplan

# 2. app
cd ../app
sed 's#/platform"#/app"#' ../platform/backend.hcl > backend.hcl
tofu init -backend-config=backend.hcl
export TF_VAR_secrets='{"licensing_token":"...","local_admin_password":"..."}'
tofu plan -var-file=../examples/greenfield/app.tfvars.json -out=app.tfplan
tofu apply app.tfplan
tofu output helpdesk_url
```

With `dns` mode `external`, create the records in the platform output `certificate_validation_records`
before step 2 and wait until the certificate is active:

```bash
gcloud certificate-manager certificates describe hd-gke-cert --format='value(managed.state)'
```

## Repository layout

```
platform/            root 1: everything created through the Google Cloud APIs (state prefix .../platform)
app/                 root 2: everything created through the Kubernetes API (state prefix .../app)
modules/
  vpc/               network layer
  gke/               cluster layer
  dns/               dns layer
  storage/           storage layer
  helpdesk/          helpdesk layer; templates/values.yml.tftpl holds the Helm values
examples/greenfield/ example inputs for both roots
```

Each root has its own `tests/` (mock providers) and a committed `.terraform.lock.hcl`.

## Configuration

### Layer inputs

Both roots take one object per layer:

```hcl
network = {
  mode     = "create"   # or an adopt mode, e.g. "existing"
  values   = { ... }    # optional module arguments, by variable name
  provides = { ... }    # for adopt modes: the adopted resource's identifiers
}
```

With a create mode the layer's module runs, and `values` overrides its defaults; every module variable has
a default, so `values = {}` works. With an adopt mode the module is not instantiated and the root uses
`provides` instead. `modules/*/variables.tf` lists every value a layer accepts, with its description and
default.

| Layer | Root | Modes | `provides` for adopt modes |
|---|---|---|---|
| `network` | platform | `create`, `existing` | `vpc_id` (the VPC; global), `subnet_id` (the node subnet in the region) and that subnet's `pods_range_name` and, optionally, `services_range_name` (its secondary ranges; an adopted subnet is never modified). A subnet with only one secondary range uses it for Pods: leave `services_range_name` empty or set it to `GKE_MANAGED`, and GKE uses its own range for Services (34.118.224.0/20). The plan checks that the picked ranges exist on the subnet and differ. **Changing `services_range_name` between a named range and `GKE_MANAGED`/empty (either way) replaces a cluster this deployment created**, since GKE fixes a cluster's IP ranges at creation; review the plan |
| `cluster` | platform | `create`, `existing` | `cluster_name`, `cluster_endpoint`, `cluster_ca_certificate`; optional `workload_pool`, `node_service_account`, `network_id` (the cluster's VPC, checked against `network`) |
| `dns` | platform | `managed`, `certificate`, `external` | `certificate_map_name`, `certificate_arn` (the certificate ID); optional `certificate_validation_records`, `dns_zone_name`, `dns_zone_project` (for `certificate`) |
| `storage` | app | `filestore`, `existing`, `incluster` | `filestore_ip`, `filestore_share` (for `existing`) |
| `helpdesk` | app | `create` | none |

Everything runs on the `network` layer's VPC: Filestore attaches to it and the nodes live in it. So an adopted
cluster needs `network.mode = "existing"` with the cluster's own VPC (a validation rejects a new VPC, or a
`cluster.provides.network_id` on another VPC), and an existing Filestore instance must be on that VPC.

Output and `provides` names are shared with the AWS version of this stack where the concept is the same
(`vpc_id`, `certificate_arn`, `load_balancer_hostname`), even though the Google Cloud values are a network path, a
certificate ID and an IP address. Values that exist only on Google Cloud keep
their own names.

### Other inputs

| Input | Root | Description |
|---|---|---|
| `deployment` | both | `{ name, region, host, xterm_host, account_id }`: `account_id` is the project ID; `host` and `xterm_host` are the DuploCloud AI hostnames |
| `state` | app | `{ bucket, region, platform_key }`: `platform_key` is the platform root's state prefix, e.g. `deployments/<name>/platform` |
| `secrets` | app | Sensitive map: `licensing_token` and `local_admin_password` (sign-in is the local admin, `helpdesk.values.local_admin_email`; Google and Microsoft sign-in are not supported); optional `slack_app_token`, `slack_bot_token`. Pass it as `TF_VAR_secrets` so it never lands in a file |
| `common_tags` | both | Labels for every resource (lowercase keys and values) |

Every resource that supports labels also gets `duplocloud-deployment = <deployment.name>` and
`duplocloud-managed-by = cloud-deployment-agent`. The `managed-by` value is fixed and identifies resources
created by this code, whoever runs it; it does not mean DuploCloud manages your project.

### Shared storage

`storage.mode` chooses where DuploCloud AI keeps its files. The backend and the AI agent workload share one
ReadWriteMany volume in every mode.

| Mode | What runs | Settings (`storage.values`) |
|---|---|---|
| `filestore` (default) | Terraform creates a Basic HDD Filestore StorageClass that the Helm chart uses; the GKE Filestore CSI driver creates **one** instance when the backend volume binds | `filestore_size` (default `100Gi`, the Basic HDD minimum) |
| `existing` | nfs-subdir-external-provisioner serves subdirectories of an existing Filestore share | the picked instance's IP and share, in `provides` |
| `incluster` | The chart's NFS server on a Persistent Disk (cheapest; one replica) | `nfs_server_disk_size` (default `50Gi`) |

The Filestore StorageClass uses `reclaimPolicy: Retain`: destroying a deployment deletes the class but keeps the
Filestore instance and its data, and the instance keeps billing until you delete it. The instance is created by
the CSI driver, not by Terraform, so it is not in state; the class labels it `duplocloud-deployment=<name>` and
the app output `filestore_cleanup` is the command that lists it (see
[Destroying a deployment](#destroying-a-deployment)).

### DNS and certificate

| Mode | Behaviour |
|---|---|
| `managed` | Creates the certificate with DNS authorizations and writes the validation and A records in the Cloud DNS zone `values.dns_zone_name` |
| `certificate` | Uses an existing Certificate Manager map; you manage its certificate and records |
| `external` | Creates the certificate; you create the validation records (`certificate_validation_records`) and the A records (`dns_records`) in your DNS |

### Helm values

The DuploCloud AI Helm values are one template, [`modules/helpdesk/templates/values.yml.tftpl`](modules/helpdesk/templates/values.yml.tftpl).
It sets only what differs from the chart defaults (GCP settings, Workload Identity, the Gateway, MongoDB on
the Bitnami subchart) and renders the storage block for the selected `storage.mode`. Secrets never appear in
it: they reach Helm through `set_sensitive`.

As on AWS, it turns on the web terminal (`xterm`, at `deployment.xterm_host`), fixes the MongoDB database name
(`duplo-ai-helpdesk`), turns off the MongoDB sub-chart's backup (its claim collides with the chart's own on
chart 0.2.19+), and renders the Slack backend when `helpdesk.values.slack_backend_enabled` is true (tokens
through `secrets`). The chart's own nightly MongoDB dump keeps its default volume, a Persistent Disk in the
cluster's default class, never a Filestore instance.

Every storage mode uses only chart values that all supported chart releases accept: `filestore` and `existing`
set `backend.persistence.storageClass` (plus `size` for a new Filestore), `incluster` turns on `nfs-server`.

## Resource naming

Names use one prefix, the cluster name (`cluster.values.cluster_name`, default `<deployment>-gke`), then the
purpose. The prefix is the configured cluster name even when an existing cluster is adopted, so two
deployments on one cluster never collide. Google Cloud limits name length (most resources 63 characters, node
pools 40, service account IDs 30); a longer name keeps a short hash of the full name.

| Resource | Name |
|---|---|
| VPC network | `<cluster_name>-vpc` |
| Node subnet | `<cluster_name>-private` |
| Pod and Service ranges | `<cluster_name>-pods`, `<cluster_name>-services` |
| Proxy-only subnet | `<cluster_name>-proxy` |
| Cloud Router and NAT | `<cluster_name>-router`, `<cluster_name>-nat` |
| Static NAT IPs (optional) | `<cluster_name>-nat-ip-<n>` |
| Firewall rule | `<cluster_name>-allow-internal` |
| GKE cluster | `<cluster_name>` |
| Node pool | `<cluster_name>-default-np` |
| Node service account | `<cluster_name>-node` |
| Certificate and map | `<cluster_name>-cert`, `<cluster_name>-certmap` |
| Certificate map entries | `<cluster_name>-certmap-helpdesk`, `<cluster_name>-certmap-xterm` |
| DNS authorizations | `<cluster_name>-dnsauth-helpdesk`, `<cluster_name>-dnsauth-xterm` |
| Gateway IP and SSL policy | `<cluster_name>-gateway`, `<cluster_name>-ssl-policy` |
| Workload service accounts | `<cluster_name>-backend`, `<cluster_name>-agent`, `<cluster_name>-collector` |
| StorageClass | `<cluster_name>-filestore` (Filestore modes), `<cluster_name>-nfs` (in-cluster NFS) |
| Helm release and namespace | `duplo-ai-helpdesk` in `helpdesk` (`helpdesk.values.namespace` overrides) |
| DuploCloud AI Kubernetes resources | `<fullname>-...`, set as the chart's `fullnameOverride`: the release name, plus `-helpdesk` unless it contains it (the chart's own rule) |

## Outputs

| Root | Outputs |
|---|---|
| `platform` | `name_prefix`, `network_name`, `vpc_id`, `subnet_id`, `pods_range_name`, `services_range_name`, `cluster_name`, `cluster_endpoint`, `cluster_ca_certificate`, `workload_pool`, `node_service_account`, `certificate_arn`, `certificate_map_name`, `certificate_validation_records`, `dns_zone_name`, `dns_zone_project`, `dns_mode` |
| | `bucket_name`, `bucket_arn`, `userdata_bucket_name`, `userdata_bucket_arn` stay for compatibility and are always null (the buckets layer was removed) |
| `app` | `helpdesk_url`, `load_balancer_hostname` (the Gateway IP), `dns_records` (A records to create when DNS is not managed), `storage_class_name`, `filestore_cleanup`, `release`, `llm_vertex_service_account` (the service account behind the Vertex LLM provider), and the sensitive `secrets` and `generated` |

## No Cloud Storage buckets

DuploCloud AI on GKE uses no Cloud Storage bucket, so there is no `buckets` layer. The `buckets` input is still
accepted and ignored. Buckets created by an earlier release are no longer managed, in two steps: the `platform`
root's next plan forgets them (a `removed` block, nothing is deleted), and the `app` root's next plan removes the
backend's access to them (needs `roles/storage.admin` once). Apply both roots, as usual, so no access is left behind. They keep their objects; delete them
by hand once they are not needed (`<deployment>-helpdesk-<project>`, `<deployment>-helpdesk-userdata-<project>`).

## Destroying a deployment

Destroy in reverse order: `app`, then `platform`. Adopted resources are left untouched, and the Filestore
instance of `filestore` mode is kept (see [Shared storage](#shared-storage)). Once its data is no longer needed,
find it and delete it:

```bash
tofu -chdir=app output -raw filestore_cleanup   # before destroying app; or run the command it prints:
gcloud filestore instances list --project <project> --filter='labels.duplocloud-deployment=<name>'
gcloud filestore instances delete <instance> --location <zone> --project <project>
```

The `app` destroy pauses for `helpdesk.values.gateway_destroy_wait` (5 minutes by default) after removing the Helm release: GKE
deletes the Gateway's load balancer asynchronously, and the SSL policy and reserved IP can't be deleted until it is
gone. If they still fail with `resourceInUseByAnotherResource`, run the destroy again.

If deleting the VPC fails with `already being used by ... networkEndpointGroups/k8s1-...`, delete the
leftover network endpoint groups and retry:

```bash
gcloud compute network-endpoint-groups list --filter='network~/<cluster_name>-vpc$'
```

## Security

- Private nodes with no external IPs; egress through Cloud NAT. Custom-mode VPC with no default allow rules.
- Workload Identity for every workload; no service account keys. The DuploCloud AI agent workload gets
  `roles/aiplatform.user` to call Vertex AI; the backend gets no project role and no bucket access.
  It reaches a customer's project by impersonating a service account listed in
  `helpdesk.values.backend_impersonate_service_accounts`.
  Neither gets project-wide token creator. A dedicated `<cluster>-llm-vertex` service account (`roles/aiplatform.user`)
  backs the Vertex LLM provider that first-run setup creates; only the backend may impersonate it.
- HTTPS-only Gateway with a TLS 1.2+ `MODERN` SSL policy and a Google-managed certificate.
- The agent container runs with `appArmorProfile: Unconfined`. Container-Optimized OS enforces AppArmor, and
  containerd's default profile denies the mounts the agent's bwrap command sandbox needs. The sandbox itself keeps
  the commands it runs isolated (read-only `/`, their own namespaces); the chart's capabilities and seccomp profile
  are unchanged.
- Hardened GKE: Shielded nodes on Container-Optimized OS, kubelet read-only port off, insecure RBAC bindings
  blocked, optional CMEK for Secrets (`cluster.values.cmek_key`), optional authorized networks.
- Secrets enter only through the sensitive `secrets` variable; nothing is written to local files, and the
  Helm values are passed in memory.
- The JWT shared secret and the MongoDB root password are generated (`random_password`) and kept in state,
  so protect the state bucket accordingly.
- Provider versions and checksums are pinned by the committed `.terraform.lock.hcl` in each root.

To report a vulnerability, see [SECURITY.md](SECURITY.md). Please do not open a public issue.

## Tests

```bash
cd platform && tofu init -backend=false && tofu test
cd ../app && tofu init -backend=false && tofu test
```

The tests use mock providers, cover every layer mode and need no Google Cloud project. CI also runs
`tofu fmt -check` and `tflint --recursive`.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Changes must keep existing deployments upgradeable; the rules are
listed there.

## Terraform and OpenTofu

The code is Terraform-language configuration, so the familiar name is used for it. It is developed, tested
(`tofu test`, CI) with **OpenTofu** (MPL-2.0), with providers from
`registry.opentofu.org` (see the lock files). The repo needs no HashiCorp Terraform binary. Terraform is a
trademark of HashiCorp.

## License

The code in this repository is licensed under the [Apache License 2.0](LICENSE). The DuploCloud container images it
deploys are not: they are licensed under the DuploCloud Terms of Service, which you accept in the DuploCloud console
when you get a license token (published at <https://duplocloud.com/legal/terms-of-service/>). Third-party
charts, images and providers keep their own licenses. See [TERMS.md](TERMS.md) and [NOTICE](NOTICE) for the full breakdown and
[PRIVACY.md](PRIVACY.md) for what the platform sends to DuploCloud.
