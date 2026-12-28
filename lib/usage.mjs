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

// Only expose the three estimates, never the registers, raw pings or daily history.
export async function publicCounts(request, store, now = Date.now()) {
  const headers = { 'Cache-Control': 'no-store', Allow: 'GET, HEAD' };
  if (!['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 405, headers });
  try {
    const saved = await store.read();
    if (saved && (!saved.days || typeof saved.days !== 'object' || Array.isArray(saved.days))) {
      throw new Error('Invalid report');
    }
    const { totals, daily } = report(saved?.days ?? {}, now);
    const ttl = Math.min(300, Math.floor((dayLength - now % dayLength) / 1000));
    const body = { date: daily[0].date, today: totals[1], last7: totals[7], last30: totals[30] };
    return new Response(request.method === 'HEAD' ? null : JSON.stringify(body), {
      headers: {
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'public, max-age=0, must-revalidate',
        'Vercel-CDN-Cache-Control': 'public, max-age=' + ttl
      }
    });
  } catch {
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
