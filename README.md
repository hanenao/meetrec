<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="MeetRec のアイコン">
</p>

<h1 align="center">MeetRec</h1>

<p align="center">
  オンライン会議を録音し、文字起こし・話者の判別・議事録の作成までを行う、無料でオープンソースの macOS アプリ
</p>

Zoom / Google Meet / Microsoft Teams などの会議で使えます。会議にボットを参加させる必要も、BlackHole のような仮想オーディオドライバを入れる必要もありません。録音・文字起こし・話者の判別は、すべて Mac の中で処理します。

| 議事録 | 文字起こし |
| :---: | :---: |
| ![議事録の画面](docs/images/summary.png) | ![文字起こしの画面](docs/images/transcript.png) |

<sub>画面の会議と人名は架空のものです。</sub>

紹介ページ: https://hanenao.github.io/meetrec/

## できること

- **自分と相手を分けて録音**: マイクと Mac から出る音声を、別々のファイルに同時に録音します。Zoom などの通話を検知して、録音の開始を提案することもできます。
- **Mac の中で文字起こし**: 会議の言語に合わせて 3 つのモデルから選べます。
- **話者の判別**: 相手側の声を人ごとに分けます。名前の変更、話者の統合、発言ごとの変更ができます。名前を付けた人の声の特徴を Mac に保存し、次の会議から自動で名前を付けます。
- **録音中の速報**（日本語のみ・既定はオフ）: 話したそばから文字起こしを表示します。正式な文字起こしは録音の終了後に作ります。
- **議事録の作成**: Claude、OpenAI、Gemini、OpenRouter のほか、Ollama と LM Studio を使えば議事録も Mac の中だけで作れます。ChatGPT のプランや、インストール済みの Claude Code も使えます（[詳しく](#サブスクで議事録を作る)）。形式はテンプレートで変えられます。AI を設定しない場合は、プロンプト付きの全文をコピーして、ほかの AI に貼り付けられます。
- **聞き返しと検索**: 再生に合わせて発言を強調します。会議名・議事録・発言を検索し、一致した発言に移動できます。
- **用語の登録**: 社名や製品名など、間違いやすい表記を登録すると自動で直します。
- **書き出し**: Markdown で保存できます。Obsidian の Vault への保存と、デイリーノートへの追記にも対応します。

### 文字起こしのモデル

モデルはアプリに含まれていません。初回の画面または設定からダウンロードします。

| 会議の言語 | モデル | サイズの目安 |
| :--- | :--- | ---: |
| 日本語（既定） | Haas-ja-v1.5（[speech.cpp](https://github.com/nyosegawa/speech.cpp)） | 約 700MB |
| 英語・欧州の言語 | Parakeet TDT v3（[FluidAudio](https://github.com/FluidInference/FluidAudio)） | 約 650MB |
| 多言語 | Whisper large-v3-turbo（[WhisperKit](https://github.com/argmaxinc/WhisperKit)） | 約 1.6GB |

話者の判別には、別に約 60MB のモデル（pyannote / WeSpeaker）を使います。

## 動作環境

- macOS 14.2（Sonoma）以降
- Apple Silicon 搭載の Mac
- メモリ 16GB 以上を推奨（8GB では、録音中の速報をオフにして使うことを勧めます）

## インストール

Homebrew でインストールできます。

```bash
brew install --cask hanenao/tap/meetrec
```

[Releases](https://github.com/hanenao/meetrec/releases) から `.dmg` をダウンロードすることもできます。どちらの場合も、Apple の公証を受けていないため、初めて開くときは警告が出ます。「システム設定」の「プライバシーとセキュリティ」で「このまま開く」を選んでください。

自分でビルドする場合は、Xcode（Swift 6 以降）を入れた Mac で次を実行します。

```bash
git clone https://github.com/hanenao/meetrec.git
cd meetrec
make run
```

`build/MeetRec.app` が作られ、起動します。

## 使い方

1. 初回の画面で、マイクの許可とモデルのダウンロードを済ませます。議事録も作る場合は、使う AI を選びます（任意）。
2. 「録音を開始」を押します。メニューバーや `⌘⇧R` からも操作できます。初めて録音するときに、システム音声の録音の許可を求められます。
3. 会議が終わったら録音を停止します。文字起こしと話者の判別が順に進みます。議事録はボタンを押して作ります。録音のあとに自動で作る設定もあります（既定はオフ）。

スピーカーで聞くと、相手の声がマイクにも入ります。イヤホンの利用を勧めます。録音する前に、参加者の同意を得てください。

### キーボード操作

| 操作 | キー |
| :--- | :--- |
| 録音の開始・停止 | `⌘⇧R` |
| 検索 / 次の一致 / 前の一致 | `⌘F` / `⌘G` / `⇧⌘G` |
| 議事録 / 文字起こし | `⌘1` / `⌘2` |
| 詳細の表示 | `⌃⌘I` |
| 再生・一時停止 | スペース / `⌥⌘P` |
| 10 秒戻る / 進む | `⌥⌘←` / `⌥⌘→` |

## サブスクで議事録を作る

API キーの代わりに、契約中のプランで議事録を作れます。設定の「AI」で選びます。一覧にない場合は「+」から追加してください。

| | 準備 | 使うもの |
| :--- | :--- | :--- |
| **ChatGPT（プラン）** | 「Continue with ChatGPT」を押し、ブラウザでログイン | ChatGPT のプランの利用枠。OpenAI のプレビュー機能のため、変わることがあります |
| **Claude（claude コマンド）** | [Claude Code](https://code.claude.com/docs) をインストールし、ターミナルで `claude auth login` を実行 | Claude Code の現在のログイン。API キーでログインしている場合は API の料金がかかります |

MeetRec は OpenAI と Anthropic のどちらとも提携していません。

## データの扱い

- 録音、文字起こし、議事録、声の特徴は `~/Library/Application Support/MeetRec/` に保存します。
- 外部の AI を選ぶと、議事録を作るときに文字起こしの内容をそのサービスに送ります。音声は送りません。設定画面で、AI ごとに外部へ送るかどうかを確認できます。
- API キーと ChatGPT のログイン情報は、macOS のキーチェーンに保存します。Claude Code のログイン情報は読み取りません。
- 上記のほかに、モデルと speech.cpp のダウンロードで通信します。

## 開発

| コマンド | 内容 |
| :--- | :--- |
| `make build` | デバッグビルド |
| `make test` | ユニットテスト |
| `make fmt` / `make lint` | コードの整形 / 整形と規約の確認 |
| `make run` | `.app` を作って起動 |
| `make run-fg` | ログを表示しながら起動 |
| `make dmg` | 配布用の `.dmg` を作成 |
| `make help` | すべてのコマンドを表示 |

`Sources/MeetRecCore` に録音・文字起こし・保存などの処理、`Sources/MeetRecApp` に画面があります。

### 紹介ページ

`site/` の HTML を GitHub Pages で公開しています。`main` に変更が入ると自動で反映されます。手元では `python3 -m http.server -d site` で確認できます。

### リリース

`main` に変更が入ると、[tagpr](https://github.com/Songmu/tagpr) が次のリリース用の PR を作ります。その PR をマージすると、タグと GitHub Release が作られ、`.dmg` が添付されます。続けて [homebrew-tap](https://github.com/hanenao/homebrew-tap) の Cask も更新します。この更新には、書き込みができるトークンを `HOMEBREW_TAP_TOKEN` としてリポジトリの Secrets に登録しておく必要があります。上げるバージョンは、PR に `tagpr:minor` か `tagpr:major` のラベルを付けて変えられます。

### 資料

- [要件定義書](docs/required.md)
- [技術・機能仕様書](docs/spec.md)

## ライセンス

[MIT](LICENSE)
