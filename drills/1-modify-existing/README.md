# Drills – modify existing resources

In the exam many resources already exist and you only **change, extend or fix** them. These drills
train exactly that: read foreign YAML fast, change it with `kubectl edit` / `patch` /
`get -o yaml > x.yaml && vi x.yaml && kubectl apply -f x.yaml`, then verify.

Preparation (tools: `./setup/install.sh argocd flux argo_workflows tekton crossplane kyverno prometheus`):
```bash
./drills/1-modify-existing/setup.sh            # creates everything in dr-* namespaces / with dr-* names
./drills/1-modify-existing/verify.sh D1 D2     # check single drills (or all without arguments)
./drills/1-modify-existing/cleanup.sh          # remove everything – then setup.sh again for another round
```
Total ⏱ about 50 min. Solutions: [`SOLUTIONS.md`](SOLUTIONS.md).

---

## D1 – Argo WorkflowTemplate ⏱ 6 min

📖 Docs: [Steps](https://argo-workflows.readthedocs.io/en/latest/walk-through/steps/) · [Parameters](https://argo-workflows.readthedocs.io/en/latest/walk-through/parameters/) · [Retries](https://argo-workflows.readthedocs.io/en/latest/retries/)

The WorkflowTemplate `argo/dr-build` runs `lint` → `test` → `package` one after another. Change it:
1. Add the workflow parameter `version` (default `1.0`). The step `package` prints
   `package <version>`.
2. `lint` and `test` run **in parallel**, `package` runs after both.
3. The template `echo` retries failed pods up to **3** times.
4. Run it once with `version=2.0` – the workflow must be `Succeeded`.

## D2 – Tekton pipeline ⏱ 6 min

📖 Docs: [Pipelines](https://tekton.dev/docs/pipelines/pipelines/) · [when expressions](https://tekton.dev/docs/pipelines/pipelines/#guard-task-execution-using-when-expressions) · [finally](https://tekton.dev/docs/pipelines/pipelines/#adding-finally-to-the-pipeline)

The pipeline `ci/dr-release` runs `build` → `deploy` (both use the task `dr-say`). Change it:
1. Add the pipeline parameter `env` (default `dev`). `deploy` prints `deploy to <env>`.
2. `deploy` only runs when `env` is `staging` or `prod`.
3. Add a `finally` task `notify` (task `dr-say`) that prints `done`.
4. Start a run with `env=staging` – it must succeed and `deploy` must run.

## D3 – Argo CD Application ⏱ 5 min

📖 Docs: [Automated sync](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/) · [Sync options](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-options/) · [Helm](https://argo-cd.readthedocs.io/en/stable/user-guide/helm/)

The Application `argocd/dr-guestbook` is synced manually and its namespace does not exist. Change it:
1. Auto-sync with prune and self-heal; create the namespace automatically.
2. Deploy the path `helm-guestbook` instead of `guestbook`, with the Helm value `replicaCount: 2`.
3. The app must be `Synced` and `Healthy`.

## D4 – Flux Kustomization ⏱ 5 min

📖 Docs: [Kustomization](https://fluxcd.io/flux/components/kustomize/kustomizations/) · [flux CLI](https://fluxcd.io/flux/cmd/)

The Kustomization `flux-system/dr-podinfo` is suspended. Change it:
1. Resume it and reconcile every **2 minutes**.
2. All resources it creates get the label `team: platform` (without changing the Git repo).
3. It must be `Ready`, the Deployment `dr-flux/podinfo` must carry the label.

## D5 – Kyverno policy ⏱ 6 min

📖 Docs: [Validate](https://kyverno.io/docs/policy-types/cluster-policy/validate/) · [Match/exclude](https://kyverno.io/docs/policy-types/cluster-policy/match-exclude/)

The ClusterPolicy `dr-require-owner` only audits. Change it:
1. Deployments without the label `owner` are **rejected**.
2. …but only in namespaces with the label `dr-tier=prod` (`dr-prod` has it, `dr-dev` not).
3. The message is `owner label required`.

## D6 – Pod Security ⏱ 5 min

📖 Docs: [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/) · [Security context](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/)

The namespace `dr-secure` enforces PSA `restricted`. The Deployment `dr-secure/web` creates no pods.
Fix the Deployment (do not change the namespace) until 1 pod is `Ready`.
Non-root variant of the image: `nginxinc/nginx-unprivileged:1.27` (listens on port 8080).

## D7 – RBAC ⏱ 5 min

📖 Docs: [RBAC](https://kubernetes.io/docs/reference/access-authn-authz/rbac/) · [Referring to resources](https://kubernetes.io/docs/reference/access-authn-authz/rbac/#referring-to-resources)

The ServiceAccount `dr-ci/builder` has the Role `builder` (read pods). Extend the **existing Role**:
1. Create and delete ConfigMaps.
2. Read pod logs.
3. Patch **only** the Deployment `api` – no other Deployments.
Nothing else (e.g. no secrets).

## D8 – PrometheusRule ⏱ 6 min

📖 Docs: [Alerting rules](https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/) · [Recording rules](https://prometheus.io/docs/prometheus/latest/configuration/recording_rules/)

The PrometheusRule `monitoring/dr-rules` has the alert `DrHighRestarts`. Change it:
1. Expression: **more than 3** restarts in a **15-minute** window (instead of > 10 in 1h).
   Pending duration `for: 5m` (instead of 15m).
2. Severity `warning`, annotation `summary` containing the pod name (`{{ $labels.pod }}`).
3. Add the recording rule `namespace:container_restarts:increase15m` = restarts in 15 min summed
   per namespace.
4. Prometheus must have loaded the rules without errors.

## D9 – Crossplane Composition ⏱ 6 min

📖 Docs: [Patch & transform](https://docs.crossplane.io/latest/guides/function-patch-and-transform/)

The Composition `dr-app` creates a ConfigMap per `Workload` (XR `dr-apps/demo` exists: `size: large`,
`team: red`). Extend it:
1. `data.replicas`: `small` → `"1"`, `large` → `"3"` (from `spec.size`).
2. The ConfigMap gets the label `team` with the value of `spec.team`.
3. The ConfigMap `dr-apps/demo` must show both.

---

✅ Check: `./drills/1-modify-existing/verify.sh`
