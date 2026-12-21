const { parse } = require('dotenv');
const { existsSync, readFileSync } = require('node:fs');

async function check() {
  const local = existsSync('.env') ? parse(readFileSync('.env')) : {};
  const password = process.env.HEALTH_PASSWORD ?? local.HEALTH_PASSWORD;
  const headers = password
    ? { Authorization: 'Basic ' + Buffer.from('health:' + password).toString('base64') }
    : {};
  const base = 'http://127.0.0.1:' + (process.env.PORT || local.PORT || 3000);
  const health = await fetch(base + '/health', { headers, signal: AbortSignal.timeout(2000) });
  if (!health.ok || (await health.json()).status !== 'ok') throw new Error('Unhealthy API');
  const home = await fetch(base + '/', { signal: AbortSignal.timeout(2000) });
  if (!home.ok || !home.headers.get('content-type')?.includes('text/html')) throw new Error('Missing client');
}

check().catch(() => { process.exitCode = 1; });
