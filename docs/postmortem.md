# Postmortem: GET / returned HTTP 500 in dev after an unreviewed release (v1.2.1-local)

| | |
| --- | --- |
| Date | 2026-11-30 |
| Status | Resolved, action items open |
| Severity | `critical` alert (`HighErrorRate`), `dev` environment only |
| Context | Lab 4 part 6 incident drill. One person in the saboteur role injected a fault without warning; the other, in the responder role, handled it with the monitoring tools and the [runbook](runbook.md). |
| Evidence | [`evidence/16-incident/`](../evidence/16-incident) (timeline, logs, events, rollout history, screenshots) |

This postmortem is blameless. It describes what the system allowed and how to change the system, not who did what.

## Summary and impact

At 10:30:07 UTC an image built on a workstation, tagged `v1.2.1-local`, replaced release v1.2.0 in `dev` through an imperative `kubectl set image`. Every `GET /` on that version threw a `TypeError` and returned HTTP 500. The readiness probe only checks `/health`, which still answered, so the rollout replaced all three pods in 21 seconds. The `HighErrorRate` alert fired 2 min 58 s after the deployment. A rollback to v1.2.0 at 10:53:15 restored the service in 16 seconds.

- **Duration of impact:** 23 min 14 s, from the first failed request at 10:30:16 to the last one at 10:53:30.
- **What failed:** **100% of `GET /`**, the release information endpoint. The in-cluster client sent 895 requests to it and all of them got a 500. `/health`, `/slow` and `/error` were not affected.
- **Error ratio:** 29.8% of all requests over the incident, against about 8% normally. The 8% comes from the `/error` test endpoint, which fails 30% of the time by design.
- **No data loss**, no other namespace affected (`staging` and `prod` stay on v1.0.0).

## Timeline (UTC)

| Time | Event | Source |
| --- | --- | --- |
| 10:22:55 | An image is built on a workstation from v1.2.0 plus an uncommitted change (`commit: 0010228…-dirty`, version `1.2.1`) and loaded on the node | [saboteur-timeline.log](../evidence/16-incident/saboteur-timeline.log) |
| **10:30:07** | `kubectl set image deployment/myapp myapp=…:v1.2.1-local -n dev`, change cause "release v1.2.1 (hotfix: region in release info)" | saboteur-timeline.log |
| 10:30:16 | First `GET /` answered with HTTP 500 | [traffic.log](../evidence/16-incident/traffic.log) |
| 10:30:28 | Rollout complete: 3/3 pods on `v1.2.1-local`, all ready | saboteur-timeline.log |
| 10:31:05 | `HighErrorRate` PENDING | Prometheus `ALERTS` series |
| 10:32:11 | Responder opens Grafana and Prometheus | `kubectl port-forward` start time |
| **10:33:05** | `HighErrorRate` **FIRING**, 5xx ratio 29.8%. Alertmanager receives it and sends no notification (only receiver: `null`) | Prometheus, [15-alerting](../evidence/15-alerting/alerting.txt) |
| ~10:38 | The responder does not see the incident on the dashboard. The *Errors* line stays green above the threshold, with only a faint red background, and the dashboard and the alert are hard to find among the stack's defaults | responder |
| 10:39:15 | *Errors* panel changed so its line turns red above 10% (Grafana sidecar reload) | Grafana sidecar log |
| 10:44 | Screenshots of the dashboard and of the FIRING alert, taken before mitigating as the lab requires | [screenshots 1, 2](../evidence/16-incident/screenshots) |
| 10:50 | Faulty release identified on *Release: pods per image*: the error spike starts when `v1.2.1-local`, a tag that is not a commit SHA and so not a CI build, replaces `0010228…` | screenshot 3 |
| **10:53:15** | Mitigation: `kubectl rollout undo deployment/myapp -n dev` | saboteur-timeline.log |
| 10:53:30 | Last `GET /` answered with HTTP 500 | traffic.log |
| 10:53:31 | Rollback complete: 3/3 pods on v1.2.0 (`0010228`), 16 s after the command | saboteur-timeline.log, [rollout-history.txt](../evidence/16-incident/rollout-history.txt) |
| 10:55:34 | `HighErrorRate` resolved: the 2-minute window is back under 10% | Prometheus `ALERTS` series |
| 11:05 | `kubectl diff -k k8s/overlays/dev` is empty: the cluster matches Git again | post-incident check |

| Metric | Value |
| --- | --- |
| Deployment → alert FIRING (time to detect) | 2 min 58 s |
| Alert FIRING → mitigation | 20 min 10 s, part of it the drill itself (watching started at 10:32, screenshots before rollback) |
| Deployment → mitigation (time to mitigate) | 23 min 08 s |
| Mitigation → service restored | 16 s |

## Root cause and contributing factors

**Root cause.** v1.2.1-local added `region: process.env.APP_REGION.toLowerCase()` to the `GET /` handler ([diff](../evidence/16-incident/tests-on-faulty-build.txt)). `APP_REGION` is not defined in `dev`: the `myapp-config` ConfigMap only holds `APP_ENV`. Every `GET /` therefore threw `TypeError: Cannot read properties of undefined (reading 'toLowerCase')`, which Fastify turned into an HTTP 500.

**Contributing factors.**
1. **The deployment path accepted an image that skipped review and CI.**
   - The image was built from an uncommitted change and applied with `kubectl set image`, outside Git and the pipeline.
   - The existing test `GET / returns release information as JSON` fails on this code ([tests-on-faulty-build.txt](../evidence/16-incident/tests-on-faulty-build.txt)), so the `build-test` job would have blocked the merge.
   - The cluster runs any image that anyone with edit rights on `dev` points it to.
2. **Readiness only checks `/health`.**
   - The faulty pods were ready, so the rolling update replaced all three in 21 seconds.
   - `maxUnavailable: 0` protects against pods that never become ready (the Lab 2 broken-tag drill), not against ready pods that return errors.
3. **No post-deployment verification.** No smoke test, no canary, no automatic rollback on the error ratio.
4. **The alert reached nobody.** The kube-prometheus-stack default Alertmanager configuration has only the `null` receiver ([15-alerting](../evidence/15-alerting/alerting.txt)). Detection depended on someone looking at Prometheus.
5. **The dashboard did not make the incident obvious.**
   - The *Errors* line kept its normal colour above the threshold.
   - The dashboard and the alert sit among about 30 default dashboards and 36 rule groups.
   - Both issues were fixed during the incident or right after it (action items 2 and 3).
6. **The logs did not contain the exception.**
   - Release 1.2.0 disables Fastify's default request logs to write a single line per request. That also disables the error handler's log, so the 500 lines carried `"status":500` without the `TypeError` ([logs-faulty-pods.txt](../evidence/16-incident/logs-faulty-pods.txt)).
   - The faulty release was identified from the metrics, but the root cause needed the diff, not the logs.

## What went well / what went poorly

**What went well**
- **Detection:** the alert fired as designed, 2 min 58 s after the deployment (`for: 2m`), with `severity=critical`, a summary and a runbook link.
- **Identifying the release:** the faulty release could be found from the monitoring alone:
  - the *Release: pods per image* panel showed a tag that is not a commit SHA;
  - every log line carried `"version":"1.2.1"` and `"commit":"0010228…-dirty"`;
  - the `change-cause` annotation named the change.
- **Mitigation:** one command (`kubectl rollout undo`), no build, 16 seconds, because the previous ReplicaSet is kept (`revisionHistoryLimit: 10`). The cluster matched Git again afterwards (`kubectl diff -k` empty).
- **Limited blast radius:** `dev` only and one endpoint; probes, `/slow` and `/error` kept working.
- **Evidence:** the logs of the faulty pods were saved before the rollback deleted the pods.

**What went poorly**
- **The FIRING alert notified no one.** Without someone watching the Prometheus UI, it could have run for hours.
- **The dashboard did not stand out:** the *Errors* line stayed green above the threshold, and the dashboard and the alert were hard to find.
- **20 minutes between FIRING and mitigation.** The drill accounts for part of it: watching started at 10:32 and the lab asked for screenshots before the rollback. The rest is the two points above.
- **The logs showed that requests failed, not why.**
- **Nothing in the platform stopped an unreviewed image from running.**

## Action items (owner, deadline)

| # | Action | Kind | Owner | Deadline | Status |
| --- | --- | --- | --- | --- | --- |
| 1 | Log the error type, message and stack in the request's log line (`onError` hook) and test it | diagnose | Z3rbe | 2026-11-30 | **Done** in this pull request, ships with the next release |
| 2 | *Errors* panel line turns red above 10%; *Release* panel shows gaps instead of joining them; per-pod panels without fill | detect | Z3rbe | 2026-11-30 | **Done** |
| 3 | Runbook: direct links to the dashboard and to the alert | detect | Z3rbe | 2026-11-30 | **Done** |
| 4 | Alertmanager receiver for `severity="critical"` (Slack or e-mail, through the chart's `alertmanager.config`); keep `Watchdog` as a dead man's switch | detect | Z3rbe | 2026-12-04 | Open |
| 5 | Validate required configuration at startup (fail fast on a missing variable): a crashing pod never becomes ready, so the rolling update stops with no impact | prevent | Z3rbe | 2026-12-04 | Open |
| 6 | Only CI-built images run: an admission policy (`ValidatingAdmissionPolicy`) that only admits `ghcr.io/valentin-meltz/efrei-devops_project-lab-1` with a commit-SHA tag or digest, and no `patch` on Deployments for people in `dev`; deploy from Git only | prevent | Z3rbe | 2026-12-11 | Open |
| 7 | Post-deployment smoke test (`GET /` and `/health`) and error-ratio check in the deployment step, with automatic `rollout undo`; then a canary with an analysis on the same PromQL | mitigate | Z3rbe | 2026-12-11 | Open |
