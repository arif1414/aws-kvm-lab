# KVM Lab on AWS EC2: Start to Finish

A hands-on lab for building a KVM hypervisor on an AWS EC2 instance with nested virtualization, creating virtual machines, and managing them with virsh. Plan about 2 to 3 hours.

**You will practice:** AWS launch, Linux on the Red Hat family (Red Hat Enterprise Linux 9), KVM, QEMU, libvirt, qcow2 images, cloud-init, NAT networking, snapshots, SELinux and firewalld checks.

## 1. How the lab is built

Three layers are involved:

- **L0:** AWS physical hardware and the Nitro hypervisor (managed by AWS).
- **L1:** your EC2 instance, running Red Hat Enterprise Linux 9 with KVM. This is your hypervisor.
- **L2:** the guest VMs you create inside the EC2 instance.

AWS supports nested virtualization on virtual (non-bare-metal) instances such as M7i, M8i, C7i, C8i, R7i and R8i families, with KVM and Hyper-V as the supported L1 hypervisors. Performance is lower than bare metal, which is fine for learning.

## 2. Cost and safety

- You pay normal EC2 and EBS rates. Check current pricing for your region before you start.
- A size of `m7i.xlarge` (4 vCPUs, 16 GiB) is comfortable. `m7i.large` (2 vCPUs, 8 GiB) works for one or two small VMs.
- **Stop the instance when you take a break and terminate it when finished.** Also delete leftover EBS volumes.
- Allow SSH only from your own IP address.
- Never commit your `.pem` key to GitHub.

## 3. Launch the EC2 instance

### Console steps

1. Open the EC2 console, choose a region, and select **Launch instance**.
2. **Name:** `kvm-lab`.
3. **AMI:** choose **Red Hat Enterprise Linux 9** (x86\_64) from the Quick Start list or AWS Marketplace. The default login user is `ec2-user`. If you prefer Ubuntu 24.04, the user is `ubuntu`, and the Ubuntu commands are in section 15.
4. **Instance type:** `m7i.xlarge`. Confirm it supports nested virtualization (see the CLI check below).
5. **Key pair:** create or choose one and download the `.pem` file.
6. **Network settings:** create a security group that allows **SSH (port 22) from My IP** only.
7. **Storage:** 40 GiB gp3.
8. Expand **Advanced details** and set **Nested virtualization** to **Enable**.
9. Select **Launch instance**.

### Optional CLI checks and launch

Before the first AWS CLI command, select the named profile that contains your AWS credentials. For the first run, create the local environment file from the example:

```
cp .env.example .env
```

Edit `.env` and set `AWS_PROFILE` to your configured AWS CLI profile. If you plan to use the Terraform automation later, also replace `TF_VAR_allowed_ssh_cidr` with your public IPv4 address followed by `/32`.

Load the updated file from the `kvm-lab` project root:

```
source .env
```

Verify the selected profile before creating or changing resources:

```
aws sts get-caller-identity --profile "${AWS_PROFILE}"
```

Check that an instance type supports the feature:

```
aws ec2 describe-instance-types \
  --instance-types m7i.xlarge \
  --query "InstanceTypes[].ProcessorInfo.SupportedFeatures" \
  --profile "${AWS_PROFILE}"
```

The output should include `nested-virtualization`.

Generate the project-local SSH key pair using the paths from `.env`:

```
bash scripts/create-key-pair.sh
```

Import its public key into EC2:

```
aws ec2 import-key-pair \
  --key-name kvm-lab \
  --public-key-material "fileb://${TF_VAR_public_key_path}" \
  --profile "${AWS_PROFILE}"
```

If the `kvm-lab` EC2 key pair already exists, verify that it matches your local public key instead of importing it again. The private key remains only in the project-local `.ssh/` directory and is never uploaded to AWS.

Use an existing public subnet and a security group that permits TCP port 22 only from your public `/32` CIDR. Replace the example subnet and security group IDs below.

Resolve the latest official RHEL 9 AMI in the configured region:

```
AMI_ID="$(
  aws ec2 describe-images \
    --owners 309956199498 \
    --filters \
      "Name=name,Values=RHEL-9*_HVM-*-x86_64-*-Hourly2-GP3" \
      "Name=architecture,Values=x86_64" \
      "Name=root-device-type,Values=ebs" \
    --query "sort_by(Images, &CreationDate)[-1].ImageId" \
    --output text \
    --profile "${AWS_PROFILE}"
)"
echo "${AMI_ID}"
```

Launch the instance and save its ID:

```
INSTANCE_ID="$(
  aws ec2 run-instances \
    --image-id "${AMI_ID}" \
    --instance-type m7i.xlarge \
    --cpu-options "NestedVirtualization=enabled" \
    --key-name kvm-lab \
    --subnet-id "subnet-REPLACE_ME" \
    --security-group-ids "sg-REPLACE_ME" \
    --associate-public-ip-address \
    --metadata-options "HttpEndpoint=enabled,HttpTokens=required" \
    --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=40,VolumeType=gp3,Encrypted=true,DeleteOnTermination=true}' \
    --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=kvm-lab}]' \
    --query "Instances[0].InstanceId" \
    --output text \
    --profile "${AWS_PROFILE}"
)"
echo "${INSTANCE_ID}"
```

The root device name varies by AMI, so confirm it with `describe-images` or in the AMI catalog if the launch fails.

Wait for both EC2 status checks and retrieve the public DNS name:

```
aws ec2 wait instance-status-ok \
  --instance-ids "${INSTANCE_ID}" \
  --profile "${AWS_PROFILE}"

HOST_DNS="$(
  aws ec2 describe-instances \
    --instance-ids "${INSTANCE_ID}" \
    --query "Reservations[0].Instances[0].PublicDnsName" \
    --output text \
    --profile "${AWS_PROFILE}"
)"
echo "${HOST_DNS}"
```

### If the instance already exists

You can turn nested virtualization on after launch. The instance must be stopped, and its type must support the feature.

1. In the EC2 console, select **Instances**, select your instance, and choose **Instance state**, then **Stop instance**. Wait until it shows **Stopped**.
2. With the instance selected, choose **Actions**, **Instance settings**, **Change CPU options**.
3. For **Nested virtualization**, choose **Enable**.
4. Review the changes, choose **Change**, then start the instance again.

CLI alternative (use your own instance ID and CPU values; an `m7i.xlarge` has 4 vCPUs, so 2 cores with 2 threads per core):

```
aws ec2 stop-instances \
  --instance-ids <instance-id> \
  --profile "${AWS_PROFILE}"

aws ec2 wait instance-stopped \
  --instance-ids <instance-id> \
  --profile "${AWS_PROFILE}"

aws ec2 modify-instance-cpu-options \
  --instance-id <instance-id> \
  --core-count 2 \
  --threads-per-core 2 \
  --nested-virtualization enabled \
  --profile "${AWS_PROFILE}"

aws ec2 start-instances \
  --instance-ids <instance-id> \
  --profile "${AWS_PROFILE}"

aws ec2 wait instance-status-ok \
  --instance-ids <instance-id> \
  --profile "${AWS_PROFILE}"
```

After the restart, your public IP address may have changed. Reconnect and run the check in section 5.

## 4. Connect to the instance

If you launched through the CLI instructions above, use the project-local key:

```
chmod 600 "${TF_VAR_private_key_path}"
ssh -i "${TF_VAR_private_key_path}" "ec2-user@${HOST_DNS}"
```

If you created and downloaded a `.pem` key through the console instead:

```
chmod 400 mykey.pem
ssh -i mykey.pem ec2-user@<public-ip-or-dns>
```

If login fails, confirm the username for your AMI and the key pair name in the instance details.

## 5. Check hardware virtualization

```
egrep -c '(vmx|svm)' /proc/cpuinfo
lscpu | grep -i virtualization
```

The first command should print a number above zero, and the second should show `VT-x`. If you get zero, nested virtualization is not enabled or the instance type is unsupported. Go back to section 3.

## 6. Update the system and install KVM

```
sudo dnf update -y
sudo dnf install -y qemu-kvm libvirt virt-install libvirt-client libguestfs-tools libvirt-daemon-config-network
sudo systemctl enable --now libvirtd
```

RHEL images on AWS are already set up to use Red Hat’s update service, so `dnf update` works without registering a subscription. This lab targets RHEL 9. If you launched RHEL 10 and `libvirtd.service` is not found, enable the modular libvirt daemons instead:

```
sudo systemctl enable --now virtqemud.socket virtnetworkd.socket virtstoraged.socket virtnodedevd.socket
```

Add your user to the libvirt group so you can run `virsh` without `sudo`, then log out and back in:

```
sudo usermod -aG libvirt $USER
exit
```

Reconnect and validate the host:

```
ls -l /dev/kvm
sudo virt-host-validate qemu
systemctl status libvirtd
sudo virsh -c qemu:///system list --all
```

Expected: `/dev/kvm` exists, most checks print PASS, and the system libvirt connection shows an empty table. Some WARN lines (for example about IOMMU) are normal on a cloud instance.

## 7. Check SELinux and firewalld

This is good Red Hat practice, because both are active by default.

```
getenforce
sudo firewall-cmd --get-active-zones
sudo firewall-cmd --list-all
ls -Zd /var/lib/libvirt/images
```

- `getenforce` should print `Enforcing`. Do not disable it.
- libvirt’s NAT network adds its own firewall zone for the `virbr0` bridge, so you may see a `libvirt` zone later.
- `ls -Z` shows the SELinux label on the image directory (for example `virt_image_t`).

## 8. Download a base image and create the VM disk

You will use a preinstalled cloud image, so no interactive operating-system installer is needed.

```
cd /var/lib/libvirt/images
sudo curl -LO https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img
sudo curl -LO https://cloud-images.ubuntu.com/noble/current/SHA256SUMS
grep 'noble-server-cloudimg-amd64.img$' SHA256SUMS | sha256sum -c -
sudo qemu-img info noble-server-cloudimg-amd64.img
```

If the URL no longer works, find the current link on the Ubuntu cloud images site, or use the Rocky Linux GenericCloud image as the guest instead. The Red Hat guest image is also available, but needs a free Red Hat account to download.

Create a VM disk as a thin overlay on top of the base image, so many VMs can share one base:

```
sudo qemu-img create -f qcow2 -F qcow2 -b /var/lib/libvirt/images/noble-server-cloudimg-amd64.img /var/lib/libvirt/images/vm1.qcow2 20G
sudo qemu-img info /var/lib/libvirt/images/vm1.qcow2
```

The output shows `backing file`, which is how copy-on-write works. If you ever move images from another directory, fix their labels with `sudo restorecon -Rv /var/lib/libvirt/images`.

## 9. Prepare cloud-init

cloud-init sets the hostname, user and SSH key on first boot.

Generate an SSH key on the host if you don’t have one:

```
ssh-keygen -t ed25519 -N "" -f ~/.ssh/id_ed25519
cat ~/.ssh/id_ed25519.pub
```

Create the user-data file (paste your public key where shown):

```
mkdir -p ~/lab && cd ~/lab
cat > user-data <<'EOF'
#cloud-config
hostname: vm1
users:
  - name: lab
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - <paste your public key here>
EOF
```

## 10. Create and start the VM

List valid OS variants and pick one that matches:

```
osinfo-query os | grep -i ubuntu
```

Ensure the default libvirt NAT network is active and starts with the host:

```
sudo virsh net-info default >/dev/null 2>&1 || \
  sudo virsh net-define /usr/share/libvirt/networks/default.xml
sudo virsh net-info default | grep -q "Active:.*yes" || sudo virsh net-start default
sudo virsh net-autostart default
```

Create the VM:

```
sudo virt-install \
  --name vm1 \
  --memory 2048 \
  --vcpus 2 \
  --disk path=/var/lib/libvirt/images/vm1.qcow2,format=qcow2 \
  --import \
  --os-variant ubuntu24.04 \
  --network network=default \
  --cloud-init user-data=$HOME/lab/user-data \
  --noautoconsole
```

If `ubuntu24.04` is not in the list, use another Ubuntu variant from the `osinfo-query` output.

Because `virt-install` ran with `sudo`, it created the VM on the system libvirt connection (`qemu:///system`). Wait about a minute, then check that same connection:

```
sudo virsh -c qemu:///system list --all
sudo virsh -c qemu:///system domifaddr vm1
```

If plain `virsh uri` prints `qemu:///session`, plain `virsh list --all` checks your per-user session and will not show this VM. For the remaining examples, use `sudo virsh`, or add `-c qemu:///system` when needed.

The second command shows an address in the `192.168.122.0/24` range. Log in from the host:

```
ssh lab@<vm-ip>
```

If it fails the first time, wait another 30 seconds for cloud-init to finish.

## 11. Core virsh operations

| Command | What it does |
| --- | --- |
| `sudo virsh list --all` | Lists all VMs |
| `sudo virsh dominfo vm1` | Shows VM details |
| `sudo virsh shutdown vm1` | Clean shutdown |
| `sudo virsh start vm1` | Starts a VM |
| `sudo virsh reboot vm1` | Reboots a VM |
| `sudo virsh destroy vm1` | Force power off (not a delete) |
| `sudo virsh console vm1` | Serial console (press Ctrl and \] to exit) |
| `sudo virsh dumpxml vm1` | Shows the full VM definition |
| `sudo virsh autostart vm1` | Starts the VM at host boot |
| `sudo virsh domstats vm1` | Shows CPU, memory, disk and network counters |

Read the output of `sudo virsh dumpxml vm1` once, and find the memory, vCPU count, disk and network sections.

## 12. Networking

The default libvirt network is a NAT network on a virtual bridge called `virbr0`.

```
sudo virsh net-list --all
sudo virsh net-dumpxml default
ip addr show virbr0
```

From inside the VM, test internet access (`ping 8.8.8.8` and `curl -I https://example.com`). The VM reaches the internet through the host.

**Reaching the VM from your laptop:** the VM has a private address, so jump through the host:

```
ssh -J ec2-user@<host-public-ip> lab@<vm-ip>
```

**Why not bridged networking?** AWS does not forward traffic for extra MAC addresses on an instance network interface, so a simple bridge to the VPC does not work. NAT is the right choice on EC2, and this is a good interview detail.

If the VM gets no IP address:

```
sudo virsh net-start default
sudo virsh net-autostart default
```

## 13. Storage operations

**Snapshots**

```
sudo virsh snapshot-create-as vm1 snap1 --description "clean state"
sudo virsh snapshot-list vm1
```

Inside the VM, make a change (for example `touch /tmp/after-snap`), then roll back:

```
sudo virsh snapshot-revert vm1 snap1
sudo virsh snapshot-delete vm1 snap1
```

Snapshots are not backups. They live in the same qcow2 file.

**Attach a second disk**

```
sudo qemu-img create -f qcow2 /var/lib/libvirt/images/data1.qcow2 5G
sudo virsh attach-disk vm1 /var/lib/libvirt/images/data1.qcow2 vdb --driver qemu --subdriver qcow2 --persistent
```

In the VM, run `lsblk`, then format and mount it:

```
sudo mkfs.ext4 /dev/vdb
sudo mount /dev/vdb /mnt
```

## 14. Resources and a second VM

**Change resources**

```
sudo virsh setmem vm1 1G --live
sudo virsh dominfo vm1
sudo virsh vcpuinfo vm1
```

Increasing the maximum memory or vCPUs needs a shutdown and `sudo virsh setmaxmem` or `sudo virsh setvcpus --config`.

**Clone-style second VM from the same base**

Create another overlay and a separate cloud-init file:

```
sudo qemu-img create \
  -f qcow2 \
  -F qcow2 \
  -b /var/lib/libvirt/images/noble-server-cloudimg-amd64.img \
  /var/lib/libvirt/images/vm2.qcow2 \
  20G

sed 's/^hostname: vm1$/hostname: vm2/' \
  "$HOME/lab/user-data" \
  > "$HOME/lab/user-data-vm2"
```

Create `vm2`:

```
sudo virt-install \
  --name vm2 \
  --memory 2048 \
  --vcpus 2 \
  --disk path=/var/lib/libvirt/images/vm2.qcow2,format=qcow2 \
  --import \
  --os-variant ubuntu24.04 \
  --network network=default \
  --cloud-init user-data="$HOME/lab/user-data-vm2" \
  --noautoconsole
```

Use the same supported Ubuntu OS variant selected for `vm1`. Confirm both guests are running and have DHCP leases:

```
sudo virsh list --all
sudo virsh domifaddr vm1 --source lease
sudo virsh domifaddr vm2 --source lease
```

Connect to one guest and ping the private address of the other.

**Observe the host under load.** On the host, run `top` and notice the `qemu-kvm` processes, one per VM. That shows each VM is just a Linux process.

## 15. If you chose Ubuntu 24.04 for the host

| Step | Command |
| --- | --- |
| Install | `sudo apt update && sudo apt install -y qemu-kvm libvirt-daemon-system libvirt-clients virtinst cpu-checker` |
| Check KVM | `kvm-ok` |
| Group | `sudo usermod -aG libvirt,kvm $USER`, then log out and in |
| Login user | `ubuntu` |
| Firewall | `ufw` instead of firewalld |
| MAC control | AppArmor instead of SELinux |

The `virsh`, `virt-install` and `qemu-img` commands are the same.

## 16. Troubleshooting

| Symptom | Check |
| --- | --- |
| `/dev/kvm` missing | Nested virtualization not enabled, or an unsupported instance type |
| `Permission denied` using virsh | Not in the libvirt group, or you need to log out and back in |
| VM has no IP | `sudo virsh net-list --all`, then `sudo virsh net-start default` |
| VM won’t start | Read `/var/log/libvirt/qemu/vm1.log` and `journalctl -u libvirtd` |
| Disk permission errors | `sudo ausearch -m avc -ts recent` for SELinux, then `restorecon -Rv` on the path |
| Cannot SSH into the VM | Wait for cloud-init, check the public key in `user-data` and the VM IP |
| Very slow VMs | Normal for nested virtualization. Use fewer VMs or a larger instance |

## 17. Clean up

```
sudo virsh destroy vm1
sudo virsh undefine vm1 --remove-all-storage
sudo virsh destroy vm2
sudo virsh undefine vm2 --remove-all-storage
```

Then in the AWS console, **stop** the instance to pause charges for compute (the EBS volume still costs a little), or **terminate** it to remove everything.

If you launched with the CLI and still have `INSTANCE_ID` in the current shell, terminate the instance:

```
aws ec2 terminate-instances \
  --instance-ids "${INSTANCE_ID}" \
  --profile "${AWS_PROFILE}"

aws ec2 wait instance-terminated \
  --instance-ids "${INSTANCE_ID}" \
  --profile "${AWS_PROFILE}"
```

Delete the EC2 key pair only if you imported it specifically for this lab and no other instance uses it:

```
aws ec2 delete-key-pair \
  --key-name kvm-lab \
  --profile "${AWS_PROFILE}"
```

Check that no manually created volumes, Elastic IPs, security groups or network resources remain.

## 18. Skills checklist

Tick each item when you can do it without notes:

- Launch an EC2 instance with nested virtualization enabled
- Verify `/dev/kvm` and run `virt-host-validate`
- Explain the roles of KVM, QEMU and libvirt
- Create a qcow2 overlay disk and explain the backing file
- Create a VM with `virt-install` and cloud-init
- Start, stop, destroy and undefine a VM with `virsh`
- Take, revert and delete a snapshot
- Attach an extra disk to a running VM
- Explain NAT networking and why bridging is limited on EC2
- Find and fix an SELinux denial with `ausearch` and `restorecon`

## 19. How to talk about it in the interview

“I built a KVM lab on AWS using nested virtualization on a Red Hat Enterprise Linux 9 instance. I used libvirt and virt-install with cloud-init to launch VMs from a shared base image, managed them with virsh, practiced snapshots and disk attach, and used NAT networking because AWS doesn’t support a simple bridge. I also checked SELinux and firewalld on the host. I’d like to extend it to live migration and automate it with Terraform and Ansible.”

Say only what you actually completed.

## 20. Automated deployment with Terraform and Ansible

The [`terraform/`](terraform/) configuration creates:

- A VPC, public subnet, internet gateway, route table and restricted SSH security group
- An EC2 key pair from your existing local public key
- A current official RHEL 9 EC2 instance with encrypted 40 GiB gp3 storage
- Launch-time nested virtualization (AWS provider 6.33 or newer)
- An Ansible inventory containing the new host's public DNS name

The [`ansible/`](ansible/) playbook installs and validates KVM, starts libvirt's NAT network, downloads the Ubuntu 24.04 cloud image, and idempotently creates `vm1` and `vm2` as 2-vCPU, 2-GiB guests. It also creates an SSH key on the KVM host and authorizes it for the `lab` user in both guests.

After configuring `.env`, the complete Terraform and Ansible workflow can be run with:

```
./scripts/deploy-lab.sh
```

The script displays the Terraform plan and requires confirmation before creating or changing AWS resources. The remaining commands in this section show the same process step by step.

### Prerequisites

- Terraform 1.6 or newer
- Ansible Core 2.15 or newer
- An AWS CLI named profile with permission to create EC2 and VPC resources
- An AWS account allowed to use the selected instance type. Check the regional EC2 vCPU quota before applying.

### Create the AWS infrastructure

Create the local environment file and find your current public IPv4 address:

```
cp .env.example .env
curl -4 https://checkip.amazonaws.com
```

Edit `.env`, set `AWS_PROFILE`, replace `TF_VAR_allowed_ssh_cidr` with your address followed by `/32`, and adjust any other inputs. From the `kvm-lab` project root, load the environment, verify the profile, generate the configured SSH key pair, and deploy:

```
source .env
aws sts get-caller-identity --profile "${AWS_PROFILE}"
bash scripts/create-key-pair.sh
terraform -chdir=terraform init
terraform -chdir=terraform plan
terraform -chdir=terraform apply
```

Terraform prints SSH and Ansible commands after creating the instance. Wait for both EC2 status checks before running Ansible:

```
aws ec2 wait instance-status-ok \
  --instance-ids "$(terraform -chdir=terraform output -raw kvm_host_instance_id)" \
  --profile "${AWS_PROFILE}"
```

A public IPv4 address is assigned automatically and can change if the instance is stopped and started; another `terraform -chdir=terraform apply` refreshes the generated inventory.

### Provision KVM and create both guests

From the `kvm-lab` project root:

```
ansible -i ansible/inventory.ini kvm_hosts -m ping
ansible-playbook -i ansible/inventory.ini ansible/site.yml
```

The Ubuntu image download and first guest boots can take several minutes. The final tasks print the guest DHCP addresses. Re-running the playbook preserves existing VM disks and definitions and starts either VM if it was shut down.

Connect to the host and verify the result:

```
terraform -chdir=terraform output -raw ssh_command
ssh -i .ssh/kvm-lab ec2-user@<host-public-dns>
sudo virsh list --all
sudo virsh domifaddr vm1 --source lease
sudo virsh domifaddr vm2 --source lease
ssh lab@<vm-ip>
```

The last SSH command is run from the KVM host because the guests are on libvirt's private NAT network.

### Destroy the lab

Terraform destruction terminates the host and deletes its root EBS volume, VPC resources, security group and EC2 key pair:

```
./scripts/destroy-lab.sh
```

Alternatively, run Terraform directly:

```
terraform -chdir=terraform plan -destroy
terraform -chdir=terraform destroy
```

Review the plan before confirming. Destroy the lab when it is not in use to avoid EC2 and EBS charges.

## 21. Next steps

- **Live migration:** launch a second instance and migrate a running VM between hosts with `virsh migrate` (needs shared storage or the `--copy-storage-all` option).
- **Proxmox:** install Proxmox VE in a VM on your nested host to see a full management platform.
- **Document it:** save your commands and screenshots as notes in a GitHub repository (without keys, IP addresses or account IDs) to use as evidence in applications.