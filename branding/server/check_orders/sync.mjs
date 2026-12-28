// Список диалогов и неушедшие ответы при сбоях: node sync.mjs <ширина> <папка снимков>. Сервер stand.mjs запускать заново перед каждым прогоном.
// Сбои и живые события подменяются в браузере: это НЕ настоящий сервер и не настоящий сокет.
import { chromium } from 'playwright-core';

const [WIDTH, OUT] = process.argv.slice(2);
const BASE = 'http://localhost:3198'; // только свой сервер
const phone = Number(WIDTH) < 768;
let failures = 0;
const check = (name, passed, got) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}${passed ? '' : `: ${JSON.stringify(got)}`}`);
};
const state = async () => (await fetch(`${BASE}/__state`)).json();
const replies = async id => (await state())[id - 1].messages.filter(m => m.message_type === 1).map(m => m.content);

const browser = await chromium.launch({ channel: 'chrome' });
const context = await browser.newContext({ viewport: { width: Number(WIDTH), height: { 320: 640, 390: 844 }[WIDTH] || 800 }, hasTouch: phone, isMobile: phone, deviceScaleFactor: phone ? 2 : 1, colorScheme: 'light' });
await context.route(url => new URL(url).host !== 'localhost:3198', route => { check('запрос наружу', false, route.request().url()); return route.abort(); });
const page = await context.newPage();
page.setDefaultTimeout(8000);
page.on('pageerror', error => check('ошибка JS', false, error.message));
// Живой канал ActionCable: __cable.up включает связь, __cable.push присылает событие.
await page.addInitScript(() => {
  const cable = { up: true, sockets: new Set(), push: (event, data) => cable.sockets.forEach(s => s.say({ identifier: s.identifier, message: { event, data } })), drop: () => { cable.up = false; [...cable.sockets].forEach(s => s.close()); } };
  window.__cable = cable;
  window.WebSocket = class {
    constructor() {
      this.readyState = 0;
      this.protocol = 'actioncable-v1-json';
      setTimeout(() => {
        if (!cable.up) { this.close(); return; }
        this.readyState = 1;
        cable.sockets.add(this);
        this.onopen?.({});
        this.say({ type: 'welcome' });
        this.timer = setInterval(() => this.say({ type: 'ping', message: Date.now() }), 1500);
      }, 20);
    }
    say(data) { this.onmessage?.({ data: JSON.stringify(data) }); }
    send(raw) { const { command, identifier } = JSON.parse(raw); if (command === 'subscribe') { this.identifier = identifier; this.say({ type: 'confirm_subscription', identifier }); } }
    close() { if (this.readyState === 3) return; this.readyState = 3; clearInterval(this.timer); cable.sockets.delete(this); this.onclose?.({}); }
  };
  Object.assign(window.WebSocket, { CONNECTING: 0, OPEN: 1, CLOSING: 2, CLOSED: 3 });
});

const press = locator => (phone ? locator.tap() : locator.click());
const list = page.locator('.conversations-list-wrap');
const dialog = page.locator('.conversation-details-wrap');
const error = list.getByText('Не удалось загрузить диалоги. Попробуйте ещё раз.');
const again = list.getByRole('button', { name: 'Повторить', exact: true });
const push = to => page.evaluate(path => document.querySelector('#app').__vue_app__.config.globalProperties.$router.push(path), `/app/accounts/1/${to}`);
const shot = name => page.screenshot({ path: `${OUT}/${name}.png` });
const rows = async () => (await list.locator('h4').allInnerTexts()).map(t => t.trim());

// Папка «Срочные» и её запрос; answers — что ответит сервер по очереди.
let answers = [];
let broken = false; // папка не отвечает, пока не разрешим
const queries = [];
await context.route('**/api/v1/accounts/1/custom_filters*', route => route.fulfill({ json: [{ id: 1, name: 'Срочные', filter_type: 'conversation', query: { payload: [{ attribute_key: 'status', filter_operator: 'equal_to', values: ['open'], query_operator: null }] } }] }));
await context.route('**/conversations/filter*', async route => {
  queries.push(new URL(route.request().url()).search + route.request().postData());
  const { status = 200, wait = 0, chats = [] } = broken ? { status: 500 } : answers.shift() || {};
  await new Promise(done => { setTimeout(done, wait); });
  await route.fulfill({ status, json: status === 200 ? { meta: { mine_count: 0, unassigned_count: chats.length, all_count: chats.length }, payload: chats } : { error: 'сбой' } });
});
const foreign = async () => { const [first] = await state(); return { ...first, id: 99, uuid: 'u99', meta: { ...first.meta, sender: { ...first.meta.sender, id: 99, name: 'Чужая · X99' } } }; };

console.log('— папка: сбой и «Повторить»');
broken = true;
await page.goto(`${BASE}/app/accounts/1/custom_view/1`);
await page.waitForTimeout(2500);
check('сбой папки виден словами и с кнопкой', (await error.isVisible()) && (await again.isVisible()), { ошибка: await error.isVisible(), кнопка: await again.isVisible(), пусто: await page.getByText('Здесь пока нет диалогов').isVisible() });
const asked = queries.length;
await page.waitForTimeout(2000);
check('после сбоя запросы не идут сами', queries.length === asked, [asked, queries.length]);
console.log(`     при открытии папки по ссылке запросов: ${asked}`);
await shot('1-сбой-папки');
broken = false;
answers = [{ chats: (await state()).slice(0, 2) }];
if (await again.isVisible()) await press(again);
await page.waitForTimeout(1500);
check('«Повторить» шлёт тот же запрос', queries.length > asked && queries[asked] === queries[0], queries);
check('после повтора видны строки папки, ошибки нет', !(await error.isVisible()) && (await rows()).join().includes('A01'), await rows());

console.log('— старый запрос пришёл позже нового');
answers = [{ wait: 1800, chats: [await foreign()] }];
await page.goto(`${BASE}/app/accounts/1/dashboard`);
await list.getByText('C03').first().waitFor();
await push('custom_view/1');
await page.waitForTimeout(500);
await push('dashboard');
await page.waitForTimeout(500);
await press(list.locator('li').filter({ hasText: 'Все' }));
await page.waitForTimeout(2500);
let got = await rows();
check('строки старой папки не попали в общий список', got.length === 3 && !got.join().includes('X99'), got);
answers = [{ wait: 1800, status: 500 }];
await push('custom_view/1');
await page.waitForTimeout(500);
await push('dashboard');
await page.waitForTimeout(3000);
got = await rows();
check('опоздавший сбой папки не закрыл список ошибкой', got.length === 3 && !(await error.isVisible()), { got, ошибка: await error.isVisible() });

console.log('— ответ без сети, переход в другой диалог, связь вернулась');
const composer = page.locator('.ProseMirror');
const write = async text => { await press(composer); await page.keyboard.type(text); await press(page.locator('.right-wrap button[type=submit]')); };
const bubbles = async text => dialog.locator('.message-bubble-container, [id^=message]').filter({ hasText: text }).count();
await push('conversations/1');
await dialog.getByText('A01').first().waitFor();
await page.waitForTimeout(800);
await page.evaluate(() => window.__cable.drop());
await context.setOffline(true);
await write('Ответ без сети');
await dialog.getByRole('button', { name: /Повторить/ }).waitFor();
check('неушедший ответ помечен, есть «Повторить»', (await bubbles('Ответ без сети')) === 1, await bubbles('Ответ без сети'));
await shot('2-ответ-без-сети');
await push('conversations/2');
await dialog.getByText('B02').first().waitFor();
await context.setOffline(false);
const refreshed = page.waitForRequest(r => r.url().includes('updated_within='), { timeout: 15000 }).then(() => true, () => false);
await page.evaluate(() => { window.__cable.up = true; });
check('после возврата связи кабинет сам обновил список', await refreshed);
await page.waitForTimeout(1500);
await push('conversations/1');
await dialog.getByText('A01').first().waitFor();
await page.waitForTimeout(1200);
check('неушедший ответ на месте, один', (await bubbles('Ответ без сети')) === 1, await bubbles('Ответ без сети'));
await shot('3-после-возврата-связи');
const retry = dialog.getByRole('button', { name: /Повторить/ });
const asking = page.waitForRequest(q => /conversations\/1\/messages\?.*after=/.test(q.url()), { timeout: 15000 }).then(q => new URL(q.url()).searchParams.get('after'), () => 'запроса не было');
await page.evaluate(() => window.__cable.drop());
await page.waitForTimeout(300);
await page.evaluate(() => { window.__cable.up = true; });
const after = await asking;
check('после второго обрыва новые сообщения просят от настоящего сообщения', /^\d+$/.test(after), after);
if (await retry.isVisible()) { await press(retry); await page.waitForTimeout(1200); }
check('«Повторить» отправил ровно один раз', (await replies(1)).join() === 'Ответ без сети' && (await bubbles('Ответ без сети')) === 1 && !(await retry.isVisible()), { сервер: await replies(1), экран: await bubbles('Ответ без сети') });

console.log('— событие по живому каналу обогнало ответ сервера');
const overtake = async (text, status, finish) => {
  await context.route('**/conversations/1/messages', async route => {
    if (route.request().method() !== 'POST') return route.fallback();
    const response = await route.fetch();
    const message = await response.json();
    await page.evaluate(([m, s]) => window.__cable.push('message.created', { ...m, account_id: 1, status: s, conversation: { last_activity_at: m.created_at, unread_count: 0 }, content_attributes: { ...m.content_attributes, ...(s === 'failed' ? { external_error: 'заблокировал бота' } : {}) } }), [message, status]);
    await page.waitForTimeout(300);
    return finish === 'обрыв' ? route.abort() : route.fulfill({ json: { ...message, status: finish } });
  }, { times: 1 });
  await write(text);
  await page.waitForTimeout(1500);
  const own = dialog.locator('.message-bubble-container, [id^=message]').filter({ hasText: text });
  return { пузырей: await own.count(), сбой: (await own.getByRole('button', { name: /Повторить/ }).count()) === 1 };
};
let r = await overtake('Дошло, ответ потерян', 'sent', 'обрыв');
check('дошло, но ответ сервера потерян: одно сообщение, не сбой', r.пузырей === 1 && !r.сбой, r);
r = await overtake('Раннее отправлено', 'sent', 'failed');
check('прямой отказ сервера важнее раннего «отправлено»', r.пузырей === 1 && r.сбой, r);
await push('conversations/2');
await page.waitForTimeout(800);
await push('conversations/1');
await page.waitForTimeout(1200);
check('после перехода туда и обратно дублей нет', (await bubbles('Дошло, ответ потерян')) === 1 && (await bubbles('Раннее отправлено')) === 1);
await shot('4-итог-диалога');

await browser.close();
console.log(failures ? `ПРОВАЛОВ: ${failures}` : 'ВСЁ ЗЕЛЁНОЕ');
process.exit(failures ? 1 : 0);
