#!/bin/bash
# new_github_repo.sh - 一鍵建立 GitHub 私有倉庫並推送本機專案 (用 gh OAuth, 不需再貼 PAT)
# 用法:
#   bash scripts/new_github_repo.sh <專案名> [--local <路徑>] [--public] [--description "說明"] [--dry-run]
# 範例:
#   bash scripts/new_github_repo.sh my_new_app
#   bash scripts/new_github_repo.sh my_new_app --public --description "demo app"
#   bash scripts/new_github_repo.sh existing_app --local ~/work/existing_app
# 行為:
#   - 未給 --local 時, 預設本機路徑為 ~/work/<專案名>
#   - 本機目錄不存在時, 自動建立空目錄並 git init (main 預設分支), 這時不要加 --push (沒 commit 可推)
#   - 本機目錄已存在且是 git 倉庫時: 若沒有 commit 會先用 .gitignore 建一個 initial commit, 再 --push
#   - 倉庫已存在時: 不重複建立, 改為把本機遠端 origin 指向它 (SSH) 並嘗試推送
#   - 一律預設私有倉庫, 要公開請加 --public
# 登入(只需一次):
#   ~/.local/bin/gh auth login --hostname github.com --git-protocol ssh --web --skip-ssh-key
#   會顯示裝置碼, 你去 https://github.com/login/device 輸入即可, Token 由 gh 保管, 不經過 Telegram
set -u

GH_BIN=""
if command -v gh >/dev/null 2>&1; then
  GH_BIN="$(command -v gh)"
elif [ -x "$HOME/.local/bin/gh" ]; then
  GH_BIN="$HOME/.local/bin/gh"
else
  echo "ERROR: 找不到 gh, 請先安裝 GitHub CLI 到 ~/.local/bin" >&2
  exit 1
fi

REPO_NAME=""
LOCAL_PATH=""
VISIBILITY="--private"
DESCRIPTION=""
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --local) shift; LOCAL_PATH="${1:-}";;
    --public) VISIBILITY="--public";;
    --private) VISIBILITY="--private";;
    --description) shift; DESCRIPTION="${1:-}";;
    --dry-run) DRY_RUN=1;;
    -h|--help)
      echo "用法: bash scripts/new_github_repo.sh <專案名> [--local <路徑>] [--public|--private] [--description \"說明\"] [--dry-run]"
      exit 0;;
    --*) echo "ERROR: 未知選項 $1" >&2; exit 1;;
    *)
      if [ -z "$REPO_NAME" ]; then REPO_NAME="$1"; else echo "ERROR: 多餘參數 $1" >&2; exit 1; fi;;
  esac
  shift
done

if [ -z "$REPO_NAME" ]; then
  echo "用法: bash scripts/new_github_repo.sh <專案名> [--local <路徑>] [--public] [--description \"說明\"] [--dry-run]" >&2
  exit 1
fi

# 倉庫名驗證: 只允許英數字, 底線, 連字號, 點 (不要斜線)
case "$REPO_NAME" in
  *[!A-Za-z0-9_.-]*)
    echo "ERROR: 專案名 '$REPO_NAME' 含不允許的字元 (只允許英數字 _ . -)" >&2
    exit 1;;
esac
case "$REPO_NAME" in
  .|..)
    echo "ERROR: 專案名不能是 . 或 .." >&2
    exit 1;;
esac

if [ -z "$LOCAL_PATH" ]; then
  LOCAL_PATH="$HOME/work/$REPO_NAME"
fi

# 若專案名不含底線但本機目錄是連字號版本, 提醒避免誤會 (備份倉庫那個 agent-memory 就是例子)
if [ ! -e "$LOCAL_PATH" ]; then
  ALT_PATH="$HOME/work/$(printf '%s' "$REPO_NAME" | tr '_' '-')"
  if [ "$ALT_PATH" != "$LOCAL_PATH" ] && [ -e "$ALT_PATH" ]; then
    echo "WARN: 本機有相似路徑 $ALT_PATH, 你指定的預設路徑 $LOCAL_PATH 不存在" >&2
    echo "      若要用那個目錄請加 --local $ALT_PATH" >&2
  fi
fi

echo "專案名: $REPO_NAME"
echo "本機路徑: $LOCAL_PATH"
echo "可見性: $VISIBILITY"
[ -n "$DESCRIPTION" ] && echo "說明: $DESCRIPTION"
echo "gh: $GH_BIN"
echo

if [ "$DRY_RUN" = "1" ]; then
  echo "[dry-run] 不會執行任何建立/推送, 只顯示將執行的指令:"
  echo "  $GH_BIN repo create $REPO_NAME $VISIBILITY --remote ssh [--description \"$DESCRIPTION\"]"
  if [ -d "$LOCAL_PATH/.git" ]; then
    echo "  $GH_BIN repo create --source \"$LOCAL_PATH\" --remote ssh --push $VISIBILITY"
  else
    echo "  (本機尚非 git 倉庫, 將 mkdir + git init, 不 --push)"
  fi
  exit 0
fi

# 未登入時直接引導登入, 不降級用 PAT
if ! "$GH_BIN" auth status >/dev/null 2>&1; then
  echo "ERROR: gh 尚未登入。請先執行一次 (Token 不經 Telegram):" >&2
  echo "  $GH_BIN auth login --hostname github.com --git-protocol ssh --web --skip-ssh-key" >&2
  echo "  它會顯示裝置碼, 去 https://github.com/login/device 輸入即可。" >&2
  exit 1
fi

OWNER="$("$GH_BIN" api user --jq .login 2>/dev/null || true)"
if [ -z "$OWNER" ]; then
  echo "ERROR: 無法取得 GitHub 使用者名稱, 請確認 gh 登入狀態" >&2
  exit 1
fi
REMOTE_URL="git@github.com:${OWNER}/${REPO_NAME}.git"
echo "GitHub 帳號: $OWNER"
echo "遠端: $REMOTE_URL"
echo

# 倉庫是否已存在?
REPO_EXISTS=0
if "$GH_BIN" repo view "${OWNER}/${REPO_NAME}" >/dev/null 2>&1; then
  REPO_EXISTS=1
  echo "倉庫已存在: https://github.com/${OWNER}/${REPO_NAME}"
fi

# 本機目錄處理
if [ ! -d "$LOCAL_PATH" ]; then
  echo "本機目錄不存在, 建立空目錄並初始化 git..."
  mkdir -p "$LOCAL_PATH"
  git -C "$LOCAL_PATH" init -b main >/dev/null
  IS_FRESH=1
else
  IS_FRESH=0
  if [ ! -d "$LOCAL_PATH/.git" ]; then
    echo "本機目錄存在但不是 git 倉庫, 初始化 git..."
    git -C "$LOCAL_PATH" init -b main >/dev/null
    IS_FRESH=1
  fi
fi

# 有檔案但還沒 commit 時, 用最小 .gitignore 先建 initial commit 才能 --push
HAS_COMMIT=0
if git -C "$LOCAL_PATH" rev-parse HEAD >/dev/null 2>&1; then HAS_COMMIT=1; fi

if [ "$HAS_COMMIT" = "0" ]; then
  if [ ! -f "$LOCAL_PATH/.gitignore" ]; then
    printf '# 執行期與機密檔案, 不納入版控\n.env\n*.log\n__pycache__/\n' > "$LOCAL_PATH/.gitignore"
  fi
  git -C "$LOCAL_PATH" add -A
  if git -C "$LOCAL_PATH" diff --cached --quiet; then
    echo "本機目錄沒有可提交的檔案, 只建立遠端空倉庫 (之後放檔案再 push)"
    HAS_COMMIT=0
  else
    git -C "$LOCAL_PATH" commit -m "initial commit" >/dev/null && HAS_COMMIT=1
    echo "已建立 initial commit"
  fi
fi

CREATE_ARGS=("$REPO_NAME" "$VISIBILITY" "--remote" "ssh")
if [ -n "$DESCRIPTION" ]; then CREATE_ARGS+=("--description" "$DESCRIPTION"); fi

if [ "$REPO_EXISTS" = "0" ]; then
  if [ "$HAS_COMMIT" = "1" ]; then
    echo "建立遠端倉庫並推送本機專案..."
    "$GH_BIN" repo create "${CREATE_ARGS[@]}" --source "$LOCAL_PATH" --push
  else
    echo "建立遠端空倉庫..."
    # 空倉庫: 在本機目錄反向嚴格執行 gh, 保持遠端為 SSH 時 gh 仍會設定 origin
    (cd "$LOCAL_PATH" && "$GH_BIN" repo create "${CREATE_ARGS[@]}")
  fi
else
  echo "倉庫已存在, 確保 origin 指向 SSH 遠端並推送..."
  if git -C "$LOCAL_PATH" remote get-url origin >/dev/null 2>&1; then
    git -C "$LOCAL_PATH" remote set-url origin "$REMOTE_URL"
  else
    git -C "$LOCAL_PATH" remote add origin "$REMOTE_URL"
  fi
  if [ "$HAS_COMMIT" = "1" ]; then
    git -C "$LOCAL_PATH" push -u origin main 2>&1 | tail -5 || git -C "$LOCAL_PATH" push -u origin HEAD:main 2>&1 | tail -5
  else
    echo "本機無 commit, 略過推送 (遠端已有內容時請勿 force push 覆蓋)"
  fi
fi

echo
echo "完成: https://github.com/${OWNER}/${REPO_NAME}"
echo "本機: $LOCAL_PATH"
git -C "$LOCAL_PATH" remote -v 2>/dev/null | head -2
git -C "$LOCAL_PATH" status -sb 2>/dev/null | head -1
