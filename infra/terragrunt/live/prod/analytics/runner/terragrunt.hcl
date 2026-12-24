include "root" {
  path = find_in_parent_folders("root.hcl")
}

locals {
  env = read_terragrunt_config(find_in_parent_folders("env.hcl")).locals
}

terraform {
  source = "${get_repo_root()}/infra/terragrunt/modules/analytics/runner"
}

# The raw tables the models read: the ELT half's, in the same environment.
dependency "raw_zone" {
  config_path = "../../elt/raw-zone"

  mock_outputs = {
    bucket_arn    = "arn:aws:s3:::mock-raw-bucket"
    database_name = "mock_raw"
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan", "providers", "show"]
}

dependency "warehouse" {
  config_path = "../warehouse"

  mock_outputs = {
    bucket_name    = "mock-warehouse"
    bucket_arn     = "arn:aws:s3:::mock-warehouse"
    workgroup_name = "mock"
    database_names = { bronze = "mock_bronze", silver = "mock_silver", gold = "mock_gold" }
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan", "providers", "show"]
}

dependency "registry" {
  config_path = "../../../shared/analytics/registry"

  mock_outputs                            = { repository_url = "000000000000.dkr.ecr.us-east-2.amazonaws.com/mock" }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan", "providers", "show"]
}

inputs = {
  function_name = "${local.env.name}-runner"

  # Pushed once by hand before this stack is first applied (see the README); deploys
  # replace it.
  initial_image_uri = "${dependency.registry.outputs.repository_url}:initial"

  schema_prefix         = replace(local.env.name, "-", "_")
  layer_database_names  = dependency.warehouse.outputs.database_names
  workgroup_name        = dependency.warehouse.outputs.workgroup_name
  warehouse_bucket_name = dependency.warehouse.outputs.bucket_name
  warehouse_bucket_arn  = dependency.warehouse.outputs.bucket_arn
  alert_topic_name      = local.env.alert_topic_name
  log_retention_days    = local.env.log_retention_days

  raw_database_name = dependency.raw_zone.outputs.database_name
  raw_bucket_arn    = dependency.raw_zone.outputs.bucket_arn
}
