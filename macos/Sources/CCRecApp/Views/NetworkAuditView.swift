import CCRecCore
import SwiftUI

/// Cross-session outbound destination audit across recent sessions.
struct NetworkAuditView: View {
    @Bindable var store: AppStore
    @State private var filterText = ""
    @State private var activeCategories: Set<String> = ["web", "shell", "mcp"]

    private var filteredHosts: [CrossSessionHostRow] {
        guard let hosts = store.crossSessionNetwork?.hosts else { return [] }
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hosts.filter { row in
            if !activeCategories.contains(row.category) { return false }
            if !q.isEmpty && !row.host.lowercased().contains(q) { return false }
            return true
        }
    }

    var body: some View {
        let l = store.l
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.t("外部通信（横断監査）", "External Network Audit"))
                            .font(.title2)
                            .fontWeight(.semibold)
                        Text(l.t(
                            "指定期間のセッションを横断し、この端末と Claude 以外へ届いたツール呼び出しを送信先ごとに集計します。",
                            "Aggregates outbound tool calls across sessions by destination host or MCP server."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(l.t("期間", "Period"), selection: $store.crossNetworkDays) {
                        Text(l.t("直近 7 日", "7 days")).tag(7)
                        Text(l.t("直近 30 日", "30 days")).tag(30)
                        Text(l.t("直近 90 日", "90 days")).tag(90)
                        Text(l.t("すべて", "All")).tag(0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                    .onChange(of: store.crossNetworkDays) { _, _ in
                        Task { await store.loadCrossSessionNetwork() }
                    }
                }

                HStack(spacing: 10) {
                    ForEach(["web", "shell", "mcp"], id: \.self) { cat in
                        let isOn = activeCategories.contains(cat)
                        Button {
                            if isOn { activeCategories.remove(cat) }
                            else { activeCategories.insert(cat) }
                        } label: {
                            let label = cat == "web" ? "Web" : cat == "shell" ? l.t("シェル", "Shell") : "MCP"
                            let count = store.crossSessionNetwork?.categories[cat] ?? 0
                            Text("\(label) (\(count))")
                                .font(.caption)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(isOn ? CCRecTheme.info.opacity(0.18) : CCRecTheme.codeBg, in: Capsule())
                                .foregroundStyle(isOn ? CCRecTheme.info : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    TextField(l.t("ホスト名で絞り込み", "Filter host"), text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }

                if store.isLoadingCrossNetwork && store.crossSessionNetwork == nil {
                    ProgressView(l.t("集計中…", "Scanning sessions…"))
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if filteredHosts.isEmpty {
                    ContentUnavailableView(
                        l.t("該当する外部通信はありません", "No outbound destinations found"),
                        systemImage: "network.slash"
                    )
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    if let net = store.crossSessionNetwork {
                        HStack(spacing: 16) {
                            Label(l.t("走査セッション: \(net.sessionsScanned)", "Sessions scanned: \(net.sessionsScanned)"), systemImage: "doc.text.magnifyingglass")
                            Label(l.t("外部呼び出し合計: \(net.calls)", "Total outbound calls: \(net.calls)"), systemImage: "arrow.up.right")
                            Label(l.t("送信先数: \(filteredHosts.count)", "Destinations: \(filteredHosts.count)"), systemImage: "globe")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    GroupBox(l.t("送信先別サマリ（セッションをクリックして詳細へ）", "By Destination")) {
                        VStack(spacing: 0) {
                            ForEach(filteredHosts) { row in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(row.host)
                                            .font(.system(.body, design: .monospaced))
                                            .fontWeight(.medium)
                                        Text(row.category.uppercased())
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(CCRecTheme.info.opacity(0.15), in: Capsule())
                                            .foregroundStyle(CCRecTheme.info)
                                        Spacer()
                                        Text(l.t("\(row.sessionCount) セッション", "\(row.sessionCount) sess"))
                                        Text("·").foregroundStyle(.secondary)
                                        Text("\(row.calls) calls")
                                        Text("·").foregroundStyle(.secondary)
                                        Text("↑ \(Formatters.bytes(row.sentBytes))")
                                        Text("↓ \(Formatters.bytes(row.receivedBytes))")
                                        if row.errors > 0 {
                                            Text("\(row.errors) err").foregroundStyle(CCRecTheme.bad)
                                        }
                                    }
                                    .font(.system(.caption, design: .monospaced))
                                    .monospacedDigit()

                                    if !row.sessionIds.isEmpty {
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 6) {
                                                ForEach(row.sessionIds.prefix(6), id: \.self) { sid in
                                                    Button {
                                                        store.selectedSection = .sessions
                                                        store.detailTab = .network
                                                        store.selectedNetworkHost = row.host
                                                        store.selectSession(sid)
                                                    } label: {
                                                        Text(String(sid.prefix(8)))
                                                            .font(.system(.caption2, design: .monospaced))
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 2)
                                                            .background(CCRecTheme.codeBg, in: RoundedRectangle(cornerRadius: 4))
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, 6)
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(CCRecTheme.canvas)
        .task {
            await store.loadCrossSessionNetwork()
        }
    }
}
