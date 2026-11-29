# Shared Terragrunt root for platform_unified_data_gcp environments (dev, uat, prod)
# and sibling units (platform, domains).
#
# Drives OpenTofu, exposes `platform_git_source` and `domains_git_source` for tagged uat/prod
# release pins, and generates backend.tf, encryption.tf, and provider.tf.
#
# State isolation (Spec 01 §4.3, Spec 05 REQ-02):
#   - <env>/platform -> envs/<env>          (preserves live dev state with zero migration)
#   - <env>/domains  -> envs/<env>/domains  (strictly isolated per-domain state)

terraform_binary = "tofu"

locals {
  env_rel_path = path_relative_to_include()
  env_parts    = split("/", local.env_rel_path)
  env_name     = local.env_parts[0]
  unit_name    = local.env_parts[1]
  is_platform  = local.unit_name == "platform"
  state_prefix = local.is_platform ? "envs/${local.env_name}" : "envs/${local.env_name}/${local.unit_name}"

  offline_test            = get_env("UDP_GCP_OFFLINE_TEST", "false") == "true"
  ephemeral_plan_unit     = get_env("UDP_GCP_EPHEMERAL_PLAN_UNIT", local.unit_name)
  ephemeral_plan_state    = get_env("UDP_GCP_EPHEMERAL_PLAN_STATE", "false") == "true" && local.ephemeral_plan_unit == local.unit_name
  mock_dependency_outputs = get_env("UDP_GCP_MOCK_DEPENDENCY_OUTPUTS", "false") == "true"
  disable_remote_state    = local.offline_test || local.ephemeral_plan_state
  region                  = get_env("UDP_GCP_REGION", "us-central1")
  state_bucket            = local.disable_remote_state ? "offline-placeholder-bucket" : get_env("UDP_GCP_STATE_BUCKET")
  state_kms_key_id        = local.disable_remote_state ? "offline-placeholder-kms-key" : get_env("UDP_GCP_STATE_KMS_KEY_ID")

  # Tagged Git sources for uat/prod (`${*_git_source}?ref=<tag>`).
  # Graduation portability: override UDP_GCP_PLATFORM_REPO for a standalone repository;
  # in-repo subpaths are derived from this file's location relative to the Git root.
  platform_repo         = get_env("UDP_GCP_PLATFORM_REPO", "https://github.com/x-ruiz/playground-cloud-engineering.git")
  platform_repo_subpath = trimprefix(trimprefix(abspath("${get_parent_terragrunt_dir()}/../stacks/platform"), get_repo_root()), "/")
  platform_git_source   = "git::${local.platform_repo}//${local.platform_repo_subpath}"
  domains_repo_subpath  = trimprefix(trimprefix(abspath("${get_parent_terragrunt_dir()}/../stacks/domains"), get_repo_root()), "/")
  domains_git_source    = "git::${local.platform_repo}//${local.domains_repo_subpath}"

  project_factory_provider_hcl = <<-EOF

    # Seed-billed provider alias: used strictly by module.project (project creation, refresh, and
    # API enablement) and module.budget (billing-account-level resource). Keeps user_project_override
    # off so Day-0 projects (which start with zero APIs) and env projects without
    # cloudresourcemanager enabled never hit a chicken-and-egg 403 SERVICE_DISABLED error.
    provider "google" {
      alias                 = "project_factory"
      region                = "${local.region}"
      user_project_override = false
    }
  EOF

  project_factory_provider_block = local.is_platform ? local.project_factory_provider_hcl : ""
}

generate "backend" {
  path      = "backend.tf"
  if_exists = "overwrite_terragrunt"
  disable   = local.disable_remote_state
  contents  = <<-EOF
    terraform {
      backend "gcs" {
        bucket = "${local.state_bucket}"
        prefix = "${local.state_prefix}"
      }
    }
  EOF
}

generate "encryption" {
  path      = "encryption.tf"
  if_exists = "overwrite_terragrunt"
  disable   = local.disable_remote_state
  contents  = <<-EOF
    terraform {
      encryption {
        key_provider "gcp_kms" "state" {
          kms_encryption_key = "${local.state_kms_key_id}"
          key_length         = 32
        }

        method "aes_gcm" "state" {
          keys = key_provider.gcp_kms.state
        }

        state {
          method   = method.aes_gcm.state
          enforced = true
        }

        plan {
          method   = method.aes_gcm.state
          enforced = true
        }
      }
    }
  EOF
}

generate "provider" {
  path      = "provider.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<-EOF
    # Default providers: bill workload API quota (compute, storage, monitoring, biglake, bigquery)
    # to the target env project rather than the CI identity's seed project (Spec 01 §4.6).
    provider "google" {
      region                = "${local.region}"
      user_project_override = true
    }

    provider "google-beta" {
      region                = "${local.region}"
      user_project_override = true
    }
    ${local.project_factory_provider_block}
  EOF
}

inputs = merge(
  {
    region        = local.region
    platform_name = "unified-data-platform"
    cost_center   = "engineering-playground"
  },
  local.is_platform ? {
    platform_folder_id = local.offline_test ? "folders/123456789012" : get_env("UDP_GCP_PLATFORM_FOLDER_ID")
    billing_account_id = local.offline_test ? "01ABCD-23EFGH-45IJKL" : get_env("UDP_GCP_BILLING_ACCOUNT_ID")
    budget_alert_email = local.offline_test ? "alerts@example.com" : get_env("UDP_GCP_BUDGET_ALERT_EMAIL")
    deletion_policy    = "PREVENT"
  } : {}
)
