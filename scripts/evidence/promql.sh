#!/usr/bin/env bash
# Lab 4: instant PromQL query through the API server proxy (no port-forward needed).
# Usage: scripts/evidence/promql.sh '<PromQL>'
# Prints one line per series: label=value,... => value
set -euo pipefail
API=/api/v1/namespaces/monitoring/services/monitoring-kube-prometheus-prometheus:9090/proxy/api/v1
kubectl get --raw "$API/query?query=$(jq -rn --arg q "$1" '$q|@uri')" \
  | jq -r '.data.result[] | (.metric | del(.__name__)) as $m
      | "\(if ($m | length) == 0 then "{}" else ($m | to_entries | map("\(.key)=\(.value)") | join(",")) end) => \(.value[1])"'
