import Charts
import SwiftUI
import WatcherCore

private struct Bucket: Identifiable {
    let id: Int
    let start: Date
    let end: Date
    var success = 0
    var failure = 0
    var total: Int { success + failure }
}

struct ActivityPanel: View {
    @ObservedObject var model: Dashboard
    private var bins: [Bucket] {
        let day = model.daily
        let calendar = Calendar.current
        let now = model.now
        let current = day ? calendar.startOfDay(for: now) :
            Date(timeIntervalSince1970: 3600 * Double(UsageSnapshot.hourKey(now)))
        let unit: Calendar.Component = day ? .day : .hour
        let count = day ? 7 : 24
        var result = (0..<count).compactMap { i -> Bucket? in
            guard let start = calendar.date(byAdding: unit, value: i-count+1, to: current),
                  let end = calendar.date(byAdding: unit, value: 1, to: start) else { return nil }
            return Bucket(id: i, start: start, end: end)
        }
        for (key, hour) in model.usage.hours {
            let stamp = Date(timeIntervalSince1970: 3600 * Double(key))
            if let index = result.firstIndex(where: { stamp >= $0.start && stamp < $0.end }) {
                result[index].success += hour.completed
                result[index].failure += hour.failed
            }
        }
        return result
    }
    private var earliest: Date? {
        let first = model.usage.hours.keys.min().map { Date(timeIntervalSince1970: Double($0) * 3600) }
        if let stamp = model.usage.earliestLogRecord {
            // Older checkpoints may predate exact log coverage tracking.
            if let first, first.addingTimeInterval(3600) <= stamp { return first }
            return stamp
        }
        return first
    }
    private func label(_ date: Date, detail: Bool = false) -> String {
        if model.daily { return detail ? date.formatted(.dateTime.weekday().month().day()) : date.formatted(.dateTime.weekday()) }
        return detail ? date.formatted(.dateTime.month().day().hour().timeZone()) : date.formatted(.dateTime.hour())
    }
    private func bars(_ data: [Bucket], first: Date) -> some View {
        let peak = max(1, data.map(\.total).max() ?? 0)
        let selected = model.selection
        return Chart(data) { bin in
            if selected == bin.start {
                RectangleMark(xStart: .value("Start", Double(bin.id)), xEnd: .value("End", Double(bin.id + 1)),
                              yStart: .value("Minimum", 0), yEnd: .value("Maximum", peak))
                    .foregroundStyle(Color.cyan.opacity(0.12)).accessibilityHidden(true)
            }
            if bin.end <= first {
                RectangleMark(xStart: .value("Start", Double(bin.id)), xEnd: .value("End", Double(bin.id + 1)),
                              yStart: .value("Minimum", 0), yEnd: .value("Maximum", peak))
                    .foregroundStyle(Color.secondary.opacity(0.06))
                    .accessibilityLabel("Outside log history")
            }
            RectangleMark(xStart: .value("Start", Double(bin.id) + 0.14),
                          xEnd: .value("End", Double(bin.id) + 0.86),
                          yStart: .value("Base", 0), yEnd: .value("Completed", bin.success))
                .foregroundStyle(Color.cyan.gradient)
                .opacity(selected == nil || selected == bin.start ? 1 : 0.42)
                .accessibilityLabel(Text(label(bin.start, detail: true)))
                .accessibilityValue(Text("\(bin.success) completed"))
            RectangleMark(xStart: .value("Start", Double(bin.id) + 0.14),
                          xEnd: .value("End", Double(bin.id) + 0.86),
                          yStart: .value("Base", bin.success), yEnd: .value("Failures", bin.total))
                .foregroundStyle(Color.orange.gradient)
                .opacity(selected == nil || selected == bin.start ? 1 : 0.42)
                .accessibilityLabel(Text(label(bin.start, detail: true)))
                .accessibilityValue(Text("\(bin.failure) failed"))
        }
        .chartXScale(domain: 0.0...Double(data.count))
        .chartYScale(domain: 0...peak)
        .chartXAxis {
            AxisMarks(values: data.filter { model.daily || $0.id % 3 == 0 }.map { Double($0.id) + 0.5 }) { mark in
                if let value = mark.as(Double.self), data.indices.contains(Int(value)) {
                    AxisValueLabel { Text(label(data[Int(value)].start)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .stride(by: max(1, ceil(Double(peak) / 4)))) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6, dash: [3, 3]))
                AxisValueLabel()
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    let frame = geometry[anchor]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case let .active(point) = phase, frame.contains(point), frame.width > 0 {
                                let index = Int((point.x - frame.minX) / frame.width * CGFloat(data.count))
                                let date = data.indices.contains(index) ? data[index].start : nil
                                if model.selection != date { model.selection = date }
                            } else { model.selection = nil }
                        }
                }
            }
        }
        .frame(height: 182)
    }
    private func move(_ offset: Int, in data: [Bucket]) {
        guard !data.isEmpty else { return }
        let index = data.firstIndex(where: { $0.start == model.selection })
        let next = index.map { min(max(0, $0 + offset), data.count - 1) } ?? (offset < 0 ? data.count - 1 : 0)
        model.selection = data[next].start
    }
    private func empty(_ title: String, _ hint: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 15) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(tint)
                .frame(width: 42, height: 42)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(18).frame(maxWidth: .infinity, minHeight: 126, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    private func rangeButton(_ title: String, daily: Bool) -> some View {
        let selected = model.daily == daily
        return Button {
            model.daily = daily
        } label: {
            Text(title).font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(selected ? Color.primary.opacity(0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        let data = bins
        let completed = data.reduce(0) { $0 + $1.success }
        let failed = data.reduce(0) { $0 + $1.failure }
        let total = completed + failed
        let liveEvidence = earliest != nil && model.status == .watching
        let known = total > 0 || liveEvidence
        let last = model.usage.last.map {
            Calendar.current.isDate($0, inSameDayAs: model.now) ?
                $0.formatted(.dateTime.hour().minute()) : $0.formatted(.dateTime.month().day().hour().minute())
        } ?? "None recorded"
        Panel {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(model.paused || model.status.stale ? "RECORDED ACTIVITY" : "OBSERVED ACTIVITY")
                        .font(.caption.weight(.semibold)).tracking(1.6).foregroundStyle(.secondary)
                    Text(known ? total.formatted() : "—")
                        .font(.system(size: 48, weight: .semibold, design: .monospaced))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                        .accessibilityLabel(known ? "\(total) inference requests" : "Request count unavailable")
                    Text("Inference requests").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 12) {
                    HStack(spacing: 3) {
                        rangeButton("24 hours", daily: false)
                        rangeButton("7 days", daily: true)
                    }.padding(3)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityElement(children: .contain).accessibilityLabel("History range")
                    Text("Last successful request").font(.caption).foregroundStyle(.secondary)
                    Text(last).font(.callout.weight(.semibold)).monospacedDigit()
                }
            }
            if let first = earliest, total > 0 {
                bars(data, first: first)
                HStack(spacing: 14) {
                    Label("\(completed.formatted()) succeeded", systemImage: "checkmark.circle")
                        .foregroundStyle(.primary)
                    Label("\(failed.formatted()) failed", systemImage: "exclamationmark.circle")
                        .foregroundStyle(failed > 0 ? Color.orange : .secondary)
                    Spacer(minLength: 0)
                    Text(model.daily ? "By day" : "By hour").foregroundStyle(.secondary)
                }.font(.callout).monospacedDigit()
                Divider()
                HStack(spacing: 8) {
                    let bin = data.first(where: { $0.start == model.selection }) ?? data.max(by: { $0.total < $1.total })
                    if let bin {
                        VStack(alignment: .leading, spacing: 4) {
                            Text((model.selection == nil ? "Peak · " : "") + label(bin.start, detail: true))
                                .font(.callout.weight(.semibold)).lineLimit(1)
                            Text(bin.end <= first ? "Outside recorded history" :
                                 "\(bin.success) succeeded  ·  \(bin.failure) failed")
                            .font(.caption).foregroundStyle(.secondary)
                        }.accessibilityElement(children: .combine)
                    }
                    Spacer()
                    Button { move(-1, in: data) } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous chart interval").help("Previous interval")
                    Button { move(1, in: data) } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Next chart interval").help("Next interval")
                }
            } else if model.status.stale {
                empty("Usage isn’t being tracked", "The selected access log is unavailable. A listed model does not mean it was used.",
                      symbol: "exclamationmark.circle", tint: .orange)
            } else if model.status == .checking || model.status == .reading {
                empty("Checking request history", "Watcher is reading the selected access log.", symbol: "clock", tint: .cyan)
            } else if earliest == nil {
                empty("No request history yet", "The log is readable, but Watcher hasn’t found dated activity to establish coverage.",
                      symbol: "clock.badge.questionmark", tint: .secondary)
            } else {
                empty("No requests in this period", "The selected log is readable. Zero means no inference calls were observed in the available history.",
                      symbol: "checkmark.circle", tint: .cyan)
            }
        }
    }
}
