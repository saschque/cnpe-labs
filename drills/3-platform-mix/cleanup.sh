#!/usr/bin/env bash
# Removes everything drills D13–D18 created (resets them for another round).
for t in dr-healthcheck dr-pipeline; do
  kubectl -n argo delete wf -l "workflows.argoproj.io/workflow-template=$t" --ignore-not-found
done
kubectl -n argo delete workflowtemplate dr-healthcheck dr-pipeline --ignore-not-found
kubectl -n argo delete rolebinding dr-wf-executor --ignore-not-found
kubectl -n argo delete sa dr-wf --ignore-not-found
kubectl -n dr-webapps delete webapps.dr.example.org --all --ignore-not-found
kubectl delete composition dr-webapp --ignore-not-found
kubectl delete xrd webapps.dr.example.org --ignore-not-found
kubectl delete clusterrole dr-crossplane-webapp --ignore-not-found
kubectl -n argocd delete applicationset dr-web --ignore-not-found
kubectl -n argocd delete application dr-web dr-web-dev dr-web-prod --ignore-not-found
kubectl delete ns dr-kust-dev dr-kust-prod dr-jaeger dr-webapps dr-prom dr-web dr-web-dev dr-web-prod --ignore-not-found
rm -rf /tmp/dr-kust /tmp/dr-jaeger /tmp/dr-wf /tmp/dr-xp /tmp/dr-prom
echo "✅ Drills D13–D18 removed – run ./drills/3-platform-mix/setup.sh for a fresh round"
