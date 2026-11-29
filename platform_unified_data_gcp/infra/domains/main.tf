locals {
  # Upstream module repository & tag (OpenTofu 1.8+ Early Evaluation in module.source).
  # Sourced from module-versions.yaml so every udp-domains-vX.Y.Z tag freezes them atomically.
  module_versions = yamldecode(file("${path.module}/module-versions.yaml")).modules
  cff_repository  = local.module_versions["cloud-foundation-fabric"].repository
  cff_version     = local.module_versions["cloud-foundation-fabric"].version

  # Reuse the environment project's trailing random -xxxx suffix (Spec 01 / Spec 04).
  project_id_parts = split("-", var.project_id)
  project_suffix   = element(local.project_id_parts, length(local.project_id_parts) - 1)

  # Resolve per-domain derived values (DNS-safe slug, effective retention, cost_center, streaming).
  resolved_domains = {
    for domain_key, cfg in var.domains : domain_key => {
      domain             = cfg.domain
      slug               = replace(cfg.domain, "_", "-")
      bucket_name        = "udp-${var.environment}-${replace(cfg.domain, "_", "-")}-${local.project_suffix}"
      cost_center        = coalesce(cfg.cost_center, var.cost_center)
      raw_retention_days = coalesce(try(cfg.storage.raw_retention_days, null), var.default_raw_retention_days)
      enable_streaming   = coalesce(try(cfg.ingestion.enable_streaming, null), false)
    }
  }
}

# Spec 05 REQ-05 & REQ-06: one hardened Bronze GCS bucket per promoted domain manifest,
# with prefix-scoped lifecycle rules (raw/ and quarantine/ only; never iceberg/) and
# additive bucket-level IAM for the Spec 04 BigLake catalog and BigQuery connection SAs.
module "domain_bucket" {
  for_each = local.resolved_domains
  source   = "git::${local.cff_repository}//modules/gcs?ref=${local.cff_version}"

  project_id                  = var.project_id
  name                        = each.value.bucket_name
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  versioning                  = true
  soft_delete_retention       = var.soft_delete_retention_seconds
  force_destroy               = false

  labels = {
    managed_by  = "opentofu"
    platform    = var.platform_name
    environment = var.environment
    cost_center = each.value.cost_center
    layer       = "bronze"
    domain      = each.value.domain
  }

  lifecycle_rules = merge(
    {
      raw_quarantine_delete = {
        action = {
          type = "Delete"
        }
        condition = {
          age            = each.value.raw_retention_days
          matches_prefix = ["raw/", "quarantine/"]
        }
      }
    },
    each.value.raw_retention_days > 30 ? {
      raw_quarantine_nearline = {
        action = {
          type          = "SetStorageClass"
          storage_class = "NEARLINE"
        }
        condition = {
          age            = 30
          matches_prefix = ["raw/", "quarantine/"]
        }
      }
    } : {}
  )
}

# Spec 05 §4.6: additive bucket-level IAM granting the Spec 04 BigLake catalog SA
# objectUser (vended credentials) and the BigQuery connection SA objectViewer (read-only Bronze).
resource "google_storage_bucket_iam_member" "biglake_object_user" {
  for_each = local.resolved_domains

  bucket = module.domain_bucket[each.key].name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${var.biglake_service_account}"
}

resource "google_storage_bucket_iam_member" "bigquery_connection_viewer" {
  for_each = local.resolved_domains

  bucket = module.domain_bucket[each.key].name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${var.bigquery_connection_sa}"
}
