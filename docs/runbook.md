# Runbook: HighErrorRate (myapp)

| | |
| --- | --- |
| Alert | `HighErrorRate`, severity `critical` ([`monitoring/prometheusrule.yaml`](../monitoring/prometheusrule.yaml)) |
| Fires when | more than 10% of myapp requests return HTTP 5xx, measured over 2 minutes, for 2 minutes in a row |
| Service | `myapp` (Deployment and Service in namespace `dev`) |
| Dashboard | Grafana → *myapp - golden signals (dev)*: http://localhost:3001/d/myapp-golden-signals (after the port-forward below) |
| Alert | http://localhost:9090/alerts, then filter the state on *Firing* or search `HighErrorRate`. `Watchdog` always fires on purpose: it proves the alerting pipeline works. |
| Notifications | none yet: Alertmanager only has the `null` receiver ([postmortem](postmortem.md), action item 4). Until then, the alert is only visible in Prometheus and Alertmanager. |

Mitigate first, investigate after. If a release went out in the last hour, roll it back (step 3) before looking for the root cause.

## 1. Symptoms

- Users get HTTP 500 on some or all requests.
- Dashboard: the *Errors* line turns red above the dashed 10% line (normal: about 8%, because the `/error` test endpoint fails 30% of the time by design). *Traffic* is usually unchanged: requests still arrive, they fail.
- Logs: lines with `"level":"error"` and `"status":500`.
- If the alert stays PENDING and goes back to inactive, the spike lasted less than 2 minutes: note it, no action needed.

## 2. Quick checks (5 minutes)

Open the tools (one terminal each):

```bash
kubectl port-forward -n monitoring svc/monitoring-grafana 3001:80                          # http://localhost:3001
kubectl port-forward -n monitoring svc/monitoring-kube-prometheus-prometheus 9090:9090    # http://localhost:9090
```

1. **Is it real and how bad?** The current error ratio:
   ```promql
   sum(rate(http_requests_total{job="myapp", status=~"5.."}[2m])) / sum(rate(http_requests_total{job="myapp"}[2m]))
   ```
2. **Which routes and which pods?** One route failing points to code; one pod failing points to that pod (node, memory):
   ```promql
   sum by (route, status) (rate(http_requests_total{job="myapp", status=~"5.."}[2m]))
   sum by (pod) (rate(http_requests_total{job="myapp", status=~"5.."}[2m]))
   ```
   `/error` is a lab test endpoint that fails 30% of the time on purpose: an alert caused only by heavy traffic on `/error` is expected behaviour.
3. **Did something change?** A new image tag in the *Release: pods per image* panel at the time errors started is the most likely cause.
   ```bash
   kubectl rollout history deployment/myapp -n dev
   kubectl get rs -n dev -l app=myapp -o wide            # image of each ReplicaSet, which one has pods
   kubectl get deploy myapp -n dev -o jsonpath='{.metadata.annotations.kubernetes\.io/change-cause}{"\n"}'
   ```
4. **What do the errors say?** Every log line carries the `version` and `commit` that produced it, and from the release after 1.2.0, the error itself (`err.type`, `err.message`, `err.stack`):
   ```bash
   kubectl logs -n dev -l app=myapp --tail=200 --prefix | grep '"level":"error"' | tail -20
   kubectl logs -n dev -l app=myapp --tail=500 | jq -c 'select(.level == "error") | {timestamp, pod, version, commit, path, status, error: .err.message}' | tail
   ```
   A commit ending in `-dirty`, or an image tag that is not a commit SHA, means the image was not built by the CI pipeline.
5. **Are the pods healthy?** Restarts, `OOMKilled`, failed probes:
   ```bash
   kubectl get pods -n dev -l app=myapp
   kubectl get events -n dev --sort-by=.lastTimestamp | tail -20
   ```

## 3. Mitigation

| Situation | Action |
| --- | --- |
| A release went out shortly before the errors | **Roll back**: `kubectl rollout undo deployment/myapp -n dev`, then `kubectl rollout status deployment/myapp -n dev`. The previous ReplicaSet is kept (`revisionHistoryLimit: 10`), so this takes seconds and needs no build. |
| The bad release is several revisions back | `kubectl rollout history deployment/myapp -n dev`, then `kubectl rollout undo deployment/myapp -n dev --to-revision=<N>` |
| Only one pod fails | `kubectl delete pod <pod> -n dev`: the ReplicaSet replaces it, possibly on a healthy node. |
| Pods are `OOMKilled` or throttled (*Saturation* panels at the limit) | Scale out first (`kubectl scale deployment/myapp -n dev --replicas=5`), then raise the limits in Git. |
| No change and no pod problem | Escalate to the application owner (`lab.efrei.io/owner` annotation of the Deployment). |

After a `rollout undo`, the cluster no longer matches Git. Restore the previous image tag and release annotations in `k8s/overlays/dev` through a pull request, so the next `kubectl apply -k` does not deploy the bad version again.

## 4. Verify

- The *Errors* panel is back under 10% and the alert is no longer FIRING on the Prometheus *Alerts* page. It resolves once the 2-minute window no longer contains the errors.
- `kubectl get rs -n dev -l app=myapp -o wide` shows the pods on the expected image.

## 5. Afterwards

- Keep a timeline with UTC timestamps from the first alert: detection, each action, recovery.
- Keep the evidence before it expires: events last one hour, the logs of deleted pods are lost.
- Write a blameless postmortem in [`docs/postmortem.md`](postmortem.md) using the template.
