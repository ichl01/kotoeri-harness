# kotoeri-harness

**`(読み, 表記, 品詞)` を渡すだけで、Mac 標準の日本語入力（ライブ変換）の追加辞書へ安全に反映し、初回から変換に出やすくする事前学習と、使われない語の自動整理までを担う CLI / ハーネスです。**

自分のスクリプトや AI エージェント、Notion / Obsidian など好きなソースから単語を流し込むことも、同梱の自動収集機能を使ってそのまま始めることもできます。

### できること

- **CLI / ローカル HTTP API から Mac 標準 IME へ単語を流し込める**: `add` コマンドやローカル HTTP（`POST /ingest`）経由で、自分のスクリプト・AI エージェント・メモツールなど好きなソースから辞書を更新できます。
- **初回からライブ変換に出しやすくなる（Pre-warming）**: 追加辞書への登録と同時に `libmecabra` で事前学習（`--prewarm`）を行うため、最初から変換候補の上位・ライブ変換に出現しやすくなります。
- **使った語だけ残して、使わない候補は勝手に掃除する**: 確信度の低い候補は変換の邪魔にならない形で仮登録（`trial`）し、Mac の学習 DB を読み取り専用で観測して、実際に変換確定された語だけを定着させ、使われない語は期限で自動整理します。
- **既存のユーザ辞書や iCloud 同期を壊さない**: Mac 標準のテキスト置換や iCloud 同期には触れず、専用の追加辞書ファイル 1 つだけを管理します。不要になったら `uninstall` 1 回で綺麗に元に戻せます。

### 同梱の収集機能（オプション）

自前で単語の供給源を用意しなくてもすぐ試せる入口として、以下の収集機能も内蔵しています。

- **手元のテキスト・クリップボードからの自動抽出**: 手元のテキストを流すと、以下の手法で自動的に読みを検出し、辞書登録できます（各手法の仕組みと使いどころの詳細は [docs/extraction.md](docs/extraction.md) を参照）。
  - **ルール抽出（デフォルト・設定不要）**: ルビ付き表記（`漢字（よみ）`）やカタカナ複合語から、API キーなしで確実に読みを抽出します。
  - **Wikipedia 補完（`--wiki`）**: ルールで読みが取れない漢字複合語や英字語について、日本語 Wikipedia から読みを補完してローカルにキャッシュします。
  - **外部 LLM（Gemini / OpenAI / Anthropic / Ollama）**: API キーやローカル Ollama を設定すると、文脈から難読固有名詞や専門用語の読みを抽出します。
- **打ち直し観測（`--retype`）**: 誤変換してすぐ消して打ち直した語をローマ字キー列から拾って候補化できます(オプトイン・要アクセシビリティ(macOS 27+ は Device Control and Data Access 権限))。
- **ブラウザ拡張との連携**: [`kotoeri-harness-extension`](https://github.com/ichl01/kotoeri-harness-extension) を併用すると、Chrome / Arc / Safari で読んだ Web 記事や X・Threads・Discord Web の反応からも自動で語彙を流し込めます（本体単体ではブラウザ内のページは取得しません）。

### なぜ「ユーザ辞書（テキスト置換）」ではなく追加辞書を使うのか

Mac 標準の「ユーザ辞書（テキスト置換 / `TextReplacements.db`）」ではなく、日本語 IM の**追加辞書（`.dictionarydata`）** を使っているのには以下の理由があります。

- **iCloud 同期や既存のテキスト置換を汚さない**: 手動で管理している定型文やスニペットと混ざらず、別の Mac / iPhone へ勝手に同期されません。
- **1 ファイルで一括撤去できる**: `kotoeri-harness.dictionarydata` 1 つだけを管理しているため、`uninstall` 1 回で綺麗に元へ戻せます。
- **`trial` 仮登録ができる**: 追加辞書なら Pre-warming をスキップして変換候補の下位に仮置きできるため、実際に使った語だけを学習 DB から観測して昇格させる運用が可能です。

---

## 推奨の常用構成（用途別）

ビルド・配置（下記参照）が済んだら、目的に合わせて次のいずれかの形で常駐させると扱いやすいです。

- **AI エージェント・自前スクリプトから単語を流すだけ**
  - 都度 `kotoeri-harness add <読み> <表記>` を叩くか、ローカル HTTP 受け口（`POST /ingest`）だけを開けておきます。
  ```bash
  kotoeri-harness service install --binary /opt/homebrew/bin/kotoeri-harness --no-clipboard --prewarm
  ```
- **手元のコピペ・メモから自動で育てる（標準常用）**
  - クリップボード監視＋Wikipedia 補完＋Pre-warming をまとめて有効にします。
  ```bash
  kotoeri-harness service install --binary /opt/homebrew/bin/kotoeri-harness --wiki --prewarm
  ```
- **打ち直し観測・ブラウザ拡張までフル活用**
  - 上記に `--retype` を足し、[`kotoeri-harness-extension`](https://github.com/ichl01/kotoeri-harness-extension) を併用します。
  ```bash
  kotoeri-harness service install --binary /opt/homebrew/bin/kotoeri-harness --wiki --prewarm --retype
  ```
  - `--retype` を使う場合は `System Settings → Privacy & Security` で `kotoeri-harness`（手動実行時はターミナルアプリ）の許可が必要です（macOS 26 以前は **アクセシビリティ（Accessibility）**、macOS 27 以降は **Device Control and Data Access**）。

---

## 技術的な特徴

- **非破壊な追加辞書同期**:
  `~/Library/Dictionaries/JapaneseInputMethod/kotoeri-harness.dictionarydata` の単一ファイルのみを生成・更新し、既存の追加辞書設定へ安全にマージします。標準のユーザ辞書（テキスト置換 / `TextReplacements.db`）や iCloud 同期には一切触れません。
- **ハイブリッド語彙抽出（LLM ゼロ〜外部 LLM / Wikipedia 補完）**:
  - デフォルト（`auto`）は、ルビ付き表記（`漢字（よみ）`）やカタカナ複合語を LLM なしで高精度に抜く `RuleBasedExtractor` を軸に動作します。同一表記に対してはルール読みを常に優先します。
  - Gemini / OpenAI / Anthropic の API キー、またはローカルの Ollama を設定している場合は、文脈からの難読固有名詞抽出も併用できます。
  - `--wiki` を付けると、読みが取れなかった漢字複合語や大文字始まりの英字語について日本語 Wikipedia（REST API ＋ Action API フォールバック）から読みを解決し、結果をローカル SQLite（`wiki_cache`）へキャッシュします。
- **`trial` 仮登録 & 学習 DB 観測による自動承認 / 自動否認**:
  `--auto-trial` で確信度の低い候補を `trial`（Pre-warming なし・変換候補の下位）として仮登録し、`kotoeri-harness reconcile` で macOS の学習辞書（`DynamicPhraseLexicon_ja_JP.db`）を読み取り専用スキャンします。実際にユーザーが変換確定した語は `approved` へ自動昇格し、同読み衝突や TTL（デフォルト 14 日）超過の語は `rejected` へ自動整理されます。
- **`libmecabra` による事前学習（Pre-warming）**:
  `sync --prewarm`（または `--prewarm-all`）を使うと、承認済みエントリを macOS 標準の `libmecabra.dylib` 経由で学習辞書へ事前登録し、初回からライブ変換・上位候補に出やすくできます。
- **常駐デーモン（`daemon`）**:
  クリップボード監視（パスワードマネージャー由来の `ConcealedType` / `TransientType` や URL・シークレット文字列を自動除外）と `127.0.0.1` のローカル HTTP 受信サーバー（`POST /ingest`）を動かし、溜まったテキストを一定間隔でまとめて抽出・`reconcile`・同期します。
- **外部ランタイム不要の Swift 単一バイナリ & クリーンなアンインストール**:
  Python や Node.js なしで動作し、`kotoeri-harness uninstall` で設定登録と生成ファイルを安全に解除できます。

---

## エントリの状態遷移

抽出や登録された単語は SQLite マスター DB 上で以下の 5 状態を持ちます。`sync` の対象になるのは `trial`・`approved`・`synced` ですが、`sync` 後に `synced` へ遷移するのは `approved` のみで、`trial` は辞書へ仮反映されたあとも `trial` のまま維持されます。

```mermaid
stateDiagram-v2
    [*] --> pending: ingest（デフォルト）
    [*] --> trial: ingest --auto-trial / daemon（確信度 < 0.90）/ retype
    [*] --> approved: add / ingest --auto-approve / ingest --auto-trial・daemon（確信度 >= 0.90）

    pending --> approved: approve
    trial --> trial: sync（.dictionarydata へ仮反映・prewarm なし）
    trial --> approved: reconcile（学習 DB で変換確定を検出）
    trial --> rejected: reconcile（TTL 14日超過 / 同読み衝突）
    approved --> synced: sync（.dictionarydata へ反映 + prewarm）
```

---

## 動作要件

- **実行環境**: macOS 13 (Ventura) 以降（日本語ローマ字入力 `JapaneseIM-RomajiTyping`）
  - 動作確認済み環境: **macOS 27.2.1（Apple Silicon）**
  - `--provider apple`（`FoundationModels` 抽出）を利用する場合は **macOS 26 以降** が必要です
- **非公開 API への依存**: 追加辞書の生成に `Preferences.prefPane` 内部クラス（`JIMPrivateSpecialtyDictionaryManager`）、事前学習に `/usr/lib/libmecabra.dylib` を動的ロードして利用しています。OS アップデートで仕様が変わった場合は `kotoeri-harness doctor` で確認してください
- **ビルド環境**: Swift 6.0 以降（Xcode または Xcode Command Line Tools）
- **Linux 上での開発・単体テスト**:
  - Swift 6.0+ および `libsqlite3-dev`（コアロジック・SQLite・抽出・デーモンバッチの `swift test` が実行可能）

---

## ビルドとインストール

```bash
git clone https://github.com/ichl01/kotoeri-harness.git
cd kotoeri-harness
swift build -c release
```

ビルドしたバイナリをパスの通った場所へ配置します。

```bash
# Apple Silicon Mac（Homebrew 利用環境・sudo 不要・推奨）
install -m 755 .build/release/kotoeri-harness /opt/homebrew/bin/kotoeri-harness

# Intel Mac や /usr/local/bin へ置く場合
sudo install -m 755 .build/release/kotoeri-harness /usr/local/bin/kotoeri-harness
```

> **Note (Apple Silicon macOS でアップデートするとき):** LaunchAgent などで稼働中のバイナリを `cp` でそのまま上書きすると、カーネルのコード署名キャッシュ（vnode）との不整合により次回実行時に `SIGKILL (exit 137)` で終了することがあります。新しい inode として配置される `install -m 755`（または事前に `rm -f` してから `cp`）を使うと回避できます。

---

## クイックスタート

### 1. 環境診断

macOS の日本語入力設定バンドル（`Preferences.prefPane`）、辞書ディレクトリ、自動修正設定（`JIMPrefAutocorrectionKey`）の状態を確認します。

```bash
kotoeri-harness doctor
```

> **Note (`autocorrection` の `[WARN]` について):** `JIMPrefAutocorrectionKey` が ON（または未設定で macOS デフォルト ON）の場合、ライブ変換時の自動修正が働いて独自語や短い読みの入力途中で別の一般語へ書き換えられることがあります。気になる場合は「システム設定 → キーボード → 日本語（ローマ字入力）」の「タイプミスを自動修正」を OFF にするか、以下で無効化できます。
> ```bash
> defaults write com.apple.inputmethod.Kotoeri JIMPrefAutocorrectionKey -bool false
> killall -9 JapaneseIM-RomajiTyping
> ```

### 2. 手動で単語を追加して即時反映

```bash
kotoeri-harness add てすいち テスト単語壱 --pos 普通名詞
```

追加だけ溜めたい場合は `--no-sync` を付けます。

### 3. テキストから候補を抽出（`ingest`）

```bash
# ルールベース + Wikipedia 補完で抽出（API キー不要）
echo '雙峰祭でKubernetesと筑波大学について話す' | kotoeri-harness ingest - --provider rule --wiki --auto-trial

# ファイルから抽出（GEMINI_API_KEY 等があれば auto でハイブリッド抽出）
kotoeri-harness ingest ./notes.md --auto-trial
```

### 4. 候補の確認・承認・同期・事前学習

```bash
# 候補一覧を確認
kotoeri-harness list

# pending 候補を手動承認する場合
kotoeri-harness approve --all

# 実際に反映される CSV を事前確認
kotoeri-harness sync --dry-run

# 追加辞書へ同期（--prewarm で新規承認分を事前学習）
kotoeri-harness sync --prewarm
```

### 5. `trial` 候補の自動整理（`reconcile`）と常駐運用（`daemon`）

```bash
# 学習 DB を読み取り専用スキャンして、使われた trial を昇格・期限切れを却下して再同期
kotoeri-harness reconcile --sync

# クリップボード監視 + ローカル HTTP 受信 + 定期バッチを起動
kotoeri-harness daemon --port 48123 --interval 300 --wiki --prewarm

# macOS の launchd へ常駐登録する場合（Apple Silicon の例）
kotoeri-harness service install --binary /opt/homebrew/bin/kotoeri-harness --wiki --prewarm
```

`--retype` を付けると打ち直し観測（ローマ字キー列からの読み推定）が有効になります。利用するには `System Settings → Privacy & Security` で `kotoeri-harness`（手動実行時はターミナルアプリ）を許可してください（未許可でもデーモン自体は落ちず、クリップボード監視や HTTP 受信・定期同期は継続動作します）。

- **macOS 26 以前**: **アクセシビリティ（Accessibility）**
- **macOS 27 以降**: **Device Control and Data Access**（アイコンは従来のアクセシビリティアイコンのまま）

### 6. 状態確認・アンインストール

```bash
kotoeri-harness status
kotoeri-harness uninstall
```

---

## コマンドリファレンス

| コマンド | 説明 |
| :--- | :--- |
| `kotoeri-harness add <reading> <surface> [--pos <品詞>] [--no-sync]` | 単語を承認済みとして登録し、IME へ同期します。`--pos` は `普通名詞`（デフォルト）, `サ変名詞`, `人名`, `地名`, `組織名`, `形容詞`, `副詞`, `接尾語`, `動詞`, `無品詞` を指定できます。 |
| `kotoeri-harness list [--status pending\|trial\|approved\|synced\|rejected\|all] [--json]` | 登録されているエントリを一覧表示します。 |
| `kotoeri-harness approve <id\|--all>` | `pending` 状態の候補を `approved` に変更します。 |
| `kotoeri-harness remove <id> [--sync]` | エントリを DB から削除します。`--sync` を付けると削除後の状態で辞書を再同期します。 |
| `kotoeri-harness ingest <file\|-> [--provider auto\|rule\|gemini\|ollama\|openai\|anthropic\|apple] [--auto-approve\|--auto-trial] [--wiki]` | テキストから語彙候補を抽出し、DB に登録します。`apple` は macOS 26+ `FoundationModels` 向けの実験的オプトインです。 |
| `kotoeri-harness sync [--dry-run] [--no-restart] [--prewarm] [--prewarm-all]` | `trial`・`approved`・`synced` エントリを `.dictionarydata` へ反映します。`--prewarm` は新規承認分を、`--prewarm-all` は既存 `synced` 分も含めて `libmecabra` で事前学習します。 |
| `kotoeri-harness reconcile [--ttl-days 14] [--sync]` | `DynamicPhraseLexicon_ja_JP.db` を読み取り専用スキャンし、`trial` エントリを自動承認または自動否認します。 |
| `kotoeri-harness daemon [--port 48123] [--interval 300] [--no-clipboard] [--retype] [--prewarm] [--wiki] [--once]` | クリップボード監視・打ち直し観測（`--retype`、要 Accessibility / macOS 27+ は Device Control and Data Access 権限）・`127.0.0.1` HTTP サーバーを起動し、バッチ抽出・`reconcile`・同期を定期実行します。`--once` はバッチ 1 回のみ実行して終了します。 |
| `kotoeri-harness inspect-learning [--dir <path>] [--recent <N>] [--json]` | macOS の 5 つの学習辞書 DB を読み取り専用で診断し、件数・同読み衝突・直近学習エントリを表示します。 |
| `kotoeri-harness service <install\|uninstall\|status> [options]` | macOS の `launchd` LaunchAgent（`dev.kotoeri-harness.daemon`）の登録・解除・状態確認を行います（`--print-only` で plist 内容のみ出力）。 |
| `kotoeri-harness status` | DB パス、プロバイダ設定、ステータス別件数、最終同期履歴を表示します。 |
| `kotoeri-harness doctor` | macOS 環境・`Preferences.prefPane`・辞書ディレクトリ・`JIMPrefAutocorrectionKey` の診断を実行します。 |
| `kotoeri-harness uninstall` | `JIMPrefSpecialtyDictionariesKey` から `kotoeri-harness.dictionarydata` を外し、辞書ファイルを削除します。 |

---

## 設定とデータ保存先

### 設定ファイル（任意）

`~/.config/kotoeri-harness/config.json` を置くとデフォルト設定を上書きできます。

```json
{
  "provider": "auto",
  "enableWikipediaLookup": true,
  "ollamaBaseURL": "http://127.0.0.1:11434"
}
```

### 環境変数

環境変数は設定ファイルより優先されます。旧名 `IME_HARNESS_*` も後方互換として読み取られます（`KOTOERI_HARNESS_*` が優先）。

| 環境変数 | 説明 | デフォルト |
| :--- | :--- | :--- |
| `KOTOERI_HARNESS_DB_PATH` | SQLite マスター DB のパス | macOS: `~/Library/Application Support/kotoeri-harness/harness.db`<br>Linux: `~/.local/share/kotoeri-harness/harness.db` |
| `KOTOERI_HARNESS_PROVIDER` | 抽出プロバイダ（`auto` / `rule` / `gemini` / `ollama` / `openai` / `anthropic` / `apple`） | `auto` |
| `KOTOERI_HARNESS_MODEL` | 使用するモデル名 | プロバイダ既定値（`gemini-2.5-flash`, `qwen2.5:7b` 等） |
| `KOTOERI_HARNESS_OLLAMA_URL` | Ollama サーバーのベース URL | `http://127.0.0.1:11434` |
| `KOTOERI_HARNESS_WIKI` | Wikipedia 読み解決の有効化（`1` / `true`） | `false` |
| `GEMINI_API_KEY` | Gemini API キー | なし |
| `OPENAI_API_KEY` | OpenAI API キー | なし |
| `ANTHROPIC_API_KEY` | Anthropic API キー | なし |

---

## 開発・テスト

Swift Testing（`import Testing`）で全ユニットテストを記述しています。

```bash
# Xcode ありの macOS / Linux 環境
swift test

# Xcode.app なし（CommandLineTools のみ）の macOS 環境
swift test --disable-sandbox -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

---

## ライセンス & 注意事項

- [MIT License](LICENSE)
- 追加辞書の生成には macOS 標準の `Preferences.prefPane` 内部クラスを、事前学習には `libmecabra.dylib` を動的ロードして利用しています。OS のメジャーアップデート後に挙動が変わった場合は `kotoeri-harness doctor` で状態を確認してください。
