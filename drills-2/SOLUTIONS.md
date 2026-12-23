# Solutions – Drills 2

## D10 – Linkerd

```bash
k -n dr-mesh get sa,deploy,svc,authorizationpolicy
k -n dr-mesh get deploy frontend -o jsonpath='{.spec.template.spec.serviceAccountName}'   # frontend-sa
```

```yaml
apiVersion: policy.linkerd.io/v1beta3
kind: Server
metadata: {name: frontend, namespace: dr-mesh}
spec:
  podSelector: {matchLabels: {app: frontend}}
  port: 80
---
apiVersion: policy.linkerd.io/v1beta3
kind: Server
metadata: {name: backend, namespace: dr-mesh}
spec:
  podSelector: {matchLabels: {app: backend}}
  port: 80
```
As soon as the `Server` `backend` exists, only authorized clients get through – now also
`frontend` gets `403`, because the policy references the ServiceAccount `frontend` (which doesn't exist):

```bash
k -n dr-mesh edit authorizationpolicy frontend-to-backend
#   requiredAuthenticationRefs:
#     - kind: ServiceAccount
#       name: frontend-sa          # was: frontend
```

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: backend-canary, namespace: dr-mesh}
spec:
  parentRefs:
    - {name: backend, kind: Service, group: "", port: 80}   # the Service the clients call
  rules:
    - backendRefs:
        - {name: backend-v1, port: 80, weight: 20}
        - {name: backend-v2, port: 80, weight: 80}
```
```bash
k -n dr-mesh get httproute backend-canary -o yaml | grep -A3 conditions    # Accepted True
k -n dr-mesh exec deploy/frontend -c frontend -- sh -c 'for i in $(seq 20); do curl -s backend; echo; done' | sort | uniq -c
```
Same pattern (HTTPRoute with a Service as parent) works for Istio too.

## D11 – VPA

Add to `/tmp/dr-vpa/cache.yaml` (in front of the StatefulSet, separated by `---`):
```yaml
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata:
  name: cache-vpa
  namespace: dr-vpa
spec:
  targetRef:
    apiVersion: apps/v1
    kind: StatefulSet
    name: cache
  updatePolicy:
    updateMode: Initial          # Off = recommend only, Initial = at pod creation, Recreate = evicts
  resourcePolicy:
    containerPolicies:
      - containerName: "*"
        minAllowed: {cpu: 25m, memory: 32Mi}
        maxAllowed: {cpu: 100m, memory: 64Mi}
```
```bash
k apply -f /tmp/dr-vpa/cache.yaml
k -n dr-vpa get vpa -w                       # wait for PROVIDED True
k -n dr-vpa delete pod cache-0               # or: k -n dr-vpa rollout restart sts cache
k -n dr-vpa get pod cache-0 -o jsonpath='{.spec.containers[0].resources.requests}'   # e.g. cpu 25m–35m, memory 64Mi (capped by maxAllowed)
```

## D12a – Kyverno mutation

```yaml
apiVersion: policies.kyverno.io/v1
kind: NamespacedMutatingPolicy
metadata: {name: scan-label, namespace: dr-scan}
spec:
  autogen:
    podControllers: {controllers: []}
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: [v1]
        operations: [CREATE, UPDATE]
        resources: [pods]
  mutations:
    - patchType: ApplyConfiguration
      applyConfiguration:
        expression: >
          !has(object.metadata.labels) || !('scan' in object.metadata.labels) ?
          Object{metadata: Object.metadata{labels: Object.metadata.labels{scan: "pending"}}} : Object{}
```
Pattern: `condition ? patch : Object{}` – `Object{}` changes nothing. Without the condition every
`UPDATE` would reset the label to `pending`.

```bash
k -n dr-scan run p-new --image=nginx:1.27-alpine
k -n dr-scan run p-done --image=nginx:1.27-alpine
k -n dr-scan label pod p-done scan=done --overwrite
k -n dr-scan get pod -L scan
```

## D12b – Kyverno validation

```bash
k edit validatingpolicy dr-require-team
```
```yaml
spec:
  validationActions: [Deny]                 # was: Audit
  matchConstraints:
    namespaceSelector:
      matchLabels: {dr-cel: enforce}
    resourceRules: [...]                    # unchanged
  validations:
    - expression: "has(object.metadata.labels) && 'team' in object.metadata.labels"
      message: "team label required"
```
```bash
k -n dr-cel create deploy t --image=nginx:1.27-alpine --dry-run=server       # denied
k -n dr-cel-dev create deploy t --image=nginx:1.27-alpine --dry-run=server   # allowed
```
