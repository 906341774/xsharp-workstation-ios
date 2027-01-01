import Combine
import SwiftUI
import WebKit

@MainActor
private final class AccountPage: NSObject, ObservableObject, WKNavigationDelegate {
    let webView: WKWebView
    @Published var failed = false

    init(store: WKWebsiteDataStore) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        loadHome()
    }

    func loadHome() {
        webView.load(URLRequest(url: URL(string: "https://x.com/")!))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failed = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }
    }
}

private struct AccountWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
        uiView.stopLoading()
        uiView.navigationDelegate = nil
    }
}

@MainActor
struct AccountBrowser: View {
    let account: Account
    @StateObject private var page: AccountPage
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var canGoBack = false

    init(account: Account, store: WKWebsiteDataStore) {
        self.account = account
        _page = StateObject(wrappedValue: AccountPage(store: store))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if page.failed {
                    Button("网页加载失败，重新打开 X", action: page.loadHome).padding()
                }
                AccountWebView(webView: page.webView)
                    .onReceive(page.webView.publisher(for: \.url)) { host = $0?.host ?? "" }
                    .onReceive(page.webView.publisher(for: \.canGoBack)) { canGoBack = $0 }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        HStack {
                            AccountMark(hex: account.color)
                            Text(account.name).font(.headline)
                        }
                        Text(host).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { page.webView.goBack() } label: {
                        Label("返回", systemImage: "chevron.backward")
                    }.disabled(!canGoBack)
                    Button { page.webView.reload() } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }
}
