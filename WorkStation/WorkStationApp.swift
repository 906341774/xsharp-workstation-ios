import SwiftUI

@main
@MainActor
struct WorkStationApp: App {
    @StateObject private var model = StationModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            StationTabs()
                .environmentObject(model)
                .onChange(of: phase) { phase in
                    if phase == .background { model.cancel() }
                }
        }
    }
}

private enum StationTab { case accounts, archive, settings }

private struct StationTabs: View {
    @EnvironmentObject private var model: StationModel
    @State private var tab = StationTab.accounts
    @State private var showingPairing = false

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                AccountsView(showingPairing: $showingPairing) { tab = .settings }
            }
            .tabItem { Label("账号", systemImage: "person.2") }
            .tag(StationTab.accounts)

            NavigationStack {
                ArchiveView { tab = model.snapshot.confirmed ? .settings : .accounts }
            }
            .id(model.paired)
            .tabItem { Label("存档", systemImage: "archivebox") }
            .tag(StationTab.archive)

            NavigationStack {
                SettingsView {
                    tab = .accounts
                    if !model.paired { showingPairing = true }
                }
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
            .tag(StationTab.settings)
        }
        .sheet(isPresented: $showingPairing) { PairingView() }
        .sheet(item: $model.media) { MediaView(item: $0) }
        .alert("工作站", isPresented: Binding(
            get: { model.alert != nil },
            set: { if !$0 { model.alert = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(model.alert ?? "")
        }
    }
}

struct AccountMark: View {
    let hex: String

    var body: some View {
        let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
        Circle()
            .fill(Color(red: Double(rgb >> 16) / 255,
                        green: Double((rgb >> 8) & 255) / 255,
                        blue: Double(rgb & 255) / 255))
            .frame(width: 14, height: 14)
            .overlay(Circle().stroke(.primary.opacity(0.25), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

private struct AccountsView: View {
    @EnvironmentObject private var model: StationModel
    @Binding var showingPairing: Bool
    let chooseChats: () -> Void
    @State private var browser: Account?

    var body: some View {
        List {
            Section {
                if model.snapshot.confirmed {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        let online = model.snapshot.online(at: Int64(context.date.timeIntervalSince1970 * 1000))
                        Label(online ? "桌面在线" : "桌面离线",
                              systemImage: online ? "desktopcomputer" : "wifi.slash")
                            .font(.headline)
                    }
                }
                if let last = model.snapshot.lastSync {
                    LabeledContent("上次同步", value: last.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline)
                }
                HStack {
                    if model.busy { ProgressView() }
                    Text(model.status).foregroundStyle(.secondary)
                }
                if !model.ready {
                    Button("重试", action: model.load)
                } else if model.busy {
                    Button("停止", role: .cancel, action: model.cancel)
                } else if model.paired {
                    Button(action: model.sync) {
                        Label("立即同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                } else {
                    Button { showingPairing = true } label: {
                        Label("配对桌面", systemImage: "link")
                    }
                }
            } header: {
                Text("桌面同步")
            } footer: {
                Text("仅在前台手动同步。桌面离线时仍可查看本机存档。")
            }

            if model.ready && model.snapshot.confirmed {
                Section {
                    if model.snapshot.accounts.isEmpty {
                        Text("桌面尚未提供账号").foregroundStyle(.secondary)
                    }
                    ForEach(model.snapshot.accounts) { account in
                        Button { browser = account } label: {
                            HStack(spacing: 12) {
                                AccountMark(hex: account.color)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(account.name).font(.headline)
                                    Text("\(account.conversations.count) 个会话")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "safari").foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("在独立网页分区打开 X")
                    }
                    .disabled(model.busy)
                } header: {
                    Text("我的账号")
                } footer: {
                    if #available(iOS 17, *) {
                        Text("各账号的 X 网页登录状态独立保存在本机。")
                    } else {
                        Text("各账号使用独立的临时网页分区，应用进程结束后需重新登录。")
                    }
                }
                Button("选择同步会话（已选 \(model.snapshot.selected.count)）", action: chooseChats)
            }
        }
        .navigationTitle("工作站")
        .fullScreenCover(item: $browser) { account in
            if let id = model.snapshot.profiles[account.id] {
                AccountBrowser(account: account, store: model.dataStore(for: id))
            }
        }
    }
}
