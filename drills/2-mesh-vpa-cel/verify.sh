#!/usr/bin/env bash
# Checks drills D10–D12. Usage: ./drills/2-mesh-vpa-cel/verify.sh [D10 D11 D12a D12b]
source "$(dirname "$0")/../../setup/lib.sh"
k() { kubectl "$@" 2>/dev/null; }
J() { jq -e "$1" >/dev/null; }          # J '<filter>' <<<"$json"

# ---------- D10 ----------
section "D10 Linkerd"
if active; then
  code() { kubectl -n dr-mesh exec "deploy/$1" -c "$1" -- curl -s -o /dev/null -w '%{http_code}' -m 5 catalog 2>/dev/null; }
  srv() { k -n dr-mesh get server.policy.linkerd.io catalog -o json | jq -e '.spec.podSelector.matchLabels.app=="catalog" and ((.spec.port|tostring)=="8080" or .spec.port=="http")'; }
  check "Server catalog covers the port the catalog pods listen on" srv
  denied() { srv >/dev/null && [[ $(code crawler) == 403 ]]; }
  check "crawler → catalog denied (403)" denied
  allowed() { srv >/dev/null && [[ $(code storefront) == 200 ]]; }
  check "storefront → catalog allowed" allowed
  R=$(k -n dr-mesh get httproute catalog-split -o json)
  check "HTTPRoute catalog-split: parent is Service catalog" J 'any(.spec.parentRefs[]; .name=="catalog" and .kind=="Service")' <<<"$R"
  check "default rule: catalog-stable : catalog-next = 70 : 30" J 'any(.spec.rules[]; (.matches // [] | map(select(.headers)) | length)==0 and ((.backendRefs | map(select(.name=="catalog-stable"))[0].weight) as $a | (.backendRefs | map(select(.name=="catalog-next"))[0].weight) as $b | $a > 0 and $a * 3 == $b * 7))' <<<"$R"
  check "header x-preview: true → only catalog-next" J 'any(.spec.rules[]; any(.matches[]?.headers[]?; (.name|ascii_downcase)=="x-preview" and .value=="true") and ([.backendRefs[].name]==["catalog-next"]))' <<<"$R"
  check "route accepted by Linkerd" J 'any(.status.parents[]?.conditions[]; .type=="Accepted" and .status=="True")' <<<"$R"
  preview() { [[ $(kubectl -n dr-mesh exec deploy/storefront -c storefront -- sh -c 'for i in 1 2 3 4 5 6; do curl -s -m 5 -H "x-preview: true" catalog; done' 2>/dev/null | sort -u) == "catalog next" ]]; }
  check "preview requests really reach catalog-next" preview
fi

# ---------- D11 ----------
section "D11 VPA"
if active; then
  F=/tmp/dr-vpa/cache.yaml
  check "VPA cache-vpa added to $F" bash -c "grep -q 'kind: *VerticalPodAutoscaler' $F && grep -q 'name: *cache-vpa' $F"
  check "StatefulSet in the file unchanged (10m / 10Mi)" bash -c "grep -q 'name: *cache-vpa' $F && grep -q 'cpu: *10m' $F && grep -q 'memory: *10Mi' $F"
  V=$(k -n dr-vpa get vpa cache-vpa -o json)
  check "targets StatefulSet cache" J '.spec.targetRef | .kind=="StatefulSet" and .name=="cache"' <<<"$V"
  check "applies recommendations only at pod creation" J '.spec.updatePolicy.updateMode=="Initial"' <<<"$V"
  check "min cpu 25m / memory 32Mi" J 'any(.spec.resourcePolicy.containerPolicies[]; .minAllowed.cpu=="25m" and .minAllowed.memory=="32Mi")' <<<"$V"
  check "max cpu 100m / memory 64Mi" J 'any(.spec.resourcePolicy.containerPolicies[]; (.maxAllowed.cpu=="100m" or (.maxAllowed.cpu|tostring)=="0.1") and .maxAllowed.memory=="64Mi")' <<<"$V"
  sts_same() { [[ -n "$V" && $(k -n dr-vpa get sts cache -o jsonpath='{.spec.template.spec.containers[0].resources.requests}') == '{"cpu":"10m","memory":"10Mi"}' ]]; }
  check "StatefulSet in the cluster unchanged" sts_same
  P=$(k -n dr-vpa get pod cache-0 -o json)
  check "pod cache-0 runs with the VPA requests" J '(.metadata.annotations.vpaUpdates // "" | test("cache-vpa")) and .spec.containers[0].resources.requests.cpu != "10m"' <<<"$P"
fi

# ---------- D12a ----------
section "D12a Kyverno mutation (CEL)"
if active; then
  M=$(k -n dr-scan get namespacedmutatingpolicy scan-label -o json)
  check "policy scan-label: pods on CREATE and UPDATE" J 'any(.spec.matchConstraints.resourceRules[]; (.resources|index("pods")) and (.operations|index("CREATE")) and (.operations|index("UPDATE")))' <<<"$M"
  eq "pod p-new has scan=pending" "pending" k -n dr-scan get pod p-new -o jsonpath='{.metadata.labels.scan}'
  eq "pod p-done kept scan=done" "done" k -n dr-scan get pod p-done -o jsonpath='{.metadata.labels.scan}'
  scan() { kubectl -n dr-scan run dr-t --image=nginx:1.27-alpine "$@" --dry-run=server -o jsonpath='{.metadata.labels.scan}' 2>/dev/null; }
  kept() { [[ $(scan) == pending && $(scan -l scan=x) == x ]]; }
  eq "new pod without label gets scan=pending" "pending" scan
  check "existing scan label is kept" kept
  deploy_ok() { kubectl -n dr-scan get namespacedmutatingpolicy scan-label >/dev/null 2>&1 &&
    kubectl -n dr-scan create deploy dr-t --image=nginx:1.27-alpine --dry-run=server 2>&1 | grep -q 'server dry run'; }
  check "Deployments in dr-scan still work" deploy_ok
fi

# ---------- D12b ----------
section "D12b Kyverno validation (CEL)"
if active; then
  deploy() {   # deploy <ns> [team] → server-side dry-run of a Deployment
    kubectl -n "$1" create deploy dr-t --image=nginx:1.27-alpine --dry-run=client -o json |
      jq --arg t "${2:-}" 'if $t != "" then .metadata.labels.team=$t else . end' | kubectl apply --dry-run=server -f - 2>&1; }
  eq "dr-require-team denies (not audit)" '["Deny"]' k get validatingpolicy dr-require-team -o jsonpath='{.spec.validationActions}'
  check "dr-cel: without team rejected" bash -c "$(declare -f deploy); deploy dr-cel | grep -q dr-require-team"
  check "message 'team label required'" bash -c "$(declare -f deploy); deploy dr-cel | grep -q 'team label required'"
  check "dr-cel: with team allowed" bash -c "$(declare -f deploy); deploy dr-cel | grep -q dr-require-team && deploy dr-cel a | grep -q 'server dry run'"
  check "dr-cel-dev: without team allowed" bash -c "$(declare -f deploy); deploy dr-cel | grep -q dr-require-team && deploy dr-cel-dev | grep -q 'server dry run'"
fi

summary
