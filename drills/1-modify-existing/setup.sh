#!/usr/bin/env bash
# Prepares the "modify existing resources" drills. Needs:
#   ./setup/install.sh argocd flux argo_workflows tekton crossplane kyverno prometheus
# Everything lives in dr-* namespaces / dr-* names. Clean up with ./drills/1-modify-existing/cleanup.sh
set -euo pipefail

for ns in dr-gb dr-flux dr-prod dr-dev dr-secure dr-ci dr-apps argo ci; do
  kubectl create ns "$ns" --dry-run=client -o yaml | kubectl apply -f -
done
kubectl label ns dr-prod dr-tier=prod --overwrite
kubectl label ns dr-secure pod-security.kubernetes.io/enforce=restricted --overwrite

kubectl apply -f - <<'EOF'
# D1 Argo Workflows
apiVersion: argoproj.io/v1alpha1
kind: WorkflowTemplate
metadata: {name: dr-build, namespace: argo}
spec:
  serviceAccountName: argo-workflow
  entrypoint: main
  templates:
    - name: main
      steps:
        - - name: lint
            template: echo
            arguments: {parameters: [{name: msg, value: lint}]}
        - - name: test
            template: echo
            arguments: {parameters: [{name: msg, value: test}]}
        - - name: package
            template: echo
            arguments: {parameters: [{name: msg, value: package}]}
    - name: echo
      inputs: {parameters: [{name: msg}]}
      container: {image: "alpine:3.20", command: [echo], args: ["{{inputs.parameters.msg}}"]}
---
# D2 Tekton
apiVersion: tekton.dev/v1
kind: Task
metadata: {name: dr-say, namespace: ci}
spec:
  params: [{name: text, type: string}]
  steps:
    - {name: say, image: "alpine:3.20", script: 'echo "$(params.text)"'}
---
apiVersion: tekton.dev/v1
kind: Pipeline
metadata: {name: dr-release, namespace: ci}
spec:
  tasks:
    - name: build
      taskRef: {name: dr-say}
      params: [{name: text, value: build}]
    - name: deploy
      runAfter: [build]
      taskRef: {name: dr-say}
      params: [{name: text, value: deploy}]
---
# D3 Argo CD (manual sync on purpose)
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: dr-guestbook, namespace: argocd}
spec:
  project: default
  source:
    repoURL: https://github.com/argoproj/argocd-example-apps
    targetRevision: HEAD
    path: guestbook
  destination: {server: https://kubernetes.default.svc, namespace: dr-gb}
---
# D4 Flux (suspended)
apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata: {name: dr-podinfo, namespace: flux-system}
spec:
  interval: 10m
  url: https://github.com/stefanprodan/podinfo
  ref: {branch: master}
---
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: dr-podinfo, namespace: flux-system}
spec:
  suspend: true
  interval: 10m
  path: ./kustomize
  prune: true
  targetNamespace: dr-flux
  sourceRef: {kind: GitRepository, name: dr-podinfo}
---
# D5 Kyverno (Audit, all namespaces)
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata: {name: dr-require-owner}
spec:
  rules:
    - name: owner-label
      match:
        any:
          - resources: {kinds: [Deployment]}
      validate:
        failureAction: Audit
        message: "please set an owner"
        pattern:
          metadata:
            labels:
              owner: "?*"
---
# D6 Pod Security (namespace enforces restricted, the Deployment does not comply)
apiVersion: apps/v1
kind: Deployment
metadata: {name: web, namespace: dr-secure}
spec:
  replicas: 1
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec:
      containers:
        - name: web
          image: nginx:1.27
          ports: [{containerPort: 80}]
---
# D7 RBAC
apiVersion: v1
kind: ServiceAccount
metadata: {name: builder, namespace: dr-ci}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: {name: builder, namespace: dr-ci}
rules:
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: {name: builder, namespace: dr-ci}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: builder}
subjects:
  - {kind: ServiceAccount, name: builder, namespace: dr-ci}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: api, namespace: dr-ci}
spec:
  replicas: 1
  selector: {matchLabels: {app: api}}
  template:
    metadata: {labels: {app: api, owner: dr}}
    spec:
      containers: [{name: api, image: "registry.k8s.io/pause:3.10"}]
---
# D8 PrometheusRule
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata: {name: dr-rules, namespace: monitoring}
spec:
  groups:
    - name: dr
      rules:
        - alert: DrHighRestarts
          expr: increase(kube_pod_container_status_restarts_total[1h]) > 10
          for: 15m
          labels: {severity: info}
---
# D9 Crossplane
apiVersion: pkg.crossplane.io/v1
kind: Function
metadata: {name: function-patch-and-transform}
spec:
  package: xpkg.crossplane.io/crossplane-contrib/function-patch-and-transform:v0.8.2
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: dr-crossplane-configmaps
  labels: {rbac.crossplane.io/aggregate-to-crossplane: "true"}
rules:
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["*"]
---
apiVersion: apiextensions.crossplane.io/v2
kind: CompositeResourceDefinition
metadata: {name: workloads.dr.example.org}
spec:
  scope: Namespaced
  group: dr.example.org
  names: {kind: Workload, plural: workloads}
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
              required: [size, team]
              properties:
                size: {type: string, enum: [small, large]}
                team: {type: string}
---
apiVersion: apiextensions.crossplane.io/v1
kind: Composition
metadata: {name: dr-app}
spec:
  compositeTypeRef: {apiVersion: dr.example.org/v1alpha1, kind: Workload}
  mode: Pipeline
  pipeline:
    - step: pt
      functionRef: {name: function-patch-and-transform}
      input:
        apiVersion: pt.fn.crossplane.io/v1beta1
        kind: Resources
        resources:
          - name: cm
            base: {apiVersion: v1, kind: ConfigMap, data: {}}
            patches:
              - {type: FromCompositeFieldPath, fromFieldPath: metadata.name, toFieldPath: metadata.name}
              - {type: FromCompositeFieldPath, fromFieldPath: spec.team, toFieldPath: data.team}
            readinessChecks:
              - type: None
EOF

kubectl wait --for=condition=Established xrd/workloads.dr.example.org --timeout=120s
kubectl apply -f - <<'EOF'
apiVersion: dr.example.org/v1alpha1
kind: Workload
metadata: {name: demo, namespace: dr-apps}
spec: {size: large, team: red}
EOF

echo "✅ Drills ready: see drills/1-modify-existing/README.md, check with ./drills/1-modify-existing/verify.sh [D1 ...]"
