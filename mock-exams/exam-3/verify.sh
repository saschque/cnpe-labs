#!/usr/bin/env bash
# Scoring for mock exam 3 (partial credit per sub-check, see part() in setup/exam-lib.sh)
source "$(dirname "$0")/../../setup/exam-lib.sh"

# ---------- 1 Egress NetworkPolicy (5) ----------
t1() { local np; np=$(k -n m3-app get netpol web-egress -o json)
  part 1 "web-egress selects app=web, type Egress" jq -e '.spec.podSelector.matchLabels.app=="web" and (.spec.policyTypes|index("Egress"))' <<<"$np"
  part 2 "egress to app=postgres in m3-db on TCP 5432" jq -e '[.spec.egress[]? | select(any(.ports[]?; .port==5432) and any(.to[]?; .podSelector.matchLabels.app=="postgres" and .namespaceSelector.matchLabels["kubernetes.io/metadata.name"]=="m3-db"))] | length>0' <<<"$np"
  part 1 "DNS on port 53 (UDP + TCP)" jq -e '[.spec.egress[]?.ports[]? | select(.port==53) | .protocol // "TCP"] | (index("UDP") and index("TCP"))' <<<"$np"
  part 1 "no other egress allowed" jq -e '[.spec.egress[]? | (.ports // []) | length>0 and all(.[]; .port==5432 or .port==53)] | length>0 and all' <<<"$np"; }

# ---------- 2 StatefulSet (5) ----------
pvc_bound() { [[ $(k -n m3-db get pvc -o json | jq '[.items[] | select((.metadata.name|endswith("-cache-0") or endswith("-cache-1")) and .status.phase=="Bound")] | length') == 2 ]]; }
t2() { local s; s=$(k -n m3-db get sts cache -o json)
  part 1 "headless service cache (6379)" jq -e '.spec.clusterIP=="None" and any(.spec.ports[]; .port==6379)' <<<"$(k -n m3-db get svc cache -o json)"
  part 1 "StatefulSet cache: 2 × redis:7" jq -e '.spec.replicas==2 and .spec.template.spec.containers[0].image=="redis:7"' <<<"$s"
  part 1 "volumeClaimTemplate 128Mi, standard, at /data" jq -e '(.spec.volumeClaimTemplates[0] | .spec.resources.requests.storage=="128Mi" and (.spec.storageClassName // "standard")=="standard") and ([.spec.template.spec.containers[0].volumeMounts[]? | select(.mountPath=="/data")] | length>0)' <<<"$s"
  part 1 "2 pods ready" jq -e '.status.readyReplicas==2' <<<"$s"
  part 1 "both PVCs Bound" pvc_bound; }

# ---------- 3 HPA with behavior (5) ----------
t3() { local h; h=$(k -n m3-app get hpa web -o json)
  part 1 "HPA web → Deployment web, 2–6" jq -e '.spec.scaleTargetRef.name=="web" and .spec.minReplicas==2 and .spec.maxReplicas==6' <<<"$h"
  part 1 "CPU 50 %" jq -e 'any(.spec.metrics[]?; .resource.name=="cpu" and .resource.target.averageUtilization==50)' <<<"$h"
  part 2 "scale-up max 2 pods per 30 s" jq -e 'any(.spec.behavior.scaleUp.policies[]?; .type=="Pods" and .value==2 and .periodSeconds==30)' <<<"$h"
  part 1 "scale-down stabilization 300 s" jq -e '.spec.behavior.scaleDown.stabilizationWindowSeconds==300' <<<"$h"; }

# ---------- 4 Argo CD ignoreDifferences (5) ----------
t4() { local a; a=$(k -n argocd get app m3-guestbook -o json)
  part 1 "guestbook → m3-gb, selfHeal, CreateNamespace" jq -e '.spec.source.path=="guestbook" and .spec.destination.namespace=="m3-gb" and .spec.syncPolicy.automated.selfHeal==true and (.spec.syncPolicy.syncOptions//[]|index("CreateNamespace=true"))' <<<"$a"
  part 2 "ignoreDifferences Deployment spec.replicas" jq -e 'any(.spec.ignoreDifferences[]?; .kind=="Deployment" and ((.jsonPointers//[]|index("/spec/replicas")) or (.jqPathExpressions//[]|index(".spec.replicas"))))' <<<"$a"
  part 1 "RespectIgnoreDifferences=true" jq -e '.spec.syncPolicy.syncOptions//[]|index("RespectIgnoreDifferences=true")' <<<"$a"
  part 1 "Synced" jq -e '.status.sync.status=="Synced"' <<<"$a"; }

# ---------- 5 Flux fixed (5) ----------
t5() { part 2 "GitRepository m3-podinfo Ready" ready_json <<<"$(k -n flux-system get gitrepositories.source.toolkit.fluxcd.io m3-podinfo -o json)"
  part 2 "Kustomization m3-podinfo Ready" ready_json <<<"$(k -n flux-system get kustomizations.kustomize.toolkit.fluxcd.io m3-podinfo -o json)"
  part 1 "podinfo runs in m3-flux" jq -e '.status.readyReplicas>=1' <<<"$(k -n m3-flux get deploy podinfo -o json)"; }

# ---------- 6 Tekton results (5) ----------
t6() { local runs; runs=$(k -n ci get pipelinerun -o json | jq '[.items[] | select(.spec.pipelineRef.name=="m3-build")]')
  part 1 "Task m3-version: param build-number, result tag" jq -e '([.spec.params[]?.name]|index("build-number")) and ([.spec.results[]?.name]|index("tag"))' <<<"$(k -n ci get task m3-version -o json)"
  part 1 "Task m3-publish" k -n ci get task m3-publish
  part 1 "pipeline result tag" jq -e 'any(.spec.results[]?; .name=="tag" and (.value|tostring|test("results\\.tag")))' <<<"$(k -n ci get pipeline m3-build -o json)"
  part 2 "run with result tag = v1.0.42" jq -e 'any(.[].status.results[]?; .name=="tag" and .value=="v1.0.42")' <<<"$runs"; }

# ---------- 7 Retry + exit handler (5) ----------
t7() { local t; t=$(k -n argo get workflowtemplate m3-deploy -o json)
  part 1 "retryStrategy limit 2" jq -e 'any(.spec.templates[]; (.retryStrategy.limit|tostring)=="2")' <<<"$t"
  part 1 "onExit: notify" jq -e '.spec.onExit=="notify"' <<<"$t"
  part 1 "notify prints {{workflow.status}}" jq -e 'any(.spec.templates[]; .name=="notify" and (tostring|test("workflow.status")))' <<<"$t"
  part 2 "workflow Succeeded" jq -e 'any(.items[]; .spec.workflowTemplateRef.name=="m3-deploy" and .status.phase=="Succeeded")' <<<"$(k -n argo get wf -o json)"; }

# ---------- 8 Flagger Canary (5) ----------
canary_ok() { [[ $(jp -n m3-canary get canary podinfo -o jsonpath='{.status.phase}') =~ ^(Initialized|Succeeded)$ ]] && k -n m3-canary get deploy podinfo-primary; }
t8() { local c; c=$(k -n m3-canary get canary podinfo -o json)
  part 1 "analysis: interval 20s, threshold 3, maxWeight 30, stepWeight 10" jq -e '.spec.analysis | .interval=="20s" and .threshold==3 and .maxWeight==30 and .stepWeight==10' <<<"$c"
  part 1 "metric request-success-rate ≥ 99" jq -e 'any(.spec.analysis.metrics[]?; .name=="request-success-rate" and .thresholdRange.min==99)' <<<"$c"
  part 1 "service port 9898" jq -e '.spec.service.port==9898' <<<"$c"
  part 2 "canary initialized (podinfo-primary)" canary_ok; }

# ---------- 9 CRD with two versions (6) ----------
t9() { local c; c=$(k get crd tenants.platform.m3.io -o json)
  part 1 "v1alpha1 served + deprecated" jq -e 'any(.spec.versions[]; .name=="v1alpha1" and .served and .deprecated)' <<<"$c"
  part 1 "v1 served + storage, cluster-scoped" jq -e '.spec.scope=="Cluster" and any(.spec.versions[]; .name=="v1" and .served and .storage)' <<<"$c"
  part 1 "schema: team required, cpuQuota integer 1–64" jq -e '[.spec.versions[] | .schema.openAPIV3Schema.properties.spec | (.required|index("team")) and .properties.cpuQuota.type=="integer" and .properties.cpuQuota.minimum==1 and .properties.cpuQuota.maximum==64] | length==2 and all' <<<"$c"
  part 1 "status subresource" jq -e '[.spec.versions[] | .subresources.status!=null] | all' <<<"$c"
  part 1 "tenant red (team red, cpuQuota 8)" jq -e '.spec.team=="red" and .spec.cpuQuota==8' <<<"$(k get tenants.platform.m3.io red -o json)"
  part 1 "status.phase Active" is Active "$(jp get tenants.platform.m3.io red -o jsonpath='{.status.phase}')"; }

# ---------- 10 Crossplane API (10) ----------
t10() { local x c w; x=$(k get xrd webservices.platform.m3.io -o json); c=$(k get composition webservice -o json)
  w=$(k -n m3-app get webservices.platform.m3.io shop -o json)
  part 1 "XRD WebService (namespaced)" jq -e '.spec.names.kind=="WebService" and (.spec.scope // "Namespaced")=="Namespaced"' <<<"$x"
  part 1 "schema: image required, replicas default 1, status.readyReplicas" jq -e '.spec.versions[0].schema.openAPIV3Schema.properties | (.spec.required|index("image")) and .spec.properties.replicas.default==1 and .status.properties.readyReplicas!=null' <<<"$x"
  part 2 "Composition: Deployment + Service" jq -e 'tostring | test("\\\"kind\\\":\\\"Deployment\\\"") and test("\\\"kind\\\":\\\"Service\\\"")' <<<"$c"
  part 1 "readyReplicas patched back (ToCompositeFieldPath)" jq -e 'tostring | test("ToCompositeFieldPath") and test("readyReplicas")' <<<"$c"
  part 1 "service shop (port 80)" jq -e 'any(.spec.ports[]; .port==80)' <<<"$(k -n m3-app get svc shop -o json)"
  part 2 "WebService shop Ready" ready_json <<<"$w"
  part 2 "shop status.readyReplicas 2" jq -e '.status.readyReplicas==2' <<<"$w"; }

# ---------- 11 Kyverno generate (5) ----------
t11() { local ns="m3-verify-$$" np lr
  k create ns "$ns" >/dev/null && k label ns "$ns" m3-tenant=true >/dev/null; sleep 6
  np=$(k -n "$ns" get netpol default-deny-ingress -o json); lr=$(k -n "$ns" get limitrange defaults -o json)
  part 2 "NetworkPolicy default-deny-ingress generated" jq -e '.metadata.name' <<<"$np"
  part 1 "it denies all ingress" jq -e '.spec.podSelector=={} and (.spec.policyTypes|index("Ingress")) and ((.spec.ingress // [])|length==0)' <<<"$np"
  part 1 "LimitRange defaults generated" jq -e '.metadata.name' <<<"$lr"
  part 1 "default request 100m/128Mi" jq -e 'any(.spec.limits[]; .defaultRequest.cpu=="100m" and .defaultRequest.memory=="128Mi")' <<<"$lr"
  k delete ns "$ns" --wait=false >/dev/null; }

# ---------- 12 Self-service workflow (4) ----------
t12() { local t; t=$(k -n argo get workflowtemplate m3-new-service -o json)
  part 1 "template: SA m3-provisioner, parameter name" jq -e '.spec.serviceAccountName=="m3-provisioner" and any(.spec.arguments.parameters[]?; .name=="name")' <<<"$t"
  part 1 "resource template creates a WebService" jq -e 'any(.spec.templates[]; .resource.manifest // "" | test("WebService"))' <<<"$t"
  part 1 "workflow Succeeded" jq -e 'any(.items[]; .spec.workflowTemplateRef.name=="m3-new-service" and .status.phase=="Succeeded")' <<<"$(k -n argo get wf -o json)"
  part 1 "WebService orders in m3-app" k -n m3-app get webservices.platform.m3.io orders; }

# ---------- 13 ServiceMonitor (6) ----------
t13() { local s; s=$(k -n m3-mon get servicemonitor podinfo -o json)
  part 2 "selector app=podinfo" jq -e '.spec.selector.matchLabels.app=="podinfo"' <<<"$s"
  part 2 "endpoint port web" jq -e '.spec.endpoints[0].port=="web"' <<<"$s"
  part 2 "Prometheus target up" jq -e 'any(.data.result[]; .value[1]=="1")' <<<"$(prom_query 'up{namespace="m3-mon"}')"; }

# ---------- 14 Alert + query (6) ----------
cpu_rate() { grep -q container_cpu_usage_seconds_total "$1" && grep -q m3-app "$1" && grep -qE '(rate|irate)\s*\(' "$1"; }
t14() { local r f=/tmp/m3-query.txt; r=$(k -n monitoring get prometheusrule m3-rules -o json | jq '[.spec.groups[].rules[] | select(.alert=="M3NodeMemoryHigh")][0]')
  part 1 "alert M3NodeMemoryHigh (warning)" jq -e '.labels.severity=="warning"' <<<"$r"
  part 1 "expr: node memory utilization > 90 %" jq -e '.expr | test("node_memory_MemAvailable_bytes") and test("node_memory_MemTotal_bytes") and test("0\\.9|90")' <<<"$r"
  part 1 "for: 5m" jq -e '.for=="5m"' <<<"$r"
  part 1 "query returns only the top 3" grep -qE 'topk\s*\(\s*3' $f
  part 1 "query: CPU rate in m3-app" cpu_rate $f
  part 1 "query: per pod" grep -qE 'by\s*\(\s*pod\s*\)' $f; }

# ---------- 15 Incident (8) ----------
t15() { part 2 "worker running" is 1 "$(jp -n m3-incident get deploy worker -o jsonpath='{.status.readyReplicas}')"
  part 2 "frontend running" is 1 "$(jp -n m3-incident get deploy frontend -o jsonpath='{.status.readyReplicas}')"
  part 2 "targeted fix: deny-all-egress still exists" k -n m3-incident get netpol deny-all-egress
  part 1 "root cause worker (ConfigMap key) in /tmp/m3-incident.txt" grep -qiE 'QUEUE|key|config' /tmp/m3-incident.txt
  part 1 "root cause frontend (DNS/egress) in /tmp/m3-incident.txt" grep -qiE 'dns|egress|networkpolicy|network policy|53' /tmp/m3-incident.txt; }

# ---------- 16 Istio (8) ----------
mesh_curl() { k -n m3-mesh exec deploy/sleep -c sleep -- curl -s -o /dev/null -m 5 -w '%{http_code}' "$@"; }
get_ok() { is 200 "$(mesh_curl http://httpbin.m3-mesh/get)"; }
post_denied() { is 403 "$(mesh_curl -X POST http://httpbin.m3-mesh/post)"; }
outside_blocked() { get_ok && ! k -n m3-outside exec deploy/sleep -- curl -sf -m 5 http://httpbin.m3-mesh/get >/dev/null; }
t16() { part 2 "PeerAuthentication STRICT for m3-mesh" jq -e 'any(.items[]; .spec.mtls.mode=="STRICT" and .spec.selector==null)' <<<"$(k -n m3-mesh get peerauthentication -o json)"
  part 2 "GET from sleep allowed" get_ok
  part 2 "POST from sleep denied (403)" post_denied
  part 2 "pod without sidecar blocked" outside_blocked; }

# ---------- 17 Gatekeeper (7) ----------
gk_pod() { printf 'apiVersion: v1\nkind: Pod\nmetadata: {name: verify-%s, namespace: m3-restricted}\nspec:\n  containers: [{name: c, image: "%s"}]\n' "$1" "$2"; }
hub_rejected() { gk_pod hub nginx:1.27 | rejected_by m3-registries; }
k8s_ok() { hub_rejected && gk_pod k8s registry.k8s.io/pause:3.10 | accepts; }
ghcr_ok() { hub_rejected && gk_pod ghcr ghcr.io/stefanprodan/podinfo:6.7.0 | accepts; }
t17() { local c; c=$(k get k8sallowedrepos m3-registries -o json)
  part 1 "ConstraintTemplate K8sAllowedRepos" k get constrainttemplate k8sallowedrepos
  part 1 "constraint m3-registries: deny, namespace m3-restricted" jq -e '.spec.enforcementAction=="deny" and (.spec.match.namespaces|index("m3-restricted"))' <<<"$c"
  part 3 "Docker Hub image rejected" hub_rejected
  part 1 "registry.k8s.io allowed" k8s_ok
  part 1 "ghcr.io allowed" ghcr_ok; }

run_exam "5:Egress NetworkPolicy" "5:StatefulSet" "5:HPA with behavior" "5:Argo CD ignoreDifferences" \
  "5:Flux fixed" "5:Tekton results" "5:Argo retry + exit handler" "5:Flagger Canary" \
  "6:CRD with two versions" "10:Crossplane API" "5:Kyverno generate" "4:Self-service workflow" \
  "6:ServiceMonitor fixed" "6:Alert + Query" "8:Incident" "8:Istio mTLS + AuthZ" "7:Gatekeeper registries"
