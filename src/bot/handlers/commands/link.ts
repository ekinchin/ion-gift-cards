import type { CommandContext } from 'grammy';
import type { TelegramConfig } from '../../../configuration/configuration-service.ts';
import type { MyContext } from '../../context.ts';
import { linkCardToCurrentCustomer, promptLinkCardScan, replyExistingLinkedCard, requirePersonalDataConsent } from '../card-replies.ts';

export function createLinkCommandHandler(telegramConfig: TelegramConfig) {
  return async function linkCommandHandler(ctx: CommandContext<MyContext>) {
    ctx.session.action = undefined;
    const code = ctx.match?.trim();
    if (!code) {
      if (await replyExistingLinkedCard(ctx)) {
        return;
      }
      if (!await requirePersonalDataConsent(ctx, { action: 'linkCard' })) {
        return;
      }
      await promptLinkCardScan(ctx, telegramConfig);
      return;
    }

    await linkCardToCurrentCustomer(ctx, code);
  };
}
