variable "aws_region" {
  description = "AWS region in which to create the lab."
  type        = string
  default     = "us-west-2"
}

variable "name" {
  description = "Name prefix for lab resources."
  type        = string
  default     = "kvm-lab"
}

variable "vpc_cidr" {
  description = "CIDR block for the lab VPC."
  type        = string
  default     = "10.20.0.0/16"
}

variable "subnet_cidr" {
  description = "CIDR block for the public subnet."
  type        = string
  default     = "10.20.1.0/24"
}

variable "allowed_ssh_cidr" {
  description = "Public CIDR allowed to SSH to the host, normally your IP with /32."
  type        = string

  validation {
    condition     = can(cidrhost(var.allowed_ssh_cidr, 0)) && !strcontains(var.allowed_ssh_cidr, ":")
    error_message = "allowed_ssh_cidr must be a valid IPv4 CIDR block."
  }
}

variable "instance_type" {
  description = "EC2 instance type with nested virtualization support."
  type        = string
  default     = "m7i.xlarge"

  validation {
    condition     = can(regex("^(c7i|c8i|m7i|m8i|r7i|r8i)(-flex)?\\.", var.instance_type))
    error_message = "Use a supported C7i/C8i/M7i/M8i/R7i/R8i instance type."
  }
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB."
  type        = number
  default     = 40

  validation {
    condition     = var.root_volume_size >= 40
    error_message = "root_volume_size must be at least 40 GiB for the host and two guest disks."
  }
}

variable "public_key_path" {
  description = "Local SSH public key uploaded to AWS."
  type        = string
}

variable "private_key_path" {
  description = "Matching local private key path written into the generated Ansible inventory."
  type        = string
}

variable "tags" {
  description = "Tags applied to every supported resource."
  type        = map(string)
  default = {
    Project   = "kvm-lab"
    ManagedBy = "terraform"
  }
}
