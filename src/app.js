import Fastify, { LogController } from 'fastify';
import { hostname } from 'node:os';
import { setTimeout as sleep } from 'node:timers/promises';
import { createMetrics } from './metrics.js';
import { version } from './release.js';

// `random` can be replaced in tests to make /slow and /error deterministic.
export function buildApp(opts = {}, { random = Math.random } = {}) {
  // Fastify's two default lines per request are replaced by the single line below.
  const app = Fastify({
    logController: new LogController({ disableRequestLogging: true }),
    ...opts,
  });
  const metrics = createMetrics();

  // Error thrown by a handler, added to the log line below. Disabling request
  // logging also disables the log of Fastify's default error handler, so without
  // this an unhandled error would only show as "status":500, with no message
  // (postmortem of the Lab 4 incident drill).
  app.decorateRequest('handlerError', null);
  app.addHook('onError', async (request, reply, error) => {
    request.handlerError = error;
  });

  // Once the response is sent: one metric sample and one structured log line.
  app.addHook('onResponse', async (request, reply) => {
    // Route template (/users/:id), undefined when no route matched.
    const route = request.routeOptions.url;
    // Prometheus scrapes are not application traffic.
    if (route === '/metrics') return;

    const status = reply.statusCode;
    metrics.observe({
      method: request.method,
      route,
      status,
      durationSeconds: reply.elapsedTime / 1000,
    });

    const level = status >= 500 ? 'error' : 'info';
    request.log[level](
      {
        method: request.method,
        path: request.url.split('?')[0], // the query string may hold tokens: never logged
        route,
        status,
        duration_ms: Math.round(reply.elapsedTime),
        // Serialized by pino as { type, message, stack }.
        ...(request.handlerError && { err: request.handlerError }),
      },
      'request completed',
    );
  });

  app.get('/health', async () => 'OK');

  // Release information: which version, commit, environment and pod served the request.
  // The API key value is never returned, only whether one is configured.
  app.get('/', async () => ({
    service: 'myapp',
    version,
    commit: process.env.GIT_SHA || 'unknown',
    environment: process.env.APP_ENV || 'unknown',
    apiKeyConfigured: Boolean(process.env.API_KEY),
    pod: hostname(),
  }));

  // Prometheus text format, scraped by the ServiceMonitor every 15 s.
  app.get('/metrics', async (request, reply) => {
    reply.type(metrics.registry.contentType);
    return metrics.registry.metrics();
  });

  // Lab test endpoints. /slow waits a random time up to 2 s.
  app.get('/slow', async () => {
    const delayMs = Math.round(random() * 2000);
    await sleep(delayMs);
    return { delay_ms: delayMs };
  });

  // /error fails with HTTP 500 about 30% of the time.
  app.get('/error', async (request, reply) => {
    if (random() < 0.3) {
      reply.code(500);
      return { error: 'simulated failure' };
    }
    return 'OK';
  });

  return app;
}
