variable "region" {
  type    = string
  default = "us-east-2"
}

variable "account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "Use the twelve digits of your sandbox AWS account."
  }
}

variable "name" {
  type    = string
  default = "eks-lab"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,17}[a-z0-9]$", var.name))
    error_message = "Use 3 to 19 lowercase letters, digits or hyphens starting with a letter and ending with a letter or digit."
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]
}

resource "aws_s3_bucket" "state" {
  bucket        = "${var.name}-tfstate-${var.account_id}-${var.region}"
  force_destroy = false
  tags          = { Project = var.name, Purpose = "Terraform state" }
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.state]
}

output "backend" {
  description = "Write this to a local .tfbackend file in the parent directory."
  value       = <<-CONFIG
    bucket = "${aws_s3_bucket.state.bucket}"
    key    = "${var.name}/platform.tfstate"
    region = "${var.region}"
    allowed_account_ids = ["${var.account_id}"]
  CONFIG
}
