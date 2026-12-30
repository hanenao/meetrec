# MeetRec 技術・機能仕様書 (`spec.md`)

本書は [required.md](./required.md) に定義された要件を実現するためのアーキテクチャ、モジュール設計、データ仕様、UI 仕様、および非機能実装方針を定める。

---

## 1. システムアーキテクチャ

### 1.1 技術スタック

| レイヤー | 採用技術 | 役割・備考 |
| :--- | :--- | :--- |
| **言語 / UI** | Swift 6 / SwiftUI | macOS ネイティブ UI（メニューバー常駐 + メインウィンドウ） |
| **音声録音** | Core Audio Process Tap (`CATapDescription`) + `AVAudioEngine` / `AVFoundation` | 仮想ドライバ不要の 2 トラック分離録音（フォールバック候補: ScreenCaptureKit） |
| **STT（日本語）** | `speech.cpp` (`libspeech` C API / Metal) + `Haas-ja-v1.5` (GGUF 量子化) | 日本語デフォルト。8GB Mac 向け軽量プリセットとして `Haas-ja-v1.5-lite` を想定 |
| **STT（英語/多言語）** | `WhisperKit` (CoreML) / `FluidAudio` (CoreML) | Phase 1: `Whisper large-v3-turbo` / Phase 2: `Parakeet TDT v3` |
| **話者分離** | `FluidAudio` (CoreML / ANE) | `pyannote (speaker-diarization-community-1)` + `WeSpeaker` |
| **LLM 連携** | `URLSession` (OpenAI Chat Completions 互換 API) | クラウド BYOK + Ollama / LM Studio 両対応 |
| **データ保存** | SwiftData（または SQLite）＋ ローカルファイル（WAV / JSON / Markdown） | 1 会議 = 1 ディレクトリ管理 + メタデータ検索インデックス |
| **シークレット** | macOS Keychain Services | LLM API キーの安全な保管 |
| **配布** | GitHub Releases（署名・公証済み `.dmg`） / Homebrew Cask | モデル非同梱で数十 MB に抑制 |

### 1.2 モジュール構成

```text
MeetRec/
├── App/                   # エントリポイント、MenuBarExtra、メインウィンドウ、DI コンテナ
├── Features/
│   ├── MenuBar/           # 常駐コントロール、経過時間、波形メーター、グローバルショートカット
│   ├── Onboarding/        # 初回起動ウィザード（権限チェック・メモリ判定・初期モデル DL）
│   ├── MeetingList/       # 会議一覧、検索、ステータス表示
│   ├── MeetingDetail/     # タイムスタンプ会話ログ、音声再生、話者リネーム/マージ、議事録表示
│   └── Settings/          # STT/LLM/テンプレート/モデル管理/ストレージ設定
└── Core/
    ├── AudioCapture/      # 2トラック分離録音、リサンプリング、WAV ライター、音量メーター
    ├── Pipeline/          # 逐次処理オーケストレーター（ロード → 推論 → 解放、リトライ管理）
    ├── Transcription/     # TranscriptionEngine プロトコル、SpeechCppEngine、WhisperKitEngine
    ├── Diarization/       # DiarizationEngine プロトコル、FluidAudioDiarizer、タイムスタンプ突合
    ├── Summarization/     # OpenAI 互換クライアント、テンプレート展開、コピー用プロンプト生成
    ├── ModelManager/      # Hugging Face ダウンローダー、SHA256 検証、容量集計・削除
    └── Storage/           # 永続化リポジトリ、Markdown エクスポーター、Keychain ラッパー
```

---

## 2. 音声キャプチャ仕様 (`AudioCapture`)

### 2.1 2トラック分離録音
* **Track 1（マイク入力 / `mic.wav`）**
  * `AVAudioEngine` の入力ノードからシステム既定（または設定で選択した）マイク音声を取得する。
  * 話者は常に「自分（設定可能、デフォルト: `Me` / `自分`）」として確定する。
* **Track 2（システム音声 / `system.wav`）**
  * macOS 14.2+ の Core Audio Process Tap（`CATapDescription` + `AudioHardwareCreateProcessTap`）を使用し、自アプリ以外のシステム音声出力をキャプチャする。
  * これにより、画面収録権限を不要とし「システム音声録音（`NSAudioCaptureUsageDescription`）」権限のみで動作させる（OS 制約や特定環境で問題が出た場合のフォールバックとして ScreenCaptureKit を検討）。

### 2.2 録音フォーマットと時刻同期
* **保存フォーマット**: 各トラックとも **16kHz / 16-bit PCM / Mono WAV** に統一して書き出す（STT および話者分離モデルの要求フォーマットと一致させ、後段の再変換コストを省く）。
  * 1 時間あたりの目安サイズ: 約 115MB / トラック（2 トラック合計 約 230MB）。
* **時刻同期**:
  * 録音開始時に単調増加クロック（`mach_continuous_time` / `AVAudioTime`）を基準時刻 `t0` として記録する。
  * マイクとシステム音声のデバイス開始遅延やサンプルレート差（48kHz / 44.1kHz → 16kHz）を `AVAudioConverter` で吸収し、両 WAV の先頭を `t0` 基準で揃える。
* **障害耐性**:
  * 録音バッファはストリーム書き込みし、途中クラッシュ時でも可能な限り WAV ヘッダを修復・回収できる設計とする。
  * オーディオデバイス変更（イヤホン着脱等）を検知し、自動再接続またはユーザー通知を行う。

### 2.3 メニューバー UI 仕様
* 待機時: モノクロアイコン表示。クリックでポップオーバー展開（録音開始、最近の会議、設定、終了）。
* 録音中: 録音インジケータ付きアイコン＋経過時間（`MM:SS`）表示。ポップオーバー内にマイク／システムそれぞれの入力レベルメーター（波形またはバー）と停止ボタンを表示。
* グローバルショートカット: 録音開始／停止を任意のキーバインド（例: `⌘⇧R`）でトグル可能にする。

---

## 3. 後処理パイプライン＆省メモリ仕様 (`Pipeline`)

### 3.1 状態遷移

```text
idle → recording → transcribing → diarizing → aligning → summarizing → completed
                                                                         ↘ failed (段階別リトライ可能)
```

* 録音中は一切の AI モデルをメモリにロードしない。
* 各ステップの結果をローカルファイル（中間 JSON）へ永続化し、後続ステップ（例: LLM タイムアウト等）が失敗しても録音や文字起こしからやり直さずに再実行できるようにする。

### 3.2 逐次ロード＆解放シーケンス

```text
[録音完了: mic.wav, system.wav]
   │
   ▼ Step 1: STT
   ├─ STT モデルをロード
   ├─ Track 1 (mic.wav) を文字起こし → mic_segments.json
   ├─ Track 2 (system.wav) を文字起こし → system_segments.json
   └─ STT モデル参照を破棄・解放（Metal / CoreML メモリ解放を確認）
   │
   ▼ Step 2: 話者分離（システム音声のみ）
   ├─ FluidAudio (pyannote + WeSpeaker) モデルをロード
   ├─ Track 2 (system.wav) を話者分離 → diarization_segments.json
   └─ 話者分離モデル参照を破棄・解放
   │
   ▼ Step 3: タイムスタンプ突合 & 時系列マージ
   ├─ system_segments と diarization_segments を突合し話者 ID を付与
   ├─ mic_segments に話者 "self" を付与
   └─ 両トラックを startTime 昇順でマージ → transcript.json
   │
   ▼ Step 4: LLM 議事録整形（自動実行設定 ON または手動実行時）
   ├─ OpenAI 互換 API へプロンプト + transcript を送信
   └─ 結果を summary.md に保存、統合 Markdown を生成
```

> **メモリ解放に関する実装注記**: `speech.cpp`（Metal）または CoreML でインプロセス解放時にメモリが OS へ返却されにくい場合（特に 8GB Mac）、Step 1 / Step 2 を専用ワーカー（XPC Service または軽量サブプロセス）で実行し、フェーズ終了時にプロセス終了させることで OS レベルの確実なメモリ回収を担保する。

### 3.3 メモリ容量に応じたプリセット判定
起動時に `ProcessInfo.processInfo.physicalMemory` を参照し、オンボーディング時の推奨モデルを出し分ける。

| 物理メモリ | 推奨プリセット | 日本語 STT | 英語/多言語 STT | 備考 |
| :--- | :--- | :--- | :--- | :--- |
| **8GB** | Lightweight | `Haas-ja-v1.5-lite`（量子化） | `Whisper large-v3-turbo` (軽量量子化 / small 相当も選択可) | 外部 LLM API（BYOK）を推奨 |
| **16GB 以上** | Standard | `Haas-ja-v1.5`（量子化） | `Whisper large-v3-turbo` | BYOK / Ollama / LM Studio いずれも快適動作 |

---

## 4. 文字起こし・話者分離・突合仕様

### 4.1 STT 抽象化インターフェース
```swift
public struct TranscriptSegment: Codable, Sendable, Identifiable {
    public let id: UUID
    public let track: AudioTrack          // .microphone | .system
    public let startTime: TimeInterval    // 秒（録音開始基準）
    public let endTime: TimeInterval
    public let text: String
    public var speakerID: String          // "self" | "SPEAKER_00" | ...
}

public protocol TranscriptionEngine: Sendable {
    var engineID: String { get }
    func loadModel(at url: URL) async throws
    func transcribe(audioURL: URL, language: String?) async throws -> [TranscriptSegment]
    func unloadModel() async
}
```
* **日本語デフォルト**: `SpeechCppEngine`（`Haas-ja-v1.5`）。無音区間スキップ（VAD）を組み合わせ、ハルシネーションと計算時間を抑制する。
* **英語・多言語**: `WhisperKitEngine`（`Whisper large-v3-turbo`）。Phase 2 で `ParakeetEngine`（`FluidAudio` / `Parakeet TDT v3`）を追加。

### 4.2 話者分離 & タイムスタンプ突合アルゴリズム
1. `FluidAudio` に `system.wav` を入力し、`(startTime, endTime, speakerID)` の区間リストを得る。
2. `system_segments` の各文字起こしセグメント `[s_start, s_end]` に対し、話者区間との **重複時間（overlap duration）が最大の `speakerID`** を割り当てる。
3. 重複する話者区間が存在しない短い発話には、時間的に最も近い話者区間（閾値: 例 1.5 秒以内）を割り当て、それ以外は `UNKNOWN` とする。
4. 同一話者が短時間（例: 0.8 秒未満）の無音で連続するセグメントは可読性のため結合可能とする（元タイムスタンプは保持）。
5. マイク側セグメント（`speakerID = "self"`）と統合し、`startTime` 昇順でソートする。

### 4.3 話者リネーム・ワンクリックマージ仕様
* **話者テーブル**: 会議ごとに `speakers: [SpeakerProfile]`（`id`, `displayName`, `isSelf`, `mergedIntoID?`）を保持する。
* **リネーム**: `SpeakerProfile.displayName` を更新すると、会話ログ上の該当話者ラベルと Markdown 出力が即座に反映される。
* **ワンクリック話者マージ**: 対象話者 A を話者 B へマージする操作で、A に属する全セグメントの `speakerID` を B に付け替え、Undo 可能な履歴（または元 ID 参照）を保持する。

---

## 5. LLM 連携・テンプレート・出力仕様

### 5.1 OpenAI 互換 API クライアント (`Summarization`)
* **設定項目（プロファイル複数登録可）**:
  * プロファイル名（例: `OpenAI`, `Gemini`, `Ollama (Local)`, `LM Studio`）
  * `Base URL`（例: `https://api.openai.com/v1`, `http://localhost:11434/v1`, `http://localhost:1234/v1`）
  * `API Key`（ローカル利用時は任意。入力値は Keychain に保存）
  * `Model`（例: `gpt-4.1-mini`, `gemini-2.5-flash`, `qwen3:8b`）
  * `disableThinking` フラグ（ON の場合、リクエストペイロードへ `chat_template_kwargs: { "enable_thinking": false }` 等、推論モデルの思考出力を抑制するパラメータを付与）
  * `timeoutSeconds`（デフォルト 180 秒。ローカル LLM の長文処理を考慮）
* **エンドポイント**: `{Base URL}/chat/completions`（POST / JSON、必要に応じてストリーミング表示対応）
* **接続テスト機能**: 設定画面から疎通・認証・モデル存在を確認できるテストボタンを提供する。

### 5.2 テンプレート＆ワンクリックコピー
* 組み込みテンプレート（編集・複製・新規作成可能）:
  1. **定例会議**: 概要 / 決定事項 / ネクストアクション（担当・期限） / 論点・課題
  2. **1on1**: トピック / フィードバック・気づき / 次のアクション
  3. **技術相談・設計レビュー**: 背景 / 検討案と比較 / 決定した方針 / 未解決事項・TODO
* テンプレート内で `{{transcript}}`, `{{meeting_title}}`, `{{date}}`, `{{participants}}` などのプレースホルダを展開する。
* **プロンプト付きワンクリックコピー**: 選択中のテンプレートに話者付き文字起こし全文を埋め込んだテキストをそのまま `NSPasteboard` へコピーする。

### 5.3 Markdown 出力フォーマット

```markdown
---
title: "2026-12-30 週次定例"
date: 2026-12-30T10:00:00+09:00
duration: "42m 15s"
participants:
  - 自分
  - 田中
  - 佐藤
stt_engine: "Haas-ja-v1.5"
---

# 2026-12-30 週次定例

## 要約・議事録
（LLM による整形結果：決定事項・ネクストアクション等）

---

## 文字起こし全文

- **[00:00:05] 自分**: おはようございます。本日のアジェンダを共有します。
- **[00:00:12] 田中**: よろしくお願いします。進捗から報告します。
```

---

## 6. データ保存・ディレクトリ設計 (`Storage`)

外部送信なしのローカル完結と、万が一のバックアップ・再利用のしやすさを両立するため、ファイルベース＋メタデータ DB 構成とする。

```text
~/Library/Application Support/MeetRec/
├── database.sqlite                  # 会議一覧・検索・設定メタデータ（SwiftData / SQLite）
├── models/                          # ダウンロード済み AI モデル群
│   ├── haas-ja-v1.5/
│   ├── whisper-large-v3-turbo/
│   └── fluidaudio-diarization/
└── meetings/
    └── 2026-12-30_100000_<uuid>/
        ├── meta.json                # 会議メタ情報・話者マッピング・処理状態
        ├── mic.wav                  # Track 1（16kHz mono）
        ├── system.wav               # Track 2（16kHz mono）
        ├── transcript.json          # 突合済みセグメント配列
        ├── summary.md               # LLM 整形結果
        └── export.md                # 統合 Markdown 出力
```

* ストレージ節約オプションとして、設定により「処理完了後に WAV ファイルを自動削除（または手動削除）」できるようにする（デフォルトは音声再生確認のため保持）。

---

## 7. モデル管理＆オンボーディング仕様 (`ModelManager` / `Onboarding`)

### 7.1 初回オンボーディングフロー
1. **ようこそ画面**: アプリの特徴（ローカル処理・仮想ドライバ不要・プライバシー保護）を簡潔に案内。
2. **権限設定ガイド**:
   * マイク権限（`AVCaptureDevice.requestAccess(for: .audio)`）のステータス表示と許可ボタン。
   * システム音声録音権限の案内と「システム設定を開く」ショートカットボタン。
3. **モデル初期ダウンロード**:
   * 物理メモリを自動判定し、推奨セット（STT モデル＋話者分離モデル）を提示。
   * Hugging Face から並列／逐次ダウンロード（進捗率、転送速度、残り時間、キャンセル・再開、サイズ／ハッシュ検証）。
4. **LLM 設定（スキップ可）**:
   * OpenAI 互換 API または Ollama を設定、もしくは「あとで設定（コピー機能を使う）」で即完了。

### 7.2 モデル管理画面
* 各モデルの状態（未導入 / ダウンロード中 / 導入済み）、ファイルサイズ、保存先パス（Finder で開くボタン）を表示。
* 合計ディスク使用量を表示し、不要モデルをワンクリックで安全に削除できる（処理中モデルは削除不可）。

---

## 8. エラーハンドリング・エッジケース仕様

| ケース | 想定挙動 |
| :--- | :--- |
| **権限未許可のまま録音開始** | 録音を開始せず、不足している権限とシステム設定への誘導ダイアログを表示 |
| **録音中のディスク容量不足** | 残容量を定期チェック（例: 500MB 未満で警告、100MB 未満で安全停止・保存） |
| **モデル DL 中のネットワーク切断** | `URLSessionDownloadTask` の resumeData を保持し、再試行で途中から再開 |
| **LLM API タイムアウト / 認証エラー** | 文字起こし結果は保持したままエラー詳細を表示し、設定修正後に要約のみ再実行可能 |
| **スピーカー出力によるマイク回り込み（エコー）** | オンボーディングや注意書きでイヤホン推奨を案内。Phase 2 以降で簡易エコー抑制／重複発話フィルタを検討 |
| **8GB Mac でのメモリ逼迫** | メモリ警告を検知した場合、並列処理を行わず逐次処理＆軽量モデル利用をガイド |

---

## 9. Phase 2 拡張設計メモ（先行考慮事項）

Phase 1 時点から、Phase 2 機能を無理なく追加できるよう以下の拡張ポイントを確保しておく。

* **STT 拡張**: `TranscriptionEngine` プロトコルに `Parakeet TDT v3` と `customVocabulary: [String]` 引数を後から渡せる設計にする。
* **声紋メモリ**: `SpeakerProfile` に将来 `embedding: [Float]?` を紐づけられる構造にし、話者リネーム時にローカル声紋 DB へ登録できるフックを残す。
* **会議自動検知**: Core Audio のアクティブオーディオプロセス一覧を監視する `MeetingDetector` サービスを独立モジュールとして追加可能な構成にする。
* **Obsidian 自動エクスポート**: `MarkdownExporter` に出力先 Security-Scoped Bookmark を渡せる構造にしておき、処理完了フックから自動出力・追記を実行できるようにする。
