# DevSync GitOps

This repository contains the Helm chart and Argo CD configuration used to deploy DevSync to the existing Amazon EKS cluster.

## Repository responsibilities

- `eks_project`: Terraform infrastructure and existing cluster-level Kubernetes components.
- `devsync_ci_cd`: Helm chart, environment values, and Argo CD application definitions.
- `devsync-frontend`, `devsync-backend`, and `devsync-chat`: application source code and CI workflows.

## Layout

```text
.
├── argocd/
│   └── applications/
│       └── devsync.yaml
├── charts/
│   └── devsync/
│       ├── Chart.yaml
│       ├── values.yaml
│       ├── values-dev.yaml
│       └── templates/
│           ├── _helpers.tpl
│           ├── configmap.yaml
│           ├── deployments.yaml
│           ├── services.yaml
│           ├── hpa.yaml
│           ├── ingress.yaml
│           └── migration-job.yaml
└── README.md
```

## Resources managed by the chart

- Frontend, backend, and chat Deployments and ClusterIP Services
- Application ConfigMap
- AWS Load Balancer Controller Ingress
- CPU-based Horizontal Pod Autoscalers
- Database migration Job as an Argo CD PreSync hook

The chart expects the existing `devsync-secrets` Secret and `rds-ca-bundle` ConfigMap in the `devsync` namespace. It does not create or store credentials. Database infrastructure and data services remain outside this application chart.

## ECR images

Images are pulled from the ECR registry in `ap-southeast-2`:

- `devsync-frontend`
- `devsync-backend`
- `devsync-chat`
- `devsync-migration`

Each application has its own immutable image tag in `charts/devsync/values-dev.yaml`. The frontend and chat CI workflows update their respective tags. The backend CI workflow builds both the backend and migration images and updates both tags to the same commit-SHA value.

The initial `bootstrap` tags are placeholders. Do not sync this Application until CI has published the required images and the values file contains real image tags.

## Migration behavior

Argo CD runs the migration Job in the PreSync phase before applying the application workload changes. A failed migration blocks the sync. The Job uses the existing `DB_URL` Secret key and RDS CA bundle. Migration scripts must be retry-safe and backward-compatible with the currently running application version, especially when introducing canary or blue-green releases.

## Initial validation

From the repository root:

```bash
helm lint charts/devsync -f charts/devsync/values-dev.yaml
helm template devsync charts/devsync -n devsync -f charts/devsync/values-dev.yaml
```

Review the rendered manifests before installing Argo CD or syncing the Application.

## Deployment sequence

1. Validate the Helm chart.
2. Configure CI workflows to publish images to ECR and update the matching image tags in this repository.
3. Install Argo CD into the existing EKS cluster.
4. Apply `argocd/applications/devsync.yaml` after all required image tags are available.
5. Add Argo Rollouts for canary and blue-green releases after the baseline GitOps deployment is healthy.

Argo CD installation and Kubernetes changes are separate operational steps; committing files here does not install software or modify the cluster.
