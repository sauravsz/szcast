import { spawnSync } from 'node:child_process';
import { path, report } from '../lib/usage.mjs';

// Read the private aggregate as a signed-in project member, never via a public stats URL.
const proxy = 'http://127.0.0.1:40000';
const result = spawnSync('vercel', [
  'env', 'run', '-e', 'production', '--project', 'szcast', '--',
  'env', '-u', 'VERCEL_OIDC_TOKEN', 'vercel', 'blob', 'get', path, '--access', 'private'
], {
  encoding: 'utf8', timeout: 30_000,
  env: { ...process.env, HTTPS_PROXY: proxy, HTTP_PROXY: proxy }
});
const empty = result.status === 1 && result.stderr.includes('Blob not found: ' + path);
if (result.status !== 0 && !empty) {
  console.error('Cannot read the private counter. Check Vercel login, project membership and WARP.');
  process.exit(1);
}
const { daily, totals } = report(empty ? {} : JSON.parse(result.stdout), Date.now());
console.log('szcast · estimated active installations · UTC');
console.table([{ Today: totals[1], 'Last 7 days': totals[7], 'Last 30 days': totals[30] }]);
console.table(daily);
