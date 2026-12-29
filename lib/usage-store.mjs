import { get, put, BlobPreconditionFailedError } from '@vercel/blob';
import { legacyPath, path } from './usage.mjs';

export const store = {
  async read() {
    const file = await get(path, { access: 'private', useCache: false });
    if (file) {
      if (file.statusCode !== 200 || !file.blob.etag) throw new Error('Unavailable');
      return { days: await new Response(file.stream).json(), etag: file.blob.etag };
    }
    const legacy = await get(legacyPath, { access: 'private', useCache: false });
    if (!legacy) return null;
    if (legacy.statusCode !== 200) throw new Error('Unavailable');
    return { days: await new Response(legacy.stream).json(), etag: null };
  },
  async write(data, etag) {
    try {
      await put(path, JSON.stringify(data), {
        access: 'private', contentType: 'application/json', addRandomSuffix: false,
        ...(etag ? { ifMatch: etag } : { allowOverwrite: false })
      });
      return true;
    } catch (error) {
      if (error instanceof BlobPreconditionFailedError || (!etag && /already exists/i.test(error.message))) return false;
      throw error;
    }
  }
};
