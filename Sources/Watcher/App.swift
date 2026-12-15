import AppKit
import CryptoKit
import SwiftUI
import WatcherCore

enum LogStatus: String {
    case checking = "Checking log"
    case reading = "Reading history"
    case watching = "Watching log"
    case missing = "Log not found"
    case failure = "Read or save failed"
    var stale: Bool { self == .missing || self == .failure }
    var tint: Color { stale ? .orange : (self == .watching ? .green : .secondary) }
}

private actor Monitor {
    private var reader: AccessLogReader?
    private let hardware = HardwareSampler()

    func tick(_ log: URL) -> (HardwareSample, UsageSnapshot?, LogStatus) {
        let sample = hardware.collect()
        do {
            if reader?.logURL != log {
                let digest = SHA256.hash(data: Data(log.path.utf8)).map { String(format: "%02x", $0) }.joined()
                let file = log == defaultLog ? "usage.json" : "usage-\(digest).json"
                let storage = home.appendingPathComponent("Library/Application Support/Watcher/\(file)")
                reader = try AccessLogReader(logURL: log, stateURL: storage)
            }
            guard let result = try reader?.refresh() else { return (sample, nil, .failure) }
            let status: LogStatus = !result.sourceAvailable ? .missing : result.catchingUp ? .reading : .watching
            return (sample, result.usage, status)
        } catch {
            return (sample, nil, .failure)
        }
    }
}

let home = FileManager.default.homeDirectoryForCurrentUser
let defaultLog = home.appendingPathComponent(".ollama/logs/server.log").standardizedFileURL
private let preferredLog = ProcessInfo.processInfo.environment["WATCHER_OLLAMA_LOG"].map {
    URL(fileURLWithPath: $0).standardizedFileURL
} ?? defaultLog

struct LoadedModel: Decodable {
    let name: String
    let size: UInt64?
    let size_vram: UInt64?
}

private final class LocalModels: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct Response: Decodable { let models: [LoadedModel] }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func read(_ url: URL) async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 3
        config.timeoutIntervalForRequest = 2
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url, delegate: self)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 524288 else { return nil }
                data.append(byte)
            }
            return data
        } catch { return nil }
    }
    func fetch() async -> [LoadedModel]? {
        guard let data = await read(URL(string: "http://127.0.0.1:11434/api/ps")!) else { return nil }
        return try? JSONDecoder().decode(Response.self, from: data).models
    }
    func discover(_ defaults: Bool, extra: String) async -> [Inventory] {
        var origins = defaults ? [1234, 8080, 8000].compactMap { URL(string: "http://127.0.0.1:\($0)") } : []
        if let url = Inventory.origin(extra), !origins.contains(url) { origins.append(url) }
        return await withTaskGroup(of: Inventory?.self) { group in
            for origin in origins {
                group.addTask { [self] in
                    for native in [true, false] {
                        if Task.isCancelled { break }
                        if native && origin.port != 1234 && origin.absoluteString != extra { continue }
                        let url = origin.appendingPathComponent(native ? "api/v1/models" : "v1/models")
                        if let data = await read(url), let parsed = Inventory.parse(data, origin: origin, native: native) {
                            return parsed
                        }
                    }
                    return nil
                }
            }
            var found: [Inventory] = []
            for await item in group { if let item { found.append(item) } }
            return found.sorted { $0.host < $1.host }
        }
    }
}

@MainActor final class Dashboard: ObservableObject {
    @Published var mac = MacInfo()
    @Published var inventory: [Inventory] = []
    @Published var scanLocal = UserDefaults.standard.object(forKey: "localDefaults") as? Bool ?? true
    @Published var extra = UserDefaults.standard.string(forKey: "modelOrigin").flatMap { Inventory.origin($0)?.absoluteString } ?? ""
    private var readSpecs = false
    func configure() {
        let alert = NSAlert()
        alert.messageText = "Model discovery"
        alert.informativeText = "Read model lists only. Local checks use ports 1234, 8080 and 8000. Ollama stays local on 11434. For another server enter its HTTP(S) address and port, without credentials. HTTP is unencrypted."
        let field = NSTextField(string: extra)
        field.placeholderString = "http://hostname.local:1234"
        field.frame = NSRect(x:0,y:32,width:330,height:25)
        let checkbox = NSButton(checkboxWithTitle:"Check local model servers", target:nil, action:nil)
        checkbox.state = scanLocal ? .on : .off
        checkbox.frame = NSRect(x:0,y:0,width:330,height:24)
        let controls = NSView(frame: NSRect(x:0,y:0,width:330,height:64))
        controls.addSubview(field)
        controls.addSubview(checkbox)
        alert.accessoryView = controls
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle:"Apply")
        alert.addButton(withTitle:"Cancel")
        while alert.runModal() == .alertFirstButtonReturn {
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.isEmpty || Inventory.origin(text) != nil else {
                alert.messageText = "Enter a server address without a password, query or custom path."
                continue
            }
            stop()
            extra = Inventory.origin(text)?.absoluteString ?? ""
            scanLocal = checkbox.state == .on
            UserDefaults.standard.set(extra, forKey:"modelOrigin")
            UserDefaults.standard.set(scanLocal, forKey:"localDefaults")
            inventory = []
            checkedModels = false
            start()
            break
        }
    }
    @Published var usage = UsageSnapshot()
    @Published var daily = false { didSet { selection = nil } }
    @Published var selection: Date?
    @Published var status = LogStatus.checking
    @Published var samples: [HardwareSample] = []
    @Published var models: [LoadedModel]?
    @Published var checkedModels = false
    @Published var pinned = false
    @Published var paused = false
    @Published var log = UserDefaults.standard.url(forKey: "sourceLog")?.standardizedFileURL ?? preferredLog
    var now: Date { samples.last?.timestamp ?? Date() }
    private let monitor = Monitor()
    private let probe = LocalModels()
    private var loop: Task<Void, Never>?
    private var modelLoop: Task<Void, Never>?

    func start() {
        guard loop == nil, !paused else { return }
        if !readSpecs {
            readSpecs = true
            Task { [weak self] in
                let info = await Task.detached(priority: .utility) { MacInfo.read() }.value
                self?.mac = info
            }
        }
        loop = Task { [weak self, monitor, log] in
            while !Task.isCancelled {
                let (sample, snapshot, status) = await monitor.tick(log)
                guard !Task.isCancelled, self != nil else { return }
                if let self {
                    if let snapshot, self.usage != snapshot { self.usage = snapshot }
                    if self.status != status { self.status = status }
                    let cutoff = sample.timestamp.addingTimeInterval(-120)
                    self.samples = Array(self.samples.suffix(120).filter {
                        $0.timestamp >= cutoff && $0.timestamp < sample.timestamp
                    }) + [sample]
                }
                try? await Task.sleep(for: .seconds(status == .reading ? 1 : 2))
            }
        }
        modelLoop = Task { [weak self, probe, scanLocal, extra] in
            while !Task.isCancelled {
                async let local = probe.fetch()
                async let discovery = probe.discover(scanLocal, extra: extra)
                let (result, found) = await (local, discovery)
                guard !Task.isCancelled, self != nil else { return }
                self?.models = result
                self?.inventory = found
                self?.checkedModels = true
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
    func stop() {
        loop?.cancel()
        modelLoop?.cancel()
        loop = nil
        modelLoop = nil
    }
    func togglePause() {
        paused.toggle()
        if paused { stop() } else { start() }
    }
    func select(_ url: URL?) {
        stop()
        log = url?.standardizedFileURL ?? preferredLog
        UserDefaults.standard.set(url, forKey: "sourceLog")
        status = .checking
        usage = UsageSnapshot()
        selection = nil
        paused = false
        start()
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.directoryURL = log.deletingLastPathComponent()
        panel.prompt = "Watch Log"
        panel.message = "Select the Ollama or combined HTTP access log on this Mac."
        if panel.runModal() == .OK, let url = panel.url { select(url) }
    }
    deinit { loop?.cancel(); modelLoop?.cancel() }
}

struct Panel<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.075), lineWidth: 1))
            .shadow(color: .black.opacity(0.04), radius: 5, y: 2)
    }
}

struct Heading: View {
    let title: String
    let symbol: String
    let tint: Color
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
                .frame(width: 26, height: 26).background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            Text(title).font(.headline)
        }
    }
}

private struct WindowLevel: NSViewRepresentable {
    let pinned: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { view.window?.level = pinned ? .floating : .normal }
    }
}

struct MonitorView: View {
    @ObservedObject var model: Dashboard
    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DashboardContent(model: model, wide: proxy.size.width >= 950)
                }.padding(20)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowLevel(pinned: model.pinned))
        .frame(minWidth: 740, minHeight: 550)
        .toolbar {
            Button(action: model.togglePause) {
                Label(model.paused ? "Resume" : "Pause", systemImage: model.paused ? "play.fill" : "pause.fill")
            }.help("Pause or resume sampling").keyboardShortcut("p")
            Toggle(isOn: $model.pinned) {
                Label("Keep on Top", systemImage: model.pinned ? "pin.fill" : "pin")
            }.toggleStyle(.button).help("Keep window on top")
            Button(action: model.configure) { Label("Model Servers", systemImage:"server.rack") }.help("Configure model discovery")
            Button(action: model.choose) { Label("Choose Log", systemImage: "folder") }
                .help("Choose access log").keyboardShortcut("o")
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

@main struct WatcherApp: App {
    @StateObject private var model = Dashboard()
    init() {
        let arguments = CommandLine.arguments
        if arguments.count == 3 && arguments[1] == "--render-preview" {
            exit(PreviewCapture.run(to: URL(fileURLWithPath: arguments[2])))
        }
    }
    var body: some Scene {
        Window("Watcher", id: "usage") { MonitorView(model: model) }
            .defaultSize(width: 1100, height: 805)
            .windowResizability(.contentMinSize)
    }
}
