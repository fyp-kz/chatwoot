// Все снимки справки одним проходом: владелец без сайта и с почтой Gmail, потом его сотрудник.
import { BASE, botFather, check, finish, letter, phone, push, rails, scene, sent, shot, TOKEN, until, word } from './lib.mjs';

const owner = 'dana@gmail.com'; // у Gmail таких коротких адресов не бывает: чужую почту не показываем
const employee = 'aigul@gmail.com';
const password = `Aa1!${Math.random().toString(36).slice(2)}`;
const QUESTION = 'Здравствуйте! Сколько стоит букет роз?';
const ANSWER = 'Здравствуйте! 15 роз стоят 9000 тенге. Собрать вам букет?';
const byText = (page, selector, text) => page.locator(selector).filter({ hasText: text }).filter({ visible: true }).first();
const login = async (page, email) => {
  await page.goto(`${BASE}/app/login`);
  await page.fill('[data-testid=email_input]', email);
  await page.fill('[data-testid=password_input]', password);
};
const enter = page => page.click('[data-testid=submit_button]');
const submit = page => page.locator('.right-wrap button[type=submit]').first();
const write = async (page, text) => {
  await page.locator('.ProseMirror').first().click();
  await page.keyboard.type(text);
};
const showLetter = async (email, id) => {
  const mail = await letter(email);
  const page = await phone();
  await page.setContent(mail.HTML);
  const button = page.locator('a[href*="_token="]').first();
  await word(`${id}Subject`, page.locator('h1, h2').first());
  await shot(page, id, { press: button, to: page.getByText('Кнопка не нажимается').or(button).last() });
  console.log(`     письмо ${id}: тема «${mail.Subject}», от ${mail.From.Name}`);
  const link = await button.getAttribute('href');
  await page.context().close();
  return link;
};
const always = () => rails(`WorkingHour.update_all(open_all_day: true, closed_all_day: false, open_hour: 0, open_minutes: 0, close_hour: 23, close_minutes: 59)
puts '=> ok'`);

const page = await phone();

await scene('регистрация', page, async () => {
  await page.goto(`${BASE}/app/auth/signup?lang=ru`);
  await word('email', page.locator('label[for=email]'));
  await word('password', page.locator('label[for=password]'));
  await page.fill('#email', owner);
  await page.fill('#password', password);
  const button = page.locator('[data-testid=submit_button]');
  await shot(page, 'signup', { press: button, to: page.locator('form').first() });
  await button.click();
  await page.waitForURL('**/verify-email');
  await shot(page, 'verify', { press: page.locator('a:has-text("Gmail")'), to: byText(page, 'a, button', 'Уже подтвердили') });
});
let link;
await scene('письмо', page, async () => {
  const again = page.locator('[data-testid=resend_email_button]');
  link = await showLetter(owner, 'letter');
  await until(async () => (await again.isEnabled()) && /ещё раз$/.test(await again.innerText()), 75);
  await shot(page, 'resend', { press: again, to: byText(page, 'a, button', 'Уже подтвердили') });
});
await scene('бизнес', page, async () => {
  await page.goto(link);
  await page.waitForSelector('#business-name');
  await page.fill('#business-name', 'Гүлзар');
  await word('businessName', page.locator('label[for=business-name]'));
  await word('businessType', page.getByText('Чем занимаетесь?'));
  await word('shop', page.locator('label:has-text("Магазин")'));
  await page.click('label:has-text("Магазин")');
  const next = page.locator('button[type=submit]');
  await shot(page, 'business', { press: next, to: next });
  await next.click();
  await page.waitForURL('**/inbox-setup');
});
const later = () => byText(page, 'button', 'Сделать позже');
await scene('каналы', page, async () => {
  const telegram = byText(page, 'button', 'Telegram');
  await telegram.waitFor();
  await word('channels', page.locator('h1'));
  await shot(page, 'channels', { press: telegram, to: later(), name: 'Telegram' });
  const chat = byText(page, 'button', 'Чат на сайт');
  await word('chat', chat.locator('span.block').first());
  await shot(page, 'chatChannel', { press: chat, to: later(), name: 'Чат на сайт или по ссылке' });
});
await scene('вернулся на следующий день', page, async () => {
  const next = await phone();
  await login(next, owner);
  const button = next.locator('[data-testid=submit_button]');
  await shot(next, 'login', { press: button, to: button });
  await enter(next);
  await next.waitForURL('**/inbox-setup');
  check('без канала вход ведёт на выбор канала', true);
  const skip = byText(next, 'button', 'Сделать позже');
  await word('later', skip);
  await skip.click();
  await next.waitForURL('**/dashboard');
  const connect = byText(next, 'button', 'Подключить канал');
  await shot(next, 'empty', { press: connect, to: connect });
  await connect.click();
  await next.waitForURL('**/inbox-setup');
  await next.context().close();
});
await scene('создание бота', page, async () => {
  await page.goto(`${BASE}/app`);
  await page.waitForURL(/dashboard|inbox-setup/);
  await page.goto(page.url().replace(/\/(dashboard|onboarding\/inbox-setup).*/, '/onboarding/inbox-setup'));
  await byText(page, 'button', 'Telegram').click();
  const open = byText(page, 'a', 'Открыть BotFather');
  await open.waitFor();
  await word('copy', byText(page, 'button', 'Скопировать'));
  await word('haveBot', page.locator('details summary'));
  await shot(page, 'botfather', { press: open, to: page.locator('ol li').nth(1).locator('code') });
  const steps = page.locator('ol li');
  await steps.nth(3).scrollIntoViewIfNeeded();
  await shot(page, 'botAddress', { press: byText(steps.nth(3), 'button', 'Скопировать'), from: steps.nth(3), to: steps.nth(3) });
  const field = page.locator('#bot-message');
  const connect = page.locator('form button[type=submit]');
  await word('pasteTitle', page.locator('label[for=bot-message]'));
  for (const [id, token] of [['rejected', TOKEN.replace('1234567890', '4010000000')], ['taken', TOKEN.replace('1234567890', '9876543210')]]) {
    if (id === 'taken')
      rails(`channel = Channel::Telegram.create!(account: Account.first, bot_token: '${token}')
Inbox.create!(account: Account.first, channel: channel, name: 'Telegram')
puts '=> ok'`);
    await field.fill(botFather(token));
    await connect.click();
    const error = page.locator('#bot-message-error');
    await error.filter({ hasText: id === 'taken' ? 'уже подключён' : 'не узнал' }).waitFor();
    await error.scrollIntoViewIfNeeded();
    await word(`${id}Error`, error);
    await shot(page, id, { from: page.locator('label[for=bot-message]'), to: connect });
  }
  await field.fill(botFather(TOKEN));
  await connect.scrollIntoViewIfNeeded();
  await shot(page, 'paste', { press: connect, from: page.locator('label[for=bot-message]'), to: connect });
  await connect.click();
  const bot = byText(page, 'a', 'Открыть бота');
  await bot.waitFor();
  await word('waiting', page.getByText('Ждём первое сообщение'));
  await word('toDashboard', byText(page, 'button', 'Перейти в кабинет'));
  await shot(page, 'waiting', { press: bot, to: byText(page, 'button', 'Перейти в кабинет') });
  always();
});
await scene('первое сообщение и ответ', page, async () => {
  await push('/start');
  await page.getByText('Сообщение пришло').waitFor();
  await word('arrived', page.getByText('Сообщение пришло'));
  await push(QUESTION);
  await page.getByText(QUESTION).waitFor();
  const answer = byText(page, 'button', 'Ответить');
  await shot(page, 'message', { press: answer, to: byText(page, 'button', 'Перейти в кабинет') });
  await answer.click();
  await page.waitForURL('**/conversations/**');
  await page.locator('.ProseMirror').first().waitFor();
  await page.waitForTimeout(2500);
  await write(page, ANSWER);
  await shot(page, 'reply', { press: submit(page) });
  await submit(page).click();
  await until(async () => (await sent()).includes(ANSWER));
  check('ответ ушёл клиенту', true);
  await shot(page, 'answered');
});
await scene('кабинет со списком', page, async () => {
  await page.goto(`${BASE}/app`);
  await page.waitForURL('**/dashboard');
  const all = byText(page, 'a, button', /^\s*Все\s*\d*\s*$/);
  await all.click();
  await page.locator('.conversation').first().waitFor();
  await shot(page, 'list', { press: all, to: page.locator('.conversation').last(), name: 'Все' });
});

const wizard = async () => {
  await page.goto(`${BASE}/app`);
  await page.waitForURL('**/dashboard');
  await page.goto(page.url().replace(/\/dashboard.*/, '/onboarding/inbox-setup'));
};
await scene('чат по ссылке', page, async () => {
  await wizard();
  await byText(page, 'button', 'Чат на сайт').click();
  const copy = byText(page, 'button', 'Скопировать');
  await copy.waitFor();
  const open = byText(page, 'a', 'Открыть чат');
  await word('chatLink', page.locator('h2').first());
  await word('share', byText(page, 'button', 'Поделиться'));
  await shot(page, 'chatLink', { press: copy, to: open });
  await shot(page, 'chatOpen', { press: open, from: page.getByText('Проверьте сами'), to: page.getByText('Отправьте любое слово') });
  always();
  const [customer] = await Promise.all([page.waitForEvent('popup'), open.click()]);
  await customer.locator('textarea').first().waitFor();
  await customer.locator('textarea').first().fill('Есть запись на завтра?');
  await shot(customer, 'chatCustomer');
  await customer.locator('textarea').first().press('Enter');
  await customer.getByText('Есть запись на завтра?').first().waitFor();
  await page.bringToFront();
  await page.getByText('Есть запись на завтра?').waitFor();
  await shot(page, 'chatMessage', { press: byText(page, 'button', 'Ответить'), from: page.getByText('Проверьте сами'), to: byText(page, 'button', 'Ответить') });
});
await scene('код для сайта', page, async () => {
  const summary = page.locator('details summary').first();
  await word('haveSite', summary);
  await summary.click();
  const code = byText(page, 'button', 'Скопировать код');
  const test = byText(page, 'button', 'Проверить, что чат встал');
  await code.scrollIntoViewIfNeeded();
  await shot(page, 'siteCode', { press: code, from: code, to: test });
  await test.click();
  await word('siteUnseen', page.locator('details [role=status]').filter({ hasText: /\S/ }));
  const script = await page.locator('details pre').innerText();
  const site = await phone();
  await site.route('https://gulzar.example/**', route => route.fulfill({
    contentType: 'text/html; charset=utf-8',
    body: `<!doctype html><meta name=viewport content="width=device-width"><title>Гүлзар</title><body style="margin:0;font:18px sans-serif;background:#fbf7f4;color:#3a2a2f"><div style="padding:40px 24px"><h1 style="margin:0 0 12px;font-size:34px">Гүлзар</h1><p>Цветы с доставкой.<br>Ваш сайт выглядит по-своему.</p></div>${script}</body>`,
  }));
  await site.goto('https://gulzar.example/');
  const bubble = site.locator('.woot-widget-bubble').first();
  await bubble.waitFor();
  await site.waitForTimeout(2500);
  await shot(site, 'siteBubble', { press: bubble, name: 'Кнопка чата' });
  await bubble.click();
  await site.waitForTimeout(2500);
  await shot(site, 'xSiteOpened');
  await test.click();
  const result = page.locator('details [role=status]').filter({ hasText: 'gulzar.example' });
  await result.waitFor();
  await word('siteSeen', result);
  await result.scrollIntoViewIfNeeded();
  await shot(page, 'siteSeen', { press: test, from: code, to: result });
  await site.context().close();
});

const menu = async target => {
  await target.goto(`${BASE}/app`);
  await target.waitForURL('**/dashboard');
  await target.waitForTimeout(1500);
  await target.locator('#mobile-sidebar-launcher button').click();
  await target.waitForTimeout(600);
};
const settings = target => target.getByText('Настройки', { exact: true }).filter({ visible: true }).last();
await scene('сотрудник: приглашение', page, async () => {
  await page.goto(`${BASE}/app`);
  await page.waitForURL('**/dashboard');
  await page.waitForTimeout(1500);
  await shot(page, 'menuButton', { press: page.locator('#mobile-sidebar-launcher button'), name: '☰' });
  await menu(page);
  await shot(page, 'menu', { press: settings(page) });
  await settings(page).click();
  const agents = page.locator('a[href$="/settings/agents/list"]');
  await agents.waitFor();
  await shot(page, 'menuAgents', { press: agents });
  await agents.click();
  await page.waitForURL('**/agents/list');
  await page.reload();
  const add = byText(page, 'button', 'Добавить');
  await add.waitFor();
  await shot(page, 'agents', { press: add });
  await add.click();
  const form = page.locator('form:has(input[type=email])');
  await form.locator('input[type=text]').fill('Айгуль');
  await form.locator('input[type=email]').fill(employee);
  await word('agentName', form.locator('label').first());
  const button = form.locator('button[type=submit]');
  console.log(`     форма: ${(await form.innerText()).replace(/\s+/g, ' ')}`);
  await shot(page, 'agentForm', { press: button, from: page.locator('form:has(input[type=email])').locator('xpath=..'), to: button });
  await button.click();
  await page.getByText(employee).waitFor();
  await shot(page, 'agentAdded');
});
let member;
await scene('сотрудник: пароль и вход', page, async () => {
  const invite = await showLetter(employee, 'invite');
  member = await phone();
  await member.goto(invite);
  await member.fill('input[name=password]', password);
  await member.fill('input[name=confirm_password]', password);
  const save = member.locator('[data-testid=submit_button]');
  await shot(member, 'newPassword', { press: save });
  await save.click();
  await member.waitForURL(/\/app\/accounts\/\d+/);
  await member.waitForTimeout(2500);
  await shot(member, 'memberHome');
  await menu(member);
  await shot(member, 'xMemberMenu');
  await settings(member).click().catch(() => {});
  await member.waitForTimeout(1500);
  await shot(member, 'xMemberSettings');
  for (const path of ['settings/agents/list', 'settings/inboxes/list', 'settings/labels', 'reports/overview', 'contacts']) {
    await member.goto(member.url().replace(/(accounts\/\d+)\/.*/, `$1/${path}`));
    await member.waitForTimeout(2000);
    console.log(`     сотрудник ${path} → ${member.url().replace(BASE, '')}`);
  }
});
await scene('назначить и заметка', page, async () => {
  await page.goto(page.url().replace(/(accounts\/\d+)\/.*/, '$1/conversations/1'));
  await page.locator('.ProseMirror').first().waitFor();
  await page.waitForTimeout(2500);
  const person = page.locator('button:has(.i-ph-user-bold)').first();
  await shot(page, 'conversation', { press: person, name: 'Кнопка с человечком' });
  await person.click();
  const actions = page.getByText(/^(Действия в беседе|Кто отвечает и категории)$/).first();
  await actions.waitFor();
  await shot(page, 'panel', { press: actions });
  await actions.click();
  const who = page.locator('.conversation--actions button:has(.i-lucide-chevron-down)').first();
  await who.waitFor();
  await word('assignee', page.locator('.conversation--actions').getByText(/^(Назначенный агент|Кто отвечает)$/));
  await shot(page, 'assignee', { press: who, name: 'Dana' });
  await who.click();
  const option = page.locator('.dropdown-wrap button').filter({ hasText: 'Айгуль' }).first();
  await option.waitFor();
  await shot(page, 'assign', { press: option });
  await option.click();
  await page.waitForTimeout(1500);
  await shot(page, 'assigned');
  await page.reload();
  await page.locator('.ProseMirror').first().waitFor();
  await page.waitForTimeout(2000);
  if (await actions.isVisible()) await page.locator('button:has(.i-ph-x-bold), button:has(.i-lucide-x), button:has(.i-ph-x)').first().click();
  const note = byText(page, 'button', /^\s*(Личная заметка|Заметка)\s*$/);
  await word('note', note);
  await word('replyTab', byText(page, 'button', /^\s*Ответить\s*$/));
  await note.click();
  await write(page, 'Это постоянная клиентка, скидка 10%.');
  await shot(page, 'note', { press: submit(page) });
  await submit(page).click();
  await page.waitForTimeout(2500);
  await shot(page, 'noteSaved');
  check('заметка не ушла клиенту', !(await sent()).some(text => text?.includes('постоянная клиентка')));
  await menu(member);
  await member.keyboard.press('Escape');
  await member.goto(member.url());
  await member.locator('.conversation').first().waitFor();
  await shot(member, 'memberMine', { to: member.locator('.conversation').last() });
});
await scene('Telegram из настроек', page, async () => {
  await menu(page);
  await settings(page).click();
  const inboxes = page.locator('a[href$="/settings/inboxes/list"]');
  await inboxes.waitFor();
  await shot(page, 'menuInboxes', { press: inboxes });
  await inboxes.click();
  await page.waitForURL('**/inboxes/list');
  await page.reload();
  const add = page.locator('a[href$="/settings/inboxes/new"], button').filter({ hasText: /Добавить|Подключить/ }).filter({ visible: true }).first();
  await add.waitFor();
  await shot(page, 'inboxes', { press: add });
  await add.click();
  await page.waitForURL('**/inboxes/new');
  await page.waitForTimeout(1500);
  await shot(page, 'xNewInbox');
  await page.goto(page.url().replace(/\/new.*/, '/new/telegram'));
  const field = page.locator('form input[type=text], form textarea').first();
  await field.fill(botFather(TOKEN.replace('1234567890', '5550001112')));
  await shot(page, 'xNewTelegram');
  await page.locator('form button[type=submit]').click();
  await page.waitForTimeout(4000);
  await shot(page, 'xNewTelegramNext');
  console.log(`     после создания: ${page.url().replace(BASE, '')}`);
});
await finish();
