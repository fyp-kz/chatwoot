// Регистрация → письмо → вид бизнеса → Telegram → сообщение клиента → ответ дошёл в Telegram.
import { botFather, connectBot, newBot, push, sentBy, shot, until } from './lib.mjs';
import { QUESTION, run } from './path.mjs';

const bot = newBot();
await run({
  connect: async page => {
    await page.click('button:has-text("Telegram")');
    await page.waitForSelector('#bot-message');
    await shot(page, 'telegram');
    await connectBot(page, botFather(bot.token));
    await page.waitForSelector(`text=@${bot.name}`);
  },
  ask: async page => {
    await push(bot.token, '/start');
    await page.waitForSelector('text=В боте нажали «Старт»');
    await shot(page, 'start');
    await push(bot.token, QUESTION);
  },
  received: async (_channel, _customer, text, auto, squeeze) => {
    const sent = await until(async () => { const all = await sentBy(bot.token); return all.some(line => line.includes(text)) && all; }, 20);
    console.log(`     клиенту в Telegram: ${JSON.stringify(sent)}`);
    // Ровно один автоответ, потом слова владельца
    return sent?.length === 2 && squeeze(sent[0]) === auto;
  },
});
