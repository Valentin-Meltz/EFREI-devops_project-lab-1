import client from 'prom-client';

// Latency buckets in seconds. The lab's buckets (0.05 … 2) plus finer ones below
// 50 ms, because a normal request takes about 1 ms: without them every fast
// request would land in the first bucket and the p95 would be a guess between 0 and 50 ms.
// 5 s catches /slow requests that end just over 2 s.
const DURATION_BUCKETS = [0.005, 0.01, 0.025, 0.05, 0.1, 0.3, 0.5, 1, 2, 5];

// Requests that match no route (404s, scanners probing random URLs) share one
// label value, so the number of time series stays bounded.
const UNMATCHED_ROUTE = 'unmatched';

// One registry per app instance (no global state), so tests can build several apps.
export function createMetrics() {
  const registry = new client.Registry();
  client.collectDefaultMetrics({ register: registry });

  const httpRequests = new client.Counter({
    name: 'http_requests_total',
    help: 'Total HTTP requests',
    labelNames: ['method', 'route', 'status'],
    registers: [registry],
  });

  const httpDuration = new client.Histogram({
    name: 'http_request_duration_seconds',
    help: 'Request latency in seconds',
    labelNames: ['method', 'route'],
    buckets: DURATION_BUCKETS,
    registers: [registry],
  });

  return {
    registry,
    // `route` is the route template (for example /users/:id), never the raw URL:
    // a label value per user ID would create one time series per user.
    observe({ method, route, status, durationSeconds }) {
      const r = route ?? UNMATCHED_ROUTE;
      httpRequests.inc({ method, route: r, status: String(status) });
      httpDuration.observe({ method, route: r }, durationSeconds);
    },
  };
}
