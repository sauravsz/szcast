import { get, put, BlobPreconditionFailedError } from '@vercel/blob';
import { path } from './usage.mjs';

export const store = {
  async read() {
    const file = await get(path, { access: 'private', useCache: false });
    if (!file) return null;
    if (file.statusCode !== 200 || !file.blob.etag) throw new Error('Unavailable');
    return { days: await new Response(file.stream).json(), etag: file.blob.etag };
  },
  async write(days, etag) {
    try {
      await put(path, JSON.stringify(days), {
        access: 'private', contentType: 'application/json', addRandomSuffix: false, ttlDays: 30,
        ...(etag ? { ifMatch: etag } : { allowOverwrite: false })
      });
      return true;
    } catch (error) {
      if (error instanceof BlobPreconditionFailedError || (!etag && /already exists/i.test(error.message))) return false;
      throw error;
    }
  }
};
