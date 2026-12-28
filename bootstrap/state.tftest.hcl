mock_provider "aws" {}
variables { account_id = "123456789012" }
run "state_protection" {
  command = plan
  assert {
    condition = (
      !aws_s3_bucket.state.force_destroy &&
      aws_s3_bucket_versioning.state.versioning_configuration[0].status == "Enabled" &&
      aws_s3_bucket_public_access_block.state.block_public_acls &&
      aws_s3_bucket_public_access_block.state.ignore_public_acls &&
      aws_s3_bucket_public_access_block.state.block_public_policy &&
      aws_s3_bucket_public_access_block.state.restrict_public_buckets
    )
    error_message = "The state bucket must be private and versioned."
  }
  assert {
    condition     = strcontains(output.backend, "eks-lab-tfstate-123456789012-us-east-2") && strcontains(output.backend, "eks-lab/platform.tfstate")
    error_message = "Wrong bucket or key in the generated backend."
  }
}
