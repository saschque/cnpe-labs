# Shared helpers for the mock exam verify.sh scripts.
export PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bin:$PATH"   # jq wrapper (see setup/bin/jq)
# Usage in a script:
#   source "$(dirname "$0")/../../setup/exam-lib.sh"
#   t1() { ...; }   # one check function per task, exit code 0 = passed
#   t2() { part 2 "min 3" is 3 "$(jp ...)"; part 2 "max 12" ...; }   # partial credit
#   run_exam "4:Quota" "5:HPA" ...   # order = task number, format "<points>:<name>"

k() { kubectl "$@" 2>/dev/null; }
jp() { k "$@"; }                  # shorthand for jsonpath queries
is() { [[ "$1" == "$2" ]]; }      # is <expected> "$(command)"

# Kyverno ClusterPolicy $1 has all validate rules in Enforce mode (rule-level failureAction wins)
kyv_enforce() { local p; p=$(k get clusterpolicy "$1" -o json) || return 1
  jq -e '. as $r | [.spec.rules[] | select(.validate) | (.validate.failureAction // $r.spec.validationFailureAction // "") | ascii_downcase=="enforce"] | length>0 and all' <<<"$p"; }
# Server-side dry-run of the manifest on stdin. accepts: admitted. rejected_by <text>: denied, error mentions <text>.
accepts() { k apply --dry-run=server -f - >/dev/null; }
rejected_by() { kubectl apply --dry-run=server -f - 2>&1 | grep -q -- "$1"; }

# Instant PromQL query through the API server's service proxy; prints the JSON response
prom_query() { local q; q=$(jq -rn --arg q "$1" '$q|@uri')
  k get --raw "/api/v1/namespaces/monitoring/services/kps-kube-prometheus-stack-prometheus:9090/proxy/api/v1/query?query=$q"; }
# Ready condition True in the JSON object on stdin
ready_json() { jq -e '[.status.conditions[]? | select(.type=="Ready" and .status=="True")] | length>0'; }

# Partial credit: inside t<N>, call `part <points> "<what>" <command...>` once per sub-check.
# A task that uses part() scores the sum of its passed parts; otherwise it is all-or-nothing.
part() {
  local p=$1 what=$2; shift 2; PARTIAL=1
  if "$@" >/dev/null 2>&1; then GOT=$((GOT + p)); else MISS+=("$what (-$p)"); fi
}

run_exam() {
  local score=0 max=0 i=0 pts name entry got m
  for entry in "$@"; do
    i=$((i + 1)); pts="${entry%%:*}"; name="${entry#*:}"
    max=$((max + pts)); GOT=0; PARTIAL=0; MISS=()
    if "t$i" >/dev/null 2>&1 && [[ $PARTIAL == 0 ]]; then got=$pts
    elif [[ $PARTIAL == 1 ]]; then got=$(( GOT > pts ? pts : GOT ))
    else got=0; fi
    score=$((score + got))
    if   (( got == pts )); then printf "  ✅ %2d  %-45s +%d\n" "$i" "$name" "$pts"
    elif (( got > 0 ));    then printf "  🟡 %2d  %-45s  %d/%d\n" "$i" "$name" "$got" "$pts"
    else                        printf "  ❌ %2d  %-45s  0/%d\n" "$i" "$name" "$pts"; fi
    for m in "${MISS[@]}"; do printf "          ↳ missing: %s\n" "$m"; done
  done
  local pct=$((score * 100 / max))
  echo
  echo "Result: $score / $max points ($pct %) – $([[ $pct -ge 66 ]] && echo 'PASSED 🎉' || echo 'not passed yet')"
}
