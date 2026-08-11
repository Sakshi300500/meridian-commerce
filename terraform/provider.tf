provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "Meridian-Commerce"
      Environment = "dev"
      ManagedBy   = "Terraform"
    }
  }
}
