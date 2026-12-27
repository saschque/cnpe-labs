# Solutions – Drills 3 (platform tools mix)

## D13 – Kustomize overlays

```bash
cd /tmp/dr-kust
find . -type f | sort
k kustomize overlays/prod             # full result before changing anything
```
dev already has a ConfigMap patch – extend it:
```yaml
# overlays/dev/settings.yaml
data:
  theme: dark
  page_size: "50"        # ADD
```
prod has **no** ConfigMap patch yet → new file **and** entry under `patches:`; the image via `images:`:
```yaml
# overlays/prod/settings.yaml (NEW)
apiVersion: v1
kind: ConfigMap
metadata:
  name: ui-settings
data:
  page_size: "100"       # only what changes
```
```yaml
# overlays/prod/kustomization.yaml
patches:
  - path: replicas.yaml
  - path: settings.yaml  # ADD
images:                  # ADD
  - name: nginx
    newTag: "1.27"
```
```yaml
# base/kustomization.yaml
resources:
  - settings.yaml
  - deployment.yaml
  - extra/service.yaml   # ADD
labels:                  # ADD – without includeSelectors the selectors stay unchanged
  - pairs:
      team: web
```
(`commonLabels: {team: web}` also works, but it changes the Deployment selector too – an existing
Deployment then can't be updated, because `spec.selector` is immutable.)
```bash
k diff -k overlays/dev;  k apply -k overlays/dev
k diff -k overlays/prod; k apply -k overlays/prod
```

## D14 – Jaeger

UI: for each service "Find Traces" → the red ones are errors (`checkoutapi`). Tags filter for task 2:
service `orderapi`, Tags `customer.tier=gold`, Limit Results `5`.

The same via the API:
```bash
k -n dr-jaeger port-forward svc/jaeger 16686 &
curl -s localhost:16686/api/services
curl -s 'localhost:16686/api/traces?service=checkoutapi&limit=1' | grep -o '"http.status_code"[^}]*'
```
```bash
echo checkoutapi > /tmp/dr-jaeger/failing.txt
k -n dr-jaeger set env deploy/checkoutapi STATUS=200
curl -s 'localhost:16686/api/traces?service=orderapi&limit=5&tags=%7B%22customer.tier%22%3A%22gold%22%7D' > /tmp/dr-jaeger/gold.json
jq '.data | length' /tmp/dr-jaeger/gold.json      # 5
```
`tags` is URL-encoded JSON: `{"customer.tier":"gold"}`. "Download Results" in the UI works too – the file
then lands where the browser runs.

## D15 – Argo Workflows

```bash
argo -n argo list
argo -n argo logs @latest                       # wc: /etc/passwdd: No such file or directory
k -n argo edit workflowtemplate dr-healthcheck  # passwdd → passwd
argo -n argo submit --from workflowtemplate/dr-healthcheck --wait
argo -n argo delete <failed-healthcheck-workflow>
```
`/tmp/dr-wf/pipeline.yaml`:
```yaml
spec:
  entrypoint: main
  arguments:                         # ADD
    parameters:
      - name: branch
        value: main
  templates:
    - name: main
      dag:
        tasks:
          - name: checkout
            template: say
            arguments:
              parameters: [{name: text, value: "checkout {{workflow.parameters.branch}}"}]
          - name: lint
            dependencies: [checkout]
            # ...
          - name: test
            dependencies: [checkout]  # was: [lint]
            # ...
          - name: notify
            dependencies: [lint, test] # was: [test]
            # ...
```
```bash
k apply -f /tmp/dr-wf/pipeline.yaml
argo -n argo submit --from workflowtemplate/dr-pipeline -p branch=release --wait
argo -n argo get @latest                        # lint + test started at the same time
```
DAG vs. steps: in a DAG, parallel = same `dependencies`; in `steps`, parallel = same inner list (`- - a` / `  - b`).

## D16 – Crossplane

```yaml
apiVersion: dr.example.org/v1alpha1
kind: WebApp
metadata:
  name: shop
  namespace: dr-webapps
spec:
  replicas: 2
```
`/tmp/dr-xp/composition.yaml` – Deployment patches:
```yaml
              - fromFieldPath: spec.replicas      # ADD
                toFieldPath: spec.replicas
```
New resource (same pattern as the Service):
```yaml
          - name: pdb
            base:
              apiVersion: policy/v1
              kind: PodDisruptionBudget
              spec:
                minAvailable: 1
                selector:
                  matchLabels: {}
            patches:
              - fromFieldPath: metadata.namespace
                toFieldPath: metadata.namespace
              - fromFieldPath: metadata.name
                toFieldPath: metadata.name
              - fromFieldPath: metadata.name
                toFieldPath: spec.selector.matchLabels.app
            readinessChecks:
              - type: None
```
```bash
k apply -f /tmp/dr-xp/composition.yaml
k -n dr-webapps get webapp,deploy,svc,pdb       # shop 2/2, PDB ALLOWED DISRUPTIONS 1
```

## D17 – Prometheus

Status → Target health → `serviceMonitor/dr-prom/gateway/0` is red:
```bash
echo 'server returned HTTP status 404 Not Found' > /tmp/dr-prom/error.txt
k -n dr-prom get servicemonitor gateway -o yaml | grep path     # /metric – typo
k -n dr-prom patch servicemonitor gateway --type=json -p '[{"op":"replace","path":"/spec/endpoints/0/path","value":"/metrics"}]'
```
After ~30 s both targets are up. Query `count(up{namespace="dr-prom"} == 1)` → `2`:
```bash
echo 2 > /tmp/dr-prom/up.txt
```

## D18 – Argo CD ApplicationSet

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: dr-web
  namespace: argocd
spec:
  goTemplate: true
  generators:
    - list:
        elements:
          - {env: dev, path: guestbook}
          - {env: prod, path: kustomize-guestbook}
  template:
    metadata:
      name: 'dr-web-{{.env}}'
    spec:
      project: default
      source:
        repoURL: https://github.com/argoproj/argocd-example-apps.git
        targetRevision: HEAD
        path: '{{.path}}'
      destination:
        server: https://kubernetes.default.svc
        namespace: 'dr-web-{{.env}}'
      syncPolicy:
        automated: {prune: true, selfHeal: true}
        syncOptions: [CreateNamespace=true]
```
```bash
k apply -f appset.yaml
k -n argocd delete app dr-web
k -n argocd get applicationset,app
```
Without `goTemplate: true` the placeholders are `{{env}}` / `{{path}}` (fasttemplate).
