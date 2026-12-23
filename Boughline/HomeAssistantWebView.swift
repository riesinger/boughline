import SwiftUI
import WebKit

/// Shows a Home Assistant frontend page for features that Boughline doesn't render natively yet.
struct HomeAssistantWebPage: View {
    let model: HomeModel
    let path: String
    var showConnectionSettings: () -> Void = {}
    @State private var phase = HomeAssistantWebView.Phase.loading
    @State private var reload = 0

    var body: some View {
        ZStack {
            if let endpoint = model.endpoint {
                HomeAssistantWebView(model: model, url: Self.url(for: path, at: endpoint), phase: $phase,
                                     showConnectionSettings: showConnectionSettings)
                    .id(reload)
                    .ignoresSafeArea(edges: .bottom)
            }
            switch phase {
            case .loading:
                ProgressView("Loading Home Assistant…")
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
            case let .failed(message):
                ContentUnavailableView {
                    Label("Couldn’t open Home Assistant", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: message)
                } actions: {
                    Button("Retry") {
                        phase = .loading
                        reload += 1
                    }
                    .buttonStyle(.glass)
                }
                .background(Color(uiColor: .systemBackground))
            case .loaded:
                EmptyView()
            }
        }
        .accessibilityIdentifier("home-assistant-web")
    }

    /// External authentication lets the frontend request short-lived access tokens from the app.
    static func url(for path: String, at endpoint: URL) -> URL {
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        let relative = parts.first?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let base = relative.isEmpty ? endpoint.appending(path: "", directoryHint: .isDirectory)
            : endpoint.appending(path: relative, directoryHint: .notDirectory)
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        var query = parts.count > 1 ? URLComponents(string: "?\(parts[1])")?.queryItems ?? [] : []
        query.removeAll { $0.name == "external_auth" }
        query.append(URLQueryItem(name: "external_auth", value: "1"))
        components?.queryItems = query
        return components?.url ?? endpoint
    }
}

struct HomeAssistantWebView: UIViewRepresentable {
    enum Phase: Equatable {
        case loading, loaded, failed(String)
    }

    let model: HomeModel
    let url: URL
    @Binding var phase: Phase
    let showConnectionSettings: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> WKWebView {
        let coordinator = context.coordinator
        let configuration = WKWebViewConfiguration()
        let scripts = WKUserContentController()
        let handler = ScriptHandler(coordinator: coordinator)
        for name in Coordinator.messageNames {
            scripts.add(handler, contentWorld: .page, name: name)
        }
        configuration.userContentController = scripts
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        #if DEBUG
        webView.isInspectable = true
        #endif
        coordinator.webView = webView
        coordinator.parent = self
        coordinator.origin = Coordinator.origin(of: url)
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        let origin = Coordinator.origin(of: url)
        // The home and remote URLs reach the same server. Reload when the app switches between them.
        if origin != context.coordinator.origin {
            context.coordinator.origin = origin
            webView.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        for name in Coordinator.messageNames {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name, contentWorld: .page)
        }
        webView.stopLoading()
    }

    /// Breaks the retain cycle between the content controller and the coordinator.
    private final class ScriptHandler: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { coordinator?.receive(message) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        static let messageNames = ["getExternalAuth", "revokeExternalAuth", "externalBus"]
        private static let setTokenCallback = "externalAuthSetToken"
        private static let revokeTokenCallback = "externalAuthRevokeToken"

        struct Origin: Equatable {
            let scheme: String
            let host: String
            let port: Int
        }

        let model: HomeModel
        weak var webView: WKWebView?
        var parent: HomeAssistantWebView?
        var origin: Origin?

        init(model: HomeModel) {
            self.model = model
        }

        static func origin(of url: URL) -> Origin? {
            guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
            return Origin(scheme: scheme, host: host, port: url.port ?? (scheme == "https" ? 443 : 80))
        }

        private func isHomeAssistant(_ frame: WKFrameInfo) -> Bool {
            let security = frame.securityOrigin
            let scheme = security.protocol.lowercased()
            let port = security.port == 0 ? (scheme == "https" ? 443 : 80) : security.port
            return frame.isMainFrame && origin == Origin(scheme: scheme, host: security.host.lowercased(), port: port)
        }

        func receive(_ message: WKScriptMessage) {
            // Only Home Assistant's own page may receive tokens, never an iframe or another site.
            guard isHomeAssistant(message.frameInfo), let body = message.body as? [String: Any] else { return }
            switch message.name {
            case "getExternalAuth":
                guard body["callback"] as? String == Self.setTokenCallback else { return }
                let force = body["force"] as? Bool ?? false
                Task { await sendToken(force: force) }
            case "revokeExternalAuth":
                guard body["callback"] as? String == Self.revokeTokenCallback else { return }
                Task {
                    // Logging out in the frontend signs out of this server in the app.
                    await call(Self.revokeTokenCallback, arguments: [true])
                    try? await model.disconnect()
                }
            case "externalBus":
                handleBus(body)
            default: break
            }
        }

        private func sendToken(force: Bool) async {
            do {
                let token = try await model.webAccessToken(force: force)
                await call(Self.setTokenCallback, arguments: [true, ["access_token": token.token, "expires_in": token.expiresIn]])
            } catch {
                await call(Self.setTokenCallback, arguments: [false])
            }
        }

        private func handleBus(_ message: [String: Any]) {
            guard let type = message["type"] as? String else { return }
            switch type {
            case "config/get":
                guard let id = message["id"] as? Int else { return }
                let config: [String: Any] = [
                    "hasSettingsScreen": true, "canWriteTag": false, "hasExoPlayer": false,
                    "canCommissionMatter": false, "canImportThreadCredentials": false,
                    "hasAssist": false, "hasBarCodeScanner": 0, "canSetupImprov": false,
                ]
                Task { await callBus(["id": id, "type": "result", "success": true, "result": config]) }
            case "config_screen/show":
                parent?.showConnectionSettings()
            default:
                break
            }
        }

        private func callBus(_ message: [String: Any]) async {
            guard let webView else { return }
            _ = try? await webView.callAsyncJavaScript("window.externalBus && window.externalBus(message)",
                                                       arguments: ["message": message], contentWorld: .page)
        }

        private func call(_ callback: String, arguments: [Any]) async {
            guard let webView else { return }
            _ = try? await webView.callAsyncJavaScript("window[name] && window[name](...values)",
                                                       arguments: ["name": callback, "values": arguments], contentWorld: .page)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.targetFrame?.isMainFrame == false { return .allow }
            if Self.origin(of: url) == origin || url.scheme == "about" { return .allow }
            // Links to other sites open in the browser instead of replacing Home Assistant.
            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                await UIApplication.shared.open(url)
            }
            return .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if Self.origin(of: url) == origin { webView.load(action.request) }
                else if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { UIApplication.shared.open(url) }
            }
            return nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent?.phase = .loaded
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(error)
        }

        private func fail(_ error: Error) {
            if (error as? URLError)?.code == .cancelled || (error as NSError).code == NSURLErrorCancelled { return }
            parent?.phase = .failed(error.localizedDescription)
        }
    }
}
