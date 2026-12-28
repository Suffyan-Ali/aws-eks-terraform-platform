variable "name" {
  description = "Prefix for this isolated environment."
  type        = string
  default     = "eks-lab"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,17}[a-z0-9]$", var.name))
    error_message = "Use 3 to 19 lowercase letters, digits or hyphens starting with a letter and ending with a letter or digit."
  }
}

variable "region" {
  description = "Commercial AWS Region with at least two standard availability zones."
  type        = string
  default     = "us-east-2"
}

variable "account_id" {
  description = "Expected 12-digit AWS account. Terraform refuses credentials for a different account."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "Use a twelve-digit AWS account ID."
  }
}

variable "operator_role_arn" {
  description = "Permanent IAM role ARN for the lab administrator. Do not supply an STS session ARN."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:iam::${var.account_id}:role/[A-Za-z0-9+=,.@_/-]+$", var.operator_role_arn))
    error_message = "Use an IAM role in the expected account."
  }
}

variable "operator_cidr" {
  description = "One trusted public IPv4 address with /32. Null keeps the API private."
  type        = string
  default     = null
  validation {
    condition     = var.operator_cidr == null ? true : (can(cidrnetmask(var.operator_cidr)) && endswith(var.operator_cidr, "/32"))
    error_message = "Supply one IPv4 address ending in /32, or null for private-only access."
  }
}

variable "nat_per_zone" {
  description = "Use two NAT gateways for zonal egress. False shares one gateway to reduce hourly charges."
  type        = bool
  default     = true
}

variable "capacity" {
  description = "Initial size and Cluster Autoscaler boundaries for the managed group."
  type        = object({ min = number, desired = number, max = number })
  default     = { min = 2, desired = 2, max = 4 }
  validation {
    condition     = (var.capacity.min >= 2 && var.capacity.min <= var.capacity.desired && var.capacity.desired <= var.capacity.max && var.capacity.max <= 8 && alltrue([for count in values(var.capacity) : floor(count) == count]))
    error_message = "Use whole numbers with 2 <= min <= desired <= max <= 8."
  }
}

variable "private_operator_cidr" {
  description = "Optional single IPv4 source over a routed private path to the Kubernetes API."
  type        = string
  default     = null
  validation {
    condition = var.private_operator_cidr == null ? true : (
      can(cidrnetmask(var.private_operator_cidr)) && endswith(var.private_operator_cidr, "/32") &&
      can(regex("^(10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)", var.private_operator_cidr))
    )
    error_message = "Use one RFC1918 IPv4 address with /32 or null."
  }
}
