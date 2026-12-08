# Stateful mocked applies create test state only; they never call AWS.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:role/test" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com" }
  }
  mock_data "aws_iam_session_context" {
    defaults = { issuer_arn = "arn:aws:iam::123456789012:role/test" }
  }
  mock_data "aws_vpc" {
    defaults = { id = "vpc-12345678", cidr_block = "10.0.0.0/16" }
  }
  mock_data "aws_subnets" {
    defaults = { ids = ["subnet-12345678", "subnet-87654321"] }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "1.36.0-20261201" }
  }
  mock_data "aws_eks_addon_version" {
    defaults = { version = "v1.0.0-eksbuild.1" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", default_version = 1, latest_version = 1 }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/test" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/test" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-east-1:123456789012:key/00000000-0000-0000-0000-000000000000" }
  }
  mock_resource "aws_iam_openid_connect_provider" {
    defaults = { arn = "arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/TEST" }
  }
  mock_resource "aws_eks_cluster" {
    defaults = {
      id                        = "lerian-dev-eks" # Real EKS cluster ID is its name.
      arn                       = "arn:aws:eks:us-east-1:123456789012:cluster/lerian-dev-eks"
      certificate_authority     = [{ data = "dGVzdA==" }]
      identity                  = [{ oidc = [{ issuer = "https://oidc.eks.us-east-1.amazonaws.com/id/TEST" }] }]
      kubernetes_network_config = { service_ipv4_cidr = "172.20.0.0/16" }
    }
  }
}
mock_provider "tls" {}
mock_provider "time" {}
mock_provider "cloudinit" {}
mock_provider "null" {}

variables {
  environment = "dev"
  # Role provisioning does not determine desired capacity ownership.
  create_autoscaler_role = false
  node_groups = {
    static   = { desired_capacity_owner = "terraform", min_size = 1, max_size = 5, desired_size = 2 }
    external = { min_size = 1, max_size = 5, desired_size = 2 }
  }
}

run "initial_capacity" {
  command = apply
  assert {
    condition     = output.node_group_capacity_owners == { static = "terraform", external = "external" }
    error_message = "Ownership must be explicit per group and default to external, independent of the IRSA flag."
  }
}

run "fresh_all_static_cluster" {
  command   = apply
  state_key = "fresh-static"
  variables {
    node_groups = { default = { desired_capacity_owner = "terraform", min_size = 1, max_size = 5, desired_size = 2 } }
  }
  assert {
    condition = (
      length(module.eks.eks_managed_node_groups) == 0 &&
      toset(keys(module.eks.cluster_addons)) == toset(["vpc-cni", "kube-proxy"]) &&
      toset(keys(aws_eks_addon.static_post_compute)) == toset(["coredns", "metrics-server", "aws-ebs-csi-driver"])
    )
    error_message = "All-static clusters must separate prerequisite networking and pod-dependent addons."
  }
}

run "desired_two_to_three" {
  command = plan
  variables {
    node_groups = {
      static   = { desired_capacity_owner = "terraform", min_size = 1, max_size = 5, desired_size = 3 }
      external = { min_size = 1, max_size = 5, desired_size = 3 }
    }
  }
}

run "raise_min_and_desired_together" {
  command = plan
  variables {
    node_groups = {
      static   = { desired_capacity_owner = "terraform", min_size = 3, max_size = 5, desired_size = 3 }
      external = { min_size = 1, max_size = 5, desired_size = 2 }
    }
  }
}

# Establish a different live desired capacity in the mock state; a following
# plan with the original intent models reconciliation after external drift.
run "simulate_desired_drift" {
  command = apply
  variables {
    node_groups = {
      static   = { desired_capacity_owner = "terraform", min_size = 1, max_size = 5, desired_size = 4 }
      external = { min_size = 1, max_size = 5, desired_size = 2 }
    }
  }
}

run "reconcile_static_drift" {
  command = plan
}

# Terraform >=1.11 state_key shares mock state between these two configurations.
run "legacy_before_adoption" {
  command   = apply
  state_key = "adoption"
  module { source = "./tests/fixtures/legacy" }
  variables {
    node_groups = { default = { min_size = 1, max_size = 5, desired_size = 2 } }
  }
}

run "adopt_without_replacement" {
  command   = plan
  state_key = "adoption"
  module { source = "./tests/fixtures/adoption" }
  variables {
    node_groups = { default = { desired_capacity_owner = "terraform", min_size = 1, max_size = 5, desired_size = 2 } }
  }
}

run "role_flag_does_not_select_ownership" {
  command = plan
  variables { create_autoscaler_role = true }
  assert {
    condition = (
      output.node_group_capacity_owners == { static = "terraform", external = "external" } &&
      !contains(keys(local.static_node_groups.static.tags), "k8s.io/cluster-autoscaler/enabled") &&
      local.external_node_groups.external.tags["k8s.io/cluster-autoscaler/enabled"] == "true"
    )
    error_message = "Role provisioning must preserve explicit ownership and only advertise external groups."
  }
}

run "reject_static_private_security_group" {
  command = plan
  variables {
    node_groups = { default = { desired_capacity_owner = "terraform", create_security_group = true } }
  }
  expect_failures = [var.node_groups]
}

run "reject_static_discovery_override" {
  command = plan
  variables {
    node_groups = { default = { desired_capacity_owner = "terraform", tags = { "k8s.io/cluster-autoscaler/enabled" = "true" } } }
  }
  expect_failures = [var.node_groups]
}

run "reject_static_global_discovery_override" {
  command = plan
  variables {
    extra_tags = { "k8s.io/cluster-autoscaler/enabled" = "true" }
  }
  expect_failures = [aws_eks_node_group.static["static"]]
}

run "reject_unknown_owner" {
  command = plan
  variables {
    node_groups = { default = { desired_capacity_owner = "automatic" } }
  }
  expect_failures = [var.node_groups]
}
