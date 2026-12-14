# ime-harness

macOS 標準の日本語入力プログラム（`JapaneseIM-RomajiTyping`）向けの辞書を、日常のテキストや作業コンテキストから自動で育成・管理する CLI ツールです。

標準の日本語 IME は一般的な語彙には強い一方で、専門用語・固有名詞・略語・人名などの取り込みを手動で行う手間がかかります。`ime-harness` は、テキストからの語彙抽出（ローカル LLM / クラウド LLM）とローカル SQLite マスター管理、macOS 標準の「追加辞書（Specialty Dictionary）」への非破壊な自動反映を単一の Swift バイナリで提供します。

---

## 主な特徴

- **非破壊な追加辞書同期**:
  `~/Library/Dictionaries/JapaneseInputMethod/ime-harness.dictionarydata` の単一ファイルのみを生成・更新し、既存の追加辞書設定へ安全にマージします。標準のユーザ辞書（テキスト置換 / `TextReplacements.db`）や iCloud 同期には一切触れません。
- **LLM による語彙抽出**:
  メモ・技術記事・標準入力などのテキストから、標準辞書で変換しにくい専門用語や固有名詞を抽出し、ひらがなの読みと品詞タグを自動付与します。ローカルの Ollama をデフォルトとしつつ、OpenAI / Anthropic API にも対応しています。
- **承認制ワークフローと重複排除**:
  抽出された候補は `pending` → `approved` → `synced` のステータスでローカル SQLite DB に管理されます。同一テキストの再抽出を防ぐイベント重複排除や、出現回数（`hit_count`）の記録も備えています。
- **外部ランタイム不要の Swift 単一バイナリ**:
  Python や Node.js の実行環境をユーザーに要求せず、ビルドしたバイナリ 1 つで完結します。
- **クリーンなアンインストール**:
  `ime-harness uninstall` で、`com.apple.inputmethod.Kotoeri` の登録解除と `.dictionarydata` の削除を安全に行えます。

---

## 動作要件

- **実行環境**: macOS 13 (Ventura) 以降（日本語ローマ字入力 `JapaneseIM-RomajiTyping`）
- **ビルド環境**: Swift 5.10 以降（Xcode Command Line Tools または Swift ツールチェーン）
- **語彙抽出（`ingest` を利用する場合）**:
  - [Ollama](https://ollama.com/)（デフォルト・ローカル完結）、または OpenAI / Anthropic の API キー
- **Linux 上での開発・単体テスト**:
  - Swift 5.10+ および `libsqlite3-dev`（ビジネスロジックと SQLite まわりの `swift test` が実行可能）

---

## ビルドとインストール

```bash
git clone https://github.com/ichl01/ime-harness.git
cd ime-harness
swift build -c release
```

ビルドしたバイナリをパスの通った場所へ配置します（例: `/usr/local/bin`）。

```bash
cp .build/release/ime-harness /usr/local/bin/ime-harness
```

---

## クイックスタート

### 1. 環境診断

macOS の日本語入力設定バンドル（`Preferences.prefPane`）や辞書ディレクトリの状態を確認します。

```bash
ime-harness doctor
```

### 2. 手動で単語を追加して即時反映

```bash
ime-harness add てすいち テスト単語壱 --pos 普通名詞
```

`add` はデフォルトで即時同期まで実行します（追加だけ先に溜めたい場合は `--no-sync` を付けます）。

### 3. テキストやファイルから候補を抽出（`ingest`）

```bash
# ローカル Ollama を使ってファイルから抽出（デフォルト）
ime-harness ingest ./notes.md

# 標準入力からパイプで渡す
pbpaste | ime-harness ingest -

# 抽出と同時に承認まで進める場合
ime-harness ingest ./notes.md --auto-approve
```

### 4. 候補の確認・承認・同期

```bash
# 承認待ちの候補を確認
ime-harness list --status pending

# ID を指定して承認（または --all で一括承認）
ime-harness approve 2
ime-harness approve --all

# 実際に反映される CSV を事前確認
ime-harness sync --dry-run

# macOS 日本語 IME へ同期
ime-harness sync
```

### 5. 状態確認・アンインストール

```bash
# DB の件数や最終同期結果を確認
ime-harness status

# macOS 日本語 IME からの登録解除と生成ファイルの削除
ime-harness uninstall
```

---

## コマンドリファレンス

| コマンド | 説明 |
| :--- | :--- |
| `ime-harness add <reading> <surface> [--pos <品詞>] [--no-sync]` | 単語を承認済みとして登録し、IME へ同期します。`--pos` は `普通名詞`（デフォルト）, `サ変名詞`, `人名`, `地名`, `組織名`, `形容詞`, `副詞`, `接尾語`, `動詞`, `無品詞` を指定できます。 |
| `ime-harness list [--status pending\|approved\|synced\|rejected\|all] [--json]` | 登録されているエントリを一覧表示します。 |
| `ime-harness approve <id\|--all>` | `pending` 状態の候補を `approved` に変更します。 |
| `ime-harness remove <id> [--sync]` | エントリを DB から削除します。`--sync` を付けると削除後の状態で辞書を再同期します。 |
| `ime-harness ingest <file\|-> [--provider ollama\|openai\|anthropic] [--auto-approve]` | テキストから LLM で語彙候補を抽出し、DB に登録します。 |
| `ime-harness sync [--dry-run] [--no-restart] [--prewarm]` | 承認済み・同期済みエントリを `.dictionarydata` へ反映します。`--no-restart` で IME プロセスの再起動をスキップします。`--prewarm` は事前学習フック用オプションです（現在 macOS 実機向けの組み込み準備中）。 |
| `ime-harness status` | DB パス、LLM プロバイダ設定、ステータス別件数、最終同期履歴を表示します。 |
| `ime-harness doctor` | macOS 環境・`Preferences.prefPane`・辞書ディレクトリの診断を実行します。 |
| `ime-harness uninstall` | `JIMPrefSpecialtyDictionariesKey` から `ime-harness.dictionarydata` を外し、辞書ファイルを削除します。 |

---

## 設定とデータ保存先

### 設定ファイル（任意）

`~/.config/ime-harness/config.json` を置くとデフォルト設定を上書きできます。

```json
{
  "provider": "ollama",
  "model": "qwen2.5:7b",
  "ollamaBaseURL": "http://127.0.0.1:11434"
}
```

### 環境変数

環境変数は設定ファイルより優先されます。

| 環境変数 | 説明 | デフォルト |
| :--- | :--- | :--- |
| `IME_HARNESS_DB_PATH` | SQLite マスター DB のパス | macOS: `~/Library/Application Support/ime-harness/harness.db`<br>Linux: `~/.local/share/ime-harness/harness.db` |
| `IME_HARNESS_PROVIDER` | 使用する LLM プロバイダ（`ollama` / `openai` / `anthropic`） | `ollama` |
| `IME_HARNESS_MODEL` | 使用するモデル名 | `qwen2.5:7b` / `gpt-4o-mini` / `claude-3-5-haiku-latest` |
| `IME_HARNESS_OLLAMA_URL` | Ollama サーバーのベース URL | `http://127.0.0.1:11434` |
| `OPENAI_API_KEY` | OpenAI 利用時の API キー | なし |
| `ANTHROPIC_API_KEY` | Anthropic 利用時の API キー | なし |

---

## 仕組み

1. **辞書の生成**:
   macOS に標準搭載されている `Preferences.prefPane`（`JapaneseIM-RomajiTyping.appex` 内）を動的にロードし、`JIMPrivateSpecialtyDictionaryManager` を通じて CSV（`読み,表記,品詞`）をネイティブの `.dictionarydata`（XML plist + Marisa trie バイナリ）へコンパイルします。
2. **設定への安全マージと反映**:
   `com.apple.inputmethod.Kotoeri` の `JIMPrefSpecialtyDictionariesKey` 配列から既存の追加辞書一覧を読み取り、`ime-harness.dictionarydata` だけを安全に追加／削除したうえで設定変更通知を送り、`killall -9 JapaneseIM-RomajiTyping` で入力プロセスを再起動して反映します。
3. **初回変換の挙動について**:
   追加辞書に登録された語彙は Space キーによる本変換候補に現れます。未学習状態では標準辞書の既存分割より下位の候補に出る場合がありますが、1 回確定すると macOS 側の学習辞書（`DynamicPhraseLexicon_ja_JP.db` 等）に記憶され、以降はライブ変換や上位候補にも出やすくなります。

---

## ロードマップ

- **Phase 1（現在）**: コア CLI（SQLite マスター管理、LLM 語彙抽出、追加辞書 `.dictionarydata` 同期、`doctor` / `uninstall`）
- **Phase 2（予定）**:
  - `daemon` サブコマンド（クリップボード監視、`127.0.0.1` ローカル HTTP 受信、定期同期）
  - ブラウザ拡張（別リポジトリとして配布予定。閲覧・いいね等のコンテキストをローカルデーモンへ送信）
  - `libmecabra` による事前学習（Pre-warming）およびオプトインのテキスト置換同期（iCloud 連携向け）
- **Phase 3（予定）**:
  - Accessibility API を用いた打ち直し観測（確定直後の削除・再入力パターンの自動学習）
  - macOS 学習辞書 DB の読み取り専用診断

---

## 開発・テスト

macOS / Linux のどちらでもコアロジック・CSV 生成・SQLite CRUD・LLM レスポンスパーサ・CLI フローの単体テストを実行できます。

```bash
swift test
```

---

## 注意事項

- 追加辞書の生成には macOS 標準の入力メソッド設定バンドル（`Preferences.prefPane`）の内部クラスを動的ロードして利用しています。OS のメジャーアップデートで内部仕様が変更された場合は、`ime-harness doctor` で状態を確認してください。
- 登録されたデータはすべてユーザーのローカル環境および選択した LLM プロバイダとの通信のみで完結します。
