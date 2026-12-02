import type { StorageAdapter } from 'grammy';
import { db } from '../db/knex.ts';
import type { SessionData } from './context.ts';

// Persist conversational state across deployments; business data lives in its own tables.
export const postgresSessionStorage: StorageAdapter<SessionData> = {
  async read(key) {
    const row = await db('bot_sessions').where({ key }).where('expires_at', '>', db.fn.now()).first('data');
    return row?.data;
  },
  async write(key, data) {
    await db('bot_sessions').insert({ key, data, expires_at: db.raw("now() + interval '1 day'") })
      .onConflict('key').merge();
  },
  async delete(key) {
    await db('bot_sessions').where({ key }).delete();
  },
};
