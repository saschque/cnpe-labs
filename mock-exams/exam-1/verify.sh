#!/usr/bin/env bash
# Scoring for mock exam 1 (partial credit per sub-check, see part() in setup/exam-lib.sh)
source "$(dirname "$0")/../../setup/exam-lib.sh"
NS=mx-team-red

# ---------- helpers ----------
prom_query() {   # prints the JSON result of an instant query
  local q; q=$(jq -rn --arg q "$1" '$q|@uri')
  k get --raw "/api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy/api/v1/query?query=$q"
}

# ---------- 1 Quota + LimitRange (4) ----------
t1() { local q lr
  q=$(k -n $NS get quota red-quota -o json); lr=$(k -n $NS get limitrange red-defaults -o json)
  part 1 "quota requests.cpu 3 / requests.memory 6Gi" jq -e '.spec.hard["requests.cpu"]=="3" and .spec.hard["requests.memory"]=="6Gi"' <<<"$q"
  part 1 "quota pods 15" jq -e '.spec.hard.pods=="15"' <<<"$q"
  part 1 "LimitRange defaultRequest 50m/64Mi" jq -e '[.spec.limits[] | select(.defaultRequest.cpu=="50m" and .defaultRequest.memory=="64Mi")] | length>0' <<<"$lr"
  part 1 "LimitRange default 250m/256Mi" jq -e '[.spec.limits[] | select(.default.cpu=="250m" and .default.memory=="256Mi")] | length>0' <<<"$lr"; }

# ---------- 2 HPA (4) ----------
t2() { local h; h=$(k -n $NS get hpa api -o json)
  part 1 "HPA api in $NS targets Deployment api" jq -e '.spec.scaleTargetRef.kind=="Deployment" and .spec.scaleTargetRef.name=="api"' <<<"$h"
  part 1 "min 3 / max 12" jq -e '.spec.minReplicas==3 and .spec.maxReplicas==12' <<<"$h"
  part 1 "CPU 70 %" jq -e '[.spec.metrics[]? | select(.resource.name=="cpu" and .resource.target.averageUtilization==70)] | length>0' <<<"$h"
  part 1 "memory 80 %" jq -e '[.spec.metrics[]? | select(.resource.name=="memory" and .resource.target.averageUtilization==80)] | length>0' <<<"$h"; }

# ---------- 3 NetworkPolicy (5) ----------
t3() { local np; np=$(k -n $NS get netpol -o json | jq '[.items[] | select(.spec.podSelector.matchLabels.app=="db")]')
  part 1 "NetworkPolicy selecting app=db (Ingress)" jq -e 'length>0' <<<"$np"
  part 2 "ingress only from app=api (same namespace)" jq -e '[.[].spec.ingress[]? | .from // [] | length>0 and all(.[]; .podSelector.matchLabels.app=="api" and .ipBlock==null and (.namespaceSelector==null or .namespaceSelector.matchLabels["kubernetes.io/metadata.name"]=="'$NS'"))] | length>0 and all' <<<"$np"
  part 2 "only port 5432" jq -e '[.[].spec.ingress[]? | (.ports // []) | length>0 and all(.[]; .port==5432)] | length>0 and all' <<<"$np"; }

# ---------- 4 Argo CD Application (6) ----------
has_prefixed_deploy() { k -n mx-gb get deploy -o name | grep -q "/mx-"; }
t4() { local a; a=$(k -n argocd get app mx-kustomize -o json)
  part 1 "repo/path/destination mx-gb, project default" jq -e '.spec.project=="default" and (.spec.source.repoURL|test("argoproj/argocd-example-apps")) and .spec.source.path=="kustomize-guestbook" and .spec.destination.namespace=="mx-gb"' <<<"$a"
  part 1 "automated sync with prune" jq -e '.spec.syncPolicy.automated.prune==true' <<<"$a"
  part 1 "CreateNamespace=true" jq -e '.spec.syncPolicy.syncOptions // [] | index("CreateNamespace=true") != null' <<<"$a"
  part 1 "kustomize namePrefix mx-" jq -e '.spec.source.kustomize.namePrefix=="mx-"' <<<"$a"
  part 1 "Synced" jq -e '.status.sync.status=="Synced"' <<<"$a"
  part 1 "Deployment mx-* in mx-gb" has_prefixed_deploy; }

# ---------- 5 Argo CD troubleshooting (6) ----------
t5() { local a; a=$(k -n argocd get app mx-broken -o json)
  part 3 "mx-broken Synced" jq -e '.status.sync.status=="Synced"' <<<"$a"
  part 3 "mx-broken Healthy" jq -e '.status.health.status=="Healthy"' <<<"$a"; }

# ---------- 6 Flux HelmRelease (6) ----------
t6() { local h; h=$(k -n mx-flux get helmrelease mx-podinfo -o json)
  part 1 "HelmRelease mx-podinfo in mx-flux" jq -e '.metadata.name=="mx-podinfo"' <<<"$h"
  part 1 "interval 2m" jq -e '.spec.interval=="2m" or .spec.interval=="2m0s"' <<<"$h"
  part 1 "values replicaCount 3" jq -e '.spec.values.replicaCount==3' <<<"$h"
  part 1 "HelmRelease Ready" jq -e '[.status.conditions[]? | select(.type=="Ready" and .status=="True")] | length>0' <<<"$h"
  part 2 "podinfo running with 3 ready replicas" is 3 "$(jp -n mx-flux get deploy -o jsonpath='{.items[0].status.readyReplicas}')"; }

# ---------- 7 Argo Workflows (6) ----------
t7() { local t w; t=$(k -n argo get workflowtemplate mx-pipeline -o json)
  w=$(k -n argo get wf -o json | jq '[.items[] | select(.spec.workflowTemplateRef.name=="mx-pipeline")]')
  part 1 "WorkflowTemplate parameter env (default dev)" jq -e '[.spec.arguments.parameters[]? | select(.name=="env" and .value=="dev")] | length>0' <<<"$t"
  part 2 "steps test → deploy (sequential)" jq -e '[.spec.templates[] | select(.steps) | [.steps[] | [.[].name]]] | any(. == [["test"],["deploy"]])' <<<"$t"
  part 1 "workflow submitted with env=staging" jq -e '[.[] | select(.spec.arguments.parameters[]? | .name=="env" and .value=="staging")] | length>0' <<<"$w"
  part 2 "workflow Succeeded" jq -e '[.[] | select(.status.phase=="Succeeded")] | length>0' <<<"$w"; }

# ---------- 8 Tekton (7) ----------
t8() { local t p r; t=$(k -n ci get task mx-hello -o json); p=$(k -n ci get pipeline mx-greet -o json)
  r=$(k -n ci get pipelinerun -o json | jq '[.items[] | select(.spec.pipelineRef.name=="mx-greet")]')
  part 1 "Task mx-hello: param name + result greeting" jq -e '([.spec.params[]?.name] | index("name")) and ([.spec.results[]?.name] | index("greeting"))' <<<"$t"
  part 1 "Pipeline mx-greet runs mx-hello" jq -e '[.spec.tasks[] | select(.taskRef.name=="mx-hello")] | length>0' <<<"$p"
  part 1 "mx-print gets the result greeting" jq -e '[.spec.tasks[] | select((.name=="mx-print" or .taskRef.name=="mx-print") and (tostring|test("results\\.greeting")))] | length>0' <<<"$p"
  part 4 "successful PipelineRun" jq -e '[.[] | select(.status.conditions[0].status=="True")] | length>0' <<<"$r"; }

# ---------- 9 CRD (7) ----------
t9() { local c; c=$(k get crd queues.messaging.example.org -o json)
  part 2 "CRD Queue, namespaced, short name q, v1" jq -e '.spec.names.kind=="Queue" and .spec.scope=="Namespaced" and (.spec.names.shortNames|index("q")) and ([.spec.versions[].name]|index("v1"))' <<<"$c"
  part 2 "maxMessages integer, required, 1–10000" jq -e '.spec.versions[] | select(.name=="v1") | .schema.openAPIV3Schema.properties.spec | (.required|index("maxMessages")) and .properties.maxMessages.type=="integer" and .properties.maxMessages.minimum==1 and .properties.maxMessages.maximum==10000' <<<"$c"
  part 1 "fifo boolean default false" jq -e '.spec.versions[] | select(.name=="v1") | .schema.openAPIV3Schema.properties.spec.properties.fifo | .type=="boolean" and .default==false' <<<"$c"
  part 1 "printer column MAX" jq -e '[.spec.versions[] | select(.name=="v1") | .additionalPrinterColumns[]? | select((.name|ascii_upcase)=="MAX")] | length>0' <<<"$c"
  part 1 "queue orders maxMessages 500" is 500 "$(jp -n $NS get queues.messaging.example.org orders -o jsonpath='{.spec.maxMessages}')"; }

# ---------- 10 Crossplane (9) ----------
t10() { local b cms; b=$(k -n $NS get buckets.storage.example.org logs -o json)
  cms=$(k -n $NS get cm -o json | jq '[.items[] | select(.metadata.labels["crossplane.io/composite"]=="logs")]')
  part 2 "Composition bucket-configmap for Bucket" is Bucket "$(jp get composition bucket-configmap -o jsonpath='{.spec.compositeTypeRef.kind}')"
  part 1 "Bucket logs (sizeGB 50)" jq -e '.spec.sizeGB==50' <<<"$b"
  part 2 "composed ConfigMap data.size \"50\"" jq -e '[.[] | select(.data.size=="50")] | length>0' <<<"$cms"
  part 2 "ConfigMap named after the bucket (logs)" jq -e '[.[] | select(.metadata.name=="logs")] | length>0' <<<"$cms"
  part 2 "Bucket Ready" jq -e '[.status.conditions[]? | select(.type=="Ready" and .status=="True")] | length>0' <<<"$b"; }

# ---------- 11 Kyverno generate (6) ----------
t11() { local ns="mx-verify-$$" cm
  k create ns "$ns" >/dev/null && k label ns "$ns" mx-tenant=true >/dev/null; sleep 6
  cm=$(k -n "$ns" get cm platform-info -o json)
  part 3 "labelled namespace gets ConfigMap platform-info" jq -e '.metadata.name=="platform-info"' <<<"$cm"
  part 2 "data.contact platform@example.org" jq -e '.data.contact=="platform@example.org"' <<<"$cm"
  part 1 "kept in sync (synchronize: true)" jq -e '[.items[].spec.rules[]? | select(.generate.name=="platform-info" and .generate.synchronize==true)] | length>0' <<<"$(k get clusterpolicy -o json)"
  k delete ns "$ns" --wait=false >/dev/null; }

# ---------- 12 PrometheusRule (6) ----------
t12() { local r; r=$(k -n monitoring get prometheusrule mx-rules -o json | jq '[.spec.groups[].rules[] | select(.alert=="DeploymentReplicasMismatch")][0]')
  part 2 "alert DeploymentReplicasMismatch in mx-rules" jq -e '.alert' <<<"$r"
  part 2 "expr spec_replicas != status_replicas_available" jq -e '.expr|gsub("\\s";"")|test("kube_deployment_spec_replicas(\\{[^}]*\\})?!=kube_deployment_status_replicas_available|kube_deployment_status_replicas_available(\\{[^}]*\\})?!=kube_deployment_spec_replicas")' <<<"$r"
  part 1 "for: 10m" jq -e '.for=="10m"' <<<"$r"
  part 1 "severity warning" jq -e '.labels.severity=="warning"' <<<"$r"; }

# ---------- 13 Incident (7) ----------
all_ready() { local r; r=$(jp -n mx-incident get deploy checkout -o jsonpath='{.status.readyReplicas}/{.spec.replicas}'); [[ ${r%/*} == "${r#*/}" && ${r%/*} -gt 0 ]]; }
t13() { part 2 "all checkout pods Ready" all_ready
  part 3 "service checkout has endpoints" test -n "$(jp -n mx-incident get endpoints checkout -o jsonpath='{.subsets[0].addresses[0].ip}')"
  part 1 "root cause ConfigMap in /tmp/mx-incident.txt" grep -qiE 'config ?map|cfg' /tmp/mx-incident.txt
  part 1 "root cause selector/label in /tmp/mx-incident.txt" grep -qiE 'selector|label|version' /tmp/mx-incident.txt; }

# ---------- 14 PromQL (4) ----------
t14() { local f=/tmp/mx-query.txt
  part 1 "query uses container_memory_working_set_bytes" grep -q container_memory_working_set_bytes $f
  part 1 "topk(3, …)" grep -qE 'topk\s*\(\s*3' $f
  part 1 "aggregated by namespace" grep -qE '(sum|max|avg)\s*(by\s*\(\s*namespace\s*\)|\(.*\)\s*by\s*\(\s*namespace\s*\))' $f
  part 1 "query returns 3 namespaces" jq -e '.data.result | length==3 and all(.[]; .metric.namespace)' <<<"$(prom_query "$(cat $f 2>/dev/null)")"; }

# ---------- 15 RBAC (5) ----------
AUDITOR=system:serviceaccount:$NS:mx-auditor
can_read() { local v; for v in get list watch; do is yes "$(k auth can-i $v "$1" -A --as=$AUDITOR)" || return 1; done; }
no_secrets() { can_read pods && is no "$(k auth can-i get secrets -A --as=$AUDITOR)"; }   # only counts with working read access
t15() { part 1 "ServiceAccount mx-auditor" k -n $NS get sa mx-auditor
  part 1 "read pods cluster-wide" can_read pods
  part 1 "read deployments cluster-wide" can_read deployments.apps
  part 1 "read events cluster-wide" can_read events
  part 1 "no access to secrets" no_secrets; }

# ---------- 16 Kyverno validate (6) ----------
# No functional test: the LimitRange from task 1 injects a default memory limit before
# Kyverno's validating webhook runs, so a pod without limits is never rejected in this namespace.
t16() { local p; p=$(k get clusterpolicy mx-require-limits -o json)
  part 2 "ClusterPolicy mx-require-limits in Enforce mode" jq -e '[.spec.rules[] | select(.validate) | (.validate.failureAction // $root.spec.validationFailureAction // "") | ascii_downcase=="enforce"] | length>0 and all' --argjson root "$p" <<<"$p"
  part 1 "matches Pods in namespace $NS only" jq -e '[.spec.rules[] | select(.validate) | .match | .. | objects | select(.kinds) | (.kinds|index("Pod")) and ((.namespaces // [])|index("'$NS'"))] | any' <<<"$p"
  part 3 "validates containers[].resources.limits.memory" jq -e '[.spec.rules[].validate | tostring | test("containers") and test("limits") and test("memory")] | any' <<<"$p"; }

# ---------- 17 PSA (6) ----------
t17() { part 2 "namespace label enforce=restricted" is restricted "$(jp get ns $NS -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}')"
  part 4 "Deployment api rolled out with new pods" k -n $NS rollout status deploy api --timeout=10s; }

run_exam "4:Quota + LimitRange" "4:HPA 3-12, CPU+memory" "5:NetworkPolicy db <- api:5432" \
  "6:Argo CD mx-kustomize with namePrefix" "6:mx-broken fixed" "6:Flux HelmRelease mx-podinfo" \
  "6:Argo workflow mx-pipeline" "7:Tekton mx-greet" "7:CRD Queue + orders" "9:Crossplane Bucket -> ConfigMap" \
  "6:Kyverno generate platform-info" "6:PrometheusRule mx-rules" "7:Incident checkout" \
  "4:PromQL topk(3, ...)" "5:RBAC mx-auditor" "6:Kyverno mx-require-limits" "6:PSA restricted + api running"
