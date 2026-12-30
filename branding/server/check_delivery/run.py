#!/usr/bin/env python3
"""Does Jeli lose or double messages when something breaks? Needs Docker (4 cores, 8 GB) and openssl, about 10 minutes.

    run.py                      everything, on three disposable copies of the server at the same time
    run.py --stock              the same on unmodified Chatwoot: must catch the known defects, see KNOWN
    run.py --only repeat,slow   some scenarios (--list shows the names)

Exit code: 0 all PASS (--stock: every known defect caught), 1 any FAIL, 2 the runner itself broke, 130 stopped by hand.
Nothing is left behind except ~/qa-out/check-delivery (reports and server logs, synthetic data only).
"""
import argparse
import concurrent.futures as cf
import itertools
import json
import os
from pathlib import Path
import re
import secrets
import signal
import socket
import subprocess as sp
import sys
import tempfile
import time
import traceback
import urllib.error
import urllib.request
import uuid

from faulty_bot import PHOTO

HERE = Path(__file__).resolve().parent
UPTIME = HERE.parents[2] / ".github/jeli-uptime.sh"
REPORTS = Path.home() / "qa-out/check-delivery"
STOCK = "chatwoot/chatwoot:v4.17.1"
LIMIT = int(os.environ.get("LIMIT", 520))  # seconds for everything after the images are downloaded, more on a slow machine
RECOVERY = 180    # seconds to recover after the last breakage, less if LIMIT comes first
SILENCE = 75      # nothing moves for so long: it is over. Work of a dead process comes back within 70 s
QUICK = 10        # "immediately", seconds
# --stock: the scenario and a part of the check that must fail, otherwise the check sees nothing.
KNOWN = dict(repeat="no duplicates", file_5xx="note that a file did not load", reply_photo="customer got everything once",
             sidekiq_kill=" stored", webhook_refused="no dead inbox left")
PROJECT = os.environ.get("PROJECT", "")
APP, MAIL, BOT = ("http://127.0.0.1:" + os.environ.get(name, "") for name in ("APP", "MAIL", "BOT"))
DEADLINE = float(os.environ.get("DEADLINE", 0))
numbers = itertools.count(int(time.time()) % 10**6 * 1000)  # update_id and customer numbers


# --- disposable server -------------------------------------------------------

def sh(*command, data=None, check=True, seconds=120):
    done = sp.run(command, input=data and data.encode(), stdout=sp.PIPE, stderr=sp.PIPE, timeout=seconds)
    if check and done.returncode:
        raise RuntimeError(f"{' '.join(command)[:90]}: {(done.stdout + done.stderr).decode()[-1500:]}")
    return done.stdout.decode()


def compose(*command, **more):
    return sh("docker", "compose", "-p", PROJECT, "-f", str(HERE / "compose.yaml"), *command, **more)


def docker(verb, *services):
    sh("docker", *verb.split(), *(f"{PROJECT}-{s}-1" for s in services))


def sql(query):
    """Rows as dicts, None while the database is down."""
    out = sh("docker", "exec", "-i", f"{PROJECT}-postgres-1", "psql", "-qAtX", "-v", "ON_ERROR_STOP=1", "-U", "postgres", "-d", "chatwoot",
             data=f"select coalesce(json_agg(t), '[]') from ({query}) t;", check=False)
    return json.loads(out) if out.strip() else None


def redis(*args):
    # The container already holds its password, same call as its health check.
    return sh("docker", "exec", f"{PROJECT}-redis-1", "sh", "-c", 'REDISCLI_AUTH=$REDIS_PASSWORD exec redis-cli "$@"', "-", *args, check=False)


QUEUES = """local n, busy = 0, redis.call('hlen', 'jeli:inflight')
for _, q in ipairs(redis.call('smembers', 'queues')) do n = n + redis.call('llen', 'queue:' .. q) end
for _, p in ipairs(redis.call('smembers', 'processes')) do busy = busy + redis.call('hlen', p .. ':work') end
for _, job in ipairs(redis.call('zrangebyscore', 'schedule', 0, ARGV[1])) do
  if not string.find(job, 'SidekiqAlive') then n = n + 1 end  -- a heartbeat that is always there
end
return {n + redis.call('zcard', 'retry'), busy}"""


def idle(count_running=True):
    out = redis("eval", QUEUES, "0", str(int(time.time()) + 300)).split()
    return len(out) == 2 and out[0] == "0" and (out[1] == "0" or not count_running)


def http(method, url, body=None, headers=(), timeout=40):
    headers = dict(headers)
    if isinstance(body, dict):
        body, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
    request = urllib.request.Request(url, body, headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as res:
            return res.status, res.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()
    except OSError as error:
        return 0, str(error).encode()


def parsed(data):
    try:
        return json.loads(data)
    except ValueError:
        return {}


def bot(path, **body):
    status, data = http("POST" if body else "GET", BOT + path, body or None)
    if status != 200:
        raise RuntimeError(f"bot {path}: {status} {data[:200]}")
    return json.loads(data)


def api(method, path, body=None, headers=()):
    status, data = http(method, f"{APP}/api/v1/accounts/{ACCOUNT}{path}", body, {"Api-Access-Token": TOKEN, **dict(headers)})
    return status, parsed(data)


def multipart(fields, files=()):
    """Body and headers. fields = pairs, files = names."""
    edge = uuid.uuid4().hex
    parts = [f'--{edge}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode() for k, v in fields]
    for name in files:
        mime, blob = ("image/png", PHOTO) if name.endswith("png") else ("text/plain", b"price list")
        parts.append(f'--{edge}\r\nContent-Disposition: form-data; name="attachments[]"; filename="{name}"\r\n'
                     f"Content-Type: {mime}\r\n\r\n".encode() + blob + b"\r\n")
    return b"".join(parts) + f"--{edge}--\r\n".encode(), {"Content-Type": f"multipart/form-data; boundary={edge}"}


def wait(condition, seconds, pause=1):
    end = time.time() + seconds
    while True:
        value = condition()
        if value or time.time() > end:
            return value
        time.sleep(pause)


def healthy():
    return http("GET", APP + "/health", timeout=3)[0] == 200


SEED = """
password = "Aa1!#{SecureRandom.hex}"
SuperAdmin.new(name: 'Admin', email: 'admin@jeli.test', password: password).tap(&:skip_confirmation!).save!
user = User.new(name: 'Owner', email: 'owner@jeli.test', password: password).tap(&:skip_confirmation!)
user.save!
account = Account.create!(name: 'Jeli Test')
AccountUser.create!(account: account, user: user, role: :administrator)
puts "SEED #{account.id} #{user.access_token.token}"
"""


def start(scenarios):
    global TOKEN, ACCOUNT, OPERATOR_B
    compose("up", "-d", "--wait", "postgres", "redis", seconds=180)
    compose("up", "-d", "mailpit", "bot")
    if not sh("docker", "exec", f"{PROJECT}-bot-1", "python", "-c", """import socket
try: socket.create_connection(("1.1.1.1", 443), 3)
except OSError: print("closed")""").strip() == "closed":
        raise RuntimeError("the test network has a way out")
    seed = SEED
    two_operators = retry_two_operators in scenarios
    if two_operators:
        seed += """
operator = User.new(name: 'Operator B', email: 'operator@jeli.test', password: password).tap(&:skip_confirmation!)
operator.save!
AccountUser.create!(account: account, user: operator, role: :administrator)
puts "OPERATOR_B #{operator.access_token.token}"
"""
    out = compose("run", "-T", "--rm", "--no-deps", "rails", "sh", "-ec",
                  "bundle exec rails db:chatwoot_prepare >&2 && bundle exec rails runner -", data=seed, seconds=240)
    ACCOUNT, TOKEN = re.search(r"SEED (\d+) (\S+)", out).groups()
    if two_operators:
        OPERATOR_B = re.search(r"OPERATOR_B (\S+)", out).group(1)
    compose("up", "-d", "rails", "sidekiq")
    if not wait(healthy, 120):
        raise RuntimeError("Jeli does not answer")
    bot("/sent")
    if not wait(lambda: redis("scard", "processes").strip() == "1", 120):
        raise RuntimeError("sidekiq did not start")


# --- one scenario = one bot, so scenarios do not mix ------------------------

class Case:
    def __init__(self, name):
        self.name, self.id = name, next(numbers)
        self.title = f"faults-{name}-{self.id}"
        self.token = f"{self.id}:faults"
        self.inbox, self.sent, self.replies, self.checks, self.error = None, {}, [], {}, None
        self.message_ids = {}
        self.final = lambda rows: {}   # extra expectations, checked at the very end
        self.may_repeat = False        # replies: a second copy is reported, but is not a FAIL

    def connect(self):
        status, body = api("POST", "/inboxes", dict(name=self.title, channel=dict(type="telegram", bot_token=self.token)))
        if status == 200:
            self.inbox = body["id"]
        return status

    def faults(self, *rules):
        bot("/faults", rules=[dict(token=self.token, **rule) for rule in rules])

    def update(self, chat, photo=False, text=True, message_id=None, business=False):
        """A Telegram update. Message numbers start from 1 in every chat, so customers share them, as in Telegram Business."""
        number = next(numbers)
        # Two chats may reuse a number on purpose, the marker in the text tells the messages apart.
        self.message_ids[chat] = message_id or self.message_ids.get(chat, 0) + 1
        user = dict(id=chat, first_name="Dana", username=f"c{chat}")
        message = dict(message_id=self.message_ids[chat], date=int(time.time()), chat=dict(user, type="private"),
                       **{"from": dict(user, is_bot=False, language_code="ru")})
        marker = f"m{number:09}" if text else None
        if photo:
            message["photo"] = [dict(file_id="photo", file_unique_id="photo", file_size=len(PHOTO), width=1, height=1)]
        if marker:
            message["caption" if photo else "text"] = marker
        if business:
            message["business_connection_id"] = "stand-business"
        self.sent[str(number)] = dict(marker=marker, chat=str(chat), source=str(message["message_id"]))
        return {"update_id": number, "business_message" if business else "message": message}

    def push(self, *updates, at=0, lanes=None):
        """lanes: None = a customer writes one by one, 'all' = everything at the same moment."""
        items = []
        for i, update in enumerate(updates):
            chat = next(v for v in update.values() if isinstance(v, dict))["chat"]["id"]
            items.append(dict(at=at if not callable(at) else at(i), lane=str(i if lanes else chat), update=update))
        bot("/deliver", token=self.token, items=items)

    def stream(self, count, customers=20, seconds=12):
        chats = [customer() for _ in range(customers)]
        self.push(*(self.update(chats[i % customers]) for i in range(count)), at=lambda i: i * seconds / count)

    def rows(self):
        return sql(f"""select m.id, m.content, m.source_id, m.status, m.private, m.message_type kind, m.conversation_id,
            m.content_attributes attrs, extract(epoch from m.created_at)::float created,
            c.additional_attributes ->> 'chat_id' chat,
            (select count(*) from attachments a join active_storage_attachments s
               on s.record_type = 'Attachment' and s.record_id = a.id join active_storage_blobs b on b.id = s.blob_id
               where a.message_id = m.id and b.byte_size = {len(PHOTO)}) files
            from messages m join conversations c on c.id = m.conversation_id
            where m.inbox_id = {self.inbox or 0} order by m.id""")

    def found(self, rows):
        """update_id -> stored messages."""
        texts = [r for r in rows if r["kind"] == 0 and not r["private"]]
        return {number: [r for r in texts if r["chat"] == one["chat"] and
                         (one["marker"] in (r["content"] or "") if one["marker"] else r["source_id"] == one["source"])]
                for number, one in self.sent.items()}

    def stored(self):
        rows = self.rows()
        return rows is not None and all(self.found(rows).values())

    # Replies of the agent

    def talk(self, chat=None):
        """A customer writes, returns the conversation number for the API."""
        chat = chat or customer()
        self.push(self.update(chat))
        found = wait(lambda: sql(f"""select display_id from conversations where inbox_id = {self.inbox}
                                     and additional_attributes ->> 'chat_id' = '{chat}'"""), 40)
        if not found:
            raise RuntimeError("the first message of the customer did not arrive")
        return chat, found[0]["display_id"]

    def reply(self, talk, files=(), after=""):
        chat, conversation = talk
        text = f"r{next(numbers):09}"
        names = [f"f{next(numbers):09}{ext}" for ext in files]
        path = f"/conversations/{conversation}/messages"
        status, body = api("POST", path, *multipart([("content", text)], names))
        if status != 200:
            raise RuntimeError(f"the cabinet refused a reply: {status}")
        self.replies.append(dict(id=body["id"], path=path, parts=[text, *names], at=time.time(), after=after))
        return self.replies[-1]

    def reply_status(self, reply):
        # Rails store can wrap the JSON object in a JSON string.
        row = sql(f"""select status, source_id, (content_attributes #>> '{{}}')::json attrs
                      from messages where id = {reply['id']}""")
        return row[0] if row else dict(status=None, source_id=None)

    # Verdict

    def tally(self, seen, log):
        rows = self.rows() or []
        found = self.found(rows)
        lost = [n for n, rs in found.items() if not rs]
        accepted = [n for n in found if seen.get(n, {}).get("accepted")]
        numbers_ = dict(sent=len(found), accepted=len(accepted), stored=len(found) - len(lost),
                        duplicates=sum(max(0, len(rs) - 1) for rs in found.values()),
                        late=max([min(r["created"] for r in found[n]) - seen[n]["accepted"]
                                  for n in accepted if found[n]], default=0))
        checks = dict(self.checks)
        for number in lost:
            checks[f"message {self.sent[number]['marker'] or number} stored"] = False
        if len(accepted) < len(found):
            checks["every message accepted"] = False
        if numbers_["duplicates"]:
            checks["no duplicates"] = False
        if self.replies:
            numbers_.update(self.tally_replies(rows, log, checks))
        checks.update(self.final(rows))
        return numbers_, checks

    def tally_replies(self, rows, log, checks):
        """accepted = parts the agent sent (text, each file), stored = parts the customer got."""
        mine = [(json.dumps(c["params"]), c["result"]) for c in log if c["token"] == self.token]
        status = {r["id"]: r["status"] for r in rows}
        got = copies = failed = 0
        late = 0
        for reply in self.replies:
            missing = []
            for part in reply["parts"]:
                hits = [result for params, result in mine if part in params]
                got += bool(hits)
                copies += max(0, len(hits) - 1)
                if hits:
                    first = hits[0][0] if isinstance(hits[0], list) else hits[0]
                    late = max(late, first["date"] - reply["at"])
                else:
                    missing.append(part)
            if missing and status.get(reply["id"]) == 3:
                failed += len(missing)
            elif missing:
                checks[f"reply {reply['id']}{reply['after']} looks sent, but the customer did not get {', '.join(missing)}"] = False
        if copies and not self.may_repeat:
            checks["customer got everything once"] = False
        return dict(accepted=sum(len(r["parts"]) for r in self.replies), stored=got, duplicates=copies,
                    late=late, shown_as_failed=failed)


def customer():
    return 7_000_000_000 + next(numbers)


# --- scenarios without restarts, all at the same time -----------------------

def repeat(case):
    """The same update five times at once and again later is one message."""
    updates = [case.update(customer()), case.update(customer()), case.update(customer(), business=True)]
    case.push(*updates * 5, lanes="all")
    wait(case.stored, 20)
    time.sleep(3)
    case.push(*updates)
    # All six copies must reach Jeli, otherwise "no duplicates" proves nothing.
    case.checks["all 6 copies delivered"] = bool(wait(lambda: all(
        bot("/deliveries").get(n, {}).get("oks") == 6 for n in case.sent), 20))


def same_ids(case):
    """Equal message numbers: of two customers, and of one customer under different updates."""
    one, two, three = customer(), customer(), customer()
    case.push(case.update(one, message_id=5), case.update(two, message_id=5),
              case.update(three, message_id=5), case.update(three, message_id=5))


def first_burst(case):
    """A new customer sends eight messages at the same moment: one conversation. Three customers in turn."""
    case.faults(dict(method="getUserProfilePhotos", delay=0.3, times=99))
    for _ in range(3):
        chat = customer()
        case.push(*(case.update(chat) for _ in range(8)), lanes="all")
        wait(case.stored, 20)

    def final(rows):
        got = len({r["conversation_id"] for r in rows})
        return {f"one conversation per customer, got {got} for 3": got == 3}
    case.final = final


def broken_file(case, *rules, outage, permanent=False):
    """Photo with a caption and photo alone. Text at once, a note while the file is missing, then the file."""
    case.faults(*rules)
    case.push(case.update(customer(), photo=True), case.update(customer(), photo=True, text=False))

    def look(number, rows):
        """(message is there, the agent can see that a file is missing, files)"""
        one, hits = case.sent[number], case.found(rows)[number]
        if not hits:
            return False, False, 0
        attrs = json.dumps(hits[0]["attrs"] or {})
        visible = (hits[0]["content"] or "").replace(one["marker"] or "", "").strip()
        private = any(r["private"] and r["chat"] == one["chat"] for r in rows)
        # What the dashboard draws: message text, a private note, the red error line, "unsupported message".
        error = re.search(r'external_error\W+[^\W\d]', attrs) or re.search(r'is_unsupported\W+true', attrs)
        return True, bool(visible or private or error), hits[0]["files"]

    start, text_at, noted = time.time(), None, set()
    while time.time() - start < outage:
        rows = case.rows() or []
        now = {n: look(n, rows) for n in case.sent}
        if not text_at and all(there for there, _, _ in now.values()):
            text_at = time.time() - start
        noted |= {n for n, (_, note, files) in now.items() if note and not files}
        if text_at and len(noted) == len(case.sent):
            break
        time.sleep(1)
    case.checks[f"message visible within {QUICK} s"] = text_at is not None and text_at <= QUICK
    case.checks["note that a file did not load"] = len(noted) == len(case.sent)

    def final(rows):
        now = [look(n, rows) for n in case.sent]
        if permanent:
            return {"note stays": all(note for _, note, _ in now)}
        return {"file arrived later": all(files == 1 for _, _, files in now),
                "note is gone": all(there and not note for there, note, _ in now)}
    case.final = final


def file_5xx(case):
    broken_file(case, dict(method="getFile", fault=502, text="Bad Gateway", seconds=25), outage=25)


def file_timeout(case):
    """The connection hangs, then breaks. Holds the few queue threads, so it runs after the quick ones."""
    broken_file(case, dict(method="getFile", fault="drop", delay=8, seconds=20), outage=25)


def file_cut(case):
    broken_file(case, dict(method="download", fault="half", seconds=25), outage=25)


def file_too_big(case):
    broken_file(case, dict(method="getFile", fault=400, text="Bad Request: file is too big", seconds=3600),
                outage=25, permanent=True)


def retry_reply(case, files, method, skip=0):
    """One file is refused once, the agent presses Retry: the customer gets every part exactly once."""
    talk = case.talk()
    case.faults(dict(method=method, fault=400, text="Bad Request: PHOTO_INVALID_DIMENSIONS", times=1, skip=skip))
    reply = case.reply(talk, files)
    seen = wait(lambda: (s := case.reply_status(reply))["status"] == 3 or s["source_id"], 30)
    if seen and case.reply_status(reply)["status"] == 3:
        case.checks["retry accepted"] = api("POST", f"{reply['path']}/{reply['id']}/retry")[0] == 200
        wait(lambda: case.reply_status(reply)["source_id"], 20)
    case.final = lambda rows: {"reply is not failed at the end": all(r["status"] != 3 for r in rows if r["id"] == reply["id"])}


def rejected_reply(case, phase):
    chat, conversation = case.talk()
    path = f"/conversations/{conversation}/messages"
    text = f"r{next(numbers):09}"
    request = dict(content=text, content_attributes={"test_marker": phase})
    if phase != "plain":
        request["echo_id"] = str(uuid.uuid4())
        request["content_attributes"]["client_echo_id"] = request["echo_id"]

    case.faults(dict(method="sendMessage", chat=chat, fault=400, text="Bad Request: rejected"))
    status, body = api("POST", path, request)
    if status != 200:
        raise RuntimeError(f"{phase}: create returned HTTP {status}")
    reply = dict(id=body["id"], path=path, parts=[text], at=time.time(), after=f" ({phase})")
    case.replies.append(reply)  # tally_replies counts every successful Telegram send of this text
    failed = wait(lambda: (r := case.reply_status(reply))["status"] == 3 and r, 30)
    if not failed:
        raise RuntimeError(f"{phase}: Telegram rejection did not mark the reply failed")
    case.checks[f"{phase}: original echo and error saved"] = (
        failed["attrs"].get("client_echo_id") == request.get("echo_id") and bool(failed["attrs"].get("external_error")))
    return reply, request


def retry_two_operators(case):
    """A lost the create response. B retries the saved failure. A repeats the original POST."""
    for phase in ("plain", "delivered", "pending"):
        reply, request = rejected_reply(case, phase)
        if phase == "pending":
            case.faults(dict(method="sendMessage", delay=15))
        headers = {} if phase == "plain" else {"Api-Access-Token": OPERATOR_B}
        status, _ = api("POST", f"{reply['path']}/{reply['id']}/retry", headers=headers)
        case.checks[f"{phase}: retry accepted"] = status == 200
        if phase == "pending":
            case.checks["pending: Telegram held B's retry"] = held(case, "sendMessage")
        else:
            case.checks[f"{phase}: retry delivered"] = bool(wait(lambda: case.reply_status(reply)["source_id"], 30))
        current = case.reply_status(reply)
        expected = {"client_echo_id": request["echo_id"]} if phase != "plain" else {}
        case.checks[f"{phase}: retry cleared all attributes except the echo"] = current["attrs"] == expected
        if phase == "plain":
            continue
        status, body = api("POST", reply["path"], request)
        case.checks[f"{phase}: A got the original id and current status"] = (
            status == 200 and body.get("id") == reply["id"] and body.get("status") == "sent"
            and current["status"] == 0 and body.get("source_id") == current["source_id"])
        if phase == "pending":
            case.checks["pending: A repeated before delivery"] = (
                current["source_id"] is None and bool(bot("/waiting").get(f"{case.token} sendMessage")))

    def final(rows):
        checks = {}
        for reply in case.replies:
            matches = [r for r in rows if r["content"] == reply["parts"][0]]
            checks[f"{reply['after']}: one saved reply, got {len(matches)}"] = (
                len(matches) == 1 and matches[0]["id"] == reply["id"] and matches[0]["status"] == 0
                and bool(matches[0]["source_id"]))
        return checks
    case.final = final


def reply_photo(case):
    retry_reply(case, [".png"], "sendMediaGroup")


def reply_documents(case):
    retry_reply(case, [".txt", ".txt"], "sendDocument", skip=1)


def reply_errors(case):
    """429, 500, an HTML page of a broken gateway, a closed connection. Delivered or visibly failed."""
    talks = [case.talk() for _ in range(4)]
    faults = [dict(fault=429, text="Too Many Requests: retry after 3"), dict(fault=500), dict(fault="html"), dict(fault="drop")]
    case.faults(*(dict(fault, method="sendMessage", chat=talk[0]) for fault, talk in zip(faults, talks)))
    for fault, talk in zip(faults, talks):
        case.reply(talk, after=f" ({fault['fault']})")


def echo(case):
    """The phone sends the same reply twice at once and again later. One client_echo_id is one message, no id is two."""
    _, conversation = case.talk()
    path = f"/conversations/{conversation}/messages"

    def twice(kind, key):
        text, files = f"r{next(numbers):09}", [f"f{next(numbers):09}.png"] * (kind != "json")
        attributes = {"client_echo_id": key} if key else {}
        if kind == "json":
            request = [dict(content=text, content_attributes=attributes)]
        elif kind == "form":
            request = multipart([("content", text), ("content_attributes", json.dumps(attributes))], files)
        else:
            request = multipart([("content", text), *((f"content_attributes[{k}]", v) for k, v in attributes.items())], files)
        with cf.ThreadPoolExecutor(2) as pool:
            answers = list(pool.map(lambda _: api("POST", path, *request), range(2)))
        time.sleep(2)
        answers.append(api("POST", path, *request))
        got = [(status, body.get("id")) for status, body in answers]
        stored = len(sql(f"select id from messages where inbox_id = {case.inbox} and content = '{text}'"))
        if key:
            case.checks[f"{kind} with an id: one message, one answer; stored {stored}, answers {got}"] = (
                stored == 1 and len(set(got)) == 1 and got[0][0] == 200)
            case.replies.append(dict(id=got[0][1], path=path, parts=[text, *files], at=time.time(), after=f" ({kind})"))
        else:
            case.checks[f"{kind} without an id: every request is a message, as before; stored {stored}, answers {got}"] = (
                stored == 3 and len({i for _, i in got}) == 3)
    for kind in ("json", "form", "form with brackets"):
        twice(kind, str(uuid.uuid4()))
    twice("json", None)


def webhook_refused(case):
    """Telegram refuses setWebhook: an error for the owner, no dead inbox, and the second try works."""
    case.faults(dict(method="setWebhook", fault=500, seconds=8))
    status = case.connect()
    left = sql(f"select id from inboxes where name = '{case.title}'")
    channels = sql(f"select id from channel_telegram where bot_name = 'jeli_{case.id}_bot'")
    case.checks[f"error instead of a silent success, got HTTP {status}"] = 400 <= status < 600
    case.checks["no dead inbox left"] = left == [] and channels == []
    time.sleep(8)
    status = case.connect()
    case.checks[f"second try connects, got HTTP {status}"] = status == 200
    if status == 200:
        case.push(case.update(customer()))


def slow(case):
    """Telegram answers in 20-30 s to two customers, the others keep writing."""
    case.faults(dict(method="getUserProfilePhotos", delay=20, times=2), dict(method="getFile", delay=30, times=2))
    case.push(case.update(customer(), photo=True), case.update(customer(), photo=True))
    time.sleep(2)
    case.stream(count=60, customers=20, seconds=20)
    wait(case.stored, 90)


# --- breakages of the whole stand, one after another, always in the main thread ------

def settle(cases, seconds=100):
    """Until everything is stored, or nothing moves any more."""
    calm = 0
    end = time.time() + seconds
    while time.time() < end and calm < 4:
        if all(case.stored() for case in cases):
            return
        seen = bot("/deliveries")
        quiet = all(seen.get(n, {}).get("accepted") for case in cases for n in case.sent) and idle(count_running=False)
        calm = calm + 1 if quiet else 0
        time.sleep(1)


def midstream(case, count=60, seconds=12):
    # A normal round trip to Telegram. Without it a kill rarely hits a job at work.
    case.faults(dict(method="getUserProfilePhotos", delay=0.15, times=10**6))
    case.stream(count, seconds=seconds)
    time.sleep(5)


def held(case, method, seconds=30):
    """Telegram is holding a call right now, so the job that made it is not finished."""
    return bool(wait(lambda: bot("/waiting").get(f"{case.token} {method}"), seconds, 0.1))


def restart_sidekiq(verb="kill"):
    docker(verb, "sidekiq")
    docker("start", "sidekiq")


def sidekiq_kill(case):
    """SIGKILL of the queue worker in the middle of 120 messages from 20 customers."""
    midstream(case, count=120)
    # The kill must hit messages that are not stored yet, otherwise "nothing lost" is only luck.
    case.faults(dict(method="getFile", delay=30, times=3))
    case.push(*(case.update(customer(), photo=True) for _ in range(3)))
    case.checks["the kill hit a job at work, otherwise this run proves nothing"] = held(case, "getFile", 90)
    restart_sidekiq()
    settle([case])


def reply_kill(case):
    """SIGKILL of the queue worker while 30 replies go out: every reply is delivered or visibly failed."""
    case.may_repeat = True  # killed between "sent" and "saved" nobody can tell, a copy is better than a loss
    talks = [case.talk() for _ in range(5)]
    case.faults(dict(method="sendMessage", delay=0.7, times=10**6))
    with cf.ThreadPoolExecutor(5) as pool:
        list(pool.map(lambda talk: [case.reply(talk) for _ in range(6)], talks))
    case.checks["the kill hit a job at work, otherwise this run proves nothing"] = held(case, "sendMessage")
    restart_sidekiq()
    wait(lambda: idle(count_running=False), 45)


def sidekiq_stop(case):
    midstream(case, count=120)
    restart_sidekiq("stop")
    settle([case])


def rails_restart(case):
    midstream(case)
    docker("restart", "rails")
    wait(healthy, 90)
    settle([case])


def redis_restart(case):
    midstream(case)
    docker("restart", "redis")
    settle([case])


def redis_kill(case):
    midstream(case)
    docker("kill", "redis")
    time.sleep(1)
    docker("start", "redis")
    settle([case])


def postgres_restart(case):
    midstream(case)
    docker("restart", "postgres")
    settle([case])


def postgres_down(case):
    """No database for three minutes, customers keep writing all the time."""
    midstream(case, count=100, seconds=200)
    docker("stop", "postgres")
    time.sleep(180)
    docker("start", "postgres")


def poison(case):
    """A photo that kills the worker every time: three deaths, then the dead set and one letter without private data."""
    case.faults(dict(method="getFile", delay=30, times=99))
    update = case.update(customer(), photo=True)
    marker = case.sent.pop(str(update["update_id"]))["marker"]  # it must not be stored, the checks are below
    case.push(update)
    for i in range(1, 4):
        if not held(case, "getFile", 60):
            case.checks[f"the job came back after death {i - 1}"] = False
            break
        restart_sidekiq()
    case.checks["in the dead set after 3 deaths"] = bool(wait(lambda: marker in redis("zrange", "dead", "0", "-1"), 60))

    def letters():
        found = parsed(http("GET", MAIL + "/api/v1/messages?limit=200")[1]).get("messages", [])
        return [m for m in found if "задача не выполнена" in m["Subject"]]
    wait(letters, 30)
    case.push(case.update(customer()))
    case.checks["sidekiq lives on and stores the next message"] = bool(wait(case.stored, 60))
    time.sleep(5)
    mine = letters()
    case.checks[f"one letter about the dead job, got {len(mine)}"] = len(mine) == 1
    text = "".join(http("GET", f"{MAIL}/api/v1/message/{m['ID']}/raw")[1].decode() +
                   json.dumps(parsed(http("GET", f"{MAIL}/api/v1/message/{m['ID']}")[1]), ensure_ascii=False) for m in mine)
    print("  letter:", *(parsed(http("GET", f"{MAIL}/api/v1/message/{m['ID']}")[1]).get("Text", "").strip() for m in mine), sep="\n    ")
    case.checks["no token or customer text in the letter"] = bool(mine) and not any(
        secret in text for secret in (case.token, marker, "Dana", TOKEN))


def health(case):
    """/jeli/health names the broken part, jeli-uptime.sh turns red, both are green after the repair."""
    good = dict(database="ok", worker="ok", queue="ok")
    slowest = [0]

    def state():
        begin = time.time()
        status, body = http("GET", APP + "/jeli/health", timeout=20)
        slowest[0] = max(slowest[0], time.time() - begin)
        return status, parsed(body)

    def uptime():
        return sp.run(["bash", str(UPTIME), APP], env={**os.environ, "PAUSE": "2"}, stdout=sp.PIPE, stderr=sp.STDOUT, timeout=100)

    def look(name, wanted, seconds):
        begin, slowest[0] = time.time(), 0
        right = bool(wait(lambda: state() == wanted, seconds))
        after = [state() for _ in range(3)]  # the first answer may be a lucky one
        case.checks[f"{name}: /jeli/health shows {wanted} and stays so, got {after}"] = right = right and after == [wanted] * 3
        print(f"  health: {name}: {after[0]} after {time.time() - begin:.0f} s", flush=True)
        case.checks[f"{name}: /jeli/health answers within 5 s, the slowest took {slowest[0]:.0f} s"] = slowest[0] <= 5
        done = uptime()
        case.checks[f"{name}: jeli-uptime.sh is {'green' if wanted[0] == 200 else 'red'}, it said {done.stdout.decode().strip()[:200]}"] = (
            done.returncode == (0 if wanted[0] == 200 else 1))
        return right

    if not look("all well", (200, good), 20):
        return
    for service, broken in (("postgres", dict(database="failing")), ("redis", dict(worker="failing", queue="failing")),
                            ("sidekiq", dict(worker="failing"))):
        docker("kill", service)
        time.sleep(3)  # the container disappears together with its name and address
        # Sidekiq strikes a killed worker off its list within 2 minutes: 60 s of the last heartbeat, a cleanup once in 60 s.
        look(f"{service} is dead", (503, {**good, **broken}), 130 if service == "sidekiq" else 60)
        docker("start", service)
        look(f"{service} is back", (200, good), 60)

    docker("pause", "sidekiq")  # the process is there, but takes nothing
    case.push(*(case.update(customer()) for _ in range(12)))  # it still swallows one for each of its 5 threads
    wait(lambda: redis("llen", "queue:default").strip() not in ("", "0"), 20)
    oldest = redis("lindex", "queue:default", "-1").strip()
    long_ago = re.sub(r'("enqueued_at":)([\d.]+)', lambda m: m[1] + str(float(m[2]) - 300), oldest)
    redis("lset", "queue:default", "-1", long_ago)
    look("queue is stuck", (503, {**good, "queue": "failing"}), 20)
    docker("unpause", "sidekiq")
    look("queue moves again", (200, good), 60)


TOGETHER = [repeat, same_ids, first_burst, reply_photo, reply_documents, reply_errors, echo, webhook_refused]
FILES = [file_5xx, file_cut, file_too_big]  # they measure seconds, so without the crowd above
# Three servers at the same time. On one server: TOGETHER at once, then FILES at once, the others one after another.
SERVERS = dict(calm=[*TOGETHER, retry_two_operators, *FILES, file_timeout, slow, health],
               worker=[sidekiq_kill, reply_kill, sidekiq_stop, rails_restart, poison],
               base=[redis_restart, redis_kill, postgres_restart, postgres_down])
NAMES = [f.__name__ for group in SERVERS.values() for f in group]


def attempt(scenario, case):
    try:
        scenario(case)
    except Exception as error:  # a broken scenario is a FAIL, the others go on
        case.error = f"{type(error).__name__}: {error}"
        traceback.print_exc()


def where():
    """Lost messages: still waiting in the queue, given up (dead), or gone."""
    dead = redis("zrange", "dead", "0", "-1")
    waiting = redis("zrange", "retry", "0", "-1") + redis("zrange", "schedule", "0", "-1") + \
        redis("lrange", "queue:default", "0", "-1") + redis("hvals", "jeli:inflight")

    def place(number):
        needle = re.compile(rf'"update_id\\*":{number}\b')
        return "given up" if needle.search(dead) else "still waiting" if needle.search(waiting) else "gone"
    return place


def serve(scenarios, wrong):
    """One server from start to verdict."""
    begin = time.time()

    def say(text):
        print(f"  {time.strftime('%T')} {PROJECT} {time.time() - begin:4.0f} s  {text}", flush=True)
    start(scenarios)
    say("ready")
    cases = {f.__name__: Case(f.__name__) for f in scenarios}
    for case in cases.values():
        if case.name != "webhook_refused" and (status := case.connect()) != 200:
            raise RuntimeError(f"cannot connect a bot for {case.name}: HTTP {status}")

    def verdicts():
        seen, log, place = bot("/deliveries"), bot("/sent"), where()
        result = {}
        for name, case in cases.items():
            numbers_, checks = case.tally(seen, log)
            numbers_["accepted"] += wrong
            if wrong:
                checks["accepted = stored (--wrong expects one message more than was sent)"] = numbers_["accepted"] == numbers_["stored"]
            failed = [text for text, good in checks.items() if not good]
            if case.error:
                failed.append(case.error)
            lost = [n for n in case.sent if f"message {case.sent[n]['marker'] or n} stored" in failed]
            result[name] = dict(numbers_, late=round(max(0, numbers_["late"]), 1), passed=not failed, failed=failed,
                                lost={kind: [n for n in lost if place(n) == kind] for kind in {place(n) for n in lost}})
        return result

    pool = cf.ThreadPoolExecutor(16)
    for together in TOGETHER, FILES:
        if jobs := [pool.submit(attempt, f, cases[f.__name__]) for f in scenarios if f in together]:
            cf.wait(jobs)
            say("together: " + ", ".join(f.__name__ for f in scenarios if f in together))
    for scenario in scenarios:
        if scenario not in TOGETHER + FILES:
            if scenario is health:
                wait(idle, 60)  # let late files arrive before the breakages
            attempt(scenario, cases[scenario.__name__])
            say(scenario.__name__)
    end = min(time.time() + RECOVERY, DEADLINE - 30)
    # Good numbers count only when no work is left: a job that comes back may still add a copy.
    moved = time.time()
    while True:
        result, quiet = verdicts(), idle()
        moved = moved if quiet else time.time()
        if quiet and all(r["passed"] for r in result.values()) or time.time() > min(end, moved + SILENCE):
            break
        time.sleep(3)
    say("verdict" if idle() else "verdict, work is still left in the queue")
    return result


# --- all servers -------------------------------------------------------------

def leftovers(project, kind):
    command = dict(container=["ps", "-a"]).get(kind, [kind, "ls"])
    return sh("docker", *command, "-q", "--filter", f"label=com.docker.compose.project={project}").split()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--only", help="names with commas")
    parser.add_argument("--stock", action="store_true")
    parser.add_argument("--wrong", action="store_true", help="expect one message too many: must end with FAIL")
    parser.add_argument("--list", action="store_true")
    parser.add_argument("--serve", type=Path, help=argparse.SUPPRESS)  # one server, started by run.py itself
    args = parser.parse_args()
    if args.list:
        return print("\n".join(NAMES))
    names = args.only.split(",") if args.only else NAMES
    if set(names) - set(NAMES):
        parser.error("unknown: " + ", ".join(set(names) - set(NAMES)))
    if args.serve:
        scenarios = [f for group in SERVERS.values() for f in group if f.__name__ in names]
        args.serve.write_text(json.dumps(serve(scenarios, int(args.wrong)), ensure_ascii=False))
        sys.stdout.flush()
        os._exit(0)  # scenario threads may still be waiting

    signal.signal(signal.SIGTERM, signal.default_int_handler)
    signal.signal(signal.SIGHUP, signal.default_int_handler)
    begin, prefix, code = time.time(), f"jeli-delivery-{os.getpid()}", 0
    image = STOCK if args.stock else prefix
    groups = {name: [f.__name__ for f in group if f.__name__ in names] for name, group in SERVERS.items()}
    groups = {name: group for name, group in groups.items() if group}
    children, results, new_images = {}, {}, []
    work = Path(tempfile.mkdtemp(prefix="jeli-delivery-"))
    os.environ.update(IMAGE=image, NET="0", APP="0", MAIL="0", BOT="0", KEY=secrets.token_hex(32), WORK=str(work), COMPOSE_DISABLE_ENV_FILE="1")
    try:
        sh("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", str(work / "bot.key"), "-out", str(work / "bot.pem"),
           "-days", "2", "-subj", "/CN=api.telegram.org", "-addext", "subjectAltName=DNS:api.telegram.org")
        work.chmod(0o755)
        os.environ["PROJECT"] = globals()["PROJECT"] = prefix
        new_images = [i for i in {STOCK, *compose("config", "--images").split()} if not sh("docker", "image", "ls", "-q", i).strip()]
        with cf.ThreadPoolExecutor(2) as pool:
            rest = pool.submit(compose, "pull", "-q", "postgres", "redis", "mailpit", "bot", seconds=300)
            sh("docker", "pull", "-q", STOCK, seconds=300)
            if not args.stock:
                sh("docker", "build", "-q", "-t", image, str(HERE.parents[1]), seconds=300)
            rest.result()
        print(f"  images ready, {time.time() - begin:.0f} s", flush=True)
        end = time.time() + LIMIT
        os.environ["DEADLINE"] = str(end)
        for i, (name, group) in enumerate(groups.items()):
            doors = [socket.create_server(("127.0.0.1", 0)) for _ in range(3)]
            own = dict(zip(("APP", "MAIL", "BOT"), (str(door.getsockname()[1]) for door in doors)),
                       NET=str(os.getpid() % 80 * 3 + i), PROJECT=f"{prefix}-{name}")
            for door in doors:
                door.close()
            command = [sys.executable, "-u", __file__, "--only", ",".join(group), "--serve", str(work / name)] + ["--wrong"] * args.wrong
            children[name] = sp.Popen(command, env={**os.environ, **own}, start_new_session=True)
        for name, child in children.items():
            try:
                child.wait(max(1, end - time.time()))
            except sp.TimeoutExpired:
                print(f"server {name}: no verdict in {LIMIT} s", flush=True)
            if child.returncode == 0:
                results.update(json.loads((work / name).read_text()))
    except KeyboardInterrupt:
        code = 130
    except Exception:
        traceback.print_exc()
        code = 2
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, signal.SIG_IGN)

    REPORTS.mkdir(parents=True, exist_ok=True)
    for name, child in children.items():
        if child.poll() is None:
            os.killpg(child.pid, signal.SIGKILL)
            child.wait()
        (REPORTS / f"{name}.log").write_text(sh("docker", "compose", "-p", f"{prefix}-{name}", "-f", str(HERE / "compose.yaml"),
                                                "logs", "--no-color", "-t", "rails", "sidekiq", check=False))
        for kind, remove in dict(container=["rm", "-fv"], volume=["volume", "rm", "-f"], network=["network", "rm"]).items():
            if found := leftovers(f"{prefix}-{name}", kind):
                sh("docker", *remove, *found, check=False)
        if left := [i for kind in ("container", "volume", "network") for i in leftovers(f"{prefix}-{name}", kind)]:
            print("LEFT BEHIND:", *left)
            code = code or 2
    if new_images:
        sh("docker", "image", "rm", *new_images, check=False)
    for file in work.iterdir():
        file.unlink()
    work.rmdir()

    for name in names:
        if not (r := results.get(name)):
            continue
        visible = f"  shown as failed {r['shown_as_failed']}" if r.get("shown_as_failed") else ""
        print(f"{'PASS' if r['passed'] else 'FAIL'}  {name:17} accepted {r['accepted']:3}  stored {r['stored']:3}  "
              f"duplicates {r['duplicates']:2}  late {r['late']:5} s{visible}")
        for text in r["failed"][:6]:
            print("        -", text)
        if len(r["failed"]) > 6:
            print(f"        - and {len(r['failed']) - 6} more")
        for kind, lost in r["lost"].items():
            print(f"        {len(lost)} not stored: {kind}")
    if broken := [name for name in names if name not in results]:
        print("no result, the runner broke:", ", ".join(broken))
        code = code or 2
    failed = [name for name in names if not results.get(name, {}).get("passed")]
    if args.stock:
        missed = [name for name, text in KNOWN.items() if name in names and not any(text in f for f in results.get(name, {}).get("failed", []))]
        print("known defects:", ", ".join(f"{name} {'MISSED' if name in missed else 'caught'}" for name in KNOWN if name in names))
        code = code or int(bool(missed))
    else:
        code = code or int(bool(failed))
    print(f"{'stock' if args.stock else 'overlay'}: {len(names) - len(failed)} PASS, {len(failed)} FAIL, {time.time() - begin:.0f} s, exit {code}")
    (REPORTS / "report.log").write_text(json.dumps(results, ensure_ascii=False, indent=1))
    sys.exit(code)


if __name__ == "__main__":
    main()
