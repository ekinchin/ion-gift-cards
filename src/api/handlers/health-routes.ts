import type { FastifyInstance } from 'fastify';
import { db } from '../../db/knex.ts';

export function registerHealthRoutes(app: FastifyInstance) {
  app.get('/ready', async (_request, reply) => {
    try {
      await db.raw('select 1').timeout(5_000);
      return { status: 'ok' };
    } catch {
      return reply.code(503).send({ status: 'unavailable' });
    }
  });
  app.get('/health', async () => {
    return { status: 'ok', timestamp: new Date().toISOString() };
  });
}
