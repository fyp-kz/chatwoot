// Общее для проверок главного пути: телефон 390 px, письма, фальшивый Telegram, снимки и запреты на каждом экране.
// Проверка падает от ошибки JS на странице, ответа 5xx, горизонтальной прокрутки и английских слов на экране.
import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { appendFileSync, mkdirSync } from 'node:fs';
import { chromium } from 'playwright';

export const { FRONTEND_URL: BASE, MAIL_URL, TG_URL, OUT } = process.env;
export const PASSWORD = `Aa1!${randomBytes(9).toString('hex')}`;
export const RUN = Number(process.env.CHECK.match(/-(\d)$/)?.[1] || 1);
export const BUSINESS = 'Гүлзар цветы';
mkdirSync(OUT, { recursive: true });

let failures = 0;
export const check = (name, passed, got) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}${passed || got === undefined ? '' : `: ${JSON.stringify(got).slice(0, 600)}`}`);
  return passed;
};
const once = new Set();
const fail = text => once.has(text) || (once.add(text), check(text, false));

const t0 = Date.now();
let last = t0;
export const mark = name => {
  const now = Date.now();
  console.log(`     ${((now - last) / 1000).toFixed(1).padStart(5)} с · ${name} · всего ${((now - t0) / 1000).toFixed(1)} с`);
  last = now;
  return now;
};
export const seconds = () => (Date.now() - t0) / 1000;
export const until = async (fn, limit = 30) => {
  for (const end = Date.now() + limit * 1000; Date.now() < end; ) {
    const value = await fn();
    if (value) return value;
    await new Promise(resolve => { setTimeout(resolve, 300); });
  }
  return null;
};

// База и приложение стенда
const compose = (args, input) => execFileSync('docker', ['compose', 'exec', '-T', ...args], { input, stdio: ['pipe', 'pipe', 'inherit'] }).toString();
export const sql = query =>
  compose(['postgres', 'psql', '-U', 'postgres', '-d', 'chatwoot', '-v', 'ON_ERROR_STOP=1', '-qAt', '-c', `SELECT row_to_json(q) FROM (${query}) q`])
    .trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
export const change = query => compose(['postgres', 'psql', '-U', 'postgres', '-d', 'chatwoot', '-v', 'ON_ERROR_STOP=1', '-qc', query]);
export const rails = code => JSON.parse(compose(['rails', 'bundle', 'exec', 'rails', 'runner', '-'], code).match(/^=> (.*)$/m)[1]);
// Счётчики частоты: все проверки идут с одного адреса.
export const resetLimits = () =>
  compose(['redis', 'sh', '-c', 'export REDISCLI_AUTH="$REDIS_PASSWORD"; redis-cli --scan --pattern "*rack::attack*" | xargs -r redis-cli del >/dev/null']);

export const push = async (token, text, chat = 555) => {
  const answer = await fetch(`${TG_URL}/push`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token, chat_id: chat, text }),
  });
  if (!answer.ok) throw new Error(`webhook ${answer.status}: ${await answer.text()}`);
};
export const sentBy = async token =>
  (await (await fetch(`${TG_URL}/sent`)).json()).filter(row => row.token === token).map(row => row.params.text);
// Ждёт письмо номер count и отдаёт самое новое.
export const letter = async (email, subject = 'Подтвердите почту', count = 1) => {
  const found = await until(async () => {
    const query = encodeURIComponent(`to:${email} subject:"${subject}"`);
    const { messages } = await (await fetch(`${MAIL_URL}/api/v1/search?query=${query}`)).json();
    return messages.length >= count && messages[0];
  }, 40);
  if (!found) throw new Error(`письма «${subject}» номер ${count} нет`);
  const { HTML, Subject } = await (await fetch(`${MAIL_URL}/api/v1/message/${found.ID}`)).json();
  return { HTML, Subject, link: HTML.match(/href="([^"]*_token=[^"]*)"/)?.[1].replaceAll('&amp;', '&') };
};

// Имена собственные и то, что человек увидит в самом Telegram.
const NAMES = /\b(Jeli|Telegram|BotFather|WhatsApp|Instagram|Gmail|Mail|Start|Done|API|Token|HTTP|bot|body|Dana|kz)\b|_bot/g;
export const allow = new Set(['Done! Congratulations on your new bot…']);
// Почта человека. Имя владельца кабинет берёт из неё: «Aigul Start…».
export const mail = name => {
  const local = `${name}.t${Date.now().toString(36)}`;
  local.split('.').forEach(part => { allow.add(part); allow.add(part[0].toUpperCase() + part.slice(1)); });
  return `${local}@gmail.com`;
};
const english = page =>
  page.evaluate(() => {
    const seen = [];
    const add = text => text?.trim() && seen.push(text.trim());
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const box = walker.currentNode.parentElement;
      // Рисунки переписки с BotFather английские нарочно: он так и отвечает.
      if (!box.closest('script, style, noscript, pre, code, [role=img]') && box.checkVisibility({ visibilityProperty: true, opacityProperty: true }))
        add(walker.currentNode.data);
    }
    document.querySelectorAll('[placeholder], [data-placeholder], [aria-label], [title], [alt]').forEach(item => {
      if (item.closest('code, pre') || !item.checkVisibility({ visibilityProperty: true })) return;
      ['placeholder', 'data-placeholder', 'aria-label', 'title', 'alt'].forEach(name => add(item.getAttribute(name)));
    });
    return [...new Set(seen)];
  });
const words = text => {
  let rest = text.replace(/\S+@\S+|https?:\/\/\S+|\/\w+/g, ' ');
  allow.forEach(value => { rest = rest.replaceAll(value, ' '); });
  return rest.replace(NAMES, ' ').match(/[A-Za-z]{2,}/g);
};

let shots = 0;
export const shot = async (page, name) => {
  await page.waitForTimeout(400);
  shots += 1;
  const file = `${String(shots).padStart(2, '0')}-${name}`;
  await page.screenshot({ path: `${OUT}/${file}.png` });
  const wide = await page.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
  if (wide > 0) fail(`${file}: шире экрана на ${wide} px`);
  const texts = await english(page);
  appendFileSync(`${OUT}/texts.md`, `\n## ${file} · ${page.url().replace(BASE, '')}\n${texts.join('\n')}\n`);
  texts.filter(words).forEach(text => fail(`английский на экране: «${text.slice(0, 120)}» (${file})`));
};

// Все письма прогона: и тема, и видимый текст.
export const letters = async () => {
  const { messages } = await (await fetch(`${MAIL_URL}/api/v1/messages?limit=200`)).json();
  if (!messages.length) throw new Error('писем нет');
  const page = await phone();
  for (const { ID, Subject } of messages) {
    const { HTML, Text } = await (await fetch(`${MAIL_URL}/api/v1/message/${ID}`)).json();
    await page.setContent(HTML || `<pre></pre><p>${Text}</p>`);
    const texts = [Subject, ...(await english(page))];
    console.log(`     письмо: ${Subject}`);
    texts.filter(words).forEach(text => fail(`английский в письме «${Subject}»: «${text.slice(0, 120)}»`));
  }
  await page.context().close();
};

let browser;
// Новый человек или новое устройство. Окна, открытые из страницы, тоже под присмотром.
export const phone = async (options = {}) => {
  browser ||= await chromium.launch();
  const context = await browser.newContext({
    viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, locale: 'ru-RU', timezoneId: 'Asia/Tashkent', ...options,
  });
  context.setDefaultTimeout(20000);
  context.on('weberror', error => fail(`ошибка JS: ${error.error().stack?.slice(0, 300) || error.error()}`));
  context.on('response', answer => answer.status() >= 500 && fail(`${answer.status()} ${answer.request().method()} ${new URL(answer.url()).pathname}`));
  context.on('console', line => line.type() === 'error' && console.log(`     консоль: ${line.text().slice(0, 160)} ${line.location().url.replace(BASE, '').split('?')[0]}`));
  return context.newPage();
};
export const step = async (name, fn) => {
  try {
    await fn();
    check(name, true);
  } catch (error) {
    check(`${name}: ${error.message.split('\n').slice(0, 4).join(' | ')}`, false);
    for (const context of browser?.contexts() || [])
      for (const page of context.pages()) await shot(page, 'FAIL').catch(() => {});
    return false;
  }
  return true;
};
export const finish = async () => {
  await browser?.close();
  console.log(`провалов: ${failures}`);
  process.exitCode = failures ? 1 : 0;
};

// Шаги пути
export const fillSignup = async (page, email, password = PASSWORD) => {
  await page.fill('#email', email);
  await page.fill('#password', password);
  await page.click('[data-testid=submit_button]');
};
export const signup = async (page, email, query = '') => {
  await page.goto(`${BASE}/app/auth/signup${query}`);
  await fillSignup(page, email);
  await page.waitForURL('**/verify-email');
};
export const confirm = async (page, email, count = 1) => {
  await page.goto((await letter(email, undefined, count)).link);
  await page.waitForURL('**/onboarding');
  await page.waitForSelector('#business-name');
};
export const describe = async (page, type = 'Магазин', name = BUSINESS) => {
  await page.fill('#business-name', name);
  await page.click(`label:has-text("${type}")`);
  await page.click('button[type=submit]');
  await page.waitForURL('**/inbox-setup');
  await page.waitForSelector('button:has-text("Telegram")');
};
export const login = async (page, email, password = PASSWORD) => {
  await page.goto(`${BASE}/app/login`);
  await page.fill('[data-testid=email_input]', email);
  await page.fill('[data-testid=password_input]', password);
  await page.click('[data-testid=submit_button]');
};
export const connectBot = async (page, text) => {
  await page.fill('#bot-message', text);
  await page.click('form button[type=submit]');
};
export const botFather = token => `Done! Congratulations on your new bot. You will find it at t.me/shop_bot.
Use this token to access the HTTP API:
${token}
Keep your token secure and store it safely.`;
export const newBot = () => {
  const id = `77${String(Date.now()).slice(-8)}`;
  allow.add(`jeli_${id}_bot`);
  return { token: `${id}:AAF_${randomBytes(16).toString('hex')}`, name: `jeli_${id}_bot` };
};
export const reply = async (page, text) => {
  await page.locator('.ProseMirror').click();
  await page.keyboard.type(text);
  await page.locator('.right-wrap button[type=submit]').click();
};
// locale 10 в базе это русский
export const accountOf = email =>
  sql(`SELECT a.id, a.name, a.locale, a.custom_attributes FROM accounts a JOIN account_users m ON m.account_id = a.id JOIN users u ON u.id = m.user_id WHERE u.email = '${email}'`)[0];
