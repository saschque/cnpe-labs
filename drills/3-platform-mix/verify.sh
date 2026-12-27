#!/usr/bin/env bash
# Checks drills D13–D18. Usage: ./drills/3-platform-mix/verify.sh [D13 D14 ...]
source "$(dirname "$0")/../../setup/lib.sh"
k() { kubectl "$@" 2>/dev/null; }
J() { jq -e "$1" >/dev/null; }          # J '<filter>' <<<"$json"

# ---------- D13 ----------
section "D13 Kustomize overlays"
if active; then
  K=/tmp/dr-kust
  cm() { k -n "$1" get cm ui-settings -o jsonpath="{.data.$2}"; }
  eq "dev: page_size 50" "50" cm dr-kust-dev page_size
  eq "prod: page_size 100" "100" cm dr-kust-prod page_size
  keep() { [[ $(cm dr-kust-dev page_size) == 50 && $(cm dr-kust-dev theme) == dark && $(cm dr-kust-prod page_size) == 100 && $(cm dr-kust-prod theme) == light ]]; }
  check "other keys unchanged (dev theme dark, prod theme light)" keep
  check "prod overlay builds page_size 100 (in the files, not only live)" bash -c "kubectl kustomize $K/overlays/prod | grep -q 'page_size: \"100\"'"
  check "base settings.yaml unchanged (page_size 20)" bash -c "grep -q 'page_size: \"20\"' $K/base/settings.yaml && kubectl kustomize $K/overlays/prod | grep -q 'page_size: \"100\"'"
  img() { k -n "$1" get deploy ui -o jsonpath='{.spec.template.spec.containers[0].image}'; }
  images() { [[ $(img dr-kust-prod) == nginx:1.27 && $(img dr-kust-dev) == nginx:1.27-alpine ]] && kubectl kustomize $K/overlays/prod | grep -q 'image: nginx:1.27$'; }
  check "prod runs nginx:1.27, dev stays nginx:1.27-alpine" images
  team() { local ns r; for ns in dr-kust-dev dr-kust-prod; do for r in deploy/ui cm/ui-settings svc/ui; do
    [[ $(k -n $ns get $r -o jsonpath='{.metadata.labels.team}') == web ]] || return 1; done; done; }
  check "label team=web on Deployment, ConfigMap and Service in both" team
  check "label set in the base, not per overlay" bash -c "grep -q 'team' $K/base/kustomization.yaml && ! grep -q 'team' $K/overlays/dev/kustomization.yaml $K/overlays/prod/kustomization.yaml"
  svc() { k -n dr-kust-dev get svc ui && k -n dr-kust-prod get svc ui && grep -q 'extra/service.yaml' $K/base/kustomization.yaml; }
  check "Service ui via base, exists in both" svc
fi

# ---------- D14 ----------
section "D14 Jaeger"
if active; then
  st() { k -n dr-jaeger get deploy "$1" -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="STATUS")].value}'; }
  check "/tmp/dr-jaeger/failing.txt names the failing service" bash -c "[[ \$(tr -d ' \n' </tmp/dr-jaeger/failing.txt) == checkoutapi ]]"
  eq "checkoutapi: STATUS 200" "200" st checkoutapi
  others() { [[ $(st checkoutapi) == 200 && $(st cartapi) == 200 && $(st orderapi) == 200 ]]; }
  check "other services unchanged" others
  F=/tmp/dr-jaeger/gold.json
  check "$F: valid JSON with exactly 5 traces" jq -e '.data | length == 5' "$F"
  check "all from orderapi" jq -e '[.data[].processes[].serviceName] | length > 0 and all(. == "orderapi")' "$F"
  check "all with tag customer.tier=gold" jq -e '[.data[].spans[] | [.tags[] | select(.key=="customer.tier") | .value][0]] | length > 0 and all(. == "gold")' "$F"
fi

# ---------- D15 ----------
section "D15 Argo Workflows"
if active; then
  wfs() { k -n argo get wf -l "workflows.argoproj.io/workflow-template=$1" -o json; }
  H=$(wfs dr-healthcheck); P=$(wfs dr-pipeline)
  check "dr-healthcheck counts the lines of /etc/passwd" bash -c "kubectl -n argo get workflowtemplate dr-healthcheck -o json | jq -e '[.spec.templates[].container | (.command // []) + (.args // [])] | tostring | test(\"/etc/passwd\\\\b\") and (test(\"passwdd\")|not)'"
  check "dr-healthcheck: exactly one workflow, Succeeded" J '.items | length == 1 and .[0].status.phase == "Succeeded"' <<<"$H"
  T=$(k -n argo get workflowtemplate dr-pipeline -o json)
  dep() { jq -c --arg t "$1" '[.spec.templates[].dag.tasks[]? | select(.name==$t) | (.dependencies // []) | sort][0]' <<<"$T"; }
  pl() { [[ $(dep lint) == '["checkout"]' && $(dep test) == '["checkout"]' ]]; }
  check "lint and test both run right after checkout (in parallel)" pl
  check "notify runs after lint and test" bash -c "[[ '$(dep notify)' == '[\"lint\",\"test\"]' ]]"
  check "parameter branch (default main), checkout prints it" J '(any(.spec.arguments.parameters[]?; .name=="branch" and .value=="main")) and any(.spec.templates[].dag.tasks[]?; .name=="checkout" and (tostring|test("workflow.parameters.branch")))' <<<"$T"
  check "file /tmp/dr-wf/pipeline.yaml was updated" grep -q 'workflow.parameters.branch' /tmp/dr-wf/pipeline.yaml
  check "dr-pipeline: exactly one workflow, Succeeded, branch=release" J '.items | length == 1 and .[0].status.phase == "Succeeded" and any(.[0].spec.arguments.parameters[]?; .name=="branch" and .value=="release")' <<<"$P"
fi

# ---------- D16 ----------
section "D16 Crossplane"
if active; then
  eq "WebApp shop in dr-webapps: replicas 2" "2" k -n dr-webapps get webapp shop -o jsonpath='{.spec.replicas}'
  eq "Deployment shop runs 2 ready replicas" "2" k -n dr-webapps get deploy shop -o jsonpath='{.status.readyReplicas}'
  C=$(k get composition dr-webapp -o json)
  check "Composition patches spec.replicas" J 'any(.spec.pipeline[].input.resources[] | select(.base.kind=="Deployment") | .patches[]; .fromFieldPath=="spec.replicas" and .toFieldPath=="spec.replicas")' <<<"$C"
  check "Composition has a PodDisruptionBudget" J '[.spec.pipeline[].input.resources[] | select(.base.kind=="PodDisruptionBudget")] | length == 1' <<<"$C"
  check "file /tmp/dr-xp/composition.yaml was updated" bash -c "grep -q 'PodDisruptionBudget' /tmp/dr-xp/composition.yaml && grep -q 'fromFieldPath: *spec.replicas' /tmp/dr-xp/composition.yaml"
  B=$(k -n dr-webapps get pdb shop -o json)
  check "PDB shop: minAvailable 1, selects the shop pods" J '(.spec.minAvailable|tostring)=="1" and .spec.selector.matchLabels.app=="shop" and .status.expectedPods==2' <<<"$B"
fi

# ---------- D17 ----------
section "D17 Prometheus"
if active; then
  check "/tmp/dr-prom/error.txt: the scrape error" grep -q 'server returned HTTP status 404 Not Found' /tmp/dr-prom/error.txt
  eq "ServiceMonitor gateway scrapes /metrics" "/metrics" k -n dr-prom get servicemonitor gateway -o jsonpath='{.spec.endpoints[0].path}'
  ups() { kubectl get --raw '/api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy/api/v1/query?query=count(up%7Bnamespace%3D%22dr-prom%22%7D%3D%3D1)' 2>/dev/null | jq -r '.data.result[0].value[1] // "0"'; }
  eq "both gateway targets are up (may take ~30 s)" "2" ups
  check "/tmp/dr-prom/up.txt contains the query result 2" bash -c "grep -qE '(^|[^0-9])2([^0-9]|$)' /tmp/dr-prom/up.txt"
fi

# ---------- D18 ----------
section "D18 Argo CD ApplicationSet"
if active; then
  S=$(k -n argocd get applicationset dr-web -o json)
  check "ApplicationSet dr-web with a list generator" J 'any(.spec.generators[]; .list)' <<<"$S"
  app() { k -n argocd get app "$1" -o json; }
  D=$(app dr-web-dev); P=$(app dr-web-prod)
  check "dr-web-dev: path guestbook → namespace dr-web-dev" J '.spec.source.path=="guestbook" and .spec.destination.namespace=="dr-web-dev"' <<<"$D"
  check "dr-web-prod: path kustomize-guestbook → namespace dr-web-prod" J '.spec.source.path=="kustomize-guestbook" and .spec.destination.namespace=="dr-web-prod"' <<<"$P"
  check "both generated by the ApplicationSet" bash -c "for a in dr-web-dev dr-web-prod; do kubectl -n argocd get app \$a -o json | jq -e 'any(.metadata.ownerReferences[]?; .kind==\"ApplicationSet\" and .name==\"dr-web\")' >/dev/null || exit 1; done"
  check "same repo, revision and sync policy as before" bash -c "for a in dr-web-dev dr-web-prod; do kubectl -n argocd get app \$a -o json | jq -e '.spec.source.repoURL==\"https://github.com/argoproj/argocd-example-apps.git\" and .spec.source.targetRevision==\"HEAD\" and .spec.syncPolicy.automated.prune==true and .spec.syncPolicy.automated.selfHeal==true and (.spec.syncPolicy.syncOptions|index(\"CreateNamespace=true\"))' >/dev/null || exit 1; done"
  check "both Synced and Healthy" bash -c "for a in dr-web-dev dr-web-prod; do kubectl -n argocd get app \$a -o json | jq -e '.status.sync.status==\"Synced\" and .status.health.status==\"Healthy\"' >/dev/null || exit 1; done"
  gone() { [[ -n "$S" ]] && ! k -n argocd get app dr-web >/dev/null; }
  check "old Application dr-web removed" gone
fi

summary
