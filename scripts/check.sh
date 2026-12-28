#!/usr/bin/env bash
# Isolate checks from any initialized remote backend, local secrets and plan files.
set -euo pipefail
cd "$(dirname "$0")/.."
terraform fmt -check -recursive -diff
for script in scripts/*.sh; do bash -n "$script"; done
helm lint demo --strict
python3 scripts/check.py
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset TF_DATA_DIR TF_WORKSPACE
export TF_IN_AUTOMATION=true AWS_EC2_METADATA_DISABLED=true
for root in bootstrap .; do
  dest="$work/$root"
  mkdir -p "$dest"
  cp "$root"/*.tf "$root"/*.tftest.hcl "$root"/.terraform.lock.hcl "$dest/"
  echo "Testing $root"
  terraform -chdir="$dest" init -backend=false -input=false -lockfile=readonly
  terraform -chdir="$dest" validate
  terraform -chdir="$dest" test -no-color
done
