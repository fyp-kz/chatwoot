// Первый день владельца после первого сообщения: 390 px, все экраны, кнопки за краем, английские слова.
import {
  accountOf, allow, BASE, check, confirm, connectBot, botFather, describe, finish, letter, mail, newBot, phone, push, rails, reply, shot, signup, sql, step, until,
} from '../e2e/lib.mjs';

const email = mail('aigul');
const staff = mail('dana');
const bot = newBot();
const page = await phone();
let id;
let url;
const go = async (path, wait = 1800) => { await page.goto(`${url}/${path}`); await page.waitForLoadState('networkidle').catch(() => {}); await page.waitForTimeout(wait); };

// Кнопки и поля, которые видны, но вылезли за край экрана
const cut = async (name, target = page) => {
  const list = await target.evaluate(() => [...document.querySelectorAll('button, a, input, select, textarea, [role=button]')]
    .filter(el => el.checkVisibility({ visibilityProperty: true, opacityProperty: true }))
    .map(el => [el, el.getBoundingClientRect()])
    .filter(([el, r]) => r.width > 4 && r.height > 4 && (r.right > innerWidth + 1 || r.left < -1) && !el.closest('aside') && !el.closest('.file-uploads'))
    .map(([el, r]) => `${el.tagName} «${(el.innerText || el.title || el.placeholder || el.className).slice(0, 40)}» ${Math.round(r.left)}..${Math.round(r.right)}`));
  if (list.length) console.log(`     ЗА КРАЕМ ${name}: ${JSON.stringify(list)}`);
};
const look = async (name, target = page) => { await shot(target, name); await cut(name, target); };
// Экран и всё, что ниже: прокручивает самый высокий прокручиваемый блок
const scroll = async (name, max = 6) => {
  await look(name);
  for (let i = 2; i <= max; i += 1) {
    const moved = await page.evaluate(() => {
      const box = [...document.querySelectorAll('*')].filter(el => el.scrollHeight > el.clientHeight + 20 && el.clientHeight > 300 && /auto|scroll/.test(getComputedStyle(el).overflowY) && !el.closest('aside') && el.checkVisibility())
        .sort((a, b) => b.scrollHeight - a.scrollHeight)[0];
      if (!box) return false;
      const from = box.scrollTop;
      box.scrollTop += box.clientHeight - 90;
      return box.scrollTop > from + 10;
    });
    if (!moved) break;
    await look(`${name}-${i}`);
  }
};
const menu = async () => { await page.click('#mobile-sidebar-launcher button'); await page.waitForTimeout(500); };
const closed = () => page.evaluate(() => document.querySelector('aside').getBoundingClientRect().right <= 1);

const ok = await step('кабинет и два канала', async () => {
  await signup(page, email);
  await confirm(page, email);
  await describe(page);
  await page.click('button:has-text("Telegram")');
  await connectBot(page, botFather(bot.token));
  await page.waitForSelector(`text=@${bot.name}`);
  await page.waitForSelector('text=Ждём первое сообщение');
  await push(bot.token, 'Здравствуйте! Сколько стоит букет роз?');
  await page.waitForSelector('text=Сколько стоит букет роз');
  id = accountOf(email).id;
  url = `${BASE}/app/accounts/${id}`;
  const token = rails(`a = Account.find(${id})
c = Channel::WebWidget.create!(account: a, website_url: 'https://shop.kz', welcome_title: 'Здравствуйте!')
i = a.inboxes.create!(channel: c, name: 'Чат на сайте')
i.inbox_members.create!(user: a.users.first)
puts "=> " + c.website_token.to_json`);
  const visitor = await phone();
  await visitor.goto(`${BASE}/widget?website_token=${token}`);
  await visitor.waitForTimeout(3000);
  await look('widget', visitor);
  const area = visitor.locator('textarea').first();
  if (!(await area.isVisible())) await visitor.locator('button').last().click();
  await area.waitFor();
  await area.fill('Добрый день! Вы работаете в воскресенье?');
  await visitor.keyboard.press('Enter');
  await visitor.waitForTimeout(3000);
  await look('widget-sent', visitor);
  const [who] = await until(() => { const r = sql(`SELECT name FROM contacts WHERE account_id = ${id} AND name LIKE 'Посетитель%'`); return r.length && r; }, 15) || [];
  check('посетитель сайта назван по-русски', /^Посетитель \d{4}$/.test(who?.name), who);
  await visitor.context().close();
});
if (ok) {
  await step('список диалогов', async () => {
    await go('dashboard');
    await look('list');
    check('открыта вкладка «Все», оба диалога на экране', await page.getByText('букет роз').isVisible() && await page.getByText('воскресенье').first().isVisible());
    for (const tab of ['Мои', 'Без ответственного']) { await page.getByText(tab, { exact: true }).first().click(); await page.waitForTimeout(1200); await look(`list-${tab === 'Мои' ? 'mine' : 'free'}`); }
    await page.locator('#toggleConversationFilterButton').click(); await page.waitForTimeout(600); await look('list-filter');
    await go('dashboard');
    await page.locator('button:has(.i-lucide-arrow-up-down)').first().click(); await page.waitForTimeout(500); await look('list-sort');
  });
  await step('диалог', async () => {
    await go('conversations/1', 2500);
    await look('conversation');
    await reply(page, 'Здравствуйте! 15 роз стоят 9000 тенге.');
    await page.waitForTimeout(1500);
    await look('conversation-answered');
    check('имя ответившего видно под сообщением', await page.locator('.message-bubble-container span', { hasText: 'Aigul' }).last().isVisible());
    await page.getByText('Заметка', { exact: true }).first().click().catch(() => console.log('     нет переключателя «Заметка»'));
    await page.waitForTimeout(500); await look('note');
    await page.locator('.right-wrap').first().scrollIntoViewIfNeeded();
    await page.locator('button:has(.i-lucide-chevron-down)').last().click(); await page.waitForTimeout(500); await look('resolve-menu');
    await go('conversations/1', 2000);
    await page.locator('button:has(.i-lucide-more-vertical)').first().click(); await page.waitForTimeout(500); await look('more-menu');
    await go('conversations/1', 2000);
    await page.locator('.message-bubble-container').nth(1).click({ button: 'right' }); await page.waitForTimeout(600); await look('message-menu');
    await go('conversations/2', 2000);
    await look('conversation-web');
  });
  await step('сотрудники', async () => {
    await go('settings/agents/list');
    await look('staff');
    await page.click('button:has-text("Добавить")'); await page.waitForTimeout(500); await look('staff-add');
    await page.locator('form input[type=text]').first().fill('Дана Сауле');
    await page.fill('form input[type=email]', staff);
    await page.locator('form button[type=submit]').click();
    await page.waitForTimeout(1200); await look('staff-added');
    await page.waitForTimeout(3500); await look('staff-two');
    await page.locator('button:has(.i-woot-edit-pen)').click(); await page.waitForTimeout(600); await look('staff-edit');
    await go('settings/agents/list');
    await page.locator('button:has(.i-woot-bin)').first().click(); await page.waitForTimeout(600); await look('staff-delete');
    rails(`u = User.from_email('${staff}'); u.confirm
Account.find(${id}).inboxes.each { |i| i.inbox_members.find_or_create_by!(user: u) }
puts "=> 1"`);
  });
  await step('панель клиента и передача', async () => {
    await go('conversations/1', 2500);
    if (!(await page.getByText('Ответственный', { exact: true }).isVisible().catch(() => false)))
      await page.locator('button:has(.i-ph-user-bold)').click();
    await page.waitForTimeout(1200);
    await scroll('contact');
    await go('conversations/1', 2500);
    if (!(await page.locator('div.relative.w-full.mb-2 > button').first().isVisible().catch(() => false)))
      await page.locator('button:has(.i-ph-user-bold)').click().catch(() => {});
    await page.waitForTimeout(800);
    // Сотрудник не в сети, поэтому выбираем его дважды
    for (const time of [1, 2]) {
      await page.locator('div.relative.w-full.mb-2 > button').first().click();
      await page.waitForTimeout(500);
      if (time === 1) await look('assign');
      await page.locator('div.relative.w-full.mb-2').first().getByText('Дана Сауле').last().click();
      await page.waitForTimeout(1500);
      if (time === 1) await look('assign-done');
    }
    const [row] = sql(`SELECT u.name FROM conversations c LEFT JOIN users u ON u.id = c.assignee_id WHERE c.account_id = ${id} AND c.display_id = 1`);
    check('повторный выбор того же сотрудника ничего не снимает', row?.name === 'Дана Сауле', row);
    const paper = await letter(staff, 'Вам передали диалог');
    check('тема письма русская', paper.Subject === 'Вам передали диалог с клиентом', paper.Subject);
    const view = await phone(); await view.setContent(paper.HTML); await look('letter-assigned', view); await view.context().close();
    sql(`SELECT content FROM messages WHERE account_id = ${id} AND message_type = 2 ORDER BY id`).forEach(m => { console.log(`     событие: ${m.content}`); check('событие по-русски', !/[a-z]{4,}/.test(m.content.replace(/Aigul|Start|Jeli/g, '')), m.content); });
    const english = rails(`c = Conversation.find_by(account_id: ${id}, display_id: 2); a = c.account; a.update!(locale: 'en')
out = [Conversation.find(c.id).send(:account).locale]
Current.reset; x = Conversation.find(c.id); x.update!(assignee: User.from_email('${staff}'))
Current.executed_by = x.inbox; x = Conversation.find(c.id); x.update!(assignee: a.administrators.first); Current.reset
i = a.inboxes.last
out << ContactInboxWithContactBuilder.new(inbox: i, contact_attributes: {}).send(:contact_name)
out << AgentNotifications::ConversationNotificationsMailer.with(account: a).conversation_assignment(x, a.administrators.first, nil).subject
sleep 3
out << a.messages.where(message_type: :activity).last&.content
a.update!(locale: 'ru')
puts "=> " + out.to_json`);
    console.log(`     английский кабинет: ${JSON.stringify(english)}`);
    check('английский кабинет остался английским', !/[а-яё]/i.test(english.slice(1).join(' ').replace(/Дана Сауле/g, '')), english);
  });
  await step('меню', async () => {
    await go('dashboard'); await menu(); await look('menu');
    for (const name of ['Контакты', 'Отчёты', 'Отчеты', 'Кампании', 'Рассылки']) {
      const item = page.locator('aside').getByText(name, { exact: true }).first();
      if (await item.isVisible().catch(() => false)) { await item.click(); await page.waitForTimeout(900); await look(`menu-${{ Контакты: 'contacts', Кампании: 'campaigns', Рассылки: 'campaigns' }[name] || 'reports'}`); }
    }
    await page.locator('aside').getByText('Настройки', { exact: true }).first().click(); await page.waitForTimeout(900);
    await page.evaluate(() => { const n = document.querySelector('aside nav'); n.scrollTop = n.scrollHeight; }); await look('menu-settings');
    await page.locator('aside').getByText('Каналы', { exact: true }).last().click(); await page.waitForTimeout(1200);
    check('меню закрылось после выбора', await closed()); await look('menu-closed');
    check('«Справки» и ИИ в меню нет', !(await page.locator('aside', { hasText: /Справк|Центр помощи|Капитан|Captain/ }).count()));
    await menu(); await page.locator('aside button', { hasText: 'gmail' }).last().click(); await page.waitForTimeout(500); await look('menu-profile');
  });
  await step('каналы', async () => {
    await go('settings/inboxes/list'); await look('channels');
    const inboxes = sql(`SELECT id, channel_type FROM inboxes WHERE account_id = ${id} ORDER BY id`);
    for (const { id: inbox, channel_type: type } of inboxes) {
      const web = type.includes('Web');
      for (const tab of ['', 'collaborators', 'business-hours', 'csat', 'bot-configuration', ...(web ? ['pre-chat-form', 'configuration'] : [])]) {
        if (web && ['collaborators', 'business-hours', 'csat', 'bot-configuration'].includes(tab)) continue;
        await go(`settings/inboxes/${inbox}/${tab}`, 1500);
        await scroll(`channel-${web ? 'web' : 'tg'}-${tab || 'main'}`);
      }
    }
    await go('settings/inboxes/new'); await scroll('channel-new');
  });
  await step('профиль и остальное', async () => {
    await go('profile/settings'); await scroll('profile', 12);
    await go('inbox-view'); await look('inbox-view');
    await go('contacts'); await look('contacts');
    await go('search'); await look('search');
    await go('settings/general'); await scroll('general');
    await go('settings/canned-response/list'); await look('canned');
    await go('settings/labels/list'); await look('labels');
  });
}
await finish();
