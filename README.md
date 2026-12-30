# MeetRec

Zoom / Google Meet / Teams 等のオンライン会議において、**会議ボットなし・仮想オーディオドライバ（BlackHole 等）なし**で、ローカル完結の文字起こし・話者分離・議事録作成を行う macOS ネイティブアプリ（Swift / SwiftUI）です。

## 主な特徴

- **2トラック分離録音（Core Audio Process Tap）**: Track 1 = マイク（100% 自分）、Track 2 = システム音声（相手）を 16kHz mono WAV で同時録音
- **会議開始の自動検知**: Zoom / Teams / Slack ハドル / ブラウザ（Google Meet 等）の音声通話を検知して録音開始を提案
- **マルチエンジン・ローカル STT**:
  - 日本語デフォルト: `Haas-ja-v1.5`（`speech.cpp` + Silero VAD、逐語/意図表記切替）
  - 英語・欧州 25 言語超高速: `Parakeet TDT v3`（`FluidAudio` / CoreML ANE・省メモリディスクバック処理）
  - 多言語汎用: `Whisper large-v3-turbo`（`WhisperKit` / CoreML）
- **カスタム語彙辞書**: プロジェクト名・専門用語の単語ブースト（`Haas` の読み指定対応）＋全エンジン共通の誤認識エイリアス補正
- **省計算ローカル話者分離＋声紋メモリ**: システム音声側のみに `FluidAudio`（`pyannote` + `WeSpeaker` / CoreML）を適用。話者リネーム・ワンクリック話者マージに加え、リネームした話者の声紋 Embedding をローカル学習して次回以降の会議で自動ラベル付け
- **MacBook Air フレンドリー**: 会議中は低負荷録音のみ。終了後に `STT → メモリ解放 → 話者分離 → メモリ解放 → LLM` の逐次パイプラインで実行
- **ハイブリッド議事録整形 & Obsidian 連携**: Anthropic Claude 公式 API（Messages API）＋ OpenAI 互換 API（OpenAI / Gemini / OpenRouter / Ollama / LM Studio、`enable_thinking: false` 対応）、カスタムテンプレート、API キー不要の「プロンプト付きワンクリックコピー」、Obsidian Vault への個別 `.md` 書き出し／デイリーノート自動追記

## 動作環境

- macOS 14.2（Sonoma）以降
- Apple Silicon（M1〜M4）
- 推奨メモリ: 16GB 以上（8GB Mac でも軽量構成＋外部 LLM API で動作）

## ビルド・実行（Makefile）

```bash
# タスク一覧
make help

# 依存パッケージ解決
make resolve

# デバッグビルド
make build

# .app バンドルを生成して起動（権限設定が有効になります）
make run

# フォアグラウンド起動（標準出力ログ確認用）
make run-fg

# ユニットテスト実行
make test

# リリース用 .dmg 作成
make dmg

# （任意）CLI から speech.cpp ランタイムを事前導入
make install-speech
```

## ドキュメント

- [要件定義書](docs/required.md)
- [技術・機能仕様書](docs/spec.md)
