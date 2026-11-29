include "root" {
  path   = find_in_parent_folders("root.hcl")
  expose = true
}

locals {
  # Discover all dev domain manifests under infra/envs/dev/domains/<domain>/domain.yaml.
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
    project_id              = "udp-dev-0000"
    biglake_service_account = "service-000000000000@gcp-sa-biglake.iam.gserviceaccount.com"
    bigquery_connection_sa  = "bqcx-000000000000-mock@gcp-sa-bigquery-condel.iam.gserviceaccount.com"
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "test"]
}

# dev/domains tracks infra/stacks/domains on main HEAD for fast iteration.
terraform {
  source = "../../../stacks/domains//."
}

inputs = {
  environment                = "dev"
  project_id                 = dependency.platform.outputs.project_id
  biglake_service_account    = dependency.platform.outputs.biglake_service_account
  bigquery_connection_sa     = dependency.platform.outputs.bigquery_connection_sa
  domains                    = local.domains
  default_raw_retention_days = 30
}
