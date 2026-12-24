// Путь приглашения на телефоне, 390 px: владелец зовёт сотрудника, тот задаёт пароль, видит старый диалог и отвечает.
// Запуск: ci.sh e2e/invite. Снимки и тексты всех экранов: OUT/invite.
import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { appendFileSync, mkdirSync } from 'node:fs';
import { chromium } from 'playwright';

const { FRONTEND_URL, MAIL_URL, TG_URL, STAND_PASSWORD, OUT } = process.env;
const out = `${OUT}/invite`;
const bot = '777000222:invite';
const people = { employee: 'aigul@example.com', neighbour: 'other@example.com' };
const password = `Aa1!${randomBytes(12).toString('hex')}`;
mkdirSync(out, { recursive: true });

let failures = 0;
const check = (name, passed) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}`);
};
// Отдаёт то, что код напечатал после «=> »: в выводе есть и журнал запуска.
const rails = code =>
  execFileSync('docker', ['compose', 'exec', '-T', 'rails', 'bundle', 'exec', 'rails', 'runner', '-'], { input: code })
    .toString().match(/^=> (.*)$/m)?.[1];
const until = async (fn, seconds = 30) => {
  for (let i = 0; i < seconds * 2; i += 1) {
    const value = await fn();
    if (value) return value;
    await new Promise(resolve => { setTimeout(resolve, 500); });
  }
  return null;
};
const push = (chat, text) =>
  fetch(`${TG_URL}/push`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ token: bot, chat_id: chat, text }),
  });
const sentTo = async chat =>
  (await (await fetch(`${TG_URL}/sent`)).json()).filter(row => String(row.params.chat_id) === String(chat)).map(row => row.params.text);
const letters = async to =>
  (await (await fetch(`${MAIL_URL}/api/v1/search?query=${encodeURIComponent(`to:${to}`)}`)).json()).messages;

const browser = await chromium.launch();
const open = async () => {
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true, locale: 'ru-RU' });
  context.setDefaultTimeout(15000);
  return context.newPage();
};
let count = 0;
const shot = async (page, name) => {
  await page.waitForTimeout(1200);
  count += 1;
  const file = `${String(count).padStart(2, '0')}-${name}`;
  await page.screenshot({ path: `${out}/${file}.png` });
  appendFileSync(`${out}/texts.md`, `\n## ${file} · ${page.url()}\n${await page.evaluate(() => document.body.innerText)}\n`);
};
const step = async (name, page, fn) => {
  try {
    check(name, (await fn()) !== false);
  } catch (error) {
    check(`${name}: ${error.message.split('\n')[0]}`, false);
    await shot(page, 'FAIL').catch(() => {});
  }
};
const login = async (page, email, secret) => {
  await page.goto(`${FRONTEND_URL}/app/login`);
  await page.fill('input[name=email_address]', email);
  await page.fill('input[name=password]', secret);
  await page.click('[data-testid=submit_button]');
  await page.waitForURL(/\/app\/accounts\/\d+/);
};
const agentsPage = page => page.goto(`${FRONTEND_URL}/app/accounts/1/settings/agents/list`);
const invite = async (page, name, email) => {
  await agentsPage(page);
  await page.getByRole('button', { name: /Добавить/ }).click();
  await page.locator('form input[type=text]').fill(name);
  await page.locator('form input[type=email]').fill(email);
  await page.locator('form:has(input[type=email]) button[type=submit]').click();
};
const allChats = page => page.locator('a, button').filter({ hasText: /^\s*Все\s*\d*\s*$/ }).first().click();
const chat = (page, name) => page.locator('.conversation').filter({ hasText: name });
const answer = async (page, text) => {
  await page.locator('.ProseMirror').click();
  await page.keyboard.type(text);
  await page.locator('.right-wrap button[type=submit]').click();
};

rails(`
account = Account.first
account.update!(name: 'Магазин Дана', locale: 'ru')
User.find_by!(email: 'owner@jeli.test').update!(name: 'Дана')
other = User.new(name: 'Марат', email: '${people.neighbour}', password: ENV.fetch('STAND_PASSWORD'))
other.skip_confirmation!
other.save!
second = Account.create!(name: 'Другой кабинет', locale: 'ru')
AccountUser.create!(account: second, user: other, role: :administrator)
raise 'apply' unless Jeli::BusinessPreset.apply(account: account, key: 'shop')
channel = Channel::Telegram.create!(account: account, bot_token: '${bot}')
inbox = Inbox.create!(account: account, channel: channel, name: 'Telegram')
raise 'apply' unless Jeli::BusinessPreset.apply(account: account, key: 'shop', inbox: inbox)
`);
await push(501, 'Здравствуйте, есть чёрная куртка?');

const owner = await open();
let employee = await open();
let link;
let invitation;
try {
  await step('владелец доходит до списка сотрудников через меню', owner, async () => {
    await login(owner, 'owner@jeli.test', STAND_PASSWORD);
    await shot(owner, 'owner-home');
    await owner.locator('#mobile-sidebar-launcher button').click();
    await shot(owner, 'owner-menu');
    await owner.getByText('Настройки', { exact: true }).filter({ visible: true }).last().click();
    await shot(owner, 'owner-menu-settings');
    await owner.locator('a[href$="/settings/agents/list"]').click();
    await owner.waitForURL(/agents\/list/);
    await shot(owner, 'agents-empty');
  });
  await step('приглашение уходит письмом', owner, async () => {
    await agentsPage(owner);
    await owner.getByRole('button', { name: /Добавить/ }).click();
    await shot(owner, 'agents-form');
    await invite(owner, 'Айгуль', people.employee);
    await shot(owner, 'agents-added');
    const letter = await until(async () => (await letters(people.employee))[0]);
    const { HTML, Subject, From } = await (await fetch(`${MAIL_URL}/api/v1/message/${letter.ID}`)).json();
    invitation = Subject;
    link = HTML.match(/href="([^"]*auth\/password\/edit[^"]*)"/)[1].replaceAll('&amp;', '&');
    const mail = await open();
    await mail.setContent(HTML);
    await shot(mail, `letter`);
    appendFileSync(`${out}/texts.md`, `Тема: ${Subject} · От: ${From.Name} <${From.Address}>\n`);
    await mail.context().close();
    return link.startsWith(FRONTEND_URL);
  });
  await step('сотрудник задаёт пароль и попадает в кабинет', employee, async () => {
    await employee.goto(link);
    await shot(employee, 'password-empty');
    await employee.fill('input[name=password]', 'abcdefg1');
    await employee.fill('input[name=confirm_password]', 'abcdefg1');
    await employee.click('[data-testid=submit_button]');
    await shot(employee, 'password-weak');
    await employee.fill('input[name=password]', password);
    await employee.fill('input[name=confirm_password]', password);
    await employee.click('[data-testid=submit_button]');
    await employee.waitForURL(/\/app\/accounts\/1/);
    await shot(employee, 'employee-home');
  });
  await step('сотрудник видит старый диалог и отвечает без действий владельца', employee, async () => {
    await allChats(employee);
    await shot(employee, 'employee-chats');
    await chat(employee, 'Dana').first().click();
    await shot(employee, 'employee-chat');
    await answer(employee, 'Да, есть все размеры');
    await shot(employee, 'employee-answered');
    return !!(await until(async () => (await sentTo(501)).includes('Да, есть все размеры')));
  });
  await step('владелец видит, кто ответил', owner, async () => {
    await owner.goto(`${FRONTEND_URL}/app/accounts/1/conversations/1`);
    await owner.getByText('Да, есть все размеры').first().waitFor();
    await shot(owner, 'owner-sees-answer');
    return rails(`puts "=> #{Account.first.messages.find_by(content: 'Да, есть все размеры').sender.email}"`) === people.employee;
  });
  await step('владелец назначает диалог сотруднику', owner, async () => {
    await push(502, 'Когда доставка?');
    // Автоназначение могло уже выбрать Айгуль, а второй выбор того же человека снимает его: начинаем с владельца.
    const id = await until(() => rails(`
      chat = Conversation.find_by("additional_attributes ->> 'chat_id' = '502'")
      chat&.update!(assignee: User.find_by!(email: 'owner@jeli.test'))
      puts "=> #{chat&.display_id}"
    `));
    await owner.goto(`${FRONTEND_URL}/app/accounts/1/conversations/${id}`);
    await shot(owner, 'owner-chat');
    await owner.locator('button:has(.i-ph-user-bold)').first().click();
    await shot(owner, 'owner-chat-panel');
    await owner.getByText('Действия в беседе').click();
    await shot(owner, 'owner-chat-actions');
    await owner.locator('.conversation--actions button:has(.i-lucide-chevron-down)').first().click();
    await shot(owner, 'owner-assign-list');
    await owner.locator('.dropdown-wrap button').filter({ hasText: 'Айгуль' }).click();
    await shot(owner, 'owner-assigned');
    return !!(await until(() => rails(`puts "=> #{Account.first.conversations.find_by(display_id: ${id}).assignee&.email}"`) === people.employee));
  });
  await step('на следующий день сотрудник входит сам и видит назначенное', employee, async () => {
    await employee.context().close();
    employee = await open();
    await employee.goto(`${FRONTEND_URL}/app/login`);
    await shot(employee, 'employee-login');
    await login(employee, people.employee, password);
    await employee.locator('.conversation').first().waitFor();
    await shot(employee, 'employee-next-day');
  });
  await step('второе приглашение той же почты не ломает первое', owner, async () => {
    await invite(owner, 'Айгуль', people.employee);
    await owner.waitForTimeout(500);
    await shot(owner, 'invite-twice');
    const subjects = (await letters(people.employee)).map(letter => letter.Subject);
    appendFileSync(`${out}/texts.md`, `Темы писем сотруднику: ${subjects.join(' · ')}\n`);
    return subjects.filter(subject => subject === invitation).length === 1;
  });
  await step('человек с другим кабинетом видит диалоги и этого', owner, async () => {
    await invite(owner, 'Марат', people.neighbour);
    await shot(owner, 'invite-neighbour');
    console.log(`     писем человеку с другим кабинетом: ${(await letters(people.neighbour)).length}`);
    const page = await open();
    await login(page, people.neighbour, STAND_PASSWORD);
    await shot(page, 'neighbour-home');
    await page.locator('#mobile-sidebar-launcher button').click();
    await page.locator('#sidebar-account-switcher').click();
    await shot(page, 'neighbour-switcher');
    await page.goto(`${FRONTEND_URL}/app/accounts/1/dashboard`);
    await allChats(page);
    await chat(page, 'Dana').first().waitFor();
    await shot(page, 'neighbour-chats');
    await page.context().close();
  });
  await step('удалённый сотрудник теряет доступ', owner, async () => {
    await agentsPage(owner);
    await owner.locator('div.justify-between').filter({ hasText: people.employee }).last().locator('button').last().click();
    await shot(owner, 'delete-confirm');
    await owner.getByRole('button', { name: /^Да, удалить/ }).click();
    await shot(owner, 'deleted');
    await employee.reload();
    await shot(employee, 'employee-removed');
    return (await employee.locator('.conversation').count()) === 0;
  });
} finally {
  await browser.close();
}
console.log(`провалов: ${failures}`);
process.exitCode = failures ? 1 : 0;
