#!/bin/bash
# cline_agent_kit 新主機安裝腳本
# 用法:
#   bash scripts/install.sh --check   # 只檢查，不修改任何東西
#   bash scripts/install.sh           # 建立 ~/runtime、相容連結、設定開機自動啟動(不覆寫已存在檔案)
set -u

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# 執行期檔案（log、pid、遮罩對照表）放 $HOME/runtime，不放 ~/work 專案目錄
RUNTIME_DIR="${PROXY_RUNTIME_DIR:-$HOME/runtime}"
mkdir -p "$RUNTIME_DIR"

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

echo "cline_agent_kit 安裝 (KIT_DIR=$KIT_DIR)"
echo

echo "[1] 執行期目錄: $RUNTIME_DIR"
[ -d "$RUNTIME_DIR" ] && echo "    OK (存在)" || echo "    尚未建立 (安裝時建立)"

echo "[2] Proxy 主程式: $KIT_DIR/proxy/proxy.py"
if [ -f "$KIT_DIR/proxy/proxy.py" ]; then
  python3 -m py_compile "$KIT_DIR/proxy/proxy.py" && echo "    OK (可編譯)" || echo "    FAIL (無法編譯)"
else
  echo "    FAIL (檔案不存在)"
fi

echo "[3] Cline Provider 設定 (需 openai-compatible 指向 http://localhost:8787)"
PROVIDERS_JSON="$HOME/.cline/data/settings/providers.json"
if [ -f "$PROVIDERS_JSON" ]; then
  if grep -q '"baseUrl"[[:space:]]*:[[:space:]]*"http://localhost:8787"' "$PROVIDERS_JSON"; then
    echo "    OK (已指向 localhost:8787)"
  else
    echo "    WARN (找不到 baseUrl=http://localhost:8787，請在 Cline 中設定 openai-compatible Provider)"
  fi
else
  echo "    WARN (找不到 $PROVIDERS_JSON，請先安裝並登入 Cline)"
fi

echo "[4] Telegram Token 檔案: $HOME/.config/cline/telegram.env"
[ -f "$HOME/.config/cline/telegram.env" ] && echo "    OK (存在)" || echo "    WARN (不存在，telegram/agent.sh 將無法啟動 Telegram 連線)"

echo "[5] Python:"
python3 --version 2>&1 | sed 's/^/    /'

if [ "$CHECK_ONLY" = "1" ]; then
  echo
  echo "=== --check 模式: 未修改任何檔案 ==="
  exit 0
fi

echo
echo "[6] 建立相容連結 (不覆寫已存在檔案)..."
link_if_absent() {
  local src="$1" dst="$2"
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    echo "    SKIP $dst (已存在)"
  else
    ln -s "$src" "$dst" && echo "    LINK $dst -> $src"
  fi
}
link_if_absent "$KIT_DIR/proxy/proxy.py" "$HOME/proxy.py"
link_if_absent "$KIT_DIR/proxy/proxy.sh" "$HOME/proxy.sh"
link_if_absent "$KIT_DIR/proxy/test_proxy.sh" "$HOME/test-proxy.sh"
link_if_absent "$KIT_DIR/telegram/agent.sh" "$HOME/agent.sh"

echo "[7] 設定開機自動啟動 Proxy (crontab @reboot)..."
REBOOT_LINE="@reboot PROXY_DEBUG=1 /usr/bin/python3 $KIT_DIR/proxy/proxy.py >> $RUNTIME_DIR/proxy.log 2>&1"
if crontab -l 2>/dev/null | grep -qF "$KIT_DIR/proxy/proxy.py"; then
  echo "    SKIP (已存在 @reboot 設定)"
else
  (crontab -l 2>/dev/null; echo "$REBOOT_LINE") | crontab - && echo "    ADDED: $REBOOT_LINE"
fi

echo
echo "✅ 安裝完成。請執行：bash $KIT_DIR/proxy/proxy.sh start && bash $KIT_DIR/proxy/test_proxy.sh"
