// Посетитель сайта пишет в чат, связь рвётся. Запуск: run.sh. Телефон 390 px, магазин и чат на разных адресах, как у клиента.
import { execFile } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { promisify } from 'node:util';
import zlib from 'node:zlib';
import { chromium } from 'playwright';
import { Link } from './link.mjs';

const { FRONTEND_URL, OUT, MODE, SEED, ONLY = '' } = process.env;
const seed = JSON.parse(readFileSync(SEED));
const target = { host: '127.0.0.1', port: Number(new URL(FRONTEND_URL).port) };
const run = promisify(execFile);
const sleep = ms => new Promise(done => { setTimeout(done, ms); });
const started = Date.now();
const POST = '/api/v1/widget/messages';
const RETRY_AFTER = 5000; // столько не было связи

// Чистый Chatwoot: эти проверки обязаны провалиться, иначе проверка ничего не видит.
const KNOWN = [
  'burst: первые сообщения разом: у каждого один диалог',
  'echo: два номера: в базе ровно 2',
  'echo: один номер, одно сообщение; другой номер, другое',
  'first: первое сообщение без сети, повтор: в базе ровно 1',
  'form: сообщение из формы: в базе ровно 1',
  'lost: ответ пропал вместе со связью, повтор: в базе ровно 1',
  'lost: повтор сразу после ошибки: в базе ровно 1',
  'lost: пропал один ответ: в базе ровно 1',
  'offline: отправленное без сети, повтор: в базе ровно 1',
  'picture: картинка, ответ на которую пропал, выбрана снова: в базе ровно 1',
  'reply: ответ, посланный в мёртвый канал, появился сам',
  'restart: набрано при перезапуске, повтор: в базе ровно 1',
  'restart: принято в миг перезапуска: в базе ровно 1',
];

// Ошибки готового виджета: сервером не лечатся. Строки по исходнику 4.17.1, папка app/javascript/widget.
const DEFECTS = {
  retry_keeps_red: ['Нажал «повторить», сообщение ушло, но красная копия с кнопкой остаётся навсегда. Человек жмёт снова',
    'store/modules/conversation/actions.js:52', "commit('pushMessageToConversation', { ...message, status: 'in_progress' }): тогда :67 заменит её ушедшим"],
  sent_and_failed: ['Ответ потерялся: сообщение дошло и видно, а рядом его красная копия «не ушло»',
    'api/endPoints.js:31 и store/modules/conversation/actions.js:55, :69', 'слать message.echo_id = id: наш сервер по нему узнаёт повтор точно и вернёт его в событии message.created; mutations.js:22 искать временное сообщение по echo_id, а в :69 не ставить failed, если его уже заменили'],
  silent_failure: ['Не ушло: пузырь краснеет, рядом значок без слов. Человек может не понять, что сообщение не дошло',
    'components/UserMessage.vue:166', "рядом со значком вывести errorMessage (вычисляется в :66 и нигде не показан) с role=\"alert\"; в :66 брать перевод и при пустом meta.error"],
  no_auto_retry: ['Связь вернулась, а сообщение само не уходит: ждёт нажатия',
    'helpers/actionCable.js:37', 'в onReconnect по одному повторить сообщения со status failed через sendMessageWithData; только вместе с echo_id'],
  failed_lost_on_reload: ['Неотправленное сообщение пропадает после обновления страницы',
    'store/modules/conversation/actions.js:69', 'держать неотправленные в sessionStorage и возвращать на экран в fetchOldConversations (:126)'],
  endless_sending: ['Сервер молчит: сообщение бледное без срока, ни «ушло», ни «не ушло»',
    'helpers/axios.js:4', 'timeout: 20000, для файлов в sendAttachmentAPI (api/conversation.js) 120000'],
  sync_once: ['После обрыва виджет догоняет ответы одним запросом. Сорвался он, и ответа владельца не видно до обновления страницы',
    'store/modules/conversation/actions.js:167', 'в catch повторить syncLatestMessages через 2, 5 и 15 секунд'],
  no_file_retry: ['Картинка не ушла: кнопки «повторить» у файлов нет, надо выбирать заново, а красная остаётся',
    'components/UserMessage.vue:170', 'убрать v-if="!hasAttachments", хранить attachment во временном сообщении и повторять через sendAttachment с тем же id'],
  form_silent: ['Форма перед чатом: отправка сорвалась, на экране ничего не изменилось',
    'store/modules/conversation/actions.js:27', "в catch emitter.emit(BUS_EVENTS.SHOW_ALERT, { message: перевод COMPONENTS.MESSAGE_BUBBLE.ERROR_MESSAGE })"],
  two_visitors: ['Две вкладки открыты сразу: для сервера это два человека, после обновления одна переписка у посетителя исчезает',
    '../sdk/IFrameHelper.js:156', 'в loaded: если cookie cw_conversation уже появилась и она другая, не затирать её, а открыть iframe заново с ней'],
};

const lines = [];
const seen = {};
const stored = new Map(); // текст → сколько раз лежал в базе, сверяется ещё раз в самом конце
const report = (kind, scenario, text) => {
  lines.push({ kind, id: `${scenario}: ${text}` });
  console.log(`${kind} ${scenario}: ${text}`);
};
const seconds = ms => `${(ms / 1000).toFixed(1)} с`;

// База и сервер

const sql = async query => {
  const { stdout } = await run('docker', ['compose', 'exec', '-T', 'postgres', 'psql', '-qAtX', '-U', 'postgres', '-d', 'chatwoot', '-c',
    `select coalesce(json_agg(t), '[]') from (${query}) t`]);
  return JSON.parse(stdout);
};
const rows = text => sql(`select m.id, m.conversation_id, c.display_id, c.contact_id from messages m join conversations c on c.id = m.conversation_id
  where m.message_type = 0 and (m.content = '${text}' or exists (select 1 from attachments a
    join active_storage_attachments s on s.record_type = 'Attachment' and s.record_id = a.id
    join active_storage_blobs b on b.id = s.blob_id where a.message_id = m.id and b.filename = '${text}')) order by m.id`);
const reply = async (conversation, text) => {
  const answer = await fetch(`${FRONTEND_URL}/api/v1/accounts/1/conversations/${conversation}/messages`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', 'Api-Access-Token': seed.owner },
    body: JSON.stringify({ content: text }),
  });
  if (!answer.ok) throw new Error(`владелец не смог ответить: ${answer.status}`);
};
const until = async (fn, limit = 30_000, pause = 150) => {
  const from = Date.now();
  for (;;) {
    if (await fn()) return Date.now() - from;
    if (Date.now() - from > limit) return null;
    await sleep(pause);
  }
};

// Магазин: обычная страница с кодом чата из кабинета

const shop = http.createServer((req, res) => {
  const { searchParams: query } = new URL(req.url, 'http://shop');
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
  res.end(`<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1"><title>Магазин</title><h1>Куртки</h1>
<script>window.chatwootSettings = { locale: 'ru' };
(function(d,t) { var BASE_URL="http://localhost:${Number(query.get('port'))}"; var g=d.createElement(t),s=d.getElementsByTagName(t)[0];
g.src=BASE_URL+"/packs/js/sdk.js"; g.async=true; s.parentNode.insertBefore(g,s);
g.onload=function(){ window.chatwootSDK.run({ websiteToken: ${JSON.stringify(query.get('token'))}, baseUrl: BASE_URL }) } })(document,"script");</script>`);
});
await new Promise(done => { shop.listen(0, '127.0.0.1', done); });

// Картинка весом около 400 КБ: шум не сжимается
const picture = () => {
  const [width, height] = [300, 450];
  const raw = Buffer.concat(Array.from({ length: height }, () => Buffer.concat([Buffer.from([0]), randomBytes(width * 3)])));
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data]);
    const [size, crc] = [Buffer.alloc(4), Buffer.alloc(4)];
    size.writeUInt32BE(data.length);
    crc.writeUInt32BE(zlib.crc32(body));
    return Buffer.concat([size, body, crc]);
  };
  const head = Buffer.alloc(13);
  head.writeUInt32BE(width, 0);
  head.writeUInt32BE(height, 4);
  head.set([8, 2, 0, 0, 0], 8);
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
};

class Visitor {
  constructor(scenario, context, link, token) {
    Object.assign(this, { scenario, context, link, token });
  }

  async goto(page = null) {
    this.page = page || await this.context.newPage();
    this.chat = this.page.frameLocator('#chatwoot_live_chat_widget');
    await this.page.goto(`http://127.0.0.1:${shop.address().port}/?port=${this.link.port}&token=${this.token}`);
    return this;
  }

  // Дойти до поля ввода (или до формы), откуда бы виджет ни начал: пузырь, непрочитанное, приветствие
  async open(wanted = '#chat-input') {
    const field = this.chat.locator(wanted);
    const ways = [this.chat.locator('button:has(.i-lucide-chevron-right)'), this.chat.locator('.unread-messages button'),
      this.page.locator('.woot-widget-bubble:not(.woot--close)')];
    const opened = await until(async () => {
      if (await field.isVisible()) return true;
      for (const way of ways) {
        if (await way.last().isVisible()) {
          await way.last().click({ timeout: 1000 }).catch(() => {});
          break;
        }
      }
      return until(() => field.isVisible(), 700, 50).then(ms => ms !== null);
    }, 90_000);
    if (opened === null) throw new Error('чат не открылся');
    return this;
  }

  async say(text) {
    const field = this.chat.locator('#chat-input');
    await field.pressSequentially(text, { delay: 30 });
    await field.press('Enter');
    this.at = Date.now();
  }

  async complains() {
    return /не удалось|не отправлено|не ушло/i.test(await this.chat.locator('body').innerText());
  }

  bubbles() {
    return this.chat.locator('.user-message-wrap').evaluateAll(all => all.map(one => ({
      text: one.querySelector('.chat-bubble')?.innerText.trim() || '',
      file: !!one.querySelector('.has-attachment'),
      state: (one.querySelector('.is-failed') && 'failed') || (one.querySelector('.in-progress') && 'sending') || 'sent',
      retry: !!one.querySelector('.is-failed button[title]'),
    })));
  }

  // 'sent', 'failed sent', '' ...
  async state(text) {
    return (await this.bubbles()).filter(one => (text ? one.text === text : one.file)).map(one => one.state).sort().join(' ');
  }

  reaches(text, wanted, limit = 15_000) {
    return until(async () => wanted.includes(await this.state(text)), limit, 50);
  }

  // Среди копий есть ушедшая
  lands(text, limit = 15_000) {
    return until(async () => (await this.state(text)).includes('sent'), limit, 50);
  }

  shows(text, limit = 30_000) {
    return until(() => this.chat.getByText(text, { exact: true }).first().isVisible(), limit, 50);
  }

  // Палец, а не мышь: событие «перестал печатать» и повтор уходят в один миг
  async retry(text) {
    await this.chat.locator('.user-message-wrap', { hasText: text }).locator('.is-failed button[title]').last().tap();
    this.at = Date.now();
  }

  async offline() {
    this.link.cut();
    await this.context.setOffline(true);
  }

  async online() {
    this.link.restore();
    await this.context.setOffline(false);
  }

  attach(name, buffer) {
    this.at = Date.now();
    return this.chat.locator('input[type=file]').setInputFiles({ name, mimeType: 'image/png', buffer });
  }

  shot(name) {
    return this.page.screenshot({ path: `${OUT}/${this.scenario}-${name}.png` }).catch(() => {});
  }
}

const browser = await chromium.launch({ channel: process.env.CHANNEL });
const phone = { viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, locale: 'ru-RU' };

class Case {
  constructor(name) {
    this.name = name;
    this.links = [];
    this.contexts = [];
  }

  text(word) {
    return `${word} ${this.name}`;
  }

  async visitor({ slow, storageState, link, token = seed.site } = {}) {
    const road = link || await new Link(target, { slow }).open();
    if (!link) this.links.push(road);
    const context = await browser.newContext({ ...phone, storageState });
    context.setDefaultTimeout(20_000);
    this.contexts.push(context);
    this.last = new Visitor(this.name, context, road, token);
    return this.last;
  }

  check(name, ok, detail = '') {
    report(ok ? 'PASS' : 'FAIL', this.name, name);
    if (detail || !ok) console.log(`       ${detail || 'нет'}`);
  }

  time(name, ms) {
    console.log(`TIME ${this.name}: ${name}: ${ms === null ? 'не дождались' : seconds(ms)}`);
  }

  // Ровно times раз в базе, и по столько же строк на экране
  async stored(name, text, times = 1) {
    await sleep(500);
    const found = await rows(text);
    stored.set(text, { scenario: this.name, name, count: found.length });
    this.check(`${name}: в базе ровно ${times}`, found.length === times, found.length === times ? '' : `в базе ${found.length}`);
    return found;
  }

  async retried(name, v, text) {
    if ((await v.state(text)).includes('failed')) await v.retry(text);
    const landed = await v.lands(text);
    this.check(`${name}: видно, что ушло`, landed !== null, await v.state(text));
    this.time(name, landed);
    await sleep(700);
    const red = (await v.state(text)).includes('failed');
    this.defect('retry_keeps_red', red, `«${text}» на экране: ${await v.state(text)}`);
    if (red) {
      await v.retry(text); // так сделает и человек
      await sleep(1000);
    }
    await this.stored(name, text);
    await v.shot('retried');
  }

  defect(id, happened, evidence = '') {
    if (happened) {
      seen[id] = true;
      console.log(`       дефект ${id}: ${evidence}`);
    } else console.log(`       дефекта ${id} нет ${evidence}`);
  }

  async finish() {
    await Promise.all(this.contexts.map(context => context.close().catch(() => {})));
    this.links.forEach(link => link.close());
  }
}

// Сценарии

const scenarios = {
  async offline(t) {
    const v = await (await (await t.visitor()).goto()).open();
    const [first, second, third] = ['Привет', 'Есть куртка', 'Какая цена'].map(word => t.text(word));
    await v.say(first);
    t.check('обычное сообщение ушло', await v.reaches(first, ['sent']) !== null);
    t.time('обычная отправка', Date.now() - v.at);
    await v.offline();
    await v.say(second);
    t.check('без сети видно, что не ушло, и есть кнопка повторить', await v.reaches(second, ['failed']) !== null && (await v.bubbles()).at(-1).retry);
    t.time('стало видно, что не ушло', Date.now() - v.at);
    await v.shot('failed');
    t.defect('silent_failure', !await v.complains(), 'на экране нет слов об ошибке, снимок offline-failed');
    await sleep(RETRY_AFTER);
    await v.online();
    await sleep(6000);
    t.defect('no_auto_retry', await v.state(second) === 'failed', 'через 6 с после возврата связи всё ещё не ушло');
    await t.retried('отправленное без сети, повтор', v, second);
    await v.offline();
    await v.say(third);
    await v.reaches(third, ['failed']);
    await v.online();
    await v.page.reload();
    await v.open();
    await v.shows(second);
    t.defect('failed_lost_on_reload', await v.state(third) === '' && !(await rows(third)).length, `«${third}» нет ни на экране, ни в базе`);
  },

  // Самое первое сообщение: диалога ещё нет
  async first(t) {
    const v = await (await (await t.visitor()).goto()).open();
    const text = t.text('Есть размер М');
    await v.offline();
    await v.say(text);
    t.check('без сети видно, что не ушло', await v.reaches(text, ['failed']) !== null, await v.state(text));
    await sleep(RETRY_AFTER);
    await v.online();
    await t.retried('первое сообщение без сети, повтор', v, text);
  },

  async lost(t) {
    const v = await (await (await t.visitor()).goto()).open();
    await v.say(t.text('Привет'));
    await v.reaches(t.text('Привет'), ['sent']);

    const slow = t.text('Адрес');
    let lost = v.link.once(POST, { lose: true });
    await v.say(slow);
    await lost;
    await v.offline();
    await v.reaches(slow, ['failed']);
    await sleep(RETRY_AFTER);
    await v.online();
    await v.reaches(slow, ['failed sent'], 6000);
    t.defect('sent_and_failed', await v.state(slow) === 'failed sent', `на экране «${await v.state(slow)}», снимок lost-both`);
    await v.shot('both');
    await t.retried('ответ пропал вместе со связью, повтор', v, slow);

    const auto = t.text('Размер');
    lost = v.link.once(POST, { lose: true });
    await v.say(auto);
    await lost;
    await sleep(1500);
    const tries = v.link.posts.filter(post => post.body.includes(auto)).length;
    console.log(`       браузер сам отправил ${tries} раз`);
    await t.retried('пропал один ответ', v, auto);

    const quick = t.text('Цвет');
    const found = v.link.lose(POST);
    await v.say(quick);
    await until(async () => (await v.state(quick)).includes('failed'), 10_000, 20);
    found();
    await t.retried('повтор сразу после ошибки', v, quick);

    const same = t.text('Да');
    await v.say(same);
    await v.reaches(same, ['sent']);
    await sleep(1100);
    await v.say(same);
    await sleep(6500); // виджет успел сообщить «перестал печатать»
    await v.say(same);
    await v.reaches(same, ['sent sent sent']);
    await t.stored('то же слово, набранное три раза нарочно', same, 3);
    await reply((await rows(same))[0].display_id, t.text('Точно?'));
    await v.shows(t.text('Точно?'));
    await v.say(same);
    await v.reaches(same, ['sent sent sent sent']);
    await t.stored('то же слово в ответ на вопрос владельца', same, 4);
  },

  // Договор для виджета: с номером echo_id повтор узнаётся точно, без догадок.
  async echo(t) {
    const page = await (await fetch(`${FRONTEND_URL}/widget?website_token=${seed.site}`)).text();
    const auth = page.match(/window\.authToken = '([^']+)'/)[1];
    const text = t.text('Номер');
    const send = echo => fetch(`${FRONTEND_URL}${POST}?website_token=${seed.site}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Auth-Token': auth },
      body: JSON.stringify({ message: { content: text, echo_id: echo, timestamp: String(Math.random()) } }),
    }).then(answer => answer.json());
    const [one, two, other] = [await send('a'), await send('a'), await send('b')];
    t.check('один номер, одно сообщение; другой номер, другое', one.id === two.id && other.id !== one.id, `${one.id} ${two.id} ${other.id}`);
    await t.stored('два номера', text, 2);
  },

  // Много новых посетителей шлют по три первых сообщения разом: каждому один диалог.
  async burst(t) {
    const texts = [0, 1, 2].map(i => t.text(`Залп${i}`));
    const people = await Promise.all(Array.from({ length: 8 }, async () => {
      const page = await (await fetch(`${FRONTEND_URL}/widget?website_token=${seed.form}`)).text();
      return page.match(/window\.authToken = '([^']+)'/)[1];
    }));
    for (const auth of people) {
      const answers = await Promise.all(texts.map(content => fetch(`${FRONTEND_URL}${POST}?website_token=${seed.form}`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Auth-Token': auth },
        body: JSON.stringify({ message: { content, timestamp: new Date().toString() } }),
      })));
      if (!answers.every(answer => answer.ok)) throw new Error(`сервер отказал: ${answers.map(answer => answer.status)}`);
    }
    const found = await Promise.all(texts.map((text, i) => t.stored(`залп, сообщение ${i + 1}`, text, people.length)));
    const chats = new Set(found.flat().map(row => row.conversation_id)).size;
    t.check('первые сообщения разом: у каждого один диалог', chats === people.length, `посетителей ${people.length}, диалогов ${chats}`);
  },

  async silence(t) {
    const v = await (await (await t.visitor()).goto()).open();
    const [first, second, answer] = ['Привет', 'Вы тут', 'Да, тут'].map(word => t.text(word));
    await v.say(first);
    await v.reaches(first, ['sent']);
    const [{ display_id: chat }] = await rows(first);
    v.link.mute();
    await v.say(second);
    await reply(chat, answer);
    await sleep(25_000);
    t.defect('endless_sending', await v.state(second) === 'sending', `через ${seconds(Date.now() - v.at)} без ответа сообщение всё ещё «отправляется», снимок silence-sending`);
    await v.shot('sending');
    v.link.restore();
    const back = Date.now();
    t.check('ответ владельца появился сам', await v.shows(answer, 45_000) !== null);
    t.time('ответ владельца после возврата связи', Date.now() - back);
    await v.reaches(second, ['failed', 'sent'], 10_000);
    await t.retried('отправленное в тишину, повтор', v, second);
  },

  async reply(t) {
    const v = await (await (await t.visitor()).goto()).open();
    const [first, second, one, two] = ['Привет', 'Ещё вопрос', 'Ответ без сети', 'Ответ мимо'].map(word => t.text(word));
    await v.say(first);
    await v.reaches(first, ['sent']);
    const [{ display_id: chat }] = await rows(first);
    await v.offline();
    await reply(chat, one);
    await sleep(8000);
    await v.online();
    const back = Date.now();
    t.check('ответ, посланный без связи, появился сам', await v.shows(one, 45_000) !== null);
    t.time('ответ после возврата связи', Date.now() - back);
    await until(() => v.chat.getByText(one, { exact: true }).count(), 5000);
    await sleep(3000);
    // Живой канал умер молча, а запросы идут. Посетитель успевает написать до того, как канал поднимется.
    v.link.deafen();
    await reply(chat, two);
    await sleep(1000);
    await v.say(second);
    await v.reaches(second, ['sent']);
    const wrote = Date.now();
    t.check('ответ, посланный в мёртвый канал, появился сам', await v.shows(two, 45_000) !== null);
    t.time('ответ в мёртвый канал', Date.now() - wrote);
    await v.shot('end');
    t.check('каждый ответ на экране один раз', await v.chat.getByText(one, { exact: true }).count() === 1 && await v.chat.getByText(two, { exact: true }).count() <= 1);
    await t.stored('вопрос при мёртвом канале', second);
    const three = t.text('Ответ без догонки');
    await v.offline();
    await reply(chat, three);
    await sleep(8000);
    const torn = v.link.once(POST, { method: 'GET', lose: true });
    await v.online();
    await torn;
    const caught = await v.shows(three, 12_000);
    t.defect('sync_once', caught === null, `«${three}» есть в базе, на экране ${caught === null ? 'нет' : 'есть'}`);
    await v.page.reload();
    await v.open();
    t.check('после обновления страницы видны все ответы', (await Promise.all([one, two, three].map(text => v.shows(text)))).every(ms => ms !== null));
  },

  async comeback(t) {
    const v = await (await (await t.visitor()).goto()).open();
    const [first, second, third, one, two] = ['Привет', 'После обновления', 'На другой день', 'Здравствуйте', 'Пока вас не было'].map(word => t.text(word));
    await v.say(first);
    await v.reaches(first, ['sent']);
    const [{ display_id: chat }] = await rows(first);
    await reply(chat, one);
    t.check('ответ владельца виден сразу', await v.shows(one) !== null);
    await v.page.reload();
    await v.open();
    t.check('после обновления та же переписка', await v.shows(first) !== null && await v.shows(one) !== null);
    await v.say(second);
    await v.reaches(second, ['sent']);
    const storageState = await v.context.storageState();
    await v.context.close();
    await sleep(2500); // виджет сравнивает время до секунды: ответ в ту же секунду считает прочитанным
    await reply(chat, two);
    const later = await (await t.visitor({ storageState, link: v.link })).goto();
    await later.page.locator('.woot-widget-bubble').first().waitFor();
    t.check('вернулся: непрочитанный ответ виден до открытия чата', await later.shows(two) !== null);
    await later.shot('unread');
    await later.open();
    const history = await Promise.all([first, second, one, two].map(text => later.shows(text)));
    t.check('вернулся: вся переписка на месте', history.every(ms => ms !== null));
    await later.say(third);
    await later.reaches(third, ['sent']);
    const found = [...await rows(first), ...await t.stored('после обновления', second), ...await t.stored('после возвращения', third)];
    t.check('всё в одном диалоге', new Set(found.map(row => row.conversation_id)).size === 1);
  },

  async tabs(t) {
    const a = await (await (await t.visitor()).goto()).open();
    const b = new Visitor(t.name, a.context, a.link, a.token);
    await (await b.goto()).open();
    const [left, right, answer] = ['Левая', 'Правая', 'Ответ обеим'].map(word => t.text(word));
    a.link.together(POST, 2);
    await Promise.all([a.say(left), b.say(right)]);
    await Promise.all([a.reaches(left, ['sent']), b.reaches(right, ['sent'])]);
    const found = [...await t.stored('левая вкладка', left), ...await t.stored('правая вкладка', right)];
    t.check('первые сообщения из двух вкладок в одном диалоге', new Set(found.map(row => row.conversation_id)).size === 1);
    t.check('вкладки видят сообщения друг друга', await a.shows(right, 10_000) !== null && await b.shows(left, 10_000) !== null);
    await Promise.all([...new Set(found.map(row => row.display_id))].map((chat, i) => reply(chat, i ? t.text('Ответ второй') : answer)));
    t.check('ответ владельца виден в обеих', await a.shows(answer, 15_000) !== null && await b.shows(answer, 15_000) !== null);
    await a.shot('left');

    const one = await t.visitor();
    const two = new Visitor(t.name, one.context, one.link, one.token);
    await Promise.all([one.goto(), two.goto()]);
    await one.open();
    await two.open();
    const texts = [t.text('Первая сразу'), t.text('Вторая сразу')];
    await one.say(texts[0]);
    await two.say(texts[1]);
    await Promise.all([one.reaches(texts[0], ['sent']), two.reaches(texts[1], ['sent'])]);
    const people = new Set([...await rows(texts[0]), ...await rows(texts[1])].map(row => row.contact_id)).size;
    await one.page.reload();
    await one.open();
    const left_ = (await Promise.all(texts.map(text => one.shows(text, 5000)))).filter(ms => ms !== null).length;
    t.defect('two_visitors', people === 2 && left_ === 1, `посетителей в базе ${people}, после обновления видно ${left_} сообщение из 2`);
  },

  // Slow 3G: 400 кбит/с, ответ за 400 мс
  async slow(t) {
    const v = await t.visitor({ slow: { delay: 200, speed: 50_000 } });
    const from = Date.now();
    await v.goto();
    await v.page.locator('.woot-widget-bubble').first().waitFor({ timeout: 90_000 });
    t.time('кнопка чата появилась', Date.now() - from);
    await v.open();
    t.time('можно писать', Date.now() - from);
    const [first, second, answer] = ['Здравствуйте', 'Сколько стоит', 'Пять тысяч'].map(word => t.text(word));
    await v.say(first);
    const now = await v.reaches(first, ['sending'], 1000);
    t.check('сразу видно, что отправляется', now !== null);
    await v.shot('sending');
    await v.say(second);
    await v.reaches(second, ['sent']);
    t.time('отправка', Date.now() - v.at);
    await v.reaches(first, ['sent']);
    const found = [...await t.stored('первое', first), ...await t.stored('второе сразу за ним', second)];
    t.check('два быстрых первых сообщения в одном диалоге', new Set(found.map(row => row.conversation_id)).size === 1);
    const asked = Date.now();
    await reply(found.at(-1).display_id, answer);
    t.check('ответ владельца появился сам', await v.shows(answer) !== null);
    t.time('ответ владельца', Date.now() - asked);
    await v.attach('slow.png', picture());
    await v.reaches('', ['sent'], 40_000);
    t.time('картинка 400 КБ', Date.now() - v.at);
    await t.stored('картинка', 'slow.png');
  },

  async picture(t) {
    const v = await (await (await t.visitor()).goto()).open();
    await v.say(t.text('Привет'));
    await v.reaches(t.text('Привет'), ['sent']);
    const [cut, lost] = [picture(), picture()];
    const torn = v.link.once(POST, { cutAt: 100_000 });
    await v.attach('cut.png', cut);
    await torn;
    t.check('загрузка порвалась: видно, что не ушло', await v.reaches('', ['failed']) !== null);
    await v.shot('failed');
    t.defect('no_file_retry', !(await v.bubbles()).at(-1).retry, 'у картинки нет кнопки, снимок picture-failed');
    t.check('обрывок в базу не попал', (await rows('cut.png')).length === 0);
    await sleep(2000);
    v.link.restore();
    await v.attach('cut.png', cut);
    t.check('выбрал картинку снова: ушла', await v.reaches('', ['failed sent']) !== null, await v.state(''));
    await t.stored('порванная картинка', 'cut.png');
    const found = v.link.lose(POST);
    await v.attach('lost.png', lost);
    await until(async () => (await v.state('')).split('failed').length > 2, 15_000);
    found();
    await v.attach('lost.png', lost);
    await sleep(3000);
    await t.stored('картинка, ответ на которую пропал, выбрана снова', 'lost.png');
  },

  async form(t) {
    const v = await (await (await t.visitor({ token: seed.form })).goto()).open('textarea[name=message]');
    const text = t.text('Хочу куртку');
    const found = v.link.lose('/api/v1/widget/conversations');
    await v.chat.locator('textarea[name=message]').fill(text);
    await v.chat.locator('form button.w-full').tap();
    await sleep(3000);
    await v.shot('silent');
    t.defect('form_silent', await v.chat.locator('textarea[name=message]').isVisible() && !await v.complains(), 'форма на месте, слов об ошибке нет, снимок form-silent');
    found();
    if (await v.chat.locator('textarea[name=message]').isVisible()) await v.chat.locator('form button.w-full').tap();
    t.check('нажал снова: сообщение видно в чате', await v.shows(text) !== null);
    await t.stored('сообщение из формы', text);
  },
};

// Последним и без соседей: сервер один на всех
async function restart(t) {
  const v = await (await (await t.visitor()).goto()).open();
  const [first, second, third, answer] = ['Привет', 'Набирал при перезапуске', 'Послал в миг перезапуска', 'Мы снова тут'].map(word => t.text(word));
  const compose = (...args) => run('docker', ['compose', ...args]);
  let kills = 0;
  const kill = async () => {
    kills += 1;
    const { stdout } = await run('docker', ['compose', 'logs', '--no-color', '--no-log-prefix', 'rails'], { maxBuffer: 2 ** 28 });
    writeFileSync(`${OUT}/rails-${kills}.log`, stdout);
    await compose('kill', 'rails');
  };
  const boot = async () => {
    await compose('up', '-d', '--no-build', '--force-recreate', 'rails');
    const from = Date.now();
    if (await until(() => fetch(`${FRONTEND_URL}/health`, { signal: AbortSignal.timeout(2000) }).then(res => res.ok, () => false), 120_000) === null) throw new Error('сервер не поднялся');
    t.time('сервер поднимался', Date.now() - from);
  };
  await v.say(first);
  await v.reaches(first, ['sent']);
  const [{ display_id: chat }] = await rows(first);

  const field = v.chat.locator('#chat-input');
  await field.pressSequentially(second.slice(0, 10), { delay: 30 });
  await kill();
  await v.say(second.slice(10));
  t.check('сервер упал, пока набирал: видно, что не ушло', await v.reaches(second, ['failed']) !== null, await v.state(second));
  await boot();
  await t.retried('набрано при перезапуске, повтор', v, second);

  const lost = v.link.once(POST, { lose: true });
  await v.say(third);
  await lost;
  await kill();
  await sleep(2000);
  await boot();
  const back = Date.now();
  await reply(chat, answer);
  t.check('ответ владельца после перезапуска появился сам', await v.shows(answer, 60_000) !== null);
  t.time('ответ после перезапуска', Date.now() - back);
  await v.shot('after');
  await t.retried('принято в миг перезапуска', v, third);
}

const play = async (name, fn) => {
  if (ONLY && !ONLY.split(',').includes(name)) return;
  const t = new Case(name);
  const from = Date.now();
  try {
    await fn(t);
  } catch (error) {
    t.check('сценарий дошёл до конца', false, error.message.split('\n').slice(0, 3).join(' '));
    await t.last?.shot('error');
    console.log(`       на экране: ${JSON.stringify(await t.last?.bubbles().catch(() => null))}`);
  }
  await t.finish();
  t.time('весь сценарий', Date.now() - from);
};

const queue = Object.entries(scenarios);
await Promise.all(Array.from({ length: 4 }, async () => {
  while (queue.length) await play(...queue.shift());
}));
await play('restart', restart);
await browser.close();
shop.close();

for (const [text, { scenario, name, count }] of stored) {
  const { length } = await rows(text);
  if (length !== count) report('FAIL', scenario, `${name}: стало ${length}, было ${count}`);
}
const order = kind => lines.filter(line => line.kind === kind).map(line => line.id).sort();
const failed = order('FAIL');
console.log('\nОСТАЛОСЬ В ГОТОВОМ ВИДЖЕТЕ');
Object.entries(DEFECTS).forEach(([id, [what, where, change]]) => {
  console.log(`${seen[id] ? 'DEFECT' : 'НЕ ВИДЕН'} ${id}: ${what}\n       ${where}\n       ${change}`);
});
console.log(`\nИТОГО ${MODE}: PASS ${order('PASS').length}, FAIL ${failed.length}, DEFECT ${Object.keys(seen).length}, сценарии ${seconds(Date.now() - started)}`);
failed.forEach(id => console.log(`  FAIL ${id}`));
const wanted = MODE === 'stock' && !ONLY ? [...KNOWN].sort() : [];
process.exitCode = JSON.stringify(failed) === JSON.stringify(wanted) ? 0 : 1;
