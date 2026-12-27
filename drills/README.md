# Drills

Short, focused exercises. Each set has its own `setup.sh`, `verify.sh`, `cleanup.sh`, tasks (`README.md`) and `SOLUTIONS.md`.

| Set | Drills | Topics | ⏱ |
|---|---|---|---|
| [`1-modify-existing/`](1-modify-existing/) | D1–D9 | change existing resources: Argo Workflows, Tekton, Argo CD, Flux, Kyverno, PSA, RBAC, PrometheusRule, Crossplane | ~50 min |
| [`2-mesh-vpa-cel/`](2-mesh-vpa-cel/) | D10–D12 | Linkerd (Server, AuthorizationPolicy, HTTPRoute), VPA, Kyverno CEL policies | ~30 min |
| [`3-platform-mix/`](3-platform-mix/) | D13–D18 | Kustomize overlays, Jaeger, Argo Workflows (DAG), Crossplane, Prometheus targets, Argo CD ApplicationSet | ~45 min |

```bash
./drills/2-mesh-vpa-cel/setup.sh
./drills/2-mesh-vpa-cel/verify.sh D11
```
