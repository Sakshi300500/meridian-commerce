data "aws_iam_policy_document" "backend_pod_identity_trust" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }

    actions = [
      "sts:AssumeRole",
      "sts:TagSession"
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-namespace"
      values   = ["meridian"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/kubernetes-service-account"
      values   = ["meridian-backend"]
    }
  }
}

resource "aws_iam_role" "backend_pod" {
  name = "${var.project_name}-${var.environment}-backend-pod-role"

  assume_role_policy = data.aws_iam_policy_document.backend_pod_identity_trust.json
}

data "aws_iam_policy_document" "backend_secret_access" {
  statement {
    effect = "Allow"

    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret"
    ]

    resources = [
      aws_db_instance.main.master_user_secret[0].secret_arn
    ]
  }
}

resource "aws_iam_role_policy" "backend_secret_access" {
  name   = "${var.project_name}-${var.environment}-backend-secret-access"
  role   = aws_iam_role.backend_pod.id
  policy = data.aws_iam_policy_document.backend_secret_access.json
}

resource "aws_eks_pod_identity_association" "backend" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "meridian"
  service_account = "meridian-backend"
  role_arn        = aws_iam_role.backend_pod.arn
}
