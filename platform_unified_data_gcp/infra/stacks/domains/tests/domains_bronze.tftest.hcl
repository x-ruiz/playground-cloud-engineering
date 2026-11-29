mock_provider "google" {}

mock_provider "google-beta" {}

variables {
  environment             = "dev"
  project_id              = "udp-dev-e5f6"
  region                  = "us-central1"
  biglake_service_account = "service-987654321098@gcp-sa-biglake.iam.gserviceaccount.com"
  bigquery_connection_sa  = "bqcx-987654321098-abcd@gcp-sa-bigquery-condel.iam.gserviceaccount.com"
}

# TC-005 & TC-008: empty domains map (unpromoted env) provisions zero buckets cleanly
run "empty_domains_produces_zero_buckets" {
  command = plan

  variables {
    domains = {}
  }

  assert {
    condition     = length(module.domain_bucket) == 0 && length(output.domain_buckets) == 0
    error_message = "Empty domains map must provision zero buckets and emit an empty domain_buckets output."
  }
}

# TC-004, TC-005, TC-006, TC-008: dev retention <= 30 omits Nearline, hardening, slug, IAM & outputs
run "dev_domains_hardening_lifecycle_iam_and_outputs" {
  command = plan

  variables {
    default_raw_retention_days = 30
    domains = {
      football   = yamldecode(file("tests/fixtures/valid/football/domain.yaml"))
      player_ops = yamldecode(file("tests/fixtures/valid/player_ops/domain.yaml"))
    }
  }

  # Upstream tag pinning
  assert {
    condition = alltrue([
      for m in values(local.module_versions) : can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", m.version))
    ]) && local.cff_version == local.module_versions["cloud-foundation-fabric"].version
    error_message = "infra/stacks/domains/module-versions.yaml must pin immutable vX.Y.Z tags."
  }

  # TC-005: underscore-to-hyphen slug & naming
  assert {
    condition     = module.domain_bucket["football"].bucket.name == "udp-dev-football-e5f6" && module.domain_bucket["player_ops"].bucket.name == "udp-dev-player-ops-e5f6"
    error_message = "Bucket names must convert underscores to hyphens and reuse the project suffix."
  }

  # TC-005: hardening & labels (default cost_center vs override)
  assert {
    condition = alltrue([
      for k, b in module.domain_bucket : (
        b.bucket.location == "us-central1" &&
        b.bucket.storage_class == "STANDARD" &&
        b.bucket.uniform_bucket_level_access == true &&
        b.bucket.public_access_prevention == "enforced" &&
        b.bucket.versioning[0].enabled == true &&
        b.bucket.soft_delete_policy[0].retention_duration_seconds == 604800 &&
        b.bucket.force_destroy == false &&
        b.bucket.labels["managed_by"] == "opentofu" &&
        b.bucket.labels["platform"] == "unified-data-platform" &&
        b.bucket.labels["environment"] == "dev" &&
        b.bucket.labels["layer"] == "bronze" &&
        b.bucket.labels["domain"] == k
      )
    ])
    error_message = "Every domain bucket must enforce hardening controls and mandatory + layer/domain labels."
  }

  assert {
    condition     = module.domain_bucket["football"].bucket.labels["cost_center"] == "engineering-playground" && module.domain_bucket["player_ops"].bucket.labels["cost_center"] == "sports-science"
    error_message = "Manifest cost_center must override stack default when set and fall back otherwise."
  }

  # TC-004: 30d omits Nearline; 90d override includes Nearline@30d; rules never touch iceberg/
  assert {
    condition = (
      length(module.domain_bucket["football"].bucket.lifecycle_rule) == 1 &&
      one(module.domain_bucket["football"].bucket.lifecycle_rule[0].action).type == "Delete" &&
      one(module.domain_bucket["football"].bucket.lifecycle_rule[0].condition).age == 30 &&
      toset(one(module.domain_bucket["football"].bucket.lifecycle_rule[0].condition).matches_prefix) == toset(["raw/", "quarantine/"])
    )
    error_message = "30-day retention must emit only a Delete rule on raw/ and quarantine/ (no Nearline transition)."
  }

  assert {
    condition = (
      length(module.domain_bucket["player_ops"].bucket.lifecycle_rule) == 2 &&
      anytrue([
        for r in module.domain_bucket["player_ops"].bucket.lifecycle_rule :
        one(r.action).type == "SetStorageClass" &&
        one(r.action).storage_class == "NEARLINE" &&
        one(r.condition).age == 30 &&
        toset(one(r.condition).matches_prefix) == toset(["raw/", "quarantine/"])
      ]) &&
      anytrue([
        for r in module.domain_bucket["player_ops"].bucket.lifecycle_rule :
        one(r.action).type == "Delete" &&
        one(r.condition).age == 90 &&
        toset(one(r.condition).matches_prefix) == toset(["raw/", "quarantine/"])
      ]) &&
      alltrue([
        for r in module.domain_bucket["player_ops"].bucket.lifecycle_rule :
        !contains(one(r.condition).matches_prefix, "iceberg/")
      ])
    )
    error_message = "Retention > 30 days must emit Nearline@30d and Delete@retention strictly on raw/ and quarantine/."
  }

  # TC-006: Spec 04 SA additive bucket IAM bindings
  assert {
    condition = alltrue([
      for k in keys(module.domain_bucket) : (
        google_storage_bucket_iam_member.biglake_object_user[k].bucket == module.domain_bucket[k].name &&
        google_storage_bucket_iam_member.biglake_object_user[k].role == "roles/storage.objectUser" &&
        google_storage_bucket_iam_member.biglake_object_user[k].member == "serviceAccount:service-987654321098@gcp-sa-biglake.iam.gserviceaccount.com" &&
        google_storage_bucket_iam_member.bigquery_connection_viewer[k].bucket == module.domain_bucket[k].name &&
        google_storage_bucket_iam_member.bigquery_connection_viewer[k].role == "roles/storage.objectViewer" &&
        google_storage_bucket_iam_member.bigquery_connection_viewer[k].member == "serviceAccount:bqcx-987654321098-abcd@gcp-sa-bigquery-condel.iam.gserviceaccount.com"
      )
    ])
    error_message = "Every domain bucket must grant objectUser to biglake_service_account and objectViewer to bigquery_connection_sa."
  }

  # TC-008: domain_buckets output schema
  assert {
    condition = (
      output.domain_buckets["football"].name == "udp-dev-football-e5f6" &&
      output.domain_buckets["football"].uri == "gs://udp-dev-football-e5f6" &&
      output.domain_buckets["football"].raw_uri == "gs://udp-dev-football-e5f6/raw/" &&
      output.domain_buckets["football"].quarantine_uri == "gs://udp-dev-football-e5f6/quarantine/" &&
      output.domain_buckets["football"].iceberg_uri == "gs://udp-dev-football-e5f6/iceberg/" &&
      output.domain_buckets["football"].raw_retention_days == 30 &&
      output.domain_buckets["football"].enable_streaming == false &&
      output.domain_buckets["player_ops"].name == "udp-dev-player-ops-e5f6" &&
      output.domain_buckets["player_ops"].raw_retention_days == 90 &&
      output.domain_buckets["player_ops"].enable_streaming == true
    )
    error_message = "domain_buckets output must expose all Spec 05 §4.5 fields with resolved values."
  }
}

# TC-004: prod default 365-day retention when manifest omits storage.raw_retention_days
run "prod_default_retention_applies_nearline_and_365d_delete" {
  command = plan

  variables {
    environment                = "prod"
    project_id                 = "udp-prod-a1b2"
    default_raw_retention_days = 365
    domains = {
      finance = {
        schema_version    = 1
        domain            = "finance"
        business_function = "Corporate finance analytics"
        owner_group       = "finance-owners@example.com"
        description       = "General ledger and revenue reporting datasets"
      }
    }
  }

  assert {
    condition = (
      module.domain_bucket["finance"].bucket.name == "udp-prod-finance-a1b2" &&
      output.domain_buckets["finance"].raw_retention_days == 365 &&
      output.domain_buckets["finance"].enable_streaming == false &&
      length(module.domain_bucket["finance"].bucket.lifecycle_rule) == 2
    )
    error_message = "Prod default retention (365d) must apply when manifest omits storage.raw_retention_days."
  }
}

# TC-007: negative validations
run "reject_key_domain_mismatch" {
  command = plan
  variables {
    domains = {
      wrong_key = yamldecode(file("tests/fixtures/valid/football/domain.yaml"))
    }
  }
  expect_failures = [var.domains]
}

run "reject_bad_owner_group" {
  command = plan
  variables {
    domains = {
      football = {
        schema_version    = 1
        domain            = "football"
        business_function = "Sports analytics"
        owner_group       = "not-an-email"
        description       = "Valid length description for testing bad owner email"
      }
    }
  }
  expect_failures = [var.domains]
}

run "reject_bad_schema_version" {
  command = plan
  variables {
    domains = {
      football = {
        schema_version    = 2
        domain            = "football"
        business_function = "Sports analytics"
        owner_group       = "football@example.com"
        description       = "Valid length description for testing bad schema version"
      }
    }
  }
  expect_failures = [var.domains]
}

run "reject_invalid_environment" {
  command = plan
  variables {
    environment = "staging"
  }
  expect_failures = [var.environment]
}

run "reject_low_retention_days" {
  command = plan
  variables {
    default_raw_retention_days = 6
  }
  expect_failures = [var.default_raw_retention_days]
}

run "reject_low_soft_delete_retention" {
  command = plan
  variables {
    soft_delete_retention_seconds = 86400
  }
  expect_failures = [var.soft_delete_retention_seconds]
}

run "reject_malformed_biglake_sa" {
  command = plan
  variables {
    biglake_service_account = "not-a-service-account@example.com"
  }
  expect_failures = [var.biglake_service_account]
}

run "reject_malformed_bq_connection_sa" {
  command = plan
  variables {
    bigquery_connection_sa = "invalid-email"
  }
  expect_failures = [var.bigquery_connection_sa]
}
