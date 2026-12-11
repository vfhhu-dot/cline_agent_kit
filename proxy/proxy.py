#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Cline LLM Proxy (cline_agent_kit)"""
import http.server, socketserver, json, re, urllib.request, urllib.error, os, sys, base64, hashlib, hmac, threading, time, gzip
from pathlib import Path
PORT = 8787
TARGET_BASE = "https://openrouter.ai/api/v1"
KIT_DIR = Path(__file__).resolve().parent.parent
# 執行期檔案（log、pid、遮罩對照表）一律放 ~/runtime，不放 ~/work 專案目錄；
# 可用環境變數 PROXY_RUNTIME_DIR 覆寫（proxy.sh 與此處預設值須一致）
RUNTIME_DIR = Path(os.environ.get("PROXY_RUNTIME_DIR") or Path.home() / "runtime")
CONF_DIR = Path(os.path.expanduser("~/.cline"))
PATTERNS_FILE = Path(__file__).resolve().parent / "secret_patterns.json"
MAP_FILE = RUNTIME_DIR / "masker_map.json.enc"

def _machine_key():
    key_parts = []
    for p in ["/etc/machine-id", "/var/lib/dbus/machine-id"]:
        try:
            if Path(p).exists():
                key_parts.append(Path(p).read_text().strip())
        except Exception:
            pass
    import platform, uuid
    key_parts.append(platform.node())
    try:
        key_parts.append(os.getlogin() if hasattr(os, "getlogin") else os.environ.get("USER", ""))
    except Exception:
        pass
    try:
        key_parts.append(str(uuid.getnode()))
    except Exception:
        pass
    seed = "|".join(key_parts).encode()
    return hashlib.sha256(seed).digest()[:32]
_MACHINE_KEY = _machine_key()

try:
    from Crypto.Cipher import AES
    HAS_CRYPTO = True
except Exception:
    HAS_CRYPTO = False

def _encrypt_aes(plaintext: str) -> str:
    import os as _os
    key = _MACHINE_KEY
    iv = _os.urandom(16)
    pad_len = 16 - (len(plaintext) % 16)
    padded = plaintext.encode() + bytes([pad_len]) * pad_len
    cipher = AES.new(key, AES.MODE_CBC, iv)
    ct = cipher.encrypt(padded)
    mac = hmac.new(key, iv + ct, hashlib.sha256).digest()
    return base64.b64encode(iv + ct + mac).decode()

def _decrypt_aes(b64: str) -> str:
    raw = base64.b64decode(b64)
    key = _MACHINE_KEY
    iv = raw[:16]
    mac = raw[-32:]
    ct = raw[16:-32]
    expected = hmac.new(key, iv + ct, hashlib.sha256).digest()
    if not hmac.compare_digest(mac, expected):
        raise ValueError("MAC verification failed")
    cipher = AES.new(key, AES.MODE_CBC, iv)
    padded = cipher.decrypt(ct)
    pad_len = padded[-1]
    return padded[:-pad_len].decode()

def _encrypt_xor(plaintext: str) -> str:
    key = _MACHINE_KEY
    data = plaintext.encode()
    out = bytes(b ^ key[i % len(key)] for i, b in enumerate(data))
    return base64.b64encode(out).decode()

def _decrypt_xor(b64: str) -> str:
    key = _MACHINE_KEY
    data = base64.b64decode(b64)
    out = bytes(b ^ key[i % len(key)] for i, b in enumerate(data))
    return out.decode()

encrypt = _encrypt_aes if HAS_CRYPTO else _encrypt_xor
decrypt = _decrypt_aes if HAS_CRYPTO else _decrypt_xor
def _load_patterns():
    if PATTERNS_FILE.exists():
        try:
            data = json.loads(PATTERNS_FILE.read_text(encoding="utf-8"))
            pats = [re.compile(pp) for pp in data.get("patterns", [])]
            if pats:
                return pats
        except Exception:
            pass
    return [
        re.compile(r"ghp_[A-Za-z0-9]{32,}"),
        re.compile(r"github_pat_[A-Za-z0-9_]{20,}"),
        re.compile(r"sk-or-v1-[A-Za-z0-9_-]{20,}"),
        re.compile(r"sk-ant-[A-Za-z0-9_-]{20,}"),
        re.compile(r"sk-[A-Za-z0-9_-]{20,}"),
        re.compile(r"xoxb-[A-Za-z0-9_-]{20,}"),
    ]
SECRET_PATTERNS = _load_patterns()
COMBINED = re.compile("|".join("(?:" + pp.pattern + ")" for pp in SECRET_PATTERNS))
MASK_MAP = {}
MASK_COUNTER = 0
MAP_LOCK = threading.Lock()
PROXY_DEBUG = os.environ.get("PROXY_DEBUG", "0") == "1"

def dbg(msg):
    ts = time.strftime("%Y-%m-%d %H:%M:%S")
    print(f"[proxy-debug {ts}] {msg}", flush=True)

def summarize_payload(j):
    if not isinstance(j, dict):
        return f"<non-dict {type(j).__name__}>"
    tools = j.get("tools")
    tinfo = "none"
    if isinstance(tools, list):
        parts = []
        for i, t in enumerate(tools):
            if isinstance(t, dict):
                fn = t.get("function")
                fname = fn.get("name") if isinstance(fn, dict) else f"<function={type(fn).__name__}:{str(fn)[:80]}>"
                parts.append(f"{i}:{t.get('type')}/{fname}")
            else:
                parts.append(f"{i}:<non-dict {type(t).__name__}>")
        tinfo = ", ".join(parts)
    msgs = j.get("messages")
    minfo = f"{len(msgs)} msgs, roles={[m.get('role') if isinstance(m, dict) else '?' for m in msgs][:12]}" if isinstance(msgs, list) else "no-messages"
    return f"model={j.get('model')!r} stream={j.get('stream')!r} {minfo} tools=[{tinfo}] tool_choice={j.get('tool_choice')!r}"
def sanitize_tools(j):
    """Drop/fix malformed tools entries that make OpenRouter return 400.

    Cline Telegram sessions have been observed sending an invalid entry
    (upstream error: 'tools[N].function must be an object (got undefined)').
    Keeping such an entry would fail the whole request, so prune it.
    """
    if not isinstance(j, dict):
        return j
    tools = j.get("tools")
    if not isinstance(tools, list):
        if "tools" in j:
            dbg(f"sanitize: dropping non-list tools={type(tools).__name__}")
            j.pop("tools", None)
        return j
    clean = []
    dropped = []
    for i, t in enumerate(tools):
        if not isinstance(t, dict):
            dropped.append((i, f"non-dict {type(t).__name__}"))
            continue
        fn = t.get("function")
        if not isinstance(fn, dict):
            dropped.append((i, f"function={fn!r:.120} keys={list(t.keys())}"))
            continue
        if not isinstance(fn.get("name"), str) or not fn.get("name"):
            dropped.append((i, f"missing/bad function.name keys={list(fn.keys())}"))
            continue
        t = dict(t)
        t["type"] = t.get("type") or "function"
        fn = dict(fn)
        if not isinstance(fn.get("parameters"), dict):
            fn["parameters"] = {"type": "object", "properties": {}}
        if not isinstance(fn.get("description"), str):
            fn["description"] = fn.get("description") or ""
        t["function"] = fn
        clean.append(t)
    if dropped:
        dbg(f"sanitize: dropped {len(dropped)} invalid tool(s): {dropped}")
    if clean:
        j["tools"] = clean
    else:
        j.pop("tools", None)
        if isinstance(j.get("tool_choice"), (str, dict)):
            j.pop("tool_choice", None)
    return j

def sanitize_messages(j):
    """Coerce malformed message entries (defensive; main observed bug is tools)."""
    if not isinstance(j, dict):
        return j
    msgs = j.get("messages")
    if isinstance(msgs, list):
        out = []
        for i, m in enumerate(msgs):
            if isinstance(m, dict) and isinstance(m.get("role"), str):
                out.append(m)
            elif isinstance(m, str):
                out.append({"role": "user", "content": m})
            else:
                dbg(f"sanitize: dropped malformed message[{i}] type={type(m).__name__}")
        j["messages"] = out
    return j

def load_map():
    global MASK_MAP, MASK_COUNTER
    with MAP_LOCK:
        if MAP_FILE.exists():
            try:
                enc = MAP_FILE.read_text(encoding="utf-8").strip()
                if enc:
                    plain = decrypt(enc)
                    MASK_MAP = json.loads(plain)
            except Exception:
                MASK_MAP = {}
        MASK_COUNTER = len(MASK_MAP)
def save_map():
    with MAP_LOCK:
        RUNTIME_DIR.mkdir(parents=True, exist_ok=True)
        CONF_DIR.mkdir(parents=True, exist_ok=True)
        plain = json.dumps(MASK_MAP, indent=2, ensure_ascii=False)
        enc = encrypt(plain)
        MAP_FILE.write_text(enc, encoding="utf-8")
        try:
            os.chmod(str(MAP_FILE), 0o600)
        except Exception:
            pass

def redact_text(text):
    global MASK_COUNTER
    if not isinstance(text, str):
        return text
    def repl(m):
        global MASK_COUNTER
        val = m.group(0)
        with MAP_LOCK:
            key = f"<redacted:secret#{MASK_COUNTER}>"
            MASK_MAP[key] = val
            MASK_COUNTER += 1
        return key
    return COMBINED.sub(repl, text)

def unredact_text(text):
    if not isinstance(text, str):
        return text
    for key in sorted(MASK_MAP.keys(), key=len, reverse=True):
        if key in text:
            text = text.replace(key, MASK_MAP[key])
    return text

def redact_obj(obj):
    if isinstance(obj, str):
        return redact_text(obj)
    elif isinstance(obj, dict):
        return {k: redact_obj(v) for k, v in obj.items()}
    elif isinstance(obj, list):
        return [redact_obj(v) for v in obj]
    else:
        return obj
def unredact_obj(obj):
    if isinstance(obj, str):
        return unredact_text(obj)
    elif isinstance(obj, dict):
        return {k: unredact_obj(v) for k, v in obj.items()}
    elif isinstance(obj, list):
        return [unredact_obj(v) for v in obj]
    else:
        return obj

def unredact_reply_only(obj):
    """【待驗證】只還原會給使用者看的文字欄位，tool_calls 參數保持遮罩。

    狀態：2026-12-11 已改寫，待使用者實際測試確認後移除本標記。

    原則：tool_call 要分流——本地工具執行前由 plugin 還原，
    網路工具不還原。proxy 這層若無條件還原 tool_calls 參數，
    會把 <redacted:secret#N> 先換回真值再交給工具，等於把密鑰
    送出去（違反「網路不還原」）。故此處只還原：
      - choices[].message.content（一般文字回覆，非串流）
      - choices[].delta.content（串流時由呼叫端逐行處理，不走此函式）
    其餘欄位（tool_calls、arguments 等）原樣保持遮罩。
    """
    if not isinstance(obj, dict):
        return obj
    out = dict(obj)
    choices = out.get("choices")
    if isinstance(choices, list):
        new_choices = []
        for ch in choices:
            if not isinstance(ch, dict):
                new_choices.append(ch)
                continue
            ch2 = dict(ch)
            msg = ch2.get("message")
            if isinstance(msg, dict):
                msg2 = dict(msg)
                content = msg2.get("content")
                if isinstance(content, str):
                    msg2["content"] = unredact_text(content)
                # tool_calls 保持遮罩，不還原
                ch2["message"] = msg2
            new_choices.append(ch2)
        out["choices"] = new_choices
    return out

def sse_line_has_tool_call(line_text):
    """判斷一行 SSE 是否含 tool_calls 片段（串流時跳過還原）。"""
    return "tool_calls" in line_text or "function_call" in line_text

class ProxyHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _safe(self, s):
        try:
            return COMBINED.sub("<redacted>", str(s))
        except Exception:
            return "<unprintable>"

    def _read_body(self):
        te = (self.headers.get("Transfer-Encoding", "") or "").lower()
        if "chunked" in te:
            chunks = []
            while True:
                size_line = self.rfile.readline(65536).strip()
                if not size_line:
                    continue
                try:
                    size = int(size_line.split(b";")[0], 16)
                except Exception:
                    break
                if size == 0:
                    while True:
                        line = self.rfile.readline(65536)
                        if line in (b"\r\n", b"\n", b""):
                            break
                    break
                data = self.rfile.read(size)
                self.rfile.read(2)
                chunks.append(data)
            body = b"".join(chunks)
        else:
            length = int(self.headers.get("Content-Length", 0) or 0)
            body = self.rfile.read(length) if length else b""
        if (self.headers.get("Content-Encoding", "") or "").lower() == "gzip" and body:
            try:
                body = gzip.decompress(body)
            except Exception:
                pass
        return body

    def _forward(self, method):
        started = time.time()
        try:
            body = self._read_body()
        except Exception as e:
            dbg(f"read-body failed {method} {self.path}: {e!r}")
            body = b""
        path = self.path
        target_url = TARGET_BASE + path
        ct = self.headers.get("Content-Type", "")
        is_json_ct = "application/json" in ct
        if PROXY_DEBUG:
            dbg(f"REQ {method} {path} ct={ct!r} te={self.headers.get('Transfer-Encoding')!r} cl={self.headers.get('Content-Length')!r} bodylen={len(body)}")
        new_body = body
        req_is_stream = False
        parsed = None
        if is_json_ct and body:
            try:
                parsed = json.loads(body)
            except Exception as e:
                if PROXY_DEBUG:
                    dbg(f"REQ json parse failed: {e!r}")
                parsed = None
        if isinstance(parsed, dict):
            if PROXY_DEBUG:
                dbg("REQ summary(before-redact): " + self._safe(summarize_payload(parsed)))
            req_is_stream = parsed.get("stream") is True
            redacted = redact_obj(parsed)
            # Prune malformed tools/messages BEFORE upstream rejects the whole request.
            # (Observed upstream 400: 'tools[22].function must be an object (got undefined)')
            redacted = sanitize_messages(redacted)
            redacted = sanitize_tools(redacted)
            if PROXY_DEBUG:
                dbg("REQ summary(after-redact+sanitize): " + self._safe(summarize_payload(redacted)))
            new_body = json.dumps(redacted, ensure_ascii=False).encode("utf-8")
        drop_req = {"host", "content-length", "transfer-encoding", "connection", "accept-encoding", "content-encoding"}
        headers = {k: v for k, v in self.headers.items() if k.lower() not in drop_req}
        req = urllib.request.Request(target_url, data=new_body if new_body else None, method=method, headers=headers)
        if new_body and is_json_ct:
            req.add_header("Content-Type", "application/json")
        if new_body:
            req.add_header("Content-Length", str(len(new_body)))
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                status = resp.status
                rct = resp.headers.get("Content-Type", "")
                rce = (resp.headers.get("Content-Encoding", "") or "").lower()
                if PROXY_DEBUG:
                    dbg(f"RESP {status} ct={rct!r} ce={rce!r} stream={req_is_stream} elapsed={time.time()-started:.2f}s")
                drop_resp = {"transfer-encoding", "connection", "content-length"}
                rh = {k: v for k, v in resp.headers.items() if k.lower() not in drop_resp}
                is_stream = ("text/event-stream" in rct) or req_is_stream
                if is_stream:
                    self.send_response(status)
                    for k, v in rh.items():
                        self.send_header(k, v)
                    self.send_header("Connection", "close")
                    self.send_header("X-Accel-Buffering", "no")
                    self.end_headers()
                    self.close_connection = True
                    # Line-buffered SSE forwarding: placeholder "<redacted:secret#N>"
                    # never contains "\n", so unredacting whole lines is safe and
                    # cannot split a placeholder across writes.
                    # 只還原一般文字行；含 tool_calls 的行保持遮罩，避免把
                    # 占位符換回真值後再交給工具執行（網路工具會外送）。
                    buf = b""
                    try:
                        while True:
                            chunk = resp.readline() if hasattr(resp, "readline") else resp.read(8192)
                            if not chunk:
                                break
                            buf += chunk
                            while b"\n" in buf:
                                line, buf = buf.split(b"\n", 1)
                                text_line = line.decode("utf-8", "replace")
                                if sse_line_has_tool_call(text_line):
                                    out_line = text_line
                                else:
                                    out_line = unredact_text(text_line)
                                self.wfile.write(out_line.encode("utf-8") + b"\n")
                                self.wfile.flush()
                        if buf:
                            tail_text = buf.decode("utf-8", "replace")
                            if sse_line_has_tool_call(tail_text):
                                self.wfile.write(tail_text.encode("utf-8"))
                            else:
                                self.wfile.write(unredact_text(tail_text).encode("utf-8"))
                            self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError) as e:
                        dbg(f"client disconnected during stream: {e!r}")
                    save_map()
                    return
                resp_body = resp.read()
                gzipped = False
                if rce == "gzip" and resp_body:
                    try:
                        resp_body = gzip.decompress(resp_body)
                        gzipped = True
                    except Exception:
                        pass
                if gzipped:
                    rh = {k: v for k, v in rh.items() if k.lower() != "content-encoding"}
                if "application/json" in rct and resp_body:
                    try:
                        j = json.loads(resp_body)
                        # 只還原回覆文字；tool_calls 參數保持遮罩（由 plugin 分流還原/阻擋）
                        j = unredact_reply_only(j)
                        resp_body = json.dumps(j, ensure_ascii=False).encode("utf-8")
                    except Exception:
                        pass
                self.send_response(status)
                for k, v in rh.items():
                    self.send_header(k, v)
                self.send_header("Content-Length", str(len(resp_body)))
                self.end_headers()
                try:
                    self.wfile.write(resp_body)
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError) as e:
                    dbg(f"client disconnected: {e!r}")
                save_map()
        except urllib.error.HTTPError as e:
            try:
                err_body = e.read()
            except Exception:
                err_body = b""
            if PROXY_DEBUG:
                dbg(f"UPSTREAM-ERROR {e.code} req-summary={self._safe(summarize_payload(parsed) if isinstance(parsed, dict) else 'no-json')}")
                dbg(f"UPSTREAM-ERROR body: {self._safe(err_body.decode('utf-8', 'replace')[:2000])}")
            headers_out = {k: v for k, v in e.headers.items() if k.lower() not in ("transfer-encoding", "connection", "content-length")}
            try:
                self.send_response(e.code)
                for k, v in headers_out.items():
                    self.send_header(k, v)
                self.send_header("Content-Length", str(len(err_body)))
                self.end_headers()
                self.wfile.write(err_body)
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
            try:
                save_map()
            except Exception:
                pass
        except Exception as e:
            dbg(f"FORWARD-ERROR {method} {path}: {e!r}")
            payload = str(e).encode()
            try:
                self.send_response(502)
                self.send_header("Content-Type", "text/plain")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_GET(self): self._forward("GET")
    def do_POST(self): self._forward("POST")
    def do_PUT(self): self._forward("PUT")
    def do_DELETE(self): self._forward("DELETE")
    def do_PATCH(self): self._forward("PATCH")
    def do_OPTIONS(self): self._forward("OPTIONS")
    def log_message(self, format, *args):
        sys.stderr.write("%s - - [%s] %s\n" % (self.address_string(), self.log_date_time_string(), format % args))

class _Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    load_map()
    save_map()
    with _Server(("127.0.0.1", PORT), ProxyHandler) as httpd:
        print(f"Proxy listening on :{PORT}", flush=True)
        httpd.serve_forever()