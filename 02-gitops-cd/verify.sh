#!/usr/bin/env bash
source "$(dirname "$0")/../setup/lib.sh"
k() { kubectl "$@"; }
app() { k -n argocd get application "$1" -o jsonpath="$2"; }

section "2.1 Argo CD Application"
eq "guestbook Synced" "Synced" app guestbook '{.status.sync.status}'
eq "guestbook Healthy" "Healthy" app guestbook '{.status.health.status}'
eq "selfHeal enabled" "true" app guestbook '{.spec.syncPolicy.automated.selfHeal}'

section "2.2 ApplicationSet"
check "ApplicationSet guestbook-envs exists" k -n argocd get applicationset guestbook-envs
for env in dev staging prod; do
  check "Application guestbook-$env exists" k -n argocd get application guestbook-$env
done
check "prod without auto-sync" bash -c \
  "kubectl -n argocd get application guestbook-prod >/dev/null 2>&1 && [[ -z \$(kubectl -n argocd get application guestbook-prod -o jsonpath='{.spec.syncPolicy.automated}') ]]"
eq "staging replicaCount=2" "2" app guestbook-staging '{.spec.source.helm.parameters[?(@.name=="replicaCount")].value}'

section "2.3 Sync waves & hooks"
check "Application waves: last sync succeeded" bash -c \
  "[[ \$(kubectl -n argocd get application waves -o jsonpath='{.status.operationState.phase}') == Succeeded ]]"
res() { k -n argocd get application waves -o json | jq -r --arg n "$1" \
  '[.status.operationState.syncResult.resources[]? | select(.name == $n)] | first | "\(.hookType // "-") \(.syncPhase // "-")"'; }
eq "db-migrate ran as PreSync hook" "PreSync PreSync" res db-migrate
eq "smoke-test ran as PostSync hook" "PostSync PostSync" res smoke-test
eq "ConfigMap app-config in wave -1" "-1" \
  k -n waves get configmap app-config -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/sync-wave}'
eq "Deployment web in wave 0" "0" \
  k -n waves get deploy web -o jsonpath='{.metadata.annotations.argocd\.argoproj\.io/sync-wave}'
check "db-migrate was deleted after success (HookSucceeded)" bash -c \
  "! kubectl -n waves get job db-migrate >/dev/null 2>&1 && kubectl get ns waves >/dev/null 2>&1"

section "2.4 / 2.5 Flux"
eq "Kustomization podinfo Ready" "True" k -n flux-system get kustomization podinfo -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
eq "HelmRelease podinfo-helm Ready" "True" k -n podinfo-helm get helmrelease podinfo-helm -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}'
# the Deployment name depends on releaseName – look it up instead of guessing
eq "HelmRelease: Deployment has 2 replicas" "2" k -n podinfo-helm get deploy -o jsonpath='{.items[0].spec.replicas}'
check "HelmRelease: ui.message 'Hello CNPE' reaches the pods (nested values)" bash -c \
  "kubectl -n podinfo-helm get deploy -o json | jq -e '[.items[0].spec.template.spec.containers[0].env[]? | select(.name == \"PODINFO_UI_MESSAGE\") | .value] == [\"Hello CNPE\"]'"
eq "HelmRelease: max. 3 upgrade retries" "3" k -n podinfo-helm get helmrelease podinfo-helm -o jsonpath='{.spec.upgrade.remediation.retries}'
check "HelmRelease: rollback after the last failed upgrade (not uninstall)" bash -c \
  "kubectl -n podinfo-helm get helmrelease podinfo-helm >/dev/null 2>&1 && [[ \$(kubectl -n podinfo-helm get helmrelease podinfo-helm -o jsonpath='{.spec.upgrade.remediation.strategy}') != uninstall ]]"

section "2.6 Broken App"
eq "broken-app Synced" "Synced" app broken-app '{.status.sync.status}'
eq "broken-app Healthy" "Healthy" app broken-app '{.status.health.status}'

section "2.7 Tekton"
check "Task lint-yaml exists" k -n ci get task lint-yaml
check "Pipeline ci-pipeline exists" k -n ci get pipeline ci-pipeline
check "At least one successful PipelineRun" bash -c \
  "kubectl -n ci get pipelineruns -o jsonpath='{.items[*].status.conditions[0].reason}' | grep -q Succeeded"

section "2.8 Argo Workflows"
check "WorkflowTemplate platform-dag exists" k -n argo get workflowtemplate platform-dag
check "DAG: validate -> build-a + build-b -> publish" bash -c \
  "kubectl -n argo get workflowtemplate platform-dag -o json | jq -e '
     def deps: ((.dependencies // []) + ((.depends // \"\") | [scan(\"[A-Za-z0-9-]+\")]
                | map(select(. != \"Succeeded\" and . != \"Failed\" and . != \"Skipped\" and . != \"Errored\")))) | unique;
     [.spec.templates[].dag.tasks[]?] | INDEX(.name) as \$t
     | (\$t[\"validate\"] | deps) == [] and (\$t[\"build-a\"] | deps) == [\"validate\"]
       and (\$t[\"build-b\"] | deps) == [\"validate\"] and (\$t[\"publish\"] | deps) == [\"build-a\",\"build-b\"]'"
check "A workflow from platform-dag succeeded" bash -c \
  "kubectl -n argo get wf -o json | jq -e '[.items[] | select(.spec.workflowTemplateRef.name == \"platform-dag\" and .status.phase == \"Succeeded\")] | length > 0'"
check "CronWorkflow nightly-cleanup daily at 02:00" bash -c \
  "kubectl -n argo get cronworkflow nightly-cleanup -o json | jq -e '((.spec.schedules // []) + [.spec.schedule // empty]) | index(\"0 2 * * *\") != null'"
eq "CronWorkflow timezone Europe/Berlin" "Europe/Berlin" k -n argo get cronworkflow nightly-cleanup -o jsonpath='{.spec.timezone}'
eq "CronWorkflow Forbid" "Forbid" k -n argo get cronworkflow nightly-cleanup -o jsonpath='{.spec.concurrencyPolicy}'
eq "CronWorkflow keeps 3 successful runs" "3" k -n argo get cronworkflow nightly-cleanup -o jsonpath='{.spec.successfulJobsHistoryLimit}'

section "2.9 Flagger"
check "Canary podinfo exists" k -n canary-demo get canary podinfo
eq "maxWeight=50" "50" k -n canary-demo get canary podinfo -o jsonpath='{.spec.analysis.maxWeight}'
check "Primary deployment created" k -n canary-demo get deploy podinfo-primary

section "2.10 AppProject"
check "AppProject team-a exists" k -n argocd get appproject team-a
eq "Destination only team-a-*" "team-a-*" k -n argocd get appproject team-a -o jsonpath='{.spec.destinations[0].namespace}'
eq "Only Namespace cluster-scoped" "Namespace" k -n argocd get appproject team-a -o jsonpath='{.spec.clusterResourceWhitelist[*].kind}'
eq "Destination server in-cluster" "https://kubernetes.default.svc" k -n argocd get appproject team-a -o jsonpath='{.spec.destinations[0].server}'
check "Source only argocd-example-apps" bash -c \
  "[[ \$(kubectl -n argocd get appproject team-a -o jsonpath='{.spec.sourceRepos[*]}') == https://github.com/argoproj/argocd-example-apps* ]]"
eq "Blacklist ResourceQuota, LimitRange, NetworkPolicy" "LimitRange NetworkPolicy ResourceQuota" \
  bash -c "kubectl -n argocd get appproject team-a -o jsonpath='{.spec.namespaceResourceBlacklist[*].kind}' | tr ' ' '\n' | sort | xargs"
check "Role ci may sync the project's Applications" bash -c \
  "kubectl -n argocd get appproject team-a -o json | jq -e '.spec.roles[]? | select(.name == \"ci\") | .policies[]
     | gsub(\" \"; \"\") | test(\"^p,proj:team-a:ci,applications,(sync|\\\\*),team-a/\\\\*,allow$\")' | grep -q true"
eq "team-a-guestbook Synced" "Synced" app team-a-guestbook '{.status.sync.status}'
eq "team-a-guestbook Healthy" "Healthy" app team-a-guestbook '{.status.health.status}'
if active; then   # test the guardrail ourselves with a throwaway Application (destination: default)
  kubectl apply -f - >/dev/null 2>&1 <<'EOA'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: verify-team-a-default, namespace: argocd}
spec:
  project: team-a
  source: {repoURL: https://github.com/argoproj/argocd-example-apps, targetRevision: HEAD, path: guestbook}
  destination: {server: https://kubernetes.default.svc, namespace: default}
EOA
  for i in $(seq 1 15); do
    kubectl -n argocd get application verify-team-a-default -o jsonpath='{.status.conditions[*].type}' 2>/dev/null | grep -q InvalidSpecError && break
    sleep 2
  done
  check "Project rejects destination namespace default (InvalidSpecError)" bash -c \
    "kubectl -n argocd get application verify-team-a-default -o jsonpath='{.status.conditions[*].type}' | grep -q InvalidSpecError"
  kubectl -n argocd delete application verify-team-a-default --wait=false >/dev/null 2>&1
fi

section "2.11 ApplicationSet Git directories"
check "Application helm-guestbook created" k -n argocd get application helm-guestbook
check "Application kustomize-guestbook created" k -n argocd get application kustomize-guestbook
check "jsonnet-guestbook excluded" bash -c "kubectl -n argocd get applicationset example-dirs >/dev/null 2>&1 && ! kubectl -n argocd get application jsonnet-guestbook"
for a in helm-guestbook kustomize-guestbook; do
  eq "$a: destination namespace dir-$a" "dir-$a" app $a '{.spec.destination.namespace}'
  check "$a: auto-sync enabled" bash -c \
    "kubectl -n argocd get application $a -o json | jq -e '.spec.syncPolicy.automated != null and .spec.syncPolicy.automated.enabled != false'"
  eq "$a: Synced" "Synced" app $a '{.status.sync.status}'
done

section "2.12 Flux Staging"
eq "HPA minReplicas=3" "3" k -n podinfo-staging get hpa podinfo -o jsonpath='{.spec.minReplicas}'
eq "Label env=staging" "staging" k -n podinfo-staging get deploy podinfo -o jsonpath='{.metadata.labels.env}'
eq "dependsOn podinfo" "podinfo" k -n flux-system get kustomization podinfo-staging -o jsonpath='{.spec.dependsOn[0].name}'

section "2.13 Tekton when/finally"
check "Run with skipped approve-prod" bash -c \
  "kubectl -n ci get pipelineruns -o json | jq -e '[.items[] | select(.spec.pipelineRef.name==\"release-gate\") | .status.skippedTasks[]?.name] | index(\"approve-prod\") != null'"
check "finally task notify defined" bash -c "kubectl -n ci get pipeline release-gate -o jsonpath='{.spec.finally[*].name}' | grep -q notify"

section "2.14 Coinflip"
check "flip is a script template" bash -c \
  "kubectl -n argo get workflowtemplate coinflip -o json | jq -e '.spec.templates[] as \$t | [.spec.templates[].steps[]?[]? | select(.name == \"flip\") | .template] | index(\$t.name) != null and \$t.script != null' | grep -q true"
check "heads/tails run conditionally on the flip result" bash -c \
  "kubectl -n argo get workflowtemplate coinflip -o json | jq -e '[.spec.templates[].steps[]?[]? | select(.when != null and (.when | test(\"steps.flip.outputs.result\")))] | length == 2'"
check "onExit handler prints the workflow status" bash -c \
  "kubectl -n argo get workflowtemplate coinflip -o json | jq -e '.spec.onExit as \$h | .spec.templates[] | select(.name == \$h) | tostring | test(\"workflow.status\")'"
check "coinflip ran successfully at least 3 times" bash -c \
  "kubectl -n argo get wf -o json | jq -e '[.items[] | select(.spec.workflowTemplateRef.name == \"coinflip\" and .status.phase == \"Succeeded\")] | length >= 3'"

summary
