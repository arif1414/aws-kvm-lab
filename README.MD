# Automated KVM Lab on AWS

An infrastructure-as-code portfolio project that builds a nested KVM virtualization lab on AWS. Terraform provisions a secure RHEL 9 EC2 host and its network; Ansible installs and validates KVM/libvirt, then creates two Ubuntu 24.04 guests from qcow2 overlays with cloud-init.

> **Cost warning:** This lab creates a compute-optimized EC2 environment and EBS storage. Review the Terraform plan and [destroy the lab](#destroy-the-full-lab) when finished.

## What This Project Demonstrates

| Area | Implementation |
| --- | --- |
| Infrastructure as code | Reusable Terraform variables, provider constraints, resource tagging, outputs and lifecycle management |
| AWS networking | VPC, public subnet, internet gateway, route table and source-restricted SSH security group |
| Cloud security | IMDSv2 enforcement, encrypted EBS, project-local ignored keys and no committed credentials or state |
| Linux virtualization | Nested KVM, QEMU, libvirt, qcow2 backing images and NAT networking |
| Configuration management | Idempotent Ansible tasks, explicit validation and system service management |
| VM automation | cloud-init users and SSH access, two guests from a shared verified Ubuntu base image |
| Delivery quality | Automated Terraform, Ansible and shell validation with GitHub Actions |

For the command-by-command learning exercise and troubleshooting notes, see [KVM_Lab_on_AWS_EC2.MD](KVM_Lab_on_AWS_EC2.MD).

## Architecture

```mermaid
flowchart TB
    Operator["Operator workstation<br/>Terraform + Ansible"]

    subgraph AWS["AWS VPC"]
        IGW["Internet gateway"]
        Subnet["Public subnet"]
        SG["Security group<br/>SSH from operator /32"]
        Host["RHEL 9 EC2 host<br/>KVM + QEMU + libvirt"]

        subgraph L2["libvirt NAT network - 192.168.122.0/24"]
            VM1["vm1<br/>Ubuntu 24.04"]
            VM2["vm2<br/>Ubuntu 24.04"]
        end

        IGW --> Subnet
        Subnet --> SG --> Host
        Host --> VM1
        Host --> VM2
    end

    Operator -->|"Terraform / AWS API"| AWS
    Operator -->|"Ansible + SSH"| Host
    VM1 -->|"NAT"| Host
    VM2 -->|"NAT"| Host
```

The EC2 instance is the L1 hypervisor. The two Ubuntu systems are L2 guests and are reachable only through the host. AWS does not forward arbitrary additional guest MAC addresses, so libvirt NAT is used instead of bridging the guests directly onto the VPC.

### Key Engineering Decisions

| Decision | Reason |
| --- | --- |
| Supported Intel instance families only | Terraform rejects instance families that do not provide the required nested-virtualization option |
| Source-restricted SSH | Port 22 accepts only the operator CIDR supplied through `.env` |
| qcow2 overlays | Both guests share one read-only base image while keeping independent, thin-provisioned disks |
| Verified cloud image | Ansible verifies the Ubuntu image against the publisher's current SHA-256 checksum |
| System libvirt connection | Guest definitions survive login sessions and can autostart with the host |
| Generated inventory | Terraform passes the resulting public DNS name to Ansible without manual copying |
| Local state for a lab | Keeps the example simple; team or production use should adopt a remote encrypted backend with locking |

## Project Layout

```text
kvm-lab/
├── .github/
│   └── workflows/
│       └── validate.yml
├── README.MD
├── KVM_Lab_on_AWS_EC2.MD
├── .env.example
├── scripts/
│   └── create-key-pair.sh
├── terraform/
│   ├── main.tf
│   ├── outputs.tf
│   ├── variables.tf
│   ├── versions.tf
│   └── .terraform.lock.hcl
└── ansible/
    ├── ansible.cfg
    ├── site.yml
    ├── tasks/
    │   └── create_guest.yml
    └── templates/
        └── guest-user-data.yml.j2
```

## Prerequisites

Install and configure:

- AWS CLI v2
- Terraform 1.6 or newer
- Ansible Core 2.15 or newer
- An AWS CLI named profile with permission to create EC2 and VPC resources

The default EC2 type is `m7i.xlarge`. Confirm that your selected AWS region supports it and that your account has sufficient EC2 vCPU quota.

Run all commands below from the `kvm-lab` project root unless a step says otherwise. For the first run, copy the example, find your public IPv4 address, edit the configuration, and load it:

```bash
cp .env.example .env
curl -4 https://checkip.amazonaws.com
vi .env
source .env
```

Set `TF_VAR_allowed_ssh_cidr` in `.env` to the address returned by `curl`, followed by `/32`. In every new terminal after the initial setup, run `source .env` before using AWS or Terraform.

`KVM_LAB_ROOT` is captured from the project root when `.env` is sourced. The generated SSH key pair is stored in the project-local `.ssh/` directory, which is excluded from Git. Always source `.env` from the `kvm-lab` root so Terraform and the key-generation script use the same absolute paths.

## Create the Full Lab

### 1. Review the Environment

Confirm that `.env` provides:

- `AWS_PROFILE` set to your configured AWS CLI profile
- `TF_VAR_allowed_ssh_cidr` set to your public address followed by `/32`
- Any desired AWS region, network, EC2, storage, key-path or tag changes

The file uses exported shell variables. Terraform automatically reads variables prefixed with `TF_VAR_`. The AWS provider uses `AWS_PROFILE`, and every AWS CLI example explicitly passes the same profile with `--profile`.

If the profile does not exist yet, configure it:

```bash
aws configure --profile "${AWS_PROFILE}"
```

Confirm that the credentials work:

```bash
aws sts get-caller-identity --profile "${AWS_PROFILE}"
```

Do not use `0.0.0.0/0` for SSH access, and never commit `.env`.

### 2. Create the SSH Key Pair

Generate the local Ed25519 key pair at the paths configured in `.env`:

```bash
bash scripts/create-key-pair.sh
```

The script preserves an existing private key and reconstructs its public key if necessary. Terraform uploads only the public key to AWS and creates the matching EC2 key pair.

### 3. Create the AWS Infrastructure

Initialize Terraform and review the proposed resources:

```bash
terraform -chdir=terraform init
terraform -chdir=terraform plan
```

Create the infrastructure:

```bash
terraform -chdir=terraform apply
```

Review the plan and enter `yes` when prompted. Terraform creates the EC2 host and writes its address to `ansible/inventory.ini`.

Display the generated connection command:

```bash
terraform -chdir=terraform output -raw ssh_command
```

### 4. Provision KVM and Create the Guests

Terraform can finish while the EC2 console still shows **Initializing** for its status checks. Wait until both EC2 system and instance status checks pass before running Ansible:

```bash
aws ec2 wait instance-status-ok \
  --instance-ids "$(terraform -chdir=terraform output -raw kvm_host_instance_id)" \
  --profile "${AWS_PROFILE}"
```

The wait command exits without output when the instance is ready. If it returns an error, inspect the instance status in the EC2 console before continuing.

Test the connection to the EC2 host:

```bash
ansible -i ansible/inventory.ini kvm_hosts -m ping
```

Run the complete provisioning playbook:

```bash
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

The initial run can take several minutes while packages and the Ubuntu cloud image are downloaded. The final playbook output shows the private IP addresses assigned to `vm1` and `vm2`.

The playbook is idempotent. It can be run again to restore host configuration and start an existing guest that has been stopped:

```bash
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

## Verify the Lab

Get the host connection command from the project root:

```bash
terraform -chdir=terraform output -raw ssh_command
```

Copy and run the SSH command printed by Terraform. With the default `.env` key paths, it has this form:

```bash
ssh -i .ssh/kvm-lab ec2-user@<host-public-dns>
```

Verify KVM and list the guests from KVM host:

```bash
ls -l /dev/kvm
sudo virt-host-validate qemu
sudo virsh list --all
```

Find the guest addresses:

```bash
sudo virsh domifaddr vm1 --source lease
sudo virsh domifaddr vm2 --source lease
```

Expected result: both guests appear as `running`, and each receives an address in `192.168.122.0/24`.

Connect to a guest from the KVM host:

```bash
ssh lab@<guest-private-ip>
```

The private key needed for this connection is generated automatically on the KVM host at `~/.ssh/id_ed25519`.

## Stop Versus Destroy

Stopping the EC2 instance pauses compute charges, but its EBS volume continues to incur storage charges. Its automatically assigned public IP can also change after it is started again.

For a temporary pause:

```bash
source .env
aws ec2 stop-instances \
  --instance-ids "$(terraform -chdir=terraform output -raw kvm_host_instance_id)" \
  --profile "${AWS_PROFILE}"
```

Resume the same host later:

```bash
source .env
aws ec2 start-instances \
  --instance-ids "$(terraform -chdir=terraform output -raw kvm_host_instance_id)" \
  --profile "${AWS_PROFILE}"
aws ec2 wait instance-status-ok \
  --instance-ids "$(terraform -chdir=terraform output -raw kvm_host_instance_id)" \
  --profile "${AWS_PROFILE}"
```

`instance-running` is not sufficient here because it checks only the power state. `instance-status-ok` waits for the EC2 system and instance health checks to pass. Afterward, refresh the potentially changed public address and confirm the desired state:

```bash
terraform -chdir=terraform apply
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

## Destroy the Full Lab

Terraform destruction terminates the EC2 instance and deletes its root EBS volume, VPC, subnet, internet gateway, route table, security group and EC2 key pair.

From the project root, review the destruction plan:

```bash
source .env
terraform -chdir=terraform plan -destroy
```

Destroy all AWS resources:

```bash
terraform -chdir=terraform destroy
```

Review the plan and enter `yes` when prompted.

The local SSH key is intentionally retained so it can be reused. Delete it manually only if it is dedicated to this lab and no longer needed:

```bash
rm .ssh/kvm-lab .ssh/kvm-lab.pub
```

Confirm that Terraform no longer tracks any resources:

```bash
terraform -chdir=terraform show
```

The command should report that the state is empty. The generated Ansible inventory may remain locally, but it no longer points to a running host and is ignored by Git.

## Important Cost and Security Notes

- Destroy the lab when it is no longer needed.
- EC2 and EBS resources incur charges while they exist.
- Restrict `TF_VAR_allowed_ssh_cidr` to your current public address with `/32`.
- Never commit `.env`, `.ssh/`, Terraform state files, generated inventory or private SSH keys.
- Review every Terraform plan before applying it.
- AWS service quotas and supported instance types vary by region.

## Validation

GitHub Actions runs these checks without AWS credentials and never creates infrastructure:

- `terraform fmt -check`
- `terraform init -backend=false`
- `terraform validate`
- `ansible-playbook --syntax-check`
- Bash syntax checks and ShellCheck

Run the equivalent checks locally:

```bash
terraform -chdir=terraform fmt -check -recursive
terraform -chdir=terraform init -backend=false
terraform -chdir=terraform validate
ANSIBLE_CONFIG=ansible/ansible.cfg ansible-playbook -i 'localhost,' --syntax-check ansible/site.yml
bash -n .env.example scripts/create-key-pair.sh
shellcheck scripts/create-key-pair.sh
```

Infrastructure and guest verification is intentionally separate from CI because it requires an AWS account and incurs cost. Use the commands in [Verify the Lab](#verify-the-lab) after deployment.

## Scope and Limitations

This is a learning and portfolio lab, not a production virtualization platform:

- It deploys one host in one Availability Zone and has no high-availability design.
- Terraform state is local and must never be committed.
- The host uses an automatically assigned public IP that can change after a stop/start cycle.
- Guest storage resides on the host's root EBS volume and is deleted with the instance.
- The guests use private libvirt NAT rather than VPC-routable addresses.
- Live migration, centralized logging, backups and monitoring are intentionally out of scope.
