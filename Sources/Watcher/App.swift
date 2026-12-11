import SwiftUI
import Charts
import WatcherCore

@MainActor final class Dashboard: ObservableObject {
    @Published var usage = UsageSnapshot()
    @Published var daily = false
    @Published private(set) var now = Date()
    @Published var state = "Looking for the Ollama log…"
    private let worker = LogWorker()
    private var loop: Task<Void, Never>?

    func start() {
        guard loop == nil else { return }
        let worker = worker
        loop = Task { [weak self] in
            while !Task.isCancelled {
                let update = await worker.refresh()
                guard !Task.isCancelled else { return }
                if self?.usage != update.0 { self?.usage = update.0 }
                if self?.state != update.1 { self?.state = update.1 }
                if let self, UsageSnapshot.hourKey(self.now) != UsageSnapshot.hourKey(Date()) {
                    self.now = Date()
                }
                try? await Task.sleep(for: .seconds(update.2))
            }
        }
    }
    deinit { loop?.cancel() }
}

private actor LogWorker {
    private var reader: AccessLogReader?
    private var previous = UsageSnapshot()
    private let log: URL
    private let storage: URL
    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let custom = ProcessInfo.processInfo.environment["WATCHER_OLLAMA_LOG"]
        log = custom.map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".ollama/logs/server.log")
        storage = home.appendingPathComponent("Library/Application Support/Watcher/usage.json")
    }
    func refresh() -> (UsageSnapshot, String, Int) {
        do {
            if reader == nil { reader = try AccessLogReader(logURL: log, stateURL: storage) }
            guard let reader else { return (previous, "Waiting for source", 10) }
            let update = try reader.refresh()
            previous = update.usage
            if !update.sourceAvailable { return (previous, "Ollama log unavailable · counts may be stale", 10) }
            return (previous, update.catchingUp ? "Reading recent log history…" : "Watching Ollama’s local access log",
                    update.catchingUp ? 1 : 3)
        } catch {
            return (previous, "Couldn’t read or save counts · last known data", 10)
        }
    }
}

struct Bar: Identifiable {
    let when: Date
    let count: Int
    var id: Date { when }
}

struct UsageView: View {
    @ObservedObject var model: Dashboard
    private var bins: [Bar] {
        let now = model.now
        let cal = Calendar.current
        if model.daily {
            return (-6...0).compactMap { d in cal.date(byAdding: .day, value: d, to: cal.startOfDay(for: now)) }
                .map { day in Bar(when: day, count: model.usage.hours.reduce(0) { sum, kv in
                    let hour = Date(timeIntervalSince1970: Double(kv.key) * 3600)
                    return sum + (cal.isDate(day, inSameDayAs: hour) ? kv.value.completed : 0)
                }) }
        }
        let key = UsageSnapshot.hourKey(now)
        return (-23...0).map { k in
            let hour = key + Int64(k)
            return Bar(when: Date(timeIntervalSince1970: Double(hour) * 3600),
                count: model.usage.hours[hour]?.completed ?? 0)
        }
    }
    private var today: Hour {
        model.usage.hours.reduce(into: Hour()) { total, kv in
            let hour = Date(timeIntervalSince1970: Double(kv.key) * 3600)
            guard Calendar.current.isDate(hour, inSameDayAs: model.now) else { return }
            total.completed += kv.value.completed
            total.failed += kv.value.failed
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Local AI activity").font(.largeTitle.bold())
                Text(model.state).foregroundStyle(.secondary)
            }
            HStack(spacing: 34) {
                VStack(alignment: .leading) {
                    Text(today.completed.formatted()).font(.system(size: 38, weight: .semibold, design: .rounded))
                    Text("Completed today").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text(today.failed.formatted()).font(.system(size: 38, weight: .semibold, design: .rounded))
                    Text("Errors today").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    if let last = model.usage.last {
                        Text(last, format: .dateTime.month().day().hour().minute()).font(.headline)
                    } else { Text("No requests seen").font(.headline) }
                    Text("Last completed request").foregroundStyle(.secondary)
                }
            }.monospacedDigit()
            Picker("Range", selection: $model.daily) {
                Text("24 hours").tag(false)
                Text("7 days").tag(true)
            }.pickerStyle(.segmented).frame(maxWidth: 240)
            Chart(bins) { bar in
                BarMark(x: .value("Time", bar.when, unit: model.daily ? .day : .hour),
                        y: .value("Completed requests", bar.count))
                    .foregroundStyle(Color.accentColor.gradient)
                    .accessibilityLabel(Text(bar.when.formatted()))
                    .accessibilityValue(Text("\(bar.count) requests"))
            }.chartYScale(domain: 0...max(1, bins.map(\.count).max() ?? 0)).frame(minHeight: 210)
            Text(model.usage.limitedHistory
                 ? "Partial log history. Counts can include model warm-ups. No prompts or responses are stored."
                 : "Observed Ollama requests only. Counts can include model warm-ups. No prompts or responses are stored.")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(24).frame(minWidth: 680, minHeight: 460, alignment: .topLeading)
            .task { model.start() }
    }
}

@main struct WatcherApp: App {
    @StateObject private var model = Dashboard()
    var body: some Scene {
        Window("Watcher", id: "usage") { UsageView(model: model) }
            .defaultSize(width: 760, height: 500)
    }
}
