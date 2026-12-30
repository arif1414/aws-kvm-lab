output "kvm_host_instance_id" {
  description = "EC2 instance ID of the KVM host."
  value       = aws_instance.kvm_host.id
}

output "kvm_host_public_ip" {
  description = "Public IPv4 address of the KVM host."
  value       = aws_instance.kvm_host.public_ip
}

output "kvm_host_public_dns" {
  description = "Public DNS name of the KVM host."
  value       = aws_instance.kvm_host.public_dns
}

output "ssh_command" {
  description = "Command for connecting to the KVM host."
  value       = "ssh -i ${pathexpand(var.private_key_path)} ec2-user@${aws_instance.kvm_host.public_dns}"
}

output "ansible_command" {
  description = "Command for provisioning KVM and its two guests."
  value       = "ansible-playbook -i ansible/inventory.ini ansible/site.yml"
}
