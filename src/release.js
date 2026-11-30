import { readFileSync } from 'node:fs';

// Version of the running release, shared by GET / and the log lines.
export const { version } = JSON.parse(
  readFileSync(new URL('../package.json', import.meta.url), 'utf8'),
);
