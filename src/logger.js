import { hostname } from 'node:os';
import { version } from './release.js';

// Fastify logs with pino: one JSON object per line on stdout. The container
// runtime collects stdout, so the app never manages log files.
// Example:
// {"level":"error","timestamp":"2026-11-30T10:00:00.000Z","service":"myapp","version":"1.2.0",
//  "commit":"abc123","pod":"myapp-6d9f-x2k4p","reqId":"req-1","method":"GET","path":"/error",
//  "route":"/error","status":500,"duration_ms":1,"msg":"request completed"}
export const loggerOptions = {
  level: process.env.LOG_LEVEL || 'info',
  timestamp: () => `,"timestamp":"${new Date().toISOString()}"`,
  formatters: {
    level: (label) => ({ level: label }),
  },
  base: {
    service: 'myapp',
    version,
    commit: process.env.GIT_SHA || 'unknown',
    pod: hostname(),
  },
};
