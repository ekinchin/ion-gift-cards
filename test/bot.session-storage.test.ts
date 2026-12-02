import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { postgresSessionStorage as storage } from '../src/bot/session-storage.ts';
import { db } from '../src/db/knex.ts';

after(async () => { await db.destroy(); });

test('conversation survives a storage read, can be replaced, expires and can be deleted', async () => {
  const key = 'session-storage-test';
  try {
    assert.equal(await storage.read(key), undefined);
    await storage.write(key, { cardCode: 'test-card' });
    assert.deepEqual(await storage.read(key), { cardCode: 'test-card' });
    await storage.write(key, { cardCode: 'another-card' });
    assert.deepEqual(await storage.read(key), { cardCode: 'another-card' });
    await db('bot_sessions').where({ key }).update({ expires_at: new Date(0) });
    assert.equal(await storage.read(key), undefined);
    await storage.write(key, {});
    await storage.delete(key);
    assert.equal(await storage.read(key), undefined);
  } finally {
    await db('bot_sessions').where({ key }).delete();
  }
});
