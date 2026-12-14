# ime-harness

macOS 標準の日本語 IME（`JapaneseIM-RomajiTyping`）の追加辞書を自動で育成・管理する CLI ツールです。

## 特徴

- **ルート B（追加辞書 `.dictionarydata`）**: `~/Library/Dictionaries/JapaneseInputMethod/ime-harness.dictionarydata` の単一ファイルのみを管理し、既存のユーザ辞書（`TextReplacements.db`）や iCloud 同期に干渉しません。
- **LLM による語彙抽出**: 標準入力やファイルから専門用語・固有名詞・人名・地名を抽出し、読み（ひらがな）と品詞を付与して候補登録します（ローカル Ollama / OpenAI / Anthropic 対応）。
- **安全な承認・同期フロー**: `pending` → `approved` → `synced` のステータスで管理し、`uninstall` で綺麗に設定解除できます。

## ビルド・テスト

```bash
swift test
swift build -c release
```

## 主なコマンド

```text
ime-harness add <reading> <surface> [--pos 普通名詞] [--no-sync]
ime-harness list [--status pending|approved|synced|all] [--json]
ime-harness approve <id|--all>
ime-harness remove <id> [--sync]
ime-harness ingest <file|-> [--provider ollama|openai|anthropic] [--auto-approve]
ime-harness sync [--dry-run] [--no-restart]
ime-harness status
ime-harness doctor
ime-harness uninstall
```
