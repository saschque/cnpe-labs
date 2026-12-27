#!/usr/bin/env bash
# Removes everything the drills created (resets them for another round).
kubectl -n argo delete workflowtemplate dr-build --ignore-not-found
kubectl -n argo delete wf -l workflows.argoproj.io/workflow-template=dr-build --ignore-not-found
kubectl -n ci delete pipelinerun -l tekton.dev/pipeline=dr-release --ignore-not-found
kubectl -n ci delete pipeline dr-release --ignore-not-found
kubectl -n ci delete task dr-say --ignore-not-found
kubectl -n argocd delete application dr-guestbook --ignore-not-found
kubectl -n flux-system delete kustomizations.kustomize.toolkit.fluxcd.io dr-podinfo --ignore-not-found
kubectl -n flux-system delete gitrepositories.source.toolkit.fluxcd.io dr-podinfo --ignore-not-found
kubectl delete clusterpolicy dr-require-owner --ignore-not-found
kubectl -n monitoring delete prometheusrule dr-rules --ignore-not-found
kubectl -n dr-apps delete workloads.dr.example.org --all --ignore-not-found
kubectl delete composition dr-app --ignore-not-found
kubectl delete xrd workloads.dr.example.org --ignore-not-found
kubectl delete clusterrole dr-crossplane-configmaps --ignore-not-found
kubectl delete ns dr-gb dr-flux dr-prod dr-dev dr-secure dr-ci dr-apps --ignore-not-found --wait=false
echo "✅ Drills removed – run ./drills/1-modify-existing/setup.sh for a fresh round"
