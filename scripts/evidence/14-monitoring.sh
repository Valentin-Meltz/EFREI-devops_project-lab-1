#!/usr/bin/env bash
# Evidence 14 (Lab 4 parts 2 to 4): kube-prometheus-stack, targets, ServiceMonitor,
# traffic, golden-signal queries and the provisioned Grafana dashboard.
# Prometheus is queried through the API server proxy: no port-forward needed.
source "$(dirname "$0")/lib.sh"
start_log evidence/14-monitoring/monitoring.txt "14 - Monitoring stack, scrape and dashboard"

PAPI=/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy/api/v1

note "2: kube-prometheus-stack installed with Helm in the monitoring namespace"
run helm list -n monitoring
run kubectl get pods -n monitoring
note "2.1: Grafana admin password decoded from the secret (only its length is printed)"
run "kubectl get secret monitoring-grafana -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d | wc -c"
note "2.3: Prometheus targets by job and health (cluster created with k8s/kind/cluster-monitoring.yaml)"
run "kubectl get --raw '$PAPI/targets?state=active' | jq -r '.data.activeTargets[] | \"\\(.health) \\(.labels.job)\"' | sort | uniq -c"

note "3.1: the Service port is named http; ServiceMonitor applied with kubectl apply -k monitoring/"
run "kubectl get svc myapp -n dev -o jsonpath='labels={.metadata.labels} ports={.spec.ports}{\"\\n\"}'"
run "kubectl get servicemonitor myapp -n monitoring -o yaml | sed -n '/^spec:/,\$p'"
run kubectl get endpointslices -n dev -l kubernetes.io/service-name=myapp
note "3.2: one target per pod, UP"
run "kubectl get --raw '$PAPI/targets?state=active' | jq -r '.data.activeTargets[] | select(.labels.job==\"myapp\") | \"\\(.health) \\(.labels.pod) \\(.scrapeUrl) \\(.scrapePool)\"'"
note "3.3: traffic from k8s/experiments/lab4-traffic.yaml (the lab loop, run in the cluster)"
run kubectl logs -n dev traffic-lab4 --tail=6
run "scripts/evidence/promql.sh 'sum by (route, status) (http_requests_total{job=\"myapp\"})'"

note "4.1: golden signals (lab queries, scoped to job=myapp)"
note "Traffic: requests per second"
run "scripts/evidence/promql.sh 'sum(rate(http_requests_total{job=\"myapp\"}[5m]))'"
note "Errors: ratio of 5xx responses"
run "scripts/evidence/promql.sh 'sum(rate(http_requests_total{job=\"myapp\", status=~\"5..\"}[5m])) / sum(rate(http_requests_total{job=\"myapp\"}[5m]))'"
note "Latency: p95, all routes, then per route"
run "scripts/evidence/promql.sh 'histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job=\"myapp\"}[5m])))'"
run "scripts/evidence/promql.sh 'histogram_quantile(0.95, sum by (le, route) (rate(http_request_duration_seconds_bucket{job=\"myapp\"}[5m])))'"
note "Saturation: memory working set and CPU of the myapp container, per pod"
run "scripts/evidence/promql.sh 'sum by (pod) (container_memory_working_set_bytes{namespace=\"dev\", container=\"myapp\"})'"
run "scripts/evidence/promql.sh 'sum by (pod) (rate(container_cpu_usage_seconds_total{namespace=\"dev\", container=\"myapp\"}[5m]))'"

note "4.2/4.3: dashboard JSON in monitoring/dashboards/, shipped as a ConfigMap and loaded by the Grafana sidecar"
run "jq -r '\"\\(.title) (uid \\(.uid))\", (.panels[] | \"  panel \\(.id): \\(.title)\")' monitoring/dashboards/myapp-golden-signals.json"
run kubectl get configmap myapp-dashboard -n monitoring --show-labels
run "kubectl logs -n monitoring deploy/monitoring-grafana -c grafana-sc-dashboard | grep myapp-golden-signals | tail -2"
