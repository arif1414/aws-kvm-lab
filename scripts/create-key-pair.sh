#!/usr/bin/env bash

set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
env_file="${1:-${project_dir}/.env}"

if [[ ! -f "${env_file}" ]]; then
  echo "Environment file not found: ${env_file}" >&2
  echo "Copy .env.example to .env and configure it first." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "${env_file}"
set +a

: "${TF_VAR_private_key_path:?Set TF_VAR_private_key_path in ${env_file}}"
: "${TF_VAR_public_key_path:?Set TF_VAR_public_key_path in ${env_file}}"

expand_home() {
  case "$1" in
    \~/*) printf '%s/%s\n' "${HOME}" "${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

private_key_path="$(expand_home "${TF_VAR_private_key_path}")"
public_key_path="$(expand_home "${TF_VAR_public_key_path}")"

mkdir -p "$(dirname "${private_key_path}")" "$(dirname "${public_key_path}")"

if [[ -f "${private_key_path}" ]]; then
  if [[ ! -f "${public_key_path}" ]]; then
    ssh-keygen -y -f "${private_key_path}" >"${public_key_path}"
  fi
  chmod 600 "${private_key_path}"
  chmod 644 "${public_key_path}"
  echo "Using existing SSH key pair: ${private_key_path}"
  exit 0
fi

if [[ -e "${public_key_path}" ]]; then
  echo "Public key exists without its configured private key: ${public_key_path}" >&2
  exit 1
fi

ssh-keygen -t ed25519 -N "" -C "kvm-lab" -f "${private_key_path}"

generated_public_key="${private_key_path}.pub"
if [[ "${generated_public_key}" != "${public_key_path}" ]]; then
  mv "${generated_public_key}" "${public_key_path}"
fi

chmod 600 "${private_key_path}"
chmod 644 "${public_key_path}"
echo "Created SSH key pair: ${private_key_path}"
