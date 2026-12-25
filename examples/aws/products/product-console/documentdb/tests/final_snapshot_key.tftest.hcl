# Only the stack's key decrypts the final snapshot, so its policy must refuse
# ScheduleKeyDeletion while one is taken. Real provider, placeholder credentials:
# mock_provider would replace the rendered policy. Nothing here reaches AWS.
provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_vpc.selected
  values = { id = "vpc-12345678", cidr_block = "10.0.0.0/16" }
}

override_data {
  target = data.aws_subnets.selected
  values = { ids = ["subnet-12345678", "subnet-87654321"] }
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
}

# The module index is required: an override without it does not match.
override_data {
  target = module.docdb_kms_key[0].data.aws_caller_identity.current
  values = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:user/test" }
}

variables {
  product     = "product-console"
  environment = "stg"
}

run "final_snapshot_keeps_its_key" {
  command = plan

  module {
    source = "../../../_modules/mongodb-documentdb"
  }

  variables {
    skip_final_snapshot = false
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(module.docdb_kms_key[0].key_policy).Statement :
      [s.Principal, s.Action, s.Resource] if s.Effect == "Deny"
    ]) == jsonencode([[{ AWS = "*" }, "kms:ScheduleKeyDeletion", "*"]])
    error_message = "The key of a stack that keeps a final snapshot can be scheduled for deletion."
  }
}

run "no_final_snapshot_leaves_the_key_deletable" {
  command = plan

  module {
    source = "../../../_modules/mongodb-documentdb"
  }

  variables {
    skip_final_snapshot = true
  }

  assert {
    condition     = length([for s in jsondecode(module.docdb_kms_key[0].key_policy).Statement : s if s.Effect == "Deny"]) == 0
    error_message = "Without a final snapshot the key must go away with the stack."
  }
}
