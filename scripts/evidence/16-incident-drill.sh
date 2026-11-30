#!/usr/bin/env bash
# Lab 4 part 6, saboteur side of the incident drill. Nothing is pushed (no commit,
# no image in GHCR), dev namespace only. The responder must not read it before the drill.
# Run on 2026-11-30 from a scratch copy that wrote to a scratch folder; the outputs
# were copied unchanged to evidence/16-incident/. This copy only differs in its paths.
# Builds a faulty image from a copy of main (no git commit), loads it into kind,
# waits a random delay, deploys it with an imperative `kubectl set image`, then
# records an objective timeline until the responder has rolled back and the alert
# has resolved (or 45 minutes).
set -uo pipefail

REPO="$(cd "$(dirname "$0")/../.." && pwd)"
DRILL="$REPO/evidence/16-incident"   # outputs
BUILD="$(mktemp -d)"                  # faulty source tree
mkdir -p "$DRILL"
LOG="$DRILL/saboteur-timeline.log"
GOOD_SHA=0010228bded4c71cf4ecbaf757083f494ad975bb
GOOD_IMG="ghcr.io/valentin-meltz/efrei-devops_project-lab-1:$GOOD_SHA"
BAD_IMG="ghcr.io/valentin-meltz/efrei-devops_project-lab-1:v1.2.1-local"
PROM=/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy/api/v1
RATIO='sum(rate(http_requests_total{job="myapp",status=~"5.."}[2m]))/sum(rate(http_requests_total{job="myapp"}[2m]))'

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log() { echo "$(ts) $*" >> "$LOG"; }
: > "$LOG"

# 1. Faulty "hotfix" built from a laptop: GET / now reads APP_REGION, which is
#    not set in dev, so every GET / throws a TypeError -> HTTP 500. /health is
#    untouched, so the readiness probe passes and the rollout completes.
git -C "$REPO" archive "$GOOD_SHA" | tar -x -C "$BUILD"
python3 - "$BUILD" <<'PY'
import sys, pathlib
root = pathlib.Path(sys.argv[1])
app = root / "src/app.js"
s = app.read_text()
old = "    pod: hostname(),\n  }));"
new = "    pod: hostname(),\n    region: process.env.APP_REGION.toLowerCase(),\n  }));"
assert s.count(old) == 1
app.write_text(s.replace(old, new))
pkg = root / "package.json"
pkg.write_text(pkg.read_text().replace('"version": "1.2.0"', '"version": "1.2.1"', 1))
PY
docker build -q --build-arg GIT_SHA="${GOOD_SHA}-dirty" -t "$BAD_IMG" "$BUILD" >> "$LOG" 2>&1
kind load docker-image "$BAD_IMG" --name devops-lab >> "$LOG" 2>&1
log "prepared: faulty image $BAD_IMG built and loaded into kind"

# 2. Random delay, 4 to 10 minutes.
DELAY=$(( 240 + RANDOM % 361 ))
log "waiting ${DELAY}s"
sleep "$DELAY"

# 3. Sabotage: imperative change, outside Git and CI.
kubectl set image deployment/myapp myapp="$BAD_IMG" -n dev >> "$LOG" 2>&1
kubectl annotate deployment/myapp -n dev --overwrite \
  kubernetes.io/change-cause="release v1.2.1 (hotfix: region in release info)" >> "$LOG" 2>&1
T0=$(date -u +%s)
log "SABOTAGE: kubectl set image deployment/myapp myapp=$BAD_IMG -n dev"

# 4. Observe until rollback + alert resolved, or 45 minutes.
prev_alert=""; prev_img="$BAD_IMG"; prev_rollout=""; rolled_back=""; last_ratio=0
while [ $(( $(date -u +%s) - T0 )) -lt 2700 ]; do
  alert=$(kubectl get --raw "$PROM/rules" 2>/dev/null | jq -r '[.data.groups[] | select(.name=="myapp") | .rules[] | select(.name=="HighErrorRate") | .state][0] // "unknown"')
  img=$(kubectl get deploy myapp -n dev -o jsonpath='{.spec.template.spec.containers[0].image}')
  rollout=$(kubectl get deploy myapp -n dev -o jsonpath='{.status.updatedReplicas}/{.status.readyReplicas}/{.status.replicas}')
  ratio=$(kubectl get --raw "$PROM/query?query=$(jq -rn --arg q "$RATIO" '$q|@uri')" 2>/dev/null | jq -r '.data.result[0].value[1] // "nan"')

  [ "$alert" != "$prev_alert" ] && { log "alert HighErrorRate: ${prev_alert:-?} -> $alert (5xx ratio 2m: $ratio)"; prev_alert="$alert"; }
  [ "$img" != "$prev_img" ] && { log "deployment image changed: $img"; prev_img="$img"; [ "$img" = "$GOOD_IMG" ] && rolled_back=1; }
  [ "$rollout" != "$prev_rollout" ] && { log "rollout updated/ready/replicas: $rollout"; prev_rollout="$rollout"; }
  if [ $(( $(date -u +%s) - last_ratio )) -ge 30 ]; then
    log "5xx ratio 2m: $ratio"; last_ratio=$(date -u +%s)
  fi
  # Keep the logs of the faulty pods: they are lost when the rollback deletes them.
  [ -z "$rolled_back" ] && kubectl logs -n dev -l app=myapp --tail=300 --prefix > "$DRILL/logs-during-incident.txt" 2>/dev/null

  if [ -n "$rolled_back" ] && [ "$alert" = "inactive" ]; then
    log "RESOLVED: rolled back and alert inactive"
    break
  fi
  sleep 5
done

# 5. Evidence for the postmortem.
kubectl rollout history deployment/myapp -n dev > "$DRILL/rollout-history.txt" 2>&1
kubectl get rs -n dev -l app=myapp -o wide > "$DRILL/replicasets.txt" 2>&1
kubectl get events -n dev --sort-by=.lastTimestamp > "$DRILL/events.txt" 2>&1
kubectl logs -n dev traffic-lab4 --since=$(( $(date -u +%s) - T0 + 120 ))s > "$DRILL/traffic.log" 2>&1
START=$(( T0 - 300 )); END=$(date -u +%s)
kubectl get --raw "$PROM/query_range?query=$(jq -rn --arg q "$RATIO" '$q|@uri')&start=$START&end=$END&step=15" > "$DRILL/error-ratio.json" 2>&1
log "evidence saved in $DRILL"
