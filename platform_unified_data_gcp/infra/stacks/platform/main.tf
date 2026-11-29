locals {
  # Upstream module repositories & release tags (OpenTofu 1.8+ Early Evaluation in module.source).
  # Sourced from module-versions.yaml so they freeze atomically inside each udp-gcp-vX.Y.Z tag.
  module_versions         = yamldecode(file("${path.module}/module-versions.yaml")).modules
  cff_repository          = local.module_versions["cloud-foundation-fabric"].repository
  cff_version             = local.module_versions["cloud-foundation-fabric"].version
  project_factory_repo    = local.module_versions["terraform-google-project-factory"].repository
  project_factory_version = local.module_versions["terraform-google-project-factory"].version

  normalized_parent = startswith(var.platform_folder_id, "folders/") ? var.platform_folder_id : "folders/${var.platform_folder_id}"

  mandatory_labels = {
    managed_by  = "opentofu"
    platform    = var.platform_name
    environment = var.environment
    cost_center = var.cost_center
  }

  # Baseline APIs required by infra/stacks/platform resources (frozen atomically inside each udp-gcp-vX.Y.Z
  # release). Environments can append additive APIs via var.extra_platform_apis in terragrunt.hcl.
  # Note: billingbudgets.googleapis.com is omitted here because module.budget uses the seed-billed
  # google.project_factory alias.
  baseline_platform_apis = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "serviceusage.googleapis.com",
    "monitoring.googleapis.com",
    # Lakehouse (Spec 04): catalog root & domain buckets, BigLake REST catalog, BigQuery + connection.
    "storage.googleapis.com",
    "biglake.googleapis.com",
    "bigquery.googleapis.com",
    "bigqueryconnection.googleapis.com",
  ])

  platform_apis = setunion(local.baseline_platform_apis, toset(var.extra_platform_apis))

  # Spec 04: required default_location for the CATALOG_TYPE_BIGLAKE catalog. Holds no data and has
  # no IAM bindings; every bronze.<domain> namespace sets its own location in a domain bucket.
  catalog_root_bucket_name = "udp-${var.environment}-bronze-catalog-${random_id.project_suffix.hex}"

  vpc_name            = "udp-${var.environment}-vpc"
  primary_subnet_name = "${local.vpc_name}-${var.region}-primary"
  primary_subnet_key  = "${var.region}/${local.primary_subnet_name}"
}

resource "random_id" "project_suffix" {
  byte_length = 2
}

# Project lifecycle uses the seed-billed google.project_factory alias (user_project_override = false)
# so Day-0 creation and plan refresh do not require cloudresourcemanager to be pre-enabled on the
# target env project (Spec 01 §4.6). APIs are enabled separately via google_project_service below so
# CFF's internal service-agent data sources (gcs_sa/bq_sa) never bill workload APIs to the seed project.
module "project" {
  source = "git::${local.cff_repository}//modules/project?ref=${local.cff_version}"

  providers = {
    google      = google.project_factory
    google-beta = google-beta
  }

  name                = "${var.project_id}-${random_id.project_suffix.hex}"
  descriptive_name    = var.project_name
  parent              = local.normalized_parent
  billing_account     = var.billing_account_id
  auto_create_network = false
  deletion_policy     = var.deletion_policy
  labels              = local.mandatory_labels
}

# Enable project APIs via Service Usage under the seed-billed google.project_factory alias so Day-0
# env projects (which start with zero APIs) enable cleanly without invoking workload APIs on seed.
resource "google_project_service" "platform_apis" {
  provider = google.project_factory
  for_each = local.platform_apis

  project                    = module.project.project_id
  service                    = each.value
  disable_on_destroy         = false
  disable_dependent_services = false
}

module "vpc" {
  source = "git::${local.cff_repository}//modules/net-vpc?ref=${local.cff_version}"

  project_id              = module.project.project_id
  name                    = local.vpc_name
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  subnets = [
    {
      name                  = local.primary_subnet_name
      region                = var.region
      ip_cidr_range         = var.subnet_cidr
      enable_private_access = true
      flow_logs_config = var.enable_flow_logs ? {
        aggregation_interval = "INTERVAL_5_SEC"
        flow_sampling        = 0.5
        metadata             = "INCLUDE_ALL_METADATA"
      } : null
    }
  ]

  depends_on = [module.project, google_project_service.platform_apis]
}

module "firewall" {
  source = "git::${local.cff_repository}//modules/net-vpc-firewall?ref=${local.cff_version}"

  project_id = module.project.project_id
  network    = module.vpc.name

  default_rules_config = {
    disabled = true
  }

  ingress_rules = {
    "${local.vpc_name}-allow-iap-ssh" = {
      description   = "Allow SSH via Google Identity-Aware Proxy (35.235.240.0/20) to tagged instances."
      priority      = 1000
      source_ranges = ["35.235.240.0/20"]
      targets       = var.iap_ssh_target_tags
      rules = [
        {
          protocol = "tcp"
          ports    = ["22"]
        }
      ]
    }

    "${local.vpc_name}-allow-internal" = {
      description   = "Allow internal TCP, UDP, and ICMP traffic within the primary subnet."
      priority      = 1000
      source_ranges = [var.subnet_cidr]
      rules = [
        { protocol = "tcp" },
        { protocol = "udp" },
        { protocol = "icmp" },
      ]
    }

    "${local.vpc_name}-deny-all-ingress" = {
      deny          = true
      description   = "Explicit fallback deny rule for unmatched ingress traffic."
      priority      = 65534
      source_ranges = ["0.0.0.0/0"]
      rules = [
        { protocol = "all" }
      ]
    }
  }

  depends_on = [module.vpc]
}

module "cloud_nat" {
  source = "git::${local.cff_repository}//modules/net-cloudnat?ref=${local.cff_version}"
  count  = var.enable_cloud_nat ? 1 : 0

  project_id     = module.project.project_id
  region         = var.region
  name           = "${local.vpc_name}-${var.region}-nat"
  router_name    = "${local.vpc_name}-${var.region}-router"
  router_network = module.vpc.name
  logging_filter = "ERRORS_ONLY"

  depends_on = [module.vpc]
}

resource "google_monitoring_notification_channel" "budget_email" {
  project      = module.project.project_id
  display_name = "udp-${var.environment}-monthly-budget Email"
  type         = "email"

  labels = {
    email_address = var.budget_alert_email
  }

  depends_on = [module.project, google_project_service.platform_apis]
}

# Billing budgets are Billing-Account-scoped (no resource-level project attribute), so they use
# the seed-billed google.project_factory alias explicitly rather than user_project_override.
module "budget" {
  source = "git::${local.project_factory_repo}//modules/budget?ref=${local.project_factory_version}"

  providers = {
    google = google.project_factory
  }

  billing_account      = var.billing_account_id
  projects             = [module.project.project_id]
  display_name         = "udp-${var.environment}-monthly-budget"
  amount               = var.monthly_budget_usd
  alert_spent_percents = [0.5, 0.8, 1.0]
  alert_spend_basis    = "CURRENT_SPEND"

  monitoring_notification_channels = [
    google_monitoring_notification_channel.budget_email.id,
  ]

  depends_on = [module.project, google_project_service.platform_apis]
}

# Spec 04 REQ-02: catalog root bucket (empty anchor for the BigLake catalog default_location).
module "catalog_root_bucket" {
  source = "git::${local.cff_repository}//modules/gcs?ref=${local.cff_version}"

  project_id                  = module.project.project_id
  name                        = local.catalog_root_bucket_name
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  versioning                  = true
  soft_delete_retention       = var.soft_delete_retention_seconds
  force_destroy               = false

  labels = merge(local.mandatory_labels, {
    layer  = "bronze"
    domain = "platform"
  })

  depends_on = [module.project, google_project_service.platform_apis]
}

# Spec 04 REQ-03: one env-agnostic, multi-bucket BigLake Iceberg REST catalog for Bronze.
# Each bronze.<domain> namespace sets its own location in a domain bucket (Spec 05);
# the catalog root bucket only satisfies the required default_location.
resource "google_biglake_iceberg_catalog" "bronze" {
  project          = module.project.project_id
  name             = var.catalog_name
  catalog_type     = "CATALOG_TYPE_BIGLAKE"
  default_location = "gs://${module.catalog_root_bucket.name}"
  credential_mode  = "CREDENTIAL_MODE_VENDED_CREDENTIALS"
  deletion_policy  = var.catalog_deletion_policy

  depends_on = [module.project, google_project_service.platform_apis, module.catalog_root_bucket]
}

# Spec 04 REQ-03: regional Cloud Resource connection for BigQuery reads of Bronze Iceberg tables.
resource "google_bigquery_connection" "bronze" {
  project       = module.project.project_id
  connection_id = "udp-${var.environment}-bronze-conn"
  location      = var.region
  friendly_name = "udp-${var.environment}-bronze-conn"
  description   = "BigQuery read access to Bronze Iceberg tables in domain buckets (Spec 04)."

  cloud_resource {}

  depends_on = [module.project, google_project_service.platform_apis, module.catalog_root_bucket]
}
