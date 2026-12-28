import { createHash } from 'node:crypto';

export const path = 'usage/rolling-v1.json';
const dayLength = 86_400_000;
const size = 4096;
const idFormat = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const versionFormat = /^\d{1,5}(?:\.\d{1,5}){0,3}$/;

export function validPing(body) {
  return body !== null && typeof body === 'object' && Object.keys(body).length === 2 &&
    typeof body.installation === 'string' && idFormat.test(body.installation) &&
    typeof body.version === 'string' && versionFormat.test(body.version);
}

function decode(value) {
  const registers = Buffer.from(value, 'base64');
  if (registers.length !== size || registers.some(x => x > 33)) throw new Error('Invalid usage sketch');
  return registers;
}

// HyperLogLog: discard the identifier and digest, keeping only one small rank per bucket.
export function record(days, installation, now) {
  const day = Math.floor(now / dayLength);
  const recent = Object.fromEntries(Object.entries(days).filter(([d]) => +d > day - 30 && +d <= day));
  const registers = recent[day] ? decode(recent[day]) : Buffer.alloc(size);
  const digest = createHash('sha256').update(installation.toLowerCase()).digest();
  const bucket = digest.readUInt16BE(0) % size;
  const rank = Math.clz32(digest.readUInt32BE(2)) + 1;
  if (registers[bucket] >= rank) return null;
  registers[bucket] = rank;
  recent[day] = registers.toString('base64');
  return recent;
}

function estimate(registers) {
  let sum = 0, zeros = 0;
  for (const rank of registers) {
    sum += 2 ** -rank;
    if (rank === 0) zeros++;
  }
  const raw = 0.7213 / (1 + 1.079 / size) * size * size / sum;
  return Math.round(raw <= 2.5 * size && zeros ? size * Math.log(size / zeros) : raw);
}

export function report(days, now) {
  const today = Math.floor(now / dayLength);
  const union = Buffer.alloc(size);
  const daily = [];
  const totals = {};
  for (let offset = 0; offset < 30; offset++) {
    const key = today - offset;
    const registers = days[key] ? decode(days[key]) : Buffer.alloc(size);
    for (let i = 0; i < size; i++) union[i] = Math.max(union[i], registers[i]);
    daily.push({ date: new Date(key * dayLength).toISOString().slice(0, 10), active: estimate(registers) });
    if ([0, 6, 29].includes(offset)) totals[offset + 1] = estimate(union);
  }
  return { daily, totals };
}

const numberFormat = new Intl.NumberFormat('en-US');
const compactFormat = new Intl.NumberFormat('en-US', { notation: 'compact', maximumFractionDigits: 1 });
const utcDateFormat = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' });

const escapeXml = value => String(value).replace(/[&<>"']/g, ch => ({
  '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;'
})[ch]);

const formatCount = n => (n >= 10_000 ? compactFormat : numberFormat).format(n);

function usageSvg(data, theme) {
  const palette = theme === 'dark'
    ? { bg: '#0d1117', border: '#30363d', rule: '#21262d', ink: '#f0f6fc', body: '#c9d1d9', muted: '#8b949e', accent: '#ff4d6e' }
    : { bg: '#ffffff', border: '#d0d7de', rule: '#d8dee4', ink: '#1f2328', body: '#57606a', muted: '#656d76', accent: '#cf2249' };
  const subtitle = data ? `${utcDateFormat.format(Date.parse(data.date + 'T00:00:00Z'))} · UTC` : 'Temporarily unavailable';
  const values = data ? [data.today, data.last7, data.last30].map(formatCount) : ['—', '—', '—'];
  const full = data ? [data.today, data.last7, data.last30].map(n => numberFormat.format(n)) : ['unavailable', 'unavailable', 'unavailable'];
  const label = `Estimated active installations (${subtitle}): Today ${full[0]}, Last 7 days ${full[1]}, Last 30 days ${full[2]}`;
  const cols = [
    { x: 312, value: values[0], name: 'Today', color: palette.accent },
    { x: 440, value: values[1], name: 'Last 7 days', color: palette.ink },
    { x: 568, value: values[2], name: 'Last 30 days', color: palette.ink }
  ];
  return [
    `<svg xmlns="http://www.w3.org/2000/svg" width="640" height="80" viewBox="0 0 640 80" role="img" aria-label="${escapeXml(label)}">`,
    `<title>${escapeXml(label)}</title>`,
    `<rect x="0.5" y="0.5" width="639" height="79" rx="10" fill="${palette.bg}" stroke="${palette.border}"/>`,
    `<g font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif">`,
    `<text x="20" y="34" font-size="14" font-weight="600" fill="${palette.ink}">Active installations</text>`,
    `<text x="20" y="54" font-size="12" fill="${palette.muted}">${escapeXml(subtitle)}</text>`,
    `<line x1="248" y1="18" x2="248" y2="62" stroke="${palette.rule}"/>`,
    `<line x1="376" y1="18" x2="376" y2="62" stroke="${palette.rule}"/>`,
    `<line x1="504" y1="18" x2="504" y2="62" stroke="${palette.rule}"/>`,
    ...cols.map(col =>
      `<text x="${col.x}" y="39" text-anchor="middle" font-size="22" font-weight="600" font-variant-numeric="tabular-nums" fill="${col.color}">${escapeXml(col.value)}</text>` +
      `<text x="${col.x}" y="58" text-anchor="middle" font-size="11.5" fill="${palette.body}">${col.name}</text>`
    ),
    `</g></svg>`
  ].join('');
}

// Only expose the three estimates, never the registers, raw pings or daily history.
export async function publicCounts(request, store, now = Date.now()) {
  const headers = { 'Cache-Control': 'no-store', Allow: 'GET, HEAD' };
  if (!['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 405, headers });
  const params = new URL(request.url).searchParams;
  const wantsSvg = params.get('format') === 'svg';
  const theme = params.get('theme') === 'dark' ? 'dark' : 'light';
  try {
    const saved = await store.read();
    if (saved && (!saved.days || typeof saved.days !== 'object' || Array.isArray(saved.days))) {
      throw new Error('Invalid report');
    }
    const { totals, daily } = report(saved?.days ?? {}, now);
    const ttl = Math.min(300, Math.floor((dayLength - now % dayLength) / 1000));
    const body = { date: daily[0].date, today: totals[1], last7: totals[7], last30: totals[30] };
    if (wantsSvg) {
      return new Response(request.method === 'HEAD' ? null : usageSvg(body, theme), {
        headers: {
          'Content-Type': 'image/svg+xml; charset=utf-8',
          'Cache-Control': 'public, max-age=' + ttl + ', s-maxage=' + ttl,
          'Vercel-CDN-Cache-Control': 'public, max-age=' + ttl,
          'X-Content-Type-Options': 'nosniff'
        }
      });
    }
    return new Response(request.method === 'HEAD' ? null : JSON.stringify(body), {
      headers: {
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'public, max-age=0, must-revalidate',
        'Vercel-CDN-Cache-Control': 'public, max-age=' + ttl
      }
    });
  } catch {
    if (wantsSvg) {
      return new Response(request.method === 'HEAD' ? null : usageSvg(null, theme), {
        status: 503,
        headers: {
          ...headers,
          'Content-Type': 'image/svg+xml; charset=utf-8',
          'X-Content-Type-Options': 'nosniff'
        }
      });
    }
    return new Response(null, { status: 503, headers });
  }
}

export async function update(store, ping, now) {
  for (let attempt = 0; attempt < 5; attempt++) {
    const previous = await store.read();
    const days = record(previous?.days ?? {}, ping.installation, now);
    if (!days) return;
    if (await store.write(days, previous?.etag)) return;
    await new Promise(resolve => setTimeout(resolve, 10 + Math.random() * 60));
  }
  throw new Error('Busy');
}

export async function handle(request, store, now = Date.now()) {
  const reply = status => new Response(null, { status, headers: { 'Cache-Control': 'no-store', Allow: 'POST' } });
  if (request.method !== 'POST') return reply(405);
  if (request.headers.get('content-type')?.split(';')[0].trim() !== 'application/json') return reply(415);
  if (request.headers.has('origin')) return reply(403);
  const size = Number(request.headers.get('content-length'));
  if (!Number.isInteger(size) || size < 1 || size > 160 || request.headers.has('content-encoding')) return reply(413);
  let ping;
  try { ping = await request.json(); } catch { return reply(400); }
  if (!validPing(ping)) return reply(400);
  try {
    await update(store, ping, now);
    return reply(204);
  } catch {
    return reply(503);
  }
}
