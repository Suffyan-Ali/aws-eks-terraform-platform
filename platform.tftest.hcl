# Plan-only tests. The mock data source keeps zone selection deterministic.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-2b", "us-east-2a", "us-east-2c"] }
  }
}

variables {
  account_id        = "123456789012"
  operator_role_arn = "arn:aws:iam::123456789012:role/SandboxOperator"
}

run "private_by_default" {
  command = plan
  assert {
    condition = (
      aws_eks_cluster.lab.vpc_config[0].endpoint_private_access &&
      !aws_eks_cluster.lab.vpc_config[0].endpoint_public_access &&
      !aws_eks_cluster.lab.access_config[0].bootstrap_cluster_creator_admin_permissions &&
      aws_eks_cluster.lab.access_config[0].authentication_mode == "API"
    )
    error_message = "The API must default to private and use explicit access entries."
  }
  assert {
    condition = (
      length(aws_subnet.public) == 2 && length(aws_subnet.private) == 2 &&
      length(aws_nat_gateway.egress) == 2 &&
      aws_subnet.private["0"].availability_zone != aws_subnet.private["1"].availability_zone &&
      aws_subnet.private["0"].cidr_block == "10.42.16.0/20" &&
      aws_subnet.private["1"].cidr_block == "10.42.32.0/20" &&
      alltrue([for s in aws_subnet.private : !s.map_public_ip_on_launch])
    )
    error_message = "Check private CIDRs, number of zones and routing mode."
  }
  assert {
    condition = (
      aws_eks_node_group.workers.scaling_config[0].max_size == 4 &&
      aws_eks_node_group.workers.scaling_config[0].min_size == 2 &&
      aws_launch_template.worker.metadata_options[0].http_tokens == "required" &&
      aws_launch_template.worker.metadata_options[0].http_put_response_hop_limit == 1
    )
    error_message = "Expected bounded node scaling and IMDSv2."
  }
  assert {
    condition = (
      aws_lb.internal.internal && aws_lb_target_group.demo.port == 30080 &&
      aws_lb_target_group.demo.health_check[0].path == "/healthz" &&
      aws_vpc_security_group_ingress_rule.clients.cidr_ipv4 == "10.42.0.0/16"
    )
    error_message = "The demo must be internal and target the chart's NodePort."
  }
}

run "laptop_and_shared_nat" {
  command = plan
  variables {
    operator_cidr = "203.0.113.7/32"
    nat_per_zone  = false
  }
  assert {
    condition = (
      aws_eks_cluster.lab.vpc_config[0].endpoint_public_access &&
      aws_eks_cluster.lab.vpc_config[0].endpoint_private_access &&
      one(aws_eks_cluster.lab.vpc_config[0].public_access_cidrs) == "203.0.113.7/32" &&
      length(aws_nat_gateway.egress) == 1 && length(aws_route.private) == 2
    )
    error_message = "Laptop access must keep the private endpoint and only allow one address."
  }
}

run "reject_world_access" {
  command = plan
  variables { operator_cidr = "0.0.0.0/0" }
  expect_failures = [var.operator_cidr]
}

run "reject_invalid_address" {
  command = plan
  variables { operator_cidr = "999.99.99.99/32" }
  expect_failures = [var.operator_cidr]
}

run "reject_wrong_account_role" {
  command = plan
  variables { operator_role_arn = "arn:aws:iam::210987654321:role/Other" }
  expect_failures = [var.operator_role_arn]
}

run "reject_unbounded_scaling" {
  command = plan
  variables {
    capacity = { min = 2, desired = 2, max = 99 }
  }
  expect_failures = [var.capacity]
}

run "reject_impossible_capacity" {
  command = plan
  variables {
    capacity = { min = 3, desired = 2, max = 4 }
  }
  expect_failures = [var.capacity]
}

run "private_operator" {
  command = plan
  variables { private_operator_cidr = "10.42.16.9/32" }
  assert {
    condition = (
      !aws_eks_cluster.lab.vpc_config[0].endpoint_public_access &&
      one(aws_vpc_security_group_ingress_rule.private_operator).from_port == 443
    )
    error_message = "A private operator must not need public access."
  }
}
