# Meridian Commerce: 3-Tier App on AWS EKS

An open-source e-commerce application deployed end to end on AWS with Terraform, Kubernetes (Amazon EKS), Helm, GitHub Actions and Prometheus/Grafana monitoring.

> **Credit:** The application source (Spring Boot + React + MySQL) is **[Organica](https://github.com/vivekkakadiya/Organica)** by Vivek Kakadiya. This repository is a fork.
> **My work in this repo** is everything around the app: containerization, CI/CD, Terraform infrastructure, Helm charts, secrets handling and monitoring.

## About the application

Organica is a full-stack e-commerce web application. The backend is a Spring Boot REST API that manages users, products and the shopping cart, and secures access with JWT authentication using Spring Security. The frontend is a React single-page app.

**Features**
- User sign-up and login with JWT authentication and authorization
- Product browsing and search
- Shopping cart management
- Order placement and tracking
- Razorpay payment integration (test keys only in this deployment)

**Tech stack of the application**

| Tier | Technology |
|------|------------|
| Frontend | React.js, served by Nginx |
| Backend | Spring Boot (Java 17), Spring Security, JWT |
| Database | MySQL (Amazon RDS in AWS, MySQL container locally) |

## What I added to the original project

| Area | What was built |
|------|----------------|
| Containers | Multi-stage Dockerfiles for backend (Maven, JRE 17, non-root user) and frontend (Node build, Nginx), plus a local `docker-compose.yml` |
| CI/CD | GitHub Actions: Docker build, **Trivy** scan (pipeline fails on HIGH/CRITICAL), SHA-tagged push to **Amazon ECR** using **OIDC** (no stored AWS keys), then Helm deploy to EKS |
| Infrastructure | **Terraform**: VPC, public/private subnets across 2 AZs, IGW, NAT, EKS cluster and node group, RDS MySQL in private subnets, IAM, EKS Pod Identity |
| Kubernetes | **Helm chart** with ALB ingress, HPA, PodDisruptionBudgets, ServiceMonitor and PrometheusRule alerts |
| Secrets | RDS master password lives in **AWS Secrets Manager** and is mounted into the backend pod with the Secrets Store CSI driver and Pod Identity. No password in Git. |
| Monitoring | kube-prometheus-stack (**Prometheus, Grafana, Alertmanager**) with 5 backend alerts and email notifications |

## Architecture

```mermaid
flowchart LR
    U[User] --> ALB[AWS ALB<br/>Ingress]

    subgraph VPC["AWS VPC 10.0.0.0/16 (ap-south-1, 2 AZs)"]
        subgraph PUB["Public subnets"]
            ALB
            NAT[NAT Gateway]
        end
        subgraph PRIV["Private subnets"]
            subgraph EKS["Amazon EKS"]
                FE["Frontend<br/>React + Nginx"]
                BE["Backend<br/>Spring Boot"]
                MON["Prometheus / Grafana / Alertmanager"]
            end
            RDS[("RDS MySQL<br/>private, encrypted")]
        end
    end

    ALB -- "/" --> FE
    ALB -- "/api" --> BE
    BE -- "3306" --> RDS
    SM["AWS Secrets Manager"] -. "CSI driver + Pod Identity" .-> BE
    MON -. "scrapes /actuator/prometheus" .-> BE
```

**CI/CD flow**

```mermaid
flowchart LR
    G[git push to master] --> B[Build Docker images]
    B --> T{Trivy scan<br/>HIGH / CRITICAL?}
    T -- fail --> X[Pipeline stops]
    T -- pass --> E[Push to ECR<br/>tag = commit SHA]
    E --> H[helm upgrade --install --atomic]
    H --> K[Amazon EKS]
```

<!-- TODO: add screenshots in docs/ and uncomment
## Screenshots
![Application](docs/app.png)
![Green pipeline run](docs/pipeline.png)
![Grafana dashboard](docs/grafana.png)
-->

## Repository layout

```
.
├── Client/                 React frontend + Dockerfile + nginx.conf
├── Server/                 Spring Boot backend + Dockerfile
├── terraform/              VPC, EKS, RDS, IAM, Pod Identity, ALB controller IAM
├── helm/
│   ├── meridian-commerce/  Application chart (deployments, HPA, ingress, alerts)
│   └── monitoring/         kube-prometheus-stack values + Alertmanager config
├── k8s/                    Plain manifests (early version; the Helm chart is the source of truth)
├── init/                   MySQL init script for local docker-compose
├── docker-compose.yml      Local run
└── .github/workflows/      CI/CD pipeline
```

## Run locally

```bash
docker compose up --build
# Frontend: http://localhost:3000    Backend: http://localhost:9090
```

The compose file uses throw-away local credentials. Do not reuse them anywhere real.

Docker Compose is the supported way to run the full stack locally. The React app calls the API on the relative path `/api/...`, and Nginx in the frontend container proxies that path to the backend. Running `npm start` on its own has no such proxy, so the API calls would not reach the backend.

## Deploy to AWS

Prerequisites: AWS account, Terraform >= 1.15, AWS CLI, kubectl, Helm.

**1. Provision infrastructure**
```bash
cd terraform
terraform init
terraform apply
```

**2. Connect kubectl**
```bash
aws eks update-kubeconfig --name meridian-commerce-dev-eks --region ap-south-1
```

**3. Install cluster components** (once per cluster)
```bash
# AWS Load Balancer Controller (IAM role is created by Terraform and bound with Pod Identity)
helm repo add eks https://aws.github.io/eks-charts && helm repo update
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName=meridian-commerce-dev-eks \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set region=ap-south-1 \
  --set vpcId=$(aws ec2 describe-vpcs --region ap-south-1 \
      --filters Name=tag:Name,Values=meridian-commerce-dev-vpc \
      --query 'Vpcs[0].VpcId' --output text)

# Monitoring stack (release name must be "monitoring", the alert rules are labelled with it)
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic alertmanager-gmail -n monitoring \
  --from-literal=password='<GMAIL_APP_PASSWORD>'
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  -n monitoring -f helm/monitoring/values.yaml
```

The HPA needs the Kubernetes Metrics Server. Install it if your cluster does not have it yet.

**4. Deploy the application**

Push to `master`. The pipeline builds, scans, pushes images to ECR and deploys with Helm.
To deploy by hand:
```bash
helm upgrade --install meridian-commerce helm/meridian-commerce \
  -n meridian --create-namespace \
  --set backend.image.tag=<git-sha> --set frontend.image.tag=<git-sha> \
  --atomic --wait
```

**5. Get the URL**
```bash
kubectl get ingress -n meridian
```

### One-time CI/CD setup
1. Apply `terraform/github_deploy_role.tf` (creates the GitHub OIDC deploy role and its EKS access entry).
2. In GitHub: **Settings, Secrets and variables, Actions, Variables**, add `AWS_DEPLOY_ROLE_ARN` with the Terraform output `github_deploy_role_arn`.

## Security notes

- No long-lived AWS keys: GitHub Actions uses OIDC, and the trust policy is pinned to this repo and the `master` branch.
- Database is not publicly accessible and only accepts traffic from the EKS security group on port 3306.
- Database password is generated and managed by RDS in Secrets Manager. It reaches the pod as a mounted file.
- Images are scanned with Trivy before they can be pushed.
- Terraform state files, `*.tfvars` and Kubernetes secret manifests are git-ignored.

## Known limitations and roadmap

This is a single-environment (dev) learning deployment, not a production setup.

- [ ] Terraform remote state (S3 with locking). State is currently local.
- [ ] Manage ECR repositories and the GitHub OIDC provider in Terraform.
- [ ] Backend readiness/liveness probes (`/actuator/health`).
- [ ] Real unit and integration tests in CI (the build currently skips tests).
- [ ] Narrow the CI deploy role from cluster admin to a namespace-scoped policy.
- [ ] High availability: Multi-AZ RDS, one NAT per AZ, more than one replica, enable PodDisruptionBudgets.
- [ ] Restrict the EKS public API endpoint to known CIDRs.
