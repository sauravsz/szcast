import { handle } from '../lib/usage.mjs';
import { store } from '../lib/usage-store.mjs';

export default { fetch: request => handle(request, store) };
