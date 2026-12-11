# cline_agent_kit

Cline Agent 可攜式工具組。集中管理 Proxy、Telegram 連線與相關維運腳本，換一台主機時只要複製整個資料夾，執行安裝腳本即可重現環境。

> 命名慣例：檔名、目錄與變數名稱優先使用底線（`_`），避免連字號（`-`）在程式碼中被誤認為減法運算符。

## 內容

| 路徑 | 說明 |
|---|---|
| `proxy/proxy.py` | LLM Proxy 遮罩與還原程式（監聽 `8787`，轉送至 `https://openrouter.ai/api/v1`） |
| `proxy/proxy.sh` | Proxy 的啟動、停止、重啟、狀態與記錄檔查詢腳本 |
| `proxy/test_proxy.sh` | Proxy 一鍵完整測試腳本 |
| `proxy/secret_patterns.json` | 遮罩規則設定（不含任何金鑰） |
| `telegram/agent.sh` | Telegram 連線的啟動、停止、重啟、狀態腳本 |
| `scripts/install.sh` | 新主機安裝腳本：建立執行期目錄、相容連結、設定開機自動啟動 |
| `runtime/` | 執行期檔案（記錄檔、程序檔、遮罩對照表加密檔），不納入版控 |

## 快速使用

```bash
# 啟動 Proxy
bash ~/work/cline_agent_kit/proxy/proxy.sh start

# 查看狀態
bash ~/work/cline_agent_kit/proxy/proxy.sh status

# 一鍵完整測試（狀態、/models、簡單請求、工具、串流、壞掉的 tools[22]、真實 Cline CLI）
bash ~/work/cline_agent_kit/proxy/test_proxy.sh

# 查看記錄檔
bash ~/work/cline_agent_kit/proxy/proxy.sh logs

# Telegram 連線
bash ~/work/cline_agent_kit/telegram/agent.sh status
```

## 換主機遷移

1. 在舊主機將整個 `cline_agent_kit` 資料夾複製到新主機相同位置（例如 `~/work/cline_agent_kit`）。
2. 確認 Cline 已安裝，並已設定 `openai-compatible` Provider 指向 `http://localhost:8787`。
3. 執行安裝前檢查：`bash scripts/install.sh --check`
4. 執行安裝：`bash scripts/install.sh`（會建立 `runtime/`、相容連結 `~/proxy.py`、`~/proxy.sh`、`~/test-proxy.sh`、`~/agent.sh`，並設定開機自動啟動 Proxy；都不會覆寫已存在的檔案）。
5. 啟動並測試：`bash proxy/proxy.sh start && bash proxy/test_proxy.sh`

## 注意事項

- 金鑰與機密資訊**絕不**寫入本專案，也**絕不**上傳到 GitHub：
  - Telegram Token 存放於 `~/.config/cline/telegram.env`（權限 600）
  - Provider 的 API Key 存放於 `~/.cline/data/settings/providers.json`
  - Proxy 的遮罩對照表加密檔存放於 `runtime/masker_map.json.enc`
- `runtime/` 已列入 `.gitignore`，不會被版控。
- 目前另外兩個專案（不在本資料夾內）：
  - `~/work/PrivacyGuard`：Android 防窺 App
  - `~/work/agent_memory`：Agent 長期記憶備份倉庫（本機目錄名稱若為 `agent-memory`，為歷史命名；遷移時建議改名為 `agent_memory` 以統一習慣）
