#!/usr/bin/env bash
# Prepares drills D10–D12 (Linkerd, VPA, Kyverno CEL policies). Needs:
#   ./setup/install.sh kyverno linkerd vpa      (linkerd also installs the Gateway API CRDs)
# Everything lives in dr-* namespaces. Clean up with ./drills/2-mesh-vpa-cel/cleanup.sh
set -euo pipefail

for ns in dr-mesh dr-vpa dr-scan dr-cel dr-cel-dev; do
  kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f -
done
kubectl annotate ns dr-mesh linkerd.io/inject=enabled --overwrite
kubectl label ns dr-cel dr-cel=enforce --overwrite

# ---------- D10 Linkerd ----------
kubectl -n dr-mesh delete deploy,svc,sa,server,authorizationpolicy,meshtlsauthentication,httproute --all --ignore-not-found >/dev/null 2>&1 || true
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata: {name: storefront, namespace: dr-mesh}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: crawler, namespace: dr-mesh}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: catalog, namespace: dr-mesh}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: storefront, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: storefront}}
  template:
    metadata: {labels: {app: storefront}}
    spec:
      serviceAccountName: storefront
      containers:
        - {name: storefront, image: "nginx:1.27-alpine"}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: crawler, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: crawler}}
  template:
    metadata: {labels: {app: crawler}}
    spec:
      serviceAccountName: crawler
      containers:
        - {name: crawler, image: "nginx:1.27-alpine"}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: catalog-stable, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: catalog, track: stable}}
  template:
    metadata: {labels: {app: catalog, track: stable}}
    spec:
      serviceAccountName: catalog
      containers:
        - name: catalog
          image: "hashicorp/http-echo:1.0"
          args: ["-listen=:8080", "-text=catalog stable"]
          ports: [{name: http, containerPort: 8080}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: catalog-next, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: catalog, track: next}}
  template:
    metadata: {labels: {app: catalog, track: next}}
    spec:
      serviceAccountName: catalog
      containers:
        - name: catalog
          image: "hashicorp/http-echo:1.0"
          args: ["-listen=:8080", "-text=catalog next"]
          ports: [{name: http, containerPort: 8080}]
---
apiVersion: v1
kind: Service
metadata: {name: catalog, namespace: dr-mesh}
spec: {selector: {app: catalog}, ports: [{port: 80, targetPort: 8080}]}
---
apiVersion: v1
kind: Service
metadata: {name: catalog-stable, namespace: dr-mesh}
spec: {selector: {app: catalog, track: stable}, ports: [{port: 80, targetPort: 8080}]}
---
apiVersion: v1
kind: Service
metadata: {name: catalog-next, namespace: dr-mesh}
spec: {selector: {app: catalog, track: next}, ports: [{port: 80, targetPort: 8080}]}
---
apiVersion: policy.linkerd.io/v1beta3
kind: Server
metadata: {name: catalog, namespace: dr-mesh}
spec:
  podSelector: {matchLabels: {app: catalog}}
  port: 80
---
apiVersion: policy.linkerd.io/v1alpha1
kind: MeshTLSAuthentication
metadata: {name: storefront-identity, namespace: dr-mesh}
spec:
  identities:
    - storefront.dr-shop.serviceaccount.identity.linkerd.cluster.local
---
apiVersion: policy.linkerd.io/v1alpha1
kind: AuthorizationPolicy
metadata: {name: storefront-only, namespace: dr-mesh}
spec:
  targetRef: {group: policy.linkerd.io, kind: Server, name: catalog}
  requiredAuthenticationRefs:
    - {group: policy.linkerd.io, kind: MeshTLSAuthentication, name: storefront-identity}
EOF

# ---------- D11 VPA ----------
mkdir -p /tmp/dr-vpa
cat > /tmp/dr-vpa/cache.yaml <<'EOF'
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: cache
  namespace: dr-vpa
spec:
  serviceName: cache
  replicas: 1
  selector:
    matchLabels:
      app: cache
  template:
    metadata:
      labels:
        app: cache
    spec:
      containers:
        - name: redis
          image: redis:7-alpine
          resources:
            requests:
              cpu: 10m
              memory: 10Mi
EOF
kubectl apply -f /tmp/dr-vpa/cache.yaml

# ---------- D12 Kyverno CEL ----------
kubectl apply -f - <<'EOF'
apiVersion: policies.kyverno.io/v1
kind: ValidatingPolicy
metadata: {name: dr-require-team}
spec:
  validationActions: [Audit]
  matchConstraints:
    resourceRules:
      - apiGroups: [apps]
        apiVersions: [v1]
        operations: [CREATE, UPDATE]
        resources: [deployments]
  validations:
    - expression: "has(object.metadata.labels) && 'team' in object.metadata.labels"
      message: "TODO"
EOF

kubectl -n dr-mesh rollout status deploy --timeout=180s >/dev/null
kubectl -n dr-vpa rollout status sts cache --timeout=180s >/dev/null
echo "✅ Drills D10–D12 ready – tasks in drills/2-mesh-vpa-cel/README.md"
