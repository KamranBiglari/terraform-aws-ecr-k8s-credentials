# AWS ECR Kubernetes Credentials Terraform Module

[![Terraform](https://img.shields.io/badge/Terraform-%3E%3D1.2-623CE4?logo=terraform)](https://www.terraform.io/)
[![AWS](https://img.shields.io/badge/AWS-Provider-FF9900?logo=amazon-aws)](https://registry.terraform.io/providers/hashicorp/aws/latest)
[![Kubernetes](https://img.shields.io/badge/Kubernetes-Provider-326CE5?logo=kubernetes)](https://registry.terraform.io/providers/hashicorp/kubernetes/latest)

Keeps an Amazon ECR pull secret fresh in any Kubernetes cluster, EKS or not.

An ECR authorization token lasts 12 hours. Once it expires, a pod that needs to pull an image
(a new deployment, a reschedule onto another node) fails with `ImagePullBackOff`. This module
runs a CronJob that asks ECR for a new token every 6 hours and writes it to a
`docker-registry` secret your pods name in `imagePullSecrets`.

## Features

- **Fresh credentials, always**: a CronJob refreshes the secret every 6 hours (configurable), well
  inside the 12-hour token lifetime, and a one-shot bootstrap Job fills it on apply.
- **Two scopes**: one updater for the **whole cluster**, or a **least-privilege** updater for
  a few namespaces that can touch only its own secret there (see [Choosing a scope](#choosing-a-scope)).
- **Narrow IAM**: pull from every repository in the account, or only from the ones you list.
- **Your IAM user or ours**: the module creates a pull-only IAM user, or takes existing keys.
- **Hardened pods**: non-root (UID 1000), read-only root filesystem, no privilege escalation, all
  capabilities dropped, `RuntimeDefault` seccomp; passes the `restricted` Pod Security Standard.
- **Any cluster**: self-hosted, Talos, k3s, Hetzner, on premises; it needs only outbound HTTPS to AWS.

## Requirements

| Name | Version |
|------|---------|
| Terraform | >= 1.2 |
| AWS provider | >= 4.0, < 7.0 |
| Kubernetes provider | >= 2.0, < 4.0 |

The AWS provider must point at the account that owns the ECR repositories; the Kubernetes provider
at the cluster.

## Choosing a scope

| | `rbac_scope = "cluster"` (default) | `rbac_scope = "namespace"` |
|---|---|---|
| Updates the secret in | every namespace (minus `exclude_namespaces`), or `target_namespaces` | `target_namespaces` only |
| Kubernetes permissions | a **ClusterRole**: get, create, patch and update on **every secret in every namespace**, and list namespaces | a **Role in each target namespace**: get, patch and update on **`secret_name` only**, and create secrets |
| Namespaces | discovered on each run; new namespaces get the secret automatically | must exist before apply |
| Good for | one shared updater for a whole cluster | one application, or a cluster shared with other teams |

With the cluster scope, a stolen service account token from the updater can rewrite any secret in
the cluster. Use the namespace scope unless you need cluster-wide discovery.

Pair either scope with `ecr_repository_arns` to limit what the IAM user can pull.

## Usage

### Whole cluster

Every namespace gets `ecr-registry-credentials`, refreshed every 6 hours.

```hcl
module "ecr_credentials" {
  source  = "KamranBiglari/ecr-k8s-credentials/aws"
  version = "~> 0.3"

  prefix     = "myapp"
  aws_region = "eu-central-1"
}
```

### One application, least privilege

The updater runs in the application's own namespace, may write only its own secret there, and its
IAM user may pull only from the application's repository.

```hcl
module "ecr_credentials" {
  source  = "KamranBiglari/ecr-k8s-credentials/aws"
  version = "~> 0.3"

  prefix     = "myapp"
  aws_region = "eu-central-1"

  # Kubernetes: run in the app's namespace, touch only this secret there.
  create_namespace     = false
  kubernetes_namespace = kubernetes_namespace.app.metadata[0].name
  target_namespaces    = kubernetes_namespace.app.metadata[0].name
  rbac_scope           = "namespace"
  secret_name          = "myapp-ecr"

  # AWS: pull from this repository only.
  ecr_repository_arns = [aws_ecr_repository.app.arn]

  # Fill the secret before the Deployment below needs it.
  bootstrap_job_wait_for_completion = true
}

resource "kubernetes_deployment" "app" {
  # ...
  spec {
    template {
      spec {
        image_pull_secrets {
          name = module.ecr_credentials.secret_name
        }
        # ...
      }
    }
  }

  depends_on = [module.ecr_credentials]
}
```

Name the secret something only this module writes (not the default `ecr-registry-credentials`)
if a cluster-wide updater also runs in the cluster: otherwise the two overwrite each other.

### Using existing IAM credentials

```hcl
module "ecr_credentials" {
  source  = "KamranBiglari/ecr-k8s-credentials/aws"
  version = "~> 0.3"

  prefix     = "myapp"
  aws_region = "eu-central-1"

  create_iam_user       = false
  aws_access_key_id     = var.ecr_access_key_id
  aws_secret_access_key = var.ecr_secret_access_key
}
```

### IAM user only

Create the IAM user and keys here, and run the updater some other way:

```hcl
module "ecr_credentials" {
  source  = "KamranBiglari/ecr-k8s-credentials/aws"
  version = "~> 0.3"

  prefix = "myapp"

  create_kubernetes_resources = false
}
```

### All options

```hcl
module "ecr_credentials" {
  source  = "KamranBiglari/ecr-k8s-credentials/aws"
  version = "~> 0.3"

  prefix     = "myapp"
  aws_region = "eu-central-1"

  # IAM
  create_iam_user     = true
  iam_user_path       = "/service/"
  ecr_repository_arns = [] # empty: every repository in the account

  # Kubernetes
  create_kubernetes_resources = true
  create_namespace            = true
  kubernetes_namespace        = "ecr-updater"
  rbac_scope                  = "cluster"
  secret_name                 = "ecr-registry-credentials"
  target_namespaces           = ""            # empty: every namespace
  exclude_namespaces          = "kube-public kube-node-lease"

  # Schedule and pods
  cronjob_schedule                  = "0 */6 * * *"
  cronjob_image                     = "kamranbiglari/ecr-k8s-updater:v0.2.3"
  cronjob_image_pull_policy         = "IfNotPresent"
  cronjob_concurrency_policy        = "Forbid"
  cronjob_starting_deadline_seconds = 900
  successful_jobs_history_limit     = 3
  failed_jobs_history_limit         = 3
  cronjob_node_selector             = { "kubernetes.io/os" = "linux" }
  cronjob_tolerations               = []
  cronjob_cpu_request               = "50m"
  cronjob_cpu_limit                 = "100m"
  cronjob_memory_request            = "64Mi"
  cronjob_memory_limit              = "128Mi"

  # Bootstrap Job on apply
  create_bootstrap_job              = true
  bootstrap_job_wait_for_completion = false
  bootstrap_job_timeout             = "5m"
  bootstrap_job_ttl_seconds         = 900

  tags = {
    Environment = "production"
  }
}
```

## How it works

```
 Terraform apply                         every 6 hours
       │                                       │
       ▼                                       ▼
 ┌───────────────┐                     ┌───────────────┐
 │ Bootstrap Job │                     │    CronJob    │   ecr-k8s-updater image
 └───────┬───────┘                     └───────┬───────┘   (aws CLI + kubectl)
         └─────────────────┬───────────────────┘
                           ▼
          aws ecr get-login-password      (pull-only IAM user)
                           │
                           ▼
          namespaces: target_namespaces, or every namespace minus exclude_namespaces
                           │
                           ▼
          kubectl apply docker-registry secret <secret_name> in each namespace
```

1. **IAM user** with a pull-only policy: every repository, or `ecr_repository_arns`.
2. **Namespace** for the updater (or an existing one with `create_namespace = false`), holding its
   AWS keys in a secret.
3. **Service account and RBAC**: a ClusterRole, or a Role in each target namespace.
4. **Bootstrap Job** on apply, so the secret exists at once (`create_bootstrap_job = false` skips it).
5. **CronJob** on `cronjob_schedule`, running the same script as the bootstrap Job.

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| prefix | Prefix for naming resources | `string` | n/a | yes |
| aws_region | Region of the ECR repositories; empty uses the provider's region | `string` | `null` | no |
| create_iam_user | Create a pull-only IAM user and access key | `bool` | `true` | no |
| iam_user_name | Name of the IAM user; empty uses `<prefix>-ecr-k8s-user` | `string` | `""` | no |
| iam_user_path | Path of the IAM user | `string` | `"/system/"` | no |
| iam_user_policy_name | Name of the IAM user's inline policy; empty uses `<prefix>-ecr-k8s-policy` | `string` | `""` | no |
| ecr_repository_arns | Repositories the IAM user may pull from; empty allows every repository in the account | `list(string)` | `[]` | no |
| aws_access_key_id | Existing access key ID, when `create_iam_user = false` | `string` | `""` | no |
| aws_secret_access_key | Existing secret access key, when `create_iam_user = false` | `string` | `""` | no |
| create_kubernetes_resources | Create the namespace, RBAC, CronJob and bootstrap Job | `bool` | `true` | no |
| create_namespace | Create `kubernetes_namespace`; false runs the updater in an existing namespace of that name | `bool` | `true` | no |
| kubernetes_namespace | Namespace the updater runs in | `string` | `"ecr-updater"` | no |
| rbac_scope | `"cluster"` (ClusterRole) or `"namespace"` (a Role in each of `target_namespaces`); see [Choosing a scope](#choosing-a-scope) | `string` | `"cluster"` | no |
| secret_name | Name of the `docker-registry` secret written in each namespace | `string` | `"ecr-registry-credentials"` | no |
| target_namespaces | Space-separated namespaces to update; empty discovers every namespace (cluster scope only) | `string` | `""` | no |
| exclude_namespaces | Space-separated namespaces to skip | `string` | `"kube-public"` | no |
| cronjob_schedule | Cron schedule of the refresh | `string` | `"0 */6 * * *"` | no |
| cronjob_image | Image of the updater (aws CLI and kubectl) | `string` | `"kamranbiglari/ecr-k8s-updater:v0.2.3"` | no |
| cronjob_image_pull_policy | `Always`, `IfNotPresent` or `Never`; `Always` if you track a mutable tag | `string` | `"IfNotPresent"` | no |
| cronjob_concurrency_policy | `Allow`, `Forbid` or `Replace` | `string` | `"Forbid"` | no |
| cronjob_starting_deadline_seconds | How late a missed run may still start | `number` | `900` | no |
| successful_jobs_history_limit | Successful Jobs kept | `number` | `3` | no |
| failed_jobs_history_limit | Failed Jobs kept | `number` | `3` | no |
| cronjob_node_selector | Node selector for the updater pods | `map(string)` | `{}` | no |
| cronjob_tolerations | Tolerations for the updater pods | `list(object)` | `[]` | no |
| cronjob_cpu_request | CPU request | `string` | `"50m"` | no |
| cronjob_cpu_limit | CPU limit | `string` | `"100m"` | no |
| cronjob_memory_request | Memory request | `string` | `"64Mi"` | no |
| cronjob_memory_limit | Memory limit | `string` | `"128Mi"` | no |
| create_bootstrap_job | Run a one-shot Job on apply so the secret exists at once | `bool` | `true` | no |
| bootstrap_job_wait_for_completion | Make apply wait for the bootstrap Job; set true when a resource in the same apply needs the secret | `bool` | `false` | no |
| bootstrap_job_timeout | How long apply waits for the bootstrap Job | `string` | `"5m"` | no |
| bootstrap_job_ttl_seconds | Seconds before the finished bootstrap Job is deleted | `number` | `900` | no |
| tags | Extra tags on AWS resources | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
|------|-------------|
| iam_user_name | Name of the IAM user created for ECR access |
| iam_user_arn | ARN of the IAM user created for ECR access |
| iam_access_key_id | Access key ID of the IAM user (sensitive) |
| iam_secret_access_key | Secret access key of the IAM user (sensitive) |
| kubernetes_namespace | Namespace the updater runs in |
| kubernetes_service_account | Service account of the updater |
| cronjob_name | Name of the CronJob |
| ecr_registry_url | ECR registry URL (`<account>.dkr.ecr.<region>.amazonaws.com`) |
| aws_account_id | AWS account ID |
| secret_name | Name of the `docker-registry` secret to reference in `imagePullSecrets` |

## Using the secret

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: my-app
spec:
  containers:
    - name: app
      image: <account-id>.dkr.ecr.<region>.amazonaws.com/my-repo:1.2.3
  imagePullSecrets:
    - name: ecr-registry-credentials # var.secret_name, or the secret_name output
```

## Security

- **IAM**: the user can get a token and pull images; nothing else. Set `ecr_repository_arns` to
  limit pulls to named repositories (`ecr:GetAuthorizationToken` itself cannot be scoped).
- **Kubernetes RBAC**: see [Choosing a scope](#choosing-a-scope). Prefer `rbac_scope = "namespace"`
  when you know the namespaces.
- **Secrets**: the IAM keys live in a Kubernetes secret in the updater's namespace; anyone who can
  read secrets there can pull your images. Enable encryption at rest for secrets in your cluster.
- **Rotation**: the token is replaced every 6 hours, half its lifetime, so one missed run does not
  break pulls.

## Troubleshooting

The names below use `prefix = "myapp"` and the default namespace `ecr-updater`.

```bash
# Schedule and recent runs
kubectl -n ecr-updater get cronjob myapp-ecr-credential-refresh
kubectl -n ecr-updater get jobs --sort-by=.metadata.creationTimestamp

# Logs of a run
kubectl -n ecr-updater logs job/<job-name>

# Run it now
kubectl -n ecr-updater create job --from=cronjob/myapp-ecr-credential-refresh manual-$(date +%s)

# Where the secret is, and when it was last written
kubectl get secrets -A --field-selector type=kubernetes.io/dockerconfigjson | grep ecr-registry-credentials
```

| Symptom | Cause |
|---|---|
| `ImagePullBackOff`, `no basic auth credentials` | The pod does not name the secret in `imagePullSecrets`, or the secret has not been written yet (check the bootstrap Job) |
| Job log: `Forbidden ... secrets` | With `rbac_scope = "namespace"`, the namespace is not in `target_namespaces` |
| Job log: `AccessDeniedException` from ECR | The repository is not in `ecr_repository_arns`, or the keys are wrong |
| The secret flips between two registries | Two updaters write the same `secret_name` in that namespace; give one a different name |

## Examples

- [Simple](./examples/simple/): the whole cluster, with defaults
- [Single namespace](./examples/single-namespace/): one application, least privilege
- [Complete](./examples/complete/): every option

## Contributing

Pull requests are welcome. Commits follow [Conventional Commits](https://www.conventionalcommits.org/):
`fix:` releases a patch, `feat:` a minor version.

## License

MIT. See [LICENSE](./LICENSE).

## Author

Created and maintained by [Kamran Biglari](https://github.com/KamranBiglari).
