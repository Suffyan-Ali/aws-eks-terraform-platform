# Architecture and design decisions

[Overview](../README.md) · [Deploy](deploy.md) · [Run drills](operations.md) · [Cleanup](cleanup.md)

## Network boundaries

![Two-zone Amazon EKS design](architecture.svg)

[network.tf](../network.tf) sorts the standard zones offered to the account, then selects two. Zone letters can refer to different physical locations in different accounts. Check `terraform output zones` before comparing deployments. Changing the selection can replace subnets.

| Zone index | Public subnet | Private subnet | Default internet route for workers |
| --- | --- | --- | --- |
| 0 | 10.42.0.0/24 | 10.42.16.0/20 | NAT in zone 0 |
| 1 | 10.42.1.0/24 | 10.42.32.0/20 | NAT in zone 1 |

The VPC is `10.42.0.0/16`. The larger private ranges provide space for Pod IPs assigned by the Amazon VPC CNI. Public subnets have a route to an internet gateway. Neither subnet class assigns public addresses automatically. Each public NAT uses its own Elastic IP. An image pull travels from a node through its private route table, the NAT and the internet gateway. Returning traffic uses the existing translation.

A shared NAT reduces hourly gateway charges and adds a dependency on zone 0. It can also introduce cross-zone transfer charges. VPC endpoints for supported services can reduce dependence on NAT, but this example also pulls public container images.

The EKS control plane runs in AWS-managed infrastructure. Private cluster interfaces use the private subnets. Private access is always enabled. Optional public API access accepts a single IPv4 host route. In private-only mode, the operator still needs DNS, a network path and a permitted source on port 443. Neither route bypasses IAM authentication.

## Creation order

1. The [bootstrap root](../bootstrap/main.tf) creates an encrypted, versioned bucket with a deny rule for insecure transport. Its local state is separate from the cluster.
2. The platform root locks its S3 state during writes. Terraform creates network and IAM resources in parallel where dependencies allow.
3. EKS starts with explicit API access entries and control plane logging. A single named operator role receives cluster-wide administration. Keep this role dedicated to the lab.
4. The Pod Identity agent, VPC CNI and kube-proxy are installed as managed add-ons. The CNI receives an identity for `kube-system/aws-node`. The cluster does not bootstrap unmanaged copies.
5. The node group waits for the network routes and node add-ons. Its launch template requires IMDSv2, limits metadata response hops to one and encrypts the root volume. EKS supplies the AL2023 image and bootstrap configuration. The template supplies no SSH key.
6. CoreDNS and Metrics Server wait for workers. The NLB target group attaches to the underlying EC2 Auto Scaling group. New instances register as the group grows.
7. Helm installs the matching Cluster Autoscaler and the demo. The NLB becomes healthy after the Service exposes its fixed NodePort and ready endpoints exist.

EKS selects a compatible default build of each managed add-on on initial creation. Run the compatibility checks before upgrades. Record actual add-on builds and AMI release versions for reproducibility. Provider versions and Helm chart versions are pinned separately.

## Identity and state

| Identity | Granted capability | Reason |
| --- | --- | --- |
| Provisioner | AWS resource lifecycle in a dedicated account | Creates and removes infrastructure. No implicit Kubernetes admin grant. |
| Operator | EKS cluster-admin access entry | Installs cluster-scoped autoscaler RBAC. Use narrower roles for application teams. |
| EKS service | AmazonEKSClusterPolicy | AWS-managed control plane integration |
| Node instance profile | AmazonEKSWorkerNodePolicy and ECR pull-only access | Node registration, Pod Identity agent and image pulls |
| CNI | AmazonEKS_CNI_Policy through Pod Identity | Assigns addresses without adding that policy to every node |
| Cluster Autoscaler | Discovery reads and two scaling actions scoped to the actual group ARN and discovery tags | Adjusts only the managed group for this lab |
| Demo Pod | No IAM association, no mounted Kubernetes API token | Serves a fixed synthetic HTTP response |

The [IAM configuration](../iam.tf) restricts the Pod Identity trust policy by cluster name, namespace and service account tags. Control who can create Pods in `kube-system`. IMDS hop limits reduce exposure but privileged or host-networked workloads have different access. Keep trust boundaries explicit.

S3 native locking prevents concurrent writers from silently overwriting state. Bucket versioning offers a recovery path for accidental state changes. These controls do not back up application data. Protect local bootstrap state and limit access to every version of the remote object.

## Request path

![Request routing and two independent autoscaling loops](traffic.svg)

1. A temporary Pod resolves the NLB name to private addresses and sends HTTP to TCP 80. The NLB security group permits the VPC IPv4 range.
2. The TCP listener selects a registered EC2 target. Cross-zone balancing is enabled. Client IP preservation is disabled so a client can traverse the NLB to its own instance without a hairpin failure.
3. A security group rule permits the NLB to reach TCP 30080 on the cluster security group. The target type is `instance`. NodePort is allocated once per cluster, so a second demo using 30080 would conflict.
4. kube-proxy implements the Service routes. With `externalTrafficPolicy: Cluster` the selected worker can forward to a ready endpoint on another worker. The Service targets the container port named `http`, which resolves to 8080.
5. NGINX returns the Pod hostname. NLB HTTP health checks and kubelet readiness probes both use `/healthz`, through different network paths. A healthy instance target does not prove there is a Pod on that particular machine.

Terraform owns the load balancer, listener, security rules and group attachment. Helm owns a NodePort Service. This avoids a second controller creating another load balancer. The trade-off is a fixed port and explicit AWS coupling. For many applications, evaluate the AWS Load Balancer Controller with IP targets, dynamic registration and TLS.

## Two control loops

CPU utilization is relative to the requested CPU. A Pod using 45 millicores against a 50m request is at 90%. With two ready replicas at that utilization and a 60% target, the basic HPA calculation gives `ceil(2 × 90 / 60) = 3`. Missing samples, stabilization and readiness can change timing. The Deployment omits `replicas` so Helm upgrades do not reset the HPA.

Cluster Autoscaler simulates whether an unschedulable Pod would fit on another worker. A 10-CPU Pod cannot fit on a two-vCPU worker even after scale-out. Terraform manages minimum and maximum sizes and ignores changes to desired size after creation. The [capacity exercise](operations.md) uses requests that fit individually but exceed aggregate free capacity.

## Limits and maintenance

- Two zones and a spread preference improve placement options. A single managed group does not promise exactly one worker per zone. Measure placement and failure behavior.
- A disruption budget constrains voluntary evictions. It cannot prevent an instance failure. Review the effect of a failed rollout on drains.
- The workload uses a digest-pinned image, read-only root filesystem, dropped capabilities and a non-root UID. Review and refresh the digest regularly. The private HTTP example has no authentication or encryption at the application layer.
- This lab permits normal VPC egress. Add egress controls and an enforcing network policy implementation before hosting mutually untrusted workloads.
- Before an EKS upgrade, check deprecated APIs and add-on builds. Test in another cluster. Upgrade one minor version at a time, staging the control plane before workers. Keep the autoscaler on the corresponding minor. The standard support policy permits automatic upgrades at end of support.

## Primary references

- [EKS version calendar](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html)
- [Cluster endpoint access](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html)
- [IAM for EKS add-ons](https://docs.aws.amazon.com/eks/latest/userguide/add-ons-iam.html)
- [Managed node groups](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html)
- [Cluster Autoscaler on AWS](https://docs.aws.amazon.com/eks/latest/best-practices/cas.html)
- [NLB target group attributes](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/edit-target-group-attributes.html)
- [Terraform S3 backend and lock permissions](https://developer.hashicorp.com/terraform/language/backend/s3)
- [Kubernetes HPA algorithm](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/)
