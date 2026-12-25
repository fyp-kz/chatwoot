#!/usr/bin/env python3
"""Репетиция выкладки и отката: рабочая версия → новая → снова рабочая, на выдуманных данных. Около 4 минут.

    rehearse.py --page      команды «после» и «ошибки» из README.md на поддельном сайте с поломками: 20 секунд, docker не нужен
    rehearse.py --pack      взять обе версии из git (только чтение) в tmp/release: нужен git, docker не нужен
    rehearse.py             сама репетиция: нужны docker, openssl, 5 ГБ диска, образы из docker-compose.coolify.yaml
    --override ФАЙЛ         ещё один файл compose поверх новой версии: измерить правку до того, как её внести
    --wrong                 после отката испортить данные нарочно: репетиция обязана закончиться FAIL

Как Coolify: образ собран заранее, потом все контейнеры по одному останавливаются и удаляются, потом `up -d`.
Команды сервера берутся из README.md рядом и выполняются как есть. Код 0: всё сошлось. За собой убирает.
"""
import argparse
import collections
import datetime
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import itertools
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import threading
import time
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "branding/server/check_delivery"))
import run  # noqa: E402
from run import http, parsed, sh, wait  # noqa: E402

PROJECT = run.PROJECT = "jeli-rehearsal"
TARS = ROOT / "tmp/release"
PORTS = dict(APP_PORT="3130", BOT_PORT="8230")
SITE = run.APP = "http://127.0.0.1:" + PORTS["APP_PORT"]
run.BOT = "http://127.0.0.1:" + PORTS["BOT_PORT"]
PASSWORD = "Aa1!" + secrets.token_hex(8)
CABINETS, CUSTOMERS, EVERY = 4, 8, 8   # клиентов на кабинет, секунд между сообщениями одного клиента. Последний кабинет тихий
LIMIT = 690                            # секунд на всё вместе с уборкой
GRACE = "30"                           # столько ждёт Coolify перед убийством контейнера
failed = []
numbers = itertools.count(10**9 + int(time.time()) % 10**6 * 1000)
begin = time.time()

SEED = """
Redis::Alfred.delete(Redis::Alfred::CHATWOOT_INSTALLATION_ONBOARDING) # иначе вместо страницы входа мастер установки
CABINETS.times do |i|
  account = Account.create!(name: "Магазин #{i}", locale: 'ru')
  owner = User.new(name: "Владелец #{i}", email: "owner#{i}@jeli.test", password: ENV.fetch('TEST_PASSWORD')).tap(&:skip_confirmation!)
  owner.save!
  AccountUser.create!(account: account, user: owner, role: :administrator)
  channel = Channel::Telegram.create!(account: account, bot_token: "#{100 + i}:rehearsal")
  Inbox.create!(account: account, name: 'Telegram', channel: channel)
end
""".replace("CABINETS", str(CABINETS))

# Что умеет только новая версия: набор кабинета и задачи, чьих классов в старой нет. Срок наступит уже после отката.
NEW_WORK = """
account = Account.order(:id).first
owner = account.administrators.first
raise 'набор не применился' unless Jeli::BusinessPreset.apply(account: account, key: 'shop', inbox: account.inboxes.first)
Jeli::DailySummaryJob.set(wait: 40.seconds).perform_later(account)
Jeli::DailySummaryMailer.with(account: account).letter(owner, Date.current).deliver_later(wait: 40.seconds)
"""


# --wrong: потеря, дубль, испорченный файл, чужая миграция, исчезнувшая категория.
SPOIL = """
delete from messages where id = (select max(id) from messages where message_type = 0 and id not in (select message_id from attachments));
insert into messages (content, account_id, inbox_id, conversation_id, message_type, created_at, updated_at)
  select content, account_id, inbox_id, conversation_id, 0, now(), now() from messages where message_type = 0 order by id desc limit 1;
insert into schema_migrations values ('99990101000000');
delete from labels where id = (select min(id) from labels);
"""


def say(text):
    print(f"{time.time() - begin:4.0f} с  {text}", flush=True)


def check(good, text):
    say(("PASS  " if good else "FAIL  ") + text)
    if not good:
        failed.append(text)


def compose(version, *command, **more):
    tree = WORK / version
    files = [tree / "docker-compose.coolify.yaml", HERE / "compose.yaml"] + ([OVERRIDE] if OVERRIDE and version == "new" else [])
    os.environ["VERSION"] = version
    return sh("docker", "compose", "--progress", "quiet", "-p", PROJECT, "--project-directory", str(tree),
              *(part for file in files for part in ("-f", str(file))), *command, **more)


def containers():
    """id и служба, новые первыми: в этом порядке их останавливает Coolify."""
    rows = sh("docker", "ps", "-a", "--filter", f"label=com.docker.compose.project={PROJECT}", "--format",
              '{{.ID}} {{.Label "com.docker.compose.service"}}').split("\n")
    return [row.split() for row in rows if row and not row.endswith(" bot")]


def readme(name, before="", patience=60):
    """Команда из README.md по её первой строке «# имя», с адресами репетиции вместо рабочих и коротким ожиданием."""
    blocks = {b.split("\n", 1)[0]: b for b in re.findall(r"```sh\n# (.*?)```", (HERE / "README.md").read_text(), re.S)}
    text = "# " + (blocks["имена"] if name != "проект" else "") + "\n# " + blocks[name]
    for real, here in {"ПРОЕКТ": PROJECT, "https://app.jeli.kz": SITE, "/opt/jeli-backup": str(ROOT / "deployment/backup"),
                       "/var/backups/jeli": str(WORK / "copies"), "seq 3600": "seq 2", "SECONDS + 600": f"SECONDS + {patience}"}.items():
        text = text.replace(real, here)
    done = sp.run(["bash", "-c", before + text], stdout=sp.PIPE, stderr=sp.STDOUT, timeout=300)
    return done.returncode, done.stdout.decode().strip()


NEW, OLD, DOWN = "РАБОТАЕТ НОВАЯ версия", "РАБОТАЕТ СТАРАЯ версия", "НЕ РАБОТАЕТ"
NOISE = 'F, [2026-12-25T06:05:47.1 #1] FATAL -- : [5d1c0f5e-aaaa]   \n[5d1c0f5e-aaaa] ActionController::RoutingError (No route matches [GET] "/x"):\n'


def page():
    """Команды страницы обязаны назвать поломку, а не промолчать. Сайт и docker поддельные."""
    class Site(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(answers[self.path])
            self.end_headers()
            self.wfile.write(json.dumps(dict(version="4.17.1", queue_services=queue, data_services="ok"), separators=(",", ":")).encode())

        def log_message(self, *_):
            pass

    for what, login, api, health, queue, expected in (
            ("новая версия", 200, 200, 200, "ok", NEW), ("старая версия", 200, 200, 404, "ok", OLD),
            ("вход сломан", 500, 200, 200, "ok", DOWN), ("вход сломан, старая", 500, 200, 404, "ok", DOWN), ("очередь лежит, старая", 200, 200, 404, "failing", DOWN),
            ("обработчик лежит", 200, 200, 503, "ok", DOWN), ("всё 502", 502, 502, 502, "ok", DOWN), ("порт закрыт", 0, 0, 0, "ok", DOWN)):
        answers = {"/app/login": login, "/api": api, "/jeli/health": health}
        server = login and ThreadingHTTPServer(("127.0.0.1", int(PORTS["APP_PORT"])), Site)
        if server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
        out = readme("после", patience=1)[1]
        if server:
            server.shutdown()
            server.server_close()
        check(out.split("\n")[-1].startswith(expected), f"страница, {what}: {out or 'молчит'}")
    fake = lambda box, log: f"docker() {{ case $1 in ps) echo {box};; logs) printf %s {shlex.quote(log)};; esac; }}\n"
    for what, before, expected in (("чужой запрос не ошибка", fake("a1", NOISE), ""), ("ошибка видна", fake("a1", NOISE + "PG::ConnectionBad (нет связи)\n"), "PG::ConnectionBad"),
                                   ("контейнера нет", fake("", ""), "контейнер")):
        out = readme("ошибки", before)[1]
        check(expected in out and bool(out) == bool(expected), f"страница, {what}: {out or 'пусто'}")


# --- клиенты и сотрудники ------------------------------------------------------

class Cabinet:
    def __init__(self, i):
        self.email, self.token, self.files, self.chats, self.replies = f"owner{i}@jeli.test", f"{100 + i}:rehearsal", {}, [], []
        self.session = self.login()
        self.account = self.me["account_id"]
        self.inbox = self.api("GET", "/inboxes")["payload"][0]["id"]

    def login(self):
        request = run.urllib.request.Request(SITE + "/auth/sign_in", json.dumps(dict(email=self.email, password=PASSWORD)).encode(),
                                             {"Content-Type": "application/json"})
        with run.urllib.request.urlopen(request, timeout=30) as res:
            self.me = json.loads(res.read())["data"]
            return {name: res.headers[name] for name in ("access-token", "client", "uid", "token-type")}

    def api(self, method, path, body=None, headers=()):
        status, data = http(method, f"{SITE}/api/v1/accounts/{self.account}{path}", body, {**self.session, **dict(headers)})
        if status != 200:
            raise RuntimeError(f"{method} {path}: {status} {data[:200]}")
        return parsed(data)

    def reply(self, blob=None):
        """Ответ клиенту, по желанию с уникальным файлом."""
        talk = self.api("GET", "/conversations?status=all&assignee_type=all")["data"]["payload"][0]["id"]
        text, edge = f"r{next(numbers):09}", uuid.uuid4().hex
        body = f'--{edge}\r\nContent-Disposition: form-data; name="content"\r\n\r\n{text}\r\n'.encode()
        if blob:
            body += (f'--{edge}\r\nContent-Disposition: form-data; name="attachments[]"; filename="{text}.pdf"\r\n'
                     "Content-Type: application/pdf\r\n\r\n").encode() + blob + b"\r\n"
        sent = self.api("POST", f"/conversations/{talk}/messages", body + f"--{edge}--\r\n".encode(),
                        {"Content-Type": f"multipart/form-data; boundary={edge}"})
        self.replies.append(text)
        if blob:
            self.files[sent["id"]] = talk, hashlib.md5(blob).hexdigest()

    def work(self, version):
        """Обычный день сотрудника в этой версии: файл, категория, быстрый ответ, приветствие канала."""
        self.reply(secrets.token_bytes(100_000))
        self.api("POST", "/labels", dict(title=f"из-{version}", color="#1f93ff", show_on_sidebar=True))
        self.api("POST", "/canned_responses", dict(short_code=f"qr{version}", content=f"Ответ версии {version}"))
        self.api("PATCH", f"/inboxes/{self.inbox}", dict(greeting_enabled=True, greeting_message=f"Сәлем! {version}"))

    def settings(self):
        inbox = self.api("GET", f"/inboxes/{self.inbox}")
        account = self.api("GET", "")
        return dict(labels=self.api("GET", "/labels")["payload"], canned=self.api("GET", "/canned_responses"),
                    rules=self.api("GET", "/automation_rules")["payload"], account={k: account[k] for k in ("name", "locale")},
                    inbox={k: inbox.get(k) for k in ("name", "greeting_enabled", "greeting_message", "working_hours_enabled", "working_hours",
                                                 "out_of_office_message", "timezone")})

    def lost_files(self):
        lost = []
        for number, (talk, digest) in self.files.items():
            page = self.api("GET", f"/conversations/{talk}/messages?before={number + 1}")["payload"]
            links = [a["data_url"] for m in page if m["id"] == number for a in m.get("attachments", [])]
            if not links or hashlib.md5(http("GET", links[0])[1]).hexdigest() != digest:
                lost.append(number)
        return lost


class Stream:
    """Telegram: у каждого клиента своя очередь, одно и то же событие повторяется раз в секунду, пока не ответят 2xx."""
    def __init__(self, cabinets, newcomers=2):
        self.stop, self.sent, self.accepted, self.tries, self.photos = threading.Event(), [], set(), 0, []
        self.lock, start = threading.Lock(), time.time()
        for cabinet in cabinets:
            cabinet.chats = cabinet.chats[:CUSTOMERS - newcomers]
            cabinet.chats += [next(numbers) for _ in range(CUSTOMERS - len(cabinet.chats))]
        lanes = [(c.token, chat) for c in cabinets for chat in c.chats]
        self.threads = [threading.Thread(target=self.lane, args=(token, chat, start + i * EVERY / len(lanes)), daemon=True)
                        for i, (token, chat) in enumerate(lanes)]
        for thread in self.threads:
            thread.start()

    def lane(self, token, chat, start):
        # Пока сайт лежит, сообщения копятся и потом идут подряд: расписание не сдвигается.
        for i in itertools.count():
            due = start + i * EVERY
            if self.stop.wait(max(0, due - time.time())) and time.time() < due:
                return
            self.deliver(token, update(chat, photo=i % 4 == 3))

    def deliver(self, token, event):
        number, message = str(event["update_id"]), event["message"]
        with self.lock:
            self.sent.append(number)
            if "photo" in message:
                self.photos.append(number)
        while True:
            status, _ = http("POST", f"{SITE}/webhooks/telegram/{token}", event, timeout=30)
            with self.lock:
                self.tries += 1
                if 200 <= status < 300:
                    return self.accepted.add(number)
            time.sleep(1)

    def verdict(self, name):
        self.stop.set()
        for thread in self.threads:
            thread.join(60)
        wait(lambda: len(self.rows()) >= len(self.accepted), 90)
        rows = self.rows()
        double = {n: r["n"] for n, r in rows.items() if r["n"] > 1}
        empty = [n for n in self.photos if n in rows and not rows[n]["files"]]
        say(f"{name}: событий {len(self.sent)}, доставок {self.tries}, принято {len(self.accepted)}, "
            f"сохранено {len(rows)}, дублей {sum(double.values()) - len(double)}, фото {len(self.photos)}")
        check(len(self.sent) == len(self.accepted) == len(rows), f"{name}: принято = сохранено")
        check(not double, f"{name}: дублей 0")
        check(not empty, f"{name}: все фото на месте")
        if lost := set(self.accepted) - set(rows):
            print("нет в базе:", *sorted(lost), "\nочереди:", run.redis("zrange", "retry", "0", "-1")[-3000:])

    def rows(self):
        found = run.sql("""select substring(m.content from 'm([0-9]{9,})') number, count(distinct m.id) n, count(a.id) files
            from messages m left join attachments a on a.message_id = m.id where message_type = 0 group by 1""") or []
        mine = set(self.sent)
        return {r["number"]: r for r in found if r["number"] in mine}


def update(chat, photo=False):
    number = next(numbers)
    who = dict(id=chat, first_name="Дана", username=f"c{chat}")
    message = dict(message_id=number % 10**6, date=int(time.time()), chat=dict(who, type="private"),
                   **{"from": dict(who, is_bot=False, language_code="ru"), "caption" if photo else "text": f"m{number:09} Бағасы қанша? ₸"})
    if photo:
        message["photo"] = [dict(file_id="photo", file_unique_id="photo", file_size=len(run.PHOTO), width=1, height=1)]
    return dict(update_id=number, message=message)


# --- переключение ---------------------------------------------------------------

class Watch:
    """Четыре раза в секунду: страница входа и /api. Отдельно: зелёный ли контейнер, без этого Traefik не пускает к нему людей."""
    def __init__(self):
        self.stop, self.log, self.green = threading.Event(), [], False
        for target in self.look, self.health:
            threading.Thread(target=target, daemon=True).start()

    def look(self):
        while not self.stop.wait(0.25):
            up = http("GET", SITE + "/app/login", timeout=5)[0] == 200
            status, body = http("GET", SITE + "/api", timeout=5)
            self.log.append((time.time(), up and status == 200, self.green, parsed(body).get("data_services") if status == 200 else None))

    def health(self):
        while not self.stop.wait(0.25):
            self.green = bool(sh("docker", "ps", "-q", "--filter", f"name=^{PROJECT}-rails-1$", "--filter", "health=healthy", check=False).strip())

    @staticmethod
    def gap(log):
        """Секунды без ответа: от последнего хорошего ответа до следующего хорошего, все перерывы вместе."""
        total, last = 0, log[0][0]
        for before, now in zip([(last, True), *log], log):
            total += now[0] - last if now[1] and not before[1] else 0
            last = now[0] if now[1] else last
        return total + (0 if log[-1][1] else log[-1][0] - last)

    def result(self):
        self.stop.set()
        log = list(self.log)
        return self.gap([(at, up) for at, up, _, _ in log]), self.gap([(at, up and green) for at, up, green, _ in log])


def switch(version, name, cabinets, before_stop=None):
    """Одно переключение под потоком сообщений. Возвращает секунды простоя."""
    stream, watch, cron = Stream(cabinets[:-1]), Watch(), run.redis("sunion", "cron_jobs", "cron_jobs:default").split()
    time.sleep(8)
    if before_stop:
        before_stop()
    snapshot, settings = frozen(), [c.settings() for c in cabinets]
    for cabinet in cabinets:
        cabinet.reply()          # ответы сотрудников уходят прямо перед остановкой
    say(f"== {name}: старые контейнеры останавливаются")
    stops = []
    for number, service in containers():
        at = time.time()
        sh("docker", "stop", "-t", GRACE, number)
        sh("docker", "rm", "-f", number)
        stops.append(f"{service} {time.time() - at:.1f}")
    at = time.time()
    compose(version, "up", "-d", "--no-build", seconds=200)
    up = time.time()
    ready = wait(lambda: watch.log and watch.log[-1][1] and watch.log[-1][2], 240, 0.5)
    check(bool(ready), f"{name}: сайт поднялся")
    say(f"остановка по одному, с: {', '.join(stops)}; `up -d` вернулся через {up - at:.0f} с, зелёный через {time.time() - at:.0f} с")
    lines = [line.split(" ", 1) for line in sh("docker", "logs", "-t", f"{PROJECT}-rails-1").splitlines()]
    first, boot, listen = (next((datetime.datetime.fromisoformat(t).timestamp() for t, text in lines if mark in text), at) for mark in ("", "Booting Puma", "Listening on"))
    say(f"от создания контейнеров: база и Redis готовы {first - at:.0f} с, проверка миграций ещё {boot - first:.0f} с, запуск сервера ещё {listen - boot:.0f} с")
    time.sleep(8)
    direct, proxied = watch.result()
    say(f"ПРОСТОЙ {name}: сам сервер молчал {direct:.0f} с, для людей за Traefik {proxied:.0f} с")
    if WRONG and version == "old":
        stream.stop.set()
        time.sleep(15)
        sh("docker", "exec", "-i", f"{PROJECT}-postgres-1", "psql", "-q", "-U", "postgres", "-d", "chatwoot", data=SPOIL)
        sh("docker", "exec", f"{PROJECT}-rails-1", "sh", "-c", "for f in $(find storage -type f -size +90k); do echo x > $f; done")
    stream.verdict(name)

    code, out = readme("после")
    check(out == dict(old=OLD, new=NEW)[version], f"{name}: README «после»: {out}")
    http("GET", SITE + "/wp-login.php")   # на рабочий сервер такие запросы идут всё время
    check("RoutingError" in sh("sh", "-c", f"docker logs {PROJECT}-rails-1 2>&1"), f"{name}: запрос чужого адреса попал в журнал")
    code, out = readme("ошибки")
    odd = [line for line in out.splitlines() if version == "new" or not re.search("uninitialized constant Jeli::|Error performing ActionMailer::MailDeliveryJob", line)]
    check(not odd, f"{name}: README «ошибки»: {out or 'пусто'}")
    moved = re.findall(r"==\s+\S+ .*migrating", sh("docker", "logs", f"{PROJECT}-rails-1", check=False))
    check(not moved and frozen()["schema_migrations"] == snapshot["schema_migrations"], f"{name}: ни одна миграция не запускалась")
    check(sorted(run.redis("sunion", "cron_jobs", "cron_jobs:default").split()) == sorted(cron), f"{name}: расписание то же, {len(cron)} записей")
    now = frozen(snapshot)
    changed = [table for table in snapshot if now[table] != snapshot[table]]
    check(not changed, f"{name}: прежние строки таблиц не изменились ({len(snapshot)} таблиц) {changed or ''}")
    for cabinet, old in zip(cabinets, settings):
        now = cabinet.settings()     # старая сессия, без нового входа
        cabinet.session = cabinet.login()
        wrong = [k for k in old if old[k] != now[k]]
        lost = cabinet.lost_files()
        got = lambda: collections.Counter(one["params"].get("text") for one in run.bot("/sent") if one["token"] == cabinet.token)
        wait(lambda: all(got()[r] for r in cabinet.replies), 40)
        odd = {r: got()[r] for r in cabinet.replies if got()[r] != 1}
        check(not wrong and not lost and not odd, f"{name}: {cabinet.email} старая сессия и вход работают, настройки те же, "
              f"файлов {len(cabinet.files)}, ответов клиентам {len(cabinet.replies)} по одному разу {wrong or ''} {lost or ''} {odd or ''}")
    return direct, proxied


TABLES = dict(accounts="id, name, locale", users="id, email, encrypted_password", account_users="id, account_id, user_id, role",
              inboxes="id, name, greeting_message", channel_telegram="id, bot_token, account_id", contacts="id, name, identifier",
              conversations="id, display_id, inbox_id, contact_id", messages="id, conversation_id, content, message_type",
              attachments="id, message_id, file_type", active_storage_blobs="id, key, checksum", labels="id, title",
              canned_responses="id, short_code, content", automation_rules="id, name, conditions, actions, active",
              installation_configs="id, name, serialized_value", schema_migrations="version")


def frozen(old=None):
    """Отпечаток строк каждой таблицы. С old: только тех строк, что были тогда."""
    result = {}
    for table, columns in TABLES.items():
        key = "version" if table == "schema_migrations" else "id"
        limit = f"where {key} <= '{old[table][0]}'" if old and old[table][0] else ""
        row = run.sql(f"select max({key})::text last, md5(string_agg(t::text, ',' order by {key})) sum from (select {columns} from {table} {limit}) t")[0]
        result[table] = row["last"], row["sum"]
    return result


def rehearse():
    say(f"старая {SHAS['old'][:9]}, новая {SHAS['new'][:9]}, docker {sh('docker', 'version', '--format', '{{.Server.Version}}').strip()}"
        + (f", поверх новой {OVERRIDE.name}" if OVERRIDE else ""))
    for version in "old", "new":
        at = time.time()
        # Старый сборщик не оставляет кэша на чужой машине.
        sh("docker", "build", "-q", "--force-rm", "-t", f"jeli-rehearsal:{version}", str(WORK / version / "branding"), seconds=200)
        say(f"образ {version} собран за {time.time() - at:.0f} с")
    compose("old", "up", "-d", "--wait", "postgres", "redis")
    compose("old", "up", "-d", "bot")
    compose("old", "run", "-T", "--rm", "--no-deps", "-e", "TEST_PASSWORD", "rails", "sh", "-ec",
            "bundle exec rails db:chatwoot_prepare >&2 && bundle exec rails runner -", data=SEED, seconds=200)
    compose("old", "up", "-d", "--no-build")
    if not wait(run.healthy, 150):
        raise RuntimeError("старая версия не поднялась")
    say("старая версия работает")
    cabinets = [Cabinet(i) for i in range(CABINETS)]
    stream = Stream(cabinets)
    time.sleep(EVERY * 4)
    stream.verdict("наполнение")
    for cabinet in cabinets:
        cabinet.work("old")

    code, out = readme("проект")
    check(PROJECT in out, "README «проект» находит имя")
    for name in "копия", "числа":
        code, out = readme(name)
        print(out)
        check(code == 0, f"README «{name}»")
    code, out = readme("простой")
    check(out.endswith(" 200"), f"README «простой»: {out}")
    result = {"выкладка": switch("new", "выкладка", cabinets)}

    # Новая версия поработала: её данные и её задачи должны пережить откат.
    for cabinet in cabinets:
        cabinet.work("new")

    def new_jobs():
        token = cabinets[-1].token
        run.bot("/faults", rules=[dict(token=token, method="getFile", fault=500, seconds=600)])
        status, _ = http("POST", f"{SITE}/webhooks/telegram/{token}", update(cabinets[-1].chats[0], photo=True))
        sh("docker", "exec", "-i", f"{PROJECT}-rails-1", "bundle", "exec", "rails", "runner", "-", data=NEW_WORK)
        code, out = readme("очередь")
        print("README «очередь» перед откатом:\n" + out)
        check(status == 200 and code == 0 and "Jeli::" in out, "задачи новой версии стоят в очереди")
    result["откат"] = switch("old", "откат", cabinets, new_jobs)
    wait(lambda: run.redis("zrange", "retry", "0", "-1").count('"wrapped":"') >= 3, 45)
    code, out = readme("очередь")
    print("README «очередь» после отката:\n" + out)
    for job in map(json.loads, run.redis("zrange", "retry", "0", "-1").splitlines()):
        print(f"  {job['wrapped']}: {job['error_message'][:70]}; попыток {job.get('retry_count', 0) + 1} из {3 if job['retry'] is True else job['retry']}")
    print("  начатых и брошенных задач:", run.redis("hlen", "jeli:inflight").strip(), "; сообщение, чей файл не успел:",
          run.sql("select content from messages where additional_attributes ->> 'telegram_note' is not null order by id desc limit 1"))
    restarts = {s: sh("docker", "inspect", "-f", "{{.RestartCount}}", n).strip() for n, s in containers()}
    check(set(restarts.values()) == {"0"}, f"после отката ни один контейнер не перезапускался {restarts}")
    print("\nИТОГ  " + "; ".join(f"{name}: сервер молчал {a:.0f} с, люди ждали {b:.0f} с" for name, (a, b) in result.items()))


def cleanup():
    for number in signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGALRM:
        signal.signal(number, signal.SIG_IGN)
    for kind, remove in dict(container=["rm", "-fv"], volume=["volume", "rm", "-f"], network=["network", "rm"]).items():
        if found := run.leftovers(PROJECT, kind):
            sh("docker", *remove, *found, check=False)
    sh("docker", "image", "rm", "-f", "jeli-rehearsal:old", "jeli-rehearsal:new", check=False)
    shutil.rmtree(WORK, ignore_errors=True)
    left = [i for kind in ("container", "volume", "network") for i in run.leftovers(PROJECT, kind)]
    left += sh("docker", "image", "ls", "-q", "jeli-rehearsal", check=False).split()
    check(not left and not WORK.exists(), f"уборка: осталось {len(left)}")


def pack(refs):
    TARS.mkdir(parents=True, exist_ok=True)
    for name, ref in refs.items():
        sha = sh("git", "-C", str(ROOT), "ls-remote", "origin", f"refs/heads/{ref}").split()[0]
        sh("git", "-C", str(ROOT), "fetch", "-q", "origin", sha)
        sh("git", "-C", str(ROOT), "archive", "-o", str(TARS / f"{name}.tar"), sha, "docker-compose.coolify.yaml", "branding")
        print(name, ref, sha)


def main():
    global WORK, OVERRIDE, SHAS, WRONG
    WORK = Path("/nowhere")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--page", action="store_true")
    parser.add_argument("--pack", action="store_true")
    parser.add_argument("--old", default="deploy/fyp")
    parser.add_argument("--new", default="auto/integration")
    parser.add_argument("--override", type=Path)
    parser.add_argument("--wrong", action="store_true")
    args = parser.parse_args()
    if args.page:
        page()
        sys.exit(bool(failed))
    if args.pack:
        return pack(dict(old=args.old, new=args.new))
    if not (TARS / "new.tar").exists():
        sys.exit("Сначала на машине с git: rehearse.py --pack")
    WRONG = args.wrong
    OVERRIDE = args.override and args.override.resolve()
    WORK = Path(tempfile.mkdtemp(prefix=".jeli-rehearsal-", dir=Path.home()))   # домашняя папка видна docker и на Mac
    free, load = shutil.disk_usage(Path.home()).free / 2**30, os.getloadavg()[0]
    if free < 5 or load > 12:
        WORK.rmdir()
        print(f"Машина занята: свободно {free:.1f} ГБ, нагрузка {load:.1f}. Нужно от 5 ГБ и до 12")
        sys.exit(75)
    xbin = Path("/Applications/OrbStack.app/Contents/MacOS/xbin")
    if xbin.exists():   # по ssh на Mac у docker нет ни пути, ни связки ключей
        (WORK / "docker").mkdir()
        (WORK / "docker/config.json").write_text(json.dumps(dict(auths={}, cliPluginsExtraDirs=[str(xbin)])))
        os.environ.update(PATH=f"{xbin}:{os.environ['PATH']}", DOCKER_CONFIG=str(WORK / "docker"),
                          DOCKER_HOST=f"unix://{Path.home()}/.orbstack/run/docker.sock")

    def stop(*_):
        raise TimeoutError("остановлено или вышло время")
    for number in signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGALRM:
        signal.signal(number, stop)
    signal.alarm(LIMIT - 30)
    try:
        if any(run.leftovers(PROJECT, kind) for kind in ("container", "volume", "network")):
            raise RuntimeError("остались части прошлой репетиции: уберу их, запустите ещё раз")
        SHAS = {}
        for name in "old", "new":
            with open(TARS / f"{name}.tar", "rb") as tar:
                SHAS[name] = sp.run(["git", "get-tar-commit-id"], stdin=tar, stdout=sp.PIPE).stdout.decode().strip()
            (WORK / name).mkdir()
            sh("tar", "-xf", str(TARS / f"{name}.tar"), "-C", str(WORK / name))
        names = {n for v in SHAS for n in re.findall(r"\$\{(\w+)", (WORK / v / "docker-compose.coolify.yaml").read_text())}
        os.environ.update({name: secrets.token_hex(32) if re.search("KEY|SALT|PASSWORD", name) and "SMTP" not in name else "" for name in names})
        os.environ.update(PORTS, WORK=str(WORK), BOT_PY=str(Path(run.__file__).with_name("faulty_bot.py")), FRONTEND_URL=SITE,
                          TEST_PASSWORD=PASSWORD, ENABLE_ACCOUNT_SIGNUP="false", COMPOSE_DISABLE_ENV_FILE="1", DOCKER_BUILDKIT="0")
        sh("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(WORK / "bot.key"), "-out", str(WORK / "bot.pem"),
           "-days", "2", "-subj", "/CN=api.telegram.org", "-addext", "subjectAltName=DNS:api.telegram.org")
        WORK.chmod(0o755)
        rehearse()
    except Exception as error:
        check(False, f"{type(error).__name__}: {str(error)[-1500:]}")
        for service in "rails", "sidekiq":
            print(f"--- {service}\n" + sp.run(["docker", "logs", "--tail", "15", f"{PROJECT}-{service}-1"], stdout=sp.PIPE, stderr=sp.STDOUT).stdout.decode()[-2500:])
    finally:
        cleanup()
    say("ИТОГ: " + (f"FAIL, {len(failed)}" if failed else "PASS"))
    sys.stdout.flush()
    os._exit(bool(failed))


# Простой считается от последнего хорошего ответа до следующего, два перерыва складываются.
assert Watch.gap([(0, True), (1, False), (2, False), (5, True), (6, True), (7, False), (9, True)]) == 8
assert Watch.gap([(0, True), (1, True), (4, False)]) == 3 and Watch.gap([(0, True), (9, True)]) == 0

if __name__ == "__main__":
    main()
