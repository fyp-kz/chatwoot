// Три вымышленных заказа цветочного магазина руками двух операторов на телефоне: node orders.mjs <ширина> <папка снимков>
// Сначала сборка кабинета в public/vite и `node stand.mjs <папка public>`; перед каждым прогоном сервер запускать заново.
// Правило: у заказа ровно один ответственный, один следующий шаг и одно состояние. Ожидание клиента = открытый диалог + метка.
// Один диалог на заказ здесь задан сервером, а не доказан. Доступ к каналу сервер не проверяет: в жизни обоих надо добавить в канал.
import { chromium } from 'playwright-core';

const [WIDTH, OUT] = process.argv.slice(2);
const BASE = 'http://localhost:3198'; // только свой сервер, другой адрес задать нельзя
const STATES = ['ждём-одобрения', 'нужна-замена', 'согласовано', 'вопрос-клиента'];
let failures = 0;
const check = (name, passed, got) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}${passed ? '' : `: ${JSON.stringify(got)}`}`);
};
const state = async () => (await fetch(`${BASE}/__state`)).json();
const customer = async (id, text) => {
  const answer = await fetch(`${BASE}/__customer`, { method: 'POST', body: JSON.stringify({ id, text }) });
  if (!answer.ok) throw new Error(`сообщение клиента не принято: ${answer.status}`);
};
// Переписка заказа: кто, что сказал, какая версия фото (узнаём по размеру файла)
const photos = {};
const history = async code => (await state()).find(c => c.meta.sender.name.includes(code)).messages
  .map(m => `${m.private ? 'заметка' : m.message_type ? m.sender.name : 'клиент'}${m.attachments.map(a => `+${photos[a.file_size] || 'чужой файл'}`).join('')}: ${m.content}`);

// Чего не хватает заказу до правила. Пустой список = порядок.
const broken = async (code, want) => {
  const chat = (await state()).find(c => c.meta.sender.name.includes(code));
  const states = chat.labels.filter(l => STATES.includes(l));
  return [
    chat.meta.assignee?.name !== want.who && `отвечает ${chat.meta.assignee?.name}`,
    (states.length !== 1 || states[0] !== want.state) && `состояние ${states}`,
    chat.custom_attributes.next_step !== want.next && `шаг ${chat.custom_attributes.next_step}`,
    chat.status !== 'open' && `статус ${chat.status}`,
  ].filter(Boolean);
};
const order = async (code, title, want) => { const bad = await broken(code, want); check(`${code} ${title}: ${want.who} · ${want.state} · ${want.next}`, !bad.length, bad); };

const browser = await chromium.launch({ channel: 'chrome' });
const bouquet = async (version, color) => {
  const page = await browser.newPage({ viewport: { width: 480, height: 360 } });
  const flowers = [[240, 110], [180, 140], [300, 140], [210, 180], [270, 180]].map(([x, y]) => `<circle cx="${x}" cy="${y}" r="38" fill="${color}" stroke="#fff" stroke-width="5"/>`).join('');
  await page.setContent(`<body style="margin:0"><svg width="480" height="360"><rect width="480" height="360" fill="#eef4ee"/><path d="M175 190h130l-45 130h-40z" fill="#c9a27a"/>${flowers}<text x="16" y="46" font-size="34" font-family="Arial" font-weight="700" fill="#333">${version} · рисунок</text></svg>`);
  const buffer = await page.screenshot();
  await page.close();
  photos[buffer.length] = version;
  return { name: `${version}.png`, mimeType: 'image/png', buffer };
};

let shots = 0;
let covered = 0;
async function operator(id, name) {
  const context = await browser.newContext({ viewport: { width: Number(WIDTH), height: WIDTH === '320' ? 640 : 844 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2, colorScheme: 'light' });
  const outside = url => new URL(url).host !== 'localhost:3198';
  await context.route(outside, route => { check('запрос наружу', false, route.request().url()); return route.abort(); });
  await context.routeWebSocket(outside, socket => { check('сокет наружу', false, socket.url()); return socket.close(); });
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  page.on('pageerror', error => check(`ошибка JS у ${name}`, false, error.message));
  const settled = method => page.waitForResponse(r => r.request().method() === 'POST' && r.url().endsWith(method));
  const button = (text, exact = true) => page.getByRole('button', { name: text, exact });
  const section = async (title, inside) => { if (!(await inside.isVisible())) await button(title).tap(); await inside.waitFor(); };
  const labels = page.locator('.sidebar-labels-wrap');
  const me = {
    page,
    shot: async title => {
      await page.waitForTimeout(900);
      const wide = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      if (wide > 0) check(`${title}: помещается по ширине`, false, wide);
      await page.screenshot({ path: `${OUT}/${String((shots += 1)).padStart(2, '0')}-${title}.png` });
    },
    list: async (tab = 'Все') => {
      await page.goto(`${BASE}/app/accounts/1/dashboard?operator=${id}`);
      await page.locator('.conversations-list-wrap li').filter({ hasText: tab }).tap();
      await page.waitForTimeout(700);
      await page.getByText(/Это все диалоги|появятся здесь|пока нет диалогов/).first().waitFor(); // список загружен, а не ещё грузится и не упал
    },
    sees: async code => page.locator('.conversations-list').getByText(code).first().isVisible(),
    open: async code => { await page.locator('.conversations-list').getByText(code).first().tap(); await page.locator('.reply-box').waitFor(); await page.waitForTimeout(700);
      // оставленная открытой карточка закрывает на телефоне и следующий диалог
      if (await page.getByText('Контакт', { exact: true }).isVisible()) { covered += 1; await me.close(); }
    },
    reply: async (text, { photo, note } = {}) => {
      if (photo) {
        const picker = page.waitForEvent('filechooser');
        await page.locator('.reply-box .file-uploads').tap();
        await (await picker).setFiles(photo);
        await page.waitForTimeout(600);
      }
      if (note) await page.locator('.reply-box').getByText('Заметка', { exact: true }).tap();
      await page.locator('.ProseMirror').tap();
      await page.keyboard.type(text);
      const done = settled('/messages');
      await page.locator('.right-wrap button[type=submit]').tap();
      await done;
      if (note) await page.locator('.reply-box').getByText('Ответить', { exact: true }).tap();
    },
    // Карточка заказа: ответственный, одно состояние, следующий шаг
    set: async ({ who, state: next, step }) => {
      const title = page.getByText('Контакт', { exact: true });
      if (!(await title.isVisible())) await page.locator('button.\\!rounded-full').last().tap();
      await title.waitFor();
      if (who || next) await section('Кто отвечает и категории', button('Добавить категорию'));
      if (who) {
        const done = settled('assignments');
        if (who === name) await button('Отвечу я').tap();
        else {
          await button(/^(Не выбрано|Гульзар|Данияр)$/).first().tap();
          await page.getByRole('button', { name: who }).last().tap();
        }
        await done;
      }
      if (next) {
        for (const old of STATES.filter(s => s !== next)) {
          const chip = labels.locator('.label', { hasText: old }).locator('.label-close--button');
          if (await chip.count()) { const done = settled('/labels'); await chip.tap(); await done; }
        }
        await button('Добавить категорию').tap();
        const done = settled('/labels');
        await labels.getByRole('listitem').filter({ hasText: next }).getByRole('button').tap();
        await done;
        await page.keyboard.press('Escape');
      }
      if (step) {
        const value = page.locator('.is-editable p').first();
        await section('О диалоге', value);
        await value.tap();
        await page.locator('.is-editable').first().locator('button').last().tap();
        await page.locator('input[type=text].\\!h-8').fill(step);
        const done = settled('custom_attributes');
        await page.keyboard.press('Enter');
        await done;
        await page.getByText(step, { exact: true }).waitFor();
      }
    },
    close: async () => { await page.getByText('Контакт', { exact: true }).locator('xpath=..').getByRole('button').tap(); await page.waitForTimeout(500); },
  };
  return me;
}

const G = 'Гульзар';
const D = 'Данияр';
const gulzar = await operator(1, G);
const daniyar = await operator(2, D);
const [v1, v2] = [await bouquet('v1', '#d9466f'), await bouquet('v2', '#f0b429')];
if (Object.keys(photos).length !== 2) throw new Error('версии фото неразличимы');

console.log('— A01: хозяин смены и ожидание одобрения фото v1');
await gulzar.list();
await gulzar.shot('смена-три-заказа');
await gulzar.open('A01');
await gulzar.reply('Букет готов, это фото v1. Всё нравится?', { photo: v1 });
await gulzar.set({ who: G, state: 'ждём-одобрения', step: 'Гульзар: в 15:00 спросить про фото v1' });
await gulzar.shot('A01-карточка');
await gulzar.close();
await gulzar.shot('A01-фото-v1');
await order('A01', 'ждёт клиента', { who: G, state: 'ждём-одобрения', next: 'Гульзар: в 15:00 спросить про фото v1' });

console.log('— B02: замена v1 отклонена, согласована v2');
await gulzar.list();
await gulzar.open('B02');
await gulzar.reply('Пионов сегодня нет. Предлагаем замену v1, розы. Подойдёт?', { photo: v1 });
await gulzar.set({ who: G, state: 'ждём-одобрения', step: 'Гульзар: дождаться ответа по v1' });
await customer(2, 'Нет, розы не подходят. Хочу что-то жёлтое');
await gulzar.list();
await gulzar.open('B02');
await gulzar.set({ state: 'нужна-замена', step: 'Гульзар: собрать v2, жёлтый' });
await order('B02', 'v1 отклонена', { who: G, state: 'нужна-замена', next: 'Гульзар: собрать v2, жёлтый' });
await gulzar.close();
await gulzar.reply('Собрали v2, жёлтый. Подойдёт?', { photo: v2 });
await gulzar.set({ state: 'ждём-одобрения', step: 'Гульзар: дождаться ответа по v2' });
await order('B02', 'v2 ещё не согласована', { who: G, state: 'ждём-одобрения', next: 'Гульзар: дождаться ответа по v2' });
await customer(2, 'Да, v2 отлично, везите');
await gulzar.list();
await gulzar.open('B02');
await gulzar.set({ state: 'согласовано', step: 'Гульзар: отдать v2 курьеру к 17:30' });
await gulzar.shot('B02-карточка');
await gulzar.close();
await gulzar.shot('B02-v2-согласована');
await order('B02', 'согласована именно v2', { who: G, state: 'согласовано', next: 'Гульзар: отдать v2 курьеру к 17:30' });

console.log('— C03: передача смены и поздний ответ');
await gulzar.list();
await gulzar.open('C03');
await gulzar.reply('Корзину соберём утром. Какой текст написать на открытке?');
await gulzar.reply('Данияру: корзина оплачена, ждём только текст открытки', { note: true });
await gulzar.set({ who: D, state: 'вопрос-клиента', step: 'Данияр: узнать текст открытки до 20:00' });
await order('C03', 'смена передана', { who: D, state: 'вопрос-клиента', next: 'Данияр: узнать текст открытки до 20:00' });
await customer(3, 'Извините, что поздно. На открытке: «С юбилеем, мама!»');
await gulzar.list('Мои');
check('C03 не висит в «Мои» у сдавшей смену', !(await gulzar.sees('C03')));
await daniyar.list('Мои');
check('C03 в «Мои» у принявшего смену', await daniyar.sees('C03'));
check('чужих заказов у него в «Мои» нет', !(await daniyar.sees('A01')) && !(await daniyar.sees('B02')));
await daniyar.shot('C03-поздний-ответ-в-списке');
await daniyar.open('C03');
check('заметка передачи видна', await daniyar.page.getByText('ждём только текст открытки').isVisible());
await gulzar.list();
await gulzar.open('C03');
await gulzar.page.locator('.ProseMirror').tap();
await gulzar.page.keyboard.type('А');
check('второму оператору видно, что диалог не его', await gulzar.page.getByText('Диалог не закреплён за вами').isVisible());
await gulzar.shot('C03-защита-от-двойного-ответа');
await gulzar.page.keyboard.press('Backspace');
await daniyar.reply('Спасибо! Напишем: «С юбилеем, мама!» Привезём завтра к 10:00');
await daniyar.set({ state: 'согласовано', step: 'Данияр: собрать корзину завтра в 8:30' });
await daniyar.close();
await daniyar.shot('C03-закрыт-вопрос');
await order('C03', 'поздний ответ отработан', { who: D, state: 'согласовано', next: 'Данияр: собрать корзину завтра в 8:30' });

console.log('— итог смены');
await gulzar.list();
await gulzar.shot('итог-три-заказа');
const story = async (code, want) => { const got = (await history(code)).slice(1); check(`${code} переписка по порядку, без повторов`, JSON.stringify(got) === JSON.stringify(want), got); };
await story('A01', ['Гульзар+v1: Букет готов, это фото v1. Всё нравится?']);
await story('B02', ['Гульзар+v1: Пионов сегодня нет. Предлагаем замену v1, розы. Подойдёт?', 'клиент: Нет, розы не подходят. Хочу что-то жёлтое', 'Гульзар+v2: Собрали v2, жёлтый. Подойдёт?', 'клиент: Да, v2 отлично, везите']);
await story('C03', ['Гульзар: Корзину соберём утром. Какой текст написать на открытке?', 'заметка: Данияру: корзина оплачена, ждём только текст открытки', 'клиент: Извините, что поздно. На открытке: «С юбилеем, мама!»', 'Данияр: Спасибо! Напишем: «С юбилеем, мама!» Привезём завтра к 10:00']);
await order('A01', 'за смену не потерялся', { who: G, state: 'ждём-одобрения', next: 'Гульзар: в 15:00 спросить про фото v1' });

console.log('— проверка самой проверки');
await gulzar.open('A01');
await gulzar.page.locator('button.\\!rounded-full').last().tap();
await gulzar.page.getByRole('button', { name: 'Добавить категорию' }).tap();
const added = gulzar.page.waitForResponse(r => r.request().method() === 'POST' && r.url().endsWith('/labels'));
await gulzar.page.locator('.sidebar-labels-wrap').getByRole('listitem').filter({ hasText: 'согласовано' }).getByRole('button').tap();
await added;
const bad = await broken('A01', { who: G, state: 'ждём-одобрения', next: 'Гульзар: в 15:00 спросить про фото v1' });
check('забытая старая метка поймана как нарушение', bad.length === 1 && bad[0].includes('ждём-одобрения') && bad[0].includes('согласовано'), bad);

await browser.close();
console.log(`     наблюдение: открытая карточка закрыла следующий диалог ${covered} раз, это лишнее касание`);
console.log(failures ? `ПРОВАЛОВ: ${failures}` : 'ВСЁ ЗЕЛЁНОЕ');
process.exit(failures ? 1 : 0);
