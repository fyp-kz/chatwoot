// Первая польза: один владелец, три вымышленных обращения, взять себе, заметка, ручной ответ.
// Ширина в конце имени проверки: first-value-320, first-value-390. Telegram и почта поддельные, наружу ничего не уходит.
import {
  accountOf, botFather, change, check, confirm, connectBot, describe, finish, mail, mark, newBot, phone, reply, seconds, sentBy, shot, signup, sql, step, until,
} from './lib.mjs';

const WIDTH = Number(process.env.CHECK.match(/-(\d{3})(\.mjs)?$/)[1]);
const { FRONTEND_URL: BASE, TG_URL } = process.env;
const PEOPLE = [
  { chat: 601, name: 'Алия', text: 'Здравствуйте! Сколько стоит букет из 15 роз?' },
  { chat: 602, name: 'Марат', text: 'Можно доставку сегодня до 18:00?' },
  { chat: 603, name: 'Жанна', text: 'Вчера привезли увядшие цветы. Что делать?' },
];
const NOTE = 'Заменить букет бесплатно, курьер свободен после 15:00';
const ANSWER = 'Жанна, извините! Сегодня после 15:00 привезём новый букет бесплатно.';
const PRICE = 'Здравствуйте, Алия! 15 роз стоят 9000 тенге.';
const LATE = 'Да, успеем до 18:00. Напишите, пожалуйста, адрес.';

const bot = newBot();
const push = async ({ chat, name, text }) => {
  const answer = await fetch(`${TG_URL}/push`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token: bot.token, chat_id: chat, first_name: name, text }),
  });
  if (!answer.ok) throw new Error(`webhook ${answer.status}`);
};
const page = await phone({ viewport: { width: WIDTH, height: WIDTH === 320 ? 568 : 844 } });
let taps = 0;
const tap = async target => { taps += 1; await target.click(); };
const seen = text => page.getByText(text).filter({ visible: true }).first();
const inView = async text => {
  const box = await seen(text).boundingBox().catch(() => null);
  return !!box && box.y >= 0 && box.y + box.height <= page.viewportSize().height;
};
const chatOf = name => sql(`SELECT c.id, c.display_id, c.assignee_id, c.status FROM conversations c JOIN contacts p ON p.id = c.contact_id WHERE p.name LIKE '${name}%'`)[0];
const cards = () => page.goto(`${BASE}/app/accounts/${account.id}/dashboard`);
const open = async ({ name, text }) => {
  await cards();
  await seen(name).waitFor();
  await tap(seen(name));
  await page.waitForURL('**/conversations/**');
  await page.locator('.ProseMirror').waitFor();
  await seen(text).waitFor();
  await page.waitForTimeout(800);
};
const BANNER = 'отвечает другой человек';
const [ALIYA, MARAT, ZHANNA] = PEOPLE;
const email = mail('gulzar');
let account;

await step('подготовка: кабинет, вид бизнеса, бот', async () => {
  await signup(page, email);
  await confirm(page, email);
  await describe(page);
  account = accountOf(email);
  await page.click('button:has-text("Telegram")');
  await page.waitForSelector('#bot-message');
  await connectBot(page, botFather(bot.token));
  await page.waitForSelector(`text=@${bot.name}`);
  mark('бот подключён');
});

await step('пусто: владелец понимает, что делать дальше', async () => {
  await cards();
  await page.waitForTimeout(2500);
  await shot(page, 'empty');
  console.log(`     адрес: ${page.url().replace(BASE, '')}`);
});

await step('три обращения появились сами, видно, кто и что спросил', async () => {
  for (const person of PEOPLE) await push(person);
  for (const { text } of PEOPLE) await seen(text).waitFor();
  mark('три обращения на экране');
  await page.waitForTimeout(3500); // автоответы ушли, слова клиентов должны остаться
  await shot(page, 'three');
  for (const { name, text } of PEOPLE) {
    check(`${name}: имя и вопрос видны без прокрутки`, (await inView(name)) && (await inView(text)));
  }
  console.log(`     назначено: ${JSON.stringify(PEOPLE.map(person => chatOf(person.name)))}`);
});

await step('жалоба: открыть и взять себе', async () => {
  // Владельца не было в кабинете, когда написал клиент: автоназначение никого не выбрало.
  change(`UPDATE conversations SET assignee_id = NULL WHERE id = ${chatOf(ZHANNA.name).id}`);
  taps = 0;
  await open(ZHANNA);
  await shot(page, 'complaint');
  const before = chatOf(ZHANNA.name);
  await page.locator('.ProseMirror').click();
  await page.keyboard.type('Ж');
  await page.waitForTimeout(500);
  await shot(page, 'typing');
  if (!before.assignee_id) check('ничей диалог не приписан «другому человеку»', !(await seen(BANNER).isVisible()));
  const mine = page.getByRole('button', { name: 'Отвечу я' });
  check('кнопка «Отвечу я» под рукой', await mine.isVisible());
  if (await mine.isVisible()) await tap(mine);
  await page.locator('.ProseMirror').click();
  await page.keyboard.press('Backspace');
  const after = await until(() => { const chat = chatOf(ZHANNA.name); return chat.assignee_id && chat; }, 10);
  check('ответственный: владелец', !!after, before);
  console.log(`     нажатий от списка до ответственного: ${taps}`);
  await shot(page, 'mine');
});

await step('заметка остаётся внутри', async () => {
  await page.locator('.reply-box').getByText('Заметка', { exact: true }).click();
  await page.waitForTimeout(300);
  await shot(page, 'note-mode');
  await reply(page, NOTE);
  await seen(NOTE).waitFor();
  const row = await until(() => sql(`SELECT private FROM messages WHERE content = '${NOTE}'`)[0], 10);
  check('в базе это заметка', row?.private === true, row);
  await page.waitForTimeout(2500);
  check('клиенту заметка не ушла', !(await sentBy(bot.token)).some(line => line?.includes('курьер свободен')));
  await shot(page, 'note');
  const mode = await page.locator('.reply-box').getAttribute('class');
  console.log(`     поле после заметки: ${/is-private/.test(mode) ? 'всё ещё заметка' : 'ответ клиенту'}`);
});

await step('ручной ответ уходит один раз и нужному человеку', async () => {
  await page.locator('.reply-box').getByText('Ответить', { exact: true }).click();
  await reply(page, ANSWER);
  const all = await until(async () => {
    const rows = (await (await fetch(`${TG_URL}/sent`)).json()).filter(row => row.token === bot.token && row.params.text?.includes('привезём новый букет'));
    return rows.length && rows;
  }, 20);
  await page.waitForTimeout(3000);
  check('ушёл Жанне', all?.length === 1 && all[0].params.text.startsWith('Жанна,') && String(all[0].params.chat_id) === '603', all);
  await shot(page, 'answered');
  mark('первый полезный ответ');
});

await step('назад к списку: видно, кому ещё не ответили', async () => {
  await page.locator('button:has(.i-lucide-chevron-left), a:has(.i-lucide-chevron-left)').filter({ visible: true }).first().click();
  await seen(MARAT.text).waitFor();
  await page.waitForTimeout(700);
  await shot(page, 'list-after');
});

await step('обрыв связи: ответ не теряется и уходит один раз', async () => {
  await open(MARAT);
  await page.route('**/conversations/*/messages', route => (route.request().method() === 'POST' ? route.abort() : route.continue()));
  await reply(page, LATE);
  await page.waitForTimeout(2500);
  await shot(page, 'offline-send');
  check('текст остался на экране', await seen(LATE).isVisible());
  await page.unroute('**/conversations/*/messages');
  const retry = page.getByText(/Повторить|повторить|ещё раз/).filter({ visible: true }).first();
  check('кнопка повтора видна словами', await retry.isVisible());
  const [button, field] = [await retry.boundingBox().catch(() => null), await page.locator('.reply-box').boundingBox()];
  check('она целиком над полем ответа', !!button && button.y + button.height <= field.y, [button, field]);
  if (await retry.isVisible()) await retry.click();
  const sent = await until(async () => { const rows = (await sentBy(bot.token)).filter(line => line?.includes('успеем до 18')); return rows.length && rows; }, 15);
  await page.waitForTimeout(2500);
  check('после повтора клиент получил один ответ', sent?.length === 1 && (await sentBy(bot.token)).filter(line => line?.includes('успеем до 18')).length === 1, sent);
  await shot(page, 'retried');
});

await step('файл без слов: после обрыва тоже можно повторить', async () => {
  await page.route('**/conversations/*/messages', route => (route.request().method() === 'POST' ? route.abort() : route.continue()));
  const picker = page.waitForEvent('filechooser');
  await page.locator('.reply-box .file-uploads').click();
  await (await picker).setFiles({ name: 'buket.png', mimeType: 'image/png', buffer: await page.screenshot() });
  await page.waitForTimeout(1500);
  await page.locator('.right-wrap button[type=submit]').click();
  const retry = page.getByRole('button', { name: 'Повторить' });
  await retry.waitFor();
  await shot(page, 'file-failed');
  await page.unroute('**/conversations/*/messages');
  await retry.click();
  const files = async () => (await (await fetch(`${TG_URL}/sent`)).json()).filter(row => row.token === bot.token && row.method !== 'sendMessage');
  await until(async () => (await files()).length, 15);
  await page.waitForTimeout(1500);
  check('файл ушёл один раз', (await files()).length === 1, (await files()).map(row => row.method));
  await shot(page, 'file-sent');
});

await step('пропал только ответ сервера: повтор не создаёт второй ответ клиенту', async () => {
  await open(ALIYA);
  const count = async () => (await sentBy(bot.token)).filter(line => line?.includes('стоят 9000')).length;
  await page.route('**/conversations/*/messages', async route => {
    if (route.request().method() !== 'POST') return route.continue();
    await route.fetch();
    return route.abort();
  });
  await reply(page, PRICE);
  await until(count, 15);
  await page.waitForTimeout(2500);
  await shot(page, 'lost-answer');
  await page.unroute('**/conversations/*/messages');
  const retry = page.getByRole('button', { name: 'Повторить' });
  if (await retry.isVisible()) await retry.click();
  await page.waitForTimeout(3500);
  await shot(page, 'lost-answer-done');
  check('клиенту ушёл один ответ', (await count()) === 1, await count());
  check('в диалоге один ответ', (await page.getByText('стоят 9000').filter({ visible: true }).count()) === 1);
  check('он не помечен как неотправленный', !(await page.getByText('Не удалось отправить').first().isVisible()));
});

await step('медленная загрузка: не сказано, что обращений нет', async () => {
  await page.route(/\/conversations(\/meta)?\?/, async route => { await new Promise(resolve => { setTimeout(resolve, 4000); }); await route.continue().catch(() => {}); });
  await cards();
  await page.waitForTimeout(2500);
  await shot(page, 'loading');
  console.log(`     текст: ${JSON.stringify((await page.locator('main').innerText()).slice(0, 300))}`);
  await seen(ALIYA.name).waitFor();
  await page.unroute(/\/conversations(\/meta)?\?/);
});

await step('список не загрузился: видно, что это сбой, а не пустота', async () => {
  await page.route(/\/conversations(\/meta)?\?/, route => route.abort());
  await cards();
  let requests = 0;
  page.on('request', request => { if (/\/conversations\?/.test(request.url())) requests += 1; });
  await page.waitForTimeout(4000);
  check('сбой не вызывает поток запросов', requests < 5, requests);
  await shot(page, 'list-error');
  const text = await page.locator('main').innerText();
  console.log(`     текст: ${JSON.stringify(text.slice(0, 300))}`);
  check('сбой не выдан за пустой список', /не удалось|не загруз|обнов|связ|интернет|повтор/i.test(text), text.slice(0, 300));
  await page.unroute(/\/conversations(\/meta)?\?/);
  const again = page.getByRole('button', { name: 'Повторить' });
  check('список можно загрузить снова кнопкой', await again.isVisible());
  if (await again.isVisible()) {
    await again.click();
    await seen(ALIYA.name).waitFor();
    await shot(page, 'list-back');
    check('после повтора сообщения о сбое нет', !(await seen('Не удалось загрузить').isVisible()));
  }
});
console.log(`     весь сценарий: ${seconds().toFixed(0)} с`);
await finish();
