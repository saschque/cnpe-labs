# Drills 2 – service mesh, VPA, Kyverno CEL policies

Service mesh, autoscaling and CEL policy topics that the other labs do not cover.

Preparation:
```bash
./setup/install.sh kyverno linkerd vpa   # linkerd also installs the linkerd CLI + Gateway API CRDs
./drills/2-mesh-vpa-cel/setup.sh                      # creates everything in dr-* namespaces
./drills/2-mesh-vpa-cel/verify.sh D10 D11             # check single drills (or all without arguments)
./drills/2-mesh-vpa-cel/cleanup.sh                    # remove everything – then setup.sh again for another round
```
Total ⏱ about 30 min. Solutions: [`SOLUTIONS.md`](SOLUTIONS.md).

---

## D10 – Linkerd authorization + routing ⏱ 12 min

📖 Docs: [Server](https://linkerd.io/2-edge/reference/authorization-policy/#server) · [MeshTLSAuthentication](https://linkerd.io/2-edge/reference/authorization-policy/#meshtlsauthentication) · [AuthorizationPolicy](https://linkerd.io/2-edge/reference/authorization-policy/#authorizationpolicy) · [Dynamic request routing](https://linkerd.io/2-edge/tasks/configuring-dynamic-request-routing/) · [HTTPRoute](https://linkerd.io/2-edge/reference/httproute/)

The namespace `dr-mesh` is part of the Linkerd mesh (all pods have the `linkerd-proxy` sidecar).
Clients: `storefront` (ServiceAccount `storefront`) and `crawler` (ServiceAccount `crawler`).
The catalog runs as `catalog-stable` and `catalog-next` (Pod label `app: catalog`); the Service `catalog` selects
both, `catalog-stable` and `catalog-next` one track each.

1. Only `storefront` may call the catalog, `crawler` must get `403`. A `Server`, a `MeshTLSAuthentication`
   and an `AuthorizationPolicy` already exist for this – but right now both clients get through. Find and fix the causes.
2. Create the `HTTPRoute` (`gateway.networking.k8s.io/v1`) `catalog-split`, attached to the **Service** `catalog`:
   - requests with the header `x-preview: true` always go to `catalog-next`
   - all other requests: **70 %** `catalog-stable`, **30 %** `catalog-next`

Test: `kubectl -n dr-mesh exec deploy/storefront -c storefront -- curl -s catalog` (also with `crawler`, and with `-H 'x-preview: true'`).

## D11 – Vertical Pod Autoscaler ⏱ 7 min

📖 Docs: [Vertical Pod Autoscaling](https://kubernetes.io/docs/concepts/workloads/autoscaling/vertical-pod-autoscale/) · [VPA API reference](https://github.com/kubernetes/autoscaler/blob/master/vertical-pod-autoscaler/docs/api.md)

The StatefulSet `dr-vpa/cache` was created from `/tmp/dr-vpa/cache.yaml`. The VPA recommender,
updater and admission controller are installed in namespace `vpa`.

1. Add a `VerticalPodAutoscaler` named `cache-vpa` (namespace `dr-vpa`) to
   `/tmp/dr-vpa/cache.yaml` and create it. Do not change the StatefulSet in that file.
2. The VPA applies its recommendations **only when a Pod is created** (it never evicts Pods).
3. Limits for the recommendations: minimum `cpu: 25m`, `memory: 32Mi`; maximum `cpu: 100m`, `memory: 64Mi`.
4. Make the Pod `cache-0` run with the recommended requests.

ℹ️ The recommender needs up to ~1 min before `kubectl get vpa` shows a recommendation (`PROVIDED True`).

## D12a – Kyverno mutation with CEL ⏱ 6 min

📖 Docs: [MutatingPolicy](https://kyverno.io/docs/policy-types/mutating-policy/)

Create a `NamespacedMutatingPolicy` (`policies.kyverno.io/v1`) named `scan-label` in namespace `dr-scan`:
1. It mutates Pods on `CREATE` and `UPDATE`.
2. It adds the label `scan: pending` – **only if the Pod does not have a `scan` label yet**.
3. Create the Pods `p-new` and `p-done` (image `nginx:1.27-alpine`). Then set the label
   `scan=done` on `p-done` – Kyverno must not change it back.

ℹ️ Kyverno auto-generates rules for Pod controllers (Deployments, CronJobs, …) from Pod policies.
For this kind of expression the generated rules are broken and block Deployments – turn them off
with `spec.autogen.podControllers.controllers: []`.

## D12b – Kyverno validation with CEL ⏱ 5 min

📖 Docs: [ValidatingPolicy](https://kyverno.io/docs/policy-types/validating-policy/)

The cluster-wide `ValidatingPolicy` `dr-require-team` checks Deployments for the label `team`, but only audits. Change it:
1. Deployments without the label `team` are **rejected**.
2. …but only in namespaces with the label `dr-cel=enforce` (`dr-cel` has it, `dr-cel-dev` not).
3. The message is `team label required`.
