#!/usr/bin/env bash
# Makes a fresh K3s cluster ready for the SaaS: Traefik, a storage class, metrics, cert-manager and its issuer.
# What is there already is left alone, so it is safe to run on every deploy.
#
#   LETSENCRYPT_EMAIL   the account email for certificates (needed unless ISSUER_KIND=selfsigned)
#   CLUSTER_ISSUER      the issuer's name (default letsencrypt); the chart's ingress.clusterIssuer must match
#   ISSUER_KIND         acme (default) or selfsigned, for a test cluster that cannot reach Let's Encrypt
#   ACME_SERVER         default the production server; the staging one is https://acme-staging-v02.api.letsencrypt.org/directory
#   NAMESPACE           the SaaS namespace (default saas)
#   R2_MODE             mount: with the R2 secrets, installs the S3 CSI driver and the storage class r2 for live R2 volumes;
#                       sync (default) needs nothing here: the data stays on local-path and the chart copies it to R2
#   R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY, R2_ACCOUNT_ID   Cloudflare R2, for mount mode
#   R2_BUCKET           the bucket the volumes live in (default contextgw); every volume gets its own prefix in it
#   R2_ENDPOINT, R2_REGION   default R2's endpoint for R2_ACCOUNT_ID and region auto; the CI test points them at a local S3
set -euo pipefail

ISSUER=${CLUSTER_ISSUER:-letsencrypt}
KIND=${ISSUER_KIND:-acme}
ACME=${ACME_SERVER:-https://acme-v02.api.letsencrypt.org/directory}
NAMESPACE=${NAMESPACE:-saas}
CERT_MANAGER_VERSION=${CERT_MANAGER_VERSION:-v1.17.2}
LOCAL_PATH_VERSION=${LOCAL_PATH_VERSION:-v0.0.31}
CSI_S3_VERSION=${CSI_S3_VERSION:-0.43.7}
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

if [ "${R2_MODE:-sync}" = mount ] && [ -n "${R2_ACCESS_KEY_ID:-}" ] && [ -n "${R2_SECRET_ACCESS_KEY:-}" ] && [ -n "${R2_ACCOUNT_ID:-}" ]; then
  say "Storage: Cloudflare R2 through the S3 CSI driver"
  helm repo add yandex-s3 https://yandex-cloud.github.io/k8s-csi-s3/charts >/dev/null
  helm repo update yandex-s3 >/dev/null
  values=$(mktemp)
  trap 'rm -f "$values"' EXIT
  chmod 600 "$values"
  cat > "$values" <<YAML
storageClass:
  create: true
  name: r2
  singleBucket: "${R2_BUCKET:-contextgw}"
  mounter: geesefs
  mountOptions: "--memory-limit 1000 --dir-mode 0777 --file-mode 0666 --uid 10001 --gid 10001 --list-type 2"
  reclaimPolicy: Retain
secret:
  create: true
  name: csi-s3-secret
  accessKey: "${R2_ACCESS_KEY_ID}"
  secretKey: "${R2_SECRET_ACCESS_KEY}"
  endpoint: "${R2_ENDPOINT:-https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com}"
  region: "${R2_REGION:-auto}"
YAML
  helm upgrade --install csi-s3 yandex-s3/csi-s3 --version "$CSI_S3_VERSION" -n kube-system -f "$values" --wait --timeout 5m
  kubectl get storageclass r2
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
