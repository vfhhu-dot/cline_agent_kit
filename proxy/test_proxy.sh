#!/bin/bash
# Proxy 一鍵完整測試(cline_agent_kit): 狀態 -> /models -> 簡單請求 -> 帶工具 -> 串流 -> 壞掉的 tools[22] -> 真實 Cline CLI
# 全部通過才回傳 exit 0
set -u
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$KIT_DIR" || exit 1

echo "=== 步驟 0: Proxy 是否在執行 ==="
bash "$KIT_DIR/proxy/proxy.sh" status | head -n 4
if ! ss -tln 2>/dev/null | grep -q ':8787'; then
  echo ">> Proxy 未啟動，先啟動..."
  bash "$KIT_DIR/proxy/proxy.sh" start
  sleep 1
fi
ss -tlnp 2>/dev/null | grep 8787 || { echo "FAIL: 8787 沒有監聽"; exit 1; }

echo
echo "=== 步驟 1: GET /models (不需金鑰) ==="
code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 http://127.0.0.1:8787/models || echo 000)
echo "GET /models -> HTTP $code"
[ "$code" = "200" ] || { echo "FAIL: /models 未回傳 200"; exit 1; }

echo
echo "=== 步驟 2-4: 經 Proxy 打 chat/completions (簡單 / 工具 / 串流 / 壞 tools[22]) ==="
python3 - << 'PY'
import json, os, sys, urllib.request, urllib.error
providers = json.load(open(os.path.expanduser('~/.cline/data/settings/providers.json')))
key = providers['providers'].get('openai-compatible', {}).get('settings', {}).get('apiKey') \
   or providers['providers']['openrouter']['settings']['apiKey']
fails = []
def call(label, payload):
    body = json.dumps(payload).encode()
    req = urllib.request.Request('http://127.0.0.1:8787/chat/completions', data=body,
        headers={'Authorization': f'Bearer {key}', 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read()
            ok = (r.status == 200 and len(data) > 0)
            print(f"{label}: HTTP {r.status} ct={r.headers.get('Content-Type')} len={len(data)} -> {'PASS' if ok else 'FAIL'}")
            if not ok: fails.append(label)
    except urllib.error.HTTPError as e:
        print(f"{label}: HTTP {e.code} -> FAIL  {e.read()[:300].decode('utf-8','replace')}")
        fails.append(label)
    except Exception as e:
        print(f"{label}: ERROR {e!r} -> FAIL")
        fails.append(label)

call('simple        ', {"model":"openrouter/free","messages":[{"role":"user","content":"hi, say pong only."}],"max_tokens":20})
call('with-tools    ', {"model":"openrouter/free","messages":[{"role":"user","content":"what time is it?"}],"max_tokens":50,"tools":[{"type":"function","function":{"name":"get_time","description":"get time","parameters":{"type":"object","properties":{}}}}]})
call('streaming     ', {"model":"openrouter/free","messages":[{"role":"user","content":"count to 3"}],"max_tokens":30,"stream":True})
broken = [{"type":"function","function":{"name":f"tool_{i}","description":"d","parameters":{"type":"object","properties":{}}}} for i in range(22)] + [{"type":"function"}]
call('broken-tool22 ', {"model":"openrouter/free","messages":[{"role":"user","content":"hi, say pong only."}],"max_tokens":20,"stream":True,"tools":broken,"tool_choice":"auto"})
sys.exit(1 if fails else 0)
PY
[ $? -eq 0 ] || { echo "FAIL: 上述有測試未通過，請看 ${PROXY_RUNTIME_DIR:-$HOME/runtime}/proxy.log 最後幾行"; exit 1; }

echo
echo "=== 步驟 5: 真實 Cline CLI 經 Proxy ==="
out=$(timeout 60 cline -P openai-compatible -m openrouter/free --json "Reply with exactly: proxy-selftest-ok. Make the summary at least ten characters long." 2>&1 || true)
if echo "$out" | grep -q 'proxy-selftest-ok'; then
  echo "Cline CLI 經 Proxy: PASS (已收到回覆 proxy-selftest-ok)"
else
  echo "Cline CLI 經 Proxy: FAIL"
  echo "$out" | tail -c 800
  exit 1
fi

echo
echo "=== 步驟 6: Proxy 記錄檔最近結果 ==="
grep -E 'proxy-debug' "${PROXY_RUNTIME_DIR:-$HOME/runtime}/proxy.log" | tail -n 6

echo
echo "✅ 全部通過: Proxy 正常，沒有問題。"
