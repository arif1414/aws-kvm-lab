#!/usr/bin/env bash

set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
env_file="${project_dir}/.env"
terraform_dir="${project_dir}/terraform"
inventory_file="${project_dir}/ansible/inventory.ini"
playbook_file="${project_dir}/ansible/site.yml"
plan_file="${terraform_dir}/kvm-lab.tfplan"
auto_approve=false

usage() {
  cat <<'EOF'
Usage: scripts/deploy-lab.sh [--auto-approve]

Creates or updates the AWS infrastructure, waits for the EC2 host to become
healthy, and runs Ansible to provision KVM and its two guests.

Options:
  --auto-approve  Apply the Terraform plan without an interactive confirmation.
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

for command_name in aws terraform ansible ansible-playbook ssh-keygen; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "Required command not found: ${command_name}" >&2
    exit 1
  fi
done

if [[ ! -f "${env_file}" ]]; then
  echo "Environment file not found: ${env_file}" >&2
  echo "Copy .env.example to .env, update it, and rerun this script." >&2
  exit 1
fi

cd "${project_dir}"

set -a
# shellcheck disable=SC1090
source "${env_file}"
set +a

: "${AWS_PROFILE:?Set AWS_PROFILE in ${env_file}}"
: "${TF_VAR_allowed_ssh_cidr:?Set TF_VAR_allowed_ssh_cidr in ${env_file}}"
: "${TF_VAR_public_key_path:?Set TF_VAR_public_key_path in ${env_file}}"
: "${TF_VAR_private_key_path:?Set TF_VAR_private_key_path in ${env_file}}"

if [[ "${TF_VAR_allowed_ssh_cidr}" == "x.x.x.x/32" ]]; then
  echo "Replace the placeholder TF_VAR_allowed_ssh_cidr in ${env_file}." >&2
  exit 1
fi

cleanup() {
  rm -f "${plan_file}"
}
trap cleanup EXIT

echo "==> Verifying AWS profile: ${AWS_PROFILE}"
aws sts get-caller-identity --profile "${AWS_PROFILE}" >/dev/null

echo "==> Creating or reusing the project SSH key pair"
bash "${project_dir}/scripts/create-key-pair.sh" "${env_file}"

echo "==> Initializing and validating Terraform"
terraform -chdir="${terraform_dir}" init
terraform -chdir="${terraform_dir}" fmt -check -recursive
terraform -chdir="${terraform_dir}" validate

echo "==> Creating Terraform plan"
terraform -chdir="${terraform_dir}" plan -out="${plan_file}"

if [[ "${auto_approve}" != true ]]; then
  if [[ ! -t 0 ]]; then
    echo "Interactive confirmation is unavailable. Rerun with --auto-approve." >&2
    exit 1
  fi

  read -r -p "Apply this Terraform plan and incur AWS charges? Type 'yes' to continue: " confirmation
  if [[ "${confirmation}" != "yes" ]]; then
    echo "Deployment cancelled."
    exit 0
  fi
fi

echo "==> Applying Terraform plan"
terraform -chdir="${terraform_dir}" apply "${plan_file}"

instance_id="$(terraform -chdir="${terraform_dir}" output -raw kvm_host_instance_id)"

echo "==> Waiting for EC2 system and instance status checks: ${instance_id}"
aws ec2 wait instance-status-ok \
  --instance-ids "${instance_id}" \
  --profile "${AWS_PROFILE}"

echo "==> Waiting for Ansible SSH connectivity"
ansible_ready=false
for attempt in {1..18}; do
  if ansible -i "${inventory_file}" kvm_hosts -m ping; then
    ansible_ready=true
    break
  fi

  echo "SSH is not ready yet (${attempt}/18); retrying in 10 seconds..."
  sleep 10
done

if [[ "${ansible_ready}" != true ]]; then
  echo "Ansible could not connect after 18 attempts." >&2
  echo "Inspect the EC2 status checks, security group, inventory, and SSH key." >&2
  exit 1
fi

echo "==> Provisioning KVM and creating vm1 and vm2"
ansible-playbook -i "${inventory_file}" "${playbook_file}"

echo
echo "KVM lab deployment completed."
terraform -chdir="${terraform_dir}" output
