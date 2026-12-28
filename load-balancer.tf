locals {
  node_port = 30080
}

resource "aws_security_group" "nlb" {
  name_prefix = "${var.name}-nlb-"
  description = "HTTP demo inside the lab VPC"
  vpc_id      = aws_vpc.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "clients" {
  security_group_id = aws_security_group.nlb.id
  cidr_ipv4         = local.network
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "targets" {
  security_group_id            = aws_security_group.nlb.id
  referenced_security_group_id = aws_eks_cluster.lab.vpc_config[0].cluster_security_group_id
  from_port                    = local.node_port
  to_port                      = local.node_port
  ip_protocol                  = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "node_port" {
  security_group_id            = aws_eks_cluster.lab.vpc_config[0].cluster_security_group_id
  referenced_security_group_id = aws_security_group.nlb.id
  from_port                    = local.node_port
  to_port                      = local.node_port
  ip_protocol                  = "tcp"
}

resource "aws_lb" "internal" {
  name                             = "${var.name}-internal"
  internal                         = true
  load_balancer_type               = "network"
  subnets                          = local.private_ids
  security_groups                  = [aws_security_group.nlb.id]
  enable_cross_zone_load_balancing = true
}

resource "aws_lb_target_group" "demo" {
  name        = "${var.name}-demo"
  target_type = "instance"
  protocol    = "TCP"
  port        = local.node_port
  vpc_id      = aws_vpc.lab.id
  # An in-cluster client can land on its own worker through the NLB.
  preserve_client_ip   = false
  deregistration_delay = 30
  health_check {
    protocol            = "HTTP"
    path                = "/healthz"
    port                = "traffic-port"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.internal.arn
  port              = 80
  protocol          = "TCP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.demo.arn
  }
}

resource "aws_autoscaling_attachment" "demo" {
  autoscaling_group_name = local.asg_name
  lb_target_group_arn    = aws_lb_target_group.demo.arn
  depends_on             = [aws_lb_listener.http]
}
