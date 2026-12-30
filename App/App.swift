import SwiftUI
import WebKit
import UniformTypeIdentifiers
import AVFoundation
import UserNotifications
import PhotosUI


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
        window.rootViewController = UIHostingController(rootView: Web().background(Color(.systemBackground)).modifier(Inbox()).modifier(QuickPick()))
        window.makeKeyAndVisible()
        self.window = window
        Watcher.shared.setup()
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
        if #available(iOS 17.0, *) { config.preferences.inactiveSchedulingPolicy = .none }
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

final class Watcher {
    static let shared = Watcher()
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var base = -1, last = -1, quiet = 0, ticks = 0
    private var ready = false

    func setup() {
        guard !ready else { return }
        ready = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            note("notify permission \(ok)")
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in self.start() }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in self.stop() }
    }

    private func start() {
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: .mixWithOthers)
            try session.setActive(true)
            player = try AVAudioPlayer(data: silence())
            player?.numberOfLoops = -1
            player?.play()
        } catch { note("audio error \(error)") }
        base = -1; last = -1; quiet = 0; ticks = 0
        note("background")
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.tick() }
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        player?.stop(); player = nil
    }

    private func tick() {
        ticks += 1
        if ticks > 600 { note("timeout"); stop(); return }
        Web.current?.evaluateJavaScript("(() => { const t = (document.querySelector('main') || document.body).innerText; return /đang phản hồi/i.test(t.slice(-300)) ? -t.length : t.length })()") { result, error in
            guard self.timer != nil || self.ticks == 1 else { return }
            guard let raw = result as? Int else { note("js error \(String(describing: error))"); return }
            let n = abs(raw)
            if self.base < 0 { self.base = n }
            if raw < 0 { self.quiet = 0; self.last = -1; return }
            if n != self.last { self.last = n; self.quiet = 0; note("len \(n)") } else { self.quiet += 1 }
            if n - self.base > 10 && self.quiet >= 5 { self.send() }
        }
    }

    private func send() {
        timer?.invalidate(); timer = nil
        let js = """
        (() => {
          const root = document.querySelector('main') || document.body;
          const bubbles = [...root.querySelectorAll('div')].filter(el => {
            const s = getComputedStyle(el), r = el.getBoundingClientRect();
            return s.backgroundColor !== 'rgba(0, 0, 0, 0)' && parseFloat(s.borderTopLeftRadius) >= 12
              && r.width > 40 && r.width < innerWidth * 0.95 && r.left < innerWidth * 0.2
              && !el.querySelector('textarea, input, button, [contenteditable]')
              && el.innerText.trim().length > 0;
          });
          const el = bubbles[bubbles.length - 1];
          if (el) return el.innerText.replace(/\\s+/g, ' ').trim().slice(0, 180);
          const lines = root.innerText.split('\\n').map(s => s.trim())
            .filter(s => s.length > 3 && !/đang phản hồi/i.test(s));
          return (lines[lines.length - 1] || '').slice(0, 180);
        })()
        """
        guard let web = Web.current else { post(""); return }
        let dump = """
        (() => {
          const out = [], walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          let node;
          while ((node = walker.nextNode())) {
            const text = node.textContent.trim();
            if (!text || node.parentElement.closest('script, style')) continue;
            const path = [];
            for (let e = node.parentElement; e && path.length < 6; e = e.parentElement) {
              const data = [...e.attributes].filter(a => a.name.startsWith('data-') || a.name === 'role' || a.name === 'aria-label')
                .map(a => `[${a.name}=${a.value.slice(0, 30)}]`).join('');
              path.push(e.tagName.toLowerCase() + '.' + String(e.getAttribute('class') || '').slice(0, 60) + data);
            }
            out.push(text.slice(0, 40) + ' || ' + path.join(' < '));
          }
          return out.slice(-12).join('\\n');
        })()
        """
        web.evaluateJavaScript(dump) { result, _ in note("dom:\n\(result as? String ?? "none")") }
        web.evaluateJavaScript(js) { result, error in
            if let error { note("body error \(error)") }
            self.post(result as? String ?? "")
        }
    }

    private func post(_ body: String) {
        let content = UNMutableNotificationContent()
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Muse"
        content.title = "\(name) trả lời"
        content.body = body.isEmpty ? "Có trả lời mới" : body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        note("sent, body \(body.count)")
        stop()
    }

    private func silence() -> Data {
        let size: UInt32 = 16000
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); u32(36 + size); text("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
        text("data"); u32(size); data.append(Data(count: Int(size)))
        return data
    }
}

struct QuickPick: ViewModifier {
    @State private var show = false
    @State private var items: [PhotosPickerItem] = []
    @State private var failed = false
    @AppStorage("pickX") private var x = 0.0
    @AppStorage("pickY") private var y = 0.0
    @GestureState private var drag = CGSize.zero

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    let left = -(geo.size.width - 68)
                    let top = -(geo.size.height - 190)
                    Image(systemName: "photo.on.rectangle")
                        .foregroundStyle(.blue)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                        .contentShape(Circle())
                        .offset(x: min(0, max(left, x + drag.width)),
                                y: min(100, max(top, y + drag.height)))
                        .onTapGesture { items = []; show = true }
                        .onLongPressGesture(minimumDuration: 1) {
                            let file = URL.documentsDirectory.appendingPathComponent("log.txt")
                            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                            Web.current?.window?.rootViewController?.present(share, animated: true)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                                .updating($drag) { value, state, _ in state = value.translation }
                                .onEnded { value in
                                    x = min(0, max(left, x + value.translation.width))
                                    y = min(100, max(top, y + value.translation.height))
                                }
                        )
                        .padding(.trailing, 12)
                        .padding(.bottom, 130)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .sheet(isPresented: $show) {
                NavigationStack {
                    PhotosPicker(selection: $items, maxSelectionCount: 6,
                                 selectionBehavior: .continuousAndOrdered,
                                 matching: .images) { EmptyView() }
                        .photosPickerStyle(.inline)
                        .photosPickerDisabledCapabilities(.selectionActions)
                        .frame(minHeight: 0, maxHeight: .infinity)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Huỷ") { show = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Gắn (\(items.count))") {
                                    let picked = items
                                    show = false
                                    Task { await attach(picked) }
                                }
                                .disabled(items.isEmpty)
                            }
                        }
                }
                .presentationDetents([.medium, .large])
            }
            .alert("Không gắn được ảnh, hãy dùng nút +", isPresented: $failed) {
                Button("OK", role: .cancel) {}
            }
    }

    @MainActor private func attach(_ picked: [PhotosPickerItem]) async {
        var files: [[String: String]] = []
        for (index, item) in picked.enumerated() {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else { note("photo load error"); continue }
            let scale = min(1, 2048 / max(image.size.width, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let jpeg = UIGraphicsImageRenderer(size: size, format: format)
                .jpegData(withCompressionQuality: 0.85) { _ in
                    image.draw(in: CGRect(origin: .zero, size: size))
                }
            files.append(["name": "anh-\(index + 1).jpg", "data": jpeg.base64EncodedString()])
        }
        guard !files.isEmpty, let web = Web.current else { failed = true; return }
        let js = """
        const list = [...document.querySelectorAll('input[type=file]')];
        const el = list.find(e => !e.accept) || list[0];
        if (!el) return false;
        const dt = new DataTransfer();
        for (const f of files) {
          const bytes = Uint8Array.from(atob(f.data), c => c.charCodeAt(0));
          dt.items.add(new File([bytes], f.name, { type: 'image/jpeg' }));
        }
        el.files = dt.files;
        el.dispatchEvent(new Event('change', { bubbles: true }));
        return true;
        """
        web.callAsyncJavaScript(js, arguments: ["files": files], in: nil, in: .page) { result in
            note("photo js \(result)")
            if case .success(let value) = result, value as? Bool == true { return }
            failed = true
        }
    }
}
