# session-log — 会話ログの長期保持と Markdown 書き出し

safeclaudediscord で行ったセッションの記録を、ワークスペースごとに残すための仕組みです。

## 何が残るか

| 場所（ワークスペース直下） | 中身 | 用途 |
| --- | --- | --- |
| `.claude-memory/-workspace/<セッションID>.jsonl` | 会話の全記録（ツールの出力も含む） | `-c` での再開、機械処理 |
| `.claude-memory/-workspace/memory/` | Claude が自分で書くメモ（auto memory） | セッションをまたぐ記憶 |
| `.claude-logs/<開始日時>_<ID先頭8桁>.md` | 読みやすい Markdown 版 | 人が読み返す |
| `.claude-logs/INDEX.md` | Markdown 版の一覧（新しい順） | 入口 |

`.claude-memory/` は以前からある仕組みで、`.claude-logs/` がこのフォルダで追加されたものです。
どちらもワークスペース内にあるので、Dropbox などで同期すれば別のマシンでも読めます。

## 仕組み

- `safeclaudediscord.sh` が、このフォルダをコンテナの `/opt/safeclaude/session-log` に読み取り専用でマウントします。
- コンテナの entrypoint は、そこに `settings.json` があれば `claude --settings ...` で読み込みます。
- `settings.json` の中身は 2 つです。
  - `cleanupPeriodDays: 3650` — Claude Code は既定で 30 日より古い会話記録を消します。それを約 10 年に延ばします。
  - `Stop` / `SessionEnd` フック — 応答が終わるたびに `export-markdown.cjs` を実行し、Markdown 版を上書きします。

entrypoint はイメージに焼き込まれているので、**導入後に一度だけ再ビルドが必要**です。

```bash
safeclaudediscord -b
```

再ビルド前の古いイメージでも起動は妨げません（マウントが増えるだけで、何も起きません）。
それ以降、このフォルダの `settings.json` やスクリプトを直しても再ビルドは不要です。

`settings.no-discord.json` は `--no-discord` で起動したときに代わりに読み込まれる設定で、
`settings.json` に「Discord プラグインを無効にする」1 項目を足したものです。
`settings.json` を直したら、こちらにも同じ変更を入れてください。

## Markdown 版に入るもの・入らないもの

- 入る: ユーザーの発言、Claude の返答、使ったツールの名前と要点（1 行）、ツールの失敗（1 行）
- 入らない: ツールの出力全文、思考過程、サブエージェントの内部のやり取り（必要なら `.jsonl` を参照）

時刻は既定で日本時間です。変えるにはコンテナに環境変数 `SAFECLAUDE_LOG_TZ`（例: `UTC`）を渡します。

## 手動で変換する

過去の `.jsonl` を Markdown にしたいときは、ホスト側で直接実行できます（Node.js が必要）。

```bash
for f in .claude-memory/-workspace/*.jsonl; do
  node /path/to/safeclaude/session-log/export-markdown.cjs "$f" .claude-logs
done
```

## 注意

- 会話記録には、Claude が読んだファイルの中身やコマンドの出力がそのまま入ります。
  `.env` の値や API キーが含まれることがあるので、公開レポジトリにコミットするかどうかは
  ワークスペースごとに判断してください（`.claude-memory/` と `.claude-logs/` の両方が対象です）。
- Markdown 版はツールの出力を省いているぶん漏れにくいですが、発言や返答に書かれた内容はそのまま残ります。
- 止めたいときは、このフォルダの `settings.json` を削除するか名前を変えてください。
