// Каждая ошибка и каждый возврат ведут дальше: человек доходит до следующего шага без нашей помощи.
import {
  accountOf, BASE, botFather, check, confirm, connectBot, describe, fillSignup, finish, letter, login, mail, mark, newBot, phone, push, rails, reply,
  resetLimits, sentBy, shot, signup, sql, step, until,
} from './lib.mjs';

// До какого шага воронки дошёл каждый: почта подтверждена, канал, сообщение, ответ
const reached = {};
const close = page => page.context().close();
const part = async (name, fn) => {
  resetLimits();
  const page = await phone();
  await step(name, () => fn(page));
  await close(page).catch(() => {});
  mark(name);
};
const alertText = async (page, text) => {
  const item = page.getByRole('alert').filter({ hasText: text }).or(page.locator('main').getByText(text)).first();
  await item.waitFor();
  return item.innerText();
};
const channels = page => page.locator('button:has-text("Чат на сайт")').waitFor();
const see = (page, text) => page.getByText(text).first().waitFor();
// Запросы от имени того, кто вошёл на этой странице: отдаёт коды ответов
const call = (page, id, items) => page.evaluate(async ([account, list]) => {
  const session = JSON.parse(decodeURIComponent(document.cookie.match(/cw_d_session_info=([^;]+)/)[1]));
  const headers = { 'Content-Type': 'application/json', ...Object.fromEntries(['access-token', 'token-type', 'client', 'expiry', 'uid'].map(key => [key, session[key]])) };
  const all = {};
  for (const [method, path, body] of list)
    all[`${method} ${path}`] = (await fetch(`/api/v1/accounts/${account}${path}`, { method, headers, body: body && JSON.stringify(body) })).status;
  return all;
}, [id, items]);
const chatOf = id => sql(`SELECT max(id) AS id FROM inboxes WHERE account_id = ${id} AND channel_type = 'Channel::WebWidget'`)[0].id;
const owner = mail('owner');
const second = mail('second');
const offline = mail('offline');

await part('слабый пароль: видно, чего не хватает, исправленный проходит', async page => {
  await page.goto(`${BASE}/app/auth/signup`);
  await fillSignup(page, owner, 'abc1');
  await alertText(page, 'Паролю не хватает');
  await shot(page, 'weak-password');
  await fillSignup(page, owner);
  await page.waitForURL('**/verify-email');
  reached[owner] = [];
});

await part('временная почта: понятный отказ, обычная почта проходит', async page => {
  await page.goto(`${BASE}/app/auth/signup`);
  await fillSignup(page, mail('temp').replace('gmail.com', 'mailinator.com'));
  await page.waitForSelector('#email[aria-invalid=true]');
  await shot(page, 'disposable');
  await fillSignup(page, second);
  await page.waitForURL('**/verify-email');
  reached[second] = [];
});

await part('письмо ещё раз, закрытая вкладка и вход без подтверждения', async page => {
  const first = await letter(owner);
  await login(page, owner);
  await page.waitForURL('**/verify-email');
  await see(page, owner);
  await shot(page, 'login-unconfirmed');
  await page.click('[data-testid=resend_email_button]');
  await see(page, 'Отправили ещё раз');
  await shot(page, 'resent');
  const { link } = await letter(owner, undefined, 2);
  check('повторное письмо не ломает ссылку из первого', link && first.link === link, [first.link, link].map(value => value?.length));
  await page.click('text=Ошиблись в адресе?');
  await page.waitForURL('**/auth/signup');
  check('назад к регистрации: почта на месте', (await page.inputValue('#email')) === owner);
  await page.goBack();
  await see(page, owner);
});

await part('почта занята: вход и новый пароль в одно нажатие', async page => {
  await page.goto(`${BASE}/app/auth/signup`);
  await fillSignup(page, owner);
  await page.locator('form').getByText('Забыли пароль').waitFor();
  await shot(page, 'email-taken');
  await page.locator('form').getByText('Забыли пароль').click();
  await page.waitForURL('**/reset/password');
  check('почта уже вписана в новый пароль', (await page.inputValue('input[type=email]')) === owner);
  await shot(page, 'reset');
  await page.goBack();
  await page.waitForSelector('#email');
  await fillSignup(page, owner);
  await page.locator('form').getByText('Войти').click();
  await page.waitForURL('**/login');
  check('почта уже вписана во вход', (await page.inputValue('[data-testid=email_input]')) === owner);
});

await part('слишком много попыток: сказано, когда вернуться, потом проходит', async page => {
  await page.goto(`${BASE}/app/auth/signup`);
  const codes = await page.evaluate(async email => {
    const all = [];
    for (let i = 0; i < 11; i += 1)
      all.push((await fetch('/api/v1/accounts.json', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email, password: 'x' }) })).status);
    return all;
  }, owner);
  check('предел сработал на одиннадцатой попытке', codes.at(-1) === 429, codes);
  const third = mail('third');
  await fillSignup(page, third);
  await alertText(page, 'Слишком много');
  await shot(page, 'rate-limited');
  resetLimits();
  await page.click('[data-testid=submit_button]');
  await page.waitForURL('**/verify-email');
  reached[third] = [];
});

await part('капча: с ключом форма её просит', async page => {
  const key = value => rails(`InstallationConfig.find_or_initialize_by(name: 'HCAPTCHA_SITE_KEY').update!(value: '${value}'); puts '=> 1'`);
  await page.route(/hcaptcha\.com/, route => route.fulfill({ contentType: 'text/javascript', body: '' }));
  try {
    key('test');
    await Promise.all([page.waitForRequest(/hcaptcha\.com\/1\/api\.js/), page.goto(`${BASE}/app/auth/signup`)]);
  } finally { key(''); }
});

await part('старая ссылка: новое письмо прямо отсюда', async page => {
  await page.goto(`${BASE}/app/auth/confirmation?confirmation_token=old`);
  await see(page, 'Ссылка не сработала');
  await shot(page, 'link-old');
  await page.fill('input[type=email]', second);
  await page.click('button[type=submit]');
  await page.waitForURL('**/verify-email');
  await see(page, 'Отправили ещё раз');
  await confirm(page, second, 2);
  reached[second] = ['email_confirmed'];
});

await part('ссылка второй раз: вход и сразу нужный шаг', async page => {
  await page.goto((await letter(second)).link);
  await see(page, 'Почта уже подтверждена');
  await shot(page, 'link-used');
  await page.getByRole('button', { name: 'Войти' }).click();
  await page.waitForURL('**/login');
  await login(page, second);
  await page.waitForSelector('#business-name');
});

const bot = newBot();
await part('закрыл вкладку на вопросе о бизнесе и вернулся с другого телефона', async page => {
  await confirm(page, owner, 2);
  reached[owner] = ['email_confirmed'];
  await close(page);
  const next = await phone();
  await login(next, owner);
  await next.waitForSelector('#business-name');
  await next.click('button[type=submit]');
  await see(next, 'Выберите один вариант');
  await shot(next, 'business-empty');
  await describe(next, 'Красота');
  await close(next);
});

await part('вернулся на следующий день: выбор канала, «назад» браузера', async page => {
  await login(page, owner);
  await channels(page);
  await shot(page, 'next-day-channels');
  await page.goto(`${BASE}/app`);
  await channels(page);
  await page.click('button:has-text("Telegram")');
  await page.waitForSelector('#bot-message');
  await page.goBack();
  await channels(page);
  await page.goForward();
  await page.waitForSelector('#bot-message');
  await page.reload();
  await page.waitForSelector('#bot-message');
});

await part('«Сделать позже» и обратно к каналу', async page => {
  await login(page, owner);
  await channels(page);
  await page.click('button:has-text("Сделать позже")');
  await page.waitForURL('**/dashboard');
  await page.click('button:has-text("Подключить канал")');
  await channels(page);
  await page.click('button:has-text("Сделать позже")');
  await page.waitForURL('**/dashboard');
  await page.locator('button:has-text("Подключить канал")').waitFor();
  await shot(page, 'later');
  // Завтра: кабинет пустой, путь к каналу на месте
  const next = await phone();
  await login(next, owner);
  await next.click('button:has-text("Подключить канал")');
  await channels(next);
  await close(next);
});

await part('Telegram: пусто, без токена, неверный, молчит, потом верный', async page => {
  await login(page, owner);
  await page.click('button:has-text("Подключить канал")');
  await page.click('button:has-text("Telegram")');
  for (const [name, text, answer] of [
    ['empty', '', 'Вставьте сюда'],
    ['no-token', 'Привет, вот мой бот', /токен/i],
    ['rejected', '401:bad', 'не узнал токен'],
    ['unreachable', '408:hang', /Telegram/],
  ]) {
    await connectBot(page, text);
    await page.locator('#bot-message-error').filter({ hasText: answer }).waitFor();
    console.log(`     ${name}: ${await page.innerText('#bot-message-error')}`);
    await page.locator('#bot-message-error').scrollIntoViewIfNeeded();
    await shot(page, `telegram-${name}`);
    check(`${name}: вставленное не пропало`, (await page.inputValue('#bot-message')) === text);
  }
  await connectBot(page, botFather(bot.token));
  await see(page, 'Ждём первое сообщение');
  reached[owner] = ['email_confirmed', 'channel_connected'];
});

await part('бот занят другим кабинетом: свой бот подключается следом', async page => {
  await login(page, second);
  await page.waitForSelector('#business-name');
  await describe(page, 'Доставка', 'Второй магазин');
  await page.click('button:has-text("Telegram")');
  await connectBot(page, bot.token);
  await page.locator('#bot-message-error').filter({ hasText: 'другому кабинету' }).waitFor();
  await page.locator('#bot-message-error').scrollIntoViewIfNeeded();
  await shot(page, 'telegram-taken');
  check('чужой кабинет не назван', !(await page.innerText('body')).includes('Гүлзар'));
  await connectBot(page, newBot().token);
  await see(page, 'Ждём первое сообщение');
  reached[second] = ['email_confirmed', 'channel_connected'];
});

await part('закрыл вкладку, пока ждал сообщение: завтра оно в кабинете, ответ уходит', async page => {
  await push(bot.token, 'Есть запись на завтра?');
  reached[owner].push('first_message_in');
  await login(page, owner);
  await page.waitForURL('**/dashboard');
  await page.waitForTimeout(2500);
  await shot(page, 'next-day-home');
  // Подключённый канал остаётся и на экране подключения
  await page.goto(`${BASE}/app/accounts/${accountOf(owner).id}/onboarding/inbox-setup?channel=telegram`);
  await see(page, 'Есть запись на завтра?');
  await page.click('button:has-text("Ответить")');
  await page.waitForURL('**/conversations/**');
  await reply(page, 'Да, есть в 15:00');
  check('ответ дошёл в Telegram', await until(async () => (await sentBy(bot.token)).some(line => line.includes('Да, есть в 15:00')), 20));
  reached[owner].push('first_reply_out');
  await page.goBack();
  await page.waitForTimeout(2000);
  await shot(page, 'back-from-conversation');
  check('«назад» из диалога не пустой экран', (await page.innerText('body')).trim().length > 40);
});

await part('пропал интернет и перезагрузка посередине: написанное на месте, второе нажатие проходит', async page => {
  const email = offline;
  const own = newBot();
  // Нажали без связи: видно, что делать. Связь вернулась: то же нажатие без повторного ввода ведёт дальше.
  const drop = async (name, act, again) => {
    await page.context().setOffline(true);
    await act();
    await see(page, 'Проверьте интернет');
    await page.getByText('Проверьте интернет').first().scrollIntoViewIfNeeded();
    await shot(page, `offline-${name}`);
    await page.context().setOffline(false);
    await page.click(again);
  };
  await page.goto(`${BASE}/app/auth/signup`);
  await drop('signup', () => fillSignup(page, email), '[data-testid=submit_button]');
  await page.waitForURL('**/verify-email');
  reached[email] = [];
  await page.reload();
  await see(page, email);
  await confirm(page, email);
  reached[email].push('email_confirmed');
  await page.reload();
  await page.waitForSelector('#business-name');
  await drop('business', async () => {
    await page.fill('#business-name', 'Без связи');
    await page.click('label:has-text("Магазин")');
    await page.click('button[type=submit]');
  }, 'button[type=submit]');
  await channels(page);
  await drop('chat', () => page.click('button:has-text("Чат на сайт")'), 'button:has-text("Попробовать ещё раз")');
  await see(page, 'Ссылка на ваш чат');
  reached[email].push('channel_connected');
  const { id } = accountOf(email);
  const status = await call(page, id, [['GET', `/jeli/widget_status?inbox_id=${chatOf(id)}`]]);
  check('свой чат по номеру находится', Object.values(status)[0] === 200, status);
  await page.goto(`${BASE}/app/accounts/${accountOf(email).id}/onboarding/inbox-setup?channel=telegram`);
  await page.waitForSelector('#bot-message');
  await drop('telegram', () => connectBot(page, botFather(own.token)), 'form button[type=submit]');
  await see(page, 'Ждём первое сообщение');
  await page.reload();
  await see(page, 'Ждём первое сообщение');
  await see(page, own.name);
  check('каналов ровно два, повтор не создал лишних', sql(`SELECT count(*) AS n FROM inboxes WHERE account_id = ${accountOf(email).id}`)[0].n === 2);
  // Клиент написал, пока у владельца не было связи
  await page.context().setOffline(true);
  await push(own.token, 'Вы сегодня работаете?');
  reached[email].push('first_message_in');
  await page.waitForTimeout(3000);
  check('без связи сообщения ещё нет', !(await page.getByText('Вы сегодня работаете?').count()));
  await page.context().setOffline(false);
  await see(page, 'Вы сегодня работаете?');
  await shot(page, 'offline-message');
});

await part('чужой кабинет закрыт по прямым адресам', async page => {
  const [mine, other] = [accountOf(second).id, accountOf(owner).id];
  const state = () => JSON.stringify(sql(`SELECT name, custom_attributes,
    (SELECT json_agg(json_build_array(id, name) ORDER BY id) FROM inboxes WHERE account_id = ${other}) AS inboxes,
    (SELECT json_agg(json_build_array(id, name) ORDER BY id) FROM contacts WHERE account_id = ${other}) AS contacts,
    (SELECT count(*) FROM conversations WHERE account_id = ${other}) AS conversations,
    (SELECT count(*) FROM messages WHERE account_id = ${other}) AS messages FROM accounts WHERE id = ${other}`));
  const before = state();
  // Первый вход закончен сам, когда подключился канал: иначе охранник увёл бы на мастер с любого адреса
  // и проверка ничего бы не значила.
  await login(page, second);
  await page.waitForURL(`**/accounts/${mine}/dashboard`);
  await page.goto(`${BASE}/app/accounts/${mine}/onboarding/inbox-setup`);
  await channels(page);
  await page.click('button:has-text("Перейти в кабинет")');
  await page.waitForURL(`**/accounts/${mine}/dashboard`);
  for (const path of ['dashboard', 'conversations/1', 'onboarding', 'onboarding/inbox-setup?channel=telegram', 'settings/inboxes/list', 'settings/agents/list', 'settings/general', 'contacts']) {
    await page.goto(`${BASE}/app/accounts/${other}/${path}`);
    await page.waitForTimeout(1800);
    const text = await page.innerText('body');
    check(`экран ${path}: чужого не видно`, !/Гүлзар|Есть запись|Dana/.test(text) && !text.includes(owner) && !text.includes(bot.name), text);
    check(`экран ${path}: не пустой`, text.trim().length > 20, { url: page.url().replace(BASE, ''), text });
    if (path === 'dashboard' || path === 'conversations/1') await shot(page, `other-${path.replace('/', '-')}`);
  }
  await page.goto(`${BASE}/app/accounts/${mine}/inbox/${sql(`SELECT max(id) AS id FROM inboxes WHERE account_id = ${other}`)[0].id}`);
  await page.waitForTimeout(1800);
  check('чужой канал по адресу своего кабинета пуст', !/Есть запись|Dana/.test(await page.innerText('body')));
  await page.goto(`${BASE}/app/accounts/${mine}/dashboard`);
  const reads = ['', '/inboxes', '/conversations', '/conversations/1/messages', '/contacts', '/labels', '/canned_responses', '/automation_rules', '/agents'].map(path => ['GET', path]);
  const own = await call(page, mine, reads.filter(([, path]) => !path.includes('conversations/1')));
  check('в свой кабинет те же запросы проходят', Object.values(own).every(code => code === 200), own);
  const alien = await call(page, other, [...reads,
    ['PATCH', '', { name: 'чужой' }], ['PATCH', '/onboarding', { onboarding_step: 'account_details', name: 'чужой', business_type: 'shop' }],
    ['POST', '/inboxes', { name: 'x', channel: { type: 'web_widget' } }], ['POST', '/conversations/1/messages', { content: 'чужой' }],
    ['POST', '/jeli/whatsapp_request', { phone: '87010000000' }]]);
  check('в чужой не проходит ни один', Object.values(alien).every(code => [401, 403, 404].includes(code)), alien);
  // Чужие номера через свой кабинет
  const [ids] = sql(`SELECT (SELECT max(id) FROM inboxes WHERE account_id = ${other}) AS inbox, (SELECT max(id) FROM contacts WHERE account_id = ${other}) AS contact`);
  const chat = chatOf(accountOf(offline).id);
  // Кабинет, где этот чат есть и своему владельцу отвечает 200
  const status = await call(page, accountOf(offline).id, [['GET', `/jeli/widget_status?inbox_id=${chat}`]]);
  check('чужой чат в его кабинете закрыт', Object.values(status)[0] === 404, status);
  const items = [
    ['GET', `/inboxes/${ids.inbox}`], ['GET', `/contacts/${ids.contact}`], ['GET', `/jeli/widget_status?inbox_id=${chat}`],
    ['PATCH', `/inboxes/${ids.inbox}`, { name: 'чужой' }], ['PATCH', `/contacts/${ids.contact}`, { name: 'чужой' }],
    ['POST', '/conversations', { inbox_id: ids.inbox, contact_id: ids.contact }],
  ];
  const swapped = await call(page, mine, items);
  check('чужой канал и клиент через свой кабинет не находятся', ids.inbox && ids.contact && chat && Object.values(swapped).every(code => code === 404), { swapped, ids, chat });
  check('чужой кабинет не изменился', state() === before, { before, after: state() });
});

await step('воронка совпала с тем, кто куда дошёл', async () => {
  const { report, emails } = rails(`
    report = Jeli::Funnel.report(from: 1.hour.ago, to: Time.current)
    emails = report[:accounts].to_h { |row| [row[:id], Account.find(row[:id]).administrators.first.email] }
    puts "=> " + { report: report, emails: emails }.to_json
  `);
  const got = Object.fromEntries(report.accounts.map(row => [emails[row.id], Object.keys(report.totals).filter(name => name !== 'signup_done' && row[name])]));
  const sorted = value => JSON.stringify(Object.entries(value).sort());
  check('каждый кабинет на своём шаге', sorted(got) === sorted(reached), { got, reached });
  const totals = name => Object.values(reached).filter(list => name === 'signup_done' || list.includes(name)).length;
  check('итоги', Object.entries(report.totals).every(([name, count]) => count === totals(name)), report.totals);
});
await finish();
