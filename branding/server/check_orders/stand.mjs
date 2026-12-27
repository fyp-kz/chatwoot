// Вымышленный сервер для готовой сборки кабинета: один канал, два оператора, три заказа. Наружу ничего не отправляет.
// Правила меток, назначения и открытия диалога повторяют контроллеры и app/models/message.rb, но это НЕ настоящий сервер.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const [PUB, PORT = 3198] = process.argv.slice(2);
const entry = JSON.parse(fs.readFileSync(`${PUB}/vite/.vite/manifest.json`))['entrypoints/dashboard.js'];
const clock = () => Math.floor(Date.now() / 1000);
const STATES = [['ждём-одобрения', '#C27803'], ['нужна-замена', '#E02424'], ['согласовано', '#057A55'], ['вопрос-клиента', '#1C64F2']];
const labels = STATES.map(([title, color], i) => ({ id: i + 1, title, color, description: '', show_on_sidebar: true }));
const attribute = { id: 1, attribute_display_name: 'Следующий шаг', attribute_display_type: 'text', attribute_description: 'Одно действие, кто и когда',
  attribute_key: 'next_step', attribute_values: [], attribute_model: 'conversation_attribute' };
const users = Object.fromEntries([[1, 'Гульзар'], [2, 'Данияр']].map(([id, name]) => [id, {
  id, uid: `u${id}@example.test`, name, available_name: name, email: `u${id}@example.test`, account_id: 1, role: id === 1 ? 'administrator' : 'agent', confirmed: true,
  access_token: `op${id}`, pubsub_token: `op${id}`, type: 'user', provider: 'email', ui_settings: {}, custom_attributes: {}, availability_status: 'online', thumbnail: '',
  accounts: [{ id: 1, name: 'Цветы', status: 'active', role: id === 1 ? 'administrator' : 'agent', permissions: [id === 1 ? 'administrator' : 'agent'], availability: 'online', availability_status: 'online', auto_offline: false }] }]));
const account = { id: 1, name: 'Цветы', locale: 'ru', status: 'active', features: { labels: true, custom_attributes: true }, settings: {}, custom_attributes: {} };
const inbox = { id: 1, name: 'Telegram (демо)', channel_type: 'Channel::Telegram', channel_id: 1, enable_auto_assignment: false };

let nextId = 1000;
const files = new Map();
const chats = [];
function say(chat, { content = null, from, isPrivate = false, attachments = [], echo }) {
  const incoming = from === 'customer';
  const sender = incoming ? { ...chat.meta.sender, type: 'contact' } : users[from];
  const message = { id: (nextId += 1), content, inbox_id: 1, conversation_id: chat.id, message_type: incoming ? 0 : 1, content_type: 'text', private: isPrivate, status: 'sent',
    content_attributes: echo ? { client_echo_id: echo } : {}, created_at: clock(), sender, sender_type: incoming ? 'Contact' : 'User', attachments };
  chat.messages.push(message);
  chat.last_non_activity_message = message;
  chat.timestamp = chat.last_activity_at = chat.updated_at = clock();
  // message.rb#reopen_conversation: входящее открывает отложенный и завершённый диалог
  if (incoming) { chat.unread_count += 1; chat.status = 'open'; }
  return message;
}
[[1, 'Алия · A01', 'Здравствуйте! Заказ A01: букет из 15 роз на 17:00. Пришлите, пожалуйста, фото перед доставкой'],
  [2, 'Марат · B02', 'Заказ B02: 9 пионов на 18:00. Если пионов нет, покажите замену'],
  [3, 'Жанна · C03', 'Заказ C03: корзина на юбилей завтра к 10:00']].forEach(([id, name, text]) => {
  const chat = { id, inbox_id: 1, account_id: 1, status: 'open', can_reply: true, muted: false, labels: [], additional_attributes: {}, custom_attributes: {}, unread_count: 0, priority: null,
    uuid: `u${id}`, agent_last_seen_at: 0, assignee_last_seen_at: 0, contact_last_seen_at: 0, created_at: clock(), messages: [],
    meta: { sender: { id, name, type: 'contact', additional_attributes: {}, custom_attributes: {}, thumbnail: '' }, channel: 'Channel::Telegram', assignee: null, hmac_verified: false } };
  chats.push(chat);
  say(chat, { from: 'customer', content: text });
});

const page = user => `<!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"><title>Jeli демо</title><script>
document.cookie='cw_d_session_info='+encodeURIComponent(JSON.stringify({'access-token':'op${user}','token-type':'Bearer',client:'x',expiry:'9999999999',uid:'x'}))+';path=/';
window.chatwootConfig={hostURL:'',helpUrls:{},enabledLanguages:[{name:'Русский',iso_639_1_code:'ru'}],selectedLocale:'ru',allowedLoginMethods:['email']};
window.globalConfig={INSTALLATION_NAME:'Jeli',BRAND_NAME:'Jeli',LOGO:'',LOGO_THUMBNAIL:''};window.browserConfig={browser_name:'Chrome'};window.errorLoggingConfig='';</script>
${entry.css.map(f => `<link rel="stylesheet" href="/vite/${f}">`).join('')}<script type="module" src="/vite/${entry.file}"></script></head><body class="text-slate-600"><div id="app"></div></body></html>`;
const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.woff2': 'font/woff2', '.svg': 'image/svg+xml', '.png': 'image/png' };

http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://localhost:${PORT}`);
  const p = url.pathname;
  const parts = [];
  for await (const part of req) parts.push(part);
  const raw = Buffer.concat(parts);
  const send = (body, type, code = 200) => { res.writeHead(code, { 'content-type': type }); res.end(body); };
  const json = (body, code) => send(JSON.stringify(body), 'application/json', code);
  const form = /multipart/.test(req.headers['content-type']) ? await new Response(raw, { headers: req.headers }).formData() : null;
  const body = !form && raw.length ? JSON.parse(raw) : {};
  const cookie = decodeURIComponent(req.headers.cookie || '').match(/"access-token":"op(\d)"/)?.[1];
  const me = users[String(req.headers['access-token'] || '').slice(2) || cookie || 1];

  // Только для сценария: клиент пишет, проверка читает состояние.
  if (p === '/__customer') return json(say(chats[body.id - 1], { from: 'customer', content: body.text }));
  if (p === '/__state') return json(chats);

  if (p.startsWith('/vite/') || p.startsWith('/files/')) {
    const file = path.join(PUB, path.normalize(p));
    const data = files.get(p) || (file.startsWith(PUB) && fs.existsSync(file) && fs.readFileSync(file));
    return data ? send(data, TYPES[path.extname(p)] || 'application/octet-stream') : json({}, 404);
  }
  if (p.startsWith('/app')) return send(page(url.searchParams.get('operator') || cookie || 1), 'text/html; charset=utf-8');
  if (p === '/auth/validate_token') return json({ payload: { success: true, data: me } });
  if (p === '/api/v1/profile') { Object.assign(me.ui_settings, body.profile?.ui_settings); return json(me); }

  const api = p.replace('/api/v1/accounts/1', '').replace(/\/$/, '');
  if (api === '') return json(account);
  if (api === '/inboxes') return json({ payload: [inbox] });
  if (api === '/agents') return json(Object.values(users));
  if (api === '/labels') return json({ payload: labels });
  if (api === '/custom_attribute_definitions') return json([attribute]);
  if (api === '/cache_keys') return json({ cache_keys: { label: '1', inbox: '1', team: '1' } });
  if (/^\/inboxes\/assignable_agents|^\/assignable_agents/.test(api)) return json({ payload: Object.values(users) });

  const open = chats.filter(c => c.status === (url.searchParams.get('status') || 'open')).filter(c => (url.searchParams.getAll('labels[]').every(l => c.labels.includes(l))));
  const mine = open.filter(c => c.meta.assignee?.id === me.id);
  const free = open.filter(c => !c.meta.assignee);
  const meta = { mine_count: mine.length, assigned_count: open.length - free.length, unassigned_count: free.length, all_count: open.length };
  if (api === '/conversations/meta') return json({ meta });
  if (api === '/conversations') {
    const rows = { me: mine, unassigned: free }[url.searchParams.get('assignee_type')] || open;
    return json({ data: { meta, payload: Number(url.searchParams.get('page') || 1) > 1 ? [] : [...rows].sort((a, b) => b.last_activity_at - a.last_activity_at) } });
  }
  const [, id, action] = api.match(/^\/conversations\/(\d+)\/?(.*)$/) || [];
  const chat = chats[id - 1];
  if (!chat) return json(/teams|agent_bots|macros|campaigns|custom_filters|dashboard_apps|canned/.test(api) ? [] : { payload: [], meta: {} });
  if (!action) return json(chat);
  if (action === 'messages' && req.method === 'GET') return json({ meta: { ...chat.meta, labels: chat.labels, additional_attributes: {}, contact: { payload: chat.meta.sender } }, payload: url.searchParams.get('before') ? [] : chat.messages });
  if (action === 'messages') {
    const get = key => (form ? form.get(key) : body[key]);
    const attributes = form ? JSON.parse(form.get('content_attributes') || '{}') : body.content_attributes;
    const echo = attributes?.client_echo_id;
    const again = chat.messages.find(m => echo && m.content_attributes.client_echo_id === echo);
    if (again) return json(again);
    const attachments = [];
    for (const file of form ? form.getAll('attachments[]') : []) {
      const name = `/files/${(nextId += 1)}.png`;
      files.set(name, Buffer.from(await file.arrayBuffer()));
      attachments.push({ id: nextId, message_id: 0, file_type: 'image', account_id: 1, data_url: name, thumb_url: name, file_size: file.size, extension: 'png' });
    }
    return json({ ...say(chat, { from: me.id, content: get('content') || null, isPrivate: String(get('private')) === 'true', attachments, echo }), echo_id: get('echo_id') });
  }
  if (action === 'labels') { if (req.method === 'POST') chat.labels = body.labels; return json({ payload: chat.labels }); }
  if (action === 'assignments') { chat.meta.assignee = users[body.assignee_id] || null; return json(chat.meta.assignee); }
  if (action === 'custom_attributes') { chat.custom_attributes = body.custom_attributes; return json({ custom_attributes: chat.custom_attributes }); }
  if (action === 'toggle_status') { chat.status = body.status; return json({ payload: { success: true, conversation_id: chat.id, current_status: chat.status, snoozed_until: null } }); }
  if (action === 'update_last_seen') { chat.unread_count = 0; chat.agent_last_seen_at = clock(); return json(chat); }
  return json({ payload: [] });
}).listen(PORT, '127.0.0.1', () => console.log('ready'));
