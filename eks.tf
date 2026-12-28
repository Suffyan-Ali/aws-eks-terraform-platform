locals {
  k8s_version = "1.37"
  private_ids = [for subnet in aws_subnet.private : subnet.id]
  asg_name    = aws_eks_node_group.workers.resources[0].autoscaling_groups[0].name
}

resource "aws_cloudwatch_log_group" "control" {
  name              = "/aws/eks/${var.name}/cluster"
  retention_in_days = 14
}

resource "aws_eks_cluster" "lab" {
  name                          = var.name
  version                       = local.k8s_version
  role_arn                      = aws_iam_role.infra["control"].arn
  enabled_cluster_log_types     = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  bootstrap_self_managed_addons = false
  upgrade_policy { support_type = "STANDARD" }
  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false
  }
  vpc_config {
    subnet_ids              = local.private_ids
    endpoint_private_access = true
    endpoint_public_access  = var.operator_cidr != null
    public_access_cidrs     = var.operator_cidr == null ? null : [var.operator_cidr]
  }
  depends_on = [aws_iam_role_policy_attachment.infra, aws_cloudwatch_log_group.control]
}

resource "aws_eks_access_entry" "operator" {
  cluster_name  = aws_eks_cluster.lab.name
  principal_arn = var.operator_role_arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "operator" {
  cluster_name  = aws_eks_cluster.lab.name
  principal_arn = aws_eks_access_entry.operator.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
  access_scope { type = "cluster" }
}

# Install node-level DaemonSets before joining workers. CoreDNS and Metrics
# Server are Deployments and must wait for schedulable capacity.
resource "aws_eks_addon" "agent" {
  cluster_name = aws_eks_cluster.lab.name
  addon_name   = "eks-pod-identity-agent"
}

resource "aws_eks_addon" "cni" {
  cluster_name = aws_eks_cluster.lab.name
  addon_name   = "vpc-cni"
  pod_identity_association {
    role_arn        = aws_iam_role.pod["cni"].arn
    service_account = local.pod_accounts.cni
  }
  depends_on = [aws_eks_addon.agent, aws_iam_role_policy_attachment.cni]
}

resource "aws_eks_addon" "proxy" {
  cluster_name = aws_eks_cluster.lab.name
  addon_name   = "kube-proxy"
}

resource "aws_launch_template" "worker" {
  name_prefix = "${var.name}-workers-"
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }
  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.name}-worker", Project = var.name }
  }
}

resource "aws_eks_node_group" "workers" {
  cluster_name    = aws_eks_cluster.lab.name
  node_group_name = "general"
  version         = local.k8s_version
  subnet_ids      = local.private_ids
  node_role_arn   = aws_iam_role.infra["workers"].arn
  capacity_type   = "ON_DEMAND"
  ami_type        = "AL2023_x86_64_STANDARD"
  instance_types  = ["t3.medium"]
  launch_template {
    id      = aws_launch_template.worker.id
    version = aws_launch_template.worker.latest_version
  }
  scaling_config {
    min_size     = var.capacity.min
    desired_size = var.capacity.desired
    max_size     = var.capacity.max
  }
  update_config { max_unavailable = 1 }
  # The Cluster Autoscaler becomes the writer after creation.
  lifecycle { ignore_changes = [scaling_config[0].desired_size] }
  depends_on = [
    aws_eks_addon.cni, aws_eks_addon.proxy, aws_iam_role_policy_attachment.infra,
    aws_route.private, aws_route.edge, aws_route_table_association.private, aws_route_table_association.public
  ]
}

resource "aws_eks_addon" "services" {
  for_each     = toset(["coredns", "metrics-server"])
  cluster_name = aws_eks_cluster.lab.name
  addon_name   = each.value
  depends_on   = [aws_eks_node_group.workers]
}

resource "aws_eks_pod_identity_association" "scaler" {
  cluster_name    = aws_eks_cluster.lab.name
  namespace       = "kube-system"
  service_account = local.pod_accounts.scaler
  role_arn        = aws_iam_role.pod["scaler"].arn
  depends_on      = [aws_eks_addon.agent, aws_iam_role_policy.scaler]
}

resource "aws_vpc_security_group_ingress_rule" "private_operator" {
  count             = var.private_operator_cidr == null ? 0 : 1
  security_group_id = aws_eks_cluster.lab.vpc_config[0].cluster_security_group_id
  cidr_ipv4         = var.private_operator_cidr
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}
