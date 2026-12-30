import SwiftUI
import WebKit
import UniformTypeIdentifiers


func note(_ text: String) {
    let file = URL.documentsDirectory.appendingPathComponent("log.txt")
    let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    try? (old + "\(Date()) \(text)\n").write(to: file, atomically: true, encoding: .utf8)
}

var pending: [URL] = []
extension Notification.Name { static let incoming = Notification.Name("incoming") }
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = UIHostingController(rootView: Web().background(Color(.systemBackground)).modifier(Inbox()))
        window.makeKeyAndVisible()
        self.window = window
        receive(options.urlContexts)
    }
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) { receive(contexts) }
    func sceneDidBecomeActive(_ scene: UIScene) {
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: nil)) ?? []
        note("active v4, inbox: \(files.map(\.lastPathComponent))")
        for file in files where !pending.contains(where: { $0.lastPathComponent == file.lastPathComponent }) {
            pending.append(file)
        }
        NotificationCenter.default.post(name: .incoming, object: nil)
    }
    private func receive(_ contexts: Set<UIOpenURLContext>) {
        note("receive v3: \(contexts.count)")
        pending += contexts.map(\.url)
        NotificationCenter.default.post(name: .incoming, object: nil)
    }
}

struct Web: UIViewRepresentable {
    static weak var current: WKWebView?
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        note("start v2")
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: URL(string: "https://muse.ai")!))
        Web.current = view
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }
    }
}

struct Inbox: ViewModifier {
    @State private var message: String?

    func body(content: Content) -> some View {
        content
            .onAppear { drain() }
            .onReceive(NotificationCenter.default.publisher(for: .incoming)) { _ in drain() }
            .alert(message ?? "", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) { Button("OK", role: .cancel) {} }
    }

    private func drain() {
        let urls = pending
        pending = []
        for url in urls { note("open \(url.absoluteString)"); save(url); if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) } }
    }

    private func save(_ url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        let folder = URL.documentsDirectory
        var target = folder.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(url.lastPathComponent)")
        }
        do {
            try fm.copyItem(at: url, to: target)
            attach(target)
        } catch {
            note("copy error \(error)")
            message = "Không lưu được: \(error.localizedDescription)"
        }
    }

    private func attach(_ file: URL) {
        note("saved \(file.lastPathComponent)")
        let saved = "Đã lưu \(file.lastPathComponent), hãy đính kèm thủ công."
        guard let web = Web.current,
              let data = try? Data(contentsOf: file),
              data.count <= 20_000_000 else { message = saved; return }
        let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        let js = """
        for (let i = 0; i < 40; i++) {
          const list = [...document.querySelectorAll('input[type=file]')];
          const el = list.find(e => !e.accept) || list[0];
          if (el) {
            const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
            const dt = new DataTransfer();
            dt.items.add(new File([bytes], name, { type }));
            el.files = dt.files;
            el.dispatchEvent(new Event('change', { bubbles: true }));
            return true;
          }
          await new Promise(r => setTimeout(r, 500));
        }
        return false;
        """
        web.callAsyncJavaScript(js, arguments: ["data": data.base64EncodedString(),
                                                "name": file.lastPathComponent,
                                                "type": type],
                                in: nil, in: .page) { result in
            note("js \(result)")
            if case .success(let value) = result, value as? Bool == true { return }
            message = saved
        }
    }
}
