#!/usr/bin/env bash
# Evidence 15 (Lab 4 part 5): the HighErrorRate rule, an /error burst that takes it
# from inactive to PENDING to FIRING, the alert in Alertmanager, then the burst
# stopped and the alert resolved. Takes about 7 minutes.
source "$(dirname "$0")/lib.sh"
start_log evidence/15-alerting/alerting.txt "15 - Alerting"

PAPI=/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy/api/v1
AMAPI=/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-alertmanager:9093/proxy/api/v2
RATIO='sum(rate(http_requests_total{job="myapp", status=~"5.."}[2m])) / sum(rate(http_requests_total{job="myapp"}[2m]))'

# Current state of the alert: pending, firing, or inactive (no ALERTS series).
alert_state() {
  local s
  s="$(scripts/evidence/promql.sh 'ALERTS{alertname="HighErrorRate"}' | sed -n 's/.*alertstate=\([a-z]*\).*/\1/p' | head -n 1)"
  echo "${s:-inactive}"
}
# Usage: wait_state <state> <timeout seconds>   (logs every transition with its UTC time)
wait_state() {
  local want="$1" deadline=$(( $(date +%s) + $2 )) prev="" cur
  while [ "$(date +%s)" -lt "$deadline" ]; do
    cur="$(alert_state)"
    if [ "$cur" != "$prev" ]; then
      note "$(date -u +%H:%M:%S) UTC HighErrorRate is $cur (5xx ratio over 2m: $(scripts/evidence/promql.sh "$RATIO" | sed 's/.*=> //'))"
      prev="$cur"
    fi
    [ "$cur" = "$want" ] && return 0
    sleep 5
  done
  note "timed out waiting for $want"
}

note "5.1: rule applied with kubectl apply -k monitoring/ and loaded by Prometheus"
run "kubectl get prometheusrule myapp-alerts -n monitoring -o yaml | sed -n '/^spec:/,\$p'"
run "kubectl get --raw '$PAPI/rules' | jq -r '.data.groups[] | select(.name==\"myapp\") | .rules[] | \"\\(.name) state=\\(.state) health=\\(.health) for=\\(.duration)s labels=\\(.labels)\"'"
note "Baseline with normal traffic (k8s/experiments/lab4-traffic.yaml)"
run "scripts/evidence/promql.sh '$RATIO'"
wait_state inactive 300

note "5.2: /error burst"
run kubectl apply -f k8s/experiments/lab4-error-burst.yaml
wait_state firing 420
run "scripts/evidence/promql.sh 'sum by (route, status) (rate(http_requests_total{job=\"myapp\"}[2m]))'"
run "kubectl get --raw '$PAPI/alerts' | jq -r '.data.alerts[] | select(.labels.alertname==\"HighErrorRate\") | \"\\(.labels.alertname) state=\\(.state) activeAt=\\(.activeAt) value=\\(.value)\"'"
note "The alert as received by Alertmanager, annotations rendered"
run "kubectl get --raw '$AMAPI/alerts' | jq -r '.[] | select(.labels.alertname==\"HighErrorRate\") | \"\\(.labels.alertname) severity=\\(.labels.severity) state=\\(.status.state) startsAt=\\(.startsAt)\", \"  summary: \\(.annotations.summary)\", \"  description: \\(.annotations.description)\", \"  runbook: \\(.annotations.runbook)\"'"
note "Alertmanager routing: the chart's default configuration only has the null receiver (nobody is notified)"
run "kubectl get secret alertmanager-monitoring-kube-prometheus-alertmanager-generated -n monitoring -o jsonpath='{.data.alertmanager\\.yaml\\.gz}' | base64 -d | gunzip | sed -n '/^route:/,/^templates:/p'"

note "Burst stopped: the alert resolves once the 2-minute window no longer holds the errors"
run kubectl delete -f k8s/experiments/lab4-error-burst.yaml
wait_state inactive 420
