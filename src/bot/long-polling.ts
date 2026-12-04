import { configureBotApi, createBot } from './index.ts';
import { ConfigurationService } from '../configuration/configuration-service.ts';
import { pathToFileURL } from 'node:url';
import { writeFile, rm } from 'node:fs/promises';
import { postgresSessionStorage } from './session-storage.ts';
import { db } from '../db/knex.ts';

export type LongPollingBot = {
  start(): Promise<void> | void;
};

export async function startLongPolling(bot: LongPollingBot) {
  await bot.start();
}

async function main() {
  const telegramConfig = ConfigurationService.fromEnv().getTelegramConfig();
  if (telegramConfig.mode !== 'polling') {
    throw new Error('Telegram bot is configured for webhook mode, but long polling entrypoint was started');
  }

  const bot = createBot(telegramConfig, postgresSessionStorage);
  const heartbeatPath = '/tmp/ion-bot-ready';
  const heartbeat = async () => {
    try {
      // grammY types use the AbortSignal polyfill, while Node 24 supplies the same runtime API.
      const signal = AbortSignal.timeout(15_000) as unknown as Parameters<typeof bot.api.getMe>[0];
      await Promise.all([bot.api.getMe(signal), db.raw('select 1').timeout(10_000)]);
      await writeFile(heartbeatPath, String(Date.now()));
    } catch {
      await rm(heartbeatPath, { force: true });
      console.error(JSON.stringify({ event: 'bot_dependency_check_failed' }));
    }
  };
  let stopping = false;
  const stop = async () => {
    if (stopping) return;
    stopping = true;
    if (bot.isRunning()) await bot.stop();
  };
  process.once('SIGTERM', stop);
  process.once('SIGINT', stop);
  // Fail the process on an unhandled update, so restart policy can recover it.
  // Do not log the full grammY error: it can contain user input or request credentials.
  bot.catch(() => { console.error('{"event":"bot_update_failed"}'); throw new Error('Bot update failed'); });
  let timer: ReturnType<typeof setInterval> | undefined;
  try {
    await bot.init();
    const expectedUsername = process.env.TELEGRAM_EXPECTED_BOT_USERNAME?.replace(/^@/, '').toLowerCase();
    if (expectedUsername && bot.botInfo.username.toLowerCase() !== expectedUsername) {
      console.error('{"event":"bot_identity_mismatch"}');
      throw new Error('Telegram bot identity does not match the deployment configuration');
    }
    await bot.api.deleteWebhook({ drop_pending_updates: false });
    await configureBotApi(bot);
    await heartbeat();
    timer = setInterval(() => { void heartbeat(); }, 60_000);
    console.log('{"event":"bot_polling_starting"}');
    if (!stopping) await startLongPolling(bot);
  } finally {
    if (timer) clearInterval(timer);
    await rm(heartbeatPath, { force: true });
    await db.destroy();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    await main();
  } catch {
    console.error('{"event":"bot_process_failed"}');
    process.exitCode = 1;
  }
}
