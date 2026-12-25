// Стенд для справки: браузер ходит на https://app.jeli.kz, но попадает на стенд этой же машины.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import net from 'node:net';
import tls from 'node:tls';
import { chromium } from 'playwright';

const { FRONTEND_URL, STAND_URL, MAIL_URL, TG_URL, OUT, RUNNER_TEMP } = process.env;
export const BASE = FRONTEND_URL;
export const TOKEN = `1234567890:AA${'Example'.repeat(5)}`; // выдуманный, наружу не ходит
export const botFather = (token, name = 'gulzar_primer_bot') => `Done! Congratulations on your new bot. You will find it at t.me/${name}.

Use this token to access the HTTP API:
${token}
Keep your token secure and store it safely.`;

let failures = 0;
export const check = (name, passed) => {
  if (!passed) failures += 1;
  console.log(`${passed ? 'ok  ' : 'FAIL'} ${name}`);
};
export const until = async (fn, seconds = 30) => {
  for (const end = Date.now() + seconds * 1000; Date.now() < end; ) {
    const value = await fn();
    if (value) return value;
    await new Promise(resolve => { setTimeout(resolve, 400); });
  }
  throw new Error(`не дождались: ${fn}`);
};
export const rails = code =>
  execFileSync('docker', ['compose', 'exec', '-T', 'rails', 'bundle', 'exec', 'rails', 'runner', '-'], { input: code })
    .toString().match(/^=> (.*)$/m)?.[1];
/** Клиент пишет боту. */
export const push = async (text, token = TOKEN) => {
  const answer = await fetch(`${TG_URL}/push`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ token, chat_id: 555, text }),
  });
  if (!answer.ok) throw new Error(`webhook ${answer.status}`);
};
/** Что бот отправил клиентам. */
export const sent = async () => (await (await fetch(`${TG_URL}/sent`)).json()).map(row => row.params.text);
/** Самое новое письмо на адрес. */
export const letter = email => until(async () => {
  const { messages } = await (await fetch(`${MAIL_URL}/api/v1/search?query=${encodeURIComponent(`to:${email}`)}`)).json();
  return messages[0] && (await fetch(`${MAIL_URL}/api/v1/message/${messages[0].ID}`)).json();
}, 40);

const stand = new URL(STAND_URL);
const gate = tls.createServer(
  { key: readFileSync(`${RUNNER_TEMP}/app.key`), cert: readFileSync(`${RUNNER_TEMP}/app.pem`) },
  socket => {
    const app = net.connect(Number(stand.port), '127.0.0.1');
    socket.on('error', () => app.destroy());
    app.on('error', () => socket.destroy());
    socket.pipe(app).pipe(socket);
  },
);
await new Promise(resolve => { gate.listen(8443, '127.0.0.1', resolve); });
// Всё остальное в интернете браузеру недоступно.
const browser = await chromium.launch({
  args: ['--host-resolver-rules=MAP app.jeli.kz:443 127.0.0.1:8443, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost'],
});
/** Телефон нового человека: 390 px, плотность 2, русский язык. */
export const phone = async () => {
  const context = await browser.newContext({
    viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, locale: 'ru-RU',
    timezoneId: 'Asia/Tashkent', reducedMotion: 'reduce', ignoreHTTPSErrors: true,
    userAgent: 'Mozilla/5.0 (Linux; Android 16; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/150.0.0.0 Mobile Safari/537.36',
  });
  context.setDefaultTimeout(20000);
  // Кнопка «Поделиться» есть на телефоне, в браузере сервера её нет.
  await context.addInitScript(() => {
    navigator.share = async () => {};
    navigator.canShare = () => true;
  });
  return context.newPage();
};

/** id снимка → что нажать, где это на снимке (проценты) и все слова, которые на нём видны. */
const screens = {};
const words = {};
mkdirSync(`${OUT}/png`, { recursive: true });
const clean = text => text.replace(/\s+/g, ' ').replace(/\s*\(.*[⌘↵].*\)$/, '').trim();
export const read = async locator =>
  clean((await locator.innerText().catch(() => '')) || (await locator.getAttribute('aria-label')) || (await locator.getAttribute('placeholder')) || '');
/** Запомнить слово с экрана, чтобы справка писала его буква в букву. */
export const word = async (name, locator) => {
  words[name] = await read(locator.first());
  console.log(`     ${name}: «${words[name]}»`);
};
/** Снимок. press: кнопка, на которую показываем; from и to: первый и последний видимый кусок. */
export const shot = async (page, id, { press, from, to, name } = {}) => {
  await page.mouse.move(0, 0);
  await page.evaluate(() => document.activeElement?.blur());
  await page.waitForTimeout(900);
  const rect = async locator => (locator ? locator.first().boundingBox() : null);
  const [target, start, end] = [await rect(press), await rect(from), await rect(to)];
  const top = Math.max(0, Math.floor(start ? start.y - 16 : 0));
  const bottom = Math.min(844, Math.ceil(end ? end.y + end.height + 20 : 844));
  const clip = { x: 0, y: top, width: 390, height: bottom - top };
  await page.screenshot({ path: `${OUT}/png/${id}.png`, clip });
  const texts = await page.evaluate(({ y, height }) => {
    const seen = new Set();
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const box = walker.currentNode.parentElement;
      const area = box.getBoundingClientRect();
      if (box.closest('script, style, noscript') || !box.checkVisibility({ visibilityProperty: true, opacityProperty: true })) continue;
      if (area.bottom > y && area.top < y + height && area.right > 0 && area.left < innerWidth) seen.add(walker.currentNode.data.replace(/\s+/g, ' ').trim());
    }
    document.querySelectorAll('input, textarea').forEach(field => {
      const area = field.getBoundingClientRect();
      if (area.bottom > y && area.top < y + height && field.type !== 'password') seen.add(field.value || field.placeholder);
    });
    return [...seen].filter(Boolean);
  }, clip);
  const share = (value, of) => Math.round((value / of) * 10000) / 100;
  screens[id] = {
    press: target ? (name ?? (await read(press.first()))) : '',
    box: target ? [share(target.x, 390), share(target.y - top, clip.height), share(target.width, 390), share(target.height, clip.height)] : null,
    texts,
  };
  check(`снимок ${id}${target ? ` → «${screens[id].press}»` : ''}`, !/chatwoot|captain/i.test(texts.join(' ')) && (!target || (target.y >= top && target.y + target.height <= bottom)));
};
export const scene = async (name, page, fn) => {
  try {
    await fn();
    check(name, true);
  } catch (error) {
    check(`${name}: ${error.message.split('\n').slice(0, 3).join(' | ')}`, false);
    await page.screenshot({ path: `${OUT}/FAIL-${name.replace(/[^\p{L}\d]+/gu, '-')}.png` }).catch(() => {});
  }
};
export const finish = async () => {
  await browser.close();
  gate.close();
  writeFileSync(`${OUT}/screens.json`, `${JSON.stringify({ words, screens }, null, 2)}\n`);
  console.log(`провалов: ${failures}`);
  process.exit(failures ? 1 : 0);
};
