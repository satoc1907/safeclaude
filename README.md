# SafeClaude Discord (fork)

> This is a fork of [shi3z/safeclaude](https://github.com/shi3z/safeclaude),
> adding Discord Channels support via `--channels plugin:discord@claude-plugins-official`.
> Runs as `safeclaudediscord` so it can coexist with the original `safeclaude`.

## Discord の事前設定（初回のみ・ホスト側で実施）

通常の Claude Code セッション上で以下を実行します。
```bash
/plugin install discord@claude-plugins-official
/discord:configure YOUR_BOT_TOKEN
/discord:access policy allowlist
```

設定後は `safeclaudediscord` を起動するだけで Discord Bot が自動でオンラインになります。

---


## Discord を使わずに起動する

```bash
safeclaudediscord --no-discord ~/projects/myapp
```

Discord に接続せず、ターミナルの Claude Code だけが立ち上がります。
複数のワークスペースを同時に動かすとき、会話が Discord 上で混ざりません。
`-c` などほかのオプションと併用でき、会話ログも通常どおり残ります。
初回は一度 `safeclaudediscord -b` で再ビルドしてください。

## 会話ログ

セッションの記録はワークスペースごとに残ります。

- `.claude-memory/` — 会話の全記録（`.jsonl`）と Claude のメモ。`-c` での再開に使われます
- `.claude-logs/` — 人が読むための Markdown 版（応答のたびに自動更新、`INDEX.md` が一覧）

30 日で消える既定の設定も延長しています。導入後は一度 `safeclaudediscord -b` で再ビルドしてください。
詳細は [session-log/README.md](session-log/README.md) を参照。

# SafeClaude

> [!CAUTION]
> This software is provided "as is", without warranty of any kind. The authors assume no responsibility for any damage, data loss, or security incidents caused by the use of this tool. Use entirely at your own risk.

Run Claude Code safely inside Docker. Restrict host access to a minimum — only the designated workspace directory is writable.

## Install
```bash
curl -fsSL https://raw.githubusercontent.com/satoc1907/safeclaude/feature/discord-channels/install.sh | bash
```

## Requirements

- Docker
- `ANTHROPIC_API_KEY` environment variable

## Usage
```bash
# Start in current directory
safeclaudediscord

# Start in a specific project directory
safeclaudediscord ~/projects/myapp

# Add read-only directories
safeclaudediscord ~/projects/myapp -r ~/projects/shared-lib -r ~/data
```

## Security Model

| Target | Container Path | Permission |
|---|---|---|
| Workspace directory | `/workspace` | Read-Write |
| Directories specified with `-r` | `/readonly/<name>` | Read-Only |
| All other host files | Not mounted | No access |

- Host filesystem is **not** mounted by default, minimizing data leakage risk
- Network is enabled (needed for pip install, npm install, etc.) but accessible data is restricted
- Claude Code runs with `--dangerously-skip-permissions` inside the container

## Options

```
-b, --build     Force rebuild Docker image
-r, --ro-dir    Add read-only directory (can be specified multiple times)
-h, --help      Show help
```

## License

MIT
