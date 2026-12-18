# One application, least privilege: the updater runs in the application's own namespace,
# can write only its own pull secret there, and its IAM user can pull only from the
# application's repository.

resource "kubernetes_namespace_v1" "app" {
  metadata {
    name = "myapp"
  }
}

resource "aws_ecr_repository" "app" {
  name = "myapp"
}

module "ecr_credentials" {
  source = "../.."

  prefix     = "myapp"
  aws_region = "eu-central-1"

  create_namespace     = false
  kubernetes_namespace = kubernetes_namespace_v1.app.metadata[0].name
  target_namespaces    = kubernetes_namespace_v1.app.metadata[0].name
  rbac_scope           = "namespace"
  secret_name          = "myapp-ecr"

  ecr_repository_arns = [aws_ecr_repository.app.arn]

  # The Deployment below needs the secret in the same apply.
  bootstrap_job_wait_for_completion = true
}

resource "kubernetes_deployment_v1" "app" {
  metadata {
    name      = "myapp"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
  }

  spec {
    selector {
      match_labels = { app = "myapp" }
    }

    template {
      metadata {
        labels = { app = "myapp" }
      }

      spec {
        image_pull_secrets {
          name = module.ecr_credentials.secret_name
        }

        container {
          name  = "app"
          image = "${aws_ecr_repository.app.repository_url}:1.0.0"
        }
      }
    }
  }

  depends_on = [module.ecr_credentials]
}
