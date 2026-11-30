#!/usr/bin/env bash
# Evidence 13 (Lab 4 part 1): unit tests, the CI-built release 1.2.0 running in dev,
# /, /slow and /error, the /metrics output and the JSON log lines.
source "$(dirname "$0")/lib.sh"
start_log evidence/13-instrumentation/instrumentation.txt "13 - Application instrumentation"

REPO=Valentin-Meltz/EFREI-devops_project-lab-1
RUN=46398748074 # CI run of the merge of PR #13

note "1.1/1.2: unit tests (metrics and labels, JSON logs, /slow, /error)"
run "npm test 2>&1 | grep -E '^(✔|✖|ℹ (tests|pass|fail))'"

note "1.4: image built and pushed by the CI publish job of the merge commit of PR #13, tagged with the commit SHA"
run "gh run view $RUN -R $REPO --json displayTitle,headSha,conclusion,jobs --jq '\"\\(.displayTitle) | sha=\\(.headSha) | \\(.conclusion)\", (.jobs[] | \"  \\(.name): \\(.conclusion)\")'"
run "kubectl get pods -n dev -l app=myapp -o custom-columns='POD:.metadata.name,IMAGE:.spec.containers[0].image,IMAGE_ID:.status.containerStatuses[0].imageID'"

P="$(kubectl get pod -n dev -l app=myapp -o jsonpath='{.items[0].metadata.name}')"
note "1.3: endpoints, called inside pod $P (busybox wget of the node:22-alpine image)"
run "kubectl exec -n dev $P -- wget -qO- http://127.0.0.1:3000/; echo"
run "kubectl exec -n dev $P -- sh -c 'for i in 1 2 3; do wget -qO- http://127.0.0.1:3000/slow; echo; done'"
note "/error 20 times (busybox wget fails on HTTP 500)"
run "kubectl exec -n dev $P -- sh -c 'for i in \$(seq 1 20); do wget -q -O /dev/null http://127.0.0.1:3000/error 2>/dev/null && echo 200 || echo 500; done | sort | uniq -c'"

note "/metrics of this pod: application series (default Node.js metrics and most buckets omitted)"
run "kubectl exec -n dev $P -- wget -qO- http://127.0.0.1:3000/metrics | grep -E '^(# (HELP|TYPE) )?http_request' | grep -v _bucket"
run "kubectl exec -n dev $P -- wget -qO- http://127.0.0.1:3000/metrics | grep '_bucket.*route=\"/slow\"'"
run "kubectl exec -n dev $P -- wget -qO- http://127.0.0.1:3000/metrics | grep -cE '^[a-z]'"

note "JSON logs on stdout: one line per request, level error for 5xx, release and pod in every line"
run "kubectl logs -n dev $P --tail=500 | grep -m2 '\"level\":\"info\"'"
run "kubectl logs -n dev $P --tail=500 | grep -m2 '\"level\":\"error\"'"
run "kubectl logs -n dev $P --tail=500 | jq -c 'select(.level == \"error\") | {timestamp, pod, version, commit, path, status}' | tail -3"
