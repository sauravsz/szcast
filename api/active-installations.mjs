import { publicCounts } from '../lib/usage.mjs';
import { store } from '../lib/usage-store.mjs';

export default { fetch: request => publicCounts(request, store) };
