#!/usr/bin/env bash
# Makes a fresh K3s cluster ready for the SaaS: Traefik, a storage class, metrics, cert-manager and its issuer.
# What is there already is left alone, so it is safe to run on every deploy.
#
#   LETSENCRYPT_EMAIL   the account email for certificates (needed unless ISSUER_KIND=selfsigned)
#   CLUSTER_ISSUER      the issuer's name (default letsencrypt); the chart's ingress.clusterIssuer must match
#   ISSUER_KIND         acme (default) or selfsigned, for a test cluster that cannot reach Let's Encrypt
#   ACME_SERVER         default the production server; the staging one is https://acme-staging-v02.api.letsencrypt.org/directory
#   NAMESPACE           the SaaS namespace (default saas)
set -euo pipefail

ISSUER=${CLUSTER_ISSUER:-letsencrypt}
KIND=${ISSUER_KIND:-acme}
ACME=${ACME_SERVER:-https://acme-v02.api.letsencrypt.org/directory}
NAMESPACE=${NAMESPACE:-saas}
CERT_MANAGER_VERSION=${CERT_MANAGER_VERSION:-v1.17.2}
LOCAL_PATH_VERSION=${LOCAL_PATH_VERSION:-v0.0.31}
TRAEFIK_CHART_VERSION=${TRAEFIK_CHART_VERSION:-}

say() { printf '\n== %s\n' "$1"; }

if [ "$KIND" = acme ] && [ -z "${LETSENCRYPT_EMAIL:-}" ]; then
  echo "set LETSENCRYPT_EMAIL, or ISSUER_KIND=selfsigned for a test cluster" >&2
  exit 1
fi

say "The cluster"
kubectl wait --for=condition=Ready node --all --timeout=300s
kubectl get nodes -o wide

say "Traefik, the ingress controller"
if kubectl get ingressclass traefik >/dev/null 2>&1; then
  echo "an ingress class named traefik is there"
else
  helm repo add traefik https://traefik.github.io/charts >/dev/null
  helm repo update traefik >/dev/null
  helm upgrade --install traefik traefik/traefik -n kube-system ${TRAEFIK_CHART_VERSION:+--version "$TRAEFIK_CHART_VERSION"} \
    --set ingressClass.enabled=true --set ingressClass.isDefaultClass=true --wait --timeout 5m
fi

say "Storage: the local-path provisioner"
if kubectl get storageclass local-path >/dev/null 2>&1; then
  echo "the local-path storage class is there"
else
  kubectl apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/${LOCAL_PATH_VERSION}/deploy/local-path-storage.yaml"
  kubectl -n local-path-storage rollout status deploy/local-path-provisioner --timeout=180s
fi

say "Metrics, for the autoscaler"
if kubectl get apiservice v1beta1.metrics.k8s.io >/dev/null 2>&1; then
  echo "the metrics API is there"
else
  kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
  kubectl -n kube-system rollout status deploy/metrics-server --timeout=180s
fi

say "cert-manager"
if kubectl get crd certificates.cert-manager.io >/dev/null 2>&1 && kubectl -n cert-manager get deploy cert-manager-webhook >/dev/null 2>&1; then
  echo "cert-manager is there"
else
  helm repo add jetstack https://charts.jetstack.io >/dev/null
  helm repo update jetstack >/dev/null
  helm upgrade --install cert-manager jetstack/cert-manager -n cert-manager --create-namespace --version "$CERT_MANAGER_VERSION" \
    --set crds.enabled=true --wait --timeout 10m
fi
kubectl -n cert-manager rollout status deploy/cert-manager-webhook --timeout=180s

say "The certificate issuer: $ISSUER ($KIND)"
if [ "$KIND" = selfsigned ]; then
  kubectl apply -f - <<YAML
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: {name: $ISSUER}
spec: {selfSigned: {}}
YAML
else
  kubectl apply -f - <<YAML
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: {name: $ISSUER}
spec:
  acme:
    server: $ACME
    email: ${LETSENCRYPT_EMAIL}
    privateKeySecretRef: {name: ${ISSUER}-account}
    solvers:
      - http01: {ingress: {ingressClassName: traefik}}
YAML
fi
kubectl wait --for=condition=Ready "clusterissuer/$ISSUER" --timeout=120s

say "The namespace $NAMESPACE"
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -
echo "the cluster is ready"
