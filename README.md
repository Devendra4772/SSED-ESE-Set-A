# Online Bookstore on Kubernetes — SSED ESE Set A (AI316B) Submission

| | |
|---|---|
| **Name** | `<YOUR NAME>` |
| **University Roll No.** | `<YOUR ROLL NO>` |
| **Fork** | https://github.com/Devendra4772/SSED-ESE-Set-A |
| **Cluster** | kind (Kubernetes in Docker), single node `bookstore-control-plane` |
| **Images** | `devendra4772/bookstore-frontend:1.0.0`, `devendra4772/bookstore-backend:1.0.1` (Docker Hub) |

## Application and monitoring URLs

| What | URL | How it is exposed |
|---|---|---|
| Bookstore (frontend) | http://localhost:30081 | NodePort `30081` on Service `frontend` |
| Bookstore via Ingress | http://localhost:8080 | Ingress `bookstore-ingress` (ingress-nginx), host port 8080 |
| Book catalogue API | http://localhost:30081/api/books | nginx in the frontend proxies `/api` to Service `backend:3000` |
| Backend metrics | http://localhost:30081/metrics | same proxy |
| Prometheus | http://localhost:30090 | NodePort `30090` (namespace `monitoring`) |
| Grafana | http://localhost:30030 (admin / `Bookstore2026`) | NodePort `30030` (namespace `monitoring`) |
| Grafana dashboard | http://localhost:30030/d/online-bookstore/online-bookstore-monitoring | provisioned from `grafana/dashboards/` |

The host ports come from `kind-config.yaml` (`extraPortMappings`). On Minikube use `minikube service frontend -n bookstore --url` or `kubectl port-forward` instead.

## Repository layout

```
backend/            Node.js/Express API + Dockerfile (Prometheus metrics via prom-client)
frontend/           React (Vite) + multi-stage Dockerfile + nginx.conf (proxies /api to the backend)
k8s/                Q1 manifests: namespace, ConfigMap, Secret, PVC, PostgreSQL, backend, frontend, Ingress, HPA
prometheus/         Q2 prometheus.yml + Prometheus, RBAC and kube-state-metrics manifests (kustomize)
grafana/            Grafana Deployment, datasource, dashboard JSON export, alert rule (kustomize)
scripts/traffic.sh  traffic generator for the dashboard and the alert demo
kind-config.yaml    kind cluster with the host port mappings above
evidence/           command output captured from the running cluster
screenshots/        screenshots of the app, Prometheus and Grafana
docker-compose.yml  optional local run without Kubernetes
```

---

## Q1 — Containerization and Kubernetes deployment

### Part A — Docker

| Image | Dockerfile | Notes |
|---|---|---|
| `devendra4772/bookstore-backend:1.0.1` | `backend/Dockerfile` | `node:20-alpine`, production dependencies only (`npm install --omit=dev`), dependency layer cached before the source, runs as the non-root `node` user, `HEALTHCHECK` on `/health`. The DB connection string comes only from the `DATABASE_URL` environment variable. |
| `devendra4772/bookstore-frontend:1.0.0` | `frontend/Dockerfile` | Multi-stage: stage 1 `node:20-alpine` runs `vite build`; stage 2 `nginx:1.27-alpine` serves `dist/` (~74 MB). `nginx.conf` proxies `/api` and `/metrics` to the `backend` Service, so the browser only talks to one origin. |

Changes to the supplied source:

* `frontend/src/main.jsx` — API base URL is now empty by default (same origin) instead of `http://localhost:3000`, which cannot work from a browser outside the cluster. `VITE_API_URL` can still override it at build time.
* `backend/src/server.js`
  * `pool.on('error', …)`: without it, restarting the PostgreSQL Pod crashed both backend Pods (unhandled `error` event on an idle connection). Found while testing persistence; fixed in image `1.0.1`.
  * start-up retries the database connection (30 × 2 s) instead of exiting on the first failure.
  * `GET /api/simulate-error` (HTTP 500), enabled only when `ENABLE_TEST_ERRORS=true`, for the alert demonstration.

Build, tag and push:

```bash
docker build -t devendra4772/bookstore-backend:1.0.1  backend
docker build -t devendra4772/bookstore-frontend:1.0.0 frontend
docker login
docker push devendra4772/bookstore-backend:1.0.1
docker push devendra4772/bookstore-frontend:1.0.0
```

Registry links: https://hub.docker.com/r/devendra4772/bookstore-backend and https://hub.docker.com/r/devendra4772/bookstore-frontend

### Part B — Kubernetes

| Requirement | Where |
|---|---|
| Namespace `bookstore` | `k8s/00-namespace.yaml` |
| ConfigMap (DB host, port, name, app port) | `k8s/01-configmap.yaml` — `DB_HOST=postgres.bookstore.svc.cluster.local` |
| Secret (PostgreSQL user + password) | `k8s/02-secret.yaml` |
| PVC for PostgreSQL (1Gi, RWO, default StorageClass) | `k8s/03-database-pvc.yaml` |
| PostgreSQL Deployment + ClusterIP Service `postgres` | `k8s/04-database.yaml` — `Recreate` strategy, `pg_isready` probes, data on the PVC |
| Backend Deployment (2 replicas) + ClusterIP Service `backend` | `k8s/05-backend.yaml` |
| Frontend Deployment (2 replicas) + NodePort Service `frontend` | `k8s/06-frontend.yaml` |
| Ingress | `k8s/07-ingress.yaml` (class `nginx`) |
| Requests/limits | backend 100m/128Mi → 500m/256Mi, frontend 50m/64Mi → 200m/128Mi, postgres 100m/256Mi → 500m/512Mi |
| Liveness + readiness on `/health` | backend readiness every 10 s, liveness every 20 s |
| Service DNS backend → DB | `DATABASE_URL=postgresql://$(POSTGRES_USER):$(POSTGRES_PASSWORD)@$(DB_HOST):$(DB_PORT)/$(DB_NAME)` built from the ConfigMap and Secret; an init container waits until `postgres.bookstore.svc.cluster.local:5432` accepts connections |
| (extra) HPA for the backend | `k8s/08-hpa.yaml` — needs metrics-server |

### Deploy (kind)

```bash
kind create cluster --name bookstore --config kind-config.yaml

# Use the pushed images, or load locally built ones into kind:
kind load docker-image devendra4772/bookstore-backend:1.0.1 devendra4772/bookstore-frontend:1.0.0 --name bookstore

# Optional, for the Ingress URL: ingress-nginx for kind
kubectl apply -f https://kind.sigs.k8s.io/examples/ingress/deploy-ingress-nginx.yaml
kubectl wait -n ingress-nginx --for=condition=ready pod -l app.kubernetes.io/component=controller --timeout=180s

kubectl apply -f k8s/
kubectl -n bookstore rollout status deploy/backend
```

### Verification

```bash
kubectl get pods -n bookstore
kubectl get svc -n bookstore
kubectl get pvc -n bookstore
curl http://localhost:30081/api/books
curl -X POST -H "Content-Type: application/json" -d '{"bookIds":[1]}' http://localhost:30081/api/orders
```

Results from the running cluster are in `evidence/q1-kubectl-output.txt` and `evidence/q1-app-test.txt`:

* 5 Pods `Running` and `1/1 Ready` (2 frontend, 2 backend, 1 postgres); Services `backend` and `postgres` are ClusterIP, `frontend` is NodePort `80:30081`; `postgres-pvc` is `Bound` (1Gi, `standard`).
* `GET /api/books` returns the catalogue; `POST /api/orders` returns `201` and `{"message":"Demo order accepted", …}`. In the browser, **Place demo order** shows the same message.
* Persistence: a book added through `POST /api/books` was still listed after the PostgreSQL Pod was deleted and recreated twice.

---

## Q2 — Monitoring, dashboarding and alerting

### Deploy

```bash
kubectl apply -k prometheus/   # namespace monitoring, Prometheus, RBAC, kube-state-metrics
kubectl apply -k grafana/      # Grafana with datasource, dashboard and alert rule provisioned
```

Both are kustomizations: `prometheus/prometheus.yml`, the dashboard JSON and the alert-rule file are turned into ConfigMaps, so the files in this repository are exactly what runs.

### Part A — Metrics and Prometheus

* The backend already uses `prom-client`: `collectDefaultMetrics()` (process CPU, memory, event loop, GC) and the counter `http_requests_total{method, route, status_code}` incremented for every response. Sample: `evidence/q2-metrics-endpoint.txt`.
* `prometheus/prometheus.yml` scrape jobs:
  * `bookstore-backend` — Kubernetes service discovery (`role: endpoints`, namespace `bookstore`), keeps Service `backend`, port `http`, so **each backend Pod** is a target, labelled with `namespace`, `pod` and `service`.
  * `kubernetes-cadvisor` — container CPU/memory from the kubelet through the API server proxy (gives `container_cpu_usage_seconds_total`).
  * `kube-state-metrics` — Pod readiness and Deployment replicas.
  * `prometheus` — itself.
* Prometheus → Status → Targets: all 5 targets **UP** (`evidence/q2-prometheus-targets-and-queries.txt`).

### PromQL queries

| # | Query | Meaning | Result in our run |
|---|---|---|---|
| 1 | `sum(rate(http_requests_total[5m]))` | Requests per second handled by all backend Pods, averaged over the last 5 minutes. `rate` turns the ever-growing counter into a per-second rate and copes with counter resets when a Pod restarts; `sum` adds up all Pods/routes/codes. | ≈ 2.6 req/s during the traffic test |
| 2 | `sum by (status_code) (http_requests_total)` | Total requests since the Pods started, split by HTTP status code — shows the mix of successes (200/201) and failures (500). | 200 → 58, 201 → 39, 500 → 88 |
| 3 | `sum(rate(container_cpu_usage_seconds_total{namespace="bookstore", container!="", container!="POD"}[5m]))` | CPU cores used by all containers in `bookstore`. `container!=""` drops the Pod-level aggregate series and `container!="POD"` drops the pause container, so nothing is counted twice. | ≈ 0.03 cores |

### Part B — Grafana dashboard "Online Bookstore Monitoring"

Datasource `Prometheus` (uid `prometheus`) and the dashboard are provisioned automatically. Export: `grafana/dashboards/online-bookstore-monitoring.json`.

| Panel | Visualisation | Query |
|---|---|---|
| Backend Pods Ready | Stat (ready vs desired) | `sum(kube_pod_status_ready{namespace="bookstore", pod=~"backend-.*", condition="true"})`, `sum(kube_deployment_spec_replicas{namespace="bookstore", deployment="backend"})` |
| Backend Scrape Targets UP | Stat | `sum(up{job="bookstore-backend"})` |
| Current Request Rate | Stat + sparkline | Query 1 |
| API 5xx Error Rate (now) | Stat, red above 5% | alert expression A |
| HTTP Request Rate | Time series | Query 1 |
| HTTP Requests by Status Code | Bar gauge (2xx green, 4xx orange, 5xx red) | Query 2 |
| Backend CPU Usage (per Pod) | Time series | `sum by (pod) (rate(container_cpu_usage_seconds_total{namespace="bookstore", container="backend"}[5m]))` |
| Bookstore Namespace CPU Usage | Time series | Query 3 |
| API 5xx Error Rate (%) | Time series with a 5% threshold line | alert expression A |
| Bookstore Pod Readiness | Time series (step) | `sum by (pod) (kube_pod_status_ready{namespace="bookstore", condition="true"})` |

### Part C — Alert rule

File: `grafana/provisioning/alert-rules.yaml` (folder *Online Bookstore*, group `bookstore-backend-errors`).

* **Name:** `Bookstore API - HTTP 5xx error rate above 5%`
* **Evaluation interval:** 30 s, **pending period (`for`):** 2 m → it fires only when the condition holds for 2 consecutive minutes.
* **A — error rate (%):**
  ```promql
  (
    (sum(rate(http_requests_total{job="bookstore-backend", route=~"/api/.*", status_code=~"5.."}[5m])) or vector(0))
    /
    clamp_min(sum(rate(http_requests_total{job="bookstore-backend", route=~"/api/.*"}[5m])), 0.001)
  ) * 100
  ```
* **B — traffic:** `sum(rate(http_requests_total{job="bookstore-backend", route=~"/api/.*"}[5m]))`
* **C — condition:** `($A > 5) && ($B > 0.1)`

**Avoiding false alerts with no traffic:** only `/api/*` requests are counted, because the kubelet probes (`/health`) and Prometheus scrapes (`/metrics`) always succeed and would hide a real error rate. The rule fires only while the API serves more than 0.1 req/s (B), so one failed request on an idle system cannot reach 100% and page anyone. `clamp_min` avoids dividing by zero, `or vector(0)` gives 0% when there are no 5xx series yet, and `noDataState: OK` keeps the rule quiet with no data.

**Demonstration:** `ENABLE_TEST_ERRORS=true` enables `GET /api/simulate-error`. Running

```bash
BASE=http://localhost:30081 ./scripts/traffic.sh errors
```

sends normal requests plus about 50% of `/api` requests to that endpoint. Observed: the rule went **Pending at 05:26:10 UTC** and **Firing at 05:28:10 UTC** (exactly the 2-minute pending period) with an error rate of ≈ 50% (`evidence/q2-alert-rule.txt`). With `./scripts/traffic.sh normal` it returns to Normal once the 5-minute window has no errors.

### Part D — Evidence

| Evidence | File |
|---|---|
| kubectl output (pods, svc, pvc, …) | `evidence/q1-kubectl-output.txt` |
| Book list + demo order + persistence | `evidence/q1-app-test.txt` |
| `/metrics` output | `evidence/q2-metrics-endpoint.txt` |
| Targets UP + 3 PromQL results | `evidence/q2-prometheus-targets-and-queries.txt` |
| Alert rule + state | `evidence/q2-alert-rule.txt` |
| Screenshots | `screenshots/` |

### Clean up

```bash
kind delete cluster --name bookstore
```

---
---

# SET A — ESE Question Paper SSED (AI316B)

## Task: Deployment of Fullstack Applications in Kubernetes

| Particular | Details |
|---|---|
| Task | Deployment and Monitoring of an Online Bookstore |
| Duration | 3 Hours |
| Maximum Marks | 100 |
| Questions | 2 (50 marks each) |

## General Instructions

1. Attempt both questions. Both questions are based on the **same Online Bookstore application** supplied in the Set A starter project.
2. Use Minikube, Kind, or any available Kubernetes cluster.
3. Build and push application images to Docker Hub or another accessible container registry.
4. Use standard Kubernetes resources and YAML manifests. Do not use cloud-provider-specific services.
5. Use Ingress where available; otherwise use NodePort or `kubectl port-forward`.
6. Use the supplied React frontend, Node.js/Express backend, and PostgreSQL database as the application baseline.
7. You may modify the supplied source code and configuration to complete the tasks.
8. Submit source code, Dockerfiles, Kubernetes manifests, Prometheus configuration, Grafana dashboard export, screenshots, and a README containing URLs.
9. **Fork the Repository:** Before cloning the starter project, students must fork the official Set A repository into their own GitHub account.

10. **Clone Your Fork:** Clone the forked repository to your local system. Do not directly clone the instructor's original repository.

11. **Work on Your Fork:** Complete all tasks, including Dockerfiles, Kubernetes manifests, Prometheus configuration, Grafana dashboard exports, and documentation, within your forked repository.

12. **Commit and Push:** Commit your changes regularly with meaningful commit messages and push them to your forked GitHub repository.

13. **Create a Pull Request:** Once all tasks are completed, create a Pull Request (PR) from your forked repository to the original instructor repository.

14. **PR Documentation:** Include your name, university roll number, deployment details, application URL, and a summary of completed tasks in the Pull Request description.

15. **Final Submission:** Submit the following on Moodle:
    - GitHub repository URL (forked repository).
    - Pull Request URL.
    - Completed project source code and configuration files.
    - Screenshots and evidence of successful deployment and monitoring.
    - README.md containing setup instructions, application URLs, and verification steps.

**Important:** Submission through a GitHub Pull Request is mandatory. Submissions without a valid Pull Request will be considered incomplete.

---

# Q1. Containerization and Kubernetes Deployment of the Online Bookstore (50 Marks)

## Scenario

A university wants to deploy an Online Bookstore where students can browse books, view book details, and place demo orders.

The supplied starter application contains:

- **Frontend:** React with Vite.
- **Backend:** Node.js/Express REST API.
- **Database:** PostgreSQL.
- **API endpoints:** `/api/books`, `/api/orders`, `/health`, and `/metrics`.

Your task is to containerize the application and deploy it on Kubernetes.

### Part A — Docker Containerization (10 Marks)

1. Review the supplied frontend and backend source code.
2. Create or optimize Dockerfiles for the React frontend and Node.js backend.
3. Use a multi-stage build for the frontend and an appropriately optimized backend image.
4. Build and tag both images.
5. Push both images to Docker Hub or another accessible registry.
6. Ensure the backend receives its PostgreSQL connection string through environment variables.

### Part B — Kubernetes Deployment (30 Marks)

Create and apply Kubernetes manifests to deploy the application.

1. Create a Namespace named `bookstore`.
2. Create Deployments for frontend, backend, and PostgreSQL.
3. Create ClusterIP Services for backend and PostgreSQL.
4. Expose the frontend using Ingress or NodePort.
5. Create a ConfigMap for non-sensitive configuration such as database host, database name, and application port.
6. Create a Secret for PostgreSQL username and password.
7. Create a PVC for PostgreSQL data persistence.
8. Configure CPU and memory requests and limits for frontend and backend.
9. Configure liveness and readiness probes for the backend using `/health`.
10. Configure the application to use Kubernetes Service DNS for backend-to-database communication.
11. Verify that the frontend can retrieve the book catalogue and submit a demo order through the backend.

### Verification

- `kubectl get pods -n bookstore` shows the application Pods Running/Ready.
- `kubectl get svc -n bookstore` shows the expected Services.
- `kubectl get pvc -n bookstore` shows the database PVC Bound, where dynamic provisioning is available.
- The frontend is accessible through the configured URL or port-forward.
- The book catalogue loads and a demo order request returns a successful response.

### Q1 Deliverables

- Frontend and backend Dockerfiles.
- Docker image names and registry links.
- Namespace, Deployment, Service, ConfigMap, Secret, PVC, and Ingress/NodePort manifests.
- Screenshots or command output showing successful deployment.
- Application URL and test evidence for listing books and placing a demo order.

### Q1 Marking Scheme

| Component | Marks |
|---|---:|
| Frontend and backend Dockerfiles/builds | 6 |
| Image tagging and registry push | 4 |
| Namespace, Deployments and Services | 10 |
| ConfigMap and Secret | 4 |
| PostgreSQL PVC and persistence configuration | 4 |
| Ingress/NodePort and application connectivity | 4 |
| Resource requests/limits and health probes | 4 |
| Demonstration and deployment evidence | 4 |
| Documentation and submission quality | 4 |
| **Total** | **50** |

---

# Q2. Monitoring, Dashboarding and Alerting for the Online Bookstore (50 Marks)

## Scenario

The Online Bookstore has been deployed successfully. The university now wants to monitor application traffic, HTTP errors, and backend resource usage so that operational problems can be identified quickly.

Continue working with the **same Online Bookstore deployment from Q1**. Do not create a different application.

### Part A — Application Metrics and Prometheus (20 Marks)

1. Verify that the backend exposes Prometheus-compatible metrics at `/metrics`.
2. If required, instrument the backend using a Prometheus client library.
3. Ensure that the metrics include HTTP request counts and process/container metrics where available.
4. Configure Prometheus to scrape the backend Service in the `bookstore` Namespace.
5. Verify that the backend scrape target is `UP`.
6. Execute and explain these PromQL queries. Adjust label names only when your instrumentation uses different names.

**Query 1 — HTTP request rate**
```promql
sum(rate(http_requests_total[5m]))
```

**Query 2 — HTTP requests grouped by status code**
```promql
sum by (status_code) (http_requests_total)
```

**Query 3 — CPU usage for containers in the bookstore namespace**
```promql
sum(rate(container_cpu_usage_seconds_total{namespace="bookstore", container!="", container!="POD"}[5m]))
```

### Part B — Grafana Dashboard (15 Marks)

Connect Grafana to Prometheus and create a dashboard named **Online Bookstore Monitoring**.

Include the following panels:

1. HTTP request rate over time.
2. HTTP requests grouped by status code.
3. Backend CPU usage.
4. Backend Pod availability or readiness, if kube-state-metrics is available.

For each panel, provide a meaningful title, correct query, and suitable visualization.

### Part C — Alerting (10 Marks)

Create one Grafana alert rule:

- Alert condition: HTTP 5xx error rate exceeds 5% for 2 consecutive minutes.
- Use a minimum-traffic condition or explain how you avoid false alerts when no requests are being served.
- Configure an alert evaluation interval and a meaningful rule name.
- Demonstrate the alert rule using a controlled test condition or simulated metric if necessary. External email delivery is not required.

An example error-rate expression, if the relevant metric labels are available:

```promql
(
  sum(rate(http_requests_total{status_code=~"5.."}[5m]))
  /
  clamp_min(sum(rate(http_requests_total[5m])), 0.001)
) * 100
```

### Part D — Verification and Documentation (5 Marks)

1. Demonstrate the Prometheus target status.
2. Demonstrate all dashboard panels with collected data.
3. Show the configured alert rule and its evaluation status.
4. Submit the Prometheus configuration, Grafana dashboard JSON export, screenshots, and PromQL queries.

### Q2 Deliverables

- Backend metrics endpoint evidence.
- Prometheus scrape configuration.
- Three PromQL queries and their output screenshots.
- Grafana dashboard JSON export.
- Dashboard screenshots showing the required panels.
- Alert rule configuration and screenshot.
- Short README explaining how to reproduce the monitoring setup.

**Expected Outcome:** The deployed Online Bookstore is monitored through Prometheus, visualized in Grafana, and protected by an alert rule for elevated HTTP 5xx errors.

### Q2 Marking Scheme

| Component | Marks |
|---|---:|
| Backend metrics endpoint and instrumentation | 6 |
| Prometheus scrape configuration and target verification | 6 |
| Three PromQL queries and interpretation | 8 |
| Grafana data source and dashboard panels | 15 |
| Alert rule configuration and demonstration | 10 |
| Documentation and evidence | 5 |
| **Total** | **50** |

---

Best of Luck
