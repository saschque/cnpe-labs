# Drills 3 – platform tools mix

Kustomize overlays, Jaeger, Argo Workflows, Crossplane, Prometheus targets and Argo CD ApplicationSets.

Preparation (tools: `./setup/install.sh argocd argo_workflows crossplane prometheus`):
```bash
./drills/3-platform-mix/setup.sh        # creates everything in dr-* namespaces, files under /tmp/dr-*
./drills/3-platform-mix/verify.sh D13   # check single drills (or all without arguments)
./drills/3-platform-mix/cleanup.sh      # remove everything – then setup.sh again for another round
```
Total ⏱ about 45 min. Solutions: [`SOLUTIONS.md`](SOLUTIONS.md).

ℹ️ `/tmp` is emptied on reboot – then simply run `setup.sh` again.

---

## D13 – Kustomize overlays ⏱ 8 min

📖 Docs: [Kustomize](https://kubernetes.io/docs/tasks/manage-kubernetes-objects/kustomization/) · [Bases and overlays](https://kubernetes.io/docs/tasks/manage-kubernetes-objects/kustomization/#bases-and-overlays) · [images](https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/images/) · [labels](https://kubectl.docs.kubernetes.io/references/kustomize/kustomization/labels/)

The UI in `/tmp/dr-kust` has a `base` and the overlays `dev` (namespace `dr-kust-dev`) and
`prod` (namespace `dr-kust-prod`). Both overlays were applied with `kubectl apply -k`.
Change the Kustomize files (not only the live objects) and apply both overlays:

1. ConfigMap `ui-settings`: `page_size: "50"` in dev, `page_size: "100"` in prod. The base keeps `"20"`,
   all other keys stay as they are.
2. prod runs the image `nginx:1.27` (instead of `nginx:1.27-alpine`), dev keeps `nginx:1.27-alpine`.
3. All resources in both environments get the label `team: web` – configured once, in the base.
4. Add `base/extra/service.yaml` to the base so the Service is created in both environments.

## D14 – Jaeger ⏱ 7 min

📖 Docs: [Jaeger UI](https://www.jaegertracing.io/docs/latest/frontend-ui/) · [Jaeger APIs](https://www.jaegertracing.io/docs/latest/architecture/apis/)

Namespace `dr-jaeger` runs Jaeger and three services that send traces: `cartapi`, `checkoutapi`, `orderapi`.
Jaeger UI and API: `k -n dr-jaeger port-forward svc/jaeger 16686` → <http://localhost:16686>.
Each Deployment sets the span tag `http.status_code` from its env variable `STATUS`.

1. One service only produces failing requests (`http.status_code=500`, `error=true`). Write its name to
   `/tmp/dr-jaeger/failing.txt` and set its `STATUS` to `200`.
2. `orderapi` serves customers of the tiers `gold` and `silver` (span tag `customer.tier`). Export **exactly 5**
   traces of `orderapi` with `customer.tier=gold` as JSON to `/tmp/dr-jaeger/gold.json`.

## D15 – Argo Workflows ⏱ 8 min

📖 Docs: [DAG](https://argo-workflows.readthedocs.io/en/latest/walk-through/dag/) · [Parameters](https://argo-workflows.readthedocs.io/en/latest/walk-through/parameters/) · [argo submit](https://argo-workflows.readthedocs.io/en/latest/cli/argo_submit/)

The `argo` CLI is installed; UI: `k -n argo port-forward svc/argo-workflows-server 2746` → <http://localhost:2746>.

1. The WorkflowTemplate `argo/dr-healthcheck` should count the lines of `/etc/passwd`, but its Workflow failed.
   Fix the template and submit a Workflow from it that succeeds.
2. The DAG in `/tmp/dr-wf/pipeline.yaml` (`dr-pipeline`) runs `checkout → lint → test → notify` one after another. Change it:
   - `lint` and `test` both run right after `checkout`, **in parallel**; `notify` runs after both.
   - New workflow parameter `branch` (default `main`); `checkout` prints `checkout <branch>`.
3. Apply it and submit **one** Workflow with `branch=release` that succeeds.
4. Delete failed Workflows – keep exactly one successful Workflow per template.

## D16 – Crossplane ⏱ 8 min

📖 Docs: [Compositions](https://docs.crossplane.io/latest/composition/compositions/) · [Patch and transform](https://docs.crossplane.io/latest/guides/function-patch-and-transform/)

The XRD `webapps.dr.example.org` (kind `WebApp`, namespaced, field `spec.replicas`) and the Composition
`dr-webapp` (`/tmp/dr-xp/composition.yaml`: Deployment + Service, named after the WebApp) exist.

1. Create a `WebApp` `shop` in namespace `dr-webapps` with `replicas: 2`.
2. The Composition ignores `spec.replicas` – the Deployment always gets 1. Fix it.
3. Add a `PodDisruptionBudget` (`policy/v1`) to the Composition: named after the WebApp, `minAvailable: 1`,
   selecting its Pods. Follow the pattern of the existing resources. Apply the file.

## D17 – Prometheus ⏱ 5 min

📖 Docs: [ServiceMonitor](https://prometheus-operator.dev/docs/developer/getting-started/#using-servicemonitors) · [Querying basics](https://prometheus.io/docs/prometheus/latest/querying/basics/)

Prometheus UI: `k -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090` → <http://localhost:9090>.
The Deployment `dr-prom/gateway` exposes metrics at `/metrics` on its port `web`; the ServiceMonitor `gateway` scrapes it.

1. Its targets are down. Write the error message from Status → Target health to `/tmp/dr-prom/error.txt`.
2. Fix the ServiceMonitor so both targets are up.
3. Write the result of the query `count(up{namespace="dr-prom"} == 1)` to `/tmp/dr-prom/up.txt`.

## D18 – Argo CD ApplicationSet ⏱ 7 min

📖 Docs: [ApplicationSet](https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/) · [List generator](https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/Generators-List/) · [Go templates](https://argo-cd.readthedocs.io/en/stable/operator-manual/applicationset/GoTemplate/)

The Application `argocd/dr-web` deploys `guestbook` to namespace `dr-web`. Replace it with an
**ApplicationSet** `dr-web` (namespace `argocd`) with a list generator for two environments:

| Application | path | destination namespace |
|---|---|---|
| `dr-web-dev` | `guestbook` | `dr-web-dev` |
| `dr-web-prod` | `kustomize-guestbook` | `dr-web-prod` |

Repo, revision, project and sync policy stay as in `dr-web`. Delete the old Application `dr-web`.
Both new Applications must be `Synced` and `Healthy`.
