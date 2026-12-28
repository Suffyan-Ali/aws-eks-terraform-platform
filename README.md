# Amazon EKS with Terraform

[![Platform checks](https://github.com/Suffyan-Ali/aws-eks-terraform-platform/actions/workflows/checks.yml/badge.svg)](https://github.com/Suffyan-Ali/aws-eks-terraform-platform/actions/workflows/checks.yml)

**How can a team run an HTTP service on private Kubernetes workers, scale it under load and prove that traffic reaches a healthy Pod?**

This lab provisions a two-zone Amazon EKS environment, deploys a small service with Helm and tests it through an internal Network Load Balancer (NLB). A successful request returns the hostname of the Pod that served it. The exercises show how to locate a failure at each step from load balancer to container.

[Deployment guide](docs/deploy.md) · [Design decisions](docs/design.md) · [Scaling and recovery drills](docs/operations.md) · [Cleanup](docs/cleanup.md)

![Two-zone VPC with public NAT gateways and private workers, EKS control plane and versioned S3 state](docs/architecture.svg)

## Start without an AWS account

Install Terraform 1.13.5, Helm 3.19.2, Python 3 and PyYAML 6.0.3. See [Ubuntu setup](docs/deploy.md) for details. Downloads require network access.

```bash
git clone https://github.com/Suffyan-Ali/aws-eks-terraform-platform.git
cd aws-eks-terraform-platform
bash scripts/check.sh
```

The checks render the Helm chart, compare the ports and health paths, verify the documentation, validate both Terraform roots and run nine plan tests using a simulated AWS provider. The checks run in a temporary directory without connecting to S3 or creating AWS resources. [See the workflow](.github/workflows/checks.yml).

**Deployment status** — This repository is a reproducible sandbox design. CI checks the configuration. Live resource creation, failover, latency and costs require a separate AWS run. The guide labels expected results and includes a measurement worksheet.

## What the code owns

| Layer | Implementation | How to verify it |
| --- | --- | --- |
| State | [S3 bootstrap](bootstrap/main.tf) with encryption, versioning, public access blocks and [native locking](versions.tf) | Inspect version history and the state key |
| Network | [Four subnets](network.tf), two route tables for private egress and a configurable NAT topology | Compare the routes in both zones |
| Identity | [Control plane, worker, CNI and autoscaler roles](iam.tf) plus an explicit operator access entry | Check the operator identity and Pod Identity associations |
| Compute | [EKS 1.37 and managed AL2023 workers](eks.tf), encrypted gp3 volumes and required IMDSv2 tokens | Check node readiness, zones and add-on status |
| Traffic | [Internal NLB](load-balancer.tf), instance targets and a fixed NodePort | Inspect target health and query the NLB from a temporary client |
| Workload | [Helm chart](demo/templates/app.yaml), readiness and liveness probes, CPU scaling and a disruption budget | Watch endpoints, replica counts and the hostname returned |
| Operations | [Helm deployment and verification](scripts/demo.sh) | Run the smoke test and collect evidence from [the drills](docs/operations.md) |

## Two different scaling decisions

![HTTP request through the NLB and NodePort, CPU-driven Pod scaling, and capacity-driven node scaling](docs/traffic.svg)

The Horizontal Pod Autoscaler (HPA) changes how many replicas the application requests. Cluster Autoscaler changes worker capacity when a pending Pod could fit on a new node. A service can scale from two Pods to eight without adding a single EC2 instance. The [capacity drill](docs/operations.md) makes the difference observable.

## Deploy to a sandbox

**AWS charges start when you create resources.** The defaults include an EKS control plane, two NAT gateways with public IPv4 addresses, an internal NLB and two on-demand workers. The group can grow to four. Review [costs and teardown](docs/cleanup.md) before applying.

1. Select a sandbox account and an existing IAM operator role. Choose private API access or explicitly allow one laptop egress IP.
2. [Bootstrap S3 and inspect the Terraform plan](docs/deploy.md). Apply only the reviewed plan.
3. Install Cluster Autoscaler and the demo, then verify the internal NLB response.
4. [Run one failure drill](docs/operations.md) and capture the recovery evidence.
5. [Remove the demo and destroy the infrastructure](docs/cleanup.md). The state bucket is protected separately.

## Scope

This is a single-region lab with a dedicated VPC and a single application. The HTTP endpoint is internal and carries only synthetic data. A customer-facing system would also need TLS, workload-specific authorization, tested recovery objectives, log retention policies and a reviewed release process. See [security and trade-offs](docs/design.md).

**Suffyan Ali** · [GitHub](https://github.com/Suffyan-Ali) · [LinkedIn](https://www.linkedin.com/in/suffyanali/)
