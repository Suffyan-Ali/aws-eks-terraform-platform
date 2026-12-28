#!/usr/bin/env bash
# Operate only on the ARN returned by this Terraform state.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  install|verify|remove) ;;
  *) echo "Usage: bash scripts/demo.sh install|verify|remove" >&2; exit 2 ;;
esac

cluster=$(terraform output -raw cluster_name)
region=$(terraform output -raw region)
arn=$(terraform output -raw cluster_arn)
ns=eks-lab-demo
k() { kubectl --context "$arn" "$@"; }
h() { helm --kube-context "$arn" "$@"; }
actual=$(aws eks describe-cluster --region "$region" --name "$cluster" --query cluster.arn --output text)
[[ "$actual" == "$arn" ]] || { echo "Wrong AWS account or cluster" >&2; exit 1; }
endpoint=$(aws eks describe-cluster --region "$region" --name "$cluster" --query cluster.endpoint --output text)
[[ "$(k config view --minify -o jsonpath='{.clusters[0].cluster.server}')" == "$endpoint" ]] ||
  { echo "Refresh the ARN-named kubeconfig context" >&2; exit 1; }

case "$1" in
  install)
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    chart=cluster-autoscaler-9.61.0.tgz
    helm pull cluster-autoscaler --repo https://kubernetes.github.io/autoscaler \
      --version 9.61.0 --destination "$work"
    echo "53a7e45c346626b9d0ff026f3aca9835b67f5abf95afbb9ef1318027ed528779  $work/$chart" | sha256sum -c -
    h upgrade --install node-scaler "$work/$chart" -n kube-system \
      --set-string autoDiscovery.clusterName="$cluster" --set-string awsRegion="$region" \
      --set-string rbac.serviceAccount.name=cluster-autoscaler --atomic --timeout 5m
    h upgrade --install probe ./demo -n "$ns" --create-namespace --atomic --timeout 5m
    ;;
  verify)
    k get nodes -L topology.kubernetes.io/zone
    k -n "$ns" rollout status deployment/probe --timeout=180s
    k -n "$ns" get pods,svc,hpa,pdb
    k -n kube-system get pods -l app.kubernetes.io/instance=node-scaler
    k top nodes
    target=$(terraform output -raw target_group_arn)
    dns=$(terraform output -raw nlb_dns)
    health() { aws elbv2 describe-target-health --region "$region" --target-group-arn "$target" "$@"; }
    for attempt in {1..30}; do
      healthy=$(health --query 'length(TargetHealthDescriptions[?TargetHealth.State==`healthy`])' --output text)
      if (( healthy >= 2 )); then break; fi
      sleep 10
    done
    health --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason]' --output table
    (( healthy >= 2 )) || { echo "Fewer than two healthy targets" >&2; exit 1; }
    client="probe-check-$$"
    trap 'k -n "$ns" delete pod "$client" --ignore-not-found --wait=false' EXIT
    k -n "$ns" run "$client" --restart=Never \
      --image=curlimages/curl:8.16.0@sha256:463eaf6072688fe96ac64fa623fe73e1dbe25d8ad6c34404a669ad3ce1f104b6 \
      --overrides='{"spec":{"automountServiceAccountToken":false,"activeDeadlineSeconds":90}}' \
      --command -- curl -fsS --max-time 15 --retry 3 --retry-all-errors "http://$dns/"
    k -n "$ns" wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$client" --timeout=100s ||
      { k -n "$ns" describe pod "$client"; exit 1; }
    reply=$(k -n "$ns" logs "$client")
    [[ "$reply" == "eks-probe probe-"* ]] || { echo "Unexpected response" >&2; exit 1; }
    printf 'PASS: internal NLB returned %s\n' "$reply"
    ;;
  remove)
    h uninstall probe -n "$ns" --ignore-not-found --wait
    h uninstall node-scaler -n kube-system --ignore-not-found --wait
    ;;
esac
