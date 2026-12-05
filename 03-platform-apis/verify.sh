#!/usr/bin/env bash
source "$(dirname "$0")/../setup/lib.sh"
k() { kubectl "$@"; }
TMPNS="verify-$$"

CRD=databases.platform.example.org
# try_db '<spec as flow YAML>' [version] → succeeds if the API server accepts the object (dry-run)
try_db() { kubectl apply --dry-run=server -f - >/dev/null 2>&1 <<EOF
apiVersion: platform.example.org/${2:-v1alpha1}
kind: Database
metadata: {name: verify-db, namespace: default}
spec: $1
EOF
}
crdjp() { k get crd $CRD -o jsonpath="$1"; }
# rejected: only meaningful if the CRD exists (otherwise every apply fails)
rejected() { k get crd $CRD >/dev/null 2>&1 && ! try_db "$@"; }

section "3.1 Database CRD"
check "CRD $CRD exists" k get crd $CRD
eq "Kind Database, plural databases, namespaced" "Database databases Namespaced" crdjp '{.spec.names.kind} {.spec.names.plural} {.spec.scope}'
eq "Short name db" "db" crdjp '{.spec.names.shortNames[0]}'
check "Category platform" bash -c "kubectl get crd $CRD -o jsonpath='{.spec.names.categories[*]}' | grep -qw platform"
eq "Status subresource" "{}" crdjp '{.spec.versions[?(@.name=="v1alpha1")].subresources.status}'
check "Printer columns ENGINE, VERSION, PHASE, AGE" bash -c \
  "[[ \$(kubectl get crd $CRD -o json | jq -r '[.spec.versions[] | select(.name==\"v1alpha1\") | .additionalPrinterColumns[]?.name | ascii_upcase] | sort | join(\",\")') == AGE,ENGINE,PHASE,VERSION ]]"
eq "Columns point to the right fields" ".spec.engine .spec.version .status.phase" bash -c \
  "kubectl get crd $CRD -o json | jq -r '[.spec.versions[] | select(.name==\"v1alpha1\") | .additionalPrinterColumns[]? | select(.name | ascii_upcase | IN(\"ENGINE\",\"VERSION\",\"PHASE\")) | .jsonPath] | join(\" \")'"
check "A valid Database is accepted" try_db '{engine: postgres, version: "16"}'
eq "Defaults: storageGB 10, highAvailability false" "10 false" bash -c \
  "kubectl apply --dry-run=server -o jsonpath='{.spec.storageGB} {.spec.highAvailability}' -f - <<'EOF'
apiVersion: platform.example.org/v1alpha1
kind: Database
metadata: {name: verify-db, namespace: default}
spec: {engine: postgres, version: '16'}
EOF"
check "engine=oracle is rejected" rejected '{engine: oracle, version: "1"}'
check "storageGB=500 is rejected" rejected '{engine: postgres, version: "16", storageGB: 500}'
check "Missing version is rejected" rejected '{engine: postgres}'

section "3.2 CEL & versions"
check "HA with 20 GB is accepted" try_db '{engine: postgres, version: "16", highAvailability: true, storageGB: 20}'
check "HA with 10 GB is rejected" rejected '{engine: postgres, version: "16", highAvailability: true}'
if active; then   # immutability can only be tested on an existing object
  try_db '{engine: postgres, version: "16"}' && kubectl apply -f - >/dev/null 2>&1 <<'EOF'
apiVersion: platform.example.org/v1alpha1
kind: Database
metadata: {name: verify-immutable, namespace: default}
spec: {engine: postgres, version: "16"}
EOF
  check "engine cannot be changed after creation" bash -c \
    "kubectl -n default get database verify-immutable >/dev/null 2>&1 &&
     ! kubectl -n default patch database verify-immutable --type=merge -p '{\"spec\":{\"engine\":\"mysql\"}}' --dry-run=server >/dev/null 2>&1"
  kubectl -n default delete database verify-immutable --ignore-not-found >/dev/null 2>&1
fi
eq "v1beta1 served, not storage" "true false" crdjp '{.spec.versions[?(@.name=="v1beta1")].served} {.spec.versions[?(@.name=="v1beta1")].storage}'
eq "v1alpha1 is the storage version" "true" crdjp '{.spec.versions[?(@.name=="v1alpha1")].storage}'
eq "v1alpha1 deprecated" "true" crdjp '{.spec.versions[?(@.name=="v1alpha1")].deprecated}'
check "v1alpha1 has a deprecation warning" bash -c \
  "[[ -n \$(kubectl get crd $CRD -o jsonpath='{.spec.versions[?(@.name==\"v1alpha1\")].deprecationWarning}') ]]"

section "3.3 Crossplane WebApp"
eq "XRD Established" "True" k get xrd webapps.platform.example.org -o jsonpath='{.status.conditions[?(@.type=="Established")].status}'
eq "WebApp shop Ready" "True" k -n team-a get webapp shop -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
eq "Deployment shop has 2 replicas" "2" k -n team-a get deploy shop -o jsonpath='{.spec.replicas}'
eq "status.url set" "http://shop.team-a.svc" k -n team-a get webapp shop -o jsonpath='{.status.url}'

section "3.4 Crossplane Troubleshooting"
eq "WebApp broken Ready" "True" k -n team-a get webapp broken -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'

section "3.6 Kyverno generate"
if active; then   # creates throwaway namespaces – only when this section is selected
  k create ns "$TMPNS" >/dev/null 2>&1 && k label ns "$TMPNS" platform.example.org/tenant=true team=verify >/dev/null 2>&1
  k create ns "$TMPNS-plain" >/dev/null 2>&1     # without the tenant label: must get nothing
  sleep 8
fi
check "Quota generated" k -n "$TMPNS" get resourcequota tenant-quota
check "NetworkPolicy generated" k -n "$TMPNS" get networkpolicy default-deny
eq "LimitRange with default CPU request generated" "100m" k -n "$TMPNS" get limitrange tenant-defaults -o jsonpath='{.spec.limits[0].defaultRequest.cpu}'
eq "RoleBinding for verify-devs" "verify-devs" k -n "$TMPNS" get rolebinding team-edit -o jsonpath='{.subjects[0].name}'
check "Namespace without tenant label gets nothing" bash -c \
  "[[ -z \$(kubectl -n $TMPNS-plain get resourcequota,networkpolicy,rolebinding -o name 2>/dev/null | grep -E 'tenant-quota|default-deny|team-edit') ]]"
active && k delete ns "$TMPNS" "$TMPNS-plain" --wait=false >/dev/null 2>&1

section "3.7 Self-service workflow"
check "WorkflowTemplate provision-tenant exists" k -n argo get workflowtemplate provision-tenant
check "At least one tenant-* namespace with WebApp welcome" bash -c \
  "kubectl get webapp -A --no-headers 2>/dev/null | grep -q '^tenant-.* welcome '"
check "A WebApp welcome in a tenant-* namespace is Ready" bash -c \
  "kubectl get webapp -A -o json | jq -e '[.items[] | select(.metadata.name == \"welcome\" and (.metadata.namespace | startswith(\"tenant-\"))) | select(any(.status.conditions[]?; .type == \"Ready\" and .status == \"True\"))] | length > 0'"

section "3.8 RBAC"
check "Role webapp-author exists in team-a" k -n team-a get role webapp-author
can() { k auth can-i "$1" "$2" -n team-a --as=u --as-group=team-a-devs 2>/dev/null; }
# WebApps via SubjectAccessReview – `kubectl auth can-i` says "no" while the WebApp CRD is not installed
can_webapp() { kubectl create -o jsonpath='{.status.allowed}' -f - 2>/dev/null <<EOF
apiVersion: authorization.k8s.io/v1
kind: SubjectAccessReview
spec:
  user: u
  groups: [team-a-devs]
  resourceAttributes: {namespace: ${2:-team-a}, verb: $1, group: platform.example.org, resource: webapps}
EOF
}
for v in create get update delete; do
  eq "team-a-devs can $v WebApps" "true" can_webapp $v
done
for r in deployments services; do
  eq "team-a-devs can read $r" "yes" can list $r
  eq "team-a-devs can NOT create $r" "no" can create $r
  eq "team-a-devs can NOT delete $r" "no" can delete $r
done
eq "No rights outside team-a" "false" can_webapp create default

section "3.9 Size profiles"
eq "Composition webapp-sized with label profile=sized" "sized" k get composition webapp-sized -o jsonpath='{.metadata.labels.profile}'
eq "catalog uses the selector" "sized" k -n team-a get webapp catalog -o jsonpath='{.spec.crossplane.compositionSelector.matchLabels.profile}'
eq "catalog: 2 replicas, 256Mi" "2 256Mi" k -n team-a get deploy catalog -o jsonpath='{.spec.replicas} {.spec.template.spec.containers[0].resources.requests.memory}'

section "3.10 Reporting status back"
eq "status.availableReplicas=2" "2" k -n team-a get webapp catalog -o jsonpath='{.status.availableReplicas}'
check "Printer column AVAILABLE (or READY) shows status.availableReplicas" bash -c \
  "kubectl get xrd webapps.platform.example.org -o json | jq -e '[.spec.versions[] | select(.name==\"v1alpha1\") | .additionalPrinterColumns[]? | select((.name | ascii_upcase) == \"AVAILABLE\" or (.name | ascii_upcase) == \"READY\") | .jsonPath] | index(\".status.availableReplicas\") != null'"

section "3.11 Guardrails"
check "ClusterPolicy webapp-guardrails exists" k get clusterpolicy webapp-guardrails
# try_webapp <namespace> '<spec>' → succeeds if the API server (incl. Kyverno) accepts it
try_webapp() { kubectl apply --dry-run=server -f - >/dev/null 2>&1 <<EOF
apiVersion: platform.example.org/v1alpha1
kind: WebApp
metadata: {name: guardrail-test, namespace: $1}
spec: $2
EOF
}
if active; then
  DEVNS="verify-dev-$$"; k create ns $DEVNS >/dev/null 2>&1 && k label ns $DEVNS env=dev >/dev/null 2>&1
  check "dev: a valid WebApp is accepted (2 replicas, small)" try_webapp $DEVNS '{image: nginx:1.27, replicas: 2, size: small}'
  check "dev: 3 replicas are rejected" bash -c "$(declare -f try_webapp); ! try_webapp $DEVNS '{image: nginx:1.27, replicas: 3}'"
  check "dev: size large is rejected" bash -c "$(declare -f try_webapp); ! try_webapp $DEVNS '{image: nginx:1.27, replicas: 1, size: large}'"
  check "outside dev: 5 replicas are allowed" try_webapp team-a '{image: nginx:1.27, replicas: 5}'
  check "everywhere: :latest is rejected" bash -c "$(declare -f try_webapp); kubectl get ns team-a >/dev/null 2>&1 && ! try_webapp team-a '{image: \"nginx:latest\"}'"
  k delete ns $DEVNS --wait=false >/dev/null 2>&1
fi

section "3.12 Package lifecycle"
eq "revisionActivationPolicy=Manual" "Manual" k get function function-patch-and-transform -o jsonpath='{.spec.revisionActivationPolicy}'
check "At least 2 FunctionRevisions" bash -c "[[ \$(kubectl get functionrevisions --no-headers | grep -c patch-and-transform) -ge 2 ]]"
check "Exactly one active revision and the function is healthy again" bash -c \
  "[[ \$(kubectl get functionrevisions -o json | jq '[.items[] | select(.spec.packageImage // .spec.image | test(\"patch-and-transform\")) | select(.spec.desiredState == \"Active\")] | length') -eq 1 &&
     \$(kubectl get function function-patch-and-transform -o jsonpath='{.status.conditions[?(@.type==\"Healthy\")].status}') == True ]]"

summary
