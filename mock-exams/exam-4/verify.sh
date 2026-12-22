#!/usr/bin/env bash
# Scoring for mock exam 4 (partial credit per sub-check, see part() in setup/exam-lib.sh)
source "$(dirname "$0")/../../setup/exam-lib.sh"

# ---------- 1 Cost per team (5) ----------
t1() { part 2 "/tmp/m4-cost.json is an OpenCost response" jq -e '.data[0]' /tmp/m4-cost.json
  part 1 "aggregated by label team" jq -e '.data[0] | keys | any(test("blue")) and any(test("red"))' /tmp/m4-cost.json
  part 2 "most expensive team: blue" grep -qE '^(team=)?blue$' /tmp/m4-top-team.txt; }

# ---------- 2 Object quotas (5) ----------
t2() { local q; q=$(k -n m4-blue get quota m4-objects -o json)
  part 1 "quota: 20 ConfigMaps, 20 Secrets" jq -e '.spec.hard.configmaps=="20" and .spec.hard.secrets=="20"' <<<"$q"
  part 1 "quota: 5 Services" jq -e '.spec.hard.services=="5"' <<<"$q"
  part 1 "quota: 0 NodePorts" jq -e '.spec.hard["services.nodeports"]=="0"' <<<"$q"
  part 2 "LimitRange m4-pvc: PVC max 5Gi" jq -e 'any(.spec.limits[]; .type=="PersistentVolumeClaim" and .max.storage=="5Gi")' <<<"$(k -n m4-blue get limitrange m4-pvc -o json)"; }

# ---------- 3 Anti-affinity (5) ----------
spread() { [[ $(k -n m4-blue get pods -l app=api --field-selector=status.phase=Running -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\n' | sort -u | wc -l) -eq 2 ]] &&
  k -n m4-blue rollout status deploy api --timeout=5s; }
t3() { part 2 "required podAntiAffinity on hostname for app=api" jq -e 'any(.spec.template.spec.affinity.podAntiAffinity.requiredDuringSchedulingIgnoredDuringExecution[]?; .topologyKey=="kubernetes.io/hostname" and (.labelSelector.matchLabels.app=="api" or any(.labelSelector.matchExpressions[]?; .key=="app" and .operator=="In" and (.values|index("api")))))' <<<"$(k -n m4-blue get deploy api -o json)"
  part 3 "2 api pods running on 2 different nodes" spread; }

# ---------- 4 App of apps (6) ----------
t4() { local a; a=$(k -n argocd get app m4-root -o json)
  part 2 "m4-root: default project, path apps → argocd" jq -e '.spec.project=="default" and .spec.source.path=="apps" and (.spec.source.repoURL|test("argocd-example-apps")) and .spec.destination.namespace=="argocd"' <<<"$a"
  part 1 "auto-sync with prune" jq -e '.spec.syncPolicy.automated.prune==true' <<<"$a"
  part 1 "Synced" jq -e '.status.sync.status=="Synced"' <<<"$a"
  part 2 "child Applications created" jq -e 'any(.status.resources[]?; .kind=="Application")' <<<"$a"; }

# ---------- 5 Flux valuesFrom (6) ----------
values_cm() { local v; v=$(jp -n m4-flux get cm m4-podinfo-values -o jsonpath='{.data.values\.yaml}')
  grep -qE 'replicaCount: *2' <<<"$v" && grep -qE 'message: *"?m4' <<<"$v"; }
t5() { local h; h=$(k -n m4-flux get helmrelease m4-podinfo -o json)
  part 1 "ConfigMap values.yaml: replicaCount 2, ui.message m4" values_cm
  part 2 "HelmRelease takes values from the ConfigMap" jq -e 'any(.spec.valuesFrom[]?; .kind=="ConfigMap" and .name=="m4-podinfo-values")' <<<"$h"
  part 1 "HelmRelease Ready" ready_json <<<"$h"
  part 2 "podinfo with 2 ready replicas" is 2 "$(jp -n m4-flux get deploy -o jsonpath='{.items[0].status.readyReplicas}')"; }

# ---------- 6 Fix Tekton (7) ----------
t6() { local p r; p=$(k -n ci get pipeline m4-ci -o json); r=$(k -n ci get pipelinerun -o json | jq '[.items[] | select(.spec.pipelineRef.name=="m4-ci")]')
  part 1 "taskRef m4-linter" jq -e '.spec.tasks[0].taskRef.name=="m4-linter"' <<<"$p"
  part 1 "param path" jq -e 'any(.spec.tasks[0].params[]; .name=="path")' <<<"$p"
  part 1 "run binds workspace shared" jq -e 'any(.[]; any(.spec.workspaces[]?; .name=="shared"))' <<<"$r"
  part 4 "successful PipelineRun" jq -e 'any(.[]; .status.conditions[0].status=="True")' <<<"$r"; }

# ---------- 7 CronWorkflow (6) ----------
t7() { local c; c=$(k -n argo get cronworkflow m4-report -o json)
  part 1 "schedule */30 * * * *" jq -e '((.spec.schedules // []) + [.spec.schedule // empty]) | index("*/30 * * * *")' <<<"$c"
  part 1 "timezone Europe/Berlin" jq -e '.spec.timezone=="Europe/Berlin"' <<<"$c"
  part 1 "resumed (suspend false)" jq -e '.spec.suspend != true' <<<"$c"
  part 3 "run from the CronWorkflow Succeeded" jq -e 'any(.items[]; (.metadata.name|startswith("m4-report-")) and .status.phase=="Succeeded")' <<<"$(k -n argo get wf -o json)"; }

# ---------- 8 CRD from spec (7) ----------
bad_backup_rejected() { local out
  out=$(printf 'apiVersion: ops.m4.io/v1\nkind: Backup\nmetadata: {name: verify-bad, namespace: m4-blue}\nspec: {schedule: "x", retentionDays: 365, target: {kind: Tape, name: t}}\n' | kubectl apply --dry-run=server -f - 2>&1) && return 1
  grep -q 'retentionDays' <<<"$out" && grep -q 'target.kind' <<<"$out"; }
t8() { local c s; c=$(k get crd backups.ops.m4.io -o json); s=$(jq '.spec.versions[] | select(.name=="v1") | .schema.openAPIV3Schema.properties.spec' <<<"$c")
  part 1 "Backup: namespaced, short name bk, category ops, v1" jq -e '.spec.scope=="Namespaced" and (.spec.names.shortNames|index("bk")) and (.spec.names.categories|index("ops"))' <<<"$c"
  part 1 "schedule required string" jq -e '(.required|index("schedule")) and .properties.schedule.type=="string"' <<<"$s"
  part 1 "retentionDays integer 1–90, default 7" jq -e '.properties.retentionDays | .type=="integer" and .minimum==1 and .maximum==90 and .default==7' <<<"$s"
  part 1 "target.kind enum Database|Volume, kind + name required" jq -e '(.required|index("target")) and (.properties.target | (.required|contains(["kind","name"])) and (.properties.kind.enum|sort==["Database","Volume"]))' <<<"$s"
  part 1 "printer columns SCHEDULE, RETENTION, TARGET" jq -e '[.spec.versions[] | select(.name=="v1") | .additionalPrinterColumns[]? | .name|ascii_upcase] | contains(["SCHEDULE","RETENTION","TARGET"])' <<<"$c"
  part 1 "nightly (0 2 * * *, Database orders, retention 7)" jq -e '.spec.schedule=="0 2 * * *" and .spec.target.kind=="Database" and .spec.target.name=="orders" and .spec.retentionDays==7' <<<"$(k -n m4-blue get backups.ops.m4.io nightly -o json)"
  part 1 "invalid Backup rejected" bad_backup_rejected; }

# ---------- 9 Crossplane troubleshooting (8) ----------
t9() { local c; c=$(k get composition queue-configmap -o json)
  part 2 "compositeTypeRef messaging.m4.io/v1alpha1" jq -e '.spec.compositeTypeRef.apiVersion=="messaging.m4.io/v1alpha1"' <<<"$c"
  part 2 "convert transform to string" jq -e 'tostring|test("toType\\\":\\\"string")' <<<"$c"
  part 2 "ConfigMap jobs with retention \"14\"" is 14 "$(jp -n m4-blue get cm jobs -o jsonpath='{.data.retention}')"
  part 2 "Queue jobs Ready" ready_json <<<"$(k -n m4-blue get queues.messaging.m4.io jobs -o json)"; }

# ---------- 10 Kyverno mutation (5) ----------
mutated() { is true "$(printf 'apiVersion: ops.m4.io/v1\nkind: Backup\nmetadata: {name: verify-label, namespace: m4-blue}\nspec: {schedule: "0 3 * * *", target: {kind: Volume, name: data}}\n' |
  k apply --dry-run=server -o jsonpath='{.metadata.labels.platform\.m4\.io/managed}' -f -)"; }
t10() { part 2 "ClusterPolicy m4-label-backups with a mutate rule" jq -e 'any(.spec.rules[]; .mutate and (tostring|test("platform.m4.io/managed")))' <<<"$(k get clusterpolicy m4-label-backups -o json)"
  part 3 "new Backups get the label" mutated; }

# ---------- 11 Stuck object (5) ----------
gone() { k get crd widgets.legacy.m4.io && ! k -n m4-blue get widgets.legacy.m4.io stuck; }
t11() { part 5 "widget stuck gone (CRD kept)" gone; }

# ---------- 12 Dashboard + routing (6) ----------
t12() { local d a; d=$(k -n monitoring get cm m4-dashboard -o json); a=$(k -n monitoring get alertmanagerconfig m4-routing -o json)
  part 1 "ConfigMap label grafana_dashboard=1" jq -e '.metadata.labels.grafana_dashboard=="1"' <<<"$d"
  part 1 "dashboard title M4 Overview" jq -e '[.data[] | fromjson? | .title] | index("M4 Overview")' <<<"$d"
  part 1 "panel with kube_pod_status_phase Running" jq -e '[.data[] | fromjson? | .panels[]?.targets[]?.expr] | any(test("kube_pod_status_phase") and test("Running"))' <<<"$d"
  part 2 "webhook receiver http://blue-hook.m4-blue:8080" jq -e 'tostring|test("http://blue-hook.m4-blue:8080")' <<<"$a"
  part 1 "route matches team=blue" jq -e 'any(.spec.route.matchers[]?; .name=="team" and .value=="blue")' <<<"$a"; }

# ---------- 13 DORA queries (6) ----------
dora() { grep -E "$1" /tmp/m4-dora.txt | grep -qE "$2"; }
t13() { part 2 "deployment frequency per app (sync_total, 7d)" dora 'argocd_app_sync_total' 'by *\([^)]*name.*\[7d\]|\[7d\].*by *\([^)]*name'
  part 2 "change failure rate (failed / all syncs, 7d)" dora 'argocd_app_sync_total.*(Failed|Error).*/' '\[7d\]'
  part 2 "apps not Healthy (app_info)" dora 'argocd_app_info' 'health_status *!= *"Healthy"'; }

# ---------- 14 Broken rollout (8) ----------
causes() { grep -qiE 'image|tag|pull' /tmp/m4-incident.txt && grep -qiE 'hpa|scaleTarget|web-app' /tmp/m4-incident.txt; }
t14() { local d; d=$(k -n m4-incident get deploy web -o json)
  part 2 "rolled back to nginx:1.27" jq -e '.spec.template.spec.containers[0].image=="nginx:1.27"' <<<"$d"
  part 2 "rollout complete" k -n m4-incident rollout status deploy web --timeout=10s
  part 1 "revisionHistoryLimit 5" jq -e '.spec.revisionHistoryLimit==5' <<<"$d"
  part 2 "HPA targets web" is web "$(jp -n m4-incident get hpa web -o jsonpath='{.spec.scaleTargetRef.name}')"
  part 1 "both root causes in /tmp/m4-incident.txt" causes; }

# ---------- 15 Least privilege (5) ----------
DEPLOYER=system:serviceaccount:m4-ci:deployer
dcan() { is yes "$(k auth can-i "$1" "$2" -n m4-incident --as=$DEPLOYER)"; }
only_web() { dcan patch deployments/web && ! dcan patch deployments/worker && ! dcan delete deployments/web; }
t15() { part 1 "ServiceAccount m4-ci/deployer" k -n m4-ci get sa deployer
  part 1 "can patch Deployment web" dcan patch deployments/web
  part 1 "can read Deployment web" dcan get deployments/web
  part 2 "nothing else (no worker, no delete)" only_web; }

# ---------- 16 PSA (5) ----------
t16() { local l; l=$(k get ns m4-secure -o json)
  part 1 "enforce=restricted" jq -e '.metadata.labels["pod-security.kubernetes.io/enforce"]=="restricted"' <<<"$l"
  part 1 "warn=restricted" jq -e '.metadata.labels["pod-security.kubernetes.io/warn"]=="restricted"' <<<"$l"
  part 3 "pod hardened (busybox) running" jq -e '.status.phase=="Running" and (.spec.containers[0].image|test("busybox"))' <<<"$(k -n m4-secure get pod hardened -o json)"; }

# ---------- 17 Audit trail (5) ----------
# the delete ran as kubernetes-admin impersonating mallory: both identities are valid answers
t17() { part 5 "username of the deletion in /tmp/m4-audit.txt" grep -qxE '(mallory|kubernetes-admin)' /tmp/m4-audit.txt; }

run_exam "5:Cost per team" "5:Object quotas" "5:Anti-affinity" "6:App of apps" \
  "6:Flux valuesFrom" "7:Tekton fixed" "6:CronWorkflow" "7:CRD from spec" \
  "8:Crossplane troubleshooting" "5:Kyverno mutation" "5:Stuck object" "6:Dashboard + routing" \
  "6:DORA queries" "8:Broken rollout" "5:Least privilege" "5:PSA restricted" "5:Audit trail"
