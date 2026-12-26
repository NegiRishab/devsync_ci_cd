# DevSync GitOps

GitOps configuration for deploying DevSync to the existing Amazon EKS cluster.

## Repository boundaries

- `eks_project`: AWS networking, EKS cluster, platform add-ons, and RDS infrastructure.
- `devsync_ci_cd`: Helm charts, environment configuration, shared ingress, and Argo CD Applications.
- `DevSyncFrontend`, `TempSyncBackend1`, `ChatService`: application source, Dockerfiles, and CI pipelines.

This repository deploys MongoDB and Redis inside the existing EKS cluster. It does not create RDS, the EKS cluster, the AWS Load Balancer Controller, or application Secrets.

## Layout

```text
.
├── argocd/
│   ├── applications/
│   └── root/
├── charts/
│   ├── frontend/
│   ├── backend/
│   └── chat/
├── environments/
│   └── dev/
└── platform/
    └── ingress/
```

## Workload design

### Frontend

The React frontend is served by `nginxinc/nginx-unprivileged` on port 8080. Its Nginx configuration is baked into the image:

- `/api/` is proxied to `http://backend:5000/`.
- `/chat/` is proxied to `http://chat:4000/`.
- `/healthz` returns HTTP 200.

The Compose variables `VITE_API_URL` and `VITE_CHAT_URL` are build arguments consumed by Vite while building the static frontend. They are not runtime container environment variables, so the frontend Deployment does not inject them. The image build defaults are `/api` and `/chat`; changing them requires rebuilding the frontend image. The Helm chart creates the Deployment and ClusterIP Service, while the ALB Ingress is managed separately.

For that reason, the Helm releases preserve the Kubernetes Service DNS names `frontend`, `backend`, and `chat`.

### Backend

The backend image runs the compiled Node/NestJS application on port 5000. The chart supplies:

- Required Secret-backed settings from the existing `devsync-secrets` Secret: `DB_URL`, `REDIS_URL`, `JWT_SECRET`, `FRONTEND_URL`, `PUBLIC_FRONTEND_URL`, `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `ELASTIC_EMAIL_API_KEY`, and `ELASTIC_EMAIL_FROM`. All are required keys; the backend Pod will not start if any key is missing. If an integration is not configured, provide the empty value expected by the application rather than omitting the key.
- Runtime settings: `NODE_ENV=production`, `PORT=5000`, `JWT_EXPIRES_IN_HOURS=24`, and `JWT_REFRESH_EXPIRES_IN_DAYS=7`.
- Internal service address: `CHAT_SERVICE_URL=http://chat:4000`.

All Secret key names are configured together under `existingResources` in the backend chart values. There is no separate optional or integration-key list.

The chart also creates an HPA and a migration Job. The migration image is built from the backend Dockerfile's `migrate` target and published to `devsync-migration`. Argo CD runs it as a PreSync hook before backend synchronization. The migration receives `DB_URL`, `DB_LOGGING=false`, and the RDS CA bundle. The backend and migration containers use the existing `rds-ca-bundle` ConfigMap.

Migrations must be retry-safe and backward-compatible with the currently running application version. A PreSync migration failure blocks the backend sync.

### Chat

The chat image runs Node on port 4000. The chart supplies:

- `MONGO_URI`, `REDIS_URL`, `JWT_SECRET`, and `FRONTEND_URL` from the existing `devsync-secrets` Secret.
- `NODE_ENV=production` and `PORT=4000`.
- `MAIN_SERVICE_URL=http://backend:5000` for calls to the backend.

MongoDB and Redis are deployed by their own StatefulSet Helm charts and are not installed by the chat chart.

## Existing cluster dependencies

Before syncing the Applications, confirm that:

- Namespace `devsync` already exists.
- Secret `devsync-secrets` exists in `devsync` and contains required keys `DB_URL`, `REDIS_URL`, `JWT_SECRET`, `FRONTEND_URL`, `PUBLIC_FRONTEND_URL`, `MONGO_URI`, `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `ELASTIC_EMAIL_API_KEY`, and `ELASTIC_EMAIL_FROM`.
- If an integration is not configured, create its required Secret key with an empty value, as represented in the local `.env.example`; do not omit the key.
- ConfigMap `rds-ca-bundle` exists and contains key `global-bundle.pem`.
- AWS Load Balancer Controller is installed and its IngressClass is `alb`.
- Redis and MongoDB Helm Applications have synchronized successfully and their StatefulSets are healthy.

No credentials are stored in this repository. Do not copy local development defaults such as `devsync` passwords or `local-dev-only-change-me` into the EKS Secret.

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

The root Application at `argocd/root/devsync-root.yaml` discovers child Applications under `argocd/applications`. Each workload is a separate Argo CD Application and Helm release. Multi-source Applications load environment values from `environments/dev`. Redis and MongoDB use sync wave `-2`, before application workloads; the frontend is wave `0`, backend wave `1`, chat wave `2`, and ingress wave `3`.

The sync-wave annotations order creation of child Application resources. They do not guarantee that one application's workloads are healthy before another starts; verify each Application's health in Argo CD.

## Validate locally

From the repository root:

```bash
helm lint charts/frontend
helm lint charts/backend
helm lint charts/chat
helm lint charts/redis
helm lint charts/mongodb

helm template frontend charts/frontend -n devsync -f environments/dev/frontend.yaml
helm template backend charts/backend -n devsync -f environments/dev/backend.yaml
helm template chat charts/chat -n devsync -f environments/dev/chat.yaml
helm template redis charts/redis -n devsync -f environments/dev/redis.yaml
helm template mongodb charts/mongodb -n devsync -f environments/dev/mongodb.yaml
```

Inspect the rendered manifests and verify the image tags and Secret/ConfigMap references before syncing.

## Bootstrap sequence

1. Validate all five Helm charts and rendered manifests.
2. Replace image tag placeholders with published ECR tags.
3. Confirm the existing namespace, Secrets, RDS CA ConfigMap, and shared data services.
4. Install Argo CD into the existing EKS cluster.
5. Apply `argocd/root/devsync-root.yaml`.
6. Verify Redis and MongoDB first, including the MongoDB replica-set status.
7. Verify each application workload before enabling a production environment.

Applying these files to Git does not install Argo CD or change the running cluster. The initial environment is `dev`; production values and promotion policy should be introduced only after the baseline deployment is verified.


## Redis and MongoDB data services

Redis and MongoDB are managed as separate Argo CD Applications in the `devsync` namespace.

### Redis

- One-replica StatefulSet, service name `redis`.
- Redis 7.4.2 with append-only-file persistence enabled.
- A 2Gi EBS-backed PVC using the `gp3` StorageClass.
- Internal connection string: `redis://redis.devsync.svc.cluster.local:6379`.

### MongoDB

- Three-member MongoDB 7.0.16 replica set named `rs0`.
- StatefulSet pod identities `mongodb-0`, `mongodb-1`, and `mongodb-2`.
- Headless Service provides stable per-pod DNS identities.
- Each member receives its own 5Gi EBS-backed PVC using `gp3`.
- An Argo CD PostSync Job waits for all three members, initiates the replica set idempotently, and verifies one PRIMARY plus two SECONDARY members.
- Application connection string for the existing `devsync_chat` database:

```env
MONGO_URI=mongodb://mongodb-0.mongodb-headless.devsync.svc.cluster.local:27017,mongodb-1.mongodb-headless.devsync.svc.cluster.local:27017,mongodb-2.mongodb-headless.devsync.svc.cluster.local:27017/devsync_chat?replicaSet=rs0
REDIS_URL=redis://redis.devsync.svc.cluster.local:6379
```

The current application configuration has no MongoDB or Redis authentication, so these charts preserve that connection model for the initial deployment. The Services are ClusterIP-only and are not exposed through the public Ingress. MongoDB replica members are required to schedule on separate worker nodes. Before production use, enable database authentication and restrict network access with Kubernetes NetworkPolicies; that requires provisioning credentials and updating the application Secret accordingly.

PersistentVolumeClaims are retained when the StatefulSets are scaled down or deleted. Deleting a Helm release does not automatically delete the underlying database volumes.
