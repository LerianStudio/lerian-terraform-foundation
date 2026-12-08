# Preserve the external-only module addresses. Once any group is static, these
# three shared, pod-dependent addons need root orchestration and address moves
# once per cluster. Networking addons always remain in the upstream module.
locals {
  network_addons = {
    kube-proxy = {
      most_recent                 = true
      resolve_conflicts_on_create = "NONE"
      before_compute              = true
    }
    vpc-cni = {
      most_recent                 = true
      resolve_conflicts_on_create = "NONE"
      before_compute              = true
    }
  }
  post_compute_addons = {
    coredns = {
      most_recent                 = true
      resolve_conflicts_on_create = "NONE"
      service_account_role_arn    = null
    }
    metrics-server = {
      most_recent                 = true
      resolve_conflicts_on_create = "NONE"
      service_account_role_arn    = null
    }
    aws-ebs-csi-driver = {
      most_recent                 = true
      resolve_conflicts_on_create = "NONE"
      service_account_role_arn    = module.ebs_csi_irsa_role.arn
    }
  }
  static_post_compute_addons = {
    for key, addon in local.post_compute_addons : key => addon
    if length(local.static_node_groups) > 0
  }
}

data "aws_eks_addon_version" "static_post_compute" {
  for_each = local.static_post_compute_addons

  addon_name         = each.key
  kubernetes_version = var.cluster_version
  most_recent        = each.value.most_recent
}

resource "aws_eks_addon" "static_post_compute" {
  for_each = local.static_post_compute_addons

  cluster_name                = module.eks.cluster_name
  addon_name                  = each.key
  addon_version               = data.aws_eks_addon_version.static_post_compute[each.key].version
  service_account_role_arn    = each.value.service_account_role_arn
  preserve                    = true
  resolve_conflicts_on_create = each.value.resolve_conflicts_on_create
  resolve_conflicts_on_update = "OVERWRITE"
  tags                        = module.naming.tags

  # Match the upstream defaults exactly, including its empty timeout block.
  timeouts {
    create = null
    update = null
    delete = null
  }

  # The upstream module now contains only networking addons and externally
  # owned compute. Static nodes do NOT depend on the whole module. Waiting here
  # for both paths also protects mixed clusters and Terraform -parallelism=1.
  depends_on = [module.eks, aws_eks_node_group.static]
}
