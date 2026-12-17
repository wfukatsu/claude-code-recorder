# macOS ネイティブアプリ版設計書 (`CCRec.app`)

[English](macos-app-design.md) | 日本語

`claude-code-recorder`（`ccrec`）の macOS ネイティブアプリ版（`CCRec.app`）のアーキテクチャ、エンジン連携、ネイティブ CLI、UI/UX、セキュリティ、ビルド・配布に関する設計書です。現行の CLI / ブラウザ UI の仕様については [リファレンス](reference.ja.md) および [操作マニュアル](manual.ja.md) を参照してください。

- [1. 概要・目的](#1-概要目的)
- [2. 設計前提（確定事項）](#2-設計前提確定事項)
- [3. アーキテクチャ選定（ADR）](#3-アーキテクチャ選定adr)
- [4. システム全体アーキテクチャ](#4-システム全体アーキテクチャ)
- [5. エンジン拡張設計（`engine/`）](#5-エンジン拡張設計engine)
- [6. ネイティブ Swift CLI（`ccrec`）設計](#6-ネイティブ-swift-cliccrec設計)
- [7. macOS UI / UX 設計](#7-macos-ui--ux-設計)
- [8. プロジェクト・モジュール構成（Swift 6）](#8-プロジェクトモジュール構成swift-6)
- [9. セキュリティ・プライバシー・権限設計](#9-セキュリティプライバシー権限設計)
- [10. ビルド・パッケージング・署名・配布](#10-ビルドパッケージング署名配布)
- [11. 段階的実装ロードマップ](#11-段階的実装ロードマップ)

---

## 1. 概要・目的

現行の `claude-code-recorder`（v1.4.0）は、Node.js 製 CLI/フック + Java 17（ScalarDB）エンジン + ローカル HTTP ブラウザ UI で構成されています。
本設計では、既存の **`~/.ccrec` データ・ScalarDB マルチ DB アーキテクチャ・`prompt-coach` スキルとの 100% 互換性** を保ちつつ、macOS ユーザーにゼロセットアップ・常駐・ネイティブ体験を提供する **`CCRec.app`** を定義します。

### 解決する課題

| 現行の課題 | macOS ネイティブアプリでの解決 |
|---|---|
| Node.js 18+ と Java 17+ の事前インストールが必要。nvm 切替でフックが壊れる | **最小 JRE をアプリに同梱**し、フック/CLI を **ネイティブ Swift バイナリ** 化。外部ランタイム依存をゼロにする |
| 閲覧のたびにターミナルで `ccrec ui` を起動・Ctrl-C 終了する必要がある | メニューバー常駐 + 標準 macOS ウィンドウで即座に閲覧・検索 |
| 記録が正常か・キューが詰まっていないか `ccrec doctor` まで気づけない | メニューバーの状態ランプ＋異常時のシステム通知で即座に把握 |
| `config.json`・`.ccrec-ignore`・`database.properties`・一時停止が手動編集 | ネイティブ設定画面 (`Cmd+,`) とメニューバーから直感的に操作 |
| 配布が `gh release download` → `npm install -g` と手順が多い | 署名・公証済み `.dmg` / Homebrew Cask + Sparkle 自動更新 |

---

## 2. 設計前提（確定事項）

| 項目 | 決定事項 |
|---|---|
| **対象 OS** | macOS 14.0 (Sonoma) 以降 |
| **対象アーキテクチャ** | Apple Silicon (`arm64`) および Intel (`x86_64`) を同時サポート（アーキテクチャ別 DMG + Homebrew Cask 自動振り分け） |
| **配布形態** | Direct Distribution（Developer ID Application 署名 + Apple Notarization + Hardened Runtime、App Sandbox 無効）。Mac App Store は対象外 |
| **エンジン稼働モード** | **省メモリモード（ウィンドウ閉鎖後、一定時間アイドルで自動休止）を既定**とし、設定画面から**常駐モード**へ切り替え可能 |
| **互換性** | 既存の `~/.ccrec`（SQLite / PostgreSQL 等 ScalarDB 設定、`config.json`, `spool/`, `drivers/`, `prompt-coach/`）および `ccrec` CLI / `prompt-coach` スキルと 100% 互換 |

---

## 3. アーキテクチャ選定（ADR）

macOS ネイティブアプリ化における最大の設計判断は **データ・記録エンジン層の扱い** です。

### 選択肢の比較

| 観点 | 案 A: SwiftUI UI + Swift CLI + バンドル JRE エンジン（採用） | 案 B: WKWebView ハイブリッド（現行 Web UI ラップ） | 案 C: Swift フルリライト（GRDB / SQLite 直アクセス） |
|---|---|---|---|
| **ScalarDB / 全社 DB 互換性** | ◎ 既存 `ScalarDbRecordStore` をそのまま利用（PostgreSQL 等へ設定差替のみで対応） | ◎ 同じ | ✕ ScalarDB 独自のトランザクション列・スキーマ互換が壊れる。将来展開と分断 |
| **ロジック単一真実源** | ◎ `TranscriptParser`, `Redactor`, `NetworkUse`, `SessionSummary`, `Pricing` を 100% 共有 | ◎ 同じ | ✕ Java / Swift の二重実装・乖離リスク大 |
| **macOS ネイティブ体験** | ◎ SwiftUI, Swift Charts, メニューバー, 高速スクロール, 設定画面, 通知 | △ Web の見た目・操作感が残る | ◎ 最高 |
| **Node.js / 外部 Java 依存** | ◎ 不要（JRE 同梱 + Swift CLI） | ◎ 不要（JRE 同梱時） | ◎ 不要 |
| **アプリサイズ（DMG / 展開）** | ○ 約 55–75 MB / 約 110–140 MB | ○ 約 55–75 MB | ◎ 約 10–15 MB |
| **常駐メモリ (RSS)** | ◎ 省メモリ休止時 UI のみ ~35–45 MB / エンジン稼働時 +80–120 MB | △ WebContent + JVM で ~200 MB+ | ◎ ~35–50 MB |
| **フック実行時間** | ◎ ~5–10 ms（Swift バイナリ） | ◎ ~5–10 ms | ◎ ~5–10 ms |

### 採用理由: 案 A（Swift Front + Bundled Java Core）

`claude-code-recorder` の中核価値は **ScalarDB 抽象化による個人 SQLite から全社 DB への拡張性** と、テスト済みの Java エンジン群にあります。UI・OS 統合・CLI/Hook を 100% ネイティブ Swift で構築し、記録・集計・ストレージ層は既存の `engine/` を同梱 JRE 上のローカルサイドカーとして再利用します。さらに省メモリモードを既定とすることで、普段のバックグラウンド常駐時のメモリ消費も低く抑えます。

---

## 4. システム全体アーキテクチャ

```mermaid
flowchart TB
    subgraph Claude["Claude Code"]
        CC["Claude Code Process"]
        JSONL["~/.claude/projects/**/*.jsonl"]
        Settings["~/.claude/settings.json"]
        CC -->|writes| JSONL
        CC -->|reads hooks| Settings
    end

    subgraph Bundle["CCRec.app (Native macOS Application)"]
        direction TB
        App["CCRec (SwiftUI + AppKit)<br/>MenuBarExtra / MainWindow / Settings"]
        CLI["ccrec (Swift Native Binary)<br/>hook / CLI / prompt-coach 互換"]
        Daemon["Bundled Engine (jlink JRE 17 + ccrec-engine.jar)<br/>オンデマンド休止 (既定) / 常駐 (設定)"]
        App <-->|"Loopback HTTP/JSON + SSE<br/>(ephemeral port + Bearer token)"| Daemon
        App -->|spawns & supervises| Daemon
    end

    subgraph Data["~/.ccrec/ (mode 0700)"]
        Spool["spool/*.json, *.done, *.ignored"]
        Lock["ingest.lock"]
        Run["run/daemon.json & summary-cache.json"]
        DB["ccrec.sqlite3<br/>(or PostgreSQL via database.properties)"]
        Conf["config.json / database.properties / paused"]
        Coach["prompt-coach/reports & runs"]
    end

    CC -->|"SessionStart / Stop /<br/>SubagentStop / SessionEnd"| CLI
    CLI -->|"atomic write (~5ms)"| Spool
    CLI -.->|"エンジン稼働中: POST /api/ingest"| Daemon
    CLI -.->|"エンジン休止/未起動時: detached ingest"| Daemon
    Daemon -->|FileLock| Lock
    Daemon -->|read| JSONL
    Daemon -->|ScalarDB| DB
    Daemon <--> Conf
    Daemon <--> Run
    App -->|read reports & cache| Coach
    App -->|read cache / watch| Run
    App -->|install/check hooks| Settings
```

### アプリバンドル構造 (`CCRec.app`)

```text
CCRec.app/
└── Contents/
    ├── Info.plist
    ├── MacOS/
    │   └── CCRec                        # SwiftUI + AppKit メインアプリ
    ├── Frameworks/
    │   └── Sparkle.framework            # 自動更新フレームワーク
    └── Resources/
        ├── AppIcon.icns                 # 既存 icon.svg ベースの macOS アイコン
        ├── bin/
        │   └── ccrec                    # Swift ネイティブ CLI & Hook バイナリ（APFS 非大文字小文字環境での衝突回避）
        ├── engine/
        │   ├── ccrec-engine.jar         # 既存 shadowJar（ネイティブ lib 分離済み）
        │   ├── ccrec.jsa                # AppCDS 共有アーカイブ（起動高速化）
        │   └── native/
        │       └── libsqlitejdbc.dylib  # 署名・公証のため JAR から外出し
        └── runtime/                     # jlink で生成した最小カスタム JRE (~45MB)
            ├── bin/java
            └── lib/...
```

### 記録〜反映のシーケンス（省メモリ休止時 / 稼働時）

```mermaid
sequenceDiagram
    participant CC as Claude Code
    participant Hook as ccrec hook (Swift)
    participant Spool as ~/.ccrec/spool
    participant Engine as Bundled Engine (Java)
    participant UI as CCRec.app (SwiftUI)

    CC->>Hook: Hook Event (stdin JSON)
    alt paused マーカーあり or .ccrec-ignore
        Hook-->>CC: exit 0 (< 3ms)
    else 通常記録
        Hook->>Spool: atomic write <session>.json
        alt エンジン稼働中 (run/daemon.json あり & 応答可)
            Hook->>Engine: POST /api/ingest?session=<id> (timeout 200ms)
            Hook-->>CC: exit 0 (~8ms)
            Engine->>Engine: IngestLock 取得 → 差分 parse & ScalarDB write (~30ms)
            Engine-->>UI: SSE event: session_updated / queue_changed
            UI->>UI: セッション一覧・詳細・メニューバー即時更新
        else エンジン休止中 / アプリ未起動（省メモリ既定時の通常経路）
            Hook->>Engine: detached spawn (bundled JRE + AppCDS ingest --session <id>)
            Hook-->>CC: exit 0 (~10ms)
            Engine->>Engine: IngestLock 取得 → 差分記録 → summary-cache.json 更新
            Engine-->>UI: Darwin Notification (dev.ccrec.ingest.completed)
            UI->>UI: JVM を起こさずにメニューバーのサマリキャッシュを更新
        end
    end
```

---

## 5. エンジン拡張設計（`engine/`）

既存の Java エンジン（`dev.ccrec.*`）のクラス・テストはすべて維持しつつ、macOS アプリから安全かつ低レイテンシに制御するための `daemon` モードと API を追加します。

### 5.1 新規コマンド `daemon` (`dev.ccrec.cli.Main`)

```text
java [JVM options] -cp ccrec-engine.jar:~/.ccrec/drivers/* dev.ccrec.cli.Main daemon --home ~/.ccrec
```

- **エフェメラルポート起動**: `127.0.0.1:0` でバインドし、ポート競合を完全に排除します。
- **ハンドシェイク出力**: 起動完了時に stdout へ 1 行の JSON のみを出力して flush します。
  ```json
  {"port":54321,"token":"<48-hex-chars>","pid":12345,"protocolVersion":1}
  ```
- **ランタイムディスカバリ**: `~/.ccrec/run/daemon.json`（`mode 0600`）に `{port, token, pid}` を書き出し、正常終了時（休止時含む）に削除します。`ccrec hook` はこのファイルの有無で稼働中エンジンへの通知と detached 実行を切り替えます。
- **孤児プロセス防止**: 親プロセス（`CCRec.app`）との stdin パイプを監視スレッドで購読し、親プロセスが終了して EOF を検知したら即座に `server.stop()` → `store.close()` → `daemon.json` 削除 → 終了します。
- **認証方式**:
  - ブラウザ向け Cookie 認証とは別に、`Authorization: Bearer <token>`（定数時間比較 `MessageDigest.isEqual`）を受理します。
  - `Host` ヘッダーの `127.0.0.1:<port>` 検証を継続します。
  - トークンは URL・ログ・コマンドライン引数（`ps` で参照可能）には一切出しません。
- **メニューバー用軽量キャッシュ (`~/.ccrec/run/summary-cache.json`)**:
  - `ingest` 完了時および `daemon` の書き込み時に、「今日の件数・トークン・推定金額」「最新セッション 5 件の要約」を小さな JSON ファイル（`mode 0600`）へ書き出します。
  - これにより、**省メモリモードでエンジンが休止中でも、メニューバーを開いたときに JVM を起動せずに最新サマリを表示**できます。

### 5.2 API 仕様（既存 API + ネイティブアプリ向け拡張）

既存の `UiServer` API（`/api/accounts`, `/api/sessions`, `/api/sessions/{id}`, `/api/sessions/{id}/records`, `/api/sessions/{id}/network`, `/api/sessions/{id}/export.md`, `/api/content/{hash}`, `/api/status`, `/api/sessions/delete`）をすべて流用し、以下を追加します。

| メソッド & パス | 用途 | 備考 |
|---|---|---|
| `GET /api/health` | 死活監視・ヒープ使用量・稼働時間 | アプリのヘルスチェック・再起動判断 |
| `GET /api/events` | **Server-Sent Events (SSE)** | `ingest_started`, `ingest_finished`, `session_updated`, `session_deleted`, `queue_changed`, `error` を配信 |
| `POST /api/ingest` | スプールキューの即時取り込み | `{ "sessionId": "..." }`（省略時は全未記録）。シングルスレッドのキューで直列化・デバウンス |
| `POST /api/import` | 既存トランスクリプトの取り込み | `{ "paths": ["..."] }`。進捗と結果を SSE または JSON で返却 |
| `POST /api/sessions/delete-by-age` | 保持期間による一括削除 | `{ "olderThanDays": 90, "before": "...", "accountId": "...", "dryRun": true }` |
| `POST /api/database/purge` | 範囲指定データベースパージ | `scope` (`older_than` / `date_range` / `all`)、`from`/`to`、`accountId` (`*` で全アカウント)、`projectPath`、`vacuum`、`dryRun` |
| `GET /api/config` / `PUT /api/config` | `~/.ccrec/config.json` の取得・原子更新 | `0600` 権限維持、バリデーション付き |
| `POST /api/maintenance/vacuum` | SQLite `VACUUM` 実行 | `IngestLock` 取得下で実行。SQLite 以外では `400` |
| `GET /api/network/summary` | 期間内のセッション横断外部通信集計 | 横断監査ビュー用（`account`, `days` 指定） |
| `GET /api/usage/by-skill` | スキル別トークン使用量・推定使用料集計 | `attributionSkill` 優先 + `Skill` ツール/スラッシュコマンド補完のハイブリッド（`account`, `days`, `inferred=1\|0`） |
| `GET /api/extensions` | 設置済みの Skill、コマンド、ルール、CLAUDE.md 系、サブエージェントと、その状態 | 要求のたびに Claude Code のフォルダから読み、メモリだけに置く。別のアカウントでは、この Mac の情報を返さない（`account`） |
| `GET /api/extensions/usage` | 上の各項目の使用の記録と、記録にだけある項目 | 期間内の全セッションを読むため、一覧とは分けて返す。アプリは最長 300 秒待つ（`account`, `days`） |
| `GET /api/extensions/detail` | 1 項目の詳細と本文 | 一覧にある項目の `id` だけを受け付け、パスは受け付けない |
| `POST /api/coach/analyze` | `prompt-coach` 定量分析 JSON 生成 | Native App 内の振り返り実行用（読み取り専用・認証情報マスク済み・前回履歴比較付き） |
| `POST /api/optimize/analyze` | 記録と Claude Code の設定を照合した、根拠と下書き付きの候補 | 読み取り専用・マスク済み。期間内の全セッションを読むため、アプリは最長 300 秒待つ。[返す内容](reference.ja.md#設定の最適化) |

### 5.3 JVM リソース最適化と稼働モード

- **JVM 起動オプション**:
  ```text
  -Xms24m -Xmx512m
  -XX:+UseSerialGC
  -XX:SharedArchiveFile=<Bundle>/Resources/engine/ccrec.jsa
  -Dorg.sqlite.lib.path=<Bundle>/Resources/engine/native
  -Djava.awt.headless=true
  ```
  - 512 MB は上限で、常に使う量ではありません。全セッションの集計では 1 セッション分の記録をまとめて読み込み、記録が数万件あるセッションもあるためです。
  - `SerialGC` により小ヒープでのスレッド数・RSS オーバーヘッドを最小化します。
  - `AppCDS` によりオンデマンド起動時間を **約 300〜500 ms** に短縮します。
  - `java.awt.headless=true` により JVM が Dock アイコンを出さないようにします。
- **稼働モード（設定で切替可能）**:
  - **省メモリモード（既定）**:
    - メインウィンドウが開いている間のみエンジンを稼働。
    - メインウィンドウを閉じて **10 分間**（設定変更可）UI 操作および ingest が無ければエンジンをグレースフル終了（エンジン RSS = 0 MB）。
    - 休止中のフックは `ccrec hook` が同梱 JRE + AppCDS で単発 detached ingest を行い、完了後に `summary-cache.json` 更新 + Darwin Notification 送信。
    - メインウィンドウを再度開くと 0.5 秒以内にエンジンが自動起動します。
  - **常駐モード（設定で選択）**:
    - メニューバー常駐中もエンジンを維持（RSS ~80–120 MB）。
    - フックからの取り込みが JVM 起動なし（~30 ms）で完了し、SSE でリアルタイムに反映されます。
- **クラッシュ自動復旧**: `EngineSupervisor`（Swift Actor）が予期せぬ終了を検知し、指数バックオフ（1s → 2s → 5s、3 回連続失敗でメニューバーにエラー通知）で自動再起動します。

---

## 6. ネイティブ Swift CLI（`ccrec`）設計

現行の `src/*.js`（Node.js ゼロ依存実装）を Swift の単一バイナリ `CCRec.app/Contents/Resources/bin/ccrec` へ移植します。

### 6.1 既存 CLI との完全互換性

`bin/ccrec.js` の全サブコマンド（`init`, `install-hooks`, `uninstall-hooks`, `doctor`, `whoami`, `hook`, `import`, `ingest`, `sessions`, `show`, `summary`, `usage`, `export`, `delete`, `ui`, `version`, `help`）を維持します。

- **`prompt-coach` スキル互換**: アプリの設定から `/usr/local/bin/ccrec`（または `~/.local/bin/ccrec`）へ symlink を設置でき、既存の `skills/prompt-coach` がそのまま動作します。
- **フックコマンド形式**:
  ```json
  { "type": "command", "command": "\"/Applications/CCRec.app/Contents/Resources/bin/ccrec\" hook", "timeout": 10 }
  ```
  現行 `install.js` の判定正規表現 `/ccrec(\.js)?"? hook$/` と互換があるため、既存の Node 版フックからの上書き移行・アンインストールが安全に行えます。
- **アプリ移動時の自己修復**: `CCRec.app` が移動された場合、次回起動時に `~/.claude/settings.json` 内のフックパスが古い場所を指していることを自動検出し、ワンクリックで更新します。

### 6.2 一時停止マーカー

既存の環境変数 `CCREC_DISABLE=1` に加え、`~/.ccrec/paused` ファイルが存在する場合は `ccrec hook` が即座に `exit 0` でスキップします。これにより、メニューバーからの「記録を一時停止 / 再開」が全 Claude Code セッションに即時反映されます。ファイルには停止を始めた時刻を書き、再開時にその区間を `~/.ccrec/pauses.log` に追記します。エンジンは停止中に書かれたトランスクリプトの行を記録しないので、停止後に続けたセッションから停止中のやりとりが入ることはありません。npm 版 `ccrec` のフックも同じファイルに従います。

---

## 7. macOS UI / UX 設計

### 7.1 プラットフォーム・デザインシステム

- **対応 OS**: macOS 14.0 (Sonoma) 以降（SwiftUI 5, `@Observable`, `NavigationSplitView`, `MenuBarExtra`, `Swift Charts`, `SMAppService`）
- **カラーシステム**: 既存 Web UI（`app.css`）の **Warm Charcoal & Paper + Terracotta Accent** を macOS セマンティックマテリアルと調和させて継承（Light / Dark 自動追従）。
  - Canvas: `#fbfaf8` / `#181715`
  - Surface: `#ffffff` / `#201f1c`
  - Accent（録画ランプ・プロンプト）: `#b4532a` / `#e08a5f`
  - Response（応答）: `#2f7d4f` / `#6fbf8c`
  - Error / Diff Removed: `#b3261e` / `#f08a80`
  - Command / Info: `#2f6f8f` / `#7fb6d3`
- **タイポグラフィ**: 本文はシステムフォント（`SF Pro` / `Hiragino Sans`）、コード・トークン数・時刻・ID は `SF Mono` + `.monospacedDigit()`。
- **多言語対応**: `Localizable.xcstrings` による **日本語 / English** 完全対応（システム言語追従＋アプリ内即時切替）。
- **アイコン**: 既存 `icon.svg` を macOS スクワークル仕様の `AppIcon` と、メニューバー用モノクロテンプレートアイコン（状態ドットのみカラー）へ展開。

### 7.2 メニューバーエクストラ (`MenuBarExtra`)

```text
┌──────────────────────────────────────────┐
│ ● 記録中 (Claude Code フック有効)   [⏸] │
├──────────────────────────────────────────┤
│ 今日          $4.28  ·  128K out  ·  6件 │
├──────────────────────────────────────────┤
│ 最近のセッション                          │
│  注文一覧のページングを直す        2分前  │
│  web-shop (main) · Opus 4.5             │
│  Webhook の再送処理を実装          1時間前│
│  api-server (feat/retry) · Sonnet 4.5   │
│  ... (最大 5 件)                         │
├──────────────────────────────────────────┤
│ ↻ 今すぐ取り込む            待機中: 0件   │
│ ↗ メインウィンドウを開く            ⌘0   │
│ ⚙ 設定…                             ⌘,   │
│ 終了                                ⌘Q   │
└──────────────────────────────────────────┘
```

- **状態インジケータ**: 通常（モノクロ）/ 取り込み中（オレンジ点滅）/ 一時停止（グレー斜線）/ 異常（赤バッジ＋ポップオーバー最上部に警告バナーと修復ボタン）。
- **省メモリ連携**: エンジン休止中は `summary-cache.json` と `spool/` のファイルメタデータのみを読み取り、JVM を起こさずに即時表示します。

### 7.3 メインウィンドウ構成 (`NavigationSplitView`)

```text
┌──────────────┬─────────────────────────────────────────────────────────┐
│ Sidebar      │ Toolbar: [検索 ⌘K] [期間 ▾] [プロジェクト ▾] [更新]     │
│              ├─────────────────────────────────────────────────────────┤
│ ナビゲーション│                                                         │
│ ▸ セッション  │  メインコンテンツエリア                                  │
│ ▸ 使用量     │  - セッション: 一覧テーブル ⇄ 詳細（5 タブ）             │
│ ▸ 外部通信   │  - 使用量: Swift Charts + モデル別/プロジェクト別表      │
│ ▸ 振り返り   │  - 外部通信: セッション横断の送信先監査ビュー             │
│ ▸ DB パージ  │  - 振り返り: prompt-coach レポート & 推移               │
│ ▸ 状態・診断  │  - DB パージ: 範囲指定と Dry-Run                        │
│ ▸ 拡張機能   │  - 状態・診断: Doctor チェック + キュー + ライブログ      │
│ ▸ 設定の最適化│  - 拡張機能: 一覧テーブル ⇄ 詳細                        │
│              │  - 設定の最適化: setup-optimizer レポート & 下書き       │
│ ──────────── │                                                         │
│ アカウント ▾  │                                                         │
│ [alice@...]  │                                                         │
└──────────────┴─────────────────────────────────────────────────────────┘
```

#### ① セッション一覧 & 詳細
- **一覧**: 期間（7 / 30 / 90日 / すべて）、プロジェクト、モデル、タイトル検索で即時フィルタ。上部に集計サマリバー。複数選択削除（最大 50 件、確認ダイアログ付き）とコンテキストメニュー（Markdown 書き出し、セッション ID コピー、Finder でプロジェクトを開く、削除）。
- **詳細**: ヘッダ（タイトル・プロジェクト・ブランチ・時刻・KPI ピル・Markdown 書き出し・削除）＋ 5 タブ：
  1. **やりとり**: 並び順（新/古）、種別フィルタチップ（件数付き）、エージェント絞り込み、会話内検索 (`Cmd+F`)、遅延ページング仮想スクロール。左ボーダー色分け、Markdown 整形（コードブロックハイライト＋コピー）と原文切替、長文の遅延取得 (`/api/content/{hash}`)、`Edit`/`Write` ネイティブ Diff、`Bash`/MCP 出力ビューア、外部通信バッジ (`↗ host`)。
  2. **外部通信**: 送信先テーブル、経路フィルタ（Web / シェル / MCP）、送信先絞り込み、入出力インスペクタ。
  3. **使用量**: モデル別トークン内訳テーブル（入力・出力・thinking・キャッシュ読込/書込・Web・推定金額）。
  4. **ツール**: ツール別呼び出し回数・エラー数・エラー率バー。
  5. **付帯情報**: `SessionSummary` 全項目、PR リンクはブラウザで開く。

#### ② 使用量ダッシュボード
- **Swift Charts** による日別・モデル別積み上げ棒グラフ（ホバーツールチップ付き）。
- 期間（7 / 30 / 90日）× 指標（出力トークン / 入力トークン / 推定金額 / API 応答数）切替。
- モデル別・プロジェクト別集計テーブル。
- **スキル別セクション**: `attributionSkill` 優先＋`Skill` ツール/スラッシュコマンドからのターン単位推定補完（ハイブリッド／厳密のみ切替可）によるスキル別横棒グラフとトークン・推定 USD 使用料の内訳テーブル。

#### ③ 外部通信（横断監査ビュー）
- 期間内の全セッションを横断して、外部ホスト・MCP サーバーごとの呼び出し回数・送受信量・エラーを集計表示。該当セッションへ即座にドリルダウン可能。

#### ④ プロンプト振り返り (`prompt-coach` 連携・アプリ内実行)
- **アプリ内直接実行**: 対象（全セッション / 特定セッション）と期間（前回のレビュー以降 / 7日 / 30日 / 全体）を選び、エンジン API (`POST /api/coach/analyze`) の集計結果とキーチェーンの Anthropic API キーを使ってアプリ内から直接レポートを生成。レポート (`reports/prompt-review-*.md`) と履歴 (`runs/*.json`) を既存 `prompt-coach` スキルと 100% 互換の形式で `0600` 保存します。
- セッション詳細画面の「振り返る」ボタンからも該当セッションを対象に即座に開始可能。
- 過去レポートのネイティブ Markdown 閲覧、`runs/*.json` からの指摘頻度推移チャート表示、および Claude Code CLI 用 `/ccrec:prompt-coach` コマンドのコピー機能を備えます。

#### ⑤ データベース パージ（範囲指定削除）
- 期間（N 日より前 / 開始日〜終了日の日付範囲 / すべての期間）、アカウント（全アカウントまたは個別）、プロジェクトで柔軟に範囲を指定可能。
- Dry-Run プレビューで該当セッション一覧を確認してからパージ実行し、SQLite の場合は完了後に自動で `VACUUM` を実行してディスク容量を解放します。

#### ⑥ 状態と診断（Doctor 画面）
- `ccrec doctor` と同等のリアルタイム診断チェックリスト＋ワンクリック修復アクション（フック導入、今すぐ取り込む、壊れたキューを Finder で開く、CLI symlink 設置）。
- 保持中セッションキュー一覧と、末尾 60 行の取り込みログ。

#### ⑦ 拡張機能
- Claude Code の Skill、コマンド、ルール、CLAUDE.md 系、サブエージェントを、「設置」「有効」「使用」の 3 つの状態に分けて一覧表示。検索、絞り込み、列での並べ替えに対応。
- 「見直し候補」（有効なのに使用の記録がない項目）、「使用あり」、「すべて」を切り替える。最初は見直し候補を表示し、状態の列の代わりに説明文を出す。
- 項目はプラグイン、個人の設定、プロジェクトごとにまとめて折りたたむ。プラグインは丸ごと有効・無効を決めるものなので、1 つも使用の記録がないものを先頭に並べる。
- 一覧を先に表示し、使用の記録は集計が終わりしだい加える。詳細には、本文、状態の理由、使用の記録、使われたセッションを表示し、クリックでそのセッションを開く。[状態の意味](reference.ja.md#claude-code-の拡張機能)。

- 変更はすべて、対象、適用範囲、コマンドか設定の差分を示す確認画面を通す。プラグインは `claude plugin … --json` だけで操作し、プロジェクトのものはそのプロジェクトのフォルダで実行する。`-y` は付けない。
- 設定ファイルは該当する値だけを文字列として置き換え、順序と書式を保つ。控えを取り、リンクと権限を保ち、JSON として読めないときや、確認後に変わっていたときは書き込まない。自動更新は、`extraKnownMarketplaces` に宣言があればそこ、なければ `known_marketplaces.json` に書く。
- 個人とプロジェクトの Skill、コマンド、サブエージェント、ルールは、作成、編集、コピー、移動、ゴミ箱への削除ができる。扱うのは Claude Code が読む場所のファイルだけ。
- 作成は、`/api/optimize/analyze` の候補か、利用者の依頼（`about`）から始める。モデルの回答は下書きとして編集画面に開き、保存は利用者が行う。
- パッケージは、プラグイン 1 つ以上を持つ配布元のフォルダと ZIP。認証情報らしい行、ホームのパス、メールアドレスを示し、確認するまで作成しない。

#### ⑧ 設定の最適化
- 対象（全体 / プロジェクト / セッション）、期間、種類を選んで実行。実行方法、API キー、モデルはプロンプト振り返りと共通。レポートと実行の記録は `setup-optimizer` スキルと同じファイル（`0600`）なので、互いの続きから実行できる。
- Markdown のプレビューと原文表示、コピー、レポートの削除に対応。Skill、コマンド、サブエージェント、ルールの下書きは「拡張機能」と同じ編集画面で開き、ほかの下書きは確認のうえでファイルに保存する。パスはモデルが書いたものなので、保存先は Claude Code の設定ファイルに限り、既にあるファイルは上書きしない。

### 7.4 設定ウィンドウ (`Settings` / `Cmd+,`)

| タブ | 設定項目 |
|---|---|
| **一般** | ログイン時自動起動 (`SMAppService.mainApp`)、メニューバー常駐、Dock アイコン表示、**エンジン稼働モード（省メモリ［既定］ / 常駐、アイドル休止時間）**、言語（システム / 日本語 / English）、外観、Touch ID ロック、`ccrec` CLI の PATH インストール/解除 |
| **API キー** | 振り返り実行方式（自動［API キー優先、未設定時は `claude -p`］ / Anthropic API のみ / `claude -p`）、Anthropic API キーの登録・マスク表示・削除（macOS キーチェーン暗号化保存、`ThisDeviceOnly`）、接続テスト（`GET /v1/models`）、分析モデル選択、`claude` CLI パス設定・`--model` 指定トグル |
| **記録** | `recordThinking`、`redact`、`exclude`（`context/hook_success` 等のプリセット＋自由追加）、`localMcpServers`、プロジェクト別 `.ccrec-ignore` 管理 |
| **フック** | `~/.claude/settings.json` へのフック導入・解除、差分プレビュー、バックアップ復元、プロジェクト別フック管理 |
| **データベース** | `database.properties` 概要（パスワードマスク表示）、SQLite ファイルサイズ表示＋**VACUUM 実行**、`~/.ccrec/drivers/` を Finder で開く、PostgreSQL 等への切替テンプレート＋接続テスト |
| **データ管理** | `~/.claude/projects/` 既存トランスクリプトの一括インポート、期間指定一括削除（Dry-Run プレビュー付き） |

### 7.5 初回オンボーディング（3 ステップ）

1. **環境確認 & 初期化**: `~/.ccrec` の自動初期化（権限 `0700`）、既存データがあればそのまま検出・引き継ぎ。
2. **フック設定**: `~/.claude/settings.json` の変更差分をプレビュー表示し、ワンクリックで導入（既存 Node 版フックからの移行にも対応）。
3. **過去データ取り込み & CLI**: `~/.claude/projects/` の未取り込み件数を提示して一括インポート、必要に応じて `ccrec` CLI を PATH へ設置。

### 7.6 キーボードショートカット

| ショートカット | 動作 |
|---|---|
| `⌘0` | メインウィンドウを開く、または手前に出す |
| `⌘K` | セッション検索へフォーカス |
| `⌘F` | セッション詳細内のテキスト検索 |
| `⌘1` – `⌘8` | サイドバー切替（セッション / 使用量 / 外部通信 / 振り返り / DB パージ / 状態・診断 / 拡張機能 / 設定の最適化） |
| `⌘R` | 再読み込み / キュー確認 |
| `⇧⌘E` | 選択中セッションを Markdown 書き出し |
| `⌘⌫` | 選択中セッションを削除（確認付き） |
| `⌘,` | 設定ウィンドウを開く |
| `Space` | 選択中のツール行を展開 / 折りたたみ |

---

## 8. プロジェクト・モジュール構成（Swift 6）

リポジトリ直下に `macos/` を追加するモノレポ構成とします。

```text
claude-code-recorder/
├── engine/                       # 既存 Java エンジン（daemon モード + API 拡張）
├── src/                          # 既存 Node.js CLI（Linux / npm 利用者向けに維持）
├── skills/prompt-coach/          # 既存 Claude Code スキル
├── skills/setup-optimizer/       # 「設定の最適化」画面と対になる Claude Code スキル
└── macos/                        # macOS ネイティブアプリプロジェクト
    ├── Package.swift             # SwiftPM (Swift 6 Strict Concurrency)
    ├── project.yml               # XcodeGen (CCRec.app バンドル生成)
    ├── Scripts/
    │   ├── build-runtime.sh      # jlink カスタム JRE + AppCDS + sqlite-jdbc 外出し (arm64 / x86_64)
    │   ├── sign-and-notarize.sh  # ボトムアップ署名 & notarytool 公証
    │   └── create-dmg.sh         # DMG 作成 & Sparkle Appcast 更新
    ├── Sources/
    │   ├── CCRecCore/            # 共有コア（UI・CLI 双方から利用）
    │   │   ├── Paths.swift
    │   │   ├── Identity.swift
    │   │   ├── HookInstaller.swift
    │   │   ├── SpoolQueue.swift
    │   │   ├── EngineClient.swift     # Actor: HTTP/JSON + SSE クライアント
    │   │   ├── SummaryCache.swift     # 省メモリ休止時のメニューバーキャッシュ
    │   │   ├── Models/
    │   │   └── PromptCoachStore.swift
    │   ├── CCRecCLI/             # 実行可能ターゲット: ccrec
    │   │   ├── main.swift
    │   │   ├── HookCommand.swift
    │   │   └── DoctorCommand.swift
    │   └── CCRecApp/             # 実行可能ターゲット: CCRec.app
    │       ├── CCRecApp.swift
    │       ├── Engine/
    │       │   └── EngineSupervisor.swift # Actor: 起動・省メモリ休止・監視・再起動
    │       ├── State/
    │       │   └── AppStore.swift
    │       ├── Views/
    │       │   ├── MenuBar/
    │       │   ├── Sessions/
    │       │   ├── Usage/
    │       │   ├── Audit/
    │       │   ├── PromptCoach/
    │       │   ├── Status/
    │       │   ├── Settings/
    │       │   └── Onboarding/
    │       └── Resources/
    │           ├── Assets.xcassets
    │           └── Localizable.xcstrings
    └── Tests/
        ├── CCRecCoreTests/
        └── CCRecCLITests/
```

---

## 9. セキュリティ・プライバシー・権限設計

### 9.1 Hardened Runtime と Entitlements

`~/.claude/`・`~/.ccrec/`・プロジェクト配下の `.ccrec-ignore`・同梱 JRE へのアクセスが必要なため、App Sandbox は無効とし、Hardened Runtime + Developer ID 署名 + Apple 公証を適用します。

- **`CCRec.app` (`CCRec`) / `ccrec` (Swift バイナリ)**:
  - Hardened Runtime 有効、JIT 系 Entitlements は **付与しない**。
- **同梱 JRE (`runtime/bin/java` および関連ライブラリ)**:
  - `com.apple.security.cs.allow-jit = true`
  - `com.apple.security.cs.allow-unsigned-executable-memory = true`
  - `com.apple.security.cs.disable-library-validation = true`（`~/.ccrec/drivers/` の外部 JDBC ドライバー読み込み対応）

### 9.2 データ保護と攻撃面の最小化

1. **ブラウザ攻撃面の排除**: 現行 Web UI の CSRF / XSS / DNS Rebinding / URL トークン漏洩リスクがネイティブアプリ化により構造的に解消されます。
2. **ローカル通信保護**: `127.0.0.1` エフェメラルポート + `Authorization: Bearer <256-bit token>`。`~/.ccrec/run/daemon.json` は `0600`。将来の Unix Domain Socket (`~/.ccrec/run/engine.sock`, `0600`) 移行に備え、Swift 側は `EngineTransport` プロトコルで抽象化します。
3. **ファイル権限**: `~/.ccrec` は `0700`、設定・DB・スプール・キャッシュ・レポートは `0600` を徹底。
4. **任意の生体認証ロック**: `LAContext`（Touch ID / Apple Watch / macOS パスワード）による閲覧ロックを設定オプションとして提供。
5. **外部送信ゼロ**: テレメトリは一切送信しません（Sparkle 自動更新チェックのみオプトアウト可能）。

---

## 10. ビルド・パッケージング・署名・配布

### 10.1 最小 JRE 構築と `sqlite-jdbc` 外出し（公証要件）

`ccrec-engine.jar` 内の `sqlite-jdbc` には未署名の `libsqlitejdbc.dylib` が内包されており、そのままでは Apple Notarization が JAR 内部の Mach-O を検出して失敗します。`macos/Scripts/build-runtime.sh` で以下を自動化します。

1. **カスタム JRE 生成**: `jdeps --multi-release 17 --print-module-deps` で必要モジュールを特定し、`jlink --strip-debug --no-man-pages --no-header-files --compress=zip-6` で対象アーキテクチャごとの最小 JRE（~45 MB）を生成。
2. **ネイティブライブラリ外出し**: `ccrec-engine.jar` から対象アーキテクチャ（`arm64` / `x86_64`）用の `libsqlitejdbc.dylib` を `Resources/engine/native/` へ抽出し、JAR 内の全ネイティブバイナリを削除。実行時は `-Dorg.sqlite.lib.path=...` を指定。
3. **AppCDS 生成**: ビルド時に対象アーキテクチャ上で `java -Xshare:dump` を実行し `ccrec.jsa` をバンドル。
4. **ボトムアップ署名**: `codesign --deep` は使わず、内側から順にタイムスタンプ付き Developer ID 署名を適用：
   1. `Resources/engine/native/*.dylib`
   2. `Resources/runtime/lib/**/*.dylib` および `runtime/lib/jspawnhelper`
   3. `Resources/runtime/bin/java`（JRE 用 Entitlements 付き）
   4. `Frameworks/Sparkle.framework`（内部 XPC / Updater 含む）
   5. `Resources/bin/ccrec`
   6. `CCRec.app` 本体
5. **公証 & ステープル**: `xcrun notarytool submit --wait` → `xcrun stapler staple CCRec.app` → DMG 作成・公証・ステープル。

### 10.2 `arm64` / `x86_64` 同時ビルドと配布チャネル

Universal バイナリに両アーキテクチャの JRE を同梱するとアプリサイズが倍増するため、アーキテクチャ別パッケージとして同時ビルド・同時配布します。

- **成果物**:
  - `CCRec-<version>-arm64.dmg` / `CCRec-<version>-arm64.zip`（Apple Silicon）
  - `CCRec-<version>-x86_64.dmg` / `CCRec-<version>-x86_64.zip`（Intel）
- **CI ビルド（`.github/workflows/release.yml` 拡張）**:
  - 既存の `npm pack` リリースジョブにマトリクス（`arm64` / `x86_64`）の macOS ビルド・署名・公証ジョブを追加し、同一 GitHub Release に添付。
  - Intel 用ランナー（または Apple Silicon 上での `x86_64` クロスコンパイル + x64 JMODs `jlink` + Rosetta 2 上での AppCDS 生成）で両アーキテクチャを自動ビルド。
- **Homebrew Cask**: `on_arm` / `on_intel` ブロックで適切なアーキテクチャを自動インストール（`brew install --cask wfukatsu/tap/ccrec`）。
- **Sparkle 2 自動更新**: `appcast.xml`（アーキテクチャ別エンクロージャ＋EdDSA 署名）を GitHub Releases と連携して配信。

---

## 11. 段階的実装ロードマップ

```mermaid
flowchart LR
    P1["Phase 1: 基盤 & MVP<br/>・engine daemon モード<br/>・Swift CLI (ccrec)<br/>・セッション一覧/詳細<br/>・メニューバー & 省メモリ休止"]
    P2["Phase 2: 機能パリティ<br/>・外部通信タブ<br/>・使用量 (Swift Charts)<br/>・状態/診断 (Doctor)<br/>・Markdown 出力 & 削除<br/>・設定画面"]
    P3["Phase 3: ネイティブ付加価値<br/>・オンボーディング<br/>・SSE リアルタイム更新<br/>・prompt-coach 統合<br/>・横断外部通信監査<br/>・会話内検索 / Diff 強化<br/>・Touch ID ロック"]
    P4["Phase 4: 配布 & 運用<br/>・jlink + AppCDS 最適化<br/>・arm64 / x86_64 同時ビルド<br/>・署名 & Apple 公証<br/>・DMG / Homebrew Cask<br/>・Sparkle 自動更新"]
    P1 --> P2 --> P3 --> P4
```

### 各フェーズの完了基準

- **Phase 1（基盤 & MVP）**:
  - `engine/` に `daemon` コマンド・Bearer 認証・`POST /api/ingest`・`summary-cache.json` 書き出しを追加し、Java テストが全件通過する。
  - `CCRecCore` + `CCRecCLI` が既存 Node CLI のテスト相当（フック・ignore・paused・doctor・identity）を通過する。
  - `CCRec.app` が同梱 JRE でエンジンをオンデマンド起動・アイドル休止でき、セッション一覧・会話詳細とメニューバーが動作する。
- **Phase 2（現行 Web UI との完全パリティ）**:
  - 使用量グラフ（Swift Charts）、外部通信タブ、ツール/付帯情報タブ、状態・診断画面、Markdown 書き出し、単一/一括削除、5 タブ設定ウィンドウ（省メモリ/常駐切替含む）、日本語/英語切替が動作する。
- **Phase 3（macOS ネイティブ体験）**:
  - SSE リアルタイム更新、初回オンボーディング、`prompt-coach` レポート＆推移チャート、横断外部通信監査、`Edit`/`Write` ネイティブ Diff、会話内検索、異常時のシステム通知、Touch ID ロック。
- **Phase 4（配布・リリース自動化）**:
  - `arm64` / `x86_64` 両アーキテクチャの `build-runtime.sh`、Developer ID 署名・Apple 公証、`release.yml` 統合、Homebrew Cask・Sparkle 自動更新がエンドツーエンドで検証済み。
