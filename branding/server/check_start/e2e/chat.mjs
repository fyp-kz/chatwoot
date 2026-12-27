// То же через чат по ссылке: клиент пишет на странице /chat/<код>, там же видит ответ.
import { check, RUN, shot } from './lib.mjs';
import { QUESTION, run } from './path.mjs';

await run({
  connect: async page => {
    await page.click('button:has-text("Чат на сайт")');
    await page.waitForSelector('text=Ссылка на ваш чат');
  },
  ask: async page => {
    const [chat] = await Promise.all([page.waitForEvent('popup'), page.click('a:has-text("Открыть чат")')]);
    await chat.locator('textarea').first().waitFor();
    await shot(chat, 'customer');
    await chat.locator('textarea').first().fill(QUESTION);
    await chat.keyboard.press('Enter');
    await chat.getByText(QUESTION).first().waitFor();
    await page.bringToFront();
    return chat;
  },
  received: async (_channel, chat, text) => {
    await chat.getByText(text).first().waitFor();
    await chat.getByText(RUN === 3 ? 'поштаңызды қалдырыңыз' : 'Оставьте почту').first().waitFor();
    check('клиент не видит имени из почты', !/Aigul/i.test(await chat.innerText('body')));
    await chat.bringToFront();
    await shot(chat, 'customer-answered');
    return true;
  },
});
