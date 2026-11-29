include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

locals {
  # Immutable domains stack release pin, managed by .github/workflows/udp-domains-promote.yml.
  domains_version = yamldecode(file("${get_terragrunt_dir()}/release.yaml")).domains_version

  # Discover all prod-promoted domain manifests under infra/envs/prod/domains/<domain>/domain.yaml.
  domain_manifest_files = fileset(get_terragrunt_dir(), "*/domain.yaml")
  domains = {
    for rel_path in local.domain_manifest_files :
    dirname(rel_path) => yamldecode(file("${get_terragrunt_dir()}/${rel_path}"))
  }
}

dependency "platform" {
  config_path  = "../platform"
  skip_outputs = include.root.locals.offline_test || include.root.locals.mock_dependency_outputs

  mock_outputs = {
    project_id              = "udp-prod-0000"
    biglake_service_account = "service-000000000000@gcp-sa-biglake.iam.gserviceaccount.com"
    bigquery_connection_sa  = "bqcx-000000000000-mock@gcp-sa-bigquery-condel.iam.gserviceaccount.com"
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "test"]
}

# prod/domains is isolated from main HEAD: it only ever deploys the tagged infra/stacks/domains release
# pinned in release.yaml. The local relative path is used solely for offline validate/tests.
terraform {
  source = include.root.locals.offline_test ? "../../../stacks/domains//." : "${include.root.locals.domains_git_source}?ref=${local.domains_version}"
}

inputs = {
  environment                = "prod"
  project_id                 = dependency.platform.outputs.project_id
  biglake_service_account    = dependency.platform.outputs.biglake_service_account
  bigquery_connection_sa     = dependency.platform.outputs.bigquery_connection_sa
  domains                    = local.domains
  default_raw_retention_days = 365
}
