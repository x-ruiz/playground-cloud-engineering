output "domain_buckets" {
  description = "Map of domain name => provisioned Bronze GCS bucket metadata and prefixes (Spec 05 §4.5)."
  value = {
    for domain_key, resolved in local.resolved_domains : domain_key => {
      name               = module.domain_bucket[domain_key].name
      uri                = "gs://${module.domain_bucket[domain_key].name}"
      raw_uri            = "gs://${module.domain_bucket[domain_key].name}/raw/"
      quarantine_uri     = "gs://${module.domain_bucket[domain_key].name}/quarantine/"
      iceberg_uri        = "gs://${module.domain_bucket[domain_key].name}/iceberg/"
      raw_retention_days = resolved.raw_retention_days
      enable_streaming   = resolved.enable_streaming
    }
  }
}
