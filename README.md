# DevSync GitOps

GitOps configuration for deploying DevSync to the existing Amazon EKS cluster.

## Repository boundaries

- `eks_project`: AWS networking, EKS cluster, platform add-ons, and RDS infrastructure.
- `devsync_ci_cd`: Helm charts, environment configuration, shared ingress, and Argo CD Applications.
- `DevSyncFrontend`, `TempSyncBackend1`, `ChatService`: application source, Dockerfiles, and CI pipelines.

This repository manages Kubernetes resources through Helm and Argo CD, including the DevSync namespace, gp3 StorageClass, application workloads, Redis, MongoDB, ingress, and Cluster Autoscaler. It does not create RDS, the EKS cluster, the EBS CSI Driver, or the AWS Load Balancer Controller. Local bootstrap scripts apply the application Secret and RDS CA ConfigMap without storing their contents in Git.

## Layout

```text
.
├── argocd/
│   ├── applications/
│   └── root/
├── charts/
│   ├── frontend/
│   ├── backend/
│   ├── chat/
│   ├── redis/
│   ├── mongodb/
│   └── platform/
├── environments/
│   └── dev/
├── platform/
│   └── ingress/
└── scripts/
    └── bootstrap-k8s-resources.sh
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

## Platform prerequisites

The `charts/platform` Helm chart is deployed by the `devsync-platform` Argo CD Application. It creates:

- Namespace `devsync`.
- StorageClass `gp3`, using the EBS CSI provisioner `ebs.csi.aws.com`, encrypted gp3 volumes, and `WaitForFirstConsumer` binding.

The EBS CSI Driver itself is an EKS add-on provisioned by Terraform; the StorageClass is the Kubernetes resource that tells it how to dynamically provision volumes.

Cluster Autoscaler is installed from the official Kubernetes autoscaler Helm repository into `kube-system`. Its chart is pinned to `9.60.1` and its image to `v1.37.0`, matching this EKS cluster's Kubernetes minor version. It uses the existing Pod Identity association and discovers the worker Auto Scaling Group through the tags Terraform applies. The service account name must remain `cluster-autoscaler` to match that association. Prometheus integration is disabled; AWS CloudWatch remains the project's monitoring solution.

## Existing cluster dependencies

Before syncing application workloads:

- Sync the `devsync-platform` Application first. It creates Namespace `devsync` and StorageClass `gp3`.
- Run the local bootstrap script to create Secret `devsync-secrets` and ConfigMap `rds-ca-bundle`.
- Secret `devsync-secrets` must contain required keys `DB_URL`, `REDIS_URL`, `JWT_SECRET`, `FRONTEND_URL`, `PUBLIC_FRONTEND_URL`, `MONGO_URI`, `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `ELASTIC_EMAIL_API_KEY`, and `ELASTIC_EMAIL_FROM`.
- If an integration is not configured, create its required Secret key with an empty value, as represented in the local `.env.example`; do not omit the key.
- ConfigMap `rds-ca-bundle` exists and contains key `global-bundle.pem`.
- The EBS CSI Driver add-on is installed by Terraform.
- AWS Load Balancer Controller is installed and its IngressClass is `alb`.
- Cluster Autoscaler is installed in `kube-system` and uses the existing EKS Pod Identity association.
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

The root Application at `argocd/root/devsync-root.yaml` discovers child Applications under `argocd/applications`. Each workload is a separate Argo CD Application and Helm release. Multi-source Applications load environment values from `environments/dev`. The platform prerequisites use wave `-4`, Cluster Autoscaler uses wave `-3`, Redis and MongoDB use wave `-2`, the frontend is wave `0`, backend wave `1`, chat wave `2`, and ingress wave `3`.

The sync-wave annotations order creation of child Application resources. They do not guarantee that one application's workloads are healthy before another starts. Wait for the platform Application to become Healthy before running the bootstrap script, and verify each Application's health in Argo CD.

## Validate locally

From the repository root:

```bash
helm lint charts/frontend
helm lint charts/backend
helm lint charts/chat
helm lint charts/redis
helm lint charts/mongodb
helm lint charts/platform

helm template frontend charts/frontend -n devsync -f environments/dev/frontend.yaml
helm template backend charts/backend -n devsync -f environments/dev/backend.yaml
helm template chat charts/chat -n devsync -f environments/dev/chat.yaml
helm template redis charts/redis -n devsync -f environments/dev/redis.yaml
helm template mongodb charts/mongodb -n devsync -f environments/dev/mongodb.yaml
helm template devsync-platform charts/platform -n argocd

helm repo add autoscaler https://kubernetes.github.io/autoscaler
helm repo update
helm pull autoscaler/cluster-autoscaler --version 9.60.1 --untar --untardir /tmp
helm lint /tmp/cluster-autoscaler/cluster-autoscaler -f environments/dev/cluster-autoscaler.yaml
```

Inspect the rendered manifests and verify the image tags and Secret/ConfigMap references before syncing.

## Bootstrap sequence

1. Confirm Terraform has provisioned the EKS cluster, EBS CSI Driver, Pod Identity association, and worker-node Auto Scaling Group tags.
2. Install Argo CD and connect the GitOps repository.
3. Apply `argocd/root/devsync-root.yaml`.
4. Wait until the `devsync-platform` Application is Healthy; it creates Namespace `devsync` and StorageClass `gp3`.
5. From the repository root, run `bash scripts/bootstrap-k8s-resources.sh /path/to/global-bundle.pem`. The script reads the local, untracked `.env`, validates required application keys, and applies only those keys to `devsync-secrets` plus the separate PEM file to `rds-ca-bundle`. It excludes unrelated local container credentials and does not print Secret values.
6. Before running the script, update `DB_URL`, `REDIS_URL`, and `MONGO_URI` in `.env` for the EKS environment; do not reuse Docker Compose hostnames or local database credentials.
7. Verify Cluster Autoscaler in `kube-system`, then verify Redis and MongoDB, including the MongoDB replica-set status.
8. Replace the application image `bootstrap` placeholders with published immutable ECR tags or digests, then verify each application workload.

The `.env` file and PEM certificate are excluded by `.gitignore`; never commit them. Do not create a ConfigMap from the entire `.env` file because it contains credentials. The RDS CA ConfigMap is created from the separate PEM bundle. The script copies only the application keys consumed by the charts, so local `POSTGRES_*` container credentials are not added to the Kubernetes Secret. Make sure `DB_URL` and `MONGO_URI` use EKS endpoints before running it.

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
