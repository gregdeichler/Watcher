import SwiftUI
import WatcherCore

private func memory(_ bytes: UInt64?) -> String {
    guard let bytes else { return "—" }
    let value = Double(bytes) / 1_073_741_824
    if value > 0 && value < 0.1 { return "\(max(1, bytes / 1_048_576)) MiB" }
    return value.formatted(.number.precision(.fractionLength(1))) + " GiB"
}

private func percentage(_ value: Double?) -> String {
    guard let value else { return "—" }
    return value.formatted(.number.precision(.fractionLength(0))) + "%"
}

private struct Trace: View {
    let samples: [HardwareSample]
    let tint: Color
    let ceiling: Double
    let value: (HardwareSample) -> Double?
    var body: some View {
        Canvas { context, size in
            guard let end = samples.last?.timestamp, ceiling > 0 else { return }
            let base = size.height - 4
            let span = size.width - 6
            for i in 0...4 {
                let y = base - (base - 4) * CGFloat(i) / 4
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(grid, with: .color(.secondary.opacity(0.23)),
                               style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
            }
            var segments: [[CGPoint]] = []
            var last: Date?
            for item in samples {
                guard let n = value(item), n.isFinite else { last = nil; continue }
                if last.map({ item.timestamp.timeIntervalSince($0) > 6 }) ?? true { segments.append([]) }
                let x = 3 + span * CGFloat(1 + item.timestamp.timeIntervalSince(end) / 120)
                let y = base - (base - 4) * CGFloat(min(1, max(0, n / ceiling)))
                segments[segments.count - 1].append(CGPoint(x: x, y: y))
                last = item.timestamp
            }
            for segment in segments {
                guard let first = segment.first, let final = segment.last else { continue }
                var path = Path()
                path.move(to: first)
                for point in segment.dropFirst() { path.addLine(to: point) }
                var region = path
                region.addLine(to: CGPoint(x: final.x, y: base))
                region.addLine(to: CGPoint(x: first.x, y: base))
                region.closeSubpath()
                context.fill(region, with: .linearGradient(Gradient(colors: [tint.opacity(0.28), tint.opacity(0.04)]),
                                                         startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: base)))
                context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
                context.fill(Path(ellipseIn: CGRect(x: final.x - 2.6, y: final.y - 2.6, width: 5.2, height: 5.2)),
                             with: .color(tint))
            }
        }.frame(height: 72).accessibilityHidden(true)
    }
}

private struct Meter: View {
    let title: String
    let icon: String
    let tint: Color
    let samples: [HardwareSample]
    let limit: Double
    let value: (HardwareSample) -> Double?
    let format: (Double?) -> String
    let caption: String
    var body: some View {
        let current = samples.last.flatMap(value)
        Panel {
            HStack {
                Heading(title: title, symbol: icon, tint: tint)
                Spacer()
                Text(limit == 100 && current != nil ? caption : format(current)).font(.system(size: limit == 100 ? 15 : 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(tint).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            if samples.contains(where: { value($0) != nil }) {
                HStack(spacing: 16) {
                    if let current, limit > 0 {
                        Dial(ratio:current / limit,tint:tint,value:percentage(100 * current / limit))
                    }
                    Trace(samples: samples, tint: tint, ceiling: limit, value: value)
                }
                    .help("Two minutes · 0 to \(format(limit)). Gaps indicate missing readings.")
            } else {
                Text(samples.count < 2 ? "Sampling…" : "Reading unavailable")
                    .frame(maxWidth: .infinity).frame(height: 72).foregroundStyle(.secondary)
            }
            Text(limit == 100 ? "Utilization  ·  0–100%" : caption).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}

struct SystemPanel: View {
    @ObservedObject var model: Dashboard
    let wide: Bool
    private var sample: HardwareSample? { model.samples.last }
    private var memoryLimit: Double { sample?.memoryTotalBytes.map { Double($0) } ?? 0 }
    private var coreGrid: some View {
        let cores = sample?.cpuCores ?? []
        return Panel {
            HStack {
                Heading(title: "CPU cores", symbol: "square.grid.3x3.fill", tint: .cyan)
                Spacer()
                Text("\(ProcessInfo.processInfo.activeProcessorCount) active").foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 3) {
                if cores.isEmpty { Text("Waiting for readings").foregroundStyle(.secondary).frame(maxWidth: .infinity) }
                ForEach(cores.indices, id: \.self) { index in
                    VStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 3).fill(Color.cyan.opacity(0.12))
                            .frame(height: 64)
                            .overlay(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 3).fill(Color.cyan.gradient)
                                    .frame(height: 64 * CGFloat(cores[index] / 100))
                            }
                        if cores.count <= 16 { Text("\(index)").font(.caption).foregroundStyle(.secondary) }
                    }
                    .help("CPU \(index): \(percentage(cores[index]))")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("CPU \(index)").accessibilityValue(percentage(cores[index]))
                }
            }.frame(height: 84)
        }
    }
    private func row(_ name: String, _ value: String, tint: Color = .primary) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).foregroundStyle(tint).monospacedDigit()
        }.lineLimit(1)
    }
    private func health(_ state: String?) -> Color {
        switch state {
        case "Normal": return .green
        case "Critical", "Serious": return .red
        case "Fair", "Elevated": return .orange
        default: return .secondary
        }
    }
    private var healthPanel: some View {
        Panel {
            Heading(title: "System health", symbol: "heart.text.square", tint: .pink)
            VStack(spacing: 9) {
                row("Memory pressure", sample?.pressure ?? "—", tint: health(sample?.pressure))
                row("Swap used", memory(sample?.swapUsedBytes))
                row("Thermal state", sample?.thermal ?? "—", tint: health(sample?.thermal))
            }.frame(height: 84)
        }
    }
    private var loaded: some View {
        Panel {
            HStack {
                Heading(title: "Model services", symbol: "cube.transparent", tint: .teal)
                Spacer()
                Button("Configure…", action: model.configure).controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 8) {
                let models = model.inventory.flatMap(\.models)
                let total = models.filter { $0.loaded == true }.count + (model.models?.count ?? 0)
                let listed = models.count + (model.models?.count ?? 0)
                if model.checkedModels && (model.models != nil || !model.inventory.isEmpty) {
                    HStack(spacing: 12) {
                        Dial(ratio: Double(total) / Double(max(1, listed)), tint: .teal, value: String(total))
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Confirmed loaded").font(.headline)
                            Text("\(listed) reported across services").font(.callout).foregroundStyle(.secondary)
                            if let first = model.models?.first {
                                Text("\(first.name) · \(memory(first.size))").lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                } else {
                    Text(model.checkedModels ? "No service responding" : "Checking services…").foregroundStyle(.secondary)
                    Text("Model discovery is separate from request counts.").font(.caption)
                }
            }.frame(maxWidth: .infinity, minHeight: 84, maxHeight: 84, alignment: .leading)
        }.help("Loaded status requires explicit runtime evidence. See inventory below.")
    }
    var body: some View {
        let readings = model.samples
        let cols = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: wide ? 3 : 2)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("This Mac").font(.title3.bold())
                Text("·  System-wide, last 2 minutes").foregroundStyle(.secondary)
                Spacer()
                if let time = sample?.timestamp {
                    Text(model.paused ? "Paused" : "Sampled")
                    Text(time, style: .time).monospacedDigit()
                }
            }.font(.callout).foregroundStyle(.secondary)
            LazyVGrid(columns: cols, spacing: 14) {
                Meter(title: "CPU", icon: "cpu", tint: .cyan, samples: readings, limit: 100, value: { $0.cpu },
                      format: percentage, caption: "Peak  \(percentage(readings.compactMap(\.cpu).max()))")
                Meter(title: "GPU", icon: "square.stack.3d.up", tint: .indigo, samples: readings, limit: 100,
                      value: { $0.gpu }, format: percentage,
                      caption: "Peak  \(percentage(readings.compactMap(\.gpu).max()))")
                Meter(title: "Memory", icon: "memorychip", tint: .purple, samples: readings, limit: memoryLimit,
                      value: { $0.memoryUsedBytes.map { Double($0) } },
                      format: { value in memory(value.map { UInt64($0) }) },
                      caption: "Estimated use  ·  \(memory(sample?.memoryTotalBytes)) installed")
                coreGrid
                healthPanel
                loaded
                if let peak = readings.compactMap(\.powerWatts).max() {
                    Meter(title: "Power", icon: "bolt", tint: .orange, samples: readings, limit: max(1, peak),
                          value: { $0.powerWatts }, format: { $0.map { String(format: "%.1f W", $0) } ?? "—" },
                          caption: "System power")
                }
                if let peak = readings.compactMap(\.gpuMHz).max() {
                    Meter(title: "GPU frequency", icon: "speedometer", tint: .yellow, samples: readings, limit: max(1, peak),
                          value: { $0.gpuMHz }, format: { $0.map { String(format: "%.0f MHz", $0) } ?? "—" },
                          caption: "GPU clock")
                }
            }
            Label("No prompts or responses stored. Counts can include warm-ups.", systemImage: "lock")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
