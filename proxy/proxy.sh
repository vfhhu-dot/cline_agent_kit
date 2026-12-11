#!/bin/bash

# =====================================================================
# Cline LLM Proxy 自動化維運控制腳本 (cline_agent_kit)
# =====================================================================
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROXY_SCRIPT="$KIT_DIR/proxy/proxy.py"
# log / pid 放 $HOME/runtime，不放 ~/work（避免執行期檔案混進專案目錄）；可用 PROXY_RUNTIME_DIR 覆寫
RUNTIME_DIR="${PROXY_RUNTIME_DIR:-$HOME/runtime}"
LOG_FILE="$RUNTIME_DIR/proxy.log"
PID_FILE="$RUNTIME_DIR/proxy.pid"

# 檢查 Proxy 進程是否存在
get_pid() {
    if [ -f "$PID_FILE" ]; then
        local pid=$(cat "$PID_FILE" 2>/dev/null)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            echo "$pid"
            return 0
        fi
    fi
    # 回退：用 pgrep 找 — 必須逐個核對 argv，否則會撞到執行緊嘅 shell 本身條 command line
    local p
    for p in $(pgrep -f 'proxy[.]py' 2>/dev/null); do
        [ "$p" = "$$" ] && continue
        [ -r "/proc/$p/cmdline" ] || continue
        local argv0 argv1
        IFS= read -r -d '' argv0 < "/proc/$p/cmdline" 2>/dev/null || continue
        IFS= read -r -d '' argv1 < <(tail -c +$(( ${#argv0} + 2 )) "/proc/$p/cmdline" 2>/dev/null) || true
        case "$argv0" in *python*) : ;; *) continue ;; esac
        case "$argv1" in *"/proxy/proxy.py"|*"/proxy.py") echo "$p"; return 0 ;; esac
    done
    return 1
}

# 啟動 Proxy
start() {
    local pid=$(get_pid)
    if [ -n "$pid" ]; then
        echo "⚠️  Proxy 已經在背景運行中 (PID: $pid)，無需重複啟動。"
        return 0
    fi

    echo "🚀 正在啟動 Cline LLM Proxy 背景常駐服務..."
    mkdir -p "$RUNTIME_DIR"

    # 啟動 proxy.py，重定向輸出到日誌（PROXY_DEBUG=1 記錄請求摘要，不記錄 secret 明文）
    PROXY_DEBUG=1 nohup python3 "$PROXY_SCRIPT" >> "$LOG_FILE" 2>&1 &
    local new_pid=$!
    echo "$new_pid" > "$PID_FILE"

    sleep 2

    if kill -0 "$new_pid" 2>/dev/null; then
        echo "✅ Proxy 啟動成功！正在背景長跑 (PID: $new_pid)"
        echo "📝 日誌持續記錄於: $LOG_FILE"
        echo "🌐 監聽端口: 8787 (轉發至 openrouter.ai)"
    else
        echo "❌ 啟動失敗，請輸入 'cat $LOG_FILE' 檢查錯誤日誌。"
        rm -f "$PID_FILE"
        return 1
    fi
}

# 停止 Proxy
# 只針對 stop 做結束確認：送 SIGTERM 後輪詢等進程真的結束；殭屍(Z)視同已結束
# (nohup 的子行程父行程是 pid 1，kill -0 對殭屍仍回成功，不能只用 kill -0)。
# 總上限 60 秒(SIGTERM 40 秒 + SIGKILL 後 20 秒)，到點升級 SIGKILL，再超過就直接
# 當已結束往下走，不在自動化流程卡死。
stop() {
    local pid=$(get_pid)
    if [ -z "$pid" ]; then
        echo "🔴 Proxy 目前未在運行。"
        return 0
    fi

    echo "🛑 正在停止 Proxy (PID: $pid)..."
    kill "$pid" 2>/dev/null

    local waited=0
    while [ "$waited" -lt 40 ]; do
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi
        local state=""
        if [ -r "/proc/$pid/stat" ]; then
            state=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
        fi
        if [ "$state" = "Z" ]; then
            break
        fi
        sleep 1
        waited=$((waited + 1))
    done

    rm -f "$PID_FILE"

    if kill -0 "$pid" 2>/dev/null; then
        local state=""
        if [ -r "/proc/$pid/stat" ]; then
            state=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
        fi
        if [ "$state" = "Z" ]; then
            echo "🔒 Proxy 已安全下線。(殭屍進程，pid 已失效)"
            return 0
        fi
        echo "⚡ SIGTERM 後仍在運行，升級 SIGKILL (PID: $pid)..."
        kill -9 "$pid" 2>/dev/null
        waited=0
        while [ "$waited" -lt 20 ]; do
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            local state2=""
            if [ -r "/proc/$pid/stat" ]; then
                state2=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
            fi
            if [ "$state2" = "Z" ]; then
                break
            fi
            sleep 1
            waited=$((waited + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            echo "⚠️ Proxy 仍未確認結束 (PID: $pid)，已逾時，視同已停止，請手動確認。"
        else
            echo "🔒 Proxy 已安全下線。"
        fi
        return 0
    fi

    echo "🔒 Proxy 已安全下線。"
}

# 重啟 Proxy
restart() {
    echo "🔄 正在重啟 Proxy..."
    stop
    sleep 1
    start
}

# 狀態查詢
status() {
    local pid=$(get_pid)
    if [ -n "$pid" ]; then
        echo "🟢 [運行中] Proxy 狀態正常！"
        echo "   - 進程 PID: $pid"
        local mem_mb=$(ps -p "$pid" -o rss= 2>/dev/null | awk '{print int($1/1024)}')
        if [ -n "$mem_mb" ]; then
            echo "   - 記憶體佔用: ${mem_mb} MB"
        fi
        echo "   - 監聽端口: 8787"
        echo "   - 目標轉發: https://openrouter.ai/api/v1"
        echo "   - 最新日誌摘要:"
        tail -n 5 "$LOG_FILE" 2>/dev/null | sed 's/^/      /'
    else
        echo "🔴 [已停止] Proxy 目前處於休眠狀態。"
    fi
}

# 查看日誌
logs() {
    if [ -f "$LOG_FILE" ]; then
        tail -f "$LOG_FILE"
    else
        echo "❌ 日誌檔案不存在: $LOG_FILE"
    fi
}

# 主程式
case "$1" in
    start)
        start
        ;;
    stop)
        stop
        ;;
    restart)
        restart
        ;;
    status)
        status
        ;;
    logs)
        logs
        ;;
    *)
        echo "💡 使用指南: $0 {start|stop|restart|status|logs}"
        exit 1
        ;;
esac

exit 0
