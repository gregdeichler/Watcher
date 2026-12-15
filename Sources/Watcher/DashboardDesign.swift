import AppKit
import SwiftUI
import WatcherCore

struct DashboardContent: View {
    @ObservedObject var model: Dashboard
    let wide: Bool
    var preview = false
    var activityOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "waveform.path.ecg").font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 43, height: 43)
                    .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Local AI activity").font(.system(size: 27, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("Request history from the selected access log").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if preview {
                    Label("Sample data", systemImage: "eye")
                        .font(.caption.weight(.semibold)).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.primary.opacity(0.08), in: Capsule())
                }
            }
            HStack(alignment: .top, spacing: 16) {
                ActivityPanel(model: model)
                CoveragePanel(model: model).frame(width: wide ? 276 : 226)
            }
            if !activityOnly {
                MachineBanner(mac: model.mac)
                SystemPanel(model: model, wide: wide)
                RuntimePanel(model: model)
            }
        }
    }
}

private struct CoveragePanel: View {
    @ObservedObject var model: Dashboard

    private var feedStatus: String {
        if model.paused { return "Paused" }
        switch model.status {
        case .watching: return "Reading log"
        case .missing: return "Log not found"
        case .failure: return "Log unavailable"
        case .checking: return "Looking for log"
        case .reading: return "Reading history"
        }
    }
    private var feedTint: Color {
        model.paused ? .secondary : model.status.tint
    }
    private var coverage: String {
        if model.paused { return "Counts won’t update until monitoring resumes." }
        if model.status.stale { return "No current feed. Any counts shown are previously recorded." }
        if let date = model.usage.earliestLogRecord {
            let stamp = date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            return (model.usage.limitedHistory ? "Partial history since " : "Recorded history since ") + stamp
        }
        return "No dated history confirmed yet."
    }

    var body: some View {
        Panel {
            Text("What’s tracked").font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 7) {
                Label {
                    Text(feedStatus)
                } icon: {
                    Image(systemName: model.paused ? "pause.circle" :
                          model.status.stale ? "exclamationmark.circle" : model.status == .watching ? "checkmark.circle" : "clock")
                        .foregroundStyle(feedTint)
                }.font(.callout.weight(.semibold))
                Text(model.log.lastPathComponent).font(.caption.monospaced())
                    .lineLimit(1).truncationMode(.middle).help(model.log.path)
                Text(coverage).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Menu("Change log") {
                    Button("Choose Access Log…", action: model.choose)
                    Button("Use Default Log") { model.select(nil) }
                }.controlSize(.small)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Label("Discovered models", systemImage: "server.rack").font(.callout.weight(.semibold))
                let externalCount = model.inventory.flatMap(\.models).count
                if externalCount > 0 {
                    Text("\(externalCount) reported outside Ollama").font(.callout)
                } else {
                    Text(model.checkedModels ? "No other models reported" : "Checking servers…").font(.callout)
                }
                Text("Discovery doesn’t count requests. A server needs an access log to show usage.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
