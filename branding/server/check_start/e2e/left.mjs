// Подключил канал и закрыл страницу, не нажав «Перейти в кабинет». Письмо, /app и настройки должны вести в кабинет,
// а в списке видны слова клиента, не автоответ. Telegram и чат по два раза, каждый раз новый человек.
import {
  BASE, MAIL_URL, PASSWORD, accountOf, botFather, check, confirm, connectBot, describe, finish, login, mail, newBot, phone, push, resetLimits, shot, signup, sql, step, until,
} from '../e2e/lib.mjs';

const WORDS = 'Сколько стоит букет роз?';
const channels = {
  telegram: async page => {
    const bot = newBot();
    await page.click('button:has-text("Telegram")');
    await connectBot(page, botFather(bot.token));
    await page.waitForSelector(`text=@${bot.name}`);
    // Без «Старт»: иначе автоответ уйдёт раньше слов клиента и проверка списка ничего не докажет.
    return () => push(bot.token, WORDS);
  },
  chat: async (page, email) => {
    await page.click('button:has-text("Чат на сайт")');
    await page.waitForSelector('text=Ссылка на ваш чат');
    const [{ website_token: code }] = sql(`SELECT website_token FROM channel_web_widgets WHERE account_id = ${accountOf(email).id}`);
    return async () => {
      const guest = await phone();
      await guest.goto(`${BASE}/chat/${code}`);
      await guest.locator('textarea').first().fill(WORDS);
      await guest.keyboard.press('Enter');
      await guest.getByText(WORDS).first().waitFor();
      await guest.waitForTimeout(1500);
      await guest.context().close();
    };
  },
};
// Кнопка письма о диалоге
const button = async email => {
  const found = await until(async () => {
    const { messages } = await (await fetch(`${MAIL_URL}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`)).json();
    for (const { ID, Subject } of messages) {
      const { HTML } = await (await fetch(`${MAIL_URL}/api/v1/message/${ID}`)).json();
      const link = HTML.match(/href="([^"]*conversations\/\d+[^"]*)"/)?.[1].replaceAll('&amp;', '&');
      if (link) return { Subject, link };
    }
    return null;
  }, 60);
  if (!found) throw new Error('письма о диалоге нет');
  console.log(`     письмо: ${found.Subject}`);
  return found.link;
};

for (const [name, connect] of Object.entries(channels)) {
  for (const time of [1, 2]) {
    const tag = `${name}-${time}`;
    await step(`${tag}: закрыл вкладку после подключения и вернулся по письму`, async () => {
      resetLimits();
      const email = mail('aigul');
      let page = await phone();
      const context = page.context();
      await signup(page, email);
      await confirm(page, email);
      await describe(page);
      const { id } = accountOf(email);
      const at = async path => { await page.goto(`${BASE}${path}`); await page.waitForTimeout(3000); return new URL(page.url()).pathname; };
      check(`${tag}: без канала /app ведёт на подключение`, (await at('/app')).endsWith('/onboarding/inbox-setup'), page.url());

      const write = await connect(page, email);
      await page.reload();
      await page.getByText('Ждём первое сообщение').waitFor();
      check(`${tag}: обновление страницы не сбивает экран успеха`, page.url().includes(`inbox-setup?channel=${name}`), page.url());
      await page.close();
      // Письмо не шлём тому, кто сейчас в кабинете, а «в кабинете» держится ещё 20 секунд.
      await new Promise(done => { setTimeout(done, 25000); });
      await write();

      page = await context.newPage();
      await page.goto(await button(email));
      await page.locator('.ProseMirror').waitFor();
      check(`${tag}: письмо открыло диалог`, /\/conversations\/\d+/.test(page.url()), page.url());
      await page.locator('.message-bubble-container').getByText(WORDS).first().waitFor();
      await shot(page, `${tag}-letter`);

      check(`${tag}: /app ведёт в кабинет`, (await at('/app')).endsWith('/dashboard'), page.url());
      const card = page.locator('.conversation').first();
      await card.waitFor();
      const auto = sql(`SELECT count(*)::int AS n FROM messages WHERE account_id = ${id} AND message_type = 3`)[0].n;
      check(`${tag}: автоответ был`, auto > 0, auto);
      check(`${tag}: в списке слова клиента`, (await card.innerText()).includes(WORDS), await card.innerText());
      await shot(page, `${tag}-list`);
      check(`${tag}: настройки открываются`, (await at(`/app/accounts/${id}/settings/inboxes/list`)).endsWith('/settings/inboxes/list'), page.url());

      // Другой телефон: сначала вход
      const other = await phone();
      await login(other, email, PASSWORD);
      await other.waitForURL('**/dashboard');
      await other.locator('.conversation').first().getByText(WORDS).waitFor();
      await other.context().close();
      await context.close();
    });
  }
}
await finish();
