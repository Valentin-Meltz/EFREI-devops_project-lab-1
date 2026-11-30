import { test } from 'node:test';
import assert from 'node:assert/strict';
import { Writable } from 'node:stream';
import { buildApp } from '../src/app.js';

async function getMetrics(app) {
  const res = await app.inject({ method: 'GET', url: '/metrics' });
  assert.equal(res.statusCode, 200);
  return res.body;
}

test('GET /metrics exposes request counters in Prometheus text format', async (t) => {
  const app = buildApp();
  t.after(() => app.close());

  await app.inject({ method: 'GET', url: '/health' });
  await app.inject({ method: 'GET', url: '/health' });
  const res = await app.inject({ method: 'GET', url: '/metrics' });

  assert.match(res.headers['content-type'], /^text\/plain/);
  assert.match(res.body, /^http_requests_total\{method="GET",route="\/health",status="200"\} 2$/m);
  assert.match(res.body, /^http_request_duration_seconds_bucket\{le="0\.005",method="GET",route="\/health"\} \d+$/m);
  assert.match(res.body, /^http_request_duration_seconds_count\{method="GET",route="\/health"\} 2$/m);
  // Default Node.js process metrics are collected too.
  assert.match(res.body, /^process_cpu_user_seconds_total /m);
});

test('scrapes of /metrics are not counted as traffic', async (t) => {
  const app = buildApp();
  t.after(() => app.close());

  await getMetrics(app);
  const body = await getMetrics(app);

  assert.doesNotMatch(body, /route="\/metrics"/);
});

test('unknown URLs share one route label instead of one series per URL', async (t) => {
  const app = buildApp();
  t.after(() => app.close());

  await app.inject({ method: 'GET', url: '/users/12345' });
  await app.inject({ method: 'GET', url: '/users/67890?token=secret' });
  const body = await getMetrics(app);

  assert.match(body, /^http_requests_total\{method="GET",route="unmatched",status="404"\} 2$/m);
  assert.doesNotMatch(body, /12345|67890|secret/);
});

test('GET /error returns 500 when the draw is under 30%', async (t) => {
  const app = buildApp({}, { random: () => 0.29 });
  t.after(() => app.close());

  const res = await app.inject({ method: 'GET', url: '/error' });

  assert.equal(res.statusCode, 500);
  assert.deepEqual(res.json(), { error: 'simulated failure' });
  assert.match(await getMetrics(app), /^http_requests_total\{method="GET",route="\/error",status="500"\} 1$/m);
});

test('GET /error returns 200 otherwise', async (t) => {
  const app = buildApp({}, { random: () => 0.3 });
  t.after(() => app.close());

  const res = await app.inject({ method: 'GET', url: '/error' });

  assert.equal(res.statusCode, 200);
  assert.equal(res.body, 'OK');
});

test('GET /slow waits up to 2 s and records the latency', async (t) => {
  const app = buildApp({}, { random: () => 0.06 }); // 0.06 * 2000 = 120 ms
  t.after(() => app.close());

  const res = await app.inject({ method: 'GET', url: '/slow' });

  assert.equal(res.statusCode, 200);
  assert.deepEqual(res.json(), { delay_ms: 120 });
  const body = await getMetrics(app);
  // 120 ms is above the 0.1 s bucket and within the 0.3 s one.
  assert.match(body, /^http_request_duration_seconds_bucket\{le="0\.1",method="GET",route="\/slow"\} 0$/m);
  assert.match(body, /^http_request_duration_seconds_bucket\{le="0\.3",method="GET",route="\/slow"\} 1$/m);
});

// Builds an app whose JSON log lines are collected in `lines`.
async function appWithLogs(deps) {
  const lines = [];
  const stream = new Writable({
    write(chunk, _enc, cb) {
      lines.push(JSON.parse(chunk.toString()));
      cb();
    },
  });
  const { loggerOptions } = await import('../src/logger.js');
  return { app: buildApp({ logger: { ...loggerOptions, stream } }, deps), lines };
}

test('an unhandled error is logged with its message and stack in the request line', async (t) => {
  const { app, lines } = await appWithLogs();
  t.after(() => app.close());
  // Same failure as the Lab 4 incident drill: reading a property of a missing env var.
  app.get('/boom', async () => ({ region: process.env.LAB4_UNSET_VAR.toLowerCase() }));

  const res = await app.inject({ method: 'GET', url: '/boom' });

  assert.equal(res.statusCode, 500);
  const requestLines = lines.filter((l) => l.msg === 'request completed');
  assert.equal(requestLines.length, 1);
  const [line] = requestLines;
  assert.equal(line.level, 'error');
  assert.equal(line.status, 500);
  assert.equal(line.err.type, 'TypeError');
  assert.match(line.err.message, /toLowerCase/);
  assert.match(line.err.stack, /app\.js|observability\.test\.js/);
});

test('each request writes one JSON log line, at error level for 5xx', async (t) => {
  const { app, lines } = await appWithLogs({ random: () => 0 });
  t.after(() => app.close());

  await app.inject({ method: 'GET', url: '/error?token=secret' });

  const requestLines = lines.filter((l) => l.msg === 'request completed');
  assert.equal(requestLines.length, 1);
  const [line] = requestLines;
  assert.equal(line.level, 'error');
  assert.match(line.timestamp, /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/);
  assert.equal(line.service, 'myapp');
  assert.equal(line.method, 'GET');
  assert.equal(line.path, '/error');
  assert.equal(line.status, 500);
  assert.equal(typeof line.duration_ms, 'number');
  assert.doesNotMatch(JSON.stringify(lines), /secret/);
});
