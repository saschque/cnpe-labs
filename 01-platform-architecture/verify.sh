#!/usr/bin/env bash
source "$(dirname "$0")/../setup/lib.sh"
NS=team-payments
k() { kubectl "$@"; }

section "1.1 Tenant namespace"
eq "Namespace-Label team=payments" "payments" k get ns $NS -o jsonpath='{.metadata.labels.team}'
eq "Quota requests.cpu=4" "4" k -n $NS get resourcequota payments-quota -o jsonpath='{.spec.hard.requests\.cpu}'
eq "Quota LoadBalancer=0" "0" k -n $NS get resourcequota payments-quota -o jsonpath='{.spec.hard.services\.loadbalancers}'
eq "LimitRange defaultRequest cpu=100m" "100m" k -n $NS get limitrange payments-defaults -o jsonpath='{.spec.limits[0].defaultRequest.cpu}'
eq "LimitRange max memory=2Gi" "2Gi" k -n $NS get limitrange payments-defaults -o jsonpath='{.spec.limits[0].max.memory}'

section "1.2 HPA"
eq "HPA minReplicas=2" "2" k -n $NS get hpa checkout -o jsonpath='{.spec.minReplicas}'
eq "HPA maxReplicas=8" "8" k -n $NS get hpa checkout -o jsonpath='{.spec.maxReplicas}'
eq "HPA CPU 60%" "60" k -n $NS get hpa checkout -o jsonpath='{.spec.metrics[0].resource.target.averageUtilization}'
eq "Scale-down window 120s" "120" k -n $NS get hpa checkout -o jsonpath='{.spec.behavior.scaleDown.stabilizationWindowSeconds}'

section "1.3 Priority & PDB"
eq "PriorityClass value" "1000000" k get priorityclass platform-critical -o jsonpath='{.value}'
eq "Deployment uses PriorityClass" "platform-critical" k -n $NS get deploy checkout -o jsonpath='{.spec.template.spec.priorityClassName}'
eq "PDB minAvailable=1" "1" k -n $NS get pdb checkout-pdb -o jsonpath='{.spec.minAvailable}'
eq "TopologySpread maxSkew=1" "1" k -n $NS get deploy checkout -o jsonpath='{.spec.template.spec.topologySpreadConstraints[0].maxSkew}'
eq "TopologySpread across nodes (topologyKey=kubernetes.io/hostname)" "kubernetes.io/hostname" \
  k -n $NS get deploy checkout -o jsonpath='{.spec.template.spec.topologySpreadConstraints[0].topologyKey}'
check "TopologySpread labelSelector selects the checkout pods" bash -c \
  "kubectl -n $NS get deploy checkout -o json | jq -e '.spec.template as \$t | .spec.template.spec.topologySpreadConstraints[0].labelSelector.matchLabels
     | (. != null and length > 0) and (to_entries | all(\$t.metadata.labels[.key] == .value))'"

section "1.4 NetworkPolicies"
for np in default-deny allow-dns allow-from-frontend allow-same-namespace; do
  check "NetworkPolicy $np exists" k -n $NS get networkpolicy $np
done
eq "default-deny blocks Ingress+Egress" "Ingress Egress" k -n $NS get networkpolicy default-deny -o jsonpath='{.spec.policyTypes[*]}'
check "allow-dns: egress to kube-system/k8s-app=kube-dns on UDP+TCP 53" bash -c \
  "kubectl -n $NS get networkpolicy allow-dns -o json | jq -e 'any(.spec.egress[]?;
     ([.ports[]? | select(.port == 53 or .port == \"53\") | .protocol // \"TCP\"] | (index(\"UDP\") != null and index(\"TCP\") != null))
     and any(.to[]?; .podSelector.matchLabels[\"k8s-app\"] == \"kube-dns\"
                     and .namespaceSelector.matchLabels[\"kubernetes.io/metadata.name\"] == \"kube-system\"))'"
check "allow-from-frontend: app=checkout, TCP 80, only from namespaces team=frontend" bash -c \
  "kubectl -n $NS get networkpolicy allow-from-frontend -o json | jq -e '.spec.podSelector.matchLabels.app == \"checkout\"
     and (.spec.ingress | length == 1)
     and all(.spec.ingress[0].from[]; .namespaceSelector.matchLabels.team == \"frontend\")
     and any(.spec.ingress[0].ports[]?; .port == 80 and (.protocol // \"TCP\") == \"TCP\")'"

section "1.5 Storage"
eq "StorageClass Retain" "Retain" k get sc fast-retain -o jsonpath='{.reclaimPolicy}'
eq "StorageClass WaitForFirstConsumer" "WaitForFirstConsumer" k get sc fast-retain -o jsonpath='{.volumeBindingMode}'
eq "PVC ledger-data Bound" "Bound" k -n $NS get pvc ledger-data -o jsonpath='{.status.phase}'

section "1.6 OpenCost"
F16=/tmp/cost-by-namespace.json
check "cost-by-namespace.json: accumulated (exactly one entry in .data)" jq -e '.data | length == 1' $F16
check "cost-by-namespace.json: 24h window" jq -e \
  '.data[0] | to_entries | map(.value.window | ((.end | fromdate) - (.start | fromdate))) | all(. == 86400)' $F16
check "cost-by-namespace.json: aggregated by namespace" jq -e \
  '.data[0] | to_entries | map(select(.key | startswith("__") | not)) | length > 0 and all(.key == .value.properties.namespace)' $F16
check "/tmp/top-namespace.txt exists and is not empty" test -s /tmp/top-namespace.txt
TOP16="$(jq -r '.data[0] | to_entries | map(select(.key | startswith("__") | not)) | max_by(.value.totalCost) | .key' $F16 2>/dev/null)"
check "/tmp/top-namespace.txt names the most expensive namespace${TOP16:+ ($TOP16)}" bash -c \
  "[[ -n '$TOP16' && \$(tr -d '[:space:]' < /tmp/top-namespace.txt 2>/dev/null) == '$TOP16' ]]"

section "1.7 Right-Sizing"
eq "Replicas=2" "2" k -n rightsizing get deploy oversized -o jsonpath='{.spec.replicas}'
check "No CPU limit" bash -c \
  "kubectl -n rightsizing get deploy oversized >/dev/null 2>&1 && [[ -z \$(kubectl -n rightsizing get deploy oversized -o jsonpath='{.spec.template.spec.containers[0].resources.limits.cpu}') ]]"

section "1.8 Kustomize tenants"
eq "team-a Quota cpu=2" "2" k -n team-a get resourcequota tenant-quota -o jsonpath='{.spec.hard.requests\.cpu}'
eq "team-b Quota cpu=6" "6" k -n team-b get resourcequota tenant-quota -o jsonpath='{.spec.hard.requests\.cpu}'
eq "team-a-devs can deploy in team-a" "yes" k auth can-i create deploy -n team-a --as=x --as-group=team-a-devs

section "1.9 Dedicated node pool"
eq "Node cnpe-worker2 has pool=platform" "platform" k get node cnpe-worker2 -o jsonpath='{.metadata.labels.pool}'
check "All platform-agent pods on cnpe-worker2" bash -c \
  "[[ \$(kubectl -n platform-system get pods -l app=platform-agent -o jsonpath='{.items[*].spec.nodeName}' | tr ' ' '\\n' | sort -u) == cnpe-worker2 ]]"
eq "Toleration set" "dedicated" k -n platform-system get deploy platform-agent -o jsonpath='{.spec.template.spec.tolerations[0].key}'

section "1.10 StatefulSet"
eq "Headless Service" "None" k -n data get svc kv -o jsonpath='{.spec.clusterIP}'
eq "serviceName=kv" "kv" k -n data get sts kv -o jsonpath='{.spec.serviceName}'
check "PVC data-kv-0 Bound" bash -c "[[ \$(kubectl -n data get pvc data-kv-0 -o jsonpath='{.status.phase}') == Bound ]]"

section "1.11 Scoped Quotas"
eq "critical-quota scoped to platform-critical" "platform-critical" k -n $NS get quota critical-quota -o jsonpath='{.spec.scopeSelector.matchExpressions[0].values[0]}'
# accept both forms: spec.scopes: [BestEffort]  or  spec.scopeSelector (scopeName: BestEffort, operator: Exists)
check "no-besteffort scoped to BestEffort (scopes or scopeSelector)" bash -c \
  "kubectl -n $NS get quota no-besteffort -o json | jq -e '((.spec.scopes // []) | index(\"BestEffort\")) or
     any(.spec.scopeSelector.matchExpressions[]?; .scopeName == \"BestEffort\" and .operator == \"Exists\")'"
eq "no-besteffort allows 0 pods" "0" k -n $NS get quota no-besteffort -o jsonpath='{.spec.hard.pods}'

section "1.12 Capacity analysis"
if active; then
  # Recompute the expected values from the live cluster (running pods, app containers only)
  JQ_CPU='def mcpu: if . == null then 0 elif test("m$") then (.[:-1] | tonumber) else (tonumber * 1000) end;
          [.items[] | {node: .spec.nodeName, ns: .metadata.namespace,
                       cpu: ([.spec.containers[].resources.requests.cpu | mcpu] | add)}]'
  PODS_JSON=$(kubectl get pods -A --field-selector=status.phase=Running -o json 2>/dev/null)
  EXP_NODES=$(jq -r "$JQ_CPU"' | group_by(.node)[] | "\(.[0].node) \(map(.cpu) | add | floor)"' <<<"$PODS_JSON" | sort)
  EXP_TOP=$(jq -r "$JQ_CPU"' | group_by(.ns) | map({ns: .[0].ns, cpu: (map(.cpu) | add)}) | max_by(.cpu) | .ns' <<<"$PODS_JSON")

  check "/tmp/node-requests.txt exists and is not empty" test -s /tmp/node-requests.txt
  # normalize: collapse whitespace, strip a trailing "m", sort
  ACT_NODES=$(sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//; s/m$//' /tmp/node-requests.txt 2>/dev/null | grep . | sort)
  if [[ -n "$ACT_NODES" && "$ACT_NODES" == "$EXP_NODES" ]]; then
    pass "/tmp/node-requests.txt matches the CPU requests per node"
  else
    fail "/tmp/node-requests.txt matches the CPU requests per node"
    echo "     expected:"; sed 's/^/       /' <<<"$EXP_NODES"
    echo "     got:";      sed 's/^/       /' <<<"${ACT_NODES:-(nothing)}"
    echo "     (values change when pods start/stop – rerun your command right before verify)"
  fi

  check "/tmp/top-requests-ns.txt exists and is not empty" test -s /tmp/top-requests-ns.txt
  eq "/tmp/top-requests-ns.txt names the namespace with the highest CPU requests" "$EXP_TOP" \
    bash -c "tr -d '[:space:]' < /tmp/top-requests-ns.txt"
fi

summary
