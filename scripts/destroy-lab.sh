#!/usr/bin/env bash

set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
env_file="${project_dir}/.env"
terraform_dir="${project_dir}/terraform"
inventory_file="${project_dir}/ansible/inventory.ini"
plan_file="${terraform_dir}/kvm-lab-destroy.tfplan"
auto_approve=false

usage() {
  cat <<'EOF'
Usage: scripts/destroy-lab.sh [--auto-approve]

Destroys all AWS resources tracked by this lab's Terraform state and removes
the generated Ansible inventory. The project-local SSH key pair is retained.

Options:
  --auto-approve  Apply the destroy plan without interactive confirmation.
  -h, --help      Show this help.
EOF
}

while (($# > 0)); do
  case "$1" in
    --auto-approve)
      auto_approve=true
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

for command_name in aws terraform; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Required command not found: ${command_name}" >&2
    exit 1
  fi
done

if [[ ! -f "${env_file}" ]]; then
  echo "Environment file not found: ${env_file}" >&2
  echo "The same .env used for deployment is required for destruction." >&2
  exit 1
fi

cd "${project_dir}"

set -a
# shellcheck disable=SC1090
source "${env_file}"
set +a

: "${AWS_PROFILE:?Set AWS_PROFILE in ${env_file}}"

cleanup() {
  rm -f "${plan_file}"
}
trap cleanup EXIT

echo "==> Verifying AWS profile: ${AWS_PROFILE}"
aws sts get-caller-identity --profile "${AWS_PROFILE}" >/dev/null

echo "==> Initializing Terraform"
terraform -chdir="${terraform_dir}" init

echo "==> Creating Terraform destroy plan"
terraform -chdir="${terraform_dir}" plan -destroy -out="${plan_file}"

if [[ "${auto_approve}" != true ]]; then
  if [[ ! -t 0 ]]; then
    echo "Interactive confirmation is unavailable. Rerun with --auto-approve." >&2
    exit 1
  fi

  echo
  echo "This will permanently delete the AWS resources in the destroy plan."
  read -r -p "Type 'destroy' to continue: " confirmation
  if [[ "${confirmation}" != "destroy" ]]; then
    echo "Destruction cancelled."
    exit 0
  fi
fi

echo "==> Applying Terraform destroy plan"
terraform -chdir="${terraform_dir}" apply "${plan_file}"

rm -f "${inventory_file}"

echo
echo "KVM lab infrastructure was destroyed."
echo "The project-local SSH key pair was retained in ${project_dir}/.ssh/."
echo "Run 'terraform -chdir=terraform show' to confirm that the state is empty."
