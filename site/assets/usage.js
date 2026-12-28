const dateLabel = document.getElementById('usage-date');
const counts = document.querySelectorAll('#usage [data-count]');
const dateFormat = new Intl.DateTimeFormat('en-US', { dateStyle: 'medium', timeZone: 'UTC' });
const numberFormat = new Intl.NumberFormat('en-US');
const compact = new Intl.NumberFormat('en-US', { notation: 'compact', maximumFractionDigits: 1 });
let timer;
let loading = false;

async function refresh() {
  clearTimeout(timer);
  if (loading || document.hidden) return;
  loading = true;
  let delay = 15 * 60_000;
  try {
    const response = await fetch('/api/active-installations', {
      credentials: 'omit', signal: AbortSignal.timeout(8000)
    });
    if (!response.ok) throw new Error();
    const data = await response.json();
    const timestamp = Date.parse(data.date + 'T00:00:00Z');
    const values = Array.from(counts, node => data[node.dataset.count]);
    if (!Number.isFinite(timestamp) || values.some(n => !Number.isSafeInteger(n) || n < 0)) throw new Error();
    counts.forEach((node, i) => {
      const full = numberFormat.format(values[i]);
      node.textContent = values[i] >= 10_000 ? compact.format(values[i]) : full;
      node.title = full;
      node.setAttribute('aria-label', full);
    });
    dateLabel.textContent = dateFormat.format(timestamp) + ' · UTC';
  } catch {
    for (const node of counts) {
      node.textContent = '—';
      node.removeAttribute('title');
      node.removeAttribute('aria-label');
    }
    dateLabel.textContent = 'Counts temporarily unavailable.';
    delay = 60_000;
  } finally {
    loading = false;
    const untilMidnight = 86_400_000 - Date.now() % 86_400_000;
    if (!document.hidden) timer = setTimeout(refresh, Math.min(delay, untilMidnight + 1500));
  }
}

document.addEventListener('visibilitychange', refresh);
window.addEventListener('pageshow', event => { if (event.persisted) refresh(); });
refresh();
