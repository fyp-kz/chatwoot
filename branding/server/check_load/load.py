#!/usr/bin/env python3
"""How many messages per minute does Jeli hold, and what gives up first? Needs Docker (2 cores, 7 GB) and openssl, under 12 minutes.

    load.py            50 cabinets, a stream that grows until messages are 30 s late, a table and one sentence
    load.py --stock    the same on unmodified Chatwoot
    load.py --wrong    expects one message more than was sent: must end with FAIL

The disposable server, the fake Telegram, the cleanup and the exit codes are those of ../check_delivery/run.py.
Not in the numbers: Cloudflare and Traefik in front, files, open dashboards, a database with years of messages.
"""
import json
import os
from pathlib import Path
import random
import re
import subprocess as sp
import sys
import threading
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "check_delivery"))
import run  # noqa: E402

CABINETS = 50
STEP = 30          # seconds
GROWTH = 1.2       # every step is so much faster
LATE = 30          # p95 above it: the end of the growth
KEPT = 5           # p95 up to it: the server holds this step
BURST = 300        # messages of the noisy cabinet at one moment
PARTS = "rails", "sidekiq", "postgres", "redis", "bot"
# GitHub gives a different processor every time. Seconds of one core for this work make two machines comparable,
# the same line in the sidekiq container of the real server tells how far these numbers are from it.
SPEED = """puts 3.times.map { t = Process.clock_gettime(1)
  30_000.times { |i| JSON.parse(JSON.generate((1..20).to_h { |k| [k.to_s, "text #{i}"] })) }
  Process.clock_gettime(1) - t }.min"""
COOLIFY = HERE.parents[2] / "docker-compose.coolify.yaml"

# Working hours are off: otherwise the night adds an answer to every message and the limit depends on the clock.
SEED = """
COUNT.times do |i|
  owner = User.new(name: 'Owner', email: "owner#{i}@jeli.test", password: password).tap(&:skip_confirmation!)
  owner.save!
  cabinet = Account.create!(name: "Cabinet #{i}")
  AccountUser.create!(account: cabinet, user: owner, role: :administrator)
  channel = Channel::Telegram.create!(account: cabinet, bot_token: "#{1000 + i}:load")
  inbox = Inbox.create!(account: cabinet, name: 'Telegram', channel: channel)
  next unless defined?(Jeli::BusinessPreset)

  Jeli::BusinessPreset.apply(account: cabinet, key: %w[shop beauty delivery school other][i % 5], inbox: inbox) || raise('preset')
  inbox.reload.update!(working_hours_enabled: false)
end
""".replace("COUNT", str(CABINETS))


def compose(*command, **more):
    files = (part for folder in (run.HERE, HERE) for part in ("-f", str(folder / "compose.yaml")))
    return run.sh("docker", "compose", "-p", run.PROJECT, *files, *command, **more)


# --- arithmetic, checked at the bottom ---------------------------------------

def pct(values, part):
    values = sorted(values)
    return values[min(len(values) - 1, int(len(values) * part))] if values else 0


def held(rows):
    """The rate at which p95 passes KEPT, between the last step that was not late and the next one.
    A backlog only moves forward, so a later good step outweighs a hiccup."""
    late = [max(r["p95"], r["accept"]) for r in rows]
    good = [i for i, r in enumerate(rows) if late[i] <= KEPT and not r["errors"]]
    if not good:
        return 0
    i = good[-1]
    if i + 1 == len(rows) or rows[i + 1]["errors"]:
        return rows[i]["rate"]
    return rows[i]["rate"] + (rows[i + 1]["rate"] - rows[i]["rate"]) * (KEPT - late[i]) / (late[i + 1] - late[i])


def megabytes(text):
    number, unit = re.match(r"([\d.]+)(\w+)", text).groups()
    return float(number) * dict(B=1e-6, KiB=1 / 1024, MiB=1, GiB=1024)[unit]


# --- what is seen from outside ------------------------------------------------

def marker(number):
    return f"m{int(number):09}"


def watch(shown):
    """marker -> when the message went out to the open cabinet of the owner (the live update that draws it)."""
    pipe = sp.Popen(["docker", "exec", f"{run.PROJECT}-redis-1", "sh", "-c", 'REDISCLI_AUTH=$REDIS_PASSWORD exec redis-cli "$@"', "-",
                     "psubscribe", "*action_cable*"], stdout=sp.PIPE, stderr=sp.DEVNULL)
    for line in pipe.stdout:
        if b'"event":"message.created"' in line and (found := re.search(rb'"content":"(m\d{9})', line)):
            shown.setdefault(found[1].decode(), time.time())


def queue():
    out = run.redis("eval", run.QUEUES, "0", str(int(time.time()))).split()
    return sum(map(int, out)) if len(out) == 2 else None


def sample(samples):
    while True:
        out = run.sh("docker", "stats", "--no-stream", "--format", "{{.Name}} {{.CPUPerc}} {{.MemUsage}}",
                     *(f"{run.PROJECT}-{part}-1" for part in PARTS), check=False)
        rows = [line.split() for line in out.splitlines()]
        samples.append((time.time(), queue() or 0, {r[0].split("-")[-2]: (float(r[1][:-1]), megabytes(r[2])) for r in rows}))


def owner(cabinet, stop, opened, replied):
    """The owner of the busiest cabinet: opens the list of dialogs (both requests of the page), answers the newest one."""
    base, key = f"{run.APP}/api/v1/accounts/{cabinet.account}/conversations", {"Api-Access-Token": cabinet.key}
    while not stop.wait(2):
        at = time.time()
        status, body = run.http("GET", base + "?status=open&assignee_type=all&page=1", headers=key)
        meta, _ = run.http("GET", base + "/meta?status=open&assignee_type=all", headers=key)
        opened.append((at, time.time() - at, status == meta == 200))
        if talks := run.parsed(body).get("data", {}).get("payload"):
            at, text = time.time(), f"r{next(run.numbers):09}"
            status, _ = run.http("POST", f"{base}/{talks[0]['id']}/messages", {"content": text}, key)
            replied.append((at, time.time() - at, status == 200, text))


def limits():
    """The limits Docker really applies. Memory must be that of the production file."""
    wanted = {name: int(size) for name, size in re.findall(r"^  (\w+):\n(?:(?!  \w).*\n)*?    mem_limit: (\d+)m", COOLIFY.read_text(), re.M)}
    info = json.loads(run.sh("docker", "info", "--format", "{{json .}}"))
    cpu = re.search(r"model name\s*: (.*)", Path("/proc/cpuinfo").read_text()) if Path("/proc/cpuinfo").exists() else None
    print(f"  machine: {info['NCPU']} cores ({cpu[1] if cpu else info['Architecture']}), {info['MemTotal'] / 2**30:.0f} GB")
    for part in PARTS[:4]:
        host = json.loads(run.sh("docker", "inspect", f"{run.PROJECT}-{part}-1"))[0]["HostConfig"]
        print(f"  {part:8} memory {host['Memory'] // 2**20} MB, cores {host['CpusetCpus']} (shared by all four)")
        if host["Memory"] != wanted[part] * 2**20:
            raise RuntimeError(f"{part}: {COOLIFY.name} says {wanted[part]} MB")
    print("  rails 1 process with 5 threads, sidekiq 1 process with 5 threads, every call to Telegram takes 0.15 s", flush=True)
    speed = float(run.sh("docker", "exec", f"{run.PROJECT}-sidekiq-1", "ruby", "-rjson", "-e", SPEED))
    print(f"  speed of one core: {speed:.2f} s for the test work", flush=True)
    return info["NCPU"], speed


# --- the scenario ---------------------------------------------------------------

def load(case):
    cores, speed = limits()
    cabinets = []
    for i, row in enumerate(run.sql("""select a.id account, t.token from accounts a join account_users u on u.account_id = a.id
            join access_tokens t on t.owner_type = 'User' and t.owner_id = u.user_id where a.name like 'Cabinet %' order by a.id""")):
        cabinet = run.Case(f"cabinet{i}")
        cabinet.token, cabinet.account, cabinet.key, cabinet.customers = f"{1000 + i}:load", row["account"], row["token"], []
        cabinets.append(cabinet)
        cabinet.faults(*(dict(method=method, delay=0.15, times=10**9) for method in ("getUserProfilePhotos", "sendMessage")))
    if len(cabinets) != CABINETS:
        raise RuntimeError(f"{len(cabinets)} cabinets")
    quiet, noisy, *others = cabinets
    dice = random.Random(1)
    shown, samples, opened, replied, every, stop = {}, [], [], [], {}, threading.Event()
    threading.Thread(target=watch, args=(shown,), daemon=True).start()
    threading.Thread(target=sample, args=(samples,), daemon=True).start()
    time.sleep(3)

    def newcomer(cabinet):
        cabinet.customers.append(run.customer())
        return cabinet.customers[-1]

    def pour(plan, begin):
        """plan: (cabinet, customer, second). Returns update_id -> when it is due."""
        due, batches = {}, {}
        for cabinet, chat, at in plan:
            update = cabinet.update(chat)
            if update["message"]["message_id"] == 1:
                update["message"]["text"] += " Сколько стоит доставка?"  # wakes the rules of the cabinet
            due[str(update["update_id"])] = begin + at
            batches.setdefault(cabinet, []).append((update, begin + at))
        every.update(due)
        for cabinet, items in batches.items():
            cabinet.push(*(update for update, _ in items), at=lambda i, items=items: max(0, items[i][1] - time.time()))
        return due

    def stream(rate):
        """A fifth goes to the busiest cabinet, a fifth comes from new customers."""
        for i in range(round(rate * STEP)):
            cabinet = noisy if dice.random() < 0.2 else dice.choice(others)
            yield cabinet, newcomer(cabinet) if dice.random() < 0.2 else dice.choice(cabinet.customers), i / rate

    def settle(due, seconds):
        """When the last message was on the screen and the queue was empty, None = not in time."""
        return run.wait(lambda: all(marker(n) in shown for n in due) and queue() == 0 and time.time(), seconds)

    def figures(step, now, seen):
        begin, end = step["begin"], step["begin"] + STEP
        mine = [(n, seen.get(n, {}).get("accepted")) for n, at in step["due"].items() if at < now]
        lag = [shown.get(marker(n), now) - at for n, at in mine if at]
        inside = [s for s in samples if begin <= s[0] < end and len(s[2]) == len(PARTS)]
        lists, answers = ([o for o in log if begin <= o[0] < end] for log in (opened, replied))
        return dict(rate=step["rate"], sent=len(mine), accepted=len(lag), accept=pct([(at or now) - step["due"][n] for n, at in mine], .95),
                    p50=pct(lag, .5), p95=pct(lag, .95), max=pct(lag, 1),
                    errors=sum(seen[n]["tries"] - seen[n]["oks"] for n, _ in mine if n in seen) + sum(not o[2] for o in lists + answers),
                    list=pct([o[1] for o in lists], .5), list_max=pct([o[1] for o in lists], 1),
                    answer=pct([o[1] for o in answers], .5), answer_max=pct([o[1] for o in answers], 1), texts=[o[3] for o in answers],
                    queue=max([s[1] for s in inside], default=0),
                    done=sum(begin <= at < end for at in shown.values()) / STEP,
                    cpu={p: sum(s[2][p][0] for s in inside) / max(1, len(inside)) for p in PARTS},
                    memory={p: max([s[2][p][1] for s in inside], default=0) for p in PARTS})

    # Warm-up: every cabinet gets its first customer.
    warm = pour([(cabinet, newcomer(cabinet), i / 5) for i, cabinet in enumerate(cabinets)], time.time() + 1)
    if not settle(warm, 60):
        raise RuntimeError(f"warm-up: {sum(marker(n) in shown for n in warm)} of {len(warm)} messages reached the screen")

    # The noisy neighbour. Telegram opens up to 40 connections for one bot, so 40 customers.
    begin, crowd = time.time() + 2, [newcomer(noisy) for _ in range(40)]
    burst = pour([(noisy, crowd[i % 40], 0) for i in range(BURST)], begin)
    calls = pour([(quiet, quiet.customers[0], 1 + 2 * i) for i in range(20)], begin)
    if not settle({**burst, **calls}, 120):
        raise RuntimeError("the burst of one cabinet did not go through in 120 s")
    pace = BURST / (max(shown[marker(n)] for n in burst) - begin)
    held_up = max(shown[marker(n)] - at for n, at in calls.items())
    print(f"  noisy neighbour: {BURST} messages at one moment took {BURST / pace:.0f} s ({pace:.1f} per second), "
          f"a quiet cabinet waited up to {held_up:.1f} s", flush=True)

    threading.Thread(target=owner, args=(noisy, stop, opened, replied), daemon=True).start()
    steps, begin, rate, why = [], time.time() + 3, pace / 2, None
    while not why:
        steps.append(dict(rate=rate, begin=begin, due=pour(stream(rate), begin)))
        time.sleep(max(0, begin + STEP - 3 - time.time()))  # the next step must follow without a gap
        seen = run.bot("/deliveries")
        now = figures(steps[-1], time.time(), seen)
        # Nothing in a step can be seen to wait longer than the step itself, so the step before counts too.
        now["p95"] = max(figures(step, time.time(), seen)["p95"] for step in steps[-2:])
        print(f"  {now['rate']:5.1f} per second: p95 {now['p95']:.1f} s so far, queue {now['queue']}, errors {now['errors']}", flush=True)
        if now["errors"]:
            why = "errors started"
        elif max(now["p95"], now["accept"]) > LATE:
            why = f"p95 above {LATE} s"
        elif time.time() > run.DEADLINE - 120:
            break
        begin, rate = begin + STEP, rate * GROWTH
    end = steps[-1]["begin"] + STEP
    stop.set()
    time.sleep(max(0, end - time.time()))
    empty = settle(every, run.DEADLINE - 45 - time.time())

    def stored():
        return {r["marker"]: r["n"] for r in run.sql("""select substring(content from 'm[0-9]{9}') marker, count(*) n
            from messages where message_type = 0 group by 1""") or []}

    def tally(seen, _log):
        rows = stored()
        accepted = [n for n in every if seen.get(n, {}).get("accepted")]
        checks = {f"message {marker(n)} stored": False for n in accepted if marker(n) not in rows}
        extra = sum(rows.get(marker(n), 1) - 1 for n in every)
        checks.update({"every message accepted": len(accepted) == len(every), "no duplicates": not extra,
                       "every message reached the open cabinet": all(marker(n) in shown for n in accepted),
                       "the queue became empty": bool(empty), "the limit was reached in time": bool(why)})
        return dict(sent=len(every), accepted=len(accepted), stored=sum(marker(n) in rows for n in every), duplicates=extra,
                    late=max((shown[marker(n)] - seen[n]["accepted"] for n in accepted if marker(n) in shown), default=0)), checks
    case.sent = {n: dict(marker=marker(n)) for n in every}
    case.tally = tally

    seen, rows, log = run.bot("/deliveries"), stored(), run.bot("/sent")
    arrived = {c["params"].get("text"): c["result"]["date"] for c in log if c["method"] == "sendMessage"}
    asked = {text: at for at, _, _, text in replied}
    table = [figures(step, time.time(), seen) for step in steps]
    print("\n   per s   sent accepted stored dupl errors |  accept |  on the screen, s  | list, s   | reply, s  | to client | queue |"
          " rails sidekiq MB | CPU, % of a core: rails sidekiq postgres redis fake-Telegram")
    for step, r in zip(steps, table):
        mine = [marker(n) for n in step["due"]]
        reach = max((max(0, arrived.get(text, time.time()) - asked[text]) for text in r["texts"]), default=0)
        print(f"  {r['rate']:6.1f} {r['sent']:6} {r['accepted']:8} {sum(m in rows for m in mine):6} {sum(rows.get(m, 1) - 1 for m in mine):4}"
              f" {r['errors']:6} | {r['accept']:7.2f} | {r['p50']:5.1f} {r['p95']:5.1f} {r['max']:6.1f} | {r['list']:4.1f} {r['list_max']:4.1f}"
              f" | {r['answer']:4.1f} {r['answer_max']:4.1f} | {reach:7.0f} s | {r['queue']:5} | {r['memory']['rails']:5.0f} {r['memory']['sidekiq']:7.0f}   "
              f" | {' '.join(f'{r['cpu'][p]:4.0f}' for p in PARTS)}")
    print("  accept = p95 from the moment Telegram sends to our 2xx. On the screen = from the 2xx to the live update: p50, p95, max. List, reply: p50, max.")
    good, last = held(table), table[-1]
    print(f"  stream stopped: {why or 'out of time, the limit was NOT reached'}. "
          + (f"The queue became empty {empty - end:.0f} s later." if empty else "The queue did NOT become empty."))
    part = "the web server (rails)" if last["errors"] or last["accept"] > KEPT else "the queue worker (sidekiq)"
    print(f"""
  RESULT: a server with 2 cores and {CABINETS} cabinets holds {good * 60:.0f} messages per minute, and {part} gives up first.
  Holds: 95% of the messages are on the owner's screen within {KEPT} s. At {last['rate'] * 60:.0f} per minute it finishes only {last['done'] * 60:.0f}:
  sidekiq takes {last['cpu']['sidekiq']:.0f}% of a core (one Ruby process cannot take more than 100%), all containers {sum(last['cpu'].values()):.0f}% of {cores * 100}%.
  This machine does the test work in {speed:.2f} s. One that needs 1 s would hold about {good * 60 * speed:.0f} per minute: compare runs by this number.
  A noisy cabinet with {BURST} messages at one moment held up a quiet one for {held_up:.0f} s.
""", flush=True)


def bad(rate, p95, errors=0):
    return dict(rate=rate, p95=p95, errors=errors, accept=0)


assert [pct(range(1, 101), p) for p in (.5, .95, 1)] == [51, 96, 100] and pct([], .5) == 0
assert held([bad(1, 1), bad(2, 9), bad(3, 3), bad(4, 7), bad(5, 1, 1)]) == 3.5 and held([bad(1, 6)]) == 0
assert held([bad(1, 1), bad(2, 1, 1)]) == held([bad(1, 1)]) == 1
assert [round(megabytes(t)) for t in ("512.4MiB", "1.5GiB")] == [512, 1536]

if __name__ == "__main__":
    cores = int(run.sh("docker", "info", "--format", "{{.NCPU}}"))
    # Two cores for the server, the rest for the fake Telegram. On a machine with two cores they share.
    os.environ.update(SERVER_CPUS="0-1", OTHER_CPUS=f"2-{cores - 1}" if cores > 2 else "0-1")
    run.__file__, run.__doc__, run.compose, run.SEED = __file__, __doc__, compose, run.SEED + SEED
    run.SERVERS, run.NAMES, run.TOGETHER, run.FILES = dict(load=[load]), ["load"], [], []
    run.LIMIT, run.RECOVERY, run.REPORTS = 600, 40, Path.home() / "qa-out/check-load"
    run.main()
