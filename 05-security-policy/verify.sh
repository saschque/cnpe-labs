#!/usr/bin/env bash
source "$(dirname "$0")/../setup/lib.sh"
k() { kubectl "$@"; }
SA=system:serviceaccount:ci:deployer

section "5.1 / 5.2 Istio"
eq "PeerAuthentication STRICT" "STRICT" k -n shop get peerauthentication default -o jsonpath='{.spec.mtls.mode}'
check "AuthorizationPolicy deny-all" k -n shop get authorizationpolicy deny-all
eq "shop/sleep GET /get → 200" "200" k -n shop exec deploy/sleep -c sleep -- curl -s -o /dev/null -w '%{http_code}' http://httpbin.shop/get
eq "shop/sleep POST /post → 403" "403" k -n shop exec deploy/sleep -c sleep -- curl -s -o /dev/null -w '%{http_code}' -X POST http://httpbin.shop/post
check "legacy/sleep is rejected" bash -c "kubectl -n legacy get deploy sleep >/dev/null 2>&1 && ! kubectl -n legacy exec deploy/sleep -- curl -sf -m 5 http://httpbin.shop/get"

section "5.4 RBAC"
eq "deployer can patch in gb-dev" "yes" k auth can-i patch deploy -n gb-dev --as=$SA
eq "deployer can update in gb-staging" "yes" k auth can-i update deploy -n gb-staging --as=$SA
check "One ClusterRole deployment-updater" k get clusterrole deployment-updater
eq "deployer can NOT delete" "no" k auth can-i delete deploy -n gb-dev --as=$SA
eq "deployer can NOT act in gb-prod" "no" k auth can-i patch deploy -n gb-prod --as=$SA
eq "deployer can list namespaces" "yes" k auth can-i list ns --as=$SA
eq "Token automount disabled" "false" k -n ci get sa deployer -o jsonpath='{.automountServiceAccountToken}'

section "5.5 PSA"
eq "secure-apps warn/audit=restricted" "restricted restricted" k get ns secure-apps -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/warn} {.metadata.labels.pod-security\.kubernetes\.io/audit}'
eq "secure-apps *-version=latest" "latest latest latest" k get ns secure-apps -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce-version} {.metadata.labels.pod-security\.kubernetes\.io/warn-version} {.metadata.labels.pod-security\.kubernetes\.io/audit-version}'
check "A restricted-compliant pod is running in secure-apps" bash -c "kubectl -n secure-apps get pods -o json | jq -e '[.items[] | select(.status.phase==\"Running\" and ((.spec.securityContext.runAsNonRoot // .spec.containers[0].securityContext.runAsNonRoot) == true))] | length>0'"
eq "secure-apps enforce=baseline" "baseline" k get ns secure-apps -o jsonpath='{.metadata.labels.pod-security\.kubernetes\.io/enforce}'
check "Privileged pod is rejected" bash -c "kubectl get ns secure-apps >/dev/null 2>&1 && ! kubectl -n secure-apps run priv-test --dry-run=server --image=nginx --overrides='{\"spec\":{\"containers\":[{\"name\":\"p\",\"image\":\"nginx\",\"securityContext\":{\"privileged\":true}}]}}'"

section "5.6 Kyverno"
for p in require-team-label disallow-latest-tag add-default-resources; do
  check "ClusterPolicy $p exists" k get clusterpolicy $p
done
# require-probes may also be written as a CEL ValidatingPolicy (policies.kyverno.io)
probes() { kubectl get clusterpolicy require-probes -o json 2>/dev/null || kubectl get validatingpolicy require-probes -o json 2>/dev/null; }
check "Policy require-probes exists" probes
check "Deployment without team label is rejected" bash -c "kubectl -n default create deploy kv-test --image=nginx:1.27 --dry-run=server 2>&1 | grep -q require-team-label"
check "Deployment with team label is allowed" bash -c "kubectl -n default create deploy kv-ok --image=nginx:1.27 --dry-run=client -o json | jq '.metadata.labels.team=\"a\"' | kubectl apply --dry-run=server -f - >/dev/null"
check "Image :latest is rejected" bash -c "kubectl -n default run kv-latest --image=nginx:latest --dry-run=server 2>&1 | grep -q disallow-latest-tag"
check "Image without a tag is rejected" bash -c "kubectl -n default run kv-notag --image=nginx --dry-run=server 2>&1 | grep -q disallow-latest-tag"
check "Image with a tag (nginx:1.27) is allowed" kubectl -n default run kv-tag --image=nginx:1.27 --dry-run=server
eq "Pod without requests gets cpu 100m / memory 128Mi" "100m 128Mi" k -n default run kv-mut --image=nginx:1.27 --dry-run=server -o jsonpath='{.spec.containers[0].resources.requests.cpu} {.spec.containers[0].resources.requests.memory}'
eq "require-probes is Audit" "audit" bash -c "$(declare -f probes); probes | jq -r '(.spec.rules[0].validate.failureAction // .spec.validationFailureAction // (.spec.validationActions // [])[0] // \"Audit\") | ascii_downcase'"
check "require-probes checks readinessProbe on Deployments" bash -c "$(declare -f probes); probes | jq -e '.spec | tostring | test(\"readinessProbe\") and test(\"Deployment|deployments\")'"
check "PolicyException: legacy/legacy-app may skip the team label" bash -c "kubectl get ns legacy >/dev/null 2>&1 && kubectl -n legacy create deploy legacy-app --image=nginx:1.27 --dry-run=server >/dev/null"

section "5.7 Gatekeeper"
check "ConstraintTemplate k8srequiredlabels" k get constrainttemplate k8srequiredlabels
eq "Constraint set to deny" "deny" k get k8srequiredlabels ns-must-have-owner -o jsonpath='{.spec.enforcementAction}'
check "Namespace without owner is rejected" bash -c "! kubectl create ns gk-test-no-owner --dry-run=server"

section "5.9 Secure pipeline"
for t in trivy-scan sbom kyverno-test; do
  check "Task $t exists" k -n ci get task $t
done
check "Pipeline secure-pipeline exists" k -n ci get pipeline secure-pipeline
check "Scans run in parallel after clone" bash -c \
  "kubectl -n ci get pipeline secure-pipeline -o json | jq -e '[.spec.tasks[] | select(.name != \"clone\") | (.runAfter // [])] | length == 3 and all(. == [\"clone\"])'"

section "5.10 Istio egress"
eq "Sidecar REGISTRY_ONLY" "REGISTRY_ONLY" k -n shop get sidecar default -o jsonpath='{.spec.outboundTrafficPolicy.mode}'
check "ServiceEntry httpbin-org" k -n shop get serviceentry httpbin-org
eq "example.com blocked (502)" "502" k -n shop exec deploy/sleep -c sleep -- curl -s -o /dev/null -w '%{http_code}' -m 10 http://example.com

section "5.11 Kyverno PSS"
check "ClusterPolicy pss-restricted" k get clusterpolicy pss-restricted
eq "strict-apps has label security=strict" "strict" k get ns strict-apps -o jsonpath='{.metadata.labels.security}'
check "nginx pod in strict-apps rejected" bash -c "kubectl get ns strict-apps >/dev/null 2>&1 && ! kubectl -n strict-apps run pss-test --image=nginx:1.27 --dry-run=server"

section "5.12 Gatekeeper mutation"
check "Assign always-pull" k get assign always-pull
check "Mutation sets label owner=platform" bash -c \
  "kubectl -n shop run mut-verify --image=nginx:1.27 --dry-run=server -o jsonpath='{.metadata.labels.owner}' | grep -q platform"

section "5.13 RBAC audit"
check "/tmp/cluster-admins.txt contains legacy-bot" grep -q legacy-bot /tmp/cluster-admins.txt
check "/tmp/secret-readers.txt contains debugger" grep -q debugger /tmp/secret-readers.txt
check "legacy-bot can no longer read secrets" bash -c \
  "kubectl -n ci get sa legacy-bot >/dev/null 2>&1 && [[ \$(kubectl auth can-i list secrets -A --as=system:serviceaccount:ci:legacy-bot) == no ]]"
check "legacy-bot has view in ci (RoleBinding)" bash -c "kubectl -n ci get rolebinding -o json | jq -e 'any(.items[]; .roleRef.kind==\"ClusterRole\" and .roleRef.name==\"view\" and any(.subjects[]?; .kind==\"ServiceAccount\" and .name==\"legacy-bot\"))'"
eq "legacy-bot can list pods in ci" "yes" k auth can-i list pods -n ci --as=system:serviceaccount:ci:legacy-bot
eq "legacy-bot cannot list pods in default" "no" bash -c "kubectl auth can-i list pods -n default --as=system:serviceaccount:ci:legacy-bot 2>/dev/null | cut -d' ' -f1"

summary
