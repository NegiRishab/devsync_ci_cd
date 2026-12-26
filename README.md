# DevSync GitOps

GitOps configuration for deploying DevSync to the existing Amazon EKS cluster.

## Repository boundaries

- `eks_project`: AWS infrastructure, EKS cluster, cluster add-ons, and shared data services.
- `devsync_ci_cd`: Helm charts, environment configuration, shared ingress, and Argo CD Applications.
- `DevSyncFrontend`, `TempSyncBackend1`, `ChatService`: application source, Dockerfiles, and CI pipelines.

This repository does not create RDS, MongoDB, Redis, EKS, the AWS Load Balancer Controller, or application secrets.

## Layout

```text
.
├── argocd/
│   ├── applications/
│   │   ├── devsync-frontend.yaml
│   │   ├── devsync-backend.yaml
│   │   ├── devsync-chat.yaml
│   │   └── devsync-ingress.yaml
│   └── root/
│       └── devsync-root.yaml
├── charts/
│   ├── frontend/
│   ├── backend/
│   └── chat/
├── environments/
│   └── dev/
│       ├── frontend.yaml
│       ├── backend.yaml
│       └── chat.yaml
└── platform/
    └── ingress/
        └── ingress.yaml
```

## Workload design

### Frontend

The React frontend is served by `nginxinc/nginx-unprivileged` on port 8080. Its Nginx configuration is baked into the image:

- `/api/` is proxied to `http://backend:5000/`.
- `/chat/` is proxied to `http://chat:4000/`.
- `/healthz` returns HTTP 200.

For that reason, the Helm releases preserve the Kubernetes Service DNS names `frontend`, `backend`, and `chat`. The frontend chart creates its Deployment and ClusterIP Service; the ALB Ingress is managed separately.

### Backend

The backend image runs the compiled Node/NestJS application on port 5000. The backend chart creates its Deployment, ClusterIP Service, HPA, and a migration Job.

The migration image is built from the backend Dockerfile's `migrate` target and published to `devsync-migration`. Argo CD runs it as a PreSync hook when the backend Application is synchronized. The backend and migration containers use the existing `devsync-secrets` keys `DB_URL` and `REDIS_URL` (the migration only needs `DB_URL`), plus the RDS CA bundle from ConfigMap `rds-ca-bundle`. The backend also receives `JWT_SECRET`, `FRONTEND_URL`, and `PUBLIC_FRONTEND_URL`.

Migrations must be retry-safe and backward-compatible with the currently running application version. A PreSync migration failure blocks the backend sync.

### Chat

The chat image runs Node on port 4000. It consumes `MONGO_URI`, `JWT_SECRET`, and `FRONTEND_URL` from the existing `devsync-secrets` Secret. MongoDB and Redis remain separately managed dependencies; this chart does not install them.

## Existing cluster dependencies

Before syncing the Applications, confirm that:

- Namespace `devsync` already exists.
- Secret `devsync-secrets` exists in `devsync` and contains the keys required by the backend and chat charts.
- ConfigMap `rds-ca-bundle` exists and contains key `global-bundle.pem`.
- AWS Load Balancer Controller is installed and its IngressClass is `alb`.
- Existing MongoDB and Redis services are healthy and reachable.

No credentials are stored in this repository.

## Image promotion

All images use the ECR registry `307305050219.dkr.ecr.ap-southeast-2.amazonaws.com`.

| Workload | ECR repository |
|---|---|
| Frontend | `devsync-frontend` |
| Backend | `devsync-backend` |
| Chat | `devsync-chat` |
| Migration | `devsync-migration` |

The environment values support immutable CI-generated tags and image digests. The current `bootstrap` values are placeholders, not verified ECR image references. Replace them with published image tags (or digests) before enabling synchronization. Never use `latest`.

The CI workflows currently publish images. Updating this GitOps repository from CI is a separate integration step and requires a narrowly scoped GitHub credential or GitHub App installation. Do not add long-lived AWS access keys; ECR authentication remains OIDC-based in the application repositories.

## Argo CD structure

The root Application at `argocd/root/devsync-root.yaml` discovers child Applications under `argocd/applications`. Each workload is a separate Argo CD Application and Helm release. Multi-source Applications load environment values from `environments/dev`.

The sync-wave annotations order creation of child Application resources. They do not guarantee that one application's workloads are healthy before another starts; verify each Application's health in Argo CD.

## Validate locally

From the repository root:

```bash
helm lint charts/frontend
helm lint charts/backend
helm lint charts/chat

helm template frontend charts/frontend -n devsync -f environments/dev/frontend.yaml
helm template backend charts/backend -n devsync -f environments/dev/backend.yaml
helm template chat charts/chat -n devsync -f environments/dev/chat.yaml
```

Inspect the rendered manifests and verify the image tags and Secret/ConfigMap references before syncing.

## Bootstrap sequence

1. Validate all three Helm charts and rendered manifests.
2. Replace image tag placeholders with published ECR tags.
3. Confirm the existing namespace, Secrets, RDS CA ConfigMap, and shared data services.
4. Install Argo CD into the existing EKS cluster.
5. Apply `argocd/root/devsync-root.yaml`.
6. Verify each child Application and workload before enabling a production environment.

Applying these files to Git does not install Argo CD or change the running cluster. The initial environment is `dev`; production values and promotion policy should be introduced only after the baseline deployment is verified.
