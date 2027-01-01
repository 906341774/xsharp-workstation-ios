import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct ArchiveView: View {
    @EnvironmentObject private var model: StationModel
    let showSetup: () -> Void

    var body: some View {
        List {
            if model.chats.isEmpty {
                Section {
                    Label("暂无本机存档", systemImage: "archivebox")
                        .font(.headline)
                    Text("配对并勾选会话后，在账号页点“立即同步”下载桌面存档。")
                        .foregroundStyle(.secondary)
                    Button(model.snapshot.confirmed ? "选择会话" : "前往账号页", action: showSetup)
                }
            }
            ForEach(model.chats) { chat in
                NavigationLink {
                    ChatView(chat: chat)
                } label: {
                    HStack(spacing: 12) {
                        AccountMark(hex: chat.color)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(chat.title).font(.headline)
                            Text(chat.account).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(chat.count) 条").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("本机存档")
    }
}

private struct ChatView: View {
    @EnvironmentObject private var model: StationModel
    let chat: ArchivedChat
    @State private var offset = 0
    @State private var messages: [Message] = []

    private func load(_ start: Int) {
        offset = start
        messages = model.messages(chat, offset: start)
    }

    var body: some View {
        let count = model.chats.first { $0.id == chat.id }?.count ?? 0
        List {
            Section {
                ForEach(messages) { message in
                    MessageView(message: message)
                }
            } header: {
                HStack {
                    AccountMark(hex: chat.color)
                    Text(chat.account)
                    Spacer()
                    Text("最新在前")
                }
            }
        }
        .id(offset)
        .navigationTitle(chat.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack {
                if model.busy {
                    ProgressView()
                    Text(model.status).font(.caption)
                    Spacer()
                    Button("停止", action: model.cancel)
                } else {
                    Button("较新") { load(offset - Archive.pageSize) }.disabled(offset == 0)
                    Spacer()
                    Text("第 \(offset / Archive.pageSize + 1) 页 · 共 \(count) 条")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("更早") { load(offset + Archive.pageSize) }
                        .disabled(Int64(offset + messages.count) >= count)
                }
            }
            .padding()
            .background(.bar)
        }
        .onAppear { load(offset) }
        .onChange(of: model.busy) { busy in
            if !busy { load(offset) }
        }
    }
}

private struct MessageView: View {
    @EnvironmentObject private var model: StationModel
    let message: Message

    var body: some View {
        let date = Date(timeIntervalSince1970: Double(message.time) / 1000)
        VStack(alignment: .leading, spacing: 8) {
            if let title = message.title, !title.isEmpty {
                Text(title).font(.headline)
            }
            Text(date.formatted(date: .abbreviated, time: .standard))
                .font(.caption).foregroundStyle(.secondary)
            if let text = message.text, !text.isEmpty {
                Text(verbatim: text).textSelection(.enabled)
            }
            if let thumbnail = message.thumbnail, let data = Data(base64Encoded: thumbnail),
               let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable().scaledToFit().frame(maxHeight: 190)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel("缩略图")
            }
            if let hash = message.original, !hash.isEmpty {
                let video = message.video == true
                Button { model.open(message) } label: {
                    Label(video ? "打开视频" : "查看原图", systemImage: video ? "play.circle" : "photo")
                }
                .buttonStyle(.borderless)
                .disabled(model.busy)
            }
        }
        .padding(.vertical, 6)
    }
}

struct MediaView: View {
    let item: MediaItem
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            Group {
                if item.video {
                    VideoPlayer(player: player)
                        .onAppear { player = AVPlayer(url: item.url) }
                        .onDisappear { player?.pause() }
                } else if let image = UIImage(contentsOfFile: item.url.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Text("无法显示此图片")
                }
            }
            .navigationTitle(item.video ? "视频" : "原图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}
