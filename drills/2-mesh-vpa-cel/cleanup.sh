#!/usr/bin/env bash
# Removes everything drills D10–D12 created (resets them for another round).
kubectl delete validatingpolicy dr-require-team --ignore-not-found
kubectl delete ns dr-mesh dr-vpa dr-scan dr-cel dr-cel-dev --ignore-not-found
rm -rf /tmp/dr-vpa
echo "✅ Drills D10–D12 removed – run ./drills/2-mesh-vpa-cel/setup.sh for a fresh round"
