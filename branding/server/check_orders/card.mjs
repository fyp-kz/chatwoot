// Открытая карточка клиента и смена диалога: node card.mjs <ширина> <папка снимков>. Ничего не закрывает за человека.
// Перед каждым прогоном stand.mjs запускать заново: он помнит настройки оператора. От 768 проверяется компьютер, меньше — телефон.
import { chromium } from 'playwright-core';

const [WIDTH, OUT] = process.argv.slice(2);
const BASE = 'http://localhost:3198'; // только свой сервер
const phone = Number(WIDTH) < 768;
let failures = 0;
const check = (name, passed, got) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}${passed ? '' : `: ${JSON.stringify(got)}`}`);
};

const browser = await chromium.launch({ channel: 'chrome' });
const size = { width: Number(WIDTH), height: { 320: 640, 390: 844 }[WIDTH] || 800 };
const context = await browser.newContext({ viewport: size, hasTouch: phone, isMobile: phone, deviceScaleFactor: phone ? 2 : 1, colorScheme: 'light' });
const outside = url => new URL(url).host !== 'localhost:3198';
await context.route(outside, route => { check('запрос наружу', false, route.request().url()); return route.abort(); });
await context.routeWebSocket(outside, socket => { check('сокет наружу', false, socket.url()); return socket.close(); });
const page = await context.newPage();
page.setDefaultTimeout(6000);
page.on('pageerror', error => check('ошибка JS', false, error.message));

const profile = async settings => (await (await fetch(`${BASE}/api/v1/profile`, { method: 'PUT', headers: { 'access-token': 'op1' }, body: JSON.stringify({ profile: { ui_settings: settings } }) })).json()).ui_settings;
const saved = async () => (await profile({})).is_contact_sidebar_open;
const sentMessages = async () => (await (await fetch(`${BASE}/__state`)).json()).flatMap(c => c.messages).filter(m => m.message_type === 1).length;
const press = locator => (phone ? locator.tap() : locator.click());
const url = (id = '') => `${BASE}/app/accounts/1/${id ? `conversations/${id}` : 'dashboard'}`;
const title = page.getByText('Контакт', { exact: true });
const person = page.locator('button.\\!rounded-full').first();
const list = page.locator('.conversations-list');
const dialog = page.locator('.conversation-details-wrap');
const panel = title.locator('xpath=ancestor::div[contains(@class,"max-w-sm")]');
const ready = async code => { await page.locator('.reply-box').waitFor(); await dialog.getByText(code).first().waitFor(); await page.waitForTimeout(900); }; // имя именно в шапке открытого диалога, не в списке
const go = async (id, code) => { await page.goto(url(id)); if (id) await ready(code); else await list.getByText('B02').first().waitFor(); };
const choose = async code => { await press(list.getByText(code).first()); await ready(code); };
const openCard = async () => { await press(person); await title.waitFor(); await page.waitForTimeout(500); };
const closeCard = async () => { await press(title.locator('xpath=..').getByRole('button')); await title.waitFor({ state: 'hidden' }); };
const shot = name => page.screenshot({ path: `${OUT}/${name}.png` });

// Что реально лежит под пальцем в середине поля ответа и на «Назад», и куда попадает набранный текст.
const composer = async text => {
  const seen = await page.evaluate(() => {
    const top = selector => {
      const el = document.querySelector(selector);
      const { x, y, width, height } = el.getBoundingClientRect();
      const [cx, cy] = [x + width / 2, y + height / 2];
      return { x: cx, y: cy, free: el.contains(document.elementFromPoint(cx, cy)) };
    };
    return { field: top('.ProseMirror'), send: top('.right-wrap button[type=submit]'), focus: !!document.activeElement.closest('.ProseMirror') };
  });
  const tap = async () => (phone ? page.touchscreen.tap(seen.field.x, seen.field.y) : page.mouse.click(seen.field.x, seen.field.y));
  await page.evaluate(() => document.activeElement.blur());
  await tap();
  await page.waitForTimeout(400);
  const focused = await page.evaluate(() => !!document.activeElement.closest('.ProseMirror'));
  if (focused) await page.keyboard.type(text);
  const typed = (await page.locator('.ProseMirror').innerText()).includes(text);
  return { 'карточка на экране': await title.isVisible(), 'поле ответа открыто': seen.field.free, 'отправка открыта': seen.send.free, 'касание даёт фокус': focused, 'текст набран': typed, 'фокус сразу после перехода': seen.focus };
};
const usable = r => r['поле ответа открыто'] && r['отправка открыта'] && r['касание даёт фокус'] && r['текст набран'];

if (phone) {
  console.log('— смена диалога: A01 с открытой карточкой, системное «назад», B02');
  await go();
  await choose('A01');
  await openCard();
  await shot('1-A01-карточка');
  check('карточка A01 открыта намеренно и видна', await title.isVisible());
  await page.goBack();
  await list.getByText('B02').first().waitFor();
  await page.waitForTimeout(500);
  await choose('B02');
  await shot('2-B02-сразу-после-перехода');
  let r = await composer('черновик B02');
  check('B02 открыт, поле ответа доступно с первого касания', !r['карточка на экране'] && usable(r), r);

  console.log('— прямой переход: ссылка или уведомление на B02');
  await go(1, 'A01');
  if (!(await title.isVisible())) await openCard();
  await go(2, 'B02');
  r = await composer('ссылка B02');
  check('B02 по ссылке не закрыт карточкой', !r['карточка на экране'] && usable(r), r);

  console.log('— карточка оставлена открытой на компьютере, оператор взял телефон');
  await profile({ is_contact_sidebar_open: true });
  await go(2, 'B02');
  r = await composer('после компьютера');
  check('B02 на телефоне не закрыт карточкой', !r['карточка на экране'] && usable(r), r);
  if (await title.isVisible()) await closeCard();
  await profile({ is_contact_sidebar_open: true });
  await go(2, 'B02');
  if (await title.isVisible()) await closeCard();
  await openCard();
  await closeCard();
  check('действия на телефоне не закрыли карточку на компьютере', (await saved()) === true, await saved());

  console.log('— намеренное открытие и повторное открытие');
  await openCard();
  check('карточка B02 открылась по кнопке и показывает B02', await title.isVisible() && (await panel.innerText()).includes('B02'));
  await page.waitForTimeout(1500);
  check('сама не закрылась', await title.isVisible());
  await closeCard();
  await openCard();
  check('повторно открылась', await title.isVisible());
  await closeCard();
  r = await composer('после карточки');
  check('после закрытия поле ответа работает', usable(r), r);

  console.log('— переходы внутри приложения без перезагрузки');
  const inApp = async (id, code) => { await page.evaluate(to => document.querySelector('#app').__vue_app__.config.globalProperties.$router.push(to), `/app/accounts/1/conversations/${id}`); await ready(code); };
  await go();
  await choose('A01');
  if (!(await title.isVisible())) await openCard();
  await inApp(2, 'B02');
  r = await composer('сразу B02');
  check('A01 → B02 напрямую: B02 не закрыт карточкой', !r['карточка на экране'] && usable(r), r);
  await inApp(1, 'A01');
  check('вернулся в A01: диалог не закрыт карточкой', !(await title.isVisible()), 'карточка на экране');
  await go();
  await choose('B02');
  if (!(await title.isVisible())) await openCard();
  await page.goBack();
  await list.getByText('B02').first().waitFor();
  await page.waitForTimeout(500);
  await choose('B02');
  check('назад и снова тот же B02: диалог не закрыт карточкой', !(await title.isVisible()), 'карточка на экране');

  await profile({ is_copilot_panel_open: true });
  await go(2, 'B02');
  if (!(await title.isVisible())) await openCard();
  check('признак открытого помощника снят (самой панели в этой сборке нет, на экране не проверено)', (await profile({})).is_copilot_panel_open === false);
  await closeCard();

  console.log('— экран уведомлений');
  await profile({ is_contact_sidebar_open: true });
  await page.goto(`${BASE}/app/accounts/1/inbox-view/conversation/2`);
  await ready('B02');
  r = await composer('уведомление B02');
  check('B02 из уведомлений не закрыт карточкой', !r['карточка на экране'] && usable(r), r);
} else {
  console.log('— компьютер: карточка остаётся открытой при смене диалога');
  await go();
  await choose('A01');
  if (!(await title.isVisible())) await openCard();
  await choose('B02');
  check('карточка осталась и показывает B02', await title.isVisible() && (await panel.innerText()).includes('B02'));
  await shot('1-B02-карточка-осталась');
  let r = await composer('компьютер B02');
  check('поле ответа работает рядом с карточкой', r['карточка на экране'] && usable(r), r);
  check('выбор сохранён', (await saved()) === true, await saved());
  await go(1, 'A01');
  check('после перезагрузки карточка открыта', await title.isVisible());
  await closeCard();
  check('закрытие сохранено', (await saved()) === false, await saved());
  await choose('B02');
  check('закрытая остаётся закрытой', !(await title.isVisible()));
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press('Alt+KeyO');
  await title.waitFor();
  await page.keyboard.press('Alt+KeyO');
  await title.waitFor({ state: 'hidden' });
  check('Alt+O открывает и закрывает', true);
  await openCard();
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForTimeout(700);
  r = await composer('узкое окно');
  check('узкое окно: диалог не закрыт', usable(r), r);
  await page.setViewportSize(size);
  await page.waitForTimeout(700);
  check('широкое окно: карточка вернулась', await title.isVisible());
}
check('ничего не отправлено', (await sentMessages()) === 0);
await browser.close();
console.log(failures ? `ПРОВАЛОВ: ${failures}` : 'ВСЁ ЗЕЛЁНОЕ');
process.exit(failures ? 1 : 0);
