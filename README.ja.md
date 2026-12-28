<p align="center"><img src="design/icon/macos-1024.png" width="128" height="128" alt="cmdsのアプリアイコン"></p>

# cmds

[English](README.md)

cmdsは、AIコーディングエージェントを動かすためのmacOSネイティブのターミナルワークスペースです。ワークスペースは縦に並ぶサイドバーのタブで、
その中をターミナル（[libghostty](https://github.com/ghostty-org/ghostty)で描画）、Webページ、ファイルのライブプレビューを表示するペインに分割できます。
エージェントが入力を待つとペインが光り、サイドバーには各エージェントのコンテキスト、コスト、アカウントの利用上限が表示されます。
`cmds`コマンドを使えば、エージェントやスクリプトからアプリを操作できます。iPhone/iPad用のコンパニオンアプリは、
暗号化した接続でターミナルをミラーリングします。SwiftとAppKitで書かれています。ライセンスはGPL-3.0です。

> ドキュメント（`docs/`）は英語です。

## 主な機能

- **ワークスペースと分割**：gitブランチ、ディレクトリ、待ち受けポート、CPU、メモリを表示する縦タブ。右・下への入れ子の分割、
  ペインのズーム、コンパクトなサイドバー。
- **検索とコマンドパレット**：⌘Fでターミナルのスクロールバックを検索（libghosttyの検索でハイライト。大文字と小文字の
  区別や正規表現も可）。⇧⌘Pでワークスペース、ペイン、メニューのコマンド、エージェントセッション、ポートを探して実行。
- **注目リング**：OSC 9/777の通知、ベル、`cmds notify`でペインが光ります。⇧⌘Uで次の通知へ移動（質問が先）。
- **タブ**：ターミナル、ブラウザ、プレビュー、ファイル一覧のペインをレイアウトのどこにでもタブで重ねられます（⌘T）。リンクやエージェントが開くページは、分割の代わりにブラウザのタブで開きます。
- **ブラウザペイン**：ターミナルの隣にWebKitのブラウザ。スクリプトから操作できます（`cmds browser eval`、`snapshot`）。スマートフォン・タブレット・デスクトップのサイズ表示、ブレークポイント表示、ライト／ダークの切り替えも（`cmds browser device`）。ページのソース表示、コンソール、SEOレポート（MCPでエージェントからも）、要素を指して伝える機能（⇧⌘C：ページの要素をクリックして直したい点を書くと、要素のソースの行とスクリーンショット付きでターミナルのエージェントに届きます）、Google Chromeのブックマークバーも使えます。
- **プレビューペイン**：画像、PDF、動画、Officeファイル（Quick Look）、整形したMarkdown、色分けした差分を表示し、
  ファイルが変わると再読み込みします。ターミナルのパスを⌘クリックしても開けます。
- **ファイル一覧ペイン**：MacまたはSSHホスト（お使いのssh、鍵、エージェントでSFTP接続）のフォルダを一覧表示
  （サイズ、日付、種類、Gitの状態）。2つ並べて、進捗表示と名前の重複の処理つきでコピーや移動ができます。サーバとの
  間は転送キュー（一時停止、キャンセル、再試行）で行います。名前の変更、新規フォルダ、ゴミ箱へ移動（ホストではサーバの
  ゴミ箱へ。削除はしません）。ターミナルの`cd`に追従。ターミナルにファイルをドロップすると、クォートしたパスを入力します。
- **SSHワークスペース**：自分の`ssh`をそのまま使い、制限付きのソケットをサーバーへ転送するので、通知・ステータス・
  エージェントの利用状況がリモートでも使えます。切断時は再接続用の画面を表示。
- **ワークツリーワークスペース**：エージェントごとに新しいブランチと専用のgitワークツリーを用意
  （`cmds new --worktree BRANCH`）。「変更を表示」で差分をプレビューし、閉じるときの削除ではコミットしていない作業や
  プッシュしていないコミットを消しません。
- **コーディングエージェント**：Claude Codeのフックとステータスライン連携、Codexはセッションファイルから利用状況を取得。
  ペインごとのモデル、コンテキスト、コスト、5時間・7日間・利用額の上限。Claude Code用のスキル付き。
- **セッションの復元と再開**：再起動後にレイアウトとディレクトリが戻り、Claude Code／Codex／Antigravityのセッションの再開を提案します。
  ファイル › 最近のエージェントセッションから最近のセッションを新しいワークスペースで再開できます。書き出し・読み込みで別の
  インスタンスへ移せます。
- **複数のClaudeアカウント**：自分の複数のアカウントでClaude Codeのペインを動かせます（`CLAUDE_CONFIG_DIR`）。
  あるアカウントが利用上限に達したら、プロンプトで待機しているときに次のアカウントでセッションを続けます（確認してから、または自動で）。
  自分のアカウントだけを使い、各アカウントでAnthropicの利用規約を守ってください。
- **`cmds` CLIとソケットAPI**：分割、入力、画面の読み取り、通知、ファイル表示、ブラウザ操作、一覧、統計、イベント。JSON出力も可。
- **iPhone/iPadコンパニオン**：QRコードでペアリングし、Mac自身の証明書に固定したTLS 1.3で接続。ローカルネットワーク
  （ピアツーピアWi‑Fiを含む）、Wi‑FiがオフのときはBluetooth LE、外出先ではSSHの中継ホスト経由で接続します。
- **スリープ防止**：cmdsの実行中はアイドルスリープしません。蓋を閉じてもスリープしない設定も選べます。
- 両アプリとも**英語と日本語**に対応。

## 動作環境

- Appleシリコン搭載のMac、macOS 14 Sonoma以降（arm64専用のビルドです）。
- コンパニオンを使う場合はiOS/iPadOS 17以降のiPhone/iPad（任意）。
- ビルドには、Xcode（Swift 5.10のためXcode 15.3以降。開発はXcode 27）、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、
  GhosttyKitのビルド用に[Zig](https://ziglang.org) 0.17.0（固定しているGhosttyが要求するバージョン。`zig version`で確認し、
  パッケージマネージャーのバージョンが違う場合はziglang.orgから入手）が必要です。

## ソースからのビルド

```sh
git clone --recurse-submodules https://github.com/nntokyo/cmds.git
cd cmds                                   # 既存のクローンでは: git submodule update --init

# 1. GhosttyサブモジュールからcmdsのパッチつきでGhosttyKit.xcframeworkを作る（Zigのビルドで数分かかる）
#    vendor/GhosttyKit.xcframeworkのリンクも作る
scripts/build-ghostty.sh

# 2. Xcodeプロジェクトを生成する（生成物なのでコミットしない）
brew install xcodegen
xcodegen generate

# 3. Macアプリ（スキームCmdsApp）。Xcodeでcmds.xcodeprojを開いてもよい
#    メンテナー以外は自分のチームで署名する（下の「署名」を参照）
xcodebuild -scheme CmdsApp -derivedDataPath build/dd DEVELOPMENT_TEAM=<your team id> build
open build/dd/Build/Products/Debug/cmds.app
```

- iOSコンパニオンは`CmdsCompanion`スキームです。Xcodeから実機で実行してください。
- Debugビルドは「cmds Dev」（`tokyo.n-n.cmds.dev`）で、macOSからは別のアプリです。プライバシーの許可（画面収録など）は
  別に求められ、設定とデータも別に保存されます。ワークスペース、セッション、APIソケットは
  `~/Library/Application Support/cmds-dev`に置かれ、同梱の`cmds` CLIはこのビルドにつながります。そのため、
  インストール済みのcmdsのワークスペースやエージェントのセッションに触れずに並べて動かせます。再起動後にmacOSが
  自動で開き直すこともありません。使い捨てのインスタンスにするときは、隔離して起動します
  （[docs/internals/testing.md](docs/internals/testing.md#isolated-instances)）。
- **libghosttyのパッチ**：アプリには`vendor/ghostty-patches`のパッチ（ビューポートを動かさずにスクロールバックを読む等）が
  必要で、パッチなしのGhosttyKitではビルドできません。`scripts/build-ghostty.sh`はビルドの間だけサブモジュールにパッチを
  当てて最後に戻すので、サブモジュールは固定した上流のリビジョンのままです。サブモジュールかパッチが変わったら、もう一度
  実行してください。
- **署名**：`project.yml`はメンテナーのチーム（`DEVELOPMENT_TEAM: LY354RVYHA`）で署名します。自分のチームに書き換えて
  `xcodegen generate`をもう一度実行してください（`xcodebuild`に`DEVELOPMENT_TEAM=…`を渡す方法もあります）。
  詳細とリリースビルド：[docs/internals/release.md](docs/internals/release.md)。
- CLIだけをビルドする場合：`swift build --package-path Packages/CmdsCore --product cmds`。ユニットテストは
  `Packages/CmdsCore`で`swift test`（[テスト](docs/internals/testing.md)）。

## インストール

1. `cmds.app`を`/Applications`（または`~/Applications`）にコピーし、そこから開きます。
2. macOSのファイアウォールがオンの場合、受信接続の許可を求められたら**許可**を選びます（iPhoneコンパニオンに必要）。
   通知も許可してください。
3. 任意：**cmds › コマンドラインツールをインストール…**で`/usr/local/bin/cmds`へのリンクを作ると、cmds以外のターミナルでも
   `cmds`が使えます（cmdsのターミナルでは最初から`PATH`にあります）。

詳しくは[docs/guide/getting-started.md](docs/guide/getting-started.md)。

## クイックスタート

- **⌘N**でワークスペースを開き、**⌘D**／**⇧⌘D**で右／下に分割、**⇧⌘B**でブラウザを分割表示、**⇧⌘O**でファイルを
  プレビュー、**⇧⌘N**でSSHでサーバーに接続します。
- cmdsのターミナルから：

  ```sh
  cmds split down -- npm run dev            # 下の新しいペインで開発サーバーを起動
  cmds browser open http://localhost:3000   # 右にブラウザペイン（2つ目からはタブ）
  git diff | cmds open --diff -             # プレビューペインに色分けした差分
  cmds files                                # このディレクトリをファイル一覧ペインに表示
  long-task; cmds notify "done: $?"         # 終わったらこのペインを光らせる
  ```

- コーディングエージェント：Claude Codeのフックとステータスラインを設定し、Codexの通知をオンにします —
  [docs/guide/ai-agents.md](docs/guide/ai-agents.md)。
- iPhone：Macで**cmds › iPhone/iPadとペアリング…**を選び、コンパニオンで**ペアリングコードをスキャン** —
  [docs/guide/iphone.md](docs/guide/iphone.md)。

## キーボードショートカット

| 操作 | キー |
|---|---|
| 新規ワークスペース／新規SSHワークスペース | ⌘N / ⇧⌘N |
| ワークスペース1〜9を選択 | ⌘1 … ⌘9 |
| 次／前のワークスペース | ⇧⌘] / ⇧⌘[、⌃Tab / ⌃⇧Tab |
| ワークスペースの名前を変更 | ⇧⌘R |
| 右／下に分割 | ⌘D / ⇧⌘D |
| 新規タブ／次のタブ／前のタブ | ⌘T / ⌥⌘] / ⌥⌘[ |
| 左／右／上／下のペインへ移動 | ⌥⌘← / → / ↑ / ↓ |
| ペインをズーム | ⇧⌘↩ |
| 次の通知へ移動 | ⇧⌘U |
| ブラウザを分割表示／プレビューで開く | ⇧⌘B / ⇧⌘O |
| 新規ファイル一覧ペイン | ⇧⌘E |
| アドレスバー／再読み込み（SSHは再接続）／戻る／進む | ⌘L / ⌘R / ⌘[ / ⌘] |
| ペインを閉じる／ワークスペースを閉じる | ⌘W / ⇧⌘W |
| サイドバーの表示切り替え／コンパクト表示 | ⌘B / ⌃⌘S |

すべてのショートカット：[docs/reference/shortcuts.md](docs/reference/shortcuts.md)。

## ドキュメント

| ガイド | リファレンス | 内部構造 |
|---|---|---|
| [はじめに](docs/guide/getting-started.md) | [CLI](docs/reference/cli.md) | [アーキテクチャ](docs/internals/architecture.md) |
| [ワークスペースとペイン](docs/guide/workspaces-and-panes.md) | [ソケットAPI](docs/reference/api.md) | [同期プロトコル](docs/internals/sync-protocol.md) |
| [iPhoneとiPad](docs/guide/iphone.md) | [キーボードショートカット](docs/reference/shortcuts.md) | [SSHペイン](docs/internals/ssh.md) |
| [AIコーディングエージェント](docs/guide/ai-agents.md) | [環境変数](docs/reference/environment.md) | [ローカライズ](docs/internals/localization.md) |
| [音声アシスタント](docs/guide/assistant.md) | | [テスト](docs/internals/testing.md) |
| [動画の編集](docs/guide/video.md) | | |
| | | [リリース](docs/internals/release.md) |

目次：[docs/README.md](docs/README.md)。変更履歴：[CHANGELOG.md](CHANGELOG.md)。

## ライセンス

cmdsは[GNU General Public License v3.0](LICENSE)のフリーソフトウェアです。

### サードパーティのソフトウェア

| コンポーネント | 使用箇所 | ライセンス |
|---|---|---|
| [Ghostty](https://github.com/ghostty-org/ghostty)（libghostty、terminfoとシェル統合のリソース。サブモジュール`vendor/ghostty`） | Macアプリ | MIT（[vendor/ghostty/LICENSE](https://github.com/ghostty-org/ghostty/blob/main/LICENSE)）。Ghostty自身の依存関係はGhosttyのリポジトリを参照 |
| [Sparkle](https://github.com/sparkle-project/Sparkle) 2（自動アップデート） | Macアプリ | MIT（[LICENSE](https://github.com/sparkle-project/Sparkle/blob/2.x/LICENSE)） |
| [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) 2.304（ターミナルの標準フォント。libghosttyにも含まれる） | Macアプリ | SIL OFL 1.1（[ライセンス](App/Resources/Fonts/JetBrainsMono-LICENSE.txt)） |
| [Nerd Fonts](https://github.com/ryanoasis/nerd-fonts) Symbols 3.4.0（ターミナルのアイコン。libghosttyにも含まれる） | Macアプリ | MIT（[ライセンス](App/Resources/Fonts/SymbolsNerdFont-LICENSE.txt)）とSIL OFL 1.1。[収録アイコン集](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/license-audit.md)はMIT、SIL OFL 1.1、CC BY 4.0、Apache-2.0、Unlicense（[通知](App/Resources/Fonts/SymbolsNerdFont-NOTICES.txt)） |
| [uucode](https://github.com/jacobsandlund/uucode)とUnicode Character Database（ターミナルの文字幅と書記素の規則。libghosttyにも含まれる） | Macアプリ | MITとUnicode License V3（[通知](App/Resources/UnicodeTables-NOTICES.txt)） |
| [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh)、[SwiftNIO](https://github.com/apple/swift-nio)、[SwiftNIO Transport Services](https://github.com/apple/swift-nio-transport-services)、[Swift Crypto](https://github.com/apple/swift-crypto)と、その依存先のswift-asn1、swift-atomics、swift-collections、swift-system | iOSコンパニオン（`Packages/CmdsSSH`） | Apache-2.0 |

Macアプリが使うのは、libghosttyとSparkleのほかはAppleのフレームワークだけです。CLIはAppleのフレームワークだけを使っています。
