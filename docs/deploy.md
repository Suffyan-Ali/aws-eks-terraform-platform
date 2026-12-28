# From an Ubuntu laptop to a verified request

[Overview](../README.md) · [Design](design.md) · [Operations](operations.md) · [Cleanup](cleanup.md)

Work in a dedicated AWS sandbox. Steps 1 and 2 need no AWS credentials. The S3 bootstrap and platform apply incur charges. Run the shell examples from the repository root and keep the same terminal environment throughout.

## 1. Prepare Ubuntu

Install the base tools, then follow the official installation guides for [Terraform](https://developer.hashicorp.com/terraform/install), [Helm](https://helm.sh/docs/intro/install/), [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) and [kubectl](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/). Verify signatures or checksums from the publishers. The CI reference versions are Terraform 1.13.5 and Helm 3.19.2. Use kubectl 1.37 for this cluster.

```bash
sudo apt-get update
sudo apt-get install -y git curl unzip jq python3 python3-venv
git clone https://github.com/Suffyan-Ali/aws-eks-terraform-platform.git
cd aws-eks-terraform-platform
python3 -m venv "$HOME/.venvs/eks-platform"
source "$HOME/.venvs/eks-platform/bin/activate"
python -m pip install PyYAML==6.0.3
terraform version
helm version --short
aws --version
kubectl version --client
```

If the project is already cloned, enter that directory instead of cloning again.

## 2. Run the checks first

```bash
bash scripts/check.sh
```

Expect one bootstrap plan and eight platform plans to pass. The [tests](../platform.tftest.hcl) include invalid inputs that Terraform must reject. Provider downloads need internet access. To check only the chart and local document links, run `python3 scripts/check.py`. The [workflow](../.github/workflows/checks.yml) uses no AWS secrets and has no deploy step.

## 3. Establish an account boundary

Use temporary credentials from an approved AWS CLI profile. The provisioning identity needs permissions for the resources in this project, including VPC, EC2, IAM role and policy management, passing those specific roles, EKS, Auto Scaling, ELBv2, CloudWatch Logs and S3. A fresh account may also need service-linked role creation. Restrict these privileges to a sandbox. Do not use root credentials.

The Kubernetes operator must be an existing IAM role in the same account. It gets cluster-admin access for this exercise. The Terraform creator has no implicit admin access. The simplest arrangement is an approved sandbox role for both operations. If roles differ, switch profiles for kubectl and ensure the operator also has the state read and AWS describe permissions used by the demo script.

```bash
export AWS_PROFILE=eks-sandbox           # replace with your approved profile
export AWS_REGION=us-east-2
export AWS_PAGER=""
aws sso login --profile "$AWS_PROFILE"  # only for an IAM Identity Center profile
aws sts get-caller-identity
read -rp "Expected sandbox account ID: " TF_VAR_account_id
export TF_VAR_account_id
export TF_VAR_region="$AWS_REGION"
export TF_VAR_name=eks-lab
test "$(aws sts get-caller-identity --query Account --output text)" = "$TF_VAR_account_id" \
  && echo "Account matches"
```

Stop if you do not see the match. The provider and the generated S3 backend also check the account. Pick a unique prefix before bootstrap if this name is in use. Keep the prefix, region, state key and account fixed for the entire run.

Check regional support and offerings before paying for the cluster.

```bash
aws eks describe-cluster-versions --region "$AWS_REGION" \
  --query "clusterVersions[?clusterVersion=='1.37'].[clusterVersion,versionStatus]" --output table
for addon in vpc-cni kube-proxy coredns eks-pod-identity-agent metrics-server; do
  echo "$addon"
  aws eks describe-addon-versions --kubernetes-version 1.37 --addon-name "$addon" \
    --query 'addons[].addonVersions[].addonVersion' --output text
done
aws ec2 describe-instance-type-offerings --location-type availability-zone \
  --filters Name=instance-type,Values=t3.medium --query 'InstanceTypeOfferings[].Location'
```

Confirm standard support, a compatible build of every add-on, and worker availability in the first two sorted standard zones. Check VPC, Elastic IP, NAT and EC2 quotas. Confirm that `10.42.0.0/16` does not overlap any network you plan to connect. Set a budget alert and read [cleanup](cleanup.md) now.

## 4. Create a state bucket once

Terraform cannot use a bucket until it exists. The bootstrap root uses local state. Secure and back up `bootstrap/terraform.tfstate` outside Git. The bucket name includes the project, account and region.

```bash
umask 077
terraform -chdir=bootstrap init -lockfile=readonly
terraform -chdir=bootstrap plan -out=state.tfplan
# Review the bucket policy, versioning, encryption and public access blocks.
terraform -chdir=bootstrap apply state.tfplan
terraform -chdir=bootstrap output -raw backend > lab.tfbackend
terraform init -backend-config=lab.tfbackend -lockfile=readonly
```

The platform root now uses S3. An S3 lock object serializes state writes. The backend identity needs scoped bucket listing, read/write on the state key and read/write/delete on the corresponding `.tflock` object. Keep credentials in the AWS profile. Never add credentials to the backend file.

## 5. Choose the API path

```bash
cp terraform.tfvars.example terraform.tfvars
${EDITOR:-nano} terraform.tfvars
```

Set `operator_role_arn` to the real IAM role ARN, including its path. An ARN containing `sts:...:assumed-role` identifies a temporary session. Look up the underlying role in IAM or with `aws iam get-role --role-name ROLE_NAME --query Role.Arn --output text`.

| Operator location | Configuration |
| --- | --- |
| Ubuntu laptop on the public internet | Set `operator_cidr` to your current trusted public egress IPv4 address with `/32`. The documentation address in the example will not work. Private access remains enabled for nodes. |
| Host with a routed private path | Leave `operator_cidr = null`. Add `private_operator_cidr = "10.42.16.9/32"` using the actual private source. Supply your own host or VPN, routing and DNS. |
| Terraform only | Leave both inputs null. The Kubernetes API is private and no extra operator rule is installed. Arrange connectivity before running Helm. |

The stack does not create a VPN or bastion. A private API cannot be reached directly from an ordinary home network. The NLB stays internal even when laptop API access is enabled. Keep `nat_per_zone = true` for zonal egress or choose `false` for a short, lower-cost experiment.

## 6. Review the graph and create the platform

```bash
terraform validate
terraform plan -out=platform.tfplan
terraform show platform.tfplan
```

Review the operator, two private subnets, two public subnets, route associations, worker bounds and internal listener. Inspect replacement and deletion actions before proceeding. A saved plan applies without another confirmation. Recreate it after changing inputs.

```bash
terraform apply platform.tfplan
terraform output
export CLUSTER=$(terraform output -raw cluster_name)
export CTX=$(terraform output -raw cluster_arn)
aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER"
kubectl --context "$CTX" auth can-i create deployments.apps -n eks-lab-demo
kubectl --context "$CTX" get nodes -L topology.kubernetes.io/zone
kubectl --context "$CTX" get pods -n kube-system
aws eks list-addons --cluster-name "$CLUSTER"
```

Use the authorized role for these commands. Expect ready workers, running networking and DNS components, and five managed add-ons. Inspect actual zone placement. Before Helm creates the Service, the NLB has no working HTTP endpoint.

## 7. Install and verify the application

```bash
bash scripts/demo.sh install
bash scripts/demo.sh verify
```

The [script](../scripts/demo.sh) compares the account's cluster ARN and API endpoint with the Terraform outputs and kubeconfig. It verifies the downloaded autoscaler chart checksum, installs it in `kube-system` and installs `probe` in `eks-lab-demo`. It waits for two healthy instance targets and sends a request through the private NLB from a short-lived client Pod. The client is removed afterward.

A successful response has the form `PASS: internal NLB returned eks-probe probe-<replica-set>-<pod>`. This is an expected pattern. Record your own output. Metrics Server can take time to collect its first samples. If any check fails, use the [diagnostic table](operations.md).

## 8. Finish the run

Run a [scaling or recovery drill](operations.md), then follow [teardown](cleanup.md) even if setup only partially succeeded. Keep state, plan files, kubeconfig and raw logs out of public commits.
