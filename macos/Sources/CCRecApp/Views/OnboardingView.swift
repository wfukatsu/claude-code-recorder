import CCRecCore
import SwiftUI

/// Three-step first-run onboarding sheet:
/// 1. Initialize `~/.ccrec` and check environment
/// 2. Preview & install Claude Code hooks
/// 3. Optionally import existing transcripts and install `ccrec` CLI symlink
struct OnboardingView: View {
    @Bindable var store: AppStore
    @State private var step = 1
    @State private var isImporting = false
    @State private var importResult: ImportResponse?

    var body: some View {
        let l = store.l
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(systemName: "record.circle.fill")
                    .font(.title)
                    .foregroundStyle(CCRecTheme.accent)
                VStack(alignment: .leading) {
                    Text("CCRec for macOS")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text(l.t("ステップ \(step) / 3", "Step \(step) of 3"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            switch step {
            case 1:
                VStack(alignment: .leading, spacing: 12) {
                    Text(l.t("1. 環境の確認と初期化", "1. Environment & Initialization"))
                        .font(.headline)
                    Text(l.t(
                        "CCRec は Claude Code のやりとりをローカルデータベース（~/.ccrec、所有者限定権限 0700）に自動記録します。既定では省メモリモードで動作し、ウィンドウを閉じている間はエンジンを休止します。",
                        "CCRec records Claude Code exchanges locally in ~/.ccrec (owner-only 0700). By default it runs in Low-Memory mode and sleeps the engine while the main window is closed."
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            statusRow(l.t("データディレクトリ", "Data Directory"), ok: true, detail: store.paths.home.path)
                            statusRow(
                                l.t("エンジンランタイム", "Engine Runtime"),
                                ok: EngineLocator.resolve() != nil,
                                detail: EngineLocator.resolve() != nil ? l.t("利用可能", "Ready") : l.t("Java 17+ / JAR が必要", "Java 17+ / JAR missing")
                            )
                            statusRow(
                                l.t("検出した既存トランスクリプト", "Existing Transcripts"),
                                ok: true,
                                detail: "\(store.discoveredTranscriptCount)"
                            )
                        }
                        .padding(6)
                    }
                }

            case 2:
                VStack(alignment: .leading, spacing: 12) {
                    Text(l.t("2. Claude Code フックの設定", "2. Enable Claude Code Hooks"))
                        .font(.headline)
                    Text(l.t(
                        "~/.claude/settings.json に 4 つの記録フックを追加します。既存の設定は保持され、初回変更前に .ccrec-bak へバックアップされます。",
                        "Adds 4 recording hooks to ~/.claude/settings.json without altering other settings, creating a .ccrec-bak backup first."
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                    GroupBox(l.t("追加するフックコマンド", "Hook Command")) {
                        Text(HookInstaller.defaultHookCommand(cliExecutable: store.resolveCLIExecutableURL()))
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }

                    HStack {
                        if store.hooksInstalled {
                            Label(l.t("フックは有効です", "Hooks are installed"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(CCRecTheme.good)
                        } else {
                            Button(l.t("フックを自動設定する", "Install Hooks Now")) {
                                store.installHooks()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }

            default:
                VStack(alignment: .leading, spacing: 12) {
                    Text(l.t("3. 過去データの取り込みと CLI", "3. Import History & CLI"))
                        .font(.headline)

                    GroupBox(l.t("過去のやりとり", "Existing Transcripts")) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(l.t("~/.claude/projects/ に \(store.discoveredTranscriptCount) 件見つかりました", "Found \(store.discoveredTranscriptCount) transcript(s) in ~/.claude/projects/"))
                                if let res = importResult {
                                    Text(l.t("\(res.imported) 件取り込み完了", "Imported \(res.imported) session(s)"))
                                        .font(.caption)
                                        .foregroundStyle(CCRecTheme.good)
                                }
                            }
                            Spacer()
                            Button(isImporting ? l.t("取り込み中…", "Importing…") : l.t("一括インポート", "Import All")) {
                                isImporting = true
                                Task {
                                    importResult = await store.importPaths([SystemTools.claudeProjectsDirectory(paths: store.paths).path])
                                    isImporting = false
                                }
                            }
                            .disabled(isImporting || store.discoveredTranscriptCount == 0)
                        }
                        .padding(6)
                    }

                    GroupBox(l.t("CLI (ccrec) — prompt-coach スキル連携用", "CLI (ccrec) — for prompt-coach skill")) {
                        HStack {
                            Text(store.cliInstallStatus.isInstalled
                                 ? l.t("設置済み: \(store.cliInstallStatus.installedPath?.path ?? "")", "Installed at \(store.cliInstallStatus.installedPath?.path ?? "")")
                                 : l.t("~/.local/bin/ccrec へシンボリックリンクを設置できます", "Install symlink to ~/.local/bin/ccrec"))
                                .font(.caption)
                            Spacer()
                            if !store.cliInstallStatus.isInstalled {
                                Button(l.t("CLI を設置", "Install CLI")) {
                                    store.installCLISymlink()
                                }
                            }
                        }
                        .padding(6)
                    }
                }
            }

            Spacer()
            Divider()

            HStack {
                if step > 1 {
                    Button(l.t("戻る", "Back")) { step -= 1 }
                } else {
                    Button(l.t("あとで設定する", "Skip")) {
                        store.hasCompletedOnboarding = true
                        store.showOnboarding = false
                    }
                }
                Spacer()
                if step < 3 {
                    Button(l.t("次へ", "Continue")) {
                        if step == 1 { _ = try? store.paths.ensureHome() }
                        step += 1
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(l.t("はじめる", "Get Started")) {
                        store.hasCompletedOnboarding = true
                        store.showOnboarding = false
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(22)
        .frame(width: 540, height: 420)
    }

    private func statusRow(_ title: String, ok: Bool, detail: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? CCRecTheme.good : CCRecTheme.accent)
            Text(title).fontWeight(.medium)
            Spacer()
            Text(detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
        }
    }
}
