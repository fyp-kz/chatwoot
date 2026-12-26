"""Offline Bot API (TLS) and stand control (HTTP). Only Rails receives webhooks."""
import base64
from email.parser import BytesParser
from email.policy import default
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import ssl
import threading
import time
from urllib.parse import parse_qsl, unquote, urlsplit

DATA = Path("/data")
SENT = DATA / "sent.jsonl"
HOOKS = DATA / "hooks.json"
hooks = json.loads(HOOKS.read_text()) if HOOKS.exists() else {}
lock = threading.Lock()
FAILURES = {
    ("400:doc", "sendDocument"): "document rejected",
    ("404:file", "getFile"): "file not found",
}
FILES = {
    "photo": ("photo.png", "image/png", "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="),
    "sticker": ("sticker.webp", "image/webp", "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"),
    # 100 ms of silence, Opus in Ogg.
    "voice": ("voice.ogg", "audio/ogg", "T2dnUwACAAAAAAAAAABAMfqfAAAAAOpU+OQBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAEAx+p8BAAAAN3CtPwE8T3B1c1RhZ3MMAAAATGF2ZjYzLjEuMTAxAQAAABwAAABlbmNvZGVyPUxhdmM2My4xLjEwMSBsaWJvcHVzT2dnUwAE+BMAAAAAAABAMfqfAgAAAGLSDOIGAwMDAwMD+P/++P/++P/++P/++P/++P/+"),
}

def next_id():
    counter = DATA / "counter"
    value = int(counter.read_text()) + 1 if counter.exists() else 100
    counter.write_text(str(value))
    return value

def attach(message, kind, params):
    if kind in ("text", "edit", "business_message"):
        message["text"] = params.get("text", "Hello")
        return
    if kind not in FILES:
        raise ValueError("unknown type")
    media = dict(file_id=kind, file_unique_id=kind, file_size=len(base64.b64decode(FILES[kind][2])))
    if kind == "voice":
        media.update(duration=1, mime_type="audio/ogg")
    else:
        media.update(width=1, height=1)
    if kind == "sticker":
        media.update(is_video=False, is_animated=False, type="regular", thumb=media.copy())
    message[kind] = [media] if kind == "photo" else media
    if params.get("text"):
        message["caption"] = params["text"]

def update(token, params):
    chat_id = int(params.get("chat_id", 555))
    kind = params.get("type", "text")
    last = DATA / f"{token}-{chat_id}.json"
    if kind == "repeat":
        return json.loads(last.read_text())
    user = dict(id=chat_id, first_name=params.get("first_name", "Dana"), username=f"customer{abs(chat_id)}")
    message = {"chat": dict(user, type="private"), "from": dict(user, is_bot=False, language_code="ru"),
               "date": int(time.time()), "message_id": next_id()}
    key = "message"
    attach(message, kind, params)
    if kind == "edit":
        original = params.get("message_id")
        if not original:
            previous = json.loads(last.read_text())
            original = next(v["message_id"] for v in previous.values() if isinstance(v, dict))
        message.update(message_id=int(original), edit_date=int(time.time()))
        key = "edited_message"
    if "business_connection_id" in params or kind == "business_message":
        message["business_connection_id"] = params.get("business_connection_id", "stand-business")
        key = "edited_business_message" if kind == "edit" else "business_message"
    payload = dict(update_id=int(params.get("update_id", next_id())), **{key: message})
    last.write_text(json.dumps(payload))
    return payload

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

def record(token, method, data):
    media = data.get("media", [])
    if isinstance(media, str):
        media = json.loads(media)
    def message():
        return dict(message_id=int(data["message_id"]) if method == "editMessageText" else next_id(),
                    date=int(time.time()), chat=dict(id=int(data["chat_id"]), type="private"),
                    text=data.get("text", ""))
    result = [message() for _ in media] if method == "sendMediaGroup" else message()
    with SENT.open("a") as log:
        print(json.dumps(dict(token=token, method=method, params=data, result=result), ensure_ascii=False), file=log)
    return result

def set_hook(token, url):
    target = "/webhooks/telegram/" + token
    if url is not None and urlsplit(url).path != target:
        raise ValueError("invalid webhook")
    with lock:
        hooks.pop(token, None)
        if url is not None:
            hooks[token] = target
        HOOKS.write_text(json.dumps(hooks))

class API(BaseHTTPRequestHandler):
    def respond(self, obj, status=200, mime="application/json"):
        body = obj if isinstance(obj, bytes) else json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def error(self, status, text):
        self.respond(dict(ok=False, error_code=status, description=text), status)

    def do_GET(self):
        try:
            uri = urlsplit(self.path)
            length = int(self.headers.get("Content-Length", 0))
            if not 0 <= length <= 20 * 1024**2:
                return self.error(413, "file too large")
            data = dict(parse_qsl(uri.query))
            data.update(parameters(self.headers, self.rfile.read(length)))
            path = unquote(uri.path)
            if self.server.server_port == 8200:
                return self.control(path, data)
            self.route_bot(path, data)
        except (ValueError, KeyError, TypeError, FileNotFoundError) as err:
            self.error(400, str(err))
        except (OSError, http.client.HTTPException) as err:
            self.error(502, str(err))

    do_POST = do_GET

    def route_bot(self, path, data):
        match = re.fullmatch(r"/(file/)?bot((?:good|[0-9]+):[\w-]+)/([\w.]+)", path)
        if not match or match[2] == "401:bad":
            return self.error(401, "Unauthorized")
        download, token, method = match.groups()
        if token == "408:hang":
            return time.sleep(180)
        if (token, method) in FAILURES:
            return self.error(400, "Bad Request: " + FAILURES[token, method])
        if download:
            for filename, mime, blob in FILES.values():
                if filename == method:
                    return self.respond(base64.b64decode(blob), mime=mime)
            return self.error(404, "file not found")
        self.bot(token, method, data)

    def bot(self, token, method, data):
        bot_id = int(token.split(":")[0].replace("good", "777"))
        if method == "getMe":
            result = dict(id=bot_id, is_bot=True, first_name="Jeli", username=f"jeli_{bot_id}_bot")
        elif method in ("setWebhook", "deleteWebhook"):
            set_hook(token, data["url"] if method == "setWebhook" else None)
            result = True
        elif method == "getUserProfilePhotos":
            result = dict(total_count=0, photos=[])
        elif method == "getFile":
            file_id = data["file_id"]
            if file_id not in FILES:
                return self.error(400, "Bad Request: file not found")
            result = dict(file_id=file_id, file_unique_id=file_id, file_path=FILES[file_id][0])
        elif method in ("sendMessage", "sendPhoto", "sendDocument", "sendVoice", "sendMediaGroup", "editMessageText"):
            with lock:
                result = record(token, method, data)
        else:
            return self.error(404, "unknown method")
        self.respond(dict(ok=True, result=result))

    def control(self, path, data):
        if path in ("/", "/sent"):
            with lock:
                lines = SENT.read_text().splitlines() if SENT.exists() else []
            return self.respond([json.loads(line) for line in lines])
        if path != "/push" or self.command != "POST":
            return self.error(404, "POST /push or GET /sent")
        with lock:
            token = data.get("token", next(reversed(hooks), None))
            if token not in hooks:
                return self.error(409, "Connect a Telegram inbox first")
            target = hooks[token]
            payload = update(token, data)
        conn = http.client.HTTPConnection("rails", 3000, timeout=15)
        try:
            conn.request("POST", target, json.dumps(payload), {"Content-Type": "application/json"})
            status = conn.getresponse().status
        finally:
            conn.close()
        self.respond(dict(status=status, update=payload), status)

if __name__ == "__main__":
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain("/bot.pem", "/bot.key")
    bot = ThreadingHTTPServer(("", 443), API)
    bot.socket = tls.wrap_socket(bot.socket, server_side=True)
    threading.Thread(target=bot.serve_forever, daemon=True).start()
    ThreadingHTTPServer(("", 8200), API).serve_forever()
