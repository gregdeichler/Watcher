import AppKit
import SwiftUI
import WatcherCore

@MainActor enum PreviewCapture {
    static func run(to directory: URL) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        do {
            let model = Dashboard()
            seed(model)
            try save(model, width: 1080, height: 1314, dark: true,
                     to: directory.appendingPathComponent("Watcher-0.4-Activity.png"))
            model.usage = UsageSnapshot()
            model.status = .missing
            model.log = URL(fileURLWithPath: "/sample/long-model-server-access-log.log")
            try save(model, width: 740, height: 455, dark: false, activityOnly: true,
                     to: directory.appendingPathComponent("Watcher-0.4-No-Usage-Feed.png"))
            model.usage.earliestLogRecord = model.now.addingTimeInterval(-40 * 3600)
            model.status = .watching
            try save(model, width: 740, height: 455, dark: false, activityOnly: true,
                     to: directory.appendingPathComponent("Watcher-0.4-Zero-Requests.png"))
            return 0
        } catch {
            fputs("Could not render preview: \(error)\n", stderr)
            return 1
        }
    }

    private static func seed(_ model: Dashboard) {
        let now = Calendar.current.date(bySettingHour: 17, minute: 42, second: 0, of: Date()) ?? Date()
        model.mac = MacInfo.read()
        model.log = URL(fileURLWithPath: "/sample/ollama.log")
        model.status = .watching
        model.checkedModels = true
        model.models = [LoadedModel(name: "qwen3.5:4b", size: 3_500_000_000, size_vram: nil)]
        let demo = Data(#"{"data":[{"id":"mlx-community/Qwen3.5-9B-4bit"},{"id":"lmstudio-community/Gemma-4-E4B-it-Q4_K_M"}]}"#.utf8)
        if let entry = Inventory.parse(demo, origin: URL(string: "http://model-server.example:8000")!, native: false) {
            model.inventory = [entry]
        }
        var usage = UsageSnapshot()
        let key = UsageSnapshot.hourKey(now)
        let counts = [7, 4, 1, 0, 0, 0, 0, 0, 1, 5, 10, 16, 6, 2, 8, 18, 25, 13, 7, 13, 21, 32, 18, 9]
        for (i, value) in counts.enumerated() where value > 0 {
            var h = Hour()
            h.failed = [10, 16, 19, 21].contains(i) ? (i == 21 ? 3 : 1) : 0
            h.completed = value - h.failed
            usage.hours[key - Int64(23 - i)] = h
        }
        usage.last = now.addingTimeInterval(-7 * 60)
        usage.earliestLogRecord = now.addingTimeInterval(-40 * 3600)
        model.usage = usage
        let gib: UInt64 = 1_073_741_824
        model.samples = (0...60).map { i in
            let phase = Double(i)
            let cpu = 9 + abs(sin(phase * 0.65)) * 8 + (i % 11 == 0 ? 16 : 0)
            let gpu = 3 + abs(sin(phase * 0.11)) * (i % 17 >= 10 ? 62 : 6)
            let ram = 13.45 + sin(phase * 0.16) * 0.28 + Double(i) * 0.021
            return HardwareSample(timestamp: now.addingTimeInterval(Double(i - 60) * 2), cpu: cpu,
                cpuCores: (0..<10).map { min(100, cpu * Double($0 + 2) / 8) },
                gpu: gpu, memoryUsedBytes: UInt64(ram * Double(gib)),
                memoryTotalBytes: UInt64(model.mac.ram) * gib, swapUsedBytes: 0,
                powerWatts: nil, gpuMHz: nil, thermal: "Normal", pressure: "Normal")
        }
    }

    private static func save(_ model: Dashboard, width: CGFloat, height: CGFloat, dark: Bool, activityOnly: Bool = false, to url: URL) throws {
        let scheme: ColorScheme = dark ? .dark : .light
        let shadow: Color = dark ? .black.opacity(0.35) : .black.opacity(0.10)
        let view = VStack(alignment: .leading, spacing: 0) {
            ZStack {
                HStack(spacing: 7) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { color in
                        Circle().fill(color).frame(width: 10, height: 10)
                    }
                    Spacer()
                }.padding(.horizontal, 15)
                Text("Watcher").font(.callout.weight(.semibold))
            }.frame(height: 36).background(.primary.opacity(0.045))
            Divider()
            DashboardContent(model: model, wide: width >= 950, preview: true, activityOnly: activityOnly)
                .padding(.horizontal, 22).padding(.vertical, 20)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(.primary.opacity(0.1)))
        .shadow(color: shadow, radius: 12, y: 6)
        .padding(18)
        .background(dark ? Color(red: 0.055, green: 0.064, blue: 0.081) :
                           Color(red: 0.90, green: 0.92, blue: 0.95))
        .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1.65
        guard let bitmap = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
    }
}
