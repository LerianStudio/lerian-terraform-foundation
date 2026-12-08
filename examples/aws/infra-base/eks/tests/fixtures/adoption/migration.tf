moved {
  from = module.eks.module.eks_managed_node_group["default"].aws_eks_node_group.this[0]
  to   = aws_eks_node_group.static["default"]
}
moved {
  from = module.eks.module.eks_managed_node_group["default"].aws_iam_role.this[0]
  to   = aws_iam_role.static_node["default"]
}
moved {
  from = module.eks.module.eks_managed_node_group["default"].aws_launch_template.this[0]
  to   = aws_launch_template.static_node["default"]
}
moved {
  from = module.eks.module.eks_managed_node_group["default"].aws_iam_role_policy_attachment.this["AmazonEKSWorkerNodePolicy"]
  to   = aws_iam_role_policy_attachment.static_node["default/AmazonEKSWorkerNodePolicy"]
}
moved {
  from = module.eks.module.eks_managed_node_group["default"].aws_iam_role_policy_attachment.this["AmazonEC2ContainerRegistryReadOnly"]
  to   = aws_iam_role_policy_attachment.static_node["default/AmazonEC2ContainerRegistryReadOnly"]
}
moved {
  from = module.eks.module.eks_managed_node_group["default"].aws_iam_role_policy_attachment.this["AmazonEKS_CNI_Policy"]
  to   = aws_iam_role_policy_attachment.static_node["default/AmazonEKS_CNI_Policy"]
}
moved {
  from = module.eks.module.eks_managed_node_group["default"].module.user_data.null_resource.validate_cluster_service_cidr
  to   = module.static_node_user_data["default"].null_resource.validate_cluster_service_cidr
}

# Shared addon move: once per cluster, when the first static group is adopted.
moved {
  from = module.eks.aws_eks_addon.this["coredns"]
  to   = aws_eks_addon.static_post_compute["coredns"]
}

# Shared addon move: once per cluster, when the first static group is adopted.
moved {
  from = module.eks.aws_eks_addon.this["metrics-server"]
  to   = aws_eks_addon.static_post_compute["metrics-server"]
}

# Shared addon move: once per cluster, when the first static group is adopted.
moved {
  from = module.eks.aws_eks_addon.this["aws-ebs-csi-driver"]
  to   = aws_eks_addon.static_post_compute["aws-ebs-csi-driver"]
}
