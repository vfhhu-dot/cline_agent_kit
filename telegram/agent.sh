#!/bin/bash

# =====================================================================
# ⚙️ 萬能 AI Agent 自動化維運控制腳本 (針對 1C2G 輕量主機優化)
# =====================================================================
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
# log / pid 放 $HOME/runtime，不放 ~/work（避免執行期檔案混進專案目錄）；可用 AGENT_RUNTIME_DIR 覆寫
RUNTIME_DIR="${AGENT_RUNTIME_DIR:-$HOME/runtime}"
LOG_FILE="$RUNTIME_DIR/cline_connect.log"
PID_FILE="$RUNTIME_DIR/cline_connect.pid"
mkdir -p "$RUNTIME_DIR"
# Token/ID 改由私有 env 檔載入（權限 600），不寫死在腳本裡
set -a; source "$HOME/.config/cline/telegram.env"; set +a

# 檢查目前負責 Telegram 連線的主進程是否存在（優先讀 PID_FILE，失效自動清除，再用 pgrep 回退）
get_pid() {
    if [ -f "$PID_FILE" ]; then
        local pid
        pid=$(cat "$PID_FILE" 2>/dev/null)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            echo "$pid"
            return 0
        fi
        rm -f "$PID_FILE"
    fi
    pgrep -f "cline connect telegram" | head -n 1
}

case "$1" in
    start)
        PID=$(get_pid)
        if [ ! -z "$PID" ]; then
            echo "⚠️  AI Agent 已經在背景運行中 (PID: $PID)，無需重複啟動。"
        else
            echo "🚀 正在為 1C2G 主機喚醒 AI Agent 背景常駐服務..."
            # 採用您指定的官方標準啟動語法
            nohup cline connect telegram -k "$BOT_TOKEN" > "$LOG_FILE" 2>&1 &
            sleep 2
            PID=$(get_pid)
            if [ ! -z "$PID" ]; then
                echo "$PID" > "$PID_FILE"
                echo "✅ AI Agent 啟動成功！正在背景長跑 (PID: $PID)"
                echo "📝 日誌持續記錄於: $LOG_FILE"
            else
                echo "❌ 啟動失敗，請輸入 'cat $LOG_FILE' 檢查錯誤日誌。"
            fi
        fi
        ;;
        
    stop)
        echo "🛑 正在發送官方原生指令停止 Telegram 連線..."
        # 採用您指定的官方優雅打烊語法
        cline connect --stop telegram > /dev/null 2>&1
        sleep 2
        
        echo "🧹 正在呼叫官方醫生進行本地 RPC 監聽器深度排毒..."
        # 採用您指定的官方醫生修復語法
        cline doctor fix > /dev/null 2>&1
        sleep 1
        rm -f "$PID_FILE"
        echo "🔒 AI Agent 已安全下線並釋放 1C2G 主機資源。"
        ;;
        
    status)
        PID=$(get_pid)
        if [ ! -z "$PID" ]; then
            echo "🟢 [運行中] AI Agent 狀態正常！"
            echo "   - 進程 PID: $PID"
            echo "   - 記憶體佔用: $(ps -p $PID -o rss= | awk '{print int($1/1024)}') MB (完美契合 1C2G)"
            echo "   - 最新日誌摘要:"
            tail -n 5 "$LOG_FILE" 2>/dev/null
        else
            echo "🔴 [已停止] AI Agent 目前在主機內處於休眠狀態。"
        fi
        ;;
        
    restart)
        echo "🔄 正在發送官方原生指令執行連線重啟循環..."
        # 採用您指定的官方獨立重啟語法
        cline connect --restart telegram -k "$BOT_TOKEN"  > "$LOG_FILE" 2>&1 &
        sleep 3
        PID=$(get_pid)
        if [ ! -z "$PID" ]; then
            echo "$PID" > "$PID_FILE"
            echo "✅ AI Agent 重新上線成功！(新 PID: $PID)"
        else
            echo "❌ 重啟失敗，請執行 'bash $SCRIPT_DIR/agent.sh start' 或檢查日誌。"
        fi
        ;;
        
    *)
        echo "💡 使用指南: $0 {start|stop|status|restart}"
        exit 1
        ;;
esac

exit 0
