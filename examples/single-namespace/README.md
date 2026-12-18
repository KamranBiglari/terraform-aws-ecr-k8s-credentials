# Single namespace example

One application with least privilege:

- the updater runs in the application's namespace (`create_namespace = false`);
- `rbac_scope = "namespace"`: a Role that can read and update only `myapp-ecr` there (and create
  it the first time), instead of a ClusterRole over every secret in the cluster;
- `ecr_repository_arns`: the IAM user can pull only from the application's repository;
- `bootstrap_job_wait_for_completion = true`: the secret exists before the Deployment needs it.

```bash
terraform init
terraform apply
```
