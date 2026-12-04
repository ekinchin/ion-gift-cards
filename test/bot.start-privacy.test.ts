import test from 'node:test';
import assert from 'node:assert/strict';
import { Bot } from 'grammy';
import { registerCommandHandlers } from '../src/bot/handlers/commands.ts';
import { cardOwnershipService, customerRepository, operatorRepository } from '../src/services/index.ts';
import type { MyContext, SessionData } from '../src/bot/context.ts';

function makeContext() {
  const replies: Array<{ text: string; options?: unknown }> = [];
  const message = { text: '/start', entities: [{ type: 'bot_command', offset: 0, length: 6 }] };
  return {
    from: { id: 1001, first_name: 'Test', last_name: 'User', username: 'test_user' },
    update: { message },
    message,
    session: {
      action: 'link',
      pendingConsentAction: { action: 'createPersonalCard' },
      pendingOwnershipConfirmation: { action: 'acceptTransfer', token: 'transfer-token' },
      pendingUnlinkConfirmation: {},
      pendingReceipt: { transactionId: 'tx-1', operationType: 'CREATE' },
    } as SessionData,
    replies,
    async reply(replyText: string, options?: unknown) {
      replies.push({ text: replyText, options });
    },
  };
}

function patchMethod<T extends object, K extends keyof T>(target: T, key: K, replacement: T[K]) {
  const original = target[key];
  target[key] = replacement;
  return () => {
    target[key] = original;
  };
}

test('/start does not create a customer before personal data consent', async () => {
  const ctx = makeContext();
  const bot = new Bot<MyContext>('test-token');
  registerCommandHandlers(bot, { mode: 'polling', botToken: 'test-token', identityHmacSecret: 'test-secret' });
  let resolved = false;
  const restoreOperator = patchMethod(operatorRepository, 'findByTelegramUserIdHash', async () => null);
  const restoreLookup = patchMethod(customerRepository, 'findByTelegramUserIdHash', async () => null);
  const restoreList = patchMethod(cardOwnershipService, 'listCards', async () => []);
  const restoreResolve = patchMethod(cardOwnershipService, 'resolveCustomer', async () => {
    resolved = true;
    return {
      customer: { id: 'customer-1' },
      identity: {},
    };
  });

  try {
    await bot.middleware()(ctx as never, async () => {});

    assert.equal(resolved, false);
    assert.equal(ctx.session.action, undefined);
    assert.equal(ctx.session.pendingConsentAction, undefined);
    assert.equal(ctx.session.pendingOwnershipConfirmation, undefined);
    assert.equal(ctx.session.pendingUnlinkConfirmation, undefined);
    assert.equal(ctx.session.pendingReceipt?.transactionId, 'tx-1');
    assert.match(ctx.replies[0]!.text, /бот кофейни Ион/);
  } finally {
    restoreResolve();
    restoreList();
    restoreLookup();
    restoreOperator();
  }
});
