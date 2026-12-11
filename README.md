# cline_agent_kit

Cline 的 Proxy、Telegram 連線與維運腳本。把專案複製到新主機、執行安裝腳本，即可啟動 Proxy 與 Telegram 連線。

## 功能總覽

| 功能 | 說明 |
|---|---|
| LLM Proxy | 本機反向代理（監聽 `127.0.0.1:8787`，轉送至 `https://openrouter.ai/api/v1`）。送出內容若命中遮罩規則，會在送往上游前換成佔位符（例如 `<redacted:secret#N>`），回應再換回真值；開發模式（`PROXY_DEBUG=1`）只記錄請求摘要。 |
| 遮罩規則 | 由 `proxy/secret_patterns.json` 定義，偵測常見金鑰／Token 格式（GitHub token、OpenAI／Anthropic key、Slack token、Bearer、Telegram bot token、私鑰區塊等）。 |
| Proxy 維運 | 啟動／停止／重啟／狀態／看 log；停止後會等總上限 60 秒確認進程結束，逾時先升級 `SIGKILL` 再等 20 秒，仍未結束就視同停止並提示手動確認。 |
| Telegram 連線 | 啟動／停止／重啟／狀態查詢。 |
| 安裝 | 在主機建立執行期目錄、相容連結（`~/proxy.py`、`~/proxy.sh`、`~/test-proxy.sh`、`~/agent.sh`），並設定開機自動啟動；已存在的檔案與設定不會被覆寫。 |
| 一鍵測試 | 依序檢查：Proxy 狀態 → `GET /models` → 一般請求／帶工具／串流／含壞掉工具條目的請求 → 真實 Cline CLI 經 Proxy；全部通過才回傳 0。 |
| 新建 GitHub 倉庫 | 用 `gh` 登入，一鍵建立倉庫（預設私有，可加 `--public`）並推送本機專案；遠端一律使用 SSH。 |

## 檔案結構

| 路徑 | 說明 |
|---|---|
| `proxy/proxy.py` | LLM Proxy 主程式（監聽 `8787`，轉送至 `https://openrouter.ai/api/v1`） |
| `proxy/proxy.sh` | Proxy 操作：`start`、`stop`、`restart`、`status`、`logs` |
| `proxy/test_proxy.sh` | Proxy 一鍵完整測試 |
| `proxy/secret_patterns.json` | 遮罩規則（不含任何金鑰） |
| `telegram/agent.sh` | Telegram 操作：`start`、`stop`、`status`、`restart` |
| `scripts/install.sh` | 安裝：檢查環境、建立執行期目錄與相容連結、設定開機自動啟動 |
| `scripts/new_github_repo.sh` | 以 `gh` 建立 GitHub 倉庫並推送本機專案 |
| `LICENSE` | MIT 授權 |

執行期檔案放在專案目錄之外（預設 `~/runtime/`，可用環境變數覆寫），並由 `.gitignore` 排除，不納入版控：

| 檔案 | 預設位置 |
|---|---|
| `proxy.log`、`proxy.pid` | `~/runtime/` |
| `cline_connect.log`、`cline_connect.pid` | `~/runtime/` |
| `masker_map.json.enc`（含真值的遮罩對照表，加密儲存） | `~/runtime/` |

## 快速開始

```bash
# 在專案根目錄執行
bash scripts/install.sh --check   # 只檢查，不修改任何檔案
bash scripts/install.sh           # 建立執行期目錄、相容連結、開機自動啟動
bash proxy/proxy.sh start && bash proxy/test_proxy.sh
```

之後日常操作（以專案根目錄為準）：

```bash
bash proxy/proxy.sh {start|stop|restart|status|logs}
bash telegram/agent.sh {start|stop|status|restart}
```

Proxy 操作說明：

- `start`：啟動背景 Proxy，等待 2 秒後確認進程仍在運行。
- `stop`：送出 `SIGTERM` 後輪詢進程狀態，殭屍進程視同已結束；總上限 60 秒（SIGTERM 40 秒 + SIGKILL 後 20 秒），逾時視同停止並提示手動確認。
- `restart`：執行 `stop`、等待 1 秒，再執行 `start`。
- `status`：顯示進程、記憶體、監聽端口與最近 5 行記錄摘要。
- `logs`：持續顯示 `~/runtime/proxy.log`。

測試腳本執行前若 Proxy 未啟動，會自動啟動；測試內容包括：`GET /models`、一般請求、帶工具請求、串流請求、含壞掉工具條目的請求，以及真實 Cline CLI 經 Proxy 的呼叫。

## 在新主機安裝

1. 把 `cline_agent_kit` 複製到新主機（例如 `~/work/cline_agent_kit`）。
2. 確認 Cline 已安裝，並已設定 `openai-compatible` Provider 指向 `http://localhost:8787`。
3. 執行 `bash scripts/install.sh --check` 檢查環境（Python、Cline Provider 設定、Telegram Token 檔案）。
4. 執行 `bash scripts/install.sh`：建立 `~/runtime/`、建立相容連結（`~/proxy.py`、`~/proxy.sh`、`~/test-proxy.sh`、`~/agent.sh`，不覆寫已存在的檔案）、在 crontab 加入開機自動啟動（已存在時略過）。
5. 執行 `bash proxy/proxy.sh start && bash proxy/test_proxy.sh` 啟動並驗證。

## 環境變數

| 變數 | 用途 |
|---|---|
| `PROXY_RUNTIME_DIR` | Proxy 執行期目錄（預設 `~/runtime`；`proxy.py` 的遮罩對照表與 `proxy.sh` 的 log、pid 都使用此值） |
| `AGENT_RUNTIME_DIR` | Telegram agent 執行期目錄（預設 `~/runtime`） |
| `PROXY_DEBUG` | 設為 `1` 時記錄請求摘要（不寫 secret 明文）；`proxy.sh start` 會自動帶入 |

## 用 `gh` 建立新 GitHub 倉庫

```bash
# 登入一次即可（裝置碼方式，Token 由 gh 保管）
gh auth login --hostname github.com --git-protocol ssh --web --skip-ssh-key
gh auth status   # 確認已登入

# 建立新倉庫（預設私有，本機路徑為 ~/work/<專案名>）
bash scripts/new_github_repo.sh <專案名> [--local <路徑>] [--public|--private] [--description "說明"]

# 先預覽將執行的指令，不進行建立
bash scripts/new_github_repo.sh <專案名> --dry-run
```

行為：未指定路徑時使用 `~/work/<專案名>`；目錄不存在或尚非 git 倉庫時會建立並初始化；尚無 commit 時會先建立 initial commit 才能推送；遠端已存在時會把 `origin` 指向該倉庫並推送。

## 安全與執行期檔案

- Proxy 只綁 `127.0.0.1:8787`，不驗證來訪身分，僅供本機使用；不要改綁 `0.0.0.0` 對外開放。
- 以下檔案可能包含機密，絕不寫入本專案，也不要複製到版控範圍：
  - Telegram Token：`~/.config/cline/telegram.env`（權限 600）
  - Provider API Key：`~/.cline/data/settings/providers.json`
  - Proxy 遮罩對照表：`~/runtime/masker_map.json.enc`（不在本專案內）
- `.gitignore` 排除 `runtime/`、`*.log`、`*.pid`、`*.env` 與遮罩對照表，作為版控保險；實際執行期檔案寫在專案外，因此專案目錄內不需要 `runtime/`。

## 授權

MIT，見 `LICENSE`。
