#!/usr/bin/env bash
# Scoring for mock exam 2 (partial credit per sub-check, see part() in setup/exam-lib.sh)
source "$(dirname "$0")/../../setup/exam-lib.sh"

cache() { printf 'apiVersion: cache.m2.io/v1alpha1\nkind: Cache\nmetadata: {name: verify-%s, namespace: %s}\nspec: {size: %s}\n' "$2" "$1" "$2"; }
env_obj() { printf 'apiVersion: platform.m2.io/v1\nkind: Environment\nmetadata: {name: verify-%s}\nspec: %s\n' "$1" "$2"; }

# ---------- 1 Batch pool (5) ----------
on_pool_only() { local n; n=$(jp -n m2-batch get pods -l app=cruncher --field-selector=status.phase=Running -o jsonpath='{.items[*].spec.nodeName}')
  [[ $(wc -w <<<"$n") -ge 2 && $(tr ' ' '\n' <<<"$n" | sort -u) == cnpe-worker ]]; }
t1() { local d; d=$(k -n m2-batch get deploy cruncher -o json)
  part 1 "Deployment cruncher (pause image, 2 replicas)" jq -e '.spec.replicas==2 and (.spec.template.spec.containers[0].image|test("pause"))' <<<"$d"
  part 1 "toleration workload=batch:NoSchedule" jq -e '[.spec.template.spec.tolerations[]? | select(.key=="workload" and .effect=="NoSchedule" and (.value=="batch" or .operator=="Exists"))] | length>0' <<<"$d"
  part 1 "pinned to pool=batch (nodeSelector/affinity)" jq -e '.spec.template.spec | (.nodeSelector.pool=="batch") or (.affinity.nodeAffinity|tostring|test("pool"))' <<<"$d"
  part 2 "2 running pods, all on cnpe-worker" on_pool_only; }

# ---------- 2 PriorityClass + PDB (5) ----------
t2() { part 2 "PriorityClass m2-high value 100000" is 100000 "$(jp get priorityclass m2-high -o jsonpath='{.value}')"
  part 1 "web uses m2-high" is m2-high "$(jp -n m2-shop get deploy web -o jsonpath='{.spec.template.spec.priorityClassName}')"
  part 2 "PDB web-pdb: maxUnavailable 1 for app=web" jq -e '(.spec.maxUnavailable==1 or .spec.maxUnavailable=="1") and .spec.selector.matchLabels.app=="web"' <<<"$(k -n m2-shop get pdb web-pdb -o json)"; }

# ---------- 3 LimitRange ratio + quota (5) ----------
t3() { part 3 "LimitRange m2-ratio: container memory ratio 2" jq -e '[.spec.limits[] | select(.type=="Container" and (.maxLimitRequestRatio.memory|tostring)=="2")] | length>0' <<<"$(k -n m2-shop get limitrange m2-ratio -o json)"
  part 2 "quota m2-no-besteffort: scope BestEffort, pods 0" jq -e '(((.spec.scopes // []) | index("BestEffort")) or ([.spec.scopeSelector.matchExpressions[]? | select(.scopeName=="BestEffort" and .operator=="Exists")] | length>0)) and .spec.hard.pods=="0"' <<<"$(k -n m2-shop get quota m2-no-besteffort -o json)"; }

# ---------- 4 ApplicationSet (5) ----------
t4() { local s apps; s=$(k -n argocd get applicationset m2-dirs -o json)
  apps=$(k -n argocd get app -o json | jq '[.items[] | select(.metadata.ownerReferences[]?.name=="m2-dirs")]')
  part 1 "ApplicationSet m2-dirs with Git directory generator" jq -e '[.spec.generators[] | .. | objects | select(.directories)] | length>0' <<<"$s"
  part 1 "exactly m2-helm-guestbook + m2-kustomize-guestbook" jq -e '[.[].metadata.name] | sort == ["m2-helm-guestbook","m2-kustomize-guestbook"]' <<<"$apps"
  part 1 "destination m2-<dir>, CreateNamespace, auto-sync" jq -e 'length==2 and all(.[]; .spec.destination.namespace==.metadata.name and .spec.syncPolicy.automated!=null and (.spec.syncPolicy.syncOptions//[]|index("CreateNamespace=true")))' <<<"$apps"
  part 2 "both Applications Synced" jq -e 'length==2 and all(.[]; .status.sync.status=="Synced")' <<<"$apps"; }

# ---------- 5 AppProject + Application (5) ----------
t5() { local p a; p=$(k -n argocd get appproject m2-team -o json); a=$(k -n argocd get app m2-gb -o json)
  part 1 "project allows only repo argocd-example-apps" jq -e '.spec.sourceRepos|length==1 and (.[0]|test("argocd-example-apps"))' <<<"$p"
  part 1 "project allows only m2-team-* (in-cluster)" jq -e '.spec.destinations|length==1 and .[0].namespace=="m2-team-*"' <<<"$p"
  part 1 "m2-gb: project m2-team, path guestbook, ns m2-team-gb" jq -e '.spec.project=="m2-team" and .spec.source.path=="guestbook" and .spec.destination.namespace=="m2-team-gb"' <<<"$a"
  part 2 "m2-gb Synced/Healthy" jq -e '.status.sync.status=="Synced" and .status.health.status=="Healthy"' <<<"$a"; }

# ---------- 6 Flux with patch (5) ----------
t6() { local ks; ks=$(k get kustomizations.kustomize.toolkit.fluxcd.io -A -o json | jq '[.items[] | select(.metadata.name=="m2-podinfo")][0]')
  part 1 "Kustomization m2-podinfo: ./kustomize from m2-podinfo" jq -e '(.spec.path|ltrimstr("./"))=="kustomize" and .spec.sourceRef.name=="m2-podinfo"' <<<"$ks"
  part 1 "patch for the HPA podinfo" jq -e '.spec.patches|tostring|test("minReplicas")' <<<"$ks"
  part 1 "Kustomization Ready" jq -e '[.status.conditions[]? | select(.type=="Ready" and .status=="True")] | length>0' <<<"$ks"
  part 2 "HPA m2-flux/podinfo minReplicas 3" is 3 "$(jp -n m2-flux get hpa podinfo -o jsonpath='{.spec.minReplicas}')"; }

# ---------- 7 Tekton when/finally (5) ----------
t7() { local p r; p=$(k -n ci get pipeline m2-release -o json)
  r=$(k -n ci get pipelinerun -o json | jq '[.items[] | select(.spec.pipelineRef.name=="m2-release")]')
  part 1 "param run-tests default \"true\"" jq -e '[.spec.params[] | select(.name=="run-tests" and .default=="true")] | length>0' <<<"$p"
  part 1 "build → test (when run-tests=true) → package" jq -e '([.spec.tasks[].name] | contains(["build","test","package"])) and ([.spec.tasks[] | select(.name=="test") | .when[]? | select(.input|test("params.run-tests"))] | length>0)' <<<"$p"
  part 1 "finally task cleanup" jq -e '[.spec.finally[]?.name] | index("cleanup")' <<<"$p"
  part 2 "successful run with test skipped" jq -e '[.[] | select(.status.conditions[0].status=="True" and ([.status.skippedTasks[]?.name] | index("test")))] | length>0' <<<"$r"; }

# ---------- 8 Argo fan-out (5) ----------
t8() { local t; t=$(k -n argo get workflowtemplate m2-fanout -o json)
  part 2 "step process withItems eu/us/asia" jq -e '[.spec.templates[].steps[]?[]? | select(.name=="process" and .withItems==["eu","us","asia"])] | length>0' <<<"$t"
  part 1 "then step summary" jq -e '[.spec.templates[] | select(.steps) | [.steps[] | [.[].name]] | (map(index("process")!=null)|index(true)) as $p | (map(index("summary")!=null)|index(true)) as $s | $p!=null and $s!=null and $s>$p] | any' <<<"$t"
  part 2 "workflow Succeeded" jq -e '[.items[] | select(.spec.workflowTemplateRef.name=="m2-fanout" and .status.phase=="Succeeded")] | length>0' <<<"$(k -n argo get wf -o json)"; }

# ---------- 9 CRD with CEL (7) ----------
cel_rejects() { local out; out=$(env_obj noappr '{tier: prod, owner: x}' | kubectl apply --dry-run=server -f - 2>&1) && return 1
  ! grep -qiE 'no matches|not found' <<<"$out"; }
t9() { local c; c=$(k get crd environments.platform.m2.io -o json)
  part 1 "cluster-scoped CRD Environment v1" jq -e '.spec.scope=="Cluster" and .spec.names.kind=="Environment" and ([.spec.versions[].name]|index("v1"))' <<<"$c"
  part 1 "tier required, enum dev|prod" jq -e '.spec.versions[0].schema.openAPIV3Schema.properties.spec | (.required|index("tier")) and (.properties.tier.enum|sort==["dev","prod"])' <<<"$c"
  part 1 "owner required" jq -e '.spec.versions[0].schema.openAPIV3Schema.properties.spec.required|index("owner")' <<<"$c"
  part 2 "prod without approvedBy rejected (CEL)" cel_rejects
  part 1 "dev without approvedBy allowed" accepts <<<"$(env_obj dev '{tier: dev, owner: x}')"
  part 1 "checkout-prod (team-red, approvedBy cto)" jq -e '.spec.tier=="prod" and .spec.owner=="team-red" and .spec.approvedBy=="cto"' <<<"$(k get environments.platform.m2.io checkout-prod -o json)"; }

# ---------- 10 Crossplane map transform (9) ----------
t10() { local c cms; c=$(k -n m2-shop get caches.cache.m2.io sessions -o json)
  cms=$(k -n m2-shop get cm -o json | jq '[.items[] | select(.metadata.labels["crossplane.io/composite"]=="sessions")]')
  part 1 "Composition cache-cm for Cache" is Cache "$(jp get composition cache-cm -o jsonpath='{.spec.compositeTypeRef.kind}')"
  part 1 "map small→256Mi in the Composition" grep -q 256Mi <<<"$(k get composition cache-cm -o json)"
  part 1 "cache sessions (size large)" jq -e '.spec.size=="large"' <<<"$c"
  part 2 "ConfigMap data.memory 1Gi + engine redis" jq -e '[.[] | select(.data.memory=="1Gi" and .data.engine=="redis")] | length>0' <<<"$cms"
  part 2 "ConfigMap named sessions" jq -e '[.[] | select(.metadata.name=="sessions")] | length>0' <<<"$cms"
  part 2 "cache Ready" jq -e '[.status.conditions[]? | select(.type=="Ready" and .status=="True")] | length>0' <<<"$c"; }

# ---------- 11 RBAC platform API (4) ----------
dev_can() { is yes "$(k auth can-i "$1" "$2" -n m2-shop --as=u --as-group=m2-devs)"; }
caches_rw() { dev_can get caches.cache.m2.io && dev_can list caches.cache.m2.io && dev_can delete caches.cache.m2.io; }
cm_ro() { dev_can list configmaps && ! dev_can create configmaps && ! dev_can delete configmaps; }
t11() { part 1 "m2-devs can create caches" dev_can create caches.cache.m2.io
  part 1 "m2-devs can read + delete caches" caches_rw
  part 1 "m2-devs can read ConfigMaps" dev_can list configmaps
  part 1 "m2-devs cannot change ConfigMaps" cm_ro; }

# ---------- 12 Kyverno guardrail (5) ----------
large_rejected() { cache m2-dev large | rejected_by m2-no-large-in-dev; }
# the "allowed" checks only count if the policy rejects at all
small_ok() { large_rejected && cache m2-dev small | accepts; }
other_ns_ok() { large_rejected && cache m2-shop large | accepts; }
t12() { part 1 "ClusterPolicy m2-no-large-in-dev (Enforce)" kyv_enforce m2-no-large-in-dev
  part 2 "large cache in m2-dev rejected" large_rejected
  part 1 "small cache in m2-dev allowed" small_ok
  part 1 "large cache outside env=dev allowed" other_ns_ok; }

# ---------- 13 Incident (7) ----------
no_restarts() { [[ $(k -n m2-incident get pods -l app=api -o json | jq '[.items[] | select(.metadata.deletionTimestamp==null) | .status.containerStatuses[0].restartCount] | max // 99') -le 1 ]]; }
stable() { no_restarts && is 2 "$(jp -n m2-incident get deploy api -o jsonpath='{.status.readyReplicas}')" &&
  ! jq -e '.spec.template.spec.containers[0].livenessProbe.httpGet.path=="/healthz"' <<<"$(k -n m2-incident get deploy api -o json)"; }
t13() { part 3 "2 api pods Ready (memory request fixed)" is 2 "$(jp -n m2-incident get deploy api -o jsonpath='{.status.readyReplicas}')"
  part 4 "no restarts (liveness probe fixed)" stable; }

# ---------- 14 SLO alert (6) ----------
t14() { local r; r=$(k -n monitoring get prometheusrule m2-slo -o json | jq '[.spec.groups[].rules[]]')
  part 2 "record sli:m2_api_errors:ratio_rate5m (5xx / all, m2-shop, 5m)" jq -e '[.[] | select(.record=="sli:m2_api_errors:ratio_rate5m") | .expr | test("http_requests_total") and test("m2-shop") and test("5") and test("\\[5m\\]") and test("/")] | any' <<<"$r"
  # functional: a real ratio (~0.03), not 1 per series (missing sum)
  part 1 "5m ratio evaluates to one value well below 1 (sum / sum; ~2 min after apply)" jq -e '.data.result | length==1 and (.[0].value[1]|tonumber) > 0 and (.[0].value[1]|tonumber) < 0.5' <<<"$(prom_query 'sli:m2_api_errors:ratio_rate5m')"
  part 1 "record sli:m2_api_errors:ratio_rate1h (1h)" jq -e '[.[] | select(.record=="sli:m2_api_errors:ratio_rate1h") | .expr | test("\\[1h\\]")] | any' <<<"$r"
  part 1 "alert M2ErrorBudgetBurn severity critical" jq -e '[.[] | select(.alert=="M2ErrorBudgetBurn" and .labels.severity=="critical")] | any' <<<"$r"
  part 1 "alert uses both rates > 14.4 × 0.001" jq -e '[.[] | select(.alert=="M2ErrorBudgetBurn") | .expr | test("ratio_rate5m") and test("ratio_rate1h") and test("and") and (test("14\\.4") or test("0\\.0144"))] | any' <<<"$r"; }

# ---------- 15 OTel Collector (7) ----------
otlp_ok() { grep -q 'jaeger.observability:4317' <<<"$1" && grep -qE 'insecure: *true' <<<"$1" && grep -qE 'exporters:.*debug' <<<"$1"; }
t15() { local cfg; cfg=$(jp -n m2-otel get cm otel-collector-config -o jsonpath='{.data.config\.yaml}')
  part 3 "collector running" is 1 "$(jp -n m2-otel get deploy otel-collector -o jsonpath='{.status.availableReplicas}')"
  part 2 "service otlp-grpc → targetPort 4317" is 4317 "$(jp -n m2-otel get svc otel-collector -o jsonpath='{.spec.ports[?(@.name=="otlp-grpc")].targetPort}')"
  part 2 "otlp exporter to jaeger.observability:4317 (insecure) + debug" otlp_ok "$cfg"; }

# ---------- 16 Kyverno podSecurity (8) ----------
root_pod() { printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: verify-root, namespace: m2-secure}\nspec:\n  containers: [{name: c, image: "nginx:1.27"}]\n'; }
t16() { part 1 "ClusterPolicy m2-restricted: podSecurity restricted" jq -e '[.spec.rules[] | select(.validate.podSecurity.level=="restricted")] | length>0' <<<"$(k get clusterpolicy m2-restricted -o json)"
  part 1 "m2-restricted in Enforce mode" kyv_enforce m2-restricted
  part 2 "root pod in m2-secure rejected by m2-restricted" rejected_by m2-restricted <<<"$(root_pod)"
  part 4 "app rolled out successfully" k -n m2-secure rollout status deploy app --timeout=10s; }

# ---------- 17 RBAC audit (7) ----------
OLDCI=system:serviceaccount:m2-shop:old-ci
has_edit() { is yes "$(k auth can-i create deployments -n m2-shop --as=$OLDCI)"; }
# the "no longer" checks only count once old-ci has its new edit binding
not_admin() { has_edit && is no "$(k auth can-i list secrets -A --as=$OLDCI)"; }
only_shop() { has_edit && is no "$(k auth can-i create deployments -n default --as=$OLDCI)"; }
t17() { part 1 "m2-shop/old-ci in /tmp/m2-admins.txt" grep -qx 'm2-shop/old-ci' /tmp/m2-admins.txt
  part 1 "m2-batch/backup-agent in /tmp/m2-admins.txt" grep -qx 'm2-batch/backup-agent' /tmp/m2-admins.txt
  part 2 "old-ci no longer cluster-admin" not_admin
  part 2 "old-ci has edit in m2-shop" has_edit
  part 1 "old-ci has no edit outside m2-shop" only_shop; }

run_exam "5:Batch pool" "5:PriorityClass + PDB" "5:LimitRange ratio + quota" "5:ApplicationSet Git dirs" \
  "5:AppProject + Application" "5:Flux with HPA patch" "5:Tekton when/finally" "5:Argo fan-out" \
  "7:CRD with CEL" "9:Crossplane map transform" "4:RBAC platform API" "5:Kyverno guardrail" \
  "7:Incident api" "6:SLO alert" "7:OTel Collector fixed" "8:Kyverno podSecurity + fix" "7:RBAC audit"
