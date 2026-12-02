import Fastify from 'fastify';
import { registerRoutes } from './api/routes.ts';
import { resolveApiListenOptions } from './api/server-config.ts';
import { ConfigurationService } from './configuration/configuration-service.ts';
import { db } from './db/knex.ts';

const app = Fastify({ logger: true });
const configurationService = ConfigurationService.fromEnv();
const apiConfig = configurationService.getApiConfig();

const listenOptions = resolveApiListenOptions(apiConfig);

await registerRoutes(app);
app.addHook('onClose', async () => { await db.destroy(); });
for (const signal of ['SIGINT', 'SIGTERM'] as const) {
  process.once(signal, () => { void app.close(); });
}

try {
  await app.listen(listenOptions);
  console.log(`🚀 Server running at http://${listenOptions.host}:${listenOptions.port}`);
} catch (err) {
  app.log.error(err);
  process.exit(1);
}
