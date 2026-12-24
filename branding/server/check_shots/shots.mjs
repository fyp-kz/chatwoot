// Снимки настоящего кабинета с выдуманными людьми и магазином, 390 и 1280 px, плотность 2.
// Клиенты пишут через входящий адрес Telegram и через чат на сайте, сотрудники отвечают через API кабинета,
// ответ в нерабочее время отправляет сам кабинет. Запуск: .github/workflows/jeli-shots.yml.
import { execFileSync } from 'node:child_process';
import { appendFileSync, mkdirSync } from 'node:fs';
import { chromium } from 'playwright';

const { FRONTEND_URL, TG_URL, STAND_PASSWORD, OUT } = process.env;
const bot = '777000555:shots';
let failures = 0;
const check = (name, passed) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}`);
};
const rails = code =>
  execFileSync('docker', ['compose', 'exec', '-T', 'rails', 'bundle', 'exec', 'rails', 'runner', '-'], { input: code })
    .toString().match(/^=> (.*)$/m)?.[1];
const until = async fn => {
  for (let i = 0; i < 80; i += 1) {
    const value = await fn();
    if (value) return value;
    await new Promise(resolve => { setTimeout(resolve, 500); });
  }
  throw new Error(`не дождались: ${fn}`);
};
const send = async (method, path, body, headers = {}) => {
  const response = await fetch(FRONTEND_URL + path, {
    method, headers: { 'Content-Type': 'application/json', ...headers }, body: body && JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) throw new Error(`${method} ${path.split('?')[0]} → ${response.status}`);
  try { return JSON.parse(text); } catch { return null; }
};

// Пояс, в котором сейчас нужный час: и для часов работы канала, и для браузера.
const zone = hour => {
  let shift = hour - new Date().getUTCHours();
  if (shift > 12) shift -= 24;
  if (shift < -11) shift += 24;
  return shift === 0 ? 'Etc/GMT' : `Etc/GMT${shift > 0 ? '-' : '+'}${Math.abs(shift)}`;
};

// ---- Кабинет: магазин, владелец и два сотрудника
const tokens = JSON.parse(rails(`
{ 'LOGO_THUMBNAIL' => '/brand-assets/jeli-logo-thumbnail.png', 'LOGO' => '/brand-assets/jeli-logo.png',
  'LOGO_DARK' => '/brand-assets/jeli-logo-dark.png', 'BRAND_NAME' => 'Jeli.kz', 'INSTALLATION_NAME' => 'Jeli.kz' }.each do |name, value|
  InstallationConfig.find_by!(name: name).update!(value: value)
end
GlobalConfig.clear_cache
account = Account.first
account.update!(name: 'Магазин «Пример»', locale: 'ru')
owner = User.find_by!(email: 'owner@jeli.test')
owner.update!(name: 'Дана')
users = [owner] + { 'Айгуль' => 'aigul@example.com', 'Ерлан' => 'erlan@example.com' }.map do |name, email|
  user = User.new(name: name, email: email, password: ENV.fetch('STAND_PASSWORD'))
  user.skip_confirmation!
  user.save!
  AccountUser.create!(account: account, user: user, role: :agent)
  user
end
puts "=> #{users.to_h { |user| [user.name, { id: user.id, token: user.access_token.token }] }.to_json}"
`));
const api = (who, method, path, body) => send(method, `/api/v1/accounts/1${path}`, body, { 'Api-Access-Token': tokens[who].token });

const site = (await api('Дана', 'GET', '/inboxes')).payload[0];
const telegram = await api('Дана', 'POST', '/inboxes', { name: 'Telegram', channel: { type: 'telegram', bot_token: bot } });
await api('Дана', 'PATCH', `/inboxes/${site.id}`, { name: 'Чат на сайте', enable_email_collect: false, enable_auto_assignment: false });
await api('Дана', 'PATCH', `/inboxes/${telegram.id}`, { enable_auto_assignment: false });
for (const inbox of [site, telegram]) {
  await api('Дана', 'POST', '/inbox_members', { inbox_id: inbox.id, user_ids: Object.values(tokens).map(user => user.id) });
}

// ---- Клиенты
let update = 1000;
const people = {};
const fromTelegram = async (name, text) => {
  people[name] ??= { id: 5000 + Object.keys(people).length };
  const [first_name, last_name] = name.split(' ');
  const user = { id: people[name].id, first_name, last_name };
  update += 1;
  await send('POST', `/webhooks/telegram/${bot}`, {
    update_id: update,
    message: { message_id: update, date: Math.floor(Date.now() / 1000), text,
               from: { ...user, is_bot: false, language_code: 'ru' }, chat: { ...user, type: 'private' } },
  });
};
const fromSite = async (name, text) => {
  const query = `?website_token=${site.website_token}`;
  if (!people[name]) {
    const config = await send('POST', `/api/v1/widget/config${query}`, {});
    people[name] = { token: config.website_channel_config.auth_token };
    await send('PATCH', `/api/v1/widget/contact${query}`, { name }, { 'X-Auth-Token': people[name].token });
  }
  await send('POST', `/api/v1/widget/messages${query}`,
    { message: { content: text, timestamp: new Date().toString(), referer_url: 'https://example.com/' } },
    { 'X-Auth-Token': people[name].token });
};
const conversation = async (name, text) => {
  const found = await until(() => rails(`
    message = Message.incoming.find_by(content: ${JSON.stringify(text)})
    puts "=> #{message.conversation.display_id}" if message
  `));
  console.log(`     ${name}: диалог ${found}`);
  return Number(found);
};
const reply = (who, id, content, isPrivate = false) =>
  api(who, 'POST', `/conversations/${id}/messages`, { content, private: isPrivate });
const seen = (who, id) => api(who, 'POST', `/conversations/${id}/update_last_seen`);
const assign = (who, id, to) => api(who, 'POST', `/conversations/${id}/assignments`, { assignee_id: tokens[to].id });

const ids = {};
const start = async (channel, name, text) => {
  await channel(name, text);
  ids[name] = await conversation(name, text);
};
await start(fromTelegram, 'Жанар Б.', 'Сәлеметсіз бе! Тапсырысымды бүгін алып кетуге бола ма?');
await reply('Айгуль', ids['Жанар Б.'], 'Сәлеметсіз бе! Иә, дайын. Бүгін 20:00-ге дейін күтеміз.');
await seen('Айгуль', ids['Жанар Б.']);
await start(fromTelegram, 'Мадина К.', 'Здравствуйте! Есть бежевое пальто, 46 размер?');
const team = ids['Мадина К.'];
await assign('Дана', team, 'Айгуль');
await until(() => rails(`puts "=> ok" if Account.first.conversations.find_by!(display_id: ${team}).messages.activity.exists?`));
await reply('Дана', team, 'Осталось одно, отложила до вечера. Скидку уже давали, больше не обещаем.', true);
await reply('Айгуль', team, 'Здравствуйте, Мадина! Есть одно, отложили для вас до вечера. Приедете или оформить доставку?');
await seen('Айгуль', team);
await fromTelegram('Мадина К.', 'Доставку, пожалуйста. Сколько по Алматы?');
await conversation('Мадина К.', 'Доставку, пожалуйста. Сколько по Алматы?');
await start(fromSite, 'Тимур А.', 'Добрый день! Сколько идёт доставка в Караганду?');
await assign('Дана', ids['Тимур А.'], 'Ерлан');
await start(fromSite, 'Данияр Т.', 'Здравствуйте, можно оплатить при получении?');
await fromSite('Данияр Т.', 'И есть ли примерка?');
await conversation('Данияр Т.', 'И есть ли примерка?');
await start(fromTelegram, 'Айгерім С.', 'Сәлеметсіз бе! Осы көйлектің 44 өлшемі бар ма?');

// Диалоги созданы подряд за секунды: раздвигаем их по времени, текст и порядок не трогаем.
const spread = (minutes, extra = 0) => rails(`
${JSON.stringify(Object.entries(minutes))}.each do |id, ago|
  chat = Account.first.conversations.find_by!(display_id: id)
  shift = ago.minutes + ${extra}.minutes
  chat.messages.reorder(:id).to_a.reverse.each_with_index { |row, i| row.update_columns(created_at: row.created_at - shift - (i * 2).minutes) }
  times = chat.messages.reorder(:id).pluck(:created_at)
  chat.update_columns(created_at: times.first, last_activity_at: times.last, waiting_since: chat.waiting_since && times.last)
  # Прочитано до последнего сообщения клиента: иначе после сдвига оно выглядело бы прочитанным.
  chat.update_columns(agent_last_seen_at: times.last - 1.second) if chat.agent_last_seen_at && chat.messages.reorder(:id).last.incoming?
end
puts '=> ok'
`);
const ago = { [ids['Айгерім С.']]: 3, [ids['Данияр Т.']]: 9, [ids['Тимур А.']]: 17, [team]: 26, [ids['Жанар Б.']]: 48 };
spread(ago);

// ---- Браузер
const browser = await chromium.launch();
// Кабинет пишет время по-английски («5m», «Dec 25, 2:10 PM»): в чистом варианте эти подписи скрыты, остальное как есть.
const clean = '.conversation .text-xxs.ml-auto { visibility: hidden !important } time, div:has(> .inline:only-child > time) { display: none !important }';
const widths = { 390: 844, 1280: 800 };
let session; // один вход на все снимки: кабинет ограничивает частые входы
const open = async (width, timezoneId, now) => {
  const context = await browser.newContext({
    viewport: { width, height: widths[width] }, deviceScaleFactor: 2, hasTouch: width === 390, locale: 'ru-RU', timezoneId, reducedMotion: 'reduce', storageState: session,
  });
  context.setDefaultTimeout(20000);
  const page = await context.newPage();
  if (!session) {
    await page.goto(`${FRONTEND_URL}/app/login`);
    await page.fill('input[name=email_address]', 'owner@jeli.test');
    await page.fill('input[name=password]', STAND_PASSWORD);
    await page.click('[data-testid=submit_button]');
    await page.waitForURL(/\/app\/accounts\/\d+/);
    session = await context.storageState();
  }
  if (now) await page.clock.setFixedTime(now);
  return page;
};
const shot = async (page, name) => {
  await page.mouse.move(0, 0);
  await page.waitForTimeout(1500);
  const text = await page.evaluate(() => document.body.innerText);
  appendFileSync(`${OUT}/texts.md`, `\n## ${name}\n${text}\n`);
  mkdirSync(`${OUT}/as-is`, { recursive: true });
  await page.screenshot({ path: `${OUT}/as-is/${name}.png` });
  const style = await page.addStyleTag({ content: clean });
  await page.screenshot({ path: `${OUT}/${name}.png` });
  await style.evaluate(element => element.remove());
  check(`снимок ${name}`, !/chatwoot|captain/i.test(text));
};
const list = async page => {
  await page.goto(`${FRONTEND_URL}/app/accounts/1/dashboard`);
  await page.locator('a, button').filter({ hasText: /^\s*Все\s*\d*\s*$/ }).first().click();
  await page.locator('.conversation').nth(3).waitFor();
};
const chat = async (page, name) => {
  if (page.viewportSize().width > 390) {
    await list(page);
    await page.locator('.conversation').filter({ hasText: name }).first().click();
  } else await page.goto(`${FRONTEND_URL}/app/accounts/1/conversations/${ids[name]}`);
  await page.locator('.ProseMirror').first().waitFor();
};
const panel = shown => send('PUT', '/api/v1/profile',
  { profile: { ui_settings: { is_contact_sidebar_open: shown, is_conv_actions_open: true, conversation_display_type: 'condensed' } } },
  { 'Api-Access-Token': tokens['Дана'].token });
const scene = async (name, fn) => {
  try { await fn(); } catch (error) { check(`${name}: ${error.message.split('\n')[0]}`, false); }
};

await panel(false);
for (const width of [390, 1280]) {
  await scene(`лента ${width}`, async () => {
    const page = await open(width, zone(14));
    await list(page);
    await shot(page, `inbox-list-${width}`);
    if (width === 1280) {
      await chat(page, 'Жанар Б.');
      await shot(page, `inbox-${width}`);
    }
    await page.context().close();
  });
}
await seen('Дана', team);
for (const width of [390, 1280]) {
  await scene(`команда ${width}`, async () => {
    const page = await open(width, zone(14));
    await chat(page, 'Мадина К.');
    await shot(page, `team-${width}`);
    await panel(true);
    await page.reload();
    await page.getByText('Действия в беседе').first().waitFor();
    await shot(page, `team-panel-${width}`);
    await panel(false);
    await page.context().close();
  });
}

// ---- До закрытия команда ответила всем дневным клиентам
for (const [who, name, text] of [
  ['Айгуль', 'Мадина К.', 'По Алматы 1 500 ₸, привезём сегодня до 20:00.'],
  ['Ерлан', 'Тимур А.', 'Здравствуйте! До Караганды 2–3 дня.'],
  ['Айгуль', 'Данияр Т.', 'Здравствуйте! Да, примерка и оплата при получении есть.'],
  ['Айгуль', 'Айгерім С.', 'Сәлеметсіз бе! Иә, 44 өлшем бар. Суретін жіберейін бе?'],
]) {
  await reply(who, ids[name], text);
  await seen(who, ids[name]);
}

// ---- Ночь: владелец включает часы работы и свой текст, потом приходят настоящие входящие
const night = zone(23);
const closed = 'Здравствуйте! Сейчас мы закрыты, работаем с 9:00 до 21:00. Напишите, что вам нужно: ответим утром.\n\nСәлеметсіз бе! Қазір жабықпыз, сағат 9:00-ден 21:00-ге дейін жұмыс істейміз. Не керегін жазыңыз, таңертең жауап береміз.';
for (const inbox of [site, telegram]) {
  await api('Дана', 'PATCH', `/inboxes/${inbox.id}`, {
    working_hours_enabled: true, out_of_office_message: closed, timezone: night,
    working_hours: [0, 1, 2, 3, 4, 5, 6].map(day_of_week => ({
      day_of_week, closed_all_day: false, open_all_day: false, open_hour: 9, open_minutes: 0, close_hour: 21, close_minutes: 0,
    })),
  });
}
spread(ago, 9 * 60 + 20);
check('до сообщения клиента автоответов нет', rails('puts "=> #{Message.template.count}"') === '0');
await start(fromTelegram, 'Динара М.', 'Здравствуйте! Есть зимняя куртка на мальчика, рост 128?');
await start(fromSite, 'Нұрлан Е.', 'Сәлеметсіз бе! Ертең таңертең алып кетуге бола ма?');
for (const name of ['Динара М.', 'Нұрлан Е.']) {
  const facts = JSON.parse(await until(() => rails(`
    chat = Account.first.conversations.find_by!(display_id: ${ids[name]})
    question, answer = chat.messages.where(message_type: %i[incoming template]).reorder(:id).to_a
    puts "=> #{{ type: answer.message_type, sender: answer.sender, same: answer.content == chat.inbox.out_of_office_message,
      seconds: (answer.created_at - question.created_at).round(2), status: answer.status, waiting: chat.unread_messages.incoming.count, open: chat.open?,
      channel: chat.inbox.name }.to_json}" if answer
  `)));
  console.log(`     ${name}: ${JSON.stringify(facts)}`);
  check(`${name}: ответил сам кабинет текстом владельца, диалог открыт и не прочитан`,
    facts.type === 'template' && facts.sender === null && facts.same && facts.waiting === 1 && facts.open);
}
const delivered = await until(async () => (await (await fetch(`${TG_URL}/sent`)).json())
  .find(row => String(row.params.chat_id) === String(people['Динара М.'].id)));
check('автоответ ушёл клиенту через бота Telegram', delivered.params.text.includes('Сейчас мы закрыты'));

for (const width of [390, 1280]) {
  await scene(`ночь ${width}`, async () => {
    // Утро: те же данные, часы браузера переведены на 9:05.
    const morning = new Date();
    morning.setUTCMinutes(morning.getUTCMinutes() + 9 * 60 + 65 - morning.getUTCMinutes());
    let page = await open(width, night, morning);
    await list(page);
    await shot(page, `after-hours-morning-${width}`);
    await page.context().close();
    page = await open(width, night);
    await chat(page, 'Динара М.');
    await shot(page, `after-hours-${width}`);
    // Прочитано при открытии: возвращаем непрочитанное для следующей ширины.
    await api('Дана', 'POST', `/conversations/${ids['Динара М.']}/unread`);
    await page.context().close();
  });
}
await browser.close();
console.log(`провалов: ${failures}`);
process.exitCode = failures ? 1 : 0;
