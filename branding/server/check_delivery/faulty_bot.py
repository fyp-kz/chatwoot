"""Telegram for run.py: Bot API over TLS on 443, control over HTTP on 8200. Breaks on demand, see take().
Also the name server of the test network: everything that Docker does not know does not exist."""
import base64
from email.parser import BytesParser
from email.policy import default
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import itertools
import json
import re
import select
import socket
import ssl
import threading
import time
from urllib.parse import parse_qsl, unquote, urlsplit

PHOTO = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
numbers = itertools.count(100)
lock = threading.Lock()
hooks = {}        # token -> path of its webhook
sent = []         # what customers received
rules = []        # faults
updates = {}      # update_id -> what the sender saw
waiting = {}      # "token method" -> calls held by a delay right now


def take(token, method, data):
    """Newest live rule for this call. times = how many calls, seconds = how long, delay = answer later."""
    with lock:
        for rule in rules:
            if (rule["token"], rule["method"]) != (token, method) or rule.get("until", 1e12) < time.time():
                continue
            if rule.get("chat") and str(data.get("chat_id")) != str(rule["chat"]):
                continue
            if rule.get("skip", 0) > 0:
                rule["skip"] -= 1
                return None
            if rule.get("times", 1) > 0:
                rule["times"] = rule.get("times", 1) - 1
                return dict(rule)


def deliver(token, update):
    """Telegram repeats the same update until it gets a 2xx answer."""
    with lock:
        seen = updates.setdefault(str(update["update_id"]), dict(tries=0, oks=0, accepted=None))
    while True:
        status = 0
        if token in hooks:  # no webhook, no delivery
            conn = http.client.HTTPConnection("rails", 3000, timeout=30)
            try:
                conn.request("POST", hooks[token], json.dumps(update), {"Content-Type": "application/json"})
                status = conn.getresponse().status
            except (OSError, http.client.HTTPException):
                pass
            finally:
                conn.close()
        with lock:
            seen["tries"] += 1
            if 200 <= status < 300:
                seen["oks"] += 1
                seen["accepted"] = seen["accepted"] or time.time()
                return
        time.sleep(1)


def lane(token, begin, items):
    """One customer: the next message goes out after the previous one was accepted."""
    for item in items:
        time.sleep(max(0, begin + item["at"] - time.time()))
        deliver(token, item["update"])


def parameters(headers, body):
    if not body:
        return {}
    if headers.get_content_type() == "application/json":
        return json.loads(body)
    if headers.get_content_type() == "multipart/form-data":
        prefix = f"Content-Type: {headers['Content-Type']}\r\n\r\n".encode()
        parts = BytesParser(policy=default).parsebytes(prefix + body).iter_parts()
        return {p.get_param("name", header="content-disposition"): p.get_filename() or p.get_content() for p in parts}
    return dict(parse_qsl(body.decode()))


class API(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def respond(self, obj, status=200, mime="application/json", length=None):
        body = obj if isinstance(obj, bytes) else json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(length or len(body)))
        self.end_headers()
        self.wfile.write(body)

    def error(self, status, text, **more):
        self.respond(dict(ok=False, error_code=status, description=text, **more), status)

    def do_GET(self):
        uri = urlsplit(self.path)
        data = dict(parse_qsl(uri.query))
        data.update(parameters(self.headers, self.rfile.read(int(self.headers.get("Content-Length", 0)))))
        if self.server.server_port == 8200:
            return self.control(uri.path, data)
        match = re.fullmatch(r"/(file/)?bot([^/]+)/([\w.]+)", unquote(uri.path))
        if not match:
            return self.error(404, "Not Found")
        token, method = match[2], "download" if match[1] else match[3]
        rule = take(token, method, data) or {}
        if rule.get("delay"):
            key = f"{token} {method}"
            with lock:
                waiting[key] = waiting.get(key, 0) + 1
            gone = select.select([self.connection], [], [], rule["delay"])[0]
            with lock:
                waiting[key] -= 1
            if gone:
                return  # the caller died before Telegram did anything
        fault = rule.get("fault")
        if fault == "drop":
            return  # closed without an answer
        if fault == "half":
            return self.respond(PHOTO[:len(PHOTO) // 2], mime="image/png", length=len(PHOTO))
        if fault == "html":
            return self.respond(b"<html><h1>502 Bad Gateway</h1></html>", 502, "text/html")
        if fault:
            more = dict(parameters=dict(retry_after=3)) if fault == 429 else {}
            return self.error(fault, rule.get("text", "Internal Server Error"), **more)
        if method == "download":
            return self.respond(PHOTO, mime="image/png")
        self.bot(token, method, data)

    do_POST = do_GET

    def bot(self, token, method, data):
        result = True
        number = token.split(":")[0]
        if method == "getMe":
            result = dict(id=int(number), is_bot=True, first_name="Jeli", username=f"jeli_{number}_bot")
        elif method == "setWebhook":
            hooks[token] = urlsplit(data["url"]).path
        elif method == "deleteWebhook":
            hooks.pop(token, None)
        elif method == "getUserProfilePhotos":
            result = dict(total_count=0, photos=[])
        elif method == "getFile":
            result = dict(file_id="photo", file_unique_id="photo", file_path="photo.png")
        elif method in ("sendMessage", "sendDocument", "sendMediaGroup"):
            def message():
                return dict(message_id=next(numbers), date=int(time.time()), chat=dict(id=int(data["chat_id"]), type="private"))
            result = [message() for _ in json.loads(data["media"])] if method == "sendMediaGroup" else message()
            with lock:
                sent.append(dict(token=token, method=method, params=data, result=result))
        else:
            return self.error(404, "unknown method")
        self.respond(dict(ok=True, result=result))

    def control(self, path, data):
        if path == "/faults":
            with lock:
                for rule in data["rules"]:
                    if "seconds" in rule:
                        rule.update(until=time.time() + rule["seconds"], times=10**6)
                rules[:0] = data["rules"]
        elif path == "/deliver":
            lanes = {}
            for item in data["items"]:
                lanes.setdefault(item["lane"], []).append(item)
            for items in lanes.values():
                threading.Thread(target=lane, args=(data["token"], time.time(), items), daemon=True).start()
        with lock:
            answer = {"/sent": list(sent), "/deliveries": dict(updates), "/waiting": dict(waiting)}.get(path, {})
            answer = json.dumps(answer).encode()
        self.respond(answer)


def names():
    """NXDOMAIN for every question."""
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind(("", 53))
    while True:
        query, peer = server.recvfrom(512)
        end = 12
        while query[end]:
            end += query[end] + 1
        server.sendto(query[:2] + b"\x81\x83\0\1" + bytes(6) + query[12:end + 5], peer)


if __name__ == "__main__":
    threading.Thread(target=names, daemon=True).start()
    ThreadingHTTPServer.request_queue_size = 128
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain("/bot.pem", "/bot.key")
    server = ThreadingHTTPServer(("", 443), API)
    # The handshake belongs to the thread of the call: a dead caller must not stop the others.
    server.socket = tls.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    ThreadingHTTPServer(("", 8200), API).serve_forever()
