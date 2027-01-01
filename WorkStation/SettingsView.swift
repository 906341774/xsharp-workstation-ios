import SwiftUI

struct PairingView: View {
    @EnvironmentObject private var model: StationModel
    @Environment(\.dismiss) private var dismiss
    @State private var channel = Channel.lan
    @State private var address = ""
    @State private var code = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("同步通道", selection: $channel) {
                        ForEach(Channel.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("HTTPS 目录地址", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .privacySensitive()
                } header: {
                    Text("桌面提供的专用目录")
                } footer: {
                    Text("使用受信任的 HTTPS 地址，不含用户名、密码、查询参数或片段。局域网模式需要本地网络权限。")
                }
                Section {
                    SecureField("一次性配对码", text: $code)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.characters)
                        .textContentType(.oneTimeCode)
                        .autocorrectionDisabled()
                } footer: {
                    Text("输入桌面生成的 32 位十六进制码，可含连字符。有效期 10 分钟。提交后请在桌面核对设备并确认，再点“立即同步”。")
                }
                Button("提交配对") {
                    model.pair(channel, address: address, code: code)
                    code = ""
                    address = ""
                    dismiss()
                }
                .disabled(model.busy || (try? channel.directory(address)) == nil ||
                          (try? PairingHistory.normalize(code)) == nil)
            }
            .navigationTitle("配对桌面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: StationModel
    let showAccounts: () -> Void
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            Section("桌面配对") {
                if let channel = model.channel {
                    LabeledContent("通道", value: channel.title)
                    LabeledContent("状态", value: model.snapshot.confirmed ? "已绑定" : "等待桌面确认")
                    Button("解除配对", role: .destructive) { confirmUnpair = true }
                        .confirmationDialog("解除与桌面的配对？", isPresented: $confirmUnpair,
                                            titleVisibility: .visible) {
                            Button("解除配对并清除本机数据", role: .destructive, action: model.unpair)
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("将移除本机设备密钥、账号网页分区和本次配对的存档及媒体。桌面存档不受影响。")
                        }
                } else {
                    Button("配对桌面", action: showAccounts)
                }
                if model.busy { Text(model.status).foregroundStyle(.secondary) }
            }
            .disabled(!model.ready || model.busy)

            if model.ready {
                TransferSettings().disabled(model.busy)
            }

            if model.snapshot.confirmed {
                Section {
                    Button("前往账号页手动同步", action: showAccounts)
                } header: {
                    Text("在本机注意保留期限并保存")
                } footer: {
                    Text("仅同步勾选会话的文字和缩略图。取消勾选后停止更新，已下载的存档仍可查看。")
                }
                ForEach(model.snapshot.accounts) { account in
                    Section {
                        if account.conversations.isEmpty {
                            Text("暂无会话").foregroundStyle(.secondary)
                        }
                        ForEach(account.conversations) { conversation in
                            let key = conversation.key(account: account.id)
                            Toggle(conversation.title, isOn: Binding(
                                get: { model.snapshot.selected.contains(key) },
                                set: { model.select(key, enabled: $0) }
                            ))
                        }
                    } header: {
                        HStack {
                            AccountMark(hex: account.color)
                            Text(account.name)
                        }
                    }
                    .disabled(model.busy)
                }
            }
            Section {
                NavigationLink("关于", destination: AboutView())
            }
        }
        .navigationTitle("设置")
    }
}

private struct TransferSettings: View {
    @EnvironmentObject private var model: StationModel
    @State private var draft: String?
    @FocusState private var editing: Bool

    private var validLimit: Int? {
        guard let draft, let value = Int(draft), (0...Int.max / mebibyte).contains(value) else { return nil }
        return value
    }

    var body: some View {
        let policy = model.preferences.policy
        Section {
            Toggle("仅 Wi-Fi 同步", isOn: Binding(
                get: { model.preferences.policy.wifiOnly },
                set: { model.setPolicy(TransferPolicy(wifiOnly: $0, dailyMiB: policy.dailyMiB)) }
            ))
            LabeledContent("每日上限（MiB）") {
                TextField("0 表示不限", text: Binding(
                    get: { draft ?? String(policy.dailyMiB) },
                    set: { draft = $0 }
                ))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .focused($editing)
            }
            if let draft, draft != String(policy.dailyMiB) {
                Button("保存上限") {
                    guard let value = validLimit else { return }
                    model.setPolicy(TransferPolicy(wifiOnly: policy.wifiOnly, dailyMiB: value))
                    self.draft = nil
                    editing = false
                }
                .disabled(validLimit == nil)
            }
            LabeledContent("今日已用", value: ByteCountFormatter.string(
                fromByteCount: Int64(model.preferences.used()), countStyle: .binary
            ))
        } header: {
            Text("同步流量")
        } footer: {
            Text("上限设为 0 表示不限。按本机自然日统计配对、同步与原件传输，不含网页浏览。")
        }
    }
}

private struct AboutView: View {
    private var license: String {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "无法读取许可文件。"
        }
        return text
    }

    var body: some View {
        List {
            Section {
                Text("X# - WorkStation").font(.title2.bold())
                Text("PolyForm Noncommercial License 1.0.0")
                Text("Required Notice: X# - WorkStation").font(.headline)
            }
            Section("许可与署名") {
                Text(verbatim: license).font(.footnote).textSelection(.enabled)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
