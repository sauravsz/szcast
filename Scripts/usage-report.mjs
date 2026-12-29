import { spawnSync } from 'node:child_process';
import { legacyPath, path, report } from '../lib/usage.mjs';

// Read the private aggregate as a signed-in project member, never via a public stats URL.
const proxy = 'http://127.0.0.1:40000';
const daysFlag = process.argv.indexOf('--days');
const limit = daysFlag >= 0 ? Number(process.argv[daysFlag + 1]) : null;
if (daysFlag >= 0 && (!Number.isInteger(limit) || limit < 1)) {
  console.error('Usage: npm run usage -- [--days N]');
  process.exit(1);
}

function readBlob(blobPath) {
  const result = spawnSync('vercel', [
    'env', 'run', '-e', 'production', '--project', 'szcast', '--',
    'env', '-u', 'VERCEL_OIDC_TOKEN', 'vercel', 'blob', 'get', blobPath, '--access', 'private'
  ], {
    encoding: 'utf8', timeout: 30_000,
    env: { ...process.env, HTTPS_PROXY: proxy, HTTP_PROXY: proxy }
  });
  if (result.status === 1 && result.stderr.includes('Blob not found: ' + blobPath)) return null;
  if (result.status !== 0) {
    console.error('Cannot read the private counter. Check Vercel login, project membership and WARP.');
    process.exit(1);
  }
  return JSON.parse(result.stdout);
}

const saved = readBlob(path) ?? readBlob(legacyPath);
const { daily, totals } = report(saved, Date.now());
console.log('szcast · estimated active installations · UTC');
console.table([{ Today: totals[1], 'Last 7 days': totals[7], 'Last 30 days': totals[30], 'All time': totals.allTime }]);
console.table(limit ? daily.slice(0, limit) : daily);
