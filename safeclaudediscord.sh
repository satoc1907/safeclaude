#!/bin/bash
set -euo pipefail

# シンボリックリンクを解決して実際のスクリプトの場所を取得
SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
    DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
    SOURCE="$(readlink "$SOURCE")"
    [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
SCRIPT_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
IMAGE_NAME="safeclaudediscord"
CONTAINER_NAME="safeclaude-$$"

# Usage
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] [WORKSPACE_DIR]

Docker上でClaude Codeを安全に実行します。
ホストのファイルは読み取り専用、指定ディレクトリのみ書き込み可能。

Arguments:
  WORKSPACE_DIR   書き込み可能なワーキングディレクトリ (デフォルト: カレントディレクトリ)

Options:
  -b, --build     Dockerイメージを強制的に再ビルド
  -c, --continue  前回のセッションを再開（claude -c 相当）
      --no-discord  Discord に接続せず、ターミナルの Claude Code だけを起動
                  （複数のワークスペースを同時に動かすとき、会話が Discord 上で混ざらない）
  -r, --ro-dir    追加の読み取り専用マウント (複数指定可)
  -h, --help      このヘルプを表示

Examples:
  $(basename "$0")                          # カレントディレクトリで起動（新規セッション）
  $(basename "$0") -c                       # 前回のセッションを再開
  $(basename "$0") --no-discord             # Discord なしで起動
  $(basename "$0") ~/projects/myapp         # 指定ディレクトリで起動
  $(basename "$0") -c ~/projects/myapp      # 指定ディレクトリで前回セッション再開
  $(basename "$0") -b ~/projects/myapp      # イメージ再ビルドして起動

Security:
  - ホスト全体はマウントしない (情報漏洩防止)
  - WORKSPACE_DIR のみ /workspace に読み書き可能でマウント
  - -r で指定したディレクトリのみ /readonly/* に読み取り専用でマウント
  - Claude Code は --dangerously-skip-permissions で起動
  - ネットワークは有効だが、送れる情報を最小限に制限
EOF
    exit 0
}

# Parse arguments
FORCE_BUILD=false
CONTINUE_SESSION=false
NO_DISCORD=false
EXTRA_RO_MOUNTS=()
WORKSPACE_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -b|--build)
            FORCE_BUILD=true
            shift
            ;;
        -c|--continue)
            CONTINUE_SESSION=true
            shift
            ;;
        --no-discord)
            NO_DISCORD=true
            shift
            ;;
        -r|--ro-dir)
            EXTRA_RO_MOUNTS+=("$2")
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        -*)
            echo "Error: Unknown option $1" >&2
            usage
            ;;
        *)
            WORKSPACE_DIR="$1"
            shift
            ;;
    esac
done

# Default workspace to current directory
if [[ -z "$WORKSPACE_DIR" ]]; then
    WORKSPACE_DIR="$(pwd)"
fi

# Resolve to absolute path
WORKSPACE_DIR="$(cd "$WORKSPACE_DIR" 2>/dev/null && pwd)" || {
    echo "Error: ディレクトリが存在しません: $WORKSPACE_DIR" >&2
    exit 1
}

echo "=== SafeClaude ==="
echo "  Workspace (読み書き可): $WORKSPACE_DIR"
echo "  Memory (会話履歴): $WORKSPACE_DIR/.claude-memory"
echo "  Log (Markdown版): $WORKSPACE_DIR/.claude-logs"
if [[ "$CONTINUE_SESSION" == true ]]; then
    echo "  Mode: 前回セッション再開 (-c)"
fi
if [[ "$NO_DISCORD" == true ]]; then
    echo "  Discord: 使いません (--no-discord)"
fi
if [[ ${#EXTRA_RO_MOUNTS[@]} -gt 0 ]]; then
    for d in "${EXTRA_RO_MOUNTS[@]}"; do
        echo "  ReadOnly: $d"
    done
fi
echo ""

# Build image if needed
if [[ "$FORCE_BUILD" == true ]] || ! docker image inspect "$IMAGE_NAME" &>/dev/null; then
    echo "Dockerイメージをビルド中..."
    docker build --build-arg CLAUDE_UID="$(id -u)" -t "$IMAGE_NAME" "$SCRIPT_DIR"
    echo ""
fi

# Construct mount options
MOUNT_OPTS=(
    # Workspace: read-write
    -v "$WORKSPACE_DIR:/workspace:rw"
)

# Add read-only mounts (only explicitly specified directories)
for ro_dir in "${EXTRA_RO_MOUNTS[@]:-}"; do
    [[ -z "$ro_dir" ]] && continue  # -r 未指定時の空要素。cd "" は成功し、カレントディレクトリがマウントされてしまう
    abs_ro="$(cd "$ro_dir" 2>/dev/null && pwd)" || {
        echo "Warning: 読み取り専用ディレクトリが見つかりません: $ro_dir" >&2
        continue
    }
    mount_point="/readonly/$(basename "$abs_ro")"
    MOUNT_OPTS+=(-v "$abs_ro:$mount_point:ro")
done

# Pass through API key
ENV_OPTS=()
#if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
#   ENV_OPTS+=(-e "ANTHROPIC_API_KEY=$ANTHROPIC_API_KEY")
#fi

# プロキシ設定の自動引き継ぎ（NCC等プロキシ環境用）
if [[ -n "${http_proxy:-}${HTTP_PROXY:-}" ]]; then
    ENV_OPTS+=(-e "http_proxy=${http_proxy:-${HTTP_PROXY:-}}")
    ENV_OPTS+=(-e "https_proxy=${https_proxy:-${HTTPS_PROXY:-}}")
    ENV_OPTS+=(-e "HTTP_PROXY=${HTTP_PROXY:-${http_proxy:-}}")
    ENV_OPTS+=(-e "HTTPS_PROXY=${HTTPS_PROXY:-${https_proxy:-}}")
fi

# -c オプション: 前回セッション再開
if [[ "$CONTINUE_SESSION" == true ]]; then
    ENV_OPTS+=(-e "CLAUDE_CONTINUE=1")
fi

# --no-discord: Discord に接続しない。
# entrypoint が --channels を付けずに起動し、Discord プラグインも無効にする（要・対応済みイメージ）。
# 加えて下で channels ディレクトリ（bot token）をマウントしないので、
# 再ビルド前の古いイメージでもトークンが無く、Discord には繋がらない。
if [[ "$NO_DISCORD" == true ]]; then
    ENV_OPTS+=(-e "CLAUDE_NO_DISCORD=1")
fi

# 認証情報永続化用ディレクトリ
# 単一ファイルのbind mountだとClaude Codeのatomic rename書き込みが失敗するため、
# ディレクトリごとマウントし、entrypoint.shがコピーイン/コピーアウトする
AUTH_DIR="$HOME/.claude/safeclaude-auth"
mkdir -p "$AUTH_DIR"
# 初回のみ: ホストに既存の認証情報があれば引き継ぐ
if [[ -f "$HOME/.claude/.credentials.json" && ! -f "$AUTH_DIR/.credentials.json" ]]; then
    cp "$HOME/.claude/.credentials.json" "$AUTH_DIR/.credentials.json"
fi

# Pass through Claude config if it exists
# pluginsはコンテナ内で管理するためマウントから除外
CONFIG_MOUNTS=()
# 認証情報ディレクトリをマウント
CONFIG_MOUNTS+=(-v "$AUTH_DIR:/home/claude/.claude-auth")
if [[ -f "$HOME/.claude/config.json" ]]; then
    CONFIG_MOUNTS+=(-v "$HOME/.claude/config.json:/home/claude/.claude/config.json:ro")
fi
# settings.json は enabledPlugins を含む場合のみマウントする
# （含まない settings.json でイメージ内設定を上書きすると、プラグインが無効化されるため）
if [[ -f "$HOME/.claude/settings.json" ]]; then
    if grep -q "enabledPlugins" "$HOME/.claude/settings.json"; then
        CONFIG_MOUNTS+=(-v "$HOME/.claude/settings.json:/home/claude/.claude/settings.json:ro")
    else
        echo "⚠️  ~/.claude/settings.json に enabledPlugins が無いためマウントをスキップします"
        echo "    （イメージ内蔵のプラグイン設定を使用します）"
    fi
fi
# STATUS.md 更新規約をユーザーメモリとして注入（全セッション共通）
if [[ -f "$SCRIPT_DIR/claude-global.md" ]]; then
    CONFIG_MOUNTS+=(-v "$SCRIPT_DIR/claude-global.md:/home/claude/.claude/CLAUDE.md:ro")
fi

# Discord channel の状態（bot token / allowlist）を永続化
# 条件付きマウントだと、コンテナ内で /discord:configure しても --rm で設定が消え、
# Bot がトークン無しで即終了する（メッセージが届かない）ため、無条件で作成してマウントする
# --no-discord のときは bot token をコンテナに渡さない
if [[ "$NO_DISCORD" != true ]]; then
    CHANNELS_DIR="$HOME/.claude/channels"
    mkdir -p "$CHANNELS_DIR"
    CONFIG_MOUNTS+=(-v "$CHANNELS_DIR:/home/claude/.claude/channels")
    if [[ ! -f "$CHANNELS_DIR/discord/.env" ]]; then
        echo "⚠️  Discord未設定です。起動後に /discord:configure <BOT_TOKEN> を実行してください"
        echo "    設定は $CHANNELS_DIR に永続化されます"
        echo ""
    fi
fi
# .claude.json は直接マウントするとホスト固有パス情報でClaude Codeの起動がブロックされるため、
# 一時パスにread-onlyでマウントし、entrypoint.sh がフィルタしてからコピーする
if [[ -f "$HOME/.claude.json" ]]; then
    CONFIG_MOUNTS+=(-v "$HOME/.claude.json:/tmp/.claude.json.host:ro")
fi
# 会話履歴の永続化（-c による再開に必要）
# ワークスペース直下の .claude-memory に保存し、別マシン（MacBook / DGX Spark など）で
# 同じワークスペースを開けば履歴を引き継げるようにする。
# Dropbox/git 等での同期を前提とし、両マシンの safeclaudediscord.sh を揃えること。
MEMORY_DIR="$WORKSPACE_DIR/.claude-memory"
mkdir -p "$MEMORY_DIR"
CONFIG_MOUNTS+=(-v "$MEMORY_DIR:/home/claude/.claude/projects")

# 会話ログの長期保持と Markdown 書き出し（詳細は session-log/README.md）
# - session-log/settings.json を entrypoint が `claude --settings` で読み込む
#   （cleanupPeriodDays の延長と、応答ごとに Markdown を書き出すフック）
# - Markdown は $WORKSPACE_DIR/.claude-logs に出力される
SESSION_LOG_DIR="$SCRIPT_DIR/session-log"
if [[ -f "$SESSION_LOG_DIR/settings.json" ]]; then
    CONFIG_MOUNTS+=(-v "$SESSION_LOG_DIR:/opt/safeclaude/session-log:ro")
fi

# Run container
exec docker run \
    --rm \
    -it \
    --name "$CONTAINER_NAME" \
    "${MOUNT_OPTS[@]}" \
    ${ENV_OPTS[@]:+"${ENV_OPTS[@]}"} \
    ${CONFIG_MOUNTS[@]:+"${CONFIG_MOUNTS[@]}"} \
    "$IMAGE_NAME"