#!/usr/bin/env bash
# Prepares drills D10–D12 (Linkerd, VPA, Kyverno CEL policies). Needs:
#   ./setup/install.sh kyverno linkerd vpa      (linkerd also installs the Gateway API CRDs)
# Everything lives in dr-* namespaces. Clean up with ./drills-2/cleanup.sh
set -euo pipefail

for ns in dr-mesh dr-vpa dr-scan dr-cel dr-cel-dev; do
  kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f -
done
kubectl annotate ns dr-mesh linkerd.io/inject=enabled --overwrite
kubectl label ns dr-cel dr-cel=enforce --overwrite

# ---------- D10 Linkerd ----------
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata: {name: frontend-sa, namespace: dr-mesh}
---
apiVersion: v1
kind: ServiceAccount
metadata: {name: backend-sa, namespace: dr-mesh}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: frontend, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: frontend}}
  template:
    metadata: {labels: {app: frontend}}
    spec:
      serviceAccountName: frontend-sa
      containers:
        - {name: frontend, image: "nginx:1.27-alpine", ports: [{containerPort: 80}]}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: intruder, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: intruder}}
  template:
    metadata: {labels: {app: intruder}}
    spec:
      containers:
        - {name: intruder, image: "nginx:1.27-alpine"}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: backend-v1, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: backend, version: v1}}
  template:
    metadata: {labels: {app: backend, version: v1}}
    spec:
      serviceAccountName: backend-sa
      containers:
        - name: backend
          image: "hashicorp/http-echo:1.0"
          args: ["-listen=:80", '-text={"name": "backend", "version": "v1"}']
          ports: [{containerPort: 80}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: backend-v2, namespace: dr-mesh}
spec:
  selector: {matchLabels: {app: backend, version: v2}}
  template:
    metadata: {labels: {app: backend, version: v2}}
    spec:
      serviceAccountName: backend-sa
      containers:
        - name: backend
          image: "hashicorp/http-echo:1.0"
          args: ["-listen=:80", '-text={"name": "backend", "version": "v2"}']
          ports: [{containerPort: 80}]
---
apiVersion: v1
kind: Service
metadata: {name: backend, namespace: dr-mesh}
spec: {selector: {app: backend}, ports: [{port: 80}]}
---
apiVersion: v1
kind: Service
metadata: {name: backend-v1, namespace: dr-mesh}
spec: {selector: {app: backend, version: v1}, ports: [{port: 80}]}
---
apiVersion: v1
kind: Service
metadata: {name: backend-v2, namespace: dr-mesh}
spec: {selector: {app: backend, version: v2}, ports: [{port: 80}]}
---
apiVersion: v1
kind: Service
metadata: {name: frontend, namespace: dr-mesh}
spec: {selector: {app: frontend}, ports: [{port: 80}]}
---
apiVersion: policy.linkerd.io/v1alpha1
kind: AuthorizationPolicy
metadata: {name: frontend-to-backend, namespace: dr-mesh}
spec:
  targetRef: {group: policy.linkerd.io, kind: Server, name: backend}
  requiredAuthenticationRefs:
    - {kind: ServiceAccount, name: frontend}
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
echo "✅ Drills D10–D12 ready – tasks in drills-2/README.md"
