import test from 'node:test';
import assert from 'node:assert/strict';
import { handle, publicCounts, record, report, update, validPing } from '../lib/usage.mjs';

const day = 86_400_000;
const now = Date.UTC(2026, 11, 25);
const ping = { installation: '00000000-1234-4567-8123-000000000001', version: '2.0.5' };
const other = { ...ping, installation: '00000000-1234-4567-8123-000000000002' };
const request = (data, method = 'POST', extra = {}) => {
  const body = typeof data === 'string' ? data : JSON.stringify(data);
  const headers = { 'Content-Type': 'application/json', 'Content-Length': String(Buffer.byteLength(body)), ...extra };
  return new Request('https://example.test/api/usage', { method, headers, body: method === 'GET' ? null : body });
};

test('public totals match the CLI and roll over at midnight UTC without a new ping', async () => {
  const saved = record(record(null, other.installation, now - 7 * day), ping.installation, now);
  const store = { read: () => ({ days: saved, etag: 'private' }) };
  const get = new Request('https://example.test/api/active-installations');
  const before = await publicCounts(get, store, now + day - 2_000);
  assert.equal(before.status, 200);
  assert.equal(before.headers.get('Vercel-CDN-Cache-Control'), 'public, max-age=2');
  assert.deepEqual(await before.json(), { date: '2026-12-25', today: 1, last7: 1, last30: 2, allTime: 2 });
  const after = await publicCounts(get, store, now + day);
  assert.deepEqual(await after.json(), { date: '2026-12-26', today: 0, last7: 1, last30: 2, allTime: 2 });
  assert.equal((await publicCounts(new Request(get, { method: 'POST' }), store, now)).status, 405);
  assert.equal((await publicCounts(new Request(get, { method: 'HEAD' }), store, now)).body, null);
});

test('empty counter reports zero; storage failures do not masquerade as zero', async () => {
  const get = new Request('https://example.test/api/active-installations');
  const empty = await publicCounts(get, { read: () => null }, now);
  assert.deepEqual(await empty.json(), { date: '2026-12-25', today: 0, last7: 0, last30: 0, allTime: 0 });
  for (const read of [() => { throw new Error('private'); }, () => ({ days: null })]) {
    const failed = await publicCounts(get, { read }, now);
    assert.equal(failed.status, 503);
    assert.equal(await failed.text(), '');
    assert.equal(failed.headers.get('cache-control'), 'no-store');
  }
});

test('strict input and no read route', async () => {
  assert.ok(validPing(ping));
  for (const [data, method, extra, code] of [
    [ping, 'GET', {}, 405], [ping, 'POST', { origin: 'https://example.test' }, 403],
    [ping, 'POST', { 'Content-Type': 'text/plain' }, 415], ['x'.repeat(170), 'POST', {}, 413],
    ['bad', 'POST', {}, 400], [{ ...ping, version: 'invalid' }, 'POST', {}, 400],
    [{ ...ping, extra: true }, 'POST', {}, 400], [{ ...ping, installation: 'foo' }, 'POST', {}, 400]
  ]) assert.equal((await handle(request(data, method, extra), {}, now)).status, code);
});

test('retries are idempotent, no ID or per-device events are stored', async () => {
  let saved, writes = 0;
  const store = { read: () => saved, write: days => { saved = { days, etag: ++writes }; return true; } };
  for (const version of ['2.0.5', '2.0.6']) {
    const reply = await handle(request({ ...ping, version }), store, now);
    assert.equal(reply.status, 204);
    assert.equal(await reply.text(), '');
  }
  assert.equal(writes, 1);
  assert.ok(!JSON.stringify(saved).includes(ping.installation));
  assert.equal(report(saved.days, now).totals[1], 1);
  assert.equal(report(saved.days, now).totals.allTime, 1);
  assert.equal((await handle(request(ping), {}, now)).status, 503);
});

test('all-time keeps unique count and daily history while pruning old raw sketches', () => {
  let saved = record(null, ping.installation, now - 45 * day);
  saved = record(saved, other.installation, now - 8 * day);
  saved = record(saved, ping.installation, now - 6 * day);
  saved = record(saved, ping.installation, now);
  assert.equal(saved.version, 2);
  assert.equal(Object.keys(saved.days).length, 3);
  assert.equal(saved.history['2026-11-10'], 1);
  assert.equal(saved.history['2026-12-17'], 1);
  assert.equal(saved.history['2026-12-19'], 1);
  assert.equal(saved.history['2026-12-25'], 1);
  const res = report(saved, now);
  assert.deepEqual(res.totals, { 1: 1, 7: 1, 30: 2, allTime: 2 });
  assert.equal(res.daily.length, 46);
  assert.equal(res.daily[0].date, '2026-12-25');
  assert.equal(res.daily.at(-1).date, '2026-11-10');
  assert.equal(res.daily.at(-1).active, 1);
  const later = report(saved, now + 45 * day);
  assert.deepEqual(later.totals, { 1: 0, 7: 0, 30: 0, allTime: 2 });
  assert.equal(later.daily.length, 91);
});

test('legacy v1 flat map migrates seamlessly into v2 without losing older counts', async () => {
  const oldDay = Math.floor((now - 40 * day) / day);
  const todayNum = Math.floor(now / day);
  const onlyOld = record(null, ping.installation, now - 40 * day);
  const v1 = { [oldDay]: onlyOld.days[oldDay] };
  const initial = report(v1, now);
  assert.deepEqual(initial.totals, { 1: 0, 7: 0, 30: 0, allTime: 1 });
  assert.equal(initial.daily.at(-1).date, '2026-11-15');
  const migrated = record(v1, other.installation, now);
  assert.equal(migrated.version, 2);
  assert.equal(migrated.days[oldDay], undefined);
  assert.ok(migrated.days[todayNum]);
  assert.equal(migrated.history['2026-11-15'], 1);
  assert.equal(report(migrated, now).totals.allTime, 2);
});

test('concurrent updates re-read before retrying a conditional write', async () => {
  let saved = null;
  const store = {
    read: () => saved,
    write(days, etag) {
      if ((saved?.etag ?? undefined) !== etag) return false;
      saved = { days, etag: (etag ?? 0) + 1 };
      return true;
    }
  };
  await Promise.all([update(store, ping, now), update(store, other, now)]);
  assert.equal(report(saved.days, now).totals[1], 2);
  assert.equal(report(saved.days, now).totals.allTime, 2);
});

test('SVG badge renders 4 columns in light and dark themes, supports HEAD, and shows dashes on failure', async () => {
  const saved = record(record(null, other.installation, now - 40 * day), ping.installation, now);
  const store = { read: () => ({ days: saved, etag: 'private' }) };
  const lightReq = new Request('https://example.test/api/active-installations?format=svg&theme=light');
  const light = await publicCounts(lightReq, store, now + day - 2_000);
  assert.equal(light.status, 200);
  assert.equal(light.headers.get('content-type'), 'image/svg+xml; charset=utf-8');
  assert.equal(light.headers.get('cache-control'), 'public, max-age=2, s-maxage=2');
  assert.equal(light.headers.get('x-content-type-options'), 'nosniff');
  const lightSvg = await light.text();
  assert.match(lightSvg, /width="756"/);
  assert.match(lightSvg, /fill="#ffffff"/);
  assert.match(lightSvg, /Dec 25, 2026 · UTC/);
  assert.match(lightSvg, /Today 1, Last 7 days 1, Last 30 days 1, All time 2/);

  const darkReq = new Request('https://example.test/api/active-installations?format=svg&theme=dark');
  const darkSvg = await (await publicCounts(darkReq, store, now)).text();
  assert.match(darkSvg, /fill="#0d1117"/);

  const injected = new Request('https://example.test/api/active-installations?format=svg&theme=%22%3E%3Cscript%3E');
  const safeSvg = await (await publicCounts(injected, store, now)).text();
  assert.match(safeSvg, /fill="#ffffff"/);
  assert.ok(!safeSvg.includes('<script>'));

  const head = await publicCounts(new Request(lightReq, { method: 'HEAD' }), store, now);
  assert.equal(head.status, 200);
  assert.equal(head.headers.get('content-type'), 'image/svg+xml; charset=utf-8');
  assert.equal(head.body, null);

  const failed = await publicCounts(lightReq, { read: () => { throw new Error('private'); } }, now);
  assert.equal(failed.status, 503);
  assert.equal(failed.headers.get('cache-control'), 'no-store');
  const failedSvg = await failed.text();
  assert.match(failedSvg, /Temporarily unavailable/);
  assert.ok(!failedSvg.includes('>0<'));
});
