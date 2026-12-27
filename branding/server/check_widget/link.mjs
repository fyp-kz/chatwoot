// Связь посетителя: прокси между браузером и сервером, которую можно порвать. Ошибки настоящие, браузер ничего не подменяет.
import http from 'node:http';
import net from 'node:net';
import zlib from 'node:zlib';

export class Link {
  down = false; // соединения рвутся сразу
  silent = false; // пакеты уходят в пустоту, никто не отвечает
  posts = []; // что дошло до прокси: для «браузер сам повторил запрос»
  #rules = [];
  #sockets = new Set();
  #live = new Set();

  constructor(target, { slow } = {}) {
    this.target = target;
    this.slow = slow;
    this.http = http.createServer((req, res) => this.#request(req, res));
    this.http.keepAliveTimeout = 60_000;
    this.http.on('upgrade', (req, socket, head) => this.#upgrade(req, socket, head));
    this.http.on('connection', socket => {
      if (this.down) return socket.destroy();
      this.#sockets.add(socket);
      socket.on('error', () => {}).on('close', () => this.#sockets.delete(socket));
      return null;
    });
  }

  async open() {
    const listen = server => new Promise(done => { server.listen(0, '127.0.0.1', () => done(server.address().port)); });
    this.port = await listen(this.http);
    if (this.slow) this.port = await listen(this.narrow = narrow(this.port, this.slow));
    return this;
  }

  close() {
    this.cut();
    this.http.close();
    this.narrow?.close();
  }

  // Сервер дважды принял, ответы пропали, дальше запросы не доходят, пока не вызвана возвращённая функция.
  // Дважды, потому что после обрыва Chrome сам повторяет запрос, иногда десятки раз подряд.
  lose(path) {
    const rule = { path, lose: true, always: true, left: 2, fired: () => {} };
    this.#rules.push(rule);
    return () => { this.#rules.splice(this.#rules.indexOf(rule), 1); };
  }

  // Одноразовое правило для ближайшего подходящего запроса (POST, если не указан method): { lose } ответ потерян · { cutAt } загрузка порвана.
  once(path, action) {
    return new Promise(fired => { this.#rules.push({ path, ...action, fired }); });
  }

  // Следующие count запросов уйдут на сервер одновременно.
  together(path, count) {
    let left = count;
    let go;
    const all = new Promise(done => { go = done; });
    const hold = () => { left -= 1; if (!left) go(); return all; };
    for (let i = 0; i < count; i += 1) this.once(path, { hold });
  }

  cut() {
    this.down = true;
    this.#sockets.forEach(socket => socket.destroy());
  }

  mute() {
    this.silent = true;
  }

  restore() {
    // После тишины старые соединения мертвы: телефон открывает новые.
    if (this.silent) this.#sockets.forEach(socket => socket.destroy());
    this.down = false;
    this.silent = false;
  }

  // Живой канал умер незаметно, обычные запросы идут: телефон перешёл с Wi-Fi на мобильную сеть.
  deafen() {
    this.#live.forEach(pair => { pair.deaf = true; });
  }

  #request(req, res) {
    if (this.silent) return null;
    const path = req.url.split('?')[0];
    const post = req.method === 'POST' && { path, body: '' };
    const index = this.#rules.findIndex(rule => rule.path === path && (rule.method || 'POST') === req.method);
    const rule = this.#rules[index] || {};
    if (index >= 0 && !rule.always) this.#rules.splice(index, 1);
    if (post) this.posts.push(post);
    if (rule.always && !rule.left--) {
      rule.left = 0;
      return req.socket.destroy();
    }
    const broken = () => req.socket.destroy();
    const up = http.request({ ...this.target, method: req.method, path: req.url, headers: req.headers }, answer => {
      if (this.silent) return answer.resume();
      if (rule.lose) return answer.resume().on('end', () => { broken(); rule.fired(answer.statusCode); });
      const headers = { ...answer.headers };
      const zip = this.slow && /javascript|css/.test(headers['content-type']) && !headers['content-encoding'];
      if (zip) { // как Cloudflare перед рабочим сервером
        delete headers['content-length'];
        headers['content-encoding'] = 'gzip';
      }
      res.writeHead(answer.statusCode, headers);
      (zip ? answer.pipe(zlib.createGzip()) : answer).pipe(res);
      return rule.fired?.(answer.statusCode);
    });
    up.on('error', broken);
    res.on('close', () => { if (!res.writableEnded && !rule.lose) up.destroy(); });
    let size = 0;
    req.on('data', chunk => {
      size += chunk.length;
      if (post && post.body.length < 4000) post.body += chunk;
      if (rule.cutAt && size > rule.cutAt) {
        up.destroy();
        this.cut();
        rule.fired(size);
        return;
      }
      up.write(chunk);
    });
    req.on('end', async () => {
      await rule.hold?.();
      up.end();
    });
    return null;
  }

  #upgrade(req, socket, head) {
    if (this.silent) return null;
    const up = net.connect(this.target.port, this.target.host);
    const pair = { deaf: false };
    const close = () => { this.#live.delete(pair); up.destroy(); socket.destroy(); };
    this.#live.add(pair);
    [up, socket].forEach(end => end.on('error', close).on('close', close));
    const headers = req.rawHeaders.reduce((all, item, i) => all + (i % 2 ? `${item}\r\n` : `${item}: `), '');
    up.write(`${req.method} ${req.url} HTTP/1.1\r\n${headers}\r\n`);
    up.write(head);
    up.on('data', data => { if (!pair.deaf && !this.silent) socket.write(data); });
    socket.on('data', data => { if (!this.silent) up.write(data); });
    return null;
  }
}

// Узкая труба: задержка в одну сторону и общая скорость, байт в секунду.
function narrow(port, { delay, speed }) {
  const free = { up: 0, down: 0 };
  const pour = (from, to, side) => {
    from.on('data', data => {
      const now = Date.now();
      free[side] = Math.max(now, free[side]) + (data.length / speed) * 1000;
      const wait = free[side] - now;
      if (wait > 200) {
        from.pause();
        setTimeout(() => from.resume(), wait - 200);
      }
      setTimeout(() => to.writable && to.write(data), wait + delay);
    });
    from.on('error', () => to.destroy()).on('close', () => setTimeout(() => to.destroy(), Math.max(0, free[side] - Date.now()) + delay));
  };
  return net.createServer(client => {
    const up = net.connect(port, '127.0.0.1');
    pour(client, up, 'up');
    pour(up, client, 'down');
  });
}
