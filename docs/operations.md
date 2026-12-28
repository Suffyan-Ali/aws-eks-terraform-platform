# Verification, scaling and recovery

[Overview](../README.md) · [Deploy](deploy.md) · [Design](design.md) · [Cleanup](cleanup.md)

Use only the disposable cluster created for this exercise. These drills create temporary resources and can increase cost. Run one drill at a time. Keep results in a private terminal until you remove account IDs, DNS names, IPs and sensitive logs.

## Baseline

From the repository root, select the exact ARN from the platform state. Repeat these definitions in each terminal.

```bash
export CTX=$(terraform output -raw cluster_arn)
export CLUSTER=$(terraform output -raw cluster_name)
export AWS_REGION=$(terraform output -raw region)
export NS=eks-lab-demo
k() { kubectl --context "$CTX" -n "$NS" "$@"; }
k get nodes -o wide -L topology.kubernetes.io/zone
k get deployment,service,pods,hpa,pdb
k get endpointslices -l kubernetes.io/service-name=probe -o wide
k top pods
bash scripts/demo.sh verify
```

Expected after convergence — at least two ready workers, two or more ready application replicas, addressable Service endpoints, available CPU samples and two healthy NLB targets. The hostname in the final response must match a probe Pod. If the baseline fails, diagnose it before starting a drill.

## Drill 1 · Trace a failed rollout

An incorrect image tag is a useful test of release safety. The deployment uses zero unavailable replicas and one surge Pod. Confirm the baseline rollout is complete first. The patch below points only this demo at a reserved invalid domain.

```bash
k rollout status deployment/probe
k set image deployment/probe http=registry.invalid/eks-probe:broken
k rollout status deployment/probe --timeout=45s
```

Expect a timeout. Inspect the new ReplicaSet, pull events and ready addresses. Test through the NLB again after recovery.

```bash
k get replicasets,pods
k get events --sort-by=.metadata.creationTimestamp | tail -20
k get endpointslices -l kubernetes.io/service-name=probe -o yaml
k rollout undo deployment/probe
k rollout status deployment/probe --timeout=180s
bash scripts/demo.sh verify
```

The replacement Pod should have no ready endpoint. The old replicas should keep serving while the rollout is stalled. If the failed revision became the first stored revision, reinstall the chart with `bash scripts/demo.sh install`. Keep the failure, diagnosis, restoration and confirmation together in your notes.

## Drill 2 · Watch CPU-based Pod scaling

In terminal A, run `k get hpa probe -w` to watch scaling decisions. In terminal B, create a short-lived traffic generator limited to the local demo Service.

```bash
k run probe-load --restart=Never --image=busybox:1.37.0 \
  --overrides='{"spec":{"activeDeadlineSeconds":120,"automountServiceAccountToken":false}}' \
  --command -- sh -c 'for n in 1 2 3 4; do (while wget -q -O /dev/null http://probe/; do :; done) & done; wait'
k top pods
k describe hpa probe
k get deployment probe
```

Observe the reported CPU percentage and the HPA decision. A low traffic rate may leave the HPA at its minimum. Check client logs, CPU metrics and the configured requests before concluding that scaling is broken. After the test, remove the load Pod and allow time for scale-down stabilization.

```bash
k delete pod probe-load --ignore-not-found
k get hpa probe
```

## Drill 3 · Force a placement decision

Start only when the default group is back to two workers and maximum size is at least three. Three Pods requesting 1100m each cannot fit on two 2-vCPU machines because no node can accommodate two of them. The pause process consumes little actual CPU. The scheduler still accounts for the full request. This drill can add a billable EC2 worker.

```bash
k create deployment placement-test --image=registry.k8s.io/pause:3.10 --replicas=0
k set resources deployment placement-test --requests=cpu=1100m,memory=32Mi
k scale deployment placement-test --replicas=3
k get pods -l app=placement-test -o wide
k get events --sort-by=.metadata.creationTimestamp | tail -20
kubectl --context "$CTX" -n kube-system logs -l app.kubernetes.io/instance=node-scaler --tail=60
k get nodes
```

Look for a scheduling failure due to insufficient CPU, an autoscaler decision and then a new Ready node. If the Pod stays Pending, check allocatable CPU, node labels, quotas, the group ceiling and the controller logs. A node can take several minutes to join.

```bash
k delete deployment placement-test --ignore-not-found
aws autoscaling describe-auto-scaling-groups \
  --auto-scaling-group-names "$(terraform output -raw asg_name)" \
  --query 'AutoScalingGroups[].{Min:MinSize,Desired:DesiredCapacity,Max:MaxSize}'
```

Scale-in is delayed and can be blocked by disruption budgets or other workloads. Confirm the capacity returns to its minimum or proceed to teardown.

## Diagnostic table

| Symptom | First observation | Next decision |
| --- | --- | --- |
| Terraform state lock | Read the lock owner and operation | Check for an active writer. Recover a stale lock only after confirming that the owner has stopped. |
| API times out | Compare your egress IP or private route with the selected endpoint path | Correct the exact source, routing, DNS or security group. Keep global CIDRs blocked. |
| kubectl reports Unauthorized | Compare `aws sts get-caller-identity` with `aws eks list-access-entries --cluster-name "$CLUSTER"` | Use the intended role and refresh kubeconfig. For Forbidden, inspect the access policy and RBAC. |
| Node creation fails | Run `aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name general` | Check subnet routes, CNI, node policies, capacity and reachability to AWS APIs. |
| CNI cannot assign IPs | Inspect `aws-node` logs and free subnet addresses | Verify the Pod Identity agent and CNI association, then address IP exhaustion. |
| Helm install rolls back | Inspect events in both namespaces and `helm list -A` | Look for NodePort 30080 conflicts, an unavailable image or RBAC errors. |
| Pods ready but NLB unhealthy | Compare target health, Service selector, EndpointSlices and `/healthz` | Check NLB-to-worker security groups and NodePort. A local port-forward alone bypasses the NLB. |
| HPA displays unknown | Run `k top pods` and `k describe hpa probe` | Wait for initial samples, then inspect Metrics Server and CPU requests. |
| Autoscaler has AccessDenied | Inspect discovery tags on the underlying group and the Pod Identity association | Verify the exact service account, group ARN and policy conditions before changing permissions. |
| Worker count never falls | Inspect autoscaler logs and `k get pdb` | Check voluntary eviction constraints and other workloads. Leave desired size under one controller. |

## Evidence worksheet

Record observed values from the same run and mark untested items explicitly. Use UTC timestamps and report the initial configuration with every measurement.

| Measurement | Method | Observed result |
| --- | --- | --- |
| Provisioning duration | Record start and end of the platform apply | Pending a live run |
| Request routing | Save the redacted NLB response and match the Pod hostname | Pending a live run |
| Failed rollout | Compare available replicas before failure, during failure and after undo | Pending a live run |
| Pod scale-out | Record baseline, peak and time to first additional ready Pod | Pending a live run |
| Worker scale-out | Measure from first scheduling failure to new node Ready | Pending a live run |
| Teardown | Check the saved resource identifiers after destroy | Pending a live run |

[Remove billable resources](cleanup.md) after collecting results.
