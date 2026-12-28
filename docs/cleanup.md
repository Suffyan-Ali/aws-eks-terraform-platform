# Cost controls and safe teardown

[Overview](../README.md) · [Deployment](deploy.md) · [Operations](operations.md)

## Before creating anything

Estimate by service and region with the [AWS Pricing Calculator](https://calculator.aws/). Set an [AWS Budget](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html) for the sandbox. Alerts can lag and do not cap spend. The configuration has no automatic expiry.

| Cost source | Default quantity or driver | How to control it |
| --- | --- | --- |
| EKS | One managed control plane | Destroy the cluster after the exercise. Verify standard support before applying. |
| EC2 and EBS | Two to four on-demand t3.medium instances, 30 GiB gp3 each | Keep the group bounded. Monitor CPU credits. Remove placement-test after the drill. |
| NAT and public addresses | Two gateways, two public IPv4 addresses, processed bytes | A shared NAT trades zonal resilience for lower hourly charges. |
| Internal NLB | One load balancer plus usage | Remove with the platform stack. Cross-zone traffic can add cost. |
| Logs and transfers | Five control plane log streams by category, 14-day retention, downloads and transfers | Use synthetic traffic and short test windows. |
| State | S3 requests and stored versions | Retain the small protected bucket while state is needed. Review old versions separately. |

Stopping Pods alone leaves the control plane, workers, NAT and load balancer running.

## 1. Confirm the target

Use the same AWS profile, region, backend and Terraform variables used for the deployment. If credentials expired, renew them first.

```bash
aws sts get-caller-identity
terraform workspace show
terraform state list
terraform output
export AWS_REGION=$(terraform output -raw region)
export CLUSTER=$(terraform output -raw cluster_name)
export LAB_VPC=$(terraform output -raw vpc_id)
export CTX=$(terraform output -raw cluster_arn)
```

Compare the account, region and VPC with the original run. Save the identifiers privately. If an apply failed before outputs existed, use `terraform state list` and the AWS console to identify partial resources. Avoid creating another state or deleting the current one.

## 2. Remove the Kubernetes layer

Run these commands against this lab only. Remove the exercise resources if they exist. The Helm script targets two named releases and leaves the namespace intact.

```bash
kubectl --context "$CTX" -n eks-lab-demo delete deployment placement-test --ignore-not-found
kubectl --context "$CTX" -n eks-lab-demo delete pod probe-load --ignore-not-found
bash scripts/demo.sh remove
kubectl --context "$CTX" get svc,ingress,pvc -A
```

If you created extra load balancers or persistent volumes, decide how to retain or remove their data and wait for controller cleanup while the cluster is available. The example owns no application volume. The internal NLB is Terraform-managed and should still exist here. Skip Helm removal if the application was never installed.

## 3. Destroy the platform root only

Run from the repository root. Inspect every deletion, especially the account, cluster, roles and VPC. The last command executes the saved destruction plan without another prompt.

```bash
terraform plan -destroy -out=destroy.tfplan
terraform show destroy.tfplan
```

Once you accept the deletion list, execute the saved plan.

```bash
terraform apply destroy.tfplan
terraform state list
```

If deletion fails, retain state, inspect network interfaces and dependent resources, resolve the specific dependency and produce a fresh destroy plan. Do not force-remove state entries to make a plan appear clean.

## 4. Verify the result

The platform state should have no managed resources. Check the earlier region and identifiers as well. Expect no matching cluster, no active NAT and no remaining NLB in the lab VPC. A deleted gateway can remain visible temporarily.

```bash
aws eks list-clusters --region "$AWS_REGION"
aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$LAB_VPC" \
  --query 'NatGateways[].[NatGatewayId,State]' --output table
aws elbv2 describe-load-balancers --query "LoadBalancers[?VpcId=='$LAB_VPC'].DNSName"
aws ec2 describe-instances --filters "Name=vpc-id,Values=$LAB_VPC" \
  --query 'Reservations[].Instances[].[InstanceId,State.Name]' --output table
aws ec2 describe-addresses --filters "Name=tag:Project,Values=$CLUSTER" \
  --query 'Addresses[].AllocationId'
```

Review EC2 volumes, network interfaces, log groups and billing again after usage data arrives. Delete obsolete local saved plan files securely. Do not commit backend settings, plans or raw state.

## 5. Retire state separately

The bootstrap bucket is intentionally retained. Versioning preserves historical state, including sensitive values. Keep its local bootstrap state backed up and private. The bucket can incur small ongoing charges.

For final retirement, first verify every state using the bucket has been destroyed or migrated. Confirm there is no active lock, retain any required encrypted backups and check retention requirements. In the S3 console, review the exact account and bucket before permanently deleting any object versions and delete markers. Only after the bucket is empty and approved for retirement should you change the bootstrap bucket's `prevent_destroy` setting to `false` in a local working copy, review a separate `terraform -chdir=bootstrap plan -destroy` and use `terraform -chdir=bootstrap destroy` interactively. Restore the protective setting in source. Never empty a shared state bucket as routine cluster cleanup.
