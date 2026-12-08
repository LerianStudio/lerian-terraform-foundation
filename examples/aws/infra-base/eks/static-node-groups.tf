# Static capacity has one owner: this root's aws_eks_node_group. The upstream
# module deliberately ignores desired_size and remains the external-owner path.
# Existing groups MUST adopt their current IDs using reviewed address moves.
# See README before opting in; changing the selector alone is NOT a migration.

data "aws_partition" "static" {
  count = length(local.static_node_groups) > 0 ? 1 : 0
}

data "aws_iam_policy_document" "static_node_assume_role" {
  count = length(local.static_node_groups) > 0 ? 1 : 0
  statement {
    sid     = "EKSNodeAssumeRole"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "static_node" {
  for_each = local.static_node_groups

  name                  = each.value.iam_role_name
  description           = "EKS managed node group IAM role"
  assume_role_policy    = data.aws_iam_policy_document.static_node_assume_role[0].json
  force_detach_policies = true
  tags                  = each.value.tags

  # Opt-in is not permission to replace a live role/node group.
  lifecycle { prevent_destroy = true }
}

locals {
  static_node_policies = {
    for item in flatten([
      for key in keys(local.static_node_groups) : [
        for policy in ["AmazonEKSWorkerNodePolicy", "AmazonEC2ContainerRegistryReadOnly", "AmazonEKS_CNI_Policy"] : {
          key = key, policy = policy
        }
      ]
    ]) : "${item.key}/${item.policy}" => item
  }
}

resource "aws_iam_role_policy_attachment" "static_node" {
  for_each = local.static_node_policies

  role       = aws_iam_role.static_node[each.value.key].name
  policy_arn = "arn:${data.aws_partition.static[0].partition}:iam::aws:policy/${each.value.policy}"
}

# Reuse only the published bootstrap renderer, not the upstream node-group
# resource. Defaults match this root's existing EKS-managed AMI bootstrap path.
module "static_node_user_data" {
  for_each = local.static_node_groups
  source   = "terraform-aws-modules/eks/aws//modules/_user_data"
  version  = "21.30.2"

  ami_type             = each.value.ami_type
  cluster_name         = module.eks.cluster_name
  cluster_endpoint     = module.eks.cluster_endpoint
  cluster_auth_base64  = module.eks.cluster_certificate_authority_data
  cluster_ip_family    = module.eks.cluster_ip_family
  cluster_service_cidr = module.eks.cluster_service_cidr
}

resource "aws_launch_template" "static_node" {
  for_each = local.static_node_groups

  # The upstream root uses the MAP KEY as the prefix, not the physical group
  # name. Keep it identical so a state-address adoption does not replace the LT.
  name_prefix            = "${each.key}-"
  description            = "Custom launch template for ${each.value.name} EKS managed node group"
  update_default_version = true
  image_id               = "" # Upstream default: EKS chooses the AMI; avoids adoption diff.
  user_data              = module.static_node_user_data[each.key].user_data
  vpc_security_group_ids = compact([
    each.value.attach_cluster_primary_security_group ? module.eks.cluster_primary_security_group_id : null,
    module.eks.node_security_group_id,
  ])

  # Preserve the root's storage settings exactly; capacity does not change disks.
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.node_groups[each.key].disk_size
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  dynamic "tag_specifications" {
    for_each = toset(["instance", "volume", "network-interface"])
    content {
      resource_type = tag_specifications.value
      tags          = merge(each.value.tags, { Name = each.value.name })
    }
  }

  tags       = each.value.tags
  depends_on = [aws_iam_role_policy_attachment.static_node]
  lifecycle { prevent_destroy = true }
}

# Preserve the existing root's latest-AMI release selection (capacity changes
# do not introduce a separate AMI policy). Review any AMI update separately.
locals {
  static_ami_release_paths = {
    AL2_x86_64             = "amazon-linux-2"
    AL2_x86_64_GPU         = "amazon-linux-2-gpu"
    AL2_ARM_64             = "amazon-linux-2-arm64"
    AL2023_x86_64_STANDARD = "amazon-linux-2023/x86_64/standard"
    AL2023_ARM_64_STANDARD = "amazon-linux-2023/arm64/standard"
    AL2023_x86_64_NVIDIA   = "amazon-linux-2023/x86_64/nvidia"
    AL2023_x86_64_NEURON   = "amazon-linux-2023/x86_64/neuron"
  }
}

data "aws_ssm_parameter" "static_node_ami" {
  for_each = local.static_node_groups
  name = startswith(each.value.ami_type, "BOTTLEROCKET_") ? (
    "/aws/service/bottlerocket/aws-k8s-${var.cluster_version}/${each.value.ami_type == "BOTTLEROCKET_ARM_64" ? "arm64" : "x86_64"}/latest/image_version"
  ) : "/aws/service/eks/optimized-ami/${var.cluster_version}/${local.static_ami_release_paths[each.value.ami_type]}/recommended/release_version"
}

resource "aws_eks_node_group" "static" {
  for_each = local.static_node_groups

  # With static groups, this output contains only prerequisite networking
  # addons. This edge does not make nodes wait for the whole module/pod addons.
  cluster_name    = module.eks.cluster_addons["vpc-cni"].cluster_name
  node_group_name = each.value.name
  node_role_arn   = aws_iam_role.static_node[each.key].arn
  subnet_ids      = data.aws_subnets.selected.ids

  # One provider operation sends the complete scaling configuration, including
  # desired. This avoids min > live desired failing before a later desired write.
  scaling_config {
    min_size     = each.value.min_size
    max_size     = each.value.max_size
    desired_size = each.value.desired_size
  }

  ami_type        = each.value.ami_type
  release_version = nonsensitive(data.aws_ssm_parameter.static_node_ami[each.key].value)
  version         = var.cluster_version
  capacity_type   = each.value.capacity_type
  instance_types  = each.value.instance_types
  labels          = each.value.labels

  launch_template {
    id      = aws_launch_template.static_node[each.key].id
    version = aws_launch_template.static_node[each.key].default_version
  }

  dynamic "taint" {
    for_each = each.value.taints
    content {
      key    = taint.value.key
      value  = taint.value.value
      effect = taint.value.effect
    }
  }

  update_config { max_unavailable_percentage = 33 }
  tags = merge(each.value.tags, { Name = each.value.name })

  # Do not depend on the whole cluster module: CoreDNS/other addons need nodes
  # before they can become healthy. Cluster/access/SG dependencies are implicit.
  depends_on = [aws_iam_role_policy_attachment.static_node]
  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = alltrue([for key in keys(each.value.tags) : !startswith(key, "k8s.io/cluster-autoscaler/")])
      error_message = "Terraform-owned groups must not carry Cluster Autoscaler discovery tags, including through extra_tags. Verify external controllers before opting in."
    }
  }
}
