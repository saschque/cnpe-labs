# Drills – Solutions

> Only after trying! Tip: `kubectl get <x> -o yaml > x.yaml`, edit, `kubectl apply -f x.yaml`
> is often faster and safer than `kubectl edit` (you keep the file if something goes wrong).

### D1 – Argo WorkflowTemplate
```yaml
spec:
  arguments:
    parameters: [{name: version, value: "1.0"}]
  templates:
    - name: main
      steps:
        - - name: lint                     # same group = parallel
            template: echo
            arguments: {parameters: [{name: msg, value: lint}]}
          - name: test
            template: echo
            arguments: {parameters: [{name: msg, value: test}]}
        - - name: package
            template: echo
            arguments: {parameters: [{name: msg, value: "package {{workflow.parameters.version}}"}]}
    - name: echo
      retryStrategy: {limit: "3"}
      inputs: {parameters: [{name: msg}]}
      container: {image: "alpine:3.20", command: [echo], args: ["{{inputs.parameters.msg}}"]}
```
```bash
argo submit -n argo --from workflowtemplate/dr-build -p version=2.0 --watch
```

### D2 – Tekton pipeline
```yaml
spec:
  params:
    - {name: env, default: dev}
  tasks:
    - name: build
      taskRef: {name: dr-say}
      params: [{name: text, value: build}]
    - name: deploy
      runAfter: [build]
      when:
        - {input: "$(params.env)", operator: in, values: [staging, prod]}
      taskRef: {name: dr-say}
      params: [{name: text, value: "deploy to $(params.env)"}]
  finally:
    - name: notify
      taskRef: {name: dr-say}
      params: [{name: text, value: done}]
```
```bash
tkn pipeline start dr-release -n ci -p env=staging --showlog
```

### D3 – Argo CD Application
```bash
kubectl -n argocd patch app dr-guestbook --type=merge -p '
spec:
  source:
    path: helm-guestbook
    helm:
      valuesObject: {replicaCount: 2}      # or: parameters: [{name: replicaCount, value: "2"}]
  syncPolicy:
    automated: {prune: true, selfHeal: true}
    syncOptions: [CreateNamespace=true]'
```

### D4 – Flux Kustomization
```bash
kubectl -n flux-system patch kustomization dr-podinfo --type=merge -p '
spec:
  suspend: false
  interval: 2m
  commonMetadata:
    labels: {team: platform}'
flux reconcile kustomization dr-podinfo -n flux-system --with-source
```
(`flux resume kustomization dr-podinfo` also sets `suspend: false`.)

### D5 – Kyverno policy
```yaml
spec:
  rules:
    - name: owner-label
      match:
        any:
          - resources:
              kinds: [Deployment]
              namespaceSelector: {matchLabels: {dr-tier: prod}}
      validate:
        failureAction: Enforce
        message: "owner label required"
        pattern:
          metadata:
            labels:
              owner: "?*"
```

### D6 – Pod Security
```bash
kubectl -n dr-secure patch deploy web --type=strategic -p '
spec:
  template:
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 101
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: web
          image: nginxinc/nginx-unprivileged:1.27
          ports: [{containerPort: 8080}]
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: {drop: ["ALL"]}'
kubectl -n dr-secure rollout status deploy web
```
Old ReplicaSet without pods? `kubectl -n dr-secure get rs` – the new one must have READY 1.

### D7 – RBAC
```yaml
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log"]          # logs are the subresource pods/log
    verbs: ["get", "list"]
  - apiGroups: [""]
    resources: ["configmaps"]
    verbs: ["create", "delete"]
  - apiGroups: ["apps"]
    resources: ["deployments"]
    resourceNames: ["api"]                   # only this one
    verbs: ["get", "patch"]
```
```bash
kubectl auth can-i get pods --subresource=log -n dr-ci --as=system:serviceaccount:dr-ci:builder
```

### D8 – PrometheusRule
```yaml
spec:
  groups:
    - name: dr
      rules:
        - alert: DrHighRestarts
          expr: increase(kube_pod_container_status_restarts_total[15m]) > 3
          for: 5m
          labels: {severity: warning}
          annotations:
            summary: "Pod {{ $labels.pod }} restarts too often"
        - record: namespace:container_restarts:increase15m
          expr: sum by (namespace) (increase(kube_pod_container_status_restarts_total[15m]))
```
Check: Prometheus UI → Status → Rules (no error), or `/api/v1/rules`.

### D9 – Crossplane Composition
Add to the patches of the resource `cm`:
```yaml
              - type: FromCompositeFieldPath
                fromFieldPath: spec.size
                toFieldPath: data.replicas
                transforms:
                  - type: map
                    map: {small: "1", large: "3"}
              - type: FromCompositeFieldPath
                fromFieldPath: spec.team
                toFieldPath: metadata.labels[team]
```
`metadata.labels[team]` – square brackets for map keys (needed for keys with dots or slashes,
e.g. `metadata.labels[app.kubernetes.io/name]`).
