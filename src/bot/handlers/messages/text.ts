import type { TelegramConfig } from '../../../configuration/configuration-service.ts';
import { userCopy } from '../../../copy.ts';
import { cardOwnershipService, cardService, customerRepository, transactionReceiptService } from '../../../services/index.ts';
import { clearPendingCardFlow, type MyContext, type PendingConsentAction } from '../../context.ts';
import { formatBotErrorMessage } from '../../error-copy.ts';
import {
  formatReceiptSkipReason,
  parseReceiptSkipInput,
  promptForReceiptAttachment,
} from '../../receipt-flow.ts';
import { requireBotOperator } from '../access.ts';
import { mainMenuKeyboard } from '../keyboards.ts';
import {
  createPersonalCardForCurrentCustomer,
  linkCardToCurrentCustomer,
  mainMenuReplyOptions,
  promptLinkCardScan,
  promptOwnershipConfirmation,
  resolveCurrentCustomer,
  unlinkCardFromCurrentCustomer,
  unlinkCurrentCardFromCurrentCustomer,
} from '../card-replies.ts';
import { handleMenuButton, handlePendingMenuAction } from '../menu-handlers.ts';
import { acceptTransferForCurrentCustomer } from '../commands/accept-transfer.ts';
import { startCommandHandler } from '../commands/start.ts';
import { startTransferForCurrentCustomer } from '../commands/transfer.ts';

const confirmationButtons = new Set<string>([
  userCopy.bot.personalDataConsent.acceptButton,
  userCopy.bot.personalDataConsent.declineButton,
  userCopy.bot.ownershipConfirmation.acceptTransferButton,
  userCopy.bot.ownershipConfirmation.transferButton,
  userCopy.bot.ownershipConfirmation.cancelButton,
  userCopy.bot.unlinkPrivacy.confirmButton,
  userCopy.bot.unlinkPrivacy.cancelButton,
]);

async function preparePersonalDataConsentResponse(ctx: MyContext, text: string, telegramConfig: TelegramConfig) {
  const copy = userCopy.bot.personalDataConsent;
  if (text !== copy.acceptButton && text !== copy.declineButton) {
    return;
  }

  const pending = ctx.session.pendingConsentAction;
  if (!pending) {
    return;
  }

  if (text === copy.declineButton) {
    return async () => ctx.reply(copy.declined, await mainMenuReplyOptions(ctx));
  }

  const customer = await resolveCurrentCustomer(ctx);
  if (!customer) {
    return;
  }

  await customerRepository.recordConsent(customer.id, 'telegram');
  return () => resumeAfterConsent(ctx, pending, telegramConfig);
}

async function resumeAfterConsent(ctx: MyContext, pending: PendingConsentAction, telegramConfig: TelegramConfig) {
  await ctx.reply(userCopy.bot.personalDataConsent.accepted);

  if (pending.action === 'createPersonalCard') {
    await createPersonalCardForCurrentCustomer(ctx);
    return;
  }

  if (pending.action === 'linkCard') {
    if (pending.code) {
      await linkCardToCurrentCustomer(ctx, pending.code);
    } else {
      await promptLinkCardScan(ctx, telegramConfig);
    }
    return;
  }

  await promptOwnershipConfirmation(ctx, { action: 'acceptTransfer', token: pending.token });
}

function prepareOwnershipConfirmationResponse(ctx: MyContext, text: string) {
  const copy = userCopy.bot.ownershipConfirmation;
  const pending = ctx.session.pendingOwnershipConfirmation;
  if (!pending) {
    return;
  }

  const confirmButton = pending.action === 'acceptTransfer'
    ? copy.acceptTransferButton
    : copy.transferButton;
  if (text !== confirmButton && text !== copy.cancelButton) {
    return;
  }

  if (text === copy.cancelButton) {
    return async () => ctx.reply(copy.cancelled, await mainMenuReplyOptions(ctx));
  }

  if (pending.action === 'acceptTransfer') {
    return () => acceptTransferForCurrentCustomer(ctx, pending.token);
  }

  return () => startTransferForCurrentCustomer(ctx, pending.code);
}

function prepareUnlinkConfirmationResponse(ctx: MyContext, text: string) {
  const copy = userCopy.bot.unlinkPrivacy;
  if (text !== copy.confirmButton && text !== copy.cancelButton) {
    return;
  }

  const pending = ctx.session.pendingUnlinkConfirmation;
  if (!pending) {
    return;
  }

  if (text === copy.cancelButton) {
    return async () => ctx.reply(copy.cancelled, await mainMenuReplyOptions(ctx));
  }

  const { code } = pending;
  if (code) {
    return () => unlinkCardFromCurrentCustomer(ctx, code);
  }

  return () => unlinkCurrentCardFromCurrentCustomer(ctx);
}

export function createTextMessageHandler(telegramConfig: TelegramConfig) {
  return async (ctx: MyContext) => {
    const code = ctx.message!.text!.trim();
    if (code.startsWith('/')) return;
    if (confirmationButtons.has(code)) {
      const respond = prepareUnlinkConfirmationResponse(ctx, code)
        ?? prepareOwnershipConfirmationResponse(ctx, code)
        ?? await preparePersonalDataConsentResponse(ctx, code, telegramConfig);
      if (respond) {
        clearPendingCardFlow(ctx.session);
        await respond();
        return;
      }

      const session = ctx.session;
      const awaitingReply = session.action || session.pendingConsentAction || session.pendingOwnershipConfirmation
        || session.pendingUnlinkConfirmation || session.pendingCardOperation || session.pendingReceipt;
      if (!awaitingReply) {
        await startCommandHandler(ctx);
      }
      return;
    }
    if (await handleMenuButton(ctx, code, telegramConfig)) return;
    if (await handlePendingMenuAction(ctx, code, telegramConfig)) return;

    if (ctx.session.pendingCardOperation) {
      const pendingOperation = ctx.session.pendingCardOperation;
      const operatorId = await requireBotOperator(ctx);
      if (!operatorId) {
        return;
      }

      try {
        const result = pendingOperation.action === 'debit'
          ? await cardService.debit(code, pendingOperation.amount, operatorId, pendingOperation.description)
          : await cardService.credit(code, pendingOperation.amount, operatorId, pendingOperation.description);
        ctx.session.pendingCardOperation = undefined;
        if (pendingOperation.action === 'debit') {
          await ctx.reply(`${userCopy.bot.operations.debited}: ${pendingOperation.amount} ₽\n${userCopy.bot.cards.card}: ${code}\n${userCopy.bot.operations.remaining}: ${result.card.balance} ₽`);
        } else {
          await ctx.reply(`${userCopy.bot.operations.credited}: ${pendingOperation.amount} ₽\n${userCopy.bot.cards.card}: ${code}\n${userCopy.bot.cards.balance}: ${result.card.balance} ₽`);
        }
        await promptForReceiptAttachment(ctx, telegramConfig, {
          transactionId: result.transaction.id,
          operationType: result.transaction.type,
          cardCode: result.card.code,
          amount: pendingOperation.amount,
          balanceAfter: result.card.balance,
        });
      } catch (error) {
        await ctx.reply(`${userCopy.bot.replies.errorPrefix} ${formatBotErrorMessage(error)}`);
      }
      return;
    }

    if (ctx.session.pendingReceipt) {
      const operatorId = await requireBotOperator(ctx);
      if (!operatorId) {
        return;
      }

      const parsed = parseReceiptSkipInput(code);
      if (!parsed.ok) {
        await ctx.reply(userCopy.bot.replies.invalidReceiptSkipReason);
        return;
      }

      try {
        const receipt = await transactionReceiptService.skipReceipt({
          transactionId: ctx.session.pendingReceipt.transactionId,
          reason: parsed.reason,
          comment: parsed.comment,
          operatorId,
        });
        ctx.session.pendingReceipt = undefined;
        await ctx.reply(
          `${userCopy.bot.receipts.skipped}: ${formatReceiptSkipReason(receipt.skip_reason!)}`,
          { reply_markup: mainMenuKeyboard(true) }
        );
      } catch (error) {
        await ctx.reply(`${userCopy.bot.replies.errorPrefix} ${formatBotErrorMessage(error)}`);
      }
      return;
    }

    try {
      const { balance } = await cardService.getBalance(code);
      await ctx.reply(`${userCopy.bot.cards.card}: ${code}\n${userCopy.bot.cards.balance}: ${balance} ₽`);
    } catch {
      await ctx.reply(userCopy.bot.replies.cardNotFoundWithHint);
    }
  };
}
