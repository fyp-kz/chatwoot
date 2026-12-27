// Главный путь целиком. Канал приносит connect, остальное у Telegram и чата общее.
import {
  accountOf, change, check, confirm, describe, finish, letter, letters, mail, mark, phone, rails, reply, RUN, seconds, shot, signup, sql, step, until, BUSINESS,
} from './lib.mjs';

// 1: часы работы как есть, 2: сейчас открыто, 3: сейчас закрыто, а кабинет пришёл с казахской рекламы.
const HOURS = [, '', 'open_all_day = true, closed_all_day = false, open_hour = 0, open_minutes = 0, close_hour = 23, close_minutes = 59', 'closed_all_day = true, open_all_day = false'][RUN];
const LANG = RUN === 3 ? 'kk' : 'ru';
const squeeze = text => (text || '').replace(/[\s\\]+/g, '');
export const QUESTION = 'Здравствуйте! Сколько стоит букет роз?';
export const ANSWER = 'Здравствуйте! 15 роз стоят 9000 тенге. Собрать вам букет?';

export const run = async ({ connect, ask, received }) => {
  const email = mail('aigul');
  const labels = { utm_source: 'qa', utm_medium: 'cpc', utm_campaign: `run-${RUN}`, utm_content: 'video', utm_term: 'цветы', lang: LANG };
  const times = {};
  // Когда событие началось и когда человек увидел его итог
  const timed = async (name, fn) => {
    const from = Date.now();
    const value = await fn();
    times[name] = [from - 2000, Date.now() + 2000];
    return value;
  };
  const page = await phone();
  let account;
  let auto;

  const passed = await step('путь пройден', async () => {
    await page.goto(`${process.env.FRONTEND_URL}/app/auth/signup?${new URLSearchParams(labels)}`);
    await page.waitForSelector('#email');
    await shot(page, 'signup');
    mark('форма регистрации открыта');
    await timed('signup_done', () => signup(page, email, `?${new URLSearchParams(labels)}`));
    await shot(page, 'verify');
    mark('кабинет создан');
    const mail = await letter(email);
    const paper = await phone();
    await paper.setContent(mail.HTML);
    await shot(paper, 'letter');
    await paper.context().close();
    mark('письмо пришло');
    await timed('email_confirmed', () => confirm(page, email));
    await shot(page, 'business');
    mark('почта подтверждена, первый вопрос');
    await describe(page);
    await shot(page, 'channels');
    mark('выбор канала');

    account = accountOf(email);
    const { id } = account;
    check('кабинет русский, название и вид бизнеса сохранены', account.locale === 10 && account.name === BUSINESS && account.custom_attributes.business_type === 'shop', account);
    const [owner] = sql(`SELECT name, display_name FROM users WHERE email = '${email}'`);
    check('клиентам видно название бизнеса, а не имя из почты', owner.display_name === BUSINESS, owner);
    const [filled] = sql(`SELECT (SELECT count(*) FROM labels WHERE account_id = ${id}) AS labels,
      (SELECT count(*) FROM canned_responses WHERE account_id = ${id}) AS canned, (SELECT count(*) FROM automation_rules WHERE account_id = ${id}) AS rules`);
    check('наполнение есть сразу после вида бизнеса', filled.labels >= 5 && filled.canned >= 8 && filled.rules >= 3, filled);

    const channel = await timed('channel_connected', () => connect(page));
    await page.waitForSelector('text=Ждём первое сообщение');
    await shot(page, 'waiting');
    mark('канал подключён');
    const [inbox] = await until(() => { const rows = sql(`SELECT id, greeting_enabled, greeting_message, working_hours_enabled, out_of_office_message, timezone FROM inboxes WHERE account_id = ${id}`); return rows.length && rows; });
    check('канал получил приветствие и часы работы', inbox.greeting_enabled && inbox.greeting_message && inbox.working_hours_enabled && inbox.out_of_office_message && inbox.timezone === 'Asia/Tashkent', inbox);
    check(`автоответы на языке рекламы (${LANG})`, /Сәлеметсіз/.test(inbox.greeting_message) === (LANG === 'kk'), inbox.greeting_message);
    if (HOURS) change(`UPDATE working_hours SET ${HOURS} WHERE inbox_id = ${inbox.id}`);

    const customer = await timed('first_message_in', async () => {
      const someone = await ask(page, channel);
      await page.waitForSelector(`text=${QUESTION}`);
      return someone;
    });
    await shot(page, 'message');
    mark('сообщение клиента появилось само');
    // Автоответ не должен подменить собой слова клиента
    auto = await until(() => sql(`SELECT content FROM messages WHERE account_id = ${id} AND message_type = 3 AND content_type = 0 ORDER BY id`)[0], 15);
    await page.waitForTimeout(3500);
    check('после автоответа на экране по-прежнему слова клиента', await page.getByText(QUESTION).isVisible());
    const expected = { 2: [inbox.greeting_message], 3: [inbox.out_of_office_message] }[RUN] || [inbox.greeting_message, inbox.out_of_office_message];
    check(['', 'автоответ ушёл', 'в рабочее время ушло приветствие', 'ночью ушёл ответ «мы закрыты»'][RUN], expected.map(squeeze).includes(squeeze(auto?.content)), { auto, expected });

    await timed('first_reply_out', async () => {
      await page.click('button:has-text("Ответить")');
      await page.waitForURL('**/conversations/**');
      await page.locator('.ProseMirror').waitFor();
      await page.waitForTimeout(1000);
      await shot(page, 'conversation');
      mark('диалог открыт');
      await reply(page, ANSWER);
      check('клиент получил ответ', await received(channel, customer, ANSWER, squeeze(auto?.content), squeeze));
    });
    mark('клиент получил ответ');
    await page.waitForTimeout(1000);
    await shot(page, 'answered');
  });
  check(`путь занял ${seconds().toFixed(0)} с, это меньше двух минут`, seconds() < 120);
  await step('главная кабинета', async () => {
    await page.goto(`${process.env.FRONTEND_URL}/app`);
    await page.waitForURL('**/dashboard');
    const [{ name }] = sql(`SELECT name FROM contacts WHERE account_id = ${account.id}`);
    await page.getByText(name.trim()).filter({ visible: true }).first().waitFor();
    await shot(page, 'home');
  });

  if (passed) {
    const label = await until(() => sql(`SELECT cached_label_list FROM conversations WHERE account_id = ${account.id}`)[0]?.cached_label_list, 10);
    check('правило поставило категорию цены', label === (LANG === 'kk' ? 'баға' : 'цена'), label);
    const report = rails('puts "=> " + Jeli::Funnel.report(from: 1.hour.ago, to: Time.current).to_json');
    const steps = Object.keys(report.totals);
    check('воронка: один кабинет, по одному на каждом шаге', report.accounts.length === 1 && steps.length === 5 && steps.every(name => report.totals[name] === 1), report.totals);
    check('воронка: метки рекламы дошли', JSON.stringify(Object.entries(report.accounts[0].labels).sort()) === JSON.stringify(Object.entries(labels).sort()), report.accounts[0].labels);
    const source = { utm_source: labels.utm_source, utm_medium: labels.utm_medium, utm_campaign: labels.utm_campaign, ...report.totals };
    check('воронка: по рекламе та же одна строка', report.by_source.length === 1 && Object.entries(source).every(([name, value]) => report.by_source[0][name] === value), report.by_source);
    // Кнопка «Старт» приходит раньше и сообщением клиента не считается
    const [asked] = sql(`SELECT created_at FROM messages WHERE account_id = ${account.id} AND content = '${QUESTION}'`);
    check('воронка: первым сообщением взят вопрос клиента', Math.abs(Date.parse(`${asked.created_at}Z`) - Date.parse(report.accounts[0].first_message_in)) < 2, [asked, report.accounts[0]]);
    steps.forEach(name => {
      const at = Date.parse(report.accounts[0][name]);
      check(`воронка: ${name} совпал с прогоном`, times[name] && at >= times[name][0] && at <= times[name][1], [report.accounts[0][name], times[name]]);
    });
  }
  await step('письма без английского', letters);
  await finish();
};
