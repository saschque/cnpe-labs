#!/usr/bin/env bash
source "$(dirname "$0")/../setup/lib.sh"
k() { kubectl "$@"; }
PROM=/api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy/api/v1/query
# target_up <scrapePool prefix> → Prometheus actually scrapes it and the target is up
target_up() { kubectl get --raw "${PROM%/query}/targets?state=active" 2>/dev/null \
  | jq -e --arg p "$1" '[.data.activeTargets[] | select(.scrapePool | startswith($p)) | .health] | length > 0 and all(. == "up")' >/dev/null; }

section "4.1 ServiceMonitor"
check "ServiceMonitor podinfo exists" k -n demo get servicemonitor podinfo
eq "Interval 15s" "15s" k -n demo get servicemonitor podinfo -o jsonpath='{.spec.endpoints[0].interval}'
check "Prometheus scrapes podinfo via the ServiceMonitor (target up)" target_up serviceMonitor/demo/podinfo/

section "4.2 PromQL"
check "/tmp/promql.txt has ≥ 6 lines" bash -c '[[ $(grep -cv "^\s*$" /tmp/promql.txt) -ge 6 ]]'
if active && [[ -s /tmp/promql.txt ]]; then
  # reference queries (same meaning as solutions/4.2-promql.md); each of your lines is compared
  # with its reference, evaluated at the same moment: grouping labels, number of series, values.
  # podinfo is scraped twice after 4.8 (ServiceMonitor job "podinfo" + PodMonitor) – count it once.
  REF=(
    'sum by (namespace) (rate(container_cpu_usage_seconds_total{container!=""}[5m]))'
    'sum by (pod) (container_memory_working_set_bytes{namespace="demo", container!=""})'
    'topk(5, increase(kube_pod_container_status_restarts_total[1h]))'
    'sum by (status) (rate(http_requests_total{namespace="demo", job="podinfo"}[5m]))'
    'histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{namespace="demo", job="podinfo"}[5m])))'
    'sum by (namespace) (kube_pod_status_phase{phase!="Running"}) / sum by (namespace) (kube_pod_status_phase)'
  )
  TOL=(0.02 0.02 0.02 0.02 -1 0.02)     # -1: don't compare values (a p95 estimate at low traffic is too noisy)
  NAMES=("CPU per namespace" "memory per pod in demo" "top 5 restarts" "request rate per status" "p95 latency" "share of non-running pods")
  T=$(date +%s)
  q() { kubectl get --raw "$PROM?time=$T&query=$(jq -rn --arg q "$1" '$q|@uri')" 2>/dev/null; }
  # signature: grouping label keys per series + sorted values
  sig='if .status != "success" or .data.resultType != "vector" then {err: true} else {keys: ([.data.result[] | .metric | del(.__name__) | keys] | unique),
       vals: ([.data.result[] | .value[1] | tonumber] | sort)} end'
  n=0
  while IFS= read -r line; do
    [[ -z "${line// }" ]] && continue
    (( n >= 6 )) && break
    want=$(q "${REF[$n]}" | jq -c "$sig"); got=$(q "$line" | jq -c "$sig")
    verdict=$(jq -rn --argjson tol "${TOL[$n]}" --argjson w "${want:-{\"err\":true\}}" --argjson g "${got:-{\"err\":true\}}" '
      def close(a; b): ((a - b) | fabs) <= ([$tol * ((a | fabs) + (b | fabs)) / 2, 1e-9] | max);
      if $g.err then "invalid PromQL"
      elif ($g.vals | length) == 0 then "returns no data"
      elif $g.keys != $w.keys then "grouped by \($g.keys | map(if length == 0 then "(no labels)" else join(",") end) | join(" / ")) – expected by \($w.keys | map(join(",")) | join(" / "))"
      elif ($g.vals | length) != ($w.vals | length) then "\($g.vals | length) series – expected \($w.vals | length)"
      elif $tol < 0 or ([range($w.vals | length)] | all(. as $i | close($g.vals[$i]; $w.vals[$i]))) then "ok"
      else ([range($w.vals | length)] | map(select(close($g.vals[.]; $w.vals[.]) | not)) | .[0]) as $i
        | "values differ from the expected result (e.g. \($g.vals[$i]) instead of \($w.vals[$i]) – counted twice? filtered correctly?)" end')
    n=$((n+1))
    if [[ "$verdict" == ok ]]; then pass "Query $n (${NAMES[$((n-1))]}) gives the expected result"
    else fail "Query $n (${NAMES[$((n-1))]}): $verdict"; fi
  done < /tmp/promql.txt
fi

section "4.3 PrometheusRule"
check "PrometheusRule platform-alerts exists" k -n monitoring get prometheusrule platform-alerts
# rule <alert|record name> → that rule as JSON (empty if missing)
rule() { kubectl -n monitoring get prometheusrule "${PR_NAME:-platform-alerts}" -o json 2>/dev/null \
  | jq -c --arg n "$1" 'first(.spec.groups[].rules[] | select(.alert == $n or .record == $n))'; }
rjq() { rule "$1" | jq -e "$2" >/dev/null; }
eq "Alert PodCrashLooping critical" "critical" k -n monitoring get prometheusrule platform-alerts \
  -o jsonpath='{.spec.groups[*].rules[?(@.alert=="PodCrashLooping")].labels.severity}'
check "PodCrashLooping: restarts in 15m > 3, for 5m" rjq PodCrashLooping \
  '(.expr | test("kube_pod_container_status_restarts_total") and test("\\[15m\\]") and test(">\\s*3\\b")) and .for == "5m"'
eq "Alert HighErrorRate warning" "warning" k -n monitoring get prometheusrule platform-alerts \
  -o jsonpath='{.spec.groups[*].rules[?(@.alert=="HighErrorRate")].labels.severity}'
check "HighErrorRate: share of 5xx podinfo requests > 5 %, for 10m" rjq HighErrorRate \
  '(.expr | test("http_requests_total") and test("5\\.\\.|5xx|\"5") and test("/") and test(">\\s*(0?\\.05|5)\\b")) and .for == "10m"'
if active && kubectl -n demo get pod load >/dev/null 2>&1; then
  check "HighErrorRate expression is true with the load running (50 % errors)" bash -c \
    "kubectl get --raw \"$PROM?query=\$(rule HighErrorRate | jq -r '.expr | @uri')\" | jq -e '.status == \"success\" and (.data.result | length) > 0'"
fi
check "Both alerts have summary + description with templating" bash -c \
  "$(declare -f rule); for a in PodCrashLooping HighErrorRate; do rule \$a | jq -e '.annotations.summary and .annotations.description and ((.annotations | tostring) | test(\"\\\\{\\\\{\"))' >/dev/null || exit 1; done"
check "Recording rule present" bash -c "kubectl -n monitoring get prometheusrule platform-alerts -o yaml | grep -q 'record: namespace:container_cpu_usage:sum_rate5m'"
check "Recording rule produces data (namespace:container_cpu_usage:sum_rate5m)" bash -c \
  "kubectl get --raw \"$PROM?query=namespace:container_cpu_usage:sum_rate5m\" | jq -e '(.data.result | length) > 0 and all(.data.result[]; .metric | has(\"namespace\"))'"
check "Prometheus evaluates all rules without errors" bash -c \
  "kubectl get --raw '${PROM%/query}/rules' | jq -e '[.data.groups[] | select(.file | test(\"platform-alerts\")) | .rules[]] | length > 0 and all(.health == \"ok\")'"

section "4.4 Dashboard"
eq "ConfigMap with grafana_dashboard=1" "1" k -n monitoring get cm podinfo-dashboard -o jsonpath='{.metadata.labels.grafana_dashboard}'
check "Dashboard JSON titled Podinfo with ≥ 2 panels" bash -c \
  "kubectl -n monitoring get cm podinfo-dashboard -o json | jq -e '.data | to_entries | map(select(.key | endswith(\".json\")) | .value | fromjson) | any(.title == \"Podinfo\" and ((.panels // []) | length) >= 2)'"

section "4.5 OTel"
eq "otel-collector available" "1" k -n observability get deploy otel-collector -o jsonpath='{.status.availableReplicas}'
check "podinfo exports to the collector" bash -c "kubectl -n demo get deploy podinfo -o yaml | grep -q otel-collector.observability"

section "4.7 Incidents"
for d in s1-web s2-api s3-worker s4-batch s6-cache s7-report; do
  eq "$d fully available" "$(k -n incidents get deploy $d -o jsonpath='{.spec.replicas}' 2>/dev/null)" \
    k -n incidents get deploy $d -o jsonpath='{.status.readyReplicas}'
done
check "s5-frontend has endpoints" bash -c "kubectl -n incidents get endpoints s5-frontend -o jsonpath='{.subsets[0].addresses[0].ip}' | grep -q ."
check "s5-frontend answers on port 80" kubectl -n default run curl-verify --rm -i --restart=Never --image=curlimages/curl -- curl -sf -m 5 http://s5-frontend.incidents

section "4.8 PodMonitor"
check "PodMonitor podinfo-pods exists" k -n demo get podmonitor podinfo-pods
check "Prometheus scrapes the pods via the PodMonitor (target up)" target_up podMonitor/demo/podinfo-pods/
eq "PodMonitor port http-metrics, every 30s" "http-metrics 30s" k -n demo get podmonitor podinfo-pods -o jsonpath='{.spec.podMetricsEndpoints[0].port} {.spec.podMetricsEndpoints[0].interval}'
check "PodMonitor copies pod label app to application" bash -c \
  "kubectl -n demo get podmonitor podinfo-pods -o json | jq -e '[.spec.podMetricsEndpoints[0].relabelings[]? | select(.targetLabel == \"application\") | .sourceLabels[]?] | index(\"__meta_kubernetes_pod_label_app\") != null'"
eq "Container port is named http-metrics" "http-metrics" k -n demo get deploy podinfo -o jsonpath='{.spec.template.spec.containers[0].ports[0].name}'

section "4.9 Logs"
check "/tmp/error-count.txt is a number > 0" bash -c '[[ $(cat /tmp/error-count.txt) =~ ^[0-9]+$ && $(cat /tmp/error-count.txt) -gt 0 ]]'
# the noisiest pod keeps its error rate, so recompute and compare (ties are fine)
check "/tmp/noisy-pod.txt names the pod with the most errors" bash -c '
  p=$(tr -d "[:space:]" < /tmp/noisy-pod.txt); p=${p#pod/}; [[ -n "$p" ]] || exit 1
  declare -A c; max=0
  for q in $(kubectl -n logs-demo get pods -l app=chatty -o jsonpath="{.items[*].metadata.name}"); do
    c[$q]=$(kubectl -n logs-demo logs "$q" -c app --since=10m | grep -c ERROR); (( c[$q] > max )) && max=${c[$q]}
  done
  [[ -n "${c[$p]}" && ${c[$p]} -eq $max ]]' 

section "4.10 SLO"
check "Recording rule ratio_rate1h" bash -c "kubectl -n monitoring get prometheusrule podinfo-slo -o yaml | grep -q 'sli:podinfo_errors:ratio_rate1h'"
eq "Slow-burn alert warning" "warning" k -n monitoring get prometheusrule podinfo-slo \
  -o jsonpath='{.spec.groups[*].rules[?(@.alert=="PodinfoErrorBudgetBurnSlow")].labels.severity}'
eq "Fast-burn alert critical" "critical" k -n monitoring get prometheusrule podinfo-slo \
  -o jsonpath='{.spec.groups[*].rules[?(@.alert=="PodinfoErrorBudgetBurnFast")].labels.severity}'

slo_alert() { k -n monitoring get prometheusrule podinfo-slo -o json | jq -r --arg a "$1" '[.spec.groups[].rules[] | select(.alert==$a) | .expr] | join(" ")'; }
check "Recording rules 5m and 6h exist" bash -c "kubectl -n monitoring get prometheusrule podinfo-slo -o yaml | grep -q 'sli:podinfo_errors:ratio_rate5m' && kubectl -n monitoring get prometheusrule podinfo-slo -o yaml | grep -q 'sli:podinfo_errors:ratio_rate6h'"
check "Fast burn: 5m and 1h windows, factor 14.4" bash -c "$(declare -f k slo_alert); e=\$(slo_alert PodinfoErrorBudgetBurnFast); grep -q ratio_rate5m <<<\"\$e\" && grep -q ratio_rate1h <<<\"\$e\" && grep -q ' and ' <<<\"\$e\" && grep -qE '14\.4|0\.0144' <<<\"\$e\""
check "Slow burn: 6h and 1h windows, factor 6" bash -c "$(declare -f k slo_alert); e=\$(slo_alert PodinfoErrorBudgetBurnSlow); grep -q ratio_rate6h <<<\"\$e\" && grep -q ratio_rate1h <<<\"\$e\" && grep -q ' and ' <<<\"\$e\" && grep -qE '(^|[^0-9.])6 *\*|0\.006' <<<\"\$e\" && ! grep -q '14\.4' <<<\"\$e\""

section "4.11 Spanmetrics"
check "Connector spanmetrics configured" bash -c "kubectl -n observability get cm otel-collector-config -o jsonpath='{.data.config\\.yaml}' | grep -q spanmetrics"
check "Service port 8889" bash -c "kubectl -n observability get svc otel-collector -o jsonpath='{.spec.ports[*].port}' | grep -qw 8889"
check "ServiceMonitor otel-collector" k -n observability get servicemonitor otel-collector

section "4.12 Incidents round 2"
for d in s8-billing s9-search s10-uploads s11-sync s12-resolver; do
  eq "$d ready" "1" k -n incidents-2 get deploy $d -o jsonpath='{.status.readyReplicas}'
done
check "s9-search without new restarts (≤ 5)" bash -c \
  "[[ \$(kubectl -n incidents-2 get pods -l app=s9-search -o jsonpath='{.items[0].status.containerStatuses[0].restartCount}') -le 5 ]]"
check "lockdown-egress not deleted" k -n incidents-2 get networkpolicy lockdown-egress

summary
