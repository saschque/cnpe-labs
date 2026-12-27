#!/usr/bin/env bash
# Checks the drills. Usage: ./drills/1-modify-existing/verify.sh [D1 D2 ...]
source "$(dirname "$0")/../../setup/lib.sh"
k() { kubectl "$@" 2>/dev/null; }
J() { jq -e "$1" >/dev/null; }          # J '<filter>' <<<"$json"

# ---------- D1 ----------
section "D1 Argo WorkflowTemplate"
if active; then
  T=$(k -n argo get workflowtemplate dr-build -o json)
  W=$(k -n argo get wf -o json | jq '[.items[] | select(.spec.workflowTemplateRef.name=="dr-build")]')
  check "parameter version (default 1.0)" J 'any(.spec.arguments.parameters[]?; .name=="version" and (.value=="1.0" or .default=="1.0"))' <<<"$T"
  check "lint + test parallel, then package" J 'any(.spec.templates[] | select(.steps); [.steps[] | [.[].name] | sort] == [["lint","test"],["package"]])' <<<"$T"
  check "package prints the version" J 'any(.spec.templates[].steps[]?[]?; .name=="package" and (tostring|test("workflow.parameters.version")))' <<<"$T"
  check "template echo: retryStrategy limit 3" J 'any(.spec.templates[]; .name=="echo" and (.retryStrategy.limit|tostring)=="3")' <<<"$T"
  check "run with version=2.0 Succeeded" J 'any(.[]; .status.phase=="Succeeded" and any(.spec.arguments.parameters[]?; .name=="version" and .value=="2.0"))' <<<"$W"
fi

# ---------- D2 ----------
section "D2 Tekton pipeline"
if active; then
  P=$(k -n ci get pipeline dr-release -o json)
  R=$(k -n ci get pipelinerun -o json | jq '[.items[] | select(.spec.pipelineRef.name=="dr-release")]')
  check "parameter env (default dev)" J 'any(.spec.params[]?; .name=="env" and .default=="dev")' <<<"$P"
  check "deploy prints deploy to \$(params.env)" J 'any(.spec.tasks[]; .name=="deploy" and (.params|tostring|test("deploy to \\$\\(params.env\\)")))' <<<"$P"
  check "deploy only for staging/prod (when … in)" J 'any(.spec.tasks[] | select(.name=="deploy") | .when[]?; (.input|test("params.env")) and .operator=="in" and (.values|sort)==["prod","staging"])' <<<"$P"
  check "finally task notify prints done" J 'any(.spec.finally[]?; .name=="notify" and .taskRef.name=="dr-say" and (.params|tostring|test("done")))' <<<"$P"
  check "run with env=staging succeeded, deploy ran" J 'any(.[]; .status.conditions[0].status=="True" and any(.spec.params[]?; .name=="env" and .value=="staging") and any(.status.childReferences[]?; .pipelineTaskName=="deploy"))' <<<"$R"
fi

# ---------- D3 ----------
section "D3 Argo CD Application"
if active; then
  A=$(k -n argocd get app dr-guestbook -o json)
  check "auto-sync with prune + selfHeal" J '.spec.syncPolicy.automated | .prune==true and .selfHeal==true' <<<"$A"
  check "CreateNamespace=true" J '.spec.syncPolicy.syncOptions // [] | index("CreateNamespace=true")' <<<"$A"
  check "path helm-guestbook" J '.spec.source.path=="helm-guestbook"' <<<"$A"
  check "Helm replicaCount 2" J '.spec.source.helm | (.valuesObject.replicaCount==2) or any(.parameters[]?; .name=="replicaCount" and .value=="2") or ((.values // "")|test("replicaCount: *2"))' <<<"$A"
  check "Synced/Healthy" J '.status.sync.status=="Synced" and .status.health.status=="Healthy"' <<<"$A"
  eq "guestbook in dr-gb has 2 ready replicas" "2" k -n dr-gb get deploy -o jsonpath='{.items[0].status.readyReplicas}'
fi

# ---------- D4 ----------
section "D4 Flux Kustomization"
if active; then
  K=$(k -n flux-system get kustomizations.kustomize.toolkit.fluxcd.io dr-podinfo -o json)
  check "resumed" J '.spec.suspend != true' <<<"$K"
  check "interval 2m" J '.spec.interval=="2m" or .spec.interval=="2m0s"' <<<"$K"
  check "Ready" J 'any(.status.conditions[]?; .type=="Ready" and .status=="True")' <<<"$K"
  eq "Deployment dr-flux/podinfo has label team=platform" "platform" k -n dr-flux get deploy podinfo -o jsonpath='{.metadata.labels.team}'
fi

# ---------- D5 ----------
section "D5 Kyverno policy"
if active; then
  deploy() {   # deploy <ns> [owner] → server-side dry-run of a Deployment
    kubectl -n "$1" create deploy dr-test --image=nginx:1.27 --dry-run=client -o json |
      jq --arg o "${2:-}" 'if $o != "" then .metadata.labels.owner=$o else . end' | kubectl apply --dry-run=server -f - 2>&1; }
  check "without owner in dr-prod: rejected" bash -c "$(declare -f deploy); deploy dr-prod | grep -q dr-require-owner"
  check "rejection message 'owner label required'" bash -c "$(declare -f deploy); deploy dr-prod | grep -q 'owner label required'"
  # the "allowed" checks only count once the policy rejects at all
  check "with owner in dr-prod: allowed" bash -c "$(declare -f deploy); deploy dr-prod | grep -q dr-require-owner && deploy dr-prod alice | grep -q 'created (server dry run)'"
  check "without owner in dr-dev: allowed" bash -c "$(declare -f deploy); deploy dr-prod | grep -q dr-require-owner && deploy dr-dev | grep -q 'created (server dry run)'"
fi

# ---------- D6 ----------
section "D6 Pod Security"
if active; then
  d6() { echo "$(k get ns dr-secure -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')/$(k -n dr-secure get deploy web -o jsonpath='{.status.readyReplicas}')"; }
  eq "web has 1 ready pod, namespace still enforces restricted" "restricted/1" d6
fi

# ---------- D7 ----------
section "D7 RBAC"
if active; then
  can() { [[ $(kubectl auth can-i "$@" -n dr-ci --as=system:serviceaccount:dr-ci:builder 2>/dev/null | cut -d' ' -f1) == yes ]]; }
  check "Role builder was extended (configmaps)" bash -c "kubectl -n dr-ci get role builder -o json | jq -e 'tostring|test(\"configmaps\")'"
  check "can create + delete configmaps" bash -c "$(declare -f can); can create configmaps && can delete configmaps"
  check "can read pod logs" bash -c "$(declare -f can); can get pods --subresource=log"
  check "can patch deployment api" bash -c "$(declare -f can); can patch deployments/api"
  check "cannot patch other deployments" bash -c "$(declare -f can); can patch deployments/api && ! can patch deployments/other"
  check "still no secrets" bash -c "$(declare -f can); can create configmaps && ! can get secrets"
fi

# ---------- D8 ----------
section "D8 PrometheusRule"
if active; then
  R=$(k -n monitoring get prometheusrule dr-rules -o json | jq '[.spec.groups[].rules[]]')
  check "alert: > 3 restarts in 15m" J 'any(.[]; .alert=="DrHighRestarts" and (.expr|test("\\[15m\\]") and test(">\\s*3\\b")))' <<<"$R"
  check "for: 5m" J 'any(.[]; .alert=="DrHighRestarts" and .for=="5m")' <<<"$R"
  check "severity warning + summary with {{ \$labels.pod }}" J 'any(.[]; .alert=="DrHighRestarts" and .labels.severity=="warning" and (.annotations.summary // ""|test("\\$labels.pod")))' <<<"$R"
  check "recording rule namespace:container_restarts:increase15m" J 'any(.[]; .record=="namespace:container_restarts:increase15m" and (.expr|test("sum") and test("namespace") and test("\\[15m\\]")))' <<<"$R"
  rules_ok() { kubectl get --raw /api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy/api/v1/rules |
    jq -e '[.data.groups[].rules[] | select(.name=="DrHighRestarts" or .name=="namespace:container_restarts:increase15m")] | length==2 and all(.health!="err")'; }
  check "Prometheus loaded both rules (may take ~1 min)" rules_ok
fi

# ---------- D9 ----------
section "D9 Crossplane Composition"
if active; then
  eq "ConfigMap demo: data.replicas = 3" "3" k -n dr-apps get cm demo -o jsonpath='{.data.replicas}'
  eq "ConfigMap demo: label team = red" "red" k -n dr-apps get cm demo -o jsonpath='{.metadata.labels.team}'
  check "map also covers small → 1" bash -c "kubectl get composition dr-app -o json | jq -e '[.. | objects | select(.type==\"map\") | .map.small] | index(\"1\")'"
fi

summary
