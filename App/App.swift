import SwiftUI
import WebKit
import UniformTypeIdentifiers

@main
struct MuseWebApp: App {
    var body: some Scene {
        WindowGroup {
            Web()
                .background(Color(.systemBackground))
                .modifier(Inbox())
        }
    }
}

struct Web: UIViewRepresentable {
    static weak var current: WKWebView?
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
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
            .onOpenURL { url in save(url) }
            .alert(message ?? "", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) { Button("OK", role: .cancel) {} }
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
            message = "Không lưu được: \(error.localizedDescription)"
        }
    }

    private func attach(_ file: URL) {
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
            if case .success(let value) = result, value as? Bool == true { return }
            message = saved
        }
    }
}
