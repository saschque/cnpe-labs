#!/usr/bin/env bash
# Prepares drills D13–D18 (Kustomize, Jaeger, Argo Workflows, Crossplane, Prometheus, Argo CD). Needs:
#   ./setup/install.sh argocd argo_workflows crossplane prometheus
# Files under /tmp/dr-*, everything else in dr-* namespaces / dr-* names.
# Clean up with ./drills/3-platform-mix/cleanup.sh
set -euo pipefail

for ns in dr-kust-dev dr-kust-prod dr-jaeger dr-webapps dr-prom argo; do
  kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f -
done

# ---------- D13 Kustomize ----------
K=/tmp/dr-kust
rm -rf "$K"; mkdir -p "$K"/base/extra "$K"/overlays/{dev,prod}
cat > "$K/base/kustomization.yaml" <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - settings.yaml
  - deployment.yaml
EOF
cat > "$K/base/settings.yaml" <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: ui-settings
data:
  theme: light
  page_size: "20"
  banner: ""
EOF
cat > "$K/base/deployment.yaml" <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ui
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ui
  template:
    metadata:
      labels:
        app: ui
    spec:
      containers:
        - name: ui
          image: nginx:1.27-alpine
          envFrom:
            - configMapRef:
                name: ui-settings
EOF
cat > "$K/base/extra/service.yaml" <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: ui
spec:
  selector:
    app: ui
  ports:
    - port: 80
EOF
cat > "$K/overlays/dev/kustomization.yaml" <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: dr-kust-dev
resources:
  - ../../base
patches:
  - path: settings.yaml
EOF
cat > "$K/overlays/dev/settings.yaml" <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: ui-settings
data:
  theme: dark
EOF
cat > "$K/overlays/prod/kustomization.yaml" <<'EOF'
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: dr-kust-prod
resources:
  - ../../base
patches:
  - path: replicas.yaml
EOF
cat > "$K/overlays/prod/replicas.yaml" <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ui
spec:
  replicas: 2
EOF
kubectl apply -k "$K/overlays/dev"
kubectl apply -k "$K/overlays/prod"

# ---------- D14 Jaeger ----------
mkdir -p /tmp/dr-jaeger
kubectl apply -n dr-jaeger -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: jaeger}
spec:
  selector: {matchLabels: {app: jaeger}}
  template:
    metadata: {labels: {app: jaeger}}
    spec:
      containers:
        - name: jaeger
          image: jaegertracing/jaeger:2.12.0   # newer versions dropped the /api/traces JSON API
          ports: [{containerPort: 16686}, {containerPort: 4318}]
---
apiVersion: v1
kind: Service
metadata: {name: jaeger}
spec:
  selector: {app: jaeger}
  ports:
    - {name: ui, port: 16686}
    - {name: otlp-http, port: 4318}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: send-traces}
data:
  send.sh: |
    # sends one span every 2s via OTLP/HTTP; tags come from env STATUS and TIERS
    rnd() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
    while true; do
      now=$(( $(date +%s) * 1000000000 ))
      set -- $TIERS; shift $(( RANDOM % $# )); tier=$1
      err=false; [ "$STATUS" -ge 500 ] && err=true
      cat > /tmp/span.json <<JSON
    {"resourceSpans":[{"resource":{"attributes":[{"key":"service.name","value":{"stringValue":"$SERVICE_NAME"}}]},
     "scopeSpans":[{"scope":{"name":"shop-tracer"},"spans":[{"traceId":"$(rnd 16)","spanId":"$(rnd 8)","name":"handle-request","kind":2,
      "startTimeUnixNano":"$now","endTimeUnixNano":"$(( now + 25000000 ))",
      "attributes":[{"key":"http.status_code","value":{"intValue":$STATUS}},
                    {"key":"error","value":{"boolValue":$err}},
                    {"key":"customer.tier","value":{"stringValue":"$tier"}}]}]}]}]}
    JSON
      curl -s -o /dev/null -X POST -H 'Content-Type: application/json' --data @/tmp/span.json http://jaeger:4318/v1/traces
      sleep 2
    done
EOF
svc() {   # svc <name> <status> <tiers>
  kubectl apply -n dr-jaeger -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: $1}
spec:
  selector: {matchLabels: {app: $1}}
  template:
    metadata: {labels: {app: $1}}
    spec:
      containers:
        - name: app
          image: nginx:1.27-alpine
          command: [sh, /scripts/send.sh]
          env:
            - {name: SERVICE_NAME, value: $1}
            - {name: STATUS, value: "$2"}
            - {name: TIERS, value: "$3"}
          volumeMounts: [{name: scripts, mountPath: /scripts}]
      volumes: [{name: scripts, configMap: {name: send-traces}}]
EOF
}
svc cartapi 200 "standard"
svc checkoutapi 500 "standard"
svc orderapi 200 "gold silver"

# ---------- D15 Argo Workflows ----------
mkdir -p /tmp/dr-wf
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata: {name: dr-wf, namespace: argo}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: dr-wf-executor, namespace: argo}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: argo-workflows-workflow}
subjects: [{kind: ServiceAccount, name: dr-wf, namespace: argo}]
---
apiVersion: argoproj.io/v1alpha1
kind: WorkflowTemplate
metadata: {name: dr-healthcheck, namespace: argo}
spec:
  serviceAccountName: dr-wf
  entrypoint: count-users
  templates:
    - name: count-users
      container:
        image: alpine:3.20
        command: [sh, -c]
        args: ["wc -l /etc/passwdd"]
EOF
cat > /tmp/dr-wf/pipeline.yaml <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: WorkflowTemplate
metadata:
  name: dr-pipeline
  namespace: argo
spec:
  serviceAccountName: dr-wf
  entrypoint: main
  templates:
    - name: main
      dag:
        tasks:
          - name: checkout
            template: say
            arguments:
              parameters: [{name: text, value: "checkout"}]
          - name: lint
            dependencies: [checkout]
            template: say
            arguments:
              parameters: [{name: text, value: "lint"}]
          - name: test
            dependencies: [lint]
            template: say
            arguments:
              parameters: [{name: text, value: "test"}]
          - name: notify
            dependencies: [test]
            template: say
            arguments:
              parameters: [{name: text, value: "notify"}]
    - name: say
      inputs:
        parameters:
          - name: text
      container:
        image: alpine:3.20
        command: [echo]
        args: ["{{inputs.parameters.text}}"]
EOF
kubectl apply -f /tmp/dr-wf/pipeline.yaml
for t in dr-healthcheck dr-pipeline; do
  kubectl -n argo delete wf -l "workflows.argoproj.io/workflow-template=$t" --ignore-not-found >/dev/null
done
kubectl create -f - <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata: {generateName: dr-healthcheck-, namespace: argo}
spec: {workflowTemplateRef: {name: dr-healthcheck}}
EOF

# ---------- D16 Crossplane ----------
kubectl apply -f - <<'EOF'
apiVersion: pkg.crossplane.io/v1
kind: Function
metadata: {name: function-patch-and-transform}
spec:
  package: xpkg.crossplane.io/crossplane-contrib/function-patch-and-transform:v0.8.2
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: dr-crossplane-webapp
  labels: {rbac.crossplane.io/aggregate-to-crossplane: "true"}
rules:
  - apiGroups: [""]
    resources: [services]
    verbs: ["*"]
  - apiGroups: [apps]
    resources: [deployments]
    verbs: ["*"]
  - apiGroups: [policy]
    resources: [poddisruptionbudgets]
    verbs: ["*"]
---
apiVersion: apiextensions.crossplane.io/v2
kind: CompositeResourceDefinition
metadata: {name: webapps.dr.example.org}
spec:
  scope: Namespaced
  group: dr.example.org
  names: {kind: WebApp, plural: webapps}
  versions:
    - name: v1alpha1
      served: true
      referenceable: true
      schema:
        openAPIV3Schema:
          type: object
          properties:
            spec:
              type: object
              properties:
                replicas: {type: integer, minimum: 1, default: 1}
EOF
mkdir -p /tmp/dr-xp
cat > /tmp/dr-xp/composition.yaml <<'EOF'
apiVersion: apiextensions.crossplane.io/v1
kind: Composition
metadata:
  name: dr-webapp
spec:
  compositeTypeRef:
    apiVersion: dr.example.org/v1alpha1
    kind: WebApp
  mode: Pipeline
  pipeline:
    - step: patch-and-transform
      functionRef:
        name: function-patch-and-transform
      input:
        apiVersion: pt.fn.crossplane.io/v1beta1
        kind: Resources
        resources:
          - name: deployment
            base:
              apiVersion: apps/v1
              kind: Deployment
              spec:
                replicas: 1
                selector:
                  matchLabels: {}
                template:
                  metadata:
                    labels: {}
                  spec:
                    containers:
                      - name: web
                        image: nginx:1.27-alpine
            patches:
              - fromFieldPath: metadata.namespace
                toFieldPath: metadata.namespace
              - fromFieldPath: metadata.name
                toFieldPath: metadata.name
              - fromFieldPath: metadata.name
                toFieldPath: spec.selector.matchLabels.app
              - fromFieldPath: metadata.name
                toFieldPath: spec.template.metadata.labels.app
            readinessChecks:
              - type: None
          - name: service
            base:
              apiVersion: v1
              kind: Service
              spec:
                ports:
                  - port: 80
            patches:
              - fromFieldPath: metadata.namespace
                toFieldPath: metadata.namespace
              - fromFieldPath: metadata.name
                toFieldPath: metadata.name
              - fromFieldPath: metadata.name
                toFieldPath: spec.selector.app
            readinessChecks:
              - type: None
EOF
kubectl wait --for=condition=Established xrd/webapps.dr.example.org --timeout=120s >/dev/null
kubectl apply -f /tmp/dr-xp/composition.yaml

# ---------- D17 Prometheus ----------
mkdir -p /tmp/dr-prom
kubectl apply -n dr-prom -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: gateway}
spec:
  replicas: 2
  selector: {matchLabels: {app: gateway}}
  template:
    metadata: {labels: {app: gateway}}
    spec:
      containers:
        - {name: gateway, image: "prom/pushgateway:v1.11.5", ports: [{name: web, containerPort: 9091}]}
---
apiVersion: v1
kind: Service
metadata: {name: gateway, labels: {app: gateway}}
spec:
  selector: {app: gateway}
  ports: [{name: web, port: 9091}]
---
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata: {name: gateway}
spec:
  selector: {matchLabels: {app: gateway}}
  endpoints: [{port: web, path: /metric, interval: 15s}]
EOF

# ---------- D18 Argo CD ----------
kubectl apply -f - <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: dr-web, namespace: argocd}
spec:
  project: default
  source:
    repoURL: https://github.com/argoproj/argocd-example-apps.git
    targetRevision: HEAD
    path: guestbook
  destination: {server: https://kubernetes.default.svc, namespace: dr-web}
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true]
EOF

kubectl -n dr-kust-prod rollout status deploy ui --timeout=120s >/dev/null
kubectl -n dr-jaeger rollout status deploy --timeout=180s >/dev/null
kubectl -n dr-prom rollout status deploy gateway --timeout=180s >/dev/null
echo "✅ Drills D13–D18 ready – tasks in drills/3-platform-mix/README.md"
